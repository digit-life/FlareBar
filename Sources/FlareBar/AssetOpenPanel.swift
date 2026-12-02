import AppKit
import UniformTypeIdentifiers

/// 直传资源选择器：文件夹 / 文件 / zip。popover 与详情 NSPanel 都是 nonactivating，
/// 打开前必须激活应用，并把 transient popover 临时改成 applicationDefined，避免失焦关闭。
enum AssetOpenPanel {
    @MainActor
    static func run(protectingPopover popover: NSPopover?) -> [URL] {
        NSApp.activate(ignoringOtherApps: true)
        let previousBehavior = popover?.behavior
        popover?.behavior = .applicationDefined
        defer {
            if let previousBehavior {
                popover?.behavior = previousBehavior
            }
        }

        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        panel.allowedContentTypes = [.item, .folder, .zip]
        panel.message = String(localized: "Choose a folder, files, or a zip")
        panel.prompt = String(localized: "Choose")
        guard panel.runModal() == .OK else { return [] }
        return panel.urls
    }
}
