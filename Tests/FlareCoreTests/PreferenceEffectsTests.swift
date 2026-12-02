import Testing
@testable import FlareCore

struct PreferenceEffectsTests {
    private func prefs(
        selectedAccountID: String? = nil,
        launchAtLogin: Bool = false,
        notificationsEnabled: Bool = true,
        globalHotKeyEnabled: Bool = true
    ) -> AppPreferences {
        AppPreferences(
            selectedAccountID: selectedAccountID,
            launchAtLogin: launchAtLogin,
            notificationsEnabled: notificationsEnabled,
            globalHotKeyEnabled: globalHotKeyEnabled
        )
    }

    @Test func unchangedPreferencesEmitNothing() {
        let value = prefs()
        #expect(PreferenceEffects.effects(old: value, new: value).isEmpty)
    }

    @Test func accountFilterChangeEmitsNothing() {
        let old = prefs()
        let new = prefs(selectedAccountID: "acct")
        #expect(PreferenceEffects.effects(old: old, new: new).isEmpty)
    }

    @Test func hotKeyToggleEmitsSyncHotKey() {
        let enabled = prefs(globalHotKeyEnabled: true)
        let disabled = prefs(globalHotKeyEnabled: false)
        #expect(PreferenceEffects.effects(old: enabled, new: disabled) == [.syncHotKey])
        #expect(PreferenceEffects.effects(old: disabled, new: enabled) == [.syncHotKey])
    }

    @Test func enablingNotificationsRequestsAuthorization() {
        let off = prefs(notificationsEnabled: false)
        let on = prefs(notificationsEnabled: true)
        #expect(PreferenceEffects.effects(old: off, new: on) == [.requestNotificationAuthorization])
        #expect(PreferenceEffects.effects(old: on, new: off).isEmpty)
    }

    @Test func loginItemChangeEmitsRequestedValue() {
        let off = prefs(launchAtLogin: false)
        let on = prefs(launchAtLogin: true)
        #expect(PreferenceEffects.effects(old: off, new: on) == [.applyLoginItem(true)])
        #expect(PreferenceEffects.effects(old: on, new: off) == [.applyLoginItem(false)])
    }

    @Test func multipleChangesPreserveHotKeyThenNotificationThenLoginOrder() {
        let old = prefs(launchAtLogin: false, notificationsEnabled: false, globalHotKeyEnabled: false)
        let new = prefs(launchAtLogin: true, notificationsEnabled: true, globalHotKeyEnabled: true)
        #expect(
            PreferenceEffects.effects(old: old, new: new)
                == [.syncHotKey, .requestNotificationAuthorization, .applyLoginItem(true)]
        )
    }
}
