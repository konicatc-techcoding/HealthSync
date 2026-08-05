import Foundation
import XCTest
@testable import HealthSyncCore

final class DailyHealthSnapshotCodingTests: XCTestCase {
    // MARK: - Round trip

    func testFullFixtureRoundTripsByteForByte() throws {
        let expected = try Fixture.json("daily_full")
        let decoded = try HealthJSON.decode(DailyHealthSnapshot.self, from: expected)
        XCTAssertEqual(try HealthJSON.encode(decoded), expected)
    }

    func testEmptyFixtureRoundTripsByteForByte() throws {
        let expected = try Fixture.json("daily_empty")
        let decoded = try HealthJSON.decode(DailyHealthSnapshot.self, from: expected)
        XCTAssertEqual(try HealthJSON.encode(decoded), expected)
    }

    func testFixturesMatchTheModelsBuiltInCode() throws {
        XCTAssertEqual(try HealthJSON.encode(SnapshotFixtures.full), try Fixture.json("daily_full"))
        XCTAssertEqual(try HealthJSON.encode(SnapshotFixtures.empty), try Fixture.json("daily_empty"))
    }

    /// 同一份輸入必得同一串位元組，否則無法用「檔案有沒有變」判斷要不要重新上傳。
    func testEncodingIsStableAcrossCalls() throws {
        let snapshot = SnapshotFixtures.full
        XCTAssertEqual(try HealthJSON.encode(snapshot), try HealthJSON.encode(snapshot))
    }

    func testEncodingIsPrettyPrintedAndSorted() throws {
        let text = String(decoding: try HealthJSON.encode(SnapshotFixtures.full), as: UTF8.self)
        XCTAssertTrue(text.contains("\n"), "應該是 pretty printed")
        let topLevelKeys = text
            .split(separator: "\n")
            .compactMap { line -> String? in
                guard line.hasPrefix("  \"") else { return nil }
                return line.split(separator: "\"").dropFirst().first.map(String.init)
            }
        XCTAssertEqual(topLevelKeys, topLevelKeys.sorted(), "頂層欄位應該照字母排序")
    }

    /// 單位字串裡的斜線不該被跳脫成 `count\/min`。
    func testSlashesAreNotEscaped() throws {
        let text = String(decoding: try HealthJSON.encode(SnapshotFixtures.full), as: UTF8.self)
        XCTAssertTrue(text.contains("\"count/min\""))
        XCTAssertFalse(text.contains("\\/"))
    }

    // MARK: - 欄位契約

    func testTopLevelContractFields() throws {
        let object = try Fixture.object("daily_full")
        XCTAssertEqual(object["schema_version"] as? String, "1.0")
        XCTAssertEqual(object["source"] as? String, "Apple Health")
        XCTAssertEqual(object["generated_at"] as? String, "2026-08-05T21:14:03+08:00")
        XCTAssertEqual(object["date"] as? String, "2026-08-05")
        XCTAssertEqual(object["timezone"] as? String, "Asia/Taipei")
        XCTAssertEqual(object["utc_offset_seconds"] as? Int, 28800)
        XCTAssertEqual(object["source_priority"] as? [String], ["Garmin Connect", "iPhone"])
    }

    func testUnitsAreMetricAcrossTheContract() throws {
        let object = try Fixture.object("daily_full")
        let expectedUnits: [[String]: String] = [
            ["activity", "steps", "unit"]: "count",
            ["activity", "walking_running_distance", "unit"]: "m",
            ["activity", "active_energy", "unit"]: "kcal",
            ["activity", "exercise_minutes", "unit"]: "min",
            ["heart", "heart_rate", "unit"]: "count/min",
            ["heart", "resting_heart_rate", "unit"]: "count/min",
            ["heart", "hrv_sdnn", "unit"]: "ms",
            ["heart", "blood_oxygen", "unit"]: "%",
            ["heart", "respiratory_rate", "unit"]: "count/min",
            ["heart", "vo2_max", "unit"]: "mL/min·kg",
            ["body", "weight", "unit"]: "kg",
            ["body", "body_fat_percentage", "unit"]: "%"
        ]
        for (path, unit) in expectedUnits {
            XCTAssertEqual(Self.value(at: path, in: object) as? String, unit, "單位不符：\(path.joined(separator: "."))")
        }
    }

    /// 累加型指標帶 `by_source`，取樣型與單值型只帶 `sources`。
    func testCumulativeMetricsCarryPerSourceSubtotals() throws {
        let object = try Fixture.object("daily_full")
        for name in ["steps", "walking_running_distance", "active_energy", "exercise_minutes"] {
            let metric = Self.value(at: ["activity", name], in: object) as? [String: Any]
            XCTAssertNotNil(metric?["sources"], "\(name) 缺 sources")
            XCTAssertNotNil(metric?["by_source"], "\(name) 缺 by_source")
        }
        let steps = Self.value(at: ["activity", "steps", "by_source"], in: object) as? [[String: Any]]
        XCTAssertEqual(steps?.count, 2)
        XCTAssertEqual(steps?.first?["name"] as? String, "Garmin Connect")
        XCTAssertEqual(steps?.first?["value"] as? Int, 8432)

        let heartRate = Self.value(at: ["heart", "heart_rate"], in: object) as? [String: Any]
        XCTAssertNotNil(heartRate?["sources"])
        XCTAssertNil(heartRate?["by_source"], "取樣型指標不該有 by_source")
    }

    func testSleepIsAttributedToBedtimeDate() throws {
        let object = try Fixture.object("daily_full")
        XCTAssertEqual(Self.value(at: ["sleep", "attribution"], in: object) as? String, "bedtime_date")
        XCTAssertEqual(SleepSummary.empty.attribution, "bedtime_date")
    }

    /// 被竄改的 `attribution` 不該被吃進來：解碼與重新編碼都必須回到 `bedtime_date`。
    func testTamperedAttributionIsIgnoredOnDecodeAndReencode() throws {
        let tampered = String(decoding: try Fixture.json("daily_full"), as: UTF8.self)
            .replacingOccurrences(of: "\"bedtime_date\"", with: "\"wake_date\"")
        XCTAssertTrue(tampered.contains("\"wake_date\""), "測試資料沒被竄改到")

        let decoded = try HealthJSON.decode(DailyHealthSnapshot.self, from: Data(tampered.utf8))
        XCTAssertEqual(decoded.sleep.attribution, "bedtime_date")

        let reencoded = try HealthJSON.encode(decoded)
        XCTAssertEqual(decoded, SnapshotFixtures.full)
        XCTAssertEqual(reencoded, try Fixture.json("daily_full"))
        XCTAssertFalse(String(decoding: reencoded, as: UTF8.self).contains("wake_date"))
    }

    func testWorkoutContract() throws {
        let object = try Fixture.object("daily_full")
        let workout = (object["workouts"] as? [[String: Any]])?.first
        XCTAssertEqual(workout?["type"] as? String, "running")
        XCTAssertEqual(workout?["duration_min"] as? Double, 47.5)
        XCTAssertEqual(workout?["source"] as? String, "Garmin Connect")
        XCTAssertEqual((workout?["distance"] as? [String: Any])?["unit"] as? String, "m")
        XCTAssertEqual((workout?["max_heart_rate"] as? [String: Any])?["unit"] as? String, "count/min")
    }

    // MARK: - 缺資料的表示法

    /// 沒有資料的一天，欄位一個都不能少，結構要跟有資料的那天完全一樣。
    func testEmptyDayKeepsTheSameFieldStructure() throws {
        let full = try Fixture.object("daily_full")
        let empty = try Fixture.object("daily_empty")
        Self.assertSameKeyStructure(full, empty)
    }

    func testMissingValuesAreNullNeverZeroAndNeverOmitted() throws {
        let object = try Fixture.object("daily_empty")
        let nullablePaths: [[String]] = [
            ["activity", "steps", "value"],
            ["activity", "walking_running_distance", "value"],
            ["activity", "active_energy", "value"],
            ["activity", "exercise_minutes", "value"],
            ["heart", "heart_rate", "avg"],
            ["heart", "heart_rate", "sample_count"],
            ["heart", "resting_heart_rate", "value"],
            ["heart", "vo2_max", "value"],
            ["sleep", "start"],
            ["sleep", "end"],
            ["sleep", "asleep_min"],
            ["sleep", "stages_min", "deep"],
            ["body", "weight", "value"],
            ["body", "body_fat_percentage", "value"]
        ]
        for path in nullablePaths {
            let value = Self.value(at: path, in: object)
            XCTAssertNotNil(value, "欄位被省略了：\(path.joined(separator: "."))")
            XCTAssertTrue(value is NSNull, "應為 null 而非 \(value ?? "nil")：\(path.joined(separator: "."))")
        }
    }

    /// 可能整年都沒有的欄位，在兩份 fixture 裡都必須存在。
    func testOptionalMetricsExistInBothFixtures() throws {
        for name in ["daily_full", "daily_empty"] {
            let object = try Fixture.object(name)
            XCTAssertNotNil(
                Self.value(at: ["body", "body_fat_percentage", "value"], in: object),
                "\(name) 缺 body_fat_percentage.value"
            )
            XCTAssertNotNil(
                Self.value(at: ["heart", "vo2_max", "value"], in: object),
                "\(name) 缺 vo2_max.value"
            )
        }
    }

    // MARK: - Helpers

    private static func value(at path: [String], in object: [String: Any]) -> Any? {
        var current: Any? = object
        for key in path {
            guard let dictionary = current as? [String: Any], let next = dictionary[key] else { return nil }
            current = next
        }
        return current
    }

    private static func assertSameKeyStructure(
        _ lhs: Any,
        _ rhs: Any,
        path: String = "(root)",
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard let left = lhs as? [String: Any], let right = rhs as? [String: Any] else { return }
        XCTAssertEqual(Set(left.keys), Set(right.keys), "欄位結構不同：\(path)", file: file, line: line)
        for (key, value) in left {
            guard let counterpart = right[key] else { continue }
            assertSameKeyStructure(value, counterpart, path: "\(path).\(key)", file: file, line: line)
        }
    }
}
