import CoreGraphics
import Testing
@testable import FlareCore

struct MenuListLayoutTests {
    @Test func zeroAccountsHugs() {
        #expect(MenuListLayout.mode(accountCount: 0, projectCounts: []) == .hug)
    }

    @Test func allEmptyAccountsHugsWhenUnderThreshold() {
        // 2 个空账号：2×28 + 2×148 = 352 ≤ 420
        #expect(MenuListLayout.mode(accountCount: 2, projectCounts: [0, 0]) == .hug)
    }

    @Test func allEmptyAccountsScrollsWhenOverThreshold() {
        // 3 个空账号：3×28 + 3×148 = 528 > 420
        #expect(MenuListLayout.mode(accountCount: 3, projectCounts: [0, 0, 0]) == .scroll(height: 420))
    }

    @Test func justBelowThresholdHugs() {
        // 2 账号、其一空、4 个项目：2×28 + 4×49 + 148 = 400 ≤ 420
        #expect(MenuListLayout.mode(accountCount: 2, projectCounts: [4, 0]) == .hug)
    }

    @Test func typicalSevenProjectsAcrossTwoAccountsHugs() {
        // 2 账号、7 个项目：2×28 + 7×49 = 399 ≤ 420
        #expect(MenuListLayout.mode(accountCount: 2, projectCounts: [5, 2]) == .hug)
    }

    @Test func justAboveThresholdScrollsAtFixedHeight() {
        // 2 账号、其一空、5 个项目：2×28 + 5×49 + 148 = 449 > 420
        #expect(MenuListLayout.mode(accountCount: 2, projectCounts: [5, 0]) == .scroll(height: 420))
        // 2 账号、8 个项目：2×28 + 8×49 = 448 > 420
        #expect(MenuListLayout.mode(accountCount: 2, projectCounts: [6, 2]) == .scroll(height: 420))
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
