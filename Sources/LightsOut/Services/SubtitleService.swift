import Foundation

nonisolated struct SubtitleService {
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        self.session = URLSession(configuration: config)
    }

    func search(
        query: String,
        config: SubtitleConfig,
        openSubtitlesAPIKey: String,
        assrtAPIKey: String
    ) async -> (results: [SubtitleSearchResult], errors: [String]) {
        var results: [SubtitleSearchResult] = []
        var errors: [String] = []

        if !openSubtitlesAPIKey.isEmpty {
            do {
                let items = try await searchOpenSubtitles(query: query, baseURL: config.openSubtitlesBaseURL, apiKey: openSubtitlesAPIKey, language: config.preferredLanguage)
                results.append(contentsOf: items)
            } catch {
                errors.append("OpenSubtitles：\(error.localizedDescription)")
            }
        }

        if !assrtAPIKey.isEmpty {
            do {
                let items = try await searchAssrt(query: query, baseURL: config.assrtBaseURL, token: assrtAPIKey)
                results.append(contentsOf: items)
            } catch {
                errors.append("射手网：\(error.localizedDescription)")
            }
        }

        return (results, errors)
    }

    func downloadTrack(
        result: SubtitleSearchResult,
        config: SubtitleConfig,
        openSubtitlesAPIKey: String,
        assrtAPIKey: String
    ) async throws -> SubtitleTrack {
        if let direct = result.downloadURL, let url = URL(string: direct) {
            let (data, _) = try await session.data(from: url)
            let cues = SubtitleParser.parse(data: data, fileExtension: result.format)
            return SubtitleTrack(
                id: result.id,
                title: result.title,
                language: result.language,
                format: result.format,
                cues: cues,
                sourceName: result.sourceName
            )
        }

        if result.sourceName == "OpenSubtitles", let fileID = result.fileID, !openSubtitlesAPIKey.isEmpty {
            let base = config.openSubtitlesBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard let url = URL(string: "\(base)/download") else { throw URLError(.badURL) }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(openSubtitlesAPIKey, forHTTPHeaderField: "Api-Key")
            req.setValue("LightsOut macOS 1.0", forHTTPHeaderField: "User-Agent")
            req.httpBody = try JSONSerialization.data(withJSONObject: ["file_id": fileID])
            let (data, _) = try await session.data(for: req)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let link = json["link"] as? String,
                  let dlURL = URL(string: link) else {
                throw URLError(.cannotParseResponse)
            }
            let (subData, _) = try await session.data(from: dlURL)
            let cues = SubtitleParser.parse(data: subData, fileExtension: result.format)
            return SubtitleTrack(
                id: result.id,
                title: result.title,
                language: result.language,
                format: result.format,
                cues: cues,
                sourceName: result.sourceName
            )
        }

        if result.sourceName == "射手网", let subID = result.fileID, !assrtAPIKey.isEmpty {
            let base = config.assrtBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard var comps = URLComponents(string: "\(base)/sub/detail") else { throw URLError(.badURL) }
            comps.queryItems = [
                URLQueryItem(name: "token", value: assrtAPIKey),
                URLQueryItem(name: "id", value: "\(subID)")
            ]
            guard let url = comps.url else { throw URLError(.badURL) }
            let (data, _) = try await session.data(from: url)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let sub = json["sub"] as? [String: Any],
                  let subs = sub["subs"] as? [[String: Any]],
                  let firstSub = subs.first else {
                throw URLError(.cannotParseResponse)
            }

            let supportedExts = Set(["srt", "ass", "ssa", "vtt"])
            var downloadStr: String?
            var resolvedFormat = result.format
            if let fileList = firstSub["filelist"] as? [[String: Any]] {
                if let picked = fileList.first(where: { entry in
                    let f = ((entry["f"] as? String) ?? "").lowercased()
                    return supportedExts.contains((f as NSString).pathExtension)
                }) ?? fileList.first {
                    downloadStr = picked["url"] as? String
                    let ext = (((picked["f"] as? String) ?? "") as NSString).pathExtension.lowercased()
                    if supportedExts.contains(ext) { resolvedFormat = ext }
                }
            }
            if downloadStr == nil {
                downloadStr = firstSub["url"] as? String
            }
            guard let dlStr = downloadStr, let dlURL = URL(string: dlStr) else {
                throw URLError(.resourceUnavailable)
            }
            let (subData, _) = try await session.data(from: dlURL)
            let cues = SubtitleParser.parse(data: subData, fileExtension: resolvedFormat)
            guard !cues.isEmpty else {
                throw URLError(.cannotDecodeContentData)
            }
            return SubtitleTrack(
                id: result.id,
                title: result.title,
                language: result.language,
                format: resolvedFormat,
                cues: cues,
                sourceName: result.sourceName
            )
        }

        throw URLError(.resourceUnavailable)
    }

    private func searchOpenSubtitles(query: String, baseURL: String, apiKey: String, language: String) async throws -> [SubtitleSearchResult] {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard var comps = URLComponents(string: "\(base)/subtitles") else { throw URLError(.badURL) }
        comps.queryItems = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "languages", value: language)
        ]
        guard let url = comps.url else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.setValue(apiKey, forHTTPHeaderField: "Api-Key")
        req.setValue("LightsOut macOS 1.0", forHTTPHeaderField: "User-Agent")

        let (data, _) = try await session.data(for: req)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["data"] as? [[String: Any]] else {
            return []
        }

        return list.compactMap { entry in
            let attrs = entry["attributes"] as? [String: Any] ?? [:]
            let files = attrs["files"] as? [[String: Any]] ?? []
            guard let firstFile = files.first, let fileID = firstFile["file_id"] as? Int else { return nil }
            let fileName = (firstFile["file_name"] as? String) ?? (attrs["release"] as? String) ?? "字幕"
            let format = (fileName as NSString).pathExtension.lowercased()
            return SubtitleSearchResult(
                id: "os-\(fileID)",
                title: fileName,
                language: (attrs["language"] as? String) ?? language,
                format: format.isEmpty ? "srt" : format,
                downloadURL: nil,
                fileID: fileID,
                sourceName: "OpenSubtitles",
                hearingImpaired: (attrs["hearing_impaired"] as? Bool) ?? false
            )
        }
    }

    private func searchAssrt(query: String, baseURL: String, token: String) async throws -> [SubtitleSearchResult] {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard var comps = URLComponents(string: "\(base)/sub/search") else { throw URLError(.badURL) }
        comps.queryItems = [
            URLQueryItem(name: "token", value: token),
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "cnt", value: "10")
        ]
        guard let url = comps.url else { throw URLError(.badURL) }
        let (data, _) = try await session.data(from: url)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sub = json["sub"] as? [String: Any],
              let list = sub["subs"] as? [[String: Any]] else {
            return []
        }
        return list.compactMap { entry in
            guard let id = entry["id"] as? Int else { return nil }
            let title = (entry["native_name"] as? String) ?? (entry["videoname"] as? String) ?? "字幕 #\(id)"
            let langDesc = ((entry["lang"] as? [String: Any])?["desc"] as? String) ?? "中文"
            let subType = ((entry["subtype"] as? String) ?? "ass").lowercased()
            return SubtitleSearchResult(
                id: "assrt-\(id)",
                title: title,
                language: langDesc,
                format: subType,
                downloadURL: nil,
                fileID: id,
                sourceName: "射手网",
                hearingImpaired: false
            )
        }
    }
}
