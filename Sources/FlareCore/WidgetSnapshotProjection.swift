import Foundation
import FlareWidgetShared

@MainActor
enum WidgetSnapshotProjection {
    static func make(
        accounts: [StoredAccount],
        projects: ProjectStore,
        previous: WidgetSnapshot?
    ) -> WidgetSnapshot {
        let previousByID = Dictionary(
            uniqueKeysWithValues: (previous?.accounts ?? []).map { ($0.id, $0) }
        )
        let snapshots = accounts
            .sorted { $0.account.id < $1.account.id }
            .map { stored in
                projectAccount(
                    stored,
                    projects: projects,
                    previous: previousByID[stored.account.id]
                )
            }
        return WidgetSnapshot(version: 1, accounts: snapshots)
    }

    private static func projectAccount(
        _ stored: StoredAccount,
        projects: ProjectStore,
        previous: WidgetAccountSnapshot?
    ) -> WidgetAccountSnapshot {
        let id = stored.account.id
        let name = stored.account.name
        if stored.state == .tokenInvalid {
            return WidgetAccountSnapshot(
                id: id, name: name, tokenInvalid: true, refreshedAt: nil, projects: []
            )
        }
        if let refreshedAt = projects.lastUpdatedByAccount[id] {
            let list = (projects.projectsByAccount[id] ?? []).sorted { $0.id < $1.id }
            return WidgetAccountSnapshot(
                id: id,
                name: name,
                tokenInvalid: false,
                refreshedAt: refreshedAt,
                projects: list.map(projectSnapshot)
            )
        }
        if let previous, !previous.tokenInvalid {
            let displayName = (name == id) ? previous.name : name
            return WidgetAccountSnapshot(
                id: id,
                name: displayName,
                tokenInvalid: false,
                refreshedAt: previous.refreshedAt,
                projects: previous.projects
            )
        }
        return WidgetAccountSnapshot(
            id: id, name: name, tokenInvalid: false, refreshedAt: nil, projects: []
        )
    }

    static func projectSnapshot(_ project: PagesProject) -> WidgetProjectSnapshot {
        guard let canonical = project.canonicalDeployment else {
            return WidgetProjectSnapshot(
                id: project.id,
                name: project.name,
                deploymentID: nil,
                status: .none,
                deploymentUpdatedAt: nil,
                url: nil
            )
        }
        return WidgetProjectSnapshot(
            id: project.id,
            name: project.name,
            deploymentID: canonical.id,
            status: status(of: canonical),
            deploymentUpdatedAt: canonical.modifiedOn ?? canonical.createdOn,
            url: httpsURL(from: canonical.url)
        )
    }

    static func status(of deployment: Deployment) -> WidgetDeploymentStatus {
        switch deployment.latestStage?.status {
        case .active: return .active
        case .idle: return .idle
        case .success: return .success
        case .failure: return .failure
        case .canceled: return .canceled
        case .skipped: return .skipped
        case .unknown, .none: return .unknown
        }
    }

    static func httpsURL(from raw: String?) -> URL? {
        guard let raw, let url = URL(string: raw) else { return nil }
        guard url.scheme?.lowercased() == "https" else { return nil }
        guard let host = url.host, !host.isEmpty else { return nil }
        return url
    }
}
