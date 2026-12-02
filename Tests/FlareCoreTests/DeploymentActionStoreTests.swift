import Testing
import Foundation
@testable import FlareCore

@MainActor
struct DeploymentActionStoreTests {
    private struct Boom: Error {}

    private let a = DeploymentStore.Selection(accountID: "acc", projectName: "a")
    private let b = DeploymentStore.Selection(accountID: "acc", projectName: "b")

    private func dep(id: String) -> Deployment {
        Deployment(
            id: id, environment: "production", url: nil, aliases: nil,
            latestStage: Stage(name: "deploy", status: .success, startedOn: nil, endedOn: nil),
            stages: nil, deploymentTrigger: nil, createdOn: nil, modifiedOn: nil, isSkipped: nil
        )
    }

    /// 子 Task 跑 perform；operation 先信号已进入再挂起。返回时 operation 已进入
    /// （若回归成不调用 operation，perform 返回即 finish 信号流，断言失败而非卡死）。
    private func startSuspended(
        _ store: DeploymentStore,
        matching: DeploymentStore.Selection,
        deploymentID: String,
        error: (any Error)? = nil
    ) async -> (task: Task<DeploymentStore.Outcome, Never>, release: () -> Void) {
        let (entered, enteredC) = AsyncStream<Void>.makeStream()
        let (gate, gateC) = AsyncStream<Void>.makeStream()
        let task = Task { @MainActor in
            let outcome = await store.perform(matching: matching, deploymentID: deploymentID) {
                enteredC.yield()
                for await _ in gate { break }
                if let error { throw error }
            }
            enteredC.finish()
            return outcome
        }
        var didEnter = false
        for await _ in entered { didEnter = true; break }
        #expect(didEnter, "operation 未进入")
        return (task, { gateC.yield() })
    }

    /// 给当前选中项目留下一条 actionError（经 perform 失败路径）。
    private func seedActionError(_ store: DeploymentStore, on selection: DeploymentStore.Selection) async {
        let outcome = await store.perform(matching: selection, deploymentID: "seed") {
            throw CloudflareError.api(status: 500, message: "seed", code: nil)
        }
        #expect(outcome == .failed)
    }

    @Test func busySlotIgnoresSecondPerformWithoutRunningOperation() async {
        let store = DeploymentStore()
        store.select(a)
        let first = await startSuspended(store, matching: a, deploymentID: "d1")
        #expect(store.mutatingDeploymentID == "d1")

        var secondEntered = false
        let second = await store.perform(matching: a, deploymentID: "d2") { secondEntered = true }
        #expect(second == .ignored)
        #expect(!secondEntered)
        #expect(store.mutatingDeploymentID == "d1")

        first.release()
        #expect(await first.task.value == .succeeded)
        #expect(store.mutatingDeploymentID == nil)
    }

    @Test func successWhileStillSelectedClearsPriorErrorAndSucceeds() async {
        let api = FakeAPI()
        let store = DeploymentStore()
        store.select(a)
        await seedActionError(store, on: a)
        api.rollbackResult = .success(dep(id: "old"))

        let outcome = await store.perform(matching: a, deploymentID: "old") {
            #expect(store.actionError == nil)
            _ = try await api.rollbackDeployment(
                token: "t", accountID: "acc", projectName: "a", deploymentID: "old"
            )
        }
        #expect(outcome == .succeeded)
        #expect(api.rollbackIDs == ["old"])
        #expect(store.mutatingDeploymentID == nil)
        #expect(store.actionError == nil)
    }

    @Test func failureWhileStillSelectedSurfacesCloudflareUserMessage() async {
        let api = FakeAPI()
        let store = DeploymentStore()
        store.select(a)
        let apiError = CloudflareError.api(status: 400, message: "nope (code 8000055)", code: nil)
        api.retryResult = .failure(apiError)

        let outcome = await store.perform(matching: a, deploymentID: "adhoc") {
            _ = try await api.retryDeployment(
                token: "t", accountID: "acc", projectName: "a", deploymentID: "adhoc"
            )
        }
        #expect(outcome == .failed)
        #expect(api.retryIDs == ["adhoc"])
        #expect(store.mutatingDeploymentID == nil)
        #expect(store.actionError == apiError.userMessage)
    }

    @Test func switchingProjectKeepsLockThenIgnoresWithoutLeakingError() async {
        let store = DeploymentStore()
        store.select(a)
        let first = await startSuspended(
            store, matching: a, deploymentID: "d1",
            error: CloudflareError.api(status: 500, message: "boom", code: nil)
        )
        store.select(b)
        #expect(store.mutatingDeploymentID == "d1")
        #expect(await store.perform(matching: b, deploymentID: "d2") {} == .ignored)

        first.release()
        #expect(await first.task.value == .ignored)
        #expect(store.mutatingDeploymentID == nil)
        #expect(store.actionError == nil)

        // 锁已释放：切回后可再次发起。
        store.select(a)
        #expect(await store.perform(matching: a, deploymentID: "d3") {} == .succeeded)
    }

    @Test func switchingEnvironmentIsNotStaleOnSuccess() async {
        let store = DeploymentStore()
        store.select(a)
        let first = await startSuspended(store, matching: a, deploymentID: "d1")
        store.switchEnvironment(.preview)
        #expect(store.mutatingDeploymentID == "d1")
        first.release()
        #expect(await first.task.value == .succeeded)
        #expect(store.mutatingDeploymentID == nil)
    }

    @Test func switchingEnvironmentIsNotStaleOnFailure() async {
        let store = DeploymentStore()
        store.select(a)
        let apiError = CloudflareError.api(status: 400, message: "nope", code: nil)
        let first = await startSuspended(store, matching: a, deploymentID: "d1", error: apiError)
        store.switchEnvironment(.preview)
        first.release()
        #expect(await first.task.value == .failed)
        #expect(store.actionError == apiError.userMessage)
        #expect(store.mutatingDeploymentID == nil)
    }

    @Test func deselectingBeforeCompletionIgnores() async {
        let store = DeploymentStore()
        store.select(a)
        let first = await startSuspended(store, matching: a, deploymentID: "d1", error: Boom())
        store.select(nil)
        #expect(store.mutatingDeploymentID == "d1")
        first.release()
        #expect(await first.task.value == .ignored)
        #expect(store.mutatingDeploymentID == nil)
        #expect(store.actionError == nil)
    }

    @Test func performForUnselectedProjectRunsButLeavesCurrentPanelError() async {
        let store = DeploymentStore()
        store.select(a)
        await seedActionError(store, on: a)
        let seeded = store.actionError
        #expect(seeded != nil)

        var entered = false
        let outcome = await store.perform(matching: b, deploymentID: "d1") {
            entered = true
            #expect(store.actionError == seeded)
            throw Boom()
        }
        #expect(entered)
        #expect(outcome == .ignored)
        #expect(store.mutatingDeploymentID == nil)
        #expect(store.actionError == seeded)
    }

    @Test func successForUnselectedProjectLeavesCurrentPanelError() async {
        let store = DeploymentStore()
        store.select(a)
        await seedActionError(store, on: a)
        let seeded = store.actionError
        #expect(await store.perform(matching: b, deploymentID: "d1") {} == .ignored)
        #expect(store.mutatingDeploymentID == nil)
        #expect(store.actionError == seeded)
    }

    /// 过期比较的是入参 matching，不是开始时的 selection 快照：开始时选中 A，完成前切到 B → 视为当前面板。
    @Test func matchingSelectedOnlyAtCompletionCountsAsCurrent() async {
        let store = DeploymentStore()
        store.select(a)
        let apiError = CloudflareError.api(status: 409, message: "late", code: nil)
        let first = await startSuspended(store, matching: b, deploymentID: "d1", error: apiError)
        store.select(b)
        first.release()
        #expect(await first.task.value == .failed)
        #expect(store.actionError == apiError.userMessage)
    }

    @Test func performWithNothingSelectedRunsAndIgnores() async {
        let store = DeploymentStore()
        var entered = false
        let outcome = await store.perform(matching: a, deploymentID: "d1") { entered = true }
        #expect(entered)
        #expect(outcome == .ignored)
        #expect(store.mutatingDeploymentID == nil)
        #expect(store.actionError == nil)
    }

    @Test func nonCloudflareErrorsUseActionFallback() async {
        struct Plain: Error {}
        struct Described: LocalizedError { var errorDescription: String? { "人话" } }
        let store = DeploymentStore()
        store.select(a)

        #expect(await store.perform(matching: a, deploymentID: "d1") { throw Plain() } == .failed)
        #expect(store.actionError == "An unknown error occurred; try again later.")
        #expect(!(store.actionError?.contains("Plain") ?? true))

        #expect(await store.perform(matching: a, deploymentID: "d2") { throw Described() } == .failed)
        #expect(store.actionError == "An unknown error occurred; try again later.")
        #expect(store.actionError != "人话")
    }

    @Test func failureReleasesSlotForNextPerform() async {
        let store = DeploymentStore()
        store.select(a)
        #expect(await store.perform(matching: a, deploymentID: "d1") { throw Boom() } == .failed)
        #expect(store.mutatingDeploymentID == nil)
        #expect(await store.perform(matching: a, deploymentID: "d2") {} == .succeeded)
        #expect(store.actionError == nil)
    }

    @Test func busyRejectionLeavesCurrentPanelErrorUntouched() async {
        let store = DeploymentStore()
        store.select(a)
        await seedActionError(store, on: a)
        let seeded = store.actionError
        let first = await startSuspended(store, matching: b, deploymentID: "d1")
        #expect(store.actionError == seeded)
        #expect(await store.perform(matching: a, deploymentID: "d2") {} == .ignored)
        #expect(store.actionError == seeded)
        first.release()
        _ = await first.task.value
    }

    @Test func switchingEnvironmentDropsTheStaleActionError() async {
        let store = DeploymentStore()
        store.select(a)
        await seedActionError(store, on: a)
        #expect(store.actionError != nil)

        // 同环境再切一次是 no-op：错误还在
        store.switchEnvironment(.production)
        #expect(store.actionError != nil)

        store.switchEnvironment(.preview)
        #expect(store.actionError == nil)

        await seedActionError(store, on: a)
        store.select(a)
        #expect(store.actionError == nil)
    }
}
