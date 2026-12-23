import SwiftUI
import WebKit
import LegadoCore
import LegadoRuleEngine
import LegadoUI

enum RssReaderMode: String, CaseIterable, Identifiable {
    case native, web

    var id: String { rawValue }

    var title: String {
        switch self {
        case .native: "原生"
        case .web: "网页"
        }
    }
}

/// 文章阅读页：原生正文渲染 + WKWebView 网页渲染可切换；打开即标记已读并写入阅读记录，支持收藏。
struct RssReaderView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme

    let article: RssArticle

    @State private var current: RssArticle
    @State private var mode: RssReaderMode = .native
    @State private var contentHTML: String?
    @State private var isLoadingContent = false
    @State private var contentError: String?
    @State private var didPrepare = false

    init(article: RssArticle) {
        self.article = article
        _current = State(initialValue: article)
    }

    private var source: RssSource? {
        app.rssSource(for: current.origin)
    }

    private var sourceName: String {
        source?.sourceName ?? current.origin
    }

    private var displayHTML: String {
        if let contentHTML, !contentHTML.isEmpty { return contentHTML }
        return ""
    }

    private var isStarred: Bool {
        app.isRssStarred(current)
    }

    var body: some View {
        Group {
            switch mode {
            case .native: nativeBody
            case .web: webBody
            }
        }
        .background(theme.background)
        .navigationTitle(sourceName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("阅读模式", selection: $mode) {
                    ForEach(RssReaderMode.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 132)
                .accessibilityIdentifier("rssReader.mode")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await toggleStar() }
                } label: {
                    Image(systemName: isStarred ? "star.fill" : "star")
                        .foregroundStyle(isStarred ? .orange : theme.accent)
                }
                .accessibilityLabel(isStarred ? "取消收藏" : "收藏")
                .accessibilityIdentifier("rssReader.star")
            }
        }
        .task {
            await prepare()
        }
    }

    // MARK: - Native

    private var nativeBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(current.title.isEmpty ? "无标题" : current.title)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(theme.textPrimary)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("rssReader.title")
                metaRow
                Divider()
                    .overlay(theme.separator)
                if isLoadingContent && displayHTML.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在抓取正文…")
                            .font(.footnote)
                            .foregroundStyle(theme.textSecondary)
                    }
                }
                if let contentError {
                    errorCard(contentError)
                }
                let paragraphs = RssWebBook.htmlToPlainText(displayHTML)
                    .components(separatedBy: "\n")
                    .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                if paragraphs.isEmpty && !isLoadingContent && contentError == nil {
                    Text("正文为空，可切换到「网页」模式查看原文。")
                        .font(.footnote)
                        .foregroundStyle(theme.textSecondary)
                } else {
                    ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                        Text(paragraph)
                            .font(.body)
                            .lineSpacing(6)
                            .foregroundStyle(theme.textPrimary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if let linkURL {
                    Link(destination: linkURL) {
                        Label("查看原文：\(current.link)", systemImage: "safari")
                            .font(.footnote)
                            .lineLimit(2)
                    }
                    .padding(.top, 8)
                    .accessibilityIdentifier("rssReader.originalLink")
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("rssReader.nativeScroll")
    }

    private var metaRow: some View {
        HStack(spacing: 6) {
            if let icon = source?.sourceIcon, !icon.isEmpty {
                Image(systemName: "dot.radiowaves.up.forward")
                    .font(.caption)
                    .foregroundStyle(theme.accent)
            }
            Text(sourceName)
            Text("·")
            Text(RssDateFormat.display(order: current.order, pubDate: current.pubDate))
            if isStarred {
                Text("·")
                Label("已收藏", systemImage: "star.fill")
                    .foregroundStyle(.orange)
            }
        }
        .font(.caption)
        .foregroundStyle(theme.textSecondary)
        .lineLimit(1)
        .accessibilityIdentifier("rssReader.meta")
    }

    private func errorCard(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("正文抓取失败", systemImage: "exclamationmark.triangle")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.accent)
            Text(message)
                .font(.footnote)
                .foregroundStyle(theme.textPrimary)
                .accessibilityIdentifier("rssReader.error")
            if displayHTML.isEmpty {
                HStack(spacing: 10) {
                    Button("重试") {
                        Task { await fetchContent() }
                    }
                    .buttonStyle(.bordered)
                    .disabled(isLoadingContent)
                    Button("在网页中打开") { mode = .web }
                        .buttonStyle(.borderedProminent)
                        .tint(theme.accent)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.separator, lineWidth: 0.5))
    }

    // MARK: - Web

    private var webBody: some View {
        Group {
            if let linkURL {
                RssHTMLWebView(
                    html: displayHTML.isEmpty ? nil : RssWebHTMLBuilder.document(
                        bodyHTML: "<div class=\"meta\">\(sourceName) · \(RssWebBook.htmlToPlainText(RssDateFormat.display(order: current.order, pubDate: current.pubDate)))</div><h1>\(escapeHTML(current.title))</h1>\(displayHTML)",
                        source: source, isDark: theme.isDark
                    ),
                    urlString: linkURL.absoluteString
                )
            } else if !displayHTML.isEmpty {
                RssHTMLWebView(
                    html: RssWebHTMLBuilder.document(
                        bodyHTML: "<h1>\(escapeHTML(current.title))</h1>\(displayHTML)",
                        source: source, isDark: theme.isDark
                    ),
                    urlString: nil
                )
            } else {
                ContentUnavailableView {
                    Label("无法打开网页", systemImage: "safari")
                } description: {
                    Text(current.link.isEmpty ? "文章缺少原文链接。" : "文章链接不是可加载的 http/https 地址，请切换到「原生」模式查看缓存正文。")
                }
            }
        }
        .accessibilityIdentifier("rssReader.webView")
    }

    private var linkURL: URL? {
        let trimmed = current.link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return nil
        }
        return url
    }

    private func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    // MARK: - Actions

    private func prepare() async {
        guard !didPrepare else { return }
        didPrepare = true
        current = app.rssArticles.first { $0.id == article.id } ?? article
        if source?.articleStyle == 1 { mode = .web }
        let cached = current.content?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if cached.isEmpty {
            await fetchContent()
        } else {
            contentHTML = current.content
        }
        // 打开文章即标记已读并按订阅源设置写入阅读记录
        do {
            let updated = try await app.markRssRead(current, read: true)
            current = updated
            if contentHTML == nil, let content = updated.content, !content.isEmpty {
                contentHTML = content
            }
        } catch {
            // 已读写入失败不影响阅读
        }
    }

    private func fetchContent() async {
        guard !isLoadingContent else { return }
        isLoadingContent = true
        defer { isLoadingContent = false }
        do {
            let loaded = try await app.loadRssArticleContent(current)
            current = loaded
            if let content = loaded.content, !content.isEmpty {
                contentHTML = content
                contentError = nil
            } else {
                contentError = "订阅源未能提取正文"
            }
        } catch is CancellationError {
            return
        } catch {
            contentError = (error as? LegadoError)?.userMessage ?? error.localizedDescription
            if let description = current.description, !description.isEmpty {
                contentHTML = "<p>\(escapeHTML(description))</p>"
            }
        }
    }

    private func toggleStar() async {
        do {
            _ = try await app.toggleRssStar(current)
        } catch {
            contentError = (error as? LegadoError)?.userMessage ?? error.localizedDescription
        }
    }
}

// MARK: - HTML builder

enum RssWebHTMLBuilder {
    /// 把文章正文包装为完整 HTML 文档：注入阅读样式 + 订阅源 `style` / `startStyle` / `startHtml` / `startJs` / `injectJs`。
    static func document(bodyHTML: String, source: RssSource?, isDark: Bool) -> String {
        let textColor = isDark ? "#EDEDED" : "#1C1C1E"
        let muted = isDark ? "#9A9A9E" : "#6C6C70"
        let linkColor = isDark ? "#7FB3FF" : "#0A66C2"
        let extraCSS = [source?.style, source?.startStyle]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        let scripts = [source?.startJs, source?.injectJs]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { "<script>\($0)</script>" }
            .joined(separator: "\n")
        let startHTML = source?.startHtml ?? ""
        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1">
        <style>
        :root { color-scheme: \(isDark ? "dark" : "light"); }
        body { margin: 0; padding: 16px 18px 44px; font: -apple-system-body; font-size: 18px; line-height: 1.75; color: \(textColor); background: transparent; word-wrap: break-word; }
        h1 { font-size: 1.45em; line-height: 1.35; margin: 0 0 12px; }
        img, video, iframe { max-width: 100%; height: auto; }
        a { color: \(linkColor); }
        pre { white-space: pre-wrap; }
        blockquote { margin: 0.8em 0; padding-left: 12px; border-left: 3px solid \(muted); color: \(muted); }
        .meta { color: \(muted); font-size: 14px; margin-bottom: 10px; }
        \(extraCSS)
        </style>
        </head>
        <body>\(startHTML)\(bodyHTML)\(scripts)</body>
        </html>
        """
    }
}

// MARK: - WKWebView wrapper

struct RssHTMLWebView: UIViewRepresentable {
    let html: String?
    let urlString: String?

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.navigationDelegate = context.coordinator
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        if let html {
            let key = "html:\(html.utf8.count):\(html.hashValue)"
            guard context.coordinator.lastKey != key else { return }
            context.coordinator.lastKey = key
            webView.loadHTMLString(html, baseURL: urlString.flatMap { URL(string: $0) })
        } else if let urlString, let url = URL(string: urlString) {
            let key = "url:\(urlString)"
            guard context.coordinator.lastKey != key else { return }
            context.coordinator.lastKey = key
            webView.load(URLRequest(url: url))
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastKey: String?
    }
}

#Preview {
    NavigationLink {
        RssReaderView(article: RssArticle(
            origin: "https://example.com/feed", sort: "全部", title: "示例文章标题",
            order: 1_766_000_000_000, link: "https://example.com/post/1",
            description: "示例摘要", content: "<p>示例正文段落。</p>", group: "默认分组"
        ))
        .environment(AppEnvironment())
        .legadoTheme(.light)
    } label: {
        Text("打开示例阅读页")
    }
}
