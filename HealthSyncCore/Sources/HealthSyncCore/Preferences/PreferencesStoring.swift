import Foundation

/// 使用者偏好的存取介面。
///
/// 與 `SyncState` 分開，是因為生命週期不同：同步狀態出問題可以整份砍掉重建，
/// 使用者偏好不該跟著消失。App 端之後以 UserDefaults 實作，Core 只認這個 protocol，
/// 測試就能注入假偏好而不碰真實儲存。
public protocol PreferencesStoring: AnyObject {
    /// 是否在背景自動同步。
    var isAutomaticSyncEnabled: Bool { get set }
    /// 自動同步間隔（分鐘）。
    var syncIntervalMinutes: Int { get set }
    /// 是否僅在 Wi-Fi 下上傳。
    var isWiFiOnlyUploadEnabled: Bool { get set }
    /// 來源優先序，排在前面的來源在去重時勝出。
    var sourcePriority: [String] { get set }
}

/// 偏好的出廠值。
public enum PreferencesDefaults {
    public static let isAutomaticSyncEnabled = true
    public static let syncIntervalMinutes = 60
    public static let isWiFiOnlyUploadEnabled = true
    public static let sourcePriority: [String] = []
}
