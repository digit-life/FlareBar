import Testing
import Foundation
@testable import FlareCore

/// 夹具 = 按真实 API 响应形状合成的数据（projects-p1/p2.json，不含任何真实账号信息），
/// 覆盖直传项目（clone_repo/build 恒 idle）与 Git 项目（真实构建）两种形状。
struct DecodingTests {
    private func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: nil)!)
    }

    @Test func decodeDirectUploadProject() throws {
        let projects = try FlareJSON.decoder().decode(PagesListEnvelope.self, from: fixture("projects-p1.json")).result
        #expect(projects.count == 5)
        let demo = try #require(projects.first { $0.name == "demo-site-2" })
        let canonical = try #require(demo.canonicalDeployment)
        #expect(canonical.environment == "production")
        #expect(canonical.latestStage?.status == .success)
        #expect(canonical.latestStage?.name == "deploy")
        // 直传部署：ad_hoc 触发、无 commit、skipped stage 仍在 stages[] 里
        #expect(canonical.deploymentTrigger?.type == "ad_hoc")
        #expect(canonical.deploymentTrigger?.metadata?.commitHash == "")
        #expect(canonical.stages?.count == 5)
        #expect(canonical.stages?.first { $0.name == "clone_repo" }?.status == .idle)
        #expect(canonical.url?.hasSuffix(".demo-site-2.pages.dev") == true)
        // 带小数的 ISO8601 日期
        #expect(demo.createdOn != nil)
    }

    @Test func decodeGitProject() throws {
        let projects = try FlareJSON.decoder().decode(PagesListEnvelope.self, from: fixture("projects-p2.json")).result
        let git = try #require(projects.first { $0.name == "demo-site-8" })
        #expect(git.productionBranch == "main")
        let canonical = try #require(git.canonicalDeployment)
        #expect(canonical.deploymentTrigger?.type == "github:push")
        #expect(canonical.stages?.allSatisfy { $0.status == .success } == true)
        // 无小数日期字段也要能解（部分端点/字段不带 fractional seconds）
        #expect(canonical.modifiedOn != nil)
    }
}

/// envelope 与 result_info（total_pages）也按真实形状解码
struct PagesListEnvelope: Decodable {
    struct PageInfo: Decodable {
        let page: Int
        let perPage: Int
        let totalCount: Int
        let totalPages: Int
        enum CodingKeys: String, CodingKey {
            case page
            case perPage = "per_page"
            case totalCount = "total_count"
            case totalPages = "total_pages"
        }
    }
    let result: [PagesProject]
    let resultInfo: PageInfo
    enum CodingKeys: String, CodingKey { case result, resultInfo = "result_info" }
}
