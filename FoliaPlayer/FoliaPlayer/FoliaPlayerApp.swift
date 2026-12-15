import SwiftUI

@main
struct FoliaPlayerApp: App {
    @StateObject private var player = PlayerManager()
    @StateObject private var library = LibraryStore()
    @StateObject private var importedStore = ImportedPlaylistStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(player)
                .environmentObject(library)
                .environmentObject(importedStore)
                .preferredColorScheme(.dark)
        }
    }
}
