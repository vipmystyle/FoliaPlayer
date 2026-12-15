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
        default: return "本地"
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

struct LyricLine: Identifiable, Equatable {
    var id: Int { Int(time * 1000) }
    var time: Double
    var text: String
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
    let total = Int(seconds)
    return String(format: "%d:%02d", total / 60, total % 60)
}
