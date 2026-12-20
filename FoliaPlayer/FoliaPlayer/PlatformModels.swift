import Foundation
import Combine

// MARK: - 平台目录

enum PlatformKind: String, CaseIterable, Identifiable {
    case netease, qq, kugou, migu, soda, bilibili
    case youtubeMusic, spotify, appleMusic, deezer, soundcloud, tidal
    case navidrome, jellyfin, fnmusic, audius, local
    case bodian
    case fivesing
    case openverse, archive, ccmixter, wikimedia, radio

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
        case .bodian: return "波点音乐"
        case .fnmusic: return "飞牛音乐"
        case .fivesing: return "5sing 原创音乐"
        case .openverse: return "Openverse 免费音乐"
        case .archive: return "Internet Archive 厂牌专辑"
        case .ccmixter: return "ccMixter 免费音乐"
        case .wikimedia: return "Wikimedia Commons 免费音乐"
        case .radio: return "网络电台（Radio Browser）"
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
        case .bodian: return "dot.radiowaves.up.forward"
        case .fnmusic: return "externaldrive"
        case .fivesing: return "mic.circle"
        case .openverse: return "globe"
        case .archive: return "archivebox"
        case .ccmixter: return "arrow.triangle.2.circlepath.circle"
        case .wikimedia: return "building.columns"
        case .radio: return "radio"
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
            return "一键官方网页登录，获取你的歌单与收藏，按账号权益播放"
        case .soda:
            return "扫码协议需官方安全组件，暂用手动粘贴曲目列表导入（不做假登录）"
        case .youtubeMusic:
            return "一键官方网页登录，获取全部歌单与喜欢的歌曲（该平台无第三方扫码）"
        case .spotify:
            return "官方授权登录（高级设置里填 Client ID），读个人歌单与收藏"
        case .appleMusic:
            return "一键官方网页登录读个人歌单；在线页另有 30 秒官方试听"
        case .deezer:
            return "已接入：公开搜索 + 30 秒试听，无需登录"
        case .soundcloud:
            return "一键官方网页登录，获取全部歌单与喜欢（该平台无扫码）"
        case .tidal:
            return "扫码登录（设备码），获取全部歌单与收藏，按账号权益播放"
        case .bodian:
            return "扫码签名协议未公开，暂用手动粘贴曲目列表导入（不做假登录）"
        case .fnmusic:
            return "填飞牛 NAS 地址与账号，个人歌单 / 红心 / 全曲播放"
        case .navidrome:
            return "填自建服务器地址与账号，个人歌单 / 收藏 / 全曲播放"
        case .jellyfin:
            return "填自建服务器地址与账号，歌单 / 收藏 / 全曲播放"
        case .audius:
            return "已接入：在线页免费全曲搜索播放"
        case .local:
            return "已接入：本地页导入音频与 .lrc 歌词"
        case .fivesing:
            return "无需登录即可搜索播放原创/翻唱；登录后看收藏歌单与关注"
        case .openverse:
            return "免费全曲：Jamendo 曲库 CC 授权音乐，逐曲标注署名与授权"
        case .archive:
            return "免费全曲：独立厂牌、78 转老唱片等白名单集合，逐曲标注授权"
        case .radio:
            return "免费直播：5 万+ 网络电台（含中文台），搜索/分类/收藏，直播不可拖进度"
        case .ccmixter:
            return "免费全曲：CC 授权混音社区，逐曲标注署名与授权"
        case .wikimedia:
            return "免费全曲：维基共享资源 CC/公有领域音频，逐曲标注署名与授权"
        }
    }

    /// 是否支持扫码登录。
    var supportsQRLogin: Bool {
        switch self {
        case .netease, .qq, .kugou, .bilibili, .tidal: return true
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
    /// 是否为平台「我喜欢」歌单（网易云 specialType==5 / QQ dirid 201）。
    /// 带默认值且放在最后，不破坏现有构造点（均为带标签参数）。
    var isLikedPlaylist: Bool = false
    /// 是否为收藏（订阅）他人的歌单，此类歌单不可写、不可删。
    var isSubscribed: Bool = false
    /// 是否有正向证据证明是本人自建歌单（网易 creator id == 本人 uid /
    /// QQ 自建列表且 tid 有效）。默认 false：没有证据就不开放
    /// 加歌 / 移除 / 删除入口，避免误操作他人歌单。
    var isOwnPlaylist: Bool = false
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
    /// 写操作已发出但结果未确认（网络中断 / 平台未返回确认 /
    /// 回读不到）：可能已生效也可能没有，UI 必须提示刷新确认，
    /// 不能断言「没有改变 / 还在」，也不能引导重复操作。
    case unconfirmed(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        case .notConfigured(let text): return text
        case .http(let code, let text): return "请求失败（HTTP \(code)）：\(text)"
        case .emptyResult(let text): return text
        case .unconfirmed(let text): return text
        }
    }

    /// 是否为「结果未确认」类错误（与明确失败区分文案）。
    var isUnconfirmed: Bool {
        if case .unconfirmed = self { return true }
        return false
    }
}
