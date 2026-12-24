import Foundation

nonisolated struct MetadataMatch: Sendable, Hashable {
    var tmdbID: Int?
    var title: String
    var year: Int?
    var rating: Double?
    var overview: String?
    var posterURL: String?
    var backdropURL: String?
    var genres: [String]
    var kind: MediaKind
}

nonisolated struct MetadataService {
    private static let sharedSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        return URLSession(configuration: config)
    }()

    private let session: URLSession

    init(session: URLSession = MetadataService.sharedSession) {
        self.session = session
    }

    /// GET helper with HTTP status validation and one retry on network
    /// errors / 5xx. The public API still returns []/nil on failure (callers
    /// treat metadata as best-effort), but failures are now distinguishable
    /// in the log instead of silently looking like "no match".
    private func fetchData(_ request: URLRequest, label: String) async -> Data? {
        var req = request
        req.timeoutInterval = 10
        for attempt in 0..<2 {
            if attempt > 0 {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return nil }
            }
            do {
                let (data, response) = try await session.data(for: req)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    AppLog.record(.metadata, .error, "\(label) 拉取失败 HTTP \(http.statusCode)")
                    if (http.statusCode >= 500 || http.statusCode == 429), attempt == 0 {
                        continue
                    }
                    return nil
                }
                return data
            } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                    return nil
                }
                AppLog.failure(.metadata, "\(label) 拉取", error)
                if attempt == 1 {
                    return nil
                }
            }
        }
        return nil
    }

    func fetchHomeTrending(mode: MetadataMode, tmdbAPIKey: String, proxyURL: String) async -> [MediaItem] {
        let cleanKey = normalizedAPIKey(tmdbAPIKey)
        guard mode == .tmdb, !cleanKey.isEmpty else { return [] }
        guard var components = tmdbURLComponents(proxyURL: proxyURL, endpointPath: "/trending/all/week") else {
            return []
        }
        var queryItems = components.queryItems ?? []
        queryItems.append(URLQueryItem(name: "language", value: "zh-CN"))
        if !isBearerToken(cleanKey) {
            queryItems.append(URLQueryItem(name: "api_key", value: cleanKey))
        }
        components.queryItems = queryItems
        guard let url = components.url else { return [] }

        var request = URLRequest(url: url)
        if isBearerToken(cleanKey) {
            request.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        }

        guard let data = await fetchData(request, label: "TMDB trending"),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]] else {
            return []
        }

        // Filter out `person` entries before taking top 12 so actors never
        // appear as posterless movies in the Home showcase.
        let mediaOnly = results.filter {
            let t = ($0["media_type"] as? String) ?? ""
            return t == "movie" || t == "tv"
        }

        return mediaOnly.prefix(12).enumerated().compactMap { idx, dict in
            guard let id = dict["id"] as? Int else { return nil }
            let mediaType = (dict["media_type"] as? String) ?? "movie"
            let title = (dict["title"] as? String) ?? (dict["name"] as? String) ?? ""
            guard !title.isEmpty else { return nil }
            let original = (dict["original_title"] as? String) ?? (dict["original_name"] as? String)
            let overview = (dict["overview"] as? String) ?? "点击搜索按钮，查找网盘中的高清资源。"
            let vote = (dict["vote_average"] as? Double).flatMap { $0 > 0 ? ($0 * 10).rounded() / 10 : nil }
            let dateStr = (dict["release_date"] as? String) ?? (dict["first_air_date"] as? String) ?? ""
            let year = Int(dateStr.prefix(4))
            let poster = tmdbImageURL(path: dict["poster_path"] as? String, size: "w780")
            let backdrop = tmdbImageURL(path: dict["backdrop_path"] as? String, size: "w1920")
            let palette = PaletteSeed.cinemaPresets[idx % PaletteSeed.cinemaPresets.count]

            return MediaItem(
                id: "tmdb-\(mediaType)-\(id)",
                title: title,
                subtitle: original,
                year: year,
                kind: mediaType == "tv" ? .series : .movie,
                rating: vote,
                overview: overview.isEmpty ? "暂无简介" : overview,
                genres: [],
                qualityTags: [],
                posterURL: poster,
                backdropURL: backdrop ?? poster,
                tmdbID: id,
                sourceLines: [],
                isDemo: false,
                paletteSeed: palette
            )
        }
    }

    func scrapeMetadata(
        title: String,
        year: Int?,
        mode: MetadataMode,
        tmdbAPIKey: String,
        proxyURL: String
    ) async -> MetadataMatch? {
        if mode == .tmdb, !tmdbAPIKey.isEmpty {
            if let tmdb = await searchTMDB(title: title, year: year, apiKey: tmdbAPIKey, proxyURL: proxyURL) {
                return tmdb
            }
        }
        // Zero-key automatic fallback using public iTunes Search metadata
        return await searchPublicCatalog(title: title, year: year)
    }

    /// Tries clean leading-title candidates extracted from title, subtitle,
    /// and episode filename (in order) and stops at the first hit with a poster.
    func scrapeBestMatch(
        title: String,
        subtitle: String? = nil,
        episodeTitle: String? = nil,
        year: Int? = nil,
        mode: MetadataMode,
        tmdbAPIKey: String,
        proxyURL: String,
        requirePoster: Bool = true
    ) async -> MetadataMatch? {
        let candidates = TitleParser.posterSearchCandidates(
            title: title,
            subtitle: subtitle,
            episodeTitle: episodeTitle,
            year: year
        )
        var fallback: MetadataMatch?
        for candidate in candidates {
            guard !Task.isCancelled else { return fallback }
            guard let match = await scrapeMetadata(
                title: candidate.query,
                year: candidate.year,
                mode: mode,
                tmdbAPIKey: tmdbAPIKey,
                proxyURL: proxyURL
            ) else { continue }
            if match.posterURL != nil {
                return match
            }
            if fallback == nil {
                fallback = match
            }
        }
        return requirePoster ? nil : fallback
    }

    private func searchTMDB(title: String, year: Int?, apiKey: String, proxyURL: String) async -> MetadataMatch? {
        let cleanKey = normalizedAPIKey(apiKey)
        guard !cleanKey.isEmpty,
              var components = tmdbURLComponents(proxyURL: proxyURL, endpointPath: "/search/multi") else {
            return nil
        }
        var items = components.queryItems ?? []
        items.append(contentsOf: [
            URLQueryItem(name: "query", value: title),
            URLQueryItem(name: "language", value: "zh-CN"),
            URLQueryItem(name: "include_adult", value: "false")
        ])
        if !isBearerToken(cleanKey) {
            items.append(URLQueryItem(name: "api_key", value: cleanKey))
        }
        components.queryItems = items
        guard let url = components.url else { return nil }

        var request = URLRequest(url: url)
        if isBearerToken(cleanKey) {
            request.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        }

        guard let data = await fetchData(request, label: "TMDB search"),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]] else {
            return nil
        }

        let filtered = results.filter {
            let t = ($0["media_type"] as? String) ?? ""
            return t == "movie" || t == "tv"
        }
        guard let picked = filtered.first(where: { dict in
            guard let year else { return true }
            let d = (dict["release_date"] as? String) ?? (dict["first_air_date"] as? String) ?? ""
            return d.hasPrefix("\(year)")
        }) ?? filtered.first else {
            return nil
        }

        let id = picked["id"] as? Int
        let mediaType = (picked["media_type"] as? String) ?? "movie"
        let displayTitle = (picked["title"] as? String) ?? (picked["name"] as? String) ?? title
        let dateStr = (picked["release_date"] as? String) ?? (picked["first_air_date"] as? String) ?? ""
        let vote = (picked["vote_average"] as? Double).flatMap { $0 > 0 ? ($0 * 10).rounded() / 10 : nil }
        let overview = (picked["overview"] as? String)
        let poster = tmdbImageURL(path: picked["poster_path"] as? String, size: "w780")
        let backdrop = tmdbImageURL(path: picked["backdrop_path"] as? String, size: "w1920")

        return MetadataMatch(
            tmdbID: id,
            title: displayTitle,
            year: Int(dateStr.prefix(4)) ?? year,
            rating: vote,
            overview: overview?.isEmpty == false ? overview : nil,
            posterURL: poster,
            backdropURL: backdrop ?? poster,
            genres: [],
            kind: mediaType == "tv" ? .series : .movie
        )
    }

    // Zero-key public fallback (Apple iTunes Search API — legal, free, no key required)
    private func searchPublicCatalog(title: String, year: Int?) async -> MetadataMatch? {
        var components = URLComponents(string: "https://itunes.apple.com/search")
        components?.queryItems = [
            URLQueryItem(name: "term", value: title),
            URLQueryItem(name: "country", value: "HK"),
            URLQueryItem(name: "media", value: "movie"),
            URLQueryItem(name: "limit", value: "8")
        ]
        guard let url = components?.url,
              let data = await fetchData(URLRequest(url: url), label: "iTunes catalog search"),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]],
              !results.isEmpty else {
            return nil
        }

        // Validate title similarity so fuzzy description/cast hits on iTunes
        // never overwrite a real movie/TV show with an unrelated poster.
        let targetNorm = normalizeSimilarity(title)
        let titleMatched = results.filter { dict in
            let cand = normalizeSimilarity((dict["trackName"] as? String) ?? (dict["collectionName"] as? String) ?? "")
            guard !cand.isEmpty, !targetNorm.isEmpty else { return false }
            return cand == targetNorm || cand.contains(targetNorm) || targetNorm.contains(cand)
        }
        guard !titleMatched.isEmpty else { return nil }

        let match = titleMatched.first { dict in
            guard let year, let release = dict["releaseDate"] as? String else { return true }
            return release.hasPrefix("\(year)")
        } ?? titleMatched.first

        guard let item = match else { return nil }
        let artRaw = (item["artworkUrl100"] as? String) ?? ""
        let artHigh = artRaw
            .replacingOccurrences(of: "100x100bb", with: "900x900bb")
            .replacingOccurrences(of: "100x100", with: "900x900")
        let release = (item["releaseDate"] as? String) ?? ""
        let genre = (item["primaryGenreName"] as? String)

        return MetadataMatch(
            tmdbID: nil,
            title: (item["trackName"] as? String) ?? title,
            year: Int(release.prefix(4)) ?? year,
            rating: nil,
            overview: (item["longDescription"] as? String) ?? (item["shortDescription"] as? String),
            posterURL: artHigh.isEmpty ? nil : artHigh,
            backdropURL: artHigh.isEmpty ? nil : artHigh,
            genres: genre.map { [$0] } ?? [],
            kind: .movie
        )
    }

    private func normalizeSimilarity(_ text: String) -> String {
        let kept = text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        return String(String.UnicodeScalarView(kept))
    }

    private func tmdbImageURL(path: String?, size: String) -> String? {
        guard let raw = path?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        let normalized = raw.hasPrefix("/") ? raw : "/\(raw)"
        return "https://image.tmdb.org/t/p/\(size)\(normalized)"
    }

    private func normalizedAPIKey(_ raw: String) -> String {
        var key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.lowercased().hasPrefix("bearer ") {
            key = String(key.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return key
    }

    private func tmdbURLComponents(proxyURL: String, endpointPath: String) -> URLComponents? {
        var trimmed = proxyURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            trimmed = "https://api.themoviedb.org/3"
        } else if !trimmed.lowercased().hasPrefix("http://") && !trimmed.lowercased().hasPrefix("https://") {
            trimmed = "https://\(trimmed)"
        }
        guard var comps = URLComponents(string: trimmed) else { return nil }
        var path = comps.path
        while path.hasSuffix("/") { path.removeLast() }
        if !path.hasSuffix("/3") { path += "/3" }
        comps.path = path + endpointPath
        return comps
    }

    private func isBearerToken(_ key: String) -> Bool {
        key.count > 60 && key.contains(".")
    }
}
