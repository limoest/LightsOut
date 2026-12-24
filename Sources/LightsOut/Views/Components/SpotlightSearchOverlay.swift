import AppKit
import SwiftUI

struct SpotlightSearchOverlay: View {
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
    /// Keyboard-selected row within `filteredResults` (nil = none).
    @State private var selectedIndex: Int? = nil
    /// Last keyword actually searched; Return opens the selected row only
    /// while the field still shows this exact query, otherwise it searches.
    @State private var lastSubmittedQuery: String = ""
    @FocusState private var isFieldFocused: Bool

    private enum BodyState: Equatable {
        case idle, searching, results, empty
    }

    private var bodyState: BodyState {
        if isSearching { return .searching }
        if !filteredResults.isEmpty { return .results }
        if hasSearched { return .empty }
        return .idle
    }

    private var panelAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.15) : LightsOutMotion.fluid
    }

    /// True while an IME composition (e.g. pinyin candidates) is in flight;
    /// arrow/return keys belong to the input method then, never to us.
    private var isComposingText: Bool {
        (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() ?? false
    }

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
        // Cap the panel by the available window height: header + switcher /
        // banner / filter rows + a fixed 420 body overflowed the 600 pt
        // minimum window height. The body area (a ScrollView in every
        // state) absorbs the squeeze; chrome rows keep their size.
        GeometryReader { proxy in
            let panelMaxHeight = max(300, proxy.size.height - 88)
            let bodyMaxHeight = min(420, max(160, panelMaxHeight - 220))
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
                            handleReturnKey()
                        }
                        .onKeyPress(.downArrow) {
                            moveSelection(by: 1) ? .handled : .ignored
                        }
                        .onKeyPress(.upArrow) {
                            moveSelection(by: -1) ? .handled : .ignored
                        }
                        .onKeyPress(keys: ["n", "p"], phases: .down) { press in
                            guard press.modifiers.contains(.control) else { return .ignored }
                            return moveSelection(by: press.key.character == "n" ? 1 : -1) ? .handled : .ignored
                        }

                    if !query.isEmpty {
                        Button {
                            searchTask?.cancel()
                            cancelParse()
                            isSearching = false
                            query = ""
                            results = []
                            searchErrors = []
                            selectedFilter = "全部"
                            hasSearched = false
                            selectedIndex = nil
                            lastSubmittedQuery = ""
                            isFieldFocused = true
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(LightsOutTheme.secondaryText(for: scheme).opacity(0.65))
                        }
                        .buttonStyle(.plain)
                        .help("清空搜索")
                        .accessibilityLabel("清空搜索")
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
                    .help(detectedShare != nil ? "解析分享链接" : "搜索")
                    .accessibilityLabel(detectedShare != nil ? "解析分享链接" : "搜索")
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
                    .help("关闭搜索（Esc）")
                    .accessibilityLabel("关闭搜索")
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)

                Divider().opacity(0.45)

                // Multi-source switcher (only visible when 2+ sources are enabled)
                if enabledSources.count >= 2 && detectedShare == nil {
                    VStack(spacing: 0) {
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
                    .transition(.opacity.combined(with: .offset(y: -6)))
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
                        .help("解析这个分享链接")
                        .accessibilityLabel("立即解析分享链接")
                        .disabled(isParsingShare)
                    }
                    .padding(14)
                    .background(CloudDriveProvider.quark.accentColor.opacity(scheme == .dark ? 0.14 : 0.08))
                    .transition(.opacity.combined(with: .offset(y: -6)))
                }

                // Filter chips when showing results
                if !results.isEmpty {
                    VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(filters, id: \.self) { chip in
                                    let active = selectedFilter == chip
                                    Button {
                                        withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : LightsOutMotion.crisp) {
                                            selectedFilter = chip
                                            selectedIndex = filteredResults.isEmpty ? nil : 0
                                        }
                                        isFieldFocused = true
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
                            }
                            .padding(.vertical, 10)
                        }
                        Text("共 \(filteredResults.count) 条")
                            .font(.system(size: 11.5))
                            .foregroundStyle(LightsOutTheme.tertiaryText(for: scheme))
                            .fixedSize()
                    }
                    .padding(.horizontal, 18)
                    Divider().opacity(0.35)
                    }
                    .transition(.opacity.combined(with: .offset(y: -6)))
                }

                // Body area: four states crossfade, panel height springs.
                Group {
                if isSearching {
                    VStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.regular)
                        Text("正在并发搜索网盘资源…")
                            .font(.system(size: 13))
                            .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                    }
                    .frame(maxWidth: .infinity, minHeight: min(320, bodyMaxHeight), maxHeight: min(320, bodyMaxHeight))
                    .transition(.opacity)
                } else if !filteredResults.isEmpty {
                    ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if !searchErrors.isEmpty {
                                searchErrorBanner
                            }
                            LazyVStack(spacing: 8) {
                                ForEach(Array(filteredResults.enumerated()), id: \.element.id) { index, result in
                                    resultRow(result, isSelected: index == selectedIndex)
                                        .id(result.id)
                                }
                            }
                            .animation(reduceMotion ? .easeInOut(duration: 0.15) : LightsOutMotion.crisp, value: selectedFilter)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                        }
                    }
                    .onChange(of: selectedIndex) { _, newValue in
                        guard let newValue, filteredResults.indices.contains(newValue) else { return }
                        withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : LightsOutMotion.crisp) {
                            proxy.scrollTo(filteredResults[newValue].id, anchor: .center)
                        }
                    }
                    }
                    .frame(maxHeight: bodyMaxHeight)
                    .transition(.opacity)
                } else if hasSearched {
                    ScrollView {
                        VStack(spacing: 12) {
                            if !searchErrors.isEmpty {
                                searchErrorBanner
                                    .padding(.bottom, 8)
                            }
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
                            .padding(.vertical, searchErrors.isEmpty ? 64 : 24)
                            .frame(maxWidth: .infinity)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: min(280, bodyMaxHeight), maxHeight: min(380, bodyMaxHeight))
                    .transition(.opacity)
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
                                FlowChipRow(
                                    chips: store.settings.recentSearches,
                                    onTap: { chip in
                                        query = chip
                                        submitQuery()
                                    },
                                    onDelete: { chip in
                                        withAnimation(panelAnimation) {
                                            store.settings.recentSearches.removeAll(where: { $0 == chip })
                                        }
                                    }
                                )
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
                    .frame(maxHeight: bodyMaxHeight)
                    .transition(.opacity)
                }
                }
                .animation(panelAnimation, value: bodyState)
            }
            .animation(panelAnimation, value: detectedShare != nil)
            .animation(panelAnimation, value: !results.isEmpty)
            .containerRelativeFrame(.horizontal) { length, _ in
                min(700, max(300, length - 64))
            }
            .frame(maxHeight: panelMaxHeight)
            .background {
                // Single tinted layer (no material buried under an opaque
                // overlay); fully opaque under Reduce Transparency.
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(
                        scheme == .dark
                            ? Color(red: 0.09, green: 0.10, blue: 0.13).opacity(reduceTransparency ? 1 : 0.92)
                            : Color.white.opacity(reduceTransparency ? 1 : 0.94)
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
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .onAppear {
            if !store.pendingSearchQuery.isEmpty {
                query = store.pendingSearchQuery
                store.pendingSearchQuery = ""
                submitQuery()
            }
            isFieldFocused = true
        }
        .onChange(of: query) { _, newValue in
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines) != lastSubmittedQuery {
                selectedIndex = nil
            }
        }
        .onKeyPress(.escape) {
            // While an IME composition is in flight, Esc cancels the
            // composition/candidates — it must not close the overlay.
            guard !isComposingText else { return .ignored }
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
            if !lastSubmittedQuery.isEmpty && !isSearching {
                HStack {
                    Spacer()
                    Button {
                        query = lastSubmittedQuery
                        submitQuery()
                    } label: {
                        Label("重试", systemImage: "arrow.clockwise")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(.orange)
                    .help("重新搜索「\(lastSubmittedQuery)」")
                    .accessibilityLabel("重试搜索")
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
    }

    private func resultRow(_ result: NetdiskResult, isSelected: Bool = false) -> some View {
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
                isSelected
                    ? LightsOutTheme.accent.opacity(scheme == .dark ? 0.20 : 0.14)
                    : (scheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.035)),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(isSelected ? LightsOutTheme.accent.opacity(0.55) : Color.clear, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(result.title)
        .accessibilityLabel("\(result.title)，\(result.provider.displayName)")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .contextMenu {
            Button("打开") { openResult(result) }
            if let shareURL = result.shareURL, !shareURL.isEmpty {
                Divider()
                Button("复制分享链接") {
                    copyToPasteboard(shareURL, toast: "已复制分享链接")
                }
                if let passcode = result.passcode, !passcode.isEmpty {
                    Button("复制链接与提取码") {
                        copyToPasteboard("\(shareURL) 提取码: \(passcode)", toast: "已复制链接与提取码")
                    }
                    Button("复制提取码") {
                        copyToPasteboard(passcode, toast: "已复制提取码")
                    }
                }
            }
            if let directPlayURL = result.directPlayURL, !directPlayURL.isEmpty {
                Divider()
                Button("复制播放链接") {
                    copyToPasteboard(directPlayURL, toast: "已复制播放链接")
                }
            }
        }
    }

    private func copyToPasteboard(_ text: String, toast: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        store.showToast(toast)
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

        searchTask?.cancel()
        cancelParse()
        isSearching = true
        hasSearched = true
        searchErrors = []
        selectedFilter = "全部"
        selectedIndex = nil
        lastSubmittedQuery = trimmed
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
            // Only successful searches earn a recent-search entry.
            if !outcome.results.isEmpty {
                store.addRecentSearch(trimmed)
                selectedIndex = filteredResults.isEmpty ? nil : 0
            } else {
                selectedIndex = nil
            }
        }
    }

    /// Return opens the keyboard-selected row when the field still shows
    /// the searched query; otherwise it runs a fresh search. IME
    /// composition returns never reach here as submit, and we double-check.
    private func handleReturnKey() {
        guard !isComposingText else { return }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !isSearching,
           trimmed == lastSubmittedQuery,
           let selectedIndex,
           filteredResults.indices.contains(selectedIndex) {
            openResult(filteredResults[selectedIndex])
            return
        }
        submitQuery()
    }

    /// Moves the keyboard selection; returns false when the key should
    /// fall through to the text field (composing, or no results).
    private func moveSelection(by delta: Int) -> Bool {
        guard !isComposingText, !filteredResults.isEmpty else { return false }
        let current = selectedIndex ?? (delta > 0 ? -1 : 0)
        let next = min(max(current + delta, 0), filteredResults.count - 1)
        withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : LightsOutMotion.crisp) {
            selectedIndex = next
        }
        return true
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
            isFieldFocused = true
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? LightsOutTheme.accentText(for: scheme) : LightsOutTheme.secondaryText(for: scheme))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    active ? LightsOutTheme.accent.opacity(0.14) : LightsOutTheme.subtleCard(for: scheme),
                    in: .capsule
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? [.isSelected] : [])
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
        let ordered = [result] + grouped.filter { $0.id != result.id }
        let lines = ordered.map { res in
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
    let onDelete: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(chips, id: \.self) { chip in
                    RecentSearchChip(title: chip, onTap: { onTap(chip) }, onDelete: { onDelete(chip) })
                }
            }
            .animation(.spring(response: 0.28, dampingFraction: 0.82), value: chips)
        }
    }
}

private struct RecentSearchChip: View {
    let title: String
    let onTap: () -> Void
    let onDelete: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onTap) {
                Text(title)
                    .font(.system(size: 12.5))
                    .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
            .help("搜索「\(title)」")
            .accessibilityLabel("搜索 \(title)")

            if isHovering {
                Button(action: onDelete) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                        .frame(width: 16, height: 16)
                        .background(
                            scheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08),
                            in: .circle
                        )
                }
                .buttonStyle(.plain)
                .help("删除这条记录")
                .accessibilityLabel("删除最近搜索 \(title)")
                .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, isHovering ? 5 : 12)
        .padding(.vertical, 6)
        .background(LightsOutTheme.subtleCard(for: scheme), in: .capsule)
        .onHover { hovering in
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                isHovering = hovering
            }
        }
        .contextMenu {
            Button("搜索") { onTap() }
            Divider()
            Button("删除这条记录", role: .destructive) { onDelete() }
        }
    }
}
