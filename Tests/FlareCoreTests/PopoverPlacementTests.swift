import CoreGraphics
import Testing
@testable import FlareCore

struct PopoverPlacementTests {
    // 主屏 1512x982（刘海 MBP，菜单栏 37pt），副屏在其左侧且更高
    private let builtIn = CGRect(x: 0, y: 0, width: 1512, height: 982)
    private let builtInVisible = CGRect(x: 0, y: 0, width: 1512, height: 945)
    private let external = CGRect(x: -2560, y: 0, width: 2560, height: 1440)
    private let size = CGSize(width: 340, height: 380)

    @Test func picksScreenContainingIcon() {
        let iconOnExternal = CGRect(x: -300, y: 1416, width: 24, height: 24)
        #expect(PopoverPlacement.screenIndex(for: iconOnExternal, screenFrames: [builtIn, external]) == 1)
        let iconOnBuiltIn = CGRect(x: 1200, y: 945, width: 24, height: 37)
        #expect(PopoverPlacement.screenIndex(for: iconOnBuiltIn, screenFrames: [builtIn, external]) == 0)
    }

    @Test func iconOffEveryScreenHasNoScreen() {
        // 刘海挡住/未上屏：AppKit 给出的坐标落在所有屏之外
        let hidden = CGRect(x: 0, y: -5000, width: 24, height: 24)
        #expect(PopoverPlacement.screenIndex(for: hidden, screenFrames: [builtIn, external]) == nil)
    }

    @Test func panelTopHugsIconAndCentersUnderIt() {
        let icon = CGRect(x: 1200, y: 945, width: 24, height: 37)
        let origin = PopoverPlacement.origin(windowSize: size, anchor: icon, visibleFrame: builtInVisible)
        #expect(origin.y + size.height == 945)
        #expect(origin.x + size.width / 2 == icon.midX)
    }

    @Test func panelClampedInsideRightAndLeftEdges() {
        let rightIcon = CGRect(x: 1490, y: 945, width: 20, height: 37)
        let right = PopoverPlacement.origin(windowSize: size, anchor: rightIcon, visibleFrame: builtInVisible)
        #expect(right.x + size.width == builtInVisible.maxX)

        let leftIcon = CGRect(x: -2550, y: 1416, width: 20, height: 24)
        let externalVisible = CGRect(x: -2560, y: 0, width: 2560, height: 1416)
        let left = PopoverPlacement.origin(windowSize: size, anchor: leftIcon, visibleFrame: externalVisible)
        #expect(left.x == externalVisible.minX)
        #expect(left.y + size.height == 1416)
    }

    @Test func panelNeverRisesIntoMenuBar() {
        // 图标矩形底边高于可见区上沿（菜单栏内）时仍以可见区上沿为顶
        let icon = CGRect(x: 800, y: 960, width: 24, height: 22)
        let origin = PopoverPlacement.origin(windowSize: size, anchor: icon, visibleFrame: builtInVisible)
        #expect(origin.y + size.height == builtInVisible.maxY)
    }

    @Test func fallbackAnchorSitsAtMenuBarRight() {
        let anchor = PopoverPlacement.fallbackAnchor(visibleFrame: builtInVisible)
        #expect(anchor.minY == builtInVisible.maxY)
        #expect(anchor.maxX <= builtInVisible.maxX)
        #expect(PopoverPlacement.screenIndex(for: anchor.insetBy(dx: 0, dy: -1), screenFrames: [builtIn]) == 0)
    }

    // MARK: 详情 NSPanel（ProjectDetailPanel）：锚点 = 图标矩形整体下移 8pt（顶边贴图标底边留缝），走同一套钳制。
    // 面板尺寸 400×520 与 Sources/FlareBar/ProjectDetailPanel.swift 的 Self.size 保持一致（FlareBar 无测试目标）。

    private let detailSize = CGSize(width: 400, height: 520)

    private func detailOrigin(icon: CGRect, visibleFrame: CGRect) -> CGPoint {
        PopoverPlacement.origin(windowSize: detailSize, anchor: icon.offsetBy(dx: 0, dy: -8), visibleFrame: visibleFrame)
    }

    @Test func detailPanelTopSitsBelowIconWithGapAndStaysCentered() {
        let icon = CGRect(x: 1200, y: 945, width: 24, height: 37)
        let origin = detailOrigin(icon: icon, visibleFrame: builtInVisible)
        #expect(origin.y + detailSize.height == icon.minY - 8)
        #expect(origin.x + detailSize.width / 2 == icon.midX)
    }

    @Test func detailPanelClampedInsideRightEdgeOnNarrowScreen() {
        // 800pt 宽的屏：400pt 面板居中于 x=780 的图标会越出右缘 → 夹到可见区右缘
        let narrowVisible = CGRect(x: 0, y: 0, width: 800, height: 900)
        let icon = CGRect(x: 770, y: 900, width: 20, height: 25)
        let origin = detailOrigin(icon: icon, visibleFrame: narrowVisible)
        #expect(origin.x + detailSize.width == narrowVisible.maxX)
        #expect(origin.y + detailSize.height == icon.minY - 8)
    }

    @Test func detailPanelBottomClampedWhenScreenTooShort() {
        // 可见区高 300：顶边贴图标底边 - 8 后底边会越出屏幕 → 底边夹在屏幕底
        let shortVisible = CGRect(x: 0, y: 0, width: 1512, height: 300)
        let icon = CGRect(x: 800, y: 300, width: 24, height: 24)
        let origin = detailOrigin(icon: icon, visibleFrame: shortVisible)
        #expect(origin.y == shortVisible.minY)
    }

    // MARK: 详情面板图标不可见 / 零矩形锚点（review M1）：与 showPopover 的兜底对齐——
    // fallbackAnchor 下移 8pt 当锚点，走同一套钳制（ProjectDetailPanel 无屏信息才退回旧算法；
    // FlareBar 无测试目标，这里用同一批 FlareCore 原语钉住兜底路径的几何）。

    private func detailOriginFromFallbackAnchor(visibleFrame: CGRect) -> CGPoint {
        let anchor = PopoverPlacement.fallbackAnchor(visibleFrame: visibleFrame).offsetBy(dx: 0, dy: -8)
        return PopoverPlacement.origin(windowSize: detailSize, anchor: anchor, visibleFrame: visibleFrame)
    }

    @Test func detailPanelIconOffEveryScreenUsesFallbackAnchorInsideVisibleFrame() {
        // 图标矩形落在所有屏之外（刘海挡住 / 未上屏）：screenIndex 判不可见 → 兜底锚点
        let hidden = CGRect(x: 0, y: -5000, width: 24, height: 24)
        #expect(PopoverPlacement.screenIndex(for: hidden, screenFrames: [builtIn, external]) == nil)
        let origin = detailOriginFromFallbackAnchor(visibleFrame: builtInVisible)
        // 顶边贴兜底锚点底边（fallbackAnchor 底边 = 可见区上沿，下移 8pt 即顶边 = 上沿 - 8）
        #expect(origin.y + detailSize.height == builtInVisible.maxY - 8)
        // 400pt 面板贴着可见区右缘（fallbackAnchor 靠右，居中必然越界 → 夹到 maxX）
        #expect(origin.x + detailSize.width == builtInVisible.maxX)
    }

    @Test func detailPanelZeroRectAnchorIsInvisibleAndFallsBack() {
        // 零面积锚点（未上屏窗口的 convertToScreen 产出）：与任何屏相交都是空集 → 判不可见
        let zero = CGRect.zero
        #expect(PopoverPlacement.screenIndex(for: zero, screenFrames: [builtIn, external]) == nil)
        let origin = detailOriginFromFallbackAnchor(visibleFrame: builtInVisible)
        #expect(origin.y + detailSize.height == builtInVisible.maxY - 8)
        #expect(origin.x >= builtInVisible.minX)
        #expect(origin.x + detailSize.width <= builtInVisible.maxX)
    }
}
