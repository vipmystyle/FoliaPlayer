import Foundation

// MARK: - 内置免费音源（4 个，免登录、免 API Key、直连官方接口）
//
// 1. Openverse 音乐（Jamendo CC 曲库）
// 2. Internet Archive Netlabels（独立厂牌 CC 专辑）
// 3. ccMixter（CC 授权混音社区，播放需带 Referer）
// 4. Wikimedia Commons（CC / 公有领域音频，只取 mp3/flac/m4a 可播格式）
//
// 全部为创作者以 CC 等自由授权发布的作品，逐曲在 Track.attribution
// 标注署名与授权，并保留源站链接（externalURL）可跳回原页。
// 不收集个人信息、不经第三方中转；接口失败如实抛错由 UI 提示。

enum FreeSourceHTTP {
    static let userAgent = "FoliaPlayer/1.7.0 (iOS free music player)"

    static func getJSON(_ url: URL, headers: [String: String] = [:]) async throws -> Any {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw PlatformError.message("网络连接失败，请检查网络后重试。")
        }
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw PlatformError.http(http.statusCode, "音源暂时不可用，请稍后再试。")
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) else {
            throw PlatformError.message("音源返回的数据无法解析，请稍后再试。")
        }
        return object
    }

    /// 去掉 HTML 标签并解码常见实体（署名 / 标题里常见）。
    static func stripHTML(_ text: String) -> String {
        var result = text
        if let regex = try? NSRegularExpression(pattern: "<[^>]+>") {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "")
        }
        let entities = ["&amp;": "&", "&lt;": "<", "&gt;": ">",
                        "&quot;": "\"", "&#39;": "'", "&nbsp;": " "]
        for (entity, value) in entities {
            result = result.replacingOccurrences(of: entity, with: value)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 解析时长：秒数字符串、"04:29"、"1:02:03" 都支持。
    static func parseDuration(_ value: Any?) -> Double? {
        if let number = value as? NSNumber {
            let seconds = number.doubleValue
            return seconds > 0 ? seconds : nil
        }
        guard let text = (value as? String)?
            .trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        if let seconds = Double(text) {
            return seconds > 0 ? seconds : nil
        }
        let parts = text.split(separator: ":").map(String.init)
        guard parts.count == 2 || parts.count == 3,
              parts.allSatisfy({ Double($0) != nil }) else { return nil }
        var total = 0.0
        for part in parts {
            total = total * 60 + (Double(part) ?? 0)
        }
        return total > 0 ? total : nil
    }
}

// MARK: - 1. Openverse 音乐（Jamendo CC 曲库）

enum OpenverseService {
    /// page 从 1 开始，每页 20 首；接口限制 page*20 ≤ 240。
    static func search(keyword: String, page: Int) async throws -> (tracks: [Track], hasMore: Bool) {
        let safePage = max(1, min(page, 12))
        var components = URLComponents(string: "https://api.openverse.org/v1/audio/")!
        components.queryItems = [
            URLQueryItem(name: "q", value: keyword),
            URLQueryItem(name: "category", value: "music"),
            URLQueryItem(name: "source", value: "jamendo"),
            URLQueryItem(name: "page", value: String(safePage)),
            URLQueryItem(name: "page_size", value: "20")
        ]
        guard let url = components.url else {
            throw PlatformError.message("搜索地址无效。")
        }
        let object = try await FreeSourceHTTP.getJSON(url)
        guard let json = object as? JSONDict else {
            throw PlatformError.message("Openverse 返回的数据无法解析。")
        }
        let results = JSONHelper.dictArray(json["results"])
        let tracks: [Track] = results.compactMap { item in
            guard let stream = JSONHelper.string(item["url"]),
                  stream.hasPrefix("https://") else { return nil }
            let title = JSONHelper.string(item["title"]) ?? "未知曲目"
            let creator = JSONHelper.string(item["creator"]) ?? "未知创作者"
            let license = (JSONHelper.string(item["license"]) ?? "cc")
                .uppercased()
            let version = JSONHelper.string(item["license_version"]) ?? ""
            // CC0 / PDM 不是「CC xx」组合，如实显示为公有领域
            let licenseText: String
            switch license {
            case "CC0":
                licenseText = version.isEmpty
                    ? "CC0（公有领域）" : "CC0 \(version)（公有领域）"
            case "PDM":
                licenseText = "公有领域标记（PDM）"
            default:
                licenseText = version.isEmpty
                    ? "CC \(license)" : "CC \(license) \(version)"
            }
            // duration 为毫秒
            let duration = (item["duration"] as? NSNumber)
                .map { $0.doubleValue / 1000.0 }
            return Track(
                id: "openverse-\(JSONHelper.string(item["id"]) ?? stream)",
                title: FreeSourceHTTP.stripHTML(title),
                artist: FreeSourceHTTP.stripHTML(creator),
                album: nil,
                artworkURL: JSONHelper.string(item["thumbnail"]),
                streamURL: stream,
                duration: duration,
                source: "openverse",
                externalURL: JSONHelper.string(item["foreign_landing_url"]),
                attribution: "署名：\(FreeSourceHTTP.stripHTML(creator)) · 授权：\(licenseText) · 来源：Jamendo（经 Openverse）"
            )
        }
        let hasMore = results.count >= 20 && safePage * 20 < 240
        return (tracks, hasMore)
    }
}

// MARK: - 2. Internet Archive Netlabels（独立厂牌专辑）

struct ArchiveAlbum: Identifiable, Equatable {
    var id: String          // identifier
    var title: String
    var creator: String
    var licenseURL: String?
    /// 所属白名单集合（netlabels/georgeblood/78rpm/audio_music），
    /// 决定授权标注口径；旧构造点默认 netlabels。
    var collection: String = "netlabels"
    var artworkURL: String { "https://archive.org/services/img/\(id)" }
    var detailURL: String { "https://archive.org/details/\(id)" }
}

enum ArchiveService {
    /// 白名单集合（v1.7.0 扩展）：独立厂牌、George Blood 78 转
    /// 数字化、78rpm、audio_music。除 georgeblood（整集为公版年代
    /// 78 转录音数字化、无逐条 licenseurl）外，一律要求 licenseurl
    /// 明确授权才收，杜绝无过滤全量接入用户上传的版权内容。
    struct CollectionOption: Identifiable {
        var id: String
        var name: String
    }
    static let collections: [CollectionOption] = [
        CollectionOption(id: "netlabels", name: "独立厂牌"),
        CollectionOption(id: "georgeblood", name: "78转老歌"),
        CollectionOption(id: "78rpm", name: "78转唱片"),
        CollectionOption(id: "audio_music", name: "授权音乐")
    ]

    static func collectionName(_ id: String) -> String {
        collections.first { $0.id == id }?.name ?? "Internet Archive"
    }

    private static func licenseClause(collection: String) -> String {
        collection == "georgeblood" ? "" : " AND licenseurl:*"
    }

    /// 搜索专辑（两级结构：专辑 → 曲目）。page 从 1 开始，每页 20 张。
    /// collection 为白名单集合 id；传 "all" 跨全部白名单集合搜（聚合用）。
    static func searchAlbums(keyword: String, page: Int,
                             collection: String = "netlabels")
        async throws -> (albums: [ArchiveAlbum], hasMore: Bool) {
        let term = keyword.trimmingCharacters(in: .whitespaces)
        let collectionClause: String
        if collection == "all" {
            let ids = collections.map { "collection:\($0.id)" }
                .joined(separator: " OR ")
            collectionClause = "(\(ids)) AND (licenseurl:* OR collection:georgeblood)"
        } else {
            collectionClause = "collection:\(collection)"
                + licenseClause(collection: collection)
        }
        let query = term.isEmpty
            ? "mediatype:audio AND \(collectionClause)"
            : "(\(term)) AND mediatype:audio AND \(collectionClause)"
        var components = URLComponents(string: "https://archive.org/advancedsearch.php")!
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "fl[]", value: "identifier"),
            URLQueryItem(name: "fl[]", value: "title"),
            URLQueryItem(name: "fl[]", value: "creator"),
            URLQueryItem(name: "fl[]", value: "licenseurl"),
            URLQueryItem(name: "fl[]", value: "collection"),
            URLQueryItem(name: "rows", value: "20"),
            URLQueryItem(name: "page", value: String(max(1, page))),
            URLQueryItem(name: "output", value: "json")
        ]
        if term.isEmpty {
            // 无关键词时按公开日期倒序当「最新专辑」浏览
            components.queryItems?.append(
                URLQueryItem(name: "sort[]", value: "publicdate desc"))
        }
        guard let url = components.url else {
            throw PlatformError.message("搜索地址无效。")
        }
        let object = try await FreeSourceHTTP.getJSON(url)
        guard let json = object as? JSONDict,
              let response = JSONHelper.dict(json["response"]) else {
            throw PlatformError.message("Internet Archive 返回的数据无法解析。")
        }
        let docs = JSONHelper.dictArray(response["docs"])
        let albums: [ArchiveAlbum] = docs.compactMap { doc in
            guard let identifier = JSONHelper.string(doc["identifier"]) else { return nil }
            // creator 可能是字符串或字符串数组
            let creator: String
            if let text = JSONHelper.string(doc["creator"]) {
                creator = text
            } else if let list = doc["creator"] as? [Any] {
                creator = list.compactMap { JSONHelper.string($0) }
                    .joined(separator: " / ")
            } else {
                creator = "未知厂牌/艺人"
            }
            // 所属集合：优先用请求集合，跨集合搜时从 doc.collection
            // 里挑第一个白名单集合，用于授权标注口径。
            var albumCollection = collection == "all" ? "netlabels" : collection
            if collection == "all",
               let docCollections = doc["collection"] as? [Any] {
                let names = docCollections.compactMap { JSONHelper.string($0) }
                if let hit = collections.first(where: { names.contains($0.id) }) {
                    albumCollection = hit.id
                }
            }
            return ArchiveAlbum(
                id: identifier,
                title: FreeSourceHTTP.stripHTML(
                    JSONHelper.string(doc["title"]) ?? identifier),
                creator: FreeSourceHTTP.stripHTML(creator.isEmpty ? "未知厂牌/艺人" : creator),
                licenseURL: JSONHelper.string(doc["licenseurl"]),
                collection: albumCollection
            )
        }
        let numFound = JSONHelper.int(response["numFound"]) ?? albums.count
        return (albums, page * 20 < numFound)
    }

    /// 展开专辑曲目：只取 mp3/flac/m4a（跳过 ogg，iOS 无法播放）。
    static func albumTracks(_ album: ArchiveAlbum) async throws -> [Track] {
        let encodedID = album.id.addingPercentEncoding(
            withAllowedCharacters: .urlPathAllowed) ?? album.id
        guard let url = URL(string: "https://archive.org/metadata/\(encodedID)") else {
            throw PlatformError.message("专辑地址无效。")
        }
        let object = try await FreeSourceHTTP.getJSON(url)
        guard let json = object as? JSONDict else {
            throw PlatformError.message("Internet Archive 返回的数据无法解析。")
        }
        let metadata = JSONHelper.dict(json["metadata"]) ?? [:]
        let albumTitle = FreeSourceHTTP.stripHTML(
            JSONHelper.string(metadata["title"]) ?? album.title)
        let creator = FreeSourceHTTP.stripHTML(
            JSONHelper.string(metadata["creator"]) ?? album.creator)
        let license = JSONHelper.string(metadata["licenseurl"]) ?? album.licenseURL
        let licenseText = license ?? (album.collection == "georgeblood"
            ? "公版年代 78 转录音数字化（见源站标注）" : "见源站标注")
        let attribution = "署名：\(creator) · 授权：\(licenseText) · 来源：Internet Archive（\(collectionName(album.collection))）"

        let playableExtensions: Set<String> = ["mp3", "flac", "m4a"]
        var seenNames: Set<String> = []
        var tracks: [Track] = []
        for file in JSONHelper.dictArray(json["files"]) {
            guard let name = JSONHelper.string(file["name"]) else { continue }
            let ext = (name as NSString).pathExtension.lowercased()
            guard playableExtensions.contains(ext) else { continue }
            // 同名不同格式（如 mp3 + flac）只保留先出现的，避免重复行
            let baseName = (name as NSString).deletingPathExtension
            if seenNames.contains(baseName) { continue }
            seenNames.insert(baseName)

            let rawTitle = JSONHelper.string(file["title"])
                ?? (baseName as NSString).lastPathComponent
                    .replacingOccurrences(of: "_", with: " ")
            // 文件名逐段编码（子目录保留斜杠）
            let encodedName = name.split(separator: "/").map { part in
                String(part).addingPercentEncoding(
                    withAllowedCharacters: .urlPathAllowed) ?? String(part)
            }.joined(separator: "/")
            tracks.append(Track(
                id: "archive-\(album.id)-\(name)",
                title: FreeSourceHTTP.stripHTML(rawTitle),
                artist: creator,
                album: albumTitle,
                artworkURL: album.artworkURL,
                streamURL: "https://archive.org/download/\(encodedID)/\(encodedName)",
                duration: FreeSourceHTTP.parseDuration(file["length"]),
                source: "archive",
                externalURL: album.detailURL,
                attribution: attribution
            ))
        }
        if tracks.isEmpty {
            throw PlatformError.emptyResult(
                "这张专辑没有 iOS 可播放的 mp3/flac 文件（可能只有 ogg），可点右上角去源站查看。")
        }
        return tracks
    }

    /// 聚合搜索用：搜专辑后展开前几张的曲目（单张失败不拖垮整体）。
    /// 但全部专辑都加载失败时如实抛错，不伪装成「没找到」；
    /// 只有专辑确实没有可播放文件（emptyResult）才算没结果。
    static func aggregateTracks(keyword: String) async throws -> [Track] {
        let (albums, _) = try await searchAlbums(keyword: keyword, page: 1, collection: "all")
        var tracks: [Track] = []
        var hardFailures = 0
        for album in albums.prefix(5) {
            if Task.isCancelled { throw CancellationError() }
            do {
                let albumTrackList = try await albumTracks(album)
                tracks.append(contentsOf: albumTrackList.prefix(6))
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as PlatformError {
                if case .emptyResult = error {
                    // 专辑只有 ogg 等不可播文件：不算加载失败
                } else {
                    hardFailures += 1
                }
            } catch {
                hardFailures += 1
            }
            if tracks.count >= 20 { break }
        }
        if tracks.isEmpty && hardFailures > 0 {
            throw PlatformError.message(
                "Internet Archive 专辑曲目加载失败（网络或接口问题），请稍后再试。")
        }
        return Array(tracks.prefix(20))
    }
}

// MARK: - 3. ccMixter（CC 授权混音社区）

enum CCMixterService {
    /// page 从 1 开始，每页 20 首，按评分排序。
    /// 过滤素材类（sample/stem/pell/acapella）与 60 秒以内的片段。
    static func search(keyword: String, page: Int)
        async throws -> (tracks: [Track], hasMore: Bool) {
        var components = URLComponents(string: "https://ccmixter.org/api/query")!
        components.queryItems = [
            URLQueryItem(name: "f", value: "json"),
            URLQueryItem(name: "search", value: keyword),
            URLQueryItem(name: "search_type", value: "any"),
            URLQueryItem(name: "limit", value: "20"),
            URLQueryItem(name: "offset", value: String(max(0, page - 1) * 20)),
            URLQueryItem(name: "sort", value: "num_scores"),
            URLQueryItem(name: "ord", value: "DESC")
        ]
        guard let url = components.url else {
            throw PlatformError.message("搜索地址无效。")
        }
        let object = try await FreeSourceHTTP.getJSON(url)
        guard let items = object as? [Any] else {
            throw PlatformError.message("ccMixter 返回的数据无法解析。")
        }
        let blockedTags: Set<String> = ["sample", "stem", "pell", "acapella",
                                        "samples", "stems", "pells", "acapellas"]
        var tracks: [Track] = []
        for item in items.compactMap({ $0 as? JSONDict }) {
            let tags = (JSONHelper.string(item["upload_tags"]) ?? "")
                .lowercased()
                .split(whereSeparator: { $0 == "," || $0 == " " })
                .map(String.init)
            if tags.contains(where: { blockedTags.contains($0) }) { continue }

            // files[] 里挑第一个音频文件
            var stream: String?
            var duration: Double?
            for file in JSONHelper.dictArray(item["files"]) {
                let info = JSONHelper.dict(file["file_format_info"]) ?? [:]
                let mime = (JSONHelper.string(info["mime_type"]) ?? "").lowercased()
                guard mime.hasPrefix("audio/") || mime.isEmpty,
                      let download = JSONHelper.string(file["download_url"])
                else { continue }
                stream = download
                duration = FreeSourceHTTP.parseDuration(
                    JSONHelper.first(info, ["ps", "duration", "length"]))
                    ?? FreeSourceHTTP.parseDuration(file["ps"])
                break
            }
            guard var streamURL = stream else { continue }
            if let duration = duration, duration < 60 { continue }
            // ccMixter 直链偶为 http，同站升级 https 以过 ATS
            if streamURL.hasPrefix("http://ccmixter.org") {
                streamURL = "https://" + streamURL.dropFirst("http://".count)
            }
            guard streamURL.hasPrefix("https://") else { continue }

            let title = FreeSourceHTTP.stripHTML(
                JSONHelper.string(item["upload_name"]) ?? "未知曲目")
            let artist = FreeSourceHTTP.stripHTML(
                JSONHelper.string(JSONHelper.first(
                    item, ["user_real_name", "user_name"])) ?? "未知创作者")
            let license = JSONHelper.string(item["license_name"]) ?? "CC 授权（见源站）"
            let pageURL = JSONHelper.string(item["file_page_url"])
                ?? "https://ccmixter.org/"
            tracks.append(Track(
                id: "ccmixter-\(JSONHelper.string(item["upload_id"]) ?? streamURL)",
                title: title,
                artist: artist,
                album: nil,
                artworkURL: nil, // ccMixter 无封面，用占位图
                streamURL: streamURL,
                duration: duration,
                source: "ccmixter",
                externalURL: pageURL,
                // 播放必须带 Referer: 曲目页，解析器据此注入请求头
                resolveKey: "ccmixter:\(pageURL)",
                attribution: "署名：\(artist) · 授权：\(license) · 来源：ccMixter"
            ))
        }
        return (tracks, items.count >= 20)
    }
}

// MARK: - 4. Wikimedia Commons（CC / 公有领域音频）
//
// 免 Key 的 MediaWiki Action API：generator=search + imageinfo
// 一次拿到直链、MIME、授权（LicenseShortName）与作者（Artist）。
// Commons 音频以 ogg 为主，iOS 无法播放，故只保留
// mp3/flac/m4a/wav 原文件；Wikimedia 要求描述性 User-Agent。

enum WikimediaService {
    private static let playableMIMEs: Set<String> = [
        "audio/mpeg", "audio/flac", "audio/x-flac",
        "audio/mp4", "audio/x-m4a", "audio/wav", "audio/x-wav"
    ]

    /// page 从 1 开始；每页抓 50 条过滤后取 20 首。
    static func search(keyword: String, page: Int)
        async throws -> (tracks: [Track], hasMore: Bool) {
        let term = keyword.trimmingCharacters(in: .whitespaces)
        let searchText = term.isEmpty ? "filetype:audio music" : "filetype:audio \(term)"
        var components = URLComponents(string: "https://commons.wikimedia.org/w/api.php")!
        components.queryItems = [
            URLQueryItem(name: "action", value: "query"),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "formatversion", value: "2"),
            URLQueryItem(name: "generator", value: "search"),
            URLQueryItem(name: "gsrnamespace", value: "6"),
            URLQueryItem(name: "gsrsearch", value: searchText),
            URLQueryItem(name: "gsrlimit", value: "50"),
            URLQueryItem(name: "gsroffset", value: String(max(0, page - 1) * 50)),
            URLQueryItem(name: "prop", value: "imageinfo"),
            URLQueryItem(name: "iiprop", value: "url|size|mime|mediatype|extmetadata"),
            URLQueryItem(name: "iiextmetadatafilter",
                         value: "LicenseShortName|Artist|LicenseUrl"),
            URLQueryItem(name: "iiurlwidth", value: "400")
        ]
        guard let url = components.url else {
            throw PlatformError.message("搜索地址无效。")
        }
        let object = try await FreeSourceHTTP.getJSON(url)
        guard let json = object as? JSONDict else {
            throw PlatformError.message("Wikimedia Commons 返回的数据无法解析。")
        }
        // 无结果时 query 可能缺失，按空结果处理
        let query = JSONHelper.dict(json["query"]) ?? [:]
        var pages = JSONHelper.dictArray(query["pages"])
        // 按搜索相关度 index 排序
        pages.sort {
            (JSONHelper.int($0["index"]) ?? Int.max)
                < (JSONHelper.int($1["index"]) ?? Int.max)
        }
        var tracks: [Track] = []
        for pageItem in pages {
            guard let info = JSONHelper.dictArray(pageItem["imageinfo"]).first,
                  let stream = JSONHelper.string(info["url"]),
                  stream.hasPrefix("https://") else { continue }
            let mime = (JSONHelper.string(info["mime"]) ?? "").lowercased()
            guard playableMIMEs.contains(mime) else { continue }
            let duration = FreeSourceHTTP.parseDuration(info["duration"])
            // 过滤发音/音效类短片段
            if let duration = duration, duration < 30 { continue }

            let rawTitle = JSONHelper.string(pageItem["title"]) ?? "未知曲目"
            var title = rawTitle
            if title.hasPrefix("File:") { title = String(title.dropFirst(5)) }
            title = (title as NSString).deletingPathExtension
                .replacingOccurrences(of: "_", with: " ")
            let ext = JSONHelper.dict(info["extmetadata"]) ?? [:]
            func metaValue(_ key: String) -> String? {
                guard let field = JSONHelper.dict(ext[key]),
                      let value = JSONHelper.string(field["value"]) else { return nil }
                let cleaned = FreeSourceHTTP.stripHTML(value)
                return cleaned.isEmpty ? nil : cleaned
            }
            let artist = metaValue("Artist") ?? "Wikimedia Commons 贡献者"
            let license = metaValue("LicenseShortName") ?? "自由授权（见源站）"
            tracks.append(Track(
                id: "wikimedia-\(JSONHelper.string(pageItem["pageid"]) ?? stream)",
                title: title,
                artist: artist,
                album: nil,
                artworkURL: JSONHelper.string(info["thumburl"]),
                streamURL: stream,
                duration: duration,
                source: "wikimedia",
                externalURL: JSONHelper.string(info["descriptionurl"]),
                attribution: "署名：\(artist) · 授权：\(license) · 来源：Wikimedia Commons"
            ))
            if tracks.count >= 20 { break }
        }
        let hasMore = pages.count >= 50
        return (tracks, hasMore)
    }
}
