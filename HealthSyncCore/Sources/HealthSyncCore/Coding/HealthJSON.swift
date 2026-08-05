import Foundation

/// Daily JSON 與 sync state 的編解碼入口。
///
/// 全專案共用同一組設定：sorted keys + pretty printing 讓輸出對人類可讀，
/// 且同一份輸入必得同一串位元組——沒有這個保證，就無法用「檔案有沒有變」判斷要不要重新上傳。
public enum HealthJSON {
    /// 產生一個設定好的編碼器。
    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        // withoutEscapingSlashes：不加了 `count/min` 會被寫成 `count\/min`，人讀起來很吵。
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    /// 產生一個設定好的解碼器。
    public static func makeDecoder() -> JSONDecoder {
        JSONDecoder()
    }

    public static func encode(_ value: some Encodable) throws -> Data {
        try makeEncoder().encode(value)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try makeDecoder().decode(type, from: data)
    }
}
