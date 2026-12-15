import Foundation
import CommonCrypto

// MARK: - HTTP 基础

enum PlatformHTTP {
    static func getData(_ url: URL, headers: [String: String] = [:]) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw PlatformError.http(http.statusCode, String(body.prefix(200)))
        }
        return data
    }

    static func getJSON<T: Decodable>(_ type: T.Type, url: URL, headers: [String: String] = [:]) async throws -> T {
        let data = try await getData(url, headers: headers)
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw PlatformError.message("服务器返回的数据无法解析：\(error.localizedDescription)")
        }
    }

    static func postData(_ url: URL, body: Data, contentType: String,
                         headers: [String: String] = [:]) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.timeoutInterval = 20
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw PlatformError.http(http.statusCode, String(text.prefix(300)))
        }
        return data
    }

    static func normalizedBaseURL(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        if !text.isEmpty, !text.hasPrefix("http://"), !text.hasPrefix("https://") {
            text = "https://" + text
        }
        return text
    }

    static func makeURL(base: String, path: String, query: [URLQueryItem] = []) -> URL? {
        guard var components = URLComponents(string: base + path) else { return nil }
        if !query.isEmpty { components.queryItems = query }
        return components.url
    }
}

enum CryptoHash {
    static func md5Hex(_ text: String) -> String {
        let data = Data(text.utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        data.withUnsafeBytes { buffer in
            _ = CC_MD5(buffer.baseAddress, CC_LONG(data.count), &digest)
        }
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func sha256(_ data: Data) -> Data {
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        data.withUnsafeBytes { buffer in
            _ = CC_SHA256(buffer.baseAddress, CC_LONG(data.count), &digest)
        }
        return Data(digest)
    }
}

// MARK: - Navidrome / Subsonic

enum SubsonicService {
    static var serverURL: String {
        get { UserDefaults.standard.string(forKey: "subsonic.serverURL") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "subsonic.serverURL") }
    }
    static var username: String {
        get { UserDefaults.standard.string(forKey: "subsonic.username") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "subsonic.username") }
    }
    static var isConfigured: Bool {
        !serverURL.isEmpty && !username.isEmpty && KeychainStore.load(CredentialKeys.subsonicPassword) != nil
    }

    private static func authQuery() throws -> [URLQueryItem] {
        let base = PlatformHTTP.normalizedBaseURL(serverURL)
        guard !base.isEmpty, !username.isEmpty,
              let password = KeychainStore.load(CredentialKeys.subsonicPassword), !password.isEmpty else {
            throw PlatformError.notConfigured("请先填写 Navidrome / Subsonic 服务器地址、用户名和密码。")
        }
        let salt = String(UUID().uuidString.prefix(8)).lowercased()
        let token = CryptoHash.md5Hex(password + salt)
        return [
            URLQueryItem(name: "u", value: username),
            URLQueryItem(name: "t", value: token),
            URLQueryItem(name: "s", value: salt),
            URLQueryItem(name: "v", value: "1.16.1"),
            URLQueryItem(name: "c", value: "FoliaPlayer"),
            URLQueryItem(name: "f", value: "json")
        ]
    }

    private static func endpoint(_ name: String, extra: [URLQueryItem] = []) throws -> URL {
        let base = PlatformHTTP.normalizedBaseURL(serverURL)
        guard let url = PlatformHTTP.makeURL(base: base, path: "/rest/\(name)",
                                             query: try authQuery() + extra) else {
            throw PlatformError.message("服务器地址无效，请检查后重试。")
        }
        return url
    }

    private struct Envelope<T: Decodable>: Decodable {
        struct Inner: Decodable {
            var status: String?
            var error: ErrorBody?
            var payload: T?
            enum CodingKeys: String, CodingKey { case status, error }
            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                status = try container.decodeIfPresent(String.self, forKey: .status)
                error = try container.decodeIfPresent(ErrorBody.self, forKey: .error)
                payload = try T(from: decoder)
            }
        }
        struct ErrorBody: Decodable {
            var code: Int?
            var message: String?
        }
        var subsonicResponse: Inner
        enum CodingKeys: String, CodingKey {
            case subsonicResponse = "subsonic-response"
        }
    }

    private static func fetch<T: Decodable>(_ type: T.Type, endpoint name: String,
                                            extra: [URLQueryItem] = []) async throws -> T {
        let url = try endpoint(name, extra: extra)
        let envelope = try await PlatformHTTP.getJSON(Envelope<T>.self, url: url)
        if envelope.subsonicResponse.status != "ok" {
            throw PlatformError.message(envelope.subsonicResponse.error?.message ?? "服务器返回错误，请检查账号。")
        }
        guard let payload = envelope.subsonicResponse.payload else {
            throw PlatformError.emptyResult("服务器没有返回数据。")
        }
        return payload
    }

    private struct PingPayload: Decodable { var version: String? }

    static func ping() async throws {
        _ = try await fetch(PingPayload.self, endpoint: "ping")
    }

    private struct PlaylistsPayload: Decodable {
        struct Wrapper: Decodable { var playlist: [Item]? }
        struct Item: Decodable {
            var id: String?
            var name: String?
            var songCount: Int?
            var coverArt: String?
            var owner: String?
        }
        var playlists: Wrapper?
    }

    static func playlists() async throws -> [PlatformPlaylistSummary] {
        let payload = try await fetch(PlaylistsPayload.self, endpoint: "getPlaylists")
        return (payload.playlists?.playlist ?? []).compactMap { item in
            guard let id = item.id else { return nil }
            return PlatformPlaylistSummary(
                id: id,
                title: item.name ?? "未命名歌单",
                subtitle: item.owner.map { "by \($0)" },
                artworkURL: item.coverArt.flatMap { coverArtURL(id: $0) },
                trackCount: item.songCount
            )
        }
    }

    private struct SongItem: Decodable {
        var id: String?
        var title: String?
        var artist: String?
        var album: String?
        var coverArt: String?
        var duration: Int?
    }

    private struct PlaylistPayload: Decodable {
        struct Detail: Decodable {
            var name: String?
            var entry: [SongItem]?
        }
        var playlist: Detail?
    }

    static func playlistTracks(id: String) async throws -> [Track] {
        let payload = try await fetch(PlaylistPayload.self, endpoint: "getPlaylist",
                                      extra: [URLQueryItem(name: "id", value: id)])
        return (payload.playlist?.entry ?? []).compactMap(mapSong)
    }

    private struct StarredPayload: Decodable {
        struct Starred: Decodable { var song: [SongItem]? }
        var starred2: Starred?
    }

    static func starredTracks() async throws -> [Track] {
        let payload = try await fetch(StarredPayload.self, endpoint: "getStarred2")
        return (payload.starred2?.song ?? []).compactMap(mapSong)
    }

    private static func mapSong(_ song: SongItem) -> Track? {
        guard let id = song.id else { return nil }
        return Track(
            id: "subsonic-\(id)",
            title: song.title ?? "未知曲目",
            artist: song.artist ?? "未知歌手",
            album: song.album,
            artworkURL: song.coverArt.flatMap { coverArtURL(id: $0) },
            duration: song.duration.map { Double($0) },
            source: "subsonic",
            resolveKey: "subsonic:\(id)"
        )
    }

    static func streamURL(id: String) -> String? {
        streamURL(id: id, quality: AppSettings.shared.currentQuality)
    }

    static func streamURL(id: String, quality: AudioQuality) -> String? {
        var extra = [URLQueryItem(name: "id", value: id)]
        switch quality {
        case .standard:
            extra.append(URLQueryItem(name: "maxBitRate", value: "128"))
            extra.append(URLQueryItem(name: "format", value: "mp3"))
        case .high, .auto:
            extra.append(URLQueryItem(name: "maxBitRate", value: "320"))
            extra.append(URLQueryItem(name: "format", value: "mp3"))
        case .lossless:
            extra.append(URLQueryItem(name: "format", value: "raw"))
        }
        return (try? endpoint("stream", extra: extra))?.absoluteString
    }

    static func coverArtURL(id: String) -> String? {
        (try? endpoint("getCoverArt", extra: [
            URLQueryItem(name: "id", value: id),
            URLQueryItem(name: "size", value: "600")
        ]))?.absoluteString
    }
}

// MARK: - Jellyfin

enum JellyfinService {
    static var serverURL: String {
        get { UserDefaults.standard.string(forKey: "jellyfin.serverURL") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "jellyfin.serverURL") }
    }
    static var username: String {
        get { UserDefaults.standard.string(forKey: "jellyfin.username") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "jellyfin.username") }
    }
    static var userID: String {
        get { UserDefaults.standard.string(forKey: "jellyfin.userID") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "jellyfin.userID") }
    }
    static var isConfigured: Bool {
        !serverURL.isEmpty && !username.isEmpty
    }
    static var isLoggedIn: Bool {
        KeychainStore.load(CredentialKeys.jellyfinToken) != nil && !userID.isEmpty
    }

    private static var authHeader: String {
        "MediaBrowser Client=\"FoliaPlayer\", Device=\"iOS\", DeviceId=\"foliaplayer\", Version=\"1.2.0\""
    }

    private struct AuthResponse: Decodable {
        struct User: Decodable { var Id: String?; var Name: String? }
        var AccessToken: String?
        var User: User?
    }

    static func login() async throws {
        let base = PlatformHTTP.normalizedBaseURL(serverURL)
        guard !base.isEmpty, !username.isEmpty,
              let password = KeychainStore.load(CredentialKeys.jellyfinPassword) else {
            throw PlatformError.notConfigured("请先填写 Jellyfin 服务器地址、用户名和密码。")
        }
        guard let url = PlatformHTTP.makeURL(base: base, path: "/Users/AuthenticateByName") else {
            throw PlatformError.message("服务器地址无效，请检查后重试。")
        }
        let bodyObject: [String: String] = ["Username": username, "Pw": password]
        let body = try JSONSerialization.data(withJSONObject: bodyObject)
        let data = try await PlatformHTTP.postData(url, body: body, contentType: "application/json",
                                                   headers: ["X-Emby-Authorization": authHeader])
        let decoded: AuthResponse
        do {
            decoded = try JSONDecoder().decode(AuthResponse.self, from: data)
        } catch {
            throw PlatformError.message("Jellyfin 登录返回无法解析，请检查服务器版本。")
        }
        guard let token = decoded.AccessToken, let uid = decoded.User?.Id else {
            throw PlatformError.message("Jellyfin 登录失败，请检查用户名和密码。")
        }
        KeychainStore.save(token, for: CredentialKeys.jellyfinToken)
        userID = uid
    }

    private static func authorizedGET<T: Decodable>(_ type: T.Type, path: String,
                                                    query: [URLQueryItem] = []) async throws -> T {
        if !isLoggedIn { try await login() }
        let base = PlatformHTTP.normalizedBaseURL(serverURL)
        guard let token = KeychainStore.load(CredentialKeys.jellyfinToken),
              let url = PlatformHTTP.makeURL(base: base, path: path, query: query) else {
            throw PlatformError.notConfigured("Jellyfin 尚未登录。")
        }
        do {
            return try await PlatformHTTP.getJSON(type, url: url, headers: [
                "X-Emby-Authorization": authHeader,
                "X-Emby-Token": token
            ])
        } catch let error as PlatformError {
            if case .http(let code, _) = error, code == 401 {
                KeychainStore.delete(CredentialKeys.jellyfinToken)
                try await login()
                guard let newToken = KeychainStore.load(CredentialKeys.jellyfinToken) else { throw error }
                return try await PlatformHTTP.getJSON(type, url: url, headers: [
                    "X-Emby-Authorization": authHeader,
                    "X-Emby-Token": newToken
                ])
            }
            throw error
        }
    }

    private struct ItemsResponse: Decodable {
        struct Item: Decodable {
            var Id: String?
            var Name: String?
            var AlbumArtist: String?
            var Artists: [String]?
            var Album: String?
            var RunTimeTicks: Int64?
            var ChildCount: Int?
            var ImageTags: [String: String]?
        }
        var Items: [Item]?
        var TotalRecordCount: Int?
    }

    /// StartIndex/Limit 真分页拉全：每页 200 条，安全上限 200 页，
    /// 触顶时仍返回已拉到的部分；以 TotalRecordCount 或不足一页判断拉全。
    /// dedupe 为真时按 Id 去重（歌单/收藏）；歌单内同曲可重复，故歌单曲目不去重。
    private static func pagedItems(path: String, query: [URLQueryItem],
                                   dedupe: Bool) async throws -> [ItemsResponse.Item] {
        var result: [ItemsResponse.Item] = []
        var seenIDs = Set<String>()
        var startIndex = 0
        var pages = 0
        while pages < 200 {
            let response = try await authorizedGET(ItemsResponse.self, path: path, query: query + [
                URLQueryItem(name: "Limit", value: "200"),
                URLQueryItem(name: "StartIndex", value: String(startIndex))
            ])
            let items = response.Items ?? []
            if items.isEmpty { break }
            for item in items {
                if dedupe, let id = item.Id, !seenIDs.insert(id).inserted { continue }
                result.append(item)
            }
            startIndex += items.count
            pages += 1
            if items.count < 200 { break }
            if let total = response.TotalRecordCount, total > 0, startIndex >= total { break }
        }
        return result
    }

    static func playlists() async throws -> [PlatformPlaylistSummary] {
        if !isLoggedIn { try await login() }
        let items = try await pagedItems(path: "/Users/\(userID)/Items", query: [
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "IncludeItemTypes", value: "Playlist"),
            URLQueryItem(name: "Fields", value: "ChildCount")
        ], dedupe: true)
        return items.compactMap { item in
            guard let id = item.Id else { return nil }
            return PlatformPlaylistSummary(
                id: id,
                title: item.Name ?? "未命名歌单",
                subtitle: nil,
                artworkURL: artworkURL(itemID: id),
                trackCount: item.ChildCount
            )
        }
    }

    static func playlistTracks(id: String) async throws -> [Track] {
        if !isLoggedIn { try await login() }
        let items = try await pagedItems(path: "/Playlists/\(id)/Items", query: [
            URLQueryItem(name: "UserId", value: userID),
            URLQueryItem(name: "Fields", value: "AlbumArtist,Artists")
        ], dedupe: false)
        return items.compactMap(mapItem)
    }

    static func favoriteTracks() async throws -> [Track] {
        if !isLoggedIn { try await login() }
        // 原 Limit=500 硬截断改为 StartIndex 分页拉全（见 pagedItems）
        let items = try await pagedItems(path: "/Users/\(userID)/Items", query: [
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "IncludeItemTypes", value: "Audio"),
            URLQueryItem(name: "Filters", value: "IsFavorite"),
            URLQueryItem(name: "Fields", value: "AlbumArtist,Artists")
        ], dedupe: true)
        return items.compactMap(mapItem)
    }

    private static func mapItem(_ item: ItemsResponse.Item) -> Track? {
        guard let id = item.Id else { return nil }
        let artist = item.AlbumArtist ?? item.Artists?.first ?? "未知歌手"
        return Track(
            id: "jellyfin-\(id)",
            title: item.Name ?? "未知曲目",
            artist: artist,
            album: item.Album,
            artworkURL: artworkURL(itemID: id),
            duration: item.RunTimeTicks.map { Double($0) / 10_000_000.0 },
            source: "jellyfin",
            resolveKey: "jellyfin:\(id)"
        )
    }

    static func streamURL(itemID: String) -> String? {
        streamURL(itemID: itemID, quality: AppSettings.shared.currentQuality)
    }

    static func streamURL(itemID: String, quality: AudioQuality) -> String? {
        let base = PlatformHTTP.normalizedBaseURL(serverURL)
        guard let token = KeychainStore.load(CredentialKeys.jellyfinToken) else { return nil }
        switch quality {
        case .lossless:
            return PlatformHTTP.makeURL(base: base, path: "/Audio/\(itemID)/stream", query: [
                URLQueryItem(name: "static", value: "true"),
                URLQueryItem(name: "api_key", value: token)
            ])?.absoluteString
        case .standard, .high, .auto:
            let bitrate = quality == .standard ? "128000" : "320000"
            return PlatformHTTP.makeURL(base: base, path: "/Audio/\(itemID)/stream.mp3", query: [
                URLQueryItem(name: "MaxStreamingBitrate", value: bitrate),
                URLQueryItem(name: "api_key", value: token)
            ])?.absoluteString
        }
    }

    static func artworkURL(itemID: String) -> String? {
        let base = PlatformHTTP.normalizedBaseURL(serverURL)
        guard let token = KeychainStore.load(CredentialKeys.jellyfinToken) else { return nil }
        return PlatformHTTP.makeURL(base: base, path: "/Items/\(itemID)/Images/Primary", query: [
            URLQueryItem(name: "maxWidth", value: "600"),
            URLQueryItem(name: "api_key", value: token)
        ])?.absoluteString
    }
}

// MARK: - Deezer 公开搜索（30 秒试听）

enum DeezerService {
    private struct Response: Decodable {
        struct Item: Decodable {
            struct Artist: Decodable { var name: String? }
            struct Album: Decodable {
                var title: String?
                var cover_medium: String?
                var cover_big: String?
                var cover_xl: String?
            }
            var id: Int64?
            var title: String?
            var preview: String?
            var duration: Int?
            var artist: Artist?
            var album: Album?
            var link: String?
        }
        var data: [Item]?
    }

    static func search(_ query: String) async throws -> [Track] {
        var components = URLComponents(string: "https://api.deezer.com/search")!
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "limit", value: "40")
        ]
        guard let url = components.url else { throw PlatformError.message("搜索地址无效。") }
        let decoded = try await PlatformHTTP.getJSON(Response.self, url: url)
        return (decoded.data ?? []).compactMap { item in
            guard let preview = item.preview, !preview.isEmpty, let title = item.title else { return nil }
            return Track(
                id: "deezer-\(item.id.map { String($0) } ?? preview)",
                title: title,
                artist: item.artist?.name ?? "未知歌手",
                album: item.album?.title,
                artworkURL: item.album?.cover_xl ?? item.album?.cover_big ?? item.album?.cover_medium,
                streamURL: preview,
                duration: item.duration.map { Double($0) },
                source: "deezer",
                externalURL: item.link,
                // Deezer 只有 30 秒试听片段，标记后不做同步高亮
                isPreview: true
            )
        }
    }
}

// MARK: - 跨平台匹配播放

enum CrossMatchService {
    /// 为没有直链的曲目找可播放版本：优先全曲源（Audius），
    /// Apple 30 秒试听只作兜底——试听片段从中段截取，歌词无法对齐。
    /// 候选按标题/歌手相似度 + 时长差打分，live/remix/cover 等
    /// 版本词（原曲标题不含时）扣分；低分也返回最佳候选，不让用户没歌听。
    /// 保留原曲目标题 / 歌手 / 封面，只替换播放地址并透传 isPreview。
    static func match(_ track: Track) async -> Track? {
        let query = "\(track.title) \(track.artist)".trimmingCharacters(in: .whitespaces)
        var audiusBest = bestCandidate(
            from: (try? await APIService.searchAudius(query)) ?? [], for: track)
        var appleBest = bestCandidate(
            from: (try? await APIService.searchApple(query)) ?? [], for: track)

        if audiusBest == nil && appleBest == nil {
            // 只用歌名再试一次（歌手名带括号/译名时常匹配不到）
            audiusBest = bestCandidate(
                from: (try? await APIService.searchAudius(track.title)) ?? [], for: track)
            appleBest = bestCandidate(
                from: (try? await APIService.searchApple(track.title)) ?? [], for: track)
        }

        if let audius = audiusBest {
            // Audius 匹配像样就用全曲；实在太差且 Apple 明显更准时才用试听
            if audius.score >= 35 {
                return merged(original: track, matched: audius.track)
            }
            if let apple = appleBest, apple.score > audius.score + 25, apple.score >= 20 {
                return merged(original: track, matched: apple.track)
            }
            // 分数太低说明多半是无关歌曲，宁可报错也不播错歌
            if audius.score >= 20 {
                return merged(original: track, matched: audius.track)
            }
            return nil
        }
        if let apple = appleBest, apple.score >= 20 {
            return merged(original: track, matched: apple.track)
        }
        return nil
    }

    private static func bestCandidate(from candidates: [Track],
                                      for track: Track) -> (track: Track, score: Double)? {
        candidates
            .map { (track: $0, score: score(candidate: $0, for: track)) }
            .max(by: { $0.score < $1.score })
    }

    /// 匹配评分（满分约 100）：标题 50 + 歌手 30 + 时长 20 - 版本词惩罚。
    private static func score(candidate: Track, for track: Track) -> Double {
        var total = similarity(candidate.title, track.title) * 50
        total += similarity(candidate.artist, track.artist) * 30
        if let candidateDuration = candidate.duration,
           let originalDuration = track.duration,
           candidateDuration > 0, originalDuration > 0 {
            let diff = abs(candidateDuration - originalDuration)
            if diff <= 2 {
                total += 20
            } else if diff <= 5 {
                total += 12
            } else if diff <= 10 {
                total += 5
            } else if diff > 30 {
                total -= 20
            }
        }
        // 版本词惩罚：候选带 live/remix/cover 等而原曲不带，多半是别的版本
        let versionWords = ["live", "remix", "cover", "instrumental",
                            "karaoke", "伴奏", "现场", "翻唱", "sped up", "slowed"]
        let candidateTitle = candidate.title.lowercased()
        let originalTitle = track.title.lowercased()
        for word in versionWords
        where containsVersionWord(candidateTitle, word)
            && !containsVersionWord(originalTitle, word) {
            total -= 25
        }
        return total
    }

    /// 版本词按词边界匹配（避免 live 命中 Alive、cover 命中 Discover）；
    /// 中文版本词无词边界概念，直接子串匹配。
    private static func containsVersionWord(_ title: String, _ word: String) -> Bool {
        let isASCII = word.unicodeScalars.allSatisfy { $0.isASCII }
        if !isASCII || word.contains(" ") {
            return title.contains(word)
        }
        let pattern = "(?<![a-z])" + word + "(?![a-z])"
        return title.range(of: pattern, options: .regularExpression) != nil
    }

    /// 文本相似度 0~1：归一化后相等为 1，包含为 0.85，
    /// 其余用字符二元组 Dice 系数（对中英文都可用，无需分词）。
    private static func similarity(_ lhs: String, _ rhs: String) -> Double {
        let a = normalize(lhs)
        let b = normalize(rhs)
        if a.isEmpty || b.isEmpty { return 0 }
        if a == b { return 1 }
        if a.contains(b) || b.contains(a) { return 0.85 }
        let aGrams = bigrams(a)
        let bGrams = bigrams(b)
        if aGrams.isEmpty || bGrams.isEmpty { return 0 }
        let common = aGrams.intersection(bGrams).count
        return 2.0 * Double(common) / Double(aGrams.count + bGrams.count)
    }

    private static func normalize(_ text: String) -> String {
        let lowered = text.lowercased()
        let scalars = lowered.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0)
        }
        return String(String.UnicodeScalarView(scalars))
    }

    private static func bigrams(_ text: String) -> Set<String> {
        let chars = Array(text)
        guard chars.count > 1 else { return [text] }
        var result: Set<String> = []
        for index in 0..<(chars.count - 1) {
            result.insert(String(chars[index...(index + 1)]))
        }
        return result
    }

    private static func merged(original: Track, matched: Track) -> Track {
        var result = original
        result.streamURL = matched.streamURL
        if result.artworkURL == nil { result.artworkURL = matched.artworkURL }
        if result.album == nil { result.album = matched.album }
        // 透传试听标记：匹配到 Apple 试听时关闭歌词同步高亮
        result.isPreview = matched.isPreview
        // 已换成直链，清掉平台解析键，避免 startCurrent 再次走平台解析死循环
        result.resolveKey = nil
        return result
    }
}
