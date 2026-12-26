import Foundation
import LegadoCore

/// 内置平台榜单目录，来自 `defaultData/platformRankings.json`。
/// 每个平台用一份发现规则（`ruleExplore`）合成只读 `BookSource` 交给规则引擎执行；
/// 榜单只负责展示与跳转搜书，不进入用户书源列表、也不作为阅读来源。
struct PlatformRankingCatalog: Codable, Sendable {
    let version: Int
    let platforms: [PlatformRankingPlatform]

    static let resourceName = "platformRankings"

    static func load(from url: URL) throws -> PlatformRankingCatalog {
        try JSONDecoder().decode(PlatformRankingCatalog.self, from: Data(contentsOf: url))
    }

    /// 随 App 内置的目录；资源缺失/损坏时返回空目录由页面展示空态，不让启动崩溃。
    static let bundled: PlatformRankingCatalog = {
        guard let url = Bundle.main.url(forResource: resourceName, withExtension: "json"),
              let catalog = try? load(from: url) else {
            return PlatformRankingCatalog(version: 0, platforms: [])
        }
        return catalog
    }()
}

struct PlatformRankingPlatform: Codable, Sendable, Identifiable, Hashable {
    let id: String
    let name: String
    /// 合成书源的 `bookSourceUrl`，同时作为相对地址解析基准。
    let baseUrl: String
    /// 可选请求头（Legado header 格式）；站点需要 Referer 等时使用。
    let header: String?
    let ruleExplore: ExploreRule
    let rankings: [PlatformRanking]

    var bookSource: BookSource {
        BookSource(
            bookSourceUrl: baseUrl,
            bookSourceName: name,
            header: header,
            exploreUrl: rankings.map(\.url).joined(separator: "\n"),
            ruleExplore: ruleExplore
        )
    }
}

struct PlatformRanking: Codable, Sendable, Identifiable, Hashable {
    let id: String
    let title: String
    let url: String
}
