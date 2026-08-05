import Foundation
import XCTest
@testable import HealthSyncCore

final class FileHealthDataStoreTests: XCTestCase {
    /// 可推進的假時鐘，讓 error log 的時間戳可預測。
    private final class TestClock {
        var now: Date
        init(_ now: Date) { self.now = now }
        func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
    }

    private var root: URL!
    private var clock: TestClock!
    private var store: FileHealthDataStore!

    override func setUpWithError() throws {
        try super.setUpWithError()
        // 每個測試一個獨立的臨時目錄：不碰真實 Documents，測試之間也互不干擾。
        root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("healthsync-store-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        clock = TestClock(Date(timeIntervalSince1970: 1_785_936_243))
        let clock = clock!
        store = FileHealthDataStore(
            containerDirectory: root,
            timeZone: TimeZone(identifier: "Asia/Taipei")!,
            now: { clock.now }
        )
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
        root = nil
        store = nil
        clock = nil
        try super.tearDownWithError()
    }

    // MARK: - 目錄結構

    func testPrepareDirectoriesCreatesTheStructure() throws {
        try store.prepareDirectories()
        XCTAssertTrue(isDirectory(root.appendingPathComponent("HealthData")))
        XCTAssertTrue(isDirectory(root.appendingPathComponent("HealthData/Daily")))
        XCTAssertTrue(isDirectory(root.appendingPathComponent("HealthData/Metadata")))
    }

    func testFilesLandOnTheContractedPaths() throws {
        try store.writeDailySnapshot(SnapshotFixtures.full)
        store.recordError(category: .storage, message: "測試")

        XCTAssertTrue(exists(root.appendingPathComponent("HealthData/Daily/2026-08-05.json")))
        XCTAssertTrue(exists(root.appendingPathComponent("HealthData/Metadata/sync_state.json")))
        XCTAssertTrue(exists(root.appendingPathComponent("HealthData/Metadata/error_log.json")))
    }

    /// 寫入不必先建目錄，缺的會自己補上。
    func testWritingCreatesMissingDirectories() throws {
        XCTAssertFalse(exists(store.dailyDirectory))
        try store.writeDailySnapshot(SnapshotFixtures.full)
        XCTAssertTrue(exists(store.dailyURL(for: SnapshotFixtures.date("2026-08-05"))))
    }

    // MARK: - 原子寫入

    func testWrittenFileIsCompleteAndLeavesNoTemporaries() throws {
        try store.writeDailySnapshot(SnapshotFixtures.full)
        store.recordError(category: .sync, message: "測試")

        let decoded = try store.readDailySnapshot(for: SnapshotFixtures.date("2026-08-05"))
        XCTAssertEqual(decoded, SnapshotFixtures.full)

        for directory in [store.dailyDirectory, store.metadataDirectory] {
            let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            XCTAssertTrue(
                names.allSatisfy { !$0.hasSuffix(".tmp") },
                "殘留暫存檔於 \(directory.lastPathComponent)：\(names)"
            )
        }
    }

    /// rename 之後舊內容一個位元組都不該留下。
    func testWritingTheSameDateTwiceReplacesTheFileEntirely() throws {
        let date = SnapshotFixtures.date("2026-08-05")
        try store.writeDailySnapshot(SnapshotFixtures.full)
        let firstSize = try Data(contentsOf: store.dailyURL(for: date)).count

        let replacement = SnapshotFixtures.emptyDay("2026-08-05")
        try store.writeDailySnapshot(replacement)

        let data = try Data(contentsOf: store.dailyURL(for: date))
        XCTAssertEqual(data, try HealthJSON.encode(replacement))
        XCTAssertNotEqual(data.count, firstSize, "第二次寫入應完全取代第一次，而不是合併")
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("Garmin Connect"))
        XCTAssertEqual(try store.storedDailyDates(), [date], "覆寫不該產生第二個檔案")
    }

    func testReadingAMissingDayReturnsNil() throws {
        XCTAssertNil(try store.readDailySnapshot(for: SnapshotFixtures.date("2026-08-05")))
    }

    // MARK: - Sync state

    func testLoadingSyncStateWithoutAFileReturnsTheDefault() {
        XCTAssertEqual(store.loadSyncState(), SyncState.initial)
        XCTAssertTrue(store.loadErrorLog().isEmpty, "檔案不存在是正常情況，不該記成錯誤")
    }

    func testSyncStateSurvivesAWriteReadCycle() throws {
        try store.writeSyncState(SnapshotFixtures.syncState)
        XCTAssertEqual(store.loadSyncState(), SnapshotFixtures.syncState)
    }

    func testUpdateSyncStateReadsModifiesAndWritesBack() throws {
        try store.writeSyncState(SnapshotFixtures.syncState)
        try store.updateSyncState { $0.failureState.consecutiveFailures += 1 }
        XCTAssertEqual(store.loadSyncState().failureState.consecutiveFailures, 1)
        XCTAssertEqual(store.loadSyncState().anchors, SnapshotFixtures.syncState.anchors, "其他欄位不該被動到")
    }

    /// 壞掉的同步狀態可以整份丟掉重建，不值得讓 App 崩潰。
    func testCorruptSyncStateFallsBackToTheDefaultAndRecordsAnError() throws {
        try store.prepareDirectories()
        try Data("{ 這不是 JSON".utf8).write(to: store.syncStateURL)

        XCTAssertEqual(store.loadSyncState(), SyncState.initial)

        let log = store.loadErrorLog()
        XCTAssertEqual(log.count, 1)
        XCTAssertEqual(log.first?.category, .storage)
        XCTAssertTrue(log.first?.message.contains("sync_state.json") == true)
    }

    func testWritingAfterCorruptionRepairsTheFile() throws {
        try store.prepareDirectories()
        try Data("損毀".utf8).write(to: store.syncStateURL)

        try store.writeDailySnapshot(SnapshotFixtures.full)

        XCTAssertEqual(store.loadSyncState().pendingUploads, [SnapshotFixtures.date("2026-08-05")])
    }

    // MARK: - 待上傳清單

    func testWritingADailySnapshotQueuesThatDateForUpload() throws {
        try store.writeDailySnapshot(SnapshotFixtures.emptyDay("2026-08-05"))
        try store.writeDailySnapshot(SnapshotFixtures.emptyDay("2026-08-04"))

        XCTAssertEqual(
            store.loadSyncState().pendingUploads,
            [SnapshotFixtures.date("2026-08-04"), SnapshotFixtures.date("2026-08-05")]
        )
    }

    func testRewritingTheSameDayDoesNotDuplicateThePendingEntry() throws {
        try store.writeDailySnapshot(SnapshotFixtures.emptyDay("2026-08-05"))
        try store.writeDailySnapshot(SnapshotFixtures.emptyDay("2026-08-05"))
        XCTAssertEqual(store.loadSyncState().pendingUploads, [SnapshotFixtures.date("2026-08-05")])
    }

    func testMarkingAnUploadCompletedRemovesOnlyThatDate() throws {
        try store.writeDailySnapshot(SnapshotFixtures.emptyDay("2026-08-04"))
        try store.writeDailySnapshot(SnapshotFixtures.emptyDay("2026-08-05"))

        try store.markUploadCompleted(for: SnapshotFixtures.date("2026-08-04"))

        XCTAssertEqual(store.loadSyncState().pendingUploads, [SnapshotFixtures.date("2026-08-05")])
    }

    /// 寫檔失敗時日期要留在佇列裡：能被看見、能被救，好過無聲漏掉一天。
    func testAFailedDailyWriteLeavesTheDateQueued() throws {
        try store.prepareDirectories()
        try FileManager.default.removeItem(at: store.dailyDirectory)
        // 在 Daily 該在的位置放一個普通檔案，之後任何寫入都會失敗。
        try Data("不是目錄".utf8).write(to: store.dailyDirectory)

        let date = SnapshotFixtures.date("2026-08-05")
        XCTAssertThrowsError(try store.writeDailySnapshot(SnapshotFixtures.emptyDay("2026-08-05"))) { error in
            guard case StorageError.atomicWriteFailed = error else {
                return XCTFail("預期 atomicWriteFailed，實際是 \(error)")
            }
        }

        XCTAssertEqual(store.loadSyncState().pendingUploads, [date])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.dailyURL(for: date).path))
    }

    /// 排隊發生在寫檔之前，所以佇列裡出現檔案還不存在的日期是合法狀態。
    func testQueueMayContainDatesWithoutAFileYet() throws {
        try store.prepareDirectories()
        try FileManager.default.removeItem(at: store.dailyDirectory)
        try Data("不是目錄".utf8).write(to: store.dailyDirectory)

        XCTAssertThrowsError(try store.writeDailySnapshot(SnapshotFixtures.emptyDay("2026-08-05")))

        let queued = store.loadSyncState().pendingUploads
        XCTAssertEqual(queued, [SnapshotFixtures.date("2026-08-05")])
        XCTAssertThrowsError(try store.storedDailyDates(), "Daily 不是目錄時列出日期應拋錯，而不是假裝空的")
    }

    func testMarkingAnUnknownDateIsHarmless() throws {
        try store.writeDailySnapshot(SnapshotFixtures.emptyDay("2026-08-05"))
        try store.markUploadCompleted(for: SnapshotFixtures.date("2020-01-01"))
        XCTAssertEqual(store.loadSyncState().pendingUploads, [SnapshotFixtures.date("2026-08-05")])
    }

    /// 上傳完成不該連帶把本機檔案刪掉。
    func testMarkingAnUploadCompletedKeepsTheDailyFile() throws {
        try store.writeDailySnapshot(SnapshotFixtures.emptyDay("2026-08-05"))
        try store.markUploadCompleted(for: SnapshotFixtures.date("2026-08-05"))
        XCTAssertEqual(try store.storedDailyDates(), [SnapshotFixtures.date("2026-08-05")])
    }

    // MARK: - Error log

    func testErrorEntriesCarryTimestampCategoryAndMessage() {
        store.recordError(category: .upload, message: "上傳失敗")

        let entry = store.loadErrorLog().first
        XCTAssertEqual(entry?.category, .upload)
        XCTAssertEqual(entry?.message, "上傳失敗")
        XCTAssertEqual(entry?.timestamp.rawValue, "2026-08-05T21:24:03+08:00")
    }

    func testErrorLogKeepsTheMostRecentTwoHundredEntries() {
        for index in 0..<205 {
            store.recordError(category: .sync, message: "entry \(index)")
            clock.advance(1)
        }

        let entries = store.loadErrorLog()
        XCTAssertEqual(entries.count, ErrorLog.maximumEntries)
        XCTAssertEqual(entries.first?.message, "entry 5", "最舊的 5 筆應被丟棄")
        XCTAssertEqual(entries.last?.message, "entry 204")
    }

    func testErrorLogAccumulatesAcrossCalls() {
        store.recordError(category: .storage, message: "第一筆")
        clock.advance(60)
        store.recordError(category: .sync, message: "第二筆")

        XCTAssertEqual(store.loadErrorLog().map(\.message), ["第一筆", "第二筆"])
    }

    /// 損毀的 error log 不該連帶讓記錄錯誤這件事爆掉。
    func testCorruptErrorLogIsReplacedOnTheNextWrite() throws {
        try store.prepareDirectories()
        try Data("不是 JSON".utf8).write(to: store.errorLogURL)

        XCTAssertTrue(store.loadErrorLog().isEmpty)
        store.recordError(category: .storage, message: "之後的紀錄")
        XCTAssertEqual(store.loadErrorLog().map(\.message), ["之後的紀錄"])
    }

    // MARK: - 列出已存在日期

    func testStoredDailyDatesAreListedOldestFirst() throws {
        for day in ["2026-08-05", "2026-07-31", "2026-08-01"] {
            try store.writeDailySnapshot(SnapshotFixtures.emptyDay(day))
        }

        XCTAssertEqual(
            try store.storedDailyDates().map(\.description),
            ["2026-07-31", "2026-08-01", "2026-08-05"]
        )
    }

    func testStoredDailyDatesIgnoresUnrelatedFiles() throws {
        try store.writeDailySnapshot(SnapshotFixtures.emptyDay("2026-08-05"))
        for name in ["notes.txt", "2026-13-40.json", ".2026-08-04.json.tmp", "._2026-08-03.json"] {
            try Data("x".utf8).write(to: store.dailyDirectory.appendingPathComponent(name))
        }

        XCTAssertEqual(try store.storedDailyDates().map(\.description), ["2026-08-05"])
    }

    func testStoredDailyDatesIsEmptyBeforeAnythingIsWritten() throws {
        XCTAssertEqual(try store.storedDailyDates(), [])
    }

    // MARK: - 注入的根目錄

    func testTwoStoresInDifferentDirectoriesDoNotInterfere() throws {
        let otherRoot = root.appendingPathComponent("other", isDirectory: true)
        let clock = clock!
        let other = FileHealthDataStore(containerDirectory: otherRoot, now: { clock.now })

        try store.writeDailySnapshot(SnapshotFixtures.emptyDay("2026-08-05"))

        XCTAssertEqual(try other.storedDailyDates(), [])
        XCTAssertEqual(other.loadSyncState(), SyncState.initial)
        XCTAssertEqual(try store.storedDailyDates(), [SnapshotFixtures.date("2026-08-05")])
    }

    /// 正式環境的根目錄是 Documents。傳 `create: false` 只解析路徑，不動到真實目錄。
    func testDocumentsDirectoryIsResolvable() throws {
        let documents = try FileHealthDataStore.documentsDirectory(create: false)
        XCTAssertTrue(documents.path.hasSuffix("Documents"))
    }

    // MARK: - Helpers

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    private func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        return exists && isDirectory.boolValue
    }
}
