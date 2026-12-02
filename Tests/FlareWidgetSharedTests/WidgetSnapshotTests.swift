import Foundation
import Testing
@testable import FlareWidgetShared

struct WidgetSnapshotTests {
    private func tempFile() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("flarebar-snapshot-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("widget-snapshot.json")
    }

    @Test func loadDefaultSucceedsFromAppGroupFile() throws {
        let container = FileManager.default.temporaryDirectory
            .appendingPathComponent("flarebar-load-default-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: container) }
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        let snapshot = WidgetSnapshot(
            version: 1,
            accounts: [
                WidgetAccountSnapshot(
                    id: "a1",
                    name: "One",
                    tokenInvalid: false,
                    refreshedAt: Date(timeIntervalSince1970: 1_700_000_000),
                    projects: []
                )
            ]
        )
        try WidgetSnapshotStore(
            fileURL: container.appendingPathComponent(WidgetSnapshotLocation.fileName)
        ).write(snapshot)
        let fileManager = RecordingFileManager()
        fileManager.stubContainerURL = container
        let bundle = StubInfoBundle(values: [
            WidgetSnapshotLocation.infoPlistKey: "ABCDE12345.com.flarebar.shared"
        ])
        let loaded = WidgetSnapshotStore.loadDefault(bundle: bundle, fileManager: fileManager)
        guard case .success(let value) = loaded else {
            Issue.record("expected success, got \(loaded)")
            return
        }
        #expect(value == snapshot)
    }

    @Test func loadDefaultMissingFileIsMissing() {
        let container = FileManager.default.temporaryDirectory
            .appendingPathComponent("flarebar-load-missing-\(UUID().uuidString)", isDirectory: true)
        let fileManager = RecordingFileManager()
        fileManager.stubContainerURL = container
        let bundle = StubInfoBundle(values: [
            WidgetSnapshotLocation.infoPlistKey: "ABCDE12345.com.flarebar.shared"
        ])
        let loaded = WidgetSnapshotStore.loadDefault(bundle: bundle, fileManager: fileManager)
        guard case .failure(let error) = loaded else {
            Issue.record("expected failure, got \(loaded)")
            return
        }
        #expect(error as? WidgetSnapshotStoreError == .missing)
    }

    @Test func loadDefaultCorruptedFileIsCorrupted() throws {
        let container = FileManager.default.temporaryDirectory
            .appendingPathComponent("flarebar-load-corrupt-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: container) }
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        try Data("not-json".utf8).write(
            to: container.appendingPathComponent(WidgetSnapshotLocation.fileName)
        )
        let fileManager = RecordingFileManager()
        fileManager.stubContainerURL = container
        let bundle = StubInfoBundle(values: [
            WidgetSnapshotLocation.infoPlistKey: "ABCDE12345.com.flarebar.shared"
        ])
        let loaded = WidgetSnapshotStore.loadDefault(bundle: bundle, fileManager: fileManager)
        guard case .failure(let error) = loaded else {
            Issue.record("expected failure, got \(loaded)")
            return
        }
        #expect(error as? WidgetSnapshotStoreError == .corrupted)
    }

    @Test func loadDefaultUnsignedGroupIsMissingWithoutContainerURL() {
        let fileManager = RecordingFileManager()
        let bundle = StubInfoBundle(values: [
            WidgetSnapshotLocation.infoPlistKey: ".com.flarebar.shared"
        ])
        let loaded = WidgetSnapshotStore.loadDefault(bundle: bundle, fileManager: fileManager)
        guard case .failure(let error) = loaded else {
            Issue.record("expected failure, got \(loaded)")
            return
        }
        #expect(error as? WidgetSnapshotStoreError == .missing)
        #expect(fileManager.requestedGroupIDs.isEmpty)
    }

    @Test func atomicWriteRoundTripsSnapshot() throws {
        let url = tempFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let refreshed = Date(timeIntervalSince1970: 1_700_000_000)
        let snapshot = WidgetSnapshot(
            version: 1,
            accounts: [
                WidgetAccountSnapshot(
                    id: "a1",
                    name: "One",
                    tokenInvalid: false,
                    refreshedAt: refreshed,
                    projects: [
                        WidgetProjectSnapshot(
                            id: "p1",
                            name: "site",
                            deploymentID: "d1",
                            status: .success,
                            deploymentUpdatedAt: refreshed,
                            url: URL(string: "https://site.pages.dev")
                        )
                    ]
                )
            ]
        )
        let store = WidgetSnapshotStore(fileURL: url)
        try store.write(snapshot)
        let loaded = try store.read()
        #expect(loaded == snapshot)
    }

    @Test func missingFileThrowsMissing() {
        let store = WidgetSnapshotStore(fileURL: tempFile())
        #expect(throws: WidgetSnapshotStoreError.missing) {
            _ = try store.read()
        }
    }

    @Test func corruptedFileThrowsCorrupted() throws {
        let url = tempFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not-json".utf8).write(to: url)
        let store = WidgetSnapshotStore(fileURL: url)
        #expect(throws: WidgetSnapshotStoreError.corrupted) {
            _ = try store.read()
        }
    }

    @Test func unsupportedVersionThrows() throws {
        let url = tempFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let snapshot = WidgetSnapshot(version: 2, accounts: [])
        let store = WidgetSnapshotStore(fileURL: url)
        try store.write(snapshot)
        #expect(throws: WidgetSnapshotStoreError.unsupportedVersion(2)) {
            _ = try store.read()
        }
    }

    @Test func isStaleAtFiveMinuteBoundary() {
        let refreshed = Date(timeIntervalSince1970: 1_000)
        let account = WidgetAccountSnapshot(
            id: "a", name: "A", tokenInvalid: false, refreshedAt: refreshed, projects: []
        )
        #expect(!account.isStale(at: refreshed.addingTimeInterval(299)))
        #expect(account.isStale(at: refreshed.addingTimeInterval(300)))
        #expect(account.isStale(at: refreshed.addingTimeInterval(301)))

        let never = WidgetAccountSnapshot(
            id: "b", name: "B", tokenInvalid: false, refreshedAt: nil, projects: []
        )
        #expect(never.isStale(at: refreshed))
    }

    @Test func unsignedAppGroupIdentifierReturnsNilWithoutContainerURL() {
        let fileManager = RecordingFileManager()
        let url = WidgetSnapshotLocation.fileURL(
            groupID: ".com.flarebar.shared",
            fileManager: fileManager
        )
        #expect(url == nil)
        #expect(fileManager.requestedGroupIDs.isEmpty)
    }

    @Test func identifierWithoutDotSeparatorReturnsNilWithoutContainerURL() {
        let fileManager = RecordingFileManager()
        let url = WidgetSnapshotLocation.fileURL(
            groupID: "comflarebarshared",
            fileManager: fileManager
        )
        #expect(url == nil)
        #expect(fileManager.requestedGroupIDs.isEmpty)
    }

    @Test func signedAppGroupIdentifierUsesContainerURL() {
        let fileManager = RecordingFileManager()
        let container = URL(fileURLWithPath: "/tmp/fake-group", isDirectory: true)
        fileManager.stubContainerURL = container
        let url = WidgetSnapshotLocation.fileURL(
            groupID: "ABCDE12345.com.flarebar.shared",
            fileManager: fileManager
        )
        #expect(url == container.appendingPathComponent(WidgetSnapshotLocation.fileName))
        #expect(fileManager.requestedGroupIDs == ["ABCDE12345.com.flarebar.shared"])
    }

    @Test func emptyGroupIDReturnsNilWithoutContainerURL() {
        let fileManager = RecordingFileManager()
        #expect(WidgetSnapshotLocation.fileURL(groupID: "", fileManager: fileManager) == nil)
        #expect(fileManager.requestedGroupIDs.isEmpty)
    }

    @Test func loneDotGroupIDReturnsNilWithoutContainerURL() {
        let fileManager = RecordingFileManager()
        #expect(WidgetSnapshotLocation.fileURL(groupID: ".", fileManager: fileManager) == nil)
        #expect(fileManager.requestedGroupIDs.isEmpty)
    }

    @Test func leadingDotVariantsNeverCallContainerURL() {
        let fileManager = RecordingFileManager()
        for groupID in ["..com.flarebar.shared", ".shared"] {
            #expect(WidgetSnapshotLocation.fileURL(groupID: groupID, fileManager: fileManager) == nil)
        }
        #expect(fileManager.requestedGroupIDs.isEmpty)
    }

    @Test func signedGroupIDPropagatesNilContainerURL() {
        let fileManager = RecordingFileManager()
        fileManager.stubContainerURL = nil
        let url = WidgetSnapshotLocation.fileURL(
            groupID: "ABCDE12345.com.flarebar.shared",
            fileManager: fileManager
        )
        #expect(url == nil)
        #expect(fileManager.requestedGroupIDs == ["ABCDE12345.com.flarebar.shared"])
    }

    @Test func missingInfoPlistKeyReturnsNilWithoutContainerURL() {
        let fileManager = RecordingFileManager()
        let url = WidgetSnapshotLocation.fileURL(bundle: .main, fileManager: fileManager)
        #expect(url == nil)
        #expect(fileManager.requestedGroupIDs.isEmpty)
    }

    @Test func unsignedPlistGroupIDDoesNotCallContainerURL() {
        let bundle = StubInfoBundle(values: [
            WidgetSnapshotLocation.infoPlistKey: ".com.flarebar.shared"
        ])
        let fileManager = RecordingFileManager()
        #expect(WidgetSnapshotLocation.fileURL(bundle: bundle, fileManager: fileManager) == nil)
        #expect(fileManager.requestedGroupIDs.isEmpty)
    }

    @Test func signedPlistGroupIDUsesContainerURL() {
        let bundle = StubInfoBundle(values: [
            WidgetSnapshotLocation.infoPlistKey: "ABCDE12345.com.flarebar.shared"
        ])
        let fileManager = RecordingFileManager()
        let container = URL(fileURLWithPath: "/tmp/fake-group", isDirectory: true)
        fileManager.stubContainerURL = container
        #expect(
            WidgetSnapshotLocation.fileURL(bundle: bundle, fileManager: fileManager)
                == container.appendingPathComponent(WidgetSnapshotLocation.fileName)
        )
        #expect(fileManager.requestedGroupIDs == ["ABCDE12345.com.flarebar.shared"])
    }

    @Test func teamPrefixPredicateMatchesIssueCases() {
        #expect(!WidgetSnapshotLocation.hasTeamPrefixedAppGroupID(".com.flarebar.shared"))
        #expect(!WidgetSnapshotLocation.hasTeamPrefixedAppGroupID("comflarebarshared"))
        #expect(!WidgetSnapshotLocation.hasTeamPrefixedAppGroupID(""))
        #expect(WidgetSnapshotLocation.hasTeamPrefixedAppGroupID("ABCDE12345.com.flarebar.shared"))
    }
}

/// 时间线决策：过期条目时刻与下次请求时刻（阈值与 isStale 同源）。
struct WidgetTimelinePlanTests {
    private let refreshed = Date(timeIntervalSince1970: 1_000)

    private func statusContent(isStale: Bool, refreshedAt: Date?) -> ProjectWidgetContent {
        let project = WidgetProjectSnapshot(
            id: "p1",
            name: "site",
            deploymentID: "d1",
            status: .success,
            deploymentUpdatedAt: refreshed,
            url: nil
        )
        let account = WidgetAccountSnapshot(
            id: "a",
            name: "A",
            tokenInvalid: false,
            refreshedAt: refreshedAt,
            projects: [project]
        )
        return .status(account: account, project: project, isStale: isStale)
    }

    @Test func freshSnapshotSchedulesStaleEntry() {
        let now = refreshed.addingTimeInterval(100)
        let plan = statusContent(isStale: false, refreshedAt: refreshed).timelinePlan(at: now)
        #expect(plan.staleAt == refreshed.addingTimeInterval(WidgetSnapshotPolicy.staleInterval))
        #expect(plan.refreshAfter == now.addingTimeInterval(WidgetSnapshotPolicy.timelineRefreshInterval))
    }

    @Test func staleSnapshotHasNoStaleEntry() {
        let now = refreshed.addingTimeInterval(WidgetSnapshotPolicy.staleInterval)
        let plan = statusContent(isStale: true, refreshedAt: refreshed).timelinePlan(at: now)
        #expect(plan.staleAt == nil)
    }

    @Test func neverRefreshedHasNoStaleEntry() {
        let plan = statusContent(isStale: false, refreshedAt: nil).timelinePlan(at: refreshed)
        #expect(plan.staleAt == nil)
        #expect(plan.refreshAfter == refreshed.addingTimeInterval(WidgetSnapshotPolicy.timelineRefreshInterval))
    }
}

private final class RecordingFileManager: FileManager, @unchecked Sendable {
    var stubContainerURL: URL?
    private(set) var requestedGroupIDs: [String] = []

    override func containerURL(forSecurityApplicationGroupIdentifier groupIdentifier: String) -> URL? {
        requestedGroupIDs.append(groupIdentifier)
        return stubContainerURL
    }
}

private final class StubInfoBundle: Bundle, @unchecked Sendable {
    private let values: [String: Any]

    init(values: [String: Any]) {
        self.values = values
        super.init()
    }

    override func object(forInfoDictionaryKey key: String) -> Any? {
        values[key]
    }
}
