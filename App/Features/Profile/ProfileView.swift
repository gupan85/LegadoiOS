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
                            Label("规则订阅", systemImage: "arrow.triangle.2.circlepath")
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
                    LabeledContent("藏书", value: "\(app.bookCount) 本")
                    LabeledContent("书源", value: "\(app.bookSourceCount) 个")
                    LabeledContent("数据库", value: app.store == nil ? (app.storeError == nil ? "打开中…" : "不可用") : "已连接")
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
                    LabeledContent("版本", value: appVersion)
                    NavigationLink(value: AppRoute.welcome) {
                        Label("欢迎页", systemImage: "hand.wave")
                    }
                    .accessibilityIdentifier("profile.welcome")
                    NavigationLink("免责声明与开源许可") {
                        DisclaimerView()
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(theme.background)
            .navigationTitle("我的")
            .appRoutes()
            .task { await app.refreshTransferState(); await app.refreshAudioCacheState() }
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
    @Environment(\.legadoTheme) private var theme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("阅读（LegadoiOS）是规则驱动的阅读工具，不内置任何书籍内容或书源。")
                    .font(.body.weight(.semibold))
                Text("所有书源、订阅源均由用户自行导入，内容来自第三方站点，应用不对其合法性、准确性或可用性负责。请确保导入与使用行为符合当地法律法规及目标站点的使用条款。")
                    .font(.footnote)
                    .foregroundStyle(theme.textSecondary)
                Text("本项目参考 Legado（GPL-3.0）的公开规则格式与功能设计，按 GPL-3.0 许可开源；第三方组件（SwiftSoup、Fuzi、ZIPFoundation、CryptoJS 等）遵循各自许可。")
                    .font(.footnote)
                    .foregroundStyle(theme.textSecondary)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(theme.background)
        .navigationTitle("免责声明")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    ProfileView().environment(AppEnvironment()).legadoTheme(.light)
}
