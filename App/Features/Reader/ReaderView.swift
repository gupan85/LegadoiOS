import SwiftUI
import UIKit
import LegadoCore
import LegadoReader
import LegadoUI
import LegadoPlayback

/// 阅读器使用的语义配色（由 `ReadConfig` 按当前方案解析的 `ReaderPalette` 转换）。
struct ReaderColors {
    let palette: ReaderPalette

    var background: Color { Color(uiColor: UIColor(palette.background)) }
    var text: Color { Color(uiColor: UIColor(palette.text)) }
    var title: Color { Color(uiColor: UIColor(palette.title)) }
    var tip: Color { Color(uiColor: UIColor(palette.tip)) }
    var divider: Color { Color(uiColor: UIColor(palette.divider)) }
    var accent: Color { Color(uiColor: UIColor(palette.accent)) }
    var isDark: Bool { palette.isDark }
}

/// 阅读器外壳：仿真翻页容器（`UIPageViewController(.pageCurl)`）+ 九宫格点击/下拉书签 +
/// Liquid Glass 菜单 + 目录/书签/进度/排版面板。
struct ReaderView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: ReaderViewModel
    @State private var safeInsets = EdgeInsets(top: 59, leading: 0, bottom: 34, trailing: 0)

    init(
        app: AppEnvironment,
        book: Book,
        startChapterIndex: Int? = nil,
        startChapterPos: Int? = nil,
        autoReadAloudAction: ReaderAutoReadAloudAction = .none
    ) {
        _model = State(initialValue: ReaderViewModel(
            app: app, book: book,
            startChapterIndex: startChapterIndex, startChapterPos: startChapterPos,
            autoReadAloudAction: autoReadAloudAction
        ))
    }

    var body: some View {
        @Bindable var model = model
        let scheme = model.colorScheme(systemIsDark: systemColorScheme == .dark)
        let colors = ReaderColors(palette: model.palette(for: scheme))
        let showsSystemStatusBar = model.config.showSystemStatusBar
        let statusBarScheme: ColorScheme? = showsSystemStatusBar
            ? (model.prefersDarkStatusIcons(for: scheme) ? .light : .dark)
            : nil

        GeometryReader { proxy in
            ZStack {
                colors.background.ignoresSafeArea()
                content(colors: colors, scheme: scheme)
                if model.isParagraphMode, model.state == .ready {
                    ReaderParagraphModeView(model: model, colors: colors, safeInsets: safeInsets)
                        .transition(.opacity)
                }
                statusProbe
                if model.state == .ready {
                    // iPad 硬件键盘快捷键（左右翻页 / 上下章 / 空格菜单 / 书签 / 字号 / 目录 / 搜索）。
                    ReaderKeyboardShortcuts(model: model)
                }
                if model.menuVisible, model.state == .ready {
                    ReaderChrome(model: model, safeInsets: safeInsets, onClose: closeReader)
                        .transition(.opacity)
                }
                if let selection = model.highlightSelection {
                    ReaderHighlightActionBar(
                        existing: false,
                        onColor: { style in Task { await model.confirmHighlight(style: style) } },
                        onNote: { model.addHighlightWithNote() },
                        onCopy: { model.copyHighlightText(selection.text) },
                        onDelete: nil,
                        onCancel: { model.cancelHighlightSelection() }
                    )
                }
                if let target = model.highlightMenuTarget {
                    ReaderHighlightActionBar(
                        existing: true,
                        onColor: { style in Task { await model.updateHighlightStyle(style, for: target) } },
                        onNote: { model.startNoteEditing(target) },
                        onCopy: { model.copyHighlightText(target.bookText) },
                        onDelete: { Task { await model.deleteHighlight(target) } },
                        onCancel: { model.dismissHighlightMenu() }
                    )
                }
                if model.showsReadAloudReturnBar {
                    VStack {
                        Spacer()
                        HStack(spacing: 10) {
                            Image(systemName: model.isReadAloudPlaying ? "waveform" : "pause.circle")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(theme.accent)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(model.isReadAloudPlaying ? "正在朗读" : "朗读已暂停")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(theme.textPrimary)
                                Text(Self.shortReadAloudText(app.readAloud.currentText))
                                    .font(.caption2)
                                    .foregroundStyle(theme.textSecondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            Button("回到朗读位置") { model.returnToReadAloud() }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(theme.accent)
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("reader.aloud.return")
                            Button("从当前页朗读") { model.restartReadAloudFromCurrentPage() }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(theme.accent)
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("reader.aloud.restart")
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .glassEffect(.regular, in: Capsule())
                        .padding(.horizontal, 16)
                        .padding(.bottom, safeInsets.bottom + 14)
                    }
                    .environment(\.colorScheme, theme.isDark ? .dark : .light)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
                if let toast = model.toast {
                    VStack {
                        Spacer()
                        Text(toast)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(theme.textPrimary)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .glassEffect(.regular, in: Capsule())
                            .padding(.bottom, 110)
                            .accessibilityIdentifier("reader.toast")
                    }
                    .environment(\.colorScheme, theme.isDark ? .dark : .light)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .animation(.easeInOut(duration: 0.18), value: model.menuVisible)
            .animation(.easeInOut(duration: 0.2), value: model.toast)
            .onAppear {
                syncSafeArea(size: proxy.size)
            }
            .onChange(of: proxy.size) { _, newValue in
                syncSafeArea(size: newValue)
            }
            .onChange(of: showsSystemStatusBar) { _, _ in
                // 非灵动岛设备显隐状态栏会改变安全区顶部；等系统完成状态栏布局后再同步视口。
                Task { @MainActor in syncSafeArea(size: proxy.size) }
            }
        }
        .ignoresSafeArea()
        .statusBarHidden(!showsSystemStatusBar)
        .preferredColorScheme(statusBarScheme)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .task {
            PerfProbe.shared.attach(model: model)
            await model.start()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                Task { await model.persistProgressNow() }
            }
        }
        .onDisappear {
            PerfProbe.shared.readerDisappeared(modelID: ObjectIdentifier(model).hashValue % 100000)
            model.suspendForDismiss()
            Task { await model.persistProgressNow() }
        }
        .sheet(item: $model.activeSheet) { sheet in
            // 弹出面板统一跟随全局界面主题与明暗，不受书页配色影响。
            Group {
                switch sheet {
                case .toc:
                    ReaderTocSheet(model: model)
                case .bookmarks:
                    ReaderBookmarksSheet(model: model)
                case .progress:
                    ReaderProgressSheet(model: model)
                case .settings:
                    ReaderSettingsSheet(model: model, scheme: scheme)
                case .replace:
                    ReaderReplaceSheet(model: model)
                case .highlights:
                    ReaderHighlightsSheet(model: model)
                case .search:
                    ReaderSearchSheet(model: model)
                case .reviews:
                    ReaderReviewSheet(model: model, review: model.review)
                case .readAloud:
                    ReaderReadAloudSheet(model: model)
                }
            }
            .tint(theme.accent)
            .legadoTheme(theme)
            .preferredColorScheme(theme.isDark ? .dark : .light)
        }
        .alert("标注笔记", isPresented: Binding(
            get: { model.noteEditingHighlight != nil },
            set: { presented in if !presented { model.cancelNoteEditing() } }
        )) {
            TextField("笔记内容", text: Binding(
                get: { model.noteDraft },
                set: { model.noteDraft = $0 }
            ))
            .accessibilityIdentifier("reader.highlight.noteField")
            Button("取消", role: .cancel) { model.cancelNoteEditing() }
            Button("保存") { model.saveNoteEditing() }
                .accessibilityIdentifier("reader.highlight.noteSave")
        } message: {
            if let editing = model.noteEditingHighlight {
                Text(String(editing.bookText.prefix(80)))
            }
        }
        .alert("本书备忘", isPresented: Binding(
            get: { model.memoEditing },
            set: { presented in if !presented { model.cancelMemoEditing() } }
        )) {
            TextField("备忘内容…", text: Binding(
                get: { model.memoDraft },
                set: { model.memoDraft = $0 }
            ))
            .accessibilityIdentifier("reader.memo.field")
            Button("取消", role: .cancel) { model.cancelMemoEditing() }
            Button("保存") { model.saveMemoEditing() }
                .accessibilityIdentifier("reader.memo.save")
        } message: {
            Text(model.book.name.isEmpty ? "本书备忘" : "《\(model.book.name)》备忘")
        }
    }

    // MARK: - Content states

    @ViewBuilder
    private func content(colors: ReaderColors, scheme: ReaderColorScheme) -> some View {
        switch model.state {
        case .idle, .loading:
            loadingView(colors: colors)
        case .failed(let message):
            failureView(message: message, colors: colors)
        case .ready:
            ZStack {
                ReaderPagesContainer(
                    model: model,
                    unit: model.currentUnit,
                    scheme: scheme,
                    token: model.renderToken(scheme: scheme),
                    locked: model.isCurlLocked
                )
                .accessibilityIdentifier("reader.pages")
                if !model.reviewAnchors.isEmpty && !model.isParagraphMode {
                    // 段评图标层：仅叠加在右侧留白区，不参与分页、不改动正文排版。
                    ReaderReviewOverlay(
                        anchors: model.reviewAnchors,
                        scale: model.config.reviewIconScale,
                        colorHex: model.config.reviewIconColor,
                        svgTemplate: model.config.reviewIconSvg,
                        fallbackColor: theme.accent
                    ) { anchor in
                        model.openReview(anchor: anchor)
                    }
                    .accessibilityIdentifier("reader.reviews.overlay")
                }
                if model.fontDownload != nil || (model.isPaginating && !model.menuVisible) {
                    VStack {
                        if let download = model.fontDownload {
                            HStack(spacing: 6) {
                                ProgressView(value: download.progress).frame(width: 44).controlSize(.mini)
                                Text("正在下载\(download.title)字体 \(Int((download.progress * 100).rounded()))%")
                                    .font(.caption.monospacedDigit())
                            }
                            .foregroundStyle(theme.textPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .glassEffect(.regular, in: Capsule())
                            .padding(.top, 10)
                            .accessibilityIdentifier("reader.fontDownload")
                        } else if model.isPaginating && !model.menuVisible {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("正在排版…").font(.caption)
                            }
                            .foregroundStyle(theme.textPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .glassEffect(.regular, in: Capsule())
                            .padding(.top, 10)
                        }
                        Spacer()
                    }
                    .allowsHitTesting(false)
                }
            }
        }
    }

    private func loadingView(colors: ReaderColors) -> some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.regular)
                .tint(theme.accent)
            Text(model.book.name.isEmpty ? "正在打开书籍…" : "正在打开《\(model.book.name)》…")
                .font(.footnote)
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
                .padding(.horizontal, 24)
            if let download = model.fontDownload {
                Text("正在下载\(download.title)字体 \(Int((download.progress * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(theme.textSecondary)
                    .accessibilityIdentifier("reader.loading.font")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(colors.background.ignoresSafeArea())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("reader.loading")
    }

    private func failureView(message: String, colors: ReaderColors) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
                .foregroundStyle(theme.accent)
            Text("打开失败")
                .font(.headline)
                .foregroundStyle(theme.textPrimary)
            Text(message)
                .font(.footnote)
                .multilineTextAlignment(.center)
                .foregroundStyle(theme.textSecondary)
                .padding(.horizontal, 28)
            HStack(spacing: 12) {
                Button("返回") { closeReader() }
                    .buttonStyle(.bordered)
                    .tint(theme.textSecondary)
                    .accessibilityIdentifier("reader.fail.back")
                Button("重试") { model.retry() }
                    .buttonStyle(.borderedProminent)
                    .tint(theme.accent)
                    .accessibilityIdentifier("reader.fail.retry")
            }
        }
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(colors.background.ignoresSafeArea())
        .accessibilityIdentifier("reader.failed")
    }

    private var configFont: String { model.config.textFont }

    /// 供 XCUITest 读取的页码探针（视觉不可见，不参与交互）。
    private var statusProbe: some View {
        Text("ch\(model.chapterIndex + 1).p\(model.pageIndex + 1)/\(max(1, model.pages.count)).u\(model.unitCount).f=\(ReaderFontCatalog.probeKey(for: configFont)).r\(model.replaceHitRuleCount).rm\(model.replaceMatchCount).hl\(model.currentHighlightCount).hr\(model.ruleHighlightMatchCount).sr\(model.searchResultCount).pm\(model.isParagraphMode ? 1 : 0).ap\(model.isAutoPaging ? 1 : 0).tts\(model.readAloudStateCode).al\(model.readAloudItemDisplayIndex)")
            .font(.system(size: 2))
            .foregroundStyle(.clear)
            .frame(width: 2, height: 2)
            .opacity(0.02)
            .allowsHitTesting(false)
            .accessibilityIdentifier("reader.status")
    }

    private static func shortReadAloudText(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 22 else { return trimmed }
        return String(trimmed.prefix(22)) + "…"
    }

    private func closeReader() {
        Task { await model.persistProgressNow() }
        dismiss()
    }

    private func syncSafeArea(size: CGSize) {
        safeInsets = Self.edgeInsets(from: ReaderViewModel.currentSafeAreaInsets())
        model.updateViewport(size: size)
    }

    private static func edgeInsets(from insets: UIEdgeInsets) -> EdgeInsets {
        EdgeInsets(top: insets.top, leading: insets.left, bottom: insets.bottom, trailing: insets.right)
    }
}

// MARK: - Chrome (top / bottom menus)

private struct ReaderChrome: View {
    @Environment(\.legadoTheme) private var theme
    let model: ReaderViewModel
    let safeInsets: EdgeInsets
    let onClose: () -> Void
    /// 拖动本章进度条时的预览页下标（未拖动为 nil）。
    @State private var chapterPreviewPage: Int?

    var body: some View {
        ZStack {
            theme.textPrimary.opacity(0.16)
                .ignoresSafeArea()
                .onTapGesture { model.toggleMenu() }
                .accessibilityIdentifier("reader.dim")
            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                bottomBar
            }
            .padding(.horizontal, 12)
            .padding(.top, max(8, safeInsets.top))
            .padding(.bottom, max(10, safeInsets.bottom))
        }
        // 覆盖外层按书页明暗设置的 colorScheme，保证 Liquid Glass 与全局主题文字/图标同色阶。
        .environment(\.colorScheme, theme.isDark ? .dark : .light)
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Button(action: onClose) {
                Image(systemName: "chevron.left")
                    .font(.body.weight(.semibold))
                    .frame(width: 38, height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(theme.accent)
            .accessibilityLabel("返回")
            .accessibilityIdentifier("reader.back")

            VStack(alignment: .leading, spacing: 2) {
                Text(model.book.name.isEmpty ? "阅读" : model.book.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                Text(model.chapterTitle.isEmpty ? "第 \(model.chapterIndex + 1) 章" : model.chapterTitle)
                    .font(.caption)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button {
                model.toggleBookmark()
            } label: {
                Image(systemName: model.currentPageHasBookmark ? "bookmark.fill" : "bookmark")
                    .font(.body.weight(.medium))
                    .foregroundStyle(model.currentPageHasBookmark ? theme.accent : theme.textPrimary)
                    .frame(width: 38, height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(model.currentPageHasBookmark ? "移除书签" : "添加书签")
            .accessibilityIdentifier("reader.bookmark.toggle")
            Button {
                model.openSheet(.search)
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.body.weight(.medium))
                    .foregroundStyle(theme.textPrimary)
                    .frame(width: 38, height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("搜索")
            .accessibilityIdentifier("reader.search")
            Menu {
                Button {
                    model.toggleAutoPage()
                } label: {
                    Label(model.isAutoPaging ? "停止自动翻页" : "自动翻页", systemImage: model.isAutoPaging ? "pause.circle" : "play.circle")
                }
                .accessibilityIdentifier("reader.autoPage")
                Button {
                    model.toggleParagraphMode()
                } label: {
                    Label("段落模式", systemImage: "list.bullet.below.rectangle")
                }
                .accessibilityIdentifier("reader.paragraphMode")
                Button {
                    model.startMemoEditing()
                } label: {
                    Label("本书备忘", systemImage: "note.text")
                }
                .accessibilityIdentifier("reader.memo")
                Button {
                    model.openReviewOverview()
                } label: {
                    Label("段落评论", systemImage: "text.bubble")
                }
                .accessibilityIdentifier("reader.reviews")
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.body.weight(.medium))
                    .foregroundStyle(theme.textPrimary)
                    .frame(width: 38, height: 38)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("更多")
            .accessibilityIdentifier("reader.more")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    private var bottomBar: some View {
        let pageCount = max(1, model.pages.count)
        let shownPage = min(max(0, chapterPreviewPage ?? model.pageIndex), pageCount - 1) + 1
        return VStack(spacing: 10) {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Text(model.chapterTitle.isEmpty ? "第 \(model.chapterIndex + 1) 章" : model.chapterTitle)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text("\(shownPage)/\(pageCount)")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(chapterPreviewPage != nil ? theme.accent : theme.textSecondary)
                }
                ChapterScrubber(
                    pageCount: pageCount,
                    pageIndex: model.pageIndex,
                    accent: theme.accent,
                    trackColor: theme.textSecondary.opacity(0.2),
                    previewPage: $chapterPreviewPage,
                    onSeek: { model.jumpToPage($0) }
                )
            }

            playbackRow

            Rectangle()
                .fill(theme.textSecondary.opacity(0.15))
                .frame(height: 0.5)

            HStack(spacing: 4) {
                barButton("目录", icon: "list.bullet", id: "reader.toc") { model.openSheet(.toc) }
                barButton("书签", icon: "bookmark", id: "reader.bookmarks") { model.openSheet(.bookmarks) }
                barButton("进度", icon: "slider.horizontal.3", id: "reader.progress") { model.openSheet(.progress) }
                barButton("排版", icon: "textformat.size", id: "reader.settings") { model.openSheet(.settings) }
                barButton("标注", icon: "highlighter", id: "reader.highlights") { model.openSheet(.highlights) }
                barButton("替换", icon: "wand.and.stars", id: "reader.replace") { model.openSheet(.replace) }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 14)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
    }

    /// 播放控制行：停止（左端弱化）— 上一章/上一句/播放暂停/下一句/下一章（居中成组）— 朗读设置。
    private var playbackRow: some View {
        let aloud = model.app.readAloud
        return HStack(spacing: 0) {
            transportButton("stop.fill", label: "停止", id: "reader.aloud.stop", enabled: model.isReadAloudActive, fontSize: 20, width: 40, muted: true) {
                model.stopReadAloud()
            }
            Spacer(minLength: 4)
            HStack(spacing: 2) {
                transportButton("backward.end.fill", label: "上一章", id: "reader.aloud.prevChapter", enabled: model.isReadAloudActive && aloud.canGoPrevChapter, fontSize: 26, width: 42) {
                    aloud.previousChapter()
                }
                transportButton("backward.frame.fill", label: "上一句", id: "reader.aloud.prevSentence", enabled: model.isReadAloudActive && aloud.canGoPrevItem, fontSize: 26, width: 42) {
                    _ = aloud.previousSentence()
                }
                transportButton(
                    model.isReadAloudPlaying ? "pause.fill" : "play.fill",
                    label: model.isReadAloudPlaying ? "暂停" : "播放",
                    id: "reader.aloud.playPause",
                    enabled: true,
                    fontSize: 35,
                    weight: .semibold,
                    width: 52,
                    height: 52
                ) {
                    model.handleReadAloudPlayPause()
                }
                transportButton("forward.frame.fill", label: "下一句", id: "reader.aloud.nextSentence", enabled: model.isReadAloudActive && aloud.canGoNextItem, fontSize: 26, width: 42) {
                    _ = aloud.nextSentence()
                }
                transportButton("forward.end.fill", label: "下一章", id: "reader.aloud.nextChapter", enabled: model.isReadAloudActive && aloud.canGoNextChapter, fontSize: 26, width: 42) {
                    aloud.nextChapter()
                }
            }
            Spacer(minLength: 4)
            transportButton("waveform", label: "朗读", id: "reader.readAloud", enabled: true, fontSize: 20, width: 40, active: model.isReadAloudPlaying) {
                model.openSheet(.readAloud)
            }
        }
    }

    private func transportButton(
        _ icon: String,
        label: String,
        id: String,
        enabled: Bool,
        fontSize: CGFloat,
        weight: Font.Weight = .medium,
        width: CGFloat = 44,
        height: CGFloat = 48,
        active: Bool = false,
        muted: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: fontSize, weight: weight))
                .foregroundStyle(active ? theme.accent : (enabled ? (muted ? theme.textSecondary : theme.textPrimary) : theme.textSecondary.opacity(0.45)))
                .frame(width: width, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private func barButton(_ title: String, icon: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.body.weight(.medium))
                    .frame(height: 20)
                Text(title)
                    .font(.caption)
            }
            .foregroundStyle(theme.textPrimary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }
}

/// Apple Music 风格胶囊本章进度条：常态 8pt、拖动 12pt，点按或拖动在本章内跳页，松手才提交跳页。
private struct ChapterScrubber: View {
    let pageCount: Int
    let pageIndex: Int
    let accent: Color
    let trackColor: Color
    @Binding var previewPage: Int?
    let onSeek: (Int) -> Void

    private var isDragging: Bool { previewPage != nil }
    private var trackHeight: CGFloat { isDragging ? 12 : 8 }
    private var displayedIndex: Int { min(max(0, previewPage ?? pageIndex), pageCount - 1) }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(trackColor)
                Capsule()
                    .fill(accent)
                    .frame(width: min(proxy.size.width, max(trackHeight, proxy.size.width * CGFloat(displayedIndex + 1) / CGFloat(pageCount))))
            }
            .frame(width: proxy.size.width, height: trackHeight)
            .frame(height: 28)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        previewPage = targetPage(x: value.location.x, width: proxy.size.width)
                    }
                    .onEnded { value in
                        let target = targetPage(x: value.location.x, width: proxy.size.width)
                        previewPage = nil
                        onSeek(target)
                    }
            )
        }
        .frame(height: 28)
        .animation(.snappy(duration: 0.15), value: isDragging)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("本章进度")
        .accessibilityValue("\(displayedIndex + 1)/\(pageCount)")
        .accessibilityAdjustableAction { direction in
            let current = min(max(0, pageIndex), pageCount - 1)
            switch direction {
            case .increment: onSeek(min(pageCount - 1, current + 1))
            case .decrement: onSeek(max(0, current - 1))
            @unknown default: break
            }
        }
        .accessibilityIdentifier("reader.chapterProgress")
    }

    private func targetPage(x: CGFloat, width: CGFloat) -> Int {
        guard pageCount > 1, width > 0 else { return 0 }
        let fraction = min(1, max(0, x / width))
        return min(pageCount - 1, Int(fraction * CGFloat(pageCount)))
    }
}

// MARK: - 标注操作条

/// 长按选段 / 点击已有标注后的浮动操作条：5 色预设 + 笔记/复制/删除/取消。
private struct ReaderHighlightActionBar: View {
    @Environment(\.legadoTheme) private var theme
    let existing: Bool
    let onColor: (HighlightStyle) -> Void
    let onNote: () -> Void
    let onCopy: () -> Void
    let onDelete: (() -> Void)?
    let onCancel: () -> Void

    private var prefix: String { existing ? "reader.highlightMenu" : "reader.highlight" }

    var body: some View {
        VStack {
            Spacer()
            VStack(spacing: 10) {
                HStack(spacing: 14) {
                    ForEach(Array(HighlightStyle.manualPresets.enumerated()), id: \.element.id) { index, preset in
                        Button {
                            onColor(preset.style)
                        } label: {
                            Circle()
                                .fill(Color(uiColor: UIColor(preset.style.fillRGBA ?? ReaderRGBA(r: 1, g: 0.9, b: 0.4))))
                                .frame(width: 26, height: 26)
                                .overlay(
                                    Circle().strokeBorder(theme.textPrimary.opacity(0.25), lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("高亮\(preset.name)")
                        .accessibilityIdentifier("\(prefix).color.\(index)")
                    }
                }
                HStack(spacing: 10) {
                    actionButton("笔记", icon: "note.text", id: "\(prefix).note", action: onNote)
                    actionButton("复制", icon: "doc.on.doc", id: "\(prefix).copy", action: onCopy)
                    if let onDelete {
                        actionButton("删除", icon: "trash", id: "\(prefix).delete", action: onDelete)
                    }
                    actionButton("取消", icon: "xmark", id: "\(prefix).cancel", action: onCancel)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .padding(.horizontal, 16)
            .padding(.bottom, 92)
        }
        .environment(\.colorScheme, theme.isDark ? .dark : .light)
    }

    private func actionButton(_ title: String, icon: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.caption)
                Text(title).font(.caption.weight(.medium))
            }
            .foregroundStyle(theme.textPrimary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }
}

#Preview {
    NavigationStack {
        ReaderView(
            app: AppEnvironment(),
            book: Book(bookUrl: "preview", origin: Book.localOrigin, name: "示例书籍", author: "作者")
        )
    }
    .legadoTheme(.light)
}
