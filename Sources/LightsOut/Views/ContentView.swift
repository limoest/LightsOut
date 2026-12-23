import AppKit
import SwiftUI

struct ContentView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appearanceController = AppearanceController.shared
    @State private var escMonitor: Any?
    @AppStorage("selectedTab") private var storedTabRaw: String = AppTab.home.rawValue
    @State private var didRestoreTab = false

    private var scheme: ColorScheme {
        appearanceController.resolvedColorScheme(for: store.settings.appearance)
    }

    private var hasOverlay: Bool {
        store.isSearchPresented || store.selectedMediaDetail != nil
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
                .accessibilityHidden(hasOverlay)
                .animation(overlayFade, value: hasOverlay)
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
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .scale(scale: 0.968)).combined(with: .offset(y: 6))
                    )
                }
                .allowsHitTesting(store.selectedMediaDetail != nil)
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
                .transition(.opacity)
                .zIndex(40)
            }

            // Floating toast feedback with smooth fade-in & fade-out
            ZStack {
                if let toast = store.toastMessage {
                    VStack {
                        HStack(spacing: 8) {
                            Image(systemName: toast.isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                                .foregroundStyle(toast.isError ? .orange : LightsOutTheme.accentBright)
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
        .environment(\.colorScheme, scheme)
        .preferredColorScheme(scheme)
        .onChange(of: store.settings.appearance, initial: true) { _, newMode in
            appearanceController.apply(mode: newMode)
        }
        .onChange(of: hasOverlay, initial: true) { _, active in
            updateEscapeMonitor(active: active)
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
        .alert(
            "发现新版本 v\(store.availableUpdate?.version ?? "")",
            isPresented: Binding(
                get: { store.availableUpdate != nil },
                set: { if !$0 { store.availableUpdate = nil } }
            ),
            presenting: store.availableUpdate
        ) { release in
            Button("前往下载") {
                if let url = release.bestDownloadURL {
                    NSWorkspace.shared.open(url)
                }
                store.availableUpdate = nil
            }
            Button("稍后", role: .cancel) {
                store.availableUpdate = nil
            }
        } message: { release in
            if release.body.isEmpty {
                Text("当前版本 v\(AppVersionInfo.currentVersion)，可前往 GitHub 下载最新安装包。")
            } else {
                Text(String(release.body.prefix(320)))
            }
        }
    }

    @ViewBuilder
    private func tabPage<Content: View>(_ tab: AppTab, @ViewBuilder content: () -> Content) -> some View {
        let isSelected = store.selectedTab == tab
        content()
            .opacity(isSelected ? 1 : 0)
            .allowsHitTesting(isSelected)
            .accessibilityHidden(!isSelected)
            .zIndex(isSelected ? 1 : 0)
    }

    private func updateEscapeMonitor(active: Bool) {
        if active && escMonitor == nil {
            escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard event.keyCode == 53 else { return event }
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
