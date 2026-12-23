import Testing
import Foundation
import ZIPFoundation
@testable import LegadoRuleEngine
import LegadoCore
import LegadoNetwork

// MARK: - 测试用最小 TrueType 构造器

private enum TTFBuilder {
    static func u16(_ v: Int) -> [UInt8] { [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
    static func i16(_ v: Int) -> [UInt8] { u16(v & 0xFFFF) }
    static func u32(_ v: Int) -> [UInt8] {
        [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }

    /// 生成只含简单轮廓字形的 TTF：glyph 0 为空，其余 glyph 为三角形/多边形轮廓。
    /// `glyphs`: (Unicode 码点, 轮廓点数组)。
    static func make(glyphs: [(code: UInt32, points: [(Int, Int)])]) -> Data {
        var glyf = Data()
        // glyph 0 固定为空字形（loca[0] == loca[1] == 0）
        var locaOffsets: [Int] = [0, 0]
        for glyph in glyphs {
            let pts = glyph.points
            let xs = pts.map(\.0)
            let ys = pts.map(\.1)
            var data: [UInt8] = []
            data += i16(1) // numberOfContours
            data += i16(xs.min() ?? 0)
            data += i16(ys.min() ?? 0)
            data += i16(xs.max() ?? 0)
            data += i16(ys.max() ?? 0)
            data += u16(pts.count - 1) // endPtsOfContours[0]
            data += u16(0) // instructionLength
            data += [UInt8](repeating: 0x01, count: pts.count) // flags: on-curve, 16-bit 增量
            // glyf 坐标为相对前一点的增量
            var previous = 0
            for x in xs { data += i16(x - previous); previous = x }
            previous = 0
            for y in ys { data += i16(y - previous); previous = y }
            if data.count % 2 == 1 { data.append(0) }
            glyf.append(contentsOf: data)
            locaOffsets.append(glyf.count)
        }
        let glyphCount = glyphs.count + 1

        // loca（短格式，偏移 / 2）
        var loca: [UInt8] = []
        for offset in locaOffsets { loca += u16(offset / 2) }

        // head（54 字节）
        var head: [UInt8] = []
        head += u32(0x00010000) // version
        head += u32(0) // fontRevision
        head += u32(0) // checkSumAdjustment
        head += u32(0x5F0F3CF5) // magicNumber
        head += u16(0) // flags
        head += u16(1000) // unitsPerEm @18
        head += [UInt8](repeating: 0, count: 16) // created / modified
        head += i16(0) + i16(0) + i16(100) + i16(100) // bbox
        head += u16(0) // macStyle
        head += u16(8) // lowestRecPPEM
        head += i16(2) // fontDirectionHint
        head += i16(0) // indexToLocFormat @50 = 短格式
        head += i16(0) // glyphDataFormat
        precondition(head.count == 54)

        // maxp（32 字节）
        var maxp: [UInt8] = []
        maxp += u32(0x00010000)
        maxp += u16(glyphCount)
        maxp += [UInt8](repeating: 0, count: 26)

        // cmap：format 12 子表，每个码点一组
        let sorted = glyphs.enumerated().sorted { $0.element.code < $1.element.code }
        let subtableLength = 16 + 12 * sorted.count
        var subtable: [UInt8] = []
        subtable += u16(12) // format
        subtable += u16(0) // reserved
        subtable += u32(subtableLength)
        subtable += u32(0) // language
        subtable += u32(sorted.count)
        for (index, item) in sorted {
            subtable += u32(Int(item.code))
            subtable += u32(Int(item.code))
            subtable += u32(index + 1)
        }
        var cmap: [UInt8] = []
        cmap += u16(0) // version
        cmap += u16(1) // numTables
        cmap += u16(3) + u16(10) + u32(12) // 记录：platform 3 / encoding 10 / offset 12
        cmap += subtable

        let tables: [(String, [UInt8])] = [
            ("cmap", cmap), ("glyf", [UInt8](glyf)), ("head", head), ("loca", loca), ("maxp", maxp)
        ]
        var out: [UInt8] = []
        out += u32(0x00010000)
        out += u16(tables.count)
        out += u16(0) + u16(0) + u16(0) // searchRange / entrySelector / rangeShift
        var offset = 12 + 16 * tables.count
        var records: [UInt8] = []
        var body: [UInt8] = []
        for (tag, data) in tables {
            records += Array(tag.utf8)
            records += u32(0) // checksum
            records += u32(offset)
            records += u32(data.count)
            body += data
            let padded = (data.count + 3) / 4 * 4
            body += [UInt8](repeating: 0, count: padded - data.count)
            offset += padded
        }
        out += records
        out += body
        return Data(out)
    }

    static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
}

@Suite("Phase 9 压缩包与 TTF 字体 API")
struct Phase9ArchiveFontTests {

    private func makeZip(entries: [(String, String)]) throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("phase9-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: url) }
        let archive = try Archive(url: url, accessMode: .create)
        for (path, text) in entries {
            let data = Data(text.utf8)
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count), provider: { position, size in
                data.subdata(in: Int(position)..<Int(position) + size)
            })
        }
        return try Data(contentsOf: url)
    }

    // MARK: - 格式识别

    @Test("压缩包魔数识别：zip / rar / 7z / 未知")
    func archiveDetection() {
        #expect(ArchiveFormat.detect(Data([0x50, 0x4B, 0x03, 0x04, 0x14, 0x00])) == .zip)
        #expect(ArchiveFormat.detect(Data([0x50, 0x4B, 0x05, 0x06])) == .zip)
        #expect(ArchiveFormat.detect(Data([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00])) == .rar)
        #expect(ArchiveFormat.detect(Data([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C, 0x00])) == .sevenZip)
        #expect(ArchiveFormat.detect(Data("hello".utf8)) == .unknown)
        #expect(ArchiveFormat.detect(Data()) == .unknown)
        #expect(ArchiveFormat.rar.displayName == "rar")
        #expect(ArchiveFormat.sevenZip.displayName == "7z")
    }

    // MARK: - ZIP 读取 / 解压

    @Test("ZIP：读取指定条目、前导斜杠兼容、缺条目报错")
    func zipEntry() throws {
        let zip = try makeZip(entries: [("dir/a.txt", "zip-hello"), ("b.txt", "第二个文件")])
        let a = try ArchiveSupport.entryData(in: zip, path: "dir/a.txt")
        #expect(String(decoding: a, as: UTF8.self) == "zip-hello")
        let withSlash = try ArchiveSupport.entryData(in: zip, path: "/dir/a.txt")
        #expect(String(decoding: withSlash, as: UTF8.self) == "zip-hello")
        let b = try ArchiveSupport.entryData(in: zip, path: "b.txt")
        #expect(String(decoding: b, as: UTF8.self) == "第二个文件")

        #expect(throws: ArchiveSupportError.entryNotFound("missing.txt")) {
            _ = try ArchiveSupport.entryData(in: zip, path: "missing.txt")
        }
    }

    @Test("ZIP：解压全部条目到目录（数据与本地文件两种入口）")
    func zipExtractAll() throws {
        let zip = try makeZip(entries: [("dir/a.txt", "alpha"), ("b.txt", "beta")])
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("phase9-out-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dest) }
        let outPath = try ArchiveSupport.extractAll(data: zip, to: dest)
        #expect(outPath == dest.path)
        #expect(try String(contentsOf: dest.appendingPathComponent("dir/a.txt"), encoding: .utf8) == "alpha")
        #expect(try String(contentsOf: dest.appendingPathComponent("b.txt"), encoding: .utf8) == "beta")

        let zipFile = FileManager.default.temporaryDirectory.appendingPathComponent("phase9-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: zipFile) }
        try zip.write(to: zipFile)
        let dest2 = FileManager.default.temporaryDirectory.appendingPathComponent("phase9-out2-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dest2) }
        _ = try ArchiveSupport.extractAll(fileURL: zipFile, to: dest2)
        #expect(try String(contentsOf: dest2.appendingPathComponent("b.txt"), encoding: .utf8) == "beta")
    }

    @Test("RAR / 7z / 未知格式：返回明确中文不支持错误")
    func unsupportedFormats() throws {
        let rar = Data([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00] + [UInt8](repeating: 0, count: 32))
        let sevenZip = Data([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C, 0x00] + [UInt8](repeating: 0, count: 32))
        do {
            _ = try ArchiveSupport.entryData(in: rar, path: "a.txt")
            Issue.record("rar 应抛出错误")
        } catch let error as ArchiveSupportError {
            #expect(error == .unsupportedFormat(.rar))
            #expect(error.localizedDescription.contains("暂不支持 rar"))
        }
        #expect(throws: ArchiveSupportError.unsupportedFormat(.sevenZip)) {
            _ = try ArchiveSupport.entryData(in: sevenZip, path: "a.txt")
        }
        #expect(throws: ArchiveSupportError.unsupportedFormat(.unknown)) {
            _ = try ArchiveSupport.entryData(in: Data("plain".utf8), path: "a.txt")
        }
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("phase9-unsupported-\(UUID().uuidString)")
        #expect(throws: ArchiveSupportError.unsupportedFormat(.rar)) {
            _ = try ArchiveSupport.extractAll(data: rar, to: dest)
        }
        #expect(throws: ArchiveSupportError.unsupportedFormat(.rar)) {
            _ = try ArchiveSupport.entryData(in: rar, path: "a.txt", format: .rar)
        }
    }

    @Test("JS 桥：getZipStringContent / getZipByteArrayContent / unzipFile；rar 返回空并记日志")
    func jsZipBridge() throws {
        let zip = try makeZip(entries: [("dir/a.txt", "zip-hello")])
        let zipFile = JSRuntime.cacheDirectory().appendingPathComponent("p9-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: zipFile) }
        try zip.write(to: zipFile)
        let name = zipFile.lastPathComponent
        let logs = JSLogCollector(limit: 20)
        let rt = JSRuntime(http: MockHTTPClient(), logs: logs)
        #expect(rt.evaluateSync("java.getZipStringContent('\(name)', 'dir/a.txt')") as? String == "zip-hello")
        #expect(rt.evaluateSync("java.getZipByteArrayContent('\(name)', 'dir/a.txt').length") as? Double == 9)
        #expect(rt.evaluateSync("java.getZipByteArrayContent('\(name)', 'dir/a.txt').map(function(b){return String.fromCharCode(b)}).join('')") as? String == "zip-hello")
        let unzipped = rt.evaluateSync("java.unzipFile('\(name)')") as? String
        #expect(unzipped?.contains("unzipped-") == true)
        #expect(rt.evaluateSync("java.unArchiveFile('\(name)')") as? String == unzipped)

        // rar 十六进制数据：明确不支持，返回空串并写日志
        let rar = Data([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00] + [UInt8](repeating: 0, count: 32))
        let rarHex = TTFBuilder.hex(rar)
        #expect(rt.evaluateSync("java.getRarStringContent('\(rarHex)', 'a.txt')") as? String == "")
        #expect(rt.evaluateSync("java.get7zByteArrayContent('\(rarHex)', 'a.txt').length") as? Double == 0)
        #expect(logs.snapshot().contains { $0.contains("暂不支持 rar") })
        // 不存在的条目
        #expect(rt.evaluateSync("java.getZipStringContent('\(name)', 'none.txt')") as? String == "")
    }

    // MARK: - TTF 解析与字体混淆还原

    private let triangle: [(Int, Int)] = [(0, 0), (10, 0), (0, 10)]
    private let square: [(Int, Int)] = [(0, 0), (20, 0), (20, 20), (0, 20)]

    @Test("TTF：表解析、cmap format 12、glyphId 与轮廓指纹")
    func ttfParsing() throws {
        // 正确字体：A→三角，B→方块，C→三角（与 A 同轮廓）
        let data = TTFBuilder.make(glyphs: [(0x41, triangle), (0x42, square), (0x43, triangle)])
        let font = try #require(TTFFont(data: data))
        #expect(font.numGlyphs == 4)
        #expect(font.unitsPerEm == 1000)
        #expect(font.glyphId(forUnicode: 0x41) == 1)
        #expect(font.glyphId(forUnicode: 0x42) == 2)
        #expect(font.glyphId(forUnicode: 0x43) == 3)
        #expect(font.glyphId(forUnicode: 0x5A) == 0)
        #expect(font.glyph(forUnicode: 0x41) == "0,0|10,0|0,10")
        #expect(font.glyph(forUnicode: 0x42) == "0,0|20,0|20,20|0,20")
        // 同轮廓取最小码点
        #expect(font.unicode(forGlyph: "0,0|10,0|0,10") == 0x41)
        #expect(font.unicode(forGlyph: "0,0|20,0|20,20|0,20") == 0x42)
        #expect(font.unicode(forGlyph: "不存在") == 0)
        #expect(font.glyph(forUnicode: 0x5A) == nil)

        // 非法数据
        #expect(TTFFont(data: Data()) == nil)
        #expect(TTFFont(data: Data("not-a-font".utf8)) == nil)
        #expect(TTFFont(data: Data(repeating: 0, count: 100)) == nil)
    }

    @Test("字体还原：错字字体 → 正确字体轮廓反查；空白保留；filter 丢弃缺失字符")
    func fontRestore() throws {
        // 正确字体：A→三角，B→方块
        let correct = try #require(TTFFont(data: TTFBuilder.make(glyphs: [(0x41, triangle), (0x42, square)])))
        // 混淆字体：A→方块，B→三角（码点与轮廓互换）
        let obfuscated = try #require(TTFFont(data: TTFBuilder.make(glyphs: [(0x41, square), (0x42, triangle)])))

        #expect(TTFFont.restoreFont(text: "AB", obfuscated: obfuscated, correct: correct) == "BA")
        #expect(TTFFont.restoreFont(text: "A B", obfuscated: obfuscated, correct: correct) == "B A")
        #expect(TTFFont.restoreFont(text: "A\tB", obfuscated: obfuscated, correct: correct) == "B\tA")

        // 错字字体不存在的字符 Z：filter=false 原样保留，filter=true 丢弃
        #expect(TTFFont.restoreFont(text: "AZB", obfuscated: obfuscated, correct: correct, filter: false) == "BZA")
        #expect(TTFFont.restoreFont(text: "AZB", obfuscated: obfuscated, correct: correct, filter: true) == "BA")

        #expect(TTFFont.isBlankUnicode(0x20))
        #expect(TTFFont.isBlankUnicode(0x09))
        #expect(TTFFont.isBlankUnicode(0x3000) == false)
        #expect(TTFFont.isBlankUnicode(0x41) == false)
    }

    @Test("JS 桥：java.queryTTF 句柄、glyph 查询、缓存复用、base64 / 本地文件、replaceFont")
    func jsTTFBridge() throws {
        let correctData = TTFBuilder.make(glyphs: [(0x41, triangle), (0x42, square)])
        let obfuscatedData = TTFBuilder.make(glyphs: [(0x41, square), (0x42, triangle)])
        let logs = JSLogCollector(limit: 20)
        let rt = JSRuntime(http: MockHTTPClient(), logs: logs)

        let hex = TTFBuilder.hex(correctData)
        // 解析与查询
        #expect(rt.evaluateSync("var f = java.queryTTF('\(hex)', true); f ? 'ok' : 'null'") as? String == "ok")
        #expect(rt.evaluateSync("f.getGlyfIdByUnicode(65)") as? Double == 1)
        #expect(rt.evaluateSync("f.getGlyfIdByUnicode(90)") as? Double == 0)
        #expect(rt.evaluateSync("f.getGlyfByUnicode(65)") as? String == "0,0|10,0|0,10")
        #expect(rt.evaluateSync("f.getGlyfByUnicode(90)") == nil || rt.evaluateSync("f.getGlyfByUnicode(90)") is NSNull)
        #expect(rt.evaluateSync("f.getUnicodeByGlyf('0,0|20,0|20,20|0,20')") as? Double == 66)
        #expect(rt.evaluateSync("f.isBlankUnicode(32)") as? Bool == true)
        #expect(rt.evaluateSync("f.isBlankUnicode(65)") as? Bool == false)

        // 缓存：相同数据 useCache=true 复用句柄；useCache=false 每次新句柄
        #expect(rt.evaluateSync("java.queryTTF('\(hex)', true).__handle === f.__handle") as? Bool == true)
        #expect(rt.evaluateSync("java.queryTTF('\(hex)', false).__handle === f.__handle") as? Bool == false)

        // base64 / 本地文件
        let b64 = correctData.base64EncodedString()
        #expect(rt.evaluateSync("java.queryBase64TTF('\(b64)').getGlyfIdByUnicode(66)") as? Double == 2)
        let ttfName = "p9-\(UUID().uuidString).ttf"
        let ttfURL = JSRuntime.cacheDirectory().appendingPathComponent(ttfName)
        defer { try? FileManager.default.removeItem(at: ttfURL) }
        try correctData.write(to: ttfURL)
        #expect(rt.evaluateSync("java.queryTTF('\(ttfName)', true).getGlyfIdByUnicode(65)") as? Double == 1)

        // 非法数据 → null 并记日志
        #expect(rt.evaluateSync("java.queryTTF('not-a-font', true)") == nil || rt.evaluateSync("java.queryTTF('not-a-font', true)") is NSNull)
        #expect(logs.snapshot().contains { $0.contains("字体解析失败") })

        // replaceFont：错字字体 → 正确字体
        let obfHex = TTFBuilder.hex(obfuscatedData)
        #expect(rt.evaluateSync("""
        var obf = java.queryTTF('\(obfHex)', true);
        var ok = java.queryTTF('\(hex)', true);
        java.replaceFont('AB', obf, ok, false)
        """) as? String == "BA")
        #expect(rt.evaluateSync("""
        var obf2 = java.queryTTF('\(obfHex)', true);
        var ok2 = java.queryTTF('\(hex)', true);
        java.replaceFont('AZB', obf2, ok2, true)
        """) as? String == "BA")
    }
}
