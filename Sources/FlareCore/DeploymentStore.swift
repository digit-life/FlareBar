import Foundation
import Observation

/// 详情面板数据仓：当前选中项目的部署历史（Production/Preview 双 tab）+ 失败日志缓存。
/// 面板打开且选中项目时由 PollingEngine 驱动刷新；面板关闭保留最后数据但不请求。
@MainActor
@Observable
public final class DeploymentStore {
    /// 选中项：accountID 一等键延续多账号模型。
    public struct Selection: Sendable, Hashable {
        public let accountID: String
        public let projectName: String

        public init(accountID: String, projectName: String) {
            self.accountID = accountID
            self.projectName = projectName
        }
    }

    public private(set) var selection: Selection?
    /// 选中时的 PagesProject（拖放直传需要 productionBranch 判定生产目标）。
    public private(set) var selectedProject: PagesProject?
    public private(set) var selectedEnvironment: DeploymentEnvironment = .production

    /// 当前 selection + environment 下的部署历史（API 原序 = 新到旧）。
    public private(set) var deployments: [Deployment] = []
    /// 详情是否已加载过一轮（区分「尚未拉取」与「拉到了空列表」——
    /// 全新直传项目 preview tab 就是 0 条，Phase 0 §4）。
    public private(set) var isLoaded = false
    /// 最近一轮详情拉取错误（与 ProjectStore.lastError 分开呈现，面板内显示）。
    public private(set) var lastError: CloudflareError?
    /// 失败部署的日志尾缓存（deploymentID -> 全量行，UI 展示尾部）。
    public private(set) var logsByDeploymentID: [String: [BuildLog]] = [:]
    /// 拉取失败也按行隔离：A 行失败不污染 B 行的展开态。
    public private(set) var logsErrorByDeploymentID: [String: CloudflareError] = [:]
    /// 进行中的回滚/重试目标 id（防连点；刷新时不清，等请求结束）。
    public private(set) var mutatingDeploymentID: String?
    /// 最近一次回滚/重试错误（与 lastError 分开：轮询覆盖 lastError 不应抹掉操作失败）。
    public private(set) var actionError: String?

    /// 详情读取尝试代际：每次 `select`（同值/nil 也算）以及环境真正变化时递增。
    private var detailGeneration = 0
    /// 日志读取尝试代际：仅 Selection 值变化或置 nil 时递增。切 tab 不递增。
    private var logGeneration = 0
    /// 当前 Selection 下各环境最近一次成功的部署列表：切回已看过/已预取的 tab 先显示它再后台刷新。
    /// 每次 `select` 清空；UI 不直接读，不参与 Observation。
    @ObservationIgnored private var cachedByEnvironment: [DeploymentEnvironment: [Deployment]] = [:]
    /// 预取写缓存的代际：每次 `select` 递增，过期预取不写。
    @ObservationIgnored private var cacheGeneration = 0
    /// 同一 deployment 在途日志请求去重（快速展开/收起/再展开只打一次端点）。
    /// 带上 `logGeneration` 与凭据快照：切项目 / 换 token 后同 id 不得复用旧 Task。
    @ObservationIgnored private var logsInFlight: [String: (generation: Int, attempt: CredentialAttempt, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private let api: (any CloudflareAPI)?
    @ObservationIgnored private let accounts: AccountStore?

    public init(api: (any CloudflareAPI)? = nil, accounts: AccountStore? = nil) {
        self.api = api
        self.accounts = accounts
    }

    /// 选中/切换项目。部署数据立即清空防串档；每一次调用都使进行中的详情尝试失效。
    /// Selection 值变化或置 nil 时同时使日志尝试失效；同值再选只清缓存、不丢在途日志。
    /// 产品入口请走 `ProjectSession.open` / `close`：未确认 draft、待确认回滚、重试目标不在这里。
    /// 产品路径只经 `ProjectSession`（离开项目要清的会话态只写在那里）。
    func select(
        _ selection: Selection?, environment: DeploymentEnvironment = .production,
        project: PagesProject? = nil
    ) {
        let previous = self.selection
        self.selection = selection
        selectedProject = selection == nil ? nil : (project ?? selectedProject)
        selectedEnvironment = environment
        deployments = []
        isLoaded = false
        lastError = nil
        logsByDeploymentID = [:]
        logsErrorByDeploymentID = [:]
        // 进行中的回滚/重试锁不因切项目释放：POST 仍在飞，否则可并行打生产。
        actionError = nil
        detailGeneration += 1
        cachedByEnvironment = [:]
        cacheGeneration += 1
        if previous != selection {
            logGeneration += 1
        }
    }

    /// 切 tab：有该环境缓存就先显示（isLoaded = true，随后刷新覆盖），否则清空等加载。
    public func switchEnvironment(_ env: DeploymentEnvironment) {
        guard env != selectedEnvironment else { return }
        selectedEnvironment = env
        if let cached = cachedByEnvironment[env] {
            deployments = cached
            isLoaded = true
        } else {
            deployments = []
            isLoaded = false
        }
        lastError = nil
        // 操作错误属于它发生时的那个 tab：切过去的另一个环境不该顶着一条不相干的红字（它还会盖住这边的轮询错误）
        actionError = nil
        detailGeneration += 1
    }

    /// 预取另一个环境的部署列表进缓存（不动当前显示）。选中项变了或该环境已有数据则丢弃。
    /// 调用时先记代际，再立刻用 `Task.detached` 启动 `fetch`（不等主线程空出来）；HTTP 仍由调用方的闭包发。
    /// `credentialStillCurrent`：凭据快照仍属于当前 token 才写缓存（替换 / 撤销 / 相同 token 再录后丢弃）。
    @discardableResult
    public func prefetch(
        environment: DeploymentEnvironment,
        credentialStillCurrent: @escaping @MainActor () -> Bool = { true },
        _ fetch: @escaping @Sendable () async throws -> [Deployment]
    ) -> Task<Void, Never> {
        let started = cacheGeneration
        let request = Task.detached(operation: fetch)
        return Task {
            guard let list = try? await request.value else { return }
            guard started == cacheGeneration,
                  credentialStillCurrent(),
                  cachedByEnvironment[environment] == nil else { return }
            cachedByEnvironment[environment] = list
        }
    }

    /// 拉当前详情档。调用时先记代际，再立刻用 `Task.detached` 启动 `fetch`；返回在主线程结算的任务。
    /// 同档重叠后完成者胜出；过期结果不写字段。
    /// 结算值：凭据失败（401/403）无论详情代际是否过期都返回给调用方；
    /// 调用方必须经 `AccountStore.settle(attempt)` 入账（不得无条件 `markInvalid`）。其它情况 nil。
    /// 面板写入（成功列表 / lastError）还要 `credentialStillCurrent`：过期凭据不得覆盖当前详情。
    /// 结算任务只在请求被取消时抛出 `CancellationError`（原样，不映射、不写字段）。
    public func loadDetail(
        credentialStillCurrent: @escaping @MainActor () -> Bool = { true },
        _ fetch: @escaping @Sendable () async throws -> [Deployment]
    ) -> Task<CloudflareError?, Error> {
        let started = detailGeneration
        let request = Task.detached(operation: fetch)
        return Task {
            try await completeAttempt(
                started: started,
                current: { detailGeneration },
                credentialStillCurrent: credentialStillCurrent,
                fetch: { try await request.value },
                commit: { list in
                    cachedByEnvironment[selectedEnvironment] = list
                    // 相等值赋值由 @Observable 自身去重（Swift 6.2），轮询数据不变不会触发列表重建
                    deployments = list
                    isLoaded = true
                    lastError = nil
                },
                writeError: { lastError = $0 }
            )
        }
    }

    /// 展开失败部署时拉日志。资格、缓存、在途去重、凭据、代际、失效反馈都在 seam 之后。
    /// 视图 / AppModel 只发起；非失败行、成功缓存命中（含空数组）、无可用凭据不发网络。
    /// 行错误不构成缓存命中：失败后再次展开会重拉。
    ///
    /// 日志代际与凭据快照都在**本方法同步段**捕获。不能等 Task 体再读：MainActor 上 `Task {}`
    /// 在当前回合之后才跑，若中间 `select` 已切项目，后读会把旧项目的日志提交进新面板。
    /// 切项目不 `Task.cancel()`——与 `loadDetail` 相同，以代际丢弃为权威。
    /// 在途去重键 = (id, 日志代际, 凭据快照)：token 替换 / 再录后再展开会发新请求，
    /// 不复用注定被丢弃的旧 Task（否则该行一直停在加载中）。
    @discardableResult
    public func requestLogs(for deployment: Deployment) -> Task<Void, Never>? {
        guard deployment.latestStage?.status == .failure else { return nil }
        guard logsByDeploymentID[deployment.id] == nil else { return nil }
        guard let selection, let api, let accounts,
              let attempt = accounts.attempt(for: selection.accountID)
        else { return nil }
        let generation = logGeneration
        if let existing = logsInFlight[deployment.id],
           existing.generation == generation, existing.attempt == attempt {
            return existing.task
        }

        let projectName = selection.projectName
        let deploymentID = deployment.id
        let task = Task {
            defer {
                if let entry = logsInFlight[deploymentID],
                   entry.generation == generation, entry.attempt == attempt {
                    logsInFlight[deploymentID] = nil
                }
            }
            guard generation == logGeneration else { return }
            do {
                let credentialError = try await loadLogs(
                    for: deploymentID,
                    started: generation,
                    credentialStillCurrent: { accounts.isCurrent(attempt) }
                ) {
                    try await api.buildLogs(
                        token: attempt.token,
                        accountID: attempt.accountID,
                        projectName: projectName,
                        deploymentID: deploymentID
                    )
                }
                if let failure = credentialError?.credentialFailure {
                    accounts.settle(attempt, failure: failure)
                }
            } catch {
                return
            }
        }
        logsInFlight[deploymentID] = (generation, attempt, task)
        return task
    }

    /// 拉指定 deployment 的日志。切 tab 不失效；Selection 值变化或置 nil 才失效。
    /// 产品路径走 `requestLogs`；本方法是代际结算原语。
    /// `started` 缺省为进入本方法时的 `logGeneration`；`requestLogs` 传入发起时的代际。
    /// `credentialStillCurrent`：过期凭据的成功不得入缓存，401/403 不得写行错误（调用方仍 `settle`）。
    @discardableResult
    func loadLogs(
        for deploymentID: String,
        started startedGeneration: Int? = nil,
        credentialStillCurrent: @escaping @MainActor () -> Bool = { true },
        _ fetch: () async throws -> [BuildLog]
    ) async throws -> CloudflareError? {
        try await completeAttempt(
            started: startedGeneration ?? logGeneration,
            current: { logGeneration },
            credentialStillCurrent: credentialStillCurrent,
            fetch: fetch,
            commit: { logs in
                logsByDeploymentID[deploymentID] = logs
                logsErrorByDeploymentID[deploymentID] = nil
            },
            writeError: { logsErrorByDeploymentID[deploymentID] = $0 }
        )
    }

    private func completeAttempt<Value>(
        started: Int,
        current: () -> Int,
        credentialStillCurrent: () -> Bool,
        fetch: () async throws -> Value,
        commit: (Value) -> Void,
        writeError: (CloudflareError) -> Void
    ) async throws -> CloudflareError? {
        func stillOnThisAttempt() -> Bool { started == current() && credentialStillCurrent() }
        let value: Value
        do {
            value = try await fetch()
        } catch let error as CancellationError {
            throw error
        } catch let error as CloudflareError {
            if stillOnThisAttempt() { writeError(error) }
            if error.isCredentialFailure { return error }
            return nil
        } catch {
            if stillOnThisAttempt() {
                writeError(ErrorPresentation.opaqueAPI(from: error))
            }
            return nil
        }
        guard stillOnThisAttempt() else { return nil }
        commit(value)
        return nil
    }

    /// 一次变更的当前面板闸门（不是「POST 有没有发生」——那只能由调用方观察 operation 是否进入）。
    /// - `succeeded`：operation 未抛错，且完成时仍选中 `matching`；调用方据此刷新。
    /// - `failed`：operation 抛错，且完成时仍选中 `matching`；错误已写入 `actionError`（`landed`）。
    /// - `ignored`：槽已被占用（operation 未进入），或完成时已不再选中 `matching`（不写错误）。
    public enum Outcome: Sendable, Equatable {
        case ignored, succeeded, failed

        /// `perform` 是否把失败写进了当前面板的 `actionError`。
        public var landed: Bool { self == .failed }
    }

    /// 唯一变更入口：占用进程级锁 → 跑 operation → 释放锁 → 按完成时的 selection 决定错误写到哪。
    /// 锁不随切项目/环境释放：POST 仍在飞，否则可并行打生产。
    /// 开始时未选中 `matching` 也照样占槽并运行（不动当前面板的 `actionError`）。
    /// 调用方若在闭包外捕获结果/错误，必须原样再抛出——吞掉会被当成成功。
    public func perform(
        matching: Selection,
        deploymentID: String,
        operation: () async throws -> Void
    ) async -> Outcome {
        guard mutatingDeploymentID == nil else { return .ignored }
        mutatingDeploymentID = deploymentID
        if selection == matching { actionError = nil }

        let message: String?
        do {
            try await operation()
            message = nil
        } catch {
            message = ErrorPresentation.action(error)
        }

        mutatingDeploymentID = nil
        guard selection == matching else { return .ignored }
        guard let message else { return .succeeded }
        actionError = message
        return .failed
    }

    /// 升频条件扩展（1a 留给 1b）：选中的详情列表里任一部署进行中（preview 构建也升频）。
    /// 面板关闭/未选中时 deployments 为空 → 不影响关闭档。
    public var hasInFlight: Bool {
        deployments.contains(where: { $0.latestStage?.status == .active })
    }
}
