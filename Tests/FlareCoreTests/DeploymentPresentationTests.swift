import Testing
import Foundation
@testable import FlareCore

// MARK: - 部署时间线纯函数（roadmap Phase 1「stages[] 动态渲染」）

struct DeploymentTimelineTests {
    private func stage(_ name: String, _ status: StageStatus, started: Date? = nil, ended: Date? = nil) -> Stage {
        Stage(name: name, status: status, startedOn: started, endedOn: ended)
    }

    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    @Test func adHocCollapsesNeverRunStages() {
        // 直传部署实测形状（Phase 0 §4）：clone_repo/build 恒 idle，渲染出来是假流水
        let stages = [
            stage("queued", .success, started: t0, ended: t0.addingTimeInterval(1)),
            stage("initialize", .success, started: t0, ended: t0.addingTimeInterval(2)),
            stage("clone_repo", .idle),
            stage("build", .idle),
            stage("deploy", .success, started: t0, ended: t0.addingTimeInterval(3)),
        ]
        let visible = DeploymentTimeline.visibleStages(stages: stages, triggerType: "ad_hoc")
        #expect(visible.map(\.name) == ["queued", "initialize", "deploy"])
    }

    @Test func gitTriggerRendersAllStagesIncludingQueued() {
        // Git 构建全跑：queued→initialize→clone_repo→build→deploy 一行不少（含名为 queued 的首阶段）
        let names = ["queued", "initialize", "clone_repo", "build", "deploy"]
        let stages = names.map { stage($0, .success, started: t0, ended: t0) }
        let visible = DeploymentTimeline.visibleStages(stages: stages, triggerType: "github:push")
        #expect(visible.map(\.name) == names)
    }

    @Test func adHocAllIdleFallsBackToFullList() {
        // 刚创建的直传部署全部 idle：折叠后为空 → 回退完整列表，时间线不空白
        let stages = ["queued", "initialize", "clone_repo", "build", "deploy"]
            .map { stage($0, .idle) }
        let visible = DeploymentTimeline.visibleStages(stages: stages, triggerType: "ad_hoc")
        #expect(visible.count == 5)
    }

    @Test func nilStagesRenderEmpty() {
        #expect(DeploymentTimeline.visibleStages(stages: nil, triggerType: "github:push").isEmpty)
    }

    @Test func durationTextForFinishedAndRunningStages() {
        let finished = stage("build", .success, started: t0, ended: t0.addingTimeInterval(3))
        #expect(DeploymentTimeline.durationText(of: finished) == "3s")

        // 分钟向下取整：90s 是 1m30s（不能四舍五入成 2m30s）
        let long = stage("build", .success, started: t0, ended: t0.addingTimeInterval(125))
        #expect(DeploymentTimeline.durationText(of: long) == "2m5s")
        let boundary = stage("build", .success, started: t0, ended: t0.addingTimeInterval(90))
        #expect(DeploymentTimeline.durationText(of: boundary) == "1m30s")
        let minute = stage("build", .success, started: t0, ended: t0.addingTimeInterval(60))
        #expect(DeploymentTimeline.durationText(of: minute) == "1m0s")
        let subsecond = stage("build", .success, started: t0, ended: t0.addingTimeInterval(59.6))
        #expect(DeploymentTimeline.durationText(of: subsecond) == "59s")

        // 进行中：按 now 计算且不为负（时钟偏差夹到 0s）
        let running = stage("deploy", .active, started: t0.addingTimeInterval(3600))
        #expect(DeploymentTimeline.durationText(of: running, now: t0) == "0s")

        #expect(DeploymentTimeline.durationText(of: stage("queued", .idle)) == nil)
    }

    @Test func stageStatusColorMapping() {
        // 详情面板行与时间线共用同一映射；queued stage 的 status=active → 橙
        #expect(HealthStatus(stageStatus: .failure) == .red)
        #expect(HealthStatus(stageStatus: .active) == .orange)
        #expect(HealthStatus(stageStatus: .success) == .green)
        #expect(HealthStatus(stageStatus: .idle) == .neutral)
        #expect(HealthStatus(stageStatus: .canceled) == .neutral)
        #expect(HealthStatus(stageStatus: .skipped) == .neutral)
        #expect(HealthStatus(stageStatus: .unknown("new")) == .neutral)
        #expect(HealthStatus(stageStatus: nil) == .neutral)
    }

    // MARK: 相对时间文案

    @Test func relativeTimeCollapsesSubMinuteToNow() {
        let now = Date()
        let justNow = RelativeTime.text(for: now, now: now)
        #expect(RelativeTime.text(for: now.addingTimeInterval(-30), now: now) == justNow)
        #expect(RelativeTime.text(for: now.addingTimeInterval(-59), now: now) == justNow)
        // 时间戳比本机时钟快（服务端时间 / 时钟偏差）：不显示「in 2 minutes」
        #expect(RelativeTime.text(for: now.addingTimeInterval(120), now: now) == justNow)
    }

    @Test func relativeTimeReportsOlderTimestamps() {
        let now = Date()
        let justNow = RelativeTime.text(for: now, now: now)
        let fiveMinutes = RelativeTime.text(for: now.addingTimeInterval(-5 * 60 - 5), now: now)
        let threeHours = RelativeTime.text(for: now.addingTimeInterval(-3 * 3600 - 5), now: now)
        #expect(fiveMinutes != justNow)
        #expect(fiveMinutes.contains("5"))
        #expect(threeHours.contains("3"))
        #expect(threeHours != fiveMinutes)
    }

    @Test func relativeTimeAnchorsToPassedNowWhenLaggingBehindWallClock() {
        // TimelineView(.everyMinute) 提供的 context.date 对齐整分钟，可能落后 Date.now 最多 59 秒；
        // 刚刷新的时间戳仍须显示本地化的 now/现在，不能误显示为「30 seconds ago」。
        let wallNow = Date()
        let minuteAlignedNow = wallNow.addingTimeInterval(-30)
        let expectedNow = RelativeTime.text(for: wallNow, now: wallNow)
        #expect(RelativeTime.text(for: wallNow, now: minuteAlignedNow) == expectedNow)
        #expect(RelativeTime.text(for: minuteAlignedNow.addingTimeInterval(-25), now: minuteAlignedNow) == expectedNow)
        let fiveMinutesBeforeTick = RelativeTime.text(
            for: minuteAlignedNow.addingTimeInterval(-5 * 60 - 5),
            now: minuteAlignedNow
        )
        #expect(fiveMinutesBeforeTick.contains("5"))
        let compact = RelativeTime.compactText(for: minuteAlignedNow.addingTimeInterval(-5 * 60 - 5), now: minuteAlignedNow)
        #expect(compact.contains("5"))
        #expect(compact.count <= fiveMinutesBeforeTick.count)
    }
}

struct WorstStatusTests {
    private func project(stageStatus: StageStatus?) -> PagesProject {
        let stage = stageStatus.map { Stage(name: "deploy", status: $0, startedOn: nil, endedOn: nil) }
        let deployment = Deployment(
            id: "d1", environment: "production", url: nil, aliases: nil,
            latestStage: stage, stages: nil, deploymentTrigger: nil,
            createdOn: nil, modifiedOn: nil, isSkipped: nil
        )
        return PagesProject(id: "p1", name: "x", subdomain: nil, productionBranch: nil, createdOn: nil, canonicalDeployment: deployment)
    }

    @Test func perProjectMapping() {
        #expect(WorstStatus.status(of: project(stageStatus: .failure)) == .red)
        // 部署进行中=橙：queued/initialize/build 各阶段的 status 都是 active（queued 是 stage name，非 status）
        #expect(WorstStatus.status(of: project(stageStatus: .active)) == .orange)
        #expect(WorstStatus.status(of: project(stageStatus: .success)) == .green)
        // idle/canceled/skipped/未知 不参与变红
        #expect(WorstStatus.status(of: project(stageStatus: .idle)) == .neutral)
        #expect(WorstStatus.status(of: project(stageStatus: .canceled)) == .neutral)
        #expect(WorstStatus.status(of: project(stageStatus: .skipped)) == .neutral)
        #expect(WorstStatus.status(of: project(stageStatus: .unknown("something-new"))) == .neutral)
        // 无生产部署 → 灰
        #expect(WorstStatus.status(of: project(stageStatus: nil)) == .neutral)
        #expect(WorstStatus.status(of: nil) == .neutral)
    }

    @Test func aggregationTakesWorst() {
        #expect(WorstStatus.worst([]) == .neutral)
        #expect(WorstStatus.worst([.green, .green]) == .green)
        #expect(WorstStatus.worst([.green, .orange, .green]) == .orange)
        #expect(WorstStatus.worst([.green, .orange, .red, .neutral]) == .red)
        // neutral 项目不把点变灰以外的东西
        #expect(WorstStatus.worst([.neutral, .neutral]) == .neutral)
    }

    @Test func previewFailureNeverCounts() {
        // worst-status 只吃 canonical_deployment（生产）；
        // preview 失败若混进列表也不存在入口——这里锁死模型语义：
        // 构造一个 canonical=success 的项目 + 确认 status() 不看 stages[]
        var subject = project(stageStatus: .success)
        let withFailedBuild = PagesProject(
            id: subject.id, name: subject.name, subdomain: nil, productionBranch: nil, createdOn: nil,
            canonicalDeployment: Deployment(
                id: "d1", environment: "production", url: nil, aliases: nil,
                latestStage: Stage(name: "deploy", status: .success, startedOn: nil, endedOn: nil),
                stages: [Stage(name: "build", status: .failure, startedOn: nil, endedOn: nil)],
                deploymentTrigger: nil, createdOn: nil, modifiedOn: nil, isSkipped: nil
            )
        )
        subject = withFailedBuild
        #expect(WorstStatus.status(of: subject) == .green)
    }
}
