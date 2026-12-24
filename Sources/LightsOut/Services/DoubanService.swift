import Foundation

enum DoubanError: LocalizedError, Sendable {
    case missingUserIDOrCookie
    case authExpired
    case verificationRequired
    case networkFailure(String)
    case emptyOrPrivate

    var errorDescription: String? {
        switch self {
        case .missingUserIDOrCookie: "请先登录豆瓣账号，或填写你的豆瓣 ID / 主页链接"
        case .authExpired: "豆瓣登录状态已失效，请重新登录"
        case .verificationRequired: "豆瓣触发了访问验证，请在登录窗口中手动完成验证后再试"
        case let .networkFailure(msg): "请求豆瓣失败：\(msg)"
        case .emptyOrPrivate: "没有读到影视条目，可能列表为空或设为私密（登录后可读取全部私密标记）"
        }
    }
}

/// Read-only local Douban movie/TV sync across ALL statuses: 想看 (wish) / 在看 (do) / 看过 (collect).
/// Note: Douban does not offer a public personal OAuth API, so this supports:
/// 1) Mobile web JSON endpoint (`m.douban.com/rexxar/api/v2/user/{id}/interests?type=movie&status=...`)
/// 2) Desktop HTML fallback (`movie.douban.com/people/{id}/{wish|do|collect}`)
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

    /// Syncs all three statuses (想看 / 在看 / 看过) in parallel batches and merges cleanly.
    func fetchAllInterests(
        userID: String?,
        cookie: String?,
        statuses: [DoubanStatus] = DoubanStatus.allCases
    ) async throws -> (profile: DoubanAccountProfile, entries: [DoubanEntry]) {
        let resolvedCookie = cookie?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedID = userID.flatMap(Self.extractUserID)
            ?? Self.extractDBCL2UserID(from: resolvedCookie)

        guard let uid = resolvedID, !uid.isEmpty else {
            throw DoubanError.missingUserIDOrCookie
        }

        var allEntries: [DoubanEntry] = []
        var firstBlockingError: DoubanError?

        for status in statuses {
            do {
                let fetched = try await fetchStatusEntries(userID: uid, cookie: resolvedCookie, status: status)
                allEntries.append(contentsOf: fetched)
            } catch let err as DoubanError {
                if case .authExpired = err { throw err }
                if case .verificationRequired = err { throw err }
                if firstBlockingError == nil { firstBlockingError = err }
            } catch {
                if firstBlockingError == nil {
                    firstBlockingError = .networkFailure(error.localizedDescription)
                }
            }
        }

        // Deduplicate by item id (if an entry ever appears twice, keep priority: watching > wish > watched)
        var deduped: [String: DoubanEntry] = [:]
        for entry in allEntries {
            if let existing = deduped[entry.id] {
                if statusPriority(entry.status) > statusPriority(existing.status) {
                    deduped[entry.id] = entry
                }
            } else {
                deduped[entry.id] = entry
            }
        }

        let ordered = Array(deduped.values).sorted { lhs, rhs in
            if lhs.status != rhs.status {
                return statusPriority(lhs.status) > statusPriority(rhs.status)
            }
            return (lhs.markedDateText ?? "") > (rhs.markedDateText ?? "")
        }

        guard !ordered.isEmpty else {
            throw firstBlockingError ?? .emptyOrPrivate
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

    private func statusPriority(_ status: DoubanStatus) -> Int {
        switch status {
        case .watching: 3
        case .wish: 2
        case .watched: 1
        }
    }

    private func fetchStatusEntries(userID: String, cookie: String, status: DoubanStatus) async throws -> [DoubanEntry] {
        var collected: [DoubanEntry] = []
        var usedRexxar = false
        var start = 0
        let maxItems = 1000
        let pageSize = 50
        var emptyStreak = 0

        while start < maxItems {
            try Task.checkCancellation()
            do {
                let page = try await fetchRexxarPage(
                    userID: userID,
                    cookie: cookie,
                    status: status,
                    start: start,
                    count: pageSize
                )
                usedRexxar = true
                if page.entries.isEmpty {
                    emptyStreak += 1
                    if emptyStreak >= 2 || start >= page.total { break }
                    start += pageSize
                    continue
                }
                emptyStreak = 0
                collected.append(contentsOf: page.entries)
                start += pageSize
                if start >= page.total || page.total == 0 {
                    break
                }
                try await Task.sleep(for: .milliseconds(120))
            } catch let err as DoubanError {
                if case .authExpired = err { throw err }
                if case .verificationRequired = err { throw err }
                // If we already fetched earlier pages, abort the sync rather than
                // returning a truncated list that would erase local entries.
                if start > 0 { throw err }
                break
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if start > 0 { throw DoubanError.networkFailure(error.localizedDescription) }
                break
            }
        }

        // Only fall back to desktop HTML if Rexxar itself failed — never when
        // Rexxar succeeded and legitimately returned 0 items (e.g. empty "在看").
        if !usedRexxar {
            let htmlEntries = try await fetchDesktopHTML(userID: userID, cookie: cookie, status: status)
            if !htmlEntries.isEmpty {
                collected = htmlEntries
            }
        }
        return collected
    }

    private func fetchRexxarPage(
        userID: String,
        cookie: String,
        status: DoubanStatus,
        start: Int,
        count: Int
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
            let (data, response) = try await session.data(for: req)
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
            if let text = String(data: data.prefix(512), encoding: .utf8),
               text.contains("sec.douban.com") || text.contains("有异常请求从你的 IP 发出") {
                throw DoubanError.verificationRequired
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
            let rawID = (dict["id"] as? String)
                ?? (dict["id"] as? Int).map(String.init)
                ?? title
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
