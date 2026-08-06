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
    public var failureState: FailureState

    public init(
        schemaVersion: String = SyncState.currentSchemaVersion,
        anchors: [String: String] = [:],
        lastSyncStartedAt: ISO8601Timestamp? = nil,
        lastSuccessfulSyncAt: ISO8601Timestamp? = nil,
        backfillStartDate: CalendarDate? = nil,
        pendingUploads: [CalendarDate] = [],
        rulesVersion: Int? = nil,
        failureState: FailureState = FailureState()
    ) {
        self.schemaVersion = schemaVersion
        self.anchors = anchors
        self.lastSyncStartedAt = lastSyncStartedAt
        self.lastSuccessfulSyncAt = lastSuccessfulSyncAt
        self.backfillStartDate = backfillStartDate
        self.pendingUploads = pendingUploads
        self.rulesVersion = rulesVersion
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
        case failureState = "failure_state"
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
        try container.encode(failureState, forKey: .failureState)
    }
}
