import XCTest
@testable import HealthSyncCore

final class HealthSyncCoreTests: XCTestCase {
    func testVersionIsNotEmpty() {
        XCTAssertFalse(HealthSyncCore.version.isEmpty)
    }
}
