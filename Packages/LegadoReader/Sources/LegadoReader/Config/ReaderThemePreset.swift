import Foundation
import LegadoCore

/// 阅读器预设主题：一组经过对比度与饱和度校对的背景、正文、页眉页脚与强调色。
///
/// 浅色预设写入白天配色，深色预设写入夜间配色；应用预设时由调用方同步切换
/// `AppearanceMode`，因此预设与「白天 / 夜间 / 跟随系统 / 墨水屏」模式互不冲突。
public enum ReaderThemePreset: String, CaseIterable, Identifiable, Sendable {
    /// 现有默认配色（浅灰底 + 暖黑字）。
    case standard
    /// 纸张黄底 + 暖褐深字。
    case paper
    /// 浅绿护眼底 + 墨绿深字。
    case eyeCare
    /// 墨蓝底 + 柔和浅白字（夜间）。
    case inkBlue

    public var id: String { rawValue }

    /// 界面显示名（两个汉字，便于四等分平铺）。
    public var name: String {
        switch self {
        case .standard: "默认"
        case .paper: "纸张"
        case .eyeCare: "护眼"
        case .inkBlue: "墨蓝"
        }
    }

    /// 该预设所属的配色方案（`light` 或 `dark`）。
    public var scheme: ReaderColorScheme {
        switch self {
        case .standard, .paper, .eyeCare: .light
        case .inkBlue: .dark
        }
    }

    /// 应用预设后应切换的外观模式。
    public var appearanceMode: AppearanceMode {
        scheme == .dark ? .dark : .light
    }

    public var background: String {
        switch self {
        case .standard: "#EEEEEE"
        case .paper: "#F5ECD9"
        case .eyeCare: "#E3ECE0"
        case .inkBlue: "#1E2836"
        }
    }

    public var text: String {
        switch self {
        case .standard: "#3E3D3B"
        case .paper: "#3B342A"
        case .eyeCare: "#2F3A2E"
        case .inkBlue: "#CBD2DA"
        }
    }

    public var accent: String {
        switch self {
        case .standard: "#E53935"
        case .paper: "#8F553D"
        case .eyeCare: "#3F6B4E"
        case .inkBlue: "#D6A470"
        }
    }

    public var tip: String {
        switch self {
        case .standard: "#5C5C5C"
        case .paper: "#746857"
        case .eyeCare: "#5B6A58"
        case .inkBlue: "#8C97A4"
        }
    }

    public var divider: String {
        switch self {
        case .standard: "#BDBDBD"
        case .paper: "#DCD0B8"
        case .eyeCare: "#C6D3C1"
        case .inkBlue: "#3A4654"
        }
    }

    /// 当前配置在该方案下的背景与正文是否与本预设一致（用于展示选中态）。
    public func matches(config: ReadConfig, scheme: ReaderColorScheme) -> Bool {
        guard self.scheme == scheme else { return false }
        let bg = scheme == .dark ? config.bgStrNight : config.bgStr
        let text = scheme == .dark ? config.textColorNight : config.textColor
        return Self.sameColor(bg, background) && Self.sameColor(text, self.text)
    }

    /// 当前配置在该方案下命中的预设；自定义配色返回 `nil`。
    public static func matching(config: ReadConfig, scheme: ReaderColorScheme) -> ReaderThemePreset? {
        allCases.first { $0.matches(config: config, scheme: scheme) }
    }

    private static func sameColor(_ lhs: String, _ rhs: String) -> Bool {
        guard let a = ReaderRGBA.parse(lhs), let b = ReaderRGBA.parse(rhs) else { return false }
        return abs(a.r - b.r) < 0.0005 && abs(a.g - b.g) < 0.0005 && abs(a.b - b.b) < 0.0005
    }
}

public extension ReadConfig {
    /// 应用预设主题：只改写预设所属方案（白天或夜间）的配色，另一方案保持不变。
    mutating func apply(_ preset: ReaderThemePreset) {
        switch preset.scheme {
        case .light:
            bgStr = preset.background
            textColor = preset.text
            textAccentColor = preset.accent
            tipColor = preset.tip
            tipDividerColor = preset.divider
            bgType = 0
            darkStatusIcon = true
        case .dark:
            bgStrNight = preset.background
            textColorNight = preset.text
            textAccentColorNight = preset.accent
            tipColorNight = preset.tip
            tipDividerColorNight = preset.divider
            bgTypeNight = 0
            darkStatusIconNight = false
        case .eink:
            return
        }
        // 预设定义整套配色：标题与段评图标跟随正文，背景不透明，避免残留旧主题颜色。
        titleColor = ""
        reviewIconColor = ""
        bgAlpha = 100
    }
}
