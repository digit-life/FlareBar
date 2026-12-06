import AppKit
import Combine
import ServiceManagement
import SwiftUI
import FlareCore

enum LoginItem {
    /// 应用没有装进 /Applications 时 SMAppService 可能失败，设置页展示错误而不静默。
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static func apply(_ enabled: Bool) throws {
        let status = SMAppService.mainApp.status
        if enabled {
            if status != .enabled {
                try SMAppService.mainApp.register()
            }
        } else if status != .notRegistered && status != .notFound {
            try SMAppService.mainApp.unregister()
        }
    }
}

/// 应用内指向项目主页的链接（设置「关于」）。
enum ProjectLinks {
    static let repository = URL(string: "https://github.com/digit-life/FlareBar")!
    static let newIssue = URL(string: "https://github.com/digit-life/FlareBar/issues/new/choose")!
}

@MainActor
final class SettingsWindowController: NSWindowController {
    private static var retained: SettingsWindowController?

    static func show(model: AppModel) {
        if let existing = retained {
            existing.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let controller = SettingsWindowController(model: model)
        retained = controller
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    convenience init(model: AppModel) {
        let defaultSize = NSSize(width: 460, height: 580)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = String(localized: "FlareBar Settings")
        window.isReleasedWhenClosed = false
        let hosting = NSHostingController(rootView: SettingsView(model: model))
        // 只同步最小尺寸约束，保留默认打开高度（ideal），不让 NSHostingController 把窗口压回 minHeight
        hosting.sizingOptions = [.minSize]
        window.contentViewController = hosting
        window.setContentSize(defaultSize)
        window.center()
        self.init(window: window)
        window.delegate = self
    }
}

extension SettingsWindowController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        AppDelegate.shared?.model.acknowledgeTokenAdmission()
        SettingsWindowController.retained = nil
    }
}

// MARK: - 3 标签统一 460×580 Tahoe 设置视图

struct SettingsView: View {
    enum Tab: Hashable {
        case accounts
        case general
        case about
    }

    var model: AppModel
    @State private var selectedTab: Tab = .accounts
    @State private var pendingRevoke: String?
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 0) {
            // 顶部 Liquid Glass 三标签栏（切标签保持统一 460×580 宽度不跳变）
            TahoeSegmentedControl(
                items: [
                    .init(value: Tab.accounts, title: String(localized: "Accounts")),
                    .init(value: Tab.general, title: String(localized: "General & Shortcuts")),
                    .init(value: Tab.about, title: String(localized: "About")),
                ],
                selection: $selectedTab,
                accessibilityLabel: String(localized: "Settings section")
            )
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch selectedTab {
                    case .accounts:
                        accountsTab
                    case .general:
                        generalTab
                    case .about:
                        aboutTab
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 18)
            }
        }
        .frame(minWidth: 420, idealWidth: 460, minHeight: 460, idealHeight: 580)
        .task { model.refreshNotificationAuthorization() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshNotificationAuthorization()
        }
        .confirmationDialog(
            "Revoke this account's token? The menu bar will stop polling it.",
            isPresented: Binding(
                get: { pendingRevoke != nil },
                set: { if !$0 { pendingRevoke = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Revoke", role: .destructive) {
                if let id = pendingRevoke { model.revokeAccount(accountID: id) }
                pendingRevoke = nil
            }
            Button("Cancel", role: .cancel) { pendingRevoke = nil }
        }
    }

    // MARK: - Tab 1: Accounts

    private var accountsTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let restoring = model.tokenOnboarding.restoringNotice {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(restoring)
                        .font(.system(size: 12))
                        .foregroundStyle(TahoeColor.inkSecondary)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .flarePlane2Card(cornerRadius: 14)
            }

            if !model.accounts.accounts.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    TahoeSectionKicker(String(localized: "Connected accounts")) {
                        let count = model.accounts.accounts.count
                        Text(count == 1 ? String(localized: "1 ACCOUNT") : String(localized: "\(count) ACCOUNTS"))
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(TahoeColor.inkTertiary)
                    }

                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(model.accounts.accounts.enumerated()), id: \.element.account.id) { index, stored in
                            HStack(alignment: .center, spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 7) {
                                        Text(stored.account.name)
                                            .font(.system(size: 13.5, weight: .semibold))
                                            .foregroundStyle(TahoeColor.inkPrimary)
                                            .lineLimit(1)
                                        if stored.state == .tokenInvalid {
                                            TahoePill(text: String(localized: "Token Invalid"), style: .failed, uppercase: false)
                                        } else {
                                            TahoePill(text: String(localized: "Connected"), style: .live, uppercase: false)
                                        }
                                    }
                                    Text(DetailFormatting.truncatedAccountID(stored.account.id))
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(TahoeColor.inkTertiary)
                                        .help(stored.account.id)
                                    if let copy = model.tokenOnboarding.settingsInvalidCopyByAccountID[stored.account.id] {
                                        Text(copy)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(TahoeColor.statusFailed)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                Spacer(minLength: 8)
                                TahoeSecondaryButton(
                                    title: String(localized: "Revoke"),
                                    tint: TahoeColor.statusFailed,
                                    fill: TahoeColor.statusFailedSoft,
                                    border: TahoeColor.statusFailedBorder,
                                    height: 26
                                ) {
                                    pendingRevoke = stored.account.id
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)

                            if index < model.accounts.accounts.count - 1 {
                                Rectangle()
                                    .fill(TahoeColor.surfaceSeparator)
                                    .frame(height: 1)
                                    .padding(.leading, 12)
                            }
                        }
                    }
                    .flarePlane2Card(cornerRadius: 14)
                }
            }

            if let revokeFailure = model.revokeFailureMessage {
                // 撤销时 Keychain 删除失败：明确告诉用户撤销没有完全生效，而不是假装成功
                Text(revokeFailure)
                    .font(.system(size: 11.5))
                    .foregroundStyle(TahoeColor.statusFailed)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(TahoeColor.statusFailedSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(TahoeColor.statusFailedBorder, lineWidth: 0.75)
                    )
            }

            VStack(alignment: .leading, spacing: 6) {
                TahoeSectionKicker(String(localized: "Add Cloudflare account"))
                TokenEntryForm(
                    model: model,
                    guidance: model.tokenOnboarding.settingsFormGuidance,
                    compact: true
                )
                .padding(12)
                .flarePlane2Card(cornerRadius: 14)
            }
        }
    }

    // MARK: - Tab 2: General & Shortcuts

    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                TahoeSectionKicker(String(localized: "Launch & Notifications"))
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle(isOn: launchAtLoginBinding) {
                            Text("Launch at login")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(TahoeColor.inkPrimary)
                        }
                        .toggleStyle(.switch)
                        .tint(TahoeColor.brandEmber)

                        if let loginError = model.loginItemError {
                            Text(loginError)
                                .font(.system(size: 11.5))
                                .foregroundStyle(TahoeColor.statusFailed)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)

                    Rectangle()
                        .fill(TahoeColor.surfaceSeparator)
                        .frame(height: 1)
                        .padding(.leading, 14)

                    VStack(alignment: .leading, spacing: 8) {
                        Toggle(isOn: notificationsBinding) {
                            Text("Deployment notifications")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(TahoeColor.inkPrimary)
                        }
                        .toggleStyle(.switch)
                        .tint(TahoeColor.brandEmber)

                        if let caption = NotificationSettingsPresentation.blockedCaption(
                            enabled: model.preferences.current.notificationsEnabled,
                            authorization: model.notificationAuthorization
                        ) {
                            // 应用里开着、系统里关着：不说的话用户会以为有通知
                            HStack(alignment: .center, spacing: 10) {
                                Text(caption)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(TahoeColor.statusFailed)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 6)
                                TahoeSecondaryButton(
                                    title: String(localized: "Open System Settings ↗"),
                                    tint: TahoeColor.statusFailed,
                                    fill: TahoeColor.statusFailedSoft,
                                    border: TahoeColor.statusFailedBorder,
                                    height: 26
                                ) {
                                    openURL(
                                        NotificationSettingsPresentation.systemSettingsURL(
                                            bundleID: Bundle.main.bundleIdentifier
                                        )
                                    )
                                }
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(TahoeColor.statusFailedSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(TahoeColor.statusFailedBorder, lineWidth: 0.75)
                            )
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                }
                .flarePlane2Card(cornerRadius: 14)
            }

            VStack(alignment: .leading, spacing: 6) {
                TahoeSectionKicker(String(localized: "Shortcuts"))
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle(isOn: hotKeyBinding) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 7) {
                                    Text("Global hotkey")
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(TahoeColor.inkPrimary)
                                    TahoeKeyCap(text: ShortcutCatalog.globalOpenPanel.display)
                                }
                                Text("Toggle FlareBar panel from anywhere")
                                    .font(.system(size: 11))
                                    .foregroundStyle(TahoeColor.inkSecondary)
                            }
                        }
                        .toggleStyle(.switch)
                        .tint(TahoeColor.brandEmber)

                        if model.hotKeyRegistrationFailed {
                            Text("Global hotkey registration failed; \(ShortcutCatalog.globalOpenPanel.display) may already be in use.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(TahoeColor.statusFailed)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)

                    Rectangle()
                        .fill(TahoeColor.surfaceSeparator)
                        .frame(height: 1)

                    VStack(alignment: .leading, spacing: 0) {
                        Text("PANEL SHORTCUTS")
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .tracking(0.6)
                            .foregroundStyle(TahoeColor.inkTertiary)
                            .padding(.horizontal, 14)
                            .padding(.top, 10)
                            .padding(.bottom, 4)

                        let rows = panelShortcutDisplayRows
                        ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                            HStack {
                                Text(row.title)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(TahoeColor.inkPrimary)
                                Spacer()
                                TahoeKeyCap(text: row.chord)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)

                            if index < rows.count - 1 {
                                Rectangle()
                                    .fill(TahoeColor.surfaceSeparator)
                                    .frame(height: 1)
                                    .padding(.leading, 14)
                            }
                        }

                        Text("Panel shortcuts work while the panel is open and active.")
                            .font(.system(size: 11))
                            .foregroundStyle(TahoeColor.inkTertiary)
                            .padding(.horizontal, 14)
                            .padding(.top, 6)
                            .padding(.bottom, 11)
                    }
                }
                .flarePlane2Card(cornerRadius: 14)
            }
        }
    }

    /// 面板快捷键展示行：来源于 `ShortcutCatalog.panel`，仅在 UI 展示中插入详情面板本地 `⌘[`
    /// （不向 `FlareCommand` 枚举增加新 case）。
    private var panelShortcutDisplayRows: [(title: String, chord: String)] {
        var rows: [(String, String)] = []
        for item in ShortcutCatalog.panel {
            if item.command == .quit {
                rows.append((String(localized: "Back to project list"), "⌘["))
            }
            rows.append((label(for: item.command), item.chord.display))
        }
        return rows
    }

    // MARK: - Tab 3: About

    private var aboutTab: some View {
        VStack(spacing: 14) {
            VStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 76, height: 76)
                    .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
                    .shadow(color: TahoeColor.brandEmber.opacity(0.22), radius: 12, y: 6)

                Text("FlareBar")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(TahoeColor.inkPrimary)

                Text("Cloudflare Pages in your macOS menu bar")
                    .font(.system(size: 12.5))
                    .foregroundStyle(TahoeColor.inkSecondary)

                TahoePill(
                    text: String(localized: "Version \(Self.versionString)"),
                    style: .ember,
                    uppercase: false,
                    monospaced: true
                )
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 8)

            // 元数据卡片
            VStack(spacing: 0) {
                aboutMetadataRow(
                    label: String(localized: "Bundle ID"),
                    value: Bundle.main.bundleIdentifier ?? "—",
                    monospaced: true,
                    valueColor: TahoeColor.inkPrimary
                )
                Rectangle().fill(TahoeColor.surfaceSeparator).frame(height: 1).padding(.leading, 14)
                aboutMetadataRow(
                    label: String(localized: "License"),
                    value: String(localized: "MIT Open Source"),
                    monospaced: false,
                    valueColor: TahoeColor.inkPrimary
                )
                Rectangle().fill(TahoeColor.surfaceSeparator).frame(height: 1).padding(.leading, 14)
                aboutMetadataRow(
                    label: String(localized: "API Endpoint"),
                    value: "api.cloudflare.com only",
                    monospaced: true,
                    valueColor: TahoeColor.statusLive
                )
            }
            .flarePlane2Card(cornerRadius: 14)

            // 链接卡片
            VStack(spacing: 0) {
                aboutLinkRow(title: String(localized: "GitHub Repository"), url: ProjectLinks.repository)
                Rectangle().fill(TahoeColor.surfaceSeparator).frame(height: 1).padding(.leading, 14)
                aboutLinkRow(title: String(localized: "Report an Issue / Suggest Feature"), url: ProjectLinks.newIssue)
            }
            .flarePlane2Card(cornerRadius: 14)

            Text("FlareBar is an independent open-source project (MIT License), not affiliated with or endorsed by Cloudflare, Inc. Cloudflare and Cloudflare Pages are trademarks of Cloudflare, Inc.")
                .font(.system(size: 10.5))
                .foregroundStyle(TahoeColor.inkTertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .padding(.top, 4)
        }
    }

    private func aboutMetadataRow(
        label: String,
        value: String,
        monospaced: Bool,
        valueColor: Color
    ) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 12.5))
                .foregroundStyle(TahoeColor.inkSecondary)
            Spacer()
            Text(value)
                .font(monospaced
                      ? .system(size: 12, weight: .medium, design: .monospaced)
                      : .system(size: 12.5, weight: .semibold))
                .foregroundStyle(valueColor)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func aboutLinkRow(title: String, url: URL) -> some View {
        Button {
            openURL(url)
        } label: {
            HStack {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(TahoeColor.inkPrimary)
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(TahoeColor.inkSecondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Bindings

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { LoginItem.isEnabled },
            set: { newValue in
                // 开关显示系统真值；偏好可能与之漂移（用户在系统设置里移除了登录项）。
                // 先静默对齐真值，保证用户这次拨动一定产生 diff → applyLoginItem。
                model.preferences.update(notify: false) { $0.launchAtLogin = LoginItem.isEnabled }
                model.preferences.update { $0.launchAtLogin = newValue }
            }
        )
    }

    private var notificationsBinding: Binding<Bool> {
        Binding(
            get: { model.preferences.current.notificationsEnabled },
            set: { newValue in
                model.preferences.update { $0.notificationsEnabled = newValue }
            }
        )
    }

    private var hotKeyBinding: Binding<Bool> {
        Binding(
            get: { model.preferences.current.globalHotKeyEnabled },
            set: { newValue in
                model.preferences.update { $0.globalHotKeyEnabled = newValue }
            }
        )
    }

    private func label(for command: FlareCommand) -> String {
        switch command {
        case .refresh: return String(localized: "Refresh")
        case .openSettings: return String(localized: "Settings")
        case .addAccount: return String(localized: "Add account")
        case .filterAll: return String(localized: "Show all accounts")
        case .quit: return String(localized: "Quit FlareBar")
        case .openPanel: return String(localized: "Open panel")
        }
    }

    private static var versionString: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return "\(version) (\(build))"
    }
}
