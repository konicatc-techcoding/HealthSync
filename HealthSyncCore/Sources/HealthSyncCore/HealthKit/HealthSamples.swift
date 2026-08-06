import Foundation

// 中性樣本型別：只依賴 Foundation，不知道 HealthKit 的存在。
// 資料正確性的邏輯要留在 Core 才有 CI 覆蓋，所以 App 端的 adapter
// 只負責把 HealthKit 的東西翻譯成這裡的型別，不做任何判斷。
//
// 每一筆都帶 `sourceName` 與 `sourceBundleIdentifier`：schema 的 `sources` 與
// `by_source` 全靠它們，少了來源就無從得知 8432 步是不是同一批資料被兩個裝置各記一次。
// 顯示名不穩定（App 顯示名或使用者自訂機名，例如 Garmin 是 "Connect"），
// 身分判定必須用 bundle ID；顯示名只在來源無法歸類時作為對外的最後手段。

/// 一筆數量樣本。
public struct QuantitySample: Hashable, Sendable {
    public let type: HealthSampleTypeIdentifier
    public let value: Double
    /// 單位字串，與 `type.unit` 一致。
    public let unit: String
    public let sourceName: String
    /// 寫入來源的 bundle ID（`HKSource.bundleIdentifier`），來源身分的穩定識別。
    public let sourceBundleIdentifier: String
    public let start: Date
    public let end: Date

    public init(
        type: HealthSampleTypeIdentifier,
        value: Double,
        unit: String,
        sourceName: String,
        sourceBundleIdentifier: String,
        start: Date,
        end: Date
    ) {
        self.type = type
        self.value = value
        self.unit = unit
        self.sourceName = sourceName
        self.sourceBundleIdentifier = sourceBundleIdentifier
        self.start = start
        self.end = end
    }
}

/// 睡眠的階段。
///
/// `inBed` 與睡著的各階段分開：schema 的 `time_in_bed_min` 與 `asleep_min` 是兩個欄位。
public enum SleepStage: String, Hashable, Sendable, Codable, CaseIterable {
    case inBed = "in_bed"
    case awake
    case rem
    case core
    case deep
    case unspecified
}

/// 一筆睡眠樣本。
public struct SleepSample: Hashable, Sendable {
    public let stage: SleepStage
    public let sourceName: String
    /// 寫入來源的 bundle ID（`HKSource.bundleIdentifier`），來源身分的穩定識別。
    public let sourceBundleIdentifier: String
    public let start: Date
    public let end: Date

    public init(stage: SleepStage, sourceName: String, sourceBundleIdentifier: String, start: Date, end: Date) {
        self.stage = stage
        self.sourceName = sourceName
        self.sourceBundleIdentifier = sourceBundleIdentifier
        self.start = start
        self.end = end
    }
}

/// 一筆運動紀錄。
///
/// 能量、距離與心率可能缺：不是每種運動都有距離，也不是每次都戴著心率裝置。
public struct WorkoutSample: Hashable, Sendable {
    /// 運動類型的字串形式，例如 `running`。
    public let type: String
    public let start: Date
    public let end: Date
    /// 大卡。
    public let activeEnergyKilocalories: Double?
    /// 公尺。
    public let distanceMeters: Double?
    /// 每分鐘次數。
    public let averageHeartRate: Double?
    /// 每分鐘次數。
    public let maximumHeartRate: Double?
    public let sourceName: String
    /// 寫入來源的 bundle ID（`HKSource.bundleIdentifier`），來源身分的穩定識別。
    public let sourceBundleIdentifier: String

    public init(
        type: String,
        start: Date,
        end: Date,
        activeEnergyKilocalories: Double? = nil,
        distanceMeters: Double? = nil,
        averageHeartRate: Double? = nil,
        maximumHeartRate: Double? = nil,
        sourceName: String,
        sourceBundleIdentifier: String
    ) {
        self.type = type
        self.start = start
        self.end = end
        self.activeEnergyKilocalories = activeEnergyKilocalories
        self.distanceMeters = distanceMeters
        self.averageHeartRate = averageHeartRate
        self.maximumHeartRate = maximumHeartRate
        self.sourceName = sourceName
        self.sourceBundleIdentifier = sourceBundleIdentifier
    }
}

/// 一批樣本的內容。
public enum HealthSampleBatchPayload: Hashable, Sendable {
    case quantity([QuantitySample])
    case sleep([SleepSample])
    case workouts([WorkoutSample])

    public var count: Int {
        switch self {
        case .quantity(let samples): return samples.count
        case .sleep(let samples): return samples.count
        case .workouts(let samples): return samples.count
        }
    }

    /// 每一筆樣本的起訖時間，供計算受影響日期。
    public var timeRanges: [(start: Date, end: Date)] {
        switch self {
        case .quantity(let samples): return samples.map { ($0.start, $0.end) }
        case .sleep(let samples): return samples.map { ($0.start, $0.end) }
        case .workouts(let samples): return samples.map { ($0.start, $0.end) }
        }
    }
}
