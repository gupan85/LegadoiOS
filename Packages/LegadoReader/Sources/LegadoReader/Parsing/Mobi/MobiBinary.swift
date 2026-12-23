import Foundation

/// PalmDB 容器读取（移植 `lib/mobi/PDBFile.kt`）：记录表 + 记录切片。
struct MobiPDB {
    let bytes: [UInt8]
    let name: String
    let type: String
    let creator: String
    let recordCount: Int
    let offsets: [Int]

    init(data: Data) throws {
        let bytes = [UInt8](data)
        guard bytes.count >= 78 else { throw LocalBookParseError.corrupt("MOBI 文件头过短") }
        self.bytes = bytes
        self.name = MobiBinary.string(bytes, 0, 32, encoding: .utf8)
        self.type = MobiBinary.string(bytes, 60, 4, encoding: .ascii)
        self.creator = MobiBinary.string(bytes, 64, 4, encoding: .ascii)
        guard type == "BOOK", creator == "MOBI" else {
            throw LocalBookParseError.corrupt("不是有效的 MOBI/AZW3 文件（PalmDB 类型不匹配）")
        }
        let count = MobiBinary.u16(bytes, 76)
        guard count > 0, 78 + count * 8 <= bytes.count else {
            throw LocalBookParseError.corrupt("MOBI 记录表无效")
        }
        self.recordCount = count
        var offsets: [Int] = []
        offsets.reserveCapacity(count)
        for i in 0..<count {
            let offset = MobiBinary.i32(bytes, 78 + i * 8)
            guard offset >= 0, offset <= bytes.count else {
                throw LocalBookParseError.corrupt("MOBI 记录偏移无效")
            }
            offsets.append(offset)
        }
        self.offsets = offsets
    }

    func recordData(_ index: Int) -> [UInt8] {
        guard index >= 0, index < recordCount else { return [] }
        let start = offsets[index]
        let end = index + 1 < recordCount ? offsets[index + 1] : bytes.count
        guard start <= end, end <= bytes.count else { return [] }
        return Array(bytes[start..<end])
    }
}

/// 大端二进制读取辅助（对齐 Kotlin `ByteBufferExtensions.kt`）。
enum MobiBinary {
    static func u8(_ bytes: [UInt8], _ offset: Int) -> Int {
        guard offset >= 0, offset < bytes.count else { return 0 }
        return Int(bytes[offset])
    }

    static func u16(_ bytes: [UInt8], _ offset: Int) -> Int {
        guard offset >= 0, offset + 2 <= bytes.count else { return 0 }
        return Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
    }

    /// 有符号 32 位大端（对齐 Kotlin `readUInt32` = `getInt()`，-1 表示无效）。
    static func i32(_ bytes: [UInt8], _ offset: Int) -> Int {
        guard offset >= 0, offset + 4 <= bytes.count else { return 0 }
        let raw = UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16
            | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
        return Int(Int32(bitPattern: raw))
    }

    static func string(_ bytes: [UInt8], _ offset: Int, _ length: Int, encoding: String.Encoding = .utf8) -> String {
        guard offset >= 0, length > 0, offset < bytes.count else { return "" }
        let end = min(bytes.count, offset + length)
        return String(bytes: bytes[offset..<end], encoding: encoding) ?? String(decoding: bytes[offset..<end], as: UTF8.self)
    }

    static func charset(for encoding: Int) -> String.Encoding? {
        switch encoding {
        case 65001: return .utf8
        case 1252: return .windowsCP1252
        default: return nil
        }
    }
}

struct PalmDocHeader: Sendable {
    let compression: Int
    let numTextRecords: Int
    let recordSize: Int
    let encryption: Int
}

struct MobiHeader: Sendable {
    let identifier: String
    let length: Int
    let type: Int
    let encoding: Int
    let uid: Int
    let version: Int
    let titleOffset: Int
    let titleLength: Int
    let localeRegion: Int
    let localeLanguage: Int
    let resourceStart: Int
    let huffcdic: Int
    let numHuffcdic: Int
    let exthFlag: Int
    let trailingFlags: Int
    let indx: Int
    let title: String
    let language: String

    var isKF8: Bool { version >= 8 }
}

struct KF8Header: Sendable {
    let fdst: Int
    let numFdst: Int
    let frag: Int
    let skel: Int
    let guide: Int
}

enum ExthValue: Sendable {
    case string(String)
    case strings([String])
    case uint(Int)
}

struct MobiMetadata: Sendable {
    let identifier: String
    let title: String
    let authors: [String]
    let publisher: String
    let language: String
    let published: String
    let description: String
    let subjects: [String]
    let rights: String
}

/// MOBI 头部解析（移植 `MobiReader.kt`）。
enum MobiHeaderParser {
    struct Parsed {
        let palmdoc: PalmDocHeader
        let mobi: MobiHeader
        let exth: [String: ExthValue]
        let kf8: KF8Header?
    }

    static func parseRecord0(_ record0: [UInt8]) throws -> Parsed {
        guard record0.count >= 16 else { throw LocalBookParseError.corrupt("MOBI 头部记录过短") }
        let palmdoc = PalmDocHeader(
            compression: MobiBinary.u16(record0, 0),
            numTextRecords: MobiBinary.u16(record0, 8),
            recordSize: MobiBinary.u16(record0, 10),
            encryption: MobiBinary.u16(record0, 12)
        )
        let mobi = try parseMobiHeader(record0)
        var exth: [String: ExthValue] = [:]
        if mobi.exthFlag & 0b100_0000 != 0 {
            let exthOffset = mobi.length + 16
            if exthOffset < record0.count {
                exth = try parseEXTH(Array(record0[exthOffset...]))
            }
        }
        let kf8 = mobi.version >= 8 ? parseKF8Header(record0) : nil
        return Parsed(palmdoc: palmdoc, mobi: mobi, exth: exth, kf8: kf8)
    }

    static func parseMobiHeader(_ content: [UInt8]) throws -> MobiHeader {
        let identifier = MobiBinary.string(content, 16, 4, encoding: .ascii)
        guard identifier == "MOBI" else {
            throw LocalBookParseError.corrupt("缺少 MOBI 文件头（不是有效的 MOBI/AZW3）")
        }
        let length = MobiBinary.i32(content, 20)
        let type = MobiBinary.i32(content, 24)
        let encoding = MobiBinary.i32(content, 28)
        let uid = MobiBinary.i32(content, 32)
        let version = MobiBinary.i32(content, 36)
        let titleOffset = MobiBinary.i32(content, 84)
        let titleLength = MobiBinary.i32(content, 88)
        let localeRegion = MobiBinary.u8(content, 94)
        let localeLanguage = MobiBinary.u8(content, 95)
        let resourceStart = MobiBinary.i32(content, 108)
        let huffcdic = MobiBinary.i32(content, 112)
        let numHuffcdic = MobiBinary.i32(content, 116)
        let exthFlag = MobiBinary.i32(content, 128)
        let trailingFlags = MobiBinary.i32(content, 240)
        let indx = MobiBinary.i32(content, 244)
        guard let charset = MobiBinary.charset(for: encoding) else {
            throw LocalBookParseError.unsupported("MOBI 字符编码不受支持（\(encoding)）")
        }
        let title = MobiBinary.string(content, titleOffset, titleLength, encoding: charset)
        let language = MobiLanguage.language(code: localeLanguage, region: localeRegion)
        return MobiHeader(
            identifier: identifier, length: length, type: type, encoding: encoding, uid: uid,
            version: version, titleOffset: titleOffset, titleLength: titleLength,
            localeRegion: localeRegion, localeLanguage: localeLanguage, resourceStart: resourceStart,
            huffcdic: huffcdic, numHuffcdic: numHuffcdic, exthFlag: exthFlag, trailingFlags: trailingFlags,
            indx: indx, title: title, language: language
        )
    }

    static func parseKF8Header(_ content: [UInt8]) -> KF8Header {
        KF8Header(
            fdst: MobiBinary.i32(content, 192),
            numFdst: MobiBinary.i32(content, 196),
            frag: MobiBinary.i32(content, 248),
            skel: MobiBinary.i32(content, 252),
            guide: MobiBinary.i32(content, 260)
        )
    }

    private enum ExthType {
        case string(many: Bool)
        case uint
    }

    private static let exthMap: [Int: (name: String, type: ExthType)] = [
        100: ("creator", .string(many: true)),
        101: ("publisher", .string(many: false)),
        103: ("description", .string(many: false)),
        104: ("isbn", .string(many: false)),
        105: ("subject", .string(many: true)),
        106: ("date", .string(many: false)),
        108: ("contributor", .string(many: true)),
        109: ("rights", .string(many: false)),
        110: ("subjectCode", .string(many: true)),
        112: ("source", .string(many: true)),
        113: ("asin", .string(many: false)),
        121: ("boundary", .uint),
        122: ("fixedLayout", .string(many: false)),
        125: ("numResources", .uint),
        126: ("originalResolution", .string(many: false)),
        127: ("zeroGutter", .string(many: false)),
        128: ("zeroMargin", .string(many: false)),
        129: ("coverURI", .string(many: false)),
        132: ("regionMagnification", .string(many: false)),
        201: ("coverOffset", .uint),
        202: ("thumbnailOffset", .uint),
        204: ("creatorSoftware", .uint),
        503: ("title", .string(many: false)),
        524: ("language", .string(many: true)),
        527: ("pageProgressionDirection", .string(many: false))
    ]

    static func parseEXTH(_ buffer: [UInt8]) throws -> [String: ExthValue] {
        guard buffer.count >= 12, MobiBinary.string(buffer, 0, 4, encoding: .ascii) == "EXTH" else {
            throw LocalBookParseError.corrupt("EXTH 头无效")
        }
        let count = MobiBinary.i32(buffer, 8)
        var offset = 12
        var map: [String: ExthValue] = [:]
        guard count >= 0, count < 100_000 else { return map }
        for _ in 0..<count {
            guard offset + 8 <= buffer.count else { break }
            let type = MobiBinary.i32(buffer, offset)
            let length = MobiBinary.i32(buffer, offset + 4)
            guard length >= 8, offset + length <= buffer.count else { break }
            if let entry = exthMap[type] {
                switch entry.type {
                case .uint:
                    map[entry.name] = .uint(MobiBinary.i32(buffer, offset + 8))
                case .string(let many):
                    let value = MobiBinary.string(buffer, offset + 8, length - 8, encoding: .utf8)
                    if many {
                        if case .strings(var list)? = map[entry.name] {
                            list.append(value)
                            map[entry.name] = .strings(list)
                        } else {
                            map[entry.name] = .strings([value])
                        }
                    } else {
                        map[entry.name] = .string(value)
                    }
                }
            }
            offset += length
        }
        return map
    }
}

extension Dictionary where Key == String, Value == ExthValue {
    func string(_ key: String) -> String? {
        if case .string(let value)? = self[key] { return value }
        if case .strings(let list)? = self[key] { return list.first }
        return nil
    }

    func strings(_ key: String) -> [String] {
        switch self[key] {
        case .strings(let list): return list
        case .string(let value): return [value]
        default: return []
        }
    }

    func int(_ key: String) -> Int? {
        if case .uint(let value)? = self[key] { return value }
        return nil
    }
}

/// 语言代码映射（精简版，对齐 `MobiReader.mobiLangMap`）。
enum MobiLanguage {
    private static let map: [Int: [String?]] = [
        1: ["ar"], 2: ["bg"], 3: ["ca"], 4: ["zh", "zh-TW", "zh-CN", "zh-HK", "zh-SG"],
        5: ["cs"], 6: ["da"], 7: ["de"], 8: ["el"],
        9: ["en", "en-US", "en-GB", "en-AU", "en-CA", "en-NZ", "en-IE", "en-ZA"],
        10: ["es", "es-ES", "es-MX"], 11: ["fi"], 12: ["fr", "fr-FR", "fr-BE", "fr-CA", "fr-CH"],
        13: ["he"], 14: ["hu"], 15: ["is"], 16: ["it", "it-IT", "it-CH"], 17: ["ja"], 18: ["ko"],
        19: ["nl", "nl-NL", "nl-BE"], 20: ["no", "nb", "nn"], 21: ["pl"], 22: ["pt", "pt-BR", "pt-PT"],
        24: ["ro"], 25: ["ru"], 27: ["sk"], 29: ["sv", "sv-SE", "sv-FI"], 30: ["th"], 31: ["tr"],
        33: ["id"], 34: ["uk"], 42: ["vi"], 57: ["hi"]
    ]

    static func language(code: Int, region: Int) -> String {
        guard let list = map[code] else { return "" }
        let index = region >> 2
        if index >= 0, index < list.count, let value = list[index] { return value }
        return list.first.flatMap { $0 } ?? ""
    }
}
