import Foundation
import SwiftUI

/// Cache for estimated danmaku text widths. `activeComments` re-simulates
/// lane allocation every animation frame, so without this the same texts
/// would be re-measured (scalar by scalar) 60 times a second. Keyed by
/// font size + text; capped so a long session can't grow it without bound.
private final class DanmakuTextWidthCache: @unchecked Sendable {
    static let shared = DanmakuTextWidthCache()

    private let lock = NSLock()
    private var storage: [String: CGFloat] = [:]
    private let limit = 2000

    func width(forKey key: String) -> CGFloat? {
        lock.lock()
        defer { lock.unlock() }
        return storage[key]
    }

    func store(_ width: CGFloat, forKey key: String) {
        lock.lock()
        defer { lock.unlock() }
        if storage.count >= limit {
            // Simple full reset instead of LRU bookkeeping: widths are
            // cheap to recompute and the working set re-warms quickly.
            storage.removeAll(keepingCapacity: true)
        }
        storage[key] = width
    }
}

struct DanmakuCanvasView: View {
    let comments: [DanmakuComment]
    let currentTime: Double
    let timeAnchorDate: Date
    let isPlaying: Bool
    let playbackRate: Float
    let isEnabled: Bool
    let config: DanmakuConfig

    var body: some View {
        TimelineView(.animation(paused: !isPlaying || !isEnabled || comments.isEmpty)) { timeline in
            GeometryReader { geo in
                if isEnabled && !comments.isEmpty {
                    let drift = isPlaying
                        ? min(max(timeline.date.timeIntervalSince(timeAnchorDate), 0), 0.5) * Double(playbackRate)
                        : 0
                    let effectiveTime = currentTime + drift + config.offsetSeconds
                    let active = activeComments(at: effectiveTime, canvasSize: geo.size)

                    // Single Canvas pass instead of a Text view + two
                    // shadows per comment; one shadow filter for all.
                    Canvas { context, _ in
                        context.opacity = config.opacity
                        context.addFilter(.shadow(
                            color: .black.opacity(0.85),
                            radius: 2,
                            x: 0,
                            y: 1
                        ))
                        for item in active {
                            let resolved = context.resolve(
                                Text(item.comment.text)
                                    .font(.system(size: config.fontSize, weight: .semibold))
                                    .foregroundStyle(Color(argbHex: item.comment.colorHex))
                            )
                            context.draw(
                                resolved,
                                at: CGPoint(x: item.x, y: item.y),
                                anchor: .center
                            )
                        }
                    }
                    .allowsHitTesting(false)
                    .clipped()
                }
            }
        }
    }

    private struct PositionedComment {
        let comment: DanmakuComment
        let x: CGFloat
        let y: CGFloat
    }

    /// Last comment admitted to a scrolling lane, used to compute when the
    /// next comment may enter that lane without overlapping it. Internal
    /// (with `requiredEntryTime`) so the lane math is unit-testable.
    struct ScrollLaneState {
        var lastEntryTime: Double
        var lastWidth: CGFloat
        var lastSpeed: CGFloat
    }

    private func firstIndex(atOrAfter targetTime: Double) -> Int {
        var lo = 0
        var hi = comments.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if comments[mid].timeSeconds < targetTime {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return lo
    }

    /// Width estimate that distinguishes full-width CJK/emoji glyphs from
    /// narrower Latin text, instead of assuming every character is 0.95em.
    private func estimatedTextWidth(_ text: String) -> CGFloat {
        let cacheKey = "\(config.fontSize)|\(text)"
        if let cached = DanmakuTextWidthCache.shared.width(forKey: cacheKey) {
            return cached
        }
        var ems: CGFloat = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x20: // space
                ems += 0.32
            case 0x300...0x36F: // combining marks
                break
            case 0x21...0x7E: // printable ASCII
                switch scalar.value {
                case 105, 108, 106, 46, 44, 58, 59, 33, 124, 39, 96, 40, 41, 91, 93, 123, 125: // i l j . , : ; ! | ' ` ( ) [ ] { }
                    ems += 0.34
                case 109, 119, 77, 87, 64, 37: // m w M W @ %
                    ems += 0.88
                case 48...57, 65...90: // digits, uppercase
                    ems += 0.62
                default:
                    ems += 0.55
                }
            case 0x1100...0x11FF, 0x2E80...0x9FFF, 0xA000...0xA4CF,
                 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE6F,
                 0xFF00...0xFF60, 0x20000...0x2FA1F: // CJK / full-width
                ems += 1.0
            case 0x2600...0x27BF, 0x1F000...0x1FAFF: // symbols / emoji
                ems += 1.0
            default:
                ems += 0.72
            }
        }
        // Slight fudge factor for semibold weight.
        let width = max(24, ems * config.fontSize * 1.02)
        DanmakuTextWidthCache.shared.store(width, forKey: cacheKey)
        return width
    }

    /// Earliest time a follower of the given width/speed may enter a lane
    /// behind `state`'s comment without ever overlapping it. Wider comments
    /// move faster (same transit duration), so a fast follower needs extra
    /// headway to avoid rear-ending a slower leader mid-screen.
    static func requiredEntryTime(
        after state: ScrollLaneState?,
        followerSpeed: CGFloat,
        canvasWidth: CGFloat
    ) -> Double {
        guard let state else { return -.infinity }
        let gap: CGFloat = 28
        if followerSpeed <= state.lastSpeed {
            // Worst case is at entry: wait until the leader's tail has
            // cleared the right edge (plus gap).
            return state.lastEntryTime + Double(state.lastWidth + gap) / Double(state.lastSpeed)
        } else {
            // Follower catches up; worst case is when the leader's tail
            // exits on the left, so the follower's head must still be
            // at least `gap` from the left edge at that moment.
            let leaderTailExit = state.lastEntryTime
                + Double(canvasWidth + state.lastWidth) / Double(state.lastSpeed)
            return leaderTailExit - Double(max(canvasWidth - gap, 0)) / Double(followerSpeed)
        }
    }

    private func activeComments(at time: Double, canvasSize: CGSize) -> [PositionedComment] {
        let scrollDuration = max(3.0, config.speedSeconds)
        let fixedDuration = 4.2
        let lineHeight = max(24.0, config.fontSize * 1.48)
        let maxHeight = max(lineHeight * 2, canvasSize.height * config.displayAreaRatio)
        let laneCount = max(2, Int(maxHeight / lineHeight))
        let topPadding: CGFloat = 28

        // On-screen budget is spread across lanes instead of truncating the
        // chronological list, so a dense burst in one lane doesn't starve
        // comments that would fit elsewhere.
        let maxOnScreen = 60
        let perLaneCap = max(2, (maxOnScreen - 8) / laneCount)

        var output: [PositionedComment] = []
        output.reserveCapacity(maxOnScreen)

        // Lane allocation is simulated chronologically. Start one extra
        // scroll-duration before the active window so lane choices for
        // on-screen comments match the choices made when they entered
        // (otherwise comments would jump lanes as predecessors expire).
        let simulationStart = time - max(scrollDuration, fixedDuration) - scrollDuration
        let startIdx = firstIndex(atOrAfter: simulationStart)
        guard startIdx < comments.count else { return output }

        // Blocked words (Settings → 弹幕): hidden comments never enter
        // lane allocation, so they don't reserve space either.
        let blocked = config.blockedWords
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }

        var scrollLanes = [ScrollLaneState?](repeating: nil, count: laneCount)
        var scrollLaneActiveCounts = [Int](repeating: 0, count: laneCount)
        let topLaneCount = min(laneCount, 4)
        var topLaneAvailableAt = [Double](repeating: -.infinity, count: topLaneCount)
        var bottomLaneAvailableAt = [Double](repeating: -.infinity, count: 4)

        for idx in startIdx..<comments.count {
            let comment = comments[idx]
            if comment.timeSeconds > time { break }
            if !blocked.isEmpty {
                let lowered = comment.text.lowercased()
                if blocked.contains(where: { lowered.contains($0) }) { continue }
            }

            let elapsed = time - comment.timeSeconds
            let estimatedWidth = estimatedTextWidth(comment.text)

            switch comment.mode {
            case .scroll:
                let speed = (canvasSize.width + estimatedWidth) / CGFloat(scrollDuration)
                let isOnScreen = elapsed <= scrollDuration
                // Topmost lane that is free at this comment's entry time.
                var chosenLane: Int?
                for lane in 0..<laneCount {
                    if isOnScreen && scrollLaneActiveCounts[lane] >= perLaneCap { continue }
                    let required = Self.requiredEntryTime(
                        after: scrollLanes[lane],
                        followerSpeed: speed,
                        canvasWidth: canvasSize.width
                    )
                    if required <= comment.timeSeconds + 0.001 {
                        chosenLane = lane
                        break
                    }
                }
                // Every lane is occupied at entry: drop this comment rather
                // than stacking it on top of another one.
                guard let lane = chosenLane else { continue }
                scrollLanes[lane] = ScrollLaneState(
                    lastEntryTime: comment.timeSeconds,
                    lastWidth: estimatedWidth,
                    lastSpeed: speed
                )
                guard isOnScreen else { continue }
                scrollLaneActiveCounts[lane] += 1
                let progress = elapsed / scrollDuration
                let startX = canvasSize.width + estimatedWidth * 0.5
                let endX = -estimatedWidth * 0.5
                let x = startX + (endX - startX) * progress
                let y = topPadding + CGFloat(lane) * lineHeight
                output.append(PositionedComment(comment: comment, x: x, y: y))

            case .top:
                guard let lane = topLaneAvailableAt.firstIndex(where: { $0 <= comment.timeSeconds + 0.001 }) else {
                    continue
                }
                topLaneAvailableAt[lane] = comment.timeSeconds + fixedDuration
                guard elapsed <= fixedDuration else { continue }
                let y = topPadding + CGFloat(lane) * lineHeight
                output.append(PositionedComment(comment: comment, x: canvasSize.width * 0.5, y: y))

            case .bottom:
                guard let lane = bottomLaneAvailableAt.firstIndex(where: { $0 <= comment.timeSeconds + 0.001 }) else {
                    continue
                }
                bottomLaneAvailableAt[lane] = comment.timeSeconds + fixedDuration
                guard elapsed <= fixedDuration else { continue }
                let y = canvasSize.height - 96 - CGFloat(lane) * lineHeight
                output.append(PositionedComment(comment: comment, x: canvasSize.width * 0.5, y: y))
            }
        }
        return output
    }
}
