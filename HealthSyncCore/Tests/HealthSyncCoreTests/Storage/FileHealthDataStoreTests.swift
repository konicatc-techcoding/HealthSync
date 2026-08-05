import Foundation
import XCTest
@testable import HealthSyncCore

/// 可推進的假時鐘，讓 error log 的時間戳可預測。
///
/// store 的 `now` 是 `@Sendable`，時鐘會被帶進 actor，所以這裡自己上鎖；
/// `@unchecked` 在這是有憑有據的，不是把檢查關掉了事。
private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date

    init(_ value: Date) { self.value = value }

    var now: Date {
        lock.withLock { value }
    }

    func advance(_ seconds: TimeInterval) {
        lock.withLock { value = value.addingTimeInterval(seconds) }
    }
}

final class FileHealthDataStoreTests: XCTestCase {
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

    func testPrepareDirectoriesCreatesTheStructure() async throws {
        try await store.prepareDirectories()
        XCTAssertTrue(isDirectory(root.appendingPathComponent("HealthData")))
        XCTAssertTrue(isDirectory(root.appendingPathComponent("HealthData/Daily")))
        XCTAssertTrue(isDirectory(root.appendingPathComponent("HealthData/Metadata")))
    }

    func testFilesLandOnTheContractedPaths() async throws {
        try await store.writeDailySnapshot(SnapshotFixtures.full)
        await store.recordError(category: .storage, message: "測試")

        XCTAssertTrue(exists(root.appendingPathComponent("HealthData/Daily/2026-08-05.json")))
        XCTAssertTrue(exists(root.appendingPathComponent("HealthData/Metadata/sync_state.json")))
        XCTAssertTrue(exists(root.appendingPathComponent("HealthData/Metadata/error_log.json")))
    }

    /// 寫入不必先建目錄，缺的會自己補上。
    func testWritingCreatesMissingDirectories() async throws {
        XCTAssertFalse(exists(store.dailyDirectory))
        try await store.writeDailySnapshot(SnapshotFixtures.full)
        XCTAssertTrue(exists(store.dailyURL(for: SnapshotFixtures.date("2026-08-05"))))
    }

    // MARK: - 原子寫入

    func testWrittenFileIsCompleteAndLeavesNoTemporaries() async throws {
        try await store.writeDailySnapshot(SnapshotFixtures.full)
        await store.recordError(category: .sync, message: "測試")

        let decoded = try await store.readDailySnapshot(for: SnapshotFixtures.date("2026-08-05"))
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
    func testWritingTheSameDateTwiceReplacesTheFileEntirely() async throws {
        let date = SnapshotFixtures.date("2026-08-05")
        try await store.writeDailySnapshot(SnapshotFixtures.full)
        let firstSize = try Data(contentsOf: store.dailyURL(for: date)).count

        let replacement = SnapshotFixtures.emptyDay("2026-08-05")
        try await store.writeDailySnapshot(replacement)

        let data = try Data(contentsOf: store.dailyURL(for: date))
        XCTAssertEqual(data, try HealthJSON.encode(replacement))
        XCTAssertNotEqual(data.count, firstSize, "第二次寫入應完全取代第一次，而不是合併")
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("Garmin Connect"))
        let dates = try await store.storedDailyDates()
        XCTAssertEqual(dates, [date], "覆寫不該產生第二個檔案")
    }

    func testReadingAMissingDayReturnsNil() async throws {
        let snapshot = try await store.readDailySnapshot(for: SnapshotFixtures.date("2026-08-05"))
        XCTAssertNil(snapshot)
    }

    // MARK: - Sync state

    func testLoadingSyncStateWithoutAFileReturnsTheDefault() async {
        let state = await store.loadSyncState()
        XCTAssertEqual(state, SyncState.initial)
        let log = await store.loadErrorLog()
        XCTAssertTrue(log.isEmpty, "檔案不存在是正常情況，不該記成錯誤")
    }

    func testSyncStateSurvivesAWriteReadCycle() async throws {
        try await store.writeSyncState(SnapshotFixtures.syncState)
        let state = await store.loadSyncState()
        XCTAssertEqual(state, SnapshotFixtures.syncState)
    }

    func testUpdateSyncStateReadsModifiesAndWritesBack() async throws {
        try await store.writeSyncState(SnapshotFixtures.syncState)
        try await store.updateSyncState { $0.failureState.consecutiveFailures += 1 }

        let state = await store.loadSyncState()
        XCTAssertEqual(state.failureState.consecutiveFailures, 1)
        XCTAssertEqual(state.anchors, SnapshotFixtures.syncState.anchors, "其他欄位不該被動到")
    }

    /// 壞掉的同步狀態可以整份丟掉重建，不值得讓 App 崩潰。
    /// 這條同時證明 actor 內部的 recordError 自我呼叫不會死鎖。
    func testCorruptSyncStateFallsBackToTheDefaultAndRecordsAnError() async throws {
        try await store.prepareDirectories()
        try Data("{ 這不是 JSON".utf8).write(to: store.syncStateURL)

        let state = await store.loadSyncState()
        XCTAssertEqual(state, SyncState.initial)

        let log = await store.loadErrorLog()
        XCTAssertEqual(log.count, 1)
        XCTAssertEqual(log.first?.category, .storage)
        XCTAssertTrue(log.first?.message.contains("sync_state.json") == true)
    }

    func testWritingAfterCorruptionRepairsTheFile() async throws {
        try await store.prepareDirectories()
        try Data("損毀".utf8).write(to: store.syncStateURL)

        try await store.writeDailySnapshot(SnapshotFixtures.full)

        let state = await store.loadSyncState()
        XCTAssertEqual(state.pendingUploads, [SnapshotFixtures.date("2026-08-05")])
    }

    // MARK: - 待上傳清單

    func testWritingADailySnapshotQueuesThatDateForUpload() async throws {
        try await store.writeDailySnapshot(SnapshotFixtures.emptyDay("2026-08-05"))
        try await store.writeDailySnapshot(SnapshotFixtures.emptyDay("2026-08-04"))

        let state = await store.loadSyncState()
        XCTAssertEqual(
            state.pendingUploads,
            [SnapshotFixtures.date("2026-08-04"), SnapshotFixtures.date("2026-08-05")]
        )
    }

    func testRewritingTheSameDayDoesNotDuplicateThePendingEntry() async throws {
        try await store.writeDailySnapshot(SnapshotFixtures.emptyDay("2026-08-05"))
        try await store.writeDailySnapshot(SnapshotFixtures.emptyDay("2026-08-05"))

        let state = await store.loadSyncState()
        XCTAssertEqual(state.pendingUploads, [SnapshotFixtures.date("2026-08-05")])
    }

    func testMarkingAnUploadCompletedRemovesOnlyThatDate() async throws {
        try await store.writeDailySnapshot(SnapshotFixtures.emptyDay("2026-08-04"))
        try await store.writeDailySnapshot(SnapshotFixtures.emptyDay("2026-08-05"))

        try await store.markUploadCompleted(for: SnapshotFixtures.date("2026-08-04"))

        let state = await store.loadSyncState()
        XCTAssertEqual(state.pendingUploads, [SnapshotFixtures.date("2026-08-05")])
    }

    /// 寫檔失敗時日期要留在佇列裡：能被看見、能被救，好過無聲漏掉一天。
    func testAFailedDailyWriteLeavesTheDateQueued() async throws {
        try await makeDailyDirectoryUnwritable()

        let date = SnapshotFixtures.date("2026-08-05")
        do {
            try await store.writeDailySnapshot(SnapshotFixtures.emptyDay("2026-08-05"))
            XCTFail("預期寫入失敗")
        } catch StorageError.atomicWriteFailed {
            // 預期的錯誤
        }

        let state = await store.loadSyncState()
        XCTAssertEqual(state.pendingUploads, [date])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.dailyURL(for: date).path))
    }

    /// 排隊發生在寫檔之前，所以佇列裡出現檔案還不存在的日期是合法狀態。
    func testQueueMayContainDatesWithoutAFileYet() async throws {
        try await makeDailyDirectoryUnwritable()

        do {
            try await store.writeDailySnapshot(SnapshotFixtures.emptyDay("2026-08-05"))
            XCTFail("預期寫入失敗")
        } catch {
            // 預期的錯誤
        }

        let state = await store.loadSyncState()
        XCTAssertEqual(state.pendingUploads, [SnapshotFixtures.date("2026-08-05")])

        do {
            _ = try await store.storedDailyDates()
            XCTFail("Daily 不是目錄時列出日期應拋錯，而不是假裝空的")
        } catch {
            // 預期的錯誤
        }
    }

    func testMarkingAnUnknownDateIsHarmless() async throws {
        try await store.writeDailySnapshot(SnapshotFixtures.emptyDay("2026-08-05"))
        try await store.markUploadCompleted(for: SnapshotFixtures.date("2020-01-01"))

        let state = await store.loadSyncState()
        XCTAssertEqual(state.pendingUploads, [SnapshotFixtures.date("2026-08-05")])
    }

    /// 上傳完成不該連帶把本機檔案刪掉。
    func testMarkingAnUploadCompletedKeepsTheDailyFile() async throws {
        try await store.writeDailySnapshot(SnapshotFixtures.emptyDay("2026-08-05"))
        try await store.markUploadCompleted(for: SnapshotFixtures.date("2026-08-05"))

        let dates = try await store.storedDailyDates()
        XCTAssertEqual(dates, [SnapshotFixtures.date("2026-08-05")])
    }

    // MARK: - 跨 isolation domain

    /// 這條測試在改成 actor 之前無法編譯：store 帶不進 detached task。
    func testUsableFromADetachedTask() async throws {
        let store = store!
        let date = SnapshotFixtures.date("2026-08-05")

        try await Task.detached {
            try await store.writeDailySnapshot(SnapshotFixtures.emptyDay("2026-08-05"))
        }.value

        let snapshot = try await Task.detached {
            try await store.readDailySnapshot(for: date)
        }.value

        XCTAssertEqual(snapshot, SnapshotFixtures.emptyDay("2026-08-05"))
        let state = await store.loadSyncState()
        XCTAssertEqual(state.pendingUploads, [date])
    }

    /// 讀改寫是不可分割的，所以並行的寫入與退佇列不會互相蓋掉。
    func testConcurrentWritesAndCompletionsDoNotLoseUpdates() async throws {
        let store = store!
        let firstBatch = (1...10).map { String(format: "2026-08-%02d", $0) }

        try await withThrowingTaskGroup(of: Void.self) { group in
            for day in firstBatch {
                group.addTask { try await store.writeDailySnapshot(SnapshotFixtures.emptyDay(day)) }
            }
            try await group.waitForAll()
        }

        let queued = await store.loadSyncState().pendingUploads
        XCTAssertEqual(queued.map(\.description), firstBatch, "十筆並行寫入一筆都不該掉")

        // 第二輪：一邊退佇列一邊寫新的一天。每個操作碰的日期都不同，
        // 所以不論交錯順序如何，最終集合都是唯一解。
        let completed = Array(firstBatch.prefix(5))
        let secondBatch = (11...15).map { String(format: "2026-08-%02d", $0) }

        try await withThrowingTaskGroup(of: Void.self) { group in
            for day in completed {
                group.addTask { try await store.markUploadCompleted(for: SnapshotFixtures.date(day)) }
            }
            for day in secondBatch {
                group.addTask { try await store.writeDailySnapshot(SnapshotFixtures.emptyDay(day)) }
            }
            try await group.waitForAll()
        }

        let expected = (Array(firstBatch.dropFirst(5)) + secondBatch).sorted()
        let final = await store.loadSyncState().pendingUploads
        XCTAssertEqual(final.map(\.description), expected)
    }

    // MARK: - Error log

    func testErrorEntriesCarryTimestampCategoryAndMessage() async {
        await store.recordError(category: .upload, message: "上傳失敗")

        let entry = await store.loadErrorLog().first
        XCTAssertEqual(entry?.category, .upload)
        XCTAssertEqual(entry?.message, "上傳失敗")
        XCTAssertEqual(entry?.timestamp.rawValue, "2026-08-05T21:24:03+08:00")
    }

    func testErrorLogKeepsTheMostRecentTwoHundredEntries() async {
        for index in 0..<205 {
            await store.recordError(category: .sync, message: "entry \(index)")
            clock.advance(1)
        }

        let entries = await store.loadErrorLog()
        XCTAssertEqual(entries.count, ErrorLog.maximumEntries)
        XCTAssertEqual(entries.first?.message, "entry 5", "最舊的 5 筆應被丟棄")
        XCTAssertEqual(entries.last?.message, "entry 204")
    }

    func testErrorLogAccumulatesAcrossCalls() async {
        await store.recordError(category: .storage, message: "第一筆")
        clock.advance(60)
        await store.recordError(category: .sync, message: "第二筆")

        let entries = await store.loadErrorLog()
        XCTAssertEqual(entries.map(\.message), ["第一筆", "第二筆"])
    }

    /// 損毀的 error log 不該連帶讓記錄錯誤這件事爆掉。
    func testCorruptErrorLogIsReplacedOnTheNextWrite() async throws {
        try await store.prepareDirectories()
        try Data("不是 JSON".utf8).write(to: store.errorLogURL)

        let before = await store.loadErrorLog()
        XCTAssertTrue(before.isEmpty)

        await store.recordError(category: .storage, message: "之後的紀錄")

        let after = await store.loadErrorLog()
        XCTAssertEqual(after.map(\.message), ["之後的紀錄"])
    }

    // MARK: - 列出已存在日期

    func testStoredDailyDatesAreListedOldestFirst() async throws {
        for day in ["2026-08-05", "2026-07-31", "2026-08-01"] {
            try await store.writeDailySnapshot(SnapshotFixtures.emptyDay(day))
        }

        let dates = try await store.storedDailyDates()
        XCTAssertEqual(dates.map(\.description), ["2026-07-31", "2026-08-01", "2026-08-05"])
    }

    func testStoredDailyDatesIgnoresUnrelatedFiles() async throws {
        try await store.writeDailySnapshot(SnapshotFixtures.emptyDay("2026-08-05"))
        for name in ["notes.txt", "2026-13-40.json", ".2026-08-04.json.tmp", "._2026-08-03.json"] {
            try Data("x".utf8).write(to: store.dailyDirectory.appendingPathComponent(name))
        }

        let dates = try await store.storedDailyDates()
        XCTAssertEqual(dates.map(\.description), ["2026-08-05"])
    }

    func testStoredDailyDatesIsEmptyBeforeAnythingIsWritten() async throws {
        let dates = try await store.storedDailyDates()
        XCTAssertEqual(dates, [])
    }

    // MARK: - 注入的根目錄

    func testTwoStoresInDifferentDirectoriesDoNotInterfere() async throws {
        let otherRoot = root.appendingPathComponent("other", isDirectory: true)
        let clock = clock!
        let other = FileHealthDataStore(containerDirectory: otherRoot, now: { clock.now })

        try await store.writeDailySnapshot(SnapshotFixtures.emptyDay("2026-08-05"))

        let otherDates = try await other.storedDailyDates()
        XCTAssertEqual(otherDates, [])
        let otherState = await other.loadSyncState()
        XCTAssertEqual(otherState, SyncState.initial)

        let dates = try await store.storedDailyDates()
        XCTAssertEqual(dates, [SnapshotFixtures.date("2026-08-05")])
    }

    /// 正式環境的根目錄是 Documents。傳 `create: false` 只解析路徑，不動到真實目錄。
    func testDocumentsDirectoryIsResolvable() throws {
        let documents = try FileHealthDataStore.documentsDirectory(create: false)
        XCTAssertTrue(documents.path.hasSuffix("Documents"))
    }

    // MARK: - Helpers

    /// 在 Daily 該在的位置放一個普通檔案，之後任何寫入都會失敗。
    private func makeDailyDirectoryUnwritable() async throws {
        try await store.prepareDirectories()
        try FileManager.default.removeItem(at: store.dailyDirectory)
        try Data("不是目錄".utf8).write(to: store.dailyDirectory)
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    private func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        return exists && isDirectory.boolValue
    }
}
