import Foundation

struct ICloudSyncEnvelope: Codable, Sendable {
    var schemaVersion: Int = 1
    var updatedAt: Date
    var state: PersistedState
    var secrets: [String: String]?
}

struct ICloudBackupSummary: Sendable, Equatable {
    var updatedAt: Date
    var searchSourceCount: Int
    var endpointCount: Int
    var favoriteCount: Int
    var watchHistoryCount: Int
    var doubanEntryCount: Int
    var secretCount: Int
    var fileURL: URL

    var hasSecrets: Bool { secretCount > 0 }
}

enum ICloudSyncError: LocalizedError, Sendable {
    case iCloudDriveUnavailable
    case backupNotFound
    case backupDownloading
    case decodeFailed
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .iCloudDriveUnavailable: "未检测到 iCloud 云盘，请先在系统设置登录 iCloud 云盘，或手动指定同步文件夹"
        case .backupNotFound: "iCloud 云盘中还没有备份文件，请先点击「同步到 iCloud」"
        case .backupDownloading: "iCloud 备份文件正在从云端下载，请稍等几秒再试"
        case .decodeFailed: "iCloud 备份文件无法读取或格式不兼容，为避免数据丢失已停止覆盖"
        case let .writeFailed(msg): "写入同步文件失败：\(msg)"
        }
    }
}

/// Zero-paid-developer-account iCloud sync powered by iCloud Drive (`com~apple~CloudDocs/关灯/`).
/// Automatically merges watch history (newest wins), favorites, douban entries, search sources,
/// API endpoints, and (when enabled) secrets across Macs signed into the same Apple Account.
nonisolated struct ICloudSyncService: Sendable {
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

    /// Reads backup metadata without modifying the cloud file or local state.
    func peek(config: ICloudSyncConfig) throws -> ICloudBackupSummary {
        guard let folder = Self.resolveFolder(customPath: config.customFolderPath) else {
            throw ICloudSyncError.iCloudDriveUnavailable
        }
        let fileURL = folder.appendingPathComponent(Self.stateFileName)
        guard let envelope = try Self.readEnvelopeIfPresent(at: fileURL, waitSeconds: 4.0) else {
            throw ICloudSyncError.backupNotFound
        }
        let s = envelope.state.settings
        let endpointCount = s.metadataEndpoints.count + s.danmaku.endpoints.count + s.subtitle.endpoints.count
        let nonEmptySecrets = (envelope.secrets ?? [:]).values.filter { !$0.isEmpty }.count
        return ICloudBackupSummary(
            updatedAt: envelope.updatedAt,
            searchSourceCount: s.searchSources.count,
            endpointCount: endpointCount,
            favoriteCount: envelope.state.favorites.count,
            watchHistoryCount: envelope.state.watchHistory.count,
            doubanEntryCount: envelope.state.doubanEntries.count,
            secretCount: nonEmptySecrets,
            fileURL: fileURL
        )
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

        // Important: if a remote file exists (or is downloading), never silently swallow read/decode
        // errors and overwrite the cloud backup with local state.
        let remote = try Self.readEnvelopeIfPresent(at: fileURL, waitSeconds: 8.0)

        var cloudSecrets: [String: String]? = remote?.secrets
        var secretsToImport: [String: String]?

        if let remote {
            let mergeResult = Self.mergeWithSecretRemap(
                local: localState,
                remote: remote.state,
                localSecrets: localSecrets,
                remoteSecrets: remote.secrets ?? [:]
            )
            mergedState = mergeResult.state

            if config.includeSecrets {
                let combined = Self.combineSecrets(
                    localSecrets: localSecrets,
                    remoteSecrets: remote.secrets ?? [:],
                    remap: mergeResult.remoteToLocalSecretKey
                )
                cloudSecrets = combined.isEmpty ? nil : combined
                secretsToImport = combined.isEmpty ? nil : combined
            } else {
                // Critical fix: NEVER wipe existing remote secrets just because this device
                // has `includeSecrets == false` (the default on a fresh install).
                // Also preserve secret reachability if matching endpoint URLs were merged under local UUIDs.
                if let remoteSecrets = remote.secrets {
                    var preserved = remoteSecrets
                    for (remoteKey, localKey) in mergeResult.remoteToLocalSecretKey {
                        if let val = preserved[remoteKey], !val.isEmpty, (preserved[localKey] ?? "").isEmpty {
                            preserved[localKey] = val
                        }
                    }
                    cloudSecrets = preserved
                } else {
                    cloudSecrets = nil
                }
                secretsToImport = nil
            }
        } else if config.includeSecrets {
            let nonEmptyLocal = localSecrets.filter { !$0.value.isEmpty }
            cloudSecrets = nonEmptyLocal.isEmpty ? nil : nonEmptyLocal
            secretsToImport = nonEmptyLocal.isEmpty ? nil : nonEmptyLocal
        }

        // Preserve local iCloud config flags and stamp updated timestamp
        mergedState.settings.iCloudSync = config
        mergedState.settings.iCloudSync.lastSyncedAt = now
        mergedState.settings.iCloudSync.lastStatus = "同步成功"

        let envelope = ICloudSyncEnvelope(
            updatedAt: now,
            state: mergedState,
            secrets: cloudSecrets
        )

        try Self.writeEnvelope(envelope, to: fileURL)

        return (mergedState, secretsToImport, now, folder)
    }

    /// Uploads the current device's state directly to iCloud Drive as the latest backup.
    /// Existing remote secrets are preserved rather than silently wiped when `includeSecrets == false`.
    func push(
        localState: PersistedState,
        localSecrets: [String: String],
        config: ICloudSyncConfig
    ) throws -> (syncedAt: Date, folderURL: URL, storedSecretCount: Int) {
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

        // Read existing backup (if present & valid) so we never erase cloud secrets by accident.
        let existingRemote = try? Self.readEnvelopeIfPresent(at: fileURL, waitSeconds: 4.0)
        let cloudSecrets: [String: String]?
        if config.includeSecrets {
            let combined = Self.combineSecrets(
                localSecrets: localSecrets,
                remoteSecrets: existingRemote?.secrets ?? [:],
                remap: [:]
            )
            cloudSecrets = combined.isEmpty ? nil : combined
        } else {
            cloudSecrets = existingRemote?.secrets
        }

        var stateToWrite = localState
        stateToWrite.settings.iCloudSync = config
        stateToWrite.settings.iCloudSync.lastSyncedAt = now
        stateToWrite.settings.iCloudSync.lastStatus = "已同步到 iCloud"

        let envelope = ICloudSyncEnvelope(
            updatedAt: now,
            state: stateToWrite,
            secrets: cloudSecrets
        )

        try Self.writeEnvelope(envelope, to: fileURL)

        let storedCount = (cloudSecrets ?? [:]).values.filter { !$0.isEmpty }.count
        return (now, folder, storedCount)
    }

    /// Reads the latest backup from iCloud Drive without modifying the cloud file.
    func pull(config: ICloudSyncConfig) throws -> (remoteState: PersistedState, remoteSecrets: [String: String]?, updatedAt: Date) {
        guard let folder = Self.resolveFolder(customPath: config.customFolderPath) else {
            throw ICloudSyncError.iCloudDriveUnavailable
        }

        let fileURL = folder.appendingPathComponent(Self.stateFileName)
        guard let envelope = try Self.readEnvelopeIfPresent(at: fileURL, waitSeconds: 8.0) else {
            throw ICloudSyncError.backupNotFound
        }
        return (envelope.state, envelope.secrets, envelope.updatedAt)
    }

    static func merge(local: PersistedState, remote: PersistedState) -> PersistedState {
        mergeWithSecretRemap(local: local, remote: remote, localSecrets: [:], remoteSecrets: [:]).state
    }

    private static func normalizedURLKey(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
    }

    private static func combineSecrets(
        localSecrets: [String: String],
        remoteSecrets: [String: String],
        remap: [String: String]
    ) -> [String: String] {
        var combined: [String: String] = [:]
        for (k, v) in remoteSecrets where !v.isEmpty {
            combined[k] = v
            if let mappedKey = remap[k], (localSecrets[mappedKey] ?? "").isEmpty {
                combined[mappedKey] = v
            }
        }
        for (k, v) in localSecrets where !v.isEmpty {
            combined[k] = v
        }
        return combined
    }

    private static func mergeEndpoints(
        local: [CustomEndpointConfig],
        remote: [CustomEndpointConfig],
        remap: inout [String: String]
    ) -> [CustomEndpointConfig] {
        var result: [CustomEndpointConfig] = []
        var indexByKey: [String: Int] = [:]

        for ep in local {
            let key = "\(ep.kind.lowercased())::\(normalizedURLKey(ep.baseURL))"
            if indexByKey[key] == nil {
                indexByKey[key] = result.count
                result.append(ep)
            }
        }

        for ep in remote {
            let key = "\(ep.kind.lowercased())::\(normalizedURLKey(ep.baseURL))"
            if let existingIdx = indexByKey[key] {
                let localID = result[existingIdx].id
                if localID != ep.id {
                    for field in ["key", "appID", "appSecret"] {
                        remap["ep_\(ep.id.uuidString)_\(field)"] = "ep_\(localID.uuidString)_\(field)"
                    }
                }
            } else {
                indexByKey[key] = result.count
                result.append(ep)
            }
        }
        return result
    }

    static func mergeWithSecretRemap(
        local: PersistedState,
        remote: PersistedState,
        localSecrets: [String: String],
        remoteSecrets: [String: String]
    ) -> (state: PersistedState, remoteToLocalSecretKey: [String: String]) {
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
        //    while backfilling empty authToken / customChannels from remote.
        var sourceIndexByKey: [String: Int] = [:]
        var mergedSources: [SearchSourceConfig] = []
        for source in local.settings.searchSources {
            let key = "\(source.type.rawValue)::\(normalizedURLKey(source.baseURL))"
            if sourceIndexByKey[key] == nil {
                sourceIndexByKey[key] = mergedSources.count
                mergedSources.append(source)
            }
        }
        for source in remote.settings.searchSources {
            let key = "\(source.type.rawValue)::\(normalizedURLKey(source.baseURL))"
            if let idx = sourceIndexByKey[key] {
                if mergedSources[idx].authToken.isEmpty && !source.authToken.isEmpty {
                    mergedSources[idx].authToken = source.authToken
                }
                if mergedSources[idx].customChannels.isEmpty && !source.customChannels.isEmpty {
                    mergedSources[idx].customChannels = source.customChannels
                }
            } else {
                sourceIndexByKey[key] = mergedSources.count
                mergedSources.append(source)
            }
        }

        // 5. Custom API endpoints (metadata / danmaku / subtitle)
        var secretRemap: [String: String] = [:]
        let mergedMetadataEndpoints = mergeEndpoints(
            local: local.settings.metadataEndpoints,
            remote: remote.settings.metadataEndpoints,
            remap: &secretRemap
        )
        let mergedDanmakuEndpoints = mergeEndpoints(
            local: local.settings.danmaku.endpoints,
            remote: remote.settings.danmaku.endpoints,
            remap: &secretRemap
        )
        let mergedSubtitleEndpoints = mergeEndpoints(
            local: local.settings.subtitle.endpoints,
            remote: remote.settings.subtitle.endpoints,
            remap: &secretRemap
        )

        // 6. Recent searches: union keeping local recency first
        var searchSeen = Set<String>()
        let mergedRecent = Array((local.settings.recentSearches + remote.settings.recentSearches)
            .filter { searchSeen.insert($0).inserted }
            .prefix(12))

        var mergedSettings = local.settings
        mergedSettings.searchSources = mergedSources
        mergedSettings.recentSearches = mergedRecent
        mergedSettings.metadataEndpoints = mergedMetadataEndpoints
        mergedSettings.danmaku.endpoints = mergedDanmakuEndpoints
        mergedSettings.subtitle.endpoints = mergedSubtitleEndpoints

        if mergedSettings.metadataProxyURL.isEmpty && !remote.settings.metadataProxyURL.isEmpty {
            mergedSettings.metadataProxyURL = remote.settings.metadataProxyURL
        }
        if mergedSettings.metadataMode == .autoNoKey && (
            remote.settings.metadataMode == .tmdb || mergedMetadataEndpoints.contains(where: \.isEnabled)
        ) {
            mergedSettings.metadataMode = .tmdb
        }

        if mergedSettings.danmaku.serverURL.isEmpty && !remote.settings.danmaku.serverURL.isEmpty {
            mergedSettings.danmaku.serverURL = remote.settings.danmaku.serverURL
        }
        if mergedSettings.danmaku.mode == .autoNoKey && (
            remote.settings.danmaku.mode == .manual || !mergedDanmakuEndpoints.isEmpty
        ) {
            mergedSettings.danmaku.mode = .manual
        }

        if mergedSettings.subtitle.openSubtitlesBaseURL == "https://api.opensubtitles.com/api/v1",
           remote.settings.subtitle.openSubtitlesBaseURL != "https://api.opensubtitles.com/api/v1" {
            mergedSettings.subtitle.openSubtitlesBaseURL = remote.settings.subtitle.openSubtitlesBaseURL
        }
        if mergedSettings.subtitle.assrtBaseURL == "https://api.assrt.net/v1",
           remote.settings.subtitle.assrtBaseURL != "https://api.assrt.net/v1" {
            mergedSettings.subtitle.assrtBaseURL = remote.settings.subtitle.assrtBaseURL
        }
        if mergedSettings.subtitle.mode == .autoNoKey && (
            remote.settings.subtitle.mode == .manual || !mergedSubtitleEndpoints.isEmpty
        ) {
            mergedSettings.subtitle.mode = .manual
        }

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

        let state = PersistedState(
            settings: mergedSettings,
            favorites: mergedFavorites,
            watchHistory: Array(mergedHistory),
            doubanEntries: mergedDouban,
            doubanProfile: mergedDoubanProfile,
            quarkProfile: local.quarkProfile ?? remote.quarkProfile,
            tempFileIDs: Array(Set(local.tempFileIDs + remote.tempFileIDs))
        )
        return (state, secretRemap)
    }

    // MARK: - Coordinated iCloud Drive I/O

    private static func readEnvelopeIfPresent(at fileURL: URL, waitSeconds: TimeInterval) throws -> ICloudSyncEnvelope? {
        let fm = FileManager.default
        let placeholderURL = fileURL.deletingLastPathComponent()
            .appendingPathComponent(".\(fileURL.lastPathComponent).icloud")

        if !fm.fileExists(atPath: fileURL.path) {
            if fm.fileExists(atPath: placeholderURL.path) {
                try? fm.startDownloadingUbiquitousItem(at: placeholderURL)
                let deadline = Date().addingTimeInterval(waitSeconds)
                while !fm.fileExists(atPath: fileURL.path) && Date() < deadline {
                    Thread.sleep(forTimeInterval: 0.25)
                }
                if !fm.fileExists(atPath: fileURL.path) {
                    throw ICloudSyncError.backupDownloading
                }
            } else {
                return nil
            }
        }

        // Trigger download if file is currently evicted/dataless in iCloud Drive.
        if let values = try? fileURL.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]),
           let status = values.ubiquitousItemDownloadingStatus,
           status != .current {
            try? fm.startDownloadingUbiquitousItem(at: fileURL)
            let deadline = Date().addingTimeInterval(waitSeconds)
            while Date() < deadline {
                if let updated = try? fileURL.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]),
                   updated.ubiquitousItemDownloadingStatus == .current {
                    break
                }
                Thread.sleep(forTimeInterval: 0.25)
            }
        }

        var coordinatorError: NSError?
        var readData: Data?
        var readError: Error?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: fileURL, options: [], error: &coordinatorError) { coordinatedURL in
            do {
                readData = try Data(contentsOf: coordinatedURL)
            } catch {
                readError = error
            }
        }

        if let coordinatorError {
            AppLog.failure(.sync, "iCloud 备份读取", coordinatorError)
            throw ICloudSyncError.writeFailed(coordinatorError.localizedDescription)
        }
        if let readError {
            let nsErr = readError as NSError
            if nsErr.domain == NSCocoaErrorDomain && nsErr.code == NSFileReadNoSuchFileError {
                return nil
            }
            throw ICloudSyncError.decodeFailed
        }
        guard let readData,
              let envelope = try? JSONDecoder().decode(ICloudSyncEnvelope.self, from: readData) else {
            AppLog.record(.sync, .error, "iCloud 备份解码失败，已停止覆盖云端备份")
            throw ICloudSyncError.decodeFailed
        }
        return envelope
    }

    private static func writeEnvelope(_ envelope: ICloudSyncEnvelope, to fileURL: URL) throws {
        let encoded: Data
        do {
            encoded = try JSONEncoder().encode(envelope)
        } catch {
            AppLog.failure(.sync, "iCloud 同步数据编码", error)
            throw ICloudSyncError.writeFailed(error.localizedDescription)
        }

        var coordinatorError: NSError?
        var writeError: Error?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: fileURL, options: .forReplacing, error: &coordinatorError) { coordinatedURL in
            do {
                try encoded.write(to: coordinatedURL, options: .atomic)
                if envelope.secrets != nil {
                    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: coordinatedURL.path)
                }
            } catch {
                writeError = error
            }
        }

        if let coordinatorError {
            AppLog.failure(.sync, "iCloud 同步文件写入", coordinatorError)
            throw ICloudSyncError.writeFailed(coordinatorError.localizedDescription)
        }
        if let writeError {
            AppLog.failure(.sync, "iCloud 同步文件写入", writeError)
            throw ICloudSyncError.writeFailed(writeError.localizedDescription)
        }
    }
}
