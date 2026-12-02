import Foundation

/// 账号范围查询单源：列表可见（filter）、新建可用（凭据）、默认账号（filter ∩ usable）、filter 回落。
/// 挂在 `AccountStore.onAccountsPruned` 上，撤销 / restore 后把指向已消失账号的 filter 写回 `.all`。
@MainActor
public final class AccountScope {
    private let store: AccountStore
    private let readFilter: () -> AccountFilter
    private let writeFilter: (AccountFilter) -> Void

    public init(
        store: AccountStore,
        readFilter: @escaping () -> AccountFilter = { .all },
        writeFilter: @escaping (AccountFilter) -> Void = { _ in }
    ) {
        self.store = store
        self.readFilter = readFilter
        self.writeFilter = writeFilter
        store.onAccountsPruned = { [weak self] in
            self?.syncFilter()
        }
    }

    /// 菜单列表：只按 filter，含失效账号（与原先 View 侧 `visibleAccounts` 一致）。
    public func visible(filter: AccountFilter) -> [StoredAccount] {
        store.accounts.filter { filter.includes($0.account.id) }
    }

    /// 新建项目候选：在列、未失效、有 token（与 `AccountStore.usableAccounts` 同源）。
    public var usable: [StoredAccount] {
        store.usableAccounts
    }

    /// 新建默认账号：filter 指向的可用账号，否则第一个可用。
    public func defaultForCreate(filter: AccountFilter) -> StoredAccount? {
        let valid = usable
        if case .account(let id) = filter, let match = valid.first(where: { $0.account.id == id }) {
            return match
        }
        return valid.first
    }

    /// 已保存的 filter 指向已消失账号时回落到 `.all`。
    public func resolvedFilter(_ filter: AccountFilter) -> AccountFilter {
        filter.resolved(against: store.accounts.map(\.account.id))
    }

    func syncFilter() {
        let current = readFilter()
        let resolved = resolvedFilter(current)
        if resolved != current {
            writeFilter(resolved)
        }
    }
}
