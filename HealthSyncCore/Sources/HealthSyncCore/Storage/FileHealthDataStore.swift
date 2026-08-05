import Foundation

/// 以 `FileManager` 實作的儲存層。
///
/// 根目錄由外部注入：正式環境傳 App 的 Documents 目錄，測試傳臨時目錄。
///
/// 是 `actor` 而不是 struct 加鎖：讀取層與同步流程都在背景 task 上跑，
/// 而 `updateSyncState` 是讀改寫，沒有序列化就會掉更新。交給 actor 之後，
/// 誤用會是編譯錯誤，而不是偶發且事後查不出來的資料遺失。
///
/// 每個方法本身不含 `await`，所以單次呼叫在 actor 內是一路跑完的，
/// 不會被別的呼叫插進讀與寫之間。序列化只在同一個實例內成立，
/// 見 `HealthDataStoring` 的保證範圍。
public actor FileHealthDataStore: HealthDataStoring {
    /// 放置 `HealthData/` 的目錄；正式環境是 App 的 Documents。
    public let containerDirectory: URL

    private let timeZone: TimeZone
    private let now: @Sendable () -> Date

    public init(
        containerDirectory: URL,
        timeZone: TimeZone = .current,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.containerDirectory = containerDirectory
        self.timeZone = timeZone
        self.now = now
    }

    /// App 的 Documents 目錄，正式環境用它當 `containerDirectory`。
    ///
    /// - Parameter create: 目錄不存在時是否建立。測試傳 `false`，只解析路徑而不動到真實的 Documents。
    public static func documentsDirectory(create: Bool = true) throws -> URL {
        try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: create)
    }

    // MARK: - 路徑
    //
    // 全部由不可變的 containerDirectory 推導，所以標 nonisolated：
    // 呼叫端不需要為了知道檔案在哪裡而 await。

    public nonisolated var healthDataDirectory: URL {
        containerDirectory.appendingPathComponent("HealthData", isDirectory: true)
    }

    public nonisolated var dailyDirectory: URL {
        healthDataDirectory.appendingPathComponent("Daily", isDirectory: true)
    }

    public nonisolated var metadataDirectory: URL {
        healthDataDirectory.appendingPathComponent("Metadata", isDirectory: true)
    }

    public nonisolated var syncStateURL: URL {
        metadataDirectory.appendingPathComponent("sync_state.json", isDirectory: false)
    }

    public nonisolated var errorLogURL: URL {
        metadataDirectory.appendingPathComponent("error_log.json", isDirectory: false)
    }

    public nonisolated func dailyURL(for date: CalendarDate) -> URL {
        dailyDirectory.appendingPathComponent("\(date).json", isDirectory: false)
    }

    public func prepareDirectories() throws {
        try createDirectoryIfNeeded(dailyDirectory)
        try createDirectoryIfNeeded(metadataDirectory)
    }

    // MARK: - Daily JSON

    public func writeDailySnapshot(_ snapshot: DailyHealthSnapshot) throws {
        // 先排隊再寫檔。兩個寫入各自原子，但合起來不是，所以順序決定了
        // 崩在中間時會壞成什麼樣：反過來寫的話，檔案落地了卻沒進佇列，
        // 那一天就永遠不會被上傳，而且沒有任何地方看得出來。這個順序的
        // 失敗後果是「佇列裡有一天但檔案還不在」，上傳端看得到也救得回來。
        try updateSyncState { state in
            guard !state.pendingUploads.contains(snapshot.date) else { return }
            state.pendingUploads.append(snapshot.date)
            state.pendingUploads.sort()
        }
        try writeAtomically(HealthJSON.encode(snapshot), to: dailyURL(for: snapshot.date))
    }

    public func readDailySnapshot(for date: CalendarDate) throws -> DailyHealthSnapshot? {
        let url = dailyURL(for: date)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try HealthJSON.decode(DailyHealthSnapshot.self, from: Data(contentsOf: url))
    }

    public func storedDailyDates() throws -> [CalendarDate] {
        guard FileManager.default.fileExists(atPath: dailyDirectory.path) else { return [] }
        let names = try FileManager.default.contentsOfDirectory(atPath: dailyDirectory.path)
        return names.compactMap { name in
            // 開頭是點的一律略過：暫存檔與某些檔案系統留下的 `._` 副本都長這樣。
            guard !name.hasPrefix("."), name.hasSuffix(".json") else { return nil }
            return CalendarDate(String(name.dropLast(".json".count)))
        }
        .sorted()
    }

    // MARK: - Sync state

    public func loadSyncState() -> SyncState {
        guard FileManager.default.fileExists(atPath: syncStateURL.path) else { return .initial }
        do {
            return try HealthJSON.decode(SyncState.self, from: Data(contentsOf: syncStateURL))
        } catch {
            // 壞掉的同步狀態可以整份丟掉重建：重跑一次全量同步就會補回來，
            // 為了它讓 App 崩潰完全不划算。
            //
            // 這裡直接呼叫同一個 actor 上的 recordError。兩者都是非 async 的
            // isolated 方法，呼叫不離開 executor，所以不會死鎖。
            recordError(
                category: .storage,
                message: "sync_state.json 無法讀取或解碼，已回退為預設值：\(error)"
            )
            return .initial
        }
    }

    public func writeSyncState(_ state: SyncState) throws {
        try writeAtomically(HealthJSON.encode(state), to: syncStateURL)
    }

    public func updateSyncState(_ mutate: @Sendable (inout SyncState) -> Void) throws {
        var state = loadSyncState()
        mutate(&state)
        try writeSyncState(state)
    }

    public func markUploadCompleted(for date: CalendarDate) throws {
        try updateSyncState { state in
            state.pendingUploads.removeAll { $0 == date }
        }
    }

    // MARK: - Error log

    public func recordError(category: ErrorCategory, message: String) {
        var log = ErrorLog(entries: loadErrorLog())
        log.append(ErrorLogEntry(timestamp: ISO8601Timestamp(now(), in: timeZone), category: category, message: message))
        // 盡力而為：連錯誤紀錄都寫不進去時已經沒有別的地方可以報，
        // 再往外拋只會把呼叫端原本在處理的錯誤蓋掉。
        try? writeAtomically(HealthJSON.encode(log), to: errorLogURL)
    }

    public func loadErrorLog() -> [ErrorLogEntry] {
        guard FileManager.default.fileExists(atPath: errorLogURL.path),
              let data = try? Data(contentsOf: errorLogURL),
              let log = try? HealthJSON.decode(ErrorLog.self, from: data) else {
            // 這裡不記錯誤：記錯誤本身就要讀這份檔案，會無限遞迴。
            // 壞掉的紀錄檔會被下一次寫入整份取代。
            return []
        }
        return log.entries
    }

    // MARK: - 原子寫入

    /// 先寫暫存檔再 rename。
    ///
    /// 直接寫目標檔的話，App 在寫入途中被系統終止會留下半截的 JSON，
    /// 而那份壞檔會被當成正常結果上傳到 Drive 餵給 AI。rename 是原子操作，
    /// 目標檔在任何瞬間看到的都是「完全是舊的」或「完全是新的」。
    private func writeAtomically(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try createDirectoryIfNeeded(directory)

        // 暫存檔放在同一個目錄：跨檔案系統的 rename 不是原子操作。
        let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            try data.write(to: temporary)
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
            } else {
                try FileManager.default.moveItem(at: temporary, to: url)
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw StorageError.atomicWriteFailed(path: url.path, underlying: "\(error)")
        }
    }

    private func createDirectoryIfNeeded(_ directory: URL) throws {
        guard !FileManager.default.fileExists(atPath: directory.path) else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
}
