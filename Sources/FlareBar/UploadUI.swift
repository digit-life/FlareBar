import SwiftUI
import FlareCore

// MARK: - 详情面板直传区：拖放 / 配置 / 进度 / 终态

struct UploadSection: View {
    let model: AppModel
    /// 整面板 dropDestination 的高亮状态（拖放悬停时点亮虚线框）。
    var isTargeted: Bool = false

    var body: some View {
        // 必须在 body 求值：Observation 只跟踪 body 访问的 uploads / selectedProject。
        // 进度区拿的是快照；phase/progress 变化靠这次读取让本视图失效后再投影。
        let presentation = UploadPresentation.state(
            uploads: model.uploads,
            selectedProjectName: model.deployments.selectedProject?.name
        )
        switch presentation {
        case .progress(let projectName, let stage, let progress):
            UploadProgressSection(
                projectName: projectName,
                stage: stage,
                progress: progress,
                onCancel: { model.cancelUpload() }
            )
        case .finished(let outcome):
            UploadResultSection(outcome: outcome, onDismiss: { model.uploads.dismiss() })
        case .config(let draft):
            UploadConfigSection(model: model, draft: draft).id(draft)  // 每次 draft 重建状态
        case .scanning:
            ScanningView(onCancel: { model.uploads.clearDraft() })
        case .dropZone(let projectName, let draftError):
            DropZoneView(
                prompt: UploadPresentation.dropZonePrompt(projectName: projectName),
                draftError: draftError,
                isTargeted: isTargeted,
                onPick: { model.pickAssetsForUpload() }
            )
        }
    }
}

/// 虚线拖放区：文件夹 / 文件 / zip 均可（zip 客户端解压，Phase 0 §5.4）。
struct DropZoneView: View {
    let prompt: String
    let draftError: String?
    /// 状态由持有 dropDestination 的父视图传入。
    var isTargeted = false
    var onPick: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(action: { onPick?() }) {
                Label(prompt, systemImage: "arrow.down.doc")
                .font(.callout)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 12)
                .padding(.vertical, 14)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(isTargeted
                              ? AnyShapeStyle(Color.accentColor.opacity(0.12))
                              : AnyShapeStyle(.quaternary.opacity(0.4)))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(
                            isTargeted ? Color.accentColor : Color.secondary.opacity(0.4),
                            style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])
                        )
                )
            }
            .buttonStyle(.plain)
            if let draftError {
                Text(draftError).font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// 扫描中：占住拖放区的位置（同样的内边距与底色），避免扫描结束时布局跳动；提供取消入口中止扫描。
struct ScanningView: View {
    var onCancel: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            ProgressView()
                .controlSize(.small)
            Text(UploadPresentation.scanningTitle)
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Cancel") { onCancel() }
                .buttonStyle(.link)
                .font(.callout)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(.quaternary.opacity(0.4))
        )
    }
}

/// 待确认配置：默认 Preview branch；branch 撞生产分支 → 红字警示 + 二次确认。
struct UploadConfigSection: View {
    let model: AppModel
    let draft: UploadStore.Draft
    @State private var branch = ""
    @State private var confirmProduction = false

    private var target: DeployTarget {
        DeployTarget.resolve(intent: .branch(branch), productionBranch: draft.productionBranch)
    }

    private var isProduction: Bool { target.requiresConfirmation }

    private var productionName: String {
        DeployTarget.effectiveProductionBranch(draft.productionBranch)
    }

    private var totalSize: String {
        ByteCountFormatter.string(
            fromByteCount: draft.files.reduce(0) { $0 + $1.size }, countStyle: .file
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(UploadPresentation.configHeading(projectName: draft.projectName))
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(draft.files.count) files · \(totalSize)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text("Branch").font(.caption).foregroundStyle(.secondary)
                TextField("branch", text: $branch)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
            }
            if isProduction {
                Text("⚠ Branch matches the production branch (\(productionName)) — this deploys straight to production")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            ForEach(Array(draft.limitWarnings.enumerated()), id: \.offset) { _, warning in
                Text("⚠ \(warning.message)")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Cancel") { model.uploads.clearDraft() }
                    .buttonStyle(.link)
                Spacer()
                Button(isProduction ? "Deploy to production…" : "Start deployment") {
                    if isProduction { confirmProduction = true } else { model.startUpload(branch: branch, confirmed: false) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(branch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(.quaternary.opacity(0.4))
        )
        .onAppear { branch = draft.defaultBranch }
        .confirmationDialog(
            "Deploy to production?",
            isPresented: $confirmProduction, titleVisibility: .visible
        ) {
            Button("Deploy to production", role: .destructive) { model.startUpload(branch: branch, confirmed: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The \(target.branch) branch of \"\(draft.projectName)\" is the production branch (\(productionName)); the deployment goes live immediately. Consider verifying on Preview first.")
        }
    }
}

/// 进度区。哪种进度条、说明行写什么由 `UploadPresentation` 决定：
/// 准备阶段与单桶上传是不确定进度条；多桶上传按桶推进；提交阶段读数已满、不可取消。
struct UploadProgressSection: View {
    let projectName: String
    let stage: UploadPresentation.Stage
    let progress: UploadProgress
    var onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(UploadPresentation.progressHeading(projectName: projectName))
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if stage.allowsCancel {
                    Button("Cancel") { onCancel() }.buttonStyle(.link)
                }
            }
            if UploadPresentation.showsDeterminateBar(stage: stage, progress: progress) {
                ProgressView(value: progress.fraction)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
            }
            Text(UploadPresentation.progressCaption(stage: stage, progress: progress))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(.quaternary.opacity(0.4))
        )
    }
}

/// 终态横幅：成功带链接，失败带原因，均可关回拖放区。
struct UploadResultSection: View {
    let outcome: UploadPresentation.Outcome
    var onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch outcome {
            case .succeeded(_, let url):
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    if let url, let link = URL(string: url) {
                        Link(outcome.headline, destination: link).font(.callout)
                    } else {
                        Text(outcome.headline).font(.callout)
                    }
                    Spacer()
                    Button("Close") { onDismiss() }.buttonStyle(.link)
                }
            case .failed:
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                    Text(outcome.headline)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Close") { onDismiss() }.buttonStyle(.link)
                }
            case .canceled:
                HStack {
                    Text(outcome.headline).font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Close") { onDismiss() }.buttonStyle(.link)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(.quaternary.opacity(0.4))
        )
    }
}
