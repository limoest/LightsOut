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
    private(set) var isActive = false
    var onActiveChange: ((Bool) -> Void)?

    static var isSupported: Bool {
        AVPictureInPictureController.isPictureInPictureSupported()
    }

    /// Create the controller as soon as the layer is in a window so that
    /// `isPictureInPicturePossible` has time to become true before the user
    /// asks for PiP.
    func prepare(playerLayer: AVPlayerLayer) {
        guard Self.isSupported, controller == nil else { return }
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
        if controller == nil, let playerLayer {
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
        // The player overlay never leaves the window while PiP is active,
        // so there is nothing to restore beyond reporting success.
        completionHandler(true)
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
    private var artworkURLString: String?
    private var artwork: MPMediaItemArtwork?
    private var lastInfo: [String: Any] = [:]

    func setUp() {
        guard !isSetUp else { return }
        isSetUp = true
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.onPlay?() }
            return .success
        }
        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.onPause?() }
            return .success
        }
        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.onToggle?() }
            return .success
        }
        center.skipForwardCommand.isEnabled = true
        center.skipForwardCommand.preferredIntervals = [10]
        center.skipForwardCommand.addTarget { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 10
            Task { @MainActor in self?.onSeekBy?(interval) }
            return .success
        }
        center.skipBackwardCommand.isEnabled = true
        center.skipBackwardCommand.preferredIntervals = [10]
        center.skipBackwardCommand.addTarget { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 10
            Task { @MainActor in self?.onSeekBy?(-interval) }
            return .success
        }
        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.onNext?() }
            return .success
        }
        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.onPrevious?() }
            return .success
        }
        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let positionEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let target = positionEvent.positionTime
            Task { @MainActor in self?.onSeekTo?(target) }
            return .success
        }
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

        if let artworkURLString, artworkURLString != self.artworkURLString,
           let url = URL(string: artworkURLString) {
            self.artworkURLString = artworkURLString
            Task { [weak self] in
                guard let (data, _) = try? await URLSession.shared.data(from: url),
                      let image = NSImage(data: data) else { return }
                let imageSize = image.size
                await MainActor.run {
                    guard let self, self.artworkURLString == artworkURLString else { return }
                    // Capture Data (Sendable), decode inside the handler.
                    let art = MPMediaItemArtwork(boundsSize: imageSize) { _ in
                        NSImage(data: data) ?? NSImage()
                    }
                    self.artwork = art
                    var updated = self.lastInfo
                    updated[MPMediaItemPropertyArtwork] = art
                    self.lastInfo = updated
                    MPNowPlayingInfoCenter.default().nowPlayingInfo = updated
                }
            }
        }
    }

    func clear() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.removeTarget(nil)
        center.pauseCommand.removeTarget(nil)
        center.togglePlayPauseCommand.removeTarget(nil)
        center.skipForwardCommand.removeTarget(nil)
        center.skipBackwardCommand.removeTarget(nil)
        center.nextTrackCommand.removeTarget(nil)
        center.previousTrackCommand.removeTarget(nil)
        center.changePlaybackPositionCommand.removeTarget(nil)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        isSetUp = false
        artwork = nil
        artworkURLString = nil
        lastInfo = [:]
    }
}
