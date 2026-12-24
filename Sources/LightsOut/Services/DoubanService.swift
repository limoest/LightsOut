import Foundation

enum DoubanError: LocalizedError, Sendable, Equatable {
    case missingUserIDOrCookie
    case authExpired
    case verificationRequired
    case networkFailure(String)
    case emptyOrPrivate
    /// Stored cookie has no usable `ck` value, so a write must not be
    /// attempted blind (Douban's CSRF check would reject it anyway).
    case incompleteLogin
    /// Item id carries no numeric Douban subject id, so it cannot be marked.
    case invalidSubjectID
    /// Douban answered the write but refused it; carries its short message.
    /// Never contains cookie / `ck` / request-body values.
    case markRejected(String)

    var errorDescription: String? {
        switch self {
        case .missingUserIDOrCookie: "请先登录豆瓣账号，或填写你的豆瓣 ID / 主页链接"
        case .authExpired: "豆瓣登录状态已失效，请重新登录"
        case .verificationRequired: "豆瓣触发了访问验证，请在登录窗口中手动完成验证后再试"
        case let .networkFailure(msg): "请求豆瓣失败：\(msg)"
        case .emptyOrPrivate: "没有读到影视条目，可能列表为空或设为私密（登录后可读取全部私密标记）"
        case .incompleteLogin: "登录信息不完整，请重新登录豆瓣后再标记"
        case .invalidSubjectID: "这条没有豆瓣编号，没法同步标记"
        case let .markRejected(msg):
            msg.isEmpty ? "豆瓣没接受这次标记，请稍后再试" : "豆瓣没接受这次标记：\(msg)"
        }
    }
}

/// One mark write: set a status （想看 / 在看 / 看过） or remove the mark.
enum DoubanMarkAction: Equatable, Sendable {
    case mark(DoubanStatus)
    case unmark

    /// Path segment of the rexxar write endpoint; also the only action
    /// name ever written to the log (never cookie / `ck` / body values).
    var apiValue: String {
        switch self {
        case let .mark(status): status.apiValue
        case .unmark: "unmark"
        }
    }

    var targetStatus: DoubanStatus? {
        switch self {
        case let .mark(status): status
        case .unmark: nil
        }
    }
}

/// Local Douban movie/TV sync across ALL statuses: 想看 (wish) / 在看 (do) / 看过 (collect),
/// plus mark / unmark writes back to the user's own Douban account.
/// Note: Douban does not offer a public personal OAuth API, so reads support:
/// 1) Mobile web JSON endpoint (`m.douban.com/rexxar/api/v2/user/{id}/interests?type=movie&status=...`)
/// 2) Desktop HTML fallback (`movie.douban.com/people/{id}/{wish|do|collect}`)
/// Writes POST to `m.douban.com/rexxar/api/v2/{movie|tv}/{id}/{mark|doing|done|unmark}`
/// with ONLY the `ck` form field (rating / comment / tags are omitted entirely,
/// never sent empty, so a status change should not wipe them). That write
/// endpoint is UNVERIFIED against a live account pending manual testing, so
/// every write is followed by a strict re-read that adopts server truth on
/// mismatch, and any failure leaves local data untouched.
/// Cookies are only stored in local user-only secrets.json (0600) and never sent anywhere except douban.com.
nonisolated struct DoubanService {
    private static let sharedSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    private let session: URLSession
    private static let mobileUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
    private static let desktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36"

    init(session: URLSession = DoubanService.sharedSession) {
        self.session = session
    }

    static func extractUserID(from input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let match = trimmed.firstMatch(of: #/people/([A-Za-z0-9._-]+)(?:[/?#]|$)/#) {
            let candidate = String(match.1)
            if candidate != "." && candidate != ".." { return candidate }
        }
        if let match = trimmed.firstMatch(of: #/^[A-Za-z0-9._-]{3,40}$/#) {
            let candidate = String(match.0)
            if candidate != "." && candidate != ".." && !candidate.contains("..") { return candidate }
        }
        return nil
    }

    static func extractDBCL2UserID(from cookie: String) -> String? {
        if let match = cookie.firstMatch(of: #/dbcl2="?(\d{4,15}):/#) {
            return String(match.1)
        }
        return nil
    }

    /// Syncs all three statuses （想看 / 在看 / 看过） and merges cleanly.
    /// With `forVerification` (the re-read after a mark write) the read is
    /// strict: no desktop-HTML fallback, a malformed payload is an error
    /// rather than an empty list, any status failing fails the whole read,
    /// and a genuinely empty result is returned instead of throwing
    /// `emptyOrPrivate` — unmarking the last entry must verify as empty,
    /// and a half-failed read must never be adopted as server truth.
    func fetchAllInterests(
        userID: String?,
        cookie: String?,
        statuses: [DoubanStatus] = DoubanStatus.allCases,
        forVerification: Bool = false
    ) async throws -> (profile: DoubanAccountProfile, entries: [DoubanEntry]) {
        let resolvedCookie = cookie?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedID = userID.flatMap(Self.extractUserID)
            ?? Self.extractDBCL2UserID(from: resolvedCookie)

        guard let uid = resolvedID, !uid.isEmpty else {
            throw DoubanError.missingUserIDOrCookie
        }

        // Any status failing aborts the whole sync. Returning the
        // statuses that did load would let the caller replace the full
        // local list with a partial one, silently deleting the failed
        // status's entries; throwing keeps the existing list untouched
        // and surfaces the error instead. This holds for ordinary sync
        // exactly as it already did for verification re-reads.
        var allEntries: [DoubanEntry] = []
        for status in statuses {
            do {
                let fetched = try await fetchStatusEntries(
                    userID: uid,
                    cookie: resolvedCookie,
                    status: status,
                    allowHTMLFallback: !forVerification
                )
                allEntries.append(contentsOf: fetched)
            } catch is CancellationError {
                throw CancellationError()
            } catch let err as DoubanError {
                throw err
            } catch {
                throw DoubanError.networkFailure(error.localizedDescription)
            }
        }

        let ordered = Self.deduplicated(allEntries).sorted { lhs, rhs in
            if lhs.status != rhs.status {
                return displayPriority(lhs.status) > displayPriority(rhs.status)
            }
            return (lhs.markedDateText ?? "") > (rhs.markedDateText ?? "")
        }

        if ordered.isEmpty && !forVerification {
            throw DoubanError.emptyOrPrivate
        }

        let wishCount = ordered.filter { $0.status == .wish }.count
        let watchingCount = ordered.filter { $0.status == .watching }.count
        let watchedCount = ordered.filter { $0.status == .watched }.count

        let summary = (try? await fetchUserSummary(userID: uid, cookie: resolvedCookie))
        let profile = DoubanAccountProfile(
            userID: uid,
            nickname: summary?.nickname ?? "豆瓣用户 \(uid)",
            avatarURL: summary?.avatarURL,
            lastSyncedAt: Date(),
            wishCount: wishCount,
            watchingCount: watchingCount,
            watchedCount: watchedCount
        )
        return (profile, ordered)
    }

    /// List display order only （在看 first); NOT used to decide which
    /// copy of a duplicated entry survives.
    private func displayPriority(_ status: DoubanStatus) -> Int {
        switch status {
        case .watching: 3
        case .wish: 2
        case .watched: 1
        }
    }

    /// Which status wins when the same subject shows up under more
    /// than one status: watched > watching > wish, so a finished
    /// title is never downgraded by a stale duplicate.
    static func dedupPriority(_ status: DoubanStatus) -> Int {
        switch status {
        case .watched: 3
        case .watching: 2
        case .wish: 1
        }
    }

    static func deduplicated(_ entries: [DoubanEntry]) -> [DoubanEntry] {
        var byID: [String: DoubanEntry] = [:]
        for entry in entries {
            if let existing = byID[entry.id] {
                if dedupPriority(entry.status) > dedupPriority(existing.status)
                    || (entry.status == existing.status
                        && (entry.markedDateText ?? "") > (existing.markedDateText ?? "")) {
                    byID[entry.id] = entry
                }
            } else {
                byID[entry.id] = entry
            }
        }
        return Array(byID.values)
    }

    private func fetchStatusEntries(
        userID: String,
        cookie: String,
        status: DoubanStatus,
        allowHTMLFallback: Bool = true
    ) async throws -> [DoubanEntry] {
        var collected: [DoubanEntry] = []
        var usedRexxar = false
        var start = 0
        let maxItems = 1000
        let pageSize = 50
        var emptyStreak = 0
        var knownTotal = 0

        while start < maxItems {
            try Task.checkCancellation()
            do {
                let page = try await fetchRexxarPage(
                    userID: userID,
                    cookie: cookie,
                    status: status,
                    start: start,
                    count: pageSize,
                    strictPayload: !allowHTMLFallback
                )
                usedRexxar = true
                knownTotal = max(knownTotal, page.total)
                if page.rawCount == 0 {
                    emptyStreak += 1
                    if emptyStreak >= 2 || start >= page.total { break }
                    start += pageSize
                    continue
                }
                emptyStreak = 0
                collected.append(contentsOf: page.entries)
                // Step by what the server actually returned, not the
                // requested page size, so short pages don't skip items.
                start += max(page.rawCount, 1)
                if start >= page.total || page.total == 0 {
                    break
                }
                try await Task.sleep(for: .milliseconds(120))
            } catch let err as DoubanError {
                if case .authExpired = err { throw err }
                if case .verificationRequired = err { throw err }
                // If we already fetched earlier pages, abort the sync rather than
                // returning a truncated list that would erase local entries.
                // Verification reads never fall back: a failed status must
                // fail the whole re-read, not read as "empty".
                if start > 0 || !allowHTMLFallback { throw err }
                break
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if start > 0 || !allowHTMLFallback {
                    throw DoubanError.networkFailure(error.localizedDescription)
                }
                break
            }
        }

        if usedRexxar {
            // Completeness: never hand back a truncated list that would
            // overwrite local entries. Hitting the cap with more on the
            // server, or collecting far fewer than the reported total,
            // fails the whole sync and keeps local data.
            if knownTotal > maxItems {
                throw DoubanError.networkFailure("豆瓣条目超过 \(maxItems) 条，本次同步已中止以免截断本地数据")
            }
            if knownTotal > 0, start < knownTotal {
                throw DoubanError.networkFailure("豆瓣同步不完整（\(start)/\(knownTotal)），已保留本地数据")
            }
            return collected
        }
        // Only fall back to desktop HTML if Rexxar itself failed — never when
        // Rexxar succeeded and legitimately returned 0 items (e.g. empty "在看").
        // HTML is one page only (~15 items): treat it as a partial read.
        // Empty HTML (login page / redesign) is a failure, not "no
        // entries"; a full page likely means more pages exist, so fail
        // rather than truncate. Only a short page is plausibly complete.
        if allowHTMLFallback {
            let htmlEntries = try await fetchDesktopHTML(userID: userID, cookie: cookie, status: status)
            if htmlEntries.isEmpty {
                throw DoubanError.networkFailure("豆瓣同步失败，已保留本地数据")
            }
            if htmlEntries.count >= 15 {
                throw DoubanError.networkFailure("豆瓣同步不完整，已保留本地数据")
            }
            return htmlEntries
        }
        return collected
    }

    private func fetchRexxarPage(
        userID: String,
        cookie: String,
        status: DoubanStatus,
        start: Int,
        count: Int,
        strictPayload: Bool = false
    ) async throws -> (entries: [DoubanEntry], total: Int, rawCount: Int) {
        let urlStr = "https://m.douban.com/rexxar/api/v2/user/\(userID)/interests?type=movie&status=\(status.apiValue)&start=\(start)&count=\(count)&for_mobile=1"
        guard let url = URL(string: urlStr) else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.setValue(Self.mobileUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://m.douban.com/mine/movie", forHTTPHeaderField: "Referer")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if !cookie.isEmpty {
            req.setValue(cookie, forHTTPHeaderField: "Cookie")
        }

        var lastError: Error = DoubanError.networkFailure("未知错误")
        for attempt in 0..<3 {
            if attempt > 0 {
                try await Task.sleep(for: .milliseconds(attempt == 1 ? 500 : 1500))
            }
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: req)
            } catch let urlError as URLError where urlError.code == .cancelled {
                throw CancellationError()
            }
            if let http = response as? HTTPURLResponse {
                if http.statusCode == 401 { throw DoubanError.authExpired }
                if http.statusCode == 403 || http.statusCode == 418 { throw DoubanError.verificationRequired }
                if http.statusCode == 429 || http.statusCode >= 500 {
                    lastError = DoubanError.networkFailure("HTTP \(http.statusCode)")
                    if attempt < 2 { continue }
                    throw lastError
                }
                if http.statusCode >= 400 {
                    if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let msg = (json["msg"] as? String)?.lowercased(),
                       msg.contains("invalid_credencial") || msg.contains("invalid_credential") || msg.contains("need_login") {
                        throw DoubanError.authExpired
                    }
                    throw DoubanError.networkFailure("HTTP \(http.statusCode)")
                }
            }
            // A redirect landing on the verification or login host means
            // blocked / expired, whatever the status code says.
            if let finalHost = response.url?.host?.lowercased() {
                if finalHost.contains("sec.douban.com") {
                    throw DoubanError.verificationRequired
                }
                if finalHost.contains("accounts.douban.com") {
                    throw DoubanError.authExpired
                }
            }
            // Verification reads scan the whole body; ordinary sync keeps
            // the cheaper prefix scan it has always used.
            let scanned = strictPayload ? data : Data(data.prefix(512))
            if let text = String(data: scanned, encoding: .utf8),
               text.contains("sec.douban.com") || text.contains("有异常请求从你的 IP 发出") {
                throw DoubanError.verificationRequired
            }
            if !Self.isValidRexxarInterestsPayload(data: data) {
                // e.g. a 200 login / error page: must not read as "empty".
                throw DoubanError.networkFailure("豆瓣返回的数据看不懂")
            }
            return Self.parseRexxarInterestsJSON(data: data, fallbackStatus: status)
        }
        throw lastError
    }

    static func parseRexxarInterestsJSON(data: Data, status: DoubanStatus) -> (entries: [DoubanEntry], total: Int) {
        let full = parseRexxarInterestsJSON(data: data, fallbackStatus: status)
        return (full.entries, full.total)
    }

    static func parseRexxarInterestsJSON(data: Data, fallbackStatus: DoubanStatus) -> (entries: [DoubanEntry], total: Int, rawCount: Int) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let interests = json["interests"] as? [[String: Any]] else {
            return ([], 0, 0)
        }
        let total = (json["total"] as? Int) ?? interests.count
        var entries: [DoubanEntry] = []

        for (idx, entry) in interests.enumerated() {
            guard let subject = entry["subject"] as? [String: Any],
                  let title = subject["title"] as? String,
                  !title.isEmpty else { continue }
            let rawID = (subject["id"] as? String)
                ?? (subject["id"] as? Int).map(String.init)
                ?? StableID.stableID(prefix: "sub", value: title)
            let year: Int?
            if let yInt = subject["year"] as? Int, yInt > 1900 {
                year = yInt
            } else {
                year = ((subject["year"] as? String) ?? "").prefix(4).nonEmptyInt
            }
            let typeStr = (subject["type"] as? String) ?? "movie"
            let kind: MediaKind = typeStr == "tv" ? .series : .movie

            // Trust the server's actual item status field when present!
            let itemStatus = (entry["status"] as? String).flatMap(DoubanStatus.init(apiStatus:)) ?? fallbackStatus

            var doubanRating: Double?
            if let ratingObj = subject["rating"] as? [String: Any],
               let val = ratingObj["value"] as? Double, val > 0 {
                doubanRating = (val * 10).rounded() / 10
            }

            var userRating: Double?
            if let uRating = entry["rating"] as? [String: Any],
               let val = uRating["value"] as? Double, val > 0 {
                userRating = val * 2
            }

            var posterURL: String?
            if let pic = subject["pic"] as? [String: Any] {
                posterURL = (pic["large"] as? String) ?? (pic["normal"] as? String)
            } else if let coverURL = subject["cover_url"] as? String {
                posterURL = coverURL
            }

            let cardSubtitle = (subject["card_subtitle"] as? String) ?? ""
            let comment = (entry["comment"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let markedDate = (entry["create_time"] as? String)

            var overviewParts: [String] = []
            if let comment, !comment.isEmpty {
                overviewParts.append("我的短评：\(comment)")
            }
            if !cardSubtitle.isEmpty {
                overviewParts.append(cardSubtitle)
            }
            overviewParts.append("来自豆瓣「\(itemStatus.displayName)」，点击「搜索网盘资源」即可查找高清片源。")

            let genres = (subject["genres"] as? [String]) ?? []
            // Stable FNV-1a instead of hashValue (randomized per launch),
            // so the same subject keeps the same palette across restarts.
            let palette = PaletteSeed.cinemaPresets[Int(StableID.fnv1a64(rawID) % UInt64(PaletteSeed.cinemaPresets.count))]

            let mediaItem = MediaItem(
                id: "douban-\(rawID)",
                title: title,
                subtitle: subject["original_title"] as? String,
                year: year,
                kind: kind,
                rating: doubanRating,
                overview: overviewParts.joined(separator: "\n\n"),
                genres: genres,
                qualityTags: [],
                posterURL: posterURL,
                backdropURL: posterURL,
                sourceLines: [],
                isDemo: false,
                paletteSeed: palette
            )

            entries.append(DoubanEntry(
                status: itemStatus,
                item: mediaItem,
                userRating: userRating,
                comment: comment?.isEmpty == false ? comment : nil,
                tags: Self.parseTags(entry["tags"]),
                markedDateText: markedDate
            ))
        }
        return (entries, total, interests.count)
    }

    private func fetchDesktopHTML(userID: String, cookie: String, status: DoubanStatus) async throws -> [DoubanEntry] {
        guard let url = URL(string: "https://movie.douban.com/people/\(userID)/\(status.desktopPath)") else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url)
        req.setValue(Self.desktopUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://movie.douban.com/", forHTTPHeaderField: "Referer")
        if !cookie.isEmpty {
            req.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        let (data, response) = try await session.data(for: req)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 401 { throw DoubanError.authExpired }
            if http.statusCode == 403 || http.statusCode == 418 { throw DoubanError.verificationRequired }
            if http.statusCode >= 400 { throw DoubanError.networkFailure("HTTP \(http.statusCode)") }
        }
        if let finalHost = response.url?.host?.lowercased(), finalHost.contains("accounts.douban.com") {
            throw DoubanError.authExpired
        }
        let html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        if html.contains("sec.douban.com") || html.contains("有异常请求从你的 IP 发出") {
            throw DoubanError.verificationRequired
        }
        return Self.parseDesktopHTML(html, status: status)
    }

    static func parseDesktopHTML(_ html: String, status: DoubanStatus) -> [DoubanEntry] {
        let pattern = #"<div class="item comment-item"[^>]*>.*?<a[^>]*href="https://movie\.douban\.com/subject/(\d+)/"[^>]*>.*?<img[^>]*alt="([^"]+)"[^>]*src="([^"]+)"[^>]*>.*?</div>\s*</div>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
            return []
        }
        let nsRange = NSRange(html.startIndex..., in: html)
        var entries: [DoubanEntry] = []

        for match in regex.matches(in: html, range: nsRange) {
            guard let idRange = Range(match.range(at: 1), in: html),
                  let titleRange = Range(match.range(at: 2), in: html),
                  let imgRange = Range(match.range(at: 3), in: html) else { continue }
            let rawID = String(html[idRange])
            let title = decodeHTML(String(html[titleRange])).trimmingCharacters(in: .whitespacesAndNewlines)
            let img = String(html[imgRange])
            guard !title.isEmpty else { continue }
            let item = MediaItem(
                id: "douban-\(rawID)",
                title: title,
                subtitle: nil,
                year: nil,
                kind: .movie,
                rating: nil,
                overview: "来自豆瓣「\(status.displayName)」，点击「搜索网盘资源」即可查找高清片源。",
                genres: [],
                qualityTags: [],
                posterURL: img,
                backdropURL: img,
                sourceLines: [],
                isDemo: false,
                paletteSeed: PaletteSeed.cinemaPresets[Int(StableID.fnv1a64(rawID) % UInt64(PaletteSeed.cinemaPresets.count))]
            )
            entries.append(DoubanEntry(status: status, item: item))
        }
        return entries
    }

    /// Public trending collection on Douban (works with zero login: `movie_hot_gaia` or `tv_hot`).
    func fetchHotCollection(isTV: Bool, count: Int = 18) async -> [MediaItem] {
        let collection = isTV ? "tv_hot" : "movie_hot_gaia"
        let urlStr = "https://m.douban.com/rexxar/api/v2/subject_collection/\(collection)/items?start=0&count=\(count)&for_mobile=1"
        guard let url = URL(string: urlStr) else { return [] }
        var req = URLRequest(url: url)
        req.setValue(Self.mobileUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://m.douban.com/movie/", forHTTPHeaderField: "Referer")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: req),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false else {
            return []
        }
        return Self.parseHotCollectionJSON(data: data, isTV: isTV)
    }

    static func parseHotCollectionJSON(data: Data, isTV: Bool) -> [MediaItem] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["subject_collection_items"] as? [[String: Any]] else {
            return []
        }

        return list.compactMap { dict in
            guard let title = dict["title"] as? String, !title.isEmpty else { return nil }
            // Missing subject id: use a non-numeric stable id, never the
            // bare title — a numeric title ("1917") would otherwise be
            // mistaken for a real subject id and could mark the wrong
            // entry on write-back.
            let rawID = (dict["id"] as? String)
                ?? (dict["id"] as? Int).map(String.init)
                ?? StableID.stableID(prefix: "sub", value: title)
            let year: Int?
            if let yInt = dict["year"] as? Int, yInt > 1900 {
                year = yInt
            } else {
                year = ((dict["year"] as? String) ?? "").prefix(4).nonEmptyInt
            }

            var rating: Double?
            if let ratingObj = dict["rating"] as? [String: Any],
               let val = ratingObj["value"] as? Double, val > 0 {
                rating = (val * 10).rounded() / 10
            }

            var posterURL: String?
            if let cover = dict["cover"] as? [String: Any], let url = cover["url"] as? String, !url.isEmpty {
                posterURL = url
            } else if let pic = dict["pic"] as? [String: Any] {
                posterURL = (pic["large"] as? String) ?? (pic["normal"] as? String)
            }

            let cardSubtitle = (dict["card_subtitle"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let info = (dict["info"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let desc = ((dict["description"] as? String) ?? (dict["comment"] as? String))?.trimmingCharacters(in: .whitespacesAndNewlines)
            let originalTitleRaw = (dict["original_title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let originalTitle = (originalTitleRaw?.isEmpty == false) ? originalTitleRaw : nil
            let overview = [desc, cardSubtitle ?? info]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .joined(separator: "\n\n")

            let palette = PaletteSeed.cinemaPresets[Int(StableID.fnv1a64(rawID) % UInt64(PaletteSeed.cinemaPresets.count))]

            return MediaItem(
                id: "douban-hot-\(isTV ? "tv" : "movie")-\(rawID)",
                title: title,
                subtitle: originalTitle,
                year: year,
                kind: isTV ? .series : .movie,
                rating: rating,
                overview: overview.isEmpty ? "来自豆瓣热门榜单，点击「去搜索网盘资源」或「自动匹配海报」获取更多详情。" : overview,
                genres: [],
                qualityTags: [],
                posterURL: posterURL,
                backdropURL: posterURL,
                sourceLines: [],
                isDemo: false,
                paletteSeed: palette
            )
        }
    }

    /// Extracts the numeric Douban subject ID from `douban-<id>` or `douban-hot-(movie|tv)-<id>`.
    static func extractSubjectID(from itemID: String) -> String? {
        guard let match = itemID.wholeMatch(of: #/douban-(?:hot-(?:movie|tv)-)?(\d+)/#) else {
            return nil
        }
        return String(match.1)
    }

    // MARK: - Mark / unmark writes (unverified endpoint, see header note)

    /// Canonical local id for a marked subject, whatever id form it arrived
    /// in (`douban-hot-tv-123` becomes `douban-123` once it is marked).
    static func normalizedItemID(subjectID: String) -> String {
        "douban-\(subjectID)"
    }

    /// Extracts the `ck` CSRF value from a flattened Cookie header string.
    /// The stored cookie is captured from WebKit at login and may or may not
    /// contain `ck`; callers must treat `nil` as "do not write". Quoted
    /// values are unquoted, empty values skipped, and the first usable
    /// `ck` pair wins. Semicolons inside a quoted value (e.g. `dbcl2`)
    /// do not split pairs, so a `ck=` hiding inside another value is
    /// never mistaken for the real one.
    static func extractCK(from cookie: String) -> String? {
        for pair in cookiePairs(in: cookie) {
            guard let eq = pair.firstIndex(of: "=") else { continue }
            let name = pair[..<eq].trimmingCharacters(in: .whitespaces)
            guard name == "ck" else { continue }
            var value = pair[pair.index(after: eq)...]
                .trimmingCharacters(in: .whitespaces)
            if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
                value = String(value.dropFirst().dropLast())
                    .trimmingCharacters(in: .whitespaces)
            }
            if !value.isEmpty { return value }
        }
        return nil
    }

    /// Splits a Cookie header on semicolons that are not inside quotes.
    private static func cookiePairs(in cookie: String) -> [String] {
        var pairs: [String] = []
        var current = ""
        var inQuotes = false
        for ch in cookie {
            if ch == "\"" {
                inQuotes.toggle()
                current.append(ch)
            } else if ch == ";" && !inQuotes {
                pairs.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { pairs.append(current) }
        return pairs
    }

    /// Interest tags arrive either as ["tag", ...] or [{"name": "tag"}].
    static func parseTags(_ raw: Any?) -> [String] {
        if let list = raw as? [String] {
            return list.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        if let list = raw as? [[String: Any]] {
            return list.compactMap { ($0["name"] as? String)?.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        }
        if let text = raw as? String {
            return text.split(separator: " ").map(String.init).filter { !$0.isEmpty }
        }
        return []
    }

    /// Existing rating / comment / tags carried back on a status change
    /// so the server cannot silently clear them by treating omitted
    /// fields as empty. Rating is the local 0-10 scale (sync value x2).
    struct MarkPreservation: Sendable {
        var userRating: Double?
        var comment: String?
        var tags: [String] = []
    }

    /// Builds the single mark/unmark POST. The body always carries `ck`;
    /// on a status change it also carries the existing rating / comment /
    /// tags back explicitly (never as empty values), so the server
    /// cannot clear them by treating omitted fields as empty. Fields
    /// with no existing value stay omitted. Endpoint behaviour remains
    /// unverified until manual testing.
    /// Throws `incompleteLogin` when the cookie has no `ck` — the write
    /// is never sent blind.
    static func markRequest(
        subjectID: String,
        isTV: Bool,
        action: DoubanMarkAction,
        cookie: String,
        preserve: MarkPreservation? = nil
    ) throws -> URLRequest {
        guard !subjectID.isEmpty,
              subjectID.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            throw DoubanError.invalidSubjectID
        }
        guard let ck = extractCK(from: cookie) else {
            throw DoubanError.incompleteLogin
        }
        let type = isTV ? "tv" : "movie"
        let urlStr = "https://m.douban.com/rexxar/api/v2/\(type)/\(subjectID)/\(action.apiValue)?for_mobile=1"
        guard let url = URL(string: urlStr) else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(mobileUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://m.douban.com/\(type)/subject/\(subjectID)/", forHTTPHeaderField: "Referer")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue(cookie, forHTTPHeaderField: "Cookie")
        var fields = ["ck=\(formEncoded(ck))"]
        // Status changes carry the existing rating/comment/tags back
        // explicitly; unmark intentionally sends ck only (the mark,
        // with its rating and comment, is being removed anyway).
        if action != .unmark, let preserve {
            if let rating = preserve.userRating, rating > 0 {
                let stars = rating / 2
                let text = stars == stars.rounded()
                    ? String(Int(stars))
                    : String(format: "%.1f", stars)
                fields.append("rating=\(formEncoded(text))")
            }
            if let comment = preserve.comment, !comment.isEmpty {
                fields.append("comment=\(formEncoded(comment))")
            }
            if !preserve.tags.isEmpty {
                fields.append("tags=\(formEncoded(preserve.tags.joined(separator: " ")))")
            }
        }
        req.httpBody = Data(fields.joined(separator: "&").utf8)
        return req
    }

    private static func formEncoded(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    /// Sends exactly one mark/unmark POST — no automatic retry, so a
    /// flaky network can never turn into repeated writes. Returns only
    /// when Douban's answer looks like an acceptance (see
    /// `validateMarkResponse`); the caller still re-reads to verify.
    /// Logs carry action + subject id + HTTP status only, never the
    /// cookie, `ck`, body or response text.
    func markSubject(
        subjectID: String,
        isTV: Bool,
        action: DoubanMarkAction,
        cookie: String,
        preserve: MarkPreservation? = nil
    ) async throws {
        let request: URLRequest
        do {
            request = try Self.markRequest(
                subjectID: subjectID,
                isTV: isTV,
                action: action,
                cookie: cookie,
                preserve: preserve
            )
        } catch {
            AppLog.record(
                .metadata, .warning,
                "豆瓣标记未发送 action=\(action.apiValue) subject=\(subjectID) http=none"
            )
            throw error
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw CancellationError()
        } catch let urlError as URLError {
            AppLog.record(
                .metadata, .warning,
                "豆瓣标记网络失败 action=\(action.apiValue) subject=\(subjectID) http=none code=\(urlError.code.rawValue)"
            )
            throw DoubanError.networkFailure("网络不通")
        } catch {
            AppLog.record(
                .metadata, .warning,
                "豆瓣标记网络失败 action=\(action.apiValue) subject=\(subjectID) http=none"
            )
            throw DoubanError.networkFailure("网络不通")
        }

        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        do {
            try Self.validateMarkResponse(
                statusCode: statusCode,
                data: data,
                finalURL: response.url
            )
        } catch {
            AppLog.record(
                .metadata, .warning,
                "豆瓣标记被拒绝 action=\(action.apiValue) subject=\(subjectID) http=\(statusCode)"
            )
            throw error
        }
        AppLog.record(
            .metadata, .info,
            "豆瓣标记已提交 action=\(action.apiValue) subject=\(subjectID) http=\(statusCode)"
        )
    }

    /// Decides whether a write response counts as accepted. Defensive on
    /// purpose, since the endpoint is unverified: a redirect to the
    /// verification / login host, the known anti-bot body markers, a
    /// 401 / 403 / 418, an error `code` / `msg` / `message`, or a 200
    /// HTML page are all failures. A 2xx with an empty body, a success
    /// JSON object, or plain non-HTML text counts as submitted — the
    /// caller's strict re-read is what finally confirms the mark.
    static func validateMarkResponse(statusCode: Int, data: Data, finalURL: URL?) throws {
        if let host = finalURL?.host?.lowercased() {
            if host.contains("sec.douban.com") {
                throw DoubanError.verificationRequired
            }
            if host.contains("accounts.douban.com") {
                throw DoubanError.authExpired
            }
        }
        if statusCode == 401 { throw DoubanError.authExpired }
        if statusCode == 403 || statusCode == 418 {
            throw DoubanError.verificationRequired
        }

        let text = String(data: data, encoding: .utf8)
            ?? String(decoding: data, as: UTF8.self)
        if text.contains("sec.douban.com") || text.contains("有异常请求从你的 IP 发出") {
            throw DoubanError.verificationRequired
        }

        // JSON answers: an error code or message refuses the write at any
        // status; a clean object only counts on 2xx.
        if let parsed = try? JSONSerialization.jsonObject(with: data) {
            guard let json = parsed as? [String: Any] else {
                // A JSON array / scalar on 2xx counts as submitted.
                guard (200..<300).contains(statusCode) else {
                    throw DoubanError.markRejected("HTTP \(statusCode)")
                }
                return
            }
            let message = responseMessage(in: json)
            if let message {
                let lower = message.lowercased()
                if lower.contains("invalid_credencial")
                    || lower.contains("invalid_credential")
                    || lower.contains("need_login")
                    || message.contains("请先登录") {
                    throw DoubanError.authExpired
                }
            }
            let code = (json["code"] as? Int)
                ?? (json["code"] as? Double).map { Int($0) }
                ?? (json["code"] as? String).flatMap { Int($0) }
            if let code, code != 0, !(200..<300).contains(code) {
                throw DoubanError.markRejected(
                    cappedMessage(message) ?? "错误码 \(code)"
                )
            }
            if let message, !message.isEmpty, !isSuccessMessage(message) {
                throw DoubanError.markRejected(cappedMessage(message) ?? "豆瓣拒绝了这次标记")
            }
            guard (200..<300).contains(statusCode) else {
                throw DoubanError.markRejected(
                    cappedMessage(message) ?? "HTTP \(statusCode)"
                )
            }
            return
        }

        guard (200..<300).contains(statusCode) else {
            if statusCode == 429 {
                throw DoubanError.markRejected("请求太频繁，请稍等一会儿再试")
            }
            throw DoubanError.markRejected("HTTP \(statusCode)")
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return }
        if trimmed.hasPrefix("<") || trimmed.lowercased().contains("<html") {
            // A 200 web page is a login / verification / error page in
            // disguise, never a mark confirmation.
            if trimmed.contains("accounts.douban.com") || trimmed.contains("登录豆瓣") {
                throw DoubanError.authExpired
            }
            throw DoubanError.markRejected("豆瓣返回了网页，没确认标记成功")
        }
        let lower = trimmed.lowercased()
        if lower.contains("error") || lower.contains("fail") || trimmed.contains("失败") {
            throw DoubanError.markRejected(cappedMessage(trimmed) ?? "豆瓣拒绝了这次标记")
        }
        // Plain-text 2xx: treated as submitted; verification decides.
    }

    /// First human-readable message among the shapes rexxar is known to
    /// use (`msg` / `message` / `error_msg` / nested `error`).
    private static func responseMessage(in json: [String: Any]) -> String? {
        for key in ["msg", "message", "error_msg"] {
            if let value = json[key] as? String,
               !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        if let error = json["error"] as? String,
           !error.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return error.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let error = json["error"] as? [String: Any] {
            return responseMessage(in: error)
        }
        return nil
    }

    private static func isSuccessMessage(_ message: String) -> Bool {
        let lower = message.lowercased()
        if lower.contains("error") || lower.contains("fail")
            || message.contains("失败") || message.contains("错误") {
            return false
        }
        return ["success", "ok", "succeeded", "successful", "done", "marked"].contains(lower)
            || message.contains("成功")
    }

    /// Server messages are shown in a toast; keep them short and single-line.
    private static func cappedMessage(_ message: String?) -> String? {
        guard let message else { return nil }
        let singleLine = message
            .components(separatedBy: .newlines)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !singleLine.isEmpty else { return nil }
        return String(singleLine.prefix(120))
    }

    /// True when a rexxar interests payload really is the interests JSON
    /// (an `interests` array, possibly empty) rather than an error page
    /// or an error object that would parse as "no entries".
    static func isValidRexxarInterestsPayload(data: Data) -> Bool {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        return json["interests"] as? [[String: Any]] != nil
    }

    /// Pure local-list transform applied ONLY after Douban accepted a
    /// write: change the existing entry's status in place (keeping its
    /// rating / comment / marked date, normalizing a hot-list id), insert
    /// a new entry for a subject that was not marked before, or remove
    /// every entry for the subject on unmark. Duplicate entries for the
    /// same subject collapse to the first.
    static func entriesAfterMark(
        _ entries: [DoubanEntry],
        item: MediaItem,
        subjectID: String,
        target: DoubanStatus?,
        markedDateText: String? = nil
    ) -> [DoubanEntry] {
        var result: [DoubanEntry] = []
        var handled = false
        for entry in entries {
            guard extractSubjectID(from: entry.item.id) == subjectID else {
                result.append(entry)
                continue
            }
            guard !handled else { continue }
            handled = true
            guard let target else { continue }
            var updated = entry
            if updated.status != target {
                updated.item.overview = updated.item.overview.replacingOccurrences(
                    of: "来自豆瓣「\(updated.status.displayName)」",
                    with: "来自豆瓣「\(target.displayName)」"
                )
            }
            updated.status = target
            updated.item.id = normalizedItemID(subjectID: subjectID)
            result.append(updated)
        }
        if !handled, let target {
            var newItem = item
            newItem.id = normalizedItemID(subjectID: subjectID)
            // Synced entries carry no playback lines; don't persist any
            // the detail sheet happened to have attached.
            newItem.sourceLines = []
            result.insert(
                DoubanEntry(status: target, item: newItem, markedDateText: markedDateText),
                at: 0
            )
        }
        return result
    }

    /// Whether a strict re-read confirms the write: the subject sits in
    /// the target status, or (unmark) in none of the three lists.
    static func verificationMatches(
        entries: [DoubanEntry],
        subjectID: String,
        target: DoubanStatus?
    ) -> Bool {
        let found = entries.first { extractSubjectID(from: $0.item.id) == subjectID }
        guard let target else { return found == nil }
        return found?.status == target
    }

    /// Fetches full synopsis (`intro`), original title, genres, and metadata line for a Douban subject (no login required).
    func fetchSubjectDetail(id: String, isTV: Bool, cookie: String? = nil) async -> DoubanSubjectDetail? {
        if let cached = await DoubanDetailCache.shared.get(id) {
            return cached
        }
        let endpoints = isTV ? ["tv", "movie"] : ["movie", "tv"]
        let resolvedCookie = cookie?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        for kind in endpoints {
            let urlStr = "https://m.douban.com/rexxar/api/v2/\(kind)/\(id)?for_mobile=1"
            guard let url = URL(string: urlStr) else { continue }
            var req = URLRequest(url: url)
            req.setValue(Self.mobileUA, forHTTPHeaderField: "User-Agent")
            req.setValue("https://m.douban.com/\(kind)/subject/\(id)/", forHTTPHeaderField: "Referer")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            if !resolvedCookie.isEmpty {
                req.setValue(resolvedCookie, forHTTPHeaderField: "Cookie")
            }
            guard let (data, response) = try? await session.data(for: req),
                  let http = response as? HTTPURLResponse else {
                continue
            }
            // Stop immediately on rate-limit / anti-bot instead of hammering the second endpoint.
            if http.statusCode == 403 || http.statusCode == 418 || http.statusCode == 429 {
                return nil
            }
            guard (200..<300).contains(http.statusCode),
                  let detail = Self.parseSubjectDetailJSON(data: data, fallbackID: id) else {
                continue
            }
            if detail.intro != nil {
                await DoubanDetailCache.shared.set(detail, for: id)
            }
            return detail
        }
        return nil
    }

    static func parseSubjectDetailJSON(data: Data, fallbackID: String) -> DoubanSubjectDetail? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let titleStr = json["title"] as? String,
              !titleStr.isEmpty else {
            return nil
        }
        let sid = (json["id"] as? String) ?? fallbackID
        let rawIntro = (json["intro"] as? String)?
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let intro = (rawIntro?.isEmpty == false) ? rawIntro : nil

        let rawOriginal = (json["original_title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let originalTitle = (rawOriginal?.isEmpty == false) ? rawOriginal : nil

        let rawCard = (json["card_subtitle"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cardSubtitle = (rawCard?.isEmpty == false) ? rawCard : nil

        let genres = (json["genres"] as? [String]) ?? []
        let year = (json["year"] as? String).flatMap { Int($0.prefix(4)) }
        var rating: Double?
        if let ratingObj = json["rating"] as? [String: Any],
           let val = ratingObj["value"] as? Double, val > 0 {
            rating = (val * 10).rounded() / 10
        }

        return DoubanSubjectDetail(
            id: sid,
            intro: intro,
            originalTitle: originalTitle,
            genres: genres,
            cardSubtitle: cardSubtitle,
            year: year,
            rating: rating
        )
    }

    func fetchUserSummary(userID: String, cookie: String) async throws -> (nickname: String?, avatarURL: String?) {
        guard let url = URL(string: "https://m.douban.com/rexxar/api/v2/user/\(userID)?for_mobile=1") else {
            return (nil, nil)
        }
        var req = URLRequest(url: url)
        req.setValue(Self.mobileUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://m.douban.com/", forHTTPHeaderField: "Referer")
        if !cookie.isEmpty {
            req.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        let (data, response) = try await session.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            return (nil, nil)
        }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let name = (json["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let rawAvatar = (json["avatar"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (json["large_avatar"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return (name, rawAvatar)
        }
        return (nil, nil)
    }

    private static func decodeHTML(_ str: String) -> String {
        str.replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}

private extension Substring {
    var nonEmptyInt: Int? {
        Int(self)
    }
}

nonisolated struct DoubanSubjectDetail: Sendable, Hashable {
    let id: String
    let intro: String?
    let originalTitle: String?
    let genres: [String]
    let cardSubtitle: String?
    let year: Int?
    let rating: Double?
}

private actor DoubanDetailCache {
    static let shared = DoubanDetailCache()
    private var storage: [String: DoubanSubjectDetail] = [:]
    private var order: [String] = []
    private let maxEntries = 200

    func get(_ id: String) -> DoubanSubjectDetail? {
        storage[id]
    }

    func set(_ detail: DoubanSubjectDetail, for id: String) {
        if storage[id] == nil {
            order.append(id)
        }
        storage[id] = detail
        while order.count > maxEntries {
            let oldest = order.removeFirst()
            storage.removeValue(forKey: oldest)
        }
    }
}
