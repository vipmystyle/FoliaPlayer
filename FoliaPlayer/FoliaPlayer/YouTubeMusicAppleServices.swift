import Foundation
import CryptoKit

// MARK: - YouTube Music / Apple Music 网页登录服务
//
// 背景：YouTube Music 与 Apple Music 都没有给第三方的扫码登录
// （YouTube 设备码 token 自 2025-08 起被 InnerTube 拒绝）。
// 因此走网页登录：协调者用 WKWebView 打开官方网页让用户自己登录，
// 登录后把 WKWebView 的 Cookie 交给本文件的 handleLoginCookies，
// 本服务只提取必要的 Cookie 存入本机钥匙串（Keychain），
// 之后只与 youtube.com / apple.com 官方域名直接通信，无第三方中转，
// 不收集任何手机个人信息。退出登录即删除钥匙串中的凭据。
//
// 注意：本文件不解 signatureCipher、不绕 PO token、不破解任何权益限制；
// 拿不到明文直链时返回 nil，交给上层跨平台匹配兜底。

// MARK: - YouTube Music（InnerTube WEB_REMIX）

enum YouTubeMusicService {
    static var loginURLString = "https://music.youtube.com/"

    private static let cookiesKey = "ytm.cookies"
    private static let origin = "https://music.youtube.com"
    private static let desktopUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 " +
        "(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"

    /// 不带共享 Cookie 罐的会话：Cookie 只通过手动设置的请求头
    /// 发往 music.youtube.com，不会串到其他域名，也不会被系统罐子改写。
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 20
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    static var isLoggedIn: Bool {
        guard let cookies = KeychainStore.load(cookiesKey) else { return false }
        return !cookies.isEmpty
    }

    static func logout() {
        KeychainStore.delete(cookiesKey)
        PlatformAccount.logout(.youtubeMusic)
    }

    // MARK: 登录（WKWebView Cookie 交接）

    /// 协调者的 WKWebView 登录完成后调用：传入网页的全部 Cookie，
    /// 本服务只保留 youtube.com / google.com 域的，校验登录态后存钥匙串。
    /// 返回 true 表示登录成功。
    static func handleLoginCookies(_ cookies: [HTTPCookie]) async -> Bool {
        let picked = pickCookies(cookies, allowedDomains: ["youtube.com", "google.com"])
        // SAPISID 是 Google 登录态的核心 Cookie，没有它说明还没登录成功
        guard picked["SAPISID"] != nil || picked["__Secure-3PAPISID"] != nil else {
            return false
        }
        let cookieString = picked
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.value)" }
            .joined(separator: "; ")
        // 先校验再落盘，避免校验失败时留下「假登录」状态
        guard await validateLogin(cookieString: cookieString) else {
            return false
        }
        KeychainStore.save(cookieString, for: cookiesKey)
        PlatformAccount.markLoggedIn(.youtubeMusic, nickname: nil)
        return true
    }

    /// 校验登录态：优先 account_menu（能读到账号名说明已登录），
    /// 兜底 browse「喜欢的播放列表」页（200、无 error、无登录提示）。
    private static func validateLogin(cookieString: String) async -> Bool {
        if let (status, json) = try? await postInnerTube(
            endpoint: "account/account_menu",
            body: ["context": webRemixContext()],
            cookieString: cookieString,
            client: .webRemix),
           status == 200, let json = json,
           accountName(in: json) != nil {
            return true
        }
        if let (status, json) = try? await postInnerTube(
            endpoint: "browse",
            body: ["context": webRemixContext(), "browseId": "FEmusic_liked_playlists"],
            cookieString: cookieString,
            client: .webRemix),
           status == 200, let json = json,
           json["error"] == nil,
           json["contents"] != nil,
           !containsSignInMarker(json) {
            return true
        }
        return false
    }

    private static func accountName(in json: JSONDict) -> String? {
        var name: String?
        var budget = 100_000
        walk(json, budget: &budget) { dict in
            if name != nil { return false }
            if let header = JSONHelper.dict(dict["activeAccountHeaderRenderer"]),
               let text = runsText(header["accountName"]),
               !text.isEmpty,
               !text.lowercased().contains("sign in") {
                name = text
                return false
            }
            return true
        }
        return name
    }

    private static func containsSignInMarker(_ json: JSONDict) -> Bool {
        var found = false
        var budget = 100_000
        walk(json, budget: &budget) { dict in
            if found { return false }
            for key in dict.keys where key.lowercased().contains("signin") {
                found = true
                return false
            }
            return true
        }
        return found
    }

    // MARK: 个人歌单 / 收藏

    static func myPlaylists() async throws -> [PlatformPlaylistSummary] {
        _ = try requireCookies()
        var summaries: [PlatformPlaylistSummary] = []
        var seenIDs = Set<String>()
        try await browsePages(browseId: "FEmusic_liked_playlists") { page in
            for summary in parsePlaylistSummaries(in: page) {
                if seenIDs.insert(summary.id).inserted {
                    summaries.append(summary)
                }
            }
        }
        // 「喜欢的歌曲」合成条目置顶（browseId VLLM，见 playlistTracks）
        let liked = PlatformPlaylistSummary(
            id: "ytm-liked",
            title: "喜欢的歌曲",
            subtitle: "YouTube Music 收藏",
            artworkURL: nil,
            trackCount: nil
        )
        return [liked] + summaries
    }

    static func playlistTracks(summaryID: String) async throws -> [Track] {
        _ = try requireCookies()
        let browseId: String
        if summaryID == "ytm-liked" {
            browseId = "VLLM"
        } else {
            var raw = summaryID
            if raw.hasPrefix("ytm-") { raw = String(raw.dropFirst(4)) }
            guard !raw.isEmpty else {
                throw PlatformError.message("歌单标识无效，请刷新歌单列表后重试。")
            }
            browseId = "VL" + raw
        }
        var tracks: [Track] = []
        try await browsePages(browseId: browseId) { page in
            tracks.append(contentsOf: parseTracks(in: page))
        }
        return tracks
    }

    // MARK: 搜索

    static func search(_ query: String) async throws -> [Track] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        // 未登录也能搜公开内容；已登录则带上 Cookie 以获得个人化结果
        let json = try await innerTube(
            endpoint: "search",
            body: ["context": webRemixContext(), "query": trimmed],
            cookieString: KeychainStore.load(cookiesKey),
            client: .webRemix)
        var tracks: [Track] = []
        var seenIDs = Set<String>()
        for track in parseTracks(in: json) {
            if seenIDs.insert(track.id).inserted {
                tracks.append(track)
            }
            if tracks.count >= 30 { break }
        }
        return tracks
    }

    // MARK: 播放取链（只取明文直链，不解 cipher、不绕 PO token）

    /// 按音质档位取音频直链。拿不到明文 url（只有 signatureCipher 等）返回 nil，
    /// 上层应走跨平台匹配兜底。返回 (播放地址, 音质标注)。
    static func playbackURL(videoID: String, quality: AudioQuality) async throws -> (URL, String)? {
        let cookieString = KeychainStore.load(cookiesKey)
        var lastNetworkError: Error?
        var sawResponse = false
        // 依次尝试能给明文直链的客户端；版本号为公开已知值，可能随平台调整失效
        for client in [InnerTubeClient.androidVR, InnerTubeClient.tvEmbedded] {
            var body: JSONDict = [
                "context": client.context(),
                "videoId": videoID,
                "contentCheckOk": true,
                "racyCheckOk": true
            ]
            if client == .tvEmbedded {
                // 嵌入播放器客户端需要声明嵌入来源
                var context = client.context()
                context["thirdParty"] = ["embedUrl": "https://www.youtube.com/"]
                body["context"] = context
            }
            do {
                let (status, json) = try await postInnerTube(
                    endpoint: "player",
                    body: body,
                    cookieString: cookieString,
                    client: client)
                guard status == 200, let json = json else { continue }
                sawResponse = true
                if let picked = pickAudioFormat(in: json, quality: quality) {
                    return picked
                }
            } catch {
                lastNetworkError = error
            }
        }
        if !sawResponse, let error = lastNetworkError {
            throw error
        }
        return nil
    }

    private static func pickAudioFormat(in json: JSONDict, quality: AudioQuality) -> (URL, String)? {
        // 播放状态不是 OK（需登录 / 地区限制 / 版权限制等）直接放弃，不做任何绕过
        if let status = JSONHelper.dict(json["playabilityStatus"]),
           let state = JSONHelper.string(status["status"]),
           state != "OK" {
            return nil
        }
        let streaming = JSONHelper.dict(json["streamingData"]) ?? [:]
        var mp4: [(bitrate: Int, url: URL)] = []
        var webm: [(bitrate: Int, url: URL)] = []
        for format in JSONHelper.dictArray(streaming["adaptiveFormats"]) {
            guard let mime = JSONHelper.string(format["mimeType"]),
                  mime.hasPrefix("audio/"),
                  // 只接受明文 url；只有 signatureCipher 的格式直接跳过（不解密）
                  let rawURL = JSONHelper.string(format["url"]),
                  let url = URL(string: rawURL) else { continue }
            let bitrate = JSONHelper.int(format["bitrate"])
                ?? JSONHelper.int(format["averageBitrate"]) ?? 0
            if mime.hasPrefix("audio/mp4") {
                mp4.append((bitrate, url))
            } else if mime.hasPrefix("audio/webm") {
                webm.append((bitrate, url))
            }
        }
        // AVPlayer 对 WebM/Opus 支持很差，优先 AAC(mp4)，没有才用 webm
        let pool = mp4.isEmpty ? webm : mp4
        guard !pool.isEmpty else { return nil }

        let cap: Int
        switch quality {
        case .standard: cap = 128_000
        case .high, .auto: cap = 256_000
        case .lossless: cap = Int.max
        }
        let underCap = pool.filter { $0.bitrate <= cap }
        let chosen: (bitrate: Int, url: URL)
        if let best = underCap.max(by: { $0.bitrate < $1.bitrate }) {
            chosen = best
        } else if let lowest = pool.min(by: { $0.bitrate < $1.bitrate }) {
            // 全部超过档位上限时取最低码率，尽量贴近所选档位
            chosen = lowest
        } else {
            return nil
        }
        let kbps = max(1, Int((Double(chosen.bitrate) / 1000.0).rounded()))
        let label: String
        switch quality {
        case .standard:
            label = "标准 \(kbps)k"
        case .high, .auto, .lossless:
            // YouTube Music 最高约 256k，没有真无损；无损档也如实标注高品质
            label = "高品质 \(kbps)k"
        }
        return (chosen.url, label)
    }

    // MARK: - InnerTube 请求

    private enum InnerTubeClient: Equatable {
        case webRemix
        case androidVR
        case tvEmbedded

        /// X-YouTube-Client-Name 头的数字编号（公开已知值，可能失效）
        var headerName: String {
            switch self {
            case .webRemix: return "67"
            case .androidVR: return "28"
            case .tvEmbedded: return "85"
            }
        }

        var version: String {
            switch self {
            case .webRemix: return YouTubeMusicService.webRemixVersion()
            case .androidVR: return "1.60.19"
            case .tvEmbedded: return "2.0"
            }
        }

        var userAgent: String {
            switch self {
            case .webRemix:
                return YouTubeMusicService.desktopUserAgent
            case .androidVR:
                return "com.google.android.apps.youtube.vr.oculus/1.60.19 " +
                    "(Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip"
            case .tvEmbedded:
                return "Mozilla/5.0 (SMART-TV; Linux; Tizen 6.0) AppleWebKit/537.36 " +
                    "(KHTML, like Gecko) SamsungBrowser/4.0 Chrome/76.0.3809.146 TV Safari/537.36"
            }
        }

        func context() -> JSONDict {
            switch self {
            case .webRemix:
                return YouTubeMusicService.webRemixContext()
            case .androidVR:
                return ["client": [
                    "clientName": "ANDROID_VR",
                    "clientVersion": version,
                    "deviceMake": "Oculus",
                    "deviceModel": "Quest 3",
                    "osName": "Android",
                    "osVersion": "12",
                    "androidSdkVersion": 32,
                    "hl": "en"
                ]]
            case .tvEmbedded:
                return ["client": [
                    "clientName": "TVHTML5_SIMPLY_EMBEDDED_PLAYER",
                    "clientVersion": version,
                    "hl": "en"
                ]]
            }
        }
    }

    /// WEB_REMIX 的 clientVersion 形如 1.YYYYMMDD.01.00，按当前日期动态生成，
    /// 避免写死旧版本被平台拒绝。
    private static func webRemixVersion() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd"
        return "1.\(formatter.string(from: Date())).01.00"
    }

    private static func webRemixContext() -> JSONDict {
        ["client": [
            "clientName": "WEB_REMIX",
            "clientVersion": webRemixVersion(),
            "hl": "zh-CN"
        ]]
    }

    private static func requireCookies() throws -> String {
        guard let cookies = KeychainStore.load(cookiesKey), !cookies.isEmpty else {
            throw PlatformError.notConfigured("请先登录 YouTube Music，再查看你的歌单。")
        }
        return cookies
    }

    /// 发 InnerTube 请求并做统一错误处理（中文提示）。
    private static func innerTube(endpoint: String, body: JSONDict,
                                  cookieString: String?,
                                  client: InnerTubeClient) async throws -> JSONDict {
        let (status, json) = try await postInnerTube(
            endpoint: endpoint, body: body, cookieString: cookieString, client: client)
        if status == 401 || status == 403 {
            throw PlatformError.message("YouTube Music 登录已过期，请重新登录。")
        }
        guard status == 200, let json = json else {
            throw PlatformError.http(status, "YouTube Music 请求失败，请稍后重试。")
        }
        if let error = JSONHelper.dict(json["error"]) {
            let code = JSONHelper.int(error["code"]) ?? status
            if code == 401 || code == 403 {
                throw PlatformError.message("YouTube Music 登录已过期，请重新登录。")
            }
            let message = JSONHelper.string(error["message"]) ?? "YouTube Music 请求失败，请稍后重试。"
            throw PlatformError.message(message)
        }
        return json
    }

    /// 原始请求：只抛网络错误，HTTP 状态与 JSON 交给调用方判断（校验登录态用）。
    /// Cookie 只发往 music.youtube.com。
    private static func postInnerTube(endpoint: String, body: JSONDict,
                                      cookieString: String?,
                                      client: InnerTubeClient) async throws -> (Int, JSONDict?) {
        guard let url = URL(string: "\(origin)/youtubei/v1/\(endpoint)?prettyPrint=false") else {
            throw PlatformError.message("YouTube Music 请求地址无效。")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = JSONHelper.encode(body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue(origin + "/", forHTTPHeaderField: "Referer")
        request.setValue("0", forHTTPHeaderField: "X-Goog-AuthUser")
        request.setValue(client.headerName, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(client.version, forHTTPHeaderField: "X-YouTube-Client-Version")
        request.setValue(client.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        if let cookieString = cookieString, !cookieString.isEmpty {
            request.setValue(cookieString, forHTTPHeaderField: "Cookie")
            if let authorization = sapisidHashAuthorization(cookieString: cookieString) {
                request.setValue(authorization, forHTTPHeaderField: "Authorization")
            }
        }
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            return (status, JSONHelper.parse(data))
        } catch let error as PlatformError {
            throw error
        } catch {
            throw PlatformError.message("网络连接失败，请检查网络后重试。")
        }
    }

    /// Authorization: SAPISIDHASH <ts>_<SHA1(ts + " " + SAPISID + " " + origin)>
    /// SAPISID 优先取 __Secure-3PAPISID。
    private static func sapisidHashAuthorization(cookieString: String) -> String? {
        var values: [String: String] = [:]
        for pair in cookieString.split(separator: ";") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let name = parts[0].trimmingCharacters(in: .whitespaces)
            values[name] = String(parts[1])
        }
        guard let sapisid = values["__Secure-3PAPISID"] ?? values["SAPISID"],
              !sapisid.isEmpty else { return nil }
        let timestamp = Int(Date().timeIntervalSince1970)
        let digest = Insecure.SHA1.hash(data: Data("\(timestamp) \(sapisid) \(origin)".utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "SAPISIDHASH \(timestamp)_\(hex)"
    }

    /// browse 分页：第一页用 browseId，后续用 continuation token 拉全。
    /// 页数上限 100，token 去重防死循环。
    private static func browsePages(browseId: String,
                                    process: (JSONDict) -> Void) async throws {
        let cookieString = try requireCookies()
        var continuation: String?
        var seenTokens = Set<String>()
        var pages = 0
        while pages < 100 {
            var body: JSONDict = ["context": webRemixContext()]
            if let token = continuation {
                body["continuation"] = token
            } else {
                body["browseId"] = browseId
            }
            let json = try await innerTube(
                endpoint: "browse", body: body,
                cookieString: cookieString, client: .webRemix)
            process(json)
            pages += 1
            guard let next = continuationToken(in: json),
                  seenTokens.insert(next).inserted else {
                break
            }
            continuation = next
        }
    }

    /// 从响应里找下一页 continuation token，兼容三种结构：
    /// nextContinuationData.continuation、
    /// continuationItemRenderer / continuationItemViewModel 里的 continuationCommand.token。
    private static func continuationToken(in json: JSONDict) -> String? {
        var candidates: [(priority: Int, token: String)] = []
        var budget = 200_000
        walk(json, budget: &budget) { dict in
            if let next = JSONHelper.dict(dict["nextContinuationData"]),
               let token = JSONHelper.string(next["continuation"]) {
                candidates.append((0, token))
            }
            if let renderer = dict["continuationItemRenderer"],
               let token = continuationCommandToken(in: renderer) {
                candidates.append((1, token))
            }
            if let viewModel = dict["continuationItemViewModel"],
               let token = continuationCommandToken(in: viewModel) {
                candidates.append((2, token))
            }
            if let command = JSONHelper.dict(dict["continuationCommand"]),
               let token = JSONHelper.string(command["token"]) {
                candidates.append((3, token))
            }
            return true
        }
        guard !candidates.isEmpty else { return nil }
        // 优先级高者优先；同级取最长的（主列表的 token 通常最长）
        let sorted = candidates.sorted {
            if $0.priority != $1.priority { return $0.priority < $1.priority }
            return $0.token.count > $1.token.count
        }
        return sorted.first?.token
    }

    private static func continuationCommandToken(in value: Any) -> String? {
        var token: String?
        var budget = 10_000
        walk(value, budget: &budget) { dict in
            if token != nil { return false }
            if let command = JSONHelper.dict(dict["continuationCommand"]),
               let found = JSONHelper.string(command["token"]) {
                token = found
                return false
            }
            return true
        }
        return token
    }

    // MARK: - 响应解析（递归遍历，宽容取值）

    private static func parsePlaylistSummaries(in json: JSONDict) -> [PlatformPlaylistSummary] {
        var summaries: [PlatformPlaylistSummary] = []
        var budget = 200_000
        walk(json, budget: &budget) { dict in
            if let renderer = JSONHelper.dict(dict["musicTwoRowItemRenderer"]),
               let summary = parsePlaylistRenderer(renderer, isTwoRow: true) {
                summaries.append(summary)
                return false // 已消费，不再深入，避免嵌套重复
            }
            if let renderer = JSONHelper.dict(dict["musicResponsiveListItemRenderer"]),
               let summary = parsePlaylistRenderer(renderer, isTwoRow: false) {
                summaries.append(summary)
                return false
            }
            return true
        }
        return summaries
    }

    private static func parsePlaylistRenderer(_ renderer: JSONDict,
                                              isTwoRow: Bool) -> PlatformPlaylistSummary? {
        guard let browseId = playlistBrowseId(in: renderer) else { return nil }
        var raw = browseId
        if raw.hasPrefix("VL") { raw = String(raw.dropFirst(2)) }
        // LM 已用合成条目「喜欢的歌曲」表示；SE 是播客「稍后收听」；RD 是电台混音
        guard !raw.isEmpty, raw != "LM", raw != "SE", !raw.hasPrefix("RD") else { return nil }

        let title: String?
        let subtitle: String?
        if isTwoRow {
            title = runsText(renderer["title"])
            subtitle = runsText(renderer["subtitle"])
        } else {
            title = flexColumnText(renderer, index: 0)?.text
            subtitle = flexColumnText(renderer, index: 1)?.text
        }
        guard let title = title, !title.isEmpty else { return nil }

        var trackCount: Int?
        if let subtitle = subtitle,
           let digits = JSONHelper.regexCapture("([0-9]+)\\s*(?:首|songs|tracks)", in: subtitle) {
            trackCount = Int(digits)
        }
        return PlatformPlaylistSummary(
            id: "ytm-\(raw)",
            title: title,
            subtitle: (subtitle?.isEmpty == false) ? subtitle : nil,
            artworkURL: thumbnailURL(in: renderer),
            trackCount: trackCount
        )
    }

    /// 歌单 browseId：优先 navigationEndpoint，兜底递归找 VL/PL/OLAK 开头的 browseEndpoint。
    private static func playlistBrowseId(in renderer: JSONDict) -> String? {
        func acceptable(_ browseId: String?) -> String? {
            guard let browseId = browseId else { return nil }
            if browseId.hasPrefix("VL") || browseId.hasPrefix("PL") || browseId.hasPrefix("OLAK") {
                return browseId
            }
            return nil
        }
        let navigation = JSONHelper.dict(renderer["navigationEndpoint"])
        let browse = JSONHelper.dict(navigation?["browseEndpoint"])
        if let found = acceptable(JSONHelper.string(browse?["browseId"])) {
            return found
        }
        var result: String?
        var budget = 20_000
        walk(renderer, budget: &budget) { dict in
            if result != nil { return false }
            if let endpoint = JSONHelper.dict(dict["browseEndpoint"]),
               let found = acceptable(JSONHelper.string(endpoint["browseId"])) {
                result = found
                return false
            }
            return true
        }
        return result
    }

    private static func parseTracks(in json: JSONDict) -> [Track] {
        var tracks: [Track] = []
        var budget = 300_000
        walk(json, budget: &budget) { dict in
            if let renderer = JSONHelper.dict(dict["musicResponsiveListItemRenderer"]) {
                if let track = parseTrackRenderer(renderer) {
                    tracks.append(track)
                }
                return false // 已消费，不再深入；同一首歌在歌单里出现多次仍会各自保留
            }
            return true
        }
        return tracks
    }

    private static func parseTrackRenderer(_ renderer: JSONDict) -> Track? {
        guard let videoID = trackVideoId(in: renderer), !videoID.isEmpty else { return nil }
        guard let title = flexColumnText(renderer, index: 0)?.text, !title.isEmpty else {
            return nil
        }

        // 第二列 runs：歌手（UC 开头频道）/ 专辑（MPREb、OLAK）/ 类型 / 时长混在一起
        var artists: [String] = []
        var album: String?
        var duration: Double?
        if let second = flexColumnText(renderer, index: 1) {
            for run in second.runs {
                let text = JSONHelper.string(run["text"]) ?? ""
                let endpoint = JSONHelper.dict(run["navigationEndpoint"])
                let browse = JSONHelper.dict(endpoint?["browseEndpoint"])
                let browseId = JSONHelper.string(browse?["browseId"]) ?? ""
                if browseId.hasPrefix("UC"), !text.isEmpty {
                    artists.append(text)
                } else if browseId.hasPrefix("MPREb") || browseId.hasPrefix("OLAK") {
                    if album == nil, !text.isEmpty { album = text }
                }
            }
            if artists.isEmpty {
                // 没有频道链接时按 " • " 切分，滤掉类型词、年份、时长后取第一段
                let typeWords: Set<String> = ["歌曲", "视频", "专辑", "单曲", "Song", "Video",
                                              "Album", "Single", "EP", "播放列表", "Playlist"]
                let segments = second.text
                    .components(separatedBy: "•")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty && !typeWords.contains($0) }
                for segment in segments {
                    if duration == nil, let seconds = parseDurationText(segment) {
                        duration = seconds
                    } else if artists.isEmpty, Int(segment) == nil {
                        artists.append(segment)
                    } else if album == nil, Int(segment) == nil {
                        album = segment
                    }
                }
            } else {
                // 有歌手链接时，时长可能仍在第二列末尾
                let segments = second.text.components(separatedBy: "•")
                if let last = segments.last {
                    duration = parseDurationText(last.trimmingCharacters(in: .whitespaces))
                }
            }
        }
        if duration == nil {
            duration = fixedColumnDuration(renderer)
        }

        return Track(
            id: "youtube-\(videoID)",
            title: title,
            artist: artists.isEmpty ? "未知歌手" : artists.joined(separator: " / "),
            album: album,
            artworkURL: thumbnailURL(in: renderer),
            duration: duration,
            source: "youtube",
            externalURL: "https://music.youtube.com/watch?v=\(videoID)",
            resolveKey: "youtube:\(videoID)"
        )
    }

    /// videoId：优先 playlistItemData，其次 navigationEndpoint / 播放按钮，兜底递归找 watchEndpoint。
    private static func trackVideoId(in renderer: JSONDict) -> String? {
        let itemData = JSONHelper.dict(renderer["playlistItemData"])
        if let videoID = JSONHelper.string(itemData?["videoId"]) {
            return videoID
        }
        let navigation = JSONHelper.dict(renderer["navigationEndpoint"])
        let watch = JSONHelper.dict(navigation?["watchEndpoint"])
        if let videoID = JSONHelper.string(watch?["videoId"]) {
            return videoID
        }
        var result: String?
        var budget = 20_000
        walk(renderer, budget: &budget) { dict in
            if result != nil { return false }
            if let endpoint = JSONHelper.dict(dict["watchEndpoint"]),
               let videoID = JSONHelper.string(endpoint["videoId"]) {
                result = videoID
                return false
            }
            return true
        }
        return result
    }

    // MARK: 通用 JSON 辅助

    /// 递归遍历 [String: Any] / [Any]。visit 返回 false 表示剪枝（不再深入该节点）。
    /// depth 上限 64、节点预算 budget 防病态大响应拖死解析；保持数组顺序（曲目顺序）。
    private static func walk(_ value: Any, depth: Int = 0, budget: inout Int,
                             visit: (JSONDict) -> Bool) {
        if budget <= 0 || depth > 64 { return }
        budget -= 1
        if let dict = value as? JSONDict {
            if !visit(dict) { return }
            for child in dict.values {
                walk(child, depth: depth + 1, budget: &budget, visit: visit)
                if budget <= 0 { return }
            }
        } else if let array = value as? [Any] {
            for child in array {
                walk(child, depth: depth + 1, budget: &budget, visit: visit)
                if budget <= 0 { return }
            }
        }
    }

    /// {runs:[{text:...}]} 或纯字符串 → 拼接文本。
    private static func runsText(_ value: Any?) -> String? {
        if let text = value as? String { return text.isEmpty ? nil : text }
        guard let dict = JSONHelper.dict(value) else { return nil }
        if let simple = JSONHelper.string(dict["simpleText"]) { return simple }
        let runs = JSONHelper.dictArray(dict["runs"])
        guard !runs.isEmpty else { return nil }
        let joined = runs.compactMap { JSONHelper.string($0["text"]) }.joined()
        return joined.isEmpty ? nil : joined
    }

    /// musicResponsiveListItemRenderer 的第 index 列文本与 runs。
    private static func flexColumnText(_ renderer: JSONDict, index: Int)
        -> (text: String, runs: [JSONDict])? {
        let columns = JSONHelper.array(renderer["flexColumns"])
        guard columns.indices.contains(index),
              let column = JSONHelper.dict(columns[index]),
              let flex = JSONHelper.dict(column["musicResponsiveListItemFlexColumnRenderer"]),
              let text = runsText(flex["text"]) else { return nil }
        let textDict = JSONHelper.dict(flex["text"]) ?? [:]
        return (text, JSONHelper.dictArray(textDict["runs"]))
    }

    /// fixedColumns 第一列通常是时长文本（3:45）。
    private static func fixedColumnDuration(_ renderer: JSONDict) -> Double? {
        let columns = JSONHelper.array(renderer["fixedColumns"])
        guard let first = columns.first,
              let column = JSONHelper.dict(first),
              let fixed = JSONHelper.dict(column["musicResponsiveListItemFixedColumnRenderer"]),
              let text = runsText(fixed["text"]) else { return nil }
        return parseDurationText(text.trimmingCharacters(in: .whitespaces))
    }

    private static func parseDurationText(_ text: String) -> Double? {
        let parts = text.split(separator: ":")
        guard parts.count == 2 || parts.count == 3 else { return nil }
        var seconds = 0
        for part in parts {
            guard let value = Int(part), value >= 0 else { return nil }
            seconds = seconds * 60 + value
        }
        return seconds > 0 ? Double(seconds) : nil
    }

    /// 封面：优先 thumbnail.musicThumbnailRenderer，兜底递归找 thumbnails 数组取最大图，
    /// 并把 Google 图床的 =w120-h120 尺寸参数放大到 544。
    private static func thumbnailURL(in renderer: JSONDict) -> String? {
        func largest(_ thumbnails: [JSONDict]) -> String? {
            var best: (width: Int, url: String)?
            for thumb in thumbnails {
                guard let url = JSONHelper.string(thumb["url"]) else { continue }
                let width = JSONHelper.int(thumb["width"]) ?? 0
                if best == nil || width >= (best?.width ?? 0) {
                    best = (width, url)
                }
            }
            return best?.url
        }
        let thumbnail = JSONHelper.dict(renderer["thumbnail"])
        let musicThumb = JSONHelper.dict(thumbnail?["musicThumbnailRenderer"])
        let inner = JSONHelper.dict(musicThumb?["thumbnail"])
        if let url = largest(JSONHelper.dictArray(inner?["thumbnails"])) {
            return upgradedArtworkURL(url)
        }
        var result: String?
        var budget = 20_000
        walk(renderer, budget: &budget) { dict in
            if result != nil { return false }
            let thumbs = JSONHelper.dictArray(dict["thumbnails"])
            if !thumbs.isEmpty, let url = largest(thumbs) {
                result = url
                return false
            }
            return true
        }
        return result.map(upgradedArtworkURL)
    }

    private static func upgradedArtworkURL(_ url: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "=w[0-9]+-h[0-9]+") else {
            return url
        }
        let range = NSRange(url.startIndex..., in: url)
        return regex.stringByReplacingMatches(
            in: url, range: range, withTemplate: "=w544-h544")
    }

    /// 从 WKWebView 的 Cookie 里挑指定域名下的，按名去重（更具体的域名优先）。
    private static func pickCookies(_ cookies: [HTTPCookie],
                                    allowedDomains: [String]) -> [String: String] {
        var picked: [String: (score: Int, value: String)] = [:]
        for cookie in cookies where !cookie.value.isEmpty {
            var domain = cookie.domain.lowercased()
            if domain.hasPrefix(".") { domain = String(domain.dropFirst()) }
            let allowed = allowedDomains.contains {
                domain == $0 || domain.hasSuffix("." + $0)
            }
            guard allowed else { continue }
            // music.youtube.com / music.apple.com 等子域更具体，优先保留
            let score = domain.count
            if let existing = picked[cookie.name], existing.score >= score {
                continue
            }
            picked[cookie.name] = (score, cookie.value)
        }
        var result: [String: String] = [:]
        for (name, item) in picked { result[name] = item.value }
        return result
    }
}

// MARK: - Apple Music（网页登录 + amp-api 个人库）
//
// Apple Music 没有扫码登录。WKWebView 登录 music.apple.com 后提取
// media-user-token Cookie；个人库接口 amp-api 还需要网页版的
// developer token（MusicKit 令牌，嵌在 music.apple.com 页面 JS 里），
// 由协调者的登录视图尝试从页面提取后经 setDeveloperToken 传入，
// 本服务不负责抓取页面 JS。没有 developer token 时无法读个人库，
// 会给出中文提示让用户重新登录。
// Apple Music 全曲播放受 FairPlay DRM 保护，第三方无法直链播放，
// 因此曲目只带元数据（streamURL/resolveKey 为空），靠跨平台匹配播放。

enum AppleMusicWebService {
    static var loginURLString = "https://music.apple.com/"

    private static let mediaUserTokenKey = "applemusic.mediaUserToken"
    private static let developerTokenKey = "applemusic.developerToken"
    private static let cookiesKey = "applemusic.cookies"
    private static let apiBase = "https://amp-api.music.apple.com"
    private static let desktopUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 " +
        "(KHTML, like Gecko) Version/17.4 Safari/605.1.15"

    /// 不带共享 Cookie 罐的会话：Cookie 只手动发往 apple.com 域。
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 20
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    static var isLoggedIn: Bool {
        guard let token = KeychainStore.load(mediaUserTokenKey) else { return false }
        return !token.isEmpty
    }

    static func logout() {
        KeychainStore.delete(mediaUserTokenKey)
        KeychainStore.delete(developerTokenKey)
        KeychainStore.delete(cookiesKey)
        PlatformAccount.logout(.appleMusic)
    }

    /// 协调者的登录视图从 music.apple.com 页面 JS 提取到 developer token 后传入。
    /// 传空字符串表示清除。
    static func setDeveloperToken(_ token: String) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            KeychainStore.delete(developerTokenKey)
        } else {
            KeychainStore.save(trimmed, for: developerTokenKey)
        }
    }

    // MARK: 登录（WKWebView Cookie 交接）

    /// 提取 media-user-token（及 apple.com 域其他 Cookie）存钥匙串并校验。
    /// 返回 true 表示登录成功。
    static func handleLoginCookies(_ cookies: [HTTPCookie]) async -> Bool {
        var picked: [String: (score: Int, value: String)] = [:]
        for cookie in cookies where !cookie.value.isEmpty {
            var domain = cookie.domain.lowercased()
            if domain.hasPrefix(".") { domain = String(domain.dropFirst()) }
            guard domain == "apple.com" || domain.hasSuffix(".apple.com") else { continue }
            let score = domain.count
            if let existing = picked[cookie.name], existing.score >= score { continue }
            picked[cookie.name] = (score, cookie.value)
        }
        guard let mediaUserToken = picked["media-user-token"]?.value,
              !mediaUserToken.isEmpty else {
            return false
        }
        KeychainStore.save(mediaUserToken, for: mediaUserTokenKey)
        let cookieString = picked
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.value)" }
            .joined(separator: "; ")
        KeychainStore.save(cookieString, for: cookiesKey)

        // 有 developer token 时用 storefront 接口校验登录态；
        // 没有时降级为仅检查 media-user-token 存在（读个人库时再提示重新登录）。
        if let developerToken = KeychainStore.load(developerTokenKey),
           !developerToken.isEmpty {
            do {
                let (status, _) = try await apiRequest(
                    urlString: apiBase + "/v1/me/storefront",
                    developerToken: developerToken,
                    mediaUserToken: mediaUserToken)
                if status == 401 || status == 403 {
                    // 令牌被平台拒绝：清掉刚存的凭据，避免假登录状态
                    KeychainStore.delete(mediaUserTokenKey)
                    KeychainStore.delete(cookiesKey)
                    return false
                }
                // 其他状态（网络抖动、5xx 等）不阻断登录，后续请求会再暴露问题
            } catch {
                // 网络错误同样不阻断：token 已拿到，视为登录成功
            }
        }
        PlatformAccount.markLoggedIn(.appleMusic, nickname: nil)
        return true
    }

    // MARK: 个人歌单 / 收藏

    static func myPlaylists() async throws -> [PlatformPlaylistSummary] {
        var summaries: [PlatformPlaylistSummary] = []
        var favoritedIDs = Set<String>()
        var nextURL: String? = apiBase + "/v1/me/library/playlists?limit=100&offset=0"
        var seenURLs = Set<String>()
        var pages = 0
        while let urlString = nextURL, pages < 100, seenURLs.insert(urlString).inserted {
            let json = try await apiGET(urlString)
            for item in JSONHelper.dictArray(json["data"]) {
                guard let id = JSONHelper.string(item["id"]) else { continue }
                let attributes = JSONHelper.dict(item["attributes"]) ?? [:]
                let tags = JSONHelper.array(attributes["tags"])
                    .compactMap { JSONHelper.string($0) }
                let playParams = JSONHelper.dict(attributes["playParams"])
                let playParamsID = JSONHelper.string(playParams?["id"]) ?? ""
                let isFavorited = tags.contains("favorited")
                    || tags.contains("favorite")
                    || playParamsID.contains("favorites")
                let summaryID = "applemusic-\(id)"
                if isFavorited { favoritedIDs.insert(summaryID) }
                let description = JSONHelper.dict(attributes["description"])
                summaries.append(PlatformPlaylistSummary(
                    id: summaryID,
                    title: JSONHelper.string(attributes["name"]) ?? "未命名歌单",
                    subtitle: isFavorited
                        ? "喜爱歌曲"
                        : JSONHelper.string(description?["standard"]),
                    artworkURL: artworkURL(attributes),
                    trackCount: JSONHelper.int(attributes["trackCount"])
                ))
            }
            nextURL = absoluteNextURL(json["next"])
            pages += 1
        }
        // 「喜爱歌曲」置顶（不合成假条目：没有公开的固定歌单 id 可用）
        let favorited = summaries.filter { favoritedIDs.contains($0.id) }
        let rest = summaries.filter { !favoritedIDs.contains($0.id) }
        return favorited + rest
    }

    static func playlistTracks(summaryID: String) async throws -> [Track] {
        var raw = summaryID
        if raw.hasPrefix("applemusic-") { raw = String(raw.dropFirst("applemusic-".count)) }
        guard !raw.isEmpty else {
            throw PlatformError.message("歌单标识无效，请刷新歌单列表后重试。")
        }
        let encodedID = raw.addingPercentEncoding(
            withAllowedCharacters: CharacterSet.urlPathAllowed
                .subtracting(CharacterSet(charactersIn: "/"))) ?? raw
        var tracks: [Track] = []
        var nextURL: String? = apiBase
            + "/v1/me/library/playlists/\(encodedID)/tracks?limit=100&offset=0"
        var seenURLs = Set<String>()
        var pages = 0
        while let urlString = nextURL, pages < 100, seenURLs.insert(urlString).inserted {
            let json = try await apiGET(urlString)
            for item in JSONHelper.dictArray(json["data"]) {
                if let track = mapTrack(item) {
                    tracks.append(track)
                }
            }
            nextURL = absoluteNextURL(json["next"])
            pages += 1
        }
        return tracks
    }

    private static func mapTrack(_ item: JSONDict) -> Track? {
        guard let id = JSONHelper.string(item["id"]) else { return nil }
        let attributes = JSONHelper.dict(item["attributes"]) ?? [:]
        // catalogId 在 playParams 里（部分曲目没有，如用户上传的歌曲）
        let playParams = JSONHelper.dict(attributes["playParams"])
        let catalogID = JSONHelper.string(playParams?["catalogId"])
        return Track(
            id: "applemusic-\(id)",
            title: JSONHelper.string(attributes["name"]) ?? "未知曲目",
            artist: JSONHelper.string(attributes["artistName"]) ?? "未知歌手",
            album: JSONHelper.string(attributes["albumName"]),
            artworkURL: artworkURL(attributes),
            // FairPlay DRM 保护，无直链；靠跨平台匹配播放
            streamURL: nil,
            duration: JSONHelper.int(attributes["durationInMillis"]).map { Double($0) / 1000.0 },
            source: "applemusic",
            externalURL: catalogID.map { "https://music.apple.com/song/\($0)" },
            resolveKey: nil
        )
    }

    /// artwork.url 是 {w}x{h} 模板，替换为 400x400。
    private static func artworkURL(_ attributes: JSONDict) -> String? {
        let artwork = JSONHelper.dict(attributes["artwork"])
        guard let template = JSONHelper.string(artwork?["url"]) else { return nil }
        return template
            .replacingOccurrences(of: "{w}", with: "400")
            .replacingOccurrences(of: "{h}", with: "400")
            .replacingOccurrences(of: "{c}", with: "bb")
            .replacingOccurrences(of: "{f}", with: "jpg")
    }

    // MARK: - amp-api 请求

    private static func apiGET(_ urlString: String) async throws -> JSONDict {
        guard let mediaUserToken = KeychainStore.load(mediaUserTokenKey),
              !mediaUserToken.isEmpty else {
            throw PlatformError.notConfigured("请先登录 Apple Music，再查看你的歌单。")
        }
        guard let developerToken = KeychainStore.load(developerTokenKey),
              !developerToken.isEmpty else {
            throw PlatformError.notConfigured(
                "缺少 Apple Music 网页授权令牌，无法读取个人库。请重新登录 Apple Music（登录时会自动获取）。")
        }
        let (status, json) = try await apiRequest(
            urlString: urlString,
            developerToken: developerToken,
            mediaUserToken: mediaUserToken)
        if status == 401 || status == 403 {
            throw PlatformError.message("Apple Music 登录已过期，请重新登录。")
        }
        guard status == 200, let json = json else {
            throw PlatformError.http(status, "Apple Music 请求失败，请稍后重试。")
        }
        return json
    }

    /// 原始请求：只抛网络错误，状态码交给调用方。凭据只发往 amp-api.music.apple.com。
    private static func apiRequest(urlString: String, developerToken: String,
                                   mediaUserToken: String) async throws -> (Int, JSONDict?) {
        guard let url = URL(string: urlString),
              url.host == "amp-api.music.apple.com" else {
            throw PlatformError.message("Apple Music 请求地址无效。")
        }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(developerToken)", forHTTPHeaderField: "Authorization")
        request.setValue(mediaUserToken, forHTTPHeaderField: "Music-User-Token")
        request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        request.setValue("https://music.apple.com/", forHTTPHeaderField: "Referer")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(desktopUserAgent, forHTTPHeaderField: "User-Agent")
        if let cookieString = KeychainStore.load(cookiesKey), !cookieString.isEmpty {
            request.setValue(cookieString, forHTTPHeaderField: "Cookie")
        }
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            return (status, JSONHelper.parse(data))
        } catch let error as PlatformError {
            throw error
        } catch {
            throw PlatformError.message("网络连接失败，请检查网络后重试。")
        }
    }

    /// next 可能是相对路径（/v1/me/...），补全为 amp-api 绝对地址。
    private static func absoluteNextURL(_ value: Any?) -> String? {
        guard let next = JSONHelper.string(value), !next.isEmpty else { return nil }
        if next.hasPrefix("http://") || next.hasPrefix("https://") {
            return next
        }
        if next.hasPrefix("/") {
            return apiBase + next
        }
        return apiBase + "/" + next
    }
}
