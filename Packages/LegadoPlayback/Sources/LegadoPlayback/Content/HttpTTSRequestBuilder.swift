import Foundation
import LegadoCore
import LegadoNetwork
import LegadoRuleEngine

/// HTTP TTS 请求构建错误。
public enum HttpTTSRequestError: Error, LocalizedError, Equatable {
    case emptyURL
    case invalidURL(String)
    case templateFailed(String)
    case loginRequired

    public var errorDescription: String? {
        switch self {
        case .emptyURL: return "HTTP TTS 地址为空"
        case .invalidURL(let value): return "HTTP TTS 地址无效：\(value)"
        case .templateFailed(let message): return "HTTP TTS 模板执行失败：\(message)"
        case .loginRequired: return "HTTP TTS 引擎需要登录信息"
        }
    }
}

/// HTTP TTS 登录态：登录信息（模板里 `source.getLoginInfoMap()` 可读到）与附加登录头。
public struct HttpTTSLoginState: Sendable, Equatable {
    public var loginInfoJSON: String
    public var loginHeaderJSON: String

    public init(loginInfoJSON: String = "", loginHeaderJSON: String = "") {
        self.loginInfoJSON = loginInfoJSON
        self.loginHeaderJSON = loginHeaderJSON
    }
}

/// HTTP TTS 请求构建器：对齐 Android `AnalyzeUrl(httpTts.url, speakText, speakSpeed, source = httpTts)`。
/// - 支持 `{{expr}}` 模板（`speakText` / `speakSpeed` / `java.*` / `source.getLoginInfoMap()` 等）。
/// - 支持 `@js:` / `<js></js>` 顶层改写与 `,{ "method": ..., "body": ..., "headers": ... }` 选项。
/// - 支持引擎 `header` / `headerMap` / `loginHeader` 静态请求头合并。
public enum HttpTTSRequestBuilder {

    /// 便捷入口：用给定 HTTP 客户端创建一次性 JS 运行时并构建请求。
    public static func makeRequest(
        engine: HttpTTS,
        speakText: String,
        speakSpeed: Int,
        loginState: HttpTTSLoginState? = nil,
        http: HTTPClient
    ) throws -> HTTPRequest {
        let runtime = JSRuntime(http: http)
        let effectiveState = loginState ?? defaultLoginState(for: engine)
        return try makeRequest(
            engine: engine, speakText: speakText, speakSpeed: speakSpeed,
            loginState: effectiveState, runtime: runtime
        )
    }

    /// 使用外部传入的 JS 运行时（可复用预编译的 jsLib 与函数定义）。
    public static func makeRequest(
        engine: HttpTTS,
        speakText: String,
        speakSpeed: Int,
        loginState: HttpTTSLoginState,
        runtime: JSRuntime
    ) throws -> HTTPRequest {
        let rawURL = engine.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawURL.isEmpty else { throw HttpTTSRequestError.emptyURL }

        let sourceKey = "httpTts:\(engine.id)"
        let infoJSON = loginState.loginInfoJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (engine.loginInfo ?? "") : loginState.loginInfoJSON
        let headerJSON = loginState.loginHeaderJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (engine.loginHeader ?? "") : loginState.loginHeaderJSON
        // 写入 JS 变量存储，供 source.getLoginInfo()/getLoginHeader() 与模板读取。
        if runtime.variables.get("loginInfo:\(sourceKey)").isEmpty, !infoJSON.isEmpty {
            runtime.variables.put("loginInfo:\(sourceKey)", infoJSON)
        }
        if runtime.variables.get("loginHeader:\(sourceKey)").isEmpty, !headerJSON.isEmpty {
            runtime.variables.put("loginHeader:\(sourceKey)", headerJSON)
        }

        // 在 JS 侧构造纯 JS source 对象（NSDictionary 桥接对象无法安全挂载自定义方法）。
        let sourceScript = """
        var source = {
          bookSourceUrl: \(Self.jsQuote(sourceKey)),
          getLoginInfo: function () { return \(Self.jsQuote(infoJSON)); },
          getLoginHeader: function () { return \(Self.jsQuote(headerJSON)); },
          getLoginInfoMap: function () {
            try { return JSON.parse(this.getLoginInfo() || '{}') || {}; } catch (e) { return {}; }
          },
          getHeaderMap: function () {
            try { return JSON.parse(this.getLoginHeader() || '{}') || {}; } catch (e) { return {}; }
          },
          getKey: function () { return this.bookSourceUrl; }
        };
        """
        _ = try? runtime.evaluate(sourceScript)
        let bindings: [String: Any] = [
            "speakText": speakText,
            "speakSpeed": speakSpeed
        ]
        if let jsLib = engine.jsLib?.trimmingCharacters(in: .whitespacesAndNewlines), !jsLib.isEmpty {
            _ = try? runtime.evaluate(jsLib, bindings: bindings)
        }
        // 把当前 speakText/speakSpeed 写入 JS 全局作用域，供后续 @js:/{{}} 求值读取。
        _ = try? runtime.evaluate("1", bindings: bindings)

        let result: AnalyzeUrlResult
        do {
            result = try AnalyzeUrl.build(raw: rawURL, baseUrl: nil, source: nil, page: nil) { expression in
                let value = runtime.evaluateSync(expression, bindings: bindings)
                return jsString(value)
            }
        } catch {
            throw HttpTTSRequestError.templateFailed(error.localizedDescription)
        }

        var headers: [String: String] = [:]
        if let headerText = engine.header?.trimmingCharacters(in: .whitespacesAndNewlines), !headerText.isEmpty {
            headers.merge(parseHeaderJSON(headerText)) { _, new in new }
        }
        if let headerMap = engine.headerMap, !headerMap.isEmpty {
            headers.merge(headerMap) { _, new in new }
        }
        if !headerJSON.isEmpty {
            headers.merge(parseHeaderJSON(headerJSON)) { _, new in new }
        }
        // 选项 headers 优先级最高（对齐 AnalyzeUrl.build 对 source.header 与 option headers 的合并顺序）。
        headers.merge(result.headers) { _, new in new }

        return HTTPRequest(
            url: result.url,
            method: result.method,
            headers: headers,
            body: result.body,
            timeout: max(result.timeout, 30),
            followRedirects: result.followRedirects
        )
    }

    /// JSON 字符串字面量转义（安全嵌入 JS 脚本）。
    static func jsQuote(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value], options: []),
              let text = String(data: data, encoding: .utf8) else { return "\"\"" }
        // 去掉数组包裹的方括号
        return String(text.dropFirst().dropLast())
    }

    public static func defaultLoginState(for engine: HttpTTS) -> HttpTTSLoginState {
        HttpTTSLoginState(
            loginInfoJSON: engine.loginInfo ?? "",
            loginHeaderJSON: engine.loginHeader ?? ""
        )
    }

    /// 解析 Header JSON 字符串（对象或 `Key: Value` 文本）；解析失败返回空字典。
    public static func parseHeaderJSON(_ text: String) -> [String: String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [:] }
        if let data = trimmed.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            var result: [String: String] = [:]
            for (key, value) in object {
                if let s = value as? String { result[key] = s }
                else if let n = value as? NSNumber { result[key] = n.stringValue }
                else { result[key] = String(describing: value) }
            }
            return result
        }
        return [:]
    }

    static func jsString(_ value: Any?) -> String {
        switch value {
        case nil:
            return ""
        case let string as String:
            return string
        case let number as NSNumber:
            return number.stringValue
        case let bool as Bool:
            return bool ? "true" : "false"
        case let int as Int:
            return String(int)
        case let double as Double:
            if double.rounded() == double { return String(Int(double)) }
            return String(double)
        default:
            return String(describing: value!)
        }
    }
}
