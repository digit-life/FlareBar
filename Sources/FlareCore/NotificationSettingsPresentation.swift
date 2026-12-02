import Foundation

/// 系统通知授权里与界面有关的三种状态。FlareCore 不 import UserNotifications：
/// `UNAuthorizationStatus` 到这个类型的映射在 App 侧适配层（`NotificationPoster`）。
public enum NotificationAuthorization: Sendable, Equatable {
    case notDetermined
    case denied
    case authorized
}

/// 设置页「部署通知」开关旁的提示：应用的开关开着、系统里却不允许时，如实告知并给出去处。
public enum NotificationSettingsPresentation {
    /// nil = 不需要提示（开关关着，或者系统允许 / 还没问过）。
    public static func blockedCaption(enabled: Bool, authorization: NotificationAuthorization) -> String? {
        guard enabled, authorization == .denied else { return nil }
        return String(
            localized: "Notifications for FlareBar are turned off in System Settings, so none will be delivered.",
            bundle: .module
        )
    }

    public static var openSystemSettingsTitle: String {
        String(localized: "Open Notification Settings", bundle: .module)
    }

    /// 系统设置的通知面板；带上 bundle id 时直接定位到本应用那一行。
    public static func systemSettingsURL(bundleID: String?) -> URL {
        var string = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        if let bundleID,
           let encoded = bundleID.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           !encoded.isEmpty {
            string += "?id=\(encoded)"
        }
        return URL(string: string)!
    }
}
