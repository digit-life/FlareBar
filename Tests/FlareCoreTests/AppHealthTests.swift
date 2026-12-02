import Foundation
import Testing
@testable import FlareCore

@MainActor
struct AppHealthTests {
    private let a1 = "000000000000000000000000000000a1"
    private let a2 = "000000000000000000000000000000a2"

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

    @Test func noTokenIsBlockedEvenIfProjectsAreRed() {
        let accounts = store()
        let projects = ProjectStore()
        projects.replace(accountID: a1, projects: [project(id: "fail", status: .failure)])
        #expect(AppHealth.status(accounts: accounts, projects: projects) == .blocked)
    }

    @Test func allAccountsInvalidIsBlockedEvenIfProjectsAreRed() async throws {
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: a1, name: "One")])
        let accounts = store(api)
        _ = try await accounts.addToken("tok")
        accounts.markInvalid(accountID: a1, failure: .tokenInvalid)
        let projects = ProjectStore()
        projects.replace(accountID: a1, projects: [project(id: "fail", status: .failure)])
        #expect(accounts.allAccountsInvalid)
        #expect(AppHealth.status(accounts: accounts, projects: projects) == .blocked)
    }

    @Test func oneInvalidAccountDoesNotBlockRedOnAnother() async throws {
        let api = FakeAPI()
        api.accountsResult = .success([
            CloudflareAccount(id: a1, name: "One"),
            CloudflareAccount(id: a2, name: "Two"),
        ])
        let accounts = store(api)
        _ = try await accounts.addToken("tok")
        accounts.markInvalid(accountID: a1, failure: .tokenInvalid)
        let projects = ProjectStore()
        projects.replace(accountID: a2, projects: [project(id: "fail", status: .failure)])
        #expect(!accounts.allAccountsInvalid)
        #expect(AppHealth.status(accounts: accounts, projects: projects) == .red)
    }

    @Test func validTokenFollowsWorstStatus() async throws {
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: a1, name: "One")])
        let accounts = store(api)
        _ = try await accounts.addToken("tok")
        let projects = ProjectStore()

        #expect(AppHealth.status(accounts: accounts, projects: projects) == .neutral)

        projects.replace(accountID: a1, projects: [project(id: "ok", status: .success)])
        #expect(AppHealth.status(accounts: accounts, projects: projects) == .green)

        projects.replace(accountID: a1, projects: [
            project(id: "ok", status: .success),
            project(id: "building", status: .active),
        ])
        #expect(AppHealth.status(accounts: accounts, projects: projects) == .orange)

        projects.replace(accountID: a1, projects: [
            project(id: "ok", status: .success),
            project(id: "building", status: .active),
            project(id: "fail", status: .failure),
        ])
        #expect(AppHealth.status(accounts: accounts, projects: projects) == .red)

        projects.replace(accountID: a1, projects: [project(id: "idle", status: .idle)])
        #expect(AppHealth.status(accounts: accounts, projects: projects) == .neutral)
    }
}
