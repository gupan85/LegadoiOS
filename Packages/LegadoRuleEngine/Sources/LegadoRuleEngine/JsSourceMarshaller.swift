import Foundation
import LegadoCore

/// JS 单文件书源返回值编解码（对齐 Android `JsSourceMarshaller`）。
public enum JsSourceMarshaller {

    /// 校验书籍 type 位掩码：0 或含非法位返回 nil。
    public static func validateBookType(_ raw: Int) -> Int? {
        // Android BookType.allBookType = 0x3F（文本/音频/漫画/视频/文件/图片）；iOS SourceType 0–4
        guard raw > 0, raw <= 0x1F else { return nil }
        return raw
    }

    private static func resolveType(_ object: [String: Any], source: BookSource) -> Int {
        if let raw = object["type"], let value = ReviewRuleParser.parseInt(raw) {
            if let valid = validateBookType(value) { return valid }
        }
        return source.bookSourceType.rawValue
    }

    /// 解析 `search` / `explore` 返回值（JSON 数组）。非数组抛出明确错误。
    public static func parseSearchBooks(_ json: String?, source: BookSource) throws -> [SearchBook] {
        guard let json, !json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        guard let data = json.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) as? [Any] else {
            throw LegadoError.parse("search/explore 返回值不是数组")
        }
        var result: [SearchBook] = []
        for element in array {
            guard let object = element as? [String: Any] else { continue }
            let name = (object["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let bookUrl = (object["bookUrl"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !bookUrl.isEmpty else { continue }
            let author = object["author"] as? String ?? ""
            let type = resolveType(object, source: source)
            _ = type
            result.append(SearchBook(
                bookUrl: bookUrl,
                origin: source.bookSourceUrl,
                originName: source.bookSourceName,
                name: name,
                author: author,
                kind: object["kind"] as? String,
                intro: object["intro"] as? String,
                coverUrl: object["coverUrl"] as? String,
                lastChapter: object["lastChapter"] as? String,
                updateTime: object["updateTime"] as? String,
                wordCount: object["wordCount"] as? String
            ))
        }
        return result
    }

    /// 合并 `getBookInfo` 返回值到书籍（字段覆盖规则对齐 Android）。
    public static func mergeBookInfo(_ book: inout Book, json: String?, source: BookSource, canReName: Bool) throws {
        guard let json, !json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LegadoError.parse("getBookInfo 返回值不是对象")
        }
        func string(_ key: String) -> String? {
            guard let raw = object[key], !(raw is NSNull) else { return nil }
            if let s = raw as? String { return s }
            if let n = raw as? NSNumber { return n.stringValue }
            return nil
        }
        if let name = string("name"), canReName { book.name = name }
        if let author = string("author"), canReName || book.author.isEmpty { book.author = author }
        if let intro = string("intro") { book.intro = intro }
        if let coverUrl = string("coverUrl") { book.coverUrl = coverUrl }
        if let kind = string("kind") { book.kind = kind }
        if let wordCount = string("wordCount") { book.wordCount = wordCount }
        if let latest = string("latestChapterTitle") { book.latestChapterTitle = latest }
        if let tocUrl = string("tocUrl") { book.tocUrl = tocUrl }
        if let raw = object["downloadUrls"] {
            if let list = raw as? [Any] {
                let urls = list.compactMap { $0 as? String }
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty && !$0.lowercased().hasPrefix("javascript") }
                    .map { AnalyzeUrl.resolve($0, baseUrl: book.bookUrl) }
                var seen = Set<String>()
                book.downloadUrls = urls.filter { !$0.isEmpty && seen.insert($0).inserted }
            }
        }
        if let raw = object["variable"] {
            if let dict = raw as? [String: Any] {
                if let data = try? JSONSerialization.data(withJSONObject: dict), let text = String(data: data, encoding: .utf8) {
                    book.variable = text
                }
            } else if let text = raw as? String, (try? JSONSerialization.jsonObject(with: Data(text.utf8))) != nil {
                book.variable = text
            }
        }
        if let raw = object["type"], let value = ReviewRuleParser.parseInt(raw), let valid = validateBookType(value) {
            book.type = valid
        }
        _ = source
    }

    /// 解析 `getChapters` 返回值（JSON 数组），过滤缺失 title/url 的条目，补全绝对 URL / index / baseUrl。
    public static func parseChapters(_ json: String?, book: Book, source: BookSource) throws -> [BookChapter] {
        guard let json, !json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        guard let data = json.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) as? [Any] else {
            throw LegadoError.parse("getChapters 返回值不是数组")
        }
        var chapters: [BookChapter] = []
        for element in array {
            guard let object = element as? [String: Any] else { continue }
            let title = (object["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let rawUrl = (object["url"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, !rawUrl.isEmpty else { continue }
            var isVolume = object["isVolume"] as? Bool ?? false
            var isVip = object["isVip"] as? Bool ?? false
            var isPay = object["isPay"] as? Bool ?? false
            if let v = object["isVolume"] as? NSNumber { isVolume = v.boolValue }
            if let v = object["isVip"] as? NSNumber { isVip = v.boolValue }
            if let v = object["isPay"] as? NSNumber { isPay = v.boolValue }
            var url = rawUrl
            if !(isVolume && url == title) {
                url = AnalyzeUrl.resolve(url, baseUrl: book.tocUrl.isEmpty ? book.bookUrl : book.tocUrl)
            }
            let chapter = BookChapter(
                bookUrl: book.bookUrl, index: chapters.count, title: title, url: url,
                baseUrl: book.tocUrl.isEmpty ? source.bookSourceUrl : book.tocUrl,
                isVip: isVip, isPay: isPay, isVolume: isVolume,
                wordCount: ReviewRuleParser.parseInt(object["wordCount"])
            )
            chapters.append(chapter)
        }
        return chapters
    }

    /// 归一化 JS 章节数组（供 `getContentBatch` 参数与 `getBatchContext` 使用）。
    public static func chapterDictionaries(_ chapters: [BookChapter]) -> [[String: Any]] {
        chapters.map { chapter in
            var dict = AnalyzeRule.chapterDictionary(chapter)
            dict["isVolume"] = chapter.isVolume
            dict["isVip"] = chapter.isVip
            dict["isPay"] = chapter.isPay
            return dict
        }
    }
}
