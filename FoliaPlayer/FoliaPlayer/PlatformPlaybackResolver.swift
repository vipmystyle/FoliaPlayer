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

    /// 解析结果三态：拿到地址 / 平台明确未返回地址（无权益等）/
    /// 获取失败（网络或平台错误）。UI 据此如实提示，不把断网
    /// 说成无权益。
    enum Outcome {
        case resolved(Resolved)
        case noEntitlement
        case failed(String)
    }

    static func resolveOutcome(_ track: Track) async -> Outcome {
        do {
            if let resolved = try await resolveOrThrow(track) {
                return .resolved(resolved)
            }
            return .noEntitlement
        } catch is CancellationError {
            return .failed("已取消")
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    static func resolve(_ track: Track) async -> Resolved? {
        do {
            return try await resolveOrThrow(track)
        } catch {
            return nil
        }
    }

    private static func resolveOrThrow(_ track: Track) async throws -> Resolved? {
        guard let key = track.resolveKey else { return nil }
        let quality = AppSettings.shared.currentQuality
        let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        let platform = parts[0]
        let payload = parts[1]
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
        case "fivesing":
            // payload: <songId>|<songType>，按当前音质现取地址；
            // 取不到（无权益 / 平台未返回）返回 nil 走跨平台匹配并提示
            if let result = try await FiveSingService.playbackURL(payload: payload, quality: quality) {
                return Resolved(url: result.0, notice: downgradeNotice(requested: quality, actual: result.1))
            }
        case "ccmixter":
            // 直链存在 streamURL，payload 是曲目页地址：播放必须带
            // Referer: 曲目页，否则 ccMixter 拒绝出流
            if let text = track.streamURL, let url = URL(string: text) {
                return Resolved(url: url, notice: nil,
                                headers: ["Referer": payload,
                                          "User-Agent": "Mozilla/5.0"])
            }
        case "custom":
            // payload 是自定义音源配置 id；直链在 streamURL，
            // 请求头（Referer / UA）从用户配置读取，配置已删则无头直连。
            // scheme 白名单：只播 http/https（旧收藏里的异常 scheme
            // 一律不播，走跨平台匹配）。
            if let text = track.streamURL, let url = URL(string: text),
               let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
                return Resolved(url: url, notice: nil,
                                headers: CustomSourceStore.shared.playbackHeaders(sourceID: payload))
            }
        default:
            return nil
        }
        return nil
    }

    private static func downgradeNotice(requested: AudioQuality, actual: String) -> String? {
        let requestedLabel: String
        let requestedRank: Int
        switch requested {
        case .lossless: requestedLabel = "无损"; requestedRank = 4
        case .high, .auto: requestedLabel = "高品质"; requestedRank = 2
        case .standard: requestedLabel = "标准"; requestedRank = 0
        }
        // 按实际档位比较：拿到不低于所选的档位（如选高品质拿到
        // 5sing 超高品质 SQ、选标准拿到高品质）不算降档，不误报。
        let actualRank: Int
        if actual.contains("无损") {
            actualRank = 4
        } else if actual.contains("超高") {
            actualRank = 3
        } else if actual.contains("高品质") {
            actualRank = 2
        } else if actual.contains("较高") {
            actualRank = 1
        } else if actual.contains("标准") {
            actualRank = 0
        } else {
            // 音质未知（如 5sing 备用地址）：如实提示，不冒充所选档位
            return "已按平台返回的地址播放（\(actual)）"
        }
        if actualRank >= requestedRank { return nil }
        return "已按账号权益播放 \(actual)（所选 \(requestedLabel) 无权益或无此音质）"
    }
}
