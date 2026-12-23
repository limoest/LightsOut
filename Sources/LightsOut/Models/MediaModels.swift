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
