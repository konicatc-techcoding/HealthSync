import Foundation

/// 以 `FileManager` 實作的儲存層。
///
/// 根目錄由外部注入：正式環境傳 App 的 Documents 目錄，測試傳臨時目錄。
public struct FileHealthDataStore: HealthDataStoring {
    /// 放置 `HealthData/` 的目錄；正式環境是 App 的 Documents。
    public let containerDirectory: URL

    private let fileManager: FileManager
    private let timeZone: TimeZone
    private let now: () -> Date

    public init(
        containerDirectory: URL,
        fileManager: FileManager = .default,
        timeZone: TimeZone = .current,
        now: @escaping () -> Date = Date.init
    ) {
        self.containerDirectory = containerDirectory
        self.fileManager = fileManager
        self.timeZone = timeZone
        self.now = now
    }

    /// App 的 Documents 目錄，正式環境用它當 `containerDirectory`。
    ///
    /// - Parameter create: 目錄不存在時是否建立。測試傳 `false`，只解析路徑而不動到真實的 Documents。
    public static func documentsDirectory(fileManager: FileManager = .default, create: Bool = true) throws -> URL {
        try fileManager.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: create)
    }

    // MARK: - 路徑

    public var healthDataDirectory: URL {
        containerDirectory.appendingPathComponent("HealthData", isDirectory: true)
    }

    public var dailyDirectory: URL {
        healthDataDirectory.appendingPathComponent("Daily", isDirectory: true)
    }

    public var metadataDirectory: URL {
        healthDataDirectory.appendingPathComponent("Metadata", isDirectory: true)
    }

    public var syncStateURL: URL {
        metadataDirectory.appendingPathComponent("sync_state.json", isDirectory: false)
    }

    public var errorLogURL: URL {
        metadataDirectory.appendingPathComponent("error_log.json", isDirectory: false)
    }

    public func dailyURL(for date: CalendarDate) -> URL {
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
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        return try HealthJSON.decode(DailyHealthSnapshot.self, from: Data(contentsOf: url))
    }

    public func storedDailyDates() throws -> [CalendarDate] {
        guard fileManager.fileExists(atPath: dailyDirectory.path) else { return [] }
        let names = try fileManager.contentsOfDirectory(atPath: dailyDirectory.path)
        return names.compactMap { name in
            // 開頭是點的一律略過：暫存檔與某些檔案系統留下的 `._` 副本都長這樣。
            guard !name.hasPrefix("."), name.hasSuffix(".json") else { return nil }
            return CalendarDate(String(name.dropLast(".json".count)))
        }
        .sorted()
    }

    // MARK: - Sync state

    public func loadSyncState() -> SyncState {
        guard fileManager.fileExists(atPath: syncStateURL.path) else { return .initial }
        do {
            return try HealthJSON.decode(SyncState.self, from: Data(contentsOf: syncStateURL))
        } catch {
            // 壞掉的同步狀態可以整份丟掉重建：重跑一次全量同步就會補回來，
            // 為了它讓 App 崩潰完全不划算。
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

    public func updateSyncState(_ mutate: (inout SyncState) -> Void) throws {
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
        guard fileManager.fileExists(atPath: errorLogURL.path),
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
            if fileManager.fileExists(atPath: url.path) {
                _ = try fileManager.replaceItemAt(url, withItemAt: temporary)
            } else {
                try fileManager.moveItem(at: temporary, to: url)
            }
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw StorageError.atomicWriteFailed(path: url.path, underlying: "\(error)")
        }
    }

    private func createDirectoryIfNeeded(_ directory: URL) throws {
        guard !fileManager.fileExists(atPath: directory.path) else { return }
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    }
}
