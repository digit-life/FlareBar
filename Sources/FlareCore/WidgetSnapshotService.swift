import Foundation
import FlareWidgetShared
import os

/// Widget 快照管线唯一入口：投影 → 身份比较 → 写盘 → 是否值得 reloadTimelines。
/// 投影（WidgetSnapshotProjection，纯函数）与文件读写（WidgetSnapshotStore）都只被这里编排；
/// 过期阈值、重载节流各只有一份；App 侧无签名降级（App Group 前缀缺失即跳过写盘）也只在这里。
/// App 侧只剩「观察 store 变化 → 调 publish → 需要时 WidgetCenter.reload」。
@MainActor
public final class WidgetSnapshotService {
    private static let log = Logger(subsystem: FlareLog.subsystem, category: "widget")

    /// App Group 容器下的快照文件；无签名构建解析不出 Team 前缀时为 nil（管线整体停摆）。
    private let fileURL: URL?
    /// 本进程写过就用内存副本做 previous；只有启动后首次才读盘（文件只有本 app 写，Widget 只读）。
    private var lastWritten: WidgetSnapshot?
    private var lastReloadAt: Date?

    public init(fileURL: URL? = WidgetSnapshotLocation.fileURL()) {
        self.fileURL = fileURL
    }

    /// stores 变化后调用。返回 true = 应执行 `WidgetCenter.reloadTimelines`：
    /// 快照身份（去掉 refreshedAt）变化，或距上次重载已超过节流间隔。
    /// 身份不变且未到重载节流点时不写盘（刷新时间前移不单独落盘）；写盘失败按无写入处理（Widget 端沿用旧文件），不触发重载。
    @discardableResult
    public func publish(
        accounts: [StoredAccount],
        projects: ProjectStore,
        now: Date = Date()
    ) -> Bool {
        guard let fileURL else {
            Self.log.debug("skip widget snapshot write: App Group Team prefix missing")
            return false
        }
        let store = WidgetSnapshotStore(fileURL: fileURL)
        let previous = lastWritten ?? (try? store.read())
        let snapshot = WidgetSnapshotProjection.make(
            accounts: accounts,
            projects: projects,
            previous: previous
        )
        guard snapshot != lastWritten else { return false }
        // 身份（去掉 refreshedAt）没变且还没到重载节流点：只有刷新时间前移，Widget 不会被重载、也就不会来读，
        // 不写盘（原先每轮轮询都重写一次文件）。下一次到节流点时写入的仍是最新的 refreshedAt。
        let identityChanged = Self.coreIdentity(lastWritten) != Self.coreIdentity(snapshot)
        guard identityChanged || shouldReloadForRefreshTime(now: now) else { return false }
        do {
            try store.write(snapshot)
        } catch {
            return false
        }
        lastWritten = snapshot
        lastReloadAt = now
        return true
    }

    private func shouldReloadForRefreshTime(now: Date) -> Bool {
        guard let lastReloadAt else { return true }
        return now.timeIntervalSince(lastReloadAt) >= WidgetSnapshotPolicy.reloadThrottle
    }

    /// 去 refreshedAt 的身份：刷新时间戳每轮都变，不构成「值得打断 Widget」的变化。
    private static func coreIdentity(_ snapshot: WidgetSnapshot?) -> WidgetSnapshot? {
        guard let snapshot else { return nil }
        return WidgetSnapshot(
            version: snapshot.version,
            accounts: snapshot.accounts.map { account in
                WidgetAccountSnapshot(
                    id: account.id,
                    name: account.name,
                    tokenInvalid: account.tokenInvalid,
                    refreshedAt: nil,
                    projects: account.projects
                )
            }
        )
    }
}
