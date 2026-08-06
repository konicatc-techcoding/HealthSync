import CryptoKit
import Foundation

/// PKCE（RFC 7636）的 verifier 與 challenge。
///
/// verifier 是 32 個隨機位元組的 base64url（43 字元，落在規範的 43–128 內）；
/// challenge 是 verifier 的 SHA-256 再 base64url，方法固定 S256——
/// plain 方法等於把秘密原樣放進授權 URL，沒有理由支援。
public struct PKCE: Sendable, Hashable {
    public let verifier: String
    public let challenge: String

    /// 以指定的隨機位元組建立。正式路徑用 `init(randomBytes:)` 的預設參數；
    /// 測試注入固定位元組取得可預測的輸出。
    public init(randomBytes: [UInt8]) {
        self.init(verifier: Data(randomBytes).base64URLEncodedString())
    }

    /// 以現成的 verifier 建立，供測試對照 RFC 7636 的已知向量。
    public init(verifier: String) {
        self.verifier = verifier
        self.challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncodedString()
    }

    public init() {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        self.init(randomBytes: bytes)
    }

    /// OAuth `state` 參數用的隨機字串，防 CSRF；與 PKCE 同一種產生方式。
    public static func randomState() -> String {
        PKCE().verifier
    }
}

extension Data {
    /// base64url（RFC 4648 §5）：`+`→`-`、`/`→`_`、去掉 `=` padding。
    /// OAuth 的 verifier、challenge、JWT 段落都用這個變體，標準 base64 會被拒。
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// 解 base64url；補回 padding 再走標準解碼。
    init?(base64URLEncoded string: String) {
        var base64 = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 {
            base64.append("=")
        }
        self.init(base64Encoded: base64)
    }
}
