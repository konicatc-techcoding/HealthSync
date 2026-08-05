import Foundation

/// 讀取層要處理的樣本型別。
///
/// raw value 就是 HealthKit 的識別字串：它同時是 `sync_state.json` 裡 `anchors` 的鍵，
/// 兩邊用同一組字串才不會在存檔與查詢之間對不起來。Core 本身不 import HealthKit，
/// 這裡只是把那組字串當作契約記下來。
public enum HealthSampleTypeIdentifier: String, Hashable, Sendable, Codable, CaseIterable {
    // MARK: 數量型別（12 種，對應 schema 的每一個數值指標）
    case stepCount = "HKQuantityTypeIdentifierStepCount"
    case walkingRunningDistance = "HKQuantityTypeIdentifierDistanceWalkingRunning"
    case activeEnergyBurned = "HKQuantityTypeIdentifierActiveEnergyBurned"
    case exerciseTime = "HKQuantityTypeIdentifierAppleExerciseTime"
    case heartRate = "HKQuantityTypeIdentifierHeartRate"
    case restingHeartRate = "HKQuantityTypeIdentifierRestingHeartRate"
    case heartRateVariabilitySDNN = "HKQuantityTypeIdentifierHeartRateVariabilitySDNN"
    case oxygenSaturation = "HKQuantityTypeIdentifierOxygenSaturation"
    case respiratoryRate = "HKQuantityTypeIdentifierRespiratoryRate"
    case vo2Max = "HKQuantityTypeIdentifierVO2Max"
    case bodyMass = "HKQuantityTypeIdentifierBodyMass"
    case bodyFatPercentage = "HKQuantityTypeIdentifierBodyFatPercentage"

    // MARK: 分類型別
    case sleepAnalysis = "HKCategoryTypeIdentifierSleepAnalysis"

    // MARK: Workout
    case workout = "HKWorkoutTypeIdentifier"

    /// 樣本的形狀，決定這個型別會回傳哪一種中性樣本。
    public enum Kind: Sendable {
        case quantity
        case sleep
        case workout
    }

    public var kind: Kind {
        switch self {
        case .sleepAnalysis: return .sleep
        case .workout: return .workout
        default: return .quantity
        }
    }

    /// 這個型別的數值單位；非數量型別為 `nil`。
    ///
    /// 讀取層在這裡就把單位釘死，adapter 必須換算成它，
    /// 後續彙整層才不用再猜每一筆的單位是什麼。
    public var unit: String? {
        switch self {
        case .stepCount: return HealthUnit.count
        case .walkingRunningDistance: return HealthUnit.meter
        case .activeEnergyBurned: return HealthUnit.kilocalorie
        case .exerciseTime: return HealthUnit.minute
        case .heartRate, .restingHeartRate, .respiratoryRate: return HealthUnit.countPerMinute
        case .heartRateVariabilitySDNN: return HealthUnit.millisecond
        case .oxygenSaturation, .bodyFatPercentage: return HealthUnit.percent
        case .vo2Max: return HealthUnit.vo2Max
        case .bodyMass: return HealthUnit.kilogram
        case .sleepAnalysis, .workout: return nil
        }
    }

    /// 只有數量型別。
    public static var quantityTypes: [HealthSampleTypeIdentifier] {
        allCases.filter { $0.kind == .quantity }
    }
}
