import SwiftUI

struct SubtitleOverlayView: View {
    let track: SubtitleTrack?
    let currentTime: Double
    let config: SubtitleConfig
    var controlsVisible: Bool = true

    var body: some View {
        GeometryReader { geo in
            if let text = activeText {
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
                    Text(text)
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
                .frame(width: geo.size.width, height: geo.size.height, alignment: .bottom)
                .animation(.easeInOut(duration: 0.25), value: controlsVisible)
            }
        }
        .allowsHitTesting(false)
    }

    /// Supports overlapping cues (e.g. bilingual ASS files that emit separate
    /// Dialogue lines for Chinese and English at the same timestamp).
    private var activeText: String? {
        track?.activeText(at: currentTime + config.offsetSeconds)
    }
}
