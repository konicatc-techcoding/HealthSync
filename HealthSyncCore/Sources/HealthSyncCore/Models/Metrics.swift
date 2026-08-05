import Foundation

// 這些型別的 `encode(to:)` 都是手寫的，而不是用合成版本。
// 合成版本對 Optional 會走 `encodeIfPresent`，沒資料時整個欄位消失；
// 契約要求的是欄位永遠在、值為 `null`，讓消費端不必區分「缺欄位」與「當天沒資料」。

/// 單一來源對某個累加型指標的小計，供稽核重複計算。
public struct SourceValue: Codable, Hashable, Sendable {
    public let name: String
    public let value: Double

    public init(name: String, value: Double) {
        self.name = name
        self.value = value
    }
}

/// 只有數值與單位的量，用在 workout 內的欄位。
public struct MeasurementValue: Codable, Hashable, Sendable {
    public let value: Double?
    public let unit: String

    public init(value: Double?, unit: String) {
        self.value = value
        self.unit = unit
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(value, forKey: .value)
        try container.encode(unit, forKey: .unit)
    }
}

/// 累加型指標（步數、距離、能量、運動分鐘）。
///
/// `value` 是去重後的當日總量，`bySource` 是各來源各自的小計；
/// 兩者並存才能看出「這 8432 步是不是同一批資料被兩個來源各記一次」。
public struct CumulativeMetric: Codable, Hashable, Sendable {
    public let value: Double?
    public let unit: String
    public let sources: [String]
    public let bySource: [SourceValue]

    public init(value: Double?, unit: String, sources: [String] = [], bySource: [SourceValue] = []) {
        self.value = value
        self.unit = unit
        self.sources = sources
        self.bySource = bySource
    }

    /// 沒有任何資料的當日值。
    public static func empty(unit: String) -> CumulativeMetric {
        CumulativeMetric(value: nil, unit: unit)
    }

    enum CodingKeys: String, CodingKey {
        case value
        case unit
        case sources
        case bySource = "by_source"
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(value, forKey: .value)
        try container.encode(unit, forKey: .unit)
        try container.encode(sources, forKey: .sources)
        try container.encode(bySource, forKey: .bySource)
    }
}

/// 單一數值型指標（靜止心率、VO₂ Max、體重、體脂）。
public struct ScalarMetric: Codable, Hashable, Sendable {
    public let value: Double?
    public let unit: String
    public let sources: [String]

    public init(value: Double?, unit: String, sources: [String] = []) {
        self.value = value
        self.unit = unit
        self.sources = sources
    }

    /// 沒有任何資料的當日值。
    public static func empty(unit: String) -> ScalarMetric {
        ScalarMetric(value: nil, unit: unit)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(value, forKey: .value)
        try container.encode(unit, forKey: .unit)
        try container.encode(sources, forKey: .sources)
    }
}

/// 取樣型指標的當日分佈（心率、HRV、血氧、呼吸速率）。
///
/// 這裡只定義統計量在 schema 中的位置與型別，計算邏輯屬於後續的彙整層。
public struct DistributionMetric: Codable, Hashable, Sendable {
    public let unit: String
    public let avg: Double?
    public let min: Double?
    public let max: Double?
    public let median: Double?
    public let p10: Double?
    public let p90: Double?
    public let sampleCount: Int?
    public let sources: [String]

    public init(
        unit: String,
        avg: Double? = nil,
        min: Double? = nil,
        max: Double? = nil,
        median: Double? = nil,
        p10: Double? = nil,
        p90: Double? = nil,
        sampleCount: Int? = nil,
        sources: [String] = []
    ) {
        self.unit = unit
        self.avg = avg
        self.min = min
        self.max = max
        self.median = median
        self.p10 = p10
        self.p90 = p90
        self.sampleCount = sampleCount
        self.sources = sources
    }

    /// 沒有任何取樣的當日值。
    public static func empty(unit: String) -> DistributionMetric {
        DistributionMetric(unit: unit)
    }

    enum CodingKeys: String, CodingKey {
        case unit
        case avg
        case min
        case max
        case median
        case p10
        case p90
        case sampleCount = "sample_count"
        case sources
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(unit, forKey: .unit)
        try container.encode(avg, forKey: .avg)
        try container.encode(min, forKey: .min)
        try container.encode(max, forKey: .max)
        try container.encode(median, forKey: .median)
        try container.encode(p10, forKey: .p10)
        try container.encode(p90, forKey: .p90)
        try container.encode(sampleCount, forKey: .sampleCount)
        try container.encode(sources, forKey: .sources)
    }
}
