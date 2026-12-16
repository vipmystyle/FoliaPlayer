import SwiftUI

struct NowPlayingView: View {
    @EnvironmentObject var player: PlayerManager
    @EnvironmentObject var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @ObservedObject private var settings = AppSettings.shared
    @State private var showQueue = false
    @State private var scrubbing = false
    @State private var scrubValue: Double = 0
    /// 本地封面背景缓存：避免 background 每帧 UIImage(contentsOfFile:) 重复解码
    @State private var cachedBackgroundImage: UIImage? = nil
    @State private var cachedBackgroundKey: String? = nil

    var body: some View {
        ZStack {
            background
            GeometryReader { geo in
                if let track = player.currentTrack {
                    if geo.size.width >= 700 {
                        // 宽屏（iPad / 分屏足够宽）：左封面控制，右歌词。
                        // 用宽度断点而非 sizeClass，分屏窄窗时自动切回竖排。
                        HStack(alignment: .top, spacing: 28) {
                            VStack(spacing: 18) {
                                topBar(track: track)
                                ArtworkView(track: track,
                                            size: min(320, geo.size.height * 0.45))
                                titleBlock(track: track)
                                controls
                            }
                            .frame(width: 380)
                            lyricsArea
                        }
                        .padding(28)
                    } else if verticalSizeClass == .compact {
                        // iPhone 横屏：隐藏封面，歌词占满高度
                        VStack(spacing: 10) {
                            topBar(track: track)
                            titleBlock(track: track)
                            lyricsArea
                                .frame(maxHeight: .infinity)
                            controls
                        }
                        .padding(.horizontal, 22)
                        .padding(.vertical, 10)
                    } else {
                        // iPhone 竖屏：封面按屏高缩放，小屏手机给歌词留出空间，
                        // 避免固定 220 把歌词区挤扁、当前行无法居中。
                        VStack(spacing: 14) {
                            topBar(track: track)
                            ArtworkView(track: track,
                                        size: min(220, geo.size.height * 0.26))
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
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .onAppear { refreshBackgroundCache() }
        .onChange(of: player.currentTrack?.id) { _ in refreshBackgroundCache() }
        .sheet(isPresented: $showQueue) {
            QueueView()
                .environmentObject(player)
        }
    }

    /// 仅在切歌时解码一次本地封面作背景，之后复用缓存图。
    private func refreshBackgroundCache() {
        guard let track = player.currentTrack,
              let localURL = track.localArtworkURL else {
            cachedBackgroundImage = nil
            cachedBackgroundKey = nil
            return
        }
        if cachedBackgroundKey == localURL.path, cachedBackgroundImage != nil {
            return
        }
        cachedBackgroundKey = localURL.path
        cachedBackgroundImage = UIImage(contentsOfFile: localURL.path)
    }

    // MARK: - Background (blurred artwork + dark overlay)

    private var background: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let track = player.currentTrack {
                if let image = cachedBackgroundImage {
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
                Button("歌词偏移重置") { player.resetLyricOffset() }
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
        VStack(spacing: 8) {
            if player.isPreviewPlayback {
                // 试听片段从中段截取，与全曲歌词对不上，明确提示且不做假同步
                Text("试听片段，歌词无法同步对齐")
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.85))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.pink.opacity(0.45)))
            }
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
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// 滚动到当前行并居中。index=-1（前奏/试听）滚到第 0 行；
    /// 非动画版延后一帧执行，等布局完成后再滚，避免 onAppear 时滚不到位。
    private func scrollToCurrent(proxy: ScrollViewProxy, animated: Bool) {
        guard !player.lyrics.isEmpty else { return }
        let target = max(0, player.currentLyricIndex)
        if animated {
            withAnimation(.easeInOut(duration: scrollAnimationDuration)) {
                proxy.scrollTo(target, anchor: .center)
            }
        } else {
            DispatchQueue.main.async {
                proxy.scrollTo(target, anchor: .center)
            }
        }
    }

    /// 滚动动画时长：按当前行与下一行间隔估算，
    /// min(0.3, 行间隔*0.8)，下限 0.12 避免快歌时瞬间跳变。
    private var scrollAnimationDuration: Double {
        let index = player.currentLyricIndex
        guard index >= 0, index + 1 < player.lyrics.count else { return 0.25 }
        let interval = player.lyrics[index + 1].time - player.lyrics[index].time
        guard interval > 0 else { return 0.25 }
        return min(0.3, max(0.12, interval * 0.8))
    }

    private func scrollingLyrics(karaoke: Bool) -> some View {
        // GeometryReader 取歌词视口高，上下 padding = H/2 - 行半高，
        // 保证第一行/最后一行也能滚到正中央（旧固定 60 做不到）。
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 18) {
                        // 当前行下标只算一次，不在每行重复读取
                        let currentIndex = player.currentLyricIndex
                        ForEach(Array(player.lyrics.enumerated()), id: \.offset) { index, line in
                            let isCurrent = index == currentIndex
                            Text(line.text.isEmpty ? "♪" : line.text)
                                .font(.system(size: isCurrent ? 30 : 21,
                                              weight: isCurrent ? .bold : .regular))
                                .foregroundColor(isCurrent ? .white : .white.opacity(0.45))
                                .padding(.horizontal, karaoke && isCurrent ? 12 : 0)
                                .padding(.vertical, karaoke && isCurrent ? 6 : 0)
                                .background(
                                    RoundedRectangle(cornerRadius: 10)
                                        .fill(karaoke && isCurrent ? Color.pink.opacity(0.55) : Color.clear)
                                )
                                .scaleEffect(isCurrent ? 1.02 : 1.0, anchor: .leading)
                                .animation(.easeInOut(duration: 0.25), value: currentIndex)
                                // 固定最小行高：当前行字号变大时不撑高整列、防跳变
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .id(index)
                                .onTapGesture {
                                    // 试听片段与全曲时间轴不对齐，点行跳转无意义
                                    if !player.isPreviewPlayback {
                                        player.seek(to: max(0, line.time - player.lyricOffset))
                                    }
                                }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, max(60, geo.size.height / 2 - 22))
                }
                .onAppear { scrollToCurrent(proxy: proxy, animated: false) }
                .onChange(of: player.currentLyricIndex) { _ in
                    scrollToCurrent(proxy: proxy, animated: true)
                }
                .onChange(of: player.lyrics.count) { _ in
                    scrollToCurrent(proxy: proxy, animated: false)
                }
                .onChange(of: settings.lyricsTheme) { _ in
                    scrollToCurrent(proxy: proxy, animated: false)
                }
                .onChange(of: geo.size.height) { _ in
                    // 旋转/分屏改变视口高后重新居中当前行
                    scrollToCurrent(proxy: proxy, animated: false)
                }
            }
        }
    }

    private var focusLyrics: some View {
        // 三行固定高度槽位：上一行/当前行/下一行各占固定高度，
        // 长句靠 lineLimit + 缩小字号适配，切换时不上下跳动。
        VStack(spacing: 22) {
            Spacer()
            let idx = player.currentLyricIndex
            let count = player.lyrics.count
            Text(idx > 0 && idx <= count ? player.lyrics[idx - 1].text : " ")
                .font(.title3)
                .foregroundColor(.white.opacity(0.4))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity, minHeight: 56, maxHeight: 56)
            Text(idx >= 0 && idx < count ? player.lyrics[idx].text : "♪")
                .font(.system(size: 40, weight: .bold))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity, minHeight: 132, maxHeight: 132)
                .animation(.easeInOut(duration: 0.25), value: idx)
            Text(idx + 1 >= 0 && idx + 1 < count ? player.lyrics[idx + 1].text : " ")
                .font(.title3)
                .foregroundColor(.white.opacity(0.55))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity, minHeight: 56, maxHeight: 56)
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
                    player.toggleShuffle()
                } label: {
                    Image(systemName: "shuffle")
                        .foregroundColor(player.shuffle ? .pink : .white.opacity(0.7))
                }
                // FM 按推歌顺序播，随机/循环禁用，UI 与行为一致
                .disabled(player.isFMMode)
                .opacity(player.isFMMode ? 0.35 : 1)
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
                .disabled(player.isFMMode)
                .opacity(player.isFMMode ? 0.35 : 1)
            }

            if player.isFMMode {
                HStack(spacing: 8) {
                    Image(systemName: "radio")
                    Text("私人 FM · 点下一首跳过（暂不支持「不喜欢」反馈）")
                        .lineLimit(1)
                    Spacer()
                    Button("退出 FM") {
                        player.stopFM()
                    }
                    .font(.caption.bold())
                }
                .font(.caption)
                .foregroundColor(.white.opacity(0.9))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color.pink.opacity(0.45)))
            }

            HStack(spacing: 16) {
                Text("倍速 \(String(format: "%.2g", player.rate))x · \(player.repeatMode.rawValue)")
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.65))
                    .lineLimit(1)
                Spacer()
                sleepTimerMenu
                AirPlayRoutePickerView()
                    .frame(width: 28, height: 28)
                    .accessibilityLabel("AirPlay 输出设备")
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

    /// 睡眠定时入口：15/30/45/60 分钟、播完本曲停止、关闭；
    /// 启用后显示剩余时间。
    private var sleepTimerMenu: some View {
        Menu {
            Button {
                player.clearSleepTimer()
            } label: {
                Label("关闭", systemImage: player.sleepTimerMinutes == 0
                      ? "checkmark" : "moon.zzz")
            }
            ForEach([15, 30, 45, 60], id: \.self) { minutes in
                Button {
                    player.setSleepTimer(minutes: minutes)
                } label: {
                    Label("\(minutes) 分钟后停止",
                          systemImage: player.sleepTimerMinutes == minutes
                          ? "checkmark" : "timer")
                }
            }
            Button {
                player.setSleepStopAfterCurrent()
            } label: {
                Label("播完本曲停止",
                      systemImage: player.sleepStopAfterCurrent
                      ? "checkmark" : "moon")
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "moon.zzz")
                if player.sleepStopAfterCurrent {
                    Text("播完停止")
                } else if player.sleepRemainingSeconds > 0 {
                    Text(formatTime(Double(player.sleepRemainingSeconds)))
                }
            }
            .font(.caption)
            .foregroundColor(player.sleepTimerMinutes != 0
                             ? .pink : .white.opacity(0.85))
        }
        .accessibilityLabel("睡眠定时")
    }
}

struct QueueView: View {
    @EnvironmentObject var player: PlayerManager
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClear = false

    var body: some View {
        NavigationView {
            List {
                if player.isFMMode {
                    Section {
                        Label("私人 FM 模式：接近队尾自动补歌，点下一首跳过。暂不支持「不喜欢」反馈。",
                              systemImage: "radio")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Button("退出私人 FM（当前歌曲继续播）",
                               role: .destructive) {
                            player.stopFM()
                        }
                    }
                }
                if player.queue.isEmpty {
                    Section {
                        Text("队列是空的。在歌曲列表里长按歌曲可「下一首播放」或「添加到队列」。")
                            .foregroundColor(.secondary)
                    }
                } else {
                    Section {
                        ForEach(Array(player.queue.enumerated()),
                                id: \.offset) { index, track in
                            HStack(spacing: 12) {
                                ArtworkView(track: track, size: 44)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(track.title)
                                        .lineLimit(1)
                                        .foregroundColor(index == player.currentIndex
                                                         ? .pink : .primary)
                                    Text(track.artist)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if index == player.currentIndex {
                                    Image(systemName: player.isPlaying
                                          ? "speaker.wave.2.fill" : "pause.fill")
                                        .foregroundColor(.pink)
                                }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                player.playQueueIndex(index)
                                dismiss()
                            }
                        }
                        .onDelete { offsets in
                            player.removeQueueItems(at: offsets)
                        }
                        .onMove { source, destination in
                            player.moveQueueItems(from: source,
                                                  to: destination)
                        }
                    } header: {
                        Text("共 \(player.queue.count) 首 · 左滑删除，点「编辑」拖动排序")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("播放队列")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    EditButton()
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    HStack(spacing: 16) {
                        Button("清空") {
                            confirmClear = true
                        }
                        .disabled(player.queue.count <= 1)
                        Button("完成") { dismiss() }
                    }
                }
            }
            .confirmationDialog("清空播放队列？将保留正在播放的这一首。",
                                isPresented: $confirmClear,
                                titleVisibility: .visible) {
                Button("清空（保留当前歌曲）", role: .destructive) {
                    player.clearQueue(keepCurrent: true)
                }
                Button("取消", role: .cancel) {}
            }
        }
        .navigationViewStyle(.stack)
    }
}
