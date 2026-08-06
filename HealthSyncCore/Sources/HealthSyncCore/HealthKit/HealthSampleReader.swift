import Foundation

/// 交給呼叫端的一批樣本。
public struct HealthReadBatch: Sendable {
    public let type: HealthSampleTypeIdentifier
    public let payload: HealthSampleBatchPayload
    /// 這一批的樣本涵蓋到的日期。
    public let affectedDates: Set<CalendarDate>
    /// 這一批是否屬於 anchor 重設後的全量重讀。
    public let didResetAnchor: Bool

    public var count: Int { payload.count }
}

/// 一次讀取的總結。
public struct HealthReadResult: Sendable {
    /// 本次實際使用的查詢下界，供上層寫入 `backfill_start_date`。
    public let startDate: CalendarDate
    /// 授權對話是否已完成。與筆數是兩件獨立的事。
    public let hasCompletedAuthorizationRequest: Bool
    /// 每個型別各讀到幾筆。讀取層對「0 筆」不下任何結論。
    public let sampleCounts: [HealthSampleTypeIdentifier: Int]
    /// 本次讀到的樣本一共涵蓋哪些日期——上層據此決定哪幾天要重算。
    public let affectedDates: Set<CalendarDate>
    /// 每個型別讀完之後的新 anchor。讀取層不持久化。
    public let anchors: [HealthSampleTypeIdentifier: HealthQueryAnchor]
    /// 這些型別的 anchor 被拒絕過，本次是重設後的全量重讀。
    public let didResetAnchors: Set<HealthSampleTypeIdentifier>

    /// 本次讀到的樣本總數。
    public var totalSampleCount: Int {
        sampleCounts.values.reduce(0, +)
    }
}

/// 從 `HealthSampleSource` 讀原始樣本的讀取層。
///
/// 是 actor：之後由背景 task 驅動，一次同步不該和另一次交錯。
/// 這一層只讀與整理，不彙整、不寫檔、不碰 `SyncState`——
/// anchor 原樣交給上層，由上層決定要不要存。
public actor HealthSampleReader {
    /// 首次執行時往回讀的天數。
    public static let backfillWindowInDays = 180
    /// 每批的預設筆數上限。
    public static let defaultBatchLimit = 500

    private let source: any HealthSampleSource
    private let timeZone: TimeZone
    private let batchLimit: Int
    private let now: @Sendable () -> Date

    public init(
        source: any HealthSampleSource,
        timeZone: TimeZone = .current,
        batchLimit: Int = HealthSampleReader.defaultBatchLimit,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.source = source
        self.timeZone = timeZone
        self.batchLimit = Swift.max(1, batchLimit)
        self.now = now
    }

    /// 請求讀取授權。
    public func requestAuthorization() async throws {
        try await source.requestReadAuthorization()
    }

    /// 決定這次的查詢下界。
    ///
    /// 已經有起始日就沿用，**不重新計算**：讓下界跟著今天滾動的話，
    /// 每過一天就有一天掉出範圍，使用者會看到「前天還在、今天消失」的 daily 檔。
    public nonisolated func resolvedStartDate(existing: CalendarDate?) -> CalendarDate {
        if let existing { return existing }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let today = calendar.startOfDay(for: now())
        let start = calendar.date(byAdding: .day, value: -HealthSampleReader.backfillWindowInDays, to: today) ?? today
        return CalendarDate(start, in: timeZone)
    }

    /// 讀一次。每讀到一批就交給 `onBatch`，不把整個區間累積在記憶體裡。
    ///
    /// - Parameters:
    ///   - startDate: 查詢下界；傳 nil 代表首次執行，由 `resolvedStartDate` 決定。
    ///   - endDate: 查詢上界（含當天整天）；nil 代表讀到現在。既有呼叫不帶它，行為不變。
    ///   - anchors: 上次每個型別的游標。
    ///   - onBatch: 每一批的回呼。某個型別的 anchor 被拒絕時會從起始日重讀，
    ///     此後該型別的批次都帶 `didResetAnchor = true`，先前交出的同型別批次視為被取代。
    @discardableResult
    public func read(
        startDate: CalendarDate? = nil,
        endDate: CalendarDate? = nil,
        anchors: [HealthSampleTypeIdentifier: HealthQueryAnchor] = [:],
        onBatch: @Sendable (HealthReadBatch) async -> Void = { _ in }
    ) async throws -> HealthReadResult {
        let resolvedStart = resolvedStartDate(existing: startDate)
        let authorizationCompleted = try await source.hasCompletedAuthorizationRequest()

        var counts: [HealthSampleTypeIdentifier: Int] = [:]
        var latestAnchors: [HealthSampleTypeIdentifier: HealthQueryAnchor] = [:]
        var allAffectedDates: Set<CalendarDate> = []
        var resetTypes: Set<HealthSampleTypeIdentifier> = []

        for type in HealthSampleTypeIdentifier.allCases {
            var anchor = anchors[type]
            var didReset = false
            var count = 0

            reading: while true {
                let batch: HealthSourceBatch
                do {
                    batch = try await source.readBatch(
                        type: type,
                        since: resolvedStart,
                        until: endDate,
                        anchor: anchor,
                        limit: batchLimit
                    )
                } catch HealthSampleSourceError.anchorRejected {
                    // 重設一次就好：重設後又被拒代表不是 anchor 的問題，往上拋。
                    guard !didReset else { throw HealthSampleSourceError.anchorRejected }
                    didReset = true
                    resetTypes.insert(type)
                    anchor = nil
                    count = 0
                    continue reading
                }

                let dates = Self.affectedDates(in: batch.payload, timeZone: timeZone)
                allAffectedDates.formUnion(dates)
                count += batch.payload.count
                anchor = batch.anchor

                await onBatch(
                    HealthReadBatch(
                        type: type,
                        payload: batch.payload,
                        affectedDates: dates,
                        didResetAnchor: didReset
                    )
                )

                // 續讀與否看「原始筆數」而不是翻譯後的 payload：翻譯失敗的樣本
                // 會被丟掉，payload 為空不代表來源沒資料，用它判斷會提早收工。
                // 原始筆數為 0 卻說還有更多的批次則要停——那是來源實作出錯，
                // 繼續問下去只會變成無限迴圈。
                guard batch.hasMore, batch.rawCount > 0 else { break reading }
            }

            counts[type] = count
            if let anchor {
                latestAnchors[type] = anchor
            }
        }

        return HealthReadResult(
            startDate: resolvedStart,
            hasCompletedAuthorizationRequest: authorizationCompleted,
            sampleCounts: counts,
            affectedDates: allAffectedDates,
            anchors: latestAnchors,
            didResetAnchors: resetTypes
        )
    }

    /// 一批樣本涵蓋到的所有日期。
    ///
    /// 跨午夜的樣本兩天都算：一段 23:41 到隔天 07:12 的睡眠，兩天的結果都可能因它而變，
    /// 至於它最終歸給哪一天是彙整層的事。寧可多重算一天，也不要漏掉該重算的那天。
    static func affectedDates(in payload: HealthSampleBatchPayload, timeZone: TimeZone) -> Set<CalendarDate> {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        var dates: Set<CalendarDate> = []
        for range in payload.timeRanges {
            let first = Swift.min(range.start, range.end)
            let last = Swift.max(range.start, range.end)
            var cursor = calendar.startOfDay(for: first)
            while cursor <= last {
                dates.insert(CalendarDate(cursor, in: timeZone))
                guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
                cursor = next
            }
        }
        return dates
    }
}
