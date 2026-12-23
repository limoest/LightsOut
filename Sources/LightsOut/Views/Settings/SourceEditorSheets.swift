import AppKit
import SwiftUI

struct SourceEditorSheet: View {
    let source: SearchSourceConfig?
    let onSave: (SearchSourceConfig) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var baseURL: String = ""
    @State private var type: SearchSourceType = .panSou
    @State private var authToken: String = ""
    @State private var onlyQuark: Bool = true
    @State private var customChannels: String = ""
    @State private var showAdvanced: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(source == nil ? "添加搜索源" : "编辑搜索源")
                .font(.system(size: 18, weight: .bold))

            Form {
                HStack(spacing: 8) {
                    TextField("源地址", text: $baseURL, prompt: Text("http:// 或 https://"))
                        .onChange(of: baseURL) { _, newValue in
                            guard source == nil else { return }
                            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") else { return }
                            type = SearchSourceImporter.inferType(for: trimmed)
                            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                name = SearchSourceImporter.inferName(for: trimmed)
                            }
                        }
                    Button("粘贴") {
                        if let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !clip.isEmpty {
                            baseURL = clip
                            type = SearchSourceImporter.inferType(for: clip)
                            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                name = SearchSourceImporter.inferName(for: clip)
                            }
                        }
                    }
                    .buttonStyle(.bordered)
                }

                TextField("名称", text: $name, prompt: Text("贴地址后自动填"))
                Picker("类型", selection: $type) {
                    ForEach(SearchSourceType.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                Toggle("仅显示夸克链接", isOn: $onlyQuark)

                DisclosureGroup("高级选项（通常不用填）", isExpanded: $showAdvanced) {
                    SecureField("认证 Token", text: $authToken, prompt: Text("对方要求密码才填"))
                    if type == .panSou {
                        TextField("指定频道", text: $customChannels, prompt: Text("可选，英文逗号分隔"))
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
                    var updated = source ?? SearchSourceConfig(name: trimmedName, baseURL: trimmedURL, type: type)
                    updated.name = trimmedName.isEmpty ? SearchSourceImporter.inferName(for: trimmedURL) : trimmedName
                    updated.baseURL = trimmedURL
                    updated.type = type
                    updated.authToken = authToken.trimmingCharacters(in: .whitespacesAndNewlines)
                    updated.onlyQuark = onlyQuark
                    updated.customChannels = customChannels.trimmingCharacters(in: .whitespacesAndNewlines)
                    onSave(updated)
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
            guard let source else { return }
            name = source.name
            baseURL = source.baseURL
            type = source.type
            authToken = source.authToken
            onlyQuark = source.onlyQuark
            customChannels = source.customChannels
            showAdvanced = !source.authToken.isEmpty || !source.customChannels.isEmpty
        }
    }
}
