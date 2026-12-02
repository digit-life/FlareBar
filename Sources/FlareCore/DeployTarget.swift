import Foundation

/// 一次直传的目标：环境、将提交的分支、是否必须人工确认。
/// 菜单用分支字符串解析；回滚/重试不是 Deploy target。
public struct DeployTarget: Equatable, Sendable {
    public var environment: DeploymentEnvironment
    public var branch: String
    public var requiresConfirmation: Bool

    public enum Intent: Equatable, Sendable {
        case branch(String)
        case environment(DeploymentEnvironment)
    }

    public init(environment: DeploymentEnvironment, branch: String, requiresConfirmation: Bool) {
        self.environment = environment
        self.branch = branch
        self.requiresConfirmation = requiresConfirmation
    }

    /// 有效生产名：端点 trim 后非空，否则 `main`。不折叠大小写，不压内部空白。
    public static func effectiveProductionBranch(_ productionBranch: String?) -> String {
        let trimmed = productionBranch?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "main" : trimmed
    }

    public static func resolve(intent: Intent, productionBranch: String?) -> DeployTarget {
        let production = effectiveProductionBranch(productionBranch)
        switch intent {
        case .environment(.production):
            return DeployTarget(environment: .production, branch: production, requiresConfirmation: true)
        case .environment(.preview):
            let branch = production == "preview" ? "preview-draft" : "preview"
            return DeployTarget(environment: .preview, branch: branch, requiresConfirmation: false)
        case .branch(let raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return DeployTarget(environment: .preview, branch: trimmed, requiresConfirmation: false)
            }
            if trimmed == production {
                return DeployTarget(environment: .production, branch: trimmed, requiresConfirmation: true)
            }
            return DeployTarget(environment: .preview, branch: trimmed, requiresConfirmation: false)
        }
    }
}
