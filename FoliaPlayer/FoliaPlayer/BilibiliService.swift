import Foundation
import CryptoKit

// MARK: - Bilibili 扫码登录（直连 B 站服务器）
//
// 协议事实来源（未复制任何 AGPL/GPL 代码）：bilibili-API-collect 公开文档
// https://github.com/SocialSisterYi/bilibili-API-collect
// 收藏夹 / 播放地址按账号权益返回；Cookie 只存本机钥匙串。

enum BilibiliService {
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36"

    static var isLoggedIn: Bool { PlatformAccount.isLoggedIn(.bilibili) }

    static func logout() {
        KeychainStore.delete(CredentialKeys.bilibiliMid)
        PlatformAccount.logout(.bilibili)
    }

    private static var headers: [String: String] {
        ["Referer": "https://www.bilibili.com/", "User-Agent": userAgent]
    }

    private static func apiGET(_ url: URL) async throws -> JSONDict {
        let (data, http) = try await PlatformSession.shared(.bilibili).get(url, headers: headers)
        guard let json = JSONHelper.parse(data) else {
            throw PlatformError.message("Bilibili 服务器返回异常（HTTP \(http.statusCode)），请稍后重试。")
        }
        let code = JSONHelper.int(json["code"]) ?? 0
        if code == -101 {
            throw PlatformError.message("Bilibili 登录已失效，请重新扫码登录。")
        }
        if code != 0 {
            let message = JSONHelper.string(json["message"]) ?? "请求失败（\(code)）"
            throw PlatformError.message("Bilibili：\(message)")
        }
        return JSONHelper.dict(json["data"]) ?? [:]
    }

    // MARK: - WBI 签名（搜索 / 视频详情需要；收藏夹与旧 playurl 不签名）

    private static var wbiMixinKey: String?
    private static var wbiKeyFetchedAt: Date?

    private static func md5Hex(_ text: String) -> String {
        Insecure.MD5.hash(data: Data(text.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    private static func fetchWbiMixinKey() async -> String? {
        if let key = wbiMixinKey, let at = wbiKeyFetchedAt,
           Date().timeIntervalSince(at) < 12 * 3600 {
            return key
        }
        guard let url = URL(string: "https://api.bilibili.com/x/web-interface/nav"),
              let (data, _) = try? await PlatformSession.shared(.bilibili).get(url, headers: headers),
              let json = JSONHelper.parse(data),
              let nav = JSONHelper.dict(json["data"]),
              let wbi = JSONHelper.dict(nav["wbi_img"]),
              let imgURL = JSONHelper.string(wbi["img_url"]),
              let subURL = JSONHelper.string(wbi["sub_url"]) else {
            return wbiMixinKey
        }
        func fileKey(_ text: String) -> String {
            let name = text.split(separator: "/").last.map(String.init) ?? ""
            return name.split(separator: ".").first.map(String.init) ?? ""
        }
        let raw = Array(fileKey(imgURL) + fileKey(subURL))
        guard raw.count >= 64 else { return wbiMixinKey }
        let table = [46,47,18,2,53,8,23,32,15,50,10,31,58,3,45,35,27,43,5,49,33,9,42,19,29,28,14,39,12,38,41,13,37,48,7,16,24,55,40,61,26,17,0,1,60,51,30,4,22,25,54,21,56,59,6,63,57,62,11,36,20,34,44,52]
        let mixin = String(table.prefix(32).map { raw[$0] })
        wbiMixinKey = mixin
        wbiKeyFetchedAt = Date()
        return mixin
    }

    /// 生成带 WBI 签名的 URL；拿不到签名密钥时退回未签名 URL。
    private static func wbiURL(_ base: String, _ params: [(String, String)]) async -> URL? {
        guard let mixin = await fetchWbiMixinKey() else {
            return JSONHelper.queryURL(base, params)
        }
        var all = params
        all.append(("wts", String(Int(Date().timeIntervalSince1970))))
        let filtered = all.map { key, value in
            (key, value.filter { !"!'()*".contains($0) })
        }
        let query = filtered.sorted { $0.0 < $1.0 }.map { key, value in
            let encoded = value.addingPercentEncoding(
                withAllowedCharacters: CharacterSet.alphanumerics
                    .union(CharacterSet(charactersIn: "-._~"))) ?? value
            return "\(key)=\(encoded)"
        }.joined(separator: "&")
        let rid = md5Hex(query + mixin)
        return URL(string: "\(base)?\(query)&w_rid=\(rid)")
    }

    // MARK: - 扫码登录

    private static var qrKey: String?

    static func makeQR() async throws -> String {
        guard let url = JSONHelper.queryURL("https://passport.bilibili.com/x/passport-login/web/qrcode/generate", [("source", "main-fe-header")]) else {
            throw PlatformError.message("请求地址无效。")
        }
        let data = try await apiGET(url)
        guard let qrURL = JSONHelper.string(data["url"]),
              let key = JSONHelper.string(data["qrcode_key"]) else {
            throw PlatformError.message("没能获取 Bilibili 登录二维码，请稍后重试。")
        }
        qrKey = key
        return qrURL
    }

    static func pollQR() async throws -> QRLoginState {
        guard let key = qrKey,
              let url = JSONHelper.queryURL(
                "https://passport.bilibili.com/x/passport-login/web/qrcode/poll",
                [("qrcode_key", key), ("source", "main-fe-header")]) else { return .expired }
        let (data, _) = try await PlatformSession.shared(.bilibili).get(url, headers: headers)
        guard let json = JSONHelper.parse(data),
              let body = JSONHelper.dict(json["data"]) else {
            return .waiting
        }
        let code = JSONHelper.int(body["code"]) ?? 86101
        switch code {
        case 86101:
            return .waiting
        case 86090:
            return .scanned
        case 86038:
            return .expired
        case 0:
            // Cookie 在 Set-Cookie 中由会话捕获；若缺 SESSDATA，
            // 立即跟随 data.url（短时 ticket）逐跳收 Cookie，ticket 本身不保存
            if PlatformSession.shared(.bilibili).cookieValue("SESSDATA") == nil,
               let jump = JSONHelper.string(body["url"]),
               let jumpURL = URL(string: jump) {
                _ = try? await PlatformSession.shared(.bilibili).get(jumpURL, headers: headers)
            }
            PlatformSession.shared(.bilibili).saveCookies()
            let profile = try? await accountProfile()
            PlatformAccount.markLoggedIn(.bilibili, nickname: profile?.nickname)
            if let mid = profile?.mid {
                KeychainStore.save(mid, for: CredentialKeys.bilibiliMid)
            }
            return .success
        default:
            let message = JSONHelper.string(body["message"]) ?? "登录失败（\(code)）"
            return .failed("Bilibili：\(message)")
        }
    }

    struct Profile {
        var mid: String
        var nickname: String
    }

    static func accountProfile() async throws -> Profile {
        guard let url = URL(string: "https://api.bilibili.com/x/web-interface/nav") else {
            throw PlatformError.message("请求地址无效。")
        }
        let data = try await apiGET(url)
        guard JSONHelper.int(data["isLogin"]) == 1 || (data["isLogin"] as? Bool) == true,
              let mid = JSONHelper.string(data["mid"]) else {
            throw PlatformError.message("Bilibili 尚未登录，请先扫码登录。")
        }
        return Profile(mid: mid, nickname: JSONHelper.string(data["uname"]) ?? "")
    }

    private static func requireMid() async throws -> String {
        if let mid = KeychainStore.load(CredentialKeys.bilibiliMid), !mid.isEmpty {
            return mid
        }
        guard isLoggedIn else {
            throw PlatformError.notConfigured("请先扫码登录 Bilibili。")
        }
        let profile = try await accountProfile()
        KeychainStore.save(profile.mid, for: CredentialKeys.bilibiliMid)
        return profile.mid
    }

    // MARK: - 我的收藏夹

    static func myFavoriteFolders() async throws -> [PlatformPlaylistSummary] {
        let mid = try await requireMid()
        guard let url = JSONHelper.queryURL(
            "https://api.bilibili.com/x/v3/fav/folder/created/list-all",
            [("up_mid", mid)]) else { throw PlatformError.message("请求地址无效。") }
        let data = try await apiGET(url)
        var summaries: [PlatformPlaylistSummary] = []
        var seenIDs = Set<String>()
        for item in JSONHelper.dictArray(data["list"]) {
            guard let id = JSONHelper.string(item["id"]),
                  seenIDs.insert(id).inserted else { continue }
            summaries.append(PlatformPlaylistSummary(
                id: "bilibili-\(id)",
                title: JSONHelper.string(item["title"]) ?? "收藏夹",
                subtitle: "Bilibili 收藏夹",
                artworkURL: JSONHelper.string(item["cover"]),
                trackCount: JSONHelper.int(item["media_count"])
            ))
        }
        // 收藏他人的收藏夹：pn/ps=20 分页拉全，安全上限 200 页；
        // id 仍用 bilibili-<id> 前缀，favoriteTracks 可直接解析。
        // 任一页失败就停，返回此前已拉到的部分，不影响自建收藏夹。
        var page = 1
        var fetched = 0
        while page <= 200 {
            guard let collectedURL = JSONHelper.queryURL(
                "https://api.bilibili.com/x/v3/fav/folder/collected/list",
                [("up_mid", mid), ("pn", String(page)), ("ps", "20")]),
                  let collected = try? await apiGET(collectedURL) else { break }
            let items = JSONHelper.dictArray(collected["list"])
            if items.isEmpty { break }
            for item in items {
                guard let id = JSONHelper.string(item["id"]),
                      seenIDs.insert(id).inserted else { continue }
                let cover = JSONHelper.string(item["cover"])
                summaries.append(PlatformPlaylistSummary(
                    id: "bilibili-\(id)",
                    title: JSONHelper.string(item["title"]) ?? "收藏夹",
                    subtitle: "收藏的收藏夹",
                    artworkURL: cover.map { $0.hasPrefix("http") ? $0 : "https:" + $0 },
                    trackCount: JSONHelper.int(item["media_count"])
                ))
            }
            fetched += items.count
            page += 1
            if items.count < 20 { break }
            if JSONHelper.int(collected["has_more"]) == 0
                || (collected["has_more"] as? Bool) == false { break }
            if let total = JSONHelper.int(collected["count"]),
               total > 0, fetched >= total { break }
        }
        return summaries
    }

    static func favoriteTracks(folderSummaryID: String) async throws -> [Track] {
        let mediaID = folderSummaryID.replacingOccurrences(of: "bilibili-", with: "")
        // 真分页：每页 40 条；安全上限 200 页，触顶时仍返回已拉到的部分。
        // 按 bvid 去重防分页重叠。
        var tracks: [Track] = []
        var seenIDs = Set<String>()
        var page = 1
        while page <= 200 {
            guard let url = JSONHelper.queryURL(
                "https://api.bilibili.com/x/v3/fav/resource/list",
                [("media_id", mediaID), ("pn", String(page)), ("ps", "40"),
                 ("order", "mtime"), ("platform", "web")]) else { break }
            let data = try await apiGET(url)
            let medias = JSONHelper.dictArray(data["medias"])
            if medias.isEmpty { break }
            for track in medias.compactMap(mapMedia) where seenIDs.insert(track.id).inserted {
                tracks.append(track)
            }
            // has_more 明确为假即拉全；字段缺失时以不足一页为结束条件
            if JSONHelper.int(data["has_more"]) == 0
                || (data["has_more"] as? Bool) == false { break }
            if data["has_more"] == nil, medias.count < 40 { break }
            page += 1
        }
        return tracks
    }

    private static func mapMedia(_ media: JSONDict) -> Track? {
        // type 2 = 视频；已失效稿件 title 含“已失效”
        guard let bvid = JSONHelper.string(media["bvid"]) else { return nil }
        let upper = JSONHelper.dict(media["upper"])
        let cover = JSONHelper.string(media["cover"])
        return Track(
            id: "bilibili-\(bvid)",
            title: JSONHelper.string(media["title"]) ?? "未知视频",
            artist: upper.flatMap { JSONHelper.string($0["name"]) } ?? "UP主",
            album: "Bilibili",
            artworkURL: cover.map { $0.hasPrefix("http") ? $0 : "https:" + $0 },
            duration: JSONHelper.int(media["duration"]).map { Double($0) },
            source: "bilibili",
            externalURL: "https://www.bilibili.com/video/\(bvid)",
            resolveKey: "bilibili:\(bvid)|"
        )
    }

    // MARK: - 搜索

    static func search(_ query: String) async throws -> [Track] {
        guard let url = await wbiURL(
            "https://api.bilibili.com/x/web-interface/wbi/search/type",
            [("search_type", "video"), ("keyword", query), ("page", "1"),
             ("order", "totalrank")]) else {
            throw PlatformError.message("请求地址无效。")
        }
        let data = try await apiGET(url)
        return JSONHelper.dictArray(data["result"]).compactMap { item in
            guard let bvid = JSONHelper.string(item["bvid"]) else { return nil }
            let title = (JSONHelper.string(item["title"]) ?? "未知视频")
                .replacingOccurrences(of: "<em class=\"keyword\">", with: "")
                .replacingOccurrences(of: "</em>", with: "")
            return Track(
                id: "bilibili-\(bvid)",
                title: title,
                artist: JSONHelper.string(item["author"]) ?? "UP主",
                album: "Bilibili",
                artworkURL: JSONHelper.string(item["pic"]).map {
                    $0.hasPrefix("http") ? $0 : "https:" + $0
                },
                source: "bilibili",
                externalURL: "https://www.bilibili.com/video/\(bvid)",
                resolveKey: "bilibili:\(bvid)|"
            )
        }
    }

    // MARK: - 播放取链（音频）

    static func playbackURL(bvid: String, cid: String,
                            quality: AudioQuality) async throws -> (URL, String)? {
        var cidValue = cid
        if cidValue.isEmpty {
            guard let viewURL = await wbiURL(
                "https://api.bilibili.com/x/web-interface/wbi/view", [("bvid", bvid)]) else {
                return nil
            }
            let view: JSONDict
            if let signed = try? await apiGET(viewURL) {
                view = signed
            } else if let plainURL = JSONHelper.queryURL(
                "https://api.bilibili.com/x/web-interface/view", [("bvid", bvid)]) {
                view = try await apiGET(plainURL)
            } else {
                return nil
            }
            cidValue = JSONHelper.string(view["cid"]) ?? ""
            if cidValue.isEmpty {
                let pages = JSONHelper.dictArray(view["pages"])
                cidValue = pages.first.flatMap { JSONHelper.string($0["cid"]) } ?? ""
            }
            guard !cidValue.isEmpty else { return nil }
        }
        // fnval=16 请求 DASH，取音频流；音质档位对应音频码率偏好
        guard let url = JSONHelper.queryURL(
            "https://api.bilibili.com/x/player/playurl",
            [("bvid", bvid), ("cid", cidValue), ("fnval", "4048"),
             ("fnver", "0"), ("fourk", "1")]) else { return nil }
        let data = try await apiGET(url)
        if let dash = JSONHelper.dict(data["dash"]) {
            var audios = JSONHelper.dictArray(dash["audio"])
            if let dolby = JSONHelper.dict(dash["dolby"]) {
                audios += JSONHelper.dictArray(dolby["audio"])
            }
            if let flac = JSONHelper.dict(dash["flac"]),
               let flacAudio = JSONHelper.dict(flac["audio"]) {
                audios.append(flacAudio)
            }
            if !audios.isEmpty {
                let sorted = audios.sorted {
                    (JSONHelper.int($0["bandwidth"]) ?? 0) < (JSONHelper.int($1["bandwidth"]) ?? 0)
                }
                let chosen: JSONDict
                switch quality {
                case .standard:
                    chosen = sorted.first ?? audios[0]
                case .high, .auto:
                    chosen = sorted.count > 1 ? sorted[sorted.count - 2] : (sorted.last ?? audios[0])
                case .lossless:
                    chosen = sorted.last ?? audios[0]
                }
                if let base = JSONHelper.string(JSONHelper.first(chosen, ["baseUrl", "base_url"])),
                   let audioURL = URL(string: base) {
                    let kbps = (JSONHelper.int(chosen["bandwidth"]) ?? 0) / 1000
                    return (audioURL, kbps > 0 ? "Bilibili 音频 \(kbps)k" : "Bilibili 音频")
                }
            }
        }
        // 兜底：MP4 直链（durl）
        if let first = JSONHelper.dictArray(data["durl"]).first,
           let urlText = JSONHelper.string(first["url"]),
           let mp4URL = URL(string: urlText) {
            return (mp4URL, "Bilibili 音频")
        }
        return nil
    }
}
