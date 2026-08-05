import XCTest
@testable import HealthSyncCore

final class PreferencesTests: XCTestCase {
    func testDefaults() {
        let store = InMemoryPreferencesStore()
        XCTAssertEqual(store.isAutomaticSyncEnabled, PreferencesDefaults.isAutomaticSyncEnabled)
        XCTAssertEqual(store.syncIntervalMinutes, PreferencesDefaults.syncIntervalMinutes)
        XCTAssertEqual(store.isWiFiOnlyUploadEnabled, PreferencesDefaults.isWiFiOnlyUploadEnabled)
        XCTAssertEqual(store.sourcePriority, PreferencesDefaults.sourcePriority)
    }

    func testValuesSurviveWrites() {
        let store = InMemoryPreferencesStore()
        store.isAutomaticSyncEnabled = false
        store.syncIntervalMinutes = 180
        store.isWiFiOnlyUploadEnabled = false
        store.sourcePriority = ["Garmin Connect", "iPhone"]

        XCTAssertFalse(store.isAutomaticSyncEnabled)
        XCTAssertEqual(store.syncIntervalMinutes, 180)
        XCTAssertFalse(store.isWiFiOnlyUploadEnabled)
        XCTAssertEqual(store.sourcePriority, ["Garmin Connect", "iPhone"])
    }

    /// Core 只認 protocol，所以任何實作都能注入。
    func testUsableThroughTheProtocol() {
        let store: any PreferencesStoring = InMemoryPreferencesStore(sourcePriority: ["iPhone"])
        XCTAssertEqual(store.sourcePriority, ["iPhone"])
        store.syncIntervalMinutes = 30
        XCTAssertEqual(store.syncIntervalMinutes, 30)
    }

    func testInitialValuesCanBeSeeded() {
        let store = InMemoryPreferencesStore(
            isAutomaticSyncEnabled: false,
            syncIntervalMinutes: 15,
            isWiFiOnlyUploadEnabled: false,
            sourcePriority: ["Garmin Connect"]
        )
        XCTAssertFalse(store.isAutomaticSyncEnabled)
        XCTAssertEqual(store.syncIntervalMinutes, 15)
        XCTAssertFalse(store.isWiFiOnlyUploadEnabled)
        XCTAssertEqual(store.sourcePriority, ["Garmin Connect"])
    }
}
