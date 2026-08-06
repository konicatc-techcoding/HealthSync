import Foundation

/// Google OAuth 的組態。
///
/// client ID 不進版控，由 App 端從建置設定（xcconfig → Info.plist）讀入。
/// 空字串代表本機尚未設定：UI 顯示提示、`beginAuthorization` 拋明確錯誤，App 不崩潰。
public struct GoogleOAuthConfiguration: Sendable, Hashable {
    /// iOS 類型的 OAuth client ID，形如 `NNN-xxx.apps.googleusercontent.com`。
    public let clientID: String

    public init(clientID: String) {
        self.clientID = clientID
    }

    public var isConfigured: Bool {
        !clientID.isEmpty
    }

    /// client ID 的反轉形式，形如 `com.googleusercontent.apps.NNN-xxx`。
    ///
    /// Google 的 iOS 流程以它作為 callback 的 custom scheme。由 client ID 推導
    /// 而不是另設一個欄位——兩個值只要有機會分開設定，就有機會設成對不上。
    public var reversedClientID: String {
        clientID.split(separator: ".").reversed().joined(separator: ".")
    }

    /// 授權完成後導回的 redirect URI。
    public var redirectURI: String {
        "\(reversedClientID):/oauth2redirect"
    }

    /// `ASWebAuthenticationSession` 要攔截的 callback scheme。
    public var callbackScheme: String {
        reversedClientID
    }
}
