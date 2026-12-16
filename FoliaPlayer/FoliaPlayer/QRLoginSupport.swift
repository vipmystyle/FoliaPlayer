import Foundation
import SwiftUI
import CoreImage
import UIKit

// MARK: - 扫码登录状态

enum QRLoginState: Equatable {
    case waiting          // 等待扫码
    case scanned          // 已扫码，等待在平台 App 里确认
    case expired          // 二维码过期
    case success          // 登录成功
    case failed(String)   // 失败原因（中文）
}

// MARK: - 平台会话（Cookie 管理）
//
// 每个平台一个独立的 URLSession + Cookie 存储。
// 登录成功后 Cookie 只保存到本机钥匙串（Keychain），不上传任何服务器；
// App 只与平台官方服务器直接通信，没有第三方中转。
// 退出登录即删除钥匙串中的 Cookie。

final class PlatformSession {
    let platform: PlatformKind
    let session: URLSession
    private let cookieStorage: HTTPCookieStorage

    private static var cache: [String: PlatformSession] = [:]
    private static let cacheLock = NSLock()

    static func shared(_ platform: PlatformKind) -> PlatformSession {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let existing = cache[platform.rawValue] { return existing }
        let created = PlatformSession(platform: platform)
        cache[platform.rawValue] = created
        return created
    }

    private init(platform: PlatformKind) {
        self.platform = platform
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = true
        config.httpCookieAcceptPolicy = .always
        config.timeoutIntervalForRequest = 20
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        // 不发送任何设备标识；User-Agent 用平台网页版的通用标识以便接口识别请求类型
        cookieStorage = config.httpCookieStorage ?? HTTPCookieStorage.shared
        session = URLSession(configuration: config)
        restoreCookies()
    }

    private var keychainKey: String { "qrlogin.\(platform.rawValue).cookies" }

    private struct StoredCookie: Codable {
        var name: String
        var value: String
        var domain: String
        var path: String
    }

    /// 持久化白名单：只保存本平台登录真正需要的 Cookie（域名 + 名称），
    /// 其余一律不落盘。尤其 QQ 会话里 ptlogin / graph 的 QQ 账号
    /// Cookie（qrsig、p_skey、skey 等）绝不混存进 QQ 音乐登录态。
    private func shouldPersist(name: String, domain rawDomain: String) -> Bool {
        var domain = rawDomain.lowercased()
        if domain.hasPrefix(".") { domain.removeFirst() }
        func host(_ suffix: String) -> Bool {
            domain == suffix || domain.hasSuffix("." + suffix)
        }
        switch platform {
        case .qq:
            // 只存我们自己同步的 QQ 音乐会话 Cookie
            return host("qq.com") && [
                "uin", "wxuin", "qm_keyst", "qqmusic_key", "euin", "tmeLoginType"
            ].contains(name)
        case .netease:
            return host("163.com") && [
                "MUSIC_U", "__csrf", "MUSIC_A", "NMTID"
            ].contains(name)
        case .bilibili:
            return host("bilibili.com") && [
                "SESSDATA", "bili_jct", "DedeUserID", "DedeUserID__ckMd5",
                "sid", "buvid3", "buvid4", "b_nut"
            ].contains(name)
        case .kugou:
            return host("kugou.com") && ["token", "userid"].contains(name)
        case .migu:
            // 咪咕网页登录 Cookie 名称不固定，只按域名限定
            return host("migu.cn") || host("miguvideo.com")
        case .fivesing:
            // 5sing 只保留 sign 及会话必需 Cookie（名称白名单），
            // 其余 kugou.com 域 Cookie 不落盘；与酷狗平台会话相互
            // 独立（不同缓存键），退出互不影响、不混存
            return host("kugou.com")
                && FiveSingService.isAllowedCookie(name: name)
        default:
            // 其他平台登录态存在各自令牌 / 网页存储里，
            // 本会话 Cookie 不持久化，避免混存无关 Cookie
            return false
        }
    }

    func restoreCookies() {
        guard let json = KeychainStore.load(keychainKey),
              let data = json.data(using: .utf8),
              let stored = try? JSONDecoder().decode([StoredCookie].self, from: data) else { return }
        for item in stored where shouldPersist(name: item.name, domain: item.domain) {
            let properties: [HTTPCookiePropertyKey: Any] = [
                .name: item.name,
                .value: item.value,
                .domain: item.domain,
                .path: item.path
            ]
            if let cookie = HTTPCookie(properties: properties) {
                cookieStorage.setCookie(cookie)
            }
        }
    }

    func saveCookies() {
        let cookies = (cookieStorage.cookies ?? []).filter {
            shouldPersist(name: $0.name, domain: $0.domain)
        }
        let stored = cookies.map {
            StoredCookie(name: $0.name, value: $0.value, domain: $0.domain, path: $0.path)
        }
        if let data = try? JSONEncoder().encode(stored),
           let json = String(data: data, encoding: .utf8) {
            KeychainStore.save(json, for: keychainKey)
        }
    }

    /// 删除指定名称且域名在 suffix 之下的 Cookie（内存中），
    /// 用于扫码失败 / 取消 / 过期时清理临时登录 Cookie，不动钥匙串。
    func deleteCookies(named names: Set<String>, domainSuffix suffix: String) {
        for cookie in cookieStorage.cookies ?? [] where names.contains(cookie.name) {
            var domain = cookie.domain.lowercased()
            if domain.hasPrefix(".") { domain.removeFirst() }
            if domain == suffix || domain.hasSuffix("." + suffix) {
                cookieStorage.deleteCookie(cookie)
            }
        }
    }

    func clearCookies() {
        for cookie in cookieStorage.cookies ?? [] {
            cookieStorage.deleteCookie(cookie)
        }
        KeychainStore.delete(keychainKey)
    }

    func cookieValue(_ name: String) -> String? {
        (cookieStorage.cookies ?? []).first { $0.name == name }?.value
    }

    func setCookie(name: String, value: String, domain: String, path: String = "/") {
        let properties: [HTTPCookiePropertyKey: Any] = [
            .name: name, .value: value, .domain: domain, .path: path
        ]
        if let cookie = HTTPCookie(properties: properties) {
            cookieStorage.setCookie(cookie)
        }
    }

    /// 发起请求并返回数据与响应（不因 4xx 抛错，由调用方判断；网络错误抛中文提示）。
    func request(_ urlRequest: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: urlRequest)
            guard let http = response as? HTTPURLResponse else {
                throw PlatformError.message("平台没有返回有效响应，请重试。")
            }
            return (data, http)
        } catch is CancellationError {
            // 取消如实上抛，不伪装成网络失败（聚合搜索靠此区分）
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as PlatformError {
            throw error
        } catch {
            throw PlatformError.message("网络连接失败，请检查网络后重试。")
        }
    }

    func get(_ url: URL, headers: [String: String] = [:]) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        return try await self.request(request)
    }

    func post(_ url: URL, body: Data, contentType: String,
              headers: [String: String] = [:]) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        return try await self.request(request)
    }
}

// MARK: - 账号状态

enum PlatformAccount {
    private static func nicknameKey(_ platform: PlatformKind) -> String {
        "qrlogin.\(platform.rawValue).nickname"
    }
    private static func loggedInKey(_ platform: PlatformKind) -> String {
        "qrlogin.\(platform.rawValue).loggedIn"
    }

    static func isLoggedIn(_ platform: PlatformKind) -> Bool {
        KeychainStore.load(loggedInKey(platform)) == "1"
    }

    static func nickname(_ platform: PlatformKind) -> String? {
        UserDefaults.standard.string(forKey: nicknameKey(platform))
    }

    static func markLoggedIn(_ platform: PlatformKind, nickname: String?) {
        KeychainStore.save("1", for: loggedInKey(platform))
        if let nickname = nickname, !nickname.isEmpty {
            UserDefaults.standard.set(nickname, forKey: nicknameKey(platform))
        } else {
            // 本次没拿到昵称就留空，清掉上一个账号的旧昵称不冒充
            UserDefaults.standard.removeObject(forKey: nicknameKey(platform))
        }
        PlatformSession.shared(platform).saveCookies()
    }

    static func logout(_ platform: PlatformKind) {
        // 平台红心本地记录随账号走：退出即清该平台记录，
        // 避免换账号后菜单 / 切换判断沿用上一个账号的状态。
        // 「清除全部登录数据」逐个平台走这里，一并覆盖。
        PlatformWriteActions.clearLikedRecord(for: platform)
        KeychainStore.delete(loggedInKey(platform))
        UserDefaults.standard.removeObject(forKey: nicknameKey(platform))
        PlatformSession.shared(platform).clearCookies()
        // 各平台额外保存的令牌一并清除
        for key in CredentialKeys.allKeys(for: platform) {
            KeychainStore.delete(key)
        }
    }

    static func statusText(_ platform: PlatformKind) -> String {
        if isLoggedIn(platform) {
            if let name = nickname(platform) { return "已登录 · \(name)" }
            return "已登录"
        }
        return "未登录"
    }
}

// MARK: - 二维码生成（本地生成，不联网）

enum QRCodeGenerator {
    static func image(content: String, size: CGFloat = 260) -> UIImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(content.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scale = size / output.extent.width
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

// MARK: - 扫码登录页（通用）
//
// 用法：传入 makeQR（获取二维码内容）和 poll（轮询状态），
// 本视图负责展示二维码、状态文案、过期自动刷新、分享二维码图片。
// 平台直接返回二维码图片（如 QQ ptqrshow 的 PNG）时改传 makeQRImage，
// 此时忽略 makeQR 的内容、直接展示图片数据。

struct QRLoginView: View {
    var platform: PlatformKind
    var scanHint: String
    var makeQR: () async throws -> String
    var poll: () async throws -> QRLoginState
    var onSuccess: () -> Void
    var makeQRImage: (() async throws -> Data)? = nil
    /// 实际扫码的 App 名称（底部与状态文案用）。默认用平台名；
    /// QQ 音乐的微信扫码传「微信」、QQ 账号扫码传「手机 QQ」，
    /// 不要把扫码 App 写成 QQ 音乐 App 混淆用户。
    var scanAppName: String? = nil

    private var scanApp: String { scanAppName ?? "\(platform.name) App" }

    @Environment(\.presentationMode) private var presentationMode
    @State private var qrContent: String?
    @State private var qrImageData: Data?
    @State private var state: QRLoginState = .waiting
    @State private var isLoadingQR = true
    @State private var showShare = false
    @State private var pollTask: Task<Void, Never>?

    var body: some View {
        // ScrollView + 码宽按屏宽缩放：小屏/横屏时不裁切、按钮够得着
        GeometryReader { geo in
        ScrollView {
        VStack(spacing: 18) {
            Text("\(platform.name)扫码登录")
                .font(.title3).bold()
            Text(scanHint)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)

            ZStack {
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color.white)
                    .frame(width: min(280, geo.size.width - 48), height: min(280, geo.size.width - 48))
                if let image = displayImage {
                    Image(uiImage: image)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: min(256, geo.size.width - 72), height: min(256, geo.size.width - 72))
                    if state == .expired {
                        Color.black.opacity(0.55)
                            .frame(width: min(280, geo.size.width - 48), height: min(280, geo.size.width - 48))
                            .cornerRadius(16)
                        VStack(spacing: 8) {
                            Text("二维码已过期")
                                .bold().foregroundColor(.white)
                            Button("点击刷新") { restart() }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                } else if isLoadingQR {
                    ProgressView("正在获取二维码…")
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "qrcode")
                            .font(.largeTitle)
                            .foregroundColor(.secondary)
                        Button("重新获取") { restart() }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }

            statusView

            Text("请用另一台设备上的\(scanApp)扫码。\n只有一台手机时：点下方「分享二维码」保存图片，再到\(scanApp)里用「扫一扫 → 相册」识别（视平台是否支持）。")
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)

            if qrContent != nil || qrImageData != nil {
                Button {
                    showShare = true
                } label: {
                    Label("分享二维码图片", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.bordered)
            }

            Text("登录信息只保存在这台设备的钥匙串里，App 只与\(platform.name)官方服务器直接通信，不收集你的任何个人信息。")
                .font(.caption2)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        }
        }
        .onAppear { restart() }
        .onDisappear { pollTask?.cancel() }
        .sheet(isPresented: $showShare) {
            if let image = shareImage {
                ShareSheet(items: [image])
            }
        }
    }

    /// 当前展示的二维码图片：图片数据路径优先，其次本地生成。
    private var displayImage: UIImage? {
        if let data = qrImageData { return UIImage(data: data) }
        if let content = qrContent { return QRCodeGenerator.image(content: content) }
        return nil
    }

    private var shareImage: UIImage? {
        if let data = qrImageData { return UIImage(data: data) }
        if let content = qrContent {
            return QRCodeGenerator.image(content: content, size: 512)
        }
        return nil
    }

    @ViewBuilder
    private var statusView: some View {
        switch state {
        case .waiting:
            Label("等待扫码…", systemImage: "qrcode.viewfinder")
                .foregroundColor(.secondary)
        case .scanned:
            Label("已扫码，请在\(scanApp)里点确认登录", systemImage: "checkmark.circle")
                .foregroundColor(.orange)
        case .expired:
            Label("二维码已过期", systemImage: "clock")
                .foregroundColor(.secondary)
        case .success:
            Label("登录成功！", systemImage: "checkmark.circle.fill")
                .foregroundColor(.green)
        case .failed(let message):
            VStack(spacing: 8) {
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundColor(.orange)
                    .multilineTextAlignment(.center)
                Button("重试") { restart() }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private func restart() {
        pollTask?.cancel()
        isLoadingQR = true
        state = .waiting
        qrContent = nil
        qrImageData = nil
        pollTask = Task {
            do {
                if let makeQRImage = makeQRImage {
                    let data = try await makeQRImage()
                    if Task.isCancelled { return }
                    await MainActor.run {
                        qrImageData = data
                        isLoadingQR = false
                    }
                } else {
                    let content = try await makeQR()
                    if Task.isCancelled { return }
                    await MainActor.run {
                        qrContent = content
                        isLoadingQR = false
                    }
                }
                // 轮询登录状态
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    if Task.isCancelled { return }
                    let newState = try await poll()
                    if Task.isCancelled { return }
                    await MainActor.run { state = newState }
                    switch newState {
                    case .success:
                        await MainActor.run {
                            onSuccess()
                            presentationMode.wrappedValue.dismiss()
                        }
                        return
                    case .expired, .failed(_):
                        return
                    case .waiting, .scanned:
                        continue
                    }
                }
            } catch {
                if Task.isCancelled { return }
                await MainActor.run {
                    isLoadingQR = false
                    state = .failed(error.localizedDescription)
                }
            }
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    var items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

// MARK: - App 图标（应用内展示）

struct AppIconView: View {
    var size: CGFloat = 72

    var body: some View {
        Group {
            if UIImage(named: "AboutIcon") != nil {
                Image("AboutIcon")
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    LinearGradient(
                        colors: [Color(red: 0.15, green: 0.1, blue: 0.45),
                                 Color(red: 0.62, green: 0.11, blue: 0.48)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: "waveform")
                        .font(.system(size: size * 0.45, weight: .bold))
                        .foregroundColor(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipped()
        .cornerRadius(size * 0.22)
        .shadow(color: .black.opacity(0.25), radius: 6, x: 0, y: 3)
    }
}
