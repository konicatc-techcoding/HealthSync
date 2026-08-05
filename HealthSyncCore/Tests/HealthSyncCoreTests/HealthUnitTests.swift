import XCTest
@testable import HealthSyncCore

/// 單位字串是對外契約的一部分，改動等於改 schema，所以逐字釘死。
final class HealthUnitTests: XCTestCase {
    func testUnitStringsDoNotDrift() {
        XCTAssertEqual(HealthUnit.count, "count")
        XCTAssertEqual(HealthUnit.meter, "m")
        XCTAssertEqual(HealthUnit.kilogram, "kg")
        XCTAssertEqual(HealthUnit.kilocalorie, "kcal")
        XCTAssertEqual(HealthUnit.minute, "min")
        XCTAssertEqual(HealthUnit.countPerMinute, "count/min")
        XCTAssertEqual(HealthUnit.millisecond, "ms")
        XCTAssertEqual(HealthUnit.percent, "%")
        XCTAssertEqual(HealthUnit.vo2Max, "mL/min·kg")
    }

    func testEmptySummariesUseTheContractUnits() {
        XCTAssertEqual(ActivitySummary.empty.steps.unit, HealthUnit.count)
        XCTAssertEqual(ActivitySummary.empty.walkingRunningDistance.unit, HealthUnit.meter)
        XCTAssertEqual(ActivitySummary.empty.activeEnergy.unit, HealthUnit.kilocalorie)
        XCTAssertEqual(ActivitySummary.empty.exerciseMinutes.unit, HealthUnit.minute)
        XCTAssertEqual(HeartSummary.empty.heartRate.unit, HealthUnit.countPerMinute)
        XCTAssertEqual(HeartSummary.empty.hrvSDNN.unit, HealthUnit.millisecond)
        XCTAssertEqual(HeartSummary.empty.bloodOxygen.unit, HealthUnit.percent)
        XCTAssertEqual(HeartSummary.empty.respiratoryRate.unit, HealthUnit.countPerMinute)
        XCTAssertEqual(HeartSummary.empty.vo2Max.unit, HealthUnit.vo2Max)
        XCTAssertEqual(BodySummary.empty.weight.unit, HealthUnit.kilogram)
        XCTAssertEqual(BodySummary.empty.bodyFatPercentage.unit, HealthUnit.percent)
    }

    func testSchemaVersionIsOne() {
        XCTAssertEqual(DailyHealthSnapshot.currentSchemaVersion, "1.0")
        XCTAssertEqual(SyncState.currentSchemaVersion, "1.0")
    }
}
