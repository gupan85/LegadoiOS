import Foundation
import LegadoCore
import LegadoRuleEngine

/// 一次规则订阅检查/应用的结果（供列表状态、提示与单测断言）。
struct RuleSubUpdateOutcome: Sendable, Identifiable {
    var id: Int64 { subID }
    var subID: Int64
    var subName: String
    var plan: RuleSubPlan?
    /// 是否已写入本地（手动确认后或静默更新）。
    var applied: Bool
    /// 是否为静默自动更新（无需确认直接写入）。
    var silent: Bool
    var message: String
    var error: String?

    var hasPendingChanges: Bool { !applied && error == nil && (plan?.hasChanges ?? false) }
}

/// AppEnvironment 的规则订阅（RuleSub）扩展：自动/静默更新与手动确认。
@MainActor
extension AppEnvironment {
    var ruleSubEngine: RuleSubEngine {
        RuleSubEngine(context: ruleContext)
    }

    func refreshRuleSubs() async {
        guard let store else { return }
        ruleSubs = (try? await store.ruleSubs()) ?? []
    }

    /// 加载规则订阅 / 字典规则 / TXT 目录规则内存快照。
    func refreshRssRules() async {
        guard let store else { return }
        ruleSubs = (try? await store.ruleSubs()) ?? []
        dictRules = (try? await store.dictRules()) ?? []
        txtTocRules = (try? await store.txtTocRules()) ?? []
    }

    @discardableResult
    func saveRuleSub(_ sub: RuleSub) async throws -> RuleSub {
        let store = try requireStore()
        var target = sub
        target.name = target.name.trimmingCharacters(in: .whitespacesAndNewlines)
        target.url = target.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.name.isEmpty else { throw LegadoError.rule("请填写规则订阅名称") }
        guard !target.url.isEmpty else { throw LegadoError.rule("请填写规则订阅链接") }
        guard (0...2).contains(target.type) else { throw LegadoError.rule("规则订阅类型仅支持 0 书源 / 1 订阅源 / 2 替换规则") }
        guard target.updateInterval >= 0 else { throw LegadoError.rule("更新间隔不能为负数") }
        if target.id == 0 {
            target.id = (ruleSubs.map(\.id).max() ?? 0) + 1
            if target.customOrder == 0 { target.customOrder = (ruleSubs.map(\.customOrder).max() ?? 0) + 1 }
        }
        try await store.saveRuleSub(target)
        await refreshRuleSubs()
        return target
    }

    func deleteRuleSub(id: Int64) async throws {
        let store = try requireStore()
        try await store.deleteRuleSub(id: id)
        await refreshRuleSubs()
    }

    /// 检查更新：抓取并比对本地书源 / 订阅源 / 替换规则（不写入）。
    func checkRuleSubUpdate(_ sub: RuleSub) async throws -> RuleSubPlan {
        try await ruleSubEngine.buildPlan(
            sub: sub, existingBookSources: bookSources, existingRssSources: rssSources,
            existingReplaceRules: replaceRules
        )
    }

    /// 应用更新计划：写入新增/更新条目，并记录 `update` 时间戳（供自动间隔判断）。
    @discardableResult
    func applyRuleSubPlan(_ plan: RuleSubPlan, to sub: RuleSub, silent: Bool = false) async throws -> RuleSubUpdateOutcome {
        let store = try requireStore()
        let now = Self.nowMillis()
        switch plan.type {
        case 0:
            if !plan.bookSources.isEmpty {
                try await store.saveBookSources(plan.bookSources)
                for source in plan.bookSources { ruleContext.invalidateRuntime(for: source) }
                await refreshSources()
            }
        case 1:
            if !plan.rssSources.isEmpty {
                try await store.saveRssSources(plan.rssSources)
                for source in plan.rssSources { ruleContext.invalidateRuntime(for: source) }
                await refreshRss()
            }
        case 2:
            if !plan.replaceRules.isEmpty {
                let existing = try await store.replaceRules()
                var nextID = (existing.map(\.id).max() ?? 0) + 1
                for var rule in plan.replaceRules {
                    if rule.id == 0 {
                        rule.id = nextID
                        nextID += 1
                    }
                    try await store.saveReplaceRule(rule)
                }
                await refreshReplaceRules()
            }
        default:
            throw LegadoError.rule("未知的规则订阅类型：\(plan.type)")
        }
        var updatedSub = sub
        updatedSub.update = now
        try await store.saveRuleSub(updatedSub)
        await refreshRuleSubs()
        let message: String
        if plan.hasChanges {
            message = "\(silent ? "已静默更新" : "已应用")：新增 \(plan.addedCount) 项，更新 \(plan.updatedCount) 项"
        } else {
            message = "已是最新，无需更新"
        }
        return RuleSubUpdateOutcome(
            subID: sub.id, subName: sub.name, plan: plan, applied: true, silent: silent, message: message, error: nil
        )
    }

    /// 执行一次自动更新扫描：`autoUpdate && enabled && updateInterval > 0` 且距上次更新超过间隔的订阅规则。
    /// - `silentOnly == true`：只处理静默订阅（启动时自动执行）；非静默且到期的订阅返回 `applied == false` 待 UI 确认。
    /// - 静默订阅发现更新直接写入；无更新也刷新 `update` 时间戳。
    @discardableResult
    func runAutoRuleSubUpdates(nowMillis: Int64 = AppEnvironment.nowMillis(), silentOnly: Bool = false) async -> [RuleSubUpdateOutcome] {
        guard store != nil else { return [] }
        var outcomes: [RuleSubUpdateOutcome] = []
        for sub in ruleSubs where sub.isDue(nowMillis: nowMillis) {
            if silentOnly && !sub.silentUpdate { continue }
            do {
                let plan = try await checkRuleSubUpdate(sub)
                if sub.silentUpdate {
                    let outcome = try await applyRuleSubPlan(plan, to: sub, silent: true)
                    outcomes.append(outcome)
                } else {
                    let message = plan.hasChanges
                        ? "「\(sub.name)」发现 \(plan.changeCount) 项更新，等待确认"
                        : "「\(sub.name)」已是最新"
                    outcomes.append(RuleSubUpdateOutcome(
                        subID: sub.id, subName: sub.name, plan: plan, applied: false,
                        silent: false, message: message, error: nil
                    ))
                }
            } catch is CancellationError {
                break
            } catch {
                outcomes.append(RuleSubUpdateOutcome(
                    subID: sub.id, subName: sub.name, plan: nil, applied: false, silent: sub.silentUpdate,
                    message: "检查失败", error: (error as? LegadoError)?.userMessage ?? error.localizedDescription
                ))
            }
        }
        return outcomes
    }
}
