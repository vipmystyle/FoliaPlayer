import SwiftUI

struct NowPlayingView: View {
    @EnvironmentObject var player: PlayerManager
    @EnvironmentObject var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var settings = AppSettings.shared
    @State private var showQueue = false
    @State private var scrubbing = false
    @State private var scrubValue: Double = 0
    /// 本地封面背景缓存：避免 background 每帧 UIImage(contentsOfFile:) 重复解码
    @State private var cachedBackgroundImage: UIImage? = nil
    @State private var cachedBackgroundKey: String? = nil
    /// 逐字着色的时间锚点：PlayerManager 的 preciseTime 是 private，
    /// 对外 currentTime 节流到 0.25 秒发布一次。每次发布时记下
    /// (播放位置, 墙钟)，帧间按倍速插值外推，得到平滑的逐字进度；
    /// 外推钳制在 currentTime + 0.35 秒内，缓冲卡顿时不跑过头。
    @State private var anchorPlayerTime: Double = 0
    @State private var anchorWallDate: Date? = nil
    /// 平台红心状态：出现 / 切歌时用 PlatformWriteActions
    /// .knownLikedState(track) 初始化（本 App 内确认过的记录）；
    /// nil = 还不知道，显示空心，点按后以 toggleLike 返回的
    /// 实际状态为准，不假装。用户在平台 App 里改过红心时记录
    /// 可能过期，下一次切换会以平台返回结果校正。
    @State private var platformLiked: Bool? = nil
    @State private var platformLikeBusy = false
    @State private var likeErrorText: String? = nil

    var body: some View {
        // 根因修复：旧版 background 的 scaledToFill 图片未限尺寸，
        // 在 ZStack 里把整个容器撑到图片原始尺寸（远超屏宽），
        // GeometryReader 因此误判为宽屏、套用双栏，返回按钮被挤出屏外。
        // 现在 GeometryReader 只取安全区尺寸，背景图被钳制在屏幕尺寸内，
        // 内容再显式 frame 到 geo 尺寸，任何子视图都撑不宽容器。
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                background
                content(geo: geo)
                    .frame(width: geo.size.width, height: geo.size.height)
                closeButton
                    .padding(.leading, 12)
                    .padding(.top, 6)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .onAppear {
            refreshBackgroundCache()
            resetTimeAnchor()
            syncPlatformLiked()
        }
        .onChange(of: player.currentTrack?.id) { _ in
            refreshBackgroundCache()
            resetTimeAnchor()
            // 平台红心状态按曲目隔离，切歌时按新曲的已知记录同步
            // （进行中的请求结果回来时按 track.id 校验，不串到新歌）
            syncPlatformLiked()
            likeErrorText = nil
        }
        .onChange(of: player.currentTime) { _ in resetTimeAnchor() }
        .onChange(of: player.isPlaying) { _ in resetTimeAnchor() }
        .onChange(of: player.rate) { _ in resetTimeAnchor() }
        .alert("操作失败",
               isPresented: Binding(
                   get: { likeErrorText != nil },
                   set: { if !$0 { likeErrorText = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(likeErrorText ?? "")
        }
        .sheet(isPresented: $showQueue) {
            QueueView()
                .environmentObject(player)
        }
    }

    /// 常驻关闭按钮：独立 overlay 在安全区左上角，
    /// 不依赖各布局分支，竖屏/横屏/iPad 都可见可点（44pt 点击区）。
    private var closeButton: some View {
        Button {
            dismiss()
        } label: {
            Image(systemName: "chevron.down")
                .font(.body.bold())
                .foregroundColor(.white)
                .frame(width: 44, height: 44)
                .background(Circle().fill(Color.black.opacity(0.35)))
                .contentShape(Circle())
        }
        .accessibilityLabel("关闭播放页")
    }

    @ViewBuilder
    private func content(geo: GeometryProxy) -> some View {
        if let track = player.currentTrack {
            if geo.size.width >= 700 && geo.size.height >= 500 {
                // 宽屏（iPad / 分屏足够宽高）：左封面控制，右歌词。
                // 双条件断点：iPhone 横屏宽 852 但高仅约 393，不进此分支。
                // 左栏宽随屏宽缩放，封面按剩余高度缩放，底部控制不被裁。
                HStack(alignment: .top, spacing: 24) {
                    VStack(spacing: 14) {
                        topBar(track: track)
                        ArtworkView(track: track,
                                    size: min(320,
                                              geo.size.width * 0.38,
                                              max(120, geo.size.height - 440)))
                        titleBlock(track: track)
                        controls()
                    }
                    .frame(width: min(380, geo.size.width * 0.44))
                    lyricsArea
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
                .frame(width: geo.size.width, height: geo.size.height)
            } else if geo.size.width > geo.size.height {
                // iPhone 横屏：双栏，左控制列宽按比例，右歌词；
                // 不放封面，高度只给标题+控制，底部行不贴边出界。
                HStack(alignment: .top, spacing: 20) {
                    VStack(spacing: 10) {
                        topBar(track: track)
                        titleBlock(track: track)
                        Spacer(minLength: 0)
                        controls(compact: true)
                    }
                    .frame(width: min(400, geo.size.width * 0.46),
                           height: geo.size.height - 20)
                    lyricsArea
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .frame(width: geo.size.width, height: geo.size.height)
            } else {
                // 竖屏单栏：封面按屏高/屏宽双限缩放，歌词占剩余高度，
                // 全部在安全区内，长标题截断不撑宽。
                VStack(spacing: 12) {
                    topBar(track: track)
                    ArtworkView(track: track,
                                size: max(80, min(220,
                                          geo.size.height * 0.24,
                                          geo.size.width - 96)))
                    titleBlock(track: track)
                    lyricsArea
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    controls()
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 10)
                .frame(width: geo.size.width, height: geo.size.height)
            }
        } else {
            VStack(spacing: 16) {
                Text("暂无播放")
                    .foregroundColor(.white)
            }
            .frame(width: geo.size.width, height: geo.size.height)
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
        // 背景图必须钳制在屏幕尺寸内：GeometryReader(ignoresSafeArea)
        // 给出全屏尺寸，图片显式 frame 到该尺寸并 clipped，
        // scaledToFill 的溢出部分只裁剪、绝不撑大布局容器。
        GeometryReader { geo in
            ZStack {
                Color.black
                if let track = player.currentTrack {
                    if let image = cachedBackgroundImage {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geo.size.width, height: geo.size.height)
                            .clipped()
                            .blur(radius: 60)
                            .opacity(0.75)
                    } else if let urlString = track.artworkURL,
                              let url = URL(string: urlString) {
                        AsyncImage(url: url) { phase in
                            if let image = phase.image {
                                image.resizable().scaledToFill()
                            } else {
                                Color.purple
                            }
                        }
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .blur(radius: 60)
                        .opacity(0.75)
                    }
                }
                Color.black.opacity(0.45)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .ignoresSafeArea()
    }

    // MARK: - Pieces

    private func topBar(track: Track) -> some View {
        // 关闭按钮是独立 overlay（左上角），这里预留其位置，
        // 来源标签居中截断，菜单固定 44pt 点击区。
        HStack(spacing: 8) {
            Spacer(minLength: 52)
            Text(track.sourceLabel)
                .font(.caption)
                .foregroundColor(.white.opacity(0.8))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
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
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("播放页菜单")
        }
        .frame(height: 44)
        // 顶栏下拉关闭（与关闭按钮并存，fullScreenCover 无系统下滑手势）
        .gesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    if value.translation.height > 70 {
                        dismiss()
                    }
                }
        )
    }

    private func titleBlock(track: Track) -> some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text(track.isLiveStream
                     ? (player.liveStreamTitle ?? track.title) : track.title)
                    .font(.title2).bold()
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(track.isLiveStream
                     ? "🔴 直播 · \(track.title)" : track.artist)
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.75))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(-1)
            // 平台红心（写回网易云 / QQ 音乐账号）：仅平台支持写入时显示，
            // 与本地收藏的实心/空心爱心用圆圈款区分
            if PlatformWriteActions.canWrite(track: track) {
                Button {
                    togglePlatformLike(track: track)
                } label: {
                    Image(systemName: platformLiked == true
                          ? "heart.circle.fill" : "heart.circle")
                        .font(.title3)
                        .foregroundColor(platformLiked == true ? .red : .white)
                        .opacity(platformLikeBusy ? 0.4 : 1)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .disabled(platformLikeBusy)
                .accessibilityLabel(platformLiked == true
                                    ? "取消平台红心" : "平台红心")
            }
            Button {
                library.toggleFavorite(track)
            } label: {
                Image(systemName: library.isFavorite(track) ? "heart.fill" : "heart")
                    .font(.title3)
                    .foregroundColor(library.isFavorite(track) ? .pink : .white)
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("本地收藏")
        }
    }

    /// 平台红心初始态同步：取本 App 已知的红心记录，
    /// 未知（nil）显示空心，不猜测平台上的实际状态。
    private func syncPlatformLiked() {
        if let track = player.currentTrack {
            platformLiked = PlatformWriteActions.knownLikedState(track)
        } else {
            platformLiked = nil
        }
    }

    /// 平台红心切换：结果以 toggleLike 返回的实际状态为准；
    /// 失败弹提示且不改图标，不假装成功。
    private func togglePlatformLike(track: Track) {
        guard !platformLikeBusy else { return }
        platformLikeBusy = true
        Task {
            do {
                let liked = try await PlatformWriteActions.toggleLike(track: track)
                await MainActor.run {
                    platformLikeBusy = false
                    if player.currentTrack?.id == track.id {
                        platformLiked = liked
                    }
                }
            } catch {
                await MainActor.run {
                    platformLikeBusy = false
                    if player.currentTrack?.id == track.id {
                        likeErrorText = "平台红心操作失败："
                            + PlatformWriteActions.failureMessage(
                                error, definiteText: "可以稍后再试。")
                    }
                }
            }
        }
    }

    // MARK: - 逐字着色

    private func resetTimeAnchor() {
        anchorPlayerTime = player.currentTime
        anchorWallDate = Date()
    }

    /// 逐字着色用的歌词时间轴位置：锚点插值 + 歌词偏移
    /// （与 PlayerManager 行索引的 preciseTime + lyricOffset 口径一致；
    /// preciseTime 不可达，插值精度约一帧，锚点每 0.25 秒校正一次）。
    private func estimatedLyricTime(now: Date) -> Double {
        var estimate = player.currentTime
        if player.isPlaying, let anchorWallDate = anchorWallDate {
            estimate = anchorPlayerTime
                + now.timeIntervalSince(anchorWallDate) * Double(player.rate)
            // 卡顿时 currentTime 不再前进，钳制外推上限防着色跑过头；
            // 下限钳到 currentTime，防锚点重置瞬间着色短暂倒退
            estimate = min(estimate, player.currentTime + 0.35)
            estimate = max(estimate, player.currentTime)
        }
        return estimate + player.lyricOffset
    }

    /// 当前行文本：有逐字数据且非试听时逐字着色，否则整行文本。
    /// TimelineView 只包当前行、30fps 上限、暂停时停帧，
    /// 不让整列歌词跟着每帧重绘。
    @ViewBuilder
    private func currentLineText(line: LyricLine,
                                 unsungOpacity: Double) -> some View {
        if line.words.isEmpty || player.isPreviewPlayback {
            Text(line.text.isEmpty ? "♪" : line.text)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0,
                                    paused: !player.isPlaying)) { context in
                wordColoredText(line: line,
                                at: estimatedLyricTime(now: context.date),
                                unsungOpacity: unsungOpacity)
            }
        }
    }

    /// 逐字三态着色（参考原版 Folia folia-major 的 GlowWord
    /// waiting/active/passed 思路与参数，AGPL-3.0，适配为 Swift 实现）：
    /// 已唱全白、未唱低透明、当前字提前 80ms 进入 active 并以
    /// smoothstep 曲线渐亮，带轻微辉光感（整行 shadow 见滚动歌词）。
    private func wordColoredText(line: LyricLine, at time: Double,
                                 unsungOpacity: Double) -> Text {
        var result = Text("")
        for word in line.words {
            let opacity: Double
            let lookahead = 0.08
            if time >= word.end {
                opacity = 1
            } else if time <= word.start - lookahead {
                opacity = unsungOpacity
            } else {
                let span = max(word.end - (word.start - lookahead), 0.01)
                let raw = min(1, max(0, (time - (word.start - lookahead)) / span))
                let progress = raw * raw * (3 - 2 * raw)
                opacity = unsungOpacity + (1 - unsungOpacity) * progress
            }
            result = result + Text(word.text).foregroundColor(.white.opacity(opacity))
        }
        return result
    }

    private var lyricsArea: some View {
        VStack(spacing: 8) {
            if player.currentTrack?.isLiveStream == true {
                Text(player.liveStreamTitle == nil
                     ? "直播电台，等待当前曲目信息…"
                     : "直播歌词近似匹配，不做逐字同步")
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundColor(.white.opacity(0.85))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.red.opacity(0.45)))
            }
            if player.isPreviewPlayback {
                // 试听片段从中段截取，与全曲歌词对不上，明确提示且不做假同步
                Text("试听片段，歌词无法同步对齐")
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundColor(.white.opacity(0.85))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.pink.opacity(0.45)))
            }
            Group {
                if player.lyrics.isEmpty {
                    VStack(spacing: 10) {
                        if player.isLoadingLyrics {
                            ProgressView()
                                .progressViewStyle(
                                    CircularProgressViewStyle(tint: .white))
                            Text("正在匹配歌词…")
                                .foregroundColor(.white.opacity(0.7))
                        } else {
                            Image(systemName: "text.quote")
                                .font(.system(size: 34))
                                .foregroundColor(.white.opacity(0.6))
                            Text("暂无同步歌词")
                                .foregroundColor(.white.opacity(0.7))
                            Text("已按歌名+歌手匹配过公开歌词库，这首暂时没有；本地歌曲可导入同名 .lrc 文件。")
                                .font(.caption)
                                .foregroundColor(.white.opacity(0.5))
                                .multilineTextAlignment(.center)
                        }
                    }
                    .padding(.horizontal, 24)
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
                            VStack(alignment: .leading, spacing: 4) {
                                Group {
                                    if isCurrent {
                                        // 当前行逐字着色（无逐字数据时整行）
                                        currentLineText(
                                            line: line,
                                            unsungOpacity: karaoke ? 0.4 : 0.5)
                                    } else {
                                        Text(line.text.isEmpty ? "♪" : line.text)
                                    }
                                }
                                .font(.system(size: isCurrent ? 30 : 21,
                                              weight: isCurrent ? .bold : .regular))
                                .foregroundColor(.white.opacity(
                                    isCurrent ? 1
                                        : max(0.22, 0.5 - Double(abs(index - currentIndex)) * 0.07)))
                                // Folia 式景深：离当前行越远越模糊/越小，
                                // 当前行带辉光；参数参考 folia-major（AGPL-3.0）
                                .blur(radius: {
                                    let distance = abs(index - currentIndex)
                                    return (isCurrent || distance > 4)
                                        ? 0 : Double(distance) * 0.55
                                }())
                                .shadow(color: isCurrent
                                        ? Color.pink.opacity(0.55) : .clear,
                                        radius: isCurrent ? 12 : 0)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                if isCurrent, let translation = line.translation,
                                   !translation.isEmpty {
                                    Text(translation)
                                        .font(.system(size: 15))
                                        .foregroundColor(.white.opacity(0.6))
                                }
                            }
                            .padding(.horizontal, karaoke && isCurrent ? 12 : 0)
                            .padding(.vertical, karaoke && isCurrent ? 6 : 0)
                            .background(
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(karaoke && isCurrent ? Color.pink.opacity(0.55) : Color.clear)
                            )
                            .scaleEffect(isCurrent ? 1.0 : 0.97, anchor: .leading)
                            .animation(.spring(response: 0.45,
                                               dampingFraction: 0.85),
                                       value: currentIndex)
                            // 固定最小行高：当前行字号变大时不撑高整列、防跳变
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .id(index)
                            .onTapGesture {
                                // 试听片段与全曲时间轴不对齐，点行跳转无意义
                                if !player.isPreviewPlayback,
                                   player.currentTrack?.isLiveStream != true {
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
        // 三行槽位按可用高度缩放（短屏/横屏不溢出重叠），
        // 长句靠 lineLimit + 缩小字号适配，切换时不上下跳动。
        GeometryReader { geo in
        let scale = min(1, max(0.45, geo.size.height / 320))
        VStack(spacing: 22 * scale) {
            Spacer()
            let idx = player.currentLyricIndex
            let count = player.lyrics.count
            Text(idx > 0 && idx <= count ? player.lyrics[idx - 1].text : " ")
                .font(.title3)
                .foregroundColor(.white.opacity(0.4))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity, minHeight: 56 * scale, maxHeight: 56 * scale)
            VStack(spacing: 6) {
                Group {
                    if idx >= 0 && idx < count {
                        // 当前行逐字着色（无逐字数据时整行）
                        currentLineText(line: player.lyrics[idx],
                                        unsungOpacity: 0.45)
                    } else {
                        Text("♪")
                    }
                }
                .font(.system(size: 40, weight: .bold))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .minimumScaleFactor(0.5)
                // 本曲有译文时预留固定高度槽位，无译文行用空格占位，
                // 避免译文忽有忽无导致上下行跳动
                if player.lyrics.contains(where: { $0.translation?.isEmpty == false }) {
                    Text(idx >= 0 && idx < count
                         ? (player.lyrics[idx].translation ?? " ") : " ")
                        .font(.title3)
                        .foregroundColor(.white.opacity(0.65))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                        .frame(maxWidth: .infinity, minHeight: 28 * scale, maxHeight: 28 * scale)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 132 * scale, maxHeight: 132 * scale)
            .animation(.easeInOut(duration: 0.25), value: idx)
            Text(idx + 1 >= 0 && idx + 1 < count ? player.lyrics[idx + 1].text : " ")
                .font(.title3)
                .foregroundColor(.white.opacity(0.55))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity, minHeight: 56 * scale, maxHeight: 56 * scale)
            Spacer()
        }
        .frame(width: geo.size.width, height: geo.size.height)
        .padding(.horizontal, 8)
        }
    }

    private func controls(compact: Bool = false) -> some View {
        VStack(spacing: compact ? 8 : 12) {
            if player.currentTrack?.isLiveStream == true {
                HStack(spacing: 8) {
                    Text("🔴 LIVE 直播")
                        .font(.caption).bold()
                        .foregroundColor(.red)
                    Text("已收听 \(formatTime(player.currentTime)) · 直播不可拖进度")
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.75))
                        .lineLimit(1)
                    Spacer()
                }
                .frame(height: 28)
            } else {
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
            }

            HStack(spacing: compact ? 20 : 24) {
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
                        .font(.system(size: compact ? 54 : 60))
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
                        .minimumScaleFactor(0.75)
                        .layoutPriority(-1)
                    Spacer(minLength: 4)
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

            HStack(spacing: 12) {
                Text("倍速 \(String(format: "%.2g", player.rate))x · \(player.repeatMode.rawValue)")
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.65))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .layoutPriority(-1)
                Spacer(minLength: 4)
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
