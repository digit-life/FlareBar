import Testing
import Foundation
import os
@testable import FlareCore

/// URLProtocol stub：按路径返回预设响应。
/// 多 suite 可并行注册各自路径（进程级单例，单 handler 会跨 suite 串扰）；
/// 路由未命中才回退全局 handler（仅离线模拟用）。
final class StubURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> StubResponse)?

    private static let routes = OSAllocatedUnfairLock<[String: @Sendable (URLRequest) -> StubResponse]>(initialState: [:])
    private static let lastRequests = OSAllocatedUnfairLock<[String: [URLRequest]]>(initialState: [:])

    /// 注册路径 handler，返回注销闭包（同 suite 内同路径复用/清理）。
    @discardableResult
    static func register(path: String, _ respond: @escaping @Sendable (URLRequest) -> StubResponse) -> () -> Void {
        routes.withLock { $0[path] = respond }
        return { routes.withLock { $0[path] = nil } }
    }

    static func unregisterAll() {
        routes.withLock { $0.removeAll() }
    }

    /// 按路径记录全部请求（并行 suite 各测各的 path，不互相覆盖）。
    static func recordedRequests(forPath path: String) -> [URLRequest] {
        lastRequests.withLock { $0[path] ?? [] }
    }

    static func lastRequest(forPath path: String) -> URLRequest? {
        recordedRequests(forPath: path).last
    }

    struct StubResponse {
        let status: Int
        let headers: [String: String]
        let body: Data
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let request = self.request
        if let url = request.url {
            Self.lastRequests.withLock { $0[url.path, default: []].append(request) }
        }
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let respond = Self.routes.withLock { $0[url.path] } ?? Self.handler
        guard let respond else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let response = respond(request)
        let http = HTTPURLResponse(url: url, statusCode: response.status, httpVersion: "HTTP/1.1", headerFields: response.headers)!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: response.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    /// URLProtocol 里 httpBody 恒 nil（走 bodyStream）：测试断言用。
    static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 4096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let read = stream.read(buffer, maxLength: bufferSize)
            guard read > 0 else { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

/// URLProtocol stub 是进程级资源，suite 内必须串行；跨 suite 靠路径隔离。
@Suite(.serialized)
struct CloudflareClientTests {
    private func makeClient() -> CloudflareClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return CloudflareClient(
            session: URLSession(configuration: config),
            baseURL: CloudflareClient.apiRoot
        )
    }

    @Test func accountsDecodesSingleAccount() async throws {
        let unregister = StubURLProtocol.register(path: "/client/v4/accounts") { _ in
            StubURLProtocol.StubResponse(
                status: 200, headers: [:],
                body: Data("""
                {"result":[{"id":"000000000000000000000000000000a1","name":"acct@example.com's Account","type":"standard"}],"success":true}
                """.utf8)
            )
        }
        defer { unregister() }
        let accounts = try await makeClient().accounts(token: "t")
        #expect(accounts == [CloudflareAccount(id: "000000000000000000000000000000a1", name: "acct@example.com's Account")])
    }

    @Test func projectsFollowsPagination() async throws {
        let envelope = """
        {"result":[],"result_info":{"page":%d,"per_page":10,"count":0,"total_count":12,"total_pages":2}}
        """
        let unregister = StubURLProtocol.register(path: "/client/v4/accounts/acc/pages/projects") { request in
            let page = Int(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
                .queryItems!.first { $0.name == "page" }!.value!)!
            return StubURLProtocol.StubResponse(status: 200, headers: [:], body: Data(String(format: envelope, page).utf8))
        }
        defer { unregister() }
        // result 为空也要等翻完 total_pages 才停——这里两页都空，共 2 次请求
        _ = try await makeClient().projects(token: "t", accountID: "acc")
        let requests = StubURLProtocol.recordedRequests(forPath: "/client/v4/accounts/acc/pages/projects")
        #expect(requests.count == 2)
        // 全路径断言：防双重 base path 回归
        #expect(requests.allSatisfy { $0.url?.path == "/client/v4/accounts/acc/pages/projects" })
    }

    @Test func projectsSpeculativePagesFollowCurrentTotalPages() async throws {
        // 同一 client 第二轮按上轮页数同时发各页；结果仍只以本轮 total_pages 为准（变少丢弃多余页，变多补拉）
        let total = OSAllocatedUnfairLock(initialState: 3)
        let unregister = StubURLProtocol.register(path: "/client/v4/accounts/acc-hint/pages/projects") { request in
            let page = Int(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
                .queryItems!.first { $0.name == "page" }!.value!)!
            let pages = total.withLock { $0 }
            // 越界页也回数据：断言丢弃靠的是本轮 total_pages，而不是越界页恰好为空
            let result = #"[{"id":"p\#(page)","name":"site-\#(page)"}]"#
            let body = #"{"result":\#(result),"result_info":{"page":\#(page),"per_page":10,"count":1,"total_count":\#(pages),"total_pages":\#(pages)}}"#
            return StubURLProtocol.StubResponse(status: 200, headers: [:], body: Data(body.utf8))
        }
        defer { unregister() }
        let client = makeClient()
        #expect(try await client.projects(token: "t", accountID: "acc-hint").map(\.id) == ["p1", "p2", "p3"])
        total.withLock { $0 = 1 }
        #expect(try await client.projects(token: "t", accountID: "acc-hint").map(\.id) == ["p1"])
        total.withLock { $0 = 2 }
        #expect(try await client.projects(token: "t", accountID: "acc-hint").map(\.id) == ["p1", "p2"])
    }

    @Test func projectsManyPagesKeepPageOrderAndRequestEachPageOnce() async throws {
        // 超过同时在途上限（4）的页数：冷启动（无页数提示）与热启动（按上轮页数推测）都按页序拼接、每页只请求一次
        let path = "/client/v4/accounts/acc-many/pages/projects"
        let unregister = StubURLProtocol.register(path: path) { request in
            let page = Int(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
                .queryItems!.first { $0.name == "page" }!.value!)!
            let body = #"{"result":[{"id":"p\#(page)a","name":"a\#(page)"},{"id":"p\#(page)b","name":"b\#(page)"}],"result_info":{"page":\#(page),"per_page":10,"total_count":14,"total_pages":7}}"#
            return StubURLProtocol.StubResponse(status: 200, headers: [:], body: Data(body.utf8))
        }
        defer { unregister() }
        let expected = (1...7).flatMap { ["p\($0)a", "p\($0)b"] }
        let client = makeClient()
        let before = StubURLProtocol.recordedRequests(forPath: path).count
        #expect(try await client.projects(token: "t", accountID: "acc-many").map(\.id) == expected)
        // 记住本轮页数：下一轮据此同时发出各页（稳态一个往返）
        #expect(client.pageHints.pages(for: "acc-many") == 7)
        #expect(try await client.projects(token: "t", accountID: "acc-many").map(\.id) == expected)
        let pages = StubURLProtocol.recordedRequests(forPath: path).dropFirst(before).compactMap {
            URLComponents(url: $0.url!, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "page" }?.value
        }
        #expect(pages.count == 14)
        #expect(Set(pages) == Set((1...7).map(String.init)))
    }

    @Test func projectsIgnoreFailuresOfOutOfRangeSpeculativePages() async throws {
        // 上轮 3 页、本轮只剩 1 页：越界的推测页报错也不算数，本轮照常成功
        let path = "/client/v4/accounts/acc-shrink/pages/projects"
        let unregister = StubURLProtocol.register(path: path) { request in
            let page = Int(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
                .queryItems!.first { $0.name == "page" }!.value!)!
            guard page == 1 else { return StubURLProtocol.StubResponse(status: 500, headers: [:], body: Data()) }
            let body = #"{"result":[{"id":"p1","name":"s1"}],"result_info":{"page":1,"per_page":10,"total_count":1,"total_pages":1}}"#
            return StubURLProtocol.StubResponse(status: 200, headers: [:], body: Data(body.utf8))
        }
        defer { unregister() }
        let client = makeClient()
        client.pageHints.set(3, for: "acc-shrink", success: true)
        #expect(try await client.projects(token: "t", accountID: "acc-shrink").map(\.id) == ["p1"])
        #expect(client.pageHints.pages(for: "acc-shrink") == 1)
    }

    @Test func projectsFailureResetsPageHintToSingleRequest() async throws {
        // 限流/离线期间不按旧页数每轮连发：失败一次后回到只试第 1 页
        let path = "/client/v4/accounts/acc-limited/pages/projects"
        let unregister = StubURLProtocol.register(path: path) { _ in
            StubURLProtocol.StubResponse(status: 429, headers: [:], body: Data())
        }
        defer { unregister() }
        let client = makeClient()
        client.pageHints.set(4, for: "acc-limited", success: true)
        _ = try? await client.projects(token: "t", accountID: "acc-limited")
        #expect(client.pageHints.pages(for: "acc-limited") == 1)
        // 第一轮被取消的推测页可能晚到 URLProtocol：按 token 区分两轮，不按时序切分
        _ = try? await client.projects(token: "t2", accountID: "acc-limited")
        let second = StubURLProtocol.recordedRequests(forPath: path).filter {
            $0.value(forHTTPHeaderField: "Authorization") == "Bearer t2"
        }
        #expect(second.count == 1)
    }

    @Test func projectsFailingLaterPageFailsWholeFetch() async throws {
        // 任一页失败整轮失败：不能把缺页的列表当成全量写进 ProjectStore
        let path = "/client/v4/accounts/acc-fail/pages/projects"
        let unregister = StubURLProtocol.register(path: path) { request in
            let page = Int(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
                .queryItems!.first { $0.name == "page" }!.value!)!
            if page == 3 {
                return StubURLProtocol.StubResponse(status: 429, headers: [:], body: Data())
            }
            let body = #"{"result":[{"id":"p\#(page)","name":"s\#(page)"}],"result_info":{"page":\#(page),"per_page":10,"total_count":3,"total_pages":3}}"#
            return StubURLProtocol.StubResponse(status: 200, headers: [:], body: Data(body.utf8))
        }
        defer { unregister() }
        await #expect(throws: CloudflareError.rateLimited(retryAfterSeconds: nil)) {
            _ = try await makeClient().projects(token: "t", accountID: "acc-fail")
        }
    }

    @Test func deploymentsFetchesFirstPageOnlyWithEnvAndPerPage() async throws {
        // 详情面板只消费最新一页：即使 total_pages=2 也只发一次请求（每 5–10s 全量翻页会打爆限流）
        let path = "/client/v4/accounts/acc/pages/projects/site/deployments"
        let unregister = StubURLProtocol.register(path: path) { _ in
            StubURLProtocol.StubResponse(
                status: 200, headers: [:],
                body: Data("""
                {"result":[{"id":"dep-1","environment":"production","url":"https://dep1.site.pages.dev"}],"result_info":{"page":1,"per_page":25,"count":1,"total_count":30,"total_pages":2}}
                """.utf8)
            )
        }
        defer { unregister() }
        let client = makeClient()
        let list = try await client.deployments(token: "t", accountID: "acc", projectName: "site", environment: .production)
        let requests = StubURLProtocol.recordedRequests(forPath: path)
        #expect(requests.count == 1)
        #expect(list.count == 1)
        #expect(list[0].id == "dep-1")

        // 全路径 + env/per_page query 断言（deployments per_page 上限 25，Phase 0 §3）
        let url = requests[0].url!
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        #expect(query.first { $0.name == "env" }?.value == "production")
        #expect(query.first { $0.name == "page" }?.value == "1")
        #expect(query.first { $0.name == "per_page" }?.value == "25")

        // preview tab：env 透传
        _ = try await client.deployments(token: "t", accountID: "acc", projectName: "site", environment: .preview)
        let previewRequests = StubURLProtocol.recordedRequests(forPath: path)
        let previewQuery = URLComponents(url: previewRequests.last!.url!, resolvingAgainstBaseURL: false)!.queryItems!
        #expect(previewQuery.first { $0.name == "env" }?.value == "preview")
    }

    @Test func buildLogsUsesExactPathAndDecodesTail() async throws {
        let path = "/client/v4/accounts/acc/pages/projects/site/deployments/d1/history/logs"
        let unregister = StubURLProtocol.register(path: path) { _ in
            StubURLProtocol.StubResponse(
                status: 200, headers: [:],
                body: Data("""
                {"result":{"total":1,"includes_container_logs":false,"data":[{"ts":"2026-10-01T13:00:26.159407Z","line":"Success: Your site was deployed!"}]},"success":true}
                """.utf8)
            )
        }
        defer { unregister() }
        let logs = try await makeClient().buildLogs(token: "t", accountID: "acc", projectName: "site", deploymentID: "d1")
        // 全路径断言在测试线程（contains 在 handler 里挡不住双重 base path 回归）
        let requests = StubURLProtocol.recordedRequests(forPath: path)
        #expect(requests.count == 1)
        #expect(logs.count == 1)
        #expect(logs[0].line.contains("Success"))
    }

    @Test func buildLogsRejectsCatchAllDeploymentResponse() async throws {
        // Phase 0 §7 陷阱：…/deployments/{id}/{任意后缀} 是 catch-all，200 返回部署对象本身。
        // 部署对象没有 result.data → 必须解码失败显式报错，不能把部署对象当日志。
        let path = "/client/v4/accounts/acc/pages/projects/site/deployments/d1/history/logs"
        let unregister = StubURLProtocol.register(path: path) { _ in
            StubURLProtocol.StubResponse(
                status: 200, headers: [:],
                body: Data("""
                {"result":{"id":"d1","environment":"production","latest_stage":{"name":"deploy","status":"failure"}},"success":true}
                """.utf8)
            )
        }
        defer { unregister() }
        await #expect(throws: DecodingError.self) {
            try await makeClient().buildLogs(token: "t", accountID: "acc", projectName: "site", deploymentID: "d1")
        }
    }

    @Test func tokenInvalidOn401() async {
        let unregister = StubURLProtocol.register(path: "/client/v4/accounts") { _ in
            StubURLProtocol.StubResponse(
                status: 401, headers: [:],
                body: Data("""
                {"success":false,"errors":[{"code":10000,"message":"Authentication error"}]}
                """.utf8)
            )
        }
        defer { unregister() }
        await #expect(throws: CloudflareError.tokenInvalid) {
            try await makeClient().accounts(token: "bad")
        }
    }

    @Test func permissionDeniedOn403() async {
        let unregister = StubURLProtocol.register(path: "/client/v4/accounts") { _ in
            StubURLProtocol.StubResponse(
                status: 403, headers: [:],
                body: Data("""
                {"success":false,"errors":[{"code":9109,"message":"Unauthorized to access requested resource"}]}
                """.utf8)
            )
        }
        defer { unregister() }
        await #expect(throws: CloudflareError.permissionDenied) {
            try await makeClient().accounts(token: "limited")
        }
    }

    @Test func rateLimitedCarriesRetryAfter() async {
        let unregister = StubURLProtocol.register(path: "/client/v4/accounts") { _ in
            StubURLProtocol.StubResponse(status: 429, headers: ["Retry-After": "7"], body: Data("{}".utf8))
        }
        defer { unregister() }
        do {
            _ = try await makeClient().accounts(token: "t")
            Issue.record("expected rateLimited")
        } catch let error as CloudflareError {
            #expect(error == .rateLimited(retryAfterSeconds: 7))
        } catch {
            Issue.record("wrong error type: \(error)")
        }
    }

    @Test func offlineOnTransportFailure() async {
        do {  // 未注册路径 + 无全局 handler → 传输失败
            
            _ = try await makeClient().accounts(token: "t")
            Issue.record("expected offline")
        } catch let error as CloudflareError {
            #expect(error == .offline)
        } catch {
            Issue.record("wrong error type: \(error)")
        }
    }

    @Test func apiErrorCarriesStructuredCode() async {
        let unregister = StubURLProtocol.register(path: "/client/v4/accounts") { _ in
            StubURLProtocol.StubResponse(
                status: 500, headers: [:],
                body: Data("""
                {"success":false,"errors":[{"code":8000069,"message":"You cannot update the source object."}]}
                """.utf8)
            )
        }
        defer { unregister() }
        do {
            _ = try await makeClient().accounts(token: "t")
            Issue.record("expected api error")
        } catch let error as CloudflareError {
            #expect(error == .api(status: 500, message: "You cannot update the source object.", code: 8000069))
            #expect(error.cloudflareCode == 8000069)
        } catch {
            Issue.record("wrong error type: \(error)")
        }
    }

    @Test func apiErrorWithoutEnvelopeHasNilCode() async {
        let unregister = StubURLProtocol.register(path: "/client/v4/accounts") { _ in
            StubURLProtocol.StubResponse(status: 500, headers: [:], body: Data("{}".utf8))
        }
        defer { unregister() }
        do {
            _ = try await makeClient().accounts(token: "t")
            Issue.record("expected api error")
        } catch let error as CloudflareError {
            #expect(error == .api(status: 500, message: "HTTP 500", code: nil))
            #expect(error.cloudflareCode == nil)
        } catch {
            Issue.record("wrong error type: \(error)")
        }
    }

    @Test func rollbackPostsExactPathAndDecodesDeployment() async throws {
        let path = "/client/v4/accounts/acc/pages/projects/site/deployments/old/rollback"
        let unregister = StubURLProtocol.register(path: path) { request in
            StubURLProtocol.StubResponse(
                status: 200, headers: [:],
                body: Data("""
                {"result":{"id":"old","environment":"production","url":"https://old.site.pages.dev","latest_stage":{"name":"deploy","status":"success"}},"success":true}
                """.utf8)
            )
        }
        defer { unregister() }
        let result = try await makeClient().rollbackDeployment(
            token: "t", accountID: "acc", projectName: "site", deploymentID: "old"
        )
        let request = try #require(StubURLProtocol.lastRequest(forPath: path))
        #expect(request.httpMethod == "POST")
        #expect(result.id == "old")
        #expect(result.environment == "production")
    }

    @Test func rollbackPreviewMaps8000040() async {
        let path = "/client/v4/accounts/acc/pages/projects/site/deployments/prev/rollback"
        let unregister = StubURLProtocol.register(path: path) { _ in
            StubURLProtocol.StubResponse(
                status: 400, headers: [:],
                body: Data("""
                {"success":false,"errors":[{"code":8000040,"message":"You cannot rollback to a preview deployment. You can only rollback to past production deployments."}]}
                """.utf8)
            )
        }
        defer { unregister() }
        do {
            _ = try await makeClient().rollbackDeployment(
                token: "t", accountID: "acc", projectName: "site", deploymentID: "prev"
            )
            Issue.record("expected api error")
        } catch let error as CloudflareError {
            #expect(error == .api(
                status: 400,
                message: "You cannot rollback to a preview deployment. You can only rollback to past production deployments.",
                code: 8000040
            ))
        } catch {
            Issue.record("wrong error type: \(error)")
        }
    }

    @Test func rollback403MapsToPagesEditRequired() async {
        let path = "/client/v4/accounts/acc/pages/projects/site/deployments/old/rollback"
        let unregister = StubURLProtocol.register(path: path) { _ in
            StubURLProtocol.StubResponse(
                status: 403, headers: [:],
                body: Data("""
                {"success":false,"errors":[{"code":9109,"message":"Unauthorized to access requested resource"}]}
                """.utf8)
            )
        }
        defer { unregister() }
        await #expect(throws: CloudflareError.api(
            status: 403, message: "Unauthorized to access requested resource", code: 9109
        )) {
            try await makeClient().rollbackDeployment(
                token: "t", accountID: "acc", projectName: "site", deploymentID: "old"
            )
        }
    }

    @Test func retryPostsExactPathAndDecodesNewDeployment() async throws {
        let path = "/client/v4/accounts/acc/pages/projects/site/deployments/fail/retry"
        let unregister = StubURLProtocol.register(path: path) { _ in
            StubURLProtocol.StubResponse(
                status: 200, headers: [:],
                body: Data("""
                {"result":{"id":"new","environment":"production","deployment_trigger":{"type":"github:push"},"latest_stage":{"name":"queued","status":"active"}},"success":true}
                """.utf8)
            )
        }
        defer { unregister() }
        let result = try await makeClient().retryDeployment(
            token: "t", accountID: "acc", projectName: "site", deploymentID: "fail"
        )
        let request = try #require(StubURLProtocol.lastRequest(forPath: path))
        #expect(request.httpMethod == "POST")
        #expect(result.id == "new")
        #expect(result.deploymentTrigger?.type == "github:push")
    }

    @Test func retryDirectUploadMaps8000055() async {
        let path = "/client/v4/accounts/acc/pages/projects/site/deployments/adhoc/retry"
        let unregister = StubURLProtocol.register(path: path) { _ in
            StubURLProtocol.StubResponse(
                status: 400, headers: [:],
                body: Data("""
                {"success":false,"errors":[{"code":8000055,"message":"You cannot retry a Direct Upload deployment. Retries are only possible for builds."}]}
                """.utf8)
            )
        }
        defer { unregister() }
        do {
            _ = try await makeClient().retryDeployment(
                token: "t", accountID: "acc", projectName: "site", deploymentID: "adhoc"
            )
            Issue.record("expected api error")
        } catch let error as CloudflareError {
            #expect(error == .api(
                status: 400,
                message: "You cannot retry a Direct Upload deployment. Retries are only possible for builds.",
                code: 8000055
            ))
        } catch {
            Issue.record("wrong error type: \(error)")
        }
    }

    @Test func retry403MapsToPagesEditRequired() async {
        let path = "/client/v4/accounts/acc/pages/projects/site/deployments/fail/retry"
        let unregister = StubURLProtocol.register(path: path) { _ in
            StubURLProtocol.StubResponse(
                status: 403, headers: [:],
                body: Data("""
                {"success":false,"errors":[{"code":9109,"message":"Unauthorized to access requested resource"}]}
                """.utf8)
            )
        }
        defer { unregister() }
        await #expect(throws: CloudflareError.api(
            status: 403, message: "Unauthorized to access requested resource", code: 9109
        )) {
            try await makeClient().retryDeployment(
                token: "t", accountID: "acc", projectName: "site", deploymentID: "fail"
            )
        }
    }

    @MainActor
    @Test func addTokenHTTP401LogsStatusAndCloudflareCodeWithoutToken() async {
        let secret = "cf-secret-token-should-never-appear"
        let unregister = StubURLProtocol.register(path: "/client/v4/accounts") { _ in
            StubURLProtocol.StubResponse(
                status: 401, headers: [:],
                body: Data("""
                {"success":false,"errors":[{"code":10000,"message":"Authentication error"}]}
                """.utf8)
            )
        }
        defer { unregister() }
        let recorder = RecordingFlareLog()
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: makeClient(), log: recorder)
        await #expect(throws: CloudflareError.tokenInvalid) {
            try await accounts.addToken(secret)
        }
        #expect(recorder.recorded == [
            TokenFlowLog.verificationStarted(),
            TokenFlowLog.httpFailure(status: 401, cloudflareCode: 10000),
        ])
        #expect(recorder.recorded.allSatisfy { !$0.contains(secret) })
    }

    @MainActor
    @Test func addTokenHTTP403LogsCloudflareCode() async {
        let unregister = StubURLProtocol.register(path: "/client/v4/accounts") { _ in
            StubURLProtocol.StubResponse(
                status: 403, headers: [:],
                body: Data("""
                {"success":false,"errors":[{"code":9109,"message":"Unauthorized to access requested resource"}]}
                """.utf8)
            )
        }
        defer { unregister() }
        let recorder = RecordingFlareLog()
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: makeClient(), log: recorder)
        await #expect(throws: CloudflareError.permissionDenied) {
            try await accounts.addToken("cf-limited-secret-should-not-appear")
        }
        #expect(recorder.recorded == [
            TokenFlowLog.verificationStarted(),
            TokenFlowLog.httpFailure(status: 403, cloudflareCode: 9109),
        ])
        #expect(recorder.recorded.allSatisfy { !$0.contains("cf-limited-secret-should-not-appear") })
    }

    @MainActor
    @Test func addTokenHTTP429LogsStatusAndCloudflareCode() async {
        let unregister = StubURLProtocol.register(path: "/client/v4/accounts") { _ in
            StubURLProtocol.StubResponse(
                status: 429, headers: ["Retry-After": "42"],
                body: Data("""
                {"success":false,"errors":[{"code":971,"message":"Cloudflare is throttling this request"}]}
                """.utf8)
            )
        }
        defer { unregister() }
        let recorder = RecordingFlareLog()
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: makeClient(), log: recorder)
        await #expect(throws: CloudflareError.rateLimited(retryAfterSeconds: 42)) {
            try await accounts.addToken("cf-throttled-secret-should-not-appear")
        }
        #expect(recorder.recorded == [
            TokenFlowLog.verificationStarted(),
            TokenFlowLog.httpFailure(status: 429, cloudflareCode: 971),
        ])
        #expect(recorder.recorded.allSatisfy { !$0.contains("cf-throttled-secret-should-not-appear") })
    }

    @MainActor
    @Test func addTokenOfflineLogsSingleOfflineLine() async {
        let recorder = RecordingFlareLog()
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: makeClient(), log: recorder)
        await #expect(throws: CloudflareError.offline) {  // 未注册路径 → 传输失败
            try await accounts.addToken("cf-offline-secret-should-not-appear")
        }
        #expect(recorder.recorded == [
            TokenFlowLog.verificationStarted(),
            TokenFlowLog.httpFailure(status: nil, cloudflareCode: nil),
        ])
        #expect(recorder.recorded.allSatisfy { !$0.contains("cf-offline-secret-should-not-appear") })
    }

    @Test func verifyTokenCarriesDiagnosticsWhileAccountsThrowsPlainError() async {
        let unregister = StubURLProtocol.register(path: "/client/v4/accounts") { _ in
            StubURLProtocol.StubResponse(
                status: 401, headers: [:],
                body: Data("""
                {"success":false,"errors":[{"code":10000,"message":"Authentication error"}]}
                """.utf8)
            )
        }
        defer { unregister() }
        let client = makeClient()
        // accounts()（restore / tick 同型）：仍是无 payload 的公开 CloudflareError
        await #expect(throws: CloudflareError.tokenInvalid) {
            try await client.accounts(token: "bad")
        }
        // verifyToken：诊断包装；underlying 仍是 UI 期望的公开类型
        do {
            _ = try await client.verifyToken("bad")
            Issue.record("expected TokenVerificationFailure")
        } catch let failure as TokenVerificationFailure {
            #expect(failure.status == 401)
            #expect(failure.cloudflareCode == 10000)
            #expect(failure.underlying == .tokenInvalid)
        } catch {
            Issue.record("wrong error type: \(error)")
        }
    }

    @Test func verifyTokenWithoutEnvelopeBodyOmitsCloudflareCode() async {
        let unregister = StubURLProtocol.register(path: "/client/v4/accounts") { _ in
            StubURLProtocol.StubResponse(status: 401, headers: [:], body: Data())
        }
        defer { unregister() }
        do {
            _ = try await makeClient().verifyToken("t")
            Issue.record("expected TokenVerificationFailure")
        } catch let failure as TokenVerificationFailure {
            #expect(failure.status == 401)
            #expect(failure.cloudflareCode == nil)
            #expect(failure.underlying == .tokenInvalid)
        } catch {
            Issue.record("wrong error type: \(error)")
        }
    }

    @Test func verifyTokenOfflineHasNilStatusAndCode() async {
        do {  // 未注册路径 + 无全局 handler → 传输失败
            _ = try await makeClient().verifyToken("t")
            Issue.record("expected TokenVerificationFailure")
        } catch let failure as TokenVerificationFailure {
            #expect(failure.status == nil)
            #expect(failure.cloudflareCode == nil)
            #expect(failure.underlying == .offline)
        } catch {
            Issue.record("wrong error type: \(error)")
        }
    }

    @Test func verifyTokenSucceedsSameAsAccounts() async throws {
        let unregister = StubURLProtocol.register(path: "/client/v4/accounts") { _ in
            StubURLProtocol.StubResponse(
                status: 200, headers: [:],
                body: Data("""
                {"result":[{"id":"000000000000000000000000000000a1","name":"One","type":"standard"}],"success":true}
                """.utf8)
            )
        }
        defer { unregister() }
        let client = makeClient()
        let viaAccounts = try await client.accounts(token: "t")
        let viaVerify = try await client.verifyToken("t")
        #expect(viaAccounts == viaVerify)
        #expect(viaVerify.map(\.id) == ["000000000000000000000000000000a1"])
    }

    @MainActor
    @Test func pollingTick401DoesNotLogTokenVerification() async throws {
        let accountID = "000000000000000000000000000000a1"
        let unregAccounts = StubURLProtocol.register(path: "/client/v4/accounts") { _ in
            StubURLProtocol.StubResponse(
                status: 200, headers: [:],
                body: Data("""
                {"result":[{"id":"\(accountID)","name":"One","type":"standard"}],"success":true}
                """.utf8)
            )
        }
        let unregProjects = StubURLProtocol.register(
            path: "/client/v4/accounts/\(accountID)/pages/projects"
        ) { _ in
            StubURLProtocol.StubResponse(
                status: 401, headers: [:],
                body: Data("""
                {"success":false,"errors":[{"code":10000,"message":"Authentication error"}]}
                """.utf8)
            )
        }
        defer { unregAccounts(); unregProjects() }
        let recorder = RecordingFlareLog()
        let client = makeClient()
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: client, log: recorder)
        _ = try await accounts.addToken("t")
        #expect(recorder.recorded == [
            TokenFlowLog.verificationStarted(),
            TokenFlowLog.verificationSucceeded(accountCount: 1),
        ])
        let projects = ProjectStore()
        await PollingEngine(api: client, accounts: accounts, projects: projects).tick()
        // tick 的 401 不追加 token verification 失败行（INFO 不被轮询刷屏）
        #expect(recorder.recorded == [
            TokenFlowLog.verificationStarted(),
            TokenFlowLog.verificationSucceeded(accountCount: 1),
        ])
        #expect(accounts.accounts.first?.state == .tokenInvalid)
    }

    @Test func createProjectPostsNameAndProductionBranch() async throws {
        let path = "/client/v4/accounts/acc/pages/projects"
        let unregister = StubURLProtocol.register(path: path) { _ in
            StubURLProtocol.StubResponse(
                status: 200, headers: [:],
                body: Data("""
                {"result":{"id":"p1","name":"my-site","production_branch":"main"},"success":true}
                """.utf8)
            )
        }
        defer { unregister() }
        let created = try await makeClient().createProject(
            token: "t", accountID: "acc", name: "my-site", productionBranch: "main"
        )
        #expect(created.id == "p1")
        #expect(created.name == "my-site")
        #expect(created.productionBranch == "main")
        let request = try #require(StubURLProtocol.lastRequest(forPath: path))
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let json = try #require(
            JSONSerialization.jsonObject(with: StubURLProtocol.body(of: request)) as? [String: Any]
        )
        #expect(json["name"] as? String == "my-site")
        #expect(json["production_branch"] as? String == "main")
        #expect(json.count == 2)
    }

    @Test func createProjectConflictKeepsAPIEnvelope() async {
        let path = "/client/v4/accounts/acc/pages/projects"
        let unregister = StubURLProtocol.register(path: path) { _ in
            StubURLProtocol.StubResponse(
                status: 400, headers: [:],
                body: Data("""
                {"success":false,"errors":[{"code":8000009,"message":"Project already exists. Please choose a different project name."}]}
                """.utf8)
            )
        }
        defer { unregister() }
        await #expect(throws: CloudflareError.api(
            status: 400,
            message: "Project already exists. Please choose a different project name.",
            code: 8000009
        )) {
            try await makeClient().createProject(
                token: "t", accountID: "acc", name: "taken-name", productionBranch: "main"
            )
        }
    }

    @Test func createProject403KeepsAPIEnvelope() async {
        let path = "/client/v4/accounts/acc/pages/projects"
        let unregister = StubURLProtocol.register(path: path) { _ in
            StubURLProtocol.StubResponse(
                status: 403, headers: [:],
                body: Data("""
                {"success":false,"errors":[{"code":9109,"message":"Unauthorized to access requested resource"}]}
                """.utf8)
            )
        }
        defer { unregister() }
        await #expect(throws: CloudflareError.api(
            status: 403, message: "Unauthorized to access requested resource", code: 9109
        )) {
            try await makeClient().createProject(
                token: "t", accountID: "acc", name: "site", productionBranch: "main"
            )
        }
    }

    @Test func createProjectInvalidNameKeepsAPIEnvelope() async {
        let path = "/client/v4/accounts/acc/pages/projects"
        let unregister = StubURLProtocol.register(path: path) { _ in
            StubURLProtocol.StubResponse(
                status: 400, headers: [:],
                body: Data("""
                {"success":false,"errors":[{"code":8000004,"message":"Invalid project name"}]}
                """.utf8)
            )
        }
        defer { unregister() }
        do {
            _ = try await makeClient().createProject(
                token: "t", accountID: "acc", name: "Bad Name", productionBranch: "main"
            )
            Issue.record("expected api error")
        } catch let error as CloudflareError {
            #expect(error == .api(status: 400, message: "Invalid project name", code: 8000004))
        } catch {
            Issue.record("wrong error type: \(error)")
        }
    }

    @Test func createProject409KeepsAPIEnvelope() async {
        let path = "/client/v4/accounts/acc/pages/projects"
        let unregister = StubURLProtocol.register(path: path) { _ in
            StubURLProtocol.StubResponse(
                status: 409, headers: [:],
                body: Data("""
                {"success":false,"errors":[{"code":8000010,"message":"already in use"}]}
                """.utf8)
            )
        }
        defer { unregister() }
        await #expect(throws: CloudflareError.api(
            status: 409, message: "already in use", code: 8000010
        )) {
            try await makeClient().createProject(
                token: "t", accountID: "acc", name: "dup", productionBranch: "main"
            )
        }
    }

    @Test func write403APIIsNotCredentialFailure() {
        let write403 = CloudflareError.api(
            status: 403, message: "Unauthorized to access requested resource", code: 9109
        )
        #expect(!write403.isCredentialFailure)
        #expect(write403.credentialFailure == nil)
        #expect(write403.httpStatus == 403)
        #expect(write403.cloudflareCode == 9109)
        #expect(CloudflareError.permissionDenied.isCredentialFailure)
        #expect(CloudflareError.permissionDenied.credentialFailure == .permissionDenied)
        #expect(CloudflareError.tokenInvalid.isCredentialFailure)
        #expect(CloudflareError.tokenInvalid.credentialFailure == .tokenInvalid)
        #expect(CloudflareError.opaque.httpStatus == nil)
    }

    // MARK: 路径段百分号编码（review P3 防御）：appending(path:) 会转义空格 / ? / # / %，
    // 但把段内 "/" 当分隔符拆段、对已编码 "%" 再转义；路径统一经 apiPath 逐段编码。

    @Test func apiPathEncodesReservedCharactersPerSegment() {
        // 段内 "/" 编码为 %2F（不拆段）；空格 / "?" / "#" / "%" 转义；普通名与 hex id 原样不变
        #expect(
            CloudflareClient.apiPath("accounts", "acc", "pages", "projects", "a b/c?d", "deployments")
                == "accounts/acc/pages/projects/a%20b%2Fc%3Fd/deployments"
        )
        #expect(
            CloudflareClient.apiPath("accounts", "acc", "pages", "projects", "50%off")
                == "accounts/acc/pages/projects/50%25off"
        )
        #expect(
            CloudflareClient.apiPath("accounts", "000000000000000000000000000000a1", "pages", "projects", "my-site")
                == "accounts/000000000000000000000000000000a1/pages/projects/my-site"
        )
    }

    @Test func deploymentsRequestKeepsEncodedProjectSegment() async throws {
        // 真实请求 URL：段内 "/" 是 %2F（一段路径），"?" 是 %3F（不变成 query 分隔符）
        let path = "/client/v4/accounts/acc/pages/projects/a b/c?d/deployments"
        let unregister = StubURLProtocol.register(path: path) { _ in
            StubURLProtocol.StubResponse(
                status: 200, headers: [:],
                body: Data("""
                {"result":[],"result_info":{"page":1,"per_page":25,"count":0,"total_count":0,"total_pages":0}}
                """.utf8)
            )
        }
        defer { unregister() }
        _ = try await makeClient().deployments(
            token: "t", accountID: "acc", projectName: "a b/c?d", environment: .production
        )
        let request = try #require(StubURLProtocol.lastRequest(forPath: path))
        #expect(request.url!.absoluteString.contains("/projects/a%20b%2Fc%3Fd/deployments"))
        // "?" 已转义：query 仍然只有 env/page/per_page，没有混进路径的残渣
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
        #expect(query.first { $0.name == "env" }?.value == "production")
        #expect(query.map(\.name) == ["env", "page", "per_page"])
    }
}
