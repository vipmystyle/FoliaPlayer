import Foundation

// MARK: - 平台播放地址解析
//
// 平台曲目的播放地址会过期，点播时按当前音质设置向平台现取。
// 只播放平台按账号权益返回的地址；无权益时自动降档，
// 仍无地址则返回 nil，由播放器走跨平台匹配兜底并提示用户。

enum PlatformPlaybackResolver {
    struct Resolved {
        var url: URL
        var notice: String? // 例如“已按账号权益降为高品质 320k”
        var headers: [String: String] = [:] // Bilibili 等需要 Referer
    }

    static func resolve(_ track: Track) async -> Resolved? {
        guard let key = track.resolveKey else { return nil }
        let quality = AppSettings.shared.currentQuality
        let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        let platform = parts[0]
        let payload = parts[1]
        do {
            switch platform {
            case "netease":
                if let result = try await NetEaseService.playbackURL(songID: payload, quality: quality) {
                    return Resolved(url: result.0, notice: downgradeNotice(requested: quality, actual: result.1))
                }
            case "qq":
                // 兼容旧格式 qq:<mid>|<mediaMid> 与
                // 新格式 qq:<mid>|<mediaMid>|<songId>（第三段供写操作，播放不用）
                let ids = payload.split(separator: "|").map(String.init)
                guard let mid = ids.first else { return nil }
                let mediaMid = ids.count > 1 ? ids[1] : mid
                if let result = try await QQMusicService.playbackURL(mid: mid, mediaMid: mediaMid, quality: quality) {
                    return Resolved(url: result.0, notice: downgradeNotice(requested: quality, actual: result.1))
                }
            case "kugou":
                if let result = try await KugouService.playbackURL(payload: payload, quality: quality) {
                    return Resolved(url: result.0, notice: downgradeNotice(requested: quality, actual: result.1))
                }
            case "bilibili":
                let ids = payload.split(separator: "|").map(String.init)
                guard let bvid = ids.first else { return nil }
                let cid = ids.count > 1 ? ids[1] : ""
                if let result = try await BilibiliService.playbackURL(bvid: bvid, cid: cid, quality: quality) {
                    return Resolved(url: result.0, notice: nil,
                                    headers: ["Referer": "https://www.bilibili.com/video/\(bvid)",
                                              "User-Agent": BilibiliService.userAgent])
                }
            case "subsonic":
                if let text = SubsonicService.streamURL(id: payload, quality: quality),
                   let url = URL(string: text) {
                    return Resolved(url: url, notice: nil)
                }
            case "jellyfin":
                if let text = JellyfinService.streamURL(itemID: payload, quality: quality),
                   let url = URL(string: text) {
                    return Resolved(url: url, notice: nil)
                }
            case "tidal":
                if let result = try await TidalService.playbackURL(trackID: payload, quality: quality) {
                    return Resolved(url: result.0, notice: downgradeNotice(requested: quality, actual: result.1))
                }
            case "soundcloud":
                if let result = try await SoundCloudService.playbackURL(payload: payload, quality: quality) {
                    return Resolved(url: result.0, notice: downgradeNotice(requested: quality, actual: result.1))
                }
            case "youtube":
                if let result = try await YouTubeMusicService.playbackURL(videoID: payload, quality: quality) {
                    return Resolved(url: result.0, notice: downgradeNotice(requested: quality, actual: result.1))
                }
            case "migu":
                if let result = try await MiguService.playbackURL(payload: payload, quality: quality) {
                    return Resolved(url: result.0, notice: downgradeNotice(requested: quality, actual: result.1))
                }
            case "fnmusic":
                if let result = FnMusicService.playbackURL(trackGUID: payload, quality: quality) {
                    return Resolved(url: result.0, notice: nil, headers: FnMusicService.streamHeaders())
                }
            default:
                return nil
            }
        } catch {
            return nil
        }
        return nil
    }

    private static func downgradeNotice(requested: AudioQuality, actual: String) -> String? {
        let requestedLabel: String
        switch requested {
        case .lossless: requestedLabel = "无损"
        case .high, .auto: requestedLabel = "高品质"
        case .standard: requestedLabel = "标准"
        }
        if actual.hasPrefix(requestedLabel) { return nil }
        return "已按账号权益播放 \(actual)（所选 \(requestedLabel) 无权益或无此音质）"
    }
}
