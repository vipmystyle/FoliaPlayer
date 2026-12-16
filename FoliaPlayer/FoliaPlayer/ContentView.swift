import SwiftUI

struct ContentView: View {
    @EnvironmentObject var player: PlayerManager
    @State private var showNowPlaying = false
    @State private var selectedTab = 0

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $selectedTab) {
                SearchView()
                    .tabItem { Label("在线", systemImage: "magnifyingglass") }
                    .tag(0)
                PlatformsView(selectedTab: $selectedTab)
                    .tabItem { Label("平台", systemImage: "square.grid.2x2") }
                    .tag(1)
                LibraryView()
                    .tabItem { Label("本地", systemImage: "folder") }
                    .tag(2)
                FavoritesView()
                    .tabItem { Label("收藏", systemImage: "heart") }
                    .tag(3)
                SettingsView()
                    .tabItem { Label("设置", systemImage: "gearshape") }
                    .tag(4)
            }
            if player.currentTrack != nil {
                MiniPlayerView(showNowPlaying: $showNowPlaying)
            }
        }
        .fullScreenCover(isPresented: $showNowPlaying) {
            NowPlayingView()
        }
    }
}

struct ArtworkView: View {
    var track: Track
    var size: CGFloat

    var body: some View {
        Group {
            if let localURL = track.localArtworkURL,
               let image = UIImage(contentsOfFile: localURL.path) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if let urlString = track.artworkURL, let url = URL(string: urlString) {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipped()
        .cornerRadius(size * 0.12)
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(
                colors: [Color.purple, Color.pink],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: "music.note")
                .font(.system(size: size * 0.4))
                .foregroundColor(.white)
        }
    }
}

struct TrackRow: View {
    @EnvironmentObject var player: PlayerManager
    @EnvironmentObject var library: LibraryStore
    @State private var showShare = false
    @State private var showAddToPlaylist = false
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
                Text("\(track.artist) · \(track.sourceLabel)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if let d = track.duration {
                Text(formatTime(d))
                    .font(.caption)
                    .foregroundColor(.secondary)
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

struct MiniPlayerView: View {
    @EnvironmentObject var player: PlayerManager
    @Binding var showNowPlaying: Bool

    var body: some View {
        if let track = player.currentTrack {
            HStack(spacing: 12) {
                ArtworkView(track: track, size: 46)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title).font(.subheadline).lineLimit(1)
                    if player.matchingTrackID == track.id {
                        Text("正在获取播放地址…").font(.caption).foregroundColor(.secondary).lineLimit(1)
                    } else if let notice = player.playbackNotice {
                        Text(notice).font(.caption).foregroundColor(.orange).lineLimit(2)
                    } else if let matchError = player.matchErrorText {
                        Text(matchError).font(.caption).foregroundColor(.orange).lineLimit(2)
                    } else {
                        Text(track.artist).font(.caption).foregroundColor(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                Button {
                    player.togglePlayPause()
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title2)
                }
                Button {
                    player.next()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.title3)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color(uiColor: .secondarySystemBackground))
            .onTapGesture { showNowPlaying = true }
        }
    }
}
