import Foundation
import Observation
import Testing
@testable import FlareCore
import FlareWidgetShared

@MainActor
struct ProjectSessionTests {
    private let accountA = "00000000000000000000000000000acc"
    private let accountB = "00000000000000000000000000000bcd"

    private func project(id: String, name: String) -> PagesProject {
        PagesProject(
            id: id, name: name, subdomain: nil,
            productionBranch: "main", createdOn: nil, canonicalDeployment: nil
        )
    }

    private func deployment(id: String) -> Deployment {
        Deployment(
            id: id, environment: "production", url: "https://\(id).pages.dev", aliases: nil,
            latestStage: Stage(name: "deploy", status: .success, startedOn: nil, endedOn: nil),
            stages: nil, deploymentTrigger: nil, createdOn: nil, modifiedOn: nil, isSkipped: nil
        )
    }

    private func seedDraft(_ session: ProjectSession, accountID: String, projectName: String) {
        session.uploads.setDraft(
            UploadStore.Draft(
                accountID: accountID,
                projectID: "p-\(projectName)",
                projectName: projectName,
                productionBranch: "main",
                files: [],
                tempRoots: []
            )
        )
    }

    /// 占用上传槽进入 preparing（测试可见 `begin`）。
    private func occupyUpload(_ session: ProjectSession, projectName: String = "site") throws -> UploadSlot {
        try #require(session.uploads.begin(projectName: projectName, tempRoots: []))
    }

    private func finishUpload(
        _ slot: UploadSlot,
        result: Result<Deployment?, Error>,
        accountID: String,
        projectID: String = "p-site"
    ) {
        slot.finish(
            result: result,
            project: ProjectReference(accountID: accountID, projectID: projectID),
            productionBeforeUpload: nil
        )
    }

    private func hangRollback(_ session: ProjectSession, project: PagesProject, accountID: String) {
        session.beginRollback(
            request: RollbackRequest(
                project: ProjectReference(accountID: accountID, projectID: project.id),
                targetDeploymentID: "old",
                expectedCanonicalID: "cur"
            ),
            project: project,
            target: deployment(id: "old")
        )
    }

    @Test func openDifferentProjectClearsDraftRollbackAndRetry() {
        let session = ProjectSession()
        let site = project(id: "p-site", name: "site")
        let other = project(id: "p-other", name: "other")
        session.open(site, accountID: accountA)
        seedDraft(session, accountID: accountA, projectName: "site")
        hangRollback(session, project: site, accountID: accountA)
        session.presentRetry(deployment(id: "fail-1"))

        session.toggleExpanded("fail-1")
        session.open(other, accountID: accountA)
        #expect(session.uploads.draft == nil)
        #expect(session.uploads.draftError == nil)
        #expect(session.pendingRollback == nil)
        #expect(session.retryTarget == nil)
        #expect(session.expandedDeploymentID == nil)
        #expect(session.deployments.selection?.projectName == "other")
    }

    @Test func reopenSameProjectKeepsDraftAndRetryButCancelsRollback() {
        let session = ProjectSession()
        let site = project(id: "p-site", name: "site")
        session.open(site, accountID: accountA)
        seedDraft(session, accountID: accountA, projectName: "site")
        hangRollback(session, project: site, accountID: accountA)
        session.presentRetry(deployment(id: "fail-1"))
        session.toggleExpanded("fail-1")

        session.open(site, accountID: accountA)
        #expect(session.uploads.draft?.projectName == "site")
        #expect(session.retryTarget?.id == "fail-1")
        #expect(session.expandedDeploymentID == nil)
        #expect(session.pendingRollback == nil)
        #expect(session.deployments.selection?.projectName == "site")

        session.uploads.failDraft("scan failed")
        session.open(site, accountID: accountA)
        #expect(session.uploads.draftError == "scan failed")
    }

    @Test func closeClearsSessionEvenWhenSelectionAlreadyNil() {
        let session = ProjectSession()
        seedDraft(session, accountID: accountA, projectName: "site")
        session.uploads.failDraft("leftover")
        hangRollback(session, project: project(id: "p-site", name: "site"), accountID: accountA)
        session.presentRetry(deployment(id: "fail-1"))

        session.toggleExpanded("fail-1")
        session.close()
        #expect(session.deployments.selection == nil)
        #expect(session.uploads.draft == nil)
        #expect(session.uploads.draftError == nil)
        #expect(session.uploads.phase == .idle)
        #expect(session.pendingRollback == nil)
        #expect(session.retryTarget == nil)
        #expect(session.expandedDeploymentID == nil)
    }

    @Test func switchEnvironmentCancelsRollbackOnly() {
        let session = ProjectSession()
        let site = project(id: "p-site", name: "site")
        session.open(site, accountID: accountA)
        seedDraft(session, accountID: accountA, projectName: "site")
        hangRollback(session, project: site, accountID: accountA)
        session.presentRetry(deployment(id: "fail-1"))
        session.toggleExpanded("fail-1")

        session.switchEnvironment(.preview)
        #expect(session.deployments.selectedEnvironment == .preview)
        #expect(session.pendingRollback == nil)
        #expect(session.uploads.draft?.projectName == "site")
        #expect(session.retryTarget?.id == "fail-1")
        #expect(session.expandedDeploymentID == "fail-1")
    }

    @Test func switchToCurrentEnvironmentStillCancelsRollback() {
        let session = ProjectSession()
        let site = project(id: "p-site", name: "site")
        session.open(site, accountID: accountA)
        seedDraft(session, accountID: accountA, projectName: "site")
        hangRollback(session, project: site, accountID: accountA)
        session.presentRetry(deployment(id: "fail-1"))

        session.switchEnvironment(.production)
        #expect(session.deployments.selectedEnvironment == .production)
        #expect(session.pendingRollback == nil)
        #expect(session.uploads.draft?.projectName == "site")
        #expect(session.retryTarget?.id == "fail-1")
    }

    @Test func beginRollbackAndPresentRetryAreMutuallyExclusive() {
        let session = ProjectSession()
        let site = project(id: "p-site", name: "site")
        session.open(site, accountID: accountA)
        hangRollback(session, project: site, accountID: accountA)
        session.presentRetry(deployment(id: "fail-1"))
        #expect(session.pendingRollback == nil)
        #expect(session.retryTarget?.id == "fail-1")

        hangRollback(session, project: site, accountID: accountA)
        #expect(session.retryTarget == nil)
        #expect(session.pendingRollback?.target.id == "old")
    }

    @Test func consumeRetryExpiresConfirmation() {
        let session = ProjectSession()
        let site = project(id: "p-site", name: "site")
        session.open(site, accountID: accountA)
        session.presentRetry(deployment(id: "fail-1"))
        #expect(session.consumeRetry()?.id == "fail-1")
        #expect(session.retryTarget == nil)
        #expect(session.consumeRetry() == nil)

        session.presentRetry(deployment(id: "fail-2"))
        session.close()
        #expect(session.retryTarget == nil)
        #expect(session.consumeRetry() == nil)
    }

    @Test func invalidateSelectedAccountClosesSession() {
        let session = ProjectSession()
        let site = project(id: "p-site", name: "site")
        session.open(site, accountID: accountA)
        seedDraft(session, accountID: accountA, projectName: "site")
        hangRollback(session, project: site, accountID: accountA)
        session.presentRetry(deployment(id: "fail-1"))

        session.toggleExpanded("fail-1")
        session.invalidateAccount(accountA)
        #expect(session.deployments.selection == nil)
        #expect(session.uploads.draft == nil)
        #expect(session.pendingRollback == nil)
        #expect(session.retryTarget == nil)
        #expect(session.expandedDeploymentID == nil)
    }

    @Test func invalidateOtherAccountDropsItsDraftKeepsCurrentPanel() {
        let session = ProjectSession()
        let site = project(id: "p-site", name: "site")
        session.open(site, accountID: accountA)
        seedDraft(session, accountID: accountB, projectName: "other")
        hangRollback(session, project: site, accountID: accountA)
        session.presentRetry(deployment(id: "fail-1"))

        session.invalidateAccount(accountB)
        #expect(session.deployments.selection?.accountID == accountA)
        #expect(session.uploads.draft == nil)
        #expect(session.pendingRollback == nil)
        #expect(session.retryTarget?.id == "fail-1")
    }

    @Test func invalidateOtherAccountKeepsCurrentAccountDraft() {
        let session = ProjectSession()
        let site = project(id: "p-site", name: "site")
        session.open(site, accountID: accountA)
        seedDraft(session, accountID: accountA, projectName: "site")
        hangRollback(session, project: site, accountID: accountA)
        session.presentRetry(deployment(id: "fail-1"))

        session.invalidateAccount(accountB)
        #expect(session.deployments.selection?.accountID == accountA)
        #expect(session.uploads.draft?.projectName == "site")
        #expect(session.pendingRollback == nil)
        #expect(session.retryTarget?.id == "fail-1")
    }

    @Test func openSameProjectNameDifferentAccountClearsDraftAndRetry() {
        let session = ProjectSession()
        let siteA = project(id: "p-a", name: "site")
        let siteB = project(id: "p-b", name: "site")
        session.open(siteA, accountID: accountA)
        seedDraft(session, accountID: accountA, projectName: "site")
        hangRollback(session, project: siteA, accountID: accountA)
        session.presentRetry(deployment(id: "fail-1"))

        session.open(siteB, accountID: accountB)
        #expect(session.uploads.draft == nil)
        #expect(session.pendingRollback == nil)
        #expect(session.retryTarget == nil)
        #expect(session.deployments.selection?.accountID == accountB)
    }

    @Test func consumePendingRollbackExpiresConfirmation() {
        let session = ProjectSession()
        let site = project(id: "p-site", name: "site")
        session.open(site, accountID: accountA)
        hangRollback(session, project: site, accountID: accountA)
        session.close()
        #expect(session.pendingRollback == nil)
        #expect(session.consumePendingRollback() == nil)
    }

    @Test func openThenBeginRollbackMatchesExternalIntentAdapter() {
        let session = ProjectSession()
        let site = project(id: "p-site", name: "site")
        hangRollback(session, project: site, accountID: accountA)
        session.open(site, accountID: accountA)
        #expect(session.pendingRollback == nil)
        hangRollback(session, project: site, accountID: accountA)
        #expect(session.pendingRollback?.target.id == "old")
        #expect(session.deployments.selection?.projectName == "site")
        #expect(session.retryTarget == nil)
    }

    @Test func openDoesNotReleaseMutationLock() async {
        let session = ProjectSession()
        let site = project(id: "p-site", name: "site")
        session.open(site, accountID: accountA)
        let matching = DeploymentStore.Selection(accountID: accountA, projectName: "site")
        let gate = AsyncStream<Void>.makeStream()
        let entered = AsyncStream<Void>.makeStream()
        let task = Task {
            await session.deployments.perform(matching: matching, deploymentID: "lock") {
                entered.continuation.yield()
                for await _ in gate.stream { break }
            }
        }
        for await _ in entered.stream { break }
        #expect(session.deployments.mutatingDeploymentID == "lock")
        session.open(project(id: "p-other", name: "other"), accountID: accountA)
        #expect(session.deployments.mutatingDeploymentID == "lock")
        gate.continuation.yield()
        _ = await task.value
    }

    @Test func closeDoesNotReleaseMutationLock() async {
        let session = ProjectSession()
        let site = project(id: "p-site", name: "site")
        session.open(site, accountID: accountA)
        let matching = DeploymentStore.Selection(accountID: accountA, projectName: "site")
        let gate = AsyncStream<Void>.makeStream()
        let entered = AsyncStream<Void>.makeStream()
        let task = Task {
            await session.deployments.perform(matching: matching, deploymentID: "lock") {
                entered.continuation.yield()
                for await _ in gate.stream { break }
            }
        }
        for await _ in entered.stream { break }
        #expect(session.deployments.mutatingDeploymentID == "lock")
        session.close()
        #expect(session.deployments.mutatingDeploymentID == "lock")
        gate.continuation.yield()
        _ = await task.value
    }

    @Test func closeDuringActiveUploadLeavesPhaseUncanceled() throws {
        let session = ProjectSession()
        let site = project(id: "p-site", name: "site")
        session.open(site, accountID: accountA)
        _ = try occupyUpload(session)
        #expect(session.uploads.isActive)
        #expect(session.uploads.phase == .preparing)

        session.close()
        #expect(session.deployments.selection == nil)
        #expect(session.uploads.isActive)
        #expect(session.uploads.phase == .preparing)
        #expect(session.uploads.activeProjectName == "site")
        #expect(session.expandedDeploymentID == nil)
    }

    @Test func closeAfterUploadFinishedDismissesTerminalBanner() throws {
        let session = ProjectSession()
        let site = project(id: "p-site", name: "site")
        session.open(site, accountID: accountA)
        let slot = try occupyUpload(session)
        finishUpload(slot, result: .success(deployment(id: "dep-1")), accountID: accountA)
        guard case .succeeded = session.uploads.phase else {
            Issue.record("expected succeeded, got \(session.uploads.phase)")
            return
        }

        session.close()
        #expect(session.uploads.phase == .idle)
        #expect(session.uploads.activeProjectName == nil)
        #expect(!session.uploads.isActive)
    }

    @Test func openDifferentProjectDismissesFinishedBannerButKeepsActiveUpload() throws {
        let session = ProjectSession()
        let site = project(id: "p-site", name: "site")
        let other = project(id: "p-other", name: "other")
        session.open(site, accountID: accountA)
        let finished = try occupyUpload(session)
        finishUpload(finished, result: .failure(CloudflareError.api(status: 500, message: "boom", code: nil)), accountID: accountA)
        guard case .failed = session.uploads.phase else {
            Issue.record("expected failed, got \(session.uploads.phase)")
            return
        }

        session.open(other, accountID: accountA)
        #expect(session.uploads.phase == .idle)
        #expect(session.uploads.activeProjectName == nil)

        session.open(site, accountID: accountA)
        _ = try occupyUpload(session)
        session.open(other, accountID: accountA)
        #expect(session.uploads.isActive)
        #expect(session.uploads.phase == .preparing)
        #expect(session.uploads.activeProjectName == "site")
    }

    @Test func uploadFinishedWhileClosedStaysVisibleOnReopenOfSameProject() throws {
        let session = ProjectSession()
        let site = project(id: "p-site", name: "site")
        let other = project(id: "p-other", name: "other")
        session.open(site, accountID: accountA)
        let slot = try occupyUpload(session)
        session.close()
        finishUpload(slot, result: .failure(CloudflareError.api(status: 500, message: "boom", code: nil)), accountID: accountA)

        session.open(site, accountID: accountA)
        guard case .failed = session.uploads.phase else {
            Issue.record("expected failed banner kept, got \(session.uploads.phase)")
            return
        }
        session.open(other, accountID: accountA)
        #expect(session.uploads.phase == .idle)
    }

    @Test func expandedRowResetsOnEveryOpenAndClose() {
        let session = ProjectSession()
        let site = project(id: "p-site", name: "site")
        let other = project(id: "p-other", name: "other")
        session.open(site, accountID: accountA)
        session.toggleExpanded("fail-1")
        #expect(session.expandedDeploymentID == "fail-1")
        session.toggleExpanded("fail-1")
        #expect(session.expandedDeploymentID == nil)
        session.toggleExpanded("fail-1")

        session.open(other, accountID: accountA)
        #expect(session.expandedDeploymentID == nil)

        // 同项目重开也复位：select 同值会清日志缓存，保留展开会卡在加载中
        session.open(site, accountID: accountA)
        session.toggleExpanded("fail-1")
        session.open(site, accountID: accountA)
        #expect(session.expandedDeploymentID == nil)
        session.toggleExpanded("fail-1")

        session.close()
        #expect(session.expandedDeploymentID == nil)
    }
}
