import Foundation

// MARK: - TIDAL 设备码扫码登录 + SoundCloud 网页授权（直连平台官方服务器）
//
// 隐私与权益边界（与其它平台一致）：
// - 令牌只保存在本机钥匙串（Keychain），不上传任何服务器，没有第三方中转；
//   App 只与 TIDAL / SoundCloud 官方服务器直接通信。
// - 不收集任何个人信息（不取设备标识、不取通讯录/位置等）。
// - 只播放平台按当前账号权益返回的地址：TIDAL 加密 manifest、
//   SoundCloud 加密转码与试听片段（snipped）一律跳过/降档，绝不绕过权益。
//
// TIDAL：OAuth 2.0 设备授权流程（device_code），二维码内容为官方
// verificationUriComplete，用户在另一台设备上扫码/输入用户码确认。
// SoundCloud：无扫码，协调者用 WKWebView 打开官方登录页，本文件负责
// 从登录 Cookie 中提取 oauth_token 并校验；api-v2 的 client_id 在运行时
// 从 soundcloud.com 网页资源中抓取（公开网页客户端标识，非个人凭证）。

// MARK: - TIDAL

enum TidalService {
    private static let clientID = "zU4XHVVkc2tDPo4t"
    private static let scope = "r_usr w_usr w_sub"
    private static let authBase = "https://auth.tidal.com/v1/oauth2"
    private static let apiBase = "https://api.tidal.com/v1"

    // 钥匙串键（协调者在 CredentialKeys 统一登记）
    private static let accessTokenKey = "tidal.accessToken"
    private static let refreshTokenKey = "tidal.refreshToken"
    private static let tokenExpiryKey = "tidal.tokenExpiry"
    private static let userIDKey = "tidal.userID"
    private static let countryCodeKey = "tidal.countryCode"

    static var isLoggedIn: Bool {
        KeychainStore.load(accessTokenKey) != nil
            || KeychainStore.load(refreshTokenKey) != nil
    }

    static func logout() {
        deviceCode = nil
        pendingUserCode = nil
        lastPollAt = nil
        for key in [accessTokenKey, refreshTokenKey, tokenExpiryKey, userIDKey, countryCodeKey] {
            KeychainStore.delete(key)
        }
        PlatformAccount.logout(.tidal)
    }

    // MARK: 设备码扫码登录

    private static var deviceCode: String?
    /// 当前待确认的用户码（二维码旁可展示，方便手动输入）。
    static var pendingUserCode: String?
    private static var pollInterval: Double = 5
    private static var deviceCodeDeadline: Date?
    private static var lastPollAt: Date?

    static func makeQR() async throws -> String {
        guard let url = URL(string: authBase + "/device_authorization") else {
            throw PlatformError.message("请求地址无效。")
        }
        let body = JSONHelper.formEncode([
            ("client_id", clientID),
            ("scope", scope)
        ])
        let (data, http) = try await PlatformSession.shared(.tidal).post(
            url, body: body,
            contentType: "application/x-www-form-urlencoded",
            headers: ["Accept": "application/json"])
        if http.statusCode == 429 {
            throw PlatformError.message("TIDAL 请求太频繁，请稍等一会儿再试。")
        }
        guard let json = JSONHelper.parse(data) else {
            throw PlatformError.message("TIDAL 服务器返回异常（HTTP \(http.statusCode)），请稍后重试。")
        }
        guard let code = JSONHelper.string(JSONHelper.first(json, ["deviceCode", "device_code"])),
              !code.isEmpty else {
            let message = JSONHelper.string(JSONHelper.first(
                json, ["error_description", "userMessage", "message"]))
            throw PlatformError.message(message.map { "TIDAL：\($0)" }
                ?? "没能获取 TIDAL 登录二维码，请稍后重试。")
        }
        deviceCode = code
        pendingUserCode = JSONHelper.string(JSONHelper.first(json, ["userCode", "user_code"]))
        if let interval = JSONHelper.int(json["interval"]), interval > 0 {
            pollInterval = Double(interval)
        } else {
            pollInterval = 5
        }
        if let expiresIn = JSONHelper.int(JSONHelper.first(json, ["expiresIn", "expires_in"])),
           expiresIn > 0 {
            deviceCodeDeadline = Date().addingTimeInterval(Double(expiresIn))
        } else {
            deviceCodeDeadline = nil
        }
        lastPollAt = nil

        if let complete = JSONHelper.string(JSONHelper.first(
            json, ["verificationUriComplete", "verification_uri_complete"])), !complete.isEmpty {
            return complete.hasPrefix("http") ? complete : "https://" + complete
        }
        let uri = JSONHelper.string(JSONHelper.first(
            json, ["verificationUri", "verification_uri"])) ?? "https://link.tidal.com"
        let base = uri.hasPrefix("http") ? uri : "https://" + uri
        if let userCode = pendingUserCode, !userCode.isEmpty {
            return base.hasSuffix("/") ? base + userCode : base + "/" + userCode
        }
        return base
    }

    static func pollQR() async throws -> QRLoginState {
        guard let code = deviceCode, !code.isEmpty else { return .expired }
        if let deadline = deviceCodeDeadline, Date() > deadline {
            deviceCode = nil
            return .expired
        }
        // 遵守服务器给的轮询间隔，避免 slow_down（通用扫码页每 2 秒轮询一次）
        if let last = lastPollAt, Date().timeIntervalSince(last) < pollInterval {
            return .waiting
        }
        guard let url = URL(string: authBase + "/token") else { return .expired }
        let body = JSONHelper.formEncode([
            ("grant_type", "urn:ietf:params:oauth:grant-type:device_code"),
            ("device_code", code),
            ("client_id", clientID),
            ("scope", scope)
        ])
        lastPollAt = Date()
        let data: Data
        let http: HTTPURLResponse
        do {
            (data, http) = try await PlatformSession.shared(.tidal).post(
                url, body: body,
                contentType: "application/x-www-form-urlencoded",
                headers: ["Accept": "application/json"])
        } catch {
            return .waiting // 轮询偶发网络错误不打断，下一轮再试
        }
        if http.statusCode == 429 {
            pollInterval += 5
            return .waiting
        }
        guard let json = JSONHelper.parse(data) else {
            return .waiting
        }
        if JSONHelper.string(JSONHelper.first(json, ["access_token", "accessToken"])) != nil {
            guard saveTokens(from: json) else {
                return .failed("TIDAL 登录成功但没拿到令牌，请刷新二维码重试。")
            }
            deviceCode = nil
            deviceCodeDeadline = nil
            lastPollAt = nil
            PlatformAccount.markLoggedIn(.tidal, nickname: nil)
            return .success
        }
        let errorText = (JSONHelper.string(JSONHelper.first(
            json, ["error", "subStatus", "status", "userMessage", "error_description"])) ?? "")
            .lowercased()
        if errorText.contains("authorization_pending") || errorText.contains("pending") {
            return .waiting
        }
        if errorText.contains("slow_down") {
            pollInterval += 5
            return .waiting
        }
        if errorText.contains("expired") {
            deviceCode = nil
            return .expired
        }
        if errorText.contains("access_denied") || errorText.contains("denied") {
            deviceCode = nil
            return .failed("你在 TIDAL 里取消了这次登录，如需登录请刷新二维码重试。")
        }
        let message = JSONHelper.string(JSONHelper.first(
            json, ["error_description", "userMessage", "message"]))
        deviceCode = nil
        return .failed(message.map { "TIDAL 登录失败：\($0)" }
            ?? "TIDAL 登录失败，请刷新二维码重试。")
    }

    // MARK: 令牌保存与刷新

    /// 保存令牌响应；refresh_token 缺失时保留旧的（刷新响应常不回新 refresh）。
    @discardableResult
    private static func saveTokens(from json: JSONDict) -> Bool {
        guard let access = JSONHelper.string(JSONHelper.first(
            json, ["access_token", "accessToken"])), !access.isEmpty else { return false }
        KeychainStore.save(access, for: accessTokenKey)
        if let refresh = JSONHelper.string(JSONHelper.first(
            json, ["refresh_token", "refreshToken"])), !refresh.isEmpty {
            KeychainStore.save(refresh, for: refreshTokenKey)
        }
        if let expiresIn = JSONHelper.int(JSONHelper.first(json, ["expires_in", "expiresIn"])),
           expiresIn > 0 {
            // 提前 60 秒视为过期，留刷新余量
            let expiry = Date().timeIntervalSince1970 + Double(expiresIn) - 60
            KeychainStore.save(String(expiry), for: tokenExpiryKey)
        }
        let user = JSONHelper.dict(json["user"]) ?? [:]
        if let userID = JSONHelper.string(JSONHelper.first(
            json, ["user_id", "userId"])) ?? JSONHelper.string(JSONHelper.first(
            user, ["userId", "user_id", "id"])), !userID.isEmpty {
            KeychainStore.save(userID, for: userIDKey)
        }
        if let country = JSONHelper.string(JSONHelper.first(
            json, ["country_code", "countryCode"])) ?? JSONHelper.string(JSONHelper.first(
            user, ["countryCode", "country_code"])), !country.isEmpty {
            KeychainStore.save(country, for: countryCodeKey)
        }
        return true
    }

    private static func refreshAccessToken() async -> Bool {
        guard let refresh = KeychainStore.load(refreshTokenKey), !refresh.isEmpty,
              let url = URL(string: authBase + "/token") else { return false }
        let body = JSONHelper.formEncode([
            ("grant_type", "refresh_token"),
            ("refresh_token", refresh),
            ("client_id", clientID),
            ("scope", scope)
        ])
        guard let (data, http) = try? await PlatformSession.shared(.tidal).post(
            url, body: body,
            contentType: "application/x-www-form-urlencoded",
            headers: ["Accept": "application/json"]),
              http.statusCode == 200,
              let json = JSONHelper.parse(data) else { return false }
        return saveTokens(from: json)
    }

    /// 返回可用 access token：过期则先刷新；没有令牌返回 nil。
    private static func validAccessToken() async -> String? {
        if let expiryText = KeychainStore.load(tokenExpiryKey),
           let expiry = Double(expiryText),
           Date().timeIntervalSince1970 >= expiry {
            _ = await refreshAccessToken()
        }
        if let access = KeychainStore.load(accessTokenKey), !access.isEmpty {
            return access
        }
        if await refreshAccessToken() {
            return KeychainStore.load(accessTokenKey)
        }
        return nil
    }

    private static var countryCode: String {
        if let saved = KeychainStore.load(countryCodeKey), !saved.isEmpty {
            return saved
        }
        return "US"
    }

    // MARK: API 请求

    /// GET api.tidal.com；401 时刷新令牌重试一次；429 抛中文提示。
    /// 非 200 不在此抛错（返回状态码由调用方决定降档/报错），网络错误抛中文。
    private static func apiGET(path: String, params: [(String, String)],
                               allowRefreshRetry: Bool = true) async throws -> (JSONDict, Int) {
        guard let token = await validAccessToken() else {
            throw PlatformError.notConfigured("请先扫码登录 TIDAL。")
        }
        guard let url = JSONHelper.queryURL(apiBase + path, params) else {
            throw PlatformError.message("请求地址无效。")
        }
        let headers = [
            "Authorization": "Bearer \(token)",
            "X-Tidal-Token": clientID,
            "Accept": "application/json"
        ]
        let (data, http) = try await PlatformSession.shared(.tidal).get(url, headers: headers)
        if http.statusCode == 429 {
            throw PlatformError.message("TIDAL 请求太频繁，请稍等一会儿再试。")
        }
        if http.statusCode == 401 && allowRefreshRetry {
            // 令牌可能已被服务端吊销/提前过期：强制刷新一次再试
            KeychainStore.save("0", for: tokenExpiryKey)
            if await refreshAccessToken() {
                return try await apiGET(path: path, params: params, allowRefreshRetry: false)
            }
        }
        return (JSONHelper.parse(data) ?? [:], http.statusCode)
    }

    private static func requireOK(_ json: JSONDict, _ status: Int) throws -> JSONDict {
        if status == 200 { return json }
        if status == 401 || status == 403 {
            throw PlatformError.message("TIDAL 登录已失效，请重新扫码登录。")
        }
        let message = JSONHelper.string(JSONHelper.first(
            json, ["userMessage", "message", "error_description"]))
        throw PlatformError.message(message.map { "TIDAL：\($0)" }
            ?? "TIDAL 请求失败（HTTP \(status)），请稍后重试。")
    }

    /// 当前用户 ID（令牌响应没带时用 /sessions 补齐并缓存）。
    private static func requireUserID() async throws -> String {
        if let saved = KeychainStore.load(userIDKey), !saved.isEmpty {
            return saved
        }
        let (json, status) = try await apiGET(path: "/sessions", params: [])
        let ok = try requireOK(json, status)
        guard let userID = JSONHelper.string(JSONHelper.first(ok, ["userId", "user_id"])),
              !userID.isEmpty else {
            throw PlatformError.message("没能读取 TIDAL 账号信息，请重新扫码登录。")
        }
        KeychainStore.save(userID, for: userIDKey)
        if let country = JSONHelper.string(JSONHelper.first(
            ok, ["countryCode", "country_code"])), !country.isEmpty {
            KeychainStore.save(country, for: countryCodeKey)
        }
        return userID
    }

    // MARK: 我的歌单与收藏

    static func myPlaylists() async throws -> [PlatformPlaylistSummary] {
        let userID = try await requireUserID()
        var summaries: [PlatformPlaylistSummary] = [
            PlatformPlaylistSummary(
                id: "tidal-liked",
                title: "我喜欢的歌曲",
                subtitle: "TIDAL 收藏",
                artworkURL: nil,
                trackCount: nil)
        ]
        var seen = Set<String>()
        var offset = 0
        let limit = 50
        while offset < 5000 {
            let (json, status) = try await apiGET(
                path: "/users/\(userID)/playlistsAndFavoritePlaylists",
                params: [("countryCode", countryCode),
                         ("limit", String(limit)),
                         ("offset", String(offset))])
            let ok = try requireOK(json, status)
            let items = JSONHelper.dictArray(ok["items"])
            if items.isEmpty { break }
            for item in items {
                let playlist = JSONHelper.dict(item["playlist"]) ?? item
                guard let uuid = JSONHelper.string(JSONHelper.first(
                    playlist, ["uuid", "id"])), !uuid.isEmpty,
                      !seen.contains(uuid) else { continue }
                seen.insert(uuid)
                let type = (JSONHelper.string(item["type"]) ?? "").uppercased()
                let creator = JSONHelper.dict(playlist["creator"]) ?? [:]
                let creatorID = JSONHelper.string(creator["id"])
                let subtitle: String
                if type.contains("FAVORITE") {
                    subtitle = "TIDAL 收藏歌单"
                } else if let creatorID = creatorID, creatorID == userID {
                    subtitle = "TIDAL 自建歌单"
                } else {
                    subtitle = "TIDAL 歌单"
                }
                summaries.append(PlatformPlaylistSummary(
                    id: "tidal-\(uuid)",
                    title: JSONHelper.string(playlist["title"]) ?? "TIDAL 歌单",
                    subtitle: subtitle,
                    artworkURL: coverURL(JSONHelper.string(JSONHelper.first(
                        playlist, ["squareImage", "image"]))),
                    trackCount: JSONHelper.int(JSONHelper.first(
                        playlist, ["numberOfTracks", "trackCount"]))))
            }
            offset += items.count
            let total = JSONHelper.int(ok["totalNumberOfItems"]) ?? 0
            if items.count < limit || (total > 0 && offset >= total) { break }
        }
        return summaries
    }

    static func playlistTracks(summaryID: String) async throws -> [Track] {
        if summaryID == "tidal-liked" {
            let userID = try await requireUserID()
            return try await pagedTracks(
                path: "/users/\(userID)/favorites/tracks", limit: 100)
        }
        let uuid = summaryID.hasPrefix("tidal-")
            ? String(summaryID.dropFirst("tidal-".count)) : summaryID
        return try await pagedTracks(path: "/playlists/\(uuid)/tracks", limit: 100)
    }

    private static func pagedTracks(path: String, limit: Int) async throws -> [Track] {
        var tracks: [Track] = []
        var offset = 0
        while offset < 10000 {
            let (json, status) = try await apiGET(
                path: path,
                params: [("countryCode", countryCode),
                         ("limit", String(limit)),
                         ("offset", String(offset))])
            let ok = try requireOK(json, status)
            let items = JSONHelper.dictArray(ok["items"])
            if items.isEmpty { break }
            tracks += items.compactMap { mapTrack(unwrapTrack($0)) }
            offset += items.count
            let total = JSONHelper.int(ok["totalNumberOfItems"]) ?? 0
            if items.count < limit || (total > 0 && offset >= total) { break }
        }
        return tracks
    }

    // MARK: 搜索

    static func search(_ query: String) async throws -> [Track] {
        let (json, status) = try await apiGET(
            path: "/search/tracks",
            params: [("query", query),
                     ("countryCode", countryCode),
                     ("limit", "30"),
                     ("offset", "0")])
        let ok = try requireOK(json, status)
        var items = JSONHelper.dictArray(ok["items"])
        if items.isEmpty, let tracks = JSONHelper.dict(ok["tracks"]) {
            items = JSONHelper.dictArray(tracks["items"])
        }
        return items.compactMap { mapTrack(unwrapTrack($0)) }
    }

    // MARK: 曲目映射

    /// 收藏/歌单条目常把曲目包在 item/track 里，搜索则直接是曲目。
    private static func unwrapTrack(_ item: JSONDict) -> JSONDict {
        if let inner = JSONHelper.dict(item["item"]) { return inner }
        if let inner = JSONHelper.dict(item["track"]) { return inner }
        return item
    }

    private static func coverURL(_ cover: String?) -> String? {
        guard let cover = cover, !cover.isEmpty else { return nil }
        if cover.hasPrefix("http") { return cover }
        let path = cover.replacingOccurrences(of: "-", with: "/")
        return "https://resources.tidal.com/images/\(path)/320x320.jpg"
    }

    private static func mapTrack(_ item: JSONDict) -> Track? {
        guard let trackID = JSONHelper.string(item["id"]), !trackID.isEmpty else { return nil }
        let title = JSONHelper.string(item["title"]) ?? "未知歌曲"
        var artistNames: [String] = []
        for artist in JSONHelper.dictArray(item["artists"]) {
            if let name = JSONHelper.string(artist["name"]), !name.isEmpty {
                artistNames.append(name)
            }
        }
        if artistNames.isEmpty, let artist = JSONHelper.dict(item["artist"]),
           let name = JSONHelper.string(artist["name"]), !name.isEmpty {
            artistNames.append(name)
        }
        let album = JSONHelper.dict(item["album"]) ?? [:]
        let artwork = coverURL(JSONHelper.string(album["cover"]))
            ?? coverURL(JSONHelper.string(JSONHelper.first(item, ["image", "cover"])))
        var duration: Double?
        if let seconds = JSONHelper.int(item["duration"]), seconds > 0 {
            duration = Double(seconds)
        }
        return Track(
            id: "tidal-\(trackID)",
            title: title,
            artist: artistNames.isEmpty ? "未知歌手" : artistNames.joined(separator: ", "),
            album: JSONHelper.string(album["title"]),
            artworkURL: artwork,
            duration: duration,
            source: "tidal",
            externalURL: "https://tidal.com/track/\(trackID)",
            resolveKey: "tidal:\(trackID)")
    }

    // MARK: 播放取链（按音质降级、按账号权益）

    static func playbackURL(trackID: String,
                            quality: AudioQuality) async throws -> (URL, String)? {
        guard isLoggedIn else { return nil }
        let attempts: [String]
        switch quality {
        case .lossless:
            attempts = ["HI_RES_LOSSLESS", "LOSSLESS", "HIGH", "LOW"]
        case .high, .auto:
            attempts = ["HIGH", "LOW"]
        case .standard:
            attempts = ["LOW"]
        }
        for attempt in attempts {
            if let result = try await playbackAttempt(trackID: trackID, audioQuality: attempt) {
                return result
            }
        }
        return nil
    }

    private static func qualityLabel(_ audioQuality: String) -> String {
        switch audioQuality.uppercased() {
        case "HI_RES_LOSSLESS", "HI_RES", "MQA":
            return "无损 Hi-Res"
        case "LOSSLESS":
            return "无损 FLAC"
        case "HIGH":
            return "高品质 AAC 320k"
        default:
            return "标准 AAC 96k"
        }
    }

    /// 单档尝试：只接受完整曲目（FULL）+ 未加密 BTS manifest 的直链；
    /// DASH / 加密 / 试听片段一律返回 nil，由上层降档。
    private static func playbackAttempt(trackID: String,
                                        audioQuality: String) async throws -> (URL, String)? {
        let (json, status) = try await apiGET(
            path: "/tracks/\(trackID)/playbackinfopostpaywall",
            params: [("countryCode", countryCode),
                     ("audioquality", audioQuality),
                     ("playbackmode", "STREAM"),
                     ("assetpresentation", "FULL")])
        guard status == 200 else { return nil }
        let presentation = (JSONHelper.string(json["assetPresentation"]) ?? "").uppercased()
        guard presentation == "FULL" else { return nil }
        if let key = JSONHelper.string(json["encryptionKey"]), !key.isEmpty {
            return nil
        }
        let mimeType = (JSONHelper.string(json["manifestMimeType"]) ?? "").lowercased()
        guard mimeType.contains("bts") else { return nil } // dash 等格式降档
        guard let manifestText = JSONHelper.string(json["manifest"]),
              let manifestData = Data(base64Encoded: manifestText),
              let manifest = JSONHelper.parse(manifestData) else { return nil }
        if let key = JSONHelper.string(manifest["encryptionKey"]), !key.isEmpty {
            return nil
        }
        if let encryptionType = JSONHelper.string(manifest["encryptionType"]),
           !encryptionType.isEmpty, encryptionType.uppercased() != "NONE" {
            return nil
        }
        for candidate in JSONHelper.array(manifest["urls"]) {
            if let text = candidate as? String, text.hasPrefix("http"),
               let url = URL(string: text) {
                // 标签以服务器实际返回档位为准（权益不足时可能低于请求档位）
                let actual = JSONHelper.string(json["audioQuality"]) ?? audioQuality
                return (url, qualityLabel(actual))
            }
        }
        return nil
    }
}

// MARK: - SoundCloud

enum SoundCloudService {
    private static let apiBase = "https://api-v2.soundcloud.com"
    private static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
        + "(KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    /// 官方登录页（协调者用 WKWebView 打开，用户在官方页面完成登录）。
    static var loginURLString = "https://soundcloud.com/signin"

    // 钥匙串键（协调者在 CredentialKeys 统一登记）
    private static let oauthTokenKey = "soundcloud.oauthToken"
    private static let userIDKey = "soundcloud.userID"

    static var isLoggedIn: Bool {
        KeychainStore.load(oauthTokenKey) != nil
    }

    static func logout() {
        KeychainStore.delete(oauthTokenKey)
        KeychainStore.delete(userIDKey)
        PlatformAccount.logout(.soundcloud)
    }

    /// 从 WKWebView 登录后的 Cookie 中提取 oauth_token 并校验。
    /// 令牌只存本机钥匙串；校验失败不保存、不标记登录。
    static func handleLoginCookies(_ cookies: [HTTPCookie]) async -> Bool {
        guard let cookie = cookies.first(where: { $0.name == "oauth_token" }) else {
            return false
        }
        var token = cookie.value.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.hasPrefix("\"") && token.hasSuffix("\"") && token.count > 1 {
            token = String(token.dropFirst().dropLast())
        }
        if token.contains("%"), let decoded = token.removingPercentEncoding {
            token = decoded
        }
        guard !token.isEmpty else { return false }
        KeychainStore.save(token, for: oauthTokenKey)
        do {
            let me = try await fetchMe()
            guard let userID = JSONHelper.string(me["id"]), !userID.isEmpty else {
                KeychainStore.delete(oauthTokenKey)
                return false
            }
            KeychainStore.save(userID, for: userIDKey)
            PlatformAccount.markLoggedIn(
                .soundcloud, nickname: JSONHelper.string(me["username"]))
            return true
        } catch {
            KeychainStore.delete(oauthTokenKey)
            KeychainStore.delete(userIDKey)
            return false
        }
    }

    // MARK: 网页 client_id 运行时抓取（公开网页标识，缓存 24 小时）

    private static let clientIDCacheKey = "soundcloud.clientID.cache"
    private static let clientIDCachedAtKey = "soundcloud.clientID.cachedAt"
    private static var cachedClientID: String?
    private static var cachedClientIDAt: Date?
    private static var lastForcedRefreshAt: Date?
    private static let clientIDLock = NSLock()

    private static func memoryCachedClientID(maxAge: TimeInterval) -> String? {
        clientIDLock.lock()
        defer { clientIDLock.unlock() }
        guard let value = cachedClientID, let at = cachedClientIDAt,
              Date().timeIntervalSince(at) < maxAge else { return nil }
        return value
    }

    private static func storeClientID(_ value: String) {
        clientIDLock.lock()
        cachedClientID = value
        cachedClientIDAt = Date()
        clientIDLock.unlock()
        UserDefaults.standard.set(value, forKey: clientIDCacheKey)
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: clientIDCachedAtKey)
    }

    private static func anyCachedClientID() -> String? {
        if let value = memoryCachedClientID(maxAge: TimeInterval.greatestFiniteMagnitude) {
            return value
        }
        return UserDefaults.standard.string(forKey: clientIDCacheKey)
    }

    private static func fetchClientID(forceRefresh: Bool) async throws -> String {
        let maxAge: TimeInterval = 24 * 60 * 60
        if forceRefresh {
            // 401 也可能是令牌失效而非 client_id 轮换；5 分钟内只强制重抓一次，
            // 避免每个请求都去抓 soundcloud.com 首页与 JS。
            clientIDLock.lock()
            let recent = lastForcedRefreshAt.map {
                Date().timeIntervalSince($0) < 5 * 60
            } ?? false
            if !recent { lastForcedRefreshAt = Date() }
            clientIDLock.unlock()
            if recent, let cached = anyCachedClientID(), !cached.isEmpty {
                return cached
            }
        }
        if !forceRefresh {
            if let value = memoryCachedClientID(maxAge: maxAge) { return value }
            if let saved = UserDefaults.standard.string(forKey: clientIDCacheKey),
               !saved.isEmpty {
                let cachedAt = UserDefaults.standard.double(forKey: clientIDCachedAtKey)
                if cachedAt > 0,
                   Date().timeIntervalSince1970 - cachedAt < maxAge {
                    clientIDLock.lock()
                    cachedClientID = saved
                    cachedClientIDAt = Date(timeIntervalSince1970: cachedAt)
                    clientIDLock.unlock()
                    return saved
                }
            }
        }
        do {
            let value = try await scrapeClientID()
            storeClientID(value)
            return value
        } catch {
            // 抓取失败时宁可用过期缓存，也不要整页不可用
            if !forceRefresh, let stale = anyCachedClientID(), !stale.isEmpty {
                return stale
            }
            throw error
        }
    }

    private static func scrapeClientID() async throws -> String {
        let session = PlatformSession.shared(.soundcloud)
        guard let homeURL = URL(string: "https://soundcloud.com/") else {
            throw PlatformError.message("请求地址无效。")
        }
        let (homeData, homeHTTP) = try await session.get(
            homeURL, headers: ["User-Agent": userAgent])
        guard homeHTTP.statusCode == 200,
              let html = String(data: homeData, encoding: .utf8) else {
            throw PlatformError.message("没能打开 SoundCloud 网页，请稍后重试。")
        }
        let scriptURLs = allMatches(
            pattern: "https://a-v2\\.sndcdn\\.com/assets/[A-Za-z0-9\\-_]+\\.js", in: html)
        // client_id 通常在靠后的主包里，从后往前找（最多试 10 个文件）
        for script in scriptURLs.reversed().prefix(10) {
            guard let url = URL(string: script),
                  let (data, http) = try? await session.get(
                    url, headers: ["User-Agent": userAgent]),
                  http.statusCode == 200,
                  let js = String(data: data, encoding: .utf8) else { continue }
            if let value = JSONHelper.regexCapture(
                "client_id\\s*:\\s*\"([A-Za-z0-9]{20,})\"", in: js) {
                return value
            }
        }
        throw PlatformError.message("没能获取 SoundCloud 网页客户端标识，请稍后重试。")
    }

    private static func allMatches(pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        var results: [String] = []
        for match in regex.matches(in: text, range: range) {
            if let matchRange = Range(match.range, in: text) {
                results.append(String(text[matchRange]))
            }
        }
        return results
    }

    // MARK: api-v2 请求

    /// 发起 api-v2 请求（path 为相对路径或 next_href 绝对地址）。
    /// 自动带 client_id 与 OAuth 令牌；401/403 时刷新 client_id 重试一次；
    /// 429 抛中文提示；其它非 200 返回状态码由调用方处理。
    private static func apiRequest(pathOrURL: String,
                                   params: [(String, String)] = [],
                                   allowClientRefresh: Bool = true) async throws -> (Any?, Int) {
        let clientID = try await fetchClientID(forceRefresh: false)
        let base = pathOrURL.hasPrefix("http") ? pathOrURL : apiBase + pathOrURL
        guard var components = URLComponents(string: base) else {
            throw PlatformError.message("请求地址无效。")
        }
        var queryItems = (components.queryItems ?? []).filter { $0.name != "client_id" }
        for param in params where !queryItems.contains(where: { $0.name == param.0 }) {
            queryItems.append(URLQueryItem(name: param.0, value: param.1))
        }
        queryItems.append(URLQueryItem(name: "client_id", value: clientID))
        components.queryItems = queryItems
        guard let url = components.url else {
            throw PlatformError.message("请求地址无效。")
        }
        var headers = ["Accept": "application/json", "User-Agent": userAgent]
        if let token = KeychainStore.load(oauthTokenKey), !token.isEmpty {
            headers["Authorization"] = "OAuth \(token)"
        }
        let (data, http) = try await PlatformSession.shared(.soundcloud).get(
            url, headers: headers)
        if http.statusCode == 429 {
            throw PlatformError.message("SoundCloud 请求太频繁，请稍等一会儿再试。")
        }
        if (http.statusCode == 401 || http.statusCode == 403) && allowClientRefresh {
            // 可能是网页 client_id 已轮换：强制刷新一次再试
            _ = try await fetchClientID(forceRefresh: true)
            return try await apiRequest(pathOrURL: pathOrURL, params: params,
                                        allowClientRefresh: false)
        }
        let parsed = try? JSONSerialization.jsonObject(with: data)
        return (parsed, http.statusCode)
    }

    private static func apiDict(pathOrURL: String,
                                params: [(String, String)] = []) async throws -> JSONDict {
        let (parsed, status) = try await apiRequest(pathOrURL: pathOrURL, params: params)
        let dict = JSONHelper.dict(parsed) ?? [:]
        if status == 200 { return dict }
        if status == 401 || status == 403 {
            throw PlatformError.message("SoundCloud 登录已失效，请重新登录。")
        }
        var message: String?
        if let errors = JSONHelper.dictArray(dict["errors"]).first {
            message = JSONHelper.string(errors["error_message"])
        }
        throw PlatformError.message(message.map { "SoundCloud：\($0)" }
            ?? "SoundCloud 请求失败（HTTP \(status)），请稍后重试。")
    }

    /// 跟 next_href 拉全 collection（linked_partitioning 分页）。
    private static func fetchCollection(path: String,
                                        params: [(String, String)]) async throws -> [JSONDict] {
        var results: [JSONDict] = []
        var nextPath: String? = path
        var nextParams = params
        var pages = 0
        while let current = nextPath, pages < 50 {
            let dict = try await apiDict(pathOrURL: current, params: nextParams)
            let collection = JSONHelper.dictArray(dict["collection"])
            if collection.isEmpty { break }
            results += collection
            nextPath = JSONHelper.string(dict["next_href"])
            nextParams = []
            pages += 1
        }
        return results
    }

    private static func fetchMe() async throws -> JSONDict {
        try await apiDict(pathOrURL: "/me")
    }

    private static func requireUserID() async throws -> String {
        guard isLoggedIn else {
            throw PlatformError.notConfigured("请先登录 SoundCloud。")
        }
        if let saved = KeychainStore.load(userIDKey), !saved.isEmpty {
            return saved
        }
        let me = try await fetchMe()
        guard let userID = JSONHelper.string(me["id"]), !userID.isEmpty else {
            throw PlatformError.message("没能读取 SoundCloud 账号信息，请重新登录。")
        }
        KeychainStore.save(userID, for: userIDKey)
        return userID
    }

    // MARK: 我的歌单与收藏

    static func myPlaylists() async throws -> [PlatformPlaylistSummary] {
        let userID = try await requireUserID()
        var summaries: [PlatformPlaylistSummary] = [
            PlatformPlaylistSummary(
                id: "soundcloud-liked",
                title: "喜欢的歌曲",
                subtitle: "SoundCloud 收藏",
                artworkURL: nil,
                trackCount: nil)
        ]
        var seen = Set<String>()

        let own = try await fetchCollection(
            path: "/users/\(userID)/playlists",
            params: [("limit", "200"), ("linked_partitioning", "1")])
        for item in own {
            if let summary = mapPlaylist(item, idPrefix: "soundcloud-",
                                         subtitle: "SoundCloud 自建歌单"),
               !seen.contains(summary.id) {
                seen.insert(summary.id)
                summaries.append(summary)
            }
        }
        // 收藏歌单拉取失败不影响自建歌单展示
        let likedPlaylists = (try? await fetchCollection(
            path: "/users/\(userID)/playlist_likes",
            params: [("limit", "200"), ("linked_partitioning", "1")])) ?? []
        for item in likedPlaylists {
            let playlist = JSONHelper.dict(item["playlist"]) ?? item
            if let summary = mapPlaylist(playlist, idPrefix: "soundcloud-fav-",
                                         subtitle: "SoundCloud 收藏歌单") {
                // 与自建歌单重复时只保留自建那条
                let ownID = "soundcloud-" + String(
                    summary.id.dropFirst("soundcloud-fav-".count))
                if !seen.contains(ownID) && !seen.contains(summary.id) {
                    seen.insert(summary.id)
                    summaries.append(summary)
                }
            }
        }
        return summaries
    }

    private static func mapPlaylist(_ item: JSONDict, idPrefix: String,
                                    subtitle: String) -> PlatformPlaylistSummary? {
        guard let playlistID = JSONHelper.string(item["id"]), !playlistID.isEmpty else {
            return nil
        }
        var artwork = artworkURL(JSONHelper.string(item["artwork_url"]))
        if artwork == nil {
            // 歌单本身没封面时借第一首歌的封面
            for track in JSONHelper.dictArray(item["tracks"]) {
                if let value = artworkURL(JSONHelper.string(track["artwork_url"])) {
                    artwork = value
                    break
                }
            }
        }
        return PlatformPlaylistSummary(
            id: idPrefix + playlistID,
            title: JSONHelper.string(item["title"]) ?? "SoundCloud 歌单",
            subtitle: subtitle,
            artworkURL: artwork,
            trackCount: JSONHelper.int(JSONHelper.first(item, ["track_count", "trackCount"])))
    }

    static func playlistTracks(summaryID: String) async throws -> [Track] {
        if summaryID == "soundcloud-liked" {
            let userID = try await requireUserID()
            let likes = try await fetchCollection(
                path: "/users/\(userID)/likes",
                params: [("limit", "200"), ("linked_partitioning", "1")])
            var tracks: [Track] = []
            for item in likes {
                // /likes 里可能混有歌单收藏，只取 track 项
                if let track = JSONHelper.dict(item["track"]),
                   let mapped = mapTrack(track) {
                    tracks.append(mapped)
                }
            }
            return tracks
        }
        var playlistID = summaryID
        if playlistID.hasPrefix("soundcloud-fav-") {
            playlistID = String(playlistID.dropFirst("soundcloud-fav-".count))
        } else if playlistID.hasPrefix("soundcloud-") {
            playlistID = String(playlistID.dropFirst("soundcloud-".count))
        }
        let playlist = try await apiDict(
            pathOrURL: "/playlists/\(playlistID)",
            params: [("representation", "full")])
        let rawTracks = JSONHelper.dictArray(playlist["tracks"])
        // representation=full 里靠后的曲目常只有 id 桩，需要批量补全
        var stubIDs: [String] = []
        for track in rawTracks where JSONHelper.string(track["title"]) == nil {
            if let id = JSONHelper.string(track["id"]), !stubIDs.contains(id) {
                stubIDs.append(id)
            }
        }
        var fetchedByID: [String: JSONDict] = [:]
        var index = 0
        while index < stubIDs.count {
            let batch = Array(stubIDs[index..<min(index + 50, stubIDs.count)])
            index += batch.count
            let (parsed, status) = try await apiRequest(
                pathOrURL: "/tracks",
                params: [("ids", batch.joined(separator: ","))])
            guard status == 200 else { continue }
            for track in JSONHelper.dictArray(parsed) {
                if let id = JSONHelper.string(track["id"]) {
                    fetchedByID[id] = track
                }
            }
        }
        // 按歌单原序重排
        var tracks: [Track] = []
        for raw in rawTracks {
            let full: JSONDict
            if JSONHelper.string(raw["title"]) != nil {
                full = raw
            } else if let id = JSONHelper.string(raw["id"]),
                      let fetched = fetchedByID[id] {
                full = fetched
            } else {
                continue
            }
            if let mapped = mapTrack(full) {
                tracks.append(mapped)
            }
        }
        return tracks
    }

    // MARK: 搜索

    static func search(_ query: String) async throws -> [Track] {
        let dict = try await apiDict(
            pathOrURL: "/search/tracks",
            params: [("q", query), ("limit", "30")])
        return JSONHelper.dictArray(dict["collection"]).compactMap(mapTrack)
    }

    // MARK: 曲目映射

    private static func artworkURL(_ value: String?) -> String? {
        guard let value = value, !value.isEmpty else { return nil }
        return value.replacingOccurrences(of: "-large", with: "-t500x500")
    }

    private static func mapTrack(_ item: JSONDict) -> Track? {
        guard let trackID = JSONHelper.string(item["id"]), !trackID.isEmpty,
              let title = JSONHelper.string(item["title"]), !title.isEmpty else { return nil }
        let user = JSONHelper.dict(item["user"]) ?? [:]
        var duration: Double?
        if let millis = JSONHelper.int(item["duration"]), millis > 0 {
            duration = Double(millis) / 1000
        }
        return Track(
            id: "soundcloud-\(trackID)",
            title: title,
            artist: JSONHelper.string(user["username"]) ?? "未知歌手",
            album: nil,
            artworkURL: artworkURL(JSONHelper.string(item["artwork_url"]))
                ?? artworkURL(JSONHelper.string(user["avatar_url"])),
            duration: duration,
            source: "soundcloud",
            externalURL: JSONHelper.string(item["permalink_url"]),
            resolveKey: "soundcloud:\(trackID)")
    }

    // MARK: 播放取链（非加密转码、按账号权益）

    /// payload 为 resolveKey 中 "soundcloud:" 之后的 track id。
    /// 只选非加密转码；全部为试听片段（snipped）时返回 nil，不播片段冒充全曲。
    static func playbackURL(payload: String,
                            quality: AudioQuality) async throws -> (URL, String)? {
        let trackID = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trackID.isEmpty else { return nil }
        let (parsed, status) = try await apiRequest(pathOrURL: "/tracks/\(trackID)")
        guard status == 200, let track = JSONHelper.dict(parsed) else { return nil }
        let media = JSONHelper.dict(track["media"]) ?? [:]
        let transcodings = JSONHelper.dictArray(media["transcodings"])
        if transcodings.isEmpty { return nil }
        if transcodings.allSatisfy({ isSnipped($0) }) { return nil }

        var candidates = transcodings.filter { transcoding in
            guard JSONHelper.string(transcoding["url"]) != nil else { return false }
            if isSnipped(transcoding) { return false }
            let format = JSONHelper.dict(transcoding["format"]) ?? [:]
            let proto = (JSONHelper.string(format["protocol"]) ?? "").lowercased()
            if proto.contains("encrypted") { return false }
            return true
        }
        if candidates.isEmpty { return nil }
        candidates.sort { lhs, rhs in
            let lhsScore = transcodingScore(lhs, quality: quality)
            let rhsScore = transcodingScore(rhs, quality: quality)
            if lhsScore.0 != rhsScore.0 { return lhsScore.0 > rhsScore.0 }
            return lhsScore.1 > rhsScore.1
        }

        let trackAuthorization = JSONHelper.string(track["track_authorization"])
        for candidate in candidates.prefix(4) {
            guard let transcodingURL = JSONHelper.string(candidate["url"]) else { continue }
            var params: [(String, String)] = []
            if let trackAuthorization = trackAuthorization, !trackAuthorization.isEmpty {
                params.append(("track_authorization", trackAuthorization))
            }
            guard let (signedParsed, signedStatus) = try? await apiRequest(
                pathOrURL: transcodingURL, params: params),
                  signedStatus == 200,
                  let signed = JSONHelper.dict(signedParsed),
                  let text = JSONHelper.string(signed["url"]),
                  text.hasPrefix("http"),
                  let url = URL(string: text) else { continue }
            return (url, qualityLabel(candidate))
        }
        return nil
    }

    private static func isSnipped(_ transcoding: JSONDict) -> Bool {
        if let value = transcoding["snipped"] as? Bool { return value }
        if let value = transcoding["snipped"] as? NSNumber { return value.boolValue }
        return false
    }

    /// (格式分, 音质分)：优先非加密 AAC HLS，其次其它 HLS，最后渐进式。
    /// 音质分按所选档位排序：高品质/无损选最高，标准优先约 96k 的 sq。
    private static func transcodingScore(_ transcoding: JSONDict,
                                         quality: AudioQuality) -> (Int, Int) {
        let format = JSONHelper.dict(transcoding["format"]) ?? [:]
        let proto = (JSONHelper.string(format["protocol"]) ?? "").lowercased()
        let mime = (JSONHelper.string(format["mime_type"]) ?? "").lowercased()
        let preset = (JSONHelper.string(transcoding["preset"]) ?? "").lowercased()
        let isAAC = preset.contains("aac") || mime.contains("mp4")
        let formatScore: Int
        if isAAC && proto.contains("hls") {
            formatScore = 3
        } else if proto.contains("hls") {
            formatScore = 2
        } else {
            formatScore = 1
        }
        let rank = qualityRank(transcoding) // hq=3, sq=2, lq=1
        let qualityScore: Int
        switch quality {
        case .lossless, .high, .auto:
            qualityScore = rank
        case .standard:
            // 标准档：sq(96k) 最优，其次 lq，最后才用 hq 省流量
            qualityScore = (rank == 2) ? 3 : (rank == 1 ? 2 : 1)
        }
        return (formatScore, qualityScore)
    }

    private static func qualityRank(_ transcoding: JSONDict) -> Int {
        let quality = (JSONHelper.string(transcoding["quality"]) ?? "").lowercased()
        if quality == "hq" { return 3 }
        if quality == "sq" { return 2 }
        if quality == "lq" { return 1 }
        // 没有 quality 字段时按 preset 里的码率估（aac_160k / aac_96k 等）
        let preset = (JSONHelper.string(transcoding["preset"]) ?? "").lowercased()
        if let bitrateText = JSONHelper.regexCapture("_(\\d+)k", in: preset),
           let bitrate = Int(bitrateText) {
            if bitrate >= 128 { return 3 }
            if bitrate >= 64 { return 2 }
            return 1
        }
        return 2
    }

    private static func qualityLabel(_ transcoding: JSONDict) -> String {
        let preset = (JSONHelper.string(transcoding["preset"]) ?? "").lowercased()
        let isAAC = preset.contains("aac")
        let formatName = isAAC ? "AAC" : "MP3"
        if qualityRank(transcoding) >= 3 {
            if let bitrate = JSONHelper.regexCapture("_(\\d+)k", in: preset) {
                return "高品质 \(formatName) \(bitrate)k"
            }
            return "高品质 \(formatName)"
        }
        if let bitrate = JSONHelper.regexCapture("_(\\d+)k", in: preset) {
            return "标准 \(formatName) \(bitrate)k"
        }
        return "标准 \(formatName)"
    }
}
