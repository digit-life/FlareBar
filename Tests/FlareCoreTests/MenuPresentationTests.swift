import Foundation
import Testing
@testable import FlareCore

struct MenuPresentationTests {
    private let en = Locale(identifier: "en")

    private func makeProject(
        name: String = "marketing-site",
        subdomain: String? = "marketing-site.pages.dev",
        productionBranch: String? = "main",
        status: StageStatus? = .success,
        triggerType: String? = "github:push",
        branch: String? = "main",
        commitMessage: String? = "Update pricing page copy"
    ) throws -> PagesProject {
        var json: [String: Any] = [
            "id": "p-\(name)",
            "name": name,
        ]
        if let subdomain { json["subdomain"] = subdomain }
        if let productionBranch { json["production_branch"] = productionBranch }
        if let status {
            let statusRaw = switch status {
            case .active: "active"
            case .idle: "idle"
            case .success: "success"
            case .failure: "failure"
            case .canceled: "canceled"
            case .skipped: "skipped"
            case .unknown(let raw): raw
            }
            var dep: [String: Any] = [
                "id": "dep-1",
                "environment": "production",
                "latest_stage": ["name": "build", "status": statusRaw],
            ]
            if let triggerType {
                var meta: [String: Any] = [:]
                if let branch { meta["branch"] = branch }
                if let commitMessage { meta["commit_message"] = commitMessage }
                dep["deployment_trigger"] = ["type": triggerType, "metadata": meta]
            }
            json["canonical_deployment"] = dep
        }
        let data = try JSONSerialization.data(withJSONObject: json)
        return try FlareJSON.decoder().decode(PagesProject.self, from: data)
    }

    @Test func healthSummaryCountsVisibleStatuses() throws {
        let projects = [
            try makeProject(name: "a", status: .success),
            try makeProject(name: "b", status: .success),
            try makeProject(name: "c", status: .active),
            try makeProject(name: "d", status: .failure),
            try makeProject(name: "e", status: nil),
        ]
        let summary = MenuHealthSummary.make(projects: projects, credentialsBlocked: false)
        #expect(summary == MenuHealthSummary(liveCount: 2, buildingCount: 1, failedCount: 1, isAttentionOnly: false))
        #expect(!summary.isEmpty)
    }

    @Test func healthSummaryCollapsesToAttentionWhenCredentialsBlocked() throws {
        let projects = [try makeProject(name: "a", status: .success)]
        let blocked = MenuHealthSummary.make(projects: projects, credentialsBlocked: true)
        #expect(blocked == MenuHealthSummary(liveCount: 0, buildingCount: 0, failedCount: 0, isAttentionOnly: true))

        let invalid = MenuHealthSummary.make(projects: [], credentialsBlocked: false, allVisibleAccountsInvalid: true)
        #expect(invalid.isAttentionOnly)
    }

    @Test func rowContextFormatsLiveBuildingFailedAndDirect() throws {
        let live = try makeProject(status: .success, commitMessage: "Update pricing page copy\nsecond line")
        #expect(ProjectRowPresentation.context(for: live, locale: en)
                == .init(text: "Update pricing page copy · main", tone: .neutral))

        let failed = try makeProject(status: .failure, commitMessage: "Upgrade build tooling")
        #expect(ProjectRowPresentation.context(for: failed, locale: en)
                == .init(text: "Build failed · Upgrade build tooling", tone: .failure))

        let building = try makeProject(status: .active, branch: "main", commitMessage: "Update button tokens")
        #expect(ProjectRowPresentation.context(for: building, locale: en)
                == .init(text: "Building on main… · Update button tokens", tone: .building))

        let direct = try makeProject(status: .success, triggerType: "ad_hoc", commitMessage: "Manual upload from FlareBar")
        #expect(ProjectRowPresentation.context(for: direct, locale: en)
                == .init(text: "Manual upload from FlareBar · Direct", tone: .neutral))

        let empty = try makeProject(subdomain: nil, productionBranch: nil, status: nil)
        #expect(ProjectRowPresentation.context(for: empty, locale: en)
                == .init(text: "No production deployment", tone: .neutral))
    }

    @Test func formattingHelpersTruncateAccountIDAndDetectErrorLogs() {
        #expect(DetailFormatting.truncatedAccountID("9f4c8a120000111122223333e7d38b21") == "9f4c8a12…e7d38b21")
        #expect(DetailFormatting.truncatedAccountID("short-id") == "short-id")

        #expect(DetailFormatting.isErrorLogLine("error TS2322: Missing prop width"))
        #expect(DetailFormatting.isErrorLogLine("Failed: build exited with code 1"))
        #expect(!DetailFormatting.isErrorLogLine("vite v6.2.1 building dist..."))

        let date = Date(timeIntervalSince1970: 14 * 3600 + 21 * 60 + 6)
        #expect(DetailFormatting.logTimestamp(date, timeZone: TimeZone(secondsFromGMT: 0)!) == "14:21:06")
        #expect(DetailFormatting.logTimestamp(nil) == nil)
    }
}
