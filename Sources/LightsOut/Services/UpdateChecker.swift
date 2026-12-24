import AppKit
import Foundation

nonisolated struct GitHubReleaseInfo: Sendable, Hashable, Identifiable {
    var id: String { tagName }
    let tagName: String
    let version: String
    let name: String
    let body: String
    let htmlURL: String
    let dmgDownloadURL: String?
    let publishedAtText: String?

    var bestDownloadURL: URL? {
        if let dmg = dmgDownloadURL, let url = URL(string: dmg) {
            return url
        }
        return URL(string: htmlURL)
    }

    var releasePageURL: URL? {
        URL(string: htmlURL)
    }

    /// Release notes as readable plain text: Markdown structure is kept
    /// (headings, lists), but images, badges, HTML tags and link syntax
    /// are stripped so the notes sheet never shows raw markup noise.
    var displayNotes: String {
        Self.plainTextNotes(fromMarkdown: body)
    }

    /// "2026-12-23T15:50:07Z" -> "2026年12月23日"; nil when unknown.
    var publishedDateText: String? {
        guard let publishedAtText else { return nil }
        guard let date = Self.parseISO8601Date(publishedAtText) else { return nil }
        return Self.formatChineseDate(date)
    }

    private static func parseISO8601Date(_ raw: String) -> Date? {
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFrac.date(from: raw) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: raw)
    }

    private static func formatChineseDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月d日"
        return formatter.string(from: date)
    }

    static func plainTextNotes(fromMarkdown markdown: String) -> String {
        var text = markdown
        let replacements: [(pattern: String, template: String)] = [
            // Images / badges carry no information in plain text.
            (#"!\[[^\]]*\]\([^)]*\)"#, ""),
            // [label](url) -> label
            (#"\[([^\]]+)\]\([^)]*\)"#, "$1"),
            // HTML tags
            (#"<[^>]+>"#, ""),
            // Heading markers, keep the heading text
            (#"(?m)^#{1,6}\s+"#, ""),
            // Bold / italic markers
            (#"\*\*([^*]+)\*\*"#, "$1"),
            (#"__([^_]+)__"#, "$1"),
            // Inline code ticks
            (#"`([^`]+)`"#, "$1"),
            // Horizontal rules
            (#"(?m)^\s*(-{3,}|\*{3,})\s*$"#, ""),
        ]
        for (pattern, template) in replacements {
            text = text.replacingOccurrences(
                of: pattern,
                with: template,
                options: .regularExpression
            )
        }
        // Collapse the blank-line runs left behind by stripped markup.
        text = text.replacingOccurrences(
            of: #"\n{3,}"#,
            with: "\n\n",
            options: .regularExpression
        )
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum UpdateCheckOutcome: Sendable, Equatable {
    case upToDate(current: String)
    case updateAvailable(GitHubReleaseInfo)
    case noReleasePublished
    case failed(String)
}

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

nonisolated struct UpdateChecker {
    let repo: String

    init(repo: String = AppVersionInfo.githubRepo) {
        self.repo = repo
    }

    func checkLatest(currentVersion: String = AppVersionInfo.currentVersion) async -> UpdateCheckOutcome {
        // 1. Primary path: GitHub's `releases/latest` redirect does NOT consume the
        //    strict 60 req/hr unauthenticated `api.github.com` quota (which frequently
        //    403s on shared Wi-Fi / proxy IPs).
        if let webOutcome = await checkViaWebRedirect(currentVersion: currentVersion) {
            switch webOutcome {
            case .upToDate, .noReleasePublished, .updateAvailable:
                return webOutcome
            case .failed:
                break
            }
        }

        // 2. Fallback: REST API JSON
        return await checkViaRESTAPI(currentVersion: currentVersion)
    }

    private func checkViaWebRedirect(currentVersion: String) async -> UpdateCheckOutcome? {
        guard let url = URL(string: "https://github.com/\(repo)/releases/latest") else {
            return .failed("仓库地址配置无效")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 10
        request.setValue("LightsOut/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        let session = URLSession(configuration: .ephemeral, delegate: NoRedirectDelegate(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        do {
            let (_, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return nil }
            if http.statusCode == 404 {
                return .noReleasePublished
            }
            guard (300...399).contains(http.statusCode),
                  let location = http.value(forHTTPHeaderField: "Location") else {
                return nil
            }
            guard let tag = Self.parseTag(fromRedirectLocation: location) else {
                if location.hasSuffix("/releases") || location.contains("/releases?") {
                    return .noReleasePublished
                }
                return nil
            }
            let version = Self.normalizeVersion(tag)
            guard Self.isVersion(version, newerThan: currentVersion) else {
                return .upToDate(current: currentVersion)
            }

            // Newer version found: try REST API for rich release notes, otherwise fall back
            // to `expanded_assets` HTML so users still get the direct DMG download URL.
            if case let .updateAvailable(detailed) = await checkViaRESTAPI(currentVersion: currentVersion) {
                return .updateAvailable(detailed)
            }

            let dmgURL = await fetchDMGDownloadURL(forTag: tag, currentVersion: currentVersion)
            let htmlURL = "https://github.com/\(repo)/releases/tag/\(tag)"
            return .updateAvailable(GitHubReleaseInfo(
                tagName: tag,
                version: version,
                name: "关灯 \(tag)",
                body: "",
                htmlURL: htmlURL,
                dmgDownloadURL: dmgURL,
                publishedAtText: nil
            ))
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private func fetchDMGDownloadURL(forTag tag: String, currentVersion: String) async -> String? {
        let encodedTag = tag.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? tag
        guard let url = URL(string: "https://github.com/\(repo)/releases/expanded_assets/\(encodedTag)") else {
            return nil
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue("LightsOut/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let html = String(data: data, encoding: .utf8) else {
            return nil
        }
        return Self.parseDMGURL(fromExpandedAssetsHTML: html)
    }

    private func checkViaRESTAPI(currentVersion: String) async -> UpdateCheckOutcome {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            return .failed("仓库地址配置无效")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("LightsOut/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse {
                if http.statusCode == 404 {
                    return .noReleasePublished
                }
                if http.statusCode == 403 || http.statusCode == 429 {
                    return .failed("GitHub 请求过于频繁，请稍后再试")
                }
                if http.statusCode >= 400 {
                    return .failed("检查失败（HTTP \(http.statusCode)）")
                }
            }
            guard let release = Self.parseReleaseJSON(data: data) else {
                return .failed("无法解析更新信息")
            }
            if Self.isVersion(release.version, newerThan: currentVersion) {
                return .updateAvailable(release)
            }
            return .upToDate(current: currentVersion)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    static func parseTag(fromRedirectLocation location: String) -> String? {
        guard let range = location.range(of: "/releases/tag/") else { return nil }
        let after = location[range.upperBound...]
        let raw = after.split(separator: "?").first.map(String.init) ?? String(after)
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !trimmed.isEmpty else { return nil }
        return trimmed.removingPercentEncoding ?? trimmed
    }

    static func parseDMGURL(fromExpandedAssetsHTML html: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"href="(/[^"]+/releases/download/[^"]+\.dmg)""#, options: [.caseInsensitive]) else {
            return nil
        }
        let nsRange = NSRange(html.startIndex..<html.endIndex, in: html)
        guard let match = regex.firstMatch(in: html, range: nsRange),
              let pathRange = Range(match.range(at: 1), in: html) else {
            return nil
        }
        return "https://github.com\(html[pathRange])"
    }

    static func parseReleaseJSON(data: Data) -> GitHubReleaseInfo? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String, !tag.isEmpty,
              let htmlURL = json["html_url"] as? String, !htmlURL.isEmpty else {
            return nil
        }
        let version = normalizeVersion(tag)
        let title = (json["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = (json["body"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let published = json["published_at"] as? String

        var dmgURL: String?
        if let assets = json["assets"] as? [[String: Any]] {
            let dmgAsset = assets.first { asset in
                let name = ((asset["name"] as? String) ?? "").lowercased()
                return name.hasSuffix(".dmg")
            }
            dmgURL = dmgAsset?["browser_download_url"] as? String
        }

        return GitHubReleaseInfo(
            tagName: tag,
            version: version,
            name: (title?.isEmpty == false) ? title! : tag,
            body: body,
            htmlURL: htmlURL,
            dmgDownloadURL: dmgURL,
            publishedAtText: published
        )
    }

    static func normalizeVersion(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"^[vV]"#, with: "", options: .regularExpression)
            .split(separator: "-").first.map(String.init) ?? raw
    }

    static func isVersion(_ candidate: String, newerThan current: String) -> Bool {
        let cleanCand = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"^[vV]"#, with: "", options: .regularExpression)
        let cleanCurr = current.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"^[vV]"#, with: "", options: .regularExpression)
        let candParts = cleanCand.split(separator: "-", maxSplits: 1)
        let currParts = cleanCurr.split(separator: "-", maxSplits: 1)
        let lhs = (candParts.first ?? "").split(separator: ".").map { Int($0) ?? 0 }
        let rhs = (currParts.first ?? "").split(separator: ".").map { Int($0) ?? 0 }
        let count = max(lhs.count, rhs.count)
        for i in 0..<count {
            let l = i < lhs.count ? lhs[i] : 0
            let r = i < rhs.count ? rhs[i] : 0
            if l != r { return l > r }
        }
        // Same numeric core: stable (no prerelease) > prerelease (e.g. 1.5.0 > 1.5.0-beta.1)
        let candPre = candParts.count > 1 ? String(candParts[1]) : nil
        let currPre = currParts.count > 1 ? String(currParts[1]) : nil
        if candPre == nil && currPre != nil { return true }
        if let c = candPre, let cur = currPre { return c.localizedStandardCompare(cur) == .orderedDescending }
        return false
    }
}
