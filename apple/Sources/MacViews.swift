#if os(macOS)
import SwiftUI

struct MacRoot: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @StateObject private var browser = Browser()
    @State private var scope: Scope? = .all
    @State private var selection: Channel.ID?
    @State private var search = ""
    @State private var editing: Source?
    @State private var showsSources = false
    /// Only the picture, filling the screen.
    @State private var isFull = false
    @State private var choosing: Task<Void, Never>?

    var body: some View {
        NavigationSplitView {
            Sidebar(scope: $scope).navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 340)
                .toolbar { ToolbarItem { Button { showsSources = true } label: { Label("Sources", systemImage: "tray.full") }.help("Add, change or refresh your sources") } }
        } content: {
            list.navigationSplitViewColumnWidth(min: 270, ideal: 340, max: 560)
                .navigationTitle(title).navigationSubtitle(library.sources.isEmpty ? "" : "\(browser.channels.count.formatted()) channel\(browser.channels.count == 1 ? "" : "s")")
        } detail: {
            Stage(isFull: false, toggleFull: toggleFull).ignoresSafeArea()
        }
        .accessibilityHidden(isFull)
        // Over the columns, not instead of them: the lists stay where they were.
        .overlay { if isFull { Stage(isFull: true, toggleFull: toggleFull).ignoresSafeArea() } }
        .toolbar(isFull ? .hidden : .automatic, for: .windowToolbar)
        .toolbarBackground(Theme.background, for: .windowToolbar).toolbarBackground(.visible, for: .windowToolbar)
        .background(Backdrop())
        .sheet(isPresented: $showsSources) { SourcesSheet().with(library, player) }
        .sheet(item: $editing) { SourceEditor(source: $0, isNew: true).frame(width: 460, height: 430).with(library, player) }
        .alert("M3U Loader", isPresented: .constant(library.problem != nil)) {
            if !library.ready { Button("Try again") { Task { await library.open() } } }
            Button("OK", role: .cancel) { library.problem = nil }
        } message: { Text(library.problem ?? "") }
        .onAppear { refilter() }
        .onChange(of: scope) { _ in search = ""; refilter() }
        .onChange(of: search) { _ in refilter(wait: true) }
        .onReceive(library.$index.dropFirst()) { _ in Task { refilter() } }
        .onChange(of: library.favorites) { _ in if scope == .favorites { refilter() } }
        .onChange(of: selection) { choose($0) }
        .onChange(of: player.channel?.id) { if $0 != selection { selection = $0 } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { _ in isFull = false }
        .background(Keys(player: player, isFull: isFull, toggleFull: toggleFull))
    }

    @ViewBuilder private var list: some View {
        if library.ready, library.sources.isEmpty {
            Welcome { editing = Source(kind: $0) }
        } else {
            List(browser.channels, selection: $selection) { c in
                ChannelRow(channel: c, isFavorite: library.isFavorite(c), isPlaying: player.channel?.id == c.id, isSelected: selection == c.id)
                    .contextMenu { Button(library.isFavorite(c) ? "Remove from Favorites" : "Add to Favorites") { library.toggleFavorite(c) } }
            }
            .id(browser.list)
            .scrollContentBackground(.hidden)
            .overlay { if browser.channels.isEmpty { Text(emptyText).foregroundStyle(Theme.dim).multilineTextAlignment(.center).padding(30) } }
            .searchable(text: $search, placement: .toolbar, prompt: "Search channels")
        }
    }

    private var title: String {
        switch scope ?? .all {
        case .all: return library.sources.isEmpty ? "M3U Loader" : "All channels"
        case .favorites: return "Favorites"
        case .recent: return "Recently watched"
        case .group(let id): return library.index.groups.first { $0.id == id }?.name ?? "Channels"
        }
    }

    private var emptyText: String {
        if !library.ready || library.index.channels.isEmpty && library.status.values.contains(where: \.loading) { return "Reading your channels…" }
        if !search.isEmpty { return "No channel matches “\(search)”." }
        return scope == .favorites ? "No favorites yet. Right-click a channel to add it." : scope == .recent ? "Channels you watch show up here." : "No channels here. Check your sources."
    }

    private func refilter(wait: Bool = false) { browser.show(scope ?? .all, of: library, matching: search, wait: wait) }

    /// Plays the channel the selection rests on: going past ten with the arrow keys must not open ten.
    private func choose(_ id: Channel.ID?) {
        choosing?.cancel()
        guard let id, id != player.channel?.id, let c = library.index.channel(id) else { return }
        choosing = Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            if !Task.isCancelled { player.play(c, among: browser.channels) }
        }
    }

    private func toggleFull() {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        if !isFull { player.picture.stop() }
        // Not when the window already fills the screen and only the picture is still missing.
        let turns = window.styleMask.contains(.fullScreen) == isFull
        isFull.toggle()
        if turns { window.toggleFullScreen(nil) }
    }
}

private struct Sidebar: View {
    @EnvironmentObject private var library: Library
    @Binding var scope: Scope?

    var body: some View {
        List(selection: $scope) {
            Section {
                item("All channels", "list.bullet", .all, library.index.channels.count)
                item("Favorites", "star", .favorites, library.favorites.count)
                item("Recently watched", "clock", .recent)
            }
            if !library.pinned.isEmpty { Section("Pinned") { ForEach(library.pinned) { row($0) } } }
            ForEach(library.sources) { source in
                Section(source.name) { ForEach(library.index.groups.filter { $0.source == source.id && !library.pins.contains($0.id) }) { row($0) } }
            }
        }
        .scrollContentBackground(.hidden).background(Theme.surface.ignoresSafeArea())
        .safeAreaInset(edge: .bottom) {
            if library.status.values.contains(where: \.loading) {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Reading your sources…").font(.caption).foregroundStyle(Theme.dim) }.padding(10)
            }
        }
    }

    private func item(_ name: String, _ image: String, _ to: Scope, _ count: Int = 0) -> some View {
        Label { Text(name).foregroundStyle(scope == to ? .white : Theme.text) } icon: { Image(systemName: image).foregroundStyle(scope == to ? .white : Theme.accent) }
            .badge(count).tag(to) // in this order, or the row cannot be chosen
    }

    private func row(_ g: ChannelIndex.Group) -> some View {
        Text(g.name).foregroundStyle(scope == .group(g.id) ? .white : Theme.text).lineLimit(2).badge(g.count).tag(Scope.group(g.id)).help(g.name)
            .contextMenu { Button(library.pins.contains(g.id) ? "Unpin" : "Pin to the top") { library.togglePin(g) } }
    }
}

private struct SourcesSheet: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @Environment(\.dismiss) private var dismiss
    @State private var editing: Source?
    @State private var picksFile = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Sources").font(.title2.bold()).foregroundStyle(Theme.text)
                Spacer()
                Button("Refresh all") { library.refreshAll() }.disabled(library.sources.isEmpty)
                Menu("Add") {
                    Button("Playlist address…") { editing = Source(kind: .playlist) }
                    Button("Server login…") { editing = Source(kind: .server) }
                    Button("Playlist file…") { picksFile = true }
                }
                .fixedSize()
            }
            if library.sources.isEmpty { Text("No sources yet.").foregroundStyle(Theme.dim) }
            ScrollView { VStack(alignment: .leading, spacing: 6) { SourceList { editing = $0 } } }
            Text(About.text).font(.caption).foregroundStyle(Theme.dim)
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(24).frame(width: 520, height: 460).background(Theme.surface)
        .sheet(item: $editing) { s in SourceEditor(source: s, isNew: !library.sources.contains { $0.id == s.id }).frame(width: 460, height: 430).with(library, player) }
        .playlistFile(isPresented: $picksFile, library)
    }
}

/// Keys without a modifier, for when nobody is typing: space, F, M, P, Esc, and Page Up and Down to change channel.
private struct Keys: NSViewRepresentable {
    let player: Player
    let isFull: Bool
    let toggleFull: () -> Void

    final class Watcher: NSView {
        var act: (NSEvent) -> Bool = { _ in false }
        private var monitor: Any?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard let self, e.window === self.window, !(e.window?.firstResponder is NSText), e.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return e }
                return self.act(e) ? nil : e
            }
        }
    }

    func makeNSView(context: Context) -> Watcher { Watcher() }
    func updateNSView(_ view: Watcher, context: Context) {
        view.act = { e in
            guard player.channel != nil else { return false }
            switch e.keyCode {
            case 116: player.move(-1)
            case 121: player.move(1)
            case 53 where isFull: toggleFull() // Esc
            default:
                switch e.charactersIgnoringModifiers?.lowercased() {
                case " ": player.togglePause()
                case "f": toggleFull()
                case "m": player.isMuted.toggle()
                case "p": player.picture.toggle()
                default: return false
                }
            }
            return true
        }
    }
}
#endif
