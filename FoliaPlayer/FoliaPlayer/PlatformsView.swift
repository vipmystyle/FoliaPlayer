import SwiftUI

struct PlatformsView: View {
    @Binding var selectedTab: Int
    @EnvironmentObject var importedStore: ImportedPlaylistStore


    var body: some View {
        NavigationView {
            List {
                headerSection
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
                }
    }

    private var authSection: some View {
                Section("授权登录 / 直接可用") {
                    NavigationLink(destination: SpotifyView()) {
                        platformRow(.spotify, status: SpotifyService.isLoggedIn ? "已登录" : "未登录")
                    }
                    NavigationLink(destination: YouTubeView()) {
                        platformRow(.youtubeMusic, status: (YouTubeService.apiKey != nil || YouTubeService.oauthToken != nil) ? "已配置" : "未配置")
                    }
                    NavigationLink(destination: DeezerSearchView()) {
                        platformRow(.deezer, status: "可直接搜索")
                    }
                    Button {
                        selectedTab = 0
                    } label: {
                        platformRow(.appleMusic, status: "去在线页")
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
                }
    }

    private var importSection: some View {
                Section("其他平台（链接 / 手动导入）") {
                    ForEach([PlatformKind.migu, .soda, .soundcloud, .tidal], id: \.id) { kind in
                        NavigationLink(destination: ImportPlaylistView(platform: kind)) {
                            platformRow(kind, status: "导入歌单")
                        }
                    }
                    Text("咪咕 / 汽水 / SoundCloud / TIDAL 暂无可靠的个人扫码登录方式，先用导入歌单，点歌跨平台匹配播放。")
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
            }
            Section("曲目") {
                ForEach(playlist.tracks) { track in
                    PlatformTrackRow(track: track, queue: playlist.tracks)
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
    var track: Track
    var queue: [Track]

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
        }
        .contentShape(Rectangle())
        .onTapGesture {
            player.play(track: track, in: queue)
            library.addRecent(track)
        }
    }
}

// MARK: - 异步曲目列表

struct AsyncTrackListView: View {
    var title: String
    var load: () async throws -> [Track]

    @State private var tracks: [Track] = []
    @State private var isLoading = true
    @State private var errorText: String?

    var body: some View {
        Group {
            if isLoading {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("加载中…").foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorText = errorText {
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
            } else if tracks.isEmpty {
                Text("这里还没有歌曲。")
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(tracks) { track in
                        PlatformTrackRow(track: track, queue: tracks)
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if tracks.isEmpty && errorText == nil {
                reload()
            }
        }
    }

    private func reload() {
        isLoading = true
        errorText = nil
        Task {
            do {
                let loaded = try await load()
                await MainActor.run {
                    tracks = loaded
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

// MARK: - 平台歌单列表（摘要 -> 曲目）

struct PlatformPlaylistListSection: View {
    var summaries: [PlatformPlaylistSummary]
    var loadTracks: (PlatformPlaylistSummary) async throws -> [Track]

    var body: some View {
        ForEach(summaries) { summary in
            NavigationLink(destination: AsyncTrackListView(title: summary.title) {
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
        }
    }

    private func summaryText(_ summary: PlatformPlaylistSummary) -> String {
        var parts: [String] = []
        if let count = summary.trackCount { parts.append("\(count) 首") }
        if let subtitle = summary.subtitle { parts.append(subtitle) }
        return parts.isEmpty ? "歌单" : parts.joined(separator: " · ")
    }
}
