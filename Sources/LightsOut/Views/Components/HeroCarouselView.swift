import SwiftUI

struct HeroCarouselView: View {
    let items: [MediaItem]
    /// False while home is covered (other tab / overlay / player):
    /// auto-rotation pauses and resumes from the current slide.
    var isActive: Bool = true
    let isFavorite: (MediaItem) -> Bool
    let onPlayOrOpen: (MediaItem) -> Void
    let onToggleFavorite: (MediaItem) -> Void
    let onSearchTap: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var currentIndex: Int = 0
    @State private var isHovered: Bool = false

    private var safeIndex: Int {
        guard !items.isEmpty else { return 0 }
        return currentIndex % items.count
    }

    private var currentItem: MediaItem? {
        guard !items.isEmpty else { return nil }
        return items[safeIndex]
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let item = currentItem {
                // Full-bleed crystal-clear original HD hero backdrop (silky Apple TV+ cross-dissolve)
                Color.clear
                    .overlay {
                        PosterArtworkView(
                            urlString: item.backdropURL ?? item.posterURL,
                            fallbackURLString: item.posterURL,
                            title: item.title,
                            subtitle: item.subtitle,
                            palette: item.paletteSeed,
                            isBackdrop: true
                        )
                    }
                    .clipped()
                    .id(item.id)
                    .transition(.opacity)
                    .animation(reduceMotion ? .easeInOut(duration: 0.25) : LightsOutMotion.cinemaFade, value: currentIndex)

                // Subtle cinematic bottom-left vignette solely for text legibility
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: Color.black.opacity(0.18), location: 0.45),
                        .init(color: Color.black.opacity(0.68), location: 0.85),
                        .init(color: Color.black.opacity(scheme == .dark ? 0.84 : 0.72), location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                // Soft left corner shadow only where text sits (keeps right 65% untouched & sharp)
                RadialGradient(
                    colors: [Color.black.opacity(0.45), .clear],
                    center: UnitPoint(x: 0.08, y: 0.82),
                    startRadius: 20,
                    endRadius: 520
                )

                // Very thin bottom blend edge into the page canvas (dark or light)
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: LightsOutTheme.canvas(for: scheme), location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: scheme == .dark ? 48 : 26)
                .frame(maxHeight: .infinity, alignment: .bottom)

                // Foreground hero info
                VStack(alignment: .leading, spacing: 14) {
                    // Metadata pills
                    HStack(spacing: 8) {
                        if item.isDemo {
                            QualityBadge(text: "关灯 · 视觉预览", prominent: true, onDarkPhoto: true)
                        } else {
                            QualityBadge(text: item.kind.label, prominent: true, onDarkPhoto: true)
                        }
                        if let rating = item.rating, rating > 0 {
                            Label(String(format: "%.1f", rating), systemImage: "star.fill")
                                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                                .foregroundStyle(LightsOutTheme.accentBright)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.48), in: .capsule)
                        }
                        if let year = item.year {
                            Text(String(year))
                                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(.white.opacity(0.92))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.40), in: .capsule)
                        }
                        ForEach(item.allQualityTags.prefix(3), id: \.self) { tag in
                            QualityBadge(text: tag, onDarkPhoto: true)
                        }
                    }
                    .id("hero-badges-\(item.id)")
                    .transition(.opacity)

                    // Title + bilingual original title for foreign films/shows
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title)
                            .font(.system(size: 46, weight: .bold))
                            .tracking(-1.0)
                            .foregroundStyle(heroPrimaryText)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .help(item.title)
                            .shadow(color: Color.black.opacity(0.42), radius: 14, y: 4)

                        if let original = item.bilingualSubtitle {
                            Text(original)
                                .font(.system(size: 17, weight: .medium))
                                .tracking(0.2)
                                .foregroundStyle(.white.opacity(0.78))
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                                .shadow(color: Color.black.opacity(0.45), radius: 8, y: 2)
                        }
                    }
                    .id("hero-title-\(item.id)")
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))

                    // Overview
                    Text(item.overview)
                        .font(.system(size: 14.5))
                        .lineSpacing(3.5)
                        .foregroundStyle(heroSecondaryText)
                        .lineLimit(2)
                        .frame(maxWidth: 560, alignment: .leading)
                        .id("hero-desc-\(item.id)")
                        .transition(.opacity)

                    // Action row
                    HStack(spacing: 12) {
                        Button {
                            onPlayOrOpen(item)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: item.sourceLines.isEmpty ? "magnifyingglass" : "play.fill")
                                    .font(.system(size: 13.5, weight: .bold))
                                Text(item.sourceLines.isEmpty ? "搜索网盘资源" : "立即播放")
                                    .font(.system(size: 14, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 11)
                            .background(LightsOutTheme.accentGradient(), in: .capsule)
                            .shadow(color: LightsOutTheme.accent.opacity(0.36), radius: 14, y: 5)
                        }
                        .buttonStyle(.plain)

                        Button {
                            onToggleFavorite(item)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: isFavorite(item) ? "bookmark.fill" : "bookmark")
                                    .font(.system(size: 13, weight: .semibold))
                                Text(isFavorite(item) ? "已追剧" : "追剧")
                                    .font(.system(size: 13.5, weight: .medium))
                            }
                            .foregroundStyle(heroPrimaryText)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 11)
                            .glassEffect(.regular.tint(Color.black.opacity(0.24)).interactive(), in: .capsule)
                            .environment(\.colorScheme, .dark)
                        }
                        .buttonStyle(.plain)

                        Button {
                            onSearchTap()
                        } label: {
                            Image(systemName: "link.badge.plus")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(heroPrimaryText)
                                .frame(width: 40, height: 40)
                                .glassEffect(.regular.tint(Color.black.opacity(0.24)).interactive(), in: .circle)
                                .environment(\.colorScheme, .dark)
                        }
                        .buttonStyle(.plain)
                        .help("搜索或粘贴网盘分享链接")
                        .accessibilityLabel("搜索或粘贴网盘分享链接")
                    }
                    .padding(.top, 4)
                    .id("hero-actions-\(item.id)")
                    .transition(.opacity)

                    // Carousel selector dots
                    if items.count > 1 {
                        HStack(spacing: 2) {
                            ForEach(items.indices, id: \.self) { idx in
                                Button {
                                    withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : LightsOutMotion.crisp) {
                                        currentIndex = idx
                                    }
                                } label: {
                                    Capsule()
                                        .fill(
                                            idx == safeIndex
                                                ? LightsOutTheme.accent
                                                : heroSecondaryText.opacity(0.35)
                                        )
                                        .frame(width: idx == safeIndex ? 24 : 7, height: 7)
                                        .frame(minWidth: 24, minHeight: 24)
                                        .contentShape(.rect)
                                }
                                .buttonStyle(.plain)
                                .help("第 \(idx + 1) 张")
                                .accessibilityLabel("精选第 \(idx + 1) 张，共 \(items.count) 张")
                                .accessibilityAddTraits(idx == safeIndex ? .isSelected : [])
                            }
                        }
                        .animation(reduceMotion ? .easeInOut(duration: 0.15) : LightsOutMotion.crisp, value: safeIndex)
                        .padding(.top, 6)
                    }
                }
                .animation(reduceMotion ? .easeInOut(duration: 0.25) : LightsOutMotion.cinemaFade, value: item.id)
                .padding(.horizontal, 36)
                .padding(.bottom, 42)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .containerRelativeFrame(.vertical) { height, _ in
            min(max(height * 0.52, 360), 520)
        }
        .clipped()
        .onHover { hovering in
            isHovered = hovering
        }
        .onChange(of: items.map(\.id)) { _, _ in
            currentIndex = 0
        }
        // Restarting the task on isActive flips re-arms the 6.5s timer
        // from the current slide, so resuming never jumps a slide.
        .task(id: [items.count, isActive ? 1 : 0, reduceMotion ? 1 : 0]) {
            guard items.count > 1, !reduceMotion, isActive else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(6.5))
                guard !Task.isCancelled, !isHovered else { continue }
                withAnimation(LightsOutMotion.cinemaFade) {
                    currentIndex = (currentIndex + 1) % items.count
                }
            }
        }
    }

    private var heroPrimaryText: Color {
        .white
    }

    private var heroSecondaryText: Color {
        Color.white.opacity(0.84)
    }
}
