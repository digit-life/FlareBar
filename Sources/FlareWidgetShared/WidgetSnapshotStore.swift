import Foundation

public enum WidgetSnapshotStoreError: Error, Equatable, Sendable {
    case missing
    case corrupted
    case unsupportedVersion(Int)
}

public enum WidgetSnapshotLocation {
    public static let fileName = "widget-snapshot.json"
    public static let infoPlistKey = "FlareBarAppGroupIdentifier"

    public static func fileURL(
        bundle: Bundle = .main,
        fileManager: FileManager = .default
    ) -> URL? {
        guard let groupID = bundle.object(forInfoDictionaryKey: infoPlistKey) as? String else {
            return nil
        }
        return fileURL(groupID: groupID, fileManager: fileManager)
    }

    /// Unsigned builds resolve `$(DEVELOPMENT_TEAM).com.flarebar.shared` to `.com.flarebar.shared`.
    /// Calling `containerURL` then prompts “access other apps’ data” on macOS 15+.
    public static func fileURL(
        groupID: String,
        fileManager: FileManager = .default
    ) -> URL? {
        guard hasTeamPrefixedAppGroupID(groupID) else { return nil }
        return fileManager.containerURL(forSecurityApplicationGroupIdentifier: groupID)?
            .appendingPathComponent(fileName)
    }

    /// Team prefix is the substring before the first `.`. Empty (`".com.flarebar.shared"`) or missing (no `.`) is unusable.
    public static func hasTeamPrefixedAppGroupID(_ groupID: String) -> Bool {
        guard let separator = groupID.firstIndex(of: ".") else { return false }
        return separator != groupID.startIndex
    }
}

public struct WidgetSnapshotStore: Sendable {
    public var fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// 读 App Group 默认快照。定位失败（无 plist / 无 team 前缀 / 无容器）视为 `.missing`。
    public static func loadDefault(
        bundle: Bundle = .main,
        fileManager: FileManager = .default
    ) -> Result<WidgetSnapshot, Error> {
        guard let url = WidgetSnapshotLocation.fileURL(bundle: bundle, fileManager: fileManager) else {
            return .failure(WidgetSnapshotStoreError.missing)
        }
        do {
            return .success(try WidgetSnapshotStore(fileURL: url).read())
        } catch {
            return .failure(error)
        }
    }

    public func read() throws -> WidgetSnapshot {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw WidgetSnapshotStoreError.missing
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let snapshot: WidgetSnapshot
        do {
            snapshot = try decoder.decode(WidgetSnapshot.self, from: data)
        } catch {
            throw WidgetSnapshotStoreError.corrupted
        }
        guard snapshot.version == 1 else {
            throw WidgetSnapshotStoreError.unsupportedVersion(snapshot.version)
        }
        return snapshot
    }

    public func write(_ snapshot: WidgetSnapshot) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(snapshot)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: fileURL, options: .atomic)
    }
}
