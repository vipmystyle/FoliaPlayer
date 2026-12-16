import SwiftUI
import AVKit

// MARK: - 网易云发现：每日推荐 / 私人 FM
//
// 本版先行网易云（复用已登录 weapi 会话）。QQ / 酷狗的推荐接口
// 未核实，不猜接口、不做假入口，后续核实后再加。
// 未登录时引导扫码；接口失败时如实提示并可重试。

struct NetEaseDailyRecommendView: View {
    /// 登录态存 State 并在 onAppear 刷新：从扫码页返回后能立刻切换，
    /// 不靠 body 求值时读静态值（那不会触发刷新）。
    @State private var isLoggedIn = NetEaseService.isLoggedIn

    var body: some View {
        Group {
            if isLoggedIn {
                AsyncTrackListView(
                    title: "每日推荐",
                    headerText: "网易云按你的听歌口味每天更新。点歌按账号权益播放，无权益时自动降档或跨平台匹配。"
                ) {
                    try await NetEaseService.dailyRecommendSongs()
                }
            } else {
                discoverLoginGuide(
                    title: "每日推荐",
                    detail: "每日推荐需要登录网易云账号。扫码登录后，这里会出现专属于你的每日推荐歌曲。"
                )
            }
        }
        .onAppear { isLoggedIn = NetEaseService.isLoggedIn }
    }
}

struct NetEaseFMView: View {
    @EnvironmentObject var player: PlayerManager
    @State private var isStarting = false
    @State private var errorText: String?
    @State private var isLoggedIn = NetEaseService.isLoggedIn
    /// FM 启动任务：页面消失时取消，返回后校验仍在页面才开播，
    /// 避免用户已离开还被 FM 劫持播放。
    @State private var startTask: Task<Void, Never>?
    @State private var isVisible = false

    var body: some View {
        List {
            if !isLoggedIn {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("私人 FM 需要登录网易云账号。扫码登录后，FM 会按你的口味一直推歌，听到队尾自动补新歌。")
                            .font(.subheadline)
                        NavigationLink(destination: NetEaseView()) {
                            Label("去扫码登录网易云", systemImage: "qrcode")
                        }
                    }
                    .padding(.vertical, 4)
                }
            } else {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("私人 FM")
                            .font(.headline)
                        Text("按你的听歌口味一直推歌，接近队尾自动补新歌。不想听的点「跳过」换下一首。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Text("说明：暂不支持「不喜欢」反馈（接口未核实，不做假按钮）；跳过只换歌，不会把反馈发给网易云。")
                            .font(.caption)
                            .foregroundColor(.orange)
                    }
                    .padding(.vertical, 4)
                    if player.isFMMode {
                        if let track = player.currentTrack {
                            HStack(spacing: 12) {
                                ArtworkView(track: track, size: 52)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(track.title).lineLimit(1)
                                    Text(track.artist)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: player.isPlaying
                                      ? "speaker.wave.2.fill" : "pause.fill")
                                    .foregroundColor(.pink)
                            }
                        }
                        Button {
                            player.next()
                        } label: {
                            Label("跳过，换下一首", systemImage: "forward.fill")
                        }
                        Button(role: .destructive) {
                            player.stopFM()
                        } label: {
                            Label("退出私人 FM（当前歌曲继续播）",
                                  systemImage: "stop.circle")
                        }
                    } else {
                        Button {
                            startFM()
                        } label: {
                            Label(isStarting ? "正在获取 FM 歌曲…" : "开始私人 FM",
                                  systemImage: "radio")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isStarting)
                    }
                    if let errorText = errorText {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(errorText)
                                .font(.subheadline)
                                .foregroundColor(.orange)
                            Button("重试") { startFM() }
                                .buttonStyle(.bordered)
                                .disabled(isStarting)
                        }
                    }
                }
                if player.isFMMode {
                    Section("接下来") {
                        let upcoming = upcomingTracks
                        if upcoming.isEmpty {
                            Text("正在为你找下一首…")
                                .foregroundColor(.secondary)
                        } else {
                            ForEach(Array(upcoming.enumerated()),
                                    id: \.offset) { offset, track in
                                HStack(spacing: 12) {
                                    ArtworkView(track: track, size: 44)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(track.title).lineLimit(1)
                                        Text(track.artist)
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    // 在 FM 队列内点跳，不退出 FM
                                    player.playQueueIndex(
                                        player.currentIndex + 1 + offset)
                                }
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("私人 FM")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            isVisible = true
            isLoggedIn = NetEaseService.isLoggedIn
        }
        .onDisappear {
            isVisible = false
            startTask?.cancel()
            startTask = nil
            isStarting = false
        }
    }

    private var upcomingTracks: [Track] {
        guard player.currentIndex >= 0,
              player.currentIndex + 1 < player.queue.count else {
            return []
        }
        return Array(player.queue[(player.currentIndex + 1)...])
    }

    private func startFM() {
        guard !isStarting else { return }
        isStarting = true
        errorText = nil
        startTask?.cancel()
        startTask = Task {
            do {
                let tracks = try await NetEaseService.personalFMSongs()
                if Task.isCancelled { return }
                await MainActor.run {
                    // 页面已消失（或任务被取消）时不开播，不劫持播放
                    guard isVisible else { return }
                    isStarting = false
                    if tracks.isEmpty {
                        errorText = "私人 FM 暂时没有返回歌曲，请稍后重试。"
                    } else {
                        player.startFM(tracks: tracks) {
                            try await NetEaseService.personalFMSongs()
                        }
                    }
                }
            } catch {
                if Task.isCancelled { return }
                await MainActor.run {
                    guard isVisible else { return }
                    isStarting = false
                    errorText = "私人 FM 获取失败：\(error.localizedDescription)"
                }
            }
        }
    }
}

/// 未登录引导（每日推荐等需要登录的发现页共用）。
private func discoverLoginGuide(title: String, detail: String) -> some View {
    VStack(spacing: 14) {
        Image(systemName: "qrcode")
            .font(.system(size: 44))
            .foregroundColor(.secondary)
        Text(detail)
            .font(.subheadline)
            .foregroundColor(.secondary)
            .multilineTextAlignment(.center)
        NavigationLink(destination: NetEaseView()) {
            Label("去扫码登录网易云", systemImage: "qrcode")
        }
        .buttonStyle(.borderedProminent)
        Text("登录信息只保存在这台设备的钥匙串里，不收集任何个人信息。")
            .font(.caption)
            .foregroundColor(.secondary)
            .multilineTextAlignment(.center)
    }
    .padding()
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .navigationTitle(title)
    .navigationBarTitleDisplayMode(.inline)
}

// MARK: - AirPlay 路由选择器

/// 系统 AirPlay / 输出设备选择器（AVRoutePickerView 包装）。
struct AirPlayRoutePickerView: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = .white
        picker.activeTintColor = .systemPink
        picker.prioritizesVideoDevices = false
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

// MARK: - 歌曲长按菜单

/// 歌曲行长按菜单内容：下一首播放 / 添加到队列 / 收藏 / 分享。
/// 分享只分享歌名歌手与原平台链接，不分享会过期的播放地址。
struct TrackMenuContent: View {
    @EnvironmentObject var player: PlayerManager
    @EnvironmentObject var library: LibraryStore
    var track: Track
    var onShare: () -> Void

    var body: some View {
        Button {
            player.insertNext(track)
        } label: {
            Label("下一首播放", systemImage: "text.insert")
        }
        Button {
            player.appendToQueue(track)
        } label: {
            Label("添加到队列", systemImage: "text.append")
        }
        Button {
            library.toggleFavorite(track)
        } label: {
            Label(library.isFavorite(track) ? "取消收藏" : "收藏",
                  systemImage: library.isFavorite(track) ? "heart.slash" : "heart")
        }
        Button {
            onShare()
        } label: {
            Label("分享", systemImage: "square.and.arrow.up")
        }
    }
}

/// 分享内容：歌名 - 歌手（来源），有原平台链接时附链接。
func trackShareItems(_ track: Track) -> [Any] {
    var text = "\(track.title) - \(track.artist)（\(track.sourceLabel)）"
    if let external = track.externalURL, !external.isEmpty {
        text += "\n\(external)"
        if let url = URL(string: external) {
            return [text, url]
        }
    }
    return [text]
}
