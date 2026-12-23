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

    private var isPlaying: Bool { store.activePlayback != nil }
    private var hasOverlay: Bool { store.isSearchPresented || store.selectedMediaDetail != nil }
    /// Tab shortcuts are inert while playing or while a modal overlay is up,
    /// so the page never changes underneath the search/detail card.
    private var tabSwitchDisabled: Bool { isPlaying || hasOverlay }

    var body: some Scene {
        WindowGroup("关灯") {
            ContentView()
                .environment(store)
                .frame(minWidth: 960, minHeight: 650)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    store.flushSaveImmediately()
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
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        // Natural filename order (EP2 before EP10) becomes the episode order;
        // the player's auto-next walks this list.
        let urls = panel.urls.sorted {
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
    }
}
