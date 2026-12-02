import CoreGraphics
import Testing
@testable import FlareCore

struct MenuListLayoutTests {
    @Test func zeroAccountsHugs() {
        #expect(MenuListLayout.mode(accountCount: 0, projectCounts: []) == .hug)
    }

    @Test func allEmptyAccountsHugsWhenUnderThreshold() {
        // 5 个空账号：5×21 + 5×56 = 385 ≤ 420
        #expect(MenuListLayout.mode(accountCount: 5, projectCounts: [0, 0, 0, 0, 0]) == .hug)
    }

    @Test func allEmptyAccountsScrollsWhenOverThreshold() {
        // 6 个空账号：6×21 + 6×56 = 462 > 420
        #expect(MenuListLayout.mode(accountCount: 6, projectCounts: [0, 0, 0, 0, 0, 0]) == .scroll(height: 420))
    }

    @Test func justBelowThresholdHugs() {
        // 2 账号、其一空、13 个项目：2×21 + 13×23 + 56 = 397
        #expect(MenuListLayout.mode(accountCount: 2, projectCounts: [13, 0]) == .hug)
    }

    @Test func atThresholdHugs() {
        // 2 账号、其一空、14 个项目：2×21 + 14×23 + 56 = 420
        #expect(MenuListLayout.mode(accountCount: 2, projectCounts: [14, 0]) == .hug)
    }

    @Test func justAboveThresholdScrollsAtFixedHeight() {
        // 2 账号、其一空、15 个项目：2×21 + 15×23 + 56 = 443
        #expect(MenuListLayout.mode(accountCount: 2, projectCounts: [15, 0]) == .scroll(height: 420))
    }
}

struct MenuListNavigationTests {
    private let items = [
        MenuListItem(accountID: "a", projectID: "p1"),
        MenuListItem(accountID: "a", projectID: "p2"),
        MenuListItem(accountID: "b", projectID: "p3"),
    ]

    @Test func noHighlightEntersFromTheMatchingEnd() {
        #expect(MenuListNavigation.move(nil, by: 1, in: items) == items[0])
        #expect(MenuListNavigation.move(nil, by: -1, in: items) == items[2])
    }

    @Test func movesAndClampsAtBothEnds() {
        #expect(MenuListNavigation.move(items[0], by: 1, in: items) == items[1])
        #expect(MenuListNavigation.move(items[1], by: 1, in: items) == items[2])
        #expect(MenuListNavigation.move(items[2], by: 1, in: items) == items[2])
        #expect(MenuListNavigation.move(items[0], by: -1, in: items) == items[0])
    }

    @Test func staleHighlightRestartsFromAnEnd() {
        // 高亮的项目被轮询移除（或账号筛选变了）：不卡死，按方向重新进入
        let gone = MenuListItem(accountID: "a", projectID: "deleted")
        #expect(MenuListNavigation.move(gone, by: 1, in: items) == items[0])
        #expect(MenuListNavigation.move(gone, by: -1, in: items) == items[2])
    }

    @Test func emptyListHasNoHighlight() {
        #expect(MenuListNavigation.move(nil, by: 1, in: []) == nil)
        #expect(MenuListNavigation.move(items[0], by: -1, in: []) == nil)
    }
}
