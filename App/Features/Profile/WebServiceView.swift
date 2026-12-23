import SwiftUI
import UIKit
import LegadoCore
import LegadoUI

/// 「我的 → Web 与 MCP 服务」：开启/停止本地 Web（HTTP + WebSocket）与 MCP 服务，管理端口、令牌与地址。
struct WebServiceView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme

    @State private var webPortText = ""
    @State private var mcpPortText = ""
    @State private var portNotice: String?
    @State private var showRegenerateConfirm = false
    @State private var copiedMessage: String?

    var body: some View {
        @Bindable var hub = app.webHub
        List {
            Section {
                Text("本地 Web 书架、Wi-Fi 传书与 MCP 服务仅在同一局域网内可用。iOS 不允许 App 在后台长期监听端口：进入后台会停止服务，回到前台自动恢复；可开启「保持屏幕常亮」缓解锁屏中断。")
                    .font(.footnote)
                    .foregroundStyle(theme.textSecondary)
                LabeledContent("服务状态", value: hub.statusText)
                    .accessibilityIdentifier("web.overallStatus")
            } header: {
                Text("说明")
            }

            Section {
                Toggle("开启 Web 服务（HTTP + WebSocket）", isOn: webToggle)
                    .accessibilityIdentifier("web.toggle")
                    .disabled(hub.isBusy || !hub.isConfigured)
                Text(webStatusText(hub))
                    .font(.footnote)
                    .foregroundStyle(hub.isWebRunning ? theme.accent : theme.textSecondary)
                    .accessibilityIdentifier("web.status")
                Text("Web 端口 \(hub.status.webRunning ? hub.status.webPort : hub.preferences.webPort)，WebSocket 端口为 Web 端口 + 1")
                    .font(.footnote)
                    .foregroundStyle(theme.textSecondary)
                    .accessibilityIdentifier("web.portSummary")
            } header: {
                Text("Web 服务")
            } footer: {
                Text("浏览器打开下方地址 → 输入访问令牌 → 使用 Web 书架、Wi-Fi 传书、书源编辑与校验、替换规则、HTTP 日志、订阅与帮助；也可直接访问 /api.md 查看接口文档。")
            }

            Section {
                Toggle("开启 MCP 服务（Streamable HTTP）", isOn: mcpToggle)
                    .accessibilityIdentifier("mcp.toggle")
                    .disabled(hub.isBusy || !hub.isConfigured)
                Text(mcpStatusText(hub))
                    .font(.footnote)
                    .foregroundStyle(hub.isMCPRunning ? theme.accent : theme.textSecondary)
                    .accessibilityIdentifier("mcp.status")
                Button {
                    UIPasteboard.general.string = hub.mcpClientConfigurationJSON()
                    copiedMessage = "已复制 MCP 客户端配置"
                } label: {
                    Label("复制 MCP 客户端配置", systemImage: "doc.on.doc")
                }
                .accessibilityIdentifier("mcp.copyConfig")
                DisclosureGroup("客户端配置示例（Claude / Cursor）") {
                    Text(hub.mcpClientConfigurationJSON())
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .foregroundStyle(theme.textPrimary)
                        .accessibilityIdentifier("mcp.configSnippet")
                }
            } header: {
                Text("MCP 服务")
            } footer: {
                Text("默认端口 1236，端点 /mcp；提供 13 个工具（书源、调试、日志、Cookie、JS、校验）与 legado://help/*.md 帮助资源。")
            }

            Section {
                if let error = hub.lastError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("web.error")
                }
                if let portNotice {
                    Text(portNotice)
                        .font(.footnote)
                        .foregroundStyle(theme.textSecondary)
                        .accessibilityIdentifier("web.portNotice")
                }
                HStack {
                    Text("Web 端口")
                    Spacer()
                    TextField("1122", text: $webPortText)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 80)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("web.portField")
                }
                HStack {
                    Text("MCP 端口")
                    Spacer()
                    TextField("1236", text: $mcpPortText)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 80)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("mcp.portField")
                }
                Button("保存端口") { applyPorts() }
                    .accessibilityIdentifier("web.applyPorts")
                    .disabled(hub.isBusy)
            } header: {
                Text("端口（1024–65530）")
            } footer: {
                Text("端口修改保存后，需停止并重新开启对应服务生效；Web 端口与 WebSocket 端口（+1）不能与 MCP 端口相同。")
            }

            Section("访问地址") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Web 书架")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.textSecondary)
                    Text(hub.endpoints.web.joined(separator: "\n"))
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                        .accessibilityIdentifier("web.urls")
                    Text("WebSocket")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.textSecondary)
                        .padding(.top, 4)
                    Text(hub.endpoints.webSocket.joined(separator: "\n"))
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                        .accessibilityIdentifier("web.wsURL")
                    Text("MCP 端点")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.textSecondary)
                        .padding(.top, 4)
                    Text(hub.endpoints.mcp.joined(separator: "\n"))
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                        .accessibilityIdentifier("mcp.urls")
                }
            }

            Section {
                Text(hub.token)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .accessibilityIdentifier("web.token")
                HStack {
                    Button {
                        UIPasteboard.general.string = hub.token
                        copiedMessage = "已复制访问令牌"
                    } label: {
                        Label("复制令牌", systemImage: "doc.on.doc")
                    }
                    .accessibilityIdentifier("web.token.copy")
                    Spacer()
                    Button(role: .destructive) {
                        showRegenerateConfirm = true
                    } label: {
                        Label("重新生成", systemImage: "arrow.clockwise")
                    }
                    .accessibilityIdentifier("web.token.regenerate")
                }
                Toggle("保持屏幕常亮", isOn: Binding(
                    get: { hub.preferences.keepScreenAwake },
                    set: { hub.setKeepScreenAwake($0) }
                ))
                .accessibilityIdentifier("web.keepAwake")
            } header: {
                Text("访问令牌与前台保持")
            } footer: {
                Text("令牌保存在本机 Keychain，不进入 iCloud/备份；HTTP 请求用 X-Legado-Token 或 Authorization: Bearer，WebSocket 消息用 token 字段，MCP 客户端配置含该令牌。重新生成后旧令牌立即失效。")
            }

            Section("安全提示") {
                Text("Host / Origin 仅允许本机回环与设备当前局域网 IPv4 地址；请仅在可信 Wi-Fi 下开启服务，用毕及时关闭。HTTP 日志仅保存在内存（最多 50 条，正文脱敏并截断至 8 KiB，App 重启清空）。")
                    .font(.footnote)
                    .foregroundStyle(theme.textSecondary)
            }
        }
        .scrollContentBackground(.hidden)
        .background(theme.background)
        .navigationTitle("Web 与 MCP 服务")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: syncPortTexts)
        .confirmationDialog("重新生成访问令牌？", isPresented: $showRegenerateConfirm, titleVisibility: .visible) {
            Button("重新生成", role: .destructive) {
                app.webHub.regenerateToken()
                copiedMessage = "已生成新的访问令牌"
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("旧的访问令牌会立即失效，需要更新已连接的浏览器与 MCP 客户端配置。")
        }
        .alert("提示", isPresented: Binding(
            get: { copiedMessage != nil },
            set: { if !$0 { copiedMessage = nil } }
        )) {
            Button("好") { copiedMessage = nil }
                .accessibilityIdentifier("web.alert.ok")
        } message: {
            Text(copiedMessage ?? "")
        }
    }

    private var webToggle: Binding<Bool> {
        Binding(
            get: { app.webHub.isWebRunning },
            set: { isOn in
                Task { @MainActor in
                    if isOn { await app.webHub.startWeb() } else { app.webHub.stopWeb() }
                }
            }
        )
    }

    private var mcpToggle: Binding<Bool> {
        Binding(
            get: { app.webHub.isMCPRunning },
            set: { isOn in
                Task { @MainActor in
                    if isOn { await app.webHub.startMCP() } else { app.webHub.stopMCP() }
                }
            }
        )
    }

    private func webStatusText(_ hub: WebServiceHub) -> String {
        if hub.isWebRunning {
            return "运行中 · HTTP \(hub.status.webPort) / WebSocket \(hub.status.webSocketPort)"
        }
        return "已停止"
    }

    private func mcpStatusText(_ hub: WebServiceHub) -> String {
        if hub.isMCPRunning { return "运行中 · 端口 \(hub.status.mcpPort)" }
        return "已停止"
    }

    private func syncPortTexts() {
        webPortText = String(app.webHub.preferences.webPort)
        mcpPortText = String(app.webHub.preferences.mcpPort)
    }

    private func applyPorts() {
        guard let webPort = UInt16(webPortText.trimmingCharacters(in: .whitespaces)), let mcpPort = UInt16(mcpPortText.trimmingCharacters(in: .whitespaces)) else {
            portNotice = "端口必须是 1024–65530 之间的整数"
            return
        }
        if let error = app.webHub.updatePorts(webPort: webPort, mcpPort: mcpPort) {
            portNotice = error
        } else {
            portNotice = "端口已保存，重启对应服务后生效"
            syncPortTexts()
        }
    }
}

#Preview {
    NavigationStack {
        WebServiceView().environment(AppEnvironment()).legadoTheme(.light)
    }
}
