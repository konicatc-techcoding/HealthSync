import Foundation
import XCTest
@testable import HealthSyncCore

final class SyncStateCodingTests: XCTestCase {
    func testFixtureRoundTripsByteForByte() throws {
        let expected = try Fixture.json("sync_state")
        let decoded = try HealthJSON.decode(SyncState.self, from: expected)
        XCTAssertEqual(try HealthJSON.encode(decoded), expected)
    }

    func testFixtureMatchesTheModelBuiltInCode() throws {
        XCTAssertEqual(try HealthJSON.encode(SnapshotFixtures.syncState), try Fixture.json("sync_state"))
    }

    func testDecodedValues() throws {
        let state = try HealthJSON.decode(SyncState.self, from: try Fixture.json("sync_state"))
        XCTAssertEqual(state.schemaVersion, "1.0")
        XCTAssertEqual(state.anchors["HKQuantityTypeIdentifierStepCount"], "YW5jaG9yLXN0ZXBz")
        XCTAssertEqual(state.lastSyncStartedAt?.rawValue, "2026-08-05T21:14:03+08:00")
        XCTAssertEqual(state.lastSuccessfulSyncAt?.rawValue, "2026-08-05T21:14:31+08:00")
        XCTAssertEqual(state.backfillStartDate, CalendarDate(year: 2025, month: 8, day: 5))
        XCTAssertEqual(state.pendingUploads.map(\.description), ["2026-08-04", "2026-08-05"])
        XCTAssertEqual(state.rulesVersion, 2)
        XCTAssertEqual(state.driveFolderID, "drive-folder-1")
        XCTAssertEqual(state.driveFileIDs, ["2026-08-03": "drive-file-0803"])
        XCTAssertEqual(state.failureState.consecutiveFailures, 0)
        XCTAssertNil(state.failureState.lastNotifiedAt)
    }

    /// 舊版檔案沒有後來新增的欄位：解碼不得失敗，缺什麼補預設值
    /// （`rules_version` 缺漏會被同步當成不符、全量重算）。
    func testAFileWithoutNewerFieldsStillDecodes() throws {
        var object = try Fixture.object("sync_state")
        object.removeValue(forKey: "rules_version")
        object.removeValue(forKey: "drive_folder_id")
        object.removeValue(forKey: "drive_file_ids")
        let data = try JSONSerialization.data(withJSONObject: object)

        let state = try HealthJSON.decode(SyncState.self, from: data)
        XCTAssertNil(state.rulesVersion)
        XCTAssertNil(state.driveFolderID)
        XCTAssertEqual(state.driveFileIDs, [:])
    }

    /// 檔案不存在時要有可用的預設值，而且它自己也必須能編碼成完整結構。
    func testInitialStateEncodesEveryFieldWithNulls() throws {
        let data = try HealthJSON.encode(SyncState.initial)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["schema_version"] as? String, "1.0")
        XCTAssertEqual(object["anchors"] as? [String: String], [:])
        XCTAssertEqual(object["pending_uploads"] as? [String], [])
        for key in ["last_sync_started_at", "last_successful_sync_at", "backfill_start_date", "rules_version", "drive_folder_id"] {
            XCTAssertTrue(object[key] is NSNull, "\(key) 應為 null 且不得省略")
        }
        XCTAssertEqual(object["drive_file_ids"] as? [String: String], [:])
        let failure = object["failure_state"] as? [String: Any]
        XCTAssertEqual(failure?["consecutive_failures"] as? Int, 0)
        XCTAssertTrue(failure?["last_notified_at"] is NSNull)
    }

    func testRoundTripThroughTheModel() throws {
        let state = SnapshotFixtures.syncState
        let decoded = try HealthJSON.decode(SyncState.self, from: try HealthJSON.encode(state))
        XCTAssertEqual(decoded, state)
    }

    /// 偏好與同步狀態的生命週期不同，不能混在同一份檔案裡。
    func testSyncStateCarriesNoUserPreferences() throws {
        let object = try Fixture.object("sync_state")
        for key in ["auto_sync", "auto_sync_enabled", "sync_interval", "sync_interval_minutes",
                    "wifi_only", "wifi_only_upload", "source_priority"] {
            XCTAssertNil(object[key], "使用者偏好不該出現在 sync_state.json：\(key)")
        }
    }
}
