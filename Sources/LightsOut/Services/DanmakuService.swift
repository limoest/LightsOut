import CryptoKit
import Foundation

enum DanmakuServiceError: LocalizedError, Sendable {
    case httpAuthFailed(Int)
    case httpError(Int)
    case emptyBody
    case invalidJSON

    var errorDescription: String? {
        switch self {
        case let .httpAuthFailed(code): "接口拒绝访问或鉴权未通过（HTTP \(code)），请检查 AppId/AppSecret 或审核状态"
        case let .httpError(code): "弹幕接口返回错误（HTTP \(code)）"
        case .emptyBody: "弹幕接口返回空内容"
        case .invalidJSON: "弹幕接口返回的数据格式无法识别"
        }
    }
}

nonisolated struct DanmakuService {
    private static let sharedSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 45
        return URLSession(configuration: config)
    }()

    private let session: URLSession

    init(session: URLSession = DanmakuService.sharedSession) {
        self.session = session
    }

    private func ensureValidResponse(data: Data, response: URLResponse) throws {
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 401 || http.statusCode == 403 {
                throw DanmakuServiceError.httpAuthFailed(http.statusCode)
            }
            if http.statusCode >= 400 {
                throw DanmakuServiceError.httpError(http.statusCode)
            }
        }
        guard !data.isEmpty else {
            throw DanmakuServiceError.emptyBody
        }
    }

    func searchAnime(
        keyword: String,
        serverURL: String,
        appID: String,
        appSecret: String
    ) async throws -> [DanmakuSearchAnime] {
        let base = serverURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard var comps = URLComponents(string: "\(base)/api/v2/search/anime") else {
            throw URLError(.badURL)
        }
        comps.queryItems = [URLQueryItem(name: "keyword", value: keyword)]
        guard let url = comps.url else { throw URLError(.badURL) }

        var req = URLRequest(url: url)
        applyAuthHeaders(to: &req, path: "/api/v2/search/anime", appID: appID, appSecret: appSecret)

        let (data, response) = try await session.data(for: req)
        try ensureValidResponse(data: data, response: response)
        return try Self.parseSearchAnimeResponse(data: data)
    }

    func fetchEpisodes(
        animeID: Int,
        serverURL: String,
        appID: String,
        appSecret: String
    ) async throws -> [DanmakuSearchEpisode] {
        let base = serverURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let path = "/api/v2/bangumi/\(animeID)"
        guard let url = URL(string: "\(base)\(path)") else { throw URLError(.badURL) }

        var req = URLRequest(url: url)
        applyAuthHeaders(to: &req, path: path, appID: appID, appSecret: appSecret)

        let (data, response) = try await session.data(for: req)
        try ensureValidResponse(data: data, response: response)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let bangumi = json["bangumi"] as? [String: Any],
              let eps = bangumi["episodes"] as? [[String: Any]] else {
            throw DanmakuServiceError.invalidJSON
        }
        return eps.compactMap { ep in
            guard let id = ep["episodeId"] as? Int,
                  let title = ep["episodeTitle"] as? String else { return nil }
            return DanmakuSearchEpisode(id: id, title: title)
        }
    }

    func fetchComments(
        episodeID: Int,
        serverURL: String,
        appID: String,
        appSecret: String
    ) async throws -> [DanmakuComment] {
        let base = serverURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let path = "/api/v2/comment/\(episodeID)"
        do {
            return try await fetchCommentsOnce(
                base: base,
                path: path,
                withRelated: true,
                timeout: 32,
                appID: appID,
                appSecret: appSecret
            )
        } catch let error as URLError where error.code == .timedOut {
            // `withRelated=true` fans out across multiple upstream platforms
            // and can time out on cold caches; retry once without aggregation.
            AppLog.record(.danmaku, .warning, "弹幕聚合拉取超时，已自动回退单源重试")
            return try await fetchCommentsOnce(
                base: base,
                path: path,
                withRelated: false,
                timeout: 22,
                appID: appID,
                appSecret: appSecret
            )
        }
    }

    private func fetchCommentsOnce(
        base: String,
        path: String,
        withRelated: Bool,
        timeout: TimeInterval,
        appID: String,
        appSecret: String
    ) async throws -> [DanmakuComment] {
        guard var comps = URLComponents(string: "\(base)\(path)") else { throw URLError(.badURL) }
        comps.queryItems = [URLQueryItem(name: "withRelated", value: withRelated ? "true" : "false")]
        guard let url = comps.url else { throw URLError(.badURL) }

        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        applyAuthHeaders(to: &req, path: path, appID: appID, appSecret: appSecret)

        let (data, response) = try await session.data(for: req)
        try ensureValidResponse(data: data, response: response)
        guard let parsed = Self.parseCommentsResponseStrict(data: data) else {
            throw DanmakuServiceError.invalidJSON
        }
        return parsed
    }

    /// Picks the best matching anime/drama from danmaku search results.
    static func pickBestAnime(
        from animes: [DanmakuSearchAnime],
        targetTitle: String,
        year: Int?,
        preferSeries: Bool
    ) -> DanmakuSearchAnime? {
        guard !animes.isEmpty else { return nil }
        let normalizedTarget = TitleParser.stripInvisibleChars(targetTitle).lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)

        func score(_ anime: DanmakuSearchAnime) -> Int {
            var titleScore = 0
            let raw = "\(anime.title) \(anime.typeDescription ?? "")".lowercased()
            let clean = TitleParser.extractLeadingTitle(anime.title).lowercased()
            if clean == normalizedTarget || anime.title.lowercased() == normalizedTarget {
                titleScore = 100
            } else if raw.contains(normalizedTarget) || clean.contains(normalizedTarget) {
                titleScore = 60
            } else if normalizedTarget.contains(clean), clean.count >= 2 {
                titleScore = 40
            }
            // Reject completely unrelated search noise.
            guard titleScore > 0 else { return Int.min }

            var s = titleScore
            if let year, raw.contains("(\(year))") || raw.contains("（\(year)）") || raw.contains("\(year)") {
                s += 30
            }
            if preferSeries {
                if raw.contains("电视剧") || raw.contains("番剧") || raw.contains("动画") || anime.episodes.count > 1 { s += 20 }
                if raw.contains("综艺") || raw.contains("纪录") { s -= 20 }
            } else {
                if raw.contains("电影") || anime.episodes.count == 1 { s += 20 }
            }
            if !anime.episodes.isEmpty { s += 5 }
            return s
        }

        guard let best = animes.max(by: { score($0) < score($1) }), score(best) > 0 else {
            return nil
        }
        return best
    }

    /// Picks the episode matching the target episode number. When watching
    /// episode N > 1, does not silently load episode 1 if N isn't present.
    static func pickBestEpisode(
        from episodes: [DanmakuSearchEpisode],
        episodeNumber: Int?
    ) -> DanmakuSearchEpisode? {
        guard !episodes.isEmpty else { return nil }
        guard let target = episodeNumber, target > 0 else { return episodes.first }
        if let exact = episodes.first(where: { Self.episodeNumber(in: $0.title) == target }) {
            return exact
        }
        if target == 1 { return episodes.first }
        // Index fallback only when episode count covers target and titles are unnumbered
        if target <= episodes.count, episodes.allSatisfy({ Self.episodeNumber(in: $0.title) == nil }) {
            return episodes[target - 1]
        }
        return nil
    }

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

    static func parseSearchAnimeResponse(data: Data) throws -> [DanmakuSearchAnime] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DanmakuServiceError.invalidJSON
        }
        let animes = (json["animes"] as? [[String: Any]]) ?? []
        return animes.compactMap { dict in
            guard let id = dict["animeId"] as? Int,
                  let title = dict["animeTitle"] as? String else { return nil }
            let episodes = (dict["episodes"] as? [[String: Any]] ?? []).compactMap { ep -> DanmakuSearchEpisode? in
                guard let eid = ep["episodeId"] as? Int,
                      let etitle = ep["episodeTitle"] as? String else { return nil }
                return DanmakuSearchEpisode(id: eid, title: etitle)
            }
            return DanmakuSearchAnime(
                id: id,
                title: title,
                typeDescription: dict["typeDescription"] as? String,
                imageURL: dict["imageUrl"] as? String,
                episodes: episodes
            )
        }
    }

    static func parseCommentsResponse(data: Data) -> [DanmakuComment] {
        parseCommentsResponseStrict(data: data) ?? []
    }

    private static func parseCommentsResponseStrict(data: Data) -> [DanmakuComment]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["comments"] as? [[String: Any]] else {
            return nil
        }
        var comments: [DanmakuComment] = []
        comments.reserveCapacity(list.count)
        for (idx, dict) in list.enumerated() {
            guard let msg = dict["m"] as? String,
                  !msg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let p = dict["p"] as? String else { continue }
            let parts = p.split(separator: ",")
            // Reject NaN/inf/negative timestamps: they poison the sort
            // order and the canvas binary search downstream.
            guard let time = parts.first.flatMap({ Double($0) }),
                  time.isFinite, time >= 0 else { continue }
            let modeRaw = parts.count > 1 ? (Int(parts[1]) ?? 1) : 1
            // Skip Bilibili advanced script/JSON danmaku modes (>= 7).
            if modeRaw >= 7 { continue }
            let color: UInt32 = parts.count > 2 ? (UInt32(parts[2]) ?? 0xFFFFFF) : 0xFFFFFF
            comments.append(DanmakuComment(
                id: "dd-\(idx)",
                timeSeconds: time,
                mode: DanmakuMode(rawValue: modeRaw) ?? .scroll,
                colorHex: color,
                text: msg
            ))
        }
        return comments.sorted { $0.timeSeconds < $1.timeSeconds }
    }

    private func applyAuthHeaders(to request: inout URLRequest, path: String, appID: String, appSecret: String) {
        let id = appID.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = appSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !secret.isEmpty else { return }
        let timestamp = Int64(Date().timeIntervalSince1970)
        let payload = "\(id)\(timestamp)\(path)\(secret)"
        let digest = SHA256.hash(data: Data(payload.utf8))
        let signature = Data(digest).base64EncodedString()
        request.setValue(id, forHTTPHeaderField: "X-AppId")
        request.setValue("\(timestamp)", forHTTPHeaderField: "X-Timestamp")
        request.setValue(signature, forHTTPHeaderField: "X-Signature")
    }
}
