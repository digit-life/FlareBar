import Foundation
import Observation

/// Phase 3 设置页持久化项。不含 token（token 只进 Keychain）。
public struct AppPreferences: Equatable, Sendable, Codable {
    /// nil = 列表显示全部账号。
    public var selectedAccountID: String?
    public var launchAtLogin: Bool
    public var notificationsEnabled: Bool
    public var globalHotKeyEnabled: Bool

    public static let `default` = AppPreferences(
        selectedAccountID: nil,
        launchAtLogin: false,
        notificationsEnabled: true,
        globalHotKeyEnabled: true
    )

    public init(
        selectedAccountID: String? = nil,
        launchAtLogin: Bool = false,
        notificationsEnabled: Bool = true,
        globalHotKeyEnabled: Bool = true
    ) {
        self.selectedAccountID = Self.normalized(selectedAccountID)
        self.launchAtLogin = launchAtLogin
        self.notificationsEnabled = notificationsEnabled
        self.globalHotKeyEnabled = globalHotKeyEnabled
    }

    public var filter: AccountFilter {
        get {
            if let id = selectedAccountID { return .account(id) }
            return .all
        }
        set {
            switch newValue {
            case .all: selectedAccountID = nil
            case .account(let id): selectedAccountID = id
            }
        }
    }

    enum CodingKeys: String, CodingKey {
        case selectedAccountID, launchAtLogin, notificationsEnabled, globalHotKeyEnabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        selectedAccountID = Self.normalized(try c.decodeIfPresent(String.self, forKey: .selectedAccountID))
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
        notificationsEnabled = try c.decodeIfPresent(Bool.self, forKey: .notificationsEnabled) ?? true
        globalHotKeyEnabled = try c.decodeIfPresent(Bool.self, forKey: .globalHotKeyEnabled) ?? true
    }

    static func normalized(_ id: String?) -> String? {
        guard let id else { return nil }
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

public protocol PreferenceStore: AnyObject {
    func load() -> AppPreferences
    func save(_ prefs: AppPreferences)
}

public final class InMemoryPreferenceStore: PreferenceStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: AppPreferences?

    public init(_ seed: AppPreferences? = nil) {
        stored = seed
    }

    public func load() -> AppPreferences {
        lock.lock()
        defer { lock.unlock() }
        return stored ?? .default
    }

    public func save(_ prefs: AppPreferences) {
        lock.lock()
        stored = prefs
        lock.unlock()
    }
}

public final class UserDefaultsPreferenceStore: PreferenceStore, @unchecked Sendable {
    public static let key = "flarebar.preferences"
    private let defaults: UserDefaults

    /// 生产走 `AppStorageContainer.defaults`；测试注入临时 suite。
    public init(defaults: UserDefaults = AppStorageContainer.defaults) {
        self.defaults = defaults
    }

    public func load() -> AppPreferences {
        guard let data = defaults.data(forKey: Self.key) else { return .default }
        return (try? JSONDecoder().decode(AppPreferences.self, from: data)) ?? .default
    }

    public func save(_ prefs: AppPreferences) {
        guard let data = try? JSONEncoder().encode(prefs) else { return }
        defaults.set(data, forKey: Self.key)
    }
}

@MainActor
@Observable
public final class PreferencesController {
    private let store: PreferenceStore
    public private(set) var current: AppPreferences

    public init(store: PreferenceStore) {
        self.store = store
        self.current = store.load()
    }

    /// 持久化之后、与旧值不等时回调。副作用（热键 / 通知授权 / 登录项）由 App 侧 adapter 翻译。
    public var onChanged: ((AppPreferences, AppPreferences) -> Void)?

    public func update(notify: Bool = true, _ mutate: (inout AppPreferences) -> Void) {
        let old = current
        mutate(&current)
        current.selectedAccountID = AppPreferences.normalized(current.selectedAccountID)
        store.save(current)
        if notify, old != current {
            onChanged?(old, current)
        }
    }
}
