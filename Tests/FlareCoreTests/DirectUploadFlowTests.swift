import Testing
import Foundation
import os
@testable import FlareCore
import FlareWidgetShared

/// 全流程 stub：记录调用顺序，可配置缺失集合 / 失败点 / 慢上传（取消路径）。
final class StubDirectUploadAPI: DirectUploadAPI, Sendable {
    private struct State {
        var calls: [String] = []
        var manifests: [[String: String]] = []
        var branches: [String] = []
        var missingHashes: Set<String> = []
        /// 默认视所有资产为缺失（多数测试）；显式配 missingHashes 的测试置 false。
        var uploadAll = true
        var failOn: String?
        var slowUpload = false
        var slowUpsert = false
        var lastUploadAssetCounts: [Int] = []
        var onCreateDeployment: (@Sendable () async -> Void)?
        var onCheckMissing: (@Sendable () -> Void)?
        /// 每次 uploadAssets 调用弹出队首并抛出；队列空了才走原逻辑。
        var uploadFailures: [CloudflareError] = []
        /// 每次 uploadAssets 收到的 jwt（验证续期后用的是新 JWT）。
        var uploadJWTs: [String] = []
        var tokenRequests = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var failOn: String? {
        get { state.withLock(\.failOn) }
        set { state.withLock { $0.failOn = newValue } }
    }
    var slowUpload: Bool {
        get { state.withLock(\.slowUpload) }
        set { state.withLock { $0.slowUpload = newValue } }
    }
    var slowUpsert: Bool {
        get { state.withLock(\.slowUpsert) }
        set { state.withLock { $0.slowUpsert = newValue } }
    }
    var onCreateDeployment: (@Sendable () async -> Void)? {
        get { state.withLock(\.onCreateDeployment) }
        set { state.withLock { $0.onCreateDeployment = newValue } }
    }
    var onCheckMissing: (@Sendable () -> Void)? {
        get { state.withLock(\.onCheckMissing) }
        set { state.withLock { $0.onCheckMissing = newValue } }
    }
    var missingHashes: Set<String> {
        get { state.withLock(\.missingHashes) }
        set { state.withLock { $0.missingHashes = newValue } }
    }
    var uploadAll: Bool {
        get { state.withLock(\.uploadAll) }
        set { state.withLock { $0.uploadAll = newValue } }
    }
    var calls: [String] { state.withLock(\.calls) }
    var manifests: [[String: String]] { state.withLock(\.manifests) }
    var branches: [String] { state.withLock(\.branches) }
    var lastUploadAssetCounts: [Int] { state.withLock(\.lastUploadAssetCounts) }
    var uploadFailures: [CloudflareError] {
        get { state.withLock(\.uploadFailures) }
        set { state.withLock { $0.uploadFailures = newValue } }
    }
    var uploadJWTs: [String] { state.withLock(\.uploadJWTs) }
    var tokenRequests: Int { state.withLock(\.tokenRequests) }

    func uploadToken(token: String, accountID: String, projectName: String) async throws -> String {
        let n = state.withLock {
            $0.calls.append("uploadToken")
            $0.tokenRequests += 1
            return $0.tokenRequests
        }
        if failOn == "pagesEditRequired" {
            throw CloudflareError.api(
                status: 403, message: "Unauthorized to access requested resource", code: 9109
            )
        }
        return n == 1 ? "jwt" : "jwt-\(n)"
    }

    func checkMissingAssets(jwt: String, hashes: [String]) async throws -> [String] {
        let hook = state.withLock {
            $0.calls.append("checkMissing")
            return $0.onCheckMissing
        }
        hook?()
        let config = state.withLock { ($0.missingHashes, $0.uploadAll) }
        let (missing, uploadAll) = config
        if uploadAll && missing.isEmpty { return hashes }
        return hashes.filter { missing.contains($0) }
    }

    func uploadAssets(jwt: String, assets: [SiteAsset]) async throws -> Int {
        state.withLock {
            $0.calls.append("uploadAssets")
            $0.lastUploadAssetCounts.append(assets.count)
            $0.uploadJWTs.append(jwt)
        }
        if slowUpload { try await Task.sleep(for: .seconds(10)) }
        let queued = state.withLock { state -> CloudflareError? in
            guard !state.uploadFailures.isEmpty else { return nil }
            return state.uploadFailures.removeFirst()
        }
        if let queued { throw queued }
        if failOn == "upload" { throw CloudflareError.api(status: 500, message: "boom", code: nil) }
        return assets.count
    }

    func upsertHashes(jwt: String, hashes: [String]) async throws {
        state.withLock { $0.calls.append("upsertHashes") }
        if slowUpsert { try await Task.sleep(for: .seconds(10)) }
    }

    func createDeployment(
        token: String, accountID: String, projectName: String,
        manifest: [String: String], branch: String, commitMessage: String
    ) async throws -> Deployment {
        state.withLock {
            $0.calls.append("createDeployment")
            $0.manifests.append(manifest)
            $0.branches.append(branch)
        }
        if failOn == "deploy" { throw CloudflareError.api(status: 400, message: "bad manifest", code: nil) }
        let hook = state.withLock(\.onCreateDeployment)
        await hook?()
        return Deployment(
            id: "dep-new", environment: branch == "main" ? "production" : "preview",
            url: "https://new.pages.dev", aliases: nil, latestStage: nil, stages: nil,
            deploymentTrigger: nil, createdOn: nil, modifiedOn: nil, isSkipped: nil
        )
    }
}

@MainActor
private struct OpsStack {
    let api: CombinedAPI
    let accounts: AccountStore
    let projects: ProjectStore
    let deployments: DeploymentStore
    let uploads: UploadStore
    let pages: PagesOperations
}

@MainActor
private func makeOps() async throws -> OpsStack {
    let api = CombinedAPI()
    api.accountsResult = .success([CloudflareAccount(id: "00000000000000000000000000000acc", name: "A")])
    let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api)
    _ = try await accounts.addToken("tok")
    let projects = ProjectStore()
    let deployments = DeploymentStore()
    let uploads = UploadStore()
    let pages = PagesOperations(
        projects: projects, uploads: uploads, deployments: deployments,
        accounts: accounts, api: api
    )
    pages.uploadRetry = DirectUploadRun.Retry(sleep: { _ in })
    return OpsStack(api: api, accounts: accounts, projects: projects,
                    deployments: deployments, uploads: uploads, pages: pages)
}

/// 拖入等价物：建源目录 → pages.stage（唯一暂存入口）→ 账本登记项目供 deploy 解析。
@MainActor
private func makeDraft(
    _ ops: OpsStack, fileCount: Int = 3, productionBranch: String? = "main"
) async throws -> UploadStore.Draft {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("flarebar-flow-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    for i in 0..<fileCount {
        try Data("content-\(i)".utf8).write(to: root.appendingPathComponent("f\(i).html"))
    }
    let project = PagesProject(
        id: "p", name: "site", subdomain: nil,
        productionBranch: productionBranch, createdOn: nil, canonicalDeployment: nil
    )
    ops.projects.replace(accountID: "00000000000000000000000000000acc", projects: [project])
    return try await ops.pages.stage(
        urls: [root], accountID: "00000000000000000000000000000acc", project: project
    )
}

@MainActor
@Suite
struct UploadStoreFlowTests {
    @Test func stageBuildsDraftWithPreviewDefault() async throws {
        let ops = try await makeOps()
        let draft = try await makeDraft(ops)
        #expect(ops.uploads.draft == draft)
        #expect(draft.defaultBranch == "preview")  // 默认 Preview（Phase 2a 验收项）
        #expect(ops.uploads.draftError == nil)
        #expect(ops.uploads.isActive == false)
        #expect(
            UploadPresentation.state(uploads: ops.uploads, selectedProjectName: "site")
                == .config(draft)
        )

        // productionBranch 恰好叫 preview 时默认值避开
        let ops2 = try await makeOps()
        let draft2 = try await makeDraft(ops2, productionBranch: "preview")
        #expect(draft2.defaultBranch == "preview-draft")
        ops.uploads.clearDraft()
        ops2.uploads.clearDraft()
    }

    @Test func unconfirmedProductionDeployIsRejectedAndKeepsDraft() async throws {
        let ops = try await makeOps()
        // 生产分支缺失 → 有效 main；手填 main 即生产直传，需确认。
        let draft = try await makeDraft(ops, productionBranch: nil)
        let finish = OSAllocatedUnfairLock<UploadStore.Completion?>(initialState: nil)
        ops.uploads.onFinish = { completion in finish.withLock { $0 = completion } }

        await #expect(throws: PagesOperationError.confirmationRequired) {
            try await ops.pages.deploy(draft: draft, intent: .branch("main"), confirmed: false)
        }
        #expect(ops.uploads.phase == .idle)
        #expect(ops.uploads.draft != nil)
        #expect(ops.uploads.draftError == nil)
        #expect(ops.api.upload.calls.isEmpty)
        // 拒绝零副作用：不触发 onFinish（不发失败通知）
        #expect(finish.withLock { $0 } == nil)
        ops.uploads.clearDraft()
    }

    @Test func confirmedProductionDeploysAndClearsDraft() async throws {
        let ops = try await makeOps()
        let draft = try await makeDraft(ops, productionBranch: nil)
        let finish = OSAllocatedUnfairLock<UploadStore.Completion?>(initialState: nil)
        ops.uploads.onFinish = { completion in finish.withLock { $0 = completion } }

        _ = try await ops.pages.deploy(draft: draft, intent: .branch("main"), confirmed: true)
        #expect(ops.uploads.draft == nil)          // 消费即清
        guard case .succeeded = finish.withLock({ $0 })?.phase else {
            Issue.record("expected succeeded, got \(String(describing: finish.withLock({ $0 })?.phase))")
            return
        }
        #expect(ops.api.upload.branches == ["main"])  // 提交给 API 的是有效生产名
    }

    @Test func rejectionThenConfirmedRetryOnSameDraftSucceeds() async throws {
        let ops = try await makeOps()
        let draft = try await makeDraft(ops, productionBranch: nil)
        let finish = OSAllocatedUnfairLock<UploadStore.Completion?>(initialState: nil)
        ops.uploads.onFinish = { completion in finish.withLock { $0 = completion } }

        await #expect(throws: PagesOperationError.confirmationRequired) {
            try await ops.pages.deploy(draft: draft, intent: .branch("main"), confirmed: false)
        }

        // 拒绝没有毒化 store：同一草稿确认后重试真的开始并提交生产分支
        _ = try await ops.pages.deploy(draft: draft, intent: .branch("main"), confirmed: true)
        guard case .succeeded = finish.withLock({ $0 })?.phase else {
            Issue.record("expected succeeded, got \(String(describing: finish.withLock({ $0 })?.phase))")
            return
        }
        #expect(ops.api.upload.calls.contains("createDeployment"))
        #expect(ops.api.upload.branches == ["main"])
    }

    @Test func rejectionThenPreviewRetryOnSameDraftSucceeds() async throws {
        let ops = try await makeOps()
        let draft = try await makeDraft(ops, productionBranch: nil)
        let finish = OSAllocatedUnfairLock<UploadStore.Completion?>(initialState: nil)
        ops.uploads.onFinish = { completion in finish.withLock { $0 = completion } }

        await #expect(throws: PagesOperationError.confirmationRequired) {
            try await ops.pages.deploy(draft: draft, intent: .branch("main"), confirmed: false)
        }

        // 误点生产被拒后改走默认 Preview：不传 confirmed 也能开始
        _ = try await ops.pages.deploy(draft: draft, intent: .branch("preview"), confirmed: false)
        guard case .succeeded = finish.withLock({ $0 })?.phase else {
            Issue.record("expected succeeded, got \(String(describing: finish.withLock({ $0 })?.phase))")
            return
        }
        #expect(ops.api.upload.branches == ["preview"])
    }

    @Test func blankProductionBranchCountsWhitespaceAsMissing() async throws {
        let ops = try await makeOps()
        let draft = try await makeDraft(ops, productionBranch: "  \n")

        await #expect(throws: PagesOperationError.confirmationRequired) {
            try await ops.pages.deploy(draft: draft, intent: .branch("main"), confirmed: false)
        }
        #expect(ops.uploads.draft != nil)
        #expect(ops.api.upload.calls.isEmpty)
        ops.uploads.clearDraft()
    }

    @Test func happyPathSucceedsWithFullManifest() async throws {
        let ops = try await makeOps()
        let draft = try await makeDraft(ops)
        let finish = OSAllocatedUnfairLock<UploadStore.Completion?>(initialState: nil)
        ops.uploads.onFinish = { completion in finish.withLock { $0 = completion } }

        let report = try await ops.pages.deploy(draft: draft, intent: .branch("preview"), confirmed: false)
        guard case .succeeded(let id, let url) = finish.withLock({ $0 })?.phase else {
            Issue.record("expected succeeded, got \(String(describing: finish.withLock({ $0 })?.phase))")
            return
        }
        #expect(id == "dep-new")
        #expect(url == "https://new.pages.dev")
        #expect(ops.uploads.draft == nil)          // 消费即清
        #expect(!ops.uploads.isActive)
        #expect(
            UploadPresentation.state(uploads: ops.uploads, selectedProjectName: "site")
                == .finished(.succeeded(deploymentID: id, url: url))
        )
        ops.uploads.dismiss()
        #expect(
            UploadPresentation.state(uploads: ops.uploads, selectedProjectName: "site")
                == .dropZone(projectName: "site", draftError: nil)
        )
        #expect(report.branch == "preview")

        // 调用顺序 = 直传三步协议（Phase 0 §5.1）
        #expect(ops.api.upload.calls == ["uploadToken", "checkMissing", "uploadAssets", "upsertHashes", "createDeployment"])
        #expect(ops.api.upload.branches == ["preview"])
        // manifest 全量 3 个文件、键带前导 /
        #expect(ops.api.upload.manifests.count == 1)
        #expect(ops.api.upload.manifests[0].count == 3)
        #expect(ops.api.upload.manifests[0].keys.allSatisfy { $0.hasPrefix("/") })
        #expect(ops.api.upload.manifests[0]["/f0.html"] != nil)
    }

    @Test func uploadFailureSurfacesInPhase() async throws {
        let ops = try await makeOps()
        ops.api.upload.failOn = "upload"
        let draft = try await makeDraft(ops)

        await #expect(throws: PagesOperationError.self) {
            try await ops.pages.deploy(draft: draft, intent: .branch("preview"), confirmed: false)
        }
        guard case .failed(let message) = ops.uploads.phase else {
            Issue.record("expected failed, got \(ops.uploads.phase)")
            return
        }
        #expect(message.contains("boom"))
        #expect(ops.uploads.draft == nil)
        #expect(
            UploadPresentation.state(uploads: ops.uploads, selectedProjectName: "site")
                == .finished(.failed(message))
        )
    }

    @Test func deploymentFailureSurfacesInPhase() async throws {
        let ops = try await makeOps()
        ops.api.upload.failOn = "deploy"
        let draft = try await makeDraft(ops)

        await #expect(throws: PagesOperationError.self) {
            try await ops.pages.deploy(draft: draft, intent: .branch("preview"), confirmed: false)
        }
        guard case .failed = ops.uploads.phase else {
            Issue.record("expected failed, got \(ops.uploads.phase)")
            return
        }
        // 上传已发生但部署没提交：失败来自 createDeployment
        #expect(ops.api.upload.calls.contains("createDeployment"))
        let presented = UploadPresentation.state(
            uploads: ops.uploads, selectedProjectName: "site"
        )
        guard case .finished(.failed(_)) = presented else {
            Issue.record("expected finished failed, got \(presented)")
            return
        }
    }

    @Test func cancelDuringSlowUpload() async throws {
        let ops = try await makeOps()
        ops.api.upload.slowUpload = true
        let draft = try await makeDraft(ops)
        let finish = OSAllocatedUnfairLock<UploadStore.Completion?>(initialState: nil)
        ops.uploads.onFinish = { completion in finish.withLock { $0 = completion } }

        let task = Task { @MainActor in
            try await ops.pages.deploy(draft: draft, intent: .branch("preview"), confirmed: false)
        }
        // deploy 在自己的 Task 里占槽：先等槽占用，再等进入上传桶阶段
        for _ in 0..<200 where !ops.uploads.isActive {
            try await Task.sleep(for: .milliseconds(10))
        }
        for _ in 0..<500 where ops.api.upload.lastUploadAssetCounts.isEmpty && ops.uploads.isActive {
            try await Task.sleep(for: .milliseconds(10))
        }
        let inFlight = UploadPresentation.state(
            uploads: ops.uploads, selectedProjectName: "other"
        )
        guard case .progress(let name, let stage, _) = inFlight else {
            Issue.record("expected in-flight progress, got \(inFlight)")
            ops.uploads.cancel()
            _ = try? await task.value
            return
        }
        #expect(name == "site")
        #expect(stage.allowsCancel)
        #expect(stage != .submitting)
        ops.uploads.cancel()
        await #expect(throws: CancellationError.self) {
            try await task.value
        }
        #expect(finish.withLock({ $0 })?.phase == .canceled)
        #expect(
            UploadPresentation.state(uploads: ops.uploads, selectedProjectName: "other")
                == .finished(.canceled)
        )
    }

    @Test func cancellingDeployTaskStopsDetachedRunBeforeSubmit() async throws {
        let ops = try await makeOps()
        ops.api.upload.slowUpload = true
        let draft = try await makeDraft(ops)

        let task = Task { @MainActor in
            try await ops.pages.deploy(draft: draft, intent: .branch("preview"), confirmed: false)
        }
        for _ in 0..<200 where !ops.uploads.isActive {
            try await Task.sleep(for: .milliseconds(10))
        }
        for _ in 0..<500 where ops.api.upload.lastUploadAssetCounts.isEmpty && ops.uploads.isActive {
            try await Task.sleep(for: .milliseconds(10))
        }
        task.cancel()
        await #expect(throws: CancellationError.self) {
            try await task.value
        }
        #expect(!ops.api.upload.calls.contains("createDeployment"))
        #expect(ops.uploads.phase == .canceled)
    }

    @Test func submittingIsVisibleOnStoreBeforeCreateDeployment() async throws {
        let ops = try await makeOps()
        let draft = try await makeDraft(ops)
        let seen = OSAllocatedUnfairLock<UploadStore.Phase?>(initialState: nil)
        let uploads = ops.uploads
        ops.api.upload.onCreateDeployment = {
            let phase = await MainActor.run { uploads.phase }
            seen.withLock { $0 = phase }
        }
        _ = try await ops.pages.deploy(draft: draft, intent: .branch("preview"), confirmed: false)
        #expect(seen.withLock { $0 } == .submitting)
    }

    @Test func createAndDeployFirstPublishWalksUploadProtocol() async throws {
        let ops = try await makeOps()
        ops.api.createProjectResult = .success(PagesProject(
            id: "p-new", name: "new-site", subdomain: nil,
            productionBranch: "main", createdOn: nil, canonicalDeployment: nil
        ))
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("flarebar-create-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("ok".utf8).write(to: root.appendingPathComponent("index.html"))

        var hooked = 0
        let report = try await ops.pages.createAndDeploy(
            accountID: "00000000000000000000000000000acc",
            name: "new-site",
            productionBranch: "main",
            urls: [root],
            onProjectCreated: { _, _ in hooked += 1 }
        )
        #expect(hooked == 1)
        #expect(report?.environment == .production)
        #expect(ops.api.upload.calls == [
            "uploadToken", "checkMissing", "uploadAssets", "upsertHashes", "createDeployment"
        ])
        #expect(ops.api.upload.branches == ["main"])
        #expect(ops.uploads.draft == nil)
    }
}

// MARK: - DirectUploadRun（非 MainActor）：collect + 协议 + 事件

struct DirectUploadRunTests {
    private func previewTarget() -> UploadTarget {
        UploadTarget(token: "t", accountID: "a", projectName: "p", branch: "preview", commitMessage: "m")
    }

    /// 现场写临时文件再 scan，走真实 collect。
    private func scanned(_ entries: [(name: String, data: Data)]) throws -> (files: [SiteCollector.ScannedFile], root: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("flarebar-run-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for entry in entries {
            try entry.data.write(to: root.appendingPathComponent(entry.name))
        }
        let (files, _) = try SiteCollector.scan(urls: [root])
        return (files, root)
    }

    private func recordingRetry() -> (DirectUploadRun.Retry, OSAllocatedUnfairLock<[Duration]>) {
        let slept = OSAllocatedUnfairLock<[Duration]>(initialState: [])
        return (DirectUploadRun.Retry(sleep: { duration in slept.withLock { $0.append(duration) } }), slept)
    }

    private func recordEvents(_ body: (@escaping @Sendable (UploadEvent) async -> Void) async throws -> Void) async throws -> [UploadEvent] {
        let box = OSAllocatedUnfairLock<[UploadEvent]>(initialState: [])
        try await body { event in box.withLock { $0.append(event) } }
        return box.withLock { $0 }
    }

    @Test func onlyMissingAssetsAreUploadedAndManifestIsComplete() async throws {
        let api = StubDirectUploadAPI()
        let entries = (0..<5).map { i in (name: "f\(i).html", data: Data("content-\(i)".utf8)) }
        let (files, root) = try scanned(entries)
        defer { try? FileManager.default.removeItem(at: root) }
        let assets = try SiteCollector.collect(scanned: files)
        // f0、f1 服务端已有（scan 排序后与下标一致）
        api.uploadAll = false
        api.missingHashes = Set(assets.map(\.key).dropFirst(2))

        let deployment = try await DirectUploadRun(api: api).run(
            files: files, target: UploadTarget(
                token: "oauth", accountID: "acc", projectName: "site",
                branch: "preview", commitMessage: "msg"
            )
        ) { _ in }

        #expect(deployment.id == "dep-new")
        #expect(api.calls == ["uploadToken", "checkMissing", "uploadAssets", "upsertHashes", "createDeployment"])
        #expect(api.lastUploadAssetCounts == [3])
        #expect(api.manifests[0].count == 5)
        #expect(api.manifests[0]["/f0.html"] == assets[0].key)
    }

    @Test func onlyMissingFilesAreReadBackForUpload() async throws {
        let api = StubDirectUploadAPI()
        let entries = (0..<5).map { i in (name: "f\(i).html", data: Data("content-\(i)".utf8)) }
        let (files, root) = try scanned(entries)
        defer { try? FileManager.default.removeItem(at: root) }
        let assets = try SiteCollector.collect(scanned: files)
        api.uploadAll = false
        api.missingHashes = Set(assets.prefix(2).map(\.key))
        let skip = Array(files.dropFirst(2))
        api.onCheckMissing = {
            for file in skip {
                try? FileManager.default.removeItem(at: file.sourceURL)
            }
        }

        let deployment = try await DirectUploadRun(api: api).run(
            files: files, target: UploadTarget(
                token: "oauth", accountID: "acc", projectName: "site",
                branch: "preview", commitMessage: "msg"
            )
        ) { _ in }

        #expect(deployment.id == "dep-new")
        #expect(api.lastUploadAssetCounts == [2])
        #expect(api.manifests[0].count == 5)
    }

    @Test func fileChangedBetweenHashAndUploadFailsBeforeSubmit() async throws {
        let api = StubDirectUploadAPI()
        let (files, root) = try scanned([(name: "index.html", data: Data("<html>hi</html>".utf8))])
        defer { try? FileManager.default.removeItem(at: root) }
        api.onCheckMissing = {
            try? Data("<html>changed</html>".utf8).write(to: files[0].sourceURL)
        }
        await #expect(throws: SiteCollectorError.changedDuringUpload(path: "index.html")) {
            try await DirectUploadRun(api: api).run(files: files, target: previewTarget()) { _ in }
        }
        #expect(!api.calls.contains("uploadAssets"))
        #expect(!api.calls.contains("createDeployment"))
    }

    @Test func collectFailureDoesNotTouchAPI() async throws {
        let api = StubDirectUploadAPI()
        let (files, root) = try scanned([(name: "index.html", data: Data("x".utf8))])
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.removeItem(at: files[0].sourceURL)
        let events = OSAllocatedUnfairLock<[UploadEvent]>(initialState: [])
        await #expect(throws: SiteCollectorError.readFailed(path: "index.html")) {
            try await DirectUploadRun(api: api).run(files: files, target: previewTarget()) { event in
                events.withLock { $0.append(event) }
            }
        }
        #expect(api.calls.isEmpty)
        #expect(events.withLock { $0 } == [.collecting])
    }

    @Test func cancelDuringSlowUploadStopsBeforeSubmit() async throws {
        let api = StubDirectUploadAPI()
        api.slowUpload = true
        let (files, root) = try scanned([(name: "a.html", data: Data("x".utf8))])
        defer { try? FileManager.default.removeItem(at: root) }
        let task = Task {
            try await DirectUploadRun(api: api).run(files: files, target: previewTarget()) { _ in }
        }
        for _ in 0..<500 where api.lastUploadAssetCounts.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!api.calls.contains("createDeployment"))
    }

    @Test func submittingFiresOnceBeforeDeployment() async throws {
        let api = StubDirectUploadAPI()
        let (files, root) = try scanned([(name: "a.html", data: Data("x".utf8))])
        defer { try? FileManager.default.removeItem(at: root) }
        let events = try await recordEvents { emit in
            _ = try await DirectUploadRun(api: api).run(files: files, target: previewTarget(), events: emit)
        }
        #expect(events.contains(.collecting))
        #expect(events.contains(.submitting))
        #expect(events.last == .submitting)
        #expect(api.calls.last == "createDeployment")
        #expect(events.filter { $0 == .submitting }.count == 1)
    }

    @Test func progressFractionClampsToFull() {
        #expect(UploadProgress().fraction == 0)
        #expect(UploadProgress(uploadedBytes: 5, totalBytes: 10).fraction == 0.5)
        #expect(UploadProgress(uploadedBytes: 99, totalBytes: 0).fraction == 0)  // totalBytes=0 防除零
        // 全 0 字节站点：桶传完即满格
        #expect(UploadProgress(totalBytes: 0, completedBuckets: 1, totalBuckets: 1).fraction == 1)
        #expect(UploadProgress(totalBytes: 0, completedBuckets: 0, totalBuckets: 1).fraction == 0)
    }

    @Test func progressIsMonotoneAndReachesFullWhenAllMissing() async throws {
        let api = StubDirectUploadAPI()
        let entries = (0..<4).map { i in
            (name: "f\(i).html", data: Data(repeating: UInt8(97 + i), count: 10))
        }
        let (files, root) = try scanned(entries)
        defer { try? FileManager.default.removeItem(at: root) }
        let events = try await recordEvents { emit in
            _ = try await DirectUploadRun(api: api).run(files: files, target: previewTarget(), events: emit)
        }
        // 并发回调可能乱序到达：按 store 规则折叠后必须单调且满格
        var folded: [UploadProgress] = []
        for event in events {
            guard case .progress(let snapshot) = event else { continue }
            if snapshot.completedBuckets >= (folded.last?.completedBuckets ?? 0) {
                folded.append(snapshot)
            }
        }
        let progress = try #require(folded.last)
        #expect(progress.uploadedBytes == 40)
        #expect(progress.totalBytes == 40)
        #expect(progress.totalBuckets == 1, "actual: \(folded)")
        #expect(progress.completedBuckets == 1, "actual: \(folded)")
        #expect(progress.fraction == 1)
        for pair in zip(folded, folded.dropFirst()) {
            #expect(pair.1.completedBuckets >= pair.0.completedBuckets)
            #expect(pair.1.uploadedBytes >= pair.0.uploadedBytes)
        }
    }

    @Test func progressReachesFullWithDuplicateContentFiles() async throws {
        // 同 key（同内容同扩展名）去重只传一份：进度基数按去重集合计
        let shared = Data(repeating: 0x61, count: 10)
        let (files, root) = try scanned([
            (name: "a.html", data: shared),
            (name: "b.html", data: shared),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let api = StubDirectUploadAPI()
        let events = try await recordEvents { emit in
            _ = try await DirectUploadRun(api: api).run(files: files, target: previewTarget(), events: emit)
        }
        var last: UploadProgress?
        for event in events {
            if case .progress(let snapshot) = event {
                if snapshot.completedBuckets >= (last?.completedBuckets ?? 0) {
                    last = snapshot
                }
            }
        }
        let progress = try #require(last)
        #expect(progress.uploadedBytes == 10)
        #expect(progress.totalBytes == 10)
        #expect(progress.fraction == 1)
        #expect(api.lastUploadAssetCounts == [1])
    }

    @Test func cancelDuringUpsertDoesNotCreateDeployment() async throws {
        let api = StubDirectUploadAPI()
        api.slowUpsert = true
        let (files, root) = try scanned([(name: "a.html", data: Data("x".utf8))])
        defer { try? FileManager.default.removeItem(at: root) }
        let task = Task {
            try await DirectUploadRun(api: api).run(files: files, target: previewTarget()) { _ in }
        }
        for _ in 0..<500 where !api.calls.contains("upsertHashes") {
            try await Task.sleep(for: .milliseconds(10))
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!api.calls.contains("createDeployment"))
        #expect(api.calls.last == "upsertHashes")
    }

    @Test func submittingEventIsRecordedBeforeCreateDeploymentHook() async throws {
        let api = StubDirectUploadAPI()
        let (files, root) = try scanned([(name: "a.html", data: Data("x".utf8))])
        defer { try? FileManager.default.removeItem(at: root) }
        let events = OSAllocatedUnfairLock<[UploadEvent]>(initialState: [])
        api.onCreateDeployment = {
            #expect(events.withLock { $0.last } == .submitting)
            #expect(events.withLock { $0.filter { $0 == .submitting }.count } == 1)
        }
        _ = try await DirectUploadRun(api: api).run(files: files, target: previewTarget()) { event in
            events.withLock { $0.append(event) }
        }
        #expect(api.calls.last == "createDeployment")
    }

    @Test func transientUploadFailureIsRetriedWithBackoff() async throws {
        let api = StubDirectUploadAPI()
        api.uploadFailures = [
            .api(status: 500, message: "boom", code: nil),
            .offline,
        ]
        let (files, root) = try scanned([(name: "a.html", data: Data("x".utf8))])
        defer { try? FileManager.default.removeItem(at: root) }
        let (retry, slept) = recordingRetry()
        _ = try await DirectUploadRun(api: api, retry: retry).run(
            files: files, target: previewTarget()
        ) { _ in }
        #expect(api.calls.filter { $0 == "uploadAssets" }.count == 3)
        #expect(api.calls.filter { $0 == "createDeployment" }.count == 1)
        #expect(slept.withLock { $0 } == [.seconds(1), .seconds(2)])
    }

    @Test func uploadGivesUpAfterFiveAttempts() async throws {
        let api = StubDirectUploadAPI()
        api.uploadFailures = Array(repeating: .api(status: 503, message: "down", code: nil), count: 5)
        let (files, root) = try scanned([(name: "a.html", data: Data("x".utf8))])
        defer { try? FileManager.default.removeItem(at: root) }
        let (retry, slept) = recordingRetry()
        await #expect(throws: CloudflareError.api(status: 503, message: "down", code: nil)) {
            try await DirectUploadRun(api: api, retry: retry).run(
                files: files, target: previewTarget()
            ) { _ in }
        }
        #expect(api.calls.filter { $0 == "uploadAssets" }.count == 5)
        #expect(slept.withLock { $0 } == [.seconds(1), .seconds(2), .seconds(4), .seconds(8)])
        #expect(!api.calls.contains("createDeployment"))
    }

    @Test func clientErrorIsNotRetried() async throws {
        let api = StubDirectUploadAPI()
        api.uploadFailures = [.api(status: 400, message: "bad", code: nil)]
        let (files, root) = try scanned([(name: "a.html", data: Data("x".utf8))])
        defer { try? FileManager.default.removeItem(at: root) }
        let (retry, slept) = recordingRetry()
        await #expect(throws: CloudflareError.api(status: 400, message: "bad", code: nil)) {
            try await DirectUploadRun(api: api, retry: retry).run(
                files: files, target: previewTarget()
            ) { _ in }
        }
        #expect(api.calls.filter { $0 == "uploadAssets" }.count == 1)
        #expect(slept.withLock { $0 }.isEmpty)
    }

    @Test func partialSuccessIsRetried() async throws {
        let api = StubDirectUploadAPI()
        api.uploadFailures = [.api(status: 200, message: "Incomplete", code: nil)]
        let (files, root) = try scanned([(name: "a.html", data: Data("x".utf8))])
        defer { try? FileManager.default.removeItem(at: root) }
        let (retry, slept) = recordingRetry()
        _ = try await DirectUploadRun(api: api, retry: retry).run(
            files: files, target: previewTarget()
        ) { _ in }
        #expect(api.calls.filter { $0 == "uploadAssets" }.count == 2)
        #expect(slept.withLock { $0 } == [.seconds(1)])
    }

    @Test func expiredUploadJWTIsRefreshedWithoutBackoff() async throws {
        let api = StubDirectUploadAPI()
        api.uploadFailures = [.tokenInvalid]
        let (files, root) = try scanned([(name: "a.html", data: Data("x".utf8))])
        defer { try? FileManager.default.removeItem(at: root) }
        let (retry, slept) = recordingRetry()
        _ = try await DirectUploadRun(api: api, retry: retry).run(
            files: files, target: previewTarget()
        ) { _ in }
        #expect(api.calls == [
            "uploadToken", "checkMissing", "uploadAssets", "uploadToken",
            "uploadAssets", "upsertHashes", "createDeployment",
        ])
        #expect(api.uploadJWTs == ["jwt", "jwt-2"])
        #expect(slept.withLock { $0 }.isEmpty)
    }

    @Test func unauthorizedCodeAlsoRefreshesJWT() async throws {
        let api = StubDirectUploadAPI()
        api.uploadFailures = [.api(status: 403, message: "unauthorized", code: 8_000_013)]
        let (files, root) = try scanned([(name: "a.html", data: Data("x".utf8))])
        defer { try? FileManager.default.removeItem(at: root) }
        let (retry, slept) = recordingRetry()
        _ = try await DirectUploadRun(api: api, retry: retry).run(
            files: files, target: previewTarget()
        ) { _ in }
        #expect(api.uploadJWTs == ["jwt", "jwt-2"])
        #expect(slept.withLock { $0 }.isEmpty)
    }

    @Test func secondUnauthorizedAfterRefreshFails() async throws {
        let api = StubDirectUploadAPI()
        api.uploadFailures = [.tokenInvalid, .tokenInvalid]
        let (files, root) = try scanned([(name: "a.html", data: Data("x".utf8))])
        defer { try? FileManager.default.removeItem(at: root) }
        let (retry, slept) = recordingRetry()
        await #expect(throws: CloudflareError.tokenInvalid) {
            try await DirectUploadRun(api: api, retry: retry).run(
                files: files, target: previewTarget()
            ) { _ in }
        }
        #expect(api.calls.filter { $0 == "uploadToken" }.count == 2)
        #expect(!api.calls.contains("createDeployment"))
        #expect(slept.withLock { $0 }.isEmpty)
    }

    @Test func cancelDuringBackoffStopsBeforeSubmit() async throws {
        let api = StubDirectUploadAPI()
        api.uploadFailures = [.offline]
        let (files, root) = try scanned([(name: "a.html", data: Data("x".utf8))])
        defer { try? FileManager.default.removeItem(at: root) }
        let retry = DirectUploadRun.Retry(sleep: { _ in try await Task.sleep(for: .seconds(10)) })
        let task = Task {
            try await DirectUploadRun(api: api, retry: retry).run(
                files: files, target: previewTarget()
            ) { _ in }
        }
        for _ in 0..<500 where api.calls.filter({ $0 == "uploadAssets" }).isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!api.calls.contains("createDeployment"))
    }

    @Test func retryDecisionTable() {
        #expect(DirectUploadRun.retryDecision(for: CloudflareError.offline) == .retry)
        #expect(DirectUploadRun.retryDecision(for: CloudflareError.rateLimited(retryAfterSeconds: nil)) == .retry)
        #expect(DirectUploadRun.retryDecision(for: CloudflareError.api(status: 502, message: "", code: nil)) == .retry)
        #expect(DirectUploadRun.retryDecision(for: CloudflareError.api(status: 200, message: "", code: nil)) == .retry)
        #expect(DirectUploadRun.retryDecision(for: CloudflareError.tokenInvalid) == .refreshTokenThenRetry)
        #expect(DirectUploadRun.retryDecision(for: CloudflareError.api(status: 403, message: "", code: 8_000_013)) == .refreshTokenThenRetry)
        #expect(DirectUploadRun.retryDecision(for: CloudflareError.api(status: 403, message: "", code: 9109)) == .giveUp)
        #expect(DirectUploadRun.retryDecision(for: CloudflareError.api(status: 400, message: "", code: nil)) == .giveUp)
        #expect(DirectUploadRun.retryDecision(for: CloudflareError.permissionDenied) == .giveUp)
        #expect(DirectUploadRun.retryDecision(for: CancellationError()) == .giveUp)
    }
}

// MARK: - 覆盖补强：draft 错误路径 / 通知文案映射

@MainActor
private func stageDirect(
    _ pages: PagesOperations, urls: [URL], name: String = "site"
) async throws -> UploadStore.Draft {
    try await pages.stage(
        urls: urls, accountID: "00000000000000000000000000000acc",
        project: PagesProject(id: "p", name: name, subdomain: nil,
                              productionBranch: "main", createdOn: nil, canonicalDeployment: nil)
    )
}

/// 可放行的扫描替身：先做完真实扫描，置位 `entered`，然后停在「扫描已完成、结果尚未交回」的时刻，直到 `release()`。
/// 返回一个真实存在的临时目录作为 tempRoot（用来验证过期结果的解压目录会被清掉）。
/// 真实扫描必须在阻塞**之前**做：被取代的任务已被取消，取消之后再调 `SiteCollector.scan` 会直接抛 CancellationError，
/// 那样测到的是「扫描被取消」，而不是「扫描成功但结果过期」。
private final class GatedScan: @unchecked Sendable {
    private let gate = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var enteredFlag = false
    let tempRoot: URL

    init() {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("flarebar-gated-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    var entered: Bool { lock.withLock { enteredFlag } }
    func release() { gate.signal() }

    func scan(_ urls: [URL]) throws -> (files: [SiteCollector.ScannedFile], tempRoots: [URL]) {
        let (files, _) = try SiteCollector.scan(urls: urls)
        lock.withLock { enteredFlag = true }
        gate.wait()
        return (files, [tempRoot])
    }
}

/// 主线程不让出地忙等（最多 5s）：扫描若被排到主线程上，这里永远等不到。
@MainActor
private func spinUntil(_ condition: () -> Bool) -> Bool {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition(), ContinuousClock.now < deadline {}
    return condition()
}

private func makeSiteDirectory(_ fileCount: Int = 1) throws -> URL {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("flarebar-stage-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    for i in 0..<fileCount {
        try Data("x\(i)".utf8).write(to: root.appendingPathComponent("f\(i).html"))
    }
    return root
}

@MainActor
@Suite
struct UploadStoreEdgeTests {
    @Test func stageSurfacesScanError() async throws {
        let ops = try await makeOps()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("flarebar-fn-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("functions"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: root.appendingPathComponent("functions/api.js"))
        defer { try? FileManager.default.removeItem(at: root) }
        await #expect(throws: PagesOperationError.self) {
            _ = try await stageDirect(ops.pages, urls: [root])
        }
        #expect(ops.uploads.draft == nil)
        #expect(ops.uploads.draftError == UploadStore.describe(SiteCollectorError.functionsDirectory))
        #expect(
            UploadPresentation.state(uploads: ops.uploads, selectedProjectName: "site")
                == .dropZone(
                    projectName: "site",
                    draftError: UploadStore.describe(SiteCollectorError.functionsDirectory)
                )
        )
        // 错误态重拖合法目录可恢复
        let good = FileManager.default.temporaryDirectory
            .appendingPathComponent("flarebar-ok-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: good, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: good.appendingPathComponent("index.html"))
        defer { try? FileManager.default.removeItem(at: good) }
        _ = try await stageDirect(ops.pages, urls: [good])
        #expect(ops.uploads.draft != nil)
        #expect(ops.uploads.draftError == nil)
        ops.uploads.clearDraft()
    }

    @Test func errorDescriptionMapping() {
        #expect(ErrorPresentation.action(CloudflareError.tokenInvalid).contains("token"))
        #expect(ErrorPresentation.action(CloudflareError.rateLimited(retryAfterSeconds: nil)).contains("Rate-limited"))
        #expect(ErrorPresentation.action(CloudflareError.offline).contains("network"))
        #expect(ErrorPresentation.action(CloudflareError.api(status: 500, message: "boom", code: nil)).contains("boom"))
        struct Boom: Error {}
        #expect(ErrorPresentation.action(Boom()) == "An unknown error occurred; try again later.")
        #expect(!ErrorPresentation.action(Boom()).contains("Boom"))
    }

    @Test func dismissKeepsPendingDraftTempExtraction() async throws {
        // 回归：终态横幅显示时拖入 zip → 新 draft 在 banner 后；关横幅（dismiss）
        // 不得删新 draft 的解压目录，否则 collect 读不到文件
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("flarebar-dismiss-\(UUID().uuidString)", isDirectory: true)
        let site = root.appendingPathComponent("site", isDirectory: true)
        try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
        try Data("<html>d</html>".utf8).write(to: site.appendingPathComponent("index.html"))
        let zip = root.appendingPathComponent("bundle.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--keepParent", site.path, zip.path]
        try process.run(); process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        defer { try? FileManager.default.removeItem(at: root) }

        let ops = try await makeOps()
        _ = try await stageDirect(ops.pages, urls: [zip])
        guard let draft = ops.uploads.draft, draft.files.count == 1 else {
            Issue.record("expected zip draft"); return
        }
        ops.uploads.dismiss()  // phase==idle（终态复位后同路径），不该删 draft 的解压目录
        #expect(ops.uploads.draft != nil)
        #expect(FileManager.default.fileExists(atPath: draft.files[0].sourceURL.path))
        // collect 在 dismiss 后仍能读到真实内容
        let assets = try SiteCollector.collect(scanned: ops.uploads.draft!.files)
        #expect(try SiteCollector.load(assets[0]).data == Data("<html>d</html>".utf8))
        ops.uploads.clearDraft()
    }

    @Test func ledgerFailureCleansDraftZipExtraction() async throws {
        // 回归：草稿解压目录在「缺 token / 项目没了」的失败路径上不能成为无主目录
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("flarebar-leak-\(UUID().uuidString)", isDirectory: true)
        let site = root.appendingPathComponent("site", isDirectory: true)
        try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
        try Data("<html>l</html>".utf8).write(to: site.appendingPathComponent("index.html"))
        let zip = root.appendingPathComponent("bundle.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--keepParent", site.path, zip.path]
        try process.run(); process.waitUntilExit()
        defer { try? FileManager.default.removeItem(at: root) }

        let ops = try await makeOps()
        let draft = try await stageDirect(ops.pages, urls: [zip])
        let extracted = try #require(draft.files.first?.sourceURL)
        #expect(FileManager.default.fileExists(atPath: extracted.path))
        // 账本里没有该项目 → resolveLedger 抛 projectNotFound
        await #expect(throws: PagesOperationError.projectNotFound.withLanded(true)) {
            try await ops.pages.deploy(draft: draft, intent: .branch("preview"), confirmed: false)
        }
        #expect(!FileManager.default.fileExists(atPath: extracted.path))
        #expect(ops.uploads.isActive == false)
    }

    @Test func productionGateUsesLedgerBranchNotDraftSnapshot() async throws {
        // 拖入后控制台把生产分支改成 release：未确认推 release 仍须拦截（#8/#17）
        let ops = try await makeOps()
        let draft = try await makeDraft(ops, productionBranch: "main")
        ops.projects.replace(accountID: "00000000000000000000000000000acc", projects: [
            PagesProject(id: "p", name: "site", subdomain: nil,
                         productionBranch: "release", createdOn: nil, canonicalDeployment: nil)
        ])
        await #expect(throws: PagesOperationError.confirmationRequired) {
            try await ops.pages.deploy(draft: draft, intent: .branch("release"), confirmed: false)
        }
        #expect(ops.api.upload.calls.isEmpty)
        ops.uploads.clearDraft()
    }

    @Test func cancelBeforeAttachCancelsBoundTask() async throws {
        let uploads = UploadStore()
        let slot = try #require(uploads.begin(projectName: "site", tempRoots: []))
        uploads.cancel()
        let task = Task<Int, any Error> {
            try await Task.sleep(for: .seconds(10))
            return 1
        }
        slot.attach(task)
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(uploads.isActive)
        slot.finish(
            result: .success(nil),
            project: ProjectReference(accountID: "acc", projectID: "p"),
            productionBeforeUpload: nil
        )
        #expect(uploads.phase == .canceled)
    }

    @Test func abortBeforeAttachCleansTempRootsAndStaleAttachCancels() async throws {
        let uploads = UploadStore()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("flarebar-slot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let marker = root.appendingPathComponent("keep")
        try Data("x".utf8).write(to: marker)

        let first = try #require(uploads.begin(projectName: "a", tempRoots: [root]))
        first.abort(message: "stop")
        #expect(uploads.phase == .failed("stop"))
        #expect(!FileManager.default.fileExists(atPath: marker.path))

        let second = try #require(uploads.begin(projectName: "b", tempRoots: []))
        let task = Task<Int, any Error> {
            try await Task.sleep(for: .seconds(10))
            return 1
        }
        first.attach(task)
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        first.apply(.submitting)
        #expect(uploads.phase == .preparing)
        #expect(uploads.activeProjectName == "b")
        second.abort(message: "cleanup")
    }

    @Test func stageScansOffTheMainActor() async throws {
        let ops = try await makeOps()
        let gated = GatedScan()
        let root = try makeSiteDirectory()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: gated.tempRoot)
            ops.uploads.clearDraft()
        }
        ops.pages.scanSite = { try gated.scan($0) }
        let project = PagesProject(
            id: "p", name: "site", subdomain: nil, productionBranch: "main",
            createdOn: nil, canonicalDeployment: nil
        )
        let accountID = "00000000000000000000000000000acc"
        let task = Task { @MainActor in
            try await ops.pages.stage(urls: [root], accountID: accountID, project: project)
        }
        let waitForStaging = ContinuousClock.now + .seconds(5)
        while ops.uploads.stagingProjectName == nil, ContinuousClock.now < waitForStaging {
            await Task.yield()
        }
        #expect(spinUntil { gated.entered })
        #expect(
            UploadPresentation.state(uploads: ops.uploads, selectedProjectName: "site")
                == .scanning(projectName: "site")
        )
        gated.release()
        _ = try await task.value
        #expect(ops.uploads.stagingProjectName == nil)
        #expect(ops.uploads.draft != nil)
    }

    @Test func secondDropSupersedesRunningScan() async throws {
        let ops = try await makeOps()
        let gated = GatedScan()
        let firstRoot = try makeSiteDirectory(1)
        let secondRoot = try makeSiteDirectory(3)
        defer {
            try? FileManager.default.removeItem(at: firstRoot)
            try? FileManager.default.removeItem(at: secondRoot)
            try? FileManager.default.removeItem(at: gated.tempRoot)
            ops.uploads.clearDraft()
        }
        ops.pages.scanSite = { try gated.scan($0) }
        let project = PagesProject(
            id: "p", name: "site", subdomain: nil, productionBranch: "main",
            createdOn: nil, canonicalDeployment: nil
        )
        let accountID = "00000000000000000000000000000acc"
        let first = Task { @MainActor in
            try await ops.pages.stage(urls: [firstRoot], accountID: accountID, project: project)
        }
        let waitForEntered = ContinuousClock.now + .seconds(5)
        while !gated.entered, ContinuousClock.now < waitForEntered {
            await Task.yield()
        }
        ops.pages.scanSite = { try SiteCollector.scan(urls: $0) }
        let second = try await ops.pages.stage(urls: [secondRoot], accountID: accountID, project: project)
        gated.release()
        #expect(second.files.count == 3)
        #expect(ops.uploads.draft?.files.count == 3)
        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(FileManager.default.fileExists(atPath: gated.tempRoot.path) == false)
        #expect(ops.uploads.draft?.files.count == 3)
    }

    @Test func leavingProjectDiscardsRunningScan() async throws {
        let ops = try await makeOps()
        let gated = GatedScan()
        let root = try makeSiteDirectory()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: gated.tempRoot)
        }
        ops.pages.scanSite = { try gated.scan($0) }
        let project = PagesProject(
            id: "p", name: "site", subdomain: nil, productionBranch: "main",
            createdOn: nil, canonicalDeployment: nil
        )
        let accountID = "00000000000000000000000000000acc"
        let task = Task { @MainActor in
            try await ops.pages.stage(urls: [root], accountID: accountID, project: project)
        }
        let waitForEntered = ContinuousClock.now + .seconds(5)
        while !gated.entered, ContinuousClock.now < waitForEntered {
            await Task.yield()
        }
        ops.uploads.clearDraft()
        gated.release()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(ops.uploads.draft == nil)
        #expect(ops.uploads.draftError == nil)
        #expect(ops.uploads.stagingProjectName == nil)
        #expect(FileManager.default.fileExists(atPath: gated.tempRoot.path) == false)
    }

    @Test func scanFailureClearsScanningState() async throws {
        let ops = try await makeOps()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("flarebar-fn-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("functions"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: root.appendingPathComponent("functions/api.js"))
        defer {
            try? FileManager.default.removeItem(at: root)
            ops.uploads.clearDraft()
        }
        let project = PagesProject(
            id: "p", name: "site", subdomain: nil, productionBranch: "main",
            createdOn: nil, canonicalDeployment: nil
        )
        await #expect(throws: PagesOperationError.self) {
            _ = try await ops.pages.stage(
                urls: [root], accountID: "00000000000000000000000000000acc", project: project
            )
        }
        #expect(ops.uploads.stagingProjectName == nil)
        #expect(ops.uploads.draftError != nil)
    }

}
