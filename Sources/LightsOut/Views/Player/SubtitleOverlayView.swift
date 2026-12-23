import SwiftUI

struct SubtitleOverlayView: View {
    let track: SubtitleTrack?
    let currentTime: Double
    let config: SubtitleConfig
    var controlsVisible: Bool = true

    var body: some View {
        GeometryReader { geo in
            if let cue = activeCue {
                // Scale with window height (reference 800pt), clamped so
                // small windows stay readable and fullscreen isn't huge.
                let scaled = config.fontSize * geo.size.height / 800
                let fontSize = min(
                    max(scaled, max(16, config.fontSize * 0.8)),
                    min(42, config.fontSize * 1.6)
                )
                VStack {
                    Spacer()
                    Text(cue.text)
                        .font(.system(size: fontSize, weight: .semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineSpacing(3)
                        .shadow(color: .black.opacity(0.95), radius: 2, y: 1)
                        .padding(.horizontal, config.showBackgroundPill ? 16 : 0)
                        .padding(.vertical, config.showBackgroundPill ? 7 : 0)
                        .background {
                            if config.showBackgroundPill {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Color.black.opacity(0.55))
                            }
                        }
                        .padding(.horizontal, 48)
                        // Lift above the bottom control bar while it is up;
                        // settle lower when chrome hides. Cue changes
                        // themselves are never faded.
                        .padding(.bottom, controlsVisible ? 150 : 48)
                }
                .animation(.easeInOut(duration: 0.25), value: controlsVisible)
            }
        }
        .allowsHitTesting(false)
    }

    private var activeCue: SubtitleCue? {
        guard let cues = track?.cues, !cues.isEmpty else { return nil }
        let t = currentTime + config.offsetSeconds
        // Binary search for efficiency on large subtitle files
        var lo = 0
        var hi = cues.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            let cue = cues[mid]
            if t < cue.startSeconds {
                hi = mid - 1
            } else if t > cue.endSeconds {
                lo = mid + 1
            } else {
                return cue
            }
        }
        return nil
    }
}
