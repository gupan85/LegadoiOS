import Foundation
import LegadoCore
import LegadoNetwork

/// JS 单文件书源配置提取与校验（对齐 Android `JsSourceConfig`）。
///
/// 书源脚本顶层声明 `config`（兼容旧版 `source`）对象描述书源元数据；
/// 本工具在独立 JS 运行时中执行脚本、读取配置对象、剥离规则字段、校验必备函数，
/// 输出可直接保存的 `BookSource`（`mainJs` 为原始脚本）。
public enum JsSourceConfig {

    public static let requiredFunctions = ["search", "getChapters", "getContent"]
    public static let maxContentBatchSize = 256

    private static let strippedKeys = [
        "mainJs", "ruleSearch", "ruleExplore", "ruleBookInfo", "ruleToc", "ruleContent", "ruleReview"
    ]

    /// 从 JS 脚本提取书源配置。校验失败抛出带中文说明的 `LegadoError.rule`。
    public static func extract(_ text: String, timeout: TimeInterval = 20) throws -> BookSource {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LegadoError.rule("JS 源脚本为空") }
        let runtime = JSRuntime(
            http: _ConfigNoopHTTP(), source: nil, variables: JSVariableStore(),
            cacheStore: JSVariableStore(), logs: JSLogCollector(limit: 50)
        )
        do {
            _ = try runtime.evaluateNormalized(trimmed, bindings: [:], timeout: timeout)
        } catch {
            let message = (error as? LegadoError)?.userMessage ?? error.localizedDescription
            throw LegadoError.rule("JS源脚本执行失败: \(message)")
        }

        func propertyType(_ name: String) -> String {
            let expr = "(function(){ try { return typeof \(name); } catch (e) { return 'undefined'; } })()"
            return (try? runtime.evaluateNormalized(expr, bindings: [:], timeout: 5)) ?? "undefined"
        }

        // 选择 config / 旧版 source
        let hasConfig = propertyType("config") != "undefined"
        let hasLegacy = propertyType("source") != "undefined"
        let configCompleteExpr = """
        (function(){
          try {
            if (typeof config === 'undefined' || !config) return 'false';
            return (String(config.bookSourceUrl || '').trim() !== '' && String(config.bookSourceName || '').trim() !== '') ? 'true' : 'false';
          } catch (e) { return 'false'; }
        })()
        """
        let configComplete = ((try? runtime.evaluateNormalized(configCompleteExpr, bindings: [:], timeout: 5)) ?? "false") == "true"
        let configName: String
        if hasConfig && (!hasLegacy || configComplete) {
            configName = "config"
        } else if hasLegacy {
            configName = "source"
        } else {
            throw LegadoError.rule("JS源缺少顶层 config 配置对象（兼容旧版 source）")
        }

        let jsonExpr = "(function(){ try { return JSON.stringify(\(configName)); } catch (e) { return ''; } })()"
        guard let configJSON = try runtime.evaluateNormalized(jsonExpr, bindings: [:], timeout: 10),
              !configJSON.isEmpty,
              let data = configJSON.data(using: .utf8),
              var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LegadoError.rule("\(configName) 配置对象无法解析为 JSON 对象")
        }

        // maxBatchSize 校验
        var maxBatchSize: Int?
        if let raw = object["maxBatchSize"], !(raw is NSNull) {
            guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue == number.doubleValue.rounded() else {
                throw LegadoError.rule("\(configName).maxBatchSize 必须是整数")
            }
            let value = number.intValue
            guard value > 1 else {
                throw LegadoError.rule("\(configName).maxBatchSize 必须大于1，不启用批量时删除该字段")
            }
            maxBatchSize = min(value, maxContentBatchSize)
        }

        for key in strippedKeys { object.removeValue(forKey: key) }

        // exploreUrl 归一化：数组 → JSON 字符串（每项必须有 title）
        if let rawExplore = object["exploreUrl"] {
            if let array = rawExplore as? [Any] {
                if array.isEmpty {
                    object.removeValue(forKey: "exploreUrl")
                } else {
                    for (index, item) in array.enumerated() {
                        let title = (item as? [String: Any])?["title"] as? String
                        if (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            throw LegadoError.rule("exploreUrl 第 \(index + 1) 项缺少 title")
                        }
                    }
                    if let data = try? JSONSerialization.data(withJSONObject: array), let text = String(data: data, encoding: .utf8) {
                        object["exploreUrl"] = text
                    }
                }
            }
        }

        // loginUi 归一化：数组 → JSON 字符串（每项必须有 name）；空数组/"[]" 移除
        if let rawLoginUi = object["loginUi"] {
            if let string = rawLoginUi as? String {
                if string.filter({ !$0.isWhitespace }) == "[]" { object.removeValue(forKey: "loginUi") }
            } else if let array = rawLoginUi as? [Any] {
                if array.isEmpty {
                    object.removeValue(forKey: "loginUi")
                } else {
                    for (index, item) in array.enumerated() {
                        let name = (item as? [String: Any])?["name"] as? String
                        if (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            throw LegadoError.rule("loginUi 第 \(index + 1) 项缺少 name")
                        }
                    }
                    if let data = try? JSONSerialization.data(withJSONObject: array), let text = String(data: data, encoding: .utf8) {
                        object["loginUi"] = text
                    }
                }
            }
        }

        // 解码为 BookSource（宽容解码：缺失字段用默认值）
        guard let normalized = try? JSONSerialization.data(withJSONObject: object) else {
            throw LegadoError.rule("\(configName) 配置对象无法序列化")
        }
        var source: BookSource
        do {
            source = try JSONDecoder().decode(BookSource.self, from: normalized)
        } catch {
            throw LegadoError.rule("\(configName) 配置对象字段类型不符：\(error.localizedDescription)")
        }
        let url = source.bookSourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = source.bookSourceName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { throw LegadoError.rule("JS源 \(configName).bookSourceUrl 不能为空") }
        guard !name.isEmpty else { throw LegadoError.rule("JS源 \(configName).bookSourceName 不能为空") }
        source.bookSourceUrl = url
        source.bookSourceName = name

        // 必备函数
        for fn in requiredFunctions where propertyType(fn) != "function" {
            throw LegadoError.rule("JS源缺少必备函数 \(fn)")
        }
        if !(source.exploreUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, propertyType("explore") != "function" {
            throw LegadoError.rule("JS源声明了 exploreUrl，缺少配对的 explore 函数")
        }

        // 登录：loginUi 函数 与 config.loginUi 只能二选一
        let loginUiType = propertyType("loginUi")
        if loginUiType == "function" {
            if !(source.loginUi ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw LegadoError.rule("loginUi 函数与 config.loginUi 数据只能二选一")
            }
            if propertyType("loginAction") != "function" {
                throw LegadoError.rule("JS源声明了 loginUi 函数，缺少配对的 loginAction 函数")
            }
        } else if !(source.loginUi ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, propertyType("login") != "function" {
            throw LegadoError.rule("JS源声明了 loginUi，缺少配对的 login 函数")
        }

        // 段评函数配对校验
        let summaryType = propertyType("getReviewSummary")
        let detailType = propertyType("getReviewDetail")
        let repliesType = propertyType("getReviewReplies")
        let declaresSummary = summaryType != "undefined"
        let declaresDetail = detailType != "undefined"
        let declaresReplies = repliesType != "undefined"
        if declaresSummary, summaryType != "function" { throw LegadoError.rule("JS源 getReviewSummary 必须是函数") }
        if declaresDetail, detailType != "function" { throw LegadoError.rule("JS源 getReviewDetail 必须是函数") }
        if declaresReplies, repliesType != "function" { throw LegadoError.rule("JS源 getReviewReplies 必须是函数") }
        if declaresSummary && !declaresDetail { throw LegadoError.rule("JS源声明了 getReviewSummary，缺少配对的 getReviewDetail 函数") }
        if declaresDetail && !declaresSummary { throw LegadoError.rule("JS源声明了 getReviewDetail，缺少配对的 getReviewSummary 函数") }
        if declaresReplies && (!declaresSummary || !declaresDetail) {
            throw LegadoError.rule("JS源声明了 getReviewReplies，缺少配对的 getReviewSummary/getReviewDetail 函数")
        }

        // 批量正文函数与 maxBatchSize 配对
        let hasBatch = propertyType("getContentBatch") == "function"
        if let maxBatchSize {
            if !hasBatch { throw LegadoError.rule("JS源声明了 maxBatchSize，缺少配对的 getContentBatch 函数") }
            source.ruleContent = ContentRule(maxBatchSize: maxBatchSize)
        } else if hasBatch {
            throw LegadoError.rule("JS源声明了 getContentBatch，缺少配对的 config.maxBatchSize")
        }

        source.mainJs = text
        if source.bookSourceGroup == nil {
            // 保持缺省 nil，不伪造分组
        }
        return source
    }

    /// 校验已有书源（编辑页保存前调用）：执行 mainJs 并返回提取结果（保留原自定义字段）。
    public static func validate(mainJs: String) throws -> BookSource {
        try extract(mainJs)
    }

    /// 是否声明了段评能力（按 mainJs 文本粗判，供 UI 展示）。
    public static func declaresReviewFunctions(_ mainJs: String) -> Bool {
        let text = mainJs
        let hasSummary = text.range(of: "function\\s+getReviewSummary\\b|getReviewSummary\\s*=\\s*function|getReviewSummary\\s*=\\s*\\(", options: .regularExpression) != nil
        let hasDetail = text.range(of: "function\\s+getReviewDetail\\b|getReviewDetail\\s*=\\s*function|getReviewDetail\\s*=\\s*\\(", options: .regularExpression) != nil
        return hasSummary && hasDetail
    }
}

/// 配置提取不发网络请求。
private struct _ConfigNoopHTTP: HTTPClient {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        throw LegadoError.network("配置提取不应发起网络请求")
    }
}
