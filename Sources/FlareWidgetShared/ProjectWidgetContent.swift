import Foundation

public enum ProjectStatusWidget {
    public static let kind = "com.flarebar.app.project-status"
}

/// Provider 时间线的构造计划：过期条目时刻 + 下次请求时刻。
public struct WidgetTimelinePlan: Equatable, Sendable {
    /// 过期时刻条目（`refreshedAt + staleInterval`）；已过期或无刷新时间则 nil。
    public var staleAt: Date?
    /// WidgetKit 下次请求 timeline 的时刻。
    public var refreshAfter: Date
}

public enum ProjectWidgetContent: Equatable, Sendable {
    case needsConfiguration
    case snapshotUnavailable
    case tokenInvalid
    case projectUnavailable
    case status(account: WidgetAccountSnapshot, project: WidgetProjectSnapshot, isStale: Bool)

    public static func resolve(
        reference: ProjectReference?,
        snapshot: Result<WidgetSnapshot, Error>,
        at date: Date
    ) -> ProjectWidgetContent {
        guard let reference else { return .needsConfiguration }
        switch snapshot {
        case .failure:
            return .snapshotUnavailable
        case .success(let snapshot):
            guard let account = snapshot.accounts.first(where: { $0.id == reference.accountID }) else {
                return .projectUnavailable
            }
            if account.tokenInvalid {
                return .tokenInvalid
            }
            guard let project = account.projects.first(where: { $0.id == reference.projectID }) else {
                return .projectUnavailable
            }
            return .status(account: account, project: project, isStale: account.isStale(at: date))
        }
    }

    /// Widget 端时间线决策：过期阈值取 `WidgetSnapshotPolicy` 单源，
    /// 与 `isStale`、App 侧写盘节流共用一份常量。无 production（`project.status == .none`）
    /// 仍走 `.status`，刷新计划与有生产状态相同。
    public func timelinePlan(at now: Date) -> WidgetTimelinePlan {
        switch self {
        case .status(let account, _, let isStale):
            return Self.plan(isStale: isStale, refreshedAt: account.refreshedAt, at: now)
        case .needsConfiguration, .snapshotUnavailable, .tokenInvalid, .projectUnavailable:
            return Self.plan(isStale: false, refreshedAt: nil, at: now)
        }
    }

    /// 过期条目时刻（未过期且刷新过才排）+ 下次请求时刻。
    static func plan(isStale: Bool, refreshedAt: Date?, at now: Date) -> WidgetTimelinePlan {
        var staleAt: Date?
        if let refreshedAt, !isStale {
            let candidate = refreshedAt.addingTimeInterval(WidgetSnapshotPolicy.staleInterval)
            if candidate > now { staleAt = candidate }
        }
        return WidgetTimelinePlan(
            staleAt: staleAt,
            refreshAfter: now.addingTimeInterval(WidgetSnapshotPolicy.timelineRefreshInterval)
        )
    }
}
