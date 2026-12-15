import Foundation
import Combine
import AVFoundation
import MediaPlayer
import UIKit

final class PlayerManager: NSObject, ObservableObject {
    @Published var queue: [Track] = []
    @Published var currentIndex: Int = -1
    @Published var isPlaying: Bool = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var rate: Float = 1.0
    @Published var shuffle: Bool = false
    @Published var repeatMode: RepeatMode = .all
    @Published var lyrics: [LyricLine] = [] {
        didSet { updateLyricIndex() }
    }
    /// 当前高亮歌词行（-1 = 前奏/无歌词/试听不做同步）。
    /// 缓存为存储属性：由 0.05 秒采样二分查找更新，仅变化时赋值，
    /// 避免旧计算属性在每次 View 求值时线性扫描并反复触发刷新。
    @Published private(set) var currentLyricIndex: Int = -1
    /// 当前实际播放的是否为试听片段（标记或启发式判定），
    /// 试听时关闭同步高亮并在播放页提示。
    @Published private(set) var isPreviewPlayback: Bool = false
    /// 歌词偏移（秒，正数提前）。用户手动调整时按 track.id 持久化为每曲覆盖；
    /// 切歌时由 beginPlayback/扶正处加载「每曲覆盖 ?? 全局默认(+0.1)」。
    @Published var lyricOffset: Double = 0.1 {
        didSet {
            if !suppressOffsetPersist, let track = currentTrack {
                AppSettings.shared.setLyricOffsetOverride(lyricOffset, forTrackID: track.id)
            }
            updateLyricIndex()
        }
    }
    @Published var matchingTrackID: String? = nil
    @Published var matchErrorText: String? = nil
    /// 播放提示（如音质降档），几秒后自动消失
    @Published var playbackNotice: String? = nil
    @Published var sleepTimerMinutes: Int = 0

    private var noticeTask: Task<Void, Never>?
    private var sleepTask: Task<Void, Never>?
    private var resolveTask: Task<Void, Never>?
    // 淡入淡出
    private var fadePlayer: AVPlayer?
    private var fadeTimer: Timer?
    private var fadingToIndex: Int? = nil

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    /// 精确播放位置（0.05 秒采样），供歌词索引与淡入淡出判定；
    /// 对外发布的 currentTime 做节流，避免每帧刷新整个播放页。
    private var preciseTime: Double = 0
    /// 程序化加载偏移时不写每曲覆盖（否则全局默认会被固化成每曲值）
    private var suppressOffsetPersist = false
    /// 本曲是否已尝试过淡入淡出，防止失败后每个采样点重试（重试风暴）
    private var crossfadeAttemptedForCurrent = false
    /// repeat 关闭且播到队尾自然结束，点播放应从头重播
    private var didFinishPlayback = false
    private var wasPlayingBeforeInterruption = false
    /// 本地封面缓存，避免 updateNowPlaying 反复解码同一文件
    private var artworkCache: [String: UIImage] = [:]
    private var lyricsTask: Task<Void, Never>?
    private var matchTask: Task<Void, Never>?

    var currentTrack: Track? {
        guard queue.indices.contains(currentIndex) else { return nil }
        return queue[currentIndex]
    }

    /// 按精确位置二分查找当前歌词行，仅变化时赋值（减少无效刷新）。
    /// 试听片段与全曲时间轴对不上，恒为 -1，不做假同步。
    private func updateLyricIndex() {
        var index = -1
        if !isPreviewPlayback, !lyrics.isEmpty {
            let t = preciseTime + lyricOffset
            var low = 0
            var high = lyrics.count
            while low < high {
                let mid = (low + high) / 2
                if lyrics[mid].time <= t {
                    low = mid + 1
                } else {
                    high = mid
                }
            }
            index = low - 1
        }
        if index != currentLyricIndex {
            currentLyricIndex = index
        }
    }

    /// 切歌时加载偏移：每曲覆盖优先，否则全局默认（默认 +0.1 秒提前量）。
    private func loadLyricOffset(for track: Track) {
        suppressOffsetPersist = true
        lyricOffset = AppSettings.shared.effectiveLyricOffset(forTrackID: track.id)
        suppressOffsetPersist = false
    }

    /// 清除本曲偏移覆盖，回到全局默认。
    func resetLyricOffset() {
        if let track = currentTrack {
            AppSettings.shared.clearLyricOffsetOverride(forTrackID: track.id)
        }
        suppressOffsetPersist = true
        lyricOffset = AppSettings.shared.defaultLyricOffset
        suppressOffsetPersist = false
    }

    /// 试听判定：显式标记优先；未标记来源（如 Spotify，待协调者补标记）
    /// 用启发式兜底——实际播放时长 ≤31 秒而曲目时长 >60 秒。
    private func refreshPreviewFlag(for track: Track, actualDuration: Double?) {
        var preview = track.isPreview || track.source == "apple" || track.source == "deezer"
        if !preview, let actual = actualDuration, actual > 0, actual <= 31,
           let full = track.duration, full > 60 {
            preview = true
        }
        if preview != isPreviewPlayback {
            isPreviewPlayback = preview
            updateLyricIndex()
        }
    }

    override init() {
        super.init()
        configureAudioSession()
        configureRemoteCommands()
        configureInterruptionHandling()
    }

    /// 音频中断（来电、闹钟等）：开始时暂停并同步 isPlaying，
    /// 结束且系统建议恢复、且中断前在播时自动续播。
    private func configureInterruptionHandling() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            guard let self = self,
                  let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
            if type == .began {
                self.wasPlayingBeforeInterruption = self.isPlaying
                self.player?.pause()
                self.fadePlayer?.pause()
                self.isPlaying = false
                self.updateNowPlaying()
            } else if type == .ended {
                let rawOptions = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
                if options.contains(.shouldResume), self.wasPlayingBeforeInterruption {
                    self.player?.rate = self.rate
                    if self.fadingToIndex != nil { self.fadePlayer?.rate = self.rate }
                    self.isPlaying = true
                    self.updateNowPlaying()
                }
                self.wasPlayingBeforeInterruption = false
            }
        }
    }

    private func configureAudioSession() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            print("Audio session error: \(error)")
        }
    }

    // MARK: - Playback

    func play(track: Track, in newQueue: [Track]) {
        queue = newQueue
        if let idx = newQueue.firstIndex(where: { $0.id == track.id }) {
            currentIndex = idx
        } else {
            queue = [track]
            currentIndex = 0
        }
        startCurrent()
    }

    func playQueueIndex(_ index: Int) {
        guard queue.indices.contains(index) else { return }
        currentIndex = index
        startCurrent()
    }

    private func startCurrent() {
        guard let track = currentTrack else { return }
        cancelCrossfade()
        // 取消上一首的解析/匹配任务，避免旧任务完成时清掉新曲目的指示
        resolveTask?.cancel()
        matchTask?.cancel()
        matchingTrackID = nil
        matchErrorText = nil
        // 先清旧歌词/进度，避免解析/匹配期间还显示上一首的歌词与时间
        lyricsTask?.cancel()
        lyrics = []
        preciseTime = 0
        currentTime = 0
        duration = track.duration ?? 0
        didFinishPlayback = false
        crossfadeAttemptedForCurrent = false
        loadLyricOffset(for: track)
        refreshPreviewFlag(for: track, actualDuration: nil)
        updateLyricIndex()
        if track.resolveKey != nil {
            resolveAndPlay(track)
            return
        }
        guard let url = track.playbackURL else {
            // 导入歌单 / Spotify / YouTube 等没有直链的曲目：跨平台匹配后播放。
            matchAndPlay(track)
            return
        }
        beginPlayback(track: track, url: url, headers: [:])
    }

    /// 平台曲目：按当前音质向平台现取播放地址；取不到（无权益等）走跨平台匹配兜底。
    private func resolveAndPlay(_ track: Track) {
        resolveTask?.cancel()
        matchingTrackID = track.id
        matchErrorText = nil
        isPlaying = false
        player?.pause()
        resolveTask = Task { [weak self] in
            let resolved = await PlatformPlaybackResolver.resolve(track)
            if Task.isCancelled { return }
            await MainActor.run {
                guard let self = self, self.currentTrack?.id == track.id else { return }
                self.matchingTrackID = nil
                if let resolved = resolved {
                    if let notice = resolved.notice {
                        self.showNotice(notice)
                    }
                    self.beginPlayback(track: track, url: resolved.url, headers: resolved.headers)
                } else {
                    self.showNotice("「\(track.title)」在原平台无播放权益，正在跨平台匹配…")
                    self.matchAndPlay(track)
                }
            }
        }
    }

    func showNotice(_ text: String) {
        playbackNotice = text
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            if Task.isCancelled { return }
            await MainActor.run { self?.playbackNotice = nil }
        }
    }

    func setSleepTimer(minutes: Int) {
        sleepTimerMinutes = minutes
        sleepTask?.cancel()
        guard minutes > 0 else { return }
        sleepTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(minutes) * 60 * 1_000_000_000)
            if Task.isCancelled { return }
            await MainActor.run {
                guard let self = self else { return }
                self.player?.pause()
                self.fadePlayer?.pause()
                self.isPlaying = false
                self.sleepTimerMinutes = 0
                self.showNotice("睡眠定时到，已停止播放")
                self.updateNowPlaying()
            }
        }
    }

    private func beginPlayback(track: Track, url: URL, headers: [String: String]) {
        matchErrorText = nil
        if let observer = timeObserver {
            player?.removeTimeObserver(observer)
            timeObserver = nil
        }
        if let observer = endObserver {
            NotificationCenter.default.removeObserver(observer)
            endObserver = nil
        }

        let item: AVPlayerItem
        if headers.isEmpty {
            item = AVPlayerItem(url: url)
        } else {
            let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
            item = AVPlayerItem(asset: asset)
        }
        if player == nil {
            player = AVPlayer(playerItem: item)
        } else {
            player?.replaceCurrentItem(with: item)
        }
        player?.volume = 1
        AudioEnhancer.apply(to: item)
        preciseTime = 0
        currentTime = 0
        duration = track.duration ?? 0
        didFinishPlayback = false
        crossfadeAttemptedForCurrent = false
        loadLyricOffset(for: track)
        refreshPreviewFlag(for: track, actualDuration: nil)
        updateLyricIndex()
        player?.rate = rate
        isPlaying = true

        attachObservers(item: item)
        loadLyrics(for: track)
        updateNowPlaying()
    }

    private func attachObservers(item: AVPlayerItem) {
        // 0.05 秒采样保证歌词高亮及时；currentTime 发布节流到 0.25 秒，
        // 歌词索引走 preciseTime，不受节流影响。
        timeObserver = player?.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.05, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            guard let self = self else { return }
            let seconds = CMTimeGetSeconds(time)
            guard seconds.isFinite else { return }
            self.preciseTime = seconds
            var publishedTime = false
            if abs(seconds - self.currentTime) >= 0.25 {
                self.currentTime = seconds
                publishedTime = true
            }
            if let item = self.player?.currentItem {
                let d = CMTimeGetSeconds(item.duration)
                if d.isFinite, d > 0 {
                    if abs(d - self.duration) > 0.5 { self.duration = d }
                    if let track = self.currentTrack {
                        self.refreshPreviewFlag(for: track, actualDuration: d)
                    }
                }
            }
            self.updateLyricIndex()
            if publishedTime { self.updateNowPlayingTime() }
            self.maybeStartCrossfade()
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            self?.handleTrackEnded()
        }
    }

    // MARK: - 切歌淡入淡出

    private func peekNextIndex() -> Int? {
        guard !queue.isEmpty, repeatMode != .one else { return nil }
        if shuffle {
            return nil // 随机模式不预淡入，避免与随机结果不一致
        }
        if currentIndex + 1 < queue.count { return currentIndex + 1 }
        if repeatMode == .all, queue.count > 1 { return 0 }
        return nil
    }

    private func maybeStartCrossfade() {
        let crossfade = AppSettings.shared.crossfadeSeconds
        guard crossfade >= 1, isPlaying, fadingToIndex == nil,
              !crossfadeAttemptedForCurrent,
              duration > crossfade + 2,
              duration - preciseTime <= crossfade,
              duration - preciseTime > 0.5,
              let nextIndex = peekNextIndex() else { return }
        let nextTrack = queue[nextIndex]
        fadingToIndex = nextIndex // 先占位，避免重复触发
        crossfadeAttemptedForCurrent = true // 本曲只尝试一次，失败也不重试
        Task { [weak self] in
            var url = nextTrack.playbackURL
            var headers: [String: String] = [:]
            if nextTrack.resolveKey != nil,
               let resolved = await PlatformPlaybackResolver.resolve(nextTrack) {
                url = resolved.url
                headers = resolved.headers
            }
            guard let self = self, let finalURL = url else {
                await MainActor.run { self?.fadingToIndex = nil }
                return
            }
            await MainActor.run {
                guard self.fadingToIndex == nextIndex, self.isPlaying else {
                    self.fadingToIndex = nil
                    return
                }
                let item: AVPlayerItem
                if headers.isEmpty {
                    item = AVPlayerItem(url: finalURL)
                } else {
                    let asset = AVURLAsset(url: finalURL,
                                           options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
                    item = AVPlayerItem(asset: asset)
                }
                AudioEnhancer.apply(to: item)
                let fade = AVPlayer(playerItem: item)
                fade.volume = 0
                fade.rate = self.rate
                self.fadePlayer = fade
                let total = max(0.5, self.duration - self.preciseTime)
                let start = Date()
                self.fadeTimer?.invalidate()
                // 加入 .common mode：滚动歌词时 Timer 也能继续走，不卡淡入淡出
                let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] timer in
                    guard let self = self, self.fadePlayer != nil else {
                        timer.invalidate()
                        return
                    }
                    let progress = min(1, Date().timeIntervalSince(start) / total)
                    self.player?.volume = Float(1 - progress)
                    self.fadePlayer?.volume = Float(progress)
                    if progress >= 1 { timer.invalidate() }
                }
                RunLoop.main.add(timer, forMode: .common)
                self.fadeTimer = timer
            }
        }
    }

    private func cancelCrossfade() {
        fadeTimer?.invalidate()
        fadeTimer = nil
        fadePlayer?.pause()
        fadePlayer = nil
        fadingToIndex = nil
        player?.volume = 1
    }

    private func matchAndPlay(_ track: Track) {
        matchTask?.cancel()
        matchingTrackID = track.id
        matchErrorText = nil
        isPlaying = false
        player?.pause()
        matchTask = Task { [weak self] in
            let matched = await CrossMatchService.match(track)
            if Task.isCancelled { return }
            await MainActor.run {
                guard let self = self, self.currentTrack?.id == track.id else { return }
                self.matchingTrackID = nil
                if let matched = matched {
                    if self.queue.indices.contains(self.currentIndex) {
                        self.queue[self.currentIndex] = matched
                    }
                    self.startCurrent()
                } else {
                    self.matchErrorText = "「\(track.title)」没能在 Apple / Audius 匹配到可播放版本，可点原平台链接打开，或导入本地文件。"
                }
            }
        }
    }

    func togglePlayPause() {
        // 解析/匹配期间 player 还是上一首，禁止播放避免串歌
        guard player != nil, matchingTrackID == nil else { return }
        if !isPlaying, didFinishPlayback {
            // repeat 关闭播完后点播放：回到开头重播
            didFinishPlayback = false
            seek(to: 0)
            player?.rate = rate
            isPlaying = true
            updateNowPlaying()
            return
        }
        if isPlaying {
            player?.pause()
            fadePlayer?.pause()
            isPlaying = false
        } else {
            player?.rate = rate
            if fadingToIndex != nil { fadePlayer?.rate = rate }
            isPlaying = true
        }
        updateNowPlaying()
    }

    func next(manual: Bool = true) {
        guard !queue.isEmpty else { return }
        if shuffle, queue.count > 1 {
            var nextIndex = currentIndex
            while nextIndex == currentIndex {
                nextIndex = Int.random(in: 0..<queue.count)
            }
            currentIndex = nextIndex
        } else if currentIndex + 1 < queue.count {
            currentIndex += 1
        } else if repeatMode == .all || manual {
            currentIndex = 0
        } else {
            isPlaying = false
            didFinishPlayback = true
            player?.pause()
            return
        }
        startCurrent()
    }

    func previous() {
        guard !queue.isEmpty else { return }
        if currentTime > 3 {
            seek(to: 0)
            return
        }
        currentIndex = currentIndex > 0 ? currentIndex - 1 : queue.count - 1
        startCurrent()
    }

    private func handleTrackEnded() {
        if let fadeIndex = fadingToIndex, let fade = fadePlayer,
           fade.currentItem?.status != .failed {
            // 淡入淡出完成：把副播放器扶正
            fadeTimer?.invalidate()
            fadeTimer = nil
            if let observer = timeObserver {
                player?.removeTimeObserver(observer)
                timeObserver = nil
            }
            if let observer = endObserver {
                NotificationCenter.default.removeObserver(observer)
                endObserver = nil
            }
            player = fade
            fadePlayer = nil
            fadingToIndex = nil
            player?.volume = 1
            currentIndex = fadeIndex
            didFinishPlayback = false
            crossfadeAttemptedForCurrent = false
            preciseTime = CMTimeGetSeconds(player?.currentTime() ?? .zero)
            if !preciseTime.isFinite { preciseTime = 0 }
            currentTime = preciseTime
            if let track = currentTrack, let item = player?.currentItem {
                duration = track.duration ?? duration
                loadLyricOffset(for: track)
                refreshPreviewFlag(for: track, actualDuration: nil)
                lyrics = []
                attachObservers(item: item)
                loadLyrics(for: track)
                updateLyricIndex()
                updateNowPlaying()
            }
            return
        }
        if fadingToIndex != nil {
            cancelCrossfade()
        }
        if repeatMode == .one {
            seek(to: 0)
            player?.rate = rate
            isPlaying = true
        } else {
            next(manual: false)
        }
    }

    func seek(to seconds: Double) {
        // 钳制到 [0, duration]，完成回调里再设进度，避免 UI 先跳过去又弹回
        var clamped = max(0, seconds)
        if duration > 0 { clamped = min(clamped, duration) }
        didFinishPlayback = false
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        guard let player = player else {
            preciseTime = clamped
            currentTime = clamped
            updateLyricIndex()
            return
        }
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            guard let self = self, finished else { return }
            self.preciseTime = clamped
            self.currentTime = clamped
            self.updateLyricIndex()
            self.updateNowPlaying()
        }
    }

    func setRate(_ newRate: Float) {
        rate = newRate
        if isPlaying {
            player?.rate = newRate
            if fadingToIndex != nil { fadePlayer?.rate = newRate }
        }
        updateNowPlaying()
    }

    func cycleRepeatMode() {
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
    }

    // MARK: - Lyrics

    private func loadLyrics(for track: Track) {
        lyrics = []
        lyricsTask?.cancel()
        if let name = track.lyricsFileName,
           let text = LibraryStore.readLyricsText(fileName: name) {
            let lines = LyricsParser.parse(text)
            if !lines.isEmpty {
                lyrics = lines
                return
            }
            // 本地 .lrc 解析为空（编码/格式问题）：继续走网络兜底，不直接放弃
        }
        lyricsTask = Task { [weak self] in
            let lines = await APIService.fetchLyrics(for: track)
            if Task.isCancelled { return }
            await MainActor.run {
                guard let self = self, self.currentTrack?.id == track.id else { return }
                self.lyrics = lines
            }
        }
    }

    // MARK: - Lock screen / remote commands

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            guard let self = self, !self.isPlaying else { return .success }
            self.togglePlayPause()
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            guard let self = self, self.isPlaying else { return .success }
            self.togglePlayPause()
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            self?.togglePlayPause()
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            self?.next()
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            self?.previous()
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self?.seek(to: event.positionTime)
            return .success
        }
    }

    private func updateNowPlaying() {
        guard let track = currentTrack else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(rate) : 0.0
        ]
        if let album = track.album {
            info[MPMediaItemPropertyAlbumTitle] = album
        }
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info

        if let localURL = track.localArtworkURL {
            if let cached = artworkCache[localURL.path] {
                setArtwork(cached, for: track)
            } else if let image = UIImage(contentsOfFile: localURL.path) {
                artworkCache[localURL.path] = image
                setArtwork(image, for: track)
            }
        } else if let urlString = track.artworkURL, let url = URL(string: urlString) {
            Task { [weak self] in
                guard let (data, _) = try? await URLSession.shared.data(from: url),
                      let image = UIImage(data: data) else { return }
                await MainActor.run { self?.setArtwork(image, for: track) }
            }
        }
    }

    private func setArtwork(_ image: UIImage, for track: Track) {
        guard currentTrack?.id == track.id else { return }
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func updateNowPlayingTime() {
        guard var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? Double(rate) : 0.0
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
