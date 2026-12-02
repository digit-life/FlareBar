import Foundation

/// FlareCore 持久化配置的唯一容器：偏好（`UserDefaultsPreferenceStore`）、Keychain 账号索引
/// （`KeychainTokenStore`）、翻页提示（`CloudflareClient.pageHintsDefaults`）都从这里取 suite。
/// 各 store 只接收注入的 `UserDefaults`；测试注入临时 suite，不碰宿主域。
/// 与 SwiftUI `@AppStorage` / App Group 容器无关，只是一个普通 UserDefaults suite。
///
/// suite 名 = app bundle id（xcodeproj `PRODUCT_BUNDLE_IDENTIFIER`）。仅在打包后的 `.app` 进程内，
/// 它与 `UserDefaults.standard` 落在同一份 `~/Library/Preferences/com.flarebar.app.plist`，
/// 所以收敛前写进 standard 的翻页提示无需迁移；不在 .app 包内的进程（例如单元测试宿主）standard 是另一个域，不成立。
/// 系统会对「suite 名 = 自身 bundle id」打印一条警告：有意为之（偏好与索引一直如此），不要“修掉”。
/// 改名会让已安装用户丢失偏好与账号索引。
public enum AppStorageContainer {
    /// 正式版的 suite 名 = 正式版 bundle id。改名会让已安装用户丢失偏好与账号索引。
    public static let productionSuiteName = "com.flarebar.app"
    /// Debug 构建的 bundle id（`Configuration/Version.xcconfig` 的 `FLAREBAR_BUNDLE_ID_SUFFIX`）。
    public static let developmentSuiteName = "com.flarebar.app.dev"

    /// 当前进程用的 suite：Debug 构建的 .app 用独立 suite，其余一律是正式版 suite
    /// （单元测试、性能基准等宿主都不是 .dev bundle）。
    public static let suiteName = suiteName(forBundleIdentifier: Bundle.main.bundleIdentifier)

    static func suiteName(forBundleIdentifier bundleID: String?) -> String {
        bundleID == developmentSuiteName ? developmentSuiteName : productionSuiteName
    }

    /// suite 不可用时退回 standard（与收敛前各 store 的回退一致）。
    /// 计算属性：UserDefaults 在当前 SDK 未标 Sendable，不能做全局 let；同名 suite 的实例共享同一后备存储。
    public static var defaults: UserDefaults { UserDefaults(suiteName: suiteName) ?? .standard }
}
