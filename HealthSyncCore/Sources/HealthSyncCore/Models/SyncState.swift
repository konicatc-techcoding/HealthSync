import Foundation

/// 同步進度，持久化為 `HealthData/Metadata/sync_state.json`。
///
/// 這裡只放「壞掉可以整份砍掉重建」的東西：anchors 與待上傳清單掉了，
/// 重跑一次全量同步就能補回。使用者偏好生命週期不同，放在 `PreferencesStoring`。
public struct SyncState: Codable, Hashable, Sendable {
    /// 目前的 schema 版本。
    public static let currentSchemaVersion = "1.0"

    public var schemaVersion: String
    /// HealthKit 各型別的 query anchor，值為 base64 編碼後的 `HKQueryAnchor`。
    public var anchors: [String: String]
    public var lastSyncStartedAt: ISO8601Timestamp?
    public var lastSuccessfulSyncAt: ISO8601Timestamp?
    /// 回補的起始日；尚未決定時為 `null`。
    public var backfillStartDate: CalendarDate?
    /// 已寫入本機、但還沒成功上傳的日期。
    public var pendingUploads: [CalendarDate]
    /// 這些 daily 檔是用哪一版彙整規則算出來的。
    ///
    /// 與 `DailyAggregator.rulesVersion` 不符（含缺漏，例如舊版檔案）時，
    /// 同步會把所有已存在的日期併入髒日全量重算。只在整輪成功後寫入，
    /// 所以中途失敗的重算下一輪會重來，不會有半新半舊的檔案被當成算完。
    public var rulesVersion: Int?
    /// Drive 上 `HealthSync/` 資料夾的 folder ID 快取；遺失以名稱搜尋重建。
    public var driveFolderID: String?
    /// 各日 daily 檔在 Drive 上的 file ID 快取（key 為 `YYYY-MM-DD`）。
    /// 有 ID 走 update、沒有走搜尋→建立，同一天才不會出現第二份同名檔。
    public var driveFileIDs: [String: String]
    public var failureState: FailureState

    public init(
        schemaVersion: String = SyncState.currentSchemaVersion,
        anchors: [String: String] = [:],
        lastSyncStartedAt: ISO8601Timestamp? = nil,
        lastSuccessfulSyncAt: ISO8601Timestamp? = nil,
        backfillStartDate: CalendarDate? = nil,
        pendingUploads: [CalendarDate] = [],
        rulesVersion: Int? = nil,
        driveFolderID: String? = nil,
        driveFileIDs: [String: String] = [:],
        failureState: FailureState = FailureState()
    ) {
        self.schemaVersion = schemaVersion
        self.anchors = anchors
        self.lastSyncStartedAt = lastSyncStartedAt
        self.lastSuccessfulSyncAt = lastSuccessfulSyncAt
        self.backfillStartDate = backfillStartDate
        self.pendingUploads = pendingUploads
        self.rulesVersion = rulesVersion
        self.driveFolderID = driveFolderID
        self.driveFileIDs = driveFileIDs
        self.failureState = failureState
    }

    /// 檔案不存在或無法解碼時使用的預設狀態。
    public static let initial = SyncState()

    /// 連續失敗的計數與通知節流。
    public struct FailureState: Codable, Hashable, Sendable {
        public var consecutiveFailures: Int
        public var lastNotifiedAt: ISO8601Timestamp?

        public init(consecutiveFailures: Int = 0, lastNotifiedAt: ISO8601Timestamp? = nil) {
            self.consecutiveFailures = consecutiveFailures
            self.lastNotifiedAt = lastNotifiedAt
        }

        enum CodingKeys: String, CodingKey {
            case consecutiveFailures = "consecutive_failures"
            case lastNotifiedAt = "last_notified_at"
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(consecutiveFailures, forKey: .consecutiveFailures)
            try container.encode(lastNotifiedAt, forKey: .lastNotifiedAt)
        }
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case anchors
        case lastSyncStartedAt = "last_sync_started_at"
        case lastSuccessfulSyncAt = "last_successful_sync_at"
        case backfillStartDate = "backfill_start_date"
        case pendingUploads = "pending_uploads"
        case rulesVersion = "rules_version"
        case driveFolderID = "drive_folder_id"
        case driveFileIDs = "drive_file_ids"
        case failureState = "failure_state"
    }

    /// 舊版檔案缺新欄位時以預設值補上，解碼不得失敗——
    /// 同步狀態壞了可以重建，但不該因為升級就把使用者打回全量重傳。
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(String.self, forKey: .schemaVersion)
        anchors = try container.decode([String: String].self, forKey: .anchors)
        lastSyncStartedAt = try container.decodeIfPresent(ISO8601Timestamp.self, forKey: .lastSyncStartedAt)
        lastSuccessfulSyncAt = try container.decodeIfPresent(ISO8601Timestamp.self, forKey: .lastSuccessfulSyncAt)
        backfillStartDate = try container.decodeIfPresent(CalendarDate.self, forKey: .backfillStartDate)
        pendingUploads = try container.decode([CalendarDate].self, forKey: .pendingUploads)
        rulesVersion = try container.decodeIfPresent(Int.self, forKey: .rulesVersion)
        driveFolderID = try container.decodeIfPresent(String.self, forKey: .driveFolderID)
        driveFileIDs = try container.decodeIfPresent([String: String].self, forKey: .driveFileIDs) ?? [:]
        failureState = try container.decode(FailureState.self, forKey: .failureState)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(anchors, forKey: .anchors)
        try container.encode(lastSyncStartedAt, forKey: .lastSyncStartedAt)
        try container.encode(lastSuccessfulSyncAt, forKey: .lastSuccessfulSyncAt)
        try container.encode(backfillStartDate, forKey: .backfillStartDate)
        try container.encode(pendingUploads, forKey: .pendingUploads)
        try container.encode(rulesVersion, forKey: .rulesVersion)
        try container.encode(driveFolderID, forKey: .driveFolderID)
        try container.encode(driveFileIDs, forKey: .driveFileIDs)
        try container.encode(failureState, forKey: .failureState)
    }
}
