import Foundation

/// Google OAuth 的 token 組。
///
/// 保存屬於 App 端的 `GoogleTokenStoring` 實作（Keychain）；Core 只定義形狀與決策。
public struct GoogleTokens: Codable, Hashable, Sendable {
    public var accessToken: String
    /// 換新 access token 用。refresh 回應通常不再附它，沿用舊值。
    public var refreshToken: String
    /// access token 的過期時間點。
    public var expiresAt: Date
    /// 連結帳號的 email，來自 id_token；純顯示用，拿不到也不影響流程。
    public var email: String?

    public init(accessToken: String, refreshToken: String, expiresAt: Date, email: String? = nil) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.email = email
    }
}

/// token 的保存介面。
///
/// App 端以 Keychain 實作——token 是憑證，不落 UserDefaults 或檔案；
/// 測試注入記憶體版。方法是同步的：Keychain 本身是同步 API，
/// 呼叫端（`GoogleAuthSession` actor）自會序列化。
public protocol GoogleTokenStoring: Sendable {
    /// 讀取保存的 token；沒有連結過（或已清除）時回 `nil`。
    func load() throws -> GoogleTokens?
    /// 覆寫保存。
    func save(_ tokens: GoogleTokens) throws
    /// 清除保存的 token。原本就沒有時不是錯誤。
    func clear() throws
}

/// Google OAuth 的錯誤。
public enum GoogleAuthError: Error, Equatable {
    /// 尚未設定 client ID（本機設定檔缺席）。
    case notConfigured
    /// 尚未連結帳號。
    case notLinked
    /// 使用者在授權頁拒絕或取消（callback 帶 `error=access_denied`）。
    case authorizationDenied
    /// callback 的 `state` 與本次請求不符，回應不可信，直接丟棄。
    case stateMismatch
    /// callback 缺 `code`，或 token 回應缺必要欄位。
    case malformedResponse(String)
    /// refresh token 已失效（`invalid_grant`：權限被撤銷或過期）。
    ///
    /// 上傳流程據此辨識「需要使用者重新連結」，與暫時性的網路／伺服器錯誤分開。
    case reauthorizationRequired
    /// token 端點回了非預期的錯誤狀態。
    case tokenEndpointFailed(statusCode: Int, message: String)
}
