// 生成 GitHub social preview（1280×640）：左侧 App 图标，右侧名称与一句话介绍。
// 用法：swift scripts/render-social-card.swift <App 图标 png> <输出 png>
import AppKit

let arguments = CommandLine.arguments
guard arguments.count == 3, let icon = NSImage(contentsOfFile: arguments[1]) else {
    FileHandle.standardError.write(Data("usage: render-social-card.swift <app icon png> <output png>\n".utf8))
    exit(1)
}

let width = 1280
let height = 640
let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
)!
rep.size = NSSize(width: width, height: height)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

let canvas = NSRect(x: 0, y: 0, width: width, height: height)
NSGradient(
    starting: NSColor(srgbRed: 0.07, green: 0.07, blue: 0.09, alpha: 1),
    ending: NSColor(srgbRed: 0.17, green: 0.13, blue: 0.11, alpha: 1)
)!.draw(in: canvas, angle: 20)

icon.draw(in: NSRect(x: 88, y: 152, width: 336, height: 336))

func draw(_ text: String, x: CGFloat, y: CGFloat, size: CGFloat, weight: NSFont.Weight, white: CGFloat) {
    text.draw(at: NSPoint(x: x, y: y), withAttributes: [
        .font: NSFont.systemFont(ofSize: size, weight: weight),
        .foregroundColor: NSColor(white: white, alpha: 1),
    ])
}

draw("FlareBar", x: 468, y: 338, size: 112, weight: .bold, white: 1)
draw("Cloudflare Pages in your macOS menu bar", x: 472, y: 276, size: 37, weight: .medium, white: 0.86)
draw("Status at a glance  ·  Drag a folder to deploy  ·  Roll back in a click", x: 472, y: 214, size: 23, weight: .regular, white: 0.6)

NSGraphicsContext.restoreGraphicsState()
guard let png = rep.representation(using: .png, properties: [:]) else {
    FileHandle.standardError.write(Data("error: PNG encoding failed\n".utf8))
    exit(1)
}
try png.write(to: URL(fileURLWithPath: arguments[2]))
print("wrote \(arguments[2]) (\(width)x\(height))")
