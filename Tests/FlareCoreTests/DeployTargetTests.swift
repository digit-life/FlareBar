import Testing
@testable import FlareCore

struct DeployTargetTests {
    @Test func previewEnvironmentUsesPreviewBranchWithoutConfirmation() {
        let target = DeployTarget.resolve(intent: .environment(.preview), productionBranch: "main")
        #expect(target.environment == .preview)
        #expect(target.branch == "preview")
        #expect(!target.requiresConfirmation)
    }

    @Test func previewEnvironmentAvoidsProductionNamedPreview() {
        let target = DeployTarget.resolve(intent: .environment(.preview), productionBranch: "preview")
        #expect(target.environment == .preview)
        #expect(target.branch == "preview-draft")
        #expect(!target.requiresConfirmation)
    }

    @Test func productionEnvironmentAlwaysConfirms() {
        // 字面期望：仅空白等同缺失（不能和实现里的 helper 同义反复）。
        let expected: [String?: String] = [
            nil: "main", "": "main", "  ": "main", "preview": "preview", "main": "main"
        ]
        for (branch, expectedName) in expected {
            let target = DeployTarget.resolve(intent: .environment(.production), productionBranch: branch)
            #expect(target.environment == .production)
            #expect(target.requiresConfirmation)
            #expect(target.branch == expectedName)
        }
    }

    @Test func branchIntentMainWithMissingProductionIsProduction() {
        for production: String? in [nil, "", "  "] {
            let target = DeployTarget.resolve(intent: .branch("main"), productionBranch: production)
            #expect(target.environment == .production)
            #expect(target.branch == "main")
            #expect(target.requiresConfirmation)
        }
    }

    @Test func writtenPreviewMatchingProductionIsNotRewritten() {
        let target = DeployTarget.resolve(intent: .branch("preview"), productionBranch: "preview")
        #expect(target.environment == .production)
        #expect(target.branch == "preview")
        #expect(target.requiresConfirmation)
    }

    @Test func previewDraftAgainstProductionNamedPreviewIsPreview() {
        let target = DeployTarget.resolve(intent: .branch("preview-draft"), productionBranch: "preview")
        #expect(target.environment == .preview)
        #expect(target.branch == "preview-draft")
        #expect(!target.requiresConfirmation)
    }

    @Test func blankBranchIsNotProductionAndNotMain() {
        let target = DeployTarget.resolve(intent: .branch("  \n"), productionBranch: nil)
        #expect(target.environment == .preview)
        #expect(target.branch.isEmpty)
        #expect(!target.requiresConfirmation)
    }
}
