import SwiftUI
import LegadoCore
import LegadoRuleEngine
import LegadoUI

/// 书源编辑表单：基础 / 搜索 / 发现 / 详情 / 目录 / 正文 / 段评 / 登录与高级。
struct SourceEditorView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.legadoTheme) private var theme

    @State private var draft: BookSource
    private let isNew: Bool

    @State private var showCurlSheet = false
    @State private var curlTarget: CurlTarget = .search
    @State private var errorMessage: String?
    @State private var isSaving = false
    @State private var jsMessage: String?
    @State private var jsMessageIsError = false
    @State private var assists: [KeyboardAssist] = []

    private enum CurlTarget { case search, explore }

    init(source: BookSource?) {
        if let source {
            _draft = State(initialValue: source)
            isNew = false
        } else {
            _draft = State(initialValue: BookSource(bookSourceUrl: "", bookSourceName: ""))
            isNew = true
        }
    }

    var body: some View {
        Form {
            basicSection
            if isNew || draft.isJsSource {
                jsSourceSection
            }
            if !draft.isJsSource {
                searchSection
                exploreSection
                bookInfoSection
                tocSection
                contentSection
                reviewSection
            }
            advancedSection
        }
        .scrollContentBackground(.hidden)
        .background(theme.background)
        .task {
            assists = KeyboardAssistStore.load()
        }
        .navigationTitle(isNew ? "新建书源" : "编辑书源")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    SourceDebugView(source: draft)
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
                .accessibilityIdentifier("sourceEditor.save")
            }
        }
        .sheet(isPresented: $showCurlSheet) {
            CurlConverterSheet { converted in
                switch curlTarget {
                case .search: draft.searchUrl = converted
                case .explore: draft.exploreUrl = converted
                }
            }
        }
        .alert("无法保存", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: - Sections

    private var basicSection: some View {
        Section("基础") {
            TextField("书源名称", text: $draft.bookSourceName)
            TextField("书源 URL（如 https://example.com）", text: $draft.bookSourceUrl, axis: .vertical)
                .font(.footnote.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("分组（多个用逗号分隔）", text: opt(\.bookSourceGroup))
            Picker("类型", selection: $draft.bookSourceType) {
                ForEach(SourceType.allCases) { type in
                    Label(type.label, systemImage: type.systemImage).tag(type)
                }
            }
            Toggle("启用", isOn: $draft.enabled)
            Toggle("允许发现", isOn: $draft.enabledExplore)
            HStack {
                Text("排序权重")
                Spacer()
                TextField("0", value: $draft.customOrder, format: .number)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 80)
            }
            HStack {
                Text("访问权重")
                Spacer()
                TextField("0", value: $draft.weight, format: .number)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 80)
            }
            TextField("并发率（如 3/1 或 500）", text: opt(\.concurrentRate))
                .textInputAutocapitalization(.never)
            TextField("备注", text: opt(\.bookSourceComment), axis: .vertical)
            TextField("变量说明", text: opt(\.variableComment), axis: .vertical)
        }
    }

    // MARK: - JS 单文件书源（Phase 9）

    /// JS 单文件书源编辑区：脚本 mainJs 编辑器 + 辅助按键条 + 「解析并校验 JS 配置」。
    /// 解析调用 `JsSourceConfig.extract`：执行脚本读取顶层 config/source，剥离规则字段并校验必备函数 / 段评 / 批量 / 登录配对。
    @ViewBuilder
    private var jsSourceSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text("JS 单文件书源脚本（mainJs）")
                    .font(.caption)
                    .foregroundStyle(theme.textSecondary)
                TextField("在此粘贴 JS 单文件书源脚本…", text: opt(\.mainJs), axis: .vertical)
                    .font(.caption.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .lineLimit(8...22)
                    .accessibilityIdentifier("sourceEditor.mainJs")
                if app.settings.keyboardAssistEnabled, !assists.isEmpty {
                    KeyboardAssistBar(assists: assists) { assist in
                        draft.mainJs = KeyboardAssistStore.insert(assist, into: draft.mainJs ?? "")
                    }
                }
            }
            Button {
                parseJsConfig()
            } label: {
                Label("解析并校验 JS 配置", systemImage: "curlybraces")
            }
            .accessibilityIdentifier("sourceEditor.parseJs")
            if let jsMessage {
                Text(jsMessage)
                    .font(.footnote)
                    .foregroundStyle(jsMessageIsError ? .red : .green)
                    .accessibilityIdentifier("sourceEditor.jsMessage")
            }
        } header: {
            Text("JS 单文件书源")
        } footer: {
            Text("脚本需顶层声明 config（兼容旧版 source）对象并包含 search / getChapters / getContent 函数；可选 explore + exploreUrl（发现）、getBookInfo（详情）、getContentBatch + config.maxBatchSize（批量正文，上限 256）、getReviewSummary + getReviewDetail + getReviewReplies（段评）、login / loginUi（登录）。解析成功后自动填充基础信息，保存前会再次校验。")
        }
    }

    private func parseJsConfig() {
        let script = (draft.mainJs ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !script.isEmpty else {
            jsMessage = "请先粘贴 JS 单文件书源脚本"
            jsMessageIsError = true
            return
        }
        do {
            var merged = try JsSourceConfig.extract(script)
            merged.enabled = draft.enabled
            merged.enabledExplore = draft.enabledExplore
            merged.customOrder = draft.customOrder
            if let comment = draft.bookSourceComment, !comment.isEmpty, (merged.bookSourceComment ?? "").isEmpty {
                merged.bookSourceComment = comment
            }
            if (merged.bookSourceGroup ?? "").isEmpty, let group = draft.bookSourceGroup, !group.isEmpty {
                merged.bookSourceGroup = group
            }
            if (merged.header ?? "").isEmpty, let header = draft.header, !header.isEmpty {
                merged.header = header
            }
            draft = merged
            jsMessage = "解析成功：\(merged.bookSourceName) · \(merged.bookSourceUrl)（必备函数与配对校验通过）"
            jsMessageIsError = false
        } catch {
            jsMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
            jsMessageIsError = true
        }
    }

    private var searchSection: some View {
        Section("搜索") {
            urlField(title: "搜索 URL", text: opt(\.searchUrl)) {
                curlTarget = .search
                showCurlSheet = true
            }
            RuleField(title: "校验关键词 checkKeyWord", text: rule(\.ruleSearch, \.checkKeyWord, empty: SearchRule()))
            RuleField(title: "列表 bookList", text: rule(\.ruleSearch, \.bookList, empty: SearchRule()))
            RuleField(title: "书名 name", text: rule(\.ruleSearch, \.name, empty: SearchRule()))
            RuleField(title: "作者 author", text: rule(\.ruleSearch, \.author, empty: SearchRule()))
            RuleField(title: "分类 kind", text: rule(\.ruleSearch, \.kind, empty: SearchRule()))
            RuleField(title: "最新章 lastChapter", text: rule(\.ruleSearch, \.lastChapter, empty: SearchRule()))
            RuleField(title: "字数 wordCount", text: rule(\.ruleSearch, \.wordCount, empty: SearchRule()))
            RuleField(title: "简介 intro", text: rule(\.ruleSearch, \.intro, empty: SearchRule()))
            RuleField(title: "封面 coverUrl", text: rule(\.ruleSearch, \.coverUrl, empty: SearchRule()))
            RuleField(title: "详情页 bookUrl", text: rule(\.ruleSearch, \.bookUrl, empty: SearchRule()))
            RuleField(title: "更新时间 updateTime", text: rule(\.ruleSearch, \.updateTime, empty: SearchRule()))
        }
    }

    private var exploreSection: some View {
        Section("发现") {
            urlField(title: "发现 URL（分类::url，多个用 && 或换行分隔）", text: opt(\.exploreUrl)) {
                curlTarget = .explore
                showCurlSheet = true
            }
            RuleField(title: "列表 bookList", text: rule(\.ruleExplore, \.bookList, empty: ExploreRule()))
            RuleField(title: "书名 name", text: rule(\.ruleExplore, \.name, empty: ExploreRule()))
            RuleField(title: "作者 author", text: rule(\.ruleExplore, \.author, empty: ExploreRule()))
            RuleField(title: "分类 kind", text: rule(\.ruleExplore, \.kind, empty: ExploreRule()))
            RuleField(title: "最新章 lastChapter", text: rule(\.ruleExplore, \.lastChapter, empty: ExploreRule()))
            RuleField(title: "字数 wordCount", text: rule(\.ruleExplore, \.wordCount, empty: ExploreRule()))
            RuleField(title: "简介 intro", text: rule(\.ruleExplore, \.intro, empty: ExploreRule()))
            RuleField(title: "封面 coverUrl", text: rule(\.ruleExplore, \.coverUrl, empty: ExploreRule()))
            RuleField(title: "详情页 bookUrl", text: rule(\.ruleExplore, \.bookUrl, empty: ExploreRule()))
            RuleField(title: "更新时间 updateTime", text: rule(\.ruleExplore, \.updateTime, empty: ExploreRule()))
            RuleField(title: "发现筛选 exploreScreen", text: opt(\.exploreScreen))
        }
    }

    private var bookInfoSection: some View {
        Section("详情") {
            RuleField(title: "预处理 init", text: rule(\.ruleBookInfo, \.initRule, empty: BookInfoRule()))
            RuleField(title: "书名 name", text: rule(\.ruleBookInfo, \.name, empty: BookInfoRule()))
            RuleField(title: "作者 author", text: rule(\.ruleBookInfo, \.author, empty: BookInfoRule()))
            RuleField(title: "分类 kind", text: rule(\.ruleBookInfo, \.kind, empty: BookInfoRule()))
            RuleField(title: "字数 wordCount", text: rule(\.ruleBookInfo, \.wordCount, empty: BookInfoRule()))
            RuleField(title: "最新章 lastChapter", text: rule(\.ruleBookInfo, \.lastChapter, empty: BookInfoRule()))
            RuleField(title: "简介 intro", text: rule(\.ruleBookInfo, \.intro, empty: BookInfoRule()))
            RuleField(title: "封面 coverUrl", text: rule(\.ruleBookInfo, \.coverUrl, empty: BookInfoRule()))
            RuleField(title: "目录页 tocUrl", text: rule(\.ruleBookInfo, \.tocUrl, empty: BookInfoRule()))
            RuleField(title: "更新时间 updateTime", text: rule(\.ruleBookInfo, \.updateTime, empty: BookInfoRule()))
            RuleField(title: "允许改名 canReName", text: rule(\.ruleBookInfo, \.canReName, empty: BookInfoRule()))
            RuleField(title: "下载地址 downloadUrls", text: rule(\.ruleBookInfo, \.downloadUrls, empty: BookInfoRule()))
        }
    }

    private var tocSection: some View {
        Section("目录") {
            RuleField(title: "更新预处理 preUpdateJs", text: rule(\.ruleToc, \.preUpdateJs, empty: TocRule()))
            RuleField(title: "列表 chapterList（- 倒序 / + 正序）", text: rule(\.ruleToc, \.chapterList, empty: TocRule()))
            RuleField(title: "章节名 chapterName", text: rule(\.ruleToc, \.chapterName, empty: TocRule()))
            RuleField(title: "章节链接 chapterUrl", text: rule(\.ruleToc, \.chapterUrl, empty: TocRule()))
            RuleField(title: "格式化 formatJs", text: rule(\.ruleToc, \.formatJs, empty: TocRule()))
            RuleField(title: "卷标识 isVolume", text: rule(\.ruleToc, \.isVolume, empty: TocRule()))
            RuleField(title: "VIP isVip", text: rule(\.ruleToc, \.isVip, empty: TocRule()))
            RuleField(title: "付费 isPay", text: rule(\.ruleToc, \.isPay, empty: TocRule()))
            RuleField(title: "更新时间 updateTime", text: rule(\.ruleToc, \.updateTime, empty: TocRule()))
            RuleField(title: "下一页 nextTocUrl", text: rule(\.ruleToc, \.nextTocUrl, empty: TocRule()))
        }
    }

    private var contentSection: some View {
        Section("正文") {
            RuleField(title: "正文 content", text: rule(\.ruleContent, \.content, empty: ContentRule()))
            RuleField(title: "子内容 subContent", text: rule(\.ruleContent, \.subContent, empty: ContentRule()))
            RuleField(title: "标题 title", text: rule(\.ruleContent, \.title, empty: ContentRule()))
            RuleField(title: "下一页 nextContentUrl", text: rule(\.ruleContent, \.nextContentUrl, empty: ContentRule()))
            RuleField(title: "webJs", text: rule(\.ruleContent, \.webJs, empty: ContentRule()))
            RuleField(title: "来源正则 sourceRegex", text: rule(\.ruleContent, \.sourceRegex, empty: ContentRule()))
            RuleField(title: "替换净化 replaceRegex", text: rule(\.ruleContent, \.replaceRegex, empty: ContentRule()))
            RuleField(title: "图片样式 imageStyle", text: rule(\.ruleContent, \.imageStyle, empty: ContentRule()))
            RuleField(title: "图片解密 imageDecode", text: rule(\.ruleContent, \.imageDecode, empty: ContentRule()))
            RuleField(title: "付费动作 payAction", text: rule(\.ruleContent, \.payAction, empty: ContentRule()))
            RuleField(title: "回调 callBackJs", text: rule(\.ruleContent, \.callBackJs, empty: ContentRule()))
            RuleField(title: "批量规则 contentBatch", text: rule(\.ruleContent, \.contentBatch, empty: ContentRule()))
            HStack {
                Text("批量上限 maxBatchSize")
                Spacer()
                TextField("0", text: maxBatchBinding)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 80)
            }
        }
    }

    private var reviewSection: some View {
        Section("段评") {
            Toggle("启用段评", isOn: Binding(
                get: { draft.ruleReview?.enabled ?? false },
                set: { newValue in
                    var rule = draft.ruleReview ?? ReviewRule()
                    rule.enabled = newValue
                    draft.ruleReview = rule
                }
            ))
            RuleField(title: "段评列表 reviewUrl", text: rule(\.ruleReview, \.reviewUrl, empty: ReviewRule()))
            RuleField(title: "内容 contentRule", text: rule(\.ruleReview, \.contentRule, empty: ReviewRule()))
            RuleField(title: "头像 avatarRule", text: rule(\.ruleReview, \.avatarRule, empty: ReviewRule()))
            RuleField(title: "时间 postTimeRule", text: rule(\.ruleReview, \.postTimeRule, empty: ReviewRule()))
            RuleField(title: "点赞 voteUpUrl", text: rule(\.ruleReview, \.voteUpUrl, empty: ReviewRule()))
            RuleField(title: "点踩 voteDownUrl", text: rule(\.ruleReview, \.voteDownUrl, empty: ReviewRule()))
            RuleField(title: "发表 postReviewUrl", text: rule(\.ruleReview, \.postReviewUrl, empty: ReviewRule()))
            RuleField(title: "删除 deleteUrl", text: rule(\.ruleReview, \.deleteUrl, empty: ReviewRule()))
            RuleField(title: "段评汇总 reviewSummaryUrl", text: rule(\.ruleReview, \.reviewSummaryUrl, empty: ReviewRule()))
            RuleField(title: "汇总列表 summaryListRule", text: rule(\.ruleReview, \.summaryListRule, empty: ReviewRule()))
            RuleField(title: "汇总计数 summaryCountRule", text: rule(\.ruleReview, \.summaryCountRule, empty: ReviewRule()))
            RuleField(title: "详情列表 detailListRule", text: rule(\.ruleReview, \.detailListRule, empty: ReviewRule()))
            RuleField(title: "详情内容 detailContentRule", text: rule(\.ruleReview, \.detailContentRule, empty: ReviewRule()))
            RuleField(title: "回复列表 replyListRule", text: rule(\.ruleReview, \.replyListRule, empty: ReviewRule()))
            RuleField(title: "回复内容 replyContentRule", text: rule(\.ruleReview, \.replyContentRule, empty: ReviewRule()))
        }
    }

    private var advancedSection: some View {
        Section("登录与高级") {
            RuleField(title: "请求头 header（JSON）", text: opt(\.header))
            RuleField(title: "登录地址 loginUrl", text: opt(\.loginUrl))
            RuleField(title: "登录 UI loginUi", text: opt(\.loginUi))
            RuleField(title: "登录校验 loginCheckJs", text: opt(\.loginCheckJs))
            RuleField(title: "封面解密 coverDecodeJs", text: opt(\.coverDecodeJs))
            RuleField(title: "JS 库 jsLib（同一书源共享）", text: opt(\.jsLib))
            if !draft.isJsSource {
                RuleField(title: "主脚本 mainJs（JS 单文件源）", text: opt(\.mainJs))
                if app.settings.keyboardAssistEnabled, !assists.isEmpty {
                    KeyboardAssistBar(assists: assists) { assist in
                        draft.jsLib = KeyboardAssistStore.insert(assist, into: draft.jsLib ?? "")
                    }
                }
            }
            Toggle("CookieJar", isOn: Binding(
                get: { draft.enabledCookieJar ?? true },
                set: { draft.enabledCookieJar = $0 }
            ))
            Toggle("事件监听 eventListener", isOn: $draft.eventListener)
            Toggle("自定义按钮 customButton", isOn: $draft.customButton)
            if !isNew {
                LabeledContent("来源 URL") {
                    Text(draft.bookSourceUrl)
                        .font(.caption.monospaced())
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
    }

    // MARK: - Field helpers

    private func urlField(title: String, text: Binding<String>, onCurl: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption)
                .foregroundStyle(theme.textSecondary)
            HStack(alignment: .top, spacing: 8) {
                TextField("https://example.com/search?q={{key}}", text: text, axis: .vertical)
                    .font(.footnote.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .lineLimit(1...5)
                Button(action: onCurl) {
                    Image(systemName: "terminal")
                        .font(.body)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("从 cURL 转换")
            }
        }
    }

    private var maxBatchBinding: Binding<String> {
        Binding(
            get: { draft.ruleContent?.maxBatchSize.map(String.init) ?? "" },
            set: { value in
                var rule = draft.ruleContent ?? ContentRule()
                rule.maxBatchSize = Int(value.trimmingCharacters(in: .whitespaces))
                draft.ruleContent = rule
            }
        )
    }

    private func opt(_ keyPath: WritableKeyPath<BookSource, String?>) -> Binding<String> {
        Binding(
            get: { draft[keyPath: keyPath] ?? "" },
            set: { draft[keyPath: keyPath] = $0.isEmpty ? nil : $0 }
        )
    }

    private func rule<T>(_ root: WritableKeyPath<BookSource, T?>, _ keyPath: WritableKeyPath<T, String?>, empty: T) -> Binding<String> {
        Binding(
            get: { draft[keyPath: root]?[keyPath: keyPath] ?? "" },
            set: { value in
                var rule = draft[keyPath: root] ?? empty
                rule[keyPath: keyPath] = value.isEmpty ? nil : value
                draft[keyPath: root] = rule
            }
        )
    }

    // MARK: - Save

    private func save() {
        let name = draft.bookSourceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = draft.bookSourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { errorMessage = "请填写书源名称"; return }
        guard !url.isEmpty else { errorMessage = "请填写书源 URL"; return }
        guard let scheme = URL(string: url)?.scheme?.lowercased(), ["http", "https"].contains(scheme) else {
            errorMessage = "书源 URL 需以 http:// 或 https:// 开头"
            return
        }
        if draft.isJsSource {
            do {
                _ = try JsSourceConfig.validate(mainJs: draft.mainJs ?? "")
            } catch {
                errorMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
                return
            }
        }
        draft.bookSourceName = name
        draft.bookSourceUrl = url
        if isNew, draft.customOrder == 0 { draft.customOrder = app.bookSources.count }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await app.saveSource(draft)
                dismiss()
            } catch {
                errorMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
            }
        }
    }
}

/// 规则输入行：小标题 + 等宽多行输入框。
private struct RuleField: View {
    @Environment(\.legadoTheme) private var theme
    let title: String
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(theme.textSecondary)
            TextField("", text: $text, axis: .vertical)
                .font(.footnote.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .lineLimit(1...6)
        }
    }
}

#Preview {
    NavigationStack {
        SourceEditorView(source: nil)
            .environment(AppEnvironment())
            .legadoTheme(.light)
    }
}
