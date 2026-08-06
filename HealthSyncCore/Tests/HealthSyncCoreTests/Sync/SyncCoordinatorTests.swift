import Foundation
import XCTest
@testable import HealthSyncCore

/// 可推進的假時鐘：兩輪同步要能靠 `generatedAt` 分辨哪些檔案被重寫。
private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date

    init(_ value: Date) { self.value = value }

    var now: Date {
        lock.withLock { value }
    }

    func advance(_ seconds: TimeInterval) {
        lock.withLock { value = value.addingTimeInterval(seconds) }
    }
}

/// 世代制的假來源：每呼叫一次 `add` 就是一批「新寫入 HealthKit」的樣本，
/// anchor 記錄讀到第幾個世代。帶 anchor 的讀取只回傳之後的世代（增量），
/// 不帶 anchor 的回傳全部（全量重讀），並套用查詢範圍——與真實語意同構。
private actor GenerationalSource: HealthSampleSource {
    struct Generation {
        var quantities: [QuantitySample] = []
        var sleep: [SleepSample] = []
        var workouts: [WorkoutSample] = []
    }

    struct Call: Sendable {
        let type: HealthSampleTypeIdentifier
        let since: CalendarDate
        let until: CalendarDate?
        let anchor: HealthQueryAnchor?
    }

    private let timeZone: TimeZone
    private var generations: [Generation] = []
    private(set) var calls: [Call] = []

    init(timeZone: TimeZone) {
        self.timeZone = timeZone
    }

    func add(
        quantities: [QuantitySample] = [],
        sleep: [SleepSample] = [],
        workouts: [WorkoutSample] = []
    ) {
        generations.append(Generation(quantities: quantities, sleep: sleep, workouts: workouts))
    }

    func requestReadAuthorization() async throws {}

    func hasCompletedAuthorizationRequest() async throws -> Bool { true }

    func readBatch(
        type: HealthSampleTypeIdentifier,
        since startDate: CalendarDate,
        until endDate: CalendarDate?,
        anchor: HealthQueryAnchor?,
        limit: Int
    ) async throws -> HealthSourceBatch {
        calls.append(Call(type: type, since: startDate, until: endDate, anchor: anchor))

        let seen = anchor.flatMap { Int($0.rawValue.dropFirst("gen-".count)) } ?? 0
        let unread = generations.dropFirst(seen)

        func inWindow(_ start: Date) -> Bool {
            let day = CalendarDate(start, in: timeZone)
            guard day >= startDate else { return false }
            guard let endDate else { return true }
            return day <= endDate
        }

        let payload: HealthSampleBatchPayload
        switch type.kind {
        case .quantity:
            payload = .quantity(unread.flatMap(\.quantities).filter { $0.type == type && inWindow($0.start) })
        case .sleep:
            payload = .sleep(unread.flatMap(\.sleep).filter { inWindow($0.start) })
        case .workout:
            payload = .workouts(unread.flatMap(\.workouts).filter { inWindow($0.start) })
        }

        return HealthSourceBatch(
            payload: payload,
            rawCount: payload.count,
            anchor: HealthQueryAnchor(rawValue: "gen-\(generations.count)"),
            hasMore: false
        )
    }
}

/// 指定日期的寫檔會失敗、其餘全數轉交真儲存層的替身，驗證 anchors 不前進的保證。
private actor FailingStore: HealthDataStoring {
    private let wrapped: FileHealthDataStore
    private var failingDates: Set<CalendarDate>

    init(wrapping wrapped: FileHealthDataStore, failingDates: Set<CalendarDate>) {
        self.wrapped = wrapped
        self.failingDates = failingDates
    }

    func stopFailing() {
        failingDates = []
    }

    func writeDailySnapshot(_ snapshot: DailyHealthSnapshot) async throws {
        guard !failingDates.contains(snapshot.date) else {
            throw StorageError.atomicWriteFailed(path: "\(snapshot.date).json", underlying: "測試注入的失敗")
        }
        try await wrapped.writeDailySnapshot(snapshot)
    }

    func prepareDirectories() async throws { try await wrapped.prepareDirectories() }
    func readDailySnapshot(for date: CalendarDate) async throws -> DailyHealthSnapshot? {
        try await wrapped.readDailySnapshot(for: date)
    }
    func storedDailyDates() async throws -> [CalendarDate] { try await wrapped.storedDailyDates() }
    func loadSyncState() async -> SyncState { await wrapped.loadSyncState() }
    func writeSyncState(_ state: SyncState) async throws { try await wrapped.writeSyncState(state) }
    func updateSyncState(_ mutate: @Sendable (inout SyncState) -> Void) async throws {
        try await wrapped.updateSyncState(mutate)
    }
    func markUploadCompleted(for date: CalendarDate) async throws { try await wrapped.markUploadCompleted(for: date) }
    func recordError(category: ErrorCategory, message: String) async { await wrapped.recordError(category: category, message: message) }
    func loadErrorLog() async -> [ErrorLogEntry] { await wrapped.loadErrorLog() }
}

final class SyncCoordinatorTests: XCTestCase {
    private let taipei = SampleBuilder.taipei
    private var root: URL!
    private var clock: TestClock!
    private var source: GenerationalSource!
    private var store: FileHealthDataStore!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("healthsync-sync-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // 今天是 2026-08-05：回推 180 天的解析下界是 2026-02-06。
        clock = TestClock(SampleBuilder.instant("2026-08-05T12:00:00+08:00"))
        source = GenerationalSource(timeZone: taipei)
        let clock = clock!
        store = FileHealthDataStore(containerDirectory: root, timeZone: taipei, now: { clock.now })
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private func coordinator(store: (any HealthDataStoring)? = nil) -> SyncCoordinator {
        let clock = clock!
        let reader = HealthSampleReader(source: source, timeZone: taipei, now: { clock.now })
        return SyncCoordinator(reader: reader, store: store ?? self.store, timeZone: taipei, now: { clock.now })
    }

    /// gen-1 的固定劇本：8/3 與 8/4 各有步數，一段跨午夜睡眠 8/3 23:41 → 8/4 07:12。
    private func seedFirstGeneration() async {
        await source.add(
            quantities: [
                SampleBuilder.quantity(value: 100, from: "2026-08-03T08:00:00+08:00", to: "2026-08-03T09:00:00+08:00"),
                SampleBuilder.quantity(value: 200, from: "2026-08-04T09:00:00+08:00", to: "2026-08-04T10:00:00+08:00")
            ],
            sleep: [
                SampleBuilder.sleep(stage: .core, from: "2026-08-03T23:41:00+08:00", to: "2026-08-04T07:12:00+08:00")
            ]
        )
    }

    // MARK: - 首輪全量（AC-1、AC-2、AC-6、AC-7）

    func testFirstSyncWritesDailyFilesAndPersistsState() async throws {
        await seedFirstGeneration()

        let summary = try await coordinator().sync()

        XCTAssertEqual(summary.recomputedDates.map(\.description), ["2026-08-03", "2026-08-04"])
        XCTAssertEqual(summary.totalSampleCount, 3)
        XCTAssertFalse(summary.didResetAnchors)
        XCTAssertEqual(summary.pendingUploadCount, 2)

        let state = await store.loadSyncState()
        XCTAssertEqual(state.anchors[HealthSampleTypeIdentifier.stepCount.rawValue], "gen-1")
        XCTAssertEqual(state.anchors.count, HealthSampleTypeIdentifier.allCases.count, "每個型別都要有 anchor")
        XCTAssertEqual(state.backfillStartDate?.description, "2026-02-06")
        XCTAssertEqual(state.rulesVersion, DailyAggregator.rulesVersion)
        XCTAssertEqual(state.pendingUploads.map(\.description), ["2026-08-03", "2026-08-04"])
        XCTAssertNotNil(state.lastSyncStartedAt)
        XCTAssertNotNil(state.lastSuccessfulSyncAt)
        XCTAssertEqual(state.failureState.consecutiveFailures, 0)

        // 跨午夜睡眠歸入睡那天（8/3），8/4 的睡眠欄位為 null；步數各歸各日。
        let storedDay3 = try await store.readDailySnapshot(for: SnapshotFixtures.date("2026-08-03"))
        let day3 = try XCTUnwrap(storedDay3)
        XCTAssertEqual(day3.activity.steps.value, 100)
        XCTAssertEqual(day3.sleep.asleepMinutes, 451)
        let storedDay4 = try await store.readDailySnapshot(for: SnapshotFixtures.date("2026-08-04"))
        let day4 = try XCTUnwrap(storedDay4)
        XCTAssertEqual(day4.activity.steps.value, 200)
        XCTAssertNil(day4.sleep.start)
    }

    /// 首次執行後下界釘住，第二輪不重算（AC-2）。
    func testTheBackfillStartDateIsPinnedAfterTheFirstSync() async throws {
        await seedFirstGeneration()
        try await coordinator().sync()

        // 過了一天再同步：下界仍是首次解析的那天，不跟著今天滾動。
        clock.advance(24 * 3600)
        try await coordinator().sync()

        let state = await store.loadSyncState()
        XCTAssertEqual(state.backfillStartDate?.description, "2026-02-06")
    }

    // MARK: - 第二輪增量（AC-4、AC-10）

    func testTheSecondSyncOnlyRewritesAffectedDates() async throws {
        await seedFirstGeneration()
        let firstStamp = ISO8601Timestamp(clock.now, in: taipei)
        try await coordinator().sync()

        clock.advance(3600)
        let secondStamp = ISO8601Timestamp(clock.now, in: taipei)
        await source.add(quantities: [
            SampleBuilder.quantity(value: 50, from: "2026-08-04T18:00:00+08:00", to: "2026-08-04T18:30:00+08:00")
        ])

        let summary = try await coordinator().sync()

        XCTAssertEqual(summary.recomputedDates.map(\.description), ["2026-08-04"], "只重寫被波及的日期")
        XCTAssertEqual(summary.totalSampleCount, 1, "增量只讀到新樣本")

        let storedDay3 = try await store.readDailySnapshot(for: SnapshotFixtures.date("2026-08-03"))
        let day3 = try XCTUnwrap(storedDay3)
        XCTAssertEqual(day3.generatedAt, firstStamp, "沒被波及的日子檔案原封不動")
        let storedDay4 = try await store.readDailySnapshot(for: SnapshotFixtures.date("2026-08-04"))
        let day4 = try XCTUnwrap(storedDay4)
        XCTAssertEqual(day4.generatedAt, secondStamp)
        XCTAssertEqual(day4.activity.steps.value, 250, "髒日重算是完整重讀，新舊樣本都在")

        let incrementalCalls = await source.calls.filter { $0.until == nil && $0.anchor != nil }
        XCTAssertTrue(
            incrementalCalls.contains { $0.type == .stepCount && $0.anchor?.rawValue == "gen-1" },
            "第二輪的增量讀取要帶上一輪持久化的 anchor"
        )
    }

    // MARK: - 失敗保護（AC-3、AC-7）

    func testAFailedWriteKeepsAnchorsAndTheNextSyncHeals() async throws {
        await seedFirstGeneration()
        let failingStore = FailingStore(
            wrapping: store,
            failingDates: [SnapshotFixtures.date("2026-08-04")]
        )

        do {
            try await coordinator(store: failingStore).sync()
            XCTFail("寫檔失敗必須往上拋")
        } catch {}

        var state = await store.loadSyncState()
        XCTAssertEqual(state.anchors, [:], "有髒日沒寫成，anchors 不得前進")
        XCTAssertNil(state.rulesVersion)
        XCTAssertNil(state.lastSuccessfulSyncAt)
        XCTAssertNotNil(state.lastSyncStartedAt)
        XCTAssertEqual(state.failureState.consecutiveFailures, 1)
        let log = await store.loadErrorLog()
        XCTAssertTrue(log.contains { $0.category == .sync }, "失敗要記入 error log")

        // 下一輪：anchor 還在原地，同段增量重讀，補齊漏寫的日子。
        await failingStore.stopFailing()
        let summary = try await coordinator(store: failingStore).sync()

        XCTAssertEqual(summary.recomputedDates.map(\.description), ["2026-08-03", "2026-08-04"])
        state = await store.loadSyncState()
        XCTAssertEqual(state.anchors[HealthSampleTypeIdentifier.stepCount.rawValue], "gen-1")
        XCTAssertEqual(state.failureState.consecutiveFailures, 0)
        let day4 = try await store.readDailySnapshot(for: SnapshotFixtures.date("2026-08-04"))
        XCTAssertEqual(day4?.activity.steps.value, 200, "失敗的同步不會讓任何日期永久漏寫")
    }

    // MARK: - 規則版本（AC-6）

    func testARulesVersionMismatchRewritesEveryStoredDay() async throws {
        await seedFirstGeneration()
        try await coordinator().sync()

        // 模擬舊版規則算出來的存檔。
        try await store.updateSyncState { $0.rulesVersion = DailyAggregator.rulesVersion - 1 }
        clock.advance(3600)
        let secondStamp = ISO8601Timestamp(clock.now, in: taipei)

        let summary = try await coordinator().sync()

        XCTAssertEqual(summary.recomputedDates.map(\.description), ["2026-08-03", "2026-08-04"], "沒有新樣本也要全數重算")
        XCTAssertEqual(summary.totalSampleCount, 0)
        for raw in ["2026-08-03", "2026-08-04"] {
            let storedSnapshot = try await store.readDailySnapshot(for: SnapshotFixtures.date(raw))
            let snapshot = try XCTUnwrap(storedSnapshot)
            XCTAssertEqual(snapshot.generatedAt, secondStamp, "\(raw) 應以新規則重寫")
        }
        let state = await store.loadSyncState()
        XCTAssertEqual(state.rulesVersion, DailyAggregator.rulesVersion, "全程成功後寫入當前版本")
        XCTAssertEqual(state.pendingUploads.map(\.description), ["2026-08-03", "2026-08-04"], "重寫的日子仍在上傳佇列")
    }

    // MARK: - 髒日重讀視窗（AC-4、AC-5）

    func testDirtyDayRereadsUseABoundedWindowWithoutAnchors() async throws {
        await seedFirstGeneration()
        try await coordinator().sync()

        let rereads = await source.calls.filter { $0.anchor == nil && $0.until != nil }
        XCTAssertFalse(rereads.isEmpty, "髒日重算必須是不帶 anchor 的範圍讀取")
        XCTAssertTrue(
            rereads.contains { $0.since.description == "2026-08-03" && $0.until?.description == "2026-08-05" },
            "8/4 的重讀視窗是 ±1 天"
        )
        XCTAssertTrue(
            rereads.contains { $0.since.description == "2026-08-02" && $0.until?.description == "2026-08-04" },
            "8/3 的重讀視窗是 ±1 天"
        )

        let incremental = await source.calls.filter { $0.until == nil }
        XCTAssertTrue(incremental.allSatisfy { $0.since.description == "2026-02-06" }, "增量讀取從回補下界讀到現在")
    }

    // MARK: - 出廠優先序（AC-8）

    func testTheFactoryPriorityDecidesTheWinnerThroughAFullSync() async throws {
        await source.add(quantities: [
            SampleBuilder.quantity(value: 7980, source: "Huans iPhone 15 Pro", bundle: "com.apple.health.7A1B", from: "2026-08-04T08:00:00+08:00", to: "2026-08-04T20:00:00+08:00"),
            SampleBuilder.quantity(value: 8432, source: "Connect", bundle: "com.garmin.connect.mobile", from: "2026-08-04T08:00:00+08:00", to: "2026-08-04T09:00:00+08:00")
        ])

        try await coordinator().sync()

        let storedDay4 = try await store.readDailySnapshot(for: SnapshotFixtures.date("2026-08-04"))
        let day4 = try XCTUnwrap(storedDay4)
        XCTAssertEqual(day4.sourcePriority, ["Garmin Connect", "iPhone"], "出廠值進到快照的 source_priority")
        XCTAssertEqual(day4.activity.steps.sources, ["Garmin Connect"], "Garmin 依出廠優先序勝出")
        XCTAssertEqual(day4.activity.steps.value, 8432)
    }
}
