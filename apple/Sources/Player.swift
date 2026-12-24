import AVFoundation
import Combine
import MediaPlayer
import SwiftUI

/// What is playing, for every screen: opens a channel, keeps it going and says what is wrong when it can't.
@MainActor
final class Player: ObservableObject {
    enum Phase: Equatable { case idle, opening, playing, waiting, paused, failed(String) }

    @Published private(set) var channel: Channel?
    @Published private(set) var phase = Phase.idle
    @Published private(set) var details = ""
    @Published private(set) var sounds: [TransportStream.Track] = []
    @Published private(set) var sound: Int?
    @Published private(set) var inPicture = false
    @Published var volume = UserDefaults.standard.object(forKey: "volume") as? Double ?? 1 { didSet { loud(); UserDefaults.standard.set(volume, forKey: "volume") } }
    @Published var isMuted = false { didSet { loud() } }
    /// iPhone: the big player is open.
    @Published var isExpanded = false

    let surface: VideoSurface
    private(set) var picture: PictureInPicture
    var onPlay: (Channel) -> Void = { _ in }

    private let live = LivePlayer()
    private let film = AVPlayer()
    private var usesFilm = false
    /// The list the channel was picked from.
    private(set) var siblings: [Channel] = []
    private var tries = 0
    private var opening: Task<Void, Never>?
    private var watching: Set<AnyCancellable> = []
    private var always: Set<AnyCancellable> = []

    init() {
        surface = VideoSurface(live: live.layer, player: film)
        picture = PictureInPicture(surface)
        live.onEvent = { [weak self] in self?.happened($0) }
        picture.onChange = { [weak self] in self?.inPicture = $0 }
        picture.onPlay = { [weak self] in self?.setPlaying($0) }
        picture.isPaused = { [weak self] in self?.phase == .paused }
        picture.onReturn = { [weak self] in self?.isExpanded = true }
        #if os(macOS)
        picture.onStop = { [weak self] in self?.stop() }
        #endif
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification).receive(on: DispatchQueue.main).sink { [weak self] n in
            // A phone call: pause, and go on after it.
            guard let self, let kind = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init) else { return }
            if kind == .began { self.setPlaying(false) } else { self.setPlaying(true) }
        }.store(in: &always)
        for (name, away) in [(UIApplication.didEnterBackgroundNotification, true), (UIApplication.willEnterForegroundNotification, false)] {
            NotificationCenter.default.publisher(for: name).sink { [weak self] _ in self?.live.inBackground(away) }.store(in: &always)
        }
        #endif
        let remote = MPRemoteCommandCenter.shared()
        remote.playCommand.addTarget { [weak self] _ in self?.setPlaying(true); return .success }
        remote.pauseCommand.addTarget { [weak self] _ in self?.setPlaying(false); return .success }
        remote.togglePlayPauseCommand.addTarget { [weak self] _ in self?.togglePause(); return .success }
        remote.nextTrackCommand.addTarget { [weak self] _ in self?.move(1); return .success }
        remote.previousTrackCommand.addTarget { [weak self] _ in self?.move(-1); return .success }
    }

    // MARK: Choosing

    /// Plays a channel; next and previous then follow the list it was picked from.
    func play(_ channel: Channel, among list: [Channel], isPassing: Bool = false) {
        siblings = list
        if channel.id == self.channel?.id, phase != .idle {
            if case .failed = phase { open() } else if phase == .paused { setPlaying(true) }
            return
        }
        self.channel = channel
        opening?.cancel()
        guard isPassing else { onPlay(channel); return open() }
        // On the way to another channel perhaps: wait and see, so that ten quick steps are not ten connections.
        close(); phase = .opening
        opening = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            if !Task.isCancelled, let self { self.onPlay(channel); self.open() }
        }
    }

    func move(_ by: Int) {
        guard let channel, !siblings.isEmpty else { return }
        let at = siblings.firstIndex { $0.id == channel.id } ?? 0
        play(siblings[(at + by + siblings.count) % siblings.count], among: siblings, isPassing: true)
    }

    func open() {
        guard let channel else { return }
        close()
        tries = 0
        guard let url = channel.address.webAddress else { phase = .failed("This channel's address is not valid."); return }
        phase = .opening
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [MPMediaItemPropertyTitle: channel.name, MPNowPlayingInfoPropertyIsLiveStream: true]
        // A playlist of pieces (HLS) and ordinary video files are for the system's player. The rest is looked at first.
        if ["m3u8", "mp4", "m4v", "mov", "mp3", "m4a", "aac"].contains(url.pathExtension.lowercased()) { openFilm(url) } else {
            use(film: false)
            var request = URLRequest(url: url)
            if let a = channel.userAgent { request.setValue(a, forHTTPHeaderField: "User-Agent") }
            if let r = channel.referrer { request.setValue(r, forHTTPHeaderField: "Referer") }
            live.start(request)
        }
    }

    func stop() { opening?.cancel(); picture.stop(); close(); channel = nil; phase = .idle; isExpanded = false; MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }

    private func close() {
        watching = []
        live.stop()
        film.replaceCurrentItem(with: nil)
        details = ""; sounds = []; sound = nil
    }

    // MARK: Playing

    func togglePause() { setPlaying(phase == .paused) }

    func setPlaying(_ on: Bool) {
        if on {
            guard phase == .paused else { return }
            phase = .playing
            if usesFilm { film.play() } else { live.resume() }
        } else {
            guard phase == .playing || phase == .waiting else { return }
            phase = .paused
            if usesFilm { film.pause() } else { live.pause() }
        }
        picture.refresh()
    }

    func choose(sound id: Int) { live.choose(sound: id) }

    private func loud() {
        live.volume = Float(volume); live.isMuted = isMuted
        film.volume = Float(volume); film.isMuted = isMuted
    }

    private func use(film: Bool) {
        usesFilm = film
        surface.show(film ? .film : .live)
        picture.use(film ? .film : .live)
        loud()
    }

    private func happened(_ e: LivePlayer.Event) {
        switch e {
        case .tracks(let t, let chosen): sounds = t; sound = chosen
        case .details(let d): details = d
        case .playing: if phase != .paused { phase = .playing }; picture.refresh()
        case .waiting: if phase != .paused { phase = .waiting }
        case .ended: phase = .idle
        case .failed(let m): phase = .failed(m)
        case .other: if let url = channel?.address.webAddress { openFilm(url) }
        }
    }

    private func openFilm(_ url: URL) {
        watching = []
        use(film: true)
        var options: [String: Any] = [AVURLAssetHTTPUserAgentKey: channel?.userAgent ?? Fetch.agent]
        if let r = channel?.referrer { options["AVURLAssetHTTPHeaderFieldsKey"] = ["Referer": r] }
        let item = AVPlayerItem(asset: AVURLAsset(url: url, options: options))
        item.publisher(for: \.status).receive(on: DispatchQueue.main).sink { [weak self] in if $0 == .failed { self?.filmFailed(item.error, url) } }.store(in: &watching)
        film.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main).sink { [weak self] s in
            guard let self, self.film.currentItem === item, item.status == .readyToPlay else { return }
            switch s {
            case .playing: self.phase = .playing; self.tries = 0
            case .waitingToPlayAtSpecifiedRate: self.phase = .waiting
            default: self.phase = .paused
            }
        }.store(in: &watching)
        item.publisher(for: \.presentationSize).receive(on: DispatchQueue.main).sink { [weak self] in if $0.height > 0 { self?.details = "\(Int($0.height))p" } }.store(in: &watching)
        let center = NotificationCenter.default
        center.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification, object: item).receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.filmFailed($0.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error, url) }.store(in: &watching)
        center.publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: item).receive(on: DispatchQueue.main).sink { [weak self] _ in self?.phase = .idle }.store(in: &watching)
        film.replaceCurrentItem(with: item)
        film.play()
    }

    private func filmFailed(_ error: Error?, _ url: URL) {
        let e = error as NSError?
        let network = e?.domain == NSURLErrorDomain
        if network || e?.code == AVError.serverIncorrectlyConfigured.rawValue, tries < 2 {
            tries += 1
            phase = .waiting
            Task { [tries, id = channel?.id] in
                try? await Task.sleep(nanoseconds: UInt64(tries) * 1_500_000_000)
                if id == channel?.id, usesFilm { openFilm(url) }
            }
            return
        }
        phase = .failed(network ? Fetch.problem(URLError(URLError.Code(rawValue: e!.code))).localizedDescription : "This channel's format is not supported, or it is off the air.")
    }
}
