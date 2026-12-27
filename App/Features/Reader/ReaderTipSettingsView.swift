import SwiftUI
import LegadoCore
import LegadoReader
import LegadoUI

/// 页眉页脚设置：6 槽位模板（`{书名}` 等变量）+ 字号 + 分割线 + 页眉/页脚内边距。
/// 页眉/页脚高度与正文上下边距联动，由 `ReaderPageGeometry` 自动扣减正文区域并触发重排。
struct ReaderTipSettingsView: View {
    let model: ReaderViewModel
    @Environment(\.legadoTheme) private var theme

    @State private var editingSlot: Slot?

    private var config: ReadConfig { model.config }

    enum Slot: String, Identifiable, CaseIterable {
        case headerLeft, headerMiddle, headerRight, footerLeft, footerMiddle, footerRight

        var id: String { rawValue }

        var shortTitle: String {
            switch self {
            case .headerLeft, .footerLeft: return "左"
            case .headerMiddle, .footerMiddle: return "中"
            case .headerRight, .footerRight: return "右"
            }
        }

        var title: String {
            switch self {
            case .headerLeft, .headerMiddle, .headerRight: return "页眉\(shortTitle)"
            case .footerLeft, .footerMiddle, .footerRight: return "页脚\(shortTitle)"
            }
        }

        var identifier: String { "settings.tip.\(rawValue)" }

        func template(in config: ReadConfig) -> String? {
            switch self {
            case .headerLeft: return config.tipHeaderLeftTemplate
            case .headerMiddle: return config.tipHeaderMiddleTemplate
            case .headerRight: return config.tipHeaderRightTemplate
            case .footerLeft: return config.tipFooterLeftTemplate
            case .footerMiddle: return config.tipFooterMiddleTemplate
            case .footerRight: return config.tipFooterRightTemplate
            }
        }

        func setTemplate(_ value: String?, in config: inout ReadConfig) {
            switch self {
            case .headerLeft: config.tipHeaderLeftTemplate = value
            case .headerMiddle: config.tipHeaderMiddleTemplate = value
            case .headerRight: config.tipHeaderRightTemplate = value
            case .footerLeft: config.tipFooterLeftTemplate = value
            case .footerMiddle: config.tipFooterMiddleTemplate = value
            case .footerRight: config.tipFooterRightTemplate = value
            }
        }

        func legacy(in config: ReadConfig) -> ReadTip {
            let raw: Int
            switch self {
            case .headerLeft: raw = config.tipHeaderLeft
            case .headerMiddle: raw = config.tipHeaderMiddle
            case .headerRight: raw = config.tipHeaderRight
            case .footerLeft: raw = config.tipFooterLeft
            case .footerMiddle: raw = config.tipFooterMiddle
            case .footerRight: raw = config.tipFooterRight
            }
            return ReadTip(rawValue: raw) ?? .none
        }
    }

    private var sampleValues: ReaderInfoValues {
        ReaderInfoValues(
            bookName: model.book.name.isEmpty ? "书名" : model.book.name,
            chapterTitle: model.chapterTitle.isEmpty ? "章节名" : model.chapterTitle,
            time: "12:00",
            battery: 80,
            page: "1",
            totalPages: "\(max(1, model.pages.count))",
            readProgress: String(format: "%.1f%%", min(1, max(0, model.overallProgress)) * 100),
            chapter: "\(model.chapterIndex + 1)",
            totalChapters: "\(max(1, model.chapters.count))",
            network: .wifi
        )
    }

    var body: some View {
        Form {
            displaySection
            headerSlotsSection
            footerSlotsSection
            paddingSection
            variableSection
        }
        .scrollContentBackground(.hidden)
        .listRowBackground(theme.surface)
        .background(theme.background.ignoresSafeArea())
        .navigationTitle("页眉页脚")
        .navigationBarTitleDisplayMode(.inline)
        .tint(theme.accent)
        .sheet(item: $editingSlot) { slot in
            ReaderTipTemplateEditor(
                slotTitle: slot.title,
                initial: ReaderInfoTemplate.effective(
                    template: slot.template(in: config), legacy: slot.legacy(in: config)
                ),
                legacyDefault: ReaderInfoTemplate.fromLegacy(slot.legacy(in: config)),
                values: sampleValues
            ) { value in
                model.updateConfig { config in
                    slot.setTemplate(value, in: &config)
                }
            }
        }
    }

    // MARK: - Sections

    private var displaySection: some View {
        Section {
            Toggle("系统状态栏", isOn: Binding(
                get: { config.showSystemStatusBar },
                set: { value in model.updateConfig { $0.showSystemStatusBar = value } }
            ))
            .accessibilityIdentifier("settings.tip.systemStatusBar")
            Toggle("显示页眉", isOn: Binding(
                get: { config.headerMode != 2 },
                set: { value in model.updateConfig { $0.headerMode = value ? 0 : 2 } }
            ))
            .accessibilityIdentifier("settings.tip.headerVisible")
            Toggle("显示页脚", isOn: Binding(
                get: { config.footerMode == 0 },
                set: { value in model.updateConfig { $0.footerMode = value ? 0 : 1 } }
            ))
            .accessibilityIdentifier("settings.tip.footerVisible")
            Toggle("页眉分割线", isOn: Binding(
                get: { config.showHeaderLine },
                set: { value in model.updateConfig { $0.showHeaderLine = value } }
            ))
            .accessibilityIdentifier("settings.tip.headerLine")
            Toggle("页脚分割线", isOn: Binding(
                get: { config.showFooterLine },
                set: { value in model.updateConfig { $0.showFooterLine = value } }
            ))
            .accessibilityIdentifier("settings.tip.footerLine")
            sliderRow(
                "页眉页脚字号", value: Double(config.tipTextSize), range: 8...20,
                id: "settings.tip.textSize", display: { "\(Int($0.rounded())) pt" }
            ) { value in
                model.updateConfig { $0.tipTextSize = Int(value.rounded()) }
            }
        } footer: {
            Text("直板与 iPad 默认由 iOS 原生状态栏显示时间、网络与电量；iPhone Duo 隐藏系统状态栏，由自绘页眉显示。")
        }
    }

    private var headerSlotsSection: some View {
        Section {
            ForEach([Slot.headerLeft, .headerMiddle, .headerRight]) { slot in
                slotRow(slot)
            }
        } header: {
            Text("页眉（3 槽位）")
        } footer: {
            Text("槽位为空时该位置不绘制内容；页眉显示与否仍受上方「显示页眉」控制。")
        }
    }

    private var footerSlotsSection: some View {
        Section {
            ForEach([Slot.footerLeft, .footerMiddle, .footerRight]) { slot in
                slotRow(slot)
            }
        } header: {
            Text("页脚（3 槽位）")
        } footer: {
            Text("页脚显示与否受「显示页脚」控制；左右边距随正文左右边距对齐。")
        }
    }

    private var paddingSection: some View {
        Section {
            sliderRow("页眉上边距", value: Double(config.headerPaddingTop), range: 0...30, id: "settings.tip.headerPadTop") { value in
                model.updateConfig { $0.headerPaddingTop = Int(value.rounded()) }
            }
            sliderRow("页眉下边距", value: Double(config.headerPaddingBottom), range: 0...20, id: "settings.tip.headerPadBottom") { value in
                model.updateConfig { $0.headerPaddingBottom = Int(value.rounded()) }
            }
            sliderRow("页脚上边距", value: Double(config.footerPaddingTop), range: 0...20, id: "settings.tip.footerPadTop") { value in
                model.updateConfig { $0.footerPaddingTop = Int(value.rounded()) }
            }
            sliderRow("页脚下边距", value: Double(config.footerPaddingBottom), range: 0...30, id: "settings.tip.footerPadBottom") { value in
                model.updateConfig { $0.footerPaddingBottom = Int(value.rounded()) }
            }
        } header: {
            Text("内边距与联动")
        } footer: {
            Text("页眉/页脚高度 = 上下内边距 + 字号行高 + 分割线；高度变化会自动扣减正文区域并重新分页，正文不会被页眉页脚遮挡。")
        }
    }

    private var variableSection: some View {
        Section("可用变量") {
            ForEach(ReaderInfoTemplate.placeholders, id: \.self) { token in
                HStack(spacing: 8) {
                    Text(token)
                        .font(.caption.monospaced())
                        .foregroundStyle(theme.textPrimary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(theme.textPrimary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    Text(variableDescription(token))
                        .font(.caption)
                        .foregroundStyle(theme.textSecondary)
                    Spacer(minLength: 0)
                }
            }
        }
    }

    // MARK: - Rows

    private func slotRow(_ slot: Slot) -> some View {
        let effective = ReaderInfoTemplate.effective(
            template: slot.template(in: config), legacy: slot.legacy(in: config)
        )
        let preview = tipPreviewText(effective, values: sampleValues)
        return Button {
            editingSlot = slot
        } label: {
            HStack(alignment: .center, spacing: 10) {
                Text(slot.shortTitle)
                    .font(.subheadline)
                    .foregroundStyle(theme.textPrimary)
                    .frame(width: 22, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    Text(effective.isEmpty ? "空（隐藏该槽位）" : preview)
                        .font(.footnote)
                        .foregroundStyle(effective.isEmpty ? theme.textSecondary : theme.textPrimary)
                        .lineLimit(1)
                    Text(effective.isEmpty ? "模板：（空）" : "模板：\(effective)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(theme.textSecondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(slot.identifier)
    }

    private func sliderRow(
        _ title: String,
        value: Double,
        range: ClosedRange<Double>,
        id: String,
        display: @escaping (Double) -> String = { String(Int($0.rounded())) },
        onChange: @escaping (Double) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(display(value))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(theme.textSecondary)
            }
            Slider(value: Binding(get: { value }, set: { onChange($0) }), in: range, step: 1)
                .accessibilityIdentifier(id)
        }
    }
}

/// 单个槽位的模板编辑页：文本框 + 变量快捷插入 + 实时预览 + 恢复旧版默认。
private struct ReaderTipTemplateEditor: View {
    let slotTitle: String
    let initial: String
    let legacyDefault: String
    let values: ReaderInfoValues
    @Environment(\.legadoTheme) private var theme
    let onSave: (String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft: String = ""
    @FocusState private var focused: Bool

    private let columns = [GridItem(.adaptive(minimum: 84), spacing: 8)]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 8) {
                        TextField("输入模板，例如 {书名} · {章节}", text: $draft)
                            .focused($focused)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("settings.tip.editor.field")
                        if !draft.isEmpty {
                            Button("清空") {
                                draft = ""
                                focused = true
                            }
                            .font(.footnote)
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("settings.tip.editor.clear")
                        }
                    }
                    Text(draft.isEmpty ? "预览：（空，隐藏该槽位）" : "预览：\(tipPreviewText(draft, values: values))")
                        .font(.footnote)
                        .foregroundStyle(draft.isEmpty ? theme.textSecondary : theme.textPrimary)
                        .accessibilityIdentifier("settings.tip.editor.preview")
                } header: {
                    Text("\(slotTitle) 模板")
                } footer: {
                    Text("清空模板会隐藏该槽位；未识别的 {变量} 按原文输出。")
                }

                Section("插入变量") {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                        ForEach(Array(ReaderInfoTemplate.placeholders.enumerated()), id: \.offset) { index, token in
                            Button(token) {
                                draft += token
                            }
                            .font(.caption.monospaced())
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("settings.tip.var.\(index)")
                        }
                    }
                    .padding(.vertical, 2)
                }

                Section {
                    Button("恢复旧版默认") {
                        onSave(nil)
                        dismiss()
                    }
                    .foregroundStyle(theme.accent)
                    .accessibilityIdentifier("settings.tip.editor.reset")
                } footer: {
                    Text("旧版默认模板：\(legacyDefault.isEmpty ? "（空）" : legacyDefault)。恢复后回退到配置中的旧版槽位枚举。")
                }
            }
            .scrollContentBackground(.hidden)
            .listRowBackground(theme.surface)
            .background(theme.background.ignoresSafeArea())
            .navigationTitle("编辑\(slotTitle)模板")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("取消")
                    .accessibilityIdentifier("settings.tip.editor.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        onSave(draft)
                        dismiss()
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .accessibilityLabel("保存")
                    .accessibilityIdentifier("settings.tip.editor.save")
                }
            }
            .onAppear {
                draft = initial
                focused = true
            }
        }
        .tint(theme.accent)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - Helpers

/// 用样例数据渲染模板预览（电量图标显示为 `[80%]`）。
private func tipPreviewText(_ template: String, values: ReaderInfoValues) -> String {
    guard !template.isEmpty else { return "" }
    return ReaderInfoTemplate.parse(template, values: values).map { part in
        switch part {
        case .text(let text): return text
        case .batteryIcon(let level, _): return "[\(level)%]"
        case .networkIcon(let kind):
            switch kind {
            case .wifi: return "[Wi-Fi]"
            case .cellular: return "[5G]"
            case .none: return "[无网络]"
            }
        }
    }.joined()
}

private func variableDescription(_ token: String) -> String {
    switch token {
    case ReaderInfoTemplate.bookName: return "书名"
    case ReaderInfoTemplate.chapterTitle: return "当前章节标题"
    case ReaderInfoTemplate.time: return "当前时间（时:分）"
    case ReaderInfoTemplate.battery: return "电量百分比文本（如 85%）"
    case ReaderInfoTemplate.batteryIcon: return "内联电量图标"
    case ReaderInfoTemplate.batteryNumberIcon: return "带百分比数字的电量图标"
    case ReaderInfoTemplate.networkIcon: return "内联网络图标（Wi-Fi / 5G）"
    case ReaderInfoTemplate.page: return "当前页码（从 1 开始）"
    case ReaderInfoTemplate.totalPages: return "本章总页数"
    case ReaderInfoTemplate.readProgress: return "全书阅读进度（如 12.3%）"
    case ReaderInfoTemplate.chapter: return "当前章节序号（从 1 开始）"
    case ReaderInfoTemplate.totalChapters: return "目录总章节数"
    default: return ""
    }
}
