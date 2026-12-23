import SwiftUI

struct PosterCard: View {
    let item: MediaItem
    var progress: Double?
    var subtitleOverride: String?
    var width: CGFloat = 166
    let onTap: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 9) {
                ZStack {
                    // Poster artwork strictly locked inside the rounded frame; gently zooms from center on hover
                    PosterArtworkView(
                        urlString: item.posterURL,
                        title: item.title,
                        subtitle: item.year.map(String.init) ?? item.kind.label,
                        palette: item.paletteSeed
                    )
                    .scaleEffect(isHovered ? 1.07 : 1.0)
                    .frame(width: width, height: width * 1.46)
                    .clipped()

                    // Soft edge blur / vignette + centered play glyph on hover
                    if isHovered {
                        Rectangle()
                            .fill(
                                RadialGradient(
                                    colors: [.clear, Color.black.opacity(0.42)],
                                    center: .center,
                                    startRadius: width * 0.22,
                                    endRadius: width * 0.88
                                )
                            )
                            .transition(.opacity)

                        Image(systemName: "play.fill")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 48, height: 48)
                            .glassEffect(.regular.interactive(), in: .circle)
                            .environment(\.colorScheme, .dark)
                            .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                            .transition(.scale(scale: 0.86).combined(with: .opacity))
                    }

                    // Top-right badge (rating or 4K)
                    if let badge = topBadgeText {
                        VStack {
                            HStack {
                                Spacer()
                                Text(badge)
                                    .font(.system(size: 10, weight: .bold, design: .rounded))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3.5)
                                    .background(Color.black.opacity(0.48), in: .capsule)
                                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
                            }
                            Spacer()
                        }
                        .padding(8)
                    }

                    // Bottom progress bar for "继续观看"
                    if let progress, progress > 0 {
                        VStack {
                            Spacer()
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(Color.black.opacity(0.45))
                                    Capsule()
                                        .fill(LightsOutTheme.accentGradient())
                                        .frame(width: max(6, geo.size.width * min(max(progress, 0), 1)))
                                }
                            }
                            .frame(height: 4)
                            .padding(.horizontal, 10)
                            .padding(.bottom, 10)
                        }
                    }
                }
                .frame(width: width, height: width * 1.46)
                .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .strokeBorder(
                            Color.white.opacity(isHovered ? 0.42 : (scheme == .dark ? 0.12 : 0.08)),
                            lineWidth: isHovered ? 1.2 : 0.7
                        )
                )
                // Soft ambient shadow + subtle blurred halo tinted by the poster's accent color on hover
                .shadow(
                    color: Color(hex: item.paletteSeed.accentHex).opacity(isHovered ? 0.34 : 0.0),
                    radius: isHovered ? 16 : 0,
                    y: isHovered ? 6 : 0
                )
                .shadow(
                    color: Color.black.opacity(isHovered ? (scheme == .dark ? 0.62 : 0.28) : (scheme == .dark ? 0.32 : 0.11)),
                    radius: isHovered ? 20 : 10,
                    y: isHovered ? 12 : 5
                )

                VStack(alignment: .leading, spacing: 2.5) {
                    Text(item.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        Text(subtitleOverride ?? defaultMetaLine)
                            .font(.system(size: 11.5))
                            .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                            .lineLimit(1)
                        if item.isDemo {
                            Text("示例")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(LightsOutTheme.tertiaryText(for: scheme))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(LightsOutTheme.subtleCard(for: scheme), in: .capsule)
                        }
                    }
                }
                .frame(width: width, alignment: .leading)
            }
            .frame(width: width)
            .scaleEffect(isHovered ? 1.032 : 1.0)
            .offset(y: isHovered ? -4 : 0)
            .zIndex(isHovered ? 2 : 0)
            .animation(LightsOutMotion.crisp, value: isHovered)
        }
        .buttonStyle(PressScaleButtonStyle(pressedScale: 0.965))
        .onHover { hovering in
            isHovered = hovering
        }
    }

    private var topBadgeText: String? {
        if let rating = item.rating, rating > 0 {
            return String(format: "★ %.1f", rating)
        }
        if item.allQualityTags.contains("4K") {
            return "4K"
        }
        return item.primaryProvider?.displayName
    }

    private var defaultMetaLine: String {
        var parts: [String] = []
        if let year = item.year { parts.append(String(year)) }
        parts.append(item.kind.label)
        if let q = item.allQualityTags.first { parts.append(q) }
        return parts.joined(separator: " · ")
    }
}
