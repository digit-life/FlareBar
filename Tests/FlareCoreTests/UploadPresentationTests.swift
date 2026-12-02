import Foundation
import Testing
@testable import FlareCore

struct UploadPresentationTests {
    private let emptyProgress = UploadProgress()
    private let midProgress = UploadProgress(
        uploadedBytes: 1024, totalBytes: 2048, completedBuckets: 1, totalBuckets: 2
    )

    private func draft(name: String = "site") -> UploadStore.Draft {
        UploadStore.Draft(
            accountID: "00000000000000000000000000000acc",
            projectID: "p",
            projectName: name,
            productionBranch: "main",
            files: [],
            tempRoots: []
        )
    }

    private func project(
        phase: UploadStore.Phase,
        progress: UploadProgress? = nil,
        draft: UploadStore.Draft? = nil,
        draftError: String? = nil,
        activeProjectName: String? = nil,
        selectedProjectName: String? = "selected"
    ) -> UploadPresentation.State {
        UploadPresentation.state(
            phase: phase,
            progress: progress ?? emptyProgress,
            draft: draft,
            draftError: draftError,
            activeProjectName: activeProjectName,
            selectedProjectName: selectedProjectName
        )
    }

    // MARK: 优先级 active → finished → draft → dropZone

    @Test func preparingBeatsFinishedDraftAndDropZone() {
        let leftover = draft()
        let state = project(
            phase: .preparing,
            draft: leftover,
            draftError: "扫描失败",
            activeProjectName: "live",
            selectedProjectName: "other"
        )
        guard case .progress(let name, let stage, _) = state else {
            Issue.record("expected progress, got \(state)")
            return
        }
        #expect(name == "live")
        #expect(stage == .preparing)
    }

    @Test func uploadingAndSubmittingAreActiveProgress() {
        guard case .progress(_, .uploading, let uploadingProgress) = project(
            phase: .uploading, progress: midProgress, activeProjectName: "site"
        ) else {
            Issue.record("expected uploading progress")
            return
        }
        #expect(uploadingProgress == midProgress)

        guard case .progress(_, let submitting, _) = project(
            phase: .submitting, progress: midProgress, activeProjectName: "site"
        ) else {
            Issue.record("expected submitting progress")
            return
        }
        #expect(submitting == .submitting)
        #expect(!submitting.allowsCancel)
    }

    @Test func finishedBeatsDraftAndDropZone() {
        let leftover = draft()
        let succeeded = project(
            phase: .succeeded(deploymentID: "dep-1", url: "https://ok.pages.dev"),
            draft: leftover,
            selectedProjectName: "other"
        )
        #expect(succeeded == .finished(.succeeded(deploymentID: "dep-1", url: "https://ok.pages.dev")))

        let failed = project(phase: .failed("boom"), draft: leftover)
        #expect(failed == .finished(.failed("boom")))

        let canceled = project(phase: .canceled, draft: leftover, draftError: "x")
        #expect(canceled == .finished(.canceled))
    }

    @Test func draftBeatsDropZoneWhenIdle() {
        let pending = draft(name: "staged")
        let state = project(
            phase: .idle,
            draft: pending,
            draftError: "should not show on config",
            selectedProjectName: "selected"
        )
        #expect(state == .config(pending))
    }

    @Test func idleWithoutDraftIsDropZone() {
        let named = project(phase: .idle, draftError: "扫描失败", selectedProjectName: "alpha")
        #expect(named == .dropZone(projectName: "alpha", draftError: "扫描失败"))

        let empty = project(phase: .idle, selectedProjectName: nil)
        #expect(empty == .dropZone(projectName: "", draftError: nil))
        #expect(empty == project(phase: .idle, selectedProjectName: ""))
    }

    @Test func selectedProjectNameIsIgnoredUntilDropZone() {
        let active = project(
            phase: .uploading,
            activeProjectName: "live",
            selectedProjectName: "other"
        )
        guard case .progress(let name, _, _) = active else {
            Issue.record("expected progress")
            return
        }
        #expect(name == "live")

        let finished = project(
            phase: .canceled,
            selectedProjectName: "other"
        )
        #expect(finished == .finished(.canceled))
    }

    @Test func nilActiveProjectNameYieldsEmptyProgressHeadingSource() {
        guard case .progress(let name, .preparing, let progress) = project(
            phase: .preparing,
            activeProjectName: nil,
            selectedProjectName: "other"
        ) else {
            Issue.record("expected preparing progress")
            return
        }
        #expect(name == "")
        #expect(progress == emptyProgress)
    }

    @Test func idleDraftHidesDraftError() {
        let pending = draft(name: "staged")
        #expect(
            project(phase: .idle, draft: pending, draftError: "扫描失败")
                == .config(pending)
        )
    }

    /// Phase × leftover draft × draftError：进行中与终态压过 draft/error；idle 才露出 config/dropZone。
    @Test func priorityMatrixCoversEveryPhase() {
        let leftover = draft()
        let error = "扫描失败"
        struct Case {
            var phase: UploadStore.Phase
            var expectProgress: UploadPresentation.Stage?
            var expectFinished: UploadPresentation.Outcome?
            var idleShowsConfig: Bool = false
        }
        let cases: [Case] = [
            .init(phase: .preparing, expectProgress: .preparing),
            .init(phase: .uploading, expectProgress: .uploading),
            .init(phase: .submitting, expectProgress: .submitting),
            .init(
                phase: .succeeded(deploymentID: "d", url: "https://ok.pages.dev"),
                expectFinished: .succeeded(deploymentID: "d", url: "https://ok.pages.dev")
            ),
            .init(phase: .failed("boom"), expectFinished: .failed("boom")),
            .init(phase: .canceled, expectFinished: .canceled),
            .init(phase: .idle, idleShowsConfig: true),
        ]
        for item in cases {
            let withDraft = project(
                phase: item.phase,
                progress: midProgress,
                draft: leftover,
                draftError: error,
                activeProjectName: "live",
                selectedProjectName: "other"
            )
            let withoutDraft = project(
                phase: item.phase,
                progress: midProgress,
                draftError: error,
                activeProjectName: "live",
                selectedProjectName: "other"
            )
            if let stage = item.expectProgress {
                guard case .progress(let name, let got, let progress) = withDraft else {
                    Issue.record("\(item.phase) with draft should be progress, got \(withDraft)")
                    continue
                }
                #expect(name == "live")
                #expect(got == stage)
                #expect(progress == midProgress)
                #expect(withoutDraft == withDraft)
            } else if let outcome = item.expectFinished {
                #expect(withDraft == .finished(outcome))
                #expect(withoutDraft == .finished(outcome))
            } else if item.idleShowsConfig {
                #expect(withDraft == .config(leftover))
                #expect(withoutDraft == .dropZone(projectName: "other", draftError: error))
            }
        }
        #expect(
            project(phase: .idle, selectedProjectName: nil)
                == .dropZone(projectName: "", draftError: nil)
        )
    }

    // MARK: 阶段与进度文案

    @Test func stageTitlesMatchExistingProgressCopy() {
        #expect(UploadPresentation.Stage.preparing.title == "Preparing (hashing / diffing)…")
        #expect(UploadPresentation.Stage.uploading.title == "Uploading")
        #expect(UploadPresentation.Stage.submitting.title == "Submitting deployment…")
        #expect(UploadPresentation.Stage.preparing.allowsCancel)
        #expect(UploadPresentation.Stage.uploading.allowsCancel)
        #expect(!UploadPresentation.Stage.submitting.allowsCancel)
    }

    @Test func progressHeadingAndCaption() {
        #expect(UploadPresentation.progressHeading(projectName: "site") == "Upload site")
        #expect(UploadPresentation.progressHeading(projectName: "") == "Upload ")
        let caption = UploadPresentation.progressCaption(midProgress)
        #expect(caption.contains("buckets 1/2"))
    }

    @Test func preparingShowsStageSentenceAndIndeterminateBar() {
        // 准备阶段进度全是 0：不该把「0 / 0 · buckets 0/0」当读数显示
        #expect(!UploadPresentation.showsDeterminateBar(stage: .preparing, progress: emptyProgress))
        #expect(
            UploadPresentation.progressCaption(stage: .preparing, progress: emptyProgress)
                == "Preparing (hashing / diffing)…"
        )
    }

    @Test func singleBucketUploadIsIndeterminateUntilItCompletes() {
        let inFlight = UploadProgress(uploadedBytes: 0, totalBytes: 30_000_000, completedBuckets: 0, totalBuckets: 1)
        let done = UploadProgress(uploadedBytes: 30_000_000, totalBytes: 30_000_000, completedBuckets: 1, totalBuckets: 1)
        #expect(!UploadPresentation.showsDeterminateBar(stage: .uploading, progress: inFlight))
        #expect(UploadPresentation.showsDeterminateBar(stage: .uploading, progress: done))
        let caption = UploadPresentation.progressCaption(stage: .uploading, progress: inFlight)
        #expect(caption.hasPrefix("Uploading "))
        #expect(caption.contains("30"))
        #expect(!caption.contains("0 bytes"))
        #expect(!caption.contains("buckets"))

        let zeroBytes = UploadProgress(uploadedBytes: 0, totalBytes: 0, completedBuckets: 0, totalBuckets: 0)
        #expect(UploadPresentation.progressCaption(stage: .uploading, progress: zeroBytes) == "Uploading…")
    }

    @Test func dropSourceSummaryFormatsSingleAndMultipleURLs() {
        #expect(UploadPresentation.dropSourceSummary(urls: []) == "")
        #expect(UploadPresentation.dropSourceSummary(urls: [URL(fileURLWithPath: "/tmp/dist")]) == "dist")
        #expect(UploadPresentation.dropSourceSummary(urls: [URL(fileURLWithPath: "/tmp/site.zip")]) == "site.zip")
        #expect(
            UploadPresentation.dropSourceSummary(urls: [
                URL(fileURLWithPath: "/tmp/index.html"),
                URL(fileURLWithPath: "/tmp/style.css"),
                URL(fileURLWithPath: "/tmp/app.js"),
            ]) == "index.html and 2 more"
        )
    }

    @Test func multiBucketUploadAndSubmittingAreDeterminate() {
        #expect(UploadPresentation.showsDeterminateBar(stage: .uploading, progress: midProgress))
        // 服务端已有全部文件：没有桶要传，读数直接是满的
        let nothingToUpload = UploadProgress(uploadedBytes: 10, totalBytes: 10, completedBuckets: 0, totalBuckets: 0)
        #expect(UploadPresentation.showsDeterminateBar(stage: .uploading, progress: nothingToUpload))
        #expect(UploadPresentation.showsDeterminateBar(stage: .submitting, progress: midProgress))
        #expect(
            UploadPresentation.progressCaption(stage: .submitting, progress: midProgress)
                == "Submitting deployment…"
        )
    }

    @Test func zeroBytesAreWrittenAsDigits() {
        let caption = UploadPresentation.progressCaption(
            UploadProgress(uploadedBytes: 0, totalBytes: 30_000_000, completedBuckets: 0, totalBuckets: 2)
        )
        #expect(!caption.contains("Zero"))
        #expect(caption.contains("buckets 0/2"))
    }

    @Test func dropZoneAndConfigHeadings() {
        #expect(
            UploadPresentation.dropZonePrompt(projectName: "")
                == "Drop or click to choose a folder / files / zip"
        )
        #expect(
            UploadPresentation.dropZonePrompt(projectName: "site")
                == "Drop or click to choose a folder / files / zip to deploy to site"
        )
        #expect(UploadPresentation.configHeading(projectName: "site") == "Deploy to site")
    }

    @Test func finishedHeadlines() {
        #expect(
            UploadPresentation.Outcome.succeeded(deploymentID: "d", url: "https://ok.pages.dev").headline
                == "Deployment finished"
        )
        #expect(UploadPresentation.Outcome.succeeded(deploymentID: "d", url: nil).headline == "Deployment finished")
        #expect(UploadPresentation.Outcome.failed("boom").headline == "Deployment failed: boom")
        #expect(UploadPresentation.Outcome.canceled.headline == "Upload canceled")
    }

    @Test func scanningBeatsDraftAndDropZoneButNotActiveOrFinished() {
        func scan(_ phase: UploadStore.Phase, draft: UploadStore.Draft? = nil) -> UploadPresentation.State {
            UploadPresentation.state(
                phase: phase, progress: emptyProgress, draft: draft, draftError: "旧错误",
                activeProjectName: "live", stagingProjectName: "site", selectedProjectName: "selected"
            )
        }
        #expect(scan(.idle) == .scanning(projectName: "site"))
        #expect(scan(.idle, draft: draft()) == .scanning(projectName: "site"))
        #expect(scan(.failed("x")) == .finished(.failed("x")))
        guard case .progress = scan(.uploading) else {
            Issue.record("active phase must win over scanning")
            return
        }
    }
}

@MainActor
struct UploadPresentationStoreTests {
    @Test func quitWarningOnlyWhileAnUploadIsActive() {
        let uploads = UploadStore()
        #expect(UploadPresentation.quitWarning(uploads: uploads) == nil)

        _ = uploads.begin(projectName: "site", tempRoots: [])
        let warning = UploadPresentation.quitWarning(uploads: uploads)
        #expect(warning?.title == "An upload is still in progress")
        #expect(warning?.message.contains("site") == true)
        #expect(warning?.stayButton == "Keep uploading")
        #expect(warning?.quitButton == "Quit anyway")
    }

    @Test func storeDrivesPresentationThroughSlotLifecycle() throws {
        let uploads = UploadStore()
        #expect(
            UploadPresentation.state(uploads: uploads, selectedProjectName: "site")
                == .dropZone(projectName: "site", draftError: nil)
        )

        let slot = try #require(uploads.begin(projectName: "live", tempRoots: []))
        guard case .progress(projectName: "live", stage: .preparing, progress: _) =
            UploadPresentation.state(uploads: uploads, selectedProjectName: "site")
        else {
            Issue.record("occupy should present as preparing")
            return
        }

        slot.abort(message: "中断")
        #expect(
            UploadPresentation.state(uploads: uploads, selectedProjectName: "site")
                == .finished(.failed("中断"))
        )

        uploads.dismiss()
        #expect(
            UploadPresentation.state(uploads: uploads, selectedProjectName: "site")
                == .dropZone(projectName: "site", draftError: nil)
        )
    }

    @Test func failDraftAndSetDraftDriveIdlePresentation() {
        let uploads = UploadStore()
        uploads.failDraft("扫描失败")
        #expect(
            UploadPresentation.state(uploads: uploads, selectedProjectName: "site")
                == .dropZone(projectName: "site", draftError: "扫描失败")
        )

        let pending = UploadStore.Draft(
            accountID: "00000000000000000000000000000acc",
            projectID: "p",
            projectName: "staged",
            productionBranch: "main",
            files: [],
            tempRoots: []
        )
        uploads.setDraft(pending)
        #expect(
            UploadPresentation.state(uploads: uploads, selectedProjectName: "other")
                == .config(pending)
        )
    }

    @Test func dismissLeavesLeftoverDraftAsConfig() throws {
        let uploads = UploadStore()
        let slot = try #require(uploads.begin(projectName: "live", tempRoots: []))
        slot.abort(message: "中断")
        let leftover = UploadStore.Draft(
            accountID: "00000000000000000000000000000acc",
            projectID: "p",
            projectName: "staged",
            productionBranch: "main",
            files: [],
            tempRoots: []
        )
        uploads.setDraft(leftover)
        #expect(
            UploadPresentation.state(uploads: uploads, selectedProjectName: "site")
                == .finished(.failed("中断"))
        )
        uploads.dismiss()
        #expect(
            UploadPresentation.state(uploads: uploads, selectedProjectName: "site")
                == .config(leftover)
        )
    }
}
