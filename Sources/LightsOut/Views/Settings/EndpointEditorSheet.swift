import AppKit
import SwiftUI

private struct EndpointPreset: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let name: String
    let baseURL: String
    let kind: String
    let applyURL: String
    let applyLabel: String
    let requiresAuth: Bool
}

struct EndpointEditorSheet: View {
    let category: EndpointCategory
    let existing: CustomEndpointConfig?
    let initialKey: String
    let initialAppID: String
    let initialAppSecret: String
    let onSave: (CustomEndpointConfig, String, String, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    @State private var name: String = ""
    @State private var baseURL: String = ""
    @State private var kind: String = ""
    @State private var apiKey: String = ""
    @State private var appID: String = ""
    @State private var appSecret: String = ""
    @State private var showAdvanced: Bool = false
    @State private var selectedPresetID: String?
    @State private var sheetWidth: CGFloat = Self.initialSheetWidth()

    private static func initialSheetWidth() -> CGFloat {
        let host = NSApp.keyWindow?.sheetParent ?? NSApp.mainWindow ?? NSApp.keyWindow
        return max(320, min(480, (host?.frame.width ?? 1024) - 64))
    }

    /// True for a remote http:// address (not localhost / LAN): API keys
    /// would travel in plaintext. Warning only — saving stays allowed.
    private var showInsecureHTTPWarning: Bool {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              url.scheme?.lowercased() == "http",
              let host = url.host?.lowercased() else {
            return false
        }
        if host == "localhost" || host == "::1" || host.hasSuffix(".local") {
            return false
        }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4 {
            if parts[0] == 127 || parts[0] == 10 { return false }
            if parts[0] == 192 && parts[1] == 168 { return false }
            if parts[0] == 172 && (16...31).contains(parts[1]) { return false }
            if parts[0] == 169 && parts[1] == 254 { return false }
        }
        return true
    }

    private var presets: [EndpointPreset] {
        switch category {
        case .metadata:
            return [
                EndpointPreset(
                    id: "tmdb",
                    title: "TMDB 官方",
                    subtitle: "超清横版大图与每周热门榜单",
                    name: "TMDB 接口",
                    baseURL: "https://api.themoviedb.org/3",
                    kind: "tmdb",
                    applyURL: "https://www.themoviedb.org/settings/api",
                    applyLabel: "去申请",
                    requiresAuth: true
                )
            ]
        case .danmaku:
            return [
                EndpointPreset(
                    id: "danmu_api",
                    title: "danmu_api",
                    subtitle: "多平台聚合，支持免费部署 Cloudflare / Vercel / Docker",
                    name: "danmu_api",
                    baseURL: "",
                    kind: "danmaku",
                    applyURL: "https://github.com/huangxd-/danmu_api",
                    applyLabel: "去部署",
                    requiresAuth: false
                ),
                EndpointPreset(
                    id: "dandanplay",
                    title: "弹弹play 开放平台",
                    subtitle: "官方接口需在 DevCenter 申请 AppId / AppSecret",
                    name: "弹弹play",
                    baseURL: "https://api.dandanplay.net",
                    kind: "danmaku",
                    applyURL: "https://dev.dandanplay.com/Center",
                    applyLabel: "去申请",
                    requiresAuth: true
                )
            ]
        case .subtitle:
            return [
                EndpointPreset(
                    id: "assrt",
                    title: "射手网（伪）",
                    subtitle: "中文字幕检索友好",
                    name: "射手网",
                    baseURL: "https://api.assrt.net/v1",
                    kind: "assrt",
                    applyURL: "https://assrt.net/usercp.php",
                    applyLabel: "去申请",
                    requiresAuth: true
                ),
                EndpointPreset(
                    id: "opensubtitles",
                    title: "OpenSubtitles",
                    subtitle: "全球多语种字幕库",
                    name: "OpenSubtitles",
                    baseURL: "https://api.opensubtitles.com/api/v1",
                    kind: "opensubtitles",
                    applyURL: "https://www.opensubtitles.com/en/consumers",
                    applyLabel: "去申请",
                    requiresAuth: true
                )
            ]
        }
    }

    private var sheetTitle: String {
        let prefix = existing == nil ? "添加" : "编辑"
        switch category {
        case .metadata: return "\(prefix)海报接口"
        case .danmaku: return "\(prefix)弹幕接口"
        case .subtitle: return "\(prefix)字幕接口"
        }
    }

    private var urlPlaceholder: String {
        switch category {
        case .metadata: return "https://api.themoviedb.org/3"
        case .danmaku:
            return selectedPresetID == "danmu_api"
                ? "https://你的域名/你的TOKEN"
                : "https://你的弹幕服务地址"
        case .subtitle: return kind == "assrt" ? "https://api.assrt.net/v1" : "https://api.opensubtitles.com/api/v1"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(sheetTitle)
                .font(.system(size: 18, weight: .bold))

            if !presets.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    Text("常用示例（点一下自动填入）")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)

                    ForEach(presets) { preset in
                        let normalizedBase = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
                        let normalizedPreset = preset.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
                        let isSelected = selectedPresetID == preset.id || (!normalizedPreset.isEmpty && normalizedBase == normalizedPreset)
                        HStack(spacing: 10) {
                            Button {
                                applyPreset(preset)
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: isSelected ? "checkmark.circle.fill" : "plus.circle")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(isSelected ? LightsOutTheme.accentText(for: scheme) : .secondary)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(preset.title)
                                            .font(.system(size: 12.5, weight: .semibold))
                                            .foregroundStyle(.primary)
                                        Text(preset.subtitle)
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 8)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("填入\(preset.title)预设")
                            .accessibilityLabel("填入\(preset.title)预设")
                            .accessibilityAddTraits(isSelected ? [.isSelected] : [])

                            if let url = URL(string: preset.applyURL) {
                                Link(destination: url) {
                                    HStack(spacing: 3) {
                                        Text(preset.applyLabel)
                                            .font(.system(size: 11, weight: .semibold))
                                        Image(systemName: "arrow.up.right")
                                            .font(.system(size: 9.5, weight: .bold))
                                    }
                                    .foregroundStyle(LightsOutTheme.accentText(for: scheme))
                                    .padding(.horizontal, 8)
                                    .frame(height: 22)
                                    .background(LightsOutTheme.accent.opacity(0.12), in: .capsule)
                                }
                                .help("打开 \(preset.title) 页面")
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            (isSelected ? LightsOutTheme.accent.opacity(0.08) : Color.primary.opacity(0.04)),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(isSelected ? LightsOutTheme.accent.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: 0.8)
                        )
                    }
                }
            }

            Form {
                if category == .subtitle {
                    Picker("接口类型", selection: $kind) {
                        Text("射手网兼容").tag("assrt")
                        Text("OpenSubtitles 兼容").tag("opensubtitles")
                    }
                    .onChange(of: kind) { _, newKind in
                        guard existing == nil else { return }
                        if baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || baseURL == "https://api.opensubtitles.com/api/v1"
                            || baseURL == "https://api.assrt.net/v1" {
                            baseURL = newKind == "assrt" ? "https://api.assrt.net/v1" : "https://api.opensubtitles.com/api/v1"
                        }
                        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || name == "OpenSubtitles"
                            || name == "射手网" {
                            name = newKind == "assrt" ? "射手网" : "OpenSubtitles"
                        }
                    }
                }

                HStack(spacing: 8) {
                    TextField("接口地址", text: $baseURL, prompt: Text(urlPlaceholder))
                    Button("粘贴") {
                        if let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !clip.isEmpty {
                            baseURL = clip
                            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                name = URL(string: clip)?.host?.replacingOccurrences(of: "www.", with: "") ?? ""
                            }
                        }
                    }
                    .buttonStyle(.bordered)
                    .help("从剪贴板粘贴接口地址")
                    .accessibilityLabel("粘贴接口地址")
                }

                if showInsecureHTTPWarning {
                    Label("该地址为 http 明文传输，密钥可能被窃听。仍可保存，建议改用 https。", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.orange)
                }

                TextField("名称", text: $name, prompt: Text("例如：主线路"))

                if category == .metadata || category == .subtitle {
                    SecureField(
                        "密钥",
                        text: $apiKey,
                        prompt: Text("API Key / Token")
                    )
                }

                if category == .danmaku {
                    DisclosureGroup("可选鉴权（自建免鉴权接口留空）", isExpanded: $showAdvanced) {
                        TextField("AppId", text: $appID, prompt: Text("可选"))
                        SecureField("AppSecret", text: $appSecret, prompt: Text("可选"))
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .scrollContentBackground(.hidden)
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(.bordered)
                Button("保存") {
                    let trimmedURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
                    let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    let fallbackName = URL(string: trimmedURL)?.host?.replacingOccurrences(of: "www.", with: "") ?? "自定义接口"
                    var updated = existing ?? CustomEndpointConfig(name: fallbackName, baseURL: trimmedURL, kind: kind)
                    updated.name = trimmedName.isEmpty ? fallbackName : trimmedName
                    updated.baseURL = trimmedURL
                    updated.kind = kind
                    onSave(
                        updated,
                        apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
                        appID.trimmingCharacters(in: .whitespacesAndNewlines),
                        appSecret.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(LightsOutTheme.accent)
                .disabled(baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: sheetWidth)
        .onAppear {
            if let existing {
                name = existing.name
                baseURL = existing.baseURL
                kind = existing.kind
                apiKey = initialKey
                appID = initialAppID
                appSecret = initialAppSecret
                showAdvanced = !initialAppID.isEmpty || !initialAppSecret.isEmpty
            } else {
                switch category {
                case .metadata:
                    kind = "tmdb"
                    baseURL = ""
                case .danmaku:
                    kind = "danmaku"
                    baseURL = ""
                case .subtitle:
                    kind = "assrt"
                    baseURL = ""
                }
            }
        }
    }

    private func applyPreset(_ preset: EndpointPreset) {
        selectedPresetID = preset.id
        kind = preset.kind
        name = preset.name
        if !preset.baseURL.isEmpty {
            baseURL = preset.baseURL
        } else if baseURL == "https://api.dandanplay.net" {
            baseURL = ""
        }
        if category == .danmaku {
            showAdvanced = preset.requiresAuth
        }
    }
}
