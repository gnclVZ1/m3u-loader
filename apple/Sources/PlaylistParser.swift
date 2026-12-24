import Foundation

/// Reads M3U and M3U8 playlists: the extended form with #EXTINF attributes, and plain lists of addresses.
/// Only http and https streams are kept; anything else is counted, so the app can say how many it left out.
enum PlaylistParser {
    static let limit = 100_000

    static func parse(_ data: Data, source: UUID) throws -> ChannelList {
        var out = ChannelList()
        var ids = Numbering()
        var sawHeader = false
        var info: [String: String] = [:]
        var title: String?, group: String?, agent: String?, referrer: String?

        for bytes in data.split(whereSeparator: { $0 == 10 || $0 == 13 }) {
            let line = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: Self.blank)
            if line.isEmpty { continue }
            if line.hasPrefix("#") {
                if line.hasPrefix("#EXTM3U") {
                    sawHeader = true
                } else if line.hasPrefix("#EXTINF:") {
                    let body = Array(line.utf8.dropFirst(8))
                    let comma = titleComma(body)
                    info = attributes(body[..<(comma ?? body.count)])
                    title = comma.flatMap { String(decoding: body[($0 + 1)...], as: UTF8.self).nonEmpty }
                } else if line.hasPrefix("#EXTGRP:") {
                    group = String(line.dropFirst(8)).nonEmpty
                } else if line.hasPrefix("#EXTVLCOPT:http-user-agent=") {
                    agent = String(line.dropFirst(27)).nonEmpty
                } else if line.hasPrefix("#EXTVLCOPT:http-referrer=") {
                    referrer = String(line.dropFirst(25)).nonEmpty
                }
                continue
            }
            if line.webAddress != nil, out.channels.count < limit {
                let name = title ?? info["tvg-name"]?.nonEmpty ?? nameFromAddress(line)
                let key = info["tvg-id"]?.nonEmpty ?? ChannelIndex.fold(name)
                out.channels.append(Channel(
                    id: ids.next("\(source)/\(key.lowercased())"), name: name,
                    number: (info["tvg-chno"] ?? info["channel-number"] ?? info["tvg-num"])?.nonEmpty,
                    logo: info["tvg-logo"].flatMap { $0.webAddress == nil ? nil : $0.nonEmpty },
                    group: info["group-title"]?.nonEmpty ?? group, address: line,
                    userAgent: agent ?? info["http-user-agent"]?.nonEmpty, referrer: referrer ?? info["http-referrer"]?.nonEmpty))
            } else {
                out.skipped += 1
            }
            info = [:]; title = nil; group = nil; agent = nil; referrer = nil
        }
        guard sawHeader || !out.channels.isEmpty else { throw Problem("That is not an M3U playlist.") }
        guard !out.channels.isEmpty else { throw Problem("The playlist has no channels this app can open.") }
        return out
    }

    private static let blank = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))

    /// The comma that starts the title: the first one outside a quoted value.
    static func titleComma(_ s: [UInt8]) -> Int? {
        var quoted = false
        for (i, c) in s.enumerated() {
            if c == UInt8(ascii: "\"") { quoted.toggle() } else if c == UInt8(ascii: ","), !quoted { return i }
        }
        return nil
    }

    /// The key="value" pairs. Keys are in lower case, and the first of two equal ones wins.
    static func attributes(_ s: ArraySlice<UInt8>) -> [String: String] {
        func isWord(_ c: UInt8) -> Bool { (48...57).contains(c) || (65...90).contains(c) || (97...122).contains(c) || c == 45 || c == 95 }
        var out: [String: String] = [:]
        var i = s.startIndex
        while i < s.endIndex {
            guard isWord(s[i]) else { i += 1; continue }
            let start = i
            while i < s.endIndex, isWord(s[i]) { i += 1 }
            guard i + 1 < s.endIndex, s[i] == UInt8(ascii: "="), s[i + 1] == UInt8(ascii: "\"") else { continue }
            let key = String(decoding: s[start..<i], as: UTF8.self).lowercased()
            guard let end = s[(i + 2)...].firstIndex(of: UInt8(ascii: "\"")) else { break }
            if out[key] == nil { out[key] = String(decoding: s[(i + 2)..<end], as: UTF8.self) }
            i = end + 1
        }
        return out
    }

    private static func nameFromAddress(_ address: String) -> String {
        guard let u = address.webAddress else { return address }
        let last = u.lastPathComponent
        return last.isEmpty || last == "/" ? (u.host ?? "Channel") : last
    }
}

/// Tells channels with the same key apart, by their order.
struct Numbering {
    private var seen: [String: Int] = [:]
    mutating func next(_ key: String) -> String {
        let n = (seen[key] ?? 0) + 1
        seen[key] = n
        return n == 1 ? key : "\(key)#\(n)"
    }
}
