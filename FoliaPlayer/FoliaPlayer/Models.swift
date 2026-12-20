import Foundation

struct Track: Identifiable, Codable, Equatable, Hashable {
    var id: String
    var title: String
    var artist: String
    var album: String? = nil
    var artworkURL: String? = nil
    var artworkFileName: String? = nil
    var streamURL: String? = nil
    var localFileName: String? = nil
    var lyricsFileName: String? = nil
    var duration: Double? = nil
    var source: String // apple / audius / local / deezer / spotify / youtube / subsonic / jellyfin / netease / qq / kugou / migu / bilibili / manual
    var externalURL: String? = nil // 在原平台打开的链接（Spotify / YouTube 等）
    /// 平台曲目解析键：点播时按当前音质向平台换取播放地址（地址会过期，不能长期保存）。
    /// 格式如 "netease:12345" / "qq:mid|mediaMid" / "kugou:hash|albumId" /
    /// "bilibili:bvid|cid" / "subsonic:id" / "jellyfin:id"
    var resolveKey: String? = nil
    /// 是否为 30 秒左右的试听片段（Apple / Deezer 试听等）。
    /// 试听片段通常从歌曲中段截取，与全曲歌词时间轴对不上，
    /// 播放器据此关闭歌词同步高亮并给出提示。
    /// Spotify 试听已按 preview_url 标记；PlayerManager 另有
    /// 「实际播放时长 ≤31 秒且曲目时长 >60 秒」的启发式兜底。
    var isPreview: Bool = false
    /// 署名 / 授权说明（免费音源逐曲标注，如「CC BY 4.0 · 作者 xxx」；
    /// 自定义音源标注来源名称）。放在最后带默认值，不破坏现有构造点。
    var attribution: String? = nil
    /// 是否为直播流（Radio Browser 电台）：无总时长、不可拖进度，
    /// 歌词只能按电台当前曲目近似匹配、不做逐字同步高亮。
    var isLiveStream: Bool = false

    // 自定义解码（见文件下方 extension）：旧版本保存的 JSON 没有
    // isPreview 键，合成 Decodable 即使属性有默认值也会因缺键抛错，
    // 故必须用 decodeIfPresent 兼容旧数据。
    enum CodingKeys: String, CodingKey {
        case id, title, artist, album, artworkURL, artworkFileName
        case streamURL, localFileName, lyricsFileName, duration
        case source, externalURL, resolveKey, isPreview, attribution, isLiveStream
    }

    var sourceLabel: String {
        switch source {
        case "apple": return "Apple 试听"
        case "audius": return "Audius 全曲"
        case "deezer": return "Deezer 试听"
        case "spotify": return "Spotify"
        case "youtube": return "YouTube"
        case "subsonic": return "Navidrome 全曲"
        case "jellyfin": return "Jellyfin 全曲"
        case "netease": return "网易云音乐"
        case "qq": return "QQ 音乐"
        case "kugou": return "酷狗音乐"
        case "migu": return "咪咕音乐"
        case "bilibili": return "Bilibili"
        case "manual": return "手动导入"
        case "tidal": return "TIDAL"
        case "soundcloud": return "SoundCloud"
        case "applemusic": return "Apple Music"
        case "fnmusic": return "飞牛音乐"
        case "soda": return "汽水音乐"
        case "bodian": return "波点音乐"
        case "fivesing": return "5sing"
        case "openverse": return "Openverse 免费"
        case "archive": return "Archive 免费"
        case "ccmixter": return "ccMixter 免费"
        case "wikimedia": return "Wikimedia 免费"
        case "radio": return "网络电台直播"
        default:
            if source.hasPrefix("custom") { return "自定义音源" }
            return "本地"
        }
    }

    var playbackURL: URL? {
        if let name = localFileName {
            return LibraryStore.documentsURL.appendingPathComponent(name)
        }
        if let s = streamURL {
            return URL(string: s)
        }
        return nil
    }

    /// 没有可直接播放的地址，需要跨平台匹配（Apple 试听 / Audius）后才能播。
    var needsMatch: Bool {
        localFileName == nil && resolveKey == nil && (streamURL == nil || streamURL?.isEmpty == true)
    }

    var localArtworkURL: URL? {
        guard let name = artworkFileName else { return nil }
        return LibraryStore.documentsURL.appendingPathComponent(name)
    }
}

// 放在 extension 中实现自定义解码，避免抑制结构体成员初始化器
// （各处 Track(id:title:...) 调用依赖成员初始化器）。
extension Track {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        artist = try container.decode(String.self, forKey: .artist)
        album = try container.decodeIfPresent(String.self, forKey: .album)
        artworkURL = try container.decodeIfPresent(String.self, forKey: .artworkURL)
        artworkFileName = try container.decodeIfPresent(String.self, forKey: .artworkFileName)
        streamURL = try container.decodeIfPresent(String.self, forKey: .streamURL)
        localFileName = try container.decodeIfPresent(String.self, forKey: .localFileName)
        lyricsFileName = try container.decodeIfPresent(String.self, forKey: .lyricsFileName)
        duration = try container.decodeIfPresent(Double.self, forKey: .duration)
        source = try container.decode(String.self, forKey: .source)
        externalURL = try container.decodeIfPresent(String.self, forKey: .externalURL)
        resolveKey = try container.decodeIfPresent(String.self, forKey: .resolveKey)
        // 旧数据无此键时按全曲处理
        isPreview = try container.decodeIfPresent(Bool.self, forKey: .isPreview) ?? false
        attribution = try container.decodeIfPresent(String.self, forKey: .attribution)
        isLiveStream = try container.decodeIfPresent(Bool.self, forKey: .isLiveStream) ?? false
    }
}

/// 逐字歌词中的单个字/词。start/end 为秒（与 LyricLine.time 同一时间轴，
/// 已应用歌词文件 offset）。text 保留尾随空格，拼接即整行文本。
struct LyricWord: Equatable {
    var text: String
    var start: Double
    var end: Double
}

struct LyricLine: Identifiable, Equatable {
    var id: Int { Int(min(max(time, 0), 86_400) * 1000) }
    var time: Double
    var text: String
    /// 行结束时间（秒）。逐字格式（YRC/KRC/QRC）行头带时长时填；
    /// 行级 LRC 无此信息，为 nil，渲染/同步不依赖它。
    var endTime: Double? = nil
    /// 逐字时间轴。为空表示行级歌词，渲染回退整行着色。
    var words: [LyricWord] = []
    /// 该行译文（网易 ytlrc/tlyric、酷狗 KRC language 段），无则 nil。
    var translation: String? = nil
}

enum RepeatMode: String, CaseIterable {
    case off = "关闭"
    case all = "列表循环"
    case one = "单曲循环"
}

enum LyricsTheme: String, CaseIterable {
    case flow = "流光滚动"
    case focus = "焦点大字"
    case karaoke = "卡拉OK"
}

func formatTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    // 封顶 24 小时：自定义音源等外部数据可能给出天文数字时长，
    // 直接 Int(seconds) 会溢出崩溃（v1.6.0 再审计发现的崩溃点）
    let total = Int(min(seconds, 86_400))
    return String(format: "%d:%02d", total / 60, total % 60)
}
