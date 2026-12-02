import Testing
import Foundation
import Security
@testable import FlareCore

/// 内存版 Keychain：按 (kSecClass, kSecAttrService, kSecAttrAccount) 匹配条目，记录每次 SecItem 调用，
/// 用来断言「什么时候真正触达了 Keychain」。只有 kSecReturnData 为 true 才返回 Data，与真实语义一致。
final class FakeSecItems: SecItemClient, @unchecked Sendable {
    enum Call: Equatable { case add(String), update(String), copy(String), delete(String) }

    private struct Key: Hashable { let service: String; let account: String }

    private let lock = NSLock()
    private var items: [Key: Data] = [:]
    private var log: [Call] = []
    var addStatus: OSStatus?
    var updateStatus: OSStatus?
    var copyStatus: OSStatus?
    var deleteStatus: OSStatus?
    /// 批量查询专用错误（模拟个别条目 ACL 需交互拖垮整批 kSecMatchLimitAll）。
    var bulkCopyStatus: OSStatus?
    /// 单条查询按 account 的错误（模拟个别条目 ACL 拒绝）。
    private var perAccountCopyErrors: [String: OSStatus] = [:]
    /// 模拟 SecItemCopyMatching 成功却返回非 Data 结果。
    var copyReturnsNonData = false

    /// 模拟外部删除（钥匙串访问.app）：直接移除条目，不走 store.delete。
    func itemsRemove(_ accountID: String, service: String) {
        lock.withLock { items[Key(service: service, account: accountID)] = nil }
    }

    func setPerAccountCopyError(_ accountID: String, status: OSStatus) {
        lock.withLock { perAccountCopyErrors[accountID] = status }
    }

    var calls: [Call] { lock.withLock { log } }
    var copyCount: Int { calls.filter { if case .copy = $0 { true } else { false } }.count }

    func seed(_ token: String, accountID: String, service: String = "test.service") {
        lock.withLock { items[Key(service: service, account: accountID)] = Data(token.utf8) }
    }

    func stored(_ accountID: String, service: String = "test.service") -> String? {
        lock.withLock { items[Key(service: service, account: accountID)].map { String(decoding: $0, as: UTF8.self) } }
    }

    /// 缺 class/service/account 任一即不是合法的单条查询：返回 nil 让调用方得到 errSecParam。
    private func key(_ query: [String: Any]) -> Key? {
        guard (query[kSecClass as String] as? String) == (kSecClassGenericPassword as String),
              let service = query[kSecAttrService as String] as? String,
              let account = query[kSecAttrAccount as String] as? String else { return nil }
        return Key(service: service, account: account)
    }

    private func record(_ make: (String) -> Call, _ query: [String: Any]) {
        log.append(make(query[kSecAttrAccount as String] as? String ?? "<all>"))
    }

    func add(_ attributes: [String: Any]) -> OSStatus {
        lock.withLock {
            record(Call.add, attributes)
            if let addStatus { return addStatus }
            guard let key = key(attributes) else { return errSecParam }
            if items[key] != nil { return errSecDuplicateItem }
            items[key] = attributes[kSecValueData as String] as? Data
            return errSecSuccess
        }
    }

    func update(_ query: [String: Any], _ attributes: [String: Any]) -> OSStatus {
        lock.withLock {
            record(Call.update, query)
            if let updateStatus { return updateStatus }
            guard let key = key(query) else { return errSecParam }
            guard items[key] != nil else { return errSecItemNotFound }
            items[key] = attributes[kSecValueData as String] as? Data
            return errSecSuccess
        }
    }

    func copyMatching(_ query: [String: Any]) -> (OSStatus, CFTypeRef?) {
        lock.withLock {
            record(Call.copy, query)
            if let copyStatus { return (copyStatus, nil) }
            // 批量查询（kSecMatchLimitAll，无 account）：返回该 service 全部条目的属性 + 数据
            if (query[kSecMatchLimit as String] as? String) == (kSecMatchLimitAll as String) {
                if let bulkCopyStatus { return (bulkCopyStatus, nil) }
                guard let service = query[kSecAttrService as String] as? String else { return (errSecParam, nil) }
                let matches = items
                    .filter { $0.key.service == service }
                    .sorted { $0.key.account < $1.key.account }
                    .map { key, data in
                        [kSecAttrAccount as String: key.account, kSecValueData as String: data]
                    }
                return matches.isEmpty ? (errSecItemNotFound, nil) : (errSecSuccess, matches as CFArray)
            }
            guard let key = key(query) else { return (errSecParam, nil) }
            if let perAccount = perAccountCopyErrors[key.account] { return (perAccount, nil) }
            guard let data = items[key] else { return (errSecItemNotFound, nil) }
            if copyReturnsNonData { return (errSecSuccess, "not data" as CFString) }
            guard (query[kSecReturnData as String] as? Bool) == true else { return (errSecSuccess, nil) }
            return (errSecSuccess, data as CFData)
        }
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        lock.withLock {
            record(Call.delete, query)
            if let deleteStatus { return deleteStatus }
            guard let key = key(query) else { return errSecParam }
            return items.removeValue(forKey: key) == nil ? errSecItemNotFound : errSecSuccess
        }
    }
}

struct KeychainTokenStoreTests {
    private let a1 = "000000000000000000000000000000a1"
    private let b2 = "000000000000000000000000000000b2"

    /// 每个用例独立 UserDefaults 套件，结束时清掉。
    private func withStore(
        secItems: FakeSecItems = FakeSecItems(),
        _ body: (KeychainTokenStore, FakeSecItems, UserDefaults) throws -> Void
    ) throws {
        let suite = "flarebar.tests.keychain.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = KeychainTokenStore(service: "test.service", defaults: defaults, secItems: secItems)
        try body(store, secItems, defaults)
    }

    @Test func freshInstallNeverTouchesKeychain() throws {
        try withStore { (store, keychain, _) throws in
            #expect(try store.allAccountIDs() == [])
            #expect(try store.token(for: a1) == nil)
            #expect(keychain.calls.isEmpty)
        }
    }

    @Test func legacyUnindexedEntryIsNotQueriedOrRestored() throws {
        // 升级前写入的条目不在索引里：按设计不读取，需用户重新录入
        let keychain = FakeSecItems()
        keychain.seed("legacy", accountID: a1)
        try withStore(secItems: keychain) { (store, keychain, _) throws in
            #expect(try store.allAccountIDs() == [])
            #expect(try store.token(for: a1) == nil)
            #expect(keychain.calls.isEmpty)
        }
    }

    @Test func reenteringTokenOverwritesLegacyEntryAndIndexesIt() throws {
        let keychain = FakeSecItems()
        keychain.seed("legacy", accountID: a1)
        try withStore(secItems: keychain) { store, keychain, _ in
            try store.save(token: "fresh", accountID: a1)
            #expect(keychain.calls == [.add(a1), .update(a1)])
            #expect(keychain.stored(a1) == "fresh")
            #expect(try store.allAccountIDs() == [a1])
        }
    }

    @Test func listingAccountsReadsIndexNotKeychain() throws {
        try withStore { store, keychain, _ in
            try store.save(token: "t1", accountID: b2)
            try store.save(token: "t2", accountID: a1)
            #expect(try store.allAccountIDs() == [a1, b2])
            #expect(keychain.copyCount == 0)
        }
    }

    @Test func tokenReadsKeychainOnlyForIndexedAccount() throws {
        try withStore { store, keychain, _ in
            try store.save(token: "tok", accountID: a1)
            #expect(try store.token(for: a1) == "tok")
            #expect(try store.token(for: b2) == nil)
            #expect(keychain.calls == [.add(a1), .copy(a1)])
        }
    }

    @Test func indexSurvivesNewStoreInstance() throws {
        // 模拟重启：同一 UserDefaults 套件的新实例能恢复账号
        let suite = "flarebar.tests.keychain.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let keychain = FakeSecItems()
        try KeychainTokenStore(service: "s", defaults: defaults, secItems: keychain).save(token: "tok", accountID: a1)

        let relaunched = KeychainTokenStore(service: "s", defaults: defaults, secItems: keychain)
        #expect(try relaunched.allAccountIDs() == [a1])
        #expect(try relaunched.token(for: a1) == "tok")
    }

    @Test func failedAddDoesNotIndex() throws {
        let keychain = FakeSecItems()
        keychain.addStatus = errSecInteractionNotAllowed
        try withStore(secItems: keychain) { (store, _, _) throws in
            #expect(throws: KeychainError.self) { try store.save(token: "tok", accountID: a1) }
            #expect(try store.allAccountIDs() == [])
        }
    }

    @Test func failedUpdateDoesNotIndex() throws {
        let keychain = FakeSecItems()
        keychain.seed("old", accountID: a1)
        keychain.updateStatus = errSecAuthFailed
        try withStore(secItems: keychain) { (store, _, _) throws in
            #expect(throws: KeychainError.self) { try store.save(token: "new", accountID: a1) }
            #expect(try store.allAccountIDs() == [])
        }
    }

    @Test func deletingLastAccountStopsAllKeychainReads() throws {
        try withStore { store, keychain, _ in
            try store.save(token: "t", accountID: a1)
            try store.save(token: "t", accountID: b2)
            try store.delete(accountID: a1)
            #expect(try store.allAccountIDs() == [b2])
            try store.delete(accountID: b2)

            let before = keychain.calls.count
            #expect(try store.allAccountIDs() == [])
            #expect(try store.token(for: a1) == nil)
            #expect(try store.token(for: b2) == nil)
            #expect(keychain.calls.count == before)
        }
    }

    @Test func deletingAlreadyMissingEntryStillUnindexes() throws {
        let keychain = FakeSecItems()
        try withStore(secItems: keychain) { store, keychain, _ in
            try store.save(token: "t", accountID: a1)
            keychain.deleteStatus = errSecItemNotFound
            try store.delete(accountID: a1)
            #expect(try store.allAccountIDs() == [])
        }
    }

    @Test func failedDeleteKeepsIndexForRetry() throws {
        try withStore { store, keychain, _ in
            try store.save(token: "t", accountID: a1)
            keychain.deleteStatus = errSecInteractionNotAllowed
            #expect(throws: KeychainError.self) { try store.delete(accountID: a1) }
            #expect(try store.allAccountIDs() == [a1])
        }
    }

    @Test func externallyDeletedEntryIsPrunedAfterOneRead() throws {
        try withStore { store, keychain, _ in
            try store.save(token: "t", accountID: a1)
            keychain.copyStatus = errSecItemNotFound
            #expect(try store.token(for: a1) == nil)
            #expect(try store.allAccountIDs() == [])
            let before = keychain.copyCount
            #expect(try store.token(for: a1) == nil)
            #expect(keychain.copyCount == before)
        }
    }

    @Test func transientReadErrorThrowsAndKeepsIndex() throws {
        try withStore { store, keychain, _ in
            try store.save(token: "t", accountID: a1)
            keychain.copyStatus = errSecInteractionNotAllowed
            let error = #expect(throws: KeychainError.self) { _ = try store.token(for: a1) }
            #expect(error?.osstatus == errSecInteractionNotAllowed)
            #expect(try store.allAccountIDs() == [a1])
        }
    }

    @MainActor
    @Test func restoreOnFreshInstallMakesNoKeychainOrNetworkCalls() async throws {
        let suite = "flarebar.tests.keychain.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let keychain = FakeSecItems()
        let api = FakeAPI()
        api.accountsResult = .failure(CloudflareError.offline)
        let accounts = AccountStore(
            tokenStore: KeychainTokenStore(service: "s", defaults: defaults, secItems: keychain),
            api: api
        )
        await accounts.restore()
        #expect(accounts.accounts.isEmpty)
        #expect(keychain.calls.isEmpty)
        #expect(!accounts.hasAnyToken)
    }

    @MainActor
    @Test func revokeAllThenRestoreMakesNoKeychainCalls() async throws {
        let suite = "flarebar.tests.keychain.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let keychain = FakeSecItems()
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: a1, name: "One")])
        let store = KeychainTokenStore(service: "s", defaults: defaults, secItems: keychain)
        let accounts = AccountStore(tokenStore: store, api: api)
        _ = try await accounts.addToken("tok")
        accounts.revokeAll()

        let before = keychain.calls.count
        let relaunched = AccountStore(
            tokenStore: KeychainTokenStore(service: "s", defaults: defaults, secItems: keychain),
            api: api
        )
        await relaunched.restore()
        #expect(relaunched.accounts.isEmpty)
        #expect(keychain.calls.count == before)
    }

    @Test func entriesAreScopedByService() throws {
        let suiteOne = "flarebar.tests.keychain.\(UUID().uuidString)"
        let suiteTwo = "flarebar.tests.keychain.\(UUID().uuidString)"
        let defaultsOne = UserDefaults(suiteName: suiteOne)!
        let defaultsTwo = UserDefaults(suiteName: suiteTwo)!
        defer {
            defaultsOne.removePersistentDomain(forName: suiteOne)
            defaultsTwo.removePersistentDomain(forName: suiteTwo)
        }
        let keychain = FakeSecItems()
        let one = KeychainTokenStore(service: "one", defaults: defaultsOne, secItems: keychain)
        let two = KeychainTokenStore(service: "two", defaults: defaultsTwo, secItems: keychain)
        try one.save(token: "t-one", accountID: a1)
        try two.save(token: "t-two", accountID: a1)
        #expect(try one.token(for: a1) == "t-one")
        #expect(try two.token(for: a1) == "t-two")
        #expect(try one.allAccountIDs() == [a1])
        #expect(try two.allAccountIDs() == [a1])
        #expect(keychain.stored(a1, service: "one") == "t-one")
        #expect(keychain.stored(a1, service: "two") == "t-two")

        try two.delete(accountID: a1)
        #expect(try one.token(for: a1) == "t-one")
        #expect(try two.token(for: a1) == nil)
        #expect(try one.allAccountIDs() == [a1])
        #expect(try two.allAccountIDs() == [])
        #expect(keychain.stored(a1, service: "one") == "t-one")
        #expect(keychain.stored(a1, service: "two") == nil)
    }

    @Test func nonDataReadResultThrowsAndKeepsIndex() throws {
        try withStore { store, keychain, _ in
            try store.save(token: "t", accountID: a1)
            keychain.copyReturnsNonData = true
            let error = #expect(throws: KeychainError.self) { _ = try store.token(for: a1) }
            #expect(error?.osstatus == errSecItemNotFound)
            #expect(try store.allAccountIDs() == [a1])
        }
    }

    // MARK: 批量读（启动路径一次 XPC 取回全部凭据）

    /// 恢复不变量（review P1-2 守护）：批量查询按 service 取回全部条目，
    /// 但只有索引内的 id 才能恢复——索引外条目（旧版遗留等）绝不出现在结果里，索引也不被它扩大。
    @Test func bulkReadDoesNotRestoreUnindexedEntries() throws {
        let keychain = FakeSecItems()
        keychain.seed("legacy", accountID: "000000000000000000000000000000c3")
        try withStore(secItems: keychain) { store, keychain, _ in
            try store.save(token: "tok", accountID: a1)
            let credentials = try store.allCredentials()
            #expect(credentials.map(\.id) == [a1])
            #expect(credentials.map(\.token) == ["tok"])
            #expect(try store.allAccountIDs() == [a1]) // 索引外条目不进索引
        }
    }

    @Test func bulkReadReturnsAllIndexedSortedWithSingleKeychainCall() throws {
        try withStore { store, keychain, _ in
            try store.save(token: "t1", accountID: b2)
            try store.save(token: "t2", accountID: a1)
            let before = keychain.copyCount
            let credentials = try store.allCredentials()
            #expect(credentials.map(\.id) == [a1, b2])
            #expect(credentials.map(\.token) == ["t2", "t1"])
            #expect(keychain.copyCount == before + 1) // 1 次 XPC，不是逐条 2 次
        }
    }

    @Test func bulkReadOnEmptyIndexDoesNotTouchKeychain() throws {
        try withStore { store, keychain, _ in
            let credentials = try store.allCredentials()
            #expect(credentials.isEmpty)
            #expect(keychain.calls.isEmpty)
        }
    }

    @Test func bulkReadPrunesExternallyDeletedEntries() throws {
        try withStore { store, keychain, _ in
            try store.save(token: "t", accountID: a1)
            try store.save(token: "t", accountID: b2)
            keychain.itemsRemove(a1, service: "test.service")
            #expect(try store.allCredentials().map(\.id) == [b2])
            #expect(try store.allAccountIDs() == [b2]) // 索引已同步
            #expect(try store.allCredentials().map(\.id) == [b2]) // 再次读取稳定，不再改变索引
        }
    }

    @Test func bulkReadWhenKeychainEmptyUnindexesEverything() throws {
        try withStore { store, keychain, _ in
            try store.save(token: "t", accountID: a1)
            keychain.itemsRemove(a1, service: "test.service")
            let credentials = try store.allCredentials()
            #expect(credentials.isEmpty)
            #expect(try store.allAccountIDs() == [])
        }
    }

    @Test func bulkReadTransientErrorThrowsAndKeepsIndex() throws {
        try withStore { store, keychain, _ in
            try store.save(token: "t", accountID: a1)
            keychain.copyStatus = errSecInteractionNotAllowed
            let error = #expect(throws: KeychainError.self) { _ = try store.allCredentials() }
            #expect(error?.osstatus == errSecInteractionNotAllowed)
            #expect(try store.allAccountIDs() == [a1]) // 索引保留，调用方可回退逐条
        }
    }

    @Test func bulkReadSkipsEmptyTokens() throws {
        try withStore { store, _, _ in
            try store.save(token: "t", accountID: a1)
            try store.save(token: "", accountID: b2)
            let credentials = try store.allCredentials()
            #expect(credentials.map(\.id) == [a1])
        }
    }

    /// 批量读整批抛错时回退逐条：能读的条目照常恢复（旧 storedCredentials 的部分成功语义）。
    @MainActor
    @Test func storedCredentialsFallsBackToPerItemWhenBulkThrows() throws {
        try withStore { store, keychain, _ in
            try store.save(token: "t1", accountID: a1)
            try store.save(token: "t2", accountID: b2)
            // 批量整批失败（如个别条目 ACL 需交互）；逐条读 a1 也失败、b2 成功：
            // 回退后 a1 丢、b2 留——一条失败只丢一条
            keychain.bulkCopyStatus = errSecInteractionNotAllowed
            keychain.setPerAccountCopyError(a1, status: errSecInteractionNotAllowed)
            let accounts = AccountStore(tokenStore: store, api: FakeAPI())
            let credentials = accounts.storedCredentials()
            #expect(credentials.map(\.id) == [b2])
            #expect(credentials.map(\.token) == ["t2"])
        }
    }

    @MainActor
    @Test func storedCredentialsOffMainMatchesMainThreadSemantics() async throws {
        let suite = "flarebar.tests.keychain.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = KeychainTokenStore(service: "s", defaults: defaults, secItems: FakeSecItems())
        try store.save(token: "tok", accountID: a1)
        try store.save(token: "tok", accountID: "not-hex-id")
        let accounts = AccountStore(tokenStore: store, api: FakeAPI())
        let credentials = await Task.detached { accounts.storedCredentialsOffMain() }.value
        #expect(credentials.map(\.id) == [a1]) // 非法 id 被过滤，与主线程版一致
    }

    @MainActor
    @Test func revokeAllAfterFailedRestoreReadLeavesNothingToQuery() async throws {
        // restore 时 Keychain 读取瞬时失败的账号不进内存；revokeAll 仍须把它移出索引
        let suite = "flarebar.tests.keychain.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let keychain = FakeSecItems()
        let store = KeychainTokenStore(service: "s", defaults: defaults, secItems: keychain)
        try store.save(token: "tok", accountID: a1)

        keychain.copyStatus = errSecInteractionNotAllowed
        let accounts = AccountStore(tokenStore: store, api: FakeAPI())
        await accounts.restore()
        #expect(!accounts.hasAnyToken)

        keychain.copyStatus = nil
        accounts.revokeAll()
        #expect(try store.allAccountIDs() == [])
        #expect(keychain.stored(a1, service: "s") == nil)

        let before = keychain.calls.count
        await AccountStore(tokenStore: store, api: FakeAPI()).restore()
        #expect(keychain.calls.count == before)
    }

    @Test func saveLogsSuccessWithoutTokenPlaintext() throws {
        let suite = "flarebar.tests.keychain.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let recorder = RecordingFlareLog()
        let store = KeychainTokenStore(
            service: "test.service", defaults: defaults, secItems: FakeSecItems(), log: recorder
        )
        try store.save(token: "super-secret-token", accountID: a1)
        #expect(recorder.recorded == [TokenFlowLog.keychainSaveSucceeded(accountID: a1)])
        #expect(recorder.recorded.allSatisfy { !$0.contains("super-secret-token") })
    }

    @Test func saveLogsFailureOSStatusWithoutToken() throws {
        let suite = "flarebar.tests.keychain.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let keychain = FakeSecItems()
        keychain.addStatus = errSecAuthFailed
        let recorder = RecordingFlareLog()
        let store = KeychainTokenStore(
            service: "test.service", defaults: defaults, secItems: keychain, log: recorder
        )
        #expect(throws: KeychainError.self) {
            try store.save(token: "super-secret-token", accountID: a1)
        }
        #expect(recorder.recorded == [
            TokenFlowLog.keychainSaveFailed(accountID: a1, osstatus: errSecAuthFailed),
        ])
        #expect(recorder.recorded.allSatisfy { !$0.contains("super-secret-token") })
        #expect(try store.allAccountIDs().isEmpty)
    }

    @Test func saveLogsUpdateFailureOSStatusWithoutToken() throws {
        let suite = "flarebar.tests.keychain.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let keychain = FakeSecItems()
        keychain.seed("old", accountID: a1)
        keychain.updateStatus = errSecAuthFailed
        let recorder = RecordingFlareLog()
        let store = KeychainTokenStore(
            service: "test.service", defaults: defaults, secItems: keychain, log: recorder
        )
        #expect(throws: KeychainError.self) {
            try store.save(token: "super-secret-token", accountID: a1)
        }
        #expect(recorder.recorded == [
            TokenFlowLog.keychainSaveFailed(accountID: a1, osstatus: errSecAuthFailed),
        ])
        #expect(recorder.recorded.allSatisfy { !$0.contains("super-secret-token") })
        #expect(try store.allAccountIDs().isEmpty)
    }


}
