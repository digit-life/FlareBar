import AppKit

/// 关闭命令由应用决定当前 key 窗口是否能关闭，不直接派发给 AppKit 窗口。
@MainActor
@objc public protocol CloseKeyWindowAction {
    func closeKeyWindow(_ sender: Any?)
}

/// LSUIElement 不显示菜单栏，但键盘快捷键仍走 `NSApp.mainMenu` 的菜单项派发：
/// Edit 项让 ⌘C/⌘V/⌘A 在文本框里生效，Close Window 将 ⌘W 派发给应用的关闭命令。
public enum MinimalMainMenu {
    @MainActor
    public static func make() -> NSMenu {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About FlareBar", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Close Window", action: #selector(CloseKeyWindowAction.closeKeyWindow(_:)), keyEquivalent: "w")
        appMenu.addItem(withTitle: "Quit FlareBar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        return mainMenu
    }

    @MainActor
    public static func install(on app: NSApplication) {
        app.mainMenu = make()
    }
}
