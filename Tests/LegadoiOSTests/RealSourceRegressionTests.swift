import Testing
import Foundation
@testable import LegadoiOS
import LegadoCore
import LegadoNetwork
import LegadoRuleEngine

private final class RealSourceFixtureToken {}

/// 联网回归开关：环境变量或宿主标记文件存在时启用（模拟器测试宿主进程不继承 shell 环境变量）。
private enum RealSourceRegressionGate {
    static var isEnabled: Bool {
        if ProcessInfo.processInfo.environment["LEGADO_REAL_NETWORK_TESTS"] == "1" { return true }
        return FileManager.default.fileExists(atPath: "/tmp/legado-real-network-tests.enable")
    }
}

/// 真实书源联网回归：夹具取自真实分享书源（`Tests/LegadoiOSTests/Fixtures/real-sources-subset.json`）。
/// 默认跳过，避免日常测试依赖外网；验证时开启：
/// `touch /tmp/legado-real-network-tests.enable && xcodebuild ... -only-testing:LegadoiOSTests/RealSourceRegressionTests test`
@Suite(
    "真实书源回归（联网）",
    .enabled(if: RealSourceRegressionGate.isEnabled)
)
struct RealSourceRegressionTests {

    private struct StepOutcome {
        var ok = false
        var note = ""
    }

    private struct SourceReport {
        let name: String
        let url: String
        var search = StepOutcome()
        var explore = StepOutcome()
        var detail = StepOutcome()
        var toc = StepOutcome()
        var content = StepOutcome()

        var line: String {
            func mark(_ step: StepOutcome) -> String {
                let symbol = step.ok ? "PASS" : "FAIL"
                return step.note.isEmpty ? symbol : "\(symbol)(\(step.note))"
            }
            return "【\(name)】 \(url)\n    search=\(mark(search)) explore=\(mark(explore)) detail=\(mark(detail)) toc=\(mark(toc)) content=\(mark(content))"
        }
    }

    @Test("真实书源：搜索 / 发现 / 详情 / 目录 / 正文 成功率 ≥ 80%")
    func realSourceRegression() async throws {
        let bundle = Bundle(for: RealSourceFixtureToken.self)
        let fixtureURL = try #require(
            bundle.url(forResource: "real-sources-subset", withExtension: "json"),
            "测试包缺少 real-sources-subset.json"
        )
        let parsed = try SourceImportExport.parse(data: try Data(contentsOf: fixtureURL))
        let sources = parsed.sources
        #expect(parsed.invalid.isEmpty)
        #expect(sources.count >= 10, "回归夹具至少应包含 10 个真实书源")

        let logs = JSLogCollector()
        let context = RuleEngineContext(http: URLSessionHTTPClient(), logs: logs)
        let webBook = WebBook(context: context)

        var reports: [SourceReport] = []
        let searchKeywords = ["斗破苍穹", "凡人修仙传"]

        for source in sources {
            var report = SourceReport(name: source.bookSourceName, url: source.bookSourceUrl)
            var picked: SearchBook?

            // 1. 搜索
            var searchError: String?
            var searchBooks: [SearchBook] = []
            for keyword in searchKeywords {
                do {
                    let books = try await withTimeout(20) {
                        try await webBook.search(source: source, key: keyword, page: 1)
                    }
                    if !books.isEmpty {
                        searchBooks = books
                        break
                    }
                } catch {
                    searchError = Self.describe(error)
                }
            }
            if let first = searchBooks.first {
                report.search = StepOutcome(ok: true, note: "\(searchBooks.count)本")
                picked = first
            } else {
                report.search = StepOutcome(ok: false, note: searchError ?? "0本")
            }

            // 2. 发现（取第一个可用分类）
            var exploreBooks: [SearchBook] = []
            let kinds = webBook.exploreKinds(source: source)
            if let kind = kinds.first(where: { !($0.url ?? "").isEmpty }), let kindURL = kind.url {
                do {
                    let books = try await withTimeout(20) {
                        try await webBook.explore(source: source, url: kindURL, page: 1)
                    }
                    exploreBooks = books
                    if books.isEmpty {
                        report.explore = StepOutcome(ok: false, note: "0本")
                    } else {
                        report.explore = StepOutcome(ok: true, note: "\(kind.title):\(books.count)本")
                    }
                } catch {
                    report.explore = StepOutcome(ok: false, note: Self.describe(error))
                }
            } else {
                report.explore = StepOutcome(ok: false, note: "无可用分类(\(kinds.count))")
            }
            if picked == nil { picked = exploreBooks.first }

            // 3. 详情 / 4. 目录 / 5. 正文
            if let pick = picked {
                var book = pick.asBook(sourceType: source.bookSourceType.rawValue)
                if book.origin.isEmpty { book.origin = source.bookSourceUrl }
                if book.originName.isEmpty { book.originName = source.bookSourceName }

                let detailInput = book
                do {
                    let detail = try await withTimeout(20) {
                        try await webBook.bookInfo(source: source, book: detailInput)
                    }
                    let matched = detail.tocUrl != pick.bookUrl
                        || detail.tocHtml != nil
                        || detail.intro != pick.intro
                        || detail.wordCount != pick.wordCount
                        || detail.coverUrl != pick.coverUrl
                        || detail.latestChapterTitle != pick.lastChapter
                        || detail.kind != pick.kind
                        || detail.name != pick.name
                        || detail.author != pick.author
                    book = detail
                    report.detail = matched
                        ? StepOutcome(ok: true, note: detail.tocUrl != pick.bookUrl ? "独立目录" : "详情页即目录")
                        : StepOutcome(ok: false, note: "未解析出字段")
                } catch {
                    report.detail = StepOutcome(ok: false, note: Self.describe(error))
                }

                let tocInput = book
                do {
                    let chapters = try await withTimeout(25) {
                        try await webBook.chapterList(source: source, book: tocInput)
                    }
                    if chapters.isEmpty {
                        report.toc = StepOutcome(ok: false, note: "0章")
                    } else {
                        report.toc = StepOutcome(ok: true, note: "\(chapters.count)章")
                        if let chapter = chapters.first(where: { !$0.isVolume && !$0.url.isEmpty }) {
                            do {
                                let contentBook = tocInput
                                let contentChapter = chapter
                                let result = try await withTimeout(20) {
                                    try await webBook.content(source: source, book: contentBook, chapter: contentChapter)
                                }
                                let length = result.text.trimmingCharacters(in: .whitespacesAndNewlines).count
                                report.content = length >= 20
                                    ? StepOutcome(ok: true, note: "\(length)字")
                                    : StepOutcome(ok: false, note: "正文过短(\(length))")
                            } catch {
                                report.content = StepOutcome(ok: false, note: Self.describe(error))
                            }
                        } else {
                            report.content = StepOutcome(ok: false, note: "无可读章节")
                        }
                    }
                } catch {
                    report.toc = StepOutcome(ok: false, note: Self.describe(error))
                }
            } else {
                let note = "无可用书籍"
                report.detail = StepOutcome(ok: false, note: note)
                report.toc = StepOutcome(ok: false, note: note)
                report.content = StepOutcome(ok: false, note: note)
            }
            reports.append(report)
        }

        // 输出逐源报告与汇总
        print("===== 真实书源回归报告（\(reports.count) 个书源） =====")
        for report in reports { print(report.line) }

        let total = reports.count
        let searchOK = reports.filter(\.search.ok).count
        let exploreAttempted = reports.filter { $0.explore.note != "无可用分类(0)" }.count
        let exploreOK = reports.filter(\.explore.ok).count
        let detailAttempted = reports.filter { $0.detail.note != "无可用书籍" }.count
        let detailOK = reports.filter(\.detail.ok).count
        let tocAttempted = reports.filter { $0.toc.note != "无可用书籍" }.count
        let tocOK = reports.filter(\.toc.ok).count
        let contentAttempted = reports.filter { $0.content.note != "无可用书籍" && $0.content.note != "无可读章节" }.count
        let contentOK = reports.filter(\.content.ok).count
        let flowOK = reports.filter { ($0.search.ok || $0.explore.ok) && $0.detail.ok && $0.toc.ok }.count

        func rate(_ ok: Int, _ attempted: Int) -> Double {
            attempted == 0 ? 0 : Double(ok) / Double(attempted)
        }

        let summary = """
        ===== 汇总 =====
        搜索: \(searchOK)/\(total) = \(Self.percent(rate(searchOK, total)))
        发现: \(exploreOK)/\(exploreAttempted) = \(Self.percent(rate(exploreOK, exploreAttempted)))
        详情: \(detailOK)/\(detailAttempted) = \(Self.percent(rate(detailOK, detailAttempted)))
        目录: \(tocOK)/\(tocAttempted) = \(Self.percent(rate(tocOK, tocAttempted)))
        正文: \(contentOK)/\(contentAttempted) = \(Self.percent(rate(contentOK, contentAttempted)))
        完整链路(搜索或发现→详情→目录): \(flowOK)/\(total) = \(Self.percent(rate(flowOK, total)))
        """
        print(summary)

        // 阈值：搜索/发现/详情/目录 ≥ 80%，完整链路 ≥ 80%
        #expect(rate(searchOK, total) >= 0.8, "搜索成功率低于 80%")
        #expect(exploreAttempted > 0 && rate(exploreOK, exploreAttempted) >= 0.8, "发现成功率低于 80%")
        #expect(detailAttempted > 0 && rate(detailOK, detailAttempted) >= 0.8, "详情成功率低于 80%")
        #expect(tocAttempted > 0 && rate(tocOK, tocAttempted) >= 0.8, "目录成功率低于 80%")
        #expect(rate(flowOK, total) >= 0.8, "完整链路成功率低于 80%")
    }

    // MARK: - Helpers

    private func withTimeout<T: Sendable>(
        _ seconds: TimeInterval,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
                throw LegadoError.timeout("超过 \(Int(seconds)) 秒")
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw LegadoError.timeout("无结果") }
            return first
        }
    }

    private static func describe(_ error: Error) -> String {
        let message: String
        if let legado = error as? LegadoError {
            message = legado.userMessage
        } else {
            message = error.localizedDescription
        }
        return String(message.prefix(60)).replacingOccurrences(of: "\n", with: " ")
    }

    private static func percent(_ value: Double) -> String {
        String(format: "%.0f%%", value * 100)
    }
}
