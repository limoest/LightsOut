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
                configuration: NSWorkspace.OpenConfiguration()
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
                    configuration: NSWorkspace.OpenConfiguration()
                )
                return .success(name)
            }
        }

        if fallbackToPicker, let chosen = chooseExternalApp() {
            let appURL = URL(fileURLWithPath: chosen.path)
            NSWorkspace.shared.open(
                [targetURL],
                withApplicationAt: appURL,
                configuration: NSWorkspace.OpenConfiguration()
            )
            return .success(chosen.name)
        }

        // Last fallback: system handler
        NSWorkspace.shared.open(targetURL)
        return .success("系统默认应用")
    }
}

enum ExternalLaunchError: LocalizedError, Sendable {
    case invalidURL

    var errorDescription: String? {
        "当前播放地址无效，无法交给第三方打开"
    }
}
