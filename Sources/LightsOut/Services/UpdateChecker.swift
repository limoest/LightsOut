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
}

enum UpdateCheckOutcome: Sendable, Equatable {
    case upToDate(current: String)
    case updateAvailable(GitHubReleaseInfo)
    case noReleasePublished
    case failed(String)
}

nonisolated struct UpdateChecker {
    let repo: String

    init(repo: String = AppVersionInfo.githubRepo) {
        self.repo = repo
    }

    func checkLatest(currentVersion: String = AppVersionInfo.currentVersion) async -> UpdateCheckOutcome {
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
                if http.statusCode == 403 {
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
        let lhs = normalizeVersion(candidate).split(separator: ".").map { Int($0) ?? 0 }
        let rhs = normalizeVersion(current).split(separator: ".").map { Int($0) ?? 0 }
        let count = max(lhs.count, rhs.count)
        for i in 0..<count {
            let l = i < lhs.count ? lhs[i] : 0
            let r = i < rhs.count ? rhs[i] : 0
            if l != r { return l > r }
        }
        return false
    }
}
