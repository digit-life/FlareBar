import Testing
import Foundation
@testable import FlareCore

// MARK: - PollingEngine 可打断睡眠的竞态（review P3）：全部用注入的受控睡眠，不靠真实时长碰运气。
// 参照 ConcurrentRefreshTests 的注入写法：gate 放行即事件，断言只认事件顺序。

/// 等条件成立；30s 未成立记失败并返回 false。
/// GitHub-hosted macOS 上并行 `@MainActor` 测试会饿死轮询循环，5s 经常不够。
@MainActor
@discardableResult
private func waitFor(
    _ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation
) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(30)
    while !condition() {
        if ContinuousClock.now > deadline {
            Issue.record("waitFor timed out", sourceLocation: sourceLocation)
            return false
        }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return true
}

/// 竞态测试用受控睡眠：记录每次请求的档位；每个调用挂起在各自的门上，按记录序由测试放行。
/// 故意不响应取消：被 wake 打断的旧计时器要能在 gate 放行后「正常走完」finishSleepTimer，
/// generation 判定（旧代不补 wake）才会被真正测到，而不是被 cancel 抢先吞掉。
/// 收尾必须 releaseAll（见各用例 defer），否则挂起的计时器任务泄漏。
/// 单次 resume 不变量：continuation 要么登记进 waiters（只被 release / releaseAll 取出时 resume 一次），
/// 要么登记时即判定立即放行（pendingReleases 命中 / 已 releasedAll）且不进 waiters——
/// 先 append 再 resume 会让 releaseAll 二次 resume 同一 continuation（SWIFT TASK CONTINUATION MISUSE）。
/// durations.append 与登记判定在同一把锁内完成：logged 增长时 waiter 要么已受控、要么已立即放行。
private final class GatedSleep: @unchecked Sendable {
    private let lock = NSLock()
    private var durations: [Duration] = []
    private var waiters: [(index: Int, cont: CheckedContinuation<Void, Never>)] = []
    private var pendingReleases: Set<Int> = []
    private var releasedAll = false
    private var nextIndex = 0

    var logged: [Duration] {
        lock.withLock { durations }
    }

    func sleep(_ duration: Duration) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let resumeNow: Bool = lock.withLock {
                durations.append(duration)
                let index = nextIndex
                nextIndex += 1
                if releasedAll || pendingReleases.remove(index) != nil {
                    return true   // 不进 waiters：锁外只 resume 这一次，releaseAll 不可能再碰到它
                }
                waiters.append((index, cont))
                return false
            }
            if resumeNow { cont.resume() }
        }
    }

    /// 放行第 index 次调用（0 起，按 durations 记录序）。该调用尚未登记（竞态窗口）时记住待放行，
    /// 登记时立即放行。
    func release(_ index: Int) {
        let cont: CheckedContinuation<Void, Never>? = lock.withLock {
            if let position = waiters.firstIndex(where: { $0.index == index }) {
                return waiters.remove(at: position).cont
            }
            pendingReleases.insert(index)
            return nil
        }
        cont?.resume()
    }

    /// 放行全部在途等待（收尾清场，防悬挂任务泄漏）。置位后新到的登记直接放行，不再入队。
    func releaseAll() {
        let all: [CheckedContinuation<Void, Never>] = lock.withLock {
            releasedAll = true
            let all = waiters.map(\.cont)
            waiters = []
            return all
        }
        all.forEach { $0.resume() }
    }
}

/// 面板态持有者：panelState 闭包与测试同在 MainActor 读写字段。
private final class PanelHolder: @unchecked Sendable {
    var state: PollingEngine.PanelState = .closed
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct PollingWakeRaceTests {
    private let a1 = "000000000000000000000000000000a1"

    private func makeAPI() -> FakeAPI {
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: a1, name: "One")])
        api.projectsResult = .success([sampleProject()])
        return api
    }

    private func makeAccounts(api: FakeAPI) async throws -> AccountStore {
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api)
        _ = try await accounts.addToken("tok")
        return accounts
    }

    private func sampleProject() -> PagesProject {
        PagesProject(
            id: "p1", name: "site", subdomain: nil, productionBranch: "main", createdOn: nil,
            canonicalDeployment: nil
        )
    }

    private func projectsCalls(_ api: FakeAPI) -> Int {
        api.calls.filter { $0.endpoint == "projects" }.count
    }

    @Test func panelReopenWakesImmediatelyAndAdoptsOpenInterval() async throws {
        // 面板关闭→打开：wake 打断关闭档睡眠，立即 tick；下一档直接落到打开档 10s，不等 60s 到期
        let api = makeAPI()
        let accounts = try await makeAccounts(api: api)
        let projects = ProjectStore()
        let gate = GatedSleep()
        let panel = PanelHolder()
        let engine = PollingEngine(api: api, accounts: accounts, projects: projects) { duration in
            await gate.sleep(duration)
        }
        defer {
            engine.stop()
            gate.releaseAll()
        }
        engine.start(panelState: { panel.state })

        // 首轮 tick 完成，进入关闭档 60s 睡眠
        await waitFor { self.projectsCalls(api) == 1 }
        await waitFor { gate.logged == [.seconds(60)] }

        panel.state = .open
        engine.wake()
        await waitFor { self.projectsCalls(api) == 2 && gate.logged == [.seconds(60), .seconds(10)] }
        #expect(gate.logged == [.seconds(60), .seconds(10)])
    }

    @Test func stopMidSleepEndsTheLoopWithoutAnotherTick() async throws {
        // 睡眠中途 stop()：循环取消退出；旧计时器之后到点只落成待处理标记，不再驱动 tick
        let api = makeAPI()
        let accounts = try await makeAccounts(api: api)
        let projects = ProjectStore()
        let gate = GatedSleep()
        let engine = PollingEngine(api: api, accounts: accounts, projects: projects) { duration in
            await gate.sleep(duration)
        }
        defer {
            engine.stop()
            gate.releaseAll()
        }
        engine.start(panelState: { .closed })
        await waitFor { self.projectsCalls(api) == 1 }
        await waitFor { gate.logged == [.seconds(60)] }

        engine.stop()
        // 放行全部计时器：循环已取消，到点的计时器不能再产生 tick
        gate.releaseAll()
        try await Task.sleep(for: .milliseconds(100))
        #expect(self.projectsCalls(api) == 1)
        #expect(gate.logged == [.seconds(60)])
    }

    @Test func consecutiveWakesWhileTickIsInFlightCauseOnlyOneExtraTick() async throws {
        // 连续 wake() 且此刻没有任何睡眠在进行：只记一个待处理标记，
        // 下一次睡眠直接放行（不产生第二次睡眠请求）→ 至多多 tick 一次
        let api = makeAPI()
        api.suspendProjectsFor = [a1]   // tick #1 挂在 projects 上：保证此刻没有睡眠在进行
        let accounts = try await makeAccounts(api: api)
        let projects = ProjectStore()
        let gate = GatedSleep()
        let engine = PollingEngine(api: api, accounts: accounts, projects: projects) { duration in
            await gate.sleep(duration)
        }
        defer {
            engine.stop()
            api.suspendProjectsFor = []
            api.resumeProjects(a1)
            gate.releaseAll()
        }
        engine.start(panelState: { .closed })
        await waitFor { api.isProjectsSuspended(a1) }

        engine.wake()
        engine.wake()
        engine.wake()

        // 放行 tick #1（先解除挂起，避免 tick #2 再次挂在同一账号上）：
        // 60s 档被待处理标记直接放行（logged 不增长），立即 tick #2 后才真正睡眠
        api.suspendProjectsFor = []
        api.resumeProjects(a1)
        await waitFor { self.projectsCalls(api) == 2 && gate.logged == [.seconds(60)] }
        #expect(gate.logged == [.seconds(60)])
        #expect(self.projectsCalls(api) == 2)
    }

    @Test func staleTimerCompletionDoesNotCauseBackToBackTick() async throws {
        // 计时器与 wake 同时到达：wake 打断睡眠 #1（gen 1）后循环已睡在 gen 2 上；
        // 旧计时器被放行后正常走完 finishSleepTimer(1)——当前代是 2，不得补 wake 出背靠背 tick #3
        let api = makeAPI()
        let accounts = try await makeAccounts(api: api)
        let projects = ProjectStore()
        let gate = GatedSleep()
        let engine = PollingEngine(api: api, accounts: accounts, projects: projects) { duration in
            await gate.sleep(duration)
        }
        defer {
            engine.stop()
            gate.releaseAll()
        }
        engine.start(panelState: { .closed })
        await waitFor { self.projectsCalls(api) == 1 }
        await waitFor { gate.logged == [.seconds(60)] }

        engine.wake()
        await waitFor { self.projectsCalls(api) == 2 }
        await waitFor { gate.logged == [.seconds(60), .seconds(60)] }

        // 放行旧计时器（第 0 次调用）：当前代已是 2 → 不补 wake，循环继续睡在第 1 次调用上
        gate.release(0)
        try await Task.sleep(for: .milliseconds(100))
        #expect(self.projectsCalls(api) == 2)
        #expect(gate.logged == [.seconds(60), .seconds(60)])
    }
}
