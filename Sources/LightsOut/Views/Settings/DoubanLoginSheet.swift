import AppKit
import SwiftUI
import WebKit

struct DoubanLoginSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var webView: WKWebView?
    @State private var isChecking: Bool = false
    @State private var statusMessage: String = "请在下方登录豆瓣账号（本机只读同步「想看 / 在看 / 看过」全部影视），完成后点击右上角「完成并同步」。"
    @State private var sheetSize: CGSize = Self.initialSheetSize()

    /// 相对宿主主窗口尺寸（一次性计算，避免打开后 keyWindow 变成 Sheet 自身导致持续缩小）。
    private static func initialSheetSize() -> CGSize {
        let host = NSApp.keyWindow?.sheetParent ?? NSApp.mainWindow ?? NSApp.keyWindow
        let w = host?.frame.width ?? 1024
        let h = host?.frame.height ?? 800
        return CGSize(width: max(320, min(860, w - 64)), height: max(320, min(620, h - 64)))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("登录豆瓣同步影视记录")
                        .font(.system(size: 16, weight: .bold))
                    Text(statusMessage)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .help(statusMessage)
                }

                Spacer()

                Button("取消") { dismiss() }
                    .buttonStyle(.bordered)

                Button {
                    Task { await finishAndSync() }
                } label: {
                    HStack(spacing: 6) {
                        if isChecking { ProgressView().controlSize(.small) }
                        Text(isChecking ? "同步中…" : "完成并同步")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(LightsOutTheme.accent)
                .disabled(isChecking || webView == nil)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Divider()

            if let webView {
                DoubanWebViewContainer(webView: webView)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: sheetSize.width, height: sheetSize.height)
        .task {
            await prepareAndLoadLoginPage()
        }
    }

    /// 本地已没有保存的豆瓣登录态（例如刚退出登录）时，先清掉 WebKit 里
    /// douban.com 的 Cookie 与站点数据，再打开登录页，避免退出后重新打开
    /// 仍是已登录状态、把旧 Cookie 又提取回来。
    private func prepareAndLoadLoginPage() async {
        if !store.hasDoubanCookie {
            await WebLoginSessionCleaner.clearWebsiteData(matchingDomain: "douban.com")
        }
        guard !Task.isCancelled else { return }
        let wv = webView ?? WKWebView(frame: .zero)
        wv.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36"
        if webView == nil { webView = wv }
        if let url = URL(string: "https://accounts.douban.com/passport/login") {
            wv.load(URLRequest(url: url))
        }
    }

    private func finishAndSync() async {
        guard let webView else { return }
        isChecking = true
        defer { isChecking = false }

        let cookies = await withCheckedContinuation { continuation in
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { list in
                continuation.resume(returning: list)
            }
        }
        let now = Date()
        let doubanCookies = cookies.filter { cookie in
            WebLoginSessionCleaner.cookieDomain(cookie.domain, matches: "douban.com")
                && !cookie.value.isEmpty
                && (cookie.expiresDate.map { $0 > now } ?? true)
        }
        let cookieHeader = doubanCookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")

        guard cookieHeader.contains("dbcl2=") else {
            statusMessage = "还没检测到豆瓣登录凭证（dbcl2），请先完成登录再点击。"
            return
        }

        store.saveDoubanCookie(cookieHeader)
        if let uid = DoubanService.extractDBCL2UserID(from: cookieHeader) {
            store.settings.doubanUserID = uid
        }

        await store.syncDoubanAll()
        dismiss()
    }
}

private struct DoubanWebViewContainer: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
