import Foundation

/// 轮询横幅语境：菜单把 401/403 让给 token 引导；详情 NSPanel 在 popover 已关时仍要红字。
public enum BannerSlot: Sendable {
    case menu
    case detail
}

/// 用户可见错误句单源。禁止 `String(describing:)` / `LocalizedError.errorDescription` 进 UI。
public enum ErrorPresentation {
    package static var localizationBundle: Bundle { .module }

    /// `.opaque` 包装里历史遗留的片段；横幅走 `.opaque` case，不再比对 status。
    public static var opaqueUnwrapMessage: String {
        String(localized: "Unknown error", bundle: .module)
    }

    private static var rateLimitedPolling: String {
        String(localized: "Rate-limited by Cloudflare; polling resumes automatically.", bundle: .module)
    }

    private static var unknownPolling: String {
        String(localized: "Temporarily unable to refresh; polling resumes automatically.", bundle: .module)
    }

    private static var unknownAction: String {
        String(localized: "An unknown error occurred; try again later.", bundle: .module)
    }

    private static var cancelled: String {
        String(localized: "Canceled", bundle: .module)
    }
    private static let errorLog = OSFlareLogger(category: "error")

    public static func banner(_ error: CloudflareError, slot: BannerSlot) -> String? {
        switch error {
        case .tokenInvalid:
            return slot == .menu ? nil : error.userMessage
        case .permissionDenied:
            return slot == .menu ? nil : error.userMessage
        case .rateLimited:
            return rateLimitedPolling
        case .opaque:
            return unknownPolling
        case .offline, .api:
            return error.userMessage
        }
    }

    public static func action(_ error: Error) -> String {
        if error is CancellationError { return cancelled }
        if let cloudflare = error as? CloudflareError {
            if case .api(let status, _, _) = cloudflare, status == 403 {
                return PagesOperationError.pagesEditRequired.userMessage
            }
            return cloudflare.userMessage
        }
        if let pages = error as? PagesOperationError { return pages.userMessage }
        if let invalid = error as? InvalidAccountIDError { return invalid.userMessage }
        if let site = error as? SiteCollectorError { return UploadStore.describe(site) }
        return unknownAction
    }

    /// 登录项（SMAppService）注册失败。不把系统 `localizedDescription` 送进 UI。
    public static var loginItemFailure: String {
        String(localized: "Could not register the login item. Move FlareBar.app to /Applications and try again.", bundle: .module)
    }

    /// 包装非 CF 错误：打 `"error"` 日志（只含类型名）后返回 `.opaque`。
    public static func opaqueAPI(from error: Error) -> CloudflareError {
        errorLog.error(UnexpectedErrorLog.line(error))
        return .opaque
    }
}

enum UnexpectedErrorLog {
    static func line(_ error: Error) -> String {
        var parts = ["unexpected error", String(describing: type(of: error))]
        if let cloudflare = error as? CloudflareError {
            if let status = cloudflare.httpStatus {
                parts.append("status=\(status)")
            }
            if let code = cloudflare.cloudflareCode {
                parts.append("cloudflareCode=\(code)")
            }
        }
        return parts.joined(separator: " ")
    }
}
