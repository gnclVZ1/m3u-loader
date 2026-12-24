import SwiftUI

@main
struct LoaderApp: App {
    @StateObject private var library = Library()
    @StateObject private var player = Player()

    var body: some Scene {
        #if os(macOS)
        Window("M3U Loader", id: "main") { root(MacRoot().frame(minWidth: 960, minHeight: 500)) }
            .defaultSize(width: 1280, height: 760)
            .commands {
                CommandMenu("Playback") {
                    Button("Next Channel") { player.move(1) }.keyboardShortcut(.downArrow)
                    Button("Previous Channel") { player.move(-1) }.keyboardShortcut(.upArrow)
                    Divider()
                    Button("Refresh Sources") { library.refreshAll() }.keyboardShortcut("r")
                }
            }
        #else
        WindowGroup { root(PhoneRoot()) }
        #endif
    }

    private func root<V: View>(_ view: V) -> some View {
        view
            .with(library, player)
            .preferredColorScheme(.dark).tint(Theme.accent)
            .onOpenURL { url in Task { await library.add(file: url) } }
            .task { player.onPlay = { library.watched($0) }; await library.open() }
    }
}
