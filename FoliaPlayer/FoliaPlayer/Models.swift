import Foundation

struct Track: Identifiable, Codable, Equatable, Hashable {
    var id: String
    var title: String
    var artist: String
    var album: String?
    var artworkURL: String?
    var artworkFileName: String?
    var streamURL: String?
    var localFileName: String?
    var lyricsFileName: String?
    var duration: Double?
    var source: String // apple / audius / local

    var sourceLabel: String {
        switch source {
        case "apple": return "Apple 试听"
        case "audius": return "Audius 全曲"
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
