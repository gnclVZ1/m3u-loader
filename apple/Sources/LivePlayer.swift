import AVFoundation

/// Plays a raw MPEG transport stream, which AVPlayer cannot open: reads it from the network, takes it apart and
/// hands its pictures and sound to the system's decoders, on one clock.
final class LivePlayer: NSObject, URLSessionDataDelegate {
    enum Event {
        case tracks([TransportStream.Track], chosen: Int?)
        /// What is being played, such as "1080p50 · H.264 · AAC".
        case details(String)
        case playing, waiting, ended
        /// Not a transport stream: something for AVPlayer to try.
        case other
        case failed(String)
    }

    let layer = AVSampleBufferDisplayLayer()
    /// Called on the main queue.
    var onEvent: (Event) -> Void = { _ in }

    private let sound = AVSampleBufferAudioRenderer()
    private let clock = AVSampleBufferRenderSynchronizer()
    private let queue = DispatchQueue(label: "app.m3uloader.live", qos: .userInteractive)
    private lazy var session: URLSession = {
        let q = OperationQueue()
        q.underlyingQueue = queue
        q.maxConcurrentOperationCount = 1
        return URLSession(configuration: Fetch.configuration, delegate: self, delegateQueue: q)
    }()
    /// Counts channel changes, on the main queue, so that events of the channel before are ignored.
    private var turn = 0

    // Everything below belongs to `queue`.
    private struct Sample { let buffer: CMSampleBuffer; let end: Int64; var decode: Int64 = 0; var isKey = false; var interlaced = false }
    private enum Mode { case filling, running, stopped }
    private var mode = Mode.stopped
    private var generation = 0
    private var request: URLRequest?
    private var task: URLSessionDataTask?
    private var held = false
    private var timer: DispatchSourceTimer?
    private var stream = TransportStream()
    /// The first bytes of a connection, until it is clear what they are.
    private var head: [UInt8]? = []
    private var received = 0
    private var hasLength = false
    private var finished = false
    private var attempts = 0
    private var timeline = Timeline()
    private var tracks: [TransportStream.Track] = []
    private var picture: (track: TransportStream.Track, builder: PictureBuilder)?
    private var voice: (track: TransportStream.Track, builder: SoundBuilder)?
    private var pictures: [Sample] = []
    private var sounds: [Sample] = []
    private var pictureEnd: Int64 = 0
    private var soundEnd: Int64 = 0
    /// Where playing starts, or goes on after a wait.
    private var from: Int64?
    /// How much to have ready before starting.
    private var wanted: Int64 = 0
    private let halves = Deinterlacer()
    /// Whether interlaced pictures go straight to the screen. In the background an iPhone may not let us decode them.
    private var isDirect = false
    private var wantsDirect = false
    private var needsKey = true
    private var keyTime: Int64 = 0
    private var paused: Date?
    private var step: Int64 = 0
    private var described = ""
    private var failures = 0

    private static let second: Int64 = 90_000

    override init() {
        super.init()
        layer.videoGravity = .resizeAspect
        clock.addRenderer(layer)
        clock.addRenderer(sound)
    }

    // MARK: From the main queue

    var volume: Float { get { sound.volume } set { sound.volume = newValue } }
    var isMuted: Bool { get { sound.isMuted } set { sound.isMuted = newValue } }

    func start(_ request: URLRequest) {
        turn += 1
        queue.async { [turn] in
            self.clear()
            self.generation = turn
            self.request = request
            self.mode = .filling
            self.wanted = Self.second * 6 / 5
            self.connect()
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now(), repeating: .milliseconds(20), leeway: .milliseconds(5))
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            self.timer = t
        }
    }

    func stop() {
        turn += 1
        queue.async { [turn] in self.clear(); self.generation = turn }
    }

    func pause() { queue.async { if self.mode != .stopped, self.paused == nil { self.paused = Date(); self.clock.rate = 0 } } }

    func resume() {
        queue.async {
            guard let since = self.paused else { return }
            self.paused = nil
            // Left for a while: what was kept is old, and the server may have hung up.
            if -since.timeIntervalSinceNow > 20 || self.task == nil && !self.finished { return self.jumpToLive() }
            if self.mode == .running { self.clock.rate = 1 }
        }
    }

    /// iPhone: the app went to the background, or came back.
    func inBackground(_ yes: Bool) { queue.async { self.wantsDirect = yes } }

    func choose(sound id: Int) {
        queue.async {
            guard let t = self.tracks.first(where: { $0.id == id }), id != self.voice?.track.id else { return }
            self.listen(to: t)
            self.sound.flush()
            self.sounds = []
            self.emit(.tracks(self.tracks.filter { !$0.codec.isVideo }, chosen: id))
        }
    }

    // MARK: The connection

    private func connect() {
        guard let request else { return }
        stream.reset(); picture?.builder.reset(); voice?.builder.reset()
        head = []; received = 0; needsKey = true; held = false
        task = session.dataTask(with: request)
        task?.resume()
    }

    private func jumpToLive() {
        task?.cancel()
        pictures = []; sounds = []
        layer.flush(); sound.flush(); halves.reset()
        let now = max(time(clock.currentTime()), pictureEnd, soundEnd)
        pictureEnd = now; soundEnd = now; from = nil
        mode = .filling; wanted = Self.second * 6 / 5; attempts = 0
        emit(.waiting)
        connect()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard dataTask === task else { return completionHandler(.cancel) }
        if let p = Fetch.problem(response) {
            completionHandler(.cancel)
            task = nil
            // The channel before may still count as open for a moment, on logins that allow one at a time.
            return again(after: p.message, tries: 3)
        }
        hasLength = response.expectedContentLength > 0
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard dataTask === task else { return }
        received += data.count
        guard head != nil else { return stream.feed(data) }
        head! += data
        switch TransportStream.recognises(head!) {
        case true?:
            let first = Data(head!)
            head = nil
            stream.onTracks = { [weak self] in self?.found($0) }
            stream.onPacket = { [weak self] in self?.take($0, $1, $2, $3) }
            stream.feed(first)
        case false?:
            generation = -1
            dataTask.cancel()
            task = nil
            emit(.other, always: true)
        case nil: break
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard task === self.task else { return }
        self.task = nil
        if error == nil, hasLength, received > 0 { finished = true; return }
        if stream.scrambled, picture == nil || pictures.isEmpty && pictureEnd == 0 { return fail("This channel is encrypted, so it can't be played here.") }
        if received > 4_000_000 { attempts = 0 }
        let message = error.map { Fetch.problem($0).localizedDescription } ?? "The server closed the channel. It may be off the air, or the login may be in use on another device."
        let noHost = (error as? URLError)?.code == .cannotFindHost
        again(after: message, tries: noHost ? 2 : 5)
    }

    private func again(after message: String, tries: Int) {
        guard paused == nil else { return }
        attempts += 1
        guard attempts < tries else { return fail(message) }
        queue.asyncAfter(deadline: .now() + [0.3, 1, 2, 4][min(attempts, 4) - 1]) { [generation] in
            if generation == self.generation, self.task == nil, self.mode != .stopped { self.connect() }
        }
    }

    private func fail(_ message: String) { emit(.failed(message)); clear() }

    /// Back to nothing: no connection, no picture, no sound.
    private func clear() {
        timer?.cancel(); timer = nil
        task?.cancel(); task = nil
        mode = .stopped
        clock.setRate(0, time: .zero)
        layer.flushAndRemoveImage(); sound.flush(); halves.reset()
        stream = TransportStream(); timeline = Timeline(); tracks = []; picture = nil; voice = nil
        pictures = []; sounds = []; pictureEnd = 0; soundEnd = 0; from = nil
        finished = false; hasLength = false; attempts = 0; paused = nil; step = 0; described = ""; failures = 0
    }

    // MARK: Tracks and packets

    private func found(_ t: [TransportStream.Track]) {
        tracks = t
        if let v = t.first(where: { $0.codec.isVideo }) {
            guard v.codec != .mpeg2 else { return fail("This channel uses MPEG-2 video, which can't be played here.") }
            if picture?.track != v { picture = (v, PictureBuilder(hevc: v.codec == .hevc)); needsKey = true }
        } else { picture = nil }
        let voices = t.filter { !$0.codec.isVideo }
        if voice == nil || !voices.contains(voice!.track) {
            voice = nil
            if let a = voices.first(where: { $0.codec != .latm && $0.codec != .dts }) { listen(to: a) }
        }
        if picture == nil, voice == nil { return fail("This channel's format is not supported.") }
        emit(.tracks(voices, chosen: voice?.track.id))
    }

    private func listen(to t: TransportStream.Track) { voice = (t, SoundBuilder(t.codec)); soundEnd = 0; describe(force: true) }

    private func take(_ track: TransportStream.Track, _ bytes: [UInt8], _ pts: Int64?, _ dts: Int64?) {
        if track.id == picture?.track.id, let pts, let dts {
            let at = timeline.place(dts, .picture, expected: step > 0 ? lastDecode + step : nil)
            for p in picture!.builder.add(bytes, pts: at + pts - dts, dts: at) { show(p) }
        } else if track.id == voice?.track.id {
            let at = pts.map { timeline.place($0, .sound, expected: soundEnd > 0 ? soundEnd : nil) }
            guard let s = voice!.builder.add(bytes, pts: at) else { return }
            if picture == nil, from == nil { start(at: s.start) }
            soundEnd = s.end
            sounds.append(Sample(buffer: s.buffer, end: s.end))
        }
    }

    private func show(_ p: PictureBuilder.Picture) {
        if needsKey {
            guard p.isKey else { return }
            needsKey = false; keyTime = p.pts
        }
        // Pictures that lead up to the first one build on others we never had.
        guard p.pts >= keyTime, let buffer = Self.sample(p) else { return }
        if from == nil { start(at: p.pts) }
        // The time between pictures, once it has been the same three times: at a cut it can be anything.
        let since = p.dts - lastDecode
        steady = since == lastStep ? steady + 1 : 0
        if steady >= 2, since > 0 { step = since }
        lastStep = since; lastDecode = p.dts
        pictureEnd = max(pictureEnd, p.pts + max(step, 1800))
        pictures.append(Sample(buffer: buffer, end: p.pts, decode: p.dts, isKey: p.isKey, interlaced: p.interlaced))
        pictureCount += 1
        if pictureCount % 25 == 0 { describe(p) }
    }
    private var lastDecode: Int64 = 0
    private var lastStep: Int64 = 0
    private var steady = 0
    private var pictureCount = 0

    /// Shows the first picture at once, and holds it until there is enough to go on.
    private func start(at time: Int64) {
        from = time
        clock.setRate(0, time: CMTime(value: time, timescale: 90_000))
    }

    private func describe(_ p: PictureBuilder.Picture? = nil, force: Bool = false) {
        if let p {
            let size = CMVideoFormatDescriptionGetDimensions(p.format)
            let rate = step > 0 ? Int((Double(Self.second) / Double(step) * (p.interlaced ? 2 : 1)).rounded()) : 0
            shape = "\(size.height)\(p.interlaced ? "i" : "p")\(rate > 0 ? String(rate) : "")"
        }
        let words = [shape, picture?.track.codec.rawValue, voice?.track.codec.rawValue].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        if words != described, p != nil || force && !shape.isEmpty { described = words; emit(.details(words)) }
    }
    private var shape = ""

    // MARK: The clock

    private func tick() {
        guard mode != .stopped else { return }
        showPictures()
        while let s = sounds.first, sound.isReadyForMoreMediaData { sound.enqueue(s.buffer); sounds.removeFirst() }
        watchDecoders()
        guard paused == nil else { return holdBack(time(clock.currentTime())) }
        let end = picture == nil ? soundEnd : pictureEnd
        switch mode {
        case .filling:
            guard let from else { break }
            let ready = end - from
            // A sound track that is named but never comes must not keep the picture waiting for ever.
            let heard = voice == nil || soundEnd - from >= min(wanted, Self.second / 2) || ready > wanted + 3 * Self.second
            if ready >= wanted && heard || finished && ready > 0 {
                mode = .running
                clock.setRate(1, time: CMTime(value: from, timescale: 90_000))
                emit(.playing)
            }
            holdBack(from)
        case .running:
            let now = time(clock.currentTime())
            if end - now < Self.second / 20 {
                if finished { emit(.ended); return clear() }
                mode = .filling
                clock.rate = 0
                from = now
                wanted = 2 * Self.second
                emit(.waiting)
            }
            holdBack(now)
        case .stopped: break
        }
    }

    private func showPictures() {
        while let p = pictures.first, layer.isReadyForMoreMediaData {
            // Changing the way takes a picture that decoding can start from.
            if p.isKey { isDirect = wantsDirect }
            guard p.interlaced, !isDirect else { halves.reset(); layer.enqueue(p.buffer); pictures.removeFirst(); continue }
            // Decoded here one at a time, and only just before it is due: a decoded picture takes a hundred times the room.
            guard p.decode < max(time(clock.currentTime()), from ?? 0) + Self.second / 2 else { return }
            pictures.removeFirst()
            if let whole = halves.add(p.buffer, isKey: p.isKey) { whole.forEach { layer.enqueue($0) } } else { failures += 1 }
            return
        }
    }

    /// Stops reading while plenty is waiting, as a recording comes faster than it plays.
    private func holdBack(_ now: Int64) {
        let ahead = max(pictureEnd, soundEnd) - now
        if !held, ahead > 30 * Self.second { task?.suspend(); held = true } else if held, ahead < 15 * Self.second { task?.resume(); held = false }
    }

    private func watchDecoders() {
        var broken = layer.status == .failed
        #if os(iOS)
        if layer.requiresFlushToResumeDecoding { broken = true }
        #endif
        if broken {
            failures += 1
            layer.flush(); halves.reset(); needsKey = true; pictures = []
        }
        if failures > 20 { return fail("This device can't play the channel's picture.") }
        if sound.status == .failed { sound.flush() }
    }

    private func time(_ t: CMTime) -> Int64 { t.isNumeric ? CMTimeConvertScale(t, timescale: 90_000, method: .default).value : 0 }

    private func emit(_ e: Event, always: Bool = false) {
        let turn = always ? nil : generation
        DispatchQueue.main.async { if turn == nil || turn == self.turn { self.onEvent(e) } }
    }

    private static func sample(_ p: PictureBuilder.Picture) -> CMSampleBuffer? {
        guard let block = CMBlockBuffer.make(p.bytes) else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: p.pts, timescale: 90_000), decodeTimeStamp: CMTime(value: p.dts, timescale: 90_000))
        var size = p.bytes.count, out: CMSampleBuffer?
        CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: p.format, sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &out)
        if let out, !p.isKey, let a = CMSampleBufferGetSampleAttachmentsArray(out, createIfNecessary: true) as? [NSMutableDictionary] {
            a.first?[kCMSampleAttachmentKey_NotSync] = true
        }
        return out
    }
}

/// Puts each track's own times, which jump and wrap round, on one line that only goes forward.
struct Timeline {
    enum Kind: Int { case picture, sound }
    private var shift: [Int64?] = [nil, nil]
    private var last: [Int64?] = [nil, nil]
    private static let second: Int64 = 90_000

    /// `expected` is where the track should go on, if known better than "just after its last time".
    mutating func place(_ time: Int64, _ kind: Kind, expected: Int64?) -> Int64 {
        let me = kind.rawValue, other = 1 - me
        if let s = shift[me], let l = last[me] {
            let next = expected ?? l + 1800
            if time + s < l - Self.second || time + s > l + 5 * Self.second {
                // A jump. If the other track has made it already, keep in step with that one.
                if let o = shift[other], o != s, abs(time + o - next) < 2 * Self.second { shift[me] = o } else { shift[me] = next - time }
            }
        } else if let o = shift[other], let l = last[other], abs(time + o - l) < 10 * Self.second {
            shift[me] = o
        } else {
            // Well above nought: the sound may start before the picture.
            shift[me] = (last[other] ?? 20 * Self.second) - time
        }
        last[me] = time + shift[me]!
        return last[me]!
    }
}
