import Foundation

enum APIService {

    /// 搜索请求统一错误处理：取消如实上抛，网络/HTTP 错误转中文，
    /// 不把英文系统错误直接抛给 UI。
    private static func fetchSearchData(_ url: URL,
                                        serviceName: String) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
                throw PlatformError.http(
                    http.statusCode, "\(serviceName)暂时不可用，请稍后再试。")
            }
            return data
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as PlatformError {
            throw error
        } catch {
            throw PlatformError.message("网络连接失败，请检查网络后重试。")
        }
    }

    // MARK: - Apple / iTunes Search (30s previews)

    private struct ITunesResponse: Decodable {
        struct Item: Decodable {
            var trackId: Int?
            var trackName: String?
            var artistName: String?
            var collectionName: String?
            var artworkUrl100: String?
            var previewUrl: String?
            var trackTimeMillis: Int?
        }
        var results: [Item]
    }

    static func searchApple(_ query: String) async throws -> [Track] {
        var components = URLComponents(string: "https://itunes.apple.com/search")!
        components.queryItems = [
            URLQueryItem(name: "term", value: query),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "limit", value: "40"),
            URLQueryItem(name: "country", value: "TW")
        ]
        let data = try await fetchSearchData(
            components.url!, serviceName: "Apple 试听")
        let decoded: ITunesResponse
        do {
            decoded = try JSONDecoder().decode(ITunesResponse.self, from: data)
        } catch {
            throw PlatformError.message("Apple 试听返回的数据无法解析，请稍后再试。")
        }
        return decoded.results.compactMap { item in
            guard let preview = item.previewUrl, let title = item.trackName else { return nil }
            let artwork = item.artworkUrl100?.replacingOccurrences(of: "100x100", with: "600x600")
            return Track(
                id: "apple-\(item.trackId ?? preview.hashValue)",
                title: title,
                artist: item.artistName ?? "未知歌手",
                album: item.collectionName,
                artworkURL: artwork,
                artworkFileName: nil,
                streamURL: preview,
                localFileName: nil,
                lyricsFileName: nil,
                duration: item.trackTimeMillis.map { Double($0) / 1000.0 },
                source: "apple",
                // Apple 只有 30 秒试听片段（多从中段截取），标记后不做同步高亮
                isPreview: true
            )
        }
    }

    // MARK: - Audius (free full tracks)

    private struct AudiusResponse: Decodable {
        struct Item: Decodable {
            struct User: Decodable { var name: String? }
            struct Artwork: Decodable {
                var _150x150: String?
                var _480x480: String?
                var _1000x1000: String?
                enum CodingKeys: String, CodingKey {
                    case _150x150 = "150x150"
                    case _480x480 = "480x480"
                    case _1000x1000 = "1000x1000"
                }
            }
            var id: String
            var title: String?
            var duration: Int?
            var user: User?
            var artwork: Artwork?
        }
        var data: [Item]
    }

    static func searchAudius(_ query: String) async throws -> [Track] {
        var components = URLComponents(string: "https://api.audius.co/v1/tracks/search")!
        components.queryItems = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "app_name", value: "FoliaPlayer")
        ]
        let data = try await fetchSearchData(
            components.url!, serviceName: "Audius")
        let decoded: AudiusResponse
        do {
            decoded = try JSONDecoder().decode(AudiusResponse.self, from: data)
        } catch {
            throw PlatformError.message("Audius 返回的数据无法解析，请稍后再试。")
        }
        return decoded.data.map { item in
            Track(
                id: "audius-\(item.id)",
                title: item.title ?? "未知曲目",
                artist: item.user?.name ?? "未知歌手",
                album: nil,
                artworkURL: item.artwork?._1000x1000 ?? item.artwork?._480x480 ?? item.artwork?._150x150,
                artworkFileName: nil,
                streamURL: "https://api.audius.co/v1/tracks/\(item.id)/stream?app_name=FoliaPlayer",
                localFileName: nil,
                lyricsFileName: nil,
                duration: item.duration.map { Double($0) },
                source: "audius"
            )
        }
    }

    // MARK: - 歌词获取（平台歌词优先，LRCLIB 兜底，带内存缓存）

    /// 内存缓存，避免切回同一首时重复请求。平台曲目用 resolveKey 作键：
    /// 同一首歌在不同平台的歌词质量不同（逐字/行级/译文），
    /// 不能让先缓存的行级结果挡住另一平台的逐字结果；
    /// 无 resolveKey 的曲目用歌名|歌手|时长（秒取整）。
    private static var lyricsCache: [String: [LyricLine]] = [:]
    /// 兜底结果（平台行级回退 / LRCLIB）的过期时刻；
    /// 平台确定结果不设过期。兜底只短暂缓存，避免挡住
    /// 之后能拿到的逐字歌词。
    private static var lyricsCacheExpiry: [String: Date] = [:]
    private static var lyricsCacheOrder: [String] = []
    private static let lyricsCacheLimit = 100
    private static let lyricsFallbackTTL: TimeInterval = 600
    private static let lyricsCacheLock = NSLock()

    private static func cacheKey(for track: Track) -> String {
        if let resolveKey = track.resolveKey, !resolveKey.isEmpty {
            return resolveKey
        }
        return "\(track.title)|\(track.artist)|\(Int(min(max(track.duration ?? 0, 0), 86_400).rounded()))"
    }

    private static func cachedLyrics(forKey key: String) -> [LyricLine]? {
        lyricsCacheLock.lock()
        defer { lyricsCacheLock.unlock() }
        if let expiry = lyricsCacheExpiry[key], expiry <= Date() {
            lyricsCache.removeValue(forKey: key)
            lyricsCacheExpiry.removeValue(forKey: key)
            lyricsCacheOrder.removeAll { $0 == key }
            return nil
        }
        return lyricsCache[key]
    }

    /// definitive=true 为平台确定结果（逐字 / QQ 行级），长期缓存；
    /// false 为兜底结果，只缓存 lyricsFallbackTTL 秒。
    private static func storeLyrics(_ lines: [LyricLine], forKey key: String,
                                    definitive: Bool) {
        guard !lines.isEmpty else { return }
        lyricsCacheLock.lock()
        defer { lyricsCacheLock.unlock() }
        lyricsCache[key] = lines
        if definitive {
            lyricsCacheExpiry.removeValue(forKey: key)
        } else {
            lyricsCacheExpiry[key] = Date().addingTimeInterval(lyricsFallbackTTL)
        }
        lyricsCacheOrder.removeAll { $0 == key }
        lyricsCacheOrder.append(key)
        while lyricsCache.count > lyricsCacheLimit,
              let oldest = lyricsCacheOrder.first {
            lyricsCacheOrder.removeFirst()
            lyricsCache.removeValue(forKey: oldest)
            lyricsCacheExpiry.removeValue(forKey: oldest)
        }
    }

    /// 按曲目取歌词：平台曲目优先用平台自家歌词（与播放版本同源、
    /// 时间轴最准），失败回退 LRCLIB。网易优先逐字 YRC、酷狗走
    /// KRC 逐字通道，QQ 保持行级（QRC 解密未做，见下方 QQ 分支注释）。
    static func fetchLyrics(for track: Track) async -> [LyricLine] {
        // 直播电台无固定时间轴，歌词由电台当前曲目单独近似匹配，
        // 不走普通流水线（避免把电台名当歌名乱配）。
        if track.isLiveStream { return [] }
        let key = cacheKey(for: track)
        if let cached = cachedLyrics(forKey: key) {
            return cached
        }
        if let disk = diskCachedLyrics(forKey: key) {
            storeLyrics(disk, forKey: key, definitive: false)
            return disk
        }
        var lines: [LyricLine] = []
        var definitive = false
        // 歌词流水线（v1.7.0）：本地内嵌 SYLT 在 PlayerManager 先行；
        // 这里依次为 已登录平台自家逐字（网易 YRC/酷狗 KRC）
        // → AMLL TTML DB 逐字（按网易 ID）→ 平台行级
        // → 网易跨源匹配（先 AMLL 后网易自家）→ LRCLIB（逐字优先）。
        let platformResult = await fetchPlatformLyrics(for: track)
        if let platformResult = platformResult,
           WordLyricsParser.hasWordTiming(platformResult.lines) {
            lines = platformResult.lines
            definitive = true
        } else if let amll = await fetchAMLLLyrics(for: track),
                  WordLyricsParser.hasWordTiming(amll) {
            lines = amll
            definitive = true
        } else if let platformResult = platformResult,
                  !platformResult.lines.isEmpty,
                  track.resolveKey?.hasPrefix("fivesing:") != true {
            // 平台只有行级（QQ / 网易无 YRC）：先经跨源匹配 ID
            // 试 AMLL 逐字，拿不到再用平台行级（不乱配、门槛同跨源）
            if let matchedID = await matchedNetEaseSongID(for: track),
               let amll = await fetchAMLLLyrics(netEaseID: matchedID),
               WordLyricsParser.hasWordTiming(amll) {
                lines = amll
                definitive = true
            } else {
                lines = platformResult.lines
                definitive = platformResult.definitive
            }
        } else {
            // 免费源 / 自定义源 / 聚合搜索 / 5sing：先按清洗后的
            // 歌名+歌手匹配网易同名曲目，拿到 ID 后先取 AMLL 逐字，
            // 再取网易自家歌词，最后 LRCLIB 兜底。
            if let matchedID = await matchedNetEaseSongID(for: track) {
                if let amll = await fetchAMLLLyrics(netEaseID: matchedID),
                   WordLyricsParser.hasWordTiming(amll) {
                    lines = amll
                } else if let matched = await fetchNetEaseLyrics(
                    songID: matchedID)?.lines, !matched.isEmpty {
                    lines = matched
                }
            }
            if lines.isEmpty {
                lines = await fetchLRCLIBLyrics(
                    title: track.title, artist: track.artist,
                    album: track.album, duration: track.duration)
            }
            if lines.isEmpty, let platformResult = platformResult {
                // 5sing 静态歌词最后兜底（无时间轴也比空白好）
                lines = platformResult.lines
            }
            definitive = false
        }
        // 校验：末行时间明显超出曲目时长（>8 秒）说明匹配到了别的版本
        // （如加长版/现场版），整份弃用，避免越播越错位。
        if let duration = track.duration, duration > 0,
           let last = lines.last, last.time > duration + 8 {
            lines = []
        }
        storeLyrics(lines, forKey: key, definitive: definitive)
        if definitive || WordLyricsParser.hasWordTiming(lines) {
            diskStoreLyrics(lines, forKey: key)
        }
        return lines
    }

    // MARK: AMLL TTML DB（社区逐字歌词库，jsDelivr 静态分发，无 Key）

    /// 按曲目自带网易 ID 取 AMLL 逐字 TTML（仅网易曲目有直接映射；
    /// QQ 等平台经跨源匹配拿到网易 ID 后走下面重载）。
    private static func fetchAMLLLyrics(for track: Track) async -> [LyricLine]? {
        guard let resolveKey = track.resolveKey,
              resolveKey.hasPrefix("netease:") else { return nil }
        let songID = String(resolveKey.dropFirst("netease:".count))
        guard !songID.isEmpty, songID.allSatisfy({ $0.isNumber }) else {
            return nil
        }
        return await fetchAMLLLyrics(netEaseID: songID)
    }

    private static func fetchAMLLLyrics(netEaseID: String) async -> [LyricLine]? {
        guard netEaseID.allSatisfy({ $0.isNumber }), !netEaseID.isEmpty else {
            return nil
        }
        // jsDelivr 镜像优先，失败回退 GitHub raw；404 表示库中无此歌，静默跳过
        let bases = [
            "https://cdn.jsdelivr.net/gh/amll-dev/amll-ttml-db@main/ncm-lyrics/",
            "https://raw.githubusercontent.com/amll-dev/amll-ttml-db/main/ncm-lyrics/"
        ]
        for base in bases {
            guard let url = URL(string: base + netEaseID + ".ttml") else {
                continue
            }
            var request = URLRequest(url: url)
            request.timeoutInterval = 12
            request.setValue("FoliaPlayer/1.7.0 (personal music player)",
                             forHTTPHeaderField: "User-Agent")
            guard let (data, response) = try? await URLSession.shared.data(
                    for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  data.count <= 2 * 1024 * 1024,
                  let text = String(data: data, encoding: .utf8) else {
                continue
            }
            let lines = TTMLLyricsParser.parse(text)
            if !lines.isEmpty { return lines }
        }
        return nil
    }

    // MARK: 歌词磁盘缓存（LRCLIB/跨源结果跨启动复用，减请求、防限流）

    private struct CachedLyricWord: Codable {
        var text: String
        var start: Double
        var end: Double
    }
    private struct CachedLyricLine: Codable {
        var time: Double
        var text: String
        var endTime: Double?
        var words: [CachedLyricWord]
        var translation: String?
    }
    private struct CachedLyricsFile: Codable {
        var savedAt: Date
        var lines: [CachedLyricLine]
    }
    private static let diskCacheTTL: TimeInterval = 30 * 24 * 3600

    private static func diskCacheURL(forKey key: String) -> URL? {
        guard let caches = FileManager.default.urls(
            for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = caches.appendingPathComponent("lyrics-cache",
                                                isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        // FNV-1a 哈希作文件名（键含歌名等任意字符，不能直接作路径）
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return dir.appendingPathComponent(String(hash, radix: 16) + ".json")
    }

    private static func diskCachedLyrics(forKey key: String) -> [LyricLine]? {
        guard let url = diskCacheURL(forKey: key),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(
                CachedLyricsFile.self, from: data),
              Date().timeIntervalSince(file.savedAt) < diskCacheTTL,
              !file.lines.isEmpty else { return nil }
        return file.lines.map { line in
            LyricLine(time: line.time, text: line.text,
                      endTime: line.endTime,
                      words: line.words.map {
                          LyricWord(text: $0.text, start: $0.start, end: $0.end)
                      },
                      translation: line.translation)
        }
    }

    private static func diskStoreLyrics(_ lines: [LyricLine], forKey key: String) {
        guard let url = diskCacheURL(forKey: key) else { return }
        let file = CachedLyricsFile(
            savedAt: Date(),
            lines: lines.map { line in
                CachedLyricLine(
                    time: line.time, text: line.text, endTime: line.endTime,
                    words: line.words.map {
                        CachedLyricWord(text: $0.text, start: $0.start, end: $0.end)
                    },
                    translation: line.translation)
            })
        if let data = try? JSONEncoder().encode(file) {
            try? data.write(to: url, options: .atomic)
        }
    }

    /// 旧签名兼容入口（无专辑/时长/平台信息时用）。
    static func fetchLyrics(title: String, artist: String) async -> [LyricLine] {
        await fetchLRCLIBLyrics(title: title, artist: artist, album: nil, duration: nil)
    }

    // MARK: 平台歌词（网易 / 酷狗 / QQ 公开接口，用 resolveKey 解析 id）

    private struct NetEaseLyricResponse: Decodable {
        struct LRC: Decodable { var lyric: String? }
        var lrc: LRC?
        var tlyric: LRC?
        /// 逐字歌词（YRC）与逐字译文（ytlrc，行级 LRC 形状），
        /// 匿名请求可能不下发 yrc，缺失时无缝回退 lrc。
        var yrc: LRC?
        var ytlrc: LRC?
    }

    private struct QQLyricResponse: Decodable {
        var lyric: String?
    }

    /// 返回平台歌词及是否「确定结果」：网易逐字 / QQ 行级为确定，
    /// 网易行级回退为兜底（只短 TTL 缓存）。
    private static func fetchPlatformLyrics(
        for track: Track) async -> (lines: [LyricLine], definitive: Bool)? {
        guard let resolveKey = track.resolveKey else { return nil }
        let parts = resolveKey.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        let platform = parts[0]
        let payload = parts[1]

        if platform == "fivesing" {
            // 5sing 纯文本歌词静态展示（无时间轴，均匀排布）
            let ids = payload.split(separator: "|").map(String.init)
            guard let songID = ids.first else { return nil }
            let lines = await FiveSingService.lyrics(
                songID: songID,
                songType: ids.count > 1 ? ids[1] : "yc",
                duration: track.duration)
            return lines.isEmpty ? nil : (lines, true)
        }

        if platform == "netease" {
            return await fetchNetEaseLyrics(songID: payload)
        }

        if platform == "kugou" {
            return await fetchKugouLyrics(payload: payload,
                                          duration: track.duration)
        }

        if platform == "qq" {
            // QQ 逐字 QRC 的密文是非标准 3DES（密钥扩展与标准 3DES 不同），
            // CommonCrypto 解不了，本版不做 QRC 解密，QQ 保持行级歌词；
            // 明文解析器已就绪（WordLyricsParser 支持 QRC 形状），
            // 将来补上解密即可直接接入。
            // resolveKey 格式 qq:<mid>|<mediaMid>，歌词接口用 mid
            let mid = payload.split(separator: "|").first.map(String.init) ?? payload
            var components = URLComponents(
                string: "https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg")!
            components.queryItems = [
                URLQueryItem(name: "songmid", value: mid),
                URLQueryItem(name: "format", value: "json"),
                URLQueryItem(name: "nobase64", value: "1")
            ]
            guard let url = components.url else { return nil }
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
            request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
            guard let (data, _) = try? await URLSession.shared.data(for: request) else {
                return nil
            }
            // 正常返回 JSON；个别情况带 JSONP 包装，剥掉外层再解
            var jsonData = data
            if let text = String(data: data, encoding: .utf8),
               let start = text.firstIndex(of: "{"),
               let end = text.lastIndex(of: "}") {
                jsonData = Data(text[start...end].utf8)
            }
            guard let decoded = try? JSONDecoder().decode(QQLyricResponse.self, from: jsonData),
                  let text = decoded.lyric, !text.isEmpty else {
                return nil
            }
            let lines = LyricsParser.parse(text)
            // QQ 本就只有行级通道，这是该平台的确定结果
            return lines.isEmpty ? nil : (lines, true)
        }

        return nil
    }

    /// 网易歌词：优先 v1 接口的逐字 YRC（ytlrc 译文按行时间对应），
    /// 无 YRC（匿名请求可能不下发）回退同响应内的行级 lrc，
    /// v1 整体失败再退旧接口，保证逐字通道出问题时行级歌词不受影响。
    private static func fetchNetEaseLyrics(
        songID: String) async -> (lines: [LyricLine], definitive: Bool)? {
        // (接口路径, 查询参数)：先 v1 逐字，后旧版行级
        let attempts: [(String, [URLQueryItem])] = [
            ("https://music.163.com/api/song/lyric/v1", [
                URLQueryItem(name: "id", value: songID),
                URLQueryItem(name: "lv", value: "-1"),
                URLQueryItem(name: "kv", value: "-1"),
                URLQueryItem(name: "tv", value: "-1"),
                URLQueryItem(name: "rv", value: "-1"),
                URLQueryItem(name: "yv", value: "1")
            ]),
            ("https://music.163.com/api/song/lyric", [
                URLQueryItem(name: "id", value: songID),
                URLQueryItem(name: "lv", value: "1"),
                URLQueryItem(name: "kv", value: "1"),
                URLQueryItem(name: "tv", value: "-1")
            ])
        ]
        for (base, queryItems) in attempts {
            var components = URLComponents(string: base)!
            components.queryItems = queryItems
            guard let url = components.url else { continue }
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            request.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
            request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
            guard let (data, _) = try? await URLSession.shared.data(for: request),
                  let decoded = try? JSONDecoder().decode(
                    NetEaseLyricResponse.self, from: data) else {
                continue
            }
            // 译文：逐字译文 ytlrc 优先；ytlrc 为空或不可解析
            // （解析后无可用行）时回退行级 tlyric，不丢译文。
            var translations = decoded.ytlrc?.lyric.map {
                LyricsParser.parse($0)
            } ?? []
            if !translations.contains(where: { !$0.text.isEmpty && $0.text != "♪" }) {
                translations = decoded.tlyric?.lyric.map {
                    LyricsParser.parse($0)
                } ?? []
            }

            if let yrcText = decoded.yrc?.lyric, !yrcText.isEmpty {
                var lines = WordLyricsParser.parse(yrcText)
                // 逐字成功要求至少一行非间奏且带逐字时间；
                // 只有行头没有字标签的结果按行级回退处理。
                if WordLyricsParser.hasWordTiming(lines) {
                    WordLyricsParser.applyTranslations(translations, to: &lines)
                    return (lines, true)
                }
            }
            if let lrcText = decoded.lrc?.lyric, !lrcText.isEmpty {
                var lines = LyricsParser.parse(lrcText)
                if !lines.isEmpty {
                    WordLyricsParser.applyTranslations(translations, to: &lines)
                    // 行级兜底：短 TTL 缓存，之后仍有机会拿到逐字
                    return (lines, false)
                }
            }
            // 本次响应无可用歌词：继续尝试下一个接口
        }
        return nil
    }

    /// 酷狗逐字歌词（KRC）：先按 hash 查候选拿到 id/accesskey，
    /// 再下载 KRC 密文解密解析（解密见 KugouKRCDecoder，
    /// 译文在 KRC 的 [language:] 段内，解析时已填入）。
    /// resolveKey 格式 kugou:<hash>|<albumID>|<高品质hash>|<无损hash>|<albumAudioID>，
    /// 取首段 hash 与末段 albumAudioID（旧数据可能缺末段，按空处理）。
    private static func fetchKugouLyrics(
        payload: String,
        duration: Double?) async -> (lines: [LyricLine], definitive: Bool)? {
        let fields = payload.split(separator: "|",
                                   omittingEmptySubsequences: false).map(String.init)
        guard let hash = fields.first, !hash.isEmpty else { return nil }
        let albumAudioID = fields.count > 4 ? fields[4] : ""
        let durationMs = Int((min(max(duration ?? 0, 0), 86_400) * 1000).rounded())

        var searchComponents = URLComponents(string: "https://krcs.kugou.com/search")!
        searchComponents.queryItems = [
            URLQueryItem(name: "ver", value: "1"),
            URLQueryItem(name: "man", value: "no"),
            URLQueryItem(name: "client", value: "mobi"),
            URLQueryItem(name: "hash", value: hash),
            URLQueryItem(name: "duration", value: String(durationMs)),
            URLQueryItem(name: "album_audio_id", value: albumAudioID)
        ]
        guard let searchURL = searchComponents.url,
              let searchJSON = await fetchJSON(searchURL),
              let candidates = searchJSON["candidates"] as? [[String: Any]],
              let candidate = candidates.first,
              let candidateID = jsonString(candidate["id"]), !candidateID.isEmpty,
              let accessKey = jsonString(candidate["accesskey"]),
              !accessKey.isEmpty else {
            return nil
        }

        var downloadComponents = URLComponents(
            string: "https://lyrics.kugou.com/download")!
        downloadComponents.queryItems = [
            URLQueryItem(name: "ver", value: "1"),
            URLQueryItem(name: "client", value: "pc"),
            URLQueryItem(name: "id", value: candidateID),
            URLQueryItem(name: "accesskey", value: accessKey),
            URLQueryItem(name: "fmt", value: "krc"),
            URLQueryItem(name: "charset", value: "utf8")
        ]
        guard let downloadURL = downloadComponents.url,
              let downloadJSON = await fetchJSON(downloadURL),
              let content = downloadJSON["content"] as? String,
              !content.isEmpty,
              let text = KugouKRCDecoder.decodeText(base64Content: content) else {
            return nil
        }
        let lines = WordLyricsParser.parse(text)
        // KRC 逐字成功要求至少一行非间奏且带逐字时间；
        // 否则回退 LRCLIB 行级，不把无逐字的结果当逐字缓存。
        return WordLyricsParser.hasWordTiming(lines) ? (lines, true) : nil
    }


    // MARK: 按歌名+歌手匹配歌词（免费源 / 自定义源 / 聚合搜索曲目）

    /// 清洗歌名：去掉括号备注（Live/Remix/原唱…）、feat. 尾巴、
    /// 文件扩展名与下划线，提高跨平台匹配率。
    static func cleanedLyricTitle(_ raw: String) -> String {
        var title = raw
        for ext in [".mp3", ".flac", ".m4a", ".wav", ".ogg"] {
            if title.lowercased().hasSuffix(ext) {
                title = String(title.dropLast(ext.count))
            }
        }
        title = title.replacingOccurrences(of: "_", with: " ")
        for bracket in ["《", "》", "〈", "〉", "「", "」"] {
            title = title.replacingOccurrences(of: bracket, with: "")
        }
        // 去掉成对括号段：(...)（...）[...]【...】
        let pairs: [(Character, Character)] = [
            ("(", ")"), ("（", "）"), ("[", "]"), ("【", "】")
        ]
        for (open, close) in pairs {
            while let start = title.firstIndex(of: open),
                  let end = title[start...].firstIndex(of: close) {
                title.removeSubrange(start...end)
            }
        }
        // 去掉 feat./ft. 及其后内容、以及 " - " 后的版本备注
        for marker in [" feat.", " feat ", " ft.", " featuring "] {
            if let range = title.range(of: marker, options: .caseInsensitive) {
                title = String(title[..<range.lowerBound])
                break
            }
        }
        if let dash = title.range(of: " - ") {
            title = String(title[..<dash.lowerBound])
        }
        return title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 清洗歌手：只取第一位，滤掉「未知歌手」类占位。
    static func cleanedLyricArtist(_ raw: String) -> String {
        let separators = CharacterSet(charactersIn: "/,、&")
        var artist = raw.components(separatedBy: separators).first ?? raw
        for marker in [" feat.", " ft."] {
            if let range = artist.range(of: marker, options: .caseInsensitive) {
                artist = String(artist[..<range.lowerBound])
                break
            }
        }
        artist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        if artist.isEmpty || artist.contains("未知") { return "" }
        return artist
    }

    /// 归一化比对键：小写、只留字母数字（含中文），去空格标点。
    private static func normalizedMatchKey(_ text: String) -> String {
        let scalars = text.lowercased().unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0)
        }
        return String(String.UnicodeScalarView(scalars))
    }

    private struct NetEaseSearchResponse: Decodable {
        struct Song: Decodable {
            struct Artist: Decodable { var name: String? }
            var id: Int
            var name: String?
            var ar: [Artist]?
            var dt: Int?
        }
        struct Result: Decodable { var songs: [Song]? }
        var result: Result?
    }

    /// 网易公开搜索（cloudsearch/pc，匿名可达）按歌名+歌手找同名曲目，
    /// 打分选最像的一首（歌名归一化相等/包含、歌手命中、时长接近），
    /// 达不到门槛宁可无歌词也不给错歌词；返回命中曲目 ID，调用方先取 AMLL 逐字、再取网易自家歌词。
    private static func matchedNetEaseSongID(
        for track: Track) async -> String? {
        let title = cleanedLyricTitle(track.title)
        let artist = cleanedLyricArtist(track.artist)
        guard !title.isEmpty else { return nil }
        let titleKey = normalizedMatchKey(title)
        let artistKey = normalizedMatchKey(artist)
        guard !titleKey.isEmpty else { return nil }

        var queries = [artist.isEmpty ? title : "\(title) \(artist)"]
        if !artist.isEmpty { queries.append(title) }

        var bestID: Int? = nil
        var bestScore = 0
        for query in queries {
            var components = URLComponents(
                string: "https://music.163.com/api/cloudsearch/pc")!
            components.queryItems = [
                URLQueryItem(name: "s", value: query),
                URLQueryItem(name: "type", value: "1"),
                URLQueryItem(name: "offset", value: "0"),
                URLQueryItem(name: "limit", value: "10")
            ]
            guard let url = components.url else { continue }
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            request.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
            request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
            guard let (data, _) = try? await URLSession.shared.data(for: request),
                  let decoded = try? JSONDecoder().decode(
                    NetEaseSearchResponse.self, from: data),
                  let songs = decoded.result?.songs else {
                continue
            }
            for song in songs {
                let songTitleKey = normalizedMatchKey(
                    cleanedLyricTitle(song.name ?? ""))
                guard !songTitleKey.isEmpty else { continue }
                var score = 0
                if songTitleKey == titleKey {
                    score += 100
                } else if songTitleKey.contains(titleKey)
                            || titleKey.contains(songTitleKey) {
                    score += 60
                } else {
                    continue
                }
                if !artistKey.isEmpty {
                    let names = (song.ar ?? []).compactMap { $0.name }
                    let hit = names.contains {
                        let key = normalizedMatchKey($0)
                        return !key.isEmpty
                            && (key == artistKey || key.contains(artistKey)
                                || artistKey.contains(key))
                    }
                    if hit { score += 50 }
                }
                if let duration = track.duration, duration > 0,
                   let dt = song.dt, dt > 0 {
                    let diff = abs(Double(dt) / 1000.0 - duration)
                    if diff > 45 {
                        // 时长差太多多半是别的版本，歌词会对不上。
                        // 45 秒内放行：翻唱/伴奏版（如 5sing）与原唱
                        // 时长常差几十秒，歌词仍是同一首。
                        continue
                    }
                    score += max(0, 25 - Int(diff))
                }
                if score > bestScore {
                    bestScore = score
                    bestID = song.id
                }
            }
            // 第一轮（歌名+歌手）已有强匹配就不再只用歌名搜
            if bestScore >= 150 { break }
        }
        // 门槛：歌名相等(100) 或包含(60)+歌手命中(50) 起步，
        // 避免把同名不同歌的歌词安到这首上。
        guard let songID = bestID, bestScore >= 100 else { return nil }
        return String(songID)
    }

    /// GET 并解析为 JSON 字典；失败返回 nil（歌词通道一律静默回退）。
    private static func fetchJSON(_ url: URL) async -> [String: Any]? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let object = try? JSONSerialization.jsonObject(with: data) else {
            return nil
        }
        return object as? [String: Any]
    }

    /// JSON 字段宽容取字符串：酷狗候选 id 可能是字符串也可能是数字。
    private static func jsonString(_ value: Any?) -> String? {
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    // MARK: LRCLIB

    private struct LRCLIBResponse: Decodable {
        var syncedLyrics: String?
        var plainLyrics: String?
        var duration: Double?
        /// 是否带逐字同步（lyricsfile YAML 内含 words 时间轴）
        var hasWordSync: Bool?
        var lyricsfile: String?
    }

    /// LRCLIB lyricsfile（YAML）逐字解析：只取 lines 段的
    /// text/start_ms/end_ms 与 words 的 text/start_ms（词尾取下一词
    /// 起始或行尾）。手写行解析，不引 YAML 库；形状不符返回空，
    /// 调用方回退 syncedLyrics 行级。
    private static func parseLRCLIBWordLyrics(_ yaml: String) -> [LyricLine] {
        var lines: [LyricLine] = []
        var inLines = false
        var currentText: String? = nil
        var currentStartMs: Double? = nil
        var currentEndMs: Double? = nil
        var currentWords: [(text: String, startMs: Double)] = []
        var pendingWordText: String? = nil

        func flush() {
            guard let text = currentText, let startMs = currentStartMs else {
                return
            }
            let lineEnd = (currentEndMs ?? startMs) / 1000.0
            var words: [LyricWord] = []
            for (index, word) in currentWords.enumerated() {
                let start = word.startMs / 1000.0
                let end = index + 1 < currentWords.count
                    ? currentWords[index + 1].startMs / 1000.0
                    : max(lineEnd, start)
                if !word.text.isEmpty {
                    words.append(LyricWord(text: word.text, start: start,
                                           end: max(end, start)))
                }
            }
            let display = text.trimmingCharacters(in: .whitespaces)
            lines.append(LyricLine(
                time: startMs / 1000.0,
                text: display.isEmpty ? "♪" : display,
                endTime: currentEndMs.map { $0 / 1000.0 },
                words: display.isEmpty ? [] : words))
        }

        for rawLine in yaml.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed == "lines:" { inLines = true; continue }
            guard inLines else { continue }
            if trimmed.hasPrefix("- text:") {
                // 词条目缩进更深：以原始行前导空格数区分行/词
                let indent = rawLine.prefix(while: { $0 == " " }).count
                let value = yamlScalar(String(trimmed.dropFirst("- text:".count)))
                if indent == 0 {
                    flush()
                    currentText = value
                    currentStartMs = nil
                    currentEndMs = nil
                    currentWords = []
                    pendingWordText = nil
                } else {
                    pendingWordText = value
                }
            } else if trimmed.hasPrefix("start_ms:") {
                let value = Double(trimmed.dropFirst("start_ms:".count)
                    .trimmingCharacters(in: .whitespaces))
                if let pending = pendingWordText, let value = value {
                    currentWords.append((text: pending, startMs: value))
                    pendingWordText = nil
                } else if currentStartMs == nil {
                    currentStartMs = value
                }
            } else if trimmed.hasPrefix("end_ms:"), currentEndMs == nil,
                      pendingWordText == nil, currentWords.isEmpty {
                currentEndMs = Double(trimmed.dropFirst("end_ms:".count)
                    .trimmingCharacters(in: .whitespaces))
            }
        }
        flush()
        var result: [LyricLine] = []
        for line in lines.sorted(by: { $0.time < $1.time }) {
            if line.text == "♪", result.last?.text == "♪" { continue }
            result.append(line)
        }
        return WordLyricsParser.hasWordTiming(result) ? result : []
    }

    /// YAML 标量去引号（单引号内 '' 转义、双引号简单处理）。
    private static func yamlScalar(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespaces)
        if value.count >= 2, value.hasPrefix("'"), value.hasSuffix("'") {
            value = String(value.dropFirst().dropLast())
                .replacingOccurrences(of: "''", with: "'")
        } else if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
            value = String(value.dropFirst().dropLast())
        }
        return value
    }

    /// LRCLIB 单条结果转歌词行：逐字优先（hasWordSync + lyricsfile），
    /// 其次逐行 syncedLyrics。
    private static func lrclibLines(_ item: LRCLIBResponse) -> [LyricLine] {
        if item.hasWordSync == true, let file = item.lyricsfile,
           !file.isEmpty {
            let wordLines = parseLRCLIBWordLyrics(file)
            if !wordLines.isEmpty { return wordLines }
        }
        if let synced = item.syncedLyrics, !synced.isEmpty {
            return LyricsParser.parse(synced)
        }
        return []
    }

    /// LRCLIB 要求带可识别的 User-Agent，统一走这里。
    private static func lrclibData(_ url: URL) async throws -> (Data, URLResponse) {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("FoliaPlayer/1.7.0 (personal music player; https://github.com/vipmystyle/FoliaPlayer)",
                         forHTTPHeaderField: "User-Agent")
        return try await URLSession.shared.data(for: request)
    }

    private static func fetchLRCLIBLyrics(title: String, artist: String,
                                          album: String?, duration: Double?) async -> [LyricLine] {
        // 用清洗后的歌名/歌手匹配（去括号备注、feat. 等杂质）
        let title = cleanedLyricTitle(title)
        let artist = cleanedLyricArtist(artist)
        guard !title.isEmpty else { return [] }
        // 先精确匹配：带 album_name + duration，LRCLIB 按时长挑对版本
        var components = URLComponents(string: "https://lrclib.net/api/get")!
        var queryItems = [
            URLQueryItem(name: "track_name", value: title),
            URLQueryItem(name: "artist_name", value: artist)
        ]
        if let album = album, !album.isEmpty {
            queryItems.append(URLQueryItem(name: "album_name", value: album))
        }
        if let duration = duration, duration > 0 {
            queryItems.append(URLQueryItem(name: "duration", value: String(Int(min(duration, 86_400).rounded()))))
        }
        components.queryItems = queryItems
        if let url = components.url,
           let (data, response) = try? await lrclibData(url),
           (response as? HTTPURLResponse)?.statusCode == 200,
           let decoded = try? JSONDecoder().decode(LRCLIBResponse.self, from: data) {
            // 时长 ±2 秒校验：差太多说明是别的版本，宁可走搜索再挑
            let durationOK: Bool
            if let duration = duration, duration > 0,
               let itemDuration = decoded.duration, itemDuration > 0 {
                durationOK = abs(itemDuration - duration) <= 2
            } else {
                durationOK = true
            }
            if durationOK {
                let lines = lrclibLines(decoded)
                if !lines.isEmpty { return lines }
            }
        }

        // 精确匹配 404 / 无同步歌词：走搜索，按时长差最小选一条
        var searchComponents = URLComponents(string: "https://lrclib.net/api/search")!
        searchComponents.queryItems = artist.isEmpty
            ? [URLQueryItem(name: "q", value: title)]
            : [
                URLQueryItem(name: "track_name", value: title),
                URLQueryItem(name: "artist_name", value: artist)
            ]
        guard let searchURL = searchComponents.url,
              let (data, response) = try? await lrclibData(searchURL),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let results = try? JSONDecoder().decode([LRCLIBResponse].self, from: data) else {
            return []
        }
        var candidates = results.filter {
            !($0.syncedLyrics ?? "").isEmpty
                || ($0.hasWordSync == true && !($0.lyricsfile ?? "").isEmpty)
        }
        guard !candidates.isEmpty else { return [] }
        if let duration = duration, duration > 0 {
            // 时长 ±2 秒校验防错版；全被滤掉时放宽到最接近的一条
            // 且差不超过 8 秒（翻唱/伴奏时长差），再远宁可无歌词。
            let strict = candidates.filter {
                abs(($0.duration ?? -999) - duration) <= 2
            }
            if !strict.isEmpty {
                candidates = strict
            } else if let nearest = candidates.min(by: {
                abs(($0.duration ?? 0) - duration)
                    < abs(($1.duration ?? 0) - duration)
            }), abs((nearest.duration ?? 0) - duration) <= 8 {
                candidates = [nearest]
            } else {
                return []
            }
        }
        // 逐字优先，其次时长最接近
        let sorted = candidates.sorted { a, b in
            let aWord = a.hasWordSync == true
            let bWord = b.hasWordSync == true
            if aWord != bWord { return aWord }
            if let duration = duration, duration > 0 {
                return abs((a.duration ?? 0) - duration)
                    < abs((b.duration ?? 0) - duration)
            }
            return false
        }
        for candidate in sorted {
            let lines = lrclibLines(candidate)
            if !lines.isEmpty { return lines }
        }
        return []
    }
}

enum LyricsParser {
    /// 解析 LRC 文本，兼容：
    /// - 一行多个时间标签 "[00:01.00][00:05.00]歌词"
    /// - "[mm:ss:xx]" 冒号厘秒、"[hh:mm:ss.xx]"、标签内空格、行首空白/BOM
    /// - "[offset:±毫秒]" 全局偏移：约定 effective = tag - offset/1000
    ///   （offset 为正表示歌词整体提前，即每行实际时间减去 offset）
    /// - 逐字标签 "<mm:ss.xx>" 剥离，只保留整行文本
    /// - 空行保留为间奏行 "♪"（连续空行只保留一个，避免刷屏）
    static func parse(_ text: String) -> [LyricLine] {
        // 去掉文件头 BOM
        var source = text
        if source.hasPrefix("\u{FEFF}") {
            source.removeFirst()
        }

        var offsetSeconds: Double = 0
        var rawLines: [(time: Double, text: String)] = []

        for rawLine in source.components(separatedBy: .newlines) {
            // 行首空白不影响标签识别
            var rest = String(rawLine.drop(while: { $0 == " " || $0 == "\t" || $0 == "\u{FEFF}" }))
            var times: [Double] = []
            while rest.hasPrefix("[") {
                guard let close = rest.firstIndex(of: "]") else { break }
                let tag = String(rest[rest.index(after: rest.startIndex)..<close])
                    .trimmingCharacters(in: .whitespaces)
                if tag.lowercased().hasPrefix("offset:") {
                    let valueText = tag.dropFirst("offset:".count)
                        .trimmingCharacters(in: .whitespaces)
                    // inf / 超大 offset 钳制到 ±1 小时，防整份歌词错位
                    if let value = Double(valueText), value.isFinite {
                        offsetSeconds = min(max(value, -3_600_000), 3_600_000) / 1000.0
                    }
                } else if let t = parseTimeTag(tag) {
                    times.append(t)
                }
                // [ti:]、[ar:] 等元信息标签直接忽略
                rest = String(rest[rest.index(after: close)...])
            }
            guard !times.isEmpty else { continue }
            let lyric = stripWordTags(rest).trimmingCharacters(in: .whitespaces)
            for t in times {
                rawLines.append((time: t, text: lyric))
            }
        }

        // 应用 offset 并排序；空文本转间奏行，连续间奏只留一个
        var lines: [LyricLine] = []
        for item in rawLines.sorted(by: { $0.time < $1.time }) {
            let effective = max(0, item.time - offsetSeconds)
            let displayText = item.text.isEmpty ? "♪" : item.text
            if displayText == "♪", lines.last?.text == "♪" {
                continue
            }
            lines.append(LyricLine(time: effective, text: displayText))
        }
        return lines
    }

    /// 剥离逐字时间标签，如 "<00:12.34>字<00:12.56>字" -> "字字"。
    private static func stripWordTags(_ text: String) -> String {
        guard text.contains("<") else { return text }
        guard let regex = try? NSRegularExpression(
            pattern: "<\\d+:\\d+(?:[.:]\\d+)?>") else {
            return text
        }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
    }

    private static func parseTimeTag(_ tag: String) -> Double? {
        // 标签内空格（如 "[00: 12.34]"）先去掉
        let compact = tag.replacingOccurrences(of: " ", with: "")
        let parts = compact.split(separator: ":").map(String.init)
        let result: Double?
        if parts.count == 2 {
            // mm:ss 或 mm:ss.xx
            if let minutes = Double(parts[0]),
               let seconds = parseSeconds(parts[1]) {
                result = minutes * 60 + seconds
            } else {
                result = nil
            }
        } else if parts.count == 3 {
            if parts[2].contains(".") {
                // hh:mm:ss.xx
                if let hours = Double(parts[0]),
                   let minutes = Double(parts[1]),
                   let seconds = parseSeconds(parts[2]) {
                    result = hours * 3600 + minutes * 60 + seconds
                } else {
                    result = nil
                }
            } else {
                // mm:ss:xx 冒号厘秒（xx 按位数换算：2 位为厘秒，3 位为毫秒）
                if let minutes = Double(parts[0]),
                   let seconds = Double(parts[1]),
                   let fractionValue = Double(parts[2]) {
                    let fraction = fractionValue / pow(10.0, Double(parts[2].count))
                    result = minutes * 60 + seconds + fraction
                } else {
                    result = nil
                }
            }
        } else {
            result = nil
        }
        // inf / NaN / 负数 / 超过 24 小时的异常时间一律丢弃该标签
        guard let result = result, result.isFinite,
              result >= 0, result <= 86_400 else { return nil }
        return result
    }

    /// 解析 "ss" / "ss.xx" / "ss.xxx"。
    private static func parseSeconds(_ text: String) -> Double? {
        let secParts = text.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard let first = secParts.first, !first.isEmpty,
              let seconds = Double(first) else { return nil }
        var fraction = 0.0
        if secParts.count > 1 {
            let digits = secParts[1]
            if digits.isEmpty { return seconds }
            guard let value = Double(digits) else { return nil }
            fraction = value / pow(10.0, Double(digits.count))
        }
        return seconds + fraction
    }
}
