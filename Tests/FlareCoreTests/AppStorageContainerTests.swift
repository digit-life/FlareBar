import Testing
import Foundation
@testable import FlareCore

/// 三个持久化点（偏好 / Keychain 账号索引 / 翻页提示）共用 AppStorageContainer 一个 suite。
struct AppStorageContainerTests {
    private let a1 = "000000000000000000000000000000a1"

    @Test func storesShareOneContainerWithoutClobbering() throws {
        let suite = "flarebar.tests.container.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let keychain = FakeSecItems()
        let prefs = AppPreferences(
            selectedAccountID: a1,
            launchAtLogin: true,
            notificationsEnabled: false,
            globalHotKeyEnabled: true
        )

        UserDefaultsPreferenceStore(defaults: defaults).save(prefs)
        try KeychainTokenStore(service: "s", defaults: defaults, secItems: keychain).save(token: "tok", accountID: a1)
        ProjectPageHints(defaults: defaults).set(3, for: a1, success: true)

        // 同一容器的新实例（模拟重启）各自读回，互不覆盖
        #expect(UserDefaultsPreferenceStore(defaults: defaults).load() == prefs)
        #expect(try KeychainTokenStore(service: "s", defaults: defaults, secItems: keychain).allAccountIDs() == [a1])
        #expect(ProjectPageHints(defaults: defaults).pages(for: a1) == 3)

        // 键名不撞车：共用容器的前提
        let keys = [
            UserDefaultsPreferenceStore.key,
            KeychainTokenStore.accountIndexKey,
            ProjectPageHints.defaultsKey,
        ]
        #expect(Set(keys).count == keys.count)
    }

    @Test func debugBundleGetsItsOwnSuiteAndEverythingElseStaysOnProduction() {
        #expect(AppStorageContainer.suiteName(forBundleIdentifier: "com.flarebar.app.dev") == "com.flarebar.app.dev")
        #expect(AppStorageContainer.suiteName(forBundleIdentifier: "com.flarebar.app") == "com.flarebar.app")
        #expect(AppStorageContainer.suiteName(forBundleIdentifier: nil) == "com.flarebar.app")
        #expect(AppStorageContainer.suiteName(forBundleIdentifier: "com.example.other") == "com.flarebar.app")
        // 测试宿主不是 .dev bundle：默认容器与 Keychain service 必须仍是正式版的名字——改名 = 已安装用户丢数据
        #expect(AppStorageContainer.suiteName == "com.flarebar.app")
        #expect(KeychainTokenStore().service == "com.flarebar.app.cloudflare-token")
    }

    @Test func storesOnDifferentContainersAreIsolated() {
        let suiteA = "flarebar.tests.container.\(UUID().uuidString)"
        let suiteB = "flarebar.tests.container.\(UUID().uuidString)"
        let defaultsA = UserDefaults(suiteName: suiteA)!
        let defaultsB = UserDefaults(suiteName: suiteB)!
        defer {
            defaultsA.removePersistentDomain(forName: suiteA)
            defaultsB.removePersistentDomain(forName: suiteB)
        }
        UserDefaultsPreferenceStore(defaults: defaultsA).save(AppPreferences(selectedAccountID: a1))
        ProjectPageHints(defaults: defaultsA).set(4, for: a1, success: true)

        #expect(UserDefaultsPreferenceStore(defaults: defaultsB).load() == .default)
        #expect(ProjectPageHints(defaults: defaultsB).pages(for: a1) == nil)
    }
}
