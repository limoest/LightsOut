import SwiftUI
import WebKit

struct QuarkLoginSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var webView = WKWebView(frame: .zero)
    @State private var isChecking: Bool = false
    @State private var statusMessage: String = "请在下方页面扫码或登录你的夸克网盘账号，完成后点击右上角「完成登录」。"
    @State private var showManualCookie: Bool = false
    @State private var manualCookieText: String = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("登录夸克网盘")
                        .font(.system(size: 16, weight: .bold))
                    Text(statusMessage)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Button("手动粘贴 Cookie") {
                    showManualCookie.toggle()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("取消") {
                    dismiss()
                }
                .buttonStyle(.bordered)

                Button {
                    Task { await extractAndVerifyCookie() }
                } label: {
                    HStack(spacing: 6) {
                        if isChecking { ProgressView().controlSize(.small) }
                        Text(isChecking ? "校验中…" : "完成登录")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(LightsOutTheme.accent)
                .disabled(isChecking)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            if showManualCookie {
                HStack(spacing: 8) {
                    SecureField("粘贴 pan.quark.cn 的 Cookie 字符串…", text: $manualCookieText)
                        .textFieldStyle(.roundedBorder)
                    Button("保存并校验") {
                        Task { await verifyCookieString(manualCookieText) }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(CloudDriveProvider.quark.accentColor)
                    .disabled(manualCookieText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isChecking)
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 10)
            }

            Divider()

            QuarkWebViewContainer(webView: webView)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 900, height: 640)
        .onAppear {
            Task { await prepareAndLoadLoginPage() }
        }
    }

    /// 本地已没有保存的夸克登录态（例如刚退出登录）时，先清掉 WebKit 里
    /// quark.cn 的 Cookie 与站点数据，再打开登录页，避免退出后重新打开
    /// 仍是已登录状态、把旧 Cookie 又提取回来。
    private func prepareAndLoadLoginPage() async {
        if !store.hasQuarkCookie {
            await WebLoginSessionCleaner.clearWebsiteData(matchingDomain: "quark.cn")
        }
        if let url = URL(string: "https://pan.quark.cn/") {
            webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36"
            webView.load(URLRequest(url: url))
        }
    }

    private func extractAndVerifyCookie() async {
        isChecking = true
        let storeCookies = await withCheckedContinuation { continuation in
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
        let now = Date()
        let relevant = storeCookies.filter { cookie in
            WebLoginSessionCleaner.cookieDomain(cookie.domain, matches: "quark.cn")
                && !cookie.value.isEmpty
                && (cookie.expiresDate.map { $0 > now } ?? true)
        }
        let cookieHeader = relevant.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        if cookieHeader.isEmpty {
            isChecking = false
            statusMessage = "还没检测到夸克登录态，请先完成扫码或账号登录。"
            return
        }
        await verifyCookieString(cookieHeader)
    }

    private func verifyCookieString(_ cookie: String) async {
        isChecking = true
        defer { isChecking = false }
        let trimmed = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let profile = try await QuarkClient.shared.verifyAccount(cookie: trimmed)
            store.saveQuarkCookie(trimmed)
            store.quarkProfile = profile
            store.showToast("已登录「\(profile.nickname)」(\(profile.memberType ?? "正常"))")
            dismiss()
        } catch {
            statusMessage = "校验失败：\(error.localizedDescription)"
        }
    }
}

private struct QuarkWebViewContainer: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> WKWebView {
        webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
