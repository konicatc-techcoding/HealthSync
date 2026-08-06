import Foundation

/// 一次同步的摘要，給 UI 顯示用。
public struct SyncSummary: Sendable, Hashable {
    /// 本次重算並寫入的日期，由舊到新。
    public let recomputedDates: [CalendarDate]
    /// 增量讀取讀到的樣本總數（不含髒日重算的重讀）。
    public let totalSampleCount: Int
    /// 是否有型別的 anchor 被拒絕、觸發了全量重讀。
    public let didResetAnchors: Bool
    /// 同步（含其後的上傳）結束時待上傳佇列的長度。
    public let pendingUploadCount: Int
    /// 跟在同步後面的那輪上傳的結果。
    public let upload: DriveUploadOutcome

    public init(
        recomputedDates: [CalendarDate],
        totalSampleCount: Int,
        didResetAnchors: Bool,
        pendingUploadCount: Int,
        upload: DriveUploadOutcome
    ) {
        self.recomputedDates = recomputedDates
        self.totalSampleCount = totalSampleCount
        self.didResetAnchors = didResetAnchors
        self.pendingUploadCount = pendingUploadCount
        self.upload = upload
    }
}

/// 把讀取、彙整、儲存三層串成一次同步的協調器。
///
/// 單一入口：載入 `SyncState` → 增量讀取 → 決定髒日 → 逐日重算 → 寫 daily 檔
/// → 持久化 anchors 與簿記。App 端只做依賴組裝，不含任何流程判斷。
///
/// 是 actor：同步不該與另一次同步交錯。狀態的正確性另有一層保護——
/// anchors 只在**所有**髒日快照成功寫入後才持久化，中途失敗保留舊 anchor，
/// 下一輪重讀同段增量重試，所以失敗的同步不會讓任何日期永久漏寫。
public actor SyncCoordinator {
    private let reader: HealthSampleReader
    private let store: any HealthDataStoring
    /// 同步成功後接著消化佇列的上傳者；nil（例如測試只驗同步）視同未連結。
    private let uploader: DriveUploader?
    private let timeZone: TimeZone
    private let now: @Sendable () -> Date

    public init(
        reader: HealthSampleReader,
        store: any HealthDataStoring,
        uploader: DriveUploader? = nil,
        timeZone: TimeZone = .current,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.reader = reader
        self.store = store
        self.uploader = uploader
        self.timeZone = timeZone
        self.now = now
    }

    /// 跑一次完整同步。
    ///
    /// 失敗時 `consecutive_failures` +1 並記入 error log，原始錯誤原樣往上拋；
    /// anchors 與 `rules_version` 不前進，下一輪自動重試同段增量。
    @discardableResult
    public func sync(preferences: PreferencesSnapshot = .defaults) async throws -> SyncSummary {
        let startedAt = ISO8601Timestamp(now(), in: timeZone)
        try await store.updateSyncState { $0.lastSyncStartedAt = startedAt }

        do {
            return try await run(preferences: preferences)
        } catch {
            await store.recordError(category: .sync, message: "同步失敗：\(error)")
            // 簿記寫不進去時只能放棄：往外拋會蓋掉真正的錯誤。
            try? await store.updateSyncState { $0.failureState.consecutiveFailures += 1 }
            throw error
        }
    }

    private func run(preferences: PreferencesSnapshot) async throws -> SyncSummary {
        let state = await store.loadSyncState()

        // 授權對話只在第一次真的彈出，之後是 no-op；放在流程裡，
        // 使用者就不必先按過 probe 才能同步。
        try await reader.requestAuthorization()

        var anchors: [HealthSampleTypeIdentifier: HealthQueryAnchor] = [:]
        for (key, value) in state.anchors {
            guard let type = HealthSampleTypeIdentifier(rawValue: key) else { continue }
            anchors[type] = HealthQueryAnchor(rawValue: value)
        }

        // 增量讀取只為了三件事：受影響日期、新 anchors、樣本總數。
        // 樣本本身不收集——髒日重算會完整重讀該日，這裡存起來也用不上。
        let result = try await reader.read(startDate: state.backfillStartDate, anchors: anchors)

        // 髒日 = 增量讀取波及的日期（含今天：今天的部分快照照寫，
        // 之後的同步自動重寫更新）。規則版本不符時，所有已存在的日期全數併入，
        // 一次重算重寫並經 writeDailySnapshot 重新排入上傳佇列。
        var dirtyDates = result.affectedDates
        if state.rulesVersion != DailyAggregator.rulesVersion {
            dirtyDates.formUnion(try await store.storedDailyDates())
        }
        let recomputedDates = dirtyDates.sorted()

        for date in recomputedDates {
            try await store.writeDailySnapshot(
                try await recompute(date: date, sourcePriority: preferences.sourcePriority)
            )
        }

        // 走到這裡代表所有髒日都成功落地，anchors 才可以前進。
        let succeededAt = ISO8601Timestamp(now(), in: timeZone)
        let newAnchors = result.anchors
        let resolvedStartDate = result.startDate
        try await store.updateSyncState { state in
            for (type, anchor) in newAnchors {
                state.anchors[type.rawValue] = anchor.rawValue
            }
            // 首次執行才寫入，之後沿用不重算：下界跟著今天滾動的話，
            // 每過一天就有一天掉出範圍。
            if state.backfillStartDate == nil {
                state.backfillStartDate = resolvedStartDate
            }
            state.rulesVersion = DailyAggregator.rulesVersion
            state.lastSuccessfulSyncAt = succeededAt
            state.failureState.consecutiveFailures = 0
        }

        // 同步已成功、簿記已落地，接著消化上傳佇列。上傳的成敗不影響
        // 同步本身的結果——失敗的日期留在佇列，摘要如實回報。
        let upload: DriveUploadOutcome
        if let uploader {
            upload = await uploader.uploadPendingDailyFiles()
        } else {
            upload = .skippedNotLinked
        }

        return SyncSummary(
            recomputedDates: recomputedDates,
            totalSampleCount: result.totalSampleCount,
            didResetAnchors: !result.didResetAnchors.isEmpty,
            pendingUploadCount: await store.loadSyncState().pendingUploads.count,
            upload: upload
        )
    }

    /// 完整重讀一個髒日並彙整成快照。
    ///
    /// 非增量：不帶 anchor，讀取範圍是髒日 ±1 天——下界讓跨午夜睡眠的
    /// 前一晚段落進得來，上界讓重讀不必掃到今天。分日規則交給 `SampleCollector`，
    /// 與 probe 的單日檢視一致。
    private func recompute(date: CalendarDate, sourcePriority: [String]) async throws -> DailyHealthSnapshot {
        let collector = SampleCollector(displayDate: date, timeZone: timeZone)
        try await reader.read(
            startDate: date.adding(days: -1, in: timeZone) ?? date,
            endDate: date.adding(days: 1, in: timeZone) ?? date
        ) { batch in
            await collector.ingest(batch)
        }

        let (quantities, sleep, workouts) = await collector.collected()
        return DailyAggregator.aggregate(
            quantities: quantities,
            sleep: sleep,
            workouts: workouts,
            context: AggregationContext(
                date: date,
                timeZone: timeZone,
                generatedAt: ISO8601Timestamp(now(), in: timeZone),
                sourcePriority: sourcePriority
            )
        )
    }
}
