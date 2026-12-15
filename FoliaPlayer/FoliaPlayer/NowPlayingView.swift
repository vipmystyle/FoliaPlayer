import SwiftUI

struct NowPlayingView: View {
    @EnvironmentObject var player: PlayerManager
    @EnvironmentObject var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    @ObservedObject private var settings = AppSettings.shared
    @State private var showQueue = false
    @State private var scrubbing = false
    @State private var scrubValue: Double = 0

    var body: some View {
        ZStack {
            background
            if let track = player.currentTrack {
                if sizeClass == .regular {
                    // iPad: artwork + controls on the left, lyrics on the right.
                    HStack(alignment: .top, spacing: 28) {
                        VStack(spacing: 18) {
                            topBar(track: track)
                            ArtworkView(track: track, size: 320)
                            titleBlock(track: track)
                            controls
                        }
                        .frame(width: 380)
                        lyricsArea
                    }
                    .padding(28)
                } else {
                    VStack(spacing: 14) {
                        topBar(track: track)
                        ArtworkView(track: track, size: 220)
                        titleBlock(track: track)
                        lyricsArea
                            .frame(maxHeight: .infinity)
                        controls
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 14)
                }
            } else {
                Text("暂无播放")
                    .foregroundColor(.white)
            }
        }
        .sheet(isPresented: $showQueue) {
            QueueView()
                .environmentObject(player)
        }
    }

    // MARK: - Background (blurred artwork + dark overlay)

    private var background: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let track = player.currentTrack {
                if let localURL = track.localArtworkURL,
                   let image = UIImage(contentsOfFile: localURL.path) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .blur(radius: 60)
                        .opacity(0.75)
                        .ignoresSafeArea()
                } else if let urlString = track.artworkURL, let url = URL(string: urlString) {
                    AsyncImage(url: url) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                        } else {
                            Color.purple
                        }
                    }
                    .blur(radius: 60)
                    .opacity(0.75)
                    .ignoresSafeArea()
                }
            }
            Color.black.opacity(0.45).ignoresSafeArea()
        }
    }

    // MARK: - Pieces

    private func topBar(track: Track) -> some View {
        HStack {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.title3)
                    .foregroundColor(.white)
            }
            Spacer()
            Text(track.sourceLabel)
                .font(.caption)
                .foregroundColor(.white.opacity(0.8))
            Spacer()
            Menu {
                Picker("歌词主题", selection: $settings.lyricsTheme) {
                    ForEach(LyricsTheme.allCases, id: \.self) { t in
                        Text(t.rawValue).tag(t)
                    }
                }
                Divider()
                Button("歌词提前 0.5 秒") { player.lyricOffset += 0.5 }
                Button("歌词延后 0.5 秒") { player.lyricOffset -= 0.5 }
                Button("歌词偏移清零") { player.lyricOffset = 0 }
                Divider()
                ForEach([Float(0.75), Float(1.0), Float(1.25), Float(1.5), Float(2.0)], id: \.self) { r in
                    Button("倍速 \(String(format: "%.2g", r))x") { player.setRate(r); settings.playbackRate = r }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .foregroundColor(.white)
            }
        }
    }

    private func titleBlock(track: Track) -> some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text(track.title)
                    .font(.title2).bold()
                    .foregroundColor(.white)
                    .lineLimit(1)
                Text(track.artist)
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.75))
                    .lineLimit(1)
            }
            Spacer()
            Button {
                library.toggleFavorite(track)
            } label: {
                Image(systemName: library.isFavorite(track) ? "heart.fill" : "heart")
                    .font(.title3)
                    .foregroundColor(library.isFavorite(track) ? .pink : .white)
            }
        }
    }

    private var lyricsArea: some View {
        Group {
            if player.lyrics.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "text.quote")
                        .font(.system(size: 34))
                        .foregroundColor(.white.opacity(0.6))
                    Text("暂无同步歌词")
                        .foregroundColor(.white.opacity(0.7))
                    Text("在线歌曲会自动匹配歌词；本地歌曲可导入同名 .lrc 文件。")
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.5))
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                if settings.lyricsTheme == .karaoke {
                    scrollingLyrics(karaoke: true)
                } else if settings.lyricsTheme == .focus {
                    focusLyrics
                } else {
                    scrollingLyrics(karaoke: false)
                }
            }
        }
    }

    private func scrollingLyrics(karaoke: Bool) -> some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(Array(player.lyrics.enumerated()), id: \.offset) { index, line in
                        let isCurrent = index == player.currentLyricIndex
                        Text(line.text)
                            .font(.system(size: isCurrent ? 30 : 21, weight: isCurrent ? .bold : .regular))
                            .foregroundColor(isCurrent ? .white : .white.opacity(0.45))
                            .padding(.horizontal, karaoke && isCurrent ? 12 : 0)
                            .padding(.vertical, karaoke && isCurrent ? 6 : 0)
                            .background(
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(karaoke && isCurrent ? Color.pink.opacity(0.55) : Color.clear)
                            )
                            .scaleEffect(isCurrent ? 1.02 : 1.0, anchor: .leading)
                            .animation(.easeInOut(duration: 0.25), value: player.currentLyricIndex)
                            .id(index)
                            .onTapGesture {
                                player.seek(to: max(0, line.time - player.lyricOffset))
                            }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 60)
            }
            .onChange(of: player.currentLyricIndex) { newIndex in
                guard newIndex >= 0 else { return }
                withAnimation(.easeInOut(duration: 0.35)) {
                    proxy.scrollTo(newIndex, anchor: .center)
                }
            }
        }
    }

    private var focusLyrics: some View {
        VStack(spacing: 22) {
            Spacer()
            let idx = player.currentLyricIndex
            if idx > 0 {
                Text(player.lyrics[idx - 1].text)
                    .font(.title3)
                    .foregroundColor(.white.opacity(0.4))
                    .multilineTextAlignment(.center)
            }
            Text(idx >= 0 ? player.lyrics[idx].text : "♪")
                .font(.system(size: 40, weight: .bold))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
                .animation(.easeInOut(duration: 0.25), value: idx)
            if idx + 1 < player.lyrics.count {
                Text(player.lyrics[idx + 1].text)
                    .font(.title3)
                    .foregroundColor(.white.opacity(0.55))
                    .multilineTextAlignment(.center)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 8)
    }

    private var controls: some View {
        VStack(spacing: 12) {
            VStack(spacing: 4) {
                Slider(
                    value: Binding(
                        get: { scrubbing ? scrubValue : player.currentTime },
                        set: { scrubValue = $0 }
                    ),
                    in: 0...max(player.duration, 1)
                ) { editing in
                    if editing {
                        scrubbing = true
                        scrubValue = player.currentTime
                    } else {
                        scrubbing = false
                        player.seek(to: scrubValue)
                    }
                }
                .accentColor(.pink)
                HStack {
                    Text(formatTime(scrubbing ? scrubValue : player.currentTime))
                    Spacer()
                    Text(formatTime(player.duration))
                }
                .font(.caption)
                .foregroundColor(.white.opacity(0.75))
            }

            HStack(spacing: 30) {
                Button {
                    player.shuffle.toggle()
                } label: {
                    Image(systemName: "shuffle")
                        .foregroundColor(player.shuffle ? .pink : .white.opacity(0.7))
                }
                Button {
                    player.previous()
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.title2)
                        .foregroundColor(.white)
                }
                Button {
                    player.togglePlayPause()
                } label: {
                    Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 64))
                        .foregroundColor(.white)
                }
                Button {
                    player.next()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.title2)
                        .foregroundColor(.white)
                }
                Button {
                    player.cycleRepeatMode()
                } label: {
                    Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                        .foregroundColor(player.repeatMode == .off ? .white.opacity(0.7) : .pink)
                }
            }

            HStack {
                Text("倍速 \(String(format: "%.2g", player.rate))x · \(player.repeatMode.rawValue)")
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.65))
                Spacer()
                Button {
                    showQueue = true
                } label: {
                    Label("队列", systemImage: "list.bullet")
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.85))
                }
            }
        }
    }
}

struct QueueView: View {
    @EnvironmentObject var player: PlayerManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            List {
                ForEach(Array(player.queue.enumerated()), id: \.offset) { index, track in
                    HStack(spacing: 12) {
                        ArtworkView(track: track, size: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title)
                                .lineLimit(1)
                                .foregroundColor(index == player.currentIndex ? .pink : .primary)
                            Text(track.artist)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if index == player.currentIndex {
                            Image(systemName: player.isPlaying ? "speaker.wave.2.fill" : "pause.fill")
                                .foregroundColor(.pink)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        player.playQueueIndex(index)
                        dismiss()
                    }
                }
            }
            .listStyle(.plain)
            .navigationTitle("播放队列")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}
