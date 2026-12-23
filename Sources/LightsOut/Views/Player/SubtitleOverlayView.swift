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
                    // Remembered style: weight, outline strength, pill
                    // opacity and bottom offset all come from config.
                    let outline = min(max(config.outlineStrength, 0), 2)
                    Text(cue.text)
                        .font(.system(size: fontSize, weight: config.isBold ? .semibold : .regular))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineSpacing(3)
                        // Layered shadows fake a text outline: one soft
                        // drop plus four tight directional passes whose
                        // radius/opacity scale with outlineStrength.
                        .shadow(color: .black.opacity(0.55 + 0.4 * min(outline, 1)), radius: 1 + 2 * outline, y: 1)
                        .shadow(color: .black.opacity(0.85 * min(outline, 1)), radius: 0.6 * outline, x: outline, y: 0)
                        .shadow(color: .black.opacity(0.85 * min(outline, 1)), radius: 0.6 * outline, x: -outline, y: 0)
                        .shadow(color: .black.opacity(0.85 * min(outline, 1)), radius: 0.6 * outline, x: 0, y: outline)
                        .shadow(color: .black.opacity(0.85 * min(outline, 1)), radius: 0.6 * outline, x: 0, y: -outline)
                        .padding(.horizontal, config.showBackgroundPill ? 16 : 0)
                        .padding(.vertical, config.showBackgroundPill ? 7 : 0)
                        .background {
                            if config.showBackgroundPill {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Color.black.opacity(min(max(config.backgroundOpacity, 0), 1)))
                            }
                        }
                        .padding(.horizontal, 48)
                        // Lift above the bottom control bar while it is up;
                        // settle lower when chrome hides. Cue changes
                        // themselves are never faded. bottomOffset is the
                        // user's remembered nudge on top of the base.
                        .padding(.bottom, max(12, (controlsVisible ? 150 : 48) + config.bottomOffset))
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
