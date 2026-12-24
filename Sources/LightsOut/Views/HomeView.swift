import SwiftUI

struct HomeView: View {
    /// False when another tab / an overlay / the player covers home;
    /// pauses the hero auto-rotation (tabs stay mounted now).
    var isActive: Bool = true

    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum DoubanHotTab: String, CaseIterable, Identifiable {
        case movie = "电影"
        case tv = "剧集"
        var id: String { rawValue }
    }

    @State private var doubanHotTab: DoubanHotTab = .movie
    /// Distinguishes "not loaded yet" from "loaded but empty/failed"
    /// so the empty states don't flash on first appearance.
    @State private var hasAttemptedDoubanLoad: Bool = false
    @State private var hasAttemptedTrendingLoad: Bool = false
    @State private var attemptedHistoryPosterIDs: Set<String> = []
    @Namespace private var doubanHotNS

    private let metadataService = MetadataService()
    private let doubanService = DoubanService()

    private var heroItems: [MediaItem] {
        if !store.homeBackdropItems.isEmpty {
            return Array(store.homeBackdropItems.prefix(6))
        }
        if !store.doubanHotMovies.isEmpty {
            return Array(store.doubanHotMovies.prefix(5))
        }
        if !store.favorites.isEmpty {
            return Array(store.favorites.prefix(5))
        }
        if store.settings.showDemoShowcaseOnHome {
            return Array(AppStore.demoShowcase.prefix(4))
        }
        return []
    }

    private var showcaseItems: [MediaItem] {
        if !store.homeBackdropItems.isEmpty {
            return store.homeBackdropItems
        }
        return store.settings.showDemoShowcaseOnHome ? AppStore.demoShowcase : []
    }

    private var activeDoubanHotItems: [MediaItem] {
        doubanHotTab == .movie ? store.doubanHotMovies : store.doubanHotTV
    }

    /// First-load states: skeleton placeholders show only while a section
    /// has never produced data, never over content already on screen.
    private var isLoadingDouban: Bool {
        (store.isRefreshingDoubanHot || !hasAttemptedDoubanLoad) && activeDoubanHotItems.isEmpty
    }

    private var isLoadingTrending: Bool {
        (store.isRefreshingHome || !hasAttemptedTrendingLoad) && showcaseItems.isEmpty
    }

    private var hasConfiguredTMDB: Bool {
        _ = store.secretsRevision
        return store.settings.metadataMode == .tmdb && !store.activeMetadataCredential().apiKey.isEmpty
    }

    private var isLoadingHero: Bool {
        // Trending only counts when TMDB is actually configured; otherwise
        // hasAttemptedTrendingLoad never flips and the skeleton would stick.
        let trendingPending = hasConfiguredTMDB && !hasAttemptedTrendingLoad
        return heroItems.isEmpty && (!hasAttemptedDoubanLoad || trendingPending)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if !heroItems.isEmpty {
                    HeroCarouselView(
                        items: heroItems,
                        isActive: isActive,
                        isFavorite: { store.isFavorite($0) },
                        onPlayOrOpen: { item in
                            if item.sourceLines.isEmpty {
                                store.pendingSearchQuery = item.isDemo ? "" : item.title
                                withAnimation(.easeInOut(duration: 0.26)) {
                                    store.isSearchPresented = true
                                }
                            } else {
                                withAnimation(.easeInOut(duration: 0.26)) {
                                    store.selectedMediaDetail = item
                                }
                            }
                        },
                        onToggleFavorite: { store.toggleFavorite($0) },
                        onSearchTap: {
                            withAnimation(.easeInOut(duration: 0.26)) {
                                store.isSearchPresented = true
                            }
                        }
                    )
                } else if isLoadingHero {
                    heroSkeleton
                        .transition(.opacity)
                } else {
                    emptyHeroHeader
                        .transition(.opacity)
                }

                VStack(alignment: .leading, spacing: 32) {
                    // Continue watching row
                    if !store.watchHistory.isEmpty {
                        sectionHeader(title: "继续观看", subtitle: "从上次停下的那一秒接着看") {
                            Button {
                                withAnimation(.easeInOut(duration: 0.24)) {
                                    store.selectedTab = .tracking
                                }
                            } label: {
                                HStack(spacing: 3) {
                                    Text("查看全部")
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 10, weight: .semibold))
                                }
                            }
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(LightsOutTheme.accentText(for: scheme))
                            .buttonStyle(.plain)
                            .help("在追剧页查看全部观看历史")
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 16) {
                                ForEach(store.watchHistory.prefix(10)) { record in
                                    PosterCard(
                                        item: record.item,
                                        progress: record.progress,
                                        subtitleOverride: record.episodeTitle.map { "\($0) · \(record.formattedProgress)" } ?? record.formattedProgress,
                                        width: 166,
                                        isFavorite: store.isFavorite(record.item),
                                        onToggleFavorite: { store.toggleFavorite(record.item) },
                                        onTap: {
                                            withAnimation(.easeInOut(duration: 0.26)) {
                                                store.selectedMediaDetail = record.item
                                            }
                                        }
                                    )
                                }
                            }
                            .padding(.horizontal, 32)
                            // Room for the hover lift + shadow so the
                            // horizontal scroll view doesn't clip them.
                            .padding(.vertical, 12)
                        }
                        .scrollClipDisabled()
                    }

                    // Douban Hot section (movie / TV switcher, works zero-login!)
                    VStack(alignment: .leading, spacing: 18) {
                        HStack(alignment: .center) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("豆瓣热门")
                                    .font(.system(size: 22, weight: .bold))
                                    .tracking(-0.4)
                                    .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                                Text("实时抓取豆瓣热门榜单，免登录直接浏览")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                            }
                            Spacer()

                            HStack(spacing: 3) {
                                ForEach(DoubanHotTab.allCases) { tab in
                                    let active = doubanHotTab == tab
                                    Button {
                                        withAnimation(.easeInOut(duration: 0.18)) {
                                            doubanHotTab = tab
                                        }
                                    } label: {
                                        Text(tab.rawValue)
                                            .font(.system(size: 12, weight: active ? .semibold : .medium))
                                            .foregroundStyle(active ? LightsOutTheme.primaryText(for: scheme) : LightsOutTheme.secondaryText(for: scheme))
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 5)
                                            .background {
                                                if active {
                                                    Capsule()
                                                        .fill(LightsOutTheme.elevatedCard(for: scheme))
                                                        .shadow(color: .black.opacity(scheme == .dark ? 0.3 : 0.08), radius: 5, y: 2)
                                                        .matchedGeometryEffect(id: "douban-hot-seg", in: doubanHotNS)
                                                }
                                            }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(3)
                            .background(LightsOutTheme.subtleCard(for: scheme), in: .capsule)

                            Button {
                                Task { await refreshDoubanHot(force: true) }
                            } label: {
                                Label(store.isRefreshingDoubanHot ? "刷新中…" : "刷新", systemImage: "arrow.clockwise")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                            }
                            .buttonStyle(.plain)
                            .disabled(store.isRefreshingDoubanHot)
                            .padding(.leading, 8)
                        }
                        .padding(.horizontal, 32)

                        if isLoadingDouban {
                            posterSkeletonGrid(count: 12)
                                .transition(.opacity)
                        } else if !activeDoubanHotItems.isEmpty {
                            LazyVGrid(
                                columns: [GridItem(.adaptive(minimum: 166, maximum: 205), spacing: 18)],
                                spacing: 22
                            ) {
                                ForEach(activeDoubanHotItems) { item in
                                    PosterCard(
                                        item: item,
                                        isFavorite: store.isFavorite(item),
                                        onToggleFavorite: { store.toggleFavorite(item) }
                                    ) {
                                        withAnimation(.easeInOut(duration: 0.26)) {
                                            store.selectedMediaDetail = item
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 32)
                            .id(doubanHotTab)
                            .transition(.opacity)
                            // Crossfade only — never animate the grid layout.
                            .animation(.easeInOut(duration: 0.18), value: doubanHotTab)
                        } else {
                            emptySectionRow(
                                icon: "film.stack",
                                title: "豆瓣热门暂时没加载出来",
                                message: "可能是网络或豆瓣接口暂时不可用，稍后再试。"
                            ) {
                                Task { await refreshDoubanHot(force: true) }
                            }
                        }
                    }

                    // TMDB Weekly Trending poster wall
                    if !showcaseItems.isEmpty {
                        sectionHeader(
                            title: store.homeBackdropItems.isEmpty ? "海报墙预览" : "本周热门",
                            subtitle: store.homeBackdropItems.isEmpty
                                ? "开启 TMDB 模式后自动更新真实电影与剧集榜单"
                                : "由你配置的 TMDB 接口实时加载"
                        ) {
                            if hasConfiguredTMDB {
                                Button {
                                    Task { await refreshTrending() }
                                } label: {
                                    Label(store.isRefreshingHome ? "刷新中…" : "刷新", systemImage: "arrow.clockwise")
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                                }
                                .buttonStyle(.plain)
                                .disabled(store.isRefreshingHome)
                            } else if store.settings.showDemoShowcaseOnHome {
                                Button("隐藏示例") {
                                    withAnimation(.easeOut(duration: 0.25)) {
                                        store.settings.showDemoShowcaseOnHome = false
                                    }
                                }
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(LightsOutTheme.tertiaryText(for: scheme))
                                .buttonStyle(.plain)
                            }
                        }

                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 166, maximum: 205), spacing: 18)],
                            spacing: 22
                        ) {
                            ForEach(showcaseItems) { item in
                                PosterCard(
                                    item: item,
                                    isFavorite: store.isFavorite(item),
                                    onToggleFavorite: { store.toggleFavorite(item) }
                                ) {
                                    withAnimation(.easeInOut(duration: 0.26)) {
                                        store.selectedMediaDetail = item
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 32)
                    } else if hasConfiguredTMDB {
                        // TMDB is configured but returned nothing (or is
                        // still loading): show a real state instead of
                        // silently dropping the whole section.
                        sectionHeader(title: "本周热门", subtitle: "由你配置的 TMDB 接口实时加载") {
                            EmptyView()
                        }
                        if isLoadingTrending {
                            posterSkeletonGrid(count: 12)
                                .transition(.opacity)
                        } else {
                            emptySectionRow(
                                icon: "chart.line.uptrend.xyaxis",
                                title: "本周热门暂时没加载出来",
                                message: "TMDB 接口没有返回榜单，检查网络或 Key 后重试。"
                            ) {
                                Task { await refreshTrending() }
                            }
                        }
                    }
                }
                .padding(.bottom, 120) // clearance for floating Liquid Glass bar
            }
            // Skeleton -> content crossfades; layout itself is not animated.
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: isLoadingDouban)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: isLoadingTrending)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: isLoadingHero)
        }
        .ignoresSafeArea(edges: .top)
        .task(id: trendingReloadKey) {
            await refreshTrending()
        }
        .task {
            await refreshDoubanHot(force: false)
        }
        .task(id: missingHistoryPosterKey) {
            await backfillHistoryPostersIfNeeded()
        }
    }

    // MARK: - First-load skeletons

    /// Hero-shaped placeholder while the first data load is in flight, so
    /// the page never opens on a blank header that then jumps.
    private var heroSkeleton: some View {
        VStack(alignment: .leading, spacing: 14) {
            Spacer()
            skeletonBar(width: 120, height: 16)
            skeletonBar(width: 340, height: 42)
            skeletonBar(width: 460, height: 16)
            skeletonBar(width: 220, height: 36)
        }
        .padding(.horizontal, 32)
        .padding(.bottom, 36)
        .frame(maxWidth: .infinity, minHeight: 420, alignment: .bottomLeading)
        .background {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(LightsOutTheme.subtleCard(for: scheme))
                .overlay { shimmer }
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .padding(.horizontal, 32)
        .padding(.top, 24)
        .accessibilityHidden(true)
    }

    /// Poster-wall-shaped placeholder with the same grid metrics as the
    /// real sections, so content replaces it without a layout shift.
    private func posterSkeletonGrid(count: Int) -> some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 166, maximum: 205), spacing: 18)],
            spacing: 22
        ) {
            ForEach(0..<count, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 8) {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(LightsOutTheme.subtleCard(for: scheme))
                        .aspectRatio(1 / 1.46, contentMode: .fit)
                        .overlay { shimmer }
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    skeletonBar(width: 110, height: 13)
                    skeletonBar(width: 64, height: 11)
                }
            }
        }
        .padding(.horizontal, 32)
        .accessibilityHidden(true)
    }

    private func skeletonBar(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: height / 2, style: .continuous)
            .fill(LightsOutTheme.subtleCard(for: scheme))
            .frame(width: width, height: height)
            .overlay { shimmer }
            .clipShape(RoundedRectangle(cornerRadius: height / 2, style: .continuous))
    }

    /// Soft light sweep over skeleton blocks; fully static under
    /// Reduce Motion.
    private var shimmer: some View {
        HomeSkeletonShimmer(reduceMotion: reduceMotion, scheme: scheme)
    }

    /// Warms artwork for what is about to be seen: every hero backdrop
    /// (so the next carousel slide is already decoded) plus the first
    /// screen of posters from each home section.
    private func prefetchHomeArtwork() {
        var urls: [String?] = []
        urls += heroItems.map { $0.backdropURL ?? $0.posterURL }
        urls += store.doubanHotMovies.prefix(12).map(\.posterURL)
        urls += store.doubanHotTV.prefix(12).map(\.posterURL)
        urls += store.homeBackdropItems.prefix(18).map(\.posterURL)
        urls += store.watchHistory.prefix(10).map { $0.item.posterURL }
        PosterImagePrefetcher.prefetch(urls, limit: 36)
    }

    private var emptyHeroHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("关灯")
                .font(.system(size: 40, weight: .bold))
                .tracking(-0.8)
                .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
            Text("按下底部搜索按钮，或快捷键 ⌘K，立即搜索网盘资源或粘贴分享链接。")
                .font(.system(size: 14.5))
                .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
        }
        .padding(.horizontal, 32)
        .padding(.top, 56)
        .padding(.bottom, 8)
    }

    /// Inline empty / failed state for a home section: icon, one line of
    /// explanation and a retry button, matching the tracking empty states.
    private func emptySectionRow(icon: String, title: String, message: String, retry: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(LightsOutTheme.tertiaryText(for: scheme))
                .frame(width: 44, height: 44)
                .background(LightsOutTheme.subtleCard(for: scheme), in: .circle)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                Text(message)
                    .font(.system(size: 12.5))
                    .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
            }
            Spacer()
            Button {
                retry()
            } label: {
                Label("重试", systemImage: "arrow.clockwise")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(LightsOutTheme.subtleCard(for: scheme), in: .capsule)
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .background(LightsOutTheme.elevatedCard(for: scheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(LightsOutTheme.cardBorder(for: scheme), lineWidth: 0.7)
        )
        .padding(.horizontal, 32)
        .transition(.opacity)
    }

    private func sectionHeader<Trailing: View>(
        title: String,
        subtitle: String,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(alignment: .lastTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 22, weight: .bold))
                    .tracking(-0.4)
                    .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                Text(subtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
            }
            Spacer()
            trailing()
        }
        .padding(.horizontal, 32)
    }

    private var trendingReloadKey: String {
        let endpointSig = store.settings.metadataEndpoints
            .map { "\($0.id.uuidString)\($0.isEnabled)\($0.baseURL)" }
            .joined(separator: "|")
        return "\(store.settings.metadataMode.rawValue)-\(store.secretsRevision)-\(store.settings.metadataProxyURL)-\(endpointSig)"
    }

    private func refreshTrending() async {
        let cred = store.activeMetadataCredential()
        guard store.settings.metadataMode == .tmdb, !cred.apiKey.isEmpty else {
            store.homeBackdropItems = []
            return
        }
        store.isRefreshingHome = true
        defer { store.isRefreshingHome = false }
        let items = await metadataService.fetchHomeTrending(
            mode: store.settings.metadataMode,
            tmdbAPIKey: cred.apiKey,
            proxyURL: cred.proxyURL
        )
        guard !Task.isCancelled else { return }
        store.homeBackdropItems = items
        hasAttemptedTrendingLoad = true
        prefetchHomeArtwork()
    }

    private func refreshDoubanHot(force: Bool) async {
        guard !store.isRefreshingDoubanHot else { return }
        if !force && !store.doubanHotMovies.isEmpty && !store.doubanHotTV.isEmpty {
            hasAttemptedDoubanLoad = true
            prefetchHomeArtwork()
            return
        }
        store.isRefreshingDoubanHot = true
        defer { store.isRefreshingDoubanHot = false }
        async let movies = doubanService.fetchHotCollection(isTV: false, count: 18)
        async let tvShows = doubanService.fetchHotCollection(isTV: true, count: 18)
        let (m, t) = await (movies, tvShows)
        guard !Task.isCancelled else { return }
        if !m.isEmpty { store.doubanHotMovies = m }
        if !t.isEmpty { store.doubanHotTV = t }
        hasAttemptedDoubanLoad = true
        prefetchHomeArtwork()
    }

    private var missingHistoryPosterKey: String {
        store.watchHistory.prefix(10)
            .map(\.id)
            .joined(separator: ",")
    }

    /// Silently fetches missing posters for the "继续观看" row (once per
    /// item per session) so search/netdisk records stop showing placeholders.
    private func backfillHistoryPostersIfNeeded() async {
        let missing = store.watchHistory.prefix(10).filter {
            ($0.item.posterURL ?? "").isEmpty && !attemptedHistoryPosterIDs.contains($0.id) && !$0.item.isDemo
        }
        guard !missing.isEmpty else { return }
        let cred = store.activeMetadataCredential()
        for record in missing {
            guard !Task.isCancelled else { return }
            let match = await metadataService.scrapeBestMatch(
                title: record.item.title,
                subtitle: record.item.subtitle,
                episodeTitle: record.episodeTitle,
                year: record.item.year,
                mode: store.settings.metadataMode,
                tmdbAPIKey: cred.apiKey,
                proxyURL: cred.proxyURL,
                requirePoster: true
            )
            guard !Task.isCancelled else { return }
            attemptedHistoryPosterIDs.insert(record.id)
            if let match {
                store.applyMetadata(match, to: record.id)
            }
        }
    }
}

/// Diagonal light sweep used by the home skeletons. One shared phase
/// state per block; under Reduce Motion it renders nothing at all.
private struct HomeSkeletonShimmer: View {
    let reduceMotion: Bool
    let scheme: ColorScheme
    @State private var phase: CGFloat = -1

    var body: some View {
        GeometryReader { geo in
            if !reduceMotion {
                LinearGradient(
                    colors: [
                        .clear,
                        Color.white.opacity(scheme == .dark ? 0.10 : 0.45),
                        .clear
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: max(geo.size.width * 0.6, 40))
                .offset(x: phase * (geo.size.width + max(geo.size.width * 0.6, 40)))
                .onAppear {
                    withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: false)) {
                        phase = 1
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }
}
