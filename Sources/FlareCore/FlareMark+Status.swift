import AppKit

extension FlareMark {
    /// 菜单栏 / 面板头部图标：火焰用 `appearance` 下的 labelColor（深浅色菜单栏自适应），内芯填部署状态色。
    /// 不用 template：template 会把状态色一并染成单色。appearance 变化时调用方需重建图像。
    public static func statusImage(status: HealthStatus, appearance: NSAppearance, side: CGFloat = 18) -> NSImage {
        statusImage(fill: nsColor(status), appearance: appearance, side: side)
    }

    public static func nsColor(_ status: HealthStatus) -> NSColor {
        switch status {
        case .red: return .systemRed
        case .orange: return .systemOrange
        case .green: return .systemGreen
        case .neutral, .blocked: return .systemGray
        }
    }
}
