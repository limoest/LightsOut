import AppKit
import AVFoundation
import AVKit
import MediaPlayer

// MARK: - Picture in Picture

/// Owns the AVPictureInPictureController for the player's AVPlayerLayer.
/// Danmaku/subtitle overlays live in SwiftUI above the layer, so they do not
/// appear inside the PiP window; that is expected platform behaviour.
@MainActor
final class PlayerPiPController: NSObject, AVPictureInPictureControllerDelegate {
    private var controller: AVPictureInPictureController?
    private weak var preparedLayer: AVPlayerLayer?
    private(set) var isActive = false
    var onActiveChange: ((Bool) -> Void)?
    /// Called when the user asks PiP to restore the full interface, so the
    /// owner can bring the player window back to the front.
    var onRestoreUserInterface: (() -> Void)?

    static var isSupported: Bool {
        AVPictureInPictureController.isPictureInPictureSupported()
    }

    /// Create (or recreate if SwiftUI rebuilt the host layer after window
    /// close/reopen) the PiP controller bound to `playerLayer`.
    func prepare(playerLayer: AVPlayerLayer) {
        guard Self.isSupported else { return }
        if preparedLayer === playerLayer, controller != nil { return }
        controller?.delegate = nil
        controller = nil
        preparedLayer = playerLayer
        guard let pip = AVPictureInPictureController(playerLayer: playerLayer) else { return }
        pip.delegate = self
        controller = pip
    }

    enum ToggleResult {
        case started
        case stopped
        case unsupported
        case notReady
    }

    func toggle(playerLayer: AVPlayerLayer?) -> ToggleResult {
        guard Self.isSupported else { return .unsupported }
        if let playerLayer, (controller == nil || preparedLayer !== playerLayer) {
            prepare(playerLayer: playerLayer)
        }
        guard let controller else { return .notReady }
        if controller.isPictureInPictureActive {
            controller.stopPictureInPicture()
            return .stopped
        }
        guard controller.isPictureInPicturePossible else { return .notReady }
        controller.startPictureInPicture()
        return .started
    }

    func stopIfActive() {
        if controller?.isPictureInPictureActive == true {
            controller?.stopPictureInPicture()
        }
    }

    // MARK: AVPictureInPictureControllerDelegate

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in
            isActive = true
            onActiveChange?(true)
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in
            isActive = false
            onActiveChange?(false)
        }
    }

    nonisolated func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        // AVKit's completion handler is safe to call from any queue and
        // must be called exactly once; it just isn't typed @Sendable.
        nonisolated(unsafe) let handler = completionHandler
        Task { @MainActor in
            onRestoreUserInterface?()
            handler(true)
        }
    }

    nonisolated func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        Task { @MainActor in
            isActive = false
            onActiveChange?(false)
        }
    }
}

// MARK: - Now Playing / media keys

/// Bridges MPNowPlayingInfoCenter + MPRemoteCommandCenter so keyboard media
/// keys, earphone controls and Control Centre can drive playback.
@MainActor
final class NowPlayingController: NSObject {
    var onPlay: (() -> Void)?
    var onPause: (() -> Void)?
    var onToggle: (() -> Void)?
    var onSeekBy: ((Double) -> Void)?
    var onSeekTo: ((Double) -> Void)?
    var onNext: (() -> Void)?
    var onPrevious: (() -> Void)?

    private var isSetUp = false
    /// Ownership of the shared MPRemoteCommandCenter / Now Playing info.
    /// A new player session's setUp() takes ownership; an older session
    /// clearing afterwards must not disable the new session's media keys
    /// or wipe its Now Playing info.
    private static var nextOwnershipGeneration = 0
    private static var currentOwnerGeneration: Int?
    private var ownershipGeneration: Int?
    private var isCurrentOwner: Bool {
        ownershipGeneration != nil && ownershipGeneration == Self.currentOwnerGeneration
    }
    private var registeredTargets: [(MPRemoteCommand, Any)] = []
    private var artworkURLString: String?
    private var artwork: MPMediaItemArtwork?
    private var artworkTask: Task<Void, Never>?
    private var lastInfo: [String: Any] = [:]

    private func claimOwnership() {
        Self.nextOwnershipGeneration += 1
        ownershipGeneration = Self.nextOwnershipGeneration
        Self.currentOwnerGeneration = ownershipGeneration
    }

    private func ensureCommandsEnabled() {
        for (command, _) in registeredTargets {
            command.isEnabled = true
        }
    }

    func setUp() {
        // Re-appearing with targets already registered still re-claims
        // ownership (another session may have taken it in between).
        claimOwnership()
        guard !isSetUp else {
            ensureCommandsEnabled()
            return
        }
        isSetUp = true
        // Register all MPRemoteCommand targets inside a `nonisolated` helper
        // so Swift 6 does NOT infer `@MainActor` isolation on the ObjC callback
        // closures — MediaRemote invokes them on a background queue, which
        // otherwise triggers a guaranteed SIGTRAP (`dispatch_assert_queue_fail`).
        registeredTargets = Self.registerCommandTargets(for: self)
    }

    private nonisolated static func registerCommandTargets(for controller: NowPlayingController) -> [(MPRemoteCommand, Any)] {
        let center = MPRemoteCommandCenter.shared()
        var targets: [(MPRemoteCommand, Any)] = []

        center.playCommand.isEnabled = true
        targets.append((center.playCommand, center.playCommand.addTarget { [weak controller] _ in
            Task { @MainActor in controller?.onPlay?() }
            return .success
        }))

        center.pauseCommand.isEnabled = true
        targets.append((center.pauseCommand, center.pauseCommand.addTarget { [weak controller] _ in
            Task { @MainActor in controller?.onPause?() }
            return .success
        }))

        center.togglePlayPauseCommand.isEnabled = true
        targets.append((center.togglePlayPauseCommand, center.togglePlayPauseCommand.addTarget { [weak controller] _ in
            Task { @MainActor in controller?.onToggle?() }
            return .success
        }))

        center.skipForwardCommand.isEnabled = true
        center.skipForwardCommand.preferredIntervals = [10]
        targets.append((center.skipForwardCommand, center.skipForwardCommand.addTarget { [weak controller] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 10
            Task { @MainActor in controller?.onSeekBy?(interval) }
            return .success
        }))

        center.skipBackwardCommand.isEnabled = true
        center.skipBackwardCommand.preferredIntervals = [10]
        targets.append((center.skipBackwardCommand, center.skipBackwardCommand.addTarget { [weak controller] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 10
            Task { @MainActor in controller?.onSeekBy?(-interval) }
            return .success
        }))

        center.nextTrackCommand.isEnabled = true
        targets.append((center.nextTrackCommand, center.nextTrackCommand.addTarget { [weak controller] _ in
            Task { @MainActor in controller?.onNext?() }
            return .success
        }))

        center.previousTrackCommand.isEnabled = true
        targets.append((center.previousTrackCommand, center.previousTrackCommand.addTarget { [weak controller] _ in
            Task { @MainActor in controller?.onPrevious?() }
            return .success
        }))

        center.changePlaybackPositionCommand.isEnabled = true
        targets.append((center.changePlaybackPositionCommand, center.changePlaybackPositionCommand.addTarget { [weak controller] event in
            guard let positionEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let target = positionEvent.positionTime
            Task { @MainActor in controller?.onSeekTo?(target) }
            return .success
        }))

        return targets
    }

    func update(
        title: String,
        episodeTitle: String?,
        duration: Double,
        elapsed: Double,
        rate: Double,
        isPlaying: Bool,
        artworkURLString: String?
    ) {
        // A superseded session must not overwrite the current owner's
        // Now Playing info; if the previous owner cleared and nobody owns
        // the commands now, this (still set-up) session takes ownership
        // back. Either way the owner's commands stay enabled.
        if isCurrentOwner {
            ensureCommandsEnabled()
        } else if Self.currentOwnerGeneration == nil, isSetUp {
            claimOwnership()
            ensureCommandsEnabled()
        } else {
            return
        }
        let normalizedURL = artworkURLString?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveURL = (normalizedURL?.isEmpty == false) ? normalizedURL : nil

        if effectiveURL != self.artworkURLString {
            artworkTask?.cancel()
            artworkTask = nil
            artwork = nil
            self.artworkURLString = effectiveURL
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyMediaType: MPMediaType.movie.rawValue,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: max(elapsed, 0),
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? rate : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: rate,
            MPNowPlayingInfoPropertyIsLiveStream: false,
        ]
        if duration.isFinite, duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        if let episodeTitle, !episodeTitle.isEmpty {
            info[MPMediaItemPropertyAlbumTitle] = episodeTitle
        }
        if let artwork {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        lastInfo = info
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused

        if let targetURLStr = effectiveURL, artwork == nil, artworkTask == nil,
           let url = URL(string: targetURLStr) {
            artworkTask = Task.detached(priority: .utility) { [weak self] in
                guard let result = await Self.fetchArtwork(from: url) else {
                    await MainActor.run { [weak self] in
                        guard let self, self.artworkURLString == targetURLStr else { return }
                        // Reset so a later tick can retry after a transient failure.
                        self.artworkURLString = nil
                        self.artworkTask = nil
                    }
                    return
                }
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, self.isSetUp, self.isCurrentOwner, self.artworkURLString == targetURLStr else { return }
                    self.artwork = result
                    self.artworkTask = nil
                    var updated = self.lastInfo
                    updated[MPMediaItemPropertyArtwork] = result
                    self.lastInfo = updated
                    MPNowPlayingInfoCenter.default().nowPlayingInfo = updated
                }
            }
        }
    }

    private nonisolated static func fetchArtwork(from url: URL) async -> MPMediaItemArtwork? {
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        let host = (url.host ?? "").lowercased()
        if host.contains("doubanio.com") || host.contains("douban.com") {
            req.setValue("https://movie.douban.com/", forHTTPHeaderField: "Referer")
            req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        }
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              (response as? HTTPURLResponse).map({ (200..<400).contains($0.statusCode) }) ?? true,
              let image = NSImage(data: data),
              image.size.width > 0, image.size.height > 0 else {
            return nil
        }
        return makeArtwork(from: data, size: image.size)
    }

    private nonisolated static func makeArtwork(from data: Data, size: CGSize) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: size) { _ in
            NSImage(data: data) ?? NSImage()
        }
    }

    func clear() {
        artworkTask?.cancel()
        artworkTask = nil
        // Only the current owner may disable the shared commands and wipe
        // Now Playing info; a stale session clearing after a new session
        // set up just removes its own targets.
        let wasOwner = isCurrentOwner
        for (command, token) in registeredTargets {
            command.removeTarget(token)
            if wasOwner {
                command.isEnabled = false
            }
        }
        registeredTargets.removeAll()
        if wasOwner {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState = .stopped
            Self.currentOwnerGeneration = nil
        }
        ownershipGeneration = nil
        isSetUp = false
        artwork = nil
        artworkURLString = nil
        lastInfo = [:]
    }
}
