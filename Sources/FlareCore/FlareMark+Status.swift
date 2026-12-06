import AppKit

extension FlareMark {
    /// 菜单栏 / 面板头部图标：火焰用 `appearance` 下的 labelColor（深浅色菜单栏自适应），内芯填部署状态色。
    /// 不用 template：template 会把状态色一并染成单色。appearance 变化时调用方需重建图像。
    public static func statusImage(status: HealthStatus, appearance: NSAppearance, side: CGFloat = 18) -> NSImage {
        statusImage(fill: nsColor(status), appearance: appearance, side: side)
    }

    /// Tahoe 语义状态色（深浅色外观自适应）：
    /// Live #16A34A / #30D158，Building #D97706 / #FF9F0A，Failed #DC2626 / #FF453A，Idle #6B7280 / #8E8E93。
    public static func nsColor(_ status: HealthStatus) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            switch status {
            case .green:
                return isDark
                    ? NSColor(srgbRed: 0.188, green: 0.820, blue: 0.345, alpha: 1) // #30D158
                    : NSColor(srgbRed: 0.086, green: 0.639, blue: 0.290, alpha: 1) // #16A34A
            case .orange:
                return isDark
                    ? NSColor(srgbRed: 1.000, green: 0.624, blue: 0.039, alpha: 1) // #FF9F0A
                    : NSColor(srgbRed: 0.851, green: 0.467, blue: 0.024, alpha: 1) // #D97706
            case .red:
                return isDark
                    ? NSColor(srgbRed: 1.000, green: 0.271, blue: 0.227, alpha: 1) // #FF453A
                    : NSColor(srgbRed: 0.863, green: 0.149, blue: 0.149, alpha: 1) // #DC2626
            case .neutral, .blocked:
                return isDark
                    ? NSColor(srgbRed: 0.557, green: 0.557, blue: 0.576, alpha: 1) // #8E8E93
                    : NSColor(srgbRed: 0.420, green: 0.447, blue: 0.502, alpha: 1) // #6B7280
            }
        }
    }
}
