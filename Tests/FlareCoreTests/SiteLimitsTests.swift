import Testing
import Foundation
@testable import FlareCore

// MARK: - 80% 上限测试集（Phase 0 §5.4 实测限额 × 0.8；警告不拦截）

struct SiteLimitWarningTests {
    private func file(_ path: String, size: Int64) -> SiteCollector.ScannedFile {
        SiteCollector.ScannedFile(
            relativePath: path, size: size, sourceURL: URL(fileURLWithPath: "/tmp/\(path)")
        )
    }

    @Test func warnThresholdsAreEightyPercentOfHardLimits() {
        #expect(SiteLimits.warnFileSize == Int((Double(SiteLimits.maxFileSize) * 0.8).rounded(.down)))
        #expect(SiteLimits.warnFileCount == 16_000)
        #expect(SiteLimits.warnKeyLength == 409)
        #expect(SiteLimits.warnFileSize == 20 * 1024 * 1024)
    }

    @Test func fileCountWarnsAtEightyPercentNotBelow() {
        let justBelow = (0..<(SiteLimits.warnFileCount - 1)).map { file("f\($0).txt", size: 1) }
        #expect(SiteLimits.warnings(in: justBelow).isEmpty)

        let atWarn = justBelow + [file("edge.txt", size: 1)]
        #expect(atWarn.count == SiteLimits.warnFileCount)
        #expect(SiteLimits.warnings(in: atWarn) == [.fileCount(count: 16_000)])
    }

    @Test func fileSizeWarnsAtEightyPercentNotBelow() {
        let under = file("ok.bin", size: Int64(SiteLimits.warnFileSize - 1))
        #expect(SiteLimits.warnings(in: [under]).isEmpty)

        let at = file("big.bin", size: Int64(SiteLimits.warnFileSize))
        #expect(SiteLimits.warnings(in: [at]) == [
            .fileSize(path: "big.bin", size: Int64(SiteLimits.warnFileSize))
        ])
    }

    @Test func keyLengthWarnsAtEightyPercentNotBelow() {
        // manifest key = "/" + relPath；409 字符阈值 → relPath 408
        let underPath = String(repeating: "a", count: SiteLimits.warnKeyLength - 2)
        #expect(underPath.count + 1 == SiteLimits.warnKeyLength - 1)
        #expect(SiteLimits.warnings(in: [file(underPath, size: 1)]).isEmpty)

        let atPath = String(repeating: "b", count: SiteLimits.warnKeyLength - 1)
        #expect(atPath.count + 1 == SiteLimits.warnKeyLength)
        #expect(SiteLimits.warnings(in: [file(atPath, size: 1)]) == [.keyLength(path: atPath)])
    }

    @Test func eightyPercentDoesNotHitHardReject() {
        #expect(SiteLimits.warnFileCount < SiteLimits.maxFileCount)
        #expect(SiteLimits.warnFileSize < SiteLimits.maxFileSize)
        #expect(SiteLimits.warnKeyLength < SiteLimits.maxKeyLength)
        let atWarnCount = (0..<SiteLimits.warnFileCount).map { file("n\($0).txt", size: 1) }
        #expect(atWarnCount.count < SiteLimits.maxFileCount)
        #expect(!SiteLimits.warnings(in: atWarnCount).isEmpty)
    }

    @Test func warningMessagesMentionEightyPercent() {
        #expect(SiteLimitWarning.fileCount(count: 16_000).message.contains("80%"))
        #expect(SiteLimitWarning.fileSize(path: "a.bin", size: 1).message.contains("80%"))
        #expect(SiteLimitWarning.keyLength(path: "p").message.contains("80%"))
    }
}

struct SiteCollectorEightyPercentTests {
    private var tmp: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("flarebar-80-\(UUID().uuidString)")
    }

    @Test func scanAcceptsFileAtEightyPercentSizeAndWarns() throws {
        let root = tmp
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("ok".utf8).write(to: root.appendingPathComponent("index.html"))
        let big = root.appendingPathComponent("near-cap.bin")
        FileManager.default.createFile(atPath: big.path, contents: nil)
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: UInt64(SiteLimits.warnFileSize))
        try handle.close()

        let (files, temps) = try SiteCollector.scan(urls: [root])
        defer { for t in temps { try? FileManager.default.removeItem(at: t) } }
        #expect(files.contains { $0.relativePath == "near-cap.bin" && $0.size == Int64(SiteLimits.warnFileSize) })
        let warnings = SiteLimits.warnings(in: files)
        #expect(warnings.contains(.fileSize(path: "near-cap.bin", size: Int64(SiteLimits.warnFileSize))))
    }
}
