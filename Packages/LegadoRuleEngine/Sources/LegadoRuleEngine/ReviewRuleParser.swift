import Foundation
import LegadoCore
import LegadoNetwork

/// 段评规则解析（对齐 Android `ReviewRuleParser`）。
///
/// - 统计：`parseSummary` 把汇总列表解析为「段落序号 → 评论数 / 段落数据键」；
/// - 详情：`parseDetailPage` 解析详情列表、嵌套回复与下一页 URL；
/// - 回复：`parseReplyPage` 解析回复列表（支持独立回复页与嵌套回复两种来源）；
/// - 内容协议：`parseContentProtocol` 解析内容字段中的 JSON 协议
///   （`{text, replyToName, img, audio, time, likeCount, replyCount}`）。
public enum ReviewRuleParser {

    public struct SummaryResult: Sendable, Equatable {
        public var counts: [Int: Int]
        public var keys: [Int: String]

        public init(counts: [Int: Int] = [:], keys: [Int: String] = [:]) {
            self.counts = counts
            self.keys = keys
        }

        public var isEmpty: Bool { counts.isEmpty }
    }

    public struct DetailItem: Sendable, Equatable, Hashable, Identifiable {
        public var id: String?
        public var avatar: String?
        public var name: String?
        public var replyToName: String?
        public var badges: [String]
        public var content: String?
        public var imageUrl: String?
        public var audioUrl: String?
        public var time: String?
        public var likeCount: Int?
        public var replyCount: Int?
        public var replies: [DetailItem]

        public init(
            id: String? = nil, avatar: String? = nil, name: String? = nil, replyToName: String? = nil,
            badges: [String] = [], content: String? = nil, imageUrl: String? = nil, audioUrl: String? = nil,
            time: String? = nil, likeCount: Int? = nil, replyCount: Int? = nil, replies: [DetailItem] = []
        ) {
            self.id = id
            self.avatar = avatar
            self.name = name
            self.replyToName = replyToName
            self.badges = badges
            self.content = content
            self.imageUrl = imageUrl
            self.audioUrl = audioUrl
            self.time = time
            self.likeCount = likeCount
            self.replyCount = replyCount
            self.replies = replies
        }

        /// 用于列表展示的稳定标识（id 缺失时用内容摘要兜底）。
        public var displayID: String {
            if let id, !id.isEmpty { return id }
            return "\(name ?? "")|\(content ?? "")|\(time ?? "")"
        }
    }

    public struct DetailPage: Sendable, Equatable {
        public var items: [DetailItem]
        public var nextPageUrl: String?

        public init(items: [DetailItem] = [], nextPageUrl: String? = nil) {
            self.items = items
            self.nextPageUrl = nextPageUrl
        }
    }

    public struct ContentProtocol: Sendable, Equatable {
        public var text: String?
        public var replyToName: String?
        public var imageUrl: String?
        public var audioUrl: String?
        public var time: String?
        public var likeCount: Int?
        public var replyCount: Int?
    }

    // MARK: - Summary

    /// 解析段评汇总列表。规则缺失或正文为空返回 nil；列表为空返回空统计。
    public static func parseSummary(
        body: String, rule: ReviewRule, source: BookSource, book: Book?, chapter: BookChapter?,
        baseUrl: String, runtime: JSRuntime, variables: JSVariableStore
    ) -> SummaryResult? {
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let listRule = (rule.summaryListRule ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let indexRule = (rule.summaryParagraphIndexRule ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !listRule.isEmpty, !indexRule.isEmpty else { return nil }
        let analyzeRule = AnalyzeRule(source: source, book: book, chapter: chapter, baseUrl: baseUrl, jsRuntime: runtime, variables: variables)
        analyzeRule.setContent(body, baseUrl: baseUrl)
        let items = elementList(analyzeRule, rule: listRule)
        guard !items.isEmpty else { return SummaryResult() }
        let countRule = (rule.summaryCountRule ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let dataRule = (rule.summaryParagraphDataRule ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let itemRule = AnalyzeRule(source: source, book: book, chapter: chapter, baseUrl: baseUrl, jsRuntime: runtime, variables: variables)
        var counts: [Int: Int] = [:]
        var keys: [Int: String] = [:]
        for (offset, item) in items.enumerated() {
            itemRule.setContent(item, baseUrl: baseUrl)
            let indexValue = safeRuleString(itemRule, indexRule, content: item)
            let paragraphIndex = parseInt(indexValue) ?? (offset + 1)
            let count: Int
            if countRule.isEmpty {
                count = 0
            } else {
                count = parseInt(safeRuleString(itemRule, countRule, content: item)) ?? 0
            }
            if paragraphIndex != 0, count > 0 {
                counts[paragraphIndex] = count
                keys[paragraphIndex] = safeRuleString(itemRule, dataRule, content: item) ?? indexValue ?? "\(paragraphIndex)"
            }
        }
        return SummaryResult(counts: counts, keys: keys)
    }

    // MARK: - Detail

    public static func parseDetailPage(
        body: String, rule: ReviewRule, nextPageRule: String?, baseUrl: String,
        source: BookSource, book: Book?, chapter: BookChapter?,
        runtime: JSRuntime, variables: JSVariableStore,
        paraIndex: String, paraData: String, page: String
    ) -> DetailPage {
        let listRule = (rule.detailListRule ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !listRule.isEmpty else { return DetailPage() }
        let analyzeRule = makeAnalyzeRule(
            body: body, baseUrl: baseUrl, source: source, book: book, chapter: chapter,
            runtime: runtime, variables: variables, paraIndex: paraIndex, paraData: paraData, page: page
        )
        let items = elementList(analyzeRule, rule: listRule)
        var nextPageUrl: String?
        if let nextPageRule, !nextPageRule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let raw = safeRuleString(analyzeRule, nextPageRule)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                if raw.contains("{{") || raw.lowercased().contains("@js:") || raw.hasPrefix("http://") || raw.hasPrefix("https://") {
                    nextPageUrl = raw
                } else {
                    nextPageUrl = AnalyzeUrl.resolve(raw, baseUrl: baseUrl)
                }
            }
        }
        let parsed = items.compactMap { item -> DetailItem? in
            parseDetailItem(analyzeRule, item: item, rule: rule, baseUrl: baseUrl, isReply: false)
        }
        return DetailPage(items: parsed, nextPageUrl: nextPageUrl)
    }

    // MARK: - Reply

    public static func parseReplyPage(
        body: String, rule: ReviewRule, baseUrl: String,
        source: BookSource, book: Book?, chapter: BookChapter?,
        runtime: JSRuntime, variables: JSVariableStore,
        paraIndex: String, paraData: String, page: String
    ) throws -> [DetailItem] {
        let listRule = (rule.replyListRule ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LegadoError.parse("段评回复内容为空")
        }
        guard !listRule.isEmpty else { return [] }
        let analyzeRule = makeAnalyzeRule(
            body: body, baseUrl: baseUrl, source: source, book: book, chapter: chapter,
            runtime: runtime, variables: variables, paraIndex: paraIndex, paraData: paraData, page: page
        )
        let items = elementList(analyzeRule, rule: listRule)
        let replies = items.compactMap { item -> DetailItem? in
            parseDetailItem(analyzeRule, item: item, rule: rule, baseUrl: baseUrl, isReply: true)
        }
        if !items.isEmpty, replies.isEmpty {
            throw LegadoError.parse("段评回复解析为空")
        }
        return replies
    }

    // MARK: - Item

    private static func makeAnalyzeRule(
        body: String, baseUrl: String, source: BookSource, book: Book?, chapter: BookChapter?,
        runtime: JSRuntime, variables: JSVariableStore,
        paraIndex: String, paraData: String, page: String
    ) -> AnalyzeRule {
        let rule = AnalyzeRule(source: source, book: book, chapter: chapter, baseUrl: baseUrl, jsRuntime: runtime, variables: variables)
        rule.setContent(body, baseUrl: baseUrl)
        rule.setLocal("paraIndex", paraIndex)
        rule.setLocal("paraData", paraData)
        rule.setLocal("page", page)
        return rule
    }

    static func parseDetailItem(
        _ analyzeRule: AnalyzeRule, item: Any, rule: ReviewRule, baseUrl: String, isReply: Bool
    ) -> DetailItem? {
        analyzeRule.setContent(item, baseUrl: baseUrl)
        let idRule = isReply ? rule.replyIdRule : rule.detailIdRule
        let avatarRule = isReply ? rule.replyAvatarRule : rule.detailAvatarRule
        let nameRule = isReply ? rule.replyNameRule : rule.detailNameRule
        let badgeRule = isReply ? rule.replyBadgeRule : rule.detailBadgeRule
        let contentRule = isReply ? rule.replyContentRule : rule.detailContentRule

        let id = safeRuleString(analyzeRule, idRule, content: item)
        let avatarRaw = safeRuleString(analyzeRule, avatarRule, content: item)
        let avatar = avatarRaw.map { absolute($0, baseUrl: baseUrl) }
        let name = safeRuleString(analyzeRule, nameRule, content: item)
        let badges = safeRuleList(analyzeRule, badgeRule, content: item)
        let rawContent = safeRuleString(analyzeRule, contentRule, content: item)
        let protocolValue = parseContentProtocol(rawContent, baseUrl: baseUrl)
        let content: String?
        if let protocolValue {
            content = protocolValue.text
        } else {
            content = rawContent
        }
        var replies: [DetailItem] = []
        if !isReply, (rule.reviewQuoteUrl ?? "").trimmingCharacters(in: .whitespaces).isEmpty,
           let replyListRule = rule.replyListRule, !replyListRule.trimmingCharacters(in: .whitespaces).isEmpty {
            let nested = elementList(analyzeRule, rule: replyListRule.trimmingCharacters(in: .whitespaces))
            replies = nested.compactMap { parseDetailItem(analyzeRule, item: $0, rule: rule, baseUrl: baseUrl, isReply: true) }
        }
        let nameBlank = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let contentBlank = (content ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let imageBlank = (protocolValue?.imageUrl ?? "").isEmpty
        let audioBlank = (protocolValue?.audioUrl ?? "").isEmpty
        if nameBlank && contentBlank && imageBlank && audioBlank { return nil }
        return DetailItem(
            id: id, avatar: avatar, name: name,
            replyToName: protocolValue?.replyToName,
            badges: badges, content: content,
            imageUrl: protocolValue?.imageUrl, audioUrl: protocolValue?.audioUrl,
            time: protocolValue?.time,
            likeCount: protocolValue?.likeCount,
            replyCount: isReply ? nil : protocolValue?.replyCount,
            replies: replies
        )
    }

    // MARK: - Content protocol

    /// 解析内容字段中的 JSON 协议；非 JSON 或没有任何已知字段返回 nil。
    public static func parseContentProtocol(_ raw: String?, baseUrl: String) -> ContentProtocol? {
        let value = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.hasPrefix("{"), value.hasSuffix("}"), let data = value.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func stringValue(_ key: String) -> String? {
            guard let raw = object[key], !(raw is NSNull) else { return nil }
            if let s = raw as? String {
                let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                return t.isEmpty ? nil : t
            }
            if let n = raw as? NSNumber {
                let t = n.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                return t.isEmpty ? nil : t
            }
            return nil
        }
        let text = stringValue("text")
        let replyToName = stringValue("replyToName")
        let image = stringValue("img")
        let audio = stringValue("audio")
        let time = stringValue("time")
        let likeCount = parseInt(object["likeCount"])
        let replyCount = parseInt(object["replyCount"])
        if text == nil && replyToName == nil && image == nil && audio == nil && time == nil && likeCount == nil && replyCount == nil {
            return nil
        }
        return ContentProtocol(
            text: text, replyToName: replyToName,
            imageUrl: image.map { absolute($0, baseUrl: baseUrl) },
            audioUrl: audio.map { absolute($0, baseUrl: baseUrl) },
            time: time, likeCount: likeCount, replyCount: replyCount
        )
    }

    // MARK: - Badge

    /// 徽章拆分：data URL 原样；JSON 数组拆分；换行 / `|` / 逗号（URL 列表仅按 `,http` 拆）。
    public static func splitBadgeValue(_ value: String?) -> [String] {
        let raw = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return [] }
        if raw.lowercased().hasPrefix("data:") { return [raw] }
        if raw.hasPrefix("["), raw.hasSuffix("]"), let data = raw.data(using: .utf8),
           let array = try? JSONSerialization.jsonObject(with: data) as? [Any] {
            let items = array.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if !items.isEmpty { return items }
        }
        let separator: Character
        if raw.contains("\n") {
            separator = "\n"
        } else if raw.contains("|") {
            separator = "|"
        } else if raw.contains(","), shouldSplitByComma(raw) {
            separator = ","
        } else {
            return [raw]
        }
        return raw.split(separator: separator).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private static func shouldSplitByComma(_ value: String) -> Bool {
        if value.lowercased().hasPrefix("data:") { return false }
        if !value.contains("://") { return true }
        return value.contains(",http://") || value.contains(",https://")
    }

    // MARK: - Rule evaluation helpers

    private static func elementList(_ rule: AnalyzeRule, rule ruleString: String) -> [Any] {
        let raw = rule.getRuleElements(ruleString)
        return normalizeList(raw)
    }

    private static func normalizeList(_ value: Any?) -> [Any] {
        if let list = value as? [Any] { return list.filter { !($0 is NSNull) } }
        if let string = value as? String, let data = string.data(using: .utf8),
           let array = try? JSONSerialization.jsonObject(with: data) as? [Any] {
            return array.filter { !($0 is NSNull) }
        }
        return []
    }

    private static func safeRuleString(_ rule: AnalyzeRule, _ ruleString: String?, content: Any? = nil) -> String? {
        let value = (ruleString ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        let result = rule.getString(value, content: content).trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }

    private static func safeRuleList(_ rule: AnalyzeRule, _ ruleString: String?, content: Any? = nil) -> [String] {
        let value = (ruleString ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return [] }
        let list = (rule.getStringList(value, content: content) ?? []).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var badges: [String] = []
        if !list.isEmpty {
            for item in list { badges.append(contentsOf: splitBadgeValue(item)) }
        } else if let single = safeRuleString(rule, value, content: content) {
            badges = splitBadgeValue(single)
        }
        var seen = Set<String>()
        return badges.filter { seen.insert($0).inserted }
    }

    static func parseInt(_ value: Any?) -> Int? {
        guard let value, !(value is NSNull) else { return nil }
        if let n = value as? NSNumber { return n.intValue }
        if let i = value as? Int { return i }
        if let d = value as? Double { return Int(d) }
        let text = "\(value)".trimmingCharacters(in: .whitespacesAndNewlines)
        if let i = Int(text) { return i }
        if let d = Double(text) { return Int(d) }
        return nil
    }

    private static func absolute(_ raw: String, baseUrl: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("data:") { return trimmed }
        return AnalyzeUrl.resolve(trimmed, baseUrl: baseUrl)
    }
}
