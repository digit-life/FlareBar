import SwiftUI
import WidgetKit
import FlareWidgetShared

struct ProjectWidgetView: View {
    var entry: ProjectEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            switch entry.content {
            case .needsConfiguration:
                emptyText("Edit the widget to pick a project")
                    .widgetURL(URL(string: "flarebar://open"))
            case .snapshotUnavailable:
                emptyText("Open FlareBar to sync projects")
                    .widgetURL(URL(string: "flarebar://open"))
            case .tokenInvalid:
                emptyText("Credentials are stale; open FlareBar")
                    .widgetURL(URL(string: "flarebar://open"))
            case .projectUnavailable:
                emptyText("The project is unavailable; pick another one")
                    .widgetURL(URL(string: "flarebar://open"))
            case .status(let account, let project, let isStale):
                statusView(account: account, project: project, isStale: isStale)
                    .widgetURL(ProjectReference(accountID: account.id, projectID: project.id).url)
            }
        }
        .containerBackground(for: .widget) {
            Color.clear
        }
    }

    private func emptyText(_ text: LocalizedStringResource) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.primary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func statusView(
        account: WidgetAccountSnapshot,
        project: WidgetProjectSnapshot,
        isStale: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(project.name)
                .font(.headline)
                .lineLimit(1)
            if family == .systemMedium {
                Text(account.name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text("Production")
                .font(.caption2)
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                Circle()
                    .fill(statusColor(project.status.tint))
                    .frame(width: 8, height: 8)
                Text(project.status.label)
                    .font(.callout)
                    .lineLimit(1)
            }
            if let updated = project.deploymentUpdatedAt {
                Text("Deployed \(updated, format: .relative(presentation: .named))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if let refreshed = account.refreshedAt {
                Text("Synced \(refreshed, format: .relative(presentation: .named))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if isStale {
                Text("Data may be stale")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
            if family == .systemMedium, let url = project.url {
                Link("Visit deployment", destination: url)
                    .font(.caption)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func statusColor(_ tint: WidgetStatusTint) -> Color {
        switch tint {
        case .success: return .green
        case .active: return .orange
        case .failure: return .red
        case .idle: return .gray
        }
    }
}
