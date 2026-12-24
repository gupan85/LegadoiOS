import SwiftUI
import LegadoCore
import LegadoReader
import LegadoUI

/// 全局自动高亮规则管理：启用/停用、左滑编辑/删除、新增规则；按分组筛选与分组展示（Phase 9）。
struct HighlightRulesView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme
    @State private var editingRule: HighlightRule?
    @State private var errorMessage: String?
    /// 分组筛选：nil = 全部；空串 = 未分组；其余为分组名。
    @State private var groupFilter: String?

    @ScaledMetric(relativeTo: .footnote) private var chipsTopSpacing: CGFloat = 12
    @ScaledMetric(relativeTo: .footnote) private var chipsBottomSpacing: CGFloat = 12

    private var rules: [HighlightRule] { app.globalHighlightRules }

    /// 规则中出现的分组（按规则顺序去重）。
    private var groups: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for rule in rules {
            let group = (rule.group ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !group.isEmpty, seen.insert(group).inserted else { continue }
            result.append(group)
        }
        return result
    }

    private var ungroupedRules: [HighlightRule] {
        rules.filter { ($0.group ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private var filteredRules: [HighlightRule] {
        guard let groupFilter else { return rules }
        return rules.filter { ($0.group ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == groupFilter }
    }

    /// 分组展示时的段落：有分组时每组一段 + 未分组段；无分组时单段。
    private var ruleSections: [(title: String?, rules: [HighlightRule])] {
        if let groupFilter {
            let title = groupFilter.isEmpty ? "未分组" : groupFilter
            return [(title, filteredRules)]
        }
        if groups.isEmpty { return [(nil, rules)] }
        var sections: [(title: String?, rules: [HighlightRule])] = groups.map { group in
            (group, rules.filter { ($0.group ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == group })
        }
        if !ungroupedRules.isEmpty {
            sections.append(("未分组", ungroupedRules))
        }
        return sections
    }

    var body: some View {
        VStack(spacing: 0) {
            if !groups.isEmpty {
                groupChips
                    .padding(.top, chipsTopSpacing)
                    .padding(.bottom, chipsBottomSpacing)
            }
            ruleList
        }
        .background(theme.background)
    }

    private var ruleList: some View {
        List {
            if rules.isEmpty {
                ContentUnavailableView {
                    Label("还没有高亮规则", systemImage: "highlighter")
                } description: {
                    Text("点击右上角「新增」创建规则，阅读时匹配标题/正文的文本会自动高亮。")
                }
                .listRowBackground(Color.clear)
                .accessibilityIdentifier("highlightRules.empty")
            } else {
                if filteredRules.isEmpty {
                    ContentUnavailableView {
                        Label("该分组没有规则", systemImage: "highlighter")
                    } description: {
                        Text("切换到「全部」查看其它分组，或在规则编辑中修改分组。")
                    }
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("highlightRules.groupEmpty")
                } else {
                    ForEach(Array(ruleSections.enumerated()), id: \.offset) { _, section in
                        Section {
                            ForEach(section.rules) { rule in
                                ruleRow(rule)
                            }
                        } header: {
                            if let title = section.title {
                                HStack(spacing: 6) {
                                    Text(title)
                                    Text("\(section.rules.count)")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(theme.textSecondary)
                                }
                                .accessibilityIdentifier("highlightRules.section.\(title)")
                            }
                        } footer: {
                            if section.title == nil {
                                Text("规则按排序值升序执行（同序按 id），后执行的样式覆盖先执行的非零属性。作用域留空表示对所有书籍生效，填写书名或作者片段表示仅匹配的书籍。超时默认 3000ms，超时自动禁用并提示。")
                            }
                        }
                    }
                }
            }
            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("highlightRules.error")
                }
            }
        }
        .listStyle(.insetGrouped)
        .contentMargins(.top, 0, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .navigationTitle("高亮规则")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editingRule = HighlightRule(id: 0, name: "", pattern: "", isRegex: false, group: groupFilter?.isEmpty == false ? groupFilter : nil)
                } label: {
                    Label("新增规则", systemImage: "plus")
                }
                .accessibilityIdentifier("highlightRules.add")
            }
        }
        .sheet(item: $editingRule) { rule in
            HighlightRuleEditorView(rule: rule, onSaved: { errorMessage = nil })
                .environment(app)
        }
        .task {
            await app.refreshHighlightRules()
        }
    }

    // MARK: - 分组筛选

    private var groupChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(title: "全部", selected: groupFilter == nil, id: "highlightRules.groupChip.all") {
                    groupFilter = nil
                }
                ForEach(groups, id: \.self) { group in
                    chip(title: group, selected: groupFilter == group, id: "highlightRules.groupChip.\(group)") {
                        groupFilter = (groupFilter == group) ? nil : group
                    }
                }
                if !ungroupedRules.isEmpty && !groups.isEmpty {
                    chip(title: "未分组", selected: groupFilter == "", id: "highlightRules.groupChip.ungrouped") {
                        groupFilter = (groupFilter == "") ? nil : ""
                    }
                }
            }
            .padding(.horizontal, LegadoManageMetrics.rowHorizontalInset)
        }
    }

    private func chip(title: String, selected: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.footnote.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.white : theme.textPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(selected ? theme.accent : theme.surfaceElevated, in: .capsule)
                .overlay(Capsule().strokeBorder(theme.separator, lineWidth: selected ? 0 : 0.5))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private func ruleRow(_ rule: HighlightRule) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                styleSwatch(rule)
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
            Text("\(rule.isRegex ? "正则" : "字面量") · \(rule.pattern)")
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
        .accessibilityIdentifier("highlightRules.row.\(rule.id)")
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, LegadoManageMetrics.trailingAccessoryWidth)
        .overlay(alignment: .trailing) {
            Toggle("", isOn: Binding(
                get: { rule.isEnabled },
                set: { value in setEnabled(rule, value) }
            ))
            .labelsHidden()
            .accessibilityLabel("启用 \(rule.name.isEmpty ? "未命名规则" : rule.name)")
            .accessibilityIdentifier("highlightRules.toggle.\(rule.id)")
        }
        .padding(.vertical, 2)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                delete(rule)
            } label: {
                Label("删除", systemImage: "trash")
            }
            .accessibilityIdentifier("highlightRules.delete.\(rule.id)")
            Button {
                editingRule = rule
            } label: {
                Label("编辑", systemImage: "pencil")
            }
            .tint(.blue)
            .accessibilityIdentifier("highlightRules.edit.\(rule.id)")
        }
    }

    @ViewBuilder
    private func styleSwatch(_ rule: HighlightRule) -> some View {
        let style = HighlightStyle.decode(rule.style) ?? .defaultManual
        let rgba = style.fillRGBA ?? style.underlineRGBA ?? style.textRGBA
        let color = rgba.map { Color(uiColor: UIColor($0)) } ?? Color.yellow
        if style.fill != 0 {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(color)
                .frame(width: 12, height: 12)
        } else {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                Rectangle()
                    .fill(color)
                    .frame(width: 12, height: 2)
            }
            .frame(width: 12, height: 14)
        }
    }

    private func setEnabled(_ rule: HighlightRule, _ enabled: Bool) {
        var updated = rule
        updated.isEnabled = enabled
        Task {
            do {
                _ = try await app.saveHighlightRule(updated)
                errorMessage = nil
            } catch {
                errorMessage = "保存失败"
            }
        }
    }

    private func delete(_ rule: HighlightRule) {
        Task {
            do {
                try await app.deleteHighlightRule(id: rule.id)
                errorMessage = nil
            } catch {
                errorMessage = "删除失败"
            }
        }
    }

    private func scopeSummary(_ rule: HighlightRule) -> String {
        var parts: [String] = []
        var targets: [String] = []
        if rule.applyToTitle { targets.append("标题") }
        if rule.applyToBody { targets.append("正文") }
        parts.append(targets.isEmpty ? "不作用于标题/正文" : "作用：" + targets.joined(separator: "/"))
        if let scope = rule.scope, !scope.isEmpty { parts.append("包含：\(scope)") }
        parts.append("排序 \(rule.order)")
        parts.append("超时 \(rule.timeoutMillisecond)ms")
        return parts.joined(separator: " · ")
    }
}

// MARK: - Editor

/// 高亮规则编辑表单：名称/分组/启用/排序、匹配、样式、作用范围、超时。
struct HighlightRuleEditorView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.legadoTheme) private var theme

    private let original: HighlightRule
    private let isNew: Bool
    private let onSaved: (() -> Void)?

    @State private var name: String
    @State private var group: String
    @State private var pattern: String
    @State private var isRegex: Bool
    @State private var isEnabled: Bool
    @State private var scope: String
    @State private var applyToTitle: Bool
    @State private var applyToBody: Bool
    @State private var styleID: String
    @State private var timeoutText: String
    @State private var orderText: String
    @State private var errorMessage: String?
    @State private var isSaving = false

    init(rule: HighlightRule, onSaved: (() -> Void)? = nil) {
        self.original = rule
        self.isNew = rule.id == 0
        self.onSaved = onSaved
        _name = State(initialValue: rule.name)
        _group = State(initialValue: rule.group ?? "")
        _pattern = State(initialValue: rule.pattern)
        _isRegex = State(initialValue: rule.isRegex)
        _isEnabled = State(initialValue: rule.isEnabled)
        _scope = State(initialValue: rule.scope ?? "")
        _applyToTitle = State(initialValue: rule.applyToTitle)
        _applyToBody = State(initialValue: rule.applyToBody)
        let decoded = HighlightStyle.decode(rule.style)
        let presetID = decoded.flatMap { style in
            HighlightStyle.rulePresets.first(where: { $0.style == style })?.id
        }
        _styleID = State(initialValue: presetID ?? HighlightStyle.rulePresets[0].id)
        _timeoutText = State(initialValue: String(rule.timeoutMillisecond))
        _orderText = State(initialValue: String(rule.order))
    }

    var body: some View {
        NavigationStack {
            Form {
                basicSection
                matchSection
                styleSection
                scopeSection
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("highlightRule.error")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(theme.background)
            .navigationTitle(isNew ? "新增高亮规则" : "编辑高亮规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .accessibilityIdentifier("highlightRule.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(isSaving)
                        .accessibilityIdentifier("highlightRule.save")
                }
            }
        }
    }

    private var basicSection: some View {
        Section("基本信息") {
            TextField("规则名称", text: $name)
                .accessibilityIdentifier("highlightRule.name")
            TextField("分组（可选）", text: $group)
                .accessibilityIdentifier("highlightRule.group")
            Toggle("启用", isOn: $isEnabled)
                .accessibilityIdentifier("highlightRule.enabled")
            HStack {
                Text("执行排序")
                Spacer()
                TextField("0", text: $orderText)
                    .keyboardType(.numbersAndPunctuation)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 80)
                    .accessibilityIdentifier("highlightRule.order")
            }
            HStack {
                Text("超时（毫秒）")
                Spacer()
                TextField("3000", text: $timeoutText)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 90)
                    .accessibilityIdentifier("highlightRule.timeout")
            }
        }
    }

    private var matchSection: some View {
        Section {
            TextField("匹配内容 / 正则表达式", text: $pattern, axis: .vertical)
                .font(.footnote.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("highlightRule.pattern")
            Toggle("使用正则表达式", isOn: $isRegex)
                .accessibilityIdentifier("highlightRule.regex")
        } header: {
            Text("匹配内容")
        } footer: {
            Text("规则按排序值升序执行；字面量匹配普通文本，正则语法错误会在保存时拦截。")
        }
    }

    private var styleSection: some View {
        Section {
            Picker("高亮样式", selection: $styleID) {
                ForEach(HighlightStyle.rulePresets) { preset in
                    HStack {
                        Text(preset.name)
                        if let fill = preset.style.fillRGBA {
                            Circle()
                                .fill(Color(uiColor: UIColor(fill)))
                                .frame(width: 10, height: 10)
                        }
                    }
                    .tag(preset.id)
                }
            }
            .accessibilityIdentifier("highlightRule.style")
            if let preset = HighlightStyle.rulePresets.first(where: { $0.id == styleID }) {
                Text("预览：\(preset.name)")
                    .font(.caption)
                    .foregroundStyle(theme.textSecondary)
            }
        } header: {
            Text("高亮样式")
        } footer: {
            Text("支持底色与下划线两类内置样式；预览叠在正文文字下层。")
        }
    }

    private var scopeSection: some View {
        Section {
            TextField("包含书名或作者（留空表示不限）", text: $scope)
                .textInputAutocapitalization(.never)
                .accessibilityIdentifier("highlightRule.scope")
            Toggle("作用于标题", isOn: $applyToTitle)
                .accessibilityIdentifier("highlightRule.applyToTitle")
            Toggle("作用于正文", isOn: $applyToBody)
                .accessibilityIdentifier("highlightRule.applyToBody")
        } header: {
            Text("作用范围")
        } footer: {
            Text("作用域包含匹配本书书名或作者时规则才生效。")
        }
    }

    private func save() {
        if let message = HighlightRuleEngine.validationError(pattern: pattern, isRegex: isRegex) {
            errorMessage = message
            return
        }
        let timeout = Int64(timeoutText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 3000
        guard timeout > 0 else {
            errorMessage = "超时时间需大于 0 毫秒"
            return
        }
        let order = Int(orderText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        let style = HighlightStyle.rulePresets.first(where: { $0.id == styleID })?.style ?? HighlightStyle.defaultManual
        var rule = original
        rule.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedGroup = group.trimmingCharacters(in: .whitespacesAndNewlines)
        rule.group = trimmedGroup.isEmpty ? nil : trimmedGroup
        rule.pattern = pattern
        rule.isRegex = isRegex
        rule.isEnabled = isEnabled
        let trimmedScope = scope.trimmingCharacters(in: .whitespacesAndNewlines)
        rule.scope = trimmedScope.isEmpty ? nil : trimmedScope
        rule.applyToTitle = applyToTitle
        rule.applyToBody = applyToBody
        rule.style = style.jsonString()
        rule.timeoutMillisecond = timeout
        rule.order = order
        errorMessage = nil
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                _ = try await app.saveHighlightRule(rule)
                onSaved?()
                dismiss()
            } catch {
                errorMessage = "保存失败"
            }
        }
    }
}
