import Foundation

/// 行事曆上的一天，序列化為 `YYYY-MM-DD`。
///
/// 刻意不用 `Date` 表示「哪一天」：`Date` 是時間點，換算時會被時區推移到前後一天，
/// 而 daily JSON 的 `date` 與檔名指的都是行事曆上的那一天。
public struct CalendarDate: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let year: Int
    public let month: Int
    public let day: Int

    private init(uncheckedYear year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    /// 建立一個日期；月份或日數超出該年該月的範圍時回傳 `nil`。
    public init?(year: Int, month: Int, day: Int) {
        guard month >= 1, month <= 12,
              day >= 1, day <= CalendarDate.numberOfDays(inMonth: month, year: year) else {
            return nil
        }
        self.init(uncheckedYear: year, month: month, day: day)
    }

    /// 解析 `YYYY-MM-DD`；格式不符或日期不存在時回傳 `nil`。
    public init?(_ string: String) {
        let parts = string.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else {
            return nil
        }
        self.init(year: year, month: month, day: day)
    }

    /// 某個時間點在指定時區落在哪一天。
    public init(_ date: Date, in timeZone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        self.init(
            uncheckedYear: components.year ?? 1,
            month: components.month ?? 1,
            day: components.day ?? 1
        )
    }

    public var description: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    /// 位移 `days` 天後的行事曆日；日期解析不出來時回傳 `nil`。
    public func adding(days: Int, in timeZone: TimeZone) -> CalendarDate? {
        guard let start = startOfDay(in: timeZone) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let shifted = calendar.date(byAdding: .day, value: days, to: start) else { return nil }
        return CalendarDate(shifted, in: timeZone)
    }

    /// 這一天在指定時區的起點。
    public func startOfDay(in timeZone: TimeZone) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        return calendar.date(from: components)
    }

    public static func < (lhs: CalendarDate, rhs: CalendarDate) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    private static func numberOfDays(inMonth month: Int, year: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2: return isLeapYear(year) ? 29 : 28
        default: return 0
        }
    }

    private static func isLeapYear(_ year: Int) -> Bool {
        (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
    }
}

extension CalendarDate: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let parsed = CalendarDate(raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "預期 YYYY-MM-DD 格式的日期，實際收到 \"\(raw)\""
            )
        }
        self = parsed
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}
