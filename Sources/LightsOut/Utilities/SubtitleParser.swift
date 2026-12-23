import Foundation

enum SubtitleParser {
    static func parse(data: Data, fileExtension: String) -> [SubtitleCue] {
        let text = decodeText(data)
        let ext = fileExtension.lowercased()
        if ext == "ass" || ext == "ssa" || text.contains("[Events]") {
            return parseASS(text)
        }
        return parseSRTOrVTT(text)
    }

    private static func decodeText(_ data: Data) -> String {
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8.replacingOccurrences(of: "\u{FEFF}", with: "")
        }
        if let utf16 = String(data: data, encoding: .utf16) {
            return utf16
        }
        let gbkEncoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if let gbk = String(data: data, encoding: gbkEncoding) {
            return gbk
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func parseSRTOrVTT(_ text: String) -> [SubtitleCue] {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let blocks = normalized.components(separatedBy: "\n\n")
        var cues: [SubtitleCue] = []
        var nextID = 1

        for rawBlock in blocks {
            let lines = rawBlock.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard let timingIndex = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let timingLine = lines[timingIndex]
            let parts = timingLine.components(separatedBy: "-->")
            guard parts.count >= 2 else { continue }

            guard let start = parseTimestamp(parts[0]),
                  let end = parseTimestamp(parts[1].components(separatedBy: " ").first(where: { !$0.isEmpty }) ?? parts[1]) else {
                continue
            }

            let bodyLines = lines[(timingIndex + 1)...]
                .map { stripHTMLTags($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard !bodyLines.isEmpty else { continue }

            cues.append(SubtitleCue(
                id: nextID,
                startSeconds: start,
                endSeconds: max(end, start + 0.4),
                text: bodyLines.joined(separator: "\n")
            ))
            nextID += 1
        }
        return cues.sorted { $0.startSeconds < $1.startSeconds }
    }

    static func parseASS(_ text: String) -> [SubtitleCue] {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var cues: [SubtitleCue] = []
        var nextID = 1
        var formatFields: [String] = []
        var inEvents = false

        for line in normalized.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased() == "[events]" {
                inEvents = true
                continue
            }
            if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
                inEvents = false
                continue
            }
            guard inEvents else { continue }

            if trimmed.lowercased().hasPrefix("format:") {
                let raw = trimmed.dropFirst(7)
                formatFields = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                continue
            }
            guard trimmed.lowercased().hasPrefix("dialogue:") else { continue }
            let payload = String(trimmed.dropFirst(9)).trimmingCharacters(in: .whitespaces)

            let expectedCols = max(formatFields.count, 10)
            let fields = splitCommaPreservingLast(payload, maxParts: expectedCols)
            let startIdx = formatFields.firstIndex(of: "start") ?? 1
            let endIdx = formatFields.firstIndex(of: "end") ?? 2
            let textIdx = formatFields.firstIndex(of: "text") ?? (expectedCols - 1)

            guard startIdx < fields.count, endIdx < fields.count, textIdx < fields.count else { continue }
            guard let start = parseTimestamp(fields[startIdx]),
                  let end = parseTimestamp(fields[endIdx]) else { continue }

            var body = fields[textIdx]
                .replacing(#/\{[^}]*\}/#, with: "")
                .replacingOccurrences(of: "\\N", with: "\n")
                .replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\h", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)

            guard !body.isEmpty else { continue }
            body = stripHTMLTags(body)

            cues.append(SubtitleCue(
                id: nextID,
                startSeconds: start,
                endSeconds: max(end, start + 0.4),
                text: body
            ))
            nextID += 1
        }

        return cues.sorted { $0.startSeconds < $1.startSeconds }
    }

    static func parseTimestamp(_ raw: String) -> Double? {
        let cleaned = raw.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: ",", with: ".")
        let parts = cleaned.split(separator: ":")
        guard parts.count == 2 || parts.count == 3 else { return nil }
        if parts.count == 3 {
            guard let h = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2]) else { return nil }
            return h * 3600 + m * 60 + s
        } else {
            guard let m = Double(parts[0]), let s = Double(parts[1]) else { return nil }
            return m * 60 + s
        }
    }

    private static func splitCommaPreservingLast(_ str: String, maxParts: Int) -> [String] {
        var result: [String] = []
        var current = str[...]
        while result.count < maxParts - 1, let comma = current.firstIndex(of: ",") {
            result.append(String(current[..<comma]))
            current = current[current.index(after: comma)...]
        }
        result.append(String(current))
        return result
    }

    private static func stripHTMLTags(_ str: String) -> String {
        str.replacing(#/<[^>]+>/#, with: "")
    }
}

enum DanmakuXMLParser {
    static func parse(data: Data) -> [DanmakuComment] {
        let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        let pattern = #"<d\s+p="([^"]+)"[^>]*>(.*?)</d>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
            return []
        }
        let nsRange = NSRange(text.startIndex..., in: text)
        var comments: [DanmakuComment] = []

        for (index, match) in regex.matches(in: text, range: nsRange).enumerated() {
            guard let pRange = Range(match.range(at: 1), in: text),
                  let tRange = Range(match.range(at: 2), in: text) else { continue }
            let attrs = text[pRange].split(separator: ",")
            guard let time = attrs.first.flatMap({ Double($0) }) else { continue }
            let rawMode = attrs.count > 1 ? (Int(attrs[1]) ?? 1) : 1
            let mode = DanmakuMode(rawValue: rawMode) ?? .scroll
            let color: UInt32 = attrs.count > 3 ? (UInt32(attrs[3]) ?? 0xFFFFFF) : 0xFFFFFF
            let content = decodeXMLEntities(String(text[tRange])).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !content.isEmpty else { continue }

            comments.append(DanmakuComment(
                id: "xml-\(index)",
                timeSeconds: time,
                mode: mode,
                colorHex: color,
                text: content
            ))
        }
        return comments.sorted { $0.timeSeconds < $1.timeSeconds }
    }

    private static func decodeXMLEntities(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}
