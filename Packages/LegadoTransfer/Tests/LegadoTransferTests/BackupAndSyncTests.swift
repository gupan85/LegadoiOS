import Testing
import Foundation
import LegadoCore
import LegadoStorage
import LegadoTransfer

private func sampleStore() async throws -> LegadoStore {
    let store = try LegadoStore.inMemory()
    let book = Book(
        bookUrl: "https://example.com/b1", origin: "s1", originName: "示例源", name: "转储之书", author: "作者甲",
        kind: "仙侠", intro: "简介", variable: "{\"k\":1}",
        persistedCoverUrl: "p.jpg", customCoverPath: "/tmp/cover.jpg"
    )
    try await store.saveBook(book)
    try await store.saveBookGroup(BookGroup(groupId: 1, groupName: "分组"))
    try await store.saveChapters(bookUrl: book.bookUrl, [
        BookChapter(bookUrl: book.bookUrl, index: 0, title: "第一章", url: "u0"),
        BookChapter(bookUrl: book.bookUrl, index: 1, title: "第二章", url: "u1")
    ])
    try await store.saveLocalContents(bookUrl: book.bookUrl, contents: ["正文一", "正文二"])
    try await store.saveBookSource(BookSource(bookSourceUrl: "s1", bookSourceName: "示例源"))
    try await store.saveReplaceRule(ReplaceRule(id: 1, name: "r", pattern: "a"))
    try await store.saveHighlightRule(HighlightRule(id: 1, name: "h", pattern: "b"))
    try await store.saveHighlight(BookHighlight(bookUrl: book.bookUrl, bookName: "转储之书", chapterIndex: 0, chapterPos: 1, chapterPosEnd: 3, bookText: "正文"))
    try await store.saveBookmark(Bookmark(bookName: "转储之书", chapterIndex: 0, chapterPos: 2, content: "书签", bookUrl: book.bookUrl))
    try await store.saveMemo(BookMemo(bookUrl: book.bookUrl, content: "备忘"))
    try await store.addSearchHistory("关键词")
    try await store.saveCookie(CookieRecord(url: "https://a.example", cookie: "sid=1"))
    try await store.saveServer(Server(id: 3, name: "dav", url: "https://dav.example", username: "u", password: "p"))
    try await store.setSourceVariable(SourceVariable(key: "sourceVariable_s1", value: "{\"token\":\"t\"}"))
    try await store.saveAutoTaskRule(AutoTaskRule(id: 7, name: "任务", cron: "*/30 * * * *", script: "return []"))
    try await store.saveHttpTTS(HttpTTS(id: 1, name: "TTS", url: "https://tts.example"))
    return store
}

private func sampleFiles() -> [BackupFile] {
    [
        BackupFile(path: "covers/persistent/p.jpg", data: Data("persistent-cover".utf8)),
        BackupFile(path: "covers/other/o.png", data: Data("other-cover".utf8)),
        BackupFile(path: "covers/readrecord/r.jpg", data: Data("read-cover".utf8)),
        BackupFile(path: "background/bg.jpg", data: Data("background-image".utf8))
    ]
}

@Suite("Phase 6 备份恢复与进度同步")
struct BackupAndSyncTests {

    // MARK: - Backup

    @Test("备份 → 清空 → 恢复：全部 12 类内容数据库 diff 为空，封面/背景文件与设置一致")
    func backupRestoreDiffEmpty() async throws {
        let store = try await sampleStore()
        let service = BackupService()
        var settings = AppSettings()
        settings.ttsSpeechRate = 7
        settings.chapterCacheMaxChaptersPerBook = 150
        settings.webDavDirectory = "legado-backup"
        var readConfig = ReadConfig()
        readConfig.name = "自定义排版"
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let data = try await service.createBackup(
            store: store, appSettings: settings, readConfig: readConfig, files: sampleFiles(),
            config: BackupConfig(), appVersion: "0.1.0", now: now
        )
        #expect(!data.isEmpty)
        #expect(!service.isEncrypted(data))

        let manifest = try service.inspect(data)
        #expect(manifest.format == BackupService.formatName)
        #expect(manifest.version == BackupService.formatVersion)
        #expect(manifest.encrypted == false)
        #expect(Set(manifest.contentKeys) == Set(BackupContentKey.allCases.map(\.rawValue)))
        #expect(manifest.contentKeys.count == 12)
        #expect(manifest.rowCounts["books"] == 1)
        #expect(manifest.rowCounts["cookies"] == 1)
        #expect(manifest.rowCounts["source_variables"] == 1)
        #expect(manifest.rowCounts["local_contents"] == 2)
        #expect(manifest.files.count == 4)
        #expect(manifest.settingsIncluded)

        let backedTables = BackupContentKey.allCases.flatMap(\.tables)
        let before = try await store.dumpTables(backedTables)
        try await store.clearAllData()
        #expect(try await store.books().isEmpty)
        #expect(try await store.cookies().isEmpty)
        #expect(try await store.sourceVariables(now: 1).isEmpty)

        let result = try await service.restore(data, into: store)
        #expect(Set(result.restoredKeys) == Set(BackupContentKey.allCases))
        #expect(result.skippedKeys.isEmpty)
        #expect(result.settings?.appSettings == settings)
        #expect(result.settings?.readConfig == readConfig)
        #expect(Set(result.restoredFiles.map(\.path)) == Set(sampleFiles().map(\.path)))
        #expect(result.restoredFiles.first { $0.path == "background/bg.jpg" }?.data == Data("background-image".utf8))

        let after = try await store.dumpTables(backedTables)
        #expect(after == before, "备份→清空→恢复后数据库快照应完全一致")
        #expect(try await store.books().count == 1)
        #expect(try await store.cookies().first?.cookie == "sid=1")
        #expect(try await store.sourceVariable(key: "sourceVariable_s1")?.value == "{\"token\":\"t\"}")
        #expect(try await store.servers().first?.name == "dav")
        #expect(try await store.autoTaskRules().first?.id == 7)
        #expect(try await store.searchBooks("转储之书").count == 1)
    }

    @Test("AES-GCM 加密备份：无密码/错密码拒绝，正确密码可恢复，密文不泄露明文")
    func encryptedBackup() async throws {
        let store = try await sampleStore()
        let service = BackupService()
        let password = "legado-密码-2026"
        let data = try await service.createBackup(
            store: store, appSettings: AppSettings(), readConfig: ReadConfig(), files: sampleFiles(),
            config: BackupConfig(password: password, iterations: 1200)
        )
        #expect(service.isEncrypted(data))
        #expect(BackupCrypto.isEncrypted(data))
        #expect(Array(data.prefix(6)) == Array("LGDBK1".utf8))
        #expect(data.range(of: Data("转储之书".utf8)) == nil, "密文不应包含明文")

        #expect(throws: BackupError.passwordRequired) { try service.inspect(data) }
        #expect(throws: BackupError.passwordRequired) { try service.inspect(data, password: "") }
        #expect(throws: BackupError.wrongPasswordOrCorrupt) { try service.inspect(data, password: "wrong") }
        let manifest = try service.inspect(data, password: password)
        #expect(manifest.encrypted == true)
        #expect(manifest.contentKeys.count == 12)

        try await store.clearAllData()
        await #expect(throws: BackupError.wrongPasswordOrCorrupt) { try await service.restore(data, password: "wrong", into: store) }
        let result = try await service.restore(data, password: password, into: store)
        #expect(result.restoredKeys.count == 12)
        #expect(try await store.books().first?.name == "转储之书")
        #expect(try await store.cookies().count == 1)

        // 篡改密文 → 认证失败
        var tampered = data
        tampered[tampered.count - 1] ^= 0xFF
        #expect(throws: BackupError.wrongPasswordOrCorrupt) { try service.inspect(tampered, password: password) }
    }

    @Test("按类别忽略恢复、损坏包与非法包报错")
    func selectiveRestoreAndInvalid() async throws {
        let store = try await sampleStore()
        let service = BackupService()
        let data = try await service.createBackup(
            store: store, appSettings: AppSettings(), readConfig: nil, files: sampleFiles()
        )
        try await store.clearAllData()
        let selected: Set<BackupContentKey> = [.bookshelf, .cookies, .persistentCovers]
        let result = try await service.restore(data, into: store, selectedKeys: selected)
        #expect(Set(result.restoredKeys) == selected)
        #expect(Set(result.skippedKeys) == Set(BackupContentKey.allCases).subtracting(selected))
        #expect(try await store.books().count == 1)
        #expect(try await store.cookies().count == 1)
        #expect(try await store.sourceVariables(now: 1).isEmpty, "未选源变量类别不应恢复")
        #expect(try await store.servers().isEmpty, "未选设置类别不应恢复")
        #expect(result.restoredFiles.map(\.path) == ["covers/persistent/p.jpg"])
        #expect(result.settings == nil)

        #expect(throws: BackupError.emptyBackup) { try service.inspect(Data()) }
        do {
            _ = try service.inspect(Data("not a zip".utf8))
            Issue.record("损坏的备份包应抛出 invalidArchive")
        } catch let error as BackupError {
            guard case .invalidArchive = error else {
                Issue.record("错误类型不符：\(error)")
                return
            }
        } catch {
            Issue.record("非预期错误类型：\(error)")
        }
        let zipWithoutManifest = try TransferZip.write([.init(path: "hello.txt", data: Data("hi".utf8))])
        #expect(throws: BackupError.missingManifest) { try service.inspect(zipWithoutManifest) }
    }

    @Test("备份保留策略：按份数/天数淘汰、自动备份间隔与文件名")
    func retentionPolicy() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let files = [
            BackupFileInfo(name: "legado-backup-1.zip", size: 10, date: now.addingTimeInterval(-3600)),
            BackupFileInfo(name: "legado-backup-2.zip", size: 10, date: now.addingTimeInterval(-86_400)),
            BackupFileInfo(name: "legado-backup-3.zip", size: 10, date: now.addingTimeInterval(-3 * 86_400)),
            BackupFileInfo(name: "legado-backup-4.zip", size: 10, date: now.addingTimeInterval(-40 * 86_400))
        ]
        // 保留最新 2 份，且超过 30 天的删除
        let deleted = BackupRetention.filesToDelete(files, maxKeepCount: 2, maxKeepDays: 30, now: now)
        #expect(Set(deleted) == Set(["legado-backup-3.zip", "legado-backup-4.zip"]))
        // 份数足够但超过天数 → 删除
        let oldOnly = BackupRetention.filesToDelete([BackupFileInfo(name: "a.zip", date: now.addingTimeInterval(-31 * 86_400))], maxKeepCount: 5, maxKeepDays: 30, now: now)
        #expect(oldOnly == ["a.zip"])
        // 天数 0 表示不按天数淘汰
        #expect(BackupRetention.filesToDelete(files, maxKeepCount: 10, maxKeepDays: 0, now: now).isEmpty)
        #expect(BackupRetention.filesToDelete([], maxKeepCount: 1, maxKeepDays: 1, now: now).isEmpty)

        #expect(BackupRetention.shouldAutoBackup(lastBackup: nil, now: now, intervalDays: 7))
        #expect(!BackupRetention.shouldAutoBackup(lastBackup: now.addingTimeInterval(-6 * 86_400), now: now, intervalDays: 7))
        #expect(BackupRetention.shouldAutoBackup(lastBackup: now.addingTimeInterval(-7 * 86_400), now: now, intervalDays: 7))
        #expect(BackupRetention.shouldAutoBackup(lastBackup: now.addingTimeInterval(-86_400), now: now, intervalDays: 0))

        let name = BackupRetention.fileName(date: Date(timeIntervalSince1970: 0))
        #expect(name.hasPrefix("legado-backup-"))
        #expect(name.hasSuffix(".zip"))
        #expect(name.count == "legado-backup-yyyyMMdd-HHmmss.zip".count)
    }

    // MARK: - Progress sync

    private func book(_ name: String, author: String = "作者甲", url: String, chapter: Int, pos: Int, time: Int64, title: String? = nil) -> Book {
        var book = Book(bookUrl: url, origin: "s1", originName: "示例源", name: name, author: author, kind: "仙侠")
        book.durChapterIndex = chapter
        book.durChapterPos = pos
        book.durChapterTime = time
        book.durChapterTitle = title ?? "第\(chapter + 1)章"
        return book
    }

    @Test("进度同步文档：构建/编解码/合并（远端更新、基线冲突、相同进度）与裁决")
    func progressMerge() throws {
        let localBooks = [
            book("书甲", url: "u1", chapter: 3, pos: 120, time: 2000),
            book("书乙", url: "u2", chapter: 1, pos: 50, time: 1000),
            book("书丙", url: "u3", chapter: 2, pos: 10, time: 3000)
        ]
        let doc = ProgressSync.document(from: localBooks, deviceId: "device-a", enhanced: true, now: Date(timeIntervalSince1970: 10))
        #expect(doc.records.count == 3)
        #expect(doc.enhanced)
        #expect(doc.records.allSatisfy { $0.plus != nil })
        let roundTrip = try ProgressSync.decode(try ProgressSync.encode(doc))
        #expect(roundTrip == doc)
        // 未阅读的书不进入文档
        let unread = Book(bookUrl: "u9", origin: "s1", name: "未读", author: "某")
        #expect(ProgressSync.document(from: [unread]).records.isEmpty)

        // 无基线：远端更新胜出；本地更新保留；相同进度取远端元数据
        let local = [
            ProgressSyncRecord(book: localBooks[0], enhanced: false),
            ProgressSyncRecord(book: localBooks[1], enhanced: false),
            ProgressSyncRecord(book: localBooks[2], enhanced: false)
        ]
        let remote = [
            ProgressSyncRecord(name: "书甲", author: "作者甲", durChapterIndex: 5, durChapterPos: 300, durChapterTitle: "第6章", durChapterTime: 4000, bookUrl: "u1", plus: BookProgressPlus(bookUrl: "u1", intro: "远端简介", totalChapterNum: 100)),
            ProgressSyncRecord(name: "书乙", author: "作者甲", durChapterIndex: 0, durChapterPos: 0, durChapterTitle: "第1章", durChapterTime: 500, bookUrl: "u2"),
            ProgressSyncRecord(name: "书丙", author: "作者甲", durChapterIndex: 2, durChapterPos: 10, durChapterTitle: "第3章", durChapterTime: 3000, bookUrl: "u3", plus: BookProgressPlus(bookUrl: "u3", coverUrl: "remote.jpg"))
        ]
        let merged = ProgressSync.merge(local: local, remote: remote, base: nil)
        #expect(merged.conflicts.isEmpty)
        #expect(merged.remoteWonKeys == [ProgressSyncRecord.key(name: "书甲", author: "作者甲")])
        let recordA = merged.merged.first { $0.name == "书甲" }
        #expect(recordA?.durChapterIndex == 5)
        #expect(recordA?.plus?.totalChapterNum == 100)
        let recordC = merged.merged.first { $0.name == "书丙" }
        #expect(recordC?.plus?.coverUrl == "remote.jpg")
        #expect(recordC?.durChapterTime == 3000)

        // 有基线：双方都修改 → 冲突；默认最新者进入 merged
        let base = [
            ProgressSyncRecord(name: "书甲", author: "作者甲", durChapterIndex: 3, durChapterPos: 120, durChapterTime: 2000, bookUrl: "u1")
        ]
        let localConflict = [ProgressSyncRecord(name: "书甲", author: "作者甲", durChapterIndex: 4, durChapterPos: 10, durChapterTime: 5000, bookUrl: "u1")]
        let remoteConflict = [ProgressSyncRecord(name: "书甲", author: "作者甲", durChapterIndex: 6, durChapterPos: 20, durChapterTime: 4000, bookUrl: "u1")]
        let conflictMerge = ProgressSync.merge(local: localConflict, remote: remoteConflict, base: base)
        #expect(conflictMerge.conflicts.count == 1)
        #expect(conflictMerge.conflicts.first?.key == "书甲|作者甲")
        #expect(conflictMerge.merged.first?.durChapterIndex == 4, "默认取最近阅读时间较新的一方")
        #expect(conflictMerge.remoteWonKeys.isEmpty)

        // 只有远端修改 → 远端胜出，不冲突
        let remoteOnly = ProgressSync.merge(local: base, remote: remoteConflict, base: base)
        #expect(remoteOnly.conflicts.isEmpty)
        #expect(remoteOnly.merged.first?.durChapterIndex == 6)
        #expect(remoteOnly.remoteWonKeys == ["书甲|作者甲"])

        // 只有本地修改 → 保留本地
        let localOnly = ProgressSync.merge(local: localConflict, remote: base, base: base)
        #expect(localOnly.conflicts.isEmpty)
        #expect(localOnly.merged.first?.durChapterIndex == 4)
        #expect(localOnly.remoteWonKeys.isEmpty)

        // 仅远端存在 → 直接采用
        let remoteOnlyKey = ProgressSync.merge(local: [], remote: remoteConflict, base: nil)
        #expect(remoteOnlyKey.merged.count == 1)
        #expect(remoteOnlyKey.remoteWonKeys == ["书甲|作者甲"])

        // 冲突裁决
        guard let conflict = conflictMerge.conflicts.first else {
            Issue.record("缺少冲突")
            return
        }
        #expect(ProgressSync.resolve(conflict: conflict, choice: .keepLocal).durChapterIndex == 4)
        #expect(ProgressSync.resolve(conflict: conflict, choice: .useRemote).durChapterIndex == 6)
        #expect(ProgressSync.resolve(conflict: conflict, choice: .keepLatest).durChapterIndex == 4)
    }

    @Test("远端进度应用到本地书架：更新进度并按增强元数据补全缺失字段")
    func applyRemoteProgress() {
        var localBook = Book(bookUrl: "u1", origin: "s1", name: "书甲", author: "作者甲", kind: nil, intro: nil)
        localBook.durChapterIndex = 1
        localBook.durChapterPos = 10
        localBook.durChapterTime = 1000
        let other = Book(bookUrl: "u2", origin: "s1", name: "书乙", author: "作者甲")
        let record = ProgressSyncRecord(
            name: "书甲", author: "作者甲", durChapterIndex: 8, durChapterPos: 500, durChapterTitle: "第9章",
            durChapterTime: 9000, bookUrl: "u1",
            plus: BookProgressPlus(bookUrl: "u1", kind: "仙侠", coverUrl: "c.jpg", intro: "远端简介", latestChapterTitle: "第9章 新", wordCount: "10万", totalChapterNum: 88)
        )
        let applied = ProgressSync.applyRemote([record], to: [localBook, other])
        #expect(applied.updated == ["u1"])
        let updated = applied.books[0]
        #expect(updated.durChapterIndex == 8 && updated.durChapterPos == 500)
        #expect(updated.durChapterTitle == "第9章" && updated.durChapterTime == 9000)
        #expect(updated.kind == "仙侠" && updated.coverUrl == "c.jpg" && updated.intro == "远端简介")
        #expect(updated.totalChapterNum == 88 && updated.latestChapterTitle == "第9章 新")
        #expect(applied.books[1] == other)
        // 按书名+作者匹配（bookUrl 不同）
        let renamed = ProgressSyncRecord(name: "书乙", author: "作者甲", durChapterIndex: 2, durChapterPos: 0, durChapterTime: 5000)
        let matched = ProgressSync.applyRemote([renamed], to: [localBook, other])
        #expect(matched.updated == ["u2"])
        #expect(matched.books[1].durChapterIndex == 2)
    }
}
