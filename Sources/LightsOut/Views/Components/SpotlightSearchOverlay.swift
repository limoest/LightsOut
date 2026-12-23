import SwiftUI

struct SpotlightSearchOverlay: View {
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var scheme

    @State private var query: String = ""
    @State private var results: [NetdiskResult] = []
    @State private var isSearching: Bool = false
    @State private var isParsingShare: Bool = false
    @State private var searchErrors: [String] = []
    @State private var selectedFilter: String = "全部"
    @State private var selectedSourceID: UUID? = nil
    @State private var hasSearched: Bool = false
    @State private var searchTask: Task<Void, Never>?
    @State private var parseTask: Task<Void, Never>?
    /// Bumped whenever a share parse is superseded or cancelled, so a stale
    /// parse can never pop the detail sheet after the user moved on.
    @State private var parseGeneration: Int = 0
    @FocusState private var isFieldFocused: Bool

    private let filters = ["全部", "夸克", "4K", "HDR", "杜比", "原画"]
    private let aggregator = SearchAggregator()
    private let metadataService = MetadataService()

    private var enabledSources: [SearchSourceConfig] {
        store.settings.searchSources.filter(\.isEnabled)
    }

    private var activeSearchSources: [SearchSourceConfig] {
        guard let selectedSourceID,
              let picked = enabledSources.first(where: { $0.id == selectedSourceID }) else {
            return enabledSources
        }
        return [picked]
    }

    private var detectedShare: (pwdID: String, passcode: String?, normalizedURL: String)? {
        TitleParser.extractQuarkShare(from: query)
    }

    private var filteredResults: [NetdiskResult] {
        switch selectedFilter {
        case "全部": results
        case "夸克": results.filter { $0.provider == .quark }
        default: results.filter { $0.qualityTags.contains(selectedFilter) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
                // Search header
                HStack(spacing: 12) {
                    ZStack {
                        if isSearching || isParsingShare {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(LightsOutTheme.accent)
                        }
                    }
                    .frame(width: 22, height: 22)

                    TextField("搜索影片，或直接粘贴夸克分享链接…", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                        .focused($isFieldFocused)
                        .onSubmit {
                            submitQuery()
                        }

                    if !query.isEmpty {
                        Button {
                            searchTask?.cancel()
                            cancelParse()
                            isSearching = false
                            query = ""
                            results = []
                            searchErrors = []
                            hasSearched = false
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(LightsOutTheme.secondaryText(for: scheme).opacity(0.65))
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        submitQuery()
                    } label: {
                        Text(detectedShare != nil ? "解析" : "搜索")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(LightsOutTheme.accentGradient(), in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSearching || isParsingShare)

                    Button {
                        dismiss()
                    } label: {
                        Text("ESC")
                            .font(.system(size: 10.5, weight: .bold, design: .rounded))
                            .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4.5)
                            .background(
                                scheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06),
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)

                Divider().opacity(0.45)

                // Multi-source switcher (only visible when 2+ sources are enabled)
                if enabledSources.count >= 2 && detectedShare == nil {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            sourceSwitchChip(title: "全部源 (\(enabledSources.count))", sourceID: nil)
                            ForEach(enabledSources) { src in
                                sourceSwitchChip(title: src.name, sourceID: src.id)
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                    }
                    Divider().opacity(0.35)
                }

                // Detected Quark share link banner
                if let share = detectedShare {
                    HStack(spacing: 12) {
                        Image(systemName: "link.circle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(CloudDriveProvider.quark.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("已识别到夸克网盘分享链接")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                            Text(share.passcode.map { "\(share.normalizedURL) · 提取码 \($0)" } ?? share.normalizedURL)
                                .font(.system(size: 11.5))
                                .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                                .lineLimit(1)
                        }
                        Spacer()
                        Button {
                            parsePastedShare(share.normalizedURL, passcode: share.passcode)
                        } label: {
                            HStack(spacing: 5) {
                                if isParsingShare {
                                    ProgressView().controlSize(.small)
                                }
                                Text(isParsingShare ? "解析中…" : "立即解析")
                                    .font(.system(size: 12.5, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(CloudDriveProvider.quark.accentColor, in: .capsule)
                        }
                        .buttonStyle(.plain)
                        .disabled(isParsingShare)
                    }
                    .padding(14)
                    .background(CloudDriveProvider.quark.accentColor.opacity(scheme == .dark ? 0.14 : 0.08))
                }

                // Filter chips when showing results
                if !results.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(filters, id: \.self) { chip in
                                let active = selectedFilter == chip
                                Button {
                                    withAnimation(.spring(response: 0.25, dampingFraction: 0.82)) {
                                        selectedFilter = chip
                                    }
                                } label: {
                                    Text(chip)
                                        .font(.system(size: 12, weight: active ? .semibold : .medium))
                                        .foregroundStyle(active ? .white : LightsOutTheme.secondaryText(for: scheme))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 5)
                                        .background(
                                            active ? LightsOutTheme.accent : LightsOutTheme.subtleCard(for: scheme),
                                            in: .capsule
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                            Spacer()
                            Text("共 \(filteredResults.count) 条")
                                .font(.system(size: 11.5))
                                .foregroundStyle(LightsOutTheme.tertiaryText(for: scheme))
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                    }
                    Divider().opacity(0.35)
                }

                // Body area
                if isSearching {
                    VStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.regular)
                        Text("正在并发搜索网盘资源…")
                            .font(.system(size: 13))
                            .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                    }
                    .frame(maxWidth: .infinity, minHeight: 320, maxHeight: 320)
                } else if !filteredResults.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if !searchErrors.isEmpty {
                                searchErrorBanner
                            }
                            LazyVStack(spacing: 8) {
                                ForEach(filteredResults) { result in
                                    resultRow(result)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                        }
                    }
                    .frame(maxHeight: 420)
                } else if hasSearched {
                    VStack(spacing: 12) {
                        if !searchErrors.isEmpty {
                            searchErrorBanner
                                .padding(.bottom, 8)
                        }
                        Spacer(minLength: 0)
                        VStack(spacing: 10) {
                            Image(systemName: store.settings.searchSources.filter(\.isEnabled).isEmpty ? "tray" : "magnifyingglass")
                                .font(.system(size: 32))
                                .foregroundStyle(LightsOutTheme.tertiaryText(for: scheme))
                            if store.settings.searchSources.filter(\.isEnabled).isEmpty {
                                Text("尚未配置搜索源")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                                Text("你可以直接粘贴夸克分享链接立即解析，或前往「我的 → 搜索」添加第三方聚合 / CMS 接口。")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                                    .multilineTextAlignment(.center)
                                    .frame(maxWidth: 420)
                                Button("去添加搜索源") {
                                    dismiss()
                                    withAnimation(.easeInOut(duration: 0.24)) {
                                        store.selectedTab = .settings
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(LightsOutTheme.accent)
                                .padding(.top, 4)
                            } else {
                                Text("没有找到匹配的资源")
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                                Text("可以换个关键词，或尝试切换到「全部」筛选。")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, minHeight: 320, maxHeight: 360)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            if !searchErrors.isEmpty {
                                searchErrorBanner
                            }
                            // Idle state: recent searches + helpful quick actions
                            if !store.settings.recentSearches.isEmpty {
                                HStack {
                                    Text("最近搜索")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                                    Spacer()
                                    Button("清空") {
                                        store.settings.recentSearches.removeAll()
                                    }
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(LightsOutTheme.tertiaryText(for: scheme))
                                    .buttonStyle(.plain)
                                }
                                FlowChipRow(chips: store.settings.recentSearches) { chip in
                                    query = chip
                                    submitQuery()
                                }
                            }

                            HStack(spacing: 10) {
                                quickTipCard(
                                    icon: "link",
                                    title: "粘贴夸克分享链接",
                                    detail: "支持自动识别提取码，解析后即可原画播放"
                                )
                                Button {
                                    dismiss()
                                    withAnimation(.easeInOut(duration: 0.24)) {
                                        store.selectedTab = .settings
                                    }
                                } label: {
                                    quickTipCard(
                                        icon: "square.stack.3d.up.fill",
                                        title: "多源并发聚合",
                                        detail: store.settings.searchSources.isEmpty
                                            ? "点此去「我的」添加第三方搜索或 CMS 接口"
                                            : "当前已启用 \(enabledSources.count) 个搜索源，点此管理"
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(18)
                    }
                    .frame(maxHeight: 420)
                }
            }
            .frame(width: 700)
            .background {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(.regularMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .fill(
                                scheme == .dark
                                    ? Color(red: 0.09, green: 0.10, blue: 0.13).opacity(0.84)
                                    : Color.white.opacity(0.88)
                            )
                    )
            }
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(
                        scheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.09),
                        lineWidth: 0.8
                    )
            )
            .shadow(color: Color.black.opacity(scheme == .dark ? 0.55 : 0.22), radius: 38, y: 18)
            .padding(.horizontal, 28)
            .padding(.bottom, 40)
        .onAppear {
            if !store.pendingSearchQuery.isEmpty {
                query = store.pendingSearchQuery
                store.pendingSearchQuery = ""
                submitQuery()
            }
            isFieldFocused = true
        }
        .onKeyPress(.escape) {
            dismiss()
            return .handled
        }
        .onDisappear {
            // Covers dismissal paths that bypass dismiss() (e.g. tapping outside):
            // nothing may pop up after the overlay is gone.
            searchTask?.cancel()
            cancelParse()
        }
    }

    private var searchErrorBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(searchErrors, id: \.self) { err in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(scheme == .dark ? Color.orange : Color(red: 0.78, green: 0.36, blue: 0.02))
                        .padding(.top, 1)
                    Text(err)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(scheme == .dark ? Color(red: 1.0, green: 0.80, blue: 0.50) : Color(red: 0.56, green: 0.25, blue: 0.0))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    Color.orange.opacity(scheme == .dark ? 0.16 : 0.10),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.orange.opacity(scheme == .dark ? 0.32 : 0.24), lineWidth: 0.7)
                )
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
    }

    private func resultRow(_ result: NetdiskResult) -> some View {
        Button {
            openResult(result)
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(result.provider.accentColor.opacity(0.18))
                        .frame(width: 44, height: 44)
                    Image(systemName: result.provider == .quark ? "cloud.fill" : "play.rectangle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(result.provider.accentColor)
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text(result.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        Text(result.provider.displayName)
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(result.provider.accentColor, in: .capsule)

                        ForEach(result.qualityTags.prefix(3), id: \.self) { tag in
                            QualityBadge(text: tag)
                        }

                        if let size = result.sizeText, !size.isEmpty {
                            Text(size)
                                .font(.system(size: 11))
                                .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                        }

                        Text(result.sourceName)
                            .font(.system(size: 11))
                            .foregroundStyle(LightsOutTheme.tertiaryText(for: scheme))
                            .lineLimit(1)
                    }
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(LightsOutTheme.tertiaryText(for: scheme))
            }
            .padding(11)
            .background(
                scheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.035),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func quickTipCard(icon: String, title: String, detail: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(LightsOutTheme.accent)
                .frame(width: 34, height: 34)
                .background(LightsOutTheme.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(LightsOutTheme.subtleCard(for: scheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func submitQuery() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let share = TitleParser.extractQuarkShare(from: trimmed) {
            parsePastedShare(share.normalizedURL, passcode: share.passcode)
            return
        }

        store.addRecentSearch(trimmed)
        searchTask?.cancel()
        cancelParse()
        isSearching = true
        hasSearched = true
        searchErrors = []
        let targetSources = activeSearchSources
        let onlyQuark = store.settings.onlyFilterQuarkByDefault

        searchTask = Task {
            let outcome = await aggregator.searchAll(
                keyword: trimmed,
                sources: targetSources,
                onlyQuark: onlyQuark
            )
            guard !Task.isCancelled else { return }
            results = outcome.results
            searchErrors = outcome.errors
            isSearching = false
        }
    }

    private func sourceSwitchChip(title: String, sourceID: UUID?) -> some View {
        let active = selectedSourceID == sourceID
        return Button {
            guard selectedSourceID != sourceID else { return }
            withAnimation(.easeInOut(duration: 0.18)) {
                selectedSourceID = sourceID
            }
            if hasSearched && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                submitQuery()
            }
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? LightsOutTheme.accent : LightsOutTheme.secondaryText(for: scheme))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    active ? LightsOutTheme.accent.opacity(0.14) : LightsOutTheme.subtleCard(for: scheme),
                    in: .capsule
                )
        }
        .buttonStyle(.plain)
    }

    /// Invalidates any in-flight share parse: its result must not touch UI state.
    private func cancelParse() {
        parseGeneration += 1
        parseTask?.cancel()
        parseTask = nil
        isParsingShare = false
    }

    private func parsePastedShare(_ urlString: String, passcode: String?) {
        // Ignore repeat taps / Enter while a parse is already running.
        guard !isParsingShare else { return }
        guard let cookie = store.quarkCookie, !cookie.isEmpty else {
            store.showToast("请先登录网盘账号后再解析分享链接", isError: true)
            store.isQuarkLoginPresented = true
            return
        }
        isParsingShare = true
        parseGeneration += 1
        let generation = parseGeneration
        parseTask = Task {
            do {
                let listing = try await QuarkClient.shared.parseShare(urlString: urlString, passcode: passcode, cookie: cookie)
                guard !Task.isCancelled else { return }
                let parsed = TitleParser.parse(listing.title)
                let episodes = listing.files.enumerated().map { idx, file in
                    MediaEpisode(
                        id: "share-\(listing.pwdID)-\(file.id)",
                        index: idx + 1,
                        title: file.name,
                        durationSeconds: file.durationSeconds,
                        fileId: file.id,
                        shareFidToken: file.shareFidToken,
                        sizeBytes: file.sizeBytes
                    )
                }
                let line = MediaSourceLine(
                    id: "line-\(listing.pwdID)",
                    title: listing.title,
                    sourceName: "分享链接直连",
                    provider: .quark,
                    shareURL: urlString,
                    directPlayURL: nil,
                    passcode: passcode,
                    sharePwdID: listing.pwdID,
                    shareStoken: listing.stoken,
                    qualityTags: parsed.qualityTags,
                    sizeText: nil,
                    updatedAtText: nil,
                    episodes: episodes
                )
                let metaCred = store.activeMetadataCredential()
                let scraped = await metadataService.scrapeMetadata(
                    title: parsed.cleanTitle,
                    year: parsed.year,
                    mode: store.settings.metadataMode,
                    tmdbAPIKey: metaCred.apiKey,
                    proxyURL: metaCred.proxyURL
                )
                let item = MediaItem(
                    id: "quark-share-\(listing.pwdID)",
                    title: scraped?.title ?? parsed.cleanTitle,
                    subtitle: listing.title,
                    year: scraped?.year ?? parsed.year,
                    kind: scraped?.kind ?? (episodes.count > 1 ? .series : .movie),
                    rating: scraped?.rating,
                    overview: scraped?.overview ?? "已从夸克分享链接解析出 \(episodes.count) 个视频文件，点击即可选择剧集播放。",
                    genres: scraped?.genres ?? [],
                    qualityTags: parsed.qualityTags,
                    posterURL: scraped?.posterURL,
                    backdropURL: scraped?.backdropURL,
                    tmdbID: scraped?.tmdbID,
                    sourceLines: [line],
                    paletteSeed: PaletteSeed.cinemaPresets[Int(StableID.fnv1a64(listing.pwdID) % UInt64(PaletteSeed.cinemaPresets.count))]
                )
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    // Superseded or dismissed while parsing: drop the result.
                    guard generation == parseGeneration else { return }
                    isParsingShare = false
                    parseTask = nil
                    withAnimation(.easeInOut(duration: 0.26)) {
                        store.isSearchPresented = false
                        store.selectedMediaDetail = item
                    }
                    if listing.truncated {
                        store.showToast("分享内容较多，可能未全部显示")
                    }
                }
            } catch {
                await MainActor.run {
                    guard generation == parseGeneration else { return }
                    isParsingShare = false
                    parseTask = nil
                    store.showToast(error.localizedDescription, isError: true)
                }
            }
        }
    }

    private func openResult(_ result: NetdiskResult) {
        cancelParse()
        let grouped = results.filter { $0.cleanTitle.caseInsensitiveCompare(result.cleanTitle) == .orderedSame }
        let lines = (grouped.isEmpty ? [result] : grouped).map { res in
            MediaSourceLine(
                id: res.id,
                title: res.title,
                sourceName: res.sourceName,
                provider: res.provider,
                shareURL: res.shareURL,
                directPlayURL: res.directPlayURL,
                passcode: res.passcode,
                qualityTags: res.qualityTags,
                sizeText: res.sizeText,
                updatedAtText: res.updatedAtText,
                episodes: res.rawEpisodes
            )
        }
        let item = MediaItem(
            id: "search-\(result.cleanTitle.lowercased())",
            title: result.cleanTitle,
            subtitle: result.title,
            year: result.year,
            kind: result.rawEpisodes.count > 1 ? .series : .movie,
            rating: nil,
            overview: result.overview ?? "点击下方线路或剧集即可解析并播放。可点击「自动匹配海报」获取更高清的封面与简介。",
            genres: [],
            qualityTags: result.qualityTags,
            posterURL: result.posterURL,
            backdropURL: result.posterURL,
            sourceLines: lines,
            paletteSeed: PaletteSeed.cinemaPresets[Int(StableID.fnv1a64(result.cleanTitle) % UInt64(PaletteSeed.cinemaPresets.count))]
        )
        withAnimation(.easeInOut(duration: 0.26)) {
            store.isSearchPresented = false
            store.selectedMediaDetail = item
        }
    }

    private func dismiss() {
        searchTask?.cancel()
        cancelParse()
        withAnimation(.easeInOut(duration: 0.26)) {
            store.isSearchPresented = false
        }
    }
}

private struct FlowChipRow: View {
    let chips: [String]
    let onTap: (String) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(chips, id: \.self) { chip in
                    Button {
                        onTap(chip)
                    } label: {
                        Text(chip)
                            .font(.system(size: 12.5))
                            .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(LightsOutTheme.subtleCard(for: scheme), in: .capsule)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
