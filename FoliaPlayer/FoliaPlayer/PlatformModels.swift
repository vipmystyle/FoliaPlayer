import Foundation
import Combine

// MARK: - 平台目录

enum PlatformKind: String, CaseIterable, Identifiable {
    case netease, qq, kugou, migu, soda, bilibili
    case youtubeMusic, spotify, appleMusic, deezer, soundcloud, tidal
    case navidrome, jellyfin, audius, local

    var id: String { rawValue }

    var name: String {
        switch self {
        case .netease: return "网易云音乐"
        case .qq: return "QQ 音乐"
        case .kugou: return "酷狗音乐"
        case .migu: return "咪咕音乐"
        case .soda: return "汽水音乐"
        case .bilibili: return "Bilibili"
        case .youtubeMusic: return "YouTube Music"
        case .spotify: return "Spotify"
        case .appleMusic: return "Apple Music"
        case .deezer: return "Deezer"
        case .soundcloud: return "SoundCloud"
        case .tidal: return "TIDAL"
        case .navidrome: return "Navidrome / Subsonic"
        case .jellyfin: return "Jellyfin"
        case .audius: return "Audius"
        case .local: return "本地音乐"
        }
    }

    var icon: String {
        switch self {
        case .netease: return "cloud"
        case .qq: return "message"
        case .kugou: return "pawprint"
        case .migu: return "antenna.radiowaves.left.and.right"
        case .soda: return "drop"
        case .bilibili: return "play.rectangle"
        case .youtubeMusic: return "play.circle"
        case .spotify: return "waveform.circle"
        case .appleMusic: return "applelogo"
        case .deezer: return "chart.bar"
        case .soundcloud: return "cloud.fill"
        case .tidal: return "water.waves"
        case .navidrome: return "server.rack"
        case .jellyfin: return "film"
        case .audius: return "dot.radiowaves.left.and.right"
        case .local: return "folder"
        }
    }

    /// 接入方式的如实说明（小白友好版）。
    var integrationNote: String {
        switch self {
        case .netease:
            return "扫码登录，获取你的歌单和「我喜欢」，按账号权益播放"
        case .qq:
            return "微信扫码登录，获取你的歌单和「我喜欢」，按账号权益播放"
        case .kugou:
            return "扫码登录，获取你的歌单和收藏，按账号权益播放"
        case .bilibili:
            return "扫码登录，获取你的收藏夹并播放音频"
        case .migu:
            return "暂无可靠的扫码登录方式，可粘贴公开歌单链接导入"
        case .soda:
            return "暂无可靠的扫码登录方式，可手动粘贴曲目列表导入"
        case .youtubeMusic:
            return "官方授权登录（高级设置里填凭证），读你的播放列表"
        case .spotify:
            return "官方授权登录（高级设置里填 Client ID），读个人歌单与收藏"
        case .appleMusic:
            return "已接入：在线页 Apple 30 秒官方试听 + 同步歌词"
        case .deezer:
            return "已接入：公开搜索 + 30 秒试听，无需登录"
        case .soundcloud, .tidal:
            return "暂无个人扫码/授权接入，可手动粘贴曲目列表导入"
        case .navidrome:
            return "填自建服务器地址与账号，个人歌单 / 收藏 / 全曲播放"
        case .jellyfin:
            return "填自建服务器地址与账号，歌单 / 收藏 / 全曲播放"
        case .audius:
            return "已接入：在线页免费全曲搜索播放"
        case .local:
            return "已接入：本地页导入音频与 .lrc 歌词"
        }
    }

    /// 是否支持扫码登录。
    var supportsQRLogin: Bool {
        switch self {
        case .netease, .qq, .kugou, .bilibili: return true
        default: return false
        }
    }

    /// 是否支持「粘贴公开歌单链接导入」。
    var supportsLinkImport: Bool {
        switch self {
        case .netease, .qq, .kugou, .migu, .bilibili: return true
        default: return false
        }
    }
}

// MARK: - 平台歌单摘要

struct PlatformPlaylistSummary: Identifiable, Equatable {
    var id: String
    var title: String
    var subtitle: String?
    var artworkURL: String?
    var trackCount: Int?
}

// MARK: - 导入歌单（本地持久化）

struct ImportedPlaylist: Identifiable, Codable, Equatable {
    var id: String
    var platform: String // PlatformKind.rawValue 或 manual
    var title: String
    var sourceDescription: String?
    var tracks: [Track]
    var importedAt: Date

    var platformName: String {
        PlatformKind(rawValue: platform)?.name ?? "手动导入"
    }
}

final class ImportedPlaylistStore: ObservableObject {
    @Published var playlists: [ImportedPlaylist] = []

    private static let fileName = "importedPlaylists.json"

    init() {
        let url = LibraryStore.documentsURL.appendingPathComponent(Self.fileName)
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([ImportedPlaylist].self, from: data) {
            playlists = decoded
        }
    }

    func add(_ playlist: ImportedPlaylist) {
        playlists.removeAll { $0.id == playlist.id }
        playlists.insert(playlist, at: 0)
        save()
    }

    func delete(_ playlist: ImportedPlaylist) {
        playlists.removeAll { $0.id == playlist.id }
        save()
    }

    func clearAll() {
        playlists = []
        save()
    }

    func delete(at offsets: IndexSet) {
        for index in offsets.sorted(by: >) where playlists.indices.contains(index) {
            playlists.remove(at: index)
        }
        save()
    }

    private func save() {
        let url = LibraryStore.documentsURL.appendingPathComponent(Self.fileName)
        if let data = try? JSONEncoder().encode(playlists) {
            try? data.write(to: url, options: .atomic)
        }
    }
}

// MARK: - 通用错误

enum PlatformError: LocalizedError {
    case message(String)
    case notConfigured(String)
    case http(Int, String)
    case emptyResult(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        case .notConfigured(let text): return text
        case .http(let code, let text): return "请求失败（HTTP \(code)）：\(text)"
        case .emptyResult(let text): return text
        }
    }
}
