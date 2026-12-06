import SwiftUI
import WidgetKit
import FlareWidgetShared

/// macOS 桌面 WidgetKit 视图（方向 A · Tahoe Glass Utility）。
/// - 不修改 `WidgetProjectSnapshot (version: 1)` schema。
/// - 底部 host 严格读取 `project.url?.host()`；失败卡片 `Inspect ↗` 深链至 `ProjectReference.url`。
/// - 完整覆盖全部 5 种 `ProjectEntry.content` 与 `isStale`。
struct ProjectWidgetView: View {
    var entry: ProjectEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            switch entry.content {
            case .needsConfiguration:
                stateCard(
                    kicker: "NEEDS CONFIG",
                    title: "Edit the widget to pick a project",
                    footer: "Right-click → Edit Widget",
                    accentFooter: false
                )
                .widgetURL(URL(string: "flarebar://open"))

            case .snapshotUnavailable:
                stateCard(
                    kicker: "NO SNAPSHOT",
                    title: "Open FlareBar to sync projects",
                    footer: "flarebar://open",
                    accentFooter: true
                )
                .widgetURL(URL(string: "flarebar://open"))

            case .projectUnavailable:
                stateCard(
                    kicker: "MISSING",
                    title: "The project is unavailable; pick another one",
                    footer: "Edit widget to rebind",
                    accentFooter: false
                )
                .widgetURL(URL(string: "flarebar://open"))

            case .tokenInvalid:
                tokenInvalidCard
                    .widgetURL(URL(string: "flarebar://open"))

            case .status(let account, let project, let isStale):
                statusCard(account: account, project: project, isStale: isStale)
                    .widgetURL(ProjectReference(accountID: account.id, projectID: project.id).url)
            }
        }
        .containerBackground(for: .widget) {
            if colorScheme == .dark {
                Color(red: 0.133, green: 0.145, blue: 0.173) // #22252C
            } else {
                Color(red: 0.985, green: 0.988, blue: 0.995)
            }
        }
    }

    // MARK: - 正常项目状态卡（systemSmall & systemMedium）

    @ViewBuilder
    private func statusCard(
        account: WidgetAccountSnapshot,
        project: WidgetProjectSnapshot,
        isStale: Bool
    ) -> some View {
        if family == .systemMedium {
            mediumStatusCard(account: account, project: project, isStale: isStale)
        } else {
            smallStatusCard(account: account, project: project, isStale: isStale)
        }
    }

    private func mediumStatusCard(
        account: WidgetAccountSnapshot,
        project: WidgetProjectSnapshot,
        isStale: Bool
    ) -> some View {
        let projectDeepLink = ProjectReference(accountID: account.id, projectID: project.id).url
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 7) {
                WidgetFlareMark(tint: project.status.tint)
                    .frame(width: 20, height: 20)
                Text(project.name)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                statusPill(for: project.status)
            }

            HStack(spacing: 6) {
                Text(account.name)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                productionChip
            }

            Divider()
                .opacity(0.45)

            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .leading, spacing: 2.5) {
                    if let updated = project.deploymentUpdatedAt {
                        Text("Deployed \(updated, format: .relative(presentation: .named))")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    if isStale {
                        staleChip
                    } else if let refreshed = account.refreshedAt {
                        Text("Synced \(refreshed, format: .relative(presentation: .named))")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    if project.status == .failure {
                        Text("Build failed · Opens detail panel")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(statusForeground(.failure))
                            .lineLimit(1)
                    } else if let host = project.url?.host() {
                        Text(host)
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // 失败卡片深链详情面板（不跳失效 project.url）；非失败卡片在有 url 时直达部署链接
                if project.status == .failure {
                    Link(destination: projectDeepLink) {
                        HStack(spacing: 3) {
                            Text("Inspect")
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 9.5, weight: .bold))
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(statusForeground(.failure))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(statusSoftFill(.failure), in: Capsule())
                        .overlay(Capsule().strokeBorder(statusForeground(.failure).opacity(0.32), lineWidth: 0.75))
                        .fixedSize()
                    }
                } else if let url = project.url {
                    Link(destination: url) {
                        HStack(spacing: 3) {
                            Text("Visit")
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 9.5, weight: .bold))
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(emberColor, in: Capsule())
                        .fixedSize()
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func smallStatusCard(
        account: WidgetAccountSnapshot,
        project: WidgetProjectSnapshot,
        isStale: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 4) {
                WidgetFlareMark(tint: project.status.tint)
                    .frame(width: 18, height: 18)
                Spacer(minLength: 4)
                statusPill(for: project.status)
            }

            Text(project.name)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.primary)
                .lineLimit(1)

            productionChip

            Spacer(minLength: 2)

            if let updated = project.deploymentUpdatedAt {
                Text("Deployed \(updated, format: .relative(presentation: .named))")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }

            if isStale {
                staleChip
            } else if let refreshed = account.refreshedAt {
                Text("Synced \(refreshed, format: .relative(presentation: .named))")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - 引导 / 缺失空态卡片

    private func stateCard(
        kicker: LocalizedStringResource,
        title: LocalizedStringResource,
        footer: LocalizedStringResource,
        accentFooter: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                WidgetFlareMark(tint: .idle)
                    .frame(width: 16, height: 16)
                    .padding(5)
                    .background(neutralChipFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                Text(kicker)
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .tracking(0.5)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 2)

            Text(footer)
                .font(.system(size: 10, weight: .medium, design: accentFooter ? .monospaced : .default))
                .foregroundStyle(accentFooter ? emberColor : Color.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - 凭据失效恢复卡（.tokenInvalid）

    private var tokenInvalidCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                WidgetFlareMark(tint: .idle)
                    .frame(width: 16, height: 16)
                    .padding(6)
                    .background(statusSoftFill(.failure), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                if family == .systemMedium {
                    Text("Credentials are stale")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text("TOKEN INVALID")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(statusForeground(.failure))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(statusSoftFill(.failure), in: Capsule())
                    .overlay(Capsule().strokeBorder(statusForeground(.failure).opacity(0.32), lineWidth: 0.75))
                    .fixedSize()
            }

            if family == .systemSmall {
                Text("Credentials are stale; open FlareBar")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Open FlareBar to update your Cloudflare API token and resume syncing.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 2)

            if family == .systemMedium {
                HStack {
                    Text("flarebar://open")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.tertiary)
                    Spacer()
                    HStack(spacing: 3) {
                        Text("Open FlareBar")
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 9.5, weight: .bold))
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(emberColor, in: Capsule())
                    .fixedSize()
                }
            } else {
                Text("flarebar://open")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(emberColor)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - 视觉微件

    private var productionChip: some View {
        Text("Production")
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(neutralChipFill, in: Capsule())
            .fixedSize()
    }

    private var staleChip: some View {
        HStack(spacing: 3) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 9))
            Text("Data may be stale")
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(statusForeground(.active))
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(statusSoftFill(.active), in: Capsule())
        .overlay(Capsule().strokeBorder(statusForeground(.active).opacity(0.3), lineWidth: 0.75))
        .fixedSize()
    }

    private func statusPill(for status: WidgetDeploymentStatus) -> some View {
        let label: String = switch status {
        case .success: String(localized: "LIVE")
        case .active: String(localized: "BUILDING")
        case .failure: String(localized: "FAILED")
        default: status.label.uppercased()
        }
        let fg = statusForeground(status.tint)
        let bg = statusSoftFill(status.tint)
        return Text(label)
            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
            .tracking(0.4)
            .foregroundStyle(fg)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(bg, in: Capsule())
            .overlay(Capsule().strokeBorder(fg.opacity(0.28), lineWidth: 0.75))
            .fixedSize()
    }

    // MARK: - Tahoe Widget 色板

    private var emberColor: Color {
        colorScheme == .dark
            ? Color(red: 1.000, green: 0.478, blue: 0.184) // #FF7A2F
            : Color(red: 0.918, green: 0.345, blue: 0.047) // #EA580C
    }

    private var neutralChipFill: Color {
        colorScheme == .dark
            ? Color(red: 0.165, green: 0.180, blue: 0.216)
            : Color(red: 0.957, green: 0.965, blue: 0.976)
    }

    private func statusForeground(_ tint: WidgetStatusTint) -> Color {
        switch tint {
        case .success:
            return colorScheme == .dark
                ? Color(red: 0.188, green: 0.820, blue: 0.345) // #30D158
                : Color(red: 0.086, green: 0.639, blue: 0.290) // #16A34A
        case .active:
            return colorScheme == .dark
                ? Color(red: 1.000, green: 0.624, blue: 0.039) // #FF9F0A
                : Color(red: 0.851, green: 0.467, blue: 0.024) // #D97706
        case .failure:
            return colorScheme == .dark
                ? Color(red: 1.000, green: 0.271, blue: 0.227) // #FF453A
                : Color(red: 0.863, green: 0.149, blue: 0.149) // #DC2626
        case .idle:
            return colorScheme == .dark
                ? Color(red: 0.557, green: 0.557, blue: 0.576) // #8E8E93
                : Color(red: 0.420, green: 0.447, blue: 0.502) // #6B7280
        }
    }

    private func statusSoftFill(_ tint: WidgetStatusTint) -> Color {
        switch tint {
        case .success:
            return colorScheme == .dark
                ? Color(red: 0.075, green: 0.200, blue: 0.133) // #133322
                : Color(red: 0.863, green: 0.988, blue: 0.906) // #DCFCE7
        case .active:
            return colorScheme == .dark
                ? Color(red: 0.212, green: 0.157, blue: 0.071) // #362812
                : Color(red: 0.996, green: 0.953, blue: 0.780) // #FEF3C7
        case .failure:
            return colorScheme == .dark
                ? Color(red: 0.220, green: 0.094, blue: 0.102) // #38181A
                : Color(red: 0.996, green: 0.886, blue: 0.886) // #FEE2E2
        case .idle:
            return neutralChipFill
        }
    }
}

// MARK: - Widget 端轻量 FlareMark 矢量（与 FlareCore.FlareMark 几何一致，不依赖 FlareCore）

private struct WidgetFlareMark: View {
    let tint: WidgetStatusTint
    @Environment(\.colorScheme) private var colorScheme

    private var coreColor: Color {
        switch tint {
        case .success:
            return colorScheme == .dark
                ? Color(red: 0.188, green: 0.820, blue: 0.345)
                : Color(red: 0.086, green: 0.639, blue: 0.290)
        case .active:
            return colorScheme == .dark
                ? Color(red: 1.000, green: 0.624, blue: 0.039)
                : Color(red: 0.851, green: 0.467, blue: 0.024)
        case .failure:
            return colorScheme == .dark
                ? Color(red: 1.000, green: 0.271, blue: 0.227)
                : Color(red: 0.863, green: 0.149, blue: 0.149)
        case .idle:
            return colorScheme == .dark
                ? Color(red: 0.557, green: 0.557, blue: 0.576)
                : Color(red: 0.420, green: 0.447, blue: 0.502)
        }
    }

    var body: some View {
        Canvas { context, size in
            let side = min(size.width, size.height)
            let rect = CGRect(x: side * 0.12, y: side * 0.02, width: side * 0.76, height: side * 0.94)
            let flame = Self.flamePath(in: rect)
            let cutout = Self.corePath(in: rect, scale: 1)
            let inner = Self.corePath(in: rect, scale: 0.8)

            var combined = flame
            combined.addPath(cutout)
            context.fill(combined, with: .foreground, style: FillStyle(eoFill: true))
            context.fill(inner, with: .color(coreColor))
        }
        .accessibilityHidden(true)
    }

    /// SwiftUI Canvas y 向下，将 FlareMark (y 向上) 翻转映射。
    private static func pt(_ x: CGFloat, _ yUp: CGFloat, in rect: CGRect) -> CGPoint {
        CGPoint(x: rect.minX + x * rect.width, y: rect.minY + (1 - yUp) * rect.height)
    }

    private static func flamePath(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: pt(0.50, 0.00, in: rect))
        path.addCurve(to: pt(0.92, 0.38, in: rect), control1: pt(0.76, 0.00, in: rect), control2: pt(0.92, 0.17, in: rect))
        path.addCurve(to: pt(0.56, 1.00, in: rect), control1: pt(0.92, 0.66, in: rect), control2: pt(0.66, 0.80, in: rect))
        path.addCurve(to: pt(0.34, 0.60, in: rect), control1: pt(0.54, 0.80, in: rect), control2: pt(0.44, 0.68, in: rect))
        path.addCurve(to: pt(0.24, 0.76, in: rect), control1: pt(0.28, 0.66, in: rect), control2: pt(0.24, 0.70, in: rect))
        path.addCurve(to: pt(0.08, 0.38, in: rect), control1: pt(0.12, 0.66, in: rect), control2: pt(0.08, 0.52, in: rect))
        path.addCurve(to: pt(0.50, 0.00, in: rect), control1: pt(0.08, 0.17, in: rect), control2: pt(0.24, 0.00, in: rect))
        path.closeSubpath()
        return path
    }

    private static func corePath(in rect: CGRect, scale: CGFloat) -> Path {
        var path = Path()
        path.move(to: pt(0.50, 0.12, in: rect))
        path.addCurve(to: pt(0.72, 0.34, in: rect), control1: pt(0.64, 0.12, in: rect), control2: pt(0.72, 0.22, in: rect))
        path.addCurve(to: pt(0.52, 0.66, in: rect), control1: pt(0.72, 0.48, in: rect), control2: pt(0.58, 0.56, in: rect))
        path.addCurve(to: pt(0.28, 0.34, in: rect), control1: pt(0.44, 0.54, in: rect), control2: pt(0.28, 0.48, in: rect))
        path.addCurve(to: pt(0.50, 0.12, in: rect), control1: pt(0.28, 0.22, in: rect), control2: pt(0.36, 0.12, in: rect))
        path.closeSubpath()
        if scale != 1 {
            let center = pt(0.50, 0.37, in: rect)
            let transform = CGAffineTransform(translationX: center.x, y: center.y)
                .scaledBy(x: scale, y: scale)
                .translatedBy(x: -center.x, y: -center.y)
            return path.applying(transform)
        }
        return path
    }
}
