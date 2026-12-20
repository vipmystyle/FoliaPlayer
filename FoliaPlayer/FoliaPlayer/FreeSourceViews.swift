import SwiftUI

// MARK: - 署名与授权详情（长按歌曲进入）

struct AttributionSheet: View {
    @Environment(\.presentationMode) private var presentationMode
    @Environment(\.openURL) private var openURL
    var track: Track

    var body: some View {
        NavigationView {
            List {
                Section("歌曲") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(track.title).font(.headline)
                        Text("\(track.artist) · \(track.sourceLabel)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 2)
                }
                if let attribution = track.attribution {
                    Section("署名与授权") {
                        Text(attribution)
                            .font(.subheadline)
                        Text("免费音源的作品由创作者以 CC 等自由授权发布。分享或再使用时请保留署名并遵守对应授权条款；具体条款以源站标注为准。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                if let external = track.externalURL, let url = URL(string: external) {
                    Section {
                        Button {
                            openURL(url)
                        } label: {
                            Label("在源站打开（查看授权原文）",
                                  systemImage: "arrow.up.forward.app")
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("署名与授权")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { presentationMode.wrappedValue.dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

// MARK: - 通用音源搜索页（搜索 + 翻页 + 免登录浏览）

struct SourceSearchView: View {
    var title: String
    var note: String
    var browseHint: String = "不输入关键词直接点搜索，可浏览推荐/最新。"
    /// (关键词, 页码) -> (曲目, 是否还有下一页)
    var searchPage: (String, Int) async throws -> (tracks: [Track], hasMore: Bool)

    @State private var query = ""
    @State private var results: [Track] = []
    @State private var page = 1
    @State private var hasMore = false
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var errorText: String?
    @State private var hasSearched = false
    @State private var searchGeneration = 0

    var body: some View {
        List {
            Section {
                HStack {
                    TextField("搜索歌曲 / 歌手（可留空浏览）", text: $query)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                        .onSubmit { search() }
                    Button("搜索") { search() }
                        .buttonStyle(.borderedProminent)
                        .disabled(isLoading)
                }
                Text(note)
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text(browseHint)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            if isLoading {
                Section {
                    HStack {
                        ProgressView()
                        Text("加载中…").foregroundColor(.secondary)
                    }
                }
            } else if let errorText = errorText, results.isEmpty, !hasMore {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(errorText)
                            .foregroundColor(.orange)
                            .font(.subheadline)
                        Button("重试") { search() }
                            .buttonStyle(.bordered)
                    }
                }
            } else if results.isEmpty && hasSearched {
                Section {
                    // 本页被过滤成空（如只有 ogg）但还有下一页时，
                    // 给出继续加载入口，不误报没找到
                    Text(hasMore
                         ? "本页没有可播放的结果，可继续加载下一页。"
                         : "没有找到相关歌曲，换个关键词试试。")
                        .foregroundColor(.secondary)
                    if hasMore {
                        Button {
                            loadMore()
                        } label: {
                            if isLoadingMore {
                                HStack {
                                    ProgressView()
                                    Text("加载中…")
                                }
                            } else {
                                Label("继续加载", systemImage: "chevron.down.circle")
                            }
                        }
                        .disabled(isLoadingMore)
                    }
                    if let errorText = errorText {
                        Text(errorText)
                            .font(.caption)
                            .foregroundColor(.orange)
                    }
                }
            } else if !results.isEmpty {
                Section("结果（\(results.count) 首）") {
                    ForEach(Array(results.enumerated()), id: \.offset) { offset, track in
                        PlatformTrackRow(track: track, queue: results,
                                         queueIndex: offset)
                    }
                    if hasMore {
                        Button {
                            loadMore()
                        } label: {
                            if isLoadingMore {
                                HStack {
                                    ProgressView()
                                    Text("加载中…")
                                }
                            } else {
                                Label("加载更多", systemImage: "chevron.down.circle")
                            }
                        }
                        .disabled(isLoadingMore)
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
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if !hasSearched && !isLoading {
                search()
            }
        }
    }

    private func search() {
        let term = query.trimmingCharacters(in: .whitespaces)
        if !term.isEmpty {
            LibraryStore.shared.addSearchHistory(term)
        }
        searchGeneration += 1
        let generation = searchGeneration
        isLoading = true
        errorText = nil
        page = 1
        Task {
            do {
                let found = try await searchPage(term, 1)
                await MainActor.run {
                    guard generation == searchGeneration else { return }
                    results = found.tracks
                    hasMore = found.hasMore
                    isLoading = false
                    hasSearched = true
                }
            } catch {
                await MainActor.run {
                    guard generation == searchGeneration else { return }
                    isLoading = false
                    hasSearched = true
                    errorText = "加载失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func loadMore() {
        guard hasMore, !isLoadingMore else { return }
        let term = query.trimmingCharacters(in: .whitespaces)
        let nextPage = page + 1
        let generation = searchGeneration
        isLoadingMore = true
        errorText = nil
        Task {
            do {
                let found = try await searchPage(term, nextPage)
                await MainActor.run {
                    isLoadingMore = false
                    guard generation == searchGeneration else { return }
                    // 去重追加（翻页结果可能与上一页重叠）；
                    // 去重后新增 0 首就停翻页，避免无限加载重复页
                    let existing = Set(results.map { $0.id })
                    let newTracks = found.tracks.filter {
                        !existing.contains($0.id)
                    }
                    results.append(contentsOf: newTracks)
                    page = nextPage
                    hasMore = found.hasMore && !newTracks.isEmpty
                }
            } catch {
                await MainActor.run {
                    isLoadingMore = false
                    guard generation == searchGeneration else { return }
                    errorText = "加载更多失败：\(error.localizedDescription)"
                }
            }
        }
    }
}

// MARK: - 四个内置免费音源入口

struct OpenverseView: View {
    var body: some View {
        SourceSearchView(
            title: "Openverse 免费音乐",
            note: "Jamendo 曲库的 CC 授权音乐，免费全曲、无需登录。每首歌下方标注署名与授权，长按可看详情并跳源站。",
            searchPage: { keyword, page in
                try await OpenverseService.search(keyword: keyword, page: page)
            }
        )
    }
}

struct CCMixterView: View {
    var body: some View {
        SourceSearchView(
            title: "ccMixter 免费音乐",
            note: "ccMixter 社区的 CC 授权音乐，免费全曲、无需登录（已过滤素材/清唱片段）。每首歌下方标注署名与授权，长按可看详情并跳源站。",
            searchPage: { keyword, page in
                try await CCMixterService.search(keyword: keyword, page: page)
            }
        )
    }
}

struct WikimediaView: View {
    var body: some View {
        SourceSearchView(
            title: "Wikimedia Commons 免费音乐",
            note: "维基共享资源的 CC / 公有领域音频，免费全曲、无需登录。只显示 iOS 可播放的 mp3/flac/m4a（ogg 已过滤）。每首歌下方标注署名与授权，长按可看详情并跳源站。",
            searchPage: { keyword, page in
                try await WikimediaService.search(keyword: keyword, page: page)
            }
        )
    }
}

// MARK: - Internet Archive Netlabels（专辑 → 曲目两级）

struct ArchiveView: View {
    @State private var query = ""
    @State private var albums: [ArchiveAlbum] = []
    @State private var page = 1
    @State private var hasMore = false
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var errorText: String?
    @State private var hasSearched = false
    @State private var searchGeneration = 0
    @State private var collection = "netlabels"

    var body: some View {
        List {
            Section {
                Picker("集合", selection: $collection) {
                    ForEach(ArchiveService.collections, id: \.id) { item in
                        Text(item.name).tag(item.id)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: collection) { _ in search() }
                HStack {
                    TextField("搜索专辑 / 艺人（可留空看最新）", text: $query)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                        .onSubmit { search() }
                    Button("搜索") { search() }
                        .buttonStyle(.borderedProminent)
                        .disabled(isLoading)
                }
                Text("Internet Archive 白名单集合：独立厂牌、78 转老唱片、授权音乐库，免费全曲、无需登录，只收明确授权/公版。点专辑看曲目，每首歌标注署名与授权。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            if isLoading {
                Section {
                    HStack {
                        ProgressView()
                        Text("加载中…").foregroundColor(.secondary)
                    }
                }
            } else if let errorText = errorText, albums.isEmpty, !hasMore {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(errorText)
                            .foregroundColor(.orange)
                            .font(.subheadline)
                        Button("重试") { search() }
                            .buttonStyle(.bordered)
                    }
                }
            } else if albums.isEmpty && hasSearched {
                Section {
                    Text(hasMore
                         ? "本页没有专辑，可继续加载下一页。"
                         : "没有找到相关专辑，换个关键词试试。")
                        .foregroundColor(.secondary)
                    if hasMore {
                        Button {
                            loadMore()
                        } label: {
                            if isLoadingMore {
                                HStack {
                                    ProgressView()
                                    Text("加载中…")
                                }
                            } else {
                                Label("继续加载", systemImage: "chevron.down.circle")
                            }
                        }
                        .disabled(isLoadingMore)
                    }
                    if let errorText = errorText {
                        Text(errorText)
                            .font(.caption)
                            .foregroundColor(.orange)
                    }
                }
            } else if !albums.isEmpty {
                Section("专辑（\(albums.count) 张）") {
                    ForEach(albums) { album in
                        NavigationLink(destination: ArchiveAlbumView(album: album)) {
                            HStack(spacing: 12) {
                                AsyncImage(url: URL(string: album.artworkURL)) { phase in
                                    if let image = phase.image {
                                        image.resizable().scaledToFill()
                                    } else {
                                        Color(uiColor: .secondarySystemBackground)
                                    }
                                }
                                .frame(width: 48, height: 48)
                                .clipped()
                                .cornerRadius(6)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(album.title).lineLimit(1)
                                    Text(album.creator)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                    if let license = album.licenseURL {
                                        Text("授权：\(license)")
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                            }
                        }
                    }
                    if hasMore {
                        Button {
                            loadMore()
                        } label: {
                            if isLoadingMore {
                                HStack {
                                    ProgressView()
                                    Text("加载中…")
                                }
                            } else {
                                Label("加载更多专辑", systemImage: "chevron.down.circle")
                            }
                        }
                        .disabled(isLoadingMore)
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
        .navigationTitle("Internet Archive 免费专辑")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if !hasSearched && !isLoading {
                search()
            }
        }
    }

    private func search() {
        let term = query.trimmingCharacters(in: .whitespaces)
        if !term.isEmpty {
            LibraryStore.shared.addSearchHistory(term)
        }
        searchGeneration += 1
        let generation = searchGeneration
        isLoading = true
        errorText = nil
        page = 1
        Task {
            do {
                let found = try await ArchiveService.searchAlbums(
                    keyword: term, page: 1, collection: collection)
                await MainActor.run {
                    guard generation == searchGeneration else { return }
                    albums = found.albums
                    hasMore = found.hasMore
                    isLoading = false
                    hasSearched = true
                }
            } catch {
                await MainActor.run {
                    guard generation == searchGeneration else { return }
                    isLoading = false
                    hasSearched = true
                    errorText = "加载失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func loadMore() {
        guard hasMore, !isLoadingMore else { return }
        let term = query.trimmingCharacters(in: .whitespaces)
        let nextPage = page + 1
        let generation = searchGeneration
        isLoadingMore = true
        errorText = nil
        Task {
            do {
                let found = try await ArchiveService.searchAlbums(
                    keyword: term, page: nextPage, collection: collection)
                await MainActor.run {
                    isLoadingMore = false
                    guard generation == searchGeneration else { return }
                    let existing = Set(albums.map { $0.id })
                    let newAlbums = found.albums.filter {
                        !existing.contains($0.id)
                    }
                    albums.append(contentsOf: newAlbums)
                    page = nextPage
                    // 去重后新增 0 张就停翻页
                    hasMore = found.hasMore && !newAlbums.isEmpty
                }
            } catch {
                await MainActor.run {
                    isLoadingMore = false
                    guard generation == searchGeneration else { return }
                    errorText = "加载更多失败：\(error.localizedDescription)"
                }
            }
        }
    }
}

struct ArchiveAlbumView: View {
    @Environment(\.openURL) private var openURL
    var album: ArchiveAlbum

    var body: some View {
        AsyncTrackListView(
            title: album.title,
            headerText: "艺人/厂牌：\(album.creator)\(album.licenseURL.map { "\n授权：\($0)" } ?? "")\n来源：Internet Archive（\(ArchiveService.collectionName(album.collection))，免费专辑）"
        ) {
            try await ArchiveService.albumTracks(album)
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    if let url = URL(string: album.detailURL) {
                        openURL(url)
                    }
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                }
                .accessibilityLabel("在 Internet Archive 打开")
            }
        }
    }
}
