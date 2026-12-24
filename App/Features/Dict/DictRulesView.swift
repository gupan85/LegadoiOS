import SwiftUI
import LegadoCore
import LegadoRuleEngine
import LegadoUI

/// 字典规则管理（`DictRule`）：启用开关、排序、增删改、导入内置词典、导出与进入「选词查词」。
struct DictRulesView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme

    @State private var editingRule: DictRule?
    @State private var showLookup = false
    @State private var pendingDelete: DictRule?
    @State private var statusMessage: String?
    @State private var alertMessage: String?
    @State private var isWorking = false
    @State private var deleteAnchorPoint: CGPoint?
    @State private var rowAnchorCache = AnchoredPopoverRowCache()

    var body: some View {
        GeometryReader { geometry in
            dictRuleList(geometry: geometry)
        }
        .coordinateSpace(name: "dictRules")
    }

    private func dictRuleList(geometry: GeometryProxy) -> some View {
        let placement = AnchoredPopoverPlacement(midPoint: deleteAnchorPoint, in: geometry.size)
        return List {
            if let statusMessage {
                Section {
                    Text(statusMessage)
                        .font(.footnote)
                        .foregroundStyle(theme.textSecondary)
                        .accessibilityIdentifier("dictRules.status")
                }
            }
            if app.dictRules.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("还没有字典规则", systemImage: "character.book.closed")
                    } description: {
                        Text("字典规则由「查词 URL 规则（urlRule）」与「展示规则（showRule）」组成，用于选词查词。可以导入内置示例词典或自行新建。")
                    } actions: {
                        Button("导入内置示例词典") { Task { await importBundled() } }
                            .buttonStyle(.borderedProminent)
                            .tint(theme.accent)
                            .accessibilityIdentifier("dictRules.empty.importBundled")
                        Button("新建词典规则") { editingRule = DictRule(id: 0, name: "", urlRule: "", showRule: "", enabled: true, sortNumber: 0) }
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            } else {
                Section {
                    ForEach(app.dictRules) { rule in
                        ruleRow(rule)
                            .anchoredPopoverRow("\(rule.id)", in: "dictRules", cache: rowAnchorCache)
                    }
                } header: {
                    Text("共 \(app.dictRules.count) 本词典")
                } footer: {
                    Text("排序值小的词典排在前面。urlRule 支持 {{key}} 占位、@js: 与 ,{...} URL 选项；showRule 支持 CSS / XPath / JSONPath / @js:。查词时只使用启用的词典。")
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(theme.background)
        .navigationTitle("字典规则")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showLookup) {
            DictLookupView()
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showLookup = true
                } label: {
                    Label("选词查词", systemImage: "character.cursor.ibeam")
                }
                .accessibilityIdentifier("dictRules.lookup")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editingRule = DictRule(id: 0, name: "", urlRule: "", showRule: "", enabled: true, sortNumber: 0)
                } label: {
                    Label("新增词典", systemImage: "plus")
                }
                .accessibilityIdentifier("dictRules.add")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        Task { await importBundled() }
                    } label: {
                        Label("导入内置示例词典", systemImage: "shippingbox")
                    }
                    if !app.dictRules.isEmpty, let text = try? app.exportDictRulesText(app.dictRules) {
                        ShareLink(item: text) {
                            Label("导出全部词典（\(app.dictRules.count)）", systemImage: "square.and.arrow.up")
                        }
                    }
                } label: {
                    if isWorking { ProgressView() } else { Label("更多", systemImage: "ellipsis.circle") }
                }
            }
        }
        .sheet(item: $editingRule) { rule in
            DictRuleEditorView(rule: rule)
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
                    title: "删除词典规则",
                    subject: rule.name,
                    message: "删除后该词典不再出现在选词查词中。",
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
            await app.refreshDictRules()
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

    private func ruleRow(_ rule: DictRule) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(rule.name.isEmpty ? "未命名词典" : rule.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.textPrimary)
                    LegadoTag("排序 \(rule.sortNumber)")
                    if !rule.enabled {
                        LegadoTag("已停用")
                    }
                }
                Text(rule.urlRule)
                    .font(.caption.monospaced())
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(2)
                Text("showRule：\(rule.showRule.isEmpty ? "（整页）" : rule.showRule)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(2)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                editingRule = rule
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("dictRules.row.\(rule.id)")
            Spacer(minLength: 0)
            Toggle("启用", isOn: Binding(
                get: { app.dictRules.first { $0.id == rule.id }?.enabled ?? rule.enabled },
                set: { value in Task { await setEnabled(rule, value) } }
            ))
            .labelsHidden()
            .tint(theme.accent)
            .accessibilityLabel("启用 \(rule.name)")
            .accessibilityIdentifier("dictRules.toggle.\(rule.id)")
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
                UIPasteboard.general.string = rule.urlRule
            } label: {
                Label("复制 URL 规则", systemImage: "doc.on.doc")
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

    private func setEnabled(_ rule: DictRule, _ enabled: Bool) async {
        var updated = rule
        updated.enabled = enabled
        do {
            _ = try await app.saveDictRule(updated)
        } catch {
            alertMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
        }
    }

    private func delete(_ rule: DictRule) async {
        pendingDelete = nil
        do {
            try await app.deleteDictRule(id: rule.id)
            statusMessage = "已删除词典「\(rule.name)」"
        } catch {
            alertMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
        }
    }

    private func importBundled() async {
        isWorking = true
        defer { isWorking = false }
        do {
            let count = try await app.importBundledDictRules()
            statusMessage = "已导入内置示例词典 \(count) 本"
        } catch {
            alertMessage = "导入失败：\((error as? LegadoError)?.userMessage ?? error.localizedDescription)"
        }
    }
}

// MARK: - Editor

/// 词典规则编辑：名称、查词 URL 规则、展示规则、启用、排序，并内置「测试示例」查词。
struct DictRuleEditorView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.legadoTheme) private var theme

    @State private var draft: DictRule
    private let isNew: Bool
    @State private var sortText: String
    @State private var errorMessage: String?
    @State private var isSaving = false
    @State private var testKey = ""
    @State private var testResult: DictLookupResult?
    @State private var testError: String?
    @State private var isTesting = false

    init(rule: DictRule) {
        _draft = State(initialValue: rule)
        isNew = rule.id == 0
        _sortText = State(initialValue: String(rule.sortNumber))
        _testKey = State(initialValue: "测试")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("基础") {
                    TextField("词典名称", text: $draft.name)
                        .accessibilityIdentifier("dictRuleEditor.name")
                    Toggle("启用", isOn: $draft.enabled)
                        .accessibilityIdentifier("dictRuleEditor.enabled")
                    HStack {
                        Text("排序 sortNumber")
                        Spacer()
                        TextField("0", text: $sortText)
                            .keyboardType(.numbersAndPunctuation)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 80)
                            .accessibilityIdentifier("dictRuleEditor.sort")
                    }
                }
                Section {
                    TextField("https://dict.example.com/?wd={{key}}", text: $draft.urlRule, axis: .vertical)
                        .font(.footnote.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .lineLimit(2...5)
                        .accessibilityIdentifier("dictRuleEditor.urlRule")
                    TextField("例如 class.entry@text / @js:… / $.data.meanings[*]", text: $draft.showRule, axis: .vertical)
                        .font(.footnote.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .lineLimit(2...6)
                        .accessibilityIdentifier("dictRuleEditor.showRule")
                } header: {
                    Text("查词规则")
                } footer: {
                    Text("urlRule 中 {{key}} 会替换为查词内容（也支持 @js: 与 ,{method,headers,body} 选项）；showRule 用于从响应中提取展示内容，留空显示整页正文。")
                }
                Section("测试示例") {
                    TextField("示例词", text: $testKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("dictRuleEditor.testKey")
                    Button {
                        Task { await testLookup() }
                    } label: {
                        HStack {
                            Label("查词测试（使用当前未保存内容）", systemImage: "play.fill")
                            if isTesting { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(isTesting || testKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("dictRuleEditor.test")
                    if let testError {
                        Text(testError)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("dictRuleEditor.testError")
                    }
                    if let testResult {
                        Text(testResult.text.isEmpty ? "（词典返回空内容）" : testResult.text)
                            .font(.footnote)
                            .foregroundStyle(theme.textPrimary)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("dictRuleEditor.testResult")
                        Text("\(testResult.requestURL) · \(testResult.durationMilliseconds) ms")
                            .font(.caption2.monospaced())
                            .foregroundStyle(theme.textSecondary)
                            .lineLimit(2)
                    }
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("dictRuleEditor.error")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(theme.background)
            .navigationTitle(isNew ? "新建词典" : "编辑词典")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .accessibilityIdentifier("dictRuleEditor.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(isSaving)
                        .accessibilityIdentifier("dictRuleEditor.save")
                }
            }
        }
    }

    private func testLookup() async {
        isTesting = true
        testError = nil
        testResult = nil
        defer { isTesting = false }
        var probe = draft
        probe.enabled = true
        do {
            testResult = try await app.lookupDict(rule: probe, key: testKey)
        } catch {
            testError = (error as? LegadoError)?.userMessage ?? error.localizedDescription
        }
    }

    private func save() {
        draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.sortNumber = Int(sortText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? draft.sortNumber
        guard !draft.name.isEmpty else { errorMessage = "请填写词典名称"; return }
        guard !draft.urlRule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { errorMessage = "请填写查词 URL 规则"; return }
        errorMessage = nil
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                _ = try await app.saveDictRule(draft)
                dismiss()
            } catch {
                errorMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
            }
        }
    }
}

// MARK: - Lookup

/// 选词查词页：选择启用的词典规则，输入/粘贴选中的词，展示命中的词条结果。
struct DictLookupView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme

    @State private var selectedRuleID: Int64?
    @State private var key = ""
    @State private var result: DictLookupResult?
    @State private var errorMessage: String?
    @State private var isLooking = false

    private var enabledRules: [DictRule] {
        app.dictRules.filter(\.enabled)
    }

    private var selectedRule: DictRule? {
        enabledRules.first { $0.id == selectedRuleID } ?? enabledRules.first
    }

    var body: some View {
        List {
            if enabledRules.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("没有启用的词典", systemImage: "character.book.closed")
                    } description: {
                        Text("请先在「字典规则」中导入或新建词典，并保持启用状态。")
                    }
                    .listRowBackground(Color.clear)
                }
            } else {
                Section {
                    Picker("词典", selection: Binding(
                        get: { selectedRuleID ?? enabledRules.first?.id },
                        set: { selectedRuleID = $0 }
                    )) {
                        ForEach(enabledRules) { rule in
                            Text(rule.name.isEmpty ? "未命名词典" : rule.name).tag(Optional(rule.id))
                        }
                    }
                    .accessibilityIdentifier("dictLookup.rule")
                } header: {
                    Text("选择词典")
                } footer: {
                    if let rule = selectedRule {
                        Text("\(rule.urlRule)\nshowRule：\(rule.showRule.isEmpty ? "（整页）" : rule.showRule)")
                            .font(.caption2.monospaced())
                    }
                }
                Section("选词") {
                    TextField("输入或粘贴要查的词（例：测试）", text: $key, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .lineLimit(1...3)
                        .accessibilityIdentifier("dictLookup.key")
                    Button {
                        Task { await lookup() }
                    } label: {
                        HStack {
                            Label("查词", systemImage: "magnifyingglass")
                            if isLooking { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(isLooking || key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selectedRule == nil)
                    .accessibilityIdentifier("dictLookup.search")
                }
            }
            if isLooking {
                Section {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在查词：\(key.trimmingCharacters(in: .whitespacesAndNewlines))")
                            .font(.footnote)
                            .foregroundStyle(theme.textSecondary)
                    }
                }
            }
            if let errorMessage {
                Section("查词失败") {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("dictLookup.error")
                }
            }
            if let result {
                Section {
                    if result.text.isEmpty {
                        Text("（词典返回空内容）")
                            .font(.footnote)
                            .foregroundStyle(theme.textSecondary)
                            .accessibilityIdentifier("dictLookup.result")
                    } else {
                        Text(result.text)
                            .font(.body)
                            .lineSpacing(4)
                            .foregroundStyle(theme.textPrimary)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("dictLookup.result")
                    }
                } header: {
                    Text("「\(result.key)」· \(result.ruleName) · \(result.durationMilliseconds) ms")
                }
                if !result.html.isEmpty, result.html != result.text {
                    Section("原始 HTML（截断）") {
                        Text(String(result.html.prefix(1500)))
                            .font(.caption.monospaced())
                            .foregroundStyle(theme.textSecondary)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(theme.background)
        .navigationTitle("选词查词")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await app.refreshDictRules()
            if selectedRuleID == nil { selectedRuleID = enabledRules.first?.id }
        }
    }

    private func lookup() async {
        guard let rule = selectedRule else {
            errorMessage = "没有启用的词典"
            return
        }
        isLooking = true
        errorMessage = nil
        result = nil
        defer { isLooking = false }
        do {
            result = try await app.lookupDict(rule: rule, key: key)
        } catch is CancellationError {
            return
        } catch {
            errorMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
        }
    }
}

#Preview {
    NavigationStack {
        DictRulesView()
            .environment(AppEnvironment())
            .legadoTheme(.light)
    }
}
