import Foundation
import Compression
import LegadoCore

/// 排版配置包（zip）错误。
public enum LayoutArchiveError: Error, LocalizedError, Sendable, Equatable {
    case invalidArchive(String)
    case unsupportedFormat(String)
    case unsupportedVersion(Int)
    case missingConfig
    case corrupt(String)

    public var errorDescription: String? {
        switch self {
        case .invalidArchive(let detail): "不是有效的排版压缩包：\(detail)"
        case .unsupportedFormat(let format): "不支持的排版包格式：\(format)"
        case .unsupportedVersion(let version): "不支持的排版包版本：\(version)"
        case .missingConfig: "排版包缺少 readconfig.json"
        case .corrupt(let detail): "排版包已损坏：\(detail)"
        }
    }
}

/// 排版配置 zip 导入导出：`manifest.json`（格式/版本/时间/配置名）+ `readconfig.json`（完整 `ReadConfig`）。
///
/// 字体为系统字体名、背景为主题颜色字段，均包含在 `readconfig.json` 中；写入使用 stored 条目（兼容性最好），
/// 读取经 `ZipArchive` 支持 stored 与 deflate。不依赖第三方库。
public struct LayoutArchive: Sendable {

    public struct Manifest: Codable, Sendable, Equatable {
        public var format: String
        public var version: Int
        public var app: String
        public var createdAt: Int64
        public var configName: String
        public var note: String?

        public init(
            format: String = LayoutArchive.formatName,
            version: Int = LayoutArchive.formatVersion,
            app: String = "LegadoiOS",
            createdAt: Int64 = 0,
            configName: String = "",
            note: String? = nil
        ) {
            self.format = format
            self.version = version
            self.app = app
            self.createdAt = createdAt
            self.configName = configName
            self.note = note
        }
    }

    public static let manifestPath = "manifest.json"
    public static let configPath = "readconfig.json"
    public static let formatName = "legado-ios-layout"
    public static let formatVersion = 1

    /// 生成排版配置 zip。
    public static func archive(config: ReadConfig, date: Date = Date()) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let manifest = Manifest(
            createdAt: Int64(date.timeIntervalSince1970 * 1000),
            configName: config.name,
            note: "字体使用系统字体名，背景为颜色配置字段"
        )
        let manifestData = try encoder.encode(manifest)
        let configData = try encoder.encode(config)
        return ZipArchiveWriter.make([
            .init(name: manifestPath, data: manifestData),
            .init(name: configPath, data: configData)
        ], date: date)
    }

    /// 解析排版配置 zip，返回内嵌的 `ReadConfig`；若含 `manifest.json` 则校验格式与版本。
    public static func parse(_ data: Data) throws -> ReadConfig {
        let archive: ZipArchive
        do {
            archive = try ZipArchive(data: data)
        } catch {
            throw LayoutArchiveError.invalidArchive((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
        if archive.contains(manifestPath) {
            let manifestData = try archive.data(for: manifestPath)
            guard let manifest = try? JSONDecoder().decode(Manifest.self, from: manifestData) else {
                throw LayoutArchiveError.corrupt("manifest.json 无法解析")
            }
            guard manifest.format == formatName else {
                throw LayoutArchiveError.unsupportedFormat(manifest.format)
            }
            guard manifest.version >= 1, manifest.version <= formatVersion else {
                throw LayoutArchiveError.unsupportedVersion(manifest.version)
            }
        }
        guard archive.contains(configPath) else { throw LayoutArchiveError.missingConfig }
        let configData = try archive.data(for: configPath)
        do {
            return try JSONDecoder().decode(ReadConfig.self, from: configData)
        } catch {
            throw LayoutArchiveError.corrupt("readconfig.json 无法解析：\(error.localizedDescription)")
        }
    }

    /// 读取包内清单（无清单返回 nil）。
    public static func manifest(in data: Data) throws -> Manifest? {
        let archive: ZipArchive
        do {
            archive = try ZipArchive(data: data)
        } catch {
            throw LayoutArchiveError.invalidArchive((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
        guard archive.contains(manifestPath) else { return nil }
        let manifestData = try archive.data(for: manifestPath)
        guard let manifest = try? JSONDecoder().decode(Manifest.self, from: manifestData) else {
            throw LayoutArchiveError.corrupt("manifest.json 无法解析")
        }
        return manifest
    }
}

/// 轻量 ZIP 写入器（仅 stored 条目，UTF-8 文件名）：只用于导出排版配置包等小数据。
enum ZipArchiveWriter {
    struct Item {
        var name: String
        var data: Data
    }

    static func make(_ items: [Item], date: Date = Date()) -> Data {
        let (dosTime, dosDate) = dosDateTime(date)
        var output: [UInt8] = []
        var central: [UInt8] = []
        for item in items {
            let nameBytes = [UInt8](item.name.utf8)
            let payload = [UInt8](item.data)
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

    private static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1
            }
        }
        return ~crc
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
