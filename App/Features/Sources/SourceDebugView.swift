import SwiftUI
import LegadoCore
import LegadoRuleEngine
import LegadoUI

/// 书源调试页：按步骤（搜索/发现/详情/目录/正文）执行规则，展示解析结果、原始源码与 JS 日志。
struct SourceDebugView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme

    let source: BookSource

    @State private var step: SourceDebugStep = .search
    @State private var input = ""
    @State private var output: SourceDebugOutput?
    @State private var errorMessage: String?
    @State private var logs: [String] = []
    @State private var isRunning = false
    @State private var runTask: Task<Void, Never>?
    @State private var tab: OutputTab = .result

    private enum OutputTab: String, CaseIterable, Identifiable {
        case result, source, logs
        var id: String { rawValue }
        var title: String {
            switch self {
            case .result: "结果"
            case .source: "源码"
            case .logs: "日志"
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerCard
                stepPicker
                inputCard
                if let errorMessage {
                    errorCard(errorMessage)
                }
                if let output {
                    summaryCard(output)
                    outputCard(output)
                } else if !isRunning && errorMessage == nil {
                    hintCard
                }
            }
            .padding(.horizontal, LegadoLayoutMetrics.contentHorizontalInset)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .background(theme.background)
        .navigationTitle("调试书源")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .onDisappear { runTask?.cancel() }
    }

    // MARK: - Cards

    private var headerCard: some View {
        LegadoGlassCard(cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(source.bookSourceName.isEmpty ? "未命名书源" : source.bookSourceName)
                        .font(.headline)
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)
                    if source.isJsSource {
                        LegadoTag("JS", systemImage: "curlybraces")
                    }
                }
                Text(source.bookSourceUrl)
                    .font(.caption.monospaced())
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var stepPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(availableSteps) { item in
                    Button {
                        step = item
                        errorMessage = nil
                        output = nil
                        tab = .result
                    } label: {
                        Label(item.title, systemImage: item.systemImage)
                            .font(.footnote.weight(step == item ? .semibold : .regular))
                            .foregroundStyle(step == item ? Color.white : theme.textPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(step == item ? theme.accent : theme.surfaceElevated, in: .capsule)
                            .overlay(Capsule().strokeBorder(theme.separator, lineWidth: step == item ? 0 : 0.5))
                    }
                    .buttonStyle(.plain)
                    .disabled(isRunning)
                }
            }
        }
    }

    private var inputCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(step.inputPrompt)
                .font(.caption)
                .foregroundStyle(theme.textSecondary)
            TextField(step.placeholder, text: $input, axis: .vertical)
                .font(.footnote.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .lineLimit(1...4)
                .padding(10)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(theme.separator, lineWidth: 0.5))
                .disabled(isRunning)
            HStack(spacing: 12) {
                Button {
                    run()
                } label: {
                    Label(isRunning ? "调试中…" : "开始调试", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(theme.accent)
                .disabled(isRunning || !canRun)
                if isRunning {
                    Button(role: .cancel) {
                        cancel()
                    } label: {
                        Label("取消", systemImage: "stop.fill")
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    private var hintCard: some View {
        LegadoGlassCard(cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Label("选择步骤并输入参数后开始调试", systemImage: "ladybug")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                Text(source.isJsSource
                     ? "JS 单文件书源按顶层函数调试：search / explore / getBookInfo / getChapters / getContent / 段评（getReviewSummary + getReviewDetail）。每次调用新建 scope，不污染其它请求；返回值与 JS 日志见下方页签。留空发现 URL 时自动使用 exploreUrl 的第一个分类。"
                     : "调试会真实请求书源站点并执行规则与 JS，结果包含解析摘要、原始响应源码与本次 JS 日志。留空发现 URL 时自动使用 exploreUrl 的第一个分类。")
                    .font(.footnote)
                    .foregroundStyle(theme.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func errorCard(_ message: String) -> some View {
        LegadoGlassCard(cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Label("调试失败", systemImage: "exclamationmark.triangle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.accent)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(theme.textPrimary)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func summaryCard(_ output: SourceDebugOutput) -> some View {
        LegadoGlassCard(cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: output.step.systemImage)
                        .foregroundStyle(theme.accent)
                    Text(output.summary)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.textPrimary)
                    Spacer(minLength: 0)
                    Text("\(output.durationMilliseconds) ms")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(theme.textSecondary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("请求地址")
                        .font(.caption2)
                        .foregroundStyle(theme.textSecondary)
                    Text(output.requestURL)
                        .font(.caption.monospaced())
                        .foregroundStyle(theme.textSecondary)
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func outputCard(_ output: SourceDebugOutput) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("输出", selection: $tab) {
                ForEach(OutputTab.allCases) { item in
                    Text(tabTitle(item, output: output)).tag(item)
                }
            }
            .pickerStyle(.segmented)

            switch tab {
            case .result:
                if output.lines.isEmpty {
                    emptyOutput("没有解析到结果，可切换到「源码」检查页面内容与规则。")
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(output.lines.enumerated()), id: \.offset) { index, line in
                            HStack(alignment: .top, spacing: 8) {
                                Text("\(index + 1)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(theme.textSecondary)
                                    .frame(minWidth: 20, alignment: .trailing)
                                Text(line)
                                    .font(.footnote.monospaced())
                                    .foregroundStyle(theme.textPrimary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .padding(12)
                    .background(theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.separator, lineWidth: 0.5))
                }
            case .source:
                let display = Self.truncatedSource(output.rawHTML)
                VStack(alignment: .leading, spacing: 6) {
                    if display.isTruncated {
                        Text("源码较长，仅显示前 \(Self.sourceLimit) 字符。")
                            .font(.caption2)
                            .foregroundStyle(theme.textSecondary)
                    }
                    Text(display.text.isEmpty ? "（响应体为空）" : display.text)
                        .font(.caption.monospaced())
                        .foregroundStyle(theme.textPrimary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.separator, lineWidth: 0.5))
                }
            case .logs:
                if logs.isEmpty {
                    emptyOutput("本次调试没有 JS 日志输出。")
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(logs.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.caption.monospaced())
                                .foregroundStyle(theme.textPrimary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(12)
                    .background(theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.separator, lineWidth: 0.5))
                }
            }
        }
    }

    private func emptyOutput(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(theme.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func tabTitle(_ item: OutputTab, output: SourceDebugOutput) -> String {
        switch item {
        case .result: "结果 (\(output.lines.count))"
        case .source: "源码"
        case .logs: "日志 (\(logs.count))"
        }
    }

    // MARK: - Actions

    private var availableSteps: [SourceDebugStep] {
        SourceDebugStep.allCases.filter { $0 != .review || source.isJsSource }
    }

    private var canRun: Bool {
        step == .explore || !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static let sourceLimit = 120_000

    private static func truncatedSource(_ raw: String) -> (text: String, isTruncated: Bool) {
        guard raw.count > sourceLimit else { return (raw, false) }
        return (String(raw.prefix(sourceLimit)), true)
    }

    private func run() {
        runTask?.cancel()
        isRunning = true
        errorMessage = nil
        output = nil
        logs = []
        tab = .result
        let currentStep = step
        let currentInput = input
        let currentSource = source
        app.logs.clear()
        runTask = Task {
            defer {
                isRunning = false
                logs = app.logs.snapshot()
            }
            do {
                let result = try await app.debugger.run(step: currentStep, source: currentSource, input: currentInput)
                guard !Task.isCancelled else { return }
                output = result
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
            }
        }
    }

    private func cancel() {
        runTask?.cancel()
        runTask = nil
        isRunning = false
        logs = app.logs.snapshot()
        errorMessage = "已取消本次调试"
    }
}

#Preview {
    NavigationStack {
        SourceDebugView(source: BookSource(bookSourceUrl: "https://example.com", bookSourceName: "示例书源"))
            .environment(AppEnvironment())
            .legadoTheme(.light)
    }
}
