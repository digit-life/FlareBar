import Foundation

/// 直传执行事件。collect / 分桶上传 / 提交都从 `DirectUploadRun` 发出；
/// `UploadStore` 只把事件折成 phase / progress。
/// `events` 为 async：调用方 `await` 到 MainActor 应用后，`.submitting` 才会进入 `createDeployment`。
public enum UploadEvent: Sendable, Equatable {
    case collecting
    case progress(UploadProgress)
    case submitting
}

/// 直传目标（OAuth + 项目 + 分支）。不含扫描产物与临时目录。
public struct UploadTarget: Sendable, Equatable {
    public var token: String
    public var accountID: String
    public var projectName: String
    public var branch: String
    public var commitMessage: String

    public init(
        token: String, accountID: String, projectName: String,
        branch: String, commitMessage: String
    ) {
        self.token = token
        self.accountID = accountID
        self.projectName = projectName
        self.branch = branch
        self.commitMessage = commitMessage
    }
}

/// 直传执行 module：collect（detached + 取消传播）→ 分桶并发上传 → 三步协议。
/// 持有 `DirectUploadAPI` seam（产品 Cloudflare adapter / 测试 stub）。
public struct DirectUploadRun: Sendable {
    /// 桶上传的重试节奏。对齐 wrangler：最多 5 次尝试，失败后退避 1s / 2s / 4s / 8s。
    public struct Retry: Sendable {
        public var maxAttempts: Int
        public var sleep: @Sendable (Duration) async throws -> Void

        public init(
            maxAttempts: Int = 5,
            sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
        ) {
            self.maxAttempts = maxAttempts
            self.sleep = sleep
        }

        /// 第 `failures` 次失败（从 1 数）之后的等待。
        static func backoff(afterFailure failures: Int) -> Duration {
            .seconds(1 << max(0, failures - 1))
        }
    }

    enum RetryDecision: Equatable {
        case giveUp
        case retry
        case refreshTokenThenRetry
    }

    /// 桶上传失败的分类（纯函数）。桶按 hash 幂等，整桶重传是安全的。
    static func retryDecision(for error: any Error) -> RetryDecision {
        // CancellationError 与其它非 Cloudflare 错误：不重试
        guard let cloudflare = error as? CloudflareError else { return .giveUp }
        switch cloudflare {
        case .tokenInvalid:
            // 这个端点的 Bearer 是上传 JWT，不是用户的 API token：401 = JWT 过期
            return .refreshTokenThenRetry
        case .api(_, _, let code) where code == 8_000_013:
            // wrangler ApiErrorCodes.UNAUTHORIZED
            return .refreshTokenThenRetry
        case .offline, .rateLimited:
            return .retry
        case .api(let status, _, _):
            // 5xx：服务端瞬时故障。200：uploadAssets 自己抛的「部分成功」
            return status >= 500 || status == 200 ? .retry : .giveUp
        case .permissionDenied, .opaque:
            return .giveUp
        }
    }

    private let api: any DirectUploadAPI
    private let retry: Retry

    public init(api: any DirectUploadAPI, retry: Retry = Retry()) {
        self.api = api
        self.retry = retry
    }

    public func run(
        files: [SiteCollector.ScannedFile],
        target: UploadTarget,
        events: @escaping @Sendable (UploadEvent) async -> Void
    ) async throws -> Deployment {
        await events(.collecting)
        let assets = try await Self.collect(files)
        try Task.checkCancellation()
        return try await upload(assets: assets, target: target, events: events)
    }

    /// 读盘 + BLAKE3 在 utility 线程；取消传到 `SiteCollector.collect` 的批间检查。
    private static func collect(_ files: [SiteCollector.ScannedFile]) async throws -> [SiteCollector.HashedFile] {
        let inner = Task.detached(priority: .utility) {
            try SiteCollector.collect(scanned: files)
        }
        return try await withTaskCancellationHandler {
            try await inner.value
        } onCancel: {
            inner.cancel()
        }
    }

    /// JWT → check-missing → 分桶并发上传（3 路）→ upsert-hashes → 提交 manifest。
    private func upload(
        assets: [SiteCollector.HashedFile],
        target: UploadTarget,
        events: @escaping @Sendable (UploadEvent) async -> Void
    ) async throws -> Deployment {
        let jwt = try await api.uploadToken(
            token: target.token, accountID: target.accountID, projectName: target.projectName
        )
        let jwtBox = UploadJWT(jwt)

        // 同内容文件（同 key）只传一份——重复条目既浪费带宽，同桶重复 key 还可能被服务端拒。
        // 进度基数按去重后的集合计：重复副本不传也不计入，否则进度到不了满格。
        let hashes = assets.map(\.key)
        let missing = Set(try await api.checkMissingAssets(jwt: jwt, hashes: hashes))
        var seenKeys = Set<String>()
        let unique = assets.filter { seenKeys.insert($0.key).inserted }
        let toUpload = unique.filter { missing.contains($0.key) }

        let counter = ProgressBox(
            uploadedBytes: unique.filter { !missing.contains($0.key) }.reduce(0) { $0 + $1.size },
            totalBytes: unique.reduce(0) { $0 + $1.size }
        )
        let buckets = AssetBucketing.buckets(toUpload)
        await counter.completeBuckets(count: buckets.count) { await events(.progress($0)) }

        let lanes = (0..<min(AssetBucketing.concurrency, buckets.count)).map { lane in
            stride(from: lane, to: buckets.count, by: AssetBucketing.concurrency).map { buckets[$0] }
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for lane in lanes where !lane.isEmpty {
                group.addTask {
                    for bucket in lane {
                        try Task.checkCancellation()
                        try await self.uploadBucket(bucket, jwt: jwtBox, target: target)
                        await counter.complete(
                            bucketBytes: bucket.reduce(0) { $0 + $1.size },
                            emit: { await events(.progress($0)) }
                        )
                    }
                }
            }
            try await group.waitForAll()
        }

        // upsert-hashes：失败仅警告不阻塞（Phase 0 §5.1）。
        // try? 会吞掉 CancellationError，取消期间不得继续提交 deployment。
        try? await api.upsertHashes(jwt: jwtBox.current, hashes: unique.map(\.key))
        try Task.checkCancellation()

        await events(.submitting)
        let manifest = Dictionary(uniqueKeysWithValues: assets.map { ($0.manifestKey, $0.key) })
        return try await api.createDeployment(
            token: target.token, accountID: target.accountID, projectName: target.projectName,
            manifest: manifest, branch: target.branch, commitMessage: target.commitMessage
        )
    }

    /// 单桶上传 + 重试。瞬时失败按 `retry` 退避；JWT 过期每个桶至多换一次（换了还是 401 就不是过期问题），
    /// 换 JWT 不计入失败次数、也不退避（与 wrangler 一致）。取消随时生效（sleep 与 checkCancellation）。
    private func uploadBucket(_ bucket: [SiteCollector.HashedFile], jwt: UploadJWT, target: UploadTarget) async throws {
        var failures = 0
        var refreshed = false
        while true {
            try Task.checkCancellation()
            do {
                // 每次尝试现读现传：这个桶的字节只在本次请求期间驻留内存；重试会重新读盘并复核 key
                let assets = try bucket.map(SiteCollector.load)
                _ = try await api.uploadAssets(jwt: jwt.current, assets: assets)
                return
            } catch {
                switch Self.retryDecision(for: error) {
                case .giveUp:
                    throw error
                case .refreshTokenThenRetry:
                    guard !refreshed else { throw error }
                    refreshed = true
                    jwt.replace(with: try await api.uploadToken(
                        token: target.token, accountID: target.accountID, projectName: target.projectName
                    ))
                case .retry:
                    failures += 1
                    guard failures < retry.maxAttempts else { throw error }
                    try await retry.sleep(Retry.backoff(afterFailure: failures))
                }
            }
        }
    }
}

/// 并发 lane 共享的上传 JWT：任一 lane 发现过期后换新，其余 lane 的下一次尝试即用新值。
final class UploadJWT: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String

    init(_ value: String) {
        self.value = value
    }

    var current: String { lock.withLock { value } }

    func replace(with fresh: String) {
        lock.withLock { value = fresh }
    }
}

/// 桶完成计数的锁保护盒（task group 并发子任务共享）。
final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var uploadedBytes: Int64
    private let totalBytes: Int64
    private var completedBuckets = 0
    private var totalBuckets = 0

    init(uploadedBytes: Int64, totalBytes: Int64) {
        self.uploadedBytes = uploadedBytes
        self.totalBytes = totalBytes
    }

    /// check-missing 之后才知道桶总数：先结算基数快照。
    func completeBuckets(count: Int, emit: (UploadProgress) async -> Void) async {
        let snapshot = lock.withLock {
            totalBuckets = count
            return self.snapshot()
        }
        await emit(snapshot)
    }

    func complete(bucketBytes: Int64, emit: (UploadProgress) async -> Void) async {
        let snapshot = lock.withLock {
            uploadedBytes += bucketBytes
            completedBuckets += 1
            return self.snapshot()
        }
        await emit(snapshot)
    }

    /// 调用方持锁。
    private func snapshot() -> UploadProgress {
        UploadProgress(
            uploadedBytes: uploadedBytes, totalBytes: totalBytes,
            completedBuckets: completedBuckets, totalBuckets: totalBuckets
        )
    }
}
