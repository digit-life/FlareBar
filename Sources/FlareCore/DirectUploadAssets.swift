import Foundation

/// 直传三步协议的资产单元（Phase 0 §5.1）。
/// key 复刻 wrangler：`blake3(base64(file) + ext).hex().slice(0, 32)`，ext 不带点（Phase 0 §5.2）。
public struct SiteAsset: Sendable, Hashable {
    /// 站内相对路径（不含前导 /），如 "index.html"、"img/a.png"。
    public let path: String
    public let data: Data
    public let contentType: String
    /// blake3(base64 + ext) 前 32 hex 字符。构造时算一次：上传链路（查缺/去重/分桶/manifest）多次读取。
    public let key: String

    public init(path: String, data: Data, contentType: String) {
        self.path = path
        self.data = data
        self.contentType = contentType
        self.key = Self.hashKey(data: data, ext: Self.ext(of: path))
    }

    /// 一次分配恰好 base64 + ext 长度的缓冲（collect 多核并行时每个 worker 的瞬时内存只有一份 1.33×）。
    private static func hashKey(data: Data, ext: String) -> String {
        let alphabet: StaticString = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
        let suffix = Array(ext.utf8)
        let encodedCount = (data.count + 2) / 3 * 4
        let input = [UInt8](unsafeUninitializedCapacity: encodedCount + suffix.count) { out, initialized in
            data.withUnsafeBytes { raw in
                let src = raw.bindMemory(to: UInt8.self)
                let table = alphabet.utf8Start
                let n = src.count
                var i = 0, j = 0
                while i + 3 <= n {
                    let v = UInt32(src[i]) << 16 | UInt32(src[i + 1]) << 8 | UInt32(src[i + 2])
                    out[j] = table[Int(v >> 18)]
                    out[j + 1] = table[Int(v >> 12 & 63)]
                    out[j + 2] = table[Int(v >> 6 & 63)]
                    out[j + 3] = table[Int(v & 63)]
                    i += 3; j += 4
                }
                if i < n { // 1 或 2 字节尾组，'=' 填充
                    let b1 = i + 1 < n ? UInt32(src[i + 1]) : 0
                    let v = UInt32(src[i]) << 16 | b1 << 8
                    out[j] = table[Int(v >> 18)]
                    out[j + 1] = table[Int(v >> 12 & 63)]
                    out[j + 2] = i + 1 < n ? table[Int(v >> 6 & 63)] : UInt8(ascii: "=")
                    out[j + 3] = UInt8(ascii: "=")
                    j += 4
                }
            }
            for (k, byte) in suffix.enumerated() { out[encodedCount + k] = byte }
            initialized = encodedCount + suffix.count
        }
        return Blake3.hexDigest32(input)
    }

    /// 扩展名（无点，保留原大小写——wrangler 的 hash 公式用 path.extname 原样拼接，
    /// 转小写会让大写扩展名文件的 key 与服务端校验不一致，部署后线上 500）；无扩展名 = ""。
    public var ext: String { Self.ext(of: path) }

    private static func ext(of path: String) -> String {
        let name = (path as NSString).lastPathComponent
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return String(name[name.index(after: dot)...])
    }

    /// manifest 键必须带前导 "/"（Phase 0 §5.1）。
    public var manifestKey: String { "/" + path }
}

// MARK: - 硬限额（Phase 0 §5.4 实测）+ 80% 预检（Phase 2b：警告不拦截）

public enum SiteLimits {
    /// 单文件 25 MiB（26,214,400 B 实测成功，27 MB → HTTP 500）。
    public static let maxFileSize = 25 * 1024 * 1024
    /// manifest 条数上限 20,000（20001 实测拒绝）。
    public static let maxFileCount = 20_000
    /// asset key 长度上限（wrangler validateAssetKey）。
    public static let maxKeyLength = 512
    /// 松手前预检阈值：达 80% 警告，硬限制仍在 100%。
    public static let warnRatio = 0.8

    public static var warnFileSize: Int { Int((Double(maxFileSize) * warnRatio).rounded(.down)) }
    public static var warnFileCount: Int { Int((Double(maxFileCount) * warnRatio).rounded(.down)) }
    public static var warnKeyLength: Int { Int((Double(maxKeyLength) * warnRatio).rounded(.down)) }

    /// 扫描已通过硬限额后的 80% 预警。fileCount 至多一条；体积/路径按文件列出。
    public static func warnings(in files: [SiteCollector.ScannedFile]) -> [SiteLimitWarning] {
        var result: [SiteLimitWarning] = []
        if files.count >= warnFileCount {
            result.append(.fileCount(count: files.count))
        }
        for file in files {
            if file.size >= Int64(warnFileSize) {
                result.append(.fileSize(path: file.relativePath, size: file.size))
            }
            if file.relativePath.count + 1 >= warnKeyLength {
                result.append(.keyLength(path: file.relativePath))
            }
        }
        return result
    }
}

/// 达 80% 限额的松手前警告（不阻断上传；100% 仍走 `SiteCollectorError`）。
public enum SiteLimitWarning: Equatable, Sendable {
    case fileSize(path: String, size: Int64)
    case fileCount(count: Int)
    case keyLength(path: String)

    public var message: String {
        switch self {
        case .fileSize(let path, let size):
            let used = ByteCountFormatter.string(fromByteCount: size, countStyle: .memory)
            return String(
                localized: "Close to the per-file limit (80% of 25 MiB): \(path) (\(used))",
                bundle: .module
            )
        case .fileCount(let count):
            return String(
                localized: "Close to the file-count limit (80% of 20,000): \(count) files now",
                bundle: .module
            )
        case .keyLength(let path):
            return String(
                localized: "Close to the path-length limit (80% of 512): \(path) (\(path.count + 1) characters)",
                bundle: .module
            )
        }
    }
}

public enum SiteCollectorError: Error, Equatable, Sendable {
    /// 站点根带 functions/ —— 直传不编译 Functions（Phase 0 §5.4），只能走 wrangler 兜底（Phase 2b+）。
    case functionsDirectory
    case fileTooLarge(path: String, size: Int64)
    case tooManyFiles(count: Int)
    case pathTooLong(path: String)
    case pathConflict(path: String)
    case zipFailed(String)
    case readFailed(path: String)
    /// 哈希之后、上传之前文件内容变了：不能带着旧 key 上传（服务端惰性校验 key，线上会 500）。
    case changedDuringUpload(path: String)
    case emptySite
    /// FIFO / socket / 设备等非常规文件：collect / load 的 Data(contentsOf:) 读它们会永久阻塞
    /// （FIFO 在有写端打开前 open 挂死，Task.cancel 打不断），扫描阶段点名拒绝。
    case unsupportedFileType(path: String)
}

// MARK: - 上传分桶（wrangler 常量：40 MiB 载荷 / 2000 文件每桶，Phase 0 §5.4）

enum AssetBucketing {
    static let maxBucketPayloadBytes = 40 * 1024 * 1024
    static let maxFilesPerBucket = 2_000
    static let concurrency = 3

    /// 顺序切桶：塞满载荷或文件数即封桶；单文件超载荷独占一桶（25MiB 预检后不会真发生，防御性保序）。
    static func buckets(
        _ assets: [SiteCollector.HashedFile],
        maxPayloadBytes: Int = maxBucketPayloadBytes,
        maxFiles: Int = maxFilesPerBucket
    ) -> [[SiteCollector.HashedFile]] {
        var result: [[SiteCollector.HashedFile]] = []
        var current: [SiteCollector.HashedFile] = []
        var currentBytes = 0
        for asset in assets {
            if !current.isEmpty,
               currentBytes + Int(asset.size) > maxPayloadBytes || current.count >= maxFiles {
                result.append(current)
                current = []
                currentBytes = 0
            }
            current.append(asset)
            currentBytes += Int(asset.size)
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}

// MARK: - MIME 猜测（wrangler 走 mime-db；这里覆盖静态站常见类型，兜底 octet-stream）

extension SiteAsset {
    public static func contentType(forPath path: String) -> String {
        let ext = {
            let name = (path as NSString).lastPathComponent
            guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
            return String(name[name.index(after: dot)...]).lowercased()
        }()
        return Self.mimeTable[ext] ?? "application/octet-stream"
    }

    static let mimeTable: [String: String] = [
        "html": "text/html", "htm": "text/html",
        "css": "text/css", "js": "text/javascript", "mjs": "text/javascript",
        "json": "application/json", "map": "application/json",
        "txt": "text/plain", "xml": "text/xml", "md": "text/markdown",
        "csv": "text/csv",
        "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg",
        "gif": "image/gif", "webp": "image/webp", "avif": "image/avif",
        "svg": "image/svg+xml", "ico": "image/x-icon", "bmp": "image/bmp",
        "woff": "font/woff", "woff2": "font/woff2", "ttf": "font/ttf", "otf": "font/otf", "eot": "application/vnd.ms-fontobject",
        "mp3": "audio/mpeg", "wav": "audio/wav", "ogg": "audio/ogg", "flac": "audio/flac",
        "mp4": "video/mp4", "webm": "video/webm", "mov": "video/quicktime",
        "pdf": "application/pdf", "zip": "application/zip", "wasm": "application/wasm",
        "webmanifest": "application/manifest+json",
    ]
}

// MARK: - 收集器：拖入 URL → 资产清单

public enum SiteCollector {
    public struct ScannedFile: Sendable, Hashable {
        public let relativePath: String
        public let size: Int64
        /// 实际读取来源（zip 已解压到临时目录后的路径）。
        public let sourceURL: URL
    }

    /// 哈希之后只留元数据：内容不驻留内存，上传时由 `load` 按桶读回。
    /// 属性名与 `SiteAsset` 对齐（`path` / `key` / `contentType` / `manifestKey`），查缺、去重、分桶、manifest 都只用这些。
    public struct HashedFile: Sendable, Hashable {
        /// 站内相对路径（不含前导 /）。
        public let path: String
        /// blake3(base64 + ext) 前 32 hex 字符（`SiteAsset.key` 同一公式）。
        public let key: String
        /// 哈希时实际读到的字节数（分桶与进度按它计）。
        public let size: Int64
        public let contentType: String
        /// 读取来源（zip 已解压到临时目录后的路径）。
        public let sourceURL: URL

        public init(path: String, key: String, size: Int64, contentType: String, sourceURL: URL) {
            self.path = path
            self.key = key
            self.size = size
            self.contentType = contentType
            self.sourceURL = sourceURL
        }

        /// manifest 键必须带前导 "/"（Phase 0 §5.1）。
        public var manifestKey: String { "/" + path }
    }

    /// 上传前把一个文件读回内存，并复核 key：哈希之后被改写的文件抛 `changedDuringUpload`。
    /// 读不到（被移动 / 删除）抛 `readFailed`，与哈希阶段一致。
    public static func load(_ file: HashedFile) throws -> SiteAsset {
        guard let data = try? Data(contentsOf: file.sourceURL) else {
            throw SiteCollectorError.readFailed(path: file.path)
        }
        let asset = SiteAsset(path: file.path, data: data, contentType: file.contentType)
        guard asset.key == file.key else {
            throw SiteCollectorError.changedDuringUpload(path: file.path)
        }
        return asset
    }

    /// 轻量扫描（不读文件内容）：拖放后、配置 sheet 展示用。
    /// 校验硬限额与 functions/ 目录；zip 现场解压到临时目录后按目录处理。
    /// 返回 (files, 解压产生的临时目录——调用方负责上传结束后清理)。
    public static func scan(urls: [URL]) throws -> (files: [ScannedFile], tempRoots: [URL]) {
        var roots: [(url: URL, namePrefix: String)] = []
        var tempRoots: [URL] = []
        for url in urls {
            if isZip(url) {
                let extracted: URL
                do {
                    extracted = try unzip(url)
                } catch {
                    // 多个 zip 混拖时，前面已解压成功的目录也要清（取消 / 解压失败都走这里）
                    for done in tempRoots { try? FileManager.default.removeItem(at: done) }
                    throw error
                }
                tempRoots.append(extracted)
                let root = Self.locateSiteRoot(in: extracted)
                roots.append((root, root.lastPathComponent + "/"))
            } else if isDirectory(url) {
                roots.append((url, url.lastPathComponent + "/"))
            } else {
                roots.append((url, ""))
            }
        }
        // 单目录拖入 = 该目录就是站点根（wrangler 语义，manifest 相对它）；
        // 多根（多目录/散文件混拖）才用名字前缀消歧。单目录加前缀会让 functions/ 检测失效。
        if roots.count == 1, let only = roots.first, isDirectory(only.url) || only.namePrefix.hasSuffix("/") {
            roots = [(only.url, "")]
        }

        var entries: [(String, Int64, URL)] = []
        // 解压已发生：后续任何抛错（walk/校验）都必须清掉临时目录，否则每次泄漏一个 flarebar-<uuid>
        do {
            for (root, prefix) in roots {
                if isDirectory(root) {
                    entries.append(contentsOf: try walk(root: root, namePrefix: prefix))
                } else {
                    // 散文件拖入：rel = 文件名（不走 enumerator——对文件路径枚举产出空）。
                    // FIFO / socket / 设备在这里点名拒绝：拖入项本身不可读，收集到 collect 阶段只会挂死。
                    // 符号链接按解析目标判断（沿用 Data(contentsOf:) 跟随链接的语义）；解析不到也拒绝。
                    let values = try root.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey])
                    let readTarget = values.isSymbolicLink == true ? root.resolvingSymlinksInPath() : root
                    let type = try? readTarget.resourceValues(forKeys: [.isRegularFileKey])
                    guard type?.isRegularFile == true else {
                        throw SiteCollectorError.unsupportedFileType(path: prefix + root.lastPathComponent)
                    }
                    entries.append((prefix + root.lastPathComponent, Int64(values.fileSize ?? 0), root))
                }
            }
        } catch {
            for extracted in tempRoots { try? FileManager.default.removeItem(at: extracted) }
            throw error
        }

        var seen = Set<String>()
        var files: [ScannedFile] = []
        for (relPath, size, sourceURL) in entries {
            guard relPath != "functions" && !relPath.hasPrefix("functions/") else {
                throw SiteCollectorError.functionsDirectory
            }
            guard size <= Int64(SiteLimits.maxFileSize) else {
                throw SiteCollectorError.fileTooLarge(path: relPath, size: size)
            }
            // manifest key = "/" + relPath，长度即 key 长度上限（wrangler validateAssetKey）
            guard relPath.count + 1 <= SiteLimits.maxKeyLength else {
                throw SiteCollectorError.pathTooLong(path: relPath)
            }
            guard seen.insert(relPath).inserted else {
                throw SiteCollectorError.pathConflict(path: relPath)
            }
            files.append(ScannedFile(relativePath: relPath, size: size, sourceURL: sourceURL))
        }
        guard !files.isEmpty else {
            for extracted in tempRoots { try? FileManager.default.removeItem(at: extracted) }
            throw SiteCollectorError.emptySite
        }
        guard files.count <= SiteLimits.maxFileCount else {
            for extracted in tempRoots { try? FileManager.default.removeItem(at: extracted) }
            throw SiteCollectorError.tooManyFiles(count: files.count)
        }
        return (files.sorted { $0.relativePath < $1.relativePath }, tempRoots)
    }

    /// 全量读取 + 哈希（上传前调用；scan 已定位每个文件的真实来源）。**只留元数据**：每个文件读入、算 key、随即释放，
    /// 内容不驻留内存（整站常驻曾让大站点占用等量内存）；上传时由 `load` 按桶读回。
    /// 读文件失败显式抛错——静默变 0 字节文件会部署出内容错误还显示成功。
    /// 读盘 + BLAKE3 按批多核并行；批间检查取消（worker 线程不在 Task 上下文里），结果保序，
    /// 出错时抛路径序最靠前的那个，与串行语义一致。每批至多 256 个文件且总字节 ≤ 256 MiB（单个超额文件独占一批），
    /// 限住取消等待与批内瞬时内存。
    public static func collect(scanned: [ScannedFile]) throws -> [HashedFile] {
        let batchFiles = 256
        let batchBytes: Int64 = 256 * 1024 * 1024
        var assets: [HashedFile] = []
        assets.reserveCapacity(scanned.count)
        var start = 0
        while start < scanned.count {
            try Task.checkCancellation()
            var end = start + 1
            var bytes = scanned[start].size
            while end < scanned.count, end - start < batchFiles, bytes + scanned[end].size <= batchBytes {
                bytes += scanned[end].size
                end += 1
            }
            let batch = scanned[start..<end]
            var results = [Result<HashedFile, SiteCollectorError>?](repeating: nil, count: batch.count)
            results.withUnsafeMutableBufferPointer { out in
                let out = UncheckedSendableBuffer(out)
                DispatchQueue.concurrentPerform(iterations: batch.count) { i in
                    let file = batch[batch.startIndex + i]
                    guard let data = try? Data(contentsOf: file.sourceURL) else {
                        out.buffer[i] = .failure(.readFailed(path: file.relativePath))
                        return
                    }
                    let asset = SiteAsset(
                        path: file.relativePath, data: data,
                        contentType: SiteAsset.contentType(forPath: file.relativePath)
                    )
                    out.buffer[i] = .success(HashedFile(
                        path: asset.path, key: asset.key, size: Int64(data.count),
                        contentType: asset.contentType, sourceURL: file.sourceURL
                    ))
                }
            }
            for result in results {
                assets.append(try result!.get())
            }
            start += batch.count
        }
        return assets
    }

    /// concurrentPerform 各迭代只写自己的下标，互不重叠。
    private struct UncheckedSendableBuffer<Element>: @unchecked Sendable {
        let buffer: UnsafeMutableBufferPointer<Element>
        init(_ buffer: UnsafeMutableBufferPointer<Element>) { self.buffer = buffer }
    }

    // MARK: 内部

    private static func isZip(_ url: URL) -> Bool { url.pathExtension.lowercased() == "zip" && !isDirectory(url) }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }

    /// zip → 临时目录（ditto -x -k，macOS 自带，保持符号链接与权限）。
    static func unzip(_ zip: URL) throws -> URL {
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("flarebar-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", zip.path, dest.path]
        let stderr = Pipe()
        process.standardError = stderr
        do {
            try process.run()
        } catch {
            try? FileManager.default.removeItem(at: dest)
            throw SiteCollectorError.zipFailed(
                String(localized: "Could not start the unzip process: \(String(describing: error))", bundle: .module)
            )
        }
        // 轮询而不是 waitUntilExit()：扫描被取代 / 取消时终止解压并清掉半成品目录
        while process.isRunning {
            if Task.isCancelled {
                process.terminate()
                process.waitUntilExit()
                try? FileManager.default.removeItem(at: dest)
                throw CancellationError()
            }
            usleep(20_000)
        }
        guard process.terminationStatus == 0 else {
            let message = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "exit \(process.terminationStatus)"
            try? FileManager.default.removeItem(at: dest)   // 解压失败不留半成品（原先会泄漏一个 flarebar-<uuid>）
            throw SiteCollectorError.zipFailed(message.isEmpty ? "exit \(process.terminationStatus)" : message)
        }
        return dest
    }

    /// zip 解压后如果只有一个顶层目录（常见「site-main/」包裹），下钻为站点根。
    static func locateSiteRoot(in dir: URL) -> URL {
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.isDirectoryKey]
        )) ?? []
        let visible = contents.filter { $0.lastPathComponent != ".DS_Store" }
        if visible.count == 1, isDirectory(visible[0]) { return visible[0] }
        return dir
    }

    /// 递归收集相对路径 + 字节数。跳过 .git/、.DS_Store（其余含点文件照传，.nojekyll 等有语义）。
    /// 普通条目直接用枚举器预取的属性、按枚举根前缀裁剪相对路径（逐项 realpath + 重新取属性曾是扫描主耗时）；
    /// 符号链接或前缀不符的条目回退旧语义。
    private static func walk(root: URL, namePrefix: String) throws -> [(String, Int64, URL)] {
        var result: [(String, Int64, URL)] = []
        // 枚举从 realpath(3) 规范根出发（保留 /private 前缀，与枚举器产出一致），快路径前缀才能命中
        let realRoot = root.withUnsafeFileSystemRepresentation { fsPath in
            fsPath.flatMap { realpath($0, nil) }.map { resolved in
                defer { free(resolved) }
                return URL(fileURLWithFileSystemRepresentation: resolved, isDirectory: true, relativeTo: nil)
            }
        } ?? root
        let enumPrefix = realRoot.path.hasSuffix("/") ? realRoot.path : realRoot.path + "/"
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey, .isRegularFileKey]
        let enumerator = FileManager.default.enumerator(
            at: realRoot, includingPropertiesForKeys: Array(keys)
        )!
        while let item = enumerator.nextObject() {
            try Task.checkCancellation()   // 扫描在后台任务里跑：被新拖入 / 换项目取代时尽快停
            let item = item as! URL
            let path = item.path
            let values = try item.resourceValues(forKeys: keys)
            if values.isSymbolicLink != true, path.hasPrefix(enumPrefix) {
                let name = item.lastPathComponent
                if name == ".DS_Store" { continue }
                if name == ".git" { enumerator.skipDescendants(); continue }
                if values.isDirectory == true { continue }
                // FIFO / socket / 设备在扫描阶段点名拒绝（可读的 SiteCollectorError）：
                // 收录进清单后 collect/load 的 Data(contentsOf:) 会永久阻塞，Task.cancel 打不断
                guard values.isRegularFile == true else {
                    throw SiteCollectorError.unsupportedFileType(path: namePrefix + String(path.dropFirst(enumPrefix.count)))
                }
                result.append((namePrefix + String(path.dropFirst(enumPrefix.count)), Int64(values.fileSize ?? 0), item))
                continue
            }
            // 相对路径取枚举产出（链接自己的名字）：解析后的路径可能指向站外，
            // 按字符数裁剪会得到目标绝对路径的随机后缀（静默发布到垃圾路径），
            // 指向站内时又会与目标文件本身撞车误报 pathConflict。解析 URL 只用于判目录与读内容。
            let url = item.resolvingSymlinksInPath()
            let name = item.lastPathComponent
            if name == ".DS_Store" { continue }
            if name == ".git" { enumerator.skipDescendants(); continue }
            let resolved = try url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .isRegularFileKey])
            if resolved.isDirectory == true { continue }
            // 前缀失配实际不可达（枚举器产出必带 enumPrefix），防御分支按条目名收录，
            // 不再对解析路径做字符数截断
            let rel = path.hasPrefix(enumPrefix)
                ? namePrefix + String(path.dropFirst(enumPrefix.count))
                : namePrefix + name
            // 链接指向 FIFO / socket / 设备同样拒绝：读解析目标会永久阻塞
            guard resolved.isRegularFile == true else {
                throw SiteCollectorError.unsupportedFileType(path: rel)
            }
            result.append((rel, Int64(resolved.fileSize ?? 0), url))
        }
        return result
    }
}
