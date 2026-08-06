import Foundation

/// HealthKit 的 anchor，對 Core 而言是不透明的字串。
///
/// 以 base64 字串保存，`sync_state.json` 的 `anchors` 直接存這個值。
public struct HealthQueryAnchor: Hashable, Sendable, Codable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }
}

/// 讀取層向下游要一批樣本時拿到的東西。
public struct HealthSourceBatch: Hashable, Sendable {
    public let payload: HealthSampleBatchPayload
    /// 來源本批消耗的日誌條目數（新增樣本＋刪除墓碑），供 reader 判斷是否續讀與防止空轉。
    ///
    /// 與 `payload.count` 是兩回事：翻譯失敗的樣本會被丟掉、刪除墓碑不進 payload，
    /// payload 可能比較少甚至為空。迴圈要不要繼續讀必須看這個數字——
    /// 用翻譯後的數字判斷，系統性翻譯失敗或整批皆墓碑會讓讀取在還有資料時提早收工。
    /// 墓碑的典型來源：Garmin Connect 重新同步時刪舊重寫（修正後的資料蓋掉暫定值）。
    public let rawCount: Int
    /// 讀到這一批之後的新 anchor。讀取層不持久化它，原樣往上交。
    public let anchor: HealthQueryAnchor?
    /// 這個型別是否還有更多樣本沒讀完。
    public let hasMore: Bool

    public init(payload: HealthSampleBatchPayload, rawCount: Int, anchor: HealthQueryAnchor?, hasMore: Bool) {
        self.payload = payload
        self.rawCount = rawCount
        self.anchor = anchor
        self.hasMore = hasMore
    }
}

/// 樣本來源的錯誤。
public enum HealthSampleSourceError: Error, Equatable {
    /// HealthKit 不接受這個 anchor（例如資料庫被重建過）。
    ///
    /// 讀取層收到它時會重設 anchor 從起始日重讀，所以 adapter 該回報這個錯，
    /// 而不是把它翻譯成「讀到 0 筆」——那會讓上層以為那段期間真的沒有資料。
    case anchorRejected
    /// 這個實作不支援該型別。
    case unsupportedType(HealthSampleTypeIdentifier)
    /// 查詢下界無法轉成時間點。
    ///
    /// 靜默略過下界的話，查詢會退化成無下界的全歷史讀取——固定起點失效，
    /// 而且失效的方向是「讀更多」而不是報錯。這種失效必須是明確的錯。
    case invalidStartDate(CalendarDate)
    /// 查詢上界無法轉成時間點。與下界同理：靜默略過會讀到比要求更多的資料。
    case invalidEndDate(CalendarDate)
}

/// 原始樣本的來源。
///
/// 實作在 App 端（`Services/HealthKit/`），因為只有那裡能 import HealthKit。
/// 這個 protocol 的存在就是為了讓 Core 的邏輯能用假來源測試——
/// CI 不 build App target，寫在那邊的判斷等於沒有測試網。
public protocol HealthSampleSource: Sendable {
    /// 請求授權。只請求讀取，永遠不請求寫入。
    func requestReadAuthorization() async throws

    /// 授權對話是否已經跑完。
    ///
    /// 這與「讀到幾筆」是兩件獨立的事：對話跑完但使用者拒絕某個型別時，
    /// 那個型別會回 0 筆，而 0 筆本身不代表任何結論。
    func hasCompletedAuthorizationRequest() async throws -> Bool

    /// 讀一批樣本。
    ///
    /// - Parameters:
    ///   - type: 要讀的型別。
    ///   - startDate: 查詢下界；`anchor` 為 nil 時從這一天開始全量讀。
    ///   - endDate: 查詢上界（含當天整天）；nil 代表讀到現在。
    ///     髒日重算靠它把重讀限制在 ±1 天視窗，不必掃到今天。
    ///   - anchor: 上次的游標，第一次讀傳 nil。
    ///   - limit: 這一批最多幾筆。
    func readBatch(
        type: HealthSampleTypeIdentifier,
        since startDate: CalendarDate,
        until endDate: CalendarDate?,
        anchor: HealthQueryAnchor?,
        limit: Int
    ) async throws -> HealthSourceBatch
}
