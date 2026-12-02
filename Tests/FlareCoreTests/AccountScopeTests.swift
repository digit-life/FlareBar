import Testing
import Foundation
@testable import FlareCore

@MainActor
struct AccountScopeTests {
    private let a1 = "000000000000000000000000000000a1"
    private let a2 = "000000000000000000000000000000a2"

    // MARK: AccountFilter（原 Phase3Polish / AccountFilterTests）

    @Test func allIncludesEveryAccount() {
        #expect(AccountFilter.all.includes(a1))
        #expect(AccountFilter.all.includes(a2))
    }

    @Test func accountFilterIsExclusive() {
        let filter = AccountFilter.account(a1)
        #expect(filter.includes(a1))
        #expect(!filter.includes(a2))
    }

    @Test func resolvedFallsBackWhenAccountMissing() {
        #expect(AccountFilter.account("gone").resolved(against: [a1, a2]) == .all)
        #expect(AccountFilter.account(a1).resolved(against: [a1, a2]) == .account(a1))
        #expect(AccountFilter.all.resolved(against: [a1]) == .all)
    }

    // MARK: AccountScope 查询

    @Test func visibleFollowsFilterIncludingInvalid() async throws {
        let accounts = try await seedTwoAccounts(a1Invalid: true)
        let scope = AccountScope(store: accounts)
        #expect(scope.visible(filter: .all).map(\.account.id) == [a1, a2])
        #expect(scope.visible(filter: .account(a1)).map(\.account.id) == [a1])
        #expect(scope.visible(filter: .account(a2)).map(\.account.id) == [a2])
        #expect(scope.visible(filter: .account("gone")).isEmpty)
    }

    @Test func usableOmitsInvalidAndMatchesStore() async throws {
        let accounts = try await seedTwoAccounts(a1Invalid: true)
        let scope = AccountScope(store: accounts)
        #expect(scope.usable.map(\.account.id) == [a2])
        #expect(scope.usable.map(\.account.id) == accounts.usableAccounts.map(\.account.id))
        accounts.markInvalid(accountID: a2, failure: .tokenInvalid)
        #expect(scope.usable.isEmpty)
        #expect(!accounts.hasValidToken)
    }

    @Test func defaultForCreatePrefersFilteredUsableThenFirstUsable() async throws {
        let accounts = try await seedTwoAccounts(a1Invalid: false)
        let scope = AccountScope(store: accounts)
        #expect(scope.defaultForCreate(filter: .all)?.account.id == a1)
        #expect(scope.defaultForCreate(filter: .account(a2))?.account.id == a2)
        accounts.markInvalid(accountID: a2, failure: .tokenInvalid)
        #expect(scope.defaultForCreate(filter: .account(a2))?.account.id == a1)
        accounts.markInvalid(accountID: a1, failure: .tokenInvalid)
        #expect(scope.defaultForCreate(filter: .all) == nil)
    }

    @Test func resolvedFilterUsesLedgerIDs() async throws {
        let accounts = try await seedTwoAccounts(a1Invalid: false)
        let scope = AccountScope(store: accounts)
        #expect(scope.resolvedFilter(.all) == .all)
        #expect(scope.resolvedFilter(.account(a1)) == .account(a1))
        #expect(scope.resolvedFilter(.account("gone")) == .all)
        accounts.revoke(accountID: a1)
        #expect(scope.resolvedFilter(.account(a1)) == .all)
        #expect(scope.resolvedFilter(.account(a2)) == .account(a2))
    }

    // MARK: revoke / restore 回落 filter

    @Test func revokeFallsBackFilterWhenSelectedAccountGone() async throws {
        let accounts = try await seedTwoAccounts(a1Invalid: false)
        let prefs = PreferencesController(store: InMemoryPreferenceStore(
            AppPreferences(selectedAccountID: a1)
        ))
        let scope = AccountScope(
            store: accounts,
            readFilter: { prefs.current.filter },
            writeFilter: { filter in
                prefs.update { $0.filter = filter }
            }
        )
        #expect(prefs.current.filter == .account(a1))
        accounts.revoke(accountID: a2)
        #expect(prefs.current.filter == .account(a1))
        accounts.revoke(accountID: a1)
        #expect(prefs.current.filter == .all)
        #expect(scope.resolvedFilter(.account(a1)) == .all)
    }

    @Test func restoreFallsBackFilterWhenPersistedAccountMissing() async throws {
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: a2, name: "Two")])
        let tokenStore = InMemoryTokenStore()
        try tokenStore.save(token: "tok", accountID: a2)
        let accounts = AccountStore(tokenStore: tokenStore, api: api)
        let prefs = PreferencesController(store: InMemoryPreferenceStore(
            AppPreferences(selectedAccountID: a1)
        ))
        let scope = AccountScope(
            store: accounts,
            readFilter: { prefs.current.filter },
            writeFilter: { filter in
                prefs.update { $0.filter = filter }
            }
        )
        #expect(prefs.current.filter == .account(a1))
        await accounts.restore()
        #expect(accounts.accounts.map(\.account.id) == [a2])
        #expect(prefs.current.filter == .all)
        #expect(scope.resolvedFilter(.account(a1)) == .all)
    }

    @Test func emptyRestoreStillFallsBackFilter() async {
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: FakeAPI())
        let prefs = PreferencesController(store: InMemoryPreferenceStore(
            AppPreferences(selectedAccountID: a1)
        ))
        let scope = AccountScope(
            store: accounts,
            readFilter: { prefs.current.filter },
            writeFilter: { filter in
                prefs.update { $0.filter = filter }
            }
        )
        await accounts.restore()
        #expect(accounts.accounts.isEmpty)
        #expect(prefs.current.filter == .all)
        #expect(scope.resolvedFilter(.account(a1)) == .all)
    }

    private func seedTwoAccounts(a1Invalid: Bool) async throws -> AccountStore {
        let api = FakeAPI()
        api.accountsResult = .success([
            CloudflareAccount(id: a1, name: "One"),
            CloudflareAccount(id: a2, name: "Two"),
        ])
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api)
        _ = try await accounts.addToken("tok")
        if a1Invalid { accounts.markInvalid(accountID: a1, failure: .tokenInvalid) }
        return accounts
    }
}
