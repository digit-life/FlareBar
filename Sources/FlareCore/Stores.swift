import Foundation
import Observation

/// 账号条目：account_id 一等键 + token 存放于 Keychain，内存只留已解密副本。
public struct StoredAccount: Sendable, Hashable {
    public enum State: Sendable, Hashable {
        case upToDate
        case tokenInvalid
    }

    public let account: CloudflareAccount
    public var state: State
    /// `upToDate` 时必须为 nil；失效时区分 401 / 读 403。
    public var credentialFailure: CredentialFailure?

    public var isCredentialInvalid: Bool { state == .tokenInvalid }

    public init(account: CloudflareAccount, state: State = .upToDate, credentialFailure: CredentialFailure? = nil) {
        self.account = account
        self.state = state
        self.credentialFailure = state == .upToDate ? nil : credentialFailure
    }
}

/// 「可用凭据」查询结果：凭据或三类不可用原因。
/// 「这个账号现在能用吗」的判定单源——轮询、变更编排、外部意图入口共用，不再各写一遍谓词。
public enum UsableCredential: Sendable, Equatable {
    /// 可用：带发出请求时的凭据快照（结果入账前经 `AccountStore.isCurrent` / `settle` 判定）。
    case available(CredentialAttempt)
    /// 账号未入列（未恢复 / 已撤销）。
    case missingAccount
    /// 已标记失效（401/403），需重录；带失效原因，呈现与设置页 `TokenOnboarding` 同源。
    case tokenInvalid(CredentialFailure)
    /// 在列但没有内存 token 副本。
    case missingToken
}

/// 存储里读出的一条凭据（启动恢复与首轮预取共用）。
public struct StoredCredential: Sendable, Hashable {
    public let id: String
    public let token: String

    public init(id: String, token: String) {
        self.id = id
        self.token = token
    }
}

/// 一次异步请求发出时的凭据快照：token + 凭据代际。
/// 「结果是否仍属于当前凭据」只经 `AccountStore.isCurrent` / `settle` 判定；
/// 导航代际（`ExternalIntentRouter`）不进入这里。
public struct CredentialAttempt: Sendable, Hashable {
    public let accountID: String
    public let token: String
    let generation: Int

    init(accountID: String, token: String, generation: Int) {
        self.accountID = accountID
        self.token = token
        self.generation = generation
    }
}

/// 多账号账本：引导添加 token（验证 + 按账号落 Keychain）、启动恢复、撤销。
@MainActor
@Observable
public final class AccountStore {
    private let tokenStore: TokenStore
    private let api: CloudflareAPI
    private let log: any FlareLogging

    public private(set) var accounts: [StoredAccount] = []
    /// accountID -> token 内存副本（来源 Keychain），轮询取用。
    private var tokens: [String: String] = [:]
    /// 凭据代际：每次录入（含相同 token 再录）取全局单调递增的新值，撤销删除；与导航代际无关。
    /// 全局单调保证「撤销 → 相同 token 再录」不会让旧快照重新成为当前。
    private var credentialGeneration: [String: Int] = [:]
    private var nextCredentialGeneration = 1

    /// 启动预取在主线程外构造快照时用（`PollingEngine.start`）。
    var credentialGenerations: [String: Int] { credentialGeneration }

    /// 启动恢复进行中：从 `beginRestore()` 到 `restore(credentials:)` 返回为止。
    /// 这段时间里「有没有已保存的 token」还不知道，`credentialsBlocked` 不得判成「未录入」。
    public private(set) var isRestoring = false

    /// 启动握手的同步起点（`PollingEngine.start` 调用）：凭据还在后台线程读取时就要先标上。
    public func beginRestore() {
        isRestoring = true
    }

    /// 账本条目变化后回调（单个/全部撤销，以及 restore 提交——含空凭据早退）。
    /// `AccountScope` 挂在这里把指向已消失账号的 filter 回落到 `.all`，
    /// AppModel 不必在 revoke / start / waitUntilRestored 手动 sanitize。
    public var onAccountsPruned: (() -> Void)?

    public convenience init(tokenStore: TokenStore, api: CloudflareAPI) {
        self.init(tokenStore: tokenStore, api: api, log: OSFlareLogger(category: "token"))
    }

    init(tokenStore: TokenStore, api: CloudflareAPI, log: any FlareLogging) {
        self.tokenStore = tokenStore
        self.api = api
        self.log = log
    }

    /// 引导入口：验证 token 并对 GET /accounts 返回的每个账号各存一条。
    /// 返回该 token 覆盖的全部账号（含已录入），供 UI 确认接入。
    /// 任一 account id 不是 32 位 hex → 抛 `InvalidAccountIDError`，整个 token 不落 Keychain。
    /// 多账号中途 Keychain 写失败（第 k 个）→ 抛错并回滚本次已写的内存状态：
    /// 账本行状态、内存 tokens、代际全部撤销，`hasAnyToken` 与账本保持同键——
    /// 否则 tokens 有值而账本无行（hasAnyToken=true 且 usableAccounts 为空），菜单既无可用账号也不给引导。
    /// 已写入 Keychain 的条目不回删：token 已通过验证，下次启动 restore 会把它们接回账本；
    /// 表单内报错后重试即可。循环内没有 await，写入与回滚对 MainActor 是原子的。
    @discardableResult
    public func addToken(_ rawToken: String) async throws -> [CloudflareAccount] {
        log.info(TokenFlowLog.verificationStarted())
        do {
            let trimmed = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw CloudflareError.tokenInvalid }
            let fetched = try await api.verifyToken(trimmed)
            let malformed = fetched.map(\.id).filter { !CloudflareAccount.isValidID($0) }
            guard malformed.isEmpty else { throw InvalidAccountIDError(accountIDs: malformed) }
            var added: [CloudflareAccount] = []
            var undo: [() -> Void] = []
            for account in fetched {
                // 重录 token 即视为重新验证通过：清掉 tokenInvalid，恢复轮询
                if let index = accounts.firstIndex(where: { $0.account.id == account.id }) {
                    let previousState = accounts[index].state
                    let previousFailure = accounts[index].credentialFailure
                    undo.append { [weak self] in
                        self?.accounts[index].state = previousState
                        self?.accounts[index].credentialFailure = previousFailure
                    }
                    accounts[index].state = .upToDate
                    accounts[index].credentialFailure = nil
                } else {
                    added.append(account)
                }
                let id = account.id
                let previousToken = tokens[id]
                let previousGeneration = credentialGeneration[id]
                undo.append { [weak self] in
                    self?.tokens[id] = previousToken
                    self?.credentialGeneration[id] = previousGeneration
                }
                do {
                    try tokenStore.save(token: trimmed, accountID: id)
                } catch {
                    for step in undo.reversed() { step() }
                    throw error
                }
                bumpCredentialGeneration(for: id)
                tokens[id] = trimmed
            }
            for account in added {
                accounts.append(StoredAccount(account: account))
            }
            log.info(TokenFlowLog.verificationSucceeded(accountCount: fetched.count))
            return fetched
        } catch let failure as TokenVerificationFailure {
            log.error(TokenFlowLog.httpFailure(status: failure.status, cloudflareCode: failure.cloudflareCode))
            throw failure.underlying
        } catch {
            log.error(TokenFlowLog.verificationFailed(error))
            throw error
        }
    }

    /// 启动恢复：对本 app 写入过的（`TokenStore` 索引内）每个 account_id 反查 /accounts 拿名称并验证。
    /// 格式非法的 id 直接跳过（不读 token、不打网络、不入列），避免轮询触发 Cloudflare 7003。
    /// 只有 401/403 才标 tokenInvalid（tick 会跳过该账号，直到重新录入 token）；
    /// 离线/限流等瞬时错误不否定凭据——账号以 id 占位入列，tick 照常轮询报错。
    /// token 有效但 /accounts 列表不含该账号：保守保留 Keychain 条目——
    /// accounts() 不翻页，多账号 token 的后页账号会被误判成「已消失」。
    /// 提交时与并发修改合并：网络等待期间 addToken/revoke 可能已改账本，
    /// 以账本现有条目优先，restore 只补缺；已从 Keychain 索引消失的（撤销）不再回来。
    public func restore() async {
        beginRestore()
        await restore(credentials: storedCredentials())
    }

    /// 读出可恢复的 (account_id, token)：只读索引内、格式合法、token 非空的条目。
    /// 启动时读一次，restore 与首轮 projects 预取共用，Keychain 不读两遍。
    /// 批量读瞬时失败（如个别条目 ACL 拒绝）回退逐条：一条失败只丢一条，其余照常恢复。
    public func storedCredentials() -> [StoredCredential] {
        Self.readCredentials(from: tokenStore)
    }

    /// 启动专用：不经主线程读凭据（Keychain 是 securityd XPC，启动时主线程要建状态栏/面板）。
    /// 与 `storedCredentials()` 同语义，只是可在任意线程调用。
    public nonisolated func storedCredentialsOffMain() -> [StoredCredential] {
        Self.readCredentials(from: tokenStore)
    }

    /// bulk 优先、逐条兜底的统一读取。TokenStore 是 Sendable，可在任意线程调用。
    private nonisolated static func readCredentials(from store: any TokenStore) -> [StoredCredential] {
        if let credentials = try? store.allCredentials() {
            return credentials.filter { CloudflareAccount.isValidID($0.id) }
        }
        guard let ids = try? store.allAccountIDs() else { return [] }
        return ids.compactMap { id in
            guard CloudflareAccount.isValidID(id),
                  let token = try? store.token(for: id), !token.isEmpty else { return nil }
            return StoredCredential(id: id, token: token)
        }
    }

    public func restore(credentials candidates: [StoredCredential]) async {
        defer { isRestoring = false }
        defer { onAccountsPruned?() }
        guard !candidates.isEmpty else { return }
        // /accounts 校验按 token 去重后并发（同一 token 覆盖多账号只问一次），按存储顺序入列。
        var uniqueTokens: [String] = []
        for candidate in candidates where !uniqueTokens.contains(candidate.token) {
            uniqueTokens.append(candidate.token)
        }
        struct TokenOutcome: Sendable {
            let token: String
            let result: Result<[CloudflareAccount], Error>
        }
        let api = self.api
        // 使用具名 struct 替代 (String, Result<...>) 元组，避免 Swift 6.4 -O 下 TaskGroup 误读字段
        let fetched = await withTaskGroup(of: TokenOutcome.self) { group in
            for token in uniqueTokens {
                group.addTask {
                    do { return TokenOutcome(token: token, result: .success(try await api.accounts(token: token))) }
                    catch { return TokenOutcome(token: token, result: .failure(error)) }
                }
            }
            var byToken: [String: Result<[CloudflareAccount], Error>] = [:]
            for await outcome in group { byToken[outcome.token] = outcome.result }
            return byToken
        }
        var restoredByID: [String: StoredAccount] = [:]
        for candidate in candidates {
            let id = candidate.id
            // 等待期间该账号被重录过（addToken 已写新 token 且验证入列）：
            // 内存 token 与条目以账本为准，restore 不得把旧 token 写回去
            guard !accounts.contains(where: { $0.account.id == id }) else { continue }
            switch fetched[candidate.token] {
            case .success(let list):
                if let account = list.first(where: { $0.id == id }) {
                    tokens[id] = candidate.token
                    restoredByID[id] = StoredAccount(account: account)
                }
                // fetched 里没有：不入列（tick 拉不到它），条目留待下次确认
            case .failure(let error):
                tokens[id] = candidate.token
                if let failure = (error as? CloudflareError)?.credentialFailure {
                    restoredByID[id] = StoredAccount(
                        account: CloudflareAccount(id: id, name: id),
                        state: .tokenInvalid,
                        credentialFailure: failure
                    )
                } else {
                    restoredByID[id] = StoredAccount(account: CloudflareAccount(id: id, name: id))
                }
            case .none:
                tokens[id] = candidate.token
                restoredByID[id] = StoredAccount(account: CloudflareAccount(id: id, name: id))
            }
        }
        // 提交时与并发修改合并：网络等待期间 addToken/revoke 可能已改账本，
        // 以账本现有条目优先，restore 只补缺；已从 Keychain 索引消失的（撤销）不再回来。
        let liveIDs = Set(accounts.map(\.account.id))
        let freshIndex = (try? tokenStore.allAccountIDs()).map(Set.init)
        var merged = freshIndex.map { fresh in
            accounts.filter { fresh.contains($0.account.id) }
        } ?? accounts
        for candidate in candidates
        where !liveIDs.contains(candidate.id) && (freshIndex?.contains(candidate.id) ?? true) {
            if let entry = restoredByID[candidate.id] { merged.append(entry) }
        }
        accounts = merged
        // 账本与内存 token 保持同键：撤销竞态下不残留已撤销账号的 token 副本
        let mergedIDs = Set(merged.map(\.account.id))
        tokens = tokens.filter { mergedIDs.contains($0.key) }
    }

    /// 撤销单个账号（删除 Keychain 条目 + 内存副本）。
    /// Keychain 删除失败不静默（`try?` 曾把失败吞掉：内存账本已删，下次 restore 会把账号复活）：
    /// 内存账本照常清理（轮询立即停），失败按项目日志风格记录并返回给调用方透出设置页；
    /// nil = 撤销完全生效。
    @discardableResult
    public func revoke(accountID: String) -> (any Error)? {
        accounts.removeAll { $0.account.id == accountID }
        tokens[accountID] = nil
        credentialGeneration[accountID] = nil
        let failure: (any Error)?
        do {
            try tokenStore.delete(accountID: accountID)
            failure = nil
        } catch {
            log.error(TokenFlowLog.keychainDeleteFailed(accountID: accountID, error: error))
            failure = error
        }
        onAccountsPruned?()
        return failure
    }

    /// 撤销全部（Phase 1 验收「撤 token → 状态点变灰」走这里）。
    /// 同时清理存储索引里未进内存的 id（恢复时读取失败或格式非法），撤销后不留任何待读条目。
    /// 删除失败不静默：照常尝试其余条目并清空内存账本，失败记日志；返回首个失败（nil = 全部生效）。
    @discardableResult
    public func revokeAll() -> (any Error)? {
        let stored = (try? tokenStore.allAccountIDs()) ?? []
        var firstFailure: (any Error)?
        for id in Set(tokens.keys).union(stored) {
            do {
                try tokenStore.delete(accountID: id)
            } catch {
                log.error(TokenFlowLog.keychainDeleteFailed(accountID: id, error: error))
                if firstFailure == nil { firstFailure = error }
            }
        }
        accounts.removeAll()
        tokens.removeAll()
        credentialGeneration.removeAll()
        onAccountsPruned?()
        return firstFailure
    }

    public func token(for accountID: String) -> String? {
        tokens[accountID]
    }

    /// 「这个账号现在能用吗」：返回凭据或三类不可用原因（无账号 / 失效 / 无 token）。
    public func usableCredential(for accountID: String) -> UsableCredential {
        guard let stored = accounts.first(where: { $0.account.id == accountID }) else {
            return .missingAccount
        }
        if stored.state == .tokenInvalid { return .tokenInvalid(stored.credentialFailure ?? .tokenInvalid) }
        guard let token = tokens[accountID] else { return .missingToken }
        return .available(CredentialAttempt(
            accountID: accountID,
            token: token,
            generation: credentialGeneration[accountID] ?? 0
        ))
    }

    /// 无条件标失效。产品路径只经 `settle(_:failure:)`（过期快照不得否定新凭据）。
    func markInvalid(accountID: String, failure: CredentialFailure) {
        if let index = accounts.firstIndex(where: { $0.account.id == accountID }) {
            accounts[index].state = .tokenInvalid
            accounts[index].credentialFailure = failure
        }
    }

    /// 发出请求时捕获：仅账号当前可用时有快照。
    public func attempt(for accountID: String) -> CredentialAttempt? {
        guard case .available(let attempt) = usableCredential(for: accountID) else { return nil }
        return attempt
    }

    /// 快照是否仍是该账号当前凭据（token 与代际都未变）。撤销 / 重录后为 false。
    public func isCurrent(_ attempt: CredentialAttempt) -> Bool {
        tokens[attempt.accountID] == attempt.token
            && (credentialGeneration[attempt.accountID] ?? 0) == attempt.generation
    }

    /// 凭据失败结算：仅当前快照才标失效。过期的 401/403 不得否定新凭据。
    @discardableResult
    public func settle(_ attempt: CredentialAttempt, failure: CredentialFailure) -> Bool {
        guard isCurrent(attempt) else { return false }
        markInvalid(accountID: attempt.accountID, failure: failure)
        return true
    }

    private func bumpCredentialGeneration(for accountID: String) {
        credentialGeneration[accountID] = nextCredentialGeneration
        nextCredentialGeneration += 1
    }

    public var hasAnyToken: Bool {
        !tokens.isEmpty
    }

    /// 当前可用（在列、未失效、有 token）的账号——新建项目的账号候选等共用。
    public var usableAccounts: [StoredAccount] {
        accounts.filter { stored in
            if case .available = usableCredential(for: stored.account.id) { return true }
            return false
        }
    }

    /// 至少有一个未失效账号——多账号时单个 401 不该把整个面板锁进重录表单。
    public var hasValidToken: Bool {
        !usableAccounts.isEmpty
    }

    /// 已入列账号全部失效（无账号不算）。
    /// 没有任何可用凭据（未录入或已入列账号全部失效）：菜单栏灰点 + 面板引导重录的唯一判定。
    /// 恢复进行中不算阻断：结果未知时不能把已配置的用户引去重新录入。
    public var credentialsBlocked: Bool {
        !isRestoring && (!hasAnyToken || allAccountsInvalid)
    }

    public var allAccountsInvalid: Bool {
        !accounts.isEmpty && accounts.allSatisfy { $0.state == .tokenInvalid }
    }
}

/// 项目数据仓：accountID -> [PagesProject]，驱动状态点与（1b 的）面板列表。
@MainActor
@Observable
public final class ProjectStore {
    public private(set) var projectsByAccount: [String: [PagesProject]] = [:]
    public private(set) var lastUpdated: Date?
    /// 每个账号最近一次成功 projects 刷新。失败账号不得借用其他账号的时间。
    public private(set) var lastUpdatedByAccount: [String: Date] = [:]
    /// 最近一轮轮询错误（token 失效 / 限流 / 离线 / API），nil = 正常。
    public private(set) var lastError: CloudflareError?
    /// 每个账号最近一次 projects 拉取的非凭据失败（限流 / 离线 / API）；该账号下一次成功即清除。
    /// 与全局 `lastError` 不同：多账号部分失败时全局错误会被成功的账号清掉，这里仍然留着失败账号的原因。
    public private(set) var lastErrorByAccount: [String: CloudflareError] = [:]

    /// 列表真正写入后回调（相等短路不触发）。部署通知 ingest 挂这里，不绑 lastUpdated。
    public var onProjectsCommitted: ((String, [PagesProject]) -> Void)?
    /// 账号项目被清掉（撤销 / 凭据失效）。
    public var onAccountCleared: ((String) -> Void)?
    /// 整表清空，等价 forgetAll。
    public var onReset: (() -> Void)?

    public init() {}

    public func replace(accountID: String, projects: [PagesProject]) {
        let now = Date()
        // 轮询绝大多数 tick 数据不变：相等就不写。字典下标赋值走 _modify，@Observable 不做相等去重，
        // 不拦会让列表/状态点/Widget 每轮全量失效。
        if projectsByAccount[accountID] != projects {
            projectsByAccount[accountID] = projects
            onProjectsCommitted?(accountID, projects)
        }
        lastUpdated = now
        lastUpdatedByAccount[accountID] = now
        if lastErrorByAccount[accountID] != nil {
            lastErrorByAccount[accountID] = nil
        }
    }

    /// 轮末统一结算本轮错误；nil = 本轮全部成功。
    public func setLastError(_ error: CloudflareError?) {
        lastError = error
    }

    /// 记录某个账号本轮拉取失败。值没变不写（轮询每轮都会来一次，不拦会让读它的视图每轮失效）。
    public func setError(_ error: CloudflareError, accountID: String) {
        if lastErrorByAccount[accountID] != error {
            lastErrorByAccount[accountID] = error
        }
    }

    public var allProjects: [PagesProject] {
        projectsByAccount.values.flatMap { $0 }
    }

    /// 菜单栏聚合点：只按各项目最新生产部署算 worst-status。
    public var worstStatus: HealthStatus {
        WorstStatus.worst(over: allProjects)
    }

    /// 升频条件：任一项目最新生产部署进行中（latest_stage.status == active，
    /// 含 queued/initialize/clone_repo/build 各阶段——它们的 status 都是 active）。
    /// 1a 只拉 projects 列表，canonical_deployment 即生产；preview 构建升频留给 1b 拉详情后扩展。
    public var hasDeploymentInFlight: Bool {
        allProjects.contains(where: { project in
            project.canonicalDeployment?.latestStage?.status == .active
        })
    }
    public func reset() {
        projectsByAccount.removeAll()
        lastUpdated = nil
        lastUpdatedByAccount.removeAll()
        lastError = nil
        lastErrorByAccount.removeAll()
        onReset?()
    }

    /// 撤销账号时清理其项目数据（否则残留数据继续参与 worst-status）。
    public func clear(accountID: String) {
        projectsByAccount[accountID] = nil
        lastUpdatedByAccount[accountID] = nil
        lastErrorByAccount[accountID] = nil
        onAccountCleared?(accountID)
    }
}
