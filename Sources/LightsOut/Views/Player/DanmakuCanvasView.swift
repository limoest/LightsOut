import SwiftUI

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

                    ZStack {
                        ForEach(active, id: \.comment.id) { item in
                            Text(item.comment.text)
                                .font(.system(size: config.fontSize, weight: .semibold))
                                .foregroundStyle(Color(argbHex: item.comment.colorHex))
                                .shadow(color: .black.opacity(0.92), radius: 1.5, x: 0, y: 1)
                                .shadow(color: .black.opacity(0.65), radius: 3, x: 0, y: 0)
                                .opacity(config.opacity)
                                .fixedSize()
                                .position(x: item.x, y: item.y)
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

    private func activeComments(at time: Double, canvasSize: CGSize) -> [PositionedComment] {
        let scrollDuration = max(3.0, config.speedSeconds)
        let fixedDuration = 4.2
        let lineHeight = max(24.0, config.fontSize * 1.48)
        let maxHeight = max(lineHeight * 2, canvasSize.height * config.displayAreaRatio)
        let laneCount = max(2, Int(maxHeight / lineHeight))
        let topPadding: CGFloat = 28

        var output: [PositionedComment] = []
        output.reserveCapacity(48)

        // Binary-search the start of the active time window for O(log n) lookup on huge XML files
        let windowStart = time - max(scrollDuration, fixedDuration)
        let startIdx = firstIndex(atOrAfter: windowStart)
        guard startIdx < comments.count else { return output }

        for idx in startIdx..<comments.count {
            let comment = comments[idx]
            if comment.timeSeconds > time { break }

            let elapsed = time - comment.timeSeconds
            let estimatedWidth = max(48, CGFloat(comment.text.count) * config.fontSize * 0.95)

            switch comment.mode {
            case .scroll:
                guard elapsed >= 0 && elapsed <= scrollDuration else { continue }
                let progress = elapsed / scrollDuration
                let startX = canvasSize.width + estimatedWidth * 0.5
                let endX = -estimatedWidth * 0.5
                let x = startX + (endX - startX) * progress
                let lane = abs(comment.id.hashValue &+ idx) % laneCount
                let y = topPadding + CGFloat(lane) * lineHeight
                output.append(PositionedComment(comment: comment, x: x, y: y))

            case .top:
                guard elapsed >= 0 && elapsed <= fixedDuration else { continue }
                let lane = abs(idx) % min(laneCount, 4)
                let y = topPadding + CGFloat(lane) * lineHeight
                output.append(PositionedComment(comment: comment, x: canvasSize.width * 0.5, y: y))

            case .bottom:
                guard elapsed >= 0 && elapsed <= fixedDuration else { continue }
                let lane = abs(idx) % 4
                let y = canvasSize.height - 96 - CGFloat(lane) * lineHeight
                output.append(PositionedComment(comment: comment, x: canvasSize.width * 0.5, y: y))
            }

            if output.count >= 60 { break }
        }
        return output
    }
}
