import Foundation

/// HealthSync 純邏輯層的命名空間。
///
/// 這一層不依賴 HealthKit、UIKit 或 SwiftUI，只依賴 Foundation，
/// 因此可以在 CI 上以 `swift test` 直接驗證。
public enum HealthSyncCore {
    /// 純邏輯層的版本號。
    public static let version = "0.1.0"
}
