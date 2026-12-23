import SwiftUI
import UniformTypeIdentifiers
import LegadoCore
import LegadoUI

/// 主题导入导出分享（Phase 9）：
/// - 导出当前主题包（JSON，含选中主题与可导出主题列表）并分享 / 存储；
/// - 从文件或粘贴文本导入主题包（导出包 / 主题数组 / 单主题对象），导入后立即切换为当前主题。
struct ThemeArchiveView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme

    @State private var exportText: String?
    @State private var pasteText = ""
    @State private var status: String?
    @State private var errorMessage: String?
    @State private var showImporter = false

    var body: some View {
        List {
            currentSection
            exportSection
            importSection
            pasteSection
            if let status {
                Section("状态") {
                    Text(status)
                        .font(.footnote)
                        .foregroundStyle(.green)
                        .accessibilityIdentifier("themeArchive.status")
                }
            }
            if let errorMessage {
                Section("错误") {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("themeArchive.error")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(theme.background)
        .navigationTitle("主题导入导出")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json, .plainText, .text]) { result in
            handleFileImport(result)
        }
    }

    // MARK: - Sections

    private var currentSection: some View {
        Section("当前主题") {
            let current = app.currentThemeConfig
            HStack(spacing: 12) {
                ThemeSwatch(theme: current)
                VStack(alignment: .leading, spacing: 3) {
                    Text(current.themeName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.textPrimary)
                    Text("主色 \(current.primaryColor) · 强调 \(current.accentColor)")
                        .font(.caption.monospaced())
                        .foregroundStyle(theme.textSecondary)
                    Text("背景 \(current.backgroundColor) · 底栏 \(current.bottomBackground)")
                        .font(.caption.monospaced())
                        .foregroundStyle(theme.textSecondary)
                }
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("themeArchive.current")
            Text("可导出主题：\(app.exportableThemes.map(\.themeName).joined(separator: "、"))")
                .font(.caption)
                .foregroundStyle(theme.textSecondary)
        }
    }

    private var exportSection: some View {
        Section {
            Button {
                exportArchive()
            } label: {
                Label("生成主题包（JSON）", systemImage: "square.and.arrow.down")
            }
            .accessibilityIdentifier("themeArchive.export")
            if let exportText {
                ShareLink(item: exportText, preview: SharePreview("阅读主题包", image: Image(systemName: "paintpalette"))) {
                    Label("分享主题包", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("themeArchive.share")
                Text(exportText)
                    .font(.caption.monospaced())
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(6)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("themeArchive.preview")
            }
        } header: {
            Text("导出与分享")
        } footer: {
            Text("主题包含名称、日间/夜间标记与主色、强调色、背景色、底栏色。可分享给其他设备粘贴导入，或存入文件。")
        }
    }

    private var importSection: some View {
        Section {
            Button {
                showImporter = true
            } label: {
                Label("从文件导入主题 JSON", systemImage: "square.and.arrow.up.on.square")
            }
            .accessibilityIdentifier("themeArchive.import")
        } header: {
            Text("从文件导入")
        } footer: {
            Text("支持导出包、主题数组或单个主题对象；导入后写入自定义主题并切换为当前主题，非法颜色或空名称会被拒绝。")
        }
    }

    private var pasteSection: some View {
        Section("粘贴导入") {
            TextEditor(text: $pasteText)
                .font(.caption.monospaced())
                .scrollContentBackground(.hidden)
                .frame(minHeight: 110)
                .padding(6)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(theme.separator, lineWidth: 0.5))
                .accessibilityIdentifier("themeArchive.paste")
            Button {
                importTheme(text: pasteText)
            } label: {
                Label("导入粘贴的主题", systemImage: "doc.on.clipboard")
            }
            .disabled(pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("themeArchive.paste.import")
        }
    }

    // MARK: - Actions

    private func exportArchive() {
        do {
            exportText = try app.exportThemeArchiveString()
            status = "已生成主题包：\(app.exportableThemes.count) 个主题（当前 \(app.currentThemeConfig.themeName)）"
            errorMessage = nil
        } catch {
            errorMessage = "导出失败：\((error as? LegadoError)?.userMessage ?? error.localizedDescription)"
        }
    }

    private func handleFileImport(_ result: Result<URL, Error>) {
        switch result {
        case .failure(let error):
            if (error as? CocoaError)?.code == .userCancelled { return }
            errorMessage = "读取文件失败：\(error.localizedDescription)"
        case .success(let url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                let summary = try app.importThemeArchiveSummary(data)
                status = "已导入主题：\(summary.selected.themeName)（文件中共 \(summary.count) 个主题，来源 \(url.lastPathComponent)）"
                errorMessage = nil
            } catch {
                errorMessage = "导入失败：\((error as? LegadoError)?.userMessage ?? error.localizedDescription)"
            }
        }
    }

    private func importTheme(text: String) {
        do {
            let imported = try app.importThemeArchive(text: text)
            status = "已导入并切换到主题：\(imported.themeName)"
            errorMessage = nil
        } catch {
            errorMessage = "导入失败：\((error as? LegadoError)?.userMessage ?? error.localizedDescription)"
        }
    }
}

/// 主题色板预览：底栏 / 背景 / 主色 / 强调色四条色块。
struct ThemeSwatch: View {
    let theme: ThemeConfig

    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color(hex: theme.backgroundColor) ?? .gray)
            .frame(width: 52, height: 52)
            .overlay(alignment: .leading) {
                HStack(spacing: 0) {
                    Rectangle().fill(Color(hex: theme.primaryColor) ?? .blue).frame(width: 13)
                    Rectangle().fill(Color(hex: theme.accentColor) ?? .red).frame(width: 13)
                }
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .padding(4)
            }
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Color(hex: theme.bottomBackground) ?? .gray)
                    .frame(height: 12)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .padding(.horizontal, 4)
                    .padding(.bottom, 4)
            }
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5)
            )
            .accessibilityHidden(true)
    }
}
