import SwiftUI
import LegadoCore
import LegadoReader
import LegadoUI

/// TXT 目录规则管理（`TxtTocRule`）：启用、排序、增删改、载入内置规则，以及「分章验证」页。
struct TxtTocRulesView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme

    @State private var editingRule: TxtTocRule?
    @State private var pendingDelete: TxtTocRule?
    @State private var showVerify = false
    @State private var statusMessage: String?
    @State private var alertMessage: String?
    @State private var isWorking = false
    @State private var deleteAnchorPoint: CGPoint?
    @State private var rowAnchorCache = AnchoredPopoverRowCache()

    var body: some View {
        GeometryReader { geometry in
            txtRuleList(geometry: geometry)
        }
        .coordinateSpace(name: "txtRules")
    }

    private func txtRuleList(geometry: GeometryProxy) -> some View {
        let placement = AnchoredPopoverPlacement(midPoint: deleteAnchorPoint, in: geometry.size)
        return List {
            Section {
                Button {
                    showVerify = true
                } label: {
                    Label("分章验证（样本文本）", systemImage: "checklist")
                }
                .accessibilityIdentifier("txtRules.verify")
            } footer: {
                Text("导入 TXT 时使用数据库中的规则（停用项跳过）；数据库中没有任何规则时回退到 App 内置默认规则。")
            }
            if let statusMessage {
                Section {
                    Text(statusMessage)
                        .font(.footnote)
                        .foregroundStyle(theme.textSecondary)
                        .accessibilityIdentifier("txtRules.status")
                }
            }
            if app.txtTocRules.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("还没有自定义 TXT 目录规则", systemImage: "text.alignleft")
                    } description: {
                        Text("当前导入 TXT 使用内置默认目录规则（匹配「第 X 章」等常见标题）。可以载入内置规则后编辑，或新建自己的正则规则。")
                    } actions: {
                        Button("载入内置规则") { Task { await importBundled() } }
                            .buttonStyle(.borderedProminent)
                            .tint(theme.accent)
                            .accessibilityIdentifier("txtRules.empty.importBundled")
                        Button("新建规则") { editingRule = newRule() }
                            .accessibilityIdentifier("txtRules.empty.add")
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            } else {
                Section {
                    ForEach(app.txtTocRules) { rule in
                        ruleRow(rule)
                            .anchoredPopoverRow("\(rule.id)", in: "txtRules", cache: rowAnchorCache)
                    }
                } header: {
                    Text("共 \(app.txtTocRules.count) 条规则（启用 \(app.txtTocRules.filter(\.enable).count) 条）")
                } footer: {
                    Text("正则按「序号」升序尝试；匹配整行（或从行首匹配到行尾附近）且行长度 2–50 的行视为章节标题。规则编辑页可对示例标题测试命中。")
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(theme.background)
        .navigationTitle("TXT 目录规则")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showVerify) {
            TxtRuleVerifyView()
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editingRule = newRule()
                } label: {
                    Label("新增规则", systemImage: "plus")
                }
                .accessibilityIdentifier("txtRules.add")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        Task { await importBundled() }
                    } label: {
                        Label("载入内置规则", systemImage: "shippingbox")
                    }
                } label: {
                    if isWorking { ProgressView() } else { Label("更多", systemImage: "ellipsis.circle") }
                }
            }
        }
        .sheet(item: $editingRule) { rule in
            TxtTocRuleEditorView(rule: rule)
                .environment(app)
        }
        .alert("提示", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
        .popover(
            isPresented: deletePresented,
            attachmentAnchor: placement.anchor,
            arrowEdge: placement.arrowEdge
        ) {
            if let rule = pendingDelete {
                AnchoredConfirmPopover(
                    title: "删除 TXT 目录规则",
                    subject: rule.name,
                    message: "删除后该规则不再参与 TXT 分章。",
                    confirmTitle: "删除「\(rule.name)」",
                    onCancel: { dismissDelete() },
                    onConfirm: {
                        let deleting = rule
                        dismissDelete()
                        Task { await delete(deleting) }
                    }
                )
                .presentationCompactAdaptation(.popover)
            }
        }
        .task {
            await app.refreshTxtTocRules()
        }
    }

    private var deletePresented: Binding<Bool> {
        Binding(
            get: { pendingDelete != nil },
            set: { isPresented in if !isPresented { dismissDelete() } }
        )
    }

    private func dismissDelete() {
        pendingDelete = nil
        deleteAnchorPoint = nil
    }

    private func newRule() -> TxtTocRule {
        let nextSerial = (app.txtTocRules.map(\.serialNumber).max() ?? -1) + 1
        return TxtTocRule(id: 0, name: "", rule: "", example: "", enable: true, serialNumber: nextSerial)
    }

    private func ruleRow(_ rule: TxtTocRule) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("#\(rule.serialNumber)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(theme.textSecondary)
                    Text(rule.name.isEmpty ? "未命名规则" : rule.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.textPrimary)
                    if !rule.enable {
                        LegadoTag("已停用")
                    }
                }
                Text(rule.rule.isEmpty ? "（空规则）" : rule.rule)
                    .font(.caption.monospaced())
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(2)
                if let example = rule.example, !example.isEmpty {
                    Text("示例：\(example.replacingOccurrences(of: "\n", with: " / "))")
                        .font(.caption2)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                editingRule = rule
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("txtRules.row.\(rule.id)")
            Spacer(minLength: 0)
            Toggle("启用", isOn: Binding(
                get: { app.txtTocRules.first { $0.id == rule.id }?.enable ?? rule.enable },
                set: { value in Task { await setEnabled(rule, value) } }
            ))
            .labelsHidden()
            .tint(theme.accent)
            .accessibilityLabel("启用 \(rule.name)")
            .accessibilityIdentifier("txtRules.toggle.\(rule.id)")
        }
        .padding(.vertical, 2)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                deleteAnchorPoint = rowAnchorCache["\(rule.id)"]
                pendingDelete = rule
            } label: {
                Label("删除", systemImage: "trash")
            }
            Button {
                editingRule = rule
            } label: {
                Label("编辑", systemImage: "pencil")
            }
            .tint(.blue)
        }
        .contextMenu {
            Button {
                editingRule = rule
            } label: {
                Label("编辑", systemImage: "pencil")
            }
            Button {
                UIPasteboard.general.string = rule.rule
            } label: {
                Label("复制正则", systemImage: "doc.on.doc")
            }
            Divider()
            Button(role: .destructive) {
                deleteAnchorPoint = rowAnchorCache["\(rule.id)"]
                pendingDelete = rule
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    private func setEnabled(_ rule: TxtTocRule, _ enabled: Bool) async {
        var updated = rule
        updated.enable = enabled
        do {
            _ = try await app.saveTxtTocRule(updated)
        } catch {
            alertMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
        }
    }

    private func delete(_ rule: TxtTocRule) async {
        pendingDelete = nil
        do {
            try await app.deleteTxtTocRule(id: rule.id)
            statusMessage = "已删除规则「\(rule.name)」"
        } catch {
            alertMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
        }
    }

    private func importBundled() async {
        isWorking = true
        defer { isWorking = false }
        do {
            let count = try await app.importBundledTxtTocRules()
            statusMessage = "已载入内置规则 \(count) 条（可在列表中编辑、停用或删除）"
        } catch {
            alertMessage = "载入失败：\((error as? LegadoError)?.userMessage ?? error.localizedDescription)"
        }
    }
}

// MARK: - Editor

/// TXT 目录规则编辑：名称、正则、示例标题、启用、序号、替换处理（预留）与示例命中测试。
struct TxtTocRuleEditorView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.legadoTheme) private var theme

    @State private var draft: TxtTocRule
    private let isNew: Bool
    @State private var serialText: String
    @State private var example: String
    @State private var testResult: Bool?
    @State private var errorMessage: String?
    @State private var isSaving = false

    init(rule: TxtTocRule) {
        _draft = State(initialValue: rule)
        isNew = rule.id == 0
        _serialText = State(initialValue: String(rule.serialNumber))
        _example = State(initialValue: rule.example ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("规则") {
                    TextField("规则名称", text: $draft.name)
                        .accessibilityIdentifier("txtRuleEditor.name")
                    VStack(alignment: .leading, spacing: 4) {
                        Text("章节标题正则（rule）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("^第[一二三四五六七八九十]+章\\s+.*$", text: $draft.rule, axis: .vertical)
                            .font(.footnote.monospaced())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .lineLimit(2...6)
                            .accessibilityIdentifier("txtRuleEditor.rule")
                    }
                    Toggle("启用", isOn: $draft.enable)
                        .accessibilityIdentifier("txtRuleEditor.enable")
                    HStack {
                        Text("序号 serialNumber")
                        Spacer()
                        TextField("0", text: $serialText)
                            .keyboardType(.numbersAndPunctuation)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 70)
                            .accessibilityIdentifier("txtRuleEditor.serial")
                    }
                }
                Section("示例与命中测试") {
                    TextField("示例标题行（可多行，仅取第一行非空行测试）", text: $example, axis: .vertical)
                        .font(.footnote.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .lineLimit(1...4)
                        .accessibilityIdentifier("txtRuleEditor.example")
                    Button {
                        testExample()
                    } label: {
                        Label("测试示例", systemImage: "checkmark.circle")
                    }
                    .accessibilityIdentifier("txtRuleEditor.test")
                    if let testResult {
                        Label(
                            testResult ? "命中：该行会被识别为章节标题" : "未命中：该行不会被识别为章节标题",
                            systemImage: testResult ? "checkmark.seal.fill" : "xmark.seal"
                        )
                        .font(.footnote)
                        .foregroundStyle(testResult ? theme.accent : .red)
                        .accessibilityIdentifier("txtRuleEditor.testResult")
                    }
                }
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("命中后的二次处理 replacement（预留 JS，当前未执行）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("留空表示不处理", text: $draft.replacement, axis: .vertical)
                            .font(.footnote.monospaced())
                            .lineLimit(1...4)
                            .accessibilityIdentifier("txtRuleEditor.replacement")
                    }
                } header: {
                    Text("高级")
                } footer: {
                    Text("TXT 分章仅使用启用规则的正则匹配章节标题；replacement 字段按 Android 兼容保留，当前版本不执行。")
                }
                Section("说明") {
                    Text("正则按整行匹配判定：match 覆盖整行，或从行首开始且结束位置在行尾 1 个字符以内即视为标题。样本文本分章可在「分章验证」页统一测试。")
                        .font(.footnote)
                        .foregroundStyle(theme.textSecondary)
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("txtRuleEditor.error")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(theme.background)
            .navigationTitle(isNew ? "新建 TXT 目录规则" : "编辑 TXT 目录规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .accessibilityIdentifier("txtRuleEditor.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(isSaving)
                        .accessibilityIdentifier("txtRuleEditor.save")
                }
            }
        }
    }

    private func testExample() {
        if let error = TxtBookParser.validateRulePattern(draft.rule) {
            errorMessage = error
            testResult = nil
            return
        }
        errorMessage = nil
        testResult = AppEnvironment.txtRuleMatchesExample(draft, example: example)
    }

    private func save() {
        draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.rule = draft.rule.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.example = example.trimmingCharacters(in: .whitespacesAndNewlines)
        let serial = Int(serialText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? draft.serialNumber
        draft.serialNumber = serial
        guard !draft.name.isEmpty else { errorMessage = "请填写规则名称"; return }
        if let error = TxtBookParser.validateRulePattern(draft.rule) {
            errorMessage = error
            return
        }
        errorMessage = nil
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                _ = try await app.saveTxtTocRule(draft)
                dismiss()
            } catch {
                errorMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
            }
        }
    }
}

// MARK: - Verify

/// 分章验证页：对样本文本按当前生效规则分章，展示命中标题与各章预览。
struct TxtRuleVerifyView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme

    static let defaultSampleText = """
    书名：样书
    作者：测试作者

    第一章 晨间随笔
    清晨的薄雾还没有散去，青石铺成的长街上已经传来零星的脚步声。

    第二章 夜读札记
    灯火次第亮起的时候，长街才真正热闹起来。

    第三章 开源速览
    周末整理了几条笔记，顺手写下了这段文字。

    尾声
    故事到这里就结束了。
    """

    @State private var sampleText = TxtRuleVerifyView.defaultSampleText
    @State private var verification: TxtRuleVerification?
    @State private var isVerifying = false
    @State private var rules: [TxtTocRule] = []

    var body: some View {
        List {
            Section {
                TextEditor(text: $sampleText)
                    .font(.footnote.monospaced())
                    .frame(minHeight: 190)
                    .scrollContentBackground(.hidden)
                    .accessibilityIdentifier("txtVerify.sample")
                HStack(spacing: 10) {
                    Button {
                        Task { await runVerify() }
                    } label: {
                        HStack {
                            Label(isVerifying ? "验证中…" : "开始分章验证", systemImage: "play.fill")
                            if isVerifying { Spacer(); ProgressView() }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(theme.accent)
                    .disabled(isVerifying || sampleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("txtVerify.run")
                    Button("恢复示例") {
                        sampleText = Self.defaultSampleText
                        verification = nil
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("txtVerify.reset")
                }
            } header: {
                Text("样本文本")
            } footer: {
                Text("验证使用「当前生效规则」：数据库中存在规则时使用数据库规则（含停用项按启用过滤），否则使用内置默认规则。与导入 TXT 时的分章逻辑一致。")
            }
            if let verification {
                Section("分章结果") {
                    Text("生效规则 \(verification.enabledRuleCount) 条（\(verification.usingBundledDefaults ? "内置默认" : "数据库规则")）· 命中标题 \(verification.headings.count) 行 · 分章 \(verification.chapters.count) 章")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(theme.textPrimary)
                        .accessibilityIdentifier("txtVerify.summary")
                    if verification.headings.isEmpty {
                        Text("样本文本中没有行命中任何启用规则。")
                            .font(.caption)
                            .foregroundStyle(theme.textSecondary)
                    } else {
                        ForEach(Array(verification.headings.enumerated()), id: \.offset) { index, line in
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: "textformat.size")
                                    .font(.caption)
                                    .foregroundStyle(theme.accent)
                                Text("\(index + 1). \(line)")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(theme.textPrimary)
                                    .accessibilityIdentifier("txtVerify.heading.\(index)")
                            }
                        }
                    }
                }
                Section("章节预览") {
                    ForEach(verification.chapters) { chapter in
                        HStack {
                            Text("\(chapter.index + 1). \(chapter.title)")
                                .font(.footnote)
                                .foregroundStyle(theme.textPrimary)
                                .lineLimit(1)
                            Spacer()
                            Text("\(chapter.length) 字")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(theme.textSecondary)
                        }
                        .accessibilityIdentifier("txtVerify.chapter.\(chapter.index)")
                    }
                }
            }
            Section("当前生效规则") {
                if rules.isEmpty {
                    Text("（内置默认规则，未载入数据库）")
                        .font(.caption)
                        .foregroundStyle(theme.textSecondary)
                } else {
                    ForEach(rules) { rule in
                        HStack(spacing: 6) {
                            Text("#\(rule.serialNumber)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(theme.textSecondary)
                            Text(rule.name.isEmpty ? "未命名规则" : rule.name)
                                .font(.caption)
                                .foregroundStyle(rule.enable ? theme.textPrimary : theme.textSecondary)
                            Spacer()
                            if !rule.enable {
                                Text("已停用")
                                    .font(.caption2)
                                    .foregroundStyle(theme.textSecondary)
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(theme.background)
        .navigationTitle("TXT 分章验证")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            rules = await app.effectiveTxtTocRules().rules
        }
    }

    private func runVerify() async {
        isVerifying = true
        defer { isVerifying = false }
        let result = await app.verifyTxtTocRules(sampleText: sampleText)
        verification = result
        rules = await app.effectiveTxtTocRules().rules
    }
}

#Preview {
    NavigationStack {
        TxtTocRulesView()
            .environment(AppEnvironment())
            .legadoTheme(.light)
    }
}
