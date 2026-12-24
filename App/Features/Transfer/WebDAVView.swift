import SwiftUI
import LegadoCore
import LegadoTransfer
import LegadoUI

/// WebDAV 服务器、备份上传/恢复、阅读进度同步。
struct WebDAVView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme

    @State private var editingServer: Server?
    @State private var busy = false
    @State private var confirmRemoteRestore: WebDAVResource?
    @State private var restoreAnchorPoint: CGPoint?
    @State private var rowAnchorCache = AnchoredPopoverRowCache()

    var body: some View {
        GeometryReader { geometry in
            webDAVList(geometry: geometry)
        }
        .coordinateSpace(name: "webDAVList")
    }

    private func webDAVList(geometry: GeometryProxy) -> some View {
        let placement = AnchoredPopoverPlacement(midPoint: restoreAnchorPoint, in: geometry.size)
        return List {
            Section {
                if app.webDavServers.isEmpty {
                    Text("还没有 WebDAV 服务器。点击右上角「添加」填写地址与账号。")
                        .font(.footnote)
                        .foregroundStyle(theme.textSecondary)
                }
                ForEach(app.webDavServers) { server in
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(server.name.isEmpty ? "未命名服务器" : server.name)
                                .font(.subheadline.weight(.semibold))
                            Text(server.url)
                                .font(.caption)
                                .foregroundStyle(theme.textSecondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if app.settings.webDavServerId == server.id {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(theme.accent)
                        } else {
                            Button("使用") { app.updateSettings { $0.webDavServerId = server.id } }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                        Button {
                            editingServer = server
                        } label: {
                            Image(systemName: "pencil")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("编辑服务器")
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            Task { await app.deleteWebDavServer(id: server.id) }
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                }
                Button {
                    editingServer = Server(id: 0, name: "", url: "")
                } label: {
                    Label("添加 WebDAV 服务器", systemImage: "plus")
                }
                .accessibilityIdentifier("webdav.add")
            } header: {
                Text("服务器")
            }

            Section {
                TextField("备份目录（默认 legado）", text: directoryBinding)
                Toggle("自动备份到 WebDAV", isOn: boolBinding(\.webDavAutoBackup))
                Toggle("自动上传书籍快照", isOn: boolBinding(\.webDavAutoUploadBook))
                Toggle("自动恢复书籍快照", isOn: boolBinding(\.webDavAutoRestoreBook))
                Toggle("同步阅读进度", isOn: boolBinding(\.syncBookProgress))
                Toggle("增强同步（附带书籍元数据）", isOn: boolBinding(\.syncBookProgressPlus))
            } header: {
                Text("同步设置")
            } footer: {
                Text("进度同步使用服务器的 sync 目录；备份使用 backup 目录。增强同步会在进度中附带书名/作者等元数据，便于多设备间匹配。")
            }

            Section {
                Button("上传备份到 WebDAV") {
                    Task {
                        busy = true
                        _ = await app.uploadBackupToWebDAV()
                        busy = false
                    }
                }
                .disabled(app.selectedWebDavServer == nil || busy)
                .accessibilityIdentifier("webdav.uploadBackup")
                HStack {
                    Button("刷新远端备份") {
                        Task { await app.refreshWebDavRemoteBackups() }
                    }
                    Spacer()
                    Button("清理旧备份") {
                        Task { await app.pruneWebDavBackups() }
                    }
                }
                ForEach(app.webDavRemoteBackups.filter { !$0.isDirectory }) { resource in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(resource.name)
                                .font(.subheadline)
                                .lineLimit(1)
                            Text(transferByteText(resource.size))
                                .font(.caption2)
                                .foregroundStyle(theme.textSecondary)
                        }
                        Spacer()
                        Button("恢复") {
                            restoreAnchorPoint = rowAnchorCache[resource.name]
                            confirmRemoteRestore = resource
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .anchoredPopoverRow(resource.name, in: "webDAVList", cache: rowAnchorCache)
                }
            } header: {
                Text("WebDAV 备份")
            }

            Section {
                Button("上传当前阅读进度") {
                    Task { _ = await app.uploadProgressToWebDAV() }
                }
                .disabled(app.selectedWebDavServer == nil)
                Button("下载并合并远端进度") {
                    Task { _ = await app.mergeProgressFromWebDAV() }
                }
                .disabled(app.selectedWebDavServer == nil)
            } header: {
                Text("阅读进度同步")
            } footer: {
                Text("冲突默认按阅读时间较新者（keepLatest）；合并结果会写回本机书架并上传。")
            }

            if let message = app.transferMessage {
                Section {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(theme.textSecondary)
                        .accessibilityIdentifier("webdav.message")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(theme.background)
        .navigationTitle("WebDAV 同步")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editingServer = Server(id: 0, name: "", url: "")
                } label: {
                    Label("添加服务器", systemImage: "plus")
                }
            }
        }
        .task { await app.reloadWebDavServers() }
        .sheet(item: $editingServer) { server in
            WebDAVServerEditor(server: server)
                .environment(app)
        }
        .popover(
            isPresented: restorePresented,
            attachmentAnchor: placement.anchor,
            arrowEdge: placement.arrowEdge
        ) {
            if let resource = confirmRemoteRestore {
                AnchoredConfirmPopover(
                    title: "从远端恢复这份备份？",
                    subject: resource.name,
                    message: "将下载备份并覆盖本机对应数据表。",
                    confirmTitle: "恢复 \(resource.name)",
                    onCancel: { dismissRestore() },
                    onConfirm: {
                        let name = resource.name
                        dismissRestore()
                        Task { _ = await app.restoreWebDavBackup(named: name) }
                    }
                )
                .presentationCompactAdaptation(.popover)
            }
        }
    }

    private var restorePresented: Binding<Bool> {
        Binding(
            get: { confirmRemoteRestore != nil },
            set: { isPresented in if !isPresented { dismissRestore() } }
        )
    }

    private func dismissRestore() {
        confirmRemoteRestore = nil
        restoreAnchorPoint = nil
    }

    private var directoryBinding: Binding<String> {
        Binding(
            get: { app.settings.webDavDirectory },
            set: { newValue in app.updateSettings { $0.webDavDirectory = newValue } }
        )
    }

    private func boolBinding(_ keyPath: WritableKeyPath<AppSettings, Bool>) -> Binding<Bool> {
        Binding(
            get: { app.settings[keyPath: keyPath] },
            set: { newValue in app.updateSettings { $0[keyPath: keyPath] = newValue } }
        )
    }
}

private struct WebDAVServerEditor: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State var server: Server

    var body: some View {
        NavigationStack {
            Form {
                Section("服务器") {
                    TextField("名称", text: $server.name)
                    TextField("地址（https://dav.example.com）", text: $server.url)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("用户名", text: Binding(get: { server.username ?? "" }, set: { server.username = $0 }))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("密码", text: Binding(get: { server.password ?? "" }, set: { server.password = $0 }))
                }
                Section {
                    Text("地址需带 http/https 前缀。保存后可在此页顶部选择该服务器并上传备份。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle(server.id == 0 ? "添加 WebDAV" : "编辑 WebDAV")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        Task {
                            if await app.saveWebDavServer(server) { dismiss() }
                        }
                    }
                    .disabled(server.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
