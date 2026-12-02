import Testing
import Foundation
@testable import FlareCore

struct TokenOnboardingTests {
    @Test func createURLPreselectsPagesAndAccountSettingsRead() throws {
        let components = try #require(URLComponents(url: TokenOnboarding.createReadTokenURL, resolvingAgainstBaseURL: false))
        #expect(components.host == "dash.cloudflare.com")
        #expect(components.path == "/profile/api-tokens")
        let query = try #require(components.queryItems)
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        #expect(value("accountId") == "*")
        #expect(value("zoneId") == "all")
        #expect(value("name") == "FlareBar")
        struct Group: Decodable { let key: String; let type: String }
        let groups = try JSONDecoder().decode([Group].self, from: Data(try #require(value("permissionGroupKeys")).utf8))
        #expect(Set(groups.map(\.key)) == ["page", "account_settings"])
        #expect(groups.count == 2)
        #expect(groups.allSatisfy { $0.type == "read" })
    }

    @Test func editURLPreselectsPagesEditAndAccountSettingsRead() throws {
        let components = try #require(URLComponents(url: TokenOnboarding.createEditTokenURL, resolvingAgainstBaseURL: false))
        #expect(components.host == "dash.cloudflare.com")
        #expect(components.path == "/profile/api-tokens")
        let query = try #require(components.queryItems)
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        #expect(value("accountId") == "*")
        #expect(value("name") == "FlareBar")
        struct Group: Decodable { let key: String; let type: String }
        let groups = try JSONDecoder().decode([Group].self, from: Data(try #require(value("permissionGroupKeys")).utf8))
        #expect(groups.count == 2)
        #expect(groups.first { $0.key == "page" }?.type == "edit")
        #expect(groups.first { $0.key == "account_settings" }?.type == "read")
    }

    @Test func keychainFailureIsNotReportedAsInvalidToken() {
        let message = TokenOnboarding.addTokenErrorMessage(KeychainError(status: -25308))
        #expect(message.contains("Keychain"))
        #expect(message.contains("-25,308") || message.contains("-25308"))
        struct Boom: Error {}
        #expect(message != TokenOnboarding.addTokenErrorMessage(Boom()))
        #expect(message != TokenOnboarding.addTokenErrorMessage(CloudflareError.tokenInvalid))
    }

    @Test func threeStatesHaveDistinctGuidance() {
        #expect(TokenOnboarding.emptyTokenGuidance.contains("No Cloudflare token yet"))
        #expect(TokenOnboarding.invalidTokenGuidance.contains("invalid or expired"))
        #expect(TokenOnboarding.noProjectsGuidance.contains("no Pages projects"))
        #expect(TokenOnboarding.emptyTokenGuidance != TokenOnboarding.invalidTokenGuidance)
        #expect(TokenOnboarding.invalidTokenGuidance != TokenOnboarding.noProjectsGuidance)
        #expect(TokenOnboarding.fetchingProjectsGuidance == "Fetching projects…")
    }

    @Test func guidanceNamesBothRequiredPermissions() {
        #expect(TokenOnboarding.emptyTokenGuidance.contains("Pages Read + Account Settings Read"))
        #expect(TokenOnboarding.settingsEmptyTokenGuidance.contains("Pages Read + Account Settings Read"))
        #expect(TokenOnboarding.settingsEmptyTokenGuidance.contains("No Cloudflare token yet"))
        #expect(!TokenOnboarding.settingsEmptyTokenGuidance.contains("FlareBar shows"))
        #expect(TokenOnboarding.invalidTokenGuidance.contains("Pages Read + Account Settings Read"))
        #expect(TokenOnboarding.permissionChecklist.contains("Cloudflare Pages → Read"))
        #expect(TokenOnboarding.permissionChecklist.contains("Account Settings → Read"))
        #expect(TokenOnboarding.addAnotherTokenGuidance.contains("Pages Read + Account Settings Read"))
    }

    @Test func addTokenErrorMessageSplits401And403() {
        #expect(
            TokenOnboarding.addTokenErrorMessage(CloudflareError.tokenInvalid)
                == "The token is wrong or expired. Create a new one and paste it."
        )
        #expect(
            TokenOnboarding.addTokenErrorMessage(CloudflareError.permissionDenied)
                == "The token lacks Pages Read or Account Settings Read. Grant them and recreate the token."
        )
        #expect(
            TokenOnboarding.addTokenErrorMessage(CloudflareError.offline)
                == "The network is unreachable (offline or timed out)."
        )
        #expect(
            TokenOnboarding.addTokenErrorMessage(InvalidAccountIDError(accountIDs: ["zz"]))
                .contains("zz")
        )
        struct Boom: Error {}
        #expect(TokenOnboarding.addTokenErrorMessage(Boom()) == "The token is invalid or the network failed; check and try again.")
        #expect(
            CloudflareError.permissionDenied.userMessage
                == "The token lacks Pages Read or Account Settings Read. Grant them and recreate the token."
        )
    }

    @Test func write403CopyAsksToUpgradePagesEditWithoutRebuild() {
        #expect(
            CloudflareError.permissionDenied.userMessage
                == "The token lacks Pages Read or Account Settings Read. Grant them and recreate the token."
        )
        #expect(
            PagesOperationError.pagesEditRequired.userMessage
                == "The token lacks Cloudflare Pages Edit permission: edit the token in Cloudflare and change Cloudflare Pages from Read to Edit (no need to recreate it)"
        )
    }

    @Test func validatingCopyIsVisibleAndDistinctFromErrors() {
        #expect(TokenOnboarding.validatingStatus == "Validating token…")
        #expect(TokenOnboarding.saveButtonTitle(isValidating: false) == "Save to Keychain")
        #expect(TokenOnboarding.saveButtonTitle(isValidating: true) == "Validating…")
        #expect(TokenOnboarding.validatingStatus != TokenOnboarding.addTokenErrorMessage(CloudflareError.tokenInvalid))
        #expect(TokenOnboarding.validatingStatus != TokenOnboarding.addTokenErrorMessage(CloudflareError.permissionDenied))
    }

    @Test func saveDisabledWhileEmptyOrValidating() {
        #expect(TokenOnboarding.isSaveDisabled(token: "", isValidating: false))
        #expect(TokenOnboarding.isSaveDisabled(token: "  \n", isValidating: false))
        #expect(TokenOnboarding.isSaveDisabled(token: "cf-token", isValidating: true))
        #expect(!TokenOnboarding.isSaveDisabled(token: "cf-token", isValidating: false))
    }

    @Test func connectedAdmissionIsDroppedAfterDismissalButErrorsStay() {
        #expect(TokenAdmission.connected(accountNames: ["One"]).afterDismissal == nil)
        #expect(TokenAdmission.emptyAccessibleAccounts.afterDismissal == .emptyAccessibleAccounts)
    }
}

@MainActor
struct TokenOnboardingSnapshotTests {
    private let a1 = "000000000000000000000000000000a1"
    private let a2 = "000000000000000000000000000000a2"
    private let a3 = "000000000000000000000000000000a3"

    private func snap(
        _ accounts: AccountStore,
        _ projects: ProjectStore = ProjectStore(),
        admission: TokenAdmission? = nil,
        selected: String? = nil
    ) -> TokenOnboardingSnapshot {
        TokenOnboarding.snapshot(
            accounts: accounts,
            projects: projects,
            admission: admission,
            selectedAccountID: selected
        )
    }

    private func store(_ api: FakeAPI = FakeAPI()) -> AccountStore {
        AccountStore(tokenStore: InMemoryTokenStore(), api: api)
    }

    @Test func noTokenShowsEmptyGuidanceOnBothForms() {
        let accounts = store()
        let shot = snap(accounts)
        #expect(shot.menuFormGuidance == TokenOnboarding.emptyTokenGuidance)
        #expect(shot.settingsFormGuidance == TokenOnboarding.settingsEmptyTokenGuidance)
        #expect(shot.settingsFormGuidance != shot.menuFormGuidance)
        #expect(shot.formAdmissionNotice == nil)
        #expect(shot.menuAdmissionBanner == nil)
        #expect(shot.detailGuidance == nil)
        #expect(shot.emptyRowByAccountID.isEmpty)
    }

    @Test func emptyAccessibleAccountsIsAnErrorNotASuccessNotice() {
        let accounts = store()
        let shot = snap(accounts, admission: .emptyAccessibleAccounts)
        #expect(shot.formAdmissionNotice == nil)
        #expect(shot.formAdmissionError?.contains("Account Settings Read") == true)
        #expect(shot.menuAdmissionBanner == nil)
        #expect(shot.menuFormGuidance == TokenOnboarding.emptyTokenGuidance)
    }

    @Test func connectedAdmissionListsCountAndNames() async throws {
        let api = FakeAPI()
        api.accountsResult = .success([
            CloudflareAccount(id: a1, name: "One"),
            CloudflareAccount(id: a2, name: "Two"),
        ])
        let accounts = store(api)
        _ = try await accounts.addToken("tok")
        let shot = snap(accounts, admission: .connected(accountNames: ["One", "Two"]))
        #expect(shot.formAdmissionNotice == "Connected to 2 accounts: One, Two")
        #expect(shot.formAdmissionError == nil)
        #expect(shot.menuAdmissionBanner == "Connected to 2 accounts: One, Two")
        #expect(shot.menuFormGuidance == nil)
        #expect(shot.settingsFormGuidance == TokenOnboarding.addAnotherTokenGuidance)
    }

    @Test func blockedHidesConnectedAdmission() async throws {
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: a1, name: "One")])
        let accounts = store(api)
        _ = try await accounts.addToken("tok")
        accounts.markInvalid(accountID: a1, failure: .tokenInvalid)
        let shot = snap(accounts, admission: .connected(accountNames: ["One"]))
        #expect(shot.formAdmissionNotice == nil)
        #expect(shot.menuAdmissionBanner == nil)
        #expect(shot.menuFormGuidance == CloudflareError.tokenInvalid.userMessage)
    }

    @Test func allSame401UsesTokenInvalidUserMessage() async throws {
        let api = FakeAPI()
        api.accountsResult = .success([
            CloudflareAccount(id: a1, name: "One"),
            CloudflareAccount(id: a2, name: "Two"),
        ])
        let accounts = store(api)
        _ = try await accounts.addToken("tok")
        accounts.markInvalid(accountID: a1, failure: .tokenInvalid)
        accounts.markInvalid(accountID: a2, failure: .tokenInvalid)
        let projects = ProjectStore()
        projects.setLastError(.permissionDenied)
        let shot = snap(accounts, projects)
        #expect(shot.menuFormGuidance == CloudflareError.tokenInvalid.userMessage)
        #expect(shot.settingsFormGuidance == CloudflareError.tokenInvalid.userMessage)
        #expect(shot.emptyRowByAccountID.isEmpty)
        #expect(shot.settingsInvalidCopyByAccountID[a1] == CloudflareError.tokenInvalid.userMessage)
        #expect(shot.settingsInvalidCopyByAccountID[a2] == CloudflareError.tokenInvalid.userMessage)
    }

    @Test func allSame403UsesPermissionDeniedUserMessage() async throws {
        let api = FakeAPI()
        api.accountsResult = .success([
            CloudflareAccount(id: a1, name: "One"),
            CloudflareAccount(id: a2, name: "Two"),
        ])
        let accounts = store(api)
        _ = try await accounts.addToken("tok")
        accounts.markInvalid(accountID: a1, failure: .permissionDenied)
        accounts.markInvalid(accountID: a2, failure: .permissionDenied)
        let shot = snap(accounts)
        #expect(shot.menuFormGuidance == CloudflareError.permissionDenied.userMessage)
        #expect(shot.settingsFormGuidance == CloudflareError.permissionDenied.userMessage)
    }

    @Test func mixedFailuresUseInvalidTokenGuidance() async throws {
        let api = FakeAPI()
        api.accountsResultByToken = [
            "tokA": .success([CloudflareAccount(id: a1, name: "One")]),
            "tokB": .success([CloudflareAccount(id: a2, name: "Two")]),
        ]
        let accounts = store(api)
        _ = try await accounts.addToken("tokA")
        _ = try await accounts.addToken("tokB")
        accounts.markInvalid(accountID: a1, failure: .tokenInvalid)
        accounts.markInvalid(accountID: a2, failure: .permissionDenied)
        let shot = snap(accounts)
        #expect(shot.menuFormGuidance == TokenOnboarding.invalidTokenGuidance)
        #expect(shot.settingsFormGuidance == TokenOnboarding.invalidTokenGuidance)
        #expect(shot.menuFormGuidance != CloudflareError.tokenInvalid.userMessage)
        #expect(shot.menuFormGuidance != CloudflareError.permissionDenied.userMessage)
    }

    @Test func partialInvalidEmptyRowsUseOwnFailureCopy() async throws {
        let api = FakeAPI()
        api.accountsResultByToken = [
            "tokA": .success([CloudflareAccount(id: a1, name: "One")]),
            "tokB": .success([CloudflareAccount(id: a2, name: "Two")]),
            "tokC": .success([CloudflareAccount(id: a3, name: "Three")]),
        ]
        let accounts = store(api)
        _ = try await accounts.addToken("tokA")
        _ = try await accounts.addToken("tokB")
        _ = try await accounts.addToken("tokC")
        accounts.markInvalid(accountID: a1, failure: .tokenInvalid)
        accounts.markInvalid(accountID: a2, failure: .permissionDenied)
        let shot = snap(accounts)
        #expect(shot.menuFormGuidance == nil)
        #expect(shot.settingsFormGuidance == TokenOnboarding.addAnotherTokenGuidance)
        #expect(shot.emptyRowByAccountID[a1] == .invalid(CloudflareError.tokenInvalid.userMessage))
        #expect(shot.emptyRowByAccountID[a2] == .invalid(CloudflareError.permissionDenied.userMessage))
        #expect(shot.emptyRowByAccountID[a3] == .fetching)
        #expect(shot.settingsInvalidCopyByAccountID[a1] == CloudflareError.tokenInvalid.userMessage)
        #expect(shot.settingsInvalidCopyByAccountID[a2] == CloudflareError.permissionDenied.userMessage)
        #expect(shot.settingsInvalidCopyByAccountID[a3] == nil)
    }

    @Test func unfetchedVersusFetchedEmptyRows() async throws {
        let api = FakeAPI()
        api.accountsResult = .success([
            CloudflareAccount(id: a1, name: "One"),
            CloudflareAccount(id: a2, name: "Two"),
        ])
        let accounts = store(api)
        _ = try await accounts.addToken("tok")
        let projects = ProjectStore()
        projects.replace(accountID: a1, projects: [])
        let shot = snap(accounts, projects)
        #expect(shot.emptyRowByAccountID[a1] == .noProjects)
        #expect(shot.emptyRowByAccountID[a2] == .fetching)
    }

    @Test func failedFirstFetchIsNotShownAsFetching() async throws {
        let api = FakeAPI()
        api.accountsResult = .success([
            CloudflareAccount(id: a1, name: "One"),
            CloudflareAccount(id: a2, name: "Two"),
        ])
        let accounts = store(api)
        _ = try await accounts.addToken("tok")
        let projects = ProjectStore()
        projects.replace(accountID: a1, projects: [])
        projects.setError(.rateLimited(retryAfterSeconds: nil), accountID: a2)

        // 部分失败：全局没有错误横幅 → 失败的账号行自己带原因
        let partial = snap(accounts, projects)
        #expect(partial.emptyRowByAccountID[a1] == .noProjects)
        #expect(
            partial.emptyRowByAccountID[a2]
                == .loadFailed(reason: "Rate-limited by Cloudflare; polling resumes automatically.")
        )

        // 全局横幅已经在说原因：行里不重复
        projects.setLastError(.rateLimited(retryAfterSeconds: nil))
        #expect(snap(accounts, projects).emptyRowByAccountID[a2] == .loadFailed(reason: nil))

        // 恢复：回到正常的空行 / 无空行
        projects.setLastError(nil)
        projects.replace(accountID: a2, projects: [])
        #expect(snap(accounts, projects).emptyRowByAccountID[a2] == .noProjects)
    }

    @Test func failedFirstFetchShowsOfflineReasonWhenBannerAbsent() async throws {
        let api = FakeAPI()
        api.accountsResult = .success([
            CloudflareAccount(id: a1, name: "One"),
            CloudflareAccount(id: a2, name: "Two"),
        ])
        let accounts = store(api)
        _ = try await accounts.addToken("tok")
        let projects = ProjectStore()
        projects.replace(accountID: a1, projects: [])
        projects.setError(.offline, accountID: a2)

        #expect(snap(accounts, projects).emptyRowByAccountID[a1] == .noProjects)
        #expect(
            snap(accounts, projects).emptyRowByAccountID[a2]
                == .loadFailed(reason: ErrorPresentation.banner(.offline, slot: .menu))
        )
    }

    @Test func loadFailedOmitsReasonWhenAnyGlobalBannerIsShowing() async throws {
        let api = FakeAPI()
        api.accountsResult = .success([
            CloudflareAccount(id: a1, name: "One"),
            CloudflareAccount(id: a2, name: "Two"),
        ])
        let accounts = store(api)
        _ = try await accounts.addToken("tok")
        let projects = ProjectStore()
        projects.replace(accountID: a1, projects: [])
        projects.setError(.offline, accountID: a2)
        projects.setLastError(.rateLimited(retryAfterSeconds: nil))

        #expect(snap(accounts, projects).emptyRowByAccountID[a2] == .loadFailed(reason: nil))
    }

    @Test func tickPartialOfflineShowsLoadFailedWithReason() async throws {
        let api = FakeAPI()
        api.accountsResult = .success([
            CloudflareAccount(id: a1, name: "One"),
            CloudflareAccount(id: a2, name: "Two"),
        ])
        api.projectsQueueByAccount = [
            a1: [.success([])],
            a2: [.failure(CloudflareError.offline)],
        ]
        let accounts = store(api)
        _ = try await accounts.addToken("tok")
        let projects = ProjectStore()
        await PollingEngine(api: api, accounts: accounts, projects: projects).tick()

        #expect(projects.lastError == nil)
        let shot = snap(accounts, projects)
        #expect(shot.emptyRowByAccountID[a1] == .noProjects)
        #expect(
            shot.emptyRowByAccountID[a2]
                == .loadFailed(reason: ErrorPresentation.banner(.offline, slot: .menu))
        )
    }

    @Test func tokenInvalidEmptyRowBeatsLoadFailed() async throws {
        let api = FakeAPI()
        api.accountsResultByToken = [
            "tokA": .success([CloudflareAccount(id: a1, name: "One")]),
            "tokB": .success([CloudflareAccount(id: a2, name: "Two")]),
        ]
        let accounts = store(api)
        _ = try await accounts.addToken("tokA")
        _ = try await accounts.addToken("tokB")
        accounts.markInvalid(accountID: a1, failure: .tokenInvalid)
        let projects = ProjectStore()
        projects.setError(.offline, accountID: a1)

        // 仍有可用账号时才画空行；失效优先于从未拉到的 loadFailed。
        #expect(
            snap(accounts, projects).emptyRowByAccountID[a1]
                == .invalid(CloudflareError.tokenInvalid.userMessage)
        )
        #expect(snap(accounts, projects).emptyRowByAccountID[a2] == .fetching)
    }

    @Test func laterFailureOnFetchedAccountDoesNotBecomeLoadFailed() async throws {
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: a1, name: "One")])
        let accounts = store(api)
        _ = try await accounts.addToken("tok")
        let projects = ProjectStore()
        projects.replace(accountID: a1, projects: [])
        projects.setError(.offline, accountID: a1)

        #expect(snap(accounts, projects).emptyRowByAccountID[a1] == .noProjects)
    }

    @Test func fetchedAccountWithProjectsHasNoEmptyRow() async throws {
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: a1, name: "One")])
        let accounts = store(api)
        _ = try await accounts.addToken("tok")
        let projects = ProjectStore()
        projects.replace(accountID: a1, projects: [
            PagesProject(
                id: "p", name: "n", subdomain: nil, productionBranch: nil, createdOn: nil,
                canonicalDeployment: nil
            ),
        ])
        let shot = snap(accounts, projects)
        #expect(shot.emptyRowByAccountID[a1] == nil)
    }

    @Test func selectedInvalidAccountHasDetailGuidance() async throws {
        let api = FakeAPI()
        api.accountsResultByToken = [
            "tokA": .success([CloudflareAccount(id: a1, name: "One")]),
            "tokB": .success([CloudflareAccount(id: a2, name: "Two")]),
        ]
        let accounts = store(api)
        _ = try await accounts.addToken("tokA")
        _ = try await accounts.addToken("tokB")
        accounts.markInvalid(accountID: a1, failure: .permissionDenied)
        #expect(snap(accounts, selected: a1).detailGuidance == CloudflareError.permissionDenied.userMessage)
        #expect(snap(accounts, selected: a2).detailGuidance == nil)
        #expect(snap(accounts, selected: nil).detailGuidance == nil)
    }
}
