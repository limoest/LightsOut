import Foundation
import SwiftUI

enum AppTab: String, CaseIterable, Identifiable, Sendable {
    case home
    case tracking
    case netdisk
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "首页"
        case .tracking: "追剧"
        case .netdisk: "我的网盘"
        case .settings: "我的"
        }
    }

    var systemImage: String {
        switch self {
        case .home: "sparkles.tv"
        case .tracking: "bookmark.fill"
        case .netdisk: "cloud.fill"
        case .settings: "person.crop.circle"
        }
    }
}

enum AppearanceMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case system
    case dark
    case light

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "跟随系统"
        case .dark: "深色"
        case .light: "浅色"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .dark: .dark
        case .light: .light
        }
    }
}

enum MediaKind: String, Codable, Sendable {
    case movie
    case series
    case anime
    case variety
    case documentary
    case file

    var label: String {
        switch self {
        case .movie: "电影"
        case .series: "剧集"
        case .anime: "动画"
        case .variety: "综艺"
        case .documentary: "纪录片"
        case .file: "视频"
        }
    }
}

enum CloudDriveProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case quark
    case baidu
    case aliyun
    case uc
    case drive115
    case drive123
    case other

    static var supportedDrives: [CloudDriveProvider] {
        [.quark, .baidu, .aliyun, .uc, .drive115, .drive123]
    }

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .quark: "夸克"
        case .baidu: "百度"
        case .aliyun: "阿里"
        case .uc: "UC"
        case .drive115: "115"
        case .drive123: "123"
        case .other: "网盘"
        }
    }

    var fullName: String {
        switch self {
        case .quark: "夸克网盘"
        case .baidu: "百度网盘"
        case .aliyun: "阿里云盘"
        case .uc: "UC 网盘"
        case .drive115: "115 网盘"
        case .drive123: "123 云盘"
        case .other: "网盘"
        }
    }

    var loginURL: String {
        switch self {
        case .quark: "https://pan.quark.cn/"
        case .baidu: "https://pan.baidu.com/"
        case .aliyun: "https://www.alipan.com/"
        case .uc: "https://drive.uc.cn/"
        case .drive115: "https://115.com/"
        case .drive123: "https://www.123pan.com/"
        case .other: "https://pan.quark.cn/"
        }
    }

    var cookieDomain: String {
        switch self {
        case .quark: "quark.cn"
        case .baidu: "baidu.com"
        case .aliyun: "alipan.com"
        case .uc: "uc.cn"
        case .drive115: "115.com"
        case .drive123: "123pan.com"
        case .other: ""
        }
    }

    var accentColor: Color {
        switch self {
        case .quark: Color(red: 0.31, green: 0.56, blue: 1.0)
        case .baidu: Color(red: 0.24, green: 0.48, blue: 0.96)
        case .aliyun: Color(red: 0.48, green: 0.42, blue: 0.96)
        case .uc: Color(red: 0.98, green: 0.52, blue: 0.20)
        case .drive115: Color(red: 0.16, green: 0.68, blue: 0.66)
        case .drive123: Color(red: 0.36, green: 0.72, blue: 0.42)
        case .other: Color(red: 0.45, green: 0.56, blue: 0.68)
        }
    }
}

struct MediaEpisode: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var index: Int
    var title: String
    var durationSeconds: Double?
    var fileId: String?
    var shareFidToken: String?
    var sizeBytes: Int64?
    var streamURL: String?

    init(
        id: String,
        index: Int,
        title: String,
        durationSeconds: Double? = nil,
        fileId: String? = nil,
        shareFidToken: String? = nil,
        sizeBytes: Int64? = nil,
        streamURL: String? = nil
    ) {
        self.id = id
        self.index = index
        self.title = title
        self.durationSeconds = durationSeconds
        self.fileId = fileId
        self.shareFidToken = shareFidToken
        self.sizeBytes = sizeBytes
        self.streamURL = streamURL
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        index = c.decodeLossy(Int.self, forKey: .index, default: 1)
        title = c.decodeLossy(String.self, forKey: .title, default: "第 1 集")
        durationSeconds = try? c.decodeIfPresent(Double.self, forKey: .durationSeconds)
        fileId = try? c.decodeIfPresent(String.self, forKey: .fileId)
        shareFidToken = try? c.decodeIfPresent(String.self, forKey: .shareFidToken)
        sizeBytes = try? c.decodeIfPresent(Int64.self, forKey: .sizeBytes)
        streamURL = try? c.decodeIfPresent(String.self, forKey: .streamURL)
    }

    var formattedSize: String? {
        guard let sizeBytes, sizeBytes > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }
}

struct MediaSourceLine: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var title: String
    var sourceName: String
    var provider: CloudDriveProvider
    var shareURL: String?
    var directPlayURL: String?
    var passcode: String?
    var sharePwdID: String? = nil
    var shareStoken: String? = nil
    var qualityTags: [String]
    var sizeText: String?
    var updatedAtText: String?
    var episodes: [MediaEpisode]

    init(
        id: String,
        title: String,
        sourceName: String,
        provider: CloudDriveProvider,
        shareURL: String? = nil,
        directPlayURL: String? = nil,
        passcode: String? = nil,
        sharePwdID: String? = nil,
        shareStoken: String? = nil,
        qualityTags: [String] = [],
        sizeText: String? = nil,
        updatedAtText: String? = nil,
        episodes: [MediaEpisode] = []
    ) {
        self.id = id
        self.title = title
        self.sourceName = sourceName
        self.provider = provider
        self.shareURL = shareURL
        self.directPlayURL = directPlayURL
        self.passcode = passcode
        self.sharePwdID = sharePwdID
        self.shareStoken = shareStoken
        self.qualityTags = qualityTags
        self.sizeText = sizeText
        self.updatedAtText = updatedAtText
        self.episodes = episodes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        let decodedLineTitle = c.decodeLossy(String.self, forKey: .title, default: "")
        guard !decodedLineTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .title, in: c, debugDescription: "missing title"
            )
        }
        title = decodedLineTitle
        sourceName = c.decodeLossy(String.self, forKey: .sourceName, default: "网盘")
        provider = c.decodeLossy(CloudDriveProvider.self, forKey: .provider, default: .other)
        shareURL = try? c.decodeIfPresent(String.self, forKey: .shareURL)
        directPlayURL = try? c.decodeIfPresent(String.self, forKey: .directPlayURL)
        passcode = try? c.decodeIfPresent(String.self, forKey: .passcode)
        sharePwdID = try? c.decodeIfPresent(String.self, forKey: .sharePwdID)
        shareStoken = try? c.decodeIfPresent(String.self, forKey: .shareStoken)
        qualityTags = c.decodeLossyArray(String.self, forKey: .qualityTags)
        sizeText = try? c.decodeIfPresent(String.self, forKey: .sizeText)
        updatedAtText = try? c.decodeIfPresent(String.self, forKey: .updatedAtText)
        episodes = c.decodeLossyArray(MediaEpisode.self, forKey: .episodes)
    }
}

struct PaletteSeed: Hashable, Codable, Sendable {
    var primaryHex: String
    var secondaryHex: String
    var accentHex: String

    static let cinemaPresets: [PaletteSeed] = [
        PaletteSeed(primaryHex: "#1B2845", secondaryHex: "#0B1020", accentHex: "#F59E0B"),
        PaletteSeed(primaryHex: "#2D1B3D", secondaryHex: "#0F0A1A", accentHex: "#F472B6"),
        PaletteSeed(primaryHex: "#103238", secondaryHex: "#07161B", accentHex: "#38BDF8"),
        PaletteSeed(primaryHex: "#3B2218", secondaryHex: "#140B08", accentHex: "#FB923C"),
        PaletteSeed(primaryHex: "#1E293B", secondaryHex: "#090D16", accentHex: "#60A5FA"),
        PaletteSeed(primaryHex: "#233022", secondaryHex: "#0C140C", accentHex: "#34D399")
    ]
}

struct MediaItem: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var title: String
    var subtitle: String?
    var year: Int?
    var kind: MediaKind
    var rating: Double?
    var overview: String
    var genres: [String]
    var qualityTags: [String]
    var posterURL: String?
    var backdropURL: String?
    var tmdbID: Int?
    var sourceLines: [MediaSourceLine]
    var isDemo: Bool = false
    var paletteSeed: PaletteSeed

    init(
        id: String,
        title: String,
        subtitle: String? = nil,
        year: Int? = nil,
        kind: MediaKind = .movie,
        rating: Double? = nil,
        overview: String = "",
        genres: [String] = [],
        qualityTags: [String] = [],
        posterURL: String? = nil,
        backdropURL: String? = nil,
        tmdbID: Int? = nil,
        sourceLines: [MediaSourceLine] = [],
        isDemo: Bool = false,
        paletteSeed: PaletteSeed = PaletteSeed.cinemaPresets[0]
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.year = year
        self.kind = kind
        self.rating = rating
        self.overview = overview
        self.genres = genres
        self.qualityTags = qualityTags
        self.posterURL = posterURL
        self.backdropURL = backdropURL
        self.tmdbID = tmdbID
        self.sourceLines = sourceLines
        self.isDemo = isDemo
        self.paletteSeed = paletteSeed
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        // A record without a title is corrupt, not "未命名": throwing
        // here lets LossyDecodableArray drop just that entry instead
        // of resurrecting a phantom favourite/history row.
        let decodedTitle = c.decodeLossy(String.self, forKey: .title, default: "")
        guard !decodedTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .title, in: c, debugDescription: "missing title"
            )
        }
        title = decodedTitle
        subtitle = try? c.decodeIfPresent(String.self, forKey: .subtitle)
        year = try? c.decodeIfPresent(Int.self, forKey: .year)
        kind = c.decodeLossy(MediaKind.self, forKey: .kind, default: .movie)
        rating = try? c.decodeIfPresent(Double.self, forKey: .rating)
        overview = c.decodeLossy(String.self, forKey: .overview, default: "")
        genres = c.decodeLossyArray(String.self, forKey: .genres)
        qualityTags = c.decodeLossyArray(String.self, forKey: .qualityTags)
        posterURL = try? c.decodeIfPresent(String.self, forKey: .posterURL)
        backdropURL = try? c.decodeIfPresent(String.self, forKey: .backdropURL)
        tmdbID = try? c.decodeIfPresent(Int.self, forKey: .tmdbID)
        sourceLines = c.decodeLossyArray(MediaSourceLine.self, forKey: .sourceLines)
        isDemo = c.decodeLossy(Bool.self, forKey: .isDemo, default: false)
        paletteSeed = c.decodeLossy(PaletteSeed.self, forKey: .paletteSeed, default: PaletteSeed.cinemaPresets[0])
    }

    var primaryProvider: CloudDriveProvider? {
        sourceLines.first?.provider
    }

    /// Original / foreign title when distinct from the localized Chinese title.
    var bilingualSubtitle: String? {
        guard !isDemo,
              let sub = subtitle?.trimmingCharacters(in: .whitespacesAndNewlines),
              !sub.isEmpty,
              sub.caseInsensitiveCompare(title.trimmingCharacters(in: .whitespacesAndNewlines)) != .orderedSame else {
            return nil
        }
        return sub
    }

    var allQualityTags: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for tag in qualityTags + sourceLines.flatMap(\.qualityTags) where seen.insert(tag).inserted {
            result.append(tag)
        }
        return Array(result.prefix(4))
    }
}

struct NetdiskResult: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var title: String
    var cleanTitle: String
    var shareURL: String?
    var directPlayURL: String?
    var passcode: String?
    var provider: CloudDriveProvider
    var sourceName: String
    var qualityTags: [String]
    var sizeText: String?
    var updatedAtText: String?
    var posterURL: String?
    var year: Int?
    var overview: String?
    var rawEpisodes: [MediaEpisode]
}

struct NetdiskFile: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var name: String
    var isFolder: Bool
    var sizeBytes: Int64
    var updatedAt: Date?
    var parentID: String
    var thumbnailURL: String?
    var durationSeconds: Double?
    var shareFidToken: String?

    var isVideo: Bool {
        guard !isFolder else { return false }
        let ext = (name as NSString).pathExtension.lowercased()
        return Self.videoExtensions.contains(ext)
    }

    static let videoExtensions: Set<String> = [
        "mp4", "mkv", "mov", "avi", "flv", "wmv", "ts", "m2ts", "webm", "m4v", "rmvb", "iso"
    ]

    var formattedSize: String {
        guard !isFolder, sizeBytes > 0 else { return "" }
        return ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }
}

struct WatchRecord: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var item: MediaItem
    var episodeID: String?
    var episodeTitle: String?
    var sourceLineID: String?
    var positionSeconds: Double
    var durationSeconds: Double
    var lastWatchedAt: Date

    init(
        id: String,
        item: MediaItem,
        episodeID: String? = nil,
        episodeTitle: String? = nil,
        sourceLineID: String? = nil,
        positionSeconds: Double = 0,
        durationSeconds: Double = 0,
        lastWatchedAt: Date = Date()
    ) {
        self.id = id
        self.item = item
        self.episodeID = episodeID
        self.episodeTitle = episodeTitle
        self.sourceLineID = sourceLineID
        self.positionSeconds = positionSeconds
        self.durationSeconds = durationSeconds
        self.lastWatchedAt = lastWatchedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        item = try c.decode(MediaItem.self, forKey: .item)
        id = c.decodeLossy(String.self, forKey: .id, default: item.id)
        episodeID = try? c.decodeIfPresent(String.self, forKey: .episodeID)
        episodeTitle = try? c.decodeIfPresent(String.self, forKey: .episodeTitle)
        sourceLineID = try? c.decodeIfPresent(String.self, forKey: .sourceLineID)
        positionSeconds = c.decodeLossy(Double.self, forKey: .positionSeconds, default: 0)
        durationSeconds = c.decodeLossy(Double.self, forKey: .durationSeconds, default: 0)
        lastWatchedAt = c.decodeLossyDate(forKey: .lastWatchedAt, default: .distantPast)
    }

    var progress: Double {
        guard durationSeconds > 0 else { return 0 }
        return min(max(positionSeconds / durationSeconds, 0), 1)
    }

    var formattedProgress: String {
        let pos = Self.formatTime(positionSeconds)
        guard durationSeconds > 0 else { return pos }
        return "\(pos) / \(Self.formatTime(durationSeconds))"
    }

    static func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "00:00" }
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }
}

struct PlayableResolution: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var label: String
    var url: String
    var headers: [String: String]
    var bitrate: Int?
    var width: Int?
    var height: Int?
}

struct PlaybackSession: Identifiable, Hashable, Sendable {
    var id: String = UUID().uuidString
    var item: MediaItem
    var sourceLine: MediaSourceLine?
    var episode: MediaEpisode?
    var resolutions: [PlayableResolution]
    var selectedResolutionID: String
    var resumeSeconds: Double
    var savedFileIDsToClean: [String]
    var localFileURL: URL?

    var currentResolution: PlayableResolution? {
        resolutions.first { $0.id == selectedResolutionID } ?? resolutions.first
    }
}

enum DanmakuMode: Int, Codable, Sendable {
    case scroll = 1
    case bottom = 4
    case top = 5
}

struct DanmakuComment: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var timeSeconds: Double
    var mode: DanmakuMode
    var colorHex: UInt32
    var text: String
}

struct DanmakuSearchAnime: Identifiable, Hashable, Codable, Sendable {
    var id: Int
    var title: String
    var typeDescription: String?
    var imageURL: String?
    var episodes: [DanmakuSearchEpisode]
}

struct DanmakuSearchEpisode: Identifiable, Hashable, Codable, Sendable {
    var id: Int
    var title: String
}

struct SubtitleCue: Identifiable, Hashable, Sendable {
    var id: Int
    var startSeconds: Double
    var endSeconds: Double
    var text: String
}

struct SubtitleTrack: Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var language: String
    var format: String
    var cues: [SubtitleCue]
    var sourceName: String
    /// Running prefix maximum of `endSeconds` so overlapping cues (e.g. bilingual
    /// ASS tracks with two simultaneous Dialogue lines) can be found in O(log n + k).
    private let maxEndPrefix: [Double]

    init(id: String, title: String, language: String, format: String, cues: [SubtitleCue], sourceName: String) {
        self.id = id
        self.title = title
        self.language = language
        self.format = format
        self.cues = cues
        self.sourceName = sourceName
        var prefix: [Double] = []
        prefix.reserveCapacity(cues.count)
        var running = -Double.infinity
        for cue in cues {
            if cue.endSeconds > running { running = cue.endSeconds }
            prefix.append(running)
        }
        self.maxEndPrefix = prefix
    }

    /// Returns all active cues covering `time` (joining overlapping bilingual lines
    /// cleanly and deduplicating identical lines).
    func activeText(at time: Double) -> String? {
        guard !cues.isEmpty else { return nil }
        // Binary search for the rightmost cue with startSeconds <= time.
        var lo = 0
        var hi = cues.count - 1
        var right = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if cues[mid].startSeconds <= time {
                right = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        guard right >= 0 else { return nil }

        var matched: [SubtitleCue] = []
        var idx = right
        while idx >= 0, maxEndPrefix[idx] >= time {
            let cue = cues[idx]
            if cue.endSeconds >= time {
                matched.append(cue)
            }
            idx -= 1
        }
        guard !matched.isEmpty else { return nil }
        // Preserve original file order (top line first, e.g. Chinese above English).
        matched.reverse()
        var lines: [String] = []
        var seen = Set<String>()
        for cue in matched where seen.insert(cue.text).inserted {
            lines.append(cue.text)
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}

struct SubtitleSearchResult: Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var language: String
    var format: String
    var downloadURL: String?
    var fileID: Int?
    var sourceName: String
    var hearingImpaired: Bool
}
