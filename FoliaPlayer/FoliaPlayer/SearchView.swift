import SwiftUI

struct SearchView: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var query = ""
    @State private var source = "apple"
    @State private var results: [Track] = []
    @State private var isLoading = false
    @State private var errorText: String?

    private var columns: [GridItem] {
        if sizeClass == .regular {
            return [GridItem(.adaptive(minimum: 340), spacing: 8)]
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
                    } else if let errorText = errorText {
                        Text(errorText)
                            .foregroundColor(.secondary)
                            .padding(.top, 40)
                    } else if results.isEmpty {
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
                        LazyVGrid(columns: columns, spacing: 8) {
                            ForEach(results) { track in
                                TrackRow(track: track, queue: results)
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

    private func search() {
        let term = query.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else { return }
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
