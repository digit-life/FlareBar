import Foundation
import Testing
@testable import FlareCore

/// 启动恢复窗口：`/accounts` 校验返回之前，已配置的用户不能被当成「尚未录入 token」。
@MainActor
struct RestoreWindowTests {
    private let a1 = "000000000000000000000000000000a1"

    /// 有上界的等待：闸门到不了就失败，而不是把整个测试进程挂住。
    private func waitUntilGated(_ api: GatedRestoreAPI) async throws {
        for _ in 0..<200 where !api.isGated {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(api.isGated)
    }

    private func snapshot(_ accounts: AccountStore) -> TokenOnboardingSnapshot {
        TokenOnboarding.snapshot(
            accounts: accounts, projects: ProjectStore(), admission: nil, selectedAccountID: nil
        )
    }

    @Test func freshInstallIsBlockedOnceRestoreFinishes() async {
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: FakeAPI())
        accounts.beginRestore()
        #expect(accounts.isRestoring)
        #expect(!accounts.credentialsBlocked)
        #expect(snapshot(accounts).menuFormGuidance == nil)
        #expect(snapshot(accounts).restoringNotice == TokenOnboarding.restoringGuidance)

        await accounts.restore(credentials: [])

        #expect(!accounts.isRestoring)
        #expect(accounts.credentialsBlocked)
        #expect(snapshot(accounts).menuFormGuidance == TokenOnboarding.emptyTokenGuidance)
        #expect(snapshot(accounts).restoringNotice == nil)
    }

    @Test func configuredUserIsNotToldToEnterATokenWhileRestoreIsInFlight() async throws {
        let api = GatedRestoreAPI(gatedToken: "tok-stored")
        api.gatedResult = [CloudflareAccount(id: a1, name: "Stored")]
        let store = InMemoryTokenStore()
        try store.save(token: "tok-stored", accountID: a1)
        let accounts = AccountStore(tokenStore: store, api: api)

        let restoreTask = Task { await accounts.restore() }
        try await waitUntilGated(api)

        // /accounts 还没返回：既不显示「尚未录入」，菜单栏也不是凭据阻断的灰态
        #expect(accounts.isRestoring)
        #expect(!accounts.credentialsBlocked)
        #expect(snapshot(accounts).menuFormGuidance == nil)
        #expect(snapshot(accounts).restoringNotice == TokenOnboarding.restoringGuidance)
        #expect(AppHealth.status(accounts: accounts, projects: ProjectStore()) != .blocked)

        api.releaseGate()
        await restoreTask.value

        #expect(!accounts.isRestoring)
        #expect(accounts.accounts.map(\.account.id) == [a1])
        #expect(!accounts.credentialsBlocked)
        #expect(snapshot(accounts).restoringNotice == nil)
    }

    @Test func engineStartMarksRestoringBeforeCredentialsAreRead() async throws {
        let api = GatedRestoreAPI(gatedToken: "tok-stored")
        api.gatedResult = [CloudflareAccount(id: a1, name: "Stored")]
        let store = InMemoryTokenStore()
        try store.save(token: "tok-stored", accountID: a1)
        let accounts = AccountStore(tokenStore: store, api: api)
        let engine = PollingEngine(api: api, accounts: accounts, projects: ProjectStore())

        engine.start(panelState: { .closed })
        // start() 是同步的：返回时就已经处于恢复窗口，不依赖后台凭据读取的时序
        #expect(accounts.isRestoring)
        #expect(!accounts.credentialsBlocked)

        try await waitUntilGated(api)
        api.releaseGate()
        await engine.waitUntilRestored()
        engine.stop()

        #expect(!accounts.isRestoring)
        #expect(accounts.hasAnyToken)
    }
}
