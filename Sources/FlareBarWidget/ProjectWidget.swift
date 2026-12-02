import SwiftUI
import WidgetKit
import FlareWidgetShared

@main
struct ProjectWidget: Widget {
    static let kind = ProjectStatusWidget.kind

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: Self.kind,
            intent: SelectProjectIntent.self,
            provider: ProjectTimelineProvider()
        ) { entry in
            ProjectWidgetView(entry: entry)
        }
        .configurationDisplayName("FlareBar production status")
        .description("See the production deployment status of one Pages project")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
