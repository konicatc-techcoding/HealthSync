import Foundation
import XCTest
@testable import HealthSyncCore

final class SleepAggregationTests: XCTestCase {
    private let taipei = SampleBuilder.taipei

    private func context(date: String, priority: [String] = ["Garmin Connect", "iPhone"]) -> AggregationContext {
        AggregationContext(
            date: SnapshotFixtures.date(date),
            timeZone: taipei,
            generatedAt: SnapshotFixtures.timestamp("\(date)T21:14:03+08:00"),
            sourcePriority: priority
        )
    }

    /// 全 fixture 同款的一夜：23:41 入睡、07:12 醒來，無 inBed 段落。
    private var crossMidnightNight: [SleepSample] {
        [
            SampleBuilder.sleep(stage: .awake, from: "2026-08-05T23:41:00+08:00", to: "2026-08-06T00:20:00+08:00"),
            SampleBuilder.sleep(stage: .rem, from: "2026-08-06T00:20:00+08:00", to: "2026-08-06T01:48:00+08:00"),
            SampleBuilder.sleep(stage: .core, from: "2026-08-06T01:48:00+08:00", to: "2026-08-06T05:53:00+08:00"),
            SampleBuilder.sleep(stage: .deep, from: "2026-08-06T05:53:00+08:00", to: "2026-08-06T07:12:00+08:00")
        ]
    }

    // MARK: - 歸屬（AC-7）

    /// 跨午夜的睡眠歸入睡那天（bedtime_date 語意）。
    func testCrossMidnightSleepBelongsToTheBedtimeDate() {
        let bedtimeDay = DailyAggregator.aggregate(sleep: crossMidnightNight, context: context(date: "2026-08-05")).sleep
        XCTAssertEqual(bedtimeDay.start?.rawValue, "2026-08-05T23:41:00+08:00")
        XCTAssertEqual(bedtimeDay.end?.rawValue, "2026-08-06T07:12:00+08:00")
        XCTAssertEqual(bedtimeDay.timeInBedMinutes, 451, "無 inBed 段落時 time_in_bed = session 跨度")
        XCTAssertEqual(bedtimeDay.asleepMinutes, 412, "rem+core+deep+unspecified，不含 awake")
        XCTAssertEqual(bedtimeDay.stagesMinutes.awake, 39)
        XCTAssertEqual(bedtimeDay.stagesMinutes.rem, 88)
        XCTAssertEqual(bedtimeDay.stagesMinutes.core, 245)
        XCTAssertEqual(bedtimeDay.stagesMinutes.deep, 79)
        XCTAssertEqual(bedtimeDay.stagesMinutes.unspecified, 0, "主睡眠存在時缺席的階段是 0 而非 null")
        XCTAssertEqual(bedtimeDay.sources, ["Garmin Connect"])

        // 醒來那天不能再算一次同一段睡眠。
        let wakeDay = DailyAggregator.aggregate(sleep: crossMidnightNight, context: context(date: "2026-08-06")).sleep
        XCTAssertNil(wakeDay.start, "同一段睡眠不歸醒來那天")
        XCTAssertEqual(wakeDay.sources, [])
    }

    /// 凌晨 00:30 才入睡的歸當天，不歸前一晚。
    func testEarlyMorningSleepBelongsToThatDay() {
        let lateNight = [
            SampleBuilder.sleep(stage: .core, from: "2026-08-05T00:30:00+08:00", to: "2026-08-05T06:00:00+08:00")
        ]

        let thatDay = DailyAggregator.aggregate(sleep: lateNight, context: context(date: "2026-08-05")).sleep
        XCTAssertEqual(thatDay.start?.rawValue, "2026-08-05T00:30:00+08:00")
        XCTAssertEqual(thatDay.asleepMinutes, 330)

        let previousDay = DailyAggregator.aggregate(sleep: lateNight, context: context(date: "2026-08-04")).sleep
        XCTAssertNil(previousDay.start)
    }

    // MARK: - Session 切割與主睡眠（AC-7）

    /// 段落間隔超過 60 分鐘切成不同 session；同歸屬日取跨度最長的為主睡眠。
    func testSessionsSplitOnGapsOverSixtyMinutes() {
        let evening = [
            // 傍晚一段 30 分鐘的小睡。
            SampleBuilder.sleep(stage: .core, from: "2026-08-05T22:00:00+08:00", to: "2026-08-05T22:30:00+08:00"),
            // 間隔 75 分鐘後的主睡眠——是另一個 session。
            SampleBuilder.sleep(stage: .core, from: "2026-08-05T23:45:00+08:00", to: "2026-08-06T06:45:00+08:00")
        ]

        let sleep = DailyAggregator.aggregate(sleep: evening, context: context(date: "2026-08-05")).sleep
        XCTAssertEqual(sleep.start?.rawValue, "2026-08-05T23:45:00+08:00", "主睡眠是跨度較長的那段，不是被併進 22:00 那段")
        XCTAssertEqual(sleep.timeInBedMinutes, 420)
    }

    func testGapsUpToSixtyMinutesStayInOneSession() {
        let night = [
            SampleBuilder.sleep(stage: .core, from: "2026-08-05T23:00:00+08:00", to: "2026-08-05T23:30:00+08:00"),
            // 間隔正好 60 分鐘：仍是同一個 session（規則是「超過」才切）。
            SampleBuilder.sleep(stage: .core, from: "2026-08-06T00:30:00+08:00", to: "2026-08-06T06:00:00+08:00")
        ]

        let sleep = DailyAggregator.aggregate(sleep: night, context: context(date: "2026-08-05")).sleep
        XCTAssertEqual(sleep.start?.rawValue, "2026-08-05T23:00:00+08:00")
        XCTAssertEqual(sleep.timeInBedMinutes, 420, "跨度涵蓋中間的空隙")
        XCTAssertEqual(sleep.asleepMinutes, 360, "asleep 只算段落本身，不含空隙")
    }

    /// 午睡完全捨棄：不進任何欄位。
    func testNapsAreDiscardedEntirely() {
        let dayWithNap = [
            // 凌晨入睡的主睡眠（歸 08-05）。
            SampleBuilder.sleep(stage: .core, from: "2026-08-05T00:30:00+08:00", to: "2026-08-05T07:00:00+08:00"),
            // 下午一小時的午睡（也歸 08-05，但跨度較短）。
            SampleBuilder.sleep(stage: .core, from: "2026-08-05T14:00:00+08:00", to: "2026-08-05T15:00:00+08:00")
        ]

        let sleep = DailyAggregator.aggregate(sleep: dayWithNap, context: context(date: "2026-08-05")).sleep
        XCTAssertEqual(sleep.start?.rawValue, "2026-08-05T00:30:00+08:00")
        XCTAssertEqual(sleep.end?.rawValue, "2026-08-05T07:00:00+08:00")
        XCTAssertEqual(sleep.asleepMinutes, 390, "只有主睡眠的 390 分鐘，午睡的 60 分鐘不出現在任何欄位")
    }

    // MARK: - inBed 與去重（AC-7、AC-2）

    /// 有 inBed 段落時 time_in_bed 用它的加總，而不是 session 跨度。
    func testInBedSegmentsDefineTimeInBed() {
        let night = [
            SampleBuilder.sleep(stage: .inBed, from: "2026-08-05T23:00:00+08:00", to: "2026-08-06T07:00:00+08:00"),
            SampleBuilder.sleep(stage: .core, from: "2026-08-05T23:30:00+08:00", to: "2026-08-06T06:30:00+08:00")
        ]

        let sleep = DailyAggregator.aggregate(sleep: night, context: context(date: "2026-08-05")).sleep
        XCTAssertEqual(sleep.timeInBedMinutes, 480, "inBed 段落的加總")
        XCTAssertEqual(sleep.asleepMinutes, 420, "inBed 不算進 asleep")
    }

    /// 睡眠只用贏者來源的樣本，低優先來源的整夜資料被忽略。
    func testSleepUsesOnlyTheWinnersSamples() {
        let twoSources = [
            SampleBuilder.sleep(stage: .core, source: "Garmin Connect", from: "2026-08-05T23:00:00+08:00", to: "2026-08-06T06:00:00+08:00"),
            SampleBuilder.sleep(stage: .core, source: "iPhone", from: "2026-08-05T22:00:00+08:00", to: "2026-08-06T07:30:00+08:00")
        ]

        let sleep = DailyAggregator.aggregate(sleep: twoSources, context: context(date: "2026-08-05")).sleep
        XCTAssertEqual(sleep.sources, ["Garmin Connect"])
        XCTAssertEqual(sleep.start?.rawValue, "2026-08-05T23:00:00+08:00", "iPhone 較長的一夜完全不影響結果")
        XCTAssertEqual(sleep.timeInBedMinutes, 420)
    }

    /// 贏者判定看「當天有沒有資料」：高優先來源當天沒有 session 時輪到下一位。
    func testAWinnerWithoutDataThatDayYieldsToTheNextSource() {
        let sleep = [
            // Garmin 只有前一天的睡眠。
            SampleBuilder.sleep(stage: .core, source: "Garmin Connect", from: "2026-08-03T23:00:00+08:00", to: "2026-08-04T06:00:00+08:00"),
            // iPhone 有目標日的睡眠。
            SampleBuilder.sleep(stage: .core, source: "iPhone", from: "2026-08-05T23:00:00+08:00", to: "2026-08-06T06:00:00+08:00")
        ]

        let summary = DailyAggregator.aggregate(sleep: sleep, context: context(date: "2026-08-05")).sleep
        XCTAssertEqual(summary.sources, ["iPhone"], "當天沒資料的來源不能靠優先序贏")
    }

    /// attribution 由型別鎖死，任何輸入都是 bedtime_date。
    func testAttributionIsAlwaysBedtimeDate() {
        let sleep = DailyAggregator.aggregate(sleep: crossMidnightNight, context: context(date: "2026-08-05")).sleep
        XCTAssertEqual(sleep.attribution, "bedtime_date")
    }
}
