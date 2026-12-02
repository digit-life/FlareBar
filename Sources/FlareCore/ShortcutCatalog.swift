import Foundation

/// 面板快捷键与全局唤起热键的命令表。菜单按钮从这里取 chord，避免和 Settings 展示分叉。
public enum FlareCommand: String, Sendable, CaseIterable {
    case refresh
    case openSettings
    case addAccount
    case quit
    case filterAll
    case openPanel
}

public struct KeyChord: Equatable, Sendable, Hashable {
    public var key: String
    public var commandKey: Bool
    public var shift: Bool
    public var option: Bool
    public var control: Bool

    public init(
        key: String,
        commandKey: Bool = false,
        shift: Bool = false,
        option: Bool = false,
        control: Bool = false
    ) {
        self.key = key
        self.commandKey = commandKey
        self.shift = shift
        self.option = option
        self.control = control
    }

    /// 菜单栏展示用（⌃⌥⇧⌘K）。
    public var display: String {
        var s = ""
        if control { s += "⌃" }
        if option { s += "⌥" }
        if shift { s += "⇧" }
        if commandKey { s += "⌘" }
        s += key == "," ? "," : key.uppercased()
        return s
    }
}

public enum ShortcutCatalog {
    /// 面板成为 key 时生效的本地快捷键。
    public static let panel: [(command: FlareCommand, chord: KeyChord)] = [
        (.refresh, KeyChord(key: "r", commandKey: true)),
        (.openSettings, KeyChord(key: ",", commandKey: true)),
        (.addAccount, KeyChord(key: "n", commandKey: true)),
        (.filterAll, KeyChord(key: "0", commandKey: true)),
        (.quit, KeyChord(key: "q", commandKey: true)),
    ]

    /// 全局唤起面板：⌃⌥F。不占用 ⌘⇧F（系统全屏）或 ⌘Space。
    public static let globalOpenPanel = KeyChord(key: "f", option: true, control: true)

    public static func chord(for command: FlareCommand) -> KeyChord? {
        if command == .openPanel { return globalOpenPanel }
        return panel.first(where: { $0.command == command })?.chord
    }

    public static func command(matching chord: KeyChord) -> FlareCommand? {
        if chord == globalOpenPanel { return .openPanel }
        return panel.first(where: { $0.chord == chord })?.command
    }
}
