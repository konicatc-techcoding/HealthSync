import HealthSyncCore
import SwiftUI
import UIKit

struct RootView: View {
    /// 探針專用的臨時優先序。正式值待偏好設定 UI（`PreferencesStoring` 已就緒）。
    /// 不用 `PreferencesDefaults.sourcePriority`（空陣列）：空清單只會走字母序
    /// fallback，驗不到「優先序贏者全拿」的主要路徑，`source_priority` 欄位
    /// 也會與未來實際上傳的形狀不像。
    private static let probeSourcePriority = ["Garmin Connect", "iPhone"]

    @Environment(\.healthDataStore) private var store
    @State private var storageErrorMessage: String?
    @State private var probeState: ProbeState = .idle
    // 預設昨天：最近一個完整的日子，睡眠歸屬也完整；今天永遠只有半天資料。
    @State private var displayDate = RootView.day(offset: -1)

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
        }
        .padding()
        .task {
            await prepareStorage()
        }
    }

    /// 驗證用的臨時介面：讀取顯示日的樣本、彙整成 daily JSON、整份攤在畫面上。
    /// 模擬器沒有 Apple Health 資料，這個畫面只有在實機上才看得出東西。
    private var probe: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Button("← 前一天") { shiftDay(-1) }
                    .disabled(displayDate <= Self.day(offset: -HealthSampleReader.backfillWindowInDays) || probeState.isReading)
                Text(displayDate.description)
                    .font(.headline.monospaced())
                Button("後一天 →") { shiftDay(1) }
                    .disabled(displayDate >= Self.day(offset: 0) || probeState.isReading)
            }

            Button("讀取並彙整") {
                Task { await runProbe() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(probeState.isReading)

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

    private func shiftDay(_ offset: Int) {
        displayDate = Self.day(offset: offset, from: displayDate)
        Task { await runProbe() }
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
                    sourcePriority: Self.probeSourcePriority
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

    /// 在批次進來時就地過濾的收集器。
    ///
    /// 數量樣本與 workout 只留 start 落在顯示日的；睡眠留顯示日 ±1 天的，
    /// 讓彙整器能完整分組跨午夜的相鄰 session，再自行忽略不歸屬的。
    private actor SampleCollector {
        private let quantityDates: Set<CalendarDate>
        private let sleepDates: Set<CalendarDate>
        private let timeZone: TimeZone
        private var quantities: [QuantitySample] = []
        private var sleep: [SleepSample] = []
        private var workouts: [WorkoutSample] = []

        init(displayDate: CalendarDate, timeZone: TimeZone) {
            self.timeZone = timeZone
            self.quantityDates = [displayDate]
            self.sleepDates = [
                RootView.day(offset: -1, from: displayDate, timeZone: timeZone),
                displayDate,
                RootView.day(offset: 1, from: displayDate, timeZone: timeZone)
            ]
        }

        func ingest(_ batch: HealthReadBatch) {
            switch batch.payload {
            case .quantity(let samples):
                quantities += samples.filter { quantityDates.contains(CalendarDate($0.start, in: timeZone)) }
            case .sleep(let samples):
                sleep += samples.filter { sleepDates.contains(CalendarDate($0.start, in: timeZone)) }
            case .workouts(let samples):
                workouts += samples.filter { quantityDates.contains(CalendarDate($0.start, in: timeZone)) }
            }
        }

        func collected() -> ([QuantitySample], [SleepSample], [WorkoutSample]) {
            (quantities, sleep, workouts)
        }
    }
}
