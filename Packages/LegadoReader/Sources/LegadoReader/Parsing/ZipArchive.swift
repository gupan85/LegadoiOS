import Foundation
import Compression

/// 轻量 ZIP 读取器（仅依赖 Foundation + Compression，无第三方库）：
/// 支持 stored(0) 与 deflate(8)，按中央目录定位本地文件头；不支持 ZIP64/加密。
public struct ZipArchive: Sendable {
    public struct Entry: Sendable, Hashable {
        public let path: String
        public let method: UInt16
        public let crc32: UInt32
        public let compressedSize: Int
        public let uncompressedSize: Int
        public let localHeaderOffset: Int
    }

    private let bytes: [UInt8]
    public let entries: [Entry]
    private let index: [String: Entry]

    public init(data: Data) throws {
        let array = [UInt8](data)
        self.bytes = array
        let parsed = try Self.parseCentralDirectory(array)
        self.entries = parsed
        var map: [String: Entry] = [:]
        for entry in parsed where map[entry.path] == nil {
            map[entry.path] = entry
        }
        self.index = map
    }

    public var paths: [String] { entries.map(\.path) }

    public func contains(_ path: String) -> Bool {
        lookup(path) != nil
    }

    public func string(for path: String, encoding: String.Encoding = .utf8) throws -> String? {
        let data = try data(for: path)
        if let text = String(data: data, encoding: encoding) { return text }
        return TextEncodingDetector.decode(data).text
    }

    public func data(for path: String) throws -> Data {
        guard let entry = lookup(path) else { throw LocalBookParseError.missingEntry(path) }
        let b = bytes
        let p = entry.localHeaderOffset
        guard p >= 0, p + 30 <= b.count else { throw LocalBookParseError.corrupt("本地文件头越界：\(path)") }
        let signature = Self.u32(b, p)
        guard signature == 0x04034b50 else { throw LocalBookParseError.corrupt("本地文件头签名错误：\(path)") }
        let nameLength = Self.u16(b, p + 26)
        let extraLength = Self.u16(b, p + 28)
        let start = p + 30 + nameLength + extraLength
        let end = start + entry.compressedSize
        guard start >= 0, end <= b.count, start <= end else { throw LocalBookParseError.corrupt("条目数据越界：\(path)") }
        let payload = Array(b[start..<end])
        switch entry.method {
        case 0:
            return Data(payload)
        case 8:
            return try Self.inflate(payload, expectedSize: entry.uncompressedSize)
        default:
            throw LocalBookParseError.unsupported("ZIP 压缩方式 \(entry.method)（仅支持 stored/deflate）")
        }
    }

    // MARK: - Lookup

    private func lookup(_ path: String) -> Entry? {
        let normalized = Self.normalize(path)
        if let entry = index[normalized] { return entry }
        if let decoded = normalized.removingPercentEncoding, let entry = index[decoded] { return entry }
        // 名字被 percent-encode 而请求路径未编码的情况
        if let encoded = normalized.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
           let entry = index[encoded] { return entry }
        return nil
    }

    static func normalize(_ path: String) -> String {
        var s = path.replacingOccurrences(of: "\\", with: "/")
        while s.hasPrefix("/") { s.removeFirst() }
        while s.hasPrefix("./") { s.removeFirst(2) }
        return s
    }

    // MARK: - Central directory

    private static func parseCentralDirectory(_ b: [UInt8]) throws -> [Entry] {
        guard b.count >= 22 else { throw LocalBookParseError.invalidArchive("文件过小") }
        let sig: [UInt8] = [0x50, 0x4B, 0x05, 0x06]
        let minStart = max(0, b.count - 22 - 65535)
        var eocd: Int?
        var i = b.count - 22
        while i >= minStart {
            if b[i] == sig[0], b[i + 1] == sig[1], b[i + 2] == sig[2], b[i + 3] == sig[3] {
                let commentLength = u16(b, i + 20)
                if i + 22 + commentLength == b.count {
                    eocd = i
                    break
                }
                if eocd == nil { eocd = i }
            }
            i -= 1
        }
        guard let eocd else { throw LocalBookParseError.invalidArchive("未找到 EOCD") }
        let totalEntries = u16(b, eocd + 10)
        let cdSize = u32(b, eocd + 12)
        let cdOffset = u32(b, eocd + 16)
        if totalEntries == 0xFFFF || cdSize == 0xFFFF_FFFF || cdOffset == 0xFFFF_FFFF {
            throw LocalBookParseError.unsupported("ZIP64 压缩包暂不支持")
        }
        guard cdOffset >= 0, cdOffset + cdSize <= b.count, cdOffset + 46 <= b.count else {
            throw LocalBookParseError.invalidArchive("中央目录越界")
        }
        var entries: [Entry] = []
        entries.reserveCapacity(totalEntries)
        var p = cdOffset
        for _ in 0..<totalEntries {
            guard p + 46 <= b.count else { throw LocalBookParseError.invalidArchive("中央目录截断") }
            guard u32(b, p) == 0x02014b50 else { throw LocalBookParseError.invalidArchive("中央目录签名错误") }
            let flags = u16(b, p + 8)
            let method = u16(b, p + 10)
            let crc = UInt32(u32(b, p + 16))
            let compressedSize = u32(b, p + 20)
            let uncompressedSize = u32(b, p + 24)
            let nameLength = u16(b, p + 28)
            let extraLength = u16(b, p + 30)
            let commentLength = u16(b, p + 32)
            let localOffset = u32(b, p + 42)
            let nameStart = p + 46
            let nameEnd = nameStart + nameLength
            guard nameEnd <= b.count else { throw LocalBookParseError.invalidArchive("条目名越界") }
            let nameBytes = Array(b[nameStart..<nameEnd])
            if compressedSize == 0xFFFF_FFFF || uncompressedSize == 0xFFFF_FFFF || localOffset == 0xFFFF_FFFF {
                throw LocalBookParseError.unsupported("ZIP64 条目暂不支持")
            }
            let name: String
            if flags & 0x800 != 0 {
                name = String(bytes: nameBytes, encoding: .utf8) ?? String(decoding: nameBytes, as: UTF8.self)
            } else {
                name = String(bytes: nameBytes, encoding: .utf8)
                    ?? String(data: Data(nameBytes), encoding: TextEncodingDetector.gb18030)
                    ?? String(bytes: nameBytes, encoding: .isoLatin1)
                    ?? String(decoding: nameBytes, as: UTF8.self)
            }
            let path = normalize(name)
            if !path.isEmpty, !path.hasSuffix("/") {
                entries.append(Entry(
                    path: path,
                    method: UInt16(method),
                    crc32: crc,
                    compressedSize: compressedSize,
                    uncompressedSize: uncompressedSize,
                    localHeaderOffset: localOffset
                ))
            }
            p = nameEnd + extraLength + commentLength
        }
        return entries
    }

    // MARK: - DEFLATE

    private static func inflate(_ input: [UInt8], expectedSize: Int) throws -> Data {
        if input.isEmpty { return Data() }
        if expectedSize == 0 { return Data() }
        var capacity = max(64, expectedSize)
        let maxCapacity = 256 * 1024 * 1024
        while capacity <= maxCapacity {
            var output = [UInt8](repeating: 0, count: capacity)
            let written = input.withUnsafeBufferPointer { src in
                output.withUnsafeMutableBufferPointer { dst in
                    compression_decode_buffer(dst.baseAddress!, capacity, src.baseAddress!, input.count, nil, COMPRESSION_ZLIB)
                }
            }
            if written > 0 {
                return Data(output.prefix(min(written, capacity)))
            }
            if capacity >= maxCapacity { break }
            capacity = min(maxCapacity, capacity * 2)
        }
        throw LocalBookParseError.corrupt("DEFLATE 解压失败")
    }

    // MARK: - Readers

    static func u16(_ b: [UInt8], _ o: Int) -> Int {
        guard o >= 0, o + 1 < b.count else { return 0 }
        return Int(b[o]) | (Int(b[o + 1]) << 8)
    }

    static func u32(_ b: [UInt8], _ o: Int) -> Int {
        guard o >= 0, o + 3 < b.count else { return 0 }
        return Int(b[o]) | (Int(b[o + 1]) << 8) | (Int(b[o + 2]) << 16) | (Int(b[o + 3]) << 24)
    }
}
