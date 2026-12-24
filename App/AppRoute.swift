import SwiftUI
import LegadoCore

/// 跨页面导航目的地：书源管理、书籍详情、目录。
/// 阅读器由 `AppEnvironment.openReader` 触发全屏呈现（见 `RootTabView.fullScreenCover`）。
enum AppRoute: Hashable {
    case sourceList
    case bookDetail(Book)
    case toc(Book)
    case replaceRules
    case highlightRules
    case layoutArchive
    case ttsEngines
    case cacheManagement
    case backup
    case webDav
    case autoTask
    case cacheExport(Book)
    case rssSourceList
    case rssCache
    case rssArticles
    case ruleSubs
    case dictRules
    case txtTocRules
    case themeArchive
    case appIcon
    case bottomBarSkin
    case keyboardAssist
    case welcome
    // Phase 10：Web/MCP、诊断、帮助中心、检查更新
    case webService
    case diagnostics
    case helpCenter
    case updates
}

/// 统一的路由视图构造器，各 Tab 的 NavigationStack 共用。
struct AppRouteView: View {
    let route: AppRoute

    var body: some View {
        switch route {
        case .sourceList:
            SourceListView()
        case .bookDetail(let book):
            BookDetailView(book: book)
        case .toc(let book):
            TocView(book: book)
        case .replaceRules:
            ReplaceRulesView()
        case .highlightRules:
            HighlightRulesView()
        case .layoutArchive:
            LayoutArchiveView()
        case .ttsEngines:
            TTSEngineListView()
        case .cacheManagement:
            CacheManagementView()
        case .backup:
            BackupView()
        case .webDav:
            WebDAVView()
        case .autoTask:
            AutoTaskView()
        case .cacheExport(let book):
            BookCacheExportView(book: book)
        case .rssSourceList:
            RssSourceListView()
        case .rssCache:
            RssCacheView()
        case .rssArticles:
            RSSView(embedded: true)
        case .ruleSubs:
            RuleSubListView()
        case .dictRules:
            DictRulesView()
        case .txtTocRules:
            TxtTocRulesView()
        case .themeArchive:
            ThemeArchiveView()
        case .appIcon:
            AppIconView()
        case .bottomBarSkin:
            BottomBarSkinView()
        case .keyboardAssist:
            KeyboardAssistView()
        case .welcome:
            WelcomeView()
        case .webService:
            WebServiceView()
        case .diagnostics:
            DiagnosticsView()
        case .helpCenter:
            HelpCenterView()
        case .updates:
            UpdateCheckView()
        }
    }
}

extension View {
    /// 注册 `AppRoute` 的导航目的地。
    func appRoutes() -> some View {
        navigationDestination(for: AppRoute.self) { route in
            AppRouteView(route: route)
        }
    }
}
