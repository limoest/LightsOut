import AppKit
import SwiftUI

struct PosterCard: View {
    let item: MediaItem
    var progress: Double?
    var subtitleOverride: String?
    /// Fixed card width for horizontal rows; `nil` (default) fills the
    /// grid column so the poster wall stays evenly spaced at any window width.
    var width: CGFloat? = nil
    /// Optional favourite state/action for the context menu; call sites that
    /// don't provide them simply don't show that menu item.
    var isFavorite: Bool = false
    var onToggleFavorite: (() -> Void)? = nil
    /// Optional extra context-menu section (e.g. Douban mark actions on
    /// the tracking tabs), shown between the favourite item and
    /// 复制标题， separated by dividers. A closure returning `AnyView`
    /// keeps PosterCard non-generic for its other call sites; nesting a
    /// second `.contextMenu` would replace this one instead of adding.
    var extraContextMenu: (() -> AnyView)? = nil
    let onTap: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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

                    // Vignette + play glyph stay resident and only fade/scale
                    // via opacity, so hovering never builds a new glassEffect.
                    Rectangle()
                        .fill(
                            RadialGradient(
                                colors: [.clear, Color.black.opacity(0.42)],
                                center: .center,
                                startRadius: 40,
                                endRadius: 160
                            )
                        )
                        .opacity(isHovered ? 1 : 0)
                        .allowsHitTesting(false)

                    Image(systemName: "play.fill")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 48, height: 48)
                        .glassEffect(.regular, in: .circle)
                        .environment(\.colorScheme, .dark)
                        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                        .opacity(isHovered ? 1 : 0)
                        .scaleEffect(isHovered || reduceMotion ? 1 : 0.86)
                        .allowsHitTesting(false)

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
                .aspectRatio(1 / 1.46, contentMode: .fit)
                .frame(maxWidth: width ?? .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .strokeBorder(
                            Color.white.opacity(isHovered ? 0.42 : (scheme == .dark ? 0.12 : 0.08)),
                            lineWidth: isHovered ? 1.2 : 0.7
                        )
                )
                // Fixed-radius shadows; only opacity animates on hover, so
                // sweeping across the poster wall doesn't rebuild blur passes.
                .shadow(
                    color: Color(hex: item.paletteSeed.accentHex).opacity(isHovered ? 0.34 : 0.0),
                    radius: 16,
                    y: 6
                )
                .shadow(
                    color: Color.black.opacity(isHovered ? (scheme == .dark ? 0.55 : 0.24) : (scheme == .dark ? 0.32 : 0.11)),
                    radius: 16,
                    y: 8
                )

                VStack(alignment: .leading, spacing: 2.5) {
                    Text(item.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                        .lineLimit(1)
                        .help(item.title)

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
                .frame(maxWidth: width ?? .infinity, alignment: .leading)
            }
            .frame(width: width)
            .frame(maxWidth: width ?? .infinity)
            // One restrained lift; reduce-motion keeps only border/shadow.
            .scaleEffect(isHovered && !reduceMotion ? 1.02 : 1.0)
            .offset(y: isHovered && !reduceMotion ? -2 : 0)
            .animation(reduceMotion ? .easeInOut(duration: 0.15) : LightsOutMotion.crisp, value: isHovered)
        }
        .buttonStyle(PressScaleButtonStyle(pressedScale: 0.965))
        .zIndex(isHovered ? 2 : 0)
        .onHover { hovering in
            isHovered = hovering
        }
        .contextMenu {
            Button {
                onTap()
            } label: {
                Label("播放 / 打开", systemImage: "play.fill")
            }
            if let onToggleFavorite {
                Button {
                    onToggleFavorite()
                } label: {
                    Label(isFavorite ? "取消追剧" : "加入追剧", systemImage: isFavorite ? "bookmark.slash" : "bookmark")
                }
            }
            if let extraContextMenu {
                Divider()
                extraContextMenu()
                Divider()
            }
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.title, forType: .string)
            } label: {
                Label("复制标题", systemImage: "doc.on.doc")
            }
        }
        .accessibilityLabel("\(item.title)，\(subtitleOverride ?? defaultMetaLine)")
        .accessibilityHint("打开详情")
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
