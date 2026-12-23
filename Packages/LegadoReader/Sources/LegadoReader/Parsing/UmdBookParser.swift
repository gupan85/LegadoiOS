import Foundation
import Compression

/// UMD 解析（移植 Android `umdlib` 核心）：UMD 容器分段（DCTS）、章节偏移/标题、zlib 正文解压。
/// 同时实现 `LocalBookParsing` 协议（持有可关闭的来源句柄）。
public final class UmdBookParser: LocalBookParsing {
    public static let kind = "umd"
    public static let fileExtensions = ["umd"]

    private let source: LocalBookSource
    private let options: LocalBookParseOptions
    private var closed = false

    public var isClosed: Bool { closed }

    public required init(source: LocalBookSource, options: LocalBookParseOptions = LocalBookParseOptions()) throws {
        self.source = source
        self.options = options
    }

    public func parse() throws -> ParsedBook {
        guard !closed, !source.isClosed else { throw LocalBookParseError.closed }
        let data = try source.readAll()
        return try Self.parse(data: data, fileName: source.fileName, maxResourceBytes: options.maxResourceBytes)
    }

    public func close() {
        guard !closed else { return }
        closed = true
        source.close()
    }

    deinit {
        close()
    }

    /// 解析 UMD 数据为统一结果。
    public static func parse(data: Data, fileName: String = "", maxResourceBytes: Int = 12 * 1024 * 1024) throws -> ParsedBook {
        guard !data.isEmpty else { throw LocalBookParseError.emptyFile }
        let bytes = [UInt8](data)
        guard bytes.count >= 5 else { throw LocalBookParseError.corrupt("UMD 文件过短") }
        let magic: UInt32 = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
        guard magic == 0xDE9A9B89 else {
            throw LocalBookParseError.corrupt("不是有效的 UMD 文件（文件头不匹配）")
        }
        var reader = ByteCursor(bytes: bytes, position: 4)
        var state = ParseState()
        var ch = reader.readUInt8()
        var guardCounter = 0
        while ch == 0x23, !reader.isAtEnd, guardCounter < 200_000 {
            guardCounter += 1
            guard let segType = reader.readUInt16LE() else { break }
            _ = reader.readUInt8()
            let rawLen = reader.readUInt8()
            let length = Int(rawLen) - 5
            guard length >= 0 else { throw LocalBookParseError.corrupt("UMD 分段长度无效") }
            try readSection(segType: segType, length: length, reader: &reader, state: &state)
            var next = reader.readUInt8()
            while next == 0x24, !reader.isAtEnd {
                guard let additionalCheck = reader.readUInt32LE(), let rawLength = reader.readUInt32LE() else { break }
                let payloadLength = Int(rawLength) - 9
                guard payloadLength >= 0, payloadLength <= reader.remaining else { break }
                try readAdditionalSection(
                    segType: segType, additionalCheck: additionalCheck, length: payloadLength,
                    reader: &reader, state: &state, maxResourceBytes: maxResourceBytes
                )
                next = reader.readUInt8()
            }
            ch = next
        }
        guard !state.contents.isEmpty || !state.titles.isEmpty else {
            throw LocalBookParseError.noContent("UMD 没有可读章节")
        }
        return try buildBook(state: state, fileName: fileName, maxResourceBytes: maxResourceBytes)
    }

    // MARK: - State

    private struct ParseState {
        var umdType: UInt8 = 0
        var title = ""
        var author = ""
        var year = ""
        var month = ""
        var day = ""
        var bookType = ""
        var bookMan = ""
        var shopKeeper = ""
        var totalContentLen = 0
        var additionalCheckNumber: UInt32 = 0
        var chapterCount = 0
        var contentLengths: [Int] = []
        var titles: [String] = []
        var contents = Data()
        var cover: Data?
        var ended = false
    }

    // MARK: - Sections

    private static func readSection(segType: UInt16, length: Int, reader: inout ByteCursor, state: inout ParseState) throws {
        switch segType {
        case 1:
            state.umdType = reader.readUInt8()
            reader.skip(2)
        case 2:
            state.title = decodeUTF16LE(reader.readBytes(length))
        case 3:
            state.author = decodeUTF16LE(reader.readBytes(length))
        case 4:
            state.year = decodeUTF16LE(reader.readBytes(length))
        case 5:
            state.month = decodeUTF16LE(reader.readBytes(length))
        case 6:
            state.day = decodeUTF16LE(reader.readBytes(length))
        case 7:
            state.bookType = decodeUTF16LE(reader.readBytes(length))
        case 8:
            state.bookMan = decodeUTF16LE(reader.readBytes(length))
        case 9:
            state.shopKeeper = decodeUTF16LE(reader.readBytes(length))
        case 10:
            reader.skip(length)
        case 11:
            state.totalContentLen = Int(reader.readUInt32LE() ?? 0)
        case 12:
            state.ended = true
            _ = reader.readUInt32LE()
        case 13:
            break
        case 14:
            _ = reader.readUInt8()
        case 15:
            reader.skip(length)
        case 129, 131, 132:
            state.additionalCheckNumber = reader.readUInt32LE() ?? 0
        case 130:
            _ = reader.readUInt8()
            state.additionalCheckNumber = reader.readUInt32LE() ?? 0
        case 135:
            _ = reader.readUInt8()
            _ = reader.readUInt8()
            reader.skip(4)
        case 240:
            break
        case 241:
            reader.skip(16)
        default:
            if length > 0 { reader.skip(length) }
        }
    }

    private static func readAdditionalSection(
        segType: UInt16, additionalCheck: UInt32, length: Int,
        reader: inout ByteCursor, state: inout ParseState, maxResourceBytes: Int
    ) throws {
        switch segType {
        case 14, 15:
            reader.skip(length)
        case 129:
            reader.skip(length)
        case 130:
            let cover = reader.readBytes(length)
            if cover.count < maxResourceBytes, !cover.isEmpty {
                state.cover = cover
            }
        case 131:
            let count = length / 4
            state.chapterCount = count
            state.contentLengths.reserveCapacity(count)
            for _ in 0..<count {
                state.contentLengths.append(Int(reader.readUInt32LE() ?? 0))
            }
        case 132:
            if state.additionalCheckNumber != additionalCheck {
                let compressed = reader.readBytes(length)
                guard let inflated = inflateZlib(compressed) else {
                    throw LocalBookParseError.corrupt("UMD 正文解压失败")
                }
                state.contents.append(inflated)
            } else {
                for _ in 0..<state.chapterCount {
                    let titleLength = Int(reader.readUInt8())
                    let titleBytes = reader.readBytes(titleLength)
                    state.titles.append(decodeUTF16LE(titleBytes))
                }
            }
        default:
            reader.skip(length)
        }
    }

    // MARK: - Build

    private static func buildBook(state: ParseState, fileName: String, maxResourceBytes: Int) throws -> ParsedBook {
        let contentsBytes = [UInt8](state.contents)
        let total = state.totalContentLen > 0 ? min(state.totalContentLen, contentsBytes.count) : contentsBytes.count
        let count = max(state.titles.count, state.contentLengths.count)
        guard count > 0 else { throw LocalBookParseError.noContent("UMD 没有章节") }

        var chapters: [ParsedChapter] = []
        chapters.reserveCapacity(count)
        for index in 0..<count {
            let title = index < state.titles.count && !state.titles[index].isEmpty
                ? state.titles[index]
                : "第 \(index + 1) 章"
            let text: String
            if index < state.contentLengths.count {
                let start = max(0, min(state.contentLengths[index], total))
                let end: Int
                if index + 1 < state.contentLengths.count {
                    end = max(start, min(state.contentLengths[index + 1], total))
                } else {
                    end = max(start, total)
                }
                text = decodeContent(Array(contentsBytes[start..<end]))
            } else {
                text = ""
            }
            chapters.append(ParsedChapter(title: title, content: text, isHTML: false))
        }
        let hasText = chapters.contains { !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard hasText else { throw LocalBookParseError.noContent("UMD 正文为空") }

        let title = state.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackTitle = (fileName as NSString).deletingPathExtension
        let finalTitle = title.isEmpty ? (fallbackTitle.isEmpty ? "未命名书籍" : fallbackTitle) : title
        let toc = chapters.enumerated().map { index, chapter in
            ParsedTOCNode(title: chapter.title, chapterIndex: index)
        }
        let cover = state.cover.flatMap { $0.count < maxResourceBytes ? $0 : nil }
        return ParsedBook(
            title: finalTitle,
            author: state.author.trimmingCharacters(in: .whitespacesAndNewlines),
            chapters: chapters,
            coverData: cover,
            resources: [:],
            kind: kind,
            toc: toc
        )
    }

    // MARK: - Decoding

    static func decodeUTF16LE(_ data: Data) -> String {
        var bytes = data
        if bytes.count % 2 == 1 { bytes = bytes.dropLast() }
        guard !bytes.isEmpty else { return "" }
        return String(data: bytes, encoding: .utf16LittleEndian) ?? ""
    }

    static func decodeContent(_ bytes: [UInt8]) -> String {
        var data = Data(bytes)
        if data.count % 2 == 1 { data = data.dropLast() }
        guard !data.isEmpty else { return "" }
        let text = String(data: data, encoding: .utf16LittleEndian) ?? String(decoding: [UInt8](data), as: UTF8.self)
        return text.replacingOccurrences(of: "\u{2029}", with: "\n")
    }

    /// 解压 zlib 流（2 字节 zlib 头 + raw deflate + 4 字节 adler32）。
    public static func inflateZlib(_ data: Data) -> Data? {
        guard data.count > 2 else { return nil }
        let payload = [UInt8](data.dropFirst(2))
        var capacity = max(1024, payload.count * 4)
        for _ in 0..<14 {
            var out = [UInt8](repeating: 0, count: capacity)
            let written = payload.withUnsafeBufferPointer { src -> Int in
                out.withUnsafeMutableBufferPointer { dst -> Int in
                    guard let srcBase = src.baseAddress, let dstBase = dst.baseAddress else { return 0 }
                    return compression_decode_buffer(dstBase, capacity, srcBase, payload.count, nil, COMPRESSION_ZLIB)
                }
            }
            if written > 0, written < capacity {
                return Data(out[0..<written])
            }
            if written == 0 && capacity > 16 * 1024 * 1024 {
                return nil
            }
            capacity *= 2
        }
        return nil
    }
}

/// 小端字节游标（越界读取返回 nil/0，不崩溃）。
struct ByteCursor {
    let bytes: [UInt8]
    var position: Int

    var remaining: Int { max(0, bytes.count - position) }
    var isAtEnd: Bool { position >= bytes.count }

    init(bytes: [UInt8], position: Int = 0) {
        self.bytes = bytes
        self.position = min(max(0, position), bytes.count)
    }

    mutating func readUInt8() -> UInt8 {
        guard position < bytes.count else { return 0 }
        defer { position += 1 }
        return bytes[position]
    }

    mutating func readUInt16LE() -> UInt16? {
        guard position + 2 <= bytes.count else { return nil }
        let value = UInt16(bytes[position]) | UInt16(bytes[position + 1]) << 8
        position += 2
        return value
    }

    mutating func readUInt32LE() -> UInt32? {
        guard position + 4 <= bytes.count else { return nil }
        let value = UInt32(bytes[position])
            | UInt32(bytes[position + 1]) << 8
            | UInt32(bytes[position + 2]) << 16
            | UInt32(bytes[position + 3]) << 24
        position += 4
        return value
    }

    mutating func readBytes(_ count: Int) -> Data {
        guard count > 0 else { return Data() }
        let start = min(position, bytes.count)
        let end = min(position + count, bytes.count)
        position = end
        return Data(bytes[start..<end])
    }

    mutating func skip(_ count: Int) {
        guard count > 0 else { return }
        position = min(position + count, bytes.count)
    }
}
