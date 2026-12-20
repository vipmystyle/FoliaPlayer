import Foundation
import Combine

// MARK: - 自定义音源（声明式配置，不执行任何脚本）
//
// 用户自己填写一个「搜索接口」的说明：搜索 URL 模板、结果数组在
// JSON 里的位置、每个字段叫什么名字。App 只按说明发 GET 请求并
// 解析 JSON，不运行用户提供的任何代码。配置只存本机 JSON 文件，
// 可导入/导出为文本分享。内置不预置任何第三方接口。

struct CustomSourceConfig: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var name: String = ""
    /// 搜索 URL 模板，必须含 {keyword}，可选 {page}（从 1 开始）
    var searchURLTemplate: String = ""
    /// 结果数组的 JSON 路径，如 "results" 或 "data.list"；留空表示根就是数组
    var resultPath: String = ""
    /// 字段名或点路径，如 "title" / "song.name"
    var titleField: String = "title"
    var artistField: String = "artist"
    var artworkField: String = ""
    var durationField: String = ""
    var audioURLField: String = "url"
    /// 可选请求头（搜索与播放都会带上）
    var referer: String = ""
    var userAgent: String = ""
    /// 是否参与聚合搜索
    var enabled: Bool = true

    enum CodingKeys: String, CodingKey {
        case id, name, searchURLTemplate, resultPath, titleField, artistField
        case artworkField, durationField, audioURLField, referer, userAgent, enabled
    }

    /// 校验配置，返回中文错误说明；nil 表示可用。
    func validationError() -> String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty {
            return "请给音源起个名字。"
        }
        let template = searchURLTemplate.trimmingCharacters(in: .whitespaces)
        if template.isEmpty {
            return "请填写搜索 URL 模板。"
        }
        if !template.contains("{keyword}") {
            return "搜索 URL 模板必须包含 {keyword} 占位符（搜索词会填在这里）。"
        }
        // 用测试值替换占位符后必须是合法 http/https 地址
        let test = template
            .replacingOccurrences(of: "{keyword}", with: "test")
            .replacingOccurrences(of: "{page}", with: "1")
        guard let url = URL(string: test),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            return "搜索 URL 不合法，请检查格式（需以 https:// 开头）。"
        }
        if titleField.trimmingCharacters(in: .whitespaces).isEmpty {
            return "请填写「标题字段」。"
        }
        if audioURLField.trimmingCharacters(in: .whitespaces).isEmpty {
            return "请填写「音频 URL 字段」。"
        }
        let refererText = referer.trimmingCharacters(in: .whitespaces)
        if !refererText.isEmpty {
            guard let refererURL = URL(string: refererText) else {
                return "Referer 不是合法地址，可留空。"
            }
            if let scheme = refererURL.scheme?.lowercased(),
               scheme != "http", scheme != "https" {
                return "Referer 只支持 http/https 地址，可留空。"
            }
        }
        return nil
    }

    /// 搜索接口域名（导入确认时列给用户看）。
    var searchHost: String {
        let test = searchURLTemplate
            .trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "{keyword}", with: "test")
            .replacingOccurrences(of: "{page}", with: "1")
        return URL(string: test)?.host ?? "未知域名"
    }

    /// 是否带请求头（导出分享前提醒可能含个人标识/令牌）。
    var hasRequestHeaders: Bool {
        !referer.trimmingCharacters(in: .whitespaces).isEmpty
            || !userAgent.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// 是否为 http（非加密）地址：iOS 可能拦截，UI 给出提醒。
    var usesInsecureHTTP: Bool {
        searchURLTemplate.trimmingCharacters(in: .whitespaces)
            .lowercased().hasPrefix("http://")
    }

    var requestHeaders: [String: String] {
        var headers: [String: String] = [:]
        let refererText = referer.trimmingCharacters(in: .whitespaces)
        if !refererText.isEmpty { headers["Referer"] = refererText }
        let uaText = userAgent.trimmingCharacters(in: .whitespaces)
        if !uaText.isEmpty { headers["User-Agent"] = uaText }
        return headers
    }

    /// 示例模板（仅说明格式，域名为占位 example.com，需换成你自己的接口）。
    static var example: CustomSourceConfig {
        CustomSourceConfig(
            name: "我的音源（示例，改成你的）",
            searchURLTemplate: "https://example.com/api/search?q={keyword}&page={page}",
            resultPath: "data.list",
            titleField: "title",
            artistField: "artist",
            artworkField: "cover",
            durationField: "duration",
            audioURLField: "url",
            referer: "",
            userAgent: ""
        )
    }

    static let exampleJSON = """
    [
      {
        "name": "我的音源（示例）",
        "searchURLTemplate": "https://example.com/api/search?q={keyword}&page={page}",
        "resultPath": "data.list",
        "titleField": "title",
        "artistField": "artist",
        "artworkField": "cover",
        "durationField": "duration",
        "audioURLField": "url",
        "referer": "",
        "userAgent": "",
        "enabled": false
      }
    ]
    """
}

// 宽容解码：导入的 JSON 可以缺字段（用默认值补），旧版本数据也兼容。
// 放在 extension 里避免抑制成员初始化器。
extension CustomSourceConfig {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id)
            ?? UUID().uuidString
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        searchURLTemplate = try container.decodeIfPresent(
            String.self, forKey: .searchURLTemplate) ?? ""
        resultPath = try container.decodeIfPresent(String.self, forKey: .resultPath) ?? ""
        titleField = try container.decodeIfPresent(String.self, forKey: .titleField) ?? "title"
        artistField = try container.decodeIfPresent(String.self, forKey: .artistField) ?? "artist"
        artworkField = try container.decodeIfPresent(String.self, forKey: .artworkField) ?? ""
        durationField = try container.decodeIfPresent(String.self, forKey: .durationField) ?? ""
        audioURLField = try container.decodeIfPresent(String.self, forKey: .audioURLField) ?? "url"
        referer = try container.decodeIfPresent(String.self, forKey: .referer) ?? ""
        userAgent = try container.decodeIfPresent(String.self, forKey: .userAgent) ?? ""
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }
}

// MARK: - 存储（本机 JSON，可增删改）

final class CustomSourceStore: ObservableObject {
    static let shared = CustomSourceStore()

    @Published private(set) var sources: [CustomSourceConfig] = []
    /// 配置文件损坏时的提示（原文件已备份，不静默丢弃）。
    @Published private(set) var loadErrorText: String?
    /// 最近一次保存失败的提示（保存成功后自动清除）。
    @Published private(set) var saveErrorText: String?

    private static let fileName = "customSources.json"
    private static let backupFileName = "customSources.json.bak"

    private init() {
        let url = LibraryStore.documentsURL.appendingPathComponent(Self.fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(
               [CustomSourceConfig].self, from: data) {
            sources = decoded
            return
        }
        // 解码失败：把原文件备份保留并提示，不静默清空用户配置
        let backupURL = LibraryStore.documentsURL
            .appendingPathComponent(Self.backupFileName)
        try? FileManager.default.removeItem(at: backupURL)
        let backedUp = (try? FileManager.default.copyItem(
            at: url, to: backupURL)) != nil
        loadErrorText = backedUp
            ? "自定义音源配置读取失败，原文件已备份保留（\(Self.backupFileName)），本次按空列表启动；可重新添加或导入配置。"
            : "自定义音源配置读取失败，本次按空列表启动；可重新添加或导入配置。"
    }

    func source(id: String) -> CustomSourceConfig? {
        sources.first { $0.id == id }
    }

    /// 保存并返回是否成功；失败时回滚内存状态并留下提示，
    /// 不静默假装已保存。
    @discardableResult
    func upsert(_ config: CustomSourceConfig) -> Bool {
        let snapshot = sources
        if let index = sources.firstIndex(where: { $0.id == config.id }) {
            sources[index] = config
        } else {
            sources.append(config)
        }
        if save() { return true }
        sources = snapshot
        return false
    }

    @discardableResult
    func delete(_ config: CustomSourceConfig) -> Bool {
        let snapshot = sources
        sources.removeAll { $0.id == config.id }
        if save() { return true }
        sources = snapshot
        return false
    }

    @discardableResult
    func setEnabled(_ enabled: Bool, for config: CustomSourceConfig) -> Bool {
        guard let index = sources.firstIndex(where: { $0.id == config.id })
        else { return false }
        let snapshot = sources
        sources[index].enabled = enabled
        if save() { return true }
        sources = snapshot
        return false
    }

    /// 播放请求头（解析器用）：配置已删除时返回空，不阻断播放。
    func playbackHeaders(sourceID: String) -> [String: String] {
        source(id: sourceID)?.requestHeaders ?? [:]
    }

    // MARK: 导入 / 导出（JSON 文本）

    func exportJSON() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(sources),
              let text = String(data: data, encoding: .utf8) else { return "[]" }
        return text
    }

    struct ImportResult {
        var added: Int
        var updated: Int
        var total: Int { added + updated }
    }

    /// 解析并校验待导入配置（不落盘）：供 UI 先列域名让用户确认。
    /// 逐条校验，任一不合法或批内重名则整批拒绝，避免半导入。
    /// 导入的音源一律默认关闭聚合搜索（忽略 JSON 里的 enabled），
    /// 由用户确认域名后在列表里逐个开启。
    func parseImport(_ text: String) throws -> [CustomSourceConfig] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
            throw PlatformError.message("导入内容为空。")
        }
        let decoder = JSONDecoder()
        var configs: [CustomSourceConfig] = []
        if let list = try? decoder.decode([CustomSourceConfig].self, from: data) {
            configs = list
        } else if let single = try? decoder.decode(CustomSourceConfig.self, from: data) {
            configs = [single]
        } else {
            throw PlatformError.message("导入失败：不是有效的音源配置 JSON，请检查粘贴内容。")
        }
        if configs.isEmpty {
            throw PlatformError.message("导入内容里没有音源配置。")
        }
        var seenNames: Set<String> = []
        for index in configs.indices {
            configs[index].name = configs[index].name
                .trimmingCharacters(in: .whitespaces)
            configs[index].enabled = false
            let config = configs[index]
            if let error = config.validationError() {
                throw PlatformError.message("音源「\(config.name)」不合法：\(error)")
            }
            let nameKey = config.name.lowercased()
            if seenNames.contains(nameKey) {
                throw PlatformError.message(
                    "导入内容里有重名音源「\(config.name)」，请改名后再导入。")
            }
            seenNames.insert(nameKey)
        }
        return configs
    }

    /// 应用已确认的导入：同名覆盖更新、新名新增，计数如实区分。
    /// 保存失败整批回滚并抛错，不静默。
    @discardableResult
    func applyImport(_ configs: [CustomSourceConfig]) throws -> ImportResult {
        let snapshot = sources
        var added = 0
        var updated = 0
        for var config in configs {
            config.enabled = false
            if let existing = sources.first(where: {
                $0.name.lowercased() == config.name.lowercased()
            }) {
                config.id = existing.id
                if let index = sources.firstIndex(where: { $0.id == config.id }) {
                    sources[index] = config
                }
                updated += 1
            } else {
                if sources.contains(where: { $0.id == config.id }) {
                    config.id = UUID().uuidString
                }
                sources.append(config)
                added += 1
            }
        }
        guard save() else {
            sources = snapshot
            throw PlatformError.message(
                "导入保存失败：无法写入本机存储，请检查设备空间后重试。")
        }
        return ImportResult(added: added, updated: updated)
    }

    /// 导入配置文本（解析 + 应用一步完成，保留给非确认流程调用）。
    @discardableResult
    func importJSON(_ text: String) throws -> ImportResult {
        try applyImport(parseImport(text))
    }

    @discardableResult
    private func save() -> Bool {
        let url = LibraryStore.documentsURL.appendingPathComponent(Self.fileName)
        do {
            let data = try JSONEncoder().encode(sources)
            try data.write(to: url, options: .atomic)
            saveErrorText = nil
            return true
        } catch {
            saveErrorText = "自定义音源保存失败：无法写入本机存储，请检查设备空间后重试。"
            return false
        }
    }
}

// MARK: - 按配置搜索

enum CustomSourceService {
    static func search(config: CustomSourceConfig, keyword: String, page: Int)
        async throws -> (tracks: [Track], hasMore: Bool) {
        if let error = config.validationError() {
            throw PlatformError.message("音源「\(config.name)」配置有误：\(error)")
        }
        let allowed = CharacterSet.urlQueryAllowed
            .subtracting(CharacterSet(charactersIn: "&=+#"))
        let encodedKeyword = keyword.addingPercentEncoding(
            withAllowedCharacters: allowed) ?? keyword
        let urlText = config.searchURLTemplate
            .trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "{keyword}", with: encodedKeyword)
            .replacingOccurrences(of: "{page}", with: String(max(1, page)))
        guard let url = URL(string: urlText) else {
            throw PlatformError.message("音源「\(config.name)」的搜索地址无效。")
        }
        let object = try await FreeSourceHTTP.getJSON(
            url, headers: config.requestHeaders)
        guard let items = arrayAtPath(object, path: config.resultPath) else {
            throw PlatformError.message(
                "音源「\(config.name)」返回里找不到结果数组（路径「\(config.resultPath.isEmpty ? "根" : config.resultPath)」），请检查配置。")
        }
        var tracks: [Track] = []
        for item in items {
            guard let dict = item as? JSONDict else { continue }
            guard let title = stringAtPath(dict, path: config.titleField),
                  let audio = stringAtPath(dict, path: config.audioURLField)
            else { continue }
            let stream = resolveURL(audio, relativeTo: url)
            guard let streamURL = stream else { continue }
            let artist = stringAtPath(dict, path: config.artistField) ?? "未知歌手"
            let artwork = config.artworkField.isEmpty
                ? nil : stringAtPath(dict, path: config.artworkField)
                .flatMap { resolveURL($0, relativeTo: url) }
            tracks.append(Track(
                id: "custom-\(config.id)-\(streamURL)",
                title: FreeSourceHTTP.stripHTML(title),
                artist: FreeSourceHTTP.stripHTML(artist),
                album: nil,
                artworkURL: artwork,
                streamURL: streamURL,
                duration: parseDurationValue(
                    valueAtPath(dict, path: config.durationField)),
                source: "custom:\(config.id)",
                externalURL: nil,
                // 播放时按配置带 Referer / UA 请求头
                resolveKey: "custom:\(config.id)",
                attribution: "来源：自定义音源「\(config.name)」"
            ))
        }
        // 有 {page} 占位且本页有结果时允许继续翻页
        let hasMore = config.searchURLTemplate.contains("{page}") && !tracks.isEmpty
        return (tracks, hasMore)
    }

    // MARK: 点路径取值

    static func valueAtPath(_ root: Any, path: String) -> Any? {
        let trimmed = path.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return root }
        var current: Any = root
        for component in trimmed.split(separator: ".").map(String.init) {
            if let dict = current as? JSONDict, let next = dict[component] {
                current = next
            } else if let array = current as? [Any],
                      let index = Int(component), array.indices.contains(index) {
                current = array[index]
            } else {
                return nil
            }
        }
        return current
    }

    private static func arrayAtPath(_ root: Any, path: String) -> [Any]? {
        valueAtPath(root, path: path) as? [Any]
    }

    private static func stringAtPath(_ dict: JSONDict, path: String) -> String? {
        let trimmed = path.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        return JSONHelper.string(valueAtPath(dict, path: trimmed))
    }

    /// 时长：秒；数值过大（>2 小时）按毫秒处理；"04:29" 形式也支持。
    private static func parseDurationValue(_ value: Any?) -> Double? {
        guard let seconds = FreeSourceHTTP.parseDuration(value) else { return nil }
        let normalized = seconds > 7200 ? seconds / 1000.0 : seconds
        // 封顶 24 小时：异常超大时长直接丢弃，避免歌曲行渲染崩溃
        return normalized.isFinite && normalized <= 86_400 ? normalized : nil
    }

    /// 音频/封面 URL 只接受 http/https：绝对地址 scheme 不在白名单
    /// （如 file:/javascript:/data:）直接丢弃；相对地址按搜索接口
    /// 地址解析后同样校验 scheme 与 host。
    private static func resolveURL(_ text: String, relativeTo base: URL) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased() {
            guard scheme == "http" || scheme == "https", url.host != nil
            else { return nil }
            return trimmed
        }
        guard let resolved = URL(string: trimmed, relativeTo: base)?.absoluteURL,
              let scheme = resolved.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              resolved.host != nil else { return nil }
        return resolved.absoluteString
    }
}
