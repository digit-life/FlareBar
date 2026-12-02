import Foundation

/// Cloudflare API 时间戳解析。实测形状 "2026-10-01T08:23:32.492203Z"，个别字段不带小数。
/// 固定形状走手工解析（之前逐日期建 `ISO8601FormatStyle` 是 JSON 解码的主耗时之一，
/// 一轮全量 projects 解码要过上千个日期）；其余形态（offset 时区、小写分隔符、
/// 1582 年及更早——FormatStyle 按 ICU 儒略历解释，快速路径只在格里历区间接）回退
/// FormatStyle，语义与原实现一致。
enum FlareDate {
    static func parse(_ raw: String) throws -> Date {
        // 原生字符串（JSON 解码产物）零分配取 utf8；异构/共享串罕见路径才落 Array
        let date = raw.utf8.withContiguousStorageIfAvailable { parseFixed($0) }
            ?? parseFixed(Array(raw.utf8))
        if let date { return date }
        return try fallback(raw)
    }

    private static func fallback(_ raw: String) throws -> Date {
        if let date = try? Date(raw, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) {
            return date
        }
        return try Date(raw, strategy: Date.ISO8601FormatStyle())
    }

    /// "YYYY-MM-DDTHH:MM:SS[.f{1,9}]Z"（year ≥ 1583，格里历）→ Date。
    /// 不符合固定形状/取值范围（含 2 月 30 日、秒 60、小数超 9 位、1582 及更早）
    /// 一律返回 nil 交回退路径，不猜语义。接受集内与 FormatStyle 的差 ≤ 1µs
    /// （ICU 内部舍入无法复现，差 1–2 ULP；进程内同一解析器保证相等比较一致）。
    static func parseFixed(_ bytes: [UInt8]) -> Date? {
        bytes.withUnsafeBufferPointer { parseFixed($0) }
    }

    private static func parseFixed(_ bytes: UnsafeBufferPointer<UInt8>) -> Date? {
        guard let base = bytes.baseAddress else { return nil }
        let count = bytes.count
        guard count >= 20, count <= 30 else { return nil }
        let hasFraction = count > 20
        // 主体 19 字符 + 'Z'；带小数时 19 + '.' + n(1-9) + 'Z'
        if hasFraction {
            let fractionDigits = count - 21
            guard fractionDigits >= 1, fractionDigits <= 9, base[19] == .init(ascii: ".") else { return nil }
        }
        guard base[count - 1] == .init(ascii: "Z"),
              base[4] == .init(ascii: "-"), base[7] == .init(ascii: "-"),
              base[10] == .init(ascii: "T"),
              base[13] == .init(ascii: ":"), base[16] == .init(ascii: ":"),
              digit(base[0]), digit(base[1]), digit(base[2]), digit(base[3]),
              digit(base[5]), digit(base[6]),
              digit(base[8]), digit(base[9]),
              digit(base[11]), digit(base[12]),
              digit(base[14]), digit(base[15]),
              digit(base[17]), digit(base[18])
        else { return nil }
        if hasFraction {
            for index in 20 ..< count - 1 where !digit(base[index]) { return nil }
        }

        let year = number(base, 0, 4)
        let month = number(base, 5, 7)
        let day = number(base, 8, 10)
        let hour = number(base, 11, 13)
        let minute = number(base, 14, 16)
        let second = number(base, 17, 19)
        // 1582-10-15 起格里历才与 FormatStyle（ICU）同历法；更早走回退保持逐位同拍
        guard year >= 1583,
              month >= 1, month <= 12, day >= 1, day <= daysInMonth(year: year, month: month),
              hour <= 23, minute <= 59, second <= 59
        else { return nil }

        let days = daysFromCivil(year: year, month: month, day: day)
        // 与 FormatStyle 同以 reference date（2001-01-01Z）为原点构造
        let whole = Double(days * 86_400 + hour * 3_600 + minute * 60 + second - 978_307_200)
        guard hasFraction else { return Date(timeIntervalSinceReferenceDate: whole) }
        var fraction = 0
        for index in 20 ..< count - 1 { fraction = fraction * 10 + numeric(base[index]) }
        let scaled = whole + Double(fraction) / pow(10, Double(count - 21))
        return Date(timeIntervalSinceReferenceDate: scaled)
    }

    private static func digit(_ byte: UInt8) -> Bool {
        byte >= .init(ascii: "0") && byte <= .init(ascii: "9")
    }

    private static func numeric(_ byte: UInt8) -> Int {
        Int(byte - .init(ascii: "0"))
    }

    /// bytes[start..<end] 的十进制值（定长 2–4 位，调用点已保证均为数字）。
    private static func number(_ bytes: UnsafePointer<UInt8>, _ start: Int, _ end: Int) -> Int {
        var value = 0
        for index in start ..< end { value = value * 10 + numeric(bytes[index]) }
        return value
    }

    /// 公历该月天数（闰年规则：4 年一闰、百年不闰、四百年闰）。
    private static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        default:
            let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
            return leap ? 29 : 28
        }
    }

    /// Howard Hinnant days_from_civil：公历日期 → 自 1970-01-01 的天数。
    private static func daysFromCivil(year: Int, month: Int, day: Int) -> Int {
        let y = year - (month <= 2 ? 1 : 0)
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }
}
