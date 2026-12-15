import Foundation
import AVFoundation
import MediaToolbox

// MARK: - 音质优化：均衡器 + 响度均衡
//
// 通过 MTAudioProcessingTap 在播放链路中做真实的数字信号处理：
// 5 段双二阶滤波器（低架 / 峰值×3 / 高架）实现均衡器预设，
// 响度均衡用滑动 RMS 估计做动态增益 + 软限幅，避免忽大忽小和爆音。
// 处理只发生在设备本地，不联网、不收集任何数据。

private struct Biquad {
    var b0: Float = 1, b1: Float = 0, b2: Float = 0
    var a1: Float = 0, a2: Float = 0
    var x1: Float = 0, x2: Float = 0, y1: Float = 0, y2: Float = 0

    mutating func process(_ x: Float) -> Float {
        let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        x2 = x1; x1 = x
        y2 = y1; y1 = y
        return y
    }

    static func peaking(sampleRate: Float, frequency: Float, q: Float, gainDB: Float) -> Biquad {
        let a = powf(10, gainDB / 40)
        let w0 = 2 * Float.pi * frequency / sampleRate
        let alpha = sinf(w0) / (2 * q)
        let cosw = cosf(w0)
        let b0 = 1 + alpha * a
        let b1 = -2 * cosw
        let b2 = 1 - alpha * a
        let a0 = 1 + alpha / a
        let a1 = -2 * cosw
        let a2 = 1 - alpha / a
        return Biquad(b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0)
    }

    static func lowShelf(sampleRate: Float, frequency: Float, gainDB: Float) -> Biquad {
        let a = powf(10, gainDB / 40)
        let w0 = 2 * Float.pi * frequency / sampleRate
        let alpha = sinf(w0) / 2 * sqrtf(2)
        let cosw = cosf(w0)
        let twoSqrtAAlpha = 2 * sqrtf(a) * alpha
        let b0 = a * ((a + 1) - (a - 1) * cosw + twoSqrtAAlpha)
        let b1 = 2 * a * ((a - 1) - (a + 1) * cosw)
        let b2 = a * ((a + 1) - (a - 1) * cosw - twoSqrtAAlpha)
        let a0 = (a + 1) + (a - 1) * cosw + twoSqrtAAlpha
        let a1 = -2 * ((a - 1) + (a + 1) * cosw)
        let a2 = (a + 1) + (a - 1) * cosw - twoSqrtAAlpha
        return Biquad(b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0)
    }

    static func highShelf(sampleRate: Float, frequency: Float, gainDB: Float) -> Biquad {
        let a = powf(10, gainDB / 40)
        let w0 = 2 * Float.pi * frequency / sampleRate
        let alpha = sinf(w0) / 2 * sqrtf(2)
        let cosw = cosf(w0)
        let twoSqrtAAlpha = 2 * sqrtf(a) * alpha
        let b0 = a * ((a + 1) + (a - 1) * cosw + twoSqrtAAlpha)
        let b1 = -2 * a * ((a - 1) + (a + 1) * cosw)
        let b2 = a * ((a + 1) + (a - 1) * cosw - twoSqrtAAlpha)
        let a0 = (a + 1) - (a - 1) * cosw + twoSqrtAAlpha
        let a1 = 2 * ((a - 1) - (a + 1) * cosw)
        let a2 = (a + 1) - (a - 1) * cosw - twoSqrtAAlpha
        return Biquad(b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0)
    }
}

private final class EQProcessor {
    static let bandFrequencies: [Float] = [60, 230, 910, 3600, 14000]

    var sampleRate: Float = 44100
    var channels: Int = 2
    var isNonInterleaved: Bool = true
    // filters[channel][band]
    var filters: [[Biquad]] = []
    var appliedGains: [Float] = []
    var loudnessGain: Float = 1.0
    var smoothedRMS: Float = 0

    func prepare(format: AudioStreamBasicDescription) {
        sampleRate = Float(format.mSampleRate)
        channels = max(1, Int(format.mChannelsPerFrame))
        isNonInterleaved = (format.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        rebuildFilters(gains: AudioEnhancer.currentGains)
    }

    func rebuildFilters(gains: [Float]) {
        appliedGains = gains
        filters = (0..<channels).map { _ in
            Self.bandFrequencies.enumerated().map { index, frequency in
                let gain = index < gains.count ? gains[index] : 0
                switch index {
                case 0: return Biquad.lowShelf(sampleRate: sampleRate, frequency: frequency, gainDB: gain)
                case 4: return Biquad.highShelf(sampleRate: sampleRate, frequency: frequency, gainDB: gain)
                default: return Biquad.peaking(sampleRate: sampleRate, frequency: frequency, q: 1.0, gainDB: gain)
                }
            }
        }
    }

    func process(bufferList: UnsafeMutablePointer<AudioBufferList>, frameCount: Int) {
        let gains = AudioEnhancer.currentGains
        if gains != appliedGains {
            rebuildFilters(gains: gains)
        }
        let loudness = AudioEnhancer.loudnessEnabled
        let eqActive = gains.contains { $0 != 0 }
        if !eqActive && !loudness { return }

        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        // 先估计本块 RMS（响度均衡用）
        var sumSquares: Float = 0
        var sampleCount = 0
        for buffer in buffers {
            guard let data = buffer.mData else { continue }
            let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
            let samples = data.assumingMemoryBound(to: Float.self)
            var i = 0
            while i < count {
                sumSquares += samples[i] * samples[i]
                sampleCount += 1
                i += 4 // 抽样估计即可
            }
        }
        if loudness && sampleCount > 0 {
            let rms = sqrtf(sumSquares / Float(sampleCount))
            smoothedRMS = smoothedRMS * 0.92 + rms * 0.08
            if smoothedRMS > 0.001 {
                let targetRMS: Float = 0.16
                let desired = min(max(targetRMS / smoothedRMS, 0.5), 2.2)
                loudnessGain += (desired - loudnessGain) * 0.05
            }
        } else {
            loudnessGain = 1.0
        }

        // EQ 预增益补偿，避免提升频段后削波
        let maxBoost = gains.max() ?? 0
        let preGain: Float = maxBoost > 0 ? powf(10, -maxBoost / 20) : 1.0
        let totalGain = preGain * loudnessGain

        if isNonInterleaved {
            for channel in 0..<min(channels, buffers.count) {
                guard let data = buffers[channel].mData else { continue }
                let count = Int(buffers[channel].mDataByteSize) / MemoryLayout<Float>.size
                let samples = data.assumingMemoryBound(to: Float.self)
                for frame in 0..<min(frameCount, count) {
                    var value = samples[frame]
                    if eqActive {
                        for band in filters[channel].indices {
                            value = filters[channel][band].process(value)
                        }
                    }
                    samples[frame] = softClip(value * totalGain)
                }
            }
        } else {
            guard let buffer = buffers.first, let data = buffer.mData else { return }
            let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
            let samples = data.assumingMemoryBound(to: Float.self)
            let channelCount = max(1, channels)
            var frame = 0
            while frame < frameCount {
                for channel in 0..<channelCount {
                    let index = frame * channelCount + channel
                    guard index < count else { break }
                    var value = samples[index]
                    if eqActive, channel < filters.count {
                        for band in filters[channel].indices {
                            value = filters[channel][band].process(value)
                        }
                    }
                    samples[index] = softClip(value * totalGain)
                }
                frame += 1
            }
        }
    }

    private func softClip(_ x: Float) -> Float {
        // tanh 软限幅，正常电平几乎无失真，峰值不爆音
        return tanhf(x)
    }
}

enum AudioEnhancer {
    /// 当前 EQ 增益（音频线程读取，设置变化时更新；简单值替换，无锁）
    static var currentGains: [Float] = EQPreset.original.gains
    static var loudnessEnabled: Bool = false

    static func updateGains() {
        currentGains = AppSettings.shared.eqPreset.gains
        loudnessEnabled = AppSettings.shared.loudnessNormalization
    }

    static var isActive: Bool {
        AppSettings.shared.eqPreset != .original || AppSettings.shared.loudnessNormalization
    }

    /// 为播放项挂上 EQ/响度处理。失败时静默跳过，绝不影响正常播放。
    static func apply(to item: AVPlayerItem) {
        updateGains()
        let asset = item.asset
        Task {
            let tracks: [AVAssetTrack]
            if #available(iOS 15.0, *) {
                tracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
            } else {
                tracks = asset.tracks(withMediaType: .audio)
            }
            guard let track = tracks.first, let tap = makeTap() else { return }
            let parameters = AVMutableAudioMixInputParameters(track: track)
            parameters.audioTapProcessor = tap
            let mix = AVMutableAudioMix()
            mix.inputParameters = [parameters]
            await MainActor.run {
                item.audioMix = mix
            }
        }
    }

    private static func makeTap() -> MTAudioProcessingTap? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: UnsafeMutableRawPointer(Unmanaged.passRetained(EQProcessor()).toOpaque()),
            init: { _, clientInfo, tapStorageOut in
                tapStorageOut.pointee = clientInfo
            },
            finalize: { tap in
                let storage = MTAudioProcessingTapGetStorage(tap)
                Unmanaged<EQProcessor>.fromOpaque(storage).release()
            },
            prepare: { tap, _, processingFormat in
                let storage = MTAudioProcessingTapGetStorage(tap)
                let processor = Unmanaged<EQProcessor>.fromOpaque(storage).takeUnretainedValue()
                processor.prepare(format: processingFormat.pointee)
            },
            unprepare: { _ in },
            process: { tap, numberFrames, _, bufferListInOut, numberFramesOut, flagsOut in
                var flags: MTAudioProcessingTapFlags = []
                let status = MTAudioProcessingTapGetSourceAudio(
                    tap, numberFrames, bufferListInOut, &flags, nil, numberFramesOut
                )
                if status != noErr { return }
                flagsOut.pointee = flags
                let storage = MTAudioProcessingTapGetStorage(tap)
                let processor = Unmanaged<EQProcessor>.fromOpaque(storage).takeUnretainedValue()
                processor.process(bufferList: bufferListInOut, frameCount: Int(numberFramesOut.pointee))
            }
        )
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault, &callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects,
            &tap
        )
        return status == noErr ? tap : nil
    }
}
