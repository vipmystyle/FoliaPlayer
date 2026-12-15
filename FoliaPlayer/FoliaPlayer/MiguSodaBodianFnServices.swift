import Foundation
import CryptoKit

// MARK: - 本文件包含四个平台的服务层
//
// - FnMusicService：飞牛音乐（飞牛 NAS 自建服务，表单登录，协议完整实现）
// - MiguService：咪咕音乐（一键网页授权，提取 pacmtoken Cookie）
// - SodaService：汽水音乐（协议阻塞，如实说明，不做假登录）
// - BodianService：波点音乐（协议阻塞，如实说明，不做假登录）
//
// 通用约束（与全 App 一致）：
// - 凭据只存本机钥匙串（Keychain），不存明文密码，不收集任何个人信息；
// - App 只与平台 / 用户自己的 NAS 直接通信，没有第三方中转；
// - 只播放平台按账号权益返回的地址，无权益自动降档，不绕过任何权益限制；
// - 接口字段用 JSONHelper 宽容解析，字段改名不至于整页失败。

// MARK: - 无 Cookie 存储的直连 HTTP
//
// 飞牛 / 咪咕的登录态由我们自己拼 Cookie 头（令牌在钥匙串里），
// 因此用不保存 Cookie 的会话，避免 URLSession 自动附加的 Cookie
// 与手动 Cookie 头重复或冲突。

private enum DirectHTTP {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 20
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) "
        + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    /// 发起请求并返回数据与响应（不因 4xx 抛错，由调用方判断；
    /// 网络层错误抛中文提示）。
    static func request(_ url: URL, method: String = "GET",
                        body: Data? = nil,
                        headers: [String: String] = [:]) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = 20
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw PlatformError.message("服务器没有返回有效响应，请重试。")
            }
            return (data, http)
        } catch let error as PlatformError {
            throw error
        } catch {
            throw PlatformError.message("网络连接失败，请检查网络后重试。")
        }
    }
}

// MARK: - 宽容解析小工具

private enum ServiceParse {
    /// 从信封 / 容器里宽容提取字典数组。
    /// 依次看 data（数组或字典）、resultData、顶层常见键名。
    static func extractList(from json: JSONDict,
                            keys: [String] = ["list", "playlists", "playlist",
                                               "songs", "songList", "musicList",
                                               "result", "items", "records",
                                               "dataList", "contentList", "tracks"]) -> [JSONDict] {
        let dataArray = JSONHelper.dictArray(json["data"])
        if !dataArray.isEmpty { return dataArray }
        var containers: [JSONDict] = []
        if let data = JSONHelper.dict(json["data"]) {
            containers.append(data)
            if let resultData = JSONHelper.dict(data["resultData"]) {
                containers.append(resultData)
            }
            let resultArray = JSONHelper.dictArray(data["resultData"])
            if !resultArray.isEmpty { return resultArray }
        }
        if let resultData = JSONHelper.dict(json["resultData"]) {
            containers.append(resultData)
        }
        containers.append(json)
        for container in containers {
            for key in keys {
                let list = JSONHelper.dictArray(container[key])
                if !list.isEmpty { return list }
            }
        }
        return []
    }

    /// 从信封 / 容器里宽容提取总数（分页拉全用），找不到返回 nil。
    static func extractTotal(from json: JSONDict) -> Int? {
        let keys = ["total", "totalCount", "totalNum", "recordCount", "count"]
        var containers: [JSONDict] = []
        if let data = JSONHelper.dict(json["data"]) {
            containers.append(data)
            if let resultData = JSONHelper.dict(data["resultData"]) {
                containers.append(resultData)
            }
        }
        containers.append(json)
        for container in containers {
            if let total = JSONHelper.int(JSONHelper.first(container, keys)), total > 0 {
                return total
            }
        }
        return nil
    }

    /// 歌手字段宽容解析：字符串 / 字符串数组 / {name} 数组 / {name} 字典。
    static func artistName(_ value: Any?) -> String? {
        if let text = JSONHelper.string(value) { return text }
        let dicts = JSONHelper.dictArray(value)
        if !dicts.isEmpty {
            let names = dicts.compactMap {
                JSONHelper.string(JSONHelper.first($0, ["name", "artistName", "singerName", "title"]))
            }
            if !names.isEmpty { return names.joined(separator: " / ") }
        }
        let texts = JSONHelper.array(value).compactMap { JSONHelper.string($0) }
        if !texts.isEmpty { return texts.joined(separator: " / ") }
        if let dict = JSONHelper.dict(value) {
            return JSONHelper.string(JSONHelper.first(dict, ["name", "artistName", "singerName"]))
        }
        return nil
    }

    /// 时长宽容解析：秒（数字）/ 毫秒（大数字）/ "03:45" / 数字字符串。
    static func duration(_ value: Any?) -> Double? {
        if let number = JSONHelper.int64(value) {
            if number <= 0 { return nil }
            // 超过约 2.7 小时的裸数字基本是毫秒
            if number > 10000 { return Double(number) / 1000 }
            return Double(number)
        }
        if let text = JSONHelper.string(value), text.contains(":") {
            let parts = text.split(separator: ":").compactMap { Double($0) }
            if parts.count == 2 { return parts[0] * 60 + parts[1] }
            if parts.count == 3 { return parts[0] * 3600 + parts[1] * 60 + parts[2] }
        }
        return nil
    }
}

// MARK: - 飞牛音乐（飞牛 NAS，表单登录）
//
// 用户自己的 NAS 上的飞牛音乐服务。地址识别：
// - 纯 FN ID（无点无斜杠的 DNS 标签）：依次试
//   https://<id>.5ddd.com、https://<id>.fnos.net（中继，后者带
//   Cookie: mode=relay）；
// - 含协议 / 端口 / IP / 域名：按原样（无协议默认 http://）；
//   无端口且非中继时先试原样，失败再试加 :5666（fnOS 局域网默认端口）。
//
// 登录：POST {base}/music/api/v1/user/password-login
//       JSON {username, password: sha256hex(password), deviceId}
//       信封 {code, msg, data:{userToken, user}}，code 0/200 成功。
//       明文密码只用于本地算 SHA-256 后即丢弃，永不保存、永不上传明文。
// 之后请求带 Cookie: music-token=<token>（中继 fnos.net 另加 mode=relay）。
//
// 配置全部存钥匙串：fnmusic.baseURL / fnmusic.token / fnmusic.username /
// fnmusic.deviceId / fnmusic.nickname。退出登录保留 deviceId
// （同一台设备下次登录复用，避免 NAS 侧堆积新设备记录）。

enum FnMusicService {
    private static let baseURLKey = "fnmusic.baseURL"
    private static let tokenKey = "fnmusic.token"
    private static let usernameKey = "fnmusic.username"
    private static let deviceIDKey = "fnmusic.deviceId"
    private static let nicknameKey = "fnmusic.nickname"

    /// 已保存的 NAS 地址（登录成功后写入，表单可预填）。
    static var baseURL: String? { KeychainStore.load(baseURLKey) }
    /// 已保存的音乐账号用户名（表单可预填；密码永不保存）。
    static var username: String? { KeychainStore.load(usernameKey) }
    static var nickname: String? { KeychainStore.load(nicknameKey) }

    static var isLoggedIn: Bool {
        guard let base = baseURL, !base.isEmpty,
              let token = KeychainStore.load(tokenKey), !token.isEmpty else {
            return false
        }
        return true
    }

    /// 32 位小写 hex 随机设备标识，持久保存（非硬件标识，不含个人信息）。
    private static var deviceID: String {
        if let saved = KeychainStore.load(deviceIDKey),
           saved.count == 32,
           saved.allSatisfy({ $0.isNumber || ("a"..."f").contains($0) }) {
            return saved
        }
        let value = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        KeychainStore.save(value, for: deviceIDKey)
        return value
    }

    private static func sha256Hex(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    // MARK: 地址识别与候选列表

    private struct Candidate {
        var base: String
        var isRelay: Bool
    }

    private static func isRelayHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        return lower == "fnos.net" || lower.hasSuffix(".fnos.net")
    }

    /// 纯 FN ID：无点、无斜杠、无冒号的 DNS 标签。
    private static func isPureFNID(_ text: String) -> Bool {
        guard !text.isEmpty, text.count <= 63,
              !text.contains("."), !text.contains("/"), !text.contains(":"),
              !text.hasPrefix("-"), !text.hasSuffix("-") else { return false }
        return text.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
    }

    private static func candidates(for address: String) -> [Candidate] {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard !text.isEmpty else { return [] }

        if text.contains("://") {
            // 含协议：只取 scheme + host + port，丢弃用户粘贴的路径
            guard let components = URLComponents(string: text),
                  let scheme = components.scheme?.lowercased(),
                  let host = components.host, !host.isEmpty else { return [] }
            var base = "\(scheme)://\(host)"
            if let port = components.port { base += ":\(port)" }
            var list = [Candidate(base: base, isRelay: isRelayHost(host))]
            // 无端口、非中继、http 时，失败后再试 fnOS 默认端口
            if components.port == nil, !isRelayHost(host), scheme == "http" {
                list.append(Candidate(base: base + ":5666", isRelay: false))
            }
            return list
        }

        // 无协议：取第一段作为 host[:port]（容忍粘贴了带路径的地址）
        let hostPort = String(text.split(separator: "/").first ?? "")
        guard !hostPort.isEmpty else { return [] }

        if isPureFNID(hostPort) {
            let id = hostPort.lowercased()
            return [
                Candidate(base: "https://\(id).5ddd.com", isRelay: false),
                Candidate(base: "https://\(id).fnos.net", isRelay: true)
            ]
        }

        // IP / 域名（可带端口）：无协议默认 http://；
        // 但中继域名（fnos.net / 5ddd.com）必须走 https
        let hostOnly = hostPort.split(separator: ":").first.map(String.init) ?? hostPort
        let isRelayDomain = isRelayHost(hostOnly)
            || hostOnly.lowercased().hasSuffix(".5ddd.com")
        let base = (isRelayDomain ? "https://" : "http://") + hostPort
        let hasPort = hostPort.contains(":")
        var list = [Candidate(base: base, isRelay: isRelayHost(hostOnly))]
        if !hasPort, !isRelayDomain {
            list.append(Candidate(base: base + ":5666", isRelay: false))
        }
        return list
    }

    // MARK: Cookie 头

    private static func cookieHeader(base: String, token: String?) -> String? {
        var parts: [String] = []
        if let token = token, !token.isEmpty {
            parts.append("music-token=\(token)")
        }
        if let host = URL(string: base)?.host, isRelayHost(host) {
            parts.append("mode=relay")
        }
        return parts.isEmpty ? nil : parts.joined(separator: "; ")
    }

    /// 播放流请求需要的请求头（Resolver 的 Resolved.headers 用）。
    static func streamHeaders() -> [String: String] {
        guard let base = baseURL, let token = KeychainStore.load(tokenKey),
              let cookie = cookieHeader(base: base, token: token) else {
            return [:]
        }
        return ["Cookie": cookie, "User-Agent": DirectHTTP.userAgent]
    }

    // MARK: 登录 / 退出

    static func login(address: String, username: String, password: String) async throws {
        let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !password.isEmpty else {
            throw PlatformError.message("请填写飞牛音乐的用户名和密码。")
        }
        let list = candidates(for: address)
        guard !list.isEmpty else {
            throw PlatformError.message("NAS 地址无法识别。可以填 FN ID、局域网 IP（如 192.168.1.10:5666）或完整域名。")
        }

        // 明文密码只在本地算 SHA-256，算完即丢弃，永不保存
        let body = JSONHelper.encode([
            "username": name,
            "password": sha256Hex(password),
            "deviceId": deviceID
        ])

        var lastError: String?
        for candidate in list {
            guard let url = URL(string: candidate.base + "/music/api/v1/user/password-login") else {
                continue
            }
            var headers = [
                "User-Agent": DirectHTTP.userAgent,
                "Accept": "application/json"
            ]
            if let cookie = cookieHeader(base: candidate.base, token: nil) {
                headers["Cookie"] = cookie
            }
            let data: Data
            let http: HTTPURLResponse
            do {
                (data, http) = try await DirectHTTP.request(
                    url, method: "POST", body: body,
                    headers: headers.merging(["Content-Type": "application/json"]) { _, new in new })
            } catch {
                lastError = (error as? PlatformError)?.errorDescription
                    ?? "网络连接失败，请检查网络后重试。"
                continue
            }
            guard let json = JSONHelper.parse(data) else {
                // 中继 / 反代返回了非 JSON 页面（如登录页 HTML），试下一个候选
                lastError = "服务器返回异常（HTTP \(http.statusCode)），可能不是飞牛音乐服务。"
                continue
            }
            let code = JSONHelper.int(json["code"])
            if code == 0 || code == 200 {
                let payload = JSONHelper.dict(json["data"]) ?? [:]
                guard let token = JSONHelper.string(JSONHelper.first(
                        payload, ["userToken", "token", "accessToken"])),
                      !token.isEmpty else {
                    lastError = "登录成功但没拿到令牌，请确认 NAS 上飞牛音乐版本后重试。"
                    continue
                }
                KeychainStore.save(candidate.base, for: baseURLKey)
                KeychainStore.save(token, for: tokenKey)
                KeychainStore.save(name, for: usernameKey)
                let user = JSONHelper.dict(payload["user"]) ?? [:]
                if let nick = JSONHelper.string(JSONHelper.first(
                        user, ["nickname", "nickName", "name", "username"]))
                    ?? JSONHelper.string(JSONHelper.first(payload, ["nickname", "nickName"])) {
                    KeychainStore.save(nick, for: nicknameKey)
                } else {
                    KeychainStore.delete(nicknameKey)
                }
                return
            }
            if code == 120001 {
                // 账号问题与地址无关，换候选地址重试也没有意义，直接报
                throw PlatformError.message("账号或密码错误（注意 NAS 账号与音乐账号是两套，请用飞牛音乐里注册的账号）。")
            }
            let message = JSONHelper.string(JSONHelper.first(json, ["msg", "message"]))
            lastError = message.map { "飞牛音乐：\($0)" }
                ?? "登录失败（\(code.map { String($0) } ?? "HTTP \(http.statusCode)")）。"
        }

        let tried = list.map { $0.base }.joined(separator: "、")
        throw PlatformError.message(
            "无法登录飞牛音乐：\(lastError ?? "连接失败。")"
            + "（已尝试：\(tried)）请确认 NAS 已开机、飞牛音乐已启动；"
            + "用局域网地址时手机需与 NAS 在同一 Wi-Fi。")
    }

    /// 退出登录：先通知 NAS 注销会话（尽力而为），再清钥匙串（保留 deviceId）。
    static func logout() async {
        if let base = baseURL, let token = KeychainStore.load(tokenKey),
           let url = URL(string: base + "/music/api/v1/user/logout") {
            var headers = [
                "User-Agent": DirectHTTP.userAgent,
                "Content-Type": "application/json"
            ]
            if let cookie = cookieHeader(base: base, token: token) {
                headers["Cookie"] = cookie
            }
            _ = try? await DirectHTTP.request(url, method: "POST",
                                              body: JSONHelper.encode([:]),
                                              headers: headers)
        }
        KeychainStore.delete(baseURLKey)
        KeychainStore.delete(tokenKey)
        KeychainStore.delete(usernameKey)
        KeychainStore.delete(nicknameKey)
        // deviceId 保留：同一台设备下次登录复用
    }

    // MARK: 已登录请求（信封校验）

    private static func requireSession() throws -> (base: String, token: String) {
        guard let base = baseURL, !base.isEmpty,
              let token = KeychainStore.load(tokenKey), !token.isEmpty else {
            throw PlatformError.notConfigured("请先登录飞牛音乐（填 NAS 地址与音乐账号）。")
        }
        return (base, token)
    }

    /// GET 一个 /music/api/v1 下的接口，校验信封 code 后返回整个 JSON。
    private static func apiGET(path: String,
                               params: [(String, String)] = []) async throws -> JSONDict {
        let session = try requireSession()
        guard let url = JSONHelper.queryURL(session.base + path, params) else {
            throw PlatformError.message("请求地址无效。")
        }
        var headers = [
            "User-Agent": DirectHTTP.userAgent,
            "Accept": "application/json"
        ]
        if let cookie = cookieHeader(base: session.base, token: session.token) {
            headers["Cookie"] = cookie
        }
        let (data, http) = try await DirectHTTP.request(url, headers: headers)
        if http.statusCode == 401 || http.statusCode == 403 {
            throw PlatformError.message("飞牛音乐登录已失效，请重新登录。")
        }
        guard let json = JSONHelper.parse(data) else {
            throw PlatformError.message("飞牛音乐服务器返回异常（HTTP \(http.statusCode)），请稍后重试。")
        }
        if let code = JSONHelper.int(json["code"]), code != 0, code != 200 {
            let message = JSONHelper.string(JSONHelper.first(json, ["msg", "message"])) ?? ""
            if code == 401 || message.contains("token") || message.contains("登录")
                || message.contains("未授权") || message.contains("unauthorized") {
                throw PlatformError.message("飞牛音乐登录已失效，请重新登录。")
            }
            throw PlatformError.message(
                message.isEmpty ? "飞牛音乐请求失败（\(code)）。" : "飞牛音乐：\(message)")
        }
        return json
    }

    /// 分页拉全一个列表接口（page 从 1 起，size=100，按 total 判断收尾）。
    private static func pagedList(path: String,
                                  extraParams: [(String, String)] = []) async throws -> [JSONDict] {
        let pageSize = 100
        var collected: [JSONDict] = []
        var seen = Set<String>()
        var page = 1
        while page <= 100 {
            let json = try await apiGET(
                path: path,
                params: extraParams + [("page", String(page)), ("size", String(pageSize))])
            let items = ServiceParse.extractList(from: json)
            if items.isEmpty { break }
            for item in items {
                // 用 guid/id 去重，防止分页重叠时重复
                if let key = JSONHelper.string(JSONHelper.first(
                        item, ["guid", "trackGUID", "playlistGUID", "id"])) {
                    if seen.contains(key) { continue }
                    seen.insert(key)
                }
                collected.append(item)
            }
            if let total = ServiceParse.extractTotal(from: json), collected.count >= total {
                break
            }
            if items.count < pageSize { break }
            page += 1
        }
        return collected
    }

    // MARK: 封面

    /// 封面地址。注意：封面接口需要 Cookie 鉴权，AsyncImage 带不了
    /// 自定义请求头，中继 / 局域网下若服务端要求鉴权，封面可能不显示
    /// （artworkURL 仍填该地址，UI 可另行带头加载）。
    private static func coverURLString(coverID: String) -> String? {
        guard let base = baseURL else { return nil }
        return JSONHelper.queryURL(base + "/music/api/v1/static/cover",
                                   [("coverId", coverID), ("size", "400")])?.absoluteString
    }

    private static func artworkURL(from item: JSONDict) -> String? {
        if let coverID = JSONHelper.string(JSONHelper.first(
                item, ["coverId", "coverID", "cover_id"])), !coverID.isEmpty {
            return coverURLString(coverID: coverID)
        }
        if let cover = JSONHelper.string(JSONHelper.first(
                item, ["cover", "coverUrl", "coverURL", "pic", "image"])), !cover.isEmpty {
            if cover.hasPrefix("http") { return cover }
            return coverURLString(coverID: cover)
        }
        return nil
    }

    // MARK: 我的歌单 / 收藏

    static func myPlaylists() async throws -> [PlatformPlaylistSummary] {
        let items = try await pagedList(path: "/music/api/v1/playlist/list")
        var summaries: [PlatformPlaylistSummary] = [
            PlatformPlaylistSummary(
                id: "fnmusic-liked",
                title: "我喜欢的音乐",
                subtitle: "飞牛音乐收藏",
                artworkURL: nil,
                trackCount: nil)
        ]
        for item in items {
            guard let guid = JSONHelper.string(JSONHelper.first(
                    item, ["guid", "playlistGUID", "playlistGuid", "id"])),
                  !guid.isEmpty else { continue }
            summaries.append(PlatformPlaylistSummary(
                id: "fnmusic-\(guid)",
                title: JSONHelper.string(JSONHelper.first(
                    item, ["name", "title", "playlistName"])) ?? "未命名歌单",
                subtitle: JSONHelper.string(JSONHelper.first(
                    item, ["description", "desc", "creator", "owner"])) ?? "飞牛音乐歌单",
                artworkURL: artworkURL(from: item),
                trackCount: JSONHelper.int(JSONHelper.first(
                    item, ["trackCount", "songCount", "count", "total", "musicCount"]))
            ))
        }
        return summaries
    }

    static func playlistTracks(summaryID: String) async throws -> [Track] {
        if summaryID == "fnmusic-liked" {
            let items = try await pagedList(path: "/music/api/v1/favorite-track/list")
            return items.compactMap(mapTrack)
        }
        let guid = summaryID.hasPrefix("fnmusic-")
            ? String(summaryID.dropFirst("fnmusic-".count)) : summaryID
        let items = try await pagedList(
            path: "/music/api/v1/track/playlist-detail/list",
            extraParams: [("playlistGUID", guid)])
        return items.compactMap(mapTrack)
    }

    /// 宽容映射一首歌。歌单详情条目可能把歌曲嵌在 track/song 里。
    private static func mapTrack(_ item: JSONDict) -> Track? {
        let song = JSONHelper.dict(JSONHelper.first(item, ["track", "song", "trackInfo"])) ?? item
        func pick(_ keys: [String]) -> Any? {
            JSONHelper.first(song, keys) ?? JSONHelper.first(item, keys)
        }
        guard let guid = JSONHelper.string(pick(
                ["guid", "trackGUID", "trackGuid", "id"])), !guid.isEmpty else {
            return nil
        }
        let artist = ServiceParse.artistName(pick(
            ["artist", "artistName", "artists", "singer", "singerName"])) ?? "未知歌手"
        let albumValue = pick(["album", "albumName"])
        let album = JSONHelper.string(albumValue)
            ?? JSONHelper.dict(albumValue).flatMap { JSONHelper.string($0["name"]) }
        return Track(
            id: "fnmusic-\(guid)",
            title: JSONHelper.string(pick(["title", "name", "trackName", "songName"])) ?? "未知曲目",
            artist: artist,
            album: album,
            artworkURL: artworkURL(from: song) ?? artworkURL(from: item),
            duration: ServiceParse.duration(pick(["duration", "durationSeconds", "length", "time"])),
            source: "fnmusic",
            resolveKey: "fnmusic:\(guid)"
        )
    }

    // MARK: 搜索

    static func search(_ query: String) async throws -> [Track] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        let json = try await apiGET(
            path: "/music/api/v1/search/track",
            params: [("q", text), ("page", "1"), ("size", "30")])
        return ServiceParse.extractList(from: json).compactMap(mapTrack)
    }

    // MARK: 播放取链

    /// 飞牛音乐直接流式播放 NAS 上的原始文件，不分音质档位
    /// （所选音质不影响取链，标签如实写「高品质 原始文件」）。
    /// 请求需带 streamHeaders() 的 Cookie 头。
    static func playbackURL(trackGUID: String,
                            quality: AudioQuality) -> (URL, String)? {
        guard let base = baseURL, !trackGUID.isEmpty,
              let url = JSONHelper.queryURL(base + "/music/api/v1/track/stream",
                                            [("guid", trackGUID)]) else {
            return nil
        }
        return (url, "高品质 原始文件")
    }
}

// MARK: - 咪咕音乐（一键网页授权）
//
// 登录方式：在 App 内打开咪咕官网网页（loginURLString），用户在网页里
// 完成官方登录后，提取 pacmtoken Cookie 存钥匙串（migu.pacmtoken 及
// 完整 Cookie 串 migu.cookies），并 markLoggedIn(.migu)。
// 不收集账号密码，登录全程在咪咕官方页面内完成。
//
// 个人歌单 / 播放接口为公开接口形态，未经真账号验证（见各处注释）：
// 解析尽量宽容，失败时明确提示可用公开歌单链接导入兜底，绝不假装成功。
// 播放只使用咪咕按账号权益返回的地址（toneFlag 按音质降级尝试）。

enum MiguService {
    static let loginURLString = "https://music.migu.cn/"

    private static let pacmtokenKey = "migu.pacmtoken"
    private static let cookiesKey = "migu.cookies"

    static var isLoggedIn: Bool {
        PlatformAccount.isLoggedIn(.migu)
            && KeychainStore.load(pacmtokenKey) != nil
    }

    static func logout() {
        KeychainStore.delete(pacmtokenKey)
        KeychainStore.delete(cookiesKey)
        PlatformAccount.logout(.migu)
    }

    // MARK: 网页授权回调

    /// 网页登录完成后由 UI 把 WebView 的 Cookie 交进来。
    /// 提取 pacmtoken 存钥匙串并校验；校验接口失败不否定登录——
    /// 网页登录态以 pacmtoken 为准，只要它存在即视为登录成功
    /// （资料接口未验证、可能变动，不应因此误判未登录）。
    static func handleLoginCookies(_ cookies: [HTTPCookie]) async -> Bool {
        guard let pacmtoken = cookies.first(where: {
                $0.name.lowercased() == "pacmtoken" && !$0.value.isEmpty
              })?.value else {
            return false
        }
        KeychainStore.save(pacmtoken, for: pacmtokenKey)
        // 完整 Cookie 串（同名去重，后出现的值优先）
        var order: [String] = []
        var values: [String: String] = [:]
        for cookie in cookies where !cookie.value.isEmpty {
            if values[cookie.name] == nil { order.append(cookie.name) }
            values[cookie.name] = cookie.value
        }
        let cookieString = order.map { "\($0)=\(values[$0] ?? "")" }.joined(separator: "; ")
        KeychainStore.save(cookieString, for: cookiesKey)
        // 同步进 PlatformSession，markLoggedIn 时一并持久化到钥匙串
        let session = PlatformSession.shared(.migu)
        for cookie in cookies {
            session.setCookie(name: cookie.name, value: cookie.value,
                              domain: cookie.domain, path: cookie.path)
        }
        let nickname = await fetchNickname()
        PlatformAccount.markLoggedIn(.migu, nickname: nickname)
        return true
    }

    /// 尽力校验并取昵称（账户资料接口形态未验证，失败返回 nil 不影响登录）。
    private static func fetchNickname() async -> String? {
        let candidates = [
            "https://music.migu.cn/v3/api/user/info",
            "https://app.c.nf.migu.cn/MIGUM3.0/user/info/v1.0"
        ]
        for text in candidates {
            guard let url = URL(string: text),
                  let (data, _) = try? await DirectHTTP.request(url, headers: headers()),
                  let json = JSONHelper.parse(data) else { continue }
            let payload = JSONHelper.dict(json["data"]) ?? json
            if let nickname = JSONHelper.string(JSONHelper.first(
                    payload, ["nickName", "nickname", "userName", "name"])),
               !nickname.isEmpty {
                return nickname
            }
        }
        return nil
    }

    // MARK: 请求头

    /// 固定头（channel/appid/platform 为公开接口形态的常见取值，未验证，
    /// 若接口返回异常需按真机抓包调整）+ 登录 Cookie。
    private static func headers() -> [String: String] {
        var headers = [
            "User-Agent": DirectHTTP.userAgent,
            "Referer": "https://music.migu.cn/",
            "channel": "014000D",
            "appid": "yyapp2.0",
            "platform": "H5",
            "Accept": "application/json"
        ]
        if let cookies = KeychainStore.load(cookiesKey), !cookies.isEmpty {
            headers["Cookie"] = cookies
        } else if let pacmtoken = KeychainStore.load(pacmtokenKey), !pacmtoken.isEmpty {
            headers["Cookie"] = "pacmtoken=\(pacmtoken)"
        }
        return headers
    }

    private static func getJSON(_ url: URL) async throws -> JSONDict {
        let (data, http) = try await DirectHTTP.request(url, headers: headers())
        guard let json = JSONHelper.parse(data) else {
            throw PlatformError.message("咪咕服务器返回异常（HTTP \(http.statusCode)），请稍后重试。")
        }
        return json
    }

    /// 接口 code 是否表示成功（咪咕常见 "000000" / "0" / 0 / 200，
    /// 无 code 字段时不判失败，交给内容解析）。
    private static func isSuccessCode(_ json: JSONDict) -> Bool {
        guard let raw = json["code"], !(raw is NSNull) else { return true }
        if let text = JSONHelper.string(raw) {
            return text == "000000" || text == "0" || text == "200"
        }
        return true
    }

    // MARK: 我的歌单

    /// 个人歌单（接口形态未验证：app.c.nf.migu.cn MIGUM3.0 用户歌单列表）。
    /// pageNo 分页拉全、宽容解析；读不到时抛中文错误，提示链接导入兜底。
    /// 不确定「我喜欢」入口形态，因此不加假的收藏条目。
    static func myPlaylists() async throws -> [PlatformPlaylistSummary] {
        guard isLoggedIn else {
            throw PlatformError.notConfigured("请先完成咪咕音乐网页授权登录。")
        }
        let pageSize = 50
        var summaries: [PlatformPlaylistSummary] = []
        var seen = Set<String>()
        var pageNo = 1
        while pageNo <= 40 {
            guard let url = JSONHelper.queryURL(
                "https://app.c.nf.migu.cn/MIGUM3.0/user/playlist/list/v1.0",
                [("pageNo", String(pageNo)), ("pageSize", String(pageSize))]) else {
                throw PlatformError.message("请求地址无效。")
            }
            let json: JSONDict
            do {
                json = try await getJSON(url)
            } catch {
                throw PlatformError.message(
                    "读取咪咕个人歌单失败（接口可能变动或登录已失效）。"
                    + "可重新授权登录，或改用粘贴公开歌单链接导入兜底。")
            }
            let items = ServiceParse.extractList(from: json)
            if items.isEmpty {
                if pageNo == 1 {
                    throw PlatformError.emptyResult(
                        "没有读到咪咕个人歌单（接口可能变动、登录已失效或歌单为空）。"
                        + "可重新授权登录，或改用粘贴公开歌单链接导入兜底。")
                }
                break
            }
            for item in items {
                guard let id = JSONHelper.string(JSONHelper.first(
                        item, ["playlistId", "musicListId", "listId", "id"])),
                      !id.isEmpty, !seen.contains(id) else { continue }
                seen.insert(id)
                summaries.append(PlatformPlaylistSummary(
                    id: "migu-\(id)",
                    title: JSONHelper.string(JSONHelper.first(
                        item, ["playlistName", "musicListName", "name", "title"])) ?? "未命名歌单",
                    subtitle: "咪咕歌单",
                    artworkURL: artworkURL(from: item),
                    trackCount: JSONHelper.int(JSONHelper.first(
                        item, ["songCount", "trackCount", "musicNum", "count", "total"]))
                ))
            }
            if let total = ServiceParse.extractTotal(from: json),
               summaries.count >= total {
                break
            }
            if items.count < pageSize { break }
            pageNo += 1
        }
        return summaries
    }

    // MARK: 歌单曲目

    /// 公开 / 个人歌单曲目：musicListContent.do 形态宽容解析分页；
    /// 首选接口读不到时回退网页端 getPlaylistInfo 形态（与链接导入一致）。
    static func playlistTracks(summaryID: String) async throws -> [Track] {
        let listID = summaryID.hasPrefix("migu-")
            ? String(summaryID.dropFirst("migu-".count)) : summaryID
        guard !listID.isEmpty else {
            throw PlatformError.message("歌单 ID 无效。")
        }

        let pageSize = 50
        var tracks: [Track] = []
        var seen = Set<String>()
        var pageNo = 1
        while pageNo <= 40 {
            guard let url = JSONHelper.queryURL(
                "https://app.c.nf.migu.cn/MIGUM3.0/musicListContent.do",
                [("musicListId", listID), ("playlistId", listID),
                 ("pageNo", String(pageNo)), ("pageSize", String(pageSize))]) else {
                throw PlatformError.message("请求地址无效。")
            }
            guard let json = try? await getJSON(url) else { break }
            let items = ServiceParse.extractList(from: json)
            if items.isEmpty { break }
            for item in items {
                guard let track = mapSong(item), !seen.contains(track.id) else { continue }
                seen.insert(track.id)
                tracks.append(track)
            }
            if let total = ServiceParse.extractTotal(from: json), tracks.count >= total {
                break
            }
            if items.count < pageSize { break }
            pageNo += 1
        }
        if !tracks.isEmpty { return tracks }

        // 兜底：网页端歌单详情形态
        if let url = JSONHelper.queryURL(
            "https://music.migu.cn/v3/api/music/audioPlayer/getPlaylistInfo",
            [("playlistId", listID)]),
           let json = try? await getJSON(url) {
            let fallback = ServiceParse.extractList(from: json).compactMap(mapSong)
            if !fallback.isEmpty { return fallback }
        }
        throw PlatformError.emptyResult(
            "没有读到这个咪咕歌单的曲目（歌单可能非公开或接口变动）。"
            + "可改用粘贴公开歌单链接导入，或手动粘贴曲目列表兜底。")
    }

    // MARK: 搜索

    static func search(_ query: String) async throws -> [Track] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        guard let url = JSONHelper.queryURL(
            "https://app.u.nf.migu.cn/pc/resource/song/item/search/v1.0",
            [("text", text), ("pageNo", "1"), ("pageSize", "30")]) else {
            throw PlatformError.message("请求地址无效。")
        }
        let json: JSONDict
        do {
            json = try await getJSON(url)
        } catch {
            throw PlatformError.message("咪咕搜索失败，请检查网络后重试。")
        }
        var tracks: [Track] = []
        var seen = Set<String>()
        for item in ServiceParse.extractList(from: json) {
            guard let track = mapSong(item), !seen.contains(track.id) else { continue }
            seen.insert(track.id)
            tracks.append(track)
        }
        return tracks
    }

    /// 宽容映射一首歌：播放关键是 copyrightId + contentId。
    /// resolveKey 编码：migu:<copyrightId>|<contentId>（一侧可空）。
    private static func mapSong(_ item: JSONDict) -> Track? {
        // 有些形态把歌曲嵌在 song/music 子字典里
        let song = JSONHelper.dict(JSONHelper.first(item, ["song", "music", "songInfo"])) ?? item
        func pick(_ keys: [String]) -> Any? {
            JSONHelper.first(song, keys) ?? JSONHelper.first(item, keys)
        }
        let copyrightID = JSONHelper.string(pick(["copyrightId", "copyrightID"])) ?? ""
        let contentID = JSONHelper.string(pick(
            ["contentId", "contentID", "songId", "songID", "id"])) ?? ""
        guard !copyrightID.isEmpty || !contentID.isEmpty else { return nil }
        let artist = ServiceParse.artistName(pick(
            ["singerName", "artistName", "singers", "artists", "singer", "artist"]))
            ?? "未知歌手"
        let albumValue = pick(["albumName", "album"])
        let album = JSONHelper.string(albumValue)
            ?? JSONHelper.dict(albumValue).flatMap { JSONHelper.string($0["name"]) }
        return Track(
            id: "migu-\(contentID.isEmpty ? copyrightID : contentID)",
            title: JSONHelper.string(pick(["songName", "name", "title", "musicName"])) ?? "未知歌曲",
            artist: artist,
            album: album,
            artworkURL: artworkURL(from: song) ?? artworkURL(from: item),
            duration: ServiceParse.duration(pick(["duration", "length", "time"])),
            source: "migu",
            resolveKey: "migu:\(copyrightID)|\(contentID)"
        )
    }

    private static func artworkURL(from item: JSONDict) -> String? {
        guard let cover = JSONHelper.string(JSONHelper.first(
                item, ["img3", "img2", "img1", "cover", "picUrl", "albumPic",
                       "coverUrl", "image"])), !cover.isEmpty else {
            return nil
        }
        if cover.hasPrefix("//") { return "https:" + cover }
        return cover
    }

    // MARK: 播放取链（按音质、按账号权益）

    /// payload 为 resolveKey 中 "migu:" 之后的部分：copyrightId|contentId。
    /// toneFlag 按所选音质降级尝试（SQ 无损 / HQ 高品质 / PQ、LQ 标准），
    /// 只播放咪咕按账号权益返回的地址；cannotCode（如 440013 无权益）
    /// 时继续降档，全部不行返回 nil，由播放器走跨平台匹配兜底。
    static func playbackURL(payload: String,
                            quality: AudioQuality) async throws -> (URL, String)? {
        let parts = payload.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        let copyrightID = parts.first ?? ""
        let contentID = parts.count > 1 ? parts[1] : ""
        guard !copyrightID.isEmpty || !contentID.isEmpty else { return nil }

        let attempts: [(toneFlag: String, label: String)]
        switch quality {
        case .lossless:
            attempts = [("SQ", "无损 SQ"), ("HQ", "高品质 HQ"),
                        ("PQ", "标准 PQ"), ("LQ", "标准 LQ")]
        case .high, .auto:
            attempts = [("HQ", "高品质 HQ"), ("PQ", "标准 PQ"), ("LQ", "标准 LQ")]
        case .standard:
            attempts = [("PQ", "标准 PQ"), ("LQ", "标准 LQ")]
        }

        for attempt in attempts {
            guard let url = JSONHelper.queryURL(
                "https://app.c.nf.migu.cn/MIGUM3.0/strategy/pc/listen/v1.0",
                [("resourceType", "2"),
                 ("copyrightId", copyrightID),
                 ("contentId", contentID),
                 ("toneFlag", attempt.toneFlag)]),
                  let json = try? await getJSON(url) else {
                continue
            }
            // cannotCode 非 0 表示该档位不可播（如 440013 无权益），降档再试
            let payloadDict = JSONHelper.dict(json["data"]) ?? [:]
            let cannot = JSONHelper.string(JSONHelper.first(payloadDict, ["cannotCode"]))
                ?? JSONHelper.string(json["cannotCode"])
            if let cannot = cannot, !cannot.isEmpty, cannot != "0", cannot != "000000" {
                continue
            }
            if !isSuccessCode(json) { continue }
            var rawURL = JSONHelper.string(JSONHelper.first(
                payloadDict, ["url", "playUrl", "playURL", "listenUrl"]))
                ?? JSONHelper.string(json["url"])
            if rawURL == nil, let dataText = json["data"] as? String,
               dataText.hasPrefix("http") {
                rawURL = dataText
            }
            guard let text = rawURL, text.hasPrefix("http") else { continue }
            // 咪咕 CDN 常返回 http 地址，升级 https 避免 ATS 拦截
            let secure = text.hasPrefix("http://")
                ? "https://" + String(text.dropFirst("http://".count)) : text
            if let playURL = URL(string: secure) {
                return (playURL, attempt.label)
            }
        }
        return nil
    }
}

// MARK: - 汽水音乐（协议阻塞，不做假登录）
//
// 汽水音乐的登录与播放依赖抖音官方安全 SDK 的会话签名，
// 第三方 App 无法合法复刻该签名流程；市面上也没有公开可用的
// 个人歌单接口。因此不提供任何假的扫码 / 登录入口，
// 只如实说明原因，并给出可用的兜底方式。

enum SodaService {
    static var isLoggedIn: Bool { false }

    static func logout() {
        // 从未保存过任何汽水音乐凭据，无需清理
    }

    static var unavailableReason: String {
        "汽水音乐的登录依赖抖音官方安全 SDK 的会话签名，第三方 App 无法合法接入，"
            + "因此暂不支持登录与个人歌单。你可以手动粘贴曲目列表导入，"
            + "导入的歌曲会通过跨平台匹配播放（Apple 试听 / Audius 全曲 / 本地文件）。"
    }
}

// MARK: - 波点音乐（协议阻塞，不做假登录）
//
// 波点音乐的接口请求签名公式未公开，无法可靠实现登录、个人歌单
// 与按权益播放；强行猜测只会做出用不了的假登录。因此不提供任何
// 假的扫码 / 登录入口，只如实说明原因，并给出可用的兜底方式。

enum BodianService {
    static var isLoggedIn: Bool { false }

    static func logout() {
        // 从未保存过任何波点音乐凭据，无需清理
    }

    static var unavailableReason: String {
        "波点音乐的接口签名公式未公开，暂无法可靠接入登录与个人歌单。"
            + "你可以手动粘贴曲目列表导入，导入的歌曲会通过跨平台匹配播放"
            + "（Apple 试听 / Audius 全曲 / 本地文件）。"
    }
}
