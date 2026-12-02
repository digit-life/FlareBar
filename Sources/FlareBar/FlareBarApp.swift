import AppKit
import Carbon.HIToolbox
import Observation
import SwiftUI
import UserNotifications
import FlareCore
import FlareWidgetShared


/// 菜单栏应用主体：NSStatusItem 火焰图标（内芯 = 部署状态色）+ NSPopover 面板。
/// 不用 MenuBarExtra：自定义着色图标布局不可控，且 Phase 1b 的 NSPanel 详情需要 popover/panel 生命周期事件驱动轮询档位。
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    static weak var shared: AppDelegate?

    private var statusItem: NSStatusItem?
    private var statusAppearanceObservation: NSKeyValueObservation?
    private let popover = NSPopover()
    private var detailPanel: ProjectDetailPanel?
    /// 状态栏图标不在任何屏上（刘海遮挡/无窗口）时的兜底锚点窗口。
    private var popoverAnchor: NSPanel?
    /// popover 显示期间的本地按键监视器：↑ / ↓ 移动列表高亮，Return 打开。关闭时移除。
    private var listKeyMonitor: Any?
    /// 首次启动无 token 自动弹出任务；用户主动打开面板/设置/详情后取消，避免重复弹出。
    private var launchPopoverTask: Task<Void, Never>?
    /// 启动自动弹出期间临时保护 `.transient` 的恢复任务。
    private var launchTransientRestoreTask: Task<Void, Never>?
    let model: AppModel

    init(model: AppModel = AppModel()) {
        self.model = model
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NotificationPoster.configure(delegate: self)
        model.start()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        LegacyMCPCleanup.removeFromApplicationSupport()
        AppDelegate.shared = self
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        refreshStatusIcon()
        // 菜单栏深浅随系统外观/壁纸变化；火焰色按按钮实际 appearance 解析，变化时重画。
        statusAppearanceObservation = item.button?.observe(\.effectiveAppearance) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.refreshStatusIcon() }
        }
        item.button?.target = self
        item.button?.action = #selector(togglePopover(_:))

        popover.behavior = .transient
        popover.contentSize = NSSize(width: 340, height: 360)
        popover.contentViewController = NSHostingController(rootView: MenuContentView(model: model))
        popover.delegate = self

        model.openDetail = { [weak self] project, accountID in
            self?.showDetail(project: project, accountID: accountID)
        }
        model.showProjectList = { [weak self] in
            self?.detailPanel?.orderOut(nil)
            self?.showPopover()
        }
        model.presentAssetPicker = { [weak self] in
            AssetOpenPanel.run(protectingPopover: self?.popover)
        }
        model.openSettings = { [weak self] in self?.openSettings() }
        model.presentAlert = { [weak self] message in
            self?.presentNavigationError(message)
        }
        model.preferences.onChanged = { [weak self] old, new in
            guard let self else { return }
            PreferenceChangeAdapter.apply(old: old, new: new, model: self.model) {
                self.syncHotKey()
            }
        }
        observeStatusColor()
        syncHotKey()
        model.start()
        // 首次使用（没有任何已保存的 token）：启动后直接弹出面板，露出录入引导。
        // LSUIElement 应用没有 Dock 图标和窗口，否则新用户启动后看不到任何反馈。
        launchPopoverTask = Task { [weak self] in
            guard let self else { return }
            await self.model.waitUntilRestored()
            guard !Task.isCancelled, !self.model.accounts.hasAnyToken else { return }
            await self.showPopoverAtLaunch()
        }
    }


    /// 上传进行中退出要确认：所有退出路径（面板的 Quit、⌘Q、主菜单）都经 NSApp.terminate 走到这里。
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let warning = UploadPresentation.quitWarning(uploads: model.uploads) else { return .terminateNow }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = warning.title
        alert.informativeText = warning.message
        alert.alertStyle = .warning
        alert.addButton(withTitle: warning.stayButton)   // 第一个按钮是默认按钮：Return = 继续上传
        alert.addButton(withTitle: warning.quitButton)
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        launchPopoverTask?.cancel()
        launchTransientRestoreTask?.cancel()
        CarbonHotKeyMonitor.shared.unregister()
        removeListKeyMonitor()
        model.cancelCreateProject()
        model.stop()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.last else { return }
        if let reference = ProjectReference(url: url) {
            Task { await model.openProject(reference) }
        } else {
            showPopover()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPopover()
        return true
    }

    func presentNavigationError(_ message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "FlareBar"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.runModal()
    }


    @objc private func togglePopover(_ sender: Any?) {
        launchPopoverTask?.cancel()
        if popover.isShown {
            popover.performClose(sender)
        } else {
            showPopover()
        }
    }

    /// 首次启动无 token 自动弹出：等待状态栏按钮窗口上屏就绪，并在启动切焦稳定前临时保护 `.transient`，
    /// 避免冷启动瞬间因焦点过渡或按钮窗口尚未完成布局而把面板吞掉。
    private func showPopoverAtLaunch() async {
        for _ in 0..<40 {
            guard !Task.isCancelled, !popover.isShown, detailPanel?.isVisible != true else { return }
            if let button = statusItem?.button,
               let window = button.window,
               PopoverPlacement.screenIndex(
                   for: window.convertToScreen(button.convert(button.bounds, to: nil)),
                   screenFrames: NSScreen.screens.map(\.frame)
               ) != nil
            {
                break
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        // 给 AppKit 一拍完成启动激活与菜单栏布局，避免首个 run loop 的焦点切换收起面板
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled, !popover.isShown, detailPanel?.isVisible != true,
              !model.accounts.hasAnyToken else { return }
        showPopover(protectLaunchTransient: true)
    }

    /// 面板贴着菜单栏图标展开。先激活再定位：激活引起的二次布局不再把面板挪走。
    /// 图标屏幕矩形经 button.window.convertToScreen 得出；AppKit 自行定位失准（多显示器/刘海屏）时显式纠正。
    func showPopover(protectLaunchTransient: Bool = false) {
        if !protectLaunchTransient {
            launchPopoverTask?.cancel()
        }
        NSApp.activate(ignoringOtherApps: true)
        guard !popover.isShown else { return }
        if protectLaunchTransient {
            // 启动过渡期临时改为 .applicationDefined，避免启动切焦立即关闭 popover；稳定后恢复 .transient。
            launchTransientRestoreTask?.cancel()
            popover.behavior = .applicationDefined
        }
        let screens = NSScreen.screens
        var shown = false
        if let button = statusItem?.button, let window = button.window {
            let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
            if let index = PopoverPlacement.screenIndex(for: anchor, screenFrames: screens.map(\.frame)) {
                popoverAnchor?.orderOut(nil)
                popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
                pinPopover(to: anchor, on: screens[index])
                shown = true
            }
        }
        if !shown {
            let mouse = NSEvent.mouseLocation
            if let screen = screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main {
                let anchor = PopoverPlacement.fallbackAnchor(visibleFrame: screen.visibleFrame)
                let panel = popoverAnchor ?? makePopoverAnchor()
                popoverAnchor = panel
                panel.setFrame(anchor, display: false)
                panel.orderFrontRegardless()
                if let view = panel.contentView {
                    popover.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
                    pinPopover(to: anchor, on: screen)
                    shown = true
                }
            }
        }
        guard shown else {
            if protectLaunchTransient { popover.behavior = .transient }
            return
        }
        if protectLaunchTransient {
            NSApp.activate(ignoringOtherApps: true)
            popover.contentViewController?.view.window?.makeKeyAndOrderFront(nil)
            launchTransientRestoreTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(600))
                guard let self, !Task.isCancelled else { return }
                self.popover.behavior = .transient
            }
        }
    }

    /// AppKit 已贴好（顶边挨着图标、图标在面板水平范围内）就不动，保留箭头对位；否则按图标屏幕坐标重放。
    private func pinPopover(to anchor: NSRect, on screen: NSScreen) {
        guard let window = popover.contentViewController?.view.window else { return }
        let frame = window.frame
        let attached = abs(frame.maxY - min(anchor.minY, screen.visibleFrame.maxY)) <= 8
            && frame.minX <= anchor.midX && anchor.midX <= frame.maxX
            && screen.frame.contains(frame)
        guard !attached else { return }
        let origin = PopoverPlacement.origin(
            windowSize: frame.size, anchor: anchor, visibleFrame: screen.visibleFrame
        )
        window.setFrameOrigin(origin)
    }

    private func makePopoverAnchor() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .transient]
        return panel
    }

    func openSettings() {
        launchPopoverTask?.cancel()
        SettingsWindowController.show(model: model)
    }

    private func syncHotKey() {
        if model.preferences.current.globalHotKeyEnabled {
            CarbonHotKeyMonitor.shared.onPressed = { [weak self] in
                // 与点状态栏图标同一条路径：已开则收起，未开则打开
                self?.togglePopover(nil)
            }
            if !CarbonHotKeyMonitor.shared.register(ShortcutCatalog.globalOpenPanel) {
                model.hotKeyRegistrationFailed = true
            } else {
                model.hotKeyRegistrationFailed = false
            }
        } else {
            CarbonHotKeyMonitor.shared.unregister()
            model.hotKeyRegistrationFailed = false
        }
    }

    // MARK: 状态图标随 worst-status / 凭据态重绘

    private func refreshStatusIcon() {
        guard let button = statusItem?.button else { return }
        button.image = FlareMark.statusImage(status: model.healthStatus, appearance: button.effectiveAppearance)
        button.toolTip = AppHealth.tooltip(accounts: model.accounts, projects: model.projects)
        button.setAccessibilityLabel("FlareBar")
    }

    private func observeStatusColor() {
        withObservationTracking {
            _ = model.healthStatus
            // 同色时项目数 / 需关注数仍可能变（例如又多一个已部署项目），要跟着刷新 tooltip。
            _ = AppHealth.tooltip(accounts: model.accounts, projects: model.projects)
        } onChange: {
            Task { @MainActor in
                self.refreshStatusIcon()
                self.observeStatusColor()
            }
        }
    }

    // MARK: 面板开闭 → 轮询档位（两档轮询的面板态输入）

    func popoverWillShow(_ notification: Notification) {
        model.panelOpen = true
        installListKeyMonitor()
    }

    func popoverDidClose(_ notification: Notification) {
        launchTransientRestoreTask?.cancel()
        launchTransientRestoreTask = nil
        popover.behavior = .transient
        model.acknowledgeTokenAdmission()
        removeListKeyMonitor()
        model.highlightedProject = nil
        popoverAnchor?.orderOut(nil)
        // 详情面板可见时 popover 被顶掉不算「面板全关」
        if detailPanel?.isVisible != true { model.panelOpen = false }
    }

    // MARK: 项目列表键盘导航

    /// 行是纯 Text + 手势（不是 Button，见工程日志的渲染提速），SwiftUI 焦点系统够不着它们；
    /// 所以在 AppKit 层处理：只认发给 popover 窗口的 ↑ / ↓ / Return，且文本框在编辑时完全放行。
    private func installListKeyMonitor() {
        guard listKeyMonitor == nil else { return }
        listKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // 本地监视器在主线程回调。NSEvent 不是 Sendable：先取出需要的三个值，再进 MainActor 隔离的处理函数。
            let keyCode = Int(event.keyCode)
            let modifiers = event.modifierFlags
            let windowNumber = event.windowNumber
            let handled = MainActor.assumeIsolated {
                self?.handleListKey(keyCode: keyCode, modifiers: modifiers, windowNumber: windowNumber) ?? false
            }
            return handled ? nil : event
        }
    }

    private func removeListKeyMonitor() {
        if let listKeyMonitor {
            NSEvent.removeMonitor(listKeyMonitor)
        }
        listKeyMonitor = nil
    }

    /// 返回 true = 已处理（监视器吞掉这次按键）；false = 不归这里管，事件照常分发。
    private func handleListKey(keyCode: Int, modifiers: NSEvent.ModifierFlags, windowNumber: Int) -> Bool {
        guard popover.isShown,
              let window = popover.contentViewController?.view.window,
              window.windowNumber == windowNumber,
              // 文本框（token 输入 / 新建项目表单）在编辑：方向键与 Return 归它
              !(window.firstResponder is NSText),
              // 新建项目表单显示时列表不在屏上
              model.pendingCreate == nil,
              // 带修饰键的组合（⌘R、⌘, 等面板快捷键）不归这里
              modifiers.intersection([.command, .control, .option]).isEmpty
        else { return false }
        switch keyCode {
        case kVK_DownArrow:
            model.moveHighlight(by: 1)
            return true
        case kVK_UpArrow:
            model.moveHighlight(by: -1)
            return true
        case kVK_Return, kVK_ANSI_KeypadEnter:
            return model.openHighlightedProject()
        default:
            return false
        }
    }

    // MARK: 详情 NSPanel（Phase 1b）

    private func showDetail(project: PagesProject, accountID: String) {
        popover.performClose(nil)
        let panel: ProjectDetailPanel
        if let existing = detailPanel {
            panel = existing
        } else {
            panel = ProjectDetailPanel(model: model)
            panel.delegate = self
            detailPanel = panel
        }
        guard let button = statusItem?.button else { return }
        // button.frame 是状态条窗口内容坐标；setFrameOrigin 吃屏幕坐标，必须先 convertToScreen
        let screenRect = button.window?.convertToScreen(button.convert(button.bounds, to: nil)) ?? .zero
        panel.show(relativeToScreenRect: screenRect)
    }
}

extension AppDelegate: CloseKeyWindowAction, NSMenuItemValidation {
    private var closableKeyWindow: NSWindow? {
        // 只认应用管理的设置窗口和详情面板；不回退到后台的 mainWindow。
        guard let window = NSApp.keyWindow,
              window === detailPanel || window.windowController is SettingsWindowController
        else { return nil }
        return window
    }

    func closeKeyWindow(_ sender: Any?) {
        closableKeyWindow?.performClose(sender)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action != #selector(closeKeyWindow(_:)) || closableKeyWindow != nil
    }
}

extension AppDelegate: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        // 只处理详情 NSPanel：设置窗有自己的 delegate，但防护误绑。
        guard (notification.object as AnyObject?) === detailPanel else { return }
        // 面板全关：会话 close（详情 + draft + 待确认回滚/重试），轮询回 60s 档。
        model.session.close()
        model.panelOpen = false
    }
}

private struct UncheckedSendableBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let action = response.actionIdentifier
        let payloadJSON = response.notification.request.content.userInfo[DeploymentNotice.payloadUserInfoKey] as? String
        let done = UncheckedSendableBox(completionHandler)
        Task { @MainActor in
            await self.handleNotification(actionIdentifier: action, payloadJSON: payloadJSON)
            done.value()
        }
    }

    private func handleNotification(actionIdentifier: String, payloadJSON: String?) async {
        // dismiss 是 UN 语义（FlareCore 不 import UserNotifications），守卫留在 adapter、seam 之前短路。
        guard actionIdentifier != UNNotificationDismissActionIdentifier else { return }
        guard let intent = ExternalIntentRouter.resolve(actionIdentifier: actionIdentifier, payloadJSON: payloadJSON) else {
            showPopover()
            return
        }
        await model.routeExternal(intent)
    }

}


// MARK: - 应用模型：组装数据层，驱动状态点与面板

@MainActor
@Observable
final class AppModel {
    let accounts: AccountStore
    let accountScope: AccountScope
    let projects: ProjectStore
    let session: ProjectSession
    var deployments: DeploymentStore { session.deployments }
    var uploads: UploadStore { session.uploads }
    let pages: PagesOperations
    let preferences: PreferencesController
    let cloudflare: any CloudflareAPI & DirectUploadAPI
    private var engine: PollingEngine?
    /// 防止 willFinish + didFinish 重复挂 restore 后 hook。
    private var didHookAfterRestore = false
    private var snapshotPublisher: WidgetSnapshotPublisher?
    /// 外部意图（Widget 深链 / 通知）唯一路由：代际、凭据判定、网络、入账本都在 seam 之后。
    private let router: ExternalIntentRouter
    /// 部署通知政策：ingest / handle 在 FlareCore，UN adapter 在本 target。
    private let notices: DeploymentNoticeCenter

    /// 面板态：popover 与详情 NSPanel 任一可见即为 open；轮询引擎读取。
    /// 变化即打断当前档位睡眠（关闭档 60s 中打开面板 → 立即进详情节奏，不等睡眠到期）。
    var panelOpen = false {
        didSet {
            guard panelOpen != oldValue else { return }
            engine?.wake()
        }
    }
    /// ProjectRow 点击回调（AppDelegate 注入，负责 NSPanel 创建与展示）。
    var openDetail: ((PagesProject, String) -> Void)?
    /// 详情返回列表（AppDelegate：收起 NSPanel、重开 popover）。
    var showProjectList: (() -> Void)?
    /// NSOpenPanel；打开前激活应用，避免 nonactivating 面板失焦关闭。
    var presentAssetPicker: (() -> [URL])?
    var openSettings: (() -> Void)?
    var presentAlert: ((String) -> Void)?
    var hotKeyRegistrationFailed = false
    var loginItemError: String?
    /// 最近一次撤销的 Keychain 删除失败文案（nil = 撤销生效或未撤销过）。设置页 Accounts 区红字展示。
    var revokeFailureMessage: String?
    /// 系统的通知授权状态（设置页据此提示「系统里已关闭」）。由 `refreshNotificationAuthorization()` 刷新。
    var notificationAuthorization: NotificationAuthorization = .notDetermined
    struct PendingCreate {
        let id = UUID()
        var urls: [URL]
        var name: String
        var accountID: String
        var productionBranch: String
        var isScanning = true
        var scanned: PagesOperations.ScannedSite?
        var scanError: String?
    }
    var pendingCreate: PendingCreate?
    private var createScanTask: Task<Void, Never>?
    var createError: String?
    var isCreatingProject = false
    /// 最近一次 token 验证的接入结果。成功确认在承载它的面板 / 设置窗口关闭后收起（`acknowledgeTokenAdmission`）。
    var lastTokenAdmission: TokenAdmission?
    /// 项目列表当前的键盘高亮（↑ / ↓ 移动，Return 打开）。面板关闭时清空。鼠标悬停是行自己的视觉状态，不走这里。
    var highlightedProject: MenuListItem?

    var tokenOnboarding: TokenOnboardingSnapshot {
        TokenOnboarding.snapshot(
            accounts: accounts,
            projects: projects,
            admission: lastTokenAdmission,
            selectedAccountID: deployments.selection?.accountID
        )
    }


    var accountFilter: AccountFilter { preferences.current.filter }

    init(
        api: any CloudflareAPI & DirectUploadAPI = CloudflareClient(pageHintsDefaults: AppStorageContainer.defaults),
        tokenStore: TokenStore = KeychainTokenStore(),
        preferenceStore: PreferenceStore = UserDefaultsPreferenceStore()
    ) {
        self.cloudflare = api
        let accountStore = AccountStore(tokenStore: tokenStore, api: api)
        accounts = accountStore
        projects = ProjectStore()
        let preferenceController = PreferencesController(store: preferenceStore)
        preferences = preferenceController
        accountScope = AccountScope(
            store: accountStore,
            readFilter: { preferenceController.current.filter },
            writeFilter: { filter in preferenceController.update { $0.filter = filter } }
        )
        session = ProjectSession(deployments: DeploymentStore(api: api, accounts: accountStore))
        engine = PollingEngine(api: api, accounts: accountStore, projects: projects, deployments: session.deployments)
        pages = PagesOperations(
            projects: projects, uploads: session.uploads, deployments: session.deployments,
            accounts: accountStore, api: api
        )
        router = ExternalIntentRouter(
            accounts: accountStore,
            projects: projects,
            api: api,
            pages: pages
        )
        let notices = DeploymentNoticeCenter(
            delivery: UserNotificationDeploymentDelivery(),
            notificationsEnabled: { [preferences] in preferences.current.notificationsEnabled }
        )
        self.notices = notices
        projects.onProjectsCommitted = { [notices] accountID, projects in
            notices.ingest(accountID: accountID, projects: projects)
        }
        projects.onAccountCleared = { [notices] accountID in
            notices.forget(accountID: accountID)
        }
        projects.onReset = { [notices] in
            notices.forgetAll()
        }
        pages.onRefresh = { [weak self] in self?.refreshNow() }
        session.uploads.onFinish = { [weak self] completion in
            guard let self else { return }
            self.notices.handle(completion)
            if case .succeeded = completion.phase { self.refreshNow() }
        }
        router.setWaitUntilRestored { [weak self] in
            await self?.waitUntilRestored()
        }
    }

    // MARK: 拖拽直传（Phase 2a）

    /// 重新读取系统的通知授权状态：设置窗口出现、应用回到前台、申请授权有结果之后调用。
    func refreshNotificationAuthorization() {
        NotificationPoster.authorization { [weak self] status in
            self?.notificationAuthorization = status
        }
    }

    /// 只有用户开着「部署完成/失败通知」时才触发系统授权弹窗。
    private func requestNotificationAuthorizationIfEnabled() {
        guard preferences.current.notificationsEnabled else { return }
        NotificationPoster.requestAuthorizationIfNeeded { [weak self] in
            self?.refreshNotificationAuthorization()
        }
    }

    /// 拖放入口：PagesOperations.stage 在后台只扫一次，Draft（含临时目录）进 UploadStore 等确认。
    func prepareDrop(urls: [URL]) {
        guard let project = deployments.selectedProject, let selection = deployments.selection else { return }
        requestNotificationAuthorizationIfEnabled()
        Task {
            // busy：活跃上传期间 dropDestination 常开，新拖入静默忽略。
            // 被取代（再次拖入 / 换项目）抛 CancellationError，同样静默。
            // 扫描失败已由 stage 写入 draftError，拖放区呈现。
            _ = try? await pages.stage(urls: urls, accountID: selection.accountID, project: project)
        }
    }

    func pickAssetsForUpload() {
        let urls = presentAssetPicker?() ?? []
        guard !urls.isEmpty else { return }
        prepareDrop(urls: urls)
    }

    func pickAssetsForCreate() {
        let urls = presentAssetPicker?() ?? []
        guard !urls.isEmpty else { return }
        beginCreateProject(urls: urls)
    }

    /// 返回 false = 没有可用账号，拖入不被接受。
    @discardableResult
    func beginCreateProject(urls: [URL]) -> Bool {
        guard !urls.isEmpty, let account = accountScope.defaultForCreate(filter: accountFilter) else { return false }
        requestNotificationAuthorizationIfEnabled()
        createScanTask?.cancel()
        pendingCreate?.scanned?.cleanup()
        createError = nil
        let draft = PendingCreate(
            urls: urls,
            name: PagesProjectName.suggested(from: urls),
            accountID: account.account.id,
            productionBranch: "main"
        )
        let createID = draft.id
        pendingCreate = draft
        // 后台预扫描：拿到文件数/体积/80% 预警；扫描失败直接在表单报错，绝不发起建项目请求。
        createScanTask = Task { [weak self] in
            guard let self else { return }
            do {
                let scanned = try await self.pages.scanSiteForCreate(urls: urls)
                guard !Task.isCancelled, self.pendingCreate?.id == createID else {
                    scanned.cleanup()
                    return
                }
                self.pendingCreate?.isScanning = false
                self.pendingCreate?.scanned = scanned
                self.pendingCreate?.scanError = nil
            } catch is CancellationError {
                return
            } catch {
                guard self.pendingCreate?.id == createID else { return }
                self.pendingCreate?.isScanning = false
                self.pendingCreate?.scanError = ErrorPresentation.action(error)
            }
        }
        return true
    }

    func cancelCreateProject() {
        createScanTask?.cancel()
        createScanTask = nil
        pendingCreate?.scanned?.cleanup()
        pendingCreate = nil
        createError = nil
        isCreatingProject = false
    }

    func updatePendingCreate(name: String, accountID: String, productionBranch: String) {
        guard var pending = pendingCreate else { return }
        pending.name = name
        pending.accountID = accountID
        pending.productionBranch = productionBranch
        pendingCreate = pending
    }

    func confirmCreateProject() {
        guard let pending = pendingCreate, !isCreatingProject, !pending.isScanning, pending.scanError == nil else { return }
        isCreatingProject = true
        createError = nil
        let urls = pending.urls
        let name = pending.name
        let accountID = pending.accountID
        let productionBranch = pending.productionBranch
        let preScanned = pending.scanned
        Task {
            defer { isCreatingProject = false }
            do {
                _ = try await pages.createAndDeploy(
                    accountID: accountID,
                    name: name,
                    productionBranch: productionBranch,
                    urls: urls,
                    preScanned: preScanned,
                    onProjectCreated: { created, accountID in
                        // 创建成功后表单收起，preScanned 的临时目录所有权已转交 deploy，这里不 cleanup
                        createScanTask?.cancel()
                        createScanTask = nil
                        pendingCreate = nil
                        selectProject(created, accountID: accountID)
                    }
                )
            } catch is CancellationError {
                // 用户取消上传：面板横幅已展示，不再弹 alert
            } catch {
                presentCreateFailure(error)
            }
        }
    }

    /// 用户确认 branch 后走同一入口。confirmed 由 adapter 传入。
    /// 已落上传失败横幅的错误 `landed == true`，此处不再弹 modal。
    func startUpload(branch: String, confirmed: Bool = false) {
        guard let draft = uploads.draft else { return }
        Task {
            do {
                _ = try await self.pages.deploy(
                    draft: draft,
                    intent: .branch(branch),
                    confirmed: confirmed
                )
            } catch PagesOperationError.busy, PagesOperationError.confirmationRequired {
                return  // 忙碌 / 确认闸门：UI 侧静默（确认由上传区按钮重新发起）
            } catch {
                self.presentIfUnlanded(error)
            }
        }
    }

    func cancelUpload() {
        uploads.cancel()
    }

    func start() {
        engine?.start(panelState: { [weak self] in
            (self?.panelOpen ?? false) ? .open : .closed
        })
        guard !didHookAfterRestore else { return }
        didHookAfterRestore = true
        Task { [weak self] in
            guard let self else { return }
            await self.engine?.waitUntilRestored()
            let publisher = WidgetSnapshotPublisher(accounts: self.accounts, projects: self.projects)
            self.snapshotPublisher = publisher
            publisher.start()
        }
    }

    func waitUntilRestored() async {
        start()
        await engine?.waitUntilRestored()
    }

    func stop() {
        engine?.stop()
    }

    /// 手动立即刷新（面板内 Refresh / 录入 token / 部署完成）；面板开着时同步拉详情。
    func refreshNow() {
        guard let engine else { return }
        let fetchDetail = panelOpen
        Task { await engine.tick(fetchDetail: fetchDetail) }
    }

    /// 只刷新详情（选项目 / 切环境）。项目列表由轮询节奏维护，不为切 tab 再翻一遍全部账号。
    /// 请求在调用当下就发出，不排在主线程后续工作（建面板/布局）之后。
    func refreshDetailNow() {
        engine?.startDetailRefresh()
    }

    /// 撤销单个账号：Keychain 条目 + 内存账本 + 项目数据一并清理。
    /// Keychain 删除失败不静默：撤销未完全生效（下次启动账号可能回来），红字透到设置页。
    func revokeAccount(accountID: String) {
        session.invalidateAccount(accountID)
        revokeFailureMessage = accounts.revoke(accountID: accountID)
            .map { TokenOnboarding.revokeKeychainFailureMessage($0) }
        projects.clear(accountID: accountID)
        if accounts.credentialsBlocked { lastTokenAdmission = nil }
    }


    @discardableResult
    func addToken(_ raw: String) async throws -> [CloudflareAccount] {
        lastTokenAdmission = nil
        let connected = try await accounts.addToken(raw)
        // 录入成功：上一次「撤销未完全生效」的红字就此了结（Keychain 又能写了或条目已被接管）
        revokeFailureMessage = nil
        lastTokenAdmission = connected.isEmpty
            ? .emptyAccessibleAccounts
            : .connected(accountNames: connected.map(\.name))
        refreshNow()
        return connected
    }

    /// 菜单面板或设置窗口关闭时调用：接入成功的确认已经看过，收起；错误提示保留。
    func acknowledgeTokenAdmission() {
        lastTokenAdmission = lastTokenAdmission?.afterDismissal
    }

    /// 录入失败文案：account id 非法要点名；401/403/网络走 CloudflareError.userMessage。
    static func addTokenErrorMessage(_ error: Error) -> String {
        TokenOnboarding.addTokenErrorMessage(error)
    }

    func selectAccountFilter(_ filter: AccountFilter) {
        preferences.update { $0.filter = filter }
    }

    func perform(_ command: FlareCommand) {
        switch command {
        case .refresh: refreshNow()
        case .openSettings: openSettings?()
        case .addAccount: openSettings?()
        case .quit: NSApp.terminate(nil)
        case .filterAll: selectAccountFilter(.all)
        case .openPanel: break
        }
    }

    // MARK: 项目列表键盘高亮

    /// 列表里可见的行，顺序与 `ProjectListSection` 的渲染顺序一致：筛选后的账号 × 各账号的项目。
    private var visibleListItems: [MenuListItem] {
        accountScope.visible(filter: accountFilter).flatMap { stored in
            (projects.projectsByAccount[stored.account.id] ?? []).map {
                MenuListItem(accountID: stored.account.id, projectID: $0.id)
            }
        }
    }

    func moveHighlight(by offset: Int) {
        highlightedProject = MenuListNavigation.move(highlightedProject, by: offset, in: visibleListItems)
    }

    /// 打开高亮的项目。返回 false = 没有可打开的高亮（按键交还给系统）。
    @discardableResult
    func openHighlightedProject() -> Bool {
        guard let item = highlightedProject,
              let project = projects.projectsByAccount[item.accountID]?.first(where: { $0.id == item.projectID })
        else { return false }
        selectProject(project, accountID: item.accountID)
        return true
    }

    // MARK: 详情面板（Phase 1b）

    /// 点击项目行 → 选中并拉详情（AppDelegate 打开 NSPanel）。
    func selectProject(_ project: PagesProject, accountID: String) {
        session.open(project, accountID: accountID)
        // 先发请求（当前环境 + 另一环境预取），再建/显示面板：网络与面板构建重叠
        refreshDetailNow()
        engine?.startAlternateEnvironmentPrefetch()
        openDetail?(project, accountID)
        panelOpen = true
    }

    /// 详情 → 第一层列表：关会话（待确认回滚 / selection / 未确认 draft），轮询回列表档。
    func backToProjectList() {
        session.close()
        showProjectList?()
    }

    /// 双 tab 切环境：清空当前数据 + 立即拉取。
    func switchEnvironment(_ env: DeploymentEnvironment) {
        session.switchEnvironment(env)
        refreshDetailNow()
    }

    /// 外部意图入口：Widget 深链（flarebar://project）/ 文件打开。
    func openProject(_ reference: ProjectReference) async {
        await routeExternal(.openProject(reference))
    }

    /// 展开失败部署行时拉日志尾。资格 / 缓存 / 去重 / 凭据 / 代际 / 失效都在 DeploymentStore.requestLogs。
    func fetchLogsIfNeeded(for deployment: Deployment) {
        deployments.requestLogs(for: deployment)
    }

    // MARK: 回滚 / 重试（Phase 2b）

    /// 轮询刷新后的项目（canonical_deployment 随回滚/新生产部署变化）。
    /// `deployments.selectedProject` 只在点击行时写入，不能当资格判断的权威来源。
    var liveSelectedProject: PagesProject? {
        guard let selection = deployments.selection else { return nil }
        return projects.projectsByAccount[selection.accountID]?
            .first { $0.name == selection.projectName }
    }

    func requestRollback(_ deployment: Deployment) {
        guard let selection = deployments.selection,
              let project = liveSelectedProject else { return }
        let canonicalID = project.canonicalDeployment?.id
        guard DeploymentActions.canRollback(deployment, canonicalID: canonicalID) else { return }
        session.beginRollback(
            request: RollbackRequest(
                project: ProjectReference(accountID: selection.accountID, projectID: project.id),
                targetDeploymentID: deployment.id,
                expectedCanonicalID: canonicalID
            ),
            project: project,
            target: deployment
        )
    }

    /// 外部意图唯一执行入口（Widget 深链 / 通知解析结果共用）+ 路由结果的 AppKit 翻译：
    /// alert / openSettings / selectProject / activate。AppDelegate 从
    /// `ExternalIntentRouter.resolve` 拿到意图后也走这里。
    func routeExternal(_ intent: ExternalIntent) async {
        switch await router.handle(intent) {
        case .superseded:
            return
        case .projectReady(let project, let accountID):
            selectProject(project, accountID: accountID)
            NSApp.activate(ignoringOtherApps: true)
        case .rollbackReady(let request, let project, let target):
            // open() 会清 pendingRollback，必须先选再挂确认框
            selectProject(project, accountID: request.project.accountID)
            session.beginRollback(request: request, project: project, target: target)
            NSApp.activate(ignoringOtherApps: true)
        case .credentialUnavailable(let message, let needsSettings):
            presentAlert?(message)
            if needsSettings { openSettings?() }
        case .failed(let message):
            presentAlert?(message)
        }
    }

    func confirmRollback() {
        guard let pending = session.consumePendingRollback() else { return }
        let request = pending.request
        Task {
            do {
                _ = try await self.pages.rollback(request, confirmed: true)
            } catch PagesOperationError.busy {
                return
            } catch {
                self.presentIfUnlanded(error)
            }
        }
    }

    /// 重试失败的 Git 构建（新建部署）。二次确认由 UI 层负责。
    func retry(_ deployment: Deployment) {
        guard DeploymentActions.canRetry(deployment) else { return }
        guard let selection = deployments.selection else { return }
        Task {
            do {
                _ = try await self.pages.mutate(
                    operation: .retry,
                    projectName: selection.projectName,
                    accountID: selection.accountID,
                    deploymentID: deployment.id,
                    confirmed: true
                )
            } catch PagesOperationError.busy {
                return
            } catch {
                self.presentIfUnlanded(error)
            }
        }
    }

    /// Core 已把失败写进面板 / 横幅（`landed`）则不再弹 modal；否则弹 alert。
    private func presentIfUnlanded(_ error: Error) {
        guard let message = unlandedMessage(error) else { return }
        presentAlert?(message)
    }

    /// 新建表单路径：表单仍开着时落 `createError`，已切走（项目已建）才弹 alert。
    private func presentCreateFailure(_ error: Error) {
        guard let message = unlandedMessage(error) else { return }
        if pendingCreate != nil {
            createError = message
        } else {
            presentAlert?(message)
        }
    }

    private func unlandedMessage(_ error: Error) -> String? {
        if error is CancellationError { return nil }
        if let failure = error as? PagesOperationError, failure.landed { return nil }
        return ErrorPresentation.action(error)
    }


    // MARK: 状态点

    var healthStatus: HealthStatus {
        AppHealth.status(accounts: accounts, projects: projects)
    }
}
