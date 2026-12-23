import Foundation
import ZIPFoundation

/// 压缩包格式识别与解包（JS `java.getZip/getRar/get7z*`、`unzipFile/unrarFile/un7zFile/unArchiveFile` 共用）。
///
/// 离线依赖约束：当前仅内置 ZIPFoundation（zip）。rar / 7z 不引入 libarchive / UnrarKit 二进制依赖，
/// 识别格式后返回明确的中文「暂不支持」错误，保证 zip 正常、错误可诊断（见 docs/phase-9-checklist.md 已知限制）。
public enum ArchiveFormat: String, Sendable, Equatable {
    case zip
    case rar
    case sevenZip
    case unknown

    /// 依据魔数识别：zip `PK\x03\x04`、rar `Rar!\x1a\x07`、7z `7z\xBC\xAF\x27\x1C`。
    public static func detect(_ data: Data) -> ArchiveFormat {
        let prefix = [UInt8](data.prefix(8))
        if prefix.count >= 4, prefix[0] == 0x50, prefix[1] == 0x4B, prefix[2] == 0x03 || prefix[2] == 0x05 || prefix[2] == 0x07, prefix[3] == 0x04 || prefix[3] == 0x06 || prefix[3] == 0x08 {
            return .zip
        }
        if prefix.count >= 6, prefix[0] == 0x52, prefix[1] == 0x61, prefix[2] == 0x72, prefix[3] == 0x21, prefix[4] == 0x1A, prefix[5] == 0x07 {
            return .rar
        }
        if prefix.count >= 6, prefix[0] == 0x37, prefix[1] == 0x7A, prefix[2] == 0xBC, prefix[3] == 0xAF, prefix[4] == 0x27, prefix[5] == 0x1C {
            return .sevenZip
        }
        return .unknown
    }

    /// 面向用户的中文格式名。
    public var displayName: String {
        switch self {
        case .zip: "zip"
        case .rar: "rar"
        case .sevenZip: "7z"
        case .unknown: "未知"
        }
    }
}

public enum ArchiveSupportError: Error, LocalizedError, Equatable {
    case unsupportedFormat(ArchiveFormat)
    case invalidArchive(String)
    case entryNotFound(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let format):
            if format == .unknown {
                return "无法识别的压缩包格式（当前版本仅支持 zip）"
            }
            return "暂不支持 \(format.displayName) 压缩包：当前版本仅内置 zip 解包，请改用 zip 或等待后续集成 libarchive"
        case .invalidArchive(let detail):
            return "压缩包解析失败：\(detail)"
        case .entryNotFound(let path):
            return "压缩包内未找到文件：\(path)"
        }
    }
}

public enum ArchiveSupport {
    /// 从压缩包数据中读取指定条目内容。rar/7z 抛出明确的中文不支持错误。
    public static func entryData(in data: Data, path: String, format: ArchiveFormat? = nil) throws -> Data {
        let detected = format ?? ArchiveFormat.detect(data)
        switch detected {
        case .rar, .sevenZip, .unknown:
            throw ArchiveSupportError.unsupportedFormat(detected)
        case .zip:
            let archive: Archive
            do {
                archive = try Archive(data: data, accessMode: .read, pathEncoding: nil)
            } catch {
                throw ArchiveSupportError.invalidArchive(error.localizedDescription)
            }
            let normalized = path.hasPrefix("/") ? String(path.dropFirst()) : path
            for entry in archive where entry.path == path || entry.path == normalized {
                var out = Data()
                _ = try archive.extract(entry, consumer: { out.append($0) })
                return out
            }
            throw ArchiveSupportError.entryNotFound(path)
        }
    }

    /// 解压全部条目到目标目录，返回目标目录路径。
    public static func extractAll(data: Data, to destination: URL, format: ArchiveFormat? = nil) throws -> String {
        let detected = format ?? ArchiveFormat.detect(data)
        switch detected {
        case .rar, .sevenZip, .unknown:
            throw ArchiveSupportError.unsupportedFormat(detected)
        case .zip:
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            let archive: Archive
            do {
                archive = try Archive(data: data, accessMode: .read, pathEncoding: nil)
            } catch {
                throw ArchiveSupportError.invalidArchive(error.localizedDescription)
            }
            let rootPath = destination.standardizedFileURL.path
            var firstError: Error?
            for entry in archive {
                let target = destination.appendingPathComponent(entry.path).standardizedFileURL
                // 防路径穿越：解压目标必须位于 destination 内（含目录本身）
                guard target.path == rootPath || target.path.hasPrefix(rootPath + "/") else {
                    if firstError == nil {
                        firstError = ArchiveSupportError.invalidArchive("非法条目路径：\(entry.path)")
                    }
                    continue
                }
                do {
                    // 重复解压幂等：目标文件已存在时先移除（目录条目保留合并）
                    if entry.type != .directory, FileManager.default.fileExists(atPath: target.path) {
                        try FileManager.default.removeItem(at: target)
                    }
                    // ZIPFoundation 的 to: 为条目目标路径；父目录不存在时由 extract 自动创建
                    _ = try archive.extract(entry, to: target)
                } catch {
                    if firstError == nil { firstError = error }
                }
            }
            if let firstError {
                throw ArchiveSupportError.invalidArchive(firstError.localizedDescription)
            }
            return destination.path
        }
    }

    /// 解压本地文件（按魔数分派）。
    public static func extractAll(fileURL: URL, to destination: URL) throws -> String {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw ArchiveSupportError.invalidArchive("无法读取文件 \(fileURL.lastPathComponent)")
        }
        return try extractAll(data: data, to: destination)
    }
}
