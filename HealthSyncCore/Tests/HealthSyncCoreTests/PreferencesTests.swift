import XCTest
@testable import HealthSyncCore

@MainActor
final class PreferencesTests: XCTestCase {
    /// 釘住出廠優先序（HEA-15 AC-8）：詞彙必須是彙整器的角色名，
    /// Garmin 在前——換了值等於換了所有新使用者的去重結果。
    func testFactorySourcePriorityIsPinned() {
        XCTAssertEqual(PreferencesDefaults.sourcePriority, ["Garmin Connect", "iPhone"])
    }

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

    // MARK: - 快照

    func testSnapshotCapturesEveryPreference() {
        let store = InMemoryPreferencesStore(
            isAutomaticSyncEnabled: false,
            syncIntervalMinutes: 15,
            isWiFiOnlyUploadEnabled: false,
            sourcePriority: ["Garmin Connect"]
        )

        let snapshot = store.snapshot()
        XCTAssertFalse(snapshot.isAutomaticSyncEnabled)
        XCTAssertEqual(snapshot.syncIntervalMinutes, 15)
        XCTAssertFalse(snapshot.isWiFiOnlyUploadEnabled)
        XCTAssertEqual(snapshot.sourcePriority, ["Garmin Connect"])
    }

    /// 快照是不可變的：之後改 store 不會回頭影響已經發出去的那一份。
    func testSnapshotDoesNotTrackLaterEdits() {
        let store = InMemoryPreferencesStore(syncIntervalMinutes: 60)
        let snapshot = store.snapshot()

        store.syncIntervalMinutes = 5

        XCTAssertEqual(snapshot.syncIntervalMinutes, 60)
        XCTAssertEqual(store.snapshot().syncIntervalMinutes, 5)
    }

    /// 背景工作拿的是快照，所以它必須跨得過 isolation domain。
    func testSnapshotCrossesIsolationDomains() async {
        let snapshot = InMemoryPreferencesStore(sourcePriority: ["iPhone"]).snapshot()

        let received = await Task.detached { snapshot }.value

        XCTAssertEqual(received, snapshot)
        XCTAssertEqual(received.sourcePriority, ["iPhone"])
    }

    func testSnapshotDefaultsMatchTheFactoryValues() {
        XCTAssertEqual(PreferencesSnapshot.defaults, InMemoryPreferencesStore().snapshot())
    }

    func testAStoreCanBeSeededFromASnapshot() {
        let snapshot = PreferencesSnapshot(
            isAutomaticSyncEnabled: false,
            syncIntervalMinutes: 15,
            isWiFiOnlyUploadEnabled: false,
            sourcePriority: ["Garmin Connect"]
        )

        XCTAssertEqual(InMemoryPreferencesStore(snapshot).snapshot(), snapshot)
    }
}
