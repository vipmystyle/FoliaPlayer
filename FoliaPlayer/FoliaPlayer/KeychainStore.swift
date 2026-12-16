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
    // 扫码登录平台的令牌（Cookie 另存于 PlatformSession）
    static let neteaseUserID = "netease.userID"
    static let qqMusicKey = "qq.musicKey"
    static let qqUin = "qq.uin"
    static let kugouToken = "kugou.token"
    static let kugouUserID = "kugou.userID"
    static let bilibiliMid = "bilibili.mid"
    static let fiveSingSign = "5sing.sign"
    static let fiveSingUserID = "5sing.userID"
    static let fiveSingSlug = "5sing.slug"

    /// 某平台全部钥匙串键名（退出登录 / 清除全部数据时使用）。
    static func allKeys(for platform: PlatformKind) -> [String] {
        switch platform {
        case .netease: return [neteaseUserID]
        case .qq: return [qqMusicKey, qqUin, "qq.credentials"]
        case .kugou: return [kugouToken, kugouUserID, "kugou.clientMid", "kugou.clientUUID", "kugou.clientDev", "kugou.dfid"]
        case .bilibili: return [bilibiliMid]
        case .spotify:
            return [spotifyClientID, spotifyAccessToken, spotifyRefreshToken, spotifyTokenExpiry]
        case .youtubeMusic: return [youtubeAPIKey, youtubeOAuthToken, "ytm.cookies"]
        case .tidal: return ["tidal.accessToken", "tidal.refreshToken", "tidal.userID", "tidal.countryCode", "tidal.tokenExpiry"]
        case .soundcloud: return ["soundcloud.oauthToken", "soundcloud.userID"]
        case .appleMusic: return ["applemusic.mediaUserToken", "applemusic.developerToken", "applemusic.cookies"]
        case .migu: return ["migu.pacmtoken", "migu.cookies"]
        case .fnmusic: return ["fnmusic.baseURL", "fnmusic.token", "fnmusic.username", "fnmusic.nickname"]
        case .fivesing: return [fiveSingSign, fiveSingUserID, fiveSingSlug]
        case .navidrome: return [subsonicPassword]
        case .jellyfin: return [jellyfinPassword, jellyfinToken]
        default: return []
        }
    }

    /// 全部平台的钥匙串键名（含扫码 Cookie 与登录标记）。
    /// 飞牛 deviceId 退出登录时保留（见 FnMusicService），但清除全部
    /// 登录数据时一并删除，故只补在这里、不进 allKeys(for:)。
    static var everyKey: [String] {
        var keys: [String] = []
        for platform in PlatformKind.allCases {
            keys += allKeys(for: platform)
            keys.append("qrlogin.\(platform.rawValue).cookies")
            keys.append("qrlogin.\(platform.rawValue).loggedIn")
        }
        keys.append("fnmusic.deviceId")
        return keys
    }
}
