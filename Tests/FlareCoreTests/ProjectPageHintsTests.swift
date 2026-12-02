import Testing
import Foundation
@testable import FlareCore

/// 翻页提示跨启动持久化：冷启动首轮即并发发齐各页（省一个串行往返）。
/// 失败轮 set(1) 只降本进程推测量，不抹掉上次成功轮的跨启动提示。
/// 每个用例（含 client 接线）注入独立 UserDefaults suite，不碰宿主 standard 域，可并行。
struct ProjectPageHintsPersistenceTests {
    private static let key = ProjectPageHints.defaultsKey
    private let accountID = "persist-hint-account-0000000000000"
    private let suiteName = "flarebar-page-hints-\(UUID().uuidString)"
    private let defaults: UserDefaults

    init() {
        defaults = UserDefaults(suiteName: suiteName)!
    }

    private func cleanup() {
        defaults.removePersistentDomain(forName: suiteName)
    }

    @Test func persistedHintSurvivesAcrossInstances() {
        defer { cleanup() }
        let first = ProjectPageHints(defaults: defaults)
        #expect(first.pages(for: accountID) == nil)
        first.set(4, for: accountID, success: true)
        // 新实例（模拟重启）读到上次成功轮的页数
        let second = ProjectPageHints(defaults: defaults)
        #expect(second.pages(for: accountID) == 4)
        // 非持久实例不受影响（测试客户端不碰 UserDefaults）
        let volatile = ProjectPageHints(defaults: nil)
        #expect(volatile.pages(for: accountID) == nil)
    }

    @Test func failureResetIsNotPersisted() {
        defer { cleanup() }
        let first = ProjectPageHints(defaults: defaults)
        first.set(4, for: accountID, success: true)
        // 失败路径：内存降为 1（限流/离线期间不放大请求量），跨启动提示保持 4
        first.set(1, for: accountID, success: false)
        #expect(first.pages(for: accountID) == 1)
        #expect(ProjectPageHints(defaults: defaults).pages(for: accountID) == 4)
        // 成功轮恢复后按新页数持久化
        first.set(2, for: accountID, success: true)
        #expect(ProjectPageHints(defaults: defaults).pages(for: accountID) == 2)
        // 成功轮页数缩到 1 也持久化：冷启动随之收敛到只发第 1 页（不卡在历史最大值）
        first.set(1, for: accountID, success: true)
        #expect(ProjectPageHints(defaults: defaults).pages(for: accountID) == 1)
    }

    @Test func successAfterFailureAtSameValueStillPersists() {
        // 回归：失败轮把内存降到 1，紧接着成功轮恰好也是 1——必须落盘，不能被「内存值未变」短路
        defer { cleanup() }
        let hints = ProjectPageHints(defaults: defaults)
        hints.set(4, for: accountID, success: true)
        hints.set(1, for: accountID, success: false)
        hints.set(1, for: accountID, success: true)
        #expect(ProjectPageHints(defaults: defaults).pages(for: accountID) == 1)
    }

    @Test func failedRoundDoesNotLeakThroughOtherAccountWrite() {
        // 回归：A 失败轮的降级值不能随 B 成功轮的整表写盘漏进跨启动提示
        defer { cleanup() }
        let other = "persist-hint-account-1111111111111"
        let hints = ProjectPageHints(defaults: defaults)
        hints.set(4, for: accountID, success: true)
        hints.set(1, for: accountID, success: false)
        hints.set(3, for: other, success: true)
        let restarted = ProjectPageHints(defaults: defaults)
        #expect(restarted.pages(for: accountID) == 4)
        #expect(restarted.pages(for: other) == 3)
    }

    @Test func unchangedValueDoesNotRewriteDefaults() {
        defer { cleanup() }
        let hints = ProjectPageHints(defaults: defaults)
        hints.set(4, for: accountID, success: true)
        let other = "persist-hint-account-1111111111111"
        hints.set(3, for: other, success: true)
        // 同值再 set 不改写 defaults：删掉后同值 set 不会把快照写回去
        defaults.removeObject(forKey: Self.key)
        hints.set(3, for: other, success: true)
        #expect(defaults.dictionary(forKey: Self.key) == nil)
        // 不同值会写回完整快照（含两个账号）
        hints.set(4, for: other, success: true)
        let stored = defaults.dictionary(forKey: Self.key) as? [String: Int]
        #expect(stored?[accountID] == 4)
        #expect(stored?[other] == 4)
    }

    /// 只登记 1 个账号路径：total_pages = 2，按 page 参数回包。
    private func registerTwoPageProjects(accountID: String) -> () -> Void {
        StubURLProtocol.register(path: "/client/v4/accounts/\(accountID)/pages/projects") { request in
            let page = Int(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
                .queryItems!.first { $0.name == "page" }!.value!)!
            let body = #"{"result":[],"result_info":{"page":\#(page),"per_page":10,"count":0,"total_count":20,"total_pages":2}}"#
            return StubURLProtocol.StubResponse(status: 200, headers: [:], body: Data(body.utf8))
        }
    }

    private func makeClient(pageHintsDefaults: UserDefaults?) -> CloudflareClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return CloudflareClient(
            session: URLSession(configuration: config),
            baseURL: CloudflareClient.apiRoot,
            pageHintsDefaults: pageHintsDefaults
        )
    }

    @Test func clientWritesHintsIntoInjectedContainer() async throws {
        defer { cleanup() }
        // 产品入口：注入容器的 client 把发现的页数写进该容器；
        // 同容器新 client 启动即带提示（翻页行为本身由 CloudflareClientTests 既有用例覆盖）
        let account = "persist-wire-\(UUID().uuidString)"
        let unregister = registerTwoPageProjects(accountID: account)
        defer { unregister() }
        _ = try await makeClient(pageHintsDefaults: defaults).projects(token: "t", accountID: account)
        #expect((defaults.dictionary(forKey: Self.key) as? [String: Int])?[account] == 2)
        #expect(makeClient(pageHintsDefaults: defaults).pageHints.pages(for: account) == 2)
        // 容器由调用方决定：没有顺手写进宿主 standard 域
        #expect((UserDefaults.standard.dictionary(forKey: Self.key) as? [String: Int])?[account] == nil)
    }

    @Test func defaultClientKeepsHintsInProcessOnly() async throws {
        // 默认（pageHintsDefaults = nil）：本实例照样用进程内提示，但任何容器都不落盘
        let account = "volatile-wire-\(UUID().uuidString)"
        let unregister = registerTwoPageProjects(accountID: account)
        defer { unregister() }
        let client = makeClient(pageHintsDefaults: nil)
        _ = try await client.projects(token: "t", accountID: account)
        #expect(client.pageHints.pages(for: account) == 2)
        #expect(makeClient(pageHintsDefaults: nil).pageHints.pages(for: account) == nil)
        #expect((UserDefaults.standard.dictionary(forKey: Self.key) as? [String: Int])?[account] == nil)
    }
}
