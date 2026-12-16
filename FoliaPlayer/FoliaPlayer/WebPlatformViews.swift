import Foundation
import SwiftUI
import WebKit

// MARK: - 一键官方网页登录（无第三方扫码的平台）
//
// YouTube Music / Apple Music / SoundCloud / 咪咕 没有面向第三方的扫码授权
// （参考 folia-major：其 YouTube Music 也是网页登录读取 Cookie）。
// 这里打开平台官方登录页，用户在官方页面输入账号密码/验证码，
// App 只读取登录成功后的会话 Cookie 存入本机钥匙串，不经手密码、
// 不收集个人信息。登录页用隔离的数据存储，退出时一并清除。

struct WebLoginView: View {
    var platform: PlatformKind
    var loginURLString: String
    var hint: String
    /// 拿到 Cookie 后尝试完成登录，返回是否成功。
    var handleCookies: ([HTTPCookie]) async -> Bool
    /// 可选：在页面里执行 JS 提取额外令牌（如 Apple Music developer token）。
    var extractScript: String?
    var onExtracted: ((String) -> Void)?
    var onSuccess: () -> Void

    @Environment(\.presentationMode) private var presentationMode
    @State private var statusText = "请在官方页面完成登录，登录成功后会自动返回。"
    @State private var isChecking = false
    @State private var finished = false

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                Text(hint)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                WebLoginWebView(
                    urlString: loginURLString,
                    extractScript: extractScript,
                    onExtracted: onExtracted,
                    onCookies: { cookies in
                        check(cookies)
                    }
                )
                HStack(spacing: 8) {
                    if isChecking {
                        ProgressView()
                    }
                    Text(statusText)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(10)
            }
            .navigationTitle("\(platform.name)登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { presentationMode.wrappedValue.dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func check(_ cookies: [HTTPCookie]) {
        if finished || isChecking { return }
        isChecking = true
        Task {
            let ok = await handleCookies(cookies)
            await MainActor.run {
                isChecking = false
                if ok {
                    finished = true
                    statusText = "登录成功！"
                    onSuccess()
                    presentationMode.wrappedValue.dismiss()
                }
            }
        }
    }
}

struct WebLoginWebView: UIViewRepresentable {
    var urlString: String
    var extractScript: String?
    var onExtracted: ((String) -> Void)?
    var onCookies: ([HTTPCookie]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onCookies: onCookies, extractScript: extractScript, onExtracted: onExtracted)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // 隔离数据存储：登录 Cookie 不与 Safari 混用，退出登录时可整体清除
        config.websiteDataStore = WKWebsiteDataStore.nonPersistent()
        config.allowsInlineMediaPlayback = true
        let webView = WKWebView(frame: .zero, configuration: config)
        // 桌面 UA：部分平台网页登录对移动/内嵌 UA 有限制
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Safari/605.1.15"
        webView.navigationDelegate = context.coordinator
        if let url = URL(string: urlString) {
            webView.load(URLRequest(url: url))
        }
        context.coordinator.startPolling(webView: webView)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.stopPolling()
        webView.stopLoading()
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var onCookies: ([HTTPCookie]) -> Void
        var extractScript: String?
        var onExtracted: ((String) -> Void)?
        private var timer: Timer?
        private weak var webView: WKWebView?

        init(onCookies: @escaping ([HTTPCookie]) -> Void,
             extractScript: String?,
             onExtracted: ((String) -> Void)?) {
            self.onCookies = onCookies
            self.extractScript = extractScript
            self.onExtracted = onExtracted
        }

        func startPolling(webView: WKWebView) {
            self.webView = webView
            let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
                self?.poll()
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }

        func stopPolling() {
            timer?.invalidate()
            timer = nil
        }

        private func poll() {
            guard let webView = webView else { return }
            if let script = extractScript, let onExtracted = onExtracted {
                webView.evaluateJavaScript(script) { result, _ in
                    if let text = result as? String, !text.isEmpty {
                        onExtracted(text)
                    }
                }
            }
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self = self, !cookies.isEmpty else { return }
                self.onCookies(cookies)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            poll()
        }
    }
}

// MARK: - 账号平台页（通用：一键登录 + 全部歌单）

struct AccountPlatformView: View {
    var platform: PlatformKind
    var loginHint: String
    var loginURLString: String
    var handleCookies: ([HTTPCookie]) async -> Bool
    var extractScript: String? = nil
    var onExtracted: ((String) -> Void)? = nil
    var isLoggedIn: () -> Bool
    var loadPlaylists: () async throws -> [PlatformPlaylistSummary]
    var loadTracks: (PlatformPlaylistSummary) async throws -> [Track]
    var search: ((String) async throws -> [Track])? = nil
    var logout: () -> Void
    var extraNote: String? = nil

    @State private var loggedIn = false
    @State private var playlists: [PlatformPlaylistSummary] = []
    @State private var isLoading = false
    @State private var errorText: String?
    @State private var showLogin = false
    @State private var searchText = ""
    @State private var searchResults: [Track] = []
    @State private var isSearching = false

    var body: some View {
        List {
            Section {
                if loggedIn {
                    HStack {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(PlatformAccount.statusText(platform))
                                .font(.subheadline).bold()
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Text("点下面的歌单即可听歌，音质在「设置」里选。")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Button("退出登录", role: .destructive) {
                            logout()
                            loggedIn = false
                            playlists = []
                            searchResults = []
                        }
                        .font(.caption)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(loginHint)
                            .font(.subheadline)
                        Button {
                            showLogin = true
                        } label: {
                            Label("登录\(platform.name)", systemImage: "person.crop.circle.badge.checkmark")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        Text("在平台官方页面登录，密码不经过本 App；登录信息只存本机钥匙串，不收集个人信息。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            }

            if loggedIn {
                if isLoading {
                    Section {
                        HStack {
                            ProgressView()
                            Text("正在加载你的全部歌单…").foregroundColor(.secondary)
                        }
                    }
                } else if let errorText = errorText {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(errorText)
                                .foregroundColor(.orange)
                                .font(.subheadline)
                            Button("重试") { reload() }
                                .buttonStyle(.bordered)
                        }
                    }
                } else {
                    Section("我的全部歌单与收藏") {
                        if playlists.isEmpty {
                            Text("还没有歌单，或平台暂时没返回。点重试或重新登录。")
                                .foregroundColor(.secondary)
                                .font(.subheadline)
                        } else {
                            PlatformPlaylistListSection(summaries: playlists, loadTracks: loadTracks)
                        }
                    }
                }

                if search != nil {
                    Section("搜索\(platform.name)") {
                        HStack {
                            TextField("歌名 / 歌手", text: $searchText)
                                .textFieldStyle(.roundedBorder)
                                .autocapitalization(.none)
                            Button("搜索") { performSearch() }
                                .buttonStyle(.borderedProminent)
                                .disabled(searchText.trimmingCharacters(in: .whitespaces).isEmpty || isSearching)
                        }
                        if isSearching {
                            HStack {
                                ProgressView()
                                Text("搜索中…").foregroundColor(.secondary)
                            }
                        }
                        ForEach(Array(searchResults.enumerated()), id: \.offset) { offset, track in
                            PlatformTrackRow(track: track, queue: searchResults,
                                             queueIndex: offset)
                        }
                    }
                }
            }

            if let extraNote = extraNote {
                Section {
                    Text(extraNote)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            Section("其他方式（兜底）") {
                NavigationLink(destination: ImportPlaylistView(platform: platform)) {
                    Label("粘贴歌单链接 / 曲目列表导入", systemImage: "link")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(platform.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            loggedIn = isLoggedIn()
            if loggedIn && playlists.isEmpty && !isLoading {
                reload()
            }
        }
        .sheet(isPresented: $showLogin) {
            WebLoginView(
                platform: platform,
                loginURLString: loginURLString,
                hint: loginHint,
                handleCookies: handleCookies,
                extractScript: extractScript,
                onExtracted: onExtracted,
                onSuccess: {
                    loggedIn = true
                    reload()
                }
            )
        }
    }

    private func reload() {
        isLoading = true
        errorText = nil
        Task {
            do {
                let loaded = try await loadPlaylists()
                await MainActor.run {
                    playlists = loaded
                    isLoading = false
                }
            } catch {
                await MainActor.run {
                    isLoading = false
                    errorText = error.localizedDescription
                }
            }
        }
    }

    private func performSearch() {
        guard let search = search else { return }
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return }
        LibraryStore.shared.addSearchHistory(query)
        isSearching = true
        Task {
            do {
                let results = try await search(query)
                await MainActor.run {
                    searchResults = results
                    isSearching = false
                }
            } catch {
                await MainActor.run {
                    isSearching = false
                    errorText = error.localizedDescription
                }
            }
        }
    }
}

// MARK: - 各平台入口

struct TidalView: View {
    var body: some View {
        QRPlatformView(
            platform: .tidal,
            scanHint: "用手机相机扫码，或打开 link.tidal.com 输入验证码，登录 TIDAL 并确认授权。",
            makeQR: { try await TidalService.makeQR() },
            poll: { try await TidalService.pollQR() },
            isLoggedIn: { TidalService.isLoggedIn },
            loadPlaylists: { try await TidalService.myPlaylists() },
            loadTracks: { try await TidalService.playlistTracks(summaryID: $0.id) },
            search: { try await TidalService.search($0) },
            logout: { TidalService.logout() }
        )
    }
}

struct SoundCloudView: View {
    var body: some View {
        AccountPlatformView(
            platform: .soundcloud,
            loginHint: "SoundCloud 没有扫码登录。点下面按钮在官方页面登录一次，就能看到你的全部歌单和喜欢。",
            loginURLString: SoundCloudService.loginURLString,
            handleCookies: { await SoundCloudService.handleLoginCookies($0) },
            isLoggedIn: { SoundCloudService.isLoggedIn },
            loadPlaylists: { try await SoundCloudService.myPlaylists() },
            loadTracks: { try await SoundCloudService.playlistTracks(summaryID: $0.id) },
            search: { try await SoundCloudService.search($0) },
            logout: { SoundCloudService.logout() }
        )
    }
}

struct YouTubeMusicView: View {
    var body: some View {
        AccountPlatformView(
            platform: .youtubeMusic,
            loginHint: "YouTube Music 没有给第三方 App 的扫码授权（参考的 Folia 也是网页登录）。点下面按钮在 Google 官方页面登录一次，就能看到你的全部歌单和喜欢的歌曲。",
            loginURLString: YouTubeMusicService.loginURLString,
            handleCookies: { await YouTubeMusicService.handleLoginCookies($0) },
            isLoggedIn: { YouTubeMusicService.isLoggedIn },
            loadPlaylists: { try await YouTubeMusicService.myPlaylists() },
            loadTracks: { try await YouTubeMusicService.playlistTracks(summaryID: $0.id) },
            search: { try await YouTubeMusicService.search($0) },
            logout: { YouTubeMusicService.logout() },
            extraNote: "说明：退出登录只删除本机保存的登录信息，Google 账号侧的会话仍有效，可在 Google 账号「您的设备」里退出。播放按账号权益取流，取不到时自动跨平台匹配。"
        )
    }
}

struct AppleMusicView: View {
    var body: some View {
        AccountPlatformView(
            platform: .appleMusic,
            loginHint: "Apple Music 没有扫码登录。点下面按钮在 Apple 官方页面登录一次，就能看到你的全部个人歌单。歌曲播放走跨平台匹配（Apple 试听 / Audius 全曲），因为 Apple 全曲受 FairPlay 保护、第三方 App 无法直接播放。",
            loginURLString: AppleMusicWebService.loginURLString,
            handleCookies: { await AppleMusicWebService.handleLoginCookies($0) },
            extractScript: "(function(){try{var mk=window.MusicKit&&MusicKit.getInstance();return mk&&mk.developerToken?mk.developerToken:'';}catch(e){return '';}})()",
            onExtracted: { AppleMusicWebService.setDeveloperToken($0) },
            isLoggedIn: { AppleMusicWebService.isLoggedIn },
            loadPlaylists: { try await AppleMusicWebService.myPlaylists() },
            loadTracks: { try await AppleMusicWebService.playlistTracks(summaryID: $0.id) },
            search: nil,
            logout: { AppleMusicWebService.logout() }
        )
    }
}

struct MiguView: View {
    var body: some View {
        AccountPlatformView(
            platform: .migu,
            loginHint: "点下面按钮在咪咕官方页面登录一次，就能尝试获取你的个人歌单与收藏，按账号权益播放。",
            loginURLString: MiguService.loginURLString,
            handleCookies: { await MiguService.handleLoginCookies($0) },
            isLoggedIn: { MiguService.isLoggedIn },
            loadPlaylists: { try await MiguService.myPlaylists() },
            loadTracks: { try await MiguService.playlistTracks(summaryID: $0.id) },
            search: { try await MiguService.search($0) },
            logout: { MiguService.logout() },
            extraNote: "咪咕个人歌单接口未公开，若加载失败可用下方链接导入兜底。"
        )
    }
}

// MARK: - 飞牛音乐（NAS 表单登录）

struct FnMusicView: View {
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var loggedIn = false
    @State private var playlists: [PlatformPlaylistSummary] = []
    @State private var isWorking = false
    @State private var errorText: String?

    var body: some View {
        List {
            if loggedIn {
                Section {
                    HStack {
                        Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
                        Text("已连接飞牛音乐").font(.subheadline).bold()
                        Spacer()
                        Button("退出登录", role: .destructive) {
                            Task {
                                await FnMusicService.logout()
                                await MainActor.run {
                                    loggedIn = false
                                    playlists = []
                                }
                            }
                        }
                        .font(.caption)
                    }
                }
                if isWorking {
                    Section {
                        HStack {
                            ProgressView()
                            Text("正在加载你的全部歌单…").foregroundColor(.secondary)
                        }
                    }
                } else if let errorText = errorText {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(errorText).foregroundColor(.orange).font(.subheadline)
                            Button("重试") { reload() }.buttonStyle(.bordered)
                        }
                    }
                } else {
                    Section("我的全部歌单与红心") {
                        if playlists.isEmpty {
                            Text("还没有歌单。").foregroundColor(.secondary)
                        } else {
                            PlatformPlaylistListSection(summaries: playlists) { summary in
                                try await FnMusicService.playlistTracks(summaryID: summary.id)
                            }
                        }
                    }
                }
            } else {
                Section("连接你的飞牛 NAS") {
                    TextField("FN ID 或 NAS 地址（如 abc123 或 192.168.1.10:5666）", text: $address)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    TextField("账号", text: $username)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    SecureField("密码（只用于登录，不保存）", text: $password)
                    Button {
                        login()
                    } label: {
                        if isWorking {
                            ProgressView()
                        } else {
                            Label("登录", systemImage: "externaldrive.badge.checkmark")
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(address.isEmpty || username.isEmpty || password.isEmpty || isWorking)
                    if let errorText = errorText {
                        Text(errorText).foregroundColor(.orange).font(.subheadline)
                    }
                    Text("只填 FN ID 即可远程连接；局域网可填 NAS 的 IP。密码不保存，只保存登录令牌到本机钥匙串。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("飞牛音乐")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            loggedIn = FnMusicService.isLoggedIn
            if address.isEmpty { address = FnMusicService.baseURL ?? "" }
            if username.isEmpty { username = FnMusicService.username ?? "" }
            if loggedIn && playlists.isEmpty && !isWorking { reload() }
        }
    }

    private func login() {
        isWorking = true
        errorText = nil
        Task {
            do {
                try await FnMusicService.login(address: address, username: username, password: password)
                await MainActor.run {
                    password = ""
                    loggedIn = true
                    isWorking = false
                }
                reload()
            } catch {
                await MainActor.run {
                    isWorking = false
                    errorText = error.localizedDescription
                }
            }
        }
    }

    private func reload() {
        isWorking = true
        errorText = nil
        Task {
            do {
                let loaded = try await FnMusicService.myPlaylists()
                await MainActor.run {
                    playlists = loaded
                    isWorking = false
                }
            } catch {
                await MainActor.run {
                    isWorking = false
                    errorText = error.localizedDescription
                }
            }
        }
    }
}

// MARK: - 暂无可靠登录协议的平台（诚实说明 + 导入兜底）

struct UnavailablePlatformView: View {
    var platform: PlatformKind
    var reason: String

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Label("暂不支持扫码登录", systemImage: "exclamationmark.triangle")
                        .font(.headline)
                        .foregroundColor(.orange)
                    Text(reason)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    Text("我们不会做假登录。协议条件成熟后会第一时间补上真扫码。")
                        .font(.subheadline)
                }
                .padding(.vertical, 4)
            }
            Section("现在可以这样听") {
                NavigationLink(destination: ImportPlaylistView(platform: platform)) {
                    Label("粘贴曲目列表导入", systemImage: "link")
                }
                Text("把歌单里的歌曲粘贴进来导入，点歌自动跨平台匹配播放（优先全曲）。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(platform.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
