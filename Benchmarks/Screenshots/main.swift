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
    let commitMessage: String
    let trigger: String
}

struct ShowcaseAccount {
    let id: String
    let name: String
    let projects: [ShowcaseProject]
}

enum Showcase {
    static let accounts = [
        ShowcaseAccount(id: String(format: "%032x", 0xA1), name: "Acme Inc", projects: [
            ShowcaseProject(name: "marketing-site", status: "success", minutesAgo: 4, commitMessage: "Update pricing page copy", trigger: "github:push"),
            ShowcaseProject(name: "docs", status: "success", minutesAgo: 120, commitMessage: "Add webhook retry examples", trigger: "github:push"),
            ShowcaseProject(name: "blog", status: "failure", minutesAgo: 26, commitMessage: "Upgrade build tooling", trigger: "github:push"),
            ShowcaseProject(name: "storybook", status: "active", minutesAgo: 1, commitMessage: "Update button tokens", trigger: "github:push"),
            ShowcaseProject(name: "status-page", status: "success", minutesAgo: 60 * 24 * 3, commitMessage: "Bump uptime checks", trigger: "github:push"),
        ]),
        ShowcaseAccount(id: String(format: "%032x", 0xB2), name: "Side Projects", projects: [
            ShowcaseProject(name: "portfolio", status: "success", minutesAgo: 60 * 24 * 5, commitMessage: "Manual upload from FlareBar", trigger: "ad_hoc"),
            ShowcaseProject(name: "recipes", status: "success", minutesAgo: 60 * 24 * 14, commitMessage: "Add sourdough notes", trigger: "github:push"),
        ]),
    ]

    /// 详情截图展示的项目。
    static let featuredProject = "marketing-site"

    /// (状态, commit message, 多少分钟前, 触发方式)
    static let productionDeployments: [(String, String, Int, String)] = [
        ("success", "Update pricing page copy", 4, "github:push"),
        ("success", "Fix hero image on Safari", 180, "github:push"),
        ("failure", "Upgrade build tooling", 60 * 26, "github:push"),
        ("success", "Manual upload from FlareBar", 60 * 24 * 4, "ad_hoc"),
        ("success", "Add customer logos section", 60 * 24 * 6, "github:push"),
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
        func stamp(secondsAgo: Int) -> String {
            formatter.string(from: now.addingTimeInterval(-Double(secondsAgo)))
        }
        func stamp(minutesAgo: Int) -> String {
            stamp(secondsAgo: minutesAgo * 60)
        }

        guard let projectTemplate = (try load("projects-p1.json")["result"] as? [[String: Any]])?.first,
              let deploymentTemplate = (try load("deployments-poll.json")["result"] as? [[String: Any]])?.first
        else {
            throw ShotError(description: "fixtures do not have the expected shape")
        }

        func makeStages(status: String, minutesAgo: Int, trigger: String) -> [[String: Any]] {
            let base = minutesAgo * 60
            if trigger == "ad_hoc" {
                return [
                    ["name": "queued", "status": "success", "started_on": stamp(secondsAgo: base + 5), "ended_on": stamp(secondsAgo: base + 4)],
                    ["name": "deploy", "status": status, "started_on": stamp(secondsAgo: base + 4), "ended_on": stamp(secondsAgo: base)],
                ]
            }
            if status == "failure" {
                return [
                    ["name": "queued", "status": "success", "started_on": stamp(secondsAgo: base + 27), "ended_on": stamp(secondsAgo: base + 25)],
                    ["name": "initialize", "status": "success", "started_on": stamp(secondsAgo: base + 25), "ended_on": stamp(secondsAgo: base + 21)],
                    ["name": "clone_repo", "status": "success", "started_on": stamp(secondsAgo: base + 21), "ended_on": stamp(secondsAgo: base + 18)],
                    ["name": "build", "status": "failure", "started_on": stamp(secondsAgo: base + 18), "ended_on": stamp(secondsAgo: base)],
                ]
            }
            return [
                ["name": "queued", "status": "success", "started_on": stamp(secondsAgo: base + 24), "ended_on": stamp(secondsAgo: base + 22)],
                ["name": "initialize", "status": "success", "started_on": stamp(secondsAgo: base + 22), "ended_on": stamp(secondsAgo: base + 18)],
                ["name": "clone_repo", "status": "success", "started_on": stamp(secondsAgo: base + 18), "ended_on": stamp(secondsAgo: base + 15)],
                ["name": "build", "status": status, "started_on": stamp(secondsAgo: base + 15), "ended_on": stamp(secondsAgo: base + 3)],
                ["name": "deploy", "status": status, "started_on": stamp(secondsAgo: base + 3), "ended_on": stamp(secondsAgo: base)],
            ]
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
            let stages = makeStages(status: status, minutesAgo: minutesAgo, trigger: trigger)
            d["stages"] = stages
            d["latest_stage"] = stages.last ?? ["name": "deploy", "status": status]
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
                        status: project.status, message: project.commitMessage,
                        minutesAgo: project.minutesAgo, trigger: project.trigger, branch: "main"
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
                message: "Test annual pricing toggle & billing table", minutesAgo: 12, trigger: "github:push", branch: "feat/pricing-v2"
            ),
            deployment(
                index: 51, project: Showcase.featuredProject, environment: "preview", status: "active",
                message: "Fix Safari hero image aspect ratio", minutesAgo: 1, trigger: "github:push", branch: "fix/safari-hero"
            ),
        ]
        preview = try encode(envelope(previewList, total: previewList.count))
        let logBase = 60 * 26 * 60
        let logLines: [[String: Any]] = [
            (logBase + 10, "$ npm run build"),
            (logBase + 8, "vite v6.2.1 building dist..."),
            (logBase + 5, "error TS2322: Missing prop width"),
            (logBase + 5, "Failed: build exited with code 1"),
        ].map { ["ts": stamp(secondsAgo: $0.0), "line": $0.1] }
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

// MARK: - 离屏渲染（24pt Tahoe 渐变画布 + 18pt 液态玻璃外壳 + 18pt 柔和投影）

struct TahoeScreenshotBackdrop: View {
    let dark: Bool

    var body: some View {
        ZStack {
            if dark {
                LinearGradient(
                    colors: [
                        Color(red: 0.086, green: 0.114, blue: 0.212),
                        Color(red: 0.094, green: 0.098, blue: 0.145),
                        Color(red: 0.196, green: 0.125, blue: 0.106),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [Color(red: 0.18, green: 0.26, blue: 0.56).opacity(0.42), .clear],
                    center: .topLeading,
                    startRadius: 20,
                    endRadius: 340
                )
                RadialGradient(
                    colors: [Color(red: 0.68, green: 0.31, blue: 0.15).opacity(0.30), .clear],
                    center: .bottomTrailing,
                    startRadius: 20,
                    endRadius: 320
                )
            } else {
                LinearGradient(
                    colors: [
                        Color(red: 0.784, green: 0.855, blue: 0.996),
                        Color(red: 0.918, green: 0.875, blue: 0.969),
                        Color(red: 0.988, green: 0.859, blue: 0.773),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [Color(red: 0.67, green: 0.80, blue: 1.0).opacity(0.45), .clear],
                    center: .topLeading,
                    startRadius: 20,
                    endRadius: 340
                )
                RadialGradient(
                    colors: [Color(red: 1.0, green: 0.77, blue: 0.62).opacity(0.45), .clear],
                    center: .bottomTrailing,
                    startRadius: 20,
                    endRadius: 340
                )
            }
        }
    }
}

/// 把视图放进不上屏的窗口，包在 24pt Tahoe 柔和背景框与 18pt 圆角液态玻璃壳里，按 2x 画进位图。
@MainActor
func renderPNG<V: View>(_ view: V, size: NSSize, dark: Bool, scale: CGFloat = 2) throws -> Data {
    let shellShape = RoundedRectangle(cornerRadius: 18, style: .continuous)
    let shellFill = dark
        ? Color(red: 0.082, green: 0.094, blue: 0.125).opacity(0.84)
        : Color.white.opacity(0.66)
    let rimStroke = dark
        ? Color.white.opacity(0.16)
        : Color.white.opacity(0.88)

    let framed = ZStack {
        TahoeScreenshotBackdrop(dark: dark)
        view
            .background(shellFill, in: shellShape)
            .clipShape(shellShape)
            .overlay(shellShape.strokeBorder(rimStroke, lineWidth: 1.25))
            .shadow(color: Color.black.opacity(dark ? 0.50 : 0.16), radius: 18, y: 10)
            .padding(24)
    }
    .environment(\.colorScheme, dark ? .dark : .light)

    let controller = NSHostingController(rootView: framed)
    let window = NSWindow(
        contentRect: NSRect(
            origin: NSPoint(x: -20_000, y: -20_000),
            size: NSSize(width: size.width + 48, height: size.height + 48)
        ),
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
              colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0
          )?.retagging(with: .sRGB)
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

    // 高亮首行 marketing-site 以展示 Tahoe 键盘焦点环
    let account = Showcase.accounts[0]
    guard let project = model.projects.projectsByAccount[account.id]?
        .first(where: { $0.name == Showcase.featuredProject })
    else {
        throw ShotError(description: "featured project is missing from the model")
    }
    model.highlightedProject = MenuListItem(accountID: account.id, projectID: project.id)

    for dark in [false, true] {
        let name = dark ? "menu-dark.png" : "menu-light.png"
        let png = try renderPNG(
            MenuContentView(model: model),
            size: NSSize(width: MenuContentView.width, height: 560),
            dark: dark
        )
        try png.write(to: output.appending(path: name))
    }

    model.openDetail = { _, _ in }
    model.selectProject(project, accountID: account.id)
    try await waitUntil("deployments") {
        model.deployments.isLoaded && model.deployments.deployments.count == Showcase.productionDeployments.count
    }

    // 展开失败部署并加载日志，使详情截图呈现完整阶段导轨 + 暗黑终端 LogTailView
    if let failed = model.deployments.deployments.first(where: { $0.latestStage?.status == .failure }) {
        model.session.toggleExpanded(failed.id)
        model.fetchLogsIfNeeded(for: failed)
        try await waitUntil("failure logs") {
            model.deployments.logsByDeploymentID[failed.id] != nil
        }
    }

    for dark in [false, true] {
        let name = dark ? "detail-dark.png" : "detail-light.png"
        let png = try renderPNG(
            ProjectDetailView(model: model, showsSimulatedCloseControl: true)
                .frame(width: ProjectDetailPanel.size.width),
            size: ProjectDetailPanel.size,
            dark: dark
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
