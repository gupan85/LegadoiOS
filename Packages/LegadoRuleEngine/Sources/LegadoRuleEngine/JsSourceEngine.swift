import Foundation
import LegadoCore
import LegadoNetwork

/// JS 单文件书源调用结果（对齐 Android `JsSourceEngine.OptionalCallResult`）。
public struct JsSourceCallResult: Sendable, Equatable {
    public var exists: Bool
    public var value: String?

    public init(exists: Bool, value: String?) {
        self.exists = exists
        self.value = value
    }
}

/// 批量正文上下文（对齐 Android `BatchContentContext`）：`getContentBatch` 期间由 `java.cacheContent` 回存。
/// 章节身份以 `index` 为准；也接受章节对象（JSON）或唯一命中的 url 字符串。状态全部在锁内访问。
public final class BatchContentContext: @unchecked Sendable {
    public let source: BookSource
    public let book: Book
    public let chapters: [BookChapter]
    private let lock = NSLock()
    private var saved: [Int: String] = [:]
    private var closed = false
    private var saveOrder: [Int] = []

    public init(source: BookSource, book: Book, chapters: [BookChapter]) {
        self.source = source
        self.book = book
        self.chapters = chapters
    }

    public var baseUrl: String {
        book.tocUrl.isEmpty ? source.bookSourceUrl : book.tocUrl
    }

    /// 回存单章正文；成功返回 true。章节标识支持：章节对象 JSON（含 index/url）、url 字符串（仅唯一命中）。
    @discardableResult
    public func save(identifier: String, content: String) -> Bool {
        guard let chapter = resolveChapter(identifier) else { return false }
        let processed = applyContentReplace(chapter: chapter, content: content)
        lock.withLock {
            guard !closed else { return }
            if saved[chapter.index] == nil { saveOrder.append(chapter.index) }
            saved[chapter.index] = processed
        }
        return lock.withLock { !closed }
    }

    public func savedContent(forIndex index: Int) -> String? {
        lock.withLock { saved[index] }
    }

    public var savedCount: Int { lock.withLock { saved.count } }

    /// 未回存的章节（保持原顺序）。
    public func missingChapters() -> [BookChapter] {
        let done = lock.withLock { Set(saved.keys) }
        return chapters.filter { !done.contains($0.index) }
    }

    public func close() {
        lock.withLock { closed = true }
    }

    /// 供 JS `java.getBatchContext()` 使用的 JSON 对象。
    public func jsonString() -> String {
        let object: [String: Any] = [
            "book": AnalyzeRule.bookDictionary(book),
            "chapters": chapters.map { AnalyzeRule.chapterDictionary($0) },
            "savedCount": savedCount
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: object), let text = String(data: data, encoding: .utf8) else { return "" }
        return text
    }

    private func resolveChapter(_ identifier: String) -> BookChapter? {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let index = ReviewRuleParser.parseInt(object["index"]) {
                return chapters.first { $0.index == index }
            }
            if let url = object["url"] as? String {
                return resolveByUrl(url)
            }
            return nil
        }
        // 纯数字不做识别（避免下标与 index 混淆，对齐 Android 注释）
        return resolveByUrl(trimmed)
    }

    private func resolveByUrl(_ raw: String) -> BookChapter? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let absolute = AnalyzeUrl.resolve(trimmed, baseUrl: baseUrl)
        let matches = chapters.filter { chapter in
            chapter.url == trimmed
                || AnalyzeUrl.resolve(chapter.url, baseUrl: baseUrl) == absolute
                || chapter.url == absolute
        }
        let unique = Dictionary(grouping: matches, by: \.index).values.compactMap(\.first)
        return unique.count == 1 ? unique[0] : nil
    }

    /// 对齐 Android：批量回传正文套用书源 `replaceRegex`。
    private func applyContentReplace(chapter: BookChapter, content: String) -> String {
        guard let replaceRegex = source.ruleContent?.replaceRegex, !replaceRegex.isEmpty else { return content }
        let runtime = JSRuntime(
            http: _NoopHTTP.shared, source: source,
            variables: JSVariableStore(), cacheStore: JSVariableStore(), logs: JSLogCollector(limit: 1)
        )
        let rule = AnalyzeRule(
            source: source, book: book, chapter: chapter, baseUrl: chapter.url,
            jsRuntime: runtime, variables: runtime.variables
        )
        let lines = content.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n")
        return rule.getString(replaceRegex, content: lines)
    }
}

/// 批量回存内部替换规则用（不发网络请求）。
private struct _NoopHTTP: HTTPClient {
    static let shared = _NoopHTTP()
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        throw LegadoError.network("批量回存不应发起网络请求")
    }
}

/// JS 单文件书源执行器（对齐 Android `JsSourceEngine`）：
/// 每次函数调用**新建 scope**（并发隔离）：绑定 `java / source / sourceApi / baseUrl / cookie / cache` + 本次参数
/// → 先求值主脚本 `mainJs` 定义函数 → 再求值调用表达式（如 `search(key, page)`）。
public final class JsSourceEngine: @unchecked Sendable {
    public let source: BookSource
    public let context: RuleEngineContext
    public let timeout: TimeInterval

    public init(source: BookSource, context: RuleEngineContext, timeout: TimeInterval = 30) {
        self.source = source
        self.context = context
        self.timeout = timeout
    }

    /// 调用顶层函数；函数缺失或 mainJs 为空抛出明确错误。
    public func callFunction(_ name: String, args: [(String, Any)] = []) throws -> String? {
        let result = try callOptionalFunction(name, args: args)
        guard result.exists else {
            throw LegadoError.rule("JS源缺少函数 \(name)")
        }
        return result.value
    }

    /// 调用可选顶层函数：函数缺失返回 `exists=false`（不抛错）。
    public func callOptionalFunction(_ name: String, args: [(String, Any)] = []) throws -> JsSourceCallResult {
        let runtime = try makeRuntime()
        let bindings = makeBindings(args: args)
        let mainJs = (source.mainJs ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !mainJs.isEmpty else {
            throw LegadoError.rule("mainJs 为空，不是 JS 单文件书源")
        }
        _ = try runtime.evaluateNormalized(mainJs, bindings: bindings, timeout: timeout)
        let existsExpr = "(function(){ try { return typeof \(name) === 'function' ? 'true' : 'false'; } catch (e) { return 'false'; } })()"
        let exists = (try runtime.evaluateNormalized(existsExpr, bindings: bindings, timeout: 5)) == "true"
        guard exists else { return JsSourceCallResult(exists: false, value: nil) }
        let argNames = args.map(\.0).joined(separator: ", ")
        let callExpr = "\(name)(\(argNames))"
        let value = try runtime.evaluateNormalized(callExpr, bindings: bindings, timeout: timeout)
        return JsSourceCallResult(exists: true, value: value)
    }

    /// 批量正文：仅 `getContentBatch` 调用期间挂载批量上下文（`java.cacheContent` 回存、`java.getBatchContext` 读取）。
    public func callContentBatch(_ batchContext: BatchContentContext, args: [(String, Any)] = []) throws -> JsSourceCallResult {
        let runtime = try makeRuntime()
        runtime.setBatchContext(
            cacheContent: { chapter, content in batchContext.save(identifier: chapter, content: content) },
            provider: { batchContext.jsonString() }
        )
        defer { runtime.setBatchContext(cacheContent: nil, provider: nil) }
        let bindings = makeBindings(args: args)
        let mainJs = (source.mainJs ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !mainJs.isEmpty else { throw LegadoError.rule("mainJs 为空，不是 JS 单文件书源") }
        _ = try runtime.evaluateNormalized(mainJs, bindings: bindings, timeout: timeout)
        let existsExpr = "(function(){ try { return typeof getContentBatch === 'function' ? 'true' : 'false'; } catch (e) { return 'false'; } })()"
        let exists = (try runtime.evaluateNormalized(existsExpr, bindings: bindings, timeout: 5)) == "true"
        guard exists else { return JsSourceCallResult(exists: false, value: nil) }
        let argNames = args.map(\.0).joined(separator: ", ")
        let value = try runtime.evaluateNormalized("getContentBatch(\(argNames))", bindings: bindings, timeout: timeout)
        return JsSourceCallResult(exists: true, value: value)
    }

    // MARK: - Scope

    private func makeRuntime() throws -> JSRuntime {
        let runtime = JSRuntime(
            http: context.http,
            source: source,
            variables: context.variableStore(for: source),
            cacheStore: context.cacheStore,
            logs: context.logs,
            baseUrlProvider: { [source] in source.bookSourceUrl }
        )
        if let jsLib = source.jsLib, !jsLib.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = try? runtime.evaluateNormalized(jsLib, bindings: [:], timeout: 10)
        }
        return runtime
    }

    private func makeBindings(args: [(String, Any)]) -> [String: Any] {
        var bindings: [String: Any] = [:]
        let sourceDict = AnalyzeRule.sourceDictionary(source)
        bindings["source"] = sourceDict
        bindings["sourceApi"] = sourceDict
        bindings["baseUrl"] = source.bookSourceUrl
        for (key, value) in args {
            bindings[key] = value
        }
        // `java` / `cookie` / `cache` 由 prelude 提供，不在此覆盖。
        bindings.removeValue(forKey: "java")
        bindings.removeValue(forKey: "cookie")
        bindings.removeValue(forKey: "cache")
        return bindings
    }
}
