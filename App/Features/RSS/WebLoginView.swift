import SwiftUI
import WebKit
import LegadoCore
import LegadoUI

/// WebView 登录页状态（页面地址、加载状态、同步结果）。
@MainActor
@Observable
final class WebLoginModel {
    var currentURL: String = ""
    var isLoading: Bool = true
    var loadError: String?
    var isSyncing: Bool = false
    var syncMessage: String?
    @ObservationIgnored weak var webView: WKWebView?
}

/// 订阅源 WebView 登录：打开 loginUrl → 用户手动登录 → 「完成并同步」把 WebView Cookie 同步到
/// `HTTPCookieStorage.shared`（原生请求共享）并持久化到 `cookies` 表，可选执行 `loginCheckJs`。
struct WebLoginView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.legadoTheme) private var theme

    let source: RssSource
    @State private var model = WebLoginModel()

    private var loginURL: URL? {
        let trimmed = source.loginUrl?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return nil
        }
        return url
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if model.isLoading && model.syncMessage == nil {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(theme.accent)
                }
                if let loadError = model.loadError {
                    Text(loadError)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(8)
                        .frame(maxWidth: .infinity)
                        .background(theme.surface)
                        .accessibilityIdentifier("webLogin.error")
                }
                if let url = loginURL {
                    WebLoginWebView(url: url, model: model)
                        .background(theme.background)
                        .accessibilityIdentifier("webLogin.webView")
                } else {
                    ContentUnavailableView {
                        Label("未配置登录地址", systemImage: "person.badge.key")
                    } description: {
                        Text("请先在订阅源编辑页填写 loginUrl（http/https 地址），再打开 WebView 登录。")
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(theme.background)
                }
                if let message = model.syncMessage {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(theme.textPrimary)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(theme.surface)
                        .accessibilityIdentifier("webLogin.syncMessage")
                } else if model.isSyncing {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在同步 Cookie…")
                            .font(.footnote)
                            .foregroundStyle(theme.textSecondary)
                    }
                    .padding(10)
                }
            }
            .background(theme.background)
            .navigationTitle("登录 \(source.sourceName.isEmpty ? "订阅源" : source.sourceName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("关闭")
                    .accessibilityIdentifier("webLogin.close")
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        model.webView?.reload()
                    } label: {
                        Label("刷新", systemImage: "arrow.clockwise")
                    }
                    .disabled(loginURL == nil || model.syncMessage != nil)
                    .accessibilityIdentifier("webLogin.reload")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        if model.syncMessage == nil {
                            finish()
                        } else {
                            dismiss()
                        }
                    } label: {
                        Image(systemName: model.syncMessage == nil ? "arrow.triangle.2.circlepath" : "xmark")
                    }
                    .accessibilityLabel(model.syncMessage == nil ? "完成并同步" : "关闭")
                    .disabled(model.isSyncing || loginURL == nil)
                    .accessibilityIdentifier("webLogin.sync")
                }
            }
        }
    }

    private func finish() {
        guard let webView = model.webView else {
            dismiss()
            return
        }
        let sourceCopy = source
        model.isSyncing = true
        Task {
            let result = await WebCookieSync.syncAfterLogin(webView)
            let persisted = await app.persistSyncedCookies(result.cookies)
            var checkText = ""
            if let js = sourceCopy.loginCheckJs?.trimmingCharacters(in: .whitespacesAndNewlines), !js.isEmpty {
                do {
                    let value = try await webView.evaluateJavaScript(js)
                    let text = String(describing: value).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty && text != "null" && text != "undefined" {
                        checkText = "；登录校验返回：\(text.prefix(60))"
                    }
                } catch {
                    checkText = "；loginCheckJs 执行失败（已忽略）"
                }
            }
            model.isSyncing = false
            model.syncMessage = "已同步 Cookie：WebView 共 \(result.cookies.count) 个，更新 \(result.changed) 个，持久化 \(persisted) 条\(checkText)"
        }
    }
}

private struct WebLoginWebView: UIViewRepresentable {
    let url: URL
    let model: WebLoginModel

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        model.webView = webView
        let target = url
        Task { @MainActor in
            // 打开登录页前把原生存储里该地址的 Cookie 注入 WebView，保证登录态双向共享
            _ = await WebCookieSync.mergeIntoWebView(webView, for: target)
            webView.load(URLRequest(url: target))
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let model: WebLoginModel

        init(model: WebLoginModel) {
            self.model = model
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            model.isLoading = true
            model.loadError = nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            model.isLoading = false
            model.currentURL = webView.url?.absoluteString ?? ""
            model.loadError = nil
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            handle(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            handle(error)
        }

        private func handle(_ error: Error) {
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
            model.isLoading = false
            model.loadError = "页面加载失败：\(error.localizedDescription)"
        }
    }
}

#Preview {
    WebLoginView(source: RssSource(sourceUrl: "https://example.com", sourceName: "示例"))
        .environment(AppEnvironment())
        .legadoTheme(.light)
}
