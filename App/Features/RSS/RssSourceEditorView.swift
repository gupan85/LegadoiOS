import SwiftUI
import LegadoCore
import LegadoRuleEngine
import LegadoUI

/// 订阅源编辑表单：覆盖 `RssSource` 全部字段（基础 / 列表规则 / 正文与净化 / 请求与脚本 / 注入与预加载 / 登录 / 其他）。
struct RssSourceEditorView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.legadoTheme) private var theme

    @State private var draft: RssSource
    private let isNew: Bool

    @State private var errorMessage: String?
    @State private var isSaving = false
    @State private var showLogin = false

    init(source: RssSource?) {
        if let source {
            _draft = State(initialValue: source)
            isNew = false
        } else {
            _draft = State(initialValue: RssSource(sourceUrl: "", sourceName: ""))
            isNew = true
        }
    }

    var body: some View {
        Form {
            basicSection
            listRuleSection
            contentRuleSection
            requestSection
            injectSection
            loginSection
            miscSection
            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("rssSourceEditor.error")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(theme.background)
        .navigationTitle(isNew ? "新建订阅源" : "编辑订阅源")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    RssSourceDebugView(source: draft)
                } label: {
                    Label("调试", systemImage: "ladybug")
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    save()
                } label: {
                    Image(systemName: "checkmark")
                }
                .accessibilityLabel("保存")
                .disabled(isSaving)
                .accessibilityIdentifier("rssSourceEditor.save")
            }
        }
        .sheet(isPresented: $showLogin) {
            WebLoginView(source: draft)
                .environment(app)
        }
    }

    // MARK: - Sections

    private var basicSection: some View {
        Section("基础") {
            TextField("订阅源名称", text: $draft.sourceName)
                .accessibilityIdentifier("rssSourceEditor.name")
            TextField("订阅源 URL（如 https://example.com/feed）", text: $draft.sourceUrl, axis: .vertical)
                .font(.footnote.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("rssSourceEditor.url")
            TextField("图标 URL sourceIcon", text: opt(\.sourceIcon))
                .font(.footnote.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("分组（多个用逗号分隔）", text: opt(\.sourceGroup))
            TextField("备注", text: opt(\.sourceComment), axis: .vertical)
            Toggle("启用", isOn: $draft.enabled)
                .accessibilityIdentifier("rssSourceEditor.enabled")
            Toggle("记录阅读（enableReadRecord）", isOn: $draft.enableReadRecord)
            Toggle("单 URL 订阅源（singleUrl，源地址本身即文章列表）", isOn: $draft.singleUrl)
            numberRow("排序 customOrder", text: int(\.customOrder), id: "rssSourceEditor.customOrder")
            numberRow("类型 type", text: int(\.type), id: "rssSourceEditor.type")
        }
    }

    private var listRuleSection: some View {
        Section {
            ruleField("文章列表 ruleArticles", text: opt(\.ruleArticles), id: "rssSourceEditor.ruleArticles")
            ruleField("下一页 ruleNextPage", text: opt(\.ruleNextPage), id: "rssSourceEditor.ruleNextPage")
            ruleField("标题 ruleTitle", text: opt(\.ruleTitle), id: "rssSourceEditor.ruleTitle")
            ruleField("链接 ruleLink", text: opt(\.ruleLink), id: "rssSourceEditor.ruleLink")
            ruleField("发布时间 rulePubDate", text: opt(\.rulePubDate), id: "rssSourceEditor.rulePubDate")
            ruleField("描述 ruleDescription", text: opt(\.ruleDescription), id: "rssSourceEditor.ruleDescription")
            ruleField("图片 ruleImage", text: opt(\.ruleImage), id: "rssSourceEditor.ruleImage")
            ruleField("正文 ruleContent", text: opt(\.ruleContent), id: "rssSourceEditor.ruleContent")
        } header: {
            Text("列表规则")
        } footer: {
            Text("ruleArticles 支持 XML（RSS 2.0 / Atom，如 tag.item、tag.entry）、JSON Feed（$.items[*]）与 HTML 列表（class.post）；其余规则在单条文章节点上求值。ruleLink / ruleImage 自动按来源 URL 绝对化。")
        }
    }

    private var contentRuleSection: some View {
        Section {
            ruleField("正文白名单 contentWhitelist", text: opt(\.contentWhitelist), id: "rssSourceEditor.contentWhitelist")
            ruleField("正文黑名单 contentBlacklist", text: opt(\.contentBlacklist), id: "rssSourceEditor.contentBlacklist")
            ruleField("正文下一页 nextContentUrl", text: opt(\.nextContentUrl), id: "rssSourceEditor.nextContentUrl")
            ruleField("搜索 URL searchUrl（支持 {{key}}）", text: opt(\.searchUrl), id: "rssSourceEditor.searchUrl")
            ruleField("分类列表 sortUrl（名称::url，换行或 && 分隔）", text: opt(\.sortUrl), id: "rssSourceEditor.sortUrl")
            ruleField("样式 style（WebView 注入 CSS）", text: opt(\.style), id: "rssSourceEditor.style")
            ruleField("文章样式 articleStyle（0 原生 / 1 网页）", text: int(\.articleStyle), id: "rssSourceEditor.articleStyle")
        } header: {
            Text("正文与净化")
        } footer: {
            Text("白/黑名单按行（或 &&）分割为正则：黑名单删除命中片段，白名单仅保留命中片段。")
        }
    }

    private var requestSection: some View {
        Section("请求与脚本") {
            ruleField("请求头 header（JSON）", text: opt(\.header), id: "rssSourceEditor.header")
            TextField("并发率 concurrentRate（如 3/1 或 500）", text: opt(\.concurrentRate))
                .font(.footnote.monospaced())
                .textInputAutocapitalization(.never)
            Toggle("CookieJar（enabledCookieJar）", isOn: optionalBool(\.enabledCookieJar, default: true))
                .accessibilityIdentifier("rssSourceEditor.cookieJar")
            Toggle("启用 JS（enableJs）", isOn: $draft.enableJs)
                .accessibilityIdentifier("rssSourceEditor.enableJs")
            Toggle("以来源地址为基准（loadWithBaseUrl）", isOn: $draft.loadWithBaseUrl)
            Toggle("显示 WebView 日志（showWebLog）", isOn: $draft.showWebLog)
            ruleField("JS 库 jsLib（同一订阅源共享）", text: opt(\.jsLib), id: "rssSourceEditor.jsLib")
            ruleField("封面解密 coverDecodeJs", text: opt(\.coverDecodeJs), id: "rssSourceEditor.coverDecodeJs")
            ruleField("变量说明 variableComment", text: opt(\.variableComment), id: "rssSourceEditor.variableComment")
            ruleField("覆盖 URL 加载 shouldOverrideUrlLoading", text: opt(\.shouldOverrideUrlLoading), id: "rssSourceEditor.shouldOverrideUrlLoading")
        }
    }

    private var injectSection: some View {
        Section {
            ruleField("页面注入 injectJs", text: opt(\.injectJs), id: "rssSourceEditor.injectJs")
            ruleField("预加载 preloadJs", text: opt(\.preloadJs), id: "rssSourceEditor.preloadJs")
            ruleField("起始 HTML startHtml", text: opt(\.startHtml), id: "rssSourceEditor.startHtml")
            ruleField("起始样式 startStyle", text: opt(\.startStyle), id: "rssSourceEditor.startStyle")
            ruleField("起始脚本 startJs", text: opt(\.startJs), id: "rssSourceEditor.startJs")
            Toggle("预加载 preload", isOn: $draft.preload)
                .accessibilityIdentifier("rssSourceEditor.preload")
            Toggle("缓存优先 cacheFirst", isOn: $draft.cacheFirst)
                .accessibilityIdentifier("rssSourceEditor.cacheFirst")
        } header: {
            Text("注入与预加载")
        } footer: {
            Text("startHtml / startStyle / startJs 保留字段，供 WebView 打开文章时拼接起始内容；preload / cacheFirst 控制正文预取策略。")
        }
    }

    private var loginSection: some View {
        Section {
            ruleField("登录地址 loginUrl", text: opt(\.loginUrl), id: "rssSourceEditor.loginUrl")
            ruleField("登录 UI loginUi（保留字段）", text: opt(\.loginUi), id: "rssSourceEditor.loginUi")
            ruleField("登录校验 loginCheckJs", text: opt(\.loginCheckJs), id: "rssSourceEditor.loginCheckJs")
            Button {
                showLogin = true
            } label: {
                Label("打开 WebView 登录并同步 Cookie", systemImage: "person.badge.key")
            }
            .disabled((draft.loginUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("rssSourceEditor.login")
            if (draft.loginUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("填写 loginUrl 后可使用 WebView 登录；登录完成会把 Cookie 同步到原生请求存储。")
                    .font(.caption2)
                    .foregroundStyle(theme.textSecondary)
            }
        } header: {
            Text("登录")
        }
    }

    private var miscSection: some View {
        Section("其他") {
            LabeledContent("上次更新时间 lastUpdateTime") {
                Text(draft.lastUpdateTime > 0
                     ? Date(timeIntervalSince1970: Double(draft.lastUpdateTime) / 1000).formatted(date: .abbreviated, time: .shortened)
                     : "尚未刷新")
                    .font(.footnote)
                    .foregroundStyle(theme.textSecondary)
            }
            if !isNew {
                LabeledContent("来源 URL") {
                    Text(draft.sourceUrl)
                        .font(.caption.monospaced())
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
    }

    // MARK: - Field helpers

    private func ruleField(_ title: String, text: Binding<String>, id: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(theme.textSecondary)
            TextField("", text: text, axis: .vertical)
                .font(.footnote.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .lineLimit(1...5)
                .accessibilityIdentifier(id)
        }
    }

    private func numberRow(_ title: String, text: Binding<String>, id: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField("0", text: text)
                .keyboardType(.numbersAndPunctuation)
                .multilineTextAlignment(.trailing)
                .frame(width: 80)
                .accessibilityIdentifier(id)
        }
    }

    private func opt(_ keyPath: WritableKeyPath<RssSource, String?>) -> Binding<String> {
        Binding(
            get: { draft[keyPath: keyPath] ?? "" },
            set: { draft[keyPath: keyPath] = $0.isEmpty ? nil : $0 }
        )
    }

    private func int(_ keyPath: WritableKeyPath<RssSource, Int>) -> Binding<String> {
        Binding(
            get: { String(draft[keyPath: keyPath]) },
            set: { value in
                if let parsed = Int(value.trimmingCharacters(in: .whitespaces)) {
                    draft[keyPath: keyPath] = parsed
                }
            }
        )
    }

    private func optionalBool(_ keyPath: WritableKeyPath<RssSource, Bool?>, default defaultValue: Bool) -> Binding<Bool> {
        Binding(
            get: { draft[keyPath: keyPath] ?? defaultValue },
            set: { draft[keyPath: keyPath] = $0 }
        )
    }

    // MARK: - Save

    private func save() {
        let name = draft.sourceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = draft.sourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { errorMessage = "请填写订阅源名称"; return }
        guard !url.isEmpty else { errorMessage = "请填写订阅源 URL"; return }
        guard let scheme = URL(string: url)?.scheme, !scheme.isEmpty, !url.contains(" ") else {
            errorMessage = "订阅源 URL 需包含协议（如 https://example.com/feed）"
            return
        }
        draft.sourceName = name
        draft.sourceUrl = url
        errorMessage = nil
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                _ = try await app.saveRssSource(draft)
                dismiss()
            } catch {
                errorMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
            }
        }
    }
}

#Preview {
    NavigationStack {
        RssSourceEditorView(source: nil)
            .environment(AppEnvironment())
            .legadoTheme(.light)
    }
}
