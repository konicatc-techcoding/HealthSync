import Foundation
import XCTest
@testable import HealthSyncCore

final class ISO8601TimestampTests: XCTestCase {
    func testKeepsTheOriginalOffset() throws {
        let taipei = try XCTUnwrap(ISO8601Timestamp(rawValue: "2026-08-05T21:14:03+08:00"))
        let utc = try XCTUnwrap(ISO8601Timestamp(rawValue: "2026-08-05T13:14:03Z"))
        XCTAssertEqual(taipei.date, utc.date, "兩者是同一個時間點")
        XCTAssertNotEqual(taipei.rawValue, utc.rawValue, "但字串必須各自保留原本的偏移")
    }

    func testFormatsAnInstantInTheGivenTimeZone() {
        let instant = Date(timeIntervalSince1970: 1_785_936_243)
        XCTAssertEqual(
            ISO8601Timestamp(instant, in: TimeZone(identifier: "Asia/Taipei")!).rawValue,
            "2026-08-05T21:24:03+08:00"
        )
        XCTAssertEqual(
            ISO8601Timestamp(instant, in: TimeZone(identifier: "UTC")!).rawValue,
            "2026-08-05T13:24:03Z"
        )
    }

    func testRejectsNonISOStrings() {
        for raw in ["2026-08-05", "not a date", "", "2026-08-05 21:14:03"] {
            XCTAssertNil(ISO8601Timestamp(rawValue: raw), "不該接受 \(raw)")
        }
    }

    func testAcceptsFractionalSeconds() {
        XCTAssertNotNil(ISO8601Timestamp(rawValue: "2026-08-05T21:14:03.250+08:00"))
    }

    func testCodableRoundTripPreservesTheRawString() throws {
        let timestamp = try XCTUnwrap(ISO8601Timestamp(rawValue: "2026-08-05T21:14:03+08:00"))
        let data = try HealthJSON.encode([timestamp])
        XCTAssertEqual(try HealthJSON.decode([ISO8601Timestamp].self, from: data), [timestamp])
    }

    func testDecodingRejectsAnInvalidString() {
        XCTAssertThrowsError(try HealthJSON.decode([ISO8601Timestamp].self, from: Data("[\"nope\"]".utf8)))
    }
}
