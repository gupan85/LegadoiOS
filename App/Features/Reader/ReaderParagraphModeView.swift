import SwiftUI
import LegadoReader

/// 段落模式：当前章逐段列表（VoiceOver 可逐段朗读）+ 底部控制条（上一章/章节进度/下一章）。
/// 点击段落同步阅读位置，退出后回到该段所在页。
struct ReaderParagraphModeView: View {
    let model: ReaderViewModel
    let colors: ReaderColors
    let safeInsets: EdgeInsets

    var body: some View {
        VStack(spacing: 0) {
            topBar
            if model.currentParagraphs.isEmpty {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在加载段落…")
                        .font(.footnote)
                        .foregroundStyle(colors.tip)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("reader.paragraph.loading")
            } else {
                paragraphList
            }
            bottomBar
        }
        .background(colors.background.ignoresSafeArea())
        .accessibilityIdentifier("reader.paragraphMode")
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Button {
                model.exitParagraphMode()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                    Text("返回阅读")
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(colors.accent)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回阅读")
            .accessibilityIdentifier("reader.paragraph.exit")

            VStack(alignment: .leading, spacing: 1) {
                Text(model.book.name.isEmpty ? "段落模式" : model.book.name)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(colors.text)
                    .lineLimit(1)
                Text("段落模式 · 点按段落可定位阅读页")
                    .font(.caption2)
                    .foregroundStyle(colors.tip)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.top, max(8, safeInsets.top))
        .padding(.bottom, 6)
        .background(colors.background)
        .overlay(alignment: .bottom) {
            Rectangle().fill(colors.divider.opacity(0.4)).frame(height: 0.5)
        }
    }

    private var paragraphList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    Text(model.chapterTitle.isEmpty ? "第 \(model.chapterIndex + 1) 章" : model.chapterTitle)
                        .font(.headline)
                        .foregroundStyle(colors.title)
                        .padding(.bottom, 2)
                        .accessibilityIdentifier("reader.paragraph.chapterTitle")
                    ForEach(Array(model.currentParagraphs.enumerated()), id: \.offset) { index, paragraph in
                        Button {
                            model.selectParagraph(paragraph)
                        } label: {
                            Text(paragraph.text)
                                .font(.system(size: CGFloat(model.config.textSize)))
                                .lineSpacing(CGFloat(model.config.lineSpacingExtra))
                                .foregroundStyle(colors.text)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 8)
                                .padding(.horizontal, 10)
                                .background(colors.text.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(index)
                        .accessibilityIdentifier("reader.paragraph.\(index)")
                        .accessibilityHint("双击将阅读页定位到本段")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
            .onAppear { scrollToAnchor(proxy) }
            .onChange(of: model.chapterIndex) { _, _ in scrollToAnchor(proxy) }
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            Button {
                model.paragraphModePrevChapter()
            } label: {
                Label("上一章", systemImage: "chevron.left")
                    .font(.footnote.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(model.chapterIndex > 0 ? colors.text : colors.tip)
            .accessibilityIdentifier("reader.paragraph.prevChapter")

            Text("第 \(model.chapterIndex + 1)/\(max(1, model.chapters.count)) 章 · \(model.currentParagraphs.count) 段")
                .font(.caption.monospacedDigit())
                .foregroundStyle(colors.tip)
                .lineLimit(1)
                .accessibilityIdentifier("reader.paragraph.info")

            Button {
                model.paragraphModeNextChapter()
            } label: {
                Label("下一章", systemImage: "chevron.right")
                    .labelStyle(.titleAndIcon)
                    .font(.footnote.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(model.chapterIndex + 1 < model.chapters.count ? colors.text : colors.tip)
            .accessibilityIdentifier("reader.paragraph.nextChapter")
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, max(8, safeInsets.bottom))
        .background(colors.background)
        .overlay(alignment: .top) {
            Rectangle().fill(colors.divider.opacity(0.4)).frame(height: 0.5)
        }
    }

    /// 进入/切章时滚动到当前阅读位置所在段落（最后的 `utf16Offset <= anchor`）。
    private func scrollToAnchor(_ proxy: ScrollViewProxy) {
        let paragraphs = model.currentParagraphs
        guard !paragraphs.isEmpty else { return }
        let anchor = model.currentAnchorPosition
        let target = paragraphs.lastIndex(where: { $0.utf16Offset <= anchor }) ?? 0
        DispatchQueue.main.async {
            proxy.scrollTo(target, anchor: .top)
        }
    }
}
