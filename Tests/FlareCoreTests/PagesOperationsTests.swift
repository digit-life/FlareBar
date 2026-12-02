import Foundation
import Testing
import os
@testable import FlareCore
import FlareWidgetShared

/// `PagesOperations` 需要 `CloudflareAPI & DirectUploadAPI`。继承 `FakeAPI` 拿到可配置
/// Cloudflare 实现（不采用 `CloudflareAPINarrowStub`）。
final class CombinedAPI: FakeAPI, DirectUploadAPI, @unchecked Sendable {
    let upload = StubDirectUploadAPI()

    func uploadToken(token: String, accountID: String, projectName: String) async throws -> String {
        try await upload.uploadToken(token: token, accountID: accountID, projectName: projectName)
    }
    func checkMissingAssets(jwt: String, hashes: [String]) async throws -> [String] {
        try await upload.checkMissingAssets(jwt: jwt, hashes: hashes)
    }
    func uploadAssets(jwt: String, assets: [SiteAsset]) async throws -> Int {
        try await upload.uploadAssets(jwt: jwt, assets: assets)
    }
    func upsertHashes(jwt: String, hashes: [String]) async throws {
        try await upload.upsertHashes(jwt: jwt, hashes: hashes)
    }
    func createDeployment(
        token: String, accountID: String, projectName: String,
        manifest: [String: String], branch: String, commitMessage: String
    ) async throws -> Deployment {
        try await upload.createDeployment(
            token: token, accountID: accountID, projectName: projectName,
            manifest: manifest, branch: branch, commitMessage: commitMessage
        )
    }
}

@MainActor
struct PagesOperationsTests {
    private func project(
        name: String = "site",
        productionBranch: String? = "main",
        canonical: Deployment? = nil
    ) -> PagesProject {
        PagesProject(
            id: "p-\(name)", name: name, subdomain: nil,
            productionBranch: productionBranch, createdOn: nil, canonicalDeployment: canonical
        )
    }

    private func dep(
        id: String,
        env: String = "production",
        status: StageStatus = .success,
        trigger: String? = nil
    ) -> Deployment {
        Deployment(
            id: id, environment: env, url: "https://\(id).pages.dev", aliases: nil,
            latestStage: Stage(name: "deploy", status: status, startedOn: nil, endedOn: nil),
            stages: nil,
            deploymentTrigger: trigger.map { DeploymentTrigger(type: $0, metadata: nil) },
            createdOn: nil, modifiedOn: nil, isSkipped: nil
        )
    }

    private func siteRoot(fileName: String = "index.html", extra: ((URL) throws -> Void)? = nil) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pages-ops-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("ok".utf8).write(to: root.appendingPathComponent(fileName))
        try extra?(root)
        return root
    }

    private func makeOps(token: Bool = true) async throws -> (
        CombinedAPI, AccountStore, ProjectStore, DeploymentStore, UploadStore, PagesOperations
    ) {
        let api = CombinedAPI()
        api.accountsResult = .success([CloudflareAccount(id: "00000000000000000000000000000acc", name: "A")])
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api)
        if token {
            _ = try await accounts.addToken("tok")
        }
        let projects = ProjectStore()
        let deployments = DeploymentStore()
        let uploads = UploadStore()
        let pages = PagesOperations(
            projects: projects, uploads: uploads, deployments: deployments,
            accounts: accounts, api: api
        )
        return (api, accounts, projects, deployments, uploads, pages)
    }

    /// 拖入等价物：从账本取项目 stage 出 draft；accountID 指定其他账号可测异账号解析。
    private func stageDraft(
        _ pages: PagesOperations,
        projects: ProjectStore,
        urls: [URL],
        projectName: String,
        accountID: String
    ) async throws -> UploadStore.Draft {
        if let project = projects.projectsByAccount[accountID]?
            .first(where: { $0.name == projectName })
        {
            return try await pages.stage(urls: urls, accountID: accountID, project: project)
        }
        // 账本没有该项目（异账号用例）：用最小项目占位构造 draft，解析由 deploy 负责
        return try await pages.stage(
            urls: urls, accountID: accountID,
            project: PagesProject(
                id: "p-\(projectName)", name: projectName, subdomain: nil,
                productionBranch: "main", createdOn: nil, canonicalDeployment: nil
            )
        )
    }

    @Test func secondDeployWhileActiveIsBusyAndStageMakesNoDraft() async throws {
        let (api, _, projects, _, uploads, pages) = try await makeOps()
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [project()])
        api.upload.slowUpload = true
        let root = try siteRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let draft = try await stageDraft(pages, projects: projects, urls: [root], projectName: "site",
                                   accountID: "00000000000000000000000000000acc")

        let first = Task { @MainActor in
            try await pages.deploy(
                draft: draft, intent: .environment(.preview), confirmed: false
            )
        }
        // 等首个 deploy 停在慢 uploadAssets，uploadToken 计数此后才稳定
        for _ in 0..<200 where api.upload.lastUploadAssetCounts.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(uploads.isActive)
        let tokenCalls = api.upload.calls.filter { $0 == "uploadToken" }.count

        await #expect(throws: PagesOperationError.busy) {
            try await pages.deploy(
                draft: draft, intent: .environment(.preview), confirmed: false
            )
        }
        #expect(api.upload.calls.filter { $0 == "uploadToken" }.count == tokenCalls)

        // 活跃上传期间拖入：stage 拒绝，草稿不动
        await #expect(throws: PagesOperationError.busy) {
            try await stageDraft(pages, projects: projects, urls: [root], projectName: "site",
                           accountID: "00000000000000000000000000000acc")
        }
        #expect(uploads.draft == nil)

        uploads.cancel()
        _ = try? await first.value
        #expect(!uploads.isActive)
    }

    @Test func mutateBusyRejectsSecondWithoutPOST() async throws {
        let (api, _, projects, deployments, _, pages) = try await makeOps()
        let old = dep(id: "old")
        let current = dep(id: "cur")
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [project(canonical: current)])
        api.deploymentsResult = .success([old, current])
        api.rollbackResult = .success(old)
        api.suspendDeployments = true

        let first = Task { @MainActor in
            try await pages.mutate(
                operation: .rollback, projectName: "site", accountID: "00000000000000000000000000000acc",
                deploymentID: "old", confirmed: true
            )
        }
        for _ in 0..<200 where api.deploymentsGate == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(api.deploymentsGate != nil)

        await #expect(throws: PagesOperationError.busy) {
            try await pages.mutate(
                operation: .rollback, projectName: "site", accountID: "00000000000000000000000000000acc",
                deploymentID: "old", confirmed: true
            )
        }
        #expect(api.rollbackIDs.isEmpty)
        #expect(deployments.mutatingDeploymentID == "old")

        api.deploymentsGate?.resume()
        _ = try await first.value
        #expect(deployments.mutatingDeploymentID == nil)
        #expect(api.rollbackIDs == ["old"])
    }

    @Test func successfulPOSTThenPanelSwitchStillSucceedsWithoutSecondPOST() async throws {
        let (api, _, projects, deployments, _, pages) = try await makeOps()
        let old = dep(id: "old")
        let current = dep(id: "cur")
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [project(canonical: current)])
        api.deploymentsResult = .success([old, current])
        api.rollbackResult = .success(old)
        api.suspendRollback = true
        deployments.select(
            DeploymentStore.Selection(accountID: "00000000000000000000000000000acc", projectName: "site"),
            project: project(canonical: current)
        )
        var refreshed = 0
        pages.onRefresh = { refreshed += 1 }

        let task = Task { @MainActor in
            try await pages.mutate(
                operation: .rollback, projectName: "site", accountID: "00000000000000000000000000000acc",
                deploymentID: "old", confirmed: true
            )
        }
        for _ in 0..<200 where api.rollbackGate == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(api.rollbackIDs == ["old"])
        deployments.select(
            DeploymentStore.Selection(accountID: "00000000000000000000000000000acc", projectName: "other"),
            project: project(name: "other")
        )
        api.rollbackGate?.resume()
        let report = try await task.value
        #expect(!report.appliedToCurrentPanel)
        #expect(report.deployment.id == "old")
        #expect(refreshed == 1)
        #expect(api.rollbackIDs == ["old"])
        #expect(deployments.actionError == nil)
    }

    @Test func deployWithForeignAccountRejectsWithZeroNetwork() async throws {
        // accountID 是一等键：只在该账号账本内解析。跨账号同名项目不再歧义，指定别的账号即找不到。
        let (api, accounts, projects, _, uploads, pages) = try await makeOps()
        api.accountsResult = .success([
            CloudflareAccount(id: "00000000000000000000000000000acc", name: "A"),
            CloudflareAccount(id: "0000000000000000000000000000acc2", name: "B"),
        ])
        _ = try await accounts.addToken("tok")
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [project()])
        let root = try siteRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let draft = try await stageDraft(pages, projects: projects, urls: [root], projectName: "site",
                                   accountID: "0000000000000000000000000000acc2")

        await #expect(throws: PagesOperationError.projectNotFound.withLanded(true)) {
            try await pages.deploy(draft: draft, intent: .environment(.preview), confirmed: false)
        }
        #expect(api.upload.calls.isEmpty)
        #expect(!uploads.isActive)
    }

    @Test func missingTokenRejectsReleasesSlotAndMakesNoNetwork() async throws {
        let (api, _, projects, deployments, uploads, pages) = try await makeOps(token: false)
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [project()])
        let root = try siteRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let draft = try await stageDraft(pages, projects: projects, urls: [root], projectName: "site",
                                   accountID: "00000000000000000000000000000acc")

        await #expect(throws: PagesOperationError.noToken.withLanded(true)) {
            try await pages.deploy(draft: draft, intent: .environment(.preview), confirmed: false)
        }
        #expect(api.upload.calls.isEmpty)
        #expect(!uploads.isActive)

        await #expect(throws: PagesOperationError.noToken) {
            try await pages.mutate(
                operation: .rollback, projectName: "site", accountID: "00000000000000000000000000000acc",
                deploymentID: "old", confirmed: true
            )
        }
        #expect(api.rollbackIDs.isEmpty)
        #expect(deployments.mutatingDeploymentID == nil)
    }

    @Test func liveCanonicalRereadRejectsCurrentProduction() async throws {
        let (api, _, projects, deployments, _, pages) = try await makeOps()
        let old = dep(id: "old")
        let frozen = project(canonical: dep(id: "other"))
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [project(canonical: old)])
        deployments.select(
            DeploymentStore.Selection(accountID: "00000000000000000000000000000acc", projectName: "site"),
            project: frozen
        )
        api.deploymentsResult = .success([old])

        await #expect(throws: PagesOperationError.ineligible) {
            try await pages.mutate(
                operation: .rollback, projectName: "site", accountID: "00000000000000000000000000000acc",
                deploymentID: "old", confirmed: true
            )
        }
        #expect(api.rollbackIDs.isEmpty)
    }

    @Test func eightyPercentWarningsDoNotBlockAndOneHundredScanMakesNoUpload() async throws {
        let (api, _, projects, _, uploads, pages) = try await makeOps()
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [project()])
        let warnedRoot = try siteRoot()
        defer { try? FileManager.default.removeItem(at: warnedRoot) }
        let nested = warnedRoot.appendingPathComponent(String(repeating: "d", count: 200), isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("ok".utf8).write(
            to: nested.appendingPathComponent(String(repeating: "f", count: 207))
        )
        let warnedDraft = try await stageDraft(pages, projects: projects, urls: [warnedRoot], projectName: "site",
                                         accountID: "00000000000000000000000000000acc")

        let report = try await pages.deploy(
            draft: warnedDraft, intent: .environment(.preview), confirmed: false
        )
        #expect(!report.warnings.isEmpty)
        #expect(report.warnings.contains { $0.message.contains("80%") })
        #expect(!uploads.isActive)
        #expect(api.upload.calls.contains("createDeployment"))

        let hard = try siteRoot { root in
            var dir = root
            dir.appendPathComponent(String(repeating: "d", count: 200), isDirectory: true)
            dir.appendPathComponent(String(repeating: "e", count: 200), isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("x".utf8).write(
                to: dir.appendingPathComponent(String(repeating: "f", count: 120))
            )
        }
        defer { try? FileManager.default.removeItem(at: hard) }
        let before = api.upload.calls.filter { $0 == "uploadToken" }.count
        // 限额硬失败在 stage（唯一扫描点）就暴露，不再进入 deploy
        await #expect(throws: PagesOperationError.self) {
            try await stageDraft(pages, projects: projects, urls: [hard], projectName: "site",
                           accountID: "00000000000000000000000000000acc")
        }
        #expect(api.upload.calls.filter { $0 == "uploadToken" }.count == before)
        #expect(!uploads.isActive)
    }

    @Test func unconfirmedProductionDeployRollbackRetryAreRejected() async throws {
        let (api, _, projects, _, uploads, pages) = try await makeOps()
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [project()])
        let finish = OSAllocatedUnfairLock<UploadStore.Completion?>(initialState: nil)
        uploads.onFinish = { completion in finish.withLock { $0 = completion } }
        let root = try siteRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let draft = try await stageDraft(pages, projects: projects, urls: [root], projectName: "site",
                                   accountID: "00000000000000000000000000000acc")

        await #expect(throws: PagesOperationError.confirmationRequired) {
            try await pages.deploy(
                draft: draft, intent: .environment(.production), confirmed: false
            )
        }
        #expect(api.upload.calls.isEmpty)
        #expect(!uploads.isActive)
        #expect(uploads.phase == .idle)  // 拒绝不是失败：不写 .failed
        #expect(uploads.draft != nil)    // 草稿未消费

        // 拒绝零副作用：不触发 onFinish（不发失败通知）
        #expect(finish.withLock { $0 } == nil)

        await #expect(throws: PagesOperationError.confirmationRequired) {
            try await pages.mutate(
                operation: .rollback, projectName: "site", accountID: "00000000000000000000000000000acc",
                deploymentID: "old", confirmed: false
            )
        }
        await #expect(throws: PagesOperationError.confirmationRequired) {
            try await pages.mutate(
                operation: .retry, projectName: "site", accountID: "00000000000000000000000000000acc",
                deploymentID: "fail", confirmed: false
            )
        }
        #expect(api.rollbackIDs.isEmpty)
        #expect(api.retryIDs.isEmpty)

        // 拒绝没有毒化 store：同一草稿确认后重试，提交有效生产名
        let report = try await pages.deploy(
            draft: draft, intent: .environment(.production), confirmed: true
        )
        #expect(api.upload.calls.contains("createDeployment"))
        #expect(api.upload.branches == ["main"])
        _ = report
    }

    @Test func cancelAbortsEntryStartedUpload() async throws {
        let (api, _, projects, _, uploads, pages) = try await makeOps()
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [project()])
        api.upload.slowUpload = true
        let root = try siteRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let draft = try await stageDraft(pages, projects: projects, urls: [root], projectName: "site",
                                   accountID: "00000000000000000000000000000acc")

        let task = Task { @MainActor in
            try await pages.deploy(
                draft: draft, intent: .environment(.preview), confirmed: false
            )
        }
        for _ in 0..<200 where api.upload.lastUploadAssetCounts.isEmpty && !Task.isCancelled {
            try await Task.sleep(for: .milliseconds(10))
        }
        uploads.cancel()
        // 取消不是失败：deploy 抛 CancellationError 本身（横幅由 store 写 .canceled）
        await #expect(throws: CancellationError.self) {
            try await task.value
        }
        #expect(!uploads.isActive)
        if case .canceled = uploads.phase {
            // ok
        } else {
            Issue.record("expected canceled, got \(uploads.phase)")
        }
    }

    @Test func nilCanonicalStillAllowsHistoricalProductionRollback() async throws {
        let (api, _, projects, deployments, _, pages) = try await makeOps()
        let old = dep(id: "old")
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [project(canonical: nil)])
        api.deploymentsResult = .success([old])
        api.rollbackResult = .success(old)
        deployments.select(DeploymentStore.Selection(accountID: "00000000000000000000000000000acc", projectName: "site"))

        let report = try await pages.mutate(
            operation: .rollback, projectName: "site", accountID: "00000000000000000000000000000acc",
            deploymentID: "old", confirmed: true
        )
        #expect(report.deployment.id == "old")
        #expect(report.appliedToCurrentPanel)
        #expect(api.rollbackIDs == ["old"])
    }

    @Test func expectedCanonicalMismatchRejectsWithoutPOST() async throws {
        let (api, _, projects, deployments, _, pages) = try await makeOps()
        let old = dep(id: "old")
        let current = dep(id: "N")
        let live = dep(id: "X")
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [project(canonical: current)])
        api.projectsResult = .success([project(canonical: live)])
        api.deploymentsResult = .success([old, current, live])
        api.rollbackResult = .success(old)
        deployments.select(DeploymentStore.Selection(accountID: "00000000000000000000000000000acc", projectName: "site"))

        await #expect(throws: PagesOperationError.productionChanged.withLanded(true)) {
            try await pages.mutate(
                operation: .rollback, projectName: "site", accountID: "00000000000000000000000000000acc",
                deploymentID: "old", confirmed: true, expectedCanonicalID: "N"
            )
        }
        #expect(api.rollbackIDs.isEmpty)
        #expect(api.calls.contains { $0.endpoint == "projects" })
    }

    @Test func expectedCanonicalMatchPostsExactTargetNotRecentSuccess() async throws {
        let (api, _, projects, deployments, _, pages) = try await makeOps()
        let old = dep(id: "old")
        let current = dep(id: "N")
        let recent = dep(id: "Q")
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [project(canonical: current)])
        api.projectsResult = .success([project(canonical: current)])
        api.deploymentsResult = .success([recent, current, old])
        api.rollbackResult = .success(old)
        deployments.select(DeploymentStore.Selection(accountID: "00000000000000000000000000000acc", projectName: "site"))

        let report = try await pages.mutate(
            operation: .rollback, projectName: "site", accountID: "00000000000000000000000000000acc",
            deploymentID: "old", confirmed: true, expectedCanonicalID: "N"
        )
        #expect(report.deployment.id == "old")
        #expect(api.rollbackIDs == ["old"])
        #expect(!api.rollbackIDs.contains("Q"))
    }

    @Test func backToBackDeployAndMutateOccupyBeforeAwait() async throws {
        let (api, _, projects, _, uploads, pages) = try await makeOps()
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [project(canonical: dep(id: "cur"))])
        api.upload.slowUpload = true
        api.deploymentsResult = .success([dep(id: "old"), dep(id: "cur")])
        api.rollbackResult = .success(dep(id: "old"))
        api.suspendDeployments = true
        let root = try siteRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let draft = try await stageDraft(pages, projects: projects, urls: [root], projectName: "site",
                                   accountID: "00000000000000000000000000000acc")

        let firstDeploy = Task { @MainActor in
            try await pages.deploy(draft: draft, intent: .environment(.preview), confirmed: false)
        }
        let secondDeploy = Task { @MainActor in
            try await pages.deploy(draft: draft, intent: .environment(.preview), confirmed: false)
        }
        for _ in 0..<50 { try await Task.sleep(for: .milliseconds(10)); if uploads.isActive { break } }
        uploads.cancel()
        var deployBusy = 0
        for result in [await firstDeploy.result, await secondDeploy.result] {
            if case .failure(let error) = result, error as? PagesOperationError == .busy {
                deployBusy += 1
            }
        }
        #expect(deployBusy == 1)

        let firstMutate = Task { @MainActor in
            try await pages.mutate(
                operation: .rollback, projectName: "site", accountID: "00000000000000000000000000000acc",
                deploymentID: "old", confirmed: true
            )
        }
        let secondMutate = Task { @MainActor in
            try await pages.mutate(
                operation: .rollback, projectName: "site", accountID: "00000000000000000000000000000acc",
                deploymentID: "old", confirmed: true
            )
        }
        for _ in 0..<200 where api.deploymentsGate == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        api.deploymentsGate?.resume()
        var mutateBusy = 0
        for result in [await firstMutate.result, await secondMutate.result] {
            if case .failure(let error) = result, error as? PagesOperationError == .busy {
                mutateBusy += 1
            }
        }
        #expect(mutateBusy == 1)
        #expect(api.rollbackIDs.count == 1)
    }

    @Test func mutateWithForeignAccountRejectsWithZeroNetwork() async throws {
        let (api, accounts, projects, deployments, _, pages) = try await makeOps()
        api.accountsResult = .success([
            CloudflareAccount(id: "00000000000000000000000000000acc", name: "A"),
            CloudflareAccount(id: "0000000000000000000000000000acc2", name: "B"),
        ])
        _ = try await accounts.addToken("tok")
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [project()])

        await #expect(throws: PagesOperationError.projectNotFound) {
            try await pages.mutate(
                operation: .rollback, projectName: "site", accountID: "0000000000000000000000000000acc2",
                deploymentID: "old", confirmed: true
            )
        }
        #expect(api.deploymentCalls.isEmpty)
        #expect(api.rollbackIDs.isEmpty)
        #expect(deployments.mutatingDeploymentID == nil)
    }

    @Test func ineligibleOnSelectedPanelWritesUserMessage() async throws {
        let (api, _, projects, deployments, _, pages) = try await makeOps()
        let old = dep(id: "old")
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [project(canonical: old)])
        deployments.select(
            DeploymentStore.Selection(accountID: "00000000000000000000000000000acc", projectName: "site"),
            project: project(canonical: old)
        )
        api.deploymentsResult = .success([old])

        await #expect(throws: PagesOperationError.ineligible) {
            try await pages.mutate(
                operation: .rollback, projectName: "site", accountID: "00000000000000000000000000000acc",
                deploymentID: "old", confirmed: true
            )
        }
        #expect(deployments.actionError == PagesOperationError.ineligible.userMessage)
        #expect(api.rollbackIDs.isEmpty)
    }

    @Test func mutateThrowBeforePerformIsNotLanded() async throws {
        let (_, _, projects, deployments, _, pages) = try await makeOps()
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [project()])
        deployments.select(
            DeploymentStore.Selection(accountID: "00000000000000000000000000000acc", projectName: "site")
        )
        do {
            _ = try await pages.mutate(
                operation: .rollback, projectName: "site", accountID: "00000000000000000000000000000acc",
                deploymentID: "old", confirmed: false
            )
            Issue.record("expected confirmationRequired")
        } catch let error as PagesOperationError {
            #expect(error == .confirmationRequired)
            #expect(!error.landed)
        } catch {
            Issue.record("unexpected \(error)")
        }
        #expect(deployments.actionError == nil)
        #expect(deployments.mutatingDeploymentID == nil)
    }

    @Test func mutateThrowInsidePerformWhileSelectedIsLanded() async throws {
        let (api, _, projects, deployments, _, pages) = try await makeOps()
        let old = dep(id: "old")
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [project(canonical: old)])
        deployments.select(
            DeploymentStore.Selection(accountID: "00000000000000000000000000000acc", projectName: "site"),
            project: project(canonical: old)
        )
        api.deploymentsResult = .success([old])
        do {
            _ = try await pages.mutate(
                operation: .rollback, projectName: "site", accountID: "00000000000000000000000000000acc",
                deploymentID: "old", confirmed: true
            )
            Issue.record("expected ineligible")
        } catch let error as PagesOperationError {
            #expect(error == .ineligible)
            #expect(error.landed)
            #expect(error.userMessage == PagesOperationError.ineligible.userMessage)
        } catch {
            Issue.record("unexpected \(error)")
        }
        #expect(deployments.actionError == PagesOperationError.ineligible.userMessage)
    }

    @Test func mutateThrowAfterLeavingSelectionIsNotLanded() async throws {
        let (api, _, projects, deployments, _, pages) = try await makeOps()
        let old = dep(id: "old")
        let current = dep(id: "cur")
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [project(canonical: current)])
        api.deploymentsResult = .success([old, current])
        api.rollbackResult = .failure(CloudflareError.api(status: 403, message: "denied", code: nil))
        api.suspendRollback = true
        deployments.select(
            DeploymentStore.Selection(accountID: "00000000000000000000000000000acc", projectName: "site"),
            project: project(canonical: current)
        )

        let task = Task { @MainActor in
            try await pages.mutate(
                operation: .rollback, projectName: "site", accountID: "00000000000000000000000000000acc",
                deploymentID: "old", confirmed: true
            )
        }
        for _ in 0..<200 where api.rollbackGate == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(api.rollbackIDs == ["old"])
        deployments.select(
            DeploymentStore.Selection(accountID: "00000000000000000000000000000acc", projectName: "other"),
            project: project(name: "other")
        )
        api.rollbackGate?.resume()
        do {
            _ = try await task.value
            Issue.record("expected failure")
        } catch let error as PagesOperationError {
            #expect(!error.landed)
            #expect(error.userMessage == PagesOperationError.pagesEditRequired.userMessage)
        } catch {
            Issue.record("unexpected \(error)")
        }
        #expect(deployments.actionError == nil)
    }

    @Test func createPagesProjectUpsertsThenProductionDeploySkipsSecondConfirm() async throws {
        let (api, _, projects, _, _, pages) = try await makeOps()
        let created = project(name: "new-site", productionBranch: "main")
        api.createProjectResult = .success(created)
        let root = try siteRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let seeded = try await pages.createPagesProject(
            accountID: "00000000000000000000000000000acc",
            name: "new-site",
            productionBranch: "main"
        )
        #expect(seeded.name == "new-site")
        #expect(api.createdProjects.count == 1)
        #expect(api.createdProjects[0].accountID == "00000000000000000000000000000acc")
        #expect(api.createdProjects[0].name == "new-site")
        #expect(api.createdProjects[0].productionBranch == "main")
        #expect(projects.projectsByAccount["00000000000000000000000000000acc"]?.map(\.name) == ["new-site"])

        let draft = try await stageDraft(pages, projects: projects, urls: [root], projectName: "new-site",
                                   accountID: "00000000000000000000000000000acc")
        let report = try await pages.deploy(draft: draft, intent: .branch("main"), confirmed: true)
        #expect(report.environment == .production)
        #expect(report.branch == "main")
        #expect(api.upload.calls.contains("createDeployment"))
    }

    @Test func createPagesProjectConflictDoesNotSeedStoreOrUpload() async throws {
        let (api, accounts, projects, _, _, pages) = try await makeOps()
        api.createProjectResult = .failure(CloudflareError.api(
            status: 400,
            message: "Project already exists. Please choose a different project name.",
            code: 8000009
        ))
        await #expect(throws: PagesOperationError.projectNameTaken("taken")) {
            try await pages.createPagesProject(
                accountID: "00000000000000000000000000000acc",
                name: "taken",
                productionBranch: "main"
            )
        }
        #expect(projects.projectsByAccount["00000000000000000000000000000acc"] == nil)
        #expect(api.upload.calls.isEmpty)
        #expect(accounts.accounts.first?.state == .upToDate)
    }

    @Test func createPagesProject403DoesNotMarkAccountInvalid() async throws {
        let (api, accounts, projects, _, _, pages) = try await makeOps()
        api.createProjectResult = .failure(CloudflareError.api(
            status: 403, message: "Unauthorized to access requested resource", code: 9109
        ))
        await #expect(throws: PagesOperationError.pagesEditRequired) {
            try await pages.createPagesProject(
                accountID: "00000000000000000000000000000acc",
                name: "site",
                productionBranch: "main"
            )
        }
        #expect(accounts.accounts.first?.state == .upToDate)
        let write403 = CloudflareError.api(
            status: 403, message: "Unauthorized to access requested resource", code: 9109
        )
        #expect(!write403.isCredentialFailure)
        #expect(projects.projectsByAccount.isEmpty)
        #expect(api.upload.calls.isEmpty)
    }

    @Test func deploy403SurfacesPagesEditCopy() async throws {
        let (api, accounts, projects, _, uploads, pages) = try await makeOps()
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [project()])
        api.upload.failOn = "pagesEditRequired"
        let root = try siteRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let draft = try await stageDraft(pages, projects: projects, urls: [root], projectName: "site",
                                   accountID: "00000000000000000000000000000acc")
        await #expect(throws: PagesOperationError.failed(PagesOperationError.pagesEditRequired.userMessage)) {
            try await pages.deploy(draft: draft, intent: .environment(.preview), confirmed: false)
        }
        #expect(uploads.phase == .failed(PagesOperationError.pagesEditRequired.userMessage))
        #expect(accounts.accounts.first?.state == .upToDate)
    }

    @Test func mutate403SurfacesPagesEditCopy() async throws {
        let (api, accounts, projects, deployments, _, pages) = try await makeOps()
        let old = dep(id: "old")
        let current = dep(id: "cur")
        projects.replace(
            accountID: "00000000000000000000000000000acc",
            projects: [project(canonical: current)]
        )
        deployments.select(
            DeploymentStore.Selection(accountID: "00000000000000000000000000000acc", projectName: "site"),
            project: project(canonical: current)
        )
        api.deploymentsResult = .success([old, current])
        api.rollbackResult = .failure(CloudflareError.api(
            status: 403, message: "Unauthorized to access requested resource", code: 9109
        ))
        await #expect(throws: PagesOperationError.failed(PagesOperationError.pagesEditRequired.userMessage)) {
            try await pages.mutate(
                operation: .rollback, projectName: "site", accountID: "00000000000000000000000000000acc",
                deploymentID: "old", confirmed: true
            )
        }
        #expect(deployments.actionError == PagesOperationError.pagesEditRequired.userMessage)
        #expect(accounts.accounts.first?.state == .upToDate)
    }

    @Test func createPagesProjectWithoutTokenMakesNoPOST() async throws {
        let (api, _, _, _, _, pages) = try await makeOps(token: false)
        await #expect(throws: PagesOperationError.noToken) {
            try await pages.createPagesProject(
                accountID: "00000000000000000000000000000acc",
                name: "site",
                productionBranch: "main"
            )
        }
        #expect(api.createdProjects.isEmpty)
    }

    @Test func createPagesProjectEmptyBranchDefaultsToMain() async throws {
        let (api, _, _, _, _, pages) = try await makeOps()
        api.createProjectResult = .success(project(name: "site", productionBranch: "main"))
        _ = try await pages.createPagesProject(
            accountID: "00000000000000000000000000000acc",
            name: "site",
            productionBranch: "  "
        )
        #expect(api.createdProjects.last?.productionBranch == "main")
    }

    @Test func mapCreateProjectErrorClassifiesTransportEnvelope() {
        let taken400 = CloudflareError.api(
            status: 400,
            message: "Project already exists. Please choose a different project name.",
            code: 8000009
        )
        #expect(PagesOperations.mapCreateProjectError(taken400, name: "taken") == .projectNameTaken("taken"))
        let taken409 = CloudflareError.api(status: 409, message: "already in use", code: 8000010)
        #expect(PagesOperations.mapCreateProjectError(taken409, name: "dup") == .projectNameTaken("dup"))
        let takenPhrase = CloudflareError.api(status: 500, message: "Name has already been taken", code: nil)
        #expect(PagesOperations.mapCreateProjectError(takenPhrase, name: "x") == .projectNameTaken("x"))
        let invalid = CloudflareError.api(status: 400, message: "Invalid project name", code: 8000004)
        #expect(PagesOperations.mapCreateProjectError(invalid, name: "Bad Name") == .projectNameInvalid("Invalid project name"))
        let write403 = CloudflareError.api(
            status: 403, message: "Unauthorized to access requested resource", code: 9109
        )
        #expect(PagesOperations.mapCreateProjectError(write403, name: "site") == .pagesEditRequired)
        #expect(PagesOperations.mapCreateProjectError(.permissionDenied, name: "site") == .cloudflare(.permissionDenied))
        #expect(PagesOperations.mapCreateProjectError(.offline, name: "site") == .cloudflare(.offline))
        let other = CloudflareError.api(status: 500, message: "boom", code: 7003)
        #expect(PagesOperations.mapCreateProjectError(other, name: "site") == .cloudflare(other))
    }

    @Test func createPagesProjectInvalidNameMapsBusinessError() async throws {
        let (api, _, projects, _, _, pages) = try await makeOps()
        api.createProjectResult = .failure(CloudflareError.api(
            status: 400, message: "Invalid project name", code: 8000004
        ))
        await #expect(throws: PagesOperationError.projectNameInvalid("Invalid project name")) {
            try await pages.createPagesProject(
                accountID: "00000000000000000000000000000acc",
                name: "Bad Name",
                productionBranch: "main"
            )
        }
        #expect(projects.projectsByAccount.isEmpty)
    }

    // MARK: 新建并首发（createAndDeploy）

    @Test func createAndDeployRejectsInvalidNameWithZeroNetwork() async throws {
        let (api, _, projects, _, _, pages) = try await makeOps()
        var hooked: PagesProject?
        let expected = try #require(PagesProjectName.validationError(""))
        await #expect(throws: PagesOperationError.invalidProjectName(expected)) {
            try await pages.createAndDeploy(
                accountID: "00000000000000000000000000000acc", name: "   ", productionBranch: "main",
                urls: [URL(fileURLWithPath: "/tmp")],
                onProjectCreated: { project, _ in hooked = project }
            )
        }
        let illegal = PagesProjectName.validationError("ABC")
        #expect(illegal != nil)
        await #expect(throws: PagesOperationError.invalidProjectName(illegal ?? "")) {
            try await pages.createAndDeploy(
                accountID: "00000000000000000000000000000acc", name: "ABC", productionBranch: "main",
                urls: [URL(fileURLWithPath: "/tmp")],
                onProjectCreated: { project, _ in hooked = project }
            )
        }
        #expect(api.createdProjects.isEmpty)
        #expect(api.upload.calls.isEmpty)
        #expect(projects.projectsByAccount.isEmpty)
        #expect(hooked == nil)
    }

    @Test func createAndDeployWithoutTokenMakesNoPOST() async throws {
        let (api, _, _, _, _, pages) = try await makeOps(token: false)
        var hooked = 0
        await #expect(throws: PagesOperationError.noToken) {
            try await pages.createAndDeploy(
                accountID: "00000000000000000000000000000acc", name: "site", productionBranch: "main",
                urls: [URL(fileURLWithPath: "/tmp")],
                onProjectCreated: { _, _ in hooked += 1 }
            )
        }
        #expect(api.createdProjects.isEmpty)
        #expect(hooked == 0)
    }

    @Test func createAndDeployInvalidTokenMakesNoPOST() async throws {
        let (api, accounts, _, _, _, pages) = try await makeOps()
        accounts.markInvalid(
            accountID: "00000000000000000000000000000acc",
            failure: .tokenInvalid
        )
        var hooked = 0
        await #expect(throws: PagesOperationError.cloudflare(.tokenInvalid)) {
            try await pages.createAndDeploy(
                accountID: "00000000000000000000000000000acc", name: "site", productionBranch: "main",
                urls: [URL(fileURLWithPath: "/tmp")],
                onProjectCreated: { _, _ in hooked += 1 }
            )
        }
        #expect(api.createdProjects.isEmpty)
        #expect(hooked == 0)
    }

    @Test func createAndDeployBusyMakesNoCreate() async throws {
        let (api, _, projects, _, uploads, pages) = try await makeOps()
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [project()])
        api.upload.slowUpload = true
        let root = try siteRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let draft = try await stageDraft(pages, projects: projects, urls: [root], projectName: "site",
                                   accountID: "00000000000000000000000000000acc")
        let first = Task { @MainActor in
            try await pages.deploy(draft: draft, intent: .environment(.preview), confirmed: false)
        }
        for _ in 0..<200 where api.upload.lastUploadAssetCounts.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(uploads.isActive)

        var hooked = 0
        await #expect(throws: PagesOperationError.busy) {
            try await pages.createAndDeploy(
                accountID: "00000000000000000000000000000acc", name: "new-site", productionBranch: "main",
                urls: [root],
                onProjectCreated: { _, _ in hooked += 1 }
            )
        }
        #expect(api.createdProjects.isEmpty)
        #expect(hooked == 0)

        uploads.cancel()
        _ = try? await first.value
    }

    @Test func createAndDeployCreateFailureDoesNotHookOrUpload() async throws {
        let (api, _, projects, _, _, pages) = try await makeOps()
        let root = try siteRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        api.createProjectResult = .failure(CloudflareError.api(
            status: 400,
            message: "Project already exists. Please choose a different project name.",
            code: 8000009
        ))
        var hooked = 0
        await #expect(throws: PagesOperationError.projectNameTaken("taken")) {
            try await pages.createAndDeploy(
                accountID: "00000000000000000000000000000acc", name: "taken", productionBranch: "main",
                urls: [root],
                onProjectCreated: { _, _ in hooked += 1 }
            )
        }
        #expect(hooked == 0)
        #expect(projects.projectsByAccount["00000000000000000000000000000acc"] == nil)
        #expect(api.upload.calls.isEmpty)

        api.createProjectResult = .failure(CloudflareError.api(
            status: 403, message: "Unauthorized to access requested resource", code: 9109
        ))
        await #expect(throws: PagesOperationError.pagesEditRequired) {
            try await pages.createAndDeploy(
                accountID: "00000000000000000000000000000acc", name: "site", productionBranch: "main",
                urls: [root],
                onProjectCreated: { _, _ in hooked += 1 }
            )
        }
        #expect(hooked == 0)
    }

    @Test func createAndDeployScanFailureDoesNotCreateProjectOrHook() async throws {
        let (api, _, projects, _, uploads, pages) = try await makeOps()
        api.createProjectResult = .success(project(name: "new-site", productionBranch: "main"))
        let empty = FileManager.default.temporaryDirectory
            .appendingPathComponent("pages-ops-empty-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: empty) }

        var hooked = 0
        await #expect(throws: PagesOperationError.failed(UploadStore.describe(.emptySite))) {
            try await pages.createAndDeploy(
                accountID: "00000000000000000000000000000acc", name: "  new-site  ", productionBranch: "  ",
                urls: [empty],
                onProjectCreated: { _, _ in hooked += 1 }
            )
        }
        #expect(hooked == 0)
        #expect(api.createdProjects.isEmpty)
        #expect(projects.projectsByAccount["00000000000000000000000000000acc"] == nil)
        #expect(uploads.draftError == nil)
        #expect(api.upload.calls.isEmpty)

        // 含 functions/ 目录同样在创建项目之前拦下，不留孤儿空项目
        let withFunctions = try siteRoot { root in
            let fnDir = root.appendingPathComponent("functions", isDirectory: true)
            try FileManager.default.createDirectory(at: fnDir, withIntermediateDirectories: true)
            try Data("export {}".utf8).write(to: fnDir.appendingPathComponent("hello.js"))
        }
        defer { try? FileManager.default.removeItem(at: withFunctions) }
        await #expect(throws: PagesOperationError.failed(UploadStore.describe(.functionsDirectory))) {
            try await pages.createAndDeploy(
                accountID: "00000000000000000000000000000acc", name: "new-site", productionBranch: "main",
                urls: [withFunctions],
                onProjectCreated: { _, _ in hooked += 1 }
            )
        }
        #expect(hooked == 0)
        #expect(api.createdProjects.isEmpty)
        #expect(projects.projectsByAccount.isEmpty)
        #expect(api.upload.calls.isEmpty)
    }

    @Test func createAndDeployReusesPreScannedSiteAndCleansOwnedTempRoots() async throws {
        let (api, _, _, _, _, pages) = try await makeOps()
        let root = try siteRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let fakeTemp = FileManager.default.temporaryDirectory
            .appendingPathComponent("pages-ops-temp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeTemp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fakeTemp) }

        let scanCount = OSAllocatedUnfairLock(initialState: 0)
        pages.scanSite = { urls in
            scanCount.withLock { $0 += 1 }
            let scanned = try SiteCollector.scan(urls: urls)
            return (scanned.files, [fakeTemp])
        }

        // 预扫描：拿到文件列表与体积，创建失败时不清理调用方持有的 tempRoots（供改名重试）
        let preScanned = try await pages.scanSiteForCreate(urls: [root])
        #expect(scanCount.withLock { $0 } == 1)
        #expect(preScanned.files.count == 1)
        #expect(preScanned.totalBytes == 2)

        api.createProjectResult = .failure(CloudflareError.api(
            status: 409, message: "already in use", code: 8000010
        ))
        await #expect(throws: PagesOperationError.projectNameTaken("taken")) {
            try await pages.createAndDeploy(
                accountID: "00000000000000000000000000000acc", name: "taken", productionBranch: "main",
                urls: [root], preScanned: preScanned,
                onProjectCreated: { _, _ in }
            )
        }
        #expect(scanCount.withLock { $0 } == 1)
        #expect(FileManager.default.fileExists(atPath: fakeTemp.path))

        // 改名后复用同一 preScanned 创建并部署成功，deploy 完成后清理 tempRoots
        api.createProjectResult = .success(project(name: "fresh-site", productionBranch: "main"))
        let report = try await pages.createAndDeploy(
            accountID: "00000000000000000000000000000acc", name: "fresh-site", productionBranch: "main",
            urls: [root], preScanned: preScanned,
            onProjectCreated: { _, _ in }
        )
        #expect(scanCount.withLock { $0 } == 1)
        #expect(report?.environment == .production)
        #expect(!FileManager.default.fileExists(atPath: fakeTemp.path))

        // 未传 preScanned 且 createPagesProject 失败时，createAndDeploy 自己清理本次扫描产生的 tempRoots
        let ownedTemp = FileManager.default.temporaryDirectory
            .appendingPathComponent("pages-ops-owned-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: ownedTemp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ownedTemp) }
        pages.scanSite = { urls in
            let scanned = try SiteCollector.scan(urls: urls)
            return (scanned.files, [ownedTemp])
        }
        api.createProjectResult = .failure(CloudflareError.api(
            status: 403, message: "Unauthorized", code: 9109
        ))
        await #expect(throws: PagesOperationError.pagesEditRequired) {
            try await pages.createAndDeploy(
                accountID: "00000000000000000000000000000acc", name: "fresh-site", productionBranch: "main",
                urls: [root],
                onProjectCreated: { _, _ in }
            )
        }
        #expect(!FileManager.default.fileExists(atPath: ownedTemp.path))
    }

    @Test func createAndDeployDeployFailureThrowsAfterCreate() async throws {
        let (api, _, projects, _, uploads, pages) = try await makeOps()
        api.createProjectResult = .success(project(name: "new-site", productionBranch: "main"))
        api.upload.failOn = "deploy"
        let root = try siteRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        var hooked = 0
        await #expect(throws: PagesOperationError.self) {
            try await pages.createAndDeploy(
                accountID: "00000000000000000000000000000acc", name: "new-site", productionBranch: "main",
                urls: [root],
                onProjectCreated: { _, _ in hooked += 1 }
            )
        }
        #expect(hooked == 1)
        #expect(projects.projectsByAccount["00000000000000000000000000000acc"]?.map(\.name) == ["new-site"])
        guard case .failed = uploads.phase else {
            Issue.record("expected failed, got \(uploads.phase)")
            return
        }
        #expect(api.upload.calls.contains("createDeployment"))
    }

    @Test func createAndDeploySucceedsConfirmedProduction() async throws {
        let (api, _, projects, _, uploads, pages) = try await makeOps()
        api.createProjectResult = .success(project(name: "new-site", productionBranch: "main"))
        let root = try siteRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        var hooked: PagesProject?
        let report = try await pages.createAndDeploy(
            accountID: "00000000000000000000000000000acc", name: "new-site", productionBranch: "main",
            urls: [root],
            onProjectCreated: { project, _ in hooked = project }
        )
        #expect(hooked?.name == "new-site")
        #expect(report?.environment == .production)
        #expect(report?.branch == "main")
        #expect(api.upload.calls.contains("createDeployment"))
        #expect(api.upload.branches == ["main"])
        #expect(uploads.draft == nil)
        #expect(projects.projectsByAccount["00000000000000000000000000000acc"]?.map(\.name) == ["new-site"])
    }

    @Test func createAndDeployPublishesLedgerProductionBranch() async throws {
        let (api, _, _, _, _, pages) = try await makeOps()
        api.createProjectResult = .success(project(name: "new-site", productionBranch: "release"))
        let root = try siteRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let report = try await pages.createAndDeploy(
            accountID: "00000000000000000000000000000acc",
            name: "new-site",
            productionBranch: "main",
            urls: [root],
            onProjectCreated: { _, _ in }
        )
        #expect(report?.environment == .production)
        #expect(report?.branch == "release")
        #expect(api.upload.branches == ["release"])
    }

    @Test func createAndDeployRevokedDuringCreateStopsBeforeCallback() async throws {
        let (api, accounts, projects, _, uploads, pages) = try await makeOps()
        api.createProjectResult = .success(project(name: "new-site", productionBranch: "main"))
        api.createProjectDelay = .milliseconds(200)
        let root = try siteRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        var hooked = 0
        let create = Task { @MainActor in
            try await pages.createAndDeploy(
                accountID: "00000000000000000000000000000acc", name: "new-site", productionBranch: "main",
                urls: [root],
                onProjectCreated: { _, _ in hooked += 1 }
            )
        }
        for _ in 0..<200 where api.createdProjects.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        accounts.revoke(accountID: "00000000000000000000000000000acc")

        await #expect(throws: PagesOperationError.noToken) {
            _ = try await create.value
        }
        #expect(hooked == 0)
        #expect(projects.projectsByAccount["00000000000000000000000000000acc"] == nil)
        #expect(!uploads.isActive)
        #expect(api.upload.calls.isEmpty)
    }

    @Test func createAndDeployStageBusyAfterCreateThrows() async throws {
        let (api, _, projects, _, uploads, pages) = try await makeOps()
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [project()])
        api.createProjectResult = .success(project(name: "new-site", productionBranch: "main"))
        api.createProjectDelay = .milliseconds(400)
        api.upload.slowUpload = true
        let root = try siteRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        var hooked = 0
        let create = Task { @MainActor in
            try await pages.createAndDeploy(
                accountID: "00000000000000000000000000000acc", name: "new-site", productionBranch: "main",
                urls: [root],
                onProjectCreated: { _, _ in hooked += 1 }
            )
        }
        for _ in 0..<200 where api.createdProjects.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!api.createdProjects.isEmpty)

        let competingDraft = try await stageDraft(
            pages, projects: projects, urls: [root], projectName: "site",
            accountID: "00000000000000000000000000000acc"
        )
        let competing = Task { @MainActor in
            try await pages.deploy(draft: competingDraft, intent: .environment(.preview), confirmed: false)
        }
        for _ in 0..<200 where !uploads.isActive {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(uploads.isActive)

        await #expect(throws: PagesOperationError.busy) {
            _ = try await create.value
        }
        #expect(hooked == 1)
        #expect(projects.projectsByAccount["00000000000000000000000000000acc"]?.map(\.name).contains("new-site") == true)
        #expect(uploads.draftError == nil)

        uploads.cancel()
        _ = try? await competing.value
    }

    @Test func createAndDeployCancelThrowsCancellationAndKeepsProject() async throws {
        let (api, _, projects, _, uploads, pages) = try await makeOps()
        api.createProjectResult = .success(project(name: "new-site", productionBranch: "main"))
        api.upload.slowUpload = true
        let root = try siteRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        var hooked = 0
        let task = Task { @MainActor in
            try await pages.createAndDeploy(
                accountID: "00000000000000000000000000000acc", name: "new-site", productionBranch: "main",
                urls: [root],
                onProjectCreated: { _, _ in hooked += 1 }
            )
        }
        for _ in 0..<200 where api.upload.lastUploadAssetCounts.isEmpty && !Task.isCancelled {
            try await Task.sleep(for: .milliseconds(10))
        }
        uploads.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
        #expect(hooked == 1)
        #expect(projects.projectsByAccount["00000000000000000000000000000acc"]?.map(\.name) == ["new-site"])
        #expect(!uploads.isActive)
        if case .canceled = uploads.phase {
            // ok
        } else {
            Issue.record("expected canceled, got \(uploads.phase)")
        }
    }

    // MARK: 回滚入口（解析 + 执行合一）

    private func rollbackRequest(expectedCanonicalID: String? = "cur") -> RollbackRequest {
        RollbackRequest(
            project: ProjectReference(accountID: "00000000000000000000000000000acc", projectID: "p-site"),
            targetDeploymentID: "old",
            expectedCanonicalID: expectedCanonicalID
        )
    }

    @Test func rollbackPreviewResolvesFixedTargetWithoutPOST() async throws {
        let (api, _, projects, _, _, pages) = try await makeOps()
        let old = dep(id: "old")
        let current = dep(id: "cur")
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [project(canonical: current)])
        api.projectsResult = .success([project(canonical: current)])
        api.deploymentsResult = .success([current, old])

        guard case .preview(let resolvedProject, let target) = try await pages.rollback(
            rollbackRequest(), confirmed: false
        ) else {
            Issue.record("expected preview")
            return
        }
        #expect(resolvedProject.name == "site")
        #expect(target.id == "old")
        #expect(api.rollbackIDs.isEmpty)
        // addToken 的 /accounts 校验在基线里；回滚入口自身 = 2 GET、零 POST
        #expect(api.calls.map(\.endpoint).dropFirst() == ["projects", "deployments"])
        #expect(api.deploymentCalls.map(\.accountID) == ["00000000000000000000000000000acc"])
        #expect(api.deploymentCalls.map(\.projectName) == ["site"])
        #expect(api.deploymentCalls.map(\.env) == [.production])
    }

    @Test func rollbackPreviewRejectsWhenCanonicalChanged() async throws {
        let (api, _, projects, _, _, pages) = try await makeOps()
        projects.replace(
            accountID: "00000000000000000000000000000acc",
            projects: [project(canonical: dep(id: "X"))]
        )
        api.projectsResult = .success([project(canonical: dep(id: "X"))])
        api.deploymentsResult = .success([dep(id: "X"), dep(id: "old")])

        await #expect(throws: PagesOperationError.productionChanged) {
            try await pages.rollback(rollbackRequest(), confirmed: false)
        }
        #expect(api.rollbackIDs.isEmpty)
    }

    @Test func rollbackPreviewRejectsPreviewFailedOrMissingTarget() async throws {
        let (api, _, projects, _, _, pages) = try await makeOps()
        projects.replace(
            accountID: "00000000000000000000000000000acc",
            projects: [project(canonical: dep(id: "cur"))]
        )
        api.projectsResult = .success([project(canonical: dep(id: "cur"))])

        api.deploymentsResult = .success([dep(id: "cur"), dep(id: "old", env: "preview")])
        await #expect(throws: PagesOperationError.targetUnavailable) {
            try await pages.rollback(rollbackRequest(), confirmed: false)
        }
        api.deploymentsResult = .success([dep(id: "cur"), dep(id: "old", status: .failure)])
        await #expect(throws: PagesOperationError.targetUnavailable) {
            try await pages.rollback(rollbackRequest(), confirmed: false)
        }
        api.deploymentsResult = .success([dep(id: "cur"), dep(id: "other")])
        await #expect(throws: PagesOperationError.targetUnavailable) {
            try await pages.rollback(rollbackRequest(), confirmed: false)
        }
        #expect(api.rollbackIDs.isEmpty)
    }

    @Test func rollbackPreviewSkipsLedgerWriteWhenCredentialSuperseded() async throws {
        let (api, accounts, projects, _, _, pages) = try await makeOps()
        let accountID = "00000000000000000000000000000acc"
        let current = dep(id: "cur")
        projects.replace(accountID: accountID, projects: [project(name: "old-site", canonical: current)])
        api.projectsResult = .success([project(canonical: current)])
        api.deploymentsResult = .success([current, dep(id: "old")])
        api.suspendProjectsFor = [accountID]

        let preview = Task { @MainActor in
            try await pages.rollback(rollbackRequest(), confirmed: false)
        }
        for _ in 0..<200 where !api.isProjectsSuspended(accountID) {
            try await Task.sleep(for: .milliseconds(5))
        }
        _ = try await accounts.addToken("tok")
        api.resumeProjects(accountID)
        _ = try await preview.value
        #expect(projects.projectsByAccount[accountID]?.map(\.name) == ["old-site"])
        #expect(accounts.accounts.first?.state == .upToDate)
    }

    @Test func rollbackPreviewRejectsDeletedProjectAndCloudflareFailure() async throws {
        let (api, _, _, _, _, pages) = try await makeOps()
        api.projectsResult = .success([project(name: "other-site")])
        await #expect(throws: PagesOperationError.projectNotFound) {
            try await pages.rollback(rollbackRequest(), confirmed: false)
        }
        api.projectsResult = .failure(CloudflareError.tokenInvalid)
        await #expect(throws: PagesOperationError.cloudflare(.tokenInvalid)) {
            try await pages.rollback(rollbackRequest(), confirmed: false)
        }
        #expect(api.rollbackIDs.isEmpty)
    }

    @Test func rollbackPreviewOpaqueWrapsNonCloudflareWithoutTypeName() async throws {
        struct Boom: Error {}
        let (api, _, _, _, _, pages) = try await makeOps()
        api.projectsResult = .failure(Boom())
        await #expect(throws: PagesOperationError.cloudflare(.opaque)) {
            try await pages.rollback(rollbackRequest(), confirmed: false)
        }

        api.projectsResult = .success([project(canonical: dep(id: "cur"))])
        api.deploymentsResult = .failure(Boom())
        await #expect(throws: PagesOperationError.cloudflare(.opaque)) {
            try await pages.rollback(rollbackRequest(), confirmed: false)
        }

        api.projectsResult = .failure(CancellationError())
        await #expect(throws: CancellationError.self) {
            try await pages.rollback(rollbackRequest(), confirmed: false)
        }
        #expect(api.rollbackIDs.isEmpty)
    }

    @Test func rollbackPreviewNilExpectedCanonicalRejectsWhenServerHasCanonical() async throws {
        let (api, _, _, _, _, pages) = try await makeOps()
        api.projectsResult = .success([project(canonical: dep(id: "cur"))])
        api.deploymentsResult = .success([dep(id: "cur"), dep(id: "old")])
        await #expect(throws: PagesOperationError.productionChanged) {
            try await pages.rollback(rollbackRequest(expectedCanonicalID: nil), confirmed: false)
        }
        #expect(api.rollbackIDs.isEmpty)
    }

    @Test func rollbackPreviewChangedCanonicalDoesNotFallBackToRecentSuccess() async throws {
        let (api, _, _, _, _, pages) = try await makeOps()
        let live = dep(id: "X")
        api.projectsResult = .success([project(canonical: live)])
        api.deploymentsResult = .success([live, dep(id: "Q"), dep(id: "old"), dep(id: "cur")])
        await #expect(throws: PagesOperationError.productionChanged) {
            try await pages.rollback(rollbackRequest(), confirmed: false)
        }
        #expect(api.rollbackIDs.isEmpty)
    }

    @Test func rollbackPreviewMissingTargetDoesNotSubstituteRecentSuccess() async throws {
        let (api, _, projects, _, _, pages) = try await makeOps()
        api.projectsResult = .success([project(canonical: dep(id: "cur"))])
        api.deploymentsResult = .success([dep(id: "cur"), dep(id: "Q"), dep(id: "R")])
        await #expect(throws: PagesOperationError.targetUnavailable) {
            try await pages.rollback(rollbackRequest(), confirmed: false)
        }
        #expect(api.rollbackIDs.isEmpty)
        #expect(api.calls.map(\.endpoint).dropFirst() == ["projects", "deployments"])
        #expect(projects.projectsByAccount["00000000000000000000000000000acc"] == nil)
    }

    @Test func rollbackConfirmPostsOnceAfterPreviewWithoutReresolve() async throws {
        let (api, _, projects, deployments, _, pages) = try await makeOps()
        let old = dep(id: "old")
        let current = dep(id: "cur")
        api.projectsResult = .success([project(canonical: current)])
        api.deploymentsResult = .success([current, old])
        api.rollbackResult = .success(old)

        _ = try await pages.rollback(rollbackRequest(), confirmed: false)
        #expect(projects.projectsByAccount["00000000000000000000000000000acc"]?.map(\.id) == ["p-site"])
        deployments.select(
            DeploymentStore.Selection(accountID: "00000000000000000000000000000acc", projectName: "site")
        )

        guard case .posted(let report) = try await pages.rollback(rollbackRequest(), confirmed: true) else {
            Issue.record("expected posted")
            return
        }
        #expect(report.deployment.id == "old")
        #expect(api.rollbackIDs == ["old"])
        // preview 2 GET + 确认（live canonical 1 GET + 目标解析 1 GET，无二次解析）+ 1 POST
        #expect(api.calls.map(\.endpoint).dropFirst() == ["projects", "deployments", "deployments", "projects", "rollback"])
    }

    @Test func rollbackConfirmRejectsWhenProductionChangedWithoutPOST() async throws {
        let (api, _, projects, deployments, _, pages) = try await makeOps()
        let old = dep(id: "old")
        let current = dep(id: "cur")
        let live = dep(id: "X")
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [project(canonical: current)])
        api.projectsResult = .success([project(canonical: live)])
        api.deploymentsResult = .success([old, current, live])
        api.rollbackResult = .success(old)
        deployments.select(
            DeploymentStore.Selection(accountID: "00000000000000000000000000000acc", projectName: "site")
        )

        await #expect(throws: PagesOperationError.productionChanged.withLanded(true)) {
            try await pages.rollback(rollbackRequest(), confirmed: true)
        }
        #expect(api.rollbackIDs.isEmpty)
    }

    /// 菜单入口缓存里没有 canonical（nil 期望）：确认时仍读 live，服务端已有 canonical 即拒绝、不 POST（#12）。
    @Test func rollbackConfirmNilExpectedStillReadsLiveCanonical() async throws {
        let (api, _, projects, deployments, _, pages) = try await makeOps()
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [project(canonical: nil)])
        api.projectsResult = .success([project(canonical: dep(id: "X"))])
        api.deploymentsResult = .success([dep(id: "X"), dep(id: "old")])
        api.rollbackResult = .success(dep(id: "old"))
        deployments.select(
            DeploymentStore.Selection(accountID: "00000000000000000000000000000acc", projectName: "site")
        )

        await #expect(throws: PagesOperationError.productionChanged.withLanded(true)) {
            try await pages.rollback(rollbackRequest(expectedCanonicalID: nil), confirmed: true)
        }
        #expect(api.rollbackIDs.isEmpty)
        #expect(api.calls.map(\.endpoint).last == "projects")
    }

    /// 失效账号的变更：透出记录的失效原因（读 403 → 缺权限），不再笼统报「无可用 token」。
    @Test func invalidAccountMutationSurfacesRecordedFailure() async throws {
        let (api, accounts, projects, _, _, pages) = try await makeOps()
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [project(canonical: dep(id: "cur"))])
        accounts.markInvalid(accountID: "00000000000000000000000000000acc", failure: .permissionDenied)
        await #expect(throws: PagesOperationError.cloudflare(.permissionDenied)) {
            try await pages.mutate(
                operation: .retry, projectName: "site", accountID: "00000000000000000000000000000acc",
                deploymentID: "old", confirmed: true
            )
        }
        #expect(api.retryIDs.isEmpty)
    }
}
