import Foundation

/// Cloudflare 控制台深链。只交给系统浏览器打开——应用自身仍然只和 api.cloudflare.com 通信。
/// 路径形状与 wrangler 部署后打印的链接一致：`/<account>/pages/view/<project>[/<deployment>]`。
public enum CloudflareDashboard {
    private static let root = URL(string: "https://dash.cloudflare.com")!

    /// 深链路径拼装：每段先经 `encodedPathSegment` 编码（appending(path:) 已转义 "?" / "#" / 空格，
    /// 但把段内 "/" 当分隔符拆成多段、对已编码 "%" 再转义），再经 URL(string:) 原样保留转义。
    /// accountID / projectName 各有校验，这里对部署 ID 等一并防御；拼不出退回 appending(path:) 旧语义。
    private static func url(_ segments: String...) -> URL {
        var base = root.absoluteString
        if base.hasSuffix("/") { base.removeLast() }
        let path = segments.map(\.encodedPathSegment).joined(separator: "/")
        return URL(string: base + "/" + path) ?? segments.reduce(root) { $0.appending(path: $1) }
    }

    /// 项目页（构建配置、环境变量、自定义域名、完整部署历史）。
    public static func projectURL(accountID: String, projectName: String) -> URL {
        url(accountID, "pages", "view", projectName)
    }

    /// 单条部署的详情页（完整构建日志在这里）。
    public static func deploymentURL(accountID: String, projectName: String, deploymentID: String) -> URL {
        url(accountID, "pages", "view", projectName, deploymentID)
    }
}
