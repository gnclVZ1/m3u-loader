import ImageIO
import SwiftUI

enum Theme {
    static let background = Color(red: 0.027, green: 0.020, blue: 0.059)
    static let surface = Color(red: 0.075, green: 0.059, blue: 0.141)
    static let raised = Color(red: 0.122, green: 0.094, blue: 0.220)
    static let text = Color(red: 0.941, green: 0.965, blue: 1)
    static let dim = Color(red: 0.616, green: 0.592, blue: 0.761)
    static let accent = Color(red: 0, green: 0.898, blue: 1)
    static let live = Color(red: 1, green: 0.165, blue: 0.541)
}

/// The dark, faintly gridded background behind every screen.
struct Backdrop: View {
    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                Gradient(colors: [Color(red: 0.02, green: 0.11, blue: 0.17), Theme.background, Color(red: 0.17, green: 0.04, blue: 0.14)]),
                startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)))
            var grid = Path()
            for x in stride(from: 0, to: size.width, by: 40) { grid.move(to: CGPoint(x: x, y: 0)); grid.addLine(to: CGPoint(x: x, y: size.height)) }
            for y in stride(from: 0, to: size.height, by: 40) { grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: size.width, y: y)) }
            context.stroke(grid, with: .color(Theme.accent.opacity(0.05)), lineWidth: 1)
        }
        .ignoresSafeArea()
    }
}

/// Channel logos, made small before they are kept: some are huge, and a list shows hundreds.
actor Logos {
    static let shared = Logos()
    private let kept = NSCache<NSString, CGImage>()
    private var failed: Set<String> = []
    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.urlCache = URLCache(memoryCapacity: 4 << 20, diskCapacity: 100 << 20)
        c.httpMaximumConnectionsPerHost = 4
        c.timeoutIntervalForRequest = 15
        return URLSession(configuration: c)
    }()

    func image(_ address: String?) async -> CGImage? {
        guard let address, !failed.contains(address) else { return nil }
        if let i = kept.object(forKey: address as NSString) { return i }
        guard let url = address.webAddress, let (data, _) = try? await session.data(from: url) else { return nil }
        let size = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 180, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let small = CGImageSourceCreateThumbnailAtIndex(source, 0, size) else { failed.insert(address); return nil }
        kept.setObject(small, forKey: address as NSString)
        return small
    }
}

struct Logo: View {
    let channel: Channel
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(Theme.raised.opacity(0.7))
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit().padding(3)
            } else {
                Text(channel.name.split { !$0.isLetter && !$0.isNumber }.prefix(2).compactMap { $0.first.map(String.init) }.joined().uppercased())
                    .font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.dim)
            }
        }
        .frame(width: 52, height: 32)
        .task(id: channel.logo) { image = nil; image = await Logos.shared.image(channel.logo) }
        .accessibilityHidden(true)
    }
}
