import Foundation

/// 本地音乐文件内嵌逐字歌词：解析 ID3v2 的 SYLT 帧
/// （Synchronised lyrics/text，逐字/逐音节时间戳），按行合并后
/// 喂给现有逐字歌词渲染（LyricLine.words，三主题共用）。
///
/// 自己实现的 ID3v2.2 / 2.3 / 2.4 帧遍历，只读文件头部的标签区，
/// 不读整首音频；无 SYLT、时间戳格式不是毫秒、或解析不出有效
/// 逐字行时返回空数组，调用方保持原有 .lrc / 网络歌词逻辑不变。
///
/// SYLT 帧结构（ID3v2.3 §4.10 / v2.4 §4.9）：
///   文本编码 1 字节、语言 3 字节、时间戳格式 1 字节
///   （1 = MPEG 帧数，2 = 毫秒）、内容类型 1 字节
///   （1 = 歌词）、内容描述符（按编码空终止），其后重复：
///   文本（按编码空终止）+ 4 字节大端时间戳。
/// 逐音节条目通常以文本内的换行符标记行尾，据此合并成行；
/// 完全没有换行时按条目间的大间隔（间奏）分行兜底。
enum EmbeddedLyricsParser {

    /// 标签区读取上限：内嵌大封面时标签可达数 MB，超过此限
    /// 直接放弃内嵌歌词（回退 .lrc），避免切歌时读入过大文件。
    private static let maxTagBytes = 32 * 1024 * 1024
    /// 时间钳制上限：24 小时（毫秒），与 WordLyricsParser 一致。
    private static let maxTimeMs: Double = 86_400_000
    /// 无换行标记时的分行间隔阈值（秒）：逐音节间隔远小于此，
    /// 达到此间隔基本是间奏/换行。
    private static let lineGapSeconds: Double = 4.0

    /// 读取本地文件内嵌 SYLT 并返回逐字歌词行；无则空数组。
    static func syltLines(fileURL: URL) -> [LyricLine] {
        guard let tag = readID3Tag(fileURL: fileURL) else { return [] }
        let frames = syltFrames(in: tag)
        // 多个 SYLT 时优先内容类型 1（歌词），其次任意可用帧
        let ordered = frames.sorted {
            ($0.contentType == 1 ? 0 : 1) < ($1.contentType == 1 ? 0 : 1)
        }
        for frame in ordered {
            let lines = lines(from: frame.entries)
            if WordLyricsParser.hasWordTiming(lines) {
                return lines
            }
        }
        return []
    }

    // MARK: - ID3v2 标签读取

    private struct Tag {
        var versionMajor: Int
        var body: [UInt8]
    }

    /// 只读文件头部：10 字节头 + 标签体（钳制上限内）。
    private static func readID3Tag(fileURL: URL) -> Tag? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            return nil
        }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 10),
              header.count == 10 else {
            return nil
        }
        let h = [UInt8](header)
        // "ID3" + 主版本 2/3/4 + 修订版 + 标志 + synchsafe 标签体大小
        guard h[0] == 0x49, h[1] == 0x44, h[2] == 0x33,
              (2...4).contains(Int(h[3])),
              h[6] & 0x80 == 0, h[7] & 0x80 == 0,
              h[8] & 0x80 == 0, h[9] & 0x80 == 0 else {
            return nil
        }
        let bodySize = (Int(h[6]) << 21) | (Int(h[7]) << 14)
            | (Int(h[8]) << 7) | Int(h[9])
        guard bodySize > 0, bodySize <= maxTagBytes else { return nil }
        guard let bodyData = try? handle.read(upToCount: bodySize),
              !bodyData.isEmpty else {
            return nil
        }
        var body = [UInt8](bodyData)
        // 非同步化（unsynchronisation）：0xFF 0x00 还原为 0xFF。
        // v2.2/v2.3 为整标签标志位 0x80；v2.4 可逐帧标记，
        // 整标签标志同样在 0x80，这里统一整标签还原——逐帧
        // 标记的 v2.4 文件极少见，还原后帧遍历失败即回退，
        // 不会产出错误歌词。
        if h[5] & 0x80 != 0 {
            body = deunsynchronise(body)
        }
        // 扩展头（标志 0x40）：v2.3 为 4 字节大端大小（不含
        // 大小字段本身）+ 2 字节标志 + 4 字节填充大小；
        // v2.4 为 synchsafe 大小（含大小字段本身）。v2.2 无扩展头。
        var offset = 0
        if h[5] & 0x40 != 0, Int(h[3]) >= 3, body.count >= 4 {
            if h[3] == 3 {
                let extSize = be32(body, at: 0)
                offset = 4 + extSize
            } else {
                offset = synchsafe(body, at: 0)
            }
            guard offset >= 0, offset < body.count else { return nil }
            body = Array(body[offset...])
        }
        return Tag(versionMajor: Int(h[3]), body: body)
    }

    private static func deunsynchronise(_ bytes: [UInt8]) -> [UInt8] {
        var result: [UInt8] = []
        result.reserveCapacity(bytes.count)
        var index = 0
        while index < bytes.count {
            result.append(bytes[index])
            if bytes[index] == 0xFF, index + 1 < bytes.count,
               bytes[index + 1] == 0x00 {
                index += 1 // 跳过插入的 0x00
            }
            index += 1
        }
        return result
    }

    private static func be32(_ bytes: [UInt8], at offset: Int) -> Int {
        guard offset + 4 <= bytes.count else { return 0 }
        return (Int(bytes[offset]) << 24) | (Int(bytes[offset + 1]) << 16)
            | (Int(bytes[offset + 2]) << 8) | Int(bytes[offset + 3])
    }

    private static func synchsafe(_ bytes: [UInt8], at offset: Int) -> Int {
        guard offset + 4 <= bytes.count else { return 0 }
        return (Int(bytes[offset] & 0x7F) << 21)
            | (Int(bytes[offset + 1] & 0x7F) << 14)
            | (Int(bytes[offset + 2] & 0x7F) << 7)
            | Int(bytes[offset + 3] & 0x7F)
    }

    // MARK: - 帧遍历

    private struct SYLTFrame {
        var contentType: Int
        var entries: [(text: String, startSeconds: Double)]
    }

    /// 遍历帧，只收集 SYLT（v2.2 为 SLT）。帧头形状：
    /// v2.2：3 字符 ID + 3 字节大端大小；v2.3：4 字符 ID +
    /// 4 字节大端大小 + 2 字节标志；v2.4：大小为 synchsafe。
    /// 遇到填充零或非法帧头即停（其后不再有有效帧）。
    private static func syltFrames(in tag: Tag) -> [SYLTFrame] {
        let body = tag.body
        var frames: [SYLTFrame] = []
        var offset = 0
        let headerSize = tag.versionMajor == 2 ? 6 : 10
        while offset + headerSize <= body.count {
            let idLength = tag.versionMajor == 2 ? 3 : 4
            let idBytes = Array(body[offset..<(offset + idLength)])
            // 帧 ID 只含大写字母与数字；全零是填充区，结束遍历
            guard idBytes.allSatisfy({
                ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x30 && $0 <= 0x39)
            }) else { break }
            let frameID = String(bytes: idBytes, encoding: .ascii) ?? ""
            let size: Int
            if tag.versionMajor == 2 {
                size = (Int(body[offset + 3]) << 16)
                    | (Int(body[offset + 4]) << 8)
                    | Int(body[offset + 5])
            } else if tag.versionMajor == 3 {
                size = be32(body, at: offset + 4)
            } else {
                size = synchsafe(body, at: offset + 4)
            }
            let payloadStart = offset + headerSize
            guard size >= 0, payloadStart + size <= body.count else { break }
            if frameID == "SYLT" || frameID == "SLT" {
                let payload = Array(body[payloadStart..<(payloadStart + size)])
                if let frame = parseSYLT(payload) {
                    frames.append(frame)
                }
            }
            offset = payloadStart + size
        }
        return frames
    }

    // MARK: - SYLT 帧解析

    private static func parseSYLT(_ payload: [UInt8]) -> SYLTFrame? {
        // 编码 1 + 语言 3 + 时间戳格式 1 + 内容类型 1 = 6 字节头
        guard payload.count > 6 else { return nil }
        let encoding = payload[0]
        // 时间戳格式只接受 2（毫秒）；1（MPEG 帧数）需采样率
        // 才能换算，猜测会整体错位，如实放弃回退 .lrc
        guard payload[4] == 2 else { return nil }
        let contentType = Int(payload[5])
        var cursor = 6
        // 内容描述符：空终止字符串，跳过
        guard let descriptor = readTerminated(payload, from: cursor,
                                              encoding: encoding) else {
            return nil
        }
        cursor = descriptor.nextOffset

        var entries: [(text: String, startSeconds: Double)] = []
        while cursor < payload.count {
            guard let item = readTerminated(payload, from: cursor,
                                            encoding: encoding) else {
                break
            }
            cursor = item.nextOffset
            guard cursor + 4 <= payload.count else { break }
            let ms = Double(be32(payload, at: cursor))
            cursor += 4
            guard ms.isFinite, ms >= 0, ms <= maxTimeMs else { continue }
            entries.append((text: item.text, startSeconds: ms / 1000.0))
        }
        guard !entries.isEmpty else { return nil }
        return SYLTFrame(contentType: contentType, entries: entries)
    }

    /// 按 ID3 文本编码读一个空终止字符串。
    /// 编码：0 = ISO-8859-1，1 = UTF-16（带 BOM），
    /// 2 = UTF-16BE，3 = UTF-8。UTF-16 终止符为对齐的双零字节。
    private static func readTerminated(_ bytes: [UInt8], from start: Int,
                                       encoding: UInt8)
        -> (text: String, nextOffset: Int)? {
        guard start <= bytes.count else { return nil }
        switch encoding {
        case 0, 3:
            var end = start
            while end < bytes.count, bytes[end] != 0 { end += 1 }
            guard end < bytes.count else { return nil }
            let slice = Array(bytes[start..<end])
            let text = encoding == 3
                ? String(bytes: slice, encoding: .utf8)
                    ?? String(decoding: slice, as: UTF8.self)
                : String(bytes: slice, encoding: .isoLatin1) ?? ""
            return (text: text, nextOffset: end + 1)
        case 1, 2:
            var end = start
            while end + 1 < bytes.count {
                if bytes[end] == 0, bytes[end + 1] == 0 { break }
                end += 2
            }
            guard end + 1 < bytes.count else { return nil }
            let slice = Array(bytes[start..<end])
            let text: String
            if encoding == 1 {
                // UTF-16 带 BOM：String.Encoding.utf16 按 BOM 定字节序，
                // 无 BOM 时按大端（规范要求带 BOM，缺失属异常文件）
                text = String(bytes: slice, encoding: .utf16) ?? ""
            } else {
                text = String(bytes: slice, encoding: .utf16BigEndian) ?? ""
            }
            return (text: text, nextOffset: end + 2)
        default:
            return nil
        }
    }

    // MARK: - 按行合并

    /// 把逐字/逐音节条目合并成行：
    /// - 文本内含换行符（\n 或 \r\n）时，换行处断行；
    /// - 全文无换行时，条目间隔 ≥ lineGapSeconds 处断行兜底；
    /// - 字结束时间取下一字开始（同行内），行尾字取下一行
    ///   开始或自身开始 + 估算时长，钳制不越过下一行。
    private static func lines(
        from entries: [(text: String, startSeconds: Double)]
    ) -> [LyricLine] {
        let sorted = entries.sorted { $0.startSeconds < $1.startSeconds }
        let hasNewline = sorted.contains {
            $0.text.contains("\n") || $0.text.contains("\r")
        }

        var rawLines: [[LyricWord]] = []
        var current: [LyricWord] = []
        var previousStart: Double? = nil

        func flush() {
            if !current.isEmpty {
                rawLines.append(current)
                current = []
            }
        }

        for entry in sorted {
            // 无换行标记的兜底分行（间奏间隔）
            if !hasNewline, let previous = previousStart,
               entry.startSeconds - previous >= lineGapSeconds {
                flush()
            }
            previousStart = entry.startSeconds

            // 条目文本可能含换行：逐段处理，换行即断行。
            // 同一条目内换行后的文字与换行前同时间戳（音节级
            // 标记通常换行附在行尾字后，后段为空）。
            let segments = entry.text
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .components(separatedBy: "\n")
            for (index, segment) in segments.enumerated() {
                if index > 0 { flush() }
                if !segment.isEmpty {
                    current.append(LyricWord(text: segment,
                                             start: entry.startSeconds,
                                             end: entry.startSeconds))
                }
            }
        }
        flush()
        guard !rawLines.isEmpty else { return [] }

        // 填字/行结束时间并组装 LyricLine
        var result: [LyricLine] = []
        result.reserveCapacity(rawLines.count)
        for (lineIndex, words) in rawLines.enumerated() {
            let nextLineStart = lineIndex + 1 < rawLines.count
                ? rawLines[lineIndex + 1].first?.start : nil
            var filled: [LyricWord] = []
            filled.reserveCapacity(words.count)
            for (wordIndex, word) in words.enumerated() {
                var end: Double
                if wordIndex + 1 < words.count {
                    end = words[wordIndex + 1].start
                } else if let nextLineStart = nextLineStart {
                    end = nextLineStart
                } else {
                    // 最后一行行尾字：无后续时间戳，估算 1 秒
                    end = word.start + 1.0
                }
                // 钳制：结束不早于开始、不越过下一行开始
                end = max(end, word.start)
                if let nextLineStart = nextLineStart {
                    end = min(end, max(nextLineStart, word.start))
                }
                filled.append(LyricWord(text: word.text,
                                        start: word.start, end: end))
            }
            let joined = filled.map { $0.text }.joined()
            let display = joined.trimmingCharacters(in: .whitespaces)
            guard let first = filled.first else { continue }
            if display.isEmpty {
                // 纯空白行转间奏行，与逐字解析器口径一致
                result.append(LyricLine(time: first.start, text: "♪",
                                        endTime: nextLineStart, words: []))
            } else {
                result.append(LyricLine(
                    time: first.start,
                    text: display,
                    endTime: nextLineStart ?? filled.last?.end,
                    words: filled))
            }
        }
        // 连续间奏只保留一个；去掉开头无意义的间奏行
        var deduped: [LyricLine] = []
        for line in result {
            if line.text == "♪" {
                if deduped.isEmpty || deduped.last?.text == "♪" { continue }
            }
            deduped.append(line)
        }
        return deduped
    }
}
