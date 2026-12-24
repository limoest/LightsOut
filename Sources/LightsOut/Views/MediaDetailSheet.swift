import AppKit
import SwiftUI

struct MediaDetailSheet: View {
    @State var item: MediaItem
    let onClose: () -> Void

    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var scheme

    @State private var selectedLineID: String?
    @State private var parsedEpisodesByLine: [String: [MediaEpisode]] = [:]
    @State private var shareTokensByLine: [String: (pwdID: String, stoken: String)] = [:]
    @State private var isParsingLine: Bool = false
    /// Incremented whenever a line parse starts or the user switches lines.
    /// A parse that finishes after being superseded may still cache its
    /// episodes under its own line id, but must not auto-play or touch the
    /// visible state of the line the user has since selected.
    @State private var parseGeneration: Int = 0
    @State private var isStartingPlay: Bool = false
    @State private var isScraping: Bool = false
    @State private var isLoadingDoubanDetail: Bool = false
    @State private var doubanMetaLine: String?
    @State private var doubanComment: String?
    @State private var statusError: String?
    /// Line ids whose share listing hit the parse cap, so the episode
    /// list may be incomplete and should say so quietly.
    @State private var truncatedLineIDs: Set<String> = []
    @State private var isCheckingLines: Bool = false
    /// Entry awaiting the 取消标记 confirmation (also removes the mark
    /// from the user's Douban account).
    @State private var pendingDoubanUnmarkEntry: DoubanEntry?
    @State private var checkLinesTask: Task<Void, Never>?
    /// Bumped when the sheet closes, and cleared presentation flag, so an
    /// async play/parse that finishes after dismissal cannot resurrect
    /// the player. Checked after every await in `playEpisode`.
    @State private var sheetGeneration: Int = 0
    @State private var isSheetPresented: Bool = true
    @State private var showHiddenDeadLines: Bool = false
    @State private var measuredContentHeight: CGFloat?

    private let metadataService = MetadataService()
    private let doubanService = DoubanService()

    private var visibleLines: [MediaSourceLine] {
        if showHiddenDeadLines {
            return item.sourceLines
        }
        return item.sourceLines.filter { line in
            guard let url = line.shareURL else { return true }
            return !store.invalidShareURLs.contains(url)
        }
    }

    private var hiddenDeadCount: Int {
        item.sourceLines.filter { line in
            guard let url = line.shareURL else { return false }
            return store.invalidShareURLs.contains(url)
        }.count
    }

    private var activeLine: MediaSourceLine? {
        if let selectedLineID, let found = visibleLines.first(where: { $0.id == selectedLineID }) {
            return found
        }
        return visibleLines.first
    }

    private var activeEpisodes: [MediaEpisode] {
        guard let line = activeLine else { return [] }
        if let parsed = parsedEpisodesByLine[line.id], !parsed.isEmpty {
            return parsed
        }
        return line.episodes
    }

    private var hasWidescreenBackdrop: Bool {
        guard let bg = item.backdropURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !bg.isEmpty else {
            return false
        }
        return bg != item.posterURL
    }

    private func resolvedCardHeight(maxHeight: CGFloat) -> CGFloat {
        let fallback: CGFloat = hasWidescreenBackdrop ? 430 : 376
        return min(measuredContentHeight ?? fallback, maxHeight)
    }

    private func shouldScroll(maxHeight: CGFloat) -> Bool {
        (measuredContentHeight ?? 0) > maxHeight
    }

    // MARK: - Continue watching

    private var historyRecord: WatchRecord? {
        store.historyRecord(for: item.id)
    }

    private var savedEpisodeIndex: Int? {
        historyRecord.flatMap { AppStore.savedEpisodeIndex(in: $0) }
    }

    /// The episode the user left off at, matched in the active line first
    /// by exact id, then by episode index across lines.
    private func matchedEpisode(in episodes: [MediaEpisode]) -> MediaEpisode? {
        guard let record = historyRecord else { return nil }
        if let episodeID = record.episodeID,
           let exact = episodes.first(where: { $0.id == episodeID }) {
            return exact
        }
        guard let index = savedEpisodeIndex else { return nil }
        return episodes.first(where: { $0.index == index })
            ?? episodes.first(where: { AppStore.episodeNumber(in: $0.title) == index })
    }

    private var continueEpisode: MediaEpisode? {
        guard let ep = matchedEpisode(in: activeEpisodes),
              store.resumePosition(for: item.id, episode: ep) > 5 else { return nil }
        return ep
    }

    private func isCurrentEpisode(_ ep: MediaEpisode) -> Bool {
        matchedEpisode(in: [ep]) != nil
    }

    private func isWatchedEpisode(_ ep: MediaEpisode) -> Bool {
        guard let record = historyRecord, let index = savedEpisodeIndex else { return false }
        if ep.index < index { return true }
        return ep.index == index
            && AppStore.isFinished(positionSeconds: record.positionSeconds, durationSeconds: record.durationSeconds)
    }

    /// Watched fraction for the episode cell progress bar: finished or
    /// earlier episodes are full, the current one shows real progress,
    /// untouched episodes have no bar.
    private func episodeProgress(_ ep: MediaEpisode) -> Double? {
        guard let record = historyRecord, let index = savedEpisodeIndex else { return nil }
        if ep.index < index { return 1 }
        guard ep.index == index else { return nil }
        if AppStore.isFinished(positionSeconds: record.positionSeconds, durationSeconds: record.durationSeconds) {
            return 1
        }
        let fraction = record.progress
        return fraction > 0.01 ? min(max(fraction, 0), 1) : nil
    }

    private static func formatResumeTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    /// True only while this exact detail is still the presented one.
    /// The store check covers dismissal paths that bypass this view
    /// (backdrop tap / Esc in ContentView) before `onDisappear` runs.
    private func isStillPresented(generation: Int) -> Bool {
        isSheetPresented
            && generation == sheetGeneration
            && store.selectedMediaDetail?.id == item.id
    }

    /// Close initiated from inside the sheet: invalidate in-flight async
    /// work first, then dismiss.
    private func closeSheet() {
        sheetGeneration += 1
        isSheetPresented = false
        onClose()
    }

    var body: some View {
        GeometryReader { proxy in
            // Card follows the window: never wider than 740, never closer
            // than 32pt to either edge; height capped relative to window.
            let cardWidth = min(740, max(320, proxy.size.width - 64))
            let maxCardHeight = min(620, max(360, proxy.size.height - 64))
            card(width: cardWidth, maxHeight: maxCardHeight)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func card(width: CGFloat, maxHeight: CGFloat) -> some View {
        ScrollView {
            cardBody
                .frame(width: width, alignment: .topLeading)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { newHeight in
                    guard newHeight > 1 else { return }
                    if measuredContentHeight == nil {
                        measuredContentHeight = newHeight
                    } else if abs((measuredContentHeight ?? 0) - newHeight) > 0.5 {
                        withAnimation(LightsOutMotion.fluid) {
                            measuredContentHeight = newHeight
                        }
                    }
                }
        }
        .contentMargins(0, for: .scrollContent)
        .scrollDisabled(!shouldScroll(maxHeight: maxHeight))
        .scrollIndicators(shouldScroll(maxHeight: maxHeight) ? .automatic : .hidden)
        .frame(width: width, height: resolvedCardHeight(maxHeight: maxHeight))
        .background {
            PreBlurredArtworkView(
                primaryURL: hasWidescreenBackdrop ? item.backdropURL : item.posterURL,
                fallbackURL: item.posterURL,
                palette: item.paletteSeed,
                radius: hasWidescreenBackdrop ? 12 : 20
            )
            .overlay(
                LinearGradient(
                    stops: [
                        .init(color: Color.black.opacity(hasWidescreenBackdrop ? 0.18 : 0.30), location: 0.0),
                        .init(color: Color.black.opacity(hasWidescreenBackdrop ? 0.44 : 0.50), location: 0.52),
                        .init(color: Color.black.opacity(0.66), location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
        .overlay(alignment: .topTrailing) {
            Button(action: closeSheet) {
                Image(systemName: "xmark")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .glassEffect(.regular.tint(Color.black.opacity(0.28)).interactive(), in: .circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭详情")
            .help("关闭")
            .padding(16)
        }
        .environment(\.colorScheme, .dark)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.9)
        )
        .shadow(color: .black.opacity(0.52), radius: 38, y: 18)
        .onAppear {
            isSheetPresented = true
            if item.sourceLines.isEmpty, item.id.hasPrefix("drive-item-") {
                let fid = String(item.id.dropFirst("drive-item-".count))
                if !fid.isEmpty {
                    let epTitle = item.subtitle ?? item.title
                    let ep = MediaEpisode(id: "drive-\(fid)", index: 1, title: epTitle, fileId: fid)
                    let line = MediaSourceLine(
                        id: "drive-line-\(fid)",
                        title: epTitle,
                        sourceName: "我的网盘",
                        provider: .quark,
                        shareURL: nil,
                        directPlayURL: nil,
                        passcode: nil,
                        qualityTags: item.qualityTags,
                        sizeText: nil,
                        updatedAtText: nil,
                        episodes: [ep]
                    )
                    item.sourceLines = [line]
                }
            }
            for line in item.sourceLines {
                if !line.episodes.isEmpty {
                    parsedEpisodesByLine[line.id] = line.episodes
                }
                if let pwdID = line.sharePwdID, let stoken = line.shareStoken, !pwdID.isEmpty, !stoken.isEmpty {
                    shareTokensByLine[line.id] = (pwdID, stoken)
                }
            }
            // Reopen on the line the user last watched from, when still visible.
            if let lastLineID = historyRecord?.sourceLineID,
               visibleLines.contains(where: { $0.id == lastLineID }) {
                selectedLineID = lastLineID
            } else {
                selectedLineID = visibleLines.first?.id
            }
        }
        .onDisappear {
            sheetGeneration += 1
            isSheetPresented = false
            checkLinesTask?.cancel()
            checkLinesTask = nil
        }
        .task(id: item.id) {
            await loadDoubanDetailIfNeeded()
            if (item.posterURL?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true), !item.isDemo {
                await scrapePoster(silent: true)
            }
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
                    Task {
                        await store.unmarkDouban(entry: entry)
                        // Only clear the shown short comment if the mark
                        // really went away; a failed write keeps it.
                        if store.doubanEntry(for: item) == nil {
                            doubanComment = nil
                        }
                    }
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
    }

    private var cardBody: some View {
        VStack(alignment: .leading, spacing: hasWidescreenBackdrop ? 16 : 18) {
            if hasWidescreenBackdrop {
                widescreenHeroHeader
            } else {
                compactPosterHeader
            }

            VStack(alignment: .leading, spacing: 16) {
                actionButtonsRow

                overviewCard

                if let statusError {
                    Label(statusError, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.orange)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.18), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                sourceLinesSection
                episodesSection
            }
            .padding(.horizontal, 26)
            .padding(.bottom, 24)
        }
    }

    private var widescreenHeroHeader: some View {
        Color.clear
            .frame(height: 246)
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
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .white, location: 0.0),
                        .init(color: .white, location: 0.45),
                        .init(color: .clear, location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay(alignment: .bottomLeading) {
                HStack(alignment: .bottom, spacing: 20) {
                    posterThumbnail(width: 124, height: 182)
                    metadataHeaderStack
                }
                .padding(.horizontal, 26)
                .padding(.trailing, 32)
                .padding(.bottom, 10)
            }
    }

    /// Clean side-by-side header for portrait-only sources (e.g. Douban), avoiding cropped repeating text.
    private var compactPosterHeader: some View {
        HStack(alignment: .center, spacing: 22) {
            posterThumbnail(width: 138, height: 202)

            metadataHeaderStack
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 26)
        }
        .padding(.horizontal, 26)
        .padding(.top, 26)
    }

    private func posterThumbnail(width: CGFloat, height: CGFloat) -> some View {
        Color.clear
            .frame(width: width, height: height)
            .overlay {
                PosterArtworkView(
                    urlString: item.posterURL,
                    title: item.title,
                    subtitle: item.year.map(String.init),
                    palette: item.paletteSeed
                )
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.9)
            )
            .shadow(color: .black.opacity(0.48), radius: 18, y: 10)
    }

    private var metadataHeaderStack: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                QualityBadge(text: item.kind.label, prominent: true, onDarkPhoto: true)
                if let rating = item.rating, rating > 0 {
                    Label(String(format: "%.1f", rating), systemImage: "star.fill")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundStyle(LightsOutTheme.accentBright)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.48), in: .capsule)
                }
                if let year = item.year {
                    Text(String(year))
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.95))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.42), in: .capsule)
                }
                ForEach(item.allQualityTags.prefix(3), id: \.self) { tag in
                    QualityBadge(text: tag, onDarkPhoto: true)
                }
            }

            Text(item.title)
                .font(.system(size: 30, weight: .bold))
                .tracking(-0.5)
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.38), radius: 8, y: 2)
                .lineLimit(2)

            if let original = item.bilingualSubtitle {
                Text(original)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white.opacity(0.78))
                    .lineLimit(1)
                    .shadow(color: .black.opacity(0.35), radius: 5, y: 1)
            }

            if !item.genres.isEmpty {
                Text(item.genres.joined(separator: " / "))
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.76))
            }
        }
    }

    private var actionButtonsRow: some View {
        HStack(spacing: 10) {
            Button {
                if let line = activeLine, line.provider != .quark, activeEpisodes.isEmpty, let urlStr = line.shareURL {
                    openExternalShareLine(line, urlString: urlStr)
                } else if let targetEp = continueEpisode ?? activeEpisodes.first {
                    Task { await playEpisode(targetEp) }
                } else if activeLine != nil {
                    Task { await parseSelectedLine(autoPlayFirst: true) }
                } else {
                    store.pendingSearchQuery = item.isDemo ? "" : item.title
                    closeSheet()
                    withAnimation(LightsOutMotion.fluid) {
                        store.isSearchPresented = true
                    }
                }
            } label: {
                HStack(spacing: 7) {
                    if isStartingPlay || isParsingLine {
                        ProgressView().controlSize(.small)
                    } else if let line = activeLine, line.provider != .quark, activeEpisodes.isEmpty, line.shareURL != nil {
                        Image(systemName: "arrow.up.right")
                    } else {
                        Image(systemName: activeLine == nil ? "magnifyingglass" : "play.fill")
                    }
                    Text(primaryButtonTitle)
                        .font(.system(size: 13.5, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 19)
                .padding(.vertical, 10)
                .background(LightsOutTheme.accentGradient(), in: .capsule)
                .shadow(color: LightsOutTheme.accent.opacity(0.36), radius: 12, y: 4)
            }
            .buttonStyle(.plain)
            .disabled(isStartingPlay || isParsingLine)

            Button {
                store.toggleFavorite(item)
            } label: {
                Label(store.isFavorite(item) ? "已收藏" : "收藏", systemImage: store.isFavorite(item) ? "bookmark.fill" : "bookmark")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 15)
                    .padding(.vertical, 9.5)
                    .glassEffect(.regular.tint(Color.black.opacity(0.24)).interactive(), in: .capsule)
            }
            .buttonStyle(.plain)

            doubanMarkMenu

            Button {
                Task { await scrapePoster() }
            } label: {
                Label(isScraping ? "匹配中…" : "自动匹配海报", systemImage: "wand.and.stars")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9.5)
                    .glassEffect(.regular.tint(Color.black.opacity(0.24)).interactive(), in: .capsule)
            }
            .buttonStyle(.plain)
            .disabled(isScraping)

            Button {
                copyShareInfo()
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .glassEffect(.regular.tint(Color.black.opacity(0.24)).interactive(), in: .circle)
            }
            .buttonStyle(.plain)
            .help("复制分享信息（片名、评分、简介）")
            .accessibilityLabel("复制分享信息")
        }
    }

    /// 豆瓣 mark menu, shown only for items with a numeric Douban subject
    /// id (synced entries and hot-list items alike). The label carries
    /// the current status; the menu offers the three statuses (current
    /// check-marked and disabled) and, when marked, 取消标记 behind the
    /// same confirmation as the tracking tabs. Writes go to Douban
    /// first via the store — this view never edits the local list.
    @ViewBuilder
    private var doubanMarkMenu: some View {
        if DoubanService.extractSubjectID(from: item.id) != nil {
            let entry = store.doubanEntry(for: item)
            Menu {
                ForEach(DoubanStatus.allCases) { status in
                    Button {
                        Task { await store.markDouban(item: item, to: status) }
                    } label: {
                        Label(
                            "标为\(status.displayName)",
                            systemImage: entry?.status == status
                                ? "checkmark"
                                : doubanStatusIcon(status)
                        )
                    }
                    .disabled(entry?.status == status)
                }
                if let entry {
                    Divider()
                    Button(role: .destructive) {
                        pendingDoubanUnmarkEntry = entry
                    } label: {
                        Label("取消标记", systemImage: "trash")
                    }
                }
            } label: {
                Label(
                    entry.map { "豆瓣·\($0.status.displayName)" } ?? "标记豆瓣",
                    systemImage: entry == nil ? "bookmark" : "checkmark.circle.fill"
                )
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 9.5)
                .glassEffect(.regular.tint(Color.black.opacity(0.24)).interactive(), in: .capsule)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .disabled(store.isMarkingDouban || store.isSyncingDouban)
            .help("标记到豆瓣（想看 / 在看 / 看过 / 取消标记）")
            .accessibilityLabel(
                entry.map { "豆瓣标记，当前\($0.status.displayName)" } ?? "标记到豆瓣"
            )
        }
    }

    private func doubanStatusIcon(_ status: DoubanStatus) -> String {
        switch status {
        case .wish: "bookmark"
        case .watching: "play.circle"
        case .watched: "checkmark.circle"
        }
    }

    /// Text share card: title, year, rating, genres, overview and the
    /// active line's share link/passcode when there is one. (A rendered
    /// image card would need an offscreen render pass; text pastes
    /// cleanly into WeChat/notes, which is where sharing happens.)
    private func copyShareInfo() {
        var lines: [String] = []
        var headline = "《\(item.title)》"
        if let year = item.year { headline += " (\(year))" }
        lines.append(headline)
        var meta: [String] = [item.kind.label]
        if let rating = item.rating, rating > 0 {
            meta.append(String(format: "评分 %.1f", rating))
        }
        if !item.genres.isEmpty {
            meta.append(item.genres.joined(separator: " / "))
        }
        lines.append(meta.joined(separator: " · "))
        let overview = item.overview.trimmingCharacters(in: .whitespacesAndNewlines)
        if !overview.isEmpty {
            lines.append(overview)
        }
        if let line = activeLine, let shareURL = line.shareURL, !shareURL.isEmpty {
            var linkLine = "资源：\(shareURL)"
            if let passcode = line.passcode, !passcode.isEmpty {
                linkLine += "（提取码 \(passcode)）"
            }
            lines.append(linkLine)
        }
        lines.append("— 由「关灯」分享")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        store.showToast("已复制分享信息")
    }

    private var overviewCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(item.overview)
                .font(.system(size: 13.5))
                .lineSpacing(4.5)
                .foregroundStyle(.white.opacity(0.92))
                .fixedSize(horizontal: false, vertical: true)

            if isLoadingDoubanDetail {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("正在获取豆瓣剧情简介…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.60))
                }
            }

            if let doubanComment, !doubanComment.isEmpty {
                Text("我的短评：\(doubanComment)")
                    .font(.system(size: 12))
                    .foregroundStyle(LightsOutTheme.accentBright.opacity(0.94))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(LightsOutTheme.accent.opacity(0.18), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if let doubanMetaLine, !doubanMetaLine.isEmpty, doubanMetaLine != item.overview {
                Text(doubanMetaLine)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.58))
                    .lineSpacing(3)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.7)
        )
    }

    @ViewBuilder
    private var sourceLinesSection: some View {
        if !item.sourceLines.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Text("网盘线路（\(visibleLines.count)）")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)

                    if hiddenDeadCount > 0 {
                        Button {
                            showHiddenDeadLines.toggle()
                            if let id = selectedLineID, !visibleLines.contains(where: { $0.id == id }) {
                                selectedLineID = visibleLines.first?.id
                            } else if selectedLineID == nil {
                                selectedLineID = visibleLines.first?.id
                            }
                        } label: {
                            Text(showHiddenDeadLines ? "隐藏失效（\(hiddenDeadCount)）" : "已过滤 \(hiddenDeadCount) 条失效")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white.opacity(0.68))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.white.opacity(0.10), in: .capsule)
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer()

                    if item.sourceLines.contains(where: { $0.provider == .quark && $0.shareURL != nil }) {
                        Button {
                            checkLinesTask?.cancel()
                            checkLinesTask = Task { await checkBatchShareLines() }
                        } label: {
                            HStack(spacing: 5) {
                                if isCheckingLines {
                                    ProgressView().controlSize(.mini).tint(.white)
                                } else {
                                    Image(systemName: "checkmark.shield")
                                        .font(.system(size: 11, weight: .semibold))
                                }
                                Text(isCheckingLines ? "检测中…" : "过滤失效")
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4.5)
                            .background(Color.white.opacity(0.14), in: .capsule)
                        }
                        .buttonStyle(.plain)
                        .disabled(isCheckingLines)
                        .help("轻量检测前 12 条夸克分享链接，自动过滤失效/取消分享的线路")
                    }
                }

                if visibleLines.isEmpty {
                    Text("当前所有线路都已失效，可尝试换个关键词重新搜索。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.orange.opacity(0.92))
                        .padding(.vertical, 6)
                } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(visibleLines) { line in
                            let active = activeLine?.id == line.id
                            let isDead = line.shareURL.map { store.invalidShareURLs.contains($0) } ?? false
                            let isVerified = line.shareURL.map { store.verifiedShareURLs.contains($0) } ?? false
                            Button {
                                // Supersede any in-flight parse of the previous line so
                                // its result can't auto-play or overwrite this line's state.
                                parseGeneration += 1
                                isParsingLine = false
                                withAnimation(.easeInOut(duration: 0.22)) {
                                    selectedLineID = line.id
                                }
                                statusError = nil
                                if parsedEpisodesByLine[line.id] == nil && line.episodes.isEmpty && line.shareURL != nil {
                                    Task { await parseSelectedLine(autoPlayFirst: false) }
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(line.provider.displayName)
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(isDead ? Color.gray : line.provider.accentColor, in: .capsule)
                                        Text(line.sourceName)
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(.white.opacity(isDead ? 0.45 : 1))
                                            .lineLimit(1)
                                        Spacer(minLength: 4)
                                        if isVerified {
                                            Circle()
                                                .fill(Color.green)
                                                .frame(width: 6, height: 6)
                                                .help("已验证有效")
                                        } else if isDead {
                                            Text("失效")
                                                .font(.system(size: 9.5, weight: .bold))
                                                .foregroundStyle(.red.opacity(0.9))
                                        }
                                    }
                                    Text(line.title)
                                        .font(.system(size: 11))
                                        .foregroundStyle(.white.opacity(isDead ? 0.35 : 0.75))
                                        .lineLimit(1)
                                }
                                .frame(width: 210, alignment: .leading)
                                .padding(10)
                                .background(
                                    active ? LightsOutTheme.accent.opacity(0.28) : Color.black.opacity(0.26),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(active ? LightsOutTheme.accent : Color.white.opacity(0.16), lineWidth: active ? 1.2 : 0.7)
                                )
                            }
                            .buttonStyle(.plain)
                            .disabled(isStartingPlay)
                        }
                    }
                }
                }
            }
        }
    }

    @ViewBuilder
    private var episodesSection: some View {
        if !activeEpisodes.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("选集（\(activeEpisodes.count)）")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)

                if let line = activeLine, truncatedLineIDs.contains(line.id) {
                    Label("内容较多，可能未全部显示", systemImage: "info.circle")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.65))
                }

                ScrollViewReader { scrollProxy in
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180, maximum: 260), spacing: 10)], spacing: 10) {
                    ForEach(activeEpisodes) { ep in
                        Button {
                            Task { await playEpisode(ep) }
                        } label: {
                            let isCurrent = isCurrentEpisode(ep)
                            let isWatched = isWatchedEpisode(ep)
                            HStack(spacing: 10) {
                                Image(systemName: isWatched && !isCurrent ? "checkmark.circle.fill" : "play.circle.fill")
                                    .font(.system(size: 17))
                                    .foregroundStyle(isWatched && !isCurrent
                                        ? Color.white.opacity(0.45)
                                        : LightsOutTheme.accentBright)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ep.title)
                                        .font(.system(size: 12.5, weight: isCurrent ? .semibold : .medium))
                                        .foregroundStyle(.white.opacity(isWatched && !isCurrent ? 0.62 : 1))
                                        .lineLimit(1)
                                    if isCurrent {
                                        Text("上次看到")
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundStyle(LightsOutTheme.accentBright)
                                    } else if let size = ep.formattedSize {
                                        Text(size)
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.white.opacity(0.65))
                                    }
                                }
                                Spacer(minLength: 0)
                                if isWatched {
                                    Text("已看")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.55))
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(
                                isCurrent ? LightsOutTheme.accent.opacity(0.30) : Color.black.opacity(0.26),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(
                                        isCurrent ? LightsOutTheme.accent : Color.white.opacity(0.12),
                                        lineWidth: isCurrent ? 1.2 : 0.6
                                    )
                            )
                            .overlay(alignment: .bottom) {
                                if let progress = episodeProgress(ep) {
                                    GeometryReader { geo in
                                        ZStack(alignment: .leading) {
                                            Capsule().fill(Color.white.opacity(0.16))
                                            Capsule()
                                                .fill(LightsOutTheme.accentGradient())
                                                .frame(width: max(4, geo.size.width * progress))
                                        }
                                    }
                                    .frame(height: 3)
                                    .padding(.horizontal, 12)
                                    .padding(.bottom, 5)
                                }
                            }
                        }
                        .accessibilityLabel(isCurrentEpisode(ep) ? "\(ep.title)，上次看到" : ep.title)
                        .buttonStyle(.plain)
                        // Prevent double-taps from starting concurrent transfers
                        // that race to set the active playback session.
                        .disabled(isStartingPlay || isParsingLine)
                        .opacity(isStartingPlay || isParsingLine ? 0.55 : 1)
                        .id(ep.id)
                    }
                }
                // Crossfade the whole grid when the line changes.
                .id(activeLine?.id ?? "no-line")
                .transition(.opacity)
                .onAppear {
                    scrollToCurrentEpisode(scrollProxy, animated: false)
                }
                .onChange(of: selectedLineID) { _, _ in
                    scrollToCurrentEpisode(scrollProxy, animated: true)
                }
                .onChange(of: activeEpisodes.count) { _, _ in
                    // Episodes may arrive after an async parse.
                    scrollToCurrentEpisode(scrollProxy, animated: false)
                }
                }
            }
        } else if let line = activeLine, let shareURL = line.shareURL, !isParsingLine {
            if line.provider == .quark {
                Button {
                    Task { await parseSelectedLine(autoPlayFirst: false) }
                } label: {
                    Label("解析该网盘线路里的视频列表", systemImage: "arrow.down.doc")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(LightsOutTheme.accentBright)
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    openExternalShareLine(line, urlString: shareURL)
                } label: {
                    Label(
                        line.passcode.map { "在浏览器打开\(line.provider.displayName)（自动复制提取码 \($0)）" } ?? "在浏览器打开\(line.provider.displayName)分享页",
                        systemImage: "arrow.up.right.square"
                    )
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(LightsOutTheme.accentBright)
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// Bring the last-watched episode into view inside the card scroll
    /// view. Delayed a beat so the grid has laid out (and, on first
    /// open, the card height animation has settled).
    private func scrollToCurrentEpisode(_ proxy: ScrollViewProxy, animated: Bool) {
        guard let ep = matchedEpisode(in: activeEpisodes) else { return }
        // Already near the top of the grid: don't yank the card scroll
        // away from the header just to centre episode 1-2.
        if let position = activeEpisodes.firstIndex(where: { $0.id == ep.id }), position < 6 {
            return
        }
        let targetID = ep.id
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            if animated {
                withAnimation(.easeInOut(duration: 0.35)) {
                    proxy.scrollTo(targetID, anchor: .center)
                }
            } else {
                proxy.scrollTo(targetID, anchor: .center)
            }
        }
    }

    private func loadDoubanDetailIfNeeded() async {
        guard let subjectID = DoubanService.extractSubjectID(from: item.id) else { return }
        // Extract personal comment from Douban sync entries before replacing overview with full synopsis
        let existingParts = item.overview
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if let commentLine = existingParts.first(where: { $0.hasPrefix("我的短评：") }) {
            doubanComment = String(commentLine.dropFirst("我的短评：".count))
        }
        if let infoLine = existingParts.first(where: { !$0.hasPrefix("我的短评：") && !$0.hasPrefix("来自豆瓣") }) {
            doubanMetaLine = infoLine
        }

        isLoadingDoubanDetail = true
        defer { isLoadingDoubanDetail = false }

        guard let detail = await doubanService.fetchSubjectDetail(
            id: subjectID,
            isTV: item.kind == .series,
            cookie: store.doubanCookie
        ), !Task.isCancelled else { return }

        withAnimation(LightsOutMotion.crisp) {
            if let intro = detail.intro, !intro.isEmpty {
                item.overview = intro
            }
            if let originalTitle = detail.originalTitle, !originalTitle.isEmpty,
               (item.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
                item.subtitle = originalTitle
            }
            if item.genres.isEmpty && !detail.genres.isEmpty {
                item.genres = detail.genres
            }
            if let rating = detail.rating, item.rating == nil {
                item.rating = rating
            }
            if let year = detail.year, item.year == nil {
                item.year = year
            }
            if let cardSubtitle = detail.cardSubtitle, !cardSubtitle.isEmpty {
                doubanMetaLine = cardSubtitle
            }
        }
        // Persist Douban synopsis/metadata back to any saved copy in watch history / favorites.
        if detail.intro != nil || detail.rating != nil || detail.year != nil || !detail.genres.isEmpty {
            store.applyMetadata(
                MetadataMatch(
                    tmdbID: item.tmdbID,
                    title: item.title,
                    year: detail.year,
                    rating: detail.rating,
                    overview: detail.intro,
                    posterURL: nil,
                    backdropURL: nil,
                    genres: detail.genres,
                    kind: item.kind
                ),
                to: item.id
            )
        }
    }

    private var primaryButtonTitle: String {
        if isParsingLine { return "解析网盘中…" }
        if isStartingPlay { return "准备播放…" }
        if item.sourceLines.isEmpty { return "去搜索网盘资源" }
        if activeLine == nil { return "重新搜索资源" }
        if let line = activeLine, line.provider != .quark, activeEpisodes.isEmpty, line.shareURL != nil {
            return "打开\(line.provider.displayName)链接"
        }
        if activeEpisodes.isEmpty {
            // Line not parsed yet, but history still tells us where we left off.
            if let record = historyRecord, let index = savedEpisodeIndex,
               store.resumePosition(for: item.id, episodeID: record.episodeID) > 5 {
                let time = Self.formatResumeTime(record.positionSeconds)
                return (item.kind != .movie && item.kind != .file) ? "继续播放 第 \(index) 集 · \(time)" : "继续播放 · \(time)"
            }
            return "解析并播放"
        }
        if let ep = continueEpisode {
            let time = Self.formatResumeTime(store.resumePosition(for: item.id, episode: ep))
            return activeEpisodes.count > 1
                ? "继续播放 第 \(ep.index) 集 · \(time)"
                : "继续播放 · \(time)"
        }
        return "立即播放"
    }

    private func openExternalShareLine(_ line: MediaSourceLine, urlString: String) {
        // Share URLs come from third-party search sources: only ever hand
        // http/https links to the system, never file://, app schemes or
        // other handlers a crafted source could smuggle in.
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            store.showToast("链接格式无效，仅支持 http/https 分享链接", isError: true)
            return
        }
        if let code = line.passcode, !code.isEmpty {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(code, forType: .string)
            store.showToast("已复制提取码「\(code)」，正在打开\(line.provider.displayName)")
        }
        NSWorkspace.shared.open(url)
    }

    private func scrapePoster(silent: Bool = false) async {
        if !silent { isScraping = true }
        defer { if !silent { isScraping = false } }
        let cred = store.activeMetadataCredential()
        if let match = await metadataService.scrapeBestMatch(
            title: item.title,
            subtitle: item.subtitle,
            episodeTitle: historyRecord?.episodeTitle,
            year: item.year,
            mode: store.settings.metadataMode,
            tmdbAPIKey: cred.apiKey,
            proxyURL: cred.proxyURL,
            requirePoster: silent
        ) {
            item.posterURL = match.posterURL ?? item.posterURL
            item.backdropURL = match.backdropURL ?? item.backdropURL
            item.rating = match.rating ?? item.rating
            item.year = match.year ?? item.year
            item.overview = match.overview ?? item.overview
            item.tmdbID = match.tmdbID ?? item.tmdbID
            if !match.genres.isEmpty { item.genres = match.genres }
            item.isDemo = false
            store.applyMetadata(match, to: item.id)
            if !silent { store.showToast("已更新海报与简介") }
        } else if !silent {
            store.showToast("未找到更匹配的影视信息", isError: true)
        }
    }

    private func parseSelectedLine(autoPlayFirst: Bool) async {
        guard let line = activeLine, let shareURL = line.shareURL else { return }
        if line.provider != .quark {
            openExternalShareLine(line, urlString: shareURL)
            return
        }
        guard let cookie = store.quarkCookie, !cookie.isEmpty else {
            store.showToast("请先登录网盘账号", isError: true)
            store.isQuarkLoginPresented = true
            return
        }
        parseGeneration += 1
        let generation = parseGeneration
        isParsingLine = true
        statusError = nil
        defer {
            // Only the current parse may clear the spinner; a superseded one
            // finishing late must not hide a newer parse's progress.
            if generation == parseGeneration { isParsingLine = false }
        }
        do {
            let listing = try await QuarkClient.shared.parseShare(urlString: shareURL, passcode: line.passcode, cookie: cookie)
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
            // Keyed by line id, so caching is safe even if the user has moved on.
            store.verifiedShareURLs.insert(shareURL)
            parsedEpisodesByLine[line.id] = episodes
            shareTokensByLine[line.id] = (listing.pwdID, listing.stoken)
            if listing.truncated {
                truncatedLineIDs.insert(line.id)
            } else {
                truncatedLineIDs.remove(line.id)
            }
            guard generation == parseGeneration,
                  isSheetPresented,
                  store.selectedMediaDetail?.id == item.id,
                  activeLine?.id == line.id else { return }
            if autoPlayFirst, let target = matchedEpisode(in: episodes) ?? episodes.first {
                await playEpisode(target)
            }
        } catch {
            guard generation == parseGeneration,
                  isSheetPresented,
                  store.selectedMediaDetail?.id == item.id,
                  activeLine?.id == line.id else { return }
            let friendly = AppStore.friendlyErrorMessage(error.localizedDescription)
            if AppStore.isDeadShareError(error.localizedDescription) || AppStore.isDeadShareError(friendly) {
                store.invalidShareURLs.insert(shareURL)
                statusError = "该线路已失效，已自动隐藏（剩余 \(visibleLines.count) 条）"
                selectedLineID = visibleLines.first?.id
            } else {
                statusError = friendly
            }
        }
    }

    /// Checks up to 12 unchecked Quark share lines (3 at a time to stay
    /// polite and avoid rate limiting), hiding dead links and focusing the
    /// first confirmed-working line.
    private func checkBatchShareLines() async {
        guard let cookie = store.quarkCookie, !cookie.isEmpty else {
            store.showToast("请先登录网盘账号", isError: true)
            store.isQuarkLoginPresented = true
            return
        }
        let candidates = item.sourceLines.filter { line in
            guard line.provider == .quark, let url = line.shareURL else { return false }
            return !store.invalidShareURLs.contains(url) && !store.verifiedShareURLs.contains(url)
        }.prefix(12)
        guard !candidates.isEmpty else {
            store.showToast("没有待检测的夸克线路")
            return
        }

        let generation = sheetGeneration
        isCheckingLines = true
        defer { isCheckingLines = false }
        var deadFound = 0
        var aliveFound = 0
        var firstAliveID: String?

        let list = Array(candidates)
        var index = 0
        while index < list.count {
            guard !Task.isCancelled else { return }
            let chunk = Array(list[index..<min(index + 3, list.count)])
            index += 3
            await withTaskGroup(of: (String, String, Bool?).self) { group in
                for line in chunk {
                    guard let url = line.shareURL else { continue }
                    let passcode = line.passcode
                    let lineID = line.id
                    group.addTask {
                        let alive = await QuarkClient.shared.checkShareAlive(
                            urlString: url,
                            passcode: passcode,
                            cookie: cookie
                        )
                        return (lineID, url, alive)
                    }
                }
                for await (lineID, url, alive) in group {
                    if alive == true {
                        store.verifiedShareURLs.insert(url)
                        aliveFound += 1
                        if firstAliveID == nil { firstAliveID = lineID }
                    } else if alive == false {
                        store.invalidShareURLs.insert(url)
                        deadFound += 1
                    }
                }
            }
        }

        // Sheet closed mid-check: keep the verified/invalid URL caches
        // (they are store-level and still true), but don't toast or
        // change selection from beyond the grave.
        guard !Task.isCancelled, isStillPresented(generation: generation) else { return }
        if let firstAliveID {
            selectedLineID = firstAliveID
            statusError = nil
            store.showToast("检测完成：\(aliveFound) 条有效，已过滤 \(deadFound) 条失效")
        } else if deadFound > 0 {
            selectedLineID = visibleLines.first?.id
            store.showToast("这批 \(deadFound) 条均已失效，已隐藏；可再点「过滤失效」检测下一批", isError: true)
        } else {
            store.showToast("未能确认线路状态，可能网络波动或被限流", isError: true)
        }
    }

    private func playEpisode(_ ep: MediaEpisode) async {
        // Re-entry guard: a second tap while a transfer is in flight must not
        // start a concurrent save/playback race (buttons are also disabled).
        guard !isStartingPlay else { return }
        // A parse that finished after the sheet closed must not start
        // playback from beyond the grave.
        let generation = sheetGeneration
        guard isStillPresented(generation: generation) else { return }
        isStartingPlay = true
        defer { isStartingPlay = false }
        statusError = nil

        // Direct HTTP/HLS stream from CMS source
        if let direct = ep.streamURL, !direct.isEmpty {
            let res = PlayableResolution(id: "direct", label: "直连", url: direct, headers: [:])
            let resume = store.resumePosition(for: item.id, episode: ep)
            var resolvedLine = activeLine
            resolvedLine?.episodes = activeEpisodes
            guard isStillPresented(generation: generation) else { return }
            onClose()
            withAnimation(LightsOutMotion.fluid) {
                store.activePlayback = PlaybackSession(
                    item: item,
                    sourceLine: resolvedLine,
                    episode: ep,
                    resolutions: [res],
                    selectedResolutionID: res.id,
                    resumeSeconds: resume,
                    savedFileIDsToClean: [],
                    localFileURL: nil
                )
            }
            return
        }

        guard let cookie = store.quarkCookie, !cookie.isEmpty else {
            store.showToast("请先登录网盘账号", isError: true)
            store.isQuarkLoginPresented = true
            return
        }

        do {
            var targetFileID: String
            var tempSavedIDs: [String] = []
            var resolvedTokenInfo: (pwdID: String, stoken: String)? = activeLine.flatMap { shareTokensByLine[$0.id] }

            if let line = activeLine,
               let shareToken = ep.shareFidToken,
               let fid = ep.fileId {
                // Re-fetch fresh share stoken automatically if missing (e.g. reopened from history/favorites)
                if resolvedTokenInfo == nil, let shareURL = line.shareURL {
                    let listing = try await QuarkClient.shared.parseShare(urlString: shareURL, passcode: line.passcode, cookie: cookie)
                    guard isStillPresented(generation: generation) else { return }
                    resolvedTokenInfo = (listing.pwdID, listing.stoken)
                    shareTokensByLine[line.id] = resolvedTokenInfo
                    if listing.truncated {
                        truncatedLineIDs.insert(line.id)
                    } else {
                        truncatedLineIDs.remove(line.id)
                    }
                }
                guard let tokenInfo = resolvedTokenInfo else {
                    throw QuarkError.invalidShareLink
                }
                let tempDirID = try await QuarkClient.shared.ensureFolder(named: store.settings.tempFolderName, cookie: cookie)
                guard isStillPresented(generation: generation) else { return }
                let savedIDs = try await QuarkClient.shared.saveShareFile(
                    pwdID: tokenInfo.pwdID,
                    stoken: tokenInfo.stoken,
                    fid: fid,
                    shareFidToken: shareToken,
                    toDirID: tempDirID,
                    cookie: cookie
                )
                // Track before the presentation guard so a file saved for a
                // sheet that has since closed still gets cleaned up.
                store.trackTempFileIDs(savedIDs)
                guard isStillPresented(generation: generation) else { return }
                guard let firstSaved = savedIDs.first else {
                    throw QuarkError.noPlayableURL
                }
                targetFileID = firstSaved
                tempSavedIDs = savedIDs
            } else if let fid = ep.fileId {
                targetFileID = fid
            } else {
                // Release the re-entry guard first: parseSelectedLine auto-plays
                // by calling playEpisode again, which would otherwise be blocked.
                isStartingPlay = false
                await parseSelectedLine(autoPlayFirst: true)
                return
            }

            let resolutions = try await QuarkClient.shared.resolvePlayableResolutions(
                fileID: targetFileID,
                preferHighest: store.settings.preferHighestQuality,
                cookie: cookie
            )
            guard isStillPresented(generation: generation) else { return }

            let resume = store.resumePosition(for: item.id, episode: ep)
            var resolvedLine = activeLine
            resolvedLine?.episodes = activeEpisodes
            if let tokenInfo = resolvedTokenInfo {
                resolvedLine?.sharePwdID = tokenInfo.pwdID
                resolvedLine?.shareStoken = tokenInfo.stoken
            }
            onClose()
            withAnimation(LightsOutMotion.fluid) {
                store.activePlayback = PlaybackSession(
                    item: item,
                    sourceLine: resolvedLine,
                    episode: ep,
                    resolutions: resolutions,
                    selectedResolutionID: resolutions.first?.id ?? "original",
                    resumeSeconds: resume,
                    savedFileIDsToClean: tempSavedIDs,
                    localFileURL: nil
                )
            }
        } catch {
            // No error UI (or login prompt side effects) for a closed sheet.
            guard isStillPresented(generation: generation) else { return }
            statusError = AppStore.friendlyErrorMessage(error.localizedDescription)
        }
    }
}
