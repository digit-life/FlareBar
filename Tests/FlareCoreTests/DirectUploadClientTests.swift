import Testing
import Foundation
@testable import FlareCore

// MARK: - 直传端点 wire format（StubURLProtocol 路由注册断言真实 HTTP 形态，Phase 0 §5.1）

@Suite(.serialized)
struct DirectUploadClientTests {
    private func makeClient() -> CloudflareClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return CloudflareClient(session: URLSession(configuration: config), baseURL: CloudflareClient.apiRoot)
    }

    /// url path 唯一，suite 间并行注册互不干扰。
    @Test func uploadTokenUsesGetMethod() async throws {
        StubURLProtocol.register(path: "/client/v4/accounts/acc/pages/projects/wire-site/upload-token") { _ in
            .init(status: 200, headers: [:], body: Data(#"{"result":{"jwt":"jwt-123"}}"#.utf8))
        }
        let jwt = try await makeClient().uploadToken(token: "oauth", accountID: "acc", projectName: "wire-site")
        #expect(jwt == "jwt-123")
        let request = try #require(StubURLProtocol.lastRequest(forPath: "/client/v4/accounts/acc/pages/projects/wire-site/upload-token"))
        #expect(request.httpMethod == "GET")  // POST 返回 1001 method_not_allowed（Phase 0 §5.1）
    }

    @Test func uploadTokenEncodesProjectSegment() async throws {
        // projectName 白名单内不会有保留字符；路径拼装仍逐段编码（review P3 防御）：
        // 段内 "/" 是 %2F 一段路径，"?" 不变成 query 分隔符
        let path = "/client/v4/accounts/acc/pages/projects/a b/c?d/upload-token"
        StubURLProtocol.register(path: path) { _ in
            .init(status: 200, headers: [:], body: Data(#"{"result":{"jwt":"jwt-9"}}"#.utf8))
        }
        let jwt = try await makeClient().uploadToken(token: "oauth", accountID: "acc", projectName: "a b/c?d")
        #expect(jwt == "jwt-9")
        let request = try #require(StubURLProtocol.lastRequest(forPath: path))
        #expect(request.url!.absoluteString.contains("/projects/a%20b%2Fc%3Fd/upload-token"))
    }

    @Test func uploadToken403MapsToPagesEditRequired() async {
        let path = "/client/v4/accounts/acc/pages/projects/edit-site/upload-token"
        let unregister = StubURLProtocol.register(path: path) { _ in
            .init(
                status: 403, headers: [:],
                body: Data(#"{"success":false,"errors":[{"code":9109,"message":"Unauthorized to access requested resource"}]}"#.utf8)
            )
        }
        defer { unregister() }
        await #expect(throws: CloudflareError.api(
            status: 403, message: "Unauthorized to access requested resource", code: 9109
        )) {
            _ = try await makeClient().uploadToken(token: "t", accountID: "acc", projectName: "edit-site")
        }
    }

    @Test func checkMissingPostsHashesWithJWTBearer() async throws {
        StubURLProtocol.register(path: "/client/v4/pages/assets/check-missing") { _ in
            .init(status: 200, headers: [:], body: Data(#"{"result":["missing-hash"]}"#.utf8))
        }
        let missing = try await makeClient().checkMissingAssets(jwt: "jwt-123", hashes: ["h1", "missing-hash"])
        #expect(missing == ["missing-hash"])
        let request = try #require(StubURLProtocol.lastRequest(forPath: "/client/v4/pages/assets/check-missing"))  // 无 account 段
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer jwt-123")  // JWT 不是 OAuth token
        let body = String(decoding: StubURLProtocol.body(of: request), as: UTF8.self)
        #expect(body.contains(#""hashes":["h1","missing-hash"]"#))
    }

    @Test func uploadAssetsSendsBase64ItemsAndFailsOnPartialSuccess() async throws {
        let asset = SiteAsset(path: "index.html", data: Data("<html>hi</html>".utf8), contentType: "text/html")
        StubURLProtocol.register(path: "/client/v4/pages/assets/upload") { _ in
            .init(status: 200, headers: [:], body: Data(#"{"result":{"successful_key_count":1,"unsuccessful_keys":[]}}"#.utf8))
        }
        let count = try await makeClient().uploadAssets(jwt: "jwt", assets: [asset])
        #expect(count == 1)
        let request = try #require(StubURLProtocol.lastRequest(forPath: "/client/v4/pages/assets/upload"))
        let body = StubURLProtocol.body(of: request)
        // JSONEncoder 会转义 "/"，断言用结构化解析而非字符串匹配
        let items = try #require(JSONSerialization.jsonObject(with: body) as? [[String: Any]])
        #expect(items.count == 1)
        let item = try #require(items.first)
        #expect(item["key"] as? String == asset.key)
        #expect(item["value"] as? String == Data("<html>hi</html>".utf8).base64EncodedString())
        #expect(item["base64"] as? Bool == true)  // JSON 数组 base64 形态，不是 multipart
        #expect((item["metadata"] as? [String: Any])?["contentType"] as? String == "text/html")

        // 部分失败必须显式报错：缺文件就提交 manifest 会线上 404
        StubURLProtocol.register(path: "/client/v4/pages/assets/upload") { _ in
            .init(status: 200, headers: [:], body: Data(#"{"result":{"successful_key_count":0,"unsuccessful_keys":["h1"]}}"#.utf8))
        }
        await #expect(throws: CloudflareError.self) {
            try await makeClient().uploadAssets(jwt: "jwt", assets: [asset])
        }
    }

    /// 手工拼接的请求体必须是合法 JSON：多个资产、空文件、需要转义的 contentType 都要能被解析回来。
    @Test func uploadBodyIsValidJSONForSeveralAssets() throws {
        let assets = [
            SiteAsset(path: "index.html", data: Data("<html>hi</html>".utf8), contentType: "text/html"),
            SiteAsset(path: "empty.txt", data: Data(), contentType: "text/plain"),
            SiteAsset(path: "odd.bin", data: Data([0, 255, 62, 63, 250]), contentType: #"x/"quoted"\type"#),
        ]
        let body = try CloudflareClient.uploadBody(assets)
        let items = try #require(JSONSerialization.jsonObject(with: body) as? [[String: Any]])
        #expect(items.count == 3)
        for (item, asset) in zip(items, assets) {
            #expect(item["key"] as? String == asset.key)
            #expect(item["value"] as? String == asset.data.base64EncodedString())
            #expect(item["base64"] as? Bool == true)
            #expect((item["metadata"] as? [String: Any])?["contentType"] as? String == asset.contentType)
        }
        #expect(try CloudflareClient.uploadBody([]) == Data("[]".utf8))
    }

    @Test func createDeploymentMultipartShape() async throws {
        StubURLProtocol.register(path: "/client/v4/accounts/acc/pages/projects/wire-site/deployments") { _ in
            .init(status: 200, headers: [:], body: Data(#"{"result":{"id":"dep-1","environment":"preview"}}"#.utf8))
        }
        let deployment = try await makeClient().createDeployment(
            token: "oauth", accountID: "acc", projectName: "wire-site",
            manifest: ["/index.html": "abc123"], branch: "preview", commitMessage: "FlareBar 拖拽直传"
        )
        #expect(deployment.id == "dep-1")
        let request = try #require(StubURLProtocol.lastRequest(forPath: "/client/v4/accounts/acc/pages/projects/wire-site/deployments"))
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer oauth")
        let contentType = try #require(request.value(forHTTPHeaderField: "Content-Type"))
        #expect(contentType.hasPrefix("multipart/form-data; boundary="))
        let boundary = String(contentType.split(separator: "=").last!)
        let body = String(decoding: StubURLProtocol.body(of: request), as: UTF8.self)
        // JSONSerialization/JSONEncoder 都会把 "/" 转义成 "\/"（与 curl 原样 "/" 语义等价，服务端都收）：
        // 断言前先反转义
        let unescaped = body.replacingOccurrences(of: "\\/", with: "/")
        #expect(unescaped.contains(#"Content-Disposition: form-data; name="manifest"; type="application/json""#))
        #expect(unescaped.contains(#"{"/index.html":"abc123"}"#))  // manifest 键带前导 /
        #expect(body.contains(#"name="branch""#) && body.contains("\r\npreview\r\n"))
        #expect(body.hasPrefix("--\(boundary)"))
        #expect(body.hasSuffix("--\(boundary)--\r\n"))
    }

    /// 回归：桶上传曾与轮询共用「整请求 30s」的会话，慢速上行必然超时。
    @Test func uploadSessionOutlivesReadTimeouts() {
        let client = CloudflareClient()
        #expect(client.session.configuration.timeoutIntervalForResource == 30)
        #expect(client.uploadSession.configuration.timeoutIntervalForRequest == CloudflareClient.uploadIdleTimeout)
        #expect(client.uploadSession.configuration.timeoutIntervalForResource == CloudflareClient.uploadTotalTimeout)
        #expect(CloudflareClient.uploadTotalTimeout >= 600)
    }

    /// 注入了会话（URLProtocol 桩）而没给 uploadSession：上传必须走同一个会话，否则桩拦不到。
    @Test func injectedSessionAlsoCarriesUploads() {
        let session = URLSession(configuration: .ephemeral)
        let client = CloudflareClient(session: session, baseURL: CloudflareClient.apiRoot)
        #expect(client.uploadSession === session)
    }

    @Test func createDeployment403MapsToPagesEditRequired() async {
        let path = "/client/v4/accounts/acc/pages/projects/edit-site/deployments"
        let unregister = StubURLProtocol.register(path: path) { _ in
            .init(
                status: 403, headers: [:],
                body: Data(#"{"success":false,"errors":[{"code":9109,"message":"Unauthorized to access requested resource"}]}"#.utf8)
            )
        }
        defer { unregister() }
        await #expect(throws: CloudflareError.api(
            status: 403, message: "Unauthorized to access requested resource", code: 9109
        )) {
            _ = try await makeClient().createDeployment(
                token: "t", accountID: "acc", projectName: "edit-site",
                manifest: ["/index.html": "abc"], branch: "preview", commitMessage: "msg"
            )
        }
    }
}
