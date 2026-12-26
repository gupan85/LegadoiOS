import Foundation
import LegadoCore

/// 榜单页 → 发现页的一次性搜书请求。
/// 榜单行只带书名；发现页消费后按现有 `submitSearch` 逻辑搜书。
@MainActor
@Observable
final class ExploreSearchBridge {
    private(set) var pendingKeyword: String?

    func requestSearch(keyword: String) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        pendingKeyword = trimmed
    }

    func consumePendingKeyword() -> String? {
        defer { pendingKeyword = nil }
        return pendingKeyword
    }
}
