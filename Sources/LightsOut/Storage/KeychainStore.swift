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

    private static var backupFile: URL {
        secretsDir.appendingPathComponent("secrets.json.bak")
    }

    /// Serializes every read-modify-write and guards the in-memory cache,
    /// so concurrent callers can neither lose updates nor re-read the file.
    private final class Store: @unchecked Sendable {
        let lock = NSLock()
        var cached: [String: String]?
    }

    private static let store = Store()

    private static func decodeDict(at url: URL) -> [String: String]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode([String: String].self, from: data)
    }

    /// Moves an undecodable file aside as `<name>.corrupt-<timestamp>` so a
    /// later save can never silently overwrite the only copy of the data.
    private static func preserveCorruptFile(at url: URL) {
        let fm = FileManager.default
        let stamp = Int(Date().timeIntervalSince1970)
        var destination = url.appendingPathExtension("corrupt-\(stamp)")
        var suffix = 1
        while fm.fileExists(atPath: destination.path) {
            destination = url.appendingPathExtension("corrupt-\(stamp)-\(suffix)")
            suffix += 1
        }
        do {
            try fm.moveItem(at: url, to: destination)
        } catch {
            if (try? fm.copyItem(at: url, to: destination)) != nil {
                try? fm.removeItem(at: url)
            }
        }
        AppLog.record(.general, .error, "无法解码的密钥文件已保留为 \(destination.lastPathComponent)")
    }

    /// Caller must hold `store.lock`.
    private static func readAllLocked() -> [String: String] {
        if let cached = store.cached {
            return cached
        }
        let fm = FileManager.default
        let file = secretsFile
        if fm.fileExists(atPath: file.path) {
            if let dict = decodeDict(at: file) {
                store.cached = dict
                return dict
            }
            // Corrupt or unreadable: preserve the original, then recover
            // from the backup instead of returning empty data that the
            // next save would write over everything.
            preserveCorruptFile(at: file)
            if let backup = decodeDict(at: backupFile) {
                store.cached = backup
                writeAllLocked(backup)
                return backup
            }
            store.cached = [:]
            return [:]
        }
        if let backup = decodeDict(at: backupFile) {
            store.cached = backup
            writeAllLocked(backup)
            return backup
        }
        store.cached = [:]
        return [:]
    }

    /// Caller must hold `store.lock`.
    private static func writeAllLocked(_ dict: [String: String]) {
        let fm = FileManager.default
        let dir = secretsDir
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)

        guard let data = try? JSONEncoder().encode(dict) else { return }
        let file = secretsFile
        let backup = backupFile
        // Write to a temp file created with 0600 from the start, so the
        // secrets are never briefly readable with default permissions.
        let temp = dir.appendingPathComponent("secrets.json.tmp-\(UUID().uuidString)")
        guard fm.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            AppLog.record(.general, .error, "保存本地密钥失败：无法创建临时文件")
            return
        }
        do {
            // Atomically update .bak before swapping the primary file so a
            // crash mid-write never leaves us without a backup.
            if fm.fileExists(atPath: file.path), decodeDict(at: file) != nil {
                let bakTemp = dir.appendingPathComponent("secrets.json.bak.tmp-\(UUID().uuidString)")
                if (try? fm.copyItem(at: file, to: bakTemp)) != nil {
                    try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: bakTemp.path)
                    if fm.fileExists(atPath: backup.path) {
                        _ = try? fm.replaceItemAt(backup, withItemAt: bakTemp)
                    } else {
                        try? fm.moveItem(at: bakTemp, to: backup)
                    }
                    try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
                }
            }
            if fm.fileExists(atPath: file.path) {
                _ = try fm.replaceItemAt(file, withItemAt: temp)
            } else {
                try fm.moveItem(at: temp, to: file)
            }
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            // Guarantee a backup exists even after the very first write.
            if !fm.fileExists(atPath: backup.path) {
                try? fm.copyItem(at: file, to: backup)
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
            }
            store.cached = dict
        } catch {
            try? fm.removeItem(at: temp)
            AppLog.failure(.general, "保存本地密钥", error)
        }
    }

    static func save(_ value: String, for key: Key) {
        store.lock.lock()
        defer { store.lock.unlock() }
        var all = readAllLocked()
        if value.isEmpty {
            all.removeValue(forKey: key.rawValue)
        } else {
            all[key.rawValue] = value
        }
        writeAllLocked(all)
    }

    static func load(_ key: Key) -> String? {
        store.lock.lock()
        defer { store.lock.unlock() }
        return readAllLocked()[key.rawValue]
    }

    static func delete(_ key: Key) {
        store.lock.lock()
        defer { store.lock.unlock() }
        var all = readAllLocked()
        all.removeValue(forKey: key.rawValue)
        writeAllLocked(all)
    }

    static func exportAll() -> [String: String] {
        store.lock.lock()
        defer { store.lock.unlock() }
        return readAllLocked()
    }

    static func importAll(_ dict: [String: String]) {
        guard !dict.isEmpty else { return }
        store.lock.lock()
        defer { store.lock.unlock() }
        var all = readAllLocked()
        for (k, v) in dict where !v.isEmpty {
            all[k] = v
        }
        writeAllLocked(all)
    }

    static func saveRaw(_ value: String, forKey rawKey: String) {
        batchUpdate([rawKey: value])
    }

    /// Applies multiple key updates/removals (empty string = remove) in one
    /// atomic write instead of churning `.bak` across sequential saves.
    static func batchUpdate(_ updates: [String: String]) {
        guard !updates.isEmpty else { return }
        store.lock.lock()
        defer { store.lock.unlock() }
        var all = readAllLocked()
        for (k, v) in updates {
            if v.isEmpty {
                all.removeValue(forKey: k)
            } else {
                all[k] = v
            }
        }
        writeAllLocked(all)
    }

    static func loadRaw(forKey rawKey: String) -> String? {
        store.lock.lock()
        defer { store.lock.unlock() }
        return readAllLocked()[rawKey]
    }
}
