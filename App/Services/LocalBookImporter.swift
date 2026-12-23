import Foundation
import LegadoCore
import LegadoReader
import LegadoStorage

/// 本地书导入：解析 TXT/EPUB → 落盘资源与封面 → 写入 books / chapters / local_contents。
enum LocalBookImporter {
    /// 本地书根目录：Application Support/Legado/LocalBooks
    static func localBooksRoot() -> URL {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("Legado/LocalBooks", isDirectory: true)
    }

    static func bookDirectory(for bookUrl: String) -> URL? {
        guard let id = bookID(from: bookUrl) else { return nil }
        return localBooksRoot().appendingPathComponent(id, isDirectory: true)
    }

    static func bookID(from bookUrl: String) -> String? {
        let prefix = "loc_book://"
        guard bookUrl.hasPrefix(prefix) else { return nil }
        let id = String(bookUrl.dropFirst(prefix.count))
        guard !id.isEmpty, !id.contains("/") else { return nil }
        return id
    }

    /// EPUB 图片等资源路径：`epub-resource://<path>` → 本地文件 URL。
    static func resourceURL(bookUrl: String, resourcePath: String) -> URL? {
        guard let dir = bookDirectory(for: bookUrl) else { return nil }
        let cleaned = resourcePath.removingPercentEncoding ?? resourcePath
        let parts = cleaned.split(separator: "/").map(String.init).filter { $0 != "." && $0 != ".." }
        guard !parts.isEmpty else { return nil }
        return parts.reduce(dir.appendingPathComponent("resources", isDirectory: true)) { $0.appendingPathComponent($1) }
    }

    static func removeLocalFiles(bookUrl: String) {
        guard let dir = bookDirectory(for: bookUrl) else { return }
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: - Rules

    static func loadBundledTxtRules() -> [TxtTocRule] {
        let candidates: [URL?] = [
            Bundle.main.url(forResource: "txtTocRule", withExtension: "json"),
            Bundle.main.url(forResource: "txtTocRule", withExtension: "json", subdirectory: "defaultData"),
            Bundle.main.url(forResource: "txtTocRule", withExtension: "json", subdirectory: "Resources/defaultData")
        ]
        for case let url? in candidates {
            if let data = try? Data(contentsOf: url),
               let rules = try? JSONDecoder().decode([TxtTocRule].self, from: data) {
                return rules
            }
        }
        return []
    }

    // MARK: - Parse

    /// - Parameter rules: 指定 TXT 目录规则（来自数据库规则管理）；nil 时使用内置默认规则。
    static func parse(data: Data, fileName: String, rules: [TxtTocRule]? = nil) async throws -> ParsedBook {
        let ext = (fileName as NSString).pathExtension.lowercased()
        let effectiveRules = rules ?? loadBundledTxtRules()
        return try await Task.detached(priority: .userInitiated) {
            let parsed: ParsedBook
            switch ext {
            case "epub":
                parsed = try EpubBookParser.parse(data: data)
            case "txt", "text":
                parsed = try TxtBookParser.parse(data: data, fileName: fileName, rules: effectiveRules)
            default:
                // 无扩展名/未知扩展名：按魔数嗅探（ZIP → EPUB，否则 TXT）
                if data.count >= 4, data[data.startIndex] == 0x50, data[data.startIndex + 1] == 0x4B {
                    parsed = try EpubBookParser.parse(data: data)
                } else {
                    parsed = try TxtBookParser.parse(data: data, fileName: fileName, rules: effectiveRules)
                }
            }
            // 拆分超长章节：纯文本章节超过 2 万 UTF-16 时按段落拆成多个子章节（HTML 章节保持原样）。
            let chapters = ChapterSplitter.splitOversized(parsed.chapters)
            guard chapters.count != parsed.chapters.count else { return parsed }
            return ParsedBook(
                title: parsed.title, author: parsed.author, chapters: chapters,
                coverData: parsed.coverData, resources: parsed.resources, kind: parsed.kind
            )
        }.value
    }

    // MARK: - UI 测试样书

    /// UI 自动化测试用样书文本（不随包发布）：12 章中文正文，每章约 900 字便于验证翻页与进度。
    static func uiTestSampleText(chapterCount: Int = 12) -> String {
        let numerals = ["一", "二", "三", "四", "五", "六", "七", "八", "九", "十", "十一", "十二",
                        "十三", "十四", "十五", "十六", "十七", "十八", "十九", "二十"]
        let chapterNames = ["山雨欲来", "夜行船", "青石巷", "长街灯火", "故人来", "风起云涌",
                            "孤舟远影", "书阁旧事", "剑鸣", "雾隐山城", "归途", "雪落无声"]
        let sentences = [
            "清晨的薄雾还没有散去，青石铺成的长街上已经传来零星的脚步声，挑着担子的货郎沿街叫卖，声音在巷子深处回荡。",
            "少年站在书阁的廊下，抬头望着檐角垂下的风铃，秋风穿堂而过，铃音清脆，像是很远的地方传来的问候。",
            "老人把茶盏轻轻搁在桌上，目光越过窗外的竹林，缓缓说道：真正难的从来不是做出选择，而是选择之后日复一日的坚持。",
            "远处的钟声敲了三下，渡口的小船解开了缆绳，船夫撑着长篙，将一船旅人送往雾气弥漫的对岸。",
            "灯火次第亮起的时候，长街才真正热闹起来，卖糖人的摊子前围满了孩童，笑语声混着炊烟，在暮色里显得格外温暖。",
            "他沿着城墙走了很久，脚下是斑驳的石砖，风从垛口灌进来，吹得衣袍猎猎作响，远处的群山在夕阳下像一幅未干的水墨画。",
            "夜雨敲打着窗棂，桌上的油灯忽明忽暗，她翻开那本旧书，泛黄的纸页间夹着一片早已干枯的枫叶，脉络依然清晰。",
            "山道两旁古木参天，阳光穿过层层叠叠的枝叶，在地上洒下细碎的光斑，偶尔有山鸟惊起，扑棱棱飞向更深的林间。",
            "老人笑了笑，将手中的棋子落在棋盘上，说道：下棋和读书其实是一回事，急不得，也慢不得，心里要有整盘棋，眼里要有每一步。",
            "雪停之后，整座山城安静得只剩下屋檐滴水的声音，孩子们在院子里堆起雪人，红彤彤的脸蛋映着白茫茫的天地。"
        ]
        var lines: [String] = ["书名：测试样书", "作者：测试作者", ""]
        let total = min(max(1, chapterCount), numerals.count)
        for index in 0..<total {
            lines.append("第\(numerals[index])章 \(chapterNames[index % chapterNames.count])")
            for paragraph in 0..<8 {
                let first = sentences[(index * 3 + paragraph) % sentences.count]
                let second = sentences[(index * 5 + paragraph * 2 + 1) % sentences.count]
                let third = sentences[(index * 7 + paragraph * 3 + 2) % sentences.count]
                lines.append("　　\(first)\(second)\(third)")
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Persist

    static func persist(parsed: ParsedBook, fileName: String, store: LegadoStore) async throws -> Book {
        let id = UUID().uuidString.lowercased()
        let bookUrl = "loc_book://\(id)"
        let directory = localBooksRoot().appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        // 资源（EPUB 图片）
        if !parsed.resources.isEmpty {
            let resourcesDir = directory.appendingPathComponent("resources", isDirectory: true)
            for (path, data) in parsed.resources {
                let fileURL = resourceURL(bookUrl: bookUrl, resourcePath: path)
                guard let fileURL else { continue }
                try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: fileURL, options: .atomic)
                _ = resourcesDir
            }
        }

        // 封面
        var coverPath: String?
        if let coverData = parsed.coverData, !coverData.isEmpty {
            let isPNG = coverData.count >= 4 && coverData[coverData.startIndex] == 0x89 && coverData[coverData.startIndex + 1] == 0x50
            let coverURL = directory.appendingPathComponent(isPNG ? "cover.png" : "cover.jpg")
            if (try? coverData.write(to: coverURL, options: .atomic)) != nil {
                coverPath = coverURL.path
            }
        }
        _ = fileName

        let chapters: [BookChapter] = parsed.chapters.enumerated().map { index, chapter in
            BookChapter(
                bookUrl: bookUrl,
                index: index,
                title: chapter.title,
                url: "local://\(index)",
                wordCount: chapter.content.utf16.count
            )
        }
        let contents = parsed.chapters.map(\.content)
        let totalChars = contents.reduce(0) { $0 + $1.utf16.count }
        var book = Book(
            bookUrl: bookUrl,
            tocUrl: "",
            origin: Book.localOrigin,
            originName: "本地导入",
            name: parsed.title.isEmpty ? "未命名书籍" : parsed.title,
            author: parsed.author,
            kind: parsed.kind,
            type: 0,
            latestChapterTitle: chapters.last?.title,
            latestChapterTime: Int64(Date().timeIntervalSince1970 * 1000),
            totalChapterNum: chapters.count,
            wordCount: totalChars >= 10000 ? String(format: "%.1f万字", Double(totalChars) / 10000) : "\(totalChars)字",
            canUpdate: false,
            order: 0,
            customCoverPath: coverPath
        )
        book.lastCheckTime = book.latestChapterTime

        try await store.saveBook(book)
        try await store.saveChapters(bookUrl: bookUrl, chapters)
        try await store.saveLocalContents(bookUrl: bookUrl, contents: contents)
        return book
    }
}
