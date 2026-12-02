import Testing
import Foundation
import Observation
@testable import FlareCore

// 覆盖并发刷新 / 预取 / 去重写入 / 显式 CodingKeys 这一轮改动的可见行为。

private let a1 = "000000000000000000000000000000a1"
private let a2 = "000000000000000000000000000000a2"
private let a3 = "000000000000000000000000000000a3"

private func project(_ id: String, status: StageStatus = .success) -> PagesProject {
    PagesProject(
        id: id, name: "site-\(id)", subdomain: nil, productionBranch: "main", createdOn: nil,
        canonicalDeployment: Deployment(
            id: "d-\(id)", environment: "production", url: nil, aliases: nil,
            latestStage: Stage(name: "deploy", status: status, startedOn: nil, endedOn: nil),
            stages: nil, deploymentTrigger: nil, createdOn: nil, modifiedOn: nil, isSkipped: nil
        )
    )
}

private func deployment(_ id: String, env: String = "production") -> Deployment {
    Deployment(
        id: id, environment: env, url: nil, aliases: nil,
        latestStage: Stage(name: "deploy", status: .success, startedOn: nil, endedOn: nil),
        stages: nil, deploymentTrigger: nil, createdOn: nil, modifiedOn: nil, isSkipped: nil
    )
}

/// Observation onChange 在 willSet 同步触发；用盒子记下是否触发过。
private final class Fired: @unchecked Sendable {
    var value = false
}

@MainActor
private func observe(_ read: () -> Void) -> Fired {
    let fired = Fired()
    withObservationTracking(read) { fired.value = true }
    return fired
}

/// 等条件成立；30s 未成立记失败并返回 false（调用方据此不再放行可能不存在的挂起，避免整套测试卡死）。
/// GitHub-hosted macOS 上并行 `@MainActor` 测试会饿死轮询循环，5s 经常不够。
@MainActor
@discardableResult
private func waitFor(
    _ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation
) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(30)
    while !condition() {
        if ContinuousClock.now > deadline {
            Issue.record("waitFor timed out", sourceLocation: sourceLocation)
            return false
        }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return true
}

// MARK: - 显式 CodingKeys：每个 snake_case 字段都要解到（拼错键会静默变 nil）

struct ExplicitCodingKeysTests {
    @Test func everyDecodedFieldMapsFromSnakeCase() throws {
        let json = #"""
        {"result":[{
          "id":"p1","name":"site","subdomain":"site.pages.dev","production_branch":"main",
          "created_on":"2026-10-01T08:23:31.063184Z",
          "canonical_deployment":{
            "id":"d1","environment":"production","url":"https://d1.site.pages.dev",
            "aliases":["main.site.pages.dev"],
            "latest_stage":{"name":"deploy","status":"failure","started_on":"2026-10-01T08:23:31Z","ended_on":"2026-10-01T08:23:32.5Z"},
            "stages":[{"name":"queued","status":"success","started_on":"2026-10-01T08:23:30Z","ended_on":"2026-10-01T08:23:31Z"}],
            "deployment_trigger":{"type":"github:push","metadata":{"branch":"main","commit_hash":"abc123","commit_message":"fix","commit_dirty":true}},
            "created_on":"2026-10-01T08:23:31Z","modified_on":"2026-10-01T08:23:33Z","is_skipped":false
          }
        }],"result_info":{"page":1,"per_page":10,"total_count":1,"total_pages":1}}
        """#
        let decoded = try FlareJSON.decoder().decode(PagesListEnvelope.self, from: Data(json.utf8))
        #expect(decoded.resultInfo.totalPages == 1)
        let p = try #require(decoded.result.first)
        #expect(p.subdomain == "site.pages.dev")
        #expect(p.productionBranch == "main")
        #expect(p.createdOn != nil)
        let d = try #require(p.canonicalDeployment)
        #expect(d.aliases == ["main.site.pages.dev"])
        #expect(d.latestStage?.status == .failure)
        #expect(d.latestStage?.startedOn != nil)
        #expect(d.latestStage?.endedOn != nil)
        #expect(d.stages?.first?.endedOn != nil)
        #expect(d.deploymentTrigger?.metadata?.branch == "main")
        #expect(d.deploymentTrigger?.metadata?.commitHash == "abc123")
        #expect(d.deploymentTrigger?.metadata?.commitMessage == "fix")
        #expect(d.deploymentTrigger?.metadata?.commitDirty == true)
        #expect(d.createdOn != nil)
        #expect(d.modifiedOn != nil)
        #expect(d.isSkipped == false)
    }
}

// MARK: - 启动恢复：按 token 去重、并发校验、按存储顺序入列

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct RestoreConcurrencyTests {
    @Test func sharedTokenVerifiedOnceAndOrderPreserved() async throws {
        let store = InMemoryTokenStore()
        try store.save(token: "shared", accountID: a1)
        try store.save(token: "shared", accountID: a2)
        try store.save(token: "dead", accountID: a3)
        let api = FakeAPI()
        api.accountsResultByToken = [
            "shared": .success([CloudflareAccount(id: a1, name: "One"), CloudflareAccount(id: a2, name: "Two")]),
            "dead": .failure(CloudflareError.tokenInvalid),
        ]
        // 先存的 token 后返回：入列顺序必须按存储顺序，而不是完成顺序
        api.accountsDelayByToken = ["shared": .milliseconds(50)]
        let accounts = AccountStore(tokenStore: store, api: api)
        await accounts.restore()

        #expect(api.calls.filter { $0.endpoint == "accounts" }.map(\.token).sorted() == ["dead", "shared"])
        #expect(accounts.accounts.map(\.account.id) == [a1, a2, a3])
        #expect(accounts.accounts.map(\.account.name) == ["One", "Two", a3])
        #expect(accounts.accounts.map(\.state) == [.upToDate, .upToDate, .tokenInvalid])
        #expect(accounts.token(for: a2) == "shared")
    }

    @Test func emptyCredentialsMakeNoRequests() async {
        let api = FakeAPI()
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api)
        await accounts.restore(credentials: [])
        #expect(api.calls.isEmpty)
        #expect(accounts.accounts.isEmpty)
    }

    @Test func storedCredentialsSkipsMalformedIDsAndEmptyTokens() throws {
        let store = InMemoryTokenStore()
        try store.save(token: "t1", accountID: a1)
        try store.save(token: "", accountID: a2)
        try store.save(token: "t3", accountID: "a1")
        let accounts = AccountStore(tokenStore: store, api: FakeAPI())
        #expect(accounts.storedCredentials() == [StoredCredential(id: a1, token: "t1")])
    }
}

// MARK: - 相等不写：轮询数据不变时不让列表失效

@MainActor
struct UnchangedDataWriteTests {
    @Test func identicalProjectsDoNotInvalidateListButBumpRefreshTime() {
        let store = ProjectStore()
        store.replace(accountID: a1, projects: [project("p1")])
        let before = store.lastUpdatedByAccount[a1]

        let list = observe { _ = store.projectsByAccount }
        let time = observe { _ = store.lastUpdatedByAccount }
        store.replace(accountID: a1, projects: [project("p1")])
        #expect(!list.value)
        #expect(time.value)
        #expect(store.lastUpdatedByAccount[a1]! >= before!)

        let changed = observe { _ = store.projectsByAccount }
        store.replace(accountID: a1, projects: [project("p1", status: .failure)])
        #expect(changed.value)
        #expect(store.worstStatus == .red)
    }

    @Test func identicalPerAccountErrorDoesNotInvalidateButNewErrorDoes() {
        let store = ProjectStore()
        store.setError(.offline, accountID: a1)
        let same = observe { _ = store.lastErrorByAccount }
        store.setError(.offline, accountID: a1)
        #expect(!same.value)

        let changed = observe { _ = store.lastErrorByAccount }
        store.setError(.rateLimited(retryAfterSeconds: nil), accountID: a1)
        #expect(changed.value)
        #expect(store.lastErrorByAccount[a1] == .rateLimited(retryAfterSeconds: nil))
    }

    @Test func replaceClearsPerAccountErrorWithoutRewritingNil() {
        let store = ProjectStore()
        store.setError(.offline, accountID: a1)
        let cleared = observe { _ = store.lastErrorByAccount }
        store.replace(accountID: a1, projects: [project("p1")])
        #expect(cleared.value)
        #expect(store.lastErrorByAccount[a1] == nil)

        let idle = observe { _ = store.lastErrorByAccount }
        store.replace(accountID: a1, projects: [project("p1")])
        #expect(!idle.value)
    }

    @Test func replaceIdenticalProjectsStillClearsPerAccountError() {
        let store = ProjectStore()
        store.replace(accountID: a1, projects: [project("p1")])
        store.setError(.offline, accountID: a1)
        let cleared = observe { _ = store.lastErrorByAccount }
        store.replace(accountID: a1, projects: [project("p1")])
        #expect(cleared.value)
        #expect(store.lastErrorByAccount[a1] == nil)
    }

    @Test func resetAndClearDropPerAccountErrors() {
        let store = ProjectStore()
        store.setError(.offline, accountID: a1)
        store.setError(.rateLimited(retryAfterSeconds: nil), accountID: a2)
        store.clear(accountID: a1)
        #expect(store.lastErrorByAccount[a1] == nil)
        #expect(store.lastErrorByAccount[a2] == .rateLimited(retryAfterSeconds: nil))
        store.reset()
        #expect(store.lastErrorByAccount.isEmpty)
    }
}

// MARK: - 加载入口：先记代际、立刻后台发出，期间切换则作废

/// 跨线程标记：后台 fetch 置位，主线程忙等读取。
private final class StartedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false
    func raise() { lock.withLock { raised = true } }
    var isRaised: Bool { lock.withLock { raised } }
}

/// 主线程不让出地忙等（最多 5s）：fetch 若被排到主线程上，这里永远等不到。
@MainActor
private func spinUntil(_ flag: StartedFlag) -> Bool {
    let deadline = ContinuousClock.now + .seconds(5)
    while !flag.isRaised, ContinuousClock.now < deadline {}
    return flag.isRaised
}

@MainActor
struct DetailLoaderTests {
    @Test func detailDiscardedAfterReselectInSameTurn() async throws {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: a1, projectName: "a"))
        let settle = store.loadDetail { [deployment("from-a")] }
        store.select(DeploymentStore.Selection(accountID: a1, projectName: "b"))
        _ = try await settle.value
        #expect(store.deployments.isEmpty)
        #expect(!store.isLoaded)
    }

    @Test func detailCredentialFailureSurvivesTabSwitch() async throws {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: a1, projectName: "a"))
        let settle = store.loadDetail { throw CloudflareError.tokenInvalid }
        store.switchEnvironment(.preview)
        let credential = try await settle.value
        // 过期也要把凭据失败交回调用方（标记账号），但不写当前面板错误
        #expect(credential == .tokenInvalid)
        #expect(store.lastError == nil)
    }

    @Test func prefetchDiscardedAfterReselectInSameTurn() async throws {
        let store = DeploymentStore()
        let a = DeploymentStore.Selection(accountID: a1, projectName: "a")
        store.select(a)
        let settle = store.prefetch(environment: .preview) { [deployment("stale", env: "preview")] }
        store.select(a) // 同值重选也清缓存、换代际
        await settle.value
        store.switchEnvironment(.preview)
        #expect(!store.isLoaded)
    }

    @Test func prefetchNeverOverwritesFresherCache() async throws {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: a1, projectName: "a"), environment: .preview)
        _ = try await store.loadDetail { [deployment("fresh", env: "preview")] }.value
        store.switchEnvironment(.production)
        await store.prefetch(environment: .preview) { [deployment("older", env: "preview")] }.value
        store.switchEnvironment(.preview)
        #expect(store.deployments.map(\.id) == ["fresh"])
    }

    @Test func prefetchFailureLeavesNoCache() async {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: a1, projectName: "a"))
        await store.prefetch(environment: .preview) { throw CloudflareError.offline }.value
        store.switchEnvironment(.preview)
        #expect(!store.isLoaded)
        #expect(store.lastError == nil) // 预取失败不污染面板错误
    }

    // 「请求先于面板构建发出」：主线程被占着（建面板）时 fetch 也已在后台开跑
    @Test func detailFetchStartsWhileMainActorIsBusy() async throws {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: a1, projectName: "a"))
        let started = StartedFlag()
        let settle = store.loadDetail {
            started.raise()
            return [deployment("d1")]
        }
        #expect(spinUntil(started))
        _ = try await settle.value
        #expect(store.deployments.map(\.id) == ["d1"])
    }

    @Test func prefetchFetchStartsWhileMainActorIsBusy() async {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: a1, projectName: "a"))
        let started = StartedFlag()
        let settle = store.prefetch(environment: .preview) {
            started.raise()
            return [deployment("p1", env: "preview")]
        }
        #expect(spinUntil(started))
        await settle.value
        store.switchEnvironment(.preview)
        #expect(store.deployments.map(\.id) == ["p1"])
    }
}

// MARK: - PollingEngine：详情与 projects 并发、另一环境预取、启动预取首轮结算

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct ConcurrentPollingTests {
    private func makeAccounts(_ api: FakeAPI, tokens: [String: [String]]) async throws -> AccountStore {
        // tokens: token -> 该 token 覆盖的 account id
        for (token, ids) in tokens {
            api.accountsResultByToken[token] = .success(ids.map { CloudflareAccount(id: $0, name: $0) })
        }
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api)
        for token in tokens.keys.sorted() {
            _ = try await accounts.addToken(token)
        }
        return accounts
    }

    /// 握手用例：只写 TokenStore，不先 addToken，让 restore 入列。
    private func seedAccounts(_ api: FakeAPI, tokens: [String: [String]]) throws -> AccountStore {
        let store = InMemoryTokenStore()
        for (token, ids) in tokens {
            api.accountsResultByToken[token] = .success(ids.map { CloudflareAccount(id: $0, name: $0) })
            for id in ids {
                try store.save(token: token, accountID: id)
            }
        }
        return AccountStore(tokenStore: store, api: api)
    }

    private func startUntil(
        _ engine: PollingEngine,
        panel: PollingEngine.PanelState = .closed,
        until: () -> Bool
    ) async {
        engine.start(panelState: { panel })
        await waitFor(until)
        engine.stop()
    }

    @Test func accountsFetchedConcurrently() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api, tokens: ["tokA": [a1], "tokB": [a2]])
        let projects = ProjectStore()
        api.projectsResult = .success([project("p")])
        api.suspendProjectsFor = [a1, a2]

        let engine = PollingEngine(api: api, accounts: accounts, projects: projects)
        let tick = Task { await engine.tick() }
        // 两个账号的请求同时在途：串行实现里 a2 要等 a1 放行才会发出
        if await waitFor({ api.isProjectsSuspended(a1) && api.isProjectsSuspended(a2) }) {
            #expect(projects.projectsByAccount.isEmpty)
        }
        api.suspendProjectsFor = []
        api.resumeProjects(a1)
        api.resumeProjects(a2)
        await tick.value
        #expect(Set(projects.projectsByAccount.keys) == [a1, a2])
    }

    @Test func detailLandsWhileProjectsStillInFlight() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api, tokens: ["tok": [a1]])
        let projects = ProjectStore()
        let deployments = DeploymentStore()
        deployments.select(DeploymentStore.Selection(accountID: a1, projectName: "site"))
        api.deploymentsResult = .success([deployment("d1")])
        api.projectsResult = .success([project("p1")])
        api.suspendProjectsFor = [a1]

        let engine = PollingEngine(api: api, accounts: accounts, projects: projects, deployments: deployments)
        let tick = Task { await engine.tick(fetchDetail: true) }
        if await waitFor({ api.isProjectsSuspended(a1) && deployments.isLoaded }) {
            // projects 仍挂起，详情已经落地：不再串行等全部账号翻页
            #expect(deployments.deployments.map(\.id) == ["d1"])
            #expect(projects.projectsByAccount[a1] == nil)
        }
        api.suspendProjectsFor = []
        api.resumeProjects(a1)
        await tick.value
        #expect(projects.projectsByAccount[a1]?.map(\.id) == ["p1"])
    }

    @Test func revokeDuringRoundDropsThatAccountsResult() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api, tokens: ["tokA": [a1], "tokB": [a2]])
        let projects = ProjectStore()
        api.projectsResult = .success([project("p")])
        api.suspendProjectsFor = [a2] // a1 先回来，整轮等 a2

        let engine = PollingEngine(api: api, accounts: accounts, projects: projects)
        let tick = Task { await engine.tick() }
        await waitFor { api.isProjectsSuspended(a2) }
        accounts.revoke(accountID: a1)
        projects.clear(accountID: a1)
        api.suspendProjectsFor = []
        api.resumeProjects(a2)
        await tick.value

        // 撤销的账号不能被本轮结果写回（否则继续参与状态点与 Widget）
        #expect(projects.projectsByAccount[a1] == nil)
        #expect(projects.projectsByAccount[a2] != nil)
    }

    @Test func reenteredTokenNotInvalidatedByOldTokensFailure() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api, tokens: ["old": [a1]])
        let projects = ProjectStore()
        api.projectsQueueByAccount = [a1: [.failure(CloudflareError.tokenInvalid)]]
        api.suspendProjectsFor = [a1]

        let engine = PollingEngine(api: api, accounts: accounts, projects: projects)
        let tick = Task { await engine.tick() }
        await waitFor { api.isProjectsSuspended(a1) }
        // 旧 token 的请求在途时重新录入新 token
        api.accountsResultByToken["new"] = .success([CloudflareAccount(id: a1, name: a1)])
        _ = try await accounts.addToken("new")
        api.suspendProjectsFor = []
        api.resumeProjects(a1)
        await tick.value

        #expect(accounts.accounts.first?.state == .upToDate)
        #expect(projects.lastError == nil)
    }

    @Test func reenteredSameTokenDropsInFlightSuccess() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api, tokens: ["tok": [a1]])
        let projects = ProjectStore()
        projects.replace(accountID: a1, projects: [project("prior")])
        api.projectsResult = .success([project("stale")])
        api.suspendProjectsFor = [a1]

        let engine = PollingEngine(api: api, accounts: accounts, projects: projects)
        let tick = Task { await engine.tick() }
        await waitFor { api.isProjectsSuspended(a1) }
        _ = try await accounts.addToken("tok")
        api.suspendProjectsFor = []
        api.resumeProjects(a1)
        await tick.value

        #expect(projects.projectsByAccount[a1]?.map(\.id) == ["prior"])
    }

    @Test func reenteredSameTokenNotInvalidatedByInFlight401() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api, tokens: ["tok": [a1]])
        let projects = ProjectStore()
        api.projectsQueueByAccount = [a1: [.failure(CloudflareError.tokenInvalid)]]
        api.suspendProjectsFor = [a1]

        let engine = PollingEngine(api: api, accounts: accounts, projects: projects)
        let tick = Task { await engine.tick() }
        await waitFor { api.isProjectsSuspended(a1) }
        _ = try await accounts.addToken("tok")
        api.suspendProjectsFor = []
        api.resumeProjects(a1)
        await tick.value

        #expect(accounts.accounts.first?.state == .upToDate)
        #expect(accounts.accounts.first?.credentialFailure == nil)
        #expect(projects.lastError == nil)
    }

    @Test func detail401DoesNotInvalidateReenteredToken() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api, tokens: ["tok": [a1]])
        let deployments = DeploymentStore()
        deployments.select(DeploymentStore.Selection(accountID: a1, projectName: "site"))
        api.suspendDeployments = true
        api.deploymentsResult = .failure(CloudflareError.tokenInvalid)

        let engine = PollingEngine(api: api, accounts: accounts, projects: ProjectStore(), deployments: deployments)
        let task = engine.startDetailRefresh()
        await waitFor { api.deploymentsGate != nil }
        _ = try await accounts.addToken("tok")
        api.deploymentsGate?.resume()
        await task?.value

        #expect(accounts.accounts.first?.state == .upToDate)
        #expect(deployments.lastError == nil)
        #expect(!deployments.isLoaded)
    }

    @Test func detailSuccessDoesNotLandAfterSameTokenReentry() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api, tokens: ["tok": [a1]])
        let deployments = DeploymentStore()
        deployments.select(DeploymentStore.Selection(accountID: a1, projectName: "site"))
        api.suspendDeployments = true
        api.deploymentsResult = .success([deployment("stale")])

        let engine = PollingEngine(api: api, accounts: accounts, projects: ProjectStore(), deployments: deployments)
        let task = engine.startDetailRefresh()
        await waitFor { api.deploymentsGate != nil }
        _ = try await accounts.addToken("tok")
        api.deploymentsGate?.resume()
        await task?.value

        #expect(deployments.deployments.isEmpty)
        #expect(!deployments.isLoaded)
    }

    @Test func alternatePrefetchDoesNotCacheAfterSameTokenReentry() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api, tokens: ["tok": [a1]])
        let deployments = DeploymentStore()
        deployments.select(DeploymentStore.Selection(accountID: a1, projectName: "site"))
        api.suspendDeployments = true
        api.deploymentsResult = .success([deployment("stale-preview", env: "preview")])

        let engine = PollingEngine(api: api, accounts: accounts, projects: ProjectStore(), deployments: deployments)
        let task = engine.startAlternateEnvironmentPrefetch()
        await waitFor { api.deploymentsGate != nil }
        _ = try await accounts.addToken("tok")
        api.deploymentsGate?.resume()
        await task?.value
        deployments.switchEnvironment(.preview)

        #expect(!deployments.isLoaded)
        #expect(deployments.deployments.isEmpty)
    }

    @Test func detailRequestKeepsAttemptFromIssueTime() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api, tokens: ["tok": [a1]])
        let deployments = DeploymentStore()
        let engine = PollingEngine(api: api, accounts: accounts, projects: ProjectStore(), deployments: deployments)
        api.deploymentsResult = .success([deployment("from-a")])

        deployments.select(DeploymentStore.Selection(accountID: a1, projectName: "a"))
        let task = engine.startDetailRefresh()
        // 同一主线程回合内换项目：A 的结果不得写进 B 的面板
        deployments.select(DeploymentStore.Selection(accountID: a1, projectName: "b"))
        await task?.value
        #expect(api.deploymentCalls.map(\.projectName) == ["a"])
        #expect(deployments.deployments.isEmpty)
        #expect(!deployments.isLoaded)
    }

    @Test func alternatePrefetchKeepsAttemptFromIssueTime() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api, tokens: ["tok": [a1]])
        let deployments = DeploymentStore()
        let engine = PollingEngine(api: api, accounts: accounts, projects: ProjectStore(), deployments: deployments)
        api.deploymentsResult = .success([deployment("a-preview", env: "preview")])

        deployments.select(DeploymentStore.Selection(accountID: a1, projectName: "a"))
        let task = engine.startAlternateEnvironmentPrefetch()
        deployments.select(DeploymentStore.Selection(accountID: a1, projectName: "b"))
        await task?.value
        deployments.switchEnvironment(.preview)
        #expect(!deployments.isLoaded)
    }

    @Test func alternateEnvironmentPrefetchFeedsTabSwitch() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api, tokens: ["tok": [a1]])
        let deployments = DeploymentStore()
        let engine = PollingEngine(api: api, accounts: accounts, projects: ProjectStore(), deployments: deployments)
        deployments.select(DeploymentStore.Selection(accountID: a1, projectName: "site"))
        api.deploymentsResult = .success([deployment("prev-1", env: "preview")])

        await engine.startAlternateEnvironmentPrefetch()?.value
        #expect(api.deploymentCalls.map(\.env) == [.preview])
        #expect(deployments.deployments.isEmpty) // 预取不动当前显示

        deployments.switchEnvironment(.preview)
        #expect(deployments.isLoaded)
        #expect(deployments.deployments.map(\.id) == ["prev-1"])
    }

    @Test func detailRequestUsesEnvironmentAtIssueTimeAndStaleResultSkipsCache() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api, tokens: ["tok": [a1]])
        let deployments = DeploymentStore()
        let engine = PollingEngine(api: api, accounts: accounts, projects: ProjectStore(), deployments: deployments)
        api.deploymentsResult = .success([deployment("prod-late")])

        deployments.select(DeploymentStore.Selection(accountID: a1, projectName: "site"))
        let task = engine.startDetailRefresh()
        // 同一主线程回合内切 tab：请求按发出时的 production 发，结果不进 preview 面板
        deployments.switchEnvironment(.preview)
        await task?.value
        #expect(api.deploymentCalls.map(\.env) == [.production])
        #expect(deployments.deployments.isEmpty)
        #expect(!deployments.isLoaded)

        // 过期结果也不得写进 production 缓存：切回去仍是未加载
        deployments.switchEnvironment(.production)
        #expect(!deployments.isLoaded)
    }

    @Test func alternatePrefetchSurvivesTabSwitch() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api, tokens: ["tok": [a1]])
        let deployments = DeploymentStore()
        let engine = PollingEngine(api: api, accounts: accounts, projects: ProjectStore(), deployments: deployments)
        api.deploymentsResult = .success([deployment("prev-1", env: "preview")])

        deployments.select(DeploymentStore.Selection(accountID: a1, projectName: "site"))
        let task = engine.startAlternateEnvironmentPrefetch()
        // 预取只随 select 失效：切 tab 不作废，落地后切回 preview 命中缓存
        deployments.switchEnvironment(.preview)
        deployments.switchEnvironment(.production)
        await task?.value
        deployments.switchEnvironment(.preview)
        #expect(deployments.isLoaded)
        #expect(deployments.deployments.map(\.id) == ["prev-1"])
    }

    @Test func detailRequestsSkipInvalidAccount() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api, tokens: ["tok": [a1]])
        accounts.markInvalid(accountID: a1, failure: .tokenInvalid)
        let deployments = DeploymentStore()
        let engine = PollingEngine(api: api, accounts: accounts, projects: ProjectStore(), deployments: deployments)
        deployments.select(DeploymentStore.Selection(accountID: a1, projectName: "site"))

        #expect(engine.startDetailRefresh() == nil)
        #expect(engine.startAlternateEnvironmentPrefetch() == nil)
        #expect(api.deploymentCalls.isEmpty)
    }

    @Test func detailCredentialFailureMarksAccountInvalid() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api, tokens: ["tok": [a1]])
        let deployments = DeploymentStore()
        let engine = PollingEngine(api: api, accounts: accounts, projects: ProjectStore(), deployments: deployments)
        deployments.select(DeploymentStore.Selection(accountID: a1, projectName: "site"))
        api.deploymentsResult = .failure(CloudflareError.permissionDenied)

        await engine.refreshDetail()
        #expect(accounts.accounts.first?.state == .tokenInvalid)
        #expect(accounts.accounts.first?.credentialFailure == .permissionDenied)
        #expect(deployments.lastError == .permissionDenied)
    }

    @Test func startPrefetchesProjectsWhileAccountsRestoreIsInFlight() async throws {
        let api = FakeAPI()
        api.suspendAccountsFor = ["tokA"]
        let accounts = try seedAccounts(api, tokens: ["tokA": [a1]])
        let projects = ProjectStore()
        let engine = PollingEngine(api: api, accounts: accounts, projects: projects)
        api.projectsQueueByAccount = [
            a1: [.success([project("prefetched")]), .success([project("refetched")])],
        ]

        engine.start(panelState: { .closed })
        guard await waitFor({
            api.calls.contains { $0.endpoint == "projects" } && api.isAccountsSuspended("tokA")
        }) else {
            engine.stop()
            return
        }
        #expect(api.calls.contains { $0.endpoint == "projects" && $0.accountID == a1 })
        #expect(projects.lastUpdated == nil)
        #expect(accounts.accounts.isEmpty)

        api.resumeAccounts("tokA")
        await waitFor { projects.lastUpdated != nil }
        engine.stop()
        #expect(projects.projectsByAccount[a1]?.map(\.id) == ["prefetched"])
        #expect(api.calls.filter { $0.endpoint == "projects" }.count == 1)
    }

    @Test func startDoesNotStoreProjectsForRestoreInvalidAccount() async throws {
        let api = FakeAPI()
        let store = InMemoryTokenStore()
        try store.save(token: "tokA", accountID: a1)
        try store.save(token: "tokC", accountID: a3)
        api.accountsResultByToken = [
            "tokA": .success([CloudflareAccount(id: a1, name: "One")]),
            "tokC": .failure(CloudflareError.tokenInvalid),
        ]
        let accounts = AccountStore(tokenStore: store, api: api)
        let projects = ProjectStore()
        let engine = PollingEngine(api: api, accounts: accounts, projects: projects)
        api.projectsQueueByAccount = [
            a1: [.success([project("ok")])],
            a3: [.success([project("should-drop")])],
        ]

        await startUntil(engine, until: { projects.lastUpdated != nil })
        #expect(projects.projectsByAccount[a1]?.map(\.id) == ["ok"])
        #expect(projects.projectsByAccount[a3] == nil)
        #expect(accounts.accounts.first { $0.account.id == a3 }?.state == .tokenInvalid)
        #expect(api.calls.filter { $0.endpoint == "projects" && $0.accountID == a3 }.count == 1)
    }

    @Test func startRefetchesWhenTokenChangesBeforeSettle() async throws {
        let api = FakeAPI()
        api.suspendAccountsFor = ["tokA"]
        let accounts = try seedAccounts(api, tokens: ["tokA": [a1]])
        let projects = ProjectStore()
        let engine = PollingEngine(api: api, accounts: accounts, projects: projects)
        api.projectsQueueByAccount = [
            a1: [.success([project("stale")]), .success([project("fresh")])],
        ]

        engine.start(panelState: { .closed })
        guard await waitFor({
            api.calls.contains { $0.endpoint == "projects" && $0.token == "tokA" }
                && api.isAccountsSuspended("tokA")
        }) else {
            engine.stop()
            return
        }

        api.accountsResultByToken["tokB"] = .success([CloudflareAccount(id: a1, name: "One")])
        _ = try await accounts.addToken("tokB")
        api.resumeAccounts("tokA")

        await waitFor { projects.projectsByAccount[a1]?.first?.id == "fresh" }
        engine.stop()
        #expect(api.calls.filter { $0.endpoint == "projects" }.map(\.token) == ["tokA", "tokB"])
        #expect(projects.projectsByAccount[a1]?.map(\.id) == ["fresh"])
    }

    @Test func startWithEmptyKeychainMakesNoRequests() async throws {
        let api = FakeAPI()
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api)
        let engine = PollingEngine(api: api, accounts: accounts, projects: ProjectStore())
        engine.start(panelState: { .closed })
        await engine.waitUntilRestored()
        engine.stop()
        #expect(api.calls.isEmpty)
    }

    @Test func waitUntilRestoredWithoutStartReturnsImmediately() async throws {
        let api = FakeAPI()
        let engine = PollingEngine(
            api: api,
            accounts: AccountStore(tokenStore: InMemoryTokenStore(), api: api),
            projects: ProjectStore()
        )
        await engine.waitUntilRestored()
        #expect(api.calls.isEmpty)
    }

    @Test func secondStartDoesNotPrefetchAgain() async throws {
        let api = FakeAPI()
        let accounts = try seedAccounts(api, tokens: ["tokA": [a1]])
        let projects = ProjectStore()
        let engine = PollingEngine(api: api, accounts: accounts, projects: projects)
        api.projectsResult = .success([project("p")])
        engine.start(panelState: { .closed })
        await waitFor { projects.lastUpdated != nil }
        let afterProjects = api.calls.filter { $0.endpoint == "projects" }.count
        let afterAccounts = api.calls.filter { $0.endpoint == "accounts" }.count
        engine.start(panelState: { .closed })
        engine.start(panelState: { .closed })
        await engine.waitUntilRestored()
        try await Task.sleep(for: .milliseconds(50))
        #expect(api.calls.filter { $0.endpoint == "projects" }.count == afterProjects)
        #expect(api.calls.filter { $0.endpoint == "accounts" }.count == afterAccounts)
        engine.stop()
        engine.start(panelState: { .closed })
        await engine.waitUntilRestored()
        try await Task.sleep(for: .milliseconds(50))
        #expect(api.calls.filter { $0.endpoint == "projects" }.count == afterProjects)
        #expect(api.calls.filter { $0.endpoint == "accounts" }.count == afterAccounts)
    }

    @Test func startWithPanelOpenLoadsDetail() async throws {
        let api = FakeAPI()
        let accounts = try seedAccounts(api, tokens: ["tokA": [a1]])
        let projects = ProjectStore()
        let deployments = DeploymentStore()
        let engine = PollingEngine(api: api, accounts: accounts, projects: projects, deployments: deployments)
        deployments.select(DeploymentStore.Selection(accountID: a1, projectName: "site"))
        api.deploymentsResult = .success([deployment("d1")])

        await startUntil(
            engine, panel: .open,
            until: { projects.lastUpdated != nil && deployments.isLoaded }
        )
        #expect(deployments.deployments.map(\.id) == ["d1"])
    }

    @Test func startMarksPrefetchCredentialFailureInvalid() async throws {
        let api = FakeAPI()
        let accounts = try seedAccounts(api, tokens: ["tokA": [a1], "tokB": [a2]])
        let projects = ProjectStore()
        let engine = PollingEngine(api: api, accounts: accounts, projects: projects)
        api.projectsQueueByAccount = [
            a1: [.failure(CloudflareError.tokenInvalid)],
            a2: [.success([project("ok")])],
        ]
        await startUntil(engine, until: { projects.lastUpdated != nil })

        #expect(accounts.accounts.first { $0.account.id == a1 }?.state == .tokenInvalid)
        #expect(accounts.accounts.first { $0.account.id == a1 }?.credentialFailure == .tokenInvalid)
        #expect(projects.projectsByAccount[a2]?.map(\.id) == ["ok"])
        #expect(projects.lastError == nil)
    }

    @Test func stopDoesNotCancelRestore() async throws {
        let api = FakeAPI()
        api.suspendAccountsFor = ["tokA"]
        let accounts = try seedAccounts(api, tokens: ["tokA": [a1]])
        let engine = PollingEngine(api: api, accounts: accounts, projects: ProjectStore())
        engine.start(panelState: { .closed })
        guard await waitFor({ api.isAccountsSuspended("tokA") }) else {
            engine.stop()
            return
        }
        engine.stop()
        api.resumeAccounts("tokA")
        await engine.waitUntilRestored()
        #expect(accounts.accounts.map(\.account.id) == [a1])
    }
}
