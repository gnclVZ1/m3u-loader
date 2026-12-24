import CoreMedia
import Foundation

/// Finds the frames in a sound track and describes them for the system's decoder.
final class SoundBuilder {
    private struct Frame: Equatable { let format: AudioFormatID; let rate: Double; let channels: Int; let samples: Int; let header: Int }

    private let codec: TransportStream.Codec
    private var rest: [UInt8] = []
    private var kind: Frame?
    private var format: CMAudioFormatDescription?
    /// When the next frame belongs, counted from the ones before it.
    private var next: Int64?
    private var part = 0.0

    init(_ codec: TransportStream.Codec) { self.codec = codec }

    func reset() { rest = []; next = nil }

    /// The sound in a packet as one buffer, ready to play at its time.
    func add(_ packet: [UInt8], pts: Int64?) -> (buffer: CMSampleBuffer, start: Int64, end: Int64)? {
        let carried = rest.count
        rest += packet
        var sizes: [Int] = [], sound: [UInt8] = [], at = 0, start: Int64?
        while at < rest.count {
            guard let (frame, size) = Self.frame(rest, at, codec) else {
                // Not enough for a header: wait. Otherwise not a frame: look further on.
                if rest.count - at < 10 { break }
                at += 1; continue
            }
            guard at + size <= rest.count else { break }
            if frame != kind {
                // A new kind of sound starts a new buffer; what was gathered so far is let go.
                kind = frame; format = Self.describe(frame); sizes = []; sound = []; start = nil
            }
            if start == nil {
                // The packet's time is that of the first frame starting in it.
                if let pts, at >= carried {
                    if let n = next, abs(n - pts) < 3600 { start = n } else { start = pts; part = 0 }
                } else { start = next }
            }
            if start != nil { sizes.append(size - frame.header); sound += rest[(at + frame.header)..<(at + size)] }
            at += size
        }
        rest.removeFirst(min(at, rest.count))
        guard let start, let kind, let format, !sizes.isEmpty else { return nil }
        let exact = part + Double(sizes.count * kind.samples) * 90_000 / kind.rate
        let end = start + Int64(exact)
        part = exact - exact.rounded(.down)
        next = end
        var offset: Int64 = 0
        let packets = sizes.map { n -> AudioStreamPacketDescription in
            defer { offset += Int64(n) }
            return AudioStreamPacketDescription(mStartOffset: offset, mVariableFramesInPacket: 0, mDataByteSize: UInt32(n))
        }
        guard let block = CMBlockBuffer.make(sound) else { return nil }
        var out: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: packets.count,
            presentationTimeStamp: CMTime(value: start, timescale: 90_000), packetDescriptions: packets, sampleBufferOut: &out)
        return out.map { ($0, start, end) }
    }

    private static func describe(_ f: Frame) -> CMAudioFormatDescription? {
        var d = AudioStreamBasicDescription(mSampleRate: f.rate, mFormatID: f.format, mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: UInt32(f.samples),
            mBytesPerFrame: 0, mChannelsPerFrame: UInt32(f.channels), mBitsPerChannel: 0, mReserved: 0)
        var out: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &d, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &out)
        return out
    }

    // MARK: Frame headers

    private static func frame(_ b: [UInt8], _ i: Int, _ codec: TransportStream.Codec) -> (Frame, Int)? {
        guard b.count - i >= 8 else { return nil }
        switch codec {
        case .aac: return aac(b, i)
        case .ac3, .eac3: return dolby(b, i)
        case .mpegAudio: return mpeg(b, i)
        default: return nil
        }
    }

    private static func aac(_ b: [UInt8], _ i: Int) -> (Frame, Int)? {
        let rates = [96000.0, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]
        let rate = Int(b[i + 2] >> 2 & 15)
        guard b[i] == 0xff, b[i + 1] & 0xf6 == 0xf0, rate < rates.count else { return nil }
        let size = Int(b[i + 3] & 3) << 11 | Int(b[i + 4]) << 3 | Int(b[i + 5] >> 5)
        let header = b[i + 1] & 1 == 1 ? 7 : 9
        guard size > header else { return nil }
        let set = Int(b[i + 2] & 1) << 2 | Int(b[i + 3] >> 6)
        let channels = set == 0 ? 2 : set == 7 ? 8 : set
        // Half the usual rate means the top half is coded apart (HE-AAC); the header has no word on it.
        if rates[rate] <= 24000 { return (Frame(format: kAudioFormatMPEG4AAC_HE, rate: rates[rate] * 2, channels: channels, samples: 2048, header: header), size) }
        return (Frame(format: kAudioFormatMPEG4AAC, rate: rates[rate], channels: channels, samples: 1024, header: header), size)
    }

    private static func dolby(_ b: [UInt8], _ i: Int) -> (Frame, Int)? {
        guard b[i] == 0x0b, b[i + 1] == 0x77 else { return nil }
        let speakers = [2, 1, 2, 3, 3, 4, 4, 5], rates = [48000.0, 44100, 32000]
        let version = b[i + 5] >> 3
        if version > 10 {
            let size = 2 * ((Int(b[i + 2] & 7) << 8 | Int(b[i + 3])) + 1)
            let rate = Int(b[i + 4] >> 6), blocks = rate == 3 ? 6 : [1, 2, 3, 6][Int(b[i + 4] >> 4 & 3)]
            let hertz = rate == 3 ? [24000.0, 22050, 16000, 0][Int(b[i + 4] >> 4 & 3)] : rates[rate]
            guard hertz > 0, version <= 16 else { return nil }
            return (Frame(format: kAudioFormatEnhancedAC3, rate: hertz, channels: speakers[Int(b[i + 4] >> 1 & 7)] + Int(b[i + 4] & 1), samples: 256 * blocks, header: 0), size)
        }
        let kilobits = [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384, 448, 512, 576, 640]
        let rate = Int(b[i + 4] >> 6), code = Int(b[i + 4] & 63)
        guard rate < 3, code / 2 < kilobits.count else { return nil }
        let k = kilobits[code / 2]
        let words = rate == 0 ? k * 2 : rate == 1 ? k * 96000 / 44100 + (code & 1) : k * 3
        let mode = Int(b[i + 6] >> 5)
        // Where the "has a bass channel" bit sits depends on the speakers named before it.
        let skip = (mode & 1 != 0 && mode != 1 ? 2 : 0) + (mode & 4 != 0 ? 2 : 0) + (mode == 2 ? 2 : 0)
        let bass = Int((UInt16(b[i + 6]) << 8 | UInt16(b[i + 7])) >> (12 - UInt16(skip)) & 1)
        return (Frame(format: kAudioFormatAC3, rate: rates[rate], channels: speakers[mode] + bass, samples: 1536, header: 0), words * 2)
    }

    private static func mpeg(_ b: [UInt8], _ i: Int) -> (Frame, Int)? {
        let version = b[i + 1] >> 3 & 3, layer = 4 - Int(b[i + 1] >> 1 & 3), code = Int(b[i + 2] >> 4), rate = Int(b[i + 2] >> 2 & 3)
        guard b[i] == 0xff, b[i + 1] & 0xe0 == 0xe0, version != 1, layer < 4, (1...14).contains(code), rate < 3 else { return nil }
        let full = version == 3
        let kilobits = full
            ? [[32, 64, 96, 128, 160, 192, 224, 256, 288, 320, 352, 384, 416, 448], [32, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384], [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]][layer - 1]
            : layer == 1 ? [32, 48, 56, 64, 80, 96, 112, 128, 144, 160, 176, 192, 224, 256] : [8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]
        let hertz = [44100.0, 48000, 32000][rate] / (full ? 1 : version == 2 ? 2 : 4)
        let bits = Double(kilobits[code - 1] * 1000), pad = Int(b[i + 2] >> 1 & 1)
        let samples = layer == 1 ? 384 : layer == 2 || full ? 1152 : 576
        let size = layer == 1 ? (Int(12 * bits / hertz) + pad) * 4 : Int(Double(samples / 8) * bits / hertz) + pad
        let format = layer == 1 ? kAudioFormatMPEGLayer1 : layer == 2 ? kAudioFormatMPEGLayer2 : kAudioFormatMPEGLayer3
        return (Frame(format: format, rate: hertz, channels: b[i + 3] >> 6 == 3 ? 1 : 2, samples: samples, header: 0), size)
    }
}

extension CMBlockBuffer {
    /// A buffer with a copy of these bytes.
    static func make(_ bytes: [UInt8]) -> CMBlockBuffer? {
        var out: CMBlockBuffer?
        guard !bytes.isEmpty, CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes.count, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: bytes.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &out) == noErr, let out else { return nil }
        return CMBlockBufferReplaceDataBytes(with: bytes, blockBuffer: out, offsetIntoDestination: 0, dataLength: bytes.count) == noErr ? out : nil
    }
}
