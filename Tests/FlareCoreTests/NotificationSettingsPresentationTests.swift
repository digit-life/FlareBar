import Foundation
import Testing
@testable import FlareCore

struct NotificationSettingsPresentationTests {
    @Test func captionOnlyWhenEnabledButDeniedBySystem() {
        #expect(
            NotificationSettingsPresentation.blockedCaption(enabled: true, authorization: .denied)
                == "Notifications for FlareBar are turned off in System Settings, so none will be delivered."
        )
        // 应用里关着：系统状态无关紧要
        #expect(NotificationSettingsPresentation.blockedCaption(enabled: false, authorization: .denied) == nil)
        // 还没问过 / 已允许：不提示
        #expect(NotificationSettingsPresentation.blockedCaption(enabled: true, authorization: .notDetermined) == nil)
        #expect(NotificationSettingsPresentation.blockedCaption(enabled: true, authorization: .authorized) == nil)
    }

    @Test func systemSettingsURLTargetsTheNotificationsPane() {
        #expect(
            NotificationSettingsPresentation.systemSettingsURL(bundleID: "com.flarebar.app").absoluteString
                == "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=com.flarebar.app"
        )
        #expect(
            NotificationSettingsPresentation.systemSettingsURL(bundleID: nil).absoluteString
                == "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        )
    }
}
