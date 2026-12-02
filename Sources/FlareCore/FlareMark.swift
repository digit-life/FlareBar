import AppKit

/// FlareBar 品牌标：火焰外形 + 内芯。菜单栏图标与 App 图标（scripts/render-app-icon.swift）共用这份几何。
/// 只依赖 AppKit，便于脚本直接 `swiftc` 编译本文件。
public enum FlareMark {
    /// 内芯在挖空区内的缩放比例；1 - coreFillScale 即内芯与火焰之间透明缝的相对宽度。
    public static let coreFillScale: CGFloat = 0.8

    /// 状态图标里火焰占据的矩形（`side` 见方画布，y 向上）。
    static func glyphRect(side: CGFloat) -> NSRect {
        NSRect(x: side * 0.12, y: side * 0.04, width: side * 0.76, height: side * 0.94)
    }

    /// 火焰外形，铺满 `rect`（y 向上）。
    public static func flame(in rect: NSRect) -> NSBezierPath {
        let p = point(in: rect)
        let path = NSBezierPath()
        path.move(to: p(0.50, 0.00))
        path.curve(to: p(0.92, 0.38), controlPoint1: p(0.76, 0.00), controlPoint2: p(0.92, 0.17))
        path.curve(to: p(0.56, 1.00), controlPoint1: p(0.92, 0.66), controlPoint2: p(0.66, 0.80))
        path.curve(to: p(0.34, 0.60), controlPoint1: p(0.54, 0.80), controlPoint2: p(0.44, 0.68))
        path.curve(to: p(0.24, 0.76), controlPoint1: p(0.28, 0.66), controlPoint2: p(0.24, 0.70))
        path.curve(to: p(0.08, 0.38), controlPoint1: p(0.12, 0.66), controlPoint2: p(0.08, 0.52))
        path.curve(to: p(0.50, 0.00), controlPoint1: p(0.08, 0.17), controlPoint2: p(0.24, 0.00))
        path.close()
        return path
    }

    /// 内芯水滴，坐标系与 `flame(in:)` 相同；`scale` 绕内芯中心缩放（<1 用于在挖空区内留缝）。
    public static func core(in rect: NSRect, scale: CGFloat = 1) -> NSBezierPath {
        let p = point(in: rect)
        let path = NSBezierPath()
        path.move(to: p(0.50, 0.12))
        path.curve(to: p(0.72, 0.34), controlPoint1: p(0.64, 0.12), controlPoint2: p(0.72, 0.22))
        path.curve(to: p(0.52, 0.66), controlPoint1: p(0.72, 0.48), controlPoint2: p(0.58, 0.56))
        path.curve(to: p(0.28, 0.34), controlPoint1: p(0.44, 0.54), controlPoint2: p(0.28, 0.48))
        path.curve(to: p(0.50, 0.12), controlPoint1: p(0.28, 0.22), controlPoint2: p(0.36, 0.12))
        path.close()
        if scale != 1 {
            let center = p(0.50, 0.37)
            path.transform(using: AffineTransform(translationByX: -center.x, byY: -center.y))
            path.transform(using: AffineTransform(scale: scale))
            path.transform(using: AffineTransform(translationByX: center.x, byY: center.y))
        }
        return path
    }

    /// 按已解析的填充色画状态图标。公开入口接 `HealthStatus`（见 `FlareMark+Status`），
    /// 本重载留在本文件以便 `scripts/render-app-icon.swift` 单独 `swiftc` 本几何文件。
    static func statusImage(fill: NSColor, appearance: NSAppearance, side: CGFloat = 18) -> NSImage {
        var glyph = NSColor.labelColor
        var resolved = fill
        appearance.performAsCurrentDrawingAppearance {
            // 在目标 appearance 下解析动态色，图像里只留定值。
            glyph = NSColor.labelColor.usingColorSpace(.sRGB) ?? .labelColor
            resolved = fill.usingColorSpace(.sRGB) ?? fill
        }
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            let rect = glyphRect(side: side)
            glyph.setFill()
            flame(in: rect).fill()
            let context = NSGraphicsContext.current
            context?.compositingOperation = .clear
            core(in: rect).fill()
            context?.compositingOperation = .sourceOver
            resolved.setFill()
            core(in: rect, scale: coreFillScale).fill()
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = "FlareBar"
        return image
    }

    private static func point(in rect: NSRect) -> (CGFloat, CGFloat) -> NSPoint {
        { x, y in NSPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height) }
    }
}
