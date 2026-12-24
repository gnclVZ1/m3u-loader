import Foundation

/// What part of the channels a list shows.
enum Scope: Hashable { case all, favorites, recent, group(String) }

/// Every channel, sorted into its categories once, so lists of tens of thousands stay quick to browse.
final class ChannelIndex {
    struct Group: Identifiable, Hashable { let id: String; let name: String; let source: UUID; var count: Int }

    let channels: [Channel]
    let groups: [Group]
    private let folded: [String]
    private let members: [String: [Int]]
    private let position: [String: Int]

    init(_ lists: [(source: UUID, channels: [Channel])] = []) {
        channels = lists.flatMap { $0.channels }
        folded = channels.map { Self.fold($0.name) }
        position = Dictionary(channels.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        var order: [Group] = [], members: [String: [Int]] = [:], n = 0
        for (source, list) in lists {
            var here: [String: Int] = [:]
            for ch in list {
                let name = ch.group ?? "Other"
                let id = "\(source)/\(name)"
                if let at = here[name] { order[at].count += 1 } else { here[name] = order.count; order.append(Group(id: id, name: name, source: source, count: 1)) }
                members[id, default: []].append(n)
                n += 1
            }
        }
        groups = order
        self.members = members
    }

    func channel(_ id: String) -> Channel? { position[id].map { channels[$0] } }

    /// The channels of a scope whose name or number matches every word typed.
    func channels(in scope: Scope, favorites: [String] = [], recents: [String] = [], matching text: String = "") -> [Channel] {
        let words = Self.fold(text).split(separator: " ").map(String.init)
        let places: [Int]
        switch scope {
        case .all: if words.isEmpty { return channels } else { places = Array(channels.indices) }
        case .favorites: places = favorites.compactMap { position[$0] }
        case .recent: places = recents.compactMap { position[$0] }
        case .group(let id): places = members[id] ?? []
        }
        if words.isEmpty { return places.map { channels[$0] } }
        return places.filter { i in words.allSatisfy { folded[i].contains($0) } || channels[i].number == words.joined() }.map { channels[$0] }
    }

    /// Lower case, without accents and with fancy letters made plain, so "raw" finds "ᴿᴬᵂ" and "sao" finds "São".
    static func fold(_ s: String) -> String {
        if s.utf8.allSatisfy({ $0 < 128 }) { return s.lowercased() }
        return s.precomposedStringWithCompatibilityMapping.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
    }
}
