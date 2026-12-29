import Foundation
import Observation
import SwiftUI
import UIKit
import LegadoCore
import LegadoReader
import LegadoPlayback

/// 阅读器视图模型：加载目录/章节 → 分页（TextKit 2）→ 页面渲染与缓存 → 翻页/进度/书签/排版配置。
import Foundation
import LegadoCore
import LegadoReader

/// 阅读器呈现策略：依据 iPhone Duo 铰链姿态（内屏/外屏）与窗口安全区，决定是否沉浸（隐藏系统状态栏）、
/// 页面安全区与页眉带避让；直板与 iPad 不启用沉浸策略，保持原有安全区行为。
struct ReaderPresentationPolicy: Equatable {
    /// 外屏摄像头圆心距屏幕顶部约 45pt（底缘约 63pt）：页眉带取 70pt，文字垂直中心对齐圆心，正文从 76pt 起。
    static let outerCameraCenterY: CGFloat = 45
    static let outerHeaderMinHeight: CGFloat = 70

    let isImmersive: Bool
    let pageInsets: ReaderInsets
    let headerGuard: ReaderHeaderGuard?

    init(isHingedDevice: Bool, isOuterDisplay: Bool, safeInsets: UIEdgeInsets) {
        if isHingedDevice {
            isImmersive = true
            if isOuterDisplay {
                // 外屏隐藏系统状态栏并铺满整屏：顶部/左右安全区不再占用正文，摄像头避让交给 headerGuard 在页眉带内处理。
                pageInsets = ReaderInsets(top: 0, bottom: max(0, safeInsets.bottom), left: 0, right: 0)
                headerGuard = ReaderHeaderGuard(
                    minHeight: Self.outerHeaderMinHeight,
                    leading: max(0, safeInsets.left),
                    trailing: max(0, safeInsets.right),
                    textCenterY: Self.outerCameraCenterY
                )
            } else {
                // 内屏无摄像头避让：顶部不再沿用系统大安全区，上下页边距统一按底部安全区取值并保持一致。
                let vertical = max(0, safeInsets.bottom)
                pageInsets = ReaderInsets(top: vertical, bottom: vertical, left: 0, right: 0)
                headerGuard = nil
            }
        } else {
            isImmersive = false
            pageInsets = ReaderInsets(
                top: max(0, safeInsets.top), bottom: max(0, safeInsets.bottom),
                left: max(0, safeInsets.left), right: max(0, safeInsets.right)
            )
            headerGuard = nil
        }
    }
}

/// Result of re-running replace rules on the current chapter for the preview sheet.
struct ReplacePreviewResult: Sendable {
    var originalTitle: String
    var title: String
    var originalText: String
    var replacedText: String
    /// Rules applicable to this book (enabled, scope matches either title or content), in execution order.
    var rules: [ReplaceRule]
    var appliedRuleIDs: Set<Int64>
    var matches: [Int64: Int]
    var timedOutRuleIDs: Set<Int64>
    var manualRuleIDs: Set<Int64>
    /// Rules temporarily skipped in this preview (not persisted).
    var excludedRuleIDs: Set<Int64>
    var useReplaceRule: Bool
}

/// 阅读器目录面板的一行：多级目录展平后的缩进深度与章节映射（纯分组节点 `chapterIndex` 为 nil，点击折叠/展开）。
struct ReaderTOCRow: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let depth: Int
    let chapterIndex: Int?
    let hasChildren: Bool
}

@MainActor
@Observable
final class ReaderViewModel {
    enum Sheet: String, Identifiable {
        case toc, bookmarks, settings, progress, replace, highlights, search, reviews, readAloud
        var id: String { rawValue }
    }

    /// 朗读定时选项（面板 Picker 使用）。
    enum ReadAloudTimerOption: Int, CaseIterable, Identifiable {
        case off = 0
        case minutes10
        case minutes20
        case minutes30
        case minutes60
        case chapters1
        case chapters3
        case remainingChapters

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .off: return "关闭"
            case .minutes10: return "10 分钟"
            case .minutes20: return "20 分钟"
            case .minutes30: return "30 分钟"
            case .minutes60: return "60 分钟"
            case .chapters1: return "1 章"
            case .chapters3: return "3 章"
            case .remainingChapters: return "剩余章节"
            }
        }
    }

    enum LoadState: Equatable {
        case idle, loading, ready, failed(String)
    }

    /// 书内搜索进度。
    enum SearchPhase: Equatable {
        case idle
        case searching(done: Int, total: Int)
        case finished
        case failed(String)

        var isSearching: Bool {
            if case .searching = self { return true }
            return false
        }
    }

    /// 按需字体（宋体/楷体/圆体）下载进度状态。
    struct FontDownloadState: Equatable {
        let postScriptName: String
        let title: String
        var progress: Double
    }

    private enum ChapterTarget {
        case start
        case end
        case position(Int)
        case highlight(BookHighlight)
    }

    // MARK: - Public state

    private(set) var book: Book
    @ObservationIgnored let app: AppEnvironment

    private(set) var chapters: [BookChapter] = []
    /// 本地书持久化的多级目录（EPUB nav/NCX、MOBI、PDF 大纲）；为空时目录面板回退扁平章节。
    private(set) var tocNodes: [ParsedTOCNode] = []
    /// 已折叠的目录分组行 id（纯卷/部节点）。
    private(set) var collapsedTOCRows: Set<String> = []
    private(set) var chapterIndex: Int = 0
    private(set) var chapterTitle: String = ""
    private(set) var pages: [TextPage] = []
    private(set) var pagesRevision = 0
    private(set) var pageIndex: Int = 0
    private(set) var plan: ReaderLayoutPlan
    private(set) var state: LoadState = .idle
    private(set) var isPaginating = false
    private(set) var bookmarks: [Bookmark] = []
    private(set) var imageVersion = 0
    /// 当前章节替换净化摘要（命中的规则/次数/超时），供替换预览与探针使用。
    private(set) var replaceSummary = ContentProcessor.ReplaceSummary()
    /// 本书手动标注（按章节与字符位置排序）。
    private(set) var highlights: [BookHighlight] = []
    /// 正在编辑笔记的标注与草稿。
    var noteEditingHighlight: BookHighlight?
    var noteDraft: String = ""

    // 书内搜索（范围/替换/正则默认对齐 Android：全书、替换关、正则关）
    var searchQuery: String = ""
    var searchIsRegex: Bool = false
    var searchUsesReplaceRule: Bool = false
    var searchScope: BookSearchScope = .all
    private(set) var searchPhase: SearchPhase = .idle
    private(set) var searchResults: [BookSearchMatch] = []
    private(set) var searchElapsedMilliseconds: Int = 0
    /// 当前跳转到的搜索命中（在本章页面上以黄色底纹叠加显示）。
    private(set) var searchActiveMatch: BookSearchMatch?

    /// 当前朗读片段（页面高亮 + 跟随翻页使用）。
    private(set) var aloudHighlight: ReadAloudHighlight?
    /// 朗读片段观察者令牌（退出阅读器时移除，避免已销毁页面继续收回调）。
    @ObservationIgnored private var highlightObserverToken: Int?
    /// 朗读定时选项（面板展示）。
    private(set) var readAloudTimerSelection: ReadAloudTimerOption = .off

    /// 段落模式（逐段列表 + 控制条 + VoiceOver）。
    private(set) var isParagraphMode = false
    /// 自动翻页进行中。
    private(set) var isAutoPaging = false
    /// 本书备忘内容与编辑态。
    private(set) var bookMemo: String = ""
    var memoEditing = false
    var memoDraft: String = ""

    var menuVisible = false
    var activeSheet: Sheet?
    var toast: String?
    /// 正在下载的系统字体；`nil` 表示没有进行中的下载。
    var fontDownload: FontDownloadState?
    /// 最近一次字体下载/激活失败提示（选择其它字体会清除）。
    var fontErrorMessage: String?

    // MARK: - Private

    @ObservationIgnored let imageLoader = ReaderImageLoader()
    @ObservationIgnored private let pageImageCache = NSCache<NSString, UIImage>()
    /// TextKit 排版文档缓存：键只含章节与 renderKey（不含高亮/图片版本），按当前章 ±1 淘汰。
    /// 预取与当前章各自写入独立键，不会互相覆盖；高亮变化只刷显示叠加，不使分页失效。
    @ObservationIgnored private var textDocumentCache: [TextDocumentCacheKey: ReaderTextKitDocument] = [:]
    /// 原生选字进行中：锁定卷曲/边界/点击翻页。
    private(set) var hasTextSelection = false
    /// 从选字菜单进入替换净化时预填的手动规则「查找内容」。
    var replaceSheetInitialPattern = ""
    @ObservationIgnored private var contentCache: [Int: ProcessedContent] = [:]
    @ObservationIgnored private var rawContentCache: [Int: (title: String, content: String)] = [:]
    @ObservationIgnored private var replaceSummaries: [Int: ContentProcessor.ReplaceSummary] = [:]
    /// 自动高亮规则匹配缓存（按章节）。
    @ObservationIgnored private var ruleMatchesCache: [Int: HighlightRuleEngine.ChapterResult] = [:]
    /// 渲染用高亮叠加缓存（自动规则 + 手动标注，按章节）。
    @ObservationIgnored private var overlayCache: [Int: HighlightOverlay] = [:]
    @ObservationIgnored private var plans: [ReaderColorScheme: ReaderLayoutPlan] = [:]
    @ObservationIgnored private var viewportSize: CGSize = .zero
    @ObservationIgnored private var viewportInsets: ReaderInsets = .zero
    @ObservationIgnored private var viewportHeaderGuard: ReaderHeaderGuard?
    @ObservationIgnored private var isHingedDeviceReading = false
    @ObservationIgnored private var isOuterDisplayReading = false
    private(set) var isImmersiveReading = false
    @ObservationIgnored private let networkKindProvider: @MainActor () -> ReaderNetworkKind
    /// 可注入章节正文来源，默认走 AppEnvironment；测试用它控制慢章/快章的完成顺序。
    @ObservationIgnored private let chapterContentLoader: (@MainActor (Book, BookChapter, [BookChapter]) async throws -> (title: String, content: String))?
    @ObservationIgnored private(set) var currentNetworkKind: ReaderNetworkKind = .none
    @ObservationIgnored private var networkRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var doublePage = false
    @ObservationIgnored private var hasViewport = false
    @ObservationIgnored private var pendingPosition = 0
    @ObservationIgnored private var repaginateGeneration = 0
    @ObservationIgnored private var repaginateTask: Task<Void, Never>?
    /// 后台章节加载任务及其目标章：`isPaginating` 只由最新代次释放，旧任务残留不会卡住忙碌态。
    @ObservationIgnored private var chapterLoadTask: Task<Void, Never>?
    @ObservationIgnored private var chapterLoadIndex: Int?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var fontTask: Task<Void, Never>?
    /// 最近一次页位图渲染使用的配色方案（供相邻章节边界页预渲染复用）。
    @ObservationIgnored private var activeScheme: ReaderColorScheme = .light
    @ObservationIgnored private var didStart = false
    /// 进入阅读器时携带的待执行朗读动作（执行一次后清空）。
    @ObservationIgnored private var pendingReadAloudAction: ReaderAutoReadAloudAction
    /// 本次呈现是否显式指定了起始章节（目录跳转）：此时不强制对齐朗读位置。
    @ObservationIgnored private let explicitStartChapter: Bool
    /// 跟随朗读跨章的合并任务：连续句复用同一次在途加载，避免每句都抢占章节请求。
    @ObservationIgnored private var readAloudFollowTask: Task<Void, Never>?
    /// 阅读器已退出：阻止仍在加载中的朗读启动任务在退出后开始播放。
    @ObservationIgnored private var isDismissed = false
    @ObservationIgnored private var batteryMonitoringConfigured = false
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var searchGeneration = 0
    @ObservationIgnored private var autoPageTask: Task<Void, Never>?
    @ObservationIgnored private var volumeKeyObserver: ReaderVolumeKeyObserver?

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    // MARK: - Init

    init(
        app: AppEnvironment,
        book: Book,
        startChapterIndex: Int? = nil,
        startChapterPos: Int? = nil,
        autoReadAloudAction: ReaderAutoReadAloudAction = .none,
        networkKindProvider: @escaping @MainActor () -> ReaderNetworkKind = { ReaderNetworkMonitor.shared.kind },
        chapterContentLoader: (@MainActor (Book, BookChapter, [BookChapter]) async throws -> (title: String, content: String))? = nil
    ) {
        self.app = app
        self.book = book
        self.pendingReadAloudAction = autoReadAloudAction
        self.explicitStartChapter = startChapterIndex != nil
        self.networkKindProvider = networkKindProvider
        self.chapterContentLoader = chapterContentLoader
        let targetIndex = startChapterIndex ?? book.durChapterIndex
        let sameChapter = startChapterIndex == nil || startChapterIndex == book.durChapterIndex
        let position = startChapterPos ?? (sameChapter ? book.durChapterPos : 0)
        self.chapterIndex = max(0, targetIndex)
        self.pendingPosition = max(0, position)
        self.chapterTitle = book.durChapterTitle ?? ""
        self.plan = ReaderLayoutPlan.resolve(
            config: Self.initialConfig(book: book, app: app),
            pageSize: CGSize(width: 393, height: 852),
            insets: ReaderInsets(top: 59, bottom: 34),
            scheme: .light
        )
        pageImageCache.totalCostLimit = 120 * 1024 * 1024
        pageImageCache.countLimit = 16
        imageLoader.onImageLoaded = { [weak self] in
            self?.handleRemoteImageLoaded()
        }
    }

    // MARK: - Computed

    /// 当前生效排版配置：本书开启独立配置时用本书快照，否则用全局配置。
    var config: ReadConfig {
        if book.readConfig?.useIndependentConfig == true,
           let stored = book.readConfig?.independentReadConfig {
            return stored
        }
        return app.readerConfig
    }

    private static func initialConfig(book: Book, app: AppEnvironment) -> ReadConfig {
        if book.readConfig?.useIndependentConfig == true,
           let stored = book.readConfig?.independentReadConfig {
            return stored
        }
        return app.readerConfig
    }

    var appearanceMode: AppearanceMode { app.settings.appearanceMode }

    var isDoublePage: Bool { doublePage }

    var realPageCount: Int { pages.count }

    /// 翻页单元跨度：单页模式 1 页/单元，双页模式 2 页/单元（横屏/平板按双栏跨页渲染）。
    var unitStride: Int { doublePage ? 2 : 1 }

    /// 翻页单元总数（双页模式下向上取整，最后一单元可含空白补页）。
    var unitCount: Int {
        guard !pages.isEmpty else { return 0 }
        return doublePage ? (pages.count + 1) / 2 : pages.count
    }

    /// 当前单元序号（供翻页容器定位）。
    var currentUnit: Int { pageIndex / max(1, unitStride) }

    /// 翻页容器是否应锁定用户手势（加载/重排/菜单打开时禁用卷曲与边界翻页手势）。
    var isCurlLocked: Bool { state != .ready || isPaginating || menuVisible || pages.isEmpty || hasTextSelection }

    /// 交给翻页容器的页面：双页模式下若页数为奇数，补一张空白页使左右成对。
    var displayPages: [TextPage] {
        guard doublePage, !pages.isEmpty, pages.count % 2 == 1 else { return pages }
        var result = pages
        result.append(TextPage(
            index: pages.count, text: "", title: "", chapterIndex: chapterIndex,
            height: 0, leftLineSize: 0, lines: [], doublePage: true, isChapterEnd: true
        ))
        return result
    }

    var chapterProgress: Double {
        guard !pages.isEmpty else { return 0 }
        return Double(min(pageIndex, pages.count - 1) + 1) / Double(pages.count)
    }

    var overallProgress: Double {
        let chapterPortion = Double(chapterIndex) + chapterProgress
        return min(1, max(0, chapterPortion / Double(max(1, chapters.count))))
    }

    var currentPage: TextPage? {
        guard pages.indices.contains(pageIndex) else { return nil }
        return pages[pageIndex]
    }

    /// 当前页起始字符偏移（用于配置变化/旋转后重排锚点）。
    var currentAnchorPosition: Int {
        pages.indices.contains(pageIndex) ? pages[pageIndex].chapterPosition : pendingPosition
    }

    var isMenuOpen: Bool { menuVisible }

    // MARK: - 多级目录（EPUB/MOBI/本地书）

    /// 目录列表是否倒序显示（仅影响展示顺序，不改变章节阅读顺序）。
    var isTOCReversed: Bool { book.readConfig?.reverseTocDisplay == true }

    /// 目录面板行：按显示升降序与折叠状态展平多级目录；`chapterIndex` 始终是原章节下标，与正文/缓存/书签键一致。
    var tocRows: [ReaderTOCRow] {
        let reversed = isTOCReversed
        guard !tocNodes.isEmpty else {
            let rows = chapters.enumerated().map { index, chapter in
                ReaderTOCRow(
                    id: "ch-\(chapter.index)",
                    title: chapter.title.isEmpty ? "第 \(chapter.index + 1) 章" : chapter.title,
                    depth: 0, chapterIndex: index, hasChildren: false
                )
            }
            return reversed ? Array(rows.reversed()) : rows
        }
        func walk(_ list: [ParsedTOCNode], path: [Int], depth: Int) -> [ReaderTOCRow] {
            let entries = reversed ? Array(list.enumerated().reversed()) : list.enumerated().map { $0 }
            var rows: [ReaderTOCRow] = []
            for (index, node) in entries {
                let nodePath = path + [index]
                let id = nodePath.map(String.init).joined(separator: "-")
                let hasChildren = !node.children.isEmpty
                rows.append(ReaderTOCRow(
                    id: id,
                    title: node.title.isEmpty ? "未命名章节" : node.title,
                    depth: depth,
                    chapterIndex: node.chapterIndex,
                    hasChildren: hasChildren
                ))
                if hasChildren, !collapsedTOCRows.contains(id) {
                    rows.append(contentsOf: walk(node.children, path: nodePath, depth: depth + 1))
                }
            }
            return rows
        }
        return walk(tocNodes, path: [], depth: 0)
    }

    /// 展开/折叠纯分组目录行（卷/部）。
    func toggleTOCRow(_ id: String) {
        if collapsedTOCRows.contains(id) {
            collapsedTOCRows.remove(id)
        } else {
            collapsedTOCRows.insert(id)
        }
    }

    func isTOCRowCollapsed(_ id: String) -> Bool {
        collapsedTOCRows.contains(id)
    }

    func colorScheme(systemIsDark: Bool) -> ReaderColorScheme {
        switch app.settings.appearanceMode {
        case .eink: return .eink
        case .dark: return .dark
        case .light: return .light
        case .system: return systemIsDark ? .dark : .light
        }
    }

    func renderToken(scheme: ReaderColorScheme) -> String {
        "\(plans[scheme]?.renderKey ?? plan.renderKey)#\(chapterIndex)#\(pagesRevision)#\(imageVersion)"
    }

    func palette(for scheme: ReaderColorScheme) -> ReaderPalette {
        (plans[scheme] ?? plan).palette
    }

    /// 状态栏内容是否使用深色（亮色/墨水屏纸面默认深色图标，夜间纸面默认浅色图标）。
    func prefersDarkStatusIcons(for scheme: ReaderColorScheme) -> Bool {
        switch scheme {
        case .light: config.darkStatusIcon
        case .dark: config.darkStatusIconNight
        case .eink: config.darkStatusIconEInk
        }
    }

    /// 以当前窗口安全区同步视口（旋转/分屏后尺寸变化时也会重新读取安全区）。
    func updateViewport(size: CGSize) {
        updateViewport(
            size: size,
            insets: Self.currentSafeAreaInsets(),
            isHingedDevice: isHingedDeviceReading,
            isOuterDisplay: isOuterDisplayReading
        )
    }

    static func currentSafeAreaInsets() -> UIEdgeInsets {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first,
           let window = scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first {
            return window.safeAreaInsets
        }
        return UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0)
    }

    // MARK: - Lifecycle

    /// ReaderView 出现时调用：读取目录 → 打开起始章节。
    func start() async {
        guard !didStart else { return }
        didStart = true
        // 打开另一本书时停止上一本书的朗读，避免朗读与“继续阅读”指向不同书。
        if app.readAloud.isActive, app.readAloud.bookID != book.bookUrl {
            app.readAloud.stop()
        }
        ReaderNetworkMonitor.shared.start()
        currentNetworkKind = networkKindProvider()
        if !hasViewport { applyFallbackViewport() }
        rebuildPlans()
        state = .loading
        let loaded: [BookChapter]
        do {
            loaded = try await app.readingChapters(for: book)
        } catch {
            state = .failed(Self.message(error))
            return
        }
        guard !loaded.isEmpty else {
            state = .failed("这本书没有可读章节")
            return
        }
        chapters = loaded
        tocNodes = await app.localBookTOC(for: book)
        collapsedTOCRows.removeAll()
        chapterIndex = min(max(0, chapterIndex), chapters.count - 1)
        chapterTitle = chapters[chapterIndex].title
        await loadBookmarks()
        await loadHighlights()
        await loadMemo()
        syncVolumeKeyObserver()
        bindReadAloud()
        // 按需下载的系统字体只对当前进程可见，首屏排版前先激活上次选择的字体。
        await prepareConfiguredFont()
        await loadChapter(chapterIndex, target: .position(pendingPosition), initial: true)
        syncReadAloudAfterInitialLoad()
        performPendingReadAloudActionIfNeeded()
    }

    func retry() {
        didStart = false
        Task { await start() }
    }

    /// 退出阅读时同步保存一次进度。
    /// 朗读中改用朗读位置落盘（App 层合并写入并冲刷），避免退出时的可见页把更新的朗读进度覆盖回旧页。
    func persistProgressNow() async {
        if isReadAloudActive {
            await app.flushReadAloudProgress()
            return
        }
        guard !pages.isEmpty else { return }
        let page = pages[min(max(0, pageIndex), pages.count - 1)]
        await app.saveReadingProgress(
            bookUrl: book.bookUrl,
            chapterIndex: chapterIndex,
            chapterPos: page.chapterPosition,
            chapterTitle: chapterTitle
        )
    }

    // MARK: - Viewport

    func updateViewport(size: CGSize, insets: UIEdgeInsets, isHingedDevice: Bool = false, isOuterDisplay: Bool = false) {
        guard size.width > 1, size.height > 1 else { return }
        let policy = ReaderPresentationPolicy(
            isHingedDevice: isHingedDevice, isOuterDisplay: isOuterDisplay, safeInsets: insets
        )
        let readerInsets = policy.pageInsets
        let headerGuard = policy.headerGuard
        let immersive = policy.isImmersive
        let useDouble = Self.shouldUseDoublePage(size: size, landscapeDoublePage: config.landscapeDoublePage)
        let same = hasViewport
            && abs(size.width - viewportSize.width) < 0.5
            && abs(size.height - viewportSize.height) < 0.5
            && abs(readerInsets.top - viewportInsets.top) < 0.5
            && abs(readerInsets.bottom - viewportInsets.bottom) < 0.5
            && abs(readerInsets.left - viewportInsets.left) < 0.5
            && abs(readerInsets.right - viewportInsets.right) < 0.5
            && headerGuard == viewportHeaderGuard
            && immersive == isImmersiveReading
            && isHingedDevice == isHingedDeviceReading
            && isOuterDisplay == isOuterDisplayReading
            && useDouble == doublePage
        guard !same else { return }

        let wasReady = state == .ready
        let anchor = wasReady ? currentAnchorPosition : pendingPosition
        viewportSize = size
        viewportInsets = readerInsets
        viewportHeaderGuard = headerGuard
        isImmersiveReading = immersive
        isHingedDeviceReading = isHingedDevice
        isOuterDisplayReading = isOuterDisplay
        doublePage = useDouble
        hasViewport = true
        rebuildPlans()
        guard wasReady else { return }
        scheduleRepaginate(anchor: anchor)
    }

    private func applyFallbackViewport() {
        var size = CGSize(width: 393, height: 852)
        var safe = UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first,
           let window = scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first,
           window.bounds.width > 0, window.bounds.height > 0 {
            size = window.bounds.size
            safe = window.safeAreaInsets
        }
        let policy = ReaderPresentationPolicy(
            isHingedDevice: isHingedDeviceReading, isOuterDisplay: isOuterDisplayReading, safeInsets: safe
        )
        viewportSize = size
        viewportInsets = policy.pageInsets
        viewportHeaderGuard = policy.headerGuard
        isImmersiveReading = policy.isImmersive
        doublePage = Self.shouldUseDoublePage(size: size, landscapeDoublePage: config.landscapeDoublePage)
        hasViewport = true
    }

    /// 仅横屏且排版设置开启「横屏打开双页模式」时双页；竖屏始终单页。
    static func shouldUseDoublePage(size: CGSize, landscapeDoublePage: Bool) -> Bool {
        landscapeDoublePage && size.width > size.height
    }

    // MARK: - Config

    /// 修改排版配置：立即重排当前章节并保持阅读位置。
    func updateConfig(_ mutate: (inout ReadConfig) -> Void) {
        let anchor = state == .ready ? currentAnchorPosition : pendingPosition
        if book.readConfig?.useIndependentConfig == true {
            var updated = config
            mutate(&updated)
            var bookConfig = book.readConfig ?? BookReadConfig()
            bookConfig.independentReadConfig = updated
            book.readConfig = bookConfig
            let bookUrl = book.bookUrl
            Task { await app.persistBookIndependentConfig(bookUrl: bookUrl, snapshot: updated) }
        } else {
            app.updateReaderConfig(mutate)
        }
        if hasViewport {
            doublePage = Self.shouldUseDoublePage(size: viewportSize, landscapeDoublePage: config.landscapeDoublePage)
        }
        rebuildPlans()
        pageImageCache.removeAllObjects()
        syncVolumeKeyObserver()
        guard state == .ready else { return }
        scheduleRepaginate(anchor: anchor)
    }

    func setAppearanceMode(_ mode: AppearanceMode) {
        app.updateSettings { $0.appearanceMode = mode }
    }

    /// 应用预设主题：若当前展示的已是该预设则不处理；否则写入对应方案配色并切换到白天/夜间。
    func applyThemePreset(_ preset: ReaderThemePreset, currentScheme: ReaderColorScheme) {
        if currentScheme == preset.scheme, preset.matches(config: config, scheme: currentScheme) {
            return
        }
        updateConfig { $0.apply(preset) }
        setAppearanceMode(preset.appearanceMode)
    }

    // MARK: - Fonts

    /// 选择系统字体：内置（苹方）或已激活的字体立即生效；按需字体首次使用触发下载。
    func selectFont(_ choice: ReaderFontChoice) {
        fontErrorMessage = nil
        if choice.isBuiltIn || ReaderFontLoader.isActive(choice.postScriptName) {
            fontTask?.cancel()
            fontTask = nil
            fontDownload = nil
            applyFont(choice)
            return
        }
        let postScript = choice.postScriptName
        if fontDownload?.postScriptName == postScript { return }
        fontTask?.cancel()
        fontDownload = FontDownloadState(postScriptName: postScript, title: choice.displayName, progress: 0)
        fontTask = Task { [weak self] in
            guard let self else { return }
            let ok = await ReaderFontLoader.activate(postScriptName: postScript) { state in
                Task { @MainActor in
                    self.handleFontActivation(postScript: postScript, state: state)
                }
            }
            self.finishFontActivation(postScript: postScript, success: ok)
        }
    }

    /// 启动时激活已配置的按需字体；失败不阻塞阅读（排版回退到苹方）。
    private func prepareConfiguredFont() async {
        let name = config.textFont
        guard !name.isEmpty, !ReaderFontLoader.isActive(name) else { return }
        let choice = ReaderFontCatalog.choice(for: name)
        if fontDownload == nil {
            fontDownload = FontDownloadState(postScriptName: name, title: choice.displayName, progress: 0)
        }
        let ok = await ReaderFontLoader.activate(postScriptName: name) { [weak self] state in
            Task { @MainActor [weak self] in
                self?.handleFontActivation(postScript: name, state: state)
            }
        }
        if fontDownload?.postScriptName == name { fontDownload = nil }
        if !ok {
            let message = "字体下载失败，已使用苹方"
            fontErrorMessage = message
            showToast(message)
        }
    }

    private func handleFontActivation(postScript: String, state: ReaderFontActivationState) {
        guard var download = fontDownload, download.postScriptName == postScript else { return }
        if case .downloading(let progress) = state {
            let updated = max(download.progress, progress)
            guard updated != download.progress else { return }
            download.progress = updated
            fontDownload = download
        }
    }

    private func finishFontActivation(postScript: String, success: Bool) {
        guard fontDownload?.postScriptName == postScript else { return }
        fontDownload = nil
        fontTask = nil
        guard success, let choice = ReaderFontCatalog.choices.first(where: { $0.postScriptName == postScript }) else {
            let message = "字体下载失败，请检查网络后重试"
            fontErrorMessage = message
            showToast(message)
            return
        }
        applyFont(choice)
    }

    private func applyFont(_ choice: ReaderFontChoice) {
        let target = choice.postScriptName
        guard config.textFont != target else { return }
        updateConfig { config in
            config.textFont = target
            config.titleFont = target
        }
    }

    private func rebuildPlans() {
        let config = self.config
        var resolved: [ReaderColorScheme: ReaderLayoutPlan] = [:]
        let pageSize = viewportSize.width > 1 ? viewportSize : CGSize(width: 393, height: 852)
        for scheme in ReaderColorScheme.allCases {
            resolved[scheme] = ReaderLayoutPlan.resolve(
                config: config,
                pageSize: pageSize,
                insets: viewportInsets,
                headerGuard: viewportHeaderGuard,
                doublePage: doublePage,
                scheme: scheme,
                alignsHeaderFooterToBody: isImmersiveReading,
                symmetricHeaderFooter: isHingedDeviceReading && !isOuterDisplayReading,
                requiresSystemHeader: isImmersiveReading
            )
        }
        plans = resolved
        if let light = resolved[.light] { plan = light }
        textDocumentCache.removeAll()
    }

    // MARK: - Chapter loading & pagination

    private func scheduleRepaginate(anchor: Int) {
        repaginateGeneration += 1
        let generation = repaginateGeneration
        repaginateTask?.cancel()
        chapterLoadTask?.cancel()
        chapterLoadTask = nil
        chapterLoadIndex = nil
        isPaginating = true
        repaginateTask = Task { [weak self] in
            await self?.repaginate(anchor: anchor, generation: generation)
        }
    }

    private func repaginate(anchor: Int, generation: Int) async {
        defer {
            if generation == repaginateGeneration { isPaginating = false }
        }
        let index = chapterIndex
        let layoutPlan = plan
        do {
            _ = try await processedContent(for: index)
            let newPages = textDocument(forChapter: index, renderPlan: layoutPlan, source: "pagesFor")?.pages.map(\.textPage) ?? []
            guard generation == repaginateGeneration, index == chapterIndex else { return }
            pages = newPages
            pagesRevision += 1
            pageIndex = normalizedPageIndex(pageIndex(forChapterPosition: anchor, in: newPages), count: newPages.count)
            pendingPosition = newPages.isEmpty ? 0 : newPages[pageIndex].chapterPosition
            state = .ready
            replaceSummary = replaceSummaries[index] ?? ContentProcessor.ReplaceSummary()
            bindReview()
            persistProgress()
            prefetchNeighbors(around: index, layoutPlan: layoutPlan)
        } catch {
            guard generation == repaginateGeneration else { return }
            if pages.isEmpty {
                state = .failed(Self.message(error))
            } else {
                showToast(Self.message(error))
            }
        }
    }

    /// 发起后台章节加载；新加载取消上一个未完成的跳转任务。
    /// `reuseInFlight` 为真时若同章已有在途加载则直接复用，供朗读连续句合并。
    @discardableResult
    private func startChapterLoad(_ index: Int, target: ChapterTarget, reuseInFlight: Bool = false) -> Task<Void, Never> {
        if reuseInFlight, chapterLoadIndex == index, let running = chapterLoadTask {
            return running
        }
        chapterLoadTask?.cancel()
        let task = Task { [weak self] in
            guard let self else { return }
            await self.loadChapter(index, target: target)
        }
        chapterLoadTask = task
        chapterLoadIndex = index
        return task
    }

    private func loadChapter(_ index: Int, target: ChapterTarget, initial: Bool = false) async {
        guard index >= 0, index < chapters.count else { return }
        repaginateGeneration += 1
        let generation = repaginateGeneration
        repaginateTask?.cancel()
        if initial { state = .loading }
        // isPaginating 只归最新一代操作所有：被取代的旧请求即使网络/后台处理不响应取消，
        // 也不会在新页面就绪后继续锁住翻页或推迟 sync。
        isPaginating = true
        defer {
            if generation == repaginateGeneration {
                isPaginating = false
                chapterLoadTask = nil
                chapterLoadIndex = nil
            }
        }
        do {
            let processed = try await processedContent(for: index)
            let layoutPlan = plan
            let newPages = textDocument(forChapter: index, renderPlan: layoutPlan, source: "pagesFor")?.pages.map(\.textPage) ?? []
            guard generation == repaginateGeneration else { return }
            let rawIndex: Int
            switch target {
            case .start:
                rawIndex = 0
            case .end:
                rawIndex = max(0, newPages.count - 1)
            case .position(let position):
                let clamped = min(max(0, position), processed.bodyTextLength)
                rawIndex = pageIndex(forChapterPosition: clamped, in: newPages)
            case .highlight(let highlight):
                let anchor = HighlightAnchor.reanchor(
                    text: processed.plainText, start: highlight.chapterPos,
                    end: highlight.chapterPosEnd, bookText: highlight.bookText
                )
                let position = anchor?.start ?? highlight.chapterPos
                let clamped = min(max(0, position), processed.bodyTextLength)
                rawIndex = pageIndex(forChapterPosition: clamped, in: newPages)
            }
            chapterIndex = index
            replaceSummary = replaceSummaries[index] ?? ContentProcessor.ReplaceSummary()
            chapterTitle = processed.title.isEmpty ? chapters[index].title : processed.title
            pages = newPages
            pagesRevision += 1
            pageIndex = normalizedPageIndex(rawIndex, count: newPages.count)
            pendingPosition = newPages.isEmpty ? 0 : newPages[pageIndex].chapterPosition
            state = .ready
            if initial { PerfProbe.shared.markModelReady() }
            bindReview()
            persistProgress()
            prefetchNeighbors(around: index, layoutPlan: layoutPlan)
        } catch {
            guard generation == repaginateGeneration else { return }
            if initial || pages.isEmpty {
                state = .failed(Self.message(error))
            } else {
                showToast(Self.message(error))
            }
        }
    }

    private func processedContent(for index: Int) async throws -> ProcessedContent {
        if let cached = contentCache[index] { return cached }
        guard chapters.indices.contains(index) else { throw LegadoError.reader("章节不存在") }
        let result: (title: String, content: String)
        if let chapterContentLoader {
            result = try await chapterContentLoader(book, chapters[index], chapters)
        } else {
            result = try await app.readerContent(book: book, chapter: chapters[index], chapters: chapters)
        }
        rawContentCache[index] = result
        if rawContentCache.count > 8 {
            let removable = rawContentCache.keys.filter { abs($0 - index) > 1 }.sorted { abs($0 - index) > abs($1 - index) }
            for key in removable.prefix(rawContentCache.count - 8) { rawContentCache.removeValue(forKey: key) }
        }
        let useReplace = app.bookUsesReplaceRule(book)
        let rules = useReplace ? app.replaceRules(for: book) : []
        let highlightRules = app.highlightRules(for: book)
        let bookName = book.name
        let bookAuthor = book.author
        let options = ContentProcessor.Options(
            reSegment: book.readConfig?.reSegment ?? false,
            removeDuplicateTitle: true,
            replaceRules: rules,
            bookName: book.name,
            bookAuthor: book.author
        )
        // 替换净化与自动高亮匹配都在后台完成：高亮基于净化后的标题/正文偏移。
        let combined = await app.runEngineWork { () -> (ContentProcessor.ProcessResult, HighlightRuleEngine.ChapterResult) in
            let replaceResult = ContentProcessor.processDetailed(html: result.content, title: result.title, options: options)
            let highlightResult = HighlightRuleEngine.match(
                title: replaceResult.content.title, body: replaceResult.content.plainText,
                rules: highlightRules, bookName: bookName, bookAuthor: bookAuthor
            )
            return (replaceResult, highlightResult)
        }
        let processedResult = combined.0
        let highlightResult = combined.1
        let timedOut = processedResult.replace.timedOutRuleIDs
        if !timedOut.isEmpty {
            await handleReplaceTimeouts(timedOut)
        }
        if !highlightResult.timedOutRuleIDs.isEmpty {
            await handleHighlightTimeouts(highlightResult.timedOutRuleIDs)
        }
        let processed = processedResult.content
        contentCache[index] = processed
        replaceSummaries[index] = processedResult.replace
        ruleMatchesCache[index] = highlightResult
        overlayCache[index] = HighlightOverlay(
            result: highlightResult,
            manual: extraHighlightRanges(chapterIndex: index, processed: processed)
        )
        if index == chapterIndex {
            replaceSummary = processedResult.replace
        }
        if contentCache.count > 8 {
            let removable = contentCache.keys
                .filter { abs($0 - index) > 1 }
                .sorted { abs($0 - index) > abs($1 - index) }
            for key in removable.prefix(contentCache.count - 8) {
                contentCache.removeValue(forKey: key)
            }
        }
        return processed
    }

    /// 替换规则执行超时：自动禁用并持久化，同时提示用户。
    private func handleReplaceTimeouts(_ ids: [Int64]) async {
        let names = ids.compactMap { id in app.replaceRules.first(where: { $0.id == id })?.name }.filter { !$0.isEmpty }
        await app.autoDisableReplaceRules(ids: ids)
        let label = names.first ?? "未命名规则"
        showToast("替换规则「\(label)」执行超时，已自动禁用")
    }

    /// 高亮规则执行超时：自动禁用并持久化，同时提示用户。
    private func handleHighlightTimeouts(_ ids: [Int64]) async {
        let names = ids.compactMap { id in app.highlightRules.first(where: { $0.id == id })?.name }.filter { !$0.isEmpty }
        await app.autoDisableHighlightRules(ids: ids)
        let label = names.first ?? "未命名规则"
        showToast("高亮规则「\(label)」执行超时，已自动禁用")
    }

    /// 本书手动标注在指定章节的渲染区间（按 `bookText` 锚点重定位）。
    private func manualHighlightRanges(chapterIndex: Int, processed: ProcessedContent) -> [HighlightRuleEngine.Range] {
        let plain = processed.plainText
        let bodyLength = (plain as NSString).length
        guard bodyLength > 0 else { return [] }
        var ranges: [HighlightRuleEngine.Range] = []
        for highlight in highlights where highlight.chapterIndex == chapterIndex {
            let start = max(0, min(highlight.chapterPos, bodyLength))
            let end = max(start, min(highlight.chapterPosEnd, bodyLength))
            guard let anchor = HighlightAnchor.reanchor(
                text: plain, start: start, end: end, bookText: highlight.bookText
            ), anchor.end > anchor.start, anchor.start < bodyLength else { continue }
            let style = HighlightStyle.decode(highlight.style) ?? HighlightStyle.defaultManual
            ranges.append(HighlightRuleEngine.Range(
                start: max(0, anchor.start), end: min(bodyLength, anchor.end),
                style: style, applyToTitle: false, applyToBody: true
            ))
        }
        return ranges
    }

    /// 获取/构建一页渲染用的高亮叠加（自动规则 + 手动标注）。
    private func overlay(for chapterIndex: Int, processed: ProcessedContent? = nil) -> HighlightOverlay {
        if let cached = overlayCache[chapterIndex] { return cached }
        let result = ruleMatchesCache[chapterIndex] ?? HighlightRuleEngine.ChapterResult()
        guard let content = processed ?? contentCache[chapterIndex] else {
            return HighlightOverlay(result: result)
        }
        let overlay = HighlightOverlay(
            result: result, manual: extraHighlightRanges(chapterIndex: chapterIndex, processed: content)
        )
        overlayCache[chapterIndex] = overlay
        return overlay
    }

    /// 标注/搜索/朗读高亮变化后重建叠加缓存并推进显示版本号。
    /// 只驱动 `renderToken` 刷新页面富文本叠加，不动分页文档与底图缓存，因此不重新分页。
    private func rebuildHighlightOverlays() {
        overlayCache.removeAll()
        for (index, processed) in contentCache {
            let result = ruleMatchesCache[index] ?? HighlightRuleEngine.ChapterResult()
            overlayCache[index] = HighlightOverlay(
                result: result, manual: extraHighlightRanges(chapterIndex: index, processed: processed)
            )
        }
        imageVersion += 1
    }

    /// 供 PerfProbe 压测读取已缓存章节的正文字符数与目录规模。
    func benchmarkCachedChapterInfo(_ index: Int) -> [String: Any]? {
        guard let processed = contentCache[index] else { return nil }
        return [
            "plainTextLength": (processed.plainText as NSString).length,
            "paragraphCount": processed.paragraphs.count,
            "tocCount": chapters.count,
            "chapterTitle": chapters.indices.contains(index) ? chapters[index].title : "",
        ]
    }

    /// 供 PerfProbe 直接触发高亮叠加层重建，验证 `imageVersion` 变化不再使分页文档缓存失效。
    func benchmarkRebuildHighlightOverlays() {
        rebuildHighlightOverlays()
    }

    /// 当前搜索命中在本章的页内高亮区间（黄色底纹，仅当前章）。
    private func searchHighlightRanges(chapterIndex: Int, processed: ProcessedContent) -> [HighlightRuleEngine.Range] {
        guard let match = searchActiveMatch, match.chapterIndex == chapterIndex,
              match.position >= 0, match.length > 0,
              match.position + match.length <= processed.bodyTextLength else { return [] }
        return [HighlightRuleEngine.Range(
            start: match.position, end: match.position + match.length,
            style: Self.searchHighlightStyle, applyToTitle: false, applyToBody: true
        )]
    }

    /// 当前朗读片段在本章的页内高亮区间（朗读中浅蓝底纹；标题与正文分别处理）。
    private func readAloudRanges(chapterIndex: Int, processed: ProcessedContent) -> [HighlightRuleEngine.Range] {
        guard let highlight = aloudHighlight, highlight.chapterIndex == chapterIndex, highlight.length > 0 else { return [] }
        if highlight.isTitle {
            let titleLength = (processed.title as NSString).length
            let end = min(max(0, highlight.length), titleLength)
            guard end > 0 else { return [] }
            return [HighlightRuleEngine.Range(
                start: 0, end: end, style: Self.readAloudStyle, applyToTitle: true, applyToBody: false
            )]
        }
        let bodyLength = processed.bodyTextLength
        let start = max(0, min(highlight.position, bodyLength))
        let end = max(start, min(highlight.endPosition, bodyLength))
        guard end > start else { return [] }
        return [HighlightRuleEngine.Range(
            start: start, end: end, style: Self.readAloudStyle, applyToTitle: false, applyToBody: true
        )]
    }

    /// 一页正文的附加高亮区间：手动标注（锚点重定位）+ 当前搜索命中 + 当前朗读片段。
    private func extraHighlightRanges(chapterIndex: Int, processed: ProcessedContent) -> [HighlightRuleEngine.Range] {
        manualHighlightRanges(chapterIndex: chapterIndex, processed: processed)
            + searchHighlightRanges(chapterIndex: chapterIndex, processed: processed)
            + readAloudRanges(chapterIndex: chapterIndex, processed: processed)
    }

    private struct TextDocumentCacheKey: Hashable {
        let chapterIndex: Int
        let renderKey: String
    }

    func pageIndex(forChapterPosition position: Int, in pages: [TextPage]) -> Int {
        guard !pages.isEmpty else { return 0 }
        var result = 0
        for (index, page) in pages.enumerated() where page.chapterPosition <= position {
            result = index
        }
        return result
    }

    private func chapterImages(for processed: ProcessedContent) -> [String: UIImage] {
        var map: [String: UIImage] = [:]
        for paragraph in processed.paragraphs {
            guard case .image(let src, _) = paragraph.kind, map[src] == nil else { continue }
            if let image = imageLoader.image(for: src, bookUrl: book.bookUrl) {
                map[src] = image
            }
        }
        return map
    }

    /// 当前章指定配色的 TextKit 排版文档（缓存未命中才构建，不依赖高亮版本）。
    private func textDocument(for scheme: ReaderColorScheme) -> ReaderTextKitDocument? {
        textDocument(forChapter: chapterIndex, renderPlan: plans[scheme] ?? plan, source: "displayMiss")
    }

    /// 唯一 TextKit 排版文档缓存查询/构建入口：分页、预取、显示共用。
    /// 缓存键只含 (章, renderKey)，不含高亮版本：邻章预取不会覆盖当前章文档，高亮变化也不会触发重排。
    private func textDocument(forChapter index: Int, renderPlan: ReaderLayoutPlan, source: String) -> ReaderTextKitDocument? {
        let key = TextDocumentCacheKey(chapterIndex: index, renderKey: renderPlan.renderKey)
        if let cached = textDocumentCache[key] {
            PerfProbe.shared.noteDocumentCacheHit(chapterIndex: index)
            return cached
        }
        guard let processed = contentCache[index] else { return nil }
        let buildStart = CFAbsoluteTimeGetCurrent()
        let doc = ReaderTextKitContentBuilder.build(
            processed: processed, chapterIndex: index, plan: renderPlan,
            images: chapterImages(for: processed)
        )
        PerfProbe.shared.noteDocumentBuild(
            source: source, chapterIndex: index,
            durationMs: (CFAbsoluteTimeGetCurrent() - buildStart) * 1000, pageCount: doc.pages.count
        )
        textDocumentCache[key] = doc
        // 与 contentCache 同窗口策略：只保留本次构建章 ±1，配色方案数固定故缓存天然有界。
        textDocumentCache = textDocumentCache.filter { abs($0.key.chapterIndex - index) <= 1 }
        return doc
    }

    /// 当前章手动标注在净化后正文中的锚定区间。
    private func anchoredManualHighlights(chapterIndex: Int) -> [(highlight: BookHighlight, range: NSRange)] {
        guard let processed = contentCache[chapterIndex] else { return [] }
        let plain = processed.plainText
        let bodyLength = (plain as NSString).length
        var result: [(BookHighlight, NSRange)] = []
        for highlight in highlights where highlight.chapterIndex == chapterIndex {
            let start = max(0, min(highlight.chapterPos, bodyLength))
            let end = max(start, min(highlight.chapterPosEnd, bodyLength))
            guard let anchor = HighlightAnchor.reanchor(
                text: plain, start: start, end: end, bookText: highlight.bookText
            ), anchor.end > anchor.start, anchor.start < bodyLength else { continue }
            let s = max(0, anchor.start)
            let e = min(bodyLength, anchor.end)
            guard e > s else { continue }
            result.append((highlight, NSRange(location: s, length: e - s)))
        }
        return result
    }

    /// 给翻页单元（单页或双页两栏）准备原生页面显示内容。
    func pageDisplayContents(forUnit unit: Int, scheme: ReaderColorScheme) -> [ReaderPageDisplayContent] {
        guard let doc = textDocument(for: scheme) else { return [] }
        let renderPlan = plans[scheme] ?? plan
        let stride = unitStride
        let start = unit * stride
        guard start >= 0, start < doc.pages.count else { return [] }
        let overlay = overlay(for: chapterIndex)
        let manual = anchoredManualHighlights(chapterIndex: chapterIndex).map {
            ReaderPageManualHighlight(highlight: $0.highlight, range: $0.range, style: HighlightStyle.decode($0.highlight.style) ?? HighlightStyle.defaultManual)
        }
        var result: [ReaderPageDisplayContent] = []
        for offset in 0..<stride {
            let idx = start + offset
            guard idx < doc.pages.count else { break }
            let page = doc.pages[idx]
            let styledBody = doc.styledPageBody(page: page, overlay: overlay)
            let title = page.titleAttributed.map { Self.applyingTitleOverlay($0, ranges: overlay.titleRanges) }
            let visible = min(page.visibleLength, page.displayAttributed.length)
            var offsets: [Int?] = []
            offsets.reserveCapacity(visible)
            for i in 0..<visible {
                let attrIndex = page.bodyStart + i
                if let seg = doc.mapping.segment(containing: attrIndex), let segStart = seg.chapterStart {
                    offsets.append(segStart + (attrIndex - seg.attrRange.location))
                } else {
                    offsets.append(nil)
                }
            }
            result.append(ReaderPageDisplayContent(
                chapterIndex: chapterIndex, pageIndex: idx, column: offset, scheme: scheme,
                titleAttributed: title, titleHeight: page.titleHeight,
                bodyAttributed: styledBody, visibleLength: visible, chapterOffsets: offsets,
                manualHighlights: manual, contentRect: renderPlan.geometry.contentRect(column: offset),
                bodyAvailableHeight: page.bodyAvailableHeight
            ))
        }
        return result
    }

    private static func applyingTitleOverlay(_ title: NSAttributedString, ranges: [HighlightRuleEngine.Range]) -> NSAttributedString {
        guard !ranges.isEmpty else { return title }
        let mutable = NSMutableAttributedString(attributedString: title)
        for run in ranges where run.end > run.start {
            let start = max(0, run.start)
            let end = min(mutable.length, run.end)
            guard end > start else { continue }
            let range = NSRange(location: start, length: end - start)
            ReaderTextKitDocument.applyHighlightStyle(run.style, to: mutable, range: range)
        }
        return mutable
    }

    private func normalizedPageIndex(_ index: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        var value = min(max(0, index), count - 1)
        if doublePage, value % 2 == 1 { value -= 1 }
        return max(0, value)
    }

    /// 预取相邻章节正文/分页，并预渲染边界页位图（下一章首单元 / 上一章末单元，后台绘制）。
    private func prefetchNeighbors(around index: Int, layoutPlan: ReaderLayoutPlan) {
        // Android 在章节加载/切换时触发 preDownload：当前章 ±1 之外再按 preDownloadNum 预取。
        app.scheduleAutoPreDownload(book: book, chapters: chapters, around: index)
        for target in [index + 1, index - 1] where target >= 0 && target < chapters.count {
            Task { [weak self] in
                guard let self else { return }
                do {
                    let processed = try await self.processedContent(for: target)
                    // ±1 章的原始正文也写入持久化章节缓存（仅 preDownloadNum >= 2 时）。
                    if let raw = self.rawContentCache[target] {
                        await self.app.saveAutoPreDownloadedChapter(
                            book: self.book, chapter: self.chapters[target],
                            title: raw.title, content: raw.content
                        )
                    }
                    _ = self.textDocument(forChapter: target, renderPlan: layoutPlan, source: "pagesFor")
                } catch {
                    // 预取失败不影响当前章阅读，翻页时按需加载并给出错误提示
                }
            }
        }
    }

    // MARK: - Page navigation

    /// 九宫格点击：左 1/3 上一页，右 1/3 下一页，中间切换菜单（点击已有高亮由页面文本视图先行处理）。
    func handleTap(at point: CGPoint, in size: CGSize) {
        if menuVisible {
            menuVisible = false
            return
        }
        guard state == .ready, !pages.isEmpty, !isParagraphMode else { return }
        let xRatio = point.x / max(1, size.width)
        if xRatio < 0.34 {
            if !config.disableTapTurn { goPrevPage() }
        } else if xRatio > 0.66 {
            if !config.disableTapTurn { goNextPage() }
        } else {
            menuVisible = true
        }
    }

    func toggleMenu() {
        menuVisible.toggle()
    }

    /// 从菜单打开面板：收起菜单与按钮态。
    func openSheet(_ sheet: Sheet) {
        menuVisible = false
        if sheet == .replace { replaceSheetInitialPattern = "" }
        activeSheet = sheet
    }

    /// 选字「替换净化」：打开替换面板并预填手动规则查找内容。
    func openReplaceSheet(prefilling pattern: String) {
        menuVisible = false
        replaceSheetInitialPattern = pattern
        activeSheet = .replace
    }

    func handleNativeSelectionState(_ active: Bool) {
        if hasTextSelection != active { hasTextSelection = active }
    }

    func copyNativeSelection(_ text: String) {
        UIPasteboard.general.string = text
        showToast("已复制")
    }

    /// 原生选字「高亮标记」：写入任意字符区间的手动标注；相交的旧标注按区间归一（覆盖/拆分）。
    func applyNativeHighlight(range: NSRange, style: HighlightStyle, text: String) async {
        guard let processed = contentCache[chapterIndex], range.length > 0 else { return }
        let plain = processed.plainText
        let bodyLength = (plain as NSString).length
        let clampedStart = max(0, min(range.location, bodyLength))
        let clampedEnd = max(clampedStart, min(range.location + range.length, bodyLength))
        guard clampedEnd > clampedStart else { return }
        let selection = NSRange(location: clampedStart, length: clampedEnd - clampedStart)
        let existing = anchoredManualHighlights(chapterIndex: chapterIndex)
        let overlapped = existing.filter { NSIntersectionRange($0.range, selection).length > 0 }
        let exact = overlapped.first { $0.range == selection }
        do {
            for item in overlapped {
                try await replaceManualHighlightWithRemainder(item.highlight, anchored: item.range, subtracting: selection)
            }
            let bookText = (plain as NSString).substring(with: selection)
            let newID = "\(book.bookUrl)|\(chapterIndex)|\(selection.location)|\(selection.location + selection.length)"
            let highlight = BookHighlight(
                bookUrl: book.bookUrl, bookName: book.name, bookAuthor: book.author,
                chapterIndex: chapterIndex,
                chapterName: chapters.indices.contains(chapterIndex) ? chapters[chapterIndex].title : chapterTitle,
                chapterUrl: chapters.indices.contains(chapterIndex) ? chapters[chapterIndex].url : nil,
                chapterPos: selection.location, chapterPosEnd: selection.location + selection.length,
                bookText: bookText.isEmpty ? text : bookText,
                style: style.jsonString(), note: exact?.highlight.note, layoutTitleLength: nil,
                time: Int64(Date().timeIntervalSince1970 * 1000), id: newID
            )
            try await app.saveHighlight(highlight)
            await loadHighlights()
            rebuildHighlightOverlays()
            showToast(exact == nil ? "已添加标注" : "已更新标注")
        } catch {
            showToast("标注保存失败")
        }
    }

    /// 原生选字「删除标记」：凡与选区相交的手动标注（含其上笔记）整条删除，不再按选区截断拆分。
    func deleteNativeHighlights(intersecting range: NSRange) async {
        guard let processed = contentCache[chapterIndex], range.length > 0 else { return }
        let plain = processed.plainText
        let bodyLength = (plain as NSString).length
        let clampedStart = max(0, min(range.location, bodyLength))
        let clampedEnd = max(clampedStart, min(range.location + range.length, bodyLength))
        let target = NSRange(location: clampedStart, length: clampedEnd - clampedStart)
        guard target.length > 0 else { return }
        let overlapped = anchoredManualHighlights(chapterIndex: chapterIndex)
            .filter { NSIntersectionRange($0.range, target).length > 0 }
        var seen = Set<String>()
        let ids = overlapped.compactMap { item -> String? in
            let id = item.highlight.id ?? "\(item.highlight.bookUrl)|\(item.highlight.chapterIndex)|\(item.highlight.chapterPos)|\(item.highlight.chapterPosEnd)"
            return seen.insert(id).inserted ? id : nil
        }
        guard !ids.isEmpty else { return }
        do {
            for id in ids {
                try await app.deleteHighlight(id: id)
            }
            await loadHighlights()
            rebuildHighlightOverlays()
            showToast(ids.count > 1 ? "已删除 \(ids.count) 条标记" : "已删除标记")
        } catch {
            // 部分删除已落库时同步一次 UI，避免残留已删标注
            await loadHighlights()
            rebuildHighlightOverlays()
            showToast("删除标注失败")
        }
    }

    func recolorNativeHighlight(_ highlight: BookHighlight, style: HighlightStyle) async {
        await updateHighlightStyle(style, for: highlight)
    }

    /// 新增高亮覆盖旧标注时的归一拆分：去掉选区 `cut`，必要时写入左右剩余片段（笔记归左侧）。
    /// 仅 `applyNativeHighlight` 使用；删除标记走整条删除，不经过这里。
    private func replaceManualHighlightWithRemainder(_ highlight: BookHighlight, anchored: NSRange, subtracting cut: NSRange) async throws {
        if let oldID = highlight.id {
            try await app.deleteHighlight(id: oldID)
        }
        guard let processed = contentCache[chapterIndex] else { return }
        let plain = processed.plainText
        let aStart = anchored.location
        let aEnd = anchored.location + anchored.length
        let cStart = cut.location
        let cEnd = cut.location + cut.length
        var fragments: [(NSRange, String?)] = []
        if aStart < cStart {
            let left = NSRange(location: aStart, length: min(aEnd, cStart) - aStart)
            if left.length > 0 { fragments.append((left, highlight.note)) }
        }
        if cEnd < aEnd {
            let right = NSRange(location: max(aStart, cEnd), length: aEnd - max(aStart, cEnd))
            if right.length > 0 { fragments.append((right, nil)) }
        }
        for (range, note) in fragments {
            var fragment = highlight
            fragment.chapterPos = range.location
            fragment.chapterPosEnd = range.location + range.length
            fragment.bookText = (plain as NSString).substring(with: range)
            fragment.note = note
            fragment.id = "\(book.bookUrl)|\(chapterIndex)|\(range.location)|\(range.location + range.length)"
            try await app.saveHighlight(fragment)
        }
    }

    /// 翻页容器（手势卷曲）完成翻页后回调，参数为当前展示的左侧页索引。
    func containerDidChangePage(_ displayIndex: Int) {
        guard state == .ready, !pages.isEmpty else { return }
        let target = normalizedPageIndex(displayIndex, count: pages.count)
        guard target != pageIndex else { return }
        pageIndex = target
        pendingPosition = pages[target].chapterPosition
        persistProgress()
        readAloudManualPageChanged()
    }

    func goNextPage() {
        guard state == .ready, !pages.isEmpty else { return }
        let step = doublePage ? 2 : 1
        if pageIndex + step < pages.count {
            pageIndex = normalizedPageIndex(pageIndex + step, count: pages.count)
            pendingPosition = pages[pageIndex].chapterPosition
            persistProgress()
            readAloudManualPageChanged()
        } else {
            detachReadAloudForManualNavigation()
            guard chapterIndex + 1 < chapters.count else { showToast("已是最后一章"); return }
            startChapterLoad(chapterIndex + 1, target: .start)
        }
    }

    func goPrevPage() {
        guard state == .ready, !pages.isEmpty else { return }
        let step = doublePage ? 2 : 1
        if pageIndex - step >= 0 {
            pageIndex = normalizedPageIndex(pageIndex - step, count: pages.count)
            pendingPosition = pages[pageIndex].chapterPosition
            persistProgress()
            readAloudManualPageChanged()
        } else {
            detachReadAloudForManualNavigation()
            guard chapterIndex - 1 >= 0 else { showToast("已是第一章"); return }
            startChapterLoad(chapterIndex - 1, target: .end)
        }
    }

    func goNextChapter() {
        guard chapterIndex + 1 < chapters.count else { showToast("已是最后一章"); return }
        detachReadAloudForManualNavigation()
        startChapterLoad(chapterIndex + 1, target: .start)
    }

    func goPrevChapter() {
        guard chapterIndex - 1 >= 0 else { showToast("已是第一章"); return }
        detachReadAloudForManualNavigation()
        startChapterLoad(chapterIndex - 1, target: .start)
    }

    /// 跳转章节（可带章节内字符偏移）。
    func jumpToChapter(_ index: Int, position: Int = 0) {
        activeSheet = nil
        menuVisible = false
        detachReadAloudForManualNavigation()
        guard chapters.indices.contains(index) else { return }
        if index == chapterIndex, state == .ready {
            jumpToPosition(position)
            return
        }
        startChapterLoad(index, target: .position(position))
    }

    /// 跳转当前章节内的字符偏移。
    func jumpToPosition(_ position: Int) {
        guard state == .ready, !pages.isEmpty else { return }
        detachReadAloudForManualNavigation()
        let idx = pageIndex(forChapterPosition: max(0, position), in: pages)
        pageIndex = normalizedPageIndex(idx, count: pages.count)
        pendingPosition = pages[pageIndex].chapterPosition
        persistProgress()
    }

    /// 章节内按页跳转（进度条）。
    /// 拖动进度条实时跳页时传 `persist: false`，松手后再统一持久化，避免连续落盘。
    func jumpToPage(_ index: Int, persist: Bool = true) {
        guard state == .ready, !pages.isEmpty else { return }
        detachReadAloudForManualNavigation()
        pageIndex = normalizedPageIndex(index, count: pages.count)
        pendingPosition = pages[pageIndex].chapterPosition
        if persist { persistProgress() }
    }

    private func persistProgress() {
        guard state == .ready, !pages.isEmpty else { return }
        let page = pages[min(max(0, pageIndex), pages.count - 1)]
        pendingPosition = page.chapterPosition
        let index = chapterIndex
        let title = chapterTitle
        Task { await app.saveReadingProgress(bookUrl: book.bookUrl, chapterIndex: index, chapterPos: page.chapterPosition, chapterTitle: title) }
    }

    // MARK: - Replace rules

    var useReplaceRuleEnabled: Bool { app.bookUsesReplaceRule(book) }

    /// 本章命中替换规则的条数（标题/正文去重）与总替换次数，供状态探针使用。
    var replaceHitRuleCount: Int {
        Set(replaceSummary.titleRuleIDs + replaceSummary.contentRuleIDs).count
    }

    var replaceMatchCount: Int {
        replaceSummary.titleMatches.values.reduce(0, +) + replaceSummary.contentMatches.values.reduce(0, +)
    }

    /// Toggle whether this book uses replace rules, then re-paginate the current chapter in place.
    func setUseReplaceRule(_ enabled: Bool) async {
        guard enabled != useReplaceRuleEnabled else { return }
        do {
            if let updated = try await app.setBookUseReplaceRule(bookUrl: book.bookUrl, enabled: enabled) {
                book = updated
            }
            await reloadCurrentChapterForReplaceChange()
        } catch {
            showToast("保存失败")
        }
    }

    /// Clear content/page caches and re-paginate the current chapter at the same reading anchor.
    func reloadCurrentChapterForReplaceChange() async {
        let anchor = state == .ready ? currentAnchorPosition : pendingPosition
        rawContentCache.removeAll()
        contentCache.removeAll()
        textDocumentCache.removeAll()
        replaceSummaries.removeAll()
        ruleMatchesCache.removeAll()
        overlayCache.removeAll()
        pageImageCache.removeAllObjects()
        imageVersion += 1
        guard state == .ready, !pages.isEmpty else { return }
        await loadChapter(chapterIndex, target: .position(anchor))
    }

    /// Raw chapter content (for the replace preview comparison); cached when available.
    func rawChapterContent() async -> (title: String, content: String)? {
        guard chapters.indices.contains(chapterIndex) else { return nil }
        if let cached = rawContentCache[chapterIndex] { return cached }
        guard let raw = try? await app.readerContent(book: book, chapter: chapters[chapterIndex], chapters: chapters) else {
            return nil
        }
        rawContentCache[chapterIndex] = raw
        return raw
    }

    /// Re-run purification for the current chapter with `excludedRuleIDs` temporarily skipped.
    func previewReplace(excluding excludedRuleIDs: Set<Int64> = []) async -> ReplacePreviewResult? {
        guard let raw = await rawChapterContent() else { return nil }
        let allRules = app.replaceRules(for: book)
        let useReplace = useReplaceRuleEnabled
        let manualIDs = Set(book.readConfig?.manualReplaceRuleIds ?? [])
        let reSegment = book.readConfig?.reSegment ?? false
        let activeRules = useReplace ? allRules.filter { !excludedRuleIDs.contains($0.id) } : []

        let originalResult = await app.runEngineWork {
            ContentProcessor.processDetailed(
                html: raw.content, title: raw.title,
                options: ContentProcessor.Options(reSegment: reSegment, removeDuplicateTitle: true)
            )
        }
        let replacedResult: ContentProcessor.ProcessResult
        if activeRules.isEmpty {
            replacedResult = originalResult
        } else {
            let options = ContentProcessor.Options(
                reSegment: reSegment, removeDuplicateTitle: true,
                replaceRules: activeRules, bookName: book.name, bookAuthor: book.author
            )
            replacedResult = await app.runEngineWork {
                ContentProcessor.processDetailed(html: raw.content, title: raw.title, options: options)
            }
        }
        let timedOut = replacedResult.replace.timedOutRuleIDs
        if !timedOut.isEmpty {
            // 与正文加载一致：超时规则真正禁用并持久化，避免每次预览重复触发慢正则。
            await handleReplaceTimeouts(timedOut)
        }

        let applicable = ReplaceRuleEngine.ordered(allRules).filter { rule in
            ReplaceRuleEngine.isApplicable(rule, target: .title, bookName: book.name, bookAuthor: book.author)
                || ReplaceRuleEngine.isApplicable(rule, target: .content, bookName: book.name, bookAuthor: book.author)
        }
        var matches = replacedResult.replace.titleMatches
        for (key, value) in replacedResult.replace.contentMatches {
            matches[key, default: 0] += value
        }
        let applied = Set(replacedResult.replace.titleRuleIDs + replacedResult.replace.contentRuleIDs)
        return ReplacePreviewResult(
            originalTitle: originalResult.content.title,
            title: replacedResult.content.title,
            originalText: originalResult.content.plainText,
            replacedText: replacedResult.content.plainText,
            rules: applicable,
            appliedRuleIDs: applied,
            matches: matches,
            timedOutRuleIDs: Set(replacedResult.replace.timedOutRuleIDs),
            manualRuleIDs: manualIDs,
            excludedRuleIDs: excludedRuleIDs,
            useReplaceRule: useReplace
        )
    }

    /// Add a per-book manual replace rule. Returns an error message, or nil on success.
    func addManualReplaceRule(
        pattern: String, replacement: String, isRegex: Bool,
        scopeTitle: Bool = true, scopeContent: Bool = true
    ) async -> String? {
        if let error = ReplaceRuleEngine.validationError(pattern: pattern, isRegex: isRegex) {
            return error
        }
        let rule = ReplaceRule(
            id: 0, name: "手动替换", pattern: pattern, replacement: replacement,
            isRegex: isRegex, scopeTitle: scopeTitle, scopeContent: scopeContent,
            isEnabled: true, timeoutMillisecond: 2000, order: 0
        )
        do {
            _ = try await app.saveManualReplaceRule(rule, bookUrl: book.bookUrl)
            if let updated = try? await app.requireStore().book(bookUrl: book.bookUrl) {
                book = updated
            }
            await reloadCurrentChapterForReplaceChange()
            return nil
        } catch {
            return "保存失败"
        }
    }

    /// Delete a per-book manual replace rule.
    func deleteManualReplaceRule(id: Int64) async {
        do {
            try await app.deleteManualReplaceRule(id: id, bookUrl: book.bookUrl)
            if let updated = try? await app.requireStore().book(bookUrl: book.bookUrl) {
                book = updated
            }
            await reloadCurrentChapterForReplaceChange()
        } catch {
            showToast("删除失败")
        }
    }

    // MARK: - Highlights

    /// 当前章节的手动标注条数（探针用）。
    var currentHighlightCount: Int {
        highlights.filter { $0.chapterIndex == chapterIndex }.count
    }

    /// 当前章节自动高亮规则命中次数（探针用）。
    var ruleHighlightMatchCount: Int {
        ruleMatchesCache[chapterIndex]?.matchCount ?? 0
    }

    func loadHighlights() async {
        highlights = await app.highlights(for: book.bookUrl)
    }

    func deleteHighlight(_ highlight: BookHighlight) async {
        await removeHighlight(highlight, toast: "已删除标注")
    }

    private func removeHighlight(_ highlight: BookHighlight, toast message: String) async {
        guard let id = highlight.id else { return }
        do {
            try await app.deleteHighlight(id: id)
            await loadHighlights()
            rebuildHighlightOverlays()
            showToast(message)
        } catch {
            showToast("删除标注失败")
        }
    }

    /// 点击已有标注后切换样式（调色条）。
    func updateHighlightStyle(_ style: HighlightStyle, for highlight: BookHighlight) async {
        var updated = highlight
        updated.style = style.jsonString()
        await persistHighlightUpdate(updated, toast: "已更换标注样式")
    }

    private func persistHighlightUpdate(_ highlight: BookHighlight, toast message: String) async {
        do {
            try await app.saveHighlight(highlight)
            await loadHighlights()
            rebuildHighlightOverlays()
            showToast(message)
            if noteEditingHighlight?.id == highlight.id, let latest = highlights.first(where: { $0.id == highlight.id }) {
                noteEditingHighlight = latest
            }
        } catch {
            showToast("标注保存失败")
        }
    }

    func startNoteEditing(_ highlight: BookHighlight) {
        noteEditingHighlight = highlight
        noteDraft = highlight.note ?? ""
    }

    func cancelNoteEditing() {
        noteEditingHighlight = nil
        noteDraft = ""
    }

    /// 保存笔记：非空则仅更新笔记；清空已有笔记保存视为「删笔记」，连同底色标记一起删除。
    func saveNoteEditing() {
        guard let highlight = noteEditingHighlight else { return }
        let text = noteDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            let hadNote = !(highlight.note ?? "").isEmpty
            cancelNoteEditing()
            if hadNote {
                Task { await removeHighlight(highlight, toast: "已删除笔记和标记") }
            }
            return
        }
        var updated = highlight
        updated.note = text
        noteEditingHighlight = nil
        noteDraft = ""
        Task { await persistHighlightUpdate(updated, toast: "笔记已保存") }
    }

    /// 在笔记弹窗显式删除笔记：与清空笔记保存一致，连同底色标记一起删除。
    func deleteNoteEditing() {
        guard let highlight = noteEditingHighlight else { return }
        cancelNoteEditing()
        Task { await removeHighlight(highlight, toast: "已删除笔记和标记") }
    }

    func copyHighlightText(_ text: String) {
        UIPasteboard.general.string = text
        showToast("已复制到剪贴板")
    }

    func jumpToHighlight(_ highlight: BookHighlight) {
        activeSheet = nil
        menuVisible = false
        guard chapters.indices.contains(highlight.chapterIndex) else { return }
        if highlight.chapterIndex == chapterIndex, state == .ready {
            jumpToPosition(resolvedHighlightPosition(highlight))
            return
        }
        startChapterLoad(highlight.chapterIndex, target: .highlight(highlight))
    }

    private func resolvedHighlightPosition(_ highlight: BookHighlight) -> Int {
        guard let processed = contentCache[highlight.chapterIndex] else { return highlight.chapterPos }
        let anchor = HighlightAnchor.reanchor(
            text: processed.plainText, start: highlight.chapterPos,
            end: highlight.chapterPosEnd, bookText: highlight.bookText
        )
        return anchor?.start ?? highlight.chapterPos
    }

    // MARK: - Book search

    /// 搜索命中在当前页的标色（半透明琥珀底纹，区别于手动标注的 5 色）。
    private static let searchHighlightStyle = HighlightStyle(fill: 0x99FFD54F, fillShape: "rounded")

    /// 当前搜索结果数（供面板与探针使用）。
    var searchResultCount: Int { searchResults.count }

    /// 启动后台书内搜索（自动取消上一次未完成任务）。
    func startSearch() {
        searchTask?.cancel()
        searchTask = Task { [weak self] in
            await self?.performSearch()
        }
    }

    /// 停止进行中的搜索，保留已找到的结果。
    func cancelSearch() {
        searchTask?.cancel()
        searchTask = nil
        guard case .searching = searchPhase else { return }
        searchPhase = searchResults.isEmpty ? .idle : .finished
    }

    /// 清空搜索条件与结果，并移除页内搜索高亮。
    func clearSearch() {
        searchTask?.cancel()
        searchTask = nil
        searchGeneration += 1
        searchQuery = ""
        searchResults = []
        searchPhase = .idle
        searchElapsedMilliseconds = 0
        if searchActiveMatch != nil {
            searchActiveMatch = nil
            rebuildHighlightOverlays()
        }
    }

    /// 书内搜索主流程：逐章取正文 →（可选）应用替换净化 → 匹配 → 按范围过滤；测试可直接 await。
    func performSearch() async {
        searchGeneration += 1
        let generation = searchGeneration
        let query = searchQuery
        let isRegex = searchIsRegex
        let scope = searchScope
        let useReplace = searchUsesReplaceRule
        if let error = BookSearchEngine.validationError(pattern: query, isRegex: isRegex) {
            searchTask = nil
            searchResults = []
            searchPhase = .failed(error)
            return
        }
        guard !chapters.isEmpty else {
            searchTask = nil
            searchResults = []
            searchPhase = .failed("没有可搜索的章节")
            return
        }
        if searchActiveMatch != nil {
            searchActiveMatch = nil
            rebuildHighlightOverlays()
        }
        let anchor: BookSearchAnchor? = scope == .all
            ? nil
            : BookSearchAnchor(chapterIndex: chapterIndex, position: currentAnchorPosition)
        searchResults = []
        searchElapsedMilliseconds = 0
        searchPhase = .searching(done: 0, total: chapters.count)
        let started = CFAbsoluteTimeGetCurrent()
        let rules = useReplace ? app.replaceRules(for: book) : []
        let options = BookSearchOptions(isRegex: isRegex, scope: scope, anchor: anchor)
        let indices: [Int]
        switch scope {
        case .all:
            indices = Array(chapters.indices)
        case .down:
            let first = min(max(0, anchor?.chapterIndex ?? 0), chapters.count - 1)
            indices = Array(first..<chapters.count)
        case .up:
            let last = min(max(0, anchor?.chapterIndex ?? chapters.count - 1), chapters.count - 1)
            indices = Array((0...last).reversed())
        }
        let reSegment = book.readConfig?.reSegment ?? false
        let bookName = book.name
        let bookAuthor = book.author
        var collected: [BookSearchMatch] = []
        var scanned = 0
        for index in indices {
            guard !Task.isCancelled, generation == searchGeneration else { return }
            let chapter = chapters[index]
            let chapterTitle = chapter.title
            do {
                let raw = try await app.readerContent(book: book, chapter: chapter, chapters: chapters)
                guard !Task.isCancelled, generation == searchGeneration else { return }
                let outcome = await app.runEngineWork { () -> (ContentProcessor.ProcessResult, [BookSearchMatch]) in
                    let processedResult = ContentProcessor.processDetailed(
                        html: raw.content, title: raw.title,
                        options: ContentProcessor.Options(
                            reSegment: reSegment, removeDuplicateTitle: true,
                            replaceRules: rules, bookName: bookName, bookAuthor: bookAuthor
                        )
                    )
                    let processed = processedResult.content
                    let matches = BookSearchEngine.search(
                        text: processed.plainText, chapterIndex: index,
                        chapterTitle: processed.title.isEmpty ? chapterTitle : processed.title,
                        query: query, isRegex: isRegex
                    )
                    return (processedResult, matches)
                }
                guard !Task.isCancelled, generation == searchGeneration else { return }
                if !outcome.0.replace.timedOutRuleIDs.isEmpty {
                    await handleReplaceTimeouts(outcome.0.replace.timedOutRuleIDs)
                }
                collected.append(contentsOf: BookSearchEngine.select(outcome.1, options: options))
                scanned += 1
                searchResults = collected
                searchPhase = .searching(done: scanned, total: indices.count)
            } catch {
                guard generation == searchGeneration else { return }
                searchResults = collected
                searchElapsedMilliseconds = Int(((CFAbsoluteTimeGetCurrent() - started) * 1000).rounded())
                searchPhase = .failed(Self.message(error))
                searchTask = nil
                return
            }
        }
        guard generation == searchGeneration else { return }
        searchResults = collected
        searchElapsedMilliseconds = Int(((CFAbsoluteTimeGetCurrent() - started) * 1000).rounded())
        searchPhase = .finished
        searchTask = nil
    }

    /// 跳转到搜索结果：同章直接定位，跨章加载后定位；命中在当前章页面以黄色底纹标出。
    func jumpToSearchMatch(_ match: BookSearchMatch) {
        activeSheet = nil
        menuVisible = false
        guard chapters.indices.contains(match.chapterIndex) else { return }
        searchActiveMatch = match
        rebuildHighlightOverlays()
        if match.chapterIndex == chapterIndex, state == .ready, !pages.isEmpty {
            jumpToPosition(match.position)
            return
        }
        startChapterLoad(match.chapterIndex, target: .position(match.position))
    }

    // MARK: - 自动翻页 / 音量键 / 交互开关

    func toggleAutoPage() {
        if isAutoPaging { stopAutoPage(toast: true) } else { startAutoPage() }
    }

    func startAutoPage() {
        guard !isParagraphMode, state == .ready, !pages.isEmpty else { return }
        isAutoPaging = true
        autoPageTask?.cancel()
        autoPageTask = Task { [weak self] in
            await self?.runAutoPageLoop()
        }
        showToast("自动翻页已开启（每 \(max(1, min(120, config.autoPageInterval))) 秒）")
    }

    func stopAutoPage(toast: Bool = false) {
        let wasActive = isAutoPaging
        isAutoPaging = false
        autoPageTask?.cancel()
        autoPageTask = nil
        if toast, wasActive { showToast("自动翻页已停止") }
    }

    private func runAutoPageLoop() async {
        while !Task.isCancelled, isAutoPaging {
            let interval = max(1, min(120, config.autoPageInterval))
            try? await Task.sleep(for: .seconds(interval))
            guard !Task.isCancelled, isAutoPaging else { return }
            guard state == .ready, !isPaginating, !menuVisible, activeSheet == nil, !isParagraphMode else { continue }
            let step = doublePage ? 2 : 1
            if pageIndex + step < pages.count || chapterIndex + 1 < chapters.count {
                goNextPage()
            } else {
                stopAutoPage()
                showToast("已到全书末尾，自动翻页已停止")
                return
            }
        }
    }

    /// 音量键翻页（音量上=上一页，音量下=下一页），仅在配置开启时生效。
    func handleVolumeKey(up: Bool) {
        guard config.volumeKeyPage, state == .ready, !isParagraphMode, activeSheet == nil, !menuVisible else { return }
        if up { goPrevPage() } else { goNextPage() }
    }

    private func syncVolumeKeyObserver() {
        if config.volumeKeyPage {
            guard volumeKeyObserver == nil else { return }
            let observer = ReaderVolumeKeyObserver()
            observer.start { [weak self] up in
                Task { @MainActor [weak self] in self?.handleVolumeKey(up: up) }
            }
            volumeKeyObserver = observer
        } else {
            volumeKeyObserver?.stop()
            volumeKeyObserver = nil
        }
    }

    /// 退出阅读器时停止自动翻页、释放音量键监听；朗读由 App 层章节来源继续驱动，不随页面退出停止。
    func suspendForDismiss() {
        isDismissed = true
        networkRefreshTask?.cancel()
        networkRefreshTask = nil
        stopAutoPage()
        volumeKeyObserver?.stop()
        volumeKeyObserver = nil
        review.cancelAll()
        app.cancelAutoPreDownload()
        readAloudFollowTask?.cancel()
        readAloudFollowTask = nil
        chapterLoadTask?.cancel()
        chapterLoadTask = nil
        chapterLoadIndex = nil
        if let token = highlightObserverToken {
            app.readAloud.removeHighlightObserver(token)
            highlightObserverToken = nil
        }
    }

    // MARK: - 段评（Phase 9）

    /// 段评状态机：章节统计 / 段落详情 / 回复 / 点赞点踩 / 发评 / 删除。
    @ObservationIgnored let review = ReaderReviewModel()

    /// 当前书源（本地书无书源）。
    var bookSource: BookSource? {
        guard !book.isLocal else { return nil }
        return app.source(for: book.origin)
    }

    /// 当前书源是否配置了段评统计（声明式规则或 JS 单文件源）。
    var reviewConfigured: Bool { review.isConfigured }

    /// 交给当前翻页单元展示的页（单页 1 张 / 双页 2 张，按列顺序）。
    var currentDisplayPages: [TextPage] {
        let display = displayPages
        let stride = max(1, unitStride)
        let start = currentUnit * stride
        guard start >= 0, start < display.count else { return [] }
        return Array(display[start..<min(display.count, start + stride)])
    }

    /// 当前页可见段落上的段评图标锚点；图标绘制在右侧留白区，**不参与分页、不挤压正文**。
    var reviewAnchors: [ReviewIconAnchor] {
        guard state == .ready, !isParagraphMode, !menuVisible, !isPaginating,
              activeSheet == nil, review.hasSummary else { return [] }
        let pages = currentDisplayPages
        guard !pages.isEmpty else { return [] }
        return ReaderReviewLayout.anchors(
            pages: pages, plan: plan, summary: review.summary,
            iconSide: ReaderReviewLayout.iconSide(scale: config.reviewIconScale)
        )
    }

    /// 章节切换（或重排完成）后绑定当前段评章节；未配置段评的书源保持 idle 且不发请求。
    private func bindReview() {
        guard chapters.indices.contains(chapterIndex) else { return }
        review.configure(webBook: app.webBook)
        review.bind(source: bookSource, book: book, chapter: chapters[chapterIndex])
    }

    /// 点击段评图标：打开该段详情并弹出段评面板。
    func openReview(anchor: ReviewIconAnchor) {
        review.openDetail(paraIndex: anchor.paraIndex, paraData: anchor.paraData, count: anchor.count)
        menuVisible = false
        activeSheet = .reviews
    }

    /// 菜单入口：打开本章段评概览。
    func openReviewOverview() {
        review.closeDetail()
        openSheet(.reviews)
    }

    // MARK: - 段落模式

    /// 当前章可显示的文本段落（逐段模式数据源；不含图片段）。
    var currentParagraphs: [ContentParagraph] {
        contentCache[chapterIndex]?.paragraphs.filter(\.isText) ?? []
    }

    func toggleParagraphMode() {
        if isParagraphMode { exitParagraphMode() } else { enterParagraphMode() }
    }

    func enterParagraphMode() {
        guard state == .ready, !pages.isEmpty else { return }
        stopAutoPage()
        activeSheet = nil
        menuVisible = false
        isParagraphMode = true
    }

    func exitParagraphMode() {
        isParagraphMode = false
    }

    /// 段落模式点击某段：同步阅读位置（退出后落在此段所在页）。
    func selectParagraph(_ paragraph: ContentParagraph) {
        guard isParagraphMode, state == .ready else { return }
        jumpToPosition(paragraph.utf16Offset)
    }

    func paragraphModeNextChapter() {
        guard chapterIndex + 1 < chapters.count else { showToast("已是最后一章"); return }
        startChapterLoad(chapterIndex + 1, target: .start)
    }

    func paragraphModePrevChapter() {
        guard chapterIndex > 0 else { showToast("已是第一章"); return }
        startChapterLoad(chapterIndex - 1, target: .start)
    }

    // MARK: - 本书独立配置 / 目录反转 / 备忘

    var usesIndependentConfig: Bool { book.readConfig?.useIndependentConfig == true }

    /// 开启/关闭本书独立排版：开启时快照当前全局配置，之后本书修改仅写本书、不影响全局。
    func setUsesIndependentConfig(_ enabled: Bool) async {
        var bookConfig = book.readConfig ?? BookReadConfig()
        let anchor = state == .ready ? currentAnchorPosition : pendingPosition
        bookConfig.useIndependentConfig = enabled
        if enabled { bookConfig.independentReadConfig = app.readerConfig }
        book.readConfig = bookConfig
        rebuildPlans()
        pageImageCache.removeAllObjects()
        if state == .ready { scheduleRepaginate(anchor: anchor) }
        _ = try? await app.setBookUseIndependentConfig(bookUrl: book.bookUrl, enabled: enabled, snapshot: app.readerConfig)
        showToast(enabled ? "已启用本书独立排版" : "已恢复使用全局排版")
    }

    /// 切换目录列表升降序显示：只改展示顺序，不重排章节、不重载正文、不动阅读进度。
    func toggleReverseToc() async {
        let enabled = !isTOCReversed
        var bookConfig = book.readConfig ?? BookReadConfig()
        bookConfig.reverseTocDisplay = enabled
        book.readConfig = bookConfig
        _ = try? await app.saveBookReadConfig(bookUrl: book.bookUrl) { $0.reverseTocDisplay = enabled }
    }

    func loadMemo() async {
        bookMemo = (await app.memo(bookUrl: book.bookUrl))?.content ?? ""
    }

    func startMemoEditing() {
        memoDraft = bookMemo
        memoEditing = true
        activeSheet = nil
        menuVisible = false
    }

    func cancelMemoEditing() {
        memoEditing = false
        memoDraft = ""
    }

    func saveMemoEditing() {
        let content = memoDraft
        let memo = BookMemo(
            bookUrl: book.bookUrl, content: content,
            updatedAt: Int64(Date().timeIntervalSince1970 * 1000)
        )
        bookMemo = content
        memoEditing = false
        Task {
            do {
                try await app.saveMemo(memo)
                showToast("本书备忘已保存")
            } catch {
                showToast("备忘保存失败")
            }
        }
    }

    // MARK: - Read aloud（听书 / TTS）

    /// 朗读中当前语句的页内高亮（半透明浅蓝底纹，区别于搜索琥珀与手动标注 5 色）。
    private static let readAloudStyle = HighlightStyle(fill: 0x6681D4FA, fillShape: "rounded")

    var isReadingAloudThisBook: Bool { app.readAloud.bookID == book.bookUrl }
    var isReadAloudActive: Bool { isReadingAloudThisBook && app.readAloud.isActive }
    var isReadAloudPlaying: Bool { isReadingAloudThisBook && app.readAloud.isPlaying }
    var followReadAloud: Bool { isReadingAloudThisBook ? app.readAloud.followReadAloudPosition : true }
    /// 朗读中但已脱离跟随（手动翻页）时显示「回到朗读位置 / 从当前页朗读」快捷条。
    var showsReadAloudReturnBar: Bool {
        isReadAloudActive && !followReadAloud && !menuVisible && activeSheet == nil && !isParagraphMode && state == .ready
    }
    /// 探针：0 未朗读 / 1 播放 / 2 暂停 / 3 加载或失败。
    var readAloudStateCode: Int {
        guard isReadingAloudThisBook else { return 0 }
        switch app.readAloud.state {
        case .playing: return 1
        case .paused: return 2
        case .loading, .failed: return 3
        case .idle: return 0
        }
    }
    var readAloudItemDisplayIndex: Int {
        guard isReadingAloudThisBook, app.readAloud.isActive else { return 0 }
        return app.readAloud.currentIndex + 1
    }
    var readAloudTimerStatusText: String {
        let controller = app.readAloud
        if let minutes = controller.sleepMinutesRemaining { return "分钟定时剩余 \(minutes) 分钟" }
        if controller.chapterStopRemaining > 0 { return "章节定时剩余 \(controller.chapterStopRemaining) 章" }
        return "未设置定时"
    }

    private func bindReadAloud() {
        let controller = app.readAloud
        observeReadAloudHighlight()
        if controller.isActive, controller.bookID == book.bookUrl {
            aloudHighlight = controller.highlight
        } else {
            aloudHighlight = nil
        }
    }

    /// 订阅朗读片段变化：先移除旧令牌，避免重复绑定或退出后仍收到回调。
    private func observeReadAloudHighlight() {
        let controller = app.readAloud
        if let token = highlightObserverToken { controller.removeHighlightObserver(token) }
        highlightObserverToken = controller.addHighlightObserver { [weak self] highlight in
            self?.handleReadAloudHighlightChange(highlight)
        }
    }

    /// 进入阅读器后对齐朗读位置。
    /// 重新打开一本书视为“继续听读”：恢复跟随并对齐到当前朗读句所在章/页（同章也要校正页码，
    /// 否则保存进度落后时会停在旧页）。从目录显式指定章节时保持用户选择并脱离跟随。
    private func syncReadAloudAfterInitialLoad() {
        guard let highlight = aloudHighlight, !isDismissed else {
            if aloudHighlight != nil { rebuildHighlightOverlays() }
            return
        }
        if explicitStartChapter {
            app.readAloud.detachForManualNavigation()
            rebuildHighlightOverlays()
            return
        }
        if !app.readAloud.followReadAloudPosition {
            app.readAloud.restoreFollow()
        }
        if highlight.chapterIndex != chapterIndex || isPaginating {
            followReadAloud(to: highlight)
        } else {
            alignToReadAloudPage(highlight)
            rebuildHighlightOverlays()
        }
    }

    /// 同章内把可见页对齐到朗读片段（不改变跟随状态）。
    private func alignToReadAloudPage(_ highlight: ReadAloudHighlight) {
        guard highlight.chapterIndex == chapterIndex, state == .ready, !pages.isEmpty else { return }
        let bodyLength = contentCache[chapterIndex]?.bodyTextLength ?? Int.max
        let clamped = min(max(0, highlight.position), bodyLength)
        let target = normalizedPageIndex(pageIndex(forChapterPosition: clamped, in: pages), count: pages.count)
        guard target != pageIndex else { return }
        pageIndex = target
        pendingPosition = pages[pageIndex].chapterPosition
        persistProgress()
    }

    /// 跟随朗读跨章/补页：同章在途加载直接复用并 await 完成，再按最新高亮对齐；不轮询忙闲。
    private func followReadAloud(to highlight: ReadAloudHighlight) {
        readAloudFollowTask?.cancel()
        readAloudFollowTask = Task { [weak self] in
            guard let self else { return }
            if highlight.chapterIndex != self.chapterIndex {
                let load = self.startChapterLoad(
                    highlight.chapterIndex, target: .position(highlight.position), reuseInFlight: true
                )
                await load.value
            }
            guard !Task.isCancelled, !self.isDismissed, self.state == .ready,
                  self.app.readAloud.followReadAloudPosition,
                  let latest = self.app.readAloud.highlight,
                  latest.chapterIndex == self.chapterIndex else { return }
            self.alignToReadAloudPage(latest)
            self.rebuildHighlightOverlays()
        }
    }

    /// 朗读片段变化：更新页面高亮；跟随开启时自动翻到对应章节/页（不触发脱离跟随）。
    private func handleReadAloudHighlightChange(_ highlight: ReadAloudHighlight?) {
        let controller = app.readAloud
        guard !isDismissed, controller.bookID == book.bookUrl else { return }
        aloudHighlight = highlight
        guard let highlight else {
            // 停止/清空：取消挂起的跨章跟随，避免停止后又被旧片段拉页。
            readAloudFollowTask?.cancel()
            readAloudFollowTask = nil
            rebuildHighlightOverlays()
            return
        }
        guard state == .ready, !pages.isEmpty, !isParagraphMode else {
            rebuildHighlightOverlays()
            return
        }
        if highlight.chapterIndex != chapterIndex {
            if app.readAloud.followReadAloudPosition {
                followReadAloud(to: highlight)
            } else {
                rebuildHighlightOverlays()
            }
            return
        }
        if app.readAloud.followReadAloudPosition {
            alignToReadAloudPage(highlight)
        }
        rebuildHighlightOverlays()
    }

    /// 手动翻页/跳转/切章：默认脱离朗读位置跟随（不打断后台朗读）。
    private func detachReadAloudForManualNavigation() {
        let controller = app.readAloud
        guard controller.isActive, controller.bookID == book.bookUrl else { return }
        controller.detachForManualNavigation()
    }

    /// 手动翻页后按「手动翻页跟随」开关决定：开则从当前页重读，关则脱离跟随。
    private func readAloudManualPageChanged() {
        let controller = app.readAloud
        guard controller.isActive, controller.bookID == book.bookUrl else { return }
        let restart = ReadAloudManualPagePolicy.shouldRestartFromVisiblePage(
            isReadAloudRunning: true, speechDrivenNavigation: false,
            followManualPageTurns: app.settings.ttsFollowManualPage,
            followingReadAloudPosition: controller.followReadAloudPosition
        )
        if restart {
            startReadAloudFromCurrentPosition()
        } else {
            controller.detachForManualNavigation()
        }
    }

    private func makeSpeechChapter(from processed: ProcessedContent, chapterIndex index: Int) -> SpeechChapter {
        ReadAloudChapterSource.makeSpeechChapter(
            from: processed,
            chapterIndex: index,
            fallbackTitle: chapters.indices.contains(index) ? chapters[index].title : ""
        )
    }

    /// 进入阅读器后执行附属条携带的朗读动作：已激活本书时续播/句跳转，否则从当前页启动后再跳转。
    private func performPendingReadAloudActionIfNeeded() {
        guard pendingReadAloudAction != .none, !isDismissed, state == .ready else { return }
        let action = pendingReadAloudAction
        pendingReadAloudAction = .none
        switch action {
        case .none:
            break
        case .play:
            if isReadAloudActive {
                if app.readAloud.isPaused { app.readAloud.resume() }
            } else {
                startReadAloudFromCurrentPosition()
            }
        case .previousSentence, .nextSentence:
            let step: (ReadAloudController) -> Void = { controller in
                if action == .previousSentence {
                    _ = controller.previousSentence()
                } else {
                    _ = controller.nextSentence()
                }
            }
            if isReadAloudActive {
                step(app.readAloud)
            } else {
                startReadAloudFromCurrentPosition(then: step)
            }
        }
    }

    /// 从当前页锚点开始（或重新开始）朗读。新会话会恢复跟随并清空定时器。
    /// - Parameter then: 会话启动后的同步收尾（如上一句/下一句跳转），避免调用方轮询或延时。
    func startReadAloudFromCurrentPosition(then: ((ReadAloudController) -> Void)? = nil) {
        guard state == .ready, !pages.isEmpty, chapters.indices.contains(chapterIndex) else { return }
        let currentChapterIndex = chapterIndex
        let currentPage = pages[min(max(0, pageIndex), pages.count - 1)]
        // 纯图片页 TextPage.chapterPosition 会回退为 0，优先取首个非标题行（含图片行段落占位偏移）避免跳回章首。
        let startPosition = currentPage.lines.first(where: { !$0.isTitle })?.chapterPosition ?? currentPage.chapterPosition
        let selection = app.selectedSpeechEngine()
        let engine = app.makeSpeechEngine(for: selection)
        let bookUrl = book.bookUrl
        // 章节 provider 只持有 App 层数据快照，不捕获 ViewModel：退出阅读器后仍可跨章续播。
        let chapterSource = ReadAloudChapterSource(app: app, book: book, chapters: chapters)
        let provider: @MainActor (Int) async -> SpeechChapter? = { index in
            await chapterSource.speechChapter(at: index)
        }
        Task { [weak self] in
            guard let self, !self.isDismissed else { return }
            guard let processed = try? await self.processedContent(for: currentChapterIndex) else {
                self.showToast("当前章节无法朗读")
                return
            }
            guard !self.isDismissed, self.state == .ready, self.chapters.indices.contains(currentChapterIndex) else { return }
            let speechChapter = self.makeSpeechChapter(from: processed, chapterIndex: currentChapterIndex)
            let controller = self.app.readAloud
            self.observeReadAloudHighlight()
            controller.start(
                bookName: self.book.name,
                bookID: bookUrl,
                chapter: speechChapter,
                totalChapters: self.chapters.count,
                startPosition: startPosition,
                selection: selection,
                engine: engine,
                speechRate: self.app.settings.ttsSpeechRate,
                provider: provider
            )
            if case .failed(let message) = controller.state {
                self.showToast(message)
            }
            then?(controller)
        }
    }

    /// 面板主按钮：未开始时从当前页开始；已激活时切换播放/暂停。
    func handleReadAloudPlayPause() {
        if isReadAloudActive {
            app.readAloud.togglePlayPause()
        } else {
            startReadAloudFromCurrentPosition()
        }
    }

    /// 从当前页重新朗读（新建会话，恢复跟随）。
    func restartReadAloudFromCurrentPage() {
        startReadAloudFromCurrentPosition()
    }

    /// 快捷条：回到朗读位置并恢复跟随。
    func returnToReadAloud() {
        let controller = app.readAloud
        guard isReadAloudActive else { return }
        controller.restoreFollow()
        if let highlight = controller.highlight {
            handleReadAloudHighlightChange(highlight)
        }
    }

    func stopReadAloud() {
        guard isReadingAloudThisBook else { return }
        app.readAloud.stop()
    }

    /// 切换朗读引擎并持久化；朗读中立即切换当前句到新引擎。
    func selectReadAloudEngine(_ selection: ReadAloudEngineSelection) {
        app.selectSpeechEngine(selection)
        guard isReadAloudActive else { return }
        let engine = app.makeSpeechEngine(for: selection)
        app.readAloud.switchEngine(selection: selection, engine: engine)
    }

    /// 缓存/流式等设置变化后按当前选择重建引擎（播放中立即生效）。
    func applyReadAloudSettingsChange() {
        guard isReadAloudActive else { return }
        let selection = app.readAloud.engineSelection
        let engine = app.makeSpeechEngine(for: selection)
        app.readAloud.switchEngine(selection: selection, engine: engine)
    }

    func setReadAloudSpeechRate(_ value: Int) {
        let clamped = ReadAloudSpeechRate.clamp(value)
        app.updateSettings { $0.ttsSpeechRate = clamped }
        app.readAloud.setSpeechRate(clamped)
    }

    /// 设定定时停止（分钟/章节/剩余章节，互斥）。
    func setReadAloudTimer(_ option: ReadAloudTimerOption) {
        readAloudTimerSelection = option
        let controller = app.readAloud
        switch option {
        case .off:
            controller.startMinuteTimer(minutes: 0)
            controller.setChapterStop(count: 0)
        case .minutes10, .minutes20, .minutes30, .minutes60:
            controller.setChapterStop(count: 0)
            let minutes = [.minutes10: 10, .minutes20: 20, .minutes30: 30, .minutes60: 60][option] ?? 0
            controller.startMinuteTimer(minutes: minutes)
        case .chapters1:
            controller.startMinuteTimer(minutes: 0)
            controller.setChapterStop(count: 1)
        case .chapters3:
            controller.startMinuteTimer(minutes: 0)
            controller.setChapterStop(count: 3)
        case .remainingChapters:
            controller.startMinuteTimer(minutes: 0)
            controller.stopAfterRemainingChapters()
        }
    }

    private func readAloudResetTimerSelectionIfNeeded() {
        if !isReadAloudActive { readAloudTimerSelection = .off }
    }

    // MARK: - Bookmarks

    func loadBookmarks() async {
        guard let store = app.store else { bookmarks = []; return }
        bookmarks = (try? await store.bookmarks(bookUrl: book.bookUrl)) ?? []
    }

    var currentPageHasBookmark: Bool {
        guard pages.indices.contains(pageIndex) else { return false }
        let position = pages[pageIndex].chapterPosition
        return bookmarks.contains { $0.chapterIndex == chapterIndex && abs($0.chapterPos - position) < 1 }
    }

    func addBookmark() {
        guard state == .ready, !pages.isEmpty else { return }
        let page = pages[min(pageIndex, pages.count - 1)]
        if currentPageHasBookmark {
            showToast("当前页已有书签")
            return
        }
        let snippet = String(page.text.replacingOccurrences(of: "\n", with: " ").prefix(80))
        let bookmark = Bookmark(
            bookName: book.name,
            bookAuthor: book.author,
            chapterIndex: chapterIndex,
            chapterPos: page.chapterPosition,
            content: snippet.isEmpty ? chapterTitle : snippet,
            time: Int64(Date().timeIntervalSince1970 * 1000),
            bookUrl: book.bookUrl
        )
        guard let store = app.store else { return }
        Task {
            do {
                try await store.saveBookmark(bookmark)
                await loadBookmarks()
                showToast("已添加书签")
            } catch {
                showToast("书签保存失败")
            }
        }
    }

    func toggleBookmark() {
        if currentPageHasBookmark {
            let page = pages[min(pageIndex, pages.count - 1)]
            let position = page.chapterPosition
            if let existing = bookmarks.first(where: { $0.chapterIndex == chapterIndex && abs($0.chapterPos - position) < 1 }) {
                deleteBookmark(existing)
            }
        } else {
            addBookmark()
        }
    }

    func deleteBookmark(_ bookmark: Bookmark) {
        guard let store = app.store else { return }
        Task {
            try? await store.deleteBookmark(id: bookmark.id)
            await loadBookmarks()
        }
    }

    func jumpToBookmark(_ bookmark: Bookmark) {
        jumpToChapter(bookmark.chapterIndex, position: bookmark.chapterPos)
    }

    // MARK: - Image rendering

    /// Snapshot of a unit render job (independent of model state; safe for background drawing).
    private struct UnitRenderJob: Sendable {
        let key: String
        let pages: [TextPage]
        let infos: [ReaderRenderInfo]
    }

    /// 当前窗口场景的屏幕缩放（用于后台位图渲染，避免 `UIScreen.main` 废弃 API）。
    @MainActor private static var renderScale: CGFloat {
        let screenScale = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .map(\.screen.scale)
            .max() ?? 3
        return min(3, max(1, screenScale))
    }

    private func chromeKey(plan renderPlan: ReaderLayoutPlan, chapterIndex: Int, unit: Int, stride: Int) -> String {
        "\(renderPlan.renderKey)#\(chapterIndex)#\(unit)#\(stride)#n\(currentNetworkKind.rawValue)"
    }

    /// 渲染当前翻页单元的页面底图（背景 + 页眉页脚）；正文由原生文本视图绘制。
    func image(forUnit unit: Int, scheme: ReaderColorScheme) -> UIImage? {
        activeScheme = scheme
        guard unit >= 0, unit < unitCount else { return nil }
        let renderPlan = plans[scheme] ?? plan
        let key = chromeKey(plan: renderPlan, chapterIndex: chapterIndex, unit: unit, stride: unitStride)
        if let cached = pageImageCache.object(forKey: key as NSString) { return cached }
        guard let job = makeRenderJob(
            chapterPages: pages, unit: unit, stride: unitStride, plan: renderPlan,
            chapterIndex: chapterIndex, chapterTitle: chapterTitle, chapterCount: chapters.count
        ) else { return nil }
        guard let image = ReaderPageRenderer.renderChrome(
            pages: job.pages, infos: job.infos, plan: renderPlan, scale: Self.renderScale
        ) else { return nil }
        storePageImage(image, forKey: key)
        return image
    }

    /// 翻页落定后预热相邻页；同时按去抖节奏刷新页眉网络图标，快速连续翻页只保留最后一次。
    func prewarmImages(scheme: ReaderColorScheme) {
        activeScheme = scheme
        scheduleNetworkRefresh()
    }

    /// 翻页结束后延迟读取网络类型：去抖窗口内的连续翻页会取消前一次任务，类型未变时短路零重绘。
    private func scheduleNetworkRefresh() {
        networkRefreshTask?.cancel()
        networkRefreshTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(250))
            } catch {
                return
            }
            guard !Task.isCancelled, let self, !self.isDismissed else { return }
            let latest = self.networkKindProvider()
            guard latest != self.currentNetworkKind else { return }
            self.currentNetworkKind = latest
            self.imageVersion += 1
        }
    }

    private func makeRenderJob(
        chapterPages: [TextPage], unit: Int, stride: Int, plan renderPlan: ReaderLayoutPlan,
        chapterIndex: Int, chapterTitle: String, chapterCount: Int
    ) -> UnitRenderJob? {
        let display = Self.displayPages(for: chapterPages, doublePage: stride > 1)
        let totalUnits = stride > 1 ? (display.count + 1) / 2 : display.count
        guard unit >= 0, unit < totalUnits else { return nil }
        let start = unit * stride
        var unitPages: [TextPage] = []
        var infos: [ReaderRenderInfo] = []
        for offset in 0..<stride {
            let displayIndex = start + offset
            guard display.indices.contains(displayIndex) else { break }
            let page = display[displayIndex]
            let isBlank = page.index >= chapterPages.count && page.lines.isEmpty
            unitPages.append(page)
            let pageNumber = chapterPages.isEmpty ? 0 : min(max(0, page.index), chapterPages.count - 1)
            infos.append(renderInfo(
                for: page, isBlank: isBlank,
                chapterIndex: chapterIndex, chapterTitle: chapterTitle,
                pageIndex: pageNumber, totalPages: chapterPages.count, chapterCount: chapterCount
            ))
        }
        guard !unitPages.isEmpty else { return nil }
        let key = chromeKey(plan: renderPlan, chapterIndex: chapterIndex, unit: unit, stride: stride)
        return UnitRenderJob(key: key, pages: unitPages, infos: infos)
    }

    private static func displayPages(for pages: [TextPage], doublePage: Bool) -> [TextPage] {
        guard doublePage, !pages.isEmpty, pages.count % 2 == 1 else { return pages }
        var result = pages
        result.append(TextPage(
            index: pages.count, text: "", title: "", chapterIndex: pages.first?.chapterIndex ?? 0,
            height: 0, leftLineSize: 0, lines: [], doublePage: true, isChapterEnd: true
        ))
        return result
    }

    private func storePageImage(_ image: UIImage, forKey key: String) {
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        pageImageCache.setObject(image, forKey: key as NSString, cost: cost)
    }

    private func handleRemoteImageLoaded() {
        pageImageCache.removeAllObjects()
        textDocumentCache.removeAll()
        imageVersion += 1
    }

    private func renderInfo(
        for page: TextPage, isBlank: Bool,
        chapterIndex: Int, chapterTitle: String, pageIndex: Int, totalPages: Int, chapterCount: Int
    ) -> ReaderRenderInfo {
        let config = self.config
        let total = max(1, totalPages)
        let pageForProgress = totalPages == 0 ? 0 : min(max(0, pageIndex), totalPages - 1)
        let chapterProg = totalPages == 0 ? 0 : Double(pageForProgress + 1) / Double(total)
        let overall = (Double(chapterIndex) + chapterProg) / Double(max(1, chapterCount))
        let slots = ReaderInfoTemplate.slots(for: config)
        // 按设备是否隐藏系统状态栏取默认页眉：Duo 内屏/外屏由 App 自绘页眉承载时间、网络与电量。
        let headerTemplates = ReaderInfoTemplate.defaultHeaderTemplates(
            for: config, hidesSystemStatusBar: isImmersiveReading
        )
        let footerTemplates = config.footerMode == 0 ? slots.footer : []
        let templates = headerTemplates + footerTemplates
        let usesTime = templates.contains { $0.contains(ReaderInfoTemplate.time) }
        let usesBattery = templates.contains { template in
            template.contains(ReaderInfoTemplate.battery)
                || template.contains(ReaderInfoTemplate.batteryIcon)
                || template.contains(ReaderInfoTemplate.batteryNumberIcon)
        }
        return ReaderRenderInfo(
            bookName: book.name,
            chapterTitle: chapterTitle,
            chapterIndex: chapterIndex,
            chapterCount: max(1, chapterCount),
            pageIndex: page.index,
            totalPages: totalPages,
            chapterProgress: chapterProg,
            bookProgress: overall,
            timeText: usesTime ? Self.timeFormatter.string(from: Date()) : "",
            batteryPercent: usesBattery ? Self.batteryPercent() : 0,
            headerTemplates: headerTemplates,
            footerTemplates: footerTemplates,
            isBlank: isBlank,
            networkKind: currentNetworkKind
        )
    }

    private static func batteryPercent() -> Int {
        let device = UIDevice.current
        if !device.isBatteryMonitoringEnabled { device.isBatteryMonitoringEnabled = true }
        let level = device.batteryLevel
        guard level >= 0 else { return 100 }
        return max(0, min(100, Int((level * 100).rounded())))
    }

    // MARK: - Toast & errors

    func showToast(_ message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            if self?.toast == message { self?.toast = nil }
        }
    }

    static func message(_ error: Error) -> String {
        (error as? LegadoError)?.userMessage ?? (error as? LocalBookParseError)?.errorDescription ?? error.localizedDescription
    }
}
