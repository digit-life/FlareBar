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

struct SettingsView: View {
    var model: AppModel
    @State private var pendingRevoke: String?
    var body: some View {
        Form {
            Section("Accounts") {
                if let restoring = model.tokenOnboarding.restoringNotice {
                    Text(restoring)
                        .foregroundStyle(.secondary)
                }
                ForEach(model.accounts.accounts, id: \.account.id) { stored in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(stored.account.name)
                            Text(stored.account.id)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if let copy = model.tokenOnboarding.settingsInvalidCopyByAccountID[stored.account.id] {
                                Text(copy)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }
                        }
                        Spacer()
                        Button("Revoke", role: .destructive) {
                            pendingRevoke = stored.account.id
                        }
                    }
                }

                TokenEntryForm(model: model, guidance: model.tokenOnboarding.settingsFormGuidance)

                if let revokeFailure = model.revokeFailureMessage {
                    // 撤销时 Keychain 删除失败：明确告诉用户撤销没有完全生效，而不是假装成功
                    Text(revokeFailure)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Section("Launch & Notifications") {
                Toggle("Launch at login", isOn: launchAtLoginBinding)
                if let loginError = model.loginItemError {
                    Text(loginError).font(.caption).foregroundStyle(.red)
                }
                Toggle("Deployment notifications", isOn: notificationsBinding)
                if let caption = NotificationSettingsPresentation.blockedCaption(
                    enabled: model.preferences.current.notificationsEnabled,
                    authorization: model.notificationAuthorization
                ) {
                    // 应用里开着、系统里关着：不说的话用户会以为有通知
                    Text(caption).font(.caption).foregroundStyle(.red)
                    Link(
                        NotificationSettingsPresentation.openSystemSettingsTitle,
                        destination: NotificationSettingsPresentation.systemSettingsURL(
                            bundleID: Bundle.main.bundleIdentifier
                        )
                    )
                    .font(.caption)
                }
            }

            Section("Shortcuts") {
                Toggle("Global hotkey (\(ShortcutCatalog.globalOpenPanel.display))", isOn: hotKeyBinding)
                if model.hotKeyRegistrationFailed {
                    Text("Global hotkey registration failed; \(ShortcutCatalog.globalOpenPanel.display) may already be in use.")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                ForEach(ShortcutCatalog.panel, id: \.command) { item in
                    LabeledContent(label(for: item.command), value: item.chord.display)
                }
                Text("Panel shortcuts work while the panel is open and is the key window.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("About") {
                LabeledContent("Version", value: Self.versionString)
                LabeledContent("Bundle ID", value: Bundle.main.bundleIdentifier ?? "—")
                Link("GitHub repository", destination: ProjectLinks.repository)
                Link("Report an issue / suggest one", destination: ProjectLinks.newIssue)
                Text("FlareBar is an independent open-source project (MIT License), not affiliated with or endorsed by Cloudflare, Inc. Cloudflare and Cloudflare Pages are trademarks of Cloudflare, Inc.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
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
        case .quit: return String(localized: "Quit")
        case .openPanel: return String(localized: "Open panel")
        }
    }


    private static var versionString: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return "\(version) (\(build))"
    }

}
