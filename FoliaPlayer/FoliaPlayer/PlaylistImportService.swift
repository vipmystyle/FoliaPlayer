import Foundation

/// 公开歌单导入：网易云 / QQ / 酷狗 / 咪咕 / Bilibili。
/// 只读公开歌单的曲目列表，不登录账号、不保存 Cookie、不抓会员音频；
/// 播放走跨平台匹配（Apple 试听 / Audius 全曲 / 本地文件）。
/// 接口失败时 UI 会引导改用手动粘贴曲目列表。
enum PlaylistImportService {

    static func importPlaylist(platform: PlatformKind, linkOrID: String) async throws -> ImportedPlaylist {
        let input = linkOrID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else {
            throw PlatformError.message("请先粘贴公开歌单链接或歌单 ID。")
        }
        switch platform {
        case .netease: return try await importNetEase(input)
        case .qq: return try await importQQ(input)
        case .kugou: return try await importKugou(input)
        case .migu: return try await importMigu(input)
        case .bilibili: return try await importBilibili(input)
        default:
            throw PlatformError.message("\(platform.name) 不支持链接导入，请用手动粘贴曲目列表。")
        }
    }

    // MARK: - ID 提取

    /// 从链接中提取数字 ID（id= / playlist/123 / 纯数字）。
    static func extractNumericID(from text: String) -> String? {
        if text.allSatisfy({ $0.isNumber }) { return text }
        for marker in ["id=", "playlist/", "specialid=", "disstid=", "media_id=", "fid=", "listid="] {
            if let range = text.range(of: marker) {
                let digits = text[range.upperBound...].prefix { $0.isNumber }
                if !digits.isEmpty { return String(digits) }
            }
        }
        // 兜底：取链接里最长的一串数字
        var best = ""
        var current = ""
        for ch in text {
            if ch.isNumber {
                current.append(ch)
            } else {
                if current.count > best.count { best = current }
                current = ""
            }
        }
        if current.count > best.count { best = current }
        return best.count >= 5 ? best : nil
    }

    // MARK: - 网易云音乐（公开歌单）

    private struct NetEaseResponse: Decodable {
        struct Result: Decodable {
            struct Song: Decodable {
                struct Artist: Decodable { var name: String? }
                struct Album: Decodable { var name: String?; var picUrl: String? }
                var id: Int64?
                var name: String?
                var artists: [Artist]?
                var album: Album?
                var duration: Int?
            }
            var name: String?
            var tracks: [Song]?
        }
        var result: Result?
        var code: Int?
    }

    private static func importNetEase(_ input: String) async throws -> ImportedPlaylist {
        guard let id = extractNumericID(from: input) else {
            throw PlatformError.message("没能从链接里识别出网易云歌单 ID，请粘贴完整分享链接。")
        }
        guard let url = URL(string: "https://music.163.com/api/playlist/detail?id=\(id)") else {
            throw PlatformError.message("链接无效。")
        }
        let decoded: NetEaseResponse
        do {
            decoded = try await PlatformHTTP.getJSON(NetEaseResponse.self, url: url, headers: [
                "Referer": "https://music.163.com",
                "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15"
            ])
        } catch {
            throw PlatformError.message("网易云公开歌单读取失败（歌单可能非公开或接口变动）。可改用下方手动粘贴曲目列表导入。")
        }
        let songs = decoded.result?.tracks ?? []
        guard !songs.isEmpty else {
            throw PlatformError.emptyResult("这个网易云歌单没有读到曲目（可能非公开）。可改用手动粘贴导入。")
        }
        let tracks = songs.compactMap { song -> Track? in
            guard let name = song.name else { return nil }
            return Track(
                id: "netease-\(song.id.map { String($0) } ?? name)",
                title: name,
                artist: song.artists?.compactMap { $0.name }.joined(separator: " / ") ?? "未知歌手",
                album: song.album?.name,
                artworkURL: song.album?.picUrl,
                duration: song.duration.map { Double($0) / 1000.0 },
                source: "netease",
                externalURL: song.id.map { "https://music.163.com/song?id=\($0)" }
            )
        }
        return ImportedPlaylist(
            id: "netease-playlist-\(id)",
            platform: PlatformKind.netease.rawValue,
            title: decoded.result?.name ?? "网易云歌单 \(id)",
            sourceDescription: "网易云公开歌单 ID \(id)",
            tracks: tracks,
            importedAt: Date()
        )
    }

    // MARK: - QQ 音乐（公开歌单）

    private struct QQResponse: Decodable {
        struct CD: Decodable {
            struct Song: Decodable {
                struct Singer: Decodable { var name: String? }
                var songid: Int64?
                var songmid: String?
                var songname: String?
                var name: String?
                var singer: [Singer]?
                var albumname: String?
                var albummid: String?
                var interval: Int?
            }
            var dissname: String?
            var songlist: [Song]?
        }
        var cdlist: [CD]?
        var code: Int?
    }

    private static func importQQ(_ input: String) async throws -> ImportedPlaylist {
        guard let id = extractNumericID(from: input) else {
            throw PlatformError.message("没能从链接里识别出 QQ 音乐歌单 ID，请粘贴完整分享链接。")
        }
        var components = URLComponents(string: "https://c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg")!
        components.queryItems = [
            URLQueryItem(name: "type", value: "1"),
            URLQueryItem(name: "json", value: "1"),
            URLQueryItem(name: "utf8", value: "1"),
            URLQueryItem(name: "onlysong", value: "0"),
            URLQueryItem(name: "new_format", value: "1"),
            URLQueryItem(name: "disstid", value: id),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "g_tk", value: "5381"),
            URLQueryItem(name: "loginUin", value: "0"),
            URLQueryItem(name: "hostUin", value: "0"),
            URLQueryItem(name: "inCharset", value: "utf8"),
            URLQueryItem(name: "outCharset", value: "utf-8"),
            URLQueryItem(name: "notice", value: "0"),
            URLQueryItem(name: "platform", value: "yqq.json"),
            URLQueryItem(name: "needNewCode", value: "0")
        ]
        guard let url = components.url else { throw PlatformError.message("链接无效。") }
        let decoded: QQResponse
        do {
            decoded = try await PlatformHTTP.getJSON(QQResponse.self, url: url, headers: [
                "Referer": "https://y.qq.com/",
                "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15"
            ])
        } catch {
            throw PlatformError.message("QQ 音乐公开歌单读取失败（歌单可能非公开或接口变动）。可改用下方手动粘贴曲目列表导入。")
        }
        let cd = decoded.cdlist?.first
        let songs = cd?.songlist ?? []
        guard !songs.isEmpty else {
            throw PlatformError.emptyResult("这个 QQ 音乐歌单没有读到曲目（可能非公开）。可改用手动粘贴导入。")
        }
        let tracks = songs.compactMap { song -> Track? in
            guard let name = song.songname ?? song.name else { return nil }
            let artwork = song.albummid.map {
                "https://y.gtimg.cn/music/photo_new/T002R300x300M000\($0).jpg"
            }
            return Track(
                id: "qq-\(song.songmid ?? song.songid.map { String($0) } ?? name)",
                title: name,
                artist: song.singer?.compactMap { $0.name }.joined(separator: " / ") ?? "未知歌手",
                album: song.albumname,
                artworkURL: artwork,
                duration: song.interval.map { Double($0) },
                source: "qq",
                externalURL: song.songmid.map { "https://y.qq.com/n/ryqq/songDetail/\($0)" }
            )
        }
        return ImportedPlaylist(
            id: "qq-playlist-\(id)",
            platform: PlatformKind.qq.rawValue,
            title: cd?.dissname ?? "QQ 音乐歌单 \(id)",
            sourceDescription: "QQ 音乐公开歌单 ID \(id)",
            tracks: tracks,
            importedAt: Date()
        )
    }

    // MARK: - 酷狗音乐（公开歌单，尽力而为）

    private struct KugouResponse: Decodable {
        struct DataBody: Decodable {
            struct Info: Decodable {
                var filename: String?
                var songname: String?
                var singername: String?
                var duration: Int?
                var hash: String?
                var album_name: String?
            }
            var info: [Info]?
        }
        var data: DataBody?
        var status: Int?
    }

    private static func importKugou(_ input: String) async throws -> ImportedPlaylist {
        guard let id = extractNumericID(from: input) else {
            throw PlatformError.message("没能从链接里识别出酷狗歌单 ID，请粘贴完整分享链接。")
        }
        var components = URLComponents(string: "https://mobileservice.kugou.com/api/v3/special/song")!
        components.queryItems = [
            URLQueryItem(name: "version", value: "9108"),
            URLQueryItem(name: "specialid", value: id),
            URLQueryItem(name: "plat", value: "0"),
            URLQueryItem(name: "pagesize", value: "300"),
            URLQueryItem(name: "page", value: "1")
        ]
        guard let url = components.url else { throw PlatformError.message("链接无效。") }
        let decoded: KugouResponse
        do {
            decoded = try await PlatformHTTP.getJSON(KugouResponse.self, url: url)
        } catch {
            throw PlatformError.message("酷狗公开歌单读取失败（接口可能变动）。可改用下方手动粘贴曲目列表导入。")
        }
        let infos = decoded.data?.info ?? []
        guard !infos.isEmpty else {
            throw PlatformError.emptyResult("这个酷狗歌单没有读到曲目。可改用手动粘贴导入。")
        }
        let tracks = infos.compactMap { info -> Track? in
            var title = info.songname
            var artist = info.singername
            if title == nil, let filename = info.filename {
                // filename 常见格式「歌手 - 歌名」
                let parts = filename.components(separatedBy: " - ")
                if parts.count >= 2 {
                    artist = artist ?? parts[0]
                    title = parts.dropFirst().joined(separator: " - ")
                } else {
                    title = filename
                }
            }
            guard let finalTitle = title, !finalTitle.isEmpty else { return nil }
            return Track(
                id: "kugou-\(info.hash ?? finalTitle)",
                title: finalTitle,
                artist: artist ?? "未知歌手",
                album: info.album_name,
                duration: info.duration.map { Double($0) },
                source: "kugou"
            )
        }
        return ImportedPlaylist(
            id: "kugou-playlist-\(id)",
            platform: PlatformKind.kugou.rawValue,
            title: "酷狗歌单 \(id)",
            sourceDescription: "酷狗公开歌单 ID \(id)",
            tracks: tracks,
            importedAt: Date()
        )
    }

    // MARK: - 咪咕音乐（公开歌单，尽力而为）

    private struct MiguResponse: Decodable {
        struct DataBody: Decodable {
            struct Song: Decodable {
                struct Singer: Decodable { var name: String? }
                var songId: String?
                var songName: String?
                var singers: [Singer]?
                var album: String?
                var img1: String?
                var img2: String?
                var img3: String?
            }
            var playlistName: String?
            var name: String?
            var songs: [Song]?
            var songList: [Song]?
        }
        var data: DataBody?
        var code: String?
    }

    private static func importMigu(_ input: String) async throws -> ImportedPlaylist {
        guard let id = extractNumericID(from: input) else {
            throw PlatformError.message("没能从链接里识别出咪咕歌单 ID，请粘贴完整分享链接。")
        }
        var components = URLComponents(string: "https://music.migu.cn/v3/api/music/audioPlayer/getPlaylistInfo")!
        components.queryItems = [URLQueryItem(name: "playlistId", value: id)]
        guard let url = components.url else { throw PlatformError.message("链接无效。") }
        let decoded: MiguResponse
        do {
            decoded = try await PlatformHTTP.getJSON(MiguResponse.self, url: url, headers: [
                "Referer": "https://music.migu.cn/",
                "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15"
            ])
        } catch {
            throw PlatformError.message("咪咕公开歌单读取失败（接口可能变动）。可改用下方手动粘贴曲目列表导入。")
        }
        let songs = decoded.data?.songs ?? decoded.data?.songList ?? []
        guard !songs.isEmpty else {
            throw PlatformError.emptyResult("这个咪咕歌单没有读到曲目。可改用手动粘贴导入。")
        }
        let tracks = songs.compactMap { song -> Track? in
            guard let name = song.songName else { return nil }
            return Track(
                id: "migu-\(song.songId ?? name)",
                title: name,
                artist: song.singers?.compactMap { $0.name }.joined(separator: " / ") ?? "未知歌手",
                album: song.album,
                artworkURL: song.img3 ?? song.img2 ?? song.img1,
                source: "migu"
            )
        }
        return ImportedPlaylist(
            id: "migu-playlist-\(id)",
            platform: PlatformKind.migu.rawValue,
            title: decoded.data?.playlistName ?? decoded.data?.name ?? "咪咕歌单 \(id)",
            sourceDescription: "咪咕公开歌单 ID \(id)",
            tracks: tracks,
            importedAt: Date()
        )
    }

    // MARK: - Bilibili（公开收藏夹）

    private struct BilibiliResponse: Decodable {
        struct DataBody: Decodable {
            struct Info: Decodable { var title: String? }
            struct Media: Decodable {
                struct Upper: Decodable { var name: String? }
                var id: Int64?
                var bvid: String?
                var title: String?
                var cover: String?
                var duration: Int?
                var upper: Upper?
            }
            var info: Info?
            var medias: [Media]?
            var has_more: Bool?
        }
        var code: Int?
        var message: String?
        var data: DataBody?
    }

    private static func importBilibili(_ input: String) async throws -> ImportedPlaylist {
        guard let id = extractNumericID(from: input) else {
            throw PlatformError.message("没能从链接里识别出 Bilibili 收藏夹 ID，请粘贴收藏夹分享链接。")
        }
        var tracks: [Track] = []
        var folderTitle: String? = nil
        var page = 1
        var hasMore = true
        while hasMore && page <= 10 {
            var components = URLComponents(string: "https://api.bilibili.com/x/v3/fav/resource/list")!
            components.queryItems = [
                URLQueryItem(name: "media_id", value: id),
                URLQueryItem(name: "pn", value: String(page)),
                URLQueryItem(name: "ps", value: "20"),
                URLQueryItem(name: "platform", value: "web")
            ]
            guard let url = components.url else { throw PlatformError.message("链接无效。") }
            let decoded: BilibiliResponse
            do {
                decoded = try await PlatformHTTP.getJSON(BilibiliResponse.self, url: url, headers: [
                    "Referer": "https://www.bilibili.com/",
                    "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15"
                ])
            } catch {
                throw PlatformError.message("Bilibili 收藏夹读取失败（收藏夹可能非公开）。可改用下方手动粘贴导入。")
            }
            if decoded.code != 0 {
                throw PlatformError.message("Bilibili 返回：\(decoded.message ?? "读取失败")。收藏夹需设为公开，或改用手动粘贴导入。")
            }
            if folderTitle == nil { folderTitle = decoded.data?.info?.title }
            for media in decoded.data?.medias ?? [] {
                guard let title = media.title else { continue }
                tracks.append(Track(
                    id: "bilibili-\(media.bvid ?? media.id.map { String($0) } ?? title)",
                    title: title,
                    artist: media.upper?.name ?? "Bilibili UP主",
                    artworkURL: media.cover,
                    duration: media.duration.map { Double($0) },
                    source: "bilibili",
                    externalURL: media.bvid.map { "https://www.bilibili.com/video/\($0)" }
                ))
            }
            hasMore = decoded.data?.has_more ?? false
            page += 1
        }
        guard !tracks.isEmpty else {
            throw PlatformError.emptyResult("这个 Bilibili 收藏夹没有读到内容（可能非公开或为空）。")
        }
        return ImportedPlaylist(
            id: "bilibili-fav-\(id)",
            platform: PlatformKind.bilibili.rawValue,
            title: folderTitle ?? "Bilibili 收藏夹 \(id)",
            sourceDescription: "Bilibili 公开收藏夹 ID \(id)",
            tracks: tracks,
            importedAt: Date()
        )
    }

    // MARK: - 手动粘贴曲目列表（兜底，任何平台可用）

    /// 每行一首：「歌名 - 歌手」或「歌手 - 歌名」或只有歌名。
    static func manualPlaylist(platform: PlatformKind, title: String, text: String) -> ImportedPlaylist? {
        var tracks: [Track] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            // 去掉行首序号如「1. 」「01、」
            var cleaned = line
            if let range = cleaned.range(of: "^[0-9]+[.、)）]\\s*", options: .regularExpression) {
                cleaned = String(cleaned[range.upperBound...])
            }
            let parts = cleaned.components(separatedBy: " - ")
            let songTitle: String
            let artist: String
            if parts.count >= 2 {
                songTitle = parts[0].trimmingCharacters(in: .whitespaces)
                artist = parts.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespaces)
            } else {
                songTitle = cleaned
                artist = "未知歌手"
            }
            if songTitle.isEmpty { continue }
            tracks.append(Track(
                id: "manual-\(platform.rawValue)-\(tracks.count)-\(songTitle)",
                title: songTitle,
                artist: artist,
                source: "manual"
            ))
        }
        guard !tracks.isEmpty else { return nil }
        let finalTitle = title.trimmingCharacters(in: .whitespaces).isEmpty
            ? "\(platform.name)手动导入" : title.trimmingCharacters(in: .whitespaces)
        return ImportedPlaylist(
            id: "manual-\(platform.rawValue)-\(Int(Date().timeIntervalSince1970))",
            platform: platform.rawValue,
            title: finalTitle,
            sourceDescription: "手动粘贴曲目列表",
            tracks: tracks,
            importedAt: Date()
        )
    }
}
