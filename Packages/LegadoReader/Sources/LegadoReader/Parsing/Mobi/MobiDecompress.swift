import Foundation

/// MOBI 文本记录解压器（对齐 `lib/mobi/decompress`）。
protocol MobiDecompressor {
    func decompress(_ data: [UInt8]) throws -> [UInt8]
}

struct PlainDecompressor: MobiDecompressor {
    func decompress(_ data: [UInt8]) throws -> [UInt8] { data }
}

/// PalmDOC LZ77（compression = 2），移植 `Lz77Decompressor.kt`。
struct PalmDocDecompressor: MobiDecompressor {
    let textRecordSize: Int

    init(textRecordSize: Int) {
        self.textRecordSize = max(4096, textRecordSize)
    }

    func decompress(_ data: [UInt8]) throws -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(max(textRecordSize, data.count * 2))
        var i = 0
        while i < data.count {
            var c = Int(data[i])
            i += 1
            if c >= 0x01 && c <= 0x08 {
                var j = 0
                while j < c && i + j < data.count {
                    out.append(data[i + j])
                    j += 1
                }
                i += c
            } else if c <= 0x7F {
                out.append(UInt8(c))
            } else if c >= 0xC0 {
                out.append(0x20)
                out.append(UInt8(c ^ 0x80))
            } else if i < data.count {
                c = (c << 8) | Int(data[i])
                i += 1
                let length = (c & 0x0007) + 3
                let location = (c >> 3) & 0x7FF
                if location >= 1, location <= out.count {
                    for _ in 0..<length {
                        let idx = out.count - location
                        out.append(out[idx])
                    }
                }
            }
        }
        return out
    }
}

/// HUFF/CDIC（compression = 17480），移植 `HuffcdicDecompressor.kt`。
final class HuffCdicDecompressor: MobiDecompressor {
    private final class CDICEntry {
        var data: [UInt8]
        var decompressed: Bool
        init(data: [UInt8], decompressed: Bool) {
            self.data = data
            self.decompressed = decompressed
        }
    }

    private let table1: [Int]
    private var mincodeTable = [Int64](repeating: 0, count: 33)
    private var maxcodeTable = [Int64](repeating: 0, count: 33)
    private var dictionary: [CDICEntry] = []

    init(huffcdic: Int, numHuffcdic: Int, record: (Int) -> [UInt8]) throws {
        let huff = record(huffcdic)
        guard MobiBinary.string(huff, 0, 4, encoding: .ascii) == "HUFF" else {
            throw LocalBookParseError.corrupt("HUFF 记录无效")
        }
        let offset1 = MobiBinary.i32(huff, 8)
        let offset2 = MobiBinary.i32(huff, 12)
        var table1: [Int] = []
        table1.reserveCapacity(256)
        for i in 0..<256 {
            table1.append(MobiBinary.i32(huff, offset1 + i * 4))
        }
        self.table1 = table1

        var cursor = offset2
        for i in 1...32 {
            let mincode = Int64(MobiBinary.i32(huff, cursor))
            let maxcode = Int64(MobiBinary.i32(huff, cursor + 4))
            cursor += 8
            mincodeTable[i] = mincode << Int64(32 - i)
            maxcodeTable[i] = ((maxcode + 1) << Int64(32 - i)) - 1
        }

        guard numHuffcdic >= 1, numHuffcdic < 4096 else {
            throw LocalBookParseError.corrupt("HUFF/CDIC 记录数无效")
        }
        for i in 1..<numHuffcdic {
            let rec = record(huffcdic + i)
            guard MobiBinary.string(rec, 0, 4, encoding: .ascii) == "CDIC" else {
                throw LocalBookParseError.corrupt("CDIC 记录无效")
            }
            let length = MobiBinary.i32(rec, 4)
            let numEntries = MobiBinary.i32(rec, 8)
            let codeLength = MobiBinary.i32(rec, 12)
            guard length >= 0, length <= rec.count, codeLength >= 0, codeLength < 31 else { continue }
            let n = min(1 << codeLength, max(0, numEntries - dictionary.count))
            for j in 0..<n {
                let entryOffset = MobiBinary.u16(rec, length + j * 2)
                let x = MobiBinary.u16(rec, length + entryOffset)
                let len = x & 0x7FFF
                let decompressed = x & 0x8000 != 0
                let start = length + entryOffset + 2
                let end = min(rec.count, start + len)
                let data = start <= end && start <= rec.count ? Array(rec[start..<end]) : []
                dictionary.append(CDICEntry(data: data, decompressed: decompressed))
            }
        }
    }

    func decompress(_ data: [UInt8]) throws -> [UInt8] {
        var out: [UInt8] = []
        var bitsleft = data.count * 8
        var pos = 0
        var x = Self.readUIntX(data, pos, 8)
        var bitcount = 32
        var guardCounter = 0
        while guardCounter < 50_000_000 {
            guardCounter += 1
            if bitcount <= 0 {
                pos += 4
                x = Self.readUIntX(data, pos, 8)
                bitcount += 32
            }
            let code = (x >> UInt64(bitcount)) & 0xFFFF_FFFF
            let t1 = table1[Int((code >> 24) & 0xFF)]
            var codelen = Int(t1 & 0x1F)
            var maxcode = (((Int64(t1) >> 8) + 1) << Int64(32 - codelen)) - 1
            if t1 & 0x80 == 0 {
                while codelen < 33, Int64(code) < mincodeTable[codelen] {
                    codelen += 1
                }
                guard codelen < 33 else { throw LocalBookParseError.corrupt("HUFF 码长越界") }
                maxcode = maxcodeTable[codelen]
            }
            bitcount -= codelen
            bitsleft -= codelen
            if bitsleft < 0 { break }
            let index = Int((maxcode - Int64(code)) >> Int64(32 - codelen))
            guard index >= 0, index < dictionary.count else {
                throw LocalBookParseError.corrupt("HUFF/CDIC 字典下标越界")
            }
            let entry = dictionary[index]
            if !entry.decompressed {
                entry.data = try decompress(entry.data)
                entry.decompressed = true
            }
            out.append(contentsOf: entry.data)
        }
        return out
    }

    private static func readUIntX(_ data: [UInt8], _ offset: Int, _ maxlen: Int) -> UInt64 {
        var value: UInt64 = 0
        var p = offset
        var i = maxlen
        var bytesLeft = data.count - offset
        while i > 0 && bytesLeft > 0 {
            i -= 1
            bytesLeft -= 1
            value |= UInt64(data[p]) << UInt64(i * 8)
            p += 1
        }
        return value
    }
}
