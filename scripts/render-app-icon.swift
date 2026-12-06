// 由 FlareMark 几何或外部 1024px 母版渲染 AppIcon.appiconset 全部尺寸。
// 用法：scripts/render-app-icon.sh [--source <AppIcon-1024.png>]
import AppKit

@main
struct RenderAppIcon {
    static func main() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        var sourcePath: String?
        var outputPath: String?
        var i = 0
        while i < args.count {
            if args[i] == "--source", i + 1 < args.count {
                sourcePath = args[i + 1]
                i += 2
            } else if outputPath == nil {
                outputPath = args[i]
                i += 1
            } else {
                usageAndExit()
            }
        }
        guard let outputPath else { usageAndExit() }

        let sourceImage: NSImage?
        if let sourcePath {
            guard let img = NSImage(contentsOfFile: sourcePath) else {
                FileHandle.standardError.write(Data("error: could not read source icon at \(sourcePath)\n".utf8))
                exit(1)
            }
            sourceImage = img
        } else {
            sourceImage = nil
        }

        let dir = URL(fileURLWithPath: outputPath, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var images: [[String: String]] = []
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let pixels = points * scale
                let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
                let data = try sourceImage.map { try resample($0, pixels: pixels) } ?? png(pixels: pixels)
                try data.write(to: dir.appendingPathComponent(name))
                images.append(["idiom": "mac", "scale": "\(scale)x", "size": "\(points)x\(points)", "filename": name])
            }
        }
        let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
        let json = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
        try json.write(to: dir.appendingPathComponent("Contents.json"))
    }

    static func usageAndExit() -> Never {
        FileHandle.standardError.write(Data("usage: render-app-icon [--source <1024.png>] <AppIcon.appiconset dir>\n".utf8))
        exit(1)
    }

    static func resample(_ image: NSImage, pixels: Int) throws -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!.retagging(with: .sRGB)!
        rep.size = NSSize(width: pixels, height: pixels)
        NSGraphicsContext.saveGraphicsState()
        let context = NSGraphicsContext(bitmapImageRep: rep)!
        context.imageInterpolation = .high
        NSGraphicsContext.current = context
        image.draw(
            in: NSRect(x: 0, y: 0, width: pixels, height: pixels),
            from: .zero,
            operation: .copy,
            fraction: 1
        )
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }

    static func png(pixels: Int) throws -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!.retagging(with: .sRGB)!
        rep.size = NSSize(width: 1024, height: 1024)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        draw()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }

    /// 1024 画布，macOS Tahoe 图标网格：824 主体 + 100 边距。
    /// 用 transparency layer 投射柔和暖色阴影（不再用 NSColor.black 填充 squircle，根除 1px 黑边抗锯齿瑕疵），
    /// 叠加顶部柔和光晕与 12px 内部高光边缘（1.5pt @ 128pt）。
    static func draw() {
        let body = NSRect(x: 100, y: 100, width: 824, height: 824)
        let squircle = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)
        let cg = NSGraphicsContext.current!.cgContext

        let orangeTop = NSColor(srgbRed: 1.000, green: 0.678, blue: 0.255, alpha: 1)    // #FFAD41
        let orangeBottom = NSColor(srgbRed: 0.918, green: 0.345, blue: 0.047, alpha: 1) // #EA580C

        cg.saveGState()
        cg.setShadow(
            offset: CGSize(width: 0, height: -14),
            blur: 28,
            color: NSColor(srgbRed: 0.48, green: 0.16, blue: 0.02, alpha: 0.28).cgColor
        )
        cg.beginTransparencyLayer(auxiliaryInfo: nil)

        NSGradient(starting: orangeBottom, ending: orangeTop)!.draw(in: squircle, angle: 90)

        // 顶部柔和内高光
        NSGraphicsContext.saveGraphicsState()
        squircle.addClip()
        let glowCenter = NSPoint(x: 512, y: 860)
        NSGradient(
            starting: NSColor.white.withAlphaComponent(0.26),
            ending: NSColor.white.withAlphaComponent(0)
        )!.draw(fromCenter: glowCenter, radius: 0, toCenter: glowCenter, radius: 520, options: [])

        // 1.5pt @ 128pt (= 12px @ 1024px) 内部镜面高光边
        let rimRect = body.insetBy(dx: 6, dy: 6)
        let rim = NSBezierPath(roundedRect: rimRect, xRadius: 179, yRadius: 179)
        rim.lineWidth = 12
        NSColor.white.withAlphaComponent(0.28).setStroke()
        rim.stroke()
        NSGraphicsContext.restoreGraphicsState()

        let flameRect = NSRect(x: 512 - 0.38 * 600, y: 222, width: 0.76 * 600, height: 0.94 * 600)
        NSGraphicsContext.saveGraphicsState()
        let flameShadow = NSShadow()
        flameShadow.shadowColor = NSColor(srgbRed: 0.55, green: 0.18, blue: 0.02, alpha: 0.32)
        flameShadow.shadowOffset = NSSize(width: 0, height: -12)
        flameShadow.shadowBlurRadius = 24
        flameShadow.set()
        NSColor.white.setFill()
        FlareMark.flame(in: flameRect).fill()
        NSGraphicsContext.restoreGraphicsState()

        // 挖空内芯露出底色，再填一枚亮黄内芯：对应菜单栏的状态内芯位。
        NSGraphicsContext.saveGraphicsState()
        FlareMark.core(in: flameRect).setClip()
        NSGradient(starting: orangeBottom, ending: orangeTop)!.draw(in: squircle, angle: 90)
        NSGraphicsContext.restoreGraphicsState()
        NSColor(srgbRed: 1.0, green: 0.86, blue: 0.42, alpha: 1).setFill()
        FlareMark.core(in: flameRect, scale: FlareMark.coreFillScale).fill()

        cg.endTransparencyLayer()
        cg.restoreGState()
    }
}
