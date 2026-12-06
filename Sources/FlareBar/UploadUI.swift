import SwiftUI
import FlareCore

// MARK: - 详情面板直传区：拖放 / 扫描 / 配置 / 进度 / 终态（Artboard 06 全五态）

struct UploadSection: View {
    let model: AppModel
    /// 整面板 dropDestination 的高亮状态（拖放悬停时点亮虚线框）。
    var isTargeted: Bool = false
    /// 项目主子域名（用于生产分支警示文案，回退 `\(projectName).pages.dev`）。
    var subdomain: String? = nil

    var body: some View {
        // 必须在 body 求值：Observation 只跟踪 body 访问的 uploads / selectedProject。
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
            UploadResultSection(
                outcome: outcome,
                onDismiss: { model.uploads.dismiss() },
                onChooseAnother: {
                    model.uploads.dismiss()
                    model.pickAssetsForUpload()
                }
            )
        case .config(let draft):
            UploadConfigSection(
                model: model,
                draft: draft,
                subdomain: subdomain ?? "\(draft.projectName).pages.dev"
            )
            .id(draft)
        case .scanning:
            ScanningView(onCancel: { model.uploads.clearDraft() })
        case .dropZone(let projectName, let draftError):
            DropZoneView(
                projectName: projectName,
                isPreviewTab: model.deployments.selectedEnvironment == .preview,
                draftError: draftError,
                isTargeted: isTargeted,
                onPick: { model.pickAssetsForUpload() }
            )
        }
    }
}

// MARK: - 1. 拖放条（38pt 静息态 + 拖拽悬停展开高亮态）

struct DropZoneView: View {
    let projectName: String
    var isPreviewTab: Bool = false
    let draftError: String?
    var isTargeted = false
    var onPick: (() -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var restingPrompt: String {
        isPreviewTab
            ? String(localized: "Drop folder, files, or .zip for preview")
            : String(localized: "Drop folder, files, or .zip to deploy")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if isTargeted {
                VStack(spacing: 8) {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(TahoeColor.brandEmber, in: Circle())
                    Text(projectName.isEmpty
                         ? String(localized: "Drop to stage deployment")
                         : String(localized: "Drop to stage deployment for \(projectName)"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(TahoeColor.brandEmber)
                        .multilineTextAlignment(.center)
                    Text("Supports static build folders, loose files, or .zip archives")
                        .font(.system(size: 11))
                        .foregroundStyle(TahoeColor.inkSecondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(TahoeColor.brandEmberSoft)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            TahoeColor.brandEmber,
                            style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])
                        )
                )
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(TahoeColor.brandEmber)
                        .frame(width: 22, height: 22)
                        .background(TahoeColor.brandEmberSoft, in: Circle())

                    Text(restingPrompt)
                        .font(.system(size: 12))
                        .foregroundStyle(TahoeColor.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 4)

                    TahoeSecondaryButton(
                        title: String(localized: "Choose…"),
                        tint: TahoeColor.inkPrimary,
                        fill: TahoeColor.surfaceCard,
                        border: TahoeColor.glassCapsuleBorder,
                        height: 24
                    ) {
                        onPick?()
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 36)
                .frame(maxWidth: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(TahoeColor.surfaceCard.opacity(0.75))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(
                            TahoeColor.glassCapsuleBorder,
                            style: StrokeStyle(lineWidth: 1, dash: [5, 3])
                        )
                )
                .contentShape(Rectangle())
                .onTapGesture { onPick?() }
                .help(UploadPresentation.dropZonePrompt(projectName: projectName))
            }

            if let draftError {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(TahoeColor.statusFailed)
                        .padding(.top, 1)
                    Text(draftError)
                        .font(.system(size: 11.5))
                        .foregroundStyle(TahoeColor.statusFailed)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(TahoeColor.statusFailedSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(TahoeColor.statusFailedBorder, lineWidth: 0.75)
                )
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: isTargeted)
    }
}

// MARK: - 2. 扫描中（保持同槽高度 + Cancel 按钮，不编造流式计数）

struct ScanningView: View {
    var onCancel: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(UploadPresentation.scanningTitle)
                .font(.system(size: 12))
                .foregroundStyle(TahoeColor.inkSecondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            TahoeSecondaryButton(
                title: String(localized: "Cancel"),
                tint: TahoeColor.inkPrimary,
                fill: TahoeColor.surfaceCard,
                border: TahoeColor.glassCapsuleBorder,
                height: 24
            ) {
                onCancel()
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .frame(maxWidth: .infinity)
        .flarePlane2Card(cornerRadius: 11)
    }
}

// MARK: - 3. 待确认配置（Preview 蓝标 vs Production 猩红高危警示，绝不展示绿色 LIVE）

struct UploadConfigSection: View {
    let model: AppModel
    let draft: UploadStore.Draft
    let subdomain: String
    @State private var branch = ""
    @State private var confirmProduction = false

    private var target: DeployTarget {
        DeployTarget.resolve(intent: .branch(branch), productionBranch: draft.productionBranch)
    }

    private var isProduction: Bool { target.requiresConfirmation }

    private var productionName: String {
        DeployTarget.effectiveProductionBranch(draft.productionBranch)
    }

    private var trimmedBranch: String {
        branch.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var totalSize: String {
        ByteCountFormatter.string(
            fromByteCount: draft.files.reduce(0) { $0 + $1.size }, countStyle: .file
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(UploadPresentation.configHeading(projectName: draft.projectName))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(TahoeColor.inkPrimary)
                    Text("\(draft.files.count) files · \(totalSize)")
                        .font(.system(size: 11, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(TahoeColor.inkSecondary)
                }
                Spacer()
                if isProduction {
                    TahoePill(text: String(localized: "Production"), style: .failed)
                } else {
                    TahoePill(text: String(localized: "Preview"), style: .preview)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Target branch")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(TahoeColor.inkSecondary)
                HStack(spacing: 6) {
                    TextField("branch", text: $branch)
                        .textFieldStyle(.plain)
                        .labelsHidden()
                        .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(isProduction ? TahoeColor.statusFailed : TahoeColor.inkPrimary)
                    if isProduction {
                        Text("PRODUCTION")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(TahoeColor.statusFailed)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    isProduction ? TahoeColor.statusFailedSoft.opacity(0.6) : TahoeColor.surfaceElevated,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            isProduction ? TahoeColor.statusFailedBorder : TahoeColor.glassCapsuleBorder,
                            lineWidth: 1
                        )
                )
            }

            if isProduction {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(TahoeColor.statusFailed)
                        Text("Matches production branch \"\(productionName)\"")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(TahoeColor.statusFailed)
                    }
                    Text("Goes live immediately at \(subdomain).")
                        .font(.system(size: 11))
                        .foregroundStyle(TahoeColor.statusFailed.opacity(0.9))
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(TahoeColor.statusFailedSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(TahoeColor.statusFailedBorder, lineWidth: 0.75)
                )
            } else if !trimmedBranch.isEmpty {
                Text("Deploys to \(trimmedBranch).\(subdomain)")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(TahoeColor.statusPreview)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(TahoeColor.statusPreviewSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(TahoeColor.statusPreviewBorder, lineWidth: 0.75)
                    )
            }

            // 原样渲染 FlareCore SiteLimitWarning.message（保留 25 MiB 术语与本地化测试）
            ForEach(Array(draft.limitWarnings.enumerated()), id: \.offset) { _, warning in
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(TahoeColor.statusBuilding)
                        .padding(.top, 1)
                    Text(warning.message)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(TahoeColor.statusBuilding)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(TahoeColor.statusBuildingSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(TahoeColor.statusBuildingBorder, lineWidth: 0.75)
                )
            }

            HStack(spacing: 8) {
                Spacer()
                TahoeSecondaryButton(
                    title: String(localized: "Cancel"),
                    tint: TahoeColor.inkPrimary,
                    height: 30
                ) {
                    model.uploads.clearDraft()
                }
                TahoePrimaryButton(
                    title: isProduction
                        ? String(localized: "Deploy to Production…")
                        : String(localized: "Start Deployment"),
                    destructive: isProduction,
                    disabled: trimmedBranch.isEmpty
                ) {
                    if isProduction {
                        confirmProduction = true
                    } else {
                        model.startUpload(branch: branch, confirmed: false)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .flarePlane2Card(cornerRadius: 14, border: isProduction ? TahoeColor.statusFailedBorder : nil)
        .onAppear { branch = draft.defaultBranch }
        .confirmationDialog(
            "Deploy to production?",
            isPresented: $confirmProduction, titleVisibility: .visible
        ) {
            Button("Deploy to production", role: .destructive) {
                model.startUpload(branch: branch, confirmed: true)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The \(target.branch) branch of \"\(draft.projectName)\" is the production branch (\(productionName)); the deployment goes live immediately. Consider verifying on Preview first.")
        }
    }
}

// MARK: - 4. 上传进度（严格遵循 FlareCore showsDeterminateBar 与 progressCaption 契约）

struct UploadProgressSection: View {
    let projectName: String
    let stage: UploadPresentation.Stage
    let progress: UploadProgress
    var onCancel: () -> Void

    private var determinate: Bool {
        UploadPresentation.showsDeterminateBar(stage: stage, progress: progress)
    }

    private var percentText: String {
        "\(Int((min(max(progress.fraction, 0), 1) * 100).rounded()))%"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(UploadPresentation.progressHeading(projectName: projectName))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(TahoeColor.inkPrimary)
                Spacer()
                if determinate && stage == .uploading {
                    Text(percentText)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(TahoeColor.brandEmber)
                }
            }

            if determinate {
                ProgressView(value: progress.fraction)
                    .progressViewStyle(.linear)
                    .tint(TahoeColor.brandEmber)
            } else {
                // 准备阶段与单桶上传（<40 MiB）保持不确定进度条
                ProgressView()
                    .progressViewStyle(.linear)
                    .tint(TahoeColor.brandEmber)
            }

            Text(UploadPresentation.progressCaption(stage: stage, progress: progress))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(TahoeColor.inkSecondary)

            if stage.allowsCancel {
                TahoeSecondaryButton(
                    title: String(localized: "Cancel upload"),
                    tint: TahoeColor.inkPrimary,
                    height: 26
                ) {
                    onCancel()
                }
            } else {
                // 提交清单阶段（不可取消）
                VStack(alignment: .leading, spacing: 2) {
                    Text("FINAL PHASE · NON-CANCELABLE")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .tracking(0.5)
                        .foregroundStyle(TahoeColor.statusBuilding)
                    Text(stage.title)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(TahoeColor.inkPrimary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(TahoeColor.statusBuildingSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(TahoeColor.statusBuildingBorder, lineWidth: 0.75)
                )
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .flarePlane2Card(cornerRadius: 14)
    }
}

// MARK: - 5. 终态横幅（覆盖 .succeeded / .failed / .canceled 三态）

struct UploadResultSection: View {
    let outcome: UploadPresentation.Outcome
    var onDismiss: () -> Void
    var onChooseAnother: () -> Void = {}
    @Environment(\.openURL) private var openURL

    var body: some View {
        switch outcome {
        case .succeeded(_, let url):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(TahoeColor.statusLive)
                    Text(outcome.headline)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(TahoeColor.inkPrimary)
                    Spacer()
                    dismissButton
                }
                if let url, let link = URL(string: url) {
                    HStack(spacing: 8) {
                        Text(link.host() ?? link.absoluteString)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(TahoeColor.statusLive)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button {
                            openURL(link)
                        } label: {
                            HStack(spacing: 3) {
                                Text("Open")
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 9.5, weight: .semibold))
                            }
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(TahoeColor.statusLive)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(TahoeColor.statusLiveSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(TahoeColor.statusLiveBorder, lineWidth: 0.75)
                    )
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .flarePlane2Card(cornerRadius: 14, border: TahoeColor.statusLiveBorder)

        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(TahoeColor.statusFailed)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Deployment failed")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(TahoeColor.inkPrimary)
                        Text(message)
                            .font(.system(size: 11.5))
                            .foregroundStyle(TahoeColor.statusFailed)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    dismissButton
                }

                TahoeSecondaryButton(
                    title: String(localized: "Choose another…"),
                    tint: TahoeColor.inkPrimary,
                    height: 26
                ) {
                    onChooseAnother()
                }
                .padding(.leading, 22)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .flarePlane2Card(cornerRadius: 14, border: TahoeColor.statusFailedBorder)

        case .canceled:
            HStack(spacing: 8) {
                Image(systemName: "nosign")
                    .font(.system(size: 13))
                    .foregroundStyle(TahoeColor.inkSecondary)
                Text(outcome.headline)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(TahoeColor.inkPrimary)
                Spacer()
                dismissButton
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .flarePlane2Card(cornerRadius: 12)
        }
    }

    private var dismissButton: some View {
        Button {
            onDismiss()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(TahoeColor.inkSecondary)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Close"))
    }
}
