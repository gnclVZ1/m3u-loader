import CoreMedia
import Foundation

/// Reads the numbers in a video header, bit by bit.
struct BitReader {
    private var bytes: [UInt8] = []
    private var at = 0

    /// Takes the start of a unit, without its first bytes and without the 3s put in to break up zeros.
    init(_ unit: ArraySlice<UInt8>, skip: Int, limit: Int = 256) {
        var zeros = 0
        for b in unit.dropFirst(skip).prefix(limit) {
            if zeros >= 2, b == 3 { zeros = 0; continue }
            zeros = b == 0 ? zeros + 1 : 0
            bytes.append(b)
        }
    }
    mutating func bit() -> Int {
        guard at >> 3 < bytes.count else { return 0 }
        defer { at += 1 }
        return Int(bytes[at >> 3] >> (7 - UInt8(at & 7)) & 1)
    }
    mutating func bits(_ n: Int) -> Int { (0..<n).reduce(0) { v, _ in v << 1 | bit() } }
    mutating func number() -> Int {
        var zeros = 0
        while at >> 3 < bytes.count, zeros < 32, bit() == 0 { zeros += 1 }
        return (1 << zeros) - 1 + bits(zeros)
    }
    mutating func signed() -> Int { let n = number(); return n & 1 == 1 ? (n + 1) / 2 : -n / 2 }
}

/// Puts whole pictures together from a video track, in the form the system's decoder takes.
final class PictureBuilder {
    struct Picture {
        var bytes: [UInt8]
        let format: CMVideoFormatDescription
        let pts: Int64
        let dts: Int64
        /// Decoding can start here.
        let isKey: Bool
        /// Sent as two half pictures, 1/50 of a second apart (the "i" of 1080i).
        let interlaced: Bool
    }

    private struct Header { let frameNumberBits: Int; let wholeFramesOnly: Bool; let separatePlanes: Bool }
    /// A picture being put together. In an interlaced stream it may be only one half of a frame.
    private struct Part { var bytes: [UInt8] = []; var isKey = false; var frame = 0; var isHalf = false; var isBottom = false; var interlaced = false; var pts: Int64; var dts: Int64 }

    private let hevc: Bool
    private var sets: [Int: [UInt8]] = [:]
    private var headers: [Int: Header] = [:]
    private var headerOfPicture: [Int: Int] = [:]
    private var format: CMVideoFormatDescription?
    private var formatIsOld = true
    private var recovery = false
    private var half: Part?
    private var lead: [UInt8] = []

    init(hevc: Bool) { self.hevc = hevc }

    /// Forgets half a picture, after a cut.
    func reset() { half = nil; lead = []; recovery = false }

    func add(_ packet: [UInt8], pts: Int64, dts: Int64) -> [Picture] {
        var out: [Picture] = []
        var part: Part?
        func close() { if let p = part { finish(p, into: &out) }; part = nil }
        Self.units(packet) { unit in
            guard let first = unit.first else { return }
            let kind = Int(hevc ? first >> 1 & 0x3f : first & 0x1f)
            if hevc {
                switch kind {
                case 0...31:
                    guard unit.count > 2 else { return }
                    if unit[unit.startIndex + 2] & 0x80 != 0 || part == nil {
                        close()
                        part = Part(bytes: lead, isKey: (16...21).contains(kind), pts: pts, dts: dts)
                        lead = []
                    }
                    Self.append(unit, to: &part!.bytes)
                case 32, 33, 34:
                    var r = BitReader(unit, skip: 2)
                    keep(unit, as: kind << 16 | (kind == 34 ? r.number() : kind == 32 ? r.bits(4) : 0))
                case 39: Self.append(unit, to: &lead)
                case 40: if part != nil { Self.append(unit, to: &part!.bytes) }
                default: break
                }
            } else {
                switch kind {
                case 1, 5:
                    var r = BitReader(unit, skip: 1, limit: 24)
                    if r.number() == 0 || part == nil {
                        close()
                        let type = r.number() % 5
                        var p = Part(bytes: lead, isKey: kind == 5 || (recovery && (type == 2 || type == 4)), pts: pts, dts: dts)
                        lead = []; recovery = false
                        if let h = headers[headerOfPicture[r.number()] ?? 0] {
                            if h.separatePlanes { _ = r.bits(2) }
                            p.frame = r.bits(h.frameNumberBits)
                            p.interlaced = !h.wholeFramesOnly
                            if !h.wholeFramesOnly { p.isHalf = r.bit() == 1; p.isBottom = p.isHalf && r.bit() == 1 }
                        }
                        part = p
                    }
                    Self.append(unit, to: &part!.bytes)
                case 6:
                    if Self.marksRecovery(unit) { recovery = true }
                    Self.append(unit, to: &lead)
                case 7:
                    if let (id, h) = Self.header(unit) { headers[id] = h; keep(unit, as: 7 << 16 | id) }
                case 8:
                    var r = BitReader(unit, skip: 1, limit: 16)
                    let id = r.number()
                    headerOfPicture[id] = r.number()
                    keep(unit, as: 8 << 16 | id)
                default: break
                }
            }
        }
        close()
        return out
    }

    /// Joins the two halves of an interlaced frame: the decoder wants them together.
    private func finish(_ p: Part, into out: inout [Picture]) {
        var whole = p
        if p.isHalf {
            guard var first = half, first.frame == p.frame, first.isBottom != p.isBottom else { half = p; return }
            half = nil
            first.bytes += p.bytes
            whole = first
        } else { half = nil }
        guard let format = currentFormat() else { return }
        out.append(Picture(bytes: whole.bytes, format: format, pts: whole.pts, dts: whole.dts, isKey: whole.isKey, interlaced: whole.interlaced))
    }

    private func keep(_ unit: ArraySlice<UInt8>, as id: Int) {
        let bytes = Array(unit)
        if sets[id] != bytes { sets[id] = bytes; formatIsOld = true }
    }

    private func currentFormat() -> CMVideoFormatDescription? {
        guard formatIsOld else { return format }
        let all = sets.sorted { $0.key < $1.key }
        let kinds = Set(all.map { $0.key >> 16 })
        guard kinds.isSuperset(of: hevc ? [32, 33, 34] : [7, 8]) else { return nil }
        let bytes = all.map { $0.value }
        let buffers = bytes.map { b in UnsafeMutableBufferPointer<UInt8>.allocate(capacity: b.count) }
        defer { buffers.forEach { $0.deallocate() } }
        for (b, s) in zip(buffers, bytes) { _ = b.initialize(from: s) }
        let pointers = buffers.map { UnsafePointer($0.baseAddress!) }, sizes = bytes.map(\.count)
        var made: CMVideoFormatDescription?
        let status = hevc
            ? CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: sizes.count, parameterSetPointers: pointers, parameterSetSizes: sizes, nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &made)
            : CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: sizes.count, parameterSetPointers: pointers, parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &made)
        if status == noErr { format = made; formatIsOld = false }
        return status == noErr ? made : format
    }

    // MARK: Units

    /// Calls back with each unit between the 00 00 01 marks.
    static func units(_ b: [UInt8], _ each: (ArraySlice<UInt8>) -> Void) {
        var start = -1, i = 2
        while i < b.count {
            if b[i] > 1 { i += 3; continue }
            if b[i] == 1, b[i - 1] == 0, b[i - 2] == 0 {
                if start >= 0 { each(trimmed(b[start..<(i - 2)])) }
                start = i + 1
                i += 3
            } else { i += 1 }
        }
        if start >= 0, start < b.count { each(trimmed(b[start...])) }
    }

    private static func trimmed(_ s: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        var s = s
        while s.last == 0 { s.removeLast() }
        return s
    }

    /// Adds a unit with its length in front, as the decoder expects it.
    private static func append(_ unit: ArraySlice<UInt8>, to out: inout [UInt8]) {
        let n = UInt32(unit.count)
        out.append(contentsOf: [UInt8(n >> 24), UInt8(n >> 16 & 255), UInt8(n >> 8 & 255), UInt8(n & 255)])
        out.append(contentsOf: unit)
    }

    private static func marksRecovery(_ unit: ArraySlice<UInt8>) -> Bool {
        var i = unit.startIndex + 1
        while i + 1 < unit.endIndex, unit[i] != 0x80 {
            var type = 0, size = 0
            while i < unit.endIndex, unit[i] == 255 { type += 255; i += 1 }
            guard i < unit.endIndex else { return false }
            type += Int(unit[i]); i += 1
            while i < unit.endIndex, unit[i] == 255 { size += 255; i += 1 }
            guard i < unit.endIndex else { return false }
            size += Int(unit[i]); i += 1
            if type == 6 { return true }
            i += size
        }
        return false
    }

    /// The parts of an H.264 header needed to tell whole frames from halves.
    private static func header(_ unit: ArraySlice<UInt8>) -> (Int, Header)? {
        guard unit.count > 4 else { return nil }
        let profile = unit[unit.startIndex + 1]
        var r = BitReader(unit, skip: 4)
        let id = r.number()
        var separate = false
        if [100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135].contains(profile) {
            let chroma = r.number()
            if chroma == 3 { separate = r.bit() == 1 }
            _ = r.number(); _ = r.number(); _ = r.bit()
            if r.bit() == 1 {
                for i in 0..<(chroma == 3 ? 12 : 8) where r.bit() == 1 {
                    var last = 8, next = 8
                    for _ in 0..<(i < 6 ? 16 : 64) {
                        if next != 0 { next = (last + r.signed() + 256) % 256 }
                        last = next == 0 ? last : next
                    }
                }
            }
        }
        let frameNumberBits = r.number() + 4
        let order = r.number()
        if order == 0 { _ = r.number() } else if order == 1 {
            _ = r.bit(); _ = r.signed(); _ = r.signed()
            for _ in 0..<min(r.number(), 255) { _ = r.signed() }
        }
        _ = r.number(); _ = r.bit(); _ = r.number(); _ = r.number()
        return (id, Header(frameNumberBits: frameNumberBits, wholeFramesOnly: r.bit() == 1, separatePlanes: separate))
    }
}
