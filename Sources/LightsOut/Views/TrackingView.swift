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

    @State private var filter: Filter = .wish
    @State private var showClearHistoryConfirm: Bool = false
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

                    if filter == .history && !store.watchHistory.isEmpty {
                        Button("清空历史") {
                            showClearHistoryConfirm = true
                        }
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.red.opacity(0.85))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Color.red.opacity(0.10), in: .capsule)
                        .buttonStyle(.plain)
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
                            .disabled(store.isSyncingDouban)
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
                                            .foregroundStyle(isActive ? LightsOutTheme.accent : LightsOutTheme.tertiaryText(for: scheme))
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
                    doubanGrid(
                        entries: currentDoubanEntries,
                        emptyTitle: "还没有同步豆瓣「想看」",
                        emptyMessage: "点击右上角「登录豆瓣」或前往「我的」填写豆瓣 ID，即可同步你的全部想看片单；点海报可一键搜索网盘资源。"
                    )

                case .watching:
                    if currentWatchingRecords.isEmpty && currentDoubanEntries.isEmpty {
                        emptyState(icon: "play.tv", title: "还没有正在看的影片", message: "打开任意影片开始播放，或同步豆瓣「在看」记录，都会出现在这里。")
                    } else {
                        VStack(alignment: .leading, spacing: 22) {
                            if !currentWatchingRecords.isEmpty {
                                Text("播放进度")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                                historyList(currentWatchingRecords)
                            }
                            if !currentDoubanEntries.isEmpty {
                                Text("豆瓣在看")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                                doubanPosterGrid(currentDoubanEntries)
                            }
                        }
                    }

                case .watched:
                    doubanGrid(
                        entries: currentDoubanEntries,
                        emptyTitle: "还没有同步豆瓣「看过」",
                        emptyMessage: "点击右上角「同步豆瓣」即可拉取你标记过「看过」的全部电影与剧集。"
                    )

                case .favorites:
                    if currentFavorites.isEmpty {
                        emptyState(icon: "bookmark", title: "收藏清单还是空的", message: "在首页或详情页点击「追剧」，就能把想看的片子先收起来。")
                    } else {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 166, maximum: 205), spacing: 18)],
                            spacing: 22
                        ) {
                            ForEach(currentFavorites) { item in
                                // PosterCard's built-in context menu covers
                                // open / toggle favourite / copy title.
                                PosterCard(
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
                            }
                        }
                    }

                case .history:
                    if currentHistory.isEmpty {
                        emptyState(icon: "clock", title: "暂无观看历史", message: "看过的剧集和电影会按时间倒序排列在这里。")
                    } else {
                        historyList(currentHistory)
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
            default: break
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
                PosterCard(
                    item: entry.item,
                    subtitleOverride: doubanCardSubtitle(for: entry),
                    isFavorite: store.isFavorite(entry.item),
                    onToggleFavorite: { store.toggleFavorite(entry.item) }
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

    private func historyList(_ records: [WatchRecord]) -> some View {
        LazyVStack(spacing: 12) {
            ForEach(records) { record in
                Button {
                    withAnimation(.easeInOut(duration: 0.26)) {
                        store.selectedMediaDetail = record.item
                    }
                } label: {
                    HStack(spacing: 16) {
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
                                        Capsule()
                                            .fill(LightsOutTheme.accentGradient())
                                            .frame(width: max(6, geo.size.width * record.progress))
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
                    .padding(12)
                    .background(LightsOutTheme.elevatedCard(for: scheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(LightsOutTheme.cardBorder(for: scheme), lineWidth: 0.7)
                    )
                }
                .buttonStyle(.plain)
                .contextMenu {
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
