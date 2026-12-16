import SwiftUI

// MARK: - 5sing 音源页（免登录可搜可播，登录看我的列表）

struct FiveSingView: View {
    @State private var loggedIn = false
    @State private var showLogin = false
    @State private var searchMode = 0 // 0 歌曲 1 歌单
    @State private var query = ""
    @State private var songResults: [Track] = []
    @State private var playlistResults: [PlatformPlaylistSummary] = []
    @State private var page = 1
    @State private var hasMore = false
    @State private var isSearching = false
    @State private var isLoadingMore = false
    @State private var searchError: String?
    @State private var hasSearched = false

    @State private var recommended: [Track] = []
    @State private var isLoadingRecommended = false
    @State private var recommendedError: String?

    @State private var collections: [PlatformPlaylistSummary] = []
    @State private var follows: [FiveSingService.FollowedUser] = []
    @State private var isLoadingMine = false
    @State private var mineError: String?
    @State private var mineLoaded = false

    var body: some View {
        List {
            headerSection
            searchSection
            if !hasSearched {
                recommendedSection
            }
            if loggedIn {
                mineSection
            }
            Section {
                Text("5sing 歌曲免费，搜索与播放无需登录。播放地址由 5sing 按你的账号权益返回（未登录按公开权益），取不到地址时会提示并跨平台匹配，也可长按歌曲去 5sing 官方页打开。5sing 歌词为纯文本、无时间轴，播放页静态展示。登录在官方页面完成（扫码/短信/账号密码/酷狗），密码不经过本 App；登录信息只存本机钥匙串，与酷狗音乐的登录相互独立保存，退出 5sing 不影响酷狗，反之亦然。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("5sing 原创音乐")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            loggedIn = FiveSingService.isLoggedIn
            if recommended.isEmpty && !isLoadingRecommended
                && recommendedError == nil {
                loadRecommended()
            }
            if loggedIn && !mineLoaded && !isLoadingMine {
                loadMine()
            }
        }
        .sheet(isPresented: $showLogin) {
            WebLoginView(
                platform: .fivesing,
                loginURLString: FiveSingService.loginURLString,
                hint: "在 5sing 官方页面点「登录」，可用扫码 / 短信 / 账号密码 / 酷狗账号登录。登录成功后会自动返回。",
                handleCookies: { await FiveSingService.handleLoginCookies($0) },
                onSuccess: {
                    loggedIn = true
                    mineLoaded = false
                    loadMine()
                }
            )
        }
    }

    // MARK: 头部（登录状态）

    private var headerSection: some View {
        Section {
            if loggedIn {
                HStack {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(PlatformAccount.statusText(.fivesing))
                            .font(.subheadline).bold()
                            .lineLimit(1)
                        Text("下方可看收藏歌单、关注与音乐盒；搜索播放一直免费。退出 5sing 只清除本机保存的 5sing 登录信息，不影响酷狗音乐的登录，两者会话相互独立。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button("退出登录", role: .destructive) {
                        FiveSingService.logout()
                        loggedIn = false
                        collections = []
                        follows = []
                        mineLoaded = false
                    }
                    .font(.caption)
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text("5sing 歌曲免费，不登录也能搜歌、听歌、看推荐。登录后还能看你的收藏歌单、关注和音乐盒。")
                        .font(.subheadline)
                    Button {
                        showLogin = true
                    } label: {
                        Label("登录 5sing（官方页）",
                              systemImage: "person.crop.circle.badge.checkmark")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: 搜索（歌曲 / 歌单）

    private var searchSection: some View {
        Section("搜索 5sing（免费）") {
            Picker("搜索类型", selection: $searchMode) {
                Text("歌曲").tag(0)
                Text("歌单").tag(1)
            }
            .pickerStyle(.segmented)
            HStack {
                TextField(searchMode == 0 ? "歌名 / 歌手" : "歌单名",
                          text: $query)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                    .onSubmit { search() }
                Button("搜索") { search() }
                    .buttonStyle(.borderedProminent)
                    .disabled(isSearching
                              || query.trimmingCharacters(
                                in: .whitespaces).isEmpty)
            }
            if isSearching {
                HStack {
                    ProgressView()
                    Text("搜索中…").foregroundColor(.secondary)
                }
            } else if let searchError = searchError {
                Text(searchError)
                    .font(.subheadline)
                    .foregroundColor(.orange)
            } else if hasSearched && searchMode == 0 && songResults.isEmpty {
                Text(hasMore
                     ? "本页没有歌曲，可继续加载下一页。"
                     : "没有找到相关歌曲，换个关键词试试。")
                    .foregroundColor(.secondary)
            } else if hasSearched && searchMode == 1 && playlistResults.isEmpty {
                Text(hasMore
                     ? "本页没有歌单，可继续加载下一页。"
                     : "没有找到相关歌单，换个关键词试试。")
                    .foregroundColor(.secondary)
            }
            if searchMode == 0 {
                ForEach(Array(songResults.enumerated()), id: \.offset) { offset, track in
                    PlatformTrackRow(track: track, queue: songResults,
                                     queueIndex: offset)
                }
            } else {
                ForEach(playlistResults) { summary in
                    NavigationLink(destination: AsyncTrackListView(
                        title: summary.title
                    ) {
                        try await FiveSingService.playlistTracks(
                            summaryID: summary.id)
                    }) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(summary.title).lineLimit(1)
                            Text(playlistSubtitle(summary))
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
            if hasMore && hasSearched {
                Button {
                    loadMore()
                } label: {
                    if isLoadingMore {
                        HStack {
                            ProgressView()
                            Text("加载中…")
                        }
                    } else {
                        Label((searchMode == 0 && songResults.isEmpty)
                              || (searchMode == 1 && playlistResults.isEmpty)
                              ? "继续加载" : "加载更多",
                              systemImage: "chevron.down.circle")
                    }
                }
                .disabled(isLoadingMore)
            }
        }
    }

    private func playlistSubtitle(_ summary: PlatformPlaylistSummary) -> String {
        var parts: [String] = []
        if let count = summary.trackCount { parts.append("\(count) 首") }
        if let subtitle = summary.subtitle { parts.append(subtitle) }
        return parts.isEmpty ? "5sing 歌单" : parts.joined(separator: " · ")
    }

    // MARK: 推荐列表

    private var recommendedSection: some View {
        Section("推荐 / 最新（免费）") {
            if isLoadingRecommended {
                HStack {
                    ProgressView()
                    Text("正在加载 5sing 推荐…").foregroundColor(.secondary)
                }
            } else if let recommendedError = recommendedError {
                VStack(alignment: .leading, spacing: 8) {
                    Text(recommendedError)
                        .font(.subheadline)
                        .foregroundColor(.orange)
                    Button("重试") { loadRecommended() }
                        .buttonStyle(.bordered)
                }
            } else if recommended.isEmpty {
                Text("推荐列表暂时为空，用上方搜索找歌吧。")
                    .foregroundColor(.secondary)
            } else {
                ForEach(Array(recommended.enumerated()), id: \.offset) { offset, track in
                    PlatformTrackRow(track: track, queue: recommended,
                                     queueIndex: offset)
                }
            }
        }
    }

    // MARK: 我的（登录后）

    private var mineSection: some View {
        Section("我的 5sing") {
            if isLoadingMine {
                HStack {
                    ProgressView()
                    Text("正在加载收藏歌单与关注…").foregroundColor(.secondary)
                }
            } else if let mineError = mineError {
                VStack(alignment: .leading, spacing: 8) {
                    Text(mineError)
                        .font(.subheadline)
                        .foregroundColor(.orange)
                    Button("重试") { loadMine() }
                        .buttonStyle(.bordered)
                }
            } else {
                if collections.isEmpty {
                    Text("还没有收藏歌单（或平台暂时没返回）。不影响搜索与免费播放。")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(collections) { summary in
                        NavigationLink(destination: AsyncTrackListView(
                            title: summary.title
                        ) {
                            try await FiveSingService.playlistTracks(
                                summaryID: summary.id)
                        }) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(summary.title).lineLimit(1)
                                Text(playlistSubtitle(summary))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
                NavigationLink(destination: AsyncTrackListView(
                    title: "音乐盒",
                    headerText: "你在 5sing 音乐盒里的歌曲（从官方个人页读取）。"
                ) {
                    try await FiveSingService.musicBoxTracks()
                }) {
                    Label("音乐盒", systemImage: "music.note.house")
                }
                if !follows.isEmpty {
                    Text("关注的歌手（点名字搜他的歌）")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    ForEach(follows) { user in
                        Button {
                            query = user.nickname
                            searchMode = 0
                            search()
                        } label: {
                            HStack {
                                Image(systemName: "person.circle")
                                    .foregroundColor(.pink)
                                Text(user.nickname)
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: 数据加载

    private func search() {
        let term = query.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else { return }
        LibraryStore.shared.addSearchHistory(term)
        isSearching = true
        searchError = nil
        page = 1
        let mode = searchMode
        Task {
            do {
                if mode == 0 {
                    let found = try await FiveSingService.searchSongs(
                        keyword: term, page: 1)
                    await MainActor.run {
                        songResults = found.tracks
                        playlistResults = []
                        hasMore = found.hasMore
                        finishSearch()
                    }
                } else {
                    let found = try await FiveSingService.searchPlaylists(
                        keyword: term, page: 1)
                    await MainActor.run {
                        playlistResults = found.playlists
                        songResults = []
                        hasMore = found.hasMore
                        finishSearch()
                    }
                }
            } catch {
                await MainActor.run {
                    isSearching = false
                    hasSearched = true
                    searchError = "搜索失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func finishSearch() {
        isSearching = false
        hasSearched = true
    }

    private func loadMore() {
        guard hasMore, !isLoadingMore else { return }
        let term = query.trimmingCharacters(in: .whitespaces)
        let nextPage = page + 1
        let mode = searchMode
        isLoadingMore = true
        Task {
            do {
                if mode == 0 {
                    let found = try await FiveSingService.searchSongs(
                        keyword: term, page: nextPage)
                    await MainActor.run {
                        let existing = Set(songResults.map { $0.id })
                        let newTracks = found.tracks.filter {
                            !existing.contains($0.id)
                        }
                        songResults.append(contentsOf: newTracks)
                        page = nextPage
                        // 去重后新增 0 首就停翻页
                        hasMore = found.hasMore && !newTracks.isEmpty
                        isLoadingMore = false
                    }
                } else {
                    let found = try await FiveSingService.searchPlaylists(
                        keyword: term, page: nextPage)
                    await MainActor.run {
                        let existing = Set(playlistResults.map { $0.id })
                        let newPlaylists = found.playlists.filter {
                            !existing.contains($0.id)
                        }
                        playlistResults.append(contentsOf: newPlaylists)
                        page = nextPage
                        hasMore = found.hasMore && !newPlaylists.isEmpty
                        isLoadingMore = false
                    }
                }
            } catch {
                await MainActor.run {
                    isLoadingMore = false
                    searchError = "加载更多失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func loadRecommended() {
        isLoadingRecommended = true
        recommendedError = nil
        Task {
            do {
                let tracks = try await FiveSingService.recommendedTracks()
                await MainActor.run {
                    recommended = tracks
                    isLoadingRecommended = false
                }
            } catch {
                await MainActor.run {
                    isLoadingRecommended = false
                    recommendedError = error.localizedDescription
                }
            }
        }
    }

    private func loadMine() {
        isLoadingMine = true
        mineError = nil
        Task {
            // 收藏歌单与关注分别拉，单项失败不拖垮另一项
            var errors: [String] = []
            var loadedCollections: [PlatformPlaylistSummary] = []
            var loadedFollows: [FiveSingService.FollowedUser] = []
            do {
                loadedCollections = try await FiveSingService.collectedPlaylists()
            } catch {
                errors.append("收藏歌单：\(error.localizedDescription)")
            }
            do {
                loadedFollows = try await FiveSingService.followedUsers()
            } catch {
                errors.append("关注列表：\(error.localizedDescription)")
            }
            await MainActor.run {
                collections = loadedCollections
                follows = loadedFollows
                isLoadingMine = false
                mineLoaded = true
                if loadedCollections.isEmpty && loadedFollows.isEmpty
                    && !errors.isEmpty {
                    mineError = "我的列表暂时读不到（\(errors.joined(separator: "；"))）。搜索与免费播放不受影响，可稍后重试或重新登录。"
                }
            }
        }
    }
}
