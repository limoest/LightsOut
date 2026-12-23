import Foundation
import os

/// Unified logging: every record goes to the unified log (Console.app)
/// and, for warnings/errors, to a rolling file under
/// `Application Support/LightsOut/logs/` so the user can export a
/// diagnostic bundle from Settings → 关于 when something breaks.
///
/// Privacy: messages are sanitized before they touch disk — URL query
/// strings are stripped and token/cookie/secret-looking values are
/// masked. Never log a full share link, cookie or API key; pass only
/// source names, status codes and error kinds.
enum AppLog {
    private static let subsystem = "app.lightsout.macos"

    static let general = Logger(subsystem: subsystem, category: "general")
    static let quark = Logger(subsystem: subsystem, category: "quark")
    static let search = Logger(subsystem: subsystem, category: "search")
    static let metadata = Logger(subsystem: subsystem, category: "metadata")
    static let player = Logger(subsystem: subsystem, category: "player")
    static let danmaku = Logger(subsystem: subsystem, category: "danmaku")
    static let subtitle = Logger(subsystem: subsystem, category: "subtitle")

    enum Category: String, Sendable {
        case general, quark, search, metadata, player, danmaku, subtitle, sync, settings

        var logger: Logger {
            switch self {
            case .general, .sync, .settings: return AppLog.general
            case .quark: return AppLog.quark
            case .search: return AppLog.search
            case .metadata: return AppLog.metadata
            case .player: return AppLog.player
            case .danmaku: return AppLog.danmaku
            case .subtitle: return AppLog.subtitle
            }
        }
    }

    enum Level: String, Sendable {
        case info = "INFO"
        case warning = "WARN"
        case error = "ERROR"
    }

    /// Record a message. Info goes to the unified log only; warning and
    /// error are also appended to the rolling diagnostic file.
    static func record(_ category: Category, _ level: Level = .error, _ message: String) {
        let clean = sanitized(message)
        switch level {
        case .info:
            category.logger.info("\(clean, privacy: .public)")
        case .warning:
            category.logger.warning("\(clean, privacy: .public)")
            DiagnosticLogFile.shared.append(level: level, category: category, message: clean)
        case .error:
            category.logger.error("\(clean, privacy: .public)")
            DiagnosticLogFile.shared.append(level: level, category: category, message: clean)
        }
    }

    /// Convenience for failure points: `AppLog.failure(.search, "PanSou 搜索", error)`.
    static func failure(_ category: Category, _ context: String, _ error: Error) {
        let nsError = error as NSError
        record(category, .error, "\(context) 失败 [\(nsError.domain) \(nsError.code)] \(error.localizedDescription)")
    }

    // MARK: - Sanitizing

    /// Strip URL query/fragment and mask credential-looking values.
    /// Applied on write and again on export (defense in depth).
    static func sanitized(_ text: String) -> String {
        var result = text

        // URLs: keep scheme + host + path, drop ?query and #fragment
        // (share links carry passcodes in the query).
        result = replace(in: result, pattern: #"(https?://[^\s?#]+)[?#][^\s]*"#, template: "$1?…")

        // key=value / key: value for credential-ish keys.
        result = replace(
            in: result,
            pattern: #"(?i)\b(token|cookie|secret|password|passwd|api[_-]?key|app[_-]?secret|authorization|auth)\b\s*[:=]\s*[^\s,;]+"#,
            template: "$1=***"
        )

        // Bearer tokens.
        result = replace(in: result, pattern: #"(?i)\bBearer\s+[A-Za-z0-9._\-]+"#, template: "Bearer ***")

        // Long opaque blobs (hex / base64-ish, 32+ chars) — keys and
        // session ids. Keep a short prefix so records stay correlatable.
        result = replace(in: result, pattern: #"\b([A-Za-z0-9_\-]{6})[A-Za-z0-9_\-]{26,}\b"#, template: "$1…***")

        return result
    }

    private static func replace(in text: String, pattern: String, template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        return regex.stringByReplacingMatches(
            in: text,
            range: NSRange(text.startIndex..., in: text),
            withTemplate: template
        )
    }

    // MARK: - Export

    static var logDirectoryURL: URL { DiagnosticLogFile.shared.directoryURL }

    /// Merged, re-sanitized text of all retained log files, newest last,
    /// with a small header. Safe to hand to a developer.
    static func exportText() -> String {
        DiagnosticLogFile.shared.mergedText()
    }

    static func totalLogBytes() -> Int64 {
        DiagnosticLogFile.shared.totalBytes()
    }
}

/// Rolling daily log files: keep the last 7 days and at most ~10 MB
/// total, whichever bites first. All file work happens on a serial
/// utility queue; appends never block the caller.
private final class DiagnosticLogFile: @unchecked Sendable {
    static let shared = DiagnosticLogFile()

    private let queue = DispatchQueue(label: "app.lightsout.diagnostic-log", qos: .utility)
    private let maxAgeDays = 7
    private let maxTotalBytes: Int64 = 10 * 1024 * 1024
    private var lastPruneAt: Date = .distantPast

    let directoryURL: URL = {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport
            .appendingPathComponent("LightsOut", isDirectory: true)
            .appendingPathComponent("logs", isDirectory: true)
    }()

    func append(level: AppLog.Level, category: AppLog.Category, message: String) {
        queue.async { [self] in
            ensureDirectory()
            let now = Date()
            let stamp = ISO8601DateFormatter().string(from: now)
            let line = "\(stamp) [\(level.rawValue)] [\(category.rawValue)] \(message)\n"
            let fileURL = directoryURL.appendingPathComponent("lightsout-\(dayStamp(now)).log")
            if let handle = try? FileHandle(forWritingTo: fileURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: Data(line.utf8))
            } else {
                try? Data(line.utf8).write(to: fileURL, options: .atomic)
                try? FileManager.default.setAttributes(
                    [.posixPermissions: 0o600], ofItemAtPath: fileURL.path
                )
            }
            if now.timeIntervalSince(lastPruneAt) > 3600 {
                lastPruneAt = now
                prune(now: now)
            }
        }
    }

    func mergedText() -> String {
        queue.sync { [self] in
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
            var parts: [String] = [
                "LightsOut 诊断日志",
                "版本：\(version)",
                "导出时间：\(ISO8601DateFormatter().string(from: Date()))",
                "说明：已自动脱敏（URL 参数、Token/Cookie/密钥已打码）",
                String(repeating: "-", count: 48)
            ]
            let files = logFiles()
            if files.isEmpty {
                parts.append("（暂无日志记录）")
            }
            for file in files {
                if let text = try? String(contentsOf: file, encoding: .utf8) {
                    parts.append(AppLog.sanitized(text))
                }
            }
            return parts.joined(separator: "\n")
        }
    }

    func totalBytes() -> Int64 {
        queue.sync { [self] in
            logFiles().reduce(Int64(0)) { $0 + Self.fileSize($1) }
        }
    }

    // MARK: - Internals (queue only)

    private func ensureDirectory() {
        try? FileManager.default.createDirectory(
            at: directoryURL, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }

    private func dayStamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private func logFiles() -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directoryURL.path)) ?? []
        return names
            .filter { $0.hasPrefix("lightsout-") && $0.hasSuffix(".log") }
            .sorted()
            .map { directoryURL.appendingPathComponent($0) }
    }

    private func prune(now: Date) {
        let cutoff = now.addingTimeInterval(-Double(maxAgeDays) * 24 * 3600)
        var files = logFiles()
        for file in files {
            let attrs = try? FileManager.default.attributesOfItem(atPath: file.path)
            if let modified = attrs?[.modificationDate] as? Date, modified < cutoff {
                try? FileManager.default.removeItem(at: file)
            }
        }
        files = logFiles()
        var total = totalBytesLocked(files)
        while total > maxTotalBytes, let oldest = files.first {
            let size = Self.fileSize(oldest)
            try? FileManager.default.removeItem(at: oldest)
            total -= size
            files.removeFirst()
        }
    }

    private func totalBytesLocked(_ files: [URL]) -> Int64 {
        files.reduce(Int64(0)) { $0 + Self.fileSize($1) }
    }

    private static func fileSize(_ url: URL) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }
}
