import Foundation
import Testing
@testable import FlareCore

struct CloudflareDashboardTests {
    private let account = "000000000000000000000000000000a1"

    @Test func projectURLMatchesWranglerShape() {
        #expect(
            CloudflareDashboard.projectURL(accountID: account, projectName: "my-site").absoluteString
                == "https://dash.cloudflare.com/000000000000000000000000000000a1/pages/view/my-site"
        )
    }

    @Test func deploymentURLAppendsDeploymentID() {
        #expect(
            CloudflareDashboard.deploymentURL(
                accountID: account, projectName: "my-site", deploymentID: "0f1e2d3c-0000-4000-8000-000000000001"
            ).absoluteString
                == "https://dash.cloudflare.com/000000000000000000000000000000a1/pages/view/my-site/0f1e2d3c-0000-4000-8000-000000000001"
        )
    }

    @Test func unexpectedCharactersArePercentEncodedNotInjected() {
        // 项目名按规则只有 [a-z0-9-]，但 URL 拼装不能依赖调用方守规矩
        let url = CloudflareDashboard.projectURL(accountID: account, projectName: "a b?x=1#y")
        #expect(url.host() == "dash.cloudflare.com")
        #expect(url.query() == nil)
        #expect(url.fragment() == nil)
        #expect(url.pathComponents.last == "a b?x=1#y")
    }

    @Test func slashInsideProjectNameStaysOneSegment() {
        // 段内 "/" 编码为 %2F，不再拆成多段路径（appending(path:) 的行为）
        let url = CloudflareDashboard.projectURL(accountID: account, projectName: "a/b")
        #expect(url.host() == "dash.cloudflare.com")
        #expect(url.absoluteString.hasSuffix("/pages/view/a%2Fb"))
    }

    @Test func deploymentsPageSizeIsTheAPILimit() {
        #expect(CloudflareClient.deploymentsPageSize == 25)
    }
}
