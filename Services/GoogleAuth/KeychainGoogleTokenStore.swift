import Foundation
import HealthSyncCore
import Security

/// `GoogleTokenStoring` 的 Keychain 實作。
///
/// token 是憑證，只放 Keychain——UserDefaults 與檔案都會進備份且明文可讀。
/// 整組 token 序列化成一筆 generic password：它們永遠一起讀寫，
/// 拆成多筆只會製造「更新到一半」的中間狀態。
struct KeychainGoogleTokenStore: GoogleTokenStoring {
    /// 與 bundle ID 對齊的 service 名稱，避免跟其他 App 的項目相撞。
    private static let service = "com.konicatc.healthsync.google-oauth"
    private static let account = "google-drive"

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account
        ]
    }

    func load() throws -> GoogleTokens? {
        var attributes = query
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else { return nil }
            return try JSONDecoder().decode(GoogleTokens.self, from: data)
        case errSecItemNotFound:
            return nil
        default:
            throw KeychainError.readFailed(status)
        }
    }

    func save(_ tokens: GoogleTokens) throws {
        let data = try JSONEncoder().encode(tokens)
        // 先刪再加，而不是 update-or-add 的兩段邏輯：語意就是「覆寫」。
        SecItemDelete(query as CFDictionary)

        var attributes = query
        attributes[kSecValueData as String] = data
        // 首次解鎖後即可讀：token 換新可能發生在背景，鎖著就讀不到。
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw KeychainError.writeFailed(status)
        }
    }

    func clear() throws {
        let status = SecItemDelete(query as CFDictionary)
        // 本來就沒有不是錯誤：clear 的語意是「確保沒有」。
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.deleteFailed(status)
        }
    }

    enum KeychainError: Error {
        case readFailed(OSStatus)
        case writeFailed(OSStatus)
        case deleteFailed(OSStatus)
    }
}
