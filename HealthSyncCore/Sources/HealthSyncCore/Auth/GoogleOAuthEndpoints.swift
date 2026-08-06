import Foundation

/// HTTP 傳輸的注入點。
///
/// Core 只組請求、解回應，不碰網路；App 端以 URLSession 實作，測試注入假傳輸。
public protocol HTTPTransporting: Sendable {
    func send(_ request: URLRequest) async throws -> (data: Data, statusCode: Int)
}

/// Google OAuth 端點的請求組裝與回應解析。全部是純函式，CI 可測。
public enum GoogleOAuthEndpoints {
    static let authorizationEndpoint = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    static let tokenEndpoint = URL(string: "https://oauth2.googleapis.com/token")!
    static let revokeEndpoint = URL(string: "https://oauth2.googleapis.com/revoke")!

    /// 請求的 scope：Drive 只碰本 App 建的檔案（`drive.file`），加基本身分取得 email。
    static let scope = "https://www.googleapis.com/auth/drive.file openid email"

    // MARK: - 授權

    /// 授權頁的 URL。
    public static func authorizationURL(
        configuration: GoogleOAuthConfiguration,
        state: String,
        codeChallenge: String
    ) -> URL {
        var components = URLComponents(url: authorizationEndpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: configuration.clientID),
            URLQueryItem(name: "redirect_uri", value: configuration.redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state)
        ]
        return components.url!
    }

    /// 從 callback URL 取出授權碼。
    ///
    /// `state` 不符就整份丟棄——那不是我們發出的請求的回應。
    public static func parseCallback(url: URL, expectedState: String) throws -> String {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first { $0.name == name }?.value
        }

        if let error = value("error") {
            // 使用者在授權頁按了拒絕/取消。這不是故障，呼叫端回中性狀態。
            guard error != "access_denied" else { throw GoogleAuthError.authorizationDenied }
            throw GoogleAuthError.malformedResponse("授權失敗：\(error)")
        }
        guard value("state") == expectedState else {
            throw GoogleAuthError.stateMismatch
        }
        guard let code = value("code"), !code.isEmpty else {
            throw GoogleAuthError.malformedResponse("callback 缺 code")
        }
        return code
    }

    // MARK: - Token 端點

    /// 授權碼換 token。
    public static func tokenExchangeRequest(
        configuration: GoogleOAuthConfiguration,
        code: String,
        codeVerifier: String
    ) -> URLRequest {
        formRequest(url: tokenEndpoint, fields: [
            ("client_id", configuration.clientID),
            ("code", code),
            ("code_verifier", codeVerifier),
            ("grant_type", "authorization_code"),
            ("redirect_uri", configuration.redirectURI)
        ])
    }

    /// refresh token 換新 access token。
    public static func refreshRequest(
        configuration: GoogleOAuthConfiguration,
        refreshToken: String
    ) -> URLRequest {
        formRequest(url: tokenEndpoint, fields: [
            ("client_id", configuration.clientID),
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken)
        ])
    }

    /// 撤銷 token（解除連結時盡力而為）。
    public static func revokeRequest(token: String) -> URLRequest {
        formRequest(url: revokeEndpoint, fields: [("token", token)])
    }

    /// 解析 token 端點的回應。
    ///
    /// - Parameters:
    ///   - existing: refresh 流程沿用的舊值：Google 的 refresh 回應不再附
    ///     refresh_token，id_token 也可能缺席，缺什麼就從舊 token 帶什麼。
    public static func parseTokenResponse(
        data: Data,
        statusCode: Int,
        now: Date,
        existing: GoogleTokens? = nil
    ) throws -> GoogleTokens {
        guard statusCode == 200 else {
            let message = (try? JSONDecoder().decode(TokenErrorBody.self, from: data))?.error
                ?? String(decoding: data, as: UTF8.self)
            // invalid_grant 是「refresh token 死了」的專屬訊號：權限被撤銷或久未使用。
            // 它與暫時性錯誤的分野決定上傳流程要重試還是請使用者重新連結。
            guard message != "invalid_grant" else { throw GoogleAuthError.reauthorizationRequired }
            throw GoogleAuthError.tokenEndpointFailed(statusCode: statusCode, message: message)
        }

        let body: TokenSuccessBody
        do {
            body = try JSONDecoder().decode(TokenSuccessBody.self, from: data)
        } catch {
            throw GoogleAuthError.malformedResponse("token 回應無法解碼：\(error)")
        }
        guard let refreshToken = body.refreshToken ?? existing?.refreshToken else {
            throw GoogleAuthError.malformedResponse("token 回應與既有狀態都沒有 refresh_token")
        }

        return GoogleTokens(
            accessToken: body.accessToken,
            refreshToken: refreshToken,
            expiresAt: now.addingTimeInterval(TimeInterval(body.expiresIn)),
            email: body.idToken.flatMap(email(fromIDToken:)) ?? existing?.email
        )
    }

    /// 從 id_token（JWT）取出 email。
    ///
    /// 只做顯示，不做身分判斷，所以不驗簽章——驗了也只是自己驗自己拿來顯示的字串。
    static func email(fromIDToken idToken: String) -> String? {
        let segments = idToken.split(separator: ".")
        guard segments.count >= 2,
              let payload = Data(base64URLEncoded: String(segments[1])),
              let claims = try? JSONDecoder().decode(IDTokenClaims.self, from: payload) else {
            return nil
        }
        return claims.email
    }

    // MARK: - 私有

    private static func formRequest(url: URL, fields: [(String, String)]) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = fields
            .map { "\($0.0)=\(formEncode($0.1))" }
            .joined(separator: "&")
            .data(using: .utf8)
        return request
    }

    private static func formEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private struct TokenSuccessBody: Decodable {
        let accessToken: String
        let expiresIn: Int
        let refreshToken: String?
        let idToken: String?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case expiresIn = "expires_in"
            case refreshToken = "refresh_token"
            case idToken = "id_token"
        }
    }

    private struct TokenErrorBody: Decodable {
        let error: String
    }

    private struct IDTokenClaims: Decodable {
        let email: String?
    }
}
