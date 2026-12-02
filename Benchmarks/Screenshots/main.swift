// README 截图生成器：真实的 AppModel + SwiftUI 视图 + 合成数据（URLProtocol 桩），离屏渲染成 PNG。
// 与 Sources/FlareBar/*.swift（除 main.swift）同模块编译。入口：scripts/render-screenshots.sh
// 用法：flareshots <fixtures 目录> <输出目录> [-AppleLanguages "(en)" -AppleLocale en_US]
import AppKit
import SwiftUI
import FlareCore
import FlareWidgetShared

// MARK: - 合成数据（全部虚构；不要换成任何真实账号的数据）

struct ShowcaseProject {
    let name: String
    let status: String
    let minutesAgo: Int
}

struct ShowcaseAccount {
    let id: String
    let name: String
    let projects: [ShowcaseProject]
}

enum Showcase {
    static let accounts = [
        ShowcaseAccount(id: String(format: "%032x", 0xA1), name: "Acme Inc", projects: [
            ShowcaseProject(name: "marketing-site", status: "success", minutesAgo: 4),
            ShowcaseProject(name: "docs", status: "success", minutesAgo: 95),
            ShowcaseProject(name: "blog", status: "failure", minutesAgo: 26),
            ShowcaseProject(name: "storybook", status: "active", minutesAgo: 1),
            ShowcaseProject(name: "status-page", status: "success", minutesAgo: 60 * 24 * 3),
        ]),
        ShowcaseAccount(id: String(format: "%032x", 0xB2), name: "Side Projects", projects: [
            ShowcaseProject(name: "portfolio", status: "success", minutesAgo: 60 * 24 * 5),
            ShowcaseProject(name: "recipes", status: "success", minutesAgo: 60 * 24 * 12),
        ]),
    ]

    /// 详情截图展示的项目。
    static let featuredProject = "marketing-site"

    /// (状态, commit message, 多少分钟前, 触发方式)
    static let productionDeployments: [(String, String, Int, String)] = [
        ("success", "Update pricing page copy", 4, "github:push"),
        ("success", "Fix hero image on Safari", 180, "github:push"),
        ("failure", "Upgrade build tooling", 60 * 26, "github:push"),
        ("success", "Add customer logos section", 60 * 50, "github:push"),
        ("success", "Manual upload from FlareBar", 60 * 24 * 4, "ad_hoc"),
        ("success", "Initial launch", 60 * 24 * 9, "github:push"),
    ]
}

struct ShotError: Error, CustomStringConvertible {
    let description: String
}

/// 用 fixture 里的一条项目 / 部署当模板，生成合成的 API 响应。
final class ShowcaseRoutes: @unchecked Sendable {
    private let accounts: Data
    private var projectsByAccount: [String: Data] = [:]
    private let production: Data
    private let preview: Data
    private let logs: Data

    init(fixtures: URL, now: Date = .now) throws {
        func load(_ name: String) throws -> [String: Any] {
            let data = try Data(contentsOf: fixtures.appending(path: name))
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw ShotError(description: "fixture \(name) is not a JSON object")
            }
            return object
        }
        func encode(_ object: Any) throws -> Data {
            try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        }
        func envelope(_ result: [Any], total: Int) -> [String: Any] {
            [
                "result": result, "success": true, "errors": [Any](), "messages": [Any](),
                "result_info": [
                    "page": 1, "per_page": 25, "count": result.count, "total_count": total, "total_pages": 1,
                ],
            ]
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func stamp(minutesAgo: Int) -> String {
            formatter.string(from: now.addingTimeInterval(-Double(minutesAgo) * 60))
        }

        guard let projectTemplate = (try load("projects-p1.json")["result"] as? [[String: Any]])?.first,
              let deploymentTemplate = (try load("deployments-poll.json")["result"] as? [[String: Any]])?.first
        else {
            throw ShotError(description: "fixtures do not have the expected shape")
        }

        func deployment(
            index: Int, project: String, environment: String, status: String,
            message: String, minutesAgo: Int, trigger: String, branch: String
        ) -> [String: Any] {
            var d = deploymentTemplate
            let shortID = String(format: "%08x", 0x5ac0_0000 + index)
            d["id"] = "\(shortID)-0000-4000-8000-\(String(format: "%012x", index))"
            d["short_id"] = shortID
            d["project_name"] = project
            d["environment"] = environment
            d["url"] = "https://\(shortID).\(project).pages.dev"
            d["aliases"] = NSNull()
            d["created_on"] = stamp(minutesAgo: minutesAgo + 1)
            d["modified_on"] = stamp(minutesAgo: minutesAgo)
            var stage = (d["latest_stage"] as? [String: Any]) ?? [:]
            stage["name"] = "deploy"
            stage["status"] = status
            d["latest_stage"] = stage
            d["deployment_trigger"] = [
                "type": trigger,
                "metadata": [
                    "branch": branch,
                    "commit_hash": trigger == "ad_hoc" ? "" : String(format: "%07x", 0x3f9a2c1 &+ index &* 0x1b7d53) + String(repeating: "0", count: 33),
                    "commit_message": message,
                    "commit_dirty": false,
                ] as [String: Any],
            ] as [String: Any]
            return d
        }

        let productionList = Showcase.productionDeployments.enumerated().map { index, row in
            deployment(
                index: index, project: Showcase.featuredProject, environment: "production",
                status: row.0, message: row.1, minutesAgo: row.2, trigger: row.3, branch: "main"
            )
        }

        var accountObjects: [[String: Any]] = []
        var counter = 0
        for account in Showcase.accounts {
            accountObjects.append(["id": account.id, "name": account.name, "type": "standard"])
            var projects: [[String: Any]] = []
            for project in account.projects {
                counter += 1
                var p = projectTemplate
                p["id"] = String(format: "%08x-0000-4000-8000-%012x", 0x9000 + counter, counter)
                p["name"] = project.name
                p["subdomain"] = "\(project.name).pages.dev"
                p["domains"] = ["\(project.name).pages.dev"]
                p["production_branch"] = "main"
                // 详情截图的项目：当前生产部署就是列表里的第一条（它不该出现「回滚」按钮）。
                let canonical = project.name == Showcase.featuredProject
                    ? productionList[0]
                    : deployment(
                        index: 100 + counter, project: project.name, environment: "production",
                        status: project.status, message: "Latest production deployment",
                        minutesAgo: project.minutesAgo, trigger: "github:push", branch: "main"
                    )
                p["canonical_deployment"] = canonical
                p["latest_deployment"] = canonical
                projects.append(p)
            }
            projectsByAccount[account.id] = try encode(envelope(projects, total: projects.count))
        }
        accounts = try encode(envelope(accountObjects, total: accountObjects.count))

        production = try encode(envelope(productionList, total: productionList.count))
        let previewList = [
            deployment(
                index: 50, project: Showcase.featuredProject, environment: "preview", status: "success",
                message: "Try the new checkout flow", minutesAgo: 42, trigger: "github:push", branch: "checkout-redesign"
            ),
            deployment(
                index: 51, project: Showcase.featuredProject, environment: "preview", status: "success",
                message: "Manual upload from FlareBar", minutesAgo: 60 * 7, trigger: "ad_hoc", branch: "preview"
            ),
        ]
        preview = try encode(envelope(previewList, total: previewList.count))
        let logLines: [[String: Any]] = [
            "Cloning repository...", "Installing dependencies", "Executing user command: npm run build",
            "error: Cannot find module 'vite-plugin-legacy'", "Failed: build command exited with code: 1",
        ].map { ["ts": stamp(minutesAgo: 60 * 26), "line": $0] }
        logs = try encode(["result": ["data": logLines, "total": logLines.count], "success": true])
    }

    func respond(to url: URL) -> (Int, Data) {
        let parts = url.path.split(separator: "/").map(String.init)
        let query = Dictionary(
            uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                .map { ($0.name, $0.value ?? "") }
        )
        // /client/v4/accounts[/{id}/pages/projects[/{name}/deployments[/{id}/history/logs]]]
        guard let accountsIndex = parts.firstIndex(of: "accounts") else { return (404, Data()) }
        let rest = Array(parts[(accountsIndex + 1)...])
        if rest.isEmpty { return (200, accounts) }
        if rest.count == 3, rest[1] == "pages", rest[2] == "projects" {
            return projectsByAccount[rest[0]].map { (200, $0) } ?? (404, Data())
        }
        if rest.count == 5, rest[4] == "deployments" {
            return (200, query["env"] == "preview" ? preview : production)
        }
        if rest.last == "logs" { return (200, logs) }
        return (404, Data())
    }
}

final class ShowcaseURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var routes: ShowcaseRoutes?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let routes = Self.routes else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let (status, body) = routes.respond(to: url)
        let response = HTTPURLResponse(
            url: url, statusCode: status, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class ShowcaseTokenStore: TokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String: String]

    init(ids: [String]) {
        tokens = Dictionary(uniqueKeysWithValues: ids.map { ($0, "showcase-token-\($0)") })
    }

    func save(token: String, accountID: String) throws { lock.withLock { tokens[accountID] = token } }
    func token(for accountID: String) throws -> String? { lock.withLock { tokens[accountID] } }
    func delete(accountID: String) throws { lock.withLock { tokens[accountID] = nil } }
    func allAccountIDs() throws -> [String] { lock.withLock { tokens.keys.sorted() } }
}

// MARK: - 离屏渲染

/// 把视图放进不上屏的窗口，按 2x 画进位图。背景与圆角在这里补上（popover / NSPanel 的窗口背景不属于 SwiftUI 视图）。
@MainActor
func renderPNG<V: View>(_ view: V, size: NSSize, dark: Bool, scale: CGFloat = 2) throws -> Data {
    let shape = RoundedRectangle(cornerRadius: 12)
    let framed = view
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color(nsColor: .separatorColor)))
    let controller = NSHostingController(rootView: framed)
    let window = NSWindow(
        contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size),
        styleMask: [.borderless], backing: .buffered, defer: false
    )
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.contentViewController = controller
    defer {
        window.contentViewController = nil
        window.close()
    }
    let host = controller.view
    host.layoutSubtreeIfNeeded()
    var fitting = controller.preferredContentSize
    if fitting.width <= 0 || fitting.height <= 0 { fitting = host.fittingSize }
    window.setContentSize(fitting)
    host.layoutSubtreeIfNeeded()
    let bounds = host.bounds
    guard bounds.width > 0, bounds.height > 0,
          let rep = NSBitmapImageRep(
              bitmapDataPlanes: nil,
              pixelsWide: Int(bounds.width * scale), pixelsHigh: Int(bounds.height * scale),
              bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
              colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
          )
    else {
        throw ShotError(description: "could not create a bitmap for the view")
    }
    rep.size = bounds.size
    host.cacheDisplay(in: bounds, to: rep)
    guard let png = rep.representation(using: .png, properties: [:]) else {
        throw ShotError(description: "PNG encoding failed")
    }
    return png
}

@MainActor
func waitUntil(_ label: String, _ condition: () -> Bool) async throws {
    for _ in 0..<3_000 where !condition() {
        try await Task.sleep(for: .milliseconds(5))
    }
    if !condition() { throw ShotError(description: "timeout waiting for \(label)") }
}

// MARK: - 入口

@MainActor
func runScreenshots() async throws {
    let arguments = CommandLine.arguments
    guard arguments.count >= 3 else {
        throw ShotError(description: "usage: flareshots <fixtures dir> <output dir>")
    }
    let fixtures = URL(fileURLWithPath: arguments[1], isDirectory: true)
    let output = URL(fileURLWithPath: arguments[2], isDirectory: true)
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

    ShowcaseURLProtocol.routes = try ShowcaseRoutes(fixtures: fixtures)
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [ShowcaseURLProtocol.self]
    let client = CloudflareClient(session: URLSession(configuration: configuration), pageHintsDefaults: nil)
    let model = AppModel(
        api: client,
        tokenStore: ShowcaseTokenStore(ids: Showcase.accounts.map(\.id)),
        preferenceStore: InMemoryPreferenceStore()
    )
    model.start()
    let expectedProjects = Showcase.accounts.reduce(0) { $0 + $1.projects.count }
    try await waitUntil("projects") {
        model.accounts.accounts.count == Showcase.accounts.count
            && model.projects.projectsByAccount.values.reduce(0) { $0 + $1.count } == expectedProjects
    }
    model.stop()
    model.panelOpen = true

    for dark in [false, true] {
        let name = dark ? "menu-dark.png" : "menu-light.png"
        let png = try renderPNG(MenuContentView(model: model), size: NSSize(width: 340, height: 360), dark: dark)
        try png.write(to: output.appending(path: name))
    }

    model.openDetail = { _, _ in }
    let account = Showcase.accounts[0]
    guard let project = model.projects.projectsByAccount[account.id]?
        .first(where: { $0.name == Showcase.featuredProject })
    else {
        throw ShotError(description: "featured project is missing from the model")
    }
    model.selectProject(project, accountID: account.id)
    try await waitUntil("deployments") {
        model.deployments.isLoaded && model.deployments.deployments.count == Showcase.productionDeployments.count
    }
    for dark in [false, true] {
        let name = dark ? "detail-dark.png" : "detail-light.png"
        let png = try renderPNG(
            ProjectDetailView(model: model).frame(width: ProjectDetailPanel.size.width),
            size: ProjectDetailPanel.size, dark: dark
        )
        try png.write(to: output.appending(path: name))
    }
    print("wrote menu-light.png menu-dark.png detail-light.png detail-dark.png to \(output.path)")
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
Task { @MainActor in
    do {
        try await runScreenshots()
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("screenshots failed: \(error)\n".utf8))
        exit(1)
    }
}
app.run()
