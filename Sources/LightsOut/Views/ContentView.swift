import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appearanceController = AppearanceController.shared
    @State private var escMonitor: Any?
    @AppStorage("selectedTab") private var storedTabRaw: String = AppTab.home.rawValue
    @State private var didRestoreTab = false
    @State private var isDropTargeted = false

    private var scheme: ColorScheme {
        appearanceController.resolvedColorScheme(for: store.settings.appearance)
    }

    private var hasOverlay: Bool {
        store.isSearchPresented || store.selectedMediaDetail != nil
    }

    /// Any modal `.sheet` currently presented over the main window.
    private var hasModalSheet: Bool {
        store.isQuarkLoginPresented
            || store.driveLoginProvider != nil
            || store.isDoubanLoginPresented
            || store.isOnboardingPresented
            || store.isUpdateNotesPresented
    }

    private var overlayFade: Animation {
        reduceMotion ? .easeInOut(duration: 0.18) : .easeInOut(duration: 0.26)
    }

    var body: some View {
        @Bindable var bindableStore = store

        ZStack(alignment: .bottom) {
            // Adaptive background canvas
            LightsOutTheme.canvas(for: scheme)
                .ignoresSafeArea()

            // Main tab stage: all four tabs stay mounted so scroll position and
            // local state survive tab switches; only the selected tab is visible,
            // hit-testable and exposed to accessibility.
            // No live full-window blur behind overlays (per-frame GPU cost);
            // depth comes from the dark scrim below instead.
            ZStack {
                tabPage(.home) {
                    HomeView(isActive: store.selectedTab == .home && !hasOverlay && store.activePlayback == nil)
                }
                tabPage(.tracking) { TrackingView() }
                tabPage(.netdisk) { NetdiskView() }
                tabPage(.settings) { SettingsView() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(store.activePlayback == nil ? 1 : 0)
            .allowsHitTesting(!hasOverlay && store.activePlayback == nil)
            // Disabled (not just hit-test/AX hidden) so hidden stage controls
            // also leave the keyboard focus order while an overlay or the
            // player is up. Any disabled greying lands under the overlay
            // scrim (or at opacity 0 during playback), so it is not visible
            // as a state change on the page itself.
            .disabled(hasOverlay || store.activePlayback != nil)
            .accessibilityHidden(hasOverlay || store.activePlayback != nil)
            .animation(.easeInOut(duration: 0.24), value: store.selectedTab)
            .animation(overlayFade, value: hasOverlay)
            .animation(.easeInOut(duration: 0.26), value: store.activePlayback != nil)

            // Permanently mounted Liquid Glass bottom capsule fades smoothly in/out in sync with blur
            if store.activePlayback == nil {
                FloatingGlassBar(
                    selectedTab: $bindableStore.selectedTab,
                    glassOpacity: store.settings.glassBarOpacity
                ) {
                    withAnimation(overlayFade) {
                        store.isSearchPresented = true
                    }
                }
                .padding(.bottom, 22)
                .opacity(hasOverlay ? 0.0 : 1.0)
                .offset(y: hasOverlay && !reduceMotion ? 10 : 0)
                .allowsHitTesting(!hasOverlay)
                // Out of the keyboard focus order while faded out (opacity 0
                // also hides any disabled greying).
                .disabled(hasOverlay)
                .accessibilityHidden(hasOverlay)
                .animation(overlayFade, value: hasOverlay)
            }

            // Restrained update banner: appears at most once per version,
            // floats above the bottom bar, never over playback or overlays.
            if store.isUpdateBannerPresented,
               let release = store.availableUpdate,
               store.activePlayback == nil,
               !hasOverlay {
                updateBanner(release: release)
                    .padding(.bottom, 96)
                    .transition(
                        .opacity.combined(with: reduceMotion ? .identity : .offset(y: 12))
                    )
                    .zIndex(18)
            }

            // Dark scrim behind overlays; replaces the old live full-window blur.
            Color.black.opacity(hasOverlay && store.activePlayback == nil ? (scheme == .dark ? 0.42 : 0.32) : 0.0)
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .animation(overlayFade, value: hasOverlay)
                .zIndex(15)

            // Central Spotlight search modal with silky fade + subtle scale
            if store.isSearchPresented {
                ZStack {
                    OverlayDismissBackdrop {
                        withAnimation(overlayFade) {
                            store.isSearchPresented = false
                        }
                    }

                    SpotlightSearchOverlay()
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .opacity.combined(with: .scale(scale: 0.965)).combined(with: .offset(y: -8))
                        )
                }
                .allowsHitTesting(store.isSearchPresented)
                .disabled(store.activePlayback != nil)
                .transition(.opacity)
                .zIndex(20)
            }

            // Floating detail card with silky fade + subtle scale (click outside or Esc to dismiss)
            if let detail = store.selectedMediaDetail {
                ZStack {
                    OverlayDismissBackdrop {
                        withAnimation(overlayFade) {
                            store.selectedMediaDetail = nil
                        }
                    }

                    MediaDetailSheet(item: detail) {
                        withAnimation(overlayFade) {
                            store.selectedMediaDetail = nil
                        }
                    }
                    .id(detail.id)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .scale(scale: 0.968)).combined(with: .offset(y: 6))
                    )
                }
                .allowsHitTesting(store.selectedMediaDetail != nil)
                .disabled(store.activePlayback != nil)
                .transition(.opacity)
                .zIndex(30)
            }

            // Full-window embedded player overlay
            if let session = store.activePlayback {
                PlayerOverlayView(session: session) {
                    withAnimation(.easeInOut(duration: 0.26)) {
                        store.activePlayback = nil
                    }
                }
                // A new session (e.g. opening another file from Finder while
                // playing) must rebuild the player; without this the @State
                // session inside keeps showing the old video. Episode
                // switches mutate the same session id, so they don't rebuild.
                .id(session.id)
                .transition(.opacity)
                .zIndex(40)
            }

            // Drag-and-drop hover feedback: dashed frame + hint, never
            // hit-testable so it cannot interfere with the drop itself.
            if isDropTargeted && store.activePlayback == nil {
                ZStack {
                    Color.black.opacity(0.28)
                    VStack(spacing: 10) {
                        Image(systemName: "play.rectangle.on.rectangle")
                            .font(.system(size: 40, weight: .light))
                        Text("松开以播放")
                            .font(.system(size: 16, weight: .semibold))
                        Text("支持 mp4 / mkv / mov / avi / webm 等视频文件，可多选")
                            .font(.system(size: 12))
                            .opacity(0.75)
                    }
                    .foregroundStyle(.white)
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                        .foregroundStyle(LightsOutTheme.accentBright)
                        .padding(18)
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .transition(.opacity)
                .zIndex(50)
            }

            // Floating toast feedback with smooth fade-in & fade-out
            ZStack {
                if let toast = store.toastMessage {
                    VStack {
                        HStack(spacing: 8) {
                            Image(systemName: toast.isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                                .foregroundStyle(toast.isError ? .orange : LightsOutTheme.accentText(for: scheme))
                            Text(toast.message)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .glassEffect(.regular, in: .capsule)
                        .shadow(color: .black.opacity(0.24), radius: 16, y: 8)
                        .padding(.top, 22)
                        Spacer()
                    }
                    .transition(.opacity.combined(with: reduceMotion ? .identity : .offset(y: -10)))
                    .id(toast.id)
                }
            }
            .animation(.easeInOut(duration: 0.24), value: store.toastMessage?.id)
            .allowsHitTesting(false)
            .zIndex(60)
        }
        .animation(.easeInOut(duration: 0.18), value: isDropTargeted)
        .animation(overlayFade, value: store.isUpdateBannerPresented)
        .onDrop(of: [UTType.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
        .environment(\.colorScheme, scheme)
        .preferredColorScheme(store.settings.appearance.colorScheme)
        .onChange(of: store.settings.appearance, initial: true) { _, newMode in
            appearanceController.apply(mode: newMode)
        }
        .onChange(of: hasOverlay, initial: true) { _, active in
            updateEscapeMonitor(active: active)
        }
        .onChange(of: hasModalSheet) { _, presented in
            // A Finder/Dock open that arrived behind a modal sheet was
            // queued by LocalVideoOpener; start it once the sheet is gone.
            if !presented {
                LocalVideoOpener.scheduleQueuedPlayback(store: store)
            }
        }
        .onAppear {
            guard !didRestoreTab else { return }
            didRestoreTab = true
            if let restored = AppTab(rawValue: storedTabRaw) {
                store.selectedTab = restored
            }
        }
        .onChange(of: store.selectedTab) { _, newTab in
            storedTabRaw = newTab.rawValue
        }
        .onDisappear {
            removeEscapeMonitor()
        }
        .sheet(isPresented: $bindableStore.isQuarkLoginPresented) {
            QuarkLoginSheet()
        }
        .sheet(item: $bindableStore.driveLoginProvider) { provider in
            DriveLoginSheet(provider: provider)
        }
        .sheet(isPresented: $bindableStore.isDoubanLoginPresented) {
            DoubanLoginSheet()
        }
        .sheet(isPresented: $bindableStore.isOnboardingPresented) {
            OnboardingSheet(isUpdateMode: store.onboardingIsUpdateMode) {
                store.markOnboardingSeen()
            }
        }
        .sheet(isPresented: $bindableStore.isUpdateNotesPresented) {
            if let release = store.availableUpdate {
                UpdateNotesSheet(release: release, scheme: scheme) {
                    store.isUpdateNotesPresented = false
                } onSkip: {
                    store.skipAvailableUpdate()
                }
            } else {
                Color.clear
                    .frame(width: 1, height: 1)
                    .onAppear { store.isUpdateNotesPresented = false }
            }
        }
    }

    /// Compact glass banner above the bottom bar. 查看更新 opens the
    /// full release notes; the x dismisses it for this version.
    @ViewBuilder
    private func updateBanner(release: GitHubReleaseInfo) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 17))
                .foregroundStyle(LightsOutTheme.accentText(for: scheme))
            VStack(alignment: .leading, spacing: 1) {
                Text("新版本 v\(release.version) 可用")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                Text("当前 v\(AppVersionInfo.currentVersion)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Button("查看更新") {
                store.isUpdateNotesPresented = true
            }
            .buttonStyle(.plain)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(LightsOutTheme.accentText(for: scheme))
            .help("查看 v\(release.version) 的更新日志")
            Button {
                withAnimation(overlayFade) {
                    store.dismissUpdateBanner()
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("稍后")
            .accessibilityLabel("稍后提醒更新")
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .capsule)
        .shadow(color: .black.opacity(0.24), radius: 16, y: 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("新版本 v\(release.version) 可用")
    }

    @ViewBuilder
    private func tabPage<Content: View>(_ tab: AppTab, @ViewBuilder content: () -> Content) -> some View {
        let isSelected = store.selectedTab == tab
        content()
            .opacity(isSelected ? 1 : 0)
            .allowsHitTesting(isSelected)
            // Unselected tabs stay mounted for state, but must not remain
            // reachable by keyboard focus or VoiceOver. Opacity 0 hides any
            // disabled greying on the hidden page.
            .disabled(!isSelected)
            .accessibilityHidden(!isSelected)
            .zIndex(isSelected ? 1 : 0)
    }

    /// Window-wide video drop. While playing, decline so the player's own
    /// drop handling (subtitles/danmaku) keeps priority.
    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard store.activePlayback == nil else { return false }
        let fileProviders = providers.filter {
            $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        }
        guard !fileProviders.isEmpty else { return false }
        Task { @MainActor in
            var urls: [URL] = []
            for provider in fileProviders {
                if let url = await loadFileURL(from: provider) {
                    urls.append(url)
                }
            }
            if urls.isEmpty {
                store.showToast("无法读取拖入的文件", isError: true)
            } else {
                LocalVideoOpener.open(urls: urls, store: store)
            }
        }
        return true
    }

    private func loadFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data,
                   let url = URL(dataRepresentation: data, relativeTo: nil) {
                    continuation.resume(returning: url)
                } else if let url = item as? URL {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func updateEscapeMonitor(active: Bool) {
        if active && escMonitor == nil {
            escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard event.keyCode == 53 else { return event }
                // Don't hijack Escape while another window, modal sheet, or IME
                // candidate window owns the key event.
                guard event.window === NSApp.mainWindow,
                      event.window?.attachedSheet == nil,
                      NSApp.modalWindow == nil,
                      !((NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() ?? false) else {
                    return event
                }
                if store.activePlayback != nil { return event }
                if store.selectedMediaDetail != nil {
                    withAnimation(overlayFade) {
                        store.selectedMediaDetail = nil
                    }
                    return nil
                }
                if store.isSearchPresented {
                    withAnimation(overlayFade) {
                        store.isSearchPresented = false
                    }
                    return nil
                }
                return event
            }
        } else if !active {
            removeEscapeMonitor()
        }
    }

    private func removeEscapeMonitor() {
        if let escMonitor {
            NSEvent.removeMonitor(escMonitor)
            self.escMonitor = nil
        }
    }
}

/// Release-notes sheet: full notes (plain-text rendered Markdown),
/// download / Release-page actions, and 跳过此版本.
private struct UpdateNotesSheet: View {
    let release: GitHubReleaseInfo
    let scheme: ColorScheme
    let onClose: () -> Void
    let onSkip: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(LightsOutTheme.accentText(for: scheme))
                VStack(alignment: .leading, spacing: 3) {
                    Text(release.name)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("关闭")
                .accessibilityLabel("关闭更新日志")
            }

            ScrollView {
                Text(notesText)
                    .font(.system(size: 13))
                    .lineSpacing(4)
                    .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 320)

            HStack(spacing: 10) {
                Button("跳过此版本") {
                    onSkip()
                }
                .help("不再主动提示 v\(release.version)，手动检查仍可看到")
                Spacer()
                Button("打开 Release 页面") {
                    if let url = release.releasePageURL {
                        NSWorkspace.shared.open(url)
                    }
                }
                Button("前往下载") {
                    if let url = release.bestDownloadURL {
                        NSWorkspace.shared.open(url)
                    }
                    onClose()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 520)
    }

    private var subtitle: String {
        var parts = ["v\(release.version)", "当前 v\(AppVersionInfo.currentVersion)"]
        if let date = release.publishedDateText {
            parts.append(date + "发布")
        }
        return parts.joined(separator: " · ")
    }

    private var notesText: String {
        release.displayNotes.isEmpty
            ? "这个版本没有附带更新日志，可打开 Release 页面查看详情并下载最新安装包。"
            : release.displayNotes
    }
}

/// Full-window hit-testable dismiss area for floating modals on macOS.
/// Uses a non-zero alpha fill + DragGesture(minimumDistance: 0) so clicks never get swallowed
/// by Color.clear hit-test culling, `.focusable()` responder chains, or slight trackpad drift.
private struct OverlayDismissBackdrop: View {
    let onDismiss: () -> Void

    var body: some View {
        Color.black.opacity(0.001)
            .ignoresSafeArea()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onEnded { value in
                        if hypot(value.translation.width, value.translation.height) < 16 {
                            onDismiss()
                        }
                    }
            )
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("点击空白处关闭")
    }
}
