import Foundation
import Security

/// token 存储抽象。产品实现 = Keychain；测试用内存实现。
public protocol TokenStore: Sendable {
    func save(token: String, accountID: String) throws
    func token(for accountID: String) throws -> String?
    func delete(accountID: String) throws
    func allAccountIDs() throws -> [String]
    /// 批量读取全部可恢复凭据（空 token 跳过，按 accountID 升序）。
    /// 必须是协议要求：`AccountStore` 持存在型 `any TokenStore`，扩展方法会静态分派到默认实现。
    /// 实现须守住恢复不变量：只返回存储索引内的条目，索引外条目（旧版遗留等）不得恢复。
    func allCredentials() throws -> [StoredCredential]
}

public extension TokenStore {
    /// 默认逐条查（allAccountIDs + token(for:)，N 次存储访问）。
    /// InMemory 等替身可吃此默认；Keychain 用单次批量 SecItemCopyMatching 覆盖。
    func allCredentials() throws -> [StoredCredential] {
        try allAccountIDs().compactMap { id in
            guard let token = try token(for: id), !token.isEmpty else { return nil }
            return StoredCredential(id: id, token: token)
        }
    }
}

/// SecItem* 薄封装：生产走 Security.framework；测试注入替身，断言何时真正触达 Keychain。
protocol SecItemClient: Sendable {
    func add(_ attributes: [String: Any]) -> OSStatus
    func update(_ query: [String: Any], _ attributes: [String: Any]) -> OSStatus
    func copyMatching(_ query: [String: Any]) -> (OSStatus, CFTypeRef?)
    func delete(_ query: [String: Any]) -> OSStatus
}

struct SystemSecItemClient: SecItemClient {
    func add(_ attributes: [String: Any]) -> OSStatus {
        SecItemAdd(attributes as CFDictionary, nil)
    }

    func update(_ query: [String: Any], _ attributes: [String: Any]) -> OSStatus {
        SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    }

    func copyMatching(_ query: [String: Any]) -> (OSStatus, CFTypeRef?) {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result)
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        SecItemDelete(query as CFDictionary)
    }
}

/// 按 account_id 一等键存 Cloudflare API token。
/// 一个 token 可授权多个账号：引导验证时对 GET /accounts 返回的每个账号各存一条，
/// 之后 per-account 撤销/替换互不影响。
///
/// 恢复范围由 UserDefaults 索引决定：本 app 写入过的 account id 记在索引里，
/// `allAccountIDs()` 只读索引；`token(for:)` 只为索引内的 id 读 Keychain；
/// `allCredentials()` 按 service 批量取回（启动路径 1 次 XPC），但只返回索引内的条目——
/// 索引外的 Keychain 条目（旧版遗留等）永不恢复。
/// 从未保存过 token（或已全部撤销）时，启动恢复完全不触达 Keychain。
/// 升级前写入、未进索引的旧条目不会被恢复，需重新录入（录入时原位覆盖）。
public final class KeychainTokenStore: TokenStore, @unchecked Sendable {
    /// 账号索引键。索引属于传入的 `defaults` suite，不是 `service`。
    /// 一个 suite 一份索引；同 suite 多 `service` 不受支持。调用方若自订 `service` 必须自订独立 defaults。
    /// 索引作用域由本类型自己管，不对外作为存储 API。
    static let accountIndexKey = "flarebar.keychainAccountIDs"
    public let service: String
    private let defaults: UserDefaults
    private let secItems: any SecItemClient
    private let log: any FlareLogging
    /// 串行化索引的读-改-写。
    private let lock = NSLock()

    /// 生产默认：`service` = `<AppStorageContainer.suiteName>.cloudflare-token`、`defaults` = `AppStorageContainer.defaults`，二者一对。
    /// 传入非默认 `service` 时必须传入专用 defaults suite，禁止同 suite 多 service。
    /// 正式版 suite 固定为 com.flarebar.app，service 随之固定；Debug 构建的 .app 两者都带 .dev。
    public convenience init(
        service: String = AppStorageContainer.suiteName + ".cloudflare-token",
        defaults: UserDefaults = AppStorageContainer.defaults
    ) {
        self.init(service: service, defaults: defaults, secItems: SystemSecItemClient())
    }

    init(
        service: String,
        defaults: UserDefaults,
        secItems: any SecItemClient,
        log: any FlareLogging = OSFlareLogger(category: "token")
    ) {
        self.service = service
        self.defaults = defaults
        self.secItems = secItems
        self.log = log
    }

    private func indexedIDs() -> Set<String> {
        lock.lock(); defer { lock.unlock() }
        return Set(defaults.stringArray(forKey: Self.accountIndexKey) ?? [])
    }

    private func updateIndex(_ change: (inout Set<String>) -> Void) {
        lock.lock(); defer { lock.unlock() }
        var ids = Set(defaults.stringArray(forKey: Self.accountIndexKey) ?? [])
        change(&ids)
        if ids.isEmpty {
            defaults.removeObject(forKey: Self.accountIndexKey)
        } else {
            defaults.set(ids.sorted(), forKey: Self.accountIndexKey)
        }
    }

    private func baseQuery(accountID: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountID,
        ]
    }

    public func save(token: String, accountID: String) throws {
        let data = Data(token.utf8)
        var add = baseQuery(accountID: accountID)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = secItems.add(add)
        if status == errSecDuplicateItem {
            // 已存在则原位更新，保持「替换 token」语义
            let updateStatus = secItems.update(baseQuery(accountID: accountID), [kSecValueData as String: data])
            guard updateStatus == errSecSuccess else {
                log.error(TokenFlowLog.keychainSaveFailed(accountID: accountID, osstatus: updateStatus))
                throw KeychainError(status: updateStatus)
            }
        } else if status != errSecSuccess {
            log.error(TokenFlowLog.keychainSaveFailed(accountID: accountID, osstatus: status))
            throw KeychainError(status: status)
        }
        updateIndex { $0.insert(accountID) }
        log.info(TokenFlowLog.keychainSaveSucceeded(accountID: accountID))
    }

    public func token(for accountID: String) throws -> String? {
        guard indexedIDs().contains(accountID) else { return nil }
        var query = baseQuery(accountID: accountID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let (status, item) = secItems.copyMatching(query)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data else { throw KeychainError(status: errSecItemNotFound) }
            return String(decoding: data, as: UTF8.self)
        case errSecItemNotFound:
            // 条目已在外部被删（如钥匙串访问.app）：同步出索引，下次不再查询
            updateIndex { $0.remove(accountID) }
            return nil
        default:
            throw KeychainError(status: status)
        }
    }

    /// 用户触发的撤销/清理：删 Keychain 条目并移出索引；最后一条移出后不再有任何 Keychain 读取。
    public func delete(accountID: String) throws {
        let status = secItems.delete(baseQuery(accountID: accountID))
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError(status: status)
        }
        updateIndex { $0.remove(accountID) }
    }

    /// 只读 UserDefaults 索引，不枚举 Keychain。
    public func allAccountIDs() throws -> [String] {
        indexedIDs().sorted()
    }

    /// 单次批量读（kSecMatchLimitAll 按 service 取回全部条目的属性 + 数据）：
    /// 启动恢复的凭据读取从 N 次 securityd XPC 降到 1 次。
    /// 恢复不变量照旧：返回值 = 索引 ∩ Keychain，索引外条目（按 service 撞进查询的旧版遗留等）
    /// 即使数据被读入本函数局部变量也绝不返回；空 token 跳过；按 accountID 升序（与索引序一致）。
    /// - 索引为空不触达 Keychain；
    /// - 索引内但 Keychain 缺失的条目（外部删除）同步出索引；
    /// - 瞬时错误整批抛出（调用方 `storedCredentials()` 回退逐条读，保住部分成功语义；
    ///   本方法不修剪索引——与逐条 `token(for:)` 抛错保留索引一致）。
    public func allCredentials() throws -> [StoredCredential] {
        let ids = indexedIDs()
        guard !ids.isEmpty else { return [] }
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecReturnAttributes as String] = true
        query[kSecReturnData as String] = true
        let (status, item) = secItems.copyMatching(query)
        switch status {
        case errSecSuccess:
            guard let entries = item as? [[String: Any]] else {
                throw KeychainError(status: errSecItemNotFound)
            }
            var byID: [String: String] = [:]
            for entry in entries {
                guard let account = entry[kSecAttrAccount as String] as? String,
                      let data = entry[kSecValueData as String] as? Data else { continue }
                if byID[account] == nil { byID[account] = String(decoding: data, as: UTF8.self) }
            }
            let present = ids.intersection(byID.keys)
            let missing = ids.subtracting(present)
            if !missing.isEmpty {
                updateIndex { $0.subtract(missing) }
            }
            return present.sorted().compactMap { id in
                let token = byID[id] ?? ""
                return token.isEmpty ? nil : StoredCredential(id: id, token: token)
            }
        case errSecItemNotFound:
            // Keychain 一条不剩（全部被外部删除）：整组同步出索引
            updateIndex { $0.subtract(ids) }
            return []
        default:
            throw KeychainError(status: status)
        }
    }
}

public struct KeychainError: Error, Sendable {
    public let osstatus: OSStatus
    public init(status: OSStatus) { self.osstatus = status }
}

/// 测试替身：进程内字典。
public final class InMemoryTokenStore: TokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    public init() {}

    public func save(token: String, accountID: String) throws {
        lock.lock(); defer { lock.unlock() }
        storage[accountID] = token
    }

    public func token(for accountID: String) throws -> String? {
        lock.lock(); defer { lock.unlock() }
        return storage[accountID]
    }

    public func delete(accountID: String) throws {
        lock.lock(); defer { lock.unlock() }
        storage[accountID] = nil
    }

    public func allAccountIDs() throws -> [String] {
        lock.lock(); defer { lock.unlock() }
        return storage.keys.sorted()
    }
}
