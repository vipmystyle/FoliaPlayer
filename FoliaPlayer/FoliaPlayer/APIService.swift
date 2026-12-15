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
                source: "apple"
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

    // MARK: - LRCLIB synced lyrics

    private struct LRCLIBResponse: Decodable {
        var syncedLyrics: String?
        var plainLyrics: String?
    }

    static func fetchLyrics(title: String, artist: String) async -> [LyricLine] {
        var components = URLComponents(string: "https://lrclib.net/api/get")!
        components.queryItems = [
            URLQueryItem(name: "track_name", value: title),
            URLQueryItem(name: "artist_name", value: artist)
        ]
        guard let url = components.url,
              let (data, _) = try? await URLSession.shared.data(from: url),
              let decoded = try? JSONDecoder().decode(LRCLIBResponse.self, from: data),
              let synced = decoded.syncedLyrics else {
            return []
        }
        return LyricsParser.parse(synced)
    }
}

enum LyricsParser {
    /// Parses LRC text like "[01:23.45]lyric" (multiple time tags per line supported).
    static func parse(_ text: String) -> [LyricLine] {
        var lines: [LyricLine] = []
        for rawLine in text.components(separatedBy: .newlines) {
            var rest = rawLine
            var times: [Double] = []
            while rest.hasPrefix("[") {
                guard let close = rest.firstIndex(of: "]") else { break }
                let tag = String(rest[rest.index(after: rest.startIndex)..<close])
                if let t = parseTimeTag(tag) {
                    times.append(t)
                }
                rest = String(rest[rest.index(after: close)...])
            }
            let lyric = rest.trimmingCharacters(in: .whitespaces)
            for t in times where !lyric.isEmpty {
                lines.append(LyricLine(time: t, text: lyric))
            }
        }
        return lines.sorted { $0.time < $1.time }
    }

    private static func parseTimeTag(_ tag: String) -> Double? {
        let parts = tag.split(separator: ":")
        guard parts.count == 2, let minutes = Double(parts[0]) else { return nil }
        let secParts = parts[1].split(separator: ".")
        guard let seconds = Double(secParts[0]) else { return nil }
        var fraction = 0.0
        if secParts.count > 1 {
            let digits = String(secParts[1])
            if let value = Double(digits) {
                fraction = value / pow(10.0, Double(digits.count))
            }
        }
        return minutes * 60 + seconds + fraction
    }
}
