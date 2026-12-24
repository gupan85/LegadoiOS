import SwiftUI
import LegadoCore
import LegadoTransfer
import LegadoUI

/// 本地备份 / 恢复（ZIP，可选 AES-GCM 加密）与自动备份保留策略。
struct BackupView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme

    @State private var password = ""
    @State private var restorePassword = ""
    @State private var backups: [LocalBackupFile] = []
    @State private var busy = false
    @State private var confirmingRestore: LocalBackupFile?
    @State private var restoreAnchorPoint: CGPoint?
    @State private var rowAnchorCache = AnchoredPopoverRowCache()

    var body: some View {
        GeometryReader { geometry in
            backupList(geometry: geometry)
        }
        .coordinateSpace(name: "backupList")
    }

    private func backupList(geometry: GeometryProxy) -> some View {
        let placement = AnchoredPopoverPlacement(midPoint: restoreAnchorPoint, in: geometry.size)
        return List {
            Section {
                SecureField("加密密码（留空表示不加密）", text: $password)
                    .textContentType(.newPassword)
                    .accessibilityIdentifier("backup.password")
                Button {
                    Task {
                        busy = true
                        let value = password.trimmingCharacters(in: .whitespacesAndNewlines)
                        _ = await app.createLocalBackup(password: value.isEmpty ? nil : value)
                        backups = app.localBackupFiles()
                        busy = false
                    }
                } label: {
                    Label("立即备份", systemImage: "archivebox")
                }
                .disabled(busy)
                .accessibilityIdentifier("backup.create")
                if busy {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在生成备份…").foregroundStyle(theme.textSecondary)
                    }
                }
            } header: {
                Text("新建本地备份")
            } footer: {
                Text("备份包含书架、标注、书源与订阅源、规则、历史、封面与背景、设置、Cookies 和源变量缓存。备份文件保存在 App 的 Application Support/Legado/Backups 下。")
            }

            Section {
                if backups.isEmpty {
                    Text("还没有本地备份")
                        .foregroundStyle(theme.textSecondary)
                } else {
                    ForEach(backups) { file in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(file.name)
                                .font(.subheadline.weight(.semibold))
                            Text("\(transferByteText(file.size)) · \(file.date.formatted(date: .numeric, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(theme.textSecondary)
                            HStack(spacing: 10) {
                                Button("恢复") {
                                    restoreAnchorPoint = rowAnchorCache[file.name]
                                    confirmingRestore = file
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .accessibilityIdentifier("backup.restore.\(file.name)")
                                Button("删除", role: .destructive) {
                                    app.deleteLocalBackup(file)
                                    backups = app.localBackupFiles()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .padding(.vertical, 2)
                        .anchoredPopoverRow(file.name, in: "backupList", cache: rowAnchorCache)
                    }
                }
                if !backups.contains(where: { _ in true }) || backups.isEmpty == false {
                    SecureField("恢复密码（仅加密备份需要）", text: $restorePassword)
                }
            } header: {
                Text("本地备份")
            }

            Section {
                Toggle("启用自动备份", isOn: boolBinding(\.autoBackupEnabled))
                    .accessibilityIdentifier("backup.auto.enabled")
                Stepper(value: intBinding(\.autoBackupIntervalDays), in: 1...30) {
                    Text("自动备份间隔：\(app.settings.autoBackupIntervalDays) 天")
                }
                Stepper(value: intBinding(\.backupMaxKeepCount), in: 1...50) {
                    Text("最多保留：\(app.settings.backupMaxKeepCount) 份")
                }
                Stepper(value: intBinding(\.backupMaxKeepDays), in: 1...365) {
                    Text("最长保留：\(app.settings.backupMaxKeepDays) 天")
                }
                Toggle("仅 Wi-Fi 备份", isOn: boolBinding(\.backupOnlyWifi))
                Toggle("加密备份", isOn: boolBinding(\.backupEncrypt))
                    .accessibilityIdentifier("backup.auto.encrypt")
                Button("检查并执行到期备份") {
                    Task {
                        _ = await app.runAutoBackupIfDue()
                        backups = app.localBackupFiles()
                    }
                }
            } header: {
                Text("自动备份")
            } footer: {
                Text("自动备份到期由后台任务与回到前台时触发；系统后台调度只保证近似时间。自动备份不保存密码，因此自动备份默认不加密。保留策略按份数和天数同时生效，最新一份永远保留。")
            }

            if let message = app.transferMessage {
                Section {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(theme.textSecondary)
                        .accessibilityIdentifier("backup.message")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(theme.background)
        .navigationTitle("备份与恢复")
        .navigationBarTitleDisplayMode(.inline)
        .task { backups = app.localBackupFiles() }
        .onAppear { backups = app.localBackupFiles() }
        .popover(
            isPresented: restorePresented,
            attachmentAnchor: placement.anchor,
            arrowEdge: placement.arrowEdge
        ) {
            if let file = confirmingRestore {
                AnchoredConfirmPopover(
                    title: "恢复到这份备份？",
                    subject: file.name,
                    message: "恢复会用备份内容覆盖对应数据表，建议先创建一份当前备份。",
                    confirmTitle: "恢复 \(file.name)",
                    onCancel: { dismissRestore() },
                    onConfirm: {
                        let file = file
                        dismissRestore()
                        Task {
                            busy = true
                            let value = restorePassword.isEmpty ? nil : restorePassword
                            _ = await app.restoreLocalBackup(file, password: value)
                            busy = false
                        }
                    }
                )
                .presentationCompactAdaptation(.popover)
            }
        }
    }

    private var restorePresented: Binding<Bool> {
        Binding(
            get: { confirmingRestore != nil },
            set: { isPresented in if !isPresented { dismissRestore() } }
        )
    }

    private func dismissRestore() {
        confirmingRestore = nil
        restoreAnchorPoint = nil
    }

    private func boolBinding(_ keyPath: WritableKeyPath<AppSettings, Bool>) -> Binding<Bool> {
        Binding(
            get: { app.settings[keyPath: keyPath] },
            set: { newValue in app.updateSettings { $0[keyPath: keyPath] = newValue } }
        )
    }

    private func intBinding(_ keyPath: WritableKeyPath<AppSettings, Int>) -> Binding<Int> {
        Binding(
            get: { app.settings[keyPath: keyPath] },
            set: { newValue in app.updateSettings { $0[keyPath: keyPath] = newValue } }
        )
    }
}
