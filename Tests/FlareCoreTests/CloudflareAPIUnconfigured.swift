import Foundation
import Testing
@testable import FlareCore

/// 窄替身（只跨越少数端点的测试桩）采用的 marker：未覆写的 requirement 一律 **throw**，
/// 误调用暴露为错误而不是空列表伪装成功（#81）。
///
/// 不挂在 `CloudflareAPI` 自身、也不放进 FlareCore：否则 `FakeAPI` / `CloudflareClient`
/// 漏实现 requirement 仍能编译。witness 在采用处固定，经 `any CloudflareAPI` 调用同样走这里。
/// `verifyToken` 保留 FlareCore 生产默认（转发 `accounts()`）。
protocol CloudflareAPINarrowStub: CloudflareAPI {}

enum CloudflareAPIUnconfigured {
    static func error(_ endpoint: String) -> CloudflareError {
        .api(status: 500, message: "unconfigured \(endpoint)", code: nil)
    }
}

extension CloudflareAPINarrowStub {
    func accounts(token: String) async throws -> [CloudflareAccount] {
        throw CloudflareAPIUnconfigured.error("accounts")
    }

    func projects(token: String, accountID: String) async throws -> [PagesProject] {
        throw CloudflareAPIUnconfigured.error("projects")
    }

    func deployments(
        token: String, accountID: String, projectName: String, environment: DeploymentEnvironment
    ) async throws -> [Deployment] {
        throw CloudflareAPIUnconfigured.error("deployments")
    }

    func buildLogs(
        token: String, accountID: String, projectName: String, deploymentID: String
    ) async throws -> [BuildLog] {
        throw CloudflareAPIUnconfigured.error("buildLogs")
    }

    func rollbackDeployment(
        token: String, accountID: String, projectName: String, deploymentID: String
    ) async throws -> Deployment {
        throw CloudflareAPIUnconfigured.error("rollbackDeployment")
    }

    func retryDeployment(
        token: String, accountID: String, projectName: String, deploymentID: String
    ) async throws -> Deployment {
        throw CloudflareAPIUnconfigured.error("retryDeployment")
    }

    func createProject(
        token: String, accountID: String, name: String, productionBranch: String
    ) async throws -> PagesProject {
        throw CloudflareAPIUnconfigured.error("createProject")
    }
}
