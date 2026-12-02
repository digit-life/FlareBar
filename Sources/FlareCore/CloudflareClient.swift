import Foundation

/// Cloudflare REST 抽象。产品走 URLSession；测试用 URLProtocol stub。
///
/// 单一生产协议（`CloudflareClient` 是唯一实现）。除 `verifyToken` 外不提供默认实现：
/// 漏实现必须编译失败，而不是静默返回空列表伪装成功。
public protocol CloudflareAPI: Sendable {
    /// GET /accounts —— token 验证 + account_id 列表唯一来源（Phase 0 §1）。
    func accounts(token: String) async throws -> [CloudflareAccount]
    /// token 录入（addToken）专用验证入口：成功与 `accounts` 同。`CloudflareClient` 失败抛
    /// `TokenVerificationFailure`（HTTP status + CF code + underlying）；其余 adapter 走默认转发（无诊断）。
    func verifyToken(_ token: String) async throws -> [CloudflareAccount]
    /// GET /accounts/{id}/pages/projects —— 自动翻页拉全量（per_page 上限 10，Phase 0 §3）。
    func projects(token: String, accountID: String) async throws -> [PagesProject]
    /// GET /accounts/{id}/pages/projects/{name}/deployments?env=production|preview
    /// —— 只取最新一页（per_page 25，Phase 0 §3 上限）；详情面板无「加载更早」入口，
    /// 每 5–10s 全量翻页会打爆账号共享限流。
    func deployments(
        token: String, accountID: String, projectName: String, environment: DeploymentEnvironment
    ) async throws -> [Deployment]
    /// GET /accounts/{id}/pages/projects/{name}/deployments/{deploymentID}/history/logs
    /// —— 构建日志（Phase 0 §7 实测存在；直传 1 行，Git 可达数百行）。
    func buildLogs(
        token: String, accountID: String, projectName: String, deploymentID: String
    ) async throws -> [BuildLog]
    /// POST …/deployments/{id}/rollback —— 仅历史 production；不新建部署，canonical 切到目标 id（Phase 0 §6）。
    func rollbackDeployment(
        token: String, accountID: String, projectName: String, deploymentID: String
    ) async throws -> Deployment
    /// POST …/deployments/{id}/retry —— 仅 Git 构建失败；新建部署，旧记录保持 failure（Phase 0 §8）。
    func retryDeployment(
        token: String, accountID: String, projectName: String, deploymentID: String
    ) async throws -> Deployment
    /// POST /accounts/{id}/pages/projects —— 新建空项目（name + production_branch）。
    func createProject(
        token: String, accountID: String, name: String, productionBranch: String
    ) async throws -> PagesProject
}

extension CloudflareAPI {
    /// 默认：转发 accounts()（无诊断）——测试替身（FakeAPI / CombinedAPI）不必各自实现。
    public func verifyToken(_ token: String) async throws -> [CloudflareAccount] {
        try await accounts(token: token)
    }
}

/// send() 访问意图：读 403 → `.permissionDenied`；写 403 → `.api`（保留 status/code/message，供业务层分类）。
enum AccessIntent: Sendable {
    case read
    case write
}

extension String {
    /// URL 路径段编码：urlPathAllowed 去掉 "/"（其余 path 合法字符原样保留，普通名不变）。
    var encodedPathSegment: String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        return addingPercentEncoding(withAllowedCharacters: allowed) ?? self
    }
}

public struct CloudflareClient: CloudflareAPI {
    public static let apiRoot = URL(string: "https://api.cloudflare.com/client/v4")!
    /// `pages/projects` 的页大小；这是 Cloudflare 对该端点的 per_page 上限（Phase 0 §3）。
    public static let projectsPageSize = 10
    /// 详情面板一次只取最新一页部署；这是 Cloudflare 对该端点的 per_page 上限（Phase 0 §3）。
    public static let deploymentsPageSize = 25

    let session: URLSession
    /// 资产桶上传专用会话。桶是一次 POST 最多 40 MiB（base64 后 ~53 MiB）：读请求的「整请求 30s」
    /// 在 14 Mbps 以下的上行必然超时。空闲 120s（body 发完后服务端落盘期间没有字节往来），
    /// 整请求 30 分钟（53 MiB 在 0.25 Mbps 上行约 28 分钟）。
    let uploadSession: URLSession
    let baseURL: URL
    /// 各账号上次的 projects total_pages：下一轮按它同时发出各页（稳态 1 个往返而不是 2 个），
    /// 重启后的首轮也如此（产品客户端持久化提示，见 ProjectPageHints）。
    let pageHints: ProjectPageHints
    /// 轮询解码缓存：响应字节与上次相同直接复用解码结果（绝大多数 tick 数据不变，
    /// 一轮全量 projects 的 JSON 解码曾是关闭档 CPU 的大头）。CloudflareClient 是值类型，
    /// 多份拷贝共用同一缓存。
    let projectsCache = DecodeCache<ProjectsPage>()
    let deploymentsCache = DecodeCache<[Deployment]>()
    let logsCache = DecodeCache<[BuildLog]>()

    static let uploadIdleTimeout: TimeInterval = 120
    static let uploadTotalTimeout: TimeInterval = 30 * 60

    /// API 路径拼装：每段百分号编码后以 "/" 连接。appending(path:) 已转义空格 / "?" / "#" / "%"，
    /// 但把段内 "/" 当分隔符（拆成多段路径），对已编码的 "%" 还会再转义；
    /// 这里逐段编码（"/" → %2F），由 requestURL 经 URL(string:) 原样保留转义。
    /// accountID 已有 hex 校验、projectName 已有白名单，这里对部署 ID 等其余段一并防御。
    static func apiPath(_ segments: String...) -> String {
        segments.map(\.encodedPathSegment).joined(separator: "/")
    }

    /// `pageHintsDefaults`：翻页提示的持久化容器。nil（默认：测试/一次性客户端）只留在进程内；
    /// 产品客户端传 `AppStorageContainer.defaults`。
    /// `session` 为 nil 用产品默认（空闲 15s / 整请求 30s）。注入了 `session`（测试 / 基准的 URLProtocol 桩）
    /// 而没单独给 `uploadSession` 时，上传也走注入的会话——否则桩拦不到 `/pages/assets/upload`。
    public init(
        session: URLSession? = nil, uploadSession: URLSession? = nil,
        baseURL: URL = CloudflareClient.apiRoot, pageHintsDefaults: UserDefaults? = nil
    ) {
        self.session = session ?? Self.makeSession(idleTimeout: 15, totalTimeout: 30)
        self.uploadSession = uploadSession ?? session
            ?? Self.makeSession(idleTimeout: Self.uploadIdleTimeout, totalTimeout: Self.uploadTotalTimeout)
        self.baseURL = baseURL
        self.pageHints = ProjectPageHints(defaults: pageHintsDefaults)
    }

    private static func makeSession(idleTimeout: TimeInterval, totalTimeout: TimeInterval) -> URLSession {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = idleTimeout
        config.timeoutIntervalForResource = totalTimeout
        return URLSession(configuration: config)
    }

    // MARK: - Endpoints

    public func accounts(token: String) async throws -> [CloudflareAccount] {
        do {
            return try await fetchAccounts(token: token)
        } catch let mapped as MappedAPIError {
            throw mapped.underlying
        }
    }

    /// addToken 专用验证入口：失败抛带 HTTP 诊断的 `TokenVerificationFailure`（自身不打日志，由 AccountStore 记）。
    public func verifyToken(_ token: String) async throws -> [CloudflareAccount] {
        do {
            return try await fetchAccounts(token: token)
        } catch let mapped as MappedAPIError {
            throw TokenVerificationFailure(
                status: mapped.status, cloudflareCode: mapped.cloudflareCode, underlying: mapped.underlying
            )
        }
    }

    /// GET /accounts 核心：非 2xx / 传输失败抛内部 `MappedAPIError`（错误 + 诊断），
    /// 两个公开入口按需丢弃（accounts）或包装（verifyToken）——HTTP 映射只此一份。
    private func fetchAccounts(token: String) async throws -> [CloudflareAccount] {
        struct Response: Decodable {
            let result: [CloudflareAccount]
        }
        let data = try await sendMapped(GETRequest("/accounts", token: token), intent: .read)
        return try FlareJSON.decoder().decode(Response.self, from: data).result
    }

    public func projects(token: String, accountID: String) async throws -> [PagesProject] {
        struct Response: Decodable {
            let result: [PagesProject]
            let resultInfo: PageInfo
            enum CodingKeys: String, CodingKey { case result, resultInfo = "result_info" }
        }
        // 翻页唯一权威 = 服务端 total_pages（Phase 0 §4）；不按本页 result 空否提前退出。
        // 上一轮已知页数时第 1 页与其后各页同时发出；不知道就先拉第 1 页。同时在途 ≤ 4，按页序拼接；
        // 超出本轮 total_pages 的推测页丢弃（成败都不算数，仅项目变少的那一轮多发），页数增加时补拉。
        // 任一有效页失败整轮失败，并清掉页数提示：失败期间（限流/离线）回到每轮只试第 1 页。
        let inFlightLimit = 4
        let hint = max(1, pageHints.pages(for: accountID) ?? 1)
        // 子任务只取字节；解码在汇总处串行做（一个 decoder），避免多页同时解码互相争用。
        struct PageOutcome: Sendable {
            let page: Int
            let result: Result<Data, Error>
        }
        let decoder = FlareJSON.decoder()
        do {
            let (pages, totalPages) = try await withThrowingTaskGroup(of: PageOutcome.self) { group in
                var next = 1
                var inFlight = 0
                var pages: [Int: [PagesProject]] = [:]
                // 第 1 页回来前到达的推测页错误先记下，等知道 total_pages 再判是否作数
                var pendingErrors: [Int: Error] = [:]
                var total: Int?
                // 使用具名 struct 替代 (Int, Result<Data, Error>) 元组，避免 Swift 6.4 -O 下 TaskGroup 误读 page 为 0
                while true {
                    let limit = total ?? hint
                    while next <= limit, inFlight < inFlightLimit {
                        let page = next
                        group.addTask {
                            do { return PageOutcome(page: page, result: .success(try await projectsPage(page, token: token, accountID: accountID))) }
                            catch { return PageOutcome(page: page, result: .failure(error)) }
                        }
                        next += 1
                        inFlight += 1
                    }
                    guard let outcome = try await group.next() else { break }
                    let page = outcome.page
                    let result = outcome.result
                    inFlight -= 1
                    do {
                        let data = try result.get()
                        let decoded = try projectsCache.value(forKey: "\(accountID)\u{0}\(page)", data: data) {
                            let response = try decoder.decode(Response.self, from: $0)
                            return ProjectsPage(projects: response.result, totalPages: response.resultInfo.totalPages)
                        }
                        pages[page] = decoded.projects
                        if page == 1 { total = decoded.totalPages }
                    } catch {
                        if page == 1 || page <= (total ?? 0) { throw error }
                        pendingErrors[page] = error
                    }
                    // 第 1 页刚到：之前记下的错误若落在有效页内，整轮失败
                    if page == 1, let total,
                       let firstValid = pendingErrors.keys.filter({ $0 <= total }).min() {
                        throw pendingErrors[firstValid]!
                    }
                }
                return (pages, total ?? 1)
            }
            pageHints.set(totalPages, for: accountID, success: true)
            var all: [PagesProject] = []
            for page in 1...max(1, totalPages) {
                all.append(contentsOf: pages[page] ?? [])
            }
            return all
        } catch {
            // 失败轮：只降本进程推测量（不持久化，见 ProjectPageHints.set）
            pageHints.set(1, for: accountID, success: false)
            throw error
        }
    }

    private func projectsPage(_ page: Int, token: String, accountID: String) async throws -> Data {
        // path 相对 baseURL（/client/v4），query 由 get() 统一拼接
        try await get(
            Self.apiPath("accounts", accountID, "pages", "projects"), token: token,
            query: [
                URLQueryItem(name: "page", value: String(page)),
                URLQueryItem(name: "per_page", value: String(Self.projectsPageSize)),
            ]
        )
    }

    public func deployments(
        token: String, accountID: String, projectName: String, environment: DeploymentEnvironment
    ) async throws -> [Deployment] {
        struct Response: Decodable {
            let result: [Deployment]
            let resultInfo: PageInfo
            enum CodingKeys: String, CodingKey { case result, resultInfo = "result_info" }
        }
        // 详情面板只消费最新一页（25 条滚动列表）；每 5–10s 全量翻页会把账号共享的
        // 1200/300s 额度打爆（长历史项目 = 每 tick 20+ 请求，Phase 0 §3 预算按 1 req/tick）。
        // total_pages 只用来标记「还有更早历史」，产品 v1 无加载更早入口。
        let data = try await get(
            Self.apiPath("accounts", accountID, "pages", "projects", projectName, "deployments"), token: token,
            query: [
                URLQueryItem(name: "env", value: environment.rawValue),
                URLQueryItem(name: "page", value: "1"),
                URLQueryItem(name: "per_page", value: String(Self.deploymentsPageSize)),
            ]
        )
        return try deploymentsCache.value(
            forKey: "\(accountID)\u{0}\(projectName)\u{0}\(environment.rawValue)", data: data
        ) {
            try FlareJSON.decoder().decode(Response.self, from: $0).result
        }
    }

    public func buildLogs(
        token: String, accountID: String, projectName: String, deploymentID: String
    ) async throws -> [BuildLog] {
        struct Response: Decodable {
            struct Payload: Decodable {
                let data: [BuildLog]
            }
            let result: Payload
        }
        let data = try await get(
            Self.apiPath("accounts", accountID, "pages", "projects", projectName, "deployments", deploymentID, "history", "logs"),
            token: token
        )
        // ⚠️ 该路由是 catch-all：任意后缀都 200 返回部署对象（Phase 0 §7 陷阱）。
        // 部署对象里没有 result.data → 解码失败即视为端点异常，不假装成功。
        return try logsCache.value(
            forKey: "\(accountID)\u{0}\(projectName)\u{0}\(deploymentID)", data: data
        ) {
            try FlareJSON.decoder().decode(Response.self, from: $0).result.data
        }
    }

    public func rollbackDeployment(
        token: String, accountID: String, projectName: String, deploymentID: String
    ) async throws -> Deployment {
        try await mutateDeployment(
            token: token, accountID: accountID, projectName: projectName,
            deploymentID: deploymentID, action: "rollback"
        )
    }

    public func retryDeployment(
        token: String, accountID: String, projectName: String, deploymentID: String
    ) async throws -> Deployment {
        try await mutateDeployment(
            token: token, accountID: accountID, projectName: projectName,
            deploymentID: deploymentID, action: "retry"
        )
    }

    public func createProject(
        token: String, accountID: String, name: String, productionBranch: String
    ) async throws -> PagesProject {
        struct Body: Encodable {
            var name: String
            var productionBranch: String
            enum CodingKeys: String, CodingKey {
                case name
                case productionBranch = "production_branch"
            }
        }
        struct Response: Decodable { let result: PagesProject }
        let body = try JSONEncoder().encode(Body(name: name, productionBranch: productionBranch))
        let data = try await post(
            Self.apiPath("accounts", accountID, "pages", "projects"),
            token: token,
            httpBody: body,
            contentType: "application/json"
        )
        return try FlareJSON.decoder().decode(Response.self, from: data).result
    }

    private func mutateDeployment(
        token: String, accountID: String, projectName: String, deploymentID: String, action: String
    ) async throws -> Deployment {
        struct Response: Decodable { let result: Deployment }
        let data = try await post(
            Self.apiPath("accounts", accountID, "pages", "projects", projectName, "deployments", deploymentID, action),
            token: token
        )
        return try FlareJSON.decoder().decode(Response.self, from: data).result
    }

    // MARK: - Transport

    private struct APIErrorEnvelope: Decodable {
        struct Detail: Decodable {
            let code: Int?
            let message: String?
        }
        let errors: [Detail]?
    }

    /// internal：直传扩展（DirectUploadClient.swift）复用同一套错误映射/超时/限流处理。
    /// 调用方负责构造 URL（含 query）、Authorization、body 与 Content-Type。
    func send(_ request: URLRequest, intent: AccessIntent, session: URLSession? = nil) async throws -> Data {
        do {
            return try await sendMapped(request, intent: intent, session: session)
        } catch let mapped as MappedAPIError {
            throw mapped.underlying
        }
    }

    /// send() 的带诊断变体（仅 verifyToken 链路）：非 2xx / 传输失败抛 `MappedAPIError`
    /// ——错误 + HTTP status + body 里的 CF code；其余入口经 send() 丢诊断、只见 `CloudflareError`。
    private func sendMapped(_ request: URLRequest, intent: AccessIntent, session: URLSession? = nil) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await (session ?? self.session).data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            // 离线/超时显式区分，不吞异常；status / code 无从谈起，均为 nil
            throw MappedAPIError(underlying: .offline, status: nil, cloudflareCode: nil)
        }
        guard let http = response as? HTTPURLResponse else {
            throw MappedAPIError(underlying: .offline, status: nil, cloudflareCode: nil)
        }
        if (200...299).contains(http.statusCode) { return data }
        throw Self.mapFailure(data: data, http: http, intent: intent)
    }

    /// 非 2xx 统一映射：`CloudflareError` + 诊断（HTTP status 与 body errors[].code，有才非 nil）。
    private static func mapFailure(data: Data, http: HTTPURLResponse, intent: AccessIntent) -> MappedAPIError {
        let detail = (try? FlareJSON.decoder().decode(APIErrorEnvelope.self, from: data))?.errors?.first
        let error: CloudflareError
        switch http.statusCode {
        case 401:
            error = .tokenInvalid
        case 403 where intent == .read:
            error = .permissionDenied
        case 403:
            error = .api(
                status: http.statusCode,
                message: detail.map { $0.message ?? "unknown" } ?? "HTTP \(http.statusCode)",
                code: detail?.code
            )
        case 429:
            let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init)
            error = .rateLimited(retryAfterSeconds: retryAfter)
        default:
            error = .api(
                status: http.statusCode,
                message: detail.map { $0.message ?? "unknown" } ?? "HTTP \(http.statusCode)",
                code: detail?.code
            )
        }
        return MappedAPIError(underlying: error, status: http.statusCode, cloudflareCode: detail?.code)
    }

    /// path（已按段编码，`apiPath`）拼上 baseURL：URL(string:) 原样保留 %XX 不重复转义；
    /// baseURL 尾部 "/" 归一、path 前导 "/" 去掉（fetchAccounts 传的是 "/accounts"）。
    /// 拼 URL 失败（理论不可达：段编码后都是 path 合法字符）退回 appending(path:) 旧语义。
    private func requestURL(_ path: String) -> URL {
        var base = baseURL.absoluteString
        if base.hasSuffix("/") { base.removeLast() }
        var trimmed = path
        if trimmed.hasPrefix("/") { trimmed.removeFirst() }
        if trimmed.isEmpty { return baseURL }
        return URL(string: base + "/" + trimmed) ?? baseURL.appending(path: path)
    }

    /// GET 请求构造（path + query + Authorization）；get() 与 fetchAccounts() 共用。
    private func GETRequest(_ path: String, token: String, query: [URLQueryItem]? = nil) -> URLRequest {
        var request = URLRequest(url: requestURL(path))
        if let query {
            var components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            components.queryItems = query
            request.url = components.url
        }
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    func get(_ path: String, token: String, query: [URLQueryItem]? = nil, intent: AccessIntent = .read) async throws -> Data {
        try await send(GETRequest(path, token: token, query: query), intent: intent)
    }

    func post(
        _ path: String, token: String, httpBody: Data = Data(), contentType: String? = nil,
        intent: AccessIntent = .write, session: URLSession? = nil
    ) async throws -> Data {
        var request = URLRequest(url: requestURL(path))
        request.httpMethod = "POST"
        if !httpBody.isEmpty { request.httpBody = httpBody }
        if let contentType {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return try await send(request, intent: intent, session: session)
    }
}

/// send() 内部失败载体：`CloudflareError` + HTTP 诊断（status 与 CF envelope code；offline 均 nil）。
/// 传输映射只产这一种失败；公开入口要么丢诊断（send → `CloudflareError`），要么包装（verifyToken）。
struct MappedAPIError: Error, Sendable {
    let underlying: CloudflareError
    let status: Int?
    let cloudflareCode: Int?
}

/// verifyToken 失败包装：status / cloudflareCode 在 offline 时为 nil。
/// 只有 addToken 链路消费（记一行日志后抛 `underlying`）；UI / restore / tick 仍只见 `CloudflareError`。
public struct TokenVerificationFailure: Error, Sendable {
    public let status: Int?
    public let cloudflareCode: Int?
    public let underlying: CloudflareError
}

/// accountID -> 上一轮 projects total_pages。CloudflareClient 是值类型，多份拷贝共用同一缓存。
/// 跨启动持久化（产品客户端注入 `AppStorageContainer.defaults`）：冷启动没有进程内提示时翻页只能「先发第 1 页、
/// 看 total_pages 再发其余」= 两个串行往返；持久化提示让重启后的首轮就并发发齐。
/// 提示陈旧是安全的：推测页超出本轮 total_pages 丢弃（页 1 权威），页数增加会补拉。
/// 只在成功轮持久化：失败轮只降本进程内的推测量，不把上一次成功轮的跨启动提示抹掉
/// （成功轮页数缩到 1 也会持久化，冷启动随之收敛到只发第 1 页）。
final class ProjectPageHints: @unchecked Sendable {
    static let defaultsKey = "FlareBar.projectPageHints"
    private let lock = NSLock()
    /// 本进程推测量（失败轮会降到 1）。
    private var pagesByAccount: [String: Int]
    /// 已持久化的成功轮页数——只由成功轮改写，失败轮的降级值不会经别的账号的写盘漏进去。
    private var persisted: [String: Int]
    private let defaults: UserDefaults?

    /// defaults = nil 不持久化（测试/一次性客户端）；容器由调用方注入，本类不选域。
    init(defaults: UserDefaults?) {
        let stored = (defaults?.dictionary(forKey: Self.defaultsKey) as? [String: Int]) ?? [:]
        self.defaults = defaults
        pagesByAccount = stored
        persisted = stored
    }

    func pages(for accountID: String) -> Int? {
        lock.withLock { pagesByAccount[accountID] }
    }

    /// success = 本轮是成功结算（失败轮传 false：只降内存提示，不持久化）。
    /// 成功轮与「已持久化值」比较：失败轮把内存降到 1 后，成功轮的 1 仍会落盘（冷启动收敛）。
    /// 快照与写 defaults 在同一临界区：并发 set 两个账号时落盘快照不缺项。
    func set(_ pages: Int, for accountID: String, success: Bool) {
        lock.withLock {
            pagesByAccount[accountID] = pages
            guard success, let defaults, persisted[accountID] != pages else { return }
            persisted[accountID] = pages
            defaults.set(persisted, forKey: Self.defaultsKey)
        }
    }
}

/// projects 单页解码结果（响应字节命中缓存时整份复用）。
struct ProjectsPage: Sendable {
    let projects: [PagesProject]
    let totalPages: Int
}

/// key → 上次响应字节 + 解码结果。字节相同（memcmp）直接复用——JSONDecoder 确定性解码下
/// 相同字节必得相同结果，语义不变；轮询绝大多数 tick 响应不变，一轮全量 projects 的
/// 解码曾是关闭档 CPU 的大头。键以 NUL 连接（hex id/项目名/部署 id 不含 NUL，不会撞键）。
/// 每键只留最新一份；条目数超上限整体清空兜底（日志键随失败部署增长）。
final class DecodeCache<Value: Sendable>: @unchecked Sendable {
    private struct Entry {
        let data: Data
        let value: Value
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var hits = 0
    private var misses = 0
    private let maxEntries: Int

    init(maxEntries: Int = 128) {
        self.maxEntries = maxEntries
    }

    /// 命中/未命中计数（加锁读：测试断言「响应不变时不重复解码」用）。
    func stats() -> (hits: Int, misses: Int) {
        lock.withLock { (hits, misses) }
    }

    func value(forKey key: String, data: Data, decode: (Data) throws -> Value) rethrows -> Value {
        lock.lock()
        if let entry = entries[key], entry.data == data {
            hits += 1
            let value = entry.value
            lock.unlock()
            return value
        }
        lock.unlock()
        let value = try decode(data)
        lock.lock()
        // 只在新增键时触发上限清空：同键覆盖（响应变化）不该顺带清掉其余条目。
        if entries[key] == nil, entries.count >= maxEntries { entries.removeAll() }
        entries[key] = Entry(data: data, value: value)
        misses += 1
        lock.unlock()
        return value
    }
}

/// Cloudflare 列表响应的 result_info（翻页只认 total_pages）。
struct PageInfo: Decodable {
    let page: Int
    let totalPages: Int
    enum CodingKeys: String, CodingKey { case page, totalPages = "total_pages" }
}
