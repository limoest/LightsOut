import Foundation

struct ICloudSyncEnvelope: Codable, Sendable {
    var schemaVersion: Int = 1
    var updatedAt: Date
    var state: PersistedState
    var secrets: [String: String]?
}

enum ICloudSyncError: LocalizedError, Sendable {
    case iCloudDriveUnavailable
    case backupNotFound
    case decodeFailed
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .iCloudDriveUnavailable: "未检测到 iCloud 云盘，请先在系统设置登录 iCloud 云盘，或手动指定同步文件夹"
        case .backupNotFound: "iCloud 云盘中还没有备份文件，请先点击「同步到 iCloud」"
        case .decodeFailed: "iCloud 备份文件无法读取或格式不兼容"
        case let .writeFailed(msg): "写入同步文件失败：\(msg)"
        }
    }
}

/// Zero-paid-developer-account iCloud sync powered by iCloud Drive (`com~apple~CloudDocs/关灯/`).
/// Automatically merges watch history (newest wins), favorites, douban entries, and search sources
/// across Macs signed into the same Apple Account.
nonisolated struct ICloudSyncService {
    static let defaultFolderName = "关灯"
    static let stateFileName = "lightsout-sync.json"

    static var defaultICloudRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
    }

    static var isDefaultICloudAvailable: Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: defaultICloudRoot.path, isDirectory: &isDir) && isDir.boolValue
    }

    static func resolveFolder(customPath: String?) -> URL? {
        if let customPath, !customPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: customPath, isDirectory: true)
        }
        guard isDefaultICloudAvailable else { return nil }
        return defaultICloudRoot.appendingPathComponent(defaultFolderName, isDirectory: true)
    }

    func sync(
        localState: PersistedState,
        localSecrets: [String: String],
        config: ICloudSyncConfig
    ) throws -> (mergedState: PersistedState, mergedSecrets: [String: String]?, syncedAt: Date, folderURL: URL) {
        guard let folder = Self.resolveFolder(customPath: config.customFolderPath) else {
            throw ICloudSyncError.iCloudDriveUnavailable
        }

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw ICloudSyncError.writeFailed(error.localizedDescription)
        }

        let fileURL = folder.appendingPathComponent(Self.stateFileName)
        let now = Date()
        var mergedState = localState
        var mergedSecrets: [String: String]? = config.includeSecrets ? localSecrets : nil

        if let data = try? Data(contentsOf: fileURL),
           let remote = try? JSONDecoder().decode(ICloudSyncEnvelope.self, from: data) {
            mergedState = Self.merge(local: localState, remote: remote.state)
            if config.includeSecrets, let remoteSecrets = remote.secrets {
                var combined = remoteSecrets
                for (k, v) in localSecrets where !v.isEmpty {
                    combined[k] = v
                }
                mergedSecrets = combined
            }
        }

        // Preserve local iCloud config flags and stamp updated timestamp
        mergedState.settings.iCloudSync = config
        mergedState.settings.iCloudSync.lastSyncedAt = now
        mergedState.settings.iCloudSync.lastStatus = "同步成功"

        let envelope = ICloudSyncEnvelope(
            updatedAt: now,
            state: mergedState,
            secrets: mergedSecrets
        )

        do {
            let encoded = try JSONEncoder().encode(envelope)
            try encoded.write(to: fileURL, options: .atomic)
            if config.includeSecrets {
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            }
        } catch {
            throw ICloudSyncError.writeFailed(error.localizedDescription)
        }

        return (mergedState, mergedSecrets, now, folder)
    }

    /// Uploads the current device's state directly to iCloud Drive as the latest backup.
    func push(
        localState: PersistedState,
        localSecrets: [String: String],
        config: ICloudSyncConfig
    ) throws -> (syncedAt: Date, folderURL: URL) {
        guard let folder = Self.resolveFolder(customPath: config.customFolderPath) else {
            throw ICloudSyncError.iCloudDriveUnavailable
        }

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw ICloudSyncError.writeFailed(error.localizedDescription)
        }

        let fileURL = folder.appendingPathComponent(Self.stateFileName)
        let now = Date()
        var stateToWrite = localState
        stateToWrite.settings.iCloudSync = config
        stateToWrite.settings.iCloudSync.lastSyncedAt = now
        stateToWrite.settings.iCloudSync.lastStatus = "已同步到 iCloud"

        let envelope = ICloudSyncEnvelope(
            updatedAt: now,
            state: stateToWrite,
            secrets: config.includeSecrets ? localSecrets : nil
        )

        do {
            let encoded = try JSONEncoder().encode(envelope)
            try encoded.write(to: fileURL, options: .atomic)
            if config.includeSecrets {
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            }
        } catch {
            throw ICloudSyncError.writeFailed(error.localizedDescription)
        }

        return (now, folder)
    }

    /// Reads the latest backup from iCloud Drive without modifying the cloud file.
    func pull(config: ICloudSyncConfig) throws -> (remoteState: PersistedState, remoteSecrets: [String: String]?, updatedAt: Date) {
        guard let folder = Self.resolveFolder(customPath: config.customFolderPath) else {
            throw ICloudSyncError.iCloudDriveUnavailable
        }

        let fileURL = folder.appendingPathComponent(Self.stateFileName)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw ICloudSyncError.backupNotFound
        }
        guard let data = try? Data(contentsOf: fileURL),
              let envelope = try? JSONDecoder().decode(ICloudSyncEnvelope.self, from: data) else {
            throw ICloudSyncError.decodeFailed
        }
        return (envelope.state, envelope.secrets, envelope.updatedAt)
    }

    static func merge(local: PersistedState, remote: PersistedState) -> PersistedState {
        // 1. Watch history: newest `lastWatchedAt` wins per item ID
        var historyMap: [String: WatchRecord] = [:]
        for record in remote.watchHistory + local.watchHistory {
            if let existing = historyMap[record.id] {
                if record.lastWatchedAt >= existing.lastWatchedAt {
                    historyMap[record.id] = record
                }
            } else {
                historyMap[record.id] = record
            }
        }
        let mergedHistory = Array(historyMap.values)
            .sorted { $0.lastWatchedAt > $1.lastWatchedAt }
            .prefix(100)

        // 2. Favorites: union keeping local order first
        var favSeen = Set<String>()
        let mergedFavorites = (local.favorites + remote.favorites).filter { favSeen.insert($0.id).inserted }

        // 3. Douban entries: union keyed by item ID (watching > wish > watched)
        let priority: (DoubanStatus) -> Int = { status in
            switch status {
            case .watching: 3
            case .wish: 2
            case .watched: 1
            }
        }
        var doubanMap: [String: DoubanEntry] = [:]
        for entry in remote.doubanEntries + local.doubanEntries {
            if let existing = doubanMap[entry.id] {
                if priority(entry.status) >= priority(existing.status) {
                    doubanMap[entry.id] = entry
                }
            } else {
                doubanMap[entry.id] = entry
            }
        }
        let mergedDouban = Array(doubanMap.values).sorted { lhs, rhs in
            if lhs.status != rhs.status { return priority(lhs.status) > priority(rhs.status) }
            return (lhs.markedDateText ?? "") > (rhs.markedDateText ?? "")
        }

        // 4. Search sources: union by (type + normalized baseURL), preserving local edits
        var sourceKeys = Set<String>()
        var mergedSources: [SearchSourceConfig] = []
        for source in local.settings.searchSources + remote.settings.searchSources {
            let key = "\(source.type.rawValue)::\(source.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
            if sourceKeys.insert(key).inserted {
                mergedSources.append(source)
            }
        }

        // 5. Recent searches: union keeping local recency first
        var searchSeen = Set<String>()
        let mergedRecent = Array((local.settings.recentSearches + remote.settings.recentSearches)
            .filter { searchSeen.insert($0).inserted }
            .prefix(12))

        var mergedSettings = local.settings
        mergedSettings.searchSources = mergedSources
        mergedSettings.recentSearches = mergedRecent
        if mergedSettings.doubanUserID.isEmpty && !remote.settings.doubanUserID.isEmpty {
            mergedSettings.doubanUserID = remote.settings.doubanUserID
        }

        let mergedDoubanProfile: DoubanAccountProfile?
        switch (local.doubanProfile, remote.doubanProfile) {
        case let (l?, r?):
            mergedDoubanProfile = (l.lastSyncedAt ?? .distantPast) >= (r.lastSyncedAt ?? .distantPast) ? l : r
        case let (l?, nil): mergedDoubanProfile = l
        case let (nil, r?): mergedDoubanProfile = r
        case (nil, nil): mergedDoubanProfile = nil
        }

        return PersistedState(
            settings: mergedSettings,
            favorites: mergedFavorites,
            watchHistory: Array(mergedHistory),
            doubanEntries: mergedDouban,
            doubanProfile: mergedDoubanProfile,
            quarkProfile: local.quarkProfile ?? remote.quarkProfile,
            tempFileIDs: Array(Set(local.tempFileIDs + remote.tempFileIDs))
        )
    }
}
