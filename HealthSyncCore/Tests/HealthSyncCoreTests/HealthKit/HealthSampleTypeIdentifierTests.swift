import XCTest
@testable import HealthSyncCore

final class HealthSampleTypeIdentifierTests: XCTestCase {
    /// schema 的每一個數值指標各要一種型別，加上睡眠與 workout 共 14 種。
    func testEverySchemaMetricHasAType() {
        XCTAssertEqual(HealthSampleTypeIdentifier.allCases.count, 14)
        XCTAssertEqual(HealthSampleTypeIdentifier.quantityTypes.count, 12)
    }

    /// raw value 同時是 `sync_state.json` 裡 anchors 的鍵，改動等於改存檔格式。
    func testRawValuesAreTheHealthKitIdentifiers() {
        XCTAssertEqual(HealthSampleTypeIdentifier.stepCount.rawValue, "HKQuantityTypeIdentifierStepCount")
        XCTAssertEqual(HealthSampleTypeIdentifier.sleepAnalysis.rawValue, "HKCategoryTypeIdentifierSleepAnalysis")
        XCTAssertEqual(HealthSampleTypeIdentifier.workout.rawValue, "HKWorkoutTypeIdentifier")
        XCTAssertEqual(Set(HealthSampleTypeIdentifier.allCases.map(\.rawValue)).count, 14, "識別字串不得重複")
    }

    func testKinds() {
        XCTAssertEqual(HealthSampleTypeIdentifier.sleepAnalysis.kind, .sleep)
        XCTAssertEqual(HealthSampleTypeIdentifier.workout.kind, .workout)
        XCTAssertTrue(HealthSampleTypeIdentifier.quantityTypes.allSatisfy { $0.kind == .quantity })
    }

    /// 單位在讀取層就釘死，adapter 必須換算成它。
    func testUnitsMatchTheSchema() {
        XCTAssertEqual(HealthSampleTypeIdentifier.stepCount.unit, HealthUnit.count)
        XCTAssertEqual(HealthSampleTypeIdentifier.walkingRunningDistance.unit, HealthUnit.meter)
        XCTAssertEqual(HealthSampleTypeIdentifier.activeEnergyBurned.unit, HealthUnit.kilocalorie)
        XCTAssertEqual(HealthSampleTypeIdentifier.exerciseTime.unit, HealthUnit.minute)
        XCTAssertEqual(HealthSampleTypeIdentifier.heartRate.unit, HealthUnit.countPerMinute)
        XCTAssertEqual(HealthSampleTypeIdentifier.restingHeartRate.unit, HealthUnit.countPerMinute)
        XCTAssertEqual(HealthSampleTypeIdentifier.heartRateVariabilitySDNN.unit, HealthUnit.millisecond)
        XCTAssertEqual(HealthSampleTypeIdentifier.oxygenSaturation.unit, HealthUnit.percent)
        XCTAssertEqual(HealthSampleTypeIdentifier.respiratoryRate.unit, HealthUnit.countPerMinute)
        XCTAssertEqual(HealthSampleTypeIdentifier.vo2Max.unit, HealthUnit.vo2Max)
        XCTAssertEqual(HealthSampleTypeIdentifier.bodyMass.unit, HealthUnit.kilogram)
        XCTAssertEqual(HealthSampleTypeIdentifier.bodyFatPercentage.unit, HealthUnit.percent)
    }

    func testNonQuantityTypesHaveNoUnit() {
        XCTAssertNil(HealthSampleTypeIdentifier.sleepAnalysis.unit)
        XCTAssertNil(HealthSampleTypeIdentifier.workout.unit)
    }

    /// 每一筆樣本都要帶來源名稱，schema 的 sources 與 by_source 靠它。
    func testEverySampleCarriesItsSourceName() {
        let quantity = SampleBuilder.quantity(from: "2026-08-05T08:00:00+08:00", to: "2026-08-05T08:10:00+08:00")
        let sleep = SampleBuilder.sleep(from: "2026-08-05T23:00:00+08:00", to: "2026-08-06T06:00:00+08:00")
        let workout = SampleBuilder.workout(from: "2026-08-05T06:02:00+08:00", to: "2026-08-05T06:49:30+08:00")

        XCTAssertEqual(quantity.sourceName, "Garmin Connect")
        XCTAssertEqual(sleep.sourceName, "Garmin Connect")
        XCTAssertEqual(workout.sourceName, "Garmin Connect")
    }

    func testWorkoutMeasurementsAreOptional() {
        let bare = WorkoutSample(
            type: "yoga",
            start: SampleBuilder.instant("2026-08-05T06:00:00+08:00"),
            end: SampleBuilder.instant("2026-08-05T07:00:00+08:00"),
            sourceName: "iPhone",
            sourceBundleIdentifier: "com.apple.health.0000-DEV"
        )
        XCTAssertNil(bare.distanceMeters, "不是每種運動都有距離")
        XCTAssertNil(bare.averageHeartRate, "不是每次都戴著心率裝置")
    }

    func testSleepStagesCoverTheSchemaFields() {
        XCTAssertEqual(
            Set(SleepStage.allCases.map(\.rawValue)),
            ["in_bed", "awake", "rem", "core", "deep", "unspecified"]
        )
    }
}
