import Foundation
import CommonCrypto

// MARK: - 网易云音乐扫码登录（直连网易服务器）
//
// 协议事实来源（未复制任何 AGPL/GPL 代码）：NeteaseCloudMusicApi 公开文档
// https://binaryify.github.io/NeteaseCloudMusicApi/ 的接口说明。
// 使用新版 type=3 二维码接口（老 type=1 近年易被风控 8821 拦截）；
// 若平台风控拦截，明确提示用户，不做任何绕过。
// 播放只使用平台按账号权益返回的地址（level 音质），无权益自动降档。
// Cookie 只存本机钥匙串。

enum NetEaseService {
    private static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36 NeteaseMusicDesktop/2.0"

    static var isLoggedIn: Bool { PlatformAccount.isLoggedIn(.netease) }

    static func logout() {
        KeychainStore.delete(CredentialKeys.neteaseUserID)
        PlatformAccount.logout(.netease)
    }

    // MARK: - weapi 加密

    private static let presetKey = "0CoJUm6Qyw8W8jud"
    private static let iv = "0102030405060708"
    private static let rsaModulusHex = "00e0b509f6259df8642dbc35662901477df22677ec152b5ff68ace615bb7b725152b3ab17a876aea8a5aa76d2e417629ec4ee341f56135fccf695280104e0312ecbda92557c93870114af6c9d05c4f7f0c3685b7a46bee255932575cce10b424d813cfe4875d3e82047b97ddef52741d546b8e289dc6935b3ece0462db0a22b8e7"

    private static func aesCBCEncrypt(text: String, key: String) -> String? {
        guard let data = text.data(using: .utf8),
              let keyData = key.data(using: .utf8),
              let ivData = iv.data(using: .utf8) else { return nil }
        let bufferSize = data.count + kCCBlockSizeAES128
        var buffer = Data(count: bufferSize)
        var moved = 0
        let status = buffer.withUnsafeMutableBytes { bufferPtr in
            data.withUnsafeBytes { dataPtr in
                keyData.withUnsafeBytes { keyPtr in
                    ivData.withUnsafeBytes { ivPtr in
                        CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES),
                                CCOptions(kCCOptionPKCS7Padding),
                                keyPtr.baseAddress, kCCKeySizeAES128,
                                ivPtr.baseAddress,
                                dataPtr.baseAddress, data.count,
                                bufferPtr.baseAddress, bufferSize, &moved)
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        buffer.count = moved
        return buffer.base64EncodedString()
    }

    /// RSA 公钥加密（无填充，指数 65537），返回 256 位十六进制。
    private static func rsaEncrypt(_ text: String) -> String {
        let reversed = String(text.reversed())
        let message = [UInt8](reversed.utf8)
        let modulus = BigUInt(hex: rsaModulusHex)
        let base = BigUInt(bytes: message)
        let result = base.powerMod(exponent: 65537, modulus: modulus)
        var hex = result.hexString
        while hex.count < 256 { hex = "0" + hex }
        return hex
    }

    private static func weapiParams(_ object: JSONDict) -> [(String, String)] {
        var payload = object
        payload["csrf_token"] = PlatformSession.shared(.netease).cookieValue("__csrf") ?? ""
        let json = String(data: JSONHelper.encode(payload), encoding: .utf8) ?? "{}"
        let alphabet = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
        let secretKey = String((0..<16).map { _ in alphabet.randomElement() ?? "a" })
        let first = aesCBCEncrypt(text: json, key: presetKey) ?? ""
        let second = aesCBCEncrypt(text: first, key: secretKey) ?? ""
        return [("params", second), ("encSecKey", rsaEncrypt(secretKey))]
    }

    /// 调用 weapi 接口并原样返回 JSON，不对业务 code 抛错。
    /// 写操作需要看 502（重复）/ 512（歌单已满）等原始 code 时用这个；
    /// 网络错误、响应不可解析仍抛错。只发一次，不自动重试。
    static func weapiRaw(_ path: String, _ object: JSONDict = [:]) async throws -> JSONDict {
        let csrf = PlatformSession.shared(.netease).cookieValue("__csrf") ?? ""
        guard let url = JSONHelper.queryURL("https://music.163.com\(path)", [("csrf_token", csrf)]) else {
            throw PlatformError.message("请求地址无效。")
        }
        let body = JSONHelper.formEncode(weapiParams(object))
        let (data, http) = try await PlatformSession.shared(.netease).post(
            url, body: body, contentType: "application/x-www-form-urlencoded",
            headers: ["Referer": "https://music.163.com/", "User-Agent": userAgent]
        )
        guard let json = JSONHelper.parse(data) else {
            throw PlatformError.message("网易云服务器返回异常（HTTP \(http.statusCode)），请稍后重试。")
        }
        return json
    }

    /// 调用 weapi 接口，返回解析后的 JSON（code != 200 抛错）。
    @discardableResult
    static func weapi(_ path: String, _ object: JSONDict = [:]) async throws -> JSONDict {
        let json = try await weapiRaw(path, object)
        let code = JSONHelper.int(json["code"]) ?? 200
        if code == 301 || code == -460 || code == 8821 {
            throw PlatformError.message("网易云登录已失效或触发风控，请重新扫码登录；若反复出现，请先在网易云 App 里正常使用一段时间再试。")
        }
        if code != 200 {
            let message = JSONHelper.string(JSONHelper.first(json, ["message", "msg"])) ?? "请求失败（\(code)）"
            throw PlatformError.message("网易云：\(message)")
        }
        return json
    }

    // MARK: - 扫码登录

    private static var qrKey: String?

    /// 新版桌面端 QR：明文表单直连 interface.music.163.com（type=3）。
    /// 老 weapi type=1 流程近年扫码确认后易被风控 8821 拦截，故不再回退。
    private static func qrForm(_ path: String, _ params: [(String, String)]) async throws -> JSONDict {
        guard let url = URL(string: "https://interface.music.163.com\(path)") else {
            throw PlatformError.message("请求地址无效。")
        }
        let (data, http) = try await PlatformSession.shared(.netease).post(
            url, body: JSONHelper.formEncode(params),
            contentType: "application/x-www-form-urlencoded",
            headers: ["Referer": "https://music.163.com/", "User-Agent": userAgent])
        guard let json = JSONHelper.parse(data) else {
            throw PlatformError.message("网易云服务器返回异常（HTTP \(http.statusCode)），请稍后重试。")
        }
        return json
    }

    static func makeQR() async throws -> String {
        let json = try await qrForm("/api/login/qrcode/unikey", [("type", "3")])
        guard let unikey = JSONHelper.string(json["unikey"])
                ?? JSONHelper.dict(json["data"]).flatMap({ JSONHelper.string($0["unikey"]) }) else {
            throw PlatformError.message("没能获取网易云登录二维码，可能是平台风控，请稍后重试。")
        }
        qrKey = unikey
        return "https://music.163.com/login?codekey=\(unikey)"
    }

    static func pollQR() async throws -> QRLoginState {
        guard let key = qrKey else { return .expired }
        let json = try await qrForm("/api/login/qrcode/client/login",
                                    [("key", key), ("type", "3")])
        let code = JSONHelper.int(json["code"]) ?? 801
        switch code {
        case 800:
            return .expired
        case 801:
            return .waiting
        case 802:
            return .scanned
        case 803:
            // 登录成功，MUSIC_U/__csrf 等 Cookie 已由会话捕获；拉取账号信息
            PlatformSession.shared(.netease).saveCookies()
            let profile = try? await accountProfile()
            PlatformAccount.markLoggedIn(.netease, nickname: profile?.nickname)
            if let uid = profile?.userID {
                KeychainStore.save(uid, for: CredentialKeys.neteaseUserID)
            }
            qrKey = nil
            return .success
        case 8821, -462:
            return .failed("网易云触发了安全风控，暂时无法扫码登录。请先在网易云 App 里正常听歌，过一段时间再试。")
        default:
            let message = JSONHelper.string(JSONHelper.first(json, ["message", "msg"])) ?? "登录失败（\(code)）"
            return .failed("网易云：\(message)")
        }
    }

    struct Profile {
        var userID: String
        var nickname: String
    }

    static func accountProfile() async throws -> Profile {
        let json = try await weapi("/weapi/w/nuser/account/get")
        let profile = JSONHelper.dict(json["profile"]) ?? [:]
        guard let uid = JSONHelper.string(JSONHelper.first(profile, ["userId", "id"])) else {
            throw PlatformError.message("没能获取网易云账号信息，请重新扫码登录。")
        }
        return Profile(userID: uid,
                       nickname: JSONHelper.string(profile["nickname"]) ?? "")
    }

    private static func requireUserID() async throws -> String {
        if let uid = KeychainStore.load(CredentialKeys.neteaseUserID), !uid.isEmpty {
            return uid
        }
        guard isLoggedIn else {
            throw PlatformError.notConfigured("请先扫码登录网易云音乐。")
        }
        let profile = try await accountProfile()
        KeychainStore.save(profile.userID, for: CredentialKeys.neteaseUserID)
        return profile.userID
    }

    // MARK: - 个人歌单 / 收藏

    static func myPlaylists() async throws -> [PlatformPlaylistSummary] {
        let uid = try await requireUserID()
        // 真分页：每页 1000 个，offset 递增拉全；安全上限 200 页，
        // 触顶时仍返回已拉到的部分。按歌单 id 去重防分页重叠。
        var summaries: [PlatformPlaylistSummary] = []
        var seenIDs = Set<String>()
        var specialIDs = Set<String>()
        var offset = 0
        var pages = 0
        while pages < 200 {
            let json = try await weapi("/weapi/user/playlist", [
                "uid": Int64(uid) ?? 0, "limit": 1000, "offset": offset
            ])
            let items = JSONHelper.dictArray(json["playlist"])
            if items.isEmpty { break }
            for item in items {
                guard let id = JSONHelper.string(item["id"]),
                      seenIDs.insert(id).inserted else { continue }
                let name = JSONHelper.string(item["name"]) ?? "未命名歌单"
                let specialType = JSONHelper.int(item["specialType"]) ?? 0
                // 「我喜欢」保护：specialType==5 是正牌；标题含
                // 「喜欢的音乐」的也一并保护（不删 / 不移除），
                // 宁可少开放入口，不误删收藏歌单。
                let isLikedPlaylist = specialType == 5 || name.contains("喜欢的音乐")
                if specialType == 5 { specialIDs.insert("netease-\(id)") }
                // 自建正向证据：creator id 必须等于本人 uid；
                // 拿不到 creator 或对不上，一律不判自建。
                let creator = JSONHelper.dict(item["creator"]) ?? [:]
                let creatorID = JSONHelper.string(
                    JSONHelper.first(creator, ["userId", "id"]))
                    ?? JSONHelper.string(item["userId"])
                let subscribed = boolValue(item["subscribed"])
                let isOwn = creatorID == uid && !subscribed && !isLikedPlaylist
                summaries.append(PlatformPlaylistSummary(
                    id: "netease-\(id)",
                    title: isLikedPlaylist ? "我喜欢的音乐" : name,
                    subtitle: isLikedPlaylist ? "网易云收藏" : nil,
                    artworkURL: JSONHelper.string(item["coverImgUrl"]),
                    trackCount: JSONHelper.int(item["trackCount"]),
                    isLikedPlaylist: isLikedPlaylist,
                    isSubscribed: subscribed,
                    isOwnPlaylist: isOwn
                ))
            }
            offset += items.count
            pages += 1
            // 不足一页、已达总数或服务器明确说没有更多，即拉全
            if items.count < 1000 { break }
            if let total = JSONHelper.int(JSONHelper.first(json, ["total", "count"])),
               total > 0, offset >= total { break }
            if (json["more"] as? Bool) == false { break }
        }
        // 我喜欢排最前：正牌 specialType==5 最优先，
        // 标题命中的保护歌单其次，避免红心回退认错歌单
        summaries.sort {
            let rank0 = specialIDs.contains($0.id) ? 0 : ($0.isLikedPlaylist ? 1 : 2)
            let rank1 = specialIDs.contains($1.id) ? 0 : ($1.isLikedPlaylist ? 1 : 2)
            return rank0 < rank1
        }
        return summaries
    }

    static func playlistTracks(summaryID: String) async throws -> [Track] {
        let id = summaryID.replacingOccurrences(of: "netease-", with: "")
        let json = try await weapi("/weapi/v6/playlist/detail", [
            "id": Int64(id) ?? 0, "n": 100000, "s": 8
        ])
        let playlist = JSONHelper.dict(json["playlist"]) ?? [:]
        let trackIDs = JSONHelper.dictArray(playlist["trackIds"])
            .compactMap { JSONHelper.string($0["id"]) }
        if trackIDs.isEmpty {
            // 兜底：detail 直接带 tracks
            return JSONHelper.dictArray(playlist["tracks"]).compactMap(mapSong)
        }
        var tracks: [Track] = []
        // trackIds 全部按 200 分批拉（不再截断到 1000）；安全上限 20000 首，
        // 超出时返回已拉部分。歌单内同曲可重复出现，故不去重。
        for chunkStart in stride(from: 0, to: min(trackIDs.count, 20000), by: 200) {
            let chunk = Array(trackIDs[chunkStart..<min(chunkStart + 200, trackIDs.count)])
            let cJSON = "[" + chunk.map { "{\"id\":\($0)}" }.joined(separator: ",") + "]"
            let idsJSON = "[" + chunk.joined(separator: ",") + "]"
            let detail = try await weapi("/weapi/v3/song/detail", ["c": cJSON, "ids": idsJSON])
            let byID = Dictionary(JSONHelper.dictArray(detail["songs"]).compactMap { song -> (String, Track)? in
                    guard let id = JSONHelper.string(song["id"]),
                          let track = mapSong(song) else { return nil }
                    return (id, track)
                }, uniquingKeysWith: { first, _ in first })
            tracks += chunk.compactMap { byID[$0] }
        }
        return tracks
    }

    static func likedTracks() async throws -> [Track] {
        let playlists = try await myPlaylists()
        guard let liked = playlists.first(where: { $0.title == "我喜欢的音乐" }) ?? playlists.first else {
            return []
        }
        return try await playlistTracks(summaryID: liked.id)
    }

    private static func mapSong(_ song: JSONDict) -> Track? {
        guard let id = JSONHelper.string(song["id"]) else { return nil }
        let artists = JSONHelper.dictArray(JSONHelper.first(song, ["ar", "artists"]))
            .compactMap { JSONHelper.string($0["name"]) }
            .joined(separator: " / ")
        let album = JSONHelper.dict(JSONHelper.first(song, ["al", "album"]))
        return Track(
            id: "netease-\(id)",
            title: JSONHelper.string(song["name"]) ?? "未知曲目",
            artist: artists.isEmpty ? "未知歌手" : artists,
            album: album.flatMap { JSONHelper.string($0["name"]) },
            artworkURL: album.flatMap { JSONHelper.string($0["picUrl"]) },
            duration: JSONHelper.int(JSONHelper.first(song, ["dt", "duration"])).map { Double($0) / 1000 },
            source: "netease",
            externalURL: "https://music.163.com/song?id=\(id)",
            resolveKey: "netease:\(id)"
        )
    }

    // MARK: - 写操作（红心 / 歌单增删 / 建删歌单）
    //
    // 接口事实来源：NeteaseCloudMusicApi 公开文档的接口说明
    // （/like、/playlist/tracks、/playlist/create、/playlist/delete、/likelist），
    // 对应 weapi 端点如下。每个写操作只发一次、不自动重试；
    // 失败如实抛错，绝不假装成功。502 且提示含「重复」表示目标状态
    // 已经达成，按成功处理；512（歌单歌曲已达上限等）如实报错，不绕过。

    /// JSON 里的布尔值可能是 Bool 也可能是 0/1 数字，逐个兼容。
    private static func boolValue(_ value: Any?) -> Bool {
        if let number = value as? NSNumber { return number.boolValue }
        if let text = value as? String { return text == "true" || text == "1" }
        return false
    }

    private static func requireLoggedIn() throws {
        guard isLoggedIn else {
            throw PlatformError.notConfigured("请先扫码登录网易云音乐。")
        }
    }

    /// 校验写操作原始响应。allowDuplicate 时 502 重复按已达成处理
    /// （只应在「加入」方向传 true）。operation 用于 512 等
    /// 文案按操作区分。响应没有 code 视为结果未确认，不假装失败。
    private static func validateWrite(_ json: JSONDict, allowDuplicate: Bool,
                                      operation: String) throws {
        guard let code = JSONHelper.int(json["code"]) else {
            throw PlatformError.unconfirmed(
                "操作已提交，但网易云未确认结果。请刷新确认是否已生效，不要重复操作。")
        }
        if code == 200 { return }
        let message = JSONHelper.string(JSONHelper.first(json, ["message", "msg"])) ?? ""
        if allowDuplicate, code == 502,
           message.contains("重复") || message.contains("已存在") {
            return
        }
        if code == 301 || code == -460 || code == 8821 {
            throw PlatformError.message("网易云登录已失效或触发风控，请重新扫码登录；若反复出现，请先在网易云 App 里正常使用一段时间再试。")
        }
        if code == 512 {
            let isAdd = operation.contains("添加") || operation.contains("加入")
            let detail = message.isEmpty
                ? (isAdd ? "歌单歌曲数量已达上限" : "请求被平台拒绝")
                : message
            throw PlatformError.message(
                "网易云：\(detail)（512），本次\(operation)未完成。")
        }
        throw PlatformError.message(message.isEmpty
            ? "网易云\(operation)失败（\(code)），请稍后重试。"
            : "网易云：\(message)")
    }

    /// 写操作网络层包装：网络中断 / 响应不可解析时请求可能已
    /// 到达服务器，按结果未确认抛错；其余错误原样抛出。
    private static func writeRaw(_ path: String,
                                 _ object: JSONDict) async throws -> JSONDict {
        do {
            return try await weapiRaw(path, object)
        } catch let error as PlatformError {
            let text = error.errorDescription ?? ""
            if text.hasPrefix("网络连接失败") || text.hasPrefix("平台没有返回")
                || text.contains("服务器返回异常") {
                throw PlatformError.unconfirmed(
                    "操作可能已提交，但网易云未确认结果。请刷新确认是否已生效，不要重复操作。")
            }
            throw error
        }
    }

    /// /weapi/playlist/manipulate/tracks 原始调用（op=add/del）。
    private static func manipulateTracks(op: String, pid: Int64, trackID: Int64) async throws -> JSONDict {
        try await writeRaw("/weapi/playlist/manipulate/tracks", [
            "op": op,
            "pid": pid,
            "trackIds": "[\(trackID)]",
            "imme": "true"
        ])
    }

    /// 红心 / 取消红心。只发一次 /weapi/radio/like，不做回退
    /// 二次写：首发结果不明确时再补一刀 manipulate 可能把
    /// 已生效的状态改回去或误报失败。allowDuplicate 只在
    /// 加入方向（liked=true）成立，取消方向重复不算成功。
    static func setLiked(trackID: Int64, liked: Bool) async throws {
        try requireLoggedIn()
        let json = try await writeRaw("/weapi/radio/like", [
            "alg": "itembased",
            "trackId": trackID,
            "like": liked,
            "time": "3"
        ])
        try validateWrite(json, allowDuplicate: liked,
                          operation: liked ? "加入我喜欢" : "取消红心")
    }

    static func addToPlaylist(pid: Int64, trackID: Int64) async throws {
        try requireLoggedIn()
        let json = try await manipulateTracks(op: "add", pid: pid, trackID: trackID)
        // 502 重复 = 已在歌单中，按成功；512 如实报错不绕过
        try validateWrite(json, allowDuplicate: true, operation: "添加歌曲")
    }

    static func removeFromPlaylist(pid: Int64, trackID: Int64) async throws {
        try requireLoggedIn()
        let json = try await manipulateTracks(op: "del", pid: pid, trackID: trackID)
        try validateWrite(json, allowDuplicate: false, operation: "移除歌曲")
    }

    static func createPlaylist(name: String) async throws -> PlatformPlaylistSummary {
        try requireLoggedIn()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw PlatformError.message("歌单名称不能为空。")
        }
        // privacy=0 即默认公开，UI 文案已明示
        let json = try await writeRaw("/weapi/playlist/create", [
            "name": trimmed,
            "privacy": 0,
            "type": "NORMAL"
        ])
        try validateWrite(json, allowDuplicate: false, operation: "新建歌单")
        let playlist = JSONHelper.dict(json["playlist"]) ?? [:]
        guard let id = JSONHelper.string(JSONHelper.first(playlist, ["id"]))
                ?? JSONHelper.string(json["id"]) else {
            throw PlatformError.unconfirmed(
                "歌单创建已提交，但平台未返回歌单信息，结果未确认。请刷新歌单列表确认是否已创建，不要重复创建。")
        }
        return PlatformPlaylistSummary(
            id: "netease-\(id)",
            title: JSONHelper.string(playlist["name"]) ?? trimmed,
            subtitle: nil,
            artworkURL: JSONHelper.string(playlist["coverImgUrl"]),
            trackCount: JSONHelper.int(playlist["trackCount"]) ?? 0,
            isLikedPlaylist: false,
            isSubscribed: false,
            isOwnPlaylist: true
        )
    }

    static func deletePlaylist(pid: Int64) async throws {
        try requireLoggedIn()
        let json = try await writeRaw("/weapi/playlist/remove", [
            "ids": "[\(pid)]"
        ])
        try validateWrite(json, allowDuplicate: false, operation: "删除歌单")
    }

    /// 当前账号全部红心歌曲 id。严格校验：uid 有效、code==200、
    /// ids 确为数组且每项可解析；任一不满足就抛错，调用方
    /// 不切换红心，避免拿空集误判「未红心」反向操作。
    static func likedTrackIDs() async throws -> Set<Int64> {
        let uid = try await requireUserID()
        guard let uidValue = Int64(uid), uidValue > 0 else {
            throw PlatformError.message(
                "没能确认当前账号，已取消本次红心切换。请重新扫码登录后再试。")
        }
        let json = try await weapiRaw("/weapi/song/like/get", [
            "uid": uidValue
        ])
        guard JSONHelper.int(json["code"]) == 200,
              let rawIDs = json["ids"] as? [Any] else {
            throw PlatformError.message(
                "没能确认当前红心状态，已取消本次切换。请刷新后重试。")
        }
        var ids = Set<Int64>()
        for raw in rawIDs {
            guard let value = JSONHelper.int64(raw) else {
                throw PlatformError.message(
                    "没能确认当前红心状态，已取消本次切换。请刷新后重试。")
            }
            ids.insert(value)
        }
        return ids
    }

    // MARK: - 每日推荐 / 私人 FM（需登录，复用已登录 weapi 会话）
    //
    // 接口事实来源：NeteaseCloudMusicApi 公开文档的接口说明
    // （每日推荐歌曲 /recommend/songs、私人 FM /personal_fm），
    // 对应 weapi 端点如下。解析宽容：字段位置变化时尽量兼容，
    // 失败时抛错由 UI 提示重试，绝不返回假数据。

    /// 每日推荐歌曲。先试新版 v3（data.dailySongs），
    /// 无结果或失败再试旧版 v1（recommend 数组）。
    static func dailyRecommendSongs() async throws -> [Track] {
        guard isLoggedIn else {
            throw PlatformError.notConfigured("请先扫码登录网易云音乐，再看每日推荐。")
        }
        var lastError: Error?
        do {
            let json = try await weapi("/weapi/v3/discovery/recommend/songs")
            let tracks = parseSongList(json)
            if !tracks.isEmpty { return tracks }
        } catch {
            lastError = error
        }
        do {
            let json = try await weapi("/weapi/v1/discovery/recommend/songs")
            let tracks = parseSongList(json)
            if !tracks.isEmpty { return tracks }
        } catch {
            lastError = error
        }
        if let lastError = lastError {
            throw lastError
        }
        return []
    }

    /// 私人 FM 一批歌曲（通常数首）。队尾补歌时反复调用。
    static func personalFMSongs() async throws -> [Track] {
        guard isLoggedIn else {
            throw PlatformError.notConfigured("请先扫码登录网易云音乐，再听私人 FM。")
        }
        let json = try await weapi("/weapi/v1/radio/get")
        return parseSongList(json)
    }

    /// 宽容解析歌曲数组：兼容 data.dailySongs / data 数组 /
    /// recommend / songs 等已知返回形态，逐首用 mapSong 映射
    /// （ar/artists、al/album、dt/duration 均已兼容）。
    private static func parseSongList(_ json: JSONDict) -> [Track] {
        var candidates: [[JSONDict]] = []
        if let data = JSONHelper.dict(json["data"]) {
            candidates.append(JSONHelper.dictArray(data["dailySongs"]))
            candidates.append(JSONHelper.dictArray(data["songs"]))
            candidates.append(JSONHelper.dictArray(data["recommend"]))
        }
        candidates.append(JSONHelper.dictArray(json["data"]))
        candidates.append(JSONHelper.dictArray(json["recommend"]))
        candidates.append(JSONHelper.dictArray(json["songs"]))
        candidates.append(JSONHelper.dictArray(json["dailySongs"]))
        for candidate in candidates where !candidate.isEmpty {
            let tracks = candidate.compactMap(mapSong)
            if !tracks.isEmpty { return tracks }
        }
        return []
    }

    // MARK: - 搜索

    static func search(_ query: String) async throws -> [Track] {
        let json = try await weapi("/weapi/cloudsearch/get/web", [
            "hlpretag": "", "hlposttag": "", "s": query, "type": "1",
            "offset": 0, "total": "true", "limit": 30
        ])
        let result = JSONHelper.dict(json["result"]) ?? [:]
        return JSONHelper.dictArray(result["songs"]).compactMap(mapSong)
    }

    // MARK: - 播放取链（按音质、只播权益内）

    static func playbackURL(songID: String, quality: AudioQuality) async throws -> (URL, String)? {
        let levels: [(level: String, label: String)]
        switch quality {
        case .lossless:
            levels = [("lossless", "无损"), ("exhigh", "高品质 320k"),
                      ("higher", "较高 192k"), ("standard", "标准 128k")]
        case .high, .auto:
            levels = [("exhigh", "高品质 320k"), ("higher", "较高 192k"),
                      ("standard", "标准 128k")]
        case .standard:
            levels = [("standard", "标准 128k")]
        }
        for candidate in levels {
            let json = try? await weapi("/weapi/song/enhance/player/url/v1", [
                "ids": "[\(songID)]",
                "level": candidate.level,
                "encodeType": "flac"
            ])
            guard let json = json,
                  let first = JSONHelper.dictArray(json["data"]).first,
                  let rawURL = JSONHelper.string(first["url"]),
                  let url = URL(string: rawURL.hasPrefix("http://")
                                ? "https://" + rawURL.dropFirst(7) : rawURL) else { continue }
            // 试听片段（freeTrialInfo）不算完整播放，继续降档找完整版
            if first["freeTrialInfo"] != nil, !(first["freeTrialInfo"] is NSNull) {
                continue
            }
            let actualLevel = JSONHelper.string(first["level"]) ?? candidate.level
            let label = levels.first { $0.level == actualLevel }?.label ?? candidate.label
            return (url, label)
        }
        return nil
    }
}

// MARK: - 大整数（RSA 模幂用）

struct BigUInt {
    // 小端 UInt32 数组
    private(set) var limbs: [UInt32]

    init(limbs: [UInt32]) {
        var trimmed = limbs
        while trimmed.count > 1, trimmed.last == 0 { trimmed.removeLast() }
        self.limbs = trimmed.isEmpty ? [0] : trimmed
    }

    init(bytes: [UInt8]) {
        var limbs: [UInt32] = []
        var index = bytes.count
        while index > 0 {
            var limb: UInt32 = 0
            let start = max(0, index - 4)
            for i in start..<index {
                limb = (limb << 8) | UInt32(bytes[i])
            }
            limbs.append(limb)
            index = start
        }
        self.init(limbs: limbs)
    }

    init(hex: String) {
        var text = hex
        if text.count % 2 == 1 { text = "0" + text }
        var bytes: [UInt8] = []
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            bytes.append(UInt8(text[index..<next], radix: 16) ?? 0)
            index = next
        }
        self.init(bytes: bytes)
    }

    var hexString: String {
        var result = ""
        for (index, limb) in limbs.reversed().enumerated() {
            result += index == 0 ? String(format: "%x", limb) : String(format: "%08x", limb)
        }
        return result.isEmpty ? "0" : result
    }

    private func compare(to other: BigUInt) -> Int {
        if limbs.count != other.limbs.count {
            return limbs.count < other.limbs.count ? -1 : 1
        }
        for i in stride(from: limbs.count - 1, through: 0, by: -1) {
            if limbs[i] != other.limbs[i] {
                return limbs[i] < other.limbs[i] ? -1 : 1
            }
        }
        return 0
    }

    private func subtracting(_ other: BigUInt) -> BigUInt {
        var result: [UInt32] = []
        var borrow: Int64 = 0
        for i in 0..<limbs.count {
            let otherLimb = i < other.limbs.count ? Int64(other.limbs[i]) : 0
            var value = Int64(limbs[i]) - otherLimb - borrow
            if value < 0 {
                value += 1 << 32
                borrow = 1
            } else {
                borrow = 0
            }
            result.append(UInt32(value))
        }
        return BigUInt(limbs: result)
    }

    private func shiftedLeft(by bits: Int) -> BigUInt {
        if limbs == [0] { return self }
        let limbShift = bits / 32
        let bitShift = bits % 32
        var result = [UInt32](repeating: 0, count: limbShift)
        var carry: UInt32 = 0
        for limb in limbs {
            let value = (UInt64(limb) << bitShift) | UInt64(carry)
            result.append(UInt32(value & 0xFFFF_FFFF))
            carry = UInt32(value >> 32)
        }
        if carry > 0 { result.append(carry) }
        return BigUInt(limbs: result)
    }

    private var bitLength: Int {
        guard let top = limbs.last, top > 0 else { return 0 }
        return (limbs.count - 1) * 32 + (32 - top.leadingZeroBitCount)
    }

    private func mod(_ modulus: BigUInt) -> BigUInt {
        if compare(to: modulus) < 0 { return self }
        var remainder = self
        let shift = bitLength - modulus.bitLength
        var shiftedModulus = modulus.shiftedLeft(by: shift)
        var remainingShift = shift
        while remainingShift >= 0 {
            if remainder.compare(to: shiftedModulus) >= 0 {
                remainder = remainder.subtracting(shiftedModulus)
            }
            if remainingShift == 0 { break }
            // shiftedModulus 右移一位
            var newLimbs: [UInt32] = []
            var carry: UInt32 = 0
            for limb in shiftedModulus.limbs.reversed() {
                let value = (UInt64(carry) << 32) | UInt64(limb)
                newLimbs.append(UInt32(value >> 1))
                carry = UInt32(value & 1)
            }
            shiftedModulus = BigUInt(limbs: Array(newLimbs.reversed()))
            remainingShift -= 1
        }
        return remainder
    }

    private func multiplied(by other: BigUInt) -> BigUInt {
        if limbs == [0] || other.limbs == [0] { return BigUInt(limbs: [0]) }
        var result = [UInt32](repeating: 0, count: limbs.count + other.limbs.count)
        for i in 0..<limbs.count {
            var carry: UInt64 = 0
            for j in 0..<other.limbs.count {
                let index = i + j
                let value = UInt64(result[index]) + UInt64(limbs[i]) * UInt64(other.limbs[j]) + carry
                result[index] = UInt32(value & 0xFFFF_FFFF)
                carry = value >> 32
            }
            var index = i + other.limbs.count
            while carry > 0 {
                let value = UInt64(result[index]) + carry
                result[index] = UInt32(value & 0xFFFF_FFFF)
                carry = value >> 32
                index += 1
            }
        }
        return BigUInt(limbs: result)
    }

    func powerMod(exponent: Int, modulus: BigUInt) -> BigUInt {
        var result = BigUInt(limbs: [1])
        var base = mod(modulus)
        var exp = exponent
        while exp > 0 {
            if exp & 1 == 1 {
                result = result.multiplied(by: base).mod(modulus)
            }
            exp >>= 1
            if exp > 0 {
                base = base.multiplied(by: base).mod(modulus)
            }
        }
        return result
    }
}
