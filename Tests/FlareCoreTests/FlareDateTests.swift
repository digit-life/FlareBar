import Testing
import Foundation
@testable import FlareCore

/// FlareDate 快速路径与 ISO8601FormatStyle 语义对拍。
/// 快速路径与 FormatStyle 的差异不超过 1µs（FormatStyle 经 ICU 舍入，位级结果无法用
/// 简单算术复现，差 1–2 ULP；同一进程内所有日期都走同一解析器，一致性成立），
/// 远小于 UI 展示（相对时间/秒级）粒度。不符合固定形状的输入与原实现一样走
/// FormatStyle 兜底，成败同拍。
struct FlareDateTests {
    /// FormatStyle 参照实现（原 FlareJSON 双策略兜底的语义）。
    private func formatStyle(_ raw: String) -> Date? {
        if let date = try? Date(raw, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) {
            return date
        }
        return try? Date(raw, strategy: Date.ISO8601FormatStyle())
    }

    private func expectSame(_ raw: String, fast: Date, tolerance: Double = 1e-6) {
        if let expected = formatStyle(raw) {
            #expect(abs(fast.timeIntervalSinceReferenceDate - expected.timeIntervalSinceReferenceDate) <= tolerance, "mismatch for \(raw)")
        } else {
            Issue.record("FormatStyle should accept \(raw)")
        }
    }

    @Test func fixedShapeMatchesFormatStyle() throws {
        let samples = [
            "2026-10-01T08:23:32.492203Z", // Phase 0 实测形状
            "2026-10-01T08:23:32Z", // 无小数
            "1970-01-01T00:00:00Z", // epoch 起点
            "2001-01-01T00:00:00Z", // reference date
            "2024-02-29T12:00:00.5Z", // 闰日 + 1 位小数
            "2024-02-29T23:59:59.999999999Z", // 闰日 + 9 位小数（近进位）
            "2100-02-28T00:00:00Z", // 百年不闰
            "2000-02-29T00:00:00Z", // 四百年闰
            "1969-12-31T23:59:59.999Z", // reference 之前
            "2026-06-15T06:30:01.123456Z",
        ]
        for raw in samples {
            let fast = try FlareDate.parse(raw)
            expectSame(raw, fast: fast)
            #expect(FlareDate.parseFixed(Array(raw.utf8)) != nil, "fixed path should take \(raw)")
            // 确定性：同一输入重复解析结果逐位一致（相等比较依赖这一点）
            #expect(try FlareDate.parse(raw) == fast)
        }
    }

    @Test func sweepMatchesFormatStyle() {
        // 年/月/日/时组合抽样 + 全部小数位数，确定性伪随机对拍
        var state: UInt64 = 0x9E3779B97F4A7C15
        func next() -> UInt64 {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return state
        }
        var checked = 0
        for year in [1969, 1970, 1999, 2000, 2001, 2023, 2024, 2025, 2026, 2099, 2100] {
            for month in 1...12 {
                for day in [1, 15, 28] {
                    for hour in [0, 12, 23] {
                        for fractionDigits in 0...9 {
                            guard Int(next() % 16) == 0 else { continue } // 采样控制量级
                            let minute = Int(next() % 60)
                            let second = Int(next() % 60)
                            var fraction = ""
                            if fractionDigits > 0 {
                                fraction = "." + (0..<fractionDigits).map { _ in
                                    String(Int(next() % 10))
                                }.joined()
                            }
                            let raw = String(
                                format: "%04d-%02d-%02dT%02d:%02d:%02d%@Z",
                                year, month, day, hour, minute, second, fraction
                            )
                            guard let expected = formatStyle(raw) else {
                                #expect(throws: (any Error).self) { try FlareDate.parse(raw) }
                                continue
                            }
                            if let fast = try? FlareDate.parse(raw) {
                                #expect(abs(fast.timeIntervalSinceReferenceDate - expected.timeIntervalSinceReferenceDate) <= 1e-6, "mismatch for \(raw)")
                            } else {
                                Issue.record("fast path should accept \(raw)")
                            }
                            checked += 1
                        }
                    }
                }
            }
        }
        #expect(checked > 500)
    }

    @Test func fallbackShapesStayWithFormatStyle() throws {
        // offset 时区/非固定形状：快速路径不接，成败与 FormatStyle 一致
        let offset = "2026-10-01T08:23:32+08:00"
        #expect(FlareDate.parseFixed(Array(offset.utf8)) == nil)
        let fastOffset = try FlareDate.parse(offset)
        expectSame(offset, fast: fastOffset)
    }

    @Test func preGregorianDatesStayOnFallback() throws {
        // FormatStyle（ICU）在 1582-10-15 前按儒略历解释，快速路径是纯格里历——
        // 该区间一律不接（成败与数值都与原实现同拍，经回退路径逐位一致）
        let samples = [
            "1000-01-01T00:00:00Z",
            "1551-11-25T00:00:00.5Z", // 对拍中最大值偏差样本
            "1582-10-05T00:00:00Z", // 儒略历窗口起点
            "1582-10-14T23:59:59Z", // 切换前一天
        ]
        for raw in samples {
            #expect(FlareDate.parseFixed(Array(raw.utf8)) == nil, "fixed path should not take \(raw)")
            let fast = try FlareDate.parse(raw)
            #expect(try FlareDate.parse(raw) == fast)
            if let expected = formatStyle(raw) {
                #expect(fast == expected, "fallback must be bitwise identical for \(raw)")
            } else {
                Issue.record("FormatStyle should accept \(raw)")
            }
        }
    }

    @Test func lenientRolloverStaysOnFallback() throws {
        // FormatStyle 对越界字段是宽容滚入（2/30→3/02、24:00→次日 00:00、:60→进位），
        // 不是拒绝。快速路径不接这些输入，滚入语义经回退路径原样保留。
        let rollovers = [
            "2026-02-30T00:00:00Z",
            "2026-10-01T24:00:00Z",
            "2026-10-01T08:60:00Z",
            "2026-10-01T08:23:60Z",
        ]
        for raw in rollovers {
            #expect(FlareDate.parseFixed(Array(raw.utf8)) == nil, "fixed path should not take \(raw)")
            let fast = try FlareDate.parse(raw)
            expectSame(raw, fast: fast)
        }
    }

    @Test func invalidInputThrowsLikeFormatStyle() {
        let invalid = [
            "2026-13-01T00:00:00Z", // 月越界（FormatStyle 拒绝，非滚入）
            "not-a-date",
            "",
            "2026-10-01T08:23:32", // 缺 Z
            "2026-10-01 08:23:32Z", // 空格分隔
        ]
        for raw in invalid {
            #expect(formatStyle(raw) == nil, "FormatStyle should reject \(raw)")
            #expect(throws: (any Error).self) { try FlareDate.parse(raw) }
        }
    }
}
