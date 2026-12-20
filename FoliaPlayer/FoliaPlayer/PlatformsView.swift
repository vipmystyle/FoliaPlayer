import SwiftUI

struct PlatformsView: View {
    @Binding var selectedTab: Int
    @EnvironmentObject var importedStore: ImportedPlaylistStore
    @ObservedObject private var customStore = CustomSourceStore.shared


    var body: some View {
        NavigationView {
            List {
                headerSection
                freeSourceSection
                customSourceSection
                qrLoginSection
                authSection
                serverSection
                importSection
                importedSection
                privacySection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("平台")
        }
        .navigationViewStyle(.stack)
    }

    private var headerSection: some View {
                Section {
                    HStack(spacing: 14) {
                        AppIconView(size: 56)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("扫码登录，听你的歌单")
                                .font(.headline)
                            Text("点平台 → 扫码 → 个人歌单与收藏自动出现。登录信息只存本机，不收集个人信息。")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
    }

    private var freeSourceSection: some View {
                Section("内置免费音源（免登录全曲）") {
                    NavigationLink(destination: OpenverseView()) {
                        platformRow(.openverse, status: "免费全曲")
                    }
                    NavigationLink(destination: ArchiveView()) {
                        platformRow(.archive, status: "免费全曲")
                    }
                    NavigationLink(destination: CCMixterView()) {
                        platformRow(.ccmixter, status: "免费全曲")
                    }
                    NavigationLink(destination: WikimediaView()) {
                        platformRow(.wikimedia, status: "免费全曲")
                    }
                    NavigationLink(destination: RadioView()) {
                        platformRow(.radio, status: "免费直播")
                    }
                    Text("内置免费音源均为创作者以 CC 等自由授权发布的作品（电台为公开直播流），逐曲标注署名与授权，长按歌曲可看详情并跳源站。「在线」页聚合搜索默认同时搜这些音源、5sing 与你的自定义音源。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
    }

    private var customSourceSection: some View {
                Section("自定义音源") {
                    ForEach(customStore.sources) { config in
                        NavigationLink(destination: CustomSourceSearchView(config: config)) {
                            HStack(spacing: 12) {
                                Image(systemName: "antenna.radiowaves.left.and.right")
                                    .frame(width: 28)
                                    .foregroundColor(.pink)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(config.name)
                                        .foregroundColor(.primary)
                                        .lineLimit(1)
                                    Text("自定义音源 · 搜索播放")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                Text(config.enabled ? "聚合搜索中" : "已关闭聚合")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    NavigationLink(destination: CustomSourceManageView()) {
                        Label(customStore.sources.isEmpty
                              ? "添加自定义音源" : "管理自定义音源（增删改 / 导入导出）",
                              systemImage: "plus.circle")
                    }
                    Text("把你自己的搜索接口按说明填进来即可（声明式配置，不执行脚本）；自己添加的音源会参与「在线」页聚合搜索，可单独开关；导入别人的配置默认关闭，确认域名后再开启。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
    }

    private var qrLoginSection: some View {
                Section("扫码登录（推荐）") {
                    NavigationLink(destination: NetEaseView()) {
                        platformRow(.netease, status: PlatformAccount.statusText(.netease))
                    }
                    NavigationLink(destination: QQMusicView()) {
                        platformRow(.qq, status: PlatformAccount.statusText(.qq))
                    }
                    NavigationLink(destination: KugouView()) {
                        platformRow(.kugou, status: PlatformAccount.statusText(.kugou))
                    }
                    NavigationLink(destination: BilibiliView()) {
                        platformRow(.bilibili, status: PlatformAccount.statusText(.bilibili))
                    }
                    NavigationLink(destination: TidalView()) {
                        platformRow(.tidal, status: PlatformAccount.statusText(.tidal))
                    }
                }
    }

    private var authSection: some View {
                Section("一键授权登录 / 直接可用") {
                    NavigationLink(destination: YouTubeMusicView()) {
                        platformRow(.youtubeMusic, status: PlatformAccount.statusText(.youtubeMusic))
                    }
                    NavigationLink(destination: AppleMusicView()) {
                        platformRow(.appleMusic, status: PlatformAccount.statusText(.appleMusic))
                    }
                    NavigationLink(destination: SoundCloudView()) {
                        platformRow(.soundcloud, status: PlatformAccount.statusText(.soundcloud))
                    }
                    NavigationLink(destination: MiguView()) {
                        platformRow(.migu, status: PlatformAccount.statusText(.migu))
                    }
                    NavigationLink(destination: FiveSingView()) {
                        platformRow(.fivesing, status: FiveSingService.isLoggedIn ? PlatformAccount.statusText(.fivesing) : "免费可听")
                    }
                    NavigationLink(destination: SpotifyView()) {
                        platformRow(.spotify, status: SpotifyService.isLoggedIn ? "已登录" : "未登录")
                    }
                    NavigationLink(destination: DeezerSearchView()) {
                        platformRow(.deezer, status: "可直接搜索")
                    }
                    Button {
                        selectedTab = 0
                    } label: {
                        platformRow(.audius, status: "去在线页")
                    }
                    Button {
                        selectedTab = 2
                    } label: {
                        platformRow(.local, status: "去本地页")
                    }
                    Text("YouTube Music / Apple Music / SoundCloud / 咪咕没有给第三方 App 的扫码授权（参考的 Folia 也是网页登录），这里用一键官方网页登录，同样能拿到全部歌单与收藏。Deezer 开发者注册已关闭，只能公开搜索试听。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
    }

    private var serverSection: some View {
                Section("自建音乐服务器") {
                    NavigationLink(destination: SubsonicView()) {
                        platformRow(.navidrome, status: SubsonicService.isConfigured ? "已配置" : "未配置")
                    }
                    NavigationLink(destination: JellyfinView()) {
                        platformRow(.jellyfin, status: JellyfinService.isConfigured ? "已配置" : "未配置")
                    }
                    NavigationLink(destination: FnMusicView()) {
                        platformRow(.fnmusic, status: FnMusicService.isLoggedIn ? "已连接" : "未连接")
                    }
                }
    }

    private var importSection: some View {
                Section("其他平台（协议受限，导入兜底）") {
                    NavigationLink(destination: UnavailablePlatformView(platform: .soda, reason: SodaService.unavailableReason)) {
                        platformRow(.soda, status: "导入歌单")
                    }
                    NavigationLink(destination: UnavailablePlatformView(platform: .bodian, reason: BodianService.unavailableReason)) {
                        platformRow(.bodian, status: "导入歌单")
                    }
                    Text("汽水音乐扫码依赖抖音官方安全组件、波点音乐签名协议未公开，暂时无法真扫码；先用导入歌单，点歌跨平台匹配播放。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
    }

    private var importedSection: some View {
                Section("已导入歌单") {
                    if importedStore.playlists.isEmpty {
                        Text("还没有导入的歌单。扫码登录的平台不需要导入，这里是兜底导入的歌单。")
                            .foregroundColor(.secondary)
                            .font(.subheadline)
                    } else {
                        ForEach(importedStore.playlists) { playlist in
                            NavigationLink(destination: ImportedPlaylistDetailView(playlist: playlist)) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(playlist.title).lineLimit(1)
                                    Text("\(playlist.platformName) · \(playlist.tracks.count) 首")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                        .onDelete { offsets in
                            importedStore.delete(at: offsets)
                        }
                    }
                }
    }

    private var privacySection: some View {
                Section {
                    Label("不收集任何手机个人信息：无统计、无广告、无追踪，登录只存本机钥匙串。",
                          systemImage: "lock.shield")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
    }


    private func platformRow(_ kind: PlatformKind, status: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: kind.icon)
                .frame(width: 28)
                .foregroundColor(.pink)
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.name)
                    .foregroundColor(.primary)
                Text(kind.integrationNote)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            Text(status)
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - 导入歌单详情

struct ImportedPlaylistDetailView: View {
    @EnvironmentObject var player: PlayerManager
    var playlist: ImportedPlaylist

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(playlist.title).font(.headline)
                    Text("\(playlist.platformName) · \(playlist.tracks.count) 首 · 点歌曲自动跨平台匹配播放（Apple 试听 / Audius 全曲）")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    if let description = playlist.sourceDescription {
                        Text(description)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .padding(.vertical, 4)
                HStack(spacing: 12) {
                    Button {
                        player.playAll(playlist.tracks, shuffled: false)
                    } label: {
                        Label("播放全部", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    Button {
                        player.playAll(playlist.tracks, shuffled: true)
                    } label: {
                        Label("随机播放", systemImage: "shuffle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .disabled(playlist.tracks.isEmpty)
            }
            Section("曲目") {
                ForEach(Array(playlist.tracks.enumerated()), id: \.offset) { offset, track in
                    PlatformTrackRow(track: track, queue: playlist.tracks, queueIndex: offset)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(playlist.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 平台曲目行（支持原平台打开 / 匹配状态）

struct PlatformTrackRow: View {
    @EnvironmentObject var player: PlayerManager
    @EnvironmentObject var library: LibraryStore
    @Environment(\.openURL) private var openURL
    @State private var showShare = false
    @State private var showAddToPlaylist = false
    @State private var showAttribution = false
    @State private var writeNotice: WriteNotice?
    var track: Track
    var queue: [Track]
    /// 在 queue 中的下标（同 id 重复时定位到点的那一次）
    var queueIndex: Int? = nil

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(track: track, size: 52)
            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(.body)
                    .lineLimit(1)
                    .foregroundColor(player.currentTrack?.id == track.id ? .pink : .primary)
                if player.matchingTrackID == track.id {
                    Text("正在匹配可播放版本…")
                        .font(.caption)
                        .foregroundColor(.orange)
                } else {
                    Text("\(track.artist) · \(track.sourceLabel)\(track.needsMatch ? " · 点播自动匹配" : "")")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    if let attribution = track.attribution {
                        // 免费音源逐曲署名/授权标注
                        Text(attribution)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            Spacer()
            if player.matchingTrackID == track.id {
                ProgressView()
            } else if let duration = track.duration {
                Text(formatTime(duration))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            if let external = track.externalURL, let url = URL(string: external) {
                Button {
                    openURL(url)
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("在原平台打开")
            }
            Button {
                library.toggleFavorite(track)
            } label: {
                Image(systemName: library.isFavorite(track) ? "heart.fill" : "heart")
                    .foregroundColor(library.isFavorite(track) ? .pink : .secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(library.isFavorite(track) ? "取消本地收藏" : "收藏到本地（只存本机）")
        }
        .contentShape(Rectangle())
        .onTapGesture {
            // 最近播放由 PlayerManager 真正开始播放时统一记录
            if let queueIndex = queueIndex,
               queue.indices.contains(queueIndex),
               queue[queueIndex].id == track.id {
                player.play(queue, startingAt: queueIndex)
            } else {
                player.play(track: track, in: queue)
            }
        }
        .contextMenu {
            TrackContextMenuContent(
                track: track,
                onShare: { showShare = true },
                onTogglePlatformLike: {
                    TrackWriteActionHandler(track: track, notice: $writeNotice)
                        .togglePlatformLike()
                },
                onAddToPlaylist: { showAddToPlaylist = true }
            )
            .environmentObject(player)
            .environmentObject(library)
            if track.attribution != nil || track.externalURL != nil {
                Button {
                    showAttribution = true
                } label: {
                    Label("署名与授权", systemImage: "info.circle")
                }
            }
        }
        .sheet(isPresented: $showAttribution) {
            AttributionSheet(track: track)
        }
        .sheet(isPresented: $showShare) {
            ShareSheet(items: trackShareItems(track))
        }
        .sheet(isPresented: $showAddToPlaylist) {
            AddToPlaylistSheet(track: track) { notice in
                // 等 sheet 收起后再弹提示，避免提示被吞掉
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    writeNotice = notice
                }
            }
        }
        .writeNoticeAlert($writeNotice)
    }
}

// MARK: - 异步曲目列表

struct AsyncTrackListView: View {
    var title: String
    var headerText: String? = nil
    /// 自建平台歌单时传入：歌单内可左滑移除歌曲（二次确认后
    /// 同步到平台）。收藏歌单 / 我喜欢 / 其他平台传 nil，不显示入口。
    var writePlaylist: PlatformPlaylistSummary? = nil
    var load: () async throws -> [Track]

    @EnvironmentObject var player: PlayerManager
    @State private var tracks: [Track] = []
    @State private var isLoading = true
    @State private var hasLoaded = false
    @State private var errorText: String?
    @State private var filterText = ""
    /// 待移除歌曲在 tracks 中的下标（二次确认后才真正移除）
    @State private var pendingRemoveIndex: Int?
    @State private var isRemoving = false
    @State private var writeNotice: WriteNotice?
    /// 刷新代次：旧请求晚返回时不覆盖新结果
    @State private var refreshGeneration = 0

    /// 歌单内搜索过滤后的曲目（歌名 / 歌手 / 专辑），
    /// 附带在 tracks 中的原始下标（同曲重复时移除定位准确）。
    private var displayedEntries: [(index: Int, track: Track)] {
        let keyword = filterText.trimmingCharacters(in: .whitespaces)
        let entries = Array(tracks.enumerated()).map { (index: $0.offset, track: $0.element) }
        guard !keyword.isEmpty else { return entries }
        return entries.filter { entry in
            entry.track.title.localizedCaseInsensitiveContains(keyword)
                || entry.track.artist.localizedCaseInsensitiveContains(keyword)
                || (entry.track.album?.localizedCaseInsensitiveContains(keyword) ?? false)
        }
    }

    private var displayedTracks: [Track] {
        displayedEntries.map { $0.track }
    }

    var body: some View {
        Group {
            if isLoading && !hasLoaded {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("加载中…").foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorText = errorText, tracks.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 36))
                        .foregroundColor(.orange)
                    Text(errorText)
                        .multilineTextAlignment(.center)
                        .foregroundColor(.secondary)
                    Button("重试") { reload() }
                        .buttonStyle(.borderedProminent)
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                trackList
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if !hasLoaded && errorText == nil {
                reload()
            }
        }
    }

    private var trackList: some View {
        List {
            Section {
                if let headerText = headerText {
                    Text(headerText)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                HStack(spacing: 12) {
                    Button {
                        player.playAll(displayedTracks, shuffled: false)
                    } label: {
                        Label("播放全部", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    Button {
                        player.playAll(displayedTracks, shuffled: true)
                    } label: {
                        Label("随机播放", systemImage: "shuffle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .disabled(displayedTracks.isEmpty)
                Text(filterText.trimmingCharacters(in: .whitespaces).isEmpty
                     ? "共 \(tracks.count) 首，下拉可刷新"
                     : "筛选到 \(displayedTracks.count) 首（播放按钮只播筛选结果）")
                    .font(.caption)
                    .foregroundColor(.secondary)
                if let errorText = errorText {
                    Text("刷新失败：\(errorText)")
                        .font(.caption)
                        .foregroundColor(.orange)
                }
                if writePlaylist != nil {
                    Text("这是你自建的歌单：左滑歌曲可从歌单移除（会同步到平台，只影响这个歌单，不删本地收藏和平台红心）。长按歌曲可同步红心或添加到其他歌单。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            if tracks.isEmpty {
                Section {
                    Text("这里还没有歌曲，下拉可刷新。")
                        .foregroundColor(.secondary)
                }
            } else if displayedTracks.isEmpty {
                Section {
                    Text("歌单里没有匹配「\(filterText)」的歌曲。")
                        .foregroundColor(.secondary)
                }
            } else {
                Section {
                    ForEach(Array(displayedEntries.enumerated()),
                            id: \.offset) { offset, entry in
                        PlatformTrackRow(track: entry.track, queue: displayedTracks,
                                         queueIndex: offset)
                            .swipeActions(edge: .trailing) {
                                if writePlaylist != nil {
                                    Button(role: .destructive) {
                                        pendingRemoveIndex = entry.index
                                    } label: {
                                        Label("从歌单移除", systemImage: "minus.circle")
                                    }
                                    .disabled(isRemoving)
                                }
                            }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $filterText, prompt: "在歌单内搜索")
        .refreshable {
            await refresh()
        }
        .confirmationDialog(
            pendingRemoveTitle,
            isPresented: Binding(
                get: { pendingRemoveIndex != nil },
                set: { if !$0 { pendingRemoveIndex = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("从歌单移除", role: .destructive) {
                if let index = pendingRemoveIndex {
                    pendingRemoveIndex = nil
                    removeTrack(at: index)
                }
            }
            Button("取消", role: .cancel) {
                pendingRemoveIndex = nil
            }
        } message: {
            Text("只会把这首歌从平台歌单「\(title)」里移除，不会删除歌曲本身，本地收藏和平台红心都不受影响。之后可以再加回来。")
        }
        .writeNoticeAlert($writeNotice)
    }

    private var pendingRemoveTitle: String {
        if let index = pendingRemoveIndex, tracks.indices.contains(index) {
            return "从歌单移除《\(tracks[index].title)》？"
        }
        return "从歌单移除这首歌？"
    }

    private func removeTrack(at index: Int) {
        guard let playlist = writePlaylist,
              tracks.indices.contains(index), !isRemoving else { return }
        let track = tracks[index]
        isRemoving = true
        Task {
            do {
                try await PlatformWriteActions.removeFromPlaylist(
                    track: track, playlist: playlist)
                await MainActor.run {
                    isRemoving = false
                    // 期间列表可能已刷新，按下标 + id 双重确认再删本地行
                    if tracks.indices.contains(index), tracks[index].id == track.id {
                        tracks.remove(at: index)
                    } else if let found = tracks.firstIndex(where: { $0.id == track.id }) {
                        tracks.remove(at: found)
                    }
                    writeNotice = WriteNotice(
                        title: "已从歌单移除",
                        message: "《\(track.title)》已从歌单「\(playlist.title)」移除，平台上已同步。"
                    )
                }
            } catch {
                await MainActor.run {
                    isRemoving = false
                    writeNotice = WriteNotice(
                        title: "移除失败",
                        message: PlatformWriteActions.failureMessage(
                            error,
                            definiteText: "歌曲还在歌单里，可以稍后再试。")
                    )
                }
            }
        }
    }

    private func reload() {
        isLoading = true
        errorText = nil
        Task {
            await refresh()
        }
    }

    @MainActor
    private func refresh() async {
        refreshGeneration += 1
        let generation = refreshGeneration
        do {
            let loaded = try await load()
            // 期间已有更新的刷新发出：旧结果丢弃，不覆盖新列表
            guard generation == refreshGeneration else { return }
            tracks = loaded
            isLoading = false
            hasLoaded = true
            errorText = nil
        } catch {
            guard generation == refreshGeneration else { return }
            isLoading = false
            hasLoaded = true
            // 已有旧数据时保留列表，只在头部提示刷新失败
            errorText = error.localizedDescription
        }
    }
}

// MARK: - 平台歌单列表（摘要 -> 曲目）
//
// 网易云 / QQ 音乐已登录时额外提供写操作：新建歌单、自建歌单删除
// （左滑或长按，二次确认）。收藏的歌单与「我喜欢」不能删；
// 本地收藏与平台歌单互不影响。新建 / 删除成功后先更新本地列表，
// 父视图下次刷新歌单时会以平台数据为准覆盖。

struct PlatformPlaylistListSection: View {
    var summaries: [PlatformPlaylistSummary]
    var loadTracks: (PlatformPlaylistSummary) async throws -> [Track]

    /// 新建 / 删除后的本地列表覆盖；父视图 summaries 变化时清除
    @State private var localSummaries: [PlatformPlaylistSummary]?
    @State private var showCreate = false
    @State private var pendingDelete: PlatformPlaylistSummary?
    @State private var isDeleting = false
    @State private var writeNotice: WriteNotice?

    private var displayedSummaries: [PlatformPlaylistSummary] {
        localSummaries ?? summaries
    }

    /// 可写平台（网易 / QQ 且已登录）；其他平台返回 nil，不显示写入口
    private var writePlatform: PlatformWriteActions.WritePlatform? {
        guard let platform = displayedSummaries.lazy
            .compactMap({ PlatformWriteActions.platform(for: $0) }).first,
              platform.isLoggedIn else { return nil }
        return platform
    }

    var body: some View {
        Group {
            if let platform = writePlatform {
                // sheet / 确认框 / 提示挂在这一行上（不能挂 Group，
                // 否则会被分发到列表每一行）
                Button {
                    showCreate = true
                } label: {
                    Label("新建歌单（同步到\(platform.name)）", systemImage: "plus.circle")
                }
                .onChange(of: summaries) { _ in
                    // 父视图重新拉取了歌单：以平台数据为准
                    localSummaries = nil
                }
                .sheet(isPresented: $showCreate) {
                    CreatePlaylistSheet(platform: platform) { created in
                        var updated = displayedSummaries
                        // 插到「我喜欢」之后，保持我喜欢在最前
                        let insertIndex = updated.firstIndex { !$0.isLikedPlaylist }
                            ?? updated.endIndex
                        updated.insert(created, at: insertIndex)
                        localSummaries = updated
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                            writeNotice = WriteNotice(
                                title: "歌单已创建",
                                message: "「\(created.title)」已在\(platform.name)账号里建好。长按歌曲选「添加到歌单」即可往里面加歌。"
                            )
                        }
                    }
                }
                .confirmationDialog(
                    pendingDelete.map { "删除歌单「\($0.title)」？" } ?? "删除歌单？",
                    isPresented: Binding(
                        get: { pendingDelete != nil },
                        set: { if !$0 { pendingDelete = nil } }
                    ),
                    titleVisibility: .visible
                ) {
                    Button("删除歌单", role: .destructive) {
                        if let summary = pendingDelete {
                            pendingDelete = nil
                            deletePlaylist(summary)
                        }
                    }
                    .disabled(isDeleting)
                    Button("取消", role: .cancel) {
                        pendingDelete = nil
                    }
                } message: {
                    Text("只会删除\(platform.name)账号里的这个歌单，删除后无法恢复。歌曲本身、本地收藏和平台红心都不受影响。")
                }
                .writeNoticeAlert($writeNotice)
                Text("长按或左滑你自建的歌单可以删除；收藏的歌单和「我喜欢」不能在这里删。本地收藏与平台歌单互不影响。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            ForEach(displayedSummaries) { summary in
                NavigationLink(destination: AsyncTrackListView(
                    title: summary.title,
                    writePlaylist: PlatformWriteActions.isOwnPlaylist(summary)
                        && writePlatform != nil ? summary : nil
                ) {
                    try await loadTracks(summary)
                }) {
                    HStack(spacing: 12) {
                        if let artwork = summary.artworkURL, let url = URL(string: artwork) {
                            AsyncImage(url: url) { phase in
                                if let image = phase.image {
                                    image.resizable().scaledToFill()
                                } else {
                                    Color(uiColor: .secondarySystemBackground)
                                }
                            }
                            .frame(width: 48, height: 48)
                            .clipped()
                            .cornerRadius(6)
                        } else {
                            ZStack {
                                Color(uiColor: .secondarySystemBackground)
                                Image(systemName: "music.note.list")
                                    .foregroundColor(.secondary)
                            }
                            .frame(width: 48, height: 48)
                            .cornerRadius(6)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(summary.title).lineLimit(1)
                            Text(summaryText(summary))
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .swipeActions(edge: .trailing) {
                    if writePlatform != nil,
                       PlatformWriteActions.isOwnPlaylist(summary) {
                        Button(role: .destructive) {
                            pendingDelete = summary
                        } label: {
                            Label("删除歌单", systemImage: "trash")
                        }
                        .disabled(isDeleting)
                    }
                }
                .modifier(OwnPlaylistContextMenu(
                    enabled: writePlatform != nil && !isDeleting
                        && PlatformWriteActions.isOwnPlaylist(summary)
                ) {
                    pendingDelete = summary
                })
            }
        }
    }

    private func deletePlaylist(_ summary: PlatformPlaylistSummary) {
        guard !isDeleting else { return }
        isDeleting = true
        Task {
            do {
                try await PlatformWriteActions.deletePlaylist(summary)
                await MainActor.run {
                    isDeleting = false
                    localSummaries = displayedSummaries.filter { $0.id != summary.id }
                    writeNotice = WriteNotice(
                        title: "歌单已删除",
                        message: "「\(summary.title)」已从\(writePlatform?.name ?? "平台")账号删除。本地收藏不受影响。"
                    )
                }
            } catch {
                await MainActor.run {
                    isDeleting = false
                    writeNotice = WriteNotice(
                        title: "删除失败",
                        message: PlatformWriteActions.failureMessage(
                            error,
                            definiteText: "歌单还在，可以稍后再试。")
                    )
                }
            }
        }
    }

    private func summaryText(_ summary: PlatformPlaylistSummary) -> String {
        var parts: [String] = []
        if let count = summary.trackCount { parts.append("\(count) 首") }
        if let subtitle = summary.subtitle { parts.append(subtitle) }
        if summary.subtitle == nil {
            if PlatformWriteActions.isOwnPlaylist(summary) {
                parts.append("自建歌单")
            } else if summary.isSubscribed {
                parts.append("收藏的歌单")
            }
        }
        return parts.isEmpty ? "歌单" : parts.joined(separator: " · ")
    }
}

/// 仅自建歌单行才挂长按菜单，避免非自建行长按弹出空菜单。
private struct OwnPlaylistContextMenu: ViewModifier {
    var enabled: Bool
    var onDelete: () -> Void

    func body(content: Content) -> some View {
        if enabled {
            content.contextMenu {
                Button(role: .destructive) {
                    onDelete()
                } label: {
                    Label("删除歌单", systemImage: "trash")
                }
            }
        } else {
            content
        }
    }
}
