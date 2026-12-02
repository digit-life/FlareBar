import Testing
@testable import FlareCore

/// AccountStore.CredentialAttempt：替换 / 撤销 / 重录（含相同 token）后旧快照不可提交。
@MainActor
struct CredentialAttemptTests {
    private let a1 = "000000000000000000000000000000a1"

    private func makeAccounts(token: String = "tok") async throws -> AccountStore {
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: a1, name: "One")])
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api)
        _ = try await accounts.addToken(token)
        return accounts
    }

    @Test func attemptNilWhenMissingOrInvalid() async throws {
        let accounts = try await makeAccounts()
        #expect(accounts.attempt(for: "0000000000000000000000000000gone") == nil)
        accounts.markInvalid(accountID: a1, failure: .tokenInvalid)
        #expect(accounts.attempt(for: a1) == nil)
        accounts.revoke(accountID: a1)
        #expect(accounts.attempt(for: a1) == nil)
    }

    @Test func currentAttemptSettlesCredentialFailure() async throws {
        let accounts = try await makeAccounts()
        let attempt = try #require(accounts.attempt(for: a1))
        #expect(accounts.isCurrent(attempt))
        #expect(accounts.settle(attempt, failure: .permissionDenied))
        #expect(accounts.accounts[0].state == .tokenInvalid)
        #expect(accounts.accounts[0].credentialFailure == .permissionDenied)
    }

    @Test func replacedTokenDoesNotSettleOldAttempt() async throws {
        let accounts = try await makeAccounts(token: "old")
        let stale = try #require(accounts.attempt(for: a1))
        _ = try await accounts.addToken("new")
        #expect(!accounts.isCurrent(stale))
        #expect(!accounts.settle(stale, failure: .tokenInvalid))
        #expect(accounts.accounts[0].state == .upToDate)
        #expect(accounts.attempt(for: a1)?.token == "new")
    }

    @Test func reenteredSameTokenDoesNotSettleOldAttempt() async throws {
        let accounts = try await makeAccounts()
        let stale = try #require(accounts.attempt(for: a1))
        _ = try await accounts.addToken("tok")
        #expect(stale.token == "tok")
        #expect(!accounts.isCurrent(stale))
        #expect(!accounts.settle(stale, failure: .tokenInvalid))
        #expect(accounts.accounts[0].state == .upToDate)
        let fresh = try #require(accounts.attempt(for: a1))
        #expect(accounts.isCurrent(fresh))
        #expect(fresh.token == "tok")
    }

    @Test func revokeDropsAttempt() async throws {
        let accounts = try await makeAccounts()
        let stale = try #require(accounts.attempt(for: a1))
        accounts.revoke(accountID: a1)
        #expect(!accounts.isCurrent(stale))
        #expect(!accounts.settle(stale, failure: .tokenInvalid))
        #expect(accounts.accounts.isEmpty)
    }

    @Test func revokeThenReenterSameTokenKeepsOldAttemptStale() async throws {
        let accounts = try await makeAccounts()
        let stale = try #require(accounts.attempt(for: a1))
        accounts.revoke(accountID: a1)
        _ = try await accounts.addToken("tok")
        #expect(!accounts.isCurrent(stale))
        #expect(!accounts.settle(stale, failure: .tokenInvalid))
        #expect(accounts.accounts[0].state == .upToDate)
    }

    @Test func revokeAllThenReenterSameTokenKeepsOldAttemptStale() async throws {
        let accounts = try await makeAccounts()
        let stale = try #require(accounts.attempt(for: a1))
        accounts.revokeAll()
        _ = try await accounts.addToken("tok")
        #expect(!accounts.isCurrent(stale))
    }

    @Test func restoreDoesNotBumpGenerationSoPrefetchMatches() async throws {
        let store = InMemoryTokenStore()
        try store.save(token: "tok", accountID: a1)
        let api = FakeAPI()
        api.accountsResultByToken["tok"] = .success([CloudflareAccount(id: a1, name: "One")])
        let accounts = AccountStore(tokenStore: store, api: api)
        let prefetch = CredentialAttempt(accountID: a1, token: "tok", generation: 0)
        await accounts.restore()
        let live = try #require(accounts.attempt(for: a1))
        #expect(live == prefetch)
        #expect(accounts.isCurrent(prefetch))
    }

    @Test func addTokenAfterRestoreInvalidatesPrefetchSnapshot() async throws {
        let store = InMemoryTokenStore()
        try store.save(token: "tok", accountID: a1)
        let api = FakeAPI()
        api.accountsResultByToken["tok"] = .success([CloudflareAccount(id: a1, name: "One")])
        let accounts = AccountStore(tokenStore: store, api: api)
        let prefetch = CredentialAttempt(accountID: a1, token: "tok", generation: 0)
        await accounts.restore()
        #expect(accounts.isCurrent(prefetch))
        _ = try await accounts.addToken("tok")
        #expect(!accounts.isCurrent(prefetch))
    }

    @Test func revokeAllDropsAttempt() async throws {
        let accounts = try await makeAccounts()
        let stale = try #require(accounts.attempt(for: a1))
        accounts.revokeAll()
        #expect(!accounts.isCurrent(stale))
        #expect(!accounts.settle(stale, failure: .tokenInvalid))
        #expect(accounts.attempt(for: a1) == nil)
    }

    @Test func settleDoesNotCrossAccounts() async throws {
        let a2 = "000000000000000000000000000000a2"
        let api = FakeAPI()
        api.accountsResult = .success([
            CloudflareAccount(id: a1, name: "One"),
            CloudflareAccount(id: a2, name: "Two"),
        ])
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api)
        _ = try await accounts.addToken("tok")
        let first = try #require(accounts.attempt(for: a1))
        let second = try #require(accounts.attempt(for: a2))
        #expect(accounts.settle(first, failure: .tokenInvalid))
        #expect(accounts.accounts.first { $0.account.id == a1 }?.state == .tokenInvalid)
        #expect(accounts.accounts.first { $0.account.id == a2 }?.state == .upToDate)
        #expect(accounts.isCurrent(second))
        #expect(accounts.attempt(for: a2)?.token == "tok")
    }
}
