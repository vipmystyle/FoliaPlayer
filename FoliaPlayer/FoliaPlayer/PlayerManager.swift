import Foundation
import SwiftUI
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
    /// 歌词是否正在匹配中：播放页据此区分「正在匹配歌词…」与
    /// 「确实暂无同步歌词」，不再空白/假转圈。
    @Published private(set) var isLoadingLyrics: Bool = false
    /// 当前高亮歌词行（-1 = 前奏/无歌词/试听不做同步）。
    /// 缓存为存储属性：由 0.05 秒采样二分查找更新，仅变化时赋值，
    /// 避免旧计算属性在每次 View 求值时线性扫描并反复触发刷新。
    @Published private(set) var currentLyricIndex: Int = -1
    /// 当前实际播放的是否为试听片段（标记或启发式判定），
    /// 试听时关闭同步高亮并在播放页提示。
    @Published private(set) var isPreviewPlayback: Bool = false
    /// 直播电台当前曲目（ICY 元数据，如「歌手 - 歌名」），拿不到为 nil。
    @Published private(set) var liveStreamTitle: String? = nil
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
    /// 睡眠定时选择：0 = 关闭，15/30/45/60 = 分钟数，-1 = 播完本曲停止。
    @Published var sleepTimerMinutes: Int = 0
    /// 睡眠定时剩余秒数（分钟模式下每秒更新，0 = 未启用或已到时）。
    @Published private(set) var sleepRemainingSeconds: Int = 0
    /// 是否「播完本曲停止」。
    @Published private(set) var sleepStopAfterCurrent: Bool = false
    /// 私人 FM 模式（网易云）：队尾自动补歌，跳过即下一首。
    @Published private(set) var isFMMode: Bool = false
    /// 真正开始播放一首歌时回调（记录最近播放用）。
    /// 点播解析失败 / 匹配失败不会触发；自动切歌、队列点跳、
    /// 锁屏切歌、淡入淡出扶正都会触发。
    var onTrackStarted: ((Track) -> Void)?

    private var noticeTask: Task<Void, Never>?
    private var sleepTask: Task<Void, Never>?
    private var resolveTask: Task<Void, Never>?
    // 淡入淡出
    private var fadePlayer: AVPlayer?
    private var fadeTimer: Timer?
    private var fadingToIndex: Int? = nil
    /// 淡入淡出计时（暂停时冻结，恢复时续走，不按墙钟跳变）
    private var fadeTotalDuration: Double = 0
    private var fadeElapsedBeforeResume: Double = 0
    private var fadeResumeDate: Date? = nil
    private var fadeStatusObservation: NSKeyValueObservation?
    /// 当前播放项状态观察：ready 后才记录最近播放，failed 时提示并跳过
    private var statusObservation: NSKeyValueObservation?
    private var statusTrackID: String? = nil
    private var statusRecordedForItem = false
    private var statusFailureHandledForItem = false
    private var timedMetadataObservation: NSKeyValueObservation?
    /// 连续播放失败计数，防止整队失效时无限循环跳歌
    private var consecutiveFailureCount = 0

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
    /// 私人 FM 补歌来源（由 FM 页面注入，返回一批新歌）。
    private var fmRefill: (() async throws -> [Track])?
    private var fmRefillTask: Task<Void, Never>?
    /// 补歌进行中用户已到队尾并点了下一首：补到歌后自动前进。
    /// 令牌记录发出请求时的下标/曲目/会话代次，手动导航或设睡眠即作废，
    /// 补歌完成前进前再校验仍停在原曲，避免劫持用户已改的主意。
    private var fmAdvanceToken: (index: Int, trackID: String, generation: Int)? = nil
    /// FM 会话代次：每次开始/停止 FM 自增，旧批次返回时按代次丢弃，
    /// 防止上一轮 FM 的补歌串入新队列。
    private var fmSessionGeneration = 0
    private var sleepEndDate: Date?

    var currentTrack: Track? {
        guard queue.indices.contains(currentIndex) else { return nil }
        return queue[currentIndex]
    }

    /// 按精确位置二分查找当前歌词行，仅变化时赋值（减少无效刷新）。
    /// 试听片段与全曲时间轴对不上，恒为 -1，不做假同步。
    private func updateLyricIndex() {
        var index = -1
        if !isPreviewPlayback, currentTrack?.isLiveStream != true,
           !lyrics.isEmpty {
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
                self.freezeCrossfadeTimer()
                self.isPlaying = false
                self.updateNowPlaying()
            } else if type == .ended {
                let rawOptions = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
                if options.contains(.shouldResume), self.wasPlayingBeforeInterruption {
                    self.player?.rate = self.rate
                    if self.fadingToIndex != nil { self.fadePlayer?.rate = self.rate }
                    self.resumeCrossfadeTimer()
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
        // 手动点播任意歌曲即退出私人 FM，避免 FM 继续往新队列补歌
        stopFM()
        cancelSleepStopAfterCurrent()
        consecutiveFailureCount = 0
        queue = newQueue
        if let idx = newQueue.firstIndex(where: { $0.id == track.id }) {
            currentIndex = idx
        } else {
            queue = [track]
            currentIndex = 0
        }
        startCurrent()
    }

    /// 按下标点播：同 id 重复曲目（如歌单里同一首出现两次）时
    /// 精确定位到点的那一次出现，而不是永远跳到第一次。
    func play(_ newQueue: [Track], startingAt index: Int) {
        guard newQueue.indices.contains(index) else { return }
        stopFM()
        cancelSleepStopAfterCurrent()
        consecutiveFailureCount = 0
        queue = newQueue
        currentIndex = index
        startCurrent()
    }

    func playQueueIndex(_ index: Int) {
        guard queue.indices.contains(index) else { return }
        // 手动导航作废待前进令牌，补歌回来不再自动切歌
        fmAdvanceToken = nil
        cancelSleepStopAfterCurrent()
        consecutiveFailureCount = 0
        currentIndex = index
        startCurrent()
    }

    /// 播放全部 / 随机播放（歌单页头部按钮）。
    /// 随机播放：开启随机并从随机一首开始；播放全部：关闭随机顺序播。
    func playAll(_ tracks: [Track], shuffled: Bool) {
        guard !tracks.isEmpty else { return }
        stopFM()
        cancelSleepStopAfterCurrent()
        consecutiveFailureCount = 0
        if shuffled {
            shuffle = true
            queue = tracks
            // 按下标随机，同 id 重复曲目也定位到抽中的那一次
            currentIndex = Int.random(in: 0..<tracks.count)
        } else {
            shuffle = false
            queue = tracks
            currentIndex = 0
        }
        startCurrent()
    }

    // MARK: - 队列编辑

    /// 下一首播放：插入到当前曲目之后。队列为空时直接播放。
    func insertNext(_ track: Track) {
        guard !queue.isEmpty, queue.indices.contains(currentIndex) else {
            play(track: track, in: [track])
            return
        }
        // 插入的歌成为新的下一首，正在进行的淡入淡出目标已变，先取消
        if fadingToIndex != nil {
            cancelCrossfade()
            crossfadeAttemptedForCurrent = false
        }
        let insertIndex = currentIndex + 1
        queue.insert(track, at: insertIndex)
        showNotice("已设为下一首：「\(track.title)」")
    }

    /// 添加到队列末尾。队列为空时直接播放。
    func appendToQueue(_ track: Track) {
        guard !queue.isEmpty else {
            play(track: track, in: [track])
            return
        }
        // 当前在队尾时追加会改变「下一首」（原本回绕队首），取消淡入淡出；
        // 不在队尾时下一首不变，淡入淡出可继续。
        if fadingToIndex != nil, currentIndex == queue.count - 1 {
            cancelCrossfade()
            crossfadeAttemptedForCurrent = false
        }
        queue.append(track)
        showNotice("已添加到队列：「\(track.title)」")
    }

    /// 删除队列中一首。删当前曲目时自动播下一首（没有下一首播上一首，
    /// 删空则停止）；删其他曲目只修正下标，不打断播放。
    func removeQueueItem(at index: Int) {
        guard queue.indices.contains(index) else { return }
        // 删队列属手动编辑，作废 FM 待前进令牌
        fmAdvanceToken = nil
        if index == currentIndex {
            // 删掉的正是「播完本曲停止」指的那首，一并取消
            cancelSleepStopAfterCurrent()
            cancelCrossfade()
            queue.remove(at: index)
            if queue.isEmpty {
                stopAndClearQueue()
                return
            }
            currentIndex = min(index, queue.count - 1)
            startCurrent()
            return
        }
        if fadingToIndex == index {
            cancelCrossfade()
        } else if let fading = fadingToIndex, fading > index {
            fadingToIndex = fading - 1
        }
        queue.remove(at: index)
        if index < currentIndex {
            currentIndex -= 1
        }
    }

    func removeQueueItems(at offsets: IndexSet) {
        // 从大到小删，避免下标失效；含当前曲目时只处理一次切歌
        let sorted = offsets.sorted(by: >)
        for index in sorted {
            removeQueueItem(at: index)
        }
    }

    /// 拖动排序（List onMove）。当前曲目与淡入淡出目标跟随移动。
    func moveQueueItems(from source: IndexSet, to destination: Int) {
        guard !queue.isEmpty else { return }
        // 移队列属手动编辑，作废 FM 待前进令牌
        fmAdvanceToken = nil
        let oldQueue = queue
        var order = Array(oldQueue.indices)
        order.move(fromOffsets: source, toOffset: destination)
        queue = order.map { oldQueue[$0] }
        if let newCurrent = order.firstIndex(of: currentIndex) {
            currentIndex = newCurrent
        }
        if let fading = fadingToIndex,
           let newFading = order.firstIndex(of: fading) {
            // 重排后淡入目标仍须是当前曲的下一首，否则取消淡入淡出
            let expectedNext: Int?
            if currentIndex + 1 < queue.count {
                expectedNext = currentIndex + 1
            } else if repeatMode == .all, queue.count > 1, !isFMMode {
                expectedNext = 0
            } else {
                expectedNext = nil
            }
            if expectedNext == newFading {
                fadingToIndex = newFading
            } else {
                cancelCrossfade()
                crossfadeAttemptedForCurrent = false
            }
        }
    }

    /// 清空队列。keepCurrent = true 时保留正在播放的这一首。
    func clearQueue(keepCurrent: Bool) {
        stopFM()
        if keepCurrent, let track = currentTrack {
            cancelCrossfade()
            queue = [track]
            currentIndex = 0
            showNotice("队列已清空，保留当前歌曲")
        } else {
            queue = []
            stopAndClearQueue()
        }
    }

    private func stopAndClearQueue() {
        cancelCrossfade()
        // 删空/清空后 FM 与睡眠状态一并清掉，避免残留补歌往空队列塞歌
        isFMMode = false
        fmRefill = nil
        fmRefillTask?.cancel()
        fmRefillTask = nil
        fmAdvanceToken = nil
        fmSessionGeneration += 1
        sleepStopAfterCurrent = false
        if sleepTimerMinutes == -1 { sleepTimerMinutes = 0 }
        statusObservation?.invalidate()
        statusObservation = nil
        statusTrackID = nil
        queue = []
        resolveTask?.cancel()
        matchTask?.cancel()
        lyricsTask?.cancel()
        matchingTrackID = nil
        matchErrorText = nil
        player?.pause()
        isPlaying = false
        currentIndex = -1
        lyrics = []
        isLoadingLyrics = false
        liveStreamTitle = nil
        timedMetadataObservation?.invalidate()
        timedMetadataObservation = nil
        preciseTime = 0
        currentTime = 0
        duration = 0
        didFinishPlayback = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    // MARK: - 私人 FM

    /// 开始私人 FM：以第一批歌曲建队列，接近队尾时自动补歌。
    /// refill 返回一批新歌（网易云 personalFMSongs），失败时提示并可重试。
    func startFM(tracks: [Track], refill: @escaping () async throws -> [Track]) {
        // 初始批次内去重（同 id 只留第一次）
        let deduped = Self.dedupedTracks(tracks, excluding: [])
        guard !deduped.isEmpty else { return }
        cancelSleepStopAfterCurrent()
        consecutiveFailureCount = 0
        // 新会话代次作废上一轮未返回的补歌批次
        fmSessionGeneration += 1
        fmRefillTask?.cancel()
        fmRefillTask = nil
        fmAdvanceToken = nil
        fmRefill = refill
        isFMMode = true
        shuffle = false
        repeatMode = .all
        queue = deduped
        currentIndex = 0
        startCurrent()
        refillFMIfNeeded()
    }

    func stopFM() {
        guard isFMMode || fmRefill != nil else { return }
        isFMMode = false
        fmRefill = nil
        fmRefillTask?.cancel()
        fmRefillTask = nil
        fmAdvanceToken = nil
        fmSessionGeneration += 1
    }

    /// 按 id 去重并保持顺序；excluding 中的 id 一并排除。
    private static func dedupedTracks(_ tracks: [Track],
                                      excluding: Set<String>) -> [Track] {
        var seen = excluding
        var result: [Track] = []
        for track in tracks where !seen.contains(track.id) {
            seen.insert(track.id)
            result.append(track)
        }
        return result
    }

    /// 剩余（含当前）不超过 3 首时补一批；已有补歌任务在跑则跳过。
    private func refillFMIfNeeded() {
        guard isFMMode, fmRefill != nil, fmRefillTask == nil else { return }
        guard queue.count - currentIndex <= 3 else { return }
        let generation = fmSessionGeneration
        fmRefillTask = Task { [weak self] in
            await self?.performFMRefill(generation: generation)
        }
    }

    private func performFMRefill(generation: Int) async {
        guard let refill = fmRefill else { return }
        do {
            let batch = try await refill()
            if Task.isCancelled { return }
            await MainActor.run {
                // 旧会话批次（已退出/重启 FM）直接丢弃，不串入新队列
                guard self.isFMMode,
                      generation == self.fmSessionGeneration else { return }
                self.fmRefillTask = nil
                // 只与最近 20 首去重，避免刚播过就重复；
                // 长会话后允许早先的歌再次出现，不至于补不到歌。
                // 批次内部同 id 也只留一首。
                let recentIDs = Set(self.queue.suffix(20).map { $0.id })
                let fresh = Self.dedupedTracks(batch, excluding: recentIDs)
                if fresh.isEmpty {
                    self.fmAdvanceToken = nil
                    self.showNotice("私人 FM 暂时没有新歌，稍后再试。")
                    return
                }
                self.queue.append(contentsOf: fresh)
                // 前进前校验令牌：仍停在发出请求的那首、未被睡眠停止、
                // 会话代次未变；任一不符只补歌不切歌。
                if let token = self.fmAdvanceToken {
                    self.fmAdvanceToken = nil
                    if token.generation == self.fmSessionGeneration,
                       token.index == self.currentIndex,
                       token.trackID == self.currentTrack?.id,
                       !self.sleepStopAfterCurrent,
                       self.currentIndex + 1 < self.queue.count {
                        self.currentIndex += 1
                        self.startCurrent()
                    }
                }
            }
        } catch {
            if Task.isCancelled { return }
            await MainActor.run {
                guard self.isFMMode,
                      generation == self.fmSessionGeneration else { return }
                self.fmRefillTask = nil
                self.fmAdvanceToken = nil
                self.showNotice("私人 FM 补歌失败：\(error.localizedDescription) 点下一首可重试。")
            }
        }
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
        isLoadingLyrics = false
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
            let outcome = await PlatformPlaybackResolver.resolveOutcome(track)
            if Task.isCancelled { return }
            await MainActor.run {
                guard let self = self, self.currentTrack?.id == track.id else { return }
                self.matchingTrackID = nil
                switch outcome {
                case .resolved(let resolved):
                    if let notice = resolved.notice {
                        self.showNotice(notice)
                    }
                    self.beginPlayback(track: track, url: resolved.url, headers: resolved.headers)
                case .failed(let reason):
                    // 网络/平台错误如实报，不说成无权益
                    self.showNotice("「\(track.title)」播放地址获取失败：\(reason) 正在跨平台匹配…")
                    self.matchAndPlay(track)
                case .noEntitlement:
                    if track.source == "fivesing" {
                        self.showNotice("5sing 未返回「\(track.title)」的可播放地址（可能需登录或已下架），正在跨平台匹配；也可长按歌曲在 5sing 官方页打开。")
                    } else {
                        self.showNotice("「\(track.title)」在原平台无播放权益，正在跨平台匹配…")
                    }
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

    /// 睡眠定时（分钟）。0 = 关闭；>0 到时暂停并清零。
    /// 剩余时间每秒更新到 sleepRemainingSeconds 供播放页显示。
    func setSleepTimer(minutes: Int) {
        // 设睡眠即作废 FM 待前进令牌，补歌回来不再自动切歌
        fmAdvanceToken = nil
        sleepTask?.cancel()
        sleepStopAfterCurrent = false
        guard minutes > 0 else {
            sleepTimerMinutes = 0
            sleepRemainingSeconds = 0
            sleepEndDate = nil
            return
        }
        sleepTimerMinutes = minutes
        sleepEndDate = Date().addingTimeInterval(Double(minutes) * 60)
        sleepRemainingSeconds = minutes * 60
        sleepTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                let finished = await MainActor.run { () -> Bool in
                    guard let self = self, let end = self.sleepEndDate else {
                        return true
                    }
                    let remaining = Int(end.timeIntervalSinceNow.rounded())
                    if remaining > 0 {
                        self.sleepRemainingSeconds = remaining
                        return false
                    }
                    self.player?.pause()
                    self.fadePlayer?.pause()
                    self.freezeCrossfadeTimer()
                    self.isPlaying = false
                    self.sleepTimerMinutes = 0
                    self.sleepRemainingSeconds = 0
                    self.sleepEndDate = nil
                    self.showNotice("睡眠定时到，已停止播放")
                    self.updateNowPlaying()
                    return true
                }
                if finished { return }
            }
        }
    }

    /// 播完本曲停止：本曲自然结束时暂停，不再自动切下一首。
    /// 若已在淡入淡出到下一首，先取消淡入淡出。
    func setSleepStopAfterCurrent() {
        // 设睡眠即作废 FM 待前进令牌
        fmAdvanceToken = nil
        sleepTask?.cancel()
        sleepEndDate = nil
        sleepRemainingSeconds = 0
        sleepTimerMinutes = -1
        sleepStopAfterCurrent = true
        if fadingToIndex != nil {
            cancelCrossfade()
        }
        showNotice("将在本曲播完后停止")
    }

    func clearSleepTimer() {
        setSleepTimer(minutes: 0)
    }

    /// 手动切歌时取消「播完本曲停止」（它指的是原来那一首）。
    private func cancelSleepStopAfterCurrent() {
        if sleepStopAfterCurrent {
            sleepStopAfterCurrent = false
            if sleepTimerMinutes == -1 { sleepTimerMinutes = 0 }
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
        // 最近播放等 item ready 后再记录（见 observeItemStatus），
        // 地址失效/加载失败的歌不记、也不静默卡住。
        refillFMIfNeeded()

        observeItemStatus(item: item, track: track)
        attachObservers(item: item)
        loadLyrics(for: track)
        updateNowPlaying()
    }

    /// 观察播放项状态：readyToPlay 后记录最近播放（每项只记一次）；
    /// failed 时提示并尝试下一首（连续失败达队列长度则停止，
    /// 避免整队失效时无限循环）。观察者在换项/清空时失效清理，
    /// 回调先校验仍是当前项，旧项回调不串扰。
    private func observeItemStatus(item: AVPlayerItem, track: Track) {
        statusObservation?.invalidate()
        statusObservation = nil
        timedMetadataObservation?.invalidate()
        timedMetadataObservation = nil
        liveStreamTitle = nil
        if track.isLiveStream {
            // ICY/Shoutcast 当前曲目经 timedMetadata 下发（并非所有台都有）
            timedMetadataObservation = item.observe(
                \.timedMetadata, options: [.initial, .new]
            ) { [weak self, weak item] observedItem, _ in
                DispatchQueue.main.async {
                    guard let self = self, let item = item,
                          observedItem === item,
                          self.player?.currentItem === item,
                          self.currentTrack?.id == track.id else { return }
                    let title = observedItem.timedMetadata?
                        .first { $0.commonKey == .commonKeyTitle }?
                        .stringValue?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if let title = title, !title.isEmpty,
                       title != self.liveStreamTitle {
                        self.handleLiveStreamTitle(title, track: track)
                    }
                }
            }
        }
        statusTrackID = track.id
        statusRecordedForItem = false
        statusFailureHandledForItem = false
        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self, weak item] observedItem, _ in
            DispatchQueue.main.async {
                guard let self = self, let item = item,
                      observedItem === item,
                      self.player?.currentItem === item,
                      self.currentTrack?.id == track.id,
                      self.matchingTrackID == nil else { return }
                if item.status == .readyToPlay {
                    self.consecutiveFailureCount = 0
                    if !self.statusRecordedForItem {
                        self.statusRecordedForItem = true
                        if let current = self.currentTrack {
                            self.onTrackStarted?(current)
                        }
                    }
                } else if item.status == .failed {
                    self.handleItemFailed(track: track)
                }
            }
        }
    }

    private func handleItemFailed(track: Track) {
        guard !statusFailureHandledForItem else { return }
        statusFailureHandledForItem = true
        let reason = player?.currentItem?.error?.localizedDescription
        showNotice(reason.map { "「\(track.title)」播放失败：\($0)" }
                   ?? "「\(track.title)」播放失败，正在尝试下一首…")
        if sleepStopAfterCurrent {
            sleepStopAfterCurrent = false
            sleepTimerMinutes = 0
            isPlaying = false
            didFinishPlayback = true
            player?.pause()
            updateNowPlaying()
            return
        }
        consecutiveFailureCount += 1
        // 整队都失败（或只有一首）时停下，不循环重试同一批失效地址
        guard queue.count > 1, consecutiveFailureCount < queue.count else {
            isPlaying = false
            didFinishPlayback = true
            player?.pause()
            showNotice("「\(track.title)」播放失败，已停止。可点播放重试或换一首。")
            updateNowPlaying()
            return
        }
        // 跳过失效曲目（FM 走补歌逻辑，普通队列按循环/随机规则前进；
        // 单曲循环也跳过，避免在失效曲目上死循环）
        if isFMMode {
            next(manual: false)
        } else if shuffle {
            next(manual: false)
        } else if currentIndex + 1 < queue.count {
            currentIndex += 1
            startCurrent()
        } else if repeatMode == .all {
            currentIndex = 0
            startCurrent()
        } else {
            isPlaying = false
            didFinishPlayback = true
            player?.pause()
            updateNowPlaying()
        }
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
        guard !queue.isEmpty else { return nil }
        if isFMMode {
            // FM 队尾靠补歌前进，绝不回绕队首（回绕会绕过补歌重播旧歌）
            return currentIndex + 1 < queue.count ? currentIndex + 1 : nil
        }
        guard repeatMode != .one else { return nil }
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
              !sleepStopAfterCurrent,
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
                guard self.fadingToIndex == nextIndex else { return }
                guard self.isPlaying else {
                    // 解析期间被暂停：放弃本次淡入，恢复播放后可重新尝试
                    self.fadingToIndex = nil
                    self.crossfadeAttemptedForCurrent = false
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
                // 副播放器加载失败时立即取消淡入并恢复音量，
                // 不等本曲结束才发现下一首没声
                self.fadeStatusObservation?.invalidate()
                self.fadeStatusObservation = item.observe(\.status, options: [.new]) { [weak self, weak item] observedItem, _ in
                    DispatchQueue.main.async {
                        guard let self = self, let item = item,
                              observedItem === item,
                              self.fadePlayer?.currentItem === item,
                              item.status == .failed else { return }
                        self.cancelCrossfade()
                        self.showNotice("下一首加载失败，已取消淡入淡出。")
                    }
                }
                self.fadeTotalDuration = max(0.5, self.duration - self.preciseTime)
                self.fadeElapsedBeforeResume = 0
                self.fadeResumeDate = Date()
                self.fadeTimer?.invalidate()
                // 加入 .common mode：滚动歌词时 Timer 也能继续走，不卡淡入淡出
                let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] timer in
                    guard let self = self, self.fadePlayer != nil else {
                        timer.invalidate()
                        return
                    }
                    // 暂停时冻结：不推进进度、不改音量
                    guard self.isPlaying, let resumeDate = self.fadeResumeDate else { return }
                    let elapsed = self.fadeElapsedBeforeResume
                        + Date().timeIntervalSince(resumeDate)
                    let progress = min(1, elapsed / max(0.5, self.fadeTotalDuration))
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
        fadeStatusObservation?.invalidate()
        fadeStatusObservation = nil
        fadePlayer?.pause()
        fadePlayer = nil
        fadingToIndex = nil
        fadeTotalDuration = 0
        fadeElapsedBeforeResume = 0
        fadeResumeDate = nil
        player?.volume = 1
    }

    /// 暂停时冻结淡入淡出计时（已走时长记账，恢复时续走）。
    private func freezeCrossfadeTimer() {
        guard let resumeDate = fadeResumeDate else { return }
        fadeElapsedBeforeResume += Date().timeIntervalSince(resumeDate)
        fadeResumeDate = nil
    }

    private func resumeCrossfadeTimer() {
        guard fadingToIndex != nil, fadeResumeDate == nil else { return }
        fadeResumeDate = Date()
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
            freezeCrossfadeTimer()
            isPlaying = false
        } else {
            player?.rate = rate
            if fadingToIndex != nil { fadePlayer?.rate = rate }
            resumeCrossfadeTimer()
            isPlaying = true
        }
        updateNowPlaying()
    }

    func next(manual: Bool = true) {
        guard !queue.isEmpty else { return }
        if manual {
            cancelSleepStopAfterCurrent()
            consecutiveFailureCount = 0
        }
        if isFMMode {
            // 私人 FM：跳过即下一首；到队尾先补歌再前进，
            // 补歌失败时停留在本曲并提示（不假装切歌成功）。
            if currentIndex + 1 < queue.count {
                fmAdvanceToken = nil
                currentIndex += 1
                startCurrent()
                refillFMIfNeeded()
            } else {
                // 队尾：发待前进令牌（记录原曲），补到歌且校验通过才前进
                if let track = currentTrack {
                    fmAdvanceToken = (index: currentIndex, trackID: track.id,
                                      generation: fmSessionGeneration)
                }
                showNotice("私人 FM 正在为你找下一首…")
                if fmRefillTask == nil {
                    let generation = fmSessionGeneration
                    fmRefillTask = Task { [weak self] in
                        await self?.performFMRefill(generation: generation)
                    }
                }
            }
            return
        }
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
        // 手动导航作废 FM 待前进令牌
        fmAdvanceToken = nil
        consecutiveFailureCount = 0
        if currentTime > 3, currentTrack?.isLiveStream != true {
            seek(to: 0)
            return
        }
        cancelSleepStopAfterCurrent()
        currentIndex = currentIndex > 0 ? currentIndex - 1 : queue.count - 1
        startCurrent()
    }

    private func handleTrackEnded() {
        if sleepStopAfterCurrent {
            // 播完本曲停止：不切下一首（淡入淡出已被禁用/取消）
            if fadingToIndex != nil { cancelCrossfade() }
            sleepStopAfterCurrent = false
            sleepTimerMinutes = 0
            isPlaying = false
            didFinishPlayback = true
            player?.pause()
            showNotice("睡眠定时：本曲已播完，停止播放")
            updateNowPlaying()
            return
        }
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
            fadeStatusObservation?.invalidate()
            fadeStatusObservation = nil
            fadeTotalDuration = 0
            fadeElapsedBeforeResume = 0
            fadeResumeDate = nil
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
                isPlaying = true
                // 淡入淡出扶正同样等 item ready 后记录最近播放
                refillFMIfNeeded()
                observeItemStatus(item: item, track: track)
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
        if repeatMode == .one, currentTrack?.isLiveStream == true {
            // 直播流结束（断流）单曲循环 = 重新连接同一电台
            startCurrent()
        } else if repeatMode == .one {
            seek(to: 0)
            player?.rate = rate
            isPlaying = true
            if let track = currentTrack {
                onTrackStarted?(track)
            }
        } else {
            next(manual: false)
        }
    }

    func seek(to seconds: Double) {
        // 直播流不可拖进度（电台实时播出，没有可跳的时间轴）
        guard currentTrack?.isLiveStream != true else { return }
        // 跳转后淡入淡出的时间点已失效，先取消（之后接近结尾可重新淡入）
        if fadingToIndex != nil {
            cancelCrossfade()
            crossfadeAttemptedForCurrent = false
        }
        // 钳制到 [0, duration]，完成回调里再设进度，避免 UI 先跳过去又弹回
        var clamped = max(0, seconds)
        if duration > 0 { clamped = min(clamped, duration) }
        // 精确位置先行更新，避免 seek 完成前按旧位置误触发淡入淡出
        preciseTime = clamped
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

    /// FM 模式下随机无意义（按推歌顺序播），直接忽略。
    func toggleShuffle() {
        guard !isFMMode else { return }
        shuffle.toggle()
    }

    func cycleRepeatMode() {
        // FM 模式下循环模式固定，不响应切换
        guard !isFMMode else { return }
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
    }

    // MARK: - Lyrics

    private func loadLyrics(for track: Track) {
        lyrics = []
        isLoadingLyrics = true
        lyricsTask?.cancel()
        if track.isLiveStream {
            // 直播：等 ICY 当前曲目到达后近似匹配歌词（见
            // handleLiveStreamTitle），在此之前不转圈假装匹配。
            isLoadingLyrics = false
            return
        }
        // 本地文件内嵌 SYLT 逐字歌词优先（逐字时间轴优于行级 .lrc）；
        // 无 SYLT 或解析不出逐字行时保持原有 .lrc / 网络逻辑不变。
        if let url = track.playbackURL, track.localFileName != nil {
            let lines = EmbeddedLyricsParser.syltLines(fileURL: url)
            if !lines.isEmpty {
                lyrics = lines
                isLoadingLyrics = false
                return
            }
        }
        if let name = track.lyricsFileName,
           let text = LibraryStore.readLyricsText(fileName: name) {
            let lines = LyricsParser.parse(text)
            if !lines.isEmpty {
                lyrics = lines
                isLoadingLyrics = false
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
                self.isLoadingLyrics = false
            }
        }
    }

    /// 电台当前曲目变化：显示标题并尝试 LRCLIB 近似匹配歌词。
    /// 直播时间轴未知，歌词只展示不做同步高亮（updateLyricIndex
    /// 对直播恒为 -1）；匹配不到就如实无歌词，不强求。
    private func handleLiveStreamTitle(_ title: String, track: Track) {
        liveStreamTitle = title
        updateNowPlaying()
        // 常见格式「歌手 - 歌名」，拆不开就整串当歌名
        var artist = ""
        var song = title
        if let dash = title.range(of: " - ") {
            artist = String(title[..<dash.lowerBound])
            song = String(title[dash.upperBound...])
        }
        song = song.trimmingCharacters(in: .whitespaces)
        artist = artist.trimmingCharacters(in: .whitespaces)
        guard !song.isEmpty else { return }
        isLoadingLyrics = true
        lyricsTask?.cancel()
        lyricsTask = Task { [weak self] in
            let lines = await APIService.fetchLyrics(title: song,
                                                     artist: artist)
            if Task.isCancelled { return }
            await MainActor.run {
                guard let self = self,
                      self.currentTrack?.id == track.id,
                      self.liveStreamTitle == title else { return }
                self.lyrics = lines
                self.isLoadingLyrics = false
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
            MPMediaItemPropertyTitle: track.isLiveStream
                ? (liveStreamTitle ?? track.title) : track.title,
            MPMediaItemPropertyArtist: track.isLiveStream
                ? track.title : track.artist,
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
