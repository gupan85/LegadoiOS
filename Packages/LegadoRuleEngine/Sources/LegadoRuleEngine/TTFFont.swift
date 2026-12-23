import Foundation

/// 自研 TrueType（sfnt）解析器，用于书源 JS `java.queryTTF` / `java.replaceFont` 的字体混淆还原。
///
/// 对齐 Android `QueryTTF`（`app/src/main/java/io/legado/app/model/analyzeRule/QueryTTF.java`）：
/// - 解析表目录、`head`（unitsPerEm / indexToLocFormat）、`maxp`（numGlyphs）、
///   `cmap`（format 0/4/6/12，Unicode → glyphId）、`loca`（短/长偏移）、`glyf`（简单/复合字形）；
/// - 简单字形输出轮廓点串 `"x,y|x,y..."`，复合字形输出 `"[{flags:..,glyphIndex:..,...}]"`；
/// - 以「轮廓点串」为指纹在错字字体与正确字体之间反查，实现混淆字体文本还原。
///
/// 仅解析轮廓坐标，不依赖 CoreText，可在任意平台单测。
public struct TTFFont: Sendable {
    public let numGlyphs: Int
    public let unitsPerEm: Int
    public let unicodeToGlyphId: [UInt32: Int]
    /// Unicode → 轮廓指纹（字形为空/指向 0 号字形时缺失）。
    public let unicodeToGlyph: [UInt32: String]
    /// 轮廓指纹 → Unicode（同一指纹多个码点时取最小码点，保证确定性）。
    public let glyphToUnicode: [String: UInt32]

    public init?(data: Data) {
        guard let parsed = Self.parse(data) else { return nil }
        self = parsed
    }

    // MARK: - Public queries

    public func glyphId(forUnicode scalar: UInt32) -> Int {
        unicodeToGlyphId[scalar] ?? 0
    }

    public func glyph(forUnicode scalar: UInt32) -> String? {
        unicodeToGlyph[scalar]
    }

    public func unicode(forGlyph glyph: String) -> UInt32 {
        glyphToUnicode[glyph] ?? 0
    }

    /// 空白字符（对齐 Android `isBlankUnicode`）：还原时原样保留。
    public static func isBlankUnicode(_ scalar: UInt32) -> Bool {
        switch scalar {
        case 0x0009, 0x0020, 0x00A0, 0x2002, 0x2003, 0x2007, 0x200A, 0x200B, 0x200C, 0x200D, 0x202F, 0x205F:
            return true
        default:
            return false
        }
    }

    /// 混淆字体还原（对齐 Android `JsExtensions.replaceFont`）：
    /// 逐码点取错字字体轮廓指纹，在正确字体中反查 Unicode；`filter=true` 时删除错字字体中不存在的字符。
    public static func restoreFont(text: String, obfuscated: TTFFont, correct: TTFFont, filter: Bool = false) -> String {
        var output = ""
        output.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            let code = scalar.value
            if isBlankUnicode(code) {
                output.unicodeScalars.append(scalar)
                continue
            }
            var glyph: String? = obfuscated.glyph(forUnicode: code)
            if obfuscated.glyphId(forUnicode: code) == 0 { glyph = nil }
            if filter, glyph == nil { continue }
            guard let glyph else {
                output.unicodeScalars.append(scalar)
                continue
            }
            let mapped = correct.unicode(forGlyph: glyph)
            if mapped != 0, let scalar = UnicodeScalar(mapped) {
                output.unicodeScalars.append(scalar)
            } else {
                output.unicodeScalars.append(scalar)
            }
        }
        return output
    }

    // MARK: - Parsing

    private struct Table {
        let offset: Int
        let length: Int
    }

    private static func parse(_ data: Data) -> TTFFont? {
        let bytes = [UInt8](data)
        guard bytes.count >= 12 else { return nil }
        func u16(_ o: Int) -> Int? {
            guard o >= 0, o + 2 <= bytes.count else { return nil }
            return Int(bytes[o]) << 8 | Int(bytes[o + 1])
        }
        func i16(_ o: Int) -> Int? {
            guard let v = u16(o) else { return nil }
            return v >= 0x8000 ? v - 0x10000 : v
        }
        func u32(_ o: Int) -> Int? {
            guard o >= 0, o + 4 <= bytes.count else { return nil }
            return Int(bytes[o]) << 24 | Int(bytes[o + 1]) << 16 | Int(bytes[o + 2]) << 8 | Int(bytes[o + 3])
        }

        guard let numTables = u16(4), numTables > 0, 12 + numTables * 16 <= bytes.count else { return nil }
        var tables: [String: Table] = [:]
        for index in 0..<numTables {
            let base = 12 + index * 16
            let tag = String(bytes: bytes[base..<(base + 4)], encoding: .ascii) ?? ""
            guard let offset = u32(base + 8), let length = u32(base + 12) else { continue }
            guard offset >= 0, length >= 0, offset + length <= bytes.count else { continue }
            tables[tag] = Table(offset: offset, length: length)
        }
        guard let head = tables["head"], let maxp = tables["maxp"], let cmap = tables["cmap"],
              let loca = tables["loca"], let glyf = tables["glyf"] else { return nil }

        let unitsPerEm = u16(head.offset + 18) ?? 1000
        let indexToLocFormat = i16(head.offset + 50) ?? 0
        guard let glyphCount = u16(maxp.offset + 4), glyphCount > 0 else { return nil }

        // cmap：Unicode → glyphId（按 Android 顺序解析 format 0/4/6，并补充 format 12）。
        var unicodeToGlyphId: [UInt32: Int] = [:]
        guard let cmapCount = u16(cmap.offset + 2) else { return nil }
        var seenOffsets = Set<Int>()
        for index in 0..<cmapCount {
            let recordBase = cmap.offset + 4 + index * 8
            guard let subOffset = u32(recordBase + 4) else { continue }
            let fmtBase = cmap.offset + subOffset
            guard seenOffsets.insert(subOffset).inserted, let format = u16(fmtBase) else { continue }
            switch format {
            case 0:
                guard let length = u16(fmtBase + 2) else { break }
                let start = fmtBase + 6
                for code in 0..<max(0, length - 6) {
                    let g = Int(bytes[start + code])
                    if g != 0 { unicodeToGlyphId[UInt32(code)] = g }
                }
            case 4:
                guard let length = u16(fmtBase + 2), let segCountX2 = u16(fmtBase + 6), segCountX2 > 0 else { break }
                let segCount = segCountX2 / 2
                var cursor = fmtBase + 14
                var endCodes: [Int] = []
                for _ in 0..<segCount { endCodes.append(u16(cursor) ?? 0); cursor += 2 }
                cursor += 2 // reservedPad
                var startCodes: [Int] = []
                for _ in 0..<segCount { startCodes.append(u16(cursor) ?? 0); cursor += 2 }
                var idDeltas: [Int] = []
                for _ in 0..<segCount { idDeltas.append(i16(cursor) ?? 0); cursor += 2 }
                let idRangeOffsetBase = cursor
                var idRangeOffsets: [Int] = []
                for _ in 0..<segCount { idRangeOffsets.append(u16(cursor) ?? 0); cursor += 2 }
                let glyphIdArrayStart = cursor
                let glyphIdArrayLength = max(0, (length - 16 - segCount * 8) / 2)
                for segment in 0..<segCount {
                    let start = startCodes[segment]
                    let end = endCodes[segment]
                    guard start <= end, end != 0xFFFF || start != 0xFFFF else { continue }
                    let delta = idDeltas[segment]
                    let rangeOffset = idRangeOffsets[segment]
                    for unicode in start...end {
                        var glyphId = 0
                        if rangeOffset == 0 {
                            glyphId = (unicode + delta) & 0xFFFF
                        } else {
                            let gIndex = rangeOffset / 2 + unicode - start + segment - segCount
                            if gIndex >= 0, gIndex < glyphIdArrayLength {
                                let addr = glyphIdArrayStart + gIndex * 2
                                glyphId = ((u16(addr) ?? 0) + delta) & 0xFFFF
                            }
                        }
                        if glyphId != 0 { unicodeToGlyphId[UInt32(unicode)] = glyphId }
                    }
                }
                _ = idRangeOffsetBase
            case 6:
                guard let firstCode = u16(fmtBase + 6), let entryCount = u16(fmtBase + 8) else { break }
                for i in 0..<entryCount {
                    let g = u16(fmtBase + 10 + i * 2) ?? 0
                    if g != 0 { unicodeToGlyphId[UInt32(firstCode + i)] = g }
                }
            case 12:
                guard let numGroups = u32(fmtBase + 12) else { break }
                for group in 0..<numGroups {
                    let base = fmtBase + 16 + group * 12
                    guard let startChar = u32(base), let endChar = u32(base + 4), let startGlyph = u32(base + 8) else { break }
                    guard startChar <= endChar, endChar - startChar < 0x110000 else { continue }
                    for code in startChar...endChar {
                        let g = startGlyph + (code - startChar)
                        if g != 0 { unicodeToGlyphId[UInt32(code)] = g }
                    }
                }
            default:
                break
            }
        }

        // loca：字形偏移表
        var locaOffsets: [Int] = []
        locaOffsets.reserveCapacity(glyphCount + 1)
        if indexToLocFormat == 0 {
            for i in 0...glyphCount {
                locaOffsets.append((u16(loca.offset + i * 2) ?? 0) * 2)
            }
        } else {
            for i in 0...glyphCount {
                locaOffsets.append(u32(loca.offset + i * 4) ?? 0)
            }
        }

        // glyf：轮廓指纹
        func glyphSignature(_ glyphId: Int) -> String? {
            guard glyphId >= 0, glyphId < glyphCount else { return nil }
            let start = locaOffsets[glyphId]
            let end = locaOffsets[glyphId + 1]
            guard end > start, glyf.offset + end <= bytes.count else { return nil }
            let base = glyf.offset + start
            guard let numberOfContours = i16(base) else { return nil }
            if numberOfContours >= 0 {
                var cursor = base + 10
                var endPts: [Int] = []
                for _ in 0..<numberOfContours {
                    endPts.append(u16(cursor) ?? 0)
                    cursor += 2
                }
                guard let lastEnd = endPts.last else { return nil }
                let pointCount = lastEnd + 1
                guard pointCount > 0 else { return nil }
                let instructionLength = u16(cursor) ?? 0
                cursor += 2 + instructionLength
                // flags
                var flags: [Int] = []
                flags.reserveCapacity(pointCount)
                while flags.count < pointCount, cursor < bytes.count {
                    let flag = Int(bytes[cursor]); cursor += 1
                    flags.append(flag)
                    if flag & 0x08 != 0, cursor < bytes.count {
                        let repeatCount = Int(bytes[cursor]); cursor += 1
                        for _ in 0..<repeatCount where flags.count < pointCount { flags.append(flag) }
                    }
                }
                guard flags.count >= pointCount else { return nil }
                // x coordinates
                var xs: [Int] = []
                xs.reserveCapacity(pointCount)
                var current = 0
                for i in 0..<pointCount {
                    let flag = flags[i]
                    if flag & 0x02 != 0 {
                        guard cursor < bytes.count else { return nil }
                        let delta = Int(bytes[cursor]); cursor += 1
                        current += (flag & 0x10 != 0) ? delta : -delta
                    } else if flag & 0x10 == 0 {
                        let delta = i16(cursor) ?? 0; cursor += 2
                        current += delta
                    }
                    xs.append(current)
                }
                // y coordinates
                var ys: [Int] = []
                ys.reserveCapacity(pointCount)
                current = 0
                for i in 0..<pointCount {
                    let flag = flags[i]
                    if flag & 0x04 != 0 {
                        guard cursor < bytes.count else { return nil }
                        let delta = Int(bytes[cursor]); cursor += 1
                        current += (flag & 0x20 != 0) ? delta : -delta
                    } else if flag & 0x20 == 0 {
                        let delta = i16(cursor) ?? 0; cursor += 2
                        current += delta
                    }
                    ys.append(current)
                }
                var parts: [String] = []
                parts.reserveCapacity(pointCount)
                for i in 0..<pointCount { parts.append("\(xs[i]),\(ys[i])") }
                return parts.joined(separator: "|")
            } else {
                // 复合字形
                var cursor = base + 10
                var components: [String] = []
                var guardCount = 0
                while cursor + 4 <= bytes.count, guardCount < 64 {
                    guardCount += 1
                    guard let flags = u16(cursor), let glyphIndex = u16(cursor + 2) else { break }
                    cursor += 4
                    var arg1 = 0, arg2 = 0
                    if flags & 0x0001 != 0 {
                        arg1 = i16(cursor) ?? 0; arg2 = i16(cursor + 2) ?? 0; cursor += 4
                    } else {
                        arg1 = cursor < bytes.count ? Int(bytes[cursor]) : 0
                        arg2 = cursor + 1 < bytes.count ? Int(bytes[cursor + 1]) : 0
                        cursor += 2
                    }
                    var xScale = 1.0, scale01 = 0.0, scale10 = 0.0, yScale = 1.0
                    func f2dot14(_ o: Int) -> Double { Double(i16(o) ?? 0) / 16384.0 }
                    if flags & 0x0008 != 0 {
                        let s = f2dot14(cursor); cursor += 2
                        xScale = s; yScale = s
                    } else if flags & 0x0040 != 0 {
                        xScale = f2dot14(cursor); yScale = f2dot14(cursor + 2); cursor += 4
                    } else if flags & 0x0080 != 0 {
                        xScale = f2dot14(cursor); scale01 = f2dot14(cursor + 2)
                        scale10 = f2dot14(cursor + 4); yScale = f2dot14(cursor + 6); cursor += 8
                    }
                    func fmt(_ v: Double) -> String {
                        if v == v.rounded() { return String(format: "%.1f", v) }
                        return String(format: "%.4f", v)
                    }
                    components.append("{flags:\(flags),glyphIndex:\(glyphIndex),arg1:\(arg1),arg2:\(arg2),xScale:\(fmt(xScale)),scale01:\(fmt(scale01)),scale10:\(fmt(scale10)),yScale:\(fmt(yScale))}")
                    if flags & 0x0020 == 0 { break }
                }
                return "[" + components.joined(separator: ",") + "]"
            }
        }

        var unicodeToGlyph: [UInt32: String] = [:]
        var glyphToUnicode: [String: UInt32] = [:]
        for code in unicodeToGlyphId.keys.sorted() {
            guard let gid = unicodeToGlyphId[code], gid < glyphCount else { continue }
            guard let signature = glyphSignature(gid) else { continue }
            unicodeToGlyph[code] = signature
            if glyphToUnicode[signature] == nil { glyphToUnicode[signature] = code }
        }
        return TTFFont(
            numGlyphs: glyphCount, unitsPerEm: unitsPerEm,
            unicodeToGlyphId: unicodeToGlyphId,
            unicodeToGlyph: unicodeToGlyph,
            glyphToUnicode: glyphToUnicode
        )
    }

    private init(numGlyphs: Int, unitsPerEm: Int, unicodeToGlyphId: [UInt32: Int], unicodeToGlyph: [UInt32: String], glyphToUnicode: [String: UInt32]) {
        self.numGlyphs = numGlyphs
        self.unitsPerEm = unitsPerEm
        self.unicodeToGlyphId = unicodeToGlyphId
        self.unicodeToGlyph = unicodeToGlyph
        self.glyphToUnicode = glyphToUnicode
    }
}
