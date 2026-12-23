import Foundation

enum QuarkError: LocalizedError, Sendable {
    case missingCookie
    case invalidShareLink
    case apiError(code: Int, message: String)
    case networkFailure(String)
    case emptyVideoList
    case saveTaskTimedOut
    case noPlayableURL

    var errorDescription: String? {
        switch self {
        case .missingCookie: "请先在「我的」中登录网盘账号"
        case .invalidShareLink: "无法识别该网盘分享链接"
        case let .apiError(_, msg): msg.isEmpty ? "网盘接口返回异常" : msg
        case let .networkFailure(msg): "网络请求失败：\(msg)"
        case .emptyVideoList: "该分享里没有找到可播放的视频文件"
        case .saveTaskTimedOut: "临时转存超时，请稍后重试"
        case .noPlayableURL: "未能获取到可用的播放地址"
        }
    }
}

struct QuarkShareListing: Sendable {
    var pwdID: String
    var stoken: String
    var title: String
    var files: [NetdiskFile]
    /// True when share traversal hit a safety cap (depth / folder count /
    /// total files), so `files` may not contain everything in the share.
    var truncated: Bool = false
}

actor QuarkClient {
    static let shared = QuarkClient()

    private static let driveBase = "https://drive-pc.quark.cn/1/clouddrive"
    private static let panBase = "https://pan.quark.cn/account"
    private static let defaultUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36 quark-cloud-drive/3.2.0"

    private let session: URLSession

    /// Short-lived playable-resolution cache so next-episode prefetch
    /// (triggered from AppStore near the end of an episode) makes the
    /// actual switch instant. Playback URLs are signed and expire, so
    /// the TTL stays well under their lifetime; entries are keyed by
    /// file + quality preference and never persisted.
    private var resolutionCache: [String: (resolutions: [PlayableResolution], expiresAt: Date)] = [:]
    private var resolutionInFlight: [String: Task<[PlayableResolution], Error>] = [:]
    private static let resolutionCacheTTL: TimeInterval = 10 * 60

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 45
        self.session = URLSession(configuration: config)
    }

    private static func encodeQueryValue(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    static func playbackHeaders(cookie: String) -> [String: String] {
        [
            "Cookie": cookie,
            "Referer": "https://pan.quark.cn/",
            "Origin": "https://pan.quark.cn",
            "User-Agent": defaultUA
        ]
    }

    // MARK: - Account Info & Capacity

    func verifyAccount(cookie: String) async throws -> QuarkAccountProfile {
        let trimmed = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw QuarkError.missingCookie }

        async let accountData = fetchData(
            urlString: "\(Self.panBase)/info?fr=pc&platform=pc",
            method: "GET",
            cookie: trimmed
        )
        async let memberDataRaw = fetchData(
            urlString: "\(Self.driveBase)/member?pr=ucpro&fr=pc&fetch_subscribe=true&_ch=home",
            method: "GET",
            cookie: trimmed
        )

        let rawAccount = try? await accountData
        let infoJSON = rawAccount.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        guard let memberJSON = try JSONSerialization.jsonObject(with: try await memberDataRaw) as? [String: Any] else {
            throw QuarkError.networkFailure("响应不是有效的 JSON")
        }

        let infoData = infoJSON["data"] as? [String: Any] ?? [:]
        let memberData = memberJSON["data"] as? [String: Any] ?? [:]

        let nickname = (infoData["nickname"] as? String)
            ?? (memberData["nickname"] as? String)
            ?? "网盘用户"
        let rawAvatar = (infoData["avatarUri"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let avatarURL = rawAvatar.flatMap { str -> String? in
            guard !str.isEmpty else { return nil }
            if str.hasPrefix("http://") {
                return "https://" + str.dropFirst("http://".count)
            }
            return str
        }
        let memberTypeRaw = (memberData["member_type"] as? String) ?? ""
        let isSVIP = memberTypeRaw.uppercased().contains("SUPER")
            || memberTypeRaw.uppercased().contains("SVIP")
            || memberTypeRaw.uppercased().contains("VIP")
            || ((memberData["member_info"] as? [String: Any])?["video_save_to_uses"] != nil)

        let total = int64(from: memberData["total_capacity"]) ?? 0
        let used = int64(from: memberData["use_capacity"]) ?? 0

        let displayMember: String?
        if memberTypeRaw.uppercased().contains("EXP_SVIP") {
            displayMember = "SVIP"
        } else if memberTypeRaw.uppercased().contains("SVIP") || memberTypeRaw.uppercased().contains("SUPER") {
            displayMember = "88VIP / SVIP"
        } else if memberTypeRaw.uppercased().contains("VIP") {
            displayMember = "VIP"
        } else if isSVIP {
            displayMember = "SVIP"
        } else {
            displayMember = "普通用户"
        }

        return QuarkAccountProfile(
            nickname: nickname,
            avatarURL: avatarURL,
            memberType: displayMember,
            isSVIP: isSVIP,
            totalCapacityBytes: total,
            usedCapacityBytes: used,
            lastVerifiedAt: Date()
        )
    }

    // MARK: - File Browsing

    /// Paginated directory listing: keeps fetching until a short page
    /// comes back (max 20 pages as a safety cap), de-duplicated by fid so
    /// a misbehaving endpoint repeating pages cannot loop forever.
    func listFiles(parentID: String = "0", cookie: String, page: Int = 1, size: Int = 100) async throws -> [NetdiskFile] {
        guard !cookie.isEmpty else { throw QuarkError.missingCookie }
        let pageSize = max(size, 1)
        var all: [NetdiskFile] = []
        var seen = Set<String>()
        var currentPage = max(page, 1)
        for _ in 0..<20 {
            let (batch, rawCount) = try await listFilesPage(parentID: parentID, cookie: cookie, page: currentPage, size: pageSize)
            let fresh = batch.filter { seen.insert($0.id).inserted }
            all.append(contentsOf: fresh)
            if rawCount < pageSize || fresh.isEmpty {
                break
            }
            currentPage += 1
        }
        return all
    }

    private func listFilesPage(parentID: String, cookie: String, page: Int, size: Int) async throws -> (files: [NetdiskFile], rawCount: Int) {
        guard !cookie.isEmpty else { throw QuarkError.missingCookie }
        let encodedParent = Self.encodeQueryValue(parentID)
        let urlString = "\(Self.driveBase)/file/sort?pr=ucpro&fr=pc&pdir_fid=\(encodedParent)&_page=\(page)&_size=\(size)&_fetch_total=1&_fetch_sub_dirs=0&_sort=file_type:asc,file_name:asc"
        let json = try await fetchJSON(urlString: urlString, method: "GET", cookie: cookie)
        try ensureSuccess(json)

        guard let data = json["data"] as? [String: Any],
              let list = data["list"] as? [[String: Any]] else {
            return ([], 0)
        }
        let files: [NetdiskFile] = list.compactMap { dict in
            guard let fid = dict["fid"] as? String,
                  let name = dict["file_name"] as? String else { return nil }
            let fileType = (dict["file_type"] as? Int) ?? ((dict["dir"] as? Bool == true) ? 0 : 1)
            let isFolder = fileType == 0 || (dict["dir"] as? Bool == true)
            let sizeBytes = int64(from: dict["size"]) ?? 0
            let updatedMs = int64(from: dict["updated_at"]) ?? int64(from: dict["l_updated_at"])
            let updatedDate = updatedMs.map { Date(timeIntervalSince1970: Double($0) / 1000.0) }
            let thumb = (dict["thumbnail"] as? String) ?? (dict["big_thumbnail"] as? String)
            let duration = double(from: dict["duration"])

            return NetdiskFile(
                id: fid,
                name: name,
                isFolder: isFolder,
                sizeBytes: sizeBytes,
                updatedAt: updatedDate,
                parentID: parentID,
                thumbnailURL: thumb,
                durationSeconds: duration,
                shareFidToken: nil
            )
        }
        return (files, list.count)
    }

    /// Paginated own-drive search (80 per page, max 10 pages). 
    func searchOwnFiles(keyword: String, cookie: String) async throws -> [NetdiskFile] {
        guard !cookie.isEmpty else { throw QuarkError.missingCookie }
        let pageSize = 80
        var all: [NetdiskFile] = []
        var seen = Set<String>()
        for page in 1...10 {
            let (batch, rawCount) = try await searchOwnFilesPage(keyword: keyword, cookie: cookie, page: page, size: pageSize)
            let fresh = batch.filter { seen.insert($0.id).inserted }
            all.append(contentsOf: fresh)
            if rawCount < pageSize || fresh.isEmpty {
                break
            }
        }
        return all
    }

    private func searchOwnFilesPage(keyword: String, cookie: String, page: Int, size: Int) async throws -> (files: [NetdiskFile], rawCount: Int) {
        guard !cookie.isEmpty else { throw QuarkError.missingCookie }
        let encoded = Self.encodeQueryValue(keyword)
        let urlString = "\(Self.driveBase)/file/search?pr=ucpro&fr=pc&q=\(encoded)&_page=\(page)&_size=\(size)&_fetch_total=1&_sort=file_type:asc,updated_at:desc" 
        let json = try await fetchJSON(urlString: urlString, method: "GET", cookie: cookie)
        try ensureSuccess(json)

        guard let data = json["data"] as? [String: Any],
              let list = data["list"] as? [[String: Any]] else {
            return ([], 0)
        }
        let files: [NetdiskFile] = list.compactMap { dict in
            guard let fid = dict["fid"] as? String,
                  let name = dict["file_name"] as? String else { return nil }
            let isFolder = (dict["file_type"] as? Int) == 0 || (dict["dir"] as? Bool == true)
            return NetdiskFile(
                id: fid,
                name: name,
                isFolder: isFolder,
                sizeBytes: int64(from: dict["size"]) ?? 0,
                updatedAt: (int64(from: dict["updated_at"])).map { Date(timeIntervalSince1970: Double($0) / 1000.0) },
                parentID: (dict["pdir_fid"] as? String) ?? "0",
                thumbnailURL: dict["thumbnail"] as? String,
                durationSeconds: double(from: dict["duration"]),
                shareFidToken: nil
            )
        }
        return (files, list.count)
    }

    // MARK: - Share Link Parsing 

    func parseShare(urlString: String, passcode: String?, cookie: String) async throws -> QuarkShareListing {
        guard !cookie.isEmpty else { throw QuarkError.missingCookie }
        guard let extracted = TitleParser.extractQuarkShare(from: urlString) else {
            throw QuarkError.invalidShareLink
        }
        let pwd = passcode ?? extracted.passcode ?? ""
        let tokenJSON = try await fetchJSON(
            urlString: "\(Self.driveBase)/share/sharepage/token?pr=ucpro&fr=pc",
            method: "POST",
            body: ["pwd_id": extracted.pwdID, "passcode": pwd],
            cookie: cookie
        )
        try ensureSuccess(tokenJSON)

        guard let tokenData = tokenJSON["data"] as? [String: Any],
              let stoken = tokenData["stoken"] as? String else {
            throw QuarkError.apiError(code: -1, message: "获取分享凭证失败，可能需要提取码或链接已失效")
        }
        let shareTitle = (tokenData["title"] as? String) ?? "网盘分享"

        var videos: [NetdiskFile] = []
        var truncated = false
        try await collectShareVideos(
            pwdID: extracted.pwdID,
            stoken: stoken,
            pdirFid: "0",
            cookie: cookie,
            depth: 0,
            results: &videos,
            truncated: &truncated
        )

        guard !videos.isEmpty else { throw QuarkError.emptyVideoList }
        videos.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return QuarkShareListing(pwdID: extracted.pwdID, stoken: stoken, title: shareTitle, files: videos, truncated: truncated)
    }

    private func collectShareVideos(
        pwdID: String,
        stoken: String,
        pdirFid: String,
        cookie: String,
        depth: Int,
        results: inout [NetdiskFile],
        truncated: inout Bool
    ) async throws {
        // Safety caps (depth 4 / 1000 videos); hitting one marks the
        // listing as truncated instead of silently dropping files.
        guard depth <= 4, results.count < 1000 else {
            truncated = true
            return
        } 
        let encodedToken = Self.encodeQueryValue(stoken)
        let encodedPwdID = Self.encodeQueryValue(pwdID)
        let encodedParent = Self.encodeQueryValue(pdirFid)
        var subFolders: [String] = []
        var seenFolders = Set<String>()
        // Page through this folder (100 per page, max 10 pages).
        for page in 1...10 {
        let urlString = "\(Self.driveBase)/share/sharepage/detail?pr=ucpro&fr=pc&pwd_id=\(encodedPwdID)&stoken=\(encodedToken)&pdir_fid=\(encodedParent)&force=0&_page=\(page)&_size=100&_fetch_total=1&_sort=file_type:asc,file_name:asc"
        let json = try await fetchJSON(urlString: urlString, method: "GET", cookie: cookie)
        try ensureSuccess(json)

        guard let data = json["data"] as? [String: Any],
              let list = data["list"] as? [[String: Any]] else { break }

        for dict in list {
            guard let fid = dict["fid"] as? String,
                  let name = dict["file_name"] as? String else { continue }
            let isFolder = (dict["file_type"] as? Int) == 0 || (dict["dir"] as? Bool == true)
            if isFolder {
                if seenFolders.insert(fid).inserted {
                    subFolders.append(fid)
                }
            } else {
                let file = NetdiskFile(
                    id: fid,
                    name: name,
                    isFolder: false,
                    sizeBytes: int64(from: dict["size"]) ?? 0,
                    updatedAt: nil,
                    parentID: pdirFid,
                    thumbnailURL: dict["thumbnail"] as? String,
                    durationSeconds: double(from: dict["duration"]),
                    shareFidToken: dict["share_fid_token"] as? String
                )
                if file.isVideo {
                    if results.count < 1000 {
                        results.append(file)
                    } else {
                        truncated = true
                    }
                } 
            }
        }

        if list.count < 100 {
            break
        }
        if page == 10 {
            truncated = true
        }
        }

        if subFolders.count > 32 {
            truncated = true
        }
        for folderID in subFolders.prefix(32) {
            try await collectShareVideos(
                pwdID: pwdID,
                stoken: stoken,
                pdirFid: folderID,
                cookie: cookie,
                depth: depth + 1,
                results: &results,
                truncated: &truncated
            )
        } 
    }

    // MARK: - Temp Save & Cleanup

    func ensureFolder(named folderName: String, cookie: String) async throws -> String {
        let rootFiles = try await listFiles(parentID: "0", cookie: cookie)
        if let existing = rootFiles.first(where: { $0.isFolder && $0.name == folderName }) {
            return existing.id
        }
        let json = try await fetchJSON(
            urlString: "\(Self.driveBase)/file?pr=ucpro&fr=pc",
            method: "POST",
            body: [
                "pdir_fid": "0",
                "file_name": folderName,
                "dir_path": "",
                "dir_init_lock": false
            ],
            cookie: cookie
        )
        try ensureSuccess(json)
        if let data = json["data"] as? [String: Any], let fid = data["fid"] as? String {
            return fid
        }
        throw QuarkError.apiError(code: -1, message: "创建临时目录失败")
    }

    func saveShareFile(
        pwdID: String,
        stoken: String,
        fid: String,
        shareFidToken: String,
        toDirID: String,
        cookie: String
    ) async throws -> [String] {
        let json = try await fetchJSON(
            urlString: "\(Self.driveBase)/share/sharepage/save?pr=ucpro&fr=pc",
            method: "POST",
            body: [
                "fid_list": [fid],
                "fid_token_list": [shareFidToken],
                "to_pdir_fid": toDirID,
                "pwd_id": pwdID,
                "stoken": stoken,
                "pdir_fid": "0",
                "scene": "link"
            ],
            cookie: cookie
        )
        try ensureSuccess(json)

        guard let data = json["data"] as? [String: Any],
              let taskID = data["task_id"] as? String else {
            throw QuarkError.apiError(code: -1, message: "未获取到转存任务 ID")
        }

        // Poll task completion
        for attempt in 0..<25 {
            try await Task.sleep(for: .milliseconds(attempt == 0 ? 350 : 600))
            let encodedTaskID = Self.encodeQueryValue(taskID)
            let taskJSON = try await fetchJSON(
                urlString: "\(Self.driveBase)/task?pr=ucpro&fr=pc&task_id=\(encodedTaskID)&retry_index=\(attempt)",
                method: "GET",
                cookie: cookie
            )
            try ensureSuccess(taskJSON)
            guard let tData = taskJSON["data"] as? [String: Any] else { continue }
            let status = (tData["status"] as? Int) ?? 0
            if status == 2 {
                if let saveAs = tData["save_as"] as? [String: Any],
                   let topFids = saveAs["save_as_top_fids"] as? [String],
                   !topFids.isEmpty {
                    return topFids
                }
                return []
            } else if status == 3 {
                let msg = (tData["task_title"] as? String) ?? "转存任务失败"
                AppLog.record(.quark, .error, "夸克转存任务失败 status=3 \(msg)")
                throw QuarkError.apiError(code: status, message: msg)
            }
        }
        AppLog.record(.quark, .error, "夸克转存任务超时（轮询 25 次未完成）")
        throw QuarkError.saveTaskTimedOut
    }

    func deleteFiles(fileIDs: [String], cookie: String) async throws {
        guard !fileIDs.isEmpty, !cookie.isEmpty else { return }
        let json = try await fetchJSON(
            urlString: "\(Self.driveBase)/file/delete?pr=ucpro&fr=pc",
            method: "POST",
            body: [
                "action_type": 2,
                "filelist": fileIDs,
                "exclude_fids": [String]()
            ],
            cookie: cookie
        )
        try ensureSuccess(json)
    }

    // MARK: - Playback URL Resolution (Original Download + Transcoded HLS/MP4)

    /// Cached + request-coalescing front door. A next-episode prefetch
    /// and the real switch share one in-flight request, and a switch
    /// within the TTL returns instantly. Failures are never cached.
    func resolvePlayableResolutions(fileID: String, preferHighest: Bool, cookie: String) async throws -> [PlayableResolution] {
        let key = Self.resolutionCacheKey(fileID: fileID, preferHighest: preferHighest, cookie: cookie)
        if let cached = resolutionCache[key] {
            if cached.expiresAt > Date() {
                return cached.resolutions
            }
            resolutionCache[key] = nil
        }
        if let inFlight = resolutionInFlight[key] {
            return try await inFlight.value
        }
        let task = Task { [self] in
            try await resolvePlayableResolutionsUncached(
                fileID: fileID, preferHighest: preferHighest, cookie: cookie
            )
        }
        resolutionInFlight[key] = task
        do {
            let resolutions = try await task.value
            resolutionInFlight[key] = nil
            resolutionCache[key] = (resolutions, Date().addingTimeInterval(Self.resolutionCacheTTL))
            // Opportunistic prune so a long binge can't grow the cache.
            if resolutionCache.count > 24 {
                let now = Date()
                resolutionCache = resolutionCache.filter { $0.value.expiresAt > now }
            }
            return resolutions
        } catch {
            resolutionInFlight[key] = nil
            throw error
        }
    }

    /// Warm-up for the next episode. Returns whether the cache is now
    /// warm so the caller can allow a retry after a failure. An expired
    /// entry counts as absent: resolve ignores and replaces it.
    @discardableResult
    func prefetchPlayableResolutions(fileID: String, preferHighest: Bool, cookie: String) async -> Bool {
        do {
            _ = try await resolvePlayableResolutions(
                fileID: fileID, preferHighest: preferHighest, cookie: cookie
            )
            return true
        } catch {
            return false
        }
    }

    /// Cache identity includes a hash of the account cookie (never the
    /// cookie itself) so switching accounts can't reuse resolutions or
    /// request headers minted under the previous login.
    private static func resolutionCacheKey(fileID: String, preferHighest: Bool, cookie: String) -> String {
        "\(fileID)|\(preferHighest)|\(StableID.hexDigest(cookie))"
    }

    private func resolvePlayableResolutionsUncached(fileID: String, preferHighest: Bool, cookie: String) async throws -> [PlayableResolution] {
        guard !cookie.isEmpty else { throw QuarkError.missingCookie }
        let headers = Self.playbackHeaders(cookie: cookie)
        var resolutions: [PlayableResolution] = []
        // Keep each endpoint's real failure reason instead of swallowing it
        // with try?, so the final error can say what actually went wrong.
        var failureReasons: [String] = []

        // 1. Try direct original download URL (best for 88VIP / SVIP 4K HDR)
        do {
            let rawJSON = try await fetchJSON(
                urlString: "\(Self.driveBase)/file/download?pr=ucpro&fr=pc",
                method: "POST",
                body: ["fids": [fileID]],
                cookie: cookie
            )
            try ensureSuccess(rawJSON)
            if let dataArr = rawJSON["data"] as? [[String: Any]],
               let first = dataArr.first,
               let downloadURL = first["download_url"] as? String,
               !downloadURL.isEmpty {
            resolutions.append(PlayableResolution(
                id: "original",
                label: "原画直链",
                url: downloadURL,
                headers: headers,
                bitrate: nil,
                width: nil,
                height: nil
            ))
            } else {
                failureReasons.append("原画直链：接口未返回下载地址")
            }
        } catch {
            failureReasons.append("原画直链：\(error.localizedDescription)")
        }

        // 2. Also fetch transcoded streaming tiers via file/v2/play
        do {
            let playJSON = try await fetchJSON(
                urlString: "\(Self.driveBase)/file/v2/play?pr=ucpro&fr=pc",
                method: "POST",
                body: ["fid": fileID, "resolutions": "normal,low,high,super,2k,4k", "supports": "fmp4,m3u8"],
                cookie: cookie
            )
            try ensureSuccess(playJSON)
            if let data = playJSON["data"] as? [String: Any],
               let list = data["video_list"] as? [[String: Any]],
               !list.isEmpty {
            let labelMap: [String: String] = [
                "4k": "4K",
                "2k": "2K",
                "super": "超清",
                "high": "高清",
                "normal": "流畅",
                "low": "极速"
            ]
            for entry in list {
                let resKey = (entry["resolution"] as? String)?.lowercased() ?? "stream"
                guard let videoInfo = entry["video_info"] as? [String: Any],
                      let url = videoInfo["url"] as? String,
                      !url.isEmpty else { continue }
                let label = labelMap[resKey] ?? resKey.uppercased()
                let bitrate = videoInfo["bitrate"] as? Int
                let width = videoInfo["width"] as? Int
                let height = videoInfo["height"] as? Int
                resolutions.append(PlayableResolution(
                    id: resKey,
                    label: label,
                    url: url,
                    headers: headers,
                    bitrate: bitrate,
                    width: width,
                    height: height
                ))
            }
            } else {
                failureReasons.append("转码播放：接口未返回播放列表")
            }
        } catch {
            failureReasons.append("转码播放：\(error.localizedDescription)")
        }

        guard !resolutions.isEmpty else {
            let detail = failureReasons.isEmpty ? "" : "（\(failureReasons.joined(separator: "；"))）"
            throw QuarkError.apiError(code: -1, message: "未能获取到可用的播放地址\(detail)")
        } 

        if preferHighest {
            let rank: [String: Int] = ["original": 100, "4k": 90, "2k": 80, "super": 70, "high": 60, "normal": 50, "low": 40]
            resolutions.sort { (rank[$0.id] ?? 0) > (rank[$1.id] ?? 0) }
        }
        return resolutions
    }

    // MARK: - Helpers

    private func fetchJSON(
        urlString: String,
        method: String,
        body: [String: Any]? = nil,
        cookie: String
    ) async throws -> [String: Any] {
        let data = try await fetchData(urlString: urlString, method: method, body: body, cookie: cookie)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw QuarkError.networkFailure("响应不是有效的 JSON")
        }
        return json
    }

    private func fetchData(
        urlString: String,
        method: String,
        body: [String: Any]? = nil,
        cookie: String
    ) async throws -> Data {
        guard let url = URL(string: urlString) else {
            throw QuarkError.networkFailure("无效地址")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = method == "GET" ? 15 : 20
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        request.setValue("https://pan.quark.cn/", forHTTPHeaderField: "Referer")
        request.setValue("https://pan.quark.cn", forHTTPHeaderField: "Origin")
        request.setValue(Self.defaultUA, forHTTPHeaderField: "User-Agent")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        // Idempotent GETs retry once on network errors / 5xx; writes
        // (login, save, delete, playback POSTs) never retry.
        let maxAttempts = method == "GET" ? 2 : 1
        var lastError: Error = QuarkError.networkFailure("未知错误")
        for attempt in 0..<maxAttempts {
            if attempt > 0 {
                try await Task.sleep(for: .milliseconds(400))
            }
            do {
                let (data, response) = try await session.data(for: request)
                if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
                    if http.statusCode == 401 || http.statusCode == 403 {
                        throw QuarkError.apiError(code: http.statusCode, message: "登录状态已失效，请重新登录网盘")
                    }
                    if http.statusCode >= 500 {
                        throw QuarkError.apiError(code: http.statusCode, message: "网盘服务暂时不可用（HTTP \(http.statusCode)）")
                    }
                    // Other 4xx: return the body so ensureSuccess can surface
                    // the API's own message.
                }
                return data
            } catch let error as QuarkError {
                lastError = error
                if case let .apiError(code, _) = error, code >= 500, attempt + 1 < maxAttempts {
                    continue
                }
                // Path only: query strings carry file/share ids.
                AppLog.failure(.quark, "夸克请求 \(method) \(url.path)", error)
                throw error
            } catch {
                lastError = error
                if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                    throw QuarkError.networkFailure("请求已取消")
                }
                if attempt + 1 == maxAttempts {
                    AppLog.failure(.quark, "夸克请求 \(method) \(url.path)", error)
                    throw QuarkError.networkFailure(error.localizedDescription)
                }
            }
        }
        throw lastError 
    }

    private func ensureSuccess(_ json: [String: Any]) throws {
        // API-level failures for share parse / save / playback resolve all
        // funnel through here. Only the status code and the API's own
        // message are logged (AppLog sanitizes); never cookies or links.
        if let status = json["status"] as? Int, status >= 400 {
            let msg = (json["message"] as? String) ?? "请求失败 (\(status))"
            AppLog.record(.quark, .error, "夸克接口失败 status=\(status) \(msg)")
            throw QuarkError.apiError(code: status, message: msg)
        }
        if let code = json["code"] as? Int, code != 0 {
            let msg = (json["message"] as? String) ?? "接口错误 (\(code))"
            AppLog.record(.quark, .error, "夸克接口失败 code=\(code) \(msg)")
            throw QuarkError.apiError(code: code, message: msg)
        }
    }

    private func int64(from value: Any?) -> Int64? {
        if let v = value as? Int64 { return v }
        if let v = value as? Int { return Int64(v) }
        if let v = value as? Double { return Int64(v) }
        if let s = value as? String { return Int64(s) }
        return nil
    }

    private func double(from value: Any?) -> Double? {
        if let v = value as? Double { return v }
        if let v = value as? Int { return Double(v) }
        if let s = value as? String { return Double(s) }
        return nil
    }
}
