/// 偏好 diff 后要做的系统副作用。App 侧 adapter 翻译为热键 / 通知授权 / 登录项。
public enum PreferenceEffect: Equatable, Sendable {
    case syncHotKey
    case requestNotificationAuthorization
    case applyLoginItem(Bool)
}

public enum PreferenceEffects {
    /// 稳定顺序：热键 → 通知授权 → 登录项。账号过滤变化不产生效果。
    public static func effects(old: AppPreferences, new: AppPreferences) -> [PreferenceEffect] {
        var result: [PreferenceEffect] = []
        if old.globalHotKeyEnabled != new.globalHotKeyEnabled {
            result.append(.syncHotKey)
        }
        if old.notificationsEnabled != new.notificationsEnabled, new.notificationsEnabled {
            result.append(.requestNotificationAuthorization)
        }
        if old.launchAtLogin != new.launchAtLogin {
            result.append(.applyLoginItem(new.launchAtLogin))
        }
        return result
    }
}
