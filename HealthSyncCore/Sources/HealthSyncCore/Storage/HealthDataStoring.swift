import Foundation

/// 本機儲存層的介面。
///
/// Sync 是 local-first：JSON 先可靠落地，上傳是獨立且可重試的第二階段。
/// 以 protocol 定義是為了讓上層注入替身，測試不必碰到真實的 Documents 目錄。
///
/// ## 保證範圍
///
/// 每一次呼叫都是不可分割的：`updateSyncState` 的讀改寫之間不會插入別人的寫入，
/// 所以並行的 `writeDailySnapshot` 與 `markUploadCompleted` 不會互相蓋掉更新。
///
/// 但這個保證**只在同一個實例內成立**。序列化來自實作的 actor，不是檔案鎖，
/// 因此同一個根目錄底下不該存在第二個實例——App 應該建立唯一一個並往下傳遞。
/// 跨行程（例如 App 與 extension 同時執行）同樣不在保證範圍內。
public protocol HealthDataStoring: Sendable {
    /// 建立 `HealthData/Daily` 與 `HealthData/Metadata` 目錄結構。
    func prepareDirectories() async throws

    /// 完整覆寫某一天的 JSON，並把該日期排進待上傳清單。
    ///
    /// 對應 dirty-day 整日重算模型：不做任何合併，新的內容就是那天的全部。
    ///
    /// 排隊發生在寫檔之前，兩者是各自獨立的原子寫入。因此 `pending_uploads`
    /// 可能包含檔案尚不存在的日期——寫檔失敗、或 App 在兩步之間被系統終止時。
    /// 上傳端必須容忍這種情況：把該日期退出佇列，或觸發那天重算，
    /// 而不是把它當成錯誤。反過來的順序會讓那一天無聲地永遠不被上傳。
    func writeDailySnapshot(_ snapshot: DailyHealthSnapshot) async throws

    /// 讀取某一天的 JSON；檔案不存在時回傳 `nil`。
    func readDailySnapshot(for date: CalendarDate) async throws -> DailyHealthSnapshot?

    /// 已存在的 daily 檔案日期，由舊到新。
    func storedDailyDates() async throws -> [CalendarDate]

    /// 讀取同步狀態；檔案不存在或無法解碼時回傳預設值，不拋錯。
    func loadSyncState() async -> SyncState

    /// 持久化同步狀態。
    func writeSyncState(_ state: SyncState) async throws

    /// 讀出、修改、寫回同步狀態。整段是不可分割的，中途不會有別的寫入插進來。
    func updateSyncState(_ mutate: @Sendable (inout SyncState) -> Void) async throws

    /// 上傳成功後呼叫，把該日期移出待上傳清單。
    func markUploadCompleted(for date: CalendarDate) async throws

    /// 記一筆錯誤。刻意不拋錯：呼叫端多半正在處理另一個錯誤，沒有能力再處理這一個。
    func recordError(category: ErrorCategory, message: String) async

    /// 目前保留的錯誤紀錄，由舊到新。
    func loadErrorLog() async -> [ErrorLogEntry]
}

/// 儲存層的錯誤。
public enum StorageError: Error, Equatable {
    /// 原子寫入失敗，且暫存檔已清掉；原本的檔案未被動過。
    case atomicWriteFailed(path: String, underlying: String)
}
