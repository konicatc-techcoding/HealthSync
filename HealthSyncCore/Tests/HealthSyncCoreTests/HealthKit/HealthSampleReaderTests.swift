import Foundation
import XCTest
@testable import HealthSyncCore

final class HealthSampleReaderTests: XCTestCase {
    private let taipei = SampleBuilder.taipei

    private func reader(
        source: StubHealthSampleSource,
        batchLimit: Int = 500,
        timeZone: TimeZone? = nil,
        today: String = "2026-08-05T09:00:00+08:00"
    ) -> HealthSampleReader {
        let now = SampleBuilder.instant(today)
        return HealthSampleReader(
            source: source,
            timeZone: timeZone ?? taipei,
            batchLimit: batchLimit,
            now: { now }
        )
    }

    // MARK: - 查詢下界（AC-7）

    func testFirstRunLooksBackOneHundredEightyDays() async {
        let reader = reader(source: StubHealthSampleSource())
        XCTAssertEqual(reader.resolvedStartDate(existing: nil).description, "2026-02-06")
    }

    /// 下界固定不滾動，否則每過一天就有一天掉出範圍。
    func testAnExistingStartDateIsNeverRecomputed() async {
        let reader = reader(source: StubHealthSampleSource())
        let pinned = CalendarDate("2025-01-01")!
        XCTAssertEqual(reader.resolvedStartDate(existing: pinned), pinned)
    }

    func testTheResolvedStartDateIsReportedBack() async throws {
        let reader = reader(source: StubHealthSampleSource())
        let result = try await reader.read()
        XCTAssertEqual(result.startDate.description, "2026-02-06")
    }

    // MARK: - 查詢上界（HEA-15 AC-5）

    /// 上界要原樣轉交給來源；不帶上界的既有呼叫則收到 nil，行為不變。
    func testTheEndDateIsForwardedToTheSource() async throws {
        let source = StubHealthSampleSource()
        let reader = reader(source: source)

        try await reader.read(startDate: CalendarDate("2026-08-03"), endDate: CalendarDate("2026-08-05"))
        try await reader.read(startDate: CalendarDate("2026-08-03"))

        let calls = await source.calls
        let bounded = calls.prefix(HealthSampleTypeIdentifier.allCases.count)
        let unbounded = calls.dropFirst(HealthSampleTypeIdentifier.allCases.count)
        XCTAssertTrue(bounded.allSatisfy { $0.since.description == "2026-08-03" && $0.until?.description == "2026-08-05" })
        XCTAssertTrue(unbounded.allSatisfy { $0.until == nil }, "沒指定上界的呼叫必須收到 nil")
    }

    // MARK: - 受影響日期（AC-8）

    func testASampleWithinOneDayAffectsOnlyThatDay() {
        let payload = HealthSampleBatchPayload.quantity([
            SampleBuilder.quantity(from: "2026-08-05T08:00:00+08:00", to: "2026-08-05T09:00:00+08:00")
        ])
        XCTAssertEqual(
            HealthSampleReader.affectedDates(in: payload, timeZone: taipei).map(\.description).sorted(),
            ["2026-08-05"]
        )
    }

    /// 跨午夜的睡眠兩天都要重算：它歸給哪一天是彙整層的事，
    /// 但兩天的結果都可能因為它而改變。
    func testASampleCrossingMidnightAffectsBothDays() {
        let payload = HealthSampleBatchPayload.sleep([
            SampleBuilder.sleep(from: "2026-08-05T23:41:00+08:00", to: "2026-08-06T07:12:00+08:00")
        ])
        XCTAssertEqual(
            HealthSampleReader.affectedDates(in: payload, timeZone: taipei).map(\.description).sorted(),
            ["2026-08-05", "2026-08-06"]
        )
    }

    /// 同一個時間點在不同時區屬於不同的一天。
    func testAffectedDatesFollowTheGivenTimeZone() {
        let payload = HealthSampleBatchPayload.quantity([
            SampleBuilder.quantity(from: "2026-08-05T00:30:00+08:00", to: "2026-08-05T00:45:00+08:00")
        ])

        XCTAssertEqual(
            HealthSampleReader.affectedDates(in: payload, timeZone: taipei).map(\.description).sorted(),
            ["2026-08-05"]
        )
        XCTAssertEqual(
            HealthSampleReader.affectedDates(in: payload, timeZone: TimeZone(identifier: "UTC")!)
                .map(\.description).sorted(),
            ["2026-08-04"],
            "同一筆樣本在 UTC 落在前一天"
        )
    }

    /// 一筆橫跨多天的樣本，中間每一天都要算進去。
    func testAMultiDaySampleAffectsEveryDayInBetween() {
        let payload = HealthSampleBatchPayload.workouts([
            SampleBuilder.workout(from: "2026-08-04T22:00:00+08:00", to: "2026-08-06T06:00:00+08:00")
        ])
        XCTAssertEqual(
            HealthSampleReader.affectedDates(in: payload, timeZone: taipei).map(\.description).sorted(),
            ["2026-08-04", "2026-08-05", "2026-08-06"]
        )
    }

    func testEachBatchCarriesItsOwnAffectedDates() async throws {
        let source = StubHealthSampleSource(scripted: [
            .stepCount: [
                SampleBuilder.batch(
                    [SampleBuilder.quantity(from: "2026-08-01T08:00:00+08:00", to: "2026-08-01T08:10:00+08:00")],
                    anchor: "a1",
                    hasMore: true
                ),
                SampleBuilder.batch(
                    [SampleBuilder.quantity(from: "2026-08-03T08:00:00+08:00", to: "2026-08-03T08:10:00+08:00")],
                    anchor: "a2",
                    hasMore: false
                )
            ]
        ])
        let reader = reader(source: source)

        let collected = Collector()
        let result = try await reader.read { await collected.append($0) }

        let stepBatches = await collected.batches.filter { $0.type == .stepCount }
        XCTAssertEqual(stepBatches.count, 2)
        XCTAssertEqual(stepBatches[0].affectedDates.map(\.description), ["2026-08-01"])
        XCTAssertEqual(stepBatches[1].affectedDates.map(\.description), ["2026-08-03"])
        XCTAssertEqual(
            result.affectedDates.map(\.description).sorted(),
            ["2026-08-01", "2026-08-03"],
            "總結是每一批的聯集"
        )
    }

    // MARK: - 分批（AC-6）

    func testBatchesAreHandedOverOneAtATime() async throws {
        let source = StubHealthSampleSource(scripted: [
            .heartRate: [
                SampleBuilder.batch([SampleBuilder.quantity(.heartRate, from: "2026-08-05T01:00:00+08:00", to: "2026-08-05T01:00:10+08:00")], anchor: "h1", hasMore: true),
                SampleBuilder.batch([SampleBuilder.quantity(.heartRate, from: "2026-08-05T02:00:00+08:00", to: "2026-08-05T02:00:10+08:00")], anchor: "h2", hasMore: true),
                SampleBuilder.batch([SampleBuilder.quantity(.heartRate, from: "2026-08-05T03:00:00+08:00", to: "2026-08-05T03:00:10+08:00")], anchor: "h3", hasMore: false)
            ]
        ])
        let reader = reader(source: source, batchLimit: 1)

        let collected = Collector()
        let result = try await reader.read { await collected.append($0) }

        let heartBatches = await collected.batches.filter { $0.type == .heartRate }
        XCTAssertEqual(heartBatches.count, 3, "三批應各自交出，而不是併成一次")
        XCTAssertEqual(heartBatches.map(\.count), [1, 1, 1])
        XCTAssertEqual(result.sampleCounts[.heartRate], 3)

        let limits = await source.requestedLimits
        XCTAssertTrue(limits.allSatisfy { $0 == 1 }, "每次請求都應帶上筆數上限")
    }

    func testTheLatestAnchorOfEachTypeIsReturned() async throws {
        let source = StubHealthSampleSource(scripted: [
            .stepCount: [
                SampleBuilder.batch([SampleBuilder.quantity(from: "2026-08-05T08:00:00+08:00", to: "2026-08-05T08:10:00+08:00")], anchor: "first", hasMore: true),
                SampleBuilder.batch([SampleBuilder.quantity(from: "2026-08-05T09:00:00+08:00", to: "2026-08-05T09:10:00+08:00")], anchor: "second", hasMore: false)
            ]
        ])

        let result = try await reader(source: source).read()

        XCTAssertEqual(result.anchors[.stepCount], HealthQueryAnchor(rawValue: "second"))
    }

    /// 來源真的回 0 筆卻說還有更多時要停下來，不能問到天荒地老。
    func testAnEmptyBatchEndsTheLoopEvenIfTheSourceClaimsMore() async throws {
        let source = StubHealthSampleSource(scripted: [
            .stepCount: [SampleBuilder.batch([], anchor: "a", hasMore: true, rawCount: 0)]
        ])

        let result = try await reader(source: source).read()

        XCTAssertEqual(result.sampleCounts[.stepCount], 0)
        let stepCalls = await source.calls.filter { $0.type == .stepCount }
        XCTAssertEqual(stepCalls.count, 1, "原始筆數為 0 就該停")
    }

    /// 翻譯全數失敗的批次（原始筆數滿、payload 為空）不該讓讀取提早收工：
    /// 來源明明說還有資料，該繼續往下讀。
    func testATranslationEmptyBatchDoesNotEndTheLoop() async throws {
        let source = StubHealthSampleSource(scripted: [
            .stepCount: [
                // 原始 1 筆、翻譯後 0 筆、還有更多——compactMap 全丟的形狀。
                SampleBuilder.batch([], anchor: "a1", hasMore: true, rawCount: 1),
                SampleBuilder.batch(
                    [SampleBuilder.quantity(from: "2026-08-03T08:00:00+08:00", to: "2026-08-03T08:10:00+08:00")],
                    anchor: "a2",
                    hasMore: false
                )
            ]
        ])
        let reader = reader(source: source, batchLimit: 1)

        let result = try await reader.read()

        let stepCalls = await source.calls.filter { $0.type == .stepCount }
        XCTAssertEqual(stepCalls.count, 2, "空 payload 但原始筆數非零，應繼續讀下一批")
        XCTAssertEqual(result.sampleCounts[.stepCount], 1, "第二批的樣本要被讀到")
        XCTAssertEqual(result.anchors[.stepCount], HealthQueryAnchor(rawValue: "a2"))
        XCTAssertEqual(result.affectedDates.map(\.description).sorted(), ["2026-08-03"])
    }

    // MARK: - anchor 重設（AC-9）

    func testARejectedAnchorTriggersAFullRereadFromTheStartDate() async throws {
        let source = StubHealthSampleSource(
            scripted: [
                .stepCount: [
                    SampleBuilder.batch(
                        [SampleBuilder.quantity(from: "2026-03-01T08:00:00+08:00", to: "2026-03-01T08:10:00+08:00")],
                        anchor: "fresh",
                        hasMore: false
                    )
                ]
            ],
            typesRejectingAnchor: [.stepCount]
        )
        let reader = reader(source: source)

        let collected = Collector()
        let result = try await reader.read(
            startDate: CalendarDate("2026-02-06"),
            anchors: [.stepCount: HealthQueryAnchor(rawValue: "stale")]
        ) { await collected.append($0) }

        XCTAssertTrue(result.didResetAnchors.contains(.stepCount), "應明示本次是重設後的全量讀取")
        XCTAssertEqual(result.sampleCounts[.stepCount], 1)
        XCTAssertEqual(result.anchors[.stepCount], HealthQueryAnchor(rawValue: "fresh"))

        let stepCalls = await source.calls.filter { $0.type == .stepCount }
        XCTAssertEqual(stepCalls.count, 2)
        XCTAssertEqual(stepCalls[0].anchor, HealthQueryAnchor(rawValue: "stale"))
        XCTAssertNil(stepCalls[1].anchor, "重設後應不帶 anchor 從起始日重讀")

        let stepBatches = await collected.batches.filter { $0.type == .stepCount }
        XCTAssertTrue(stepBatches.allSatisfy(\.didResetAnchor))
    }

    func testOtherTypesAreUnaffectedByOneTypeResetting() async throws {
        let source = StubHealthSampleSource(
            scripted: [
                .stepCount: [SampleBuilder.batch([SampleBuilder.quantity(from: "2026-03-01T08:00:00+08:00", to: "2026-03-01T08:05:00+08:00")], anchor: "fresh")],
                .heartRate: [SampleBuilder.batch([SampleBuilder.quantity(.heartRate, from: "2026-03-02T08:00:00+08:00", to: "2026-03-02T08:05:00+08:00")], anchor: "hr")]
            ],
            typesRejectingAnchor: [.stepCount]
        )

        let result = try await reader(source: source).read(
            startDate: CalendarDate("2026-02-06"),
            anchors: [
                .stepCount: HealthQueryAnchor(rawValue: "stale"),
                .heartRate: HealthQueryAnchor(rawValue: "hr-old")
            ]
        )

        XCTAssertEqual(result.didResetAnchors, [.stepCount])
        XCTAssertEqual(result.sampleCounts[.heartRate], 1)
        XCTAssertEqual(result.anchors[.heartRate], HealthQueryAnchor(rawValue: "hr"))
    }

    // MARK: - 授權與筆數是兩件事（AC-10）

    func testAuthorizationStatusAndCountsAreReportedSeparately() async throws {
        let source = StubHealthSampleSource(
            scripted: [.stepCount: [SampleBuilder.batch([SampleBuilder.quantity(from: "2026-08-05T08:00:00+08:00", to: "2026-08-05T08:05:00+08:00")], anchor: "a")]],
            authorizationCompleted: false
        )

        let result = try await reader(source: source).read()

        XCTAssertFalse(result.hasCompletedAuthorizationRequest, "對話未完成")
        XCTAssertEqual(result.sampleCounts[.stepCount], 1, "但這次仍讀到了一筆")
    }

    /// 使用者拒絕某個型別時，那個型別回 0 筆——讀取層不把它當錯誤。
    func testZeroSamplesIsReportedWithoutDrawingConclusions() async throws {
        let source = StubHealthSampleSource(scripted: [
            .stepCount: [SampleBuilder.batch([SampleBuilder.quantity(from: "2026-08-05T08:00:00+08:00", to: "2026-08-05T08:05:00+08:00")], anchor: "a")]
        ])

        let result = try await reader(source: source).read()

        XCTAssertEqual(result.sampleCounts[.stepCount], 1)
        XCTAssertEqual(result.sampleCounts[.sleepAnalysis], 0)
        XCTAssertTrue(result.hasCompletedAuthorizationRequest)
        XCTAssertNil(result.anchors[.sleepAnalysis], "沒讀到東西就沒有新 anchor")
    }

    func testEveryTypeAppearsInTheCounts() async throws {
        let result = try await reader(source: StubHealthSampleSource()).read()

        XCTAssertEqual(result.sampleCounts.count, HealthSampleTypeIdentifier.allCases.count)
        XCTAssertEqual(result.totalSampleCount, 0)
    }

    func testAuthorizationRequestIsForwarded() async throws {
        let source = StubHealthSampleSource()
        try await reader(source: source).requestAuthorization()
        let requested = await source.requestedAuthorization
        XCTAssertTrue(requested)
    }

    // MARK: - Helpers

    private actor Collector {
        private(set) var batches: [HealthReadBatch] = []
        func append(_ batch: HealthReadBatch) { batches.append(batch) }
    }
}
