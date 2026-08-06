import Foundation

/// 四個偏好的不可變快照。
///
/// 背景工作拿的是它而不是 store 本身：同步是整批跑的，
/// 每讀一個設定就往返一次主執行緒既慢又會在迴圈中途看到不一致的組合。
public struct PreferencesSnapshot: Sendable, Hashable {
    /// 是否在背景自動同步。
    public let isAutomaticSyncEnabled: Bool
    /// 自動同步間隔（分鐘）。
    public let syncIntervalMinutes: Int
    /// 是否僅在 Wi-Fi 下上傳。
    public let isWiFiOnlyUploadEnabled: Bool
    /// 來源優先序，排在前面的來源在去重時勝出。
    public let sourcePriority: [String]

    public init(
        isAutomaticSyncEnabled: Bool = PreferencesDefaults.isAutomaticSyncEnabled,
        syncIntervalMinutes: Int = PreferencesDefaults.syncIntervalMinutes,
        isWiFiOnlyUploadEnabled: Bool = PreferencesDefaults.isWiFiOnlyUploadEnabled,
        sourcePriority: [String] = PreferencesDefaults.sourcePriority
    ) {
        self.isAutomaticSyncEnabled = isAutomaticSyncEnabled
        self.syncIntervalMinutes = syncIntervalMinutes
        self.isWiFiOnlyUploadEnabled = isWiFiOnlyUploadEnabled
        self.sourcePriority = sourcePriority
    }

    /// 出廠值。
    public static let defaults = PreferencesSnapshot()
}

/// 使用者偏好的存取介面。
///
/// 與 `SyncState` 分開，是因為生命週期不同：同步狀態出問題可以整份砍掉重建，
/// 使用者偏好不該跟著消失。App 端之後以 UserDefaults 實作，Core 只認這個 protocol，
/// 測試就能注入假偏好而不碰真實儲存。
///
/// 綁在 MainActor 上：偏好會被設定畫面同步讀寫並直接做 binding。
/// 背景工作不該持有這個物件，而是取一份 `snapshot()` 帶著走——
/// 那是 `Sendable` 的，跨 isolation domain 沒有問題。
@MainActor
public protocol PreferencesStoring: AnyObject {
    /// 是否在背景自動同步。
    var isAutomaticSyncEnabled: Bool { get set }
    /// 自動同步間隔（分鐘）。
    var syncIntervalMinutes: Int { get set }
    /// 是否僅在 Wi-Fi 下上傳。
    var isWiFiOnlyUploadEnabled: Bool { get set }
    /// 來源優先序，排在前面的來源在去重時勝出。
    var sourcePriority: [String] { get set }

    /// 取一份可以帶進背景工作的不可變快照。
    func snapshot() -> PreferencesSnapshot
}

extension PreferencesStoring {
    public func snapshot() -> PreferencesSnapshot {
        PreferencesSnapshot(
            isAutomaticSyncEnabled: isAutomaticSyncEnabled,
            syncIntervalMinutes: syncIntervalMinutes,
            isWiFiOnlyUploadEnabled: isWiFiOnlyUploadEnabled,
            sourcePriority: sourcePriority
        )
    }
}

/// 偏好的出廠值。
public enum PreferencesDefaults {
    public static let isAutomaticSyncEnabled = true
    public static let syncIntervalMinutes = 60
    public static let isWiFiOnlyUploadEnabled = true
    /// 去重的來源優先序出廠值。詞彙是彙整器的**角色名**（bundle ID 歸類），
    /// 不是 HealthKit 的顯示名——顯示名對不上任何清單。
    public static let sourcePriority = ["Garmin Connect", "iPhone"]
}
