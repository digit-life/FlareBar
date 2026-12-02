import Foundation

// MARK: - API 实体（对齐 Phase 0 实测响应；snake_case 用显式 CodingKeys 映射——比 convertFromSnakeCase 逐键转换快约一倍）

public struct CloudflareAccount: Codable, Hashable, Sendable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    /// Cloudflare account id 恒为 32 位十六进制。非此格式的 id（测试桩、手抄占位、残留数据）
    /// 拼进 /accounts/{id}/... 只会得到 7003 "Could not route"，必须在入口拒绝。
    public static func isValidID(_ id: String) -> Bool {
        id.utf8.count == 32 && id.utf8.allSatisfy { byte in
            (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
                || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(byte)
                || (UInt8(ascii: "A")...UInt8(ascii: "F")).contains(byte)
        }
    }
}

/// account id 格式校验失败：录入时拒绝整个 token，不写 Keychain。
public struct InvalidAccountIDError: Error, Equatable, Sendable {
    public let accountIDs: [String]

    public init(accountIDs: [String]) {
        self.accountIDs = accountIDs
    }

    public var userMessage: String {
        String(
            localized: "The account id returned by Cloudflare has an unexpected format (expected 32 hex characters): \(accountIDs.joined(separator: ", ")). Nothing was saved.",
            bundle: .module
        )
    }
}

/// Pages stage status 枚举。注意：`queued` 是 stage 的 **name**（首个阶段），其 status 为
/// active —— roadmap「active/queued=橙」即「有 stage 在跑」，由 `.active` 覆盖。
/// 样本见 Tests/FlareCoreTests/Fixtures；未知值防御性落到 unknown，不让 API 新增枚举炸掉整页解码。
public enum StageStatus: Sendable, Hashable {
    case active, idle, success, failure, canceled, skipped
    case unknown(String)

    public var isFailure: Bool { if case .failure = self { return true }; return false }
}

extension StageStatus: Decodable {
    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = switch raw {
        case "active": .active
        case "idle": .idle
        case "success": .success
        case "failure": .failure
        case "canceled": .canceled
        case "skipped": .skipped
        default: .unknown(raw)
        }
    }
}

public struct Stage: Decodable, Hashable, Sendable {
    public let name: String
    public let status: StageStatus
    public let startedOn: Date?
    public let endedOn: Date?

    enum CodingKeys: String, CodingKey {
        case name, status
        case startedOn = "started_on"
        case endedOn = "ended_on"
    }
}

public struct TriggerMetadata: Decodable, Hashable, Sendable {
    public let branch: String?
    public let commitHash: String?
    public let commitMessage: String?
    public let commitDirty: Bool?

    enum CodingKeys: String, CodingKey {
        case branch
        case commitHash = "commit_hash"
        case commitMessage = "commit_message"
        case commitDirty = "commit_dirty"
    }
}

public struct DeploymentTrigger: Decodable, Hashable, Sendable {
    public let type: String
    public let metadata: TriggerMetadata?
}

/// 部署对象。`latest_stage.status` 是 worst-status 的唯一输入源；
/// `stages[]` 时间线渲染留给 Phase 1b。
public struct Deployment: Decodable, Hashable, Sendable {
    public let id: String
    public let environment: String?
    public let url: String?
    public let aliases: [String]?
    public let latestStage: Stage?
    public let stages: [Stage]?
    public let deploymentTrigger: DeploymentTrigger?
    public let createdOn: Date?
    public let modifiedOn: Date?
    public let isSkipped: Bool?

    enum CodingKeys: String, CodingKey {
        case id, environment, url, aliases, stages
        case latestStage = "latest_stage"
        case deploymentTrigger = "deployment_trigger"
        case createdOn = "created_on"
        case modifiedOn = "modified_on"
        case isSkipped = "is_skipped"
    }
}

/// 详情面板双 tab 的环境维度（roadmap Phase 1「Production / Preview 双 tab」）。
/// 直传到 production_branch 的部署落在 production，其余分支 = preview（Phase 0 §5.5）。
public enum DeploymentEnvironment: String, Sendable, CaseIterable {
    case production
    case preview
}

/// 构建日志行（`GET …/deployments/{id}/history/logs`，Phase 0 §7 实测）。
/// 直传部署只有 1 行成功消息；Git 构建可达数百行，UI 只展示尾部。
public struct BuildLog: Decodable, Hashable, Sendable {
    public let ts: Date?
    public let line: String

    public init(ts: Date?, line: String) {
        self.ts = ts
        self.line = line
    }
}

/// Pages 项目。`canonical_deployment` 即「最新生产部署」——
/// worst-status 只看它，preview 失败不进来。
public struct PagesProject: Decodable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let subdomain: String?
    public let productionBranch: String?
    public let createdOn: Date?
    public let canonicalDeployment: Deployment?

    enum CodingKeys: String, CodingKey {
        case id, name, subdomain
        case productionBranch = "production_branch"
        case createdOn = "created_on"
        case canonicalDeployment = "canonical_deployment"
    }
}

// MARK: - 解码

public enum FlareJSON {
    /// Cloudflare ISO8601 时间带小数（"2026-10-01T08:23:32.492203Z"），个别字段不带小数，双策略兜底。
    /// 键名不做自动转换：snake_case 字段由各类型显式 CodingKeys 声明。
    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let raw = try decoder.singleValueContainer().decode(String.self)
            return try FlareDate.parse(raw)
        }
        return d
    }
}

// MARK: - API 错误分类（错误态显式提示，不吞异常）

public enum CloudflareError: Error, Equatable, Sendable {
    /// 401 —— token 不对或过期。
    case tokenInvalid
    /// 403 —— 有效 token 但缺权限（Pages Read 或 Account Settings Read）。
    case permissionDenied
    case rateLimited(retryAfterSeconds: Int?)
    case offline
    case api(status: Int, message: String, code: Int?)
    /// 非 CF 错误的不透明包装（原 `.api(status: -1)`）。
    case opaque

    /// 401 与读 403：凭据不可用，应标 tokenInvalid 并停止轮询该账号。写 403（`.api(status: 403)`）不是凭据失败。
    public var isCredentialFailure: Bool {
        switch self {
        case .tokenInvalid, .permissionDenied: return true
        default: return false
        }
    }

    /// 日志用 HTTP status。offline / opaque 无 status。
    public var httpStatus: Int? {
        switch self {
        case .tokenInvalid: return 401
        case .permissionDenied: return 403
        case .rateLimited: return 429
        case .offline, .opaque: return nil
        case .api(let status, _, _): return status
        }
    }

    /// Cloudflare JSON `errors[].code`。401 / 读 403 映射为独立 case 时没有 code；写 403 走 `.api` 保留 code。
    public var cloudflareCode: Int? {
        switch self {
        case .api(_, _, let code): return code
        default: return nil
        }
    }
}

extension CloudflareError {
    public var userMessage: String {
        switch self {
        case .tokenInvalid:
            return String(localized: "The token is wrong or expired. Create a new one and paste it.", bundle: .module)
        case .permissionDenied:
            return String(localized: "The token lacks Pages Read or Account Settings Read. Grant them and recreate the token.", bundle: .module)
        case .rateLimited:
            return String(localized: "Rate-limited by Cloudflare; try again later.", bundle: .module)
        case .offline:
            return String(localized: "The network is unreachable (offline or timed out).", bundle: .module)
        case .api(_, let message, _):
            return String(localized: "Cloudflare API error: \(message)", bundle: .module)
        case .opaque:
            return String(localized: "Cloudflare API error: \(ErrorPresentation.opaqueUnwrapMessage)", bundle: .module)
        }
    }
}

/// 录入/轮询凭据失败：401 过期 vs 读 403 缺权限。写 403 不是凭据失败。
public enum CredentialFailure: Sendable, Hashable {
    case tokenInvalid
    case permissionDenied

    public var cloudflareError: CloudflareError {
        switch self {
        case .tokenInvalid: return .tokenInvalid
        case .permissionDenied: return .permissionDenied
        }
    }

    public var userMessage: String { cloudflareError.userMessage }
}

extension CloudflareError {
    /// 与 `isCredentialFailure` 并列；写 403 为 nil。
    public var credentialFailure: CredentialFailure? {
        switch self {
        case .tokenInvalid: return .tokenInvalid
        case .permissionDenied: return .permissionDenied
        default: return nil
        }
    }
}
