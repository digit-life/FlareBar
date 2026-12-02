import Foundation
import Observation

/// 项目详情会话：selection 与不得活过 selection 的 UI 态
///（未确认 draft、已结束的上传横幅、待确认回滚、重试目标、展开行）的唯一主人。
///
/// `DeploymentStore.select` 只管详情数据/代际；离开项目要清什么只写在这里。
/// AppKit 入口只调 `open` / `close` / `switchEnvironment` / `invalidateAccount`。
///
/// 上传不变量：`close` 收起已结束的终态横幅并弃置 draft；换项目只收起属于别的项目的终态横幅
///（关面板期间结束的上传，重开本项目时结果仍在）；
/// 进行中的上传不取消（`clearDraft` / `dismiss` 在 `isActive` 时均为 no-op），进度区按 `activeProjectName` 继续显示。
/// 展开行不放视图 `@State`：详情 NSPanel hide 不重建，否则换项目 / 关面板后展开 id 会活过 selection。
@MainActor
@Observable
public final class ProjectSession {
    public let deployments: DeploymentStore
    public let uploads: UploadStore

    public struct PendingRollback: Equatable {
        public var request: RollbackRequest
        public var project: PagesProject
        public var target: Deployment

        public init(request: RollbackRequest, project: PagesProject, target: Deployment) {
            self.request = request
            self.project = project
            self.target = target
        }
    }

    public private(set) var pendingRollback: PendingRollback?
    /// 待二次确认的重试目标。随 selection 身份变化作废；切环境保留（确认时再核当前列表）。
    public private(set) var retryTarget: Deployment?
    /// 当前展开的部署行。换项目 / close 复位；同项目重开与切环境保留。
    public private(set) var expandedDeploymentID: String?

    public init(
        deployments: DeploymentStore = DeploymentStore(),
        uploads: UploadStore = UploadStore()
    ) {
        self.deployments = deployments
        self.uploads = uploads
    }

    /// 打开/换到一个项目。待确认回滚与展开行每次都复位。同项目重开：保留未确认 draft 与重试目标。
    /// 换项目：draft、回滚确认、重试目标一并作废；已结束横幅只要不属于目标项目就收起。详情数据仍走 `DeploymentStore.select`（含同值再选清缓存）。
    public func open(_ project: PagesProject, accountID: String) {
        let next = DeploymentStore.Selection(accountID: accountID, projectName: project.name)
        pendingRollback = nil
        // 同值再选也会清日志缓存（`DeploymentStore.select`），展开行若保留会卡在「日志加载中」。
        expandedDeploymentID = nil
        if deployments.selection != next {
            retryTarget = nil
            uploads.clearDraft()
        }
        // 只收起属于别的项目的已结束横幅：关面板期间结束的本项目上传，重开时结果仍可见。
        if uploads.activeProjectName != project.name {
            uploads.dismiss()
        }
        deployments.select(next, environment: .production, project: project)
    }

    /// 离开项目（关面板 / 回列表）。弃置 draft、已结束横幅、回滚确认、重试目标、展开行；selection 置 nil。
    /// 进行中的上传不取消。
    public func close() {
        pendingRollback = nil
        retryTarget = nil
        expandedDeploymentID = nil
        uploads.clearDraft()
        uploads.dismiss()
        deployments.select(nil)
    }

    /// 切 Production/Preview：取消待确认回滚；draft、终态横幅、重试目标与展开行留下。
    /// 同环境再调也清回滚（store 会 no-op），避免确认框挂在未变的列表上。
    public func switchEnvironment(_ env: DeploymentEnvironment) {
        pendingRollback = nil
        deployments.switchEnvironment(env)
    }

    /// 撤销账号：任意撤销都取消待确认回滚（与历史 UI 一致）。
    /// 当前 selection 属于该账号则 `close()`；否则只弃置属于该账号的 draft。
    public func invalidateAccount(_ accountID: String) {
        pendingRollback = nil
        if deployments.selection?.accountID == accountID {
            close()
            return
        }
        if uploads.draft?.accountID == accountID {
            uploads.clearDraft()
        }
    }

    /// 展开/收起一行。日志拉取仍由 UI 在展开后调用 `requestLogs`。
    public func toggleExpanded(_ deploymentID: String) {
        if expandedDeploymentID == deploymentID {
            expandedDeploymentID = nil
        } else {
            expandedDeploymentID = deploymentID
        }
    }

    public func beginRollback(request: RollbackRequest, project: PagesProject, target: Deployment) {
        retryTarget = nil
        pendingRollback = PendingRollback(request: request, project: project, target: target)
    }

    public func cancelRollback() {
        pendingRollback = nil
    }

    @discardableResult
    public func consumePendingRollback() -> PendingRollback? {
        let pending = pendingRollback
        pendingRollback = nil
        return pending
    }

    public func presentRetry(_ deployment: Deployment) {
        pendingRollback = nil
        retryTarget = deployment
    }

    public func cancelRetry() {
        retryTarget = nil
    }

    @discardableResult
    public func consumeRetry() -> Deployment? {
        let target = retryTarget
        retryTarget = nil
        return target
    }
}
