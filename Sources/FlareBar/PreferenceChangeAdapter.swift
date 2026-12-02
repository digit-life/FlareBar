import FlareCore

/// AppDelegate 适配：把偏好 diff 译成热键注册 / 通知授权 / 登录项。设置页只调 `update`。
@MainActor
enum PreferenceChangeAdapter {
    static func apply(
        old: AppPreferences,
        new: AppPreferences,
        model: AppModel,
        syncHotKey: () -> Void
    ) {
        for effect in PreferenceEffects.effects(old: old, new: new) {
            switch effect {
            case .syncHotKey:
                syncHotKey()
            case .requestNotificationAuthorization:
                NotificationPoster.requestAuthorizationIfNeeded { model.refreshNotificationAuthorization() }
            case .applyLoginItem(let enabled):
                do {
                    try LoginItem.apply(enabled)
                    model.loginItemError = nil
                } catch {
                    model.loginItemError = ErrorPresentation.loginItemFailure
                }
                model.preferences.update(notify: false) { $0.launchAtLogin = LoginItem.isEnabled }
            }
        }
    }
}
