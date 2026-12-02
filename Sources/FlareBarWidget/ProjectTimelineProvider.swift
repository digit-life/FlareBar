import Foundation
import WidgetKit
import FlareWidgetShared

struct ProjectEntry: TimelineEntry {
    var date: Date
    var configuration: SelectProjectIntent
    var content: ProjectWidgetContent

    static var placeholder: ProjectEntry {
        let account = WidgetAccountSnapshot(
            id: "preview-account",
            name: "Example",
            tokenInvalid: false,
            refreshedAt: Date(),
            projects: [
                WidgetProjectSnapshot(
                    id: "preview-project",
                    name: "example-site",
                    deploymentID: "d1",
                    status: .success,
                    deploymentUpdatedAt: Date(),
                    url: URL(string: "https://example.pages.dev")
                )
            ]
        )
        return ProjectEntry(
            date: Date(),
            configuration: SelectProjectIntent(),
            content: .status(account: account, project: account.projects[0], isStale: false)
        )
    }
}

struct ProjectTimelineProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> ProjectEntry {
        .placeholder
    }

    func snapshot(for configuration: SelectProjectIntent, in context: Context) async -> ProjectEntry {
        if context.isPreview {
            return .placeholder
        }
        return makeEntry(at: Date(), configuration: configuration)
    }

    func timeline(for configuration: SelectProjectIntent, in context: Context) async -> Timeline<ProjectEntry> {
        let now = Date()
        let current = makeEntry(at: now, configuration: configuration)
        // 过期阈值与 isStale 同源（WidgetSnapshotPolicy），条目与下次请求时刻由 content.timelinePlan 决策
        let plan = current.content.timelinePlan(at: now)
        var entries = [current]
        if let staleAt = plan.staleAt {
            entries.append(makeEntry(at: staleAt, configuration: configuration))
        }
        return Timeline(entries: entries, policy: .after(plan.refreshAfter))
    }

    private func makeEntry(at date: Date, configuration: SelectProjectIntent) -> ProjectEntry {
        ProjectEntry(date: date, configuration: configuration, content: content(at: date, configuration: configuration))
    }

    private func content(at date: Date, configuration: SelectProjectIntent) -> ProjectWidgetContent {
        guard let entity = configuration.project else { return .needsConfiguration }
        guard let reference = optionalReference(entity) else { return .projectUnavailable }
        return ProjectWidgetContent.resolve(
            reference: reference,
            snapshot: WidgetSnapshotStore.loadDefault(),
            at: date
        )
    }

    private func optionalReference(_ entity: ProjectEntity) -> ProjectReference? {
        entity.reference
    }
}
