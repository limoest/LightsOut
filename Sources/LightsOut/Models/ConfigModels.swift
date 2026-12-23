import Foundation

enum SearchSourceType: String, CaseIterable, Identifiable, Codable, Sendable {
    case panSou
    case cmsJSON

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .panSou: "网盘聚合搜索接口"
        case .cmsJSON: "通用 CMS JSON 接口"
        }
    }

    var shortLabel: String {
        switch self {
        case .panSou: "网盘聚合"
        case .cmsJSON: "CMS 接口"
        }
    }

    var placeholderURL: String {
        switch self {
        case .panSou: "https://你的搜索服务地址"
        case .cmsJSON: "https://你的接口地址/api.php/provide/vod"
        }
    }
}

struct SearchSourceConfig: Identifiable, Hashable, Codable, Sendable {
    var id: UUID = UUID()
    var name: String
    var baseURL: String
    var type: SearchSourceType
    var isEnabled: Bool = true
    var authToken: String = ""
    var onlyQuark: Bool = true
    var customChannels: String = ""
    var lastStatus: String?
    var lastLatencyMs: Int?
}

enum MetadataMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case autoNoKey
    case tmdb

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .autoNoKey: "免配置自动（推荐新手）"
        case .tmdb: "TMDB 接口（超清大图最稳）"
        }
    }

    var descriptionText: String {
        switch self {
        case .autoNoKey: "优先复用搜索源自带海报与简介，缺失时自动从公开影视元数据接口补全，无需注册或填写 Key。"
        case .tmdb: "使用你自己的免费 TMDB API Key，获取 4K 横版背景大图、评分、简介与分季信息；无 Key 时自动回退免配置模式。"
        }
    }
}

enum DanmakuSourceMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case autoNoKey
    case manual

    var id: String { rawValue }

    var shortTitle: String {
        switch self {
        case .autoNoKey: "免配置自动"
        case .manual: "手动配置"
        }
    }

    var descriptionText: String {
        switch self {
        case .autoNoKey: "直接把本地 .xml / .json 弹幕拖进播放画面即可使用，无需申请任何凭证。"
        case .manual: "可自由添加、编辑或删除自定义弹幕服务接口。"
        }
    }
}

enum SubtitleSourceMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case autoNoKey
    case manual

    var id: String { rawValue }

    var shortTitle: String {
        switch self {
        case .autoNoKey: "免配置自动"
        case .manual: "手动配置"
        }
    }

    var descriptionText: String {
        switch self {
        case .autoNoKey: "播放页可直接导入或拖入本地 .srt / .ass / .vtt 字幕，无需注册或填 Key。"
        case .manual: "可自由添加、编辑或删除在线字幕接口。"
        }
    }
}

enum EndpointCategory: String, Codable, Sendable {
    case metadata
    case danmaku
    case subtitle
}

struct CustomEndpointConfig: Identifiable, Hashable, Codable, Sendable {
    var id: UUID = UUID()
    var name: String
    var baseURL: String
    /// `"tmdb"`, `"danmaku"`, `"opensubtitles"`, `"assrt"`
    var kind: String
    var isEnabled: Bool = true
}

struct ICloudSyncConfig: Hashable, Codable, Sendable {
    var isEnabled: Bool = false
    var includeSecrets: Bool = false
    var customFolderPath: String?
    var lastSyncedAt: Date?
    var lastStatus: String?
}

struct DanmakuConfig: Hashable, Codable, Sendable {
    var mode: DanmakuSourceMode = .autoNoKey
    var serverURL: String = ""
    var endpoints: [CustomEndpointConfig] = []
    var isEnabledByDefault: Bool = true
    var opacity: Double = 0.85
    var fontSize: Double = 20
    var displayAreaRatio: Double = 0.55
    var speedSeconds: Double = 9.0
    var offsetSeconds: Double = 0.0
    /// Comments containing any of these words are hidden. Edited in
    /// Settings → 弹幕 as comma/newline-separated text.
    var blockedWords: [String] = []

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decodeIfPresent(DanmakuSourceMode.self, forKey: .mode) ?? .autoNoKey
        let rawServer = try c.decodeIfPresent(String.self, forKey: .serverURL) ?? ""
        serverURL = rawServer
        endpoints = try c.decodeIfPresent([CustomEndpointConfig].self, forKey: .endpoints) ?? []
        isEnabledByDefault = try c.decodeIfPresent(Bool.self, forKey: .isEnabledByDefault) ?? true
        opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? 0.85
        fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? 20
        displayAreaRatio = try c.decodeIfPresent(Double.self, forKey: .displayAreaRatio) ?? 0.55
        speedSeconds = try c.decodeIfPresent(Double.self, forKey: .speedSeconds) ?? 9.0
        offsetSeconds = try c.decodeIfPresent(Double.self, forKey: .offsetSeconds) ?? 0.0
        blockedWords = try c.decodeIfPresent([String].self, forKey: .blockedWords) ?? []
    }
}

struct SubtitleConfig: Hashable, Codable, Sendable {
    var mode: SubtitleSourceMode = .autoNoKey
    var openSubtitlesBaseURL: String = "https://api.opensubtitles.com/api/v1"
    var assrtBaseURL: String = "https://api.assrt.net/v1"
    var endpoints: [CustomEndpointConfig] = []
    var isEnabledByDefault: Bool = true
    var preferredLanguage: String = "zh-cn"
    var fontSize: Double = 24
    var offsetSeconds: Double = 0.0
    var showBackgroundPill: Bool = true
    /// Subtitle style memory (rendered by SubtitleOverlayView; Settings UI
    /// can bind these directly). Outline strength 0 = none, 1 = default,
    /// up to 2 for bright scenes. Background opacity applies to the pill.
    var outlineStrength: Double = 1.0
    var backgroundOpacity: Double = 0.55
    var isBold: Bool = true
    /// Extra distance from the bottom edge, in points, on top of the
    /// control-bar-aware base offset. Negative moves subtitles lower.
    var bottomOffset: Double = 0.0

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decodeIfPresent(SubtitleSourceMode.self, forKey: .mode) ?? .autoNoKey
        openSubtitlesBaseURL = try c.decodeIfPresent(String.self, forKey: .openSubtitlesBaseURL) ?? "https://api.opensubtitles.com/api/v1"
        assrtBaseURL = try c.decodeIfPresent(String.self, forKey: .assrtBaseURL) ?? "https://api.assrt.net/v1"
        endpoints = try c.decodeIfPresent([CustomEndpointConfig].self, forKey: .endpoints) ?? []
        isEnabledByDefault = try c.decodeIfPresent(Bool.self, forKey: .isEnabledByDefault) ?? true
        preferredLanguage = try c.decodeIfPresent(String.self, forKey: .preferredLanguage) ?? "zh-cn"
        fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? 24
        offsetSeconds = try c.decodeIfPresent(Double.self, forKey: .offsetSeconds) ?? 0.0
        showBackgroundPill = try c.decodeIfPresent(Bool.self, forKey: .showBackgroundPill) ?? true
        // Style fields added later; old saved data decodes with defaults.
        outlineStrength = min(max(try c.decodeIfPresent(Double.self, forKey: .outlineStrength) ?? 1.0, 0), 2)
        backgroundOpacity = min(max(try c.decodeIfPresent(Double.self, forKey: .backgroundOpacity) ?? 0.55, 0), 1)
        isBold = try c.decodeIfPresent(Bool.self, forKey: .isBold) ?? true
        bottomOffset = min(max(try c.decodeIfPresent(Double.self, forKey: .bottomOffset) ?? 0.0, -40), 160)
    }
}

struct QuarkAccountProfile: Hashable, Codable, Sendable {
    var nickname: String
    var avatarURL: String?
    var memberType: String?
    var isSVIP: Bool
    var totalCapacityBytes: Int64
    var usedCapacityBytes: Int64
    var lastVerifiedAt: Date

    var capacitySummary: String {
        let used = ByteCountFormatter.string(fromByteCount: usedCapacityBytes, countStyle: .file)
        let total = ByteCountFormatter.string(fromByteCount: totalCapacityBytes, countStyle: .file)
        return "\(used) / \(total)"
    }

    var usageRatio: Double {
        guard totalCapacityBytes > 0 else { return 0 }
        return min(max(Double(usedCapacityBytes) / Double(totalCapacityBytes), 0), 1)
    }
}

/// Selectable accent colour themes. The palette itself lives in
/// GlassTheme (`AccentTheme.palette`); this enum is only the persisted
/// choice, so old saved data without the field decodes as warm orange.
enum AccentTheme: String, CaseIterable, Identifiable, Codable, Sendable {
    case warmOrange
    case tealBlue
    case violet
    case green
    case pink

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .warmOrange: "暖橙"
        case .tealBlue: "青蓝"
        case .violet: "紫罗兰"
        case .green: "森绿"
        case .pink: "樱粉"
        }
    }
}

struct AppSettings: Hashable, Codable, Sendable {
    var appearance: AppearanceMode = .system
    var accentTheme: AccentTheme = .warmOrange
    var glassBarOpacity: Double = 0.72
    var selectedDriveProvider: CloudDriveProvider = .quark
    var preferHighestQuality: Bool = true
    var autoCleanTempFolder: Bool = true
    var tempFolderName: String = "关灯_临时播放"
    var onlyFilterQuarkByDefault: Bool = true
    var showDemoShowcaseOnHome: Bool = true
    var externalPlayerAppPath: String?
    var externalPlayerDisplayName: String?
    var metadataMode: MetadataMode = .autoNoKey
    var metadataProxyURL: String = ""
    var metadataEndpoints: [CustomEndpointConfig] = []
    var danmaku: DanmakuConfig = DanmakuConfig()
    var subtitle: SubtitleConfig = SubtitleConfig()
    var searchSources: [SearchSourceConfig] = []
    var recentSearches: [String] = []
    var lastSeenVersion: String?
    var doubanUserID: String = ""
    var iCloudSync: ICloudSyncConfig = ICloudSyncConfig()

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        appearance = try c.decodeIfPresent(AppearanceMode.self, forKey: .appearance) ?? .system
        accentTheme = try c.decodeIfPresent(AccentTheme.self, forKey: .accentTheme) ?? .warmOrange
        glassBarOpacity = try c.decodeIfPresent(Double.self, forKey: .glassBarOpacity) ?? 0.72
        selectedDriveProvider = try c.decodeIfPresent(CloudDriveProvider.self, forKey: .selectedDriveProvider) ?? .quark
        preferHighestQuality = try c.decodeIfPresent(Bool.self, forKey: .preferHighestQuality) ?? true
        autoCleanTempFolder = try c.decodeIfPresent(Bool.self, forKey: .autoCleanTempFolder) ?? true
        tempFolderName = try c.decodeIfPresent(String.self, forKey: .tempFolderName) ?? "关灯_临时播放"
        onlyFilterQuarkByDefault = try c.decodeIfPresent(Bool.self, forKey: .onlyFilterQuarkByDefault) ?? true
        showDemoShowcaseOnHome = try c.decodeIfPresent(Bool.self, forKey: .showDemoShowcaseOnHome) ?? true
        externalPlayerAppPath = try c.decodeIfPresent(String.self, forKey: .externalPlayerAppPath)
        externalPlayerDisplayName = try c.decodeIfPresent(String.self, forKey: .externalPlayerDisplayName)
        metadataMode = try c.decodeIfPresent(MetadataMode.self, forKey: .metadataMode) ?? .autoNoKey
        metadataProxyURL = try c.decodeIfPresent(String.self, forKey: .metadataProxyURL) ?? ""
        metadataEndpoints = try c.decodeIfPresent([CustomEndpointConfig].self, forKey: .metadataEndpoints) ?? []
        danmaku = try c.decodeIfPresent(DanmakuConfig.self, forKey: .danmaku) ?? DanmakuConfig()
        subtitle = try c.decodeIfPresent(SubtitleConfig.self, forKey: .subtitle) ?? SubtitleConfig()
        searchSources = try c.decodeIfPresent([SearchSourceConfig].self, forKey: .searchSources) ?? []
        recentSearches = try c.decodeIfPresent([String].self, forKey: .recentSearches) ?? []
        lastSeenVersion = try c.decodeIfPresent(String.self, forKey: .lastSeenVersion)
        doubanUserID = try c.decodeIfPresent(String.self, forKey: .doubanUserID) ?? ""
        iCloudSync = try c.decodeIfPresent(ICloudSyncConfig.self, forKey: .iCloudSync) ?? ICloudSyncConfig()
    }
}

enum AppVersionInfo {
    static let githubAuthor = "limoest"
    static let githubAuthorURL = "https://github.com/limoest"
    static let githubAuthorAvatarURL = "https://avatars.githubusercontent.com/u/75194635?s=160&v=4"
    static let githubRepo = "limoest/LightsOut"
    static let githubURL = "https://github.com/limoest/LightsOut"

    /// Single source of truth is `CFBundleShortVersionString` in
    /// Resources/Info.plist (the build scripts read the version from
    /// there too). The literal below is only a fallback for running
    /// outside an app bundle (e.g. `swift run` / unit tests) where
    /// Bundle.main has no Info.plist — keep it in sync with Info.plist
    /// at release time, but never rely on it in the shipped app.
    static let currentVersion: String = {
        if let bundled = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
           !bundled.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return bundled
        }
        return "1.4.2" // fallback only; see comment above
    }()

    static let releaseNotes: [String] = [
        "修复夸克分享解析出现「非法token」的问题（严格编码 Base64 参数）。",
        "播放器支持原画格式（如 MKV）无法直解时自动切换至 4K / 2K / 超清 转码流。",
        "播放器新增缓冲实时网速、分辨率 / 帧率 / 码率显示与杜比视界 DV 标记提示。",
        "搜索源新增「无需认证 / 账号密码 / Token」分段切换，原生支持 PanSou 登录换取 JWT 与过期续期。",
        "优化搜索弹窗磨砂质感、加载居中与弹幕多源自动回退（清晰提示 HTTP 403 等错误）。"
    ]
}

enum DoubanStatus: String, CaseIterable, Identifiable, Codable, Sendable {
    case wish
    case watching
    case watched

    var id: String { rawValue }

    var apiValue: String {
        switch self {
        case .wish: "mark"
        case .watching: "doing"
        case .watched: "done"
        }
    }

    init?(apiStatus: String) {
        switch apiStatus.lowercased() {
        case "mark", "wish": self = .wish
        case "doing", "do": self = .watching
        case "done", "collect": self = .watched
        default: return nil
        }
    }

    var desktopPath: String {
        switch self {
        case .wish: "wish"
        case .watching: "do"
        case .watched: "collect"
        }
    }

    var displayName: String {
        switch self {
        case .wish: "想看"
        case .watching: "在看"
        case .watched: "看过"
        }
    }
}

struct DoubanEntry: Identifiable, Hashable, Codable, Sendable {
    var id: String { item.id }
    var status: DoubanStatus
    var item: MediaItem
    var userRating: Double?
    var comment: String?
    var markedDateText: String?
}

struct DoubanAccountProfile: Hashable, Codable, Sendable {
    var userID: String
    var nickname: String
    var avatarURL: String? = nil
    var lastSyncedAt: Date?
    var wishCount: Int = 0
    var watchingCount: Int = 0
    var watchedCount: Int = 0
}

struct PersistedState: Codable, Sendable {
    var settings: AppSettings = AppSettings()
    var favorites: [MediaItem] = []
    var watchHistory: [WatchRecord] = []
    var doubanEntries: [DoubanEntry] = []
    var doubanProfile: DoubanAccountProfile?
    var quarkProfile: QuarkAccountProfile?
    var tempFileIDs: [String] = []

    enum CodingKeys: String, CodingKey {
        case settings, favorites, watchHistory, doubanEntries, doubanWishList, doubanProfile, quarkProfile, tempFileIDs
    }

    init(
        settings: AppSettings = AppSettings(),
        favorites: [MediaItem] = [],
        watchHistory: [WatchRecord] = [],
        doubanEntries: [DoubanEntry] = [],
        doubanProfile: DoubanAccountProfile? = nil,
        quarkProfile: QuarkAccountProfile? = nil,
        tempFileIDs: [String] = []
    ) {
        self.settings = settings
        self.favorites = favorites
        self.watchHistory = watchHistory
        self.doubanEntries = doubanEntries
        self.doubanProfile = doubanProfile
        self.quarkProfile = quarkProfile
        self.tempFileIDs = tempFileIDs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        settings = try c.decodeIfPresent(AppSettings.self, forKey: .settings) ?? AppSettings()
        favorites = try c.decodeIfPresent([MediaItem].self, forKey: .favorites) ?? []
        watchHistory = try c.decodeIfPresent([WatchRecord].self, forKey: .watchHistory) ?? []
        if let entries = try c.decodeIfPresent([DoubanEntry].self, forKey: .doubanEntries) {
            doubanEntries = entries
        } else if let legacyWish = try c.decodeIfPresent([MediaItem].self, forKey: .doubanWishList) {
            doubanEntries = legacyWish.map { DoubanEntry(status: .wish, item: $0) }
        } else {
            doubanEntries = []
        }
        doubanProfile = try c.decodeIfPresent(DoubanAccountProfile.self, forKey: .doubanProfile)
        quarkProfile = try c.decodeIfPresent(QuarkAccountProfile.self, forKey: .quarkProfile)
        tempFileIDs = try c.decodeIfPresent([String].self, forKey: .tempFileIDs) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(settings, forKey: .settings)
        try c.encode(favorites, forKey: .favorites)
        try c.encode(watchHistory, forKey: .watchHistory)
        try c.encode(doubanEntries, forKey: .doubanEntries)
        try c.encodeIfPresent(doubanProfile, forKey: .doubanProfile)
        try c.encodeIfPresent(quarkProfile, forKey: .quarkProfile)
        try c.encode(tempFileIDs, forKey: .tempFileIDs)
    }
}
