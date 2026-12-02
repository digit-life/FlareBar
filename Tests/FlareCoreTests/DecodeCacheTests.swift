import Testing
import Foundation
@testable import FlareCore

/// 轮询解码缓存：响应字节不变时跳过 JSON 解码（网络照发，语义 = 确定性解码）。
struct DecodeCacheTests {
    private func makeClient() -> CloudflareClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return CloudflareClient(
            session: URLSession(configuration: config),
            baseURL: CloudflareClient.apiRoot
        )
    }

    private func projectJSON(id: String, name: String) -> String {
        """
        {"result":[{"id":"\(id)","name":"\(name)","subdomain":"\(name).pages.dev"}],\
        "result_info":{"page":1,"per_page":10,"count":1,"total_count":1,"total_pages":1}}
        """
    }

    @Test func unchangedResponseBytesSkipDecodeButKeepNetwork() async throws {
        let path = "/client/v4/accounts/cache-a/pages/projects"
        let body = projectJSON(id: "p1", name: "site-a")
        let unregister = StubURLProtocol.register(path: path) { _ in
            StubURLProtocol.StubResponse(status: 200, headers: [:], body: Data(body.utf8))
        }
        defer { unregister() }
        let client = makeClient()
        let first = try await client.projects(token: "t", accountID: "cache-a")
        #expect(client.projectsCache.stats().misses == 1)
        #expect(client.projectsCache.stats().hits == 0)
        let second = try await client.projects(token: "t", accountID: "cache-a")
        #expect(client.projectsCache.stats().hits == 1)
        #expect(client.projectsCache.stats().misses == 1)
        #expect(first == second)
        // 网络照发：缓存只省解码，不省请求（服务端数据权威不变）
        #expect(StubURLProtocol.recordedRequests(forPath: path).count == 2)
        #expect(second.first?.name == "site-a")
    }

    @Test func changedResponseBytesReDecode() async throws {
        let path = "/client/v4/accounts/cache-b/pages/projects"
        let firstBody = projectJSON(id: "p1", name: "site-b")
        let secondBody = projectJSON(id: "p1", name: "site-b-renamed")
        let unregisterFirst = StubURLProtocol.register(path: path) { _ in
            StubURLProtocol.StubResponse(status: 200, headers: [:], body: Data(firstBody.utf8))
        }
        defer { unregisterFirst() }
        let client = makeClient()
        _ = try await client.projects(token: "t", accountID: "cache-b")
        // 同 suite 同路径复用注册：换响应体后字节不同，必须重新解码
        let unregisterSecond = StubURLProtocol.register(path: path) { _ in
            StubURLProtocol.StubResponse(status: 200, headers: [:], body: Data(secondBody.utf8))
        }
        defer { unregisterSecond() }
        let refreshed = try await client.projects(token: "t", accountID: "cache-b")
        #expect(client.projectsCache.stats().misses == 2)
        #expect(refreshed.first?.name == "site-b-renamed")
    }

    @Test func accountsAndEnvironmentsUseSeparateKeys() async throws {
        // 同一响应字节给两个账号/两个环境：键隔离，各自解码一次，互不串结果
        let pathA = "/client/v4/accounts/cache-c/pages/projects"
        let pathB = "/client/v4/accounts/cache-d/pages/projects"
        let body = projectJSON(id: "p1", name: "shared-name")
        let unregisterA = StubURLProtocol.register(path: pathA) { _ in
            StubURLProtocol.StubResponse(status: 200, headers: [:], body: Data(body.utf8))
        }
        defer { unregisterA() }
        let unregisterB = StubURLProtocol.register(path: pathB) { _ in
            StubURLProtocol.StubResponse(status: 200, headers: [:], body: Data(body.utf8))
        }
        defer { unregisterB() }
        let client = makeClient()
        _ = try await client.projects(token: "t", accountID: "cache-c")
        _ = try await client.projects(token: "t", accountID: "cache-d")
        #expect(client.projectsCache.stats().misses == 2)

        let deployPath = "/client/v4/accounts/cache-e/pages/projects/proj/deployments"
        let prodBody = """
        {"result":[{"id":"d-prod","environment":"production"}],"success":true,\
        "result_info":{"page":1,"per_page":25,"count":1,"total_count":1,"total_pages":1}}
        """
        let prevBody = """
        {"result":[{"id":"d-prev","environment":"preview"}],"success":true,\
        "result_info":{"page":1,"per_page":25,"count":1,"total_count":1,"total_pages":1}}
        """
        let unregisterDeploy = StubURLProtocol.register(path: deployPath) { request in
            let env = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
                .queryItems!.first { $0.name == "env" }!.value!
            let body = env == "production" ? prodBody : prevBody
            return StubURLProtocol.StubResponse(status: 200, headers: [:], body: Data(body.utf8))
        }
        defer { unregisterDeploy() }
        let client2 = makeClient()
        let prod1 = try await client2.deployments(token: "t", accountID: "cache-e", projectName: "proj", environment: .production)
        let prev = try await client2.deployments(token: "t", accountID: "cache-e", projectName: "proj", environment: .preview)
        let prod2 = try await client2.deployments(token: "t", accountID: "cache-e", projectName: "proj", environment: .production)
        #expect(client2.deploymentsCache.stats().misses == 2)
        #expect(client2.deploymentsCache.stats().hits == 1)
        #expect(prod1.first?.id == "d-prod")
        #expect(prod2.first?.id == "d-prod")
        #expect(prev.first?.id == "d-prev")
    }

    @Test func overwritingExistingKeyAtCapacityKeepsOtherEntries() throws {
        // 回归：满载时同键覆盖（响应变化）不该触发整表清空
        let cache = DecodeCache<String>(maxEntries: 2)
        var decodeCount = 0
        func decode(_ data: Data) throws -> String {
            decodeCount += 1
            return String(decoding: data, as: UTF8.self)
        }
        _ = try cache.value(forKey: "a", data: Data("1".utf8), decode: decode)
        _ = try cache.value(forKey: "b", data: Data("1".utf8), decode: decode)
        _ = try cache.value(forKey: "a", data: Data("2".utf8), decode: decode)
        #expect(decodeCount == 3)
        _ = try cache.value(forKey: "b", data: Data("1".utf8), decode: decode)
        #expect(decodeCount == 3)
    }

    @Test func genericCacheEvictsAndPropagatesErrors() throws {
        let cache = DecodeCache<String>(maxEntries: 2)
        var decodeCount = 0
        func decode(_ data: Data) throws -> String {
            decodeCount += 1
            guard !data.isEmpty else { throw CloudflareError.offline }
            return String(decoding: data, as: UTF8.self)
        }
        // 命中：同键同字节复用
        #expect(try cache.value(forKey: "k", data: Data("a".utf8), decode: decode) == "a")
        #expect(try cache.value(forKey: "k", data: Data("a".utf8), decode: decode) == "a")
        #expect(decodeCount == 1)
        #expect(cache.stats() == (hits: 1, misses: 1))
        // 同键不同字节：重解码并覆盖
        #expect(try cache.value(forKey: "k", data: Data("b".utf8), decode: decode) == "b")
        #expect(decodeCount == 2)
        // 逐出：超出上限整体清空，之后重新解码
        _ = try cache.value(forKey: "x", data: Data("x".utf8), decode: decode)
        _ = try cache.value(forKey: "y", data: Data("y".utf8), decode: decode)
        #expect(try cache.value(forKey: "k", data: Data("b".utf8), decode: decode) == "b")
        #expect(decodeCount == 5)
        // 解码失败：错误原样抛出，不落缓存
        #expect(throws: CloudflareError.offline.self) {
            try cache.value(forKey: "e", data: Data(), decode: decode)
        }
        #expect(throws: CloudflareError.offline.self) {
            try cache.value(forKey: "e", data: Data(), decode: decode)
        }
        #expect(decodeCount == 7)
    }
}
