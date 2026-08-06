import HealthSyncCore
import SwiftUI

@main
struct HealthSyncApp: App {
    /// 全 App 唯一的儲存層實例。
    ///
    /// actor 的序列化只在同一個實例內成立，所以實例所有權必須釘在這裡：
    /// 誰想用就自己 new 一個的話，兩個實例會對著同一個目錄互踩，保證形同虛設。
    ///
    /// 解析不到 Documents 時是 `nil`，`RootView` 會顯示錯誤文字。刻意不退回暫存目錄：
    /// 那裡的檔案系統可以隨時清掉，而且在「檔案」App 中看不到——
    /// 健康資料寫進去等於既沒存到也沒人知道。
    private let store: FileHealthDataStore?
    /// 全 App 唯一的同步協調器。與儲存層一樣釘在這裡：
    /// 它是 actor，同一個實例內的同步不會彼此交錯。App 端只做依賴組裝。
    private let syncCoordinator: SyncCoordinator?
    /// 全 App 唯一的 Google 帳號連結流程。client ID 由 xcconfig 經 Info.plist 注入，
    /// 未設定時仍建立 session——它會回報 `notConfigured`，UI 顯示提示而不是崩潰。
    private let googleAuth: GoogleAuthSession

    init() {
        let clientID = Bundle.main.object(forInfoDictionaryKey: "GoogleOAuthClientID") as? String ?? ""
        let googleAuth = GoogleAuthSession(
            configuration: GoogleOAuthConfiguration(clientID: clientID),
            store: KeychainGoogleTokenStore(),
            transport: URLSessionHTTPTransport()
        )
        self.googleAuth = googleAuth
        store = (try? FileHealthDataStore.documentsDirectory())
            .map { FileHealthDataStore(containerDirectory: $0) }
        syncCoordinator = store.map {
            SyncCoordinator(
                reader: HealthSampleReader(source: HealthKitSampleSource()),
                store: $0,
                uploader: DriveUploader(auth: googleAuth, store: $0, transport: URLSessionHTTPTransport())
            )
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(\.healthDataStore, store)
                .environment(\.syncCoordinator, syncCoordinator)
                .environment(\.googleAuth, googleAuth)
        }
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

private struct SyncCoordinatorKey: EnvironmentKey {
    static let defaultValue: SyncCoordinator? = nil
}

extension EnvironmentValues {
    /// 由 App 建立、往下傳遞的唯一同步協調器實例。
    var syncCoordinator: SyncCoordinator? {
        get { self[SyncCoordinatorKey.self] }
        set { self[SyncCoordinatorKey.self] = newValue }
    }
}

private struct GoogleAuthKey: EnvironmentKey {
    static let defaultValue: GoogleAuthSession? = nil
}

extension EnvironmentValues {
    /// 由 App 建立、往下傳遞的唯一 Google 帳號連結流程實例。
    var googleAuth: GoogleAuthSession? {
        get { self[GoogleAuthKey.self] }
        set { self[GoogleAuthKey.self] = newValue }
    }
}
