import Foundation
import CoreGraphics
import CoreText
import LegadoCore

/// 标点挤压模式（对齐 Android `PunctuationCompressMode`）。
///
/// 全角标点占满一个字宽、字形只占其中一半，连排时会留下空档；挤压裁掉字框内多余空白。
public enum PunctuationCompressMode: String, Sendable, Codable, CaseIterable {
    /// 不挤压，标点各占一个字宽
    case none
    /// 行尾标点挤压
    case lineEnd
    /// 相邻标点挤压
    case adjacent
    /// 相邻标点 + 行尾标点挤压
    case adjacentLineEnd
    /// 所有全角标点挤压
    case all

    public init(key: String?) {
        switch key?.lowercased() {
        case "lineend": self = .lineEnd
        case "adjacent": self = .adjacent
        case "adjacentlineend": self = .adjacentLineEnd
        case "all": self = .all
        default: self = .none
        }
    }

    public var title: String {
        switch self {
        case .none: return "不挤压"
        case .lineEnd: return "行尾标点挤压"
        case .adjacent: return "相邻标点挤压"
        case .adjacentLineEnd: return "相邻与行尾标点挤压"
        case .all: return "全部标点挤压"
        }
    }

    /// 相邻的两个标点合计让出一个字宽
    public var compressAdjacent: Bool { self == .adjacent || self == .adjacentLineEnd }
    /// 断行后行尾的后置标点再挤压
    public var compressLineEnd: Bool { self == .lineEnd || self == .adjacentLineEnd }
    /// 不看位置，所有全角标点都挤压
    public var compressAll: Bool { self == .all }
    public var enabled: Bool { self != .none }
}

/// 标点挤压规则：只做字符判定与浮点运算（对齐 Android `PunctuationCompressRule`）。
public enum PunctuationCompressRule {
    public static let classNone = 0
    /// 前置标点，禁止出现在行尾
    public static let classOpen = 1
    /// 后置标点，禁止出现在行首
    public static let classClose = 2

    /// 从右侧裁剪，字形偏左
    public static let trimRight = 0
    /// 从左侧裁剪，字形偏右
    public static let trimLeft = 1
    /// 两侧同时裁剪，字形居中
    public static let trimBoth = 2

    private static let openChars = "“‘（〔［｛〈《「『【〖〝﹁﹃"
    private static let closeChars = "”’）〕］｝〉》」』】〗〞﹂﹄。，、；：！？．"
    private static let chars = openChars + closeChars
    private static let charIndex: [Character: Int] = {
        var map: [Character: Int] = [:]
        for (index, char) in chars.enumerated() { map[char] = index }
        return map
    }()

    public static let size = chars.count

    public static func charAt(_ index: Int) -> Character {
        Array(chars)[index]
    }

    /// 标点在挤压表中的下标，非标点返回 -1。
    public static func indexOf(_ char: Character) -> Int {
        charIndex[char] ?? -1
    }

    /// 簇的标点下标：仅单码元簇参与（多码元簇可能改变字宽或墨迹位置，不复用裸基字符测量）。
    public static func indexOfCluster(_ cluster: String) -> Int {
        guard cluster.utf16.count == 1, let char = cluster.first else { return -1 }
        return indexOf(char)
    }

    public static func classOf(index: Int) -> Int {
        if index < 0 { return classNone }
        return index < openChars.count ? classOpen : classClose
    }

    public static func charClass(_ char: Character) -> Int {
        classOf(index: indexOf(char))
    }

    /// 相邻标点中当前这个是否挤压：
    /// 后置接前置时两个都挤压；同类相接时挤压前一个，合计让出一个字宽。
    public static func compressAdjacent(charClass: Int, prevClass: Int, nextClass: Int) -> Bool {
        switch charClass {
        case classClose:
            return nextClass != classNone
        case classOpen:
            return prevClass == classClose || nextClass == classOpen
        default:
            return false
        }
    }

    /// 裁剪方向：一侧空白明显多于另一侧时只裁空的那侧，两侧相当时均分。
    public static func trimSide(leftSpace: CGFloat, rightSpace: CGFloat) -> Int {
        if rightSpace >= leftSpace * 2 { return trimRight }
        if leftSpace >= rightSpace * 2 { return trimLeft }
        return trimBoth
    }

    /// 可裁掉的宽度：目标是压到半角，但不超过该侧空白，字形不会压到相邻字上。
    public static func trimWidth(width: CGFloat, em: CGFloat, leftSpace: CGFloat, rightSpace: CGFloat) -> CGFloat {
        if width < em * 0.9 { return 0 }
        let space: CGFloat
        switch trimSide(leftSpace: leftSpace, rightSpace: rightSpace) {
        case trimRight: space = rightSpace
        case trimLeft: space = leftSpace
        default: space = 2 * min(leftSpace, rightSpace)
        }
        return min(width / 2, max(0, space))
    }

    /// 裁剪后字形的绘制偏移（保留规则；iOS 通过字距调整实现位移）。
    public static func drawOffset(side: Int, trim: CGFloat) -> CGFloat {
        guard trim > 0 else { return 0 }
        switch side {
        case trimLeft: return -trim
        case trimBoth: return -trim / 2
        default: return 0
        }
    }
}

/// 段落/行挤压结果：UTF-16 位置 → 附加字距（负值，叠加在基准字距上）。
public struct PunctuationAdjustment: Sendable, Hashable {
    /// UTF-16 index → 字距调整量（单位 point）。
    public var kerns: [Int: CGFloat]
    /// 已在段落级挤压过的 UTF-16 位置。
    public var compressed: Set<Int>

    public init(kerns: [Int: CGFloat] = [:], compressed: Set<Int> = []) {
        self.kerns = kerns
        self.compressed = compressed
    }
}

/// 按当前字体测量标点字形空白并给出挤压字距（对齐 Android `PunctuationCompressor`）。
///
/// iOS 通过逐字 `kCTKernAttributeName` 调整实现挤压：裁右侧 → 调整该字字距；裁左侧 → 调整前一字字距（把该字左移）。
public final class PunctuationCompressor {
    private let font: CTFont
    private let em: CGFloat
    private var cache: [Character: (trim: CGFloat, side: Int)] = [:]

    public init(font: CTFont) {
        self.font = font
        self.em = Self.measureWidth("我", font: font)
    }

    /// 单个标点的可裁剪宽度与方向；非标点返回 (0, trimRight)。
    public func trim(for char: Character) -> (trim: CGFloat, side: Int) {
        if let cached = cache[char] { return cached }
        guard PunctuationCompressRule.indexOf(char) >= 0 else {
            cache[char] = (0, PunctuationCompressRule.trimRight)
            return (0, PunctuationCompressRule.trimRight)
        }
        let text = String(char)
        let line = Self.makeLine(text, font: font)
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let leftSpace = max(0, ink.minX)
        let rightSpace = max(0, width - ink.maxX)
        let side = PunctuationCompressRule.trimSide(leftSpace: leftSpace, rightSpace: rightSpace)
        let trim = PunctuationCompressRule.trimWidth(width: width, em: em, leftSpace: leftSpace, rightSpace: rightSpace)
        let result = (trim: trim, side: side)
        cache[char] = result
        return result
    }

    /// 段落级挤压（相邻标点 / 全部标点）：位置为段落文本 UTF-16 索引。
    public func paragraphAdjustment(text: String, mode: PunctuationCompressMode) -> PunctuationAdjustment {
        guard mode.compressAdjacent || mode.compressAll, !text.isEmpty else { return PunctuationAdjustment() }
        let chars = Self.indexedCharacters(text)
        var kerns: [Int: CGFloat] = [:]
        var compressed = Set<Int>()

        func apply(_ char: (index: Int, character: Character), previous: (index: Int, character: Character)?, trim: CGFloat, side: Int) {
            let right: CGFloat
            let left: CGFloat
            switch side {
            case PunctuationCompressRule.trimLeft:
                right = 0
                left = trim
            case PunctuationCompressRule.trimBoth:
                if previous != nil {
                    left = trim / 2
                    right = trim / 2
                } else {
                    left = 0
                    right = trim
                }
            default:
                left = 0
                right = trim
            }
            if right > 0 {
                kerns[char.index, default: 0] -= right
            }
            if left > 0 {
                if let previous {
                    kerns[previous.index, default: 0] -= left
                } else {
                    kerns[char.index, default: 0] -= left
                }
            }
            compressed.insert(char.index)
        }

        for (position, item) in chars.enumerated() {
            let charClass = PunctuationCompressRule.charClass(item.character)
            guard charClass != PunctuationCompressRule.classNone else { continue }
            let prevClass = position > 0 ? PunctuationCompressRule.charClass(chars[position - 1].character) : PunctuationCompressRule.classNone
            let nextClass = position + 1 < chars.count ? PunctuationCompressRule.charClass(chars[position + 1].character) : PunctuationCompressRule.classNone
            let hit = mode.compressAll || PunctuationCompressRule.compressAdjacent(
                charClass: charClass, prevClass: prevClass, nextClass: nextClass
            )
            guard hit else { continue }
            let info = trim(for: item.character)
            guard info.trim >= 0.5 else { continue }
            let previous = position > 0 ? chars[position - 1] : nil
            apply(item, previous: previous, trim: info.trim, side: info.side)
        }
        return PunctuationAdjustment(kerns: kerns, compressed: compressed)
    }

    /// 行尾标点挤压：只压该行最后一个后置标点；返回行内相对 UTF-16 位置的 kerns 与总裁剪宽度。
    public func lineEndKern(
        lineText: String,
        paragraphStartOffset: Int,
        alreadyCompressed: Set<Int>,
        mode: PunctuationCompressMode
    ) -> (kerns: [Int: CGFloat], trim: CGFloat) {
        guard mode.compressLineEnd else { return ([:], 0) }
        let chars = Self.indexedCharacters(lineText)
        guard let last = chars.last(where: { !$0.character.isWhitespace }),
              last.character.utf16.count == 1,
              PunctuationCompressRule.charClass(last.character) == PunctuationCompressRule.classClose,
              !alreadyCompressed.contains(paragraphStartOffset + last.index) else { return ([:], 0) }
        let info = trim(for: last.character)
        guard info.trim >= 0.5 else { return ([:], 0) }
        if info.side == PunctuationCompressRule.trimLeft,
           let previous = chars.last(where: { $0.index < last.index && !$0.character.isWhitespace }) {
            return ([previous.index: -info.trim], info.trim)
        }
        return ([last.index: -info.trim], info.trim)
    }

    private static func indexedCharacters(_ text: String) -> [(index: Int, character: Character)] {
        var result: [(index: Int, character: Character)] = []
        var index = 0
        for character in text {
            result.append((index, character))
            index += character.utf16.count
        }
        return result
    }

    private static func makeLine(_ text: String, font: CTFont) -> CTLine {
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(rawValue: kCTFontAttributeName as String): font
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }

    private static func measureWidth(_ text: String, font: CTFont) -> CGFloat {
        let line = makeLine(text, font: font)
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }
}

/// 段首标点悬挂规则（对齐 Android `HangingPunctuationRule`）。
///
/// 段落以缩进 + 起始引号开头时，引号悬挂进缩进内，使正文首字与其他段落对齐。
public enum HangingPunctuationRule {
    private static let hangingChars = "“‘「『﹁﹃\"'"

    public static func isHangingChar(_ char: Character) -> Bool {
        hangingChars.contains(char)
    }

    /// 文本（已去掉首行缩进空白）是否以可悬挂的前置标点开头。
    public static func shouldHang(text: String) -> Bool {
        guard let first = text.first, isHangingChar(first) else { return false }
        return !isRightToLeft(text)
    }

    /// 首个强方向字符是否右向（跳过中性字符），右向段落不悬挂。
    public static func isRightToLeft(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            let v = scalar.value
            // 简单覆盖阿拉伯/希伯来强方向区间；其余视为中性或左向。
            if (0x0590...0x08FF).contains(v) || (0xFB1D...0xFDFF).contains(v) || (0xFE70...0xFEFF).contains(v) {
                return true
            }
            if (0x0041...0x005A).contains(v) || (0x0061...0x007A).contains(v)
                || (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v)
                || (0x3000...0x303F).contains(v) || (0xFF00...0xFFEF).contains(v) {
                return false
            }
        }
        return false
    }

    /// 悬挂宽度：首字符（前置标点）的排版宽度（含字距）。
    public static func hangingWidth(text: String, font: CTFont, kern: CGFloat) -> CGFloat {
        guard let first = text.first, isHangingChar(first) else { return 0 }
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(rawValue: kCTFontAttributeName as String): font,
            NSAttributedString.Key(rawValue: kCTKernAttributeName as String): NSNumber(value: Double(kern))
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(first), attributes: attributes))
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }
}
