import SwiftUI
import UniformTypeIdentifiers
import LegadoCore
import LegadoReader
import LegadoUI

/// 排版配置 zip 导入导出：导出当前全局排版为 `manifest.json + readconfig.json` 的 zip，
/// 或从文件导入排版包覆盖全局排版配置。
struct LayoutArchiveView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme
    @State private var exportURL: URL?
    @State private var status: String?
    @State private var errorMessage: String?
    @State private var showImporter = false

    private var config: ReadConfig { app.readerConfig }

    var body: some View {
        List {
            Section("当前全局排版") {
                Text(summary)
                    .font(.footnote)
                    .foregroundStyle(theme.textSecondary)
                    .accessibilityIdentifier("layoutArchive.summary")
            }
            Section {
                Button {
                    exportArchive()
                } label: {
                    Label("生成排版包（zip）", systemImage: "zipper.page")
                }
                .accessibilityIdentifier("layoutArchive.export")
                if let exportURL {
                    ShareLink(item: exportURL) {
                        Label("分享 / 存储排版包", systemImage: "square.and.arrow.up")
                    }
                    .accessibilityIdentifier("layoutArchive.share")
                }
            } header: {
                Text("导出")
            } footer: {
                Text("排版包内包含 manifest.json（格式/版本/时间/配置名）与 readconfig.json（完整排版配置：字体名、字号、行距、边距、页眉页脚模板、标点挤压等）。字体为系统字体名，背景为主题颜色字段，不含二进制资源。")
            }
            Section {
                Button {
                    showImporter = true
                } label: {
                    Label("从文件导入排版 zip", systemImage: "square.and.arrow.down.on.square")
                }
                .accessibilityIdentifier("layoutArchive.import")
            } header: {
                Text("导入")
            } footer: {
                Text("选择 .zip 文件；需包含 readconfig.json，可选 manifest.json 校验格式与版本。导入后覆盖全局排版配置，不修改各书独立排版配置。")
            }
            if let status {
                Section("状态") {
                    Text(status)
                        .font(.footnote)
                        .foregroundStyle(.green)
                        .accessibilityIdentifier("layoutArchive.status")
                }
            }
            if let errorMessage {
                Section("错误") {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("layoutArchive.error")
                }
            }
        }
        .navigationTitle("排版导入导出")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.zip, .json, .data]) { result in
            handleImport(result)
        }
    }

    private var summary: String {
        let compress = PunctuationCompressMode(key: config.punctuationCompress)
        return [
            "配置：\(config.name) · 字号 \(config.textSize)pt · 行距 \(config.lineSpacingExtra) · 段距 \(config.paragraphSpacing)",
            "标点：\(compress.title) · 悬挂\(config.hangingPunctuation ? "开" : "关") · 全角对齐\(config.textFullJustify ? "开" : "关")",
            "页眉：\(config.headerMode == 2 ? "关" : "开")（字号 \(config.tipTextSize)pt）· 页脚：\(config.footerMode == 0 ? "开" : "关")",
            "翻页：自动翻页间隔 \(config.autoPageInterval)s · 音量键\(config.volumeKeyPage ? "开" : "关") · 禁用点击\(config.disableTapTurn ? "开" : "关")"
        ].joined(separator: "\n")
    }

    private func exportArchive() {
        do {
            let data = try LayoutArchive.archive(config: config)
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("LegadoLayoutExports", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let url = directory.appendingPathComponent("layout-\(formatter.string(from: Date())).zip")
            try data.write(to: url, options: .atomic)
            exportURL = url
            status = "已生成排版包：\(url.lastPathComponent)（\(data.count) 字节，含 manifest.json / readconfig.json）"
            errorMessage = nil
        } catch {
            errorMessage = "导出失败：\(Self.message(error))"
        }
    }

    private func handleImport(_ result: Result<URL, Error>) {
        switch result {
        case .failure(let error):
            if (error as? CocoaError)?.code == .userCancelled { return }
            errorMessage = "导入失败：\(error.localizedDescription)"
        case .success(let url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                let imported = try LayoutArchive.parse(data)
                app.updateReaderConfig { $0 = imported }
                status = "已导入排版：\(imported.name)（字号 \(imported.textSize)pt，来源 \(url.lastPathComponent)）"
                errorMessage = nil
            } catch {
                errorMessage = "导入失败：\(Self.message(error))"
            }
        }
    }

    private static func message(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
