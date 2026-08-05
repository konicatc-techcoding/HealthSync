import HealthSyncCore
import SwiftUI

@main
struct HealthSyncApp: App {
    /// 全 App 唯一的儲存層實例。
    ///
    /// actor 的序列化只在同一個實例內成立，所以實例所有權必須釘在這裡：
    /// 誰想用就自己 new 一個的話，兩個實例會對著同一個目錄互踩，保證形同虛設。
    private let store = FileHealthDataStore(containerDirectory: HealthSyncApp.containerDirectory)

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(\.healthDataStore, store)
        }
    }

    private static var containerDirectory: URL {
        // 解析不到 Documents 代表沙盒異常。退回暫存目錄讓 App 仍能啟動，
        // 建目錄的結果會在 RootView 上顯示，不會靜默無事。
        (try? FileHealthDataStore.documentsDirectory())
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    }
}

private struct HealthDataStoreKey: EnvironmentKey {
    static let defaultValue: (any HealthDataStoring)? = nil
}

extension EnvironmentValues {
    /// 由 App 建立、往下傳遞的唯一儲存層實例。
    var healthDataStore: (any HealthDataStoring)? {
        get { self[HealthDataStoreKey.self] }
        set { self[HealthDataStoreKey.self] = newValue }
    }
}
