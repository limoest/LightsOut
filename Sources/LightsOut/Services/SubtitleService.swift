import Foundation

nonisolated struct SubtitleService {
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 30
        self.session = URLSession(configuration: config)
    }

    private enum ServiceError: LocalizedError {
        case httpError(Int, String)
        case invalidResponse(String)

        var errorDescription: String? {
            switch self {
            case let .httpError(code, label): "\(label) 返回错误（HTTP \(code)）"
            case let .invalidResponse(label): "\(label) 返回内容无法识别"
            }
        }
    }

    /// Validates HTTP status so failures surface in `search`'s errors
    /// instead of looking like "no subtitles found". GETs retry once on
    /// network errors / 5xx; POSTs (download-link requests) never retry.
    private func validatedData(_ request: URLRequest, label: String) async throws -> Data {
        var req = request
        if req.timeoutInterval == 60 {
            req.timeoutInterval = 12
        }
        let isGET = (req.httpMethod ?? "GET") == "GET"
        let maxAttempts = isGET ? 2 : 1
        var lastError: Error = ServiceError.invalidResponse(label)
        for attempt in 0..<maxAttempts {
            if attempt > 0 {
                try await Task.sleep(for: .milliseconds(350))
            }
            do {
                let (data, response) = try await session.data(for: req)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    throw ServiceError.httpError(http.statusCode, label)
                }
                return data
            } catch let error as ServiceError {
                lastError = error
                if case let .httpError(code, _) = error, code >= 500, attempt + 1 < maxAttempts {
                    continue
                }
                throw error
            } catch {
                lastError = error
                if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                    throw error
                }
                if attempt + 1 == maxAttempts {
                    throw error
                }
            }
        }
        throw lastError
    }

    func search(
        query: String,
        config: SubtitleConfig,
        openSubtitlesAPIKey: String,
        assrtAPIKey: String
    ) async -> (results: [SubtitleSearchResult], errors: [String]) {
        // Both sources run concurrently; result/error order stays
        // OpenSubtitles first, then 射手网, as before.
        async let openSubtitles = collectOpenSubtitles(query: query, config: config, apiKey: openSubtitlesAPIKey)
        async let assrt = collectAssrt(query: query, config: config, apiKey: assrtAPIKey)

        let (osResults, osErrors) = await openSubtitles
        let (assrtResults, assrtErrors) = await assrt
        return (osResults + assrtResults, osErrors + assrtErrors)
    }

    private func collectOpenSubtitles(
        query: String,
        config: SubtitleConfig,
        apiKey: String
    ) async -> (results: [SubtitleSearchResult], errors: [String]) {
        guard !apiKey.isEmpty else { return ([], []) }
        do {
            let items = try await searchOpenSubtitles(query: query, baseURL: config.openSubtitlesBaseURL, apiKey: apiKey, language: config.preferredLanguage)
            return (items, [])
        } catch {
            AppLog.failure(.subtitle, "OpenSubtitles 字幕搜索", error)
            return ([], ["OpenSubtitles：\(error.localizedDescription)"])
        }
    }

    private func collectAssrt(
        query: String,
        config: SubtitleConfig,
        apiKey: String
    ) async -> (results: [SubtitleSearchResult], errors: [String]) {
        guard !apiKey.isEmpty else { return ([], []) }
        do {
            let items = try await searchAssrt(query: query, baseURL: config.assrtBaseURL, token: apiKey)
            return (items, [])
        } catch {
            AppLog.failure(.subtitle, "射手网字幕搜索", error)
            return ([], ["射手网：\(error.localizedDescription)"])
        }
    }

    func downloadTrack(
        result: SubtitleSearchResult,
        config: SubtitleConfig,
        openSubtitlesAPIKey: String,
        assrtAPIKey: String
    ) async throws -> SubtitleTrack {
        if let direct = result.downloadURL, let url = URL(string: direct) {
            let data = try await validatedData(URLRequest(url: url), label: "字幕下载")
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
            let data = try await validatedData(req, label: "OpenSubtitles 下载链接")
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let link = json["link"] as? String,
                  let dlURL = URL(string: link) else {
                throw URLError(.cannotParseResponse)
            }
            let subData = try await validatedData(URLRequest(url: dlURL), label: "字幕下载")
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
            let data = try await validatedData(URLRequest(url: url), label: "射手网详情")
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
            let subData = try await validatedData(URLRequest(url: dlURL), label: "字幕下载")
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

        AppLog.record(.subtitle, .error, "字幕下载失败：\(result.sourceName) 未返回可用字幕文件")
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

        let data = try await validatedData(req, label: "OpenSubtitles")
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["data"] as? [[String: Any]] else {
            throw ServiceError.invalidResponse("OpenSubtitles")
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
        let data = try await validatedData(URLRequest(url: url), label: "射手网")
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sub = json["sub"] as? [String: Any],
              let list = sub["subs"] as? [[String: Any]] else {
            throw ServiceError.invalidResponse("射手网")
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
