import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var scheme

    @State private var editingSource: SearchSourceConfig?
    @State private var isAddingSource: Bool = false
    @State private var testingSourceIDs: Set<UUID> = []
    @State private var isVerifyingAccount: Bool = false

    @State private var addingEndpointCategory: EndpointCategory?
    @State private var editingEndpointItem: (category: EndpointCategory, config: CustomEndpointConfig)?
    @State private var quickImportText: String = ""
    @State private var showSourceGuide: Bool = false
    @State private var showICloudRestoreConfirm: Bool = false
    @State private var pendingBackupSummary: ICloudBackupSummary?

    private let aggregator = SearchAggregator()
    private let doubanGreen = Color(red: 0.20, green: 0.72, blue: 0.44)

    /// Section titles in display order, used by the anchor chips.
    private static let sectionNames = ["网盘账号", "豆瓣", "外观", "播放", "iCloud", "搜索", "海报", "弹幕", "字幕", "关于"]

    var body: some View {
        @Bindable var bindableStore = store

        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("我的")
                        .font(.system(size: 32, weight: .bold))
                        .tracking(-0.6)
                        .foregroundStyle(LightsOutTheme.primaryText(for: scheme))

                    // Anchor chips: jump straight to a section instead of
                    // scrolling the whole page.
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Self.sectionNames, id: \.self) { name in
                                Button(name) {
                                    withAnimation(.easeInOut(duration: 0.3)) {
                                        proxy.scrollTo("settings-\(name)", anchor: .top)
                                    }
                                }
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                                .padding(.horizontal, 13)
                                .padding(.vertical, 6)
                                .background(LightsOutTheme.subtleCard(for: scheme), in: .capsule)
                                .overlay(Capsule().strokeBorder(LightsOutTheme.cardBorder(for: scheme), lineWidth: 0.7))
                                .buttonStyle(.plain)
                                .help("跳到「\(name)」分区")
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .scrollClipDisabled()
                }
                .padding(.top, 46)

                // 1. Account Card
                sectionTitle("网盘账号")
                RoundedGroupedCard {
                    HStack(spacing: 14) {
                        accountAvatarView(
                            urlString: store.quarkProfile?.avatarURL,
                            size: 50,
                            tint: CloudDriveProvider.quark.accentColor,
                            fallbackSymbol: store.hasQuarkCookie ? "person.crop.circle.fill.badge.checkmark" : "cloud.fill",
                            symbolSize: 22
                        )

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(store.quarkProfile?.nickname ?? (store.hasQuarkCookie ? "已登录夸克网盘" : "未登录"))
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                                if let member = store.quarkProfile?.memberType {
                                    QualityBadge(text: member, prominent: store.quarkProfile?.isSVIP == true)
                                }
                            }
                            if let profile = store.quarkProfile {
                                Text("空间使用：\(profile.capacitySummary)")
                                    .font(.system(size: 12))
                                    .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(LightsOutTheme.subtleCard(for: scheme))
                                        Capsule()
                                            .fill(CloudDriveProvider.quark.accentColor)
                                            .frame(width: max(6, geo.size.width * profile.usageRatio))
                                    }
                                }
                                .frame(width: 220, height: 4)
                            } else {
                                Text("登录后支持直链原画播放、分享解析与浏览「我的网盘」")
                                    .font(.system(size: 12))
                                    .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                            }
                        }

                        Spacer(minLength: 12)

                        if store.hasQuarkCookie {
                            HStack(spacing: 8) {
                                refreshIconButton(
                                    isBusy: isVerifyingAccount,
                                    help: "刷新账号状态"
                                ) {
                                    Task { await verifyAccount() }
                                }
                                accountMenuButton(
                                    tint: CloudDriveProvider.quark.accentColor,
                                    reloginTitle: "重新登录",
                                    logoutTitle: "退出登录",
                                    help: "账号操作",
                                    onRelogin: { store.isQuarkLoginPresented = true },
                                    onLogout: { store.clearQuarkSession() }
                                )
                            }
                        } else {
                            Button("登录") {
                                store.isQuarkLoginPresented = true
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(LightsOutTheme.accent)
                            .controlSize(.small)
                        }
                    }
                    .padding(16)

                    Divider().opacity(0.4).padding(.horizontal, 16)
                    settingRow(title: "默认网盘") {
                        Menu {
                            ForEach(CloudDriveProvider.supportedDrives) { provider in
                                Button {
                                    bindableStore.settings.selectedDriveProvider = provider
                                } label: {
                                    HStack {
                                        Text(provider.fullName)
                                        if store.settings.selectedDriveProvider == provider {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Text(store.settings.selectedDriveProvider.fullName)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                            .background(LightsOutTheme.subtleCard(for: scheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(LightsOutTheme.cardBorder(for: scheme), lineWidth: 0.7)
                            )
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)
                        .fixedSize()
                    }
                }

                // 1b. Douban Account & All-Status Sync Card
                sectionTitle("豆瓣")
                RoundedGroupedCard {
                    HStack(spacing: 14) {
                        accountAvatarView(
                            urlString: store.doubanProfile?.avatarURL,
                            size: 46,
                            tint: doubanGreen,
                            fallbackSymbol: "film.stack.fill",
                            symbolSize: 20
                        )

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text(store.doubanProfile?.nickname ?? (store.hasDoubanCookie ? "已登录豆瓣" : "未连接豆瓣"))
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                                if !store.doubanEntries.isEmpty {
                                    QualityBadge(text: "共 \(store.doubanEntries.count) 部")
                                }
                            }
                            if let profile = store.doubanProfile, let synced = profile.lastSyncedAt {
                                Text("同步于 \(synced.formatted(.relative(presentation: .named)))")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                            } else {
                                Text("仅在本机只读拉取「想看 / 在看 / 看过」，结果可在「追剧」查看")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                            }
                        }

                        Spacer(minLength: 12)

                        HStack(spacing: 8) {
                            refreshIconButton(
                                isBusy: store.isSyncingDouban,
                                help: "立即同步豆瓣",
                                tint: doubanGreen
                            ) {
                                Task { await store.syncDoubanAll() }
                            }

                            if store.hasDoubanCookie {
                                accountMenuButton(
                                    tint: doubanGreen,
                                    reloginTitle: "重新登录",
                                    logoutTitle: "退出豆瓣",
                                    help: "豆瓣账号操作",
                                    onRelogin: { store.isDoubanLoginPresented = true },
                                    onLogout: { store.clearDoubanSession() }
                                )
                            } else {
                                Button("登录") {
                                    store.isDoubanLoginPresented = true
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(doubanGreen)
                                .controlSize(.small)
                            }
                        }
                    }
                    .padding(16)

                    Divider().opacity(0.4).padding(.horizontal, 16)

                    settingRow(title: "豆瓣 ID", subtitle: "填 ID 可免登录同步公开记录；私密记录请先点上方登录") {
                        HStack(spacing: 8) {
                            TextField("豆瓣 ID", text: $bindableStore.settings.doubanUserID)
                                .textFieldStyle(.roundedBorder)
                                .monospacedDigit()
                                .frame(width: 112)
                            iconLinkButton(
                                urlString: "https://www.douban.com/mine/",
                                tint: doubanGreen,
                                help: "打开豆瓣主页查看我的 ID"
                            )
                        }
                    }
                }

                // 2. Appearance
                sectionTitle("外观")
                RoundedGroupedCard {
                    settingRow(title: "主题模式", subtitle: "深色为沉浸暗夜海报墙，浅色为清透亮白玻璃风格") {
                        Picker("", selection: $bindableStore.settings.appearance) {
                            ForEach(AppearanceMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }
                    Divider().opacity(0.4).padding(.horizontal, 16)
                    settingRow(
                        title: "底栏玻璃不透明度",
                        subtitle: "向左更通透，向右更实底易读（拖动时可直接看底部效果）"
                    ) {
                        HStack(spacing: 10) {
                            Slider(value: $bindableStore.settings.glassBarOpacity, in: 0...1)
                                .frame(width: 170)
                                .tint(LightsOutTheme.accent)
                            Text("\(Int((store.settings.glassBarOpacity * 100).rounded()))%")
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                                .frame(width: 40, alignment: .trailing)
                        }
                    }
                    Divider().opacity(0.4).padding(.horizontal, 16)
                    settingRow(title: "首页显示示例海报", subtitle: "未配置 TMDB 榜单时预览深色大图海报墙效果") {
                        Toggle("", isOn: $bindableStore.settings.showDemoShowcaseOnHome)
                            .labelsHidden()
                            .tint(LightsOutTheme.accent)
                    }
                }

                // 3. Playback & External Player (ZERO vendor names!)
                sectionTitle("播放")
                RoundedGroupedCard {
                    settingRow(title: "优先最高画质 / 原画", subtitle: "播放网盘视频时默认尝试原画直链与最高码率档位") {
                        Toggle("", isOn: $bindableStore.settings.preferHighestQuality)
                            .labelsHidden()
                            .tint(LightsOutTheme.accent)
                    }
                    Divider().opacity(0.4).padding(.horizontal, 16)
                    settingRow(
                        title: "「用第三方打开」默认应用",
                        subtitle: store.settings.externalPlayerDisplayName.map { "当前：\($0)" } ?? "未指定时会自动弹窗让你选择本机已安装的播放器"
                    ) {
                        HStack(spacing: 8) {
                            if store.settings.externalPlayerAppPath != nil {
                                Button("清除") {
                                    store.settings.externalPlayerAppPath = nil
                                    store.settings.externalPlayerDisplayName = nil
                                }
                                .buttonStyle(.bordered)
                            }
                            Button("选择应用") {
                                if let picked = ExternalPlayerLauncher.chooseExternalApp() {
                                    store.settings.externalPlayerAppPath = picked.path
                                    store.settings.externalPlayerDisplayName = picked.name
                                    store.showToast("已设置默认第三方应用：\(picked.name)")
                                }
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    Divider().opacity(0.4).padding(.horizontal, 16)
                    settingRow(title: "关闭播放后自动清理临时文件", subtitle: "避免临时转存的剧集占用你的网盘空间") {
                        Toggle("", isOn: $bindableStore.settings.autoCleanTempFolder)
                            .labelsHidden()
                            .tint(LightsOutTheme.accent)
                    }
                }

                // 3b. iCloud Drive Sync
                sectionTitle("iCloud")
                RoundedGroupedCard {
                    settingRow(
                        title: "开启自动同步",
                        subtitle: store.settings.iCloudSync.lastSyncedAt.map {
                            "上次同步：\($0.formatted(.relative(presentation: .named))) · 同步目录：\(iCloudFolderLabel)"
                        } ?? "把追剧、收藏、播放进度、搜索源和豆瓣记录同步到你的 iCloud 云盘（\(iCloudFolderLabel)）"
                    ) {
                        Toggle("", isOn: $bindableStore.settings.iCloudSync.isEnabled)
                            .labelsHidden()
                            .tint(LightsOutTheme.accent)
                            .onChange(of: store.settings.iCloudSync.isEnabled) { _, newValue in
                                if newValue {
                                    Task { await store.syncWithICloud(silent: false) }
                                }
                            }
                    }
                    Divider().opacity(0.4).padding(.horizontal, 16)
                    settingRow(
                        title: "同步目录",
                        subtitle: ICloudSyncService.isDefaultICloudAvailable
                            ? "默认使用系统 iCloud 云盘「关灯」文件夹，无需开发者账号即可多台 Mac 自动同步"
                            : "未检测到系统 iCloud 云盘，请手动指定同步文件夹"
                    ) {
                        HStack(spacing: 8) {
                            if store.settings.iCloudSync.customFolderPath != nil {
                                Button("恢复默认") {
                                    store.settings.iCloudSync.customFolderPath = nil
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            Button("更改目录") {
                                chooseSyncFolder()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    Divider().opacity(0.4).padding(.horizontal, 16)
                    settingRow(
                        title: "同步登录凭证与密钥",
                        subtitle: "默认关闭更安全；开启后会随同步文件一起放到你的私人 iCloud 云盘"
                    ) {
                        Toggle("", isOn: $bindableStore.settings.iCloudSync.includeSecrets)
                            .labelsHidden()
                            .tint(LightsOutTheme.accent)
                            .onChange(of: store.settings.iCloudSync.includeSecrets) { _, newValue in
                                guard newValue else { return }
                                if store.settings.iCloudSync.isEnabled {
                                    Task { await store.syncWithICloud(silent: false) }
                                } else {
                                    store.showToast("已开启，点击「同步到 iCloud」即可备份密钥与凭证")
                                }
                            }
                    }
                    Divider().opacity(0.4).padding(.horizontal, 16)
                    settingRow(
                        title: "备份与恢复",
                        subtitle: "把当前设备的数据写入 iCloud，或将云端备份恢复到这台 Mac"
                    ) {
                        HStack(spacing: 8) {
                            Button {
                                Task { await store.pushToICloud() }
                            } label: {
                                Label(store.isSyncingICloud ? "处理中…" : "同步到 iCloud", systemImage: "icloud.and.arrow.up")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(LightsOutTheme.accent)
                            .controlSize(.small)
                            .disabled(store.isSyncingICloud)

                            Button {
                                Task { await prepareICloudRestore() }
                            } label: {
                                Label("从 iCloud 恢复", systemImage: "icloud.and.arrow.down")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(store.isSyncingICloud)
                        }
                    }
                }

                // 4. Search Sources (ultra-simple one-bar importer)
                HStack(spacing: 10) {
                    sectionTitle("搜索")
                    Spacer()

                    Button {
                        bindableStore.settings.onlyFilterQuarkByDefault.toggle()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: store.settings.onlyFilterQuarkByDefault ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 12))
                                .foregroundStyle(store.settings.onlyFilterQuarkByDefault ? LightsOutTheme.accent : LightsOutTheme.secondaryText(for: scheme))
                            Text("仅夸克")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(LightsOutTheme.subtleCard(for: scheme), in: .capsule)
                        .overlay(Capsule().strokeBorder(LightsOutTheme.cardBorder(for: scheme), lineWidth: 0.7))
                    }
                    .buttonStyle(.plain)
                    .help("搜索时自动过滤掉非夸克链接")

                    Button {
                        isAddingSource = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(LightsOutTheme.accentGradient(), in: .circle)
                    }
                    .buttonStyle(.plain)
                    .help("手动添加搜索源")
                }
                RoundedGroupedCard {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            TextField("粘贴源地址", text: $quickImportText)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit {
                                    quickImportSources()
                                }

                            Button {
                                quickImportSources()
                            } label: {
                                Label("导入", systemImage: "doc.on.clipboard")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 14)
                                    .frame(height: 28)
                                    .background(LightsOutTheme.accentGradient(), in: .capsule)
                            }
                            .buttonStyle(.plain)
                            .help("留空点击自动读取剪贴板并识别导入")
                        }

                        if store.settings.searchSources.isEmpty {
                            sourceWaysGuide
                                .padding(.top, 4)
                        } else {
                            DisclosureGroup("支持哪几种方式？", isExpanded: $showSourceGuide) {
                                sourceWaysGuide
                                    .padding(.top, 6)
                            }
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)

                    if !store.settings.searchSources.isEmpty {
                        ForEach(store.settings.searchSources) { source in
                            Divider().opacity(0.4).padding(.horizontal, 16)
                            HStack(spacing: 12) {
                                Toggle("", isOn: Binding(
                                    get: { source.isEnabled },
                                    set: { val in
                                        if let i = store.settings.searchSources.firstIndex(where: { $0.id == source.id }) {
                                            store.settings.searchSources[i].isEnabled = val
                                        }
                                    }
                                ))
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.mini)
                                .tint(LightsOutTheme.accent)

                                Text(source.name)
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                                    .lineLimit(1)

                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(sourceStatusColor(for: source))
                                        .frame(width: 6, height: 6)
                                    if let ms = source.lastLatencyMs {
                                        Text("\(ms)ms")
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                                    }
                                }
                                .help(source.lastStatus ?? "未测速")

                                Spacer(minLength: 12)

                                refreshIconButton(
                                    isBusy: testingSourceIDs.contains(source.id),
                                    help: "测速",
                                    size: 28
                                ) {
                                    Task { await testSource(source) }
                                }

                                Menu {
                                    Button {
                                        editingSource = source
                                    } label: {
                                        Label("编辑", systemImage: "pencil")
                                    }
                                    Button {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(source.baseURL, forType: .string)
                                        store.showToast("已复制源地址")
                                    } label: {
                                        Label("复制地址", systemImage: "doc.on.doc")
                                    }
                                    Divider()
                                    Button(role: .destructive) {
                                        store.settings.searchSources.removeAll { $0.id == source.id }
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                                        .frame(width: 28, height: 28)
                                        .background(LightsOutTheme.subtleCard(for: scheme), in: .circle)
                                        .overlay(Circle().strokeBorder(LightsOutTheme.cardBorder(for: scheme), lineWidth: 0.7))
                                }
                                .menuStyle(.button)
                                .buttonStyle(.plain)
                                .menuIndicator(.hidden)
                                .fixedSize()
                                .help("更多操作")
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .help("\(source.type.shortLabel) · \(source.baseURL)")
                        }
                    }
                }

                // 5. Metadata (editable endpoint list + zero-key fallback)
                HStack(spacing: 10) {
                    sectionTitle("海报")
                    Spacer()
                    addCircleButton(help: "添加海报接口") {
                        addingEndpointCategory = .metadata
                    }
                }
                RoundedGroupedCard {
                    endpointListBody(
                        endpoints: store.settings.metadataEndpoints,
                        category: .metadata,
                        emptyRows: [
                            ("免配置自动", "默认复用搜索源与公开信息补全海报，无需填 Key"),
                            ("TMDB 接口", "点右上角「+」填入免费 Key，获取超清横版大图与榜单")
                        ],
                        onToggle: { id, val in
                            if let i = store.settings.metadataEndpoints.firstIndex(where: { $0.id == id }) {
                                store.settings.metadataEndpoints[i].isEnabled = val
                                store.settings.metadataMode = store.settings.metadataEndpoints.contains(where: \.isEnabled) ? .tmdb : .autoNoKey
                            }
                        },
                        onEdit: { ep in editingEndpointItem = (.metadata, ep) },
                        onDelete: { id in
                            store.deleteEndpointSecrets(for: id)
                            store.settings.metadataEndpoints.removeAll { $0.id == id }
                            if store.settings.metadataEndpoints.isEmpty {
                                store.settings.metadataMode = .autoNoKey
                            }
                        }
                    )
                }

                // 6. Danmaku (clean editable endpoint list — no forced hardcoded platform)
                HStack(spacing: 10) {
                    sectionTitle("弹幕")
                    Spacer()
                    addCircleButton(help: "添加弹幕接口") {
                        addingEndpointCategory = .danmaku
                    }
                }
                RoundedGroupedCard {
                    settingRow(title: "默认开启弹幕", subtitle: "播放时自动显示弹幕，快捷键 D 随时开关") {
                        Toggle("", isOn: $bindableStore.settings.danmaku.isEnabledByDefault)
                            .labelsHidden()
                            .tint(LightsOutTheme.accent)
                    }
                    Divider().opacity(0.4).padding(.horizontal, 16)
                    endpointListBody(
                        endpoints: store.settings.danmaku.endpoints,
                        category: .danmaku,
                        emptyRows: [
                            ("本地弹幕", "直接把 .xml / .json 弹幕拖进播放画面即可显示"),
                            ("在线弹幕", "点右上角「+」添加兼容的弹幕服务接口")
                        ],
                        onToggle: { id, val in
                            if let i = store.settings.danmaku.endpoints.firstIndex(where: { $0.id == id }) {
                                store.settings.danmaku.endpoints[i].isEnabled = val
                            }
                        },
                        onEdit: { ep in editingEndpointItem = (.danmaku, ep) },
                        onDelete: { id in
                            store.deleteEndpointSecrets(for: id)
                            store.settings.danmaku.endpoints.removeAll { $0.id == id }
                        }
                    )
                }

                // 7. Subtitles (clean editable endpoint list)
                HStack(spacing: 10) {
                    sectionTitle("字幕")
                    Spacer()
                    addCircleButton(help: "添加字幕接口") {
                        addingEndpointCategory = .subtitle
                    }
                }
                RoundedGroupedCard {
                    settingRow(title: "默认开启字幕", subtitle: "播放时自动显示已加载的字幕") {
                        Toggle("", isOn: $bindableStore.settings.subtitle.isEnabledByDefault)
                            .labelsHidden()
                            .tint(LightsOutTheme.accent)
                    }
                    Divider().opacity(0.4).padding(.horizontal, 16)
                    endpointListBody(
                        endpoints: store.settings.subtitle.endpoints,
                        category: .subtitle,
                        emptyRows: [
                            ("本地字幕", "直接把 .srt / .ass / .vtt 字幕拖进播放画面即可加载"),
                            ("在线字幕", "点右上角「+」添加 OpenSubtitles 或射手网接口")
                        ],
                        onToggle: { id, val in
                            if let i = store.settings.subtitle.endpoints.firstIndex(where: { $0.id == id }) {
                                store.settings.subtitle.endpoints[i].isEnabled = val
                            }
                        },
                        onEdit: { ep in editingEndpointItem = (.subtitle, ep) },
                        onDelete: { id in
                            store.deleteEndpointSecrets(for: id)
                            store.settings.subtitle.endpoints.removeAll { $0.id == id }
                        }
                    )
                }

                // 8. Guide & About
                sectionTitle("关于")
                RoundedGroupedCard {
                    settingRow(
                        title: "关灯（LightsOut）v\(AppVersionInfo.currentVersion)",
                        subtitle: "可随时检查新版本或重新查看使用引导与更新说明"
                    ) {
                        HStack(spacing: 8) {
                            Button {
                                Task { await store.checkForUpdates(silent: false) }
                            } label: {
                                Label(store.isCheckingUpdate ? "检查中…" : "检查更新", systemImage: "arrow.down.circle")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(LightsOutTheme.accent)
                            .controlSize(.small)
                            .disabled(store.isCheckingUpdate)

                            Button("使用引导") {
                                store.openOnboardingGuide(isUpdate: false)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }

                    Divider().opacity(0.4).padding(.horizontal, 16)

                    HStack(spacing: 12) {
                        accountAvatarView(
                            urlString: AppVersionInfo.githubAuthorAvatarURL,
                            size: 40,
                            tint: LightsOutTheme.accent,
                            fallbackSymbol: "person.crop.circle.fill",
                            symbolSize: 20
                        )

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(AppVersionInfo.githubAuthor)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                                QualityBadge(text: "作者")
                            }
                            Text(AppVersionInfo.githubRepo)
                                .font(.system(size: 11.5))
                                .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                        }

                        Spacer(minLength: 12)

                        iconLinkButton(
                            urlString: AppVersionInfo.githubURL,
                            tint: LightsOutTheme.secondaryText(for: scheme),
                            help: "打开 GitHub 仓库",
                            size: 32
                        )
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
            .padding(.horizontal, 32)
            // Same bottom clearance as Home / Tracking / Netdisk (120).
            .padding(.bottom, 120)
            // Cap the column width and center it, so on wide windows a
            // row's label and its control don't end up a metre apart.
            .frame(maxWidth: 880)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        }
        .task(id: store.doubanProfile?.userID) {
            await backfillDoubanAvatarIfNeeded()
        }
        .sheet(isPresented: $isAddingSource) {
            SourceEditorSheet(source: nil) { newSource in
                store.settings.searchSources.append(newSource)
                store.showToast("已添加搜索源「\(newSource.name)」")
            }
        }
        .sheet(item: $editingSource) { existing in
            SourceEditorSheet(source: existing) { updated in
                if let idx = store.settings.searchSources.firstIndex(where: { $0.id == updated.id }) {
                    store.settings.searchSources[idx] = updated
                    store.showToast("已更新「\(updated.name)」")
                }
            }
        }
        .sheet(item: Binding(
            get: { addingEndpointCategory.map { EndpointSheetBox(category: $0, config: nil) } ?? editingEndpointItem.map { EndpointSheetBox(category: $0.category, config: $0.config) } },
            set: { newVal in
                if newVal == nil {
                    addingEndpointCategory = nil
                    editingEndpointItem = nil
                }
            }
        )) { box in
            let existingID = box.config?.id
            EndpointEditorSheet(
                category: box.category,
                existing: box.config,
                initialKey: existingID.map { store.endpointSecret(for: $0, field: "key") } ?? "",
                initialAppID: existingID.map { store.endpointSecret(for: $0, field: "appID") } ?? "",
                initialAppSecret: existingID.map { store.endpointSecret(for: $0, field: "appSecret") } ?? ""
            ) { updated, key, appID, appSecret in
                saveEndpoint(updated, category: box.category, key: key, appID: appID, appSecret: appSecret)
            }
        }
        .alert("确认从 iCloud 恢复？", isPresented: $showICloudRestoreConfirm, presenting: pendingBackupSummary) { summary in
            if summary.hasSecrets {
                Button("恢复全部（含密钥与凭证）") {
                    Task { await store.restoreFromICloud(includeSecrets: true) }
                }
                Button("仅恢复配置（不含密钥）") {
                    Task { await store.restoreFromICloud(includeSecrets: false) }
                }
            } else {
                Button("确认恢复", role: .destructive) {
                    Task { await store.restoreFromICloud(includeSecrets: false) }
                }
            }
            Button("取消", role: .cancel) {}
        } message: { summary in
            let timeText = summary.updatedAt.formatted(date: .abbreviated, time: .shortened)
            if summary.hasSecrets {
                Text("备份时间：\(timeText)\n包含 \(summary.searchSourceCount) 个搜索源、\(summary.endpointCount) 个接口配置、\(summary.doubanEntryCount) 条豆瓣记录、\(summary.secretCount) 项凭证与密钥。\n恢复将覆盖本机对应数据。")
            } else {
                Text("备份时间：\(timeText)\n包含 \(summary.searchSourceCount) 个搜索源、\(summary.endpointCount) 个接口配置、\(summary.doubanEntryCount) 条豆瓣记录。\n注意：此备份未包含 API 密钥与登录凭证（备份时未开启「同步登录凭证与密钥」），恢复后需重新填写密钥或登录。")
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 16, weight: .bold))
            .tracking(-0.2)
            .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
            .padding(.horizontal, 4)
            // Anchor target for the chips at the top of the page.
            .id("settings-\(title)")
    }

    private func settingRow<Control: View>(
        title: String,
        subtitle: String? = nil,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 12)
            control()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }

    private func accountAvatarView(
        urlString: String?,
        size: CGFloat,
        tint: Color,
        fallbackSymbol: String,
        symbolSize: CGFloat
    ) -> some View {
        let normalizedURL = urlString.flatMap { raw -> String? in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return trimmed
        }
        let fallbackHTTPS = normalizedURL.flatMap { raw -> String? in
            raw.hasPrefix("http://") ? "https://" + raw.dropFirst("http://".count) : nil
        }

        return ZStack {
            Circle()
                .fill(tint.opacity(0.16))
            Image(systemName: fallbackSymbol)
                .font(.system(size: symbolSize))
                .foregroundStyle(tint)
            if let primary = fallbackHTTPS ?? normalizedURL {
                CachedPosterImage(
                    urlString: primary,
                    fallbackURLString: fallbackHTTPS != nil ? normalizedURL : nil
                )
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(tint.opacity(0.24), lineWidth: 0.75))
    }

    private func backfillDoubanAvatarIfNeeded() async {
        guard let profile = store.doubanProfile,
              (profile.avatarURL?.isEmpty ?? true),
              !profile.userID.isEmpty else { return }
        let cookie = store.doubanCookie ?? ""
        if let summary = try? await DoubanService().fetchUserSummary(userID: profile.userID, cookie: cookie),
           let avatar = summary.avatarURL, !avatar.isEmpty {
            store.doubanProfile?.avatarURL = avatar
            if let name = summary.nickname, !name.isEmpty {
                store.doubanProfile?.nickname = name
            }
        }
    }

    private func refreshIconButton(
        isBusy: Bool,
        help: String,
        tint: Color? = nil,
        size: CGFloat = 32,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ZStack {
                if isBusy {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: size >= 32 ? 13 : 11.5, weight: .semibold))
                        .foregroundStyle(tint ?? LightsOutTheme.primaryText(for: scheme))
                }
            }
            .frame(width: size, height: size)
            .background(LightsOutTheme.subtleCard(for: scheme), in: .circle)
            .overlay(Circle().strokeBorder(LightsOutTheme.cardBorder(for: scheme), lineWidth: 0.7))
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .help(help)
        .accessibilityLabel(help)
    }

    private func accountMenuButton(
        tint: Color,
        reloginTitle: String,
        logoutTitle: String,
        help: String,
        size: CGFloat = 32,
        onRelogin: @escaping () -> Void,
        onLogout: @escaping () -> Void
    ) -> some View {
        Menu {
            Button(action: onRelogin) {
                Label(reloginTitle, systemImage: "person.crop.circle.badge.plus")
            }
            Divider()
            Button(role: .destructive, action: onLogout) {
                Label(logoutTitle, systemImage: "rectangle.portrait.and.arrow.right")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13.5, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: size, height: size)
                .background(tint.opacity(0.14), in: .circle)
                .overlay(Circle().strokeBorder(tint.opacity(0.28), lineWidth: 0.7))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(help)
        .accessibilityLabel(help)
    }

    private func iconLinkButton(
        urlString: String,
        tint: Color,
        help: String,
        size: CGFloat = 32
    ) -> some View {
        Group {
            if let url = URL(string: urlString) {
                Link(destination: url) {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(tint)
                        .frame(width: size, height: size)
                        .background(tint.opacity(0.14), in: .circle)
                        .overlay(Circle().strokeBorder(tint.opacity(0.26), lineWidth: 0.7))
                }
                .help(help)
                .accessibilityLabel(help)
            }
        }
    }

    private var sourceWaysGuide: some View {
        numberedGuideCard(rows: [
            ("本地 / 自建搜索服务", "兼容第三方网盘聚合接口（如本机 http://127.0.0.1:8888），最稳"),
            ("第三方聚合 / CMS 接口", "支持兼容 JSON 接口或源地址，可同时导入多个并测速"),
            ("夸克分享链接", "直接粘贴单部或整部剧的分享链接即可解析开看")
        ])
    }

    private func numberedGuideCard(rows: [(title: String, detail: String)]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(rows.enumerated()), id: \.offset) { idx, row in
                sourceWayRow(
                    number: "\(idx + 1)",
                    title: row.title,
                    detail: row.detail
                )
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LightsOutTheme.subtleCard(for: scheme), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func sourceWayRow(
        number: String,
        title: String,
        detail: String,
        linkTitle: String? = nil,
        linkURL: String? = nil
    ) -> some View {
        HStack(spacing: 8) {
            Text(number)
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .foregroundStyle(LightsOutTheme.accent)
                .frame(width: 18, height: 18)
                .background(LightsOutTheme.accent.opacity(0.14), in: .circle)

            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(LightsOutTheme.primaryText(for: scheme))

            Text(detail)
                .font(.system(size: 11.5))
                .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                .lineLimit(1)

            Spacer(minLength: 8)

            if let linkTitle, let linkURL, let url = URL(string: linkURL) {
                Link(destination: url) {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 9.5, weight: .bold))
                        Text(linkTitle)
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(LightsOutTheme.accent)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(LightsOutTheme.accent.opacity(0.12), in: .capsule)
                }
            }
        }
    }

    private func sourceStatusColor(for source: SearchSourceConfig) -> Color {
        guard let st = source.lastStatus else {
            return LightsOutTheme.tertiaryText(for: scheme)
        }
        return st.contains("正常") ? .green : .orange
    }

    private func addCircleButton(help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: 12.5, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(LightsOutTheme.accentGradient(), in: .circle)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    @ViewBuilder
    private func endpointListBody(
        endpoints: [CustomEndpointConfig],
        category: EndpointCategory,
        emptyRows: [(title: String, detail: String)],
        onToggle: @escaping (UUID, Bool) -> Void,
        onEdit: @escaping (CustomEndpointConfig) -> Void,
        onDelete: @escaping (UUID) -> Void
    ) -> some View {
        if endpoints.isEmpty {
            numberedGuideCard(rows: emptyRows)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
        } else {
            ForEach(Array(endpoints.enumerated()), id: \.element.id) { idx, ep in
                if idx > 0 {
                    Divider().opacity(0.4).padding(.horizontal, 16)
                }
                HStack(spacing: 12) {
                    Toggle("", isOn: Binding(
                        get: { ep.isEnabled },
                        set: { onToggle(ep.id, $0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .tint(LightsOutTheme.accent)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(ep.name)
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                                .lineLimit(1)
                            if store.hasMissingSecret(for: ep) {
                                Text("缺少密钥")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.orange)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Color.orange.opacity(0.14), in: .capsule)
                            }
                        }
                        Text(ep.baseURL)
                            .font(.system(size: 11))
                            .foregroundStyle(LightsOutTheme.tertiaryText(for: scheme))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 12)

                    Menu {
                        Button {
                            onEdit(ep)
                        } label: {
                            Label("编辑", systemImage: "pencil")
                        }
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(ep.baseURL, forType: .string)
                            store.showToast("已复制接口地址")
                        } label: {
                            Label("复制地址", systemImage: "doc.on.doc")
                        }
                        Divider()
                        Button(role: .destructive) {
                            onDelete(ep.id)
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                            .frame(width: 28, height: 28)
                            .background(LightsOutTheme.subtleCard(for: scheme), in: .circle)
                            .overlay(Circle().strokeBorder(LightsOutTheme.cardBorder(for: scheme), lineWidth: 0.7))
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("更多操作")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
    }

    private func saveEndpoint(_ updated: CustomEndpointConfig, category: EndpointCategory, key: String, appID: String, appSecret: String) {
        switch category {
        case .metadata:
            if let idx = store.settings.metadataEndpoints.firstIndex(where: { $0.id == updated.id }) {
                store.settings.metadataEndpoints[idx] = updated
            } else {
                store.settings.metadataEndpoints.append(updated)
            }
            store.saveEndpointSecret(key, for: updated.id, field: "key")
            store.settings.metadataMode = store.settings.metadataEndpoints.contains(where: \.isEnabled) ? .tmdb : .autoNoKey
        case .danmaku:
            if let idx = store.settings.danmaku.endpoints.firstIndex(where: { $0.id == updated.id }) {
                store.settings.danmaku.endpoints[idx] = updated
            } else {
                store.settings.danmaku.endpoints.append(updated)
            }
            store.saveEndpointSecret(appID, for: updated.id, field: "appID")
            store.saveEndpointSecret(appSecret, for: updated.id, field: "appSecret")
        case .subtitle:
            if let idx = store.settings.subtitle.endpoints.firstIndex(where: { $0.id == updated.id }) {
                store.settings.subtitle.endpoints[idx] = updated
            } else {
                store.settings.subtitle.endpoints.append(updated)
            }
            store.saveEndpointSecret(key, for: updated.id, field: "key")
        }
        store.showToast("已保存「\(updated.name)」")
    }

    private struct EndpointSheetBox: Identifiable {
        var id: String { "\(category.rawValue)-\(config?.id.uuidString ?? "new")" }
        let category: EndpointCategory
        let config: CustomEndpointConfig?
    }

    private func apiLinkButton(
        title: String,
        urlString: String,
        tint: Color = LightsOutTheme.accent,
        width: CGFloat? = nil
    ) -> some View {
        Group {
            if let url = URL(string: urlString) {
                Link(destination: url) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 10.5, weight: .bold))
                        Text(title)
                            .font(.system(size: 11.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(tint)
                    .frame(width: width, height: 26)
                    .padding(.horizontal, width == nil ? 10 : 0)
                    .background(tint.opacity(0.12), in: .capsule)
                }
            }
        }
    }

    private var iCloudFolderLabel: String {
        if let custom = store.settings.iCloudSync.customFolderPath, !custom.isEmpty {
            return URL(fileURLWithPath: custom).lastPathComponent
        }
        return "iCloud 云盘/\(ICloudSyncService.defaultFolderName)"
    }

    private func prepareICloudRestore() async {
        do {
            pendingBackupSummary = try await store.peekICloudBackup()
            showICloudRestoreConfirm = true
        } catch {
            store.showToast(error.localizedDescription, isError: true)
        }
    }

    private func chooseSyncFolder() {
        let panel = NSOpenPanel()
        panel.title = "选择 iCloud 同步目录"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if ICloudSyncService.isDefaultICloudAvailable {
            panel.directoryURL = ICloudSyncService.defaultICloudRoot
        }
        if panel.runModal() == .OK, let url = panel.url {
            store.settings.iCloudSync.customFolderPath = url.path
            store.showToast("已设置同步目录：\(url.lastPathComponent)")
        }
    }

    private func verifyAccount() async {
        guard let cookie = store.quarkCookie, !cookie.isEmpty else { return }
        isVerifyingAccount = true
        defer { isVerifyingAccount = false }
        do {
            let profile = try await QuarkClient.shared.verifyAccount(cookie: cookie)
            store.quarkProfile = profile
            store.showToast("账号状态已更新")
        } catch {
            store.showToast(error.localizedDescription, isError: true)
        }
    }

    private func quickImportSources() {
        let inputRaw = quickImportText.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = inputRaw.isEmpty
            ? (NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
            : inputRaw

        guard !candidate.isEmpty else {
            store.showToast("剪贴板是空的，先复制一个源链接再来点", isError: true)
            return
        }

        // If user accidentally pasted a Quark share link here, send them straight to search/parse!
        if TitleParser.extractQuarkShare(from: candidate) != nil {
            quickImportText = ""
            store.pendingSearchQuery = candidate
            withAnimation(.easeInOut(duration: 0.26)) {
                store.isSearchPresented = true
            }
            store.showToast("检测到夸克分享链接，已为你打开解析")
            return
        }

        let parsed = SearchSourceImporter.parse(candidate)
        guard !parsed.isEmpty else {
            store.showToast("没认出有效链接，请复制 http/https 源地址或 JSON 配置", isError: true)
            return
        }

        let existingKeys = Set(store.settings.searchSources.map {
            $0.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        })
        let fresh = parsed.filter {
            !existingKeys.contains($0.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased())
        }

        quickImportText = ""
        guard !fresh.isEmpty else {
            store.showToast("这个源已经添加过了，不用重复导入")
            return
        }

        store.settings.searchSources.append(contentsOf: fresh)
        store.showToast(fresh.count == 1 ? "已导入「\(fresh[0].name)」，正在测速…" : "已导入 \(fresh.count) 个搜索源，正在测速…")
        for src in fresh.prefix(3) {
            Task { await testSource(src) }
        }
    }

    private func testSource(_ source: SearchSourceConfig) async {
        testingSourceIDs.insert(source.id)
        let outcome = await aggregator.testSource(source)
        testingSourceIDs.remove(source.id)
        if let idx = store.settings.searchSources.firstIndex(where: { $0.id == source.id }) {
            store.settings.searchSources[idx].lastStatus = outcome.ok ? outcome.message : "失败"
            store.settings.searchSources[idx].lastLatencyMs = outcome.latencyMs
        }
        store.showToast(outcome.ok ? "\(source.name)：\(outcome.message) (\(outcome.latencyMs)ms)" : "\(source.name) 连接失败：\(outcome.message)", isError: !outcome.ok)
    }
}
