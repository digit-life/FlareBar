import Foundation

/// 菜单栏项目列表的账号过滤器。状态点仍按全账号 worst-status 聚合——
/// 过滤只改列表，避免切到健康账号时把另一账号的失败藏进灰点。
public enum AccountFilter: Equatable, Sendable, Hashable {
    case all
    case account(String)

    public func includes(_ accountID: String) -> Bool {
        switch self {
        case .all: return true
        case .account(let id): return id == accountID
        }
    }

    /// 已保存的过滤器指向已消失账号时回落到全部。
    public func resolved(against accountIDs: some Sequence<String>) -> AccountFilter {
        if case .account(let id) = self, !accountIDs.contains(id) {
            return .all
        }
        return self
    }
}
