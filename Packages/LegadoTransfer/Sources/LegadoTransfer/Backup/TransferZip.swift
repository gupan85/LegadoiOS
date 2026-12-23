import Foundation
import LegadoReader

/// 轻量 ZIP 写入器（仅 stored 条目，UTF-8 文件名）：用于备份包、EPUB 导出等，零第三方依赖。
/// 读取复用 `LegadoReader.ZipArchive`（支持 stored/deflate）。
public enum TransferZip {

    public struct Item: Sendable, Hashable {
        public var path: String
        public var data: Data

        public init(path: String, data: Data) {
            self.path = path
            self.data = data
        }
    }

    /// 生成 ZIP 数据；条目顺序保持传入顺序（EPUB 要求 `mimetype` 为首个条目）。
    public static func write(_ items: [Item], date: Date = Date()) throws -> Data {
        guard items.count <= Int(UInt16.max) else { throw BackupError.archiveTooLarge }
        let (dosTime, dosDate) = dosDateTime(date)
        var output: [UInt8] = []
        var central: [UInt8] = []
        for item in items {
            let nameBytes = [UInt8](item.path.utf8)
            let payload = [UInt8](item.data)
            guard payload.count <= Int(UInt32.max), output.count <= Int(UInt32.max) else { throw BackupError.archiveTooLarge }
            let crc = crc32(payload)
            let localOffset = output.count
            appendU32(&output, 0x04034b50)
            appendU16(&output, 20)
            appendU16(&output, 0x0800)
            appendU16(&output, 0)
            appendU16(&output, dosTime)
            appendU16(&output, dosDate)
            appendU32(&output, crc)
            appendU32(&output, UInt32(payload.count))
            appendU32(&output, UInt32(payload.count))
            appendU16(&output, UInt16(nameBytes.count))
            appendU16(&output, 0)
            output.append(contentsOf: nameBytes)
            output.append(contentsOf: payload)

            appendU32(&central, 0x02014b50)
            appendU16(&central, 20)
            appendU16(&central, 20)
            appendU16(&central, 0x0800)
            appendU16(&central, 0)
            appendU16(&central, dosTime)
            appendU16(&central, dosDate)
            appendU32(&central, crc)
            appendU32(&central, UInt32(payload.count))
            appendU32(&central, UInt32(payload.count))
            appendU16(&central, UInt16(nameBytes.count))
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU32(&central, 0)
            appendU32(&central, UInt32(localOffset))
            central.append(contentsOf: nameBytes)
        }
        let centralOffset = output.count
        output.append(contentsOf: central)
        let centralSize = central.count
        guard output.count <= Int(UInt32.max), centralSize <= Int(UInt32.max) else { throw BackupError.archiveTooLarge }
        appendU32(&output, 0x06054b50)
        appendU16(&output, 0)
        appendU16(&output, 0)
        appendU16(&output, UInt16(items.count))
        appendU16(&output, UInt16(items.count))
        appendU32(&output, UInt32(centralSize))
        appendU32(&output, UInt32(centralOffset))
        appendU16(&output, 0)
        return Data(output)
    }

    public static func read(_ data: Data) throws -> ZipArchive {
        do {
            return try ZipArchive(data: data)
        } catch {
            throw BackupError.invalidArchive((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (c >> 1) ^ 0xEDB88320 : c >> 1
            }
            table[i] = c
        }
        var crc: UInt32 = 0xFFFFFFFF
        for byte in bytes {
            crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return ~crc
    }

    private static func dosDateTime(_ date: Date) -> (time: UInt16, date: UInt16) {
        let calendar = Calendar(identifier: .gregorian)
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(1980, components.year ?? 1980)
        let month = max(1, components.month ?? 1)
        let day = max(1, components.day ?? 1)
        let hour = max(0, components.hour ?? 0)
        let minute = max(0, components.minute ?? 0)
        let second = max(0, components.second ?? 0)
        let time = UInt16((hour << 11) | (minute << 5) | (second / 2))
        let dosDate = UInt16(((year - 1980) << 9) | (month << 5) | day)
        return (time, dosDate)
    }

    private static func appendU16(_ out: inout [UInt8], _ value: UInt16) {
        out.append(UInt8(value & 0xFF))
        out.append(UInt8((value >> 8) & 0xFF))
    }

    private static func appendU32(_ out: inout [UInt8], _ value: UInt32) {
        out.append(UInt8(value & 0xFF))
        out.append(UInt8((value >> 8) & 0xFF))
        out.append(UInt8((value >> 16) & 0xFF))
        out.append(UInt8((value >> 24) & 0xFF))
    }
}
