import SwiftUI
import LegadoCore
import LegadoReader
import LegadoUI
import LegadoPlayback

// MARK: - 目录

/// 目录面板：当前章高亮并自动定位；本地书支持多级目录（卷/章缩进、分组折叠），其余为扁平章节；支持搜索章节。
struct ReaderTocSheet: View {
    let model: ReaderViewModel
    @Environment(\.legadoTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var filter = ""

    /// 与目录弹窗搜索框/顶部玻璃按钮一致的外边距（20pt）。
    private var rowInset: CGFloat { LegadoLayoutMetrics.contentHorizontalInset }

    private var keyword: String { filter.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// 无搜索词：目录树（含折叠状态与升降序）；搜索时：按标题过滤章节并按当前升降序扁平展示。
    private var rows: [ReaderTOCRow] {
        guard !keyword.isEmpty else { return model.tocRows }
        let matched = model.chapters.enumerated()
            .filter { $0.element.title.localizedCaseInsensitiveContains(keyword) }
            .map { index, chapter in
                ReaderTOCRow(
                    id: "ch-\(chapter.index)",
                    title: chapter.title.isEmpty ? "第 \(chapter.index + 1) 章" : chapter.title,
                    depth: 0, chapterIndex: index, hasChildren: false
                )
            }
        return model.isTOCReversed ? Array(matched.reversed()) : matched
    }

    /// 当前章节所在目录行的滚动锚点。
    private var currentRowID: String? {
        rows.first(where: { $0.chapterIndex == model.chapterIndex })?.id ?? rows.first?.id
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { row in
                            Button {
                                if let index = row.chapterIndex {
                                    model.jumpToChapter(index)
                                    dismiss()
                                } else {
                                    withAnimation(.snappy(duration: 0.18)) {
                                        model.toggleTOCRow(row.id)
                                    }
                                }
                            } label: {
                                rowView(row)
                            }
                            .buttonStyle(.plain)
                            .id(row.id)
                            .accessibilityIdentifier(row.chapterIndex.map { "toc.chapter.\($0)" } ?? "toc.group.\(row.id)")
                            Divider()
                                .overlay(theme.separator.opacity(0.35))
                                .padding(.leading, rowInset + 36 + CGFloat(row.depth) * 16)
                                .padding(.trailing, rowInset)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .scrollDismissesKeyboard(.interactively)
                .onAppear {
                    DispatchQueue.main.async {
                        scrollToCurrentRow(using: proxy)
                    }
                }
                .onChange(of: model.isTOCReversed) { _, _ in
                    // LazyVStack 重排后下一轮再显式校正到当前章的安全锚点，避免沿用反转前的越界偏移产生顶部空白
                    DispatchQueue.main.async {
                        withAnimation(.easeOut(duration: 0.2)) {
                            scrollToCurrentRow(using: proxy)
                        }
                    }
                }
                .overlay {
                    if rows.isEmpty {
                        ContentUnavailableView {
                            Label("没有匹配的章节", systemImage: "magnifyingglass")
                        } description: {
                            Text("换个关键词试试")
                        }
                    }
                }
                .toolbar {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        Button {
                            withAnimation(.easeOut(duration: 0.2)) {
                                scrollToCurrentRow(using: proxy)
                            }
                        } label: {
                            Image(systemName: "location")
                        }
                        .accessibilityLabel("当前")
                        .accessibilityHint("定位到当前章节")
                        .accessibilityIdentifier("toc.locate")
                        Button {
                            Task { await model.toggleReverseToc() }
                        } label: {
                            Image(systemName: "arrow.up.and.down")
                        }
                        .accessibilityLabel("反转目录")
                        .accessibilityValue(model.isTOCReversed ? "倒序" : "正序")
                        .accessibilityHint("切换目录升降序排列")
                        .accessibilityIdentifier("toc.reverse")
                    }
                }
            }
            .background(theme.background.ignoresSafeArea())
            .navigationTitle("目录 · 共 \(model.chapters.count) 章")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $filter, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索章节")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .accessibilityLabel("完成")
                    .accessibilityIdentifier("toc.done")
                }
            }
        }
        .tint(theme.accent)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    /// 安全滚动锚点：首行贴顶、末行贴底、中间行居中，避免对首/末行强行 `.center` 产生越界负偏移。
    private func scrollAnchor(for rowID: String) -> UnitPoint {
        guard let index = rows.firstIndex(where: { $0.id == rowID }) else { return .top }
        if index == 0 { return .top }
        if index == rows.count - 1 { return .bottom }
        return .center
    }

    private func scrollToCurrentRow(using proxy: ScrollViewProxy) {
        guard let id = currentRowID else { return }
        proxy.scrollTo(id, anchor: scrollAnchor(for: id))
    }

    @ViewBuilder
    private func rowView(_ row: ReaderTOCRow) -> some View {
        let isCurrent = row.chapterIndex == model.chapterIndex
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if row.hasChildren {
                Image(systemName: model.isTOCRowCollapsed(row.id) ? "chevron.right" : "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isCurrent ? theme.accent : theme.textSecondary)
                    .frame(width: 14)
            } else if row.chapterIndex != nil {
                Text("\((row.chapterIndex ?? 0) + 1)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(isCurrent ? theme.accent : theme.textSecondary)
                    .frame(width: 28, alignment: .leading)
            } else {
                Image(systemName: "folder")
                    .font(.caption)
                    .foregroundStyle(theme.textSecondary)
                    .frame(width: 14)
            }
            if row.hasChildren {
                Image(systemName: "folder")
                    .font(.caption2)
                    .foregroundStyle(theme.textSecondary)
            }
            Text(row.title.isEmpty ? "未命名章节" : row.title)
                .font(.subheadline.weight(isCurrent || row.hasChildren ? .semibold : .regular))
                .foregroundStyle(isCurrent ? theme.accent : theme.textPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 4)
            if isCurrent {
                Image(systemName: "bookmark.fill")
                    .font(.caption)
                    .foregroundStyle(theme.accent)
            }
        }
        .padding(.leading, rowInset + CGFloat(row.depth) * 16)
        .padding(.trailing, rowInset)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }
}

// MARK: - 书签

/// 书签列表：展示书签片段/章节/时间，点击跳转，左滑删除。
struct ReaderBookmarksSheet: View {
    let model: ReaderViewModel
    @Environment(\.legadoTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 10) {
                    if model.bookmarks.isEmpty {
                        ContentUnavailableView {
                            Label("还没有书签", systemImage: "bookmark")
                        } description: {
                            Text("在阅读页下拉，或点击菜单右上角的书签按钮添加当前位置。")
                        }
                        .padding(.top, 48)
                    } else {
                        ForEach(model.bookmarks) { bookmark in
                            bookmarkCard(bookmark)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .background(theme.background.ignoresSafeArea())
            .navigationTitle("书签 · \(model.bookmarks.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .accessibilityLabel("完成")
                    .accessibilityIdentifier("bookmarks.done")
                }
            }
        }
        .tint(theme.accent)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func bookmarkCard(_ bookmark: Bookmark) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                model.jumpToBookmark(bookmark)
                dismiss()
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(bookmark.content.isEmpty ? "（无片段）" : bookmark.content)
                        .font(.subheadline)
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                    HStack(spacing: 6) {
                        Image(systemName: "bookmark.fill").font(.caption2)
                        Text("第 \(bookmark.chapterIndex + 1) 章")
                        Text("·")
                        Text(Self.dateText(bookmark.time))
                    }
                    .font(.caption)
                    .foregroundStyle(theme.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(role: .destructive) {
                model.deleteBookmark(bookmark)
            } label: {
                Image(systemName: "trash")
                    .font(.footnote)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .legadoInlineDestructiveAction()
            .accessibilityLabel("删除书签")
        }
        .padding(12)
        .background(theme.textPrimary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(theme.separator.opacity(0.5), lineWidth: 0.5)
        )
    }

    private static func dateText(_ millis: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(millis) / 1000)
        return dateFormatter.string(from: date)
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()
}

// MARK: - 进度

/// 进度面板：本章按页跳转、全书按章跳转、上/下一章快捷入口。
struct ReaderProgressSheet: View {
    let model: ReaderViewModel
    @Environment(\.legadoTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var chapterSlider: Double = 0

    private var pageCount: Int { max(1, model.pages.count) }
    private var chapterCount: Int { max(1, model.chapters.count) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    summaryCard
                    chapterCard
                    bookCard
                    quickButtons
                }
                .padding(16)
            }
            .background(theme.background.ignoresSafeArea())
            .navigationTitle("阅读进度")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .accessibilityLabel("完成")
                    .accessibilityIdentifier("progress.done")
                }
            }
            .onAppear { chapterSlider = Double(model.chapterIndex) }
        }
        .tint(theme.accent)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.book.name.isEmpty ? "未命名书籍" : model.book.name)
                .font(.headline)
                .foregroundStyle(theme.textPrimary)
                .lineLimit(1)
            Text(model.chapterTitle.isEmpty ? "第 \(model.chapterIndex + 1) 章" : model.chapterTitle)
                .font(.subheadline)
                .foregroundStyle(theme.textSecondary)
                .lineLimit(2)
            HStack(spacing: 16) {
                metric("本章", String(format: "%.0f%%", model.chapterProgress * 100))
                metric("全书", String(format: "%.1f%%", model.overallProgress * 100))
                metric("章节", "\(model.chapterIndex + 1)/\(chapterCount)")
            }
            .padding(.top, 4)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.textPrimary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
                .foregroundStyle(theme.textPrimary)
            Text(title)
                .font(.caption)
                .foregroundStyle(theme.textSecondary)
        }
    }

    private var chapterCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("本章进度")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                Text("第 \(min(model.pageIndex, pageCount - 1) + 1)/\(pageCount) 页")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(theme.textSecondary)
            }
            Slider(
                value: Binding(
                    get: { Double(min(model.pageIndex, pageCount - 1)) },
                    set: { newValue in model.jumpToPage(Int(newValue.rounded())) }
                ),
                in: 0...Double(max(1, pageCount - 1)),
                step: 1
            )
            .tint(theme.accent)
            .disabled(model.pages.count <= 1)
            .accessibilityIdentifier("progress.page.slider")
        }
        .padding(14)
        .background(theme.textPrimary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var bookCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("全书进度")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                Text("第 \(min(Int(chapterSlider.rounded()), chapterCount - 1) + 1)/\(chapterCount) 章")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(theme.textSecondary)
            }
            Slider(value: $chapterSlider, in: 0...Double(max(1, chapterCount - 1)), step: 1) { editing in
                if !editing {
                    model.jumpToChapter(Int(chapterSlider.rounded()))
                }
            }
            .tint(theme.accent)
            .disabled(chapterCount <= 1)
            .accessibilityIdentifier("progress.chapter.slider")
            if model.chapters.indices.contains(min(Int(chapterSlider.rounded()), chapterCount - 1)) {
                Text(model.chapters[min(Int(chapterSlider.rounded()), chapterCount - 1)].title)
                    .font(.caption)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
            }
        }
        .padding(14)
        .background(theme.textPrimary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var quickButtons: some View {
        HStack(spacing: 12) {
            Button {
                model.goPrevChapter()
            } label: {
                Label("上一章", systemImage: "backward.end")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("progress.prevChapter")

            Button {
                model.goNextChapter()
            } label: {
                Label("下一章", systemImage: "forward.end")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("progress.nextChapter")
        }
        .tint(theme.accent)
    }
}

// MARK: - 排版设置

/// 排版设置：主题、字号、行距、段距、缩进、标题样式、对齐/下划线、边距与页眉页脚。
struct ReaderSettingsSheet: View {
    let model: ReaderViewModel
    @Environment(\.legadoTheme) private var theme
    let scheme: ReaderColorScheme
    @Environment(\.dismiss) private var dismiss

    private var config: ReadConfig { model.config }

    var body: some View {
        NavigationStack {
            Form {
                fontSection
                appearanceSection
                bookConfigSection
                textSection
                layoutSection
                paginationSection
                typographySection
                decorationSection
                interactionSection
                marginSection
            }
            .scrollContentBackground(.hidden)
            .listRowBackground(theme.surface)
            .background(theme.background.ignoresSafeArea())
            .navigationTitle("排版设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .accessibilityLabel("完成")
                    .accessibilityIdentifier("settings.done")
                }
            }
            .tint(theme.accent)
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    // MARK: Sections

    /// 字体：苹方（系统内置）/ 宋体 / 楷体 / 圆体（苹果按需下载字体，首次使用需联网）。
    private var fontSection: some View {
        Section {
            HStack(spacing: 8) {
                ForEach(ReaderFontCatalog.choices) { choice in
                    fontChip(choice)
                }
            }
            .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
            if let download = model.fontDownload {
                HStack(spacing: 8) {
                    ProgressView(value: download.progress).controlSize(.small)
                    Text("正在下载\(download.title)字体 \(Int((download.progress * 100).rounded()))%")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(theme.textSecondary)
                }
                .accessibilityIdentifier("settings.font.downloading")
            }
            if let error = model.fontErrorMessage {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("settings.font.error")
            }
        } header: {
            Text("字体")
        } footer: {
            Text("苹方为系统内置；宋体、楷体、圆体为苹果系统字体，首次使用需联网下载（与「图书」App 相同），不增加 App 体积。")
        }
    }

    private func fontChip(_ choice: ReaderFontChoice) -> some View {
        let selected = config.textFont == choice.postScriptName
        let downloading = model.fontDownload?.postScriptName == choice.postScriptName
        return Button {
            model.selectFont(choice)
        } label: {
            HStack(spacing: 4) {
                if downloading {
                    ProgressView().controlSize(.mini)
                }
                Text(choice.displayName)
                    .font(.subheadline.weight(selected ? .semibold : .regular))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .foregroundStyle(selected ? theme.accent : theme.textPrimary)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? theme.accent.opacity(0.16) : theme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? theme.accent : theme.separator, lineWidth: selected ? 1.5 : 0.5)
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.font.\(choice.key)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var appearanceSection: some View {
        Section {
            Picker("模式", selection: Binding(
                get: { model.appearanceMode },
                set: { mode in model.setAppearanceMode(mode) }
            )) {
                ForEach(AppearanceMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("settings.appearance")

            HStack(spacing: 8) {
                ForEach(ReaderThemePreset.allCases) { preset in
                    themePresetChip(preset)
                }
            }
            .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
        } header: {
            Text("外观")
        } footer: {
            Text("预设主题会同时调整背景、正文、页眉页脚与强调色，并切换到对应的白天或夜间模式。")
        }
    }

    private func themePresetChip(_ preset: ReaderThemePreset) -> some View {
        let selected = ReaderThemePreset.matching(config: config, scheme: scheme) == preset
        return Button {
            model.applyThemePreset(preset, currentScheme: scheme)
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(legadoHex: preset.background))
                    Text("文")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color(legadoHex: preset.text))
                }
                .frame(height: 32)
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(theme.separator.opacity(0.8), lineWidth: 0.5)
                )
                Text(preset.name)
                    .font(.caption.weight(selected ? .semibold : .regular))
                    .lineLimit(1)
            }
            .padding(6)
            .frame(maxWidth: .infinity)
            .foregroundStyle(selected ? theme.accent : theme.textPrimary)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? theme.accent.opacity(0.16) : theme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? theme.accent : theme.separator, lineWidth: selected ? 1.5 : 0.5)
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.themePreset.\(preset.id)")
        .accessibilityLabel(preset.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var textSection: some View {
        Section("字号与间距") {
            HStack(spacing: 12) {
                Button {
                    adjustTextSize(by: -1)
                } label: {
                    Image(systemName: "minus.circle")
                        .font(.title3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("减小字号")
                .accessibilityIdentifier("settings.textSize.minus")

                Slider(value: Binding(
                    get: { Double(config.textSize) },
                    set: { value in setTextSize(Int(value.rounded())) }
                ), in: 12...36, step: 1)
                .accessibilityIdentifier("settings.textSize")

                Button {
                    adjustTextSize(by: 1)
                } label: {
                    Image(systemName: "plus.circle")
                        .font(.title3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("增大字号")
                .accessibilityIdentifier("settings.textSize.plus")

                Text("\(config.textSize)")
                    .font(.footnote.monospacedDigit())
                    .frame(width: 26, alignment: .trailing)
            }
            sliderRow("标题字号（追加）", value: Double(config.titleSize), range: 0...16, id: "settings.titleSize") { value in
                model.updateConfig { $0.titleSize = Int(value.rounded()) }
            }
            sliderRow("行距", value: Double(config.lineSpacingExtra), range: 8...32, id: "settings.lineSpacing") { value in
                model.updateConfig { $0.lineSpacingExtra = Int(value.rounded()) }
            }
            sliderRow("段距", value: Double(config.paragraphSpacing), range: 0...20, id: "settings.paragraphSpacing") { value in
                model.updateConfig { $0.paragraphSpacing = Int(value.rounded()) }
            }
            sliderRow("字距", value: Double(config.letterSpacing), range: 0...0.3, step: 0.02, id: "settings.letterSpacing", display: { String(format: "%.2f", $0) }) { value in
                model.updateConfig { $0.letterSpacing = Float(value) }
            }
            Picker("首行缩进", selection: Binding(
                get: { Self.indentOption(config.paragraphIndent) },
                set: { option in model.updateConfig { $0.paragraphIndent = Self.indentString(option) } }
            )) {
                Text("无").tag(0)
                Text("1 字").tag(1)
                Text("2 字").tag(2)
                Text("4 字").tag(4)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("settings.indent")
        }
    }

    private var layoutSection: some View {
        Section("标题与对齐") {
            Picker("标题样式", selection: Binding(
                get: { min(max(0, config.titleMode), 3) },
                set: { value in model.updateConfig { $0.titleMode = value } }
            )) {
                Text("居左").tag(0)
                Text("居中").tag(1)
                Text("隐藏").tag(2)
                Text("居右").tag(3)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("settings.titleMode")

            Toggle("章节号独立样式", isOn: Binding(
                get: { config.splitChapterTitle },
                set: { value in model.updateConfig { $0.splitChapterTitle = value } }
            ))
            .accessibilityIdentifier("settings.splitTitle")
        }
    }

    private var paginationSection: some View {
        Section {
            Toggle("横屏打开双页模式", isOn: Binding(
                get: { config.landscapeDoublePage },
                set: { value in model.updateConfig { $0.landscapeDoublePage = value } }
            ))
            .accessibilityIdentifier("settings.landscapeDoublePage")
        } header: {
            Text("分页")
        } footer: {
            Text("开启后，横屏时左右双页排版；关闭后横屏仍为单页。竖屏始终单页。")
        }
    }

    private var decorationSection: some View {
        Section("段落与装饰") {
            Toggle("两端对齐", isOn: Binding(
                get: { config.textFullJustify },
                set: { value in model.updateConfig { $0.textFullJustify = value } }
            ))
            .accessibilityIdentifier("settings.fullJustify")
            Toggle("底部对齐", isOn: Binding(
                get: { config.textBottomJustify },
                set: { value in model.updateConfig { $0.textBottomJustify = value } }
            ))
            .accessibilityIdentifier("settings.bottomJustify")
            Toggle("正文下划线", isOn: Binding(
                get: { config.underlineMode != 0 },
                set: { value in model.updateConfig { $0.underlineMode = value ? 1 : 0 } }
            ))
            .accessibilityIdentifier("settings.underline")
        }
    }

    private var bookConfigSection: some View {
        Section {
            Toggle("本书独立排版", isOn: Binding(
                get: { model.usesIndependentConfig },
                set: { value in
                    Task { await model.setUsesIndependentConfig(value) }
                }
            ))
            .accessibilityIdentifier("settings.bookIndependent")
        } header: {
            Text("本书配置")
        } footer: {
            Text(model.usesIndependentConfig
                ? "本书使用独立排版配置：字号/行距/边距/页眉页脚等修改仅影响本书，不改变全局默认。"
                : "当前使用全局排版配置；开启后本书单独保存一份配置（以当前全局配置为初始快照）。")
        }
    }

    private var typographySection: some View {
        Section {
            Picker("标点挤压", selection: Binding(
                get: { PunctuationCompressMode(key: config.punctuationCompress) },
                set: { value in model.updateConfig { $0.punctuationCompress = value.rawValue } }
            )) {
                ForEach(PunctuationCompressMode.allCases, id: \.rawValue) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .accessibilityIdentifier("settings.punctuationCompress")
            Toggle("段首标点悬挂", isOn: Binding(
                get: { config.hangingPunctuation },
                set: { value in model.updateConfig { $0.hangingPunctuation = value } }
            ))
            .accessibilityIdentifier("settings.hangingPunctuation")
        } header: {
            Text("中文排版")
        } footer: {
            Text("标点挤压裁掉全角标点字框内的多余空白（相邻/行尾/全部）；段首标点悬挂让开引号挂进缩进区，首行正文与其他段落对齐。")
        }
    }

    private var interactionSection: some View {
        Section {
            Picker("自动翻页间隔", selection: Binding(
                get: { Self.nearestAutoPageInterval(config.autoPageInterval) },
                set: { value in model.updateConfig { $0.autoPageInterval = value } }
            )) {
                ForEach([3, 5, 10, 15, 30], id: \.self) { seconds in
                    Text("\(seconds) 秒").tag(seconds)
                }
            }
            .accessibilityIdentifier("settings.autoPageInterval")
            Toggle("音量键翻页", isOn: Binding(
                get: { config.volumeKeyPage },
                set: { value in model.updateConfig { $0.volumeKeyPage = value } }
            ))
            .accessibilityIdentifier("settings.volumeKeyPage")
            Toggle("禁用点击翻页", isOn: Binding(
                get: { config.disableTapTurn },
                set: { value in model.updateConfig { $0.disableTapTurn = value } }
            ))
            .accessibilityIdentifier("settings.disableTapTurn")
        } header: {
            Text("翻页与交互")
        } footer: {
            Text("自动翻页在阅读菜单「更多」中开启/停止；音量上=上一页、音量下=下一页；禁用点击翻页后左右点击不翻页，仅中间区域打开菜单。")
        }
    }

    private static func nearestAutoPageInterval(_ value: Int) -> Int {
        [3, 5, 10, 15, 30].min(by: { abs($0 - value) < abs($1 - value) }) ?? 15
    }

    private var marginSection: some View {
        Section("边距与页眉页脚") {
            sliderRow("左右边距", value: Double(config.paddingLeft), range: 8...36, id: "settings.paddingLR") { value in
                let pixels = Int(value.rounded())
                model.updateConfig { $0.paddingLeft = pixels; $0.paddingRight = pixels }
            }
            Toggle("上下边距联动", isOn: Binding(
                get: { config.paddingTopBottomLinked },
                set: { value in model.updateConfig { $0.paddingTopBottomLinked = value } }
            ))
            .accessibilityIdentifier("settings.paddingLinked")
            if config.paddingTopBottomLinked {
                sliderRow("上下边距", value: Double(config.paddingTop), range: 0...24, id: "settings.paddingTB") { value in
                    let pixels = Int(value.rounded())
                    model.updateConfig { $0.paddingTop = pixels; $0.paddingBottom = pixels }
                }
            } else {
                sliderRow("上边距", value: Double(config.paddingTop), range: 0...24, id: "settings.paddingTop") { value in
                    model.updateConfig { $0.paddingTop = Int(value.rounded()) }
                }
                sliderRow("下边距", value: Double(config.paddingBottom), range: 0...24, id: "settings.paddingBottom") { value in
                    model.updateConfig { $0.paddingBottom = Int(value.rounded()) }
                }
            }
            NavigationLink {
                ReaderTipSettingsView(model: model)
            } label: {
                HStack(spacing: 8) {
                    Label("页眉页脚与模板", systemImage: "textformat.top")
                    Spacer(minLength: 6)
                    Text("\(config.headerMode == 2 ? "页眉关" : "页眉开") · \(config.footerMode == 0 ? "页脚开" : "页脚关")")
                        .font(.caption)
                        .foregroundStyle(theme.textSecondary)
                }
            }
            .accessibilityIdentifier("settings.tipsLink")
        }
    }

    // MARK: Helpers

    private func sliderRow(
        _ title: String,
        value: Double,
        range: ClosedRange<Double>,
        step: Double = 1,
        id: String,
        display: @escaping (Double) -> String = { String(Int($0.rounded())) },
        onChange: @escaping (Double) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(display(value))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(theme.textSecondary)
            }
            Slider(value: Binding(get: { value }, set: { onChange($0) }), in: range, step: step)
                .accessibilityIdentifier(id)
        }
    }

    private func adjustTextSize(by delta: Int) {
        let next = min(36, max(12, config.textSize + delta))
        setTextSize(next)
    }

    private func setTextSize(_ size: Int) {
        let clamped = min(36, max(12, size))
        guard clamped != config.textSize else { return }
        model.updateConfig { $0.textSize = clamped }
    }

    private static func indentOption(_ text: String) -> Int {
        switch text.count {
        case 0: 0
        case 1: 1
        case 2: 2
        default: 4
        }
    }

    private static func indentString(_ option: Int) -> String {
        switch option {
        case 1: "　"
        case 2: "　　"
        case 4: "　　　　"
        default: ""
        }
    }
}

// MARK: - 替换净化预览

/// 替换净化面板：本书开关、仅本次预览临时跳过的规则、原文/净化后对比、本书手动替换规则增删。
struct ReaderReplaceSheet: View {
    let model: ReaderViewModel
    /// 从选字「替换净化」进入时预填到手动规则「查找内容」。
    let initialManualPattern: String
    @Environment(\.legadoTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var preview: ReplacePreviewResult?
    @State private var excludedRuleIDs: Set<Int64> = []
    @State private var showOriginal = false
    @State private var isLoading = false
    @State private var reloadToken = 0
    @State private var manualPattern: String
    @State private var manualReplacement = ""
    @State private var manualRegex = false
    @State private var manualScopeTitle = true
    @State private var manualScopeContent = true
    @State private var manualError: String?
    @State private var addingManual = false
    @State private var didApplyInitialPattern = false
    @FocusState private var focusedManualField: ManualField?

    init(model: ReaderViewModel, initialManualPattern: String = "") {
        self.model = model
        self.initialManualPattern = initialManualPattern
        _manualPattern = State(initialValue: initialManualPattern)
    }

    private enum ManualField: Hashable {
        case pattern, replacement
    }

    private var taskKey: String {
        let excluded = excludedRuleIDs.sorted().map(String.init).joined(separator: ",")
        return "\(reloadToken)|\(excluded)|\(model.useReplaceRuleEnabled)|\(model.replaceHitRuleCount)|\(model.replaceMatchCount)"
    }

    private var manualRules: [ReplaceRule] {
        let ids = Set(model.book.readConfig?.manualReplaceRuleIds ?? [])
        guard !ids.isEmpty else { return [] }
        return ReplaceRuleEngine.ordered(model.app.replaceRules(for: model.book).filter { ids.contains($0.id) })
    }

    private var applicableRules: [ReplaceRule] { preview?.rules ?? [] }

    /// 对比区最多展示的字符数：整章正文可达数万字，全部塞进单个 Text 会让弹窗首帧过重。
    static let comparisonPreviewCharacterLimit = 2000

    /// 截取对比区展示文本；超长时返回前缀并标记截断。
    static func comparisonSnippet(_ text: String) -> (text: String, truncated: Bool) {
        guard let end = text.index(text.startIndex, offsetBy: comparisonPreviewCharacterLimit, limitedBy: text.endIndex),
              end < text.endIndex else {
            return (text, false)
        }
        return (String(text[..<end]), true)
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        enableCard
                        summaryCard
                        rulesCard
                        comparisonCard
                        manualSection.id("replace.manual.section")
                    }
                    .padding(16)
                }
                .onAppear {
                    guard !didApplyInitialPattern, !initialManualPattern.isEmpty else { return }
                    didApplyInitialPattern = true
                    // 不在弹窗转场期间做动画滚动或抢键盘焦点：转场、键盘避让与滚动动画叠加曾导致整页无响应。
                    // 下一轮 runloop 仅静态定位到手动规则区，输入由用户点击触发。
                    DispatchQueue.main.async {
                        proxy.scrollTo("replace.manual.section", anchor: .top)
                    }
                }
            }
            .background(theme.background.ignoresSafeArea())
            .scrollDismissesKeyboard(.immediately)
            .navigationTitle("替换净化 · 本章预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .accessibilityLabel("完成")
                    .accessibilityIdentifier("replace.done")
                }
            }
            .task(id: taskKey) { await reloadPreview() }
        }
        .tint(theme.accent)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private var enableCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("本书启用替换净化", isOn: Binding(
                get: { model.useReplaceRuleEnabled },
                set: { value in
                    Task {
                        await model.setUseReplaceRule(value)
                        reloadToken += 1
                    }
                }
            ))
            .tint(theme.accent)
            .accessibilityIdentifier("replace.useRule")
            Text("关闭后本书不再执行任何替换净化规则（全局与手动规则均跳过）。标题与正文分别应用适用规则。")
                .font(.caption)
                .foregroundStyle(theme.textSecondary)
        }
        .padding(14)
        .background(theme.textPrimary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !model.useReplaceRuleEnabled {
                Text("本书已关闭替换净化，以下为未净化原文。")
                    .font(.footnote)
                    .foregroundStyle(theme.textSecondary)
                    .accessibilityIdentifier("replace.preview.summary")
            } else if let preview {
                let hitCount = preview.appliedRuleIDs.count
                let matchCount = preview.matches.values.reduce(0, +)
                Text("命中 \(hitCount) 条规则 · 替换 \(matchCount) 处 · 适用规则 \(preview.rules.count) 条")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(hitCount > 0 ? theme.accent : theme.textSecondary)
                    .accessibilityIdentifier("replace.preview.summary")
            } else {
                Text(isLoading ? "正在计算预览…" : "暂无预览")
                    .font(.footnote)
                    .foregroundStyle(theme.textSecondary)
                    .accessibilityIdentifier("replace.preview.summary")
            }
            if let preview, !preview.timedOutRuleIDs.isEmpty {
                Text("部分规则执行超时，已自动禁用并保存。")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("replace.preview.timeout")
            }
        }
    }

    private var rulesCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("适用规则")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                if !excludedRuleIDs.isEmpty {
                    Button("恢复全部") { excludedRuleIDs.removeAll() }
                        .font(.caption)
                        .accessibilityIdentifier("replace.preview.restoreAll")
                }
            }
            if applicableRules.isEmpty {
                Text(model.useReplaceRuleEnabled ? "没有适用于本书的已启用规则。可在「我的 → 替换净化」新增全局规则，或在下方添加手动替换。" : "本书未启用替换净化。")
                    .font(.footnote)
                    .foregroundStyle(theme.textSecondary)
                    .accessibilityIdentifier("replace.preview.empty")
            } else {
                ForEach(applicableRules) { rule in
                    ruleRow(rule)
                }
                Text("关闭规则开关仅本次预览临时跳过，不会修改规则本身；点「完成」后不保存。")
                    .font(.caption)
                    .foregroundStyle(theme.textSecondary)
            }
        }
        .padding(14)
        .background(theme.textPrimary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func ruleRow(_ rule: ReplaceRule) -> some View {
        let isExcluded = excludedRuleIDs.contains(rule.id)
        let hits = preview?.matches[rule.id] ?? 0
        let applied = preview?.appliedRuleIDs.contains(rule.id) ?? false
        let timedOut = preview?.timedOutRuleIDs.contains(rule.id) ?? false
        let isManual = preview?.manualRuleIDs.contains(rule.id) ?? false
        let statusText: String
        if isExcluded {
            statusText = "本次预览已跳过"
        } else if timedOut {
            statusText = "本次执行超时"
        } else if applied {
            statusText = "命中 \(hits) 次"
        } else {
            statusText = "未命中"
        }
        return HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(rule.name.isEmpty ? "未命名规则" : rule.name)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.textPrimary)
                    if isManual {
                        Text("手动")
                            .font(.caption2)
                            .foregroundStyle(theme.accent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(theme.accent.opacity(0.14), in: Capsule())
                    }
                    if timedOut {
                        Text("超时")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
                Text("\(rule.isRegex ? "正则" : "字面量") · \(rule.pattern) → \(rule.replacement)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(2)
                Text(statusText)
                    .font(.caption2)
                    .foregroundStyle(hits > 0 && !isExcluded ? theme.accent : theme.textSecondary)
                    .accessibilityIdentifier("replace.preview.ruleStatus.\(rule.id)")
            }
            Spacer(minLength: 4)
            Toggle("", isOn: Binding(
                get: { !excludedRuleIDs.contains(rule.id) },
                set: { value in
                    if value { excludedRuleIDs.remove(rule.id) } else { excludedRuleIDs.insert(rule.id) }
                }
            ))
            .labelsHidden()
            .tint(theme.accent)
            .disabled(!model.useReplaceRuleEnabled)
            .accessibilityLabel("应用规则 \(rule.name.isEmpty ? "未命名规则" : rule.name)")
            .accessibilityIdentifier("replace.preview.rule.\(rule.id)")
        }
        .opacity(isExcluded ? 0.55 : 1)
    }

    private var comparisonCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("原文 / 净化后对比")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                Picker("对比", selection: $showOriginal) {
                    Text("净化后").tag(false)
                    Text("原文").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(width: 150)
                .accessibilityIdentifier("replace.preview.mode")
            }
            if let preview {
                let title = showOriginal ? preview.originalTitle : preview.title
                let snippet = Self.comparisonSnippet(showOriginal ? preview.originalText : preview.replacedText)
                if preview.originalTitle != preview.title {
                    Text("标题：\(preview.originalTitle) → \(preview.title)")
                        .font(.caption)
                        .foregroundStyle(theme.textSecondary)
                        .accessibilityIdentifier("replace.preview.titleDiff")
                }
                Text(title.isEmpty ? "（无标题）" : title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                    .accessibilityIdentifier("replace.preview.title")
                ScrollView {
                    Text(snippet.text.isEmpty ? "（本章暂无正文）" : snippet.text)
                        .font(.footnote)
                        .foregroundStyle(theme.textPrimary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("replace.preview.text")
                }
                .frame(maxHeight: 220)
                if snippet.truncated {
                    Text("仅展示前 \(Self.comparisonPreviewCharacterLimit) 字，完整净化结果以阅读页为准。")
                        .font(.caption2)
                        .foregroundStyle(theme.textSecondary)
                        .accessibilityIdentifier("replace.preview.truncated")
                }
            } else {
                Text(isLoading ? "正在计算预览…" : "无法读取本章内容")
                    .font(.footnote)
                    .foregroundStyle(theme.textSecondary)
            }
        }
        .padding(14)
        .background(theme.textPrimary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var manualSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("本书手动替换规则")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.textPrimary)
            Text("手动规则仅对本书生效，排在全局规则之后执行；添加后立即重新净化当前章节并持久化。")
                .font(.caption)
                .foregroundStyle(theme.textSecondary)
            TextField("查找内容（字面量或正则）", text: $manualPattern, axis: .vertical)
                .font(.footnote.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(10)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .focused($focusedManualField, equals: .pattern)
                .accessibilityIdentifier("replace.manual.pattern")
            TextField("替换为（留空表示删除）", text: $manualReplacement)
                .font(.footnote.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(10)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .focused($focusedManualField, equals: .replacement)
                .accessibilityIdentifier("replace.manual.replacement")
            Toggle("使用正则表达式", isOn: $manualRegex)
                .font(.footnote)
                .tint(theme.accent)
                .accessibilityIdentifier("replace.manual.regex")
            HStack(spacing: 16) {
                Toggle("标题", isOn: $manualScopeTitle)
                    .accessibilityIdentifier("replace.manual.scopeTitle")
                Toggle("正文", isOn: $manualScopeContent)
                    .accessibilityIdentifier("replace.manual.scopeContent")
            }
            .font(.footnote)
            .tint(theme.accent)
            if let manualError {
                Text(manualError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("replace.manual.error")
            }
            Button {
                addManualRule()
            } label: {
                HStack(spacing: 6) {
                    if addingManual { ProgressView().controlSize(.mini) }
                    Text("添加手动替换")
                        .font(.footnote.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
            .tint(theme.accent)
            .disabled(addingManual)
            .accessibilityIdentifier("replace.manual.add")

            if !manualRules.isEmpty {
                Divider().overlay(theme.separator.opacity(0.4))
                ForEach(manualRules) { rule in
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(rule.pattern) → \(rule.replacement)")
                                .font(.caption.monospaced())
                                .foregroundStyle(theme.textPrimary)
                                .lineLimit(2)
                            Text("排序 \(rule.order) · \(rule.isRegex ? "正则" : "字面量") · 超时 \(rule.timeoutMillisecond)ms\(rule.isEnabled ? "" : " · 已停用")")
                                .font(.caption2)
                                .foregroundStyle(theme.textSecondary)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("replace.manual.row.\(rule.id)")
                        Spacer(minLength: 4)
                        Button(role: .destructive) {
                            deleteManualRule(rule)
                        } label: {
                            Image(systemName: "trash")
                                .font(.footnote)
                                .frame(width: 32, height: 30)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .legadoInlineDestructiveAction()
                        .accessibilityLabel("删除手动规则")
                        .accessibilityIdentifier("replace.manual.delete.\(rule.id)")
                    }
                }
            }
        }
        .padding(14)
        .background(theme.textPrimary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func reloadPreview() async {
        isLoading = true
        let result = await model.previewReplace(excluding: excludedRuleIDs)
        if Task.isCancelled { return }
        preview = result
        isLoading = false
    }

    private func addManualRule() {
        manualError = nil
        addingManual = true
        Task {
            let error = await model.addManualReplaceRule(
                pattern: manualPattern,
                replacement: manualReplacement,
                isRegex: manualRegex,
                scopeTitle: manualScopeTitle,
                scopeContent: manualScopeContent
            )
            addingManual = false
            if let error {
                manualError = error
            } else {
                manualPattern = ""
                manualReplacement = ""
                manualRegex = false
                manualScopeTitle = true
                manualScopeContent = true
                focusedManualField = nil
                reloadToken += 1
                model.showToast("已添加手动替换规则")
            }
        }
    }

    private func deleteManualRule(_ rule: ReplaceRule) {
        Task {
            await model.deleteManualReplaceRule(id: rule.id)
            reloadToken += 1
        }
    }
}

// MARK: - 标注

/// 标注页：列出本书全部手动标注（色条/原文/笔记/章节/时间），点击跳转，尾部删除。
struct ReaderHighlightsSheet: View {
    let model: ReaderViewModel
    @Environment(\.legadoTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 10) {
                    if model.highlights.isEmpty {
                        ContentUnavailableView {
                            Label("还没有标注", systemImage: "highlighter")
                        } description: {
                            Text("在阅读页长按段落选择颜色即可高亮；自动高亮规则可在「我的 → 高亮规则」中配置。")
                        }
                        .padding(.top, 48)
                        .accessibilityIdentifier("reader.highlights.empty")
                    } else {
                        ForEach(model.highlights) { highlight in
                            highlightCard(highlight)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .background(theme.background.ignoresSafeArea())
            .navigationTitle("标注 · \(model.highlights.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .accessibilityLabel("完成")
                    .accessibilityIdentifier("reader.highlights.done")
                }
            }
        }
        .tint(theme.accent)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func highlightCard(_ highlight: BookHighlight) -> some View {
        let style = HighlightStyle.decode(highlight.style) ?? HighlightStyle.defaultManual
        let accent = style.fillRGBA ?? style.underlineRGBA ?? style.textRGBA
        let card = HStack(alignment: .top, spacing: 10) {
            Button {
                model.jumpToHighlight(highlight)
                dismiss()
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(accent.map { Color(uiColor: UIColor($0)) } ?? theme.accent)
                        .frame(width: 4)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(highlight.bookText.isEmpty ? "（无原文片段）" : highlight.bookText)
                            .font(.subheadline)
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(4)
                            .multilineTextAlignment(.leading)
                        if let note = highlight.note, !note.isEmpty {
                            HStack(spacing: 4) {
                                Image(systemName: "note.text").font(.caption2)
                                Text(note)
                                    .font(.caption)
                                    .lineLimit(2)
                            }
                            .foregroundStyle(theme.textSecondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(theme.textPrimary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        HStack(spacing: 6) {
                            Text((highlight.chapterName ?? "").isEmpty ? "第 \(highlight.chapterIndex + 1) 章" : (highlight.chapterName ?? ""))
                            Text("·")
                            Text(Self.dateText(highlight.time))
                        }
                        .font(.caption)
                        .foregroundStyle(theme.textSecondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("reader.highlight.row.\(highlight.id ?? "")")

            Button(role: .destructive) {
                Task { await model.deleteHighlight(highlight) }
            } label: {
                Image(systemName: "trash")
                    .font(.footnote)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .legadoInlineDestructiveAction()
            .accessibilityLabel("删除标注")
            .accessibilityIdentifier("reader.highlight.delete.\(highlight.id ?? "")")
        }
        .padding(12)
        .background(theme.textPrimary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(theme.separator.opacity(0.5), lineWidth: 0.5)
        )
        return card
    }

    private static func dateText(_ millis: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(millis) / 1000)
        return dateFormatter.string(from: date)
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter
    }()
}

// MARK: - 书内搜索

/// 书内搜索面板：关键词 + 正则/替换净化/范围选项 + 结果列表（关键词着色）+ 点击跳转。
struct ReaderSearchSheet: View {
    let model: ReaderViewModel
    @Environment(\.legadoTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @FocusState private var fieldFocused: Bool

    private var canSearch: Bool {
        !model.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isFinishedEmpty: Bool {
        if case .finished = model.searchPhase { return model.searchResults.isEmpty }
        return false
    }

    private var summaryIsError: Bool {
        if case .failed = model.searchPhase { return true }
        return false
    }

    private var summaryText: String {
        switch model.searchPhase {
        case .idle:
            return "支持全书 / 向后 / 向前范围；可选用正则与替换净化。"
        case .searching(let done, let total):
            return "正在搜索… \(done)/\(total) 章 · 已找到 \(model.searchResultCount) 处"
        case .finished:
            if model.searchResultCount == 0 {
                return "未找到匹配内容（范围：\(scopeTitle)）"
            }
            let chapters = Set(model.searchResults.map(\.chapterIndex)).count
            return "找到 \(model.searchResultCount) 处 · 覆盖 \(chapters) 章 · 用时 \(model.searchElapsedMilliseconds) ms"
        case .failed(let message):
            return message
        }
    }

    private var scopeTitle: String {
        switch model.searchScope {
        case .all: return "全书"
        case .down: return "当前位置及之后"
        case .up: return "当前位置及之前"
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchBar
                optionsBar
                summaryBar
                Divider().overlay(theme.separator.opacity(0.5))
                resultsList
            }
            .background(theme.background.ignoresSafeArea())
            .navigationTitle("书内搜索")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if model.searchPhase.isSearching {
                        Button {
                            model.cancelSearch()
                        } label: {
                            Image(systemName: "xmark")
                        }
                        .accessibilityLabel("停止")
                        .accessibilityIdentifier("reader.search.stop")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .accessibilityLabel("完成")
                    .accessibilityIdentifier("reader.search.done")
                }
            }
        }
        .tint(theme.accent)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline)
                .foregroundStyle(theme.textSecondary)
            TextField("输入关键词或正则表达式", text: Binding(
                get: { model.searchQuery },
                set: { model.searchQuery = $0 }
            ))
            .focused($fieldFocused)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.search)
            .onSubmit { runSearch() }
            .accessibilityIdentifier("reader.search.field")
            if !model.searchQuery.isEmpty {
                Button {
                    model.clearSearch()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(theme.textSecondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
                .accessibilityIdentifier("reader.search.clear")
            }
            Button("搜索") { runSearch() }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(canSearch ? theme.accent : theme.textSecondary)
                .disabled(!canSearch)
                .accessibilityIdentifier("reader.search.submit")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(theme.textPrimary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }

    private var optionsBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("范围", selection: Binding(
                get: { model.searchScope },
                set: { model.searchScope = $0 }
            )) {
                Text("全书").tag(BookSearchScope.all)
                Text("向后").tag(BookSearchScope.down)
                Text("向前").tag(BookSearchScope.up)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("reader.search.scope")
            HStack(spacing: 18) {
                Toggle("正则", isOn: Binding(
                    get: { model.searchIsRegex },
                    set: { model.searchIsRegex = $0 }
                ))
                .accessibilityIdentifier("reader.search.regex")
                Toggle("替换净化", isOn: Binding(
                    get: { model.searchUsesReplaceRule },
                    set: { model.searchUsesReplaceRule = $0 }
                ))
                .accessibilityIdentifier("reader.search.replace")
                Spacer(minLength: 0)
            }
            .font(.footnote)
            .tint(theme.accent)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }

    private var summaryBar: some View {
        Text(summaryText)
            .font(.caption)
            .foregroundStyle(summaryIsError ? Color.orange : theme.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .accessibilityIdentifier("reader.search.summary")
    }

    private var resultsList: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                if isFinishedEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.title2)
                            .foregroundStyle(theme.textSecondary)
                        Text("未找到「\(model.searchQuery)」")
                            .font(.subheadline)
                            .foregroundStyle(theme.textPrimary)
                        Text("可尝试更换关键词、关闭正则或调整搜索范围。")
                            .font(.caption)
                            .foregroundStyle(theme.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 36)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("reader.search.empty")
                } else {
                    ForEach(Array(model.searchResults.enumerated()), id: \.element.id) { index, match in
                        resultRow(index: index, match: match)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .scrollDismissesKeyboard(.immediately)
    }

    private func resultRow(index: Int, match: BookSearchMatch) -> some View {
        Button {
            fieldFocused = false
            model.jumpToSearchMatch(match)
            dismiss()
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(match.chapterTitle.isEmpty ? "第 \(match.chapterIndex + 1) 章" : match.chapterTitle)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.accent)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    Text("#\(index + 1)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(theme.textSecondary)
                }
                Text(snippetText(match))
                    .font(.footnote)
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(4)
                    .multilineTextAlignment(.leading)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.textPrimary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(theme.separator.opacity(0.45), lineWidth: 0.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("reader.search.row.\(index)")
    }

    private func snippetText(_ match: BookSearchMatch) -> AttributedString {
        let ns = match.snippet as NSString
        let start = min(max(0, match.snippetMatchOffset), ns.length)
        let length = min(max(0, match.snippetMatchLength), ns.length - start)
        var result = AttributedString(ns.substring(to: start))
        var hit = AttributedString(ns.substring(with: NSRange(location: start, length: length)))
        hit.font = .footnote.weight(.semibold)
        hit.foregroundColor = theme.accent
        hit.backgroundColor = theme.accent.opacity(0.18)
        result.append(hit)
        result.append(AttributedString(ns.substring(from: start + length)))
        return result
    }

    private func runSearch() {
        fieldFocused = false
        model.startSearch()
    }
}


// MARK: - 朗读控制面板（听书 / TTS）

/// 朗读控制面板：播放/暂停、上下句、上下段、语速、定时（分钟/章节/剩余章节）、引擎切换与缓存选项。
struct ReaderReadAloudSheet: View {
    let model: ReaderViewModel
    @Environment(\.legadoTheme) private var theme
    @Environment(AppEnvironment.self) private var app
    @Environment(\.dismiss) private var dismiss

    private var controller: ReadAloudController { app.readAloud }
    private var playbackRateText: String {
        String(format: "%.1fx", ReadAloudSpeechRate.playbackRate(for: app.settings.ttsSpeechRate))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    statusHeader
                    currentCard
                    rateSection
                    timerSection
                    engineSection
                    optionsSection
                }
                .padding(.horizontal, 18)
                .padding(.top, 6)
                .padding(.bottom, 20)
            }
            .background(theme.background.ignoresSafeArea())
            .navigationTitle("朗读")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .accessibilityLabel("完成")
                    .accessibilityIdentifier("reader.aloud.done")
                }
            }
        }
        .tint(theme.accent)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    // MARK: Sections

    private var statusHeader: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.book.name.isEmpty ? "听书" : model.book.name)
                    .font(.headline)
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                Text(model.isReadAloudActive ? controller.chapterTitle : (model.chapterTitle.isEmpty ? "未开始" : model.chapterTitle))
                    .font(.caption)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(statusText)
                .font(.caption.weight(.semibold))
                .foregroundStyle(model.isReadAloudActive ? theme.accent : theme.textSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background((model.isReadAloudActive ? theme.accent : theme.textSecondary).opacity(0.12), in: Capsule())
                .accessibilityIdentifier("reader.aloud.status")
        }
    }

    private var statusText: String {
        guard model.isReadAloudActive else { return "未开始" }
        switch controller.state {
        case .playing: return "朗读中"
        case .paused: return "已暂停"
        case .loading: return "加载中"
        case .failed(let message): return message
        case .idle: return "未开始"
        }
    }

    private var currentCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.isReadAloudActive {
                Text(controller.currentText)
                    .font(.subheadline)
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(3)
                    .accessibilityIdentifier("reader.aloud.currentText")
                HStack(spacing: 8) {
                    Text("第 \(controller.currentIndex + 1) / \(max(1, controller.items.count)) 句")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(theme.textSecondary)
                    Text("倍速 \(playbackRateText)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(theme.textSecondary)
                    if let error = controller.lastError, !error.isEmpty {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                            .accessibilityIdentifier("reader.aloud.error")
                    }
                }
            } else {
                Text("通过底部播放键从当前页开始朗读；可调整语速、定时并在锁屏/控制中心控制播放。")
                    .font(.footnote)
                    .foregroundStyle(theme.textSecondary)
                Text("当前引擎：\(app.selectedSpeechEngine().displayName)")
                    .font(.caption)
                    .foregroundStyle(theme.textSecondary)
                    .accessibilityIdentifier("reader.aloud.engineSummary")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(theme.textPrimary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var rateSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("语速")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                Text(playbackRateText)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(theme.accent)
                    .accessibilityIdentifier("reader.aloud.rateValue")
            }
            HStack(spacing: 10) {
                Button { model.setReadAloudSpeechRate(app.settings.ttsSpeechRate - 1) } label: {
                    Image(systemName: "minus.circle")
                        .font(.body)
                        .foregroundStyle(app.settings.ttsSpeechRate > ReadAloudSpeechRate.min ? theme.textPrimary : theme.textSecondary.opacity(0.4))
                }
                .buttonStyle(.plain)
                .disabled(app.settings.ttsSpeechRate <= ReadAloudSpeechRate.min)
                .accessibilityIdentifier("reader.aloud.rateDown")
                Slider(
                    value: Binding(
                        get: { Double(app.settings.ttsSpeechRate) },
                        set: { model.setReadAloudSpeechRate(Int($0.rounded())) }
                    ),
                    in: Double(ReadAloudSpeechRate.min)...Double(ReadAloudSpeechRate.max), step: 1
                )
                .tint(theme.accent)
                .accessibilityIdentifier("reader.aloud.rate")
                Button { model.setReadAloudSpeechRate(app.settings.ttsSpeechRate + 1) } label: {
                    Image(systemName: "plus.circle")
                        .font(.body)
                        .foregroundStyle(app.settings.ttsSpeechRate < ReadAloudSpeechRate.max ? theme.textPrimary : theme.textSecondary.opacity(0.4))
                }
                .buttonStyle(.plain)
                .disabled(app.settings.ttsSpeechRate >= ReadAloudSpeechRate.max)
                .accessibilityIdentifier("reader.aloud.rateUp")
            }
        }
    }

    private var timerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("定时停止")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                Text(model.readAloudTimerStatusText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(theme.textSecondary)
                    .accessibilityIdentifier("reader.aloud.timerStatus")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(ReaderViewModel.ReadAloudTimerOption.allCases) { option in
                        let selected = model.readAloudTimerSelection == option
                        Button {
                            model.setReadAloudTimer(option)
                        } label: {
                            Text(option.title)
                                .font(.caption.weight(.semibold))
                .foregroundStyle(selected ? theme.accentContent : theme.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(selected ? theme.accent : theme.textPrimary.opacity(0.07), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("reader.aloud.timer.\(option.rawValue)")
                    }
                }
            }
        }
    }

    private var engineSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("朗读引擎")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.textPrimary)
            Picker("朗读引擎", selection: Binding(
                get: { app.selectedSpeechEngine().engineID.map(String.init) ?? "" },
                set: { newValue in
                    if let id = Int64(newValue), let engine = app.httpTTSEngine(id: id) {
                        model.selectReadAloudEngine(.http(engine))
                    } else {
                        model.selectReadAloudEngine(.system)
                    }
                }
            )) {
                Text("系统朗读").tag("")
                ForEach(app.httpTTSEngines) { engine in
                    Text(engine.name.isEmpty ? "HTTP 引擎 \(engine.id)" : engine.name).tag(String(engine.id))
                }
            }
            .pickerStyle(.menu)
            .tint(theme.accent)
            .accessibilityIdentifier("reader.aloud.engine")
        }
    }

    private var optionsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("下载缓存（离线回放）", isOn: Binding(
                get: { app.settings.ttsCacheEnabled },
                set: { value in
                    app.updateSettings { $0.ttsCacheEnabled = value }
                    model.applyReadAloudSettingsChange()
                }
            ))
            .tint(theme.accent)
            .accessibilityIdentifier("reader.aloud.cache")
            Toggle("流式模式（不落缓存）", isOn: Binding(
                get: { app.settings.ttsUseStream },
                set: { value in
                    app.updateSettings { $0.ttsUseStream = value }
                    model.applyReadAloudSettingsChange()
                }
            ))
            .tint(theme.accent)
            .accessibilityIdentifier("reader.aloud.stream")
            Toggle("手动翻页时跟随朗读", isOn: Binding(
                get: { app.settings.ttsFollowManualPage },
                set: { value in app.updateSettings { $0.ttsFollowManualPage = value } }
            ))
            .tint(theme.accent)
            .accessibilityIdentifier("reader.aloud.followManual")
        }
        .font(.subheadline)
        .foregroundStyle(theme.textPrimary)
    }
}
