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
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        self.session = URLSession(configuration: config)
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
        guard var comps = URLComponents(string: "\(base)\(path)") else { throw URLError(.badURL) }
        comps.queryItems = [URLQueryItem(name: "withRelated", value: "true")]
        guard let url = comps.url else { throw URLError(.badURL) }

        var req = URLRequest(url: url)
        applyAuthHeaders(to: &req, path: path, appID: appID, appSecret: appSecret)

        let (data, response) = try await session.data(for: req)
        try ensureValidResponse(data: data, response: response)
        return Self.parseCommentsResponse(data: data)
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
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["comments"] as? [[String: Any]] else {
            return []
        }
        var comments: [DanmakuComment] = []
        comments.reserveCapacity(list.count)
        for (idx, dict) in list.enumerated() {
            guard let msg = dict["m"] as? String,
                  !msg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let p = dict["p"] as? String else { continue }
            let parts = p.split(separator: ",")
            guard let time = parts.first.flatMap({ Double($0) }) else { continue }
            let modeRaw = parts.count > 1 ? (Int(parts[1]) ?? 1) : 1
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
