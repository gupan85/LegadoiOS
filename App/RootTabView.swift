import SwiftUI
import LegadoCore
import LegadoUI

/// 根导航：iOS 26 原生 TabView + Liquid Glass 悬浮底栏。
/// 四个 Tab 均为独立 NavigationStack，后续 Phase 在各自目录内扩展。
struct RootTabView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.colorScheme) private var colorScheme
    @State private var selection: AppTab = .bookshelf
    @State private var bookshelfPath = NavigationPath()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var app = app
        let theme = app.theme(systemIsDark: colorScheme == .dark)
        let skin = app.bottomBarSkin
        let usesCustomSkin = skin.id != BottomBarSkinCatalog.defaultID
        let barTint = usesCustomSkin ? (Color(hex: skin.accentColor) ?? theme.accent) : theme.accent

        TabView(selection: $selection) {
            Tab(AppTab.bookshelf.title, systemImage: AppTab.bookshelf.systemImage, value: AppTab.bookshelf) {
                BookshelfView(path: $bookshelfPath)
            }
            if app.settings.showExploreTab {
                Tab(AppTab.explore.title, systemImage: AppTab.explore.systemImage, value: AppTab.explore) {
                    ExploreView()
                }
            }
            Tab(AppTab.source.title, systemImage: AppTab.source.systemImage, value: AppTab.source) {
                NavigationStack {
                    SourceListView()
                }
            }
            Tab(AppTab.profile.title, systemImage: AppTab.profile.systemImage, value: AppTab.profile) {
                ProfileView()
            }
        }
        .tint(barTint)
        .legadoTheme(theme)
        .tabBarMinimizeBehavior(.onScrollDown)
        .background(
            BottomBarSkinAppearance(skin: skin)
                .frame(width: 1, height: 1)
                .opacity(0.01)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        )
        .tabViewBottomAccessory {
            ReadingAccessoryView { book, action in
                app.openReader(book, autoReadAloudAction: action)
            }
        }
        .fullScreenCover(item: $app.readerPresentation) { item in
            Group {
                if LocalBookImporter.isPDF(item.book) {
                    // PDF：PDFKit 渲染/缩放/大纲/页码定位（与文本阅读器共用书架进度字段）
                    PdfReaderView(
                        app: app, book: item.book,
                        startChapterIndex: item.startChapterIndex, startChapterPos: item.startChapterPos
                    )
                } else {
                    ReaderView(
                        app: app, book: item.book,
                        startChapterIndex: item.startChapterIndex, startChapterPos: item.startChapterPos,
                        autoReadAloudAction: item.autoReadAloudAction
                    )
                }
            }
            // 每次呈现使用独立身份：避免关闭动画未结束时再次打开复用旧的 @State 阅读器模型。
            .id(item.id)
            .legadoTheme(theme)
        }
        .background(theme.background.ignoresSafeArea())
        .task {
            await app.bootstrap()
            await app.waitForStartupWarmup()
            await app.runDueAutoTasks()
            await PerfProbe.shared.runIfNeeded(app: app)
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .active:
                // 回到前台补跑错过的自动任务/到期备份，并刷新缓存统计。
                Task {
                    await app.runDueAutoTasks()
                    if await app.runAutoBackupIfDue() == false {
                        await app.refreshAudioCacheState()
                    }
                    app.scheduleBackgroundTasks()
                }
            case .background:
                app.scheduleBackgroundTasks()
            default:
                break
            }
        }
    }
}

enum AppTab: Hashable {
    case bookshelf, explore, source, profile

    var title: String {
        switch self {
        case .bookshelf: "书架"
        case .explore: "发现"
        case .source: "书源"
        case .profile: "我的"
        }
    }

    var systemImage: String {
        switch self {
        case .bookshelf: "books.vertical"
        case .explore: "safari"
        case .source: "list.bullet.rectangle"
        case .profile: "person.crop.circle"
        }
    }
}

/// 底栏上方的小型 Liquid Glass 附属条：左侧继续阅读入口，右侧平级朗读控件（上一句 / 播放暂停 / 下一句）。
private struct ReadingAccessoryView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme
    let onOpen: (Book, ReaderAutoReadAloudAction) -> Void

    private var currentBook: Book? {
        let reading = app.books.filter { $0.durChapterTime > 0 }
        if let latest = reading.max(by: { $0.durChapterTime < $1.durChapterTime }) { return latest }
        return app.books.min { $0.order < $1.order }
    }

    private var isReadingCurrentBook: Bool {
        guard let book = currentBook else { return false }
        return app.readAloud.bookID == book.bookUrl
    }

    private var isCurrentBookReadAloudActive: Bool {
        isReadingCurrentBook && app.readAloud.isActive
    }

    private var isCurrentBookPlaying: Bool {
        isReadingCurrentBook && app.readAloud.isPlaying
    }

    private var playPauseLabel: String {
        if isCurrentBookPlaying { return "暂停朗读" }
        return isCurrentBookReadAloudActive ? "继续朗读" : "开始朗读"
    }

    /// 底栏图集皮肤：默认皮肤保持原有图标与主题强调色；自定义皮肤使用皮肤符号与强调色。
    private var accessorySymbol: String {
        let skin = app.bottomBarSkin
        return skin.id == BottomBarSkinCatalog.defaultID ? "book.pages" : skin.symbolName
    }

    private var accessoryAccent: Color {
        let skin = app.bottomBarSkin
        if skin.id == BottomBarSkinCatalog.defaultID { return theme.accent }
        return Color(hex: skin.accentColor) ?? theme.accent
    }

    private var subtitle: String {
        guard let book = currentBook else { return "从「发现」搜索或导入书源开始" }
        let base: String
        if let reading = book.durChapterTitle, !reading.isEmpty {
            base = "读到：\(reading)"
        } else if let latest = book.latestChapterTitle, !latest.isEmpty {
            base = "最新：\(latest)"
        } else {
            base = "共 \(app.bookCount) 本藏书"
        }
        if let percent = book.readingProgressPercent {
            return "\(base) · \(percent)"
        }
        return base
    }

    var body: some View {
        HStack(spacing: 12) {
            continueReadingButton
            if let book = currentBook {
                HStack(spacing: 0) {
                    AccessoryTransportButton(
                        symbol: "backward.frame.fill",
                        label: "上一句",
                        identifier: "accessory.previousSentence",
                        enabled: !isCurrentBookReadAloudActive || app.readAloud.canGoPrevItem,
                        tint: theme.accent
                    ) {
                        onOpen(book, .previousSentence)
                    }
                    AccessoryTransportButton(
                        symbol: isCurrentBookPlaying ? "pause.fill" : "play.fill",
                        label: playPauseLabel,
                        identifier: "accessory.playPause",
                        enabled: true,
                        tint: theme.accent
                    ) {
                        if isCurrentBookReadAloudActive {
                            app.readAloud.togglePlayPause()
                        } else {
                            onOpen(book, .play)
                        }
                    }
                    AccessoryTransportButton(
                        symbol: "forward.frame.fill",
                        label: "下一句",
                        identifier: "accessory.nextSentence",
                        enabled: !isCurrentBookReadAloudActive || app.readAloud.canGoNextItem,
                        tint: theme.accent
                    ) {
                        onOpen(book, .nextSentence)
                    }
                }
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
    }

    private var continueReadingButton: some View {
        Button {
            if let book = currentBook { onOpen(book, .none) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: accessorySymbol)
                    .font(.body.weight(.medium))
                    .foregroundStyle(accessoryAccent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(currentBook?.name ?? "还没有在读的书")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(currentBook == nil)
        .accessibilityIdentifier("accessory.continueReading")
    }
}

/// 附属条右侧的平级朗读控件：独立 44pt 命中区，禁用态降低强调色透明度。
private struct AccessoryTransportButton: View {
    let symbol: String
    let label: String
    let identifier: String
    let enabled: Bool
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(tint.opacity(enabled ? 1 : 0.35))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}

#Preview {
    RootTabView()
        .environment(AppEnvironment())
}
