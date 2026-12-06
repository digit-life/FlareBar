import AppKit
import SwiftUI
import FlareCore

// MARK: - Tahoe Glass Utility Design Tokens (Direction A)
// 双平面材质架构：
// - Plane 1 (Liquid Glass Chrome)：外框、胶囊、分段控件、底栏按钮
// - Plane 2 (Opaque Semantic Surfaces)：项目列表卡片、部署时间线卡片、设置分组卡片、暗黑日志终端
// 严禁玻璃叠玻璃。

enum TahoeColor {
    // MARK: Brand
    static let brandEmber = adaptive(light: 0xEA580C, dark: 0xFF7A2F)
    static let brandEmberSoft = adaptive(light: 0xFFF3EB, dark: 0x362015)
    static let brandEmberBorder = adaptive(light: 0xEA580C, lightAlpha: 0.30, dark: 0xFF7A2F, darkAlpha: 0.36)

    // MARK: Status
    static let statusLive = adaptive(light: 0x16A34A, dark: 0x30D158)
    static let statusLiveSoft = adaptive(light: 0xDCFCE7, dark: 0x133322)
    static let statusLiveBorder = adaptive(light: 0x16A34A, lightAlpha: 0.25, dark: 0x30D158, darkAlpha: 0.30)

    static let statusBuilding = adaptive(light: 0xD97706, dark: 0xFF9F0A)
    static let statusBuildingSoft = adaptive(light: 0xFEF3C7, dark: 0x362812)
    static let statusBuildingBorder = adaptive(light: 0xD97706, lightAlpha: 0.28, dark: 0xFF9F0A, darkAlpha: 0.32)

    static let statusFailed = adaptive(light: 0xDC2626, dark: 0xFF453A)
    static let statusFailedSoft = adaptive(light: 0xFEE2E2, dark: 0x38181A)
    static let statusFailedBorder = adaptive(light: 0xDC2626, lightAlpha: 0.28, dark: 0xFF453A, darkAlpha: 0.34)

    static let statusPreview = adaptive(light: 0x2563EB, dark: 0x60A5FA)
    static let statusPreviewSoft = adaptive(light: 0xEFF6FF, dark: 0x172554)
    static let statusPreviewBorder = adaptive(light: 0x2563EB, lightAlpha: 0.22, dark: 0x60A5FA, darkAlpha: 0.28)

    static let statusIdle = adaptive(light: 0x6B7280, dark: 0x8E8E93)
    static let statusIdleSoft = adaptive(light: 0xF3F4F6, dark: 0x2A2D33)

    // MARK: Glass (Plane 1)
    static let glassShell = adaptive(light: 0xFFFFFF, lightAlpha: 0.76, dark: 0x1A1D24, darkAlpha: 0.80)
    static let glassShellOpaque = adaptive(light: 0xF5F6F9, dark: 0x1A1D24)
    static let glassRim = adaptive(light: 0xFFFFFF, lightAlpha: 0.91, dark: 0xFFFFFF, darkAlpha: 0.16)
    static let glassCapsule = adaptive(light: 0xFFFFFF, lightAlpha: 0.73, dark: 0xFFFFFF, darkAlpha: 0.11)
    static let glassCapsuleBorder = adaptive(light: 0x000000, lightAlpha: 0.08, dark: 0xFFFFFF, darkAlpha: 0.14)
    static let segmentedTrack = adaptive(light: 0xE5E8F0, lightAlpha: 0.65, dark: 0xFFFFFF, darkAlpha: 0.08)
    static let segmentedThumb = adaptive(light: 0xFFFFFF, lightAlpha: 0.96, dark: 0x323744, darkAlpha: 0.96)

    // MARK: Surface (Plane 2 — Opaque)
    static let surfaceCard = adaptive(light: 0xFFFFFF, lightAlpha: 0.96, dark: 0x22252C, darkAlpha: 0.97)
    static let surfaceCardOpaque = adaptive(light: 0xFFFFFF, dark: 0x22252C)
    static let surfaceCardBorder = adaptive(light: 0x000000, lightAlpha: 0.06, dark: 0xFFFFFF, darkAlpha: 0.08)
    static let surfaceElevated = adaptive(light: 0xF4F6F9, dark: 0x2A2E37)
    static let surfaceRowHover = adaptive(light: 0xF2F4F8, dark: 0x2C313B)
    static let surfaceRowFocus = adaptive(light: 0xFFF5EE, dark: 0x33241B)
    static let surfaceTerminalWell = Color(srgbHex: 0x13151A)
    static let surfaceTerminalBorder = Color(srgbHex: 0xFFFFFF, alpha: 0.10)
    static let surfaceSeparator = adaptive(light: 0x000000, lightAlpha: 0.06, dark: 0xFFFFFF, darkAlpha: 0.08)

    // MARK: Ink
    static let inkPrimary = adaptive(light: 0x111318, dark: 0xF5F7FA)
    static let inkSecondary = adaptive(light: 0x5A6270, dark: 0x9DA5B4)
    static let inkTertiary = adaptive(light: 0x868F9E, dark: 0x6E7787)
    static let inkTerminalText = Color(srgbHex: 0xD8DEE9)
    static let inkTerminalError = Color(srgbHex: 0xFF6B6B)
    static let inkTerminalMuted = Color(srgbHex: 0x6E7788)

    // MARK: HealthStatus 映射
    static func status(_ status: HealthStatus) -> Color {
        switch status {
        case .green: return statusLive
        case .orange: return statusBuilding
        case .red: return statusFailed
        case .neutral, .blocked: return statusIdle
        }
    }

    static func statusSoft(_ status: HealthStatus) -> Color {
        switch status {
        case .green: return statusLiveSoft
        case .orange: return statusBuildingSoft
        case .red: return statusFailedSoft
        case .neutral, .blocked: return statusIdleSoft
        }
    }

    private static func adaptive(
        light: UInt32,
        lightAlpha: CGFloat = 1,
        dark: UInt32,
        darkAlpha: CGFloat = 1
    ) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light
            let alpha = isDark ? darkAlpha : lightAlpha
            return NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: alpha
            )
        })
    }
}

private extension Color {
    init(srgbHex hex: UInt32, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha
        )
    }
}

// MARK: - Plane 1 Liquid Glass & Plane 2 Opaque Modifiers

struct FlareGlassShellModifier: ViewModifier {
    var cornerRadius: CGFloat = 18
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if reduceTransparency {
            content
                .background(TahoeColor.glassShellOpaque, in: shape)
                .overlay(shape.strokeBorder(TahoeColor.surfaceCardBorder, lineWidth: 1))
        } else if #available(macOS 26.0, *) {
            content
                .background(TahoeColor.glassShell.opacity(0.45), in: shape)
                .glassEffect(.regular, in: shape)
                .overlay(shape.strokeBorder(TahoeColor.glassRim, lineWidth: 1))
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .background(TahoeColor.glassShell.opacity(0.35), in: shape)
                .overlay(shape.strokeBorder(TahoeColor.glassRim, lineWidth: 1))
        }
    }
}

struct FlareGlassCapsuleModifier: ViewModifier {
    var interactive: Bool = true
    var fillOverride: Color? = nil
    var borderOverride: Color? = nil
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if let fillOverride {
            content
                .background(fillOverride, in: Capsule())
                .overlay(Capsule().strokeBorder(borderOverride ?? TahoeColor.glassCapsuleBorder, lineWidth: 1))
        } else if reduceTransparency {
            content
                .background(TahoeColor.surfaceElevated, in: Capsule())
                .overlay(Capsule().strokeBorder(borderOverride ?? TahoeColor.glassCapsuleBorder, lineWidth: 1))
        } else if #available(macOS 26.0, *) {
            content
                .background(TahoeColor.glassCapsule.opacity(0.55), in: Capsule())
                .glassEffect(interactive ? .regular.interactive() : .regular, in: .capsule)
                .overlay(Capsule().strokeBorder(borderOverride ?? TahoeColor.glassCapsuleBorder, lineWidth: 1))
        } else {
            content
                .background(.regularMaterial, in: Capsule())
                .background(TahoeColor.glassCapsule.opacity(0.4), in: Capsule())
                .overlay(Capsule().strokeBorder(borderOverride ?? TahoeColor.glassCapsuleBorder, lineWidth: 1))
        }
    }
}

struct FlareGlassCircleModifier: ViewModifier {
    var size: CGFloat = 26
    var interactive: Bool = true
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let base = content.frame(width: size, height: size)
        if reduceTransparency {
            base
                .background(TahoeColor.surfaceElevated, in: Circle())
                .overlay(Circle().strokeBorder(TahoeColor.glassCapsuleBorder, lineWidth: 1))
        } else if #available(macOS 26.0, *) {
            base
                .background(TahoeColor.glassCapsule.opacity(0.55), in: Circle())
                .glassEffect(interactive ? .regular.interactive() : .regular, in: .circle)
                .overlay(Circle().strokeBorder(TahoeColor.glassCapsuleBorder, lineWidth: 1))
        } else {
            base
                .background(.regularMaterial, in: Circle())
                .overlay(Circle().strokeBorder(TahoeColor.glassCapsuleBorder, lineWidth: 1))
        }
    }
}

struct FlarePlane2CardModifier: ViewModifier {
    var cornerRadius: CGFloat = 14
    var fill: Color? = nil
    var border: Color? = nil
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let cardFill = fill ?? (reduceTransparency ? TahoeColor.surfaceCardOpaque : TahoeColor.surfaceCard)
        content
            .background(cardFill, in: shape)
            .overlay(shape.strokeBorder(border ?? TahoeColor.surfaceCardBorder, lineWidth: 1))
    }
}

extension View {
    func flareGlassShell(cornerRadius: CGFloat = 18) -> some View {
        modifier(FlareGlassShellModifier(cornerRadius: cornerRadius))
    }

    func flareGlassCapsule(
        interactive: Bool = true,
        fill: Color? = nil,
        border: Color? = nil
    ) -> some View {
        modifier(FlareGlassCapsuleModifier(interactive: interactive, fillOverride: fill, borderOverride: border))
    }

    func flareGlassCircle(size: CGFloat = 26, interactive: Bool = true) -> some View {
        modifier(FlareGlassCircleModifier(size: size, interactive: interactive))
    }

    func flarePlane2Card(cornerRadius: CGFloat = 14, fill: Color? = nil, border: Color? = nil) -> some View {
        modifier(FlarePlane2CardModifier(cornerRadius: cornerRadius, fill: fill, border: border))
    }
}

// MARK: - 原子 UI 组件

/// 状态圆点：Building / Failed 附带柔和外晕，提高远视扫读速度。
struct TahoeStatusDot: View {
    let status: HealthStatus
    var size: CGFloat = 9

    private var showsHalo: Bool {
        status == .orange || status == .red
    }

    var body: some View {
        ZStack {
            if showsHalo {
                Circle()
                    .fill(TahoeColor.status(status).opacity(0.22))
                    .frame(width: size + 7, height: size + 7)
            }
            Circle()
                .fill(TahoeColor.status(status))
                .frame(width: size, height: size)
        }
        .frame(width: size + 7, height: size + 7)
    }
}

/// 语义状态 / 来源胶囊（不写死宽度，留足中英文本地化余量）。
struct TahoePill: View {
    enum Style {
        case live
        case building
        case failed
        case direct
        case preview
        case neutral
        case ember
    }

    let text: String
    let style: Style
    var uppercase: Bool = true
    var monospaced: Bool = false

    private var foreground: Color {
        switch style {
        case .live: TahoeColor.statusLive
        case .building: TahoeColor.statusBuilding
        case .failed: TahoeColor.statusFailed
        case .direct, .ember: TahoeColor.brandEmber
        case .preview: TahoeColor.statusPreview
        case .neutral: TahoeColor.inkSecondary
        }
    }

    private var background: Color {
        switch style {
        case .live: TahoeColor.statusLiveSoft
        case .building: TahoeColor.statusBuildingSoft
        case .failed: TahoeColor.statusFailedSoft
        case .direct, .ember: TahoeColor.brandEmberSoft
        case .preview: TahoeColor.statusPreviewSoft
        case .neutral: TahoeColor.surfaceElevated
        }
    }

    private var border: Color {
        switch style {
        case .live: TahoeColor.statusLiveBorder
        case .building: TahoeColor.statusBuildingBorder
        case .failed: TahoeColor.statusFailedBorder
        case .direct, .ember: TahoeColor.brandEmberBorder
        case .preview: TahoeColor.statusPreviewBorder
        case .neutral: TahoeColor.surfaceCardBorder
        }
    }

    var body: some View {
        Text(uppercase ? text.uppercased() : text)
            .font(monospaced
                  ? .system(size: 10, weight: .semibold, design: .monospaced)
                  : .system(size: 10, weight: .semibold))
            .tracking(uppercase ? 0.4 : 0)
            .foregroundStyle(foreground)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(background, in: Capsule())
            .overlay(Capsule().strokeBorder(border, lineWidth: 0.75))
            .fixedSize()
    }
}

/// 等宽键帽（`⌘R`、`⌘,`、`⌘Q`、`⌘[`、`⌃⌥F`）。
struct TahoeKeyCap: View {
    let text: String
    var compact: Bool = false

    var body: some View {
        Text(text)
            .font(.system(size: compact ? 10 : 10.5, weight: .medium, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(TahoeColor.inkSecondary)
            .padding(.horizontal, compact ? 5 : 6)
            .padding(.vertical, compact ? 1.5 : 2)
            .background(TahoeColor.surfaceElevated, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(TahoeColor.glassCapsuleBorder, lineWidth: 0.75)
            )
            .fixedSize()
    }
}

/// 分组大写等宽标签（如 `ACME INC` + 右侧数量）。
struct TahoeSectionKicker<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: () -> Trailing

    init(_ title: String, @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }) {
        self.title = title
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .tracking(0.6)
                .foregroundStyle(TahoeColor.inkSecondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            trailing()
        }
        .padding(.horizontal, 2)
    }
}

/// 全宽 32pt Tahoe Liquid Glass 分段控件（无冗余外置标签，遵循 Reduce Motion）。
struct TahoeSegmentedControl<Option: Hashable>: View {
    struct Item: Identifiable {
        let value: Option
        let title: String
        var id: Option { value }
    }

    let items: [Item]
    @Binding var selection: Option
    var accessibilityLabel: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        HStack(spacing: 3) {
            ForEach(items) { item in
                let active = selection == item.value
                Button {
                    if reduceMotion {
                        selection = item.value
                    } else {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            selection = item.value
                        }
                    }
                } label: {
                    Text(item.title)
                        .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? TahoeColor.inkPrimary : TahoeColor.inkSecondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .frame(height: 26)
                        .background {
                            if active {
                                Capsule()
                                    .fill(TahoeColor.segmentedThumb)
                                    .overlay(Capsule().strokeBorder(TahoeColor.glassCapsuleBorder, lineWidth: 0.75))
                                    .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? [.isSelected] : [])
            }
        }
        .padding(3)
        .frame(height: 32)
        .background(
            reduceTransparency ? TahoeColor.surfaceElevated : TahoeColor.segmentedTrack,
            in: Capsule()
        )
        .overlay(Capsule().strokeBorder(TahoeColor.glassCapsuleBorder, lineWidth: 0.75))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
    }
}

/// 主要 Ember 实体操作按钮（也可切换为危险 crimson 态）。
struct TahoePrimaryButton: View {
    let title: String
    var destructive: Bool = false
    var fullWidth: Bool = false
    var disabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(height: 32)
                .frame(maxWidth: fullWidth ? .infinity : nil)
                .background(
                    (destructive ? TahoeColor.statusFailed : TahoeColor.brandEmber)
                        .opacity(disabled ? 0.45 : 1),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}

/// 辅助实体按钮（Cancel、Choose…、Roll back… 等）。
struct TahoeSecondaryButton: View {
    let title: String
    var systemImage: String? = nil
    var tint: Color = TahoeColor.inkPrimary
    var fill: Color = TahoeColor.surfaceElevated
    var border: Color = TahoeColor.glassCapsuleBorder
    var height: CGFloat = 28
    var disabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 10.5, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(tint.opacity(disabled ? 0.45 : 1))
            .padding(.horizontal, 10)
            .frame(height: height)
            .background(fill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(border, lineWidth: 0.75)
            )
            .fixedSize()
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}
