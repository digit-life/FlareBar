import Foundation
import Testing
@testable import FlareWidgetShared

struct ProjectWidgetContentTests {
    private let refreshed = Date(timeIntervalSince1970: 1_700_000_000)
    private let updated = Date(timeIntervalSince1970: 1_700_000_100)

    private func project(
        id: String = "p1",
        status: WidgetDeploymentStatus = .success
    ) -> WidgetProjectSnapshot {
        WidgetProjectSnapshot(
            id: id,
            name: "site",
            deploymentID: status == .none ? nil : "d1",
            status: status,
            deploymentUpdatedAt: status == .none ? nil : updated,
            url: status == .none ? nil : URL(string: "https://site.pages.dev")
        )
    }

    private func account(
        id: String = "acc",
        tokenInvalid: Bool = false,
        projects: [WidgetProjectSnapshot]
    ) -> WidgetAccountSnapshot {
        WidgetAccountSnapshot(
            id: id,
            name: "One",
            tokenInvalid: tokenInvalid,
            refreshedAt: refreshed,
            projects: projects
        )
    }

    private func snapshot(_ accounts: [WidgetAccountSnapshot]) -> Result<WidgetSnapshot, Error> {
        .success(WidgetSnapshot(version: 1, accounts: accounts))
    }

    @Test func kindMatchesSystemWidgetGalleryID() {
        #expect(ProjectStatusWidget.kind == "com.flarebar.app.project-status")
    }

    @Test func unconfiguredNeedsProjectSelection() {
        let content = ProjectWidgetContent.resolve(
            reference: nil,
            snapshot: snapshot([]),
            at: refreshed
        )
        #expect(content == .needsConfiguration)
    }

    @Test func missingSnapshotAsksToOpenApp() {
        let content = ProjectWidgetContent.resolve(
            reference: ProjectReference(accountID: "acc", projectID: "p1"),
            snapshot: .failure(WidgetSnapshotStoreError.missing),
            at: refreshed
        )
        #expect(content == .snapshotUnavailable)
    }

    @Test func selectedProjectShowsProductionStatusAndUpdatedAt() throws {
        let selected = project()
        let other = WidgetProjectSnapshot(
            id: "p2",
            name: "other",
            deploymentID: "d2",
            status: .failure,
            deploymentUpdatedAt: updated,
            url: URL(string: "https://other.pages.dev")
        )
        let acc = account(projects: [other, selected])
        let content = ProjectWidgetContent.resolve(
            reference: ProjectReference(accountID: "acc", projectID: "p1"),
            snapshot: snapshot([acc]),
            at: refreshed.addingTimeInterval(299)
        )
        guard case .status(let account, let project, let isStale) = content else {
            Issue.record("expected status, got \(content)")
            return
        }
        #expect(account.id == "acc")
        #expect(project.id == "p1")
        #expect(project.status == .success)
        #expect(project.deploymentUpdatedAt == updated)
        #expect(project.url == URL(string: "https://site.pages.dev"))
        #expect(!isStale)
    }

    @Test func fiveMinuteBoundaryMarksStale() {
        let acc = account(projects: [project()])
        let fresh = ProjectWidgetContent.resolve(
            reference: ProjectReference(accountID: "acc", projectID: "p1"),
            snapshot: snapshot([acc]),
            at: refreshed.addingTimeInterval(299)
        )
        let stale = ProjectWidgetContent.resolve(
            reference: ProjectReference(accountID: "acc", projectID: "p1"),
            snapshot: snapshot([acc]),
            at: refreshed.addingTimeInterval(300)
        )
        guard case .status(_, _, let freshStale) = fresh else {
            Issue.record("expected status")
            return
        }
        guard case .status(_, _, let staleFlag) = stale else {
            Issue.record("expected status")
            return
        }
        #expect(!freshStale)
        #expect(staleFlag)
    }

    @Test func tokenInvalidHidesProjects() {
        let acc = account(tokenInvalid: true, projects: [project()])
        let content = ProjectWidgetContent.resolve(
            reference: ProjectReference(accountID: "acc", projectID: "p1"),
            snapshot: snapshot([acc]),
            at: refreshed
        )
        #expect(content == .tokenInvalid)
    }

    @Test func unknownAccountOrProjectIsUnavailable() {
        let acc = account(projects: [project()])
        let wrongAccount = ProjectWidgetContent.resolve(
            reference: ProjectReference(accountID: "other", projectID: "p1"),
            snapshot: snapshot([acc]),
            at: refreshed
        )
        let wrongProject = ProjectWidgetContent.resolve(
            reference: ProjectReference(accountID: "acc", projectID: "missing"),
            snapshot: snapshot([acc]),
            at: refreshed
        )
        #expect(wrongAccount == .projectUnavailable)
        #expect(wrongProject == .projectUnavailable)
    }

    @Test func noneStatusUsesStatusCase() {
        let acc = account(projects: [project(status: .none)])
        let content = ProjectWidgetContent.resolve(
            reference: ProjectReference(accountID: "acc", projectID: "p1"),
            snapshot: snapshot([acc]),
            at: refreshed
        )
        guard case .status(_, let project, let isStale) = content else {
            Issue.record("expected status, got \(content)")
            return
        }
        #expect(project.status == .none)
        #expect(project.deploymentUpdatedAt == nil)
        #expect(!isStale)
    }
}

struct WidgetDeploymentStatusMappingTests {
    @Test func tintMapsTerminalAndActiveStatesOthersIdle() {
        let expected: [(WidgetDeploymentStatus, WidgetStatusTint)] = [
            (.active, .active),
            (.idle, .idle),
            (.success, .success),
            (.failure, .failure),
            (.canceled, .idle),
            (.skipped, .idle),
            (.unknown, .idle),
            (.none, .idle),
        ]
        for (status, tint) in expected {
            #expect(status.tint == tint)
        }
        #expect(WidgetDeploymentStatus.none.label == "No production deployment")
    }
}
