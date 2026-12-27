import Foundation
import LegadoCore
import LegadoRuleEngine

/// 书源导入结果统计。
struct SourceImportResult: Sendable, Equatable {
    var added: Int = 0
    var updated: Int = 0
    var skipped: Int = 0
    var invalid: [String] = []

    var total: Int { added + updated + skipped + invalid.count }

    var summary: String {
        var parts: [String] = []
        if added > 0 { parts.append("新增 \(added)") }
        if updated > 0 { parts.append("更新 \(updated)") }
        if skipped > 0 { parts.append("跳过 \(skipped)") }
        if !invalid.isEmpty { parts.append("无效 \(invalid.count)") }
        return parts.isEmpty ? "没有可导入的书源" : "导入完成：" + parts.joined(separator: "，")
    }
}

enum SourceImportError: LocalizedError, Equatable {
    case emptyInput
    case invalidJSON(String)
    case noValidSources

    var errorDescription: String? {
        switch self {
        case .emptyInput: "内容为空"
        case .invalidJSON(let detail): "不是有效的书源 JSON：\(detail)"
        case .noValidSources: "没有解析到有效书源（缺少 bookSourceUrl）"
        }
    }
}

/// 书源 JSON 解析、合并与导出（对齐 Android 书源导入的宽松规则：数组/单对象均可，按 bookSourceUrl 去重）。
enum SourceImportExport {
    /// 网络导入书源响应体上限：覆盖大型书源合集，同时避免异常大文件占满内存。
    static let maxRemoteBytes = 8 * 1024 * 1024

    /// 解析书源 JSON 数据：支持数组、单个书源对象；非法条目记入 invalid 而不是整体失败。
    /// Phase 9 扩展：非 JSON 文本按「JS 单文件书源」脚本处理（`JsSourceConfig.extract` 执行脚本读取 config）。
    static func parse(data: Data) throws -> (sources: [BookSource], invalid: [String]) {
        guard !data.isEmpty else { throw SourceImportError.emptyInput }
        do {
            return try parseJSON(data: data)
        } catch let jsonError as SourceImportError {
            // 仅当不是合法 JSON 时尝试 JS 单文件书源；JSON 合法但结构/字段非法时保持原错误。
            if case .invalidJSON = jsonError, let text = String(data: data, encoding: .utf8), looksLikeJsSource(text) {
                return try parseJsSource(text: text)
            }
            throw jsonError
        }
    }

    private static func parseJSON(data: Data) throws -> (sources: [BookSource], invalid: [String]) {
        let json: Any
        do {
            json = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            throw SourceImportError.invalidJSON(error.localizedDescription)
        }
        let decoder = JSONDecoder()
        var sources: [BookSource] = []
        var invalid: [String] = []

        func decodeOne(_ object: Any, index: Int?) throws -> BookSource? {
            guard JSONSerialization.isValidJSONObject(object) else {
                invalid.append("第 \(index.map { String($0 + 1) } ?? "1") 项不是对象")
                return nil
            }
            let itemData = try JSONSerialization.data(withJSONObject: object)
            do {
                let source = try decoder.decode(BookSource.self, from: itemData)
                guard !source.bookSourceUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    invalid.append("第 \(index.map { String($0 + 1) } ?? "1") 项缺少 bookSourceUrl")
                    return nil
                }
                return source
            } catch {
                invalid.append("第 \(index.map { String($0 + 1) } ?? "1") 项解析失败：\(error.localizedDescription)")
                return nil
            }
        }

        if let array = json as? [Any] {
            for (index, object) in array.enumerated() {
                if let source = try decodeOne(object, index: index) { sources.append(source) }
            }
        } else if let object = json as? [String: Any] {
            // 单对象；或 {"bookSourceUrl": ...} 形式
            if let source = try decodeOne(object, index: nil) { sources.append(source) }
        } else {
            throw SourceImportError.invalidJSON("顶层必须是数组或对象")
        }
        guard !sources.isEmpty else { throw SourceImportError.noValidSources }
        return (sources, invalid)
    }

    static func parse(text: String) throws -> (sources: [BookSource], invalid: [String]) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw SourceImportError.emptyInput }
        return try parse(data: Data(trimmed.utf8))
    }

    /// 粗略判断文本是否像 JS 单文件书源脚本（含顶层 config/source 配置对象或必备函数声明）。
    static func looksLikeJsSource(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("{"), !trimmed.hasPrefix("[") else { return false }
        let patterns = [
            "\\b(config|source)\\s*=\\s*\\{",
            "\\b(function\\s+)?(search|getChapters|getContent)\\s*[(=]"
        ]
        return patterns.contains { pattern in
            trimmed.range(of: pattern, options: .regularExpression) != nil
        }
    }

    /// 解析 JS 单文件书源脚本：执行脚本读取 config/source（`JsSourceConfig.extract`），失败给出中文原因。
    static func parseJsSource(text: String) throws -> (sources: [BookSource], invalid: [String]) {
        do {
            let source = try JsSourceConfig.extract(text)
            return (sources: [source], invalid: [])
        } catch {
            let message = (error as? LegadoError)?.userMessage ?? error.localizedDescription
            throw SourceImportError.invalidJSON("JS 单文件书源解析失败：\(message)")
        }
    }

    /// 将导入的书源与现有列表合并：同 URL 覆盖（内容相同则跳过），返回需写入的列表与统计。
    static func merge(imported: [BookSource], existing: [BookSource], invalid: [String] = []) -> (toSave: [BookSource], result: SourceImportResult) {
        var existingByURL: [String: BookSource] = [:]
        for source in existing { existingByURL[source.bookSourceUrl] = source }

        var toSave: [BookSource] = []
        var result = SourceImportResult()
        result.invalid = invalid
        var seen = Set<String>()

        for raw in imported {
            var source = raw
            source.bookSourceUrl = source.bookSourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !source.bookSourceUrl.isEmpty else {
                result.invalid.append("书源 URL 为空")
                continue
            }
            guard seen.insert(source.bookSourceUrl).inserted else {
                result.skipped += 1
                continue
            }
            if let old = existingByURL[source.bookSourceUrl] {
                if old == source {
                    result.skipped += 1
                } else {
                    // 保留原有排序权重与启用状态之外的字段以导入内容为准
                    if source.customOrder == 0 { source.customOrder = old.customOrder }
                    toSave.append(source)
                    result.updated += 1
                }
            } else {
                toSave.append(source)
                result.added += 1
            }
        }
        return (toSave, result)
    }

    /// 导出为 JSON 数组（格式化、不转义斜杠）。
    static func export(_ sources: [BookSource]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]
        return try encoder.encode(sources)
    }

    static func exportText(_ sources: [BookSource]) throws -> String {
        String(decoding: try export(sources), as: UTF8.self)
    }
}
