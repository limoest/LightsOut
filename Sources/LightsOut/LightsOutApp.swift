import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Menu-command motion constants. LightsOutMotion (GlassTheme) has no
/// overlay/tab tokens yet, so the shared durations live here in one place.
private enum AppMotion {
    static let overlay = Animation.easeInOut(duration: 0.26)
    static let tab = Animation.easeInOut(duration: 0.24)
}

@main
struct LightsOutApp: App {
    @State private var store = AppStore()
    /// Finder/Dock open events arrive one URL per call; coalesce a short
    /// burst (multi-select "Open With") into one episode list.
    @State private var pendingOpenURLs: [URL] = []
    @State private var pendingOpenTask: Task<Void, Never>?

    private var isPlaying: Bool { store.activePlayback != nil }
    private var hasOverlay: Bool { store.isSearchPresented || store.selectedMediaDetail != nil }
    /// Tab shortcuts are inert while playing or while a modal overlay is up,
    /// so the page never changes underneath the search/detail card.
    private var tabSwitchDisabled: Bool { isPlaying || hasOverlay }

    var body: some Scene {
        // Single Window scene (not WindowGroup): the whole app shares one
        // AppStore, so a second window would fight over playback/search/tab
        // state. A singleton window makes that impossible by construction.
        Window("关灯", id: "main") {
            ContentView()
                .environment(store)
                .frame(minWidth: 840, minHeight: 600)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    store.flushSaveImmediately()
                }
                .onOpenURL { url in
                    handleOpenURL(url)
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1240, height: 800)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("检查更新…") {
                    Task { await store.checkForUpdates(silent: false) }
                }
            }
            CommandGroup(replacing: .newItem) {
                Button("搜索网盘资源") {
                    withAnimation(AppMotion.overlay) {
                        store.isSearchPresented.toggle()
                    }
                }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(isPlaying || store.selectedMediaDetail != nil)

                Button("打开本地视频…") {
                    openLocalVideoFile()
                }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(isPlaying)
            }
            CommandGroup(after: .sidebar) {
                Button("首页") { withAnimation(AppMotion.tab) { store.selectedTab = .home } }
                    .keyboardShortcut("1", modifiers: .command)
                    .disabled(tabSwitchDisabled)
                Button("我的网盘") { withAnimation(AppMotion.tab) { store.selectedTab = .netdisk } }
                    .keyboardShortcut("2", modifiers: .command)
                    .disabled(tabSwitchDisabled)
                Button("追剧") { withAnimation(AppMotion.tab) { store.selectedTab = .tracking } }
                    .keyboardShortcut("3", modifiers: .command)
                    .disabled(tabSwitchDisabled)
                Button("我的") { withAnimation(AppMotion.tab) { store.selectedTab = .settings } }
                    .keyboardShortcut("4", modifiers: .command)
                    .disabled(tabSwitchDisabled)
                Divider()
                Button("设置") { withAnimation(AppMotion.tab) { store.selectedTab = .settings } }
                    .keyboardShortcut(",", modifiers: .command)
                    .disabled(tabSwitchDisabled)
            }
        }
    }

    @MainActor
    private func openLocalVideoFile() {
        let panel = NSOpenPanel()
        panel.title = "打开本地视频"
        panel.allowedContentTypes = [.movie, .video, .mpeg4Movie, .quickTimeMovie]
            + ["mkv", "webm", "avi", "ts", "m2ts", "flv", "wmv", "mpg", "mpeg"]
                .compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        LocalVideoOpener.open(urls: panel.urls, store: store)
    }

    /// Finder "Open With", Dock drops and double-clicks land here, one URL
    /// per call. Buffer briefly so a multi-file open becomes one episode
    /// list instead of each file replacing the previous playback.
    @MainActor
    private func handleOpenURL(_ url: URL) {
        pendingOpenURLs.append(url)
        pendingOpenTask?.cancel()
        pendingOpenTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let urls = pendingOpenURLs
            pendingOpenURLs = []
            LocalVideoOpener.open(urls: urls, store: store)
        }
    }
}

/// Shared entry point for every local-video route: ⌘O panel, Finder/Dock
/// open events and drag-and-drop onto the window. Filters unsupported
/// files (with a toast), sorts naturally (EP2 before EP10) into an
/// episode list and starts playback with resume.
enum LocalVideoOpener {
    static let supportedExtensions: Set<String> = [
        "mp4", "mkv", "mov", "avi", "webm", "ts", "m2ts",
        "m4v", "flv", "wmv", "mpg", "mpeg",
    ]

    static func isSupported(_ url: URL) -> Bool {
        url.isFileURL && supportedExtensions.contains(url.pathExtension.lowercased())
    }

    @MainActor
    @discardableResult
    static func open(urls inputURLs: [URL], store: AppStore) -> Bool {
        let supported = inputURLs.filter(isSupported)
        guard !supported.isEmpty else {
            store.showToast("不支持的文件类型，仅支持 mp4 / mkv / mov / avi / webm 等视频文件", isError: true)
            return false
        }
        let ignoredCount = inputURLs.count - supported.count
        // Keep security-scoped access for the whole playback; the app is
        // not sandboxed today, but Finder-opened files stay readable if
        // that ever changes. Intentionally never balanced with stop.
        for url in supported {
            _ = url.startAccessingSecurityScopedResource()
        }
        let urls = supported.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        let url = urls[0]
        let fileName = url.lastPathComponent
        let parsed = TitleParser.parse(fileName)
        let res = PlayableResolution(id: "local", label: "本地文件", url: url.absoluteString, headers: [:])
        let episodes = urls.enumerated().map { offset, fileURL in
            MediaEpisode(
                id: StableID.stableID(prefix: "local", value: fileURL.path),
                index: offset + 1,
                title: fileURL.lastPathComponent,
                streamURL: fileURL.absoluteString
            )
        }
        let ep = episodes[0]
        let line = MediaSourceLine(
            id: StableID.stableID(prefix: "local-line", value: url.path),
            title: urls.count > 1 ? "\(parsed.cleanTitle)（\(urls.count) 个文件）" : fileName,
            sourceName: "本地视频",
            provider: .other,
            shareURL: nil,
            directPlayURL: url.absoluteString,
            passcode: nil,
            qualityTags: parsed.qualityTags,
            sizeText: nil,
            updatedAtText: nil,
            episodes: episodes
        )
        let item = MediaItem(
            id: StableID.stableID(prefix: "local-item", value: url.path),
            title: parsed.cleanTitle,
            subtitle: urls.count > 1 ? "\(urls.count) 个本地文件" : fileName,
            year: parsed.year,
            kind: .file,
            rating: nil,
            overview: "本地视频文件：\(url.path)",
            genres: [],
            qualityTags: parsed.qualityTags,
            sourceLines: [line],
            paletteSeed: PaletteSeed.cinemaPresets[Int(StableID.fnv1a64(fileName) % UInt64(PaletteSeed.cinemaPresets.count))]
        )
        let resume = store.resumePosition(for: item.id, episodeID: ep.id)
        // Finder/Dock/drop opens can land while search or detail is up;
        // clear overlays so playback is never hidden underneath them.
        store.isSearchPresented = false
        store.selectedMediaDetail = nil
        withAnimation(AppMotion.overlay) {
            store.activePlayback = PlaybackSession(
                item: item,
                sourceLine: line,
                episode: ep,
                resolutions: [res],
                selectedResolutionID: res.id,
                resumeSeconds: resume,
                savedFileIDsToClean: [],
                localFileURL: url
            )
        }
        if ignoredCount > 0 {
            store.showToast("已打开 \(urls.count) 个视频，忽略 \(ignoredCount) 个不支持的文件")
        }
        return true
    }
}
