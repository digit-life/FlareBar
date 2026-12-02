import Foundation

/// 最近一次 token 验证成功的结构化接入结果（不是拼好的文案）。
public enum TokenAdmission: Sendable, Hashable {
    case connected(accountNames: [String])
    case emptyAccessibleAccounts

    /// 承载这条提示的面板 / 窗口关闭之后还要不要留着：成功确认看过即可收起；
    /// 「token 有效但没有可访问账号」是错误，留到用户再试。
    public var afterDismissal: TokenAdmission? {
        switch self {
        case .connected: return nil
        case .emptyAccessibleAccounts: return self
        }
    }
}

/// 六个呈现位的引导快照：视图只渲染，不装配。
public struct TokenOnboardingSnapshot: Equatable, Sendable {
    public enum EmptyRow: Equatable, Sendable {
        case fetching
        /// 这个账号的项目从未成功拉到、且最近一次尝试失败了。`reason` 为 nil = 全局横幅已经在说原因，不重复。
        case loadFailed(reason: String?)
        case noProjects
        case invalid(String)
    }

    /// 启动恢复进行中的占位提示；恢复结束后为 nil。
    public var restoringNotice: String?
    /// 菜单表单文案；仅 `AccountStore.credentialsBlocked` 时非 nil。
    public var menuFormGuidance: String?
    public var settingsFormGuidance: String
    public var formAdmissionNotice: String?
    /// 录入「成功」但没有接上任何账号：红字呈现，不是成功提示。
    public var formAdmissionError: String?
    public var menuAdmissionBanner: String?
    public var detailGuidance: String?
    /// 仅 `hasValidToken` 时有空行。
    public var emptyRowByAccountID: [String: EmptyRow]
    public var settingsInvalidCopyByAccountID: [String: String]
}

/// Token 录入引导：创建页 template URL + 各呈现位快照。
/// 不涉及 Keychain。
public enum TokenOnboarding {
    /// 官方 user token template：预勾 Pages Read + Account Settings Read。
    /// GET /accounts 需要 Account Settings Read（`#organization:read` / `account_settings`）。
    /// https://developers.cloudflare.com/fundamentals/api/how-to/account-owned-token-template/
    public static let createReadTokenURL = tokenTemplateURL(pagesPermission: "read")

    /// 部署 / 回滚 / 重试 / 新建项目需要 Pages Edit；模板与只读链接相同，只把 page 的类型换成 edit。
    public static let createEditTokenURL = tokenTemplateURL(pagesPermission: "edit")

    private static func tokenTemplateURL(pagesPermission: String) -> URL {
        var components = URLComponents(string: "https://dash.cloudflare.com/profile/api-tokens")!
        components.queryItems = [
            URLQueryItem(
                name: "permissionGroupKeys",
                value: #"[{"key":"page","type":"\#(pagesPermission)"},{"key":"account_settings","type":"read"}]"#
            ),
            URLQueryItem(name: "accountId", value: "*"),
            URLQueryItem(name: "zoneId", value: "all"),
            URLQueryItem(name: "name", value: "FlareBar"),
        ]
        return components.url!
    }

    /// dash 占位账号路径：打开后选账号进入 Pages。
    public static let pagesDashboardURL = URL(string: "https://dash.cloudflare.com/?to=/:account/pages")!

    public static var readTokenLinkTitle: String {
        String(localized: "Create a read-only token: monitoring only (Pages Read + Account Settings Read)", bundle: .module)
    }

    public static var editTokenLinkTitle: String {
        String(localized: "Create a deploy-capable token: deploy / roll back / retry (Pages Edit + Account Settings Read)", bundle: .module)
    }

    public static var emptyTokenGuidance: String {
        String(localized: "FlareBar shows the deployment status of your Cloudflare Pages projects in the menu bar, and can deploy a dropped folder directly. No Cloudflare token yet: create one with either link below and paste it — for monitoring only choose Pages Read + Account Settings Read; for deploy / roll back / retry choose Pages Edit. The token is stored only in this Mac's Keychain and is only sent to api.cloudflare.com.", bundle: .module)
    }

    /// 设置页无 token 时的精简引导句（不重复首启面板的产品介绍）。
    public static var settingsEmptyTokenGuidance: String {
        String(localized: "No Cloudflare token yet. Create one with either link below and paste it — for monitoring only choose Pages Read + Account Settings Read; for deploy / roll back / retry choose Pages Edit. Stored only in this Mac's Keychain and sent only to api.cloudflare.com.", bundle: .module)
    }

    public static var invalidTokenGuidance: String {
        String(localized: "The current token is invalid or expired. Create a new token and paste it: for monitoring only choose Pages Read + Account Settings Read; for deploy / roll back / retry choose Pages Edit.", bundle: .module)
    }

    public static var noProjectsGuidance: String {
        String(localized: "Accounts are connected, but there are no Pages projects yet. Create one in the Cloudflare Dashboard → Workers & Pages, then refresh.", bundle: .module)
    }

    public static var permissionChecklist: String {
        String(localized: "If the permissions are not pre-checked: under Account choose Cloudflare Pages → Read (Edit if you want to deploy) and Account Settings → Read; scope it to all accounts or the target one.", bundle: .module)
    }

    public static var addAnotherTokenGuidance: String {
        String(localized: "You can add a second token anytime; Pages Read + Account Settings Read is enough to watch the list, deploy / roll back / retry needs Pages Edit.", bundle: .module)
    }

    public static var validatingStatus: String {
        String(localized: "Validating token…", bundle: .module)
    }

    public static var restoringGuidance: String {
        String(localized: "Restoring saved accounts…", bundle: .module)
    }

    public static var fetchingProjectsGuidance: String {
        String(localized: "Fetching projects…", bundle: .module)
    }

    public static var loadFailedGuidance: String {
        String(localized: "Projects could not be loaded yet; retrying automatically.", bundle: .module)
    }

    public static func saveButtonTitle(isValidating: Bool) -> String {
        isValidating
            ? String(localized: "Validating…", bundle: .module)
            : String(localized: "Save to Keychain", bundle: .module)
    }

    /// 空 token 或正在 GET /accounts 时不可提交。
    public static func isSaveDisabled(token: String, isValidating: Bool) -> Bool {
        token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isValidating
    }

    public static func addTokenErrorMessage(_ error: Error) -> String {
        if let invalid = error as? InvalidAccountIDError { return invalid.userMessage }
        if let cloudflare = error as? CloudflareError { return cloudflare.userMessage }
        if let keychain = error as? KeychainError {
            return String(
                localized: "Could not write the token to the Keychain (OSStatus \(Int(keychain.osstatus))). The token was verified with Cloudflare: allow FlareBar in Keychain Access and try again.",
                bundle: .module
            )
        }
        return String(localized: "The token is invalid or the network failed; check and try again.", bundle: .module)
    }

    /// 撤销时 Keychain 删除失败：撤销未完全生效（内存账本已清，存储条目还在，
    /// 下次启动 restore 会把账号接回来）。不再让用户「再点一次撤销」——账号行已从列表消失，
    /// 现在能做的是等它回来再处理，或去钥匙串手动删除。
    public static func revokeKeychainFailureMessage(_ error: Error) -> String {
        if let keychain = error as? KeychainError {
            return String(
                localized: "Could not delete the token from the Keychain (OSStatus \(Int(keychain.osstatus))). The account is removed for now, but it may come back the next time FlareBar starts; if it does, revoke it then, or delete the entry in Keychain Access.",
                bundle: .module
            )
        }
        return String(
            localized: "Could not delete the token from the Keychain. The account is removed for now, but it may come back the next time FlareBar starts; if it does, revoke it then, or delete the entry in Keychain Access.",
            bundle: .module
        )
    }

    @MainActor
    public static func snapshot(
        accounts: AccountStore,
        projects: ProjectStore,
        admission: TokenAdmission?,
        selectedAccountID: String?
    ) -> TokenOnboardingSnapshot {
        let blocked = accounts.credentialsBlocked
        let blockedForm = blockedFormGuidance(accounts: accounts)
        let settingsFormGuidance: String
        if blocked {
            settingsFormGuidance = accounts.hasAnyToken ? blockedForm : settingsEmptyTokenGuidance
        } else {
            settingsFormGuidance = addAnotherTokenGuidance
        }

        let formAdmissionNotice: String?
        let formAdmissionError: String?
        switch admission {
        case .emptyAccessibleAccounts:
            formAdmissionNotice = nil
            formAdmissionError = emptyAccessibleAccountsNotice
        case .connected(let names) where !blocked:
            formAdmissionNotice = connectedNotice(accountNames: names)
            formAdmissionError = nil
        default:
            formAdmissionNotice = nil
            formAdmissionError = nil
        }

        let menuAdmissionBanner: String?
        if !blocked, case .connected(let names) = admission {
            menuAdmissionBanner = connectedNotice(accountNames: names)
        } else {
            menuAdmissionBanner = nil
        }

        let detailGuidance: String?
        if let id = selectedAccountID,
           let stored = accounts.accounts.first(where: { $0.account.id == id }),
           stored.isCredentialInvalid
        {
            detailGuidance = invalidCopy(stored)
        } else {
            detailGuidance = nil
        }

        var emptyRowByAccountID: [String: TokenOnboardingSnapshot.EmptyRow] = [:]
        if accounts.hasValidToken {
            for stored in accounts.accounts {
                let id = stored.account.id
                if stored.state == .tokenInvalid {
                    emptyRowByAccountID[id] = .invalid(invalidCopy(stored))
                } else if projects.lastUpdatedByAccount[id] != nil {
                    let count = projects.projectsByAccount[id]?.count ?? 0
                    if count == 0 {
                        emptyRowByAccountID[id] = .noProjects
                    }
                } else if let error = projects.lastErrorByAccount[id] {
                    // 试过、失败了：不再说「正在获取」。全局横幅没在显示时（多账号部分失败）把原因带上。
                    let reason = projects.lastError == nil ? ErrorPresentation.banner(error, slot: .menu) : nil
                    emptyRowByAccountID[id] = .loadFailed(reason: reason)
                } else {
                    emptyRowByAccountID[id] = .fetching
                }
            }
        }

        var settingsInvalidCopyByAccountID: [String: String] = [:]
        for stored in accounts.accounts where stored.state == .tokenInvalid {
            settingsInvalidCopyByAccountID[stored.account.id] = invalidCopy(stored)
        }

        return TokenOnboardingSnapshot(
            restoringNotice: accounts.isRestoring ? restoringGuidance : nil,
            menuFormGuidance: blocked ? blockedForm : nil,
            settingsFormGuidance: settingsFormGuidance,
            formAdmissionNotice: formAdmissionNotice,
            formAdmissionError: formAdmissionError,
            menuAdmissionBanner: menuAdmissionBanner,
            detailGuidance: detailGuidance,
            emptyRowByAccountID: emptyRowByAccountID,
            settingsInvalidCopyByAccountID: settingsInvalidCopyByAccountID
        )
    }

    private static var emptyAccessibleAccountsNotice: String {
        String(localized: "The token is valid but has no accessible accounts. The most likely cause is a missing Account Settings Read permission (GET /accounts requires it). Recreate the token with the links below.", bundle: .module)
    }

    private static func connectedNotice(accountNames: [String]) -> String {
        String(
            localized: "Connected to \(accountNames.count) accounts: \(accountNames.joined(separator: ", "))",
            bundle: .module
        )
    }

    private static func invalidCopy(_ stored: StoredAccount) -> String {
        stored.credentialFailure?.userMessage ?? invalidTokenGuidance
    }

    @MainActor
    private static func blockedFormGuidance(accounts: AccountStore) -> String {
        if !accounts.hasAnyToken {
            return emptyTokenGuidance
        }
        let failures = accounts.accounts.map(\.credentialFailure)
        if let first = failures.first, let failure = first, failures.allSatisfy({ $0 == failure }) {
            return failure.userMessage
        }
        return invalidTokenGuidance
    }
}
