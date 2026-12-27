import SwiftUI
import LegadoCore
import LegadoRuleEngine
import LegadoUI

/// 榜单：平台 × 榜单（起点 / 晋江等公开榜单），无搜索框。
/// 点击书籍直接跳发现页按书名搜书，后续沿用发现页搜书、加入书架与换源逻辑。
struct RankingsView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme
    let onSearch: (String) -> Void

    @State private var model = RankingsModel()
    @State private var scrollPosition = ScrollPosition(edge: .top)

    private var filterScrollToken: String {
        "\(model.selectedPlatformID)|\(model.selectedRankingID)"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        VStack(alignment: .leading, spacing: 14) {
                            if model.platforms.isEmpty {
                                ContentUnavailableView {
                                    Label("暂无可用榜单", systemImage: "chart.bar.xaxis")
                                } description: {
                                    Text("内置榜单配置缺失或已损坏，请更新 App。")
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.horizontal, LegadoLayoutMetrics.contentHorizontalInset)
                                .padding(.top, 36)
                            } else {
                                content
                                    .padding(.horizontal, LegadoLayoutMetrics.contentHorizontalInset)
                            }
                        }
                    } header: {
                        if !model.platforms.isEmpty {
                            PinnedFilterHeader {
                                platformChips
                                rankingChips
                            }
                        }
                    }
                }
                .padding(.bottom, 24)
            }
            .background(theme.background)
            .opaqueTopChrome(theme)
            .scrollToTop(when: filterScrollToken, position: $scrollPosition)
            .navigationTitle("榜单")
            .toolbar { toolbarContent }
            .task { model.loadIfNeeded(using: loader) }
            .refreshable { await model.refresh(using: loader) }
        }
    }

    private var loader: RankingsModel.Loader {
        let webBook = app.webBook
        return { source, url in try await webBook.explore(source: source, url: url, page: 1) }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            if !model.platforms.isEmpty {
                Button {
                    Task { await model.refresh(using: loader) }
                } label: {
                    if model.isRefreshing {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(model.isLoading || model.isRefreshing)
                .accessibilityLabel("刷新榜单")
            }
        }
    }

    private var platformChips: some View {
        ChipRow(
            items: model.platforms,
            title: \.name,
            isSelected: { $0.id == model.selectedPlatformID },
            horizontalContentInset: LegadoLayoutMetrics.contentHorizontalInset,
            onSelect: { model.selectPlatform($0.id, using: loader) }
        )
    }

    private var rankingChips: some View {
        ChipRow(
            items: model.rankings,
            title: \.title,
            isSelected: { $0.id == model.selectedRankingID },
            horizontalContentInset: LegadoLayoutMetrics.contentHorizontalInset,
            onSelect: { model.selectRanking($0.id, using: loader) }
        )
    }

    @ViewBuilder
    private var content: some View {
        if model.isLoading && model.books.isEmpty {
            VStack(spacing: 10) {
                ProgressView().tint(theme.accent)
                Text("正在加载…")
                    .font(.footnote)
                    .foregroundStyle(theme.textSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 48)
        } else if let error = model.errorMessage, model.books.isEmpty {
            LegadoLoadErrorView(message: error) {
                model.retry(using: loader)
            }
            .padding(.top, 36)
        } else if model.books.isEmpty {
            ContentUnavailableView {
                Label("该榜单暂无内容", systemImage: "chart.bar.xaxis")
            } description: {
                Text("可以稍后刷新，或换一个榜单看看。")
            }
            .padding(.top, 36)
        } else {
            if let error = model.errorMessage {
                refreshErrorBanner(error)
            }
            bookList
        }
    }

    private var bookList: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(model.books.enumerated()), id: \.element.id) { index, book in
                Button {
                    onSearch(book.name)
                } label: {
                    RankingBookRow(rank: index + 1, book: book)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("rankings.row.\(book.name)")
                if index < model.books.count - 1 {
                    Rectangle()
                        .fill(theme.separator.opacity(0.6))
                        .frame(height: 0.5)
                }
            }
        }
    }

    private func refreshErrorBanner(_ message: String) -> some View {
        GroupBox {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("刷新失败，当前显示上次结果")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(theme.textPrimary)
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                Button("重试") {
                    Task { await model.refresh(using: loader) }
                }
                .font(.footnote)
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }
}

/// 榜单列表行：名次 + 封面 + 书名/作者 + 分类、字数标签；整行点击进入发现页搜书。
private struct RankingBookRow: View {
    @Environment(\.legadoTheme) private var theme
    let rank: Int
    let book: SearchBook

    private var hasTags: Bool {
        !(book.kind ?? "").isEmpty || !(book.wordCount ?? "").isEmpty
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(rank)")
                .font(.subheadline.weight(rank <= 3 ? .bold : .semibold).monospacedDigit())
                .foregroundStyle(rank <= 3 ? theme.accent : theme.textSecondary)
                .frame(width: 24, alignment: .center)
                .padding(.top, 2)

            BookCoverView(
                urlString: book.coverUrl,
                title: book.name,
                author: book.author,
                width: BookCoverView.listSize.width,
                height: BookCoverView.listSize.height,
                cornerRadius: 6
            )

            VStack(alignment: .leading, spacing: 4) {
                Text(book.name.isEmpty ? "未命名" : book.name)
                    .font(.headline)
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                if !book.author.isEmpty {
                    Text(book.author)
                        .font(.footnote)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                }
                if hasTags {
                    HStack(spacing: 6) {
                        if let kind = book.kind, !kind.isEmpty {
                            LegadoTag(kind)
                        }
                        if let words = book.wordCount, !words.isEmpty {
                            LegadoTag(words, systemImage: "textformat.size")
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .accessibilityHint("在发现页搜索这本书")
    }
}
