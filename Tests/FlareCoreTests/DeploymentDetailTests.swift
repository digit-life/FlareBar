import Testing
import Foundation
@testable import FlareCore

// MARK: - 夹具解码（合成数据，形状同真实 API：单部署 + 部署列表）

struct DeploymentDecodingTests {
    private func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: nil)!)
    }

    @Test func decodeSingleDeploymentFixture() throws {
        // deploy-main.json：直传 production，全 idle（刚创建）
        let envelope = try FlareJSON.decoder().decode(SingleDeploymentEnvelope.self, from: fixture("deploy-main.json"))
        let d = try #require(envelope.result)
        #expect(d.environment == "production")
        #expect(d.url == "https://00000001.demo-site-1.pages.dev")
        #expect(d.deploymentTrigger?.type == "ad_hoc")
        #expect(d.deploymentTrigger?.metadata?.branch == "main")
        #expect(d.stages?.count == 5)
    }

    @Test func decodeDeploymentListFixture() throws {
        // deployments-poll.json：轮询实测，preview 部署 queued stage active
        let envelope = try FlareJSON.decoder().decode(DeploymentListEnvelope.self, from: fixture("deployments-poll.json"))
        #expect(!envelope.result.isEmpty)
        let first = try #require(envelope.result.first)
        #expect(first.environment == "preview")
        #expect(first.latestStage?.status == .success)
        // 时间线渲染输入齐全：stages 时间戳可解
        let queued = try #require(first.stages?.first { $0.name == "queued" })
        #expect(queued.startedOn != nil)
    }

    @Test func decodeBuildLogFixtures() throws {
        // 直传：1 行成功消息
        let direct = try FlareJSON.decoder().decode(BuildLogEnvelope.self, from: fixture("build-logs-direct.json"))
        #expect(direct.result.data.count == 1)
        #expect(direct.result.data[0].line.contains("Success"))
        #expect(direct.result.data[0].ts != nil)

        // Git 失败构建：数百行结构化日志（fixture 截取 10 行）
        let git = try FlareJSON.decoder().decode(BuildLogEnvelope.self, from: fixture("build-logs-git-failed.json"))
        #expect(git.result.total == 10)
        #expect(git.result.data.count == 10)
        #expect(git.result.data[0].line.contains("Cloning"))
    }
}

/// 与 CloudflareClient 内部解码同形状的 envelope（测试用公开副本）
struct SingleDeploymentEnvelope: Decodable {
    let result: Deployment?
}

struct DeploymentListEnvelope: Decodable {
    struct PageInfo: Decodable {
        let totalPages: Int
        enum CodingKeys: String, CodingKey { case totalPages = "total_pages" }
    }
    let result: [Deployment]
    let resultInfo: PageInfo
    enum CodingKeys: String, CodingKey { case result, resultInfo = "result_info" }
}

struct BuildLogEnvelope: Decodable {
    struct Payload: Decodable { let total: Int; let data: [BuildLog] }
    let result: Payload
}

// MARK: - DeploymentStore

@MainActor
private final class ContinuationPark {
    var cont: CheckedContinuation<Void, Never>?

    func wait() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            cont = c
        }
    }

    func entered() async {
        while cont == nil { await Task.yield() }
    }

    func resume() {
        cont?.resume()
        cont = nil
    }
}

extension DeploymentStore {
    /// 测试便捷入口：fetch 在主线程跑（闭包里可直接 `select` 伪造过期），并等结算完成。
    @discardableResult
    fileprivate func loadDetail(
        _ fetch: @escaping @MainActor @Sendable () async throws -> [Deployment]
    ) async throws -> CloudflareError? {
        try await loadDetail({ try await fetch() } as @Sendable () async throws -> [Deployment]).value
    }

    fileprivate func prefetch(
        environment: DeploymentEnvironment,
        _ fetch: @escaping @MainActor @Sendable () async throws -> [Deployment]
    ) async {
        await prefetch(environment: environment, { try await fetch() } as @Sendable () async throws -> [Deployment]).value
    }
}

@MainActor
struct DeploymentStoreTests {
    private func deployment(id: String, status: StageStatus, env: String = "preview") -> Deployment {
        Deployment(
            id: id, environment: env, url: "https://\(id).example.pages.dev", aliases: nil,
            latestStage: Stage(name: "deploy", status: status, startedOn: nil, endedOn: nil),
            stages: nil, deploymentTrigger: nil, createdOn: nil, modifiedOn: nil, isSkipped: nil
        )
    }

    @Test func selectClearsStaleData() async throws {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "old"), environment: .preview)
        _ = try await store.loadDetail { [deployment(id: "d1", status: .active)] }
        _ = try await store.loadDetail { throw CloudflareError.offline }

        // 切换项目：旧项目的部署/错误立即清空，防串档
        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "new"))
        #expect(store.deployments.isEmpty)
        #expect(store.lastError == nil)
        #expect(store.selectedEnvironment == .production)
    }

    @Test func switchEnvironmentClearsDeployments() async throws {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "p"))
        _ = try await store.loadDetail { [deployment(id: "d1", status: .success)] }

        store.switchEnvironment(.preview)
        #expect(store.selectedEnvironment == .preview)
        #expect(store.deployments.isEmpty)
        #expect(store.lastError == nil)

        // 同环境重复切换不丢数据
        _ = try await store.loadDetail { [deployment(id: "d2", status: .success)] }
        store.switchEnvironment(.preview)
        #expect(store.deployments.count == 1)
    }

    @Test func switchBackShowsCachedEnvironmentUntilRefresh() async throws {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "p"))
        _ = try await store.loadDetail { [deployment(id: "prod-1", status: .success)] }
        store.switchEnvironment(.preview)
        _ = try await store.loadDetail { [deployment(id: "prev-1", status: .success)] }

        store.switchEnvironment(.production)
        #expect(store.isLoaded)
        #expect(store.deployments.map(\.id) == ["prod-1"])
        _ = try await store.loadDetail { [deployment(id: "prod-2", status: .active)] }
        #expect(store.deployments.map(\.id) == ["prod-2"])
    }

    @Test func cacheNeverLeaksAcrossSelections() async throws {
        let store = DeploymentStore()
        let a = DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "a")
        store.select(a)
        _ = try await store.loadDetail { [deployment(id: "a-prod", status: .success)] }
        await store.prefetch(environment: .preview) { [deployment(id: "a-prev", status: .success)] }

        // 换项目后切 tab：不得显示上个项目的缓存
        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "b"))
        store.switchEnvironment(.preview)
        #expect(!store.isLoaded)
        #expect(store.deployments.isEmpty)

        // 预取在途时换了项目：结果作废
        store.select(a)
        await store.prefetch(environment: .preview) {
            store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "c"))
            return [deployment(id: "a-prev-late", status: .success)]
        }
        store.switchEnvironment(.preview)
        #expect(store.deployments.isEmpty)
    }

    @Test func loadedEmptyListDistinguishedFromLoading() async throws {
        // 全新直传项目 preview tab = 0 条（Phase 0 §4）：isLoaded 必须区分「拉到空」与「没拉过」
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "p"), environment: .preview)
        #expect(!store.isLoaded)

        _ = try await store.loadDetail { [] }
        #expect(store.isLoaded)
        #expect(store.deployments.isEmpty)
        #expect(store.lastError == nil)
    }

    @Test func inFlightFromDetailList() async throws {
        let store = DeploymentStore()
        #expect(!store.hasInFlight) // 未选中 = 不影响关闭档

        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "p"))
        _ = try await store.loadDetail {
            [deployment(id: "d1", status: .success), deployment(id: "d2", status: .failure)]
        }
        #expect(!store.hasInFlight)

        _ = try await store.loadDetail { [deployment(id: "d3", status: .active)] }
        #expect(store.hasInFlight) // preview 构建进行中 → 打开档升到 5s
    }

    @Test func reselectSameSelectionDiscardsInFlightDetail() async throws {
        let store = DeploymentStore()
        let selection = DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "p")
        store.select(selection)
        let result = try await store.loadDetail {
            store.select(selection)
            return [deployment(id: "d1", status: .success)]
        }
        #expect(result == nil)
        #expect(store.deployments.isEmpty)
        #expect(!store.isLoaded)
        #expect(store.lastError == nil)
    }

    @Test func sameEnvironmentSwitchDoesNotDiscardInFlightDetail() async throws {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "p"))
        _ = try await store.loadDetail {
            store.switchEnvironment(.production)
            return [deployment(id: "d1", status: .success)]
        }
        #expect(store.deployments.map(\.id) == ["d1"])
        #expect(store.isLoaded)
    }

    @Test func detailFailurePreservesPreviousList() async throws {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "p"))
        _ = try await store.loadDetail { [deployment(id: "d1", status: .success)] }
        _ = try await store.loadDetail { throw CloudflareError.offline }
        #expect(store.deployments.map(\.id) == ["d1"])
        #expect(store.isLoaded)
        #expect(store.lastError == .offline)
    }

    @Test func nonCloudflareErrorMapsToAPINotOffline() async throws {
        struct Boom: Error {}
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "p"))
        let result = try await store.loadDetail { throw Boom() }
        #expect(result == nil)
        #expect(store.lastError == .opaque)
        #expect(store.lastError != .offline)
        #expect(!store.isLoaded)
    }

    @Test func cancellationErrorIsRethrownWithoutWriting() async throws {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "p"))
        _ = try await store.loadDetail { [deployment(id: "d1", status: .success)] }
        await #expect(throws: CancellationError.self) {
            try await store.loadDetail { throw CancellationError() }
        }
        #expect(store.deployments.map(\.id) == ["d1"])
        #expect(store.lastError == nil)
        #expect(store.isLoaded)
    }

    @Test func staleDetailTokenInvalidReturnedWithoutWriting() async throws {
        let store = DeploymentStore()
        let a = DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "a")
        let b = DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "b")
        store.select(a)
        let result = try await store.loadDetail {
            store.select(b)
            throw CloudflareError.tokenInvalid
        }
        #expect(result == .tokenInvalid)
        #expect(store.lastError == nil)
        #expect(store.selection == b)
        #expect(!store.isLoaded)
    }

    @Test func loadLogsDiscardedWhenSelectionChanges() async throws {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "a"))
        let logs = [BuildLog(ts: nil, line: "old")]
        let result = try await store.loadLogs(for: "d1") {
            store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "b"))
            return logs
        }
        #expect(result == nil)
        #expect(store.logsByDeploymentID["d1"] == nil)
    }

    @Test func loadLogsSurvivesEnvironmentSwitch() async throws {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "a"))
        let logs = [BuildLog(ts: nil, line: "keep")]
        _ = try await store.loadLogs(for: "d1") {
            store.switchEnvironment(.preview)
            return logs
        }
        #expect(store.logsByDeploymentID["d1"] == logs)
        #expect(store.deployments.isEmpty)
        #expect(!store.isLoaded)
    }

    @Test func loadLogsSurvivesReselectSameSelection() async throws {
        let store = DeploymentStore()
        let selection = DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "a")
        store.select(selection)
        let logs = [BuildLog(ts: nil, line: "rewritten")]
        _ = try await store.loadLogs(for: "d1") {
            store.select(selection)
            return logs
        }
        #expect(store.logsByDeploymentID["d1"] == logs)
        #expect(store.deployments.isEmpty)
    }

    @Test func loadLogsDiscardedOnRoundTripSelection() async throws {
        let store = DeploymentStore()
        let a = DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "a")
        let b = DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "b")
        store.select(a)
        _ = try await store.loadLogs(for: "d1") {
            store.select(b)
            store.select(a)
            return [BuildLog(ts: nil, line: "stale")]
        }
        #expect(store.logsByDeploymentID["d1"] == nil)
    }

    @Test func staleLogsTokenInvalidReturnedWithoutWriting() async throws {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "a"))
        let result = try await store.loadLogs(for: "d1") {
            store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "b"))
            throw CloudflareError.tokenInvalid
        }
        #expect(result == .tokenInvalid)
        #expect(store.logsErrorByDeploymentID["d1"] == nil)
        #expect(store.lastError == nil)
    }

    @Test func loadLogsFailureKeepsExistingLogs() async throws {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "a"))
        let logs = [BuildLog(ts: nil, line: "ok")]
        _ = try await store.loadLogs(for: "d1") { logs }
        _ = try await store.loadLogs(for: "d1") { throw CloudflareError.offline }
        #expect(store.logsByDeploymentID["d1"] == logs)
        #expect(store.logsErrorByDeploymentID["d1"] == .offline)
    }

    @Test func selectNilDiscardsInFlightLogs() async throws {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "a"))
        _ = try await store.loadLogs(for: "d1") {
            store.select(nil)
            return [BuildLog(ts: nil, line: "late")]
        }
        #expect(store.logsByDeploymentID["d1"] == nil)
        #expect(store.selection == nil)
    }

    @Test func staleNonTokenInvalidErrorDoesNotWriteNewPanel() async throws {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "a"))
        let result = try await store.loadDetail {
            store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "b"))
            throw CloudflareError.offline
        }
        #expect(result == nil)
        #expect(store.lastError == nil)
    }

    @Test func currentTokenInvalidWritesAndReturns() async throws {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "a"))
        let result = try await store.loadDetail { throw CloudflareError.tokenInvalid }
        #expect(result == .tokenInvalid)
        #expect(store.lastError == .tokenInvalid)
        #expect(!store.isLoaded)
    }

    @Test func currentPermissionDeniedWritesAndReturns() async throws {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "a"))
        let result = try await store.loadDetail { throw CloudflareError.permissionDenied }
        #expect(result == .permissionDenied)
        #expect(store.lastError == .permissionDenied)
        #expect(!store.isLoaded)
    }

    @Test func loadDetailSkipsCommitWhenCredentialStale() async throws {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "a"))
        let stale = [deployment(id: "stale", status: .success)]
        let result = try await store.loadDetail(credentialStillCurrent: { false }, {
            stale
        } as @Sendable () async throws -> [Deployment]).value
        #expect(result == nil)
        #expect(store.deployments.isEmpty)
        #expect(!store.isLoaded)
    }

    @Test func loadDetailSkipsLastErrorWhenCredentialStale() async throws {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "a"))
        let result = try await store.loadDetail(credentialStillCurrent: { false }, {
            throw CloudflareError.tokenInvalid
        } as @Sendable () async throws -> [Deployment]).value
        #expect(result == .tokenInvalid)
        #expect(store.lastError == nil)
    }

    @Test func overlappingLoadDetailLaterCompletionWins() async throws {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "p"))
        let park = ContinuationPark()
        let first = Task { @MainActor in
            try await store.loadDetail {
                await park.wait()
                return [deployment(id: "late", status: .success)]
            }
        }
        await park.entered()
        _ = try await store.loadDetail { [deployment(id: "early", status: .success)] }
        #expect(store.deployments.map(\.id) == ["early"])
        park.resume()
        _ = try await first.value
        #expect(store.deployments.map(\.id) == ["late"])
    }

    @Test func overlappingLoadLogsDifferentIDsBothCommit() async throws {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "a"))
        let park = ContinuationPark()
        let first = Task { @MainActor in
            try await store.loadLogs(for: "d1") {
                await park.wait()
                return [BuildLog(ts: nil, line: "one")]
            }
        }
        await park.entered()
        _ = try await store.loadLogs(for: "d2") { [BuildLog(ts: nil, line: "two")] }
        park.resume()
        _ = try await first.value
        #expect(store.logsByDeploymentID["d1"]?.map(\.line) == ["one"])
        #expect(store.logsByDeploymentID["d2"]?.map(\.line) == ["two"])
    }

    @Test func overlappingLoadLogsSameIDLaterCompletionWins() async throws {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "a"))
        let park = ContinuationPark()
        let first = Task { @MainActor in
            try await store.loadLogs(for: "d1") {
                await park.wait()
                return [BuildLog(ts: nil, line: "late")]
            }
        }
        await park.entered()
        _ = try await store.loadLogs(for: "d1") { [BuildLog(ts: nil, line: "early")] }
        #expect(store.logsByDeploymentID["d1"]?.map(\.line) == ["early"])
        park.resume()
        _ = try await first.value
        #expect(store.logsByDeploymentID["d1"]?.map(\.line) == ["late"])
    }

    @Test func currentLogsTokenInvalidWritesAndReturns() async throws {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "a"))
        let result = try await store.loadLogs(for: "d1") { throw CloudflareError.tokenInvalid }
        #expect(result == .tokenInvalid)
        #expect(store.logsErrorByDeploymentID["d1"] == .tokenInvalid)
    }

    @Test func currentLogsPermissionDeniedWritesAndReturns() async throws {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "a"))
        let result = try await store.loadLogs(for: "d1") { throw CloudflareError.permissionDenied }
        #expect(result == .permissionDenied)
        #expect(store.logsErrorByDeploymentID["d1"] == .permissionDenied)
    }

    @Test func loadLogsSkipsCommitWhenCredentialStale() async throws {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "a"))
        let result = try await store.loadLogs(for: "d1", credentialStillCurrent: { false }) {
            [BuildLog(ts: nil, line: "stale")]
        }
        #expect(result == nil)
        #expect(store.logsByDeploymentID["d1"] == nil)
    }

    @Test func loadLogsSkipsRowErrorWhenCredentialStale() async throws {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "a"))
        let result = try await store.loadLogs(for: "d1", credentialStillCurrent: { false }) {
            throw CloudflareError.tokenInvalid
        }
        #expect(result == .tokenInvalid)
        #expect(store.logsErrorByDeploymentID["d1"] == nil)
    }

    @Test func loadLogsNonCloudflareMapsToAPINotOffline() async throws {
        struct Boom: Error {}
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "a"))
        let result = try await store.loadLogs(for: "d1") { throw Boom() }
        #expect(result == nil)
        #expect(store.logsErrorByDeploymentID["d1"] == .opaque)
        #expect(store.logsErrorByDeploymentID["d1"] != .offline)
    }

    @Test func loadLogsCancellationErrorIsRethrownWithoutWriting() async throws {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "a"))
        await #expect(throws: CancellationError.self) {
            try await store.loadLogs(for: "d1") { throw CancellationError() }
        }
        #expect(store.logsErrorByDeploymentID["d1"] == nil)
        #expect(store.logsByDeploymentID["d1"] == nil)
    }

    @Test func switchEnvironmentKeepsCachedLogs() async throws {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "a"))
        let logs = [BuildLog(ts: nil, line: "cached")]
        _ = try await store.loadLogs(for: "d1") { logs }
        store.switchEnvironment(.preview)
        #expect(store.logsByDeploymentID["d1"] == logs)
        #expect(store.deployments.isEmpty)
    }

    @Test func staleLogsNonCloudflareErrorDoesNotWrite() async throws {
        struct Boom: Error {}
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "a"))
        let result = try await store.loadLogs(for: "d1") {
            store.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "b"))
            throw Boom()
        }
        #expect(result == nil)
        #expect(store.logsErrorByDeploymentID["d1"] == nil)
    }
}

// MARK: - 轮询引擎详情拉取

/// 测试夹具：最小 Deployment（DeploymentStoreTests / DetailPollingTests 共用）
private func deployment(id: String, status: StageStatus, env: String = "preview") -> Deployment {
    Deployment(
        id: id, environment: env, url: "https://\(id).example.pages.dev", aliases: nil,
        latestStage: Stage(name: "deploy", status: status, startedOn: nil, endedOn: nil),
        stages: nil, deploymentTrigger: nil, createdOn: nil, modifiedOn: nil, isSkipped: nil
    )
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct DetailPollingTests {
    private func makeAccounts(api: FakeAPI) async throws -> AccountStore {
        api.accountsResult = .success([CloudflareAccount(id: "000000000000000000000000000000a1", name: "One")])
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api)
        _ = try await accounts.addToken("tok")
        return accounts
    }

    @Test func tickFetchesDeploymentsOnlyWhenPanelOpenAndSelected() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api: api)
        let projects = ProjectStore()
        let deployments = DeploymentStore()
        api.deploymentsResult = .success([deployment(id: "d1", status: .success)])

        // 面板关（默认 fetchDetail=false）：不拉详情
        await PollingEngine(api: api, accounts: accounts, projects: projects, deployments: deployments).tick()
        #expect(api.deploymentCalls.isEmpty)

        // 面板开但未选中项目：仍不拉
        await PollingEngine(api: api, accounts: accounts, projects: projects, deployments: deployments)
            .tick(fetchDetail: true)
        #expect(api.deploymentCalls.isEmpty)

        // 选中项目：按 selection + environment 拉取并入库
        deployments.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "site"), environment: .preview)
        await PollingEngine(api: api, accounts: accounts, projects: projects, deployments: deployments)
            .tick(fetchDetail: true)
        #expect(api.deploymentCalls.count == 1)
        #expect(api.deploymentCalls[0].projectName == "site")
        #expect(api.deploymentCalls[0].env == .preview)
        #expect(api.deploymentCalls[0].accountID == "000000000000000000000000000000a1")
        #expect(deployments.deployments.map(\.id) == ["d1"])
        #expect(deployments.isLoaded)
    }

    @Test func detailSkipsTokenInvalidAccount() async throws {
        // 失效账号与 projects 同策略：跳过详情，不每 10s 重打已知 401
        let api = FakeAPI()
        let accounts = try await makeAccounts(api: api)
        let projects = ProjectStore()
        let deployments = DeploymentStore()
        deployments.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "site"))
        api.deploymentsQueue = [.failure(CloudflareError.tokenInvalid)]

        await PollingEngine(api: api, accounts: accounts, projects: projects, deployments: deployments)
            .tick(fetchDetail: true)
        #expect(accounts.accounts[0].state == .tokenInvalid)
        #expect(accounts.accounts[0].credentialFailure == .tokenInvalid)
        #expect(deployments.lastError == .tokenInvalid)

        // 下一轮：不再调用 deployments，错误保持呈现
        api.deploymentsResult = .success([deployment(id: "d1", status: .success)])
        await PollingEngine(api: api, accounts: accounts, projects: projects, deployments: deployments)
            .tick(fetchDetail: true)
        #expect(api.deploymentCalls.count == 1)
        #expect(deployments.deployments.isEmpty)
        #expect(deployments.lastError == .tokenInvalid)
    }

    @Test func detail403MarksAccountInvalid() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api: api)
        let projects = ProjectStore()
        let deployments = DeploymentStore()
        deployments.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "site"))
        api.deploymentsQueue = [.failure(CloudflareError.permissionDenied)]

        await PollingEngine(api: api, accounts: accounts, projects: projects, deployments: deployments)
            .tick(fetchDetail: true)
        #expect(accounts.accounts[0].state == .tokenInvalid)
        #expect(accounts.accounts[0].credentialFailure == .permissionDenied)
        #expect(deployments.lastError == .permissionDenied)

        api.deploymentsResult = .success([deployment(id: "d1", status: .success)])
        await PollingEngine(api: api, accounts: accounts, projects: projects, deployments: deployments)
            .tick(fetchDetail: true)
        #expect(api.deploymentCalls.count == 1)
        #expect(deployments.lastError == .permissionDenied)
    }

    @Test func staleDetailResponseDiscardedOnSelectionChange() async throws {
        // await 期间切 tab/项目/关面板：过期结果不得写入新状态
        let api = FakeAPI()
        api.suspendDeployments = true
        let accounts = try await makeAccounts(api: api)
        let projects = ProjectStore()
        let deployments = DeploymentStore()
        deployments.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "site"), environment: .production)

        let tickTask = Task {
            await PollingEngine(api: api, accounts: accounts, projects: projects, deployments: deployments)
                .tick(fetchDetail: true)
        }
        // 等请求真正挂起（gate 已注册，之后 resume 必然生效）
        while api.deploymentsGate == nil { await Task.yield() }

        // await 挂起期间切到 preview tab
        deployments.switchEnvironment(.preview)
        api.deploymentsGate?.resume()

        await tickTask.value
        #expect(deployments.deployments.isEmpty) // 旧 tab 数据被丢弃
        #expect(deployments.lastError == nil)
        #expect(deployments.isLoaded == false)
    }

    @Test func staleDetailResponseDiscardedOnPanelClose() async throws {
        // 关面板（select(nil)）后到达的详情：不得回写，否则 stale in-flight 把关闭档钉在 10s
        let api = FakeAPI()
        api.suspendDeployments = true
        let accounts = try await makeAccounts(api: api)
        let projects = ProjectStore()
        let deployments = DeploymentStore()
        deployments.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "site"))

        let tickTask = Task {
            await PollingEngine(api: api, accounts: accounts, projects: projects, deployments: deployments)
                .tick(fetchDetail: true)
        }
        while api.deploymentsGate == nil { await Task.yield() }

        deployments.select(nil) // windowWillClose 路径
        api.deploymentsGate?.resume()

        await tickTask.value
        #expect(deployments.deployments.isEmpty)
        #expect(deployments.selection == nil)
        #expect(!deployments.isLoaded) // 无 guard 时过期 replace 会把它写成 true
    }

    @Test func staleDetail401StillMarksAccountWithoutWritingError() async throws {
        let api = FakeAPI()
        api.suspendDeployments = true
        api.deploymentsQueue = [.failure(CloudflareError.tokenInvalid)]
        let accounts = try await makeAccounts(api: api)
        let projects = ProjectStore()
        let deployments = DeploymentStore()
        let selection = DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "site")
        deployments.select(selection)

        let tickTask = Task {
            await PollingEngine(api: api, accounts: accounts, projects: projects, deployments: deployments)
                .tick(fetchDetail: true)
        }
        while api.deploymentsGate == nil { await Task.yield() }

        deployments.select(nil)
        api.deploymentsGate?.resume()

        await tickTask.value
        #expect(accounts.accounts[0].state == .tokenInvalid)
        #expect(deployments.lastError == nil)
        #expect(!deployments.isLoaded)
    }

    @Test func runLoopEscalatesOnDetailInFlight() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api: api)
        let projects = ProjectStore()
        let deployments = DeploymentStore()
        deployments.select(DeploymentStore.Selection(accountID: "000000000000000000000000000000a1", projectName: "site"))
        api.projectsResult = .success([])
        // 第 1 轮详情全成功（→10s）；第 2 轮详情含 active（→5s）
        api.deploymentsQueue = [
            .success([Deployment(
                id: "d1", environment: "preview", url: nil, aliases: nil,
                latestStage: Stage(name: "deploy", status: .success, startedOn: nil, endedOn: nil),
                stages: nil, deploymentTrigger: nil, createdOn: nil, modifiedOn: nil, isSkipped: nil
            )]),
            .success([Deployment(
                id: "d2", environment: "preview", url: nil, aliases: nil,
                latestStage: Stage(name: "deploy", status: .active, startedOn: nil, endedOn: nil),
                stages: nil, deploymentTrigger: nil, createdOn: nil, modifiedOn: nil, isSkipped: nil
            )]),
        ]

        let logged = IntervalLog()
        let engine = PollingEngine(api: api, accounts: accounts, projects: projects, deployments: deployments) { duration in
            logged.append(duration)
        }
        engine.start(panelState: { .open })
        try await logged.waitUntilCount(2, timeout: .seconds(30))
        engine.stop()

        #expect(Array(logged.snapshot().prefix(2)) == [.seconds(10), .seconds(5)])
    }

    @Test func wakeInterruptsClosedTierSleep() async throws {
        // 关闭档 60s 睡眠中打开面板（wake）→ 立即进入下一轮，不等 60s 到期
        let api = FakeAPI()
        let accounts = try await makeAccounts(api: api)
        let projects = ProjectStore()
        let deployments = DeploymentStore()
        api.projectsResult = .success([])

        let logged = IntervalLog()
        let engine = PollingEngine(api: api, accounts: accounts, projects: projects, deployments: deployments) { duration in
            logged.append(duration)
        }
        engine.start(panelState: { .closed })
        // 第 1 轮 sleep(60s) 已开始；wake 必须产生第 2 轮（否则关闭档卡满 60s）
        try await logged.waitUntilCount(1, timeout: .seconds(30))
        engine.wake()
        try await logged.waitUntilCount(2, timeout: .seconds(30))
        engine.stop()

        let intervals = logged.snapshot()
        #expect(intervals[0] == .seconds(60))
        #expect(intervals[1] == .seconds(60)) // 仍是关闭档（面板未开，仅验证不被 60s 卡死）
    }
}

// MARK: - requestLogs 编排（资格 / 缓存 / 去重 / 凭据 / 代际）

@MainActor
struct RequestLogsTests {
    private let accountID = "000000000000000000000000000000a1"

    private func makeAccounts(api: FakeAPI, token: String = "tok") async throws -> AccountStore {
        api.accountsResult = .success([CloudflareAccount(id: accountID, name: "One")])
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api)
        _ = try await accounts.addToken(token)
        return accounts
    }

    private func store(api: FakeAPI, accounts: AccountStore) -> DeploymentStore {
        let store = DeploymentStore(api: api, accounts: accounts)
        store.select(DeploymentStore.Selection(accountID: accountID, projectName: "site"))
        return store
    }

    private func failed(_ id: String = "d1") -> Deployment {
        deployment(id: id, status: .failure)
    }

    private func waitUntilBuildLogsSuspended(_ api: FakeAPI, count: Int = 1) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while api.suspendedBuildLogsCount() < count {
            if ContinuousClock.now > deadline {
                Issue.record("buildLogs 未挂起 count=\(api.suspendedBuildLogsCount()) expected=\(count)")
                return
            }
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    @Test func cacheHitDoesNotRefetch() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api: api)
        let store = store(api: api, accounts: accounts)
        let logs = [BuildLog(ts: nil, line: "cached")]
        api.buildLogsResult = .success(logs)

        await store.requestLogs(for: failed())?.value
        #expect(api.buildLogsCalls.count == 1)
        #expect(store.logsByDeploymentID["d1"] == logs)

        let second = store.requestLogs(for: failed())
        #expect(second == nil)
        #expect(api.buildLogsCalls.count == 1)
    }

    @Test func concurrentExpandFetchesOnce() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api: api)
        let store = store(api: api, accounts: accounts)
        let logs = [BuildLog(ts: nil, line: "once")]
        api.buildLogsResult = .success(logs)
        api.suspendBuildLogs = true

        let first = store.requestLogs(for: failed())
        let second = store.requestLogs(for: failed())
        #expect(first == second)

        await waitUntilBuildLogsSuspended(api)
        #expect(api.buildLogsCalls.count == 1)
        api.suspendBuildLogs = false
        #expect(api.resumeBuildLogs())

        await first?.value
        await second?.value
        #expect(api.buildLogsCalls.count == 1)
        #expect(store.logsByDeploymentID["d1"] == logs)
    }

    @Test func tokenInvalidMarksAccountAndWritesRowError() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api: api)
        let store = store(api: api, accounts: accounts)
        api.buildLogsResult = .failure(CloudflareError.tokenInvalid)

        await store.requestLogs(for: failed())?.value
        #expect(accounts.accounts[0].state == .tokenInvalid)
        #expect(accounts.accounts[0].credentialFailure == .tokenInvalid)
        #expect(store.logsErrorByDeploymentID["d1"] == .tokenInvalid)
        #expect(store.logsByDeploymentID["d1"] == nil)
    }

    @Test func read403MarksAccountInvalid() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api: api)
        let store = store(api: api, accounts: accounts)
        api.buildLogsResult = .failure(CloudflareError.permissionDenied)

        await store.requestLogs(for: failed())?.value
        #expect(accounts.accounts[0].state == .tokenInvalid)
        #expect(accounts.accounts[0].credentialFailure == .permissionDenied)
        #expect(store.logsErrorByDeploymentID["d1"] == .permissionDenied)
        #expect(accounts.attempt(for: accountID) == nil)
    }

    @Test func write403DoesNotMarkCredentialFailure() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api: api)
        let store = store(api: api, accounts: accounts)
        api.buildLogsResult = .failure(CloudflareError.api(
            status: 403, message: "Unauthorized to access requested resource", code: 9109
        ))

        await store.requestLogs(for: failed())?.value
        #expect(accounts.accounts[0].state == .upToDate)
        #expect(accounts.accounts[0].credentialFailure == nil)
        #expect(store.logsErrorByDeploymentID["d1"] == .api(
            status: 403, message: "Unauthorized to access requested resource", code: 9109
        ))
        #expect(store.logsByDeploymentID["d1"] == nil)
    }

    @Test func networkErrorDoesNotMarkCredentialFailure() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api: api)
        let store = store(api: api, accounts: accounts)
        api.buildLogsResult = .failure(CloudflareError.offline)

        await store.requestLogs(for: failed())?.value
        #expect(accounts.accounts[0].state == .upToDate)
        #expect(store.logsErrorByDeploymentID["d1"] == .offline)
        #expect(store.logsByDeploymentID["d1"] == nil)
    }

    @Test func projectSwitchStartsNewFetchForSameDeploymentID() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api: api)
        let store = store(api: api, accounts: accounts)
        api.buildLogsQueue = [
            .success([BuildLog(ts: nil, line: "from-site")]),
            .success([BuildLog(ts: nil, line: "from-other")]),
        ]
        api.suspendBuildLogs = true

        let first = store.requestLogs(for: failed())
        await waitUntilBuildLogsSuspended(api, count: 1)
        store.select(DeploymentStore.Selection(accountID: accountID, projectName: "other"))
        let second = store.requestLogs(for: failed())
        await waitUntilBuildLogsSuspended(api, count: 2)
        #expect(api.buildLogsCalls.count == 2)
        #expect(api.buildLogsCalls.map(\.projectName) == ["site", "other"])
        api.suspendBuildLogs = false
        api.resumeAllBuildLogs()
        await first?.value
        await second?.value
        #expect(store.logsByDeploymentID["d1"]?.map(\.line) == ["from-other"])
    }

    @Test func projectSwitchDiscardsInFlightLogs() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api: api)
        let store = store(api: api, accounts: accounts)
        api.buildLogsResult = .success([BuildLog(ts: nil, line: "stale")])
        api.suspendBuildLogs = true

        let task = store.requestLogs(for: failed())
        await waitUntilBuildLogsSuspended(api)
        store.select(DeploymentStore.Selection(accountID: accountID, projectName: "other"))
        api.suspendBuildLogs = false
        #expect(api.resumeBuildLogs())
        await task?.value

        #expect(store.logsByDeploymentID["d1"] == nil)
        #expect(store.selection?.projectName == "other")
        #expect(accounts.accounts[0].state == .upToDate)
    }

    @Test func tokenReplacementDropsOldSuccess() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api: api, token: "old")
        let store = store(api: api, accounts: accounts)
        api.buildLogsResult = .success([BuildLog(ts: nil, line: "old-token")])
        api.suspendBuildLogs = true

        let task = store.requestLogs(for: failed())
        await waitUntilBuildLogsSuspended(api)
        api.accountsResultByToken["new"] = .success([CloudflareAccount(id: accountID, name: "One")])
        _ = try await accounts.addToken("new")
        api.suspendBuildLogs = false
        #expect(api.resumeBuildLogs())
        await task?.value

        #expect(store.logsByDeploymentID["d1"] == nil)
        #expect(accounts.token(for: accountID) == "new")
        #expect(accounts.accounts[0].state == .upToDate)
    }

    @Test func reenteredSameTokenDropsOldResultAndReexpandFetchesAgain() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api: api)
        let store = store(api: api, accounts: accounts)
        api.buildLogsQueue = [
            .failure(CloudflareError.tokenInvalid),
            .success([BuildLog(ts: nil, line: "fresh")]),
        ]
        api.suspendBuildLogs = true

        let stale = store.requestLogs(for: failed())
        await waitUntilBuildLogsSuspended(api, count: 1)
        _ = try await accounts.addToken("tok")
        let fresh = store.requestLogs(for: failed())
        await waitUntilBuildLogsSuspended(api, count: 2)
        #expect(api.buildLogsCalls.count == 2)
        api.suspendBuildLogs = false
        api.resumeAllBuildLogs()
        await stale?.value
        await fresh?.value

        #expect(accounts.accounts[0].state == .upToDate)
        #expect(store.logsErrorByDeploymentID["d1"] == nil)
        #expect(store.logsByDeploymentID["d1"]?.map(\.line) == ["fresh"])
    }

    @Test func oldToken401DoesNotInvalidateReplacedToken() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api: api, token: "old")
        let store = store(api: api, accounts: accounts)
        api.buildLogsResult = .failure(CloudflareError.tokenInvalid)
        api.suspendBuildLogs = true

        let task = store.requestLogs(for: failed())
        await waitUntilBuildLogsSuspended(api)
        api.accountsResultByToken["new"] = .success([CloudflareAccount(id: accountID, name: "One")])
        _ = try await accounts.addToken("new")
        api.suspendBuildLogs = false
        #expect(api.resumeBuildLogs())
        await task?.value

        #expect(accounts.accounts[0].state == .upToDate)
        #expect(accounts.accounts[0].credentialFailure == nil)
        #expect(store.logsErrorByDeploymentID["d1"] == nil)
        #expect(accounts.token(for: accountID) == "new")
    }

    @Test func missingCredentialSkipsNetwork() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api: api)
        accounts.markInvalid(accountID: accountID, failure: .tokenInvalid)
        let store = store(api: api, accounts: accounts)

        let task = store.requestLogs(for: failed())
        #expect(task == nil)
        #expect(api.buildLogsCalls.isEmpty)
    }

    @Test func missingCollaboratorsIsNoOp() {
        let store = DeploymentStore()
        store.select(DeploymentStore.Selection(accountID: accountID, projectName: "site"))
        #expect(store.requestLogs(for: failed()) == nil)
        #expect(store.logsByDeploymentID["d1"] == nil)
    }

    @Test func nonFailureStatusesDoNotFetch() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api: api)
        let store = store(api: api, accounts: accounts)
        api.buildLogsResult = .success([BuildLog(ts: nil, line: "nope")])

        let statuses: [(String, StageStatus)] = [
            ("active", .active), ("canceled", .canceled), ("idle", .idle),
            ("skipped", .skipped), ("ok", .success),
        ]
        for (id, status) in statuses {
            #expect(store.requestLogs(for: deployment(id: id, status: status)) == nil)
        }
        let noStage = Deployment(
            id: "nostage", environment: "preview", url: "https://n.example.pages.dev",
            aliases: nil, latestStage: nil, stages: nil, deploymentTrigger: nil,
            createdOn: nil, modifiedOn: nil, isSkipped: nil
        )
        #expect(store.requestLogs(for: noStage) == nil)
        #expect(api.buildLogsCalls.isEmpty)
    }

    @Test func emptySuccessCacheDoesNotRefetch() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api: api)
        let store = store(api: api, accounts: accounts)
        api.buildLogsResult = .success([])

        await store.requestLogs(for: failed())?.value
        #expect(store.logsByDeploymentID["d1"] == [])
        #expect(store.requestLogs(for: failed()) == nil)
        #expect(api.buildLogsCalls.count == 1)
    }

    @Test func rowErrorIsNotCacheHitAndClearsOnRetry() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api: api)
        let store = store(api: api, accounts: accounts)
        api.buildLogsResult = .failure(CloudflareError.offline)

        await store.requestLogs(for: failed())?.value
        #expect(store.logsErrorByDeploymentID["d1"] == .offline)

        let logs = [BuildLog(ts: nil, line: "retry")]
        api.buildLogsResult = .success(logs)
        await store.requestLogs(for: failed())?.value
        #expect(api.buildLogsCalls.count == 2)
        #expect(store.logsByDeploymentID["d1"] == logs)
        #expect(store.logsErrorByDeploymentID["d1"] == nil)
    }

    @Test func reselectSameSelectionReusesInFlightTask() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api: api)
        let store = store(api: api, accounts: accounts)
        let logs = [BuildLog(ts: nil, line: "keep")]
        api.buildLogsResult = .success(logs)
        api.suspendBuildLogs = true

        let first = store.requestLogs(for: failed())
        await waitUntilBuildLogsSuspended(api)
        store.select(DeploymentStore.Selection(accountID: accountID, projectName: "site"))
        let second = store.requestLogs(for: failed())
        #expect(first != nil)
        #expect(second != nil)
        #expect(api.buildLogsCalls.count == 1)
        api.suspendBuildLogs = false
        #expect(api.resumeBuildLogs())
        await first?.value
        await second?.value
        #expect(store.logsByDeploymentID["d1"] == logs)
    }

    @Test func selectBeforeTaskStartsDoesNotCommitStaleProjectLogs() async throws {
        let api = FakeAPI()
        let accounts = try await makeAccounts(api: api)
        let store = store(api: api, accounts: accounts)
        api.buildLogsResult = .success([BuildLog(ts: nil, line: "from-site")])
        api.suspendBuildLogs = true

        let stale = store.requestLogs(for: failed())
        store.select(DeploymentStore.Selection(accountID: accountID, projectName: "other"))
        api.suspendBuildLogs = false
        api.resumeAllBuildLogs()
        await stale?.value
        #expect(store.logsByDeploymentID["d1"] == nil)
        #expect(api.buildLogsCalls.isEmpty)

        api.buildLogsResult = .success([BuildLog(ts: nil, line: "from-other")])
        await store.requestLogs(for: failed())?.value
        #expect(store.logsByDeploymentID["d1"]?.map(\.line) == ["from-other"])
        #expect(api.buildLogsCalls.map(\.projectName) == ["other"])
        #expect(store.selection?.projectName == "other")
    }
}
