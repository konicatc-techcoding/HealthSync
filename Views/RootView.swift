import HealthSyncCore
import SwiftUI

struct RootView: View {
    @Environment(\.healthDataStore) private var store
    @State private var storageErrorMessage: String?

    var body: some View {
        VStack(spacing: 8) {
            Text("HealthSync")

            if let storageErrorMessage {
                // 目錄建不起來時 error log 也寫不進去——它自己就在那個目錄底下，
                // 所以這行文字是唯一會被看見的地方。
                Text(storageErrorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
        }
        .task {
            await prepareStorage()
        }
    }

    /// 在畫面出現時備妥 `HealthData/` 結構，使用者才能在「檔案」App 裡看到它，
    /// 而不是等第一次同步之後才憑空出現。
    private func prepareStorage() async {
        guard let store else {
            storageErrorMessage = "找不到儲存層，資料無法寫入。"
            return
        }
        do {
            try await store.prepareDirectories()
            storageErrorMessage = nil
        } catch {
            storageErrorMessage = "無法建立 HealthData 目錄，資料無法儲存：\(error)"
        }
    }
}
