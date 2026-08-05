import Foundation

/// 帶時區偏移的 ISO-8601 時間點，例如 `2026-08-05T21:14:03+08:00`。
///
/// 以字串為儲存體而非 `Date`，是為了保住原始的時區偏移：`Date` 只是絕對時間點，
/// 解碼再編碼會把偏移換成編碼器當下的時區，daily JSON 的 round-trip 就不再逐位元組相等。
public struct ISO8601Timestamp: Hashable, Sendable, CustomStringConvertible {
    /// 原始字串，逐字保留解析前的樣子。
    public let rawValue: String

    /// 以既有的 ISO-8601 字串建立；無法解析時回傳 `nil`。
    public init?(rawValue: String) {
        guard ISO8601Timestamp.parse(rawValue) != nil else { return nil }
        self.rawValue = rawValue
    }

    /// 把時間點格式化成指定時區的 ISO-8601 字串（秒精度，不含小數秒）。
    public init(_ date: Date, in timeZone: TimeZone) {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = timeZone
        self.rawValue = formatter.string(from: date)
    }

    /// 解析後的絕對時間點。
    public var date: Date? {
        ISO8601Timestamp.parse(rawValue)
    }

    public var description: String { rawValue }

    private static func parse(_ string: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: string) {
            return date
        }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: string)
    }
}

extension ISO8601Timestamp: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let parsed = ISO8601Timestamp(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "預期帶時區偏移的 ISO-8601 時間，實際收到 \"\(raw)\""
            )
        }
        self = parsed
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}
