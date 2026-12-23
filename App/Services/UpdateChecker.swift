import Foundation
import LegadoCore
import LegadoNetwork

/// GitHub Release 响应的最小模型（仅取检查更新需要的字段，其他字段忽略）。
struct GitHubRelease: Codable, Sendable, Equatable {
    let tagName: String
    let name: String?
    let body: String?
    let htmlURL: String?
    let publishedAt: String?
    let prerelease: Bool?
    let draft: Bool?

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case publishedAt = "published_at"
        case prerelease
        case draft
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let tag = try container.decode(String.self, forKey: .tagName).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tag.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .tagName, in: container, debugDescription: "tag_name 为空")
        }
        self.tagName = tag
        self.name = try? container.decodeIfPresent(String.self, forKey: .name)
        self.body = try? container.decodeIfPresent(String.self, forKey: .body)
        self.htmlURL = try? container.decodeIfPresent(String.self, forKey: .htmlURL)
        self.publishedAt = try? container.decodeIfPresent(String.self, forKey: .publishedAt)
        self.prerelease = try? container.decodeIfPresent(Bool.self, forKey: .prerelease)
        self.draft = try? container.decodeIfPresent(Bool.self, forKey: .draft)
    }
}

/// 检查更新结果。
struct UpdateCheckResult: Sendable, Equatable {
    let currentVersion: String
    let latestVersion: String
    let updateAvailable: Bool
    let releaseTitle: String
    let releaseNotes: String
    let releaseURL: URL?
    let publishedAt: Date?
    let isPrerelease: Bool
}

enum UpdateCheckError: Error, LocalizedError, Equatable {
    case httpStatus(Int)
    case invalidRelease
    case draftRelease
    case network(String)

    var errorDescription: String? {
        switch self {
        case .httpStatus(let code): "检查更新失败：GitHub 返回 HTTP \(code)"
        case .invalidRelease: "检查更新失败：发布信息格式无法识别"
        case .draftRelease: "检查更新失败：最新发布为草稿"
        case .network(let message): "检查更新失败：\(message)"
        }
    }
}

/// 语义化版本比较（支持 `v` 前缀、1–4 段数字与 `-beta.1` 预发布后缀）。
enum VersionComparator {
    static func parse(_ raw: String) -> (numbers: [Int], prerelease: String?) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("v") || text.hasPrefix("V") { text.removeFirst() }
        var prerelease: String?
        if let dash = text.firstIndex(of: "-") {
            prerelease = String(text[text.index(after: dash)...])
            text = String(text[..<dash])
        }
        if let plus = text.firstIndex(of: "+") { text = String(text[..<plus]) }
        let numbers = text.split(separator: ".").map { part -> Int in
            let digits = part.prefix { $0.isNumber }
            return Int(digits) ?? 0
        }
        return (numbers, prerelease)
    }

    /// 比较两个版本号：a < b 返回 .orderedAscending，a > b 返回 .orderedDescending。
    static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let lhs = parse(a)
        let rhs = parse(b)
        let count = max(lhs.numbers.count, rhs.numbers.count)
        for index in 0..<count {
            let x = index < lhs.numbers.count ? lhs.numbers[index] : 0
            let y = index < rhs.numbers.count ? rhs.numbers[index] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil): return .orderedSame
        case (nil, _): return .orderedDescending // 正式版 > 预发布
        case (_, nil): return .orderedAscending
        case let (x?, y?):
            if x == y { return .orderedSame }
            return x < y ? .orderedAscending : .orderedDescending
        }
    }

    static func isNewer(_ candidate: String, than current: String) -> Bool {
        compare(candidate, current) == .orderedDescending
    }

    /// 展示用版本号：去掉 `v` 前缀与空白。
    static func display(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("v") || text.hasPrefix("V") { text.removeFirst() }
        return text
    }
}

/// 检查更新（GitHub Release API）：只读 Latest Release，不执行下载与安装。
struct UpdateChecker: Sendable {
    /// 发布仓库占位地址；正式发布时替换为实际开源仓库。
    static let defaultEndpoint = URL(string: "https://api.github.com/repos/LegadoiOS/LegadoiOS/releases/latest")!

    let client: HTTPClient
    let endpoint: URL

    init(client: HTTPClient, endpoint: URL = UpdateChecker.defaultEndpoint) {
        self.client = client
        self.endpoint = endpoint
    }

    static func parseRelease(_ data: Data) throws -> GitHubRelease {
        do {
            let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
            if release.draft == true { throw UpdateCheckError.draftRelease }
            return release
        } catch let error as UpdateCheckError {
            throw error
        } catch {
            throw UpdateCheckError.invalidRelease
        }
    }

    static func result(release: GitHubRelease, currentVersion: String) -> UpdateCheckResult {
        let latest = VersionComparator.display(release.tagName)
        let published = release.publishedAt.flatMap { ISO8601DateFormatter().date(from: $0) }
        return UpdateCheckResult(
            currentVersion: currentVersion,
            latestVersion: latest,
            updateAvailable: VersionComparator.isNewer(release.tagName, than: currentVersion),
            releaseTitle: release.name?.isEmpty == false ? release.name! : "v\(latest)",
            releaseNotes: release.body ?? "",
            releaseURL: release.htmlURL.flatMap(URL.init(string:)),
            publishedAt: published,
            isPrerelease: release.prerelease ?? false
        )
    }

    func check(currentVersion: String) async throws -> UpdateCheckResult {
        let request = HTTPRequest(
            url: endpoint,
            headers: [
                "Accept": "application/vnd.github+json",
                "X-GitHub-Api-Version": "2022-11-28"
            ],
            timeout: 15
        )
        let response: HTTPResponse
        do {
            response = try await client.send(request)
        } catch let legado as LegadoError {
            throw UpdateCheckError.network(legado.userMessage)
        } catch {
            throw UpdateCheckError.network(error.localizedDescription)
        }
        guard (200..<300).contains(response.statusCode) else {
            throw UpdateCheckError.httpStatus(response.statusCode)
        }
        let release = try Self.parseRelease(response.data)
        return Self.result(release: release, currentVersion: currentVersion)
    }
}
