import Testing
import Foundation
@testable import FlareCore

// MARK: - 分桶

struct AssetBucketingTests {
    private func asset(_ size: Int, path: String = "a.html") -> SiteCollector.HashedFile {
        SiteCollector.HashedFile(
            path: path, key: path, size: Int64(size), contentType: "text/html",
            sourceURL: URL(fileURLWithPath: "/dev/null")
        )
    }

    @Test func emptyInputSingleEmptyBucket() {
        #expect(AssetBucketing.buckets([]).isEmpty)
    }

    @Test func payloadLimitFlushesBucket() {
        // 3 × 30MiB：第二块放不下 → [30, 30, 30] 三桶（单文件超载荷独占一桶）
        let size = 30 * 1024 * 1024
        let result = AssetBucketing.buckets([asset(size, path: "1"), asset(size, path: "2"), asset(size, path: "3")])
        #expect(result.map(\.count) == [1, 1, 1])
    }

    @Test func filesCountLimitFlushesBucket() {
        let result = AssetBucketing.buckets((0..<2500).map { asset(1, path: "f\($0)") }, maxPayloadBytes: 10_000_000)
        #expect(result.map(\.count) == [2000, 500])
    }

    @Test func smallFilesPackTightly() {
        let result = AssetBucketing.buckets((0..<10).map { asset(100, path: "f\($0)") })
        #expect(result.count == 1 && result[0].count == 10)
    }
}

// MARK: - SiteCollector（真实临时目录，不 mock 文件系统）

struct SiteCollectorTests {
    private var tmp: URL { FileManager.default.temporaryDirectory.appendingPathComponent("flarebar-test-\(UUID().uuidString)") }

    /// 根目录不存在时 Data.write(to:) 会 ENOENT：先建根。
    private func makeRoot(_ url: URL? = nil) -> URL {
        let url = url ?? tmp
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeSite() -> URL {
        let root = tmp
        try! FileManager.default.createDirectory(at: root.appendingPathComponent("img"), withIntermediateDirectories: true)
        try! FileManager.default.createDirectory(at: root.appendingPathComponent("css"), withIntermediateDirectories: true)
        try! Data("<html>hi</html>".utf8).write(to: root.appendingPathComponent("index.html"))
        try! Data("body{}".utf8).write(to: root.appendingPathComponent("css/style.css"))
        try! Data("png".utf8).write(to: root.appendingPathComponent("img/logo.png"))
        try! Data("junk".utf8).write(to: root.appendingPathComponent(".DS_Store"))
        try! FileManager.default.createDirectory(at: root.appendingPathComponent(".git/objects"), withIntermediateDirectories: true)
        try! Data("git".utf8).write(to: root.appendingPathComponent(".git/objects/aa"))
        return root
    }

    @Test func scanWalksRecursivelyAndSkipsGitAndDSStore() throws {
        let root = makeSite()
        defer { try? FileManager.default.removeItem(at: root) }
        let (files, tempRoots) = try SiteCollector.scan(urls: [root])
        #expect(tempRoots.isEmpty)
        // 单目录拖入 = 目录即站点根（相对路径不带目录名）；.DS_Store 与 .git/ 被跳过
        #expect(files.map(\.relativePath).sorted() == ["css/style.css", "img/logo.png", "index.html"])
    }

    @Test func collectHashesWithWranglerAlgorithm() throws {
        let root = makeSite()
        defer { try? FileManager.default.removeItem(at: root) }
        let (files, _) = try SiteCollector.scan(urls: [root])
        let assets = try SiteCollector.collect(scanned: files)
        let index = try #require(assets.first { $0.path == "index.html" })
        // Phase 0 §5.2 向量：blake3(base64 + ext) 前 32 hex
        #expect(index.key == "c7c80743d6c079822f72f66347942cee")
        #expect(index.manifestKey == "/index.html")
        #expect(index.contentType == "text/html")
        let png = try #require(assets.first { $0.path == "img/logo.png" })
        #expect(png.contentType == "image/png")
    }

    @Test func collectKeepsMetadataOnly() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let contents = Data("<html>hi</html>".utf8)
        try contents.write(to: root.appendingPathComponent("index.html"))
        let (files, _) = try SiteCollector.scan(urls: [root])
        let assets = try SiteCollector.collect(scanned: files)
        #expect(assets.count == 1)
        let hashed = try #require(assets.first)
        #expect(hashed.size == 15)
        #expect(try Data(contentsOf: hashed.sourceURL) == contents)
        #expect(hashed.key == SiteAsset(path: "index.html", data: contents, contentType: "text/html").key)
        #expect(hashed.contentType == "text/html")
    }

    @Test func loadRoundTripsContent() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let contents = Data("<html>hi</html>".utf8)
        try contents.write(to: root.appendingPathComponent("index.html"))
        let (files, _) = try SiteCollector.scan(urls: [root])
        let assets = try SiteCollector.collect(scanned: files)
        let loaded = try SiteCollector.load(assets[0])
        #expect(loaded.data == contents)
        #expect(loaded.key == assets[0].key)
    }

    @Test func loadRejectsFileChangedAfterHashing() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("<html>hi</html>".utf8).write(to: root.appendingPathComponent("index.html"))
        let (files, _) = try SiteCollector.scan(urls: [root])
        let assets = try SiteCollector.collect(scanned: files)
        try Data("<html>changed</html>".utf8).write(to: root.appendingPathComponent("index.html"))
        #expect(throws: SiteCollectorError.changedDuringUpload(path: "index.html")) {
            try SiteCollector.load(assets[0])
        }
    }

    @Test func loadRejectsMissingFile() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("<html>hi</html>".utf8).write(to: root.appendingPathComponent("index.html"))
        let (files, _) = try SiteCollector.scan(urls: [root])
        let assets = try SiteCollector.collect(scanned: files)
        try FileManager.default.removeItem(at: assets[0].sourceURL)
        #expect(throws: SiteCollectorError.readFailed(path: "index.html")) {
            try SiteCollector.load(assets[0])
        }
    }

    @Test func functionsDirectoryRejected() throws {
        let root = tmp
        try! FileManager.default.createDirectory(at: root.appendingPathComponent("functions/api"), withIntermediateDirectories: true)
        try! Data("export default {}".utf8).write(to: root.appendingPathComponent("functions/api/hello.js"))
        try! Data("x".utf8).write(to: root.appendingPathComponent("index.html"))
        defer { try? FileManager.default.removeItem(at: root) }
        _ = makeRoot(root)
        #expect(throws: SiteCollectorError.functionsDirectory) { try SiteCollector.scan(urls: [root]) }
    }

    @Test func oversizedFileRejected() throws {
        let root = makeRoot()
        try! Data("x".utf8).write(to: root.appendingPathComponent("index.html"))
        try! Data(repeating: 0, count: SiteLimits.maxFileSize + 1).write(to: root.appendingPathComponent("big.bin"))
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(throws: SiteCollectorError.fileTooLarge(path: "big.bin", size: Int64(SiteLimits.maxFileSize + 1))) {
            try SiteCollector.scan(urls: [root])
        }
    }

    @Test func pathConflictRejected() throws {
        // 散文件拖入（无目录前缀）同名 → 路径冲突
        let rootA = makeRoot(), rootB = makeRoot()
        let a = rootA.appendingPathComponent("index.html")
        let b = rootB.appendingPathComponent("index.html")
        try! Data("x".utf8).write(to: a)
        try! Data("y".utf8).write(to: b)
        defer {
            try? FileManager.default.removeItem(at: rootA)
            try? FileManager.default.removeItem(at: rootB)
        }
        #expect(throws: SiteCollectorError.pathConflict(path: "index.html")) {
            try SiteCollector.scan(urls: [a, b])
        }
    }

    @Test func zipIsExtractedAndUnwrapped() throws {
        // 现场造 zip：site/index.html → 解压 → 唯一顶层目录下钻
        let root = makeRoot()
        let site = makeRoot(root.appendingPathComponent("site"))
        try! Data("<html>zip</html>".utf8).write(to: site.appendingPathComponent("index.html"))
        let zip = root.appendingPathComponent("test-\(UUID().uuidString).zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--keepParent", site.path, zip.path]
        try! process.run(); process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        defer { try? FileManager.default.removeItem(at: root) }  // 覆盖 site/ 与 zip

        let (files, tempRoots) = try SiteCollector.scan(urls: [zip])
        defer { for root in tempRoots { try? FileManager.default.removeItem(at: root) } }
        // --keepParent 后解压出 site/index.html；locateSiteRoot 下钻 site/
        #expect(files.map(\.relativePath) == ["index.html"])
    }

    @Test func tooManyFilesRejected() throws {
        let root = makeRoot()
        for i in 0..<(SiteLimits.maxFileCount + 1) {
            try! Data("x".utf8).write(to: root.appendingPathComponent("f\(i).txt"))
        }
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(throws: SiteCollectorError.tooManyFiles(count: SiteLimits.maxFileCount + 1)) {
            try SiteCollector.scan(urls: [root])
        }
    }

    @Test func pathTooLongRejected() throws {
        let root = makeRoot()
        // 单文件名受 FS 255 字节限制：用嵌套目录堆出 >512 的站内路径
        var dir = root
        for i in 0..<15 {
            dir = dir.appendingPathComponent(String(repeating: "d", count: 40) + "\(i)", isDirectory: true)
        }
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try! Data("x".utf8).write(to: dir.appendingPathComponent("f.txt"))
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(throws: SiteCollectorError.self) {
            try SiteCollector.scan(urls: [root])
        }
    }

    @Test func multipleDirectoriesKeepNamePrefixes() throws {
        let rootA = makeRoot(), rootB = makeRoot()
        let a = rootA.appendingPathComponent("a", isDirectory: true)
        let b = rootB.appendingPathComponent("b", isDirectory: true)
        try! FileManager.default.createDirectory(at: a, withIntermediateDirectories: true)
        try! FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)
        try! Data("x".utf8).write(to: a.appendingPathComponent("index.html"))
        try! Data("y".utf8).write(to: b.appendingPathComponent("index.html"))
        defer {
            try? FileManager.default.removeItem(at: rootA)
            try? FileManager.default.removeItem(at: rootB)
        }
        // 多根混拖：目录名做前缀消歧，同名文件不冲突
        let (files, _) = try SiteCollector.scan(urls: [a, b])
        #expect(files.map(\.relativePath).sorted() == ["a/index.html", "b/index.html"])
    }

    @Test func looseFilesUseFileNameAsRelativePath() throws {
        let root = makeRoot()
        let a = root.appendingPathComponent("logo.png")
        try! Data("png".utf8).write(to: a)
        defer { try? FileManager.default.removeItem(at: root) }
        let (files, tempRoots) = try SiteCollector.scan(urls: [a])
        #expect(tempRoots.isEmpty)
        #expect(files.map(\.relativePath) == ["logo.png"])
    }

    @Test func extCaseIsPreservedInHashKey() throws {
        // wrangler 公式用 path.extname 原样大小写；转小写会让大写扩展名 key 与服务端不一致
        let upper = SiteAsset(path: "IMG_0001.JPG", data: Data("x".utf8), contentType: "image/jpeg")
        let lower = SiteAsset(path: "IMG_0001.jpg", data: Data("x".utf8), contentType: "image/jpeg")
        #expect(upper.ext == "JPG")
        let want = Blake3.hexDigest32(
            Array(Data(Data("x".utf8).base64EncodedString().utf8) + Array("JPG".utf8))
        )
        #expect(upper.key == want)
        #expect(upper.key != lower.key)  // 大小写不同 = 不同 key（MIME 查找才做小写）
        #expect(lower.contentType == "image/jpeg")
    }

    @Test func collectThrowsWhenSourceFileVanished() throws {
        let root = makeRoot()
        let file = root.appendingPathComponent("index.html")
        try! Data("x".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: root) }
        let (files, _) = try SiteCollector.scan(urls: [root])
        // scan 之后文件消失（移动/iCloud 未下载等）→ 显式报错，不能静默传 0 字节
        try! FileManager.default.removeItem(at: file)
        #expect(throws: SiteCollectorError.readFailed(path: "index.html")) {
            try SiteCollector.collect(scanned: files)
        }
    }

    // MARK: key 公式对拍（python blake3 + base64 参考：blake3(base64(data) + ext) 前 32 hex）

    /// base64 3 字节分组/填充边界（0/1/2/3、767/768/769 = 1024 字节 chunk 边界两侧）、无扩展名、
    /// 大写扩展名、跨多 chunk 与并行阈值的大文件。数据 = (i % 251)。
    @Test(arguments: [
        (0, "html", "bc88d1b19523ba52d6a2959dd93cf9c8"),
        (1, "js", "c9c6f4407fa85017f5afcff61721b17e"),
        (2, "css", "bd84a0ee39659d5508a6a7284884597c"),
        (3, "png", "c9a584a34122bfd532ba63975aa8e68c"),
        (767, "bin", "03879eb30c3a4561ff80965fc5661af2"),
        (768, "", "0d277ce01398eef38deab62d7a6c9a6e"),
        (769, "JPG", "8f25a0d6f5b5967b4e213776fb239364"),
        (3072, "woff2", "1823fec5fbf8a86e8b621d44c2473471"),
        (3073, "map", "65d43fc0c48e3c5b0a86dec13176c061"),
        (600_000, "wasm", "9f3033e8a6168d976734235f77b2da08"),
    ])
    func keyMatchesReference(size: Int, ext: String, want: String) {
        let data = Data((0..<size).map { UInt8($0 % 251) })
        let path = ext.isEmpty ? "dir/file" : "dir/file.\(ext)"
        #expect(SiteAsset(path: path, data: data, contentType: "x").key == want)
    }

    // MARK: collect 并行语义（保序、首错、取消）

    /// n 个内容互异的文件（零填充名，扫描序 = 下标序）。
    private func makeNumberedSite(_ n: Int) -> URL {
        let root = makeRoot()
        for i in 0..<n {
            try! Data("file-\(i)-".utf8 + Data(repeating: UInt8(i % 256), count: i % 97))
                .write(to: root.appendingPathComponent(String(format: "f%04d.txt", i)))
        }
        return root
    }

    @Test func collectPreservesScanOrderAcrossBatches() throws {
        // 超过单批（256）的文件数：并行读取后结果仍与 scan 顺序逐一对应
        let root = makeNumberedSite(600)
        defer { try? FileManager.default.removeItem(at: root) }
        let (files, _) = try SiteCollector.scan(urls: [root])
        let assets = try SiteCollector.collect(scanned: files)
        #expect(assets.map(\.path) == files.map(\.relativePath))
        for (asset, file) in zip(assets, files) {
            #expect(try SiteCollector.load(asset).data == (try Data(contentsOf: file.sourceURL)))
        }
    }

    @Test func collectReportsEarliestFailureInScanOrder() throws {
        // 两个文件都读不到，且分属不同批：报扫描序靠前的那个（同串行语义），与线程完成先后无关
        let root = makeNumberedSite(400)
        defer { try? FileManager.default.removeItem(at: root) }
        let (files, _) = try SiteCollector.scan(urls: [root])
        try FileManager.default.removeItem(at: files[300].sourceURL)
        try FileManager.default.removeItem(at: files[12].sourceURL)
        #expect(throws: SiteCollectorError.readFailed(path: "f0012.txt")) {
            try SiteCollector.collect(scanned: files)
        }
    }

    @Test func collectThrowsWhenTaskCancelled() async throws {
        let root = makeNumberedSite(10)
        defer { try? FileManager.default.removeItem(at: root) }
        let (files, _) = try SiteCollector.scan(urls: [root])
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return try SiteCollector.collect(scanned: files)
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func scanThrowsWhenTaskCancelled() async throws {
        let root = makeNumberedSite(10)
        defer { try? FileManager.default.removeItem(at: root) }
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return try SiteCollector.scan(urls: [root]).files.count
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func scanThroughSymlinkedAncestorKeepsRelativePaths() throws {
        // 站点路径经过符号链接祖先（同 /var → /private/var）：枚举从真实根出发，相对路径不被切烂，来源可读
        let site = makeSite()
        let link = tmp
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: site.deletingLastPathComponent())
        defer {
            try? FileManager.default.removeItem(at: link)
            try? FileManager.default.removeItem(at: site)
        }
        let viaLink = link.appendingPathComponent(site.lastPathComponent, isDirectory: true)
        let (files, _) = try SiteCollector.scan(urls: [viaLink])
        #expect(files.map(\.relativePath) == ["css/style.css", "img/logo.png", "index.html"])
        let assets = try SiteCollector.collect(scanned: files)
        #expect(try assets.first { $0.path == "index.html" }.map(SiteCollector.load)?.data == Data("<html>hi</html>".utf8))
    }

    @Test func symlinkedDirectoryInsideSiteIsNotDuplicated() throws {
        // 站内指向子目录的符号链接走解析回退：目标是目录 → 跳过，不重复收集其内容
        let root = makeSite()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("alias"), withDestinationURL: root.appendingPathComponent("css")
        )
        let (files, _) = try SiteCollector.scan(urls: [root])
        #expect(files.map(\.relativePath) == ["css/style.css", "img/logo.png", "index.html"])
    }

    @Test func inSiteFileSymlinkDeploysUnderItsOwnName() throws {
        // alias.html -> real.html：wrangler 语义 = 两个独立 manifest 条目（链接名 + 原文件），
        // 不能因解析后路径与原文件撞车而误报 pathConflict 拒传整站
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("shared".utf8).write(to: root.appendingPathComponent("real.html"))
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("alias.html"),
            withDestinationURL: root.appendingPathComponent("real.html")
        )
        let (files, _) = try SiteCollector.scan(urls: [root])
        #expect(files.map(\.relativePath) == ["alias.html", "real.html"])
        let assets = try SiteCollector.collect(scanned: files)
        #expect(assets.map(\.path) == ["alias.html", "real.html"])
        #expect(try assets.allSatisfy { try SiteCollector.load($0).data == Data("shared".utf8) })
    }

    @Test func outOfSiteFileSymlinkKeepsEntryName() throws {
        // 链接指向站点树外：以链接名收录（内容来自目标），不得把目标绝对路径按字符数
        // 截断成垃圾相对路径（曾实测 outside.txt 被截成 de.txt 静默发布）
        let outer = makeRoot()
        defer { try? FileManager.default.removeItem(at: outer) }
        try Data("outside".utf8).write(to: outer.appendingPathComponent("outside-target.txt"))
        let site = outer.appendingPathComponent("site", isDirectory: true)
        try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
        try Data("index".utf8).write(to: site.appendingPathComponent("index.html"))
        try FileManager.default.createSymbolicLink(
            at: site.appendingPathComponent("alias.txt"),
            withDestinationURL: outer.appendingPathComponent("outside-target.txt")
        )
        let (files, _) = try SiteCollector.scan(urls: [site])
        #expect(files.map(\.relativePath) == ["alias.txt", "index.html"])
        let assets = try SiteCollector.collect(scanned: files)
        #expect(try assets.first { $0.path == "alias.txt" }.map(SiteCollector.load)?.data == Data("outside".utf8))
        #expect(assets.map(\.manifestKey).sorted() == ["/alias.txt", "/index.html"])
    }

    // MARK: FIFO 等非常规文件（review P3）：扫描阶段点名拒绝，不会走进 collect/load 的阻塞读

    private func makeFifo(_ path: URL) -> Bool {
        mkfifo(path.path, 0o644) == 0
    }

    @Test func scanRejectsNamedPipeInsideSiteInsteadOfBlocking() throws {
        // 拖入目录里夹着一个 FIFO：walk 只查 isDirectory/fileSize 时它被当成 0 字节文件收录，
        // collect 的 Data(contentsOf:) 会在 open 上永久阻塞（Task.cancel 打不断）。
        // 现在扫描阶段抛可读的 SiteCollectorError，上传根本不会开始。
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("ok".utf8).write(to: root.appendingPathComponent("index.html"))
        #expect(makeFifo(root.appendingPathComponent("data.fifo")))
        #expect(throws: SiteCollectorError.unsupportedFileType(path: "data.fifo")) {
            try SiteCollector.scan(urls: [root])
        }
    }

    @Test func scanRejectsDirectlyDroppedNamedPipe() throws {
        // 散文件拖入一个 FIFO：同样在扫描阶段拒绝，不等 collect 阶段挂死
        let dir = makeRoot()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pipe = dir.appendingPathComponent("lone.fifo")
        #expect(makeFifo(pipe))
        #expect(throws: SiteCollectorError.unsupportedFileType(path: "lone.fifo")) {
            try SiteCollector.scan(urls: [pipe])
        }
    }

    @Test func scanRejectsSymlinkToNamedPipe() throws {
        // 站内符号链接指向 FIFO：解析目标不是 regular file，同样在扫描阶段拒绝
        let outer = makeRoot()
        defer { try? FileManager.default.removeItem(at: outer) }
        let site = outer.appendingPathComponent("site", isDirectory: true)
        try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
        try Data("index".utf8).write(to: site.appendingPathComponent("index.html"))
        let pipe = outer.appendingPathComponent("target.fifo")
        #expect(makeFifo(pipe))
        try FileManager.default.createSymbolicLink(
            at: site.appendingPathComponent("alias.fifo"),
            withDestinationURL: pipe
        )
        #expect(throws: SiteCollectorError.unsupportedFileType(path: "alias.fifo")) {
            try SiteCollector.scan(urls: [site])
        }
    }

}