import Foundation

/// 錯誤的分類。
///
/// 用 `RawRepresentable` 而非 enum：日後新增分類時，舊版 App 讀到不認識的字串
/// 只會得到一個未知分類，而不是整份 error log 解碼失敗。
public struct ErrorCategory: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// 檔案讀寫、解碼相關。
    public static let storage = ErrorCategory(rawValue: "storage")
    /// 同步流程相關。
    public static let sync = ErrorCategory(rawValue: "sync")
    /// 上傳相關。
    public static let upload = ErrorCategory(rawValue: "upload")
}

/// Error log 的一筆紀錄。
public struct ErrorLogEntry: Codable, Hashable, Sendable {
    public let timestamp: ISO8601Timestamp
    public let category: ErrorCategory
    public let message: String

    public init(timestamp: ISO8601Timestamp, category: ErrorCategory, message: String) {
        self.timestamp = timestamp
        self.category = category
        self.message = message
    }
}

/// 持久化到 `HealthData/Metadata/error_log.json` 的錯誤紀錄。
///
/// 只保留最近的 `maximumEntries` 筆：這份檔案是給人看的診斷紀錄，
/// 不是稽核軌跡，無上限成長只會讓它在出問題時更難讀。
public struct ErrorLog: Codable, Hashable, Sendable {
    /// 目前的 schema 版本。
    public static let currentSchemaVersion = "1.0"
    /// 保留的最大筆數，超過時丟棄最舊的。
    public static let maximumEntries = 200

    public var schemaVersion: String
    /// 由舊到新排列。
    public var entries: [ErrorLogEntry]

    public init(schemaVersion: String = ErrorLog.currentSchemaVersion, entries: [ErrorLogEntry] = []) {
        self.schemaVersion = schemaVersion
        self.entries = entries
    }

    /// 加入一筆並丟棄超出上限的最舊紀錄。
    public mutating func append(_ entry: ErrorLogEntry) {
        entries.append(entry)
        if entries.count > ErrorLog.maximumEntries {
            entries.removeFirst(entries.count - ErrorLog.maximumEntries)
        }
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case entries
    }
}
