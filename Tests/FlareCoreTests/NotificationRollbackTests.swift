import Foundation
import Testing
import os
@testable import FlareCore
import FlareWidgetShared

@MainActor
struct NotificationRollbackTests {
    private func production(
        id: String,
        status: StageStatus = .success,
        skipped: Bool? = nil
    ) -> Deployment {
        Deployment(
            id: id, environment: "production", url: "https://\(id).pages.dev", aliases: nil,
            latestStage: Stage(name: "deploy", status: status, startedOn: nil, endedOn: nil),
            stages: nil, deploymentTrigger: nil, createdOn: nil, modifiedOn: nil, isSkipped: skipped
        )
    }

    private func preview(id: String) -> Deployment {
        Deployment(
            id: id, environment: "preview", url: "https://\(id).pages.dev", aliases: nil,
            latestStage: Stage(name: "deploy", status: .success, startedOn: nil, endedOn: nil),
            stages: nil, deploymentTrigger: nil, createdOn: nil, modifiedOn: nil, isSkipped: nil
        )
    }

    private var project: ProjectReference {
        ProjectReference(accountID: "acc", projectID: "p")
    }

    @Test func productionOldToNewBindsTargetAndExpected() throws {
        let old = production(id: "P")
        let new = production(id: "N")
        let request = RollbackRequest.fromUpload(
            project: project, deployment: new, productionBeforeUpload: old
        )
        #expect(request?.targetDeploymentID == "P")
        #expect(request?.expectedCanonicalID == "N")
        #expect(request?.project == project)

        let payload = NotificationPayload.make(
            from: UploadStore.Completion(
                phase: .succeeded(deploymentID: "N", url: new.url),
                project: project,
                deployment: new,
                productionBeforeUpload: old
            )
        )
        #expect(payload.version == 1)
        #expect(payload.rollback == request)

        let encoded = try JSONEncoder().encode(payload)
        let decoded = try JSONDecoder().decode(NotificationPayload.self, from: encoded)
        #expect(decoded == payload)
        #expect(decoded.rollback?.targetDeploymentID == "P")
    }

    @Test func sameCanonicalAndNewHaveNoRollbackAction() {
        let same = production(id: "P")
        #expect(
            RollbackRequest.fromUpload(project: project, deployment: same, productionBeforeUpload: same) == nil
        )
    }


    @Test func previewFailureCancelAndMissingOldHaveNoAction() {
        let old = production(id: "P")
        #expect(
            RollbackRequest.fromUpload(project: project, deployment: preview(id: "N"), productionBeforeUpload: old) == nil
        )
        #expect(
            RollbackRequest.fromUpload(
                project: project,
                deployment: production(id: "N"),
                productionBeforeUpload: production(id: "P", status: .failure)
            ) == nil
        )
        #expect(
            RollbackRequest.fromUpload(
                project: project,
                deployment: production(id: "N"),
                productionBeforeUpload: production(id: "P", skipped: true)
            ) == nil
        )
        #expect(
            RollbackRequest.fromUpload(project: project, deployment: production(id: "N"), productionBeforeUpload: nil) == nil
        )
        #expect(
            RollbackRequest.fromUpload(project: project, deployment: nil, productionBeforeUpload: old) == nil
        )
        let canceled = NotificationPayload.make(
            from: UploadStore.Completion(
                phase: .canceled, project: project, deployment: nil, productionBeforeUpload: old
            )
        )
        #expect(canceled.rollback == nil)
        #expect(canceled.project == project)
    }

    @Test func completionKeepsStartProjectAfterDraftCleared() async throws {
        let api = CombinedAPI()
        api.accountsResult = .success([
            CloudflareAccount(id: "00000000000000000000000000000acc", name: "A")
        ])
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api)
        _ = try await accounts.addToken("oauth")
        let projects = ProjectStore()
        let uploads = UploadStore()
        let pages = PagesOperations(
            projects: projects, uploads: uploads, deployments: DeploymentStore(),
            accounts: accounts, api: api
        )
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("flarebar-rollback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: root.appendingPathComponent("index.html"))
        defer { try? FileManager.default.removeItem(at: root) }

        let old = production(id: "P")
        let project = PagesProject(
            id: "proj-frozen", name: "site", subdomain: nil,
            productionBranch: "main", createdOn: nil, canonicalDeployment: old
        )
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [project])
        let draft = try await pages.stage(
            urls: [root], accountID: "00000000000000000000000000000acc", project: project
        )
        let finish = OSAllocatedUnfairLock<UploadStore.Completion?>(initialState: nil)
        uploads.onFinish = { completion in finish.withLock { $0 = completion } }
        // 生产直传场景：测试通知负载，确认已在闸门之外发生。
        // 上传进行中清草稿：Completion 仍保留发起时的 project（目录输入无解压目录可删）。
        let task = Task { @MainActor in
            try await pages.deploy(draft: draft, intent: .branch("main"), confirmed: true)
        }
        uploads.clearDraft()
        _ = try? await task.value
        let completion = try #require(finish.withLock { $0 })
        #expect(completion.project.accountID == "00000000000000000000000000000acc")
        #expect(completion.project.projectID == "proj-frozen")
        #expect(completion.productionBeforeUpload?.id == "P")
        #expect(completion.deployment?.id == "dep-new")
        let payload = NotificationPayload.make(from: completion)
        #expect(payload.rollback?.targetDeploymentID == "P")
        #expect(payload.rollback?.expectedCanonicalID == "dep-new")
        #expect(finish.withLock { $0?.projectName } == "site")
    }
}
