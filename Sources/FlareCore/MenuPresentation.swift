import Foundation

/// 菜单头部健康汇总胶囊数据：统计可见项目的 Live / Building / Failed 计数。
/// 凭据阻断（无有效 token）或所有可见账号均 tokenInvalid 时折叠为单颗 `Attention` 状态。
public struct MenuHealthSummary: Equatable, Sendable {
    public var liveCount: Int
    public var buildingCount: Int
    public var failedCount: Int
    public var isAttentionOnly: Bool

    public init(liveCount: Int, buildingCount: Int, failedCount: Int, isAttentionOnly: Bool) {
        self.liveCount = liveCount
        self.buildingCount = buildingCount
        self.failedCount = failedCount
        self.isAttentionOnly = isAttentionOnly
    }

    public var isEmpty: Bool {
        !isAttentionOnly && liveCount == 0 && buildingCount == 0 && failedCount == 0
    }

    /// 根据可见项目与凭据状态聚合健康计数。
    public static func make(
        projects: some Sequence<PagesProject>,
        credentialsBlocked: Bool,
        allVisibleAccountsInvalid: Bool = false
    ) -> MenuHealthSummary {
        if credentialsBlocked || allVisibleAccountsInvalid {
            return MenuHealthSummary(liveCount: 0, buildingCount: 0, failedCount: 0, isAttentionOnly: true)
        }
        var live = 0
        var building = 0
        var failed = 0
        for project in projects {
            switch WorstStatus.status(of: project) {
            case .green: live += 1
            case .orange: building += 1
            case .red: failed += 1
            case .neutral, .blocked: break
            }
        }
        return MenuHealthSummary(
            liveCount: live,
            buildingCount: building,
            failedCount: failed,
            isAttentionOnly: false
        )
    }
}

/// 菜单列表 48pt 双行项目卡片的第二行上下文（只消费 `PagesProject` 与 `canonicalDeployment` 既有字段）。
public enum ProjectRowPresentation {
    public enum Tone: Equatable, Sendable {
        case neutral
        case building
        case failure
    }

    public struct Context: Equatable, Sendable {
        public var text: String
        public var tone: Tone

        public init(text: String, tone: Tone) {
            self.text = text
            self.tone = tone
        }
    }

    /// 从项目的最新生产部署投影出单行高信噪上下文。
    public static func context(for project: PagesProject, locale: Locale = .autoupdatingCurrent) -> Context {
        let status = WorstStatus.status(of: project)
        let deployment = project.canonicalDeployment
        let trigger = deployment?.deploymentTrigger
        let branch = trimmed(trigger?.metadata?.branch) ?? trimmed(project.productionBranch)
        let commit = firstLine(of: trigger?.metadata?.commitMessage)
        let isDirect = trigger?.type == "ad_hoc"

        switch status {
        case .red:
            let failedPrefix = Bundle.module.localized("Build failed", locale: locale)
            if let commit {
                return Context(text: "\(failedPrefix) · \(commit)", tone: .failure)
            }
            if let branch {
                return Context(text: "\(failedPrefix) · \(branch)", tone: .failure)
            }
            return Context(text: failedPrefix, tone: .failure)

        case .orange:
            let buildingPrefix: String
            if let branch {
                buildingPrefix = Bundle.module.localized("Building on \(branch)…", locale: locale)
            } else {
                buildingPrefix = Bundle.module.localized("Building…", locale: locale)
            }
            if let commit {
                return Context(text: "\(buildingPrefix) · \(commit)", tone: .building)
            }
            return Context(text: buildingPrefix, tone: .building)

        case .green, .neutral, .blocked:
            if isDirect {
                let directTag = Bundle.module.localized("Direct", locale: locale)
                if let commit {
                    return Context(text: "\(commit) · \(directTag)", tone: .neutral)
                }
                let fallback = Bundle.module.localized("Manual upload from FlareBar", locale: locale)
                return Context(text: "\(fallback) · \(directTag)", tone: .neutral)
            }
            if let commit, let branch {
                return Context(text: "\(commit) · \(branch)", tone: .neutral)
            }
            if let commit {
                return Context(text: commit, tone: .neutral)
            }
            if let branch {
                return Context(text: branch, tone: .neutral)
            }
            if let subdomain = trimmed(project.subdomain) {
                return Context(text: subdomain, tone: .neutral)
            }
            return Context(
                text: Bundle.module.localized("No production deployment", locale: locale),
                tone: .neutral
            )
        }
    }

    private static func trimmed(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }

    private static func firstLine(of value: String?) -> String? {
        guard let value else { return nil }
        let line = value.split(whereSeparator: \.isNewline).first.map(String.init)
        return trimmed(line)
    }
}

/// 账号 ID 与构建日志尾的纯格式化工具。
public enum DetailFormatting {
    /// 32 位十六进制账号 ID 截断为 `9f4c8a12…e7d38b21`；短 ID 原样返回。
    public static func truncatedAccountID(_ id: String) -> String {
        guard id.count > 18 else { return id }
        return "\(id.prefix(8))…\(id.suffix(8))"
    }

    /// 识别构建日志尾中的错误行，用于暗黑终端高亮（红字）。
    public static func isErrorLogLine(_ line: String) -> Bool {
        let lower = line.lowercased()
        return lower.contains("error")
            || lower.contains("failed:")
            || lower.contains("err!")
            || lower.contains("exited with code")
    }

    /// 日志时间戳 `HH:mm:ss`（无 `ts` 时返回 nil）。
    public static func logTimestamp(_ date: Date?, timeZone: TimeZone = .current) -> String? {
        guard let date else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let comps = calendar.dateComponents([.hour, .minute, .second], from: date)
        guard let h = comps.hour, let m = comps.minute, let s = comps.second else { return nil }
        return String(format: "%02d:%02d:%02d", h, m, s)
    }
}
