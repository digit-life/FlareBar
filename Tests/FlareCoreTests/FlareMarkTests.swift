import AppKit
import Foundation
import Testing
@testable import FlareCore

struct FlareMarkTests {
    // 放大到 90pt 渲染，采样点离边缘至少数像素，避开抗锯齿。
    private let side: CGFloat = 90
    private let aqua = NSAppearance(named: .aqua)!
    private let darkAqua = NSAppearance(named: .darkAqua)!

    /// 火焰本体（内芯之外）的单位坐标采样点。
    private let flameBody = [(0.50, 0.05), (0.85, 0.38), (0.15, 0.38)]
    /// 内芯中心。
    private let coreCenter = (0.50, 0.37)
    /// 内芯挖空区与缩小内芯之间的缝：原内芯底 v=0.12，缩小后底 v≈0.17。
    private let coreGap = (0.50, 0.145)

    @Test func flameFollowsMenuBarAppearance() throws {
        let light = try render(.red, aqua)
        let dark = try render(.red, darkAqua)
        for point in flameBody {
            let onLight = sample(light, point)
            let onDark = sample(dark, point)
            #expect(onLight.alphaComponent > 0.5)
            #expect(onDark.alphaComponent > 0.5)
            // 浅色菜单栏画深色火焰，深色菜单栏画浅色火焰
            #expect(luminance(onLight) < 0.2)
            #expect(luminance(onDark) > 0.8)
        }
    }

    @Test func statusImageIsNotTemplate() {
        // template 图会被 NSStatusBarButton 染成单色，内芯状态色随之消失；离屏像素测试覆盖不到这一点
        #expect(!FlareMark.statusImage(status: .red, appearance: aqua).isTemplate)
    }

    @Test(arguments: [HealthStatus.green, .orange, .red, .neutral, .blocked])
    func coreCarriesDeploymentStatusColor(status: HealthStatus) throws {
        for (appearance, isDark) in [(aqua, false), (darkAqua, true)] {
            // 独立写出 Tahoe 期望色：不能拿被测映射自己当期望（blocked 必须是灰）
            let expected: NSColor = switch status {
            case .red:
                isDark
                    ? NSColor(srgbRed: 1.000, green: 0.271, blue: 0.227, alpha: 1) // #FF453A
                    : NSColor(srgbRed: 0.863, green: 0.149, blue: 0.149, alpha: 1) // #DC2626
            case .orange:
                isDark
                    ? NSColor(srgbRed: 1.000, green: 0.624, blue: 0.039, alpha: 1) // #FF9F0A
                    : NSColor(srgbRed: 0.851, green: 0.467, blue: 0.024, alpha: 1) // #D97706
            case .green:
                isDark
                    ? NSColor(srgbRed: 0.188, green: 0.820, blue: 0.345, alpha: 1) // #30D158
                    : NSColor(srgbRed: 0.086, green: 0.639, blue: 0.290, alpha: 1) // #16A34A
            case .neutral, .blocked:
                isDark
                    ? NSColor(srgbRed: 0.557, green: 0.557, blue: 0.576, alpha: 1) // #8E8E93
                    : NSColor(srgbRed: 0.420, green: 0.447, blue: 0.502, alpha: 1) // #6B7280
            }
            let core = sample(try render(status, appearance), coreCenter)
            #expect(abs(core.redComponent - expected.redComponent) < 0.03)
            #expect(abs(core.greenComponent - expected.greenComponent) < 0.03)
            #expect(abs(core.blueComponent - expected.blueComponent) < 0.03)
            #expect(core.alphaComponent > 0.97)
        }
    }

    @Test func transparentGapSeparatesCoreFromFlame() throws {
        // 缝必须透出菜单栏底色，否则内芯和火焰糊成一块
        for appearance in [aqua, darkAqua] {
            #expect(sample(try render(.green, appearance), coreGap).alphaComponent < 0.05)
        }
    }

    @Test func canvasOutsideFlameIsTransparent() throws {
        let image = try render(.orange, aqua)
        for corner in [(0, 0), (Int(side) - 1, 0), (0, Int(side) - 1), (Int(side) - 1, Int(side) - 1)] {
            #expect(image.colorAt(x: corner.0, y: corner.1)!.alphaComponent < 0.05)
        }
    }

    @Test func scaledCoreStaysInsideCutoutOnEverySide() {
        let rect = NSRect(x: 0, y: 0, width: 100, height: 100)
        let cutout = FlareMark.core(in: rect).bounds
        let fill = FlareMark.core(in: rect, scale: FlareMark.coreFillScale).bounds
        #expect(fill.minX > cutout.minX)
        #expect(fill.maxX < cutout.maxX)
        #expect(fill.minY > cutout.minY)
        #expect(fill.maxY < cutout.maxY)
    }

    @Test func coreSitsInsideFlame() {
        let rect = NSRect(x: 0, y: 0, width: 100, height: 100)
        let flame = FlareMark.flame(in: rect)
        let core = FlareMark.core(in: rect).bounds
        for point in [NSPoint(x: core.minX, y: core.midY), NSPoint(x: core.maxX, y: core.midY),
                      NSPoint(x: core.midX, y: core.minY), NSPoint(x: core.midX, y: core.maxY)] {
            #expect(flame.contains(point))
        }
    }

    // MARK: - AppIcon 资源

    @Test func appIconSetListsEveryMacSizeWithMatchingPixels() throws {
        let set = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/FlareBar/Assets.xcassets/AppIcon.appiconset")
        let contents = try JSONSerialization.jsonObject(with: Data(contentsOf: set.appendingPathComponent("Contents.json"))) as! [String: Any]
        let images = contents["images"] as! [[String: String]]

        var slots = Set<String>()
        for entry in images {
            let size = Int(entry["size"]!.split(separator: "x")[0])!
            let scale = Int(entry["scale"]!.dropLast())!
            slots.insert("\(size)@\(scale)")
            let file = try #require(entry["filename"], "\(size)@\(scale)x 缺文件")
            let rep = try #require(NSBitmapImageRep(data: Data(contentsOf: set.appendingPathComponent(file))))
            #expect(rep.pixelsWide == size * scale, "\(file)")
            #expect(rep.pixelsHigh == size * scale, "\(file)")
        }
        let required = [16, 32, 128, 256, 512].flatMap { ["\($0)@1", "\($0)@2"] }
        #expect(slots == Set(required))
    }

    // MARK: - helpers

    private func render(_ status: HealthStatus, _ appearance: NSAppearance) throws -> NSBitmapImageRep {
        let image = FlareMark.statusImage(status: status, appearance: appearance, side: side)
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(side), pixelsHigh: Int(side),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0
        )?.retagging(with: .sRGB))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    /// 按火焰矩形内的单位坐标（v 向上）取像素。
    private func sample(_ rep: NSBitmapImageRep, _ point: (Double, Double)) -> NSColor {
        let rect = FlareMark.glyphRect(side: side)
        let x = Int(rect.minX + CGFloat(point.0) * rect.width)
        let yUp = rect.minY + CGFloat(point.1) * rect.height
        // 位图已标为 sRGB，colorAt 的分量即原始 sRGB 值；再 usingColorSpace 会按 generic RGB 二次转换。
        return rep.colorAt(x: x, y: Int(side) - 1 - Int(yUp))!
    }

    private func luminance(_ color: NSColor) -> CGFloat {
        0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
    }
}
