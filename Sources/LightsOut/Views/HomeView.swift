import SwiftUI

struct HomeView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var scheme

    private enum DoubanHotTab: String, CaseIterable, Identifiable {
        case movie = "电影"
        case tv = "剧集"
        var id: String { rawValue }
    }

    @State private var doubanHotTab: DoubanHotTab = .movie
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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if !heroItems.isEmpty {
                    HeroCarouselView(
                        items: heroItems,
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
                } else {
                    emptyHeroHeader
                }

                VStack(alignment: .leading, spacing: 32) {
                    // Continue watching row
                    if !store.watchHistory.isEmpty {
                        sectionHeader(title: "继续观看", subtitle: "从上次停下的那一秒接着看") {
                            Button("查看全部") {
                                withAnimation(.easeInOut(duration: 0.24)) {
                                    store.selectedTab = .tracking
                                }
                            }
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(LightsOutTheme.accent)
                            .buttonStyle(.plain)
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 16) {
                                ForEach(store.watchHistory.prefix(10)) { record in
                                    PosterCard(
                                        item: record.item,
                                        progress: record.progress,
                                        subtitleOverride: record.episodeTitle.map { "\($0) · \(record.formattedProgress)" } ?? record.formattedProgress,
                                        onTap: {
                                            withAnimation(.easeInOut(duration: 0.26)) {
                                                store.selectedMediaDetail = record.item
                                            }
                                        }
                                    )
                                }
                            }
                            .padding(.horizontal, 32)
                        }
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
                                        withAnimation(.easeInOut(duration: 0.22)) {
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

                        if store.isRefreshingDoubanHot && activeDoubanHotItems.isEmpty {
                            HStack(spacing: 10) {
                                ProgressView().controlSize(.small)
                                Text("正在加载豆瓣热门…")
                                    .font(.system(size: 13))
                                    .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                            }
                            .padding(.horizontal, 32)
                            .padding(.vertical, 28)
                        } else if !activeDoubanHotItems.isEmpty {
                            LazyVGrid(
                                columns: [GridItem(.adaptive(minimum: 166, maximum: 205), spacing: 18)],
                                spacing: 22
                            ) {
                                ForEach(activeDoubanHotItems) { item in
                                    PosterCard(item: item) {
                                        withAnimation(.easeInOut(duration: 0.26)) {
                                            store.selectedMediaDetail = item
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 32)
                            .id(doubanHotTab)
                            .transition(.opacity)
                            .animation(.easeInOut(duration: 0.22), value: doubanHotTab)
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
                            if store.settings.metadataMode == .tmdb && !store.tmdbAPIKey.isEmpty {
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
                                PosterCard(item: item) {
                                    withAnimation(.easeInOut(duration: 0.26)) {
                                        store.selectedMediaDetail = item
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 32)
                    }
                }
                .padding(.bottom, 120) // clearance for floating Liquid Glass bar
            }
        }
        .ignoresSafeArea(edges: .top)
        .task(id: "\(store.settings.metadataMode.rawValue)-\(store.tmdbAPIKey.count)-\(store.settings.metadataProxyURL)") {
            await refreshTrending()
        }
        .task {
            await refreshDoubanHot(force: false)
        }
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

    private func refreshTrending() async {
        let cred = store.activeMetadataCredential()
        guard store.settings.metadataMode == .tmdb, !cred.apiKey.isEmpty else {
            store.homeBackdropItems = []
            return
        }
        store.isRefreshingHome = true
        let items = await metadataService.fetchHomeTrending(
            mode: store.settings.metadataMode,
            tmdbAPIKey: cred.apiKey,
            proxyURL: cred.proxyURL
        )
        store.homeBackdropItems = items
        store.isRefreshingHome = false
    }

    private func refreshDoubanHot(force: Bool) async {
        if !force && !store.doubanHotMovies.isEmpty && !store.doubanHotTV.isEmpty {
            return
        }
        store.isRefreshingDoubanHot = true
        async let movies = doubanService.fetchHotCollection(isTV: false, count: 18)
        async let tvShows = doubanService.fetchHotCollection(isTV: true, count: 18)
        let (m, t) = await (movies, tvShows)
        if !m.isEmpty { store.doubanHotMovies = m }
        if !t.isEmpty { store.doubanHotTV = t }
        store.isRefreshingDoubanHot = false
    }
}
