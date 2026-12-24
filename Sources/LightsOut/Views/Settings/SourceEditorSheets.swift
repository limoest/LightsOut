import AppKit
import SwiftUI

private enum SourceAuthMode: String, CaseIterable, Identifiable {
    case none
    case account
    case token

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: "无需认证"
        case .account: "账号密码"
        case .token: "Token"
        }
    }
}

struct SourceEditorSheet: View {
    let source: SearchSourceConfig?
    let onSave: (SearchSourceConfig) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var baseURL: String = ""
    @State private var type: SearchSourceType = .panSou
    @State private var authMode: SourceAuthMode = .none
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var bearerToken: String = ""
    @State private var onlyQuark: Bool = true
    @State private var customChannels: String = ""
    @State private var showAdvanced: Bool = false
    @State private var isTesting: Bool = false
    @State private var testResult: (ok: Bool, latencyMs: Int, message: String)?
    @State private var sheetWidth: CGFloat = Self.initialSheetWidth()

    private static func initialSheetWidth() -> CGFloat {
        let host = NSApp.keyWindow?.sheetParent ?? NSApp.mainWindow ?? NSApp.keyWindow
        return max(320, min(480, (host?.frame.width ?? 1024) - 64))
    }

    /// 按当前表单拼出的认证串（保存与测速共用，避免两处逻辑漂移）。
    private var currentAuthToken: String {
        switch authMode {
        case .none:
            return ""
        case .account:
            let u = username.trimmingCharacters(in: .whitespacesAndNewlines)
            let p = password.trimmingCharacters(in: .whitespacesAndNewlines)
            return (!u.isEmpty && !p.isEmpty) ? "\(u):\(p)" : ""
        case .token:
            return bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// 健康状态颜色：正常绿、失败橙、未测灰（与设置列表一致）。
    private var healthColor: Color {
        if let result = testResult { return result.ok ? .green : .orange }
        guard let status = source?.lastStatus else { return .secondary }
        return status.contains("正常") ? .green : .orange
    }

    private var healthText: String {
        if isTesting { return "正在测试连接…" }
        if let result = testResult {
            return result.ok ? "\(result.message) · \(result.latencyMs)ms" : "连接失败：\(result.message)"
        }
        if let source, let status = source.lastStatus {
            if let ms = source.lastLatencyMs { return "上次：\(status) · \(ms)ms" }
            return "上次：\(status)"
        }
        return "尚未测试"
    }

    /// True for a remote http:// address (not localhost / LAN): credentials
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

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(source == nil ? "添加搜索源" : "编辑搜索源")
                .font(.system(size: 18, weight: .bold))

            Form {
                HStack(spacing: 8) {
                    TextField("源地址", text: $baseURL, prompt: Text("http:// 或 https://"))
                        .onChange(of: baseURL) { _, newValue in
                            testResult = nil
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
                            if source == nil {
                                type = SearchSourceImporter.inferType(for: clip)
                            }
                            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                name = SearchSourceImporter.inferName(for: clip)
                            }
                        }
                    }
                    .buttonStyle(.bordered)
                    .help("从剪贴板粘贴搜索源地址")
                    .accessibilityLabel("粘贴搜索源地址")
                }

                if showInsecureHTTPWarning {
                    Label("该地址为 http 明文传输，账号密码或 Token 可能被窃听。仍可保存，建议改用 https。", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.orange)
                }

                TextField("名称", text: $name, prompt: Text("贴地址后自动填"))
                Picker("类型", selection: $type) {
                    ForEach(SearchSourceType.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                Toggle("仅显示夸克链接", isOn: $onlyQuark)

                DisclosureGroup("高级选项（通常不用填）", isExpanded: $showAdvanced) {
                    HStack(spacing: 12) {
                        Text("认证方式")
                        Spacer()
                        HStack(spacing: 4) {
                            ForEach(SourceAuthMode.allCases) { mode in
                                let isSelected = authMode == mode
                                Button {
                                    withAnimation(.easeInOut(duration: 0.15)) {
                                        authMode = mode
                                    }
                                } label: {
                                    Text(mode.title)
                                        .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                                        .foregroundStyle(isSelected ? .white : .primary)
                                        .padding(.horizontal, 10)
                                        .frame(height: 24)
                                        .background(
                                            isSelected ? LightsOutTheme.accent : Color.clear,
                                            in: .capsule
                                        )
                                }
                                .buttonStyle(.plain)
                                .help("认证方式：\(mode.title)")
                                .accessibilityLabel("认证方式 \(mode.title)")
                                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                            }
                        }
                        .padding(3)
                        .background(Color.primary.opacity(0.06), in: .capsule)
                    }

                    switch authMode {
                    case .none:
                        EmptyView()
                    case .account:
                        TextField("账号", text: $username, prompt: Text("例如 admin"))
                        SecureField("密码", text: $password, prompt: Text("输入登录密码"))
                    case .token:
                        SecureField("Token", text: $bearerToken, prompt: Text("粘贴 JWT / Bearer Token"))
                    }

                    if type == .panSou {
                        TextField("指定频道", text: $customChannels, prompt: Text("可选，英文逗号分隔"))
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .scrollContentBackground(.hidden)
            .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Circle()
                    .fill(healthColor)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                Text(healthText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(healthText)
                Button {
                    Task { await runConnectionTest() }
                } label: {
                    HStack(spacing: 5) {
                        if isTesting { ProgressView().controlSize(.small) }
                        Text(isTesting ? "测试中…" : "测试连接")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isTesting || baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("用当前填写的地址与认证测一次延迟和可用性")
                .accessibilityLabel("测试搜索源连接")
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
                    updated.authToken = currentAuthToken
                    if let result = testResult {
                        updated.lastStatus = result.ok ? result.message : "失败"
                        updated.lastLatencyMs = result.latencyMs
                    }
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
        .frame(width: sheetWidth)
        .onChange(of: type) { _, _ in testResult = nil }
        .onChange(of: authMode) { _, _ in testResult = nil }
        .onChange(of: username) { _, _ in testResult = nil }
        .onChange(of: password) { _, _ in testResult = nil }
        .onChange(of: bearerToken) { _, _ in testResult = nil }
        .onChange(of: onlyQuark) { _, _ in testResult = nil }
        .onChange(of: customChannels) { _, _ in testResult = nil }
        .onAppear {
            guard let source else { return }
            name = source.name
            baseURL = source.baseURL
            type = source.type
            onlyQuark = source.onlyQuark
            customChannels = source.customChannels

            let rawAuth = source.authToken.trimmingCharacters(in: .whitespacesAndNewlines)
            if rawAuth.isEmpty {
                authMode = .none
            } else if let creds = SearchAggregator.parseCredentialPair(rawAuth) {
                authMode = .account
                username = creds.username
                password = creds.password
            } else {
                // Any non-`user:pass` token (JWT or opaque API key/bearer token) stays a Token
                // so editing doesn't silently corrupt it into `admin:<token>`.
                authMode = .token
                bearerToken = rawAuth
            }
            showAdvanced = !rawAuth.isEmpty || !source.customChannels.isEmpty
        }
    }

    /// 用当前表单内容测一次（不保存）：走现有 testSource，
    /// PanSou 查健康接口/真实搜索，CMS 发一次真实搜索，结果回写到保存的源上。
    private func runConnectionTest() async {
        isTesting = true
        defer { isTesting = false }
        var probe = source ?? SearchSourceConfig(name: name, baseURL: baseURL, type: type)
        probe.baseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        probe.type = type
        probe.authToken = currentAuthToken
        probe.onlyQuark = onlyQuark
        probe.customChannels = customChannels.trimmingCharacters(in: .whitespacesAndNewlines)
        testResult = await SearchAggregator().testSource(probe)
    }
}
