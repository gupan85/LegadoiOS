import SwiftUI
import LegadoCore
import LegadoUI

/// 欢迎页（Phase 9）：品牌图标、核心功能简介、多图标展示与免责声明。
/// 首次使用可从书架空态横幅进入；之后可在「我的 → 欢迎页」再次查看。
struct WelcomeView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    private let features: [(icon: String, title: String, detail: String)] = [
        ("square.stack.3d.up", "规则驱动书源", "导入声明式书源或 JS 单文件书源，搜索 / 发现 / 详情 / 目录 / 正文全链路；支持段评、替换净化与自动高亮。"),
        ("book.pages", "自研排版阅读器", "CoreText 行级排版、仿真翻页、标点挤压与段首悬挂、双页、页眉页脚模板、本书独立排版与段落模式。"),
        ("waveform", "听书与 TTS", "系统语音与 HTTP TTS 引擎、逐句朗读与跟随翻页、定时停止、后台播放与离线音频缓存。"),
        ("text.bubble", "段评与生态增强", "正文行内段评图标（不挤压排版）、SVG 图标模板、主题导入导出分享、辅助键盘与多图标。")
    ]

    var body: some View {
        List {
            Section {
                hero
                    .legadoClearEmptyRow()
            }
            Section("你可以用它做什么") {
                featureList
            }
            Section {
                iconGallery
                    .legadoClearEmptyRow()
            }
            Section {
                disclaimer
            }
            Section {
                actionButton
                    .legadoClearEmptyRow()
            }
        }
        .legadoEmptyStateList(theme)
        .background(theme.background.ignoresSafeArea())
        .navigationTitle("欢迎页")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("welcome.page")
    }

    private var hero: some View {
        VStack(spacing: 10) {
            AppIconPreviewView(option: AppIconCatalog.all[0], size: 96)
            Text("阅读")
                .font(.largeTitle.weight(.bold))
                .foregroundStyle(theme.textPrimary)
            Text("规则驱动的本地阅读器 · 不内置任何书籍内容或书源")
                .font(.footnote)
                .foregroundStyle(theme.textSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("welcome.hero")
    }

    private var featureList: some View {
        ForEach(Array(features.enumerated()), id: \.offset) { _, feature in
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: feature.icon)
                    .font(.title3)
                    .foregroundStyle(theme.accent)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 3) {
                    Text(feature.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(theme.textPrimary)
                    Text(feature.detail)
                        .font(.footnote)
                        .foregroundStyle(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)
        }
    }

    private var iconGallery: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("多图标")
                .font(.headline)
                .foregroundStyle(theme.textPrimary)
            HStack(spacing: 16) {
                ForEach(AppIconCatalog.all) { option in
                    VStack(spacing: 6) {
                        AppIconPreviewView(option: option, size: 58)
                        Text(option.name)
                            .font(.caption2)
                            .foregroundStyle(theme.textSecondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("welcome.icon.\(option.id)")
                }
            }
            Text("可在「我的 → 应用图标」中随时切换桌面图标样式。")
                .font(.caption)
                .foregroundStyle(theme.textSecondary)
        }
    }

    private var disclaimer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("免责声明", systemImage: "exclamationmark.shield")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.textPrimary)
            Text("阅读（LegadoiOS）是规则驱动的阅读工具，不内置任何书籍内容、书源或密钥。所有书源、订阅源均由用户自行导入，内容来自第三方站点，应用不对其合法性、准确性或可用性负责。请确保导入与使用行为符合当地法律法规及目标站点的使用条款。")
                .font(.footnote)
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("本项目参考 Legado（GPL-3.0）的公开规则格式与功能设计，按 GPL-3.0 许可开源。")
                .font(.caption)
                .foregroundStyle(theme.textSecondary)
        }
        .padding(.vertical, 4)
        .accessibilityIdentifier("welcome.disclaimer")
    }

    private var actionButton: some View {
        VStack(spacing: 8) {
            Button {
                app.acknowledgeWelcome()
                dismiss()
            } label: {
                Text(app.settings.disclaimerAccepted ? "开始阅读" : "我已阅读并同意，开始使用")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(theme.accent)
            .accessibilityIdentifier("welcome.start")
            if app.settings.disclaimerAccepted {
                Text("已确认免责声明")
                    .font(.caption2)
                    .foregroundStyle(theme.textSecondary)
                    .accessibilityIdentifier("welcome.accepted")
            }
        }
    }
}

/// 书架空态欢迎行：原生 NavigationLink（置于分组 List 中自动获得圆角行背景、右端系统箭头与点击态）。
/// 仅在未确认免责声明时由书架空态条件挂载。
struct WelcomeBanner: View {
    var body: some View {
        NavigationLink(value: AppRoute.welcome) {
            HStack(spacing: 12) {
                AppIconPreviewView(option: AppIconCatalog.all[0], size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("欢迎使用阅读")
                        .font(.subheadline.weight(.medium))
                    Text("首次使用请查看功能介绍与免责声明")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityIdentifier("welcome.banner")
    }
}
