import Foundation

enum APIService {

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
        let (data, _) = try await URLSession.shared.data(from: components.url!)
        let decoded = try JSONDecoder().decode(ITunesResponse.self, from: data)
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
        let (data, _) = try await URLSession.shared.data(from: components.url!)
        let decoded = try JSONDecoder().decode(AudiusResponse.self, from: data)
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

    /// 内存缓存：key = 歌名|歌手|时长（秒取整），避免切回同一首时重复请求。
    private static var lyricsCache: [String: [LyricLine]] = [:]
    private static let lyricsCacheLock = NSLock()

    private static func cacheKey(title: String, artist: String, duration: Double?) -> String {
        "\(title)|\(artist)|\(Int((duration ?? 0).rounded()))"
    }

    private static func cachedLyrics(forKey key: String) -> [LyricLine]? {
        lyricsCacheLock.lock()
        defer { lyricsCacheLock.unlock() }
        return lyricsCache[key]
    }

    private static func storeLyrics(_ lines: [LyricLine], forKey key: String) {
        guard !lines.isEmpty else { return }
        lyricsCacheLock.lock()
        defer { lyricsCacheLock.unlock() }
        lyricsCache[key] = lines
    }

    /// 按曲目取歌词：网易/QQ 平台曲目优先用平台自家歌词（与播放版本同源、
    /// 时间轴最准），失败回退 LRCLIB。酷狗歌词需先按 hash 查候选再下载，
    /// 较复杂，暂跳过，直接走 LRCLIB。
    static func fetchLyrics(for track: Track) async -> [LyricLine] {
        let key = cacheKey(title: track.title, artist: track.artist, duration: track.duration)
        if let cached = cachedLyrics(forKey: key) {
            return cached
        }
        var lines: [LyricLine] = []
        if let platformLines = await fetchPlatformLyrics(for: track), !platformLines.isEmpty {
            lines = platformLines
        } else {
            lines = await fetchLRCLIBLyrics(title: track.title, artist: track.artist,
                                            album: track.album, duration: track.duration)
        }
        // 校验：末行时间明显超出曲目时长（>8 秒）说明匹配到了别的版本
        // （如加长版/现场版），整份弃用，避免越播越错位。
        // 注：只判「超出」，不判「末行离结尾远」——很多歌尾奏长，
        // 末行歌词离结尾 20 秒以上很正常，不能因此丢弃正确歌词。
        if let duration = track.duration, duration > 0,
           let last = lines.last, last.time > duration + 8 {
            lines = []
        }
        storeLyrics(lines, forKey: key)
        return lines
    }

    /// 旧签名兼容入口（无专辑/时长/平台信息时用）。
    static func fetchLyrics(title: String, artist: String) async -> [LyricLine] {
        await fetchLRCLIBLyrics(title: title, artist: artist, album: nil, duration: nil)
    }

    // MARK: 平台歌词（网易 / QQ 公开接口，用 resolveKey 解析 id）

    private struct NetEaseLyricResponse: Decodable {
        struct LRC: Decodable { var lyric: String? }
        var lrc: LRC?
    }

    private struct QQLyricResponse: Decodable {
        var lyric: String?
    }

    private static func fetchPlatformLyrics(for track: Track) async -> [LyricLine]? {
        guard let resolveKey = track.resolveKey else { return nil }
        let parts = resolveKey.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        let platform = parts[0]
        let payload = parts[1]

        if platform == "netease" {
            var components = URLComponents(string: "https://music.163.com/api/song/lyric")!
            components.queryItems = [
                URLQueryItem(name: "id", value: payload),
                URLQueryItem(name: "lv", value: "1"),
                URLQueryItem(name: "kv", value: "1"),
                URLQueryItem(name: "tv", value: "-1")
            ]
            guard let url = components.url else { return nil }
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            request.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
            request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
            guard let (data, _) = try? await URLSession.shared.data(for: request),
                  let decoded = try? JSONDecoder().decode(NetEaseLyricResponse.self, from: data),
                  let text = decoded.lrc?.lyric, !text.isEmpty else {
                return nil
            }
            let lines = LyricsParser.parse(text)
            return lines.isEmpty ? nil : lines
        }

        if platform == "qq" {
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
            return lines.isEmpty ? nil : lines
        }

        return nil
    }

    // MARK: LRCLIB

    private struct LRCLIBResponse: Decodable {
        var syncedLyrics: String?
        var plainLyrics: String?
        var duration: Double?
    }

    private static func fetchLRCLIBLyrics(title: String, artist: String,
                                          album: String?, duration: Double?) async -> [LyricLine] {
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
            queryItems.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded()))))
        }
        components.queryItems = queryItems
        if let url = components.url,
           let (data, response) = try? await URLSession.shared.data(from: url),
           (response as? HTTPURLResponse)?.statusCode == 200,
           let decoded = try? JSONDecoder().decode(LRCLIBResponse.self, from: data),
           let synced = decoded.syncedLyrics, !synced.isEmpty {
            let lines = LyricsParser.parse(synced)
            if !lines.isEmpty { return lines }
        }

        // 精确匹配 404 / 无同步歌词：走搜索，按时长差最小选一条
        var searchComponents = URLComponents(string: "https://lrclib.net/api/search")!
        searchComponents.queryItems = [
            URLQueryItem(name: "track_name", value: title),
            URLQueryItem(name: "artist_name", value: artist)
        ]
        guard let searchURL = searchComponents.url,
              let (data, response) = try? await URLSession.shared.data(from: searchURL),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let results = try? JSONDecoder().decode([LRCLIBResponse].self, from: data) else {
            return []
        }
        let candidates = results.filter { !($0.syncedLyrics ?? "").isEmpty }
        guard !candidates.isEmpty else { return [] }
        let best: LRCLIBResponse
        if let duration = duration, duration > 0 {
            best = candidates.min(by: {
                abs(($0.duration ?? 0) - duration) < abs(($1.duration ?? 0) - duration)
            }) ?? candidates[0]
        } else {
            best = candidates[0]
        }
        guard let synced = best.syncedLyrics else { return [] }
        return LyricsParser.parse(synced)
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
                    if let value = Double(valueText) {
                        offsetSeconds = value / 1000.0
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
        if parts.count == 2 {
            // mm:ss 或 mm:ss.xx
            guard let minutes = Double(parts[0]),
                  let seconds = parseSeconds(parts[1]) else { return nil }
            return minutes * 60 + seconds
        }
        if parts.count == 3 {
            if parts[2].contains(".") {
                // hh:mm:ss.xx
                guard let hours = Double(parts[0]),
                      let minutes = Double(parts[1]),
                      let seconds = parseSeconds(parts[2]) else { return nil }
                return hours * 3600 + minutes * 60 + seconds
            }
            // mm:ss:xx 冒号厘秒（xx 按位数换算：2 位为厘秒，3 位为毫秒）
            guard let minutes = Double(parts[0]),
                  let seconds = Double(parts[1]),
                  let fractionValue = Double(parts[2]) else { return nil }
            let fraction = fractionValue / pow(10.0, Double(parts[2].count))
            return minutes * 60 + seconds + fraction
        }
        return nil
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
