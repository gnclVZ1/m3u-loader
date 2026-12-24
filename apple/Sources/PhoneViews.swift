#if os(iOS)
import SwiftUI

struct PhoneRoot: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @State private var editing: Source?

    var body: some View {
        TabView {
            tab("Channels", "list.bullet") { if library.ready, library.sources.isEmpty { Welcome { editing = Source(kind: $0) }.background(Backdrop()) } else { Categories() } }
            tab("Favorites", "star") { ChannelScreen(title: "Favorites", scope: .favorites) }
            tab("Sources", "tray.full") { SourcesScreen(editing: $editing) }
        }
        .sheet(item: $editing) { s in SourceEditor(source: s, isNew: !library.sources.contains { $0.id == s.id }).with(library, player) }
        .fullScreenCover(isPresented: $player.isExpanded) { BigPlayer().with(library, player) }
        .alert("M3U Loader", isPresented: .constant(library.problem != nil)) {
            if !library.ready { Button("Try again") { Task { await library.open() } } }
            Button("OK", role: .cancel) { library.problem = nil }
        } message: { Text(library.problem ?? "") }
    }

    private func tab<C: View>(_ name: String, _ image: String, @ViewBuilder _ content: () -> C) -> some View {
        NavigationStack { content() }
            .safeAreaInset(edge: .bottom) { if player.channel != nil, !player.isExpanded { SmallPlayer() } }
            .tabItem { Label(name, systemImage: image) }
    }
}

private struct Categories: View {
    @EnvironmentObject private var library: Library
    @State private var search = ""

    private var typed: String { ChannelIndex.fold(search) }

    var body: some View {
        List {
            Section {
                link("All channels", "list.bullet", .all, library.index.channels.count)
                link("Recently watched", "clock", .recent, nil)
            }
            if !library.pinned.isEmpty { Section("Pinned") { ForEach(library.pinned) { row($0) } } }
            ForEach(library.sources) { source in
                Section(source.name) {
                    ForEach(library.index.groups.filter { $0.source == source.id && !library.pins.contains($0.id) && (typed.isEmpty || ChannelIndex.fold($0.name).contains(typed)) }) { row($0) }
                }
            }
        }
        .scrollContentBackground(.hidden).background(Backdrop())
        .searchable(text: $search, prompt: "Search categories")
        .navigationTitle("Channels")
        .refreshable { library.refreshAll() }
        .overlay { if library.index.channels.isEmpty { ProgressView("Reading your channels…").tint(Theme.accent).opacity(library.status.values.contains(where: \.loading) || !library.ready ? 1 : 0) } }
    }

    private func link(_ name: String, _ image: String, _ scope: Scope, _ count: Int?) -> some View {
        NavigationLink { ChannelScreen(title: name, scope: scope) } label: { Label(name, systemImage: image).badge(count ?? 0) }.listRowBackground(Theme.surface.opacity(0.8))
    }

    private func row(_ g: ChannelIndex.Group) -> some View {
        NavigationLink { ChannelScreen(title: g.name, scope: .group(g.id)) } label: { Text(g.name).badge(g.count) }
            .listRowBackground(Theme.surface.opacity(0.8))
            .swipeActions(edge: .leading) { Button(library.pins.contains(g.id) ? "Unpin" : "Pin") { library.togglePin(g) }.tint(Theme.live) }
    }
}

private struct ChannelScreen: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @StateObject private var browser = Browser()
    let title: String
    let scope: Scope
    @State private var search = ""

    var body: some View {
        List {
            ForEach(browser.channels) { c in
                Button { player.play(c, among: browser.channels); player.isExpanded = true } label: { ChannelRow(channel: c, isFavorite: scope != .favorites && library.isFavorite(c), isPlaying: player.channel?.id == c.id) }
                    .listRowBackground(Theme.surface.opacity(0.8))
                    .swipeActions(edge: .trailing) { Button(library.isFavorite(c) ? "Remove" : "Favorite") { library.toggleFavorite(c) }.tint(Theme.live) }
            }
            .onMove(perform: scope == .favorites && search.isEmpty ? { library.moveFavorites($0, to: $1) } : nil)
        }
        .scrollContentBackground(.hidden).background(Backdrop())
        .searchable(text: $search, prompt: "Search channels")
        .navigationTitle(title).navigationBarTitleDisplayMode(scope == .favorites ? .large : .inline)
        .toolbar { if scope == .favorites, !browser.channels.isEmpty { EditButton() } }
        .overlay { if browser.channels.isEmpty { Text(emptyText).foregroundStyle(Theme.dim).multilineTextAlignment(.center).padding(40) } }
        .onAppear { refilter() }
        .onChange(of: search) { _ in refilter(wait: true) }
        .onChange(of: library.favorites) { _ in if scope == .favorites { refilter() } }
        .onReceive(library.$index.dropFirst()) { _ in Task { refilter() } }
    }

    private var emptyText: String {
        if !search.isEmpty { return "No channel matches “\(search)”." }
        return scope == .favorites ? "No favorites yet. Swipe a channel to the left to add it." : scope == .recent ? "Channels you watch show up here." : "No channels here."
    }
    private func refilter(wait: Bool = false) { browser.show(scope, of: library, matching: search, wait: wait) }
}

private struct SourcesScreen: View {
    @EnvironmentObject private var library: Library
    @Binding var editing: Source?
    @State private var picksFile = false

    var body: some View {
        List {
            Section { SourceList { editing = $0 } } footer: { if library.sources.isEmpty { Text("No sources yet.") } }.listRowBackground(Theme.surface.opacity(0.8))
            Section("Add") {
                Button { editing = Source(kind: .playlist) } label: { Label("Playlist address", systemImage: "link") }
                Button { editing = Source(kind: .server) } label: { Label("Server login", systemImage: "person.badge.key") }
                Button { picksFile = true } label: { Label("Playlist file", systemImage: "doc") }
            }
            .listRowBackground(Theme.surface.opacity(0.8))
            Section { EmptyView() } footer: { Text(About.text) }
        }
        .scrollContentBackground(.hidden).background(Backdrop())
        .navigationTitle("Sources")
        .refreshable { library.refreshAll() }
        .playlistFile(isPresented: $picksFile, library)
    }
}

/// The channel that keeps playing small over the lists.
private struct SmallPlayer: View {
    @EnvironmentObject private var player: Player

    var body: some View {
        HStack(spacing: 12) {
            VideoView(surface: player.surface).frame(width: 96, height: 54).clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(player.channel?.name ?? "").font(.subheadline.bold()).foregroundStyle(Theme.text).lineLimit(2)
                if case .failed = player.phase { Text("Stopped").font(.caption).foregroundStyle(Theme.live) }
            }
            Spacer(minLength: 0)
            Button { player.togglePause() } label: { Image(systemName: player.phase == .paused ? "play.fill" : "pause.fill").frame(width: 36, height: 44) }.accessibilityLabel(player.phase == .paused ? "Play" : "Pause")
            Button { player.stop() } label: { Image(systemName: "xmark").frame(width: 36, height: 44) }.accessibilityLabel("Close")
        }
        .foregroundStyle(Theme.text)
        .padding(8)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.accent.opacity(0.4)))
        .padding(.horizontal, 10).padding(.bottom, 6)
        .contentShape(Rectangle())
        .onTapGesture { player.isExpanded = true }
    }
}

/// The player on its own screen: picture on top and the other channels under it; on its side, only the picture.
private struct BigPlayer: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player

    var body: some View {
        GeometryReader { g in
            let wide = g.size.width > g.size.height
            VStack(spacing: 0) {
                Stage(isFull: wide, toggleFull: { turn(wide: !wide) })
                    .aspectRatio(wide ? nil : 16 / 9, contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: wide ? .infinity : nil)
                    .overlay(alignment: .topLeading) {
                        Button { player.isExpanded = false } label: { Image(systemName: "chevron.down").font(.title3.bold()).padding(12).background(.black.opacity(0.4), in: Circle()) }
                            .foregroundStyle(.white).padding(wide ? 16 : 8).accessibilityLabel("Back to the lists")
                    }
                if !wide {
                    ScrollViewReader { reader in
                        List(player.siblings) { c in
                            Button { player.play(c, among: player.siblings) } label: { ChannelRow(channel: c, isFavorite: library.isFavorite(c), isPlaying: c.id == player.channel?.id) }.listRowBackground(Color.clear)
                        }
                        .listStyle(.plain).scrollContentBackground(.hidden)
                        .onAppear { reader.scrollTo(player.channel?.id, anchor: .center) }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background { if wide { Color.black.ignoresSafeArea() } }
            .ignoresSafeArea(edges: wide ? .all : [])
            .statusBarHidden(wide).persistentSystemOverlays(wide ? .hidden : .automatic)
        }
        .background(Backdrop())
        .gesture(DragGesture(minimumDistance: 40).onEnded { if $0.translation.height > 80, abs($0.translation.width) < 80 { player.isExpanded = false } })
    }

    private func turn(wide: Bool) {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        scene?.requestGeometryUpdate(.iOS(interfaceOrientations: wide ? .landscapeRight : .portrait))
    }
}
#endif
