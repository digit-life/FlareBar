import Foundation
import Testing
import UserNotifications
@testable import FlareCore
import FlareWidgetShared

@MainActor
final class RecordingDeploymentNoticeDelivery: DeploymentNoticeDelivery {
    var notices: [DeploymentNotice] = []
    func deliver(_ notice: DeploymentNotice) {
        notices.append(notice)
    }
}

@MainActor
struct DeploymentNoticeTests {
    private let accountID = "acc"
    private let older = Date(timeIntervalSince1970: 1_000)
    private let newer = Date(timeIntervalSince1970: 2_000)

    private func makeCenter(
        enabled: Bool = true,
        enabledSource: (() -> Bool)? = nil
    ) -> (DeploymentNoticeCenter, RecordingDeploymentNoticeDelivery) {
        let recording = RecordingDeploymentNoticeDelivery()
        let center = DeploymentNoticeCenter(
            delivery: recording,
            notificationsEnabled: enabledSource ?? { enabled }
        )
        return (center, recording)
    }

    private func deployment(
        id: String,
        status: StageStatus,
        createdOn: Date? = nil,
        url: String? = nil,
        hasURL: Bool = true,
        skipped: Bool? = nil,
        environment: String = "production"
    ) -> Deployment {
        let resolvedURL = hasURL ? (url ?? "https://\(id).pages.dev") : nil
        return Deployment(
            id: id, environment: environment, url: resolvedURL, aliases: nil,
            latestStage: Stage(name: "deploy", status: status, startedOn: nil, endedOn: nil),
            stages: nil, deploymentTrigger: nil, createdOn: createdOn, modifiedOn: nil, isSkipped: skipped
        )
    }

    private func project(
        id: String = "p",
        name: String = "site",
        canonical: Deployment?
    ) -> PagesProject {
        PagesProject(
            id: id, name: name, subdomain: nil,
            productionBranch: "main", createdOn: nil, canonicalDeployment: canonical
        )
    }

    private func completion(
        phase: UploadStore.Phase,
        deployment: Deployment? = nil,
        productionBefore: Deployment? = nil
    ) -> UploadStore.Completion {
        UploadStore.Completion(
            phase: phase,
            project: ProjectReference(accountID: accountID, projectID: "p"),
            deployment: deployment,
            productionBeforeUpload: productionBefore
        )
    }

    private func payload(from notice: DeploymentNotice) throws -> NotificationPayload {
        let raw = try #require(notice.flarebarPayload)
        let data = try #require(raw.data(using: .utf8))
        return try JSONDecoder().decode(NotificationPayload.self, from: data)
    }

    @Test func firstIngestDoesNotDeliver() {
        let (center, recording) = makeCenter()
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .success, createdOn: newer)),
        ])
        #expect(recording.notices.isEmpty)
    }

    @Test func activeToSuccessDeliversCompletion() throws {
        let (center, recording) = makeCenter()
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .active, createdOn: newer)),
        ])
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .success, createdOn: newer)),
        ])
        #expect(recording.notices.count == 1)
        let notice = try #require(recording.notices.first)
        #expect(notice.title == "FlareBar deployment finished")
        #expect(notice.body == "https://N.pages.dev")
    }

    @Test func polledNoticeNamesTheProjectAndThreadsByProject() throws {
        let (center, recording) = makeCenter()
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .active, createdOn: newer)),
        ])
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .success, createdOn: newer)),
        ])
        let notice = try #require(recording.notices.first)
        #expect(notice.subtitle == "site")
        #expect(notice.threadID == "acc/p")
        #expect(notice.body == "https://N.pages.dev")
    }

    @Test func noticeWithoutURLKeepsTheNameInTheBodyOnly() throws {
        let (center, recording) = makeCenter()
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .active, createdOn: newer, hasURL: false)),
        ])
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .failure, createdOn: newer, hasURL: false)),
        ])
        let notice = try #require(recording.notices.first)
        #expect(notice.body == "site")
        #expect(notice.subtitle == nil)
        #expect(notice.threadID == "acc/p")
    }

    @Test func uploadNoticeCarriesTheUploadedProjectName() throws {
        let (center, recording) = makeCenter()
        let done = deployment(id: "N", status: .success, createdOn: newer)
        center.handle(UploadStore.Completion(
            phase: .succeeded(deploymentID: "N", url: done.url),
            project: ProjectReference(accountID: accountID, projectID: "p"),
            deployment: done,
            productionBeforeUpload: nil,
            projectName: "site"
        ))
        let notice = try #require(recording.notices.first)
        #expect(notice.subtitle == "site")
        #expect(notice.threadID == "acc/p")
    }

    @Test func activeToFailureDeliversFailure() throws {
        let (center, recording) = makeCenter()
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .active, createdOn: newer, hasURL: false)),
        ])
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .failure, createdOn: newer, hasURL: false)),
        ])
        #expect(recording.notices.count == 1)
        let notice = try #require(recording.notices.first)
        #expect(notice.title == "FlareBar deployment failed")
        #expect(notice.body == "site")
    }

    @Test func sameIdSuccessAgainDoesNotDeliver() {
        let (center, recording) = makeCenter()
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .active, createdOn: newer)),
        ])
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .success, createdOn: newer)),
        ])
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .success, createdOn: newer)),
        ])
        #expect(recording.notices.count == 1)
    }

    @Test func newerCreatedOnIdChangeDelivers() {
        let (center, recording) = makeCenter()
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "P", status: .success, createdOn: older)),
        ])
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .success, createdOn: newer)),
        ])
        #expect(recording.notices.count == 1)
        #expect(recording.notices[0].title == "FlareBar deployment finished")
    }

    @Test func olderCreatedOnIdChangeIsRollbackAndSilent() {
        let (center, recording) = makeCenter()
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .success, createdOn: newer)),
        ])
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "P", status: .success, createdOn: older)),
        ])
        #expect(recording.notices.isEmpty)
    }

    @Test func missingCreatedOnIdChangeDoesNotDeliver() {
        let (center, recording) = makeCenter()
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "P", status: .success, createdOn: older)),
        ])
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .success, createdOn: nil)),
        ])
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "Q", status: .success, createdOn: newer)),
        ])
        #expect(recording.notices.isEmpty)
    }

    @Test func handleSucceededThenIngestSameIdSuccessStaysOneNotice() {
        let (center, recording) = makeCenter()
        let idle = deployment(id: "N", status: .idle, createdOn: newer)
        center.ingest(accountID: accountID, projects: [project(canonical: idle)])
        center.handle(completion(
            phase: .succeeded(deploymentID: "N", url: idle.url),
            deployment: idle
        ))
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .success, createdOn: newer)),
        ])
        #expect(recording.notices.count == 1)
        #expect(recording.notices[0].body == idle.url)
    }

    @Test func handleSucceededThenIngestNewCanonicalIdStaysOneNotice() {
        let (center, recording) = makeCenter()
        let old = deployment(id: "P", status: .success, createdOn: older)
        let uploaded = deployment(id: "N", status: .idle, createdOn: newer)
        center.ingest(accountID: accountID, projects: [project(canonical: old)])
        center.handle(completion(
            phase: .succeeded(deploymentID: "N", url: uploaded.url),
            deployment: uploaded,
            productionBefore: old
        ))
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .success, createdOn: newer)),
        ])
        #expect(recording.notices.count == 1)
    }

    @Test func preferenceOffRecordsNothingButUpdatesSnapshot() {
        var enabled = false
        let (center, recording) = makeCenter(enabledSource: { enabled })
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .active, createdOn: newer)),
        ])
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .success, createdOn: newer)),
        ])
        #expect(recording.notices.isEmpty)

        enabled = true
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .success, createdOn: newer)),
        ])
        #expect(recording.notices.isEmpty)

        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "M", status: .success, createdOn: Date(timeIntervalSince1970: 3_000))),
        ])
        #expect(recording.notices.count == 1)
    }

    @Test func forgetThenIngestIsBaselineAgain() {
        let (center, recording) = makeCenter()
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .active, createdOn: newer)),
        ])
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .success, createdOn: newer)),
        ])
        #expect(recording.notices.count == 1)

        center.forget(accountID: accountID)
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .success, createdOn: newer)),
        ])
        #expect(recording.notices.count == 1)
    }

    @Test func canceledOnlyViaHandleAndDoesNotDeliver() {
        let (center, recording) = makeCenter()
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .active, createdOn: newer)),
        ])
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .canceled, createdOn: newer)),
        ])
        center.handle(completion(phase: .canceled))
        #expect(recording.notices.isEmpty)
    }

    @Test func nonTerminalAndSkippedAndUnknownDoNotDeliver() {
        let (center, recording) = makeCenter()
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .active, createdOn: newer)),
        ])
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .idle, createdOn: newer)),
        ])
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .skipped, createdOn: newer)),
        ])
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .unknown("weird"), createdOn: newer)),
        ])
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .success, createdOn: newer, skipped: true)),
        ])
        center.ingest(accountID: accountID, projects: [project(canonical: nil)])
        #expect(recording.notices.isEmpty)
    }

    @Test func disappearedProjectDoesNotDeliver() {
        let (center, recording) = makeCenter()
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .success, createdOn: newer)),
        ])
        center.ingest(accountID: accountID, projects: [])
        #expect(recording.notices.isEmpty)
    }

    @Test func previewNonCanonicalDoesNotAffect() {
        let (center, recording) = makeCenter()
        let production = deployment(id: "N", status: .success, createdOn: older)
        center.ingest(accountID: accountID, projects: [project(canonical: production)])
        center.ingest(accountID: accountID, projects: [project(canonical: production)])
        #expect(recording.notices.isEmpty)
    }

    @Test func handleFailedDeliversMessageAndIgnoresNonTerminalPhase() {
        let (center, recording) = makeCenter()
        center.handle(completion(phase: .uploading))
        center.handle(completion(phase: .failed("磁盘满了")))
        #expect(recording.notices.count == 1)
        #expect(recording.notices[0].title == "FlareBar deployment failed")
        #expect(recording.notices[0].body == "磁盘满了")
    }

    @Test func handleSucceededWithNilStageStillSuppressesLaterIngest() {
        let (center, recording) = makeCenter()
        let bare = Deployment(
            id: "N", environment: "production", url: "https://N.pages.dev", aliases: nil,
            latestStage: nil, stages: nil, deploymentTrigger: nil,
            createdOn: newer, modifiedOn: nil, isSkipped: nil
        )
        center.ingest(accountID: accountID, projects: [project(canonical: bare)])
        center.handle(completion(phase: .succeeded(deploymentID: "N", url: bare.url), deployment: bare))
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .success, createdOn: newer)),
        ])
        #expect(recording.notices.count == 1)
    }

    @Test func newerProductionSuccessAttachesRollbackPayload() throws {
        let (center, recording) = makeCenter()
        let old = deployment(id: "P", status: .success, createdOn: older)
        let new = deployment(id: "N", status: .success, createdOn: newer)
        center.ingest(accountID: accountID, projects: [project(canonical: old)])
        center.ingest(accountID: accountID, projects: [project(canonical: new)])
        let notice = try #require(recording.notices.first)
        #expect(notice.categoryID == DeploymentNotice.categoryID)
        #expect(notice.rollbackActionID == DeploymentNotice.rollbackActionID)
        let decoded = try payload(from: notice)
        #expect(decoded.version == 1)
        #expect(decoded.rollback?.targetDeploymentID == "P")
        #expect(decoded.rollback?.expectedCanonicalID == "N")
    }

    @Test func pollingFailureHasNoRollbackCategory() throws {
        let (center, recording) = makeCenter()
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .active, createdOn: newer)),
        ])
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .failure, createdOn: newer)),
        ])
        let notice = try #require(recording.notices.first)
        #expect(notice.categoryID == nil)
        let decoded = try payload(from: notice)
        #expect(decoded.rollback == nil)
        #expect(decoded.project.projectID == "p")
    }

    @Test func forgetAllClearsEveryAccount() {
        let (center, recording) = makeCenter()
        center.ingest(accountID: "a1", projects: [
            project(canonical: deployment(id: "N", status: .active, createdOn: newer)),
        ])
        center.ingest(accountID: "a2", projects: [
            project(id: "q", canonical: deployment(id: "M", status: .active, createdOn: newer)),
        ])
        center.forgetAll()
        center.ingest(accountID: "a1", projects: [
            project(canonical: deployment(id: "N", status: .success, createdOn: newer)),
        ])
        center.ingest(accountID: "a2", projects: [
            project(id: "q", canonical: deployment(id: "M", status: .success, createdOn: newer)),
        ])
        #expect(recording.notices.isEmpty)
    }

    @Test func projectStoreEqualReplaceDoesNotCommit() {
        let store = ProjectStore()
        var commits = 0
        store.onProjectsCommitted = { _, _ in commits += 1 }
        let list = [project(canonical: deployment(id: "N", status: .success, createdOn: newer))]
        store.replace(accountID: accountID, projects: list)
        let firstUpdated = store.lastUpdatedByAccount[accountID]
        store.replace(accountID: accountID, projects: list)
        #expect(commits == 1)
        #expect(store.lastUpdatedByAccount[accountID] != nil)
        #expect(store.lastUpdatedByAccount[accountID]! >= firstUpdated!)
    }

    @Test func projectStoreStatusChangeCommitsOnceAndIngests() {
        let store = ProjectStore()
        let (center, recording) = makeCenter()
        store.onProjectsCommitted = { accountID, projects in
            center.ingest(accountID: accountID, projects: projects)
        }
        store.replace(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .active, createdOn: newer)),
        ])
        store.replace(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .success, createdOn: newer)),
        ])
        #expect(recording.notices.count == 1)
        store.replace(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .success, createdOn: newer)),
        ])
        #expect(recording.notices.count == 1)
    }

    @Test func projectStoreClearForgetsAccount() {
        let store = ProjectStore()
        let (center, recording) = makeCenter()
        store.onProjectsCommitted = { accountID, projects in
            center.ingest(accountID: accountID, projects: projects)
        }
        store.onAccountCleared = { accountID in
            center.forget(accountID: accountID)
        }
        store.replace(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .active, createdOn: newer)),
        ])
        store.replace(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .success, createdOn: newer)),
        ])
        #expect(recording.notices.count == 1)
        store.clear(accountID: accountID)
        store.replace(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .success, createdOn: newer)),
        ])
        #expect(recording.notices.count == 1)
    }

    @Test func projectStoreResetForgetsAll() {
        let store = ProjectStore()
        let (center, recording) = makeCenter()
        store.onProjectsCommitted = { accountID, projects in
            center.ingest(accountID: accountID, projects: projects)
        }
        store.onReset = { center.forgetAll() }
        store.replace(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .active, createdOn: newer)),
        ])
        store.reset()
        store.replace(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .success, createdOn: newer)),
        ])
        #expect(recording.notices.isEmpty)
    }

    @Test func handlePreferenceOffStillSuppresses() {
        var enabled = false
        let (center, recording) = makeCenter(enabledSource: { enabled })
        let idle = deployment(id: "N", status: .idle, createdOn: newer)
        center.ingest(accountID: accountID, projects: [project(canonical: idle)])
        center.handle(completion(
            phase: .succeeded(deploymentID: "N", url: idle.url),
            deployment: idle
        ))
        #expect(recording.notices.isEmpty)
        enabled = true
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .success, createdOn: newer)),
        ])
        #expect(recording.notices.isEmpty)
    }

    @Test func handleFailedThenIngestSameIdFailureStaysOneNotice() {
        let (center, recording) = makeCenter()
        let failed = deployment(id: "N", status: .failure, createdOn: newer)
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .active, createdOn: newer)),
        ])
        center.handle(completion(phase: .failed("构建失败"), deployment: failed))
        center.ingest(accountID: accountID, projects: [project(canonical: failed)])
        #expect(recording.notices.count == 1)
        #expect(recording.notices[0].body == "构建失败")
    }

    @Test func forgetClearsSuppressSoLaterIngestCanDeliver() {
        let (center, recording) = makeCenter()
        let idle = deployment(id: "N", status: .idle, createdOn: newer)
        center.ingest(accountID: accountID, projects: [project(canonical: idle)])
        center.handle(completion(
            phase: .succeeded(deploymentID: "N", url: idle.url),
            deployment: idle
        ))
        #expect(recording.notices.count == 1)
        center.forget(accountID: accountID)
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .idle, createdOn: newer)),
        ])
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .success, createdOn: newer)),
        ])
        #expect(recording.notices.count == 2)
    }

    @Test func equalCreatedOnIdChangeDoesNotDeliver() {
        let (center, recording) = makeCenter()
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "P", status: .success, createdOn: older)),
        ])
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .success, createdOn: older)),
        ])
        #expect(recording.notices.isEmpty)
    }

    @Test func ingestDoesNotCrossAccounts() {
        let (center, recording) = makeCenter()
        center.ingest(accountID: "a1", projects: [
            project(canonical: deployment(id: "N", status: .active, createdOn: newer)),
        ])
        center.ingest(accountID: "a2", projects: [
            project(id: "q", canonical: deployment(id: "M", status: .active, createdOn: newer)),
        ])
        center.ingest(accountID: "a1", projects: [
            project(canonical: deployment(id: "N", status: .success, createdOn: newer)),
        ])
        #expect(recording.notices.count == 1)
        center.ingest(accountID: "a2", projects: [
            project(id: "q", canonical: deployment(id: "M", status: .active, createdOn: newer)),
        ])
        #expect(recording.notices.count == 1)
    }

    @Test func handleSucceededAttachesRollbackPayload() throws {
        let (center, recording) = makeCenter()
        let old = deployment(id: "P", status: .success, createdOn: older)
        let uploaded = deployment(id: "N", status: .idle, createdOn: newer)
        center.handle(completion(
            phase: .succeeded(deploymentID: "N", url: uploaded.url),
            deployment: uploaded,
            productionBefore: old
        ))
        let notice = try #require(recording.notices.first)
        let decoded = try payload(from: notice)
        #expect(decoded.rollback?.targetDeploymentID == "P")
        #expect(decoded.rollback?.expectedCanonicalID == "N")
        #expect(notice.categoryID == DeploymentNotice.categoryID)
    }

    @Test func previewCanonicalSuccessHasNoRollbackAction() throws {
        let (center, recording) = makeCenter()
        let old = deployment(id: "P", status: .success, createdOn: older, environment: "preview")
        let new = deployment(id: "N", status: .success, createdOn: newer, environment: "preview")
        center.ingest(accountID: accountID, projects: [project(canonical: old)])
        center.ingest(accountID: accountID, projects: [project(canonical: new)])
        let notice = try #require(recording.notices.first)
        #expect(notice.categoryID == nil)
        let decoded = try payload(from: notice)
        #expect(decoded.rollback == nil)
    }

    // MARK: 编码 → 入站 resolve 往返（出站与解码同源）

    @Test func rollbackNoticePayloadResolvesBackToRollbackIntent() throws {
        let (center, recording) = makeCenter()
        let old = deployment(id: "P", status: .success, createdOn: older)
        let new = deployment(id: "N", status: .success, createdOn: newer)
        center.ingest(accountID: accountID, projects: [project(canonical: old)])
        center.ingest(accountID: accountID, projects: [project(canonical: new)])
        let notice = try #require(recording.notices.first)
        let raw = try #require(notice.flarebarPayload)

        let intent = ExternalIntentRouter.resolve(
            actionIdentifier: try #require(notice.rollbackActionID),
            payloadJSON: raw
        )
        #expect(intent == .rollback(RollbackRequest(
            project: ProjectReference(accountID: accountID, projectID: "p"),
            targetDeploymentID: "P",
            expectedCanonicalID: "N"
        )))
    }

    @Test func failureNoticePayloadResolvesOpenWithoutRollback() throws {
        let (center, recording) = makeCenter()
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .active, createdOn: newer)),
        ])
        center.ingest(accountID: accountID, projects: [
            project(canonical: deployment(id: "N", status: .failure, createdOn: newer)),
        ])
        let notice = try #require(recording.notices.first)
        let raw = try #require(notice.flarebarPayload)

        // 点通知主体打开项目；失败通知没有回滚目标，点「回滚…」只唤起面板
        let intent = ExternalIntentRouter.resolve(
            actionIdentifier: UNNotificationDefaultActionIdentifier,
            payloadJSON: raw
        )
        #expect(intent == .openProject(ProjectReference(accountID: accountID, projectID: "p")))
        #expect(
            ExternalIntentRouter.resolve(actionIdentifier: DeploymentNotice.rollbackActionID, payloadJSON: raw) == nil
        )
    }
}
