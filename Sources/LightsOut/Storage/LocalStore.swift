import Foundation
import Observation

@MainActor
@Observable
final class AppStore {
    var selectedTab: AppTab = .home
    var isSearchPresented: Bool = false
    var selectedMediaDetail: MediaItem?
    var activePlayback: PlaybackSession?
    var isQuarkLoginPresented: Bool = false
    var driveLoginProvider: CloudDriveProvider?
    var isDoubanLoginPresented: Bool = false
    var isOnboardingPresented: Bool = false
    var onboardingIsUpdateMode: Bool = false
    var isSyncingDouban: Bool = false
    /// Subjects with a mark/unmark write (plus its verification re-read)
    /// in flight. One at a time, and mutually exclusive with
    /// `isSyncingDouban`, so a sync or a second mark can never race the
    /// write-then-verify sequence or double-submit the same subject.
    private(set) var doubanMarkingSubjectIDs: Set<String> = []
    var isMarkingDouban: Bool { !doubanMarkingSubjectIDs.isEmpty }
    var isSyncingICloud: Bool = false
    var isCheckingUpdate: Bool = false
    var availableUpdate: GitHubReleaseInfo?
    /// Proactive update banner; shown at most once per version (see
    /// `checkForUpdates`), never while the user is watching something.
    var isUpdateBannerPresented: Bool = false
    /// Expandable release-notes sheet, opened from the banner or by a
    /// manual update check (manual checks always show it, even for a
    /// skipped version).
    var isUpdateNotesPresented: Bool = false
    var toastMessage: ToastItem?

    var settings: AppSettings {
        didSet { scheduleSave() }
    }
    var favorites: [MediaItem] {
        didSet { scheduleSave() }
    }
    var watchHistory: [WatchRecord] {
        didSet { scheduleSave() }
    }
    var doubanEntries: [DoubanEntry] {
        didSet { scheduleSave() }
    }
    var doubanProfile: DoubanAccountProfile? {
        didSet { scheduleSave() }
    }
    var quarkProfile: QuarkAccountProfile? {
        didSet { scheduleSave() }
    }
    var tempFileIDs: [String] {
        didSet { scheduleSave() }
    }
    /// Logout tombstones (secret key -> revocation epoch), synced so a
    /// logged-out cookie cannot resurrect from iCloud. See PersistedState.
    var revokedSecretKeys: [String: Double] = [:] {
        didSet { scheduleSave() }
    }

    // Secrets cached in memory, persisted solely in local user-only secrets.json (0600)
    var hasQuarkCookie: Bool = false
    var hasDoubanCookie: Bool = false
    var tmdbAPIKey: String = ""
    var danmakuAppID: String = ""
    var danmakuAppSecret: String = ""
    var openSubtitlesAPIKey: String = ""
    var assrtAPIKey: String = ""
    /// Monotonically incremented on any secret/cookie mutation so SwiftUI
    /// views reading Keychain-backed helpers react immediately.
    private(set) var secretsRevision: Int = 0

    // Dynamic home showcase items (populated from TMDB when configured, or clean demo cards)
    var homeBackdropItems: [MediaItem] = []
    var isRefreshingHome: Bool = false
    var doubanHotMovies: [MediaItem] = []
    var doubanHotTV: [MediaItem] = []
    var isRefreshingDoubanHot: Bool = false

    // Shared quick search query handoff
    var pendingSearchQuery: String = ""

    // Session cache of Quark share URLs known to be expired/cancelled/deleted
    var invalidShareURLs: Set<String> = []
    var verifiedShareURLs: Set<String> = []

    static func isDeadShareError(_ message: String) -> Bool {
        let needles = ["分享不存在", "分享地址已失效", "好友已取消", "已取消了分享", "已失效", "链接已失效", "404"]
        return needles.contains { message.contains($0) }
    }

    private let fileURL: URL
    /// Serial queue for encoding + writing state off the main thread.
    /// FIFO order guarantees an older snapshot never overwrites a newer one.
    private let saveQueue = DispatchQueue(label: "com.lightsout.state-save", qos: .utility)
    private var saveTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var suppressAutoSave: Bool = false
    private var pendingICloudSync: Bool = false
    /// Episodes whose playable resolutions were prefetched, keyed by
    /// `"\(episodeID)|\(preferHighest)"` with timestamp for TTL expiry.
    private var prefetchedEpisodes: [String: Date] = [:]

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("LightsOut", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        self.fileURL = dir.appendingPathComponent("state.json")

        let loaded = Self.loadPersistedState(from: fileURL)

        self.settings = loaded.settings
        self.favorites = loaded.favorites
        self.watchHistory = loaded.watchHistory
        self.doubanEntries = loaded.doubanEntries
        self.doubanProfile = loaded.doubanProfile
        self.quarkProfile = loaded.quarkProfile
        self.tempFileIDs = loaded.tempFileIDs
        self.revokedSecretKeys = loaded.revokedSecretKeys

        reloadSecretsFromKeychain()
        seedEditableEndpointsIfNeeded()
        let store = self
        Task {
            await QuarkClient.shared.setCookieRefreshHandler { [weak store] refreshed in
                Task { @MainActor in
                    guard let store, store.hasQuarkCookie else { return }
                    store.saveQuarkCookie(refreshed)
                }
            }
        }

        let currentVersion = AppVersionInfo.currentVersion
        if let lastSeen = settings.lastSeenVersion {
            // Only major/minor releases re-show the guide; patch releases
            // just advance the marker silently.
            if Self.majorMinor(of: lastSeen) != Self.majorMinor(of: currentVersion) {
                onboardingIsUpdateMode = true
                isOnboardingPresented = true
            } else if lastSeen != currentVersion {
                settings.lastSeenVersion = currentVersion
                scheduleSave()
            }
        } else {
            isOnboardingPresented = true
        }

        if settings.iCloudSync.isEnabled {
            Task { [weak self] in
                await self?.syncWithICloud(silent: true)
            }
        }

        // Delayed, once-a-day silent update check. Runs well after launch
        // so it never sits on the startup path; a found update only sets
        // `availableUpdate` for the UI to surface, never a popup.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard let self, !Task.isCancelled else { return }
            let defaults = UserDefaults.standard
            let key = "lastSilentUpdateCheckAt"
            if let last = defaults.object(forKey: key) as? Date,
               Date().timeIntervalSince(last) < 24 * 60 * 60 {
                return
            }
            let succeeded = await self.checkForUpdates(silent: true)
            if succeeded {
                defaults.set(Date(), forKey: key)
            }
        }
    }

    /// "1.4.2" -> "1.4"; unparseable versions compare as themselves.
    private static func majorMinor(of version: String) -> String {
        let parts = version.split(separator: ".")
        guard parts.count >= 2 else { return version }
        return "\(parts[0]).\(parts[1])"
    }

    func markOnboardingSeen() {
        settings.lastSeenVersion = AppVersionInfo.currentVersion
        isOnboardingPresented = false
    }

    func openOnboardingGuide(isUpdate: Bool = false) {
        onboardingIsUpdateMode = isUpdate
        isOnboardingPresented = true
    }

    // Update-prompt restraint: a version the user skipped is never
    // proactively surfaced again, and the banner proactively appears at
    // most once per version. A manual check bypasses both and always
    // opens the release-notes sheet.
    private static let skippedUpdateVersionKey = "skippedUpdateVersion"
    private static let promptedUpdateVersionKey = "promptedUpdateVersion"

    @discardableResult
    func checkForUpdates(silent: Bool = false) async -> Bool {
        guard !isCheckingUpdate else { return false }
        isCheckingUpdate = true
        defer { isCheckingUpdate = false }
        let outcome = await UpdateChecker().checkLatest()
        switch outcome {
        case let .updateAvailable(release):
            let defaults = UserDefaults.standard
            if silent {
                if defaults.string(forKey: Self.skippedUpdateVersionKey) == release.version {
                    // Skipped version: stay completely quiet. A later manual
                    // check re-fetches and shows it again.
                    availableUpdate = nil
                    isUpdateBannerPresented = false
                } else {
                    availableUpdate = release
                    if defaults.string(forKey: Self.promptedUpdateVersionKey) != release.version {
                        defaults.set(release.version, forKey: Self.promptedUpdateVersionKey)
                        isUpdateBannerPresented = true
                    }
                }
            } else {
                availableUpdate = release
                isUpdateBannerPresented = false
                isUpdateNotesPresented = true
            }
            return true
        case let .upToDate(current):
            if !silent {
                showToast("已是最新版本 v\(current)")
            }
            return true
        case .noReleasePublished:
            if !silent {
                showToast("GitHub 仓库尚未发布正式版本")
            }
            return true
        case let .failed(msg):
            if !silent {
                showToast("检查更新失败：\(msg)", isError: true)
            }
            return false
        }
    }

    /// "稍后": hide the banner. The version was already recorded as
    /// prompted, so it will not proactively appear again; the update
    /// stays reachable through a manual check in Settings.
    func dismissUpdateBanner() {
        isUpdateBannerPresented = false
    }

    /// "跳过此版本": never proactively surface this version again.
    /// Manual checks still show it.
    func skipAvailableUpdate() {
        if let version = availableUpdate?.version {
            UserDefaults.standard.set(version, forKey: Self.skippedUpdateVersionKey)
        }
        isUpdateBannerPresented = false
        isUpdateNotesPresented = false
        availableUpdate = nil
    }

    func reloadSecretsFromKeychain() {
        // One cached read instead of seven separate file reads.
        let all = KeychainStore.exportAll()
        hasQuarkCookie = !(all[KeychainStore.Key.quarkCookie.rawValue] ?? "").isEmpty
        hasDoubanCookie = !(all[KeychainStore.Key.doubanCookie.rawValue] ?? "").isEmpty
        tmdbAPIKey = all[KeychainStore.Key.tmdbAPIKey.rawValue] ?? ""
        danmakuAppID = all[KeychainStore.Key.danmakuAppID.rawValue] ?? ""
        danmakuAppSecret = all[KeychainStore.Key.danmakuAppSecret.rawValue] ?? ""
        openSubtitlesAPIKey = all[KeychainStore.Key.openSubtitlesAPIKey.rawValue] ?? ""
        assrtAPIKey = all[KeychainStore.Key.assrtAPIKey.rawValue] ?? ""
        secretsRevision &+= 1
    }

    func saveDoubanCookie(_ cookie: String) {
        let trimmed = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { revokedSecretKeys.removeValue(forKey: KeychainStore.Key.doubanCookie.rawValue) }
        KeychainStore.save(trimmed, for: .doubanCookie)
        hasDoubanCookie = !trimmed.isEmpty
        secretsRevision &+= 1
    }

    var doubanCookie: String? {
        KeychainStore.load(.doubanCookie)
    }

    func clearDoubanSession() {
        revokedSecretKeys[KeychainStore.Key.doubanCookie.rawValue] = Date().timeIntervalSince1970
        KeychainStore.delete(.doubanCookie)
        hasDoubanCookie = false
        doubanProfile = nil
        // Also clear the WebKit login state, otherwise reopening the
        // login sheet would still be signed in and could re-extract
        // the old cookie. AppStore is @MainActor, so this Task
        // inherits the main actor isolation the cleaner requires.
        Task { await WebLoginSessionCleaner.clearWebsiteData(matchingDomain: "douban.com") }
        showToast("已退出豆瓣登录")
    }

    func syncDoubanAll() async {
        guard !isSyncingDouban else { return }
        guard !isMarkingDouban else {
            showToast("正在标记豆瓣，请稍等一下再同步", isError: true, verbatim: true)
            return
        }
        isSyncingDouban = true
        defer { isSyncingDouban = false }
        let service = DoubanService()
        do {
            let outcome = try await service.fetchAllInterests(
                userID: settings.doubanUserID.isEmpty ? nil : settings.doubanUserID,
                cookie: doubanCookie
            )
            doubanEntries = outcome.entries
            doubanProfile = outcome.profile
            if settings.doubanUserID.isEmpty {
                settings.doubanUserID = outcome.profile.userID
            }
            showToast("已同步豆瓣影视：想看 \(outcome.profile.wishCount) · 在看 \(outcome.profile.watchingCount) · 看过 \(outcome.profile.watchedCount)")
        } catch {
            AppLog.failure(.metadata, "豆瓣同步", error)
            showToast(error.localizedDescription, isError: true)
        }
    }

    // MARK: - Douban mark / unmark (writes back to the user's Douban)

    /// The synced entry for an item, matched by numeric subject id so a
    /// hot-list item (`douban-hot-tv-123`) finds its marked entry
    /// (`douban-123`). Falls back to exact id for non-Douban items.
    func doubanEntry(for item: MediaItem) -> DoubanEntry? {
        if let subjectID = DoubanService.extractSubjectID(from: item.id) {
            return doubanEntries.first {
                DoubanService.extractSubjectID(from: $0.item.id) == subjectID
            }
        }
        return doubanEntries.first { $0.id == item.id }
    }

    func markDouban(item: MediaItem, to status: DoubanStatus) async {
        await performDoubanMark(item: item, target: status)
    }

    func markDouban(entry: DoubanEntry, to status: DoubanStatus) async {
        await performDoubanMark(item: entry.item, target: status)
    }

    func unmarkDouban(item: MediaItem) async {
        await performDoubanMark(item: item, target: nil)
    }

    func unmarkDouban(entry: DoubanEntry) async {
        await performDoubanMark(item: entry.item, target: nil)
    }

    /// Warning shown before unmarking, naming the title and spelling out
    /// that the mark also leaves the user's Douban account — plus, when
    /// present, that their rating / short comment likely go with it.
    static func doubanUnmarkWarning(for entry: DoubanEntry) -> String {
        var text = "这会同时把《\(entry.item.title)》从你的豆瓣账号里移除"
            + "（现在是「\(entry.status.displayName)」），不只是删掉关灯里的这一条。"
        var extras: [String] = []
        if let rating = entry.userRating, rating > 0 {
            extras.append("打过 \(String(format: "%.0f", rating)) 分")
        }
        if let comment = entry.comment, !comment.isEmpty {
            extras.append("写过短评")
        }
        if !extras.isEmpty {
            text += "\n\n你给它\(extras.joined(separator: "、"))，"
                + "取消标记后，豆瓣那边的评分和短评很可能也会一起没掉。"
        }
        return text
    }

    /// Strict order, never local-first: gate (numeric id, not syncing /
    /// marking, logged in) → write to Douban → only on acceptance update
    /// the local list and toast → strict verification re-read in the
    /// background. Any write failure leaves local data exactly as it was;
    /// there is no silent local-only delete. The marking lock is held
    /// through verification so sync / another mark cannot race the adopt.
    private func performDoubanMark(item: MediaItem, target: DoubanStatus?) async {
        guard let subjectID = DoubanService.extractSubjectID(from: item.id) else {
            showToast("这条没有豆瓣编号，没法同步标记", isError: true, verbatim: true)
            return
        }
        guard !isSyncingDouban else {
            showToast("正在同步豆瓣，请稍等一下再标记", isError: true, verbatim: true)
            return
        }
        guard !isMarkingDouban else {
            showToast("正在处理上一条豆瓣标记，请稍等一下", isError: true, verbatim: true)
            return
        }
        guard hasDoubanCookie, let cookie = doubanCookie, !cookie.isEmpty else {
            showToast("请先登录豆瓣，再标记", isError: true, verbatim: true)
            return
        }
        let existing = doubanEntry(for: item)
        if let target, existing?.status == target {
            showToast("已经是「\(target.displayName)」了")
            return
        }
        if target == nil, existing == nil {
            showToast("这条还没有豆瓣标记")
            return
        }

        doubanMarkingSubjectIDs.insert(subjectID)
        defer { doubanMarkingSubjectIDs.remove(subjectID) }

        // A synced entry's kind is authoritative (movie vs tv); a hot-list
        // item's kind says the same. Anime / documentary / variety marks
        // sync back as series or movie, so `.series` is the only tv signal.
        let isTV = (existing?.item.kind ?? item.kind) == .series
        let action: DoubanMarkAction = target.map(DoubanMarkAction.mark) ?? .unmark
        let service = DoubanService()
        do {
            try await service.markSubject(
                subjectID: subjectID,
                isTV: isTV,
                action: action,
                cookie: cookie,
                preserve: existing.map {
                    DoubanService.MarkPreservation(
                        userRating: $0.userRating,
                        comment: $0.comment,
                        tags: $0.tags
                    )
                }
            )
        } catch is CancellationError {
            showToast("标记已取消，本地没有改动", isError: true, verbatim: true)
            return
        } catch let error as DoubanError {
            // No AppLog.failure here: a rejection message is server text
            // and must not land in the diagnostic log. The service already
            // logged action + subject id + HTTP status.
            switch error {
            case .incompleteLogin:
                showToast("登录信息不完整，请重新登录豆瓣后再标记", isError: true, verbatim: true)
            case .authExpired:
                showToast("豆瓣登录状态已失效，请重新登录后再标记", isError: true, verbatim: true)
            case .verificationRequired:
                showToast(
                    "豆瓣触发了访问验证，请在登录窗口中手动完成验证后再试（本地没有改动）",
                    isError: true, verbatim: true
                )
            case let .markRejected(message):
                showToast(
                    message.isEmpty ? "豆瓣没接受这次标记，请稍后再试" : "豆瓣没接受这次标记：\(message)",
                    isError: true, verbatim: true
                )
            case .networkFailure:
                showToast("标记失败，网络不通，请稍后再试（本地没有改动）", isError: true, verbatim: true)
            case .missingUserIDOrCookie:
                showToast("请先登录豆瓣，再标记", isError: true, verbatim: true)
            case .invalidSubjectID:
                showToast("这条没有豆瓣编号，没法同步标记", isError: true, verbatim: true)
            case .emptyOrPrivate:
                showToast("标记失败，网络不通，请稍后再试（本地没有改动）", isError: true, verbatim: true)
            }
            return
        } catch {
            showToast("标记失败，网络不通，请稍后再试（本地没有改动）", isError: true, verbatim: true)
            return
        }

        // Douban accepted: now, and only now, mirror it locally.
        doubanEntries = DoubanService.entriesAfterMark(
            doubanEntries,
            item: item,
            subjectID: subjectID,
            target: target,
            markedDateText: Self.doubanMarkedDateText()
        )
        recomputeDoubanProfileCounts()
        if let target {
            showToast("已标为「\(target.displayName)」")
        } else {
            showToast("已取消豆瓣标记")
        }

        await verifyDoubanMark(
            service: service,
            subjectID: subjectID,
            target: target,
            action: action,
            cookie: cookie,
            previous: existing
        )
    }

    /// Strict re-read after an accepted write. Match: adopt server truth
    /// quietly (fresh rating / comment / marked date included). Mismatch:
    /// warn and still adopt server truth. Read failure: keep the local
    /// mirror and ask for a manual sync — never roll back on a guess,
    /// and never let the ordinary sync's keep-old-data-on-failure path
    /// masquerade as a successful verification.
    private func verifyDoubanMark(
        service: DoubanService,
        subjectID: String,
        target: DoubanStatus?,
        action: DoubanMarkAction,
        cookie: String,
        previous: DoubanEntry?
    ) async {
        // Give Douban a beat to make the write visible in the list API.
        do {
            try await Task.sleep(for: .milliseconds(700))
        } catch {
            return // cancelled: stay silent, local mirror already updated
        }
        do {
            let outcome = try await service.fetchAllInterests(
                userID: settings.doubanUserID.isEmpty ? nil : settings.doubanUserID,
                cookie: cookie,
                forVerification: true
            )
            let matches = DoubanService.verificationMatches(
                entries: outcome.entries,
                subjectID: subjectID,
                target: target
            )
            var adoptedProfile = outcome.profile
            if let existing = doubanProfile, existing.userID == adoptedProfile.userID,
               adoptedProfile.nickname == "豆瓣用户 \(adoptedProfile.userID)" {
                // Summary fetch fell back to a placeholder name; keep the
                // nickname / avatar the last full sync learned.
                adoptedProfile.nickname = existing.nickname
                adoptedProfile.avatarURL = adoptedProfile.avatarURL ?? existing.avatarURL
            }
            doubanEntries = outcome.entries
            doubanProfile = adoptedProfile
            if settings.doubanUserID.isEmpty {
                settings.doubanUserID = outcome.profile.userID
            }
            // A status change must not silently eat the existing
            // rating / comment / tags: compare against what we carried
            // over and warn loudly if the server dropped any of it.
            if target != nil, let previous {
                let now = outcome.entries.first {
                    DoubanService.extractSubjectID(from: $0.item.id) == subjectID
                }
                var lost: [String] = []
                if let rating = previous.userRating, rating > 0,
                   (now?.userRating ?? 0) <= 0 { lost.append("评分") }
                if let comment = previous.comment, !comment.isEmpty,
                   (now?.comment ?? "").isEmpty { lost.append("短评") }
                if !previous.tags.isEmpty, (now?.tags ?? []).isEmpty { lost.append("标签") }
                if !lost.isEmpty {
                    AppLog.record(
                        .metadata, .warning,
                        "豆瓣标记后字段丢失 action=\(action.apiValue) subject=\(subjectID)"
                    )
                    showToast(
                        "注意：豆瓣那边的\(lost.joined(separator: "、"))好像被清掉了，请去豆瓣确认一下",
                        isError: true, verbatim: true
                    )
                }
            }
            if !matches {
                AppLog.record(
                    .metadata, .warning,
                    "豆瓣标记校验不一致 action=\(action.apiValue) subject=\(subjectID)"
                )
                showToast(
                    "豆瓣那边的状态和刚才不一样，已按豆瓣那边刷新",
                    isError: true, verbatim: true
                )
            }
        } catch is CancellationError {
            return // cancelled verification is not a network failure
        } catch {
            AppLog.record(
                .metadata, .warning,
                "豆瓣标记校验未完成 action=\(action.apiValue) subject=\(subjectID)"
            )
            showToast(
                "已提交给豆瓣，但没确认成功，请点「同步豆瓣」看一下",
                isError: true, verbatim: true
            )
        }
    }

    private func recomputeDoubanProfileCounts() {
        guard var profile = doubanProfile else { return }
        profile.wishCount = doubanEntries.filter { $0.status == .wish }.count
        profile.watchingCount = doubanEntries.filter { $0.status == .watching }.count
        profile.watchedCount = doubanEntries.filter { $0.status == .watched }.count
        doubanProfile = profile
    }

    /// Server `create_time` shape ("2026-10-01 22:00:00") so a freshly
    /// inserted entry sorts as most recent until verification replaces it.
    private static func doubanMarkedDateText() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: Date())
    }

    func saveQuarkCookie(_ cookie: String) {
        let trimmed = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { revokedSecretKeys.removeValue(forKey: KeychainStore.Key.quarkCookie.rawValue) }
        KeychainStore.save(trimmed, for: .quarkCookie)
        hasQuarkCookie = !trimmed.isEmpty
        prefetchedEpisodes.removeAll()
        secretsRevision &+= 1
    }

    func hasCookie(for provider: CloudDriveProvider) -> Bool {
        _ = secretsRevision
        if provider == .quark { return hasQuarkCookie }
        return !(KeychainStore.loadRaw(forKey: "drive_cookie_\(provider.rawValue)") ?? "").isEmpty
    }

    func saveDriveCookie(_ cookie: String, for provider: CloudDriveProvider) {
        if provider == .quark {
            saveQuarkCookie(cookie)
        } else {
            let trimmedDrive = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedDrive.isEmpty {
                revokedSecretKeys.removeValue(forKey: "drive_cookie_\(provider.rawValue)")
            }
            KeychainStore.saveRaw(trimmedDrive, forKey: "drive_cookie_\(provider.rawValue)")
            secretsRevision &+= 1
        }
    }

    func clearDriveSession(for provider: CloudDriveProvider) {
        if provider == .quark {
            clearQuarkSession()
        } else {
            revokedSecretKeys["drive_cookie_\(provider.rawValue)"] = Date().timeIntervalSince1970
            KeychainStore.saveRaw("", forKey: "drive_cookie_\(provider.rawValue)")
            secretsRevision &+= 1
            // Clear the WebKit login state for this drive's domain too
            // (baidu.com / alipan.com / uc.cn / 115.com / 123pan.com),
            // so reopening the login sheet is not still signed in.
            // `.other` has an empty cookieDomain and the cleaner no-ops.
            let domain = provider.cookieDomain
            Task { await WebLoginSessionCleaner.clearWebsiteData(matchingDomain: domain) }
            showToast("已退出\(provider.fullName)登录")
        }
    }

    func clearQuarkSession() {
        revokedSecretKeys[KeychainStore.Key.quarkCookie.rawValue] = Date().timeIntervalSince1970
        KeychainStore.delete(.quarkCookie)
        hasQuarkCookie = false
        quarkProfile = nil
        prefetchedEpisodes.removeAll()
        invalidShareURLs.removeAll()
        verifiedShareURLs.removeAll()
        secretsRevision &+= 1
        Task {
            await QuarkClient.shared.clearAllResolutionCache()
            await WebLoginSessionCleaner.clearWebsiteData(matchingDomain: CloudDriveProvider.quark.cookieDomain)
        }
        showToast("已退出网盘登录")
    }

    func saveTMDBKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        KeychainStore.save(trimmed, for: .tmdbAPIKey)
        tmdbAPIKey = trimmed
        secretsRevision &+= 1
    }

    func saveDanmakuCredentials(appID: String, appSecret: String) {
        let id = appID.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = appSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        KeychainStore.batchUpdate([
            KeychainStore.Key.danmakuAppID.rawValue: id,
            KeychainStore.Key.danmakuAppSecret.rawValue: secret
        ])
        danmakuAppID = id
        danmakuAppSecret = secret
        secretsRevision &+= 1
    }

    func saveSubtitleKeys(openSubtitles: String, assrt: String) {
        let osKey = openSubtitles.trimmingCharacters(in: .whitespacesAndNewlines)
        let assrtKey = assrt.trimmingCharacters(in: .whitespacesAndNewlines)
        KeychainStore.batchUpdate([
            KeychainStore.Key.openSubtitlesAPIKey.rawValue: osKey,
            KeychainStore.Key.assrtAPIKey.rawValue: assrtKey
        ])
        openSubtitlesAPIKey = osKey
        assrtAPIKey = assrtKey
        secretsRevision &+= 1
    }

    func endpointSecret(for id: UUID, field: String = "key") -> String {
        _ = secretsRevision
        return KeychainStore.loadRaw(forKey: "ep_\(id.uuidString)_\(field)") ?? ""
    }

    func saveEndpointSecret(_ value: String, for id: UUID, field: String = "key") {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        KeychainStore.saveRaw(trimmed, forKey: "ep_\(id.uuidString)_\(field)")
        secretsRevision &+= 1
    }

    func deleteEndpointSecrets(for id: UUID) {
        KeychainStore.batchUpdate([
            "ep_\(id.uuidString)_key": "",
            "ep_\(id.uuidString)_appID": "",
            "ep_\(id.uuidString)_appSecret": ""
        ])
        secretsRevision &+= 1
    }

    /// Resolves active TMDB-compatible credentials from editable endpoint list (with legacy fallback).
    func activeMetadataCredential() -> (apiKey: String, proxyURL: String) {
        if let active = settings.metadataEndpoints.first(where: \.isEnabled) {
            let key = endpointSecret(for: active.id, field: "key")
            return (key.isEmpty ? tmdbAPIKey : key, active.baseURL)
        }
        return (tmdbAPIKey, settings.metadataProxyURL)
    }

    /// Resolves all enabled danmaku endpoints in order (for automatic fallback & multi-source search).
    func activeDanmakuCredentials() -> [(name: String, serverURL: String, appID: String, appSecret: String)] {
        var list: [(name: String, serverURL: String, appID: String, appSecret: String)] = []
        for ep in settings.danmaku.endpoints where ep.isEnabled {
            let url = ep.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if !url.isEmpty {
                list.append((
                    ep.name,
                    url,
                    endpointSecret(for: ep.id, field: "appID"),
                    endpointSecret(for: ep.id, field: "appSecret")
                ))
            }
        }
        if list.isEmpty, let legacy = activeDanmakuCredential() {
            list.append(("弹幕接口", legacy.serverURL, legacy.appID, legacy.appSecret))
        }
        return list
    }

    /// Resolves active danmaku server & optional credentials from editable endpoint list.
    func activeDanmakuCredential() -> (serverURL: String, appID: String, appSecret: String)? {
        if let active = settings.danmaku.endpoints.first(where: \.isEnabled) {
            let url = active.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if !url.isEmpty {
                return (
                    url,
                    endpointSecret(for: active.id, field: "appID"),
                    endpointSecret(for: active.id, field: "appSecret")
                )
            }
        }
        let legacyURL = settings.danmaku.serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !legacyURL.isEmpty && legacyURL != "https://api.dandanplay.net" {
            return (legacyURL, danmakuAppID, danmakuAppSecret)
        }
        if !legacyURL.isEmpty && !danmakuAppID.isEmpty && !danmakuAppSecret.isEmpty {
            return (legacyURL, danmakuAppID, danmakuAppSecret)
        }
        return nil
    }

    /// Resolves active subtitle endpoint credentials from editable list (with legacy fallback).
    func activeSubtitleCredentials() -> (config: SubtitleConfig, openSubtitlesKey: String, assrtKey: String) {
        var resolvedConfig = settings.subtitle
        var osKey = openSubtitlesAPIKey
        var assrtKey = assrtAPIKey
        let enabled = settings.subtitle.endpoints.filter(\.isEnabled)
        if !settings.subtitle.endpoints.isEmpty {
            osKey = ""
            assrtKey = ""
            for ep in enabled {
                let secret = endpointSecret(for: ep.id, field: "key")
                if ep.kind == "assrt" {
                    resolvedConfig.assrtBaseURL = ep.baseURL
                    assrtKey = secret.isEmpty ? assrtAPIKey : secret
                } else {
                    resolvedConfig.openSubtitlesBaseURL = ep.baseURL
                    osKey = secret.isEmpty ? openSubtitlesAPIKey : secret
                }
            }
        }
        return (resolvedConfig, osKey, assrtKey)
    }

    func hasMissingSecret(for endpoint: CustomEndpointConfig) -> Bool {
        guard endpoint.isEnabled else { return false }
        let key = endpointSecret(for: endpoint.id, field: "key")
        switch endpoint.kind.lowercased() {
        case "tmdb":
            return key.isEmpty && tmdbAPIKey.isEmpty
        case "assrt":
            return key.isEmpty && assrtAPIKey.isEmpty
        case "opensubtitles":
            return key.isEmpty && openSubtitlesAPIKey.isEmpty
        default:
            return false
        }
    }

    private func missingEndpointSecretNames() -> [String] {
        let all = settings.metadataEndpoints + settings.subtitle.endpoints
        return all.filter { hasMissingSecret(for: $0) }.map(\.name)
    }

    func applyConfigBackup(state: PersistedState, secrets: [String: String]) {
        batchMutate {
            settings = state.settings
            favorites = state.favorites
            watchHistory = state.watchHistory
            doubanEntries = state.doubanEntries
            doubanProfile = state.doubanProfile
            quarkProfile = state.quarkProfile
            tempFileIDs = state.tempFileIDs
            if !secrets.isEmpty {
                KeychainStore.importAll(secrets)
                reloadSecretsFromKeychain()
            }
            seedEditableEndpointsIfNeeded()
        }
        AccentThemeStore.shared.current = settings.accentTheme
    }

    private func seedEditableEndpointsIfNeeded() {
        // Migrate existing TMDB config once so nothing the user entered is lost
        if settings.metadataEndpoints.isEmpty && !tmdbAPIKey.isEmpty {
            let ep = CustomEndpointConfig(
                name: "TMDB 接口",
                baseURL: settings.metadataProxyURL.isEmpty ? "https://api.themoviedb.org/3" : settings.metadataProxyURL,
                kind: "tmdb",
                isEnabled: settings.metadataMode == .tmdb
            )
            saveEndpointSecret(tmdbAPIKey, for: ep.id, field: "key")
            settings.metadataEndpoints.append(ep)
        }
        // Migrate existing subtitle keys once if present
        if settings.subtitle.endpoints.isEmpty {
            if !openSubtitlesAPIKey.isEmpty {
                let ep = CustomEndpointConfig(name: "OpenSubtitles", baseURL: settings.subtitle.openSubtitlesBaseURL, kind: "opensubtitles")
                saveEndpointSecret(openSubtitlesAPIKey, for: ep.id, field: "key")
                settings.subtitle.endpoints.append(ep)
            }
            if !assrtAPIKey.isEmpty {
                let ep = CustomEndpointConfig(name: "射手网", baseURL: settings.subtitle.assrtBaseURL, kind: "assrt")
                saveEndpointSecret(assrtAPIKey, for: ep.id, field: "key")
                settings.subtitle.endpoints.append(ep)
            }
        }
        // Clear old unconfigured hardcoded default danmaku URL so users never hit confusing auth failures
        if settings.danmaku.endpoints.isEmpty
            && settings.danmaku.serverURL == "https://api.dandanplay.net"
            && danmakuAppID.isEmpty {
            settings.danmaku.serverURL = ""
        }
    }

    var quarkCookie: String? {
        KeychainStore.load(.quarkCookie)
    }

    // MARK: - Favorites & History

    func isFavorite(_ item: MediaItem) -> Bool {
        favorites.contains { $0.id == item.id }
    }

    func toggleFavorite(_ item: MediaItem) {
        if let idx = favorites.firstIndex(where: { $0.id == item.id }) {
            favorites.remove(at: idx)
            showToast("已取消收藏")
        } else {
            favorites.insert(item, at: 0)
            showToast("已加入追剧")
        }
    }

    func recordProgress(
        item: MediaItem,
        sourceLineID: String?,
        episode: MediaEpisode?,
        positionSeconds: Double,
        durationSeconds: Double
    ) {
        // Preserve already-scraped artwork/metadata stored in watchHistory or
        // favorites when the player's value copy `session.item` lacked it.
        var mergedItem = item
        // Consult BOTH stored copies field by field: history may lack a
        // poster the favourite has (or vice versa), and background
        // scraping during playback updates the stored copies, so a
        // stored non-empty artwork/metadata field wins over the
        // session copy's possibly stale one for poster/backdrop.
        let storedCopies = [
            watchHistory.first(where: { $0.id == item.id })?.item,
            favorites.first(where: { $0.id == item.id })
        ].compactMap { $0 }
        for existing in storedCopies {
            if let stored = existing.posterURL, !stored.isEmpty { mergedItem.posterURL = stored }
            if let stored = existing.backdropURL, !stored.isEmpty { mergedItem.backdropURL = stored }
            if mergedItem.rating == nil { mergedItem.rating = existing.rating }
            if mergedItem.year == nil { mergedItem.year = existing.year }
            if mergedItem.tmdbID == nil { mergedItem.tmdbID = existing.tmdbID }
            if mergedItem.genres.isEmpty { mergedItem.genres = existing.genres }
            if mergedItem.overview.isEmpty || mergedItem.overview.contains("自动匹配海报") {
                if !existing.overview.isEmpty { mergedItem.overview = existing.overview }
            }
            if existing.isDemo == false { mergedItem.isDemo = false }
        }

        let record = WatchRecord(
            id: mergedItem.id,
            item: mergedItem,
            episodeID: episode?.id,
            episodeTitle: episode?.title,
            sourceLineID: sourceLineID,
            positionSeconds: positionSeconds,
            durationSeconds: durationSeconds,
            lastWatchedAt: Date()
        )
        var updatedHistory = watchHistory.filter { $0.id != mergedItem.id }
        updatedHistory.insert(record, at: 0)
        if updatedHistory.count > 100 {
            updatedHistory.removeLast(updatedHistory.count - 100)
        }
        watchHistory = updatedHistory

        maybePrefetchNextEpisode(
            item: mergedItem,
            sourceLineID: sourceLineID,
            episode: episode,
            positionSeconds: positionSeconds,
            durationSeconds: durationSeconds
        )
    }

    /// Near the end of an episode, warm the next episode's playable
    /// resolutions in QuarkClient's cache so auto-advance / manual next
    /// starts instantly instead of waiting on two API round-trips.
    private func maybePrefetchNextEpisode(
        item: MediaItem,
        sourceLineID: String?,
        episode: MediaEpisode?,
        positionSeconds: Double,
        durationSeconds: Double
    ) {
        guard durationSeconds > 0,
              positionSeconds / durationSeconds >= 0.5,
              durationSeconds - positionSeconds <= 8 * 60,
              let episode,
              let line = item.sourceLines.first(where: { $0.id == sourceLineID })
                ?? item.sourceLines.first(where: { $0.episodes.contains(where: { $0.id == episode.id }) }),
              line.provider == .quark
        else { return }

        // Match PlayerOverlayView's array-order advance first, falling back to index + 1.
        let next: MediaEpisode?
        if let currentPos = line.episodes.firstIndex(where: { $0.id == episode.id }),
           currentPos + 1 < line.episodes.count {
            next = line.episodes[currentPos + 1]
        } else {
            next = line.episodes.first(where: { $0.index == episode.index + 1 })
        }

        let preferHighest = settings.preferHighestQuality
        guard let next,
              let fileID = next.fileId, !fileID.isEmpty,
              next.shareFidToken == nil,
              let cookie = quarkCookie, !cookie.isEmpty
        else { return }

        let now = Date()
        let cacheKey = "\(next.id)|\(preferHighest)"
        if let lastWarm = prefetchedEpisodes[cacheKey], now.timeIntervalSince(lastWarm) < 9 * 60 {
            return
        }
        if prefetchedEpisodes.count > 64 {
            prefetchedEpisodes = prefetchedEpisodes.filter { now.timeIntervalSince($0.value) < 9 * 60 }
        }
        prefetchedEpisodes[cacheKey] = now
        Task {
            let warmed = await QuarkClient.shared.prefetchPlayableResolutions(
                fileID: fileID,
                preferHighest: preferHighest,
                cookie: cookie
            )
            if !warmed {
                prefetchedEpisodes.removeValue(forKey: cacheKey)
            }
        }
    }

    func historyRecord(for itemID: String) -> WatchRecord? {
        watchHistory.first(where: { $0.id == itemID })
    }

    /// At >=95% watched, or with under a minute left, the title counts as
    /// finished: resuming into the credits is never what the user wants.
    static func isFinished(positionSeconds: Double, durationSeconds: Double) -> Bool {
        guard durationSeconds > 0, positionSeconds > 5 else { return false }
        return positionSeconds / durationSeconds >= 0.95
            || durationSeconds - positionSeconds < 60
    }

    func resumePosition(for itemID: String, episodeID: String?) -> Double {
        guard let record = historyRecord(for: itemID) else { return 0 }
        if let episodeID, let savedEp = record.episodeID {
            if savedEp != episodeID { return 0 }
        } else if (episodeID != nil) != (record.episodeID != nil) {
            return 0
        }
        if Self.isFinished(positionSeconds: record.positionSeconds, durationSeconds: record.durationSeconds) {
            return 0
        }
        return record.positionSeconds > 5 ? record.positionSeconds : 0
    }

    /// Cross-line resume: episode ids differ between source lines, so fall
    /// back to matching by episode index (recovered from the saved item's
    /// own episode list, or parsed from the saved episode title).
    func resumePosition(for itemID: String, episode: MediaEpisode) -> Double {
        guard let record = historyRecord(for: itemID) else { return 0 }
        let exact = record.episodeID == episode.id
        let epNumber = Self.episodeNumber(in: episode.title) ?? episode.index
        let sameIndex = Self.savedEpisodeIndex(in: record).map { $0 == epNumber || $0 == episode.index } ?? false
        guard exact || sameIndex else { return 0 }
        if Self.isFinished(positionSeconds: record.positionSeconds, durationSeconds: record.durationSeconds) {
            return 0
        }
        return record.positionSeconds > 5 ? record.positionSeconds : 0
    }

    static func savedEpisodeIndex(in record: WatchRecord) -> Int? {
        if let parsed = record.episodeTitle.flatMap(episodeNumber(in:)) {
            return parsed
        }
        if let episodeID = record.episodeID {
            for line in record.item.sourceLines {
                if let ep = line.episodes.first(where: { $0.id == episodeID }) {
                    return episodeNumber(in: ep.title) ?? ep.index
                }
            }
        }
        return nil
    }

    /// Extracts N from titles like "第12集", "S01E12", "三体_EP12", "E12" or "12".
    static func episodeNumber(in title: String) -> Int? {
        let patterns = [
            #"第\s*(\d{1,4})\s*[集话話期回]"#,
            #"(?i)S\d{1,2}\s*E(\d{1,4})(?:$|[^0-9])"#,
            #"(?i)(?:^|[^A-Za-z0-9])EP?(\d{1,4})(?:$|[^0-9])"#,
            #"^\s*(\d{1,4})\s*$"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(title.startIndex..., in: title)
            if let match = regex.firstMatch(in: title, range: range),
               match.numberOfRanges > 1,
               let numberRange = Range(match.range(at: 1), in: title),
               let value = Int(title[numberRange]), value > 0, !(1900...2099).contains(value) {
                return value
            }
        }
        return nil
    }

    func removeHistory(id: String) {
        watchHistory.removeAll { $0.id == id }
    }

    /// Writes scraped artwork and metadata back into every stored copy of an
    /// item (watch history & favorites) so Home "继续观看" stays in sync.
    func applyMetadata(_ match: MetadataMatch, to itemID: String) {
        if let idx = watchHistory.firstIndex(where: { $0.id == itemID }) {
            var updated = watchHistory[idx].item
            updated.posterURL = match.posterURL ?? updated.posterURL
            updated.backdropURL = match.backdropURL ?? updated.backdropURL
            updated.rating = match.rating ?? updated.rating
            updated.year = match.year ?? updated.year
            updated.overview = match.overview ?? updated.overview
            updated.tmdbID = match.tmdbID ?? updated.tmdbID
            // Merge, never replace: scraped (often English) genres must
            // not erase the Chinese genre tags the type filter keys on.
            for genre in match.genres where !updated.genres.contains(genre) {
                updated.genres.append(genre)
            }
            updated.isDemo = false
            watchHistory[idx].item = updated
        }
        if let idx = favorites.firstIndex(where: { $0.id == itemID }) {
            var updated = favorites[idx]
            updated.posterURL = match.posterURL ?? updated.posterURL
            updated.backdropURL = match.backdropURL ?? updated.backdropURL
            updated.rating = match.rating ?? updated.rating
            updated.year = match.year ?? updated.year
            updated.overview = match.overview ?? updated.overview
            updated.tmdbID = match.tmdbID ?? updated.tmdbID
            // Merge, never replace: scraped (often English) genres must
            // not erase the Chinese genre tags the type filter keys on.
            for genre in match.genres where !updated.genres.contains(genre) {
                updated.genres.append(genre)
            }
            updated.isDemo = false
            favorites[idx] = updated
        }
    }

    func clearHistory() {
        watchHistory.removeAll()
        showToast("已清空观看历史")
    }

    func addRecentSearch(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var updated = settings.recentSearches.filter { $0 != trimmed }
        updated.insert(trimmed, at: 0)
        if updated.count > 12 {
            updated.removeLast(updated.count - 12)
        }
        settings.recentSearches = updated
    }

    /// `verbatim` keeps an already-plain-Chinese error message exact
    /// (Douban mark results), instead of running it through the generic
    /// English-error mapper, which would rewrite e.g. a server message
    /// that happens to contain "403".
    func showToast(_ message: String, isError: Bool = false, verbatim: Bool = false) {
        toastTask?.cancel()
        let display = isError && !verbatim ? Self.friendlyErrorMessage(message) : message
        toastMessage = ToastItem(message: display, isError: isError)
        // Errors stay ~5s so they can actually be read; success is brief.
        let seconds = isError ? 5.0 : 2.6
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }

    /// Maps raw URLError / AVFoundation English messages to plain Chinese,
    /// keeping the original text appended for troubleshooting. Messages
    /// that are already Chinese (no known English signature) pass through.
    static func friendlyErrorMessage(_ raw: String) -> String {
        let lower = raw.lowercased()
        let mapped: String?
        if lower.contains("not connected to the internet")
            || lower.contains("network connection was lost")
            || lower.contains("could not connect")
            || lower.contains("cannot find host")
            || lower.contains("dns") {
            mapped = "网络连接失败，请检查网络或代理后重试"
        } else if lower.contains("timed out") || lower.contains("timeout") {
            mapped = "请求超时，源站响应太慢，请稍后重试"
        } else if lower.contains("401") || lower.contains("403")
            || lower.contains("unauthorized") || lower.contains("forbidden")
            || lower.contains("cookie") || lower.contains("token")
            || lower.contains("login") || lower.contains("sign in") {
            mapped = "登录可能已过期或源站拒绝了请求，请重新登录后重试"
        } else if lower.contains("avfoundation") || lower.contains("core media")
            || lower.contains("cannot open") || lower.contains("unsupported")
            || lower.contains("codec") || lower.contains("-118")
            || lower.contains("-126") {
            mapped = "这个视频格式暂时无法播放，可换一条线路或用第三方播放器打开"
        } else if lower.contains("429") || lower.contains("too many requests") {
            mapped = "请求太频繁被源站限流，请稍等一会儿再试"
        } else if lower.contains("500") || lower.contains("502")
            || lower.contains("503") || lower.contains("server error") {
            mapped = "源站服务暂时不可用，请稍后重试"
        } else {
            mapped = nil
        }
        guard let mapped else { return raw }
        // Already-Chinese messages that merely mention e.g. HTTP 403 keep
        // their wording; only append the original when it adds detail.
        if raw.contains(mapped) { return raw }
        return "\(mapped)（原文：\(raw)）"
    }

    func trackTempFileIDs(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        var set = Set(tempFileIDs)
        for id in ids { set.insert(id) }
        tempFileIDs = Array(set)
    }

    // MARK: - Persistence

    private func scheduleSave() {
        guard !suppressAutoSave else { return }
        saveTask?.cancel()
        let snapshot = currentSnapshot()
        let targetURL = fileURL
        let queue = saveQueue
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            // Encode + write off the main thread. The serial queue keeps
            // saves in order; cancelling only drops a superseded snapshot
            // that has not been enqueued yet, never the latest one.
            queue.async {
                Self.writeStateSnapshot(snapshot, to: targetURL)
            }
        }
    }

    private func enqueueImmediateAsyncSave() {
        saveTask?.cancel()
        let snapshot = currentSnapshot()
        let targetURL = fileURL
        saveQueue.async {
            Self.writeStateSnapshot(snapshot, to: targetURL)
        }
    }

    private func currentSnapshot() -> PersistedState {
        PersistedState(
            settings: settings,
            favorites: favorites,
            watchHistory: watchHistory,
            doubanEntries: doubanEntries,
            doubanProfile: doubanProfile,
            quarkProfile: quarkProfile,
            tempFileIDs: tempFileIDs,
            revokedSecretKeys: revokedSecretKeys
        )
    }

    private func batchMutate(_ block: () -> Void) {
        let previous = suppressAutoSave
        suppressAutoSave = true
        block()
        suppressAutoSave = previous
        if !previous {
            enqueueImmediateAsyncSave()
        }
    }

    /// Moves an undecodable file aside as `<name>.corrupt-<timestamp>` so a
    /// later save can never silently overwrite the only copy of the data.
    private nonisolated static func preserveCorruptFile(at url: URL) {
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
        AppLog.record(.general, .error, "无法解码的数据文件已保留为 \(destination.lastPathComponent)")
    }

    /// Loads state, recovering from `state.json.bak` when the main file is
    /// missing or undecodable (the corrupt original is preserved, never
    /// silently overwritten by defaults).
    private nonisolated static func loadPersistedState(from fileURL: URL) -> PersistedState {
        let fm = FileManager.default
        let backupURL = fileURL.appendingPathExtension("bak")
        func decode(_ url: URL) -> PersistedState? {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(PersistedState.self, from: data)
        }
        if fm.fileExists(atPath: fileURL.path) {
            if let decoded = decode(fileURL) {
                return decoded
            }
            preserveCorruptFile(at: fileURL)
            if let backup = decode(backupURL) {
                AppLog.record(.general, .warning, "主数据文件损坏，已从 .bak 备份恢复")
                try? fm.copyItem(at: backupURL, to: fileURL)
                return backup
            }
            AppLog.record(.general, .error, "主数据文件与 .bak 备份均无法解码，以默认状态启动（损坏原件已保留）")
            return PersistedState()
        }
        if let backup = decode(backupURL) {
            AppLog.record(.general, .warning, "主数据文件缺失，已从 .bak 备份恢复")
            try? fm.copyItem(at: backupURL, to: fileURL)
            return backup
        }
        return PersistedState()
    }

    /// Encodes and atomically writes a snapshot, keeping the previous
    /// version as `state.json.bak`. Must only run on `saveQueue`
    /// (or via `saveQueue.sync`) so writes stay serialized and ordered.
    private nonisolated static func writeStateSnapshot(_ snapshot: PersistedState, to fileURL: URL) {
        let data: Data
        do {
            data = try JSONEncoder().encode(snapshot)
        } catch {
            AppLog.failure(.general, "编码本地数据", error)
            return
        }
        let fm = FileManager.default
        let backupURL = fileURL.appendingPathExtension("bak")
        // Atomically rotate the previous good file to .bak via a temp copy so
        // a crash between remove and copy can never destroy .bak.
        if fm.fileExists(atPath: fileURL.path),
           let existingData = try? Data(contentsOf: fileURL),
           (try? JSONDecoder().decode(PersistedState.self, from: existingData)) != nil {
            let bakTemp = fileURL.deletingLastPathComponent()
                .appendingPathComponent("state.json.bak.tmp-\(UUID().uuidString)")
            if (try? existingData.write(to: bakTemp, options: .atomic)) != nil {
                if fm.fileExists(atPath: backupURL.path) {
                    _ = try? fm.replaceItemAt(backupURL, withItemAt: bakTemp)
                } else {
                    try? fm.moveItem(at: bakTemp, to: backupURL)
                }
            }
        }
        do {
            try data.write(to: fileURL, options: .atomic)
            // Guarantee a backup exists even after the very first write.
            if !fm.fileExists(atPath: backupURL.path) {
                try? fm.copyItem(at: fileURL, to: backupURL)
            }
        } catch {
            AppLog.failure(.general, "保存本地数据", error)
        }
    }

    func peekICloudBackup() async throws -> ICloudBackupSummary {
        try await ICloudSyncService().peekAsync(config: settings.iCloudSync)
    }

    func syncWithICloud(silent: Bool = false) async {
        if isSyncingICloud {
            if !silent { pendingICloudSync = true }
            return
        }
        isSyncingICloud = true
        defer {
            isSyncingICloud = false
            if pendingICloudSync {
                pendingICloudSync = false
                Task { [weak self] in
                    await self?.syncWithICloud(silent: false)
                }
            }
        }

        let initialConfig = settings.iCloudSync
        let service = ICloudSyncService()

        do {
            // 1. Pull remote envelope off-main without blocking Swift's cooperative pool.
            let pulled = try await service.pullIfPresentAsync(config: initialConfig)
            let remote = pulled.envelope
            let folder = pulled.folderURL

            // 2. Merge synchronously on @MainActor against the CURRENT live state
            //    so any edits made while iCloud was downloading are never clobbered.
            let liveConfig = settings.iCloudSync
            let liveLocal = currentSnapshot()
            let localSecrets = liveConfig.includeSecrets ? KeychainStore.exportAll() : [:]
            let now = Date()

            var mergedState = liveLocal
            var cloudSecrets: [String: String]? = remote?.secrets
            var secretsToImport: [String: String]?

            if let remote {
                let mergeResult = ICloudSyncService.mergeWithSecretRemap(
                    local: liveLocal,
                    remote: remote.state
                )
                mergedState = mergeResult.state
                if liveConfig.includeSecrets {
                    let combined = ICloudSyncService.combineSecrets(
                        localSecrets: localSecrets,
                        remoteSecrets: remote.secrets ?? [:],
                        remap: mergeResult.remoteToLocalSecretKey,
                        revoked: Set(mergedState.revokedSecretKeys.keys)
                    )
                    cloudSecrets = combined.isEmpty ? nil : combined
                    secretsToImport = combined.isEmpty ? nil : combined
                } else {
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
                }
            } else if liveConfig.includeSecrets {
                let nonEmptyLocal = localSecrets.filter { !$0.value.isEmpty }
                cloudSecrets = nonEmptyLocal.isEmpty ? nil : nonEmptyLocal
                secretsToImport = nonEmptyLocal.isEmpty ? nil : nonEmptyLocal
            }

            mergedState.settings.iCloudSync = liveConfig
            mergedState.settings.iCloudSync.lastSyncedAt = now
            mergedState.settings.iCloudSync.lastStatus = "同步成功"

            let envelopeToWrite = ICloudSyncEnvelope(
                updatedAt: now,
                // Envelope copy only: with secret sync off, embedded
                // credential fields (search-source authToken) must not
                // upload inside `state`. Local mergedState keeps them.
                state: ICloudSyncService.stateForEnvelope(mergedState, includeSecrets: liveConfig.includeSecrets),
                secrets: cloudSecrets
            )

            // 3. Apply locally in one batched mutation before writing out to iCloud.
            batchMutate {
                settings = mergedState.settings
                favorites = mergedState.favorites
                watchHistory = mergedState.watchHistory
                doubanEntries = mergedState.doubanEntries
                doubanProfile = mergedState.doubanProfile
                tempFileIDs = mergedState.tempFileIDs
                revokedSecretKeys = mergedState.revokedSecretKeys
                if let mergedQuark = mergedState.quarkProfile {
                    quarkProfile = mergedQuark
                }
                if let mergedSecrets = secretsToImport, liveConfig.includeSecrets {
                    KeychainStore.importAll(mergedSecrets)
                    reloadSecretsFromKeychain()
                    seedEditableEndpointsIfNeeded()
                }
            }

            // 4. Write merged envelope back to iCloud Drive off-main.
            try await service.writeEnvelopeAsync(envelopeToWrite, toFolder: folder)

            if !silent {
                let missing = missingEndpointSecretNames()
                if !missing.isEmpty && !liveConfig.includeSecrets {
                    showToast("已同步，但「\(missing.joined(separator: "、"))」缺少密钥（可开启「同步登录凭证与密钥」）", isError: true)
                } else {
                    showToast("iCloud 数据同步完成")
                }
            }
        } catch {
            AppLog.failure(.sync, "iCloud 同步", error)
            settings.iCloudSync.lastStatus = "失败"
            if !silent {
                showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func pushToICloud() async {
        guard !isSyncingICloud else { return }
        isSyncingICloud = true
        defer { isSyncingICloud = false }

        let config = settings.iCloudSync
        let localSnapshot = currentSnapshot()
        let localSecrets = config.includeSecrets ? KeychainStore.exportAll() : [:]

        do {
            let outcome = try await ICloudSyncService().pushAsync(
                localState: localSnapshot,
                localSecrets: localSecrets,
                config: config
            )
            batchMutate {
                settings.iCloudSync.lastSyncedAt = outcome.syncedAt
                settings.iCloudSync.lastStatus = "已同步到 iCloud"
            }
            if config.includeSecrets {
                showToast("已同步到 iCloud 云盘（含 \(outcome.storedSecretCount) 项密钥与凭证）")
            } else {
                showToast("已同步到 iCloud 云盘（未上传本机密钥）")
            }
        } catch {
            AppLog.failure(.sync, "同步到 iCloud", error)
            settings.iCloudSync.lastStatus = "失败"
            showToast(error.localizedDescription, isError: true)
        }
    }

    func restoreFromICloud(includeSecrets overrideIncludeSecrets: Bool? = nil) async {
        guard !isSyncingICloud else { return }
        isSyncingICloud = true
        defer { isSyncingICloud = false }

        let config = settings.iCloudSync
        do {
            let outcome = try await ICloudSyncService().pullAsync(config: config)

            let shouldRestoreSecrets = overrideIncludeSecrets ?? config.includeSecrets
            let prevICloud = settings.iCloudSync
            var restoredSecretCount = 0

            batchMutate {
                settings = outcome.remoteState.settings
                settings.iCloudSync.isEnabled = prevICloud.isEnabled
                settings.iCloudSync.includeSecrets = shouldRestoreSecrets ? true : prevICloud.includeSecrets
                settings.iCloudSync.customFolderPath = prevICloud.customFolderPath
                settings.iCloudSync.lastSyncedAt = Date()
                settings.iCloudSync.lastStatus = "已从 iCloud 恢复"
                favorites = outcome.remoteState.favorites
                watchHistory = outcome.remoteState.watchHistory
                doubanEntries = outcome.remoteState.doubanEntries
                revokedSecretKeys = ICloudSyncService.mergeRevoked(
                    revokedSecretKeys, outcome.remoteState.revokedSecretKeys
                )
                doubanProfile = revokedSecretKeys[KeychainStore.Key.doubanCookie.rawValue] == nil
                    ? outcome.remoteState.doubanProfile : nil
                tempFileIDs = outcome.remoteState.tempFileIDs
                if let remoteQuark = outcome.remoteState.quarkProfile,
                   revokedSecretKeys[KeychainStore.Key.quarkCookie.rawValue] == nil {
                    quarkProfile = remoteQuark
                }
                if shouldRestoreSecrets, let remoteSecrets = outcome.remoteSecrets {
                    let allowed = remoteSecrets.filter { revokedSecretKeys[$0.key] == nil }
                    restoredSecretCount = allowed.values.filter { !$0.isEmpty }.count
                    KeychainStore.importAll(allowed)
                    reloadSecretsFromKeychain()
                    seedEditableEndpointsIfNeeded()
                }
            }

            let timeText = outcome.updatedAt.formatted(date: .abbreviated, time: .shortened)
            let missing = missingEndpointSecretNames()
            if restoredSecretCount == 0 && !missing.isEmpty {
                showToast("已恢复配置（\(timeText)），但备份未含密钥：「\(missing.joined(separator: "、"))」需重新填写", isError: true)
            } else if restoredSecretCount > 0 {
                showToast("已从 iCloud 恢复全部数据与 \(restoredSecretCount) 项凭证（\(timeText)）")
            } else {
                showToast("已从 iCloud 恢复数据（\(timeText)）")
            }
        } catch {
            AppLog.failure(.sync, "从 iCloud 恢复", error)
            settings.iCloudSync.lastStatus = "恢复失败"
            showToast(error.localizedDescription, isError: true)
        }
    }

    func flushSaveImmediately() {
        saveTask?.cancel()
        let snapshot = PersistedState(
            settings: settings,
            favorites: favorites,
            watchHistory: watchHistory,
            doubanEntries: doubanEntries,
            doubanProfile: doubanProfile,
            quarkProfile: quarkProfile,
            tempFileIDs: tempFileIDs,
            revokedSecretKeys: revokedSecretKeys
        )
        let targetURL = fileURL
        // Same serial queue as scheduleSave: this runs after any save that
        // was already enqueued, so an older snapshot can never overwrite
        // it, and it waits until the write has actually finished.
        saveQueue.sync {
            Self.writeStateSnapshot(snapshot, to: targetURL)
        }
    }

    // MARK: - Showcase Demo Cards (procedural, copyright-safe, toggleable)

    static let demoShowcase: [MediaItem] = [
        MediaItem(
            id: "demo-night-express",
            title: "深夜列车",
            subtitle: "NIGHT EXPRESS · 示例海报",
            year: 2026,
            kind: .movie,
            rating: 8.9,
            overview: "这是一个内置的视觉示例卡片，用于预览深色沉浸大图海报墙与悬浮液态玻璃底栏效果。前往「我的」添加你的搜索源或登录网盘，即可展示真实片单；也可以在设置里一键隐藏示例。",
            genres: ["科幻", "悬疑"],
            qualityTags: ["4K", "杜比", "HDR"],
            sourceLines: [],
            isDemo: true,
            paletteSeed: PaletteSeed(primaryHex: "#172554", secondaryHex: "#060B18", accentHex: "#F59E0B")
        ),
        MediaItem(
            id: "demo-glass-harbor",
            title: "琉璃港",
            subtitle: "GLASS HARBOR · 示例海报",
            year: 2025,
            kind: .series,
            rating: 8.4,
            overview: "潮汐退去后的北方港口，一座通体玻璃的老灯塔每逢午夜亮起暖光。点击中间「搜索」按钮，可立即粘贴分享链接或并发搜索你配置的源。",
            genres: ["剧情", "奇幻"],
            qualityTags: ["4K", "原画"],
            sourceLines: [],
            isDemo: true,
            paletteSeed: PaletteSeed(primaryHex: "#0F3D4C", secondaryHex: "#05141A", accentHex: "#38BDF8")
        ),
        MediaItem(
            id: "demo-quiet-orbit",
            title: "静默轨道",
            subtitle: "QUIET ORBIT · 示例海报",
            year: 2026,
            kind: .movie,
            rating: 9.1,
            overview: "支持免配置自动刮削与可选 TMDB 超清大图模式。在「我的」中填入你的免费 TMDB Key，首页会自动替换为实时电影与剧集海报墙。",
            genres: ["太空", "冒险"],
            qualityTags: ["4K", "HDR", "高码"],
            sourceLines: [],
            isDemo: true,
            paletteSeed: PaletteSeed(primaryHex: "#2E1065", secondaryHex: "#0B0619", accentHex: "#E879F9")
        ),
        MediaItem(
            id: "demo-rain-arcade",
            title: "雨季电玩城",
            subtitle: "RAINY ARCADE · 示例海报",
            year: 2025,
            kind: .anime,
            rating: 8.7,
            overview: "内置兼容弹弹play v2 规范的弹幕搜索与 60fps 流畅渲染引擎，支持透明度、字号、区域、速度与时间偏移微调。",
            genres: ["动画", "青春"],
            qualityTags: ["1080P", "全集"],
            sourceLines: [],
            isDemo: true,
            paletteSeed: PaletteSeed(primaryHex: "#3F1D2E", secondaryHex: "#12070E", accentHex: "#FB7185")
        ),
        MediaItem(
            id: "demo-canyon-echo",
            title: "峡谷回声",
            subtitle: "CANYON ECHO · 示例海报",
            year: 2024,
            kind: .documentary,
            rating: 9.0,
            overview: "内置字幕解析器支持本地拖入 .srt / .ass / .vtt 文件，并预留 OpenSubtitles 与射手网在线字幕接口槽位。",
            genres: ["纪录片", "自然"],
            qualityTags: ["4K", "杜比"],
            sourceLines: [],
            isDemo: true,
            paletteSeed: PaletteSeed(primaryHex: "#432215", secondaryHex: "#140905", accentHex: "#FDBA74")
        ),
        MediaItem(
            id: "demo-pine-fog",
            title: "松雾镇",
            subtitle: "PINE FOG · 示例海报",
            year: 2026,
            kind: .series,
            rating: 8.6,
            overview: "播放遇到特殊原盘编码或复杂特效字幕时，可点击播放页右上角「用第三方打开」唤起本机已安装的播放器。",
            genres: ["悬疑", "治愈"],
            qualityTags: ["4K", "HDR"],
            sourceLines: [],
            isDemo: true,
            paletteSeed: PaletteSeed(primaryHex: "#133528", secondaryHex: "#06140F", accentHex: "#34D399")
        )
    ]
}

struct ToastItem: Identifiable, Equatable, Sendable {
    var id = UUID()
    var message: String
    var isError: Bool = false
}
