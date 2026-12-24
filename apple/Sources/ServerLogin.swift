import Foundation

/// A login on a playlist server: address, user name and password. Reads the channel list from the server's
/// player_api.php, for servers that give no M3U address.
enum ServerLogin {
    static func load(_ source: Source, fetch: @escaping @Sendable (URL) async throws -> Data = { try await Fetch.data(from: $0) }) async throws -> ChannelList {
        let base = baseAddress(source.address)
        guard base.webAddress != nil else { throw Problem("The address must start with http:// or https://") }
        let api = "\(base)/player_api.php?username=\(encode(source.username))&password=\(encode(source.password))"
        @Sendable func read(_ action: String) async throws -> Any {
            guard let url = URL(string: api + action) else { throw Problem("The address is not valid.") }
            guard let json = try? JSONSerialization.jsonObject(with: try await fetch(url), options: .fragmentsAllowed) else { throw notAServer }
            return json
        }
        let format = try streamFormat(try await read(""))
        async let groupList = read("&action=get_live_categories")
        async let streamList = read("&action=get_live_streams")
        var groups: [String: String] = [:]
        for g in objects(try await groupList) { if let id = text(g["category_id"]) { groups[id] = text(g["category_name"]) } }

        var out = ChannelList()
        var ids = Numbering()
        let path = "\(base)/live/\(encode(source.username))/\(encode(source.password))"
        for s in objects(try await streamList) {
            guard let id = text(s["stream_id"]), out.channels.count < PlaylistParser.limit else { out.skipped += 1; continue }
            out.channels.append(Channel(
                id: ids.next("\(source.id)/id:\(id)"), name: text(s["name"]) ?? id, number: text(s["num"]),
                logo: text(s["stream_icon"]).flatMap { $0.webAddress == nil ? nil : $0 },
                group: text(s["category_id"]).flatMap { groups[$0] }, address: "\(path)/\(encode(id)).\(format)"))
        }
        guard !out.channels.isEmpty else { throw Problem("This login has no channels.") }
        return out
    }

    private static let notAServer = Problem("That address did not answer like a playlist server.")

    /// The server's address alone, also when a whole get.php or player_api.php link was typed.
    static func baseAddress(_ typed: String) -> String {
        var s = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if let q = s.firstIndex(of: "?") { s = String(s[..<q]) }
        for end in ["/get.php", "/player_api.php"] where s.hasSuffix(end) { s.removeLast(end.count) }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// Checks the login and picks the plain stream when the server offers it, else HLS.
    static func streamFormat(_ json: Any) throws -> String {
        guard let user = (json as? [String: Any])?["user_info"] as? [String: Any] else { throw notAServer }
        guard text(user["auth"]) == "1" else { throw Problem("The server refused the user name or password.") }
        if let status = text(user["status"]), status.lowercased() != "active" { throw Problem("The server says this login is \(status).") }
        let formats = user["allowed_output_formats"] as? [String] ?? []
        return formats.isEmpty || formats.contains("ts") || !formats.contains("m3u8") ? "ts" : "m3u8"
    }

    /// The objects of a list; some servers send an object of objects instead.
    private static func objects(_ json: Any) -> [[String: Any]] {
        if let a = json as? [Any] { return a.compactMap { $0 as? [String: Any] } }
        return (json as? [String: Any])?.values.compactMap { $0 as? [String: Any] } ?? []
    }

    /// A value as text whether the server sent a string or a number; nil when missing or empty.
    private static func text(_ value: Any?) -> String? {
        if let s = value as? String { return s.nonEmpty }
        if let n = value as? NSNumber { return n.stringValue }
        return nil
    }

    private static let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    private static func encode(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines).addingPercentEncoding(withAllowedCharacters: plain) ?? s }
}
