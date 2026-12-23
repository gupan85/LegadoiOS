import Foundation
import LegadoNetwork
import LegadoRuleEngine

public enum ExportFormat: String, CaseIterable, Sendable, Codable, Identifiable, Hashable {
    case txt
    case epub

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .txt: return "TXT"
        case .epub: return "EPUB"
        }
    }

    public var fileExtension: String { rawValue }
}

/// 导出编码（TXT 生效；EPUB 内部固定 UTF-8）。
public enum ExportEncoding: String, CaseIterable, Sendable, Codable, Identifiable, Hashable {
    case utf8
    case utf16
    case gb18030

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .utf8: return "UTF-8"
        case .utf16: return "UTF-16LE（带 BOM）"
        case .gb18030: return "GB18030"
        }
    }

    public func encode(_ text: String) -> Data {
        switch self {
        case .utf8:
            return Data(text.utf8)
        case .utf16:
            var data = Data([0xFF, 0xFE])
            data.append(text.data(using: .utf16LittleEndian) ?? Data(text.utf8))
            return data
        case .gb18030:
            let cfEncoding = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            let nsEncoding = CFStringConvertEncodingToNSStringEncoding(cfEncoding)
            return text.data(using: String.Encoding(rawValue: nsEncoding), allowLossyConversion: true) ?? Data(text.utf8)
        }
    }
}

/// 导出选项。
public struct ExportOptions: Sendable, Equatable {
    public var format: ExportFormat
    public var encoding: ExportEncoding
    /// 是否在正文前输出章节标题（TXT 输出标题行；EPUB 输出 `<h2>`）。
    public var includeChapterTitle: Bool
    /// EPUB 是否打包章节图片。
    public var includeImages: Bool
    /// 单卷字节上限（UTF-8 估算）；0 表示不按体积分卷。
    public var splitVolumeBytes: Int64
    /// 每卷章节数；0 表示不按章数分卷。
    public var chaptersPerVolume: Int
    /// 自定义文件名 JS 模板（可用 `name` / `author` / `{{expr}}`）。
    public var fileNameTemplate: String
    /// 导出前净化（去广告行/零宽字符/压缩空行）。
    public var sanitize: Bool
    /// 并发拉取章节数（1–4）。
    public var maxWorkers: Int

    public init(
        format: ExportFormat = .txt, encoding: ExportEncoding = .utf8,
        includeChapterTitle: Bool = true, includeImages: Bool = true,
        splitVolumeBytes: Int64 = 0, chaptersPerVolume: Int = 0,
        fileNameTemplate: String = "{{name}}-{{author}}", sanitize: Bool = true, maxWorkers: Int = 2
    ) {
        self.format = format
        self.encoding = encoding
        self.includeChapterTitle = includeChapterTitle
        self.includeImages = includeImages
        self.splitVolumeBytes = max(0, splitVolumeBytes)
        self.chaptersPerVolume = max(0, chaptersPerVolume)
        self.fileNameTemplate = fileNameTemplate
        self.sanitize = sanitize
        self.maxWorkers = max(1, min(maxWorkers, 4))
    }
}

public struct ExportImage: Sendable, Equatable, Hashable {
    public var name: String
    public var data: Data
    public var mimeType: String

    public init(name: String, data: Data, mimeType: String = "image/jpeg") {
        self.name = name
        self.data = data
        self.mimeType = mimeType
    }
}

/// 待导出章节（已获取正文；正文为纯文本）。
public struct ExportChapter: Sendable, Equatable {
    public var index: Int
    public var title: String
    public var content: String
    public var images: [ExportImage]

    public init(index: Int, title: String, content: String, images: [ExportImage] = []) {
        self.index = index
        self.title = title
        self.content = content
        self.images = images
    }
}

public struct ExportedFile: Sendable, Equatable {
    public var name: String
    public var data: Data
    public var chapterIndices: [Int]

    public init(name: String, data: Data, chapterIndices: [Int] = []) {
        self.name = name
        self.data = data
        self.chapterIndices = chapterIndices
    }
}

public struct ExportFailure: Sendable, Equatable {
    public var chapterIndex: Int
    public var title: String
    public var message: String

    public init(chapterIndex: Int, title: String, message: String) {
        self.chapterIndex = chapterIndex
        self.title = title
        self.message = message
    }
}

public struct ExportProgress: Sendable, Equatable {
    public var completed: Int
    public var total: Int
    public var currentTitle: String
    public var phase: String
    public var finished: Bool

    public init(completed: Int = 0, total: Int = 0, currentTitle: String = "", phase: String = "", finished: Bool = false) {
        self.completed = completed
        self.total = total
        self.currentTitle = currentTitle
        self.phase = phase
        self.finished = finished
    }

    public var fraction: Double { total > 0 ? Double(completed) / Double(total) : 0 }
}

public struct ExportResult: Sendable, Equatable {
    public var bookName: String
    public var format: ExportFormat
    public var files: [ExportedFile]
    public var totalChapters: Int
    public var exportedChapters: Int
    public var failures: [ExportFailure]
    public var totalBytes: Int
}

/// 导出前净化：去零宽字符、常见盗版站广告行/纯 URL 行、压缩空行与行尾空白。
public enum ExportContentSanitizer {
    private static let adPatterns: [String] = [
        "(?i)^\\s*(?:https?://|www\\.)\\S+\\s*$",
        "^\\s*(?:请收藏本站|记住本站|本站地址|最新章节请|本章未完|点击下一页|手机用户请|一秒记住|天才一秒|笔趣阁|看书阁|飘天文学|顶点小说).*$",
        "^\\s*[\\-—=_*·.]{5,}\\s*$"
    ]

    private static let compiled: [NSRegularExpression] = adPatterns.compactMap { try? NSRegularExpression(pattern: $0) }

    public static func sanitize(_ text: String) -> String {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let stripped = normalized
            .replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\u{200C}", with: "")
            .replacingOccurrences(of: "\u{200D}", with: "")
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
        var lines: [String] = []
        for rawLine in stripped.components(separatedBy: "\n") {
            let line = rawLine.replacingOccurrences(of: "[ \\t]+$", with: "", options: .regularExpression)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let range = NSRange(location: 0, length: (trimmed as NSString).length)
            if compiled.contains(where: { $0.firstMatch(in: trimmed, options: [], range: range) != nil }) { continue }
            lines.append(line)
        }
        // 压缩连续空行（最多保留一个空行）
        var output: [String] = []
        var blankRun = 0
        for line in lines {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                blankRun += 1
                if blankRun > 1 { continue }
            } else {
                blankRun = 0
            }
            output.append(line)
        }
        let result = output.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return result
    }
}

private struct OfflineHTTPClient: HTTPClient {
    struct OfflineError: Error {}
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        throw OfflineError()
    }
}

/// 导出文件名：支持 JS 模板（`name` / `author` 绑定与 `{{expr}}` 插值），并净化非法字符。
public enum ExportFileName {

    public static func render(template: String, name: String, author: String) -> String {
        let trimmed = template.trimmingCharacters(in: .whitespacesAndNewlines)
        let defaultTemplate = "{{name}}-{{author}}"
        let effective = trimmed.isEmpty ? defaultTemplate : trimmed
        var output: String
        if effective.contains("{{") {
            output = interpolate(effective, name: name, author: author)
        } else if containsJSExpression(effective) {
            let runtime = JSRuntime(http: OfflineHTTPClient())
            if let value = try? runtime.evaluate(effective, bindings: ["name": name, "author": author, "bookName": name, "bookAuthor": author], timeout: 2),
               let text = stringValue(value), !text.isEmpty {
                output = text
            } else {
                output = replaceLiteralTokens(effective, name: name, author: author)
            }
        } else {
            output = replaceLiteralTokens(effective, name: name, author: author)
        }
        output = sanitize(output)
        if output.isEmpty { output = sanitize("\(name)-\(author)") }
        if output.isEmpty { output = "export" }
        return output
    }

    private static func interpolate(_ template: String, name: String, author: String) -> String {
        let runtime = JSRuntime(http: OfflineHTTPClient())
        guard let regex = try? NSRegularExpression(pattern: "\\{\\{(.*?)\\}\\}") else {
            return replaceLiteralTokens(template, name: name, author: author)
        }
        let ns = template as NSString
        let matches = regex.matches(in: template, options: [], range: NSRange(location: 0, length: ns.length))
        var result = template
        for match in matches.reversed() {
            let expression = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
            var replacement = ""
            if let value = try? runtime.evaluate(expression, bindings: ["name": name, "author": author, "bookName": name, "bookAuthor": author], timeout: 2),
               let text = stringValue(value) {
                replacement = text
            }
            if let range = Range(match.range, in: result) {
                result.replaceSubrange(range, with: replacement)
            }
        }
        return replaceLiteralTokens(result, name: name, author: author)
    }

    private static func replaceLiteralTokens(_ text: String, name: String, author: String) -> String {
        text.replacingOccurrences(of: "{name}", with: name)
            .replacingOccurrences(of: "{author}", with: author)
    }

    private static func containsJSExpression(_ text: String) -> Bool {
        let markers = ["+", "?", "(", ")", "'", "\"", "`", ".slice", ".replace", ".trim", "name", "author"]
        if text.hasPrefix("name") || text.hasPrefix("author") { return true }
        return markers.contains { text.contains($0) && $0 != "name" && $0 != "author" }
    }

    private static func stringValue(_ value: Any?) -> String? {
        switch value {
        case let text as String: return text
        case let number as NSNumber: return number.stringValue
        case let int as Int: return String(int)
        case let double as Double: return String(double)
        default: return nil
        }
    }

    /// 去掉路径分隔符与非法字符，限制长度 120。
    public static func sanitize(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t").union(.controlCharacters)
        var cleaned = raw.components(separatedBy: invalid).joined(separator: "_")
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        while cleaned.hasSuffix(".") || cleaned.hasSuffix(" ") { cleaned.removeLast() }
        if cleaned.count > 120 { cleaned = String(cleaned.prefix(120)) }
        return cleaned
    }
}
