import SwiftUI

struct OnboardingSheet: View {
    @Environment(AppStore.self) private var store
    @State private var appearanceController = AppearanceController.shared

    private var scheme: ColorScheme {
        appearanceController.resolvedColorScheme(for: store.settings.appearance)
    }

    let isUpdateMode: Bool
    let onFinish: () -> Void

    @State private var step: Int = 0
    /// +1 when moving forward, -1 when going back; drives the slide
    /// direction of the step transition.
    @State private var stepDirection: Int = 1
    private let totalSteps = 5

    private func goToStep(_ newStep: Int) {
        stepDirection = newStep >= step ? 1 : -1
        withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) {
            step = newStep
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header badge + skip button (pinned)
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: isUpdateMode ? "sparkles" : "lightswitch.off")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(LightsOutTheme.accentText(for: scheme))
                    Text(isUpdateMode ? "版本更新 v\(AppVersionInfo.currentVersion)" : "欢迎使用关灯 v\(AppVersionInfo.currentVersion)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(LightsOutTheme.subtleCard(for: scheme), in: .capsule)

                Spacer()

                Button("跳过引导") {
                    onFinish()
                }
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(LightsOutTheme.tertiaryText(for: scheme))
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 26)
            .padding(.top, 20)
            .padding(.bottom, 10)
            .fixedSize(horizontal: false, vertical: true)

            // Main step stage (scrollable fallback so footer can never clip or overlap)
            ScrollView(.vertical, showsIndicators: false) {
                VStack {
                    switch step {
                    case 0:
                        welcomeStep
                    case 1:
                        netdiskAndDoubanStep
                    case 2:
                        searchSourceStep
                    case 3:
                        posterDanmakuSubtitleStep
                    default:
                        readyAndChangelogStep
                    }
                }
                .id(step)
                .transition(.asymmetric(
                    insertion: .opacity.combined(with: .offset(x: 28 * CGFloat(stepDirection))),
                    removal: .opacity.combined(with: .offset(x: -28 * CGFloat(stepDirection)))
                ))
                .frame(maxWidth: .infinity, minHeight: 380, alignment: step == 0 ? .center : .topLeading)
                .padding(.horizontal, 28)
                .padding(.vertical, 10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            Divider().opacity(0.45)

            // Bottom progress dots + navigation (pinned with generous bottom breathing room)
            HStack(spacing: 12) {
                HStack(spacing: 7) {
                    ForEach(0..<totalSteps, id: \.self) { idx in
                        Button {
                            goToStep(idx)
                        } label: {
                            Capsule()
                                .fill(idx == step ? LightsOutTheme.accent : LightsOutTheme.tertiaryText(for: scheme).opacity(0.35))
                                .frame(width: idx == step ? 22 : 7, height: 7)
                                .animation(.spring(response: 0.34, dampingFraction: 0.88), value: step)
                        }
                        .buttonStyle(.plain)
                        .help("第 \(idx + 1) 步")
                        .accessibilityLabel("引导第 \(idx + 1) 步，共 \(totalSteps) 步")
                    }
                }

                Spacer()

                if step > 0 {
                    Button {
                        goToStep(step - 1)
                    } label: {
                        Text("上一步")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                            .padding(.horizontal, 18)
                            .frame(height: 34)
                            .background(LightsOutTheme.subtleCard(for: scheme), in: .capsule)
                            .overlay(Capsule().strokeBorder(LightsOutTheme.cardBorder(for: scheme), lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    if step + 1 < totalSteps {
                        goToStep(step + 1)
                    } else {
                        onFinish()
                    }
                } label: {
                    Text(step + 1 < totalSteps ? "下一步" : "开始使用")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 22)
                        .frame(height: 34)
                        .background(LightsOutTheme.accentGradient(), in: .capsule)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 16)
            .background(LightsOutTheme.canvas(for: scheme))
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 680, height: 568)
        .background(LightsOutTheme.canvas(for: scheme))
        .environment(\.colorScheme, scheme)
        .preferredColorScheme(store.settings.appearance.colorScheme)
    }

    // MARK: - Step 0: Welcome & Theme

    private var welcomeStep: some View {
        @Bindable var bindableStore = store
        return VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(LightsOutTheme.accent.opacity(0.16))
                    .frame(width: 78, height: 78)
                Image(systemName: "play.tv.fill")
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(LightsOutTheme.accentGradient())
            }

            VStack(spacing: 6) {
                Text(isUpdateMode ? "关灯已更新到 v\(AppVersionInfo.currentVersion)" : "关上灯，打开你的私人放映厅")
                    .font(.system(size: 25, weight: .bold))
                    .tracking(-0.5)
                    .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                Text("100% 免费无广告 · 所有凭证仅存本机私密配置 · 花 1 分钟看看各项入口在哪儿")
                    .font(.system(size: 13))
                    .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
            }

            // Quick theme switcher right in onboarding!
            VStack(spacing: 10) {
                Text("先挑一个你顺眼的外观")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                Picker("", selection: $bindableStore.settings.appearance) {
                    ForEach(AppearanceMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 280)
            }
            .padding(16)
            .background(LightsOutTheme.elevatedCard(for: scheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(LightsOutTheme.cardBorder(for: scheme), lineWidth: 0.7))

            if isUpdateMode {
                VStack(alignment: .leading, spacing: 6) {
                    Text("本次更新亮点")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(LightsOutTheme.accentText(for: scheme))
                    ForEach(AppVersionInfo.releaseNotes, id: \.self) { note in
                        HStack(alignment: .top, spacing: 8) {
                            Circle().fill(LightsOutTheme.accent).frame(width: 5, height: 5).padding(.top, 6)
                            Text(note)
                                .font(.system(size: 12))
                                .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(LightsOutTheme.subtleCard(for: scheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
    }

    // MARK: - Step 1: Quark Drive & Douban

    private var netdiskAndDoubanStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            stepHeader(
                title: "登录你的网盘 & 同步豆瓣想看",
                subtitle: "所有账号均通过官方网页在本地窗口登录，Cookie 仅存入本机私密配置（仅当前用户可读）。"
            )

            guideCard(
                icon: "cloud.fill",
                tint: CloudDriveProvider.quark.accentColor,
                title: "夸克网盘（支持 88VIP 原画）",
                path: "入口：底部「我的」→ 网盘账号 → 登录",
                detail: "登录后即可在「我的网盘」浏览、搜索并直接播放；解析分享链接时会自动转存到临时目录，关闭后自动清理不占空间。"
            ) {
                Button(store.hasQuarkCookie ? "已登录" : "立即登录") {
                    onFinish()
                    // Let the onboarding sheet finish dismissing before presenting the login sheet.
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(320))
                        store.isQuarkLoginPresented = true
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(CloudDriveProvider.quark.accentColor)
                .controlSize(.small)
                .disabled(store.hasQuarkCookie)
            }

            guideCard(
                icon: "film.stack.fill",
                tint: Color(red: 0.20, green: 0.72, blue: 0.44),
                title: "豆瓣影视同步（想看 / 在看 / 看过）",
                path: "入口：底部「追剧」→ 豆瓣，或「我的」→ 豆瓣",
                detail: "公开记录只需填豆瓣 ID / 主页链接，免登录直接拉取；私密记录点「登录」即可本机只读同步全部「想看 / 在看 / 看过」，点击海报一键搜网盘资源。"
            ) {
                Button(store.hasDoubanCookie ? "已登录" : "去配置") {
                    onFinish()
                    withAnimation(.easeInOut(duration: 0.24)) {
                        store.selectedTab = .settings
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    // MARK: - Step 2: Search Sources & Share Link

    private var searchSourceStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            stepHeader(
                title: "在哪里添加搜索源？",
                subtitle: "「关灯」本身不内置任何影视站点，你可以随时按需要自由添加或关闭接口。"
            )

            guideCard(
                icon: "magnifyingglass.circle.fill",
                tint: LightsOutTheme.accent,
                title: "配置聚合搜索源",
                path: "入口：底部「我的」→ 搜索 → 导入",
                detail: "兼容第三方网盘聚合接口（自动筛选夸克链接）与通用 CMS JSON 接口；添加后可测速检查延迟和可用性。"
            ) {
                Button("去添加源") {
                    onFinish()
                    withAnimation(.easeInOut(duration: 0.24)) {
                        store.selectedTab = .settings
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(LightsOutTheme.accent)
                .controlSize(.small)
            }

            guideCard(
                icon: "link.badge.plus",
                tint: Color(red: 0.38, green: 0.54, blue: 1.0),
                title: "免配置兜底：直接粘贴分享链接",
                path: "入口：底部中间高亮「🔍」圆钮（或快捷键 ⌘K）",
                detail: "就算暂未添加任何搜索源，也可以把夸克分享链接（连带提取码）直接粘进聚光灯搜索框，会自动识别并列出选集播放。"
            ) {
                Button("试一下") {
                    onFinish()
                    withAnimation(.easeInOut(duration: 0.26)) {
                        store.isSearchPresented = true
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    // MARK: - Step 3: Poster Scraping, Danmaku, Subtitles

    private var posterDanmakuSubtitleStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            stepHeader(
                title: "海报 · 弹幕 · 字幕都在这里配",
                subtitle: "每项都支持免配置先用；需要更多在线源时，点「我的」对应分组右上角「+」即可添加。"
            )

            guideCard(
                icon: "photo.artframe",
                tint: Color(red: 0.88, green: 0.45, blue: 0.90),
                title: "海报（免配置 / TMDB）",
                path: "「我的」→ 海报",
                detail: "默认免配置自动补全海报；添加 TMDB 或自定义兼容接口并填入免费 Key 后可获取 4K 横版背景大图与每周热门榜单。",
                externalURL: URL(string: "https://www.themoviedb.org/settings/api"),
                externalLabel: "申请 Key"
            )

            guideCard(
                icon: "captions.bubble.fill",
                tint: Color(red: 0.24, green: 0.72, blue: 0.95),
                title: "弹幕（本地拖入 / 自定义接口）",
                path: "「我的」→ 弹幕",
                detail: "播放页直接拖入本地 .xml / .json 弹幕即可使用；也可以按需添加兼容的在线弹幕服务地址。"
            )

            guideCard(
                icon: "text.bubble.fill",
                tint: LightsOutTheme.accent,
                title: "字幕（本地拖入 / 在线字幕）",
                path: "「我的」→ 字幕",
                detail: "默认直接拖入本地 .srt / .ass / .vtt 字幕；添加 OpenSubtitles 或射手网接口后可联网搜字幕。",
                externalURL: URL(string: "https://www.opensubtitles.com/en/consumers"),
                externalLabel: "申请 Key"
            )
        }
    }

    // MARK: - Step 4: Shortcuts & Release Notes

    private var readyAndChangelogStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            stepHeader(
                title: "常用快捷键 & 版本记录",
                subtitle: "以后每次版本更新都会自动弹出这份说明，也可以随时在「我的」→「关于」重新打开。"
            )

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 8) {
                shortcutChip(keys: "⌘K", desc: "弹出聚焦搜索 / 粘贴链接")
                shortcutChip(keys: "⌘1–4", desc: "切换首页 / 网盘 / 追剧 / 我的")
                shortcutChip(keys: "Space", desc: "播放 / 暂停")
                shortcutChip(keys: "← / →", desc: "快退 / 快进 10 秒")
                shortcutChip(keys: "[ / ]", desc: "调整倍速（0.75×–3×）")
                shortcutChip(keys: "D / F", desc: "开关弹幕 / 切换全屏")
            }

            VStack(alignment: .leading, spacing: 7) {
                Text("v\(AppVersionInfo.currentVersion) 更新内容")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(LightsOutTheme.accentText(for: scheme))
                ForEach(AppVersionInfo.releaseNotes, id: \.self) { note in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(LightsOutTheme.accentText(for: scheme))
                            .padding(.top, 2)
                        Text(note)
                            .font(.system(size: 12))
                            .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LightsOutTheme.elevatedCard(for: scheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(LightsOutTheme.cardBorder(for: scheme), lineWidth: 0.7))

            Text("提示：如果遇到编码特殊的视频，播放页右上角点「用第三方打开」即可交给本机其他播放器处理。")
                .font(.system(size: 11.5))
                .foregroundStyle(LightsOutTheme.tertiaryText(for: scheme))
        }
    }

    // MARK: - Helpers

    private func stepHeader(title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 21, weight: .bold))
                .tracking(-0.4)
                .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
            Text(subtitle)
                .font(.system(size: 12.5))
                .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
        }
        .padding(.top, 2)
    }

    private func guideCard<Action: View>(
        icon: String,
        tint: Color,
        title: String,
        path: String,
        detail: String,
        @ViewBuilder action: () -> Action
    ) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 40, height: 40)
                .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 11, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                    Spacer()
                    action()
                }
                Text(path)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(tint)
                Text(detail)
                    .font(.system(size: 12))
                    .lineSpacing(2)
                    .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(LightsOutTheme.elevatedCard(for: scheme), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(LightsOutTheme.cardBorder(for: scheme), lineWidth: 0.7))
    }

    private func guideCard(
        icon: String,
        tint: Color,
        title: String,
        path: String,
        detail: String,
        externalURL: URL? = nil,
        externalLabel: String = ""
    ) -> some View {
        guideCard(icon: icon, tint: tint, title: title, path: path, detail: detail) {
            if let externalURL {
                Link(destination: externalURL) {
                    Label(externalLabel, systemImage: "arrow.up.right")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(LightsOutTheme.accentText(for: scheme))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(LightsOutTheme.accent.opacity(0.12), in: .capsule)
                }
            }
        }
    }

    private func shortcutChip(keys: String, desc: String) -> some View {
        HStack(spacing: 9) {
            Text(keys)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(LightsOutTheme.primaryText(for: scheme))
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
                .background(LightsOutTheme.elevatedCard(for: scheme), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(LightsOutTheme.cardBorder(for: scheme), lineWidth: 0.7))
            Text(desc)
                .font(.system(size: 12))
                .foregroundStyle(LightsOutTheme.secondaryText(for: scheme))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(LightsOutTheme.subtleCard(for: scheme), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }
}
