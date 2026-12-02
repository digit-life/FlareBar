import AppKit
import Carbon
import FlareCore

/// 全局热键（不走 Accessibility）。仅注册 ShortcutCatalog.globalOpenPanel。
@MainActor
final class CarbonHotKeyMonitor {
    static let shared = CarbonHotKeyMonitor()

    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    var onPressed: (() -> Void)?
    private(set) var isRegistered = false

    @discardableResult
    func register(_ chord: KeyChord) -> Bool {
        unregister()
        guard let keyCode = Self.keyCode(for: chord.key) else { return false }
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        let installed = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, userData in
                guard let userData else { return noErr }
                let monitor = Unmanaged<CarbonHotKeyMonitor>.fromOpaque(userData).takeUnretainedValue()
                DispatchQueue.main.async { monitor.onPressed?() }
                return noErr
            },
            1,
            &spec,
            userData,
            &handlerRef
        )
        guard installed == noErr else { return false }

        let hotKeyID = EventHotKeyID(signature: OSType(0x464C4252), id: 1) // 'FLBR'
        let status = RegisterEventHotKey(
            keyCode,
            Self.carbonModifiers(chord),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        isRegistered = status == noErr
        if !isRegistered { unregister() }
        return isRegistered
    }

    func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let handlerRef {
            RemoveEventHandler(handlerRef)
            self.handlerRef = nil
        }
        isRegistered = false
    }

    private static func keyCode(for key: String) -> UInt32? {
        switch key.lowercased() {
        case "f": return UInt32(kVK_ANSI_F)
        default: return nil
        }
    }

    private static func carbonModifiers(_ chord: KeyChord) -> UInt32 {
        var modifiers: UInt32 = 0
        if chord.commandKey { modifiers |= UInt32(cmdKey) }
        if chord.shift { modifiers |= UInt32(shiftKey) }
        if chord.option { modifiers |= UInt32(optionKey) }
        if chord.control { modifiers |= UInt32(controlKey) }
        return modifiers
    }
}
