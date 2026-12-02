import Foundation
import Testing
@testable import FlareCore

@MainActor
struct AppHealthTooltipTests {
    private let a1 = "000000000000000000000000000000a1"
    private let en = Locale(identifier: "en")
    private let zhHans = Locale(identifier: "zh-Hans")

    private func store(_ api: FakeAPI = FakeAPI()) -> AccountStore {
        AccountStore(tokenStore: InMemoryTokenStore(), api: api)
    }

    private func project(id: String, status: StageStatus) -> PagesProject {
        let stage = Stage(name: "deploy", status: status, startedOn: nil, endedOn: nil)
        let deployment = Deployment(
            id: "d-\(id)", environment: "production", url: nil, aliases: nil,
            latestStage: stage, stages: nil, deploymentTrigger: nil,
            createdOn: nil, modifiedOn: nil, isSkipped: nil
        )
        return PagesProject(
            id: id, name: id, subdomain: nil, productionBranch: nil,
            createdOn: nil, canonicalDeployment: deployment
        )
    }

    private func accountsWithToken() async throws -> AccountStore {
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: a1, name: "One")])
        let accounts = store(api)
        _ = try await accounts.addToken("tok")
        return accounts
    }

    private func expectTooltip(
        accounts: AccountStore,
        projects: ProjectStore,
        en expectedEN: String,
        zhHans expectedZH: String
    ) {
        #expect(AppHealth.tooltip(accounts: accounts, projects: projects, locale: en) == expectedEN)
        #expect(AppHealth.tooltip(accounts: accounts, projects: projects, locale: zhHans) == expectedZH)
    }

    @Test func credentialsBlocked() {
        let accounts = store()
        let projects = ProjectStore()
        projects.replace(accountID: a1, projects: [project(id: "fail", status: .failure)])
        expectTooltip(
            accounts: accounts,
            projects: projects,
            en: "Credentials need attention. Click to open FlareBar.",
            zhHans: "凭据需要处理。点按打开 FlareBar。"
        )
    }

    @Test func singleProjectDeployed() async throws {
        let accounts = try await accountsWithToken()
        let projects = ProjectStore()
        projects.replace(accountID: a1, projects: [project(id: "only", status: .success)])
        expectTooltip(
            accounts: accounts,
            projects: projects,
            en: "Your project is deployed.",
            zhHans: "项目部署正常。"
        )
    }

    @Test func singleProjectNeedsAttention() async throws {
        let accounts = try await accountsWithToken()
        let projects = ProjectStore()
        projects.replace(accountID: a1, projects: [project(id: "only", status: .failure)])
        expectTooltip(
            accounts: accounts,
            projects: projects,
            en: "Your project needs attention.",
            zhHans: "项目需要处理。"
        )
    }

    @Test func allDeployed() async throws {
        let accounts = try await accountsWithToken()
        let projects = ProjectStore()
        projects.replace(accountID: a1, projects: [
            project(id: "ok-a", status: .success),
            project(id: "ok-b", status: .success),
        ])
        expectTooltip(
            accounts: accounts,
            projects: projects,
            en: "All 2 projects are deployed.",
            zhHans: "全部 2 个项目部署正常。"
        )
    }

    @Test func someNeedAttentionPreservesInterpolationOrder() async throws {
        let accounts = try await accountsWithToken()
        let projects = ProjectStore()
        projects.replace(accountID: a1, projects: [
            project(id: "ok", status: .success),
            project(id: "building", status: .active),
            project(id: "fail", status: .failure),
            project(id: "idle", status: .idle),
            project(id: "ok-2", status: .success),
        ])
        // 2 of 5 need attention（orange+red）。zh-Hans 用 %1$lld / %2$lld，顺序反了会变成「5 个项目（共 2 个）」。
        expectTooltip(
            accounts: accounts,
            projects: projects,
            en: "2 of 5 projects need attention.",
            zhHans: "2 个项目（共 5 个）需要处理。"
        )
    }

    @Test func noProjectsYet() async throws {
        let accounts = try await accountsWithToken()
        let projects = ProjectStore()
        expectTooltip(
            accounts: accounts,
            projects: projects,
            en: "No projects yet. Click to add one.",
            zhHans: "还没有项目。点按添加。"
        )
    }

    @Test func statusWordGreenOrangeRedNeutral() {
        #expect(AppHealth.statusWord(.green, locale: en) == "deployed")
        #expect(AppHealth.statusWord(.orange, locale: en) == "building")
        #expect(AppHealth.statusWord(.red, locale: en) == "failed")
        #expect(AppHealth.statusWord(.neutral, locale: en) == "idle")
        #expect(AppHealth.statusWord(.green, locale: zhHans) == "已部署")
        #expect(AppHealth.statusWord(.orange, locale: zhHans) == "构建中")
        #expect(AppHealth.statusWord(.red, locale: zhHans) == "失败")
        #expect(AppHealth.statusWord(.neutral, locale: zhHans) == "空闲")
    }
}
