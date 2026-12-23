import SwiftUI
import WebKit

struct DriveLoginSheet: View {
    let provider: CloudDriveProvider
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var webView = WKWebView(frame: .zero)
    @State private var statusMessage: String = "请在下方页面登录账号，完成后点击右上角「保存登录态」。"
    @State private var isSaving: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("登录\(provider.fullName)")
                        .font(.system(size: 16, weight: .bold))
                    Text(statusMessage)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Button("取消") { dismiss() }
                    .buttonStyle(.bordered)

                Button {
                    Task { await saveCookies() }
                } label: {
                    HStack(spacing: 6) {
                        if isSaving { ProgressView().controlSize(.small) }
                        Text(isSaving ? "保存中…" : "保存登录态")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(provider.accentColor)
                .disabled(isSaving)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Divider()

            DriveWebViewContainer(webView: webView)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 900, height: 640)
        .onAppear {
            if let url = URL(string: provider.loginURL) {
                webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36"
                webView.load(URLRequest(url: url))
            }
        }
    }

    private func saveCookies() async {
        isSaving = true
        defer { isSaving = false }
        let cookies = await withCheckedContinuation { continuation in
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { list in
                continuation.resume(returning: list)
            }
        }
        let domain = provider.cookieDomain
        let relevant = cookies.filter { !domain.isEmpty && $0.domain.contains(domain) }
        let header = relevant.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        guard !header.isEmpty else {
            statusMessage = "还没检测到 \(provider.fullName) 的登录态，请先完成登录。"
            return
        }
        store.saveDriveCookie(header, for: provider)
        store.showToast("已保存\(provider.fullName)登录态")
        dismiss()
    }
}

private struct DriveWebViewContainer: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
