import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Menu-command motion constants. LightsOutMotion (GlassTheme) has no
/// overlay/tab tokens yet, so the shared durations live here in one place.
private enum AppMotion {
    static let overlay = Animation.easeInOut(duration: 0.26)
    static let tab = Animation.easeInOut(duration: 0.24)
}

@MainActor
final class LightsOutAppDelegate: NSObject, NSApplicationDelegate {
    weak var store: AppStore?
    var openMainWindow: (() -> Void)?

    func applicationWillTerminate(_ notification: Notification) {
        // Flush pending debounced state even if the main Window was closed
        // before ⌘Q (when ContentView's onReceive is already torn down).
        store?.flushSaveImmediately()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let store, !urls.isEmpty else { return }
        openMainWindow?()
        NSApp.activate(ignoringOtherApps: true)
        LocalVideoOpener.open(urls: urls, store: store)
    }
}

@main
struct LightsOutApp: App {
    @NSApplicationDelegateAdaptor(LightsOutAppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @State private var store = AppStore()
    /// Fallback burst coalescing for SwiftUI `.onOpenURL` events.
    @State private var pendingOpenURLs: [URL] = []
    @State private var pendingOpenTask: Task<Void, Never>?

    private var isPlaying: Bool { store.activePlayback != nil }
    private var hasModalSheet: Bool {
        store.isQuarkLoginPresented
            || store.driveLoginProvider != nil
            || store.isDoubanLoginPresented
            || store.isOnboardingPresented
            || store.isUpdateNotesPresented
    }
    private var hasOverlay: Bool {
        store.isSearchPresented || store.selectedMediaDetail != nil || hasModalSheet
    }
    /// Tab shortcuts are inert while playing or while a modal overlay/sheet is up,
    /// so the page never changes underneath the search/detail/login UI.
    private var tabSwitchDisabled: Bool { isPlaying || hasOverlay }

    private func bringMainWindowToFront() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        // Single Window scene (not WindowGroup): the whole app shares one
        // AppStore, so a second window would fight over playback/search/tab
        // state. A singleton window makes that impossible by construction.
        Window("关灯", id: "main") {
            ContentView()
                .environment(store)
                .frame(minWidth: 840, minHeight: 600)
                .onAppear {
                    appDelegate.store = store
                    appDelegate.openMainWindow = { [openWindow] in
                        openWindow(id: "main")
                    }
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
            CommandGroup(replacing: .appSettings) {
                Button("设置…") {
                    bringMainWindowToFront()
                    withAnimation(AppMotion.tab) { store.selectedTab = .settings }
                }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(tabSwitchDisabled)
            }
            CommandGroup(replacing: .newItem) {
                Button("显示主窗口") {
                    bringMainWindowToFront()
                }
                .keyboardShortcut("n", modifiers: .command)

                Divider()

                Button("搜索网盘资源") {
                    bringMainWindowToFront()
                    withAnimation(AppMotion.overlay) {
                        store.isSearchPresented.toggle()
                    }
                }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(isPlaying || store.selectedMediaDetail != nil || hasModalSheet)

                Button("打开本地视频…") {
                    openLocalVideoFile()
                }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(isPlaying || hasModalSheet)
            }
            CommandGroup(after: .sidebar) {
                Button("首页") {
                    bringMainWindowToFront()
                    withAnimation(AppMotion.tab) { store.selectedTab = .home }
                }
                .keyboardShortcut("1", modifiers: .command)
                .disabled(tabSwitchDisabled)

                Button("我的网盘") {
                    bringMainWindowToFront()
                    withAnimation(AppMotion.tab) { store.selectedTab = .netdisk }
                }
                .keyboardShortcut("2", modifiers: .command)
                .disabled(tabSwitchDisabled)

                Button("追剧") {
                    bringMainWindowToFront()
                    withAnimation(AppMotion.tab) { store.selectedTab = .tracking }
                }
                .keyboardShortcut("3", modifiers: .command)
                .disabled(tabSwitchDisabled)

                Button("我的") {
                    bringMainWindowToFront()
                    withAnimation(AppMotion.tab) { store.selectedTab = .settings }
                }
                .keyboardShortcut("4", modifiers: .command)
                .disabled(tabSwitchDisabled)
            }
        }
    }

    @MainActor
    private func openLocalVideoFile() {
        bringMainWindowToFront()
        let panel = NSOpenPanel()
        panel.title = "打开本地视频"
        panel.allowedContentTypes = [.movie, .video, .mpeg4Movie, .quickTimeMovie]
            + ["mkv", "webm", "avi", "ts", "m2ts", "flv", "wmv", "mpg", "mpeg"]
                .compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = true
        panel.begin { response in
            guard response == .OK, !panel.urls.isEmpty else { return }
            Task { @MainActor in
                bringMainWindowToFront()
                LocalVideoOpener.open(urls: panel.urls, store: store)
            }
        }
    }

    /// Fallback coalescer if URLs arrive via SwiftUI `.onOpenURL` instead of
    /// `NSApplicationDelegate.application(_:open:)`.
    @MainActor
    private func handleOpenURL(_ url: URL) {
        pendingOpenURLs.append(url)
        pendingOpenTask?.cancel()
        pendingOpenTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            let urls = pendingOpenURLs
            pendingOpenURLs = []
            bringMainWindowToFront()
            LocalVideoOpener.open(urls: urls, store: store)
        }
    }
}

/// Shared entry point for every local-video route: ⌘O panel, Finder/Dock
/// open events and drag-and-drop onto the window. Filters unsupported
/// files (with a toast), sorts naturally (EP2 before EP10) into an
/// episode list and starts playback with resume.
enum LocalVideoOpener {
    /// Latest Finder/Dock/drop open that arrived while a modal sheet
    /// (login / onboarding / update notes) was presented. Playback must
    /// not start behind the sheet, and dismissing a login or onboarding
    /// sheet out from under the user would lose their place, so the open
    /// is queued instead and flushed by ContentView once no sheet remains.
    /// A newer open replaces the queued one (latest wins).
    @MainActor private static var queuedURLs: [URL] = []
    @MainActor private static var queuedFlushTask: Task<Void, Never>?

    @MainActor
    private static func hasModalSheet(_ store: AppStore) -> Bool {
        store.isQuarkLoginPresented
            || store.driveLoginProvider != nil
            || store.isDoubanLoginPresented
            || store.isOnboardingPresented
            || store.isUpdateNotesPresented
            // Catch-all for sheets/alerts the store flags don't know
            // about (settings editor sheets, confirmation dialogs):
            // playback must never start behind any attached sheet.
            || NSApp.modalWindow != nil
            || NSApp.windows.contains { $0.attachedSheet != nil }
    }

    /// Called by ContentView when the last modal sheet dismisses. Waits a
    /// beat first: some flows chain sheets with a short gap (onboarding
    /// dismisses, then presents the Quark login ~320 ms later), and
    /// flushing into that gap would put playback under the next sheet.
    /// If a sheet is (again) presented when the wait ends, the open stays
    /// queued for the next dismissal.
    @MainActor
    static func scheduleQueuedPlayback(store: AppStore) {
        guard !queuedURLs.isEmpty else { return }
        queuedFlushTask?.cancel()
        queuedFlushTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            // Poll while a sheet remains: settings editor sheets and
            // dialogs have no store flag, so no dismissal callback will
            // re-trigger this flush. No cap: the queue only flushes
            // once no modal remains, so waiting is always safe; a cap
            // would strand queued files behind a long-lived sheet.
            while true {
                guard !Task.isCancelled, !queuedURLs.isEmpty else { return }
                if !hasModalSheet(store) { break }
                try? await Task.sleep(for: .milliseconds(600))
            }
            guard !Task.isCancelled, !queuedURLs.isEmpty, !hasModalSheet(store) else { return }
            let urls = queuedURLs
            queuedURLs = []
            open(urls: urls, store: store)
        }
    }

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
        // Started before queueing so a queued open stays readable.
        for url in supported {
            _ = url.startAccessingSecurityScopedResource()
        }
        if hasModalSheet(store) {
            queuedURLs = supported
            store.showToast("已收到视频，关闭当前窗口后自动播放")
            scheduleQueuedPlayback(store: store)
            return true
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
