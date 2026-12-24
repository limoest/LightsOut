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

/// Decodes an array tolerantly: any single malformed or future-schema element
/// is skipped instead of aborting the entire persisted state / iCloud backup.
struct LossyDecodableArray<Element: Decodable>: Decodable {
    let elements: [Element]

    /// Swallows one arbitrary JSON value (scalar, array or object) so a
    /// malformed element always advances the unkeyed container. The old
    /// empty-struct version could not decode scalars at all, so the
    /// container never advanced and decoding hung forever.
    private struct AnyDecodable: Decodable {
        private struct DynamicKey: CodingKey {
            var stringValue: String
            var intValue: Int? { nil }
            init?(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }

        init(from decoder: Decoder) throws {
            let single = try decoder.singleValueContainer()
            if single.decodeNil() { return }
            if (try? single.decode(Bool.self)) != nil { return }
            if (try? single.decode(Double.self)) != nil { return }
            if (try? single.decode(String.self)) != nil { return }
            if var unkeyed = try? decoder.unkeyedContainer() {
                while !unkeyed.isAtEnd {
                    _ = try unkeyed.decode(AnyDecodable.self)
                }
                return
            }
            let keyed = try decoder.container(keyedBy: DynamicKey.self)
            for key in keyed.allKeys {
                _ = try keyed.decode(AnyDecodable.self, forKey: key)
            }
        }
    }

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var decoded: [Element] = []
        // Belt and braces against a decoder whose failed element decode
        // does not advance: never iterate more than the element count.
        let maxIterations = container.count.map { $0 + 1 } ?? Int.max
        var iterations = 0
        while !container.isAtEnd {
            iterations += 1
            if iterations > maxIterations { break }
            if let item = try? container.decode(Element.self) {
                decoded.append(item)
            } else if (try? container.decode(AnyDecodable.self)) == nil {
                // Cannot even swallow this value; stop rather than spin.
                break
            }
        }
        self.elements = decoded
    }
}

extension KeyedDecodingContainer {
    /// Decodes a `RawRepresentable` / `Decodable` field tolerantly: unknown
    /// enum cases from newer app versions fall back to `defaultValue` instead
    /// of throwing `dataCorrupted` and aborting backup recovery.
    func decodeLossy<T: Decodable>(_ type: T.Type, forKey key: Key, default defaultValue: T) -> T {
        (try? decodeIfPresent(T.self, forKey: key)) ?? defaultValue
    }

    func decodeLossyArray<T: Decodable>(_ type: T.Type, forKey key: Key) -> [T] {
        (try? decodeIfPresent(LossyDecodableArray<T>.self, forKey: key))?.elements ?? []
    }

    /// Decodes a date stored either as an ISO-8601 string (exported
    /// backups) or as a number (seconds since the reference date, the
    /// `JSONEncoder` default used by state.json / the iCloud envelope),
    /// whichever strategy the caller's decoder was configured with.
    /// Without this, an ISO file read by a default decoder (or a numeric
    /// file read by an ISO decoder) "succeeds" lossily with every date
    /// silently reset to its default, because the surrounding models
    /// swallow the per-field failure.
    func decodeLossyDate(forKey key: Key, default defaultValue: Date) -> Date {
        decodeLossyDateIfPresent(forKey: key) ?? defaultValue
    }

    func decodeLossyDateIfPresent(forKey key: Key) -> Date? {
        if let date = try? decodeIfPresent(Date.self, forKey: key) {
            return date
        }
        if let seconds = try? decodeIfPresent(Double.self, forKey: key) {
            return Date(timeIntervalSinceReferenceDate: seconds)
        }
        if let text = try? decodeIfPresent(String.self, forKey: key) {
            return LossyDateParser.parseISO8601(text)
        }
        return nil
    }
}

enum LossyDateParser {
    static func parseISO8601(_ text: String) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: trimmed) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: trimmed)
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

    init(
        id: UUID = UUID(),
        name: String,
        baseURL: String,
        type: SearchSourceType,
        isEnabled: Bool = true,
        authToken: String = "",
        onlyQuark: Bool = true,
        customChannels: String = "",
        lastStatus: String? = nil,
        lastLatencyMs: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.type = type
        self.isEnabled = isEnabled
        self.authToken = authToken
        self.onlyQuark = onlyQuark
        self.customChannels = customChannels
        self.lastStatus = lastStatus
        self.lastLatencyMs = lastLatencyMs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeLossy(UUID.self, forKey: .id, default: UUID())
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "搜索源"
        baseURL = try c.decode(String.self, forKey: .baseURL)
        type = c.decodeLossy(SearchSourceType.self, forKey: .type, default: .panSou)
        isEnabled = c.decodeLossy(Bool.self, forKey: .isEnabled, default: true)
        authToken = c.decodeLossy(String.self, forKey: .authToken, default: "")
        onlyQuark = c.decodeLossy(Bool.self, forKey: .onlyQuark, default: true)
        customChannels = c.decodeLossy(String.self, forKey: .customChannels, default: "")
        lastStatus = try? c.decodeIfPresent(String.self, forKey: .lastStatus)
        lastLatencyMs = try? c.decodeIfPresent(Int.self, forKey: .lastLatencyMs)
    }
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

    init(id: UUID = UUID(), name: String, baseURL: String, kind: String, isEnabled: Bool = true) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.kind = kind
        self.isEnabled = isEnabled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeLossy(UUID.self, forKey: .id, default: UUID())
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "自定义接口"
        baseURL = try c.decode(String.self, forKey: .baseURL)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "danmaku"
        isEnabled = c.decodeLossy(Bool.self, forKey: .isEnabled, default: true)
    }
}

struct ICloudSyncConfig: Hashable, Codable, Sendable {
    var isEnabled: Bool = false
    var includeSecrets: Bool = false
    var customFolderPath: String?
    var lastSyncedAt: Date?
    var lastStatus: String?

    init(
        isEnabled: Bool = false,
        includeSecrets: Bool = false,
        customFolderPath: String? = nil,
        lastSyncedAt: Date? = nil,
        lastStatus: String? = nil
    ) {
        self.isEnabled = isEnabled
        self.includeSecrets = includeSecrets
        self.customFolderPath = customFolderPath
        self.lastSyncedAt = lastSyncedAt
        self.lastStatus = lastStatus
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = c.decodeLossy(Bool.self, forKey: .isEnabled, default: false)
        includeSecrets = c.decodeLossy(Bool.self, forKey: .includeSecrets, default: false)
        customFolderPath = try? c.decodeIfPresent(String.self, forKey: .customFolderPath)
        lastSyncedAt = c.decodeLossyDateIfPresent(forKey: .lastSyncedAt)
        lastStatus = try? c.decodeIfPresent(String.self, forKey: .lastStatus)
    }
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
    var autoMatchOnPlay: Bool = true

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = c.decodeLossy(DanmakuSourceMode.self, forKey: .mode, default: .autoNoKey)
        serverURL = c.decodeLossy(String.self, forKey: .serverURL, default: "")
        endpoints = c.decodeLossyArray(CustomEndpointConfig.self, forKey: .endpoints)
        isEnabledByDefault = c.decodeLossy(Bool.self, forKey: .isEnabledByDefault, default: true)
        opacity = c.decodeLossy(Double.self, forKey: .opacity, default: 0.85)
        fontSize = c.decodeLossy(Double.self, forKey: .fontSize, default: 20)
        displayAreaRatio = c.decodeLossy(Double.self, forKey: .displayAreaRatio, default: 0.55)
        speedSeconds = c.decodeLossy(Double.self, forKey: .speedSeconds, default: 9.0)
        offsetSeconds = c.decodeLossy(Double.self, forKey: .offsetSeconds, default: 0.0)
        autoMatchOnPlay = c.decodeLossy(Bool.self, forKey: .autoMatchOnPlay, default: true)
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
    var autoMatchOnPlay: Bool = true
    var preferBilingual: Bool = true

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = c.decodeLossy(SubtitleSourceMode.self, forKey: .mode, default: .autoNoKey)
        openSubtitlesBaseURL = c.decodeLossy(String.self, forKey: .openSubtitlesBaseURL, default: "https://api.opensubtitles.com/api/v1")
        assrtBaseURL = c.decodeLossy(String.self, forKey: .assrtBaseURL, default: "https://api.assrt.net/v1")
        endpoints = c.decodeLossyArray(CustomEndpointConfig.self, forKey: .endpoints)
        isEnabledByDefault = c.decodeLossy(Bool.self, forKey: .isEnabledByDefault, default: true)
        preferredLanguage = c.decodeLossy(String.self, forKey: .preferredLanguage, default: "zh-cn")
        fontSize = c.decodeLossy(Double.self, forKey: .fontSize, default: 24)
        offsetSeconds = c.decodeLossy(Double.self, forKey: .offsetSeconds, default: 0.0)
        showBackgroundPill = c.decodeLossy(Bool.self, forKey: .showBackgroundPill, default: true)
        // Style fields added later; old saved data decodes with defaults.
        outlineStrength = min(max(c.decodeLossy(Double.self, forKey: .outlineStrength, default: 1.0), 0), 2)
        backgroundOpacity = min(max(c.decodeLossy(Double.self, forKey: .backgroundOpacity, default: 0.55), 0), 1)
        isBold = c.decodeLossy(Bool.self, forKey: .isBold, default: true)
        bottomOffset = min(max(c.decodeLossy(Double.self, forKey: .bottomOffset, default: 0.0), -40), 160)
        autoMatchOnPlay = c.decodeLossy(Bool.self, forKey: .autoMatchOnPlay, default: true)
        preferBilingual = c.decodeLossy(Bool.self, forKey: .preferBilingual, default: true)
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

    init(
        nickname: String,
        avatarURL: String? = nil,
        memberType: String? = nil,
        isSVIP: Bool = false,
        totalCapacityBytes: Int64 = 0,
        usedCapacityBytes: Int64 = 0,
        lastVerifiedAt: Date = Date()
    ) {
        self.nickname = nickname
        self.avatarURL = avatarURL
        self.memberType = memberType
        self.isSVIP = isSVIP
        self.totalCapacityBytes = totalCapacityBytes
        self.usedCapacityBytes = usedCapacityBytes
        self.lastVerifiedAt = lastVerifiedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nickname = c.decodeLossy(String.self, forKey: .nickname, default: "网盘用户")
        avatarURL = try? c.decodeIfPresent(String.self, forKey: .avatarURL)
        memberType = try? c.decodeIfPresent(String.self, forKey: .memberType)
        isSVIP = c.decodeLossy(Bool.self, forKey: .isSVIP, default: false)
        totalCapacityBytes = c.decodeLossy(Int64.self, forKey: .totalCapacityBytes, default: 0)
        usedCapacityBytes = c.decodeLossy(Int64.self, forKey: .usedCapacityBytes, default: 0)
        lastVerifiedAt = c.decodeLossyDate(forKey: .lastVerifiedAt, default: .distantPast)
    }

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
        appearance = c.decodeLossy(AppearanceMode.self, forKey: .appearance, default: .system)
        accentTheme = c.decodeLossy(AccentTheme.self, forKey: .accentTheme, default: .warmOrange)
        glassBarOpacity = c.decodeLossy(Double.self, forKey: .glassBarOpacity, default: 0.72)
        selectedDriveProvider = c.decodeLossy(CloudDriveProvider.self, forKey: .selectedDriveProvider, default: .quark)
        preferHighestQuality = c.decodeLossy(Bool.self, forKey: .preferHighestQuality, default: true)
        autoCleanTempFolder = c.decodeLossy(Bool.self, forKey: .autoCleanTempFolder, default: true)
        tempFolderName = c.decodeLossy(String.self, forKey: .tempFolderName, default: "关灯_临时播放")
        onlyFilterQuarkByDefault = c.decodeLossy(Bool.self, forKey: .onlyFilterQuarkByDefault, default: true)
        showDemoShowcaseOnHome = c.decodeLossy(Bool.self, forKey: .showDemoShowcaseOnHome, default: true)
        externalPlayerAppPath = try? c.decodeIfPresent(String.self, forKey: .externalPlayerAppPath)
        externalPlayerDisplayName = try? c.decodeIfPresent(String.self, forKey: .externalPlayerDisplayName)
        metadataMode = c.decodeLossy(MetadataMode.self, forKey: .metadataMode, default: .autoNoKey)
        metadataProxyURL = c.decodeLossy(String.self, forKey: .metadataProxyURL, default: "")
        metadataEndpoints = c.decodeLossyArray(CustomEndpointConfig.self, forKey: .metadataEndpoints)
        danmaku = c.decodeLossy(DanmakuConfig.self, forKey: .danmaku, default: DanmakuConfig())
        subtitle = c.decodeLossy(SubtitleConfig.self, forKey: .subtitle, default: SubtitleConfig())
        searchSources = c.decodeLossyArray(SearchSourceConfig.self, forKey: .searchSources)
        recentSearches = c.decodeLossyArray(String.self, forKey: .recentSearches)
        lastSeenVersion = try? c.decodeIfPresent(String.self, forKey: .lastSeenVersion)
        doubanUserID = c.decodeLossy(String.self, forKey: .doubanUserID, default: "")
        iCloudSync = c.decodeLossy(ICloudSyncConfig.self, forKey: .iCloudSync, default: ICloudSyncConfig())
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
        return "1.5.0" // fallback only; see comment above
    }()

    static let releaseNotes: [String] = [
        "播放时自动匹配弹幕与字幕（可在设置中开关），优先中英双语字幕；手动选择不再串集。",
        "追剧页新增类型筛选：全部 / 电影 / 剧集 / 纪录片 / 动画 / 综艺。",
        "豆瓣标记可写回：改状态 / 取消同步回豆瓣，保留已有评分、短评与标签。",
        "修复 iCloud 同步误报与豆瓣「看过」被回退；登出后账号状态不再被同步复活。",
        "继续观看海报自动补齐，退出播放不再覆盖刚刮好的海报。",
        "全面打磨界面与播放体验：骨架屏、海报预加载、主题色、快捷键与本地文件打开。"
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
    /// User's own Douban tags on this mark, kept so a status change can
    /// carry them back instead of risking the server clearing them.
    var tags: [String] = []
    var markedDateText: String?

    init(status: DoubanStatus, item: MediaItem, userRating: Double? = nil, comment: String? = nil, tags: [String] = [], markedDateText: String? = nil) {
        self.status = status
        self.item = item
        self.userRating = userRating
        self.comment = comment
        self.tags = tags
        self.markedDateText = markedDateText
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = c.decodeLossy(DoubanStatus.self, forKey: .status, default: .wish)
        item = try c.decode(MediaItem.self, forKey: .item)
        userRating = try? c.decodeIfPresent(Double.self, forKey: .userRating)
        comment = try? c.decodeIfPresent(String.self, forKey: .comment)
        tags = (try? c.decodeIfPresent([String].self, forKey: .tags)) ?? []
        markedDateText = try? c.decodeIfPresent(String.self, forKey: .markedDateText)
    }
}

struct DoubanAccountProfile: Hashable, Codable, Sendable {
    var userID: String
    var nickname: String
    var avatarURL: String? = nil
    var lastSyncedAt: Date?
    var wishCount: Int = 0
    var watchingCount: Int = 0
    var watchedCount: Int = 0

    init(
        userID: String,
        nickname: String,
        avatarURL: String? = nil,
        lastSyncedAt: Date? = nil,
        wishCount: Int = 0,
        watchingCount: Int = 0,
        watchedCount: Int = 0
    ) {
        self.userID = userID
        self.nickname = nickname
        self.avatarURL = avatarURL
        self.lastSyncedAt = lastSyncedAt
        self.wishCount = wishCount
        self.watchingCount = watchingCount
        self.watchedCount = watchedCount
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        userID = c.decodeLossy(String.self, forKey: .userID, default: "")
        nickname = c.decodeLossy(String.self, forKey: .nickname, default: "豆瓣用户")
        avatarURL = try? c.decodeIfPresent(String.self, forKey: .avatarURL)
        lastSyncedAt = c.decodeLossyDateIfPresent(forKey: .lastSyncedAt)
        wishCount = c.decodeLossy(Int.self, forKey: .wishCount, default: 0)
        watchingCount = c.decodeLossy(Int.self, forKey: .watchingCount, default: 0)
        watchedCount = c.decodeLossy(Int.self, forKey: .watchedCount, default: 0)
    }
}

struct PersistedState: Codable, Sendable {
    var settings: AppSettings = AppSettings()
    var favorites: [MediaItem] = []
    var watchHistory: [WatchRecord] = []
    var doubanEntries: [DoubanEntry] = []
    var doubanProfile: DoubanAccountProfile?
    var quarkProfile: QuarkAccountProfile?
    var tempFileIDs: [String] = []
    /// Logout tombstones: secret key -> revocation time (epoch seconds).
    /// Merging is otherwise additive-only, so without these a logged-out
    /// cookie would be resurrected from the iCloud envelope on the next
    /// sync. Cleared when the user logs in again on any device that
    /// syncs the newer state.
    var revokedSecretKeys: [String: Double] = [:]

    enum CodingKeys: String, CodingKey {
        case settings, favorites, watchHistory, doubanEntries, doubanWishList, doubanProfile, quarkProfile, tempFileIDs, revokedSecretKeys
    }

    init(
        settings: AppSettings = AppSettings(),
        favorites: [MediaItem] = [],
        watchHistory: [WatchRecord] = [],
        doubanEntries: [DoubanEntry] = [],
        doubanProfile: DoubanAccountProfile? = nil,
        quarkProfile: QuarkAccountProfile? = nil,
        tempFileIDs: [String] = [],
        revokedSecretKeys: [String: Double] = [:]
    ) {
        self.settings = settings
        self.favorites = favorites
        self.watchHistory = watchHistory
        self.doubanEntries = doubanEntries
        self.doubanProfile = doubanProfile
        self.quarkProfile = quarkProfile
        self.tempFileIDs = tempFileIDs
        self.revokedSecretKeys = revokedSecretKeys
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        settings = c.decodeLossy(AppSettings.self, forKey: .settings, default: AppSettings())
        favorites = c.decodeLossyArray(MediaItem.self, forKey: .favorites)
        watchHistory = c.decodeLossyArray(WatchRecord.self, forKey: .watchHistory)
        if c.contains(.doubanEntries) {
            doubanEntries = c.decodeLossyArray(DoubanEntry.self, forKey: .doubanEntries)
        } else if c.contains(.doubanWishList) {
            let legacyWish = c.decodeLossyArray(MediaItem.self, forKey: .doubanWishList)
            doubanEntries = legacyWish.map { DoubanEntry(status: .wish, item: $0) }
        } else {
            doubanEntries = []
        }
        doubanProfile = try? c.decodeIfPresent(DoubanAccountProfile.self, forKey: .doubanProfile)
        quarkProfile = try? c.decodeIfPresent(QuarkAccountProfile.self, forKey: .quarkProfile)
        tempFileIDs = c.decodeLossyArray(String.self, forKey: .tempFileIDs)
        revokedSecretKeys = c.decodeLossy([String: Double].self, forKey: .revokedSecretKeys, default: [:])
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
        try c.encode(revokedSecretKeys, forKey: .revokedSecretKeys)
    }
}
