import SwiftUI
import UniformTypeIdentifiers
import LegadoCore
import LegadoUI

/// 朗读引擎管理（听书）：内置系统 TTS + 自定义 HTTP 朗读引擎列表（选择/增删改/导入导出）与音频缓存管理。
struct TTSEngineListView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme
    @State private var importerPresented = false
    @State private var editorTarget: EditorTarget?
    @State private var alertMessage: String?
    @State private var cacheStats: (count: Int, bytes: Int64) = (0, 0)
    @State private var pendingDelete: HttpTTS?
    @State private var deleteAnchorPoint: CGPoint?
    @State private var rowAnchorCache = AnchoredPopoverRowCache()

    private struct EditorTarget: Identifiable {
        let id = UUID()
        var engine: HttpTTS
    }

    private var exportText: String {
        guard let data = try? app.exportHttpTTSEnginesData(),
              let text = String(data: data, encoding: .utf8) else { return "[]" }
        return text
    }

    var body: some View {
        GeometryReader { geometry in
            ttsEngineList(geometry: geometry)
        }
        .coordinateSpace(name: "ttsEngines")
    }

    private func ttsEngineList(geometry: GeometryProxy) -> some View {
        let placement = AnchoredPopoverPlacement(midPoint: deleteAnchorPoint, in: geometry.size)
        return List {
            systemSection
            httpSection
            cacheSection
        }
        .scrollContentBackground(.hidden)
        .background(theme.background)
        .navigationTitle("朗读引擎")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    editorTarget = EditorTarget(engine: HttpTTS(id: 0, name: "", url: ""))
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("新增朗读引擎")
                .accessibilityIdentifier("ttsEngines.add")
                Button {
                    importerPresented = true
                } label: {
                    Image(systemName: "square.and.arrow.down")
                }
                .accessibilityLabel("导入朗读引擎")
                .accessibilityIdentifier("ttsEngines.import")
                ShareLink(item: exportText) {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("导出朗读引擎")
                .accessibilityIdentifier("ttsEngines.export")
            }
        }
        .fileImporter(
            isPresented: $importerPresented,
            allowedContentTypes: [.json, .plainText, .text],
            allowsMultipleSelection: false
        ) { result in
            handleImport(result)
        }
        .sheet(item: $editorTarget) { target in
            TTSEngineEditorView(engine: target.engine)
        }
        .popover(
            isPresented: deletePresented,
            attachmentAnchor: placement.anchor,
            arrowEdge: placement.arrowEdge
        ) {
            if let engine = pendingDelete {
                AnchoredConfirmPopover(
                    title: "删除朗读引擎",
                    subject: engine.name,
                    message: "删除后如需再次使用，需要重新添加或导入。",
                    confirmTitle: "删除",
                    onCancel: { dismissDelete() },
                    onConfirm: {
                        let deleting = engine
                        dismissDelete()
                        Task { await delete(deleting) }
                    }
                )
                .presentationCompactAdaptation(.popover)
            }
        }
        .alert("提示", isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("好") { alertMessage = nil }
                .accessibilityIdentifier("ttsEngines.alert.ok")
        } message: {
            Text(alertMessage ?? "")
        }
        .task {
            cacheStats = await app.audioCacheStats()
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

    private var systemSection: some View {
        Section {
            Button {
                app.selectSpeechEngine(.system)
            } label: {
                systemRowLabel
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("ttsEngines.useSystem")
        } header: {
            Text("内置引擎")
        }
    }

    private var systemRowLabel: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform")
                .foregroundStyle(theme.accent)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text("系统朗读")
                    .foregroundStyle(theme.textPrimary)
                Text("iOS 系统 TTS（AVSpeechSynthesizer）")
                    .font(.caption)
                    .foregroundStyle(theme.textSecondary)
            }
            Spacer()
            if app.settings.ttsEngine.isEmpty {
                Image(systemName: "checkmark")
                    .foregroundStyle(theme.accent)
            }
        }
    }

    private var httpSection: some View {
        Section {
            if app.httpTTSEngines.isEmpty {
                Text("尚未添加 HTTP 朗读引擎。可点击右上角「+」新增，或从 JSON 导入。")
                    .font(.footnote)
                    .foregroundStyle(theme.textSecondary)
                    .accessibilityIdentifier("ttsEngines.empty")
            } else {
                ForEach(app.httpTTSEngines) { engine in
                    engineRow(engine)
                        .anchoredPopoverRow("\(engine.id)", in: "ttsEngines", cache: rowAnchorCache)
                }
            }
        } header: {
            Text("HTTP 朗读引擎（\(app.httpTTSEngines.count)）")
        } footer: {
            Text("HTTP 引擎支持 URL 模板变量 {{speakText}} / {{speakSpeed}}、@js: 与请求选项 JSON；每个引擎可配置请求头、登录信息与段落间隔。")
        }
    }

    private var cacheSection: some View {
        Section {
            LabeledContent("缓存文件", value: "\(cacheStats.count) 个 · \(Self.formatBytes(cacheStats.bytes))")
                .accessibilityIdentifier("ttsEngines.cacheStats")
            Button("清理音频缓存") {
                Task {
                    await app.clearAudioCache()
                    cacheStats = await app.audioCacheStats()
                    alertMessage = "音频缓存已清理"
                }
            }
            .accessibilityIdentifier("ttsEngines.clearCache")
        } header: {
            Text("音频缓存")
        } footer: {
            Text("下载模式的 HTTP TTS 音频按引擎与文本缓存到本地，离线时可回放；缓存损坏会自动清除并重新下载；流式模式不落盘。")
        }
    }

    private func engineRow(_ engine: HttpTTS) -> some View {
        let selected = app.selectedSpeechEngine().engineID == engine.id
        return Button {
            app.selectSpeechEngine(.http(engine))
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "waveform.badge.mic")
                    .foregroundStyle(theme.accent)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(engine.name.isEmpty ? "未命名引擎" : engine.name)
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)
                    Text(engine.url)
                        .font(.caption)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                    Text("\(engine.contentType ?? "audio/mpeg") · 段落间隔 \(engine.pauseDuration ?? 0) ms")
                        .font(.caption2)
                        .foregroundStyle(theme.textSecondary)
                }
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(theme.accent)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("ttsEngines.use.\(engine.id)")
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                deleteAnchorPoint = rowAnchorCache["\(engine.id)"]
                pendingDelete = engine
            } label: {
                Label("删除", systemImage: "trash")
            }
            .accessibilityIdentifier("ttsEngines.delete.\(engine.id)")
            Button {
                editorTarget = EditorTarget(engine: engine)
            } label: {
                Label("编辑", systemImage: "pencil")
            }
            .tint(.orange)
            .accessibilityIdentifier("ttsEngines.edit.\(engine.id)")
        }
    }

    private func delete(_ engine: HttpTTS) async {
        do {
            try await app.deleteHttpTTS(id: engine.id)
        } catch {
            alertMessage = "删除失败：\((error as? LegadoError)?.userMessage ?? error.localizedDescription)"
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                Task {
                    do {
                        let summary = try await app.importHttpTTSEngines(data: data)
                        alertMessage = "导入完成：新增 \(summary.imported) 个，更新 \(summary.updated) 个"
                    } catch {
                        alertMessage = "导入失败：\((error as? LegadoError)?.userMessage ?? error.localizedDescription)"
                    }
                }
            } catch {
                alertMessage = "读取文件失败：\(error.localizedDescription)"
            }
        case .failure(let error):
            alertMessage = "导入失败：\(error.localizedDescription)"
        }
    }

    static func formatBytes(_ bytes: Int64) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.1f KB", Double(bytes) / 1024) }
        return String(format: "%.1f MB", Double(bytes) / 1024 / 1024)
    }
}

// MARK: - 引擎编辑表单

struct TTSEngineEditorView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var draft: HttpTTS
    @State private var errorMessage: String?
    @State private var isSaving = false

    init(engine: HttpTTS) {
        _draft = State(initialValue: engine)
    }

    private var isNew: Bool { draft.id <= 0 }

    var body: some View {
        NavigationStack {
            Form {
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("ttsEngine.error")
                    }
                }
                Section("基本信息") {
                    TextField("名称", text: $draft.name)
                        .accessibilityIdentifier("ttsEngine.name")
                    TextField("URL 模板（支持 {{speakText}}、{{speakSpeed}}、@js:）", text: $draft.url, axis: .vertical)
                        .lineLimit(3...8)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("ttsEngine.url")
                    TextField("Content-Type", text: optionalBinding(\.contentType))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("ttsEngine.contentType")
                    Stepper(
                        "段落间隔：\(draft.pauseDuration ?? 0) ms",
                        value: Binding(
                            get: { draft.pauseDuration ?? 0 },
                            set: { draft.pauseDuration = min(max(0, $0), 10_000) }
                        ),
                        in: 0...5_000, step: 100
                    )
                    .accessibilityIdentifier("ttsEngine.pauseDuration")
                    TextField("并发间隔（concurrentRate，可选）", text: optionalBinding(\.concurrentRate))
                        .accessibilityIdentifier("ttsEngine.concurrentRate")
                }

                Section {
                    TextField("请求头（JSON，如 {\"User-Agent\":\"...\"}）", text: optionalBinding(\.header), axis: .vertical)
                        .lineLimit(2...5)
                        .accessibilityIdentifier("ttsEngine.header")
                    TextField("登录信息（JSON，模板可用 source.getLoginInfoMap()）", text: optionalBinding(\.loginInfo), axis: .vertical)
                        .lineLimit(2...5)
                        .accessibilityIdentifier("ttsEngine.loginInfo")
                    TextField("登录头（JSON，并入请求头）", text: optionalBinding(\.loginHeader), axis: .vertical)
                        .lineLimit(2...5)
                        .accessibilityIdentifier("ttsEngine.loginHeader")
                    TextField("登录 URL / 脚本（loginUrl，可选）", text: optionalBinding(\.loginUrl), axis: .vertical)
                        .lineLimit(1...4)
                        .accessibilityIdentifier("ttsEngine.loginUrl")
                    TextField("登录校验 / 界面（loginUi / loginCheckJs，可选）", text: optionalBinding(\.loginUi), axis: .vertical)
                        .lineLimit(1...4)
                        .accessibilityIdentifier("ttsEngine.loginUi")
                    TextField("登录校验（loginCheckJs，可选）", text: optionalBinding(\.loginCheckJs), axis: .vertical)
                        .lineLimit(1...4)
                        .accessibilityIdentifier("ttsEngine.loginCheckJs")
                } header: {
                    Text("请求头与登录")
                } footer: {
                    Text("登录信息与登录头会在模板求值前注入（source.getLoginInfoMap() / source.getHeaderMap()）；登录脚本字段完整保留用于导入导出。")
                }

                Section("高级") {
                    TextField("JS Lib（函数库，如 function makeUrl(text, speed){...}）", text: optionalBinding(\.jsLib), axis: .vertical)
                        .lineLimit(2...6)
                        .accessibilityIdentifier("ttsEngine.jsLib")
                    Toggle("启用 Cookie", isOn: Binding(
                        get: { draft.enabledCookieJar ?? true },
                        set: { draft.enabledCookieJar = $0 }
                    ))
                    .accessibilityIdentifier("ttsEngine.cookie")
                }
            }
            .navigationTitle(isNew ? "新增朗读引擎" : "编辑朗读引擎")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .accessibilityIdentifier("ttsEngine.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(isSaving)
                        .accessibilityIdentifier("ttsEngine.save")
                }
            }
        }
    }

    private func optionalBinding(_ keyPath: WritableKeyPath<HttpTTS, String?>) -> Binding<String> {
        Binding(
            get: { draft[keyPath: keyPath] ?? "" },
            set: { draft[keyPath: keyPath] = $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        )
    }

    private func save() {
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = draft.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            errorMessage = "请填写引擎名称"
            return
        }
        guard !url.isEmpty else {
            errorMessage = "请填写 URL 模板"
            return
        }
        draft.name = name
        draft.url = url
        if let pause = draft.pauseDuration {
            draft.pauseDuration = min(max(0, pause), 10_000)
        }
        isSaving = true
        errorMessage = nil
        Task {
            do {
                _ = try await app.saveHttpTTS(draft)
                dismiss()
            } catch {
                errorMessage = "保存失败：\((error as? LegadoError)?.userMessage ?? error.localizedDescription)"
                isSaving = false
            }
        }
    }
}
