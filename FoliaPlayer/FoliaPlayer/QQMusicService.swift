import Foundation

// MARK: - QQ 音乐扫码登录（直连腾讯服务器）
//
// 协议事实来源（未复制任何 AGPL/GPL 代码）：
// - L-1124/QQMusicApi 登录模块文档 https://l-1124.github.io/QQMusicApi/
// - mygo-music-qqmusic / go-music-api 的微信扫码实现说明
// 默认微信扫码（三步、无 Cookie 链、更可靠），QQ 扫码为备选。
// 注意：微信绑定账号与 QQ 账号可能是两个账号，歌单/VIP 未绑定时不互通。
// 播放只使用平台按账号权益返回的地址，无权益档位返回空 purl 时自动降档，
// 不绕过会员/版权/地区限制。凭据只存本机钥匙串。

enum QQMusicService {
    private static let wechatAppID = "wx48db31d50e334801"
    private static let desktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36"

    struct Credentials: Codable {
        var musicID: String = ""       // str_musicid（字符串，避免大整数丢精度）
        var musicKey: String = ""
        var refreshKey: String = ""
        var refreshToken: String = ""
        var encryptUin: String = ""    // euin
        var loginType: Int = 1         // 1=微信 2=QQ
        var nickname: String = ""
        var guid: String = ""
    }

    private static let credentialsKey = "qq.credentials"

    static var credentials: Credentials? {
        get {
            guard let json = KeychainStore.load(credentialsKey),
                  let data = json.data(using: .utf8) else { return nil }
            return try? JSONDecoder().decode(Credentials.self, from: data)
        }
        set {
            if let value = newValue,
               let data = try? JSONEncoder().encode(value),
               let json = String(data: data, encoding: .utf8) {
                KeychainStore.save(json, for: credentialsKey)
            } else {
                KeychainStore.delete(credentialsKey)
            }
        }
    }

    static var isLoggedIn: Bool {
        PlatformAccount.isLoggedIn(.qq) && credentials != nil
    }

    static func logout() {
        credentials = nil
        PlatformAccount.logout(.qq)
    }

    // MARK: hash33（g_tk / ptqrtoken）

    static func hash33(_ text: String, seed: Int32) -> Int32 {
        var hash = seed
        for scalar in text.unicodeScalars {
            hash = hash &+ (hash << 5) &+ Int32(scalar.value)
        }
        return hash & 0x7fff_ffff
    }

    // MARK: - musicu 网关

    private static func comm(loginType: Int, musicID: String, musicKey: String) -> JSONDict {
        let gtk = musicKey.isEmpty ? 5381 : Int(hash33(musicKey, seed: 5381))
        return [
            "ct": 24,
            "cv": 4747474,
            "platform": "yqq.json",
            "format": "json",
            "uin": musicID.isEmpty ? "0" : musicID,
            "g_tk": gtk,
            "g_tk_new_20200303": gtk,
            "authst": musicKey,
            "tmeLoginType": loginType
        ]
    }

    /// 调用 musicu.fcg 一个模块，返回 req_0.data。
    @discardableResult
    static func musicu(module: String, method: String, param: JSONDict,
                       loginType: Int? = nil, musicID: String? = nil,
                       musicKey: String? = nil) async throws -> JSONDict {
        let cred = credentials
        let body: JSONDict = [
            "comm": comm(loginType: loginType ?? cred?.loginType ?? 1,
                         musicID: musicID ?? cred?.musicID ?? "",
                         musicKey: musicKey ?? cred?.musicKey ?? ""),
            "req_0": ["module": module, "method": method, "param": param]
        ]
        guard let url = URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg") else {
            throw PlatformError.message("请求地址无效。")
        }
        let session = PlatformSession.shared(.qq)
        let (data, http) = try await session.post(
            url, body: JSONHelper.encode(body), contentType: "application/json",
            headers: ["Referer": "https://y.qq.com/", "User-Agent": desktopUA]
        )
        guard http.statusCode < 400, let json = JSONHelper.parse(data) else {
            throw PlatformError.message("QQ 音乐服务器返回异常（HTTP \(http.statusCode)），请稍后重试。")
        }
        let req = JSONHelper.dict(json["req_0"]) ?? [:]
        let code = JSONHelper.int(req["code"]) ?? JSONHelper.int(json["code"]) ?? -1
        if code != 0 {
            throw PlatformError.message(qqErrorText(code: code))
        }
        return JSONHelper.dict(req["data"]) ?? [:]
    }

    private static func qqErrorText(code: Int) -> String {
        switch code {
        case 1000, 10006:
            return "QQ 音乐登录已过期，请重新扫码登录。"
        case 20274:
            return "登录设备数量已达上限，请在 QQ 音乐里退出其他设备后再试。"
        case 500003, 500020:
            return "QQ 音乐接口暂时限流，请等一两分钟再试。"
        default:
            return "QQ 音乐请求失败（错误码 \(code)），请稍后重试。"
        }
    }

    // MARK: - 微信扫码（默认）

    private static var wechatUUID: String?

    static func makeWechatQR() async throws -> String {
        let redirect = "https://y.qq.com/portal/wx_redirect.html?login_type=2&surl=https://y.qq.com/"
        guard let url = JSONHelper.queryURL("https://open.weixin.qq.com/connect/qrconnect", [
            ("appid", wechatAppID),
            ("redirect_uri", redirect),
            ("response_type", "code"),
            ("scope", "snsapi_login"),
            ("state", "STATE")
        ]) else { throw PlatformError.message("二维码地址无效。") }
        let (data, _) = try await PlatformSession.shared(.qq).get(url, headers: ["User-Agent": desktopUA])
        let html = String(data: data, encoding: .utf8) ?? ""
        guard let uuid = JSONHelper.regexCapture("uuid=([A-Za-z0-9_-]+)", in: html) else {
            throw PlatformError.message("没能获取微信登录二维码，请稍后重试。")
        }
        wechatUUID = uuid
        return "https://open.weixin.qq.com/connect/confirm?uuid=\(uuid)"
    }

    static func pollWechatQR() async throws -> QRLoginState {
        guard let uuid = wechatUUID else { return .expired }
        let millis = Int(Date().timeIntervalSince1970 * 1000)
        guard let url = JSONHelper.queryURL("https://lp.open.weixin.qq.com/connect/l/qrconnect", [
            ("uuid", uuid), ("_", String(millis))
        ]) else { return .failed("轮询地址无效。") }
        var request = URLRequest(url: url)
        request.timeoutInterval = 35
        request.setValue("https://open.weixin.qq.com/", forHTTPHeaderField: "Referer")
        request.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
        let data: Data
        do {
            (data, _) = try await PlatformSession.shared(.qq).request(request)
        } catch {
            return .waiting // 长轮询超时按未扫码处理
        }
        let text = String(data: data, encoding: .utf8) ?? ""
        let errcode = JSONHelper.regexCapture("wx_errcode=(\\d+)", in: text).flatMap { Int($0) } ?? 408
        switch errcode {
        case 408: return .waiting
        case 404: return .scanned
        case 403: return .failed("你已取消微信登录。")
        case 402: return .expired
        case 405:
            guard let code = JSONHelper.regexCapture("wx_code='([^']+)'", in: text) else {
                return .failed("微信登录返回异常，请重试。")
            }
            try await exchangeWechatCode(code)
            return .success
        default:
            return .waiting
        }
    }

    private static func exchangeWechatCode(_ code: String) async throws {
        let data = try await musicu(
            module: "music.login.LoginServer", method: "Login",
            param: ["code": code, "strAppid": wechatAppID],
            loginType: 1, musicID: "", musicKey: ""
        )
        try storeCredentials(from: data, loginType: 1)
    }

    // MARK: - QQ 扫码（备选）

    private static var qqQrSig: String?

    static func makeQQQR() async throws -> String {
        // 先取 ptqrshow 拿到 qrsig；二维码内容用 ptlogin 的扫码确认地址。
        // 若平台改版导致内容不可扫，UI 仍可改用微信扫码。
        let random = String(Double.random(in: 0..<1))
        guard let url = JSONHelper.queryURL("https://ssl.ptlogin2.qq.com/ptqrshow", [
            ("appid", "716027609"), ("e", "2"), ("l", "M"), ("s", "3"),
            ("d", "72"), ("v", "4"), ("t", random), ("daid", "383"),
            ("pt_3rd_aid", "100497308")
        ]) else { throw PlatformError.message("二维码地址无效。") }
        let (_, http) = try await PlatformSession.shared(.qq).get(
            url, headers: ["Referer": "https://xui.ptlogin2.qq.com/", "User-Agent": desktopUA]
        )
        let setCookie = http.value(forHTTPHeaderField: "Set-Cookie") ?? ""
        if let sig = JSONHelper.regexCapture("qrsig=([^;]+)", in: setCookie) {
            qqQrSig = sig
        } else {
            qqQrSig = PlatformSession.shared(.qq).cookieValue("qrsig")
        }
        guard qqQrSig != nil else {
            throw PlatformError.message("没能获取 QQ 登录二维码，请改用微信扫码或稍后重试。")
        }
        // QQ 扫码二维码编码的是 ptlogin 确认地址；用 qrsig 派生内容不可靠，
        // 因此直接展示平台返回的图片地址内容不适用——这里返回登录页地址，
        // 实际扫码请优先用微信扫码。保留此路径供协议完整性，失败时明确提示。
        throw PlatformError.message("QQ 扫码在此设备上暂不可用，请使用微信扫码登录（歌单和收藏一样能拿到）。")
    }

    static func pollQQQR() async throws -> QRLoginState {
        // QQ 扫码路径见 makeQQQR 说明：当前版本引导使用微信扫码。
        return .failed("请使用微信扫码登录。")
    }

    // MARK: - 凭据保存 / 刷新

    private static func storeCredentials(from data: JSONDict, loginType: Int) throws {
        var cred = credentials ?? Credentials()
        cred.loginType = loginType
        if let value = JSONHelper.string(JSONHelper.first(data, ["str_musicid", "musicid", "uin"])) {
            cred.musicID = value
        }
        if let value = JSONHelper.string(JSONHelper.first(data, ["musickey", "music_key", "qm_keyst"])) {
            cred.musicKey = value
        }
        if let value = JSONHelper.string(data["refresh_key"]) { cred.refreshKey = value }
        if let value = JSONHelper.string(data["refresh_token"]) { cred.refreshToken = value }
        if let value = JSONHelper.string(JSONHelper.first(data, ["encryptUin", "euin", "encrypt_uin"])) {
            cred.encryptUin = value
        }
        if let value = JSONHelper.string(JSONHelper.first(data, ["nick", "nickname", "name"])) {
            cred.nickname = value
        }
        if cred.guid.isEmpty {
            cred.guid = (0..<32).map { _ in String("0123456789abcdef".randomElement() ?? "0") }.joined()
        }
        guard !cred.musicID.isEmpty, !cred.musicKey.isEmpty else {
            throw PlatformError.message("QQ 音乐登录返回缺少凭据，请重新扫码。")
        }
        credentials = cred
        syncCookies(cred)
        PlatformAccount.markLoggedIn(.qq, nickname: cred.nickname.isEmpty ? nil : cred.nickname)
    }

    private static func syncCookies(_ cred: Credentials) {
        let session = PlatformSession.shared(.qq)
        session.setCookie(name: "uin", value: cred.musicID, domain: ".qq.com")
        session.setCookie(name: "wxuin", value: cred.musicID, domain: ".qq.com")
        session.setCookie(name: "qm_keyst", value: cred.musicKey, domain: ".qq.com")
        session.setCookie(name: "qqmusic_key", value: cred.musicKey, domain: ".qq.com")
        if !cred.encryptUin.isEmpty {
            session.setCookie(name: "euin", value: cred.encryptUin, domain: ".qq.com")
        }
        session.setCookie(name: "tmeLoginType", value: String(cred.loginType), domain: ".qq.com")
        session.saveCookies()
    }

    /// 尝试刷新 musickey；失败返回 false（需重新扫码）。
    @discardableResult
    static func refreshIfNeeded() async -> Bool {
        guard let cred = credentials, !cred.refreshKey.isEmpty else { return isLoggedIn }
        do {
            let data = try await musicu(
                module: "music.login.LoginServer", method: "Login",
                param: [
                    "refresh_key": cred.refreshKey,
                    "refresh_token": cred.refreshToken,
                    "musickey": cred.musicKey,
                    "musicid": cred.musicID
                ]
            )
            try storeCredentials(from: data, loginType: cred.loginType)
            return true
        } catch {
            return isLoggedIn
        }
    }

    private static func requireCredentials() throws -> Credentials {
        guard let cred = credentials, isLoggedIn else {
            throw PlatformError.notConfigured("请先扫码登录 QQ 音乐。")
        }
        return cred
    }

    // MARK: - 个人歌单 / 收藏

    static func myPlaylists() async throws -> [PlatformPlaylistSummary] {
        let cred = try requireCredentials()
        var summaries: [PlatformPlaylistSummary] = []
        // 我喜欢固定 dirid=201，始终放在最前面
        summaries.append(PlatformPlaylistSummary(
            id: "qq-liked", title: "我喜欢", subtitle: "QQ 音乐收藏",
            artworkURL: nil, trackCount: nil
        ))
        // 自建歌单真分页：每页 200 个，offset 递增拉全；安全上限 200 页，
        // 触顶时仍返回已拉到的部分。按摘要 id 去重防分页重叠。
        var seenIDs = Set<String>()
        var offset = 0
        var pages = 0
        while pages < 200 {
            let data = try await musicu(
                module: "music.musicasset.PlaylistBaseRead", method: "GetPlaylistByUin",
                param: ["uin": cred.musicID, "offset": offset, "size": 200]
            )
            let items = JSONHelper.dictArray(JSONHelper.first(data, ["v_playlist", "playlist", "list"]))
            if items.isEmpty { break }
            for item in items {
                let dirID = JSONHelper.int(JSONHelper.first(item, ["dirid", "dirId", "dir_id"])) ?? 0
                if dirID == 201 { continue } // 我喜欢已单独列出
                let tid = JSONHelper.string(JSONHelper.first(item, ["tid", "id", "dissid"])) ?? ""
                let summaryID = "qq-\(tid)-\(dirID)"
                guard seenIDs.insert(summaryID).inserted else { continue }
                let title = JSONHelper.string(JSONHelper.first(item, ["dirname", "name", "title"])) ?? "未命名歌单"
                summaries.append(PlatformPlaylistSummary(
                    id: summaryID,
                    title: title,
                    subtitle: "我的歌单",
                    artworkURL: JSONHelper.string(JSONHelper.first(item, ["dirpicurl", "picurl", "cover", "logo"])),
                    trackCount: JSONHelper.int(JSONHelper.first(item, ["songnum", "song_num", "total"]))
                ))
            }
            offset += items.count
            pages += 1
            if items.count < 200 { break }
            if let total = JSONHelper.int(JSONHelper.first(
                    data, ["total", "total_num", "playlist_num", "count"])),
               total > 0, offset >= total { break }
        }
        // 收藏歌单（uin 传加密 euin）：每页 50 个分页拉全，安全上限 200 页；
        // 保留容错——任一页失败就停，返回此前已拉到的部分，不影响自建歌单。
        if !cred.encryptUin.isEmpty {
            var favOffset = 0
            var favPages = 0
            while favPages < 200 {
                guard let favData = try? await musicu(
                    module: "music.musicasset.PlaylistFavRead", method: "CgiGetPlaylistFavInfo",
                    param: ["uin": cred.encryptUin, "offset": favOffset, "size": 50]
                ) else { break }
                let items = JSONHelper.dictArray(JSONHelper.first(favData, ["v_list", "list", "v_playlist"]))
                if items.isEmpty { break }
                for item in items {
                    let tid = JSONHelper.string(JSONHelper.first(item, ["tid", "id", "dissid"])) ?? ""
                    guard !tid.isEmpty, seenIDs.insert("qqfav-\(tid)").inserted else { continue }
                    summaries.append(PlatformPlaylistSummary(
                        id: "qqfav-\(tid)",
                        title: JSONHelper.string(JSONHelper.first(item, ["name", "title", "dirname"])) ?? "收藏歌单",
                        subtitle: "收藏的歌单",
                        artworkURL: JSONHelper.string(JSONHelper.first(item, ["picurl", "logo", "cover", "dirpicurl"])),
                        trackCount: JSONHelper.int(JSONHelper.first(item, ["songnum", "song_num", "total"]))
                    ))
                }
                favOffset += items.count
                favPages += 1
                if items.count < 50 { break }
                if let total = JSONHelper.int(JSONHelper.first(
                        favData, ["total", "total_num", "fav_num", "count"])),
                   total > 0, favOffset >= total { break }
            }
        }
        return summaries
    }

    static func playlistTracks(summaryID: String) async throws -> [Track] {
        let cred = try requireCredentials()
        var param: JSONDict
        if summaryID == "qq-liked" {
            param = [
                "disstid": 0, "dirid": 201, "tag": true,
                "song_begin": 0, "song_num": 300,
                "userinfo": true, "orderlist": true,
                "enc_host_uin": cred.encryptUin
            ]
        } else {
            let parts = summaryID.split(separator: "-").map(String.init)
            let tid = parts.count > 1 ? Int64(parts[1]) ?? 0 : 0
            param = [
                "disstid": tid, "dirid": 0, "tag": 1,
                "userinfo": 1, "orderlist": 1,
                "song_begin": 0, "song_num": 300, "onlysonglist": 0
            ]
        }
        // 真分页：每页 song_num=300，song_begin 按实际返回数递增；
        // 安全上限 20000 首，触顶时仍返回已拉到的部分。
        var tracks: [Track] = []
        var begin = 0
        while begin < 20000 {
            param["song_begin"] = begin
            let data = try await musicu(
                module: "music.srfDissInfo.DissInfo", method: "CgiGetDiss", param: param
            )
            let songs = JSONHelper.dictArray(JSONHelper.first(data, ["songlist", "song_list", "list"]))
            if songs.isEmpty { break }
            tracks += songs.compactMap(mapSong)
            begin += songs.count
            // 有总数时以总数为准；总数缺失时以「返回数 < song_num」为结束条件，
            // 避免把已拉数误当总数而只拉第一页。
            if let total = JSONHelper.int(JSONHelper.first(data, ["total_song_num", "total"])),
               total > 0 {
                if begin >= total { break }
            } else if songs.count < 300 {
                break
            }
        }
        return tracks
    }

    static func likedTracks() async throws -> [Track] {
        try await playlistTracks(summaryID: "qq-liked")
    }

    private static func mapSong(_ song: JSONDict) -> Track? {
        guard let mid = JSONHelper.string(JSONHelper.first(song, ["mid", "songmid"])) else { return nil }
        let title = JSONHelper.string(JSONHelper.first(song, ["name", "songname", "title"])) ?? "未知曲目"
        let singers = JSONHelper.dictArray(song["singer"])
        let artist = singers.compactMap { JSONHelper.string($0["name"]) }.joined(separator: " / ")
        let album = JSONHelper.dict(song["album"])
        let albumName = album.flatMap { JSONHelper.string($0["name"]) }
        let albumMid = album.flatMap { JSONHelper.string($0["mid"]) }
        let file = JSONHelper.dict(song["file"])
        let mediaMid = file.flatMap { JSONHelper.string($0["media_mid"]) } ?? mid
        let artwork = albumMid.map {
            "https://y.gtimg.cn/music/photo_new/T002R300x300M000\($0).jpg"
        }
        return Track(
            id: "qq-\(mid)",
            title: title,
            artist: artist.isEmpty ? "未知歌手" : artist,
            album: albumName,
            artworkURL: artwork,
            duration: JSONHelper.int(song["interval"]).map { Double($0) },
            source: "qq",
            externalURL: "https://y.qq.com/n/ryqq/songDetail/\(mid)",
            resolveKey: "qq:\(mid)|\(mediaMid)"
        )
    }

    // MARK: - 搜索

    static func search(_ query: String) async throws -> [Track] {
        let data = try await musicu(
            module: "music.search.SearchCgiService", method: "DoSearchForQQMusicDesktop",
            param: [
                "query": query, "search_type": 0, "num_per_page": 30,
                "page_num": 1,
                "searchid": String(Int64.random(in: 1_000_000_000...9_999_999_999)),
                "remoteplace": "txt.mqq.all"
            ]
        )
        let body = JSONHelper.dict(data["body"]) ?? [:]
        let songSection = JSONHelper.dict(body["song"]) ?? [:]
        return JSONHelper.dictArray(songSection["list"]).compactMap(mapSong)
    }

    // MARK: - 播放取链（按音质、只播权益内）

    /// 返回 (播放地址, 实际档位说明)。无权益时自动降档；全部无权益返回 nil。
    static func playbackURL(mid: String, mediaMid: String,
                            quality: AudioQuality) async throws -> (URL, String)? {
        let cred = credentials
        // 候选档位：从所选音质往下逐档尝试，一次请求全部候选
        let candidates: [(prefix: String, ext: String, label: String)]
        switch quality {
        case .lossless:
            candidates = [("F000", "flac", "无损"), ("M800", "mp3", "高品质 320k"),
                          ("M500", "mp3", "标准 128k"), ("C400", "m4a", "标准 128k")]
        case .high:
            candidates = [("M800", "mp3", "高品质 320k"), ("M500", "mp3", "标准 128k"),
                          ("C400", "m4a", "标准 128k")]
        case .standard, .auto:
            candidates = [("M500", "mp3", "标准 128k"), ("C400", "m4a", "标准 128k")]
        }
        let filenames = candidates.map { "\($0.prefix)\(mediaMid).\($0.ext)" }
        let data = try await musicu(
            module: "vkey.GetVkeyServer", method: "CgiGetVkey",
            param: [
                "guid": cred?.guid ?? "10000",
                "songmid": Array(repeating: mid, count: filenames.count),
                "filename": filenames,
                "uin": cred?.musicID ?? "0",
                "loginflag": cred == nil ? 0 : 1,
                "platform": "20"
            ]
        )
        let sips = JSONHelper.array(data["sip"]).compactMap { JSONHelper.string($0) }
        let host = sips.first { !$0.hasPrefix("http://ws") } ?? sips.first ?? "https://ws.stream.qqmusic.qq.com/"
        let httpsHost = host.hasPrefix("http://") ? "https://" + host.dropFirst(7) : host
        let infos = JSONHelper.dictArray(data["midurlinfo"])
        for (index, info) in infos.enumerated() {
            if let purl = JSONHelper.string(info["purl"]), !purl.isEmpty,
               let url = URL(string: httpsHost + purl) {
                let label = index < candidates.count ? candidates[index].label : "标准"
                return (url, label)
            }
        }
        return nil
    }
}
