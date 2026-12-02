import Foundation
import FlareWidgetShared

/// 外部意图：Widget 深链 / 通知动作带进来的导航请求。
public enum ExternalIntent: Sendable, Equatable {
    case openProject(ProjectReference)
    case rollback(RollbackRequest)
}

/// 路由结果：adapter（AppModel）只做 AppKit 翻译——alert / openSettings / selectProject / activate。
public enum ExternalIntentOutcome: Equatable, Sendable {
    /// 更新的意图已接管（连点通知 / 冷启动竞态），本意图静默丢弃。
    case superseded
    /// 项目已入账本，等 adapter 选中并展示。
    case projectReady(project: PagesProject, accountID: String)
    /// 回滚目标已解析，等 adapter 选中项目并挂确认框。
    case rollbackReady(request: RollbackRequest, project: PagesProject, target: Deployment)
    /// 凭据不可用：统一文案 + 跳设置页。
    case credentialUnavailable(message: String, needsSettings: Bool)
    /// 失败文案（项目不存在 / 网络 / API）。
    case failed(message: String)
}

/// 外部意图唯一路由：代际、等待恢复、凭据判定、网络、入账本都在 seam 之后。
/// 连点两条通知、冷启动点深链、token 失效后点 Widget 的竞态在这里统一处理，
/// 可用 FakeAPI 在 FlareCoreTests 里跑；AppDelegate / AppModel 不再各自养一份状态机。
@MainActor
public final class ExternalIntentRouter {
    private let accounts: AccountStore
    private let projects: ProjectStore
    private let api: any CloudflareAPI
    private let pages: PagesOperations
    /// 启动恢复等待（`PollingEngine.waitUntilRestored`）。AppModel 无法在自身初始化完成前注入闭包，
    /// 因此在 init 末尾赋值；未赋值时视为已恢复。
    private var waitUntilRestored: () async -> Void = {}
    private var navigationGeneration = 0

    public init(
        accounts: AccountStore,
        projects: ProjectStore,
        api: any CloudflareAPI,
        pages: PagesOperations
    ) {
        self.accounts = accounts
        self.projects = projects
        self.api = api
        self.pages = pages
    }

    /// 注入启动恢复等待。调用方（AppModel）在自身存储属性全部就绪后调用一次。
    public func setWaitUntilRestored(_ wait: @escaping () async -> Void) {
        self.waitUntilRestored = wait
    }

    /// 入站通知解析：JSON 解码、版本守卫与 action→intent 映射全在 seam 之后，与出站编码
    /// （`NotificationPayload.make`）同住 FlareCore，加字段 / 升版本只改一处。
    /// nil = 无导航意图（坏 payload / 旧版本 / 回滚目标缺失），调用方只需唤起面板。
    /// dismiss 是 UN 语义（本模块不 import UserNotifications），由 adapter 在调用前短路。
    nonisolated public static func resolve(actionIdentifier: String, payloadJSON: String?) -> ExternalIntent? {
        guard let payloadJSON,
              let data = payloadJSON.data(using: .utf8),
              let payload = try? JSONDecoder().decode(NotificationPayload.self, from: data),
              payload.version == NotificationPayload.currentVersion
        else { return nil }
        if actionIdentifier == DeploymentNotice.rollbackActionID {
            return payload.rollback.map(ExternalIntent.rollback)
        }
        return .openProject(payload.project)
    }

    public func handle(_ intent: ExternalIntent) async -> ExternalIntentOutcome {
        navigationGeneration += 1
        let generation = navigationGeneration
        await waitUntilRestored()
        guard generation == navigationGeneration else { return .superseded }

        let accountID: String
        switch intent {
        case .openProject(let reference): accountID = reference.accountID
        case .rollback(let request): accountID = request.project.accountID
        }
        let attempt: CredentialAttempt
        switch accounts.usableCredential(for: accountID) {
        case .available(let current):
            attempt = current
        case .tokenInvalid(let failure):
            return .credentialUnavailable(message: failure.userMessage, needsSettings: true)
        case .missingAccount, .missingToken:
            return .credentialUnavailable(message: Self.unusableAccountMessage, needsSettings: true)
        }

        switch intent {
        case .openProject(let reference):
            return await openProject(reference, attempt: attempt, generation: generation)
        case .rollback(let request):
            return await rollbackPreview(request, attempt: attempt, generation: generation)
        }
    }

    /// 凭据不可用的统一呈现：失效账号点名 Token 失效，其余（未入列 / 无 token）归并为账号不可用；
    /// 都引导去设置页。外部入口共用这一份，不再各处各定文案。
    private static var unusableAccountMessage: String {
        String(localized: "The account was revoked or its credentials are unusable.", bundle: .module)
    }

    /// 深链打开项目：拉 projects 入账本，返回等选中的项目。
    private func openProject(
        _ reference: ProjectReference,
        attempt: CredentialAttempt,
        generation: Int
    ) async -> ExternalIntentOutcome {
        do {
            let list = try await api.projects(token: attempt.token, accountID: reference.accountID)
            guard isLive(generation, attempt) else { return .superseded }
            projects.replace(accountID: reference.accountID, projects: list)
            guard let project = list.first(where: { $0.id == reference.projectID }) else {
                return .failed(message: PagesOperationError.projectNotFound.userMessage)
            }
            return .projectReady(project: project, accountID: reference.accountID)
        } catch let error as CloudflareError {
            guard isLive(generation, attempt) else { return .superseded }
            return credentialFailed(error, attempt: attempt) ?? .failed(message: error.userMessage)
        } catch {
            guard isLive(generation, attempt) else { return .superseded }
            return .failed(message: ErrorPresentation.action(error))
        }
    }

    /// 通知回滚：解析目标并返回等挂确认框的数据；POST 仍由确认后的 `pages.rollback(confirmed: true)` 负责。
    private func rollbackPreview(
        _ request: RollbackRequest,
        attempt: CredentialAttempt,
        generation: Int
    ) async -> ExternalIntentOutcome {
        do {
            let preview = try await pages.rollback(request, confirmed: false)
            guard isLive(generation, attempt) else { return .superseded }
            guard case .preview(let project, let target) = preview else {
                assertionFailure("rollback(confirmed: false) 只返回 preview")
                return .failed(message: PagesOperationError.ineligible.userMessage)
            }
            return .rollbackReady(request: request, project: project, target: target)
        } catch let error as PagesOperationError {
            guard isLive(generation, attempt) else { return .superseded }
            if let cloudflare = error.cloudflareError {
                return credentialFailed(cloudflare, attempt: attempt) ?? .failed(message: cloudflare.userMessage)
            }
            return .failed(message: error.userMessage)
        } catch {
            guard isLive(generation, attempt) else { return .superseded }
            return .failed(message: ErrorPresentation.action(error))
        }
    }

    /// 意图仍有效：没有更新的意图接管（导航代际），且凭据快照仍属于当前 token（凭据代际）。
    /// 两套代际分离：连点通知只作废旧意图；撤销 / 重录才作废旧凭据结果。
    private func isLive(_ generation: Int, _ attempt: CredentialAttempt) -> Bool {
        generation == navigationGeneration && accounts.isCurrent(attempt)
    }

    /// 两条入口共用的凭据失败处理：401 / 读 403 标失效、清账本、引导设置页。
    /// 调用方已在同一 MainActor 回合内过了 `isLive`，快照必为当前。
    private func credentialFailed(_ error: CloudflareError, attempt: CredentialAttempt) -> ExternalIntentOutcome? {
        guard let failure = error.credentialFailure else { return nil }
        accounts.settle(attempt, failure: failure)
        projects.clear(accountID: attempt.accountID)
        return .credentialUnavailable(message: failure.userMessage, needsSettings: true)
    }
}
