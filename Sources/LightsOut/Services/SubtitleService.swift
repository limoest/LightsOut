import Foundation

nonisolated struct SubtitleService {
    private static let sharedSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config)
    }()

    private let session: URLSession

    init(session: URLSession = SubtitleService.sharedSession) {
        self.session = session
    }

    private enum ServiceError: LocalizedError {
        case httpError(Int, String)
        case invalidResponse(String)
        case unsupportedArchive(String)
        case emptySubtitle

        var errorDescription: String? {
            switch self {
            case let .httpError(code, label): "\(label) 返回错误（HTTP \(code)）"
            case let .invalidResponse(label): "\(label) 返回内容无法识别"
            case let .unsupportedArchive(ext): "该字幕为 \(ext.uppercased()) 压缩包格式，请换一条字幕或解压后拖入"
            case .emptySubtitle: "下载到的字幕为空或格式不受支持"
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

    /// Ranks subtitles from best to worst: prefers bilingual (中英双语) when
    /// `preferBilingual` is enabled, otherwise Chinese (Simplified ahead of
    /// Traditional), prioritizing exact episode matches.
    static func rankedSubtitles(
        from results: [SubtitleSearchResult],
        episodeNumber: Int?,
        preferBilingual: Bool
    ) -> [(result: SubtitleSearchResult, label: String)] {
        guard !results.isEmpty else { return [] }
        // Auto-match only: a subtitle whose title parses to a different
        // episode is dropped outright, not merely down-ranked — when it
        // is the only result, loading the wrong episode's subtitles is
        // worse than loading none. Unnumbered (pack) titles stay.
        let eligible = results.filter { !isWrongEpisode(title: $0.title, episodeNumber: episodeNumber) }
        return eligible
            .map { r in
                (
                    result: r,
                    label: subtitleLabel(for: r),
                    score: scoreSubtitle(title: r.title, language: r.language, format: r.format, hearingImpaired: r.hearingImpaired, episodeNumber: episodeNumber, preferBilingual: preferBilingual)
                )
            }
            .sorted { $0.score > $1.score }
            .map { ($0.result, $0.label) }
    }

    static func pickBestSubtitle(
        from results: [SubtitleSearchResult],
        episodeNumber: Int?,
        preferBilingual: Bool
    ) -> (result: SubtitleSearchResult, label: String)? {
        rankedSubtitles(from: results, episodeNumber: episodeNumber, preferBilingual: preferBilingual).first
    }

    /// True when a title parses to an episode number that is not the
    /// target episode. Unnumbered titles are never "wrong".
    static func isWrongEpisode(title: String, episodeNumber: Int?) -> Bool {
        guard let target = episodeNumber, target > 0,
              let matched = DanmakuService.episodeNumber(in: title)
        else { return false }
        return matched != target
    }

    private static func subtitleLabel(for r: SubtitleSearchResult) -> String {
        let text = "\(r.title) \(r.language)".lowercased()
        if isBilingualText(text) { return "中英双语字幕" }
        if isChineseText(text) { return "中文字幕" }
        return "字幕"
    }

    private static func isBilingualText(_ text: String) -> Bool {
        let explicit = ["双语", "雙語", "中英", "英中", "bilingual", "chs&eng", "cht&eng", "chs/eng", "chs_eng", "chs.eng", "gb&eng", "big5&eng", "简英", "繁英", "簡英", "中+英", "英+中", "简&英", "繁&英"]
        if explicit.contains(where: { text.contains($0) }) { return true }
        let hasZh = isChineseText(text)
        let hasEn = text.contains("英") || text.contains("english")
            || text.range(of: #"(?:^|[^a-z])eng?(?:$|[^a-z])"#, options: .regularExpression) != nil
        return hasZh && hasEn
    }

    private static func isChineseText(_ text: String) -> Bool {
        if ["简", "簡", "繁", "中文", "中字", "国语", "國語", "简体", "繁體"].contains(where: { text.contains($0) }) {
            return true
        }
        return text.range(of: #"(?:^|[^a-z])(?:chs|cht|zh(?:-?cn|-?tw|-?hk)?|gb|big5|cn)(?:$|[^a-z])"#, options: .regularExpression) != nil
    }

    private static func scoreSubtitle(
        title: String,
        language: String,
        format: String,
        hearingImpaired: Bool,
        episodeNumber: Int?,
        preferBilingual: Bool
    ) -> Int {
        var s = 0
        let text = "\(title) \(language)".lowercased()
        let bilingual = isBilingualText(text)
        let chinese = isChineseText(text)
        if preferBilingual && bilingual {
            s += 100
        } else if chinese {
            s += 55
            if text.contains("简") || text.contains("簡")
                || text.range(of: #"(?:^|[^a-z])(?:chs|zh-?cn|gb)(?:$|[^a-z])"#, options: .regularExpression) != nil {
                s += 12
            }
        } else {
            s -= 20
        }
        if let target = episodeNumber, target > 0,
           let matched = DanmakuService.episodeNumber(in: title) {
            if matched == target {
                s += 40
            } else {
                // A parsed-but-wrong episode must never outrank a correct
                // (or unnumbered pack) file on language points alone:
                // wrong-episode bilingual scored 108 vs 103 for the
                // correct episode before this penalty. Files with no
                // episode number in the title are unaffected.
                s -= 200
            }
        }
        if ["ass", "ssa", "srt", "vtt"].contains(format.lowercased()) {
            s += 8
        }
        if hearingImpaired {
            s -= 30
        }
        return s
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
        assrtAPIKey: String,
        episodeNumber: Int? = nil,
        preferBilingual: Bool = true
    ) async throws -> SubtitleTrack {
        if let direct = result.downloadURL, let url = URL(string: direct) {
            let data = try await validatedData(URLRequest(url: url), label: "字幕下载")
            let (cues, resolvedFormat) = try parseDownloadedSubtitle(
                data: data,
                fallbackFormat: result.format,
                episodeNumber: episodeNumber,
                preferBilingual: preferBilingual
            )
            return SubtitleTrack(
                id: result.id,
                title: result.title,
                language: result.language,
                format: resolvedFormat,
                cues: cues,
                sourceName: result.sourceName
            )
        }

        if result.sourceName == "OpenSubtitles", let fileID = result.fileID, !openSubtitlesAPIKey.isEmpty {
            let base = config.openSubtitlesBaseURL
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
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
            let (cues, resolvedFormat) = try parseDownloadedSubtitle(
                data: subData,
                fallbackFormat: result.format,
                episodeNumber: episodeNumber,
                preferBilingual: preferBilingual
            )
            return SubtitleTrack(
                id: result.id,
                title: result.title,
                language: result.language,
                format: resolvedFormat,
                cues: cues,
                sourceName: result.sourceName
            )
        }

        if result.sourceName == "射手网", let subID = result.fileID, !assrtAPIKey.isEmpty {
            let base = config.assrtBaseURL
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard var comps = URLComponents(string: "\(base)/sub/detail") else { throw URLError(.badURL) }
            comps.queryItems = [
                URLQueryItem(name: "token", value: assrtAPIKey),
                URLQueryItem(name: "id", value: "\(subID)")
            ]
            guard let url = comps.url else { throw URLError(.badURL) }
            let data = try await validatedData(URLRequest(url: url), label: "射手网详情")
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw ServiceError.invalidResponse("射手网详情")
            }
            if let status = json["status"] as? Int, status != 0 {
                let msg = (json["errmsg"] as? String) ?? "错误码 \(status)"
                throw ServiceError.invalidResponse("射手网（\(msg)）")
            }
            guard let sub = json["sub"] as? [String: Any],
                  let subs = sub["subs"] as? [[String: Any]],
                  let firstSub = subs.first else {
                throw ServiceError.invalidResponse("射手网详情")
            }

            let supportedExts = Set(["srt", "ass", "ssa", "vtt"])
            var downloadStr: String?
            var resolvedFormat = result.format
            if let fileList = firstSub["filelist"] as? [[String: Any]] {
                let subtitleEntries = fileList.filter { entry in
                    let f = ((entry["f"] as? String) ?? "").lowercased()
                    return supportedExts.contains((f as NSString).pathExtension)
                        && (entry["url"] as? String)?.isEmpty == false
                        && !Self.isWrongEpisode(title: f, episodeNumber: episodeNumber)
                }
                let picked = subtitleEntries.max { lhs, rhs in
                    let lf = (lhs["f"] as? String) ?? ""
                    let rf = (rhs["f"] as? String) ?? ""
                    let le = (lf as NSString).pathExtension.lowercased()
                    let re = (rf as NSString).pathExtension.lowercased()
                    return Self.scoreSubtitle(title: lf, language: "", format: le, hearingImpaired: false, episodeNumber: episodeNumber, preferBilingual: preferBilingual)
                        < Self.scoreSubtitle(title: rf, language: "", format: re, hearingImpaired: false, episodeNumber: episodeNumber, preferBilingual: preferBilingual)
                }
                // No fallback to an unfiltered entry: if every file is
                // the wrong episode (or unsupported), fail instead of
                // loading wrong-episode subtitles.
                if let picked {
                    downloadStr = picked["url"] as? String
                    let ext = (((picked["f"] as? String) ?? "") as NSString).pathExtension.lowercased()
                    if supportedExts.contains(ext) { resolvedFormat = ext }
                }
            }
            if downloadStr == nil, firstSub["filelist"] == nil {
                // Direct-url fallback only when there is no file list to
                // filter; with a list present, an empty filter result
                // means "no right-episode file", not "take anything".
                downloadStr = firstSub["url"] as? String
            }
            guard let dlStr = downloadStr, let dlURL = URL(string: dlStr) else {
                throw URLError(.resourceUnavailable)
            }
            let subData = try await validatedData(URLRequest(url: dlURL), label: "字幕下载")
            let (cues, finalFormat) = try parseDownloadedSubtitle(
                data: subData,
                fallbackFormat: resolvedFormat,
                episodeNumber: episodeNumber,
                preferBilingual: preferBilingual
            )
            return SubtitleTrack(
                id: result.id,
                title: result.title,
                language: result.language,
                format: finalFormat,
                cues: cues,
                sourceName: result.sourceName
            )
        }

        AppLog.record(.subtitle, .error, "字幕下载失败：\(result.sourceName) 未返回可用字幕文件")
        throw URLError(.resourceUnavailable)
    }

    /// Parses raw subtitle data, transparently unpacking `.zip` subtitle
    /// archives (common on 射手网) and surfacing a clear error for `.rar`/`.7z`.
    private func parseDownloadedSubtitle(
        data: Data,
        fallbackFormat: String,
        episodeNumber: Int?,
        preferBilingual: Bool
    ) throws -> (cues: [SubtitleCue], format: String) {
        let header = [UInt8](data.prefix(6))
        // ZIP magic: PK\x03\x04
        if header.count >= 4, header[0] == 0x50, header[1] == 0x4B, header[2] == 0x03, header[3] == 0x04 {
            return try extractBestSubtitleFromZIP(
                data: data,
                episodeNumber: episodeNumber,
                preferBilingual: preferBilingual
            )
        }
        // RAR magic: Rar!\x1A\x07
        if header.count >= 4, header[0] == 0x52, header[1] == 0x61, header[2] == 0x72, header[3] == 0x21 {
            throw ServiceError.unsupportedArchive("rar")
        }
        // 7z magic: 7z\xBC\xAF\x27\x1C
        if header.count >= 6, header[0] == 0x37, header[1] == 0x7A, header[2] == 0xBC, header[3] == 0xAF {
            throw ServiceError.unsupportedArchive("7z")
        }

        let cues = SubtitleParser.parse(data: data, fileExtension: fallbackFormat)
        guard !cues.isEmpty else {
            throw ServiceError.emptySubtitle
        }
        return (cues, fallbackFormat)
    }

    private func extractBestSubtitleFromZIP(
        data: Data,
        episodeNumber: Int?,
        preferBilingual: Bool
    ) throws -> (cues: [SubtitleCue], format: String) {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("lightsout-sub-\(UUID().uuidString)", isDirectory: true)
        let zipURL = tempRoot.appendingPathComponent("archive.zip")
        let outDir = tempRoot.appendingPathComponent("out", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }

        try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
        try data.write(to: zipURL)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        proc.arguments = ["-xk", zipURL.path, outDir.path]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            throw ServiceError.unsupportedArchive("zip")
        }

        let supportedExts = Set(["ass", "ssa", "srt", "vtt"])
        var candidates: [URL] = []
        if let enumerator = fm.enumerator(at: outDir, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let url as URL in enumerator {
                if url.path.contains("__MACOSX") { continue }
                let ext = url.pathExtension.lowercased()
                if supportedExts.contains(ext) {
                    candidates.append(url)
                }
            }
        }
        let eligible = candidates.filter {
            !Self.isWrongEpisode(title: $0.lastPathComponent, episodeNumber: episodeNumber)
        }
        let sorted = eligible.sorted { lhs, rhs in
            Self.scoreSubtitle(title: lhs.lastPathComponent, language: "", format: lhs.pathExtension.lowercased(), hearingImpaired: false, episodeNumber: episodeNumber, preferBilingual: preferBilingual)
                > Self.scoreSubtitle(title: rhs.lastPathComponent, language: "", format: rhs.pathExtension.lowercased(), hearingImpaired: false, episodeNumber: episodeNumber, preferBilingual: preferBilingual)
        }
        for fileURL in sorted {
            if let fileData = try? Data(contentsOf: fileURL) {
                let ext = fileURL.pathExtension.lowercased()
                let cues = SubtitleParser.parse(data: fileData, fileExtension: ext)
                if !cues.isEmpty {
                    return (cues, ext)
                }
            }
        }
        throw ServiceError.emptySubtitle
    }

    private func searchOpenSubtitles(query: String, baseURL: String, apiKey: String, language: String) async throws -> [SubtitleSearchResult] {
        let base = baseURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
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
        let base = baseURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard var comps = URLComponents(string: "\(base)/sub/search") else { throw URLError(.badURL) }
        comps.queryItems = [
            URLQueryItem(name: "token", value: token),
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "cnt", value: "10")
        ]
        guard let url = comps.url else { throw URLError(.badURL) }
        let data = try await validatedData(URLRequest(url: url), label: "射手网")
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let snippet = String(data: data.prefix(120), encoding: .utf8)?
                .replacingOccurrences(of: "\n", with: " ") ?? "<binary>"
            AppLog.record(.subtitle, .error, "射手网 返回非 JSON（前 120 字符）：\(snippet)")
            throw ServiceError.invalidResponse("射手网")
        }
        // assrt.net returns status != 0 with errmsg on API errors (quota, token, etc.)
        if let status = json["status"] as? Int, status != 0 {
            let msg = (json["errmsg"] as? String) ?? "错误码 \(status)"
            throw ServiceError.invalidResponse("射手网（\(msg)）")
        }
        // When there are zero matches, assrt.net often returns `sub: {}`,
        // `sub: null`, or `sub.subs: {}` instead of an empty array `[]`.
        guard let sub = json["sub"] as? [String: Any],
              let rawSubs = sub["subs"],
              !(rawSubs is NSNull) else {
            return []
        }
        guard let list = rawSubs as? [[String: Any]] else {
            if let dict = rawSubs as? [String: Any], dict.isEmpty {
                return []
            }
            AppLog.record(.subtitle, .error, "射手网 sub.subs 类型异常：\(type(of: rawSubs))")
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
