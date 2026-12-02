import AppKit
import Foundation
import UserNotifications
import FlareCore
import FlareWidgetShared

enum NotificationPoster {
    static let categoryID = DeploymentNotice.categoryID

    @MainActor
    private static var center: UNUserNotificationCenter { .current() }

    @MainActor
    static func configure(delegate: UNUserNotificationCenterDelegate) {
        center.delegate = delegate
        let action = UNNotificationAction(
            identifier: DeploymentNotice.rollbackActionID,
            title: String(localized: "Roll back…"),
            options: [.foreground]
        )
        let category = UNNotificationCategory(
            identifier: categoryID,
            actions: [action],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([category])
    }

    /// 首次拖放/新建时（用户手势内）请求授权。开关从关到开也走这里。
    /// `completion` 在系统给出结果后回到主线程调用（用来刷新设置页显示的授权状态）。
    @MainActor
    static func requestAuthorizationIfNeeded(then completion: (@MainActor @Sendable () -> Void)? = nil) {
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in
            guard let completion else { return }
            Task { @MainActor in completion() }
        }
    }

    /// 读系统的通知授权状态，映射成界面关心的三种；回调在主线程。
    @MainActor
    static func authorization(_ completion: @escaping @MainActor @Sendable (NotificationAuthorization) -> Void) {
        center.getNotificationSettings { settings in
            let mapped: NotificationAuthorization
            switch settings.authorizationStatus {
            case .denied: mapped = .denied
            case .notDetermined: mapped = .notDetermined
            default: mapped = .authorized   // authorized / provisional / ephemeral
            }
            Task { @MainActor in completion(mapped) }
        }
    }

    @MainActor
    static func deliver(_ notice: DeploymentNotice) {
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .notDetermined:
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
                    guard granted else { return }
                    Task { @MainActor in add(notice) }
                }
            case .authorized, .provisional:
                Task { @MainActor in add(notice) }
            default:
                break
            }
        }
    }

    @MainActor
    private static func add(_ notice: DeploymentNotice) {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        if let subtitle = notice.subtitle {
            content.subtitle = subtitle
        }
        if let threadID = notice.threadID {
            content.threadIdentifier = threadID
        }
        if let categoryID = notice.categoryID {
            content.categoryIdentifier = categoryID
        }
        if let raw = notice.flarebarPayload {
            content.userInfo = [DeploymentNotice.payloadUserInfoKey: raw]
        }
        center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}

@MainActor
final class UserNotificationDeploymentDelivery: DeploymentNoticeDelivery {
    func deliver(_ notice: DeploymentNotice) {
        NotificationPoster.deliver(notice)
    }
}
