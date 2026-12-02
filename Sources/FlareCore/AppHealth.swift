import Foundation

/// 菜单栏 / 面板头部火焰内芯的健康态投影：凭据阻断优先于项目 worst-status。
public enum AppHealth {
    /// `AccountStore.credentialsBlocked` → `blocked`（灰）；否则 `projects.worstStatus`。
    @MainActor
    public static func status(accounts: AccountStore, projects: ProjectStore) -> HealthStatus {
        if accounts.credentialsBlocked { return .blocked }
        return projects.worstStatus
    }

    /// 状态栏 tooltip 的摘要：凭据阻断 > 最差项目状态 > 全部正常。文案本地化在 Core（bundle: .module）。
    /// `locale` 供测试固定 en / zh-Hans；产品路径用自动更新的当前语言。
    @MainActor
    public static func tooltip(
        accounts: AccountStore,
        projects: ProjectStore,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        if accounts.credentialsBlocked {
            return Bundle.module.localized(
                "Credentials need attention. Click to open FlareBar.",
                locale: locale
            )
        }
        let all = projects.allProjects
        let attention = all.filter { WorstStatus.status(of: $0) >= .orange }.count
        // 只有一个项目时不用带数字的复数句（英文会变成「All 1 projects」「1 of 1 projects need」）
        if all.count == 1 {
            return attention == 0
                ? Bundle.module.localized("Your project is deployed.", locale: locale)
                : Bundle.module.localized("Your project needs attention.", locale: locale)
        }
        if attention == 0, !all.isEmpty {
            return Bundle.module.localized("All \(all.count) projects are deployed.", locale: locale)
        }
        if attention > 0 {
            return Bundle.module.localized(
                "\(attention) of \(all.count) projects need attention.",
                locale: locale
            )
        }
        return Bundle.module.localized("No projects yet. Click to add one.", locale: locale)
    }

    /// 菜单行 VoiceOver 状态词。blocked 不会出现在项目行（列表另有凭据提示）。
    @MainActor
    public static func statusWord(_ status: HealthStatus, locale: Locale = .autoupdatingCurrent) -> String {
        let key: String.LocalizationValue = switch status {
        case .green: "deployed"
        case .orange: "building"
        case .red: "failed"
        case .neutral, .blocked: "idle"
        }
        return Bundle.module.localized(key, locale: locale)
    }
}
