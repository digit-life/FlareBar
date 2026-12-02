import Foundation
import Observation
import WidgetKit
import FlareCore
import FlareWidgetShared

/// App 侧只剩「观察 store 变化 → 调 publish → 需要时 reload」；
/// 投影、身份比较、写盘、节流决策都在 FlareCore 的 WidgetSnapshotService。
@MainActor
final class WidgetSnapshotPublisher {
    static let kind = ProjectStatusWidget.kind

    private let accounts: AccountStore
    private let projects: ProjectStore
    private let service: WidgetSnapshotService
    private var started = false

    init(accounts: AccountStore, projects: ProjectStore, service: WidgetSnapshotService = WidgetSnapshotService()) {
        self.accounts = accounts
        self.projects = projects
        self.service = service
    }

    func start() {
        guard !started else { return }
        started = true
        publish()
        observe()
    }

    private func observe() {
        withObservationTracking {
            _ = accounts.accounts
            _ = projects.projectsByAccount
            _ = projects.lastUpdatedByAccount
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.publish()
                self?.observe()
            }
        }
    }

    private func publish() {
        if service.publish(accounts: accounts.accounts, projects: projects) {
            WidgetCenter.shared.reloadTimelines(ofKind: Self.kind)
        }
    }
}
