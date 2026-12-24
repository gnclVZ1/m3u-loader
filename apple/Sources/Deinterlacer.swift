import CoreMedia
import simd
import VideoToolbox

/// Interlaced television sends a picture in two halves, every other line each, 1/50 of a second apart. The
/// system's decoder leaves them woven together, which shows as combs on anything that moves. This decodes such
/// pictures and makes a whole one of every half, so that 1080i moves as smoothly as 50 pictures a second: where
/// nothing moves, the missing lines come from the halves before and after; elsewhere, from the lines around them.
final class Deinterlacer {
    /// Which half comes first. Films are often sent whole in an interlaced channel, and are best left alone.
    enum Order { case topFirst, bottomFirst, whole }

    private struct Frame { let image: CVPixelBuffer; let pts: Int64 }
    private(set) var order = Order.topFirst
    private var session: VTDecompressionSession?
    private var needsKey = true
    /// Decoded, but others may still have to go before them.
    private var waiting: [Frame] = []
    /// The last three in the order they are shown: each is made with the help of its neighbours.
    private var frames: [Frame] = []
    private var guess = Order.topFirst
    private var votes = 0
    private var pool: CVPixelBufferPool?
    private var shape: CMVideoFormatDescription?

    deinit { if let session { VTDecompressionSessionInvalidate(session) } }

    /// Forgets the pictures before a cut. Decoding then starts at the next picture that allows it.
    func reset() { waiting = []; frames = []; needsKey = true; votes = 0 }

    /// Takes one woven picture and gives back those that are ready to be shown, or nil if it can't be decoded.
    func add(_ sample: CMSampleBuffer, isKey: Bool) -> [CMSampleBuffer]? {
        guard let format = CMSampleBufferGetFormatDescription(sample) else { return nil }
        if session == nil || !VTDecompressionSessionCanAcceptFormatDescription(session!, formatDescription: format) { open(format) }
        guard let session, !needsKey || isKey else { return [] }
        needsKey = false
        var frame: Frame?
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { _, _, image, pts, _ in
            if let image { frame = Frame(image: image, pts: pts.value) }
        }
        guard status == noErr, let frame else {
            // The system takes the decoder away now and then, such as when an iPhone is locked.
            VTDecompressionSessionInvalidate(session)
            self.session = nil; needsKey = true
            return nil
        }
        waiting.insert(frame, at: waiting.firstIndex { $0.pts > frame.pts } ?? waiting.count)
        var out: [CMSampleBuffer] = []
        // Nothing still to come is shown before this picture's decoding time.
        while let f = waiting.first, f.pts <= CMSampleBufferGetDecodeTimeStamp(sample).value { waiting.removeFirst(); out += show(f) }
        return out
    }

    private func open(_ format: CMFormatDescription) {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil; reset()
        let wanted = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange] as CFDictionary
        VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil, imageBufferAttributes: wanted, outputCallback: nil, decompressionSessionOut: &session)
    }

    private func show(_ latest: Frame) -> [CMSampleBuffer] {
        if let last = frames.last, latest.pts <= last.pts || !Self.alike(last.image, latest.image) { frames = [] }
        frames.append(latest)
        guard frames.count > 1 else { return [] }
        if frames.count > 3 { frames.removeFirst() }
        let now = frames[frames.count - 2], before = frames.count > 2 ? frames[0] : latest
        for f in [before, now, latest] { CVPixelBufferLockBaseAddress(f.image, .readOnly) }
        defer { for f in [before, now, latest] { CVPixelBufferUnlockBaseAddress(f.image, .readOnly) } }
        judge(before.image, now.image, latest.image)
        if order == .whole { return [sample(now.image, at: now.pts)].compactMap { $0 } }
        let first = order == .topFirst ? 0 : 1
        return [(first, now.pts), (1 - first, now.pts + (latest.pts - now.pts) / 2)].enumerated().compactMap { i, half in
            whole(of: now.image, lines: half.0, isSecond: i == 1, before.image, latest.image).flatMap { sample($0, at: half.1) }
        }
    }

    private static func alike(_ a: CVPixelBuffer, _ b: CVPixelBuffer) -> Bool { CVPixelBufferGetWidth(a) == CVPixelBufferGetWidth(b) && CVPixelBufferGetHeight(a) == CVPixelBufferGetHeight(b) }

    // MARK: Order

    /// Compares some lines with those around them in the picture before, this one and the next: the nearer in time,
    /// the more alike.
    private func judge(_ before: CVPixelBuffer, _ now: CVPixelBuffer, _ after: CVPixelBuffer) {
        let p = Plane(before, 0), c = Plane(now, 0), n = Plane(after, 0)
        var top = 0, bottom = 0, own = 0
        for y in stride(from: 16, to: c.height - 16, by: 16) {
            for y in [y, y + 1] {
                let old = Self.distance(p.line(y), c.line(y - 1), c.line(y + 1), c.width), new = Self.distance(n.line(y), c.line(y - 1), c.line(y + 1), c.width)
                own += Self.distance(c.line(y), c.line(y - 1), c.line(y + 1), c.width)
                if y & 1 == 0 { top += old; bottom += new } else { top += new; bottom += old }
            }
        }
        let seen: Order
        if top * 100 > bottom * 104 { seen = .topFirst } else if bottom * 100 > top * 104 { seen = .bottomFirst } else if bottom * 2 > own * 3 { seen = .whole } else { return }
        votes = seen == guess ? votes + 1 : 1
        guess = seen
        // One picture can mislead, such as the first after a change of scene.
        if votes >= 4 { order = seen }
    }

    private static func distance(_ x: UnsafePointer<UInt8>, _ a: UnsafePointer<UInt8>, _ b: UnsafePointer<UInt8>, _ count: Int) -> Int {
        var sum: UInt32 = 0
        for i in 0..<count { sum &+= UInt32(truncatingIfNeeded: abs(Int32(a[i]) &+ Int32(b[i]) &- 2 &* Int32(x[i]))) }
        return Int(sum)
    }

    // MARK: Lines

    private struct Plane {
        let base: UnsafeMutablePointer<UInt8>, row: Int, height: Int, width: Int
        init(_ image: CVPixelBuffer, _ plane: Int) {
            base = CVPixelBufferGetBaseAddressOfPlane(image, plane)!.assumingMemoryBound(to: UInt8.self)
            row = CVPixelBufferGetBytesPerRowOfPlane(image, plane)
            height = CVPixelBufferGetHeightOfPlane(image, plane)
            width = CVPixelBufferGetWidthOfPlane(image, plane) * (plane == 0 ? 1 : 2)
        }
        func line(_ y: Int) -> UnsafePointer<UInt8> { UnsafePointer(base + y * row) }
        func lines(_ y: Int) -> Lines {
            let up = y > 0 ? y - 1 : 1, down = y + 1 < height ? y + 1 : y - 1
            return Lines(above2: line(y > 1 ? y - 2 : y), above: line(up), own: line(y), below: line(down), below2: line(y + 2 < height ? y + 2 : y))
        }
    }

    /// A whole picture from one half (0: the top lines, 1: the bottom ones) of `now`.
    private func whole(of now: CVPixelBuffer, lines half: Int, isSecond: Bool, _ before: CVPixelBuffer, _ after: CVPixelBuffer) -> CVPixelBuffer? {
        guard let out = empty(like: now) else { return nil }
        CVBufferPropagateAttachments(now, out)
        CVPixelBufferLockBaseAddress(out, [])
        defer { CVPixelBufferUnlockBaseAddress(out, []) }
        for plane in 0..<2 {
            let o = Plane(out, plane), c = Plane(now, plane), p = Plane(before, plane), n = Plane(after, plane)
            for y in 0..<c.height {
                if y & 1 == half { memcpy(o.base + y * o.row, c.line(y), c.width); continue }
                Self.fill(o.base + y * o.row, c.width, slanted: plane == 0, now: c.lines(y), older: (isSecond ? c : p).lines(y), newer: (isSecond ? n : c).lines(y), before: p.lines(y), after: n.lines(y))
            }
        }
        return out
    }

    /// 16 at a time, not 32: the compiler only has fast forms of these operations up to 16.
    private typealias Block = SIMD16<UInt8>
    @inline(__always) private static func at(_ p: UnsafePointer<UInt8>, _ i: Int) -> Block { UnsafeRawPointer(p + i).loadUnaligned(as: Block.self) }
    @inline(__always) private static func gap(_ a: Block, _ b: Block) -> Block { simd_max(a, b) &- simd_min(a, b) }
    @inline(__always) private static func middle(_ a: Block, _ b: Block) -> Block { (a & b) &+ ((a ^ b) &>> 1) }
    /// How far `a` is above `b`, or nought.
    @inline(__always) private static func over(_ a: Block, _ b: Block) -> Block { simd_max(a, b) &- b }
    /// All ones where `a` is less than `b`.
    @inline(__always) private static func less(_ a: Block, _ b: Block) -> Block { let d = over(b, a); return Block() &- ((d | (Block() &- d)) &>> 7) }
    @inline(__always) private static func pick(_ a: Block, _ b: Block, _ mask: Block) -> Block { (a & mask) | (b & ~mask) }

    /// The lines around a missing one in one picture. `above2` and `below2` are of the missing kind themselves.
    private struct Lines { let above2, above, own, below, below2: UnsafePointer<UInt8> }

    /// One missing line, a block at a time, after the well-known "yadif" method. `older` and `newer` are the
    /// pictures that hold the missing lines a moment earlier and later.
    private static func fill(_ out: UnsafeMutablePointer<UInt8>, _ count: Int, slanted: Bool, now: Lines, older: Lines, newer: Lines, before: Lines, after: Lines) {
        guard count >= 16 else { memcpy(out, now.above, count); return }
        var x = 0
        while true {
            let a = at(now.above, x), b = at(now.below, x), o = at(older.own, x), n = at(newer.own, x)
            var guess = middle(a, b)
            if slanted, x >= 16, x + 32 <= count {
                // Follows slanted edges, such as the lines of a pitch, instead of making steps of them.
                var best = score(now, x, 0)
                for side in [-1, 1] {
                    let one = score(now, x, side), isOne = less(one, best)
                    guess = pick(middle(at(now.above, x + side), at(now.below, x - side)), guess, isOne)
                    best = pick(one, best, isOne)
                    let two = score(now, x, 2 * side), isTwo = isOne & less(two, best)
                    guess = pick(middle(at(now.above, x + 2 * side), at(now.below, x - 2 * side)), guess, isTwo)
                    best = pick(two, best, isTwo)
                }
            }
            // How much this place changes over time is how far the guess may stray from its older and newer self.
            let still = middle(o, n)
            var change = simd_max(gap(o, n) &>> 1, simd_max(middle(gap(at(before.above, x), a), gap(at(before.below, x), b)), middle(gap(at(after.above, x), a), gap(at(after.below, x), b))))
            // Every other line brighter or darker than its neighbours is a comb, whatever the times say.
            let c = middle(at(older.above2, x), at(newer.above2, x)), d = middle(at(older.below2, x), at(newer.below2, x))
            change = simd_max(change, simd_max(simd_min(over(still, simd_max(a, b)), simd_max(over(c, a), over(d, b))), simd_min(over(simd_min(a, b), still), simd_max(over(a, c), over(b, d)))))
            let low = over(still, change), high = ~over(~still, change)
            UnsafeMutableRawPointer(out + x).storeBytes(of: simd_min(simd_max(guess, low), high), as: Block.self)
            if x + 16 >= count { return }
            x = min(x + 16, count - 16)
        }
    }

    /// How unlike the lines above and below are along a slant.
    @inline(__always) private static func score(_ l: Lines, _ x: Int, _ d: Int) -> Block {
        (gap(at(l.above, x - 1 + d), at(l.below, x - 1 - d)) &>> 2) &+ (gap(at(l.above, x + d), at(l.below, x - d)) &>> 1) &+ (gap(at(l.above, x + 1 + d), at(l.below, x + 1 - d)) &>> 2)
    }

    // MARK: Buffers

    private func empty(like image: CVPixelBuffer) -> CVPixelBuffer? {
        let w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image), kind = CVPixelBufferGetPixelFormatType(image)
        if let a = pool.flatMap({ CVPixelBufferPoolGetPixelBufferAttributes($0) }) as? [CFString: Any], a[kCVPixelBufferWidthKey] as? Int != w || a[kCVPixelBufferHeightKey] as? Int != h { pool = nil }
        if pool == nil {
            let attributes: [CFString: Any] = [kCVPixelBufferWidthKey: w, kCVPixelBufferHeightKey: h, kCVPixelBufferPixelFormatTypeKey: kind, kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any]()]
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
        }
        var made: CVPixelBuffer?
        if let pool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) }
        return made
    }

    private func sample(_ image: CVPixelBuffer, at pts: Int64) -> CMSampleBuffer? {
        if shape == nil || !CMVideoFormatDescriptionMatchesImageBuffer(shape!, imageBuffer: image) {
            shape = nil
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image, formatDescriptionOut: &shape)
        }
        guard let shape else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: pts, timescale: 90_000), decodeTimeStamp: .invalid), out: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: image, formatDescription: shape, sampleTiming: &timing, sampleBufferOut: &out)
        return out
    }
}
