import Testing
import Foundation
@testable import FlareCore

// MARK: - 回滚 / 重试资格（Phase 0 §6 / §8）

struct DeploymentActionsTests {
    private func deployment(
        id: String,
        env: String?,
        status: StageStatus,
        trigger: String? = nil,
        skipped: Bool? = nil
    ) -> Deployment {
        Deployment(
            id: id, environment: env, url: nil, aliases: nil,
            latestStage: Stage(name: "deploy", status: status, startedOn: nil, endedOn: nil),
            stages: nil,
            deploymentTrigger: trigger.map { DeploymentTrigger(type: $0, metadata: nil) },
            createdOn: nil, modifiedOn: nil, isSkipped: skipped
        )
    }

    @Test func rollbackOnlyHistoricalSuccessfulProduction() {
        let old = deployment(id: "old", env: "production", status: .success)
        #expect(DeploymentActions.canRollback(old, canonicalID: "current"))
        #expect(!DeploymentActions.canRollback(old, canonicalID: "old"))
        #expect(!DeploymentActions.canRollback(
            deployment(id: "p", env: "preview", status: .success), canonicalID: "c"
        ))
        #expect(!DeploymentActions.canRollback(
            deployment(id: "f", env: "production", status: .failure), canonicalID: "c"
        ))
        #expect(!DeploymentActions.canRollback(
            deployment(id: "s", env: "production", status: .success, skipped: true),
            canonicalID: "c"
        ))
        #expect(!DeploymentActions.canRollback(
            deployment(id: "n", env: nil, status: .success), canonicalID: "c"
        ))
    }

    @Test func retryOnlyFailedNonAdHocBuilds() {
        #expect(DeploymentActions.canRetry(
            deployment(id: "g", env: "production", status: .failure, trigger: "github:push")
        ))
        #expect(DeploymentActions.canRetry(
            deployment(id: "pv", env: "preview", status: .failure, trigger: "github:push")
        ))
        #expect(!DeploymentActions.canRetry(
            deployment(id: "a", env: "production", status: .failure, trigger: "ad_hoc")
        ))
        #expect(!DeploymentActions.canRetry(
            deployment(id: "ok", env: "production", status: .success, trigger: "github:push")
        ))
        #expect(!DeploymentActions.canRetry(
            deployment(id: "c", env: "production", status: .canceled, trigger: "github:push")
        ))
        #expect(!DeploymentActions.canRetry(
            deployment(id: "x", env: "preview", status: .failure)
        ))
        #expect(!DeploymentActions.canRetry(
            deployment(id: "n", env: "production", status: .failure)
        ))
    }

    @Test func rollbackWhenCanonicalUnknownTreatsAllSuccessfulProductionAsHistorical() {
        #expect(DeploymentActions.canRollback(
            deployment(id: "old", env: "production", status: .success), canonicalID: nil
        ))
    }

    @Test func rollbackIsNotOfferedOnceTheProjectLeftTheLedger() {
        let old = deployment(id: "old", env: "production", status: .success)
        let current = deployment(id: "current", env: "production", status: .success)
        #expect(!DeploymentActions.canRollback(old, liveProject: nil))
        #expect(!DeploymentActions.canRollback(current, liveProject: nil))

        let live = PagesProject(
            id: "p", name: "site", subdomain: nil, productionBranch: "main", createdOn: nil,
            canonicalDeployment: current
        )
        #expect(DeploymentActions.canRollback(old, liveProject: live))
        #expect(!DeploymentActions.canRollback(current, liveProject: live))

        // 项目在账本里但还没有生产部署：沿用「canonical 未知」的既有规则
        let fresh = PagesProject(
            id: "p", name: "site", subdomain: nil, productionBranch: "main", createdOn: nil,
            canonicalDeployment: nil
        )
        #expect(DeploymentActions.canRollback(old, liveProject: fresh))
    }
}
