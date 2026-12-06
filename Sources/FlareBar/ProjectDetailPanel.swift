import AppKit
import SwiftUI
import FlareCore

/// 项目详情面板（方向 A · Tahoe Glass Utility，424×620pt）。
/// nonactivating + utilityWindow：点开不抢焦点，维持 Finder 拖拽直传体验。
final class ProjectDetailPanel: NSPanel {
    static let size = NSSize(width: 424, height: 620)
    private let model: AppModel

    init(model: AppModel) {
        self.model = model
        super.init(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.titled, .closable, .nonactivatingPanel, .utilityWindow, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        title = "FlareBar"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        level = .floating
        isReleasedWhenClosed = false
        contentViewController = NSHostingController(
            rootView: ProjectDetailView(model: model).frame(width: Self.size.width)
        )
    }

    /// nonactivatingPanel 默认不可成为 key → SwiftUI 手势（tap/copy 按钮）收不到点击。
    override var canBecomeKey: Bool { true }

    /// 面板关闭走 hide 而非 close：NSPanel isReleasedWhenClosed=false 时 close 会释放
    /// contentViewController，hide + 重用避免每次开合重建（也避开 SwiftUI 状态丢失）。
    func show(relativeToScreenRect rect: NSRect) {
        setFrameOrigin(Self.origin(forIconRect: rect))
        makeKeyAndOrderFront(nil)
        model.panelOpen = true
    }

    /// 面板顶边与图标底边的缝（旧实现的 8pt，保持不变）。
    private static let iconGap: CGFloat = 8

    private static func origin(forIconRect rect: NSRect) -> NSPoint {
        let screens = NSScreen.screens
        if let index = PopoverPlacement.screenIndex(for: rect, screenFrames: screens.map(\.frame)) {
            return clampedOrigin(
                anchor: rect.offsetBy(dx: 0, dy: -iconGap),
                visibleFrame: screens[index].visibleFrame
            )
        }
        let mouse = NSEvent.mouseLocation
        if let screen = screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main {
            return clampedOrigin(
                anchor: PopoverPlacement.fallbackAnchor(visibleFrame: screen.visibleFrame)
                    .offsetBy(dx: 0, dy: -iconGap),
                visibleFrame: screen.visibleFrame
            )
        }
        return NSPoint(
            x: rect.midX - Self.size.width / 2,
            y: rect.minY - Self.size.height - iconGap
        )
    }

    private static func clampedOrigin(anchor: NSRect, visibleFrame: NSRect) -> NSPoint {
        PopoverPlacement.origin(windowSize: Self.size, anchor: anchor, visibleFrame: visibleFrame)
    }

    override func cancelOperation(_ sender: Any?) {
        model.backToProjectList()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, event.charactersIgnoringModifiers == "[" {
            model.backToProjectList()
            return true
        }
        // 先让视图层级与主菜单处理（文本框里的 ⌘C / ⌘V / ⌘A 等）
        if super.performKeyEquivalent(with: event) { return true }
        // 面板快捷键（⌘R / ⌘, / ⌘N / ⌘0 / ⌘Q）在详情面板里同样生效：表是 `ShortcutCatalog.panel`，与菜单面板同源
        if let command = panelCommand(for: event) {
            model.perform(command)
            return true
        }
        return false
    }

    /// 把按键翻译成面板命令；不在 `ShortcutCatalog.panel` 里的组合返回 nil。全局热键（openPanel）不归这里。
    private func panelCommand(for event: NSEvent) -> FlareCommand? {
        guard let key = event.charactersIgnoringModifiers?.lowercased(), key.count == 1 else { return nil }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let chord = KeyChord(
            key: key,
            commandKey: flags.contains(.command),
            shift: flags.contains(.shift),
            option: flags.contains(.option),
            control: flags.contains(.control)
        )
        guard let command = ShortcutCatalog.command(matching: chord), command != .openPanel else { return nil }
        return command
    }
}

// MARK: - 详情视图：Tahoe 双 tab + 部署时间线

struct ProjectDetailView: View {
    var model: AppModel
    /// 离屏无边框截图时模拟左上角关闭圆点；真机 NSPanel 由系统绘制关闭按钮。
    var showsSimulatedCloseControl: Bool = false
    /// 展开 id 在 `ProjectSession`：面板 hide 不重建视图，`@State` 会活过换项目 / 关面板。
    @State private var dropTargeted = false
    @Environment(\.openURL) private var openURL

    /// 展开/收起一行；展开失败部署时顺带拉日志。
    private func toggle(_ deployment: Deployment) {
        model.session.toggleExpanded(deployment.id)
        if model.session.expandedDeploymentID == deployment.id {
            model.fetchLogsIfNeeded(for: deployment)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let selection = model.deployments.selection {
                let liveProject = model.liveSelectedProject
                let subdomain = liveProject?.subdomain ?? "\(selection.projectName).pages.dev"
                let projectDashboardURL = CloudflareDashboard.projectURL(
                    accountID: selection.accountID,
                    projectName: selection.projectName
                )

                // 顶部栏：关闭占位 + `< Projects ⌘[` 胶囊 + 项目名/子域名 + 圆形控制台按钮
                headerBar(
                    projectName: selection.projectName,
                    subdomain: subdomain,
                    dashboardURL: projectDashboardURL
                )

                // 全宽 32pt Tahoe 分段控件（无多余 "Environment" 可见标签）
                TahoeSegmentedControl(
                    items: [
                        .init(value: DeploymentEnvironment.production, title: String(localized: "Production")),
                        .init(value: DeploymentEnvironment.preview, title: String(localized: "Preview")),
                    ],
                    selection: Binding(
                        get: { model.deployments.selectedEnvironment },
                        set: { model.switchEnvironment($0) }
                    ),
                    accessibilityLabel: String(localized: "Environment")
                )

                if let guidance = model.tokenOnboarding.detailGuidance {
                    detailTokenBanner(guidance)
                }

                if let errorText = detailErrorText {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(TahoeColor.statusFailed)
                            .padding(.top, 1)
                        Text(errorText)
                            .font(.system(size: 12))
                            .foregroundStyle(TahoeColor.statusFailed)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(TahoeColor.statusFailedSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(TahoeColor.statusFailedBorder, lineWidth: 0.75)
                    )
                }

                // 直传区（进行中进度 > 终态横幅 > 待确认草稿 > 扫描中 > 空态拖放条）
                UploadSection(
                    model: model,
                    isTargeted: dropTargeted,
                    subdomain: subdomain
                )

                if !model.deployments.isLoaded, model.deployments.lastError == nil {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Loading…")
                            .font(.system(size: 12))
                            .foregroundStyle(TahoeColor.inkSecondary)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .flarePlane2Card(cornerRadius: 14)
                }

                if model.deployments.isLoaded, model.deployments.deployments.isEmpty {
                    emptyDeploymentsCard(
                        environment: model.deployments.selectedEnvironment,
                        dashboardURL: projectDashboardURL
                    )
                }

                if !model.deployments.deployments.isEmpty {
                    TimelineView(.everyMinute) { context in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 8) {
                                ForEach(model.deployments.deployments, id: \.id) { deployment in
                                    let isLiveCanonical = liveProject?.canonicalDeployment?.id == deployment.id
                                        && deployment.latestStage?.status == .success
                                        && model.deployments.selectedEnvironment == .production
                                    DeploymentRow(
                                        deployment: deployment,
                                        dashboardURL: CloudflareDashboard.deploymentURL(
                                            accountID: selection.accountID,
                                            projectName: selection.projectName,
                                            deploymentID: deployment.id
                                        ),
                                        now: context.date,
                                        isLiveCanonical: isLiveCanonical,
                                        isPreviewEnvironment: model.deployments.selectedEnvironment == .preview,
                                        expanded: model.session.expandedDeploymentID == deployment.id,
                                        logs: model.session.expandedDeploymentID == deployment.id
                                            ? model.deployments.logsByDeploymentID[deployment.id]
                                            : nil,
                                        logsError: model.session.expandedDeploymentID == deployment.id
                                            ? model.deployments.logsErrorByDeploymentID[deployment.id]
                                            : nil,
                                        rollbackEnabled: DeploymentActions.canRollback(deployment, liveProject: liveProject),
                                        retryEnabled: DeploymentActions.canRetry(deployment),
                                        actionBusy: model.deployments.mutatingDeploymentID != nil,
                                        mutatingThis: model.deployments.mutatingDeploymentID == deployment.id,
                                        onToggle: { toggle(deployment) },
                                        onRollback: { model.requestRollback(deployment) },
                                        onRetry: { model.session.presentRetry(deployment) }
                                    )
                                }

                                // 面板只取最新一页（25 条）；满页时说明还有更早的，并给出控制台链接
                                if model.deployments.deployments.count >= CloudflareClient.deploymentsPageSize {
                                    olderDeploymentsFooter(dashboardURL: projectDashboardURL)
                                }
                            }
                            .frame(maxWidth: ProjectDetailPanel.size.width - 28, alignment: .leading)
                            .padding(.leading, 14)
                            .padding(.bottom, 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, -14)
                    }
                    // 重试确认挂在列表上（与根视图的回滚确认分属不同视图，避免同视图叠两个对话框）
                    .confirmationDialog(
                        "Retry this build?",
                        isPresented: Binding(
                            get: { model.session.retryTarget != nil },
                            set: { if !$0 { model.session.cancelRetry() } }
                        ),
                        titleVisibility: .visible,
                        presenting: model.session.retryTarget
                    ) { _ in
                        Button("Retry build", role: .destructive) {
                            guard let target = model.session.consumeRetry(),
                                  model.deployments.deployments.contains(where: { $0.id == target.id })
                            else { return }
                            model.retry(target)
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: { _ in
                        Text("Creates a new deployment from the same commit; the failed record is kept. If the original build was production, the new deployment goes live immediately.")
                    }
                }
            } else {
                Text("No project selected")
                    .font(.system(size: 13))
                    .foregroundStyle(TahoeColor.inkSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .frame(width: ProjectDetailPanel.size.width, height: ProjectDetailPanel.size.height, alignment: .top)
        .ignoresSafeArea(.container, edges: .top)
        // 整个详情面板都是拖放目标（Finder 拖文件/文件夹/zip）；拖放中 popover 早已关闭，NSPanel 常驻
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty else { return false }
            model.prepareDrop(urls: urls)
            return true
        } isTargeted: { dropTargeted = $0 }
        .confirmationDialog(
            "Roll production back?",
            isPresented: Binding(
                get: { model.session.pendingRollback != nil },
                set: { if !$0 { model.session.cancelRollback() } }
            ),
            titleVisibility: .visible
        ) {
            Button("Roll back", role: .destructive) { model.confirmRollback() }
            Button("Cancel", role: .cancel) { model.session.cancelRollback() }
        } message: {
            Text(rollbackMessage)
        }
    }

    // MARK: - 顶部栏

    private func headerBar(projectName: String, subdomain: String, dashboardURL: URL) -> some View {
        ZStack {
            // 中央项目标题 + 子域名
            VStack(spacing: 1) {
                Text(projectName)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(TahoeColor.inkPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(projectName)
                Text(subdomain)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(TahoeColor.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.leading, 122)
            .padding(.trailing, 38)

            HStack(spacing: 8) {
                if showsSimulatedCloseControl {
                    Circle()
                        .fill(Color(nsColor: NSColor(srgbRed: 0.96, green: 0.34, blue: 0.30, alpha: 1)))
                        .frame(width: 12, height: 12)
                } else {
                    // 为系统 utilityWindow 左上角原生关闭按钮留出空间
                    Color.clear.frame(width: 18, height: 12)
                }

                Button {
                    model.backToProjectList()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(TahoeColor.inkSecondary)
                        Text("Projects")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(TahoeColor.inkPrimary)
                        TahoeKeyCap(text: "⌘[", compact: true)
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 28)
                    .flareGlassCapsule()
                }
                .buttonStyle(.plain)
                .keyboardShortcut("[", modifiers: .command)
                .accessibilityLabel(String(localized: "Back to project list"))

                Spacer(minLength: 4)

                Button {
                    openURL(dashboardURL)
                } label: {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(TahoeColor.inkPrimary)
                        .flareGlassCircle(size: 28)
                }
                .buttonStyle(.plain)
                .help(String(localized: "Open in Cloudflare dashboard"))
                .accessibilityLabel(String(localized: "Open in Cloudflare dashboard"))
            }
        }
        .frame(height: 34)
    }

    // MARK: - 凭据失效横幅

    private func detailTokenBanner(_ guidance: String) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(TahoeColor.statusFailed)
                    Text("Token invalid")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(TahoeColor.statusFailed)
                }
                Text(guidance)
                    .font(.system(size: 11))
                    .foregroundStyle(TahoeColor.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            TahoeSecondaryButton(
                title: String(localized: "Settings →"),
                tint: TahoeColor.statusFailed,
                fill: TahoeColor.statusFailedSoft,
                border: TahoeColor.statusFailedBorder
            ) {
                model.perform(.openSettings)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(TahoeColor.statusFailedSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(TahoeColor.statusFailedBorder, lineWidth: 1)
        )
    }

    // MARK: - 空部署卡片（Artboard 07 右列）

    private func emptyDeploymentsCard(environment: DeploymentEnvironment, dashboardURL: URL) -> some View {
        VStack(spacing: 10) {
            Image(systemName: environment == .preview ? "arrow.triangle.branch" : "tray")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(TahoeColor.inkSecondary)
                .frame(width: 42, height: 42)
                .background(TahoeColor.surfaceElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            Text(environment == .preview
                 ? String(localized: "No preview deployments yet")
                 : String(localized: "No deployments"))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(TahoeColor.inkPrimary)

            Text(environment == .preview
                 ? String(localized: "Direct-upload a folder using any non-production branch name, or push a feature branch to your connected Git repository.")
                 : String(localized: "Drop a static site folder above to create your first deployment, or connect a Git repository in Cloudflare."))
                .font(.system(size: 11.5))
                .foregroundStyle(TahoeColor.inkSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 8) {
                TahoeSecondaryButton(
                    title: environment == .preview
                        ? String(localized: "Drop or choose folder for Preview…")
                        : String(localized: "Drop or choose folder…"),
                    systemImage: "arrow.up",
                    tint: TahoeColor.brandEmber,
                    fill: TahoeColor.brandEmberSoft,
                    border: TahoeColor.brandEmberBorder,
                    height: 30
                ) {
                    model.pickAssetsForUpload()
                }

                TahoeSecondaryButton(
                    title: String(localized: "Open Cloudflare Dashboard ↗"),
                    tint: TahoeColor.inkPrimary,
                    height: 28
                ) {
                    openURL(dashboardURL)
                }
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity)
        .flarePlane2Card(cornerRadius: 14)
    }

    // MARK: - 历史分页底栏（25 条）

    private func olderDeploymentsFooter(dashboardURL: URL) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Showing latest \(CloudflareClient.deploymentsPageSize) deployments · Older deployments are in the Cloudflare dashboard")
                .font(.system(size: 11))
                .foregroundStyle(TahoeColor.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                openURL(dashboardURL)
            } label: {
                HStack(spacing: 4) {
                    Text("View full history in Cloudflare Dashboard")
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 9.5, weight: .semibold))
                }
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(TahoeColor.brandEmber)
            }
            .buttonStyle(.plain)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .flarePlane2Card(cornerRadius: 12)
    }

    private var rollbackMessage: String {
        guard let pending = model.session.pendingRollback else { return "" }
        let accountName = model.accounts.accounts.first {
            $0.account.id == pending.request.project.accountID
        }?.account.name ?? pending.request.project.accountID
        let branch = pending.target.deploymentTrigger?.metadata?.branch ?? pending.target.id
        let url = pending.target.url ?? String(localized: "no URL")
        return String(localized: "Account \(accountName)\nProject \(pending.project.name)\nDeployment \(pending.target.id) · \(branch) · \(url)\nGoes live immediately; no new deployment record is created.")
    }

    private var detailErrorText: String? {
        if let actionError = model.deployments.actionError { return actionError }
        guard let error = model.deployments.lastError else { return nil }
        return ErrorPresentation.banner(error, slot: .detail)
    }
}

// MARK: - 轻量链接/动作文本（保留给内部复用的无障碍语义）

struct LinkText: View {
    @Environment(\.openURL) private var openURL
    let title: String
    var font: Font = .caption
    let destination: URL

    var body: some View {
        Text(title)
            .font(font)
            .foregroundStyle(TahoeColor.brandEmber)
            .lineLimit(1)
            .contentShape(Rectangle())
            .onTapGesture { openURL(destination) }
            .accessibilityRepresentation {
                Link(title, destination: destination)
            }
    }
}

struct ActionText: View {
    let title: String
    var font: Font = .caption
    let action: () -> Void

    init(_ title: String, font: Font = .caption, action: @escaping () -> Void) {
        self.title = title
        self.font = font
        self.action = action
    }

    var body: some View {
        Text(title)
            .font(font)
            .foregroundStyle(TahoeColor.brandEmber)
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
            .accessibilityRepresentation {
                Button(title) { action() }
                    .labelStyle(.titleOnly)
                    .buttonStyle(.link)
            }
    }
}

// MARK: - 单条部署卡片（Plane 2 不透明表面）

struct DeploymentRow: View {
    let deployment: Deployment
    /// 该部署在 Cloudflare 控制台的详情页（完整构建日志）。
    var dashboardURL: URL?
    var now: Date = .now
    var isLiveCanonical: Bool = false
    var isPreviewEnvironment: Bool = false
    let expanded: Bool
    let logs: [BuildLog]?
    let logsError: CloudflareError?
    var rollbackEnabled = false
    var retryEnabled = false
    var actionBusy = false
    var mutatingThis = false
    let onToggle: () -> Void
    var onRollback: () -> Void = {}
    var onRetry: () -> Void = {}

    @State private var copied = false
    @State private var headerHovered = false
    @Environment(\.openURL) private var openURL

    private var stageStatus: StageStatus? { deployment.latestStage?.status }
    private var health: HealthStatus { HealthStatus(stageStatus: stageStatus) }
    private var trigger: DeploymentTrigger? { deployment.deploymentTrigger }
    private var metadata: TriggerMetadata? { trigger?.metadata }
    private var isDirectUpload: Bool { trigger?.type == "ad_hoc" }

    private var headerTooltip: String {
        if stageStatus == .failure {
            return expanded
                ? String(localized: "Hide details and build log")
                : String(localized: "Show details and build log")
        }
        return expanded
            ? String(localized: "Hide deployment stages")
            : String(localized: "Show deployment stages")
    }

    private var cardBorderColor: Color? {
        switch stageStatus {
        case .failure: return TahoeColor.statusFailedBorder
        case .active: return TahoeColor.statusBuildingBorder
        default: return nil
        }
    }

    private var displayMessage: String? {
        if let message = metadata?.commitMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
           !message.isEmpty {
            return message
        }
        if isDirectUpload {
            return String(localized: "Manual upload from FlareBar")
        }
        return nil
    }

    private var headerAccessibilityLabel: String {
        var parts: [String] = []
        if let branch = metadata?.branch, !branch.isEmpty { parts.append(branch) }
        parts.append(AppHealth.statusWord(health))
        if let message = displayMessage { parts.append(message) }
        if let modified = deployment.modifiedOn ?? deployment.createdOn {
            parts.append(RelativeTime.text(for: modified, now: now))
        }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // 顶部点击区：状态徽章 + 分支 + SHA/DIRECT + 相对时间
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    leadingStatusBadge

                    Text(metadata?.branch ?? String(localized: "unknown branch"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(TahoeColor.inkPrimary)
                        .lineLimit(1)

                    if isDirectUpload {
                        TahoePill(text: String(localized: "Direct"), style: .direct)
                    } else if let hash = metadata?.commitHash, !hash.isEmpty {
                        Text(String(hash.prefix(7)))
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(TahoeColor.inkSecondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(TahoeColor.surfaceElevated, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                            .fixedSize()
                    }

                    Spacer(minLength: 4)

                    if let modified = deployment.modifiedOn ?? deployment.createdOn {
                        Text(verbatim: RelativeTime.compactText(for: modified, now: now))
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(stageStatus == .active ? TahoeColor.statusBuilding : TahoeColor.inkTertiary)
                            .help(modified.formatted(date: .abbreviated, time: .standard))
                            .lineLimit(1)
                    }
                }

                // 提交信息 + 失败行 Retry 按钮
                if displayMessage != nil || retryEnabled || (mutatingThis && !rollbackEnabled) {
                    HStack(alignment: .center, spacing: 8) {
                        if let message = displayMessage {
                            Text(message)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(TahoeColor.inkPrimary)
                                .lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            Spacer()
                        }

                        if retryEnabled {
                            TahoeSecondaryButton(
                                title: String(localized: "Retry build…"),
                                systemImage: "arrow.clockwise",
                                tint: TahoeColor.statusFailed,
                                fill: TahoeColor.statusFailedSoft,
                                border: TahoeColor.statusFailedBorder,
                                height: 26,
                                disabled: actionBusy
                            ) {
                                onRetry()
                            }
                        }

                        if mutatingThis && !rollbackEnabled {
                            ProgressView().controlSize(.small)
                        }
                    }
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(headerHovered ? TahoeColor.surfaceRowHover : .clear)
            )
            .padding(.horizontal, -4)
            .padding(.vertical, -2)
            .contentShape(Rectangle())
            .onTapGesture { onToggle() }
            .onHover { headerHovered = $0 }
            .help(headerTooltip)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(headerAccessibilityLabel)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onToggle() }

            // URL 栏（与 Roll back… 按钮并排于回滚行；非失败且有 URL 时展示）
            if let urlString = deployment.url, let url = URL(string: urlString), stageStatus != .failure {
                urlActionBar(url: url)
            } else if rollbackEnabled {
                HStack {
                    Spacer()
                    rollbackButton
                }
            }

            // 展开区：纵向阶段导轨 + 仅失败内联终端日志 / 进行中诚实提示
            if expanded {
                stageTimeline
                if stageStatus == .failure {
                    failureLogs
                } else if stageStatus == .active {
                    activeBuildingCallout
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .flarePlane2Card(cornerRadius: 14, border: cardBorderColor)
    }

    @ViewBuilder
    private var leadingStatusBadge: some View {
        if isLiveCanonical {
            TahoePill(text: String(localized: "Live"), style: .live)
        } else if stageStatus == .failure {
            TahoePill(text: String(localized: "Failed"), style: .failed)
        } else if stageStatus == .active {
            TahoePill(text: String(localized: "Building"), style: .building)
        } else if isPreviewEnvironment && stageStatus == .success && !isDirectUpload {
            TahoePill(text: String(localized: "Preview"), style: .preview)
        } else {
            Circle()
                .fill(TahoeColor.status(health))
                .frame(width: 8, height: 8)
        }
    }

    private func urlActionBar(url: URL) -> some View {
        let hostText = url.host() ?? url.absoluteString
        let hasAliases = !(deployment.aliases ?? []).isEmpty
        let usePreviewHighlight = isPreviewEnvironment && hasAliases && !isDirectUpload

        let iconSide: CGFloat = rollbackEnabled ? 18 : 22
        let boxedIcons = !rollbackEnabled

        return HStack(spacing: 6) {
            HStack(spacing: rollbackEnabled ? 4 : 5) {
                Text(hostText)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(usePreviewHighlight ? TahoeColor.statusPreview : TahoeColor.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(url.absoluteString)

                // Copy URL
                Button {
                    copyToPasteboard(url.absoluteString)
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(copied ? TahoeColor.statusLive : TahoeColor.inkSecondary)
                        .frame(width: iconSide, height: iconSide)
                        .background(boxedIcons ? TahoeColor.surfaceCard : .clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(boxedIcons ? TahoeColor.surfaceCardBorder : .clear, lineWidth: 0.75)
                        )
                }
                .buttonStyle(.plain)
                .help(copied ? String(localized: "Copied") : String(localized: "Copy URL"))
                .accessibilityLabel(copied ? String(localized: "Copied") : String(localized: "Copy URL"))

                // Open URL
                Button {
                    openURL(url)
                } label: {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(TahoeColor.inkSecondary)
                        .frame(width: iconSide, height: iconSide)
                        .background(boxedIcons ? TahoeColor.surfaceCard : .clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(boxedIcons ? TahoeColor.surfaceCardBorder : .clear, lineWidth: 0.75)
                        )
                }
                .buttonStyle(.plain)
                .help(String(localized: "Open deployment URL"))
                .accessibilityLabel(String(localized: "Open deployment URL"))

                // More … 菜单：Cloudflare Dashboard ↗ + Copy full URL + 非空 aliases
                Menu {
                    if let dashboardURL {
                        Button {
                            openURL(dashboardURL)
                        } label: {
                            Label("Open deployment in Cloudflare Dashboard", systemImage: "arrow.up.right")
                        }
                    }
                    Button {
                        copyToPasteboard(url.absoluteString)
                    } label: {
                        Label("Copy full URL", systemImage: "doc.on.doc")
                    }
                    if let aliases = deployment.aliases, !aliases.isEmpty {
                        Divider()
                        Section("Aliases") {
                            ForEach(aliases, id: \.self) { alias in
                                if let aliasURL = URL(string: "https://\(alias)") {
                                    Button {
                                        openURL(aliasURL)
                                    } label: {
                                        Label(alias, systemImage: "link")
                                    }
                                }
                            }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(TahoeColor.inkSecondary)
                        .frame(width: iconSide, height: iconSide)
                        .background(boxedIcons ? TahoeColor.surfaceCard : .clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(boxedIcons ? TahoeColor.surfaceCardBorder : .clear, lineWidth: 0.75)
                        )
                }
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(String(localized: "More actions"))
                .accessibilityLabel(String(localized: "More actions"))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                usePreviewHighlight ? TahoeColor.statusPreviewSoft : TahoeColor.surfaceElevated,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        usePreviewHighlight ? TahoeColor.statusPreviewBorder : TahoeColor.surfaceCardBorder,
                        lineWidth: 0.75
                    )
            )

            if rollbackEnabled {
                rollbackButton
            }
        }
    }

    private var rollbackButton: some View {
        HStack(spacing: 4) {
            TahoeSecondaryButton(
                title: String(localized: "Roll back…"),
                systemImage: "arrow.counterclockwise",
                tint: TahoeColor.inkPrimary,
                fill: TahoeColor.surfaceElevated,
                border: TahoeColor.glassCapsuleBorder,
                height: 26,
                disabled: actionBusy
            ) {
                onRollback()
            }
            if mutatingThis {
                ProgressView().controlSize(.small)
            }
        }
    }

    private func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }

    // MARK: 纵向阶段时间线（连接导轨 + 右对齐等宽耗时）

    @ViewBuilder
    private var stageTimeline: some View {
        let visible = DeploymentTimeline.visibleStages(
            stages: deployment.stages, triggerType: trigger?.type
        )
        if !visible.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(visible.enumerated()), id: \.element.name) { index, stage in
                    let stageHealth = HealthStatus(stageStatus: stage.status)
                    let isLast = index == visible.count - 1
                    HStack(alignment: .center, spacing: 8) {
                        ZStack {
                            if !isLast {
                                Rectangle()
                                    .fill(TahoeColor.inkTertiary.opacity(0.35))
                                    .frame(width: 1.5, height: 15)
                                    .offset(y: 7.5)
                            }
                            Circle()
                                .fill(TahoeColor.status(stageHealth))
                                .frame(width: 7.5, height: 7.5)
                        }
                        .frame(width: 12, height: 18)

                        Text(stage.name)
                            .font(.system(size: 11.5, weight: stage.status == .failure || stage.status == .active ? .semibold : .regular, design: .monospaced))
                            .foregroundStyle(stageNameColor(stage.status))

                        Spacer()

                        if let duration = stageDurationLabel(stage) {
                            Text(duration)
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(stageDurationColor(stage.status))
                        }
                    }
                }
            }
            .padding(.top, 2)
        }
    }

    private func stageNameColor(_ status: StageStatus) -> Color {
        switch status {
        case .failure: return TahoeColor.statusFailed
        case .active: return TahoeColor.statusBuilding
        default: return TahoeColor.inkPrimary
        }
    }

    private func stageDurationColor(_ status: StageStatus) -> Color {
        switch status {
        case .failure: return TahoeColor.statusFailed
        case .active: return TahoeColor.statusBuilding
        default: return TahoeColor.inkSecondary
        }
    }

    private func stageDurationLabel(_ stage: Stage) -> String? {
        let base = DeploymentTimeline.durationText(of: stage, now: now)
        switch stage.status {
        case .failure:
            let suffix = String(localized: "Failed")
            return base.map { "\($0) · \(suffix)" } ?? suffix
        case .active:
            let suffix = String(localized: "Running…")
            return base.map { "\($0) · \(suffix)" } ?? suffix
        default:
            return base
        }
    }

    // MARK: 失败部署内联暗黑终端日志（严格仅 .failure 呈现）

    @ViewBuilder
    private var failureLogs: some View {
        if stageStatus == .failure {
            if let logs {
                LogTailView(logs: Array(logs.suffix(40)))
            } else if let logsError {
                Text("Could not fetch logs: \(ErrorPresentation.action(logsError))")
                    .font(.system(size: 11.5))
                    .foregroundStyle(TahoeColor.statusFailed)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(TahoeColor.statusFailedSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Loading logs…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(TahoeColor.inkSecondary)
                }
                .padding(8)
            }
        }
    }

    // MARK: 构建中诚实提示条（绝不伪造实时流日志）

    private var activeBuildingCallout: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Build in progress · Logs appear inline if a stage fails,")
                .font(.system(size: 11))
                .foregroundStyle(TahoeColor.inkSecondary)
            if let dashboardURL {
                Button {
                    openURL(dashboardURL)
                } label: {
                    HStack(spacing: 3) {
                        Text("or view live in Cloudflare Dashboard")
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(TahoeColor.brandEmber)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(TahoeColor.surfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(TahoeColor.surfaceCardBorder, lineWidth: 0.75)
        )
    }
}

// MARK: - 始终暗黑的构建日志终端（不写死 EXIT 1，头部显示真实行数）

struct LogTailView: View {
    let logs: [BuildLog]
    @State private var copied = false

    private var plainLines: [String] {
        logs.map(\.line)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("BUILD LOG TAIL · \(logs.count) LINES")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .tracking(0.5)
                    .monospacedDigit()
                    .foregroundStyle(TahoeColor.inkTerminalMuted)
                Spacer()
                Button(copied ? String(localized: "Copied") : String(localized: "Copy log")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(plainLines.joined(separator: "\n"), forType: .string)
                    copied = true
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(copied ? TahoeColor.statusLive : TahoeColor.inkTerminalText)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                )
            }

            VStack(alignment: .leading, spacing: 1.5) {
                ForEach(Array(logs.enumerated()), id: \.offset) { _, entry in
                    HStack(alignment: .top, spacing: 8) {
                        if let stamp = DetailFormatting.logTimestamp(entry.ts) {
                            Text(stamp)
                                .font(.system(size: 10, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(TahoeColor.inkTerminalMuted)
                                .fixedSize()
                        }
                        Text(entry.line)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(
                                DetailFormatting.isErrorLogLine(entry.line)
                                    ? TahoeColor.inkTerminalError
                                    : TahoeColor.inkTerminalText
                            )
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .textSelection(.enabled)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(TahoeColor.surfaceTerminalWell, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(TahoeColor.surfaceTerminalBorder, lineWidth: 1)
        )
    }
}
