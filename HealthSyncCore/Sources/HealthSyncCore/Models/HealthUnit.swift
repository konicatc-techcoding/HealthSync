import Foundation

/// Daily JSON 裡 `unit` 欄位的字串常數。
///
/// 一律公制。這些字串是對外契約的一部分，AI Agent 直接讀它們判斷單位，
/// 所以集中在這裡並由測試盯著，避免各模組各自寫死而漂移。
public enum HealthUnit {
    /// 次數（步數等）。
    public static let count = "count"
    /// 公尺。
    public static let meter = "m"
    /// 公斤。
    public static let kilogram = "kg"
    /// 大卡。
    public static let kilocalorie = "kcal"
    /// 分鐘。
    public static let minute = "min"
    /// 每分鐘次數（心率、呼吸速率）。
    public static let countPerMinute = "count/min"
    /// 毫秒（HRV）。
    public static let millisecond = "ms"
    /// 百分比（血氧、體脂）。
    public static let percent = "%"
    /// 最大攝氧量。
    public static let vo2Max = "mL/min·kg"
}
