import Foundation
import XCTest
@testable import HealthSyncCore

/// 記憶體版 token 保存，對應 App 端的 Keychain 實作。
private final class InMemoryTokenStore: GoogleTokenStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: GoogleTokens?

    func load() throws -> GoogleTokens? { lock.withLock { tokens } }
    func save(_ new: GoogleTokens) throws { lock.withLock { tokens = new } }
    func clear() throws { lock.withLock { tokens = nil } }
}

/// 依序回放劇本的假傳輸。
private actor ScriptedTransport: HTTPTransporting {
    struct Response {
        let statusCode: Int
        let body: String
    }

    private var responses: [Response]
    private var failWithConnectionError = false
    private(set) var requests: [URLRequest] = []

    init(responses: [Response] = []) {
        self.responses = responses
    }

    func failEveryRequest() {
        failWithConnectionError = true
    }

    func send(_ request: URLRequest) async throws -> (data: Data, statusCode: Int) {
        requests.append(request)
        if failWithConnectionError { throw URLError(.notConnectedToInternet) }
        guard !responses.isEmpty else { throw URLError(.badServerResponse) }
        let response = responses.removeFirst()
        return (Data(response.body.utf8), response.statusCode)
    }
}

final class GoogleAuthTests: XCTestCase {
    private let configuration = GoogleOAuthConfiguration(clientID: "123-abc.apps.googleusercontent.com")
    private let now = Date(timeIntervalSince1970: 1_785_936_000)

    private func session(
        store: InMemoryTokenStore = InMemoryTokenStore(),
        transport: ScriptedTransport = ScriptedTransport(),
        configuration: GoogleOAuthConfiguration? = nil
    ) -> GoogleAuthSession {
        let now = now
        return GoogleAuthSession(
            configuration: configuration ?? self.configuration,
            store: store,
            transport: transport,
            now: { now }
        )
    }

    private func linkedTokens(expiresAt: Date) -> GoogleTokens {
        GoogleTokens(accessToken: "at-old", refreshToken: "rt-1", expiresAt: expiresAt, email: "user@example.com")
    }

    /// 只含 email claim 的 id_token（未簽章）：email 解析不驗簽，夠用。
    private func idToken(email: String) -> String {
        let header = Data("{}".utf8).base64URLEncodedString()
        let payload = Data(#"{"email":"\#(email)"}"#.utf8).base64URLEncodedString()
        return "\(header).\(payload).unsigned"
    }

    private func body(of request: URLRequest?) -> String {
        request?.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    // MARK: - PKCE

    /// RFC 7636 附錄 B 的已知向量：S256 的實作正確性以規範原文為準。
    func testPKCEMatchesTheRFCKnownVector() {
        let pkce = PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        XCTAssertEqual(pkce.challenge, "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    func testPKCEVerifierShapeAndDeterminism() {
        let random = PKCE()
        XCTAssertEqual(random.verifier.count, 43, "32 位元組的 base64url 是 43 字元，落在規範的 43–128")
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        XCTAssertTrue(random.verifier.unicodeScalars.allSatisfy(allowed.contains), "只允許 base64url 字元")

        let fixed = PKCE(randomBytes: Array(repeating: 0, count: 32))
        XCTAssertEqual(fixed.verifier, String(repeating: "A", count: 43), "相同位元組必須得到相同 verifier")
        XCTAssertNotEqual(fixed.challenge, fixed.verifier)
    }

    // MARK: - 組態

    func testReversedClientIDDrivesRedirectURIAndScheme() {
        XCTAssertEqual(configuration.reversedClientID, "com.googleusercontent.apps.123-abc")
        XCTAssertEqual(configuration.redirectURI, "com.googleusercontent.apps.123-abc:/oauth2redirect")
        XCTAssertEqual(configuration.callbackScheme, configuration.reversedClientID)
        XCTAssertFalse(GoogleOAuthConfiguration(clientID: "").isConfigured)
    }

    // MARK: - 授權 URL 與 callback

    func testAuthorizationURLCarriesEveryRequiredParameter() throws {
        let url = GoogleOAuthEndpoints.authorizationURL(
            configuration: configuration,
            state: "state-1",
            codeChallenge: "challenge-1"
        )

        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }

        XCTAssertTrue(url.absoluteString.hasPrefix("https://accounts.google.com/o/oauth2/v2/auth?"))
        XCTAssertEqual(value("client_id"), configuration.clientID)
        XCTAssertEqual(value("redirect_uri"), configuration.redirectURI)
        XCTAssertEqual(value("response_type"), "code")
        XCTAssertEqual(value("code_challenge"), "challenge-1")
        XCTAssertEqual(value("code_challenge_method"), "S256", "只支援 S256，plain 等於裸奔")
        XCTAssertEqual(value("state"), "state-1")
        let scope = try XCTUnwrap(value("scope"))
        XCTAssertTrue(scope.contains("drive.file"), "Drive 權限只要本 App 建的檔案")
        XCTAssertTrue(scope.contains("email"))
    }

    func testParseCallbackExtractsTheCode() throws {
        let url = URL(string: "com.googleusercontent.apps.123-abc:/oauth2redirect?code=c-1&state=state-1")!
        XCTAssertEqual(try GoogleOAuthEndpoints.parseCallback(url: url, expectedState: "state-1"), "c-1")
    }

    func testParseCallbackRejectsAWrongState() {
        let url = URL(string: "com.googleusercontent.apps.123-abc:/oauth2redirect?code=c-1&state=forged")!
        XCTAssertThrowsError(try GoogleOAuthEndpoints.parseCallback(url: url, expectedState: "state-1")) {
            XCTAssertEqual($0 as? GoogleAuthError, .stateMismatch)
        }
    }

    func testParseCallbackMapsAccessDeniedToAuthorizationDenied() {
        let url = URL(string: "com.googleusercontent.apps.123-abc:/oauth2redirect?error=access_denied&state=state-1")!
        XCTAssertThrowsError(try GoogleOAuthEndpoints.parseCallback(url: url, expectedState: "state-1")) {
            XCTAssertEqual($0 as? GoogleAuthError, .authorizationDenied)
        }
    }

    // MARK: - Token 端點

    func testTokenRequestsAreWellFormedPosts() {
        let exchange = GoogleOAuthEndpoints.tokenExchangeRequest(
            configuration: configuration,
            code: "c-1",
            codeVerifier: "v-1"
        )
        XCTAssertEqual(exchange.url?.absoluteString, "https://oauth2.googleapis.com/token")
        XCTAssertEqual(exchange.httpMethod, "POST")
        XCTAssertEqual(exchange.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
        let exchangeBody = body(of: exchange)
        XCTAssertTrue(exchangeBody.contains("grant_type=authorization_code"))
        XCTAssertTrue(exchangeBody.contains("code=c-1"))
        XCTAssertTrue(exchangeBody.contains("code_verifier=v-1"))
        XCTAssertTrue(exchangeBody.contains("client_id=123-abc.apps.googleusercontent.com"))
        XCTAssertTrue(exchangeBody.contains("redirect_uri=com.googleusercontent.apps.123-abc%3A%2Foauth2redirect"))

        let refresh = GoogleOAuthEndpoints.refreshRequest(configuration: configuration, refreshToken: "rt-1")
        let refreshBody = body(of: refresh)
        XCTAssertTrue(refreshBody.contains("grant_type=refresh_token"))
        XCTAssertTrue(refreshBody.contains("refresh_token=rt-1"))

        let revoke = GoogleOAuthEndpoints.revokeRequest(token: "rt-1")
        XCTAssertEqual(revoke.url?.absoluteString, "https://oauth2.googleapis.com/revoke")
        XCTAssertTrue(body(of: revoke).contains("token=rt-1"))
    }

    func testParseTokenResponseReadsEmailFromTheIDToken() throws {
        let json = #"{"access_token":"at-1","expires_in":3600,"refresh_token":"rt-1","id_token":"\#(idToken(email: "user@example.com"))"}"#

        let tokens = try GoogleOAuthEndpoints.parseTokenResponse(data: Data(json.utf8), statusCode: 200, now: now)

        XCTAssertEqual(tokens.accessToken, "at-1")
        XCTAssertEqual(tokens.refreshToken, "rt-1")
        XCTAssertEqual(tokens.expiresAt, now.addingTimeInterval(3600))
        XCTAssertEqual(tokens.email, "user@example.com")
    }

    /// Google 的 refresh 回應不再附 refresh_token 與 id_token：缺的欄位沿用舊值。
    func testRefreshResponsesInheritTheExistingRefreshTokenAndEmail() throws {
        let existing = linkedTokens(expiresAt: now)
        let json = #"{"access_token":"at-new","expires_in":3600}"#

        let tokens = try GoogleOAuthEndpoints.parseTokenResponse(
            data: Data(json.utf8),
            statusCode: 200,
            now: now,
            existing: existing
        )

        XCTAssertEqual(tokens.accessToken, "at-new")
        XCTAssertEqual(tokens.refreshToken, "rt-1")
        XCTAssertEqual(tokens.email, "user@example.com")
    }

    func testInvalidGrantMapsToReauthorizationRequired() {
        let json = #"{"error":"invalid_grant"}"#
        XCTAssertThrowsError(
            try GoogleOAuthEndpoints.parseTokenResponse(data: Data(json.utf8), statusCode: 400, now: now)
        ) {
            XCTAssertEqual($0 as? GoogleAuthError, .reauthorizationRequired)
        }
    }

    func testOtherTokenErrorsKeepTheirStatusAndMessage() {
        let json = #"{"error":"temporarily_unavailable"}"#
        XCTAssertThrowsError(
            try GoogleOAuthEndpoints.parseTokenResponse(data: Data(json.utf8), statusCode: 503, now: now)
        ) {
            XCTAssertEqual($0 as? GoogleAuthError, .tokenEndpointFailed(statusCode: 503, message: "temporarily_unavailable"))
        }
    }

    // MARK: - Session 流程

    func testBeginAuthorizationRequiresAClientID() async {
        let session = session(configuration: GoogleOAuthConfiguration(clientID: ""))
        do {
            _ = try await session.beginAuthorization()
            XCTFail("未設定 client ID 必須拋 notConfigured")
        } catch {
            XCTAssertEqual(error as? GoogleAuthError, .notConfigured)
        }
    }

    func testCompleteAuthorizationExchangesAndSavesTokens() async throws {
        let store = InMemoryTokenStore()
        let transport = ScriptedTransport(responses: [
            .init(statusCode: 200, body: #"{"access_token":"at-1","expires_in":3600,"refresh_token":"rt-1","id_token":"\#(idToken(email: "user@example.com"))"}"#)
        ])
        let session = session(store: store, transport: transport)

        let request = try await session.beginAuthorization()
        let callback = URL(string: "\(configuration.redirectURI)?code=c-1&state=\(request.state)")!
        try await session.completeAuthorization(callbackURL: callback, state: request.state, codeVerifier: request.codeVerifier)

        let saved = try XCTUnwrap(store.load())
        XCTAssertEqual(saved.accessToken, "at-1")
        XCTAssertEqual(saved.email, "user@example.com")
        let isLinked = await session.isLinked()
        XCTAssertTrue(isLinked)
        let email = await session.linkedEmail()
        XCTAssertEqual(email, "user@example.com")

        let sent = await transport.requests
        XCTAssertTrue(body(of: sent.first).contains("code_verifier=\(request.codeVerifier)"), "交換必須帶同一個 verifier")
    }

    /// 使用者在授權頁拒絕：拋中性可辨識的錯誤，且不留半套 token（AC-6）。
    func testADeniedAuthorizationLeavesNoTokensBehind() async throws {
        let store = InMemoryTokenStore()
        let session = session(store: store)

        let request = try await session.beginAuthorization()
        let callback = URL(string: "\(configuration.redirectURI)?error=access_denied&state=\(request.state)")!
        do {
            try await session.completeAuthorization(callbackURL: callback, state: request.state, codeVerifier: request.codeVerifier)
            XCTFail("拒絕授權必須拋錯")
        } catch {
            XCTAssertEqual(error as? GoogleAuthError, .authorizationDenied)
        }

        XCTAssertNil(try store.load())
        let isLinked = await session.isLinked()
        XCTAssertFalse(isLinked)
    }

    func testAFreshAccessTokenIsReturnedWithoutRefreshing() async throws {
        let store = InMemoryTokenStore()
        try store.save(linkedTokens(expiresAt: now.addingTimeInterval(3600)))
        let transport = ScriptedTransport()
        let session = session(store: store, transport: transport)

        let token = try await session.validAccessToken()

        XCTAssertEqual(token, "at-old")
        let sent = await transport.requests
        XCTAssertTrue(sent.isEmpty, "未過期不該打 token 端點")
    }

    func testAnExpiringAccessTokenIsRefreshedAndPersisted() async throws {
        let store = InMemoryTokenStore()
        // 剩 30 秒，低於 60 秒的安全邊際 → 必須換新。
        try store.save(linkedTokens(expiresAt: now.addingTimeInterval(30)))
        let transport = ScriptedTransport(responses: [
            .init(statusCode: 200, body: #"{"access_token":"at-new","expires_in":3600}"#)
        ])
        let session = session(store: store, transport: transport)

        let token = try await session.validAccessToken()

        XCTAssertEqual(token, "at-new")
        let saved = try XCTUnwrap(store.load())
        XCTAssertEqual(saved.accessToken, "at-new")
        XCTAssertEqual(saved.refreshToken, "rt-1", "refresh token 沿用")
        XCTAssertEqual(saved.email, "user@example.com", "email 沿用")
        let sent = await transport.requests
        XCTAssertTrue(body(of: sent.first).contains("grant_type=refresh_token"))
    }

    func testARevokedRefreshTokenClearsTheStoreAndSignalsRelink() async throws {
        let store = InMemoryTokenStore()
        try store.save(linkedTokens(expiresAt: now.addingTimeInterval(-10)))
        let transport = ScriptedTransport(responses: [
            .init(statusCode: 400, body: #"{"error":"invalid_grant"}"#)
        ])
        let session = session(store: store, transport: transport)

        do {
            _ = try await session.validAccessToken()
            XCTFail("invalid_grant 必須拋 reauthorizationRequired")
        } catch {
            XCTAssertEqual(error as? GoogleAuthError, .reauthorizationRequired)
        }
        XCTAssertNil(try store.load(), "死掉的 refresh token 不留著，UI 立刻回未連結")
    }

    func testValidAccessTokenWithoutLinkThrowsNotLinked() async {
        let session = session()
        do {
            _ = try await session.validAccessToken()
            XCTFail("未連結必須拋 notLinked")
        } catch {
            XCTAssertEqual(error as? GoogleAuthError, .notLinked)
        }
    }

    func testDisconnectRevokesBestEffortAndAlwaysClears() async throws {
        // 正常路徑：revoke 有送出、保存清空。
        let store = InMemoryTokenStore()
        try store.save(linkedTokens(expiresAt: now))
        let transport = ScriptedTransport(responses: [.init(statusCode: 200, body: "{}")])
        try await session(store: store, transport: transport).disconnect()
        XCTAssertNil(try store.load())
        let sent = await transport.requests
        XCTAssertEqual(sent.first?.url?.absoluteString, "https://oauth2.googleapis.com/revoke")

        // 離線也要能解除連結：revoke 失敗不阻擋清除。
        let offlineStore = InMemoryTokenStore()
        try offlineStore.save(linkedTokens(expiresAt: now))
        let offlineTransport = ScriptedTransport()
        await offlineTransport.failEveryRequest()
        try await session(store: offlineStore, transport: offlineTransport).disconnect()
        XCTAssertNil(try offlineStore.load())
    }
}
