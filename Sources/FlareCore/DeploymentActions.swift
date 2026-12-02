import Foundation

/// 回滚 / 重试按钮资格（Phase 0 §6 / §8 实测；UI 只藏按钮，API 仍会强制）。
public enum DeploymentActions {
    /// 回滚：仅成功的历史 production 部署。当前 canonical 回滚是空操作，不放按钮。
    /// preview → 8000040；API 强制 production-only。
    public static func canRollback(_ deployment: Deployment, canonicalID: String?) -> Bool {
        guard deployment.environment == DeploymentEnvironment.production.rawValue else { return false }
        guard deployment.latestStage?.status == .success else { return false }
        guard deployment.isSkipped != true else { return false }
        guard deployment.id != canonicalID else { return false }
        return true
    }

    /// 详情面板用：`liveProject` 是账本里这个项目的当前状态。项目已不在账本里（被删除，或账号数据因凭据失效被清空）时
    /// 不提供回滚——确认框需要 live 项目，按钮点了也只会静默无效；而且此时 canonical 未知，连线上那条都会被当成「历史部署」。
    public static func canRollback(_ deployment: Deployment, liveProject: PagesProject?) -> Bool {
        guard let liveProject else { return false }
        return canRollback(deployment, canonicalID: liveProject.canonicalDeployment?.id)
    }

    /// 重试：仅失败的 Git 构建。直传 `ad_hoc` → 8000055。
    public static func canRetry(_ deployment: Deployment) -> Bool {
        guard deployment.latestStage?.status == .failure else { return false }
        guard let type = deployment.deploymentTrigger?.type, type != "ad_hoc" else { return false }
        return true
    }
}
