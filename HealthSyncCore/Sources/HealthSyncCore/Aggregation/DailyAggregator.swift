import Foundation

/// 彙整一天所需的上下文。
public struct AggregationContext: Sendable {
    /// 目標日期：產出的 snapshot 屬於這一天。
    public let date: CalendarDate
    /// 歸屬判定用的時區，同時決定 snapshot 的 `timezone` 欄位。
    public let timeZone: TimeZone
    public let generatedAt: ISO8601Timestamp
    /// 來源優先序，排在前面的來源在去重時勝出。
    public let sourcePriority: [String]

    public init(
        date: CalendarDate,
        timeZone: TimeZone,
        generatedAt: ISO8601Timestamp,
        sourcePriority: [String]
    ) {
        self.date = date
        self.timeZone = timeZone
        self.generatedAt = generatedAt
        self.sourcePriority = sourcePriority
    }
}

/// 把原始樣本彙整成一天的 `DailyHealthSnapshot`。
///
/// 純函式層：樣本進、snapshot 出，沒有任何 I/O。與目標日期無關的樣本
/// 由這裡依歸屬規則自行忽略，呼叫端不需要預先過濾。
///
/// 去重採「贏者全拿、每指標每日獨立判」：`sourcePriority` 中排最前
/// 且當天有資料的來源勝出，只用它的樣本。這符合 schema 範例的語意——
/// `value` 是單一來源的總量，其他來源的小計進 `by_source` 供稽核。
public enum DailyAggregator {
    /// 彙整規則的版本。
    ///
    /// **遞增契約**：凡是會讓相同輸入產生不同輸出的規則改動——去重方式、
    /// 分位數演算法、睡眠 session 的切法、歸屬規則——都必須同步遞增這個常數，
    /// 並更新釘住它的測試。同步層以它觸發全量重算：存下的版本不等於目前版本時，
    /// 所有日期標記為 dirty、重算重傳。規則修正因此不依賴任何人記得手動重傳。
    public static let rulesVersion = 2

    public static func aggregate(
        quantities: [QuantitySample] = [],
        sleep: [SleepSample] = [],
        workouts: [WorkoutSample] = [],
        context: AggregationContext
    ) -> DailyHealthSnapshot {
        // 進門先把來源正規化成角色名：之後所有以 sourceName 分組、比對優先序、
        // 輸出 sources／by_source 的邏輯全部只看角色。同一角色下的多個實體來源
        // （例如兩台裝置都以 com.apple.health.* 寫入）因此自然合併成一列。
        let quantities = quantities.map(normalizedToRole)
        let sleep = sleep.map(normalizedToRole)
        let workouts = workouts.map(normalizedToRole)

        // 數量樣本與 workout 依 start 落在哪一天歸屬；跨午夜的整筆歸 start 那天。
        let todaysQuantities = quantities.filter {
            CalendarDate($0.start, in: context.timeZone) == context.date
        }
        let byType = Dictionary(grouping: todaysQuantities, by: \.type)

        func cumulative(_ type: HealthSampleTypeIdentifier, unit: String) -> CumulativeMetric {
            Self.cumulative(byType[type] ?? [], unit: unit, priority: context.sourcePriority)
        }
        func distribution(_ type: HealthSampleTypeIdentifier, unit: String) -> DistributionMetric {
            Self.distribution(byType[type] ?? [], unit: unit, priority: context.sourcePriority)
        }
        func scalar(_ type: HealthSampleTypeIdentifier, unit: String) -> ScalarMetric {
            Self.scalar(byType[type] ?? [], unit: unit, priority: context.sourcePriority)
        }

        return DailyHealthSnapshot(
            generatedAt: context.generatedAt,
            date: context.date,
            timezone: context.timeZone.identifier,
            utcOffsetSeconds: utcOffsetSeconds(for: context),
            sourcePriority: context.sourcePriority,
            activity: ActivitySummary(
                steps: cumulative(.stepCount, unit: HealthUnit.count),
                walkingRunningDistance: cumulative(.walkingRunningDistance, unit: HealthUnit.meter),
                activeEnergy: cumulative(.activeEnergyBurned, unit: HealthUnit.kilocalorie),
                exerciseMinutes: cumulative(.exerciseTime, unit: HealthUnit.minute)
            ),
            heart: HeartSummary(
                heartRate: distribution(.heartRate, unit: HealthUnit.countPerMinute),
                restingHeartRate: scalar(.restingHeartRate, unit: HealthUnit.countPerMinute),
                hrvSDNN: distribution(.heartRateVariabilitySDNN, unit: HealthUnit.millisecond),
                bloodOxygen: distribution(.oxygenSaturation, unit: HealthUnit.percent),
                respiratoryRate: distribution(.respiratoryRate, unit: HealthUnit.countPerMinute),
                vo2Max: scalar(.vo2Max, unit: HealthUnit.vo2Max)
            ),
            sleep: sleepSummary(sleep, context: context),
            body: BodySummary(
                weight: scalar(.bodyMass, unit: HealthUnit.kilogram),
                bodyFatPercentage: scalar(.bodyFatPercentage, unit: HealthUnit.percent)
            ),
            workouts: workoutList(workouts, context: context)
        )
    }

    // MARK: - 來源角色

    /// 以 bundle ID 把來源歸類成角色。
    ///
    /// HealthKit 的顯示名不穩定：App 顯示名（Garmin 是 "Connect"）或使用者自訂機名
    /// （"Huans iPhone 15 Pro"），與 `sourcePriority` 存的詞彙對不上，
    /// 贏者判定若靠顯示名只能仰賴字母序巧合。bundle ID 才是穩定識別：
    /// Garmin 系 App 用 `com.garmin.` 前綴，裝置寫入用 `com.apple.health` 前綴。
    /// 歸不了類的來源沿用原始顯示名——寧可露出陌生名字，也不錯貼標籤。
    static func sourceRole(bundleIdentifier: String, displayName: String) -> String {
        if bundleIdentifier.hasPrefix("com.garmin.") { return "Garmin Connect" }
        if bundleIdentifier.hasPrefix("com.apple.health") { return "iPhone" }
        return displayName
    }

    private static func normalizedToRole(_ sample: QuantitySample) -> QuantitySample {
        QuantitySample(
            type: sample.type,
            value: sample.value,
            unit: sample.unit,
            sourceName: sourceRole(bundleIdentifier: sample.sourceBundleIdentifier, displayName: sample.sourceName),
            sourceBundleIdentifier: sample.sourceBundleIdentifier,
            start: sample.start,
            end: sample.end
        )
    }

    private static func normalizedToRole(_ sample: SleepSample) -> SleepSample {
        SleepSample(
            stage: sample.stage,
            sourceName: sourceRole(bundleIdentifier: sample.sourceBundleIdentifier, displayName: sample.sourceName),
            sourceBundleIdentifier: sample.sourceBundleIdentifier,
            start: sample.start,
            end: sample.end
        )
    }

    private static func normalizedToRole(_ sample: WorkoutSample) -> WorkoutSample {
        WorkoutSample(
            type: sample.type,
            start: sample.start,
            end: sample.end,
            activeEnergyKilocalories: sample.activeEnergyKilocalories,
            distanceMeters: sample.distanceMeters,
            averageHeartRate: sample.averageHeartRate,
            maximumHeartRate: sample.maximumHeartRate,
            sourceName: sourceRole(bundleIdentifier: sample.sourceBundleIdentifier, displayName: sample.sourceName),
            sourceBundleIdentifier: sample.sourceBundleIdentifier
        )
    }

    // MARK: - 來源排序

    /// 來源在去重時的名次。
    ///
    /// 在優先序清單上的照清單順序；不在清單上的一律排在清單之後，
    /// 彼此之間按名稱字母序——沒有這條規則，未知來源之間的勝負會隨輸入順序漂移。
    struct SourceRank: Comparable {
        let listIndex: Int
        let name: String

        static func < (lhs: SourceRank, rhs: SourceRank) -> Bool {
            lhs.listIndex != rhs.listIndex ? lhs.listIndex < rhs.listIndex : lhs.name < rhs.name
        }
    }

    static func rank(_ source: String, in priority: [String]) -> SourceRank {
        SourceRank(listIndex: priority.firstIndex(of: source) ?? Int.max, name: source)
    }

    private static func winner(of sources: some Sequence<String>, priority: [String]) -> String? {
        sources.min { rank($0, in: priority) < rank($1, in: priority) }
    }

    // MARK: - 三種指標形狀

    private static func cumulative(
        _ samples: [QuantitySample],
        unit: String,
        priority: [String]
    ) -> CumulativeMetric {
        var totals: [String: Double] = [:]
        for sample in samples {
            totals[sample.sourceName, default: 0] += sample.value
        }
        guard let winner = winner(of: totals.keys, priority: priority) else {
            return .empty(unit: unit)
        }
        let ordered = totals.keys.sorted { rank($0, in: priority) < rank($1, in: priority) }
        return CumulativeMetric(
            value: totals[winner],
            unit: unit,
            sources: [winner],
            // 單一來源時 by_source 沒有稽核價值，留空；兩個以上才列出各來源小計（含贏者）。
            bySource: ordered.count >= 2
                ? ordered.map { SourceValue(name: $0, value: totals[$0] ?? 0) }
                : []
        )
    }

    private static func distribution(
        _ samples: [QuantitySample],
        unit: String,
        priority: [String]
    ) -> DistributionMetric {
        guard let winner = winner(of: samples.map(\.sourceName), priority: priority) else {
            return .empty(unit: unit)
        }
        let values = samples.filter { $0.sourceName == winner }.map(\.value).sorted()
        return DistributionMetric(
            unit: unit,
            avg: values.reduce(0, +) / Double(values.count),
            min: values.first,
            max: values.last,
            median: nearestRank(values, percentile: 0.5),
            p10: nearestRank(values, percentile: 0.1),
            p90: nearestRank(values, percentile: 0.9),
            sampleCount: values.count,
            sources: [winner]
        )
    }

    private static func scalar(
        _ samples: [QuantitySample],
        unit: String,
        priority: [String]
    ) -> ScalarMetric {
        guard let winner = winner(of: samples.map(\.sourceName), priority: priority) else {
            return .empty(unit: unit)
        }
        // 當天最後一筆（依結束時間），與 Apple Health 的顯示邏輯一致。
        let last = samples
            .filter { $0.sourceName == winner }
            .max { ($0.end, $0.start) < ($1.end, $1.start) }
        return ScalarMetric(value: last?.value, unit: unit, sources: [winner])
    }

    /// Nearest-rank 分位數：排序後取第 ⌈p×n⌉ 個（1-based），不加權、不內插。
    ///
    /// `values` 必須已排序。n=1 時任何分位數都是那唯一的值；n=2 時 p10 與 median
    /// 都落在第一個、p90 落在第二個。
    static func nearestRank(_ values: [Double], percentile: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let position = Int((percentile * Double(values.count)).rounded(.up))
        let clamped = Swift.min(Swift.max(position, 1), values.count)
        return values[clamped - 1]
    }

    // MARK: - 睡眠

    /// 一段連續的睡眠。
    struct SleepSession {
        let segments: [SleepSample]
        let start: Date
        let end: Date

        var duration: TimeInterval { end.timeIntervalSince(start) }
    }

    /// 把同來源的睡眠段落切成 session：段落間隔超過 60 分鐘就是不同的一段睡眠。
    static func sessionize(_ samples: [SleepSample], gapThreshold: TimeInterval = 3600) -> [SleepSession] {
        let sorted = samples.sorted {
            $0.start != $1.start ? $0.start < $1.start : $0.end < $1.end
        }

        var sessions: [SleepSession] = []
        var segments: [SleepSample] = []
        var start: Date?
        var end: Date?

        for sample in sorted {
            if let sessionStart = start, let sessionEnd = end,
               sample.start.timeIntervalSince(sessionEnd) > gapThreshold {
                sessions.append(SleepSession(segments: segments, start: sessionStart, end: sessionEnd))
                segments = []
                start = nil
                end = nil
            }
            segments.append(sample)
            start = start ?? sample.start
            end = Swift.max(end ?? sample.end, sample.end)
        }
        if let sessionStart = start, let sessionEnd = end, !segments.isEmpty {
            sessions.append(SleepSession(segments: segments, start: sessionStart, end: sessionEnd))
        }
        return sessions
    }

    private static func sleepSummary(_ samples: [SleepSample], context: AggregationContext) -> SleepSummary {
        // session 歸屬 = 其 start 的行事曆日（bedtime_date 語意）：
        // 23:41 入睡的跨午夜睡眠歸入睡那天，凌晨 00:30 入睡的歸當天。
        var candidatesBySource: [String: [SleepSession]] = [:]
        for (source, sourceSamples) in Dictionary(grouping: samples, by: \.sourceName) {
            let sessions = sessionize(sourceSamples).filter {
                CalendarDate($0.start, in: context.timeZone) == context.date
            }
            if !sessions.isEmpty {
                candidatesBySource[source] = sessions
            }
        }

        guard let winner = winner(of: candidatesBySource.keys, priority: context.sourcePriority),
              let sessions = candidatesBySource[winner] else {
            return .empty
        }

        // 同一天多個 session 只取跨度最長的主睡眠，其餘（午睡）完全捨棄；
        // 跨度相同時取較早開始的那段，讓結果與輸入順序無關。
        guard let main = sessions.max(by: { lhs, rhs in
            lhs.duration != rhs.duration ? lhs.duration < rhs.duration : lhs.start > rhs.start
        }) else {
            return .empty
        }

        func stageMinutes(_ stage: SleepStage) -> Double {
            main.segments
                .filter { $0.stage == stage }
                .reduce(0) { $0 + $1.end.timeIntervalSince($1.start) } / 60
        }

        let hasInBedSegments = main.segments.contains { $0.stage == .inBed }
        let awake = stageMinutes(.awake)
        let rem = stageMinutes(.rem)
        let core = stageMinutes(.core)
        let deep = stageMinutes(.deep)
        let unspecified = stageMinutes(.unspecified)

        return SleepSummary(
            start: ISO8601Timestamp(main.start, in: context.timeZone),
            end: ISO8601Timestamp(main.end, in: context.timeZone),
            // 沒有 inBed 段落的來源（例如 Garmin）以 session 跨度當作在床時間。
            timeInBedMinutes: hasInBedSegments ? stageMinutes(.inBed) : main.duration / 60,
            asleepMinutes: rem + core + deep + unspecified,
            stagesMinutes: SleepStages(
                awake: awake,
                rem: rem,
                core: core,
                deep: deep,
                unspecified: unspecified
            ),
            sources: [winner]
        )
    }

    // MARK: - Workouts

    private static func workoutList(_ workouts: [WorkoutSample], context: AggregationContext) -> [Workout] {
        workouts
            .filter { CalendarDate($0.start, in: context.timeZone) == context.date }
            // 所有來源都保留、不去重：實際管線只有一個來源寫 workout，
            // 模糊比對去重的風險高於收益。排序讓輸出與輸入順序無關。
            .sorted { lhs, rhs in
                if lhs.start != rhs.start { return lhs.start < rhs.start }
                if lhs.end != rhs.end { return lhs.end < rhs.end }
                return lhs.sourceName < rhs.sourceName
            }
            .map { sample in
                Workout(
                    type: sample.type,
                    start: ISO8601Timestamp(sample.start, in: context.timeZone),
                    end: ISO8601Timestamp(sample.end, in: context.timeZone),
                    durationMinutes: sample.end.timeIntervalSince(sample.start) / 60,
                    activeEnergy: MeasurementValue(value: sample.activeEnergyKilocalories, unit: HealthUnit.kilocalorie),
                    distance: MeasurementValue(value: sample.distanceMeters, unit: HealthUnit.meter),
                    averageHeartRate: MeasurementValue(value: sample.averageHeartRate, unit: HealthUnit.countPerMinute),
                    maximumHeartRate: MeasurementValue(value: sample.maximumHeartRate, unit: HealthUnit.countPerMinute),
                    source: sample.sourceName
                )
            }
    }

    // MARK: - Context

    private static func utcOffsetSeconds(for context: AggregationContext) -> Int {
        // 以目標日期的起點量測時差。理論上拿不到起點時退回 generatedAt 的時間點；
        // 兩者都拿不到在建構規則下不可達，以固定的 epoch 量測而不是靜默回 0。
        let instant = context.date.startOfDay(in: context.timeZone)
            ?? context.generatedAt.date
            ?? Date(timeIntervalSince1970: 0)
        return context.timeZone.secondsFromGMT(for: instant)
    }
}
