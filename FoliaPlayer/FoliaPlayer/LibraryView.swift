import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject var library: LibraryStore
    @State private var showImporter = false

    var body: some View {
        NavigationView {
            Group {
                if library.localTracks.isEmpty {
                    VStack(spacing: 14) {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 46))
                            .foregroundColor(.secondary)
                        Text("还没有本地音乐")
                            .font(.headline)
                        Text("从「文件」导入 mp3 / m4a / wav / flac 等音频，\n也可以一起导入同名的 .lrc 歌词文件。")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                        Button("导入音乐") { showImporter = true }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding()
                } else {
                    List {
                        ForEach(Array(library.localTracks.enumerated()), id: \.offset) { offset, track in
                            TrackRow(track: track, queue: library.localTracks, queueIndex: offset)
                                .swipeActions(edge: .trailing) {
                                    Button(role: .destructive) {
                                        library.deleteLocal(track)
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("本地曲库")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showImporter = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.audio, UTType(filenameExtension: "lrc") ?? .plainText],
                allowsMultipleSelection: true
            ) { result in
                if case .success(let urls) = result {
                    library.importFiles(urls)
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

struct FavoritesView: View {
    @EnvironmentObject var library: LibraryStore

    var body: some View {
        NavigationView {
            List {
                Section {
                    if library.favorites.isEmpty {
                        Text("点歌曲旁边的爱心即可收藏到本地")
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(Array(library.favorites.enumerated()), id: \.offset) { offset, track in
                            TrackRow(track: track, queue: library.favorites, queueIndex: offset)
                                .swipeActions(edge: .trailing) {
                                    Button(role: .destructive) {
                                        library.toggleFavorite(track)
                                    } label: {
                                        Label("取消本地收藏", systemImage: "heart.slash")
                                    }
                                }
                        }
                    }
                } header: {
                    Text("本地收藏")
                } footer: {
                    Text("这里是本地收藏，只保存在这台设备上，不会同步到任何平台。想同步到网易云 / QQ 音乐的「我喜欢」，长按歌曲选「红心同步到平台」；两者互不影响，取消本地收藏不会动平台红心。")
                }
                Section {
                    if library.recent.isEmpty {
                        Text("还没有播放记录")
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(Array(library.recent.enumerated()), id: \.offset) { offset, track in
                            TrackRow(track: track, queue: library.recent, queueIndex: offset)
                                .swipeActions(edge: .trailing) {
                                    Button(role: .destructive) {
                                        library.removeRecent(track)
                                    } label: {
                                        Label("删除记录", systemImage: "trash")
                                    }
                                }
                        }
                    }
                } header: {
                    HStack {
                        Text("最近播放")
                        Spacer()
                        if !library.recent.isEmpty {
                            Button("清空") {
                                library.clearRecent()
                            }
                            .font(.caption)
                        }
                    }
                } footer: {
                    Text("自动切歌、队列点跳、锁屏切歌都会记录；左滑可删除单条。")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("收藏")
        }
        .navigationViewStyle(.stack)
    }
}
