// 由 FlareMark 几何渲染 AppIcon.appiconset 全部尺寸（与菜单栏图标同源）。
// 用法：scripts/render-app-icon.sh
import AppKit

@main
struct RenderAppIcon {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            FileHandle.standardError.write(Data("usage: render-app-icon <AppIcon.appiconset dir>\n".utf8))
            exit(1)
        }
        let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var images: [[String: String]] = []
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let pixels = points * scale
                let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
                try png(pixels: pixels).write(to: dir.appendingPathComponent(name))
                images.append(["idiom": "mac", "scale": "\(scale)x", "size": "\(points)x\(points)", "filename": name])
            }
        }
        let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
        let json = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
        try json.write(to: dir.appendingPathComponent("Contents.json"))
    }

    static func png(pixels: Int) throws -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        rep.size = NSSize(width: 1024, height: 1024)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        draw()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }

    /// 1024 画布，macOS 图标网格：824 主体 + 100 边距。
    static func draw() {
        let body = NSRect(x: 100, y: 100, width: 824, height: 824)
        let squircle = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
        shadow.shadowOffset = NSSize(width: 0, height: -10)
        shadow.shadowBlurRadius = 20
        shadow.set()
        NSColor.black.setFill()
        squircle.fill()
        NSGraphicsContext.restoreGraphicsState()

        let orangeTop = NSColor(srgbRed: 0.984, green: 0.678, blue: 0.255, alpha: 1)   // #FBAD41
        let orangeBottom = NSColor(srgbRed: 0.957, green: 0.388, blue: 0.106, alpha: 1) // #F4631B
        NSGradient(starting: orangeBottom, ending: orangeTop)!.draw(in: squircle, angle: 90)

        let flameRect = NSRect(x: 512 - 0.38 * 600, y: 222, width: 0.76 * 600, height: 0.94 * 600)
        NSGraphicsContext.saveGraphicsState()
        let flameShadow = NSShadow()
        flameShadow.shadowColor = NSColor(srgbRed: 0.55, green: 0.18, blue: 0.02, alpha: 0.35)
        flameShadow.shadowOffset = NSSize(width: 0, height: -12)
        flameShadow.shadowBlurRadius = 24
        flameShadow.set()
        NSColor.white.setFill()
        FlareMark.flame(in: flameRect).fill()
        NSGraphicsContext.restoreGraphicsState()

        // 挖空内芯露出底色，再填一枚亮黄内芯：对应菜单栏的状态内芯位。
        let context = NSGraphicsContext.current!
        context.saveGraphicsState()
        FlareMark.core(in: flameRect).setClip()
        NSGradient(starting: orangeBottom, ending: orangeTop)!.draw(in: squircle, angle: 90)
        context.restoreGraphicsState()
        NSColor(srgbRed: 1.0, green: 0.86, blue: 0.42, alpha: 1).setFill()
        FlareMark.core(in: flameRect, scale: FlareMark.coreFillScale).fill()
    }
}
