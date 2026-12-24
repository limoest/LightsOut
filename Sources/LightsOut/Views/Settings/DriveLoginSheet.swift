import AppKit
import SwiftUI
import WebKit

struct DriveLoginSheet: View {
    let provider: CloudDriveProvider
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var webView: WKWebView?
    @State private var statusMessage: String = "请在下方页面登录账号，完成后点击右上角「保存登录态」。"
    @State private var isSaving: Bool = false
    @State private var sheetSize: CGSize = Self.initialSheetSize()

    /// 相对宿主主窗口尺寸（一次性计算，避免打开后 keyWindow 变成 Sheet 自身导致持续缩小）。
    private static func initialSheetSize() -> CGSize {
        let host = NSApp.keyWindow?.sheetParent ?? NSApp.mainWindow ?? NSApp.keyWindow
        let w = host?.frame.width ?? 1024
        let h = host?.frame.height ?? 800
        return CGSize(width: max(320, min(900, w - 64)), height: max(320, min(640, h - 64)))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("登录\(provider.fullName)")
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
                    Task { await saveCookies() }
                } label: {
                    HStack(spacing: 6) {
                        if isSaving { ProgressView().controlSize(.small) }
                        Text(isSaving ? "保存中…" : "保存登录态")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(provider.accentColor)
                .disabled(isSaving || webView == nil)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Divider()

            if let webView {
                DriveWebViewContainer(webView: webView)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: sheetSize.width, height: sheetSize.height)
        .task(id: provider) {
            await prepareAndLoadLoginPage()
        }
    }

    /// 本地已没有保存的登录态（例如刚退出登录）时，先清掉 WebKit 里
    /// 该网盘域名的 Cookie 与站点数据，再打开登录页，避免退出后
    /// 重新打开登录页仍是已登录状态、把旧 Cookie 又提取回来。
    private func prepareAndLoadLoginPage() async {
        if !store.hasCookie(for: provider) {
            await WebLoginSessionCleaner.clearWebsiteData(matchingDomain: provider.cookieDomain)
        }
        guard !Task.isCancelled else { return }
        let wv = webView ?? WKWebView(frame: .zero)
        wv.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36"
        if webView == nil { webView = wv }
        if let url = URL(string: provider.loginURL) {
            wv.load(URLRequest(url: url))
        }
    }

    /// 能明确确认的关键登录 Cookie 名（任一存在且非空才算登录成功）。
    /// 没有明确关键名的网盘返回空数组，退回到「域名匹配 + 非空 + 未过期」校验，
    /// 避免因为猜错关键名把正常登录挡在外面。
    private var requiredCookieNames: [String] {
        switch provider {
        case .baidu: ["BDUSS"]
        case .drive115: ["UID", "CID", "SEID"]
        default: []
        }
    }

    private func saveCookies() async {
        guard let webView else { return }
        isSaving = true
        defer { isSaving = false }
        let cookies = await withCheckedContinuation { continuation in
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { list in
                continuation.resume(returning: list)
            }
        }
        let domain = provider.cookieDomain
        let now = Date()
        let relevant = cookies.filter { cookie in
            WebLoginSessionCleaner.cookieDomain(cookie.domain, matches: domain)
                && !cookie.value.isEmpty
                && (cookie.expiresDate.map { $0 > now } ?? true)
        }
        let header = relevant.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        guard !header.isEmpty else {
            statusMessage = "还没检测到 \(provider.fullName) 的登录态，请先完成登录。"
            return
        }
        // 有明确关键 Cookie 的网盘必须见到关键凭证，页面上随便一个
        // 统计/偏好 Cookie 不能算登录成功。
        let required = requiredCookieNames
        if !required.isEmpty,
           !relevant.contains(where: { required.contains($0.name) }) {
            statusMessage = "还没检测到 \(provider.fullName) 的关键登录凭证（\(required.joined(separator: " / "))），请先完成登录。"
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

/// 清理 WebKit 里某个域名的登录态（Cookie + 本地存储等站点数据）。
///
/// 退出登录时只删保存下来的 Cookie 是不够的：WKWebView 用的是默认持久化
/// 数据存储，网页登录态还留着，重新打开登录页会直接是已登录状态。
/// 三个登录 Sheet 在本地无保存凭证时打开都会先调用这里清理对应域名；
/// 退出登录的代码路径也可以直接调用 `clearWebsiteData(matchingDomain:)`。
@MainActor
enum WebLoginSessionCleaner {
    /// Cookie 域名是否属于目标域名（精确匹配或子域名，忽略前导点）。
    /// 用后缀匹配而不是 `contains`，避免 `evilquark.cn` 这类域名误匹配。
    static func cookieDomain(_ cookieDomain: String, matches targetDomain: String) -> Bool {
        let target = targetDomain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !target.isEmpty else { return false }
        let domain = cookieDomain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return domain == target || domain.hasSuffix("." + target)
    }

    /// 删除默认数据存储中属于 `domain` 的全部 Cookie 与站点数据。
    static func clearWebsiteData(matchingDomain domain: String) async {
        let target = domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !target.isEmpty else { return }
        let dataStore = WKWebsiteDataStore.default()

        // 1. 逐个删除匹配域名的 Cookie（httpCookieStore 是登录态的主要载体）。
        let cookies = await withCheckedContinuation { continuation in
            dataStore.httpCookieStore.getAllCookies { list in
                continuation.resume(returning: list)
            }
        }
        for cookie in cookies where cookieDomain(cookie.domain, matches: target) {
            await withCheckedContinuation { continuation in
                dataStore.httpCookieStore.delete(cookie) {
                    continuation.resume()
                }
            }
        }

        // 2. 再清掉该域名的本地存储 / 会话存储等站点数据
        //    （部分网盘把 refresh token 放在 localStorage 里）。
        let dataTypes = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await withCheckedContinuation { continuation in
            dataStore.fetchDataRecords(ofTypes: dataTypes) { list in
                continuation.resume(returning: list)
            }
        }
        let matching = records.filter { cookieDomain($0.displayName, matches: target) }
        guard !matching.isEmpty else { return }
        await withCheckedContinuation { continuation in
            dataStore.removeData(ofTypes: dataTypes, for: matching) {
                continuation.resume()
            }
        }
    }
}
