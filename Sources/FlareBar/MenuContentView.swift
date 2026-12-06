import SwiftUI
import FlareCore

/// popover 根视图（方向 A · Tahoe Glass Utility，宽 376pt）。
/// 按 Observation 依赖拆成子视图：轮询每 tick 刷新的 lastUpdated 只让头部时间重算，
/// 项目列表只在数据真正变化时重建；列表放进限高 ScrollView，项目多时 popover 不会超出屏幕。
struct MenuContentView: View {
    static let width: CGFloat = 376

    var model: AppModel
    @State private var createDropTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.accounts.hasValidToken, let draft = model.pendingCreate {
                CreateProjectForm(model: model, draft: draft)
                    .id(draft.id)
            } else {
                MenuHeader(model: model)

                if let error = model.projects.lastError,
                   let message = ErrorPresentation.banner(error, slot: .menu) {
                    MenuErrorBanner(message: message, lastUpdated: model.projects.lastUpdated)
                }

                if let restoring = model.tokenOnboarding.restoringNotice {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(restoring)
                            .font(.system(size: 12))
                            .foregroundStyle(TahoeColor.inkSecondary)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .flarePlane2Card(cornerRadius: 12)
                }

                if model.accounts.hasValidToken {
                    MenuFilterBar(model: model)
                    ProjectListSection(model: model)
                    NewProjectDropEntry(isTargeted: createDropTargeted) {
                        model.pickAssetsForCreate()
                    }
                }

                if let notice = model.tokenOnboarding.menuAdmissionBanner {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(TahoeColor.statusLive)
                        Text(notice)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(TahoeColor.statusLive)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(TahoeColor.statusLiveSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(TahoeColor.statusLiveBorder, lineWidth: 0.75)
                    )
                }

                if let guidance = model.tokenOnboarding.menuFormGuidance {
                    TokenEntryForm(model: model, guidance: guidance, compact: false)
                }

                MenuUtilityFooter(model: model)
            }
        }
        .padding(14)
        .frame(width: Self.width)
        .background {
            ForEach(ShortcutCatalog.panel, id: \.command) { item in
                Button("") { model.perform(item.command) }
                    .keyboardShortcut(item.chord.keyEquivalent, modifiers: item.chord.eventModifiers)
                    .hidden()
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty else { return false }
            return model.beginCreateProject(urls: urls)
        } isTargeted: { createDropTargeted = $0 }
    }
}

// MARK: - 菜单头部：品牌火焰 + 健康汇总胶囊 + 同步时间 + 圆形刷新按钮

/// 独立子视图以隔离 Observation：`lastUpdated` 与分钟 `TimelineView` 只触发头部重算，绝不重建项目列表。
private struct MenuHeader: View {
    var model: AppModel
    @Environment(\.colorScheme) private var colorScheme

    private var summary: MenuHealthSummary {
        let visibleAccounts = model.accountScope.visible(filter: model.accountFilter)
        let visibleProjects = visibleAccounts.flatMap { model.projects.projectsByAccount[$0.account.id] ?? [] }
        let allInvalid = !visibleAccounts.isEmpty && visibleAccounts.allSatisfy { $0.state == .tokenInvalid }
        return MenuHealthSummary.make(
            projects: visibleProjects,
            credentialsBlocked: model.accounts.credentialsBlocked,
            allVisibleAccountsInvalid: allInvalid
        )
    }

    var body: some View {
        HStack(spacing: 8) {
            StatusMarkImage(status: model.healthStatus, dark: colorScheme == .dark, side: 18)
            Text("FlareBar")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(TahoeColor.inkPrimary)

            if !summary.isEmpty {
                healthPill(summary)
            }

            Spacer(minLength: 4)

            if let updated = model.projects.lastUpdated {
                // 离线时 lastUpdated 不再变化：按分钟重算，「上次刷新」不会停在最后一次成功的读数
                TimelineView(.everyMinute) { context in
                    Text(verbatim: syncedLabel(for: updated, now: context.date))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(TahoeColor.inkSecondary)
                        .lineLimit(1)
                }
            }

            Button {
                model.perform(.refresh)
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(TahoeColor.inkPrimary)
                    .flareGlassCircle(size: 26)
            }
            .buttonStyle(.plain)
            .help(String(localized: "Refresh"))
            .accessibilityLabel(String(localized: "Refresh"))
        }
    }

    @ViewBuilder
    private func healthPill(_ summary: MenuHealthSummary) -> some View {
        if summary.isAttentionOnly {
            HStack(spacing: 5) {
                Circle()
                    .fill(TahoeColor.statusFailed)
                    .frame(width: 6, height: 6)
                Text("Attention")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(TahoeColor.statusFailed)
            }
            .padding(.horizontal, 9)
            .frame(height: 22)
            .flareGlassCapsule(
                interactive: false,
                fill: TahoeColor.statusFailedSoft,
                border: TahoeColor.statusFailedBorder
            )
            .fixedSize()
        } else {
            HStack(spacing: 8) {
                if summary.liveCount > 0 {
                    healthCount(color: TahoeColor.statusLive, count: summary.liveCount)
                }
                if summary.buildingCount > 0 {
                    healthCount(color: TahoeColor.statusBuilding, count: summary.buildingCount)
                }
                if summary.failedCount > 0 {
                    healthCount(color: TahoeColor.statusFailed, count: summary.failedCount)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 22)
            .flareGlassCapsule(interactive: false)
            .fixedSize()
        }
    }

    private func healthCount(color: Color, count: Int) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text("\(count)")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(color)
        }
    }

    private func syncedLabel(for date: Date, now: Date) -> String {
        if now.timeIntervalSince(date) < 60 {
            return String(localized: "Synced now")
        }
        return RelativeTime.text(for: date, now: now)
    }
}

/// 限流 / 错误横幅：复用 `ErrorPresentation.banner(error, slot: .menu)`，
/// 仅用分钟级 `TimelineView` 展示缓存相对时间（不引入每秒倒计时）。
private struct MenuErrorBanner: View {
    let message: String
    let lastUpdated: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(TahoeColor.statusFailed)
                    .padding(.top, 1)
                Text(message)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(TahoeColor.statusFailed)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let lastUpdated {
                TimelineView(.everyMinute) { context in
                    Text("Cached \(RelativeTime.text(for: lastUpdated, now: context.date))")
                        .font(.system(size: 11))
                        .foregroundStyle(TahoeColor.inkSecondary)
                        .padding(.leading, 18)
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(TahoeColor.statusFailedSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(TahoeColor.statusFailedBorder, lineWidth: 1)
        )
    }
}

/// 账号筛选栏：左侧玻璃胶囊下拉菜单 + 右侧项目/账号摘要。
private struct MenuFilterBar: View {
    var model: AppModel

    private var visibleAccounts: [StoredAccount] {
        model.accountScope.visible(filter: model.accountFilter)
    }

    private var visibleProjectCount: Int {
        visibleAccounts.reduce(0) { $0 + (model.projects.projectsByAccount[$1.account.id]?.count ?? 0) }
    }

    private var selectedFilterTitle: String {
        switch model.accountFilter {
        case .all:
            return String(localized: "All accounts")
        case .account(let id):
            return model.accounts.accounts.first(where: { $0.account.id == id })?.account.name
                ?? String(localized: "All accounts")
        }
    }

    private var summaryText: String {
        let proj = visibleProjectCount == 1
            ? String(localized: "1 project")
            : String(localized: "\(visibleProjectCount) projects")
        let acct = visibleAccounts.count == 1
            ? String(localized: "1 account")
            : String(localized: "\(visibleAccounts.count) accounts")
        return "\(proj) · \(acct)"
    }

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                Button {
                    model.selectAccountFilter(.all)
                } label: {
                    if model.accountFilter == .all {
                        Label("All accounts", systemImage: "checkmark")
                    } else {
                        Text("All accounts")
                    }
                }
                if !model.accounts.accounts.isEmpty {
                    Divider()
                }
                ForEach(model.accounts.accounts, id: \.account.id) { stored in
                    let isSelected = model.accountFilter == .account(stored.account.id)
                    Button {
                        model.selectAccountFilter(.account(stored.account.id))
                    } label: {
                        if isSelected {
                            Label(stored.account.name, systemImage: "checkmark")
                        } else {
                            Text(stored.account.name)
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(selectedFilterTitle)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(TahoeColor.inkPrimary)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(TahoeColor.inkSecondary)
                }
                .padding(.horizontal, 12)
                .frame(height: 28)
                .flareGlassCapsule()
            }
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(model.accounts.accounts.count < 2)
            .accessibilityLabel(String(localized: "Account"))

            Spacer(minLength: 4)

            Text(summaryText)
                .font(.system(size: 11.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(TahoeColor.inkSecondary)
                .lineLimit(1)
        }
    }
}

/// 火焰图标只随状态色/深浅色变化重绘，不跟每 tick 的刷新时间走。
private struct StatusMarkImage: View, Equatable {
    let status: HealthStatus
    let dark: Bool
    var side: CGFloat = 18

    var body: some View {
        Image(nsImage: FlareMark.statusImage(
            status: status,
            appearance: NSAppearance(named: dark ? .darkAqua : .aqua)!,
            side: side
        ))
    }
}

// MARK: - 分组项目列表（Plane 2 不透明卡片容器）

/// 项目列表：内容放得下就直接排（popover 贴合内容）；放不下才进定高 ScrollView + 惰性行。
/// 高度估算见 `MenuListLayout`；只依赖账号、筛选与项目数据。
private struct ProjectListSection: View {
    var model: AppModel

    var body: some View {
        let accounts = model.accountScope.visible(filter: model.accountFilter)
        let counts = accounts.map { model.projects.projectsByAccount[$0.account.id]?.count ?? 0 }
        // 行内相对时间按分钟重算：面板常驻（NSHostingController 不销毁），静态格式化会停在旧值
        TimelineView(.everyMinute) { context in
            switch MenuListLayout.mode(accountCount: accounts.count, projectCounts: counts) {
            case .hug:
                VStack(alignment: .leading, spacing: 10) {
                    accountGroups(accounts, now: context.date)
                }
            case .scroll(let height):
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            accountGroups(accounts, now: context.date)
                        }
                    }
                    .onChange(of: model.highlightedProject) { _, item in
                        // 键盘把高亮移到屏外的行：滚到可见
                        if let item { proxy.scrollTo(item.projectID) }
                    }
                }
                .frame(height: height)
            }
        }
    }

    @ViewBuilder
    private func accountGroups(_ accounts: [StoredAccount], now: Date) -> some View {
        ForEach(accounts, id: \.account.id) { stored in
            let list = model.projects.projectsByAccount[stored.account.id] ?? []
            VStack(alignment: .leading, spacing: 6) {
                TahoeSectionKicker(stored.account.name) {
                    if stored.state == .tokenInvalid {
                        TahoePill(text: String(localized: "Token Invalid"), style: .failed)
                    } else {
                        Text("\(list.count)")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(TahoeColor.inkSecondary)
                    }
                }

                VStack(alignment: .leading, spacing: 0) {
                    if list.isEmpty {
                        EmptyProjectRow(model: model, stored: stored)
                    } else {
                        ForEach(Array(list.enumerated()), id: \.element.id) { index, project in
                            ProjectRow(
                                project: project,
                                now: now,
                                highlighted: model.highlightedProject
                                    == MenuListItem(accountID: stored.account.id, projectID: project.id)
                            ) {
                                model.selectProject(project, accountID: stored.account.id)
                            }
                            .id(project.id)

                            if index < list.count - 1 {
                                Rectangle()
                                    .fill(TahoeColor.surfaceSeparator)
                                    .frame(height: 1)
                                    .padding(.leading, 34)
                            }
                        }
                    }
                }
                .flarePlane2Card(cornerRadius: 14)
            }
        }
    }
}

/// 空项目行单独成视图：它依赖每 tick 都变的 lastUpdatedByAccount，隔离后不拖累整张列表。
private struct EmptyProjectRow: View {
    var model: AppModel
    let stored: StoredAccount
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let row = model.tokenOnboarding.emptyRowByAccountID[stored.account.id] {
            switch row {
            case .invalid(let message):
                VStack(alignment: .leading, spacing: 8) {
                    Text("API token expired or revoked")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(TahoeColor.inkPrimary)
                    Text(message)
                        .font(.system(size: 11.5))
                        .foregroundStyle(TahoeColor.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    TahoeSecondaryButton(
                        title: String(localized: "Update token in Settings →"),
                        tint: TahoeColor.brandEmber,
                        fill: TahoeColor.brandEmberSoft,
                        border: TahoeColor.brandEmberBorder
                    ) {
                        model.perform(.openSettings)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)

            case .noProjects:
                VStack(spacing: 8) {
                    Image(systemName: "cloud")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(TahoeColor.inkSecondary)
                        .frame(width: 36, height: 36)
                        .background(TahoeColor.surfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    Text("No Pages projects yet")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(TahoeColor.inkPrimary)
                    Text(TokenOnboarding.noProjectsGuidance)
                        .font(.system(size: 11.5))
                        .foregroundStyle(TahoeColor.inkSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    TahoeSecondaryButton(
                        title: String(localized: "Open Cloudflare Dashboard ↗"),
                        tint: TahoeColor.inkPrimary
                    ) {
                        openURL(TokenOnboarding.pagesDashboardURL)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity)

            case .loadFailed(let reason):
                VStack(alignment: .leading, spacing: 6) {
                    Text(TokenOnboarding.loadFailedGuidance)
                        .font(.system(size: 12))
                        .foregroundStyle(TahoeColor.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let reason {
                        Text(reason)
                            .font(.system(size: 11.5))
                            .foregroundStyle(TahoeColor.statusFailed)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)

            case .fetching:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(TokenOnboarding.fetchingProjectsGuidance)
                        .font(.system(size: 12))
                        .foregroundStyle(TahoeColor.inkSecondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

// MARK: - 紧凑新建项目拖放条

struct NewProjectDropEntry: View {
    var isTargeted = false
    var onPick: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: onPick) {
            HStack(spacing: 8) {
                Image(systemName: isTargeted ? "arrow.down" : "plus")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(isTargeted ? .white : TahoeColor.brandEmber)
                    .frame(width: 22, height: 22)
                    .background(
                        isTargeted ? TahoeColor.brandEmber : TahoeColor.brandEmberSoft,
                        in: Circle()
                    )

                if isTargeted {
                    Text("Drop folder or .zip to create project")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(TahoeColor.brandEmber)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                } else {
                    Text("New project")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(TahoeColor.inkPrimary)
                        .lineLimit(1)
                    Text("Drop folder or zip")
                        .font(.system(size: 11.5))
                        .foregroundStyle(TahoeColor.inkSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("Browse")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(TahoeColor.brandEmber)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: isTargeted ? 48 : 40)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isTargeted ? TahoeColor.brandEmberSoft : TahoeColor.surfaceCard.opacity(0.75))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isTargeted ? TahoeColor.brandEmber : TahoeColor.glassCapsuleBorder,
                        style: StrokeStyle(lineWidth: isTargeted ? 1.5 : 1, dash: [5, 3])
                    )
            )
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: isTargeted)
        }
        .buttonStyle(.plain)
        .help(String(localized: "Requires Pages Edit permission; a read-only token fails at confirmation."))
    }
}

// MARK: - 底部工具栏（无裸露蓝色文字链接，嵌入等宽键帽）

private struct MenuUtilityFooter: View {
    var model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            footerButton(
                title: String(localized: "Refresh"),
                chord: ShortcutCatalog.chord(for: .refresh)?.display ?? "⌘R"
            ) {
                model.perform(.refresh)
            }

            footerButton(
                title: String(localized: "Settings"),
                chord: ShortcutCatalog.chord(for: .openSettings)?.display ?? "⌘,"
            ) {
                model.perform(.openSettings)
            }

            Spacer(minLength: 4)

            footerButton(
                title: String(localized: "Quit"),
                chord: ShortcutCatalog.chord(for: .quit)?.display ?? "⌘Q",
                accessibilityLabel: String(localized: "Quit FlareBar")
            ) {
                model.perform(.quit)
            }
        }
        .padding(.top, 2)
    }

    private func footerButton(
        title: String,
        chord: String,
        accessibilityLabel: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(TahoeColor.inkPrimary)
                    .lineLimit(1)
                TahoeKeyCap(text: chord, compact: true)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .flareGlassCapsule()
            .fixedSize()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel ?? title)
    }
}

// MARK: - 新建项目表单（Artboard 03 中列）

struct CreateProjectForm: View {
    var model: AppModel
    var draft: AppModel.PendingCreate
    @State private var name: String
    @State private var accountID: String
    @State private var productionBranch: String
    @State private var confirmCreateProduction = false

    init(model: AppModel, draft: AppModel.PendingCreate) {
        self.model = model
        self.draft = draft
        _name = State(initialValue: draft.name)
        _accountID = State(initialValue: draft.accountID)
        _productionBranch = State(initialValue: draft.productionBranch)
    }

    /// 提交时实际使用的名称（Core 也是先 trim 再校验）。
    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 名称规则与文案的唯一来源是 `PagesProjectName.validationError`；nil = 合法。
    private var nameError: String? {
        PagesProjectName.validationError(trimmedName)
    }

    private var sourceIconName: String {
        guard draft.urls.count == 1, let first = draft.urls.first else {
            return "doc.on.doc"
        }
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: first.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return "folder"
        }
        return first.pathExtension.lowercased() == "zip" ? "doc.zipper" : "doc"
    }

    var body: some View {
        let usable = model.accountScope.usable
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("New Pages Project")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(TahoeColor.inkPrimary)
                Spacer()
                Button("Cancel") { model.cancelCreateProject() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(TahoeColor.inkSecondary)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .flareGlassCapsule()
                    .disabled(model.isCreatingProject)
            }

            // 拖入来源摘要 + 扫描结果（文件数/体积/80% 预警或扫描报错）
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: sourceIconName)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(TahoeColor.brandEmber)
                        .frame(width: 32, height: 32)
                        .background(TahoeColor.brandEmberSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(UploadPresentation.dropSourceSummary(urls: draft.urls))
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .foregroundStyle(TahoeColor.inkPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if draft.isScanning {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text(UploadPresentation.scanningTitle)
                                    .font(.system(size: 11))
                                    .foregroundStyle(TahoeColor.inkSecondary)
                            }
                        } else if let scanned = draft.scanned {
                            let sizeText = ByteCountFormatter.string(
                                fromByteCount: scanned.totalBytes, countStyle: .file
                            )
                            Text("\(scanned.files.count) files · \(sizeText) · Ready to upload")
                                .font(.system(size: 11))
                                .monospacedDigit()
                                .foregroundStyle(TahoeColor.inkSecondary)
                        } else if let scanError = draft.scanError {
                            Text(scanError)
                                .font(.system(size: 11))
                                .foregroundStyle(TahoeColor.statusFailed)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                if let scanned = draft.scanned {
                    ForEach(Array(scanned.limitWarnings.enumerated()), id: \.offset) { _, warning in
                        // 原样渲染 FlareCore 的 SiteLimitWarning.message（保留 25 MiB 术语与本地化）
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
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .flarePlane2Card(cornerRadius: 14)

            // 分组表单卡片
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Project name")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(TahoeColor.inkSecondary)
                    TextField("Project name", text: $name)
                        .textFieldStyle(.plain)
                        .labelsHidden()
                        .font(.system(size: 13, weight: .medium, design: .monospaced))
                        .foregroundStyle(TahoeColor.inkPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(TahoeColor.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(
                                    nameError != nil ? TahoeColor.statusFailedBorder : TahoeColor.glassCapsuleBorder,
                                    lineWidth: 1
                                )
                        )

                    if !trimmedName.isEmpty && nameError == nil {
                        Text("\(trimmedName).pages.dev")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(TahoeColor.brandEmber)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(TahoeColor.brandEmberSoft, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(TahoeColor.brandEmberBorder, lineWidth: 0.75)
                            )
                    }

                    if let nameError {
                        // 中文等非 ASCII 文件夹名转不出 slug，预填为空：直接告诉用户要填什么，而不是等确认之后再报错
                        Text(nameError)
                            .font(.system(size: 11))
                            .foregroundStyle(TahoeColor.statusFailed)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if usable.count > 1 {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Cloudflare account")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(TahoeColor.inkSecondary)
                        Picker("Account", selection: $accountID) {
                            ForEach(usable, id: \.account.id) { stored in
                                Text(stored.account.name).tag(stored.account.id)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("Production branch")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(TahoeColor.inkSecondary)
                    TextField("Production branch", text: $productionBranch)
                        .textFieldStyle(.plain)
                        .labelsHidden()
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(TahoeColor.inkPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(TahoeColor.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(TahoeColor.glassCapsuleBorder, lineWidth: 1)
                        )
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .flarePlane2Card(cornerRadius: 14)

            Text("Requires Pages Edit permission on the selected account token.")
                .font(.system(size: 11))
                .foregroundStyle(TahoeColor.inkTertiary)
                .frame(maxWidth: .infinity, alignment: .center)

            if let error = model.createError {
                Text(error)
                    .font(.system(size: 11.5))
                    .foregroundStyle(TahoeColor.statusFailed)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(TahoeColor.statusFailedSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            TahoePrimaryButton(
                title: model.isCreatingProject
                    ? String(localized: "Creating…")
                    : String(localized: "Create & Deploy…"),
                fullWidth: true,
                disabled: model.isCreatingProject || nameError != nil || draft.isScanning || draft.scanError != nil
            ) {
                model.updatePendingCreate(
                    name: trimmedName, accountID: accountID, productionBranch: productionBranch
                )
                confirmCreateProduction = true
            }
        }
        .confirmationDialog(
            "Create \"\(trimmedName)\"?",
            isPresented: $confirmCreateProduction, titleVisibility: .visible
        ) {
            Button("Create and deploy", role: .destructive) {
                model.confirmCreateProject()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let pending = model.pendingCreate {
                let branch = DeployTarget.effectiveProductionBranch(pending.productionBranch)
                Text("\"\(pending.name)\" will be created and deployed to its production branch \"\(branch)\". The deployment goes live immediately.")
            }
        }
    }
}

// MARK: - 48pt 双行高信噪项目卡片行

struct ProjectRow: View {
    let project: PagesProject
    /// 列表的分钟节拍时刻（`ProjectListSection` 传入）：输入变了行才会重新求值。
    var now: Date = .now
    /// 键盘高亮（`AppModel.highlightedProject` 指向本行）。
    var highlighted = false
    /// 点击 → 打开详情 NSPanel（Phase 1b）。
    var onSelect: (() -> Void)?

    /// 鼠标悬停：只是本行的视觉反馈，与键盘高亮互不影响
    /// （两者共用一个状态的话，键盘滚动列表时停在列表上方的鼠标会把高亮抢走）。
    @State private var hovered = false

    private var status: HealthStatus {
        WorstStatus.status(of: project)
    }

    private var context: ProjectRowPresentation.Context {
        ProjectRowPresentation.context(for: project)
    }

    private var contextColor: Color {
        switch context.tone {
        case .failure: return TahoeColor.statusFailed
        case .building: return TahoeColor.statusBuilding
        case .neutral: return TahoeColor.inkSecondary
        }
    }

    /// 该部署自身的时间戳：modified_on（生产部署最近活动时间）
    private var timestamp: Date? {
        project.canonicalDeployment?.modifiedOn ?? project.canonicalDeployment?.createdOn
    }

    var body: some View {
        HStack(spacing: 8) {
            TahoeStatusDot(status: status, size: 8.5)

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(project.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(TahoeColor.inkPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    if let timestamp {
                        Text(verbatim: RelativeTime.compactText(for: timestamp, now: now))
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(TahoeColor.inkTertiary)
                            .lineLimit(1)
                    }
                }
                Text(context.text)
                    .font(.system(size: 11.5))
                    .foregroundStyle(contextColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(highlighted ? TahoeColor.brandEmber : TahoeColor.inkTertiary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(minHeight: 48)
        .background {
            if highlighted {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(TahoeColor.surfaceRowFocus)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(TahoeColor.brandEmber.opacity(0.65), lineWidth: 1)
                    )
                    .padding(3)
            } else if hovered {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(TahoeColor.surfaceRowHover)
                    .padding(3)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { onSelect?() }
        .onHover { hovered = $0 }
        .help(rowTooltip)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(rowAccessibilityLabel)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onSelect?() }
    }

    /// tooltip 以状态词开头：状态点只有颜色，色弱用户与远看时需要文字。
    private var rowTooltip: String {
        "\(AppHealth.statusWord(status)) · \(project.canonicalDeployment?.url ?? project.name)"
    }

    /// 已本地化的状态词与相对时间直接拼进标签，避免 SwiftUI 再抽一层 `%@, %@, %@` catalog key。
    private var rowAccessibilityLabel: String {
        let word = AppHealth.statusWord(status)
        guard let timestamp else { return "\(project.name), \(word)" }
        return "\(project.name), \(word), \(RelativeTime.text(for: timestamp, now: now))"
    }
}

extension KeyChord {
    var keyEquivalent: KeyEquivalent {
        KeyEquivalent(Character(key))
    }

    var eventModifiers: EventModifiers {
        var modifiers: EventModifiers = []
        if commandKey { modifiers.insert(.command) }
        if shift { modifiers.insert(.shift) }
        if option { modifiers.insert(.option) }
        if control { modifiers.insert(.control) }
        return modifiers
    }
}
