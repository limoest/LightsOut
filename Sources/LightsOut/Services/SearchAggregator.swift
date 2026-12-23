import Foundation

private actor PanSouAuthCache {
    static let shared = PanSouAuthCache()

    struct CachedToken: Sendable {
        let token: String
        let expiresAt: Date
    }

    private var entries: [String: CachedToken] = [:]

    func token(for key: String) -> String? {
        guard let entry = entries[key] else { return nil }
        // Refresh 60 seconds before expiry
        guard entry.expiresAt.timeIntervalSinceNow > 60 else {
            entries.removeValue(forKey: key)
            return nil
        }
        return entry.token
    }

    func set(_ token: String, expiresAt: Date, for key: String) {
        entries[key] = CachedToken(token: token, expiresAt: expiresAt)
    }

    func clear(for key: String) {
        entries.removeValue(forKey: key)
    }
}

private enum SearchSourceError: LocalizedError {
    case authRequired
    case authFailed(String)
    case httpError(Int)
    case timedOut
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .authRequired: "该搜索源已开启认证，请在编辑里填入「账号:密码」或 Token"
        case let .authFailed(msg): "搜索源认证失败：\(msg)"
        case let .httpError(code): "搜索源返回错误（HTTP \(code)）"
        case .timedOut: "搜索源响应超时（已跳过）"
        case .invalidResponse: "搜索源返回内容无法识别（接口可能已失效）"
        }
    }
}

nonisolated struct SearchAggregator {
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        self.session = URLSession(configuration: config)
    }

    func searchAll(
        keyword: String,
        sources: [SearchSourceConfig],
        onlyQuark: Bool
    ) async -> (results: [NetdiskResult], errors: [String]) {
        let active = sources.filter(\.isEnabled)
        guard !active.isEmpty else { return ([], []) }

        var allResults: [NetdiskResult] = []
        var errors: [String] = []

        await withTaskGroup(of: (String, Result<[NetdiskResult], Error>).self) { group in
            for source in active {
                group.addTask {
                    do {
                        let items = try await searchWithDeadline(keyword: keyword, source: source, onlyQuark: onlyQuark)
                        return (source.name, .success(items))
                    } catch {
                        return (source.name, .failure(error))
                    }
                }
            }
            for await (name, outcome) in group {
                switch outcome {
                case let .success(items):
                    allResults.append(contentsOf: items)
                case let .failure(error):
                    // Source name + error kind only; never the source URL
                    // or its credentials.
                    AppLog.failure(.search, "搜索源「\(name)」", error)
                    errors.append("\(name)：\(error.localizedDescription)")
                }
            }
        }

        let deduped = Self.deduplicated(allResults)

        // Title/year relevance dominates; provider and quality only break
        // ties between equally relevant results.
        let ranked = deduped.sorted { lhs, rhs in
            let lScore = Self.score(lhs, keyword: keyword)
            let rScore = Self.score(rhs, keyword: keyword)
            if lScore != rScore { return lScore > rScore }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
        return (ranked, errors)
    }

    func search(keyword: String, source: SearchSourceConfig, onlyQuark: Bool) async throws -> [NetdiskResult] {
        switch source.type {
        case .panSou:
            return try await searchPanSou(keyword: keyword, source: source, onlyQuark: onlyQuark)
        case .cmsJSON:
            return try await searchCMS(keyword: keyword, source: source, onlyQuark: onlyQuark)
        }
    }

    /// Single-source deadline so one slow source cannot hold up the whole
    /// search page. The timed-out source is reported in `searchAll`'s errors
    /// (named, with a timeout message) while other sources' results return
    /// normally. Kept at 10s: PanSou may need a login round-trip first.
    private func searchWithDeadline(keyword: String, source: SearchSourceConfig, onlyQuark: Bool) async throws -> [NetdiskResult] {
        try await withThrowingTaskGroup(of: [NetdiskResult].self) { group in
            group.addTask {
                try await search(keyword: keyword, source: source, onlyQuark: onlyQuark)
            }
            group.addTask {
                try await Task.sleep(for: .seconds(10))
                throw SearchSourceError.timedOut
            }
            guard let first = try await group.next() else {
                throw SearchSourceError.invalidResponse
            }
            group.cancelAll()
            return first
        }
    }

    /// GET helper: validates HTTP status and retries once on network
    /// errors / 5xx. Only used for idempotent GETs, never for login or
    /// other write operations.
    private func getDataWithRetry(_ request: URLRequest) async throws -> Data {
        var lastError: Error = SearchSourceError.invalidResponse
        for attempt in 0..<2 {
            if attempt > 0 {
                try await Task.sleep(for: .milliseconds(350))
            }
            do {
                let (data, response) = try await session.data(for: request)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    throw SearchSourceError.httpError(http.statusCode)
                }
                return data
            } catch let error as SearchSourceError {
                lastError = error
                // Only 5xx is worth a retry; 4xx will fail the same way.
                if case let .httpError(code) = error, code >= 500, attempt == 0 {
                    continue
                }
                throw error
            } catch {
                lastError = error
                if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                    throw error
                }
                if attempt == 1 {
                    throw error
                }
            }
        }
        throw lastError
    }

    func testSource(_ source: SearchSourceConfig) async -> (ok: Bool, latencyMs: Int, message: String) {
        let start = Date()
        do {
            let trimmed = source.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let _ = URL(string: trimmed) else {
                return (false, 0, "地址格式不正确")
            }
            switch source.type {
            case .panSou:
                let base = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let healthURL = base.hasSuffix("/api/search")
                    ? base.replacingOccurrences(of: "/api/search", with: "/api/health")
                    : "\(base)/api/health"
                var authEnabled = false
                var healthOK = false
                if let url = URL(string: healthURL) {
                    var req = URLRequest(url: url)
                    req.timeoutInterval = 8
                    let (data, resp) = try await session.data(for: req)
                    if let http = resp as? HTTPURLResponse, (200..<400).contains(http.statusCode) {
                        healthOK = true
                        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                           let enabled = json["auth_enabled"] as? Bool {
                            authEnabled = enabled
                        }
                    }
                }
                if healthOK && !authEnabled {
                    let ms = Int(Date().timeIntervalSince(start) * 1000)
                    return (true, ms, "连接正常")
                }
                // If auth is enabled on PanSou, verify login + search actually work so test never fakes green.
                if authEnabled && source.authToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let ms = Int(Date().timeIntervalSince(start) * 1000)
                    return (false, ms, "已开启认证，请在编辑里填入「账号:密码」")
                }
                let items = try await searchPanSou(keyword: "测试", source: source, onlyQuark: false)
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                return (true, ms, "连接正常（\(items.count) 条）")

            case .cmsJSON:
                let items = try await searchCMS(keyword: "电影", source: source, onlyQuark: false)
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                return (true, ms, "响应正常（\(items.count) 条）")
            }
        } catch {
            AppLog.record(.search, .warning, "搜索源测试「\(source.name)」失败：\(error.localizedDescription)")
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            return (false, ms, error.localizedDescription)
        }
    }

    // MARK: - PanSou API Parser

    static func parseCredentialPair(_ raw: String) -> (username: String, password: String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let sep = trimmed.firstIndex(of: ":") else { return nil }
        let user = String(trimmed[..<sep]).trimmingCharacters(in: .whitespacesAndNewlines)
        let pass = String(trimmed[trimmed.index(after: sep)...])
        guard !user.isEmpty, !pass.isEmpty, !user.contains(" ") else { return nil }
        return (user, pass)
    }

    private func resolvePanSouBearerToken(
        base: String,
        source: SearchSourceConfig,
        forceRefresh: Bool = false
    ) async throws -> String? {
        let raw = source.authToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }

        guard let creds = Self.parseCredentialPair(raw) else {
            // Already a Bearer / JWT token
            return raw
        }

        let cacheKey = "\(base)::\(creds.username)"
        if !forceRefresh, let cached = await PanSouAuthCache.shared.token(for: cacheKey) {
            return cached
        }

        let loginEndpoint = base.hasSuffix("/api/search")
            ? base.replacingOccurrences(of: "/api/search", with: "/api/auth/login")
            : "\(base)/api/auth/login"
        guard let url = URL(string: loginEndpoint) else {
            throw URLError(.badURL)
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 10
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "username": creds.username,
            "password": creds.password
        ])

        let (data, response) = try await session.data(for: req)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw SearchSourceError.authFailed(msg ?? "HTTP \(http.statusCode)")
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["token"] as? String, !token.isEmpty else {
            throw SearchSourceError.authFailed("未返回有效令牌")
        }

        let expiresAt: Date
        if let ts = json["expires_at"] as? TimeInterval, ts > Date().timeIntervalSince1970 {
            expiresAt = Date(timeIntervalSince1970: ts)
        } else if let tsInt = json["expires_at"] as? Int, TimeInterval(tsInt) > Date().timeIntervalSince1970 {
            expiresAt = Date(timeIntervalSince1970: TimeInterval(tsInt))
        } else {
            expiresAt = Date().addingTimeInterval(3600)
        }
        await PanSouAuthCache.shared.set(token, expiresAt: expiresAt, for: cacheKey)
        return token
    }

    private func searchPanSou(
        keyword: String,
        source: SearchSourceConfig,
        onlyQuark: Bool,
        hasRetriedAuth: Bool = false
    ) async throws -> [NetdiskResult] {
        let base = source.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let endpoint = base.hasSuffix("/api/search") ? base : "\(base)/api/search"
        guard let url = URL(string: endpoint) else {
            throw URLError(.badURL)
        }

        var body: [String: Any] = [
            "kw": keyword,
            "res": "merge",
            "src": "all"
        ]
        if onlyQuark || source.onlyQuark {
            body["cloud_types"] = ["quark"]
        }
        let channels = source.customChannels
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if !channels.isEmpty {
            body["channels"] = channels
        }

        let bearerToken = try await resolvePanSouBearerToken(base: base, source: source, forceRefresh: hasRetriedAuth)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let bearerToken {
            request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 401 {
                if !hasRetriedAuth, let creds = Self.parseCredentialPair(source.authToken) {
                    await PanSouAuthCache.shared.clear(for: "\(base)::\(creds.username)")
                    return try await searchPanSou(keyword: keyword, source: source, onlyQuark: onlyQuark, hasRetriedAuth: true)
                }
                if source.authToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    throw SearchSourceError.authRequired
                }
                if Self.parseCredentialPair(source.authToken) == nil && !source.authToken.contains(".") {
                    throw SearchSourceError.authFailed("若为账号密码认证，请填写「账号:密码」（如 admin:密码）")
                }
                throw SearchSourceError.authFailed("令牌或账号密码无效")
            }
            if http.statusCode >= 400 {
                // Fallback to GET if server doesn't accept POST
                return try await searchPanSouGET(endpoint: endpoint, keyword: keyword, source: source, bearerToken: bearerToken, onlyQuark: onlyQuark)
            }
        }
        guard (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else {
            throw SearchSourceError.invalidResponse
        }
        return Self.parsePanSouResponse(data: data, sourceName: source.name, onlyQuark: onlyQuark || source.onlyQuark)
    }

    private func searchPanSouGET(
        endpoint: String,
        keyword: String,
        source: SearchSourceConfig,
        bearerToken: String?,
        onlyQuark: Bool
    ) async throws -> [NetdiskResult] {
        guard var comps = URLComponents(string: endpoint) else { throw URLError(.badURL) }
        var items = [URLQueryItem(name: "kw", value: keyword), URLQueryItem(name: "res", value: "merge")]
        if onlyQuark || source.onlyQuark {
            items.append(URLQueryItem(name: "cloud_types", value: "quark"))
        }
        comps.queryItems = items
        guard let url = comps.url else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        if let bearerToken {
            req.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        }
        let data: Data
        do {
            data = try await getDataWithRetry(req)
        } catch SearchSourceError.httpError(401) {
            throw source.authToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? SearchSourceError.authRequired
                : SearchSourceError.authFailed("令牌或账号密码无效")
        }
        guard (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else {
            throw SearchSourceError.invalidResponse
        }
        return Self.parsePanSouResponse(data: data, sourceName: source.name, onlyQuark: onlyQuark || source.onlyQuark)
    }

    static func parsePanSouResponse(data: Data, sourceName: String, onlyQuark: Bool) -> [NetdiskResult] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let dataNode = (root["data"] as? [String: Any]) ?? root

        var rawItems: [[String: Any]] = []
        if let merged = dataNode["merged_by_type"] as? [String: Any] {
            for (typeKey, value) in merged {
                guard let arr = value as? [[String: Any]] else { continue }
                for var entry in arr {
                    if entry["cloud_type"] == nil {
                        entry["cloud_type"] = typeKey
                    }
                    rawItems.append(entry)
                }
            }
        }
        if rawItems.isEmpty, let list = dataNode["results"] as? [[String: Any]] {
            // PanSou raw results can contain nested `links` arrays
            for entry in list {
                if let links = entry["links"] as? [[String: Any]], !links.isEmpty {
                    let outerTitle = (entry["title"] as? String) ?? ""
                    let outerTime = (entry["datetime"] as? String) ?? (entry["time"] as? String)
                    let outerChannel = (entry["channel"] as? String) ?? sourceName
                    for link in links {
                        var flat = link
                        if (flat["title"] as? String)?.isEmpty ?? true {
                            flat["title"] = (link["work_title"] as? String) ?? outerTitle
                        }
                        if flat["time"] == nil { flat["time"] = outerTime }
                        if flat["source"] == nil { flat["source"] = outerChannel }
                        rawItems.append(flat)
                    }
                } else {
                    rawItems.append(entry)
                }
            }
        }

        var results: [NetdiskResult] = []
        for (idx, dict) in rawItems.enumerated() {
            let url = (dict["url"] as? String) ?? (dict["link"] as? String) ?? ""
            guard !url.isEmpty else { continue }
            let rawTitle = (dict["note"] as? String)?.nonEmpty
                ?? (dict["title"] as? String)?.nonEmpty
                ?? (dict["work_title"] as? String)?.nonEmpty
                ?? "未命名资源"
            let cloudTypeText = ((dict["cloud_type"] as? String) ?? (dict["type"] as? String) ?? "").lowercased()
            let provider: CloudDriveProvider
            if cloudTypeText.contains("quark") || cloudTypeText.contains("夸克") {
                provider = .quark
            } else if cloudTypeText.contains("ali") || cloudTypeText.contains("阿里") {
                provider = .aliyun
            } else if cloudTypeText.contains("uc") {
                provider = .uc
            } else if cloudTypeText.contains("baidu") || cloudTypeText.contains("百度") {
                provider = .baidu
            } else if cloudTypeText.contains("115") {
                provider = .drive115
            } else if cloudTypeText.contains("123") {
                provider = .drive123
            } else {
                provider = TitleParser.detectProvider(from: url)
            }

            if onlyQuark && provider != .quark { continue }

            let parsed = TitleParser.parse(rawTitle)
            let code = (dict["password"] as? String)?.nonEmpty ?? (dict["code"] as? String)?.nonEmpty
            let size = (dict["size"] as? String)?.nonEmpty
            let time = (dict["datetime"] as? String)?.nonEmpty ?? (dict["time"] as? String)?.nonEmpty
            let itemSource = (dict["source"] as? String)?.nonEmpty ?? sourceName

            results.append(NetdiskResult(
                // StableID instead of hashValue: hashValue is randomized per
                // launch, so the same result would get a new ID every time
                // the app restarts (breaking history/favorite matching).
                id: StableID.stableID(prefix: "ps-\(sourceName)-\(idx)", value: url),
                title: rawTitle,
                cleanTitle: parsed.cleanTitle,
                shareURL: url,
                directPlayURL: nil,
                passcode: code,
                provider: provider,
                sourceName: itemSource,
                qualityTags: parsed.qualityTags,
                sizeText: size,
                updatedAtText: time,
                posterURL: nil,
                year: parsed.year,
                overview: nil,
                rawEpisodes: []
            ))
        }
        return results
    }

    // MARK: - CMS JSON Parser (AppleCMS / TVBox type=1)

    private func searchCMS(keyword: String, source: SearchSourceConfig, onlyQuark: Bool) async throws -> [NetdiskResult] {
        guard var comps = URLComponents(string: source.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw URLError(.badURL)
        }
        var items = comps.queryItems ?? []
        items.removeAll { $0.name == "ac" || $0.name == "wd" }
        items.append(URLQueryItem(name: "ac", value: "detail"))
        items.append(URLQueryItem(name: "wd", value: keyword))
        comps.queryItems = items
        guard let url = comps.url else { throw URLError(.badURL) }

        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        if !source.authToken.isEmpty {
            req.setValue("Bearer \(source.authToken)", forHTTPHeaderField: "Authorization")
        }
        // Status-checked + one retry on network error / 5xx, so a dead CMS
        // source surfaces in searchAll's errors instead of looking like
        // "no results".
        let data = try await getDataWithRetry(req)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["list"] is [[String: Any]] else {
            throw SearchSourceError.invalidResponse
        }
        return Self.parseCMSResponse(data: data, sourceName: source.name, onlyQuark: onlyQuark || source.onlyQuark)
    }

    static func parseCMSResponse(data: Data, sourceName: String, onlyQuark: Bool) -> [NetdiskResult] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["list"] as? [[String: Any]] else {
            return []
        }

        var results: [NetdiskResult] = []
        for entry in list {
            let vodName = (entry["vod_name"] as? String) ?? "未命名"
            let pic = (entry["vod_pic"] as? String)?.nonEmpty
            let yearStr = (entry["vod_year"] as? String) ?? ""
            let year = Int(yearStr.prefix(4))
            let remarks = (entry["vod_remarks"] as? String)?.nonEmpty
            let content = (entry["vod_content"] as? String)?.replacing(#/<[^>]+>/#, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            let time = (entry["vod_time"] as? String)?.nonEmpty
            let playURLRaw = (entry["vod_play_url"] as? String) ?? ""
            let playFromRaw = (entry["vod_play_from"] as? String) ?? ""

            let playGroups = playURLRaw.components(separatedBy: "$$$")
            let fromGroups = playFromRaw.components(separatedBy: "$$$")

            var episodes: [MediaEpisode] = []
            var shareURL: String?
            var detectedProvider: CloudDriveProvider = .other

            // Prefer Quark share group if present
            var chosenIndex = 0
            for (idx, group) in playGroups.enumerated() {
                if group.lowercased().contains("pan.quark.cn") {
                    chosenIndex = idx
                    break
                }
                if idx < fromGroups.count && fromGroups[idx].lowercased().contains("quark") {
                    chosenIndex = idx
                    break
                }
            }

            if chosenIndex < playGroups.count {
                let pairs = playGroups[chosenIndex].components(separatedBy: "#")
                for (epIdx, pair) in pairs.enumerated() {
                    let kv = pair.components(separatedBy: "$")
                    let epTitle = kv.count >= 2 ? kv[0] : "第\(epIdx + 1)集"
                    let epURL = kv.count >= 2 ? kv[1] : kv[0]
                    guard epURL.hasPrefix("http") else { continue }
                    if shareURL == nil && epURL.contains("pan.quark.cn") {
                        shareURL = epURL
                        detectedProvider = .quark
                    } else if detectedProvider == .other {
                        detectedProvider = TitleParser.detectProvider(from: epURL)
                    }
                    episodes.append(MediaEpisode(
                        id: "cms-ep-\(epIdx)",
                        index: epIdx + 1,
                        title: epTitle,
                        streamURL: epURL.contains("pan.quark.cn") ? nil : epURL
                    ))
                }
            }

            if onlyQuark && detectedProvider != .quark {
                continue
            }

            let parsed = TitleParser.parse("\(vodName) \(remarks ?? "")")
            // Deterministic fallback when the source gives no vod_id:
            // a random UUID would make the same result a new ID on
            // every search, breaking history/favorite matching.
            let vodID = (entry["vod_id"]).map { "\($0)" }
                ?? StableID.stableID(prefix: "", components: [sourceName, vodName, playURLRaw])

            results.append(NetdiskResult(
                id: "cms-\(sourceName)-\(vodID)",
                title: vodName + (remarks.map { " (\($0))" } ?? ""),
                cleanTitle: parsed.cleanTitle,
                shareURL: shareURL,
                directPlayURL: shareURL == nil ? episodes.first?.streamURL : nil,
                passcode: nil,
                provider: detectedProvider,
                sourceName: sourceName,
                qualityTags: parsed.qualityTags,
                sizeText: remarks,
                updatedAtText: time,
                posterURL: pic,
                year: year ?? parsed.year,
                overview: content?.nonEmpty,
                rawEpisodes: episodes
            ))
        }
        return results
    }

    /// Deduplicate by share URL or (source + title + year). The year is
    /// part of the key so same-named titles from different years (remakes,
    /// new seasons) are never merged into one another. Pure and internal
    /// so the merge rules are unit-testable.
    static func deduplicated(_ results: [NetdiskResult]) -> [NetdiskResult] {
        var seen = Set<String>()
        return results.filter { item in
            let key = item.shareURL ?? item.directPlayURL
                ?? "\(item.sourceName)::\(item.cleanTitle)::\(item.year.map(String.init) ?? "unknown")"
            return seen.insert(key).inserted
        }
    }

    /// Relevance-first ranking: an exact title match must always outrank a
    /// merely-related 4K result, so title/year weights are an order of
    /// magnitude above provider/quality weights. Pure and internal so the
    /// ranking rules are unit-testable.
    static func score(_ result: NetdiskResult, keyword: String) -> Int {
        var total = 0

        let query = Self.normalizedForMatch(keyword)
        let clean = Self.normalizedForMatch(result.cleanTitle)
        let raw = Self.normalizedForMatch(result.title)
        if !query.isEmpty {
            if clean == query || raw == query {
                total += 1000
            } else if clean.hasPrefix(query) {
                total += 650
            } else if clean.contains(query) {
                total += 450
            } else if raw.contains(query) {
                total += 300
            } else if query.contains(clean), clean.count >= 2 {
                total += 180
            }
            // Shorter clean titles are closer to the query (fewer suffixes
            // like 解说/合集), so they edge out longer ones at equal match.
            if clean.contains(query) {
                total += max(0, 60 - clean.count * 2)
            }
        }

        // A year typed in the query is a strong intent signal: matching
        // year jumps up, a different known year drops below unknown.
        if let queryYear = Self.year(in: keyword) {
            if result.year == queryYear {
                total += 350
            } else if result.year != nil {
                total -= 250
            }
        }

        if result.provider == .quark { total += 50 }
        if result.qualityTags.contains("4K") { total += 20 }
        if result.qualityTags.contains("原画") { total += 15 }
        if result.qualityTags.contains("杜比") { total += 12 }
        if result.qualityTags.contains("HDR") { total += 10 }
        if result.qualityTags.contains("1080P") { total += 5 }
        if result.qualityTags.contains("全集") { total += 4 }
        return total
    }

    /// Lowercases and strips spaces/punctuation so "三 体：" matches "三体".
    private static func normalizedForMatch(_ text: String) -> String {
        let kept = text.lowercased().unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0)
        }
        return String(String.UnicodeScalarView(kept))
    }

    private static func year(in text: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: #"(19|20)\d{2}"#) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let yearRange = Range(match.range, in: text) else { return nil }
        return Int(text[yearRange])
    }
}

private extension String {
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

nonisolated enum SearchSourceImporter {
    /// Auto-detects PanSou URLs, CMS JSON URLs, multi-line URL lists, or common JSON source configs
    /// so users can paste anything in one click and import immediately.
    static func parse(_ raw: String) -> [SearchSourceConfig] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        // 1. Try JSON formats first
        if (trimmed.hasPrefix("{") || trimmed.hasPrefix("[")),
           let data = trimmed.data(using: .utf8) {
            if let decoded = try? JSONDecoder().decode([SearchSourceConfig].self, from: data), !decoded.isEmpty {
                return deduplicated(decoded)
            }
            if let obj = try? JSONSerialization.jsonObject(with: data) {
                let parsed = parseGenericJSON(obj)
                if !parsed.isEmpty {
                    return deduplicated(parsed)
                }
            }
        }

        // 2. Fallback: extract all http/https URLs from plain text (supports single or multi-line paste)
        guard let regex = try? NSRegularExpression(pattern: #"https?://[^\s,;"'<>]+"#) else {
            return []
        }
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        let configs = regex.matches(in: trimmed, range: range).compactMap { match -> SearchSourceConfig? in
            guard let urlRange = Range(match.range, in: trimmed) else { return nil }
            let urlStr = String(trimmed[urlRange])
                .trimmingCharacters(in: CharacterSet(charactersIn: ".,;)]}"))
            guard URL(string: urlStr)?.host != nil else { return nil }
            return SearchSourceConfig(
                name: inferName(for: urlStr),
                baseURL: urlStr,
                type: inferType(for: urlStr),
                onlyQuark: true
            )
        }
        return deduplicated(configs)
    }

    static func inferType(for urlString: String) -> SearchSourceType {
        let lower = urlString.lowercased()
        if lower.contains("provide/vod")
            || lower.contains("api.php")
            || lower.contains("at/json")
            || lower.contains("ac=list")
            || lower.contains("ac=videolist") {
            return .cmsJSON
        }
        return .panSou
    }

    static func inferName(for urlString: String) -> String {
        guard let host = URL(string: urlString)?.host, !host.isEmpty else {
            return "自定义搜索源"
        }
        if host == "127.0.0.1" || host == "localhost" {
            return "本地搜索服务"
        }
        return host.replacingOccurrences(of: "www.", with: "")
    }

    private static func parseGenericJSON(_ obj: Any) -> [SearchSourceConfig] {
        if let arr = obj as? [[String: Any]] {
            return arr.compactMap(configFromDict)
        }
        if let dict = obj as? [String: Any] {
            for key in ["sites", "sources", "data", "list", "apis"] {
                if let nested = dict[key] as? [[String: Any]] {
                    let items = nested.compactMap(configFromDict)
                    if !items.isEmpty { return items }
                }
            }
            if let single = configFromDict(dict) {
                return [single]
            }
        }
        return []
    }

    private static func configFromDict(_ dict: [String: Any]) -> SearchSourceConfig? {
        let urlCandidates = [
            dict["baseURL"] as? String,
            dict["api"] as? String,
            dict["url"] as? String,
            dict["endpoint"] as? String
        ].compactMap { $0?.nonEmpty }

        guard let rawURL = urlCandidates.first(where: {
            $0.lowercased().hasPrefix("http://") || $0.lowercased().hasPrefix("https://")
        }) else {
            return nil
        }

        let name = (dict["name"] as? String)?.nonEmpty
            ?? (dict["title"] as? String)?.nonEmpty
            ?? inferName(for: rawURL)

        let rawType = ((dict["type"] as? String) ?? "").lowercased()
        let inferred: SearchSourceType
        if rawType.contains("cms") {
            inferred = .cmsJSON
        } else if rawType.contains("pansou") {
            inferred = .panSou
        } else {
            inferred = inferType(for: rawURL)
        }

        return SearchSourceConfig(
            name: name,
            baseURL: rawURL,
            type: inferred,
            isEnabled: (dict["isEnabled"] as? Bool) ?? true,
            authToken: (dict["authToken"] as? String) ?? (dict["token"] as? String) ?? "",
            onlyQuark: (dict["onlyQuark"] as? Bool) ?? true,
            customChannels: (dict["customChannels"] as? String) ?? ""
        )
    }

    private static func deduplicated(_ list: [SearchSourceConfig]) -> [SearchSourceConfig] {
        var seen = Set<String>()
        return list.filter { item in
            let key = item.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
            return seen.insert(key).inserted
        }
    }
}
