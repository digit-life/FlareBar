import Foundation
import Testing
@testable import FlareCore
import FlareWidgetShared

/// 投影 → 身份比较 → 写盘 → 是否触发重载 一条链（#54）。
@MainActor
struct WidgetSnapshotServiceTests {
    private func tempFileURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("flarebar-service-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("widget-snapshot.json")
    }

    private func makeStores() async throws -> (AccountStore, ProjectStore) {
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: "00000000000000000000000000000acc", name: "A")])
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api)
        _ = try await accounts.addToken("tok")
        let projects = ProjectStore()
        return (accounts, projects)
    }

    private func site(canonicalID: String?) -> PagesProject {
        let canonical = canonicalID.map {
            Deployment(
                id: $0, environment: "production", url: "https://\($0).pages.dev", aliases: nil,
                latestStage: Stage(name: "deploy", status: .success, startedOn: nil, endedOn: nil),
                stages: nil, deploymentTrigger: nil, createdOn: nil, modifiedOn: nil, isSkipped: nil
            )
        }
        return PagesProject(
            id: "p-site", name: "site", subdomain: nil,
            productionBranch: "main", createdOn: nil, canonicalDeployment: canonical
        )
    }

    @Test func publishWritesSnapshotAndReloadsOnFirstRun() async throws {
        let (accounts, projects) = try await makeStores()
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [site(canonicalID: "d1")])
        let url = tempFileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let service = WidgetSnapshotService(fileURL: url)

        #expect(service.publish(accounts: accounts.accounts, projects: projects, now: Date(timeIntervalSince1970: 100)))

        let store = WidgetSnapshotStore(fileURL: url)
        let snapshot = try store.read()
        #expect(snapshot.accounts.count == 1)
        #expect(snapshot.accounts[0].projects.map(\.name) == ["site"])
        #expect(snapshot.accounts[0].projects[0].status == .success)
    }

    @Test func unchangedDataDoesNotReload() async throws {
        let (accounts, projects) = try await makeStores()
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [site(canonicalID: "d1")])
        let url = tempFileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let service = WidgetSnapshotService(fileURL: url)

        #expect(service.publish(accounts: accounts.accounts, projects: projects, now: Date(timeIntervalSince1970: 100)))
        // 轮询刷新 refreshedAt 前移（身份不变）：不重载、不更新节流钟
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [site(canonicalID: "d1")])
        #expect(!service.publish(accounts: accounts.accounts, projects: projects, now: Date(timeIntervalSince1970: 130)))
        #expect(!service.publish(accounts: accounts.accounts, projects: projects, now: Date(timeIntervalSince1970: 159)))
    }

    @Test func refreshTimeReloadRespectsThrottle() async throws {
        let (accounts, projects) = try await makeStores()
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [site(canonicalID: "d1")])
        let url = tempFileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let service = WidgetSnapshotService(fileURL: url)

        #expect(service.publish(accounts: accounts.accounts, projects: projects, now: Date(timeIntervalSince1970: 100)))
        #expect(!service.publish(accounts: accounts.accounts, projects: projects, now: Date(timeIntervalSince1970: 130)))
        // 超过节流间隔：即使身份未变也值得刷一次时间线（refreshedAt 前移使快照有新内容）
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [site(canonicalID: "d1")])
        #expect(service.publish(accounts: accounts.accounts, projects: projects, now: Date(timeIntervalSince1970: 161)))
    }

    @Test func refreshTimeAloneDoesNotRewriteFileBeforeThrottle() async throws {
        let (accounts, projects) = try await makeStores()
        let accountID = "00000000000000000000000000000acc"
        projects.replace(accountID: accountID, projects: [site(canonicalID: "d1")])
        let url = tempFileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let service = WidgetSnapshotService(fileURL: url)

        #expect(service.publish(accounts: accounts.accounts, projects: projects, now: Date(timeIntervalSince1970: 100)))
        let first = try WidgetSnapshotStore(fileURL: url).read()
        let written = try Data(contentsOf: url)

        // 轮询把 refreshedAt 往前推（身份不变）、还没到节流点：文件一个字节都不该变
        // WidgetSnapshotStore.write 用秒级 iso8601：两次 replace 必须落在不同秒，后面「文件变了」才成立
        try await Task.sleep(for: .milliseconds(1100))
        projects.replace(accountID: accountID, projects: [site(canonicalID: "d1")])
        #expect(!service.publish(accounts: accounts.accounts, projects: projects, now: Date(timeIntervalSince1970: 130)))
        #expect(try Data(contentsOf: url) == written)

        // 到了节流点：写入最新的 refreshedAt 并重载
        #expect(service.publish(accounts: accounts.accounts, projects: projects, now: Date(timeIntervalSince1970: 161)))
        let latest = try WidgetSnapshotStore(fileURL: url).read()
        #expect(try Data(contentsOf: url) != written)
        #expect(latest.accounts[0].refreshedAt != first.accounts[0].refreshedAt)
        #expect(latest.accounts[0].projects[0].deploymentID == "d1")
    }

    @Test func identityChangeReloadsImmediatelyAfterWrite() async throws {
        let (accounts, projects) = try await makeStores()
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [site(canonicalID: "d1")])
        let url = tempFileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let service = WidgetSnapshotService(fileURL: url)

        #expect(service.publish(accounts: accounts.accounts, projects: projects, now: Date(timeIntervalSince1970: 100)))
        // canonical 变化（回滚 / 新生产部署）：身份变化立即重载，不等节流
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [site(canonicalID: "d2")])
        #expect(service.publish(accounts: accounts.accounts, projects: projects, now: Date(timeIntervalSince1970: 110)))
        let snapshot = try WidgetSnapshotStore(fileURL: url).read()
        #expect(snapshot.accounts[0].projects[0].deploymentID == "d2")
    }

    @Test func missingAppGroupSkipsPipeline() async throws {
        let (accounts, projects) = try await makeStores()
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [site(canonicalID: "d1")])
        let service = WidgetSnapshotService(fileURL: nil)
        #expect(!service.publish(accounts: accounts.accounts, projects: projects))
    }

    @Test func writeFailureDoesNotReload() async throws {
        let (accounts, projects) = try await makeStores()
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [site(canonicalID: "d1")])
        // 父路径是文件：createDirectory 必败 → 写盘失败按无写入处理
        let blocker = tempFileURL().deletingLastPathComponent()
        try Data("x".utf8).write(to: blocker)
        defer { try? FileManager.default.removeItem(at: blocker) }
        let service = WidgetSnapshotService(fileURL: blocker.appendingPathComponent("sub/widget-snapshot.json"))

        #expect(!service.publish(accounts: accounts.accounts, projects: projects))
    }

    @Test func refreshTimeReloadFiresAtExactThrottleBoundary() async throws {
        let (accounts, projects) = try await makeStores()
        let accountID = "00000000000000000000000000000acc"
        projects.replace(accountID: accountID, projects: [site(canonicalID: "d1")])
        let url = tempFileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let service = WidgetSnapshotService(fileURL: url)

        #expect(service.publish(accounts: accounts.accounts, projects: projects, now: Date(timeIntervalSince1970: 100)))
        projects.replace(accountID: accountID, projects: [site(canonicalID: "d1")])
        #expect(!service.publish(accounts: accounts.accounts, projects: projects, now: Date(timeIntervalSince1970: 159)))
        // reloadThrottle == 60：100 + 60 恰好到点，写盘并重载
        #expect(service.publish(accounts: accounts.accounts, projects: projects, now: Date(timeIntervalSince1970: 160)))
    }

    @Test func identicalSnapshotDoesNotReloadEvenPastThrottle() async throws {
        let (accounts, projects) = try await makeStores()
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [site(canonicalID: "d1")])
        let url = tempFileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let service = WidgetSnapshotService(fileURL: url)

        #expect(service.publish(accounts: accounts.accounts, projects: projects, now: Date(timeIntervalSince1970: 100)))
        let written = try Data(contentsOf: url)
        // 账本没变：快照与 lastWritten 全等，即使过了节流也不写、不重载
        #expect(!service.publish(accounts: accounts.accounts, projects: projects, now: Date(timeIntervalSince1970: 200)))
        #expect(try Data(contentsOf: url) == written)
    }

    @Test func skippedRefreshDoesNotBlockImmediateIdentityReload() async throws {
        let (accounts, projects) = try await makeStores()
        let accountID = "00000000000000000000000000000acc"
        projects.replace(accountID: accountID, projects: [site(canonicalID: "d1")])
        let url = tempFileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let service = WidgetSnapshotService(fileURL: url)

        #expect(service.publish(accounts: accounts.accounts, projects: projects, now: Date(timeIntervalSince1970: 100)))
        projects.replace(accountID: accountID, projects: [site(canonicalID: "d1")])
        #expect(!service.publish(accounts: accounts.accounts, projects: projects, now: Date(timeIntervalSince1970: 130)))
        // 跳过写盘之后 canonical 仍立即重载，文件落到新身份
        projects.replace(accountID: accountID, projects: [site(canonicalID: "d2")])
        #expect(service.publish(accounts: accounts.accounts, projects: projects, now: Date(timeIntervalSince1970: 140)))
        let snapshot = try WidgetSnapshotStore(fileURL: url).read()
        #expect(snapshot.accounts[0].projects[0].deploymentID == "d2")
    }

    @Test func tokenInvalidReloadsImmediatelyWithinThrottle() async throws {
        let (accounts, projects) = try await makeStores()
        let accountID = "00000000000000000000000000000acc"
        projects.replace(accountID: accountID, projects: [site(canonicalID: "d1")])
        let url = tempFileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let service = WidgetSnapshotService(fileURL: url)

        #expect(service.publish(accounts: accounts.accounts, projects: projects, now: Date(timeIntervalSince1970: 100)))
        accounts.markInvalid(accountID: accountID, failure: .tokenInvalid)
        #expect(service.publish(accounts: accounts.accounts, projects: projects, now: Date(timeIntervalSince1970: 110)))
        let snapshot = try WidgetSnapshotStore(fileURL: url).read()
        #expect(snapshot.accounts[0].tokenInvalid)
        #expect(snapshot.accounts[0].projects.isEmpty)
    }

    @Test func writeFailureDoesNotStickAndRetrySucceeds() async throws {
        let (accounts, projects) = try await makeStores()
        projects.replace(accountID: "00000000000000000000000000000acc", projects: [site(canonicalID: "d1")])
        let blocker = tempFileURL().deletingLastPathComponent()
        try Data("x".utf8).write(to: blocker)
        let url = blocker.appendingPathComponent("sub/widget-snapshot.json")
        defer { try? FileManager.default.removeItem(at: blocker) }
        let service = WidgetSnapshotService(fileURL: url)

        #expect(!service.publish(accounts: accounts.accounts, projects: projects, now: Date(timeIntervalSince1970: 100)))

        try FileManager.default.removeItem(at: blocker)
        #expect(service.publish(accounts: accounts.accounts, projects: projects, now: Date(timeIntervalSince1970: 101)))
        let snapshot = try WidgetSnapshotStore(fileURL: url).read()
        #expect(snapshot.accounts[0].projects[0].deploymentID == "d1")
    }
}
