import AppKit
import Foundation
import UniformTypeIdentifiers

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

    static func open(
        urlString: String,
        preferredAppPath: String?,
        headers: [String: String] = [:],
        fallbackToPicker: Bool = true
    ) -> Result<String, ExternalLaunchError> {
        guard let targetURL = URL(string: urlString) else {
            return .failure(.invalidURL)
        }

        if let appPath = preferredAppPath,
           FileManager.default.fileExists(atPath: appPath) {
            let appURL = URL(fileURLWithPath: appPath)
            NSWorkspace.shared.open(
                [targetURL],
                withApplicationAt: appURL,
                configuration: openConfiguration(forAppAt: appURL, headers: headers)
            )
            return .success(appURL.deletingPathExtension().lastPathComponent)
        }

        if let defaultApp = NSWorkspace.shared.urlForApplication(toOpen: targetURL) {
            let name = defaultApp.deletingPathExtension().lastPathComponent
            // Avoid opening straight back into a web browser unless the user really wants to
            if !name.lowercased().contains("safari") && !name.lowercased().contains("chrome") {
                NSWorkspace.shared.open(
                    [targetURL],
                    withApplicationAt: defaultApp,
                    configuration: openConfiguration(forAppAt: defaultApp, headers: headers)
                )
                return .success(name)
            }
        }

        if fallbackToPicker, let chosen = chooseExternalApp() {
            let appURL = URL(fileURLWithPath: chosen.path)
            NSWorkspace.shared.open(
                [targetURL],
                withApplicationAt: appURL,
                configuration: openConfiguration(forAppAt: appURL, headers: headers)
            )
            return .success(chosen.name)
        }

        // Last fallback: system handler
        NSWorkspace.shared.open(targetURL)
        return .success("系统默认应用")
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
        let arguments = mpvArguments(headers: headers, prefix: family.optionPrefix)
        guard !arguments.isEmpty else {
            return configuration
        }
        configuration.arguments = arguments
        // Arguments are only honoured on launch; if the player is already
        // running they would be silently dropped and playback would 403.
        configuration.createsNewApplicationInstance = true
        return configuration
    }

    private static func mpvArguments(headers: [String: String], prefix: String) -> [String] {
        var userAgent: String?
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
            if name.lowercased() == "user-agent" {
                userAgent = value
            } else {
                fields.append("\(name): \(value)")
            }
        }

        var arguments: [String] = []
        if !fields.isEmpty {
            // mpv's http-header-fields is a comma-separated string list:
            // commas inside a value must be escaped as `\,` (and literal
            // backslashes as `\\`). Semicolons are NOT separators here, so
            // a Cookie value like `a=1; b=2` passes through untouched.
            let escaped = fields.map { field in
                field
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: ",", with: "\\,")
            }
            arguments.append("\(prefix)http-header-fields=\(escaped.joined(separator: ","))")
        }
        if let userAgent {
            arguments.append("\(prefix)user-agent=\(userAgent)")
        }
        return arguments
    }
}

enum ExternalLaunchError: LocalizedError, Sendable {
    case invalidURL

    var errorDescription: String? {
        "当前播放地址无效，无法交给第三方打开"
    }
}
