import AppKit
import SwiftUI

struct EndpointEditorSheet: View {
    let category: EndpointCategory
    let existing: CustomEndpointConfig?
    let initialKey: String
    let initialAppID: String
    let initialAppSecret: String
    let onSave: (CustomEndpointConfig, String, String, String) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var baseURL: String = ""
    @State private var kind: String = ""
    @State private var apiKey: String = ""
    @State private var appID: String = ""
    @State private var appSecret: String = ""
    @State private var showAdvanced: Bool = false

    private var sheetTitle: String {
        let prefix = existing == nil ? "添加" : "编辑"
        switch category {
        case .metadata: return "\(prefix)海报墙接口"
        case .danmaku: return "\(prefix)弹幕接口"
        case .subtitle: return "\(prefix)字幕接口"
        }
    }

    private var urlPlaceholder: String {
        switch category {
        case .metadata: return "https://api.themoviedb.org/3"
        case .danmaku: return "https://你的弹幕服务地址"
        case .subtitle: return kind == "assrt" ? "https://api.assrt.net/v1" : "https://api.opensubtitles.com/api/v1"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(sheetTitle)
                .font(.system(size: 18, weight: .bold))

            Form {
                if category == .subtitle {
                    Picker("接口类型", selection: $kind) {
                        Text("OpenSubtitles 兼容").tag("opensubtitles")
                        Text("射手网兼容").tag("assrt")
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
                }

                TextField("名称", text: $name, prompt: Text("例如：主线路"))

                if category == .metadata || category == .subtitle {
                    SecureField(
                        "密钥",
                        text: $apiKey,
                        prompt: Text(category == .metadata ? "API Key / Token（可选）" : "API Key / Token")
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
        .frame(width: 480)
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
                    baseURL = "https://api.themoviedb.org/3"
                case .danmaku:
                    kind = "danmaku"
                case .subtitle:
                    kind = "opensubtitles"
                    baseURL = "https://api.opensubtitles.com/api/v1"
                }
            }
        }
    }
}
