import SwiftUI
import LegadoCore
import LegadoReader
import LegadoUI

/// 全局替换净化规则管理：启用/停用、左滑编辑/删除、新增规则。
/// 每本书的手动替换规则由阅读器「替换」面板维护，不在此列表中显示。
struct ReplaceRulesView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme
    @State private var editingRule: ReplaceRule?
    @State private var errorMessage: String?

    private var rules: [ReplaceRule] {
        app.globalReplaceRules.sorted { ($0.order, $0.id) < ($1.order, $1.id) }
    }

    var body: some View {
        List {
            if rules.isEmpty {
                ContentUnavailableView {
                    Label("还没有替换净化规则", systemImage: "wand.and.stars")
                } description: {
                    Text("点击右上角「新增」创建规则，或在阅读器「替换」面板中为当前书籍添加手动替换。")
                }
                .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(rules) { rule in
                        ruleRow(rule)
                    }
                } footer: {
                    Text("规则按排序值升序执行（同序按 id）。作用域留空表示对所有书籍生效，包含/排除匹配书名或作者。正则执行超过超时时间（默认 3000ms）会自动禁用并提示。")
                }
            }
            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("replaceRules.error")
                }
            }
        }
        .legadoManageList()
        .background(theme.background)
        .navigationTitle("替换净化")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editingRule = ReplaceRule(id: 0, name: "", pattern: "")
                } label: {
                    Label("新增规则", systemImage: "plus")
                }
                .accessibilityIdentifier("replaceRules.add")
            }
        }
        .sheet(item: $editingRule) { rule in
            ReplaceRuleEditorView(rule: rule, onSaved: { errorMessage = nil })
                .environment(app)
        }
        .task {
            await app.refreshReplaceRules()
        }
    }

    private func ruleRow(_ rule: ReplaceRule) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(rule.name.isEmpty ? "未命名规则" : rule.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                if let group = rule.group, !group.isEmpty {
                    Text(group)
                        .font(.caption2)
                        .foregroundStyle(theme.textSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(theme.textSecondary.opacity(0.12), in: Capsule())
                }
                if !rule.isEnabled {
                    Text("已停用")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
            Text("\(rule.isRegex ? "正则" : "字面量") · \(rule.pattern) → \(rule.replacement)")
                .font(.caption.monospaced())
                .foregroundStyle(theme.textSecondary)
                .lineLimit(2)
            Text(scopeSummary(rule))
                .font(.caption2)
                .foregroundStyle(theme.textSecondary)
                .lineLimit(2)
        }
        .contentShape(Rectangle())
        .onTapGesture { editingRule = rule }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("replaceRules.row.\(rule.id)")
        .legadoManageToggle(
            isOn: Binding(
                get: { rule.isEnabled },
                set: { value in setEnabled(rule, value) }
            ),
            label: "启用 \(rule.name.isEmpty ? "未命名规则" : rule.name)",
            identifier: "replaceRules.toggle.\(rule.id)"
        )
        .padding(.vertical, 2)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                delete(rule)
            } label: {
                Label("删除", systemImage: "trash")
            }
            .legadoDestructiveAction()
            .accessibilityIdentifier("replaceRules.delete.\(rule.id)")
            Button {
                editingRule = rule
            } label: {
                Label("编辑", systemImage: "pencil")
            }
            .tint(.blue)
            .accessibilityIdentifier("replaceRules.edit.\(rule.id)")
        }
    }

    private func setEnabled(_ rule: ReplaceRule, _ enabled: Bool) {
        var updated = rule
        updated.isEnabled = enabled
        Task {
            do {
                _ = try await app.saveReplaceRule(updated)
                errorMessage = nil
            } catch {
                errorMessage = "保存失败"
            }
        }
    }

    private func delete(_ rule: ReplaceRule) {
        Task {
            do {
                try await app.deleteReplaceRule(id: rule.id)
                errorMessage = nil
            } catch {
                errorMessage = "删除失败"
            }
        }
    }

    private func scopeSummary(_ rule: ReplaceRule) -> String {
        var parts: [String] = []
        var targets: [String] = []
        if rule.scopeTitle { targets.append("标题") }
        if rule.scopeContent { targets.append("正文") }
        parts.append(targets.isEmpty ? "不作用于标题/正文" : "作用：" + targets.joined(separator: "/"))
        if let scope = rule.scope, !scope.isEmpty { parts.append("包含：\(scope)") }
        if let exclude = rule.excludeScope, !exclude.isEmpty { parts.append("排除：\(exclude)") }
        parts.append("排序 \(rule.order)")
        parts.append("超时 \(rule.timeoutMillisecond)ms")
        return parts.joined(separator: " · ")
    }
}

// MARK: - Editor

/// 替换净化规则编辑表单：名称/分组/启用/排序、匹配与替换、作用范围、超时。
struct ReplaceRuleEditorView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.legadoTheme) private var theme

    private let original: ReplaceRule
    private let isNew: Bool
    private let onSaved: (() -> Void)?

    @State private var name: String
    @State private var group: String
    @State private var pattern: String
    @State private var replacement: String
    @State private var isRegex: Bool
    @State private var isEnabled: Bool
    @State private var scope: String
    @State private var excludeScope: String
    @State private var scopeTitle: Bool
    @State private var scopeContent: Bool
    @State private var timeoutText: String
    @State private var orderText: String
    @State private var errorMessage: String?
    @State private var isSaving = false

    init(rule: ReplaceRule, onSaved: (() -> Void)? = nil) {
        self.original = rule
        self.isNew = rule.id == 0
        self.onSaved = onSaved
        _name = State(initialValue: rule.name)
        _group = State(initialValue: rule.group ?? "")
        _pattern = State(initialValue: rule.pattern)
        _replacement = State(initialValue: rule.replacement)
        _isRegex = State(initialValue: rule.isRegex)
        _isEnabled = State(initialValue: rule.isEnabled)
        _scope = State(initialValue: rule.scope ?? "")
        _excludeScope = State(initialValue: rule.excludeScope ?? "")
        _scopeTitle = State(initialValue: rule.scopeTitle)
        _scopeContent = State(initialValue: rule.scopeContent)
        _timeoutText = State(initialValue: String(rule.timeoutMillisecond))
        _orderText = State(initialValue: String(rule.order))
    }

    var body: some View {
        NavigationStack {
            Form {
                basicSection
                replaceSection
                scopeSection
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("replaceRule.error")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(theme.background)
            .navigationTitle(isNew ? "新增替换规则" : "编辑替换规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("取消")
                    .accessibilityIdentifier("replaceRule.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        save()
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .accessibilityLabel("保存")
                    .disabled(isSaving)
                    .accessibilityIdentifier("replaceRule.save")
                }
            }
        }
    }

    private var basicSection: some View {
        Section("基本信息") {
            TextField("规则名称", text: $name)
                .accessibilityIdentifier("replaceRule.name")
            TextField("分组（可选）", text: $group)
                .accessibilityIdentifier("replaceRule.group")
            Toggle("启用", isOn: $isEnabled)
                .accessibilityIdentifier("replaceRule.enabled")
            HStack {
                Text("执行排序")
                Spacer()
                TextField("0", text: $orderText)
                    .keyboardType(.numbersAndPunctuation)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 80)
                    .accessibilityIdentifier("replaceRule.order")
            }
            HStack {
                Text("超时（毫秒）")
                Spacer()
                TextField("3000", text: $timeoutText)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 90)
                    .accessibilityIdentifier("replaceRule.timeout")
            }
        }
    }

    private var replaceSection: some View {
        Section {
            TextField("匹配内容 / 正则表达式", text: $pattern, axis: .vertical)
                .font(.footnote.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("replaceRule.pattern")
            TextField("替换为（正则支持 $1 反向引用，留空表示删除）", text: $replacement, axis: .vertical)
                .font(.footnote.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("replaceRule.replacement")
            Toggle("使用正则表达式", isOn: $isRegex)
                .accessibilityIdentifier("replaceRule.regex")
        } header: {
            Text("替换内容")
        } footer: {
            Text("关闭正则时按字面量全量替换；执行顺序由「执行排序」决定，数值小的先执行。")
        }
    }

    private var scopeSection: some View {
        Section {
            TextField("包含书名或作者（留空表示不限）", text: $scope)
                .textInputAutocapitalization(.never)
                .accessibilityIdentifier("replaceRule.scope")
            TextField("排除书名或作者（可选）", text: $excludeScope)
                .textInputAutocapitalization(.never)
                .accessibilityIdentifier("replaceRule.excludeScope")
            Toggle("作用于标题", isOn: $scopeTitle)
                .accessibilityIdentifier("replaceRule.scopeTitle")
            Toggle("作用于正文", isOn: $scopeContent)
                .accessibilityIdentifier("replaceRule.scopeContent")
        } header: {
            Text("作用范围")
        } footer: {
            Text("作用域包含匹配本书书名或作者时规则才生效；排除匹配命中时跳过该规则。")
        }
    }

    private func save() {
        if let message = ReplaceRuleEngine.validationError(pattern: pattern, isRegex: isRegex) {
            errorMessage = message
            return
        }
        let timeout = Int64(timeoutText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 3000
        guard timeout > 0 else {
            errorMessage = "超时时间需大于 0 毫秒"
            return
        }
        let order = Int(orderText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        var rule = original
        rule.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        rule.group = normalizedOptional(group)
        rule.pattern = pattern
        rule.replacement = replacement
        rule.isRegex = isRegex
        rule.isEnabled = isEnabled
        rule.scope = normalizedOptional(scope)
        rule.excludeScope = normalizedOptional(excludeScope)
        rule.scopeTitle = scopeTitle
        rule.scopeContent = scopeContent
        rule.timeoutMillisecond = timeout
        rule.order = order
        errorMessage = nil
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                _ = try await app.saveReplaceRule(rule)
                onSaved?()
                dismiss()
            } catch {
                errorMessage = "保存失败"
            }
        }
    }

    private func normalizedOptional(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
