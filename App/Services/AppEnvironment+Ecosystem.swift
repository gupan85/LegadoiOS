import Foundation
import UIKit
import LegadoCore
import LegadoRuleEngine

/// Phase 9 生态增强：主题导入导出分享、应用图标切换。
/// 全部读写走 `AppEnvironment` 的既有设置/持久化入口，不新增数据库表。
extension AppEnvironment {

    // MARK: - 主题导入导出（`ThemeArchiveCodec`）

    /// 可导出的主题：当前选中主题（含自定义）+ 自定义主题（去重，保持顺序）。
    var exportableThemes: [ThemeConfig] {
        var result: [ThemeConfig] = []
        var seen = Set<String>()
        for theme in [currentThemeConfig] + availableThemes where seen.insert(theme.themeName).inserted {
            result.append(theme)
        }
        return result
    }

    /// 导出主题包 JSON（含 `selectedThemeName`，便于导入后还原选中状态）。
    func exportThemeArchive() throws -> Data {
        try ThemeArchiveCodec.export(themes: exportableThemes, selectedThemeName: settings.selectedThemeName)
    }

    func exportThemeArchiveString() throws -> String {
        String(decoding: try exportThemeArchive(), as: UTF8.self)
    }

    /// 导入主题包（导出包 / 主题数组 / 单主题对象）：取选中主题或首个合法主题，写入自定义主题并切换。
    @discardableResult
    func importThemeArchive(_ data: Data) throws -> ThemeConfig {
        let archive: ThemeArchive
        do {
            archive = try ThemeArchiveCodec.decode(data)
        } catch let error as ThemeArchiveError {
            throw LegadoError.storage(error.errorDescription ?? "主题 JSON 无法解析")
        } catch {
            throw LegadoError.storage("主题 JSON 无法解析")
        }
        var firstError: String?
        var valid: [ThemeConfig] = []
        for theme in archive.themes {
            if let problem = ThemeArchiveCodec.validate(theme) {
                if firstError == nil { firstError = "\(theme.themeName)：\(problem)" }
                continue
            }
            if !valid.contains(theme) { valid.append(theme) }
        }
        guard !valid.isEmpty else {
            throw LegadoError.storage(firstError ?? ThemeArchiveError.noThemes.errorDescription ?? "没有可用主题")
        }
        let selected = archive.selectedThemeName.flatMap { name in valid.first { $0.themeName == name } } ?? valid[0]
        updateSettings { settings in
            settings.customTheme = selected
            settings.selectedThemeName = selected.themeName
        }
        return selected
    }

    @discardableResult
    func importThemeArchive(text: String) throws -> ThemeConfig {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LegadoError.storage("主题内容为空") }
        return try importThemeArchive(Data(trimmed.utf8))
    }

    /// 导入主题包并返回导入的主题个数（统计供 UI 显示）。
    func importThemeArchiveSummary(_ data: Data) throws -> (selected: ThemeConfig, count: Int) {
        let archive = try ThemeArchiveCodec.decode(data)
        let selected = try importThemeArchive(data)
        return (selected, archive.themes.count)
    }

    func selectTheme(named name: String) {
        guard let target = availableThemes.first(where: { $0.themeName == name }) else { return }
        updateSettings { settings in
            settings.selectedThemeName = name
            // 主题与外观模式双向联动：白天选夜间主题切夜间、夜间选亮色主题切白天；跟随系统/墨水屏保持原设置
            switch settings.appearanceMode {
            case .light where target.isNightTheme:
                settings.appearanceMode = .dark
            case .dark where !target.isNightTheme:
                settings.appearanceMode = .light
            default:
                break
            }
        }
    }

    // MARK: - 应用图标（多图标切换）

    /// 当前选中的应用图标选项（`AppSettings.appIconName` 为空表示主图标）。
    var currentAppIconOption: AppIconOption {
        let selected = AppIconCatalog.all.first { $0.alternateName == (settings.appIconName.isEmpty ? nil : settings.appIconName) }
        return selected ?? AppIconCatalog.all[0]
    }

    /// 系统是否支持切换桌面图标（iPad/iPhone 均支持；模拟器同样可用）。
    var supportsAlternateAppIcons: Bool { UIApplication.shared.supportsAlternateIcons }

    /// 切换应用图标：先请求系统切换，成功（或系统回调无错误）后持久化选择；返回错误文案或 nil。
    @discardableResult
    func applyAppIcon(id: String) async -> String? {
        let option = AppIconCatalog.option(id: id)
        let targetName = option.alternateName
        let currentName = settings.appIconName.isEmpty ? nil : settings.appIconName
        guard currentName != targetName else { return nil }
        do {
            try await UIApplication.shared.setAlternateIconName(targetName)
            updateSettings { $0.appIconName = targetName ?? "" }
            return nil
        } catch {
            return "切换图标失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 辅助键盘

    func setKeyboardAssistEnabled(_ enabled: Bool) {
        updateSettings { $0.keyboardAssistEnabled = enabled }
    }

    /// 标记已读欢迎页/免责声明（提交后书架空态不再显示欢迎横幅）。
    func acknowledgeWelcome() {
        updateSettings { $0.disclaimerAccepted = true }
    }
}
