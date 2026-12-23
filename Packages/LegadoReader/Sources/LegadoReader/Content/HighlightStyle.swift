import Foundation

/// 可组合的高亮样式（对齐 Android `HighlightStyle` 常用字段）。
/// 颜色为 ARGB 整数（0 表示对应通道关闭），JSON 字段名与 Android Gson 保持一致，
/// 便于后续备份导入导出直接映射。
public struct HighlightStyle: Codable, Sendable, Hashable {
    public struct Underline: Codable, Sendable, Hashable {
        public enum Kind: String, Codable, Sendable, CaseIterable {
            case solid, wavy, dashed, dotted, double
        }

        public var kind: Kind
        public var color: Int
        public var width: Double
        public var distance: Double

        public init(kind: Kind = .solid, color: Int = 0, width: Double = 1, distance: Double = 0) {
            self.kind = kind
            self.color = color
            self.width = width
            self.distance = distance
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let rawKind = try container.decodeIfPresent(String.self, forKey: .kind) ?? "SOLID"
            kind = Kind(rawValue: rawKind.lowercased()) ?? .solid
            color = try container.decodeIfPresent(Int.self, forKey: .color) ?? 0
            width = try container.decodeIfPresent(Double.self, forKey: .width) ?? 1
            distance = try container.decodeIfPresent(Double.self, forKey: .distance) ?? 0
        }
    }

    public struct Deco: Codable, Sendable, Hashable {
        public var color: Int

        public init(color: Int = 0) {
            self.color = color
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            color = try container.decodeIfPresent(Int.self, forKey: .color) ?? 0
        }
    }

    public var fill: Int
    public var fillShape: String?
    public var textColor: Int
    public var bold: Bool
    public var italic: Bool
    public var underline: Underline?
    public var strike: Deco?
    public var box: Deco?

    public init(
        fill: Int = 0,
        fillShape: String? = nil,
        textColor: Int = 0,
        bold: Bool = false,
        italic: Bool = false,
        underline: Underline? = nil,
        strike: Deco? = nil,
        box: Deco? = nil
    ) {
        self.fill = fill
        self.fillShape = fillShape
        self.textColor = textColor
        self.bold = bold
        self.italic = italic
        self.underline = underline
        self.strike = strike
        self.box = box
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        fill = try container.decodeIfPresent(Int.self, forKey: .fill) ?? 0
        fillShape = try container.decodeIfPresent(String.self, forKey: .fillShape)
        textColor = try container.decodeIfPresent(Int.self, forKey: .textColor) ?? 0
        bold = try container.decodeIfPresent(Bool.self, forKey: .bold) ?? false
        italic = try container.decodeIfPresent(Bool.self, forKey: .italic) ?? false
        underline = try container.decodeIfPresent(Underline.self, forKey: .underline)
        strike = try container.decodeIfPresent(Deco.self, forKey: .strike)
        box = try container.decodeIfPresent(Deco.self, forKey: .box)
    }

    public var isEmpty: Bool {
        fill == 0 && textColor == 0 && !bold && !italic
            && underline == nil && strike == nil && box == nil
    }

    /// 解析规则/标注中存储的样式 JSON；空串或非法 JSON 返回 nil。
    public static func decode(_ json: String) -> HighlightStyle? {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(HighlightStyle.self, from: data)
    }

    public func jsonString() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self), let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    /// 合并样式（对齐 Android `HighlightStyle.merge`）：后者非零/非空字段覆盖前者。
    public static func merge(_ base: HighlightStyle?, _ other: HighlightStyle) -> HighlightStyle {
        guard var current = base else { return other }
        if other.fill != 0 {
            current.fill = other.fill
            current.fillShape = other.fillShape
        }
        if other.textColor != 0 { current.textColor = other.textColor }
        current.bold = current.bold || other.bold
        current.italic = current.italic || other.italic
        if let underline = other.underline { current.underline = underline }
        if let strike = other.strike { current.strike = strike }
        if let box = other.box { current.box = box }
        return current
    }

    // MARK: - ARGB helpers

    public static func rgba(from argb: Int) -> ReaderRGBA {
        let value = UInt32(truncatingIfNeeded: argb)
        let a = CGFloat((value >> 24) & 0xFF) / 255
        let r = CGFloat((value >> 16) & 0xFF) / 255
        let g = CGFloat((value >> 8) & 0xFF) / 255
        let b = CGFloat(value & 0xFF) / 255
        return ReaderRGBA(r: r, g: g, b: b, a: a == 0 && value != 0 ? 1 : a)
    }

    public var fillRGBA: ReaderRGBA? {
        fill != 0 ? Self.rgba(from: fill) : nil
    }

    public var textRGBA: ReaderRGBA? {
        textColor != 0 ? Self.rgba(from: textColor) : nil
    }

    public var underlineRGBA: ReaderRGBA? {
        guard let underline, underline.color != 0 else { return nil }
        return Self.rgba(from: underline.color)
    }

    public var strikeRGBA: ReaderRGBA? {
        guard let strike, strike.color != 0 else { return nil }
        return Self.rgba(from: strike.color)
    }

    public var boxRGBA: ReaderRGBA? {
        guard let box, box.color != 0 else { return nil }
        return Self.rgba(from: box.color)
    }
}

// MARK: - Presets

/// 预设高亮样式（命名用于规则编辑与手动标注操作条）。
public struct HighlightPreset: Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var style: HighlightStyle

    public init(id: String, name: String, style: HighlightStyle) {
        self.id = id
        self.name = name
        self.style = style
    }
}

extension HighlightStyle {
    /// 手动标注颜色预设（对齐 Android `HighlightColors.bg`）：黄/绿/蓝/粉/橙底。
    public static let manualPresets: [HighlightPreset] = [
        HighlightPreset(id: "fillYellow", name: "黄底", style: HighlightStyle(fill: 0x80FFF176, fillShape: "rounded")),
        HighlightPreset(id: "fillGreen", name: "绿底", style: HighlightStyle(fill: 0x80AED581, fillShape: "rounded")),
        HighlightPreset(id: "fillBlue", name: "蓝底", style: HighlightStyle(fill: 0x804FC3F7, fillShape: "rounded")),
        HighlightPreset(id: "fillPink", name: "粉底", style: HighlightStyle(fill: 0x80F06292, fillShape: "rounded")),
        HighlightPreset(id: "fillOrange", name: "橙底", style: HighlightStyle(fill: 0x80FFB74D, fillShape: "rounded"))
    ]

    /// 规则样式预设（手动颜色 + 下划线颜色，对齐 Android `HighlightColors.text`）。
    public static let rulePresets: [HighlightPreset] = manualPresets + [
        HighlightPreset(id: "underlineRed", name: "红线", style: HighlightStyle(underline: Underline(color: 0xFFD32F2F))),
        HighlightPreset(id: "underlineBlue", name: "蓝线", style: HighlightStyle(underline: Underline(color: 0xFF1976D2))),
        HighlightPreset(id: "underlineGreen", name: "绿线", style: HighlightStyle(underline: Underline(color: 0xFF388E3C))),
        HighlightPreset(id: "underlineOrange", name: "橙线", style: HighlightStyle(underline: Underline(color: 0xFFF57C00))),
        HighlightPreset(id: "underlinePurple", name: "紫线", style: HighlightStyle(underline: Underline(color: 0xFF7B1FA2)))
    ]

    public static let defaultManual: HighlightStyle = manualPresets[0].style

    /// 根据样式匹配预设（用于编辑回填）；未匹配返回 nil。
    public static func presetID(for style: HighlightStyle) -> String? {
        rulePresets.first(where: { $0.style == style || $0.style.fillRGBA == style.fillRGBA && style.fill != 0 && $0.style.underline == nil && style.underline == nil })?.id
    }
}
