import Testing
import Foundation
@testable import FlareCore

/// CloudflareAPI / TokenStore 的测试替身。
/// 全能力 fake：可配置结果并记录调用。直接满足 `CloudflareAPI`（不采用 `CloudflareAPINarrowStub`），
/// 除 FlareCore 的 `verifyToken` 默认外漏写 requirement 无法编译。窄替身才走 throwing 默认。
class FakeAPI: CloudflareAPI, @unchecked Sendable {
    var accountsResult: Result<[CloudflareAccount], Error> = .success([])
    var projectsResult: Result<[PagesProject], Error> = .success([])
    var deploymentsResult: Result<[Deployment], Error> = .success([])
    var buildLogsResult: Result<[BuildLog], Error> = .success([])
    var rollbackResult: Result<Deployment, Error> = .failure(CloudflareError.api(status: 500, message: "unconfigured rollback", code: nil))
    var retryResult: Result<Deployment, Error> = .failure(CloudflareError.api(status: 500, message: "unconfigured retry", code: nil))
    var createProjectResult: Result<PagesProject, Error> = .failure(
        CloudflareError.api(status: 500, message: "unconfigured createProject", code: nil)
    )
    /// 创建 POST 入账前挂起，供 createAndDeploy 与并发上传的竞态测试。
    var createProjectDelay: Duration?
    private(set) var calls: [(endpoint: String, token: String, accountID: String?)] = []
    /// 每次调用后按序弹出结果（nil = 沿用最后一个）
    var accountsQueue: [Result<[CloudflareAccount], Error>] = []
    var projectsQueue: [Result<[PagesProject], Error>] = []
    /// 按账号弹出（tick 并发拉各账号，多账号用例不能依赖全局调用顺序）；优先于 projectsQueue。
    var projectsQueueByAccount: [String: [Result<[PagesProject], Error>]] = [:]
    var deploymentsQueue: [Result<[Deployment], Error>] = []
    /// deployments 调用记录（endpoint 检查 env 透传）
    private(set) var deploymentCalls: [(accountID: String, projectName: String, env: DeploymentEnvironment)] = []
    private(set) var rollbackIDs: [String] = []
    private(set) var retryIDs: [String] = []
    private(set) var createdProjects: [(accountID: String, name: String, productionBranch: String)] = []
    /// tick/restore 并发调用替身：状态读写串行化。
    private let lock = NSRecursiveLock()

    /// 按 token 返回 /accounts 结果（restore 并发校验多个 token 时不依赖调用顺序）；优先于 accountsQueue。
    var accountsResultByToken: [String: Result<[CloudflareAccount], Error>] = [:]
    /// 按 token 延迟 /accounts 返回（验证并发结果按存储顺序而非完成顺序入列）。
    var accountsDelayByToken: [String: Duration] = [:]
    /// 这些账号的 projects 挂起直到 `resumeProjects`（验证并发 / 轮次在途期间的状态变化）。
    var suspendProjectsFor: Set<String> = []
    private var projectGates: [String: CheckedContinuation<Void, Never>] = [:]
    /// 这些 token 的 /accounts 挂起直到 `resumeAccounts`（握手：预取与 restore 并发）。
    var suspendAccountsFor: Set<String> = []
    private var accountGates: [String: CheckedContinuation<Void, Never>] = [:]

    func accounts(token: String) async throws -> [CloudflareAccount] {
        let delay = lock.withLock {
            calls.append(("accounts", token, nil))
            return accountsDelayByToken[token]
        }
        if let delay { try? await Task.sleep(for: delay) }
        let suspend = lock.withLock { suspendAccountsFor.contains(token) }
        if suspend {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                lock.withLock { accountGates[token] = cont }
            }
        }
        return try lock.withLock {
            if let byToken = accountsResultByToken[token] { return try byToken.get() }
            if !accountsQueue.isEmpty { return try accountsQueue.removeFirst().get() }
            return try accountsResult.get()
        }
    }

    func projects(token: String, accountID: String) async throws -> [PagesProject] {
        let suspend = lock.withLock {
            calls.append(("projects", token, accountID))
            return suspendProjectsFor.contains(accountID)
        }
        if suspend {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                lock.withLock { projectGates[accountID] = cont }
            }
        }
        return try lock.withLock {
            if var queue = projectsQueueByAccount[accountID], !queue.isEmpty {
                let next = queue.removeFirst()
                projectsQueueByAccount[accountID] = queue
                return try next.get()
            }
            if !projectsQueue.isEmpty { return try projectsQueue.removeFirst().get() }
            return try projectsResult.get()
        }
    }

    /// 该账号的 projects 请求已挂起。
    func isProjectsSuspended(_ accountID: String) -> Bool {
        lock.withLock { projectGates[accountID] != nil }
    }

    /// 放行该账号挂起的 projects 请求（未挂起时返回 false）。
    @discardableResult
    func resumeProjects(_ accountID: String) -> Bool {
        let gate = lock.withLock { projectGates.removeValue(forKey: accountID) }
        gate?.resume()
        return gate != nil
    }

    /// 该 token 的 /accounts 请求已挂起。
    func isAccountsSuspended(_ token: String) -> Bool {
        lock.withLock { accountGates[token] != nil }
    }

    /// 放行该 token 挂起的 /accounts 请求（未挂起时返回 false）。
    @discardableResult
    func resumeAccounts(_ token: String) -> Bool {
        let gate = lock.withLock { accountGates.removeValue(forKey: token) }
        gate?.resume()
        return gate != nil
    }

    func deployments(
        token: String, accountID: String, projectName: String, environment: DeploymentEnvironment
    ) async throws -> [Deployment] {
        let suspend = lock.withLock {
            calls.append(("deployments", token, accountID))
            deploymentCalls.append((accountID, projectName, environment))
            return suspendDeployments
        }
        if suspend {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                deploymentsGate = cont
            }
        }
        return try lock.withLock {
            if !deploymentsQueue.isEmpty { return try deploymentsQueue.removeFirst().get() }
            return try deploymentsResult.get()
        }
    }

    /// 竞态测试用：挂起 deployments 直到测试方放行
    var suspendDeployments = false
    nonisolated(unsafe) var deploymentsGate: CheckedContinuation<Void, Never>?
    var suspendRollback = false
    nonisolated(unsafe) var rollbackGate: CheckedContinuation<Void, Never>?
    var suspendBuildLogs = false
    var buildLogsQueue: [Result<[BuildLog], Error>] = []
    private(set) var buildLogsCalls: [(token: String, accountID: String, projectName: String, deploymentID: String)] = []
    private var buildLogsGates: [CheckedContinuation<Void, Never>] = []

    func buildLogs(
        token: String, accountID: String, projectName: String, deploymentID: String
    ) async throws -> [BuildLog] {
        let suspend = lock.withLock {
            calls.append(("buildLogs", token, accountID))
            buildLogsCalls.append((token, accountID, projectName, deploymentID))
            return suspendBuildLogs
        }
        if suspend {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                lock.withLock { buildLogsGates.append(cont) }
            }
        }
        return try lock.withLock {
            if !buildLogsQueue.isEmpty { return try buildLogsQueue.removeFirst().get() }
            return try buildLogsResult.get()
        }
    }

    func suspendedBuildLogsCount() -> Int {
        lock.withLock { buildLogsGates.count }
    }

    @discardableResult
    func resumeBuildLogs() -> Bool {
        let gate = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            guard !buildLogsGates.isEmpty else { return nil }
            return buildLogsGates.removeFirst()
        }
        gate?.resume()
        return gate != nil
    }

    func resumeAllBuildLogs() {
        let gates = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            let g = buildLogsGates
            buildLogsGates = []
            return g
        }
        for gate in gates { gate.resume() }
    }

    func rollbackDeployment(
        token: String, accountID: String, projectName: String, deploymentID: String
    ) async throws -> Deployment {
        calls.append(("rollback", token, accountID))
        rollbackIDs.append(deploymentID)
        if suspendRollback {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                rollbackGate = cont
            }
        }
        return try rollbackResult.get()
    }

    func retryDeployment(
        token: String, accountID: String, projectName: String, deploymentID: String
    ) async throws -> Deployment {
        calls.append(("retry", token, accountID))
        retryIDs.append(deploymentID)
        return try retryResult.get()
    }

    func createProject(
        token: String, accountID: String, name: String, productionBranch: String
    ) async throws -> PagesProject {
        calls.append(("createProject", token, accountID))
        createdProjects.append((accountID, name, productionBranch))
        if let createProjectDelay {
            try await Task.sleep(for: createProjectDelay)
        }
        return try createProjectResult.get()
    }
}

/// restore 竞态测试用：`gatedToken` 的 /accounts 调用挂起直到放行，其余 token 直接返回 `otherResult`。
/// 只实现 `accounts()`；其余 requirement 走 `CloudflareAPINarrowStub` throwing 默认，避免空列表把误调用藏成成功。
final class GatedRestoreAPI: CloudflareAPINarrowStub, @unchecked Sendable {
    private let lock = NSLock()
    private var gate: CheckedContinuation<Void, Never>?
    private let gatedToken: String

    var gatedResult: [CloudflareAccount] = []
    var otherResult: [CloudflareAccount] = []

    init(gatedToken: String) {
        self.gatedToken = gatedToken
    }

    var isGated: Bool {
        lock.lock(); defer { lock.unlock() }
        return gate != nil
    }

    func releaseGate() {
        lock.lock()
        released = true
        let cont = gate
        gate = nil
        lock.unlock()
        cont?.resume()
    }

    private var released = false

    func accounts(token: String) async throws -> [CloudflareAccount] {
        guard token == gatedToken else { return otherResult }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            lock.lock()
            if released {
                lock.unlock()
                cont.resume()
                return
            }
            gate = cont
            lock.unlock()
        }
        return gatedResult
    }
}

/// 覆盖 `allCredentials` 的计数替身：经 `any TokenStore` 动态分派到 witness，
/// 而不是 extension 默认的 N 次 `token(for:)`。
final class CountingAllCredentialsTokenStore: TokenStore, @unchecked Sendable {
    private let inner = InMemoryTokenStore()
    private let lock = NSLock()
    private(set) var allCredentialsCalls = 0
    private(set) var tokenForCalls = 0
    private(set) var allAccountIDsCalls = 0

    func save(token: String, accountID: String) throws {
        try inner.save(token: token, accountID: accountID)
    }

    func token(for accountID: String) throws -> String? {
        lock.lock(); tokenForCalls += 1; lock.unlock()
        return try inner.token(for: accountID)
    }

    func delete(accountID: String) throws {
        try inner.delete(accountID: accountID)
    }

    func allAccountIDs() throws -> [String] {
        lock.lock(); allAccountIDsCalls += 1; lock.unlock()
        return try inner.allAccountIDs()
    }

    func allCredentials() throws -> [StoredCredential] {
        lock.lock(); allCredentialsCalls += 1; lock.unlock()
        return try inner.allCredentials()
    }
}

/// 多账号中途 Keychain 写失败（review P3）：save 对指定账号抛 KeychainError，其余照常。
final class SaveFailsForSomeAccountsTokenStore: TokenStore, @unchecked Sendable {
    private let inner = InMemoryTokenStore()
    private let failingIDs: Set<String>

    init(failingIDs: Set<String>) {
        self.failingIDs = failingIDs
    }

    func save(token: String, accountID: String) throws {
        if failingIDs.contains(accountID) { throw KeychainError(status: -25291) }   // errSecAuthFailed
        try inner.save(token: token, accountID: accountID)
    }

    func token(for accountID: String) throws -> String? { try inner.token(for: accountID) }
    func delete(accountID: String) throws { try inner.delete(accountID: accountID) }
    func allAccountIDs() throws -> [String] { try inner.allAccountIDs() }
    func allCredentials() throws -> [StoredCredential] { try inner.allCredentials() }
}

/// Keychain 删除失败（review P3）：delete 对指定账号抛 KeychainError，其余操作照常。
final class DeleteFailsForSomeAccountsTokenStore: TokenStore, @unchecked Sendable {
    private let inner = InMemoryTokenStore()
    private let failingIDs: Set<String>

    init(failingIDs: Set<String>) {
        self.failingIDs = failingIDs
    }

    func save(token: String, accountID: String) throws { try inner.save(token: token, accountID: accountID) }
    func token(for accountID: String) throws -> String? { try inner.token(for: accountID) }

    func delete(accountID: String) throws {
        if failingIDs.contains(accountID) { throw KeychainError(status: -25291) }   // errSecAuthFailed
        try inner.delete(accountID: accountID)
    }

    func allAccountIDs() throws -> [String] { try inner.allAccountIDs() }
    func allCredentials() throws -> [StoredCredential] { try inner.allCredentials() }
}

@MainActor
struct AccountStoreTests {
    private func sampleProject(status: StageStatus) -> PagesProject {
        PagesProject(
            id: "p", name: "n", subdomain: nil, productionBranch: nil, createdOn: nil,
            canonicalDeployment: Deployment(
                id: "d", environment: "production", url: nil, aliases: nil,
                latestStage: Stage(name: "deploy", status: status, startedOn: nil, endedOn: nil),
                stages: nil, deploymentTrigger: nil, createdOn: nil, modifiedOn: nil, isSkipped: nil
            )
        )
    }

    @Test func addTokenVerifiesAndPersistsPerAccount() async throws {
        let api = FakeAPI()
        api.accountsResult = .success([
            CloudflareAccount(id: "000000000000000000000000000000a1", name: "One"),
            CloudflareAccount(id: "000000000000000000000000000000a2", name: "Two"),
        ])
        let store = InMemoryTokenStore()
        let accounts = AccountStore(tokenStore: store, api: api)

        let added = try await accounts.addToken(" tok ")
        #expect(added.map(\.id) == ["000000000000000000000000000000a1", "000000000000000000000000000000a2"])
        #expect(try store.token(for: "000000000000000000000000000000a1") == "tok")
        #expect(try store.token(for: "000000000000000000000000000000a2") == "tok")
        #expect(try store.allAccountIDs() == ["000000000000000000000000000000a1", "000000000000000000000000000000a2"])
    }

    @Test func restoreThroughExistentialDispatchesConformerAllCredentialsOnce() async throws {
        let a1 = "000000000000000000000000000000a1"
        let a2 = "000000000000000000000000000000a2"
        let api = FakeAPI()
        api.accountsResult = .success([
            CloudflareAccount(id: a1, name: "One"),
            CloudflareAccount(id: a2, name: "Two"),
        ])
        let store = CountingAllCredentialsTokenStore()
        try store.save(token: "tok", accountID: a1)
        try store.save(token: "tok", accountID: a2)
        let accounts = AccountStore(tokenStore: store, api: api)

        // 启动路径：后台读一次凭据，restore 复用同一份，不得再触达存储。
        let credentials = accounts.storedCredentialsOffMain()
        #expect(credentials.map(\.id) == [a1, a2])
        #expect(store.allCredentialsCalls == 1)
        #expect(store.tokenForCalls == 0)
        #expect(store.allAccountIDsCalls == 0)

        // restore 提交前重读一次索引（撤销竞态合并）——只读 id，不逐条读 token。
        await accounts.restore(credentials: credentials)
        #expect(store.allCredentialsCalls == 1)
        #expect(store.tokenForCalls == 0)
        #expect(accounts.accounts.map(\.account.id) == [a1, a2])

        // restore() 自行读存储时同样只走一次 witness，不是 extension 默认的逐条 token(for:)。
        let relaunched = AccountStore(tokenStore: store, api: api)
        await relaunched.restore()
        #expect(store.allCredentialsCalls == 2)
        #expect(store.tokenForCalls == 0)
        #expect(relaunched.accounts.map(\.account.id) == [a1, a2])
    }

    @Test func addEmptyTokenThrowsInvalid() async {
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: FakeAPI())
        await #expect(throws: CloudflareError.tokenInvalid) {
            try await accounts.addToken("   ")
        }
    }

    @Test func addToken401DoesNotPersist() async throws {
        let api = FakeAPI()
        api.accountsResult = .failure(CloudflareError.tokenInvalid)
        let store = InMemoryTokenStore()
        let accounts = AccountStore(tokenStore: store, api: api)
        await #expect(throws: CloudflareError.tokenInvalid) {
            try await accounts.addToken("dead")
        }
        #expect(try store.allAccountIDs().isEmpty)
        #expect(accounts.accounts.isEmpty)
    }

    @Test func addToken403DoesNotPersist() async throws {
        let api = FakeAPI()
        api.accountsResult = .failure(CloudflareError.permissionDenied)
        let store = InMemoryTokenStore()
        let accounts = AccountStore(tokenStore: store, api: api)
        await #expect(throws: CloudflareError.permissionDenied) {
            try await accounts.addToken("limited")
        }
        #expect(try store.allAccountIDs().isEmpty)
        #expect(accounts.accounts.isEmpty)
    }

    @Test func addTokenReturnsEveryAccountCoveredByToken() async throws {
        let api = FakeAPI()
        api.accountsResult = .success([
            CloudflareAccount(id: "000000000000000000000000000000a1", name: "One"),
            CloudflareAccount(id: "000000000000000000000000000000a2", name: "Two"),
        ])
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api)
        _ = try await accounts.addToken("tok")
        let again = try await accounts.addToken("tok")
        #expect(again.map(\.name) == ["One", "Two"])
        #expect(accounts.accounts.count == 2)
    }

    @Test func restoreMarksInvalidOnlyOn401() async throws {
        let api = FakeAPI()
        api.accountsQueue = [.failure(CloudflareError.tokenInvalid)]
        let store = InMemoryTokenStore()
        try store.save(token: "dead", accountID: "000000000000000000000000000000a1")
        let accounts = AccountStore(tokenStore: store, api: api)

        await accounts.restore()
        #expect(accounts.accounts.count == 1)
        #expect(accounts.accounts[0].state == .tokenInvalid)
        #expect(accounts.accounts[0].credentialFailure == .tokenInvalid)
        #expect(accounts.accounts[0].account.id == "000000000000000000000000000000a1")
    }

    @Test func restoreMarksInvalidOn403() async throws {
        let api = FakeAPI()
        api.accountsQueue = [.failure(CloudflareError.permissionDenied)]
        let store = InMemoryTokenStore()
        try store.save(token: "limited", accountID: "000000000000000000000000000000a1")
        let accounts = AccountStore(tokenStore: store, api: api)

        await accounts.restore()
        #expect(accounts.accounts.count == 1)
        #expect(accounts.accounts[0].state == .tokenInvalid)
        #expect(accounts.accounts[0].credentialFailure == .permissionDenied)
    }


    @Test func restoreWritesPerAccountCredentialFailure() async throws {
        let a1 = "000000000000000000000000000000a1"
        let a2 = "000000000000000000000000000000a2"
        let api = FakeAPI()
        api.accountsResultByToken = [
            "dead": .failure(CloudflareError.tokenInvalid),
            "limited": .failure(CloudflareError.permissionDenied),
        ]
        let store = InMemoryTokenStore()
        try store.save(token: "dead", accountID: a1)
        try store.save(token: "limited", accountID: a2)
        let accounts = AccountStore(tokenStore: store, api: api)
        await accounts.restore()
        #expect(accounts.accounts.first { $0.account.id == a1 }?.state == .tokenInvalid)
        #expect(accounts.accounts.first { $0.account.id == a1 }?.credentialFailure == .tokenInvalid)
        #expect(accounts.accounts.first { $0.account.id == a2 }?.state == .tokenInvalid)
        #expect(accounts.accounts.first { $0.account.id == a2 }?.credentialFailure == .permissionDenied)
    }
    @Test func restoreKeepsPollingThroughTransientErrors() async throws {
        // 离线/限流不否定凭据：账号以 id 占位入列（upToDate），tick 继续轮询
        let api = FakeAPI()
        api.accountsQueue = [.failure(CloudflareError.offline)]
        let store = InMemoryTokenStore()
        try store.save(token: "tok", accountID: "000000000000000000000000000000a1")
        let accounts = AccountStore(tokenStore: store, api: api)

        await accounts.restore()
        #expect(accounts.accounts.count == 1)
        #expect(accounts.accounts[0].state == .upToDate)
        #expect(accounts.token(for: "000000000000000000000000000000a1") == "tok")
    }

    @Test func restoreKeepsEntryForAccountMissingFromList() async throws {
        // token 有效但 /accounts 首页不含该账号：保守保留条目（accounts() 不翻页，无法断定账号已消失）
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: "00000000000000000000000000000ff1", name: "Other")])
        let store = InMemoryTokenStore()
        try store.save(token: "tok", accountID: "00000000000000000000000000000ff2")
        let accounts = AccountStore(tokenStore: store, api: api)

        await accounts.restore()
        #expect(accounts.accounts.isEmpty)
        #expect(try store.token(for: "00000000000000000000000000000ff2") == "tok")
    }

    @Test func readdingTokenClearsInvalidState() async throws {
        // 失效账号重录 token 后恢复 upToDate，tick 不再跳过
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: "000000000000000000000000000000a1", name: "One")])
        api.accountsQueue = [.failure(CloudflareError.tokenInvalid)] // restore 时 401
        let store = InMemoryTokenStore()
        try store.save(token: "dead", accountID: "000000000000000000000000000000a1")
        let accounts = AccountStore(tokenStore: store, api: api)
        await accounts.restore()
        #expect(accounts.accounts[0].state == .tokenInvalid)
        #expect(accounts.accounts[0].credentialFailure == .tokenInvalid)

        api.accountsQueue = [.success([CloudflareAccount(id: "000000000000000000000000000000a1", name: "One")])]
        _ = try await accounts.addToken("fresh")
        #expect(accounts.accounts[0].state == .upToDate)
        #expect(accounts.accounts[0].credentialFailure == nil)
        #expect(try store.token(for: "000000000000000000000000000000a1") == "fresh")
    }

    @Test func restoreMergesAccountAddedDuringRestore() async throws {
        // 回归：restore 的网络等待期间用户录入新 token（addToken 已入账本），
        // restore 提交时不得整体覆盖账本把新账号抹掉（曾消失到下次重启）
        let stored = "000000000000000000000000000000a1"
        let added = "000000000000000000000000000000b2"
        let api = GatedRestoreAPI(gatedToken: "tok-stored")
        api.gatedResult = [CloudflareAccount(id: stored, name: "Stored")]
        api.otherResult = [CloudflareAccount(id: added, name: "Added")]
        let store = InMemoryTokenStore()
        try store.save(token: "tok-stored", accountID: stored)
        let accounts = AccountStore(tokenStore: store, api: api)

        let restoreTask = Task { await accounts.restore() }
        // 等 restore 挂在 /accounts 上再并发录入
        while !api.isGated {
            try await Task.sleep(for: .milliseconds(10))
        }
        _ = try await accounts.addToken("tok-new")
        api.releaseGate()
        await restoreTask.value

        #expect(accounts.accounts.map(\.account.id).sorted() == [stored, added])
        #expect(accounts.token(for: added) == "tok-new")
        #expect(accounts.token(for: stored) == "tok-stored")
    }

    @Test func restoreDoesNotResurrectAccountRevokedDuringRestore() async throws {
        // 回归：restore 等待期间撤销账号（Keychain + 索引已删），
        // restore 完成后不得把账号或内存 token 副本带回来
        let stored = "000000000000000000000000000000a1"
        let api = GatedRestoreAPI(gatedToken: "tok-stored")
        api.gatedResult = [CloudflareAccount(id: stored, name: "Stored")]
        let store = InMemoryTokenStore()
        try store.save(token: "tok-stored", accountID: stored)
        let accounts = AccountStore(tokenStore: store, api: api)

        let restoreTask = Task { await accounts.restore() }
        while !api.isGated {
            try await Task.sleep(for: .milliseconds(10))
        }
        accounts.revoke(accountID: stored)
        api.releaseGate()
        await restoreTask.value

        #expect(accounts.accounts.isEmpty)
        #expect(accounts.token(for: stored) == nil)
        #expect(!accounts.hasAnyToken)
        #expect(try store.allAccountIDs().isEmpty)
    }

    @Test func restoreKeepsTokenReenteredDuringRestore() async throws {
        // 回归（review M1）：等待期间对同一账号重录 token（addToken 已写新 token 且验证入列），
        // restore 不得把旧 token 写回内存——否则轮询用旧 token 401，把刚录入的有效 token 标失效
        let stored = "000000000000000000000000000000a1"
        let api = GatedRestoreAPI(gatedToken: "tok-old")
        api.gatedResult = [CloudflareAccount(id: stored, name: "Stored")]
        api.otherResult = [CloudflareAccount(id: stored, name: "Stored")]
        let store = InMemoryTokenStore()
        try store.save(token: "tok-old", accountID: stored)
        let accounts = AccountStore(tokenStore: store, api: api)

        let restoreTask = Task { await accounts.restore() }
        while !api.isGated {
            try await Task.sleep(for: .milliseconds(10))
        }
        _ = try await accounts.addToken("tok-new")  // 同账号重录
        api.releaseGate()
        await restoreTask.value

        #expect(accounts.accounts.map(\.account.id) == [stored])
        #expect(accounts.accounts[0].state == .upToDate)
        #expect(accounts.token(for: stored) == "tok-new")
        #expect(try store.token(for: stored) == "tok-new")
    }

    @Test func revokeRemovesKeychainEntry() async throws {
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: "000000000000000000000000000000a1", name: "One")])
        let store = InMemoryTokenStore()
        let accounts = AccountStore(tokenStore: store, api: api)
        _ = try await accounts.addToken("tok")

        accounts.revoke(accountID: "000000000000000000000000000000a1")
        #expect(try store.token(for: "000000000000000000000000000000a1") == nil)
        #expect(accounts.token(for: "000000000000000000000000000000a1") == nil)
        #expect(!accounts.hasAnyToken)
    }

    @Test func accountIDMustBe32Hex() {
        #expect(CloudflareAccount.isValidID("0123456789abcdef0123456789ABCDEF"))
        #expect(!CloudflareAccount.isValidID("a1"))
        #expect(!CloudflareAccount.isValidID(""))
        #expect(!CloudflareAccount.isValidID(String(repeating: "a", count: 31)))
        #expect(!CloudflareAccount.isValidID(String(repeating: "a", count: 33)))
        #expect(!CloudflareAccount.isValidID(String(repeating: "a", count: 31) + "g"))
        #expect(!CloudflareAccount.isValidID(" " + String(repeating: "a", count: 31)))
    }

    @Test func addTokenRejectsMalformedAccountIDWithoutPersisting() async throws {
        let valid = "000000000000000000000000000000a1"
        let api = FakeAPI()
        api.accountsResult = .success([
            CloudflareAccount(id: valid, name: "Real"),
            CloudflareAccount(id: "a1", name: "Stub"),
        ])
        let store = InMemoryTokenStore()
        let accounts = AccountStore(tokenStore: store, api: api)

        await #expect(throws: InvalidAccountIDError(accountIDs: ["a1"])) {
            try await accounts.addToken("tok")
        }
        #expect(try store.allAccountIDs().isEmpty)
        #expect(accounts.accounts.isEmpty)
        #expect(!accounts.hasAnyToken)
    }

    @Test func restoreSkipsMalformedStoredIDAndNeverPollsIt() async throws {
        // 真机 7003 回归：存储里的非法 id "a1" 不得入列，否则 tick 会请求 /accounts/a1/pages/projects
        let valid = "000000000000000000000000000000b2"
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: valid, name: "Real")])
        let store = InMemoryTokenStore()
        try store.save(token: "stale", accountID: "a1")
        try store.save(token: "tok", accountID: valid)
        let accounts = AccountStore(tokenStore: store, api: api)

        await accounts.restore()
        #expect(accounts.accounts.map(\.account.id) == [valid])
        #expect(accounts.token(for: "a1") == nil)
        #expect(!api.calls.contains { $0.token == "stale" })

        await PollingEngine(api: api, accounts: accounts, projects: ProjectStore()).tick()
        #expect(api.calls.filter { $0.endpoint == "projects" }.map(\.accountID) == [valid])
    }

    @Test func revokeAllAlsoDeletesStoredIDsThatWereNotRestored() async throws {
        let valid = "000000000000000000000000000000c3"
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: valid, name: "Real")])
        let store = InMemoryTokenStore()
        try store.save(token: "stale", accountID: "a1")
        try store.save(token: "tok", accountID: valid)
        let accounts = AccountStore(tokenStore: store, api: api)
        await accounts.restore()
        #expect(accounts.token(for: "a1") == nil)

        accounts.revokeAll()
        #expect(try store.allAccountIDs() == [])
        #expect(accounts.accounts.isEmpty)
        #expect(!accounts.hasAnyToken)
    }

    // MARK: 多账号中途 Keychain 写失败（review P3）：本次调用整体回滚，菜单引导恢复

    @Test func addTokenKeychainFailureMidAccountsRollsBackTokensAndLedger() async throws {
        let a1 = "000000000000000000000000000000a1"
        let a2 = "000000000000000000000000000000a2"
        let api = FakeAPI()
        api.accountsResult = .success([
            CloudflareAccount(id: a1, name: "One"),
            CloudflareAccount(id: a2, name: "Two"),
        ])
        let store = SaveFailsForSomeAccountsTokenStore(failingIDs: [a2])
        let accounts = AccountStore(tokenStore: store, api: api)

        do {
            _ = try await accounts.addToken("tok")
            Issue.record("addToken should have thrown KeychainError")
        } catch let error as KeychainError {
            #expect(error.osstatus == -25291)
        } catch {
            Issue.record("unexpected error type: \(String(describing: type(of: error)))")
        }
        // 回滚后 tokens 与账本同键（都空）：菜单恢复「未录入」引导，
        // 而不是曾经的 hasAnyToken=true 且 usableAccounts 为空（既无可用账号也不给引导）
        #expect(accounts.token(for: a1) == nil)
        #expect(!accounts.hasAnyToken)
        #expect(accounts.accounts.isEmpty)
        #expect(accounts.usableAccounts.isEmpty)
        #expect(accounts.credentialsBlocked)
        let shot = TokenOnboarding.snapshot(
            accounts: accounts, projects: ProjectStore(), admission: nil, selectedAccountID: nil
        )
        #expect(shot.menuFormGuidance == TokenOnboarding.emptyTokenGuidance)
        #expect(shot.settingsFormGuidance == TokenOnboarding.settingsEmptyTokenGuidance)
    }

    @Test func addTokenKeychainFailureRestoresPreviousRowStateAndGeneration() async throws {
        let a1 = "000000000000000000000000000000a1"
        let a2 = "000000000000000000000000000000a2"
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: a1, name: "One")])
        let store = SaveFailsForSomeAccountsTokenStore(failingIDs: [a2])
        let accounts = AccountStore(tokenStore: store, api: api)
        _ = try await accounts.addToken("old")
        accounts.markInvalid(accountID: a1, failure: .tokenInvalid)
        let generationBefore = accounts.credentialGenerations

        // 再录入覆盖 a1 + a2；a2 的 Keychain 写失败 → 已翻成 upToDate 的 a1 行、
        // 内存 token 与代际全部回到录入前，a2 不入账本
        api.accountsResult = .success([
            CloudflareAccount(id: a1, name: "One"),
            CloudflareAccount(id: a2, name: "Two"),
        ])
        do {
            _ = try await accounts.addToken("new")
            Issue.record("addToken should have thrown KeychainError")
        } catch let error as KeychainError {
            #expect(error.osstatus == -25291)
        } catch {
            Issue.record("unexpected error type: \(String(describing: type(of: error)))")
        }
        #expect(accounts.accounts.map(\.account.id) == [a1])
        #expect(accounts.accounts[0].state == .tokenInvalid)
        #expect(accounts.accounts[0].credentialFailure == .tokenInvalid)
        #expect(accounts.token(for: a1) == "old")
        #expect(accounts.token(for: a2) == nil)
        #expect(accounts.credentialGenerations == generationBefore)
        #expect(accounts.allAccountsInvalid)
        #expect(accounts.credentialsBlocked)
        // Keychain 里 a1 已写成 "new"（有意不回删：token 已通过验证，下次启动 restore 接回账本）
        #expect(try store.token(for: a1) == "new")
    }

    // MARK: 撤销时 Keychain 删除失败（review P3）：不假装成功

    @Test func revokeReturnsKeychainDeleteFailureButStillPrunesLedger() async throws {
        let a1 = "000000000000000000000000000000a1"
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: a1, name: "One")])
        let store = DeleteFailsForSomeAccountsTokenStore(failingIDs: [a1])
        let accounts = AccountStore(tokenStore: store, api: api)
        _ = try await accounts.addToken("tok")

        // 内存账本照常清（轮询立即停），失败返回给调用方透出设置页，而不是 try? 吞掉
        let failure = try #require(accounts.revoke(accountID: a1) as? KeychainError)
        #expect(failure.osstatus == -25291)
        #expect(accounts.accounts.isEmpty)
        #expect(accounts.token(for: a1) == nil)
        #expect(!accounts.hasAnyToken)
        // 存储条目仍在 → 下次启动 restore 会把账号接回来；这正是必须透给用户的原因
        #expect(try store.allAccountIDs() == [a1])
        // 设置页文案指向 Keychain 句式（OSStatus 数值随 locale 分组格式化，不断言具体数字）；
        // 不再叫用户「再点一次撤销」——账号行已从列表消失（review M2）
        let message = TokenOnboarding.revokeKeychainFailureMessage(failure)
        #expect(message.contains("Keychain"))
        #expect(!message.contains("revoke again"))
    }

    @Test func revokeReturnsNilWhenDeleteSucceeds() async throws {
        let a1 = "000000000000000000000000000000a1"
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: a1, name: "One")])
        let store = DeleteFailsForSomeAccountsTokenStore(failingIDs: [])
        let accounts = AccountStore(tokenStore: store, api: api)
        _ = try await accounts.addToken("tok")

        #expect(accounts.revoke(accountID: a1) == nil)
        #expect(try store.allAccountIDs().isEmpty)
        #expect(accounts.accounts.isEmpty)
        #expect(!accounts.hasAnyToken)
    }

    @Test func revokeAllReturnsFirstDeleteFailureAndKeepsRestPruning() async throws {
        let a1 = "000000000000000000000000000000a1"
        let a2 = "000000000000000000000000000000a2"
        let api = FakeAPI()
        api.accountsResultByToken = ["tok": .success([
            CloudflareAccount(id: a1, name: "One"),
            CloudflareAccount(id: a2, name: "Two"),
        ])]
        let store = DeleteFailsForSomeAccountsTokenStore(failingIDs: [a2])
        try store.save(token: "tok", accountID: a1)
        try store.save(token: "tok", accountID: a2)
        let accounts = AccountStore(tokenStore: store, api: api)
        await accounts.restore()
        #expect(accounts.accounts.count == 2)

        let failure = try #require(accounts.revokeAll() as? KeychainError)
        #expect(failure.osstatus == -25291)
        #expect(accounts.accounts.isEmpty)          // 内存账本照常清空
        #expect(!accounts.hasAnyToken)
        #expect(try store.allAccountIDs() == [a2])  // a1 删干净，a2 删除失败仍在
        #expect(TokenOnboarding.revokeKeychainFailureMessage(failure).contains("Keychain"))
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct PollingEngineTests {
    private func sampleProjects(status: StageStatus) -> [PagesProject] {
        [PagesProject(
            id: "p", name: "n", subdomain: nil, productionBranch: nil, createdOn: nil,
            canonicalDeployment: Deployment(
                id: "d", environment: "production", url: nil, aliases: nil,
                latestStage: Stage(name: "deploy", status: status, startedOn: nil, endedOn: nil),
                stages: nil, deploymentTrigger: nil, createdOn: nil, modifiedOn: nil, isSkipped: nil
            )
        )]
    }

    @Test func intervalLadder() {
        #expect(PollingEngine.interval(panelState: .closed, deploymentInFlight: false) == .seconds(60))
        // 关闭档部署进行中：60s 基线升到 10s（roadmap「有 active 部署时临时升到 10s」）
        #expect(PollingEngine.interval(panelState: .closed, deploymentInFlight: true) == .seconds(10))
        #expect(PollingEngine.interval(panelState: .open, deploymentInFlight: false) == .seconds(10))
        #expect(PollingEngine.interval(panelState: .open, deploymentInFlight: true) == .seconds(5))
    }

    @Test func requestsPerRoundCountsPagesAndDetail() {
        #expect(PollingEngine.requestsPerRound(projectCounts: [], fetchDetail: false) == 0)
        // 空账号也要发第 1 页
        #expect(PollingEngine.requestsPerRound(projectCounts: [0], fetchDetail: false) == 1)
        #expect(PollingEngine.requestsPerRound(projectCounts: [10], fetchDetail: false) == 1)
        #expect(PollingEngine.requestsPerRound(projectCounts: [11], fetchDetail: false) == 2)
        // 仓库基准的规模：3 账号 × 40 项目 = 12 页，面板开着选中项目 +1
        #expect(PollingEngine.requestsPerRound(projectCounts: [40, 40, 40], fetchDetail: true) == 13)
    }

    @Test func smallAccountsKeepTheTierLadder() {
        // 20 个项目 + 详情 = 3 个请求 / 轮：下限 3s，四个档位都不受影响
        for (panel, inFlight, want) in [
            (PollingEngine.PanelState.closed, false, 60), (.closed, true, 10), (.open, false, 10), (.open, true, 5),
        ] {
            #expect(
                PollingEngine.interval(panelState: panel, deploymentInFlight: inFlight, requestsPerRound: 3)
                    == .seconds(want)
            )
        }
    }

    @Test func largeAccountsAreSpacedOutToTheBudgetShare() {
        // 13 个请求 / 轮、最多占 25% 配额（1 请求 / 秒）→ 间隔不短于 13s
        #expect(PollingEngine.interval(panelState: .open, deploymentInFlight: true, requestsPerRound: 13) == .seconds(13))
        #expect(PollingEngine.interval(panelState: .open, deploymentInFlight: false, requestsPerRound: 13) == .seconds(13))
        // 关闭档本来就够慢
        #expect(PollingEngine.interval(panelState: .closed, deploymentInFlight: false, requestsPerRound: 13) == .seconds(60))
        // 极大的账号连关闭档也要拉长
        #expect(PollingEngine.interval(panelState: .closed, deploymentInFlight: false, requestsPerRound: 90) == .seconds(90))
    }

    @Test func rateLimitBackoffHonorsRetryAfterWithinBounds() {
        #expect(PollingEngine.rateLimitBackoff(retryAfterSeconds: 120) == .seconds(120))
        #expect(PollingEngine.rateLimitBackoff(retryAfterSeconds: nil) == .seconds(60))
        #expect(PollingEngine.rateLimitBackoff(retryAfterSeconds: 0) == .seconds(60))
        #expect(PollingEngine.rateLimitBackoff(retryAfterSeconds: 86_400) == .seconds(300))
        // 等待只会拉长间隔，不会缩短
        #expect(
            PollingEngine.interval(
                panelState: .open, deploymentInFlight: true, requestsPerRound: 2, rateLimitBackoff: .seconds(120)
            ) == .seconds(120)
        )
        #expect(
            PollingEngine.interval(
                panelState: .closed, deploymentInFlight: false, requestsPerRound: 2, rateLimitBackoff: .seconds(30)
            ) == .seconds(60)
        )
    }

    @Test func tickReplacesProjectsPerAccount() async throws {
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: "000000000000000000000000000000a1", name: "One")])
        api.projectsResult = .success(sampleProjects(status: .success))
        let store = InMemoryTokenStore()
        let accounts = AccountStore(tokenStore: store, api: api)
        _ = try await accounts.addToken("tok")
        let projects = ProjectStore()

        await PollingEngine(api: api, accounts: accounts, projects: projects).tick()
        #expect(projects.projectsByAccount["000000000000000000000000000000a1"]?.count == 1)
        #expect(projects.worstStatus == .green)
        #expect(projects.lastError == nil)
        #expect(api.calls.first(where: { $0.endpoint == "projects" })?.accountID == "000000000000000000000000000000a1")
    }

    @Test func tickTreatsCancellationAsNeitherErrorNorInvalid() async throws {
        // 回归：轮询任务取消（退出瞬间）不该把 CancellationError 结算成「网络不可达」，
        // 也不该因此标记 token 失效
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: "000000000000000000000000000000a1", name: "One")])
        let store = InMemoryTokenStore()
        let accounts = AccountStore(tokenStore: store, api: api)
        _ = try await accounts.addToken("tok")
        api.projectsQueue = [.failure(CancellationError())]
        let projects = ProjectStore()

        await PollingEngine(api: api, accounts: accounts, projects: projects).tick()
        #expect(projects.lastError == nil)
        #expect(projects.lastErrorByAccount.isEmpty)
        #expect(accounts.accounts.first?.state == .upToDate)
    }

    @Test func fullyCancelledTickKeepsPreviousError() async throws {
        // 回归：整轮都是取消（stop() 打断）没有新信息，不该抹掉上一轮的限流提示
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: "000000000000000000000000000000a1", name: "One")])
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api)
        _ = try await accounts.addToken("tok")
        api.projectsQueue = [
            .failure(CloudflareError.rateLimited(retryAfterSeconds: nil)),
            .failure(CancellationError()),
        ]
        let projects = ProjectStore()
        let engine = PollingEngine(api: api, accounts: accounts, projects: projects)

        await engine.tick()
        #expect(projects.lastError == .rateLimited(retryAfterSeconds: nil))
        #expect(projects.lastErrorByAccount["000000000000000000000000000000a1"] == .rateLimited(retryAfterSeconds: nil))
        await engine.tick()
        #expect(projects.lastError == .rateLimited(retryAfterSeconds: nil))
        #expect(projects.lastErrorByAccount["000000000000000000000000000000a1"] == .rateLimited(retryAfterSeconds: nil))
    }

    @Test func tickMarksTokenInvalidAndContinuesOtherAccounts() async throws {
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: "000000000000000000000000000000a1", name: "One"), CloudflareAccount(id: "000000000000000000000000000000a2", name: "Two")])
        // a1 失效；a2 成功
        api.projectsQueueByAccount = [
            "000000000000000000000000000000a1": [.failure(CloudflareError.tokenInvalid)],
            "000000000000000000000000000000a2": [.success(sampleProjects(status: .success))],
        ]
        let store = InMemoryTokenStore()
        let accounts = AccountStore(tokenStore: store, api: api)
        _ = try await accounts.addToken("tok")
        let projects = ProjectStore()

        await PollingEngine(api: api, accounts: accounts, projects: projects).tick()
        #expect(accounts.accounts.first { $0.account.id == "000000000000000000000000000000a1" }?.state == .tokenInvalid)
        #expect(accounts.accounts.first { $0.account.id == "000000000000000000000000000000a1" }?.credentialFailure == .tokenInvalid)
        #expect(accounts.accounts.first { $0.account.id == "000000000000000000000000000000a2" }?.state == .upToDate)
        #expect(projects.projectsByAccount["000000000000000000000000000000a2"]?.count == 1)
        #expect(projects.lastUpdatedByAccount["000000000000000000000000000000a2"] != nil)
        #expect(projects.lastUpdatedByAccount["000000000000000000000000000000a1"] == nil)
        #expect(projects.lastError == nil)
        #expect(accounts.hasValidToken)
        #expect(!accounts.allAccountsInvalid)
    }

    @Test func perAccountFailureSurvivesPartialSuccessAndClearsOnRecovery() async throws {
        let a1 = "000000000000000000000000000000a1"
        let a2 = "000000000000000000000000000000a2"
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: a1, name: "One"), CloudflareAccount(id: a2, name: "Two")])
        api.projectsQueueByAccount = [
            a1: [.success(sampleProjects(status: .success)), .success(sampleProjects(status: .success))],
            a2: [.failure(CloudflareError.rateLimited(retryAfterSeconds: nil)), .success(sampleProjects(status: .success))],
        ]
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api)
        _ = try await accounts.addToken("tok")
        let projects = ProjectStore()
        let engine = PollingEngine(api: api, accounts: accounts, projects: projects)

        await engine.tick()
        // 部分成功：全局错误被清掉，但失败的账号自己的原因还在
        #expect(projects.lastError == nil)
        #expect(projects.lastErrorByAccount[a2] == .rateLimited(retryAfterSeconds: nil))
        #expect(projects.lastErrorByAccount[a1] == nil)

        await engine.tick()
        #expect(projects.lastErrorByAccount[a2] == nil)
    }

    @Test func genericFailureIsRecordedAsOfflinePerAccount() async throws {
        struct Boom: Error {}
        let a1 = "000000000000000000000000000000a1"
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: a1, name: "One")])
        api.projectsQueue = [.failure(Boom())]
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api)
        _ = try await accounts.addToken("tok")
        let projects = ProjectStore()

        await PollingEngine(api: api, accounts: accounts, projects: projects).tick()
        #expect(projects.lastError == .offline)
        #expect(projects.lastErrorByAccount[a1] == .offline)
        #expect(accounts.accounts.first?.state == .upToDate)
    }

    @Test func credentialFailureClearsPerAccountErrorRatherThanRecordingIt() async throws {
        let a1 = "000000000000000000000000000000a1"
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: a1, name: "One")])
        api.projectsQueue = [
            .failure(CloudflareError.rateLimited(retryAfterSeconds: nil)),
            .failure(CloudflareError.tokenInvalid),
        ]
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api)
        _ = try await accounts.addToken("tok")
        let projects = ProjectStore()
        let engine = PollingEngine(api: api, accounts: accounts, projects: projects)

        await engine.tick()
        #expect(projects.lastErrorByAccount[a1] == .rateLimited(retryAfterSeconds: nil))

        await engine.tick()
        #expect(projects.lastErrorByAccount[a1] == nil)
        #expect(accounts.accounts.first?.state == .tokenInvalid)
        #expect(projects.lastError == .tokenInvalid)
    }

    @Test func permissionDeniedClearsPerAccountErrorRatherThanRecordingIt() async throws {
        let a1 = "000000000000000000000000000000a1"
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: a1, name: "One")])
        api.projectsQueue = [
            .failure(CloudflareError.rateLimited(retryAfterSeconds: nil)),
            .failure(CloudflareError.permissionDenied),
        ]
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api)
        _ = try await accounts.addToken("tok")
        let projects = ProjectStore()
        let engine = PollingEngine(api: api, accounts: accounts, projects: projects)

        await engine.tick()
        #expect(projects.lastErrorByAccount[a1] == .rateLimited(retryAfterSeconds: nil))

        await engine.tick()
        #expect(projects.lastErrorByAccount[a1] == nil)
        #expect(accounts.accounts.first?.credentialFailure == .permissionDenied)
        #expect(projects.lastError == .permissionDenied)
    }

    @Test func cancelledAccountDoesNotBlockLaterSuccess() async throws {
        let a1 = "000000000000000000000000000000a1"
        let a2 = "000000000000000000000000000000a2"
        let api = FakeAPI()
        api.accountsResult = .success([
            CloudflareAccount(id: a1, name: "One"),
            CloudflareAccount(id: a2, name: "Two"),
        ])
        api.projectsQueueByAccount = [
            a1: [.failure(CancellationError())],
            a2: [.success(sampleProjects(status: .success))],
        ]
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api)
        _ = try await accounts.addToken("tok")
        let projects = ProjectStore()

        await PollingEngine(api: api, accounts: accounts, projects: projects).tick()
        #expect(projects.lastErrorByAccount[a1] == nil)
        #expect(projects.lastErrorByAccount[a2] == nil)
        #expect(projects.projectsByAccount[a2]?.count == 1)
        #expect(projects.lastError == nil)
    }

    @Test func tickMarksInvalidOn403MissingPagesRead() async throws {
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: "000000000000000000000000000000a1", name: "One")])
        api.projectsQueue = [.failure(CloudflareError.permissionDenied)]
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api)
        _ = try await accounts.addToken("tok")
        let projects = ProjectStore()

        await PollingEngine(api: api, accounts: accounts, projects: projects).tick()
        #expect(accounts.accounts[0].state == .tokenInvalid)
        #expect(accounts.accounts[0].credentialFailure == .permissionDenied)
        #expect(projects.lastError == .permissionDenied)
        #expect(accounts.allAccountsInvalid)
    }

    @Test func tickRecordsPerAccount401And403() async throws {
        let a1 = "000000000000000000000000000000a1"
        let a2 = "000000000000000000000000000000a2"
        let api = FakeAPI()
        api.accountsResultByToken = [
            "tokA": .success([CloudflareAccount(id: a1, name: "One")]),
            "tokB": .success([CloudflareAccount(id: a2, name: "Two")]),
        ]
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api)
        _ = try await accounts.addToken("tokA")
        _ = try await accounts.addToken("tokB")
        api.projectsQueueByAccount = [
            a1: [.failure(CloudflareError.tokenInvalid)],
            a2: [.failure(CloudflareError.permissionDenied)],
        ]
        let projects = ProjectStore()
        await PollingEngine(api: api, accounts: accounts, projects: projects).tick()
        #expect(accounts.accounts.first { $0.account.id == a1 }?.state == .tokenInvalid)
        #expect(accounts.accounts.first { $0.account.id == a1 }?.credentialFailure == .tokenInvalid)
        #expect(accounts.accounts.first { $0.account.id == a2 }?.state == .tokenInvalid)
        #expect(accounts.accounts.first { $0.account.id == a2 }?.credentialFailure == .permissionDenied)
    }

    @Test func laterOfflineTickDoesNotRestampFailedAccount() async throws {
        let api = FakeAPI()
        api.accountsResult = .success([
            CloudflareAccount(id: "000000000000000000000000000000a1", name: "One"),
            CloudflareAccount(id: "000000000000000000000000000000a2", name: "Two"),
        ])
        // tick 并发拉两个账号：按账号排队，不依赖全局调用顺序
        api.projectsQueueByAccount = [
            "000000000000000000000000000000a1": [
                .success(sampleProjects(status: .success)),
                .success(sampleProjects(status: .success)),
            ],
            "000000000000000000000000000000a2": [
                .success(sampleProjects(status: .failure)),
                .failure(CloudflareError.offline),
            ],
        ]
        let store = InMemoryTokenStore()
        let accounts = AccountStore(tokenStore: store, api: api)
        _ = try await accounts.addToken("tok")
        let projects = ProjectStore()
        let engine = PollingEngine(api: api, accounts: accounts, projects: projects)

        await engine.tick()
        let firstA = try #require(projects.lastUpdatedByAccount["000000000000000000000000000000a1"])
        let firstB = try #require(projects.lastUpdatedByAccount["000000000000000000000000000000a2"])
        #expect(projects.projectsByAccount["000000000000000000000000000000a2"]?.first?.canonicalDeployment?.id == "d")

        await engine.tick()
        #expect(projects.lastUpdatedByAccount["000000000000000000000000000000a2"] == firstB)
        #expect(projects.lastUpdatedByAccount["000000000000000000000000000000a1"] != firstA)
        #expect(accounts.accounts.first { $0.account.id == "000000000000000000000000000000a2" }?.state == .upToDate)

        let snapshot = WidgetSnapshotProjection.make(
            accounts: accounts.accounts, projects: projects, previous: nil
        )
        #expect(snapshot.accounts.first { $0.id == "000000000000000000000000000000a2" }?.refreshedAt == firstB)
        #expect(snapshot.accounts.first { $0.id == "000000000000000000000000000000a2" }?.projects.first?.status == .failure)
    }


    @Test func runLoopAdaptsIntervalToDeploymentActivity() async throws {
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: "000000000000000000000000000000a1", name: "One")])
        // 第 1 轮：success（面板开 → 10s）；第 2 轮：active（→ 5s）；第 3 轮：success（→ 10s）
        api.projectsQueue = [
            .success(sampleProjects(status: .success)),
            .success(sampleProjects(status: .active)),
            .success(sampleProjects(status: .success)),
        ]
        let store = InMemoryTokenStore()
        let accounts = AccountStore(tokenStore: store, api: api)
        _ = try await accounts.addToken("tok")
        let projects = ProjectStore()

        let logged = IntervalLog()
        let engine = PollingEngine(api: api, accounts: accounts, projects: projects) { duration in
            logged.append(duration)
        }
        engine.start(panelState: { .open })
        // 等到 3 轮 sleep 都被记录后取消；cancel 与第 4 轮存在竞态，只断言前 3 轮档位
        try await logged.waitUntilCount(3, timeout: .seconds(30))
        engine.stop()

        #expect(Array(logged.snapshot().prefix(3)) == [.seconds(10), .seconds(5), .seconds(10)])
    }

    @Test func runLoopSpacesOutLargeAccounts() async throws {
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: "000000000000000000000000000000a1", name: "One")])
        // 130 个项目 = 13 页 / 轮；面板开着但没有选中项目（不发详情请求）
        api.projectsResult = .success((0..<130).map { index in
            PagesProject(
                id: "p\(index)", name: "n\(index)", subdomain: nil, productionBranch: nil, createdOn: nil,
                canonicalDeployment: nil
            )
        })
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api)
        _ = try await accounts.addToken("tok")
        let projects = ProjectStore()

        let logged = IntervalLog()
        let engine = PollingEngine(api: api, accounts: accounts, projects: projects) { duration in
            logged.append(duration)
        }
        engine.start(panelState: { .open })
        try await logged.waitUntilCount(1, timeout: .seconds(30))
        engine.stop()

        // 打开档本来是 10s；13 个请求 / 轮把它拉到 13s
        #expect(logged.snapshot().first == .seconds(13))
    }

    @Test func runLoopWaitsForRetryAfterThenRecovers() async throws {
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: "000000000000000000000000000000a1", name: "One")])
        api.projectsQueue = [
            .failure(CloudflareError.rateLimited(retryAfterSeconds: 120)),
            .success(sampleProjects(status: .success)),
        ]
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api)
        _ = try await accounts.addToken("tok")
        let projects = ProjectStore()

        let logged = IntervalLog()
        let engine = PollingEngine(api: api, accounts: accounts, projects: projects) { duration in
            logged.append(duration)
        }
        engine.start(panelState: { .open })
        try await logged.waitUntilCount(2, timeout: .seconds(30))
        engine.stop()

        // 第 1 轮被限流：等 Retry-After 的 120s（而不是打开档的 10s）；第 2 轮成功：回到 10s
        #expect(Array(logged.snapshot().prefix(2)) == [.seconds(120), .seconds(10)])
    }

    @Test func runLoopWaitsFallbackWhenRateLimitedWithoutRetryAfter() async throws {
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: "000000000000000000000000000000a1", name: "One")])
        api.projectsQueue = [.failure(CloudflareError.rateLimited(retryAfterSeconds: nil))]
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api)
        _ = try await accounts.addToken("tok")
        let projects = ProjectStore()

        let logged = IntervalLog()
        let engine = PollingEngine(api: api, accounts: accounts, projects: projects) { duration in
            logged.append(duration)
        }
        engine.start(panelState: { .open })
        try await logged.waitUntilCount(1, timeout: .seconds(30))
        engine.stop()

        #expect(logged.snapshot().first == .seconds(60))
    }
}

/// 跨 actor 收集 sleep 间隔的并发安全记录器。
final class IntervalLog: Sendable {
    private let lock = NSLock()
    nonisolated(unsafe) private var storage: [Duration] = []
    nonisolated(unsafe) private var continuation: CheckedContinuation<Void, Never>?
    nonisolated(unsafe) private var target = 0

    func append(_ d: Duration) {
        lock.lock()
        storage.append(d)
        let hit = storage.count >= target && target > 0
        let cont = hit ? continuation : nil
        if hit { continuation = nil }
        lock.unlock()
        cont?.resume()
    }

    func waitUntilCount(_ n: Int, timeout: Duration) async throws {
        try await withTimeout(timeout) {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                self.lock.lock()
                if self.storage.count >= n {
                    self.lock.unlock()
                    cont.resume()
                } else {
                    self.target = n
                    self.continuation = cont
                    self.lock.unlock()
                }
            }
        }
    }

    func snapshot() -> [Duration] {
        lock.lock(); defer { lock.unlock() }
        return storage
    }

    private func withTimeout<T: Sendable>(_ duration: Duration, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await body() }
            group.addTask {
                try await Task.sleep(for: duration)
                throw TimeoutError()
            }
            guard let first = try await group.next() else { throw TimeoutError() }
            group.cancelAll()
            return first
        }
    }

    struct TimeoutError: Error {}
}


@MainActor
struct MultiAccountVisibilityTests {
    private func seedTwoAccounts(
        a1Invalid: Bool
    ) async throws -> (AccountStore, ProjectStore, FakeAPI) {
        let api = FakeAPI()
        api.accountsResult = .success([
            CloudflareAccount(id: "000000000000000000000000000000a1", name: "One"),
            CloudflareAccount(id: "000000000000000000000000000000a2", name: "Two"),
        ])
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api)
        _ = try await accounts.addToken("tok")
        if a1Invalid { accounts.markInvalid(accountID: "000000000000000000000000000000a1", failure: .tokenInvalid) }
        let projects = ProjectStore()
        return (accounts, projects, api)
    }

    @Test func mixedInvalidDoesNotBlockValidToken() async throws {
        let (accounts, _, _) = try await seedTwoAccounts(a1Invalid: true)
        #expect(accounts.hasAnyToken)
        #expect(accounts.hasValidToken)
        #expect(!accounts.allAccountsInvalid)
    }

    @Test func allInvalidBlocksUntilReentry() async throws {
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: "000000000000000000000000000000a1", name: "One")])
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api)
        _ = try await accounts.addToken("tok")
        accounts.markInvalid(accountID: "000000000000000000000000000000a1", failure: .tokenInvalid)
        #expect(accounts.hasAnyToken)
        #expect(!accounts.hasValidToken)
        #expect(accounts.allAccountsInvalid)
    }

    @Test func filterHidesOtherAccountButDotStaysGlobalWorst() {
        let projects = ProjectStore()
        projects.replace(accountID: "000000000000000000000000000000a1", projects: [sampleProject(id: "p1", name: "fail", status: .failure)])
        projects.replace(accountID: "000000000000000000000000000000a2", projects: [sampleProject(id: "p2", name: "ok", status: .success)])

        let filter = AccountFilter.account("000000000000000000000000000000a2")
        let visibleNames = ["000000000000000000000000000000a1", "000000000000000000000000000000a2"].filter { filter.includes($0) }
        #expect(visibleNames == ["000000000000000000000000000000a2"])
        #expect(projects.worstStatus == .red)
        #expect(filter.includes("000000000000000000000000000000a2"))
        #expect(!filter.includes("000000000000000000000000000000a1"))
    }

    @Test func tickClearsStaleProjectsOnInvalidSoDotDropsThem() async throws {
        let (accounts, projects, api) = try await seedTwoAccounts(a1Invalid: false)
        projects.replace(accountID: "000000000000000000000000000000a1", projects: [sampleProject(id: "old", name: "stale-green", status: .success)])
        api.projectsQueueByAccount = [
            "000000000000000000000000000000a1": [.failure(CloudflareError.tokenInvalid)],
            "000000000000000000000000000000a2": [.success([sampleProject(id: "p2", name: "ok", status: .failure)])],
        ]
        await PollingEngine(api: api, accounts: accounts, projects: projects).tick()
        #expect(accounts.accounts.first { $0.account.id == "000000000000000000000000000000a1" }?.state == .tokenInvalid)
        #expect(projects.projectsByAccount["000000000000000000000000000000a1"] == nil)
        #expect(projects.worstStatus == .red)
        #expect(projects.lastError == nil)
    }

    @Test func tickMixedInvalidClearsGlobalLastError() async throws {
        let (accounts, projects, api) = try await seedTwoAccounts(a1Invalid: false)
        api.projectsQueueByAccount = [
            "000000000000000000000000000000a1": [.failure(CloudflareError.tokenInvalid)],
            "000000000000000000000000000000a2": [.success([sampleProject(id: "p2", name: "ok", status: .success)])],
        ]
        await PollingEngine(api: api, accounts: accounts, projects: projects).tick()
        #expect(accounts.accounts.first { $0.account.id == "000000000000000000000000000000a1" }?.state == .tokenInvalid)
        #expect(projects.projectsByAccount["000000000000000000000000000000a2"]?.count == 1)
        #expect(projects.lastError == nil)
        #expect(accounts.hasValidToken)
    }

    @Test func tickMixedInvalidSuccessFirstStillClearsLastError() async throws {
        let (accounts, projects, api) = try await seedTwoAccounts(a1Invalid: false)
        api.projectsQueueByAccount = [
            "000000000000000000000000000000a1": [.success([sampleProject(id: "p1", name: "ok", status: .success)])],
            "000000000000000000000000000000a2": [.failure(CloudflareError.tokenInvalid)],
        ]
        await PollingEngine(api: api, accounts: accounts, projects: projects).tick()
        #expect(accounts.accounts.first { $0.account.id == "000000000000000000000000000000a2" }?.state == .tokenInvalid)
        #expect(projects.projectsByAccount["000000000000000000000000000000a1"]?.count == 1)
        #expect(projects.projectsByAccount["000000000000000000000000000000a2"] == nil)
        #expect(projects.lastError == nil)
        #expect(projects.worstStatus == .green)
    }

    @Test func tickInvalidPlusOfflineDoesNotClaimAllTokensDead() async throws {
        let (accounts, projects, api) = try await seedTwoAccounts(a1Invalid: false)
        api.projectsQueueByAccount = [
            "000000000000000000000000000000a1": [.failure(CloudflareError.tokenInvalid)],
            "000000000000000000000000000000a2": [.failure(CloudflareError.offline)],
        ]
        await PollingEngine(api: api, accounts: accounts, projects: projects).tick()
        #expect(accounts.accounts.first { $0.account.id == "000000000000000000000000000000a1" }?.state == .tokenInvalid)
        #expect(accounts.accounts.first { $0.account.id == "000000000000000000000000000000a2" }?.state == .upToDate)
        #expect(!accounts.allAccountsInvalid)
        #expect(accounts.hasValidToken)
        #expect(projects.lastError == .offline)
    }

    @Test func tickAllInvalidKeepsGlobalLastError() async throws {
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: "000000000000000000000000000000a1", name: "One")])
        api.projectsQueue = [.failure(CloudflareError.tokenInvalid)]
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api)
        _ = try await accounts.addToken("tok")
        let projects = ProjectStore()
        await PollingEngine(api: api, accounts: accounts, projects: projects).tick()
        #expect(accounts.allAccountsInvalid)
        #expect(projects.lastError == .tokenInvalid)
    }

    private func sampleProject(id: String, name: String, status: StageStatus) -> PagesProject {
        PagesProject(
            id: id, name: name, subdomain: nil, productionBranch: nil, createdOn: nil,
            canonicalDeployment: Deployment(
                id: "d-\(id)", environment: "production", url: nil, aliases: nil,
                latestStage: Stage(name: "deploy", status: status, startedOn: nil, endedOn: nil),
                stages: nil, deploymentTrigger: nil, createdOn: nil, modifiedOn: nil, isSkipped: nil
            )
        )
    }
}
