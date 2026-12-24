import Foundation

struct ICloudSyncEnvelope: Codable, Sendable {
    var schemaVersion: Int = 1
    var updatedAt: Date
    var state: PersistedState
    var secrets: [String: String]?

    init(schemaVersion: Int = 1, updatedAt: Date, state: PersistedState, secrets: [String: String]? = nil) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.state = state
        self.secrets = secrets
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = c.decodeLossy(Int.self, forKey: .schemaVersion, default: 1)
        updatedAt = c.decodeLossyDate(forKey: .updatedAt, default: Date())
        state = try c.decode(PersistedState.self, forKey: .state)
        // Strict on purpose: a present-but-malformed `secrets` value must
        // fail the whole decode (aborting sync and preserving the cloud
        // file) instead of reading as "no secrets", which a later write
        // would then turn into wiped cloud credentials.
        secrets = try c.decodeIfPresent([String: String].self, forKey: .secrets)
    }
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
    case unsupportedSchemaVersion(Int)
    case readFailed(String)
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .iCloudDriveUnavailable: "未检测到 iCloud 云盘，请先在系统设置登录 iCloud 云盘，或手动指定同步文件夹"
        case .backupNotFound: "iCloud 云盘中还没有备份文件，请先点击「同步到 iCloud」"
        case .backupDownloading: "iCloud 备份文件正在从云端下载，请稍等几秒再试"
        case .decodeFailed: "iCloud 备份文件格式不兼容或已损坏，为避免数据丢失已停止覆盖"
        case let .unsupportedSchemaVersion(version):
            "iCloud 备份来自更新版本的关灯（格式 v\(version)），为避免数据丢失已停止同步，请先把这台 Mac 的关灯升级到最新版"
        case let .readFailed(msg): "读取 iCloud 同步文件失败：\(msg)"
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
    /// Newest envelope schema this build can safely read AND rewrite.
    /// A newer file is refused untouched: lossy-decoding it and writing
    /// the result back would silently drop whatever the newer version
    /// added.
    static let supportedSchemaVersion = 1

    /// The state copy that goes into the uploaded envelope. When the
    /// user turned secret sync off, credential fields embedded in
    /// settings must not ride along inside `state` just because the
    /// separate `secrets` dictionary was withheld — the PanSou
    /// `authToken` (which may be a `user:password` pair) is the one
    /// explicit credential field in `AppSettings`; endpoint keys live
    /// only in the `secrets` dictionary. When secret sync is ON the
    /// token syncs as-is, intentionally. The caller's local state is
    /// never mutated: stripping applies to the envelope copy only.
    static func stateForEnvelope(_ state: PersistedState, includeSecrets: Bool) -> PersistedState {
        guard !includeSecrets else { return state }
        var copy = state
        for index in copy.settings.searchSources.indices {
            copy.settings.searchSources[index].authToken = ""
        }
        return copy
    }

    /// Backfills search-source auth tokens from local settings into an
    /// imported state whose tokens are empty (e.g. an envelope written
    /// with secret sync off), matched by source id first and then by
    /// type + normalized base URL. Importing must never wipe a token
    /// this device already has.
    static func preservingLocalAuthTokens(
        in imported: PersistedState,
        local: PersistedState
    ) -> PersistedState {
        var result = imported
        result.settings = settingsPreservingLocalAuthTokens(
            imported: imported.settings,
            local: local.settings
        )
        return result
    }

    static func settingsPreservingLocalAuthTokens(
        imported: AppSettings,
        local: AppSettings
    ) -> AppSettings {
        var result = imported
        for index in result.searchSources.indices where result.searchSources[index].authToken.isEmpty {
            let source = result.searchSources[index]
            let match = local.searchSources.first { $0.id == source.id }
                ?? local.searchSources.first {
                    $0.type == source.type
                        && normalizedURLKey($0.baseURL) == normalizedURLKey(source.baseURL)
                }
            if let match, !match.authToken.isEmpty {
                result.searchSources[index].authToken = match.authToken
            }
        }
        return result
    }

    /// Decodes an envelope, refusing newer schemas before any lossy
    /// decoding happens. Dates inside the models decode from both
    /// ISO-8601 strings and numeric timestamps (see
    /// `decodeLossyDate`), so a single default decoder reads both
    /// shapes without silently resetting dates.
    static func decodeEnvelope(from data: Data) throws -> ICloudSyncEnvelope {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let version = object["schemaVersion"] as? Int,
           version > supportedSchemaVersion {
            throw ICloudSyncError.unsupportedSchemaVersion(version)
        }
        let envelope: ICloudSyncEnvelope
        do {
            envelope = try JSONDecoder().decode(ICloudSyncEnvelope.self, from: data)
        } catch let defaultError {
            // Last resort for envelopes whose non-model dates were
            // ISO-8601 encoded; malformed `secrets` fails here too.
            let isoDecoder = JSONDecoder()
            isoDecoder.dateDecodingStrategy = .iso8601
            guard let isoEnvelope = try? isoDecoder.decode(ICloudSyncEnvelope.self, from: data) else {
                AppLog.record(
                    .sync,
                    .error,
                    "iCloud 备份解码失败（\(data.count) bytes），已停止覆盖云端备份：\(defaultError)"
                )
                throw ICloudSyncError.decodeFailed
            }
            envelope = isoEnvelope
        }
        guard envelope.schemaVersion <= supportedSchemaVersion else {
            throw ICloudSyncError.unsupportedSchemaVersion(envelope.schemaVersion)
        }
        return envelope
    }
    /// Dedicated serial queue for blocking `NSFileCoordinator` / iCloud I/O so
    /// Swift Concurrency's cooperative thread pool is never blocked.
    private static let ioQueue = DispatchQueue(label: "app.lightsout.icloud-io", qos: .userInitiated)

    private static func runIO<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                do {
                    continuation.resume(returning: try work())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func peekAsync(config: ICloudSyncConfig) async throws -> ICloudBackupSummary {
        try await Self.runIO { try self.peek(config: config) }
    }

    func pullIfPresentAsync(config: ICloudSyncConfig) async throws -> (envelope: ICloudSyncEnvelope?, folderURL: URL) {
        try await Self.runIO {
            guard let folder = Self.resolveFolder(customPath: config.customFolderPath) else {
                throw ICloudSyncError.iCloudDriveUnavailable
            }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            } catch {
                throw ICloudSyncError.writeFailed(error.localizedDescription)
            }
            let fileURL = folder.appendingPathComponent(Self.stateFileName)
            let remote = try Self.readEnvelopeIfPresent(at: fileURL, waitSeconds: 8.0)
            return (remote, folder)
        }
    }

    func pullAsync(config: ICloudSyncConfig) async throws -> (remoteState: PersistedState, remoteSecrets: [String: String]?, updatedAt: Date) {
        try await Self.runIO { try self.pull(config: config) }
    }

    func writeEnvelopeAsync(_ envelope: ICloudSyncEnvelope, toFolder folder: URL) async throws {
        try await Self.runIO {
            let fileURL = folder.appendingPathComponent(Self.stateFileName)
            try Self.writeEnvelope(envelope, to: fileURL)
        }
    }

    func pushAsync(
        localState: PersistedState,
        localSecrets: [String: String],
        config: ICloudSyncConfig
    ) async throws -> (syncedAt: Date, folderURL: URL, storedSecretCount: Int) {
        try await Self.runIO {
            try self.push(localState: localState, localSecrets: localSecrets, config: config)
        }
    }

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
                remote: remote.state
            )
            mergedState = mergeResult.state

            if config.includeSecrets {
                let combined = Self.combineSecrets(
                    localSecrets: localSecrets,
                    remoteSecrets: remote.secrets ?? [:],
                    remap: mergeResult.remoteToLocalSecretKey,
                    revoked: Set(mergedState.revokedSecretKeys.keys)
                )
                cloudSecrets = combined.isEmpty ? nil : combined
                secretsToImport = combined.isEmpty ? nil : combined
            } else {
                // Critical fix: NEVER wipe existing remote secrets just because this device
                // has `includeSecrets == false` (the default on a fresh install).
                // Also preserve secret reachability if matching endpoint URLs were merged under local UUIDs.
                if let remoteSecrets = remote.secrets {
                    var preserved = remoteSecrets.filter {
                        mergedState.revokedSecretKeys[$0.key] == nil
                    }
                    for (remoteKey, localKey) in mergeResult.remoteToLocalSecretKey
                    where mergedState.revokedSecretKeys[localKey] == nil {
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
            state: Self.stateForEnvelope(mergedState, includeSecrets: config.includeSecrets),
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

        // Read existing backup so we never erase cloud secrets on transient read/download failures.
        let existingRemote = try Self.readEnvelopeIfPresent(at: fileURL, waitSeconds: 4.0)
        let cloudSecrets: [String: String]?
        if config.includeSecrets {
            let combined = Self.combineSecrets(
                localSecrets: localSecrets,
                remoteSecrets: existingRemote?.secrets ?? [:],
                remap: [:],
                revoked: Set(localState.revokedSecretKeys.keys)
            )
            cloudSecrets = combined.isEmpty ? nil : combined
        } else {
            // Even with secret sync off, revoked (logged-out) secrets
            // must be scrubbed from the cloud copy.
            cloudSecrets = existingRemote?.secrets?.filter {
                localState.revokedSecretKeys[$0.key] == nil
            }
        }

        var stateToWrite = localState
        stateToWrite.settings.iCloudSync = config
        stateToWrite.settings.iCloudSync.lastSyncedAt = now
        stateToWrite.settings.iCloudSync.lastStatus = "已同步到 iCloud"

        let envelope = ICloudSyncEnvelope(
            updatedAt: now,
            state: Self.stateForEnvelope(stateToWrite, includeSecrets: config.includeSecrets),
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
        mergeWithSecretRemap(local: local, remote: remote).state
    }

    static func combineSecrets(
        localSecrets: [String: String],
        remoteSecrets: [String: String],
        remap: [String: String],
        revoked: Set<String> = []
    ) -> [String: String] {
        var combined: [String: String] = [:]
        for (k, v) in remoteSecrets where !v.isEmpty && !revoked.contains(k) {
            combined[k] = v
            if let mappedKey = remap[k], !revoked.contains(mappedKey),
               (localSecrets[mappedKey] ?? "").isEmpty {
                combined[mappedKey] = v
            }
        }
        for (k, v) in localSecrets where !v.isEmpty && !revoked.contains(k) {
            combined[k] = v
        }
        return combined
    }

    /// Union of logout tombstones, newest revocation per key wins.
    static func mergeRevoked(
        _ a: [String: Double], _ b: [String: Double]
    ) -> [String: Double] {
        var merged = a
        for (k, t) in b { merged[k] = max(merged[k] ?? 0, t) }
        return merged
    }

    private static func normalizedURLKey(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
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
        remote: PersistedState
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

        // 3. Douban entries: natural viewing progression first
        //    (watched > watching > wish), markedDateText only as the
        //    tie-break within the same status. A newer marked date must
        //    never downgrade 看过 back to 在看/想看 across Macs (the
        //    other Mac may simply have re-marked it later from a stale
        //    list); deliberate downgrades happen on Douban itself and
        //    arrive via a Douban sync, not via this merge.
        let progression: (DoubanStatus) -> Int = { status in
            switch status {
            case .watched: 3
            case .watching: 2
            case .wish: 1
            }
        }
        let displayOrder: (DoubanStatus) -> Int = { status in
            switch status {
            case .watching: 3
            case .wish: 2
            case .watched: 1
            }
        }
        var doubanMap: [String: DoubanEntry] = [:]
        for entry in remote.doubanEntries + local.doubanEntries {
            if let existing = doubanMap[entry.id] {
                if progression(entry.status) > progression(existing.status) {
                    doubanMap[entry.id] = entry
                } else if progression(entry.status) == progression(existing.status) {
                    // Same status: the fresher mark wins (rating /
                    // comment), and local wins exact ties because it
                    // is iterated last.
                    if (entry.markedDateText ?? "") >= (existing.markedDateText ?? "") {
                        doubanMap[entry.id] = entry
                    }
                }
            } else {
                doubanMap[entry.id] = entry
            }
        }
        let mergedDouban = Array(doubanMap.values).sorted { lhs, rhs in
            if lhs.status != rhs.status { return displayOrder(lhs.status) > displayOrder(rhs.status) }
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

        let mergedRevoked = mergeRevoked(local.revokedSecretKeys, remote.revokedSecretKeys)

        var mergedDoubanProfile: DoubanAccountProfile?
        switch (local.doubanProfile, remote.doubanProfile) {
        case let (l?, r?):
            mergedDoubanProfile = (l.lastSyncedAt ?? .distantPast) >= (r.lastSyncedAt ?? .distantPast) ? l : r
        case let (l?, nil): mergedDoubanProfile = l
        case let (nil, r?): mergedDoubanProfile = r
        case (nil, nil): mergedDoubanProfile = nil
        }

        var mergedQuarkProfile: QuarkAccountProfile?
        switch (local.quarkProfile, remote.quarkProfile) {
        case let (l?, r?):
            mergedQuarkProfile = l.lastVerifiedAt >= r.lastVerifiedAt ? l : r
        case let (l?, nil): mergedQuarkProfile = l
        case let (nil, r?): mergedQuarkProfile = r
        case (nil, nil): mergedQuarkProfile = nil
        }

        // A logged-out account's profile must not resurrect either.
        if mergedRevoked["douban_cookie"] != nil, local.doubanProfile == nil {
            mergedDoubanProfile = nil
        }
        if mergedRevoked["quark_cookie"] != nil, local.quarkProfile == nil {
            mergedQuarkProfile = nil
        }

        let state = PersistedState(
            settings: mergedSettings,
            favorites: mergedFavorites,
            watchHistory: Array(mergedHistory),
            doubanEntries: mergedDouban,
            doubanProfile: mergedDoubanProfile,
            quarkProfile: mergedQuarkProfile,
            revokedSecretKeys: mergedRevoked,
            // Temp playback files are device-session artifacts; never resurrect
            // deleted IDs from another Mac's older snapshot.
            tempFileIDs: local.tempFileIDs
        )
        return (state, secretRemap)
    }

    // MARK: - Coordinated iCloud Drive I/O

    private static func readEnvelopeIfPresent(at fileURL: URL, waitSeconds: TimeInterval) throws -> ICloudSyncEnvelope? {
        let fm = FileManager.default
        var targetURL = fileURL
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
        // Clear cached URL resource values on every iteration so Foundation
        // actually re-queries the filesystem instead of spinning on stale status.
        targetURL.removeCachedResourceValue(forKey: .ubiquitousItemDownloadingStatusKey)
        if let values = try? targetURL.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]),
           let status = values.ubiquitousItemDownloadingStatus,
           status != .current {
            try? fm.startDownloadingUbiquitousItem(at: targetURL)
            let deadline = Date().addingTimeInterval(waitSeconds)
            var downloaded = false
            while Date() < deadline {
                targetURL.removeCachedResourceValue(forKey: .ubiquitousItemDownloadingStatusKey)
                if let updated = try? targetURL.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]),
                   updated.ubiquitousItemDownloadingStatus == .current {
                    downloaded = true
                    break
                }
                Thread.sleep(forTimeInterval: 0.25)
            }
            if !downloaded {
                throw ICloudSyncError.backupDownloading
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
            AppLog.failure(.sync, "iCloud 备份读取协调", coordinatorError)
            throw ICloudSyncError.readFailed(coordinatorError.localizedDescription)
        }
        if let readError {
            let nsErr = readError as NSError
            if nsErr.domain == NSCocoaErrorDomain && nsErr.code == NSFileReadNoSuchFileError {
                return nil
            }
            AppLog.failure(.sync, "iCloud 备份文件读取", readError)
            throw ICloudSyncError.readFailed(readError.localizedDescription)
        }
        guard let readData else {
            return nil
        }

        // Throws decodeFailed / unsupportedSchemaVersion without ever
        // modifying the cloud file, so callers abort instead of
        // overwriting a backup they could not fully read.
        return try Self.decodeEnvelope(from: readData)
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
