import CoreGraphics

/// 菜单栏面板定位（AppKit 屏幕坐标，左下原点）。
/// NSPopover 自行定位依赖 status button 所在窗口的坐标；多显示器/刘海屏下该窗口坐标可能失真，
/// 面板会飘到屏幕中部。这里用图标的屏幕矩形显式算出面板窗口原点。
public enum PopoverPlacement {
    /// 选出图标所在屏：与图标矩形相交面积最大的屏；都不相交 → nil（图标被刘海挡住/未上屏）。
    public static func screenIndex(for anchor: CGRect, screenFrames: [CGRect]) -> Int? {
        var best: (index: Int, area: CGFloat)?
        for (index, frame) in screenFrames.enumerated() {
            let overlap = frame.intersection(anchor)
            guard !overlap.isNull, !overlap.isEmpty else { continue }
            let area = overlap.width * overlap.height
            if best == nil || area > best!.area { best = (index, area) }
        }
        return best?.index
    }

    /// 面板窗口原点：顶边贴图标底边（不高于菜单栏下沿），水平居中于图标，左右夹在可见区内。
    public static func origin(windowSize: CGSize, anchor: CGRect, visibleFrame: CGRect) -> CGPoint {
        let top = min(anchor.minY, visibleFrame.maxY)
        let maxX = max(visibleFrame.minX, visibleFrame.maxX - windowSize.width)
        let x = min(max(anchor.midX - windowSize.width / 2, visibleFrame.minX), maxX)
        let y = max(top - windowSize.height, visibleFrame.minY)
        return CGPoint(x: x.rounded(), y: y.rounded())
    }

    /// 图标不可见时的兜底锚点：目标屏菜单栏下沿、靠右（状态栏图标的常驻区域）。
    public static func fallbackAnchor(visibleFrame: CGRect, inset: CGFloat = 80) -> CGRect {
        CGRect(x: visibleFrame.maxX - inset, y: visibleFrame.maxY, width: 1, height: 1)
    }
}
