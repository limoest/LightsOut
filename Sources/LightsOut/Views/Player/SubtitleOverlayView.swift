import SwiftUI

struct SubtitleOverlayView: View {
    let track: SubtitleTrack?
    let currentTime: Double
    let config: SubtitleConfig

    var body: some View {
        if let cue = activeCue {
            VStack {
                Spacer()
                Text(cue.text)
                    .font(.system(size: config.fontSize, weight: .semibold))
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
                    .padding(.bottom, 86)
            }
            .allowsHitTesting(false)
        }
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
