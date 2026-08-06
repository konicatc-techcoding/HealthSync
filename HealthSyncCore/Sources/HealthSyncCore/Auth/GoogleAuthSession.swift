import Foundation

/// Google 帳號連結的流程協調者。
///
/// 是 actor：token 的讀、換新、回寫是讀改寫，兩個並發的 `validAccessToken()`
/// 沒有序列化就會各自拿舊 refresh token 換一次新的。授權視窗與 Keychain
/// 屬 App 端，這裡只負責請求組裝、回應解析與保存決策，全部可測。
public actor GoogleAuthSession {
    /// 一次授權請求的隨行資料：App 端開完視窗後帶著它回來完成交換。
    public struct AuthorizationRequest: Sendable {
        public let url: URL
        public let state: String
        public let codeVerifier: String
        public let callbackScheme: String
    }

    /// access token 剩不到這個秒數就先換新，不要拿著快過期的 token 去打 API。
    static let expiryMargin: TimeInterval = 60

    public nonisolated let configuration: GoogleOAuthConfiguration
    private let store: any GoogleTokenStoring
    private let transport: any HTTPTransporting
    private let now: @Sendable () -> Date

    public init(
        configuration: GoogleOAuthConfiguration,
        store: any GoogleTokenStoring,
        transport: any HTTPTransporting,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.configuration = configuration
        self.store = store
        self.transport = transport
        self.now = now
    }

    // MARK: - 連結狀態

    /// 已連結的帳號 email；未連結時為 `nil`（已連結但拿不到 email 時為空字串）。
    public func linkedEmail() -> String? {
        guard let tokens = try? store.load() else { return nil }
        return tokens.email ?? ""
    }

    public func isLinked() -> Bool {
        (try? store.load()) != nil
    }

    // MARK: - 授權流程

    /// 產生授權 URL 與本次請求的 PKCE／state。
    public func beginAuthorization() throws -> AuthorizationRequest {
        guard configuration.isConfigured else { throw GoogleAuthError.notConfigured }
        let pkce = PKCE()
        let state = PKCE.randomState()
        return AuthorizationRequest(
            url: GoogleOAuthEndpoints.authorizationURL(
                configuration: configuration,
                state: state,
                codeChallenge: pkce.challenge
            ),
            state: state,
            codeVerifier: pkce.verifier,
            callbackScheme: configuration.callbackScheme
        )
    }

    /// 以 callback URL 完成授權：驗 state、換 token、保存。
    ///
    /// 中途任何一步失敗都不會留下半套 token——保存是最後一步。
    @discardableResult
    public func completeAuthorization(
        callbackURL: URL,
        state: String,
        codeVerifier: String
    ) async throws -> GoogleTokens {
        let code = try GoogleOAuthEndpoints.parseCallback(url: callbackURL, expectedState: state)
        let (data, statusCode) = try await transport.send(
            GoogleOAuthEndpoints.tokenExchangeRequest(
                configuration: configuration,
                code: code,
                codeVerifier: codeVerifier
            )
        )
        let tokens = try GoogleOAuthEndpoints.parseTokenResponse(data: data, statusCode: statusCode, now: now())
        try store.save(tokens)
        return tokens
    }

    // MARK: - Token 供應

    /// 給上傳流程的有效 access token。
    ///
    /// 未過期直接給；快過期就以 refresh token 換新並回寫。refresh 被拒
    /// （`invalid_grant`）時清掉保存並拋 `reauthorizationRequired`——
    /// 死掉的 refresh token 留著只會讓每次上傳都失敗一遍，
    /// 清掉讓 UI 立刻回到「未連結」，使用者才知道要重新連結。
    public func validAccessToken() async throws -> String {
        guard let tokens = try store.load() else { throw GoogleAuthError.notLinked }
        if tokens.expiresAt.timeIntervalSince(now()) > Self.expiryMargin {
            return tokens.accessToken
        }

        let (data, statusCode) = try await transport.send(
            GoogleOAuthEndpoints.refreshRequest(configuration: configuration, refreshToken: tokens.refreshToken)
        )
        let refreshed: GoogleTokens
        do {
            refreshed = try GoogleOAuthEndpoints.parseTokenResponse(
                data: data,
                statusCode: statusCode,
                now: now(),
                existing: tokens
            )
        } catch GoogleAuthError.reauthorizationRequired {
            try? store.clear()
            throw GoogleAuthError.reauthorizationRequired
        }
        try store.save(refreshed)
        return refreshed.accessToken
    }

    // MARK: - 解除連結

    /// 解除連結：盡力撤銷、必定清除。
    ///
    /// revoke 失敗（離線、Google 端錯誤）不阻擋——本機清掉後 App 已回未連結，
    /// 殘留在 Google 端的授權可由使用者在帳號設定頁撤銷。拋錯只來自清除本身。
    public func disconnect() async throws {
        if let tokens = try? store.load() {
            _ = try? await transport.send(GoogleOAuthEndpoints.revokeRequest(token: tokens.refreshToken))
        }
        try store.clear()
    }
}
