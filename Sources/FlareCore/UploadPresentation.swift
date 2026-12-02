import Foundation

/// 详情上传区呈现：阶段优先级与用户可见文案的纯投影。
/// Store 仍是 phase / draft / progress 的权威；视图只做 State → View，不拼优先级、不写阶段句。
public enum UploadPresentation {
    /// 进行中三阶段。文案与「提交中不可取消」都挂在这里，避免 Progress 区再 switch phase。
    /// 与 `UploadStore.Phase` 的 preparing / uploading / submitting 一一对应（穷尽 switch 保证 Phase 增删时编译报错）。
    /// 准备 / 提交阶段的说明行就是阶段句；上传阶段显示字节与分块（见 `progressCaption(stage:progress:)`）。
    public enum Stage: Equatable, Sendable {
        case preparing
        case uploading
        case submitting

        public var title: String {
            switch self {
            case .preparing: return String(localized: "Preparing (hashing / diffing)…", bundle: .module)
            case .submitting: return String(localized: "Submitting deployment…", bundle: .module)
            case .uploading: return String(localized: "Uploading", bundle: .module)
            }
        }

        /// 提交部署期间取消按钮隐藏（与既有 Progress 区一致）。
        public var allowsCancel: Bool { self != .submitting }
    }

    public enum Outcome: Equatable, Sendable {
        case succeeded(deploymentID: String, url: String?)
        case failed(String)
        case canceled

        public var headline: String {
            switch self {
            case .succeeded: return String(localized: "Deployment finished", bundle: .module)
            case .failed(let message): return String(localized: "Deployment failed: \(message)", bundle: .module)
            case .canceled: return String(localized: "Upload canceled", bundle: .module)
            }
        }
    }

    public enum State: Equatable, Sendable {
        case dropZone(projectName: String, draftError: String?)
        /// 拖入的内容正在后台扫描（zip 解压 / 目录遍历）。
        case scanning(projectName: String)
        case config(UploadStore.Draft)
        case progress(projectName: String, stage: Stage, progress: UploadProgress)
        case finished(Outcome)
    }

    /// 值投影：不读 Store，便于穷举优先级。字段语义与 `UploadStore` 对应。
    /// 单一穷尽 switch：active → finished → scanning → draft → dropZone，避免进行中阶段漏映射时掉进 draft。
    public static func state(
        phase: UploadStore.Phase,
        progress: UploadProgress,
        draft: UploadStore.Draft?,
        draftError: String?,
        activeProjectName: String?,
        stagingProjectName: String? = nil,
        selectedProjectName: String?
    ) -> State {
        switch phase {
        case .preparing:
            return .progress(
                projectName: activeProjectName ?? "",
                stage: .preparing,
                progress: progress
            )
        case .uploading:
            return .progress(
                projectName: activeProjectName ?? "",
                stage: .uploading,
                progress: progress
            )
        case .submitting:
            return .progress(
                projectName: activeProjectName ?? "",
                stage: .submitting,
                progress: progress
            )
        case .succeeded(let id, let url):
            return .finished(.succeeded(deploymentID: id, url: url))
        case .failed(let message):
            return .finished(.failed(message))
        case .canceled:
            return .finished(.canceled)
        case .idle:
            if let stagingProjectName {
                return .scanning(projectName: stagingProjectName)
            }
            if let draft {
                return .config(draft)
            }
            return .dropZone(projectName: selectedProjectName ?? "", draftError: draftError)
        }
    }

    @MainActor
    public static func state(
        uploads: UploadStore,
        selectedProjectName: String?
    ) -> State {
        state(
            phase: uploads.phase,
            progress: uploads.progress,
            draft: uploads.draft,
            draftError: uploads.draftError,
            activeProjectName: uploads.activeProjectName,
            stagingProjectName: uploads.stagingProjectName,
            selectedProjectName: selectedProjectName
        )
    }

    public static var scanningTitle: String {
        String(localized: "Scanning the dropped files…", bundle: .module)
    }

    public static func dropZonePrompt(projectName: String) -> String {
        projectName.isEmpty
            ? String(localized: "Drop or click to choose a folder / files / zip", bundle: .module)
            : String(localized: "Drop or click to choose a folder / files / zip to deploy to \(projectName)", bundle: .module)
    }

    public static func progressHeading(projectName: String) -> String {
        String(localized: "Upload \(projectName)", bundle: .module)
    }

    /// 上传进行中退出应用的确认文案。
    public struct QuitWarning: Equatable, Sendable {
        public var title: String
        public var message: String
        public var stayButton: String
        public var quitButton: String
    }

    /// 有上传在进行（准备 / 上传 / 提交中）时返回确认文案；否则 nil = 可以直接退出。
    @MainActor
    public static func quitWarning(uploads: UploadStore) -> QuitWarning? {
        guard uploads.isActive else { return nil }
        let project = uploads.activeProjectName ?? ""
        return QuitWarning(
            title: String(localized: "An upload is still in progress", bundle: .module),
            message: String(
                localized: "Quitting now interrupts the upload to \(project). You would have to start it again.",
                bundle: .module
            ),
            stayButton: String(localized: "Keep uploading", bundle: .module),
            quitButton: String(localized: "Quit anyway", bundle: .module)
        )
    }

    public static func configHeading(projectName: String) -> String {
        String(localized: "Deploy to \(projectName)", bundle: .module)
    }

    /// 新建项目表单顶部的拖入来源摘要：单项目显示文件/目录/zip 名，多项显示首项与剩余数量。
    public static func dropSourceSummary(urls: [URL]) -> String {
        guard let first = urls.first else { return "" }
        let name = first.lastPathComponent
        guard urls.count > 1 else { return name }
        return String(localized: "\(name) and \(urls.count - 1) more", bundle: .module)
    }

    /// 字节与分块行：单桶（`totalBuckets <= 1`）走不确定进度条，不展示停在 0 的分块计数；
    /// 多桶保持 `.file` 风格字节数与分块进度。
    public static func progressCaption(_ progress: UploadProgress) -> String {
        if progress.totalBuckets <= 1 {
            guard progress.totalBytes > 0 else {
                return String(localized: "Uploading…", bundle: .module)
            }
            let total = byteCount(progress.totalBytes)
            return String(localized: "Uploading \(total)…", bundle: .module)
        }
        let uploaded = byteCount(progress.uploadedBytes)
        let total = byteCount(progress.totalBytes)
        return String(
            localized: "\(uploaded) / \(total) · buckets \(progress.completedBuckets)/\(progress.totalBuckets)",
            bundle: .module
        )
    }

    /// 进度条有没有可信的读数。
    /// - 准备阶段（读盘 + 哈希 + 查缺）还不知道要传多少；
    /// - 上传阶段只有一个桶时，按桶推进的读数只会从起点直接跳到终点；
    /// 这两种情况画不确定进度条。多桶上传与提交阶段（读数已满）画确定进度条。
    public static func showsDeterminateBar(stage: Stage, progress: UploadProgress) -> Bool {
        switch stage {
        case .preparing:
            return false
        case .uploading:
            return progress.totalBuckets > 1 || progress.completedBuckets >= progress.totalBuckets
        case .submitting:
            return true
        }
    }

    /// 进度区的说明行：准备 / 提交阶段是阶段句，上传阶段是字节与分块。
    public static func progressCaption(stage: Stage, progress: UploadProgress) -> String {
        switch stage {
        case .preparing, .submitting:
            return stage.title
        case .uploading:
            return progressCaption(progress)
        }
    }

    /// `.file` 风格的字节数；0 写成数字（`ByteCountFormatter` 默认会把 0 写成 “Zero KB”）。
    private static func byteCount(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: bytes)
    }
}
