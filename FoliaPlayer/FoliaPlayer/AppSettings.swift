import Foundation
import Combine
import Network

// MARK: - 音质

enum AudioQuality: String, CaseIterable, Identifiable {
    case auto = "自动（推荐）"
    case standard = "标准"
    case high = "高品质"
    case lossless = "无损"

    var id: String { rawValue }

    var explanation: String {
        switch self {
        case .auto: return "Wi-Fi 用高品质，移动网络用标准，省流量"
        case .standard: return "约 128k，省流量，适合移动网络"
        case .high: return "约 320k，音质更好，更费流量"
        case .lossless: return "无损音质（需平台账号有相应权益），最费流量"
        }
    }

    /// 解析“自动”后的实际档位。isWiFi 为当前是否 Wi-Fi。
    func resolved(isWiFi: Bool) -> AudioQuality {
        switch self {
        case .auto: return isWiFi ? .high : .standard
        default: return self
        }
    }
}

// MARK: - 均衡器预设

enum EQPreset: String, CaseIterable, Identifiable {
    case original = "原声"
    case pop = "流行"
    case rock = "摇滚"
    case classical = "古典"
    case vocal = "人声"
    case bass = "低音增强"
    case treble = "高音清亮"
    case custom = "自定义"

    var id: String { rawValue }

    /// 5 段增益（dB）：60Hz / 230Hz / 910Hz / 3.6kHz / 14kHz。
    /// 自定义档的实际增益存在 AppSettings.customEQGains，
    /// 请通过 AppSettings.effectiveEQGains 读取，不要直接用这里的值。
    var gains: [Float] {
        switch self {
        case .original: return [0, 0, 0, 0, 0]
        case .pop: return [2, 1, 3, 2, 1]
        case .rock: return [4, 2, -1, 2, 4]
        case .classical: return [3, 1, 0, 1, 3]
        case .vocal: return [-2, 0, 4, 3, 1]
        case .bass: return [6, 4, 0, -1, -1]
        case .treble: return [-1, -1, 0, 3, 6]
        case .custom: return [0, 0, 0, 0, 0]
        }
    }
}

enum AppearanceMode: String, CaseIterable, Identifiable {
    case dark = "深色"
    case light = "浅色"
    case system = "跟随系统"
    var id: String { rawValue }
}

// MARK: - 网络状态（只看连接类型，不收集任何个人信息）

final class NetworkMonitor: ObservableObject {
    static let shared = NetworkMonitor()
    @Published private(set) var isWiFi: Bool = true
    @Published private(set) var isCellular: Bool = false
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "foliaplayer.network")

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let wifi = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
            let cellular = path.usesInterfaceType(.cellular)
            DispatchQueue.main.async {
                self?.isWiFi = wifi
                self?.isCellular = cellular
            }
        }
        monitor.start(queue: queue)
    }
}

// MARK: - App 设置（只存本机 UserDefaults，不含任何个人信息）

final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    @Published var wifiQuality: AudioQuality {
        didSet { defaults.set(wifiQuality.rawValue, forKey: "settings.wifiQuality") }
    }
    @Published var cellularQuality: AudioQuality {
        didSet { defaults.set(cellularQuality.rawValue, forKey: "settings.cellularQuality") }
    }
    @Published var eqPreset: EQPreset {
        didSet {
            defaults.set(eqPreset.rawValue, forKey: "settings.eqPreset")
            AudioEnhancer.updateGains()
        }
    }
    /// 自定义 EQ 5 段增益（dB，-12…+12）。与预设互斥：
    /// 选预设用预设增益，选「自定义」用这组增益，拖动滑杆自动切到自定义。
    @Published var customEQGains: [Float] {
        didSet {
            defaults.set(customEQGains.map { Double($0) },
                         forKey: "settings.customEQGains")
            AudioEnhancer.updateGains()
        }
    }

    /// 当前实际生效的 EQ 增益（预设或自定义，二选一）。
    var effectiveEQGains: [Float] {
        if eqPreset == .custom {
            return Self.normalizedEQGains(customEQGains)
        }
        return eqPreset.gains
    }

    static func normalizedEQGains(_ gains: [Float]) -> [Float] {
        var result: [Float] = []
        for index in 0..<5 {
            let value: Float = index < gains.count ? gains[index] : 0
            result.append(min(12, max(-12, value)))
        }
        return result
    }

    /// 拖动自定义滑杆前调用：若当前是预设，先把预设增益抄为自定义起点
    /// 再切到自定义，避免声音突然跳变。
    func beginCustomEQFromCurrent() {
        if eqPreset != .custom {
            customEQGains = eqPreset.gains
            eqPreset = .custom
        }
    }

    func setCustomEQGain(_ value: Float, at index: Int) {
        guard index >= 0, index < 5 else { return }
        beginCustomEQFromCurrent()
        var gains = Self.normalizedEQGains(customEQGains)
        gains[index] = min(12, max(-12, value))
        customEQGains = gains
    }
    @Published var loudnessNormalization: Bool {
        didSet {
            defaults.set(loudnessNormalization, forKey: "settings.loudness")
            AudioEnhancer.updateGains()
        }
    }
    /// 切歌淡入淡出秒数，0 = 关闭
    @Published var crossfadeSeconds: Double {
        didSet { defaults.set(crossfadeSeconds, forKey: "settings.crossfade") }
    }
    @Published var lyricsTheme: LyricsTheme {
        didSet { defaults.set(lyricsTheme.rawValue, forKey: "settings.lyricsTheme") }
    }
    @Published var appearance: AppearanceMode {
        didSet { defaults.set(appearance.rawValue, forKey: "settings.appearance") }
    }
    @Published var playbackRate: Float {
        didSet { defaults.set(playbackRate, forKey: "settings.rate") }
    }
    /// 全局默认歌词偏移（秒，正数 = 歌词提前高亮）。
    /// 默认 +0.1 秒提前量，补偿解码/渲染延迟，让高亮略早于歌声到达。
    @Published var defaultLyricOffset: Double {
        didSet { defaults.set(defaultLyricOffset, forKey: "settings.defaultLyricOffset") }
    }

    private let defaults = UserDefaults.standard

    private init() {
        wifiQuality = AudioQuality(rawValue: defaults.string(forKey: "settings.wifiQuality") ?? "") ?? .auto
        cellularQuality = AudioQuality(rawValue: defaults.string(forKey: "settings.cellularQuality") ?? "") ?? .auto
        eqPreset = EQPreset(rawValue: defaults.string(forKey: "settings.eqPreset") ?? "") ?? .original
        let savedCustom = (defaults.array(forKey: "settings.customEQGains") as? [Double]) ?? []
        customEQGains = Self.normalizedEQGains(savedCustom.map { Float($0) })
        loudnessNormalization = defaults.bool(forKey: "settings.loudness")
        crossfadeSeconds = defaults.double(forKey: "settings.crossfade")
        lyricsTheme = LyricsTheme(rawValue: defaults.string(forKey: "settings.lyricsTheme") ?? "") ?? .flow
        appearance = AppearanceMode(rawValue: defaults.string(forKey: "settings.appearance") ?? "") ?? .dark
        let rate = defaults.float(forKey: "settings.rate")
        playbackRate = rate > 0 ? rate : 1.0
        // 首次启动（无保存值）用 +0.1 秒提前量；用户调过则尊重保存值（含 0）
        if defaults.object(forKey: "settings.defaultLyricOffset") == nil {
            defaultLyricOffset = 0.1
        } else {
            defaultLyricOffset = defaults.double(forKey: "settings.defaultLyricOffset")
        }
    }

    // MARK: - 每曲歌词偏移覆盖（按 track.id 存本机 UserDefaults）

    private static let lyricOffsetsKey = "settings.lyricOffsetsByTrack"

    /// 某曲单独调过的偏移；没调过返回 nil（用全局默认）。
    func lyricOffsetOverride(forTrackID trackID: String) -> Double? {
        let dict = defaults.dictionary(forKey: Self.lyricOffsetsKey) as? [String: Double]
        return dict?[trackID]
    }

    func setLyricOffsetOverride(_ value: Double, forTrackID trackID: String) {
        var dict = (defaults.dictionary(forKey: Self.lyricOffsetsKey) as? [String: Double]) ?? [:]
        dict[trackID] = value
        defaults.set(dict, forKey: Self.lyricOffsetsKey)
    }

    func clearLyricOffsetOverride(forTrackID trackID: String) {
        var dict = (defaults.dictionary(forKey: Self.lyricOffsetsKey) as? [String: Double]) ?? [:]
        dict.removeValue(forKey: trackID)
        defaults.set(dict, forKey: Self.lyricOffsetsKey)
    }

    /// 某曲实际生效的偏移：每曲覆盖优先，否则全局默认。
    func effectiveLyricOffset(forTrackID trackID: String) -> Double {
        lyricOffsetOverride(forTrackID: trackID) ?? defaultLyricOffset
    }

    /// 当前网络下实际使用的音质档位（已解析“自动”）。
    var currentQuality: AudioQuality {
        let monitor = NetworkMonitor.shared
        if monitor.isWiFi {
            return wifiQuality.resolved(isWiFi: true)
        }
        if monitor.isCellular {
            return cellularQuality.resolved(isWiFi: false)
        }
        return wifiQuality.resolved(isWiFi: true)
    }

    var currentQualityDescription: String {
        let monitor = NetworkMonitor.shared
        let network = monitor.isWiFi ? "Wi-Fi" : (monitor.isCellular ? "移动网络" : "当前网络")
        return "\(network) · \(currentQuality.rawValue)"
    }
}
