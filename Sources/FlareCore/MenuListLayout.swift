import CoreGraphics

/// 菜单项目列表：内容贴合 vs 定高滚动。行高常量（含 6pt 间距）与 420 阈值的启发式单源。
public enum MenuListLayout {
    public enum Mode: Equatable, Sendable {
        case hug
        case scroll(height: CGFloat)
    }

    /// 定高而非 maxHeight：popover 求理想尺寸时不必把上百行全部量一遍。
    /// 按 Tahoe 48pt 双行项目卡片 + 分组头部与 148pt 空账号卡片估算，超过 420pt 切进 ScrollView。
    private static let maxHeight: CGFloat = 420
    private static let headerRowHeight: CGFloat = 28
    private static let projectRowHeight: CGFloat = 49
    private static let emptyAccountHeight: CGFloat = 148

    public static func mode(accountCount: Int, projectCounts: [Int]) -> Mode {
        let estimated = CGFloat(accountCount) * headerRowHeight
            + CGFloat(projectCounts.reduce(0, +)) * projectRowHeight
            + CGFloat(projectCounts.filter { $0 == 0 }.count) * emptyAccountHeight
        if estimated <= maxHeight {
            return .hug
        }
        return .scroll(height: maxHeight)
    }
}

/// 菜单列表里的一行（accountID 是一等键：同名项目可以出现在不同账号下）。
public struct MenuListItem: Hashable, Sendable {
    public let accountID: String
    public let projectID: String

    public init(accountID: String, projectID: String) {
        self.accountID = accountID
        self.projectID = projectID
    }
}

/// 菜单列表的键盘高亮：方向键怎么移动。视图 / AppKit 只负责把按键翻译成 `offset`。
public enum MenuListNavigation {
    /// - 当前没有高亮（或高亮的行已经不在列表里）：向下 → 第一行，向上 → 最后一行；
    /// - 否则移动 `offset` 行，到头就停在头上（不回绕）；
    /// - 列表为空 → nil。
    public static func move(_ current: MenuListItem?, by offset: Int, in items: [MenuListItem]) -> MenuListItem? {
        guard !items.isEmpty else { return nil }
        guard let current, let index = items.firstIndex(of: current) else {
            return offset >= 0 ? items.first : items.last
        }
        return items[min(max(index + offset, 0), items.count - 1)]
    }
}
