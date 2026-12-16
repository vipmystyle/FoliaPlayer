import SwiftUI

// MARK: - 扫码登录平台页（通用）
//
// 小白流程：点平台 → 扫码登录 → 出二维码 → 扫码确认 →
// 自动显示个人歌单与收藏 → 点歌播放。手动导入只作次要兜底。

struct QRPlatformView: View {
    var platform: PlatformKind
    var scanHint: String
    var makeQR: () async throws -> String
    var poll: () async throws -> QRLoginState
    var isLoggedIn: () -> Bool
    var loadPlaylists: () async throws -> [PlatformPlaylistSummary]
    var loadTracks: (PlatformPlaylistSummary) async throws -> [Track]
    var search: ((String) async throws -> [Track])?
    var logout: () -> Void
    @EnvironmentObject var player: PlayerManager
    /// 网易云专属：每日推荐 / 私人 FM 入口（其他平台不显示，
    /// 推荐接口未核实前不做假入口）。
    var showNetEaseDiscover: Bool = false

    @State private var loggedIn = false
    @State private var playlists: [PlatformPlaylistSummary] = []
    @State private var isLoading = false
    @State private var errorText: String?
    @State private var showQR = false
    @State private var searchText = ""
    @State private var searchResults: [Track] = []
    @State private var isSearching = false
    @State private var searchErrorText: String?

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
                            Text("点下面的歌单即可听歌，音质在「设置」里选。")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Button("退出登录", role: .destructive) {
                            // 网易云退出时若 FM 进行中，先停 FM 再退登录
                            if platform == .netease, player.isFMMode {
                                player.stopFM()
                            }
                            logout()
                            loggedIn = false
                            playlists = []
                            searchResults = []
                        }
                        .font(.caption)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("扫码登录后，就能看到你的个人歌单和收藏，点歌直接播放。")
                            .font(.subheadline)
                        Button {
                            showQR = true
                        } label: {
                            Label("扫码登录\(platform.name)", systemImage: "qrcode")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        Text("登录信息只保存在这台设备的钥匙串里，不收集任何个人信息。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            }

            if showNetEaseDiscover {
                Section("发现") {
                    NavigationLink(destination: NetEaseDailyRecommendView()) {
                        Label("每日推荐", systemImage: "calendar")
                    }
                    NavigationLink(destination: NetEaseFMView()) {
                        Label("私人 FM", systemImage: "radio")
                    }
                    Text(loggedIn
                         ? "每日推荐每天更新；私人 FM 按口味一直推歌，队尾自动补歌。"
                         : "扫码登录后即可使用每日推荐与私人 FM。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            if loggedIn {
                if isLoading {
                    Section {
                        HStack {
                            ProgressView()
                            Text("正在加载你的歌单…").foregroundColor(.secondary)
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
                    Section("我的歌单与收藏") {
                        if playlists.isEmpty {
                            Text("还没有歌单，或平台暂时没返回。下拉重试或重新登录。")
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
                        if let searchErrorText = searchErrorText {
                            Text(searchErrorText).font(.caption).foregroundColor(.orange)
                        }
                        ForEach(Array(searchResults.enumerated()), id: \.offset) { offset, track in
                            PlatformTrackRow(track: track, queue: searchResults,
                                             queueIndex: offset)
                        }
                    }
                }
            }

            Section("其他方式（兜底）") {
                NavigationLink(destination: ImportPlaylistView(platform: platform)) {
                    Label("粘贴公开歌单链接导入", systemImage: "link")
                }
                Text("扫码登录不可用时，可把公开歌单链接粘贴进来导入曲目，点歌跨平台匹配播放。")
                    .font(.caption)
                    .foregroundColor(.secondary)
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
        .sheet(isPresented: $showQR) {
            QRLoginView(
                platform: platform,
                scanHint: scanHint,
                makeQR: makeQR,
                poll: poll,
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
        searchErrorText = nil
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
                    searchErrorText = error.localizedDescription
                }
            }
        }
    }
}

// MARK: - 各平台入口

struct NetEaseView: View {
    var body: some View {
        QRPlatformView(
            platform: .netease,
            scanHint: "打开网易云音乐 App，点右上角扫一扫，扫描下方二维码并确认登录。",
            makeQR: { try await NetEaseService.makeQR() },
            poll: { try await NetEaseService.pollQR() },
            isLoggedIn: { NetEaseService.isLoggedIn },
            loadPlaylists: { try await NetEaseService.myPlaylists() },
            loadTracks: { try await NetEaseService.playlistTracks(summaryID: $0.id) },
            search: { try await NetEaseService.search($0) },
            logout: { NetEaseService.logout() },
            showNetEaseDiscover: true
        )
    }
}

struct QQMusicView: View {
    var body: some View {
        QRPlatformView(
            platform: .qq,
            scanHint: "打开微信扫一扫，扫描下方二维码并确认登录，即可获取 QQ 音乐歌单与收藏。注意：微信绑定账号与 QQ 账号未绑定时，歌单和会员不互通。",
            makeQR: { try await QQMusicService.makeWechatQR() },
            poll: { try await QQMusicService.pollWechatQR() },
            isLoggedIn: { QQMusicService.isLoggedIn },
            loadPlaylists: { try await QQMusicService.myPlaylists() },
            loadTracks: { try await QQMusicService.playlistTracks(summaryID: $0.id) },
            search: { try await QQMusicService.search($0) },
            logout: { QQMusicService.logout() }
        )
    }
}

struct KugouView: View {
    var body: some View {
        QRPlatformView(
            platform: .kugou,
            scanHint: "打开酷狗音乐 App，点扫一扫，扫描下方二维码并确认登录。",
            makeQR: { try await KugouService.makeQR() },
            poll: { try await KugouService.pollQR() },
            isLoggedIn: { KugouService.isLoggedIn },
            loadPlaylists: { try await KugouService.myPlaylists() },
            loadTracks: { try await KugouService.playlistTracks(summaryID: $0.id) },
            search: { try await KugouService.search($0) },
            logout: { KugouService.logout() }
        )
    }
}

struct BilibiliView: View {
    var body: some View {
        QRPlatformView(
            platform: .bilibili,
            scanHint: "打开哔哩哔哩 App，点扫一扫，扫描下方二维码并确认登录，即可获取你的收藏夹。",
            makeQR: { try await BilibiliService.makeQR() },
            poll: { try await BilibiliService.pollQR() },
            isLoggedIn: { BilibiliService.isLoggedIn },
            loadPlaylists: { try await BilibiliService.myFavoriteFolders() },
            loadTracks: { try await BilibiliService.favoriteTracks(folderSummaryID: $0.id) },
            search: { try await BilibiliService.search($0) },
            logout: { BilibiliService.logout() }
        )
    }
}
