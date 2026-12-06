// FlareBar UI/UX 性能基准（入口：scripts/bench.sh）。
// 与 Sources/FlareBar/*.swift（除 main.swift）同模块编译：直接驱动真实的 AppModel、
// MenuContentView、ProjectDetailView、CloudflareClient（URLProtocol 桩 + 固定模拟延迟）。
// 指标：用户可感知等待（墙钟）+ 轮询的主线程/进程 CPU + 直传预处理 + 图标绘制。
import AppKit
import SwiftUI
import FlareCore
import FlareWidgetShared

// MARK: - 计时

enum Clock {
    static func wallMs() -> Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e6 }
    static func threadCPUMs() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e6 }
    static func processCPUMs() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let user = Double(usage.ru_utime.tv_sec) * 1e3 + Double(usage.ru_utime.tv_usec) / 1e3
        let sys = Double(usage.ru_stime.tv_sec) * 1e3 + Double(usage.ru_stime.tv_usec) / 1e3
        return user + sys
    }
    static func peakRSSMB() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_maxrss) / 1_048_576
    }
}

func median(_ values: [Double]) -> Double {
    let sorted = values.sorted()
    guard !sorted.isEmpty else { return 0 }
    let mid = sorted.count / 2
    return sorted.count % 2 == 0 ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
}

struct BenchError: Error, CustomStringConvertible {
    let description: String
}

// MARK: - 固定数据（由 Tests/FlareCoreTests/Fixtures 模板派生，确定性）

enum Config {
    static let accountCount = 3
    static let projectsPerAccount = 40
    static let perPage = 10
    static let deploymentsPerEnv = 25
    /// 每个 HTTP 请求的模拟往返延迟（秒）。真实 Cloudflare RTT 远大于此；固定值保证可复现。
    static let latency: Double = 0.02
    static let reps = 5
    static let openTicks = 5
    static let closedTicks = 8
}

final class Routes: @unchecked Sendable {
    let accounts: Data
    /// accountID -> pages（1-based 下标 - 1）
    let projectPages: [String: [Data]]
    let deployments: [String: Data]
    let logs: Data
    let accountIDs: [String]
    let firstProjectName: String

    init(fixtures: URL) throws {
        func load(_ name: String) throws -> [String: Any] {
            let data = try Data(contentsOf: fixtures.appending(path: name))
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw BenchError(description: "fixture \(name) not an object")
            }
            return object
        }
        func encode(_ object: Any) throws -> Data {
            try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        }
        func envelope(_ result: Any, page: Int = 1, perPage: Int, count: Int, total: Int) -> [String: Any] {
            [
                "result": result, "success": true, "errors": [Any](), "messages": [Any](),
                "result_info": [
                    "page": page, "per_page": perPage, "count": count, "total_count": total,
                    "total_pages": max(1, (total + perPage - 1) / perPage),
                ],
            ]
        }
        func uuid(_ a: Int, _ b: Int) -> String {
            String(format: "%08x-0000-4000-8000-%012x", a, b)
        }
        func stamp(_ day: Int, _ minute: Int) -> String {
            String(format: "2026-09-%02dT%02d:%02d:31.063184Z", 1 + day % 28, (minute / 60) % 24, minute % 60)
        }

        let projectTemplate = (try load("projects-p1.json")["result"] as! [[String: Any]])[0]
        let deploymentTemplates = try load("deployments-poll.json")["result"] as! [[String: Any]]
        let statuses = ["success", "success", "success", "failure", "success", "success", "active", "success"]

        var accountObjects: [[String: Any]] = []
        var ids: [String] = []
        var pages: [String: [Data]] = [:]
        for a in 0..<Config.accountCount {
            let id = String(format: "%032x", 0xC0FFEE00 + a)
            ids.append(id)
            accountObjects.append(["id": id, "name": "Bench Account \(a)", "type": "standard"])
            var projects: [[String: Any]] = []
            for i in 0..<Config.projectsPerAccount {
                var project = projectTemplate
                let name = "bench-site-\(a)-\(i)"
                project["id"] = uuid(a + 1, i)
                project["name"] = name
                project["subdomain"] = "\(name).pages.dev"
                project["created_on"] = stamp(i, i * 7)
                var canonical = (projectTemplate["canonical_deployment"] as? [String: Any]) ?? [:]
                canonical["id"] = uuid(1000 + a, i)
                canonical["short_id"] = String(format: "%08x", 0x5a2c0000 + a * 1000 + i)
                canonical["project_name"] = name
                canonical["url"] = "https://\(String(format: "%08x", 0x5a2c0000 + i)).\(name).pages.dev"
                canonical["created_on"] = stamp(i, i * 11)
                canonical["modified_on"] = stamp(i, i * 11 + 1)
                var stage = (canonical["latest_stage"] as? [String: Any]) ?? [:]
                stage["status"] = statuses[(a * Config.projectsPerAccount + i) % statuses.count]
                canonical["latest_stage"] = stage
                project["canonical_deployment"] = canonical
                project["latest_deployment"] = canonical
                projects.append(project)
            }
            var accountPages: [Data] = []
            var start = 0
            var page = 1
            while start < projects.count {
                let slice = Array(projects[start..<min(start + Config.perPage, projects.count)])
                accountPages.append(try encode(envelope(
                    slice, page: page, perPage: Config.perPage, count: slice.count, total: projects.count
                )))
                start += Config.perPage
                page += 1
            }
            pages[id] = accountPages
        }
        accountIDs = ids
        projectPages = pages
        firstProjectName = "bench-site-0-5"
        accounts = try encode(envelope(accountObjects, perPage: 20, count: ids.count, total: ids.count))

        var byEnv: [String: Data] = [:]
        for env in DeploymentEnvironment.allCases {
            var list: [[String: Any]] = []
            for j in 0..<Config.deploymentsPerEnv {
                var d = deploymentTemplates[j % deploymentTemplates.count]
                d["id"] = uuid(2000 + (env == .production ? 0 : 1), j)
                d["short_id"] = String(format: "%08x", 0xd0000000 + j)
                d["environment"] = env.rawValue
                d["url"] = "https://\(String(format: "%08x", 0xd0000000 + j)).bench-site-0-5.pages.dev"
                d["created_on"] = stamp(27 - j, j * 13)
                d["modified_on"] = stamp(27 - j, j * 13 + 2)
                d["aliases"] = j % 4 == 0 ? ["branch-\(j).bench-site-0-5.pages.dev"] : nil
                var stage = (d["latest_stage"] as? [String: Any]) ?? [:]
                stage["status"] = j == 3 ? "failure" : "success"
                d["latest_stage"] = stage
                d["deployment_trigger"] = [
                    "type": j % 2 == 0 ? "github:push" : "ad_hoc",
                    "metadata": [
                        "branch": env == .production ? "main" : "feature/bench-\(j)",
                        "commit_hash": String(repeating: String(format: "%x", j % 16), count: 40),
                        "commit_message": "Bench commit \(j): refine layout and fix the flaky deploy step",
                        "commit_dirty": false,
                    ] as [String: Any],
                ] as [String: Any]
                list.append(d.compactMapValues { $0 })
            }
            byEnv[env.rawValue] = try encode(envelope(
                list, perPage: Config.deploymentsPerEnv, count: list.count, total: 60
            ))
        }
        deployments = byEnv

        let logLines: [[String: Any]] = (0..<200).map { i in
            ["ts": stamp(1, i % 600), "line": "build step \(i): compiling module \(i % 17) …"]
        }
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
        let accountID = rest[0]
        if rest.count == 3, rest[1] == "pages", rest[2] == "projects" {
            guard let pages = projectPages[accountID] else { return (404, Data()) }
            let page = Int(query["page"] ?? "1") ?? 1
            return (200, pages[max(0, min(pages.count - 1, page - 1))])
        }
        if rest.count == 5, rest[4] == "deployments" {
            return (200, deployments[query["env"] ?? "production"] ?? Data())
        }
        if rest.last == "logs" { return (200, logs) }
        return (404, Data())
    }
}

final class BenchURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var routes: Routes?
    nonisolated(unsafe) static var latency: Double = 0
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _requests = 0
    static var requests: Int {
        lock.lock(); defer { lock.unlock() }
        return _requests
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock(); Self._requests += 1; Self.lock.unlock()
        guard let url = request.url, let routes = Self.routes else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let (status, body) = routes.respond(to: url)
        let deliver: @Sendable () -> Void = { [self] in
            let response = HTTPURLResponse(
                url: url, statusCode: status, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }
        if Self.latency > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + Self.latency, execute: deliver)
        } else {
            deliver()
        }
    }

    override func stopLoading() {}
}

final class BenchTokenStore: TokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String: String]
    init(ids: [String]) {
        tokens = Dictionary(uniqueKeysWithValues: ids.map { ($0, "bench-token-\($0)") })
    }
    func save(token: String, accountID: String) throws { lock.lock(); tokens[accountID] = token; lock.unlock() }
    func token(for accountID: String) throws -> String? { lock.lock(); defer { lock.unlock() }; return tokens[accountID] }
    func delete(accountID: String) throws { lock.lock(); tokens[accountID] = nil; lock.unlock() }
    func allAccountIDs() throws -> [String] { lock.lock(); defer { lock.unlock() }; return tokens.keys.sorted() }
}

// MARK: - 离屏渲染面

/// 模拟 popover / NSPanel：NSHostingController 进窗口（不上屏），每次 render 强制布局 + 绘制一帧。
@MainActor
final class Surface {
    let window: NSWindow
    let controller: NSViewController

    init<V: View>(_ view: V, size: NSSize) {
        controller = NSHostingController(rootView: view)
        window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
    }

    /// popover/NSPanel 按 NSHostingController 的 preferredContentSize 定尺寸（为零时退回 fittingSize）。
    func render() {
        let view = controller.view
        view.layoutSubtreeIfNeeded()
        var size = controller.preferredContentSize
        if size.width <= 0 || size.height <= 0 { size = view.fittingSize }
        if window.contentLayoutRect.size != size { window.setContentSize(size) }
        view.layoutSubtreeIfNeeded()
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0,
              let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else {
            renderFailures += 1
            return
        }
        view.cacheDisplay(in: bounds, to: rep)
    }

    var renderFailures = 0

    var height: CGFloat { controller.view.bounds.height }

    func close() {
        window.contentViewController = nil
        window.close()
    }
}

@MainActor
func waitUntil(_ label: String, timeoutMs: Double = 15_000, _ condition: () -> Bool) async throws {
    let start = Clock.wallMs()
    while !condition() {
        if Clock.wallMs() - start > timeoutMs { throw BenchError(description: "timeout waiting for \(label)") }
        try await Task.sleep(for: .milliseconds(1))
    }
}

// MARK: - 场景

struct RepResult {
    var launchToData = 0.0
    var popoverOpen = 0.0
    var openDetail = 0.0
    var switchEnv = 0.0
    var backToList = 0.0
    var openTickWall = 0.0
    var openTickMainCPU = 0.0
    var closedTickCPU = 0.0
    var menuHeight = 0.0
}

@MainActor
func makeClient() -> CloudflareClient {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [BenchURLProtocol.self]
    config.timeoutIntervalForRequest = 15
    // 产品路径（AppModel）持久化翻页提示：重启后首轮 projects 即并发发齐，基准同拍。
    // 用基准进程自己的 standard 域，不写进 app 的 AppStorageContainer。
    return CloudflareClient(session: URLSession(configuration: config), pageHintsDefaults: .standard)
}

@MainActor
func runRep(routes: Routes) async throws -> RepResult {
    var r = RepResult()
    BenchURLProtocol.latency = Config.latency
    let client = makeClient()
    let expectedProjects = Config.accountCount * Config.projectsPerAccount

    // S1 冷启动 → 项目数据就绪（状态图标按 worst-status 重绘一次）
    var t = Clock.wallMs()
    let model = AppModel(
        api: client,
        tokenStore: BenchTokenStore(ids: routes.accountIDs),
        preferenceStore: InMemoryPreferenceStore()
    )
    model.start()
    try await waitUntil("projects") {
        model.accounts.accounts.count == Config.accountCount
            && model.projects.projectsByAccount.values.reduce(0) { $0 + $1.count } == expectedProjects
    }
    _ = FlareMark.statusImage(status: model.healthStatus, appearance: NSAppearance(named: .aqua)!)
        .cgImage(forProposedRect: nil, context: nil, hints: nil)
    r.launchToData = Clock.wallMs() - t
    model.stop()
    try await Task.sleep(for: .milliseconds(5))

    // S2 打开 popover：创建托管控制器 + 首帧
    t = Clock.wallMs()
    let menu = Surface(MenuContentView(model: model), size: NSSize(width: MenuContentView.width, height: 420))
    model.panelOpen = true
    menu.render()
    r.popoverOpen = Clock.wallMs() - t
    r.menuHeight = Double(menu.height)

    // S3 点项目 → 详情面板首帧带 25 条部署
    var detail: Surface?
    model.openDetail = { _, _ in
        if detail == nil {
            detail = Surface(
                ProjectDetailView(model: model).frame(width: ProjectDetailPanel.size.width),
                size: ProjectDetailPanel.size
            )
        }
    }
    model.showProjectList = { menu.render() }
    guard let project = model.projects.projectsByAccount[routes.accountIDs[0]]?
        .first(where: { $0.name == routes.firstProjectName }) else {
        throw BenchError(description: "missing project \(routes.firstProjectName)")
    }
    t = Clock.wallMs()
    model.selectProject(project, accountID: routes.accountIDs[0])
    try await waitUntil("detail production") {
        model.deployments.isLoaded && model.deployments.deployments.count == Config.deploymentsPerEnv
    }
    detail?.render()
    r.openDetail = Clock.wallMs() - t

    // S4 切 Preview tab
    t = Clock.wallMs()
    model.switchEnvironment(.preview)
    detail?.render()
    try await waitUntil("detail preview") {
        model.deployments.isLoaded && model.deployments.selectedEnvironment == .preview
            && model.deployments.deployments.count == Config.deploymentsPerEnv
    }
    detail?.render()
    r.switchEnv = Clock.wallMs() - t

    // S5 返回项目列表
    t = Clock.wallMs()
    model.backToProjectList()
    r.backToList = Clock.wallMs() - t
    try await Task.sleep(for: .milliseconds(30)) // 让上一步遗留的刷新落地，不污染 tick 计量

    // S6 详情面板常开的稳态轮询：数据不变时每 tick 的墙钟与主线程 CPU
    model.selectProject(project, accountID: routes.accountIDs[0])
    try await waitUntil("detail reopen") { model.deployments.isLoaded }
    try await Task.sleep(for: .milliseconds(30))
    detail?.render()
    let engine = PollingEngine(
        api: client, accounts: model.accounts, projects: model.projects, deployments: model.deployments
    )
    var tickWalls: [Double] = []
    var tickCPU: [Double] = []
    for _ in 0..<Config.openTicks {
        let w0 = Clock.wallMs()
        let c0 = Clock.threadCPUMs()
        await engine.tick(fetchDetail: true)
        detail?.render()
        tickCPU.append(Clock.threadCPUMs() - c0)
        tickWalls.append(Clock.wallMs() - w0)
    }
    r.openTickWall = median(tickWalls)
    r.openTickMainCPU = median(tickCPU)

    // S7 面板全关的后台轮询（60s 档）：零延迟下每 tick 的进程 CPU（能耗代理）
    model.backToProjectList()
    model.panelOpen = false
    BenchURLProtocol.latency = 0
    try await Task.sleep(for: .milliseconds(30))
    var closed: [Double] = []
    for _ in 0..<Config.closedTicks {
        let c0 = Clock.processCPUMs()
        await engine.tick(fetchDetail: false)
        closed.append(Clock.processCPUMs() - c0)
    }
    r.closedTickCPU = median(closed)

    guard model.projects.projectsByAccount.values.reduce(0, { $0 + $1.count }) == expectedProjects else {
        throw BenchError(description: "project count drifted")
    }
    let failures = menu.renderFailures + (detail?.renderFailures ?? 1)
    guard failures == 0 else { throw BenchError(description: "\(failures) blank renders") }
    detail?.close()
    menu.close()
    return r
}

// MARK: - 直传预处理（扫描 + 读盘 + BLAKE3）

func ensureSiteFixture(at root: URL) throws {
    let marker = root.appending(path: ".complete-v1")
    if FileManager.default.fileExists(atPath: marker.path) { return }
    try? FileManager.default.removeItem(at: root)
    var state: UInt64 = 0x9E3779B97F4A7C15
    func next() -> UInt64 {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return state
    }
    let exts = ["html", "js", "css", "png", "json", "svg", "woff2", "txt"]
    for i in 0..<400 {
        let dir = root.appending(path: "assets/d\(i % 20)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let size = i % 50 == 0 ? 1_500_000 : Int(next() % 120_000) + 200
        var bytes = [UInt8](repeating: 0, count: size)
        var k = 0
        while k < size {
            var word = next()
            for _ in 0..<8 where k < size {
                bytes[k] = UInt8(truncatingIfNeeded: word); word >>= 8; k += 1
            }
        }
        try Data(bytes).write(to: dir.appending(path: "f\(i).\(exts[i % exts.count])"))
    }
    try Data("<html>bench</html>".utf8).write(to: root.appending(path: "index.html"))
    try Data().write(to: marker)
}

func benchUploadPrep(root: URL) throws -> Double {
    var times: [Double] = []
    for _ in 0..<6 {
        let t = Clock.wallMs()
        let scanned = try SiteCollector.scan(urls: [root])
        let assets = try SiteCollector.collect(scanned: scanned.files)
        guard assets.count == 402 else { throw BenchError(description: "asset count \(assets.count)") }
        times.append(Clock.wallMs() - t)
    }
    return median(Array(times.dropFirst()))
}

@MainActor
func benchStatusIcon() -> Double {
    let appearances = [NSAppearance(named: .aqua)!, NSAppearance(named: .darkAqua)!]
    let statuses: [HealthStatus] = [.green, .orange, .red, .neutral]
    var times: [Double] = []
    for _ in 0..<5 {
        let t = Clock.wallMs()
        for i in 0..<200 {
            let image = FlareMark.statusImage(status: statuses[i % 4], appearance: appearances[i % 2])
            _ = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        times.append(Clock.wallMs() - t)
    }
    return median(times) / 200 * 1000 // µs / icon
}

// MARK: - 入口

@MainActor
func runBench() async throws {
    let args = CommandLine.arguments
    let fixtures = URL(fileURLWithPath: args.count > 1 ? args[1] : "Tests/FlareCoreTests/Fixtures")
    let siteRoot = URL(fileURLWithPath: args.count > 2 ? args[2] : ".build/bench-site")
    let routes = try Routes(fixtures: fixtures)
    BenchURLProtocol.routes = routes

    _ = try await runRep(routes: routes) // 预热：SwiftUI/AppKit 一次性初始化不计入
    var reps: [RepResult] = []
    for _ in 0..<Config.reps {
        reps.append(try await runRep(routes: routes))
    }
    func m(_ key: KeyPath<RepResult, Double>) -> Double { median(reps.map { $0[keyPath: key] }) }

    let launch = m(\.launchToData)
    let popover = m(\.popoverOpen)
    let openDetail = m(\.openDetail)
    let switchEnv = m(\.switchEnv)
    let back = m(\.backToList)
    let openTickWall = m(\.openTickWall)
    let total = launch + popover + openDetail + switchEnv + back + openTickWall

    try ensureSiteFixture(at: siteRoot)
    let upload = try benchUploadPrep(root: siteRoot)
    let icon = benchStatusIcon()

    func emit(_ name: String, _ value: Double) {
        print("METRIC \(name)=\(String(format: "%.3f", value))")
    }
    emit("ux_latency_ms", total)
    emit("launch_to_data_ms", launch)
    emit("popover_open_ms", popover)
    emit("open_detail_ms", openDetail)
    emit("switch_env_ms", switchEnv)
    emit("back_to_list_ms", back)
    emit("open_tick_wall_ms", openTickWall)
    emit("open_tick_main_cpu_ms", m(\.openTickMainCPU))
    emit("closed_tick_cpu_ms", m(\.closedTickCPU))
    emit("menu_height_pt", m(\.menuHeight))
    emit("upload_prep_ms", upload)
    emit("status_icon_us", icon)
    emit("peak_rss_mb", Clock.peakRSSMB())
    print("requests_total=\(BenchURLProtocol.requests)")
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
Task { @MainActor in
    do {
        try await runBench()
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("bench failed: \(error)\n".utf8))
        exit(1)
    }
}
app.run()
