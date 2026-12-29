import SwiftUI
import UIKit
import LegadoCore
import LegadoReader

/// SwiftUI 桥接：把 `ReaderPagesController`（UIPageViewController 仿真翻页）嵌入阅读器。
struct ReaderPagesContainer: UIViewControllerRepresentable {
    let model: ReaderViewModel
    let unit: Int
    let scheme: ReaderColorScheme
    let token: String
    let locked: Bool

    func makeUIViewController(context: Context) -> ReaderPagesController {
        let controller = ReaderPagesController()
        controller.apply(model: model, unit: unit, scheme: scheme, token: token, locked: locked)
        return controller
    }

    func updateUIViewController(_ controller: ReaderPagesController, context: Context) {
        controller.apply(model: model, unit: unit, scheme: scheme, token: token, locked: locked)
    }
}

/// 翻页容器：仅使用系统 `UIPageViewController(.pageCurl)` 仿真翻页。
/// - 每个单元一个 `ReaderPageViewController`，承载预渲染整页位图（双页模式下为整幅双栏跨页图）。
/// - 数据源提供前/后单元；用户卷曲完成后回调 `didFinishAnimating` 同步页码。
/// - 程序化翻页（点击左右区域/目录/书签/进度）统一走 `setViewControllers`。
/// - 锁定（加载/重排/菜单打开）时禁用系统卷曲 pan 与边界 pan 手势。
///   不能靠置空 `dataSource` 锁手势：UIPageViewController 的 pan 仍会进入转场校验，
///   0 个目标控制器会抛 NSInvalidArgumentException 使 App 崩溃。
@MainActor
final class ReaderPagesController: UIViewController, UIPageViewControllerDataSource, UIPageViewControllerDelegate, UIGestureRecognizerDelegate {
    private var pageController = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal, options: nil)
    private var lastPageSize: CGSize = .zero

    private weak var model: ReaderViewModel?
    private var desiredUnit = 0
    private var desiredScheme: ReaderColorScheme = .light
    private var desiredToken = ""
    private var desiredLocked = false
    private var desiredUnitCount = 0
    private var desiredStride = 1
    private var desiredPaginating = false

    private var scheme: ReaderColorScheme = .light
    private var renderToken = ""
    private var unitCount = 0
    private var stride = 1
    private var displayedUnit = 0
    private var displayedChapter: Int?
    private var isLocked = false
    private var isTransitioning = false
    private var pendingLocked: Bool?
    /// 忙碌窗口内到达的更新：先挂起，空闲后补一次，避免 token/页码被提前记账后永久丢失。
    private var needsSync = false
    private var syncRetryTask: Task<Void, Never>?
    private var syncRetryAttempts = 0
    /// 程序化动画转场的截止时间：`setViewControllers` 的 completion 在被打断/离屏时可能不回调，
    /// 用到期时间自过期，避免忙碌标记永久为真导致页面停止更新（表现为阅读器“卡死”）。
    private var programmaticTransitionDeadline: CFAbsoluteTime = 0
    private var didTriggerPullBookmark = false
    private weak var pullDownRecognizer: UIPanGestureRecognizer?
    private weak var boundarySwipeRecognizer: UIPanGestureRecognizer?
    /// 本次滑动开始时的页码与“系统卷曲是否已接管”，用于兜底翻页（系统卷曲 pan 没接到时不再丢手势）。
    private var gestureStart: (pageIndex: Int, transitionStarted: Bool)?

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        installPageController()
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.numberOfTapsRequired = 1
        tap.cancelsTouchesInView = false
        tap.delegate = self
        view.addGestureRecognizer(tap)
        // 下拉书签手势：与卷曲 pan 并行识别，仅响应以向下为主的拖拽。
        let pullDown = UIPanGestureRecognizer(target: self, action: #selector(handlePullDown(_:)))
        pullDown.maximumNumberOfTouches = 1
        pullDown.cancelsTouchesInView = false
        pullDown.delegate = self
        pullDownRecognizer = pullDown
        view.addGestureRecognizer(pullDown)
        // 章末/章首边界翻页：UIPageViewController 的 dataSource 在边界返回 nil，
        // 系统卷曲手势不会发起翻页；用并行 pan 识别边界滑动并复用 model 的翻页逻辑。
        let boundarySwipe = UIPanGestureRecognizer(target: self, action: #selector(handleBoundarySwipe(_:)))
        boundarySwipe.maximumNumberOfTouches = 1
        boundarySwipe.cancelsTouchesInView = false
        boundarySwipe.delegate = self
        boundarySwipeRecognizer = boundarySwipe
        view.addGestureRecognizer(boundarySwipe)
        sync()
    }

    /// 安装（或重建）系统仿真翻页容器。旋转/尺寸变化后重建，避免卷曲容器沿用旧尺寸快照。
    private func installPageController() {
        pageController.view.backgroundColor = .clear
        pageController.dataSource = self
        pageController.delegate = self
        addChild(pageController)
        pageController.view.frame = view.bounds
        pageController.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(pageController.view, at: 0)
        pageController.didMove(toParent: self)
        lastPageSize = view.bounds.size
        // 关闭系统内置点击翻页（由自定义九宫格点击接管），并按当前锁定态启停卷曲 pan。
        for recognizer in pageController.gestureRecognizers where recognizer is UITapGestureRecognizer {
            recognizer.isEnabled = false
        }
        updateGestureLock()
    }

    private func rebuildPageController() {
        let old = pageController
        old.dataSource = nil
        old.delegate = nil
        old.willMove(toParent: nil)
        old.view.removeFromSuperview()
        old.removeFromParent()
        pageController = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal, options: nil)
        installPageController()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        pageController.view.frame = view.bounds
    }

    // MARK: - Inputs

    func apply(model: ReaderViewModel, unit: Int, scheme: ReaderColorScheme, token: String, locked: Bool) {
        self.model = model
        desiredUnit = unit
        desiredScheme = scheme
        desiredToken = token
        desiredLocked = locked
        desiredUnitCount = model.unitCount
        desiredStride = model.unitStride
        desiredPaginating = model.state == .ready && model.isPaginating
        guard isViewLoaded else { return }
        sync()
    }

    private var currentPage: ReaderPageViewController? {
        pageController.viewControllers?.compactMap { $0 as? ReaderPageViewController }.first
    }

    private func sync() {
        applyLock(desiredLocked)
        guard desiredUnitCount > 0, let model else { return }
        // 先在局部变量里比对，只有真正应用成功后才提交内部记账，避免忙碌早退时把新 token 记成“已处理”。
        let nextScheme = desiredScheme
        let nextToken = desiredToken
        let nextCount = desiredUnitCount
        let nextStride = desiredStride
        let inputsChanged = scheme != nextScheme || renderToken != nextToken
            || unitCount != nextCount || stride != nextStride
        let target = max(0, min(desiredUnit, nextCount - 1))

        // 手势拖拽（含尚未进入转场的窗口）、程序化转场收尾、重排期间一律不改动容器：
        // 既避免 `setViewControllers` 与 UIKit 卷曲转场校验冲突（NSInvalidArgumentException），
        // 也避免 unitCount 在手势中途变化导致 dataSource 取不到目标页。
        guard !isBusyApplying else {
            needsSync = true
            scheduleSyncRetryIfNeeded()
            return
        }

        scheme = nextScheme
        renderToken = nextToken
        unitCount = nextCount
        stride = nextStride

        var existing = currentPage
        if existing != nil, lastPageSize != .zero, view.bounds.size != lastPageSize {
            // 容器尺寸变化（旋转/分屏）：重建卷曲容器并在新尺寸下重新贴图。
            rebuildPageController()
            existing = currentPage
        }
        guard inputsChanged || existing == nil || existing?.unit != target || displayedUnit != target else {
            needsSync = false
            syncRetryAttempts = 0
            return
        }
        let delta = target - displayedUnit
        // 章节切换会同时改变 renderToken/page 数量，`inputsChanged` 必然为 true。
        // 若只看同章翻页条件就会跳过卷曲动画，所以按已显示章节与目标章节是否变化单独给一次动画。
        let chapterChanged = displayedChapter.map { $0 != model.chapterIndex } ?? false
        let canAnimate = existing != nil && (chapterChanged || (!inputsChanged && abs(delta) == 1))
            && !desiredLocked && !desiredPaginating && view.window != nil && model.state == .ready
        let direction: UIPageViewController.NavigationDirection
        if chapterChanged {
            direction = model.chapterIndex > (displayedChapter ?? model.chapterIndex) ? .forward : .reverse
        } else {
            direction = delta >= 0 ? .forward : .reverse
        }
        needsSync = false
        syncRetryAttempts = 0
        // 目标单元与已显示单元一致（没有真正的翻页）时绝不能再调 setViewControllers：
        // 那次调用会取消用户正在进行的卷曲转场（日志表现为 show unit=12->12 + transition-end completed=false）。
        if target == displayedUnit, !chapterChanged, displayedChapter != nil {
            if let existing, existing.unit == target {
                refreshInPlace(page: existing, unit: target, model: model)
            } else {
                // 转场刚结束、容器内部仍指向待定页：等容器稳定后再补一次。
                needsSync = true
                scheduleSyncRetryIfNeeded()
            }
            return
        }
        show(unit: target, animated: canAnimate, direction: direction, model: model)
    }

    /// 原地刷新当前页内容，不重建翻页单元、不打断手势。
    private func refreshInPlace(page: ReaderPageViewController, unit: Int, model: ReaderViewModel) {
        model.handleNativeSelectionState(false)
        page.configure(
            chromeImage: model.image(forUnit: unit, scheme: scheme),
            background: UIColor(model.palette(for: scheme).background),
            pages: model.pageDisplayContents(forUnit: unit, scheme: scheme),
            plan: model.plan,
            allowsSelection: true
        )
        displayedUnit = unit
        displayedChapter = model.chapterIndex
    }

    /// 当前是否处于不可安全替换页面的忙碌窗口。
    private var isBusyApplying: Bool {
        isTransitioning
            || CFAbsoluteTimeGetCurrent() < programmaticTransitionDeadline
            || (desiredPaginating && currentPage != nil)
            || hasActivePanGesture
    }

    /// 手势是否正在进行（含尚未触发 `willTransitionTo` 的拖拽窗口）。
    private var hasActivePanGesture: Bool {
        var recognizers = view.gestureRecognizers ?? []
        recognizers.append(contentsOf: pageController.gestureRecognizers ?? [])
        for recognizer in recognizers where recognizer is UIPanGestureRecognizer {
            switch recognizer.state {
            case .began, .changed:
                return true
            default:
                continue
            }
        }
        return false
    }

    /// 空闲轮询：手势/转场/重排结束后补一次被推迟的同步（有限次数，避免无限重试）。
    private func scheduleSyncRetryIfNeeded() {
        guard needsSync, syncRetryTask == nil, syncRetryAttempts < 60 else { return }
        syncRetryAttempts += 1
        syncRetryTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            guard let self, !Task.isCancelled else { return }
            self.syncRetryTask = nil
            guard self.needsSync, self.viewIfLoaded?.window != nil else {
                self.needsSync = false
                self.syncRetryAttempts = 0
                return
            }
            self.sync()
        }
    }

    private func applyLock(_ locked: Bool) {
        isLocked = locked
        if isTransitioning {
            pendingLocked = locked
            return
        }
        updateGestureLock()
    }

    /// 启停用户翻页手势。`dataSource` 始终保持有效，避免 pan 结束时向空数据源取目标页触发 UIKit 异常。
    private func updateGestureLock() {
        let unlocked = !isLocked
        for recognizer in pageController.gestureRecognizers {
            guard recognizer is UIPanGestureRecognizer, recognizer.isEnabled != unlocked else { continue }
            recognizer.isEnabled = unlocked
        }
        if let boundarySwipeRecognizer, boundarySwipeRecognizer.isEnabled != unlocked {
            boundarySwipeRecognizer.isEnabled = unlocked
        }
    }

    // MARK: - Page building

    private func makePage(unit: Int, model: ReaderViewModel) -> ReaderPageViewController {
        let controller = ReaderPageViewController()
        controller.unit = unit
        let display = model.pageDisplayContents(forUnit: unit, scheme: scheme)
        let chrome = model.image(forUnit: unit, scheme: scheme)
        controller.onSelectionState = { [weak self, weak model] active in
            guard let self, let model else { return }
            model.handleNativeSelectionState(active)
            // 选区态锁由 SwiftUI 回写 applyLock，这里同步一次保证立即禁用卷曲 pan。
            self.applyLock(model.isCurlLocked)
        }
        controller.onHighlight = { [weak self, weak model] range, style, text in
            guard let self, let model else { return }
            Task { @MainActor in
                await model.applyNativeHighlight(range: range, style: style, text: text)
            }
            _ = self
        }
        controller.onDeleteHighlights = { [weak self, weak model] range in
            guard let self, let model else { return }
            Task { @MainActor in await model.deleteNativeHighlights(intersecting: range) }
            _ = self
        }
        controller.onRecolorHighlight = { [weak self, weak model] highlight, style in
            guard let self, let model else { return }
            Task { @MainActor in await model.recolorNativeHighlight(highlight, style: style) }
            _ = self
        }
        controller.onEditHighlightNote = { [weak model] highlight in
            model?.startNoteEditing(highlight)
        }
        controller.onDeleteHighlight = { [weak self, weak model] highlight in
            guard let self, let model else { return }
            Task { @MainActor in await model.deleteHighlight(highlight) }
            _ = self
        }
        controller.onReplace = { [weak self, weak model] text in
            guard let self, let model else { return }
            model.openReplaceSheet(prefilling: text)
            _ = self
        }
        controller.onCopy = { [weak self, weak model] text in
            guard let self, let model else { return }
            model.copyNativeSelection(text)
            _ = self
        }
        controller.onPageTap = { [weak self] windowPoint in
            guard let self, let model = self.model else { return }
            let point = self.view.convert(windowPoint, from: nil)
            model.handleTap(at: point, in: self.view.bounds.size)
        }
        controller.configure(
            chromeImage: chrome,
            background: UIColor(model.palette(for: scheme).background),
            pages: display,
            plan: model.plan,
            allowsSelection: true
        )
        return controller
    }

    private func show(unit: Int, animated: Bool, direction: UIPageViewController.NavigationDirection, model: ReaderViewModel) {
        // 页面替换会销毁旧的选字层，确保不会残留选区锁定状态。
        model.handleNativeSelectionState(false)
        let controller = makePage(unit: unit, model: model)
        displayedUnit = unit
        displayedChapter = model.chapterIndex
        if animated {
            // 0.6s 足够覆盖一次卷曲动画；即使 completion 未回调也会自动过期。
            programmaticTransitionDeadline = CFAbsoluteTimeGetCurrent() + 0.6
        }
        PerfProbe.shared.transitionStarted(animated: animated)
        pageController.setViewControllers([controller], direction: direction, animated: animated) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.programmaticTransitionDeadline = 0
                if let currentModel = self.model {
                    // 转场结束后再在后台预热相邻页，避免与卷曲动画争抢主线程。
                    currentModel.prewarmImages(scheme: self.scheme)
                }
                PerfProbe.shared.transitionCompleted()
                // 转场期间被推迟的高亮/页码更新在这里补应用。
                self.sync()
            }
        }
    }

    // MARK: - UIPageViewControllerDataSource

    func pageViewController(
        _ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController
    ) -> UIViewController? {
        guard let current = viewController as? ReaderPageViewController, let model else { return nil }
        let target = current.unit - 1
        guard target >= 0, target < unitCount else { return nil }
        return makePage(unit: target, model: model)
    }

    func pageViewController(
        _ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController
    ) -> UIViewController? {
        guard let current = viewController as? ReaderPageViewController, let model else { return nil }
        let target = current.unit + 1
        guard target >= 0, target < unitCount else { return nil }
        return makePage(unit: target, model: model)
    }

    // MARK: - UIPageViewControllerDelegate

    func pageViewController(
        _ pageViewController: UIPageViewController, willTransitionTo pendingViewControllers: [UIViewController]
    ) {
        isTransitioning = true
        gestureStart?.transitionStarted = true
    }

    func pageViewController(
        _ pageViewController: UIPageViewController, didFinishAnimating finished: Bool,
        previousViewControllers: [UIViewController], transitionCompleted completed: Bool
    ) {
        isTransitioning = false
        if let visible = pageViewController.viewControllers?.compactMap({ $0 as? ReaderPageViewController }).first {
            displayedUnit = visible.unit
            if completed {
                // 用户卷曲完成：先同步页码，再按模型最新状态刷新期望值，避免被旧目标拉回。
                model?.containerDidChangePage(visible.unit * max(1, stride))
                model?.prewarmImages(scheme: scheme)
            }
        }
        if let locked = pendingLocked {
            pendingLocked = nil
            applyLock(locked)
        }
        if let model {
            desiredUnit = model.currentUnit
            desiredUnitCount = model.unitCount
            desiredStride = model.unitStride
            desiredPaginating = model.state == .ready && model.isPaginating
            desiredToken = model.renderToken(scheme: scheme)
        }
        sync()
    }

    // MARK: - Gestures

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, let model, !isTransitioning else { return }
        model.handleTap(at: recognizer.location(in: view), in: view.bounds.size)
    }

    @objc private func handlePullDown(_ recognizer: UIPanGestureRecognizer) {
        guard let model, !isTransitioning else { return }
        switch recognizer.state {
        case .began:
            didTriggerPullBookmark = false
        case .changed, .ended:
            guard !didTriggerPullBookmark else { return }
            let translation = recognizer.translation(in: view)
            let threshold = max(64, view.bounds.height * 0.08)
            if translation.y > threshold, abs(translation.y) > abs(translation.x) * 1.6 {
                didTriggerPullBookmark = true
                model.toggleBookmark()
            }
        default:
            break
        }
    }

    @objc private func handleBoundarySwipe(_ recognizer: UIPanGestureRecognizer) {
        guard let model else { return }
        switch recognizer.state {
        case .began:
            gestureStart = (model.pageIndex, false)
        case .ended:
            let translation = recognizer.translation(in: view)
            let velocity = recognizer.velocity(in: view)
            let start = gestureStart
            gestureStart = nil
            // 系统卷曲手势已接管并完成翻页时不再重复翻页。
            if start?.transitionStarted == true || isTransitioning { return }
            guard let start, model.pageIndex == start.pageIndex,
                  !isLocked, model.state == .ready, !model.isPaginating else { return }
            // 位移够、或速度够快的甩动都算翻页意图：章末卷曲 pan 给不了目标页时，
            // 用户常见的“快速短划”（如 47pt / 1300pt·s⁻¹）不能因为位移不足被丢弃。
            let led = max(48, view.bounds.width * 0.12)
            let dragOK = abs(translation.x) > led && abs(translation.x) > abs(translation.y) * 1.4
            let flickOK = abs(velocity.x) > 600 && abs(velocity.x) > abs(velocity.y) * 1.2
            guard dragOK || flickOK else { return }
            let goingNext = dragOK ? translation.x < 0 : velocity.x < 0
            if goingNext {
                // 卷曲 pan 没接到这次滑动：按当前页码兜底翻页（章内翻页 / 章末跨章都走这里）。
                model.goNextPage()
            } else {
                model.goPrevPage()
            }
        case .cancelled, .failed:
            gestureStart = nil
        default:
            break
        }
    }

    // MARK: - UIGestureRecognizerDelegate

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // 正文原生文本视图自己处理点击（高亮调色条/退出选区/翻页转发），避免容器 tap 重复触发。
        guard gestureRecognizer is UITapGestureRecognizer else { return true }
        var view = touch.view
        while let current = view {
            if current is ReaderPageTextView { return false }
            view = current.superview
        }
        return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === pullDownRecognizer,
              let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let velocity = pan.velocity(in: view)
        return velocity.y > 0 && abs(velocity.y) > abs(velocity.x) * 1.2
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }
}

/// 单页承载视图控制器：底图只画背景/页眉页脚，正文由原生可选中文本视图渲染并处理选字交互。
@MainActor
final class ReaderPageViewController: UIViewController {
    var unit = 0
    var onSelectionState: ((Bool) -> Void)?
    var onHighlight: ((NSRange, HighlightStyle, String) -> Void)?
    var onDeleteHighlights: ((NSRange) -> Void)?
    var onRecolorHighlight: ((BookHighlight, HighlightStyle) -> Void)?
    var onEditHighlightNote: ((BookHighlight) -> Void)?
    var onDeleteHighlight: ((BookHighlight) -> Void)?
    var onReplace: ((String) -> Void)?
    var onCopy: ((String) -> Void)?
    var onPageTap: ((CGPoint) -> Void)?

    private let chromeView = UIImageView()
    private var textViews: [ReaderPageTextView] = []
    private var titleViews: [UITextView] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.clipsToBounds = true
        chromeView.contentMode = .scaleAspectFill
        chromeView.clipsToBounds = true
        chromeView.isUserInteractionEnabled = false
        view.addSubview(chromeView)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        chromeView.frame = view.bounds
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        PerfProbe.shared.pageDidAppear()
    }

    func configure(
        chromeImage: UIImage?, background: UIColor, pages: [ReaderPageDisplayContent],
        plan: ReaderLayoutPlan, allowsSelection: Bool
    ) {
        loadViewIfNeeded()
        view.backgroundColor = background
        chromeView.image = chromeImage
        chromeView.isHidden = chromeImage == nil
        for view in textViews { view.removeFromSuperview() }
        for view in titleViews { view.removeFromSuperview() }
        textViews.removeAll()
        titleViews.removeAll()

        for content in pages {
            let column = max(0, min(content.column, plan.geometry.doublePage ? 1 : 0))
            let rect = plan.geometry.contentRect(column: column)
            if let title = content.titleAttributed, content.titleHeight > 0 {
                let titleView = UITextView()
                titleView.isEditable = false
                titleView.isSelectable = false
                titleView.isScrollEnabled = false
                titleView.backgroundColor = .clear
                titleView.textContainerInset = .zero
                titleView.textContainer.lineFragmentPadding = 0
                titleView.isUserInteractionEnabled = false
                titleView.attributedText = title
                titleView.frame = CGRect(
                    x: rect.minX, y: rect.minY,
                    width: rect.width, height: max(1, content.titleHeight)
                )
                view.addSubview(titleView)
                titleViews.append(titleView)
            }
            let body = ReaderPageTextView(content: content)
            body.allowsSelection = allowsSelection
            body.frame = CGRect(
                x: rect.minX, y: rect.minY + content.titleHeight,
                width: rect.width, height: max(1, content.bodyAvailableHeight)
            )
            body.onSelectionStateChanged = { [weak self] active in
                self?.onSelectionState?(active)
            }
            body.onHighlightSelection = { [weak self] range, style, text in
                self?.onHighlight?(range, style, text)
            }
            body.onDeleteSelectionHighlights = { [weak self] range in
                self?.onDeleteHighlights?(range)
            }
            body.onRecolorHighlight = { [weak self] highlight, style in
                self?.onRecolorHighlight?(highlight, style)
            }
            body.onEditHighlightNote = { [weak self] highlight in
                self?.onEditHighlightNote?(highlight)
            }
            body.onDeleteHighlight = { [weak self] highlight in
                self?.onDeleteHighlight?(highlight)
            }
            body.onReplaceSelection = { [weak self] text in
                self?.onReplace?(text)
            }
            body.onCopySelection = { [weak self] text in
                self?.onCopy?(text)
            }
            body.onTap = { [weak self, weak body] point in
                guard let self, let body else { return }
                self.onPageTap?(body.convert(point, to: nil))
            }
            view.addSubview(body)
            textViews.append(body)
        }
    }
}

private extension UIColor {
    var isDark: Bool {
        var white: CGFloat = 0
        var alpha: CGFloat = 0
        if getWhite(&white, alpha: &alpha) { return white < 0.5 }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &alpha)
        return (0.299 * r + 0.587 * g + 0.114 * b) < 0.5
    }
}
