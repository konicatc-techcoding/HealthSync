import Foundation
@testable import HealthSyncCore

/// 可程式化的假樣本來源。
///
/// Core 的測試不該需要 HealthKit，也不該需要實機——讀取層的邏輯全部靠這個替身驗證。
actor StubHealthSampleSource: HealthSampleSource {
    /// 每個型別預先排好的批次，依序回傳。
    private var scripted: [HealthSampleTypeIdentifier: [HealthSourceBatch]]
    /// 這些型別在第一次被讀時拒絕 anchor（只拒絕帶 anchor 的請求）。
    private var typesRejectingAnchor: Set<HealthSampleTypeIdentifier>
    private let authorizationCompleted: Bool

    private(set) var requestedAuthorization = false
    private(set) var requestedLimits: [Int] = []
    /// 收到的呼叫序，用來驗證重設路徑與日期範圍。
    private(set) var calls: [(type: HealthSampleTypeIdentifier, since: CalendarDate, until: CalendarDate?, anchor: HealthQueryAnchor?)] = []
    private var cursors: [HealthSampleTypeIdentifier: Int] = [:]

    init(
        scripted: [HealthSampleTypeIdentifier: [HealthSourceBatch]] = [:],
        typesRejectingAnchor: Set<HealthSampleTypeIdentifier> = [],
        authorizationCompleted: Bool = true
    ) {
        self.scripted = scripted
        self.typesRejectingAnchor = typesRejectingAnchor
        self.authorizationCompleted = authorizationCompleted
    }

    func requestReadAuthorization() async throws {
        requestedAuthorization = true
    }

    func hasCompletedAuthorizationRequest() async throws -> Bool {
        authorizationCompleted
    }

    func readBatch(
        type: HealthSampleTypeIdentifier,
        since startDate: CalendarDate,
        until endDate: CalendarDate?,
        anchor: HealthQueryAnchor?,
        limit: Int
    ) async throws -> HealthSourceBatch {
        calls.append((type, startDate, endDate, anchor))
        requestedLimits.append(limit)

        if anchor != nil, typesRejectingAnchor.contains(type) {
            // 拒絕一次就好，重設之後要能正常讀完。
            typesRejectingAnchor.remove(type)
            throw HealthSampleSourceError.anchorRejected
        }

        let batches = scripted[type] ?? []
        let index = cursors[type, default: 0]
        guard index < batches.count else {
            return HealthSourceBatch(payload: .quantity([]), rawCount: 0, anchor: anchor, hasMore: false)
        }
        cursors[type] = index + 1
        return batches[index]
    }
}

enum SampleBuilder {
    static let taipei = TimeZone(identifier: "Asia/Taipei")!

    /// 以台北時間建立一個時間點。
    static func instant(_ raw: String) -> Date {
        guard let date = ISO8601Timestamp(rawValue: raw)?.date else {
            preconditionFailure("樣本時間格式錯誤：\(raw)")
        }
        return date
    }

    // `bundle` 預設空字串：歸不了類的來源沿用顯示名，所以既有測試直接以
    // 角色名當 source 傳入即可，行為與正規化前相同。要測分類路徑時才給 bundle。
    static func quantity(
        _ type: HealthSampleTypeIdentifier = .stepCount,
        value: Double = 100,
        source: String = "Garmin Connect",
        bundle: String = "",
        from start: String,
        to end: String
    ) -> QuantitySample {
        QuantitySample(
            type: type,
            value: value,
            unit: type.unit ?? HealthUnit.count,
            sourceName: source,
            sourceBundleIdentifier: bundle,
            start: instant(start),
            end: instant(end)
        )
    }

    static func sleep(
        stage: SleepStage = .core,
        source: String = "Garmin Connect",
        bundle: String = "",
        from start: String,
        to end: String
    ) -> SleepSample {
        SleepSample(stage: stage, sourceName: source, sourceBundleIdentifier: bundle, start: instant(start), end: instant(end))
    }

    static func workout(
        type: String = "running",
        source: String = "Garmin Connect",
        bundle: String = "",
        from start: String,
        to end: String
    ) -> WorkoutSample {
        WorkoutSample(
            type: type,
            start: instant(start),
            end: instant(end),
            activeEnergyKilocalories: 480.2,
            distanceMeters: 8021.4,
            averageHeartRate: 152.1,
            maximumHeartRate: 178,
            sourceName: source,
            sourceBundleIdentifier: bundle
        )
    }

    static func batch(
        _ samples: [QuantitySample],
        anchor: String?,
        hasMore: Bool = false,
        rawCount: Int? = nil
    ) -> HealthSourceBatch {
        HealthSourceBatch(
            payload: .quantity(samples),
            rawCount: rawCount ?? samples.count,
            anchor: anchor.map { HealthQueryAnchor(rawValue: $0) },
            hasMore: hasMore
        )
    }
}
