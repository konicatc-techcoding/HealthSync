import Foundation
import HealthKit
import HealthSyncCore

/// `HealthSampleSource` 的 HealthKit 實作。
///
/// 這一層刻意薄：只做「HealthKit 的東西 → 中性樣本」的翻譯，不做任何會影響資料正確性的判斷。
/// CI 不 build 這裡的測試（App target 沒有測試 target），所以凡是需要被測的邏輯都留在 Core。
///
/// 是 actor 而不是加 `@unchecked Sendable`：`HKHealthStore` 不是 Sendable，
/// 讓 actor 保護它比自己宣稱安全可靠。
actor HealthKitSampleSource: HealthSampleSource {
    private let store = HKHealthStore()
    private let timeZone: TimeZone

    init(timeZone: TimeZone = .current) {
        self.timeZone = timeZone
    }

    /// 本 App 只讀不寫，所以 share 集合永遠是空的。
    private static var readTypes: Set<HKObjectType> {
        Set(HealthSampleTypeIdentifier.allCases.compactMap(objectType(for:)))
    }

    func requestReadAuthorization() async throws {
        try await store.requestAuthorization(toShare: [], read: Self.readTypes)
    }

    func hasCompletedAuthorizationRequest() async throws -> Bool {
        let status = try await store.statusForAuthorizationRequest(toShare: [], read: Self.readTypes)
        // `.unnecessary` 的意思是「不需要再問了」，也就是對話已經跑完。
        // 使用者在對話裡拒絕了什麼，這裡看不到也不該看到——那只會反映在筆數上。
        return status == .unnecessary
    }

    func readBatch(
        type: HealthSampleTypeIdentifier,
        since startDate: CalendarDate,
        until endDate: CalendarDate?,
        anchor: HealthQueryAnchor?,
        limit: Int
    ) async throws -> HealthSourceBatch {
        guard let sampleType = Self.objectType(for: type) as? HKSampleType else {
            throw HealthSampleSourceError.unsupportedType(type)
        }

        let decodedAnchor = try Self.decodeAnchor(anchor)
        // 下界解析不出來就拋錯，絕不把 nil 傳進 predicate：
        // 無下界的查詢會靜默讀取全部歷史，固定起點等於失效。
        guard let lowerBound = startDate.startOfDay(in: timeZone) else {
            throw HealthSampleSourceError.invalidStartDate(startDate)
        }
        // 上界含 endDate 當天整天：排除的是隔天起點之後才開始的樣本。
        // 與下界同理，指定了卻解析不出來必須是明確的錯，不能靜默變成讀到現在。
        var upperBound: Date?
        if let endDate {
            guard let exclusiveEnd = endDate.adding(days: 1, in: timeZone)?.startOfDay(in: timeZone) else {
                throw HealthSampleSourceError.invalidEndDate(endDate)
            }
            upperBound = exclusiveEnd
        }
        let predicate = HKQuery.predicateForSamples(
            withStart: lowerBound,
            end: upperBound,
            options: [.strictStartDate]
        )

        return try await withCheckedThrowingContinuation { continuation in
            let query = HKAnchoredObjectQuery(
                type: sampleType,
                predicate: predicate,
                anchor: decodedAnchor,
                limit: limit
            ) { _, samples, deletedObjects, newAnchor, error in
                if let error {
                    continuation.resume(throwing: Self.translate(error))
                    return
                }
                let samples = samples ?? []
                // anchored query 的 `limit` 預算涵蓋「新增樣本＋刪除墓碑」合計。
                // 只數新增樣本的話，墓碑吃掉預算的批次（Garmin 重新同步會大量刪舊重寫）
                // 會讓 hasMore 誤判為 false，reader 提早收工、後面的日子整段消失。
                let journalCount = samples.count + (deletedObjects?.count ?? 0)
                // 轉成中性型別之後才跨出這個 closure：HealthKit 的型別不是 Sendable，
                // 也不該讓它們流進 Core。
                continuation.resume(
                    returning: HealthSourceBatch(
                        payload: Self.payload(for: type, samples: samples),
                        rawCount: journalCount,
                        anchor: Self.encodeAnchor(newAnchor),
                        hasMore: journalCount >= limit
                    )
                )
            }
            store.execute(query)
        }
    }

    // MARK: - 型別對應

    private static func objectType(for identifier: HealthSampleTypeIdentifier) -> HKObjectType? {
        switch identifier {
        case .sleepAnalysis:
            return HKCategoryType(.sleepAnalysis)
        case .workout:
            return HKObjectType.workoutType()
        default:
            return quantityType(for: identifier)
        }
    }

    private static func quantityType(for identifier: HealthSampleTypeIdentifier) -> HKQuantityType? {
        switch identifier {
        case .stepCount: return HKQuantityType(.stepCount)
        case .walkingRunningDistance: return HKQuantityType(.distanceWalkingRunning)
        case .activeEnergyBurned: return HKQuantityType(.activeEnergyBurned)
        case .exerciseTime: return HKQuantityType(.appleExerciseTime)
        case .heartRate: return HKQuantityType(.heartRate)
        case .restingHeartRate: return HKQuantityType(.restingHeartRate)
        case .heartRateVariabilitySDNN: return HKQuantityType(.heartRateVariabilitySDNN)
        case .oxygenSaturation: return HKQuantityType(.oxygenSaturation)
        case .respiratoryRate: return HKQuantityType(.respiratoryRate)
        case .vo2Max: return HKQuantityType(.vo2Max)
        case .bodyMass: return HKQuantityType(.bodyMass)
        case .bodyFatPercentage: return HKQuantityType(.bodyFatPercentage)
        case .sleepAnalysis, .workout: return nil
        }
    }

    /// 每個型別的 HealthKit 單位，必須換算成 `HealthSampleTypeIdentifier.unit` 宣告的那個。
    private static func unit(for identifier: HealthSampleTypeIdentifier) -> HKUnit? {
        switch identifier {
        case .stepCount: return .count()
        case .walkingRunningDistance: return .meter()
        case .activeEnergyBurned: return .kilocalorie()
        case .exerciseTime: return .minute()
        case .heartRate, .restingHeartRate, .respiratoryRate: return HKUnit.count().unitDivided(by: .minute())
        case .heartRateVariabilitySDNN: return .secondUnit(with: .milli)
        case .oxygenSaturation, .bodyFatPercentage: return .percent()
        // 明確組合 mL/(kg·min)。不用字串形式的單位解析：
        // 那是左結合的，"ml/kg*min" 可能被讀成 (ml/kg)*min，與正確單位差了 min²。
        case .vo2Max:
            return HKUnit.literUnit(with: .milli)
                .unitDivided(by: HKUnit.gramUnit(with: .kilo).unitMultiplied(by: .minute()))
        case .bodyMass: return .gramUnit(with: .kilo)
        case .sleepAnalysis, .workout: return nil
        }
    }

    /// HealthKit 的 percent 是 0～1 的比例，schema 要的是 0～100。
    private static func scale(for identifier: HealthSampleTypeIdentifier) -> Double {
        switch identifier {
        case .oxygenSaturation, .bodyFatPercentage: return 100
        default: return 1
        }
    }

    // MARK: - 樣本翻譯

    private static func payload(
        for identifier: HealthSampleTypeIdentifier,
        samples: [HKSample]
    ) -> HealthSampleBatchPayload {
        switch identifier.kind {
        case .quantity:
            return .quantity(samples.compactMap { quantitySample($0, as: identifier) })
        case .sleep:
            return .sleep(samples.compactMap(sleepSample))
        case .workout:
            return .workouts(samples.compactMap(workoutSample))
        }
    }

    private static func quantitySample(
        _ sample: HKSample,
        as identifier: HealthSampleTypeIdentifier
    ) -> QuantitySample? {
        guard let sample = sample as? HKQuantitySample,
              let unit = unit(for: identifier),
              let contractUnit = identifier.unit else {
            return nil
        }
        return QuantitySample(
            type: identifier,
            value: sample.quantity.doubleValue(for: unit) * scale(for: identifier),
            unit: contractUnit,
            sourceName: sample.sourceRevision.source.name,
            sourceBundleIdentifier: sample.sourceRevision.source.bundleIdentifier,
            start: sample.startDate,
            end: sample.endDate
        )
    }

    private static func sleepSample(_ sample: HKSample) -> SleepSample? {
        guard let sample = sample as? HKCategorySample,
              let value = HKCategoryValueSleepAnalysis(rawValue: sample.value) else {
            return nil
        }
        let stage: SleepStage
        switch value {
        case .inBed: stage = .inBed
        case .awake: stage = .awake
        case .asleepREM: stage = .rem
        case .asleepCore: stage = .core
        case .asleepDeep: stage = .deep
        case .asleepUnspecified: stage = .unspecified
        @unknown default: stage = .unspecified
        }
        return SleepSample(
            stage: stage,
            sourceName: sample.sourceRevision.source.name,
            sourceBundleIdentifier: sample.sourceRevision.source.bundleIdentifier,
            start: sample.startDate,
            end: sample.endDate
        )
    }

    private static func workoutSample(_ sample: HKSample) -> WorkoutSample? {
        guard let workout = sample as? HKWorkout else { return nil }

        func statistic(_ type: HKQuantityTypeIdentifier, _ unit: HKUnit, average: Bool = false, maximum: Bool = false) -> Double? {
            guard let statistics = workout.statistics(for: HKQuantityType(type)) else { return nil }
            let quantity: HKQuantity?
            if average {
                quantity = statistics.averageQuantity()
            } else if maximum {
                quantity = statistics.maximumQuantity()
            } else {
                quantity = statistics.sumQuantity()
            }
            return quantity?.doubleValue(for: unit)
        }

        let beatsPerMinute = HKUnit.count().unitDivided(by: .minute())
        let distance = statistic(.distanceWalkingRunning, .meter())
            ?? statistic(.distanceCycling, .meter())
            ?? statistic(.distanceSwimming, .meter())

        return WorkoutSample(
            type: activityName(workout.workoutActivityType),
            start: workout.startDate,
            end: workout.endDate,
            activeEnergyKilocalories: statistic(.activeEnergyBurned, .kilocalorie()),
            distanceMeters: distance,
            averageHeartRate: statistic(.heartRate, beatsPerMinute, average: true),
            maximumHeartRate: statistic(.heartRate, beatsPerMinute, maximum: true),
            sourceName: workout.sourceRevision.source.name,
            sourceBundleIdentifier: workout.sourceRevision.source.bundleIdentifier
        )
    }

    private static func activityName(_ type: HKWorkoutActivityType) -> String {
        switch type {
        case .running: return "running"
        case .walking: return "walking"
        case .cycling: return "cycling"
        case .swimming: return "swimming"
        case .hiking: return "hiking"
        case .yoga: return "yoga"
        case .functionalStrengthTraining: return "functional_strength_training"
        case .traditionalStrengthTraining: return "traditional_strength_training"
        case .highIntensityIntervalTraining: return "high_intensity_interval_training"
        case .elliptical: return "elliptical"
        case .rowing: return "rowing"
        case .stairClimbing: return "stair_climbing"
        case .coreTraining: return "core_training"
        case .other: return "other"
        // 不認識的類型保留原始編號，總比全部塞成 "other" 之後查不出來好。
        default: return "activity_\(type.rawValue)"
        }
    }

    // MARK: - Anchor

    private static func decodeAnchor(_ anchor: HealthQueryAnchor?) throws -> HKQueryAnchor? {
        guard let anchor else { return nil }
        guard let data = Data(base64Encoded: anchor.rawValue),
              let decoded = try? NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: data) else {
            // 解不開的 anchor 就是不能用的 anchor。回報出去讓讀取層重設，
            // 而不是默默當成 nil——那會讓上層以為這是一次正常的增量讀取。
            throw HealthSampleSourceError.anchorRejected
        }
        return decoded
    }

    private static func encodeAnchor(_ anchor: HKQueryAnchor?) -> HealthQueryAnchor? {
        guard let anchor,
              let data = try? NSKeyedArchiver.archivedData(withRootObject: anchor, requiringSecureCoding: true) else {
            return nil
        }
        return HealthQueryAnchor(rawValue: data.base64EncodedString())
    }

    private static func translate(_ error: any Error) -> any Error {
        guard let hkError = error as? HKError else { return error }
        switch hkError.code {
        case .errorInvalidArgument, .errorDatabaseInaccessible:
            return HealthSampleSourceError.anchorRejected
        default:
            return error
        }
    }
}
