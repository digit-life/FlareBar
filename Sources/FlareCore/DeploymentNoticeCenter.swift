import Foundation
import FlareWidgetShared

/// 已算好的部署通知：政策在 `DeploymentNoticeCenter` 内完成，adapter 只投递。
public struct DeploymentNotice: Equatable, Sendable {
    public static let categoryID = "FLAREBAR_PRODUCTION_DEPLOYMENT"
    public static let rollbackActionID = "FLAREBAR_ROLLBACK"
    public static let payloadUserInfoKey = "flarebarPayload"

    public var title: String
    public var body: String
    public var categoryID: String?
    public var rollbackActionID: String?
    public var flarebarPayload: String?
    /// 通知的副标题：项目名。正文已经是项目名（没有 URL 的情况）时为 nil，不重复。
    public var subtitle: String?
    /// 通知中心按它归组：同一个项目的通知叠在一起。
    public var threadID: String?

    public init(
        title: String,
        body: String,
        categoryID: String? = nil,
        rollbackActionID: String? = nil,
        flarebarPayload: String? = nil,
        subtitle: String? = nil,
        threadID: String? = nil
    ) {
        self.title = title
        self.body = body
        self.categoryID = categoryID
        self.rollbackActionID = rollbackActionID
        self.flarebarPayload = flarebarPayload
        self.subtitle = subtitle
        self.threadID = threadID
    }
}

/// 投递 seam：生产 adapter 包 UN，测试 adapter 记录。FlareCore 不 import UserNotifications。
@MainActor
public protocol DeploymentNoticeDelivery: AnyObject {
    func deliver(_ notice: DeploymentNotice)
}

/// 部署通知政策：何时发、发什么。自持每账号基线、每项目上次 canonical、本机直传抑制 id。
@MainActor
public final class DeploymentNoticeCenter {
    private struct ProjectKey: Hashable {
        var accountID: String
        var projectID: String
    }

    private let delivery: any DeploymentNoticeDelivery
    private let notificationsEnabled: () -> Bool
    private var baselinedAccounts: Set<String> = []
    private var lastObserved: [ProjectKey: Deployment] = [:]
    private var suppressedIDs: [String: Set<String>] = [:]

    public init(
        delivery: any DeploymentNoticeDelivery,
        notificationsEnabled: @escaping () -> Bool
    ) {
        self.delivery = delivery
        self.notificationsEnabled = notificationsEnabled
    }

    /// 项目列表真正写入后调用。某账号第一次只记快照不投递。
    public func ingest(accountID: String, projects: [PagesProject]) {
        if !baselinedAccounts.contains(accountID) {
            baselinedAccounts.insert(accountID)
            for project in projects {
                remember(accountID: accountID, project: project)
            }
            return
        }

        let incoming = Set(projects.map(\.id))
        for key in lastObserved.keys where key.accountID == accountID && !incoming.contains(key.projectID) {
            lastObserved.removeValue(forKey: key)
        }

        for project in projects {
            let key = ProjectKey(accountID: accountID, projectID: project.id)
            let old = lastObserved[key]
            remember(accountID: accountID, project: project)
            deliverIngestIfNeeded(accountID: accountID, project: project, old: old, new: project.canonicalDeployment)
        }
    }

    /// 本机直传终态。canceled 与现 NotificationPoster 一致：不发系统通知。
    public func handle(_ completion: UploadStore.Completion) {
        let accountID = completion.project.accountID
        switch completion.phase {
        case .succeeded(let deploymentID, let url):
            suppress(accountID: accountID, deploymentID: completion.deployment?.id ?? deploymentID)
            guard notificationsEnabled() else { return }
            deliver(
                title: String(localized: "FlareBar deployment finished", bundle: .module),
                body: url ?? String(localized: "Deployment is live", bundle: .module),
                projectName: completion.projectName,
                payload: NotificationPayload.make(from: completion)
            )
        case .failed(let message):
            if let id = completion.deployment?.id {
                suppress(accountID: accountID, deploymentID: id)
            }
            guard notificationsEnabled() else { return }
            deliver(
                title: String(localized: "FlareBar deployment failed", bundle: .module),
                body: message,
                projectName: completion.projectName,
                payload: NotificationPayload.make(from: completion)
            )
        case .canceled, .idle, .preparing, .uploading, .submitting:
            return
        }
    }

    public func forget(accountID: String) {
        baselinedAccounts.remove(accountID)
        lastObserved = lastObserved.filter { $0.key.accountID != accountID }
        suppressedIDs[accountID] = nil
    }

    public func forgetAll() {
        baselinedAccounts.removeAll()
        lastObserved.removeAll()
        suppressedIDs.removeAll()
    }

    private func remember(accountID: String, project: PagesProject) {
        let key = ProjectKey(accountID: accountID, projectID: project.id)
        if let canonical = project.canonicalDeployment {
            lastObserved[key] = canonical
        } else {
            lastObserved.removeValue(forKey: key)
        }
    }

    private func deliverIngestIfNeeded(
        accountID: String,
        project: PagesProject,
        old: Deployment?,
        new: Deployment?
    ) {
        guard let new else { return }
        if new.isSkipped == true { return }
        guard let status = new.latestStage?.status, status == .success || status == .failure else { return }
        guard isNotifiableTransition(old: old, new: new, status: status) else { return }
        if suppressedIDs[accountID]?.contains(new.id) == true { return }
        guard notificationsEnabled() else { return }

        let title = status == .success
            ? String(localized: "FlareBar deployment finished", bundle: .module)
            : String(localized: "FlareBar deployment failed", bundle: .module)
        let body = new.url ?? project.name
        let reference = ProjectReference(accountID: accountID, projectID: project.id)
        let rollback = status == .success
            ? RollbackRequest.fromUpload(project: reference, deployment: new, productionBeforeUpload: old)
            : nil
        deliver(
            title: title,
            body: body,
            projectName: new.url == nil ? nil : project.name,
            payload: NotificationPayload(project: reference, rollback: rollback)
        )
    }

    private func isNotifiableTransition(old: Deployment?, new: Deployment, status: StageStatus) -> Bool {
        guard let old else { return false }
        if old.id == new.id {
            return old.latestStage?.status != status
        }
        guard let newCreated = new.createdOn, let oldCreated = old.createdOn else { return false }
        return newCreated > oldCreated
    }

    private func suppress(accountID: String, deploymentID: String) {
        var ids = suppressedIDs[accountID] ?? []
        ids.insert(deploymentID)
        suppressedIDs[accountID] = ids
    }

    private func deliver(title: String, body: String, projectName: String?, payload: NotificationPayload) {
        let raw: String?
        if let data = try? JSONEncoder().encode(payload) {
            raw = String(data: data, encoding: .utf8)
        } else {
            raw = nil
        }
        let hasRollback = payload.rollback != nil
        delivery.deliver(
            DeploymentNotice(
                title: title,
                body: body,
                categoryID: hasRollback ? DeploymentNotice.categoryID : nil,
                rollbackActionID: hasRollback ? DeploymentNotice.rollbackActionID : nil,
                flarebarPayload: raw,
                subtitle: projectName,
                threadID: "\(payload.project.accountID)/\(payload.project.projectID)"
            )
        )
    }
}
