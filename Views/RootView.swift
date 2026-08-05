import HealthSyncCore
import SwiftUI

struct RootView: View {
    @Environment(\.healthDataStore) private var store
    @State private var storageErrorMessage: String?
    @State private var readState: ReadState = .idle

    var body: some View {
        VStack(spacing: 12) {
            Text("HealthSync")

            if let storageErrorMessage {
                // 目錄建不起來時 error log 也寫不進去——它自己就在那個目錄底下，
                // 所以這行文字是唯一會被看見的地方。
                Text(storageErrorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }

            healthKitProbe
        }
        .padding()
        .task {
            await prepareStorage()
        }
    }

    /// 驗證用的臨時介面：請求授權並讀一次，把筆數攤在畫面上。
    /// 模擬器沒有 Apple Health 資料，這個按鈕只有在實機上才看得出東西。
    private var healthKitProbe: some View {
        VStack(spacing: 8) {
            Button("讀取 Apple Health") {
                Task { await runOneRead() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(readState.isReading)

            switch readState {
            case .idle:
                EmptyView()
            case .reading:
                ProgressView()
            case .failed(let message):
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
            case .finished(let summary):
                summaryView(summary)
            }
        }
    }

    private func summaryView(_ summary: ReadSummary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("授權對話已完成：\(summary.authorizationCompleted ? "是" : "否")")
            Text("查詢起始日：\(summary.startDate)")
            Text("受影響日期：\(summary.affectedDateCount) 天")
            if !summary.resetTypes.isEmpty {
                Text("anchor 已重設：\(summary.resetTypes.joined(separator: "、"))")
                    .foregroundStyle(.orange)
            }
            Divider()
            ForEach(summary.counts, id: \.type) { row in
                HStack {
                    Text(row.type)
                    Spacer()
                    Text("\(row.count)")
                }
            }
        }
        .font(.system(.footnote, design: .monospaced))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func runOneRead() async {
        readState = .reading
        do {
            // 每按一次都建新的讀取層，所以沒有帶入上次的 anchor：本張不碰儲存層，
            // anchor 的持久化留給之後的同步流程。
            let reader = HealthSampleReader(source: HealthKitSampleSource())
            try await reader.requestAuthorization()
            let result = try await reader.read()
            readState = .finished(ReadSummary(result))
        } catch {
            readState = .failed("讀取失敗：\(error)")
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

    private enum ReadState {
        case idle
        case reading
        case failed(String)
        case finished(ReadSummary)

        var isReading: Bool {
            if case .reading = self { return true }
            return false
        }
    }

    private struct ReadSummary {
        struct Row: Identifiable {
            let type: String
            let count: Int
            var id: String { type }
        }

        let authorizationCompleted: Bool
        let startDate: String
        let affectedDateCount: Int
        let resetTypes: [String]
        let counts: [Row]

        init(_ result: HealthReadResult) {
            authorizationCompleted = result.hasCompletedAuthorizationRequest
            startDate = result.startDate.description
            affectedDateCount = result.affectedDates.count
            resetTypes = result.didResetAnchors.map(\.rawValue).sorted()
            counts = HealthSampleTypeIdentifier.allCases.map {
                Row(type: $0.rawValue, count: result.sampleCounts[$0] ?? 0)
            }
        }
    }
}
