import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

@MainActor
private final class RemoteImageCache {
    static let shared = RemoteImageCache()
    private let cache = NSCache<NSString, NSImage>()
    private let blurredCache = NSCache<NSString, NSImage>()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    init() {
        cache.countLimit = 450
        blurredCache.countLimit = 40
    }

    func image(for urlString: String) -> NSImage? {
        cache.object(forKey: urlString as NSString)
    }

    func store(_ image: NSImage, for urlString: String) {
        cache.setObject(image, forKey: urlString as NSString)
    }

    /// Pre-computes a GPU-accelerated Gaussian-blurred NSImage ONCE and caches it,
    /// eliminating expensive live SwiftUI `.blur()` passes during modal open/close animations.
    func blurredImage(from source: NSImage, key: String, radius: Float = 16) -> NSImage {
        let cacheKey = "\(key)@blur\(Int(radius))" as NSString
        if let hit = blurredCache.object(forKey: cacheKey) {
            return hit
        }
        guard let tiff = source.tiffRepresentation,
              let ciInput = CIImage(data: tiff) else {
            return source
        }
        // Downscale before blur for speed & silky-smooth halo
        let maxSide: CGFloat = 420
        let extent = ciInput.extent
        let scale = min(1.0, maxSide / max(extent.width, extent.height, 1))
        let scaled = ciInput.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let clamped = scaled.clampedToExtent()

        let blur = CIFilter.gaussianBlur()
        blur.inputImage = clamped
        blur.radius = Float(Double(radius) * Double(scale))

        let sat = CIFilter.colorControls()
        sat.inputImage = blur.outputImage?.cropped(to: scaled.extent)
        sat.saturation = 1.24

        guard let output = sat.outputImage,
              let cgImage = ciContext.createCGImage(output, from: scaled.extent) else {
            return source
        }
        let result = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        blurredCache.setObject(result, forKey: cacheKey)
        return result
    }
}

/// Renders a pre-blurred poster/backdrop image at a locked 120fps (zero per-frame blur shader cost).
struct PreBlurredArtworkView: View {
    let primaryURL: String?
    let fallbackURL: String?
    let palette: PaletteSeed
    var radius: Float = 16

    @State private var blurred: NSImage?

    var body: some View {
        Color.clear
            .overlay {
                if let display = blurred ?? immediateBlurred {
                    Image(nsImage: display)
                        .resizable()
                        .scaledToFill()
                } else {
                    LinearGradient(
                        colors: [Color(hex: palette.primaryHex), Color(hex: palette.secondaryHex)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                }
            }
            .clipped()
            .task(id: "\(primaryURL ?? "")|\(fallbackURL ?? "")") {
                if let hit = immediateBlurred {
                    blurred = hit
                    return
                }
                for candidate in [primaryURL, fallbackURL].compactMap({ $0 }) where !candidate.isEmpty {
                    if let cached = RemoteImageCache.shared.image(for: candidate) {
                        blurred = RemoteImageCache.shared.blurredImage(from: cached, key: candidate, radius: radius)
                        return
                    }
                    if let fetched = await RemoteImageFetcher.fetch(from: candidate) {
                        guard !Task.isCancelled else { return }
                        blurred = RemoteImageCache.shared.blurredImage(from: fetched, key: candidate, radius: radius)
                        return
                    }
                }
            }
    }

    private var immediateBlurred: NSImage? {
        for candidate in [primaryURL, fallbackURL].compactMap({ $0 }) where !candidate.isEmpty {
            if let cached = RemoteImageCache.shared.image(for: candidate) {
                return RemoteImageCache.shared.blurredImage(from: cached, key: candidate, radius: radius)
            }
        }
        return nil
    }
}

private enum RemoteImageFetcher {
    static func fetch(from raw: String) async -> NSImage? {
        guard let url = URL(string: raw) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 25
        let host = (url.host ?? "").lowercased()
        if host.contains("doubanio.com") || host.contains("douban.com") {
            req.setValue("https://movie.douban.com/", forHTTPHeaderField: "Referer")
            req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        }
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              (response as? HTTPURLResponse).map({ (200..<400).contains($0.statusCode) }) ?? true,
              let image = NSImage(data: data) else {
            return nil
        }
        await MainActor.run {
            RemoteImageCache.shared.store(image, for: raw)
        }
        return image
    }
}

/// Fetches remote poster images with smart headers (fixes Douban `doubanio.com` HTTP 418 hotlink protection)
/// and in-memory caching for snappy scrolling across hundreds of posters.
struct CachedPosterImage: View {
    let urlString: String
    var fallbackURLString: String? = nil
    @State private var loadedImage: NSImage?

    var body: some View {
        Group {
            if let display = loadedImage ?? immediateCachedImage {
                Image(nsImage: display)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity.animation(.easeOut(duration: 0.22)))
            } else {
                Color.clear
            }
        }
        .task(id: urlString) {
            if let cached = RemoteImageCache.shared.image(for: urlString) {
                loadedImage = cached
                return
            }
            if let fb = fallbackURLString, let fbCached = RemoteImageCache.shared.image(for: fb) {
                loadedImage = fbCached
            }
            if let fetched = await fetchImage(from: urlString) {
                guard !Task.isCancelled else { return }
                loadedImage = fetched
            } else if let fb = fallbackURLString, fb != urlString, let fetchedFB = await fetchImage(from: fb) {
                guard !Task.isCancelled else { return }
                loadedImage = fetchedFB
            }
        }
    }

    private var immediateCachedImage: NSImage? {
        if let hit = RemoteImageCache.shared.image(for: urlString) {
            return hit
        }
        if let fb = fallbackURLString {
            return RemoteImageCache.shared.image(for: fb)
        }
        return nil
    }

    private func fetchImage(from raw: String) async -> NSImage? {
        guard let url = URL(string: raw) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 25
        let host = (url.host ?? "").lowercased()
        if host.contains("doubanio.com") || host.contains("douban.com") {
            req.setValue("https://movie.douban.com/", forHTTPHeaderField: "Referer")
            req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        }
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              (response as? HTTPURLResponse).map({ (200..<400).contains($0.statusCode) }) ?? true,
              let image = NSImage(data: data) else {
            return nil
        }
        RemoteImageCache.shared.store(image, for: raw)
        return image
    }
}

enum LightsOutMotion {
    /// Default critically damped spring for tabs, sheets, and layout reveals (no jitter, silky settle)
    static let fluid = Animation.spring(response: 0.36, dampingFraction: 0.88)
    /// Slightly livelier spring for small interactive elements (pills, hover lift, press release)
    static let crisp = Animation.spring(response: 0.28, dampingFraction: 0.82)
    /// Gentle press-down feedback responding on pointer-down
    static let press = Animation.spring(response: 0.20, dampingFraction: 0.78)
    /// Unhurried Apple TV+ cinema cross-dissolve
    static let cinemaFade = Animation.easeInOut(duration: 0.65)
}

/// Immediate tactile press feedback button style (no click delay).
struct PressScaleButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.96

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1.0)
            .brightness(configuration.isPressed ? -0.02 : 0.0)
            .animation(LightsOutMotion.press, value: configuration.isPressed)
    }
}

enum LightsOutTheme {
    /// Warm cinema amber accent (echoes dimming warm light in "关灯")
    static let accent = Color(red: 0.96, green: 0.62, blue: 0.14)
    static let accentBright = Color(red: 1.0, green: 0.74, blue: 0.30)

    static func canvas(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.035, green: 0.043, blue: 0.067)
            : Color(red: 0.953, green: 0.957, blue: 0.969)
    }

    static func elevatedCard(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.095, green: 0.110, blue: 0.155).opacity(0.86)
            : Color.white.opacity(0.92)
    }

    static func subtleCard(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.06)
            : Color.black.opacity(0.04)
    }

    static func cardBorder(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.11)
            : Color.black.opacity(0.07)
    }

    static func primaryText(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.95) : Color(red: 0.09, green: 0.10, blue: 0.14)
    }

    static func secondaryText(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.62) : Color(red: 0.35, green: 0.38, blue: 0.45)
    }

    static func tertiaryText(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.42) : Color(red: 0.52, green: 0.55, blue: 0.62)
    }

    static func heroFade(for scheme: ColorScheme) -> LinearGradient {
        let base = canvas(for: scheme)
        return LinearGradient(
            stops: [
                .init(color: base.opacity(0.0), location: 0.0),
                .init(color: base.opacity(0.32), location: 0.48),
                .init(color: base.opacity(0.88), location: 0.82),
                .init(color: base, location: 1.0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    static func accentGradient() -> LinearGradient {
        LinearGradient(
            colors: [accentBright, Color(red: 0.92, green: 0.46, blue: 0.12)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r, g, b: UInt64
        switch cleaned.count {
        case 6:
            (r, g, b) = ((int >> 16) & 0xFF, (int >> 8) & 0xFF, int & 0xFF)
        default:
            (r, g, b) = (26, 36, 56)
        }
        self.init(
            red: Double(r) / 255.0,
            green: Double(g) / 255.0,
            blue: Double(b) / 255.0
        )
    }

    init(argbHex: UInt32) {
        let r = Double((argbHex >> 16) & 0xFF) / 255.0
        let g = Double((argbHex >> 8) & 0xFF) / 255.0
        let b = Double(argbHex & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}

struct QualityBadge: View {
    let text: String
    var prominent: Bool = false
    var onDarkPhoto: Bool = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
            .tracking(0.3)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .foregroundStyle(foreground)
            .background(background, in: .capsule)
            .overlay(
                Capsule().strokeBorder(border, lineWidth: 0.6)
            )
    }

    private var isGold: Bool {
        prominent || text == "4K" || text == "杜比" || text == "原画" || text == "原画直链"
    }

    private var foreground: Color {
        if isGold {
            return LightsOutTheme.accentBright
        }
        if onDarkPhoto {
            return .white.opacity(0.96)
        }
        return scheme == .dark ? .white.opacity(0.86) : Color(red: 0.18, green: 0.21, blue: 0.28)
    }

    private var background: Color {
        if onDarkPhoto {
            return Color.black.opacity(0.50)
        }
        if isGold {
            return LightsOutTheme.accent.opacity(scheme == .dark ? 0.22 : 0.15)
        }
        return scheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.06)
    }

    private var border: Color {
        if isGold {
            return LightsOutTheme.accent.opacity(onDarkPhoto ? 0.65 : 0.45)
        }
        if onDarkPhoto {
            return Color.white.opacity(0.24)
        }
        return scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08)
    }
}

struct PosterArtworkView: View {
    let urlString: String?
    var fallbackURLString: String? = nil
    let title: String
    let subtitle: String?
    let palette: PaletteSeed
    var isBackdrop: Bool = false

    var body: some View {
        Color.clear
            .overlay {
                ZStack {
                    proceduralArt
                    if let urlString, !urlString.isEmpty {
                        CachedPosterImage(urlString: urlString, fallbackURLString: fallbackURLString)
                    } else if let fallbackURLString, !fallbackURLString.isEmpty {
                        CachedPosterImage(urlString: fallbackURLString)
                    }
                }
            }
            .clipped()
    }

    private var proceduralArt: some View {
        let primary = Color(hex: palette.primaryHex)
        let secondary = Color(hex: palette.secondaryHex)
        let accent = Color(hex: palette.accentHex)

        return ZStack {
            LinearGradient(
                colors: [primary, secondary],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // Ambient projector radial glow
            RadialGradient(
                colors: [accent.opacity(isBackdrop ? 0.42 : 0.46), accent.opacity(0.0)],
                center: isBackdrop ? UnitPoint(x: 0.72, y: 0.34) : UnitPoint(x: 0.28, y: 0.26),
                startRadius: 8,
                endRadius: isBackdrop ? 460 : 210
            )

            // Secondary cool light sheen
            RadialGradient(
                colors: [Color.white.opacity(0.16), .clear],
                center: isBackdrop ? UnitPoint(x: 0.18, y: 0.85) : UnitPoint(x: 0.82, y: 0.82),
                startRadius: 10,
                endRadius: isBackdrop ? 320 : 140
            )

            // Subtle cinema light streaks
            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height
                Path { path in
                    path.move(to: CGPoint(x: w * 0.12, y: 0))
                    path.addLine(to: CGPoint(x: w * 0.48, y: 0))
                    path.addLine(to: CGPoint(x: w * 0.94, y: h))
                    path.addLine(to: CGPoint(x: w * 0.46, y: h))
                    path.closeSubpath()
                }
                .fill(
                    LinearGradient(
                        colors: [Color.white.opacity(0.07), Color.white.opacity(0.0)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

                // Minimal horizon ring motif
                Circle()
                    .strokeBorder(Color.white.opacity(0.09), lineWidth: 1)
                    .frame(width: min(w, h) * 0.72, height: min(w, h) * 0.72)
                    .position(x: isBackdrop ? w * 0.72 : w * 0.5, y: isBackdrop ? h * 0.42 : h * 0.38)
            }

            if !isBackdrop {
                VStack(alignment: .leading, spacing: 6) {
                    Spacer()
                    Text(title)
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.white.opacity(0.95))
                        .lineLimit(2)
                        .shadow(color: .black.opacity(0.4), radius: 8, y: 2)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 9.5, weight: .medium, design: .rounded))
                            .tracking(0.8)
                            .foregroundStyle(.white.opacity(0.58))
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(14)
            }
        }
    }
}

struct RoundedGroupedCard<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .background(LightsOutTheme.elevatedCard(for: scheme), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(LightsOutTheme.cardBorder(for: scheme), lineWidth: 0.75)
        )
        .shadow(
            color: Color.black.opacity(scheme == .dark ? 0.24 : 0.05),
            radius: scheme == .dark ? 16 : 12,
            y: 6
        )
    }
}
