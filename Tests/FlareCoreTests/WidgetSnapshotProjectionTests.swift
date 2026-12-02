import Foundation
import Testing
@testable import FlareCore
import FlareWidgetShared

@MainActor
struct WidgetSnapshotProjectionTests {
    private func account(_ id: String, name: String, invalid: Bool = false) -> StoredAccount {
        StoredAccount(
            account: CloudflareAccount(id: id, name: name),
            state: invalid ? .tokenInvalid : .upToDate
        )
    }

    private func deployment(
        id: String,
        status: StageStatus?,
        env: String = "production",
        url: String? = "https://ok.pages.dev",
        createdOn: Date? = nil,
        modifiedOn: Date? = nil
    ) -> Deployment {
        Deployment(
            id: id,
            environment: env,
            url: url,
            aliases: nil,
            latestStage: status.map { Stage(name: "deploy", status: $0, startedOn: nil, endedOn: nil) },
            stages: nil,
            deploymentTrigger: nil,
            createdOn: createdOn,
            modifiedOn: modifiedOn,
            isSkipped: nil
        )
    }

    private func project(
        id: String,
        name: String,
        canonical: Deployment?
    ) -> PagesProject {
        PagesProject(
            id: id, name: name, subdomain: nil, productionBranch: "main",
            createdOn: nil, canonicalDeployment: canonical
        )
    }

    @Test func canonicalSuccessIgnoresPreviewFailure() {
        let production = deployment(id: "prod", status: .success)
        let pages = project(id: "p1", name: "site", canonical: production)
        let snapshot = WidgetSnapshotProjection.projectSnapshot(pages)
        #expect(snapshot.status == .success)
        #expect(snapshot.deploymentID == "prod")
        #expect(snapshot.url == URL(string: "https://ok.pages.dev"))
    }

    @Test func productionUpdatedAtPrefersModifiedOn() {
        let created = Date(timeIntervalSince1970: 100)
        let modified = Date(timeIntervalSince1970: 200)
        let withModified = WidgetSnapshotProjection.projectSnapshot(
            project(
                id: "p",
                name: "site",
                canonical: deployment(id: "d", status: .success, createdOn: created, modifiedOn: modified)
            )
        )
        #expect(withModified.status == .success)
        #expect(withModified.deploymentUpdatedAt == modified)

        let createdOnly = WidgetSnapshotProjection.projectSnapshot(
            project(
                id: "p",
                name: "site",
                canonical: deployment(id: "d", status: .success, createdOn: created, modifiedOn: nil)
            )
        )
        #expect(createdOnly.deploymentUpdatedAt == created)
    }

    @Test func statusMappingAndMissingURL() {
        #expect(WidgetSnapshotProjection.status(of: deployment(id: "a", status: .active)) == .active)
        #expect(WidgetSnapshotProjection.status(of: deployment(id: "f", status: .failure)) == .failure)
        #expect(WidgetSnapshotProjection.status(of: deployment(id: "u", status: nil)) == .unknown)
        let none = WidgetSnapshotProjection.projectSnapshot(project(id: "p", name: "empty", canonical: nil))
        #expect(none.status == .none)
        #expect(none.deploymentID == nil)
        let badURL = WidgetSnapshotProjection.projectSnapshot(
            project(id: "p", name: "x", canonical: deployment(id: "d", status: .success, url: "http://insecure.example"))
        )
        #expect(badURL.url == nil)
        let noHost = WidgetSnapshotProjection.httpsURL(from: "https://")
        #expect(noHost == nil)
    }

    @Test func accountARefreshDoesNotStampAccountB() {
        let store = ProjectStore()
        store.replace(accountID: "a", projects: [project(id: "p", name: "site", canonical: deployment(id: "d", status: .success))])
        let aTime = store.lastUpdatedByAccount["a"]
        #expect(aTime != nil)
        #expect(store.lastUpdatedByAccount["b"] == nil)

        let previous = WidgetSnapshot(
            version: 1,
            accounts: [
                WidgetAccountSnapshot(
                    id: "b",
                    name: "B",
                    tokenInvalid: false,
                    refreshedAt: Date(timeIntervalSince1970: 50),
                    projects: [
                        WidgetProjectSnapshot(
                            id: "old", name: "kept", deploymentID: "old-d",
                            status: .success, deploymentUpdatedAt: nil, url: nil
                        )
                    ]
                )
            ]
        )
        let snapshot = WidgetSnapshotProjection.make(
            accounts: [account("a", name: "A"), account("b", name: "B")],
            projects: store,
            previous: previous
        )
        let b = snapshot.accounts.first { $0.id == "b" }
        #expect(b?.refreshedAt == Date(timeIntervalSince1970: 50))
        #expect(b?.projects.map(\.id) == ["old"])
        let a = snapshot.accounts.first { $0.id == "a" }
        #expect(a?.refreshedAt == aTime)
        #expect(a?.projects.map(\.id) == ["p"])
    }

    @Test func emptySuccessListRemovesProjects() {
        let store = ProjectStore()
        store.replace(accountID: "a", projects: [])
        let previous = WidgetSnapshot(
            version: 1,
            accounts: [
                WidgetAccountSnapshot(
                    id: "a", name: "A", tokenInvalid: false,
                    refreshedAt: Date(timeIntervalSince1970: 1),
                    projects: [
                        WidgetProjectSnapshot(
                            id: "gone", name: "gone", deploymentID: "d",
                            status: .success, deploymentUpdatedAt: nil, url: nil
                        )
                    ]
                )
            ]
        )
        let snapshot = WidgetSnapshotProjection.make(
            accounts: [account("a", name: "A")],
            projects: store,
            previous: previous
        )
        #expect(snapshot.accounts[0].projects.isEmpty)
        #expect(snapshot.accounts[0].refreshedAt == store.lastUpdatedByAccount["a"])
    }

    @Test func tokenInvalidClearsVisibleProjects() {
        let store = ProjectStore()
        store.replace(
            accountID: "a",
            projects: [project(id: "p", name: "site", canonical: deployment(id: "d", status: .success))]
        )
        let snapshot = WidgetSnapshotProjection.make(
            accounts: [account("a", name: "A", invalid: true)],
            projects: store,
            previous: nil
        )
        #expect(snapshot.accounts[0].tokenInvalid)
        #expect(snapshot.accounts[0].projects.isEmpty)
    }

    @Test func revokedAccountRemovedAndNotReplacedBySameName() {
        let store = ProjectStore()
        store.replace(
            accountID: "keep",
            projects: [project(id: "p-keep", name: "site", canonical: deployment(id: "d", status: .success))]
        )
        let previous = WidgetSnapshot(
            version: 1,
            accounts: [
                WidgetAccountSnapshot(
                    id: "gone", name: "site-owner", tokenInvalid: false,
                    refreshedAt: Date(timeIntervalSince1970: 9),
                    projects: [
                        WidgetProjectSnapshot(
                            id: "p-gone", name: "site", deploymentID: "old",
                            status: .success, deploymentUpdatedAt: nil, url: nil
                        )
                    ]
                )
            ]
        )
        let snapshot = WidgetSnapshotProjection.make(
            accounts: [account("keep", name: "site-owner")],
            projects: store,
            previous: previous
        )
        #expect(snapshot.accounts.map(\.id) == ["keep"])
        #expect(snapshot.accounts[0].projects.map(\.id) == ["p-keep"])
    }

    @Test func restoreWithoutRefreshKeepsPreviousTimestamp() {
        let store = ProjectStore()
        let previousTime = Date(timeIntervalSince1970: 123)
        let previous = WidgetSnapshot(
            version: 1,
            accounts: [
                WidgetAccountSnapshot(
                    id: "a", name: "A", tokenInvalid: false, refreshedAt: previousTime,
                    projects: [
                        WidgetProjectSnapshot(
                            id: "p", name: "site", deploymentID: "d",
                            status: .failure, deploymentUpdatedAt: nil, url: nil
                        )
                    ]
                )
            ]
        )
        let snapshot = WidgetSnapshotProjection.make(
            accounts: [account("a", name: "A")],
            projects: store,
            previous: previous
        )
        #expect(snapshot.accounts[0].refreshedAt == previousTime)
        #expect(snapshot.accounts[0].projects.map(\.status) == [.failure])
    }

    @Test func accountsAndProjectsAreSortedByID() {
        let store = ProjectStore()
        store.replace(
            accountID: "z",
            projects: [
                project(id: "p2", name: "b", canonical: nil),
                project(id: "p1", name: "a", canonical: nil),
            ]
        )
        store.replace(accountID: "a", projects: [])
        let snapshot = WidgetSnapshotProjection.make(
            accounts: [account("z", name: "Z"), account("a", name: "A")],
            projects: store,
            previous: nil
        )
        #expect(snapshot.accounts.map(\.id) == ["a", "z"])
        #expect(snapshot.accounts[1].projects.map(\.id) == ["p1", "p2"])
    }
}

@MainActor
struct ProjectStorePerAccountTimeTests {
    @Test func replaceClearResetAreAccountScoped() {
        let store = ProjectStore()
        store.replace(accountID: "a", projects: [])
        let aTime = store.lastUpdatedByAccount["a"]
        store.replace(accountID: "b", projects: [])
        #expect(store.lastUpdatedByAccount["a"] == aTime)
        #expect(store.lastUpdatedByAccount["b"] != nil)
        #expect(store.lastUpdated == store.lastUpdatedByAccount["b"])

        store.clear(accountID: "a")
        #expect(store.lastUpdatedByAccount["a"] == nil)
        #expect(store.lastUpdatedByAccount["b"] != nil)

        store.reset()
        #expect(store.lastUpdatedByAccount.isEmpty)
        #expect(store.lastUpdated == nil)
    }
}
