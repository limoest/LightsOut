import AppKit
import SwiftUI

struct NetdiskView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var scheme

    private struct Breadcrumb: Identifiable, Hashable {
        var id: String
        var name: String
    }

    @State private var breadcrumbs: [Breadcrumb] = [Breadcrumb(id: "0", name: "根目录")]
    @State private var files: [NetdiskFile] = []
    @State private var isLoading: Bool = false
    @State private var isResolvingPlay: Bool = false
    @State private var errorMessage: String?
    @State private var searchText: String = ""
    // View preferences persist across launches.
    @AppStorage("lightsout.netdiskGridView") private var isGridView: Bool = false
    @AppStorage("lightsout.netdiskSort") private var fileSortRaw: String = FileSort.name.rawValue
    @AppStorage("lightsout.netdiskOnlyVideo") private var onlyVideo: Bool = false

    private enum FileSort: String, CaseIterable, Identifiable {
        case name = "名称"
        case size = "大小"
        case time = "时间"
        var id: String { rawValue }
    }

    private var fileSort: FileSort {
        FileSort(rawValue: fileSortRaw) ?? .name
    }

    /// Cached filter+sort result, recomputed only when its inputs
    /// change — sorting thousands of names on every render would jank.
    @State private var displayedFiles: [NetdiskFile] = []

    /// Folders always stay visible under only-video (so navigation
    /// still works) and sort first.
    private func recomputeDisplayedFiles() {
        let filtered = onlyVideo ? files.filter { $0.isFolder || $0.isVideo } : files
        displayedFiles = filtered.sorted { lhs, rhs in
            if lhs.isFolder != rhs.isFolder { return lhs.isFolder }
            switch fileSort {
            case .name:
                return lhs.name.compare(rhs.name, options: [.numeric, .caseInsensitive], locale: Locale(identifier: "zh-Hans")) == .orderedAscending
            case .size:
                if lhs.sizeBytes != rhs.sizeBytes { return lhs.sizeBytes > rhs.sizeBytes }
                return lhs.name < rhs.name
            case .time:
                let ld = lhs.updatedAt ?? .distantPast
                let rd = rhs.updatedAt ?? .distantPast
                if ld != rd { return ld > rd }
                return lhs.name < rhs.name
            }
        }
    }

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    @State private var isCleaningTemp: Bool = false
    /// Bumped on every directory load / drive search; only the latest
    /// request may publish results, so fast folder switching can't be
    /// overwritten by a slower earlier request.
    @State private var loadGeneration: Int = 0
    /// Cached per-provider login state so `body` doesn't re-read the
    /// secrets file on every render. Refreshed on appear, provider
    /// switch, login-sheet dismissal and logout.
    @State private var driveLoginCache: [String: Bool] = [:]

    private var currentDirID: String {
        breadcrumbs.last?.id ?? "0"
    }

    private var activeProvider: CloudDriveProvider {
        store.settings.selectedDriveProvider
    }

    var body: some View {
        VStack(spacing: 0) {
            if activeProvider != .quark {
                otherDriveView(activeProvider)
            } else if !store.hasQuarkCookie {
                unsignedView
            } else {
                signedInView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Short opacity-style fades only; animating the whole file
        // grid/list layout with a spring janks on large directories.
        .animation(.easeInOut(duration: 0.18), value: activeProvider)
        .animation(.easeInOut(duration: 0.18), value: isGridView)
        .task(id: "\(store.hasQuarkCookie)-\(activeProvider.rawValue)") {
            refreshDriveLoginCache()
            if !store.hasQuarkCookie {
                breadcrumbs = [Breadcrumb(id: "0", name: "根目录")]
                files = []
                displayedFiles = []
                searchText = ""
                errorMessage = nil
                isLoading = false
            } else if activeProvider == .quark {
                await loadDirectory(id: currentDirID)
            }
        }
        .onAppear {
            refreshDriveLoginCache()
        }
        .onChange(of: store.secretsRevision) { _, _ in
            refreshDriveLoginCache()
        }
        .onChange(of: store.driveLoginProvider) { _, newValue in
            // Login sheet dismissed: re-read login state once.
            if newValue == nil {
                refreshDriveLoginCache()
            }
        }
        .onChange(of: files) { _, _ in recomputeDisplayedFiles() }
        .onChange(of: fileSortRaw) { _, _ in recomputeDisplayedFiles() }
        .onChange(of: onlyVideo) { _, _ in recomputeDisplayedFiles() }
    }

    private func refreshDriveLoginCache() {
        var cache: [String: Bool] = [:]
        for provider in CloudDriveProvider.supportedDrives {
            cache[provider.rawValue] = store.hasCookie(for: provider)
        }
        driveLoginCache = cache
    }

    private var driveSwitcherMenu: some View {
        Menu {
            ForEach(CloudDriveProvider.supportedDrives) { provider in
                Button {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        store.settings.selectedDriveProvider = provider
                    }
                } label: {
                    HStack {
                        Text(provider.fullName)
                        if provider == activeProvider {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(activeProvider.fullName)
                    .font(.system(size: 13, weight: .semibold))
                Image(systemName: "chevron.down")
                    .font(.system(size: 10.5, weight: .bold))
            }
            .foregroundStyle(activeProvider.accentColor)
            .padding(.horizontal, 12)
            .padding(.vertical, 5.5)
            .background(activeProvider.accentColor.opacity(0.14), in: .capsule)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("切换网盘")
    }

    private func otherDriveView(_ provider: CloudDriveProvider) -> some View {
        // Cached state; the fallback only covers the very first frame
        // before refreshDriveLoginCache() has run.
        let loggedIn = driveLoginCache[provider.rawValue] ?? store.hasCookie(for: provider)
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("我的网盘")
                    .font(.system(size: 32, weight: .bold))
                    .tracking(-0.6)
                    .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                driveSwitcherMenu
                Spacer()
            }
            .padding(.horizontal, 32)
            .padding(.top, 46)

            Spacer()

            VStack(spacing: 16) {
                ZStack {
                    Circle()
                        .fill(provider.accentColor.opacity(0.16))
                        .frame(width: 88, height: 88)
                    Image(systemName: loggedIn ? "checkmark.icloud.fill" : "cloud.fill")
                        .font(.system(size: 38))
                        .foregroundStyle(provider.accentColor)
                }

                Text(loggedIn ? "已保存\(provider.fullName)登录态" : "登录\(provider.fullName)")
                    .font(.system(size: 24, weight: .bold))
                    .tracking(-0.4)
                    .foregroundStyle(LightsOutTheme.primaryText(for: scheme))

                Text(
                    loggedIn
                        ? "登录态已保存在本机私密配置。当前版本完整目录浏览与原画直链播放已率先适配夸克网盘，\(provider.fullName) 的原生 API 正在陆续接入中，你可以先在网页中打开使用或切回夸克。"
                        : "支持主流网盘独立管理登录态（仅存本机私密配置）。当前版本完整文件浏览与直链播放已率先适配夸克网盘。"
                )
                .font(.system(size: 13.5))
                .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)

                HStack(spacing: 12) {
                    Button {
                        store.driveLoginProvider = provider
                    } label: {
                        Text(loggedIn ? "重新登录" : "登录\(provider.fullName)")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 10)
                            .background(provider.accentColor, in: .capsule)
                    }
                    .buttonStyle(.plain)

                    if let url = URL(string: provider.loginURL) {
                        Link(destination: url) {
                            Label("在网页中打开", systemImage: "arrow.up.right")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                                .padding(.horizontal, 18)
                                .padding(.vertical, 10)
                                .background(LightsOutTheme.subtleCard(for: scheme), in: .capsule)
                        }
                    }

                    if loggedIn {
                        Button("退出") {
                            store.clearDriveSession(for: provider)
                            driveLoginCache[provider.rawValue] = false
                        }
                        .buttonStyle(.bordered)
                        .tint(.red)
                    }
                }
                .padding(.top, 4)
            }
            .padding(.bottom, 100)

            Spacer()
        }
    }

    private var unsignedView: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("我的网盘")
                    .font(.system(size: 32, weight: .bold))
                    .tracking(-0.6)
                    .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                driveSwitcherMenu
                Spacer()
            }
            .padding(.horizontal, 32)
            .padding(.top, 46)

            Spacer()

            VStack(spacing: 18) {
                ZStack {
                    Circle()
                        .fill(CloudDriveProvider.quark.accentColor.opacity(0.16))
                        .frame(width: 92, height: 92)
                    Image(systemName: "cloud.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(CloudDriveProvider.quark.accentColor)
                }

                Text("登录你的夸克网盘")
                    .font(.system(size: 26, weight: .bold))
                    .tracking(-0.4)
                    .foregroundStyle(LightsOutTheme.primaryText(for: scheme))

                Text("登录后可以直接浏览和搜索网盘里的视频，支持 88VIP 优先原画直链播放、自动管理临时转存目录。登录凭证仅保存在本机私密配置中（仅当前用户可读）。")
                    .font(.system(size: 13.5))
                    .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)

                Button {
                    store.isQuarkLoginPresented = true
                } label: {
                    Label("前往登录", systemImage: "person.badge.key.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 26)
                        .padding(.vertical, 12)
                        .background(LightsOutTheme.accentGradient(), in: .capsule)
                        .shadow(color: LightsOutTheme.accent.opacity(0.35), radius: 14, y: 6)
                }
                .buttonStyle(.plain)
                .padding(.top, 6)
            }
            .padding(.bottom, 100)

            Spacer()
        }
    }

    private var signedInView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Header with account summary
                HStack(alignment: .center, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 10) {
                            Text("我的网盘")
                                .font(.system(size: 32, weight: .bold))
                                .tracking(-0.6)
                                .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                            driveSwitcherMenu
                            if let member = store.quarkProfile?.memberType {
                                QualityBadge(text: member, prominent: store.quarkProfile?.isSVIP == true)
                            }
                        }
                        if let profile = store.quarkProfile {
                            Text("\(profile.nickname) · \(profile.capacitySummary)")
                                .font(.system(size: 12.5))
                                .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                        }
                    }

                    Spacer()

                    // Search inside own netdisk
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(LightsOutTheme.tertiaryText(for: scheme))
                        TextField("搜索网盘文件…", text: $searchText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13))
                            .frame(minWidth: 110, idealWidth: 155, maxWidth: 170)
                            .onSubmit {
                                Task { await performDriveSearch() }
                            }
                        if !searchText.isEmpty {
                            Button {
                                searchText = ""
                                Task { await loadDirectory(id: currentDirID) }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(LightsOutTheme.tertiaryText(for: scheme))
                            }
                            .buttonStyle(.plain)
                            .help("清除搜索")
                            .accessibilityLabel("清除搜索")
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(LightsOutTheme.elevatedCard(for: scheme), in: .capsule)
                    .overlay(
                        Capsule().strokeBorder(LightsOutTheme.cardBorder(for: scheme), lineWidth: 0.7)
                    )

                    Menu {
                        ForEach(FileSort.allCases) { option in
                            Button {
                                fileSortRaw = option.rawValue
                            } label: {
                                if fileSort == option {
                                    Label("按\(option.rawValue)排序", systemImage: "checkmark")
                                } else {
                                    Text("按\(option.rawValue)排序")
                                }
                            }
                        }
                        Divider()
                        Toggle("只看视频", isOn: $onlyVideo)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.up.arrow.down")
                                .font(.system(size: 11.5, weight: .semibold))
                            Text(fileSort.rawValue)
                                .font(.system(size: 12.5, weight: .medium))
                            if onlyVideo {
                                Image(systemName: "film")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(LightsOutTheme.accentText(for: scheme))
                            }
                        }
                        .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .background(LightsOutTheme.elevatedCard(for: scheme), in: .capsule)
                        .overlay(Capsule().strokeBorder(LightsOutTheme.cardBorder(for: scheme), lineWidth: 0.7))
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("排序与筛选")
                    .accessibilityLabel("排序与筛选，当前按\(fileSort.rawValue)排序\(onlyVideo ? "，只看视频" : "")")

                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            isGridView.toggle()
                        }
                    } label: {
                        Image(systemName: isGridView ? "list.bullet" : "square.grid.2x2")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                            .frame(width: 34, height: 34)
                            .background(LightsOutTheme.elevatedCard(for: scheme), in: .circle)
                            .overlay(Circle().strokeBorder(LightsOutTheme.cardBorder(for: scheme), lineWidth: 0.7))
                    }
                    .buttonStyle(.plain)
                    .help(isGridView ? "切换为列表视图" : "切换为网格视图")

                    Button {
                        Task {
                            if isSearching {
                                await performDriveSearch()
                            } else {
                                await loadDirectory(id: currentDirID)
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                            .frame(width: 34, height: 34)
                            .background(LightsOutTheme.elevatedCard(for: scheme), in: .circle)
                            .overlay(Circle().strokeBorder(LightsOutTheme.cardBorder(for: scheme), lineWidth: 0.7))
                    }
                    .buttonStyle(.plain)
                    .help(isSearching ? "重新搜索" : "刷新当前目录")
                }
                .padding(.top, 46)

                // Breadcrumbs + optional temp-file cleanup button
                HStack(spacing: 10) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(breadcrumbs.enumerated()), id: \.element.id) { idx, crumb in
                                if idx > 0 {
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(LightsOutTheme.tertiaryText(for: scheme))
                                }
                                Button {
                                    breadcrumbs = Array(breadcrumbs.prefix(idx + 1))
                                    searchText = ""
                                    Task { await loadDirectory(id: crumb.id) }
                                } label: {
                                    Text(crumb.name)
                                        .font(.system(size: 12.5, weight: idx == breadcrumbs.count - 1 ? .semibold : .regular))
                                        .foregroundStyle(idx == breadcrumbs.count - 1 ? LightsOutTheme.primaryText(for: scheme) : LightsOutTheme.secondaryText(for: scheme))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(LightsOutTheme.subtleCard(for: scheme), in: .capsule)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if !store.tempFileIDs.isEmpty {
                        Button {
                            Task { await cleanTempFiles() }
                        } label: {
                            Label(isCleaningTemp ? "清理中…" : "清理临时(\(store.tempFileIDs.count))", systemImage: "trash")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5.5)
                                .background(Color.orange.opacity(0.12), in: .capsule)
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                        .disabled(isCleaningTemp)
                    }
                }

                if let errorMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(errorMessage).font(.system(size: 12.5)).foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                        Spacer()
                        Button("重新登录") { store.isQuarkLoginPresented = true }
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(LightsOutTheme.accentText(for: scheme))
                            .buttonStyle(.plain)
                    }
                    .padding(12)
                    .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                if isLoading {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("正在加载目录…")
                            .font(.system(size: 13))
                            .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 64)
                } else if displayedFiles.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: isSearching ? "magnifyingglass" : "folder")
                            .font(.system(size: 36, weight: .light))
                            .foregroundStyle(LightsOutTheme.tertiaryText(for: scheme))
                        Text(isSearching ? "没有找到「\(searchText)」" : (onlyVideo && !files.isEmpty ? "此目录没有视频文件" : "此目录暂无内容"))
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                        if isSearching {
                            Button("清除搜索") {
                                searchText = ""
                                Task { await loadDirectory(id: currentDirID) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .padding(.top, 4)
                        } else if onlyVideo && !files.isEmpty {
                            Button("显示全部文件") {
                                onlyVideo = false
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .padding(.top, 4)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 72)
                    .transition(.opacity)
                } else if isGridView {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 156, maximum: 196), spacing: 14)],
                        spacing: 14
                    ) {
                        ForEach(displayedFiles) { file in
                            gridCell(file)
                        }
                    }
                    .transition(.opacity)
                } else {
                    // Lazy rows inside the same grouped-card chrome, so a
                    // directory with thousands of files doesn't build
                    // every row up front.
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(displayedFiles.enumerated()), id: \.element.id) { idx, file in
                            if idx > 0 {
                                Divider().opacity(0.4).padding(.leading, 58)
                            }
                            listRow(file)
                        }
                    }
                    .background(LightsOutTheme.elevatedCard(for: scheme), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(LightsOutTheme.cardBorder(for: scheme), lineWidth: 0.75)
                    )
                    .shadow(
                        color: Color.black.opacity(scheme == .dark ? 0.24 : 0.05),
                        radius: scheme == .dark ? 16 : 12,
                        y: 6
                    )
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, 32)
            .padding(.bottom, 120)
        }
        .overlay {
            if isResolvingPlay {
                ZStack {
                    Color.black.opacity(0.32).ignoresSafeArea()
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("正在获取最高画质播放地址…")
                            .font(.system(size: 13.5, weight: .medium))
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 14)
                    .glassEffect(.regular, in: .capsule)
                }
            }
        }
    }

    private func listRow(_ file: NetdiskFile) -> some View {
        Button {
            handleTap(file)
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(iconColor(for: file).opacity(0.15))
                        .frame(width: 40, height: 40)
                    Image(systemName: iconName(for: file))
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(iconColor(for: file))
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(file.name)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                            .lineLimit(1)
                        if file.isFolder && file.name == store.settings.tempFolderName {
                            Text("临时目录")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.14), in: .capsule)
                        }
                    }
                    HStack(spacing: 8) {
                        if !file.formattedSize.isEmpty {
                            Text(file.formattedSize)
                        }
                        if let date = file.updatedAt {
                            Text(date.formatted(date: .abbreviated, time: .shortened))
                        }
                        if file.isVideo {
                            ForEach(TitleParser.parse(file.name).qualityTags.prefix(2), id: \.self) { tag in
                                QualityBadge(text: tag)
                            }
                        }
                    }
                    .font(.system(size: 11.5))
                    .foregroundStyle(LightsOutTheme.tertiaryText(for: scheme))
                }

                Spacer()

                if file.isVideo {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(LightsOutTheme.accent)
                } else if file.isFolder {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LightsOutTheme.tertiaryText(for: scheme))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { fileMenu(file) }
    }

    private func gridCell(_ file: NetdiskFile) -> some View {
        Button {
            handleTap(file)
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(iconColor(for: file).opacity(0.12))
                        .frame(height: 100)
                    Image(systemName: iconName(for: file))
                        .font(.system(size: 32))
                        .foregroundStyle(iconColor(for: file))
                }
                Text(file.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                    // Always reserve two lines so cards in a row align
                    // whether the name wraps or not.
                    .lineLimit(2, reservesSpace: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(file.formattedSize.isEmpty ? " " : file.formattedSize)
                    .font(.system(size: 11))
                    .foregroundStyle(LightsOutTheme.tertiaryText(for: scheme))
                    .lineLimit(1)
            }
            .padding(10)
            .background(LightsOutTheme.elevatedCard(for: scheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(LightsOutTheme.cardBorder(for: scheme), lineWidth: 0.7)
            )
        }
        .buttonStyle(.plain)
        .contextMenu { fileMenu(file) }
    }

    @ViewBuilder
    private func fileMenu(_ file: NetdiskFile) -> some View {
        if file.isFolder {
            Button {
                handleTap(file)
            } label: {
                Label("打开文件夹", systemImage: "folder")
            }
        } else if file.isVideo {
            Button {
                handleTap(file)
            } label: {
                Label("播放", systemImage: "play.fill")
            }
        }
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(file.name, forType: .string)
            store.showToast("已复制文件名")
        } label: {
            Label("复制文件名", systemImage: "doc.on.doc")
        }
    }

    private func iconName(for file: NetdiskFile) -> String {
        if file.isFolder { return "folder.fill" }
        if file.isVideo { return "film.fill" }
        return "doc.fill"
    }

    private func iconColor(for file: NetdiskFile) -> Color {
        if file.isFolder { return CloudDriveProvider.quark.accentColor }
        if file.isVideo { return LightsOutTheme.accent }
        return LightsOutTheme.secondaryText(for: scheme)
    }

    private func handleTap(_ file: NetdiskFile) {
        if file.isFolder {
            breadcrumbs.append(Breadcrumb(id: file.id, name: file.name))
            searchText = ""
            Task { await loadDirectory(id: file.id) }
        } else if file.isVideo {
            Task { await playDriveFile(file) }
        } else {
            store.showToast("暂不支持预览此文件格式")
        }
    }

    private func loadDirectory(id: String) async {
        guard let cookie = store.quarkCookie, !cookie.isEmpty else { return }
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        errorMessage = nil
        defer {
            if generation == loadGeneration { isLoading = false }
        }
        do {
            let loaded = try await QuarkClient.shared.listFiles(parentID: id, cookie: cookie)
            // A newer load/search superseded this one: drop the stale result.
            guard generation == loadGeneration, !Task.isCancelled else { return }
            files = loaded
        } catch {
            guard generation == loadGeneration, !Task.isCancelled else { return }
            errorMessage = AppStore.friendlyErrorMessage(error.localizedDescription)
        }
    }

    private func performDriveSearch() async {
        let kw = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else {
            await loadDirectory(id: currentDirID)
            return
        }
        guard let cookie = store.quarkCookie, !cookie.isEmpty else { return }
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        errorMessage = nil
        defer {
            if generation == loadGeneration { isLoading = false }
        }
        do {
            let loaded = try await QuarkClient.shared.searchOwnFiles(keyword: kw, cookie: cookie)
            guard generation == loadGeneration, !Task.isCancelled else { return }
            files = loaded
        } catch {
            guard generation == loadGeneration, !Task.isCancelled else { return }
            errorMessage = AppStore.friendlyErrorMessage(error.localizedDescription)
        }
    }

    private func playDriveFile(_ file: NetdiskFile) async {
        guard !isResolvingPlay else { return }
        guard let cookie = store.quarkCookie, !cookie.isEmpty else {
            store.isQuarkLoginPresented = true
            return
        }
        isResolvingPlay = true
        defer { isResolvingPlay = false }
        do {
            let resolutions = try await QuarkClient.shared.resolvePlayableResolutions(
                fileID: file.id,
                preferHighest: store.settings.preferHighestQuality,
                cookie: cookie
            )
            let parsed = TitleParser.parse(file.name)
            let episode = MediaEpisode(
                id: "drive-\(file.id)",
                index: parsed.episode ?? 1,
                title: file.name,
                durationSeconds: file.durationSeconds,
                fileId: file.id,
                sizeBytes: file.sizeBytes
            )
            let driveLine = MediaSourceLine(
                id: "drive-line-\(file.id)",
                title: file.name,
                sourceName: "我的网盘",
                provider: .quark,
                shareURL: nil,
                directPlayURL: nil,
                passcode: nil,
                qualityTags: parsed.qualityTags,
                sizeText: file.formattedSize.isEmpty ? nil : file.formattedSize,
                updatedAtText: nil,
                episodes: [episode]
            )
            let item = MediaItem(
                id: "drive-item-\(file.id)",
                title: parsed.cleanTitle,
                subtitle: file.name,
                year: parsed.year,
                kind: .file,
                rating: nil,
                overview: "来自「我的网盘」的视频文件。",
                genres: [],
                qualityTags: parsed.qualityTags,
                posterURL: file.thumbnailURL,
                backdropURL: file.thumbnailURL,
                sourceLines: [driveLine],
                paletteSeed: PaletteSeed.cinemaPresets[Int(StableID.fnv1a64(file.id) % UInt64(PaletteSeed.cinemaPresets.count))]
            )
            let resume = store.resumePosition(for: item.id, episodeID: episode.id)
            withAnimation(.easeInOut(duration: 0.26)) {
                store.activePlayback = PlaybackSession(
                    item: item,
                    sourceLine: driveLine,
                    episode: episode,
                    resolutions: resolutions,
                    selectedResolutionID: resolutions.first?.id ?? "original",
                    resumeSeconds: resume,
                    savedFileIDsToClean: [],
                    localFileURL: nil
                )
            }
        } catch {
            store.showToast(AppStore.friendlyErrorMessage(error.localizedDescription), isError: true)
        }
    }

    private func cleanTempFiles() async {
        guard let cookie = store.quarkCookie, !cookie.isEmpty else { return }
        isCleaningTemp = true
        defer { isCleaningTemp = false }
        do {
            try await QuarkClient.shared.deleteFiles(fileIDs: store.tempFileIDs, cookie: cookie)
            store.tempFileIDs = []
            store.showToast("已清理临时转存文件")
            await loadDirectory(id: currentDirID)
        } catch {
            store.showToast("清理失败：\(AppStore.friendlyErrorMessage(error.localizedDescription))", isError: true)
        }
    }
}
