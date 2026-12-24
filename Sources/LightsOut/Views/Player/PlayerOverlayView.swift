import AppKit
import AVFoundation
import AVKit
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

struct PlayerOverlayView: View {
    @State var session: PlaybackSession
    let onClose: () -> Void

    @Environment(AppStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Persisted playback preferences (sentinels mean "never stored", so the
    // settings defaults apply on first run; afterwards the last-used values
    // win over the settings defaults).
    @AppStorage("player.volume") private var storedVolume: Double = -1
    @AppStorage("player.rate") private var storedRate: Double = 0
    @AppStorage("player.muted") private var storedMuted: Int = -1
    @AppStorage("player.danmakuEnabled") private var storedDanmakuEnabled: Int = -1
    @AppStorage("player.subtitleEnabled") private var storedSubtitleEnabled: Int = -1
    /// Last manually chosen quality/line label; preferred again next time a
    /// resolution with the same label is offered.
    @AppStorage("player.preferredResolutionLabel") private var storedResolutionLabel: String = ""

    // System integration (PiP / Now Playing / media keys)
    @State private var pipController = PlayerPiPController()
    @State private var nowPlaying = NowPlayingController()
    @State private var playerLayer: AVPlayerLayer?
    @State private var playerWindow: NSWindow?
    @State private var isPiPActive: Bool = false
    @State private var showShortcutHelp: Bool = false
    @State private var scrollMonitor: Any?
    @State private var fullScreenObservers: [NSObjectProtocol] = []
    @State private var singleTapTask: Task<Void, Never>?
    @State private var lastTapAt: Date = .distantPast
    @State private var lastNowPlayingUpdateAt: Date = .distantPast

    @State private var player = AVPlayer()
    @State private var timeObserver: Any?
    @State private var statusObservation: NSKeyValueObservation?
    @State private var timeControlObs: NSKeyValueObservation?
    @State private var currentTime: Double = 0
    @State private var timeAnchorDate: Date = .now
    @State private var duration: Double = 0
    @State private var isPlaying: Bool = false
    @State private var wantsToPlay: Bool = true
    @State private var isBuffering: Bool = true
    @State private var isSwitchingEpisode: Bool = false
    @State private var playbackRate: Float = 1.0
    @State private var volume: Float = 1.0
    @State private var isMuted: Bool = false
    @State private var playbackError: String?
    @State private var failedResolutionIDs: Set<String> = []
    @State private var downloadSpeedBytesPerSec: Double = 0
    @State private var lastTransferredBytes: Int64 = 0
    @State private var lastSpeedSampleAt: Date = .now
    @State private var videoResolutionText: String?
    @State private var videoFPSText: String?
    @State private var fpsSampledGeneration: Int = -1
    @State private var videoBitrateText: String?
    @State private var bufferEmptyObs: NSKeyValueObservation?
    @State private var bufferKeepUpObs: NSKeyValueObservation?
    /// Incremented on every loadCurrentResolution call. Async callbacks from a
    /// superseded player item compare against this and ignore themselves, so a
    /// queued readyToPlay/failed from an old resolution can't hijack the new one.
    @State private var loadGeneration: Int = 0
    /// Incremented on every seek(to:) call so periodic ticks don't snap the
    /// slider back while AVPlayer is still landing on the seek target.
    @State private var seekGeneration: Int = 0
    @State private var isCommittingSeek: Bool = false
    /// Set first thing in teardown. Queued time-observer / Now Playing
    /// callbacks check this so they can't resurrect Control Centre info
    /// (or touch playback state) after the player has closed.
    @State private var isTornDown: Bool = false
    @State private var activeDanmakuSource: (name: String, serverURL: String, appID: String, appSecret: String)?
    @FocusState private var isPlayerFocused: Bool

    @State private var controlsVisible: Bool = true
    @State private var showBuffering: Bool = false
    @State private var hudIcon: String?
    @State private var hudText: String?
    @State private var hudVisible: Bool = false
    @State private var hudScale: CGFloat = 0.9
    @State private var hudGeneration: Int = 0
    @State private var lastStatsSampleAt: Date = .distantPast
    @State private var preferencesRestored: Bool = false
    @State private var hideTask: Task<Void, Never>?
    @State private var hasEnded: Bool = false
    @State private var isSeeking: Bool = false
    @State private var seekDraft: Double = 0
    @State private var lastSaveTick: Double = 0

    // Danmaku state
    @State private var danmakuEnabled: Bool = true
    @State private var danmakuComments: [DanmakuComment] = []
    @State private var isDanmakuPanelOpen: Bool = false
    @State private var danmakuQuery: String = ""
    @State private var danmakuSearchResults: [DanmakuSearchAnime] = []
    @State private var isSearchingDanmaku: Bool = false
    @State private var danmakuStatusText: String?
    @State private var autoMatchGeneration: Int = 0
    @State private var autoMatchDanmakuTask: Task<Void, Never>?
    @State private var autoMatchSubtitleTask: Task<Void, Never>?
    /// Own counters for manual danmaku/subtitle search & load, mirroring
    /// autoMatchGeneration: each manual operation captures its counter
    /// (plus autoMatchGeneration and the item/episode identity) and only
    /// assigns results / toasts if all still match, so a slow manual load
    /// can't land on the wrong episode after a switch, block that
    /// episode's auto-match, or toast after the player closed.
    @State private var manualDanmakuGeneration: Int = 0
    @State private var manualSubtitleGeneration: Int = 0

    // Subtitle state
    @State private var subtitleEnabled: Bool = true
    @State private var activeSubtitle: SubtitleTrack?
    @State private var isSubtitlePanelOpen: Bool = false
    @State private var subtitleQuery: String = ""
    @State private var subtitleResults: [SubtitleSearchResult] = []
    @State private var isSearchingSubtitles: Bool = false
    @State private var subtitleStatusText: String?

    private let danmakuService = DanmakuService()
    private let subtitleService = SubtitleService()
    private let speeds: [Float] = [0.75, 1.0, 1.25, 1.5, 2.0, 3.0]

    private var episodeList: [MediaEpisode] {
        session.sourceLine?.episodes ?? []
    }

    private var currentEpisodeIndex: Int? {
        guard let ep = session.episode else { return nil }
        return episodeList.firstIndex { $0.id == ep.id }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // Underlying video surface (no default AVKit chrome).
            // Single tap toggles the controls, double tap pauses/resumes.
            // The single-tap action is delayed briefly so a double tap can
            // cancel it; 0.28s keeps the controls feeling responsive.
            VideoSurfaceView(player: player) { layer, window in
                if playerLayer !== layer {
                    playerLayer = layer
                    pipController.prepare(playerLayer: layer)
                }
                if let window {
                    playerWindow = window
                }
            }
                .ignoresSafeArea()
                .onTapGesture {
                    handleVideoTap()
                }

            // Danmaku overlay (smooth 60/120fps interpolated rendering)
            DanmakuCanvasView(
                comments: danmakuComments,
                currentTime: currentTime,
                timeAnchorDate: timeAnchorDate,
                isPlaying: isPlaying && !isBuffering,
                playbackRate: playbackRate,
                isEnabled: danmakuEnabled,
                config: store.settings.danmaku
            )
            .ignoresSafeArea()

            // Subtitle overlay
            SubtitleOverlayView(
                track: subtitleEnabled ? activeSubtitle : nil,
                currentTime: currentTime,
                config: store.settings.subtitle,
                controlsVisible: controlsVisible
            )
            .ignoresSafeArea()

            // Buffering spinner (delayed 300ms so brief stalls don't flash; hidden while HUD is up)
            if showBuffering && playbackError == nil && !hudVisible {
                VStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.large)
                        .tint(.white)
                    Text(formattedSpeed.map { "正在缓冲 · \($0)" } ?? "正在缓冲高画质视频…")
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.92))
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .transition(.opacity)
            }

            // Playback error card
            if let playbackError {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(LightsOutTheme.accentBright)
                    Text("播放遇到问题")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.white)
                    Text(playbackError)
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.75))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                    HStack(spacing: 12) {
                        Button("用第三方打开") {
                            openInExternalPlayer()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(LightsOutTheme.accent)

                        Button("重试") {
                            failedResolutionIDs.removeAll()
                            loadCurrentResolution(startAt: currentTime)
                        }
                        .buttonStyle(.bordered)
                        .tint(.white)
                    }
                }
                .padding(26)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .environment(\.colorScheme, .dark)
                .transition(.opacity.combined(with: .scale(scale: 0.98)))
            }

            // Central transient HUD (play/pause, seek, volume)
            if hudVisible, let hudIcon {
                VStack(spacing: 6) {
                    Image(systemName: hudIcon)
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(.white)
                    if let hudText {
                        Text(hudText)
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.92))
                    }
                }
                .padding(.horizontal, 26)
                .padding(.vertical, 20)
                .background(Color.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .scaleEffect(reduceMotion ? 1 : hudScale)
                .transition(.opacity)
                .allowsHitTesting(false)
            }

            // Controls chrome. Pure transitions here so revealControls'
            // fast-in / slow-out withAnimation drives the timing.
            if controlsVisible {
                VStack {
                    topControlBar
                        .transition(.opacity.combined(with: .offset(y: -6)))
                    Spacer()
                    bottomControlBar
                        .transition(.opacity.combined(with: .offset(y: 6)))
                }
            }

            // Shortcut cheat sheet (? key or the ? button in the bottom bar)
            if showShortcutHelp {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()
                    .onTapGesture { showShortcutHelp = false }
                    .transition(.opacity)
                shortcutHelpCard
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            }
        }
        .animation(.easeOut(duration: 0.2), value: showShortcutHelp)
        .environment(\.colorScheme, .dark)
        .animation(.easeInOut(duration: 0.2), value: showBuffering)
        .animation(.easeOut(duration: 0.22), value: playbackError)
        .onContinuousHover { phase in
            switch phase {
            case .active:
                revealControls()
            case .ended:
                break
            }
        }
        .focusable()
        .focused($isPlayerFocused)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDroppedFiles(providers)
        }
        .onKeyPress(.space) {
            togglePlayPause()
            return .handled
        }
        .onKeyPress(.leftArrow) {
            seek(by: -10)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            seek(by: 10)
            return .handled
        }
        .onKeyPress(.upArrow) {
            adjustVolume(by: 0.1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            adjustVolume(by: -0.1)
            return .handled
        }
        .onKeyPress(.escape) {
            if showShortcutHelp {
                showShortcutHelp = false
            } else {
                closePlayer()
            }
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "dD")) { _ in
            danmakuEnabled.toggle()
            store.showToast(danmakuEnabled ? "弹幕已开启" : "弹幕已关闭")
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "fF")) { _ in
            toggleFullScreen()
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "mM")) { _ in
            toggleMute()
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "sS")) { _ in
            subtitleEnabled.toggle()
            store.showToast(subtitleEnabled ? "字幕已开启" : "字幕已关闭")
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "jJ")) { _ in
            seek(by: -10)
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "lL")) { _ in
            seek(by: 10)
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "[")) { _ in
            stepSpeed(-1)
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "]")) { _ in
            stepSpeed(1)
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "pP")) { _ in
            togglePictureInPicture()
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "?")) { _ in
            showShortcutHelp.toggle()
            revealControls()
            return .handled
        }
        .sheet(isPresented: $isDanmakuPanelOpen, onDismiss: { isPlayerFocused = true }) {
            danmakuSheet
        }
        .sheet(isPresented: $isSubtitlePanelOpen, onDismiss: { isPlayerFocused = true }) {
            subtitleSheet
        }
        // Guarded so restoring on appear doesn't write the settings
        // defaults into storage and freeze them as "last used".
        .onChange(of: volume) { _, newValue in if preferencesRestored { storedVolume = Double(newValue) } }
        .onChange(of: playbackRate) { _, newValue in if preferencesRestored { storedRate = Double(newValue) } }
        .onChange(of: isMuted) { _, newValue in if preferencesRestored { storedMuted = newValue ? 1 : 0 } }
        .onChange(of: danmakuEnabled) { _, newValue in if preferencesRestored { storedDanmakuEnabled = newValue ? 1 : 0 } }
        .onChange(of: subtitleEnabled) { _, newValue in if preferencesRestored { storedSubtitleEnabled = newValue ? 1 : 0 } } 
        .onAppear {
            isTornDown = false
            wantsToPlay = true
            // Last-used preferences win over settings defaults once stored.
            danmakuEnabled = storedDanmakuEnabled >= 0
                ? storedDanmakuEnabled == 1
                : store.settings.danmaku.isEnabledByDefault
            subtitleEnabled = storedSubtitleEnabled >= 0
                ? storedSubtitleEnabled == 1
                : store.settings.subtitle.isEnabledByDefault
            if storedVolume >= 0 { volume = Float(min(max(storedVolume, 0), 1)) }
            if storedMuted >= 0 { isMuted = storedMuted == 1 }
            if storedRate > 0, speeds.contains(where: { abs($0 - Float(storedRate)) < 0.01 }) {
                playbackRate = Float(storedRate)
            }
            player.volume = volume
            player.isMuted = isMuted
            danmakuQuery = TitleParser.extractLeadingTitle(session.item.title).isEmpty
                ? session.item.title
                : TitleParser.extractLeadingTitle(session.item.title)
            subtitleQuery = danmakuQuery
            // Prefer the quality/line label chosen last time, if offered again.
            if !storedResolutionLabel.isEmpty,
               let preferred = session.resolutions.first(where: { $0.label == storedResolutionLabel }) {
                session.selectedResolutionID = preferred.id
            }
            pipController.onActiveChange = { active in
                isPiPActive = active
                if !active { revealControls() }
            }
            setUpNowPlaying()
            installScrollMonitor()
            installFullScreenObservers()
            setupTimeControlObserver()
            setupTimeObserver()
            loadCurrentResolution(startAt: session.resumeSeconds)
            // Write back the preferred-resolution choice made above so a
            // window close/reopen keeps it.
            syncSessionToStore()
            revealControls()
            isPlayerFocused = true
            startAutoMatch(resetExisting: false)
            DispatchQueue.main.async { preferencesRestored = true }
        }
        .onDisappear {
            if !isTornDown {
                saveProgress(syncStore: true)
                // If activePlayback was replaced (e.g. Finder opened another file),
                // clean up any temp files owned by this superseded session.
                if store.activePlayback?.id != session.id {
                    cleanTempFiles(session.savedFileIDsToClean)
                }
                teardown()
            }
        }
        // Auto-advance: only react when the item that finished is still the
        // player's current item (a stale item finishing after a switch is ignored).
        // SwiftUI owns this subscription, so it is removed with the view.
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { notification in
            guard !isTornDown,
                  let endedItem = notification.object as? AVPlayerItem,
                  endedItem === player.currentItem else { return }
            handlePlaybackEnded()
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime)) { notification in
            guard !isTornDown,
                  let failedItem = notification.object as? AVPlayerItem,
                  failedItem === player.currentItem else { return }
            let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            handleItemFailure(error: error, resumeAt: currentTime)
        }
        .task(id: isBuffering) {
            guard isBuffering else {
                showBuffering = false
                return
            }
            // Only surface the spinner if buffering lasts past 300ms.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, isBuffering else { return }
            showBuffering = true
            while !Task.isCancelled && isBuffering {
                samplePlaybackStats(for: player.currentItem)
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    // MARK: - Top Control Bar

    private var topControlBar: some View {
        HStack(spacing: 12) {
            Button {
                closePlayer()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .glassEffect(.regular.interactive(), in: .circle)
            }
            .buttonStyle(.plain)
            .help("关闭播放器 (Esc)")
            .accessibilityLabel("关闭播放器")

            VStack(alignment: .leading, spacing: 3) {
                Text(session.item.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                HStack(spacing: 7) {
                    if let epTitle = session.episode?.title {
                        Text(epTitle)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.70))
                            .lineLimit(1)
                    }
                    if let statsSummary = playbackStatsSummary {
                        Text("·")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.35))
                        Text(statsSummary)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.78))
                            .lineLimit(1)
                    }
                    if isLikelyDolbyVision {
                        Text("DV")
                            .font(.system(size: 9.5, weight: .bold, design: .rounded))
                            .foregroundStyle(LightsOutTheme.accentBright)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(LightsOutTheme.accent.opacity(0.22), in: .capsule)
                            .help("检测到杜比视界源：若画面偏绿发紫（Profile 5 色彩空间），请切换其他 SDR/HDR10 线路，或点右上角「用第三方打开」")
                    }
                }
            }

            Spacer()

            // Danmaku button
            Button {
                isDanmakuPanelOpen = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: danmakuEnabled ? "captions.bubble.fill" : "captions.bubble")
                    Text(danmakuComments.isEmpty ? "弹幕" : "弹幕 \(danmakuComments.count)")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(danmakuEnabled && !danmakuComments.isEmpty ? LightsOutTheme.accentBright : .white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .glassEffect(.regular.interactive(), in: .capsule)
            }
            .buttonStyle(.plain)
            .help("弹幕搜索与设置（开关弹幕按 D）")
            .accessibilityLabel("弹幕搜索与设置")

            // Subtitle button
            Button {
                isSubtitlePanelOpen = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: subtitleEnabled && activeSubtitle != nil ? "captions.bubble.fill" : "text.bubble")
                    Text(activeSubtitle != nil ? (subtitleEnabled ? "字幕已挂载" : "字幕已关") : "字幕")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(subtitleEnabled && activeSubtitle != nil ? LightsOutTheme.accentBright : .white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .glassEffect(.regular.interactive(), in: .capsule)
            }
            .buttonStyle(.plain)
            .help("字幕搜索与设置（开关字幕按 S）")
            .accessibilityLabel("字幕搜索与设置")

            // Generic external player button — NO third-party brand names!
            Button {
                openInExternalPlayer()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.up.right.square")
                    Text("用第三方打开")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .glassEffect(.regular.interactive(), in: .capsule)
            }
            .buttonStyle(.plain)
            .help("使用本机已安装的其他播放器打开当前视频")
            .accessibilityLabel("用第三方播放器打开")
        }
        .padding(.horizontal, 22)
        .padding(.top, 20)
        .padding(.bottom, 16)
        .background(
            LinearGradient(colors: [Color.black.opacity(0.68), .clear], startPoint: .top, endPoint: .bottom)
        )
    }

    // MARK: - Bottom Control Bar

    private var bottomControlBar: some View {
        VStack(spacing: 10) {
            // Seek timeline
            HStack(spacing: 12) {
                Text(WatchRecord.formatTime(isSeeking ? seekDraft : currentTime))
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 58, alignment: .trailing)

                PlayerCapsuleSlider(
                    value: Binding(
                        get: { isSeeking ? seekDraft : currentTime },
                        set: { newVal in
                            isSeeking = true
                            seekDraft = newVal
                        }
                    ),
                    range: 0...max(duration, 1),
                    fillColor: LightsOutTheme.accent,
                    trackHeight: 4,
                    thumbSize: 12,
                    onEditingChanged: { editing in
                        if editing {
                            isSeeking = true
                            hideTask?.cancel()
                        } else if isSeeking {
                            let target = seekDraft
                            isSeeking = false
                            seek(to: target)
                        }
                    },
                    accessibilityLabelText: "播放进度",
                    accessibilityValueText: "\(WatchRecord.formatTime(isSeeking ? seekDraft : currentTime)) / \(WatchRecord.formatTime(duration))",
                    accessibilityStep: 10
                )
                .disabled(duration <= 0)
                .frame(height: 18)

                Text(WatchRecord.formatTime(duration))
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.68))
                    .frame(width: 58, alignment: .leading)
            }

            // Main buttons row
            HStack(spacing: 14) {
                if let idx = currentEpisodeIndex, idx > 0 {
                    Button {
                        Task { await switchToEpisode(episodeList[idx - 1]) }
                    } label: {
                        if isSwitchingEpisode {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "backward.end.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(.white.opacity(0.88))
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(isSwitchingEpisode)
                    .help("播放上一集：\(episodeList[idx - 1].title)")
                    .accessibilityLabel("播放上一集")
                }

                Button { seek(by: -10) } label: {
                    Image(systemName: "gobackward.10")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.88))
                }
                .buttonStyle(.plain)
                .help("快退 10 秒 (J / ←)")
                .accessibilityLabel("快退 10 秒")

                Button { togglePlayPause() } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 42, height: 42)
                        .background(LightsOutTheme.accentGradient(), in: .circle)
                }
                .buttonStyle(.plain)
                .help(isPlaying ? "暂停 (空格)" : "播放 (空格)")
                .accessibilityLabel(isPlaying ? "暂停" : "播放")

                Button { seek(by: 10) } label: {
                    Image(systemName: "goforward.10")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.88))
                }
                .buttonStyle(.plain)
                .help("快进 10 秒 (L / →)")
                .accessibilityLabel("快进 10 秒")

                if let idx = currentEpisodeIndex, idx + 1 < episodeList.count {
                    Button {
                        Task { await switchToEpisode(episodeList[idx + 1]) }
                    } label: {
                        if isSwitchingEpisode {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "forward.end.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(.white.opacity(0.88))
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(isSwitchingEpisode)
                    .help("播放下一集：\(episodeList[idx + 1].title)")
                    .accessibilityLabel("播放下一集")
                }

                // Volume
                HStack(spacing: 6) {
                    Button {
                        toggleMute()
                    } label: {
                        Image(systemName: isMuted || volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(width: 22)
                    }
                    .buttonStyle(.plain)
                    .help(isMuted ? "取消静音 (M)" : "静音 (M)")
                    .accessibilityLabel(isMuted ? "取消静音" : "静音")
                    PlayerCapsuleSlider(
                        value: Binding(
                            get: { isMuted ? 0 : Double(volume) },
                            set: { val in
                                volume = Float(val)
                                isMuted = val == 0
                                player.volume = volume
                                player.isMuted = isMuted
                            }
                        ),
                        range: 0...1,
                        fillColor: .white,
                        trackHeight: 3.5,
                        thumbSize: 10,
                        accessibilityLabelText: "音量",
                        accessibilityValueText: isMuted || volume == 0 ? "静音" : "\(Int((volume * 100).rounded()))%",
                        accessibilityStep: 0.1
                    )
                    .frame(width: 78, height: 18)
                }

                Spacer()

                // Danmaku quick toggle
                Button {
                    danmakuEnabled.toggle()
                } label: {
                    Text(danmakuEnabled ? "弹" : "弹✕")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(danmakuEnabled ? LightsOutTheme.accentBright : .white.opacity(0.55))
                        .frame(width: 30, height: 26)
                        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("开关弹幕 (D)")
                .accessibilityLabel(danmakuEnabled ? "关闭弹幕" : "开启弹幕")

                // Subtitle quick toggle
                Button {
                    subtitleEnabled.toggle()
                } label: {
                    Text(subtitleEnabled ? "字" : "字✕")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(subtitleEnabled ? LightsOutTheme.accentBright : .white.opacity(0.55))
                        .frame(width: 30, height: 26)
                        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("开关字幕 (S)")
                .accessibilityLabel(subtitleEnabled ? "关闭字幕" : "开启字幕")

                // Resolution menu
                if !session.resolutions.isEmpty {
                    Menu {
                        ForEach(session.resolutions) { res in
                            Button {
                                session.selectedResolutionID = res.id
                                storedResolutionLabel = res.label
                                failedResolutionIDs.removeAll()
                                syncSessionToStore()
                                loadCurrentResolution(startAt: currentTime)
                            } label: {
                                HStack {
                                    Text(res.label)
                                    if res.id == session.currentResolution?.id {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(session.currentResolution?.label ?? "画质")
                                .font(.system(size: 12, weight: .semibold))
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 9, weight: .bold))
                                .opacity(0.75)
                        }
                        .foregroundStyle(LightsOutTheme.accentBright)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.14), in: .capsule)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("切换画质 / 线路")
                    .accessibilityLabel("切换画质")
                }

                // Speed menu
                Menu {
                    ForEach(speeds, id: \.self) { sp in
                        Button {
                            playbackRate = sp
                            if isPlaying { player.rate = sp }
                            updateNowPlaying()
                        } label: {
                            HStack {
                                Text(sp == 1.0 ? "1.0× 正常" : String(format: "%.2g×", sp))
                                if abs(playbackRate - sp) < 0.01 {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(String(format: "%.2g×", playbackRate))
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .opacity(0.7)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.14), in: .capsule)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("播放倍速（[ 减速 / ] 加速）")
                .accessibilityLabel("播放倍速")

                if PlayerPiPController.isSupported {
                    Button { togglePictureInPicture() } label: {
                        Image(systemName: isPiPActive ? "pip.exit" : "pip.enter")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(isPiPActive ? LightsOutTheme.accentBright : .white.opacity(0.88))
                    }
                    .buttonStyle(.plain)
                    .help(isPiPActive ? "退出画中画 (P)" : "画中画 (P)")
                    .accessibilityLabel(isPiPActive ? "退出画中画" : "画中画")
                }

                Button {
                    showShortcutHelp.toggle()
                    revealControls()
                } label: {
                    Image(systemName: "questionmark.circle")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.88))
                }
                .buttonStyle(.plain)
                .help("快捷键一览 (?)")
                .accessibilityLabel("快捷键一览")

                Button { toggleFullScreen() } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.88))
                }
                .buttonStyle(.plain)
                .help("全屏 (F)")
                .accessibilityLabel("全屏")
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 22)
        .padding(.bottom, 18)
    }

    // MARK: - Danmaku Sheet

    private var danmakuSheet: some View {
        @Bindable var bindableStore = store
        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("弹幕搜索与设置")
                    .font(.system(size: 18, weight: .bold))
                Spacer()
                Button("完成") { isDanmakuPanelOpen = false }
                    .buttonStyle(.borderedProminent)
                    .tint(LightsOutTheme.accent)
            }

            HStack(spacing: 10) {
                TextField("输入片名搜索弹幕（兼容弹弹play v2 接口）", text: $danmakuQuery)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        guard !isSearchingDanmaku else { return }
                        Task { await searchDanmaku() }
                    }
                Button(isSearchingDanmaku ? "搜索中…" : "搜索") {
                    Task { await searchDanmaku() }
                }
                .disabled(isSearchingDanmaku)
                Button("导入 XML") {
                    importLocalDanmaku()
                }
            }

            if let danmakuStatusText {
                Text(danmakuStatusText)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            if !danmakuSearchResults.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(danmakuSearchResults) { anime in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(anime.title)
                                    .font(.system(size: 13.5, weight: .semibold))
                                if !anime.episodes.isEmpty {
                                    // Full episode list (no 24-episode cap); the outer
                                    // ScrollView scrolls it and LazyVGrid keeps long
                                    // series cheap to render.
                                    LazyVGrid(
                                        columns: [GridItem(.adaptive(minimum: 108, maximum: 180), spacing: 6)],
                                        alignment: .leading,
                                        spacing: 6
                                    ) {
                                        ForEach(anime.episodes) { ep in
                                            Button {
                                                Task { await loadDanmaku(episodeID: ep.id, title: "\(anime.title) \(ep.title)") }
                                            } label: {
                                                Text(Self.compactDanmakuEpisodeTitle(ep.title))
                                                    .lineLimit(1)
                                                    .frame(maxWidth: .infinity)
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                            .help(ep.title)
                                        }
                                    }
                                } else {
                                    Button("展开分集列表") {
                                        Task { await expandAnimeEpisodes(anime) }
                                    }
                                    .font(.system(size: 12))
                                    .buttonStyle(.plain)
                                    .foregroundStyle(LightsOutTheme.accent)
                                }
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                }
                .frame(maxHeight: 200)
            }

            Divider()

            Toggle("显示弹幕", isOn: $danmakuEnabled)

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                GridRow {
                    Text("不透明度").font(.system(size: 12.5))
                    Slider(value: $bindableStore.settings.danmaku.opacity, in: 0.2...1.0)
                    Text("\(Int(store.settings.danmaku.opacity * 100))%").font(.system(size: 12, design: .monospaced))
                }
                GridRow {
                    Text("字号").font(.system(size: 12.5))
                    Slider(value: $bindableStore.settings.danmaku.fontSize, in: 14...32)
                    Text("\(Int(store.settings.danmaku.fontSize))").font(.system(size: 12, design: .monospaced))
                }
                GridRow {
                    Text("显示区域").font(.system(size: 12.5))
                    Slider(value: $bindableStore.settings.danmaku.displayAreaRatio, in: 0.25...1.0)
                    Text("\(Int(store.settings.danmaku.displayAreaRatio * 100))%").font(.system(size: 12, design: .monospaced))
                }
                GridRow {
                    Text("时间偏移").font(.system(size: 12.5))
                    Slider(value: $bindableStore.settings.danmaku.offsetSeconds, in: -30...30)
                    Text(String(format: "%+.1fs", store.settings.danmaku.offsetSeconds)).font(.system(size: 12, design: .monospaced))
                }
            }
        }
        .padding(22)
        .frame(width: 560)
    }

    // MARK: - Subtitle Sheet

    private var subtitleSheet: some View {
        @Bindable var bindableStore = store
        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("字幕搜索与加载")
                    .font(.system(size: 18, weight: .bold))
                Spacer()
                if activeSubtitle != nil {
                    Toggle("显示", isOn: $subtitleEnabled)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    Button("移除当前字幕") {
                        manualSubtitleGeneration += 1
                        isSearchingSubtitles = false
                        activeSubtitle = nil
                        subtitleStatusText = nil
                    }
                        .foregroundStyle(.red)
                }
                Button("完成") { isSubtitlePanelOpen = false }
                    .buttonStyle(.borderedProminent)
                    .tint(LightsOutTheme.accent)
            }

            HStack(spacing: 10) {
                TextField("输入片名在线搜字幕（需先在「我的」填写 API Key）", text: $subtitleQuery)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        guard !isSearchingSubtitles else { return }
                        Task { await searchSubtitles() }
                    }
                Button(isSearchingSubtitles ? "搜索中…" : "搜索") {
                    Task { await searchSubtitles() }
                }
                .disabled(isSearchingSubtitles)
                Button("本地导入") {
                    importLocalSubtitle()
                }
            }

            if let subtitleStatusText {
                Text(subtitleStatusText)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            if !subtitleResults.isEmpty {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(subtitleResults) { sub in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(sub.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                                    Text("\(sub.sourceName) · \(sub.language) · \(sub.format.uppercased())")
                                        .font(.system(size: 11)).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("加载") {
                                    Task { await loadRemoteSubtitle(sub) }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            .padding(9)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                }
                .frame(maxHeight: 190)
            }

            Divider()

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                GridRow {
                    Text("字幕字号").font(.system(size: 12.5))
                    Slider(value: $bindableStore.settings.subtitle.fontSize, in: 16...40)
                    Text("\(Int(store.settings.subtitle.fontSize))").font(.system(size: 12, design: .monospaced))
                }
                GridRow {
                    Text("时间偏移").font(.system(size: 12.5))
                    Slider(value: $bindableStore.settings.subtitle.offsetSeconds, in: -15...15)
                    Text(String(format: "%+.1fs", store.settings.subtitle.offsetSeconds)).font(.system(size: 12, design: .monospaced))
                }
            }
            Toggle("显示半透明字幕底框", isOn: $bindableStore.settings.subtitle.showBackgroundPill)
        }
        .padding(22)
        .frame(width: 560)
    }

    // MARK: - Playback Stats Helpers

    private var formattedSpeed: String? {
        guard downloadSpeedBytesPerSec >= 1024 else { return nil }
        let mb = downloadSpeedBytesPerSec / (1024 * 1024)
        if mb >= 1.0 {
            return String(format: "%.1f MB/s", mb)
        }
        return String(format: "%.0f KB/s", downloadSpeedBytesPerSec / 1024)
    }

    private var playbackStatsSummary: String? {
        var parts: [String] = []
        if let videoResolutionText { parts.append(videoResolutionText) }
        if let videoFPSText { parts.append(videoFPSText) }
        if let videoBitrateText { parts.append(videoBitrateText) }
        if let speed = formattedSpeed { parts.append(speed) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var isLikelyDolbyVision: Bool {
        let combined = "\(session.item.title) \(session.episode?.title ?? "") \(session.sourceLine?.title ?? "")".lowercased()
        return combined.contains("杜比视界")
            || combined.contains("dovi")
            || combined.contains("dolby vision")
            || combined.range(of: #"\bdv\b"#, options: .regularExpression) != nil
    }

    private func samplePlaybackStats(for item: AVPlayerItem?) {
        guard let item else { return }

        // Resolution
        let size = item.presentationSize
        if size.width > 0 && size.height > 0 {
            videoResolutionText = "\(Int(size.width.rounded()))×\(Int(size.height.rounded()))"
        }

        // FPS (sample at most once per loaded item generation so HLS streams
        // with nominalFrameRate == 0 don't spawn a 1 Hz background task loop).
        if videoFPSText == nil && fpsSampledGeneration != loadGeneration {
            let gen = loadGeneration
            fpsSampledGeneration = gen
            let asset = item.asset
            Task {
                if let tracks = try? await asset.loadTracks(withMediaType: .video),
                   let videoTrack = tracks.first,
                   let fps = try? await videoTrack.load(.nominalFrameRate),
                   fps > 0 {
                    let formatted: String
                    if abs(fps - fps.rounded()) < 0.05 {
                        formatted = "\(Int(fps.rounded()))fps"
                    } else {
                        formatted = String(format: "%.2ffps", fps)
                    }
                    await MainActor.run {
                        guard !self.isTornDown, gen == self.loadGeneration else { return }
                        self.videoFPSText = formatted
                    }
                }
            }
        }

        // Network download speed & bitrate from accessLog
        if let event = item.accessLog()?.events.last {
            let now = Date()
            let elapsed = now.timeIntervalSince(lastSpeedSampleAt)
            let bytes = event.numberOfBytesTransferred
            if bytes < lastTransferredBytes {
                // New access log event after seek / stream reconnect.
                lastTransferredBytes = bytes
                lastSpeedSampleAt = now
                downloadSpeedBytesPerSec = event.observedBitrate > 0 ? event.observedBitrate / 8.0 : 0
            } else if bytes > lastTransferredBytes && lastTransferredBytes > 0 && elapsed >= 0.3 {
                downloadSpeedBytesPerSec = Double(bytes - lastTransferredBytes) / elapsed
                lastTransferredBytes = bytes
                lastSpeedSampleAt = now
            } else if lastTransferredBytes == 0 && bytes > 0 {
                lastTransferredBytes = bytes
                lastSpeedSampleAt = now
                if event.observedBitrate > 0 {
                    downloadSpeedBytesPerSec = event.observedBitrate / 8.0
                }
            } else if bytes == lastTransferredBytes && elapsed >= 2.0 {
                downloadSpeedBytesPerSec = 0
            } else if event.observedBitrate > 0 {
                downloadSpeedBytesPerSec = event.observedBitrate / 8.0
            }

            let bps = event.indicatedBitrate > 0 ? event.indicatedBitrate : event.observedBitrate
            if bps > 0 {
                videoBitrateText = String(format: "%.1f Mbps", bps / 1_000_000.0)
            }
        }
    }

    // MARK: - Playback Actions

    private func loadCurrentResolution(startAt: Double) {
        hasEnded = false
        loadGeneration += 1
        let generation = loadGeneration
        isCommittingSeek = false
        playbackError = nil
        isBuffering = true
        downloadSpeedBytesPerSec = 0
        lastTransferredBytes = 0
        lastSpeedSampleAt = .now
        videoResolutionText = nil
        videoFPSText = nil
        videoBitrateText = nil

        guard let res = session.currentResolution,
              let url = URL(string: res.url) else {
            // Stop whatever was playing before (previous episode/line):
            // leaving the old item in place would keep it playing under
            // the new episode and record its progress against it. This
            // also covers a manual line switch to an invalid URL, which
            // goes through this same path.
            player.pause()
            player.replaceCurrentItem(with: nil)
            isPlaying = false
            playbackError = "当前线路没有返回有效的播放地址。"
            isBuffering = false
            updateNowPlaying()
            return
        }

        var options: [String: Any] = [:]
        if !res.headers.isEmpty {
            options["AVURLAssetHTTPHeaderFieldsKey"] = res.headers
        }
        let asset = AVURLAsset(url: url, options: options)
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 5

        statusObservation?.invalidate()
        bufferEmptyObs?.invalidate()
        bufferKeepUpObs?.invalidate()

        statusObservation = item.observe(\.status, options: [.new]) { observed, _ in
            Task { @MainActor in
                // Ignore callbacks queued by an item that has since been replaced
                // (rapid quality/episode switching), otherwise a stale readyToPlay
                // or failed could restart or auto-switch away from the new item.
                guard !isTornDown, generation == loadGeneration, observed === player.currentItem else { return }
                switch observed.status {
                case .readyToPlay:
                    isBuffering = false
                    let dur = observed.duration.seconds
                    if dur.isFinite && dur > 0 { duration = dur }
                    samplePlaybackStats(for: observed)
                    if startAt > 2 {
                        let tolerance = CMTime(seconds: 0.5, preferredTimescale: 600)
                        await player.seek(
                            to: CMTime(seconds: startAt, preferredTimescale: 600),
                            toleranceBefore: tolerance,
                            toleranceAfter: tolerance
                        )
                        guard !isTornDown, generation == loadGeneration, observed === player.currentItem else { return }
                    }
                    if wantsToPlay {
                        player.playImmediately(atRate: playbackRate)
                        isPlaying = true
                    } else {
                        player.pause()
                        isPlaying = false
                    }
                    updateNowPlaying()
                case .failed:
                    handleItemFailure(error: observed.error, resumeAt: max(startAt, currentTime))
                default:
                    break
                }
            }
        }

        bufferEmptyObs = item.observe(\.isPlaybackBufferEmpty, options: [.new]) { observed, _ in
            Task { @MainActor in
                guard !isTornDown, generation == loadGeneration, observed === player.currentItem else { return }
                if observed.isPlaybackBufferEmpty && observed.status == .readyToPlay && wantsToPlay {
                    isBuffering = true
                }
            }
        }
        bufferKeepUpObs = item.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) { observed, _ in
            Task { @MainActor in
                guard !isTornDown, generation == loadGeneration, observed === player.currentItem else { return }
                if observed.isPlaybackLikelyToKeepUp {
                    isBuffering = false
                }
            }
        }

        player.replaceCurrentItem(with: item)
    }

    private func handleItemFailure(error: Error?, resumeAt: Double) {
        if let res = session.currentResolution {
            failedResolutionIDs.insert(res.id)
            if let fallback = session.resolutions.first(where: { !failedResolutionIDs.contains($0.id) }) {
                let prevLabel = res.label
                session.selectedResolutionID = fallback.id
                syncSessionToStore()
                store.showToast("「\(prevLabel)」无法直接解码，已自动切换至「\(fallback.label)」")
                loadCurrentResolution(startAt: resumeAt)
                return
            }
        }
        isBuffering = false
        isPlaying = false
        playbackError = error?.localizedDescription ?? "当前编码或格式无法直接内嵌播放，建议点击「用第三方打开」。"
        updateNowPlaying()
    }

    private func setupTimeControlObserver() {
        timeControlObs?.invalidate()
        timeControlObs = player.observe(\.timeControlStatus, options: [.new]) { observed, _ in
            Task { @MainActor in
                guard !isTornDown else { return }
                switch observed.timeControlStatus {
                case .playing:
                    isPlaying = true
                    isBuffering = false
                case .waitingToPlayAtSpecifiedRate:
                    isPlaying = wantsToPlay
                    if wantsToPlay {
                        isBuffering = true
                    }
                case .paused:
                    isPlaying = false
                    if observed.currentItem?.status != .unknown {
                        isBuffering = false
                    }
                @unknown default:
                    break
                }
            }
        }
    }

    private func setupTimeObserver() {
        if let existing = timeObserver {
            player.removeTimeObserver(existing)
            timeObserver = nil
        }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.2, preferredTimescale: 600),
            queue: .main
        ) { time in
            Task { @MainActor in
                guard !isTornDown else { return }
                // Stats (speed/bitrate/resolution) only matter while buffering
                // or while the chrome is up; sample at most once a second.
                if isBuffering || controlsVisible,
                   Date().timeIntervalSince(lastStatsSampleAt) >= 1 {
                    lastStatsSampleAt = .now
                    samplePlaybackStats(for: player.currentItem)
                }
                // Keep Control Centre / media keys in sync about once a second.
                if Date().timeIntervalSince(lastNowPlayingUpdateAt) >= 1 {
                    lastNowPlayingUpdateAt = .now
                    updateNowPlaying()
                }
                guard !isSeeking, !isCommittingSeek else { return }
                let secs = time.seconds
                guard secs.isFinite else { return }
                currentTime = secs
                timeAnchorDate = .now
                if let dur = player.currentItem?.duration.seconds, dur.isFinite && dur > 0 {
                    duration = dur
                }
                // Use timeControlStatus rather than raw `rate > 0`: while a
                // remote stream is briefly buffering (.waitingToPlayAtSpecifiedRate),
                // rate is 0 even though the user wants it to play.
                switch player.timeControlStatus {
                case .playing:
                    isPlaying = true
                    isBuffering = false
                case .waitingToPlayAtSpecifiedRate:
                    isPlaying = wantsToPlay
                    if wantsToPlay { isBuffering = true }
                case .paused:
                    isPlaying = false
                    if player.currentItem?.status != .unknown {
                        isBuffering = false
                    }
                @unknown default:
                    isPlaying = player.rate > 0.01
                }
                if abs(secs - lastSaveTick) >= 5.0 && secs > 3 {
                    lastSaveTick = secs
                    // Don't mutate store.activePlayback on every 5s tick, which would
                    // trigger a full ContentView/PlayerOverlayView body re-evaluation.
                    saveProgress(syncStore: false)
                }
            }
        }
    }

    private func togglePlayPause() {
        guard !isTornDown else { return }
        guard playbackError == nil else { return }
        if isPlaying {
            wantsToPlay = false
            player.pause()
            isPlaying = false
            isBuffering = false
            saveProgress(syncStore: true)
        } else {
            wantsToPlay = true
            isPlaying = true
            if hasEnded || (duration > 0 && duration.isFinite && currentTime >= duration - 0.5) {
                // Replay after the item ended: seek back to the start
                // first (seek's completion resumes playback because
                // wantsToPlay/isPlaying are already true). Playing
                // directly at the end would just end again.
                hasEnded = false
                seek(to: 0)
            } else {
                player.playImmediately(atRate: playbackRate)
            }
        }
        showHUD(icon: isPlaying ? "play.fill" : "pause.fill")
        updateNowPlaying()
        revealControls()
    }

    private func seek(by delta: Double) {
        guard !isTornDown else { return }
        guard duration > 0 else { return }
        seek(to: min(max(currentTime + delta, 0), duration))
        let secs = Int(abs(delta).rounded())
        let icon: String
        if secs == 10 {
            icon = delta < 0 ? "gobackward.10" : "goforward.10"
        } else if secs == 15 {
            icon = delta < 0 ? "gobackward.15" : "goforward.15"
        } else {
            icon = delta < 0 ? "gobackward" : "goforward"
        }
        showHUD(
            icon: icon,
            text: delta < 0 ? "-\(secs) 秒" : "+\(secs) 秒"
        )
    }

    private func toggleMute() {
        isMuted.toggle()
        player.isMuted = isMuted
        showHUD(
            icon: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
            text: isMuted ? "静音" : "\(Int((volume * 100).rounded()))%"
        )
        revealControls()
    }

    /// Central transient feedback. Generation guard makes rapid repeats
    /// restart the fade instead of stacking.
    private func showHUD(icon: String, text: String? = nil) {
        hudGeneration += 1
        let generation = hudGeneration
        hudIcon = icon
        hudText = text
        hudScale = 0.9
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.32, dampingFraction: 0.85)) {
            hudVisible = true
            hudScale = 1
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            guard generation == hudGeneration else { return }
            withAnimation(.easeIn(duration: 0.25)) {
                hudVisible = false
            }
        }
    }

    /// Uses `setHiddenUntilMouseMoves` instead of reference-counted
    /// `NSCursor.hide()` so moving the mouse anywhere immediately restores
    /// the cursor and it can never stay permanently invisible.
    private func setCursorHidden(_ hidden: Bool) {
        if hidden {
            guard NSApp.isActive,
                  isPlaying,
                  !isSeeking,
                  !isDanmakuPanelOpen,
                  !isSubtitlePanelOpen,
                  !showShortcutHelp,
                  let window = playerWindow ?? NSApp.keyWindow,
                  window.isKeyWindow,
                  window.frame.contains(NSEvent.mouseLocation) else {
                return
            }
            NSCursor.setHiddenUntilMouseMoves(true)
        } else {
            NSCursor.setHiddenUntilMouseMoves(false)
        }
    }

    private func seek(to seconds: Double) {
        guard !isTornDown else { return }
        if duration <= 0 || seconds < duration - 0.5 { hasEnded = false }
        let clamped = duration > 0 ? min(max(seconds, 0), duration) : max(seconds, 0)
        let shouldResume = wantsToPlay && isPlaying
        let gen = loadGeneration
        seekGeneration += 1
        let sGen = seekGeneration
        isCommittingSeek = true
        currentTime = clamped
        timeAnchorDate = .now
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        let tolerance = CMTime(seconds: 0.5, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak player] finished in
            Task { @MainActor in
                if sGen == seekGeneration {
                    isCommittingSeek = false
                }
                guard finished, !isTornDown, gen == loadGeneration, shouldResume, wantsToPlay else { return }
                player?.playImmediately(atRate: playbackRate)
            }
        }
        revealControls()
    }

    /// Called when the current item plays to the end. In episode mode this
    /// auto-advances to the next episode (switchToEpisode saves progress for
    /// the finished one first); otherwise it just settles into a paused state.
    private func handlePlaybackEnded() {
        if let idx = currentEpisodeIndex, idx + 1 < episodeList.count {
            guard !isSwitchingEpisode else { return }
            Task { await switchToEpisode(episodeList[idx + 1]) }
        } else {
            hasEnded = true
            saveProgress(syncStore: true)
            wantsToPlay = false
            isPlaying = false
            isBuffering = false
            updateNowPlaying()
            revealControls()
        }
    }

    private func cleanTempFiles(_ ids: [String]) {
        guard store.settings.autoCleanTempFolder,
              !ids.isEmpty,
              let cookie = store.quarkCookie, !cookie.isEmpty else { return }
        Task {
            do {
                try await QuarkClient.shared.deleteFiles(fileIDs: ids, cookie: cookie)
                await MainActor.run {
                    store.tempFileIDs.removeAll { ids.contains($0) }
                }
            } catch {
                AppLog.failure(.quark, "清理临时转存文件", error)
            }
        }
    }

    private func switchToEpisode(_ nextEpisode: MediaEpisode) async {
        guard !isSwitchingEpisode else { return }
        isSwitchingEpisode = true
        defer { isSwitchingEpisode = false }

        saveProgress(syncStore: true)
        let oldTempIDs = session.savedFileIDsToClean
        var newTempIDs: [String] = []

        do {
            var newResolutions: [PlayableResolution] = []
            var nextLocalURL: URL?

            if let direct = nextEpisode.streamURL, !direct.isEmpty {
                newResolutions = [PlayableResolution(id: "direct", label: "直连", url: direct, headers: [:])]
                if let url = URL(string: direct), url.isFileURL {
                    nextLocalURL = url
                }
            } else {
                guard let cookie = store.quarkCookie, !cookie.isEmpty else {
                    store.showToast("请先登录网盘账号", isError: true)
                    return
                }
                var targetFileID: String
                if let shareToken = nextEpisode.shareFidToken, let fid = nextEpisode.fileId {
                    var pwdID = session.sourceLine?.sharePwdID
                    var stoken = session.sourceLine?.shareStoken
                    if (pwdID == nil || stoken == nil), let shareURL = session.sourceLine?.shareURL {
                        let listing = try await QuarkClient.shared.parseShare(
                            urlString: shareURL,
                            passcode: session.sourceLine?.passcode,
                            cookie: cookie
                        )
                        guard !isTornDown else { return }
                        pwdID = listing.pwdID
                        stoken = listing.stoken
                        session.sourceLine?.sharePwdID = pwdID
                        session.sourceLine?.shareStoken = stoken
                    }
                    guard let pwdID, let stoken else {
                        throw QuarkError.invalidShareLink
                    }
                    let tempDirID = try await QuarkClient.shared.ensureFolder(named: store.settings.tempFolderName, cookie: cookie)
                    guard !isTornDown else { return }
                    let saved = try await QuarkClient.shared.saveShareFile(
                        pwdID: pwdID,
                        stoken: stoken,
                        fid: fid,
                        shareFidToken: shareToken,
                        toDirID: tempDirID,
                        cookie: cookie
                    )
                    guard let firstSaved = saved.first else { throw QuarkError.noPlayableURL }
                    targetFileID = firstSaved
                    newTempIDs = saved
                    store.trackTempFileIDs(saved)
                    if isTornDown {
                        cleanTempFiles(newTempIDs)
                        return
                    }
                } else if let fid = nextEpisode.fileId {
                    targetFileID = fid
                } else {
                    throw QuarkError.noPlayableURL
                }
                newResolutions = try await QuarkClient.shared.resolvePlayableResolutions(
                    fileID: targetFileID,
                    preferHighest: store.settings.preferHighestQuality,
                    cookie: cookie
                )
            }

            if isTornDown {
                cleanTempFiles(newTempIDs)
                return
            }

            cleanTempFiles(oldTempIDs)

            let resume = store.resumePosition(for: session.item.id, episodeID: nextEpisode.id)
            session.episode = nextEpisode
            session.localFileURL = nextLocalURL
            session.resolutions = newResolutions
            session.selectedResolutionID = newResolutions.first(where: { $0.label == storedResolutionLabel })?.id
                ?? newResolutions.first?.id ?? "original"
            failedResolutionIDs.removeAll()
            session.resumeSeconds = resume
            session.savedFileIDsToClean = newTempIDs
            // Keep the store's session in step: closing and reopening the
            // window rebuilds this view from store.activePlayback, which
            // must point at the new episode, not the one first opened.
            syncSessionToStore()
            wantsToPlay = true
            currentTime = 0
            duration = 0
            lastSaveTick = 0
            loadCurrentResolution(startAt: resume)
            startAutoMatch(resetExisting: true)
            store.showToast("正在播放：\(nextEpisode.title)")
        } catch {
            if !newTempIDs.isEmpty {
                cleanTempFiles(newTempIDs)
            }
            guard !isTornDown else { return }
            store.showToast("切换剧集失败：\(error.localizedDescription)", isError: true)
        }
    }

    private enum DroppedFileResult: Sendable {
        case subtitle(fileName: String, ext: String, cues: [SubtitleCue])
        case danmaku(fileName: String, comments: [DanmakuComment])
        case readFailed(fileName: String, isSubtitle: Bool)
        case unsupported(ext: String)
    }

    nonisolated private static func loadDroppedFile(at url: URL) async -> DroppedFileResult {
        let ext = url.pathExtension.lowercased()
        let fileName = url.lastPathComponent
        return await Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }

            if ["srt", "ass", "ssa", "vtt"].contains(ext) {
                guard let data = try? Data(contentsOf: url) else {
                    return .readFailed(fileName: fileName, isSubtitle: true)
                }
                return .subtitle(fileName: fileName, ext: ext, cues: SubtitleParser.parse(data: data, fileExtension: ext))
            } else if ext == "xml" || ext == "json" {
                guard let data = try? Data(contentsOf: url) else {
                    return .readFailed(fileName: fileName, isSubtitle: false)
                }
                let parsed = ext == "json"
                    ? DanmakuService.parseCommentsResponse(data: data)
                    : DanmakuXMLParser.parse(data: data)
                return .danmaku(fileName: fileName, comments: parsed)
            } else {
                return .unsupported(ext: ext)
            }
        }.value
    }

    /// True only while the player still shows the item/episode a manual
    /// operation was started for and has not been torn down. Manual
    /// danmaku/subtitle/drop loads capture (autoMatchGeneration, itemID,
    /// episodeID) up front and must re-check this before assigning
    /// results or toasting, so a slow load can't land on the wrong
    /// episode after a switch or fire after the player closed.
    private func manualContextIsCurrent(autoGeneration: Int, itemID: String, episodeID: String?) -> Bool {
        !isTornDown
            && autoGeneration == autoMatchGeneration
            && session.item.id == itemID
            && session.episode?.id == episodeID
    }

    private func handleDroppedFiles(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        // Capture the context the drop was made in; if the episode
        // switches (autoMatchGeneration bumps) or the player closes
        // before the file is parsed, the result is discarded instead of
        // landing on the wrong episode or toasting after close.
        let autoGeneration = autoMatchGeneration
        let itemID = session.item.id
        let episodeID = session.episode?.id
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL?
            if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else if let u = item as? URL {
                url = u
            } else {
                url = nil
            }
            guard let url else { return }
            Task { @MainActor in
                guard manualContextIsCurrent(autoGeneration: autoGeneration, itemID: itemID, episodeID: episodeID) else { return }
                // The drop is the user's latest manual action for its
                // channel, so it supersedes any in-flight manual
                // search/load of that channel.
                let ext = url.pathExtension.lowercased()
                let isSubtitleFile = ["srt", "ass", "ssa", "vtt"].contains(ext)
                let isDanmakuFile = ext == "xml" || ext == "json"
                if isSubtitleFile {
                    manualSubtitleGeneration += 1
                    isSearchingSubtitles = false
                }
                if isDanmakuFile {
                    manualDanmakuGeneration += 1
                    isSearchingDanmaku = false
                }
                let danmakuGeneration = manualDanmakuGeneration
                let subtitleGeneration = manualSubtitleGeneration
                let result = await Self.loadDroppedFile(at: url)
                guard manualContextIsCurrent(autoGeneration: autoGeneration, itemID: itemID, episodeID: episodeID) else { return }
                switch result {
                case let .subtitle(fileName, ext, cues):
                    guard subtitleGeneration == manualSubtitleGeneration else { return }
                    guard !cues.isEmpty else {
                        store.showToast("未能从「\(fileName)」解析到有效字幕", isError: true)
                        return
                    }
                    activeSubtitle = SubtitleTrack(
                        id: "drop-\(UUID().uuidString)",
                        title: fileName,
                        language: "本地",
                        format: ext,
                        cues: cues,
                        sourceName: "拖入文件"
                    )
                    subtitleEnabled = true
                    subtitleStatusText = "已加载字幕：\(fileName)（\(cues.count) 行）"
                    store.showToast("已加载字幕：\(fileName)（\(cues.count) 行）")
                case let .danmaku(fileName, parsed):
                    guard danmakuGeneration == manualDanmakuGeneration else { return }
                    guard !parsed.isEmpty else {
                        store.showToast("未能从「\(fileName)」解析到有效弹幕", isError: true)
                        return
                    }
                    danmakuComments = parsed
                    danmakuEnabled = true
                    danmakuStatusText = "已拖入加载 \(parsed.count) 条弹幕"
                    store.showToast("已加载弹幕：\(parsed.count) 条")
                case let .readFailed(fileName, isSubtitle):
                    store.showToast("无法读取\(isSubtitle ? "字幕" : "弹幕")文件：\(fileName)", isError: true)
                case let .unsupported(ext):
                    store.showToast("不支持拖入 .\(ext.isEmpty ? "未知" : ext) 文件（仅支持 srt / ass / vtt 字幕与 xml / json 弹幕）", isError: true)
                }
            }
        }
        return true
    }

    private func adjustVolume(by delta: Float, showHUDWhenClamped: Bool = true) {
        let newVolume = min(max(volume + delta, 0), 1)
        let newMuted = newVolume == 0
        if !showHUDWhenClamped && abs(newVolume - volume) < 0.0001 && newMuted == isMuted {
            return
        }
        volume = newVolume
        isMuted = newMuted
        player.volume = volume
        player.isMuted = isMuted
        showHUD(
            icon: isMuted ? "speaker.slash.fill" : (volume < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.2.fill"),
            text: "\(Int((volume * 100).rounded()))%"
        )
        revealControls()
    }

    private func stepSpeed(_ direction: Int) {
        guard let idx = speeds.firstIndex(where: { abs($0 - playbackRate) < 0.01 }) else { return }
        let next = min(max(idx + direction, 0), speeds.count - 1)
        playbackRate = speeds[next]
        if isPlaying { player.rate = playbackRate }
        updateNowPlaying()
        store.showToast(String(format: "倍速 %.2g×", playbackRate))
    }

    private func toggleFullScreen() {
        (playerWindow ?? NSApp.keyWindow)?.toggleFullScreen(nil)
    }

    private func openInExternalPlayer() {
        guard let urlStr = session.currentResolution?.url else {
            store.showToast("当前没有可用播放地址", isError: true)
            return
        }
        let outcome = ExternalPlayerLauncher.openWithOutcome(
            urlString: urlStr,
            preferredAppPath: store.settings.externalPlayerAppPath,
            headers: session.currentResolution?.headers ?? [:]
        )
        switch outcome {
        case let .success(result):
            wantsToPlay = false
            player.pause()
            isPlaying = false
            isBuffering = false
            updateNowPlaying()
            if result.droppedHeaders {
                store.showToast("已交给「\(result.appName)」打开，但该播放器不支持转发登录信息，可能无法播放", isError: true)
            } else {
                store.showToast("已交给「\(result.appName)」打开")
            }
        case .failure(.cancelled):
            break
        case let .failure(err):
            store.showToast(err.localizedDescription, isError: true)
        }
    }

    private func revealControls() {
        setCursorHidden(false)
        setTrafficLightsHidden(false)
        withAnimation(.easeOut(duration: 0.16)) {
            controlsVisible = true
        }
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(3.2))
            guard !Task.isCancelled, isPlaying, !isSeeking, !isDanmakuPanelOpen, !isSubtitlePanelOpen, !showShortcutHelp else { return }
            withAnimation(.easeIn(duration: 0.25)) {
                controlsVisible = false
            }
            setCursorHidden(true)
            updateTrafficLightsForFullScreen()
        }
    }

    private func saveProgress(syncStore: Bool = true) {
        guard currentTime > 2 else {
            if syncStore {
                syncSessionToStore()
            }
            return
        }
        store.recordProgress(
            item: session.item,
            sourceLineID: session.sourceLine?.id,
            episode: session.episode,
            positionSeconds: currentTime,
            durationSeconds: duration
        )
        // resumePosition applies the finished/near-start rules, so a
        // reopened window restarts finished items instead of landing on
        // the final seconds.
        if syncStore {
            syncSessionToStore(
                resumeSeconds: store.resumePosition(for: session.item.id, episodeID: session.episode?.id)
            )
        }
    }

    /// Mirror the player's local session back into the store (same id, so
    /// the view identity in ContentView is unchanged and nothing rebuilds).
    /// Without this, episode switches and progress only lived in @State and
    /// a window close/reopen fell back to the originally opened episode.
    private func syncSessionToStore(resumeSeconds: Double? = nil) {
        guard store.activePlayback?.id == session.id else { return }
        var updated = session
        if let resumeSeconds {
            updated.resumeSeconds = resumeSeconds
        }
        store.activePlayback = updated
    }

    private func closePlayer() {
        saveProgress(syncStore: true)
        teardown()
        cleanTempFiles(session.savedFileIDsToClean)
        onClose()
    }

    private func teardown() {
        // Invalidate first: queued time-observer / item callbacks check
        // isTornDown and the generations, so nothing can write Now Playing
        // info back after clear() below.
        isTornDown = true
        loadGeneration += 1
        seekGeneration += 1
        isCommittingSeek = false
        isSeeking = false
        hudGeneration += 1
        autoMatchGeneration += 1
        autoMatchDanmakuTask?.cancel()
        autoMatchDanmakuTask = nil
        autoMatchSubtitleTask?.cancel()
        autoMatchSubtitleTask = nil
        if let observer = timeObserver {
            player.removeTimeObserver(observer)
            timeObserver = nil
        }
        setCursorHidden(false)
        singleTapTask?.cancel()
        pipController.stopIfActive()
        nowPlaying.clear()
        if let scrollMonitor {
            NSEvent.removeMonitor(scrollMonitor)
            self.scrollMonitor = nil
        }
        for observer in fullScreenObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        fullScreenObservers = []
        setTrafficLightsHidden(false)
        hideTask?.cancel()
        statusObservation?.invalidate()
        statusObservation = nil
        timeControlObs?.invalidate()
        timeControlObs = nil
        bufferEmptyObs?.invalidate()
        bufferEmptyObs = nil
        bufferKeepUpObs?.invalidate()
        bufferKeepUpObs = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    // MARK: - Gestures, PiP, Now Playing, scroll volume

    /// Single tap toggles controls (delayed so double tap can cancel it);
    /// double tap pauses/resumes immediately.
    private func handleVideoTap() {
        let now = Date()
        if now.timeIntervalSince(lastTapAt) < 0.32 {
            singleTapTask?.cancel()
            lastTapAt = .distantPast
            togglePlayPause()
            return
        }
        lastTapAt = now
        singleTapTask?.cancel()
        singleTapTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            if controlsVisible, isPlaying, !showShortcutHelp {
                hideTask?.cancel()
                withAnimation(.easeIn(duration: 0.25)) {
                    controlsVisible = false
                }
                setCursorHidden(true)
                updateTrafficLightsForFullScreen()
            } else {
                revealControls()
            }
        }
    }

    private func togglePictureInPicture() {
        switch pipController.toggle(playerLayer: playerLayer) {
        case .started, .stopped:
            revealControls()
        case .unsupported:
            store.showToast("这台 Mac 不支持画中画", isError: true)
        case .notReady:
            store.showToast("等画面加载出来再开画中画", isError: true)
        }
    }

    private func setUpNowPlaying() {
        nowPlaying.onPlay = { if !isPlaying { togglePlayPause() } }
        nowPlaying.onPause = { if isPlaying { togglePlayPause() } }
        nowPlaying.onToggle = { togglePlayPause() }
        nowPlaying.onSeekBy = { seek(by: $0) }
        nowPlaying.onSeekTo = { seek(to: $0) }
        nowPlaying.onNext = {
            if let idx = currentEpisodeIndex, idx + 1 < episodeList.count, !isSwitchingEpisode {
                Task { await switchToEpisode(episodeList[idx + 1]) }
            }
        }
        nowPlaying.onPrevious = {
            if let idx = currentEpisodeIndex, idx > 0, !isSwitchingEpisode {
                Task { await switchToEpisode(episodeList[idx - 1]) }
            }
        }
        nowPlaying.setUp()
        updateNowPlaying()
    }

    private func updateNowPlaying() {
        guard !isTornDown else { return }
        nowPlaying.update(
            title: session.item.title,
            episodeTitle: session.episode?.title,
            duration: duration,
            elapsed: currentTime,
            rate: Double(playbackRate),
            isPlaying: isPlaying,
            artworkURLString: session.item.posterURL ?? session.item.backdropURL
        )
    }

    /// Scroll wheel / trackpad two-finger scroll adjusts volume with HUD.
    /// Ignored while a panel, sheet, modal, or the shortcut sheet is open so lists can scroll.
    private func installScrollMonitor() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            guard let targetWindow = playerWindow ?? NSApp.mainWindow,
                  event.window === targetWindow,
                  targetWindow.attachedSheet == nil,
                  NSApp.modalWindow == nil,
                  !isDanmakuPanelOpen, !isSubtitlePanelOpen, !showShortcutHelp else {
                return event
            }
            let delta = event.scrollingDeltaY
            guard delta != 0 else { return event }
            let step: Float = event.hasPreciseScrollingDeltas
                ? Float(delta) * 0.0025
                : Float(delta) * 0.04
            adjustVolume(by: step, showHUDWhenClamped: false)
            return nil
        }
    }

    private func installFullScreenObservers() {
        guard fullScreenObservers.isEmpty else { return }
        let center = NotificationCenter.default
        fullScreenObservers = [
            center.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: nil, queue: .main) { notification in
                // queue: .main guarantees main-thread delivery; only the
                // window reference crosses into the isolated closure.
                nonisolated(unsafe) let notifWindow = notification.object as? NSWindow
                MainActor.assumeIsolated {
                    if let playerWindow, let notifWindow, notifWindow !== playerWindow { return }
                    updateTrafficLightsForFullScreen(in: notifWindow)
                }
            },
            center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: nil, queue: .main) { notification in
                nonisolated(unsafe) let notifWindow = notification.object as? NSWindow
                MainActor.assumeIsolated {
                    if let playerWindow, let notifWindow, notifWindow !== playerWindow { return }
                    setTrafficLightsHidden(false, in: notifWindow)
                }
            },
        ]
    }

    /// In full screen the traffic lights follow the controls: hidden while
    /// immersed, back when controls show. Always restored on exit/teardown.
    private func updateTrafficLightsForFullScreen(in targetWindow: NSWindow? = nil) {
        guard let window = targetWindow ?? playerWindow ?? NSApp.keyWindow ?? NSApp.mainWindow else { return }
        let isFullScreen = window.styleMask.contains(.fullScreen)
        setTrafficLightsHidden(isFullScreen && !controlsVisible, in: window)
    }

    private func setTrafficLightsHidden(_ hidden: Bool, in targetWindow: NSWindow? = nil) {
        guard let window = targetWindow ?? playerWindow ?? NSApp.keyWindow ?? NSApp.mainWindow else { return }
        for type: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(type)?.isHidden = hidden
        }
    }

    // MARK: - Shortcut cheat sheet

    private var shortcutHelpCard: some View {
        let rows: [(String, String)] = [
            ("空格 / 双击画面", "播放 / 暂停"),
            ("单击画面", "显示 / 隐藏控件"),
            ("← → 或 J / L", "快退 / 快进 10 秒"),
            ("↑ ↓ 或滚轮", "音量增减"),
            ("M", "静音"),
            ("F", "全屏"),
            ("P", "画中画"),
            ("D", "开关弹幕"),
            ("S", "开关字幕"),
            ("[ ]", "减速 / 加速"),
            ("?", "快捷键一览"),
            ("Esc", "关闭播放器"),
        ]
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("播放快捷键")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                Spacer()
                Button {
                    showShortcutHelp = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(.white.opacity(0.65))
                }
                .buttonStyle(.plain)
                .help("关闭 (Esc)")
                .accessibilityLabel("关闭快捷键一览")
            }
            LazyVGrid(
                columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                alignment: .leading,
                spacing: 10
            ) {
                ForEach(rows, id: \.0) { row in
                    HStack(spacing: 10) {
                        Text(row.0)
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(LightsOutTheme.accentBright)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .frame(minWidth: 92, alignment: .leading)
                        Text(row.1)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.white.opacity(0.88))
                    }
                }
            }
            Text("画中画里不显示弹幕和字幕，这是系统限制。")
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.55))
        }
        .padding(24)
        .frame(width: 560)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .environment(\.colorScheme, .dark)
    }

    // MARK: - Danmaku Actions

    private func searchDanmaku() async {
        let kw = danmakuQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else { return }
        let creds = store.activeDanmakuCredentials()
        guard !creds.isEmpty else {
            danmakuStatusText = "尚未添加在线弹幕接口，可直接把本地 .xml / .json 弹幕拖进播放画面，或去「我的 → 弹幕」添加。"
            return
        }
        manualDanmakuGeneration += 1
        let generation = manualDanmakuGeneration
        let autoGeneration = autoMatchGeneration
        let itemID = session.item.id
        let episodeID = session.episode?.id
        isSearchingDanmaku = true
        danmakuStatusText = nil
        danmakuSearchResults = []
        activeDanmakuSource = nil
        defer {
            if generation == manualDanmakuGeneration { isSearchingDanmaku = false }
        }

        var statuses: [String] = []
        var foundAny = false
        for cred in creds {
            let label = Self.danmakuSourceLabel(name: cred.name, url: cred.serverURL, allCreds: creds)
            do {
                let results = try await danmakuService.searchAnime(
                    keyword: kw,
                    serverURL: cred.serverURL,
                    appID: cred.appID,
                    appSecret: cred.appSecret
                )
                guard generation == manualDanmakuGeneration,
                      manualContextIsCurrent(autoGeneration: autoGeneration, itemID: itemID, episodeID: episodeID)
                else { return }
                if !results.isEmpty {
                    danmakuSearchResults = results
                    activeDanmakuSource = cred
                    foundAny = true
                    if !statuses.isEmpty {
                        statuses.append("已从「\(label)」找到 \(results.count) 个结果")
                        danmakuStatusText = statuses.joined(separator: "\n")
                    }
                    return
                } else {
                    statuses.append("\(label)：未找到匹配结果")
                }
            } catch {
                guard generation == manualDanmakuGeneration,
                      manualContextIsCurrent(autoGeneration: autoGeneration, itemID: itemID, episodeID: episodeID)
                else { return }
                statuses.append("\(label)：\(error.localizedDescription)")
            }
        }

        if !foundAny {
            if statuses.isEmpty {
                danmakuStatusText = "所有弹幕接口均未找到匹配结果，可尝试简化片名或改用本地 XML 导入。"
            } else {
                danmakuStatusText = statuses.joined(separator: "\n")
            }
        }
    }

    private static func danmakuSourceLabel(
        name: String,
        url: String,
        allCreds: [(name: String, serverURL: String, appID: String, appSecret: String)]
    ) -> String {
        let duplicates = allCreds.filter { $0.name == name }.count > 1
        guard duplicates, let host = URL(string: url)?.host, !host.isEmpty else {
            return name
        }
        return "\(name) (\(host))"
    }

    private static func compactDanmakuEpisodeTitle(_ raw: String) -> String {
        // Turn "【qq】第1集 切尔诺贝利" into "第1集 切尔诺贝利" (or "【qq】第1集" when short)
        let stripped = raw.replacing(#/^【[^】]+】\s*/#, with: "")
        return stripped.isEmpty ? raw : stripped
    }

    // MARK: - Background Auto-Match (Danmaku & Subtitle)

    private var isSeriesContext: Bool {
        session.item.kind == .series || session.item.kind == .anime || episodeList.count > 1
    }

    private var currentEpisodeNumberForMatch: Int? {
        guard let ep = session.episode else { return nil }
        if let parsed = DanmakuService.episodeNumber(in: ep.title) {
            return parsed
        }
        return isSeriesContext && ep.index > 0 ? ep.index : nil
    }

    private func startAutoMatch(resetExisting: Bool) {
        autoMatchGeneration += 1
        let generation = autoMatchGeneration
        autoMatchDanmakuTask?.cancel()
        autoMatchSubtitleTask?.cancel()

        if resetExisting {
            danmakuComments = []
            danmakuSearchResults = []
            danmakuStatusText = nil
            activeDanmakuSource = nil
            activeSubtitle = nil
            subtitleResults = []
            subtitleStatusText = nil
        }

        let targetItem = session.item
        let targetEpisode = session.episode
        let episodeNumber = currentEpisodeNumberForMatch
        let cleanQuery = TitleParser.extractLeadingTitle(targetItem.title).isEmpty
            ? targetItem.title
            : TitleParser.extractLeadingTitle(targetItem.title)
        let preferSeries = isSeriesContext

        if store.settings.danmaku.autoMatchOnPlay && danmakuComments.isEmpty {
            let creds = store.activeDanmakuCredentials()
            if !creds.isEmpty {
                autoMatchDanmakuTask = Task { @MainActor in
                    await runAutoMatchDanmaku(
                        generation: generation,
                        query: cleanQuery,
                        year: targetItem.year,
                        episodeNumber: episodeNumber,
                        preferSeries: preferSeries,
                        creds: creds
                    )
                }
            }
        }

        if store.settings.subtitle.autoMatchOnPlay && activeSubtitle == nil {
            let subCred = store.activeSubtitleCredentials()
            if !subCred.openSubtitlesKey.isEmpty || !subCred.assrtKey.isEmpty {
                let candidates = TitleParser.posterSearchCandidates(
                    title: targetItem.title,
                    subtitle: targetItem.subtitle,
                    episodeTitle: targetEpisode?.title,
                    year: targetItem.year
                ).map(\.query)
                let queries = candidates.isEmpty ? [cleanQuery] : Array(candidates.prefix(3))
                autoMatchSubtitleTask = Task { @MainActor in
                    await runAutoMatchSubtitle(
                        generation: generation,
                        queries: queries,
                        episodeNumber: episodeNumber,
                        subCred: subCred
                    )
                }
            }
        }
    }

    private func runAutoMatchDanmaku(
        generation: Int,
        query: String,
        year: Int?,
        episodeNumber: Int?,
        preferSeries: Bool,
        creds: [(name: String, serverURL: String, appID: String, appSecret: String)]
    ) async {
        for cred in creds {
            guard !Task.isCancelled, !isTornDown, generation == autoMatchGeneration else { return }
            do {
                let animes = try await danmakuService.searchAnime(
                    keyword: query,
                    serverURL: cred.serverURL,
                    appID: cred.appID,
                    appSecret: cred.appSecret
                )
                guard let anime = DanmakuService.pickBestAnime(
                    from: animes,
                    targetTitle: query,
                    year: year,
                    preferSeries: preferSeries
                ) else { continue }

                var episodes = anime.episodes
                if episodes.isEmpty {
                    episodes = (try? await danmakuService.fetchEpisodes(
                        animeID: anime.id,
                        serverURL: cred.serverURL,
                        appID: cred.appID,
                        appSecret: cred.appSecret
                    )) ?? []
                }
                guard let ep = DanmakuService.pickBestEpisode(from: episodes, episodeNumber: episodeNumber) else {
                    continue
                }
                guard !Task.isCancelled, !isTornDown, generation == autoMatchGeneration else { return }
                let loaded = try await danmakuService.fetchComments(
                    episodeID: ep.id,
                    serverURL: cred.serverURL,
                    appID: cred.appID,
                    appSecret: cred.appSecret
                )
                guard !loaded.isEmpty, !Task.isCancelled, !isTornDown, generation == autoMatchGeneration else {
                    continue
                }
                // Respect user loading danmaku manually while auto-match was running.
                guard danmakuComments.isEmpty else { return }
                activeDanmakuSource = cred
                danmakuSearchResults = animes
                danmakuComments = loaded
                danmakuStatusText = "已自动匹配「\(anime.title)」\(Self.compactDanmakuEpisodeTitle(ep.title))（\(loaded.count) 条）"
                if danmakuEnabled {
                    store.showToast("已自动加载弹幕 \(loaded.count) 条")
                }
                return
            } catch {
                AppLog.failure(.danmaku, "自动匹配弹幕(\(cred.name))", error)
                continue
            }
        }
    }

    private func runAutoMatchSubtitle(
        generation: Int,
        queries: [String],
        episodeNumber: Int?,
        subCred: (config: SubtitleConfig, openSubtitlesKey: String, assrtKey: String)
    ) async {
        let preferBilingual = store.settings.subtitle.preferBilingual
        var collected: [SubtitleSearchResult] = []
        var seen = Set<String>()

        for q in queries {
            guard !Task.isCancelled, !isTornDown, generation == autoMatchGeneration else { return }
            let outcome = await subtitleService.search(
                query: q,
                config: subCred.config,
                openSubtitlesAPIKey: subCred.openSubtitlesKey,
                assrtAPIKey: subCred.assrtKey
            )
            for item in outcome.results where seen.insert(item.id).inserted {
                collected.append(item)
            }
            // Stop searching fallback queries early if we already found a bilingual hit.
            if let best = SubtitleService.pickBestSubtitle(
                from: collected,
                episodeNumber: episodeNumber,
                preferBilingual: preferBilingual
            ), best.label == "中英双语字幕" {
                break
            }
        }

        guard !collected.isEmpty, !Task.isCancelled, !isTornDown, generation == autoMatchGeneration else { return }
        guard activeSubtitle == nil else { return }

        let ranked = SubtitleService.rankedSubtitles(
            from: collected,
            episodeNumber: episodeNumber,
            preferBilingual: preferBilingual
        )
        for picked in ranked.prefix(4) {
            guard !Task.isCancelled, !isTornDown, generation == autoMatchGeneration else { return }
            guard activeSubtitle == nil else { return }
            do {
                let track = try await subtitleService.downloadTrack(
                    result: picked.result,
                    config: subCred.config,
                    openSubtitlesAPIKey: subCred.openSubtitlesKey,
                    assrtAPIKey: subCred.assrtKey,
                    episodeNumber: episodeNumber,
                    preferBilingual: preferBilingual
                )
                guard !track.cues.isEmpty, !Task.isCancelled, !isTornDown, generation == autoMatchGeneration else {
                    continue
                }
                guard activeSubtitle == nil else { return }
                subtitleResults = collected
                activeSubtitle = track
                subtitleStatusText = "已自动加载\(picked.label)：\(track.title)"
                if subtitleEnabled {
                    store.showToast("已自动加载\(picked.label)")
                }
                return
            } catch {
                AppLog.failure(.subtitle, "自动匹配字幕下载(\(picked.result.title))", error)
                continue
            }
        }
    }

    private func expandAnimeEpisodes(_ anime: DanmakuSearchAnime) async {
        guard let cred = activeDanmakuSource ?? store.activeDanmakuCredentials().first else { return }
        let generation = manualDanmakuGeneration
        let autoGeneration = autoMatchGeneration
        let itemID = session.item.id
        let episodeID = session.episode?.id
        do {
            let eps = try await danmakuService.fetchEpisodes(
                animeID: anime.id,
                serverURL: cred.serverURL,
                appID: cred.appID,
                appSecret: cred.appSecret
            )
            guard generation == manualDanmakuGeneration,
                  manualContextIsCurrent(autoGeneration: autoGeneration, itemID: itemID, episodeID: episodeID)
            else { return }
            if let idx = danmakuSearchResults.firstIndex(where: { $0.id == anime.id }) {
                danmakuSearchResults[idx].episodes = eps
            }
        } catch {
            guard generation == manualDanmakuGeneration,
                  manualContextIsCurrent(autoGeneration: autoGeneration, itemID: itemID, episodeID: episodeID)
            else { return }
            danmakuStatusText = "获取分集失败：\(error.localizedDescription)"
        }
    }

    private func loadDanmaku(episodeID: Int, title: String) async {
        guard let cred = activeDanmakuSource ?? store.activeDanmakuCredentials().first else { return }
        manualDanmakuGeneration += 1
        let generation = manualDanmakuGeneration
        let autoGeneration = autoMatchGeneration
        let itemID = session.item.id
        let currentEpisodeID = session.episode?.id
        do {
            let loaded = try await danmakuService.fetchComments(
                episodeID: episodeID,
                serverURL: cred.serverURL,
                appID: cred.appID,
                appSecret: cred.appSecret
            )
            guard generation == manualDanmakuGeneration,
                  manualContextIsCurrent(autoGeneration: autoGeneration, itemID: itemID, episodeID: currentEpisodeID)
            else { return }
            danmakuComments = loaded
            danmakuEnabled = true
            danmakuStatusText = "已加载「\(title)」共 \(loaded.count) 条弹幕"
            store.showToast("已加载 \(loaded.count) 条弹幕")
        } catch {
            guard generation == manualDanmakuGeneration,
                  manualContextIsCurrent(autoGeneration: autoGeneration, itemID: itemID, episodeID: currentEpisodeID)
            else { return }
            danmakuStatusText = "加载弹幕失败：\(error.localizedDescription)"
        }
    }

    private func importLocalDanmaku() {
        manualDanmakuGeneration += 1
        isSearchingDanmaku = false
        // runModal keeps the main runloop turning: auto-next-episode or
        // media keys can switch episodes while the panel is up, so the
        // import must re-check its context before landing.
        let autoGeneration = autoMatchGeneration
        let itemID = session.item.id
        let episodeID = session.episode?.id
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.xml, .json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
              let data = try? Data(contentsOf: url) else { return }
        guard manualContextIsCurrent(autoGeneration: autoGeneration, itemID: itemID, episodeID: episodeID) else { return }
        let parsed: [DanmakuComment]
        if url.pathExtension.lowercased() == "json" {
            parsed = DanmakuService.parseCommentsResponse(data: data)
        } else {
            parsed = DanmakuXMLParser.parse(data: data)
        }
        guard !parsed.isEmpty else {
            danmakuStatusText = "未能从该文件解析到有效弹幕"
            return
        }
        danmakuComments = parsed
        danmakuEnabled = true
        danmakuStatusText = "已从本地导入 \(parsed.count) 条弹幕"
    }

    // MARK: - Subtitle Actions

    private func searchSubtitles() async {
        let kw = subtitleQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else { return }
        let subCred = store.activeSubtitleCredentials()
        if subCred.openSubtitlesKey.isEmpty && subCred.assrtKey.isEmpty {
            subtitleStatusText = "尚未添加在线字幕接口，可直接把本地字幕拖进播放画面，或去「我的 → 字幕」添加。"
            return
        }
        manualSubtitleGeneration += 1
        let generation = manualSubtitleGeneration
        let autoGeneration = autoMatchGeneration
        let itemID = session.item.id
        let episodeID = session.episode?.id
        isSearchingSubtitles = true
        subtitleStatusText = nil
        defer {
            if generation == manualSubtitleGeneration { isSearchingSubtitles = false }
        }
        let outcome = await subtitleService.search(
            query: kw,
            config: subCred.config,
            openSubtitlesAPIKey: subCred.openSubtitlesKey,
            assrtAPIKey: subCred.assrtKey
        )
        guard generation == manualSubtitleGeneration,
              manualContextIsCurrent(autoGeneration: autoGeneration, itemID: itemID, episodeID: episodeID)
        else { return }
        subtitleResults = outcome.results
        if !outcome.errors.isEmpty {
            subtitleStatusText = outcome.errors.joined(separator: "；")
        } else if subtitleResults.isEmpty {
            subtitleStatusText = "没有找到匹配字幕"
        }
    }

    private func loadRemoteSubtitle(_ result: SubtitleSearchResult) async {
        let subCred = store.activeSubtitleCredentials()
        manualSubtitleGeneration += 1
        let generation = manualSubtitleGeneration
        let autoGeneration = autoMatchGeneration
        let itemID = session.item.id
        let episodeID = session.episode?.id
        do {
            let track = try await subtitleService.downloadTrack(
                result: result,
                config: subCred.config,
                openSubtitlesAPIKey: subCred.openSubtitlesKey,
                assrtAPIKey: subCred.assrtKey,
                episodeNumber: currentEpisodeNumberForMatch,
                preferBilingual: store.settings.subtitle.preferBilingual
            )
            guard generation == manualSubtitleGeneration,
                  manualContextIsCurrent(autoGeneration: autoGeneration, itemID: itemID, episodeID: episodeID)
            else { return }
            activeSubtitle = track
            subtitleEnabled = true
            subtitleStatusText = "已加载字幕：\(track.title)（\(track.cues.count) 行）"
        } catch {
            guard generation == manualSubtitleGeneration,
                  manualContextIsCurrent(autoGeneration: autoGeneration, itemID: itemID, episodeID: episodeID)
            else { return }
            subtitleStatusText = "加载字幕失败：\(error.localizedDescription)"
        }
    }

    private func importLocalSubtitle() {
        manualSubtitleGeneration += 1
        isSearchingSubtitles = false
        let autoGeneration = autoMatchGeneration
        let itemID = session.item.id
        let episodeID = session.episode?.id
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [
            UTType(filenameExtension: "srt"),
            UTType(filenameExtension: "ass"),
            UTType(filenameExtension: "ssa"),
            UTType(filenameExtension: "vtt")
        ].compactMap { $0 }
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
              let data = try? Data(contentsOf: url) else { return }
        guard manualContextIsCurrent(autoGeneration: autoGeneration, itemID: itemID, episodeID: episodeID) else { return }
        let cues = SubtitleParser.parse(data: data, fileExtension: url.pathExtension)
        guard !cues.isEmpty else {
            subtitleStatusText = "未能从该文件解析到有效字幕"
            return
        }
        activeSubtitle = SubtitleTrack(
            id: "local-\(UUID().uuidString)",
            title: url.lastPathComponent,
            language: "本地",
            format: url.pathExtension,
            cues: cues,
            sourceName: "本地文件"
        )
        subtitleEnabled = true
        subtitleStatusText = "已加载本地字幕（\(cues.count) 行）"
    }
}

/// AVPlayerLayer-backed surface (instead of AVPlayerView) so the layer can
/// be handed to AVPictureInPictureController.
private struct VideoSurfaceView: NSViewRepresentable {
    let player: AVPlayer
    var onSurfaceReady: (AVPlayerLayer, NSWindow?) -> Void = { _, _ in }

    func makeNSView(context: Context) -> PlayerLayerHostView {
        let view = PlayerLayerHostView()
        view.playerLayer.player = player
        view.onWindowChange = { [weak view] window in
            guard let view else { return }
            onSurfaceReady(view.playerLayer, window)
        }
        DispatchQueue.main.async { onSurfaceReady(view.playerLayer, view.window) }
        return view
    }

    func updateNSView(_ nsView: PlayerLayerHostView, context: Context) {
        if nsView.playerLayer.player !== player {
            nsView.playerLayer.player = player
        }
        nsView.onWindowChange = { [weak nsView] window in
            guard let nsView else { return }
            onSurfaceReady(nsView.playerLayer, window)
        }
    }
}

private final class PlayerLayerHostView: NSView {
    let playerLayer = AVPlayerLayer()
    var onWindowChange: ((NSWindow?) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(playerLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChange?(window)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }
}

/// Pure SwiftUI capsule slider for the player seek bar and volume control.
/// Replaces native macOS 26 Liquid Glass `Slider` inside the translucent
/// player overlay to eliminate blue focus/thumb ghosting artifacts.
private struct PlayerCapsuleSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let fillColor: Color
    var trackHeight: CGFloat = 4
    var thumbSize: CGFloat = 12
    var onEditingChanged: (Bool) -> Void = { _ in }
    var accessibilityLabelText: String? = nil
    var accessibilityValueText: String? = nil
    var accessibilityStep: Double? = nil

    @State private var isDragging = false
    @State private var isHovered = false

    private var fraction: CGFloat {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return CGFloat(min(max((value - range.lowerBound) / span, 0), 1))
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let activeThumb = isDragging ? thumbSize + 2 : (isHovered ? thumbSize + 1 : thumbSize)
            let fillWidth = max(0, min(width, width * fraction))
            let thumbX = max(activeThumb / 2, min(width - activeThumb / 2, fillWidth))

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.24))
                    .frame(height: isHovered || isDragging ? trackHeight + 1.5 : trackHeight)

                Capsule()
                    .fill(fillColor)
                    .frame(width: fillWidth, height: isHovered || isDragging ? trackHeight + 1.5 : trackHeight)

                Circle()
                    .fill(Color.white)
                    .frame(width: activeThumb, height: activeThumb)
                    .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                    .position(x: thumbX, y: geo.size.height / 2)
            }
            .contentShape(Rectangle())
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.14)) {
                    isHovered = hovering
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        if !isDragging {
                            isDragging = true
                            onEditingChanged(true)
                        }
                        let ratio = Double(min(max(drag.location.x / width, 0), 1))
                        value = range.lowerBound + ratio * (range.upperBound - range.lowerBound)
                    }
                    .onEnded { drag in
                        let ratio = Double(min(max(drag.location.x / width, 0), 1))
                        value = range.lowerBound + ratio * (range.upperBound - range.lowerBound)
                        isDragging = false
                        onEditingChanged(false)
                    }
            )
            .onDisappear {
                if isDragging {
                    isDragging = false
                    onEditingChanged(false)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabelText ?? "")
            .accessibilityValue(accessibilityValueText ?? "")
            .accessibilityAdjustableAction { direction in
                guard let step = accessibilityStep, step > 0 else { return }
                onEditingChanged(true)
                switch direction {
                case .increment:
                    value = min(range.upperBound, value + step)
                case .decrement:
                    value = max(range.lowerBound, value - step)
                @unknown default:
                    break
                }
                onEditingChanged(false)
            }
        }
    }
}
