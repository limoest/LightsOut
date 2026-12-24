import Foundation

enum SubtitleParser {
    static func parse(data: Data, fileExtension: String) -> [SubtitleCue] {
        let text = decodeText(data)
        let ext = fileExtension.lowercased()
        if ext == "ass" || ext == "ssa" || text.range(of: "[events]", options: .caseInsensitive) != nil {
            return parseASS(text)
        }
        return parseSRTOrVTT(text)
    }

    /// Decodes subtitle/danmaku text reliably across UTF-8, UTF-16 (with or
    /// without BOM), GB18030/GBK, Big5, and Windows-1252. Checking BOMs and
    /// NUL-byte cadence before `.utf8`/`.utf16` prevents GBK from being
    /// mis-decoded as UTF-16 mojibake and BOM-less UTF-16 from being read as UTF-8.
    static func decodeText(_ data: Data) -> String {
        guard !data.isEmpty else { return "" }
        let bytes = [UInt8](data.prefix(4))
        // 1. Explicit BOMs
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
            if let s = String(data: data.dropFirst(3), encoding: .utf8) {
                return s.replacingOccurrences(of: "\u{FEFF}", with: "")
            }
        } else if bytes.count >= 2, bytes[0] == 0xFF, bytes[1] == 0xFE {
            if let s = String(data: data.dropFirst(2), encoding: .utf16LittleEndian) {
                return s.replacingOccurrences(of: "\u{FEFF}", with: "")
            }
        } else if bytes.count >= 2, bytes[0] == 0xFE, bytes[1] == 0xFF {
            if let s = String(data: data.dropFirst(2), encoding: .utf16BigEndian) {
                return s.replacingOccurrences(of: "\u{FEFF}", with: "")
            }
        }

        // 2. BOM-less UTF-16 detection via NUL-byte cadence in first 256 bytes
        let sample = [UInt8](data.prefix(256))
        if sample.count >= 4 {
            var evenNuls = 0
            var oddNuls = 0
            for i in stride(from: 0, to: sample.count - 1, by: 2) {
                if sample[i] == 0 { evenNuls += 1 }
                if sample[i + 1] == 0 { oddNuls += 1 }
            }
            let pairs = sample.count / 2
            if oddNuls >= max(2, pairs / 4) && evenNuls < oddNuls / 2 {
                if let s = String(data: data, encoding: .utf16LittleEndian) {
                    return s.replacingOccurrences(of: "\u{FEFF}", with: "")
                }
            } else if evenNuls >= max(2, pairs / 4) && oddNuls < evenNuls / 2 {
                if let s = String(data: data, encoding: .utf16BigEndian) {
                    return s.replacingOccurrences(of: "\u{FEFF}", with: "")
                }
            }
        }

        // 3. Strict UTF-8 (validates multi-byte sequences; fails cleanly on GBK/Big5)
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8.replacingOccurrences(of: "\u{FEFF}", with: "")
        }

        // 4. Simplified Chinese GB18030 / GBK
        let gbkEnc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        ))
        if let gbk = String(data: data, encoding: gbkEnc) {
            return gbk.replacingOccurrences(of: "\u{FEFF}", with: "")
        }

        // 5. Traditional Chinese Big5 (HKSCS / standard)
        for cfEnc in [CFStringEncodings.big5_HKSCS_1999, CFStringEncodings.big5] {
            let big5Enc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(cfEnc.rawValue)
            ))
            if let big5 = String(data: data, encoding: big5Enc) {
                return big5.replacingOccurrences(of: "\u{FEFF}", with: "")
            }
        }

        // 6. Western Windows-1252 / Latin-1 fallback before lossy UTF-8
        if let cp1252 = String(data: data, encoding: .windowsCP1252) {
            return cp1252.replacingOccurrences(of: "\u{FEFF}", with: "")
        }
        return String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\u{FEFF}", with: "")
    }

    static func parseSRTOrVTT(_ text: String) -> [SubtitleCue] {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let allLines = normalized.components(separatedBy: "\n")

        // Group lines into blocks separated by blank OR whitespace-only lines
        // (some SRT encoders emit `" \n"` between cues).
        var blocks: [[String]] = []
        var current: [String] = []
        for line in allLines {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if !current.isEmpty {
                    blocks.append(current)
                    current = []
                }
            } else {
                current.append(line)
            }
        }
        if !current.isEmpty { blocks.append(current) }

        var cues: [SubtitleCue] = []
        var nextID = 1

        for lines in blocks {
            guard let timingIndex = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let timingLine = lines[timingIndex]
            let parts = timingLine.components(separatedBy: "-->")
            guard parts.count >= 2 else { continue }

            let endToken = parts[1]
                .components(separatedBy: .whitespaces)
                .first(where: { !$0.isEmpty }) ?? parts[1]
            guard let start = parseTimestamp(parts[0]),
                  let end = parseTimestamp(endToken) else {
                continue
            }

            let bodyLines = lines[(timingIndex + 1)...]
                .map {
                    stripHTMLTags($0)
                        .replacing(#/\{[^}]*\}/#, with: "")
                        .trimmingCharacters(in: .whitespaces)
                }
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

            let expectedCols = formatFields.isEmpty ? 10 : formatFields.count
            let fields = splitCommaPreservingLast(payload, maxParts: expectedCols)
            let startIdx = formatFields.firstIndex(of: "start") ?? 1
            let endIdx = formatFields.firstIndex(of: "end") ?? 2
            let textIdx = formatFields.firstIndex(of: "text") ?? (expectedCols - 1)

            guard startIdx < fields.count, endIdx < fields.count, textIdx < fields.count else { continue }
            guard let start = parseTimestamp(fields[startIdx]),
                  let end = parseTimestamp(fields[endIdx]) else { continue }

            let rawText = fields[textIdx]
            // Skip ASS vector drawing cues (`{\p1}...`, `{\p2}...`) so raw
            // drawing coordinates (`m 0 0 l 100 0...`) never appear on video.
            if rawText.firstMatch(of: #/\{[^}]*\\p[1-9]\d*[^}]*\}/#) != nil {
                continue
            }

            var body = rawText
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
        // Double("nan")/Double("inf") parse successfully, and negative
        // components would yield negative cue times; reject both so a
        // malformed cue can't poison sorting or cue lookup.
        let values = parts.map { Double($0) }
        guard values.allSatisfy({ $0?.isFinite == true && ($0 ?? -1) >= 0 }) else { return nil }
        let total: Double
        if parts.count == 3 {
            total = (values[0] ?? 0) * 3600 + (values[1] ?? 0) * 60 + (values[2] ?? 0)
        } else {
            total = (values[0] ?? 0) * 60 + (values[1] ?? 0)
        }
        return total.isFinite && total >= 0 ? total : nil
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
        let text = SubtitleParser.decodeText(data)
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
            guard let time = attrs.first.flatMap({ Double($0) }),
                  time.isFinite, time >= 0 else { continue }
            let rawMode = attrs.count > 1 ? (Int(attrs[1]) ?? 1) : 1
            // Mode 7/8/9 are Bilibili positioned/script/BAS JSON payloads, not plain text.
            if rawMode >= 7 { continue }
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
        var result = text
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
        // Decode decimal (&#39;) and hex (&#x27;) numeric character references
        if result.contains("&#") {
            let regex = try? NSRegularExpression(pattern: #"&#(?:x([0-9A-Fa-f]+)|(\d+));"#)
            if let regex {
                let matches = regex.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed()
                for m in matches {
                    guard let full = Range(m.range, in: result) else { continue }
                    let codePoint: UInt32?
                    if let hexRange = Range(m.range(at: 1), in: result) {
                        codePoint = UInt32(result[hexRange], radix: 16)
                    } else if let decRange = Range(m.range(at: 2), in: result) {
                        codePoint = UInt32(result[decRange], radix: 10)
                    } else {
                        codePoint = nil
                    }
                    if let cp = codePoint, let scalar = UnicodeScalar(cp) {
                        result.replaceSubrange(full, with: String(scalar))
                    }
                }
            }
        }
        return result.replacingOccurrences(of: "&amp;", with: "&")
    }
}
