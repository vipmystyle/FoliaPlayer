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

    var sourceLabel: String {
        switch source {
        case "apple": return "Apple 试听"
        case "audius": return "Audius 全曲"
        case "deezer": return "Deezer 试听"
        case "spotify": return "Spotify"
        case "youtube": return "YouTube"
        case "subsonic": return "Navidrome 全曲"
        case "jellyfin": return "Jellyfin 全曲"
        case "netease": return "网易云导入"
        case "qq": return "QQ音乐导入"
        case "kugou": return "酷狗导入"
        case "migu": return "咪咕导入"
        case "bilibili": return "Bilibili 导入"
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
        localFileName == nil && (streamURL == nil || streamURL?.isEmpty == true)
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
