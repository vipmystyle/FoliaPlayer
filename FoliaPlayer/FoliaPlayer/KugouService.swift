import Foundation
import CryptoKit

// MARK: - 酷狗音乐扫码登录（直连酷狗服务器）
//
// 协议事实来源（仅依据公开接口字段/签名规则独立实现，未复制任何
// AGPL/GPL 代码）：KuGouMusicApi 公开文档与社区公开的网关签名规则。
// - 二维码：login-user.kugou.com/v2/qrcode（网页端 appid=1014，
//   二维码内容为 h5.kugou.com 登录页 + qrcode key）
// - 轮询：/v2/get_userinfo_qrcode，data.status：0 过期 / 1 等待 /
//   2 已扫码待确认 / 4 成功（返回 token + userid）
// - 个人歌单：gateway.kugou.com/v7/get_all_list（x-router 路由）
// - 歌单歌曲：/pubsongs/v2/get_other_list_file_nofilt（collection_ id）
// - 播放：gateway.kugou.com/v5/url，按所选音质请求，
//   只播放酷狗按账号权益返回的地址；无权益自动降档。
// 签名：MD5(盐 + 按 key 排序的 k=v 拼接 + 请求体 + 盐)。
// token/userid 只存本机钥匙串；mid/dev 为随机生成的客户端标识，
// 不是设备标识，不收集任何个人信息。

enum KugouService {
    private static let appID = "1005"
    private static let clientVer = "20489"
    private static let gatewaySalt = "OIlwieks28dk2k092lksi2UIkp"
    private static let webSalt = "NVPh5oo715z5DIWAeQlhMDsWXXQV4hwt"
    private static let userAgent = "Android9-AndroidPhone-20489-18-0-playlist-wifi"

    static var isLoggedIn: Bool {
        PlatformAccount.isLoggedIn(.kugou)
            && KeychainStore.load(CredentialKeys.kugouToken) != nil
    }

    static func logout() {
        qrKey = nil
        PlatformAccount.logout(.kugou) // 含 token/userid 与 Cookie 清除
    }

    // MARK: - 随机客户端标识（非设备标识）

    private static var clientMid: String {
        if let saved = KeychainStore.load("kugou.clientMid"), saved.count == 32 {
            return saved
        }
        let value = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        KeychainStore.save(value, for: "kugou.clientMid")
        return value
    }

    private static var clientUUID: String {
        if let saved = KeychainStore.load("kugou.clientUUID"), !saved.isEmpty {
            return saved
        }
        let value = UUID().uuidString.lowercased()
        KeychainStore.save(value, for: "kugou.clientUUID")
        return value
    }

    private static var clientDev: String {
        if let saved = KeychainStore.load("kugou.clientDev"), saved.count == 10 {
            return saved
        }
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        let value = String((0..<10).map { _ in letters.randomElement() ?? "A" })
        KeychainStore.save(value, for: "kugou.clientDev")
        return value
    }

    // MARK: - 签名与请求

    private static func md5Hex(_ text: String) -> String {
        Insecure.MD5.hash(data: Data(text.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    private static func signature(salt: String, params: [String: String], body: String = "") -> String {
        let joined = params.keys.sorted().map { "\($0)=\(params[$0] ?? "")" }.joined()
        return md5Hex(salt + joined + body + salt)
    }

    private static func signedURL(_ base: String, params: [String: String],
                                  salt: String, body: String = "") -> URL? {
        var all = params
        all["signature"] = signature(salt: salt, params: params, body: body)
        return JSONHelper.queryURL(base, all.keys.sorted().map { ($0, all[$0] ?? "") })
    }

    private static var headers: [String: String] {
        ["Referer": "https://www.kugou.com/", "User-Agent": userAgent]
    }

    private static func getJSON(_ url: URL, extraHeaders: [String: String] = [:]) async throws -> JSONDict {
        var allHeaders = headers
        for (key, value) in extraHeaders { allHeaders[key] = value }
        let (data, http) = try await PlatformSession.shared(.kugou).get(url, headers: allHeaders)
        guard let json = JSONHelper.parse(data) else {
            throw PlatformError.message("酷狗服务器返回异常（HTTP \(http.statusCode)），请稍后重试。")
        }
        return json
    }

    /// 网关请求：公众参数 + 签名，x-router 路由到具体业务域名。
    private static func gateway(path: String, router: String?,
                                params: [String: String],
                                body: String? = nil) async throws -> JSONDict {
        let clientTime = String(Int(Date().timeIntervalSince1970))
        var query: [String: String] = [
            "appid": appID,
            "clientver": clientVer,
            "clienttime": clientTime,
            "dfid": "-",
            "mid": clientMid,
            "uuid": "-"
        ]
        for (key, value) in params { query[key] = value }
        guard let url = signedURL("https://gateway.kugou.com" + path,
                                  params: query, salt: gatewaySalt, body: body ?? "") else {
            throw PlatformError.message("请求地址无效。")
        }
        var extra: [String: String] = [
            "mid": clientMid, "dfid": query["dfid"] ?? "-",
            "clienttime": clientTime,
            "kg-rc": "1", "kg-thash": "5d816a0", "kg-rec": "1",
            "kg-rf": "B9EDA08A64250DEFFBCADDEE00F8F25F"
        ]
        if let router = router { extra["x-router"] = router }
        let json: JSONDict
        if let body = body {
            var allHeaders = headers
            for (key, value) in extra { allHeaders[key] = value }
            let (data, http) = try await PlatformSession.shared(.kugou).post(
                url, body: Data(body.utf8),
                contentType: "application/json;charset=utf-8", headers: allHeaders)
            guard let parsed = JSONHelper.parse(data) else {
                throw PlatformError.message("酷狗服务器返回异常（HTTP \(http.statusCode)），请稍后重试。")
            }
            json = parsed
        } else {
            json = try await getJSON(url, extraHeaders: extra)
        }
        let errorCode = JSONHelper.int(json["error_code"]) ?? 0
        if errorCode != 0 {
            let message = JSONHelper.string(JSONHelper.first(json, ["errmsg", "error_msg", "message"]))
                ?? "请求失败（\(errorCode)）"
            if message.contains("token") || errorCode == 20010 || errorCode == 20018 {
                throw PlatformError.message("酷狗登录已失效，请重新扫码登录。")
            }
            throw PlatformError.message("酷狗：\(message)")
        }
        return json
    }

    private static func requireCredentials() throws -> (token: String, userID: String) {
        guard let token = KeychainStore.load(CredentialKeys.kugouToken), !token.isEmpty,
              let userID = KeychainStore.load(CredentialKeys.kugouUserID), !userID.isEmpty else {
            throw PlatformError.notConfigured("请先扫码登录酷狗音乐。")
        }
        return (token, userID)
    }

    // MARK: - 扫码登录

    private static var qrKey: String?

    static func makeQR() async throws -> String {
        let params: [String: String] = [
            "appid": "1014",
            "clientver": clientVer,
            "clienttime": String(Int(Date().timeIntervalSince1970 * 1000)),
            "dfid": "-",
            "mid": clientMid,
            "uuid": clientUUID,
            "type": "1",
            "plat": "4",
            "srcappid": "2919",
            "qrcode_txt": "https://h5.kugou.com/apps/loginQRCode/html/index.html?appid=\(appID)&"
        ]
        guard let url = signedURL("https://login-user.kugou.com/v2/qrcode",
                                  params: params, salt: webSalt) else {
            throw PlatformError.message("请求地址无效。")
        }
        let json = try await getJSON(url)
        let data = JSONHelper.dict(json["data"]) ?? json
        guard let key = JSONHelper.string(JSONHelper.first(data, ["qrcode", "qrcode_key", "key", "qrcode_img", "url"])),
              !key.isEmpty else {
            throw PlatformError.message("没能获取酷狗登录二维码，请稍后重试。")
        }
        qrKey = key
        return "https://h5.kugou.com/apps/loginQRCode/html/index.html?appid=\(appID)&qrcode=\(key)"
    }

    static func pollQR() async throws -> QRLoginState {
        guard let key = qrKey else { return .expired }
        let params: [String: String] = [
            "appid": appID,
            "clientver": clientVer,
            "clienttime": String(Int(Date().timeIntervalSince1970 * 1000)),
            "dfid": "-",
            "mid": clientMid,
            "uuid": clientUUID,
            "plat": "4",
            "srcappid": "2919",
            "qrcode": key,
            "dev": clientDev
        ]
        guard let url = signedURL("https://login-user.kugou.com/v2/get_userinfo_qrcode",
                                  params: params, salt: webSalt) else { return .expired }
        let json: JSONDict
        do {
            json = try await getJSON(url)
        } catch {
            return .waiting // 轮询偶发网络错误不打断，下一轮再试
        }
        let data = JSONHelper.dict(json["data"]) ?? [:]
        let status = JSONHelper.int(data["status"]) ?? 1
        switch status {
        case 0:
            return .expired
        case 1:
            return .waiting
        case 2:
            return .scanned
        case 4:
            guard let token = JSONHelper.string(data["token"]), !token.isEmpty,
                  let userID = JSONHelper.string(data["userid"]), !userID.isEmpty else {
                return .failed("酷狗登录成功但没拿到令牌，请刷新二维码重试。")
            }
            if let dfid = JSONHelper.string(data["dfid"]), !dfid.isEmpty {
                KeychainStore.save(dfid, for: "kugou.dfid")
            }
            KeychainStore.save(token, for: CredentialKeys.kugouToken)
            KeychainStore.save(userID, for: CredentialKeys.kugouUserID)
            let session = PlatformSession.shared(.kugou)
            session.setCookie(name: "token", value: token, domain: ".kugou.com")
            session.setCookie(name: "userid", value: userID, domain: ".kugou.com")
            let nickname = JSONHelper.string(JSONHelper.first(data, ["nickname", "username"]))
            PlatformAccount.markLoggedIn(.kugou, nickname: nickname)
            qrKey = nil
            return .success
        default:
            return .waiting
        }
    }

    // MARK: - 我的歌单与收藏

    static func myPlaylists() async throws -> [PlatformPlaylistSummary] {
        let credentials = try requireCredentials()
        // 真分页：每页 30 个；安全上限 200 页，触顶时仍返回已拉到的部分。
        var summaries: [PlatformPlaylistSummary] = []
        var seenIDs = Set<String>()
        var page = 1
        while page <= 200 {
            let bodyObject: [String: Any] = [
                "userid": Int64(credentials.userID) ?? 0,
                "token": credentials.token,
                "total_ver": 979,
                "type": 2,
                "page": page,
                "pagesize": 30
            ]
            let body = String(data: JSONHelper.encode(bodyObject), encoding: .utf8) ?? "{}"
            let json = try await gateway(
                path: "/v7/get_all_list",
                router: "cloudlist.service.kugou.com",
                params: ["plat": "1", "userid": credentials.userID, "token": credentials.token],
                body: body)
            let data = JSONHelper.dict(json["data"]) ?? [:]
            var items = JSONHelper.dictArray(data["info"])
            if items.isEmpty { items = JSONHelper.dictArray(data["list"]) }
            if items.isEmpty { break }
            var addedCount = 0
            for item in items {
                guard let id = JSONHelper.string(JSONHelper.first(
                        item, ["global_collection_id", "specialid", "listid", "list_id"])),
                      id != "0", seenIDs.insert(id).inserted else { continue }
                addedCount += 1
                var title = JSONHelper.string(JSONHelper.first(
                    item, ["name", "specialname", "listname"])) ?? "酷狗歌单"
                let isLiked = title.contains("我喜欢") || title.contains("喜欢的音乐")
                    || JSONHelper.int(item["is_def"]) == 1
                    || JSONHelper.string(item["listid"]) == "2"
                if isLiked { title = "我喜欢的音乐" }
                let cover = JSONHelper.string(JSONHelper.first(item, ["pic", "imgurl", "cover"]))
                    .map { $0.replacingOccurrences(of: "{size}", with: "400") }
                summaries.append(PlatformPlaylistSummary(
                    id: "kugou-\(id)",
                    title: title,
                    subtitle: isLiked ? "酷狗收藏" : "酷狗歌单",
                    artworkURL: cover,
                    trackCount: JSONHelper.int(JSONHelper.first(
                        item, ["songcount", "count", "total", "song_count"]))
                ))
            }
            // 不足一页即拉全；整页都是已见 id 说明服务器在重复返回，也停
            if items.count < 30 || addedCount == 0 { break }
            page += 1
        }
        // 「我喜欢」排最前
        return summaries.sorted { lhs, rhs in
            (lhs.title == "我喜欢的音乐") && (rhs.title != "我喜欢的音乐")
        }
    }

    static func playlistTracks(summaryID: String) async throws -> [Track] {
        let listID = summaryID.hasPrefix("kugou-")
            ? String(summaryID.dropFirst("kugou-".count)) : summaryID
        if listID.allSatisfy({ $0.isNumber }) {
            return try await numericPlaylistTracks(specialID: listID)
        }
        return try await collectionPlaylistTracks(collectionID: listID)
    }

    /// 新版 collection_ 歌单歌曲（网关接口，begin_idx 是偏移）。
    private static func collectionPlaylistTracks(collectionID: String) async throws -> [Track] {
        // 真分页：每页 300 首，begin_idx 按实际返回数递增；
        // 安全上限 20000 首，触顶时仍返回已拉到的部分。
        var tracks: [Track] = []
        var begin = 0
        let pageSize = 300
        while begin < 20000 {
            let json = try await gateway(
                path: "/pubsongs/v2/get_other_list_file_nofilt",
                router: nil,
                params: [
                    "global_collection_id": collectionID,
                    "begin_idx": String(begin),
                    "pagesize": String(pageSize),
                    "area_code": "1",
                    "plat": "1",
                    "type": "1",
                    "mode": "1",
                    "personal_switch": "1",
                    "userid": "0",
                    "module": "CloudMusic",
                    "need_sort": "1",
                    "need_rd": "0",
                    "extend_fields": "abtags,hot_cmt,popularization"
                ])
            let data = JSONHelper.dict(json["data"]) ?? [:]
            let songs = JSONHelper.dictArray(data["songs"])
            if songs.isEmpty { break }
            tracks += songs.compactMap(mapSong)
            let total = JSONHelper.int(data["count"]) ?? 0
            begin += songs.count
            if songs.count < pageSize || (total > 0 && begin >= total) { break }
        }
        return tracks
    }

    /// 老版数字 specialid 歌单歌曲。
    /// pagesize=-1 理论上一次返回全部，但服务端可能暗中按整页截断；
    /// 若返回数恰为整页值（50 的倍数），宽容地继续试下一页，
    /// 空页、无新增（按 hash 去重）或失败即停，返回已拉到的部分。
    /// 安全上限 200 页 / 20000 首。
    private static func numericPlaylistTracks(specialID: String) async throws -> [Track] {
        var tracks: [Track] = []
        var seenIDs = Set<String>()
        var page = 1
        while page <= 200, tracks.count < 20000 {
            guard let url = JSONHelper.queryURL(
                "https://mobileservice.kugou.com/api/v3/special/song",
                [("specialid", specialID), ("page", String(page)), ("pagesize", "-1"),
                 ("plat", "0"), ("version", "9108"), ("appid", appID),
                 ("clientver", "9108"), ("mid", clientMid)]) else {
                throw PlatformError.message("请求地址无效。")
            }
            let json: JSONDict
            if page == 1 {
                json = try await getJSON(url)
            } else if let next = try? await getJSON(url) {
                json = next
            } else {
                break // 后续页失败不丢已拉部分
            }
            let data = JSONHelper.dict(json["data"]) ?? [:]
            let items = JSONHelper.dictArray(data["info"])
            if items.isEmpty { break }
            var addedCount = 0
            for track in items.compactMap(mapSong) where seenIDs.insert(track.id).inserted {
                tracks.append(track)
                addedCount += 1
            }
            if addedCount == 0 { break }
            if let total = JSONHelper.int(JSONHelper.first(data, ["total", "count"])),
               total > 0, tracks.count >= total { break }
            // 返回数不是整页值，说明已一次拉全，不再多试
            if items.count % 50 != 0 { break }
            page += 1
        }
        return tracks
    }

    /// 宽容映射一首歌：字段名各版本不一，hash 是播放关键。
    /// resolveKey 编码：kugou:<标准hash>|<albumID>|<高品质hash>|<无损hash>
    private static func mapSong(_ item: JSONDict) -> Track? {
        guard let hash = JSONHelper.string(JSONHelper.first(
                item, ["hash", "FileHash", "filehash"])), !hash.isEmpty else { return nil }
        let albumID = JSONHelper.string(JSONHelper.first(
            item, ["album_id", "AlbumID", "albumid"])) ?? ""
        let hqHash = JSONHelper.string(JSONHelper.first(
            item, ["hash_320", "HQFileHash", "hqhash"])) ?? ""
        let sqHash = JSONHelper.string(JSONHelper.first(
            item, ["hash_flac", "SQFileHash", "sqhash", "hash_high"])) ?? ""
        let albumAudioID = JSONHelper.string(JSONHelper.first(
            item, ["album_audio_id", "MixSongID", "mixsongid", "audio_id"])) ?? ""
        var title = JSONHelper.string(JSONHelper.first(
            item, ["SongName", "songname", "name", "filename", "FileName"])) ?? "未知歌曲"
        var artist = JSONHelper.string(JSONHelper.first(
            item, ["SingerName", "singername", "author_name", "singer_name"])) ?? ""
        // filename / name 常为「歌手 - 歌名」
        if artist.isEmpty, let range = title.range(of: " - ") {
            artist = String(title[..<range.lowerBound])
            title = String(title[range.upperBound...])
        }
        if artist.isEmpty { artist = "未知歌手" }
        let cover = JSONHelper.string(JSONHelper.first(
            item, ["imgurl", "Image", "cover", "album_img", "trans_param"]))
            .map { $0.replacingOccurrences(of: "{size}", with: "400") }
        var duration: Double?
        if let seconds = JSONHelper.int(JSONHelper.first(item, ["Duration", "duration"])) {
            duration = Double(seconds)
        } else if let millis = JSONHelper.int(item["timelength"]), millis > 0 {
            duration = Double(millis) / 1000
        }
        return Track(
            id: "kugou-\(hash)",
            title: title,
            artist: artist,
            album: JSONHelper.string(JSONHelper.first(item, ["AlbumName", "album_name", "albumname"])),
            artworkURL: cover,
            duration: duration,
            source: "kugou",
            resolveKey: "kugou:\(hash)|\(albumID)|\(hqHash)|\(sqHash)|\(albumAudioID)"
        )
    }

    // MARK: - 搜索

    static func search(_ query: String) async throws -> [Track] {
        // 首选字段清晰的 song_search_v2（含各音质 hash）；失败回退签名搜索
        let userID = KeychainStore.load(CredentialKeys.kugouUserID) ?? "-1"
        if let url = JSONHelper.queryURL(
            "https://songsearch.kugou.com/song_search_v2",
            [("keyword", query), ("page", "1"), ("pagesize", "30"),
             ("userid", userID), ("clientver", clientVer),
             ("platform", "WebFilter"), ("tag", "em"), ("filter", "2"),
             ("iscorrection", "1"), ("privilege_filter", "0")]),
           let json = try? await getJSON(url) {
            let data = JSONHelper.dict(json["data"]) ?? [:]
            let lists = JSONHelper.dictArray(data["lists"])
            if !lists.isEmpty { return lists.compactMap(mapSong) }
        }
        let params: [String: String] = [
            "appid": "1014",
            "clientver": "1000",
            "clienttime": String(Int(Date().timeIntervalSince1970 * 1000)),
            "dfid": "-",
            "mid": clientMid,
            "uuid": clientUUID,
            "srcappid": "2919",
            "keyword": query,
            "page": "1",
            "pagesize": "30",
            "userid": "0",
            "platform": "WebFilter",
            "filter": "2",
            "iscorrection": "1",
            "privilege_filter": "0"
        ]
        guard let url = signedURL("https://complexsearch.kugou.com/v2/search/song",
                                  params: params, salt: webSalt) else {
            throw PlatformError.message("请求地址无效。")
        }
        let json = try await getJSON(url)
        let data = JSONHelper.dict(json["data"]) ?? [:]
        var lists = JSONHelper.dictArray(data["lists"])
        if lists.isEmpty { lists = JSONHelper.dictArray(data["info"]) }
        return lists.compactMap(mapSong)
    }

    // MARK: - 播放取链（按音质、按账号权益）

    /// payload 为 resolveKey 中 "kugou:" 之后的部分：
    /// 标准hash|albumID|高品质hash|无损hash|albumAudioID（后三者可空）。
    static func playbackURL(payload: String,
                            quality: AudioQuality) async throws -> (URL, String)? {
        let parts = payload.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard let standardHash = parts.first, !standardHash.isEmpty else { return nil }
        let albumID = parts.count > 1 ? parts[1] : ""
        let hqHash = parts.count > 2 ? parts[2] : ""
        let sqHash = parts.count > 3 ? parts[3] : ""
        let albumAudioID = parts.count > 4 ? parts[4] : ""

        // (请求音质参数, 用哪个 hash, 成功时的音质标签)
        var attempts: [(String, String, String)] = []
        switch quality {
        case .lossless:
            attempts.append(("flac", sqHash.isEmpty ? standardHash : sqHash, "无损 FLAC"))
            attempts.append(("320", hqHash.isEmpty ? standardHash : hqHash, "高品质 320k"))
            attempts.append(("128", standardHash, "标准 128k"))
        case .high, .auto:
            attempts.append(("320", hqHash.isEmpty ? standardHash : hqHash, "高品质 320k"))
            attempts.append(("128", standardHash, "标准 128k"))
        case .standard:
            attempts.append(("128", standardHash, "标准 128k"))
        }
        for attempt in attempts {
            if let url = try? await gatewaySongURL(hash: attempt.1, albumID: albumID,
                                                   albumAudioID: albumAudioID,
                                                   qualityParam: attempt.0) {
                return (url, attempt.2)
            }
        }
        // 兜底：老接口（标准音质）
        if let url = try? await legacySongURL(hash: standardHash) {
            return (url, "标准 128k")
        }
        return nil
    }

    /// 兼容旧调用签名（只有 hash + albumID 时）。
    static func playbackURL(hash: String, albumID: String,
                            quality: AudioQuality) async throws -> (URL, String)? {
        try await playbackURL(payload: "\(hash)|\(albumID)||", quality: quality)
    }

    private static func gatewaySongURL(hash: String, albumID: String,
                                       albumAudioID: String,
                                       qualityParam: String) async throws -> URL? {
        let credentials = try? requireCredentials()
        let userID = credentials?.userID ?? "0"
        let lowerHash = hash.lowercased()
        // key = md5(hash + salt + appid + mid + userid)；salt 为公开观察值，
        // 标准版是否完全一致需真账号验证，失败会降档/走兜底并明确提示
        let key = md5Hex(lowerHash + "185672dd44712f60bb1736df5a377e82"
                         + appID + clientMid + userID)
        var params: [String: String] = [
            "clientver": "11430",
            "dfid": KeychainStore.load("kugou.dfid") ?? "-",
            "hash": lowerHash,
            "album_id": albumID.isEmpty ? "0" : albumID,
            "album_audio_id": albumAudioID.isEmpty ? "0" : albumAudioID,
            "quality": qualityParam,
            "area_code": "1",
            "ssa_flag": "is_fromtrack",
            "version": "11430",
            "page_id": "151369488",
            "behavior": "play",
            "pid": "2",
            "cmd": "26",
            "pidversion": "3001",
            "IsFreePart": "0",
            "ppage_id": "463467626,350369493,788954147",
            "cdnBackup": "1",
            "module": "",
            "userid": userID,
            "key": key
        ]
        if let token = credentials?.token { params["token"] = token }
        let json = try await gateway(path: "/v5/url", router: "trackercdn.kugou.com",
                                     params: params)
        let data = JSONHelper.dict(json["data"]) ?? json
        if let text = JSONHelper.string(JSONHelper.first(data, ["url", "play_url", "playUrl"])),
           let url = URL(string: text), text.hasPrefix("http") {
            return url
        }
        for candidate in JSONHelper.array(data["url"]) + JSONHelper.array(data["backup_url"]) {
            if let text = candidate as? String, text.hasPrefix("http"),
               let url = URL(string: text) {
                return url
            }
        }
        return nil
    }

    private static func legacySongURL(hash: String) async throws -> URL? {
        guard let url = JSONHelper.queryURL(
            "https://m.kugou.com/app/i/getSongInfo.php",
            [("cmd", "playInfo"), ("hash", hash)]) else { return nil }
        let json = try await getJSON(url, extraHeaders: ["Referer": "https://m.kugou.com/"])
        if let text = JSONHelper.string(json["url"]), text.hasPrefix("http"),
           let songURL = URL(string: text) {
            return songURL
        }
        for candidate in JSONHelper.array(json["backup_url"]) {
            if let text = candidate as? String, text.hasPrefix("http"),
               let songURL = URL(string: text) {
                return songURL
            }
        }
        return nil
    }
}
