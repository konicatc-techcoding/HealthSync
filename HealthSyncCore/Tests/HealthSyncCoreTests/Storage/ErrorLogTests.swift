import Foundation
import XCTest
@testable import HealthSyncCore

final class ErrorLogTests: XCTestCase {
    private func entry(_ message: String) -> ErrorLogEntry {
        ErrorLogEntry(
            timestamp: SnapshotFixtures.timestamp("2026-08-05T21:14:03+08:00"),
            category: .storage,
            message: message
        )
    }

    func testAppendDropsTheOldestBeyondTheCap() {
        var log = ErrorLog()
        for index in 0..<(ErrorLog.maximumEntries + 3) {
            log.append(entry("entry \(index)"))
        }

        XCTAssertEqual(log.entries.count, ErrorLog.maximumEntries)
        XCTAssertEqual(log.entries.first?.message, "entry 3")
        XCTAssertEqual(log.entries.last?.message, "entry \(ErrorLog.maximumEntries + 2)")
    }

    func testCapIsTwoHundred() {
        XCTAssertEqual(ErrorLog.maximumEntries, 200)
    }

    func testCodingUsesSnakeCaseAndKeepsOrder() throws {
        var log = ErrorLog()
        log.append(entry("第一筆"))
        log.append(entry("第二筆"))

        let data = try HealthJSON.encode(log)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["schema_version"] as? String, "1.0")
        XCTAssertEqual((object["entries"] as? [[String: Any]])?.count, 2)

        let decoded = try HealthJSON.decode(ErrorLog.self, from: data)
        XCTAssertEqual(decoded, log)
        XCTAssertEqual(decoded.entries.map(\.message), ["第一筆", "第二筆"])
    }

    /// 分類是開放字串，讀到不認識的值只該是未知分類，而不是整份檔案解不開。
    func testUnknownCategoryDecodesInsteadOfFailing() throws {
        let json = """
        {"schema_version":"1.0","entries":[{"category":"quota","message":"m","timestamp":"2026-08-05T21:14:03+08:00"}]}
        """
        let decoded = try HealthJSON.decode(ErrorLog.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.entries.first?.category, ErrorCategory(rawValue: "quota"))
    }

    func testCategoryEncodesAsABareString() throws {
        let data = try HealthJSON.encode([ErrorCategory.upload])
        XCTAssertEqual(String(decoding: data, as: UTF8.self).contains("\"upload\""), true)
    }
}
