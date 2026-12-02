import Foundation

/// Widget 快照策略单源：过期阈值、重载节流、时间线调度间隔。
/// App 侧写盘决策与 Widget 端时间线构造共用，改一处两端同步。
public enum WidgetSnapshotPolicy {
    /// 快照过期阈值（秒）：isStale 与时间线的过期条目时刻共用。
    public static let staleInterval: TimeInterval = 300
    /// 重载节流（秒）：身份未变时，距上次 reloadTimelines 至少间隔该时长才再刷。
    public static let reloadThrottle: TimeInterval = 60
    /// 时间线策略间隔（秒）：WidgetKit 下次请求 timeline 的时刻。
    public static let timelineRefreshInterval: TimeInterval = 15 * 60
}

public enum WidgetDeploymentStatus: String, Codable, Equatable, Sendable {
    case active
    case idle
    case success
    case failure
    case canceled
    case skipped
    case unknown
    case none

    /// Widget 状态文案；在读取侧按当前语言本地化，不在写入快照时缓存。
    public var label: String {
        switch self {
        case .active: return String(localized: "In progress", bundle: .module)
        case .idle: return String(localized: "Idle", bundle: .module)
        case .success: return String(localized: "Succeeded", bundle: .module)
        case .failure: return String(localized: "Failed", bundle: .module)
        case .canceled: return String(localized: "Canceled", bundle: .module)
        case .skipped: return String(localized: "Skipped", bundle: .module)
        case .unknown: return String(localized: "Unknown", bundle: .module)
        case .none: return String(localized: "No production deployment", bundle: .module)
        }
    }

    public func label(locale: Locale) -> String {
        switch self {
        case .active: return Bundle.module.localized("In progress", locale: locale)
        case .idle: return Bundle.module.localized("Idle", locale: locale)
        case .success: return Bundle.module.localized("Succeeded", locale: locale)
        case .failure: return Bundle.module.localized("Failed", locale: locale)
        case .canceled: return Bundle.module.localized("Canceled", locale: locale)
        case .skipped: return Bundle.module.localized("Skipped", locale: locale)
        case .unknown: return Bundle.module.localized("Unknown", locale: locale)
        case .none: return Bundle.module.localized("No production deployment", locale: locale)
        }
    }

    /// 语义色；SwiftUI `Color` 映射留在 Widget View。
    public var tint: WidgetStatusTint {
        switch self {
        case .success: return .success
        case .active: return .active
        case .failure: return .failure
        case .idle, .canceled, .skipped, .unknown, .none: return .idle
        }
    }
}

/// Widget 状态语义色（不依赖 SwiftUI）。
public enum WidgetStatusTint: Equatable, Sendable {
    case success
    case active
    case failure
    case idle
}

public struct WidgetProjectSnapshot: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var deploymentID: String?
    public var status: WidgetDeploymentStatus
    public var deploymentUpdatedAt: Date?
    public var url: URL?

    public init(
        id: String,
        name: String,
        deploymentID: String?,
        status: WidgetDeploymentStatus,
        deploymentUpdatedAt: Date?,
        url: URL?
    ) {
        self.id = id
        self.name = name
        self.deploymentID = deploymentID
        self.status = status
        self.deploymentUpdatedAt = deploymentUpdatedAt
        self.url = url
    }
}

public struct WidgetAccountSnapshot: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var tokenInvalid: Bool
    public var refreshedAt: Date?
    public var projects: [WidgetProjectSnapshot]

    public init(
        id: String,
        name: String,
        tokenInvalid: Bool,
        refreshedAt: Date?,
        projects: [WidgetProjectSnapshot]
    ) {
        self.id = id
        self.name = name
        self.tokenInvalid = tokenInvalid
        self.refreshedAt = refreshedAt
        self.projects = projects
    }

    public func isStale(at date: Date) -> Bool {
        guard let refreshedAt else { return true }
        return date.timeIntervalSince(refreshedAt) >= WidgetSnapshotPolicy.staleInterval
    }
}

public struct WidgetSnapshot: Codable, Equatable, Sendable {
    public var version: Int
    public var accounts: [WidgetAccountSnapshot]

    public init(version: Int, accounts: [WidgetAccountSnapshot]) {
        self.version = version
        self.accounts = accounts
    }
}

extension Bundle {
    private static let compiledURLCacheLock = NSLock()
    nonisolated(unsafe) private static var compiledURLs: [URL: URL] = [:]

    /// SwiftPM CLI（`swift test`）只拷贝 `.xcstrings` 不调用 `xcstringstool`；
    /// 按指定 `Locale` 查找时若为未编译 `.xcstrings`，用 `xcstringstool compile` 一次性编译到临时 `.bundle`。
    package var compiledLocalizationURL: URL {
        let baseURL = bundleURL
        return Self.compiledURLCacheLock.withLock {
            if let cached = Self.compiledURLs[baseURL] { return cached }
            let rawXCStrings = baseURL.appendingPathComponent("Localizable.xcstrings")
            guard FileManager.default.fileExists(atPath: rawXCStrings.path) else {
                Self.compiledURLs[baseURL] = baseURL
                return baseURL
            }
            let out = FileManager.default.temporaryDirectory
                .appendingPathComponent("flarebar-l10n-\(UUID().uuidString).bundle", isDirectory: true)
            try? FileManager.default.createDirectory(
                at: out.appendingPathComponent("en.lproj", isDirectory: true),
                withIntermediateDirectories: true
            )
            if let plist = try? PropertyListSerialization.data(
                fromPropertyList: ["CFBundleDevelopmentRegion": "en"], format: .xml, options: 0
            ) {
                try? plist.write(to: out.appendingPathComponent("Info.plist"))
            }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            process.arguments = ["xcstringstool", "compile", rawXCStrings.path, "--output-directory", out.path]
            try? process.run()
            process.waitUntilExit()
            Self.compiledURLs[baseURL] = out
            return out
        }
    }

    package func localized(_ key: String.LocalizationValue, locale: Locale) -> String {
        String(localized: LocalizedStringResource(key, locale: locale, bundle: .atURL(compiledLocalizationURL)))
    }
}
