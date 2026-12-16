import Foundation

// MARK: - QQ 音乐扫码登录（直连腾讯服务器）
//
// 协议事实来源（未复制任何 AGPL/GPL 代码）：
// - L-1124/QQMusicApi 登录模块文档 https://l-1124.github.io/QQMusicApi/
// - mygo-music-qqmusic / go-music-api 的微信扫码实现说明
// 默认微信扫码（三步、无 Cookie 链、更可靠），QQ 账号扫码为备选
// （ptlogin 链已实现到 graph code，最后一步字段未核实，见下方说明）。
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
        // QQ 账号扫码登录扩存（供刷新用），微信登录时可能为空
        var openid: String = ""
        var accessToken: String = ""   // access_token
        var unionid: String = ""
        var expiredAt: Int64 = 0       // expired_at（秒级时间戳，0=未知）

        init() {}

        private enum CodingKeys: String, CodingKey {
            case musicID, musicKey, refreshKey, refreshToken, encryptUin
            case loginType, nickname, guid
            case openid, accessToken, unionid, expiredAt
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(musicID, forKey: .musicID)
            try container.encode(musicKey, forKey: .musicKey)
            try container.encode(refreshKey, forKey: .refreshKey)
            try container.encode(refreshToken, forKey: .refreshToken)
            try container.encode(encryptUin, forKey: .encryptUin)
            try container.encode(loginType, forKey: .loginType)
            try container.encode(nickname, forKey: .nickname)
            try container.encode(guid, forKey: .guid)
            try container.encode(openid, forKey: .openid)
            try container.encode(accessToken, forKey: .accessToken)
            try container.encode(unionid, forKey: .unionid)
            try container.encode(expiredAt, forKey: .expiredAt)
        }

        // 自定义解码：旧版本存下的凭据没有新字段，
        // 合成的 Decodable 会因缺键失败导致被迫重新登录，故逐字段容缺。
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            musicID = try container.decodeIfPresent(String.self, forKey: .musicID) ?? ""
            musicKey = try container.decodeIfPresent(String.self, forKey: .musicKey) ?? ""
            refreshKey = try container.decodeIfPresent(String.self, forKey: .refreshKey) ?? ""
            refreshToken = try container.decodeIfPresent(String.self, forKey: .refreshToken) ?? ""
            encryptUin = try container.decodeIfPresent(String.self, forKey: .encryptUin) ?? ""
            loginType = try container.decodeIfPresent(Int.self, forKey: .loginType) ?? 1
            nickname = try container.decodeIfPresent(String.self, forKey: .nickname) ?? ""
            guid = try container.decodeIfPresent(String.self, forKey: .guid) ?? ""
            openid = try container.decodeIfPresent(String.self, forKey: .openid) ?? ""
            accessToken = try container.decodeIfPresent(String.self, forKey: .accessToken) ?? ""
            unionid = try container.decodeIfPresent(String.self, forKey: .unionid) ?? ""
            expiredAt = try container.decodeIfPresent(Int64.self, forKey: .expiredAt) ?? 0
        }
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

    /// 写操作专用：成功判定为 req code==0（musicu 已校验）且
    /// data.retCode==0；retCode 非 0 或缺失（平台未确认）都如实抛错，
    /// 绝不假装成功。只发一次，不自动重试。
    @discardableResult
    private static func musicuWrite(module: String, method: String,
                                    param: JSONDict) async throws -> JSONDict {
        let data: JSONDict
        do {
            data = try await musicu(module: module, method: method, param: param)
        } catch let error as PlatformError {
            // 网络中断 / 响应异常时请求可能已到达服务器，结果未确认；
            // 平台明确返回的业务错误码才是明确失败。
            let text = error.errorDescription ?? ""
            if text.hasPrefix("网络连接失败") || text.hasPrefix("平台没有返回")
                || text.contains("服务器返回异常") {
                throw PlatformError.unconfirmed(
                    "操作可能已提交，但 QQ 音乐未确认结果。请刷新歌单确认是否已生效，不要重复操作。")
            }
            throw error
        }
        guard let retCode = JSONHelper.int(JSONHelper.first(data, ["retCode", "ret_code"])) else {
            throw PlatformError.unconfirmed(
                "操作已提交，但 QQ 音乐未确认结果。请刷新歌单确认是否已生效，不要重复操作。")
        }
        guard retCode == 0 else {
            let message = JSONHelper.string(
                JSONHelper.first(data, ["retMsg", "msg", "message", "errMsg"])) ?? ""
            throw PlatformError.message(message.isEmpty
                ? "QQ 音乐操作失败（retCode \(retCode)），请稍后重试。"
                : "QQ 音乐：\(message)")
        }
        return data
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

    // MARK: - QQ 账号扫码（备选）
    //
    // 流程：ptqrshow 取二维码 PNG + qrsig → ptqrlogin 轮询 ptuiCB
    // （66 等待 / 67 已扫 / 65 过期 / 0 成功）→ check_sig Cookie 链 →
    // graph.qq.com authorize 换 code → musicu LoginServer/Login
    // 存 loginType=2 凭据。
    // 未核实点：最后一步 Login 的 param 字段名未能从公开文档
    // （L-1124 QQMusicApi）核实，故实现到拿到 graph code 为止，
    // 明确报错并保留微信扫码兜底，不猜字段、不假装登录成功。
    // 凭据结构已扩存 openid/access_token/unionid/expired_at，
    // 字段核实后只需补最后一步即可。

    private static var qqQrSig: String?
    /// qrsig 代次令牌：每次取码 / 取消 / 清理都递增，
    /// 旧请求晚回时凭代次不一致直接丢弃，不回写 qrsig。
    private static var qqQrGeneration = 0
    /// 本次二维码生成时刻，轮询总时限以此为准。
    private static var qqQrStartedAt: Date?
    private static let qqAppID = "100497308"

    /// ptlogin 链只允许 qq.com 本域（精确等于或 .qq.com 子域），
    /// 防 evilqq.com / qq.com.evil.com 之类后缀混淆。
    private static func isQQHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return host == "qq.com" || host.hasSuffix(".qq.com")
    }

    /// QQ 账号扫码的临时 Cookie（ptlogin / graph 下发）。
    /// 失败 / 取消 / 过期 / 登录成功后都清理，不与 QQ 音乐
    /// 登录态混存；uin 是音乐会话 Cookie，不在此列。
    private static let ptloginCookieNames: Set<String> = [
        "qrsig", "ptcz", "pt2gguin", "skey", "p_skey", "p_uin",
        "pt4_token", "supertoken", "RK", "pt_clientver", "pt_serverip"
    ]

    private static func clearPtloginCookies() {
        PlatformSession.shared(.qq).deleteCookies(
            named: ptloginCookieNames, domainSuffix: "qq.com")
    }

    /// 结束一次 QQ 扫码尝试：作废代次、清 qrsig 与临时 Cookie。
    private static func endQQLoginAttempt() {
        qqQrGeneration += 1
        qqQrSig = nil
        qqQrStartedAt = nil
        clearPtloginCookies()
    }

    /// 用户取消 / 切换登录方式时由扫码页调用。
    static func cancelQQLogin() {
        endQQLoginAttempt()
    }

    /// 旧的内容型入口不适用 QQ 扫码（平台返回的是图片），保留签名兼容。
    static func makeQQQR() async throws -> String {
        throw PlatformError.message("QQ 扫码请使用图片二维码入口，或改用微信扫码登录。")
    }

    /// 取 QQ 扫码二维码图片（PNG 数据），供 QRLoginView 的图片路径展示。
    static func makeQQQRImage() async throws -> Data {
        // 请求前清零：作废上一张码与旧 qrsig，旧请求晚回也不能回写
        qqQrGeneration += 1
        let generation = qqQrGeneration
        qqQrSig = nil
        qqQrStartedAt = nil
        clearPtloginCookies()
        let random = String(Double.random(in: 0..<1))
        guard let url = JSONHelper.queryURL("https://ssl.ptlogin2.qq.com/ptqrshow", [
            ("appid", "716027609"), ("e", "2"), ("l", "M"), ("s", "3"),
            ("d", "72"), ("v", "4"), ("t", random), ("daid", "383"),
            ("pt_3rd_aid", qqAppID)
        ]) else { throw PlatformError.message("二维码地址无效。") }
        let data: Data
        let http: HTTPURLResponse
        do {
            (data, http) = try await PlatformSession.shared(.qq).get(
                url, headers: ["Referer": "https://xui.ptlogin2.qq.com/", "User-Agent": desktopUA]
            )
        } catch {
            // 取码失败也清理临时 Cookie（代次未被取代时）
            if generation == qqQrGeneration { endQQLoginAttempt() }
            throw error
        }
        // 期间已取消 / 重新取码：本次响应作废，不回写状态
        guard generation == qqQrGeneration else {
            throw PlatformError.message("二维码获取已取消，请重试或改用微信扫码登录。")
        }
        // 只认本次响应 Set-Cookie 里的 qrsig，不从 Cookie 存储兜底，
        // 避免把上一次尝试的旧 qrsig 当成本次的。
        let setCookie = http.value(forHTTPHeaderField: "Set-Cookie") ?? ""
        let sig = JSONHelper.regexCapture("qrsig=([^;,\\s]+)", in: setCookie)
        // 校验确为 PNG 图片（魔数 89 50 4E 47），避免把错误页当二维码展示
        let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47]
        guard let sig = sig, !sig.isEmpty, data.count > pngMagic.count,
              Array(data.prefix(pngMagic.count)) == pngMagic else {
            endQQLoginAttempt()
            throw PlatformError.message("没能获取 QQ 登录二维码，请改用微信扫码或稍后重试。")
        }
        qqQrSig = sig
        qqQrStartedAt = Date()
        return data
    }

    static func pollQQQR() async throws -> QRLoginState {
        guard let sig = qqQrSig else { return .expired }
        let generation = qqQrGeneration
        // 轮询总时限 3 分钟：超时按过期处理并清理，不无限轮询
        if let startedAt = qqQrStartedAt,
           Date().timeIntervalSince(startedAt) > 180 {
            endQQLoginAttempt()
            return .expired
        }
        let millis = Int64(Date().timeIntervalSince1970 * 1000)
        guard let url = JSONHelper.queryURL("https://ssl.ptlogin2.qq.com/ptqrlogin", [
            ("u1", "https://graph.qq.com/oauth2.0/login_jump"),
            ("ptqrtoken", String(hash33(sig, seed: 0))),
            ("ptredirect", "0"), ("h", "1"), ("t", "1"), ("g", "1"),
            ("from_ui", "1"), ("ptlang", "2052"),
            ("action", "0-0-\(millis)"),
            ("pt_uistyle", "40"),
            ("aid", "716027609"), ("daid", "383"),
            ("pt_3rd_aid", qqAppID)
        ]) else { return .failed("轮询地址无效。") }
        let data: Data
        do {
            (data, _) = try await PlatformSession.shared(.qq).get(
                url, headers: ["Referer": "https://xui.ptlogin2.qq.com/", "User-Agent": desktopUA]
            )
        } catch {
            // 轮询失败：清理本次尝试的临时 Cookie 后如实报错
            if generation == qqQrGeneration { endQQLoginAttempt() }
            return .failed(error.localizedDescription)
        }
        // 旧轮询晚回（已取消 / 已换新码）：不处理、不回写
        guard generation == qqQrGeneration, qqQrSig == sig else {
            return .waiting
        }
        let text = String(data: data, encoding: .utf8) ?? ""
        guard let codeText = JSONHelper.regexCapture("ptuiCB\\('(\\d+)'", in: text),
              let code = Int(codeText) else {
            return .waiting // 响应不可解析时按等待处理，下一轮再看
        }
        switch code {
        case 66:
            return .waiting
        case 67:
            return .scanned
        case 65:
            endQQLoginAttempt()
            return .expired
        case 0:
            // ptuiCB 第三个参数是 check_sig 地址，走完 Cookie 链再换 code；
            // 地址主机必须是 qq.com 本域，防后缀混淆跳到第三方
            guard let checkSig = JSONHelper.regexCapture(
                    "ptuiCB\\('\\d+','\\d+','([^']+)'", in: text),
                  let checkURL = URL(string: checkSig),
                  checkURL.scheme == "https",
                  isQQHost(checkURL.host) else {
                endQQLoginAttempt()
                return .failed("QQ 扫码确认后返回异常，请重试或改用微信扫码登录。")
            }
            return try await finishQQLogin(checkSigURL: checkURL, generation: generation)
        default:
            endQQLoginAttempt()
            return .failed("QQ 扫码状态异常（\(code)），请重试或改用微信扫码登录。")
        }
    }

    /// check_sig Cookie 链 + graph authorize 换 code。
    /// 拿到 code 后因最后一步 Login param 字段名未核实而明确报错，
    /// 不保存任何半成品凭据、不标记登录；微信扫码为兜底。
    /// 无论成败，退出时都清理 ptlogin 临时 Cookie（代次未被
    /// 新尝试取代时才清，避免误清新尝试的状态）。
    private static func finishQQLogin(checkSigURL: URL,
                                      generation: Int) async throws -> QRLoginState {
        defer {
            if generation == qqQrGeneration {
                endQQLoginAttempt()
            }
        }
        let session = PlatformSession.shared(.qq)
        // check_sig：响应会下发 p_skey 等 Cookie，由会话自动捕获；
        // 重定向最终 URL 同样必须落在 qq.com 本域，否则不信任
        let (_, checkHTTP) = try await session.get(
            checkSigURL,
            headers: ["Referer": "https://xui.ptlogin2.qq.com/", "User-Agent": desktopUA]
        )
        guard generation == qqQrGeneration else {
            return .failed("QQ 扫码已取消，请重试或改用微信扫码登录。")
        }
        guard isQQHost(checkHTTP.url?.host) else {
            return .failed("QQ 扫码确认后返回异常，请重试或改用微信扫码登录。")
        }
        let redirect = "https://y.qq.com/portal/wx_redirect.html?login_type=1&surl=https://y.qq.com/"
        guard let authorizeURL = JSONHelper.queryURL("https://graph.qq.com/oauth2.0/authorize", [
            ("response_type", "code"),
            ("client_id", qqAppID),
            ("redirect_uri", redirect),
            ("state", "state"),
            ("display", "pc")
        ]) else {
            return .failed("QQ 授权地址无效，请改用微信扫码登录。")
        }
        let (data, http) = try await session.get(
            authorizeURL, headers: ["User-Agent": desktopUA]
        )
        guard generation == qqQrGeneration else {
            return .failed("QQ 扫码已取消，请重试或改用微信扫码登录。")
        }
        // 重定向最终 URL 必须在 qq.com 本域；跳到站外一律不信任，
        // 也不从站外页面正文里捞 code。
        guard isQQHost(http.url?.host) else {
            return .failed("QQ 扫码已确认，但授权跳转异常，请重试或改用微信扫码登录。")
        }
        // code 在重定向后的最终 URL 查询串里，兜底再从正文找
        var graphCode: String?
        if let finalURL = http.url,
           let components = URLComponents(url: finalURL, resolvingAgainstBaseURL: false) {
            graphCode = components.queryItems?.first(where: { $0.name == "code" })?.value
        }
        if graphCode == nil {
            let text = String(data: data, encoding: .utf8) ?? ""
            graphCode = JSONHelper.regexCapture("[?&]code=([A-Za-z0-9_-]+)", in: text)
        }
        guard graphCode != nil else {
            return .failed("QQ 扫码已确认，但没能完成授权（可能需要在 QQ 里确认授权），请重试或改用微信扫码登录。")
        }
        // 已拿到 graph code。最后一步 musicu LoginServer/Login 的
        // param 字段名未核实，按约定不猜字段：明确报错，保留微信兜底。
        // code 本身不保存、不落盘。
        return .failed("已扫码确认，但 QQ 账号登录的最后一步协议尚未核实，暂时无法完成登录。请改用微信扫码登录（歌单和收藏一样能拿到）。")
    }

    // MARK: - 凭据保存 / 刷新

    /// 保存凭据。登录时（isRefresh=false）一律新建，只保留旧 guid，
    /// 避免上一个账号的 openid / refresh 等字段残留混到新账号；
    /// 刷新时才与现有凭据合并，且返回的 musicID 必须与现有的一致，
    /// 不一致说明串号，直接拒绝保存。
    private static func storeCredentials(from data: JSONDict, loginType: Int,
                                         isRefresh: Bool = false) throws {
        let existing = credentials
        var cred: Credentials
        if isRefresh {
            guard let existing = existing else {
                throw PlatformError.message("QQ 音乐登录状态已失效，请重新扫码登录。")
            }
            cred = existing
        } else {
            cred = Credentials()
            cred.guid = existing?.guid ?? ""
        }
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
        if let value = JSONHelper.string(JSONHelper.first(data, ["openid", "open_id"])) {
            cred.openid = value
        }
        if let value = JSONHelper.string(JSONHelper.first(data, ["access_token", "accessToken"])) {
            cred.accessToken = value
        }
        if let value = JSONHelper.string(JSONHelper.first(data, ["unionid", "union_id"])) {
            cred.unionid = value
        }
        if let value = JSONHelper.int64(JSONHelper.first(data, ["expired_at", "expiredAt"])) {
            cred.expiredAt = value
        }
        if cred.guid.isEmpty {
            cred.guid = (0..<32).map { _ in String("0123456789abcdef".randomElement() ?? "0") }.joined()
        }
        guard !cred.musicID.isEmpty, !cred.musicKey.isEmpty else {
            throw PlatformError.message("QQ 音乐登录返回缺少凭据，请重新扫码。")
        }
        if isRefresh, let existing = existing, cred.musicID != existing.musicID {
            throw PlatformError.message("QQ 音乐刷新返回的账号与当前登录不一致，已拒绝保存，请重新扫码登录。")
        }
        credentials = cred
        if !isRefresh {
            // 新登录成功：清掉扫码过程的 ptlogin 临时 Cookie，
            // 只保留下面同步的 QQ 音乐会话 Cookie
            clearPtloginCookies()
        }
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
            try storeCredentials(from: data, loginType: cred.loginType,
                                 isRefresh: true)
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
            artworkURL: nil, trackCount: nil,
            isLikedPlaylist: true, isSubscribed: false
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
                    trackCount: JSONHelper.int(JSONHelper.first(item, ["songnum", "song_num", "total"])),
                    isLikedPlaylist: dirID == 201,
                    isSubscribed: false,
                    // tid 缺失 / 无效时不判自建：写操作需要 tid，
                    // 没有正向证据就不开放加歌 / 移除 / 删除入口
                    isOwnPlaylist: dirID != 201 && (Int64(tid) ?? 0) > 0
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
                        trackCount: JSONHelper.int(JSONHelper.first(item, ["songnum", "song_num", "total"])),
                        isLikedPlaylist: false,
                        isSubscribed: true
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
        // resolveKey 新格式 qq:<mid>|<mediaMid>|<songId>，数字 song id
        // 供红心/歌单写操作使用；接口没给数字 id 时退回旧两段格式。
        let songID = JSONHelper.int64(JSONHelper.first(song, ["id", "songid", "songId"]))
        let resolveKey = songID.map { "qq:\(mid)|\(mediaMid)|\($0)" }
            ?? "qq:\(mid)|\(mediaMid)"
        return Track(
            id: "qq-\(mid)",
            title: title,
            artist: artist.isEmpty ? "未知歌手" : artist,
            album: albumName,
            artworkURL: artwork,
            duration: JSONHelper.int(song["interval"]).map { Double($0) },
            source: "qq",
            externalURL: "https://y.qq.com/n/ryqq/songDetail/\(mid)",
            resolveKey: resolveKey
        )
    }

    // MARK: - 写操作（红心 / 歌单增删 / 建删歌单）
    //
    // musicu 网关写模块：PlaylistDetailWrite 加/删歌、
    // PlaylistBaseWrite 建/删歌单。「我喜欢」固定 dirId=201、tid=0。
    // 每个写操作只发一次、不自动重试；失败如实抛错。

    /// 红心 / 取消红心（对 dirId=201 加/删歌）。
    static func setLiked(songID: Int64, liked: Bool) async throws {
        if liked {
            try await addToPlaylist(dirId: 201, tid: 0, songID: songID)
        } else {
            try await removeFromPlaylist(dirId: 201, tid: 0, songID: songID)
        }
    }

    private static func songPairParam(dirId: Int64, tid: Int64, songID: Int64) -> JSONDict {
        let pair: JSONDict = ["songId": songID, "songType": 0]
        return ["dirId": dirId, "tid": tid, "v_songPair": [pair]]
    }

    static func addToPlaylist(dirId: Int64, tid: Int64, songID: Int64) async throws {
        _ = try requireCredentials()
        try await musicuWrite(
            module: "music.musicasset.PlaylistDetailWrite", method: "AddSonglist",
            param: songPairParam(dirId: dirId, tid: tid, songID: songID)
        )
    }

    static func removeFromPlaylist(dirId: Int64, tid: Int64, songID: Int64) async throws {
        _ = try requireCredentials()
        try await musicuWrite(
            module: "music.musicasset.PlaylistDetailWrite", method: "DelSonglist",
            param: songPairParam(dirId: dirId, tid: tid, songID: songID)
        )
    }

    /// 新建歌单。建前先快照现有歌单（读失败就在写之前中止，
    /// 绝不盲建）；写后回读确认，优先按平台返回的 dirId 匹配
    /// 且必须是快照里没有的新歌单，其次认新建出现的同名歌单。
    /// 没有新 id / dirId 匹配就抛「已提交未确认」，不拿旧的
    /// 同名歌单兜底，避免后续加歌加错旧歌单。
    static func createPlaylist(name: String) async throws -> PlatformPlaylistSummary {
        _ = try requireCredentials()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw PlatformError.message("歌单名称不能为空。")
        }
        let existingIDs: Set<String>
        do {
            existingIDs = Set(try await myPlaylists().map { $0.id })
        } catch {
            throw PlatformError.message(
                "创建前没能确认现有歌单，已取消创建（还没有提交）。请刷新歌单列表后重试。")
        }
        let data = try await musicuWrite(
            module: "music.musicasset.PlaylistBaseWrite", method: "AddPlaylist",
            param: ["dirName": trimmed]
        )
        let returnedDirID = JSONHelper.int64(
            JSONHelper.first(data, ["dirId", "dirid", "dir_id"]))
        let playlists: [PlatformPlaylistSummary]
        do {
            playlists = try await myPlaylists()
        } catch {
            throw PlatformError.unconfirmed(
                "歌单创建已提交，但回读确认失败，结果未确认。请刷新歌单列表确认是否已创建，不要重复创建。")
        }
        let candidates = playlists.filter {
            $0.title == trimmed && !$0.isLikedPlaylist && !$0.isSubscribed
                && !existingIDs.contains($0.id)
        }
        // 优先 dirId 精确匹配（且是新建的，旧同名歌单不在候选里）
        if let returnedDirID = returnedDirID,
           let matched = candidates.first(where: { $0.id.hasSuffix("-\(returnedDirID)") }) {
            return matched
        }
        if let created = candidates.first {
            return created
        }
        throw PlatformError.unconfirmed(
            "歌单创建已提交，但结果未确认。请刷新歌单列表确认是否已创建，不要重复创建。")
    }

    static func deletePlaylist(dirId: Int64) async throws {
        _ = try requireCredentials()
        guard dirId != 201 else {
            throw PlatformError.message("「我喜欢」歌单不能删除。")
        }
        guard dirId > 0 else {
            throw PlatformError.message("歌单标识无效，无法删除。")
        }
        try await musicuWrite(
            module: "music.musicasset.PlaylistBaseWrite", method: "DelPlaylist",
            param: ["dirId": dirId]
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
