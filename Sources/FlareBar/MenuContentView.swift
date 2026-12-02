import SwiftUI
import FlareCore

/// popover 根视图。按 Observation 依赖拆成子视图：轮询每 tick 刷新的 lastUpdated 只让头部时间重算，
/// 项目列表只在数据真正变化时重建；列表放进限高 ScrollView，项目多时 popover 不会超出屏幕。
struct MenuContentView: View {
    var model: AppModel
    @State private var createDropTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            MenuHeader(model: model)

            if let errorText = errorText {
                Text(errorText)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let restoring = model.tokenOnboarding.restoringNotice {
                Text(restoring)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if model.accounts.hasValidToken {
                if let draft = model.pendingCreate {
                    CreateProjectForm(model: model, draft: draft)
                        .id(draft.id)
                } else {
                    accountPicker
                    projectList
                    NewProjectDropEntry(isTargeted: createDropTargeted) {
                        model.pickAssetsForCreate()
                    }
                }
            }
            if let notice = model.tokenOnboarding.menuAdmissionBanner {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.green)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let guidance = model.tokenOnboarding.menuFormGuidance {
                TokenEntryForm(model: model, guidance: guidance)
            }

            Divider()

            HStack {
                ActionText(String(localized: "Refresh"), font: .body) { model.perform(.refresh) }
                ActionText(String(localized: "Settings"), font: .body) { model.perform(.openSettings) }
                Spacer()
                ActionText(String(localized: "Quit FlareBar"), font: .body) { model.perform(.quit) }
            }
        }
        .padding(12)
        .frame(width: 340)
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

    private var accountPicker: some View {
        Picker("Account", selection: filterBinding) {
            Text("All accounts").tag(AccountFilter.all)
            ForEach(model.accounts.accounts, id: \.account.id) { stored in
                Text(stored.account.name).tag(AccountFilter.account(stored.account.id))
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .disabled(model.accounts.accounts.count < 2)
    }

    private var filterBinding: Binding<AccountFilter> {
        Binding(
            get: { model.accountFilter },
            set: { model.selectAccountFilter($0) }
        )
    }

    private var errorText: String? {
        guard let error = model.projects.lastError else { return nil }
        return ErrorPresentation.banner(error, slot: .menu)
    }



    // MARK: 项目列表：名称 + 状态点 + 相对时间（生产部署）

    private var projectList: some View {
        ProjectListSection(model: model)
    }
}

/// 头部：品牌火焰（内芯 = 聚合状态）+ 最近刷新时间。
private struct MenuHeader: View {
    var model: AppModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 8) {
            StatusMarkImage(status: model.healthStatus, dark: colorScheme == .dark)
            Text("FlareBar")
                .font(.headline)
            Spacer()
            if let updated = model.projects.lastUpdated {
                // 离线时 lastUpdated 不再变化：按分钟重算，「上次刷新」不会停在最后一次成功的读数
                TimelineView(.everyMinute) { context in
                    Text(verbatim: RelativeTime.text(for: updated, now: context.date))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// 火焰图标只随状态色/深浅色变化重绘，不跟每 tick 的刷新时间走。
private struct StatusMarkImage: View, Equatable {
    let status: HealthStatus
    let dark: Bool

    var body: some View {
        Image(nsImage: FlareMark.statusImage(
            status: status,
            appearance: NSAppearance(named: dark ? .darkAqua : .aqua)!,
            side: 16
        ))
    }
}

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
                VStack(alignment: .leading, spacing: 6) {
                    rows(accounts, now: context.date)
                }
            case .scroll(let height):
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            rows(accounts, now: context.date)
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
    private func rows(_ accounts: [StoredAccount], now: Date) -> some View {
        ForEach(accounts, id: \.account.id) { stored in
            HStack {
                Text(stored.account.name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if stored.state == .tokenInvalid {
                    Text("Token invalid")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            let list = model.projects.projectsByAccount[stored.account.id] ?? []
            if list.isEmpty {
                EmptyProjectRow(model: model, stored: stored)
            }
            ForEach(list, id: \.id) { project in
                ProjectRow(
                    project: project,
                    now: now,
                    highlighted: model.highlightedProject
                        == MenuListItem(accountID: stored.account.id, projectID: project.id)
                ) {
                    model.selectProject(project, accountID: stored.account.id)
                }
            }
        }
    }
}

/// 空项目行单独成视图：它依赖每 tick 都变的 lastUpdatedByAccount，隔离后不拖累整张列表。
private struct EmptyProjectRow: View {
    var model: AppModel
    let stored: StoredAccount

    var body: some View {
        if let row = model.tokenOnboarding.emptyRowByAccountID[stored.account.id] {
            switch row {
            case .invalid(let message):
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            case .noProjects:
                VStack(alignment: .leading, spacing: 2) {
                    Text(TokenOnboarding.noProjectsGuidance)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                    Link("Open the Pages dashboard", destination: TokenOnboarding.pagesDashboardURL)
                        .font(.caption)
                }
            case .loadFailed(let reason):
                VStack(alignment: .leading, spacing: 2) {
                    Text(TokenOnboarding.loadFailedGuidance)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let reason {
                        Text(reason)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            case .fetching:
                Text(TokenOnboarding.fetchingProjectsGuidance)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
    }
}

struct NewProjectDropEntry: View {
    var isTargeted = false
    var onPick: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(action: onPick) {
                Label("New project (drop a folder or click)", systemImage: "folder.badge.plus")
                    .font(.callout)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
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
            Text("Requires Pages Edit permission; a read-only token fails at confirmation.")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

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
        VStack(alignment: .leading, spacing: 8) {
            Text("New Pages project").font(.headline)

            // 拖入来源摘要 + 扫描结果（文件数/体积/80% 预警或扫描报错）
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: sourceIconName)
                        .foregroundStyle(.secondary)
                    Text(UploadPresentation.dropSourceSummary(urls: draft.urls))
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if draft.isScanning {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text(UploadPresentation.scanningTitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if let scanned = draft.scanned {
                    let sizeText = ByteCountFormatter.string(
                        fromByteCount: scanned.totalBytes, countStyle: .file
                    )
                    Text("\(scanned.files.count) files · \(sizeText)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(Array(scanned.limitWarnings.enumerated()), id: \.offset) { _, warning in
                        Text("⚠ \(warning.message)")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else if let scanError = draft.scanError {
                    Text(scanError)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.4)))

            VStack(alignment: .leading, spacing: 3) {
                Text("Project name")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Project name", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                if let nameError {
                    // 中文等非 ASCII 文件夹名转不出 slug，预填为空：直接告诉用户要填什么，而不是等确认之后再报错
                    Text(nameError)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if usable.count > 1 {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Account")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("Account", selection: $accountID) {
                        ForEach(usable, id: \.account.id) { stored in
                            Text(stored.account.name).tag(stored.account.id)
                        }
                    }
                    .labelsHidden()
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("Production branch")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Production branch", text: $productionBranch)
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
            }

            if let error = model.createError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Cancel") { model.cancelCreateProject() }
                    .disabled(model.isCreatingProject)
                Spacer()
                Button(model.isCreatingProject ? "Creating…" : "Create and deploy to production") {
                    model.updatePendingCreate(
                        name: trimmedName, accountID: accountID, productionBranch: productionBranch
                    )
                    confirmCreateProduction = true
                }
                .disabled(model.isCreatingProject || nameError != nil || draft.isScanning || draft.scanError != nil)
            }
            .buttonStyle(.link)
        }
        .confirmationDialog(
            "Create and deploy to production?",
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

    /// 该部署自身的时间戳：modified_on（生产部署最近活动时间）
    private var timestamp: Date? {
        project.canonicalDeployment?.modifiedOn ?? project.canonicalDeployment?.createdOn
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Color(nsColor: FlareMark.nsColor(status)))
                .frame(width: 8, height: 8)
            Text(project.name)
                .lineLimit(1)
            Spacer()
            if let timestamp {
                Text(verbatim: RelativeTime.text(for: timestamp, now: now))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 1)
        .background(
            RoundedRectangle(cornerRadius: 4)
                .fill(
                    highlighted ? AnyShapeStyle(Color.accentColor.opacity(0.18))
                        : hovered ? AnyShapeStyle(.quaternary.opacity(0.6))
                        : AnyShapeStyle(.clear)
                )
        )
        .padding(.horizontal, -4)
        .padding(.vertical, -1)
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
