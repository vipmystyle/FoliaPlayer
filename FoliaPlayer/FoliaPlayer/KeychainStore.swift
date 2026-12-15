import Foundation
import Security

/// 密码、令牌、Client ID 等敏感信息存钥匙串，不落 UserDefaults / 明文 JSON。
enum KeychainStore {
    private static let service = "com.po.foliaplayer"

    static func save(_ value: String, for key: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(attributes as CFDictionary, nil)
    }

    static func load(_ key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(_ key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
    }
}

enum CredentialKeys {
    static let subsonicPassword = "subsonic.password"
    static let jellyfinPassword = "jellyfin.password"
    static let jellyfinToken = "jellyfin.token"
    static let spotifyClientID = "spotify.clientID"
    static let spotifyAccessToken = "spotify.accessToken"
    static let spotifyRefreshToken = "spotify.refreshToken"
    static let spotifyTokenExpiry = "spotify.tokenExpiry"
    static let youtubeAPIKey = "youtube.apiKey"
    static let youtubeOAuthToken = "youtube.oauthToken"
}
