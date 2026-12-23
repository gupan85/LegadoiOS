import SwiftUI
import LegadoCore
import LegadoUI

/// 我的：Phase 0 提供可用的外观/主题切换（验证主题系统），其余入口在后续 Phase 接入。
struct ProfileView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme

    var body: some View {
        NavigationStack {
            List {
                Section("内容") {
                    NavigationLink(value: AppRoute.sourceList) {
                        HStack {
                            Label("书源管理", systemImage: "square.stack.3d.up")
                            Spacer()
                            Text("\(app.bookSourceCount) 个")
                                .font(.footnote)
                                .foregroundStyle(theme.textSecondary)
                        }
                    }
                    NavigationLink(value: AppRoute.replaceRules) {
                        HStack {
                            Label("替换净化", systemImage: "wand.and.stars")
                            Spacer()
                            Text("\(app.globalReplaceRules.count) 条")
                                .font(.footnote)
                                .foregroundStyle(theme.textSecondary)
                        }
                    }
                    .accessibilityIdentifier("profile.replaceRules")
                    NavigationLink(value: AppRoute.highlightRules) {
                        HStack {
                            Label("高亮规则", systemImage: "highlighter")
                            Spacer()
                            Text("\(app.highlightRules.count) 条")
                                .font(.footnote)
                                .foregroundStyle(theme.textSecondary)
                        }
                    }
                    .accessibilityIdentifier("profile.highlightRules")
                    NavigationLink(value: AppRoute.layoutArchive) {
                        HStack {
                            Label("排版导入导出", systemImage: "shippingbox")
                            Spacer()
                            Text("zip")
                                .font(.footnote)
                                .foregroundStyle(theme.textSecondary)
                        }
                    }
                    .accessibilityIdentifier("profile.layoutArchive")
                    NavigationLink(value: AppRoute.ttsEngines) {
                        HStack {
                            Label("朗读引擎", systemImage: "waveform")
                            Spacer()
                            Text(app.httpTTSEngines.isEmpty ? "系统朗读" : "\(app.httpTTSEngines.count + 1) 个")
                                .font(.footnote)
                                .foregroundStyle(theme.textSecondary)
                        }
                    }
                    .accessibilityIdentifier("profile.ttsEngines")
                }

                Section("工具与帮助") {
                    NavigationLink(value: AppRoute.webService) {
                        HStack {
                            Label("Web 与 MCP 服务", systemImage: "network")
                            Spacer()
                            Text(app.webHub.anyRunning ? "运行中" : "未开启")
                                .font(.footnote)
                                .foregroundStyle(app.webHub.anyRunning ? theme.accent : theme.textSecondary)
                        }
                    }
                    .accessibilityIdentifier("profile.webService")
                    NavigationLink(value: AppRoute.diagnostics) {
                        Label("日志与诊断", systemImage: "stethoscope")
                    }
                    .accessibilityIdentifier("profile.diagnostics")
                    NavigationLink(value: AppRoute.helpCenter) {
                        HStack {
                            Label("帮助中心", systemImage: "questionmark.circle")
                            Spacer()
                            Text("18 篇")
                                .font(.footnote)
                                .foregroundStyle(theme.textSecondary)
                        }
                    }
                    .accessibilityIdentifier("profile.helpCenter")
                    NavigationLink(value: AppRoute.updates) {
                        HStack {
                            Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
                            Spacer()
                            Text("v\(app.currentAppVersion)")
                                .font(.footnote)
                                .foregroundStyle(theme.textSecondary)
                        }
                    }
                    .accessibilityIdentifier("profile.updates")
                }

                Section("外观") {
                    Picker("显示模式", selection: appearanceBinding) {
                        ForEach(AppearanceMode.allCases) { mode in
                            Label(mode.label, systemImage: mode.systemImage).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    Picker("界面主题", selection: themeBinding) {
                        ForEach(app.availableThemes) { item in
                            HStack {
                                Circle()
                                    .fill(Color(hex: item.accentColor) ?? .accentColor)
                                    .frame(width: 10, height: 10)
                                Text(item.themeName)
                            }
                            .tag(item.themeName)
                        }
                    }
                }

                Section("数据") {
                    LabeledContent("藏书", value: "\(app.bookCount) 本")
                    LabeledContent("书源", value: "\(app.bookSourceCount) 个")
                    LabeledContent("数据库", value: app.store == nil ? (app.storeError == nil ? "打开中…" : "不可用") : "已连接")
                }

                Section("关于") {
                    LabeledContent("版本", value: appVersion)
                    LabeledContent("开源许可", value: "GPL-3.0")
                    NavigationLink("免责声明、隐私与开源许可") {
                        DisclaimerView()
                    }
                    .accessibilityIdentifier("profile.disclaimer")
                }
            }
            .scrollContentBackground(.hidden)
            .background(theme.background)
            .navigationTitle("我的")
            .appRoutes()
        }
    }

    private var appearanceBinding: Binding<AppearanceMode> {
        Binding(
            get: { app.settings.appearanceMode },
            set: { newValue in app.updateSettings { $0.appearanceMode = newValue } }
        )
    }

    private var themeBinding: Binding<String> {
        Binding(
            get: { app.settings.selectedThemeName },
            set: { newValue in app.updateSettings { $0.selectedThemeName = newValue } }
        )
    }

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }
}

private struct DisclaimerView: View {
    var body: some View {
        ComplianceView()
    }
}

#Preview {
    ProfileView().environment(AppEnvironment()).legadoTheme(.light)
}
