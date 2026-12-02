import AppIntents
import Foundation
import FlareWidgetShared

struct ProjectEntity: AppEntity, Hashable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Project"
    static let defaultQuery = ProjectEntityQuery()

    var id: String
    var displayName: String
    var reference: ProjectReference

    init(reference: ProjectReference, displayName: String) {
        self.id = reference.url.absoluteString
        self.displayName = displayName
        self.reference = reference
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: LocalizedStringResource(stringLiteral: displayName))
    }
}

struct ProjectEntityQuery: EntityQuery {
    func entities(for identifiers: [ProjectEntity.ID]) async throws -> [ProjectEntity] {
        let available = suggested()
        return identifiers.compactMap { identifier in
            guard let url = URL(string: identifier),
                  let reference = ProjectReference(url: url)
            else {
                return nil
            }
            if let match = available.first(where: { $0.reference == reference }) {
                return match
            }
            return ProjectEntity(reference: reference, displayName: reference.projectID)
        }
    }

    func suggestedEntities() async throws -> [ProjectEntity] {
        suggested()
    }

    private func suggested() -> [ProjectEntity] {
        guard case .success(let snapshot) = WidgetSnapshotStore.loadDefault() else { return [] }
        let nameCounts = Dictionary(grouping: snapshot.accounts.filter { !$0.tokenInvalid }, by: \.name)
            .mapValues(\.count)
        return snapshot.accounts.flatMap { account -> [ProjectEntity] in
            guard !account.tokenInvalid else { return [] }
            let accountLabel: String
            if (nameCounts[account.name] ?? 0) > 1 {
                let shortID = String(account.id.prefix(8))
                accountLabel = "\(account.name) \(shortID)"
            } else {
                accountLabel = account.name
            }
            return account.projects.map { project in
                ProjectEntity(
                    reference: ProjectReference(accountID: account.id, projectID: project.id),
                    displayName: "\(project.name) · \(accountLabel)"
                )
            }
        }
    }
}

struct SelectProjectIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Select Project"
    static let description = IntentDescription("Choose the Pages project whose production status is shown")

    @Parameter(title: "Project")
    var project: ProjectEntity?
}
