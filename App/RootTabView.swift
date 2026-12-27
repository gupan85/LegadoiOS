import SwiftUI
import UIKit
import LegadoCore
import LegadoUI

/// 根导航：iOS 26 原生 TabView + Liquid Glass 悬浮底栏。
/// 各 Tab 均为独立 NavigationStack，书源管理从「我的」或书架菜单进入。
struct RootTabView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.colorScheme) private var colorScheme
    @State private var selection: AppTab = .bookshelf
    @State private var bookshelfPath = NavigationPath()
    @State private var exploreBatch = ExploreBatchBridge()
    @State private var exploreSearch = ExploreSearchBridge()
    @State private var shelfBatch = BookshelfBatchBridge()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var app = app
        let theme = app.theme(systemIsDark: colorScheme == .dark)

        TabView(selection: $selection) {
            Tab(AppTab.bookshelf.title, systemImage: AppTab.bookshelf.systemImage, value: AppTab.bookshelf) {
                BookshelfView(path: $bookshelfPath, batchBridge: shelfBatch)
            }
            if app.settings.showExploreTab {
                Tab(AppTab.rankings.title, systemImage: AppTab.rankings.systemImage, value: AppTab.rankings) {
                    RankingsView { keyword in
                        exploreSearch.requestSearch(keyword: keyword)
                        selection = .explore
                    }
                }
                Tab(AppTab.explore.title, systemImage: AppTab.explore.systemImage, value: AppTab.explore) {
                    ExploreView(batchBridge: exploreBatch, searchBridge: exploreSearch)
                }
            }
            Tab(AppTab.profile.title, systemImage: AppTab.profile.systemImage, value: AppTab.profile) {
                ProfileView()
            }
        }
        .tint(theme.accent)
        .legadoTheme(theme)
        .onChange(of: theme, initial: true) { _, newTheme in
            NavigationBackIndicatorTint.apply(accent: newTheme.accent)
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory {
            if selection == .explore, exploreBatch.isPresented {
                ExploreBatchBarContent(bridge: exploreBatch)
            } else if selection == .bookshelf, shelfBatch.isPresented {
                BookshelfBatchBarContent(bridge: shelfBatch)
            } else {
                ReadingAccessoryView { book, action in
                    app.openReader(book, autoReadAloudAction: action)
                }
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
            .tint(theme.accent)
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
    case bookshelf, rankings, explore, profile

    var title: String {
        switch self {
        case .bookshelf: "书架"
        case .explore: "发现"
        case .rankings: "榜单"
        case .profile: "我的"
        }
    }

    var systemImage: String {
        switch self {
        case .bookshelf: "books.vertical"
        case .explore: "safari"
        case .rankings: "chart.bar.xaxis"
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
                Image(systemName: "book.pages")
                    .font(.body.weight(.medium))
                    .foregroundStyle(theme.accent)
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

/// 二级页返回箭头主题色：iOS 26 Liquid Glass 返回钮不随 tintColor 着色，只认 backIndicatorImage。
/// 仅改外观代理不够（当前已存在的导航栏不会刷新），因此同步刷新现有导航栏实例，保留原生侧滑返回手势。
@MainActor
private enum NavigationBackIndicatorTint {
    static func apply(accent: Color) {
        let image = UIImage(systemName: "chevron.left")?
            .withTintColor(UIColor(accent), renderingMode: .alwaysOriginal)
        UINavigationBar.appearance().backIndicatorImage = image
        UINavigationBar.appearance().backIndicatorTransitionMaskImage = image

        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                if let root = window.rootViewController {
                    refresh(in: root, image: image)
                }
            }
        }
    }

    private static func refresh(in controller: UIViewController, image: UIImage?) {
        if let navigation = controller as? UINavigationController {
            navigation.navigationBar.backIndicatorImage = image
            navigation.navigationBar.backIndicatorTransitionMaskImage = image
            navigation.navigationBar.setNeedsLayout()
        }
        for child in controller.children {
            refresh(in: child, image: image)
        }
        if let presented = controller.presentedViewController {
            refresh(in: presented, image: image)
        }
    }
}

#Preview {
    RootTabView()
        .environment(AppEnvironment())
}
