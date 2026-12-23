import SwiftUI
import UIKit
import LegadoCore
import LegadoUI
import LegadoWebService

/// 帮助中心：18 篇内置 Markdown 帮助（与 MCP `legado://help/*.md` 资源、Web `/getHelpDocs` 共用同一份目录）。
struct HelpCenterView: View {
    @Environment(\.legadoTheme) private var theme
    @State private var query = ""

    private var allDocuments: [HelpDocument] { WebHelpResources.all() }

    private var filtered: [HelpDocument] {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return allDocuments }
        return allDocuments.filter {
            $0.title.localizedCaseInsensitiveContains(keyword)
                || $0.name.localizedCaseInsensitiveContains(keyword)
                || $0.summary.localizedCaseInsensitiveContains(keyword)
                || $0.markdown.localizedCaseInsensitiveContains(keyword)
        }
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(theme.textSecondary)
                    TextField("搜索帮助文档", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("help.search")
                }
            } footer: {
                Text("内置 \(allDocuments.count) 篇帮助文档；MCP 客户端可通过 resources/read 读取 legado://help/<name>.md。")
                    .accessibilityIdentifier("help.count")
            }

            Section("帮助文档") {
                if filtered.isEmpty {
                    Text("没有匹配的帮助文档")
                        .font(.footnote)
                        .foregroundStyle(theme.textSecondary)
                        .accessibilityIdentifier("help.empty")
                }
                ForEach(filtered) { document in
                    NavigationLink {
                        HelpDocumentView(document: document)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(document.title)
                                .font(.body.weight(.medium))
                                .foregroundStyle(theme.textPrimary)
                                .lineLimit(2)
                            if !document.summary.isEmpty {
                                Text(document.summary)
                                    .font(.footnote)
                                    .foregroundStyle(theme.textSecondary)
                                    .lineLimit(2)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .accessibilityIdentifier("help.doc.\(document.name)")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(theme.background)
        .navigationTitle("帮助中心")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 单篇帮助文档：轻量 Markdown 渲染（标题/列表/代码块/正文，全部使用语义字体以支持动态字体）。
struct HelpDocumentView: View {
    @Environment(\.legadoTheme) private var theme
    let document: HelpDocument
    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(document.title)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                    .accessibilityIdentifier("help.detail.title")
                Text(document.resourceURI)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(theme.textSecondary)
                HelpMarkdownView(markdown: document.markdown)
                    .accessibilityIdentifier("help.detail.body")
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(theme.background)
        .navigationTitle(document.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    UIPasteboard.general.string = document.markdown
                    copied = true
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .accessibilityLabel("复制 Markdown 原文")
                .accessibilityIdentifier("help.detail.copy")
            }
        }
        .alert("已复制 Markdown 原文", isPresented: $copied) {
            Button("好", role: .cancel) {}
        }
    }
}

/// 轻量 Markdown 块级渲染：按行识别标题、无序列表、编号列表、代码块、引用与正文。
struct HelpMarkdownView: View {
    @Environment(\.legadoTheme) private var theme
    let markdown: String

    private enum Block {
        case heading(level: Int, text: String)
        case bullet(text: String, ordered: Bool)
        case code(text: String)
        case quote(text: String)
        case paragraph(text: String)
    }

    private var blocks: [Block] {
        var result: [Block] = []
        var codeLines: [String] = []
        var inCode = false
        var paragraphLines: [String] = []

        func flushParagraph() {
            let text = paragraphLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { result.append(.paragraph(text: text)) }
            paragraphLines.removeAll()
        }

        for rawLine in markdown.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                if inCode {
                    result.append(.code(text: codeLines.joined(separator: "\n")))
                    codeLines.removeAll()
                    inCode = false
                } else {
                    flushParagraph()
                    inCode = true
                }
                continue
            }
            if inCode {
                codeLines.append(rawLine)
                continue
            }
            if line.isEmpty {
                flushParagraph()
                continue
            }
            if let heading = Self.heading(line) {
                flushParagraph()
                result.append(.heading(level: heading.level, text: heading.text))
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") {
                flushParagraph()
                result.append(.bullet(text: String(line.dropFirst(2)), ordered: false))
            } else if let numbered = Self.numbered(line) {
                flushParagraph()
                result.append(.bullet(text: numbered, ordered: true))
            } else if line.hasPrefix("> ") {
                flushParagraph()
                result.append(.quote(text: String(line.dropFirst(2))))
            } else if line.hasPrefix("---") || line == "***" {
                flushParagraph()
            } else {
                paragraphLines.append(line)
            }
        }
        flushParagraph()
        if inCode, !codeLines.isEmpty { result.append(.code(text: codeLines.joined(separator: "\n"))) }
        return result
    }

    var body: some View {
        let items = blocks
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let level, let text):
                    Text(text)
                        .font(level <= 1 ? .title3.weight(.semibold) : (level == 2 ? .headline : .subheadline.weight(.semibold)))
                        .foregroundStyle(theme.textPrimary)
                        .padding(.top, 4)
                case .bullet(let text, let ordered):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(ordered ? "•" : "–")
                            .font(.body)
                            .foregroundStyle(theme.accent)
                        Text(text)
                            .font(.body)
                            .foregroundStyle(theme.textPrimary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                case .code(let text):
                    Text(text)
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(theme.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                case .quote(let text):
                    Text(text)
                        .font(.callout)
                        .foregroundStyle(theme.textSecondary)
                        .padding(.leading, 10)
                        .overlay(alignment: .leading) {
                            Rectangle().fill(theme.accent.opacity(0.5)).frame(width: 3)
                        }
                case .paragraph(let text):
                    Text(text)
                        .font(.body)
                        .foregroundStyle(theme.textPrimary)
                }
            }
        }
    }

    private static func heading(_ line: String) -> (level: Int, text: String)? {
        var level = 0
        for character in line {
            if character == "#" { level += 1 } else { break }
        }
        guard (1...6).contains(level), line.count > level else { return nil }
        let rest = line.dropFirst(level)
        guard rest.hasPrefix(" ") else { return nil }
        return (level, rest.trimmingCharacters(in: .whitespaces))
    }

    private static func numbered(_ line: String) -> String? {
        guard let dot = line.firstIndex(of: "."), dot > line.startIndex else { return nil }
        let prefix = line[..<dot]
        guard prefix.allSatisfy(\.isNumber) else { return nil }
        let rest = line[line.index(after: dot)...]
        guard rest.hasPrefix(" ") else { return nil }
        return rest.trimmingCharacters(in: .whitespaces)
    }
}

/// 免责声明、隐私与开源合规（App Store 审核说明）：无内置内容/书源，用户自导入规则；GPL-3.0；本地数据。
struct ComplianceView: View {
    @Environment(\.legadoTheme) private var theme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                section("应用定位", [
                    "阅读（LegadoiOS）是规则驱动的本地阅读工具：不内置任何书籍内容、书源、订阅源或在线接口地址。",
                    "所有书源、订阅源、替换与高亮规则均由用户自行导入或编写；内容来自第三方站点，应用不对其合法性、准确性或可用性负责。请确保导入与使用行为符合当地法律法规及目标站点的使用条款。",
                    "应用不提供账号系统、广告或第三方统计 SDK，不会主动上传书籍、规则、阅读进度或诊断日志。"
                ])
                section("隐私与本地数据", [
                    "书籍、书源、进度、Cookie 与凭据仅保存在本机沙盒数据库；Web/MCP 访问令牌存于本机 Keychain（ThisDeviceOnly，不进入备份）。",
                    "HTTP 日志仅保存在内存环形缓冲（最多 50 条），敏感字段脱敏、正文截断至 8 KiB，App 重启即清空。",
                    "崩溃与诊断日志仅保存在本机 Documents/Diagnostics/CrashLogs（最多 20 条），不上传。",
                    "Web 书架、Wi-Fi 传书与 MCP 服务仅在用户主动开启后于同一局域网内监听，进入后台即停止；Host/Origin 仅允许本机与设备当前局域网地址。",
                    "检查更新仅在你点击时请求 GitHub Releases 公共接口获取版本号与发行说明。"
                ])
                section("网络与内容说明", [
                    "由于大量书源站点仍使用 HTTP 或自签证书，应用允许任意加载（ATS NSAllowsArbitraryLoads）并默认忽略服务端证书校验；请仅在可信网络使用并自行评估风险。",
                    "应用支持导入用户自备的 TXT/EPUB 等本地书籍；本地书内容仅存于本机。"
                ])
                section("开源许可（GPL-3.0）", [
                    "本项目参考 Legado（GPL-3.0）的公开规则格式与功能设计，整体以 GNU General Public License v3.0 开源发布；你可以在 GPL-3.0 条款下使用、修改与再分发。",
                    "若需闭源发行，须遵守 GPL-3.0 的开源义务，或对规则引擎、排版引擎等核心进行清洁室重写。"
                ])
                section("第三方组件", [
                    "SwiftSoup（MIT）：HTML DOM 解析。",
                    "Fuzi（MIT）：XML/XHTML 解析。",
                    "ZIPFoundation（MIT）：ZIP 读写（EPUB、备份与排版包）。",
                    "CryptoJS（MIT）：规则引擎内置 JS 加密库。",
                    "以上组件各自遵循其原始许可；完整许可文本随开源仓库分发。"
                ])
                section("App Store 审核说明", [
                    "本应用为「用户自导入规则的阅读工具」，不内置任何受版权保护的内容或书源列表，也不提供书源下载服务。",
                    "首次启动由用户自行导入书源或本地书；请审核人员使用「书架 → 导入测试书」或用户提供的书源 JSON 验证基本阅读链路（搜书由外部书源站点提供，可能因网络环境不可用）。",
                    "Web/MCP 为默认关闭的局域网开发者工具，仅在前台运行，需用户显式开启并配置访问令牌。"
                ])
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(theme.background)
        .navigationTitle("免责声明与开源许可")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func section(_ title: String, _ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
                .foregroundStyle(theme.textPrimary)
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.footnote)
                    .foregroundStyle(theme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

#Preview {
    NavigationStack {
        HelpCenterView().legadoTheme(.light)
    }
}
