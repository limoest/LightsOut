import AppKit
import Foundation
import UniformTypeIdentifiers

/// Outcome of a successful external launch. `droppedHeaders` is true when
/// playback HTTP headers (Cookie / Referer / User-Agent) were present but
/// the chosen player is not mpv-family, so they could not be forwarded and
/// authenticated direct links may 403 there.
struct ExternalLaunchOutcome: Sendable, Equatable {
    let appName: String
    let droppedHeaders: Bool
}

@MainActor
enum ExternalPlayerLauncher {
    /// Lets the user choose any installed player `.app` without mentioning specific vendor names.
    static func chooseExternalApp() -> (path: String, name: String)? {
        let panel = NSOpenPanel()
        panel.title = "选择第三方播放器应用"
        panel.prompt = "选择"
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url else {
            return nil
        }
        let name = url.deletingPathExtension().lastPathComponent
        return (url.path, name)
    }

    /// Builds the launch configuration / CLI invocation, forwarding playback
    /// HTTP headers (Cookie / Referer / User-Agent) to IINA/mpv so
    /// authenticated direct links don't prompt HTTP Auth or 403 there.
    static func open(
        urlString: String,
        preferredAppPath: String?,
        headers: [String: String] = [:],
        fallbackToPicker: Bool = true
    ) -> Result<String, ExternalLaunchError> {
        openWithOutcome(
            urlString: urlString,
            preferredAppPath: preferredAppPath,
            headers: headers,
            fallbackToPicker: fallbackToPicker
        ).map(\.appName)
    }

    static func openWithOutcome(
        urlString: String,
        preferredAppPath: String?,
        headers: [String: String] = [:],
        fallbackToPicker: Bool = true
    ) -> Result<ExternalLaunchOutcome, ExternalLaunchError> {
        // Only ever hand http/https/file URLs to another app or a CLI:
        // a stray scheme (javascript:, data:, a custom app scheme, ...)
        // must not be opened, and http(s) needs a real host.
        guard let targetURL = URL(string: urlString),
              let scheme = targetURL.scheme?.lowercased(),
              ["http", "https", "file"].contains(scheme),
              scheme == "file" ? !targetURL.path.isEmpty : !(targetURL.host ?? "").isEmpty else {
            return .failure(.invalidURL)
        }

        if let appPath = preferredAppPath,
           FileManager.default.fileExists(atPath: appPath) {
            let appURL = URL(fileURLWithPath: appPath)
            let dropped = launch(targetURL: targetURL, withAppAt: appURL, headers: headers)
            return .success(ExternalLaunchOutcome(
                appName: appURL.deletingPathExtension().lastPathComponent,
                droppedHeaders: dropped
            ))
        }

        // Only query default system handler for local `file://` URLs (never `http`/`https`,
        // which would open authenticated streams in Firefox/Arc/Edge/Safari -> 403/download),
        // and never re-launch LightsOut itself.
        if targetURL.isFileURL,
           let defaultApp = NSWorkspace.shared.urlForApplication(toOpen: targetURL),
           defaultApp.standardizedFileURL != Bundle.main.bundleURL.standardizedFileURL {
            let name = defaultApp.deletingPathExtension().lastPathComponent
            let dropped = launch(targetURL: targetURL, withAppAt: defaultApp, headers: headers)
            return .success(ExternalLaunchOutcome(appName: name, droppedHeaders: dropped))
        }

        if fallbackToPicker {
            guard let chosen = chooseExternalApp() else {
                return .failure(.cancelled)
            }
            let appURL = URL(fileURLWithPath: chosen.path)
            let dropped = launch(targetURL: targetURL, withAppAt: appURL, headers: headers)
            return .success(ExternalLaunchOutcome(appName: chosen.name, droppedHeaders: dropped))
        }

        // Last fallback: system handler (only when picker disabled).
        // Headers cannot be forwarded through NSWorkspace.open, so report
        // them as dropped when present.
        NSWorkspace.shared.open(targetURL)
        return .success(ExternalLaunchOutcome(
            appName: "系统默认应用",
            droppedHeaders: hasUsableHeaders(headers) && !targetURL.isFileURL
        ))
    }

    private static func hasUsableHeaders(_ headers: [String: String]) -> Bool {
        headers.values.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// Returns true when headers were present but could not be forwarded
    /// (non-mpv-family player), so the caller can warn the user.
    @discardableResult
    private static func launch(targetURL: URL, withAppAt appURL: URL, headers: [String: String]) -> Bool {
        let effectiveHeaders = targetURL.isFileURL ? [:] : headers
        if let family = mpvFamily(ofAppAt: appURL) {
            let cliArgs = mpvArguments(headers: effectiveHeaders, family: family)
            // Prefer iina-cli / mpv binary directly: NSWorkspace.OpenConfiguration.arguments
            // is ignored by IINA when opening URLs, leaving Quark direct links with no
            // Cookie/Referer and causing the HTTP Auth prompt.
            switch family {
            case .iina:
                let iinaCLI = appURL.appendingPathComponent("Contents/MacOS/iina-cli")
                if FileManager.default.isExecutableFile(atPath: iinaCLI.path) {
                    var args = ["--no-stdin"]
                    args.append(contentsOf: cliArgs)
                    // No `--` separator: iina-cli support for it is
                    // unverified, and `absoluteString` always carries an
                    // http/https/file scheme, so it can never be parsed
                    // as a CLI option. (Standalone mpv below does get
                    // `--`, which mpv documents.)
                    args.append(targetURL.absoluteString)
                    if runDetachedProcess(executable: iinaCLI, arguments: args) {
                        return false
                    }
                }
            case .mpv:
                let mpvBin = appURL.appendingPathComponent("Contents/MacOS/mpv")
                if FileManager.default.isExecutableFile(atPath: mpvBin.path) {
                    var args = cliArgs
                    args.append("--")
                    args.append(targetURL.absoluteString)
                    if runDetachedProcess(executable: mpvBin, arguments: args) {
                        return false
                    }
                }
            }
        }

        NSWorkspace.shared.open(
            [targetURL],
            withApplicationAt: appURL,
            configuration: openConfiguration(forAppAt: appURL, headers: effectiveHeaders)
        )
        // mpv-family players receive the headers as launch arguments via
        // openConfiguration; any other player silently drops them.
        return hasUsableHeaders(effectiveHeaders) && mpvFamily(ofAppAt: appURL) == nil
    }

    @discardableResult
    private static func runDetachedProcess(executable: URL, arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            return true
        } catch {
            AppLog.failure(.player, "启动外部播放器 \(executable.lastPathComponent)", error)
            return false
        }
    }

    // MARK: - HTTP headers for mpv-family players

    private enum MPVFamily {
        case iina
        case mpv

        /// IINA forwards mpv options only with the `--mpv-` prefix;
        /// the standalone mpv app takes the bare option names.
        var optionPrefix: String {
            switch self {
            case .iina: return "--mpv-"
            case .mpv: return "--"
            }
        }
    }

    private static func mpvFamily(ofAppAt appURL: URL) -> MPVFamily? {
        let bundleID = Bundle(url: appURL)?.bundleIdentifier?.lowercased() ?? ""
        let appName = appURL.deletingPathExtension().lastPathComponent.lowercased()
        if bundleID == "com.colliderli.iina" || appName == "iina" {
            return .iina
        }
        if bundleID == "io.mpv.mpv" || appName == "mpv" {
            return .mpv
        }
        return nil
    }

    /// Builds the launch configuration, forwarding playback HTTP headers
    /// (Cookie / Referer / User-Agent) to IINA/mpv so authenticated direct
    /// links don't 403 there. Other players receive no arguments.
    private static func openConfiguration(
        forAppAt appURL: URL,
        headers: [String: String]
    ) -> NSWorkspace.OpenConfiguration {
        let configuration = NSWorkspace.OpenConfiguration()
        guard let family = mpvFamily(ofAppAt: appURL) else {
            return configuration
        }
        let arguments = mpvArguments(headers: headers, family: family)
        guard !arguments.isEmpty else {
            return configuration
        }
        configuration.arguments = arguments
        // Arguments are only honoured on launch; if the player is already
        // running they would be silently dropped and playback would 403.
        configuration.createsNewApplicationInstance = true
        return configuration
    }

    private static func mpvArguments(headers: [String: String], family: MPVFamily) -> [String] {
        let prefix = family.optionPrefix
        var userAgent: String?
        var referrer: String?
        var fields: [String] = []

        // Sorted for a deterministic argument order.
        for (rawName, rawValue) in headers.sorted(by: { $0.key.lowercased() < $1.key.lowercased() }) {
            let name = rawName.trimmingCharacters(in: .whitespaces)
            let value = rawValue.trimmingCharacters(in: .whitespaces)
            // Reject anything that could break out of its header line
            // (CR/LF/NUL) or corrupt the field name (colon/space/control).
            guard !name.isEmpty, !value.isEmpty,
                  name.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value != 127 && $0 != ":" }),
                  !value.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else {
                continue
            }
            switch name.lowercased() {
            case "user-agent":
                userAgent = value
            case "referer", "referrer":
                referrer = value
            default:
                fields.append("\(name): \(value)")
            }
        }

        var arguments: [String] = []
        if !fields.isEmpty {
            switch family {
            case .mpv:
                // Standalone mpv supports `--http-header-fields-append` per header,
                // completely avoiding comma/backslash escaping edge cases.
                for field in fields {
                    arguments.append("--http-header-fields-append=\(field)")
                }
            case .iina:
                // mpv's comma list parser strips `\` only before `,` and NEVER
                // unescapes `\\`. Place any field ending in `\` last so it cannot
                // swallow the separator comma.
                let ordered = fields.sorted { !$0.hasSuffix("\\") && $1.hasSuffix("\\") }
                let escaped = ordered.map { $0.replacingOccurrences(of: ",", with: "\\,") }
                arguments.append("\(prefix)http-header-fields=\(escaped.joined(separator: ","))")
            }
        }
        if let referrer {
            arguments.append("\(prefix)referrer=\(referrer)")
        }
        if let userAgent {
            arguments.append("\(prefix)user-agent=\(userAgent)")
        }
        return arguments
    }
}

enum ExternalLaunchError: LocalizedError, Sendable, Equatable {
    case invalidURL
    case cancelled

    var errorDescription: String? {
        switch self {
        case .invalidURL: "当前播放地址无效，无法交给第三方打开"
        case .cancelled: nil
        }
    }
}
