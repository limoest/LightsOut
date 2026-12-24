import AppKit
import SwiftUI

struct TrackingView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var scheme

    enum Filter: String, CaseIterable, Identifiable {
        case wish = "想看"
        case watching = "在看"
        case watched = "看过"
        case favorites = "收藏"
        case history = "历史"
        var id: String { rawValue }
    }

    enum SortOption: String, CaseIterable, Identifiable {
        case recent
        case ratingDesc
        case yearDesc
        case yearAsc
        case userRatingDesc
        case titleAsc

        var id: String { rawValue }

        var title: String {
            switch self {
            case .recent: "最近添加"
            case .ratingDesc: "评分从高到低"
            case .yearDesc: "年份从新到旧"
            case .yearAsc: "年份从旧到新"
            case .userRatingDesc: "我的评分从高到低"
            case .titleAsc: "片名排序"
            }
        }

        var shortLabel: String {
            switch self {
            case .recent: "最近添加"
            case .ratingDesc: "评分最高"
            case .yearDesc: "年份最新"
            case .yearAsc: "年份最早"
            case .userRatingDesc: "我的评分"
            case .titleAsc: "片名排序"
            }
        }
    }

    /// Favourites grouped by kind (no model change; pure view filter).
    enum FavoriteKindFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case movie = "电影"
        case series = "剧集"
        case anime = "动画"
        case other = "其他"
        var id: String { rawValue }

        func matches(_ item: MediaItem) -> Bool {
            switch self {
            case .all: true
            case .movie: item.kind == .movie
            case .series: item.kind == .series
            case .anime: item.kind == .anime
            case .other: item.kind != .movie && item.kind != .series && item.kind != .anime
            }
        }
    }

    /// Simple type filter for the Douban tabs （想看 / 在看 / 看过）, shown as a
    /// capsule menu next to the sort control. Douban sync only stores
    /// `kind == .movie / .series` (subject type movie/tv), so 纪录片 / 动画 /
    /// 综艺 are derived from the stored `genres` （豆瓣类型字段， e.g. 纪录片、
    /// 动画、真人秀）, which the Rexxar sync saves on every entry. Entries from
    /// the desktop-HTML fallback have no genres and fall back to 电影/剧集.
    /// Each item maps to exactly one category, so menu counts add up to 全部.
    enum TypeFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case movie = "电影"
        case series = "剧集"
        case documentary = "纪录片"
        case anime = "动画"
        case variety = "综艺"
        var id: String { rawValue }

        /// The single category an item belongs to, or nil for kinds the
        /// filter doesn't offer (e.g. local video files — shown under 全部）.
        /// Genre wins over kind: a documentary series is 纪录片， not 剧集.
        static func category(for item: MediaItem) -> TypeFilter? {
            let genres = Set(item.genres.map { $0.trimmingCharacters(in: .whitespaces) })
            if item.kind == .documentary || genres.contains("纪录片") { return .documentary }
            if item.kind == .anime || genres.contains("动画") { return .anime }
            if item.kind == .variety || !genres.isDisjoint(with: ["真人秀", "脱口秀", "综艺"]) { return .variety }
            switch item.kind {
            case .movie: return .movie
            case .series: return .series
            case .documentary: return .documentary
            case .anime: return .anime
            case .variety: return .variety
            case .file: return nil
            }
        }

        func matches(_ item: MediaItem) -> Bool {
            self == .all || Self.category(for: item) == self
        }

        /// Order-preserving, so it composes with whatever sort ran first.
        func filtering<T>(_ items: [T], item: (T) -> MediaItem) -> [T] {
            guard self != .all else { return items }
            return items.filter { matches(item($0)) }
        }

        static func counts(for items: [MediaItem]) -> [TypeFilter: Int] {
            var result: [TypeFilter: Int] = [.all: items.count]
            for item in items {
                if let category = category(for: item) {
                    result[category, default: 0] += 1
                }
            }
            return result
        }
    }

    @State private var filter: Filter = .wish
    @State private var showClearHistoryConfirm: Bool = false
    /// Entry awaiting the 取消标记 confirmation (destructive: it also
    /// removes the mark from the user's Douban account).
    @State private var pendingDoubanUnmarkEntry: DoubanEntry?
    @State private var favoriteKindFilter: FavoriteKindFilter = .all
    /// Session-only (not persisted): a stale 纪录片 filter hiding most of the
    /// list on next launch would read as missing data. Kept across tab
    /// switches so it applies within whichever Douban tab is showing.
    @State private var typeFilter: TypeFilter = .all
    // Batch selection (favourites / history)
    @State private var isSelectingFavorites: Bool = false
    @State private var selectedFavoriteIDs: Set<String> = []
    @State private var showBatchUnfavoriteConfirm: Bool = false
    @State private var isSelectingHistory: Bool = false
    @State private var selectedHistoryIDs: Set<String> = []
    @State private var showBatchDeleteHistoryConfirm: Bool = false
    @AppStorage("lightsout.trackingSortOption") private var sortOptionRaw: String = SortOption.recent.rawValue
    @Namespace private var segmentNS

    private var sortOption: SortOption {
        SortOption(rawValue: sortOptionRaw) ?? .recent
    }

    private var availableSortOptions: [SortOption] {
        switch filter {
        case .watching, .watched:
            return SortOption.allCases
        case .wish, .favorites, .history:
            return SortOption.allCases.filter { $0 != .userRatingDesc }
        }
    }

    private var doubanWishEntries: [DoubanEntry] {
        sortedDouban(store.doubanEntries.filter { $0.status == .wish })
    }

    private var doubanWatchingEntries: [DoubanEntry] {
        sortedDouban(store.doubanEntries.filter { $0.status == .watching })
    }

    private var doubanWatchedEntries: [DoubanEntry] {
        sortedDouban(store.doubanEntries.filter { $0.status == .watched })
    }

    private var sortedFavorites: [MediaItem] {
        sortedMediaItems(store.favorites)
    }

    private var sortedHistory: [WatchRecord] {
        sortedRecords(store.watchHistory)
    }

    private var localWatchingRecords: [WatchRecord] {
        sortedRecords(store.watchHistory.filter { $0.progress < 0.96 })
    }

    var body: some View {
        // Compute only the visible category's sorted list, once per render.
        // Previously tabCount(for:) sorted every category on every body
        // evaluation, and the watching/favorites/history lists were each
        // re-sorted several times within a single pass.
        let counts = tabCounts
        let currentDoubanEntries: [DoubanEntry] = switch filter {
        case .wish: doubanWishEntries
        case .watching: doubanWatchingEntries
        case .watched: doubanWatchedEntries
        case .favorites, .history: []
        }
        let currentWatchingRecords = filter == .watching ? localWatchingRecords : []
        let currentFavorites = filter == .favorites ? sortedFavorites : []
        let currentHistory = filter == .history ? sortedHistory : []
        // Type filter runs after sorting (order-preserving), within the
        // current tab only. On 在看 it covers both the local playback
        // records and the Douban entries, so counts include both.
        let visibleDoubanEntries = typeFilter.filtering(currentDoubanEntries) { $0.item }
        let visibleWatchingRecords = typeFilter.filtering(currentWatchingRecords) { $0.item }
        let typeCounts = TypeFilter.counts(
            for: currentDoubanEntries.map(\.item) + currentWatchingRecords.map(\.item)
        )
        return ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                // Header
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("追剧")
                            .font(.system(size: 32, weight: .bold))
                            .tracking(-0.6)
                            .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                        Text("豆瓣想看 / 在看 / 看过、收藏与观看进度都统一收在这里。")
                            .font(.system(size: 13))
                            .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                    }
                    Spacer()

                    if filter == .favorites && !store.favorites.isEmpty {
                        Button(isSelectingFavorites ? "完成" : "选择") {
                            withAnimation(LightsOutMotion.crisp) {
                                isSelectingFavorites.toggle()
                                if !isSelectingFavorites { selectedFavoriteIDs.removeAll() }
                            }
                        }
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(LightsOutTheme.subtleCard(for: scheme), in: .capsule)
                        .buttonStyle(.plain)
                        .help(isSelectingFavorites ? "退出多选" : "多选批量取消收藏")
                    } else if filter == .history && !store.watchHistory.isEmpty {
                        HStack(spacing: 8) {
                            Button(isSelectingHistory ? "完成" : "选择") {
                                withAnimation(LightsOutMotion.crisp) {
                                    isSelectingHistory.toggle()
                                    if !isSelectingHistory { selectedHistoryIDs.removeAll() }
                                }
                            }
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(LightsOutTheme.subtleCard(for: scheme), in: .capsule)
                            .buttonStyle(.plain)
                            .help(isSelectingHistory ? "退出多选" : "多选批量删除")
                            Button("清空历史") {
                                showClearHistoryConfirm = true
                            }
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.red.opacity(0.85))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(Color.red.opacity(0.10), in: .capsule)
                            .buttonStyle(.plain)
                        }
                    } else if filter == .wish || filter == .watching || filter == .watched {
                        HStack(spacing: 8) {
                            if !store.hasDoubanCookie && store.settings.doubanUserID.isEmpty {
                                Button("登录豆瓣") {
                                    store.isDoubanLoginPresented = true
                                }
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(Color(red: 0.20, green: 0.72, blue: 0.44), in: .capsule)
                                .buttonStyle(.plain)
                            }
                            Button {
                                Task { await store.syncDoubanAll() }
                            } label: {
                                Label(store.isSyncingDouban ? "同步中…" : "同步豆瓣", systemImage: "arrow.trianglehead.2.clockwise")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(Color(red: 0.20, green: 0.72, blue: 0.44))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                                    .background(Color(red: 0.20, green: 0.72, blue: 0.44).opacity(0.12), in: .capsule)
                            }
                            .buttonStyle(.plain)
                            // Marking and syncing are mutually exclusive:
                            // a sync must not race a write + verification.
                            .disabled(store.isSyncingDouban || store.isMarkingDouban)
                        }
                    }
                }
                .padding(.top, 46)

                // Single clean segmented capsule + trailing sort picker
                HStack(alignment: .center, spacing: 12) {
                    HStack(spacing: 4) {
                        ForEach(Filter.allCases) { option in
                            let isActive = filter == option
                            let badgeCount = counts[option]
                            Button {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                    filter = option
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Text(option.rawValue)
                                    if let badgeCount, badgeCount > 0 {
                                        Text("\(badgeCount)")
                                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                            .foregroundStyle(isActive ? LightsOutTheme.accentText(for: scheme) : LightsOutTheme.tertiaryText(for: scheme))
                                            .contentTransition(.numericText())
                                            .animation(.easeInOut(duration: 0.18), value: badgeCount)
                                    }
                                }
                                .font(.system(size: 13, weight: isActive ? .semibold : .medium))
                                .foregroundStyle(isActive ? LightsOutTheme.primaryText(for: scheme) : LightsOutTheme.secondaryText(for: scheme))
                                .padding(.horizontal, 16)
                                .padding(.vertical, 7)
                                .background {
                                    if isActive {
                                        Capsule()
                                            .fill(LightsOutTheme.elevatedCard(for: scheme))
                                            .shadow(color: Color.black.opacity(scheme == .dark ? 0.35 : 0.08), radius: 6, y: 2)
                                            .matchedGeometryEffect(id: "tracking-segment", in: segmentNS)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(4)
                    .background(LightsOutTheme.subtleCard(for: scheme), in: .capsule)

                    Spacer(minLength: 0)

                    // 收藏 already has its own kind chips and 历史 is local
                    // playback, so the type menu only sits on the Douban tabs.
                    if filter == .wish || filter == .watching || filter == .watched {
                        typeFilterMenu(counts: typeCounts)
                    }

                    Menu {
                        ForEach(availableSortOptions) { option in
                            Button {
                                // Reordering a lazy grid under animation is
                                // expensive and janky; apply instantly.
                                sortOptionRaw = option.rawValue
                            } label: {
                                if sortOption == option {
                                    Label(option.title, systemImage: "checkmark")
                                } else {
                                    Text(option.title)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.up.arrow.down")
                                .font(.system(size: 11.5, weight: .semibold))
                            Text(effectiveSortLabel)
                                .font(.system(size: 12.5, weight: .medium))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .opacity(0.65)
                        }
                        .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                        .padding(.horizontal, 13)
                        .padding(.vertical, 7.5)
                        .background(LightsOutTheme.subtleCard(for: scheme), in: .capsule)
                        .overlay(
                            Capsule()
                                .strokeBorder(LightsOutTheme.cardBorder(for: scheme), lineWidth: 0.7)
                        )
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("选择排序方式")
                    .accessibilityLabel("排序方式，当前\(effectiveSortLabel)")
                }

                // Content
                Group {
                    switch filter {
                case .wish:
                    if !currentDoubanEntries.isEmpty && visibleDoubanEntries.isEmpty {
                        typeFilterEmptyState
                    } else {
                        doubanGrid(
                            entries: visibleDoubanEntries,
                            emptyTitle: "还没有同步豆瓣「想看」",
                            emptyMessage: "点击右上角「登录豆瓣」或前往「我的」填写豆瓣 ID，即可同步你的全部想看片单；点海报可一键搜索网盘资源。"
                        )
                    }

                case .watching:
                    if currentWatchingRecords.isEmpty && currentDoubanEntries.isEmpty {
                        emptyState(icon: "play.tv", title: "还没有正在看的影片", message: "打开任意影片开始播放，或同步豆瓣「在看」记录，都会出现在这里。")
                    } else if visibleWatchingRecords.isEmpty && visibleDoubanEntries.isEmpty {
                        typeFilterEmptyState
                    } else {
                        VStack(alignment: .leading, spacing: 22) {
                            if !visibleWatchingRecords.isEmpty {
                                Text("播放进度")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                                historyList(visibleWatchingRecords)
                            }
                            if !visibleDoubanEntries.isEmpty {
                                Text("豆瓣在看")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                                doubanPosterGrid(visibleDoubanEntries)
                            }
                        }
                    }

                case .watched:
                    if !currentDoubanEntries.isEmpty && visibleDoubanEntries.isEmpty {
                        typeFilterEmptyState
                    } else {
                        doubanGrid(
                            entries: visibleDoubanEntries,
                            emptyTitle: "还没有同步豆瓣「看过」",
                            emptyMessage: "点击右上角「同步豆瓣」即可拉取你标记过「看过」的全部电影与剧集。"
                        )
                    }

                case .favorites:
                    if currentFavorites.isEmpty {
                        emptyState(icon: "bookmark", title: "收藏清单还是空的", message: "在首页或详情页点击「追剧」，就能把想看的片子先收起来。")
                    } else {
                        let visibleFavorites = currentFavorites.filter { favoriteKindFilter.matches($0) }
                        VStack(alignment: .leading, spacing: 16) {
                            favoriteKindChips(all: currentFavorites)
                            if isSelectingFavorites {
                                selectionBar(
                                    selectedCount: selectedFavoriteIDs.count,
                                    totalCount: visibleFavorites.count,
                                    actionTitle: "批量取消收藏",
                                    onSelectAll: { selectedFavoriteIDs = Set(visibleFavorites.map { $0.id }) },
                                    onClearSelection: { selectedFavoriteIDs.removeAll() },
                                    onAction: { showBatchUnfavoriteConfirm = true },
                                    onExit: {
                                        withAnimation(LightsOutMotion.crisp) {
                                            isSelectingFavorites = false
                                            selectedFavoriteIDs.removeAll()
                                        }
                                    }
                                )
                                .transition(.opacity.combined(with: .move(edge: .top)))
                            }
                            if visibleFavorites.isEmpty {
                                emptyState(icon: "bookmark", title: "这个类型还没有收藏", message: "换个类型看看，或去首页把想看的片子收进来。")
                            } else {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 166, maximum: 205), spacing: 18)],
                            spacing: 22
                        ) {
                            ForEach(visibleFavorites) { item in
                                selectableFavoriteCard(item)
                            }
                        }
                            }
                        }
                        .animation(LightsOutMotion.crisp, value: isSelectingFavorites)
                    }

                case .history:
                    if currentHistory.isEmpty {
                        emptyState(icon: "clock", title: "暂无观看历史", message: "看过的剧集和电影会按时间倒序排列在这里。")
                    } else {
                        VStack(alignment: .leading, spacing: 16) {
                            if isSelectingHistory {
                                selectionBar(
                                    selectedCount: selectedHistoryIDs.count,
                                    totalCount: currentHistory.count,
                                    actionTitle: "批量删除",
                                    onSelectAll: { selectedHistoryIDs = Set(currentHistory.map { $0.id }) },
                                    onClearSelection: { selectedHistoryIDs.removeAll() },
                                    onAction: { showBatchDeleteHistoryConfirm = true },
                                    onExit: {
                                        withAnimation(LightsOutMotion.crisp) {
                                            isSelectingHistory = false
                                            selectedHistoryIDs.removeAll()
                                        }
                                    }
                                )
                                .transition(.opacity.combined(with: .move(edge: .top)))
                            }
                            historyList(currentHistory, selectable: isSelectingHistory)
                        }
                        .animation(LightsOutMotion.crisp, value: isSelectingHistory)
                    }
                }
                }
                // No .id(filter): switching categories crossfades in place
                // instead of destroying and rebuilding the whole grid
                // (which also threw away scroll position and re-ran the
                // poster loading path).
                .transition(.opacity)
                .animation(.easeInOut(duration: 0.18), value: filter)
            }
            .padding(.horizontal, 32)
            .padding(.bottom, 120)
        }
        .confirmationDialog(
            "清空全部观看历史？",
            isPresented: $showClearHistoryConfirm,
            titleVisibility: .visible
        ) {
            Button("清空历史", role: .destructive) {
                withAnimation(LightsOutMotion.crisp) {
                    store.clearHistory()
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("共 \(store.watchHistory.count) 条记录将被删除，播放进度也会一并清除，此操作无法撤销。")
        }
        .confirmationDialog(
            pendingDoubanUnmarkEntry.map { "取消《\($0.item.title)》的豆瓣标记？" } ?? "取消豆瓣标记？",
            isPresented: Binding(
                get: { pendingDoubanUnmarkEntry != nil },
                set: { if !$0 { pendingDoubanUnmarkEntry = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let entry = pendingDoubanUnmarkEntry {
                Button("取消豆瓣标记", role: .destructive) {
                    pendingDoubanUnmarkEntry = nil
                    Task { await store.unmarkDouban(entry: entry) }
                }
            }
            Button("取消", role: .cancel) {
                pendingDoubanUnmarkEntry = nil
            }
        } message: {
            if let entry = pendingDoubanUnmarkEntry {
                Text(AppStore.doubanUnmarkWarning(for: entry))
            }
        }
        .confirmationDialog(
            "取消收藏选中的 \(selectedFavoriteIDs.count) 部？",
            isPresented: $showBatchUnfavoriteConfirm,
            titleVisibility: .visible
        ) {
            Button("批量取消收藏", role: .destructive) {
                let ids = selectedFavoriteIDs
                let removed = store.favorites.filter { ids.contains($0.id) }.count
                withAnimation(LightsOutMotion.crisp) {
                    store.favorites.removeAll { ids.contains($0.id) }
                    selectedFavoriteIDs.removeAll()
                    isSelectingFavorites = false
                }
                if removed > 0 {
                    store.showToast("已取消收藏 \(removed) 部")
                }
            }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog(
            "删除选中的 \(selectedHistoryIDs.count) 条记录？",
            isPresented: $showBatchDeleteHistoryConfirm,
            titleVisibility: .visible
        ) {
            Button("批量删除", role: .destructive) {
                let ids = selectedHistoryIDs
                let removed = store.watchHistory.filter { ids.contains($0.id) }.count
                withAnimation(LightsOutMotion.crisp) {
                    store.watchHistory.removeAll { ids.contains($0.id) }
                    selectedHistoryIDs.removeAll()
                    isSelectingHistory = false
                }
                if removed > 0 {
                    store.showToast("已删除 \(removed) 条记录")
                }
            }
            Button("取消", role: .cancel) {}
        }
        .onChange(of: filter) { _, _ in
            // Leaving a tab ends any batch selection in progress.
            isSelectingFavorites = false
            selectedFavoriteIDs.removeAll()
            isSelectingHistory = false
            selectedHistoryIDs.removeAll()
        }
        .onChange(of: favoriteKindFilter) { _, _ in
            // Hidden selections must not survive a kind switch: batch
            // unfavorite would otherwise delete items the user can't see.
            selectedFavoriteIDs.removeAll()
        }
        .onChange(of: store.favorites.map(\.id)) { _, validIDs in
            let validSet = Set(validIDs)
            selectedFavoriteIDs.formIntersection(validSet)
            if favoriteKindFilter != .all,
               !store.favorites.contains(where: { favoriteKindFilter.matches($0) }) {
                favoriteKindFilter = .all
            }
        }
        .onChange(of: store.watchHistory.map(\.id)) { _, validIDs in
            selectedHistoryIDs.formIntersection(Set(validIDs))
        }
    }

    /// Badge counts in a single pass over the entries — no sorting,
    /// no per-tab re-filtering. History intentionally has no badge.
    private var tabCounts: [Filter: Int] {
        var wish = 0
        var watching = 0
        var watched = 0
        for entry in store.doubanEntries {
            switch entry.status {
            case .wish: wish += 1
            case .watching: watching += 1
            case .watched: watched += 1
            }
        }
        var localWatching = 0
        for record in store.watchHistory where record.progress < 0.96 {
            localWatching += 1
        }
        return [
            .wish: wish,
            .watching: watching + localWatching,
            .watched: watched,
            .favorites: store.favorites.count
        ]
    }

    private var effectiveSortOption: SortOption {
        availableSortOptions.contains(sortOption) ? sortOption : .recent
    }

    private var effectiveSortLabel: String {
        effectiveSortOption.shortLabel
    }

    private func sortedDouban(_ entries: [DoubanEntry]) -> [DoubanEntry] {
        switch effectiveSortOption {
        case .recent:
            return entries.sorted { lhs, rhs in
                let ld = lhs.markedDateText ?? ""
                let rd = rhs.markedDateText ?? ""
                if ld != rd { return ld > rd }
                return compareTitle(lhs.item.title, rhs.item.title)
            }
        case .ratingDesc:
            return entries.sorted { lhs, rhs in
                let lr = lhs.item.rating ?? -1
                let rr = rhs.item.rating ?? -1
                if lr != rr { return lr > rr }
                return (lhs.markedDateText ?? "") > (rhs.markedDateText ?? "")
            }
        case .yearDesc:
            return entries.sorted { lhs, rhs in
                let ly = lhs.item.year ?? -1
                let ry = rhs.item.year ?? -1
                if ly != ry { return ly > ry }
                return (lhs.item.rating ?? -1) > (rhs.item.rating ?? -1)
            }
        case .yearAsc:
            return entries.sorted { lhs, rhs in
                let ly = lhs.item.year ?? Int.max
                let ry = rhs.item.year ?? Int.max
                if ly != ry { return ly < ry }
                return (lhs.item.rating ?? -1) > (rhs.item.rating ?? -1)
            }
        case .userRatingDesc:
            return entries.sorted { lhs, rhs in
                let lu = lhs.userRating ?? -1
                let ru = rhs.userRating ?? -1
                if lu != ru { return lu > ru }
                return (lhs.item.rating ?? -1) > (rhs.item.rating ?? -1)
            }
        case .titleAsc:
            return entries.sorted { compareTitle($0.item.title, $1.item.title) }
        }
    }

    private func sortedMediaItems(_ items: [MediaItem]) -> [MediaItem] {
        switch effectiveSortOption {
        case .recent, .userRatingDesc:
            return items
        case .ratingDesc:
            return items.sorted { ($0.rating ?? -1) > ($1.rating ?? -1) }
        case .yearDesc:
            return items.sorted {
                let ly = $0.year ?? -1
                let ry = $1.year ?? -1
                return ly != ry ? ly > ry : ($0.rating ?? -1) > ($1.rating ?? -1)
            }
        case .yearAsc:
            return items.sorted {
                let ly = $0.year ?? Int.max
                let ry = $1.year ?? Int.max
                return ly != ry ? ly < ry : ($0.rating ?? -1) > ($1.rating ?? -1)
            }
        case .titleAsc:
            return items.sorted { compareTitle($0.title, $1.title) }
        }
    }

    private func sortedRecords(_ records: [WatchRecord]) -> [WatchRecord] {
        switch effectiveSortOption {
        case .recent, .userRatingDesc:
            return records.sorted { $0.lastWatchedAt > $1.lastWatchedAt }
        case .ratingDesc:
            return records.sorted {
                let lr = $0.item.rating ?? -1
                let rr = $1.item.rating ?? -1
                return lr != rr ? lr > rr : $0.lastWatchedAt > $1.lastWatchedAt
            }
        case .yearDesc:
            return records.sorted {
                let ly = $0.item.year ?? -1
                let ry = $1.item.year ?? -1
                return ly != ry ? ly > ry : $0.lastWatchedAt > $1.lastWatchedAt
            }
        case .yearAsc:
            return records.sorted {
                let ly = $0.item.year ?? Int.max
                let ry = $1.item.year ?? Int.max
                return ly != ry ? ly < ry : $0.lastWatchedAt > $1.lastWatchedAt
            }
        case .titleAsc:
            return records.sorted { compareTitle($0.item.title, $1.item.title) }
        }
    }

    private func compareTitle(_ lhs: String, _ rhs: String) -> Bool {
        lhs.compare(rhs, options: [.numeric, .caseInsensitive], locale: Locale(identifier: "zh-Hans")) == .orderedAscending
    }

    // MARK: - Douban type filter

    /// Capsule menu matching the sort control beside it. Counts are for the
    /// current tab, so the user can see a category is empty before picking it.
    private func typeFilterMenu(counts: [TypeFilter: Int]) -> some View {
        Menu {
            ForEach(TypeFilter.allCases) { option in
                Button {
                    // Instant, like sorting: animating a lazy-grid reflow is janky.
                    typeFilter = option
                } label: {
                    if typeFilter == option {
                        Label("\(option.rawValue) · \(counts[option] ?? 0)", systemImage: "checkmark")
                    } else {
                        Text("\(option.rawValue) · \(counts[option] ?? 0)")
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(.system(size: 11.5, weight: .semibold))
                Text(typeFilter == .all ? "全部类型" : typeFilter.rawValue)
                    .font(.system(size: 12.5, weight: .medium))
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .opacity(0.65)
            }
            .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
            .padding(.horizontal, 13)
            .padding(.vertical, 7.5)
            .background(LightsOutTheme.subtleCard(for: scheme), in: .capsule)
            .overlay(
                Capsule()
                    .strokeBorder(LightsOutTheme.cardBorder(for: scheme), lineWidth: 0.7)
            )
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("按类型筛选")
        .accessibilityLabel("类型筛选，当前\(typeFilter == .all ? "全部类型" : typeFilter.rawValue)")
    }

    /// Shown when the tab has entries but none in the selected type — kept
    /// distinct from the "not synced yet" empty states, with a one-tap reset.
    private var typeFilterEmptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(LightsOutTheme.tertiaryText(for: scheme))
            Text("该分类下暂无内容")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
            Text("当前标签下没有「\(typeFilter.rawValue)」类型的条目，换个类型或查看全部。")
                .font(.system(size: 13))
                .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            Button("查看全部类型") {
                typeFilter = .all
            }
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(LightsOutTheme.subtleCard(for: scheme), in: .capsule)
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 80)
    }

    // MARK: - Favourites kind chips + batch selection

    private func favoriteKindChips(all: [MediaItem]) -> some View {
        HStack(spacing: 8) {
            ForEach(FavoriteKindFilter.allCases) { kind in
                let count = all.filter { kind.matches($0) }.count
                if kind == .all || count > 0 || favoriteKindFilter == kind {
                    let isActive = favoriteKindFilter == kind
                    Button {
                        favoriteKindFilter = kind
                    } label: {
                        HStack(spacing: 5) {
                            Text(kind.rawValue)
                            Text("\(count)")
                                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(isActive ? LightsOutTheme.accentText(for: scheme) : LightsOutTheme.tertiaryText(for: scheme))
                                .contentTransition(.numericText())
                        }
                        .font(.system(size: 12.5, weight: isActive ? .semibold : .medium))
                        .foregroundStyle(isActive ? LightsOutTheme.primaryText(for: scheme) : LightsOutTheme.secondaryText(for: scheme))
                        .padding(.horizontal, 13)
                        .padding(.vertical, 6)
                        .background(isActive ? LightsOutTheme.elevatedCard(for: scheme) : LightsOutTheme.subtleCard(for: scheme), in: .capsule)
                        .overlay(Capsule().strokeBorder(LightsOutTheme.cardBorder(for: scheme), lineWidth: isActive ? 0.9 : 0.5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("按类型筛选：\(kind.rawValue)，\(count) 部")
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func selectionBar(
        selectedCount: Int,
        totalCount: Int,
        actionTitle: String,
        onSelectAll: @escaping () -> Void,
        onClearSelection: @escaping () -> Void,
        onAction: @escaping () -> Void,
        onExit: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 10) {
            Text(selectedCount == 0 ? "点选要操作的项目" : "已选 \(selectedCount) 项")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                .contentTransition(.numericText())
            Spacer()
            Button(selectedCount >= totalCount && totalCount > 0 ? "取消全选" : "全选") {
                withAnimation(LightsOutMotion.crisp) {
                    if selectedCount >= totalCount && totalCount > 0 {
                        onClearSelection()
                    } else {
                        onSelectAll()
                    }
                }
            }
            .font(.system(size: 12.5, weight: .medium))
            .buttonStyle(.plain)
            .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
            Button(actionTitle, role: .destructive) { onAction() }
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(selectedCount == 0 ? Color.secondary : Color.red.opacity(0.9))
                .padding(.horizontal, 13)
                .padding(.vertical, 6)
                .background(Color.red.opacity(selectedCount == 0 ? 0.05 : 0.12), in: .capsule)
                .buttonStyle(.plain)
                .disabled(selectedCount == 0)
            Button("退出", action: onExit)
                .font(.system(size: 12.5, weight: .medium))
                .buttonStyle(.plain)
                .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(LightsOutTheme.subtleCard(for: scheme), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(LightsOutTheme.cardBorder(for: scheme), lineWidth: 0.7))
    }

    private func selectionCheck(isSelected: Bool) -> some View {
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 21, weight: .semibold))
            .foregroundStyle(isSelected ? LightsOutTheme.accent : Color.white.opacity(0.9))
            .background(Circle().fill(Color.black.opacity(isSelected ? 0.18 : 0.32)))
            .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
            .scaleEffect(isSelected ? 1.08 : 1)
            .animation(LightsOutMotion.crisp, value: isSelected)
    }

    private func selectableFavoriteCard(_ item: MediaItem) -> some View {
        let isSelected = selectedFavoriteIDs.contains(item.id)
        return PosterCard(
            item: item,
            isFavorite: store.isFavorite(item),
            onToggleFavorite: {
                withAnimation(LightsOutMotion.crisp) {
                    store.toggleFavorite(item)
                }
            }
        ) {
            withAnimation(.easeInOut(duration: 0.26)) {
                store.selectedMediaDetail = item
            }
        }
        .allowsHitTesting(!isSelectingFavorites)
        .padding(isSelectingFavorites ? 3 : 0)
        .overlay(alignment: .topTrailing) {
            if isSelectingFavorites {
                selectionCheck(isSelected: isSelected)
                    .padding(10)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .overlay {
            if isSelectingFavorites {
                RoundedRectangle(cornerRadius: 17, style: .continuous)
                    .strokeBorder(isSelected ? LightsOutTheme.accent : Color.clear, lineWidth: 2)
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(LightsOutMotion.crisp) {
                            if isSelected {
                                selectedFavoriteIDs.remove(item.id)
                            } else {
                                selectedFavoriteIDs.insert(item.id)
                            }
                        }
                    }
            }
        }
        // Entry to multi-select is the header 选择 button; a long-press
        // gesture here would fight PosterCard's own button action and
        // open the detail sheet on release.
        .accessibilityLabel(isSelectingFavorites ? "\(item.title)，\(isSelected ? "已选中" : "未选中")" : item.title)
    }

    @ViewBuilder
    private func doubanGrid(entries: [DoubanEntry], emptyTitle: String, emptyMessage: String) -> some View {
        if entries.isEmpty {
            VStack(spacing: 14) {
                Image(systemName: "film.stack")
                    .font(.system(size: 38, weight: .light))
                    .foregroundStyle(LightsOutTheme.tertiaryText(for: scheme))
                Text(emptyTitle)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                Text(emptyMessage)
                    .font(.system(size: 13))
                    .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)
                HStack(spacing: 10) {
                    Button(store.hasDoubanCookie ? "立即同步豆瓣" : "登录豆瓣并同步") {
                        if store.hasDoubanCookie {
                            Task { await store.syncDoubanAll() }
                        } else {
                            store.isDoubanLoginPresented = true
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 0.20, green: 0.72, blue: 0.44))
                    Button("去设置豆瓣 ID") {
                        withAnimation(.easeInOut(duration: 0.24)) {
                            store.selectedTab = .settings
                        }
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 72)
        } else {
            doubanPosterGrid(entries)
        }
    }

    private func doubanPosterGrid(_ entries: [DoubanEntry]) -> some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 166, maximum: 205), spacing: 18)],
            spacing: 22
        ) {
            ForEach(entries) { entry in
                // Only entries with a numeric Douban subject id can be
                // marked back; others get no mark menu at all.
                let isMarkable = DoubanService.extractSubjectID(from: entry.item.id) != nil
                PosterCard(
                    item: entry.item,
                    subtitleOverride: doubanCardSubtitle(for: entry),
                    isFavorite: store.isFavorite(entry.item),
                    onToggleFavorite: { store.toggleFavorite(entry.item) },
                    extraContextMenu: isMarkable
                        ? { AnyView(doubanMarkMenuItems(for: entry)) }
                        : nil
                ) {
                    withAnimation(.easeInOut(duration: 0.26)) {
                        store.selectedMediaDetail = entry.item
                    }
                }
            }
        }
    }

    private func doubanCardSubtitle(for entry: DoubanEntry) -> String {
        var parts: [String] = []
        if let year = entry.item.year { parts.append(String(year)) }
        parts.append(entry.item.kind.label)
        if let u = entry.userRating, u > 0 { parts.append(String(format: "我评 %.0f", u)) }
        return parts.joined(separator: " · ")
    }

    /// Right-click mark actions for a Douban poster: the three statuses
    /// (current one check-marked and disabled), then 取消标记 behind a
    /// confirmation. Status changes write to Douban first and toast the
    /// result; nothing here edits the local list directly. All items
    /// disable while a mark or a sync is in flight.
    @ViewBuilder
    private func doubanMarkMenuItems(for entry: DoubanEntry) -> some View {
        ForEach(DoubanStatus.allCases) { status in
            Button {
                Task { await store.markDouban(entry: entry, to: status) }
            } label: {
                Label(
                    "标为\(status.displayName)",
                    systemImage: entry.status == status
                        ? "checkmark"
                        : doubanStatusIcon(status)
                )
            }
            .disabled(
                entry.status == status
                    || store.isMarkingDouban
                    || store.isSyncingDouban
            )
        }
        Divider()
        Button(role: .destructive) {
            pendingDoubanUnmarkEntry = entry
        } label: {
            Label("取消标记", systemImage: "trash")
        }
        .disabled(store.isMarkingDouban || store.isSyncingDouban)
    }

    private func doubanStatusIcon(_ status: DoubanStatus) -> String {
        switch status {
        case .wish: "bookmark"
        case .watching: "play.circle"
        case .watched: "checkmark.circle"
        }
    }

    private func historyList(_ records: [WatchRecord], selectable: Bool = false) -> some View {
        LazyVStack(spacing: 12) {
            ForEach(records) { record in
                let isSelected = selectable && selectedHistoryIDs.contains(record.id)
                HStack(spacing: 12) {
                    Button {
                        if selectable {
                            withAnimation(LightsOutMotion.crisp) {
                                if isSelected {
                                    selectedHistoryIDs.remove(record.id)
                                } else {
                                    selectedHistoryIDs.insert(record.id)
                                }
                            }
                        } else {
                            withAnimation(.easeInOut(duration: 0.26)) {
                                store.selectedMediaDetail = record.item
                            }
                        }
                    } label: {
                        HStack(spacing: 16) {
                            if selectable {
                                selectionCheck(isSelected: isSelected)
                                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                            }
                            PosterArtworkView(
                                urlString: record.item.backdropURL ?? record.item.posterURL,
                                title: record.item.title,
                                subtitle: nil,
                                palette: record.item.paletteSeed,
                                isBackdrop: true
                            )
                            .frame(width: 148, height: 86)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(LightsOutTheme.cardBorder(for: scheme), lineWidth: 0.7)
                            )

                            VStack(alignment: .leading, spacing: 6) {
                                Text(record.item.title)
                                    .font(.system(size: 15.5, weight: .semibold))
                                    .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                                    .lineLimit(1)

                                Text(record.episodeTitle ?? record.item.kind.label)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                                    .lineLimit(1)

                                HStack(spacing: 10) {
                                    GeometryReader { geo in
                                        ZStack(alignment: .leading) {
                                            Capsule().fill(LightsOutTheme.subtleCard(for: scheme))
                                            if record.progress > 0 {
                                                Capsule()
                                                    .fill(LightsOutTheme.accentGradient())
                                                    .frame(width: max(6, geo.size.width * min(max(record.progress, 0), 1)))
                                            }
                                        }
                                    }
                                    .frame(width: 140, height: 4)

                                    Text(record.formattedProgress)
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundStyle(LightsOutTheme.tertiaryText(for: scheme))
                                }
                            }

                            Spacer()

                            Text(record.lastWatchedAt.formatted(.relative(presentation: .named)))
                                .font(.system(size: 11.5))
                                .foregroundStyle(LightsOutTheme.tertiaryText(for: scheme))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if !selectable {
                        Button {
                            withAnimation(LightsOutMotion.crisp) {
                                store.removeHistory(id: record.id)
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(LightsOutTheme.tertiaryText(for: scheme))
                                .frame(width: 28, height: 28)
                                .background(LightsOutTheme.subtleCard(for: scheme), in: .circle)
                        }
                        .buttonStyle(.plain)
                        .help("删除这条观看记录")
                        .accessibilityLabel("删除《\(record.item.title)》的观看记录")
                    }
                }
                .padding(12)
                .background(LightsOutTheme.elevatedCard(for: scheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(isSelected ? LightsOutTheme.accent : LightsOutTheme.cardBorder(for: scheme), lineWidth: isSelected ? 1.6 : 0.7)
                )
                .animation(LightsOutMotion.crisp, value: isSelected)
                .contextMenu {
                    if !selectable {
                        Button {
                            withAnimation(.easeInOut(duration: 0.26)) {
                                store.selectedMediaDetail = record.item
                            }
                        } label: {
                            Label("继续播放", systemImage: "play.fill")
                        }
                        Button {
                            store.toggleFavorite(record.item)
                        } label: {
                            Label(
                                store.isFavorite(record.item) ? "取消收藏" : "收藏",
                                systemImage: store.isFavorite(record.item) ? "bookmark.slash" : "bookmark"
                            )
                        }
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(record.item.title, forType: .string)
                            store.showToast("已复制片名")
                        } label: {
                            Label("复制片名", systemImage: "doc.on.doc")
                        }
                        Divider()
                        Button(role: .destructive) {
                            withAnimation(LightsOutMotion.crisp) {
                                store.removeHistory(id: record.id)
                            }
                        } label: {
                            Label("删除记录", systemImage: "trash")
                        }
                    }
                }
            }
        }
    }

    private func emptyState(icon: String, title: String, message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(LightsOutTheme.tertiaryText(for: scheme))
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 80)
    }
}
