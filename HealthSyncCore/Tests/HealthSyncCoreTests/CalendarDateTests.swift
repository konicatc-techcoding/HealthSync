import Foundation
import XCTest
@testable import HealthSyncCore

final class CalendarDateTests: XCTestCase {
    func testParsesValidDates() {
        let date = CalendarDate("2026-08-05")
        XCTAssertEqual(date?.year, 2026)
        XCTAssertEqual(date?.month, 8)
        XCTAssertEqual(date?.day, 5)
        XCTAssertEqual(date?.description, "2026-08-05")
    }

    func testRejectsMalformedOrImpossibleDates() {
        for raw in ["2026-8-5", "2026/08/05", "20260805", "2026-13-01", "2026-02-30", "2026-00-10", "", "abcd-ef-gh"] {
            XCTAssertNil(CalendarDate(raw), "不該接受 \(raw)")
        }
    }

    func testLeapDay() {
        XCTAssertNotNil(CalendarDate("2024-02-29"))
        XCTAssertNil(CalendarDate("2026-02-29"))
        XCTAssertNil(CalendarDate("1900-02-29"))
        XCTAssertNotNil(CalendarDate("2000-02-29"))
    }

    func testZeroPadding() {
        XCTAssertEqual(CalendarDate(year: 2026, month: 1, day: 2)?.description, "2026-01-02")
    }

    func testOrdering() throws {
        let earlier = try XCTUnwrap(CalendarDate("2026-08-04"))
        let later = try XCTUnwrap(CalendarDate("2026-08-05"))
        let nextMonth = try XCTUnwrap(CalendarDate("2026-09-01"))
        XCTAssertLessThan(earlier, later)
        XCTAssertLessThan(later, nextMonth)
        XCTAssertEqual([nextMonth, earlier, later].sorted(), [earlier, later, nextMonth])
    }

    /// 「哪一天」取決於時區：同一個時間點在台北是 8/5，在 UTC 還是 8/4。
    func testDerivingTheDayFromAnInstantUsesTheGivenTimeZone() throws {
        let instant = try XCTUnwrap(ISO8601Timestamp(rawValue: "2026-08-05T00:30:00+08:00")?.date)
        XCTAssertEqual(
            CalendarDate(instant, in: TimeZone(identifier: "Asia/Taipei")!).description,
            "2026-08-05"
        )
        XCTAssertEqual(
            CalendarDate(instant, in: TimeZone(identifier: "UTC")!).description,
            "2026-08-04"
        )
    }

    func testStartOfDay() throws {
        let date = try XCTUnwrap(CalendarDate("2026-08-05"))
        let taipei = TimeZone(identifier: "Asia/Taipei")!
        let start = try XCTUnwrap(date.startOfDay(in: taipei))
        XCTAssertEqual(ISO8601Timestamp(start, in: taipei).rawValue, "2026-08-05T00:00:00+08:00")
    }

    func testCodableUsesTheStringForm() throws {
        let date = try XCTUnwrap(CalendarDate("2026-08-05"))
        let data = try HealthJSON.encode([date])
        XCTAssertEqual(String(decoding: data, as: UTF8.self).contains("\"2026-08-05\""), true)
        XCTAssertEqual(try HealthJSON.decode([CalendarDate].self, from: data), [date])
    }

    func testDecodingRejectsAnInvalidString() {
        let data = Data("[\"2026-13-40\"]".utf8)
        XCTAssertThrowsError(try HealthJSON.decode([CalendarDate].self, from: data))
    }
}
