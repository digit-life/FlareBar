import Foundation

// MARK: - 部署时间线（Phase 1b 纯函数，NSPanel 渲染输入）

public enum DeploymentTimeline {
    /// 详情面板时间线可见 stage：完整渲染 `stages[]`（含名为 queued 的首个阶段）；
    /// 直传部署（trigger.type == "ad_hoc"）折叠从未运行的 stage——实测其 clone_repo/build
    /// 恒为 idle（status 枚举里没有 skipped 值，见 Phase 0 §4），渲染出来是五行假流水。
    /// 折叠后为空（如刚创建全部 idle）时回退完整列表，保证时间线不空白。
    public static func visibleStages(stages: [Stage]?, triggerType: String?) -> [Stage] {
        guard let stages, !stages.isEmpty else { return [] }
        if triggerType == "ad_hoc" {
            let ran = stages.filter { $0.status != .idle && $0.status != .skipped }
            if !ran.isEmpty { return ran }
        }
        return stages
    }

    /// stage 耗时文案。已结束 = ended-started；进行中 = now-started；无时间戳 = nil。
    /// 分钟/秒都向下取整（90s 是 1m30s，不能进位成 2m30s）。
    public static func durationText(of stage: Stage, now: Date = .now) -> String? {
        guard let started = stage.startedOn else { return nil }
        let end = stage.endedOn ?? now
        let total = Int(max(0, end.timeIntervalSince(started)))
        if total < 60 { return "\(total)s" }
        return "\(total / 60)m\(total % 60)s"
    }
}

// MARK: - 相对时间文案

/// 列表 / 时间线 / 头部刷新时间共用的相对时间文案。
/// 视图按分钟节拍重新求值（`TimelineView(.everyMinute)`）并把节拍时刻作为 `now` 传进来：
/// SwiftUI 的 `Text(date, format: .relative…)` 对同一个 (date, format) 只格式化一次，常驻面板里会停在旧值。
public enum RelativeTime {
    /// 不到一分钟（含时间戳比本机时钟略快的情况）统一显示「now」的本地化形式：
    /// 标签一分钟才刷新一次，秒级读数必然滞后。其余严格以传入的 `now` 为基准格式化，
    /// 避免 `TimelineView(.everyMinute)` 提供的整分钟 `context.date` 落后于 `Date.now` 时误报「N 秒前」。
    public static func text(for date: Date, now: Date = .now) -> String {
        let anchor = now.timeIntervalSince(date) < 60 ? now : date
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        return formatter.localizedString(for: anchor, relativeTo: now)
    }

    /// 紧凑相对时间（用于项目行与部署卡右上角等宽时间读数，如 `4 min. ago` / `2 hr. ago`）。
    public static func compactText(for date: Date, now: Date = .now) -> String {
        let anchor = now.timeIntervalSince(date) < 60 ? now : date
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: anchor, relativeTo: now)
    }
}

// MARK: - Worst-status 聚合

/// 菜单栏聚合点状态。排序：red > orange > green > neutral。
/// `blocked` 是凭据阻断（无 token / 全部失效），不参与部署聚合，呈现为灰。
public enum HealthStatus: Int, Sendable, Hashable, Comparable {
    case blocked = -1
    case neutral = 0
    case green = 1
    case orange = 2
    case red = 3

    public static func < (lhs: HealthStatus, rhs: HealthStatus) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// 单个 stage 状态 → 颜色语义（worst-status 与详情面板行/时间线共用同一映射）。
    /// failure=红，active=橙（queued stage 的 status 即 active），success=绿，其余中性。
    public init(stageStatus: StageStatus?) {
        switch stageStatus {
        case .failure: self = .red
        case .active: self = .orange
        case .success: self = .green
        case .idle, .canceled, .skipped, .unknown, .none: self = .neutral
        }
    }
}

public enum WorstStatus {
    /// 单项目状态：只按该项目最新生产部署（canonical_deployment）的 latest_stage.status。
    /// 无生产部署 → neutral。
    public static func status(of project: PagesProject?) -> HealthStatus {
        HealthStatus(stageStatus: project?.canonicalDeployment?.latestStage?.status)
    }

    /// 跨项目聚合：取 worst。空列表 → neutral（灰点）。
    public static func worst<S: Sequence>(_ statuses: S) -> HealthStatus where S.Element == HealthStatus {
        statuses.max() ?? .neutral
    }

    public static func worst(over projects: some Sequence<PagesProject>) -> HealthStatus {
        worst(projects.map { status(of: $0) })
    }
}
