import AppKit
import CoreImage
import Observation
import CoreImage.CIFilterBuiltins
import ImageIO
import SwiftUI

@Observable
@MainActor
private final class RemoteImageCache {
    static let shared = RemoteImageCache()
    @ObservationIgnored private let cache = NSCache<NSString, NSImage>()
    @ObservationIgnored private let blurredCache = NSCache<NSString, NSImage>()
    /// Coalesces concurrent downloads of the same URL into a single request.
    @ObservationIgnored private var inFlight: [String: Task<NSImage?, Never>] = [:]
    /// Monotonically bumped on `clearAll()` so permanently mounted views drop
    /// retained `@State` images and in-flight downloads cannot refill cleared caches.
    private(set) var cacheEpoch: Int = 0
    @ObservationIgnored private nonisolated static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    init() {
        cache.countLimit = 450
        // Bound memory by decoded pixel cost, not just entry count:
        // posters/backdrops are downsampled on download, ~256 MB ceiling.
        cache.totalCostLimit = 256 * 1024 * 1024
        blurredCache.countLimit = 40
        blurredCache.totalCostLimit = 64 * 1024 * 1024
    }

    /// Estimated decoded size in bytes (RGBA), used as NSCache cost.
    private static func cost(of image: NSImage) -> Int {
        if let rep = image.representations.compactMap({ $0 as? NSBitmapImageRep }).max(by: { $0.pixelsWide * $0.pixelsHigh < $1.pixelsWide * $1.pixelsHigh }) {
            return max(1, rep.pixelsWide * rep.pixelsHigh * 4)
        }
        return max(1, Int(image.size.width * image.size.height) * 4)
    }

    func image(for urlString: String) -> NSImage? {
        cache.object(forKey: urlString as NSString)
    }

    func store(_ image: NSImage, for urlString: String) {
        cache.setObject(image, forKey: urlString as NSString, cost: Self.cost(of: image))
    }

    /// Drops every decoded poster/backdrop and pre-blurred variant, and
    /// cancels downloads still in flight so they cannot refill the cache
    /// right after a manual clear. Visible artwork re-fetches on demand.
    func clearAll() {
        cacheEpoch &+= 1
        cache.removeAllObjects()
        blurredCache.removeAllObjects()
        for task in inFlight.values { task.cancel() }
        inFlight.removeAll()
    }

    /// Downloads (or returns the cached / already in-flight) image for a URL.
    /// Network + decode + downsampling happen off the main actor.
    func fetch(from raw: String) async -> NSImage? {
        if let hit = image(for: raw) {
            return hit
        }
        let startEpoch = cacheEpoch
        if let task = inFlight[raw] {
            let result = await task.value
            // A clear during the download invalidates the result for
            // joiners too, not just for the cache.
            guard startEpoch == cacheEpoch, !task.isCancelled else { return nil }
            return result
        }
        let task = Task<NSImage?, Never>.detached(priority: .utility) {
            await RemoteImageFetcher.download(from: raw)
        }
        inFlight[raw] = task
        let result = await task.value
        if inFlight[raw] == task {
            inFlight[raw] = nil
        }
        // Discard (don't cache, don't hand to the view) a download that
        // finished after clearAll() bumped the epoch; the view's task key
        // includes the epoch, so it re-fetches under the new epoch.
        guard startEpoch == cacheEpoch, !task.isCancelled else { return nil }
        if let result {
            store(result, for: raw)
        }
        return result
    }

    /// Cache-only lookup for an already-blurred image. Cheap enough for `body`;
    /// never triggers the blur computation itself.
    func cachedBlurredImage(key: String, radius: Float = 16) -> NSImage? {
        blurredCache.object(forKey: "\(key)@blur\(Int(radius))" as NSString)
    }

    /// Pre-computes a GPU-accelerated Gaussian-blurred NSImage ONCE and caches it,
    /// eliminating expensive live SwiftUI `.blur()` passes during modal open/close animations.
    /// The blur itself runs in a detached task so opening a sheet never blocks on it.
    func blurredImage(from source: NSImage, key: String, radius: Float = 16) async -> NSImage {
        if let hit = cachedBlurredImage(key: key, radius: radius) {
            return hit
        }
        let startEpoch = cacheEpoch
        let blurred = await Task.detached(priority: .utility) {
            Self.makeBlurredImage(from: source, radius: radius)
        }.value
        // Cleared while blurring: don't refill the blurred cache, and
        // hand back the source so no pre-clear artwork is displayed.
        guard startEpoch == cacheEpoch else { return source }
        guard let blurred else { return source }
        blurredCache.setObject(
            blurred,
            forKey: "\(key)@blur\(Int(radius))" as NSString,
            cost: Self.cost(of: blurred)
        )
        return blurred
    }

    nonisolated private static func makeBlurredImage(from source: NSImage, radius: Float) -> NSImage? {
        guard let tiff = source.tiffRepresentation,
              let ciInput = CIImage(data: tiff) else {
            return nil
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
              let cgImage = Self.ciContext.createCGImage(output, from: scaled.extent) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}

/// Public handle for the in-memory artwork caches, so Settings can clear
/// memory and disk together instead of telling the user to restart.
enum PosterArtworkCache {
    @MainActor
    static func clearMemoryCache() {
        RemoteImageCache.shared.clearAll()
    }
}

/// Warms the artwork cache ahead of display (home posters, the next hero
/// backdrop) so scrolling / carousel rotation never waits on the network.
/// Fire-and-forget at utility priority with bounded concurrency; cached and
/// in-flight URLs are skipped, and the cache's cost limits still apply.
enum PosterImagePrefetcher {
    @MainActor
    static func prefetch(_ urlStrings: [String?], limit: Int = 24) {
        var seen = Set<String>()
        var urls: [String] = []
        for case let url? in urlStrings where !url.isEmpty && seen.insert(url).inserted {
            urls.append(url)
            if urls.count >= limit { break }
        }
        let pending = urls.filter { RemoteImageCache.shared.image(for: $0) == nil }
        guard !pending.isEmpty else { return }
        Task(priority: .utility) {
            await withTaskGroup(of: Void.self) { group in
                var nextIndex = 0
                // Keep at most 4 downloads in flight so prefetching never
                // competes with artwork the user is actually looking at.
                while nextIndex < min(4, pending.count) {
                    let url = pending[nextIndex]
                    nextIndex += 1
                    group.addTask { _ = await RemoteImageCache.shared.fetch(from: url) }
                }
                for await _ in group {
                    if nextIndex < pending.count {
                        let url = pending[nextIndex]
                        nextIndex += 1
                        group.addTask { _ = await RemoteImageCache.shared.fetch(from: url) }
                    }
                }
            }
        }
    }
}

/// Renders a pre-blurred poster/backdrop image at a locked 120fps (zero per-frame blur shader cost).
struct PreBlurredArtworkView: View {
    let primaryURL: String?
    let fallbackURL: String?
    let palette: PaletteSeed
    var radius: Float = 16

    @State private var blurred: NSImage?
    /// Which URL pair `blurred` belongs to, so a stale image never flashes
    /// after the artwork changes.
    @State private var blurredKey: String?

    private var taskKey: String {
        "\(primaryURL ?? "")|\(fallbackURL ?? "")|\(RemoteImageCache.shared.cacheEpoch)"
    }

    var body: some View {
        Color.clear
            .overlay {
                if let display = (blurredKey == taskKey ? blurred : nil) ?? immediateBlurred {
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
            .task(id: taskKey) {
                let key = taskKey
                if blurredKey != key {
                    blurred = nil
                    blurredKey = nil
                }
                if let hit = immediateBlurred {
                    blurred = hit
                    blurredKey = key
                    return
                }
                for candidate in [primaryURL, fallbackURL].compactMap({ $0 }) where !candidate.isEmpty {
                    let source: NSImage?
                    if let cached = RemoteImageCache.shared.image(for: candidate) {
                        source = cached
                    } else {
                        source = await RemoteImageFetcher.fetch(from: candidate)
                    }
                    guard !Task.isCancelled else { return }
                    if let source {
                        // Blur runs off the main actor; body only ever reads the cache.
                        let result = await RemoteImageCache.shared.blurredImage(from: source, key: candidate, radius: radius)
                        guard !Task.isCancelled else { return }
                        blurred = result
                        blurredKey = key
                        return
                    }
                }
            }
    }

    /// Cache-only lookup: returns an already-blurred image if one exists,
    /// without computing anything during `body` evaluation.
    private var immediateBlurred: NSImage? {
        for candidate in [primaryURL, fallbackURL].compactMap({ $0 }) where !candidate.isEmpty {
            if let hit = RemoteImageCache.shared.cachedBlurredImage(key: candidate, radius: radius) {
                return hit
            }
        }
        return nil
    }
}

/// Single download path for all remote artwork: cache lookup, in-flight
/// coalescing and storage live in `RemoteImageCache`; this enum only does
/// the network fetch + decode + downsampling.
private enum RemoteImageFetcher {
    /// Largest decoded dimension kept in memory for posters. Full-width
    /// Hero/detail backdrops (TMDB w1920) keep 1920 so they stay sharp on
    /// Retina; everything else is capped at 1280 to bound poster-wall RAM.
    private static func maxPixelSize(for raw: String) -> Int {
        raw.contains("/w1920/") ? 1920 : 1280
    }

    static func fetch(from raw: String) async -> NSImage? {
        await RemoteImageCache.shared.fetch(from: raw)
    }

    static func download(from raw: String) async -> NSImage? {
        guard let url = URL(string: raw) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 25
        let host = (url.host ?? "").lowercased()
        if host.contains("doubanio.com") || host.contains("douban.com") {
            req.setValue("https://movie.douban.com/", forHTTPHeaderField: "Referer")
            req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        }
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              (response as? HTTPURLResponse).map({ (200..<400).contains($0.statusCode) }) ?? true else {
            return nil
        }
        return downsampledImage(from: data, maxPixelSize: maxPixelSize(for: raw))
    }

    /// Decodes at display size instead of full resolution, so a large TMDB
    /// backdrop shown as a small poster doesn't sit in RAM at full size.
    private static func downsampledImage(from data: Data, maxPixelSize: Int) -> NSImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        }
        return NSImage(data: data)
    }
}

/// Fetches remote poster images with smart headers (fixes Douban `doubanio.com` HTTP 418 hotlink protection)
/// and in-memory caching for snappy scrolling across hundreds of posters.
struct CachedPosterImage: View {
    let urlString: String
    var fallbackURLString: String? = nil
    /// Reports (loaded, failed) so callers can drop placeholder layers once
    /// the real artwork is on screen, or show a titled placeholder on failure.
    var onStateChange: ((Bool, Bool) -> Void)? = nil
    @State private var loadedImage: NSImage?
    /// Which request (URL + cacheEpoch) `loadedImage` belongs to; a previous
    /// poster is never shown for a new URL or after a manual cache clear.
    @State private var loadedForKey: String?

    private var currentKey: String {
        "\(urlString)|\(fallbackURLString ?? "")|\(RemoteImageCache.shared.cacheEpoch)"
    }

    var body: some View {
        Group {
            if let display = (loadedForKey == currentKey ? loadedImage : nil) ?? immediateCachedImage {
                Image(nsImage: display)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity.animation(.easeOut(duration: 0.22)))
            } else {
                Color.clear
            }
        }
        .task(id: currentKey) {
            let key = currentKey
            if loadedForKey != key {
                loadedImage = nil
                loadedForKey = nil
            }
            if let cached = RemoteImageCache.shared.image(for: urlString) {
                loadedImage = cached
                loadedForKey = key
                onStateChange?(true, false)
                return
            }
            if let fb = fallbackURLString, let fbCached = RemoteImageCache.shared.image(for: fb) {
                loadedImage = fbCached
                loadedForKey = key
                onStateChange?(true, false)
            }
            if let fetched = await RemoteImageFetcher.fetch(from: urlString) {
                guard !Task.isCancelled else { return }
                loadedImage = fetched
                loadedForKey = key
                onStateChange?(true, false)
            } else if let fb = fallbackURLString, fb != urlString, let fetchedFB = await RemoteImageFetcher.fetch(from: fb) {
                guard !Task.isCancelled else { return }
                loadedImage = fetchedFB
                loadedForKey = key
                onStateChange?(true, false)
            } else if loadedForKey != key {
                guard !Task.isCancelled else { return }
                onStateChange?(false, true)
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? (reduceMotion ? 0.99 : pressedScale) : 1.0)
            .brightness(configuration.isPressed ? -0.02 : 0.0)
            .animation(reduceMotion ? .easeInOut(duration: 0.12) : LightsOutMotion.press, value: configuration.isPressed)
    }
}

/// One accent theme's colours. `bright` is the text-safe variant on the
/// dark canvas and `deep` the text-safe variant on the light canvas;
/// both clear 4.5:1 for small text (verified numerically). `accent`
/// itself is for fills, rings and large elements, as before.
struct AccentPalette {
    let accent: Color
    let bright: Color
    let deep: Color
    let gradientEnd: Color
}

extension AccentTheme {
    var palette: AccentPalette {
        switch self {
        case .warmOrange:
            // Warm cinema amber (echoes dimming warm light in "关灯")
            AccentPalette(
                accent: Color(red: 0.96, green: 0.62, blue: 0.14),
                bright: Color(red: 1.0, green: 0.74, blue: 0.30),
                deep: Color(red: 0.62, green: 0.27, blue: 0.01),
                gradientEnd: Color(red: 0.92, green: 0.46, blue: 0.12)
            )
        case .tealBlue:
            AccentPalette(
                accent: Color(red: 0.10, green: 0.55, blue: 0.75),
                bright: Color(red: 0.35, green: 0.78, blue: 0.95),
                deep: Color(red: 0.02, green: 0.32, blue: 0.52),
                gradientEnd: Color(red: 0.05, green: 0.42, blue: 0.68)
            )
        case .violet:
            AccentPalette(
                accent: Color(red: 0.52, green: 0.36, blue: 0.92),
                bright: Color(red: 0.72, green: 0.60, blue: 1.0),
                deep: Color(red: 0.34, green: 0.20, blue: 0.68),
                gradientEnd: Color(red: 0.42, green: 0.26, blue: 0.82)
            )
        case .green:
            AccentPalette(
                accent: Color(red: 0.16, green: 0.62, blue: 0.36),
                bright: Color(red: 0.40, green: 0.85, blue: 0.55),
                deep: Color(red: 0.05, green: 0.38, blue: 0.20),
                gradientEnd: Color(red: 0.08, green: 0.50, blue: 0.30)
            )
        case .pink:
            AccentPalette(
                accent: Color(red: 0.92, green: 0.36, blue: 0.55),
                bright: Color(red: 1.0, green: 0.58, blue: 0.72),
                deep: Color(red: 0.62, green: 0.14, blue: 0.32),
                gradientEnd: Color(red: 0.82, green: 0.24, blue: 0.46)
            )
        }
    }
}

/// Live accent-theme selection. `LightsOutTheme.accent` and friends read
/// through here during view-body evaluation, so @Observable tracking
/// re-renders every accent call site the moment the theme changes —
/// no restart, no call-site changes. The choice is mirrored to
/// UserDefaults for instant availability at launch; the synced source
/// of truth is `AppSettings.accentTheme`, which Settings keeps in step.
@Observable
final class AccentThemeStore: @unchecked Sendable {
    static let shared = AccentThemeStore()
    private static let defaultsKey = "accentTheme"

    private let lock = NSLock()
    private var stored: AccentTheme
    /// Bumped on every change; reading it registers observation.
    private(set) var revision = 0

    private init() {
        let raw = UserDefaults.standard.string(forKey: Self.defaultsKey)
        stored = raw.flatMap(AccentTheme.init(rawValue:)) ?? .warmOrange
    }

    var current: AccentTheme {
        get {
            _ = revision
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
        set {
            lock.lock()
            let changed = stored != newValue
            stored = newValue
            lock.unlock()
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.defaultsKey)
            if changed { revision += 1 }
        }
    }
}

enum LightsOutTheme {
    static var accent: Color { AccentThemeStore.shared.current.palette.accent }
    static var accentBright: Color { AccentThemeStore.shared.current.palette.bright }
    /// Deep variant for accent-coloured *text* on light backgrounds.
    /// `accent`/`accentBright` as text on the light canvas is ~1.4-2:1;
    /// this variant clears 4.5:1 for small text in every theme.
    static var accentDeep: Color { AccentThemeStore.shared.current.palette.deep }

    /// Fill colour for a specific theme (Settings colour-dot picker),
    /// independent of the currently selected theme.
    static func accentColor(for theme: AccentTheme) -> Color {
        theme.palette.accent
    }

    /// Accent colour safe to use as text in the given scheme.
    static func accentText(for scheme: ColorScheme) -> Color {
        scheme == .dark ? accentBright : accentDeep
    }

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
        // Tuned to clear 4.5:1 for small text on the canvas in both schemes.
        scheme == .dark ? Color.white.opacity(0.50) : Color(red: 0.38, green: 0.41, blue: 0.48)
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
            colors: [accentBright, AccentThemeStore.shared.current.palette.gradientEnd],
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
            // Bright amber only reads on dark/photo backgrounds; on the
            // light canvas it was ~1.4:1, so use the deep variant there.
            return onDarkPhoto ? LightsOutTheme.accentBright : LightsOutTheme.accentText(for: scheme)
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

    /// Which artwork key finished loading / failed, so stale state from a
    /// previous poster never hides or reveals the placeholder incorrectly.
    @State private var loadedKey: String?
    @State private var failedKey: String?

    private var artworkKey: String {
        // Includes the cache epoch like CachedPosterImage/PreBlurredArtworkView:
        // after a manual cache clear, a stale loaded/failed key must not
        // suppress the placeholder or mark the re-fetch as already done.
        "\(urlString ?? "")|\(fallbackURLString ?? "")|\(RemoteImageCache.shared.cacheEpoch)"
    }

    private var hasURL: Bool {
        !(urlString ?? "").isEmpty || !(fallbackURLString ?? "").isEmpty
    }

    private var imageLoaded: Bool {
        if loadedKey == artworkKey { return true }
        // Cache hit means the image renders on the first frame; no placeholder.
        for candidate in [urlString, fallbackURLString].compactMap({ $0 }) where !candidate.isEmpty {
            if RemoteImageCache.shared.image(for: candidate) != nil { return true }
        }
        return false
    }

    var body: some View {
        Color.clear
            .overlay {
                ZStack {
                    // Placeholder only until real artwork is on screen: while
                    // loading it is a plain gradient (no title flash), and
                    // the titled art appears only with no URL or on failure.
                    if !imageLoaded {
                        proceduralArt(showTitle: !hasURL || failedKey == artworkKey)
                    }
                    if let urlString, !urlString.isEmpty {
                        CachedPosterImage(urlString: urlString, fallbackURLString: fallbackURLString) { loaded, failed in
                            if loaded { loadedKey = artworkKey }
                            if failed { failedKey = artworkKey }
                        }
                    } else if let fallbackURLString, !fallbackURLString.isEmpty {
                        CachedPosterImage(urlString: fallbackURLString) { loaded, failed in
                            if loaded { loadedKey = artworkKey }
                            if failed { failedKey = artworkKey }
                        }
                    }
                }
            }
            .clipped()
    }

    private func proceduralArt(showTitle: Bool) -> some View {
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

            if showTitle && !isBackdrop {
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
