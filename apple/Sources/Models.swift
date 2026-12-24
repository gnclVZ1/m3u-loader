import Foundation

/// Where channels come from: a playlist on the web, a playlist file, or a login on a playlist server.
struct Source: Identifiable, Codable, Equatable {
    enum Kind: String, Codable { case playlist, server, file }

    var id = UUID()
    var kind = Kind.playlist
    var name = ""
    var address = ""
    var username = ""
    var password = ""
}

struct Channel: Identifiable, Codable, Hashable {
    /// The same after every refresh: favourites and recents are kept by it.
    let id: String
    let name: String
    var number: String?
    var logo: String?
    var group: String?
    let address: String
    var userAgent: String?
    var referrer: String?
}

/// What reading a source gave.
struct ChannelList: Codable {
    var channels: [Channel] = []
    /// Entries this app cannot open, such as multicast addresses.
    var skipped = 0
    var read = Date()
}

/// A problem worded for the person using the app. It never holds an address: those carry passwords.
struct Problem: LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
