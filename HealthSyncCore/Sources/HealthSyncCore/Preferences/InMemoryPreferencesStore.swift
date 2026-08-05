import Foundation

/// 只存在記憶體裡的偏好，供測試與預覽注入使用。
@MainActor
public final class InMemoryPreferencesStore: PreferencesStoring {
    public var isAutomaticSyncEnabled: Bool
    public var syncIntervalMinutes: Int
    public var isWiFiOnlyUploadEnabled: Bool
    public var sourcePriority: [String]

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

    /// 以既有的快照為起點。
    public convenience init(_ snapshot: PreferencesSnapshot) {
        self.init(
            isAutomaticSyncEnabled: snapshot.isAutomaticSyncEnabled,
            syncIntervalMinutes: snapshot.syncIntervalMinutes,
            isWiFiOnlyUploadEnabled: snapshot.isWiFiOnlyUploadEnabled,
            sourcePriority: snapshot.sourcePriority
        )
    }
}
