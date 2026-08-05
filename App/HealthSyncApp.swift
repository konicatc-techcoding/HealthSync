import HealthSyncCore
import SwiftUI

@main
struct HealthSyncApp: App {
    init() {
        HealthSyncApp.prepareStorage()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }

    /// 啟動時就把 `HealthData/` 的目錄結構備好，
    /// 使用者才能在「檔案」App 裡看到它，而不是等到第一次同步之後才憑空出現。
    private static func prepareStorage() {
        do {
            let store = FileHealthDataStore(containerDirectory: try FileHealthDataStore.documentsDirectory())
            try store.prepareDirectories()
        } catch {
            // 連目錄都建不起來時沒有地方可以記錄——error log 自己也在那個目錄底下。
            // 讓 App 照常啟動，後續每次寫入會各自回報失敗。
        }
    }
}
