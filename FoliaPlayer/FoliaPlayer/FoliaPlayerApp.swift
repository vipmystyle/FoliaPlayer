import SwiftUI

@main
struct FoliaPlayerApp: App {
    @StateObject private var player = PlayerManager()
    @StateObject private var library = LibraryStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(player)
                .environmentObject(library)
                .preferredColorScheme(.dark)
        }
    }
}
