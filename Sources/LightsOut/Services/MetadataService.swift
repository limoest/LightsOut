import Foundation
import OSLog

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
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        self.session = URLSession(configuration: config)
    }

    private static let log = os.Logger(subsystem: "LightsOut", category: "Metadata")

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
            }
            do {
                let (data, response) = try await session.data(for: req)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    Self.log.error("\(label, privacy: .public) failed with HTTP \(http.statusCode)")
                    if http.statusCode >= 500, attempt == 0 {
                        continue
                    }
                    return nil
                }
                return data
            } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                    return nil
                }
                Self.log.error("\(label, privacy: .public) request failed: \(error.localizedDescription, privacy: .public)")
                if attempt == 1 {
                    return nil
                }
            }
        }
        return nil
    }

    func fetchHomeTrending(mode: MetadataMode, tmdbAPIKey: String, proxyURL: String) async -> [MediaItem] {
        guard mode == .tmdb, !tmdbAPIKey.isEmpty else { return [] }
        let base = normalizedTMDBBase(proxyURL: proxyURL)
        var components = URLComponents(string: "\(base)/trending/all/week")
        var queryItems = [URLQueryItem(name: "language", value: "zh-CN")]
        if !isBearerToken(tmdbAPIKey) {
            queryItems.append(URLQueryItem(name: "api_key", value: tmdbAPIKey))
        }
        components?.queryItems = queryItems
        guard let url = components?.url else { return [] }

        var request = URLRequest(url: url)
        if isBearerToken(tmdbAPIKey) {
            request.setValue("Bearer \(tmdbAPIKey)", forHTTPHeaderField: "Authorization")
        }

        guard let data = await fetchData(request, label: "TMDB trending"),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]] else {
            return []
        }

        return results.prefix(12).enumerated().compactMap { idx, dict in
            guard let id = dict["id"] as? Int else { return nil }
            let mediaType = (dict["media_type"] as? String) ?? "movie"
            let title = (dict["title"] as? String) ?? (dict["name"] as? String) ?? ""
            guard !title.isEmpty else { return nil }
            let original = (dict["original_title"] as? String) ?? (dict["original_name"] as? String)
            let overview = (dict["overview"] as? String) ?? "点击搜索按钮，查找网盘中的高清资源。"
            let vote = (dict["vote_average"] as? Double)
            let dateStr = (dict["release_date"] as? String) ?? (dict["first_air_date"] as? String) ?? ""
            let year = Int(dateStr.prefix(4))
            let poster = (dict["poster_path"] as? String).map { "https://image.tmdb.org/t/p/w780\($0)" }
            // Backdrops fill the full-width Hero/detail header; w1280 is soft
            // on Retina, so fetch w1920 (downsampling keeps 1920 for these).
            let backdrop = (dict["backdrop_path"] as? String).map { "https://image.tmdb.org/t/p/w1920\($0)" }
            let palette = PaletteSeed.cinemaPresets[idx % PaletteSeed.cinemaPresets.count]

            return MediaItem(
                id: "tmdb-\(mediaType)-\(id)",
                title: title,
                subtitle: original,
                year: year,
                kind: mediaType == "tv" ? .series : .movie,
                rating: vote.map { ($0 * 10).rounded() / 10 },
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

    private func searchTMDB(title: String, year: Int?, apiKey: String, proxyURL: String) async -> MetadataMatch? {
        let base = normalizedTMDBBase(proxyURL: proxyURL)
        var components = URLComponents(string: "\(base)/search/multi")
        var items = [
            URLQueryItem(name: "query", value: title),
            URLQueryItem(name: "language", value: "zh-CN"),
            URLQueryItem(name: "include_adult", value: "false")
        ]
        if !isBearerToken(apiKey) {
            items.append(URLQueryItem(name: "api_key", value: apiKey))
        }
        components?.queryItems = items
        guard let url = components?.url else { return nil }

        var request = URLRequest(url: url)
        if isBearerToken(apiKey) {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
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
        let vote = (picked["vote_average"] as? Double).map { ($0 * 10).rounded() / 10 }
        let overview = (picked["overview"] as? String)
        let poster = (picked["poster_path"] as? String).map { "https://image.tmdb.org/t/p/w780\($0)" }
        let backdrop = (picked["backdrop_path"] as? String).map { "https://image.tmdb.org/t/p/w1920\($0)" }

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
            URLQueryItem(name: "limit", value: "5")
        ]
        guard let url = components?.url,
              let data = await fetchData(URLRequest(url: url), label: "iTunes catalog search"),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]],
              !results.isEmpty else {
            return nil
        }

        let match = results.first { dict in
            guard let year, let release = dict["releaseDate"] as? String else { return true }
            return release.hasPrefix("\(year)")
        } ?? results.first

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

    private func normalizedTMDBBase(proxyURL: String) -> String {
        let trimmed = proxyURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if trimmed.isEmpty {
            return "https://api.themoviedb.org/3"
        }
        return trimmed.hasSuffix("/3") ? trimmed : "\(trimmed)/3"
    }

    private func isBearerToken(_ key: String) -> Bool {
        key.count > 60 && key.contains(".")
    }
}
