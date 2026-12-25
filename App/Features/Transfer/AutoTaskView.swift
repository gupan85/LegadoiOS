import SwiftUI
import LegadoCore
import LegadoTransfer
import LegadoUI

/// 自动任务管理：Cron 规则、JS 脚本、立即执行与最近日志。
struct AutoTaskView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme

    @State private var editingRule: AutoTaskRule?
    @State private var runningId: Int64?

    var body: some View {
        List {
            Section {
                if app.autoTaskRules.isEmpty {
                    Text("还没有自动任务。点击右上角「添加」创建，或在书籍详情页生成目录更新任务。")
                        .font(.footnote)
                        .foregroundStyle(theme.textSecondary)
                }
                ForEach(app.autoTaskRules) { rule in
                    ruleRow(rule)
                }
            } header: {
                Text("自动任务")
            } footer: {
                Text("Cron 为 5 段：分 时 日 月 周。脚本是一段 JS 表达式，上下文由 loginUrl/loginUi/loginCheckJs/header/jsLib/concurrentRate 构造；返回动作只支持 refreshtoc（刷新目录）与 notify（标题 ≤200 字、正文 ≤4000 字）。系统后台调度只保证近似时间，回到前台会补跑错过的任务。")
            }

            Section("最近日志（最多 200 条）") {
                if app.autoTaskLogs.isEmpty {
                    Text("暂无执行日志").foregroundStyle(theme.textSecondary)
                } else {
                    ForEach(app.autoTaskLogs.prefix(30)) { log in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Image(systemName: log.success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(log.success ? .green : .orange)
                                Text(log.taskName.isEmpty ? "任务 #\(log.taskId)" : log.taskName)
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(dateText(log.runAt))
                                    .font(.caption2)
                                    .foregroundStyle(theme.textSecondary)
                            }
                            Text(log.message)
                                .font(.footnote)
                                .foregroundStyle(theme.textPrimary)
                            if !log.log.isEmpty {
                                Text(log.log)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(theme.textSecondary)
                                    .lineLimit(4)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(theme.background)
        .navigationTitle("自动任务")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editingRule = AutoTaskRule(name: "", cron: "0 8 * * *", script: "")
                } label: {
                    Label("添加任务", systemImage: "plus")
                }
                .accessibilityIdentifier("autoTask.add")
            }
        }
        .task { await app.reloadAutoTaskRules() }
        .sheet(item: $editingRule) { rule in
            AutoTaskEditorView(rule: rule)
                .environment(app)
        }
    }

    private func ruleRow(_ rule: AutoTaskRule) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(rule.name.isEmpty ? "未命名任务" : rule.name)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Toggle("", isOn: Binding(
                    get: { rule.enabled },
                    set: { newValue in
                        var updated = rule
                        updated.enabled = newValue
                        Task { _ = await app.saveAutoTaskRule(updated) }
                    }
                ))
                .labelsHidden()
                .accessibilityIdentifier("autoTask.toggle.\(rule.id)")
            }
            Text("Cron：\(rule.cron)")
                .font(.caption.monospaced())
                .foregroundStyle(theme.textSecondary)
            Text(rule.script)
                .font(.caption.monospaced())
                .foregroundStyle(theme.textSecondary)
                .lineLimit(2)
            HStack(spacing: 10) {
                Button {
                    Task {
                        runningId = rule.id
                        _ = await app.runAutoTask(rule)
                        runningId = nil
                    }
                } label: {
                    if runningId == rule.id {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("立即执行")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(runningId != nil)
                .accessibilityIdentifier("autoTask.run.\(rule.id)")
                Button("编辑") { editingRule = rule }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button("删除", role: .destructive) {
                    Task { await app.deleteAutoTaskRule(id: rule.id) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .font(.caption)
            if rule.lastRunTime > 0 {
                Text("上次执行：\(dateText(rule.lastRunTime))")
                    .font(.caption2)
                    .foregroundStyle(theme.textSecondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func dateText(_ millis: Int64) -> String {
        guard millis > 0 else { return "—" }
        return Date(timeIntervalSince1970: Double(millis) / 1000)
            .formatted(date: .numeric, time: .shortened)
    }
}

private struct AutoTaskEditorView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State var rule: AutoTaskRule

    var body: some View {
        NavigationStack {
            Form {
                Section("任务") {
                    TextField("名称", text: $rule.name)
                    TextField("Cron（分 时 日 月 周）", text: $rule.cron)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Toggle("启用", isOn: $rule.enabled)
                }
                Section {
                    TextEditor(text: $rule.script)
                        .frame(minHeight: 140)
                        .font(.caption.monospaced())
                        .autocapitalization(.none)
                        .autocorrectionDisabled()
                } header: {
                    Text("JS 脚本")
                } footer: {
                    Text("示例：`await notify('更新', '有新章节')` 或 `Refreshtoc` 返回的对象数组。支持 type 为 refreshtoc / notify 的动作数组，或 `{ \"actions\": [...] }` 包装。")
                }
            }
            .navigationTitle(rule.id == 0 ? "添加自动任务" : "编辑自动任务")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("取消")
                    .accessibilityIdentifier("autoTaskEditor.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task {
                            if await app.saveAutoTaskRule(rule) { dismiss() }
                        }
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .accessibilityLabel("保存")
                    .disabled(rule.cron.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("autoTaskEditor.save")
                }
            }
        }
    }
}
