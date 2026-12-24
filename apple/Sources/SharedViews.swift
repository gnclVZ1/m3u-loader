import SwiftUI
import UniformTypeIdentifiers

/// One channel in a list.
struct ChannelRow: View {
    let channel: Channel
    let isFavorite: Bool
    var isPlaying = false
    /// Mac: on the highlight, where only white is sure to be readable.
    var isSelected = false

    var body: some View {
        HStack(spacing: 10) {
            if let n = channel.number { Text(n).font(.system(.caption, design: .monospaced)).foregroundStyle(isSelected ? .white.opacity(0.8) : Theme.accent.opacity(0.7)).frame(minWidth: 30, alignment: .trailing) }
            Logo(channel: channel)
            Text(channel.name).fontWeight(isPlaying ? .bold : .medium).foregroundStyle(isSelected ? .white : isPlaying ? Theme.accent : Theme.text).lineLimit(2)
            Spacer(minLength: 4)
            if isPlaying { Image(systemName: "play.fill").font(.caption).foregroundStyle(isSelected ? .white : Theme.accent).accessibilityLabel("Playing") }
            if isFavorite { Image(systemName: "star.fill").font(.caption).foregroundStyle(isSelected ? .white : Theme.live).accessibilityLabel("Favorite") }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }
}

/// The picture, with what is happening to it and the buttons over it.
struct Stage: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library
    let isFull: Bool
    let toggleFull: () -> Void
    @State private var showsControls = true
    @State private var hiding: Task<Void, Never>?

    private var needsControls: Bool { if case .playing = player.phase { return showsControls } else { return true } }

    var body: some View {
        ZStack {
            Color.black
            VideoView(surface: player.surface)
            message
            if player.channel != nil {
                VStack { Spacer(); controls }.opacity(needsControls ? 1 : 0).allowsHitTesting(needsControls)
            }
        }
        .animation(.easeOut(duration: 0.2), value: needsControls)
        .contentShape(Rectangle())
        #if os(macOS)
        .onContinuousHover { if case .active = $0 { wake() } else { sleep(after: 0.6) } }
        .onTapGesture(count: 2, perform: toggleFull)
        #else
        .onTapGesture { if showsControls { sleep(after: 0) } else { wake() } }
        #endif
        .onChange(of: player.channel?.id) { _ in wake() }
        .onAppear { wake() }
    }

    private func wake() {
        showsControls = true
        sleep(after: 3.5)
    }

    private func sleep(after seconds: Double) {
        hiding?.cancel()
        hiding = Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
            guard !Task.isCancelled else { return }
            showsControls = false
            #if os(macOS)
            if isFull { NSCursor.setHiddenUntilMouseMoves(true) }
            #endif
        }
    }

    @ViewBuilder private var message: some View {
        switch player.phase {
        case .opening, .waiting: ProgressView().controlSize(.large).tint(Theme.accent)
        case .failed(let text):
            VStack(spacing: 14) {
                Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(Theme.live)
                Text(text).multilineTextAlignment(.center).foregroundStyle(Theme.text)
                Button("Try again") { player.open() }.buttonStyle(.borderedProminent).foregroundStyle(.black)
            }
            .frame(maxWidth: 380).padding(24)
        case .idle where player.channel == nil: Text("Pick a channel").font(.title3).foregroundStyle(Theme.dim)
        default:
            #if os(macOS)
            if player.inPicture { Label("Playing in the small window", systemImage: "pip").font(.title3).foregroundStyle(Theme.dim) }
            #else
            EmptyView()
            #endif
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let c = player.channel {
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.name).font(.title3.bold()).foregroundStyle(.white).lineLimit(2)
                    if !player.details.isEmpty { Text(player.details).font(.caption).foregroundStyle(.white.opacity(0.7)) }
                }
            }
            HStack(spacing: 18) {
                button("Previous channel", "backward.end.fill") { player.move(-1) }
                button(player.phase == .paused ? "Play" : "Pause", player.phase == .paused ? "play.fill" : "pause.fill") { player.togglePause() }.font(.title2)
                button("Next channel", "forward.end.fill") { player.move(1) }
                Spacer()
                #if os(macOS)
                button(player.isMuted ? "Sound on" : "Mute", player.isMuted || player.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill") { player.isMuted.toggle() }
                Slider(value: $player.volume, in: 0...1).frame(width: 90).controlSize(.small).accessibilityLabel("Volume")
                #endif
                if player.sounds.count > 1 {
                    Menu {
                        ForEach(player.sounds) { t in
                            Button { player.choose(sound: t.id) } label: {
                                let name = (t.language.flatMap { Locale.current.localizedString(forLanguageCode: $0) } ?? "Sound \(t.id)") + " · " + t.codec.rawValue
                                if t.id == player.sound { Label(name, systemImage: "checkmark") } else { Text(name) }
                            }
                        }
                    } label: { Image(systemName: "waveform") }
                    .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Sound track")
                }
                if let c = player.channel { button(library.isFavorite(c) ? "Remove from Favorites" : "Add to Favorites", library.isFavorite(c) ? "star.fill" : "star") { library.toggleFavorite(c) } }
                if PictureInPicture.isSupported { button("Picture in picture", player.inPicture ? "pip.exit" : "pip.enter") { player.picture.toggle() } }
                button(isFull ? "Leave full screen" : "Full screen", isFull ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", toggleFull)
            }
            .foregroundStyle(.white)
        }
        .padding(.horizontal, 18).padding(.top, 40).padding(.bottom, 14)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom))
    }

    private func button(_ name: String, _ image: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: image).frame(minWidth: 26, minHeight: 26).contentShape(Rectangle()) }.buttonStyle(.plain).help(name).accessibilityLabel(name)
    }
}

/// Shown until there is a source.
struct Welcome: View {
    @EnvironmentObject private var library: Library
    let add: (Source.Kind) -> Void
    @State private var picksFile = false

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "play.square.stack").font(.system(size: 52)).foregroundStyle(Theme.accent)
            Text("Add a playlist to start").font(.title2.bold()).foregroundStyle(Theme.text)
            Text("M3U Loader plays the playlists you add. It comes with no channels of its own.").foregroundStyle(Theme.dim).multilineTextAlignment(.center)
            VStack(spacing: 10) {
                Button { add(.playlist) } label: { Label("Playlist address", systemImage: "link").frame(maxWidth: 220) }.buttonStyle(.borderedProminent).foregroundStyle(.black)
                Button { add(.server) } label: { Label("Server login", systemImage: "person.badge.key").frame(maxWidth: 220) }.buttonStyle(.bordered)
                Button { picksFile = true } label: { Label("Playlist file", systemImage: "doc").frame(maxWidth: 220) }.buttonStyle(.bordered)
            }
            .controlSize(.large)
        }
        .padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
        .playlistFile(isPresented: $picksFile, library)
    }
}

extension View {
    /// Hands the app's state on. A screen opened over another does not always get it by itself.
    func with(_ library: Library, _ player: Player) -> some View { environmentObject(library).environmentObject(player) }

    func playlistFile(isPresented: Binding<Bool>, _ library: Library) -> some View {
        fileImporter(isPresented: isPresented, allowedContentTypes: [.m3uPlaylist] + ["m3u", "m3u8"].compactMap { UTType(filenameExtension: $0) }) { result in
            if case .success(let url) = result { Task { await library.add(file: url) } }
        }
    }
}

/// Every source with its last result.
struct SourceList: View {
    @EnvironmentObject private var library: Library
    let edit: (Source) -> Void

    var body: some View {
        ForEach(library.sources) { source in
            let st = library.status[source.id] ?? Library.Status()
            HStack(spacing: 12) {
                Image(systemName: source.kind == .server ? "person.badge.key" : source.kind == .file ? "doc" : "link").foregroundStyle(Theme.accent).frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(source.name).fontWeight(.semibold).foregroundStyle(Theme.text)
                    Text(line(st)).font(.caption).foregroundStyle(st.error == nil ? Theme.dim : Theme.live).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if st.loading { ProgressView().controlSize(.small) }
                Menu {
                    if source.kind != .file { Button("Refresh") { library.refresh(source) }; Button("Edit…") { edit(source) } }
                    Button("Remove", role: .destructive) { library.remove(source) }
                } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Options for \(source.name)")
            }
            .padding(.vertical, 4)
        }
    }

    private func line(_ s: Library.Status) -> String {
        if s.loading { return "Reading…" }
        if let e = s.error { return e }
        guard let read = s.read else { return "Not read yet" }
        return "\(s.count.formatted()) channel\(s.count == 1 ? "" : "s")" + (s.skipped > 0 ? " · \(s.skipped.formatted()) skipped" : "") + " · read \(read.formatted(.relative(presentation: .named)))"
    }
}

/// Adds or changes a source. It is read once before it is kept, so a typing mistake shows up at once.
struct SourceEditor: View {
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @State var source: Source
    let isNew: Bool
    @State private var showsPassword = false
    @State private var error: String?
    @State private var reading: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(isNew ? "Add a source" : "Edit \(source.name)").font(.title2.bold()).foregroundStyle(Theme.text)
            if isNew {
                Picker("Kind", selection: $source.kind) {
                    Text("Playlist address").tag(Source.Kind.playlist)
                    Text("Server login").tag(Source.Kind.server)
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            field(source.kind == .server ? "Server address" : "Playlist address", source.kind == .server ? "http://example.com:8080" : "http://example.com/playlist.m3u", $source.address, isAddress: true)
            if source.kind == .server {
                field("User name", "", $source.username)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Password").font(.caption).foregroundStyle(Theme.dim)
                    HStack {
                        Group { if showsPassword { TextField("", text: $source.password) } else { SecureField("", text: $source.password) } }.plainTyping()
                        Button { showsPassword.toggle() } label: { Image(systemName: showsPassword ? "eye.slash" : "eye") }.buttonStyle(.plain).foregroundStyle(Theme.dim).accessibilityLabel(showsPassword ? "Hide password" : "Show password")
                    }
                }
            }
            field("Name", source.kind == .server ? "My server" : "My playlist", $source.name)
            Text("Kept encrypted on this device. Only add playlists and servers you are allowed to use.").font(.caption).foregroundStyle(Theme.dim)
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.live).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("Cancel", role: .cancel) { reading?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if reading != nil { ProgressView().controlSize(.small) }
                if error != nil, source.address.webAddress != nil { Button("Keep it anyway") { keep(nil) } }
                Button(isNew ? "Add" : "Save", action: check).buttonStyle(.borderedProminent).foregroundStyle(.black).keyboardShortcut(.defaultAction).disabled(reading != nil)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(24)
        .frame(maxWidth: 480, maxHeight: .infinity, alignment: .top)
        .frame(maxWidth: .infinity)
        .background(Theme.surface.ignoresSafeArea())
        .onChange(of: source) { [old = source] new in error = nil; if new.address != old.address { split(new.address) } }
    }

    private func field(_ name: String, _ example: String, _ text: Binding<String>, isAddress: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.caption).foregroundStyle(Theme.dim)
            TextField(example, text: text).plainTyping(address: isAddress)
        }
    }

    /// A whole link with the login in it, pasted as a server's address, fills in the other fields.
    private func split(_ typed: String) {
        guard source.kind == .server, let items = URLComponents(string: typed.trimmingCharacters(in: .whitespacesAndNewlines))?.queryItems,
              let user = items.first(where: { $0.name == "username" })?.value, let word = items.first(where: { $0.name == "password" })?.value else { return }
        source.username = user; source.password = word; source.address = ServerLogin.baseAddress(typed)
    }

    private func check() {
        guard source.address.webAddress != nil else { error = "Enter an address that starts with http:// or https://"; return }
        if source.kind == .server, source.username.nonEmpty == nil || source.password.nonEmpty == nil { error = "Enter the user name and password."; return }
        error = nil
        reading = Task {
            do { let list = try await Library.read(source); if !Task.isCancelled { keep(list) } } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            reading = nil
        }
    }

    private func keep(_ list: ChannelList?) {
        source.address = source.kind == .server ? ServerLogin.baseAddress(source.address) : source.address.trimmingCharacters(in: .whitespacesAndNewlines)
        source.name = source.name.nonEmpty ?? (source.kind == .server ? "My server" : "My playlist")
        library.save(source, list: list)
        dismiss()
    }
}

private extension View {
    /// Typing without corrections or capitals, for addresses and logins.
    @ViewBuilder func plainTyping(address: Bool = false) -> some View {
        #if os(iOS)
        autocorrectionDisabled().textInputAutocapitalization(.never).keyboardType(address ? .URL : .default)
        #else
        autocorrectionDisabled()
        #endif
    }
}

/// The channels of a scope that match a search, worked out away from the screen.
@MainActor
final class Browser: ObservableObject {
    @Published private(set) var channels: [Channel] = []
    /// A new number for every group and search. The Mac makes a new list for each, which starts at the top;
    /// one list for all of them would stay scrolled to where the last group was.
    private(set) var list = 0
    private var shown: (scope: Scope, text: String)?
    private var task: Task<Void, Never>?

    func show(_ scope: Scope, of library: Library, matching text: String, wait: Bool = false) {
        let index = library.index, favorites = library.favorites, recents = library.recents
        task?.cancel()
        task = Task {
            if wait { try? await Task.sleep(nanoseconds: 120_000_000) }
            guard !Task.isCancelled else { return }
            let found = await Task.detached(priority: .userInitiated) { index.channels(in: scope, favorites: favorites, recents: recents, matching: text) }.value
            if Task.isCancelled { return }
            let isNew = shown.map { $0.scope != scope || $0.text != text } ?? true
            if isNew { list += 1; shown = (scope, text) }
            if isNew || found != channels { channels = found }
        }
    }
}

enum About {
    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    static let text = "M3U Loader \(version) is free, open-source software under the MIT licence. It has no ads, no accounts and no tracking, and it brings no channels of its own: it plays the sources you add. Only use playlists you are allowed to use."
}
