import Foundation
import BackgroundTasks
import UserNotifications
import LegadoCore
import LegadoStorage
import LegadoPlayback
import LegadoTransfer

/// Phase 6 本地文件与备份落盘位置。
/// 约定：备份里的文件型内容（封面/背景图）放 `<Application Support>/Legado/Files/...`，
/// 本地备份放 `<Application Support>/Legado/Backups/legado-backup-*.zip`，导出中转文件放 tmp。
enum TransferPaths {
    static var legadoDirectory: URL {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("Legado", isDirectory: true)
    }
    static var filesDirectory: URL { legadoDirectory.appendingPathComponent("Files", isDirectory: true) }
    static var backupsDirectory: URL { legadoDirectory.appendingPathComponent("Backups", isDirectory: true) }
    static var exportsDirectory: URL { FileManager.default.temporaryDirectory.appendingPathComponent("LegadoExports", isDirectory: true) }
}

/// 本地备份文件（列表展示用）。
struct LocalBackupFile: Identifiable, Hashable {
    var name: String
    var url: URL
    var size: Int64
    var date: Date

    var id: String { name }
}

/// 把备份包里的文件型内容（`covers/persistent/`、`covers/other/`、`covers/readrecord/`、`background/`）
/// 映射到 `TransferPaths.filesDirectory` 下的真实文件。
/// 只接受 `BackupContentKey.forFilePath` 认识的相对路径；单文件 ≤ 20MB，单次读取总计 ≤ 100MB。
struct TransferFileStore: Sendable {
    var root: URL = TransferPaths.filesDirectory

    static let maxSingleFileBytes = 20 * 1024 * 1024
    static let maxTotalBytes = 100 * 1024 * 1024

    static func isAllowedPath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("..") else { return false }
        return BackupContentKey.forFilePath(path) != nil
    }

    func loadFiles(limitBytes: Int = TransferFileStore.maxTotalBytes) -> [BackupFile] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        let prefix = root.standardizedFileURL.path + "/"
        var files: [BackupFile] = []
        var total = 0
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize else { continue }
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(prefix) else { continue }
            let relative = String(path.dropFirst(prefix.count))
            guard Self.isAllowedPath(relative) else { continue }
            guard size <= Self.maxSingleFileBytes, total + size <= limitBytes else { continue }
            guard let data = try? Data(contentsOf: url) else { continue }
            files.append(BackupFile(path: relative, data: data))
            total += data.count
        }
        return files.sorted { $0.path < $1.path }
    }

    func write(_ files: [BackupFile]) {
        let fm = FileManager.default
        for file in files {
            guard Self.isAllowedPath(file.path) else { continue }
            let url = root.appendingPathComponent(file.path)
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? file.data.write(to: url, options: .atomic)
        }
    }

    func remove(bookNames: [String]) {
        let fm = FileManager.default
        for name in bookNames {
            guard !name.isEmpty, !name.contains(".."), !name.contains("/") else { continue }
            try? fm.removeItem(at: root.appendingPathComponent(name)).self
        }
    }
}

// MARK: - 缓存策略 / 统计

extension AppEnvironment {
    /// 启动或切换回前台时刷新全部 Phase 6 状态。
    func refreshTransferState() async {
        await syncAudioCachePolicy()
        await refreshChapterCacheState()
        await reloadAutoTaskRules()
        await reloadWebDavServers()
        scheduleBackgroundTasks()
    }

    /// 按设置里的上限同步音频缓存策略并立即回收超额文件。
    func syncAudioCachePolicy() async {
        let policy = AudioCachePolicy(
            maxTotalBytes: max(0, settings.audioCacheMaxBytes),
            maxFiles: max(1, settings.audioCacheMaxFiles)
        )
        await audioCache.updatePolicy(policy)
        _ = await audioCache.enforceLimit()
        audioCacheSnapshot = await audioCache.stats()
    }

    func refreshChapterCacheState() async {
        guard let store else { return }
        let totals = (try? await store.chapterCacheStats()) ?? (chapters: 0, bytes: Int64(0), books: 0)
        chapterCacheStats = ChapterCacheStats(
            totalChapters: totals.chapters,
            totalBytes: totals.bytes,
            bookCount: totals.books,
            maxChaptersPerBook: settings.chapterCacheMaxChaptersPerBook,
            maxBytesPerBook: settings.chapterCacheMaxBytesPerBook
        )
        chapterCacheSummaries = (try? await store.chapterCacheSummaries()) ?? []
        chapterCacheLastResult = chapterCacheLastResult
    }

    func refreshAudioCacheState() async {
        audioCacheSnapshot = await audioCache.stats()
    }

    /// 设置页修改缓存上限后调用：同步策略并重算统计。
    func applyCacheLimitsFromSettings() async {
        await syncAudioCachePolicy()
        await refreshChapterCacheState()
    }
}

// MARK: - 章节缓存

extension AppEnvironment {
    private func makeChapterCacheService(store: LegadoStore, refreshExisting: Bool) -> ChapterCacheService {
        let policy = ChapterCachePolicy(
            maxChaptersPerBook: settings.chapterCacheMaxChaptersPerBook,
            maxBytesPerBook: settings.chapterCacheMaxBytesPerBook,
            retryLimit: 2,
            concurrency: 3,
            refreshExisting: refreshExisting
        )
        return ChapterCacheService(store: store, policy: policy) { [weak self] book, chapter, chapters in
            guard let self else { throw LegadoError.reader("应用状态已释放，无法缓存章节") }
            return try await self.readerContent(book: book, chapter: chapter, chapters: chapters, preferCache: false)
        }
    }

    /// 按范围缓存章节正文。`refreshExisting == true` 时绕过已有缓存重新拉取。
    @discardableResult
    func cacheChapters(book: Book, scope: ChapterCacheScope, refreshExisting: Bool = false) async -> ChapterCacheRunResult? {
        guard let store else { transferMessage = "数据库不可用，无法缓存章节"; return nil }
        guard !chapterCacheRunning else { return nil }
        chapterCacheRunning = true
        defer { chapterCacheRunning = false }
        do {
            let chapters = try await readingChapters(for: book)
            guard !chapters.isEmpty else {
                transferMessage = "目录为空，无法缓存章节"
                return nil
            }
            let service = makeChapterCacheService(store: store, refreshExisting: refreshExisting)
            activeChapterCacheService = service
            chapterCacheProgress = ChapterCacheProgress(total: 0)
            let result = await service.cache(book: book, chapters: chapters, scope: scope) { [weak self] progress in
                Task { @MainActor in self?.chapterCacheProgress = progress }
            }
            activeChapterCacheService = nil
            chapterCacheProgress = nil
            chapterCacheLastResult = result
            await refreshChapterCacheState()
            transferMessage = result.cancelled
                ? "已取消缓存（成功 \(result.succeeded)，失败 \(result.failed)）"
                : "缓存完成：成功 \(result.succeeded)，跳过 \(result.skipped)，失败 \(result.failed)"
            return result
        } catch {
            activeChapterCacheService = nil
            chapterCacheProgress = nil
            transferMessage = "缓存失败：\(Self.describe(error))"
            return nil
        }
    }

    func cancelChapterCaching() {
        guard let service = activeChapterCacheService else { return }
        Task { await service.cancel() }
    }

    /// 手动缓存某一章（阅读器“缓存本章”）。
    @discardableResult
    func cacheSingleChapter(book: Book, chapter: BookChapter) async -> ChapterCacheRunResult? {
        guard let store else { return nil }
        guard !chapterCacheRunning else { return nil }
        chapterCacheRunning = true
        defer { chapterCacheRunning = false }
        do {
            let chapters = try await readingChapters(for: book)
            let service = makeChapterCacheService(store: store, refreshExisting: true)
            let result = await service.cache(book: book, chapters: chapters, scope: .range(chapter.index...chapter.index)) { [weak self] progress in
                Task { @MainActor in self?.chapterCacheProgress = progress }
            }
            chapterCacheLastResult = result
            chapterCacheProgress = nil
            await refreshChapterCacheState()
            transferMessage = result.failed == 0 ? "已缓存：\(chapter.title)" : "缓存失败：\(result.failures.first?.message ?? "未知错误")"
            return result
        } catch {
            transferMessage = "缓存失败：\(Self.describe(error))"
            return nil
        }
    }

    func deleteChapterCache(bookUrl: String) async {
        guard let store else { return }
        _ = try? await store.deleteCachedChapters(bookUrl: bookUrl)
        await refreshChapterCacheState()
    }

    func clearChapterCache() async {
        guard let store else { return }
        _ = try? await store.clearChapterCache()
        await refreshChapterCacheState()
        transferMessage = "章节缓存已清空"
    }

    func trimChapterCache(bookUrl: String) async {
        guard let store else { return }
        _ = try? await store.trimChapterCache(
            bookUrl: bookUrl,
            maxChapters: settings.chapterCacheMaxChaptersPerBook,
            maxBytes: settings.chapterCacheMaxBytesPerBook
        )
        await refreshChapterCacheState()
    }
}

// MARK: - 导出

extension AppEnvironment {
    /// 导出整本书（TXT / EPUB）。结果写入 tmp/LegadoExports，供系统分享面板使用。
    @discardableResult
    func exportBook(book: Book, options: ExportOptions) async -> ExportResult? {
        guard !exportRunning else { return nil }
        exportRunning = true
        exportError = nil
        exportResult = nil
        exportURLs = []
        exportProgress = ExportProgress(total: 0)
        defer { exportRunning = false }

        do {
            let chapters = try await readingChapters(for: book)
            guard !chapters.isEmpty else {
                exportError = "目录为空，无法导出"
                return nil
            }
            let exporter = BookExporter()
            let result = await exporter.export(book: book, chapters: chapters, options: options) { [weak self] chapter in
                guard let self else { throw LegadoError.reader("应用状态已释放") }
                let content = try await self.readerContent(book: book, chapter: chapter, chapters: chapters)
                return ExportChapter(index: chapter.index, title: content.title, content: content.content)
            } progress: { [weak self] progress in
                Task { @MainActor in self?.exportProgress = progress }
            }
            exportResult = result
            exportProgress = nil
            try writeExportFiles(result)
            if result.failures.isEmpty {
                transferMessage = "导出完成：\(result.files.count) 个文件，\(result.exportedChapters) 章"
            } else {
                transferMessage = "导出完成但失败 \(result.failures.count) 章：\(result.failures.first?.message ?? "")"
            }
            return result
        } catch {
            exportProgress = nil
            exportError = Self.describe(error)
            return nil
        }
    }

    private func writeExportFiles(_ result: ExportResult) throws {
        let fm = FileManager.default
        let dir = TransferPaths.exportsDirectory
        try? fm.removeItem(at: dir)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var urls: [URL] = []
        for file in result.files {
            let safeName = ExportFileName.sanitize(file.name)
            let url = dir.appendingPathComponent(safeName.isEmpty ? "export-\(UUID().uuidString).\(result.format.fileExtension)" : safeName)
            try file.data.write(to: url, options: .atomic)
            urls.append(url)
        }
        exportURLs = urls
    }

    func clearExportOutput() {
        try? FileManager.default.removeItem(at: TransferPaths.exportsDirectory)
        exportURLs = []
        exportResult = nil
        exportProgress = nil
        exportError = nil
    }

    /// 导出目录整体大小（清理提示用，最多读取 200 个文件）。
    func exportOutputBytes() -> Int64 {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: TransferPaths.exportsDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for url in urls.prefix(200) {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return total
    }
}

// MARK: - 本地备份 / 恢复

extension AppEnvironment {
    func localBackupFiles() -> [LocalBackupFile] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: TransferPaths.backupsDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return urls.compactMap { url -> LocalBackupFile? in
            guard url.lastPathComponent.hasPrefix("legado-backup-"), url.pathExtension == "zip" else { return nil }
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return LocalBackupFile(
                name: url.lastPathComponent,
                url: url,
                size: Int64(values?.fileSize ?? 0),
                date: values?.contentModificationDate ?? Date.distantPast
            )
        }.sorted { $0.date > $1.date }
    }

    /// 生成一份备份数据（不落盘）；`password` 非空时按 AES-GCM 加密整个备份包。
    func makeBackupData(password: String? = nil, includedKeys: Set<BackupContentKey> = Set(BackupContentKey.allCases)) async -> Data? {
        guard let store else {
            transferMessage = "数据库不可用，无法备份"
            return nil
        }
        do {
            let files = TransferFileStore().loadFiles()
            let config = BackupConfig(includedKeys: includedKeys, password: password)
            let data = try await BackupService().createBackup(
                store: store,
                appSettings: settings,
                readConfig: readerConfig,
                files: files,
                config: config,
                appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
            )
            return data
        } catch {
            transferMessage = "备份失败：\(Self.describe(error))"
            return nil
        }
    }

    /// 生成并保存一份本地备份，同时按“保留份数/天数”淘汰旧备份。
    @discardableResult
    func createLocalBackup(password: String? = nil) async -> String? {
        let passwordValue = password?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true ? nil : password
        guard let data = await makeBackupData(password: passwordValue) else { return nil }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: TransferPaths.backupsDirectory, withIntermediateDirectories: true)
            let name = BackupRetention.fileName()
            let url = TransferPaths.backupsDirectory.appendingPathComponent(name)
            try data.write(to: url, options: .atomic)
            pruneLocalBackups()
            transferMessage = "备份已保存：\(name)"
            return name
        } catch {
            transferMessage = "保存备份失败：\(Self.describe(error))"
            return nil
        }
    }

    /// 本地备份保留策略：按份数 + 天数淘汰，新备份永远保留（至少保留 1 份）。
    func pruneLocalBackups(now: Date = Date()) {
        let files = localBackupFiles()
        guard files.count > 1 else { return }
        let infos = files.map { BackupFileInfo(name: $0.name, size: $0.size, date: $0.date) }
        let toDelete = BackupRetention.filesToDelete(
            infos,
            maxKeepCount: max(1, settings.backupMaxKeepCount),
            maxKeepDays: settings.backupMaxKeepDays,
            now: now
        )
        let fm = FileManager.default
        for name in toDelete {
            guard name != files.first?.name else { continue }
            try? fm.removeItem(at: TransferPaths.backupsDirectory.appendingPathComponent(name))
        }
    }

    func deleteLocalBackup(_ file: LocalBackupFile) {
        try? FileManager.default.removeItem(at: file.url)
    }

    /// 下载/读取备份文件（本地路径或 WebDAV 拉回的数据）后统一走这个入口恢复。
    @discardableResult
    func restoreBackup(data: Data, password: String? = nil, selectedKeys: Set<BackupContentKey>? = nil) async -> BackupRestoreResult? {
        guard let store else {
            transferMessage = "数据库不可用，无法恢复"
            return nil
        }
        do {
            let service = BackupService()
            let result = try await service.restore(data, password: password, into: store, selectedKeys: selectedKeys)
            if let payload = result.settings {
                updateSettings { $0 = payload.appSettings }
                if let readConfig = payload.readConfig {
                    updateReaderConfig { $0 = readConfig }
                }
            }
            if !result.restoredFiles.isEmpty {
                TransferFileStore().write(result.restoredFiles)
            }
            await refreshAfterRestore()
            transferMessage = "恢复完成：\(result.restoredKeys.count) 类内容，\(result.restoredTables.count) 张表"
            return result
        } catch {
            transferMessage = "恢复失败：\(Self.describe(error))"
            return nil
        }
    }

    @discardableResult
    func restoreLocalBackup(_ file: LocalBackupFile, password: String? = nil, selectedKeys: Set<BackupContentKey>? = nil) async -> BackupRestoreResult? {
        do {
            let data = try Data(contentsOf: file.url)
            return await restoreBackup(data: data, password: password, selectedKeys: selectedKeys)
        } catch {
            transferMessage = "读取备份文件失败：\(Self.describe(error))"
            return nil
        }
    }

    /// 读取备份清单（加密备份需密码）。
    func inspectBackup(data: Data, password: String? = nil) -> BackupManifest? {
        do {
            return try BackupService().inspect(data, password: password)
        } catch {
            transferMessage = "无法读取备份：\(Self.describe(error))"
            return nil
        }
    }

    /// 恢复后刷新内存快照（书架/书源/分组/净化/高亮/TTS/计数/缓存），并重新应用设置里的缓存上限。
    func refreshAfterRestore() async {
        await refreshSources()
        await refreshBooks()
        await refreshGroups()
        await refreshReplaceRules()
        await refreshHighlightRules()
        await refreshHttpTTSEngines()
        await refreshCounts()
        await refreshTransferState()
    }

    /// 自动备份：按 `autoBackupIntervalDays` 到期后执行（本地自动备份 + 可选 WebDAV 上传）。
    @discardableResult
    func runAutoBackupIfDue(now: Date = Date()) async -> Bool {
        guard settings.autoBackupEnabled || settings.webDavAutoBackup else { return false }
        let key = "legado.transfer.lastAutoBackupAt"
        let last = UserDefaults.standard.object(forKey: key) as? Double
        let lastDate = last.map { Date(timeIntervalSince1970: $0) }
        guard BackupRetention.shouldAutoBackup(lastBackup: lastDate, now: now, intervalDays: settings.autoBackupIntervalDays) else { return false }
        if settings.autoBackupEnabled {
            // 自动备份不保存密码：加密备份需手动输入密码创建。
            _ = await createLocalBackup(password: nil)
        }
        if settings.webDavAutoBackup {
            _ = await uploadBackupToWebDAV()
        }
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: key)
        return true
    }
}

// MARK: - WebDAV

extension AppEnvironment {
    func reloadWebDavServers() async {
        guard let store else { return }
        webDavServers = (try? await store.servers()) ?? []
    }

    var selectedWebDavServer: Server? {
        if let byId = webDavServers.first(where: { $0.id == settings.webDavServerId }) { return byId }
        return webDavServers.first
    }

    func makeWebDAVClient(for server: Server) -> WebDAVClient? {
        WebDAVClient(urlString: server.url, username: server.username, password: server.password, http: httpClient)
    }

    func makeWebDAVService(for server: Server) -> WebDAVBackupService? {
        guard let client = makeWebDAVClient(for: server) else { return nil }
        return WebDAVBackupService(client: client, directory: settings.webDavDirectory.isEmpty ? "legado" : settings.webDavDirectory)
    }

    @discardableResult
    func saveWebDavServer(_ server: Server) async -> Bool {
        guard let store else { return false }
        var value = server
        if value.id == 0 {
            value.id = (webDavServers.map(\.id).max() ?? 0) + 1
        }
        if value.type.isEmpty { value.type = "webdav" }
        do {
            try await store.saveServer(value)
            if settings.webDavServerId == 0 {
                updateSettings { $0.webDavServerId = value.id }
            }
            await reloadWebDavServers()
            return true
        } catch {
            transferMessage = "保存 WebDAV 服务器失败：\(Self.describe(error))"
            return false
        }
    }

    func deleteWebDavServer(id: Int64) async {
        guard let store else { return }
        try? await store.deleteServer(id: id)
        if settings.webDavServerId == id {
            updateSettings { $0.webDavServerId = 0 }
        }
        await reloadWebDavServers()
    }

    /// 上传一份新备份到 WebDAV，并按保留策略清理远端旧备份。
    @discardableResult
    func uploadBackupToWebDAV(password: String? = nil, server: Server? = nil) async -> String? {
        guard !webDavBusy else { return nil }
        guard let target = server ?? selectedWebDavServer else {
            transferMessage = "请先添加并选择 WebDAV 服务器"
            return nil
        }
        guard let service = makeWebDAVService(for: target) else {
            transferMessage = "WebDAV 地址无效"
            return nil
        }
        webDavBusy = true
        defer { webDavBusy = false }
        do {
            guard let data = await makeBackupData(password: password) else { return nil }
            let path = try await service.uploadBackup(data)
            _ = try? await service.pruneRemoteBackups(
                maxKeepCount: max(1, settings.backupMaxKeepCount),
                maxKeepDays: settings.backupMaxKeepDays
            )
            await refreshWebDavRemoteBackups(server: target)
            transferMessage = "已上传到 WebDAV：\(path)"
            return path
        } catch {
            transferMessage = "WebDAV 上传失败：\(Self.describe(error))"
            return nil
        }
    }

    func refreshWebDavRemoteBackups(server: Server? = nil) async {
        guard let target = server ?? selectedWebDavServer, let service = makeWebDAVService(for: target) else {
            webDavRemoteBackups = []
            return
        }
        do {
            webDavRemoteBackups = try await service.listBackups()
            transferMessage = "远端备份 \(webDavRemoteBackups.count) 份"
        } catch {
            webDavRemoteBackups = []
            transferMessage = "读取远端备份失败：\(Self.describe(error))"
        }
    }

    @discardableResult
    func restoreWebDavBackup(named name: String, server: Server? = nil) async -> BackupRestoreResult? {
        guard let target = server ?? selectedWebDavServer, let service = makeWebDAVService(for: target) else { return nil }
        do {
            let data = try await service.downloadBackup(named: name)
            return await restoreBackup(data: data)
        } catch {
            transferMessage = "下载远端备份失败：\(Self.describe(error))"
            return nil
        }
    }

    func pruneWebDavBackups() async {
        guard let target = selectedWebDavServer, let service = makeWebDAVService(for: target) else { return }
        do {
            let removed = try await service.pruneRemoteBackups(
                maxKeepCount: max(1, settings.backupMaxKeepCount),
                maxKeepDays: settings.backupMaxKeepDays
            )
            transferMessage = "已清理 \(removed.count) 份远端旧备份"
            await refreshWebDavRemoteBackups(server: target)
        } catch {
            transferMessage = "清理远端备份失败：\(Self.describe(error))"
        }
    }

    /// 本机标识（用于进度同步文档的 deviceId，一次生成后持久化）。
    func progressDeviceId() -> String {
        let key = "legado.transfer.deviceId"
        if let existing = UserDefaults.standard.string(forKey: key) { return existing }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return id
    }

    func localProgressDocument(enhanced: Bool) -> ProgressSyncDocument {
        ProgressSync.document(from: books, deviceId: progressDeviceId(), enhanced: enhanced)
    }

    /// 上传本机阅读进度（普通/增强由设置决定）。
    @discardableResult
    func uploadProgressToWebDAV(server: Server? = nil) async -> Bool {
        guard let target = server ?? selectedWebDavServer, let service = makeWebDAVService(for: target) else { return false }
        let enhanced = settings.syncBookProgressPlus
        do {
            try await service.uploadProgress(localProgressDocument(enhanced: enhanced))
            transferMessage = "已上传 \(books.count) 本书的进度到 WebDAV"
            return true
        } catch {
            transferMessage = "上传进度失败：\(Self.describe(error))"
            return false
        }
    }

    /// 下载远端进度并与本机合并（默认按阅读时间较新者；`preferLocal`/`preferRemote` 用于指定冲突裁决）。
    @discardableResult
    func mergeProgressFromWebDAV(preferLocal: Bool = false, preferRemote: Bool = false, server: Server? = nil) async -> Int {
        guard let target = server ?? selectedWebDavServer, let service = makeWebDAVService(for: target) else { return 0 }
        do {
            guard let remote = try await service.downloadProgress(enhanced: settings.syncBookProgressPlus) else {
                transferMessage = "服务器上没有进度文件，正在上传本机进度…"
                _ = await uploadProgressToWebDAV(server: target)
                return 0
            }
            let localDoc = localProgressDocument(enhanced: settings.syncBookProgressPlus)
            let merge = ProgressSync.merge(local: localDoc.records, remote: remote.records)
            var records = merge.merged
            if preferLocal || preferRemote {
                for conflict in merge.conflicts {
                    let resolved = ProgressSync.resolve(
                        conflict: conflict,
                        choice: preferLocal ? .keepLocal : .useRemote
                    )
                    if let index = records.firstIndex(where: { $0.key == resolved.key }) {
                        records[index] = resolved
                    }
                }
            }
            var mergedDoc = localDoc
            mergedDoc.records = records
            mergedDoc.updatedAt = Int64(Date().timeIntervalSince1970 * 1000)
            let applied = ProgressSync.applyRemote(records, to: books)
            var changed = 0
            if let store {
                for book in applied.books where applied.updated.contains(book.bookUrl) {
                    let before = books.first(where: { $0.bookUrl == book.bookUrl })
                    if before?.durChapterIndex != book.durChapterIndex
                        || before?.durChapterPos != book.durChapterPos
                        || before?.durChapterTime != book.durChapterTime {
                        try? await store.saveBook(book)
                        changed += 1
                    }
                }
            }
            await refreshBooks()
            try await service.uploadProgress(mergedDoc)
            transferMessage = "进度已合并并上传：更新 \(changed) 本，冲突 \(merge.conflicts.count) 个"
            return changed
        } catch {
            transferMessage = "合并进度失败：\(Self.describe(error))"
            return 0
        }
    }
}

// MARK: - 自动任务

extension AppEnvironment {
    func reloadAutoTaskRules() async {
        guard let store else { return }
        autoTaskRules = (try? await store.autoTaskRules()) ?? []
        autoTaskLogs = (try? await store.autoTaskLogs(limit: 200)) ?? []
    }

    private func makeAutoTaskRunner(store: LegadoStore) -> AutoTaskRunner {
        AutoTaskRunner(
            store: store,
            http: httpClient,
            refreshToc: { [weak self] bookUrl in
                guard let self else { throw LegadoError.reader("应用状态已释放") }
                return try await self.refreshTocForAutoTask(bookUrl: bookUrl)
            },
            notify: { [weak self] title, content in
                await self?.postAutoTaskNotification(title: title, content: content)
            }
        )
    }

    @discardableResult
    func saveAutoTaskRule(_ rule: AutoTaskRule) async -> Bool {
        guard let store else { return false }
        var value = rule
        if value.cron.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            transferMessage = "Cron 表达式不能为空"
            return false
        }
        guard CronExpression.isValid(value.cron) else {
            transferMessage = "Cron 表达式无效：\(value.cron)（支持 5 段：分 时 日 月 周）"
            return false
        }
        if value.id == 0 {
            value.id = (autoTaskRules.map(\.id).max() ?? 0) + 1
        }
        do {
            try await store.saveAutoTaskRule(value)
            await reloadAutoTaskRules()
            scheduleBackgroundTasks()
            return true
        } catch {
            transferMessage = "保存自动任务失败：\(Self.describe(error))"
            return false
        }
    }

    func deleteAutoTaskRule(id: Int64) async {
        guard let store else { return }
        try? await store.deleteAutoTaskRule(id: id)
        await reloadAutoTaskRules()
    }

    /// 立即执行一条任务（不管是否到期）。
    @discardableResult
    func runAutoTask(_ rule: AutoTaskRule, now: Date = Date()) async -> AutoTaskExecutionResult? {
        guard let store else { return nil }
        let runner = makeAutoTaskRunner(store: store)
        let result = await runner.run(task: rule, now: now)
        autoTaskLastResults = [result]
        await reloadAutoTaskRules()
        transferMessage = result.success ? "任务完成：\(result.message)" : "任务失败：\(result.message)"
        return result
    }

    /// 执行所有到期任务（前台补跑 / 后台刷新共用）。
    @discardableResult
    func runDueAutoTasks(now: Date = Date()) async -> [AutoTaskExecutionResult] {
        guard let store, settings.autoTaskEnabled else { return [] }
        let runner = makeAutoTaskRunner(store: store)
        let results = await runner.runDue(now: now)
        autoTaskLastResults = results
        await reloadAutoTaskRules()
        if !results.isEmpty {
            transferMessage = "执行了 \(results.count) 个自动任务"
        }
        return results
    }

    /// `refreshtoc` 动作的实现：重新拉取目录并落库。
    func refreshTocForAutoTask(bookUrl: String) async throws -> String {
        let store = try requireStore()
        guard var book = try await store.book(bookUrl: bookUrl) else {
            throw LegadoError.rule("未找到书籍：\(bookUrl)")
        }
        if book.isLocal {
            return "本地书无需刷新目录"
        }
        guard let source = source(for: book.origin) else {
            throw LegadoError.rule("未找到书源「\(book.originName)」")
        }
        let loaded = try await webBook.chapterList(source: source, book: book)
        guard !loaded.isEmpty else { throw LegadoError.parse("目录为空，书源规则可能已失效") }
        try await store.saveChapters(bookUrl: bookUrl, loaded)
        book.totalChapterNum = loaded.count
        if let last = loaded.last?.title, !last.isEmpty {
            book.latestChapterTitle = last
        }
        try await store.saveBook(book)
        await refreshBooks()
        return "目录已更新：\(loaded.count) 章，最新 \(book.latestChapterTitle ?? "")"
    }

    private func postAutoTaskNotification(title: String, content: String) async {
        let center = UNUserNotificationCenter.current()
        let current = await center.notificationSettings()
        guard current.authorizationStatus == .authorized || current.authorizationStatus == .provisional else { return }
        let payload = UNMutableNotificationContent()
        payload.title = title
        payload.body = content
        let request = UNNotificationRequest(identifier: "legado.autotask.\(UUID().uuidString)", content: payload, trigger: nil)
        try? await center.add(request)
    }
}

// MARK: - 后台任务（BGTaskScheduler）

extension AppEnvironment {
    /// 模拟器/测试里也能手动触发的统一入口；返回本次是否实际执行了工作。
    @discardableResult
    func handleBackgroundTask(identifier: String) async -> Bool {
        let ids = AutoTaskRunner.backgroundTaskIdentifiers
        guard ids.contains(identifier) else { return false }
        if identifier == ids[0] {
            let results = await runDueAutoTasks()
            scheduleBackgroundTasks()
            return !results.isEmpty
        }
        if identifier == ids[1] {
            let did = await runAutoBackupIfDue()
            scheduleBackgroundTasks()
            return did
        }
        await runCacheMaintenance()
        scheduleBackgroundTasks()
        return true
    }

    func runCacheMaintenance() async {
        await syncAudioCachePolicy()
        guard let store else { return }
        for summary in chapterCacheSummaries {
            _ = try? await store.trimChapterCache(
                bookUrl: summary.bookUrl,
                maxChapters: settings.chapterCacheMaxChaptersPerBook,
                maxBytes: settings.chapterCacheMaxBytesPerBook
            )
        }
        await refreshChapterCacheState()
    }

    /// 计算下一次自动任务时间并发起 BGTaskScheduler 请求。
    /// 每次调用先取消旧请求，避免堆积；BGTaskScheduler 的注册在 App 启动时完成。
    func scheduleBackgroundTasks(now: Date = Date()) {
        let scheduler = BGTaskScheduler.shared
        let ids = AutoTaskRunner.backgroundTaskIdentifiers
        for id in ids { scheduler.cancel(taskRequestWithIdentifier: id) }
        guard settings.autoTaskEnabled || settings.autoBackupEnabled || settings.webDavAutoBackup else { return }

        if settings.autoTaskEnabled {
            let next = autoTaskRules.filter(\.enabled).compactMap { rule -> Date? in
                guard let cron = try? CronExpression(rule.cron) else { return nil }
                return cron.nextDate(after: now)
            }.min()
            if let next {
                let request = BGAppRefreshTaskRequest(identifier: ids[0])
                request.earliestBeginDate = next
                try? scheduler.submit(request)
            }
        }
        if settings.autoBackupEnabled || settings.webDavAutoBackup {
            let request = BGProcessingTaskRequest(identifier: ids[1])
            request.requiresNetworkConnectivity = settings.webDavAutoBackup
            request.earliestBeginDate = now.addingTimeInterval(Double(max(1, settings.autoBackupIntervalDays)) * 86_400)
            try? scheduler.submit(request)
        }
        // 章节/音频缓存上限维护：每天检查一次。
        let cacheRequest = BGProcessingTaskRequest(identifier: ids[2])
        cacheRequest.earliestBeginDate = now.addingTimeInterval(86_400)
        try? scheduler.submit(cacheRequest)
    }

    /// Debug/测试用：直接走后台任务的同一执行路径并返回结果。
    @discardableResult
    func simulateBackgroundTask(identifier: String) async -> Bool {
        await handleBackgroundTask(identifier: identifier)
    }
}

extension AppEnvironment {
    static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
