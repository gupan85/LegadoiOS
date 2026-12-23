import SwiftUI
import LegadoCore

/// 阅读器硬件键盘快捷键（iPad）：动作与按键分离，便于单测映射、iPad 实体键盘直接触发。
enum ReaderShortcut: String, CaseIterable, Hashable, Sendable {
    case prevPage
    case nextPage
    case prevChapter
    case nextChapter
    case toggleMenu
    case toggleBookmark
    case increaseFont
    case decreaseFont
    case openToc
    case openSearch

    var key: KeyEquivalent {
        switch self {
        case .prevPage: .leftArrow
        case .nextPage: .rightArrow
        case .prevChapter: .upArrow
        case .nextChapter: .downArrow
        case .toggleMenu: .space
        case .toggleBookmark: "b"
        case .increaseFont: "="
        case .decreaseFont: "-"
        case .openToc: "t"
        case .openSearch: "f"
        }
    }

    var title: String {
        switch self {
        case .prevPage: "上一页"
        case .nextPage: "下一页"
        case .prevChapter: "上一章"
        case .nextChapter: "下一章"
        case .toggleMenu: "显示/隐藏菜单"
        case .toggleBookmark: "切换书签"
        case .increaseFont: "增大字号"
        case .decreaseFont: "减小字号"
        case .openToc: "打开目录"
        case .openSearch: "书内搜索"
        }
    }

    /// 快捷键说明（供帮助/无障碍文案使用）。
    var keyLabel: String {
        switch self {
        case .prevPage: "←"
        case .nextPage: "→"
        case .prevChapter: "↑"
        case .nextChapter: "↓"
        case .toggleMenu: "空格"
        case .toggleBookmark: "B"
        case .increaseFont: "="
        case .decreaseFont: "-"
        case .openToc: "T"
        case .openSearch: "F"
        }
    }
}

/// 隐藏的快捷键宿主：每个动作一个 `.keyboardShortcut` 按钮（无修饰键），不参与点击命中。
struct ReaderKeyboardShortcuts: View {
    let model: ReaderViewModel

    var body: some View {
        Group {
            ForEach(ReaderShortcut.allCases, id: \.self) { shortcut in
                Button(shortcut.title) {
                    Self.perform(shortcut, on: model)
                }
                .keyboardShortcut(shortcut.key, modifiers: [])
            }
        }
        .frame(width: 1, height: 1)
        .opacity(0.015)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @MainActor
    static func perform(_ shortcut: ReaderShortcut, on model: ReaderViewModel) {
        switch shortcut {
        case .prevPage:
            model.goPrevPage()
        case .nextPage:
            model.goNextPage()
        case .prevChapter:
            model.goPrevChapter()
        case .nextChapter:
            model.goNextChapter()
        case .toggleMenu:
            model.toggleMenu()
        case .toggleBookmark:
            guard model.state == .ready, !model.menuVisible else { return }
            model.toggleBookmark()
        case .increaseFont:
            model.updateConfig { $0.textSize = min(48, $0.textSize + 2) }
        case .decreaseFont:
            model.updateConfig { $0.textSize = max(12, $0.textSize - 2) }
        case .openToc:
            model.openSheet(.toc)
        case .openSearch:
            model.openSheet(.search)
        }
    }
}
