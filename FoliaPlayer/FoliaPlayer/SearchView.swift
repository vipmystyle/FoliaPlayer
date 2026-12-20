import SwiftUI

// MARK: - 聚合搜索
//
// 默认从所有已添加音源并行搜索：4 个内置免费音源 + 5sing +
// 自定义音源 + Apple 试听 / Audius。结果按音源分组标注来源，
// 每个音源可单独开关（持久化），单个音源失败不影响其他音源。
// 各平台账号的歌单内搜索仍在「平台」页对应平台里。

struct AggregateSource: Identifiable {
    var id: String
    var name: String
    var search: (String) async throws -> [Track]
}

struct AggregateGroup: Identifiable {
    var id: String
    var name: String
    var tracks: [Track]
    var errorText: String?
}

enum AggregateSearchSettings {
    private static let disabledKey = "aggregate.disabledSources"

    static var disabledIDs: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: disabledKey) ?? [])
    }

    static func isEnabled(_ id: String) -> Bool {
        !disabledIDs.contains(id)
    }

    static func setEnabled(_ enabled: Bool, for id: String) {
        var disabled = disabledIDs
        if enabled {
            disabled.remove(id)
        } else {
            disabled.insert(id)
        }
        UserDefaults.standard.set(Array(disabled), forKey: disabledKey)
    }
}

struct SearchView: View {
    @EnvironmentObject var library: LibraryStore
    @ObservedObject private var customStore = CustomSourceStore.shared
    @State private var query = ""
    @State private var groups: [AggregateGroup] = []
    @State private var isLoading = false
    @State private var hasSearched = false
    @State private var showSourceToggles = false
    @State private var toggleRefresh = 0
    @State private var searchGeneration = 0
    @State private var searchTask: Task<Void, Never>?
    @State private var pendingSourceCount = 0

    /// 全部可聚合音源（顺序即结果分组顺序）。
    private var allSources: [AggregateSource] {
        var sources: [AggregateSource] = [
            AggregateSource(id: "openverse", name: "Openverse 免费音乐") { term in
                try await OpenverseService.search(keyword: term, page: 1).tracks
            },
            AggregateSource(id: "archive", name: "Internet Archive 免费专辑") { term in
                try await ArchiveService.aggregateTracks(keyword: term)
            },
            AggregateSource(id: "ccmixter", name: "ccMixter 免费音乐") { term in
                try await CCMixterService.search(keyword: term, page: 1).tracks
            },
            AggregateSource(id: "wikimedia", name: "Wikimedia Commons 免费音乐") { term in
                try await WikimediaService.search(keyword: term, page: 1).tracks
            },
            AggregateSource(id: "radio", name: "网络电台直播") { term in
                try await RadioBrowserService.search(keyword: term)
            },
            AggregateSource(id: "fivesing", name: "5sing 原创音乐") { term in
                try await FiveSingService.searchSongs(keyword: term, page: 1).tracks
            },
            AggregateSource(id: "apple", name: "Apple 试听") { term in
                try await APIService.searchApple(term)
            },
            AggregateSource(id: "audius", name: "Audius 全曲") { term in
                try await APIService.searchAudius(term)
            }
        ]
        for config in customStore.sources {
            let snapshot = config
            sources.append(AggregateSource(
                id: "custom:\(config.id)",
                name: "自定义：\(config.name)"
            ) { term in
                try await CustomSourceService.search(
                    config: snapshot, keyword: term, page: 1).tracks
            })
        }
        return sources
    }

    private func isSourceEnabled(_ source: AggregateSource) -> Bool {
        if source.id.hasPrefix("custom:") {
            let configID = String(source.id.dropFirst("custom:".count))
            return customStore.source(id: configID)?.enabled ?? false
        }
        return AggregateSearchSettings.isEnabled(source.id)
    }

    private var enabledSources: [AggregateSource] {
        allSources.filter { isSourceEnabled($0) }
    }

    var body: some View {
        NavigationView {
            List {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass.circle")
                            .foregroundColor(.pink)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("聚合搜索（全部音源）")
                                .font(.subheadline).bold()
                            Text("默认同时搜 \(enabledSources.count) 个已开启音源：内置免费音源、5sing、自定义音源、Apple / Audius。结果按音源分组。")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Button("音源开关") {
                            showSourceToggles = true
                        }
                        .font(.caption)
                    }
                    .padding(.vertical, 2)
                    Text("各平台账号（网易云/QQ/酷狗等）的个人歌单与平台内搜索在「平台」页里。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                if isLoading {
                    Section {
                        HStack {
                            ProgressView()
                            Text(pendingSourceCount > 0
                                 ? "正在搜索，还有 \(pendingSourceCount) 个音源未返回…（已返回的先显示）"
                                 : "正在从各音源搜索…")
                                .foregroundColor(.secondary)
                        }
                    }
                }
                if !hasSearched {
                    if library.searchHistory.isEmpty {
                        Section {
                            VStack(spacing: 10) {
                                Image(systemName: "music.mic")
                                    .font(.system(size: 44))
                                    .foregroundColor(.secondary)
                                Text("搜歌名或歌手，从全部音源找歌，在线播放并看全屏歌词")
                                    .foregroundColor(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 30)
                        }
                    } else {
                        searchHistorySection
                    }
                } else if groups.isEmpty && !isLoading {
                    Section {
                        Text("没有开启的音源。点上方「音源开关」打开至少一个音源再搜。")
                            .foregroundColor(.secondary)
                    }
                } else {
                    ForEach(groups) { group in
                        Section("\(group.name)（\(group.tracks.count) 首）") {
                            if let errorText = group.errorText {
                                Text("该音源搜索失败：\(errorText)（其他音源不受影响）")
                                    .font(.caption)
                                    .foregroundColor(.orange)
                            } else if group.tracks.isEmpty {
                                Text("该音源没有找到相关歌曲。")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            } else {
                                ForEach(Array(group.tracks.enumerated()),
                                        id: \.offset) { offset, track in
                                    PlatformTrackRow(
                                        track: track, queue: group.tracks,
                                        queueIndex: offset)
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("沉浸音乐")
            .searchable(text: $query,
                        placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "搜索歌曲 / 歌手（全部音源）")
            .onSubmit(of: .search) {
                search()
            }
            .sheet(isPresented: $showSourceToggles) {
                sourceToggleSheet
            }
            .onDisappear {
                // 离开页面取消未完成的聚合搜索，不让请求在后台空跑
                searchTask?.cancel()
                searchTask = nil
                if isLoading {
                    isLoading = false
                    pendingSourceCount = 0
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    // MARK: 音源开关

    private var sourceToggleSheet: some View {
        NavigationView {
            List {
                Section("参与聚合搜索的音源") {
                    ForEach(allSources) { source in
                        Toggle(source.name, isOn: Binding(
                            get: { isSourceEnabled(source) },
                            set: { enabled in
                                if source.id.hasPrefix("custom:") {
                                    let configID = String(
                                        source.id.dropFirst("custom:".count))
                                    if let config = customStore.source(id: configID) {
                                        customStore.setEnabled(enabled, for: config)
                                    }
                                } else {
                                    AggregateSearchSettings.setEnabled(
                                        enabled, for: source.id)
                                }
                                toggleRefresh += 1
                            }
                        ))
                    }
                    .id(toggleRefresh)
                }
                Section {
                    Text("开关会记住，下次搜索按此设置。自定义音源在「平台 → 自定义音源」里添加和管理。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("音源开关")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showSourceToggles = false }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    /// 搜索历史（只存本机，最多 20 条）：点选重搜，可单条删除或清空。
    private var searchHistorySection: some View {
        Section("搜索历史") {
            ForEach(library.searchHistory, id: \.self) { term in
                HStack(spacing: 10) {
                    Image(systemName: "clock.arrow.circlepath")
                        .foregroundColor(.secondary)
                    Text(term)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        library.removeSearchHistory(term)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("删除这条搜索历史")
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    query = term
                    search()
                }
            }
            Button("清空搜索历史", role: .destructive) {
                library.clearSearchHistory()
            }
            Text("搜索历史只保存在这台设备上，不会上传。")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    private func search() {
        let term = query.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else { return }
        let sources = enabledSources
        // 没有开启的音源时不记搜索历史（搜了也无处可查）
        if !sources.isEmpty {
            library.addSearchHistory(term)
        }
        // 新搜索取消旧搜索，避免旧请求空跑并覆盖新结果
        searchTask?.cancel()
        searchGeneration += 1
        let generation = searchGeneration
        isLoading = true
        hasSearched = true
        groups = []
        pendingSourceCount = sources.count
        guard !sources.isEmpty else {
            isLoading = false
            pendingSourceCount = 0
            return
        }
        searchTask = Task {
            // 并行搜全部已开启音源：逐源到达逐组刷新，
            // 单源失败/超时只标注该组，不拖住其他音源。
            await withTaskGroup(of: (Int, AggregateGroup?).self) { taskGroup in
                for (index, source) in sources.enumerated() {
                    taskGroup.addTask {
                        do {
                            let tracks = try await Self.searchWithTimeout(
                                source: source, term: term)
                            return (index, AggregateGroup(
                                id: source.id, name: source.name,
                                tracks: tracks, errorText: nil))
                        } catch is CancellationError {
                            return (index, nil)
                        } catch {
                            return (index, AggregateGroup(
                                id: source.id, name: source.name,
                                tracks: [],
                                errorText: error.localizedDescription))
                        }
                    }
                }
                var arrived: [(Int, AggregateGroup)] = []
                for await (index, group) in taskGroup {
                    if Task.isCancelled { break }
                    guard let group = group else { continue }
                    arrived.append((index, group))
                    let snapshot = arrived.sorted { $0.0 < $1.0 }.map { $0.1 }
                    let pending = sources.count - arrived.count
                    await MainActor.run {
                        guard generation == searchGeneration else { return }
                        groups = snapshot
                        pendingSourceCount = pending
                    }
                }
            }
            await MainActor.run {
                guard generation == searchGeneration else { return }
                isLoading = false
                pendingSourceCount = 0
            }
        }
    }

    /// 单源搜索超时（30 秒）：慢源不拖住整页，超时在该组如实标注。
    /// 外层取消时 CancellationError 如实上抛，不转成失败文案。
    private static func searchWithTimeout(
        source: AggregateSource, term: String) async throws -> [Track] {
        try await withThrowingTaskGroup(of: [Track].self) { group in
            group.addTask {
                try await source.search(term)
            }
            group.addTask {
                try await Task.sleep(nanoseconds: 30_000_000_000)
                throw PlatformError.message("搜索超时（30 秒），已跳过该音源。")
            }
            guard let result = try await group.next() else {
                throw PlatformError.message("搜索失败，请稍后再试。")
            }
            group.cancelAll()
            return result
        }
    }
}
