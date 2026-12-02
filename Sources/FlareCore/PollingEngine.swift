import Foundation

/// 两档轮询（roadmap Phase 1）：
/// - 面板关闭：60s 低频，只拉 `GET /pages/projects` —— 驱动状态点、通知、token 失效检测；
/// - 面板打开：10s 常规详情频率；有进行中的生产部署时升到 5s。
/// 限流预算（Phase 0 §3）：每轮请求数 = 各账号项目页数之和（每页 10 个）+ 详情 1 个；小账号（N=20 ≈ 14 req/min）
/// 远低于 1200/300s 的配额，项目多的账号由 `interval` 的请求量下限自动拉长间隔（见 `maxBudgetShare`）。
@MainActor
public final class PollingEngine {
    public enum PanelState: Sendable, Hashable {
        case open
        case closed
    }

    public static let closedInterval: Duration = .seconds(60)
    public static let openInterval: Duration = .seconds(10)
    public static let activeDeploymentInterval: Duration = .seconds(5)
    /// Cloudflare API 限流：每用户 1200 请求 / 300 秒（Phase 0 §3）——控制台、wrangler、CI 与本应用共用同一份配额。
    public static let rateLimitRequestsPerSecond: Double = 1200.0 / 300.0
    /// 轮询最多占用的限流份额。每轮请求数多到超过它时拉长间隔，而不是把用户的配额吃光。
    public static let maxBudgetShare: Double = 0.25
    /// 被限流而响应没带 Retry-After 时的等待。
    public static let rateLimitedFallback: Duration = .seconds(60)
    /// Retry-After 的上限（限流窗口的长度）：防御离谱的响应头。
    public static let rateLimitedCeiling: Duration = .seconds(300)

    /// 档位纯函数：面板态 × 是否有部署进行中 → 下一轮间隔；再取两个下限里更大的那个：
    /// - 请求量下限：每轮 `requestsPerRound` 个请求，间隔不得短到让轮询占用超过 `maxBudgetShare` 的限流配额；
    /// - 限流等待：上一轮有账号收到 429 时至少等 `rateLimitBackoff`。
    /// roadmap Phase 1「两档轮询」：面板关闭 60s；面板打开 5–10s；「有 active 部署时临时升到 10s」
    /// 的字面义只能落在关闭档（60s 基线升到 10s；打开档本就 ≤10s 无从"升到"），
    /// 故 closed+in-flight=10s；打开档在 5–10s 区间内取活跃端 5s。
    public static func interval(
        panelState: PanelState,
        deploymentInFlight: Bool,
        requestsPerRound: Int = 0,
        rateLimitBackoff: Duration? = nil
    ) -> Duration {
        let tier: Duration
        switch panelState {
        case .closed: tier = deploymentInFlight ? openInterval : closedInterval
        case .open: tier = deploymentInFlight ? activeDeploymentInterval : openInterval
        }
        let budgetFloor = Duration.seconds(
            Double(max(0, requestsPerRound)) / (rateLimitRequestsPerSecond * maxBudgetShare)
        )
        return max(tier, budgetFloor, rateLimitBackoff ?? .zero)
    }

    /// 一轮轮询的请求数：每个账号 ⌈项目数 / 页大小⌉ 页（至少 1 页），面板开着且选中了项目时再加 1 个部署列表请求。
    public static func requestsPerRound(projectCounts: [Int], fetchDetail: Bool) -> Int {
        let pageSize = CloudflareClient.projectsPageSize
        let pages = projectCounts.reduce(0) { $0 + max(1, ($1 + pageSize - 1) / pageSize) }
        return pages + (fetchDetail ? 1 : 0)
    }

    /// 429 之后的等待：有 Retry-After 用它（封顶 `rateLimitedCeiling`），没有或不是正数用 `rateLimitedFallback`。
    static func rateLimitBackoff(retryAfterSeconds: Int?) -> Duration {
        guard let retryAfterSeconds, retryAfterSeconds > 0 else { return rateLimitedFallback }
        return min(.seconds(retryAfterSeconds), rateLimitedCeiling)
    }

    private let api: CloudflareAPI
    private let accounts: AccountStore
    private let projects: ProjectStore
    private let deployments: DeploymentStore
    private let sleep: @Sendable (Duration) async throws -> Void
    /// 已发起过握手。`stop` 不清空，避免二次 `start` 再预取。
    private var started = false
    private var loopTask: Task<Void, Never>?
    private var restoreTask: Task<Void, Never>?
    /// 最近一轮结算出的限流等待：该轮有账号收到 429 时非 nil，下一轮有结算且没有 429 时清掉。
    /// 只影响主循环的下一次睡眠；手动刷新（`tick`）也会更新它——反映的都是「最近一次」的情况。
    private var pendingRateLimitBackoff: Duration?

    public init(
        api: CloudflareAPI,
        accounts: AccountStore,
        projects: ProjectStore,
        deployments: DeploymentStore = DeploymentStore(),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.api = api
        self.accounts = accounts
        self.projects = projects
        self.deployments = deployments
        self.sleep = sleep
    }

    /// 启动预取信封。不公开：匹配与补拉只在引擎内。
    private struct ProjectsPrefetch: Sendable {
        let entries: [(attempt: CredentialAttempt, result: Result<[PagesProject], Error>)]
    }

    /// 同步、幂等。detached 读凭据 + 预取 projects、启动 restore，并持有循环 Task。
    public func start(panelState: @escaping @MainActor () -> PanelState) {
        guard !started else { return }
        started = true
        let accounts = self.accounts
        accounts.beginRestore()
        // 凭据读取（Keychain = securityd XPC）放后台线程：start() 立即返回，
        // 主线程先走完启动流程（建状态栏/面板）；restore 与首轮 projects 预取共用同一份凭据。
        let credentialsTask = Task.detached(priority: .userInitiated) {
            accounts.storedCredentialsOffMain()
        }
        let api = self.api
        // 预取快照的凭据代际取 start 当刻（冷启动为空 → 0）；restore 不改代际，
        // 预取在途期间 addToken / 撤销会改代际，首轮即判过期并重拉。
        let generations = accounts.credentialGenerations
        let prefetch = Task.detached(priority: .userInitiated) {
            // 空凭据进来零网络（fetchProjects 空组即返），首轮 settle 空集 ≡ 无目标。
            let attempts = (await credentialsTask.value).map {
                CredentialAttempt(accountID: $0.id, token: $0.token, generation: generations[$0.id] ?? 0)
            }
            return await Self.prefetchProjects(api: api, attempts: attempts)
        }
        restoreTask = Task { [accounts] in
            await accounts.restore(credentials: await credentialsTask.value)
        }
        loopTask = Task { [weak self] in
            guard let self else { return }
            await self.restoreTask?.value
            let prefetched = await prefetch.value
            await self.run(panelState: panelState, prefetched: prefetched)
        }
    }

    /// 取消内部循环。不取消 restore，不清空已 start 旗。
    public func stop() {
        loopTask?.cancel()
    }

    /// 等待 restore 完成。从未 `start` 则立即返回；不在此处补 `start`。
    public func waitUntilRestored() async {
        await restoreTask?.value
    }

    /// 单轮刷新：所有已录入账号的 projects 并发拉取（请求数不变，等待从 Σ 降为 max）。
    /// 错误在轮末按账号顺序结算：token 失效优先呈现（账号同时标记 tokenInvalid），成功账号照常入库，不因其他账号失败中断。
    /// fetchDetail = 面板打开且选中项目时同时拉详情（deployments）——与 projects 并发，选中项目不必等全部账号翻页。
    public func tick(fetchDetail: Bool = false) async {
        let targets = pollTargets()
        async let detail: Void = fetchDetail ? refreshDetail() : ()
        let results = await Self.fetchProjects(api: api, targets: targets)
        apply(Array(zip(targets, results)))
        await detail
    }

    private func pollTargets() -> [CredentialAttempt] {
        accounts.accounts.compactMap { stored in
            accounts.attempt(for: stored.account.id)
        }
    }

    private nonisolated static func fetchProjects(
        api: CloudflareAPI, targets: [CredentialAttempt]
    ) async -> [Result<[PagesProject], Error>] {
        struct IndexedOutcome: Sendable {
            let index: Int
            let result: Result<[PagesProject], Error>
        }
        // 使用具名 struct 替代 (Int, Result<...>) 元组，避免 Swift 6.4 -O 下 TaskGroup 误读索引
        return await withTaskGroup(of: IndexedOutcome.self) { group in
            for (index, target) in targets.enumerated() {
                group.addTask {
                    do {
                        return IndexedOutcome(
                            index: index,
                            result: .success(try await api.projects(token: target.token, accountID: target.accountID))
                        )
                    } catch {
                        return IndexedOutcome(index: index, result: .failure(error))
                    }
                }
            }
            var ordered = [Result<[PagesProject], Error>](
                repeating: .failure(CloudflareError.offline), count: targets.count
            )
            for await outcome in group { ordered[outcome.index] = outcome.result }
            return ordered
        }
    }

    private nonisolated static func prefetchProjects(
        api: CloudflareAPI, attempts: [CredentialAttempt]
    ) async -> ProjectsPrefetch {
        let results = await fetchProjects(api: api, targets: attempts)
        return ProjectsPrefetch(entries: Array(zip(attempts, results)))
    }

    private func apply(_ results: [(attempt: CredentialAttempt, result: Result<[PagesProject], Error>)]) {
        var hadInvalid = false
        var firstError: CloudflareError?
        var firstCredential: CloudflareError?
        var anySuccess = false
        var anySettled = false
        var anyCancelled = false
        var roundBackoff: Duration?
        for (attempt, result) in results {
            // 轮次在途期间账号被撤销或重新录入 token（含相同 token 再录）：这份结果已不属于当前凭据，丢弃。
            guard accounts.isCurrent(attempt) else { continue }
            switch result {
            case .success(let list):
                projects.replace(accountID: attempt.accountID, projects: list)
                anySuccess = true
            case .failure(let error as CloudflareError):
                if let failure = error.credentialFailure {
                    accounts.settle(attempt, failure: failure)
                    projects.clear(accountID: attempt.accountID)
                    hadInvalid = true
                    if firstCredential == nil { firstCredential = error }
                } else {
                    projects.setError(error, accountID: attempt.accountID)
                    if case .rateLimited(let retryAfterSeconds) = error {
                        roundBackoff = max(
                            roundBackoff ?? .zero, Self.rateLimitBackoff(retryAfterSeconds: retryAfterSeconds)
                        )
                    }
                    if firstError == nil { firstError = error }
                }
            case .failure(is CancellationError):
                // 轮询任务被取消：跳过该条目继续结算其余结果，
                // 不把退出瞬间的取消误记成「网络不可达」
                anyCancelled = true
                continue
            case .failure:
                projects.setError(.offline, accountID: attempt.accountID)
                if firstError == nil {
                    firstError = .offline
                }
            }
            anySettled = true
        }
        // 整轮都是取消（stop() 打断）：没有新信息，保留上一轮的全局错误。
        if anyCancelled, !anySettled { return }
        pendingRateLimitBackoff = roundBackoff
        // 部分成功：不清全局错误。全员失败时优先呈现限流/离线，避免 401+offline 被误报成「全部 token 失效」。
        if anySuccess {
            projects.setLastError(nil)
        } else if let firstError {
            projects.setLastError(firstError)
        } else if hadInvalid {
            projects.setLastError(firstCredential ?? .tokenInvalid)
        } else {
            projects.setLastError(nil)
        }
    }

    /// 只拉当前选中项目的详情档（选项目 / 切环境：用户在等的只有这一页，不连带全账号 projects 翻页）。
    public func refreshDetail() async {
        await startDetailRefresh()?.value
    }

    /// 同步记代际并立刻发出详情请求（不等主线程空出来——调用方随后可能要建面板），
    /// 返回在主线程结算的任务。期间切项目/切环境，结果按代际作废。
    @discardableResult
    public func startDetailRefresh() -> Task<Void, Never>? {
        guard let (selection, attempt) = detailCredential() else { return nil }
        let settle = deployments.loadDetail(
            credentialStillCurrent: { [accounts] in accounts.isCurrent(attempt) },
            Self.deploymentsFetch(api: api, token: attempt.token, selection: selection, environment: deployments.selectedEnvironment)
        )
        return Task {
            do {
                let tokenInvalid = try await settle.value
                if let failure = tokenInvalid?.credentialFailure {
                    accounts.settle(attempt, failure: failure)
                }
            } catch {
                return
            }
        }
    }

    /// 打开项目时顺带预取另一个环境（1 次请求/次打开，不进轮询）：切 tab 立即有内容，随后照常刷新。
    /// 与 `startDetailRefresh` 一样同步发出请求。
    @discardableResult
    public func startAlternateEnvironmentPrefetch() -> Task<Void, Never>? {
        guard let (selection, attempt) = detailCredential() else { return nil }
        let env: DeploymentEnvironment = deployments.selectedEnvironment == .production ? .preview : .production
        return deployments.prefetch(
            environment: env,
            credentialStillCurrent: { [accounts] in accounts.isCurrent(attempt) },
            Self.deploymentsFetch(api: api, token: attempt.token, selection: selection, environment: env)
        )
    }

    /// 当前选中项目可用的凭据；失效账号与 projects 同策略跳过，不每 10s 重打已知 401。
    private func detailCredential() -> (DeploymentStore.Selection, CredentialAttempt)? {
        guard let selection = deployments.selection,
              let attempt = accounts.attempt(for: selection.accountID)
        else { return nil }
        return (selection, attempt)
    }

    /// 参数在调用方的同一主线程回合内取定；store 负责立刻在后台启动它。
    private nonisolated static func deploymentsFetch(
        api: CloudflareAPI, token: String, selection: DeploymentStore.Selection, environment: DeploymentEnvironment
    ) -> @Sendable () async throws -> [Deployment] {
        {
            try await api.deployments(
                token: token,
                accountID: selection.accountID,
                projectName: selection.projectName,
                environment: environment
            )
        }
    }

    /// 首轮：用启动预取结算；恢复后才出现/token 变了的账号当场补拉。
    private func settle(_ prefetch: ProjectsPrefetch, fetchDetail: Bool) async {
        let targets = pollTargets()
        let missing = targets.filter { target in !prefetch.entries.contains { $0.attempt == target } }
        async let detail: Void = fetchDetail ? refreshDetail() : ()
        let fresh = await Self.fetchProjects(api: api, targets: missing)
        let freshByID = Dictionary(zip(missing.map(\.accountID), fresh), uniquingKeysWith: { first, _ in first })
        let ordered = targets.compactMap { target -> (attempt: CredentialAttempt, result: Result<[PagesProject], Error>)? in
            guard let result = prefetch.entries.first(where: { $0.attempt == target })?.result
                ?? freshByID[target.accountID] else { return nil }
            return (target, result)
        }
        apply(ordered)
        await detail
    }

    /// 轮询主循环。取消（Task.cancel）即退出。
    /// prefetched 非空：首轮用启动预取结算（只认恢复后仍可轮询且 token 一致的账号；漏掉的账号首轮补拉）。
    private func run(
        panelState: @escaping @MainActor () -> PanelState,
        prefetched: ProjectsPrefetch? = nil
    ) async {
        var pending = prefetched
        while !Task.isCancelled {
            let open = panelState() == .open
            if let prefetch = pending {
                pending = nil
                await settle(prefetch, fetchDetail: open)
            } else {
                await tick(fetchDetail: open)
            }
            // 升频条件：生产部署进行中（projects 列表）或详情面板里的部署进行中（含 preview 构建）
            let inFlight = projects.hasDeploymentInFlight || deployments.hasInFlight
            let requests = Self.requestsPerRound(
                projectCounts: pollTargets().map { projects.projectsByAccount[$0.accountID]?.count ?? 0 },
                fetchDetail: open && deployments.selection != nil
            )
            let next = Self.interval(
                panelState: open ? .open : .closed, deploymentInFlight: inFlight,
                requestsPerRound: requests, rateLimitBackoff: pendingRateLimitBackoff
            )
            do {
                try await sleepUntilNext(next)
            } catch {
                return // 取消
            }
        }
    }

    // MARK: 可打断的档位睡眠（面板打开/关闭时立即生效，不等当前睡眠到期）

    private let wakeLock = NSLock()
    nonisolated(unsafe) private var sleepContinuation: CheckedContinuation<Void, Error>?
    nonisolated(unsafe) private var wakeRequested = false

    /// 打断当前档位睡眠，立刻进入下一轮 tick。面板态切换时调用；
    /// 没有睡眠在进行时只记一个待处理标记（下一次睡眠直接放行 = 至多多 tick 一次，无害）。
    public nonisolated func wake() {
        wake(throwing: false)
    }

    private nonisolated func wake(throwing: Bool) {
        wakeLock.lock()
        if let cont = sleepContinuation {
            sleepContinuation = nil
            wakeLock.unlock()
            if throwing {
                cont.resume(throwing: CancellationError())
            } else {
                cont.resume()
            }
        } else {
            wakeRequested = true
            wakeLock.unlock()
        }
    }

    /// 同步注册睡眠延续；返回 true = 注册前已被 wake（调用方直接放行）。
    private nonisolated func installSleepContinuation(_ cont: CheckedContinuation<Void, Error>) -> Bool {
        wakeLock.lock()
        if wakeRequested {
            wakeRequested = false
            wakeLock.unlock()
            return true
        }
        sleepContinuation = cont
        wakeLock.unlock()
        return false
    }

    private nonisolated(unsafe) var sleepGeneration = 0

    private nonisolated func nextSleepGeneration() -> Int {
        wakeLock.lock()
        defer { wakeLock.unlock() }
        sleepGeneration += 1
        return sleepGeneration
    }

    /// 睡 duration，但被 wake()/Task.cancel() 打断时提前返回。
    /// cancel 抛 CancellationError；wake 正常返回（多 tick 无害）。
    private func sleepUntilNext(_ duration: Duration) async throws {
        if consumePendingWake() { return }

        // 计时任务：到点自唤醒。generation 防竞态：被 wake 打断后 defer cancel 与
        // 计时完成可能赛跑，只有当前代计时器才允许补 wake，避免背靠背多余 tick
        let generation = nextSleepGeneration()
        let timer = Task { [weak self] in
            do { try await self?.sleep(duration) } catch { return } // 被打断：不补 wake
            self?.finishSleepTimer(generation: generation)
        }
        defer { timer.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                if installSleepContinuation(cont) {
                    cont.resume()
                }
            }
        } onCancel: {
            self.wake(throwing: true)
        }
    }

    private nonisolated func finishSleepTimer(generation: Int) {
        wakeLock.lock()
        let current = sleepGeneration
        wakeLock.unlock()
        guard generation == current else { return }
        wake(throwing: false)
    }

    private nonisolated func consumePendingWake() -> Bool {
        wakeLock.lock()
        defer { wakeLock.unlock() }
        if wakeRequested {
            wakeRequested = false
            return true
        }
        return false
    }
}
