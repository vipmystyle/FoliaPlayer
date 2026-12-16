import Foundation
import Combine
import AVFoundation

final class LibraryStore: ObservableObject {
    /// 全局单例：App 注入的 EnvironmentObject 与各处直接记录
    /// （搜索历史 / 最近播放）必须是同一个实例，避免数据分叉。
    static let shared = LibraryStore()

    @Published var localTracks: [Track] = []
    @Published var favorites: [Track] = []
    @Published var recent: [Track] = []
    /// 搜索历史关键词（最新在前，上限 20，只存本机 JSON）。
    @Published var searchHistory: [String] = []

    static var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    init() {
        localTracks = Self.load("localTracks.json")
        favorites = Self.load("favorites.json")
        recent = Self.load("recent.json")
        searchHistory = Self.loadStrings("searchHistory.json")
    }

    private static func loadStrings(_ name: String) -> [String] {
        let url = documentsURL.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url),
              let values = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return Array(values.prefix(20))
    }

    private func saveStrings(_ values: [String], _ name: String) {
        let url = Self.documentsURL.appendingPathComponent(name)
        if let data = try? JSONEncoder().encode(values) {
            try? data.write(to: url, options: .atomic)
        }
    }

    // MARK: - Persistence (JSON files in Documents)

    private static func load(_ name: String) -> [Track] {
        let url = documentsURL.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url),
              let tracks = try? JSONDecoder().decode([Track].self, from: data) else {
            return []
        }
        return tracks
    }

    /// 读取本地 .lrc 文本：先按 UTF-8 解码，失败回退 GB18030
    /// （国内很多 LRC 文件是 GBK/GB18030 编码，UTF-8 解码会整文件失败）。
    /// 解析为空时由调用方走网络歌词兜底。
    static func readLyricsText(fileName: String) -> String? {
        let url = documentsURL.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        if let text = String(data: data, encoding: .utf8) {
            return text
        }
        let gb18030 = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            )
        )
        return String(data: data, encoding: gb18030)
    }

    private func save(_ tracks: [Track], _ name: String) {
        let url = Self.documentsURL.appendingPathComponent(name)
        if let data = try? JSONEncoder().encode(tracks) {
            try? data.write(to: url, options: .atomic)
        }
    }

    // MARK: - Favorites / Recent

    func isFavorite(_ track: Track) -> Bool {
        favorites.contains { $0.id == track.id }
    }

    func toggleFavorite(_ track: Track) {
        if isFavorite(track) {
            favorites.removeAll { $0.id == track.id }
        } else {
            favorites.insert(track, at: 0)
        }
        save(favorites, "favorites.json")
    }

    func clearFavoritesAndRecent() {
        favorites = []
        recent = []
        save(favorites, "favorites.json")
        save(recent, "recent.json")
    }

    /// 记录最近播放：由 PlayerManager 在真正开始播放时统一调用
    /// （点播 / 自动切歌 / 队列点跳 / 锁屏切歌 / 淡入淡出扶正都走这里）。
    /// 同一首去重并移到最前，上限 50 首。
    func addRecent(_ track: Track) {
        recent.removeAll { $0.id == track.id }
        recent.insert(track, at: 0)
        if recent.count > 50 { recent = Array(recent.prefix(50)) }
        save(recent, "recent.json")
    }

    func removeRecent(_ track: Track) {
        recent.removeAll { $0.id == track.id }
        save(recent, "recent.json")
    }

    func removeRecent(at offsets: IndexSet) {
        recent.remove(atOffsets: offsets)
        save(recent, "recent.json")
    }

    func clearRecent() {
        recent = []
        save(recent, "recent.json")
    }

    // MARK: - 搜索历史（只存本机，上限 20）

    func addSearchHistory(_ term: String) {
        let keyword = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return }
        searchHistory.removeAll { $0 == keyword }
        searchHistory.insert(keyword, at: 0)
        if searchHistory.count > 20 {
            searchHistory = Array(searchHistory.prefix(20))
        }
        saveStrings(searchHistory, "searchHistory.json")
    }

    func removeSearchHistory(_ term: String) {
        searchHistory.removeAll { $0 == term }
        saveStrings(searchHistory, "searchHistory.json")
    }

    func clearSearchHistory() {
        searchHistory = []
        saveStrings(searchHistory, "searchHistory.json")
    }

    // MARK: - Local import

    /// Imports audio and .lrc files picked by the user. Files are copied into
    /// Documents so they survive relaunch. An .lrc whose base name matches an
    /// audio file is paired with that track automatically.
    func importFiles(_ urls: [URL]) {
        var lyricFiles: [String: String] = [:] // base name -> stored file name

        for url in urls where url.pathExtension.lowercased() == "lrc" {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let stored = uniqueName(for: url.lastPathComponent)
            let dest = Self.documentsURL.appendingPathComponent(stored)
            if (try? FileManager.default.copyItem(at: url, to: dest)) != nil {
                lyricFiles[url.deletingPathExtension().lastPathComponent.lowercased()] = stored
            }
        }

        for url in urls where url.pathExtension.lowercased() != "lrc" {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let stored = uniqueName(for: url.lastPathComponent)
            let dest = Self.documentsURL.appendingPathComponent(stored)
            guard (try? FileManager.default.copyItem(at: url, to: dest)) != nil else { continue }

            var track = Track(
                id: "local-\(stored)",
                title: url.deletingPathExtension().lastPathComponent,
                artist: "未知歌手",
                album: nil,
                artworkURL: nil,
                artworkFileName: nil,
                streamURL: nil,
                localFileName: stored,
                lyricsFileName: lyricFiles[url.deletingPathExtension().lastPathComponent.lowercased()],
                duration: nil,
                source: "local"
            )
            readMetadata(into: &track, fileURL: dest)
            localTracks.insert(track, at: 0)
        }

        // Pair lyrics imported after their audio file.
        for index in localTracks.indices {
            if localTracks[index].lyricsFileName == nil,
               let name = localTracks[index].localFileName {
                let base = (name as NSString).deletingPathExtension.lowercased()
                if let lrc = lyricFiles[base] {
                    localTracks[index].lyricsFileName = lrc
                }
            }
        }
        save(localTracks, "localTracks.json")
    }

    func deleteLocal(_ track: Track) {
        if let name = track.localFileName {
            try? FileManager.default.removeItem(at: Self.documentsURL.appendingPathComponent(name))
        }
        if let name = track.lyricsFileName {
            try? FileManager.default.removeItem(at: Self.documentsURL.appendingPathComponent(name))
        }
        if let name = track.artworkFileName {
            try? FileManager.default.removeItem(at: Self.documentsURL.appendingPathComponent(name))
        }
        localTracks.removeAll { $0.id == track.id }
        save(localTracks, "localTracks.json")
    }

    private func uniqueName(for fileName: String) -> String {
        let fm = FileManager.default
        if !fm.fileExists(atPath: Self.documentsURL.appendingPathComponent(fileName).path) {
            return fileName
        }
        let base = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        var n = 1
        while true {
            let candidate = ext.isEmpty ? "\(base)-\(n)" : "\(base)-\(n).\(ext)"
            if !fm.fileExists(atPath: Self.documentsURL.appendingPathComponent(candidate).path) {
                return candidate
            }
            n += 1
        }
    }

    private func readMetadata(into track: inout Track, fileURL: URL) {
        let asset = AVURLAsset(url: fileURL)
        let seconds = CMTimeGetSeconds(asset.duration)
        if seconds.isFinite, seconds > 0 { track.duration = seconds }
        for item in asset.commonMetadata {
            guard let key = item.commonKey else { continue }
            switch key {
            case .commonKeyTitle:
                if let v = item.stringValue, !v.isEmpty { track.title = v }
            case .commonKeyArtist:
                if let v = item.stringValue, !v.isEmpty { track.artist = v }
            case .commonKeyAlbumName:
                track.album = item.stringValue
            case .commonKeyArtwork:
                if let data = item.dataValue {
                    let name = "artwork-\(UUID().uuidString).jpg"
                    let dest = Self.documentsURL.appendingPathComponent(name)
                    if (try? data.write(to: dest)) != nil {
                        track.artworkFileName = name
                    }
                }
            default:
                break
            }
        }
    }
}
