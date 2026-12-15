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
    @Published var lyrics: [LyricLine] = []
    @Published var lyricOffset: Double = 0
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
    private var lyricsTask: Task<Void, Never>?
    private var matchTask: Task<Void, Never>?

    var currentTrack: Track? {
        guard queue.indices.contains(currentIndex) else { return nil }
        return queue[currentIndex]
    }

    var currentLyricIndex: Int {
        let t = currentTime + lyricOffset
        var index = -1
        for (i, line) in lyrics.enumerated() {
            if line.time <= t { index = i } else { break }
        }
        return index
    }

    override init() {
        super.init()
        configureAudioSession()
        configureRemoteCommands()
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
        currentTime = 0
        duration = track.duration ?? 0
        lyricOffset = 0
        player?.rate = rate
        isPlaying = true

        attachObservers(item: item)
        loadLyrics(for: track)
        updateNowPlaying()
    }

    private func attachObservers(item: AVPlayerItem) {
        timeObserver = player?.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            guard let self = self else { return }
            self.currentTime = CMTimeGetSeconds(time)
            if let item = self.player?.currentItem {
                let d = CMTimeGetSeconds(item.duration)
                if d.isFinite, d > 0 { self.duration = d }
            }
            self.updateNowPlayingTime()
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
              duration > crossfade + 2,
              duration - currentTime <= crossfade,
              duration - currentTime > 0.5,
              let nextIndex = peekNextIndex() else { return }
        let nextTrack = queue[nextIndex]
        fadingToIndex = nextIndex // 先占位，避免重复触发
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
                let total = max(0.5, self.duration - self.currentTime)
                let start = Date()
                self.fadeTimer?.invalidate()
                self.fadeTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] timer in
                    guard let self = self, self.fadePlayer != nil else {
                        timer.invalidate()
                        return
                    }
                    let progress = min(1, Date().timeIntervalSince(start) / total)
                    self.player?.volume = Float(1 - progress)
                    self.fadePlayer?.volume = Float(progress)
                    if progress >= 1 { timer.invalidate() }
                }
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
                guard let self = self else { return }
                self.matchingTrackID = nil
                guard self.currentTrack?.id == track.id else { return }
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
        guard player != nil else { return }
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
            if let track = currentTrack, let item = player?.currentItem {
                attachObservers(item: item)
                loadLyrics(for: track)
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
        let target = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        player?.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = max(0, seconds)
        updateNowPlaying()
    }

    func setRate(_ newRate: Float) {
        rate = newRate
        if isPlaying { player?.rate = newRate }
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
        if let name = track.lyricsFileName {
            let url = LibraryStore.documentsURL.appendingPathComponent(name)
            if let text = try? String(contentsOf: url, encoding: .utf8) {
                lyrics = LyricsParser.parse(text)
                return
            }
        }
        lyricsTask = Task { [weak self] in
            let lines = await APIService.fetchLyrics(title: track.title, artist: track.artist)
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

        if let localURL = track.localArtworkURL,
           let image = UIImage(contentsOfFile: localURL.path) {
            setArtwork(image, for: track)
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
