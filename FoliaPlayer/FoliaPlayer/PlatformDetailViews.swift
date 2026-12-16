import SwiftUI

// MARK: - Navidrome / Subsonic

struct SubsonicView: View {
    @State private var serverURL = SubsonicService.serverURL
    @State private var username = SubsonicService.username
    @State private var password = ""
    @State private var playlists: [PlatformPlaylistSummary] = []
    @State private var isLoading = false
    @State private var statusText: String?
    @State private var errorText: String?

    var body: some View {
        List {
            Section("服务器") {
                TextField("服务器地址，如 https://music.example.com", text: $serverURL)
                    .keyboardType(.URL)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                TextField("用户名", text: $username)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                SecureField(KeychainStore.load(CredentialKeys.subsonicPassword) == nil ? "密码" : "密码（已保存，留空不改）",
                            text: $password)
                Button(isLoading ? "连接中…" : "保存并连接") { connect() }
                    .disabled(isLoading)
                if SubsonicService.isConfigured {
                    Button("断开（删除已保存密码）", role: .destructive) {
                        KeychainStore.delete(CredentialKeys.subsonicPassword)
                        playlists = []
                        statusText = "已断开。"
                    }
                }
                if let statusText = statusText {
                    Text(statusText).font(.caption).foregroundColor(.green)
                }
                if let errorText = errorText {
                    Text(errorText).font(.caption).foregroundColor(.red)
                }
                Text("支持 Navidrome 及其他 Subsonic 兼容服务器。密码只存本机钥匙串，登录用令牌方式（md5 盐值），不发送明文密码。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            if SubsonicService.isConfigured {
                Section("我的收藏") {
                    NavigationLink(destination: AsyncTrackListView(title: "Navidrome 收藏") {
                        try await SubsonicService.starredTracks()
                    }) {
                        Label("收藏歌曲（Starred）", systemImage: "heart")
                    }
                }
                Section("我的歌单") {
                    if playlists.isEmpty {
                        Text(isLoading ? "加载中…" : "点上方「保存并连接」加载歌单。")
                            .foregroundColor(.secondary)
                    } else {
                        PlatformPlaylistListSection(summaries: playlists) { summary in
                            try await SubsonicService.playlistTracks(id: summary.id)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Navidrome / Subsonic")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if SubsonicService.isConfigured && playlists.isEmpty {
                loadPlaylists()
            }
        }
    }

    private func connect() {
        SubsonicService.serverURL = serverURL.trimmingCharacters(in: .whitespaces)
        SubsonicService.username = username.trimmingCharacters(in: .whitespaces)
        if !password.isEmpty {
            KeychainStore.save(password, for: CredentialKeys.subsonicPassword)
            password = ""
        }
        isLoading = true
        errorText = nil
        statusText = nil
        Task {
            do {
                try await SubsonicService.ping()
                let loaded = try await SubsonicService.playlists()
                await MainActor.run {
                    playlists = loaded
                    isLoading = false
                    statusText = "连接成功，已加载 \(loaded.count) 个歌单。"
                }
            } catch {
                await MainActor.run {
                    isLoading = false
                    errorText = error.localizedDescription
                }
            }
        }
    }

    private func loadPlaylists() {
        isLoading = true
        Task {
            do {
                let loaded = try await SubsonicService.playlists()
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
}

// MARK: - Jellyfin

struct JellyfinView: View {
    @State private var serverURL = JellyfinService.serverURL
    @State private var username = JellyfinService.username
    @State private var password = ""
    @State private var playlists: [PlatformPlaylistSummary] = []
    @State private var isLoading = false
    @State private var statusText: String?
    @State private var errorText: String?

    var body: some View {
        List {
            Section("服务器") {
                TextField("服务器地址，如 https://jellyfin.example.com", text: $serverURL)
                    .keyboardType(.URL)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                TextField("用户名", text: $username)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                SecureField(KeychainStore.load(CredentialKeys.jellyfinPassword) == nil ? "密码" : "密码（已保存，留空不改）",
                            text: $password)
                Button(isLoading ? "登录中…" : "保存并登录") { connect() }
                    .disabled(isLoading)
                if JellyfinService.isLoggedIn {
                    Button("退出登录（删除令牌与密码）", role: .destructive) {
                        KeychainStore.delete(CredentialKeys.jellyfinToken)
                        KeychainStore.delete(CredentialKeys.jellyfinPassword)
                        playlists = []
                        statusText = "已退出登录。"
                    }
                }
                if let statusText = statusText {
                    Text(statusText).font(.caption).foregroundColor(.green)
                }
                if let errorText = errorText {
                    Text(errorText).font(.caption).foregroundColor(.red)
                }
                Text("密码与登录令牌只存本机钥匙串。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            if JellyfinService.isConfigured {
                Section("我的收藏") {
                    NavigationLink(destination: AsyncTrackListView(title: "Jellyfin 收藏") {
                        try await JellyfinService.favoriteTracks()
                    }) {
                        Label("收藏歌曲", systemImage: "heart")
                    }
                }
                Section("我的歌单") {
                    if playlists.isEmpty {
                        Text(isLoading ? "加载中…" : "点上方「保存并登录」加载歌单。")
                            .foregroundColor(.secondary)
                    } else {
                        PlatformPlaylistListSection(summaries: playlists) { summary in
                            try await JellyfinService.playlistTracks(id: summary.id)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Jellyfin")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if JellyfinService.isLoggedIn && playlists.isEmpty {
                loadPlaylists()
            }
        }
    }

    private func connect() {
        JellyfinService.serverURL = serverURL.trimmingCharacters(in: .whitespaces)
        JellyfinService.username = username.trimmingCharacters(in: .whitespaces)
        if !password.isEmpty {
            KeychainStore.save(password, for: CredentialKeys.jellyfinPassword)
            password = ""
        }
        KeychainStore.delete(CredentialKeys.jellyfinToken)
        isLoading = true
        errorText = nil
        statusText = nil
        Task {
            do {
                try await JellyfinService.login()
                let loaded = try await JellyfinService.playlists()
                await MainActor.run {
                    playlists = loaded
                    isLoading = false
                    statusText = "登录成功，已加载 \(loaded.count) 个歌单。"
                }
            } catch {
                await MainActor.run {
                    isLoading = false
                    errorText = error.localizedDescription
                }
            }
        }
    }

    private func loadPlaylists() {
        isLoading = true
        Task {
            do {
                let loaded = try await JellyfinService.playlists()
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
}

// MARK: - Spotify

struct SpotifyView: View {
    @State private var clientID = SpotifyService.clientID ?? ""
    @State private var playlists: [PlatformPlaylistSummary] = []
    @State private var isLoading = false
    @State private var statusText: String?
    @State private var errorText: String?

    var body: some View {
        List {
            Section("授权登录") {
                Text("Spotify 没有扫码登录给第三方 App，用官方网页授权登录。首次需要先在高级设置里填一次你自己的 Client ID（免费，Spotify 官方要求）。")
                    .font(.caption)
                    .foregroundColor(.secondary)
                DisclosureGroup("高级设置（Client ID）") {
                TextField("你的 Spotify Client ID", text: $clientID)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                Text("在 developer.spotify.com 建一个应用，把 Redirect URI 设为 foliaplayer://spotify-callback，再把 Client ID 填到这里。Client ID 与登录令牌只存本机钥匙串。")
                    .font(.caption)
                    .foregroundColor(.secondary)
                }
                if SpotifyService.isLoggedIn {
                    Button("退出 Spotify 登录", role: .destructive) {
                        SpotifyService.logout()
                        playlists = []
                        statusText = "已退出登录。"
                    }
                } else {
                    Button(isLoading ? "登录中…" : "授权登录 Spotify") { login() }
                        .disabled(isLoading)
                }
                if let statusText = statusText {
                    Text(statusText).font(.caption).foregroundColor(.green)
                }
                if let errorText = errorText {
                    Text(errorText).font(.caption).foregroundColor(.red)
                }
                Text("说明：Spotify 官方 API 只提供歌单 / 收藏列表和部分歌曲 30 秒试听。没有试听的歌点播时会自动跨平台匹配，或点右侧图标跳回 Spotify 播放完整版。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            if SpotifyService.isLoggedIn {
                Section("我的收藏") {
                    NavigationLink(destination: AsyncTrackListView(title: "Spotify 收藏歌曲") {
                        try await SpotifyService.savedTracks()
                    }) {
                        Label("收藏歌曲（Liked Songs）", systemImage: "heart")
                    }
                }
                Section("我的歌单") {
                    if playlists.isEmpty {
                        Text(isLoading ? "加载中…" : "登录后自动加载歌单。")
                            .foregroundColor(.secondary)
                    } else {
                        PlatformPlaylistListSection(summaries: playlists) { summary in
                            try await SpotifyService.playlistTracks(id: summary.id)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Spotify")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if SpotifyService.isLoggedIn && playlists.isEmpty {
                loadPlaylists()
            }
        }
    }

    private func login() {
        SpotifyService.clientID = clientID.trimmingCharacters(in: .whitespaces)
        isLoading = true
        errorText = nil
        statusText = nil
        Task {
            do {
                try await SpotifyService.login()
                let loaded = try await SpotifyService.playlists()
                await MainActor.run {
                    playlists = loaded
                    isLoading = false
                    statusText = "登录成功，已加载 \(loaded.count) 个歌单。"
                }
            } catch {
                await MainActor.run {
                    isLoading = false
                    errorText = error.localizedDescription
                }
            }
        }
    }

    private func loadPlaylists() {
        isLoading = true
        Task {
            do {
                let loaded = try await SpotifyService.playlists()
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
}

// MARK: - YouTube / YouTube Music

struct YouTubeView: View {
    @EnvironmentObject var importedStore: ImportedPlaylistStore
    @State private var apiKey = YouTubeService.apiKey ?? ""
    @State private var oauthToken = YouTubeService.oauthToken ?? ""
    @State private var playlistLink = ""
    @State private var myPlaylists: [PlatformPlaylistSummary] = []
    @State private var isLoading = false
    @State private var statusText: String?
    @State private var errorText: String?

    var body: some View {
        List {
            Section("授权登录") {
                Text("YouTube Music 没有扫码登录给第三方 App，也没有官方 API。读你的播放列表需要在高级设置里填一次你自己的 Google 凭证（免费，Google 官方要求）；只想导入公开歌单也需要 API Key。")
                    .font(.caption)
                    .foregroundColor(.secondary)
                DisclosureGroup("高级设置（API Key / 令牌）") {
                SecureField("YouTube Data API Key", text: $apiKey)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                SecureField("OAuth 令牌（可选，读我的播放列表）", text: $oauthToken)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                Button("保存凭证") {
                    YouTubeService.apiKey = apiKey.trimmingCharacters(in: .whitespaces)
                    YouTubeService.oauthToken = oauthToken.trimmingCharacters(in: .whitespaces)
                    statusText = "凭证已保存到本机钥匙串。"
                    errorText = nil
                }
                Text("在 Google Cloud 控制台启用 YouTube Data API v3 后创建 API Key；读「我的播放列表」还需要 OAuth 令牌。凭证只存本机钥匙串。")
                    .font(.caption)
                    .foregroundColor(.secondary)
                }
                if let statusText = statusText {
                    Text(statusText).font(.caption).foregroundColor(.green)
                }
                if let errorText = errorText {
                    Text(errorText).font(.caption).foregroundColor(.red)
                }
            }
            Section("公开歌单导入") {
                TextField("粘贴 YouTube / YouTube Music 歌单链接", text: $playlistLink)
                    .keyboardType(.URL)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                Button(isLoading ? "导入中…" : "导入这个歌单") { importPublicPlaylist() }
                    .disabled(isLoading)
                Text("导入后在「平台 → 已导入歌单」里查看；点歌自动跨平台匹配播放，或点右侧图标跳回 YouTube Music。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Section("我的播放列表（需 OAuth 令牌）") {
                Button(isLoading ? "加载中…" : "加载我的播放列表") { loadMyPlaylists() }
                    .disabled(isLoading)
                if !myPlaylists.isEmpty {
                    PlatformPlaylistListSection(summaries: myPlaylists) { summary in
                        try await YouTubeService.playlistTracks(id: summary.id)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("YouTube Music")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func importPublicPlaylist() {
        YouTubeService.apiKey = apiKey.trimmingCharacters(in: .whitespaces)
        YouTubeService.oauthToken = oauthToken.trimmingCharacters(in: .whitespaces)
        guard let playlistID = YouTubeService.extractPlaylistID(from: playlistLink) else {
            errorText = "没能从链接里识别出播放列表 ID（需要带 list= 的链接）。"
            return
        }
        isLoading = true
        errorText = nil
        statusText = nil
        Task {
            do {
                let summary = try await YouTubeService.playlistSummary(id: playlistID)
                let tracks = try await YouTubeService.playlistTracks(id: playlistID)
                await MainActor.run {
                    importedStore.add(ImportedPlaylist(
                        id: "youtube-playlist-\(playlistID)",
                        platform: PlatformKind.youtubeMusic.rawValue,
                        title: summary.title,
                        sourceDescription: "YouTube 公开播放列表 \(playlistID)",
                        tracks: tracks,
                        importedAt: Date()
                    ))
                    isLoading = false
                    statusText = "导入成功：\(summary.title)，共 \(tracks.count) 首。去「平台 → 已导入歌单」查看。"
                }
            } catch {
                await MainActor.run {
                    isLoading = false
                    errorText = error.localizedDescription
                }
            }
        }
    }

    private func loadMyPlaylists() {
        YouTubeService.apiKey = apiKey.trimmingCharacters(in: .whitespaces)
        YouTubeService.oauthToken = oauthToken.trimmingCharacters(in: .whitespaces)
        isLoading = true
        errorText = nil
        Task {
            do {
                let loaded = try await YouTubeService.myPlaylists()
                await MainActor.run {
                    myPlaylists = loaded
                    isLoading = false
                    statusText = "已加载 \(loaded.count) 个播放列表。"
                }
            } catch {
                await MainActor.run {
                    isLoading = false
                    errorText = error.localizedDescription
                }
            }
        }
    }
}

// MARK: - Deezer 搜索

struct DeezerSearchView: View {
    @State private var query = ""
    @State private var results: [Track] = []
    @State private var isLoading = false
    @State private var errorText: String?

    var body: some View {
        List {
            Section {
                HStack {
                    TextField("搜索歌曲 / 歌手", text: $query)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                        .onSubmit { search() }
                    Button("搜索") { search() }
                        .disabled(isLoading || query.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Text("Deezer 公开搜索，30 秒试听，无需账号。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            if isLoading {
                Section { ProgressView("搜索中…") }
            } else if let errorText = errorText {
                Section { Text(errorText).foregroundColor(.red) }
            } else if !results.isEmpty {
                Section("结果") {
                    ForEach(Array(results.enumerated()), id: \.offset) { offset, track in
                        PlatformTrackRow(track: track, queue: results, queueIndex: offset)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Deezer")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func search() {
        let term = query.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else { return }
        LibraryStore.shared.addSearchHistory(term)
        isLoading = true
        errorText = nil
        Task {
            do {
                let found = try await DeezerService.search(term)
                await MainActor.run {
                    results = found
                    isLoading = false
                    if found.isEmpty { errorText = "没有找到相关歌曲，换个关键词试试。" }
                }
            } catch {
                await MainActor.run {
                    isLoading = false
                    errorText = "搜索失败：\(error.localizedDescription)"
                }
            }
        }
    }
}

// MARK: - 公开歌单 / 手动导入

struct ImportPlaylistView: View {
    var platform: PlatformKind
    @EnvironmentObject var importedStore: ImportedPlaylistStore
    @Environment(\.presentationMode) private var presentationMode

    @State private var link = ""
    @State private var manualTitle = ""
    @State private var manualText = ""
    @State private var isLoading = false
    @State private var statusText: String?
    @State private var errorText: String?

    var body: some View {
        List {
            if platform.supportsLinkImport {
                Section("粘贴公开歌单链接") {
                    TextField(linkPlaceholder, text: $link)
                        .keyboardType(.URL)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    Button(isLoading ? "导入中…" : "导入歌单") { importFromLink() }
                        .disabled(isLoading || link.trimmingCharacters(in: .whitespaces).isEmpty)
                    Text("只读公开歌单的曲目列表，不登录你的账号、不保存 Cookie。你的个人收藏歌单需先在原平台设为公开并分享链接；播放时自动跨平台匹配（Apple 试听 / Audius 全曲）。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            } else {
                Section {
                    Text("\(platform.name) 没有可用的公开歌单接口，请用下方手动粘贴曲目列表导入。")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            }
            Section("手动粘贴曲目列表（兜底）") {
                TextField("歌单名称（可选）", text: $manualTitle)
                TextEditor(text: $manualText)
                    .frame(minHeight: 140)
                Text("每行一首，格式「歌名 - 歌手」，也可以只有歌名。")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Button("导入手动列表") { importManual() }
                    .disabled(manualText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let statusText = statusText {
                Section {
                    Text(statusText).foregroundColor(.green)
                    Button("完成，返回平台页") {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
            if let errorText = errorText {
                Section {
                    Text(errorText).foregroundColor(.red)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("导入\(platform.name)歌单")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var linkPlaceholder: String {
        switch platform {
        case .netease: return "网易云歌单分享链接或 ID"
        case .qq: return "QQ 音乐歌单分享链接或 ID"
        case .kugou: return "酷狗歌单分享链接或 ID"
        case .migu: return "咪咕歌单分享链接或 ID"
        case .bilibili: return "Bilibili 公开收藏夹链接或 ID"
        default: return "歌单链接或 ID"
        }
    }

    private func importFromLink() {
        isLoading = true
        errorText = nil
        statusText = nil
        Task {
            do {
                let playlist = try await PlaylistImportService.importPlaylist(
                    platform: platform, linkOrID: link)
                await MainActor.run {
                    importedStore.add(playlist)
                    isLoading = false
                    statusText = "导入成功：\(playlist.title)，共 \(playlist.tracks.count) 首。已保存到「平台 → 已导入歌单」。"
                }
            } catch {
                await MainActor.run {
                    isLoading = false
                    errorText = error.localizedDescription
                }
            }
        }
    }

    private func importManual() {
        errorText = nil
        guard let playlist = PlaylistImportService.manualPlaylist(
            platform: platform, title: manualTitle, text: manualText) else {
            errorText = "没有识别到曲目，请按每行「歌名 - 歌手」粘贴。"
            return
        }
        importedStore.add(playlist)
        statusText = "导入成功：\(playlist.title)，共 \(playlist.tracks.count) 首。已保存到「平台 → 已导入歌单」。"
    }
}

// MARK: - QQ 音乐登录方式选择（QQ 扫码 / 微信扫码）
//
// QQ 平台页的扫码入口接这个视图即可：默认微信扫码（更可靠），
// 可切 QQ 账号扫码。注意微信绑定账号与 QQ 账号未绑定时歌单/会员不互通；
// QQ 扫码最后一步协议未核实前会明确报错并引导回微信扫码（见 QQMusicService）。

struct QQLoginChoiceView: View {
    var onSuccess: () -> Void

    private enum Method: String, CaseIterable {
        case wechat = "微信扫码"
        case qq = "QQ扫码"
    }

    @State private var method: Method = .wechat

    var body: some View {
        VStack(spacing: 12) {
            Picker("登录方式", selection: $method) {
                ForEach(Method.allCases, id: \.self) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 24)
            .padding(.top, 16)

            // 切换方式时用 id 重建扫码视图，重新取二维码并轮询
            Group {
                if method == .wechat {
                    QRLoginView(
                        platform: .qq,
                        scanHint: "打开微信扫一扫，扫描下方二维码并确认登录，即可获取 QQ 音乐歌单与收藏。注意：微信绑定账号与 QQ 账号未绑定时，歌单和会员不互通。",
                        makeQR: { try await QQMusicService.makeWechatQR() },
                        poll: { try await QQMusicService.pollWechatQR() },
                        onSuccess: onSuccess,
                        scanAppName: "微信"
                    )
                } else {
                    QRLoginView(
                        platform: .qq,
                        scanHint: "实验性方式（未核实）：打开手机 QQ 扫一扫，扫描下方二维码并确认。QQ 账号扫码最后一步协议尚未核实，可能无法完成登录，失败时请改用微信扫码。",
                        makeQR: { throw PlatformError.message("QQ 扫码使用图片二维码。") },
                        poll: { try await QQMusicService.pollQQQR() },
                        onSuccess: onSuccess,
                        makeQRImage: { try await QQMusicService.makeQQQRImage() },
                        scanAppName: "手机 QQ"
                    )
                }
            }
            .id(method)
        }
        // 切换方式 / 关闭页面都清理 QQ ptlogin 临时状态。
        // 放在选择页层而不是扫码子视图的 onDisappear：
        // 子视图消失与新子视图出现的先后不保证，
        // 在子视图里清可能误杀刚生成的新二维码。
        .onChange(of: method) { _ in
            QQMusicService.cancelQQLogin()
        }
        .onDisappear {
            QQMusicService.cancelQQLogin()
        }
    }
}
