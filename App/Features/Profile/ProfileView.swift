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
                    NavigationLink(value: AppRoute.keyboardAssist) {
                        HStack {
                            Label("辅助键盘", systemImage: "keyboard")
                            Spacer()
                            Text(app.settings.keyboardAssistEnabled ? "开" : "关")
                                .font(.footnote)
                                .foregroundStyle(theme.textSecondary)
                        }
                    }
                    .accessibilityIdentifier("profile.keyboardAssist")
                }

                Section("订阅与规则") {
                    NavigationLink(value: AppRoute.rssArticles) {
                        HStack {
                            Label("订阅文章", systemImage: "newspaper")
                            Spacer()
                            Text("\(app.rssArticles.count) 篇")
                                .font(.footnote)
                                .foregroundStyle(theme.textSecondary)
                        }
                    }
                    .accessibilityIdentifier("profile.rssArticles")
                    NavigationLink(value: AppRoute.rssSourceList) {
                        HStack {
                            Label("订阅源管理", systemImage: "dot.radiowaves.up.forward")
                            Spacer()
                            Text("\(app.rssSources.count) 个")
                                .font(.footnote)
                                .foregroundStyle(theme.textSecondary)
                        }
                    }
                    .accessibilityIdentifier("profile.rssSources")
                    NavigationLink(value: AppRoute.ruleSubs) {
                        HStack {
                            Label("规则订阅", systemImage: "clock.arrow.trianglehead.2.counterclockwise.rotate.90")
                            Spacer()
                            Text("\(app.ruleSubs.count) 条")
                                .font(.footnote)
                                .foregroundStyle(theme.textSecondary)
                        }
                    }
                    .accessibilityIdentifier("profile.ruleSubs")
                    NavigationLink(value: AppRoute.dictRules) {
                        HStack {
                            Label("字典规则", systemImage: "character.book.closed")
                            Spacer()
                            Text("\(app.dictRules.count) 本")
                                .font(.footnote)
                                .foregroundStyle(theme.textSecondary)
                        }
                    }
                    .accessibilityIdentifier("profile.dictRules")
                    NavigationLink(value: AppRoute.txtTocRules) {
                        HStack {
                            Label("TXT 目录规则", systemImage: "text.alignleft")
                            Spacer()
                            Text("\(app.txtTocRules.count) 条")
                                .font(.footnote)
                                .foregroundStyle(theme.textSecondary)
                        }
                    }
                    .accessibilityIdentifier("profile.txtTocRules")
                    NavigationLink(value: AppRoute.rssCache) {
                        HStack {
                            Label("订阅缓存", systemImage: "internaldrive")
                            Spacer()
                            Text("\(app.rssArticles.count) 篇")
                                .font(.footnote)
                                .foregroundStyle(theme.textSecondary)
                        }
                    }
                    .accessibilityIdentifier("profile.rssCache")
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

                    Picker(selection: themeBinding) {
                        ForEach(app.availableThemes) { item in
                            HStack {
                                Circle()
                                    .fill(Color(hex: item.accentColor) ?? .accentColor)
                                    .frame(width: 10, height: 10)
                                Text(item.themeName)
                            }
                            .tag(item.themeName)
                        }
                    } label: {
                        Label("界面主题", systemImage: "paintpalette")
                    }
                    NavigationLink(value: AppRoute.themeArchive) {
                        Label("主题导入导出", systemImage: "paintpalette")
                    }
                    .accessibilityIdentifier("profile.themeArchive")
                    NavigationLink(value: AppRoute.bottomBarSkin) {
                        HStack {
                            Label("底栏皮肤", systemImage: "rectangle.bottomthird.inset.filled")
                            Spacer()
                            Text(app.bottomBarSkin.name)
                                .font(.footnote)
                                .foregroundStyle(theme.textSecondary)
                        }
                    }
                    .accessibilityIdentifier("profile.bottomBarSkin")
                    NavigationLink(value: AppRoute.appIcon) {
                        HStack {
                            Label("应用图标", systemImage: "app.badge")
                            Spacer()
                            Text(app.currentAppIconOption.name)
                                .font(.footnote)
                                .foregroundStyle(theme.textSecondary)
                        }
                    }
                    .accessibilityIdentifier("profile.appIcon")
                }

                Section("数据") {
                    infoRow("藏书", icon: "books.vertical", value: "\(app.bookCount) 本")
                    infoRow("书源", icon: "link", value: "\(app.bookSourceCount) 个")
                    infoRow("数据库", icon: "cylinder.split.1x2", value: app.store == nil ? (app.storeError == nil ? "打开中…" : "不可用") : "已连接")
                    NavigationLink(value: AppRoute.cacheManagement) {
                        HStack {
                            Label("缓存管理", systemImage: "internaldrive")
                            Spacer()
                            Text("章节 \(app.chapterCacheStats?.totalChapters ?? 0) · 音频 \(app.audioCacheSnapshot?.fileCount ?? 0)")
                                .font(.footnote)
                                .foregroundStyle(theme.textSecondary)
                        }
                    }
                    .accessibilityIdentifier("profile.cacheManagement")
                    NavigationLink(value: AppRoute.backup) {
                        HStack {
                            Label("备份与恢复", systemImage: "externaldrive.badge.timemachine")
                            Spacer()
                            Text("ZIP")
                                .font(.footnote)
                                .foregroundStyle(theme.textSecondary)
                        }
                    }
                    .accessibilityIdentifier("profile.backup")
                    NavigationLink(value: AppRoute.webDav) {
                        HStack {
                            Label("WebDAV 同步", systemImage: "icloud.and.arrow.up")
                            Spacer()
                            Text(app.webDavServers.isEmpty ? "未配置" : "\(app.webDavServers.count) 个服务器")
                                .font(.footnote)
                                .foregroundStyle(theme.textSecondary)
                        }
                    }
                    .accessibilityIdentifier("profile.webDav")
                    NavigationLink(value: AppRoute.autoTask) {
                        HStack {
                            Label("自动任务", systemImage: "clock.arrow.circlepath")
                            Spacer()
                            Text("\(app.autoTaskRules.count) 个")
                                .font(.footnote)
                                .foregroundStyle(theme.textSecondary)
                        }
                    }
                    .accessibilityIdentifier("profile.autoTask")
                }

                Section("关于") {
                    infoRow("版本", icon: "info.app", value: appVersion)
                    infoRow("开源许可", icon: "text.rectangle.page", value: "GPL-3.0")
                    NavigationLink(value: AppRoute.welcome) {
                        Label("欢迎页", systemImage: "hand.wave")
                    }
                    .accessibilityIdentifier("profile.welcome")
                    NavigationLink {
                        DisclaimerView()
                    } label: {
                        Label("免责声明、隐私与开源许可", systemImage: "exclamationmark.triangle.text.page")
                    }
                    .accessibilityIdentifier("profile.disclaimer")
                }
            }
            .scrollContentBackground(.hidden)
            .background(theme.background)
            .navigationTitle("我的")
            .appRoutes()
            .task { await app.refreshTransferState(); await app.refreshAudioCacheState() }
        }
    }

    private func infoRow(_ title: String, icon: String, value: String) -> some View {
        HStack {
            Label(title, systemImage: icon)
            Spacer()
            Text(value)
                .font(.footnote)
                .foregroundStyle(theme.textSecondary)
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
