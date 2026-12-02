import Foundation

/// 直传五端点抽象（Phase 0 §5.1 实测请求形态）。产品走 CloudflareClient；状态机测试用 stub。
public protocol DirectUploadAPI: Sendable {
    /// GET /accounts/{acc}/pages/projects/{name}/upload-token —— 资产上传 JWT（GET 不是 POST）。
    func uploadToken(token: String, accountID: String, projectName: String) async throws -> String
    /// POST /pages/assets/check-missing（Bearer=JWT）—— 服务端哈希缓存查缺，返回缺失哈希。
    func checkMissingAssets(jwt: String, hashes: [String]) async throws -> [String]
    /// POST /pages/assets/upload（Bearer=JWT）—— JSON 数组 base64 上传，返回成功 key 数。
    func uploadAssets(jwt: String, assets: [SiteAsset]) async throws -> Int
    /// POST /pages/assets/upsert-hashes（Bearer=JWT）—— 标记归属；失败仅警告不阻塞（Phase 0 §5.1）。
    func upsertHashes(jwt: String, hashes: [String]) async throws
    /// POST /accounts/{acc}/pages/projects/{name}/deployments —— multipart 提交 manifest，
    /// manifest 键必须带前导 "/"；branch = production_branch 落 production，其余落 preview（Phase 0 §5.3）。
    func createDeployment(
        token: String, accountID: String, projectName: String,
        manifest: [String: String], branch: String, commitMessage: String
    ) async throws -> Deployment
}

extension CloudflareClient: DirectUploadAPI {
    public func uploadToken(token: String, accountID: String, projectName: String) async throws -> String {
        struct Response: Decodable {
            struct Payload: Decodable {
                let jwt: String
            }
            let result: Payload
        }
        let data = try await get(
            Self.apiPath("accounts", accountID, "pages", "projects", projectName, "upload-token"), token: token,
            intent: .write
        )
        return try FlareJSON.decoder().decode(Response.self, from: data).result.jwt
    }

    public func checkMissingAssets(jwt: String, hashes: [String]) async throws -> [String] {
        struct Response: Decodable { let result: [String] }
        let body = try JSONSerialization.data(withJSONObject: ["hashes": hashes])
        let data = try await post(
            "pages/assets/check-missing", token: jwt, httpBody: body,
            contentType: "application/json"
        )
        return try FlareJSON.decoder().decode(Response.self, from: data).result
    }

    public func uploadAssets(jwt: String, assets: [SiteAsset]) async throws -> Int {
        struct Response: Decodable {
            struct Payload: Decodable {
                let successfulKeyCount: Int
                let unsuccessfulKeys: [String]
                enum CodingKeys: String, CodingKey {
                    case successfulKeyCount = "successful_key_count"
                    case unsuccessfulKeys = "unsuccessful_keys"
                }
            }
            let result: Payload
        }
        let data = try await post(
            "pages/assets/upload", token: jwt,
            httpBody: try Self.uploadBody(assets),
            contentType: "application/json",
            session: uploadSession
        )
        let payload = try FlareJSON.decoder().decode(Response.self, from: data).result
        // 部分失败也算失败：缺文件就提交 manifest 会导致线上 404，不能假装成功
        if payload.successfulKeyCount != assets.count || !payload.unsuccessfulKeys.isEmpty {
            throw CloudflareError.api(
                status: 200,
                message: String(
                    localized: "Incomplete asset upload: \(payload.successfulKeyCount)/\(assets.count) succeeded, failed keys: \(payload.unsuccessfulKeys.prefix(5).joined(separator: ", "))",
                    bundle: .module
                ),
                code: nil
            )
        }
        return payload.successfulKeyCount
    }

    public func upsertHashes(jwt: String, hashes: [String]) async throws {
        struct Response: Decodable {}
        let body = try JSONSerialization.data(withJSONObject: ["hashes": hashes])
        let data = try await post(
            "pages/assets/upsert-hashes", token: jwt, httpBody: body,
            contentType: "application/json"
        )
        _ = try? FlareJSON.decoder().decode(Response.self, from: data)
        // Phase 0 §5.1：upsert 失败仅警告不阻塞——传输层错误仍抛出（离线/限流），解码宽松
    }

    public func createDeployment(
        token: String, accountID: String, projectName: String,
        manifest: [String: String], branch: String, commitMessage: String
    ) async throws -> Deployment {
        struct Response: Decodable { let result: Deployment }
        let boundary = "flarebar-\(UUID().uuidString)"
        // JSON 库会把 "/" 转义成 "\/"——与 Phase 0 curl 原样 "/" 语义等价，服务端均接受
        let manifestData = try JSONSerialization.data(withJSONObject: manifest)
        let body = Self.multipart(
            boundary: boundary,
            fields: [
                ("branch", branch),
                ("commit_message", commitMessage),
            ],
            jsonField: ("manifest", manifestData)
        )
        let data = try await post(
            Self.apiPath("accounts", accountID, "pages", "projects", projectName, "deployments"),
            token: token, httpBody: body,
            contentType: "multipart/form-data; boundary=\(boundary)"
        )
        return try FlareJSON.decoder().decode(Response.self, from: data).result
    }

    // MARK: - 桶上传请求体

    /// `[{"key":…,"value":"<base64>","metadata":{"contentType":…},"base64":true},…]`（Phase 0 §5.1）。
    /// 手工拼接：base64 字节直接写进请求体。原先 `base64EncodedString()` + `JSONEncoder` 会让每个在途的桶
    /// 多驻留两份 1.33× 的拷贝。key / contentType 仍经 JSONEncoder 转义；base64 字母表不含需要转义的字符。
    static func uploadBody(_ assets: [SiteAsset]) throws -> Data {
        let encoder = JSONEncoder()
        var body = Data()
        body.reserveCapacity(assets.reduce(2) { $0 + ($1.data.count + 2) / 3 * 4 + 128 })
        body.append(UInt8(ascii: "["))
        for (index, asset) in assets.enumerated() {
            if index > 0 { body.append(UInt8(ascii: ",")) }
            body.append(contentsOf: Array(#"{"key":"#.utf8))
            body.append(try encoder.encode(asset.key))
            body.append(contentsOf: Array(#","value":""#.utf8))
            body.append(asset.data.base64EncodedData())
            body.append(contentsOf: Array(#"","metadata":{"contentType":"#.utf8))
            body.append(try encoder.encode(asset.contentType))
            body.append(contentsOf: Array(#"},"base64":true}"#.utf8))
        }
        body.append(UInt8(ascii: "]"))
        return body
    }

    // MARK: - multipart 构造（对齐 wrangler FormData：manifest 为 JSON File，含 type 参数）

    static func multipart(
        boundary: String, fields: [(String, String)], jsonField: (String, Data)
    ) -> Data {
        var body = Data()
        func append(_ string: String) {
            body.append(Data(string.utf8))
        }
        for (name, value) in fields {
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
            append("\(value)\r\n")
        }
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"\(jsonField.0)\"; type=\"application/json\"\r\n\r\n")
        body.append(jsonField.1)
        append("\r\n--\(boundary)--\r\n")
        return body
    }
}
