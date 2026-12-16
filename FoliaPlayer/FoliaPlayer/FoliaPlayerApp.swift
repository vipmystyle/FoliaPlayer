import SwiftUI

@main
struct FoliaPlayerApp: App {
    @StateObject private var player = PlayerManager()
    @StateObject private var library = LibraryStore.shared
    @StateObject private var importedStore = ImportedPlaylistStore()
    @ObservedObject private var settings = AppSettings.shared

    private var colorScheme: ColorScheme? {
        switch settings.appearance {
        case .dark: return .dark
        case .light: return .light
        case .system: return nil
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(player)
                .environmentObject(library)
                .environmentObject(importedStore)
                .preferredColorScheme(colorScheme)
                .onAppear {
                    player.rate = settings.playbackRate
                    AudioEnhancer.updateGains()
                    // 最近播放统一在真正开始播放时记录
                    // （点播 / 自动切歌 / 队列点跳 / 锁屏切歌都覆盖）
                    player.onTrackStarted = { track in
                        LibraryStore.shared.addRecent(track)
                    }
                }
        }
    }
}
