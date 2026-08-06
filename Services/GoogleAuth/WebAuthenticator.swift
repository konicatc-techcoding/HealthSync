import AuthenticationServices
import Foundation
import UIKit

/// `ASWebAuthenticationSession` 的 async 包裝。
///
/// 只負責開授權視窗、等 callback URL；OAuth 語意（state、PKCE、token 交換）
/// 全在 Core 的 `GoogleAuthSession`。綁 MainActor：授權視窗是 UI。
@MainActor
final class WebAuthenticator: NSObject, ASWebAuthenticationPresentationContextProviding {
    /// 使用者關掉授權視窗。與失敗分開：取消不是錯誤，UI 回中性狀態。
    enum AuthenticationError: Error {
        case cancelled
        case missingCallbackURL
    }

    func authenticate(url: URL, callbackScheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { callbackURL, error in
                if let error {
                    let isCancelled = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
                    continuation.resume(throwing: isCancelled ? AuthenticationError.cancelled : error)
                    return
                }
                guard let callbackURL else {
                    continuation.resume(throwing: AuthenticationError.missingCallbackURL)
                    return
                }
                continuation.resume(returning: callbackURL)
            }
            session.presentationContextProvider = self
            session.start()
        }
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        // 授權視窗要掛在目前的 key window 上；找不到時退回新視窗讓系統處理。
        MainActor.assumeIsolated {
            let keyWindow = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first(where: \.isKeyWindow)
            return keyWindow ?? ASPresentationAnchor()
        }
    }
}
