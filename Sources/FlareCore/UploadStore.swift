import Foundation
import Observation
import FlareWidgetShared

/// 分块上传进度（桶粒度——服务端按桶确认，逐文件进度是假精度）。
public struct UploadProgress: Sendable, Equatable {
    public var uploadedBytes: Int64
    public var totalBytes: Int64
    public var completedBuckets: Int
    public var totalBuckets: Int

    public init(uploadedBytes: Int64 = 0, totalBytes: Int64 = 0, completedBuckets: Int = 0, totalBuckets: Int = 0) {
        self.uploadedBytes = uploadedBytes
        self.totalBytes = totalBytes
        self.completedBuckets = completedBuckets
        self.totalBuckets = totalBuckets
    }

    public var fraction: Double {
        guard totalBytes > 0 else {
            // 全 0 字节站点按桶完成度算，避免桶已传完进度条仍空着
            return totalBuckets > 0 && completedBuckets >= totalBuckets ? 1 : 0
        }
        return min(1, Double(uploadedBytes) / Double(totalBytes))
    }
}

// MARK: - 上传状态机（详情面板拖放区数据源）

/// 一次占用的上传会话：临时目录与取消钮挂在槽上；执行本身在 `DirectUploadRun`。
@MainActor
struct UploadSlot {
    fileprivate let generation: UInt64
    fileprivate unowned let store: UploadStore

    /// 把执行 Task 接到取消钮：`UploadStore.cancel()` 取消这次 `DirectUploadRun`。
    func attach<Success: Sendable>(_ task: Task<Success, any Error>) {
        store.attach(task, generation: generation)
    }

    func apply(_ event: UploadEvent) {
        store.apply(event, generation: generation)
    }

    func abort(message: String) {
        store.abort(message: message, generation: generation)
    }

    func finish(
        result: Result<Deployment?, Error>,
        project: ProjectReference,
        productionBeforeUpload: Deployment?
    ) {
        store.finish(
            result: result, project: project, productionBeforeUpload: productionBeforeUpload,
            generation: generation
        )
    }
}

/// 直传的可观察状态仓。编排（stage / deploy 的阶段机）在 `PagesOperations`；
/// 执行（collect / 分桶 / 协议）在 `DirectUploadRun`。
/// 这里只持有 phase / progress / draft 与槽的取消、临时目录清理。
/// 上传区阶段优先级与用户可见文案由 `UploadPresentation` 投影，不在本类型里拼。
@MainActor
@Observable
public final class UploadStore {
    public enum Phase: Equatable, Sendable {
        case idle
        case preparing          // 扫描/解压/哈希
        case uploading
        case submitting
        case succeeded(deploymentID: String, url: String?)
        case canceled
        case failed(String)
    }

    /// 拖入暂存后的待确认配置（sheet 数据源）。
    /// 一次扫描的产物 + 解压目录都在这里：deploy 消费（目录转归上传清理）或 clearDraft 弃置。
    public struct Draft: Sendable, Hashable {
        public let accountID: String
        public let projectID: String
        public let projectName: String
        public let productionBranch: String?
        public let files: [SiteCollector.ScannedFile]
        /// 本次扫描的解压产物；Deploy 后转归 UploadStore 的清理集。
        let tempRoots: [URL]
        /// 默认 Preview：环境意图 `.preview` 走避开生产名规则。
        public var defaultBranch: String {
            DeployTarget.resolve(intent: .environment(.preview), productionBranch: productionBranch).branch
        }
        /// 达 80% 限额的松手前警告（不阻断）。
        public var limitWarnings: [SiteLimitWarning] { SiteLimits.warnings(in: files) }
    }

    public struct Completion: Sendable {
        public var phase: Phase
        public var project: ProjectReference
        public var deployment: Deployment?
        public var productionBeforeUpload: Deployment?
        /// 本次上传的目标项目名（通知副标题用）。
        public var projectName: String?

        public init(
            phase: Phase,
            project: ProjectReference,
            deployment: Deployment?,
            productionBeforeUpload: Deployment?,
            projectName: String? = nil
        ) {
            self.phase = phase
            self.project = project
            self.deployment = deployment
            self.productionBeforeUpload = productionBeforeUpload
            self.projectName = projectName
        }
    }

    public private(set) var phase: Phase = .idle
    public private(set) var progress = UploadProgress()
    public private(set) var draft: Draft?
    public private(set) var draftError: String?
    /// 本次上传的目标项目名（进度区标题；不取 selectedProject——切项目/关面板时它是别人的）。
    public private(set) var activeProjectName: String?
    /// 正在后台扫描（zip 解压 / 目录遍历）的拖入所属项目名；nil = 没有在扫。拖放区据此显示「正在扫描…」。
    public private(set) var stagingProjectName: String?

    /// 上传结束/失败后的回调（AppModel 注入：发系统通知 + 刷新部署列表）。
    public var onFinish: ((Completion) -> Void)?

    private var cancelInFlight: (() -> Void)?
    /// begin 已占用、执行 Task 尚未 attach 时点了取消。
    private var pendingCancel = false
    /// 活跃上传（或其收尾前）的解压目录：finish / abort 清理。
    private var tempRoots: [URL] = []
    private var generation: UInt64 = 0
    /// 暂存代际：每次开始扫描、以及扫描被取代（新拖入 / clearDraft / 开始上传）时递增；过期扫描的结果不落地。
    private var stagingGeneration: UInt64 = 0
    private var cancelStaging: (() -> Void)?

    /// 一次暂存的令牌：扫描结束回到 MainActor 时凭它判断这次暂存是否仍然有效。
    struct StagingTicket {
        fileprivate let generation: UInt64
    }

    public init() {}

    public var isActive: Bool {
        switch phase {
        case .preparing, .uploading, .submitting: return true
        default: return false
        }
    }

    /// 弃置待确认草稿（含其解压目录）。仅限非活跃期调用（配置 sheet 的取消按钮、会话离开项目）。
    /// 不动 `phase`：终态横幅由 `dismiss` 收起；进行中时 no-op，避免关面板取消上传。
    public func clearDraft() {
        guard !isActive else { return }
        supersedeStaging()
        if let draft { removeRoots(draft.tempRoots) }
        draft = nil
        draftError = nil
        cleanupTempRoots()
    }

    public func cancel() {
        cancelInFlight?()
    }

    /// 终态 → idle（用户关掉完成/失败横幅，或会话 `close` / 换项目）。
    /// 进行中 no-op。不动待确认 draft 的解压目录——横幅之下可能压着新 draft，删了会让它的 sourceURL 全部失效。
    public func dismiss() {
        guard !isActive else { return }
        phase = .idle
        activeProjectName = nil
    }

    // MARK: - 以下由唯一编排者 PagesOperations 驱动（同模块内可见）

    /// 新暂存前复位：旧 draft / 终态残留的临时目录清理 + 终态横幅复位（新拖放即新会话）。
    /// 同时取代仍在进行的上一次扫描，并登记本次扫描（`cancel` 用来中止后台扫描任务）。
    func beginStaging(projectName: String, cancel: @escaping () -> Void) -> StagingTicket {
        if draft != nil || draftError != nil {
            clearDraft()          // 旧 draft 的解压目录先清
        } else {
            cleanupTempRoots()    // 终态残留同样清
        }
        supersedeStaging()
        phase = .idle
        stagingProjectName = projectName
        cancelStaging = cancel
        return StagingTicket(generation: stagingGeneration)
    }

    /// 这次暂存是否仍然有效（没有被新拖入 / clearDraft / 开始上传取代）。
    func isCurrent(_ ticket: StagingTicket) -> Bool {
        ticket.generation == stagingGeneration
    }

    /// 作废进行中的扫描：递增代际、取消后台任务、收起「正在扫描」。没有扫描在进行时只递增代际，无害。
    private func supersedeStaging() {
        stagingGeneration += 1
        cancelStaging?()
        cancelStaging = nil
        stagingProjectName = nil
    }

    /// 扫描已结算（成功 / 失败 / 被取消）：收起「正在扫描」。不递增代际。
    private func endStaging() {
        cancelStaging = nil
        stagingProjectName = nil
    }

    func setDraft(_ newDraft: Draft) {
        endStaging()
        draft = newDraft
    }

    /// 扫描失败的呈现（拖放区红字），不进入上传流程。
    func failDraft(_ message: String) {
        endStaging()
        draft = nil
        draftError = message
    }

    /// 扫描被取消且没有新的暂存接手：只收起「正在扫描」，不写错误。
    func abandonStaging(_ ticket: StagingTicket) {
        guard isCurrent(ticket) else { return }
        endStaging()
    }

    /// 占用上传槽并接管解压目录。随后由 slot.finish / abort 统一清理。
    func begin(projectName: String, tempRoots: [URL]) -> UploadSlot? {
        guard !isActive else { return nil }
        supersedeStaging()
        generation += 1
        draft = nil
        draftError = nil
        activeProjectName = projectName
        phase = .preparing
        progress = UploadProgress()
        pendingCancel = false
        cancelInFlight = { [weak self] in self?.pendingCancel = true }
        cleanupTempRoots()
        self.tempRoots.append(contentsOf: tempRoots)
        return UploadSlot(generation: generation, store: self)
    }

    fileprivate func attach<Success: Sendable>(_ task: Task<Success, any Error>, generation: UInt64) {
        guard generation == self.generation, isActive else {
            task.cancel()
            return
        }
        let shouldCancel = pendingCancel
        pendingCancel = false
        cancelInFlight = { task.cancel() }
        if shouldCancel { task.cancel() }
    }

    fileprivate func apply(_ event: UploadEvent, generation: UInt64) {
        guard generation == self.generation, isActive else { return }
        switch event {
        case .collecting:
            phase = .preparing
        case .progress(let snapshot):
            // 并发桶完成回调可能乱序到达主线程：只接受单调进度（桶数优先，同桶再比字节）
            guard snapshot.completedBuckets > progress.completedBuckets
                || (snapshot.completedBuckets == progress.completedBuckets
                    && snapshot.uploadedBytes >= progress.uploadedBytes) else { return }
            phase = .uploading
            progress = snapshot
        case .submitting:
            phase = .submitting
        }
    }

    fileprivate func abort(message: String, generation: UInt64) {
        guard generation == self.generation, isActive else { return }
        cancelInFlight?()
        cancelInFlight = nil
        pendingCancel = false
        cleanupTempRoots()
        phase = .failed(message)
    }

    fileprivate func finish(
        result: Result<Deployment?, Error>,
        project: ProjectReference,
        productionBeforeUpload: Deployment?,
        generation: UInt64
    ) {
        guard generation == self.generation else { return }
        cancelInFlight = nil
        pendingCancel = false
        cleanupTempRoots()
        let deployment: Deployment?
        switch result {
        case .success(.some(let value)):
            // abort 可能已写入失败横幅（部署中断）：终态一旦落定不再覆盖
            if isActive { phase = .succeeded(deploymentID: value.id, url: value.url) }
            deployment = value
        case .success(.none):
            if isActive { phase = .canceled }
            deployment = nil
        case .failure(let error):
            if isActive { phase = .failed(ErrorPresentation.action(error)) }
            deployment = nil
        }
        onFinish?(Completion(
            phase: phase,
            project: project,
            deployment: deployment,
            productionBeforeUpload: productionBeforeUpload,
            projectName: activeProjectName
        ))
    }

    private func cleanupTempRoots() {
        removeRoots(tempRoots)
        tempRoots = []
    }

    private func removeRoots(_ roots: [URL]) {
        for root in roots {
            try? FileManager.default.removeItem(at: root)
        }
    }

    nonisolated static func describe(_ error: SiteCollectorError) -> String {
        switch error {
        case .functionsDirectory:
            return String(localized: "The directory contains functions/ — direct upload does not build Functions; deploy with wrangler instead.", bundle: .module)
        case .fileTooLarge(let path, let size):
            return String(
                localized: "File exceeds the 25 MiB limit: \(path) (\(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)))",
                bundle: .module
            )
        case .tooManyFiles(let count):
            return String(localized: "Too many files (limit is 20,000; \(count) now).", bundle: .module)
        case .pathTooLong(let path):
            return String(localized: "Path too long (>512 characters): \(path)", bundle: .module)
        case .pathConflict(let path):
            return String(localized: "Path conflict inside the dropped content: \(path)", bundle: .module)
        case .zipFailed(let message):
            return String(localized: "Unzipping failed: \(message)", bundle: .module)
        case .readFailed(let path):
            return String(localized: "Could not read the file (it may have been moved or deleted): \(path)", bundle: .module)
        case .changedDuringUpload(let path):
            return String(localized: "The file changed while it was being uploaded; drop the folder again: \(path)", bundle: .module)
        case .emptySite:
            return String(localized: "The dropped content is empty (no files to upload).", bundle: .module)
        case .unsupportedFileType(let path):
            return String(
                localized: "FlareBar cannot upload \(path): it is not a regular file (named pipe, socket or device). Remove it from the dropped content and try again.",
                bundle: .module
            )
        }
    }
}
