import SwiftUI
import LegadoCore
import LegadoRuleEngine
import LegadoUI

/// cURL 命令 ⇄ Legado URL 规则 双向转换面板。
/// 自动识别输入是 cURL 还是 URL 规则，也可手动指定方向；确认后把结果回填到书源编辑表单。
struct CurlConverterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.legadoTheme) private var theme

    let onApply: (String) -> Void

    @State private var input = ""
    @State private var output = ""
    @State private var errorMessage: String?
    @State private var direction: Direction = .auto
    @State private var didCopy = false

    enum Direction: String, CaseIterable, Identifiable {
        case auto, curlToRule, ruleToCurl
        var id: String { rawValue }
        var title: String {
            switch self {
            case .auto: "自动识别"
            case .curlToRule: "cURL → URL 规则"
            case .ruleToCurl: "URL 规则 → cURL"
            }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("转换方向", selection: $direction) {
                        ForEach(Direction.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: direction) { _, _ in convert() }

                    inputSection
                    outputSection
                }
                .padding(.horizontal, LegadoLayoutMetrics.contentHorizontalInset)
                .padding(.vertical, 16)
            }
            .background(theme.background)
            .navigationTitle("cURL 转换")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("取消")
                    .accessibilityIdentifier("curlConverter.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        onApply(output)
                        dismiss()
                    } label: {
                        Image(systemName: "text.insert")
                    }
                    .accessibilityLabel("填入")
                    .disabled(output.isEmpty)
                    .accessibilityIdentifier("curlConverter.fill")
                }
            }
        }
    }

    // MARK: - Sections

    private var inputSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(direction == .ruleToCurl ? "URL 规则" : "cURL 命令")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                Button {
                    if let text = UIPasteboard.general.string {
                        input = text
                        convert()
                    }
                } label: {
                    Label("粘贴", systemImage: "doc.on.clipboard")
                        .font(.footnote)
                }
                .buttonStyle(.borderless)
                if !input.isEmpty {
                    Button {
                        input = ""
                        convert()
                    } label: {
                        Label("清空", systemImage: "xmark.circle")
                            .font(.footnote)
                    }
                    .buttonStyle(.borderless)
                }
            }
            Text(directionHint)
                .font(.caption)
                .foregroundStyle(theme.textSecondary)
            TextEditor(text: $input)
                .font(.caption.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(minHeight: 150)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(theme.separator, lineWidth: 0.5))
                .onChange(of: input) { _, _ in convert() }
        }
    }

    private var outputSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(outputTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                if !output.isEmpty {
                    Button {
                        UIPasteboard.general.string = output
                        didCopy = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            didCopy = false
                        }
                    } label: {
                        Label(didCopy ? "已复制" : "复制", systemImage: didCopy ? "checkmark" : "doc.on.doc")
                            .font(.footnote)
                    }
                    .buttonStyle(.borderless)
                }
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(theme.accent)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(theme.accent.opacity(0.4), lineWidth: 0.5))
            } else {
                Text(output.isEmpty ? placeholderText : output)
                    .font(.caption.monospaced())
                    .foregroundStyle(output.isEmpty ? theme.textSecondary : theme.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(theme.separator, lineWidth: 0.5))
            }
        }
    }

    private var directionHint: String {
        switch direction {
        case .auto: "粘贴 cURL（以 curl 开头）会自动转为 URL 规则；粘贴 URL 规则则转为 cURL。"
        case .curlToRule: "支持 -X/--request、-I、-H、-A、-e、-d/--data*/--json、-b、--url、-L、-g 等常用选项。"
        case .ruleToCurl: "输入形如 https://example.com/search?q={{key}},{\"method\":\"POST\",\"headers\":{...},\"body\":\"...\"} 的 URL 规则。"
        }
    }

    private var outputTitle: String {
        switch direction {
        case .auto: "转换结果"
        case .curlToRule: "URL 规则"
        case .ruleToCurl: "cURL 命令"
        }
    }

    private var placeholderText: String {
        direction == .ruleToCurl
            ? "转换后的 cURL 命令会显示在这里"
            : "转换后的 URL 规则会显示在这里"
    }

    // MARK: - Conversion

    private func convert() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            output = ""
            errorMessage = nil
            return
        }
        let toRule: Bool
        switch direction {
        case .auto:
            toRule = CurlConverter.looksLikeCurl(text)
        case .curlToRule:
            toRule = true
        case .ruleToCurl:
            toRule = false
        }
        do {
            output = toRule ? try CurlConverter.curlToAnalyzeUrl(text) : try CurlConverter.analyzeUrlToCurl(text)
            errorMessage = nil
        } catch {
            output = ""
            errorMessage = (error as? CurlConversionError)?.errorDescription ?? error.localizedDescription
        }
    }
}

#Preview {
    CurlConverterSheet { _ in }
        .legadoTheme(.light)
}
