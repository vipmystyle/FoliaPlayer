import SwiftUI

struct SearchView: View {
    @EnvironmentObject var library: LibraryStore
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var query = ""
    @State private var source = "apple"
    @State private var results: [Track] = []
    @State private var isLoading = false
    @State private var errorText: String?

    private var columns: [GridItem] {
        if sizeClass == .regular {
            return [GridItem(.adaptive(minimum: 300), spacing: 8)]
        }
        return [GridItem(.flexible())]
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("来源", selection: $source) {
                        Text("Apple 试听").tag("apple")
                        Text("Audius 全曲").tag("audius")
                    }
                    .pickerStyle(.segmented)

                    if isLoading {
                        HStack {
                            Spacer()
                            ProgressView("搜索中…")
                            Spacer()
                        }
                        .padding(.top, 40)
                    } else if let errorText = errorText, results.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(errorText)
                                .foregroundColor(.secondary)
                            if !library.searchHistory.isEmpty {
                                searchHistorySection
                            }
                        }
                        .padding(.top, 20)
                    } else if results.isEmpty {
                        if library.searchHistory.isEmpty {
                            VStack(spacing: 10) {
                                Image(systemName: "music.mic")
                                    .font(.system(size: 44))
                                    .foregroundColor(.secondary)
                                Text("搜歌名或歌手，在线播放并看全屏歌词")
                                    .foregroundColor(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 60)
                        } else {
                            searchHistorySection
                        }
                    } else {
                        LazyVGrid(columns: columns, spacing: 8) {
                            ForEach(Array(results.enumerated()), id: \.offset) { offset, track in
                                TrackRow(track: track, queue: results, queueIndex: offset)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 4)
                            }
                        }
                    }
                }
                .padding()
            }
            .navigationTitle("沉浸音乐")
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索歌曲 / 歌手")
            .onSubmit(of: .search) {
                search()
            }
        }
        .navigationViewStyle(.stack)
    }

    /// 搜索历史（只存本机，最多 20 条）：点选重搜，可单条删除或清空。
    private var searchHistorySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("搜索历史")
                    .font(.headline)
                Spacer()
                Button("清空") {
                    library.clearSearchHistory()
                }
                .font(.subheadline)
                .foregroundColor(.secondary)
            }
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
                .padding(.vertical, 6)
                .contentShape(Rectangle())
                .onTapGesture {
                    query = term
                    search()
                }
            }
            Text("搜索历史只保存在这台设备上，不会上传。")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(.top, 8)
    }

    private func search() {
        let term = query.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else { return }
        library.addSearchHistory(term)
        isLoading = true
        errorText = nil
        Task {
            do {
                let found: [Track]
                if source == "apple" {
                    found = try await APIService.searchApple(term)
                } else {
                    found = try await APIService.searchAudius(term)
                }
                await MainActor.run {
                    results = found
                    isLoading = false
                    if found.isEmpty { errorText = "没有找到相关歌曲，换个关键词试试。" }
                }
            } catch {
                await MainActor.run {
                    isLoading = false
                    errorText = "搜索失败，请检查网络后重试。"
                }
            }
        }
    }
}
