import Foundation
import SwiftUI

// MARK: - Radio Browser 网络电台（v1.7.0）
//
// 5 万+ 公开电台目录，无 Key、无登录，带描述性 User-Agent，
// 多镜像故障切换（de1 → de2 → all）。只收 https 流（ATS 要求，
// http 明文台在 iOS 上播不了，如实过滤而非点开才失败），
// hidebroken=true 只拿最近检查可播的台。直播流无总时长、
// 不可拖进度，Track.isLiveStream 标记后播放页显示直播标识。

enum RadioBrowserService {
    private static let mirrors = [
        "https://de1.api.radio-browser.info",
        "https://de2.api.radio-browser.info",
        "https://all.api.radio-browser.info"
    ]

    struct Category: Identifiable {
        var id: String
        var name: String
        var path: String
        var query: [URLQueryItem]
    }

    static let categories: [Category] = [
        Category(id: "cn", name: "中国电台",
                 path: "/json/stations/bycountrycodeexact/CN", query: []),
        Category(id: "top", name: "全球热门",
                 path: "/json/stations/topvote/60", query: []),
        Category(id: "music", name: "音乐台",
                 path: "/json/stations/search",
                 query: [URLQueryItem(name: "tag", value: "music")]),
        Category(id: "classical", name: "古典",
                 path: "/json/stations/search",
                 query: [URLQueryItem(name: "tag", value: "classical")]),
        Category(id: "jazz", name: "爵士",
                 path: "/json/stations/search",
                 query: [URLQueryItem(name: "tag", value: "jazz")]),
        Category(id: "news", name: "新闻谈话",
                 path: "/json/stations/search",
                 query: [URLQueryItem(name: "tag", value: "news")])
    ]

    static func stations(category: Category) async throws -> [Track] {
        try await fetch(path: category.path, extraQuery: category.query)
    }

    static func search(keyword: String) async throws -> [Track] {
        let term = keyword.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else { return [] }
        return try await fetch(
            path: "/json/stations/search",
            extraQuery: [URLQueryItem(name: "name", value: term)])
    }

    private static func fetch(path: String,
                              extraQuery: [URLQueryItem]) async throws -> [Track] {
        var lastError: Error?
        for mirror in mirrors {
            if Task.isCancelled { throw CancellationError() }
            var components = URLComponents(string: mirror + path)!
            components.queryItems = extraQuery + [
                URLQueryItem(name: "limit", value: "60"),
                URLQueryItem(name: "hidebroken", value: "true"),
                URLQueryItem(name: "order", value: "votes"),
                URLQueryItem(name: "reverse", value: "true")
            ]
            guard let url = components.url else { continue }
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            request.setValue(
                "FoliaPlayer/1.7.0 (personal music player)",
                forHTTPHeaderField: "User-Agent")
            do {
                let (data, response) = try await URLSession.shared.data(
                    for: request)
                if let http = response as? HTTPURLResponse,
                   http.statusCode >= 400 {
                    throw PlatformError.http(
                        http.statusCode, "电台目录暂时不可用。")
                }
                guard let items = try? JSONSerialization.jsonObject(
                        with: data) as? [Any] else {
                    throw PlatformError.message("电台目录返回的数据无法解析。")
                }
                return tracks(from: items)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch {
                // 单镜像失败自动换下一个，全失败才如实抛错
                lastError = error
                continue
            }
        }
        if let platformError = lastError as? PlatformError {
            throw platformError
        }
        throw PlatformError.message("电台目录连接失败，请检查网络后重试。")
    }

    private static func tracks(from items: [Any]) -> [Track] {
        var seen: Set<String> = []
        var result: [Track] = []
        for item in items.compactMap({ $0 as? JSONDict }) {
            guard let uuid = JSONHelper.string(item["stationuuid"]),
                  !seen.contains(uuid),
                  let name = JSONHelper.string(item["name"]),
                  !name.trimmingCharacters(in: .whitespaces).isEmpty,
                  let stream = JSONHelper.string(item["url_resolved"])
                    ?? JSONHelper.string(item["url"]),
                  stream.hasPrefix("https://") else { continue }
            seen.insert(uuid)
            let country = JSONHelper.string(item["country"]) ?? ""
            let tags = JSONHelper.string(item["tags"]) ?? ""
            let codec = JSONHelper.string(item["codec"]) ?? ""
            let bitrate = JSONHelper.int(item["bitrate"]) ?? 0
            var detailParts: [String] = []
            if !country.isEmpty { detailParts.append(country) }
            if !tags.isEmpty {
                detailParts.append(
                    tags.split(separator: ",").prefix(3)
                        .joined(separator: " / "))
            }
            if !codec.isEmpty {
                detailParts.append(bitrate > 0
                    ? "\(codec) \(bitrate)kbps" : codec)
            }
            let favicon = JSONHelper.string(item["favicon"])
            result.append(Track(
                id: "radio-\(uuid)",
                title: FreeSourceHTTP.stripHTML(name),
                artist: detailParts.isEmpty
                    ? "网络电台" : detailParts.joined(separator: " · "),
                album: nil,
                artworkURL: (favicon?.hasPrefix("https://") == true)
                    ? favicon : nil,
                streamURL: stream,
                duration: nil,
                source: "radio",
                externalURL: JSONHelper.string(item["homepage"]),
                attribution: "来源：Radio Browser 公开电台目录 · 直播流，版权归电台",
                isLiveStream: true
            ))
        }
        return result
    }
}

// MARK: - 电台页（搜索 / 分类 / 收藏）

struct RadioView: View {
    @EnvironmentObject var library: LibraryStore
    @State private var query = ""
    @State private var categoryID = "cn"
    @State private var stations: [Track] = []
    @State private var isLoading = false
    @State private var errorText: String?
    @State private var generation = 0

    private var favoriteStations: [Track] {
        library.favorites.filter { $0.source == "radio" }
    }

    var body: some View {
        List {
            Section {
                HStack {
                    TextField("搜索电台名（如：音乐之声）", text: $query)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                        .onSubmit { search() }
                    Button("搜索") { search() }
                        .buttonStyle(.borderedProminent)
                        .disabled(isLoading)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(RadioBrowserService.categories) { category in
                            Button(category.name) {
                                categoryID = category.id
                                query = ""
                                load(category: category)
                            }
                            .buttonStyle(.bordered)
                            .tint(categoryID == category.id && query.isEmpty
                                  ? .pink : .gray)
                        }
                    }
                    .padding(.vertical, 2)
                }
                Text("5 万+ 公开网络电台，免费直播、无需登录。直播不能拖进度；点心形收藏电台。只显示 https 可播的台。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            if !favoriteStations.isEmpty {
                Section("收藏的电台（\(favoriteStations.count)）") {
                    ForEach(Array(favoriteStations.enumerated()),
                            id: \.offset) { offset, track in
                        PlatformTrackRow(track: track,
                                         queue: favoriteStations,
                                         queueIndex: offset)
                    }
                }
            }
            if isLoading {
                Section {
                    HStack {
                        ProgressView()
                        Text("加载电台中…").foregroundColor(.secondary)
                    }
                }
            } else if let errorText = errorText, stations.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(errorText)
                            .foregroundColor(.orange)
                            .font(.subheadline)
                        Button("重试") { reloadCurrent() }
                            .buttonStyle(.bordered)
                    }
                }
            } else if stations.isEmpty {
                Section {
                    Text("没有找到可播的电台，换个关键词或分类试试。")
                        .foregroundColor(.secondary)
                }
            } else {
                Section("电台（\(stations.count)）") {
                    ForEach(Array(stations.enumerated()),
                            id: \.offset) { offset, track in
                        PlatformTrackRow(track: track, queue: stations,
                                         queueIndex: offset)
                    }
                    if let errorText = errorText {
                        Text(errorText)
                            .font(.caption)
                            .foregroundColor(.orange)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("网络电台")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if stations.isEmpty && !isLoading {
                reloadCurrent()
            }
        }
    }

    private func reloadCurrent() {
        if query.trimmingCharacters(in: .whitespaces).isEmpty {
            if let category = RadioBrowserService.categories
                .first(where: { $0.id == categoryID }) {
                load(category: category)
            }
        } else {
            search()
        }
    }

    private func load(category: RadioBrowserService.Category) {
        generation += 1
        let current = generation
        isLoading = true
        errorText = nil
        Task {
            do {
                let found = try await RadioBrowserService.stations(
                    category: category)
                await MainActor.run {
                    guard current == generation else { return }
                    stations = found
                    isLoading = false
                }
            } catch is CancellationError {
                await MainActor.run {
                    guard current == generation else { return }
                    isLoading = false
                }
            } catch {
                await MainActor.run {
                    guard current == generation else { return }
                    isLoading = false
                    errorText = "加载失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func search() {
        let term = query.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else {
            reloadCurrent()
            return
        }
        generation += 1
        let current = generation
        isLoading = true
        errorText = nil
        Task {
            do {
                let found = try await RadioBrowserService.search(
                    keyword: term)
                await MainActor.run {
                    guard current == generation else { return }
                    stations = found
                    isLoading = false
                }
            } catch is CancellationError {
                await MainActor.run {
                    guard current == generation else { return }
                    isLoading = false
                }
            } catch {
                await MainActor.run {
                    guard current == generation else { return }
                    isLoading = false
                    errorText = "搜索失败：\(error.localizedDescription)"
                }
            }
        }
    }
}
