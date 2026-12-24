import Foundation

/// The person's sources, channels, favourites and recents: what the screens show, kept on this device only.
@MainActor
final class Library: ObservableObject {
    struct Status: Equatable { var loading = false; var count = 0; var skipped = 0; var read: Date?; var error: String? }
    private struct Saved: Codable { var sources: [Source] = []; var favorites: [String] = []; var recents: [String] = []; var pins: [String] = [] }

    @Published private(set) var sources: [Source] = []
    @Published private(set) var status: [UUID: Status] = [:]
    @Published private(set) var index = ChannelIndex()
    @Published private(set) var favorites: [String] = []
    @Published private(set) var recents: [String] = []
    /// Categories kept at the top.
    @Published private(set) var pins: [String] = []
    /// The saved files have been read, so an empty library really is empty.
    @Published private(set) var ready = false
    @Published var problem: String?

    private var lists: [UUID: ChannelList] = [:]
    /// The saved files could not be opened: saving now would lose them.
    private var locked = false
    private let writing = DispatchQueue(label: "app.m3uloader.library", qos: .utility)
    /// Read again when older than this.
    private static let fresh: TimeInterval = 12 * 3600

    func open() async {
        locked = false; problem = nil
        do {
            let saved = try await Task.detached { try Vault.read(Saved.self, from: "library") }.value ?? Saved()
            sources = saved.sources; favorites = saved.favorites; recents = saved.recents; pins = saved.pins
        } catch is Vault.Locked {
            locked = true
            problem = "Your saved sources can't be opened right now. Unlock the device, then try again."
            return
        } catch {
            Vault.setAside("library")
            problem = "Your saved sources could not be opened, so please add them again."
        }
        // Only a copy of what the sources hold: without it they are read again.
        lists = await Task.detached { (try? Vault.read([UUID: ChannelList].self, from: "channels")) ?? [:] }.value
        for s in sources { if let l = lists[s.id] { status[s.id] = Status(count: l.channels.count, skipped: l.skipped, read: l.read) } }
        await reindex()
        ready = true
        for s in sources where s.kind != .file && -(lists[s.id]?.read.timeIntervalSinceNow ?? -.infinity) > Self.fresh { refresh(s) }
    }

    // MARK: Sources

    /// Reads a source once without keeping it, to see whether it works.
    nonisolated static func read(_ source: Source) async throws -> ChannelList {
        switch source.kind {
        case .server: return try await ServerLogin.load(source)
        case .playlist, .file:
            guard let url = source.address.webAddress else { throw Problem("The address must start with http:// or https://") }
            let data = try await Fetch.data(from: url)
            return try await Task.detached { try PlaylistParser.parse(data, source: source.id) }.value
        }
    }

    func save(_ source: Source, list: ChannelList? = nil) {
        if let i = sources.firstIndex(where: { $0.id == source.id }) { sources[i] = source } else { sources.append(source) }
        store()
        if let list { Task { await take(list, for: source.id) } } else { refresh(source) }
    }

    func remove(_ source: Source) {
        sources.removeAll { $0.id == source.id }
        lists[source.id] = nil; status[source.id] = nil
        store(); storeLists()
        Task { await reindex() }
    }

    func refreshAll() { sources.filter { $0.kind != .file }.forEach(refresh) }

    func refresh(_ source: Source) {
        guard source.kind != .file, status[source.id]?.loading != true else { return }
        status[source.id, default: Status()].loading = true
        Task {
            do {
                let list = try await Self.read(source)
                // Changed or removed meanwhile: this answer is for something else.
                guard sources.contains(source) else { status[source.id]?.loading = false; sources.first { $0.id == source.id }.map(refresh); return }
                await take(list, for: source.id)
            } catch {
                // The channels read last time stay, so a server that is down for a moment empties nothing.
                status[source.id]?.loading = false
                status[source.id]?.error = error.localizedDescription
            }
        }
    }

    /// Adds a playlist file by copying what is in it.
    func add(file url: URL) async {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let source = Source(kind: .file, name: url.deletingPathExtension().lastPathComponent)
        do {
            let list = try await Task.detached { try PlaylistParser.parse(Data(contentsOf: url), source: source.id) }.value
            save(source, list: list)
        } catch let p as Problem { problem = p.message } catch { problem = "That file could not be read." }
    }

    private func take(_ list: ChannelList, for id: UUID) async {
        lists[id] = list
        status[id] = Status(count: list.channels.count, skipped: list.skipped, read: list.read)
        storeLists()
        await reindex()
    }

    private func reindex() async {
        let input = sources.map { (source: $0.id, channels: lists[$0.id]?.channels ?? []) }
        index = await Task.detached(priority: .userInitiated) { ChannelIndex(input) }.value
    }

    // MARK: Favourites, recents, pins

    func isFavorite(_ channel: Channel) -> Bool { favorites.contains(channel.id) }
    func toggleFavorite(_ channel: Channel) { favorites.toggle(channel.id); store() }
    func moveFavorites(_ from: IndexSet, to: Int) {
        // The list on screen has only favourites whose source is still here; move among those.
        var shown = favorites.filter { index.channel($0) != nil }
        let rest = favorites.filter { index.channel($0) == nil }
        shown.move(fromOffsets: from, toOffset: to)
        favorites = shown + rest
        store()
    }

    func togglePin(_ group: ChannelIndex.Group) { pins.toggle(group.id); store() }
    var pinned: [ChannelIndex.Group] { pins.compactMap { id in index.groups.first { $0.id == id } } }

    func watched(_ channel: Channel) {
        recents.removeAll { $0 == channel.id }
        recents.insert(channel.id, at: 0)
        if recents.count > 30 { recents.removeLast(recents.count - 30) }
        store()
    }

    // MARK: Keeping it

    private func store() { write(Saved(sources: sources, favorites: favorites, recents: recents, pins: pins), to: "library") }
    private func storeLists() { write(lists, to: "channels") }

    private func write<T: Encodable>(_ value: T, to name: String) {
        guard !locked else { return }
        writing.async {
            do { try Vault.write(value, to: name) } catch {
                Task { @MainActor in self.problem = "Your changes could not be saved: \(error is Vault.Locked ? "the device is locked." : error.localizedDescription)" }
            }
        }
    }
}

extension Array where Element == String {
    mutating func toggle(_ s: String) { if let i = firstIndex(of: s) { remove(at: i) } else { append(s) } }
}

extension Array {
    mutating func move(fromOffsets from: IndexSet, toOffset to: Int) {
        let moving = from.map { self[$0] }
        let at = to - from.filter { $0 < to }.count
        for i in from.reversed() { remove(at: i) }
        insert(contentsOf: moving, at: at)
    }
}
