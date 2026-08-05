import Foundation

/// 一天的健康資料快照，也就是寫進 `HealthData/Daily/YYYY-MM-DD.json` 的內容。
///
/// 這是本專案唯一對外的產物，AI Agent 直接消費它，所以欄位名、巢狀層級與單位字串
/// 都是契約的一部分，不能為了程式方便而調整。
public struct DailyHealthSnapshot: Codable, Hashable, Sendable {
    /// 目前的 schema 版本。
    public static let currentSchemaVersion = "1.0"
    /// `source` 欄位的預設值。
    public static let defaultSource = "Apple Health"

    public let schemaVersion: String
    public let source: String
    public let generatedAt: ISO8601Timestamp
    public let date: CalendarDate
    /// IANA 時區名稱，例如 `Asia/Taipei`。
    public let timezone: String
    public let utcOffsetSeconds: Int
    /// 來源優先序，排在前面的來源在去重時勝出。
    public let sourcePriority: [String]
    public let activity: ActivitySummary
    public let heart: HeartSummary
    public let sleep: SleepSummary
    public let body: BodySummary
    public let workouts: [Workout]

    public init(
        schemaVersion: String = DailyHealthSnapshot.currentSchemaVersion,
        source: String = DailyHealthSnapshot.defaultSource,
        generatedAt: ISO8601Timestamp,
        date: CalendarDate,
        timezone: String,
        utcOffsetSeconds: Int,
        sourcePriority: [String],
        activity: ActivitySummary,
        heart: HeartSummary,
        sleep: SleepSummary,
        body: BodySummary,
        workouts: [Workout]
    ) {
        self.schemaVersion = schemaVersion
        self.source = source
        self.generatedAt = generatedAt
        self.date = date
        self.timezone = timezone
        self.utcOffsetSeconds = utcOffsetSeconds
        self.sourcePriority = sourcePriority
        self.activity = activity
        self.heart = heart
        self.sleep = sleep
        self.body = body
        self.workouts = workouts
    }

    /// 完全沒有資料的一天：結構完整、每個指標值皆為 `null`。
    public static func empty(
        date: CalendarDate,
        generatedAt: ISO8601Timestamp,
        timezone: String,
        utcOffsetSeconds: Int,
        sourcePriority: [String] = []
    ) -> DailyHealthSnapshot {
        DailyHealthSnapshot(
            generatedAt: generatedAt,
            date: date,
            timezone: timezone,
            utcOffsetSeconds: utcOffsetSeconds,
            sourcePriority: sourcePriority,
            activity: .empty,
            heart: .empty,
            sleep: .empty,
            body: .empty,
            workouts: []
        )
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case source
        case generatedAt = "generated_at"
        case date
        case timezone
        case utcOffsetSeconds = "utc_offset_seconds"
        case sourcePriority = "source_priority"
        case activity
        case heart
        case sleep
        case body
        case workouts
    }
}

/// 活動量：全部是累加型指標。
public struct ActivitySummary: Codable, Hashable, Sendable {
    public let steps: CumulativeMetric
    public let walkingRunningDistance: CumulativeMetric
    public let activeEnergy: CumulativeMetric
    public let exerciseMinutes: CumulativeMetric

    public init(
        steps: CumulativeMetric,
        walkingRunningDistance: CumulativeMetric,
        activeEnergy: CumulativeMetric,
        exerciseMinutes: CumulativeMetric
    ) {
        self.steps = steps
        self.walkingRunningDistance = walkingRunningDistance
        self.activeEnergy = activeEnergy
        self.exerciseMinutes = exerciseMinutes
    }

    /// 完全沒有資料的一天。
    public static let empty = ActivitySummary(
        steps: .empty(unit: HealthUnit.count),
        walkingRunningDistance: .empty(unit: HealthUnit.meter),
        activeEnergy: .empty(unit: HealthUnit.kilocalorie),
        exerciseMinutes: .empty(unit: HealthUnit.minute)
    )

    enum CodingKeys: String, CodingKey {
        case steps
        case walkingRunningDistance = "walking_running_distance"
        case activeEnergy = "active_energy"
        case exerciseMinutes = "exercise_minutes"
    }
}

/// 心肺相關指標。
public struct HeartSummary: Codable, Hashable, Sendable {
    public let heartRate: DistributionMetric
    public let restingHeartRate: ScalarMetric
    public let hrvSDNN: DistributionMetric
    public let bloodOxygen: DistributionMetric
    public let respiratoryRate: DistributionMetric
    public let vo2Max: ScalarMetric

    public init(
        heartRate: DistributionMetric,
        restingHeartRate: ScalarMetric,
        hrvSDNN: DistributionMetric,
        bloodOxygen: DistributionMetric,
        respiratoryRate: DistributionMetric,
        vo2Max: ScalarMetric
    ) {
        self.heartRate = heartRate
        self.restingHeartRate = restingHeartRate
        self.hrvSDNN = hrvSDNN
        self.bloodOxygen = bloodOxygen
        self.respiratoryRate = respiratoryRate
        self.vo2Max = vo2Max
    }

    /// 完全沒有資料的一天。
    public static let empty = HeartSummary(
        heartRate: .empty(unit: HealthUnit.countPerMinute),
        restingHeartRate: .empty(unit: HealthUnit.countPerMinute),
        hrvSDNN: .empty(unit: HealthUnit.millisecond),
        bloodOxygen: .empty(unit: HealthUnit.percent),
        respiratoryRate: .empty(unit: HealthUnit.countPerMinute),
        vo2Max: .empty(unit: HealthUnit.vo2Max)
    )

    enum CodingKeys: String, CodingKey {
        case heartRate = "heart_rate"
        case restingHeartRate = "resting_heart_rate"
        case hrvSDNN = "hrv_sdnn"
        case bloodOxygen = "blood_oxygen"
        case respiratoryRate = "respiratory_rate"
        case vo2Max = "vo2_max"
    }
}

/// 睡眠各階段的分鐘數。
public struct SleepStages: Codable, Hashable, Sendable {
    public let awake: Double?
    public let rem: Double?
    public let core: Double?
    public let deep: Double?
    public let unspecified: Double?

    public init(
        awake: Double? = nil,
        rem: Double? = nil,
        core: Double? = nil,
        deep: Double? = nil,
        unspecified: Double? = nil
    ) {
        self.awake = awake
        self.rem = rem
        self.core = core
        self.deep = deep
        self.unspecified = unspecified
    }

    /// 沒有睡眠資料的一天。
    public static let empty = SleepStages()

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(awake, forKey: .awake)
        try container.encode(rem, forKey: .rem)
        try container.encode(core, forKey: .core)
        try container.encode(deep, forKey: .deep)
        try container.encode(unspecified, forKey: .unspecified)
    }
}

/// 睡眠摘要。
public struct SleepSummary: Codable, Hashable, Sendable {
    /// `attribution` 欄位的固定值：睡眠歸屬於入睡日。
    public static let bedtimeDateAttribution = "bedtime_date"

    /// 明示歸屬規則，避免消費端猜測跨夜睡眠算在哪一天。
    ///
    /// 常數而非可設定的屬性：有初始值的 `let` 會被排除在 Codable 合成之外，
    /// 所以建構與解碼兩條路都寫不進別的值，歸屬規則不會被靜默改掉。
    public let attribution = SleepSummary.bedtimeDateAttribution
    public let start: ISO8601Timestamp?
    public let end: ISO8601Timestamp?
    public let timeInBedMinutes: Double?
    public let asleepMinutes: Double?
    public let stagesMinutes: SleepStages
    public let sources: [String]

    public init(
        start: ISO8601Timestamp? = nil,
        end: ISO8601Timestamp? = nil,
        timeInBedMinutes: Double? = nil,
        asleepMinutes: Double? = nil,
        stagesMinutes: SleepStages = .empty,
        sources: [String] = []
    ) {
        self.start = start
        self.end = end
        self.timeInBedMinutes = timeInBedMinutes
        self.asleepMinutes = asleepMinutes
        self.stagesMinutes = stagesMinutes
        self.sources = sources
    }

    /// 沒有睡眠資料的一天。
    public static let empty = SleepSummary()

    enum CodingKeys: String, CodingKey {
        case attribution
        case start
        case end
        case timeInBedMinutes = "time_in_bed_min"
        case asleepMinutes = "asleep_min"
        case stagesMinutes = "stages_min"
        case sources
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(attribution, forKey: .attribution)
        try container.encode(start, forKey: .start)
        try container.encode(end, forKey: .end)
        try container.encode(timeInBedMinutes, forKey: .timeInBedMinutes)
        try container.encode(asleepMinutes, forKey: .asleepMinutes)
        try container.encode(stagesMinutes, forKey: .stagesMinutes)
        try container.encode(sources, forKey: .sources)
    }
}

/// 身體組成。
public struct BodySummary: Codable, Hashable, Sendable {
    public let weight: ScalarMetric
    public let bodyFatPercentage: ScalarMetric

    public init(weight: ScalarMetric, bodyFatPercentage: ScalarMetric) {
        self.weight = weight
        self.bodyFatPercentage = bodyFatPercentage
    }

    /// 完全沒有資料的一天。
    public static let empty = BodySummary(
        weight: .empty(unit: HealthUnit.kilogram),
        bodyFatPercentage: .empty(unit: HealthUnit.percent)
    )

    enum CodingKeys: String, CodingKey {
        case weight
        case bodyFatPercentage = "body_fat_percentage"
    }
}

/// 一筆運動紀錄。
public struct Workout: Codable, Hashable, Sendable {
    public let type: String
    public let start: ISO8601Timestamp
    public let end: ISO8601Timestamp
    public let durationMinutes: Double
    public let activeEnergy: MeasurementValue
    public let distance: MeasurementValue
    public let averageHeartRate: MeasurementValue
    public let maximumHeartRate: MeasurementValue
    public let source: String

    public init(
        type: String,
        start: ISO8601Timestamp,
        end: ISO8601Timestamp,
        durationMinutes: Double,
        activeEnergy: MeasurementValue,
        distance: MeasurementValue,
        averageHeartRate: MeasurementValue,
        maximumHeartRate: MeasurementValue,
        source: String
    ) {
        self.type = type
        self.start = start
        self.end = end
        self.durationMinutes = durationMinutes
        self.activeEnergy = activeEnergy
        self.distance = distance
        self.averageHeartRate = averageHeartRate
        self.maximumHeartRate = maximumHeartRate
        self.source = source
    }

    enum CodingKeys: String, CodingKey {
        case type
        case start
        case end
        case durationMinutes = "duration_min"
        case activeEnergy = "active_energy"
        case distance
        case averageHeartRate = "avg_heart_rate"
        case maximumHeartRate = "max_heart_rate"
        case source
    }
}
