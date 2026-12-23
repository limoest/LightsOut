import Foundation

/// Local user-only (`0600`) secrets store inside `~/Library/Application Support/LightsOut/`.
///
/// Why not the legacy macOS login Keychain here?
/// Locally built / ad-hoc-signed `.app` bundles get a new CDHash on every rebuild, which causes
/// macOS login Keychain ACLs to repeatedly pop up password prompts on every launch and update.
/// Storing secrets in a `0700` directory with `0600` file permissions keeps them strictly
/// readable by the current macOS user only, completely local, and free of password loops.
enum KeychainStore {
    enum Key: String, Sendable {
        case quarkCookie = "quark_cookie"
        case doubanCookie = "douban_cookie"
        case tmdbAPIKey = "tmdb_api_key"
        case danmakuAppID = "danmaku_app_id"
        case danmakuAppSecret = "danmaku_app_secret"
        case openSubtitlesAPIKey = "opensubtitles_api_key"
        case assrtAPIKey = "assrt_api_key"
    }

    private static var secretsDir: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport.appendingPathComponent("LightsOut", isDirectory: true)
    }

    private static var secretsFile: URL {
        secretsDir.appendingPathComponent("secrets.json")
    }

    private static func readAll() -> [String: String] {
        guard let data = try? Data(contentsOf: secretsFile),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return dict
    }

    private static func writeAll(_ dict: [String: String]) {
        let fm = FileManager.default
        let dir = secretsDir
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)

        guard let data = try? JSONEncoder().encode(dict) else { return }
        let file = secretsFile
        do {
            try data.write(to: file, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {
            AppLog.general.error("Failed to save local secrets: \(error.localizedDescription, privacy: .public)")
        }
    }

    static func save(_ value: String, for key: Key) {
        var all = readAll()
        if value.isEmpty {
            all.removeValue(forKey: key.rawValue)
        } else {
            all[key.rawValue] = value
        }
        writeAll(all)
    }

    static func load(_ key: Key) -> String? {
        readAll()[key.rawValue]
    }

    static func delete(_ key: Key) {
        var all = readAll()
        all.removeValue(forKey: key.rawValue)
        writeAll(all)
    }

    static func exportAll() -> [String: String] {
        readAll()
    }

    static func importAll(_ dict: [String: String]) {
        guard !dict.isEmpty else { return }
        var all = readAll()
        for (k, v) in dict where !v.isEmpty {
            all[k] = v
        }
        writeAll(all)
    }

    static func saveRaw(_ value: String, forKey rawKey: String) {
        var all = readAll()
        if value.isEmpty {
            all.removeValue(forKey: rawKey)
        } else {
            all[rawKey] = value
        }
        writeAll(all)
    }

    static func loadRaw(forKey rawKey: String) -> String? {
        readAll()[rawKey]
    }
}
