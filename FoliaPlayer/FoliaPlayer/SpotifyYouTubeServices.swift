import Foundation
import Security
import AuthenticationServices
import UIKit

// MARK: - Spotify（官方 Web API，Authorization Code + PKCE）

enum SpotifyService {
    static let redirectURI = "foliaplayer://spotify-callback"
    static let scopes = "playlist-read-private playlist-read-collaborative user-library-read"

    static var clientID: String? {
        get { KeychainStore.load(CredentialKeys.spotifyClientID) }
        set {
            if let value = newValue, !value.isEmpty {
                KeychainStore.save(value, for: CredentialKeys.spotifyClientID)
            } else {
                KeychainStore.delete(CredentialKeys.spotifyClientID)
            }
        }
    }

    static var isLoggedIn: Bool {
        KeychainStore.load(CredentialKeys.spotifyRefreshToken) != nil
            || KeychainStore.load(CredentialKeys.spotifyAccessToken) != nil
    }

    static func logout() {
        KeychainStore.delete(CredentialKeys.spotifyAccessToken)
        KeychainStore.delete(CredentialKeys.spotifyRefreshToken)
        KeychainStore.delete(CredentialKeys.spotifyTokenExpiry)
    }

    // PKCE 工具
    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func randomVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 48)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URL(Data(bytes))
    }

    private struct TokenResponse: Decodable {
        var access_token: String?
        var refresh_token: String?
        var expires_in: Int?
        var error: String?
        var error_description: String?
    }

    private static func storeTokens(_ token: TokenResponse) {
        if let access = token.access_token {
            KeychainStore.save(access, for: CredentialKeys.spotifyAccessToken)
        }
        if let refresh = token.refresh_token {
            KeychainStore.save(refresh, for: CredentialKeys.spotifyRefreshToken)
        }
        let expiry = Date().addingTimeInterval(Double(token.expires_in ?? 3600) - 60)
        KeychainStore.save(String(expiry.timeIntervalSince1970), for: CredentialKeys.spotifyTokenExpiry)
    }

    /// 打开系统授权页登录。需要在 Spotify 开发者后台把 foliaplayer://spotify-callback
    /// 加进 Redirect URIs。
    @MainActor
    static func login() async throws {
        guard let clientID = clientID, !clientID.isEmpty else {
            throw PlatformError.notConfigured("请先填写你自己的 Spotify Client ID。")
        }
        let verifier = randomVerifier()
        let challenge = base64URL(CryptoHash.sha256(Data(verifier.utf8)))
        var components = URLComponents(string: "https://accounts.spotify.com/authorize")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "scope", value: scopes),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: challenge)
        ]
        guard let authURL = components.url else {
            throw PlatformError.message("Spotify 授权地址无效。")
        }
        let callbackURL = try await WebAuthSession.start(url: authURL, callbackScheme: "foliaplayer")
        guard let code = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "code" })?.value else {
            throw PlatformError.message("Spotify 授权未完成，未拿到授权码。")
        }
        try await exchangeCode(code, verifier: verifier, clientID: clientID)
    }

    private static func exchangeCode(_ code: String, verifier: String, clientID: String) async throws {
        let form = [
            "grant_type=authorization_code",
            "code=\(formEncode(code))",
            "redirect_uri=\(formEncode(redirectURI))",
            "client_id=\(formEncode(clientID))",
            "code_verifier=\(formEncode(verifier))"
        ].joined(separator: "&")
        let token = try await postToken(form: form)
        guard token.access_token != nil else {
            throw PlatformError.message(token.error_description ?? token.error ?? "Spotify 登录失败。")
        }
        storeTokens(token)
    }

    private static func refreshIfNeeded() async throws -> String {
        if let expiryText = KeychainStore.load(CredentialKeys.spotifyTokenExpiry),
           let expiry = Double(expiryText),
           Date().timeIntervalSince1970 < expiry,
           let access = KeychainStore.load(CredentialKeys.spotifyAccessToken) {
            return access
        }
        guard let clientID = clientID,
              let refresh = KeychainStore.load(CredentialKeys.spotifyRefreshToken) else {
            if let access = KeychainStore.load(CredentialKeys.spotifyAccessToken) { return access }
            throw PlatformError.notConfigured("Spotify 尚未登录，请先点「登录 Spotify」。")
        }
        let form = [
            "grant_type=refresh_token",
            "refresh_token=\(formEncode(refresh))",
            "client_id=\(formEncode(clientID))"
        ].joined(separator: "&")
        let token = try await postToken(form: form)
        guard let access = token.access_token else {
            logout()
            throw PlatformError.message("Spotify 登录已过期，请重新登录。")
        }
        storeTokens(token)
        return access
    }

    private static func postToken(form: String) async throws -> TokenResponse {
        let url = URL(string: "https://accounts.spotify.com/api/token")!
        let data = try await PlatformHTTP.postData(url, body: Data(form.utf8),
                                                   contentType: "application/x-www-form-urlencoded")
        do {
            return try JSONDecoder().decode(TokenResponse.self, from: data)
        } catch {
            throw PlatformError.message("Spotify 令牌返回无法解析。")
        }
    }

    private static func formEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private static func apiGET<T: Decodable>(_ type: T.Type, urlString: String) async throws -> T {
        let token = try await refreshIfNeeded()
        guard let url = URL(string: urlString) else {
            throw PlatformError.message("Spotify 请求地址无效。")
        }
        return try await PlatformHTTP.getJSON(type, url: url,
                                              headers: ["Authorization": "Bearer \(token)"])
    }

    // 数据结构
    private struct ImageItem: Decodable { var url: String? }
    private struct ArtistItem: Decodable { var name: String? }
    private struct AlbumItem: Decodable {
        var name: String?
        var images: [ImageItem]?
    }
    private struct TrackItem: Decodable {
        struct ExternalURLs: Decodable { var spotify: String? }
        var id: String?
        var name: String?
        var artists: [ArtistItem]?
        var album: AlbumItem?
        var preview_url: String?
        var duration_ms: Int?
        var external_urls: ExternalURLs?
    }
    private struct PlaylistItem: Decodable {
        struct TracksInfo: Decodable { var total: Int? }
        struct Owner: Decodable { var display_name: String? }
        var id: String?
        var name: String?
        var images: [ImageItem]?
        var tracks: TracksInfo?
        var items: TracksInfo? // 2026-02 迁移后歌单曲目数改挂在 items 下
        var owner: Owner?
    }
    private struct Paged<T: Decodable>: Decodable {
        var items: [T]?
        var next: String?
    }
    private struct SavedTrackItem: Decodable { var track: TrackItem? }
    // 旧端点 /tracks 用 track 字段，新端点 /items 用 item 字段，两者都兼容
    private struct PlaylistTrackItem: Decodable { var track: TrackItem?; var item: TrackItem? }

    static func playlists() async throws -> [PlatformPlaylistSummary] {
        var result: [PlatformPlaylistSummary] = []
        var nextURL: String? = "https://api.spotify.com/v1/me/playlists?limit=50"
        var pages = 0
        // 安全上限 200 页，触顶时仍返回已拉到的部分
        while let urlString = nextURL, pages < 200 {
            let page = try await apiGET(Paged<PlaylistItem>.self, urlString: urlString)
            for item in page.items ?? [] {
                guard let id = item.id else { continue }
                result.append(PlatformPlaylistSummary(
                    id: id,
                    title: item.name ?? "未命名歌单",
                    subtitle: item.owner?.display_name.map { "by \($0)" },
                    artworkURL: item.images?.first?.url,
                    trackCount: item.tracks?.total ?? item.items?.total
                ))
            }
            nextURL = page.next
            pages += 1
        }
        return result
    }

    static func playlistTracks(id: String) async throws -> [Track] {
        // 2026-02 端点迁移：先试新端点 /items，失败回退旧端点 /tracks
        do {
            return try await playlistTracksPaged(
                firstURL: "https://api.spotify.com/v1/playlists/\(id)/items?limit=100")
        } catch {
            return try await playlistTracksPaged(
                firstURL: "https://api.spotify.com/v1/playlists/\(id)/tracks?limit=100")
        }
    }

    private static func playlistTracksPaged(firstURL: String) async throws -> [Track] {
        var result: [Track] = []
        var nextURL: String? = firstURL
        var pages = 0
        // 安全上限 200 页，触顶时仍返回已拉到的部分
        while let urlString = nextURL, pages < 200 {
            let page = try await apiGET(Paged<PlaylistTrackItem>.self, urlString: urlString)
            result.append(contentsOf: (page.items ?? []).compactMap {
                ($0.track ?? $0.item).flatMap(mapTrack)
            })
            nextURL = page.next
            pages += 1
        }
        return result
    }

    static func savedTracks() async throws -> [Track] {
        var result: [Track] = []
        var nextURL: String? = "https://api.spotify.com/v1/me/tracks?limit=50"
        var pages = 0
        // 安全上限 200 页，触顶时仍返回已拉到的部分
        while let urlString = nextURL, pages < 200 {
            let page = try await apiGET(Paged<SavedTrackItem>.self, urlString: urlString)
            result.append(contentsOf: (page.items ?? []).compactMap { $0.track.flatMap(mapTrack) })
            nextURL = page.next
            pages += 1
        }
        return result
    }

    private static func mapTrack(_ item: TrackItem) -> Track? {
        guard let name = item.name else { return nil }
        return Track(
            id: "spotify-\(item.id ?? name)",
            title: name,
            artist: { let names = item.artists?.compactMap { $0.name } ?? []; return names.isEmpty ? "未知歌手" : names.joined(separator: " / ") }(),
            album: item.album?.name,
            artworkURL: item.album?.images?.first?.url,
            streamURL: item.preview_url,
            duration: item.duration_ms.map { Double($0) / 1000.0 },
            source: "spotify",
            externalURL: item.external_urls?.spotify,
            isPreview: item.preview_url != nil
        )
    }
}

/// ASWebAuthenticationSession 的 async 包装（iOS 15 可用）。
final class WebAuthSession: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    @MainActor
    static func start(url: URL, callbackScheme: String) async throws -> URL {
        let holder = WebAuthSession()
        return try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { callbackURL, error in
                if let callbackURL = callbackURL {
                    continuation.resume(returning: callbackURL)
                } else if let error = error {
                    if (error as NSError).code == ASWebAuthenticationSessionError.canceledLogin.rawValue {
                        continuation.resume(throwing: PlatformError.message("已取消 Spotify 登录。"))
                    } else {
                        continuation.resume(throwing: PlatformError.message("Spotify 登录失败：\(error.localizedDescription)"))
                    }
                } else {
                    continuation.resume(throwing: PlatformError.message("Spotify 登录失败。"))
                }
            }
            session.presentationContextProvider = holder
            session.prefersEphemeralWebBrowserSession = false
            holder.session = session
            if !session.start() {
                continuation.resume(throwing: PlatformError.message("无法打开 Spotify 登录页。"))
            }
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            if let window = scene.windows.first(where: { $0.isKeyWindow }) {
                return window
            }
            if let window = scene.windows.first {
                return window
            }
        }
        return ASPresentationAnchor()
    }
}

// MARK: - YouTube / YouTube Music（YouTube Data API v3）

/// YouTube Music 没有官方 API；这里用 YouTube Data API 读播放列表：
/// API Key 读公开歌单，OAuth 令牌读「我的播放列表」。
enum YouTubeService {
    static var apiKey: String? {
        get { KeychainStore.load(CredentialKeys.youtubeAPIKey) }
        set { saveOrDelete(newValue, key: CredentialKeys.youtubeAPIKey) }
    }
    static var oauthToken: String? {
        get { KeychainStore.load(CredentialKeys.youtubeOAuthToken) }
        set { saveOrDelete(newValue, key: CredentialKeys.youtubeOAuthToken) }
    }

    static func clearCredentials() {
        apiKey = nil
        oauthToken = nil
    }

    private static func saveOrDelete(_ value: String?, key: String) {
        if let value = value, !value.isEmpty {
            KeychainStore.save(value, for: key)
        } else {
            KeychainStore.delete(key)
        }
    }

    private struct PlaylistsResponse: Decodable {
        struct Item: Decodable {
            struct Snippet: Decodable {
                struct Thumbnails: Decodable {
                    struct Thumb: Decodable { var url: String? }
                    var high: Thumb?
                    var medium: Thumb?
                    var `default`: Thumb?
                }
                var title: String?
                var channelTitle: String?
                var thumbnails: Thumbnails?
            }
            struct ContentDetails: Decodable { var itemCount: Int? }
            var id: String?
            var snippet: Snippet?
            var contentDetails: ContentDetails?
        }
        var items: [Item]?
        var nextPageToken: String?
    }

    private struct PlaylistItemsResponse: Decodable {
        struct Item: Decodable {
            struct Snippet: Decodable {
                struct ResourceID: Decodable { var videoId: String? }
                struct Thumbnails: Decodable {
                    struct Thumb: Decodable { var url: String? }
                    var high: Thumb?
                    var medium: Thumb?
                    var `default`: Thumb?
                }
                var title: String?
                var videoOwnerChannelTitle: String?
                var channelTitle: String?
                var resourceId: ResourceID?
                var thumbnails: Thumbnails?
            }
            struct ContentDetails: Decodable { var videoId: String? }
            var snippet: Snippet?
            var contentDetails: ContentDetails?
        }
        var items: [Item]?
        var nextPageToken: String?
    }

    private static func requestURL(path: String, query: [URLQueryItem]) throws -> (URL, [String: String]) {
        var items = query
        var headers: [String: String] = [:]
        if let token = oauthToken, !token.isEmpty {
            headers["Authorization"] = "Bearer \(token)"
        } else if let key = apiKey, !key.isEmpty {
            items.append(URLQueryItem(name: "key", value: key))
        } else {
            throw PlatformError.notConfigured("请先填写你自己的 YouTube Data API Key（或 OAuth 令牌）。")
        }
        guard let url = PlatformHTTP.makeURL(base: "https://www.googleapis.com",
                                             path: "/youtube/v3/\(path)", query: items) else {
            throw PlatformError.message("YouTube 请求地址无效。")
        }
        return (url, headers)
    }

    /// 我的播放列表（需要 OAuth 令牌；API Key 只能读公开歌单）。
    static func myPlaylists() async throws -> [PlatformPlaylistSummary] {
        guard let token = oauthToken, !token.isEmpty else {
            throw PlatformError.notConfigured("读「我的播放列表」需要 OAuth 令牌；只有 API Key 时请用公开歌单链接导入。")
        }
        var result: [PlatformPlaylistSummary] = []
        var pageToken: String? = nil
        var pages = 0
        repeat {
            var query = [
                URLQueryItem(name: "part", value: "snippet,contentDetails"),
                URLQueryItem(name: "mine", value: "true"),
                URLQueryItem(name: "maxResults", value: "50")
            ]
            if let pageToken = pageToken {
                query.append(URLQueryItem(name: "pageToken", value: pageToken))
            }
            let (url, headers) = try requestURL(path: "playlists", query: query)
            let response = try await PlatformHTTP.getJSON(PlaylistsResponse.self, url: url, headers: headers)
            result.append(contentsOf: (response.items ?? []).compactMap(mapPlaylist))
            pageToken = (response.nextPageToken?.isEmpty == false) ? response.nextPageToken : nil
            pages += 1
            // 安全上限 200 页，触顶时仍返回已拉到的部分
        } while pageToken != nil && pages < 200
        return result
    }

    static func playlistSummary(id: String) async throws -> PlatformPlaylistSummary {
        let (url, headers) = try requestURL(path: "playlists", query: [
            URLQueryItem(name: "part", value: "snippet,contentDetails"),
            URLQueryItem(name: "id", value: id)
        ])
        let response = try await PlatformHTTP.getJSON(PlaylistsResponse.self, url: url, headers: headers)
        guard let first = response.items?.first, let summary = mapPlaylist(first) else {
            throw PlatformError.emptyResult("没找到这个 YouTube 播放列表，请确认链接是公开歌单。")
        }
        return summary
    }

    static func playlistTracks(id: String) async throws -> [Track] {
        var result: [Track] = []
        var pageToken: String? = nil
        var pages = 0
        repeat {
            var query = [
                URLQueryItem(name: "part", value: "snippet,contentDetails"),
                URLQueryItem(name: "playlistId", value: id),
                URLQueryItem(name: "maxResults", value: "50")
            ]
            if let pageToken = pageToken {
                query.append(URLQueryItem(name: "pageToken", value: pageToken))
            }
            let (url, headers) = try requestURL(path: "playlistItems", query: query)
            let response = try await PlatformHTTP.getJSON(PlaylistItemsResponse.self, url: url, headers: headers)
            for item in response.items ?? [] {
                guard let videoID = item.contentDetails?.videoId ?? item.snippet?.resourceId?.videoId,
                      let title = item.snippet?.title, title != "Private video", title != "Deleted video" else {
                    continue
                }
                let thumb = item.snippet?.thumbnails
                result.append(Track(
                    id: "youtube-\(videoID)",
                    title: title,
                    artist: item.snippet?.videoOwnerChannelTitle ?? item.snippet?.channelTitle ?? "YouTube",
                    artworkURL: thumb?.high?.url ?? thumb?.medium?.url ?? thumb?.default?.url,
                    source: "youtube",
                    externalURL: "https://music.youtube.com/watch?v=\(videoID)"
                ))
            }
            pageToken = (response.nextPageToken?.isEmpty == false) ? response.nextPageToken : nil
            pages += 1
            // 安全上限 200 页，触顶时仍返回已拉到的部分
        } while pageToken != nil && pages < 200
        return result
    }

    private static func mapPlaylist(_ item: PlaylistsResponse.Item) -> PlatformPlaylistSummary? {
        guard let id = item.id else { return nil }
        let thumb = item.snippet?.thumbnails
        return PlatformPlaylistSummary(
            id: id,
            title: item.snippet?.title ?? "未命名歌单",
            subtitle: item.snippet?.channelTitle,
            artworkURL: thumb?.high?.url ?? thumb?.medium?.url ?? thumb?.default?.url,
            trackCount: item.contentDetails?.itemCount
        )
    }

    /// 从分享链接里提取播放列表 ID（list= 参数）。
    static func extractPlaylistID(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = trimmed.range(of: "list=") {
            let rest = trimmed[range.upperBound...]
            let id = rest.prefix { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
            return id.isEmpty ? nil : String(id)
        }
        if trimmed.hasPrefix("PL") || trimmed.hasPrefix("UU") || trimmed.hasPrefix("OL") {
            return trimmed
        }
        return nil
    }
}
