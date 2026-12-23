import Foundation
import LegadoCore

/// 解析选项：TXT 目录规则、无标题切块长度、资源体积上限。
public struct LocalBookParseOptions: Sendable {
    /// TXT 分章规则（为空时使用内置默认规则）。
    public var txtRules: [TxtTocRule]
    /// TXT 无标题命中时的切块长度（UTF-16 字符数）。
    public var fallbackChunkLength: Int
    /// 单个资源（图片等）的最大保留字节数，超限丢弃。
    public var maxResourceBytes: Int

    public init(txtRules: [TxtTocRule] = [], fallbackChunkLength: Int = 4000, maxResourceBytes: Int = 12 * 1024 * 1024) {
        self.txtRules = txtRules
        self.fallbackChunkLength = fallbackChunkLength
        self.maxResourceBytes = maxResourceBytes
    }
}

/// 本地书解析来源：内存数据或文件句柄。文件句柄可显式关闭，重复关闭安全；
/// 通过 `openHandleCount` 观察句柄生命周期（对齐 Android `CloseableCache` 的生命周期测试语义）。
public final class LocalBookSource: @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    private var handle: FileHandle?
    private var closed = false
    private var counted = false

    public let fileName: String
    public let fileURL: URL?
    public let size: Int

    private static let counterLock = NSLock()
    nonisolated(unsafe) private static var _openHandleCount = 0

    /// 当前仍处于打开状态的解析来源数量（测试用于断言无泄漏）。
    public static var openHandleCount: Int {
        counterLock.lock()
        defer { counterLock.unlock() }
        return _openHandleCount
    }

    public init(data: Data, fileName: String = "") {
        self.data = data
        self.fileName = fileName
        self.fileURL = nil
        self.size = data.count
        self.counted = true
        Self.counterLock.lock()
        Self._openHandleCount += 1
        Self.counterLock.unlock()
    }

    public init(fileURL: URL) throws {
        let values = try fileURL.resourceValues(forKeys: [.fileSizeKey])
        self.fileName = fileURL.lastPathComponent
        self.fileURL = fileURL
        self.size = values.fileSize ?? 0
        self.handle = try FileHandle(forReadingFrom: fileURL)
        self.counted = true
        Self.counterLock.lock()
        Self._openHandleCount += 1
        Self.counterLock.unlock()
    }

    public var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    public func readAll() throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        if closed { throw LocalBookParseError.closed }
        if let data { return data }
        guard let handle else { throw LocalBookParseError.closed }
        try handle.seek(toOffset: 0)
        let bytes = try handle.readToEnd() ?? Data()
        return bytes
    }

    /// 按偏移读取（仅文件来源需要；数据来源直接切片）。
    public func read(offset: Int, length: Int) throws -> Data {
        guard offset >= 0, length >= 0 else { throw LocalBookParseError.corrupt("读取范围无效") }
        lock.lock()
        defer { lock.unlock() }
        if closed { throw LocalBookParseError.closed }
        if let data {
            let start = min(offset, data.count)
            let end = min(offset + length, data.count)
            return data.subdata(in: start..<end)
        }
        guard let handle else { throw LocalBookParseError.closed }
        try handle.seek(toOffset: UInt64(offset))
        return try handle.read(upToCount: length) ?? Data()
    }

    public func close() {
        lock.lock()
        if closed {
            lock.unlock()
            return
        }
        closed = true
        let h = handle
        handle = nil
        data = nil
        let shouldDecrement = counted
        counted = false
        lock.unlock()
        try? h?.close()
        if shouldDecrement {
            Self.counterLock.lock()
            Self._openHandleCount = max(0, Self._openHandleCount - 1)
            Self.counterLock.unlock()
        }
    }

    deinit {
        close()
    }
}

/// 统一本地书解析器协议（对齐 Android `BaseLocalBookParse`）：
/// 打开时持有来源句柄，`parse()` 输出章节列表 + 正文/资源，`close()` 释放句柄；关闭后再次解析抛 `closed`。
public protocol LocalBookParsing: AnyObject {
    static var kind: String { get }
    static var fileExtensions: [String] { get }
    init(source: LocalBookSource, options: LocalBookParseOptions) throws
    var isClosed: Bool { get }
    func parse() throws -> ParsedBook
    func close()
}

public extension LocalBookParsing {
    static var fileExtensions: [String] { [] }
}

/// 对齐 Android `CloseableCache<T : AutoCloseable>`：同一时刻只保留一个解析器实例，
/// 切换书籍或清理时关闭旧实例；`getOrCreate` 命中同 key 复用，否则先关闭旧实例再创建。
public final class CloseableParserCache<Parser: LocalBookParsing>: @unchecked Sendable {
    private let lock = NSLock()
    private var entry: (key: String, parser: Parser)?

    public init() {}

    /// 当前缓存中的 key；nil 表示无打开实例。
    public var currentKey: String? {
        lock.lock()
        defer { lock.unlock() }
        return entry?.key
    }

    public var hasOpenParser: Bool { currentKey != nil }

    /// 命中同 key 且未关闭则复用，否则关闭旧实例并创建新实例。
    public func getOrCreate(key: String, create: () throws -> Parser) rethrows -> Parser {
        lock.lock()
        defer { lock.unlock() }
        if let current = entry, current.key == key, !current.parser.isClosed {
            return current.parser
        }
        entry?.parser.close()
        entry = nil
        let parser = try create()
        entry = (key, parser)
        return parser
    }

    /// 按匹配条件复用（对齐 Android `matches: (T) -> Boolean`）。
    public func getOrCreate(matches: (Parser) -> Bool, create: () throws -> Parser) rethrows -> Parser {
        lock.lock()
        defer { lock.unlock() }
        if let current = entry, !current.parser.isClosed, matches(current.parser) {
            return current.parser
        }
        entry?.parser.close()
        entry = nil
        let parser = try create()
        entry = ("", parser)
        return parser
    }

    public func clear() {
        lock.lock()
        let current = entry?.parser
        entry = nil
        lock.unlock()
        current?.close()
    }

    public func clearIf(_ matches: (Parser) -> Bool) {
        lock.lock()
        if let current = entry, matches(current.parser) {
            entry = nil
            lock.unlock()
            current.parser.close()
        } else {
            lock.unlock()
        }
    }
}

/// 支持的本地书格式。
public enum LocalBookFormat: String, CaseIterable, Sendable {
    case txt
    case epub
    case pdf
    case mobi
    case azw3
    case umd

    public var kind: String { rawValue }

    /// 该格式识别的文件扩展名（小写，不含点）。
    public var fileExtensions: [String] {
        switch self {
        case .txt: ["txt", "text"]
        case .epub: ["epub"]
        case .pdf: ["pdf"]
        case .mobi: ["mobi", "prc"]
        case .azw3: ["azw3", "azw"]
        case .umd: ["umd"]
        }
    }

    public var displayName: String {
        switch self {
        case .txt: "TXT"
        case .epub: "EPUB"
        case .pdf: "PDF"
        case .mobi: "MOBI"
        case .azw3: "AZW3"
        case .umd: "UMD"
        }
    }

    public static var supportedExtensionsDescription: String {
        "TXT / EPUB / PDF / MOBI / AZW3 / UMD"
    }

    public static func fromExtension(_ ext: String) -> LocalBookFormat? {
        switch ext.lowercased() {
        case "txt", "text": .txt
        case "epub": .epub
        case "pdf": .pdf
        case "mobi", "prc": .mobi
        case "azw3", "azw": .azw3
        case "umd": .umd
        default: nil
        }
    }

    /// 扩展名优先，其次魔数嗅探。
    public static func detect(fileName: String, data: Data) -> LocalBookFormat? {
        let ext = (fileName as NSString).pathExtension
        if !ext.isEmpty, let format = fromExtension(ext) { return format }
        return sniff(data: data)
    }

    /// 魔数嗅探：PDF `%PDF`、PalmDB `BOOKMOBI`、UMD `0x89 0x9B 0x9A 0xDE`、ZIP（EPUB），其余按文本处理。
    public static func sniff(data: Data) -> LocalBookFormat? {
        let bytes = [UInt8](data.prefix(68))
        guard !bytes.isEmpty else { return nil }
        if bytes.count >= 4, bytes[0] == 0x25, bytes[1] == 0x50, bytes[2] == 0x44, bytes[3] == 0x46 {
            return .pdf
        }
        if bytes.count >= 68 {
            let type = String(bytes: bytes[60..<64], encoding: .ascii) ?? ""
            let creator = String(bytes: bytes[64..<68], encoding: .ascii) ?? ""
            if type == "BOOK", creator == "MOBI" { return .mobi }
        }
        if bytes.count >= 4, bytes[0] == 0x89, bytes[1] == 0x9B, bytes[2] == 0x9A, bytes[3] == 0xDE {
            return .umd
        }
        if bytes.count >= 4, bytes[0] == 0x50, bytes[1] == 0x4B, bytes[2] == 0x03, bytes[3] == 0x04 {
            return .epub
        }
        // 非文本二进制（含 NUL 且不是 UTF-16 BOM）视为无法识别
        let sample = [UInt8](data.prefix(512))
        let looksUTF16 = bytes.count >= 2 && ((bytes[0] == 0xFF && bytes[1] == 0xFE) || (bytes[0] == 0xFE && bytes[1] == 0xFF))
        if !looksUTF16, sample.contains(0) {
            return nil
        }
        return .txt
    }
}

/// 解析器工厂：按格式创建解析器、解析文件/数据；关闭后重新打开由调用方重新创建。
public enum LocalBookParserRegistry {
    public static func makeParser(
        format: LocalBookFormat,
        source: LocalBookSource,
        options: LocalBookParseOptions = LocalBookParseOptions()
    ) throws -> any LocalBookParsing {
        switch format {
        case .txt: try TxtBookParser(source: source, options: options)
        case .epub: try EpubBookParser(source: source, options: options)
        case .pdf: try PdfBookParser(source: source, options: options)
        case .mobi, .azw3: try MobiBookParser(source: source, options: options)
        case .umd: try UmdBookParser(source: source, options: options)
        }
    }

    /// 解析内存数据：按扩展名/魔数选择解析器，解析完成后立即关闭句柄。
    public static func parse(data: Data, fileName: String, options: LocalBookParseOptions = LocalBookParseOptions()) throws -> ParsedBook {
        guard !data.isEmpty else { throw LocalBookParseError.emptyFile }
        guard let format = LocalBookFormat.detect(fileName: fileName, data: data) else {
            throw LocalBookParseError.unsupported("无法识别的文件格式（支持 \(LocalBookFormat.supportedExtensionsDescription)）")
        }
        let source = LocalBookSource(data: data, fileName: fileName)
        let parser = try makeParser(format: format, source: source, options: options)
        defer { parser.close() }
        return try parser.parse()
    }

    /// 解析本地文件（持有文件句柄，解析后关闭）。
    public static func parse(fileURL: URL, options: LocalBookParseOptions = LocalBookParseOptions()) throws -> ParsedBook {
        let source = try LocalBookSource(fileURL: fileURL)
        guard source.size > 0 else {
            source.close()
            throw LocalBookParseError.emptyFile
        }
        let header = (try? source.read(offset: 0, length: 68)) ?? Data()
        guard let format = LocalBookFormat.detect(fileName: fileURL.lastPathComponent, data: header) else {
            source.close()
            throw LocalBookParseError.unsupported("无法识别的文件格式（支持 \(LocalBookFormat.supportedExtensionsDescription)）")
        }
        let parser = try makeParser(format: format, source: source, options: options)
        defer { parser.close() }
        return try parser.parse()
    }
}
