import Foundation
import Compression

/// 逐字歌词统一解析器：网易 YRC / 酷狗 KRC / QQ QRC 明文共用一套逻辑。
///
/// 三种格式行头一致：`[行始ms,行长ms]`，区别只在字标签：
/// - YRC（网易）：`(字始ms,字长ms,0)字`，标签在字前，时间为绝对毫秒；
/// - KRC（酷狗）：`<偏移ms,字长ms,0>字`，标签在字前，偏移相对行始；
/// - QRC（QQ）：`字(字始ms,字长ms)`，文本在标签前，时间为绝对毫秒。
///
/// 注意 QRC 这里只做明文解析：QQ 下发的 QRC 密文是非标准 3DES
/// （密钥与标准 3DES 的密钥扩展不同），CommonCrypto 无法直接解，
/// 本版不做 QRC 解密，QQ 保持行级歌词；将来若补上解密，
/// 明文可直接喂给本解析器。
///
/// 兼容处理：
/// - `[offset:±毫秒]` 全局偏移，约定与 LyricsParser 一致：
///   effective = tag - offset/1000（offset 为正表示歌词整体提前）；
/// - `[language:base64]`（KRC 译文段）：JSON content 中 type=1 为翻译，
///   lyricContent 按行下标对应填入 translation（type=0 是音译，忽略）；
/// - 字文本保留尾随空格，拼接即整行文本；
/// - 行内无字标签时降级为整行（words 为空），空行转间奏行「♪」，
///   连续间奏只保留一个；
/// - `[ti:]` 等元信息行、YRC 的 JSON 作词作曲行直接跳过。
/// 解析不出任何 `[ms,ms]` 行时返回空数组，调用方回退行级 LRC 解析。
enum WordLyricsParser {

    /// 时间钳制上限：24 小时（毫秒）。inf / 超大值一律视为异常。
    private static let maxTimeMs: Double = 86_400_000

    /// 是否算逐字成功：至少一行非间奏且带逐字时间。
    /// 只有行头、没有字标签的解析结果不算逐字，调用方回退行级。
    static func hasWordTiming(_ lines: [LyricLine]) -> Bool {
        lines.contains { $0.text != "♪" && !$0.words.isEmpty }
    }

    // 字标签正则（编译一次复用；NSRegularExpression 匹配是线程安全的）
    private static let krcTagRegex = try? NSRegularExpression(
        pattern: "<(\\d+),(\\d+),\\d+>")
    private static let yrcTagRegex = try? NSRegularExpression(
        pattern: "\\((\\d+),(\\d+),\\d+\\)")
    private static let qrcTagRegex = try? NSRegularExpression(
        pattern: "\\((\\d+),(\\d+)\\)")

    static func parse(_ text: String) -> [LyricLine] {
        var source = text
        if source.hasPrefix("\u{FEFF}") {
            source.removeFirst()
        }

        var offsetSeconds: Double = 0
        var languageTranslations: [String]? = nil
        // 先收集原始行：译文按文件内行序对应，必须在排序/去重前对齐下标
        var rawLines: [(startMs: Double, durationMs: Double, body: String)] = []

        for rawLine in source.components(separatedBy: .newlines) {
            let line = String(rawLine.drop(while: {
                $0 == " " || $0 == "\t" || $0 == "\u{FEFF}"
            }))
            guard line.hasPrefix("["),
                  let close = line.firstIndex(of: "]") else {
                // 非 [..] 开头：元信息裸行、YRC 的 JSON 制作人员行等，跳过
                continue
            }
            let tag = String(line[line.index(after: line.startIndex)..<close])
            let body = String(line[line.index(after: close)...])
            if tag.lowercased().hasPrefix("offset:") {
                let valueText = tag.dropFirst("offset:".count)
                    .trimmingCharacters(in: .whitespaces)
                // inf / 超大 offset 钳制到 ±1 小时
                if let value = Double(valueText), value.isFinite {
                    offsetSeconds = min(max(value, -3_600_000), 3_600_000) / 1000.0
                }
            } else if tag.lowercased().hasPrefix("language:") {
                let payload = String(tag.dropFirst("language:".count))
                    .trimmingCharacters(in: .whitespaces)
                languageTranslations = decodeLanguageTranslations(payload)
            } else if let head = parseLineHead(tag) {
                rawLines.append((startMs: head.startMs,
                                 durationMs: head.durationMs, body: body))
            }
            // [ti:]、[ar:]、[hash:]、[total:] 等元信息忽略
        }
        guard !rawLines.isEmpty else { return [] }

        var lines: [LyricLine] = []
        lines.reserveCapacity(rawLines.count)
        for (index, raw) in rawLines.enumerated() {
            var words = parseWords(body: raw.body, lineStartMs: raw.startMs,
                                   offsetSeconds: offsetSeconds)
            let joined = words.isEmpty
                ? plainText(raw.body)
                : words.map { $0.text }.joined()
            var displayText = joined.trimmingCharacters(in: .whitespaces)
            if displayText.isEmpty {
                displayText = "♪"
                words = []
            }
            var line = LyricLine(
                time: max(0, raw.startMs / 1000.0 - offsetSeconds),
                text: displayText,
                endTime: raw.durationMs > 0
                    ? max(0, (raw.startMs + raw.durationMs) / 1000.0 - offsetSeconds)
                    : nil,
                words: words)
            if let translations = languageTranslations,
               index < translations.count {
                let translation = translations[index]
                    .trimmingCharacters(in: .whitespaces)
                if !translation.isEmpty, translation != displayText {
                    line.translation = translation
                }
            }
            lines.append(line)
        }

        // 文件本身通常已按时间排序，仍排序兜底；连续间奏行只留一个
        var result: [LyricLine] = []
        for line in lines.sorted(by: { $0.time < $1.time }) {
            if line.text == "♪", result.last?.text == "♪" {
                continue
            }
            result.append(line)
        }
        return result
    }

    /// 把行级译文（网易 ytlrc / tlyric 解析结果）按行时间对应填入。
    /// 两边都已按时间排序，双指针找最近行；偏差超过 0.6 秒视为无对应
    /// 译文，不硬凑，避免译文串行。已有 translation 的行不覆盖。
    static func applyTranslations(_ translations: [LyricLine],
                                  to lines: inout [LyricLine]) {
        let usable = translations.filter { !$0.text.isEmpty && $0.text != "♪" }
        guard !usable.isEmpty, !lines.isEmpty else { return }
        var pointer = 0
        for index in lines.indices {
            while pointer + 1 < usable.count,
                  abs(usable[pointer + 1].time - lines[index].time)
                    <= abs(usable[pointer].time - lines[index].time) {
                pointer += 1
            }
            guard abs(usable[pointer].time - lines[index].time) <= 0.6,
                  lines[index].translation == nil else { continue }
            let translation = usable[pointer].text
                .trimmingCharacters(in: .whitespaces)
            if !translation.isEmpty, translation != lines[index].text {
                lines[index].translation = translation
            }
        }
    }

    // MARK: - 行头与字标签

    /// 解析行头 "始ms,长ms"；不是这种形状（如 "00:12.34"）返回 nil。
    private static func parseLineHead(_ tag: String)
        -> (startMs: Double, durationMs: Double)? {
        let parts = tag.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let start = Double(parts[0].trimmingCharacters(in: .whitespaces)),
              let duration = Double(parts[1].trimmingCharacters(in: .whitespaces)),
              start.isFinite, duration.isFinite,
              start >= 0, duration >= 0,
              start <= maxTimeMs, duration <= maxTimeMs else {
            return nil
        }
        return (startMs: start, durationMs: duration)
    }

    private struct WordTag {
        var startMs: Double
        var durationMs: Double
        var range: Range<String.Index>
    }

    private static func wordTags(in body: String,
                                 regex: NSRegularExpression?) -> [WordTag] {
        guard let regex = regex else { return [] }
        let nsBody = body as NSString
        let fullRange = NSRange(location: 0, length: nsBody.length)
        return regex.matches(in: body, range: fullRange).compactMap { match in
            guard match.numberOfRanges >= 3,
                  let range = Range(match.range, in: body),
                  let start = Double(nsBody.substring(with: match.range(at: 1))),
                  let duration = Double(nsBody.substring(with: match.range(at: 2))),
                  start.isFinite, duration.isFinite,
                  start >= 0, duration >= 0,
                  start <= maxTimeMs, duration <= maxTimeMs
            else { return nil }
            return WordTag(startMs: start, durationMs: duration, range: range)
        }
    }

    /// 按标签形状判格式：尖括号三段 = KRC，圆括号三段 = YRC，
    /// 圆括号两段 = QRC；都没有则无逐字信息，返回空数组降级整行。
    private static func parseWords(body: String, lineStartMs: Double,
                                   offsetSeconds: Double) -> [LyricWord] {
        let krcTags = wordTags(in: body, regex: krcTagRegex)
        if !krcTags.isEmpty {
            // KRC 字时间是相对行始的偏移
            return tagThenTextWords(body: body, tags: krcTags,
                                    baseMs: lineStartMs,
                                    offsetSeconds: offsetSeconds)
        }
        let yrcTags = wordTags(in: body, regex: yrcTagRegex)
        if !yrcTags.isEmpty {
            return tagThenTextWords(body: body, tags: yrcTags, baseMs: 0,
                                    offsetSeconds: offsetSeconds)
        }
        let qrcTags = wordTags(in: body, regex: qrcTagRegex)
        if !qrcTags.isEmpty {
            return textThenTagWords(body: body, tags: qrcTags,
                                    offsetSeconds: offsetSeconds)
        }
        return []
    }

    /// YRC / KRC：标签在前，标签后到下一标签前（或行尾）是该字文本。
    /// baseMs 为字时间基准（KRC 传行始，YRC 传 0 表示绝对时间）。
    private static func tagThenTextWords(body: String, tags: [WordTag],
                                         baseMs: Double,
                                         offsetSeconds: Double) -> [LyricWord] {
        // 首个标签前的裸文本（异常格式）不丢弃，并入第一个字
        var pendingPrefix = ""
        if let first = tags.first {
            let prefix = String(body[body.startIndex..<first.range.lowerBound])
            if !prefix.trimmingCharacters(in: .whitespaces).isEmpty {
                pendingPrefix = prefix
            }
        }
        var words: [LyricWord] = []
        for (index, tag) in tags.enumerated() {
            let textEnd = index + 1 < tags.count
                ? tags[index + 1].range.lowerBound
                : body.endIndex
            let wordText = String(body[tag.range.upperBound..<textEnd])
            if wordText.isEmpty { continue }
            let start = max(0, (baseMs + tag.startMs) / 1000.0 - offsetSeconds)
            words.append(LyricWord(
                text: pendingPrefix + wordText,
                start: start,
                end: start + tag.durationMs / 1000.0))
            pendingPrefix = ""
        }
        return words.sorted(by: { $0.start < $1.start })
    }

    /// QRC：文本在前，文本后紧跟该字的时间标签；
    /// 最后一个标签后的残余文本（异常格式）并入最后一个字。
    private static func textThenTagWords(body: String, tags: [WordTag],
                                         offsetSeconds: Double) -> [LyricWord] {
        var words: [LyricWord] = []
        for (index, tag) in tags.enumerated() {
            let textStart = index == 0
                ? body.startIndex
                : tags[index - 1].range.upperBound
            var wordText = String(body[textStart..<tag.range.lowerBound])
            if index == tags.count - 1 {
                let trailing = String(body[tag.range.upperBound...])
                if !trailing.trimmingCharacters(in: .whitespaces).isEmpty {
                    wordText += trailing
                }
            }
            if wordText.isEmpty { continue }
            let start = max(0, tag.startMs / 1000.0 - offsetSeconds)
            words.append(LyricWord(
                text: wordText,
                start: start,
                end: start + tag.durationMs / 1000.0))
        }
        return words.sorted(by: { $0.start < $1.start })
    }

    /// 无逐字标签时的整行文本：剥掉残留的字标签形状，保留普通括号文本。
    private static func plainText(_ body: String) -> String {
        var text = body
        for regex in [krcTagRegex, yrcTagRegex, qrcTagRegex] {
            guard let regex = regex else { continue }
            let range = NSRange(text.startIndex..., in: text)
            text = regex.stringByReplacingMatches(
                in: text, range: range, withTemplate: "")
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    // MARK: - KRC language 译文段

    /// `[language:base64]` 解码：JSON 形如
    /// {"content":[{"type":1,"language":0,"lyricContent":[["译文行"],...]}]}，
    /// type=1 为翻译、type=0 为音译，只取翻译；lyricContent 每行是
    /// 字符串数组（通常一个元素），拼接后与歌词行按下标对应。
    private static func decodeLanguageTranslations(_ base64: String) -> [String]? {
        guard let data = Data(base64Encoded: base64,
                              options: .ignoreUnknownCharacters),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any],
              let content = dict["content"] as? [[String: Any]] else {
            return nil
        }
        for entry in content {
            let type = (entry["type"] as? NSNumber)?.intValue ?? -1
            guard type == 1,
                  let lyricContent = entry["lyricContent"] as? [Any] else {
                continue
            }
            return lyricContent.map { item in
                if let parts = item as? [Any] {
                    return parts.compactMap { $0 as? String }.joined()
                }
                return (item as? String) ?? ""
            }
        }
        return nil
    }
}

/// 酷狗 KRC 解密：content 为 base64，解码后跳过 4 字节 "krc1" 头，
/// 与 16 字节密钥循环异或，再 zlib inflate 得到 UTF-8 歌词文本。
enum KugouKRCDecoder {

    private static let key: [UInt8] = [
        0x40, 0x47, 0x61, 0x77, 0x5E, 0x32, 0x74, 0x47,
        0x51, 0x36, 0x31, 0x2D, 0xCE, 0xD2, 0x6E, 0x69
    ]

    static func decodeText(base64Content: String) -> String? {
        guard let data = Data(base64Encoded: base64Content,
                              options: .ignoreUnknownCharacters),
              data.count > 4 else {
            return nil
        }
        var bytes = [UInt8](data)
        if Array(bytes.prefix(4)) == [UInt8]("krc1".utf8) {
            bytes = Array(bytes.dropFirst(4))
        }
        for index in bytes.indices {
            bytes[index] ^= key[index % key.count]
        }
        guard let inflated = inflateZlib(bytes) else { return nil }
        if let text = String(bytes: inflated, encoding: .utf8) {
            return text
        }
        // 个别文件含非法 UTF-8 字节：有损解码保住可解析部分，
        // 而不是整份歌词丢弃回退行级
        return String(decoding: inflated, as: UTF8.self)
    }

    /// zlib inflate。Compression 框架的 COMPRESSION_ZLIB 实际是
    /// raw DEFLATE（RFC 1951），不认 zlib 的 2 字节头与 4 字节
    /// Adler32 尾，需先剥掉再喂给 compression_decode_buffer。
    private static func inflateZlib(_ bytes: [UInt8]) -> [UInt8]? {
        var payload = bytes
        if payload.count > 6, payload[0] == 0x78 {
            payload = Array(payload.dropFirst(2).dropLast(4))
        }
        guard !payload.isEmpty else { return nil }

        // 解压后大小未知：缓冲区从 64KB 起倍增重试，上限 16MB 防异常数据撑爆内存。
        // compression_decode_buffer 缓冲不足时返回 0 或写满容量，
        // 两种情况都靠加大容量重试区分；写不满容量即完整解出。
        // 边界：恰好解出 16MB 时写满容量无法与截断区分，故最后
        // 允许用 maxCapacity+1 的缓冲区试一次，写出 <=上限才接受；
        // 初始容量也钳到上限，避免大 payload 直接跳过循环。
        let maxCapacity = 16 * 1024 * 1024
        var capacity = min(max(64 * 1024, payload.count * 4), maxCapacity)
        while true {
            var output = [UInt8](repeating: 0, count: capacity)
            let written = output.withUnsafeMutableBufferPointer { dst -> Int in
                payload.withUnsafeBufferPointer { src -> Int in
                    guard let dstBase = dst.baseAddress,
                          let srcBase = src.baseAddress else { return 0 }
                    return compression_decode_buffer(
                        dstBase, capacity, srcBase, payload.count,
                        nil, COMPRESSION_ZLIB)
                }
            }
            if written > 0, written < capacity {
                return written <= maxCapacity
                    ? Array(output.prefix(written)) : nil
            }
            if capacity > maxCapacity {
                return nil
            }
            capacity = min(capacity * 2, maxCapacity + 1)
        }
    }
}

/// AMLL TTML 逐字歌词解析器（amll-ttml-db 社区库）。
/// 形状：<p begin="00:29.231" end="00:32.723"><span begin=.. end=..>故</span>…</p>，
/// 译文 span 带 ttm:role="x-translation"（整行译文，不进逐字）。
/// 用正则解析而非 XMLParser：TTML 带多命名空间且 span 可嵌套
/// （背景和声 x-bg），正则按 p 切行、按 span 取字足够且容错。
enum TTMLLyricsParser {

    private static let paragraphRegex = try? NSRegularExpression(
        pattern: "<p\\b([^>]*)>(.*?)</p>",
        options: [.dotMatchesLineSeparators])
    private static let spanRegex = try? NSRegularExpression(
        pattern: "<span\\b([^>]*)>([^<]*)</span>")
    private static let beginRegex = try? NSRegularExpression(
        pattern: "begin=\"([^\"]+)\"")
    private static let endRegex = try? NSRegularExpression(
        pattern: "end=\"([^\"]+)\"")

    static func parse(_ text: String) -> [LyricLine] {
        guard let paragraphRegex = paragraphRegex,
              let spanRegex = spanRegex else { return [] }
        let nsText = text as NSString
        var lines: [LyricLine] = []
        for match in paragraphRegex.matches(
            in: text, range: NSRange(location: 0, length: nsText.length)) {
            guard match.numberOfRanges >= 3 else { continue }
            let attrs = nsText.substring(with: match.range(at: 1))
            let body = nsText.substring(with: match.range(at: 2))
            guard let lineStart = timeAttribute(attrs, regex: beginRegex) else {
                continue
            }
            let lineEnd = timeAttribute(attrs, regex: endRegex)
            var words: [LyricWord] = []
            var translation: String? = nil
            let nsBody = body as NSString
            for span in spanRegex.matches(
                in: body, range: NSRange(location: 0, length: nsBody.length)) {
                guard span.numberOfRanges >= 3 else { continue }
                let spanAttrs = nsBody.substring(with: span.range(at: 1))
                let spanText = decodeEntities(
                    nsBody.substring(with: span.range(at: 2)))
                if spanAttrs.contains("x-translation") {
                    let trimmed = spanText.trimmingCharacters(
                        in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { translation = trimmed }
                    continue
                }
                if spanAttrs.contains("x-roman") { continue }
                guard !spanText.isEmpty,
                      let start = timeAttribute(spanAttrs, regex: beginRegex)
                else { continue }
                let end = timeAttribute(spanAttrs, regex: endRegex)
                    ?? lineEnd ?? (start + 0.3)
                words.append(LyricWord(text: spanText, start: start,
                                       end: max(end, start)))
            }
            words.sort { $0.start < $1.start }
            let joined = words.map { $0.text }.joined()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if joined.isEmpty {
                // 无逐字 span 的行：剥标签取整行文本降级行级
                let plain = stripTags(body).trimmingCharacters(
                    in: .whitespacesAndNewlines)
                if plain.isEmpty { continue }
                lines.append(LyricLine(time: lineStart, text: plain,
                                       endTime: lineEnd,
                                       translation: translation))
            } else {
                lines.append(LyricLine(time: lineStart, text: joined,
                                       endTime: lineEnd, words: words,
                                       translation: translation))
            }
        }
        var result: [LyricLine] = []
        for line in lines.sorted(by: { $0.time < $1.time }) {
            if line.text == "♪", result.last?.text == "♪" { continue }
            result.append(line)
        }
        return result
    }

    private static func timeAttribute(_ attrs: String,
                                      regex: NSRegularExpression?) -> Double? {
        guard let regex = regex else { return nil }
        let nsAttrs = attrs as NSString
        guard let match = regex.firstMatch(
            in: attrs, range: NSRange(location: 0, length: nsAttrs.length)),
              match.numberOfRanges >= 2 else { return nil }
        return parseClock(nsAttrs.substring(with: match.range(at: 1)))
    }

    /// TTML 时钟："00:29.231" / "04:25.541" / "1:02:03.5" / "29.231s"。
    private static func parseClock(_ raw: String) -> Double? {
        var text = raw.trimmingCharacters(in: .whitespaces)
        if text.hasSuffix("s") { text = String(text.dropLast()) }
        let parts = text.split(separator: ":").map(String.init)
        var total = 0.0
        for part in parts {
            guard let value = Double(part), value.isFinite, value >= 0 else {
                return nil
            }
            total = total * 60 + value
        }
        guard total.isFinite, total <= 86_400 else { return nil }
        return total
    }

    private static func stripTags(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "<[^>]+>") else {
            return decodeEntities(text)
        }
        let range = NSRange(text.startIndex..., in: text)
        return decodeEntities(regex.stringByReplacingMatches(
            in: text, range: range, withTemplate: ""))
    }

    private static func decodeEntities(_ text: String) -> String {
        var result = text
        for (entity, value) in [("&amp;", "&"), ("&lt;", "<"),
                                ("&gt;", ">"), ("&quot;", "\""),
                                ("&apos;", "'"), ("&#39;", "'")] {
            result = result.replacingOccurrences(of: entity, with: value)
        }
        return result
    }
}
