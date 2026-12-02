import Foundation
import FlareWidgetShared

/// Deploy / Rollback / Retry / 新建首发的唯一编排入口。菜单是薄 adapter。
@MainActor
public final class PagesOperations {
    public var onRefresh: (() -> Void)?
    /// 扫描实现。产品用 `SiteCollector.scan`；测试注入可控的替身（验证离开主线程、被取代时结果不落地）。
    var scanSite: @Sendable ([URL]) throws -> (files: [SiteCollector.ScannedFile], tempRoots: [URL]) = {
        try SiteCollector.scan(urls: $0)
    }
    /// 桶上传重试节奏。产品用默认（真实退避）；测试注入零等待。
    var uploadRetry = DirectUploadRun.Retry()

    private let projects: ProjectStore
    private let uploads: UploadStore
    private let deployments: DeploymentStore
    private let accounts: AccountStore
    private let api: any CloudflareAPI & DirectUploadAPI

    public init(
        projects: ProjectStore,
        uploads: UploadStore,
        deployments: DeploymentStore,
        accounts: AccountStore,
        api: any CloudflareAPI & DirectUploadAPI
    ) {
        self.projects = projects
        self.uploads = uploads
        self.deployments = deployments
        self.accounts = accounts
        self.api = api
    }

    public struct DeployReport: Equatable, Sendable {
        public var deployment: Deployment
        public var warnings: [SiteLimitWarning]
        public var branch: String
        public var environment: DeploymentEnvironment
    }

    public struct MutateReport: Equatable, Sendable {
        public var deployment: Deployment
        /// `perform` 完成时仍选中 matching。false 表示 POST 已发生但面板已切走。
        public var appliedToCurrentPanel: Bool
    }

    /// 后台预扫描产物：供新建项目表单展示文件数/体积/80% 预警并直接传给 `createAndDeploy`，避免重复扫描与解压。
    public struct ScannedSite: Sendable, Hashable {
        public let files: [SiteCollector.ScannedFile]
        let tempRoots: [URL]

        public var totalBytes: Int64 {
            files.reduce(0) { $0 + $1.size }
        }

        public var limitWarnings: [SiteLimitWarning] {
            SiteLimits.warnings(in: files)
        }

        /// 清理本次扫描解压出的临时目录（表单取消、被新拖入取代或退出时调用）。
        public func cleanup() {
            for root in tempRoots { try? FileManager.default.removeItem(at: root) }
        }
    }

    // MARK: 直传（拖入 / 资产选择 / 新建首发共用）

    /// 拖入暂存：只扫一次，临时目录归 Draft 生命周期（deploy 消费 / clearDraft 弃置）。
    /// 扫描（zip 解压 + 目录遍历）在后台任务里跑，期间拖放区显示「正在扫描」。
    /// busy 抛错（活跃上传期间 dropDestination 常开，调用方静默忽略）；
    /// 扫描失败写入 draftError（拖放区呈现）并抛出；
    /// 扫描期间被取代（再次拖入 / 换项目 / 关面板 / 撤销账号）抛 `CancellationError`，结果与解压目录一并丢弃。
    public func stage(
        urls: [URL],
        accountID: String,
        project: PagesProject
    ) async throws -> UploadStore.Draft {
        guard !uploads.isActive else { throw PagesOperationError.busy }
        let scanSite = self.scanSite
        let scan = Task.detached(priority: .userInitiated) { try scanSite(urls) }
        let ticket = uploads.beginStaging(projectName: project.name) { scan.cancel() }
        let outcome: Result<(files: [SiteCollector.ScannedFile], tempRoots: [URL]), any Error>
        do {
            outcome = .success(try await scan.value)
        } catch {
            outcome = .failure(error)
        }
        // 回到 MainActor：等待期间用户可能又拖了一次、换了项目、关了面板
        guard uploads.isCurrent(ticket) else {
            if case .success(let scanned) = outcome {
                for root in scanned.tempRoots { try? FileManager.default.removeItem(at: root) }
            }
            throw CancellationError()
        }
        switch outcome {
        case .success(let scanned):
            let draft = UploadStore.Draft(
                accountID: accountID, projectID: project.id, projectName: project.name,
                productionBranch: project.productionBranch, files: scanned.files, tempRoots: scanned.tempRoots
            )
            uploads.setDraft(draft)
            return draft
        case .failure(let error as CancellationError):
            uploads.abandonStaging(ticket)
            throw error
        case .failure(let error):
            let message = ErrorPresentation.action(error)
            uploads.failDraft(message)
            throw PagesOperationError.failed(message)
        }
    }

    /// 直传唯一执行入口：消费 Draft，内部完成 账本解析 → 确认闸门 → begin 槽 → DirectUploadRun → 清理。
    /// 确认闸门在占槽之前：拒绝零副作用——草稿、临时目录、phase 原样保留；
    /// 拒绝不是失败：不写 .failed、不发横幅、不触发 onFinish（#8/#17）。
    public func deploy(
        draft: UploadStore.Draft,
        intent: DeployTarget.Intent,
        confirmed: Bool,
        commitMessage: String? = nil
    ) async throws -> DeployReport {
        guard !uploads.isActive else { throw PagesOperationError.busy }
        let resolved: LedgerTarget
        do {
            resolved = try resolveLedger(projectName: draft.projectName, accountID: draft.accountID)
        } catch let error as PagesOperationError {
            // 真实失败（缺 token / 项目没了）：占位再 abort，保留失败横幅（与既有行为一致）。
            // begin 弃置草稿并接管解压目录，abort 一并删除，不泄漏。
            if let failed = uploads.begin(projectName: draft.projectName, tempRoots: draft.tempRoots) {
                failed.abort(message: error.userMessage)
                throw error.withLanded(true)
            }
            throw error
        }
        // 生产分支以账本（轮询刷新）为准：拖入后控制台改了生产分支，确认闸门仍按最新判定（#8/#17）。
        let target = DeployTarget.resolve(intent: intent, productionBranch: resolved.project.productionBranch)
        if target.requiresConfirmation, !confirmed {
            throw PagesOperationError.confirmationRequired
        }

        guard let occupied = uploads.begin(projectName: draft.projectName, tempRoots: draft.tempRoots) else {
            throw PagesOperationError.busy
        }

        let warnings = SiteLimits.warnings(in: draft.files)
        let message = commitMessage?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? String(localized: "FlareBar direct upload, \(draft.files.count) files", bundle: .module)
        let productionBefore = resolved.project.canonicalDeployment
        let project = ProjectReference(accountID: resolved.accountID, projectID: resolved.project.id)
        let uploadTarget = UploadTarget(
            token: resolved.token,
            accountID: resolved.accountID,
            projectName: resolved.project.name,
            branch: target.branch,
            commitMessage: message
        )
        let api = self.api
        let retry = uploadRetry
        let files = draft.files
        let apply: @Sendable (UploadEvent) async -> Void = { event in
            await MainActor.run { occupied.apply(event) }
        }
        // 非结构化 Task：必须把 deploy 任务的取消接到 work 上，否则 await work.value
        // 抛 CancellationError 后后台仍会 createDeployment，且 finish 已清掉解压目录。
        let work = Task.detached {
            try await DirectUploadRun(api: api, retry: retry).run(
                files: files, target: uploadTarget, events: apply
            )
        }
        occupied.attach(work)
        let outcome: Result<Deployment?, Error>
        do {
            outcome = .success(try await withTaskCancellationHandler {
                try await work.value
            } onCancel: {
                work.cancel()
            })
        } catch is CancellationError {
            // 取消不是失败：槽落 .canceled（横幅「上传已取消」），调用方按取消静默处理
            outcome = .success(nil)
        } catch {
            outcome = .failure(error)
        }
        occupied.finish(result: outcome, project: project, productionBeforeUpload: productionBefore)
        switch outcome {
        case .success(.some(let deployment)):
            onRefresh?()
            return DeployReport(
                deployment: deployment,
                warnings: warnings,
                branch: target.branch,
                environment: target.environment
            )
        case .success(.none):
            throw CancellationError()
        case .failure(let error):
            throw PagesOperationError.failed(ErrorPresentation.action(error)).withLanded(true)
        }
    }

    /// 新建项目前的后台扫描（zip 解压 / 目录遍历）：不占用 `UploadStore`，失败抛出用户可读错误。
    /// 调用方负责在取消或放弃表单时调用 `ScannedSite.cleanup()`；传给 `createAndDeploy` 成功后由上传流程接管清理。
    public func scanSiteForCreate(urls: [URL]) async throws -> ScannedSite {
        let scanSite = self.scanSite
        let scan = Task.detached(priority: .userInitiated) { try scanSite(urls) }
        do {
            let result = try await withTaskCancellationHandler {
                try await scan.value
            } onCancel: {
                scan.cancel()
            }
            if Task.isCancelled {
                for root in result.tempRoots { try? FileManager.default.removeItem(at: root) }
                throw CancellationError()
            }
            return ScannedSite(files: result.files, tempRoots: result.tempRoots)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw PagesOperationError.failed(ErrorPresentation.action(error))
        }
    }

    /// 新建项目并首发生产：校验、凭据/忙碌闸门、先扫描（不合规不建项目，避免留下孤儿空项目）、创建入账本、确认生产 deploy。
    /// 菜单表单是薄 adapter。`preScanned` 非 nil 时复用表单已完成的扫描结果（创建失败时保留供改名重试，不清理）；
    /// `onProjectCreated` 在创建成功、deploy 之前调用，让 UI 收起表单并选中新项目。
    @discardableResult
    public func createAndDeploy(
        accountID: String,
        name: String,
        productionBranch: String,
        urls: [URL],
        preScanned: ScannedSite? = nil,
        onProjectCreated: (PagesProject, String) -> Void
    ) async throws -> DeployReport? {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let branch = DeployTarget.effectiveProductionBranch(productionBranch)
        if let invalid = PagesProjectName.validationError(trimmedName) {
            throw PagesOperationError.invalidProjectName(invalid)
        }
        _ = try requireToken(for: accountID)
        guard !uploads.isActive else { throw PagesOperationError.busy }

        // 先扫描再调 POST /pages/projects：空目录 / functions/ / 超限文件 / 坏 zip 直接在表单报错，不创建孤儿空项目。
        let scanned: ScannedSite
        let ownsTempRoots: Bool
        if let preScanned {
            scanned = preScanned
            ownsTempRoots = false
        } else {
            scanned = try await scanSiteForCreate(urls: urls)
            ownsTempRoots = true
        }
        // 扫描耗时期间可能开始了别的上传或凭据变化，建项目前再核一遍闸门。
        do {
            _ = try requireToken(for: accountID)
            guard !uploads.isActive else { throw PagesOperationError.busy }
        } catch {
            if ownsTempRoots { scanned.cleanup() }
            throw error
        }

        let created: PagesProject
        do {
            created = try await createPagesProject(
                accountID: accountID,
                name: trimmedName,
                productionBranch: branch
            )
        } catch let error as PagesOperationError {
            if ownsTempRoots { scanned.cleanup() }
            throw error
        } catch let error as CloudflareError {
            if ownsTempRoots { scanned.cleanup() }
            throw PagesOperationError.cloudflare(error)
        } catch is CancellationError {
            if ownsTempRoots { scanned.cleanup() }
            throw CancellationError()
        } catch {
            if ownsTempRoots { scanned.cleanup() }
            throw PagesOperationError.cloudflare(ErrorPresentation.opaqueAPI(from: error))
        }

        onProjectCreated(created, accountID)

        // 回调后表单已收起，临时目录所有权正式转交本次发布；若创建期间并发启动了其他上传，清理后抛 busy。
        guard !uploads.isActive else {
            scanned.cleanup()
            throw PagesOperationError.busy
        }
        let draft = UploadStore.Draft(
            accountID: accountID,
            projectID: created.id,
            projectName: created.name,
            productionBranch: created.productionBranch,
            files: scanned.files,
            tempRoots: scanned.tempRoots
        )

        // 首发始终打账本生产分支（create 回写为准），不把表单字符串再当 .branch 解析一遍。
        return try await deploy(
            draft: draft,
            intent: .environment(.production),
            confirmed: true
        )
    }

    /// 新建空项目并写入账本，供随后 `deploy` 解析。名称校验由 `createAndDeploy` 完成。
    func createPagesProject(
        accountID: String,
        name: String,
        productionBranch: String
    ) async throws -> PagesProject {
        let attempt = try requireAttempt(for: accountID)
        let created: PagesProject
        do {
            created = try await api.createProject(
                token: attempt.token,
                accountID: accountID,
                name: name,
                productionBranch: DeployTarget.effectiveProductionBranch(productionBranch)
            )
        } catch let error as CancellationError {
            throw error
        } catch let error as CloudflareError {
            throw Self.mapCreateProjectError(error, name: name)
        } catch {
            throw PagesOperationError.cloudflare(ErrorPresentation.opaqueAPI(from: error))
        }
        // 创建期间撤销 / 重录：项目已在服务端建成，但旧快照不写回账本（撤销的账号不复活），
        // 也不让 createAndDeploy 继续选中 / 上传到失效账号。
        guard accounts.isCurrent(attempt) else { throw PagesOperationError.noToken }
        var list = projects.projectsByAccount[accountID] ?? []
        if let index = list.firstIndex(where: { $0.id == created.id || $0.name == created.name }) {
            list[index] = created
        } else {
            list.insert(created, at: 0)
        }
        projects.replace(accountID: accountID, projects: list)
        return created
    }

    /// 传输层只认 HTTP；新建项目业务错误在此按 status / code / 消息分类。
    static func mapCreateProjectError(_ error: CloudflareError, name: String) -> PagesOperationError {
        switch error {
        case .api(let status, let message, _):
            let haystack = message.lowercased()
            if status == 409
                || haystack.contains("already exists")
                || haystack.contains("already been taken")
                || haystack.contains("already in use")
            {
                return .projectNameTaken(name)
            }
            if status == 400 {
                return .projectNameInvalid(message)
            }
            if status == 403 {
                return .pagesEditRequired
            }
            return .cloudflare(error)
        case .tokenInvalid, .permissionDenied, .rateLimited, .offline, .opaque:
            return .cloudflare(error)
        }
    }

    public enum RollbackOutcome: Equatable, Sendable {
        /// `confirmed == false`：解析完成，零副作用（不 POST、不占变更锁）——确认框展示与 pendingRollback 用。
        case preview(project: PagesProject, target: Deployment)
        /// `confirmed == true`：POST 完成。
        case posted(MutateReport)
    }

    /// 回滚唯一入口：菜单确认框、通知回滚与未来任何入口共用一个电话。
    /// - `confirmed == false`：解析并返回确认框要展示的 (project, target)；
    ///   live canonical 与 `expectedCanonicalID` 对不上即拒绝。不 POST、不占变更锁。
    ///   成功后把 live projects 写入账本，供确认步按 ID 反查项目名。
    /// - `confirmed == true`：在 `deployments.perform` 内一次完成「读 live canonical → 校验 → POST」；
    ///   生产已变化则拒绝、不 POST（#12 验收保证）。
    @discardableResult
    public func rollback(
        _ request: RollbackRequest,
        confirmed: Bool
    ) async throws -> RollbackOutcome {
        guard confirmed else {
            let (project, target) = try await resolveRollbackTarget(request)
            return .preview(project: project, target: target)
        }
        guard let project = projects.projectsByAccount[request.project.accountID]?
            .first(where: { $0.id == request.project.projectID })
        else {
            throw PagesOperationError.projectNotFound
        }
        let report = try await mutate(
            operation: .rollback,
            projectName: project.name,
            accountID: request.project.accountID,
            deploymentID: request.targetDeploymentID,
            confirmed: true,
            liveCanonical: .some(request.expectedCanonicalID)
        )
        return .posted(report)
    }

    /// 确认前解析：GET projects + GET deployments，校验 canonical 一致与目标可回滚。
    private func resolveRollbackTarget(
        _ request: RollbackRequest
    ) async throws -> (project: PagesProject, target: Deployment) {
        let attempt = try requireAttempt(for: request.project.accountID)
        let token = attempt.token
        let live: [PagesProject]
        do {
            live = try await api.projects(token: token, accountID: request.project.accountID)
        } catch let error as CancellationError {
            throw error
        } catch let error as CloudflareError {
            throw PagesOperationError.cloudflare(error)
        } catch {
            throw PagesOperationError.cloudflare(ErrorPresentation.opaqueAPI(from: error))
        }
        guard let project = live.first(where: { $0.id == request.project.projectID }) else {
            throw PagesOperationError.projectNotFound
        }
        let history: [Deployment]
        do {
            history = try await api.deployments(
                token: token,
                accountID: request.project.accountID,
                projectName: project.name,
                environment: .production
            )
        } catch let error as CancellationError {
            throw error
        } catch let error as CloudflareError {
            throw PagesOperationError.cloudflare(error)
        } catch {
            throw PagesOperationError.cloudflare(ErrorPresentation.opaqueAPI(from: error))
        }
        let canonicalID = project.canonicalDeployment?.id
        guard canonicalID == request.expectedCanonicalID else {
            throw PagesOperationError.productionChanged
        }
        guard let target = history.first(where: { $0.id == request.targetDeploymentID }),
              DeploymentActions.canRollback(target, canonicalID: canonicalID)
        else {
            throw PagesOperationError.targetUnavailable
        }
        // 解析期间撤销 / 重录（含相同 token 再录）：旧快照读到的列表不写回账本。
        if accounts.isCurrent(attempt) {
            projects.replace(accountID: request.project.accountID, projects: live)
        }
        return (project, target)
    }

    /// 直接调用（重试；回滚只在给出 `expectedCanonicalID` 时比对 live canonical）。
    /// 回滚的生产入口一律走 `rollback(_:confirmed:)`，nil 期望也读 live 比对。
    public func mutate(
        operation: PagesMutation,
        projectName: String,
        accountID: String,
        deploymentID: String,
        confirmed: Bool,
        expectedCanonicalID: String? = nil
    ) async throws -> MutateReport {
        try await mutate(
            operation: operation,
            projectName: projectName,
            accountID: accountID,
            deploymentID: deploymentID,
            confirmed: confirmed,
            liveCanonical: expectedCanonicalID.map { .some($0) }
        )
    }

    /// `liveCanonical`：`nil` = 按账本判资格、不比对；`.some(x)` = 读 live canonical，必须等于 x（x 可为 nil，#12）。
    private func mutate(
        operation: PagesMutation,
        projectName: String,
        accountID: String,
        deploymentID: String,
        confirmed: Bool,
        liveCanonical expectedCanonical: String??
    ) async throws -> MutateReport {
        if !confirmed {
            throw PagesOperationError.confirmationRequired
        }

        var entered = false
        var posted = false
        var result: Deployment?
        var captured: PagesOperationError?
        let matching = DeploymentStore.Selection(accountID: accountID, projectName: projectName)

        let outcome = await deployments.perform(
            matching: matching,
            deploymentID: deploymentID
        ) {
            entered = true
            do {
                let resolved = try self.resolveLedger(projectName: projectName, accountID: accountID)
                let target = try await self.loadTarget(
                    operation: operation,
                    accountID: resolved.accountID,
                    projectName: projectName,
                    deploymentID: deploymentID,
                    token: resolved.token
                )
                _ = try self.requireToken(for: resolved.accountID)
                switch operation {
                case .rollback:
                    let canonicalID: String?
                    let postProjectName: String
                    if let expected = expectedCanonical {
                        let liveList = try await self.api.projects(
                            token: resolved.token, accountID: resolved.accountID
                        )
                        guard let liveProject = liveList.first(where: { $0.name == projectName }) else {
                            throw PagesOperationError.projectNotFound
                        }
                        canonicalID = liveProject.canonicalDeployment?.id
                        guard canonicalID == expected else {
                            throw PagesOperationError.productionChanged
                        }
                        postProjectName = liveProject.name
                    } else {
                        let live = self.projects.projectsByAccount[resolved.accountID]?
                            .first { $0.name == projectName }
                        canonicalID = live?.canonicalDeployment?.id
                        postProjectName = projectName
                    }
                    guard DeploymentActions.canRollback(target, canonicalID: canonicalID) else {
                        throw PagesOperationError.ineligible
                    }
                    posted = true
                    result = try await self.api.rollbackDeployment(
                        token: resolved.token,
                        accountID: resolved.accountID,
                        projectName: postProjectName,
                        deploymentID: target.id
                    )
                case .retry:
                    guard DeploymentActions.canRetry(target) else {
                        throw PagesOperationError.ineligible
                    }
                    posted = true
                    result = try await self.api.retryDeployment(
                        token: resolved.token,
                        accountID: resolved.accountID,
                        projectName: projectName,
                        deploymentID: target.id
                    )
                }
            } catch let error as PagesOperationError {
                captured = error
                throw error
            } catch {
                captured = .failed(ErrorPresentation.action(error))
                throw error
            }
        }

        if !entered {
            throw PagesOperationError.busy
        }
        if let deployment = result, posted {
            onRefresh?()
            return MutateReport(deployment: deployment, appliedToCurrentPanel: outcome == .succeeded)
        }
        throw (captured ?? .failed(deployments.actionError ?? String(localized: "Operation failed", bundle: .module))).withLanded(outcome.landed)
    }
    private struct LedgerTarget {
        var accountID: String
        var project: PagesProject
        var token: String
    }

    /// accountID 是一等键：只在该账号的账本内解析，跨账号同名不存在歧义。
    private func resolveLedger(projectName: String, accountID: String) throws -> LedgerTarget {
        guard let project = projects.projectsByAccount[accountID]?
            .first(where: { $0.name == projectName })
        else {
            throw PagesOperationError.projectNotFound
        }
        let token = try requireToken(for: accountID)
        return LedgerTarget(accountID: accountID, project: project, token: token)
    }

    /// 变更编排的凭据闸门：失效账号透出失效原因（401 / 读 403，与设置页同源），
    /// 未入列 / 无 token 归 `noToken`。
    private func requireToken(for accountID: String) throws -> String {
        try requireAttempt(for: accountID).token
    }

    private func requireAttempt(for accountID: String) throws -> CredentialAttempt {
        switch accounts.usableCredential(for: accountID) {
        case .available(let attempt):
            return attempt
        case .tokenInvalid(let failure):
            throw PagesOperationError.cloudflare(failure.cloudflareError)
        case .missingAccount, .missingToken:
            throw PagesOperationError.noToken
        }
    }

    private func loadTarget(
        operation: PagesMutation,
        accountID: String,
        projectName: String,
        deploymentID: String,
        token: String
    ) async throws -> Deployment {
        let matching = DeploymentStore.Selection(accountID: accountID, projectName: projectName)
        if deployments.selection == matching,
           let row = deployments.deployments.first(where: { $0.id == deploymentID })
        {
            return row
        }
        switch operation {
        case .rollback:
            let list = try await api.deployments(
                token: token, accountID: accountID, projectName: projectName, environment: .production
            )
            guard let found = list.first(where: { $0.id == deploymentID }) else {
                throw PagesOperationError.deploymentNotFound
            }
            return found
        case .retry:
            let env = deployments.selectedEnvironment
            let first = try await api.deployments(
                token: token, accountID: accountID, projectName: projectName, environment: env
            )
            if let found = first.first(where: { $0.id == deploymentID }) { return found }
            let other: DeploymentEnvironment = env == .production ? .preview : .production
            let second = try await api.deployments(
                token: token, accountID: accountID, projectName: projectName, environment: other
            )
            guard let found = second.first(where: { $0.id == deploymentID }) else {
                throw PagesOperationError.deploymentNotFound
            }
            return found
        }
    }
}

public enum PagesMutation: Equatable, Sendable {
    case rollback
    case retry
}

/// mutate / rollback / deploy 失败：文案 + Core 在 `DeploymentStore.perform`（或上传横幅）结算的落点。
/// `landed == true`：已写入当前面板 `actionError` 或上传失败横幅，调用方不再弹 modal。
/// 相等只比 `kind`：`catch PagesOperationError.busy` 这类模式匹配不受落点影响；关心落点的调用方读 `landed`。
public struct PagesOperationError: Error, Equatable, Sendable, LocalizedError {
    public enum Kind: Equatable, Sendable {
        case busy
        case confirmationRequired
        case noToken
        case projectNotFound
        case ineligible
        case targetUnavailable
        case deploymentNotFound
        case productionChanged
        case cloudflare(CloudflareError)
        case failed(String)
        case invalidProjectName(String)
        /// 新建项目：名称已被占用。
        case projectNameTaken(String)
        /// 新建项目：名称不符合 Pages 规则（API 400）。
        case projectNameInvalid(String)
        /// 写 403：token 有效但缺 Pages Edit（不等于缺 Pages Read）。
        case pagesEditRequired
    }

    public var kind: Kind
    /// `perform` 完成时仍选中 matching 并已写 `actionError`，或直传已落失败横幅。
    public var landed: Bool

    public init(kind: Kind, landed: Bool = false) {
        self.kind = kind
        self.landed = landed
    }

    public static var busy: Self { .init(kind: .busy) }
    public static var confirmationRequired: Self { .init(kind: .confirmationRequired) }
    public static var noToken: Self { .init(kind: .noToken) }
    public static var projectNotFound: Self { .init(kind: .projectNotFound) }
    public static var ineligible: Self { .init(kind: .ineligible) }
    public static var targetUnavailable: Self { .init(kind: .targetUnavailable) }
    public static var deploymentNotFound: Self { .init(kind: .deploymentNotFound) }
    public static var productionChanged: Self { .init(kind: .productionChanged) }
    public static func cloudflare(_ error: CloudflareError) -> Self { .init(kind: .cloudflare(error)) }
    public static func failed(_ message: String) -> Self { .init(kind: .failed(message)) }
    public static func invalidProjectName(_ message: String) -> Self { .init(kind: .invalidProjectName(message)) }
    public static func projectNameTaken(_ name: String) -> Self { .init(kind: .projectNameTaken(name)) }
    public static func projectNameInvalid(_ message: String) -> Self { .init(kind: .projectNameInvalid(message)) }
    public static var pagesEditRequired: Self { .init(kind: .pagesEditRequired) }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.kind == rhs.kind }
    /// `catch PagesOperationError.busy { … }`：结构体静态成员作 catch 模式需要这一重载。
    public static func ~= (pattern: Self, error: any Error) -> Bool {
        (error as? Self) == pattern
    }

    public func withLanded(_ landed: Bool) -> Self {
        Self(kind: kind, landed: landed)
    }


    public var userMessage: String {
        switch kind {
        case .busy:
            return String(localized: "Another operation is already running; try again later.", bundle: .module)
        case .confirmationRequired:
            return String(localized: "Confirmation is required before this can continue.", bundle: .module)
        case .noToken:
            return String(localized: "No usable token for this account", bundle: .module)
        case .projectNotFound:
            return String(localized: "The project does not exist or has not synced yet", bundle: .module)
        case .ineligible:
            return String(localized: "This action is not available for this deployment", bundle: .module)
        case .targetUnavailable:
            return String(localized: "This historical deployment can no longer be rolled back.", bundle: .module)
        case .deploymentNotFound:
            return String(localized: "Deployment not found", bundle: .module)
        case .productionChanged:
            return String(localized: "The production deployment has changed; pick the rollback target again in the project detail.", bundle: .module)
        case .cloudflare(let error):
            return error.userMessage
        case .failed(let message):
            return message
        case .invalidProjectName(let message):
            return message
        case .projectNameTaken(let name):
            return String(localized: "The project name \"\(name)\" is taken; choose another.", bundle: .module)
        case .projectNameInvalid(let message):
            return String(localized: "Invalid project name: \(message)", bundle: .module)
        case .pagesEditRequired:
            return String(localized: "The token lacks Cloudflare Pages Edit permission: edit the token in Cloudflare and change Cloudflare Pages from Read to Edit (no need to recreate it)", bundle: .module)
        }
    }

    public var errorDescription: String? { userMessage }

    public var cloudflareError: CloudflareError? {
        if case .cloudflare(let error) = kind { return error }
        return nil
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
