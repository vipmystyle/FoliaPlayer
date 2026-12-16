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
    /// QQ 音乐专属：扫码 sheet 用 QQLoginChoiceView（微信扫码 /
    /// QQ 账号扫码二选一，默认微信）；其他平台仍用通用 QRLoginView。
    /// QQ 账号扫码最后一步协议未核实，失败时组件内会引导改用微信。
    var useQQLoginChoice: Bool = false

    @State private var loggedIn = false
    @State private var playlists: [PlatformPlaylistSummary] = []
    @State private var isLoading = false
    @State private var errorText: String?
    @State private var showQR = false
    @State private var searchText = ""
    @State private var searchResults: [Track] = []
    @State private var isSearching = false
    @State private var searchErrorText: String?
    /// 歌单为空时新建歌单入口的状态（网易 / QQ 已登录时显示；
    /// 非空时入口在 PlatformPlaylistListSection 内）。
    @State private var showCreatePlaylist = false
    @State private var writeNotice: WriteNotice?

    /// 本页平台对应的可写平台（仅网易 / QQ），供空歌单状态新建歌单。
    /// PlatformPlaylistListSection 的写入口由歌单摘要推导，歌单为空时
    /// 推导不出平台，故空状态需在这里按页面平台直接给入口。
    private var writePlatform: PlatformWriteActions.WritePlatform? {
        switch platform {
        case .netease: return .netease
        case .qq: return .qq
        default: return nil
        }
    }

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
                        if useQQLoginChoice {
                            Text("可选择微信扫码（推荐）或 QQ 账号扫码。QQ 账号扫码的最后一步协议尚未核实，可能无法完成登录，失败时请改用微信扫码。注意：微信绑定账号与 QQ 账号未绑定时，歌单和会员不互通。")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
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
                            Text("还没有歌单，或平台暂时没返回。可以新建一个歌单，或下拉重试、重新登录。")
                                .foregroundColor(.secondary)
                                .font(.subheadline)
                            if let writePlatform = writePlatform {
                                // sheet 挂在这一行上（与 PlatformPlaylistListSection
                                // 的新建入口同款）；创建成功后延迟更新列表，
                                // 等 sheet 收起再切换到非空状态，避免提示被吞。
                                Button {
                                    showCreatePlaylist = true
                                } label: {
                                    Label("新建歌单（同步到\(writePlatform.name)）",
                                          systemImage: "plus.circle")
                                }
                                .sheet(isPresented: $showCreatePlaylist) {
                                    CreatePlaylistSheet(platform: writePlatform) { created in
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                                            if !playlists.contains(where: { $0.id == created.id }) {
                                                playlists.insert(created, at: 0)
                                            }
                                            writeNotice = WriteNotice(
                                                title: "歌单已创建",
                                                message: "「\(created.title)」已在\(writePlatform.name)账号里建好。长按歌曲选「添加到歌单」即可往里面加歌。"
                                            )
                                        }
                                    }
                                }
                            }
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
            if useQQLoginChoice {
                // QQ 音乐：微信扫码 / QQ 账号扫码二选一（默认微信）。
                // QQ 扫码最后一步协议未核实，失败时组件内明确报错
                // 并引导改用微信扫码，不假装登录成功。
                QQLoginChoiceView(onSuccess: {
                    loggedIn = true
                    reload()
                })
            } else {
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
        // 空歌单状态新建歌单的结果提示挂在 List 上：创建成功后
        // 列表切到非空、按钮行消失，提示不能挂在按钮行上。
        .writeNoticeAlert($writeNotice)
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
            // 实际扫码 sheet 由 QQLoginChoiceView 呈现（微信 / QQ 二选一，
            // 各自带提示文案）；scanHint / makeQR / poll 保留微信扫码
            // 作为通用参数兜底，不再直接展示。
            scanHint: "打开微信扫一扫，扫描下方二维码并确认登录，即可获取 QQ 音乐歌单与收藏。注意：微信绑定账号与 QQ 账号未绑定时，歌单和会员不互通。",
            makeQR: { try await QQMusicService.makeWechatQR() },
            poll: { try await QQMusicService.pollWechatQR() },
            isLoggedIn: { QQMusicService.isLoggedIn },
            loadPlaylists: { try await QQMusicService.myPlaylists() },
            loadTracks: { try await QQMusicService.playlistTracks(summaryID: $0.id) },
            search: { try await QQMusicService.search($0) },
            logout: { QQMusicService.logout() },
            useQQLoginChoice: true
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
