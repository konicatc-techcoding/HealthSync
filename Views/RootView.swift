import HealthSyncCore
import SwiftUI
import UIKit

struct RootView: View {
    @Environment(\.healthDataStore) private var store
    @Environment(\.syncCoordinator) private var syncCoordinator
    @Environment(\.googleAuth) private var googleAuth
    @State private var storageErrorMessage: String?
    @State private var probeState: ProbeState = .idle
    @State private var syncState: SyncUIState = .idle
    @State private var driveState: DriveState = .notLinked(note: nil)
    // 預設昨天：最近一個完整的日子，睡眠歸屬也完整；今天永遠只有半天資料。
    @State private var displayDate = RootView.day(offset: -1)

    /// 任一操作進行中就整組停用：讀取與同步共用 HealthKit 與儲存層，不該交錯。
    private var isBusy: Bool { probeState.isReading || syncState.isRunning }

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

            probe

            drive
        }
        .padding()
        .task {
            await prepareStorage()
            await refreshDriveState()
        }
    }

    /// Google Drive 帳號連結區塊。上傳是下一步，這裡只管身分。
    private var drive: some View {
        VStack(spacing: 8) {
            Divider()
            Text("Google Drive")
                .font(.headline)

            switch driveState {
            case .notConfigured:
                Text("尚未設定 Google OAuth client ID。請依 Config/GoogleOAuth.local.xcconfig.example 建立本機設定，重新執行 xcodegen 後再安裝。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            case .notLinked(let note):
                if let note {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Button("連結 Google Drive") {
                    Task { await linkGoogleDrive() }
                }
                .buttonStyle(.bordered)
            case .working:
                ProgressView()
            case .linked(let email):
                Text(email.isEmpty ? "已連結" : "已連結：\(email)")
                    .font(.footnote)
                Button("解除連結") {
                    Task { await unlinkGoogleDrive() }
                }
                .buttonStyle(.bordered)
            case .failed(let message):
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                Button("連結 Google Drive") {
                    Task { await linkGoogleDrive() }
                }
                .buttonStyle(.bordered)
            }
        }
    }

    /// 驗證用的臨時介面：讀取顯示日的樣本、彙整成 daily JSON、整份攤在畫面上。
    /// 模擬器沒有 Apple Health 資料，這個畫面只有在實機上才看得出東西。
    private var probe: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Button("← 前一天") { shiftDay(-1) }
                    .disabled(displayDate <= Self.day(offset: -HealthSampleReader.backfillWindowInDays) || isBusy)
                Text(displayDate.description)
                    .font(.headline.monospaced())
                Button("後一天 →") { shiftDay(1) }
                    .disabled(displayDate >= Self.day(offset: 0) || isBusy)
            }

            HStack(spacing: 12) {
                Button("讀取並彙整") {
                    Task { await runProbe() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isBusy)

                Button("同步") {
                    Task { await runSync() }
                }
                .buttonStyle(.bordered)
                .disabled(isBusy || syncCoordinator == nil)
            }

            syncStatus

            switch probeState {
            case .idle:
                EmptyView()
            case .reading:
                ProgressView()
            case .failed(let message):
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
            case .finished(let json):
                Button("拷貝 JSON") {
                    UIPasteboard.general.string = json
                }
                ScrollView {
                    Text(json)
                        .font(.system(.caption2, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    /// 同步的執行狀態與結果摘要。
    @ViewBuilder
    private var syncStatus: some View {
        switch syncState {
        case .idle:
            EmptyView()
        case .running:
            ProgressView()
        case .failed(let message):
            Text(message)
                .font(.footnote)
                .foregroundStyle(.red)
                .multilineTextAlignment(.center)
        case .finished(let summary):
            Text(Self.summaryText(summary))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    /// 摘要的一段式文字：日期數與清單（過長截斷）、樣本總數、上傳結果、佇列長度。
    private static func summaryText(_ summary: SyncSummary) -> String {
        let dates = summary.recomputedDates
        let shownDates = dates.prefix(5).map(\.description).joined(separator: "、")
        let dateLine = dates.isEmpty
            ? "沒有日期需要重算"
            : "寫入 \(dates.count) 天：\(shownDates)\(dates.count > 5 ? " …" : "")"
        var lines = [
            dateLine,
            "讀到 \(summary.totalSampleCount) 筆樣本"
        ]
        switch summary.upload {
        case .skippedNotLinked:
            lines.append("未連結 Google Drive，略過上傳")
        case .finished(let uploaded, let failed, let needsRelink):
            if !uploaded.isEmpty || !failed.isEmpty {
                lines.append("上傳成功 \(uploaded.count) 天" + (failed.isEmpty ? "" : "、失敗 \(failed.count) 天"))
            }
            if needsRelink {
                lines.append("Google 授權已失效，請重新連結後再同步")
            }
        }
        lines.append("待上傳 \(summary.pendingUploadCount) 天")
        if summary.didResetAnchors {
            lines.append("有 anchor 被重設，已全量重讀")
        }
        return lines.joined(separator: "\n")
    }

    /// 只切日期，不觸發讀取：連翻多天不該每一步都等一次讀取。
    /// 前次結果一併清掉，畫面才不會出現「日期已換、內容還是舊日期」的不一致。
    private func shiftDay(_ offset: Int) {
        displayDate = Self.day(offset: offset, from: displayDate)
        probeState = .idle
    }

    // MARK: - Google Drive 連結

    private func refreshDriveState() async {
        guard let googleAuth, googleAuth.configuration.isConfigured else {
            driveState = .notConfigured
            return
        }
        if let email = await googleAuth.linkedEmail() {
            driveState = .linked(email)
        } else {
            driveState = .notLinked(note: nil)
        }
    }

    private func linkGoogleDrive() async {
        guard let googleAuth else { return }
        driveState = .working
        do {
            let request = try await googleAuth.beginAuthorization()
            // authenticator 以區域變數持有到 await 結束：
            // session 對 presentationContextProvider 只留弱參照。
            let authenticator = WebAuthenticator()
            let callbackURL = try await authenticator.authenticate(
                url: request.url,
                callbackScheme: request.callbackScheme
            )
            let tokens = try await googleAuth.completeAuthorization(
                callbackURL: callbackURL,
                state: request.state,
                codeVerifier: request.codeVerifier
            )
            driveState = .linked(tokens.email ?? "")
        } catch WebAuthenticator.AuthenticationError.cancelled, GoogleAuthError.authorizationDenied {
            // 取消不是錯誤：回未連結，配一句中性提示（AC-6）。
            driveState = .notLinked(note: "已取消連結")
        } catch GoogleAuthError.notConfigured {
            driveState = .notConfigured
        } catch {
            driveState = .failed("連結失敗：\(error)")
        }
    }

    private func unlinkGoogleDrive() async {
        guard let googleAuth else { return }
        driveState = .working
        do {
            try await googleAuth.disconnect()
            driveState = .notLinked(note: nil)
        } catch {
            driveState = .failed("解除連結失敗：\(error)")
        }
    }

    private func runSync() async {
        guard let syncCoordinator else { return }
        syncState = .running
        do {
            let summary = try await syncCoordinator.sync()
            syncState = .finished(summary)
            // 授權失效時 session 已清掉 token，Drive 區塊同步顯示需重新連結。
            if case .finished(_, _, needsRelink: true) = summary.upload {
                driveState = .notLinked(note: "Google 授權已失效，請重新連結")
            }
        } catch {
            syncState = .failed("同步失敗：\(error)")
        }
    }

    private func runProbe() async {
        probeState = .reading
        let timeZone = TimeZone.current
        let targetDate = displayDate
        do {
            let reader = HealthSampleReader(source: HealthKitSampleSource())
            try await reader.requestAuthorization()

            // 讀取視窗只涵蓋顯示日的前一天起（睡眠可能跨午夜），不重讀 180 天。
            // 樣本在每一批進來時就地過濾，不把整個讀取範圍累積在記憶體。
            let collector = SampleCollector(displayDate: targetDate, timeZone: timeZone)
            try await reader.read(startDate: Self.day(offset: -1, from: targetDate)) { batch in
                await collector.ingest(batch)
            }

            let (quantities, sleep, workouts) = await collector.collected()
            let snapshot = DailyAggregator.aggregate(
                quantities: quantities,
                sleep: sleep,
                workouts: workouts,
                context: AggregationContext(
                    date: targetDate,
                    timeZone: timeZone,
                    generatedAt: ISO8601Timestamp(Date(), in: timeZone),
                    // 與同步同一份偏好來源；設定畫面就緒前先用出廠值。
                    sourcePriority: PreferencesSnapshot.defaults.sourcePriority
                )
            )
            probeState = .finished(String(decoding: try HealthJSON.encode(snapshot), as: UTF8.self))
        } catch {
            probeState = .failed("讀取失敗：\(error)")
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

    // MARK: - 日期計算

    /// 以今天（或指定基準日）位移 `offset` 天後的行事曆日。
    private static func day(offset: Int, from base: CalendarDate? = nil, timeZone: TimeZone = .current) -> CalendarDate {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let reference = base?.startOfDay(in: timeZone) ?? calendar.startOfDay(for: Date())
        guard let shifted = calendar.date(byAdding: .day, value: offset, to: reference) else {
            return base ?? CalendarDate(Date(), in: timeZone)
        }
        return CalendarDate(shifted, in: timeZone)
    }

    // MARK: - 型別

    private enum ProbeState {
        case idle
        case reading
        case failed(String)
        case finished(String)

        var isReading: Bool {
            if case .reading = self { return true }
            return false
        }
    }

    private enum SyncUIState {
        case idle
        case running
        case failed(String)
        case finished(SyncSummary)

        var isRunning: Bool {
            if case .running = self { return true }
            return false
        }
    }

    private enum DriveState {
        case notConfigured
        case notLinked(note: String?)
        case working
        case linked(String)
        case failed(String)
    }
}
