import Foundation
import FlareWidgetShared

public struct RollbackRequest: Codable, Equatable, Sendable {
    public var project: ProjectReference
    public var targetDeploymentID: String
    public var expectedCanonicalID: String?

    public init(
        project: ProjectReference,
        targetDeploymentID: String,
        expectedCanonicalID: String?
    ) {
        self.project = project
        self.targetDeploymentID = targetDeploymentID
        self.expectedCanonicalID = expectedCanonicalID
    }

    public static func fromUpload(
        project: ProjectReference,
        deployment: Deployment?,
        productionBeforeUpload: Deployment?
    ) -> RollbackRequest? {
        guard let deployment else { return nil }
        guard deployment.environment == DeploymentEnvironment.production.rawValue else { return nil }
        guard let old = productionBeforeUpload else { return nil }
        guard DeploymentActions.canRollback(old, canonicalID: deployment.id) else { return nil }
        return RollbackRequest(
            project: project,
            targetDeploymentID: old.id,
            expectedCanonicalID: deployment.id
        )
    }
}

public struct NotificationPayload: Codable, Equatable, Sendable {
    /// 出站编码与入站守卫共用：升版本（schema 变更）只改这一处，旧版本 payload 解析落 nil（唤起面板）。
    public static let currentVersion = 1

    public var version: Int
    public var project: ProjectReference
    public var rollback: RollbackRequest?

    public init(version: Int, project: ProjectReference, rollback: RollbackRequest?) {
        self.version = version
        self.project = project
        self.rollback = rollback
    }

    /// 当前版本出站负载：编码侧统一走这里，版本号不再逐处手写。
    public init(project: ProjectReference, rollback: RollbackRequest?) {
        self.init(version: Self.currentVersion, project: project, rollback: rollback)
    }

    public static func make(from completion: UploadStore.Completion) -> NotificationPayload {
        NotificationPayload(
            project: completion.project,
            rollback: RollbackRequest.fromUpload(
                project: completion.project,
                deployment: completion.deployment,
                productionBeforeUpload: completion.productionBeforeUpload
            )
        )
    }
}

