import AVKit
import SwiftUI

#if os(macOS)
typealias PlatformView = NSView
typealias PlatformViewRepresentable = NSViewRepresentable
#else
typealias PlatformView = UIView
typealias PlatformViewRepresentable = UIViewRepresentable
#endif

/// The one place the picture is drawn. It moves between the big player and the small one, so the stream is
/// never opened twice: many logins allow one connection.
final class VideoSurface: PlatformView {
    enum Kind { case live, film }
    let live: AVSampleBufferDisplayLayer
    let film: AVPlayerLayer
    /// The places on screen that can show it, the newest last.
    fileprivate var homes: [Home] = []
    fileprivate struct Home { weak var holder: VideoView.Holder? }

    init(live: AVSampleBufferDisplayLayer, player: AVPlayer) {
        self.live = live
        film = AVPlayerLayer(player: player)
        super.init(frame: CGRect(x: 0, y: 0, width: 640, height: 360))
        #if os(macOS)
        wantsLayer = true
        let root = layer!
        #else
        let root = layer
        isUserInteractionEnabled = false
        #endif
        root.backgroundColor = CGColor(gray: 0, alpha: 1)
        for l in [live, film] as [CALayer] { l.frame = bounds; root.addSublayer(l) }
        show(.live)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ kind: Kind) { live.isHidden = kind != .live; film.isHidden = kind != .film }

    private func fit() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        live.frame = bounds; film.frame = bounds
        CATransaction.commit()
    }
    #if os(macOS)
    override func layout() { super.layout(); fit() }
    #else
    override func layoutSubviews() { super.layoutSubviews(); fit() }
    #endif
}

/// Shows the surface wherever it is put last. When that place goes away, the one before it gets the surface back.
struct VideoView: PlatformViewRepresentable {
    let surface: VideoSurface

    final class Holder: PlatformView {
        weak var surface: VideoSurface?
        private func moved() {
            guard let surface else { return }
            surface.homes.removeAll { $0.holder == nil || $0.holder === self }
            if window != nil { surface.homes.append(.init(holder: self)); adopt() } else if surface.superview === self { surface.homes.last?.holder?.adopt() }
        }
        private func adopt() {
            guard let surface, surface.superview !== self else { return }
            surface.frame = bounds
            #if os(macOS)
            surface.autoresizingMask = [.width, .height]
            #else
            surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            #endif
            addSubview(surface)
        }
        #if os(macOS)
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); moved() }
        #else
        override func didMoveToWindow() { super.didMoveToWindow(); moved() }
        #endif
    }

    private func make() -> Holder { let h = Holder(); h.surface = surface; return h }
    #if os(macOS)
    func makeNSView(context: Context) -> Holder { make() }
    func updateNSView(_ view: Holder, context: Context) {}
    #else
    func makeUIView(context: Context) -> Holder { make() }
    func updateUIView(_ view: Holder, context: Context) {}
    #endif
}

#if os(macOS)
/// Picture in picture on the Mac: a small window of our own that stays above the others. Apple's never becomes
/// possible there for a live stream (AVSampleBufferDisplayLayer), only for films and HLS.
@MainActor
final class PictureInPicture {
    var onChange: (Bool) -> Void = { _ in }
    var onPlay: (Bool) -> Void = { _ in }
    var isPaused: () -> Bool = { false }
    var onReturn: () -> Void = {}
    /// The small window was closed: nobody is watching any more.
    var onStop: () -> Void = {}

    static let isSupported = true
    private let surface: VideoSurface
    private(set) var window: SmallWindow?

    init(_ surface: VideoSurface) { self.surface = surface }

    func use(_ kind: VideoSurface.Kind) {}
    func refresh() { window?.show(paused: isPaused()) }
    func toggle() { if window == nil { open() } else { goBack() } }

    func stop() {
        guard let w = window else { return }
        window = nil
        w.letGo()
        onChange(false)
    }

    private func open() {
        let w = SmallWindow(surface)
        w.onPause = { [weak self] in if let self { self.onPlay(self.isPaused()) } }
        w.onReturn = { [weak self] in self?.goBack() }
        w.onStop = { [weak self] in self?.stop(); self?.onStop() }
        window = w
        refresh()
        w.orderFrontRegardless()
        onChange(true)
    }

    private func goBack() {
        stop()
        onReturn()
        NSApp.activate(ignoringOtherApps: true)
        guard let main = NSApp.windows.first(where: \.canBecomeMain) else { return }
        if main.isMiniaturized { main.deminiaturize(nil) }
        main.makeKeyAndOrderFront(nil)
    }
}

/// Only the picture, movable and resizable from anywhere, with three buttons while the pointer is over it.
final class SmallWindow: NSPanel {
    var onPause: () -> Void = {}
    var onReturn: () -> Void = {}
    var onStop: () -> Void = {}
    private let holder = VideoView.Holder()
    private let bar = NSVisualEffectView()
    private let pause = NSButton()

    private final class Root: NSView {
        var onHover: (Bool) -> Void = { _ in }
        override var mouseDownCanMoveWindow: Bool { true }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }
        override func mouseEntered(with event: NSEvent) { onHover(true) }
        override func mouseExited(with event: NSEvent) { onHover(false) }
    }

    init(_ surface: VideoSurface) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 480, height: 270), styleMask: [.titled, .resizable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "M3U Loader, small picture"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { standardWindowButton(b)?.isHidden = true }
        isReleasedWhenClosed = false
        isFloatingPanel = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        backgroundColor = .black
        contentAspectRatio = NSSize(width: 16, height: 9)
        contentMinSize = NSSize(width: 240, height: 135)

        let root = Root(frame: contentLayoutRect)
        root.wantsLayer = true
        contentView = root
        holder.frame = root.bounds
        holder.autoresizingMask = [.width, .height]
        holder.surface = surface
        root.addSubview(holder)

        let buttons = NSStackView(views: [button("Stop", "xmark", #selector(stop)), pause, button("Back to M3U Loader", "pip.exit", #selector(goBack))])
        buttons.spacing = 22
        buttons.edgeInsets = NSEdgeInsets(top: 8, left: 18, bottom: 8, right: 18)
        pause.target = self
        pause.action = #selector(turn)
        style(pause)
        bar.material = .hudWindow
        bar.blendingMode = .withinWindow
        bar.state = .active
        bar.wantsLayer = true
        bar.layer?.cornerRadius = 12
        bar.alphaValue = 0
        for v in [bar, buttons] { v.translatesAutoresizingMaskIntoConstraints = false }
        bar.addSubview(buttons)
        root.addSubview(bar)
        NSLayoutConstraint.activate([
            buttons.topAnchor.constraint(equalTo: bar.topAnchor), buttons.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            buttons.leadingAnchor.constraint(equalTo: bar.leadingAnchor), buttons.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            bar.centerXAnchor.constraint(equalTo: root.centerXAnchor), bar.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
        ])
        root.onHover = { [weak self] in self?.bar.animator().alphaValue = $0 ? 1 : 0 }

        let name = "small picture"
        if !setFrameUsingName(name), let s = NSScreen.main?.visibleFrame { setFrameOrigin(NSPoint(x: s.maxX - frame.width - 20, y: s.minY + 20)) }
        setFrameAutosaveName(name)
    }

    func show(paused: Bool) {
        pause.image = NSImage(systemSymbolName: paused ? "play.fill" : "pause.fill", accessibilityDescription: paused ? "Play" : "Pause")
        pause.toolTip = paused ? "Play" : "Pause"
    }

    /// Gives the picture back to the main window.
    func letGo() { holder.removeFromSuperview(); close() }

    private func button(_ name: String, _ image: String, _ action: Selector) -> NSButton {
        let b = NSButton()
        b.image = NSImage(systemSymbolName: image, accessibilityDescription: name)
        b.toolTip = name
        b.target = self
        b.action = action
        style(b)
        return b
    }

    private func style(_ b: NSButton) {
        b.isBordered = false
        b.contentTintColor = .white
        b.symbolConfiguration = .init(pointSize: 15, weight: .semibold)
        b.setButtonType(.momentaryChange)
    }

    @objc private func turn() { onPause() }
    @objc private func goBack() { onReturn() }
    @objc private func stop() { onStop() }
}
#else
/// Picture in picture, for both kinds of playing.
@MainActor
final class PictureInPicture: NSObject, AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate {
    var onChange: (Bool) -> Void = { _ in }
    var onPlay: (Bool) -> Void = { _ in }
    var isPaused: () -> Bool = { false }
    /// Brings the app's own player back when the small window is closed with its "return" button.
    var onReturn: () -> Void = {}

    private var controllers: [VideoSurface.Kind: AVPictureInPictureController] = [:]
    private var kind = VideoSurface.Kind.live
    private(set) var isActive = false

    static var isSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    init(_ surface: VideoSurface) {
        super.init()
        guard Self.isSupported else { return }
        controllers[.live] = AVPictureInPictureController(contentSource: .init(sampleBufferDisplayLayer: surface.live, playbackDelegate: self))
        controllers[.film] = AVPictureInPictureController(playerLayer: surface.film)
        for c in controllers.values { c.delegate = self }
        use(.live)
    }

    /// Follows the kind of stream being played.
    func use(_ kind: VideoSurface.Kind) {
        self.kind = kind
        // Leaving the app shrinks the video into the corner by itself.
        for (k, c) in controllers { c.canStartPictureInPictureAutomaticallyFromInline = k == kind }
    }

    func toggle() {
        guard let c = controllers[kind] else { return }
        if c.isPictureInPictureActive { c.stopPictureInPicture() } else { c.startPictureInPicture() }
    }
    func stop() { controllers.values.forEach { if $0.isPictureInPictureActive { $0.stopPictureInPicture() } } }
    func refresh() { controllers[.live]?.invalidatePlaybackState() }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ c: AVPictureInPictureController) { Task { @MainActor in self.isActive = true; self.onChange(true) } }
    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) { Task { @MainActor in self.isActive = false; self.onChange(false) } }
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void) {
        Task { @MainActor in self.onReturn(); done(true) }
    }

    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, setPlaying playing: Bool) { Task { @MainActor in self.onPlay(playing) } }
    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ c: AVPictureInPictureController) -> CMTimeRange { CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity) }
    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ c: AVPictureInPictureController) -> Bool { MainActor.assumeIsolated { isPaused() } }
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, didTransitionToRenderSize size: CMVideoDimensions) {}
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, skipByInterval interval: CMTime, completion: @escaping () -> Void) { completion() }
}
#endif
