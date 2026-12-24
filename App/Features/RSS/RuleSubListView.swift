import SwiftUI
import LegadoCore
import LegadoRuleEngine
import LegadoUI

private struct RuleSubPendingConfirm: Identifiable {
    let sub: RuleSub
    let plan: RuleSubPlan
    var id: Int64 { sub.id }
}

/// 规则订阅（RuleSub）管理：抓取远端 JSON 并更新书源 / 订阅源 / 替换规则；
/// 支持自动更新间隔、静默更新（直接写入）与手动确认。
struct RuleSubListView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme

    @State private var showNew = false
    @State private var busyIDs: Set<Int64> = []
    @State private var outcomes: [Int64: RuleSubUpdateOutcome] = [:]
    @State private var pendingConfirm: RuleSubPendingConfirm?
    @State private var pendingQueue: [RuleSubUpdateOutcome] = []
    @State private var alertMessage: String?
    @State private var statusMessage: String?
    @State private var isCheckingAll = false
    @State private var pendingDelete: RuleSub?
    @State private var deleteAnchorPoint: CGPoint?
    @State private var confirmAnchorPoint: CGPoint?
    @State private var rowAnchorCache = AnchoredPopoverRowCache()
    @State private var didAutoRun = false

    var body: some View {
        GeometryReader { geometry in
            ruleSubList(geometry: geometry)
        }
        .coordinateSpace(name: "ruleSubs")
    }

    private func ruleSubList(geometry: GeometryProxy) -> some View {
        let deletePlacement = AnchoredPopoverPlacement(midPoint: deleteAnchorPoint, in: geometry.size)
        let confirmPlacement = AnchoredPopoverPlacement(midPoint: confirmAnchorPoint, in: geometry.size)
        return List {
            if let statusMessage {
                Section {
                    Text(statusMessage)
                        .font(.footnote)
                        .foregroundStyle(theme.textSecondary)
                        .accessibilityIdentifier("ruleSubs.status")
                }
            }
            if app.ruleSubs.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("还没有规则订阅", systemImage: "arrow.triangle.2.circlepath")
                    } description: {
                        Text("规则订阅会定期抓取远端 JSON，把新的书源、订阅源或替换规则同步到本地。点击右上角「新增」创建。")
                    } actions: {
                        Button("新建规则订阅") { showNew = true }
                            .buttonStyle(.borderedProminent)
                            .tint(theme.accent)
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            } else {
                Section {
                    ForEach(app.ruleSubs) { sub in
                        ruleSubRow(sub)
                            .anchoredPopoverRow("\(sub.id)", in: "ruleSubs", cache: rowAnchorCache)
                    }
                } header: {
                    Text("共 \(app.ruleSubs.count) 条规则订阅")
                } footer: {
                    Text("自动更新：启用且开启「自动更新」、更新间隔 > 0 时，距上次更新超过间隔即在启动（仅静默）或进入本页时检查。静默更新直接写入不确认；非静默先展示变更待确认。")
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(theme.background)
        .navigationTitle("规则订阅")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: RuleSub.self) { sub in
            RuleSubEditorView(sub: sub)
        }
        .navigationDestination(item: $editingSub) { sub in
            RuleSubEditorView(sub: sub)
        }
        .navigationDestination(isPresented: $showNew) {
            RuleSubEditorView(sub: nil)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showNew = true
                } label: {
                    Label("新增规则订阅", systemImage: "plus")
                }
                .accessibilityIdentifier("ruleSubs.add")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        Task { await checkAll() }
                    } label: {
                        Label("检查全部更新", systemImage: "arrow.clockwise")
                    }
                    Button {
                        Task { await runAuto() }
                    } label: {
                        Label("运行到期的自动更新", systemImage: "clock.arrow.2.circlepath")
                    }
                } label: {
                    if isCheckingAll { ProgressView() } else { Label("更多", systemImage: "ellipsis.circle") }
                }
            }
        }
        .alert("提示", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
        .popover(
            isPresented: deletePresented,
            attachmentAnchor: deletePlacement.anchor,
            arrowEdge: deletePlacement.arrowEdge
        ) {
            if let sub = pendingDelete {
                AnchoredConfirmPopover(
                    title: "删除规则订阅",
                    subject: sub.name,
                    message: "只删除规则订阅本身，已更新到本地的书源/订阅源/替换规则不受影响。",
                    confirmTitle: "删除「\(sub.name)」",
                    onCancel: { dismissDelete() },
                    onConfirm: {
                        let deleting = sub
                        dismissDelete()
                        Task { await delete(deleting) }
                    }
                )
                .presentationCompactAdaptation(.popover)
            }
        }
        .popover(
            isPresented: confirmPresented,
            attachmentAnchor: confirmPlacement.anchor,
            arrowEdge: confirmPlacement.arrowEdge
        ) {
            if let item = pendingConfirm {
                AnchoredConfirmPopover(
                    title: "应用规则订阅更新",
                    subject: item.sub.name,
                    message: "「\(item.sub.name)」\(item.plan.message)，类型：\(item.plan.typeLabel)。应用后写入本地并刷新更新时间。",
                    confirmTitle: "应用更新（\(item.plan.changeSummary)）",
                    cancelTitle: "暂不更新",
                    destructive: false,
                    onCancel: {
                        pendingConfirm = nil
                        advancePendingQueue()
                    },
                    onConfirm: {
                        let item = item
                        pendingConfirm = nil
                        Task { await applyPending(item) }
                    }
                )
                .presentationCompactAdaptation(.popover)
            }
        }
        .task {
            await app.refreshRuleSubs()
            if !didAutoRun {
                didAutoRun = true
                await runAuto()
            }
        }
    }

    private var deletePresented: Binding<Bool> {
        Binding(
            get: { pendingDelete != nil },
            set: { isPresented in if !isPresented { dismissDelete() } }
        )
    }

    private var confirmPresented: Binding<Bool> {
        Binding(
            get: { pendingConfirm != nil },
            set: { isPresented in if !isPresented { pendingConfirm = nil } }
        )
    }

    private func dismissDelete() {
        pendingDelete = nil
        deleteAnchorPoint = nil
    }

    // MARK: - Row

    private func ruleSubRow(_ sub: RuleSub) -> some View {
        let outcome = outcomes[sub.id]
        let isBusy = busyIDs.contains(sub.id)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(sub.name)
                            .font(.headline)
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(1)
                        LegadoTag(typeLabel(sub.type), systemImage: typeIcon(sub.type))
                        if sub.silentUpdate {
                            LegadoTag("静默", systemImage: "bell.slash")
                        }
                        if !sub.enabled {
                            LegadoTag("已停用")
                        }
                    }
                    Text(sub.url)
                        .font(.caption.monospaced())
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(scheduleText(sub))
                        .font(.caption2)
                        .foregroundStyle(theme.textSecondary)
                }
                Spacer(minLength: 0)
                VStack(spacing: 6) {
                    Toggle("启用", isOn: Binding(
                        get: { app.ruleSubs.first { $0.id == sub.id }?.enabled ?? sub.enabled },
                        set: { value in Task { await setEnabled(sub, value) } }
                    ))
                    .labelsHidden()
                    .tint(theme.accent)
                    .accessibilityLabel("启用 \(sub.name)")
                    .accessibilityIdentifier("ruleSubs.toggle.\(sub.id)")
                }
            }
            HStack(spacing: 8) {
                Button {
                    Task { await check(sub) }
                } label: {
                    if isBusy {
                        ProgressView()
                    } else {
                        Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isBusy)
                .accessibilityIdentifier("ruleSubs.check.\(sub.id)")
                if let outcome {
                    Text(outcomeMessage(outcome))
                        .font(.caption2)
                        .foregroundStyle(outcome.error != nil ? .red : theme.textSecondary)
                        .lineLimit(2)
                        .accessibilityIdentifier("ruleSubs.outcome.\(sub.id)")
                }
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture {
            editingSub = sub
        }
        .accessibilityIdentifier("ruleSubs.row.\(sub.id)")
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                deleteAnchorPoint = rowAnchorCache["\(sub.id)"]
                pendingDelete = sub
            } label: {
                Label("删除", systemImage: "trash")
            }
            Button {
                editingSub = sub
            } label: {
                Label("编辑", systemImage: "pencil")
            }
            .tint(.blue)
        }
        .contextMenu {
            Button {
                Task { await check(sub) }
            } label: {
                Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
            }
            Button {
                editingSub = sub
            } label: {
                Label("编辑", systemImage: "pencil")
            }
            Button {
                UIPasteboard.general.string = sub.url
            } label: {
                Label("复制链接", systemImage: "doc.on.doc")
            }
            Divider()
            Button(role: .destructive) {
                deleteAnchorPoint = rowAnchorCache["\(sub.id)"]
                pendingDelete = sub
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    @State private var editingSub: RuleSub?

    private func typeLabel(_ type: Int) -> String {
        switch type {
        case 0: "书源"
        case 1: "订阅源"
        case 2: "替换规则"
        default: "未知"
        }
    }

    private func typeIcon(_ type: Int) -> String {
        switch type {
        case 0: "square.stack.3d.up"
        case 1: "dot.radiowaves.up.forward"
        case 2: "wand.and.stars"
        default: "questionmark"
        }
    }

    private func scheduleText(_ sub: RuleSub) -> String {
        let auto = sub.autoUpdate
            ? "自动更新：每 \(sub.updateInterval) 小时\(sub.silentUpdate ? "（静默）" : "（需确认）")"
            : "自动更新：关闭"
        let last = sub.update > 0
            ? "上次更新 \(Date(timeIntervalSince1970: Double(sub.update) / 1000).formatted(date: .abbreviated, time: .shortened))"
            : "尚未更新"
        return "\(auto) · \(last)"
    }

    private func outcomeMessage(_ outcome: RuleSubUpdateOutcome) -> String {
        if let error = outcome.error { return "失败：\(error)" }
        return outcome.message
    }

    private func advancePendingQueue() {
        guard !pendingQueue.isEmpty else { return }
        let next = pendingQueue.removeFirst()
        if let plan = next.plan, next.hasPendingChanges, let sub = app.ruleSubs.first(where: { $0.id == next.subID }) {
            confirmAnchorPoint = rowAnchorCache["\(sub.id)"]
            pendingConfirm = RuleSubPendingConfirm(sub: sub, plan: plan)
        } else {
            advancePendingQueue()
        }
    }

    // MARK: - Actions

    private func setEnabled(_ sub: RuleSub, _ enabled: Bool) async {
        var updated = sub
        updated.enabled = enabled
        do {
            _ = try await app.saveRuleSub(updated)
        } catch {
            alertMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
        }
    }

    private func delete(_ sub: RuleSub) async {
        pendingDelete = nil
        do {
            try await app.deleteRuleSub(id: sub.id)
            outcomes[sub.id] = nil
            statusMessage = "已删除规则订阅「\(sub.name)」"
        } catch {
            alertMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
        }
    }

    private func check(_ sub: RuleSub) async {
        guard !busyIDs.contains(sub.id) else { return }
        busyIDs.insert(sub.id)
        defer { busyIDs.remove(sub.id) }
        do {
            let plan = try await app.checkRuleSubUpdate(sub)
            if plan.hasChanges && !sub.silentUpdate {
                confirmAnchorPoint = rowAnchorCache["\(sub.id)"]
                pendingConfirm = RuleSubPendingConfirm(sub: sub, plan: plan)
                outcomes[sub.id] = RuleSubUpdateOutcome(
                    subID: sub.id, subName: sub.name, plan: plan, applied: false, silent: false,
                    message: "发现 \(plan.changeCount) 项更新，等待确认", error: nil
                )
            } else {
                let outcome = try await app.applyRuleSubPlan(plan, to: sub, silent: sub.silentUpdate && plan.hasChanges)
                outcomes[sub.id] = outcome
                statusMessage = "「\(sub.name)」\(outcome.message)"
            }
        } catch is CancellationError {
            return
        } catch {
            let message = (error as? LegadoError)?.userMessage ?? error.localizedDescription
            outcomes[sub.id] = RuleSubUpdateOutcome(
                subID: sub.id, subName: sub.name, plan: nil, applied: false, silent: false, message: "检查失败", error: message
            )
        }
    }

    private func applyPending(_ item: RuleSubPendingConfirm) async {
        pendingConfirm = nil
        busyIDs.insert(item.sub.id)
        defer { busyIDs.remove(item.sub.id) }
        do {
            let outcome = try await app.applyRuleSubPlan(item.plan, to: item.sub, silent: false)
            outcomes[item.sub.id] = outcome
            statusMessage = "「\(item.sub.name)」\(outcome.message)"
        } catch {
            let message = (error as? LegadoError)?.userMessage ?? error.localizedDescription
            outcomes[item.sub.id] = RuleSubUpdateOutcome(
                subID: item.sub.id, subName: item.sub.name, plan: item.plan, applied: false, silent: false, message: "应用失败", error: message
            )
        }
        advancePendingQueue()
    }

    private func checkAll() async {
        guard !isCheckingAll else { return }
        isCheckingAll = true
        defer { isCheckingAll = false }
        for sub in app.ruleSubs where sub.enabled {
            await check(sub)
            if pendingConfirm != nil { break }
        }
    }

    private func runAuto() async {
        let results = await app.runAutoRuleSubUpdates()
        for result in results {
            outcomes[result.subID] = result
            if result.hasPendingChanges, let plan = result.plan, let sub = app.ruleSubs.first(where: { $0.id == result.subID }) {
                if pendingConfirm == nil {
                    confirmAnchorPoint = rowAnchorCache["\(sub.id)"]
                    pendingConfirm = RuleSubPendingConfirm(sub: sub, plan: plan)
                } else {
                    pendingQueue.append(result)
                }
            } else if result.error == nil, result.applied {
                statusMessage = "「\(result.subName)」\(result.message)"
            }
        }
    }
}

// MARK: - Editor

/// 规则订阅编辑页：名称、链接、类型（书源/订阅源/替换规则）、启用、自动更新、静默更新、间隔、JS 预处理、显示规则、绑定源。
struct RuleSubEditorView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.legadoTheme) private var theme

    @State private var draft: RuleSub
    private let isNew: Bool
    @State private var intervalText: String
    @State private var orderText: String
    @State private var errorMessage: String?
    @State private var isSaving = false

    init(sub: RuleSub?) {
        if let sub {
            _draft = State(initialValue: sub)
            _intervalText = State(initialValue: String(sub.updateInterval))
            _orderText = State(initialValue: String(sub.customOrder))
            isNew = false
        } else {
            _draft = State(initialValue: RuleSub(id: 0, name: "", url: ""))
            _intervalText = State(initialValue: "24")
            _orderText = State(initialValue: "0")
            isNew = true
        }
    }

    var body: some View {
        Form {
            Section("基础") {
                TextField("规则订阅名称", text: $draft.name)
                    .accessibilityIdentifier("ruleSubEditor.name")
                TextField("链接 URL（返回对应类型的 JSON 数组）", text: $draft.url, axis: .vertical)
                    .font(.footnote.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .lineLimit(1...4)
                    .accessibilityIdentifier("ruleSubEditor.url")
                Picker("更新类型", selection: $draft.type) {
                    Label("书源", systemImage: "square.stack.3d.up").tag(0)
                    Label("订阅源", systemImage: "dot.radiowaves.up.forward").tag(1)
                    Label("替换规则", systemImage: "wand.and.stars").tag(2)
                }
                .accessibilityIdentifier("ruleSubEditor.type")
                Toggle("启用", isOn: $draft.enabled)
                    .accessibilityIdentifier("ruleSubEditor.enabled")
                HStack {
                    Text("排序 customOrder")
                    Spacer()
                    TextField("0", text: $orderText)
                        .keyboardType(.numbersAndPunctuation)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 80)
                        .accessibilityIdentifier("ruleSubEditor.order")
                }
            }

            Section {
                Toggle("自动更新 autoUpdate", isOn: $draft.autoUpdate)
                    .accessibilityIdentifier("ruleSubEditor.autoUpdate")
                Toggle("静默更新 silentUpdate（发现更新直接写入，不弹确认）", isOn: $draft.silentUpdate)
                    .accessibilityIdentifier("ruleSubEditor.silentUpdate")
                HStack {
                    Text("更新间隔（小时）")
                    Spacer()
                    TextField("24", text: $intervalText)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 70)
                        .accessibilityIdentifier("ruleSubEditor.interval")
                }
                if draft.update > 0 {
                    LabeledContent("上次更新时间", value: Date(timeIntervalSince1970: Double(draft.update) / 1000).formatted(date: .abbreviated, time: .shortened))
                }
            } header: {
                Text("自动更新")
            } footer: {
                Text("自动更新仅在「启用」「自动更新」且间隔 > 0 时生效：到期后启动时静默订阅直接写入，其他订阅在进入规则订阅页时检查并等待确认；间隔为 0 时不自动触发。")
            }

            Section {
                ruleField("预处理 JS（访问链接前执行：返回 URL 改写请求，返回 JSON 直接作为响应）", text: opt(\.js), id: "ruleSubEditor.js")
                ruleField("显示规则 showRule（预留）", text: opt(\.showRule), id: "ruleSubEditor.showRule")
                ruleField("绑定源 sourceUrl（预留，供 JS 引用源变量）", text: opt(\.sourceUrl), id: "ruleSubEditor.sourceUrl")
            } header: {
                Text("高级")
            }

            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("ruleSubEditor.error")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(theme.background)
        .navigationTitle(isNew ? "新建规则订阅" : "编辑规则订阅")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { save() }
                    .disabled(isSaving)
                    .accessibilityIdentifier("ruleSubEditor.save")
            }
        }
    }

    private func ruleField(_ title: String, text: Binding<String>, id: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("", text: text, axis: .vertical)
                .font(.footnote.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .lineLimit(1...5)
                .accessibilityIdentifier(id)
        }
    }

    private func opt(_ keyPath: WritableKeyPath<RuleSub, String?>) -> Binding<String> {
        Binding(
            get: { draft[keyPath: keyPath] ?? "" },
            set: { draft[keyPath: keyPath] = $0.isEmpty ? nil : $0 }
        )
    }

    private func save() {
        let interval = Int(intervalText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        let order = Int(orderText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        guard interval >= 0 else { errorMessage = "更新间隔不能为负数"; return }
        draft.updateInterval = interval
        draft.customOrder = order
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                _ = try await app.saveRuleSub(draft)
                dismiss()
            } catch {
                errorMessage = (error as? LegadoError)?.userMessage ?? error.localizedDescription
            }
        }
    }
}

#Preview {
    NavigationStack {
        RuleSubListView()
            .environment(AppEnvironment())
            .legadoTheme(.light)
    }
}
