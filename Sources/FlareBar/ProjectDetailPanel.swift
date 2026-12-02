import AppKit
import SwiftUI
import FlareCore

/// 项目详情面板（roadmap Phase 1「项目详情（NSPanel）」）。
/// nonactivating + utilityWindow：点开不抢焦点，菜单栏 app 的常驻形态。
final class ProjectDetailPanel: NSPanel {
    static let size = NSSize(width: 400, height: 520)
    private let model: AppModel

    init(model: AppModel) {
        self.model = model
        super.init(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.titled, .closable, .nonactivatingPanel, .utilityWindow],
            backing: .buffered, defer: false
        )
        title = "FlareBar"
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
    /// 显示/置前：切换项目时重复调用不能变成「关闭」（toggle 语义会把换项目变关面板）。
    /// rect = 状态点按钮的屏幕坐标（调用方 convertToScreen 换算，setFrameOrigin 吃屏幕坐标）。
    /// 开 = panelOpen（轮询开档）；关（红点/close）由 windowWillClose 统一清数据回 60s 档。
    func show(relativeToScreenRect rect: NSRect) {
        setFrameOrigin(Self.origin(forIconRect: rect))
        makeKeyAndOrderFront(nil)
        model.panelOpen = true
    }

    /// 面板顶边与图标底边的缝（旧实现的 8pt，保持不变）。
    private static let iconGap: CGFloat = 8

    /// 窗口原点：顶边贴锚点底边（留 iconGap 缝）、水平居中，左右与底边夹在锚点屏可见区内。
    /// 图标可见：锚点 = 图标矩形整体下移 iconGap，屏取相交面积最大者（与 popover 的选屏一致）。
    /// 图标不可见（刘海挡住 / 未上屏 / 零矩形）：与 `FlareBarApp.showPopover` 的兜底对齐——
    /// 先挑兜底屏（含鼠标的屏，退主屏），锚点取 `PopoverPlacement.fallbackAnchor`（菜单栏下沿靠右）
    /// 下移 iconGap，同样走钳制；完全拿不到屏幕信息时才退回旧的「居中于图标」不钳制算法。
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
        // 无屏幕信息（理论不可达）：不钳制，沿用旧算法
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

// MARK: - 详情视图：双 tab + 部署时间线

struct ProjectDetailView: View {
    var model: AppModel
    /// 展开 id 在 `ProjectSession`：面板 hide 不重建视图，`@State` 会活过换项目 / 关面板。
    @State private var dropTargeted = false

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
                HStack {
                    Button("‹ Project list") { model.backToProjectList() }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                        .keyboardShortcut("[", modifiers: .command)
                    Spacer()
                    LinkText(
                        title: String(localized: "Open in Cloudflare dashboard"),
                        destination: CloudflareDashboard.projectURL(
                            accountID: selection.accountID, projectName: selection.projectName
                        )
                    )
                }
                HStack {
                    Text(selection.projectName)
                        .font(.headline)
                        .lineLimit(1)
                        .help(selection.projectName)
                    Spacer()
                    Picker("Environment", selection: Binding(
                        get: { model.deployments.selectedEnvironment },
                        set: { model.switchEnvironment($0) }
                    )) {
                        Text("Production").tag(DeploymentEnvironment.production)
                        Text("Preview").tag(DeploymentEnvironment.preview)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }

                if let guidance = model.tokenOnboarding.detailGuidance {
                    Text(guidance)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let errorText = detailErrorText {
                    Text(errorText)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }

                // Phase 2a：拖拽直传（进行中进度 > 终态横幅 > 待确认草稿 > 空态拖放区）
                UploadSection(model: model, isTargeted: dropTargeted)

                if !model.deployments.isLoaded, model.deployments.lastError == nil {
                    Text("Loading…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if model.deployments.isLoaded, model.deployments.deployments.isEmpty {
                    Text(model.deployments.selectedEnvironment == .preview
                         ? "No deployments in this environment (empty unless this direct-upload project has shipped a non-production branch)"
                         : "No deployments")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                TimelineView(.everyMinute) { context in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(model.deployments.deployments, id: \.id) { deployment in
                                DeploymentRow(
                                    deployment: deployment,
                                    dashboardURL: CloudflareDashboard.deploymentURL(
                                        accountID: selection.accountID,
                                        projectName: selection.projectName,
                                        deploymentID: deployment.id
                                    ),
                                    now: context.date,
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
                            // 面板只取最新一页；满页时说明还有更早的，并给出去处
                            if model.deployments.deployments.count >= CloudflareClient.deploymentsPageSize {
                                LinkText(
                                    title: String(localized: "Older deployments are in the Cloudflare dashboard"),
                                    destination: CloudflareDashboard.projectURL(
                                        accountID: selection.accountID, projectName: selection.projectName
                                    )
                                )
                                .padding(.top, 2)
                            }
                        }
                        // 滚动区铺满面板宽度，把内容宽限在与拖放区一致的 width-24；
                        // 非滚动与 overlay 滚动条下右缘精确对齐，传统常驻滚动条下贴紧滚动条不留双倍空白。
                        .frame(maxWidth: ProjectDetailPanel.size.width - 24, alignment: .leading)
                        .padding(.leading, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, -12)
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
                        // 确认即消费会话里的目标，避免 dismiss 漏写时对话框在刷新后复活；
                        // 只重试仍在当前列表里的部署（对话框期间换过项目/环境则作废）
                        guard let target = model.session.consumeRetry(),
                              model.deployments.deployments.contains(where: { $0.id == target.id })
                        else { return }
                        model.retry(target)
                    }
                    Button("Cancel", role: .cancel) {}
                } message: { _ in
                    Text("Creates a new deployment from the same commit; the failed record is kept. If the original build was production, the new deployment goes live immediately.")
                }
            } else {
                Text("No project selected").font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(width: ProjectDetailPanel.size.width, height: ProjectDetailPanel.size.height, alignment: .top)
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

// MARK: - 轻量链接/动作文本

/// Text 版链接：替代 SwiftUI `Link`（macOS 上实例化平台按钮视图，惰性列表首帧
/// 每行 ~2ms；基准 V9/V10 对照 13.1→8.0ms）。视觉与 `.link` 样式一致（accent 色）。
/// accessibilityRepresentation 恢复 Link 角色（VoiceOver 播报/转子激活）；representation
/// 只进辅助功能树、不参与显示渲染，不付回平台控件的首帧成本。
struct LinkText: View {
    @Environment(\.openURL) private var openURL
    let title: String
    var font: Font = .caption
    let destination: URL

    var body: some View {
        Text(title)
            .font(font)
            .foregroundStyle(Color.accentColor)
            .lineLimit(1)
            .contentShape(Rectangle())
            .onTapGesture { openURL(destination) }
            .accessibilityRepresentation {
                Link(title, destination: destination)
            }
    }
}

/// Text 版动作按钮：替代 `.buttonStyle(.link)` 的 `Button`，代价同上。
/// 无 press 反馈/键盘焦点环/hover 效果（详情行交互本就全走 tap，见 DeploymentRow；
/// 菜单底部的三键同样以轻量换首帧）；
/// accessibilityRepresentation 恢复 Button 角色（VoiceOver 可激活）。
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
            .foregroundStyle(Color.accentColor)
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
            .accessibilityRepresentation {
                Button(title) { action() }
                    .labelStyle(.titleOnly)
                    .buttonStyle(.link)
            }
    }
}

// MARK: - 单条部署行：主链接 + 提交信息 + 可展开时间线/日志

struct DeploymentRow: View {
    let deployment: Deployment
    /// 该部署在 Cloudflare 控制台的详情页（完整构建日志）。
    var dashboardURL: URL?
    var now: Date = .now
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


    private var stageStatus: StageStatus? { deployment.latestStage?.status }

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

    private var statusColor: Color {
        Color(nsColor: FlareMark.nsColor(HealthStatus(stageStatus: stageStatus)))
    }

    private var trigger: DeploymentTrigger? { deployment.deploymentTrigger }
    private var metadata: TriggerMetadata? { trigger?.metadata }

    /// 头部一行的 VoiceOver 标签：分支、状态词、提交信息、相对时间。状态点本身只有颜色，这里把状态说出来。
    /// 已本地化的片段直接拼接（做法同菜单的 `ProjectRow.rowAccessibilityLabel`），不新增 catalog key。
    private var headerAccessibilityLabel: String {
        var parts: [String] = []
        if let branch = metadata?.branch, !branch.isEmpty { parts.append(branch) }
        parts.append(AppHealth.statusWord(HealthStatus(stageStatus: stageStatus)))
        if let message = metadata?.commitMessage, !message.isEmpty { parts.append(message) }
        if let modified = deployment.modifiedOn ?? deployment.createdOn {
            parts.append(RelativeTime.text(for: modified, now: now))
        }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(statusColor).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 1) {
                    // branch + 短 commit；直传无 commit 时只显示 branch
                    HStack(spacing: 4) {
                        Text(metadata?.branch ?? String(localized: "unknown branch"))
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                        if let hash = metadata?.commitHash, !hash.isEmpty {
                            Text(String(hash.prefix(7)))
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let message = metadata?.commitMessage, !message.isEmpty {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                if let modified = deployment.modifiedOn ?? deployment.createdOn {
                    Text(verbatim: RelativeTime.text(for: modified, now: now))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help(modified.formatted(date: .abbreviated, time: .standard))
                }
                if stageStatus == .failure && !expanded {
                    Text("Logs")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(headerHovered ? AnyShapeStyle(.quaternary.opacity(0.6)) : AnyShapeStyle(.clear))
            )
            .padding(.horizontal, -4)
            .padding(.vertical, -2)
            .contentShape(Rectangle())
            .onTapGesture { onToggle() }
            .onHover { headerHovered = $0 }
            .help(headerTooltip)
            // 展开 / 收起只有点击手势：VoiceOver 需要一个可激活的按钮元素（渲染上仍是纯 Text，不引入 Button）
            .accessibilityElement(children: .combine)
            .accessibilityLabel(headerAccessibilityLabel)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onToggle() }

            // 主链接 = 该部署自己的 url（roadmap：不是 aliases[0]，分支 alias 指向分支最新部署）
            HStack(spacing: 8) {
                if let urlString = deployment.url, let url = URL(string: urlString) {
                    LinkText(title: url.host() ?? url.absoluteString, destination: url)
                    ActionText(copied ? String(localized: "Copied") : String(localized: "Copy")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url.absoluteString, forType: .string)
                        copied = true
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(1.5))
                            copied = false
                        }
                    }
                }
                if let dashboardURL {
                    LinkText(title: String(localized: "Dashboard"), destination: dashboardURL)
                }
            }

            // aliases 非空才作次级链接
            if let aliases = deployment.aliases, !aliases.isEmpty {
                HStack(spacing: 4) {
                    Text("aliases:").font(.caption2).foregroundStyle(.tertiary)
                    ForEach(aliases, id: \.self) { alias in
                        if let url = URL(string: "https://\(alias)") {
                            LinkText(title: alias, font: .caption2, destination: url)
                        }
                    }
                }
            }

            if rollbackEnabled || retryEnabled || mutatingThis {
                HStack(spacing: 8) {
                    if rollbackEnabled {
                        Button("Roll back to this version…") { onRollback() }
                            .buttonStyle(.link)
                            .font(.caption)
                            .disabled(actionBusy)
                    }
                    if retryEnabled {
                        Button("Retry build…") { onRetry() }
                            .buttonStyle(.link)
                            .font(.caption)
                            .disabled(actionBusy)
                    }
                    if mutatingThis {
                        ProgressView().controlSize(.small)
                    }
                }
            }

            if expanded {
                stageTimeline
                failureLogs
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.4)))
    }

    // MARK: stages[] 动态时间线（含 queued；直传折叠未运行 stage）

    @ViewBuilder
    private var stageTimeline: some View {
        let visible = DeploymentTimeline.visibleStages(
            stages: deployment.stages, triggerType: trigger?.type
        )
        if !visible.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(visible.enumerated()), id: \.element.name) { _, stage in
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color(nsColor: FlareMark.nsColor(HealthStatus(stageStatus: stage.status))))
                            .frame(width: 6, height: 6)
                        Text(stage.name).font(.caption)
                        Spacer()
                        if let duration = DeploymentTimeline.durationText(of: stage) {
                            Text(duration)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 4).fill(.background))
        }
    }

    // MARK: 失败部署内联日志尾（Phase 0 §7 确认有 /history/logs 端点，不走深链降级）

    @ViewBuilder
    private var failureLogs: some View {
        if stageStatus == .failure {
            if let logs {
                LogTailView(lines: logs.suffix(40).map(\.line))
            } else if let logsError {
                Text("Could not fetch logs: \(ErrorPresentation.action(logsError))")
                    .font(.caption)
                    .foregroundStyle(.red)
            } else {
                Text("Loading logs…").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// 日志尾 + 一键复制。
struct LogTailView: View {
    let lines: [String]
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Log tail (\(lines.count) lines)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(copied ? "Copied" : "Copy log") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
                    copied = true
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                }
                .buttonStyle(.link)
                .font(.caption2)
            }
            Text(lines.joined(separator: "\n"))
                .font(.caption2.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 4).fill(.background))
    }
}
