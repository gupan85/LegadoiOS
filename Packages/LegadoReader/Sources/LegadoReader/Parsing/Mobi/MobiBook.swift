import Foundation

/// 目录节点（保留层级）。
struct MobiTOC: Sendable {
    var label: String
    var href: String
    var subitems: [MobiTOC]
}

/// NCX 条目（由 INDX/TAGX/CNCX 解析得到）。
struct MobiNCX {
    let index: Int
    let offset: Int?
    let size: Int?
    let label: String
    let headingLevel: Int?
    let pos: [Int]?
    let parent: Int?
    let firstChild: Int?
    let lastChild: Int?
    var children: [MobiNCX]?
}

struct MobiIndexEntry {
    let label: String
    let tagMap: [Int: [Int]]
}

struct MobiIndexData {
    let table: [MobiIndexEntry]
    let cncx: [Int: String]
}

/// MOBI/AZW3 公共基类（移植 `MobiBook.kt`）：文本记录偏移/解压、INDX 索引、NCX 目录、资源与封面。
class MobiBook {
    let pdb: MobiPDB
    let headers: MobiHeaderParser.Parsed
    let boundaryOffset: Int
    let resourceStart: Int
    let charset: String.Encoding
    let decompressor: MobiDecompressor
    private(set) var textRecordOffsets: [Int] = []
    var toc: [MobiTOC] = []
    /// section 下标 → 起始于该 section 的目录 href 列表。
    var sectionIdMap: [Int: [String]] = [:]

    var mobi: MobiHeader { headers.mobi }
    var palmdoc: PalmDocHeader { headers.palmdoc }
    var exth: [String: ExthValue] { headers.exth }

    init(pdb: MobiPDB, headers: MobiHeaderParser.Parsed, boundaryOffset: Int, resourceStart: Int) throws {
        guard let charset = MobiBinary.charset(for: headers.mobi.encoding) else {
            throw LocalBookParseError.unsupported("MOBI 字符编码不受支持（\(headers.mobi.encoding)）")
        }
        self.pdb = pdb
        self.headers = headers
        self.boundaryOffset = boundaryOffset
        self.resourceStart = resourceStart
        self.charset = charset

        let decompressor: MobiDecompressor
        switch headers.palmdoc.compression {
        case 1:
            decompressor = PlainDecompressor()
        case 2:
            decompressor = PalmDocDecompressor(textRecordSize: headers.palmdoc.recordSize)
        case 17480:
            let boundary = boundaryOffset
            let pd = pdb
            decompressor = try HuffCdicDecompressor(huffcdic: headers.mobi.huffcdic, numHuffcdic: headers.mobi.numHuffcdic) { index in
                pd.recordData(boundary + index)
            }
        default:
            throw LocalBookParseError.unsupported("MOBI 压缩方式不受支持（\(headers.palmdoc.compression)）")
        }
        self.decompressor = decompressor
        try buildTextRecordOffsets()
    }

    var metadata: MobiMetadata {
        let title = exth.string("title") ?? mobi.title
        return MobiMetadata(
            identifier: String(mobi.uid),
            title: title,
            authors: exth.strings("creator"),
            publisher: exth.string("publisher") ?? "",
            language: exth.string("language") ?? mobi.language,
            published: exth.string("date") ?? "",
            description: exth.string("description") ?? "",
            subjects: exth.strings("subject"),
            rights: exth.string("rights") ?? ""
        )
    }

    var totalTextLength: Int { textRecordOffsets.last ?? 0 }

    // MARK: - Records

    func getRecord(_ index: Int) -> [UInt8] {
        pdb.recordData(boundaryOffset + index)
    }

    func getTextRecord(_ index: Int) throws -> [UInt8] {
        guard index >= 0, index < palmdoc.numTextRecords else {
            throw LocalBookParseError.corrupt("MOBI 文本记录下标越界")
        }
        let raw = getRecord(index + 1)
        let trimmed = removeTrailingEntries(raw)
        return try decompressor.decompress(trimmed)
    }

    private func buildTextRecordOffsets() throws {
        var offset = 0
        var offsets: [Int] = []
        let count = min(palmdoc.numTextRecords, max(0, pdb.recordCount - boundaryOffset - 1))
        for i in 0..<count {
            let record = try getTextRecord(i)
            offset += record.count
            offsets.append(offset)
        }
        textRecordOffsets = offsets
    }

    /// 移除文本记录尾部的 trailing entries（对齐 `removeTrailingEntries`）。
    func removeTrailingEntries(_ bytes: [UInt8]) -> [UInt8] {
        let trailingFlags = mobi.trailingFlags
        if trailingFlags == 0 || bytes.isEmpty { return bytes }
        let multibyte = trailingFlags & 1 != 0
        let numTrailingEntries = (trailingFlags >> 1).nonzeroBitCount
        let lastIndex = bytes.count - 1
        var extraSize = 0
        for _ in 0..<numTrailingEntries {
            var value = 0
            let upper = max(0, lastIndex - extraSize)
            let lower = max(0, lastIndex - 4 - extraSize)
            if lower <= upper {
                for j in lower...upper {
                    let byte = Int(bytes[j])
                    if byte & 0b1000_0000 != 0 { value = 0 }
                    value = (value << 7) | (byte & 0b111_1111)
                }
            }
            extraSize += value
            if extraSize > bytes.count { return bytes }
        }
        if multibyte {
            let idx = lastIndex - extraSize
            if idx >= 0, idx < bytes.count {
                extraSize += (Int(bytes[idx]) & 0b11) + 1
            }
        }
        let end = max(0, bytes.count - extraSize)
        return Array(bytes[0..<end])
    }

    /// 从解压后的全文按偏移读取（跨文本记录）。
    func rawText(offset: Int, length: Int) -> [UInt8] {
        guard length > 0, offset >= 0, offset < totalTextLength else { return [] }
        let want = min(length, totalTextLength - offset)
        var result: [UInt8] = []
        result.reserveCapacity(want)
        var idx = textRecordOffsets.firstIndex(where: { $0 > offset }) ?? textRecordOffsets.count
        var cursor = offset
        while result.count < want, idx < palmdoc.numTextRecords {
            let recStart = idx == 0 ? 0 : textRecordOffsets[idx - 1]
            guard let rec = try? getTextRecord(idx) else { break }
            let localStart = max(0, cursor - recStart)
            if localStart < rec.count {
                let take = min(rec.count - localStart, want - result.count)
                result.append(contentsOf: rec[localStart..<(localStart + take)])
            }
            cursor = recStart + rec.count
            idx += 1
        }
        return result
    }

    func getResource(_ index: Int) -> [UInt8] {
        guard resourceStart >= 0, index >= 0 else { return [] }
        return pdb.recordData(resourceStart + index)
    }

    func getCover() -> [UInt8]? {
        if let coverOffset = exth.int("coverOffset"), coverOffset != -1 {
            let data = getResource(coverOffset)
            if !data.isEmpty { return data }
        }
        if let thumbnailOffset = exth.int("thumbnailOffset"), thumbnailOffset != -1 {
            let data = getResource(thumbnailOffset)
            if !data.isEmpty { return data }
        }
        return nil
    }

    // MARK: - INDX / TAGX / CNCX

    private struct IndxHeader {
        let length: Int
        let idxt: Int
        let numRecords: Int
        let numCncx: Int
    }

    private struct TagxHeader {
        let length: Int
        let numControlBytes: Int
    }

    private struct TagxTag {
        let tag: Int
        let numValues: Int
        let bitmask: Int
        let controlByte: Int
    }

    private struct Ptagx {
        let tag: Int
        let tagValueCount: Int
        let valueCount: Int?
        let valueBytes: Int?
    }

    private func readIndxHeader(_ bytes: [UInt8]) throws -> IndxHeader {
        guard MobiBinary.string(bytes, 0, 4, encoding: .ascii) == "INDX" else {
            throw LocalBookParseError.corrupt("INDX 记录无效")
        }
        return IndxHeader(
            length: MobiBinary.i32(bytes, 4),
            idxt: MobiBinary.i32(bytes, 20),
            numRecords: MobiBinary.i32(bytes, 24),
            numCncx: MobiBinary.i32(bytes, 52)
        )
    }

    private func readTagxHeader(_ bytes: [UInt8], at start: Int) throws -> TagxHeader {
        guard MobiBinary.string(bytes, start, 4, encoding: .ascii) == "TAGX" else {
            throw LocalBookParseError.corrupt("TAGX 记录无效")
        }
        return TagxHeader(length: MobiBinary.i32(bytes, start + 4), numControlBytes: MobiBinary.i32(bytes, start + 8))
    }

    private func readTagxTags(_ tagx: TagxHeader, bytes: [UInt8], at start: Int) -> [TagxTag] {
        let numTags = max(0, (tagx.length - 12) / 4)
        var tags: [TagxTag] = []
        tags.reserveCapacity(numTags)
        for i in 0..<numTags {
            let base = start + 12 + i * 4
            guard base + 4 <= bytes.count else { break }
            tags.append(TagxTag(
                tag: Int(bytes[base]),
                numValues: Int(bytes[base + 1]),
                bitmask: Int(bytes[base + 2]),
                controlByte: Int(bytes[base + 3])
            ))
        }
        return tags
    }

    private static func readVarint(_ bytes: [UInt8], _ pos: inout Int) -> Int {
        var value = 0
        for _ in 0..<4 {
            guard pos < bytes.count else { break }
            let byte = Int(bytes[pos])
            value = (value << 7) | (byte & 0b111_1111)
            pos += 1
            if byte & 0b1000_0000 != 0 { break }
        }
        return value
    }

    private func readIndexEntry(bytes: [UInt8], tagx: TagxHeader, tagTable: [TagxTag], idxtOffset: Int) -> MobiIndexEntry {
        guard idxtOffset >= 0, idxtOffset < bytes.count else { return MobiIndexEntry(label: "", tagMap: [:]) }
        let len = Int(bytes[idxtOffset])
        let label = MobiBinary.string(bytes, idxtOffset + 1, len)
        let startPos = idxtOffset + 1 + len
        var ptagxs: [Ptagx] = []
        var controlByteIndex = 0
        var pos = startPos + max(0, tagx.numControlBytes)
        for tag in tagTable {
            if tag.controlByte == 1 {
                controlByteIndex += 1
                continue
            }
            let offset = startPos + controlByteIndex
            guard offset >= 0, offset < bytes.count else { continue }
            var value = Int(bytes[offset]) & tag.bitmask
            if value == tag.bitmask {
                if tag.bitmask.nonzeroBitCount > 1 {
                    let v = Self.readVarint(bytes, &pos)
                    ptagxs.append(Ptagx(tag: tag.tag, tagValueCount: tag.numValues, valueCount: nil, valueBytes: v))
                } else {
                    ptagxs.append(Ptagx(tag: tag.tag, tagValueCount: tag.numValues, valueCount: 1, valueBytes: nil))
                }
            } else {
                var mask = tag.bitmask
                while mask & 1 == 0 {
                    mask >>= 1
                    value >>= 1
                }
                ptagxs.append(Ptagx(tag: tag.tag, tagValueCount: tag.numValues, valueCount: value, valueBytes: nil))
            }
        }

        var tagMap: [Int: [Int]] = [:]
        for ptagx in ptagxs {
            var values: [Int] = []
            if let valueCount = ptagx.valueCount {
                let total = valueCount * ptagx.tagValueCount
                if total > 0 {
                    for _ in 0..<total {
                        values.append(Self.readVarint(bytes, &pos))
                    }
                }
            } else if let valueBytes = ptagx.valueBytes {
                var count = 0
                while count < valueBytes {
                    var v = 0
                    var consumed = 0
                    for _ in 0..<4 {
                        guard pos < bytes.count else { break }
                        let byte = Int(bytes[pos])
                        v = (v << 7) | (byte & 0b111_1111)
                        pos += 1
                        consumed += 1
                        if byte & 0b1000_0000 != 0 { break }
                    }
                    if consumed == 0 { break }
                    count += consumed
                    values.append(v)
                }
            }
            tagMap[ptagx.tag] = values
        }
        return MobiIndexEntry(label: label, tagMap: tagMap)
    }

    private func readCncx(indxIndex: Int, indx: IndxHeader) -> [Int: String] {
        var cncx: [Int: String] = [:]
        guard indx.numCncx > 0, indx.numCncx < 100_000 else { return cncx }
        var cncxRecordOffset = 0
        for i in 0..<indx.numCncx {
            let record = getRecord(indxIndex + indx.numRecords + i + 1)
            var pos = 0
            while pos < record.count {
                let index = pos
                let value = Self.readVarint(record, &pos)
                guard value >= 0, pos + value <= record.count else { break }
                cncx[cncxRecordOffset + index] = MobiBinary.string(record, pos, value, encoding: charset)
                pos += value
            }
            cncxRecordOffset += 0x10000
        }
        return cncx
    }

    func getIndexData(_ indxIndex: Int) throws -> MobiIndexData {
        let indxRecord = getRecord(indxIndex)
        let indx = try readIndxHeader(indxRecord)
        guard indx.length >= 0, indx.length < indxRecord.count, indx.numRecords >= 0, indx.numRecords < 100_000 else {
            throw LocalBookParseError.corrupt("INDX 头字段无效")
        }
        let tagx = try readTagxHeader(indxRecord, at: indx.length)
        let tagTable = readTagxTags(tagx, bytes: indxRecord, at: indx.length)
        let cncx = readCncx(indxIndex: indxIndex, indx: indx)

        var table: [MobiIndexEntry] = []
        for i in 0..<indx.numRecords {
            let indxBuffer = getRecord(indxIndex + 1 + i)
            guard indxBuffer.count >= 4, MobiBinary.string(indxBuffer, 0, 4, encoding: .ascii) == "INDX" else { continue }
            let header = try readIndxHeader(indxBuffer)
            guard header.numRecords >= 0, header.numRecords < 100_000, header.idxt + 4 <= indxBuffer.count else { continue }
            for j in 0..<header.numRecords {
                let idxtPos = header.idxt + 4 + j * 2
                guard idxtPos + 2 <= indxBuffer.count else { break }
                let idxtOffset = MobiBinary.u16(indxBuffer, idxtPos)
                table.append(readIndexEntry(bytes: indxBuffer, tagx: tagx, tagTable: tagTable, idxtOffset: idxtOffset))
            }
        }
        return MobiIndexData(table: table, cncx: cncx)
    }

    func getNCX() -> [MobiNCX]? {
        let indxIndex = mobi.indx
        guard indxIndex != -1, indxIndex >= 0, let indexData = try? getIndexData(indxIndex) else { return nil }
        let items: [MobiNCX] = indexData.table.enumerated().map { index, entry in
            let tagMap = entry.tagMap
            let labelIndex = tagMap[3]?.first ?? -1
            return MobiNCX(
                index: index,
                offset: tagMap[1]?.first,
                size: tagMap[2]?.first,
                label: indexData.cncx[labelIndex] ?? "",
                headingLevel: tagMap[4]?.first,
                pos: tagMap[6],
                parent: tagMap[21]?.first,
                firstChild: tagMap[22]?.first,
                lastChild: tagMap[23]?.first
            )
        }
        var parentItemMap: [Int: [MobiNCX]] = [:]
        for item in items {
            guard let parent = item.parent else { continue }
            parentItemMap[parent, default: []].append(item)
        }
        func withChildren(_ item: MobiNCX) -> MobiNCX {
            guard item.firstChild != nil else { return item }
            var copy = item
            copy.children = parentItemMap[item.index]?.map(withChildren)
            return copy
        }
        return items.filter { $0.headingLevel == 0 }.map(withChildren)
    }
}

// MARK: - KF6（MOBI）

/// Kindle Format 6（MOBI）：按 `<mbp:pagebreak>` 切分 section，NCX 用 filepos 定位。
final class KF6Book: MobiBook {
    struct Section {
        let index: Int
        let start: Int
        let end: Int
        let length: Int
        let href: String
        var nextIndex: Int?
    }

    private(set) var sections: [Section] = []

    override init(pdb: MobiPDB, headers: MobiHeaderParser.Parsed, boundaryOffset: Int, resourceStart: Int) throws {
        try super.init(pdb: pdb, headers: headers, boundaryOffset: boundaryOffset, resourceStart: resourceStart)
        processSections()
        processNCX()
        processSectionsMap()
    }

    private func processSections() {
        let total = totalTextLength
        let bytes = rawText(offset: 0, length: total)
        let latin = String(bytes: bytes, encoding: .isoLatin1) ?? ""
        let regex = try? NSRegularExpression(pattern: "(?i)<\\s*(?:mbp:)?pagebreak[^>]*>")
        let ns = latin as NSString
        var sections: [Section] = []
        var nextStart = 0
        if let regex {
            for match in regex.matches(in: latin, options: [], range: NSRange(location: 0, length: ns.length)) {
                let start = nextStart
                let end = match.range.location
                nextStart = match.range.location + match.range.length
                sections.append(Section(
                    index: sections.count, start: start, end: end, length: max(0, end - start),
                    href: Self.fileposHref(start), nextIndex: nil
                ))
            }
        }
        if nextStart > 0 {
            let start = nextStart
            let end = total
            sections.append(Section(
                index: sections.count, start: start, end: end, length: max(0, end - start),
                href: Self.fileposHref(start), nextIndex: nil
            ))
        }
        if sections.isEmpty, total > 0 {
            sections.append(Section(index: 0, start: 0, end: total, length: total, href: Self.fileposHref(0), nextIndex: nil))
        }
        for i in 0..<sections.count {
            sections[i].nextIndex = i + 1 < sections.count ? i + 1 : nil
        }
        self.sections = sections
    }

    static func fileposHref(_ offset: Int) -> String {
        "filepos:" + String(format: "%010d", offset)
    }

    private func processNCX() {
        guard let ncx = getNCX() else { return }
        func convert(_ item: MobiNCX) -> MobiTOC? {
            guard let offset = item.offset else { return nil }
            return MobiTOC(label: item.label, href: Self.fileposHref(offset), subitems: item.children?.compactMap(convert) ?? [])
        }
        toc = ncx.compactMap(convert)
    }

    private func processSectionsMap() {
        var map: [Int: [String]] = [:]
        func walk(_ item: MobiTOC) {
            if let index = sectionIndex(forHref: item.href), index >= 0 {
                map[index, default: []].append(item.href)
            }
            for child in item.subitems { walk(child) }
        }
        for item in toc { walk(item) }
        sectionIdMap = map
    }

    func sectionIndex(forHref href: String) -> Int? {
        guard let filepos = Int(href.components(separatedBy: "filepos:").last ?? "") else { return nil }
        return sections.firstIndex { $0.end > filepos }
    }

    func section(forHref href: String) -> Section? {
        guard let index = sectionIndex(forHref: href), sections.indices.contains(index) else { return nil }
        return sections[index]
    }

    func sectionText(_ section: Section) -> String {
        let bytes = rawText(offset: section.start, length: section.length)
        return String(bytes: bytes, encoding: charset) ?? String(decoding: bytes, as: UTF8.self)
    }
}

// MARK: - KF8（AZW3）

/// Kindle Format 8（AZW3）：FDST/skel/frag 拼装 section，NCX 用 kindle:pos URI 定位。
final class KF8Book: MobiBook {
    struct Skeleton {
        let index: Int
        let name: String
        let numFrag: Int
        let offset: Int
        let length: Int
    }

    struct Fragment {
        let insertOffset: Int
        let selector: String
        let index: Int
        let offset: Int
        let length: Int
    }

    struct Section {
        let index: Int
        let skeleton: Skeleton
        let frags: [Fragment]
        let fragEnd: Int
        let length: Int
        let totalLength: Int
        let href: String
        var nextIndex: Int?
        var linear: Bool { !frags.isEmpty }
    }

    private let kf8: KF8Header
    private var skelTable: [Skeleton] = []
    private var fragTable: [Fragment] = []
    private(set) var sections: [Section] = []

    override init(pdb: MobiPDB, headers: MobiHeaderParser.Parsed, boundaryOffset: Int, resourceStart: Int) throws {
        guard let kf8 = headers.kf8 else {
            throw LocalBookParseError.corrupt("缺少 KF8 文件头")
        }
        self.kf8 = kf8
        try super.init(pdb: pdb, headers: headers, boundaryOffset: boundaryOffset, resourceStart: resourceStart)
        try readSkelTable()
        try readFragTable()
        processSections()
        processNCX()
        processSectionsMap()
    }

    private func readSkelTable() throws {
        let data = try getIndexData(kf8.skel)
        skelTable = data.table.enumerated().compactMap { index, entry in
            let tagMap = entry.tagMap
            guard let numFrag = tagMap[1]?.first,
                  let off = tagMap[6]?.first,
                  let len = tagMap[6]?.dropFirst().first else { return nil }
            return Skeleton(index: index, name: entry.label, numFrag: numFrag, offset: off, length: len)
        }
    }

    private func readFragTable() throws {
        let data = try getIndexData(kf8.frag)
        fragTable = data.table.compactMap { entry in
            let tagMap = entry.tagMap
            guard let insertOffset = Int(entry.label),
                  let selectorIndex = tagMap[2]?.first,
                  let index = tagMap[4]?.first,
                  let off = tagMap[6]?.first,
                  let len = tagMap[6]?.dropFirst().first else { return nil }
            return Fragment(
                insertOffset: insertOffset,
                selector: data.cncx[selectorIndex] ?? "",
                index: index,
                offset: off,
                length: len
            )
        }
    }

    private func processSections() {
        var result: [Section] = []
        var fragCursor = 0
        var total = 0
        for (index, skel) in skelTable.enumerated() {
            let fragStart = fragCursor
            let fragEnd = fragStart + max(0, skel.numFrag)
            guard fragEnd <= fragTable.count else { break }
            let frags = Array(fragTable[fragStart..<fragEnd])
            let length = skel.length + frags.reduce(0) { $0 + $1.length }
            total += length
            let href = frags.first.map { Self.makePosURI(fid: $0.index, off: 0) } ?? ""
            result.append(Section(
                index: index, skeleton: skel, frags: frags, fragEnd: fragEnd,
                length: length, totalLength: total, href: href, nextIndex: nil
            ))
            fragCursor = fragEnd
        }
        for i in 0..<result.count {
            result[i].nextIndex = i + 1 < result.count ? i + 1 : nil
        }
        sections = result
    }

    private func processNCX() {
        guard let ncx = getNCX() else { return }
        func convert(_ item: MobiNCX) -> MobiTOC? {
            guard let pos = item.pos, pos.count >= 2 else { return nil }
            return MobiTOC(
                label: item.label,
                href: Self.makePosURI(fid: pos[0], off: pos[1]),
                subitems: item.children?.compactMap(convert) ?? []
            )
        }
        toc = ncx.compactMap(convert)
    }

    private func processSectionsMap() {
        var map: [Int: [String]] = [:]
        func walk(_ item: MobiTOC) {
            if let index = sectionIndex(forHref: item.href), index >= 0 {
                map[index, default: []].append(item.href)
            }
            for child in item.subitems { walk(child) }
        }
        for item in toc { walk(item) }
        sectionIdMap = map
    }

    // MARK: - Position URIs

    static func makePosURI(fid: Int, off: Int) -> String {
        let f = String(fid, radix: 32, uppercase: true)
        let o = String(off, radix: 32, uppercase: true)
        let fp = String(repeating: "0", count: max(0, 4 - f.count)) + f
        let op = String(repeating: "0", count: max(0, 10 - o.count)) + o
        return "kindle:pos:fid:\(fp):off:\(op)"
    }

    static func parsePosURI(_ href: String) -> (fid: Int, offset: Int)? {
        guard let regex = try? NSRegularExpression(pattern: "kindle:pos:fid:(\\w+):off:(\\w+)") else { return nil }
        let ns = href as NSString
        guard let match = regex.firstMatch(in: href, options: [], range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 3 else { return nil }
        let fidStr = ns.substring(with: match.range(at: 1))
        let offStr = ns.substring(with: match.range(at: 2))
        guard let fid = Int(fidStr, radix: 32), let off = Int(offStr, radix: 32) else { return nil }
        return (fid, off)
    }

    static func parseResourceURI(_ href: String) -> (type: String, id: Int, mime: String)? {
        guard let regex = try? NSRegularExpression(pattern: "kindle:(flow|embed):(\\w+)(?:\\?mime=(\\w+/[-+.\\w]+))?") else { return nil }
        let ns = href as NSString
        guard let match = regex.firstMatch(in: href, options: [], range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 3 else { return nil }
        let type = ns.substring(with: match.range(at: 1))
        let idStr = ns.substring(with: match.range(at: 2))
        guard let id = Int(idStr, radix: 32) else { return nil }
        let mime = match.range(at: 3).location != NSNotFound ? ns.substring(with: match.range(at: 3)) : ""
        return (type, id, mime)
    }

    func indexByFID(_ fid: Int) -> Int? {
        sections.firstIndex { section in section.frags.contains { $0.index == fid } }
    }

    func sectionIndex(forHref href: String) -> Int? {
        guard let pos = Self.parsePosURI(href) else { return nil }
        return indexByFID(pos.fid)
    }

    func section(forHref href: String) -> Section? {
        guard let index = sectionIndex(forHref: href), sections.indices.contains(index) else { return nil }
        return sections[index]
    }

    // MARK: - Text

    private func getRaw(offset: Int, length: Int) -> [UInt8] {
        rawText(offset: offset, length: length)
    }

    func sectionText(_ section: Section) -> String {
        let skel = section.skeleton
        let frags = section.frags
        let raw = getRaw(offset: skel.offset, length: section.length)
        guard raw.count >= skel.length else {
            return String(bytes: raw, encoding: charset) ?? ""
        }
        var skeleton = [UInt8](repeating: 0, count: raw.count)
        for i in 0..<skel.length { skeleton[i] = raw[i] }
        var leftBytes = raw.count - skel.length
        for frag in frags {
            let insertOffset = frag.insertOffset - skel.offset
            let offset = skel.length + frag.offset
            let validEnd = skeleton.count - leftBytes
            if insertOffset >= 0, insertOffset <= validEnd, insertOffset + frag.length <= skeleton.count {
                let tailCount = validEnd - insertOffset
                if tailCount > 0 {
                    let tail = Array(skeleton[insertOffset..<validEnd])
                    let dest = insertOffset + frag.length
                    if dest + tailCount <= skeleton.count {
                        skeleton.replaceSubrange(dest..<(dest + tailCount), with: tail)
                    }
                }
                let rawStart = offset
                let rawEnd = offset + frag.length
                if rawStart >= 0, rawEnd <= raw.count {
                    skeleton.replaceSubrange(insertOffset..<(insertOffset + frag.length), with: raw[rawStart..<rawEnd])
                }
                leftBytes -= frag.length
            }
        }
        let valid = max(0, skeleton.count - max(0, leftBytes))
        return String(bytes: skeleton[0..<min(valid, skeleton.count)], encoding: charset) ?? ""
    }

    /// 从 `href` 起读取到 `nextHref`（同 section 内部分截取）；`nextHref` 为空时返回整个 section。
    func textByHref(href: String, nextHref: String?) -> String {
        guard let pos = Self.parsePosURI(href) else { return "" }
        guard let index = indexByFID(pos.fid), sections.indices.contains(index) else { return "" }
        let section = sections[index]
        guard let nextHref, let nextPos = Self.parsePosURI(nextHref) else {
            return sectionText(section)
        }
        let nextIndex = indexByFID(nextPos.fid)
        let startFid = pos.fid
        let endFid = nextIndex == index ? nextPos.fid : Int.max
        let skel = section.skeleton
        let droppedFrags = section.frags.filter { $0.index < startFid }
        var droppedFragsLength = droppedFrags.reduce(0) { $0 + $1.length }
        let frags = section.frags.filter { $0.index >= startFid && $0.index <= endFid }
        guard !frags.isEmpty else { return sectionText(section) }
        let length = skel.length + frags.reduce(0) { $0 + $1.length }
        let raw = getRaw(offset: skel.offset, length: section.length)
        let lastFragDroppedLength = nextIndex == index ? max(0, frags[frags.count - 1].length - nextPos.offset) : 0
        let totalOut = length - pos.offset - lastFragDroppedLength
        guard totalOut > 0, raw.count >= skel.length else { return sectionText(section) }
        var skeleton = [UInt8](repeating: 0, count: totalOut)
        let skelCopy = min(skel.length, totalOut, raw.count)
        for i in 0..<skelCopy { skeleton[i] = raw[i] }
        var leftBytes = totalOut - skel.length
        for (i, frag) in frags.enumerated() {
            let isFirst = i == 0
            let isLast = i == frags.count - 1
            let insertOffset = frag.insertOffset - skel.offset - droppedFragsLength
            let offset = skel.length + frag.offset
            let firstDrop = isFirst ? pos.offset : 0
            let lastDrop = isLast ? lastFragDroppedLength : 0
            let shift = frag.length - firstDrop - lastDrop
            let validEnd = skeleton.count - leftBytes
            let dest = insertOffset + shift
            let tailCount = validEnd - insertOffset
            if insertOffset >= 0, tailCount > 0, dest >= 0, dest + tailCount <= skeleton.count {
                let tail = Array(skeleton[insertOffset..<validEnd])
                skeleton.replaceSubrange(dest..<(dest + tailCount), with: tail)
            }
            let rawStart = offset + firstDrop
            let rawEnd = offset + frag.length - lastDrop
            if rawStart >= 0, rawEnd >= rawStart, rawEnd <= raw.count, insertOffset >= 0, insertOffset + (rawEnd - rawStart) <= skeleton.count {
                skeleton.replaceSubrange(insertOffset..<(insertOffset + rawEnd - rawStart), with: raw[rawStart..<rawEnd])
            }
            let lastDropForCount = isLast && nextIndex == index ? nextPos.offset : 0
            leftBytes -= frag.length - firstDrop - lastDropForCount
            if isFirst { droppedFragsLength += pos.offset }
        }
        let result = String(bytes: skeleton, encoding: charset) ?? ""
        return result.isEmpty ? sectionText(section) : result
    }
}
