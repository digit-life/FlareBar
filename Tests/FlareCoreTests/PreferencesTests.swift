import Testing
import Foundation
@testable import FlareCore

@MainActor
struct PreferencesTests {
    @Test func emptySelectedAccountIDNormalizesToAll() {
        var prefs = AppPreferences(selectedAccountID: "  ")
        #expect(prefs.selectedAccountID == nil)
        #expect(prefs.filter == .all)
        prefs.selectedAccountID = "000000000000000000000000000000a1"
        #expect(prefs.filter == .account("000000000000000000000000000000a1"))
    }

    @Test func filterSetterPersistsSelection() {
        let store = InMemoryPreferenceStore()
        let controller = PreferencesController(store: store)
        controller.update { $0.filter = .account("000000000000000000000000000000a1") }
        #expect(store.load().selectedAccountID == "000000000000000000000000000000a1")
        controller.update { $0.filter = .all }
        #expect(store.load().selectedAccountID == nil)
    }

    @Test func controllerOnChangedReceivesOldAndNew() {
        let store = InMemoryPreferenceStore()
        let controller = PreferencesController(store: store)
        var received: [(AppPreferences, AppPreferences)] = []
        controller.onChanged = { old, new in received.append((old, new)) }

        controller.update { $0.globalHotKeyEnabled = false }
        #expect(received.count == 1)
        #expect(received[0].0.globalHotKeyEnabled)
        #expect(!received[0].1.globalHotKeyEnabled)
        #expect(PreferenceEffects.effects(old: received[0].0, new: received[0].1) == [.syncHotKey])

        controller.update { $0.globalHotKeyEnabled = false }
        #expect(received.count == 1)

        controller.update(notify: false) { $0.launchAtLogin = true }
        #expect(received.count == 1)
        #expect(controller.current.launchAtLogin)
        #expect(store.load().launchAtLogin)
    }

    @Test func controllerPersistsMutations() {
        let store = InMemoryPreferenceStore()
        let controller = PreferencesController(store: store)
        controller.update {
            $0.selectedAccountID = " acc "
            $0.launchAtLogin = true
            $0.notificationsEnabled = false
            $0.globalHotKeyEnabled = false
        }
        #expect(controller.current.selectedAccountID == "acc")
        #expect(controller.current.launchAtLogin)
        #expect(!controller.current.notificationsEnabled)
        #expect(!controller.current.globalHotKeyEnabled)

        let reloaded = PreferencesController(store: store)
        #expect(reloaded.current == controller.current)
    }

    @Test func userDefaultsRoundTripIsolatedSuite() {
        let suite = "com.flarebar.app.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsPreferenceStore(defaults: defaults)

        #expect(store.load() == .default)
        let saved = AppPreferences(
            selectedAccountID: "acct",
            launchAtLogin: true,
            notificationsEnabled: false,
            globalHotKeyEnabled: false
        )
        store.save(saved)
        #expect(store.load() == saved)
    }

    @Test func decodeNormalizesWhitespaceAccountID() {
        let suite = "com.flarebar.app.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let blank = Data(#"{"selectedAccountID":"  ","launchAtLogin":false,"notificationsEnabled":true,"globalHotKeyEnabled":true}"#.utf8)
        defaults.set(blank, forKey: UserDefaultsPreferenceStore.key)
        let store = UserDefaultsPreferenceStore(defaults: defaults)
        #expect(store.load().selectedAccountID == nil)
        #expect(store.load().filter == .all)

        let padded = Data(#"{"selectedAccountID":" 000000000000000000000000000000a1 ","launchAtLogin":false,"notificationsEnabled":true,"globalHotKeyEnabled":true}"#.utf8)
        defaults.set(padded, forKey: UserDefaultsPreferenceStore.key)
        #expect(store.load().selectedAccountID == "000000000000000000000000000000a1")
    }

    @Test func corruptDefaultsFallBackToDefault() {
        let suite = "com.flarebar.app.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(Data("not-json".utf8), forKey: UserDefaultsPreferenceStore.key)
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsPreferenceStore(defaults: defaults)
        #expect(store.load() == .default)
    }

    @Test func decodeIgnoresUnknownKeys() throws {
        let json = Data(#"{"selectedAccountID":null,"launchAtLogin":true,"notificationsEnabled":false,"globalHotKeyEnabled":false,"mcpEnabled":true,"obsoleteKey":true}"#.utf8)
        let prefs = try JSONDecoder().decode(AppPreferences.self, from: json)
        #expect(prefs.launchAtLogin)
        #expect(!prefs.notificationsEnabled)
        #expect(!prefs.globalHotKeyEnabled)
        #expect(prefs.selectedAccountID == nil)
    }

    @Test func cleanupRemovesLegacyFilesAndIgnoresMissing() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("legacy-cleanup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let keep = dir.appendingPathComponent("preferences.json")
        try Data("keep".utf8).write(to: keep)
        for name in LegacyMCPCleanup.fileNames {
            try Data("x".utf8).write(to: dir.appendingPathComponent(name))
        }
        LegacyMCPCleanup.removeLeftovers(in: dir)
        #expect(FileManager.default.fileExists(atPath: keep.path))
        for name in LegacyMCPCleanup.fileNames {
            #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path))
        }
        LegacyMCPCleanup.removeLeftovers(in: dir)
    }
}
