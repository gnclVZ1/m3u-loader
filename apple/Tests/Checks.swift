import CoreMedia
import Foundation

// A small test runner, so that the checks run with Apple's Command Line Tools alone. See test.sh.
var failures = 0, count = 0
func check(_ name: String, _ ok: @autoclosure () throws -> Bool) {
    count += 1
    do { if try !ok() { failures += 1; print("FAILED: \(name)") } } catch { failures += 1; print("FAILED: \(name): \(error)") }
}
func message(_ f: () throws -> Any) -> String { do { _ = try f(); return "" } catch { return (error as? Problem)?.message ?? "\(error)" } }

let id = UUID()
func parse(_ text: String) throws -> ChannelList { try PlaylistParser.parse(Data(text.utf8), source: id) }

@main enum Checks {
    static func main() async throws {
        try playlists()
        try await logins()
        lists()
        timelines()
        try streams()
        try vault()
        print(failures == 0 ? "All \(count) checks passed." : "\(failures) of \(count) checks FAILED.")
        exit(failures == 0 ? 0 : 1)
    }

    static func playlists() throws {
        let p = try parse("""
        \u{FEFF}#EXTM3U x-tvg-url="http://e.com/g.xml"\r
        #EXTINF:-1 tvg-id="a.b" TVG-CHNO="7" tvg-logo="http://e.com/a.png" group-title="News, world",First, the news\r
        http://e.com/1.ts\r
        #EXTINF:-1 tvg-id="a.b" tvg-logo="logo.png",Again
        #EXTGRP:Films
        #EXTVLCOPT:http-user-agent=Test/1
        #EXTVLCOPT:http-referrer=http://e.com/
        https://e.com/2.m3u8

        #EXTINF:-1,Multicast
        udp://@239.0.0.1:1234
        http://e.com/path/last.ts
        """)
        check("counts", p.channels.count == 3 && p.skipped == 1)
        let a = p.channels[0], b = p.channels[1], c = p.channels[2]
        check("attributes", a.name == "First, the news" && a.group == "News, world" && a.number == "7" && a.logo == "http://e.com/a.png")
        check("options", b.group == "Films" && b.userAgent == "Test/1" && b.referrer == "http://e.com/" && b.logo == nil)
        check("options belong to one channel", c.userAgent == nil && c.group == nil && c.name == "last.ts")
        check("equal ids stay apart", a.id == "\(id)/a.b" && b.id == "\(id)/a.b#2")
        check("plain list", try parse("http://e.com/1.ts\nhttp://e.com/2.ts").channels.count == 2)
        check("not a playlist", message { try parse("<html>hello</html>") } == "That is not an M3U playlist.")
        check("nothing to open", message { try parse("#EXTM3U\n#EXTINF:-1,x\nrtp://1.2.3.4") }.hasPrefix("The playlist has no channels"))
        check("quote left open", try parse("#EXTM3U\n#EXTINF:-1 group-title=\"Oops,Name\nhttp://e.com/1").channels.count == 1)
    }

    static func logins() async throws {
        check("base address", ServerLogin.baseAddress(" http://e.com:80/get.php?username=a&password=b ") == "http://e.com:80" && ServerLogin.baseAddress("http://e.com/") == "http://e.com")
        var s = Source(kind: .server, name: "S", address: "http://e.com:8080/", username: "me", password: "p w/1")
        let answers = ["": #"{"user_info":{"auth":1,"status":"Active","allowed_output_formats":["m3u8","ts"]}}"#,
                       "get_live_categories": #"[{"category_id":"5","category_name":"Sport ᴿᴬᵂ"},{"category_id":6,"category_name":"News"}]"#,
                       "get_live_streams": #"[{"num":1,"name":"One","stream_id":101,"stream_icon":"","category_id":"5"},{"num":"2","name":"Two","stream_id":"102","category_id":6},{"name":"No id"}]"#]
        @Sendable func fetch(_ u: URL) async throws -> Data { Data(answers[URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "action" }?.value ?? ""]!.utf8) }
        let l = try await ServerLogin.load(s, fetch: fetch)
        check("login channels", l.channels.map(\.name) == ["One", "Two"] && l.skipped == 1)
        check("login address", l.channels[0].address == "http://e.com:8080/live/me/p%20w%2F1/101.ts")
        check("login groups", l.channels.map(\.group) == ["Sport ᴿᴬᵂ", "News"] && l.channels.map(\.number) == ["1", "2"])
        check("wrong password", message { try ServerLogin.streamFormat(["user_info": ["auth": 0]]) } == "The server refused the user name or password.")
        check("expired", message { try ServerLogin.streamFormat(["user_info": ["auth": "1", "status": "Expired"]]) } == "The server says this login is Expired.")
        check("only HLS", try ServerLogin.streamFormat(["user_info": ["auth": 1, "allowed_output_formats": ["m3u8"]]]) == "m3u8")
        s.address = "ftp://e.com"
        do { _ = try await ServerLogin.load(s, fetch: fetch); check("bad address", false) } catch { check("bad address", (error as? Problem)?.message.contains("http://") == true) }
        check("problems hold no address", !Fetch.problem(URLError(.cannotFindHost, userInfo: [NSURLErrorFailingURLStringErrorKey: "http://e.com/secret"])).localizedDescription.contains("secret"))
    }

    static func lists() {
        let ch = ["São Paulo", "Sport ᴿᴬᵂ 1", "Sport 2", "News"].enumerated().map { Channel(id: "\($0)", name: $1, number: "\($0 + 1)", group: $0 == 3 ? nil : $0 == 0 ? "B" : "A", address: "http://e.com/\($0)") }
        let i = ChannelIndex([(source: id, channels: ch)])
        check("groups in order", i.groups.map(\.name) == ["B", "A", "Other"] && i.groups.map(\.count) == [1, 2, 1])
        check("fancy letters", i.channels(in: .all, matching: "raw").map(\.id) == ["1"] && i.channels(in: .all, matching: "SAO").map(\.id) == ["0"])
        check("words in any order", i.channels(in: .all, matching: "2 sport").map(\.id) == ["2"])
        check("by number", i.channels(in: .all, matching: "4").map(\.id) == ["3"])
        check("favorites keep their order", i.channels(in: .favorites, favorites: ["2", "gone", "0"]).map(\.id) == ["2", "0"])
        check("one group", i.channels(in: .group(i.groups[1].id)).map(\.id) == ["1", "2"])
        var a = ["a", "b", "c", "d"]
        a.move(fromOffsets: [0], toOffset: 3)
        check("moving down", a == ["b", "c", "a", "d"])
        a.move(fromOffsets: [3], toOffset: 0)
        check("moving up", a == ["d", "b", "c", "a"])
    }

    static func timelines() {
        var t = Timeline()
        let start = t.place(5_000_000, .sound, expected: nil)
        check("starts above nought", start > 0)
        check("goes on", t.place(5_003_600, .sound, expected: nil) == start + 3600)
        check("picture on the same line", t.place(5_001_800, .picture, expected: nil) == start + 1800)
        let after = t.place(90_000, .picture, expected: start + 5400)
        check("a jump goes on where it left off", after == start + 5400)
        check("and the sound keeps in step", t.place(91_800, .sound, expected: start + 7200) == start + 7200)
    }

    static func streams() throws {
        let clip = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        check("recognised", TransportStream.recognises(Array(clip.prefix(2000))) == true && TransportStream.recognises(Array("<html>".utf8) + [UInt8](repeating: 32, count: 2000)) == false)
        let stream = TransportStream(), pictures = PictureBuilder(hevc: false), sounds = SoundBuilder(.aac)
        var tracks: [TransportStream.Track] = [], got: [PictureBuilder.Picture] = [], heard = 0.0
        stream.onTracks = { tracks = $0 }
        stream.onPacket = { track, bytes, pts, dts in
            if track.codec.isVideo { if let pts, let dts { got += pictures.add(bytes, pts: pts, dts: dts) } } else if let s = sounds.add(bytes, pts: pts) { heard += Double(s.end - s.start) / 90_000 }
        }
        // In odd pieces, as a network gives them, after the end of a packet that began before we joined.
        var at = 100
        while at < clip.count { let n = min(1 + at % 1777, clip.count - at); stream.feed(clip.subdata(in: at..<(at + n))); at += n }
        check("tracks", tracks.map(\.codec) == [.h264, .aac] && tracks.last?.language == "eng")
        check("pictures", (45...50).contains(got.count) && got.first(where: \.isKey) != nil && got.allSatisfy(\.interlaced))
        check("sound", abs(heard - 2) < 0.2)
        let halves = Deinterlacer(); var out: [Int64] = []
        for p in got.drop(while: { !$0.isKey }) {
            var time = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: p.pts, timescale: 90_000), decodeTimeStamp: CMTime(value: p.dts, timescale: 90_000)), size = p.bytes.count, b: CMSampleBuffer?
            CMSampleBufferCreateReady(allocator: nil, dataBuffer: CMBlockBuffer.make(p.bytes), formatDescription: p.format, sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &time, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &b)
            out += (halves.add(b!, isKey: p.isKey) ?? []).map { CMSampleBufferGetPresentationTimeStamp($0).value }
        }
        check("two pictures from every interlaced one", out.count > 60 && halves.order == .topFirst)
        check("evenly spaced", zip(out, out.dropFirst()).allSatisfy { $1 - $0 == 1800 })
    }

    static func vault() throws {
        Vault.folder = FileManager.default.temporaryDirectory.appendingPathComponent("m3u-loader-check-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: Vault.folder) }
        let secret = Source(kind: .server, name: "S", address: "http://e.com", username: "me", password: "very-secret")
        check("nothing yet", try Vault.read([Source].self, from: "library") == nil)
        try Vault.write([secret], to: "library")
        let file = Vault.folder.appendingPathComponent("library")
        check("reads back", try Vault.read([Source].self, from: "library") == [secret])
        check("cannot be read without the key", try Data(contentsOf: file).range(of: Data("very-secret".utf8)) == nil)
        #if os(macOS)
        let mode = try FileManager.default.attributesOfItem(atPath: Vault.folder.appendingPathComponent("key").path)[.posixPermissions] as? Int
        check("only this user can read the key", mode == 0o600)
        #endif
        Vault.setAside("library")
        check("set aside, not deleted", !FileManager.default.fileExists(atPath: file.path) && FileManager.default.fileExists(atPath: file.path + ".unreadable"))
    }
}
