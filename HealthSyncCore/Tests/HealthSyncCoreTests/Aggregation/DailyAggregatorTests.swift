import Foundation
import XCTest
@testable import HealthSyncCore

final class DailyAggregatorTests: XCTestCase {
    private let taipei = SampleBuilder.taipei

    private func context(
        date: String = "2026-08-05",
        generatedAt: String = "2026-08-05T21:14:03+08:00",
        priority: [String] = ["Garmin Connect", "iPhone"]
    ) -> AggregationContext {
        AggregationContext(
            date: SnapshotFixtures.date(date),
            timeZone: taipei,
            generatedAt: SnapshotFixtures.timestamp(generatedAt),
            sourcePriority: priority
        )
    }

    // MARK: - 規則版本（AC-13）

    /// 釘住規則版本。凡是讓相同輸入產生不同輸出的規則改動，
    /// 必須遞增 `rulesVersion` 並同步更新這條測試——同步層靠它觸發全量重算。
    /// 版本 2：來源改以 bundle ID 歸類成角色名（HEA-13），輸出詞彙改變。
    func testRulesVersionIsPinned() {
        XCTAssertEqual(DailyAggregator.rulesVersion, 2)
    }

    // MARK: - 來源角色歸類（HEA-13 AC-2〜AC-5、AC-7）

    /// 實機的真實名稱：Garmin 的顯示名是 "Connect"，機名是使用者自訂。
    /// 歸類後對外一律是角色名，優先序比對命中的是角色，不是顯示名。
    func testBundleIdsClassifyIntoRoleNames() {
        let snapshot = DailyAggregator.aggregate(
            quantities: [
                SampleBuilder.quantity(value: 8432, source: "Connect", bundle: "com.garmin.connect.mobile", from: "2026-08-05T08:00:00+08:00", to: "2026-08-05T09:00:00+08:00"),
                SampleBuilder.quantity(value: 7980, source: "Huans iPhone 15 Pro", bundle: "com.apple.health.7A1B-2C3D", from: "2026-08-05T08:00:00+08:00", to: "2026-08-05T20:00:00+08:00"),
                // 實機驗證過的真實案例：運動分鐘只有 iPhone 來源（iOS 從 Garmin workout 推導），
                // Garmin 沒有這個指標時 iPhone 角色自動補位。
                SampleBuilder.quantity(.exerciseTime, value: 42, source: "Huans iPhone 15 Pro", bundle: "com.apple.health.7A1B-2C3D", from: "2026-08-05T08:00:00+08:00", to: "2026-08-05T08:42:00+08:00")
            ],
            context: context()
        )

        XCTAssertEqual(snapshot.activity.steps.sources, ["Garmin Connect"], "\"Connect\" 依 com.garmin. 前綴歸 Garmin Connect")
        XCTAssertEqual(
            snapshot.activity.steps.bySource,
            [
                SourceValue(name: "Garmin Connect", value: 8432),
                SourceValue(name: "iPhone", value: 7980)
            ],
            "by_source 輸出角色名，自訂機名依 com.apple.health 前綴歸 iPhone"
        )
        XCTAssertEqual(snapshot.activity.exerciseMinutes.sources, ["iPhone"])
    }

    /// 贏者判定命中的必須是角色比對路徑：顯示名字母序排在 "Connect" 前面的
    /// iPhone 實體若靠字母序 fallback 會反過來勝出，這裡確認它沒有。
    func testWinnerComesFromRoleMatchingNotAlphabeticalFallback() {
        let snapshot = DailyAggregator.aggregate(
            quantities: [
                SampleBuilder.quantity(value: 7980, source: "AAA Phone", bundle: "com.apple.health.7A1B-2C3D", from: "2026-08-05T08:00:00+08:00", to: "2026-08-05T20:00:00+08:00"),
                SampleBuilder.quantity(value: 8432, source: "Connect", bundle: "com.garmin.connect.mobile", from: "2026-08-05T08:00:00+08:00", to: "2026-08-05T09:00:00+08:00")
            ],
            context: context()
        )

        XCTAssertEqual(snapshot.activity.steps.sources, ["Garmin Connect"], "字母序 fallback 會選 AAA Phone；角色比對必須選 Garmin")
        XCTAssertEqual(snapshot.activity.steps.value, 8432)
    }

    /// 歸不了類的來源沿用原始顯示名，排在優先序清單之後、彼此字母序。
    func testUnclassifiedSourcesKeepTheirDisplayNameAndRankLast() {
        let snapshot = DailyAggregator.aggregate(
            quantities: [
                SampleBuilder.quantity(value: 100, source: "Zepp", bundle: "com.huami.zepp", from: "2026-08-05T08:00:00+08:00", to: "2026-08-05T08:10:00+08:00"),
                SampleBuilder.quantity(value: 8432, source: "Connect", bundle: "com.garmin.connect.mobile", from: "2026-08-05T08:00:00+08:00", to: "2026-08-05T09:00:00+08:00")
            ],
            context: context()
        )

        XCTAssertEqual(snapshot.activity.steps.sources, ["Garmin Connect"], "清單上的角色壓過未知來源")
        XCTAssertEqual(
            snapshot.activity.steps.bySource.map(\.name),
            ["Garmin Connect", "Zepp"],
            "未知來源沿用原名、排在清單之後"
        )
    }

    /// 同一角色下的多個實體來源在 by_source 合併加總為一列。
    func testEntitiesOfTheSameRoleMergeIntoOneBySourceRow() {
        let snapshot = DailyAggregator.aggregate(
            quantities: [
                SampleBuilder.quantity(value: 8432, source: "Connect", bundle: "com.garmin.connect.mobile", from: "2026-08-05T08:00:00+08:00", to: "2026-08-05T09:00:00+08:00"),
                SampleBuilder.quantity(value: 5000, source: "Huans iPhone 15 Pro", bundle: "com.apple.health.7A1B-2C3D", from: "2026-08-05T08:00:00+08:00", to: "2026-08-05T12:00:00+08:00"),
                SampleBuilder.quantity(value: 2980, source: "Huans iPad", bundle: "com.apple.health.9F8E-6D5C", from: "2026-08-05T12:00:00+08:00", to: "2026-08-05T20:00:00+08:00")
            ],
            context: context()
        )

        XCTAssertEqual(
            snapshot.activity.steps.bySource,
            [
                SourceValue(name: "Garmin Connect", value: 8432),
                SourceValue(name: "iPhone", value: 7980)
            ],
            "兩台 com.apple.health.* 裝置合併成一列 iPhone，小計相加"
        )
    }

    /// workouts[].source 與睡眠的 sources 同樣輸出角色名。
    func testWorkoutAndSleepSourcesAreRoleNames() {
        let snapshot = DailyAggregator.aggregate(
            sleep: [
                SampleBuilder.sleep(stage: .core, source: "Connect", bundle: "com.garmin.connect.mobile", from: "2026-08-05T23:41:00+08:00", to: "2026-08-06T03:00:00+08:00")
            ],
            workouts: [
                SampleBuilder.workout(source: "Connect", bundle: "com.garmin.connect.mobile", from: "2026-08-05T06:02:00+08:00", to: "2026-08-05T06:49:30+08:00")
            ],
            context: context()
        )

        XCTAssertEqual(snapshot.workouts.map(\.source), ["Garmin Connect"])
        XCTAssertEqual(snapshot.sleep.sources, ["Garmin Connect"])
    }

    // MARK: - 去重與 by_source（AC-2、AC-3）

    /// schema 範例的原型：value 只含贏者總量，兩個來源都列進 by_source。
    func testTwoSourceCumulativeKeepsOnlyTheWinnersTotal() {
        let snapshot = DailyAggregator.aggregate(
            quantities: [
                SampleBuilder.quantity(value: 5000, source: "Garmin Connect", from: "2026-08-05T08:00:00+08:00", to: "2026-08-05T09:00:00+08:00"),
                SampleBuilder.quantity(value: 3432, source: "Garmin Connect", from: "2026-08-05T14:00:00+08:00", to: "2026-08-05T15:00:00+08:00"),
                SampleBuilder.quantity(value: 7980, source: "iPhone", from: "2026-08-05T08:00:00+08:00", to: "2026-08-05T20:00:00+08:00")
            ],
            context: context()
        )

        let steps = snapshot.activity.steps
        XCTAssertEqual(steps.value, 8432, "值只含贏者的加總，不把兩個來源加在一起")
        XCTAssertEqual(steps.sources, ["Garmin Connect"], "sources 只列贏者")
        XCTAssertEqual(
            steps.bySource,
            [
                SourceValue(name: "Garmin Connect", value: 8432),
                SourceValue(name: "iPhone", value: 7980)
            ],
            "by_source 依優先序列出每個來源各自的總量（含贏者）"
        )
    }

    func testSingleSourceCumulativeHasAnEmptyBySource() {
        let snapshot = DailyAggregator.aggregate(
            quantities: [
                SampleBuilder.quantity(value: 8432, from: "2026-08-05T08:00:00+08:00", to: "2026-08-05T09:00:00+08:00")
            ],
            context: context()
        )

        XCTAssertEqual(snapshot.activity.steps.value, 8432)
        XCTAssertEqual(snapshot.activity.steps.bySource, [], "單一來源時 by_source 為空")
    }

    /// 不在優先序清單上的來源排在清單之後，彼此間按名稱字母序。
    func testUnknownSourcesRankAfterTheListAlphabetically() {
        // 兩個都是未知來源：字母序在前的 "Apple Watch" 勝出。
        let unknownOnly = DailyAggregator.aggregate(
            quantities: [
                SampleBuilder.quantity(value: 100, source: "Zepp", from: "2026-08-05T08:00:00+08:00", to: "2026-08-05T08:10:00+08:00"),
                SampleBuilder.quantity(value: 200, source: "Apple Watch", from: "2026-08-05T08:00:00+08:00", to: "2026-08-05T08:10:00+08:00")
            ],
            context: context(priority: ["Garmin Connect"])
        )
        XCTAssertEqual(unknownOnly.activity.steps.sources, ["Apple Watch"])
        XCTAssertEqual(
            unknownOnly.activity.steps.bySource.map(\.name),
            ["Apple Watch", "Zepp"],
            "未知來源之間按字母序"
        )

        // 清單上的來源永遠壓過未知來源，即使字母序在後。
        let mixed = DailyAggregator.aggregate(
            quantities: [
                SampleBuilder.quantity(value: 100, source: "Apple Watch", from: "2026-08-05T08:00:00+08:00", to: "2026-08-05T08:10:00+08:00"),
                SampleBuilder.quantity(value: 300, source: "Garmin Connect", from: "2026-08-05T08:00:00+08:00", to: "2026-08-05T08:10:00+08:00")
            ],
            context: context(priority: ["Garmin Connect"])
        )
        XCTAssertEqual(mixed.activity.steps.sources, ["Garmin Connect"])
        XCTAssertEqual(mixed.activity.steps.bySource.map(\.name), ["Garmin Connect", "Apple Watch"])
    }

    /// 贏者是每指標每日獨立判：一個來源沒有某指標時，該指標由別的來源勝出。
    func testTheWinnerIsDecidedPerMetric() {
        let snapshot = DailyAggregator.aggregate(
            quantities: [
                SampleBuilder.quantity(.stepCount, value: 8432, source: "Garmin Connect", from: "2026-08-05T08:00:00+08:00", to: "2026-08-05T09:00:00+08:00"),
                SampleBuilder.quantity(.heartRate, value: 68, source: "iPhone", from: "2026-08-05T08:00:00+08:00", to: "2026-08-05T08:00:10+08:00")
            ],
            context: context()
        )

        XCTAssertEqual(snapshot.activity.steps.sources, ["Garmin Connect"])
        XCTAssertEqual(snapshot.heart.heartRate.sources, ["iPhone"], "Garmin 沒有心率，這個指標由 iPhone 勝出")
    }

    // MARK: - 分布型指標（AC-4）

    func testDistributionStatistics() {
        let values: [Double] = [10, 20, 30, 40, 50, 60, 70, 80, 90, 100]
        let samples = values.enumerated().map { index, value in
            SampleBuilder.quantity(
                .heartRate,
                value: value,
                from: "2026-08-05T0\(index % 9):00:00+08:00",
                to: "2026-08-05T0\(index % 9):00:10+08:00"
            )
        }

        let metric = DailyAggregator.aggregate(quantities: samples, context: context()).heart.heartRate
        XCTAssertEqual(metric.avg, 55)
        XCTAssertEqual(metric.min, 10)
        XCTAssertEqual(metric.max, 100)
        XCTAssertEqual(metric.median, 50, "nearest-rank：⌈0.5×10⌉ = 第 5 個")
        XCTAssertEqual(metric.p10, 10, "⌈0.1×10⌉ = 第 1 個")
        XCTAssertEqual(metric.p90, 90, "⌈0.9×10⌉ = 第 9 個")
        XCTAssertEqual(metric.sampleCount, 10)
    }

    /// 分位數邊界：n=1 全部都是那個值；n=2 時 p10 與 median 取第一個、p90 取第二個。
    func testPercentileEdgeCases() {
        XCTAssertEqual(DailyAggregator.nearestRank([42], percentile: 0.1), 42)
        XCTAssertEqual(DailyAggregator.nearestRank([42], percentile: 0.5), 42)
        XCTAssertEqual(DailyAggregator.nearestRank([42], percentile: 0.9), 42)

        XCTAssertEqual(DailyAggregator.nearestRank([10, 20], percentile: 0.1), 10, "⌈0.2⌉ = 第 1 個")
        XCTAssertEqual(DailyAggregator.nearestRank([10, 20], percentile: 0.5), 10, "⌈1.0⌉ = 第 1 個")
        XCTAssertEqual(DailyAggregator.nearestRank([10, 20], percentile: 0.9), 20, "⌈1.8⌉ = 第 2 個")

        XCTAssertNil(DailyAggregator.nearestRank([], percentile: 0.5))
    }

    func testDistributionWithNoSamplesIsAllNull() {
        let metric = DailyAggregator.aggregate(context: context()).heart.bloodOxygen
        XCTAssertNil(metric.avg)
        XCTAssertNil(metric.sampleCount)
        XCTAssertEqual(metric.sources, [])
        XCTAssertEqual(metric.unit, HealthUnit.percent, "無樣本時單位欄仍在")
    }

    // MARK: - 單值型指標（AC-5）

    func testScalarTakesTheLastSampleByEndTime() {
        let snapshot = DailyAggregator.aggregate(
            quantities: [
                // 較晚結束的那筆排在輸入前面，確認取的是時間上的最後而不是輸入順序。
                SampleBuilder.quantity(.bodyMass, value: 72.4, from: "2026-08-05T21:00:00+08:00", to: "2026-08-05T21:01:00+08:00"),
                SampleBuilder.quantity(.bodyMass, value: 71.8, from: "2026-08-05T07:00:00+08:00", to: "2026-08-05T07:01:00+08:00")
            ],
            context: context()
        )

        XCTAssertEqual(snapshot.body.weight.value, 72.4, "依結束時間取當天最後一筆")
        XCTAssertEqual(snapshot.body.weight.sources, ["Garmin Connect"])
    }

    // MARK: - 日期歸屬（AC-6）

    func testSamplesOutsideTheTargetDayAreIgnored() {
        let snapshot = DailyAggregator.aggregate(
            quantities: [
                // 前一天的樣本。
                SampleBuilder.quantity(value: 999, from: "2026-08-04T08:00:00+08:00", to: "2026-08-04T09:00:00+08:00"),
                // 前一天深夜跨午夜到目標日：整筆歸 start 那天（08-04），不算進 08-05。
                SampleBuilder.quantity(value: 500, from: "2026-08-04T23:50:00+08:00", to: "2026-08-05T00:30:00+08:00"),
                // 目標日深夜跨到隔天：整筆歸 08-05。
                SampleBuilder.quantity(value: 100, from: "2026-08-05T23:50:00+08:00", to: "2026-08-06T00:30:00+08:00")
            ],
            context: context()
        )

        XCTAssertEqual(snapshot.activity.steps.value, 100, "只有 start 落在目標日的樣本被計入")
    }

    // MARK: - Workouts（AC-8）

    func testWorkoutsKeepEverySourceSortedByStart() {
        let snapshot = DailyAggregator.aggregate(
            workouts: [
                SampleBuilder.workout(source: "iPhone", from: "2026-08-05T18:00:00+08:00", to: "2026-08-05T18:30:00+08:00"),
                SampleBuilder.workout(source: "Garmin Connect", from: "2026-08-05T06:02:00+08:00", to: "2026-08-05T06:49:30+08:00"),
                // 前一天的 workout 不進來。
                SampleBuilder.workout(from: "2026-08-04T06:00:00+08:00", to: "2026-08-04T07:00:00+08:00")
            ],
            context: context()
        )

        XCTAssertEqual(snapshot.workouts.count, 2, "所有來源都保留、不去重，但別天的不算")
        XCTAssertEqual(snapshot.workouts.map(\.source), ["Garmin Connect", "iPhone"], "依 start 排序")
        XCTAssertEqual(snapshot.workouts[0].durationMinutes, 47.5)
    }

    func testWorkoutMissingMeasurementsAreNullWithUnitsIntact() throws {
        let bare = WorkoutSample(
            type: "yoga",
            start: SampleBuilder.instant("2026-08-05T06:00:00+08:00"),
            end: SampleBuilder.instant("2026-08-05T07:00:00+08:00"),
            sourceName: "iPhone",
            sourceBundleIdentifier: "com.apple.health.0000-DEV"
        )
        let snapshot = DailyAggregator.aggregate(workouts: [bare], context: context())

        let workout = try XCTUnwrap(snapshot.workouts.first)
        XCTAssertNil(workout.distance.value)
        XCTAssertNil(workout.averageHeartRate.value)
        XCTAssertEqual(workout.distance.unit, HealthUnit.meter, "值缺席時單位欄照常存在")
        XCTAssertEqual(workout.averageHeartRate.unit, HealthUnit.countPerMinute)

        let json = String(decoding: try HealthJSON.encode(snapshot), as: UTF8.self)
        XCTAssertTrue(json.contains("\"value\" : null"), "缺的量測編碼為 null 而不是消失")
    }

    // MARK: - 空輸入與決定性（AC-9、AC-10）

    /// 零樣本 → 與 daily_empty.json 位元組相等。血氧與 VO₂ Max 長期無資料
    /// 是實機確認過的真實場景，這條路不是理論案例。
    func testZeroSamplesMatchTheEmptyFixtureByteForByte() throws {
        let snapshot = DailyAggregator.aggregate(
            context: context(date: "2026-08-06", generatedAt: "2026-08-06T00:05:00+08:00", priority: [])
        )
        XCTAssertEqual(try HealthJSON.encode(snapshot), try Fixture.json("daily_empty"))
    }

    func testAggregationIsDeterministic() throws {
        let quantities = [
            SampleBuilder.quantity(value: 5000, source: "Garmin Connect", from: "2026-08-05T08:00:00+08:00", to: "2026-08-05T09:00:00+08:00"),
            SampleBuilder.quantity(value: 7980, source: "iPhone", from: "2026-08-05T08:00:00+08:00", to: "2026-08-05T20:00:00+08:00"),
            SampleBuilder.quantity(.heartRate, value: 68, from: "2026-08-05T08:00:00+08:00", to: "2026-08-05T08:00:10+08:00"),
            SampleBuilder.quantity(.bodyMass, value: 72.4, from: "2026-08-05T21:00:00+08:00", to: "2026-08-05T21:01:00+08:00")
        ]
        let sleep = [
            SampleBuilder.sleep(stage: .core, from: "2026-08-05T23:41:00+08:00", to: "2026-08-06T03:00:00+08:00"),
            SampleBuilder.sleep(stage: .deep, from: "2026-08-06T03:00:00+08:00", to: "2026-08-06T07:12:00+08:00")
        ]
        let workouts = [
            SampleBuilder.workout(from: "2026-08-05T06:02:00+08:00", to: "2026-08-05T06:49:30+08:00")
        ]

        let first = try HealthJSON.encode(
            DailyAggregator.aggregate(quantities: quantities, sleep: sleep, workouts: workouts, context: context())
        )
        let second = try HealthJSON.encode(
            DailyAggregator.aggregate(quantities: quantities, sleep: sleep, workouts: workouts, context: context())
        )
        // 反轉輸入順序也必須得到同一串位元組——排序都在彙整器內部完成。
        let reversed = try HealthJSON.encode(
            DailyAggregator.aggregate(
                quantities: quantities.reversed(),
                sleep: sleep.reversed(),
                workouts: workouts.reversed(),
                context: context()
            )
        )

        XCTAssertEqual(first, second)
        XCTAssertEqual(first, reversed)
    }
}
