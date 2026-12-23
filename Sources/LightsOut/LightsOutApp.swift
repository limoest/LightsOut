import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct LightsOutApp: App {
    @State private var store = AppStore()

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
                    withAnimation(.easeInOut(duration: 0.26)) {
                        store.isSearchPresented.toggle()
                    }
                }
                .keyboardShortcut("k", modifiers: .command)

                Button("打开本地视频…") {
                    openLocalVideoFile()
                }
                .keyboardShortcut("o", modifiers: .command)
            }
            CommandGroup(after: .sidebar) {
                Button("首页") { withAnimation(.easeInOut(duration: 0.24)) { store.selectedTab = .home } }
                    .keyboardShortcut("1", modifiers: .command)
                Button("我的网盘") { withAnimation(.easeInOut(duration: 0.24)) { store.selectedTab = .netdisk } }
                    .keyboardShortcut("2", modifiers: .command)
                Button("追剧") { withAnimation(.easeInOut(duration: 0.24)) { store.selectedTab = .tracking } }
                    .keyboardShortcut("3", modifiers: .command)
                Button("我的") { withAnimation(.easeInOut(duration: 0.24)) { store.selectedTab = .settings } }
                    .keyboardShortcut("4", modifiers: .command)
            }
        }
    }

    @MainActor
    private func openLocalVideoFile() {
        let panel = NSOpenPanel()
        panel.title = "打开本地视频"
        panel.allowedContentTypes = [.movie, .video, .mpeg4Movie, .quickTimeMovie]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let fileName = url.lastPathComponent
        let parsed = TitleParser.parse(fileName)
        let res = PlayableResolution(id: "local", label: "本地文件", url: url.absoluteString, headers: [:])
        let ep = MediaEpisode(id: StableID.stableID(prefix: "local", value: url.path), index: parsed.episode ?? 1, title: fileName, streamURL: url.absoluteString)
        let line = MediaSourceLine(
            id: StableID.stableID(prefix: "local-line", value: url.path),
            title: fileName,
            sourceName: "本地视频",
            provider: .other,
            shareURL: nil,
            directPlayURL: url.absoluteString,
            passcode: nil,
            qualityTags: parsed.qualityTags,
            sizeText: nil,
            updatedAtText: nil,
            episodes: [ep]
        )
        let item = MediaItem(
            id: StableID.stableID(prefix: "local-item", value: url.path),
            title: parsed.cleanTitle,
            subtitle: fileName,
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
        withAnimation(.easeInOut(duration: 0.26)) {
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
