import Foundation

/// Takes an MPEG transport stream apart: finds the tracks of its first programme and hands over their packets,
/// each with the time it is meant for, in 1/90,000 of a second.
final class TransportStream {
    enum Codec: String {
        case h264 = "H.264", hevc = "HEVC", mpeg2 = "MPEG-2"
        case aac = "AAC", latm = "AAC LATM", ac3 = "Dolby Digital", eac3 = "Dolby Digital Plus", mpegAudio = "MPEG audio", dts = "DTS"
        var isVideo: Bool { self == .h264 || self == .hevc || self == .mpeg2 }
    }
    struct Track: Identifiable, Equatable { let id: Int; let codec: Codec; let language: String? }

    var onTracks: ([Track]) -> Void = { _ in }
    var onPacket: (Track, [UInt8], _ pts: Int64?, _ dts: Int64?) -> Void = { _, _, _, _ in }
    /// Set when packets are encrypted.
    private(set) var scrambled = false

    private struct Assembly { var bytes: [UInt8] = []; var length = 0 }
    private var rest: [UInt8] = []
    private var tables: [Int: [UInt8]] = [:]
    private var mapID = -1
    private var tracks: [Int: Track] = [:]
    private var order: [Track] = []
    private var open: [Int: Assembly] = [:]

    /// Forgets half-read packets, after a cut. The tracks stay known until the stream says otherwise.
    func reset() { rest = []; tables = [:]; open = [:]; scrambled = false }

    /// Whether these bytes look like a transport stream; nil while there are too few to tell.
    static func recognises(_ b: [UInt8]) -> Bool? {
        for i in 0..<min(188, b.count) where b[i] == 0x47 {
            guard i + 376 < b.count else { return nil }
            if b[i + 188] == 0x47, b[i + 376] == 0x47 { return true }
        }
        return b.count > 564 ? false : nil
    }

    func feed(_ data: Data) {
        rest.append(contentsOf: data)
        var at = 0
        rest.withUnsafeBufferPointer { p in
            while at + 188 <= p.count {
                if p[at] == 0x47, at + 188 == p.count || p[at + 188] == 0x47 {
                    packet(UnsafeBufferPointer(rebasing: p[at..<(at + 188)]))
                    at += 188
                } else {
                    // Out of step: on to the next place where two packets line up.
                    at += 1
                    while at + 188 < p.count, p[at] != 0x47 || p[at + 188] != 0x47 { at += 1 }
                }
            }
        }
        rest.removeFirst(at)
    }

    private func packet(_ p: UnsafeBufferPointer<UInt8>) {
        let id = Int(p[1] & 0x1f) << 8 | Int(p[2])
        guard p[1] & 0x80 == 0, id != 0x1fff, p[3] & 0x10 != 0 else { return }
        let starts = p[1] & 0x40 != 0
        let at = p[3] & 0x20 != 0 ? 5 + Int(p[4]) : 4
        guard at < 188 else { return }
        if id == 0 || id == mapID { return table(id, starts, p[at...]) }
        guard let track = tracks[id] else { return }
        if p[3] & 0xc0 != 0 { scrambled = true; return }
        if starts { finish(track); open[id] = Assembly() }
        guard open[id] != nil else { return }
        open[id]!.bytes.append(contentsOf: p[at...])
        if open[id]!.length == 0, open[id]!.bytes.count >= 6 {
            let n = Int(open[id]!.bytes[4]) << 8 | Int(open[id]!.bytes[5])
            open[id]!.length = n == 0 ? -1 : n + 6
        }
        if open[id]!.length > 0, open[id]!.bytes.count >= open[id]!.length { finish(track) }
    }

    /// Hands over a track's packet once it is whole.
    private func finish(_ track: Track) {
        guard let b = open.removeValue(forKey: track.id)?.bytes, b.count > 9, b[0] == 0, b[1] == 0, b[2] == 1 else { return }
        let start = 9 + Int(b[8])
        guard start < b.count else { return }
        func time(_ i: Int) -> Int64 {
            Int64(b[i] >> 1 & 7) << 30 | Int64(b[i + 1]) << 22 | Int64(b[i + 2] >> 1) << 15 | Int64(b[i + 3]) << 7 | Int64(b[i + 4] >> 1)
        }
        let pts = b[7] & 0x80 != 0 && b.count >= 14 ? time(9) : nil
        let dts = b[7] & 0xc0 == 0xc0 && b.count >= 19 ? time(14) : pts
        onPacket(track, Array(b[start...]), pts, dts)
    }

    // MARK: Tables

    private func table(_ id: Int, _ starts: Bool, _ p: Slice<UnsafeBufferPointer<UInt8>>) {
        if starts { tables[id] = Array(p.dropFirst(1 + Int(p[p.startIndex]))) } else { tables[id]?.append(contentsOf: p) }
        guard let t = tables[id], t.count >= 3 else { return }
        let length = 3 + (Int(t[1] & 0x0f) << 8 | Int(t[2]))
        guard t.count >= length, length > 16 || id == 0 else { return }
        tables[id] = nil
        if id == 0, t[0] == 0 {
            for i in stride(from: 8, to: length - 7, by: 4) where Int(t[i]) << 8 | Int(t[i + 1]) != 0 {
                mapID = Int(t[i + 2] & 0x1f) << 8 | Int(t[i + 3])
                return
            }
        } else if id == mapID, t[0] == 2 {
            map(Array(t[..<(length - 4)]))
        }
    }

    private func map(_ t: [UInt8]) {
        var found: [Track] = []
        var i = 12 + (Int(t[10] & 0x0f) << 8 | Int(t[11]))
        while i + 5 <= t.count {
            let id = Int(t[i + 1] & 0x1f) << 8 | Int(t[i + 2])
            let end = min(t.count, i + 5 + (Int(t[i + 3] & 0x0f) << 8 | Int(t[i + 4])))
            var language: String?, named: Codec?
            var d = i + 5
            while d + 2 <= end {
                let body = t[min(d + 2, end)..<min(d + 2 + Int(t[d + 1]), end)]
                switch t[d] {
                case 0x0a: if body.count >= 3 { language = String(decoding: body.prefix(3), as: UTF8.self) }
                case 0x05:
                    switch String(decoding: body.prefix(4), as: UTF8.self) {
                    case "AC-3": named = .ac3
                    case "EAC3": named = .eac3
                    case "HEVC": named = .hevc
                    case "DTS1", "DTS2", "DTS3": named = .dts
                    default: break
                    }
                case 0x6a: named = .ac3
                case 0x7a: named = .eac3
                case 0x7b: named = .dts
                case 0x7c: named = .aac
                default: break
                }
                d += 2 + Int(t[d + 1])
            }
            let codec: Codec?
            switch t[i] {
            case 0x01, 0x02: codec = .mpeg2
            case 0x03, 0x04: codec = .mpegAudio
            case 0x0f: codec = .aac
            case 0x11: codec = .latm
            case 0x1b: codec = .h264
            case 0x24: codec = .hevc
            case 0x81: codec = .ac3
            case 0x87: codec = .eac3
            case 0x06: codec = named
            default: codec = nil
            }
            if let codec { found.append(Track(id: id, codec: codec, language: language)) }
            i = end
        }
        guard !found.isEmpty, found != order else { return }
        order = found
        tracks = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        open = open.filter { tracks[$0.key] != nil }
        onTracks(found)
    }
}
