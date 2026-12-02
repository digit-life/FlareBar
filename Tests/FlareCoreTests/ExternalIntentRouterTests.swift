import Foundation
import Testing
import UserNotifications
@testable import FlareCore
import FlareWidgetShared

@MainActor
struct ExternalIntentRouterTests {
    private func deployment(
        id: String,
        env: String = "production",
        status: StageStatus = .success
    ) -> Deployment {
        Deployment(
            id: id, environment: env, url: "https://\(id).pages.dev", aliases: nil,
            latestStage: Stage(name: "deploy", status: status, startedOn: nil, endedOn: nil),
            stages: nil, deploymentTrigger: nil, createdOn: nil, modifiedOn: nil, isSkipped: nil
        )
    }

    private func project(id: String, name: String, canonical: Deployment?) -> PagesProject {
        PagesProject(
            id: id, name: name, subdomain: nil,
            productionBranch: "main", createdOn: nil, canonicalDeployment: canonical
        )
    }

    private struct World {
        let api: CombinedAPI
        let accounts: AccountStore
        let projects: ProjectStore
        let router: ExternalIntentRouter
    }

    /// 组装完整核心栈；`waitUntilRestored` 由测试注入（默认已恢复）。
    private func makeWorld(
        token: Bool = true,
        waitUntilRestored: @escaping () async -> Void = {}
    ) async throws -> World {
        let api = CombinedAPI()
        api.accountsResult = .success([
            CloudflareAccount(id: "00000000000000000000000000000acc", name: "A")
        ])
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api)
        if token {
            _ = try await accounts.addToken("tok")
        }
        let projects = ProjectStore()
        let deployments = DeploymentStore()
        let pages = PagesOperations(
            projects: projects, uploads: UploadStore(), deployments: deployments,
            accounts: accounts, api: api
        )
        let router = ExternalIntentRouter(
            accounts: accounts, projects: projects, api: api, pages: pages
        )
        router.setWaitUntilRestored(waitUntilRestored)
        return World(api: api, accounts: accounts, projects: projects, router: router)
    }

    private func reference(projectID: String = "p-site") -> ProjectReference {
        ProjectReference(accountID: "00000000000000000000000000000acc", projectID: projectID)
    }

    private func rollbackRequest(expectedCanonicalID: String? = "cur") -> RollbackRequest {
        RollbackRequest(
            project: reference(),
            targetDeploymentID: "old",
            expectedCanonicalID: expectedCanonicalID
        )
    }

    private func sawProjectsCall(_ world: World) -> Bool {
        world.api.calls.contains { $0.endpoint == "projects" }
    }

    // MARK: 深链打开项目

    @Test func openProjectFetchesWritesLedgerAndReportsReady() async throws {
        let world = try await makeWorld()
        let site = project(id: "p-site", name: "site", canonical: deployment(id: "cur"))
        world.api.projectsResult = .success([site])

        let outcome = await world.router.handle(.openProject(reference()))
        #expect(outcome == .projectReady(project: site, accountID: "00000000000000000000000000000acc"))
        #expect(world.projects.projectsByAccount["00000000000000000000000000000acc"]?.map(\.id) == ["p-site"])
    }

    @Test func openProjectMissingAccountAsksSettingsWithZeroNetwork() async throws {
        let world = try await makeWorld(token: false)
        let outcome = await world.router.handle(.openProject(
            ProjectReference(accountID: "0000000000000000000000000000gone", projectID: "p")
        ))
        guard case .credentialUnavailable(_, let needsSettings) = outcome else {
            Issue.record("expected credentialUnavailable, got \(outcome)")
            return
        }
        #expect(needsSettings)
        #expect(!sawProjectsCall(world))
    }

    @Test func openProjectInvalidTokenAsksSettingsWithZeroNetwork() async throws {
        let world = try await makeWorld()
        world.accounts.markInvalid(accountID: "00000000000000000000000000000acc", failure: .tokenInvalid)
        let outcome = await world.router.handle(.openProject(reference()))
        guard case .credentialUnavailable(let message, let needsSettings) = outcome else {
            Issue.record("expected credentialUnavailable, got \(outcome)")
            return
        }
        #expect(needsSettings)
        #expect(message == CloudflareError.tokenInvalid.userMessage)
        #expect(!sawProjectsCall(world))
    }

    @Test func openProjectGoneProjectFailsWithoutSettings() async throws {
        let world = try await makeWorld()
        world.api.projectsResult = .success([
            project(id: "p-other", name: "other", canonical: nil)
        ])
        let outcome = await world.router.handle(.openProject(reference()))
        #expect(outcome == .failed(message: PagesOperationError.projectNotFound.userMessage))
    }

    @Test func openProjectCredentialFailureMarksInvalidAndAsksSettings() async throws {
        let world = try await makeWorld()
        world.api.projectsResult = .failure(CloudflareError.tokenInvalid)
        world.projects.replace(
            accountID: "00000000000000000000000000000acc",
            projects: [project(id: "p-site", name: "site", canonical: nil)]
        )
        let outcome = await world.router.handle(.openProject(reference()))
        guard case .credentialUnavailable(_, let needsSettings) = outcome else {
            Issue.record("expected credentialUnavailable, got \(outcome)")
            return
        }
        #expect(needsSettings)
        #expect(world.accounts.accounts.first?.state == .tokenInvalid)
        #expect(world.projects.projectsByAccount["00000000000000000000000000000acc"] == nil)
    }

    @Test func openProjectTransientErrorKeepsCredential() async throws {
        let world = try await makeWorld()
        world.api.projectsResult = .failure(CloudflareError.offline)
        let outcome = await world.router.handle(.openProject(reference()))
        guard case .failed = outcome else {
            Issue.record("expected failed, got \(outcome)")
            return
        }
        #expect(world.accounts.accounts.first?.state == .upToDate)
        #expect(world.projects.projectsByAccount["00000000000000000000000000000acc"] == nil)
    }

    @Test func openProjectUnknownErrorUsesActionFallbackWithoutTypeName() async throws {
        struct Boom: Error {}
        let world = try await makeWorld()
        world.api.projectsResult = .failure(Boom())
        let outcome = await world.router.handle(.openProject(reference()))
        #expect(outcome == .failed(message: "An unknown error occurred; try again later."))
    }

    // MARK: 通知回滚

    @Test func rollbackIntentResolvesPreviewWithoutPOST() async throws {
        let world = try await makeWorld()
        let site = project(id: "p-site", name: "site", canonical: deployment(id: "cur"))
        world.api.projectsResult = .success([site])
        world.api.deploymentsResult = .success([deployment(id: "cur"), deployment(id: "old")])

        let outcome = await world.router.handle(.rollback(rollbackRequest()))
        guard case .rollbackReady(let readyRequest, let readyProject, let target) = outcome else {
            Issue.record("expected rollbackReady, got \(outcome)")
            return
        }
        #expect(readyRequest == rollbackRequest())
        #expect(readyProject.id == "p-site")
        #expect(target.id == "old")
        #expect(world.api.rollbackIDs.isEmpty)
    }

    @Test func rollbackIntentUnusableCredentialAsksSettingsWithZeroNetwork() async throws {
        let world = try await makeWorld()
        world.accounts.markInvalid(accountID: "00000000000000000000000000000acc", failure: .tokenInvalid)
        let outcome = await world.router.handle(.rollback(rollbackRequest()))
        guard case .credentialUnavailable(_, let needsSettings) = outcome else {
            Issue.record("expected credentialUnavailable, got \(outcome)")
            return
        }
        #expect(needsSettings)
        #expect(!sawProjectsCall(world))
    }

    @Test func rollbackIntentResolveFailureSurfacesCoreMessage() async throws {
        let world = try await makeWorld()
        world.api.projectsResult = .success([
            project(id: "p-site", name: "site", canonical: deployment(id: "X"))
        ])
        world.api.deploymentsResult = .success([deployment(id: "X"), deployment(id: "old")])
        let outcome = await world.router.handle(.rollback(rollbackRequest()))
        #expect(outcome == .failed(message: PagesOperationError.productionChanged.userMessage))
        #expect(world.api.rollbackIDs.isEmpty)
    }

    @Test func invalidAccountCopyFollowsRecordedFailureReason() async throws {
        // 读 403 标失效的账号：文案点名缺权限，与设置页 TokenOnboarding 同源，不误报「过期」
        let world = try await makeWorld()
        world.accounts.markInvalid(accountID: "00000000000000000000000000000acc", failure: .permissionDenied)
        let outcome = await world.router.handle(.openProject(reference()))
        #expect(outcome == .credentialUnavailable(
            message: CloudflareError.permissionDenied.userMessage, needsSettings: true
        ))
        #expect(!sawProjectsCall(world))
    }

    @Test func rollbackIntentCredentialFailureMarksInvalidLikeOpenProject() async throws {
        let world = try await makeWorld()
        world.api.projectsResult = .failure(CloudflareError.tokenInvalid)
        world.projects.replace(
            accountID: "00000000000000000000000000000acc",
            projects: [project(id: "p-site", name: "site", canonical: nil)]
        )
        let outcome = await world.router.handle(.rollback(rollbackRequest()))
        #expect(outcome == .credentialUnavailable(
            message: CloudflareError.tokenInvalid.userMessage, needsSettings: true
        ))
        #expect(world.accounts.accounts.first?.credentialFailure == .tokenInvalid)
        #expect(world.projects.projectsByAccount["00000000000000000000000000000acc"] == nil)
    }

    @Test func revokeDuringInFlightOpenDropsStaleResult() async throws {
        // 深链在途期间撤销账号：旧 token 读到的列表不写回账本（撤销的账号不复活）
        let world = try await makeWorld()
        let accountID = "00000000000000000000000000000acc"
        world.api.projectsResult = .success([project(id: "p-site", name: "site", canonical: nil)])
        world.api.suspendProjectsFor = [accountID]
        let intent = Task { await world.router.handle(.openProject(reference())) }
        for _ in 0..<200 where !world.api.isProjectsSuspended(accountID) {
            try await Task.sleep(for: .milliseconds(5))
        }
        world.accounts.revoke(accountID: accountID)
        world.api.resumeProjects(accountID)
        #expect(await intent.value == .superseded)
        #expect(world.accounts.accounts.isEmpty)
        #expect(world.projects.projectsByAccount[accountID] == nil)
    }

    @Test func reenteredSameTokenDuringOpenDropsStaleSuccess() async throws {
        let world = try await makeWorld()
        let accountID = "00000000000000000000000000000acc"
        world.api.projectsResult = .success([project(id: "p-site", name: "site", canonical: nil)])
        world.api.suspendProjectsFor = [accountID]
        let intent = Task { await world.router.handle(.openProject(reference())) }
        for _ in 0..<200 where !world.api.isProjectsSuspended(accountID) {
            try await Task.sleep(for: .milliseconds(5))
        }
        _ = try await world.accounts.addToken("tok")
        world.api.resumeProjects(accountID)
        #expect(await intent.value == .superseded)
        #expect(world.projects.projectsByAccount[accountID] == nil)
        #expect(world.accounts.accounts.first?.state == .upToDate)
    }

    @Test func reenteredSameTokenDuringOpen401DoesNotInvalidate() async throws {
        let world = try await makeWorld()
        let accountID = "00000000000000000000000000000acc"
        world.api.projectsResult = .failure(CloudflareError.tokenInvalid)
        world.api.suspendProjectsFor = [accountID]
        let intent = Task { await world.router.handle(.openProject(reference())) }
        for _ in 0..<200 where !world.api.isProjectsSuspended(accountID) {
            try await Task.sleep(for: .milliseconds(5))
        }
        _ = try await world.accounts.addToken("tok")
        world.api.resumeProjects(accountID)
        #expect(await intent.value == .superseded)
        #expect(world.accounts.accounts.first?.state == .upToDate)
    }

    @Test func reenteredSameTokenDuringRollbackPreviewDoesNotInvalidate() async throws {
        let world = try await makeWorld()
        let accountID = "00000000000000000000000000000acc"
        world.api.projectsResult = .failure(CloudflareError.tokenInvalid)
        world.api.suspendProjectsFor = [accountID]
        let intent = Task { await world.router.handle(.rollback(rollbackRequest())) }
        for _ in 0..<200 where !world.api.isProjectsSuspended(accountID) {
            try await Task.sleep(for: .milliseconds(5))
        }
        _ = try await world.accounts.addToken("tok")
        world.api.resumeProjects(accountID)
        #expect(await intent.value == .superseded)
        #expect(world.accounts.accounts.first?.state == .upToDate)
    }

    // MARK: 代际竞态（连点通知 / 冷启动深链）

    /// 可控的恢复闸门：记录进入次数，`release` 放行全部等待者。
    /// Router 在 MainActor 上 await 它；测试与放行也都在 MainActor——锁免费且无竞态。
    @MainActor
    private final class RestoreGate {
        private var released = false
        private var continuations: [CheckedContinuation<Void, Never>] = []
        private(set) var entries = 0

        func wait() async {
            entries += 1
            if released { return }
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                if released {
                    cont.resume()
                    return
                }
                continuations.append(cont)
            }
        }

        func release() {
            released = true
            let pending = continuations
            continuations = []
            pending.forEach { $0.resume() }
        }
    }

    @Test func secondIntentSupersedesFirstWhileWaitingForRestore() async throws {
        let gate = RestoreGate()
        let world = try await makeWorld(waitUntilRestored: { await gate.wait() })
        world.api.projectsResult = .success([
            project(id: "p-site", name: "site", canonical: deployment(id: "cur"))
        ])
        world.api.deploymentsResult = .success([deployment(id: "cur"), deployment(id: "old")])

        // 连点两条通知：第一个意图卡在恢复闸门，第二个接管代际后第一个静默丢弃
        let first = Task { await world.router.handle(.openProject(reference())) }
        for _ in 0..<200 where gate.entries == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        let second = Task { await world.router.handle(.rollback(rollbackRequest())) }
        for _ in 0..<200 where gate.entries < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        gate.release()

        #expect(await first.value == .superseded)
        guard case .rollbackReady = await second.value else {
            Issue.record("expected rollbackReady, got \(await second.value)")
            return
        }
        #expect(world.api.rollbackIDs.isEmpty)
    }

    @Test func successiveIntentsRemainIndependent() async throws {
        let gate = RestoreGate()
        let world = try await makeWorld(waitUntilRestored: { await gate.wait() })
        world.api.projectsResult = .success([
            project(id: "p-site", name: "site", canonical: deployment(id: "cur"))
        ])

        gate.release()
        let first = await world.router.handle(.openProject(reference()))
        guard case .projectReady = first else {
            Issue.record("expected projectReady, got \(first)")
            return
        }
        let second = await world.router.handle(.openProject(reference()))
        guard case .projectReady = second else {
            Issue.record("expected projectReady, got \(second)")
            return
        }
    }

    // MARK: 入站通知解析（resolve）

    private func encoded(_ payload: NotificationPayload) throws -> String {
        let data = try JSONEncoder().encode(payload)
        return try #require(String(data: data, encoding: .utf8))
    }

    @Test func resolveDefaultActionOpensProject() throws {
        let payload = NotificationPayload(project: reference(), rollback: rollbackRequest())
        // 点通知主体走系统默认 action；payload 里的 rollback 对默认 action 无意义
        let intent = ExternalIntentRouter.resolve(
            actionIdentifier: UNNotificationDefaultActionIdentifier,
            payloadJSON: try encoded(payload)
        )
        #expect(intent == .openProject(reference()))
    }

    @Test func resolveRollbackActionRoutesRollbackRequest() throws {
        let payload = NotificationPayload(project: reference(), rollback: rollbackRequest())
        let intent = ExternalIntentRouter.resolve(
            actionIdentifier: DeploymentNotice.rollbackActionID,
            payloadJSON: try encoded(payload)
        )
        #expect(intent == .rollback(rollbackRequest()))
    }

    @Test func resolveRollbackActionWithoutTargetFallsBackToPanel() throws {
        // 失败通知也带 payload 但没有回滚目标：点「回滚…」只唤起面板
        let payload = NotificationPayload(project: reference(), rollback: nil)
        let intent = ExternalIntentRouter.resolve(
            actionIdentifier: DeploymentNotice.rollbackActionID,
            payloadJSON: try encoded(payload)
        )
        #expect(intent == nil)
    }

    @Test func resolveCorruptJSONFallsBackToPanel() {
        let intent = ExternalIntentRouter.resolve(
            actionIdentifier: UNNotificationDefaultActionIdentifier,
            payloadJSON: "not-json{"
        )
        #expect(intent == nil)
    }

    @Test func resolveMissingPayloadFallsBackToPanel() {
        let intent = ExternalIntentRouter.resolve(
            actionIdentifier: UNNotificationDefaultActionIdentifier,
            payloadJSON: nil
        )
        #expect(intent == nil)
    }

    @Test func resolveOldVersionFallsBackToPanel() throws {
        let payload = NotificationPayload(
            version: NotificationPayload.currentVersion - 1,
            project: reference(),
            rollback: rollbackRequest()
        )
        let intent = ExternalIntentRouter.resolve(
            actionIdentifier: UNNotificationDefaultActionIdentifier,
            payloadJSON: try encoded(payload)
        )
        #expect(intent == nil)
    }
}
