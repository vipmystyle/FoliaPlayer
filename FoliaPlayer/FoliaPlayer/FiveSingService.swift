import Foundation

// MARK: - 5sing 原创音乐（音源）
//
// 5sing 歌曲免费：搜索 / 歌单 / 推荐列表 / 播放 / 歌词均无需登录，
// 直接作为音源使用；登录（官方网页，用户自行扫码/短信/账号密码/
// 酷狗登录，不绕验证码）后额外获取收藏歌单、关注与音乐盒列表。
// 只播放平台返回的地址，直链为空时如实提示去官方页，不绕会员。
//
// 接口为 http（调研实测）：免登录请求先试 https、失败回退 http；
// 带会话 Cookie 或 sign 的请求只走 https，绝不回退 http，避免登录
// 信息明文传输。sign 优先放请求头，接口不认时才放查询串（仍 https）。
// Info.plist 仅对 5sing.kugou.com（含子域）开 ATS 例外。
// 登录 Cookie（kugou.com 域，名称白名单）与 sign 只存本机钥匙串，
// 与酷狗平台会话相互独立保存、退出互不影响。

enum FiveSingService {
    static let loginURLString = "https://5sing.kugou.com/"
    private static let userAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    static var isLoggedIn: Bool {
        PlatformAccount.isLoggedIn(.fivesing)
    }

    static func logout() {
        // 只清 5sing 自己的 Cookie / sign / userid / slug
        // （CredentialKeys 含 5sing.*，PlatformAccount.logout 一并清除
        // 会话 Cookie 与登录标记）；酷狗平台会话独立保存，不受影响。
        PlatformAccount.logout(.fivesing)
    }

    /// 5sing 登录 Cookie 名称白名单（小写比较）：只保留 sign 及
    /// 会话必需项，其余 kugou.com 域 Cookie（统计、设备标识等）
    /// 一律不进会话、不落盘。QRLoginSupport 的持久化白名单共用此表。
    static let allowedCookieNames: Set<String> = [
        "sign", "5sing_sign", "fivesing_sign",
        "userid", "user_id", "uid", "token", "kugoo", "sessionid"
    ]

    static func isAllowedCookie(name: String) -> Bool {
        allowedCookieNames.contains(name.lowercased())
    }

    // MARK: - HTTP（免登录 https 优先回退 http；带会话/sign 只走 https）

    /// host 如 "search.5sing.kugou.com"，path 如 "/home/json"。
    /// useSession=true 时带登录 Cookie（PlatformSession）；
    /// sign 非 nil 时放 "sign" 请求头（不进 URL 查询串）。
    /// 只要带会话或 sign（或查询串里已有 sign 参数），就只走 https，
    /// 失败直接报错，绝不回退 http 明文传输登录信息。
    private static func getData(host: String, path: String,
                                query: [URLQueryItem] = [],
                                useSession: Bool = false,
                                sign: String? = nil) async throws -> Data {
        let sensitive = useSession || sign != nil
            || query.contains { $0.name.lowercased() == "sign" }
        let schemes = sensitive ? ["https"] : ["https", "http"]
        var headers = ["User-Agent": userAgent,
                       "Referer": "https://5sing.kugou.com/"]
        if let sign = sign { headers["sign"] = sign }
        var lastError: Error = PlatformError.message("5sing 暂时不可用，请稍后再试。")
        for scheme in schemes {
            if Task.isCancelled { throw CancellationError() }
            var components = URLComponents()
            components.scheme = scheme
            components.host = host
            components.path = path
            if !query.isEmpty { components.queryItems = query }
            guard let url = components.url else { continue }
            do {
                if useSession {
                    let (data, http) = try await PlatformSession.shared(.fivesing)
                        .get(url, headers: headers)
                    if http.statusCode >= 400 {
                        lastError = PlatformError.http(
                            http.statusCode, "5sing 暂时不可用，请稍后再试。")
                        continue
                    }
                    return data
                }
                var request = URLRequest(url: url)
                request.timeoutInterval = 15
                for (key, value) in headers {
                    request.setValue(value, forHTTPHeaderField: key)
                }
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
                    lastError = PlatformError.http(
                        http.statusCode, "5sing 暂时不可用，请稍后再试。")
                    continue
                }
                return data
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch {
                lastError = error
                continue
            }
        }
        if let platformError = lastError as? PlatformError {
            throw platformError
        }
        throw PlatformError.message("网络连接失败，请检查网络后重试。")
    }

    private static func getJSON(host: String, path: String,
                                query: [URLQueryItem] = [],
                                useSession: Bool = false,
                                sign: String? = nil) async throws -> Any {
        let data = try await getData(host: host, path: path,
                                     query: query, useSession: useSession,
                                     sign: sign)
        guard let object = try? JSONSerialization.jsonObject(with: data) else {
            throw PlatformError.message("5sing 返回的数据无法解析，请稍后再试。")
        }
        return object
    }

    /// 带 sign 的登录后接口：先把 sign 放请求头请求（https + 会话）；
    /// 接口不认请求头时（抛错或 isUsable 判定结果不可用）才把 sign
    /// 放查询串重试（仍只走 https）。无 sign 时只发会话请求。
    private static func getJSONSigned(
        host: String, path: String, query: [URLQueryItem] = [],
        signOverride: String? = nil,
        isUsable: (Any) -> Bool) async throws -> Any {
        // 登录验证时 sign 还没存钥匙串，由调用方显式传入
        let sign = signOverride
            ?? KeychainStore.load(CredentialKeys.fiveSingSign)
        guard let sign = sign, !sign.isEmpty else {
            return try await getJSON(host: host, path: path,
                                     query: query, useSession: true)
        }
        var headerError: Error?
        do {
            let object = try await getJSON(host: host, path: path,
                                           query: query, useSession: true,
                                           sign: sign)
            if isUsable(object) { return object }
            // 结果不可用（如空列表 / 明确失败）：可能是接口只认查询串，
            // 落到下方用查询串重试；重试也不可用时返回重试结果如实呈现。
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            headerError = error
        }
        do {
            return try await getJSON(
                host: host, path: path,
                query: query + [URLQueryItem(name: "sign", value: sign)],
                useSession: true)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // 查询串重试也失败：优先报请求头那次的错误（同为网络问题时
            // 两者等价），没有则报重试错误。
            throw headerError ?? error
        }
    }

    // MARK: - 曲目解析（宽容）

    private static func stripEmTags(_ text: String) -> String {
        FreeSourceHTTP.stripHTML(
            text.replacingOccurrences(of: "<em>", with: "")
                .replacingOccurrences(of: "</em>", with: ""))
    }

    /// 把一条歌曲字典转成 Track；字段名多候选容错。
    static func track(from dict: JSONDict) -> Track? {
        guard let songID = JSONHelper.string(JSONHelper.first(
                dict, ["songId", "songid", "id", "song_id"])),
              !songID.isEmpty else { return nil }
        let type = JSONHelper.string(JSONHelper.first(
            dict, ["typeEname", "songtype", "type", "songType"])) ?? "yc"
        let title = stripEmTags(JSONHelper.string(JSONHelper.first(
            dict, ["songName", "name", "title", "songname"])) ?? "未知曲目")
        let singer = stripEmTags(JSONHelper.string(JSONHelper.first(
            dict, ["singer", "artist", "userName", "nickname", "username"]))
            ?? "未知歌手")
        let typeLabel: String
        switch type.lowercased() {
        case "yc": typeLabel = "原创"
        case "fc": typeLabel = "翻唱"
        case "bz": typeLabel = "伴奏"
        default: typeLabel = "5sing"
        }
        // 时长字段形态未核实：songSize 多为文件大小，不当时长用；
        // 只有明确的 duration/length 才取
        let duration = FreeSourceHTTP.parseDuration(
            JSONHelper.first(dict, ["duration", "length", "songTime"]))
        return Track(
            id: "fivesing-\(type)-\(songID)",
            title: title,
            artist: singer,
            album: nil,
            artworkURL: JSONHelper.string(JSONHelper.first(
                dict, ["cover", "pic", "avatar", "img", "songPic"])),
            streamURL: nil,
            duration: duration,
            source: "fivesing",
            externalURL: "https://5sing.kugou.com/\(type)/\(songID).html",
            resolveKey: "fivesing:\(songID)|\(type)",
            attribution: "5sing \(typeLabel) · 歌手：\(singer)"
        )
    }

    /// 递归找出所有「像歌曲」的字典（带 songId 且带歌名），
    /// 应对未核实接口的嵌套形态；按 songId 去重保序。
    static func extractTracks(from object: Any) -> [Track] {
        var tracks: [Track] = []
        var seen: Set<String> = []
        func walk(_ value: Any) {
            if let dict = value as? JSONDict {
                if let track = track(from: dict),
                   JSONHelper.first(dict, ["songName", "name", "title"]) != nil,
                   !seen.contains(track.id) {
                    seen.insert(track.id)
                    tracks.append(track)
                    return
                }
                for child in dict.values { walk(child) }
            } else if let array = value as? [Any] {
                for child in array { walk(child) }
            }
        }
        walk(object)
        return tracks
    }

    // MARK: - 搜索（免登录）

    /// type=0 歌曲，type=1 歌单。page 从 1 开始。
    private static func searchRaw(keyword: String, type: Int, page: Int) async throws -> Any {
        try await getJSON(
            host: "search.5sing.kugou.com", path: "/home/json",
            query: [
                URLQueryItem(name: "keyword", value: keyword),
                URLQueryItem(name: "sort", value: "1"),
                URLQueryItem(name: "page", value: String(max(1, page))),
                URLQueryItem(name: "filter", value: "0"),
                URLQueryItem(name: "type", value: String(type))
            ])
    }

    static func searchSongs(keyword: String, page: Int)
        async throws -> (tracks: [Track], hasMore: Bool) {
        let object = try await searchRaw(keyword: keyword, type: 0, page: page)
        let tracks = extractTracks(from: object)
        return (tracks, tracks.count >= 10)
    }

    static func searchPlaylists(keyword: String, page: Int)
        async throws -> (playlists: [PlatformPlaylistSummary], hasMore: Bool) {
        let object = try await searchRaw(keyword: keyword, type: 1, page: page)
        var summaries: [PlatformPlaylistSummary] = []
        var seen: Set<String> = []
        func walk(_ value: Any) {
            if let dict = value as? JSONDict {
                let id = JSONHelper.string(JSONHelper.first(
                    dict, ["songlistId", "listId", "id", "songListId"]))
                let title = JSONHelper.string(JSONHelper.first(
                    dict, ["songlistName", "listName", "name", "title"]))
                if let id = id, let title = title, !seen.contains(id),
                   JSONHelper.first(dict, ["songId", "songid"]) == nil {
                    seen.insert(id)
                    summaries.append(PlatformPlaylistSummary(
                        id: "fivesing-playlist:\(id)",
                        title: stripEmTags(title),
                        subtitle: JSONHelper.string(JSONHelper.first(
                            dict, ["singer", "userName", "nickname", "creator"]))
                            .map { stripEmTags($0) },
                        artworkURL: JSONHelper.string(JSONHelper.first(
                            dict, ["cover", "pic", "img"])),
                        trackCount: JSONHelper.int(JSONHelper.first(
                            dict, ["songCount", "count", "total"]))
                    ))
                    return
                }
                for child in dict.values { walk(child) }
            } else if let array = value as? [Any] {
                for child in array { walk(child) }
            }
        }
        walk(object)
        return (summaries, summaries.count >= 10)
    }

    /// 歌单详情：getsonglist 与 getsonglistsong 双路，失败刮 HTML 歌单页。
    static func playlistTracks(summaryID: String) async throws -> [Track] {
        let rawID = summaryID
            .replacingOccurrences(of: "fivesing-playlist:", with: "")
            .replacingOccurrences(of: "fivesing-collection:", with: "")
        let attempts: [(String, String, [URLQueryItem])] = [
            ("mobileapi.5sing.kugou.com", "/song/getsonglistsong",
             [URLQueryItem(name: "songlistid", value: rawID)]),
            ("mobileapi.5sing.kugou.com", "/song/getsonglist",
             [URLQueryItem(name: "songlistid", value: rawID)]),
            ("mobileapi.5sing.kugou.com", "/song/getsonglistsong",
             [URLQueryItem(name: "id", value: rawID)])
        ]
        // 区分「断网/接口不可用」与「接口有响应但没歌曲」：
        // 全部尝试都抛错且从未拿到响应时，如实报网络错误，
        // 不误报成歌单为空。
        var sawResponse = false
        var lastError: Error?
        for (host, path, query) in attempts {
            do {
                let object = try await getJSON(host: host, path: path, query: query)
                sawResponse = true
                let tracks = extractTracks(from: object)
                if !tracks.isEmpty { return tracks }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }
        // HTML 兜底：刮歌单页里的歌曲链接 (yc|fc|bz)/(\d+).html
        for path in ["/songlist/\(rawID).html", "/playlist/\(rawID).html",
                     "/list/\(rawID).html"] {
            do {
                let data = try await getData(host: "5sing.kugou.com", path: path)
                sawResponse = true
                if let html = String(data: data, encoding: .utf8) {
                    let tracks = extractTracksFromHTML(html)
                    if !tracks.isEmpty { return tracks }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }
        if !sawResponse, let lastError = lastError {
            if let platformError = lastError as? PlatformError {
                throw platformError
            }
            throw PlatformError.message("网络连接失败，请检查网络后重试。")
        }
        throw PlatformError.emptyResult(
            "这个歌单暂时读不到歌曲（接口未返回），可稍后再试或去 5sing 官方页打开。")
    }

    /// 从 HTML 里提取歌曲链接与锚文本标题。
    static func extractTracksFromHTML(_ html: String) -> [Track] {
        guard let regex = try? NSRegularExpression(
            pattern: #"(yc|fc|bz)/(\d+)\.html"[^>]*>([^<]{1,80})<"#)
        else { return [] }
        let range = NSRange(html.startIndex..., in: html)
        var tracks: [Track] = []
        var seen: Set<String> = []
        for match in regex.matches(in: html, range: range) {
            guard match.numberOfRanges > 3,
                  let typeRange = Range(match.range(at: 1), in: html),
                  let idRange = Range(match.range(at: 2), in: html),
                  let titleRange = Range(match.range(at: 3), in: html)
            else { continue }
            let type = String(html[typeRange])
            let songID = String(html[idRange])
            let title = stripEmTags(String(html[titleRange]))
            let trackID = "fivesing-\(type)-\(songID)"
            if title.isEmpty || seen.contains(trackID) { continue }
            seen.insert(trackID)
            tracks.append(Track(
                id: trackID,
                title: title,
                artist: "5sing 歌手",
                source: "fivesing",
                externalURL: "https://5sing.kugou.com/\(type)/\(songID).html",
                resolveKey: "fivesing:\(songID)|\(type)",
                attribution: "5sing · 来源：5sing 官方列表"
            ))
        }
        return tracks
    }

    /// 推荐/最新列表（免登录）：先空关键词搜索，失败刮首页公开列表。
    static func recommendedTracks() async throws -> [Track] {
        if let (tracks, _) = try? await searchSongs(keyword: "", page: 1),
           !tracks.isEmpty {
            return tracks
        }
        let data = try await getData(host: "5sing.kugou.com", path: "/")
        guard let html = String(data: data, encoding: .utf8) else {
            throw PlatformError.message("5sing 推荐列表暂时读不到，请用搜索找歌。")
        }
        let tracks = extractTracksFromHTML(html)
        if tracks.isEmpty {
            throw PlatformError.emptyResult("5sing 推荐列表暂时读不到，请用上方搜索找歌。")
        }
        return Array(tracks.prefix(30))
    }

    // MARK: - 播放（免登录，按音质设置选档）

    /// payload: "<songId>|<songType>"。返回 nil 表示平台未返回直链
    /// （需登录/已下架等），由播放器提示并跨平台匹配兜底。
    static func playbackURL(payload: String, quality: AudioQuality)
        async throws -> (URL, String)? {
        let parts = payload.split(separator: "|").map(String.init)
        guard let songID = parts.first, !songID.isEmpty else { return nil }
        let songType = parts.count > 1 ? parts[1] : "yc"
        let object = try await getJSON(
            host: "mobileapi.5sing.kugou.com", path: "/song/getSongUrl",
            query: [
                URLQueryItem(name: "songid", value: songID),
                URLQueryItem(name: "songtype", value: songType)
            ],
            useSession: isLoggedIn)
        guard let json = object as? JSONDict else { return nil }
        let code = JSONHelper.int(JSONHelper.first(json, ["code", "status"]))
        let data = JSONHelper.dict(json["data"]) ?? json
        // code 1000 为成功（调研实测）；code 缺失时只要有直链也接受
        if let code = code, code != 1000, code != 0,
           JSONHelper.string(JSONHelper.first(
               data, ["squrl", "hqurl", "lqurl"])) == nil {
            return nil
        }
        func isWebURL(_ text: String) -> Bool {
            text.hasPrefix("http://") || text.hasPrefix("https://")
        }
        func urlText(_ keys: [String]) -> String? {
            for key in keys {
                if let text = JSONHelper.string(data[key]), isWebURL(text) {
                    return text
                }
            }
            return nil
        }
        // backup 字段名未核实、音质未知：只作最后兜底，
        // 不冒充 sq/hq 等高档位，标签如实标注未知。
        func backupURLText() -> String? {
            for (key, value) in data where key.lowercased().contains("backup") {
                if let text = JSONHelper.string(value), isWebURL(text) {
                    return text
                }
            }
            return nil
        }
        let sq = urlText(["squrl", "sqUrl"])
        let hq = urlText(["hqurl", "hqUrl"])
        let lq = urlText(["lqurl", "lqUrl"])
        // 标签按 5sing 实际档位如实标注：lq 标准 / hq 高品质 /
        // sq 超高品质（不是无损，不冒充）。
        let ordered: [(String?, String)]
        switch quality {
        case .standard:
            ordered = [(lq, "标准 LQ"), (hq, "高品质 HQ"), (sq, "超高品质 SQ")]
        case .auto, .high, .lossless:
            ordered = [(sq, "超高品质 SQ"), (hq, "高品质 HQ"), (lq, "标准 LQ")]
        }
        for (text, label) in ordered {
            if let text = text, let url = URL(string: text) {
                return (url, label)
            }
        }
        if let text = backupURLText(), let url = URL(string: text) {
            return (url, "备用地址（音质未知）")
        }
        return nil
    }

    // MARK: - 歌词（纯文本静态展示）

    /// song/newget 的 dynamicWords 纯文本歌词。无时间轴，
    /// 按曲目时长均匀排布行时间做静态展示（不假装逐字同步）。
    static func lyrics(songID: String, songType: String,
                       duration: Double?) async -> [LyricLine] {
        let attempts: [[URLQueryItem]] = [
            [URLQueryItem(name: "songid", value: songID),
             URLQueryItem(name: "songtype", value: songType)],
            [URLQueryItem(name: "id", value: songID),
             URLQueryItem(name: "type", value: songType)]
        ]
        for query in attempts {
            guard let object = try? await getJSON(
                    host: "mobileapi.5sing.kugou.com", path: "/song/newget",
                    query: query),
                  let text = findLyricText(in: object) else { continue }
            let lines = text
                .replacingOccurrences(of: "<br>", with: "\n")
                .replacingOccurrences(of: "<br/>", with: "\n")
                .components(separatedBy: .newlines)
                .map { stripEmTags($0) }
                .filter { !$0.isEmpty }
            guard !lines.isEmpty else { continue }
            // 首行明确标注无时间轴，避免用户误以为逐行同步
            let annotated = ["（5sing 歌词无时间轴，以下为静态展示）"] + lines
            let total = (duration ?? 0) > 30 ? (duration ?? 0) : Double(annotated.count) * 4
            let step = total / Double(annotated.count)
            return annotated.enumerated().map { index, line in
                LyricLine(time: Double(index) * step, text: line)
            }
        }
        return []
    }

    private static func findLyricText(in object: Any) -> String? {
        if let dict = object as? JSONDict {
            for key in ["dynamicWords", "lyric", "lyrics", "words", "lrc"] {
                if let text = JSONHelper.string(dict[key]), text.count > 10 {
                    return text
                }
            }
            for child in dict.values {
                if let found = findLyricText(in: child) { return found }
            }
        } else if let array = object as? [Any] {
            for child in array {
                if let found = findLyricText(in: child) { return found }
            }
        }
        return nil
    }

    // MARK: - 登录（官方网页，Cookie 存钥匙串）

    /// WebLoginView 轮询回调：枚举 kugou.com 域 Cookie。
    /// 只有拿到 sign 且 checksign 明确验证成功，才保存登录信息并
    /// 标记已登录；任意 sign/userid Cookie 出现都不算登录成功
    /// （官方页未登录时也可能下发这类 Cookie）。
    /// 返回 false 表示还没登录完成，继续等用户在官方页操作。
    /// 同一 sign 最近一次验证失败的记录：登录页每 2 秒轮询一次，
    /// 失败后短时间内不重复打 checksign（WebLoginView 已串行调用）。
    private static var lastFailedSign: String?
    private static var lastFailedAt: Date?

    static func handleLoginCookies(_ cookies: [HTTPCookie]) async -> Bool {
        // 域名 + 名称双白名单：只收会话必需 Cookie
        let kugouCookies = cookies.filter { cookie in
            var domain = cookie.domain.lowercased()
            if domain.hasPrefix(".") { domain.removeFirst() }
            return (domain == "kugou.com" || domain.hasSuffix(".kugou.com"))
                && isAllowedCookie(name: cookie.name)
                && !cookie.value.isEmpty
        }
        func cookieValue(_ names: [String]) -> String? {
            for name in names {
                if let value = kugouCookies.first(where: {
                    $0.name.lowercased() == name
                })?.value, !value.isEmpty, value != "0" {
                    return value
                }
            }
            return nil
        }
        // 没有 sign 就无法验证登录态：继续等待，不猜测已登录
        guard let sign = cookieValue(
            ["sign", "5sing_sign", "fivesing_sign"]) else { return false }
        if sign == lastFailedSign, let failedAt = lastFailedAt,
           Date().timeIntervalSince(failedAt) < 8 {
            return false
        }

        // 先只同步进内存会话供 checksign 请求带上；验证成功前
        // 不存钥匙串、不标记登录。
        let session = PlatformSession.shared(.fivesing)
        for cookie in kugouCookies {
            session.setCookie(name: cookie.name, value: cookie.value,
                              domain: cookie.domain, path: cookie.path)
        }
        guard let profile = await checkSign(sign: sign) else {
            lastFailedSign = sign
            lastFailedAt = Date()
            // 验证未明确成功：清掉刚同步的未验证 Cookie（此前已登录
            // 的旧会话不动），继续等用户在官方页完成登录。
            if !isLoggedIn {
                session.deleteCookies(
                    named: Set(kugouCookies.map { $0.name }),
                    domainSuffix: "kugou.com")
            }
            return false
        }
        // checksign 明确成功：这才落盘。昵称 / userid / slug 只来自
        // checksign 的明确用户对象，取不到留空，不拿 Cookie 猜。
        KeychainStore.save(sign, for: CredentialKeys.fiveSingSign)
        if let userID = profile.userID {
            KeychainStore.save(userID, for: CredentialKeys.fiveSingUserID)
        } else {
            KeychainStore.delete(CredentialKeys.fiveSingUserID)
        }
        if let slug = profile.slug {
            KeychainStore.save(slug, for: CredentialKeys.fiveSingSlug)
        } else {
            KeychainStore.delete(CredentialKeys.fiveSingSlug)
        }
        lastFailedSign = nil
        lastFailedAt = nil
        PlatformAccount.markLoggedIn(.fivesing, nickname: profile.nickname)
        return true
    }

    private struct Profile {
        var nickname: String?
        var userID: String?
        var slug: String?
    }

    /// checksign 候选路径。返回非 nil 表示接口明确验证成功
    /// （成功码 / success=true / 明确用户对象带 userid）；
    /// 字段形态未完全核实，但判定从严：拿不准一律算未成功，
    /// 不递归遍历响应猜昵称/userid。
    private static func checkSign(sign: String) async -> Profile? {
        let attempts: [(String, String)] = [
            ("mobileapi.5sing.kugou.com", "/user/checksign"),
            ("5sing.kugou.com", "/api/user/checksign"),
            ("mobileapi.5sing.kugou.com", "/checksign")
        ]
        for (host, path) in attempts {
            guard let object = try? await getJSONSigned(
                    host: host, path: path, signOverride: sign,
                    isUsable: { parseCheckSign($0) != nil })
            else { continue }
            if let profile = parseCheckSign(object) {
                return profile
            }
        }
        return nil
    }

    /// 解析 checksign 响应：明确成功才返回 Profile（字段可为空），
    /// 否则返回 nil。用户资料只从明确用户对象路径取：
    /// data.user / user / data.userInfo / userInfo，或 data 本身
    /// （须直接带 userid/nickname）；不递归 walk 猜测。
    private static func parseCheckSign(_ object: Any) -> Profile? {
        guard let root = object as? JSONDict else { return nil }
        let data = JSONHelper.dict(root["data"])

        func userObject() -> JSONDict? {
            let candidates: [JSONDict?] = [
                data.flatMap { JSONHelper.dict($0["user"]) },
                JSONHelper.dict(root["user"]),
                data.flatMap { JSONHelper.dict($0["userInfo"]) },
                JSONHelper.dict(root["userInfo"]),
                // data 本身就是用户对象时才用（直接带身份字段）
                data.flatMap { dict -> JSONDict? in
                    JSONHelper.first(dict, ["userid", "userId", "uid",
                                            "nickname", "nickName"]) != nil
                        ? dict : nil
                }
            ]
            return candidates.compactMap { $0 }.first
        }

        let user = userObject()
        let userID = user.flatMap {
            JSONHelper.string(JSONHelper.first(
                $0, ["userid", "userId", "uid"]))
        }
        // 明确成功证据（任一）：成功码、success=true、
        // 明确用户对象带 userid。明确失败码 / success=false 直接否决。
        if let success = root["success"] as? Bool, !success { return nil }
        var explicitSuccess = (root["success"] as? Bool) == true
            || userID != nil
        if let code = JSONHelper.int(JSONHelper.first(
                root, ["code", "status", "errorCode"])) {
            if [0, 1000, 200].contains(code) {
                explicitSuccess = true
            } else if userID == nil {
                return nil
            }
        }
        guard explicitSuccess else { return nil }

        var profile = Profile()
        profile.userID = userID
        if let user = user {
            profile.nickname = JSONHelper.string(JSONHelper.first(
                user, ["nickname", "nickName", "userName"]))
                .map { stripEmTags($0) }
            profile.slug = JSONHelper.string(JSONHelper.first(
                user, ["slug", "userSlug"]))
        }
        if let nickname = profile.nickname, nickname.isEmpty {
            profile.nickname = nil
        }
        return profile
    }

    // MARK: - 登录后列表（收藏歌单 / 关注 / 音乐盒）

    /// 响应是否带明确成功码（区分「真的为空」与「sign 没被认」）。
    private static func hasExplicitSuccessCode(_ object: Any) -> Bool {
        guard let root = object as? JSONDict else { return false }
        if (root["success"] as? Bool) == true { return true }
        guard let code = JSONHelper.int(JSONHelper.first(
            root, ["code", "status", "errorCode"])) else { return false }
        return [0, 1000, 200].contains(code)
    }

    private static func extractCollections(
        from object: Any, seen: inout Set<String>
    ) -> [PlatformPlaylistSummary] {
        var summaries: [PlatformPlaylistSummary] = []
        func walk(_ value: Any) {
            if let dict = value as? JSONDict {
                let id = JSONHelper.string(JSONHelper.first(
                    dict, ["songlistId", "listId", "id", "songListId",
                           "collectionId"]))
                let title = JSONHelper.string(JSONHelper.first(
                    dict, ["songlistName", "listName", "name", "title"]))
                if let id = id, let title = title, !seen.contains(id),
                   JSONHelper.first(dict, ["songId", "songid"]) == nil {
                    seen.insert(id)
                    summaries.append(PlatformPlaylistSummary(
                        id: "fivesing-collection:\(id)",
                        title: stripEmTags(title),
                        subtitle: "收藏的歌单",
                        artworkURL: JSONHelper.string(JSONHelper.first(
                            dict, ["cover", "pic", "img"])),
                        trackCount: JSONHelper.int(JSONHelper.first(
                            dict, ["songCount", "count", "total"])),
                        isSubscribed: true
                    ))
                    return
                }
                for child in dict.values { walk(child) }
            } else if let array = value as? [Any] {
                for child in array { walk(child) }
            }
        }
        walk(object)
        return summaries
    }

    /// 收藏歌单 song/songlistcollectionlist（字段未核实，宽容解析）。
    /// sign 走请求头优先、查询串兜底，全程 https（见 getJSONSigned）。
    static func collectedPlaylists() async throws -> [PlatformPlaylistSummary] {
        guard isLoggedIn else {
            throw PlatformError.message("请先登录 5sing 再看收藏歌单。")
        }
        var summaries: [PlatformPlaylistSummary] = []
        var seen: Set<String> = []
        for page in 1...10 {
            let object = try await getJSONSigned(
                host: "mobileapi.5sing.kugou.com",
                path: "/song/songlistcollectionlist",
                query: [URLQueryItem(name: "pageindex", value: String(page)),
                        URLQueryItem(name: "pagesize", value: "20")],
                isUsable: { candidate in
                    var probeSeen = seen
                    return !extractCollections(from: candidate,
                                               seen: &probeSeen).isEmpty
                        || hasExplicitSuccessCode(candidate)
                })
            let pageSummaries = extractCollections(from: object, seen: &seen)
            summaries.append(contentsOf: pageSummaries)
            if pageSummaries.count < 20 { break }
        }
        return summaries
    }

    struct FollowedUser: Identifiable, Equatable {
        var id: String
        var nickname: String
    }

    private static func extractFollows(from object: Any) -> [FollowedUser] {
        var users: [FollowedUser] = []
        var seen: Set<String> = []
        func walk(_ value: Any) {
            if let dict = value as? JSONDict {
                let nickname = JSONHelper.string(JSONHelper.first(
                    dict, ["nickname", "nickName", "userName", "name"]))
                let id = JSONHelper.string(JSONHelper.first(
                    dict, ["userid", "userId", "uid", "id"]))
                if let nickname = nickname, let id = id, !seen.contains(id),
                   JSONHelper.first(dict, ["songId", "songid"]) == nil {
                    seen.insert(id)
                    users.append(FollowedUser(
                        id: id, nickname: stripEmTags(nickname)))
                    return
                }
                for child in dict.values { walk(child) }
            } else if let array = value as? [Any] {
                for child in array { walk(child) }
            }
        }
        walk(object)
        return users
    }

    /// 关注列表 follow/list（字段未核实，宽容解析）。
    /// sign 走请求头优先、查询串兜底，全程 https（见 getJSONSigned）。
    static func followedUsers() async throws -> [FollowedUser] {
        guard isLoggedIn else {
            throw PlatformError.message("请先登录 5sing 再看关注列表。")
        }
        let object = try await getJSONSigned(
            host: "mobileapi.5sing.kugou.com", path: "/follow/list",
            query: [URLQueryItem(name: "pageindex", value: "1"),
                    URLQueryItem(name: "pagesize", value: "50")],
            isUsable: { candidate in
                !extractFollows(from: candidate).isEmpty
                    || hasExplicitSuccessCode(candidate)
            })
        return extractFollows(from: object)
    }

    /// 音乐盒：需 userid/slug，刮官方个人页歌曲链接（容错）。
    static func musicBoxTracks() async throws -> [Track] {
        guard isLoggedIn else {
            throw PlatformError.message("请先登录 5sing 再看音乐盒。")
        }
        let slug = KeychainStore.load(CredentialKeys.fiveSingSlug)
        let userID = KeychainStore.load(CredentialKeys.fiveSingUserID)
        var candidatePaths: [String] = []
        if let slug = slug, !slug.isEmpty,
           !slug.contains("://"), !slug.contains("/") {
            candidatePaths.append("/\(slug)/musicbox.html")
            candidatePaths.append("/\(slug)/songlist.html")
            candidatePaths.append("/\(slug)/")
        }
        if let userID = userID, !userID.isEmpty {
            candidatePaths.append("/user/\(userID)/musicbox")
            candidatePaths.append("/\(userID)/musicbox.html")
        }
        if candidatePaths.isEmpty {
            throw PlatformError.message(
                "还没拿到你的 5sing 个人主页信息，音乐盒暂时读不到；收藏歌单和搜索不受影响。")
        }
        for path in candidatePaths {
            if let data = try? await getData(
                    host: "5sing.kugou.com", path: path, useSession: true),
               let html = String(data: data, encoding: .utf8) {
                // 顺带从页面个人主页链接补 slug，供下次使用
                if let foundSlug = JSONHelper.regexCapture(
                    #"5sing\.kugou\.com/([A-Za-z0-9_-]+)/(?:musicbox|songlist)"#,
                    in: html) {
                    KeychainStore.save(foundSlug, for: CredentialKeys.fiveSingSlug)
                }
                let tracks = extractTracksFromHTML(html)
                if !tracks.isEmpty { return tracks }
            }
        }
        throw PlatformError.emptyResult(
            "音乐盒暂时读不到歌曲（官方页面结构可能已变化），收藏歌单和搜索不受影响。")
    }
}
