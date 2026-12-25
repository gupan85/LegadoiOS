import SwiftUI
import LegadoCore
import LegadoRuleEngine
import LegadoUI

/// 阅读页段评面板（Phase 9）：
/// - 概览：本章各段评论数（统计来自 `ReaderReviewModel.summary`），点击进入段落详情；
/// - 详情：段落评论列表（头像/昵称/徽章/内容/时间/图片）、点赞/点踩、回复（独立回复页或嵌套回复）、删除、分页加载更多；
/// - 底部输入条：发评 / 回复（`postReviewUrl` / `postQuoteUrl` 或 JS 源 `postReview`）。
struct ReaderReviewSheet: View {
    let model: ReaderViewModel
    let review: ReaderReviewModel
    @Environment(\.legadoTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var draft = ""
    @State private var replyTarget: ReviewRuleParser.DetailItem?
    @State private var sending = false
    @FocusState private var composerFocused: Bool

    var body: some View {
        NavigationStack {
            Group {
                if review.hasActiveDetail {
                    detailBody
                } else {
                    overviewBody
                }
            }
            .background(theme.background.ignoresSafeArea())
            .navigationTitle(review.hasActiveDetail ? "段评 · 第 \(review.detailParaIndex) 段" : "段评")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if review.hasActiveDetail {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            replyTarget = nil
                            draft = ""
                            review.closeDetail()
                        } label: {
                            Image(systemName: "chevron.left")
                        }
                        .accessibilityLabel("本章")
                        .accessibilityIdentifier("review.backToOverview")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .accessibilityLabel("完成")
                    .accessibilityIdentifier("reader.reviews.done")
                }
            }
        }
        .tint(theme.accent)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onDisappear {
            review.cancelAll()
        }
    }

    // MARK: - Overview（本章段落统计）

    private var overviewBody: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                if !review.isConfigured {
                    emptyHint(
                        icon: "text.bubble",
                        title: "当前书源未配置段评",
                        detail: "声明式书源需在「段评」中配置 reviewSummaryUrl 与 summaryListRule / summaryParagraphIndexRule / summaryCountRule；JS 单文件书源需声明 getReviewSummary 与 getReviewDetail。"
                    )
                    .accessibilityIdentifier("review.empty.unconfigured")
                } else if review.summaryPhase == .loading && review.summary.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在加载段评统计…")
                            .font(.footnote)
                            .foregroundStyle(theme.textSecondary)
                    }
                    .padding(.top, 32)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("review.loading")
                } else if case .failed(let message) = review.summaryPhase {
                    emptyHint(icon: "exclamationmark.triangle", title: "段评统计加载失败", detail: message)
                        .accessibilityIdentifier("review.summary.failed")
                } else if review.summary.isEmpty {
                    emptyHint(
                        icon: "text.bubble",
                        title: "本章还没有段评",
                        detail: "阅读时段落末尾出现段评图标处可直接点开；也可以稍后下拉重试。"
                    )
                    .accessibilityIdentifier("review.empty")
                    Button {
                        review.loadSummary()
                    } label: {
                        Label("重新加载", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("review.reload")
                } else {
                    summaryHeader
                    ForEach(summaryRows, id: \.index) { row in
                        paragraphRow(index: row.index, count: row.count, paraData: row.paraData)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .accessibilityIdentifier("review.overview")
    }

    private var summaryRows: [(index: Int, count: Int, paraData: String)] {
        review.summary.counts.keys.sorted().map { index in
            (index, review.summary.counts[index] ?? 0, review.summary.keys[index] ?? "\(index)")
        }
    }

    private var summaryHeader: some View {
        let total = review.summary.counts.values.reduce(0, +)
        return HStack(spacing: 8) {
            Image(systemName: "text.bubble.fill")
                .foregroundStyle(theme.accent)
            Text("本章共 \(total) 条段评 · \(review.summary.counts.count) 个段落")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(theme.textPrimary)
            Spacer(minLength: 0)
            Button {
                review.loadSummary()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(theme.accent)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("刷新段评统计")
            .accessibilityIdentifier("review.reload")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(theme.textPrimary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityIdentifier("review.summary.header")
    }

    private func paragraphRow(index: Int, count: Int, paraData: String) -> some View {
        Button {
            replyTarget = nil
            draft = ""
            review.openDetail(paraIndex: index, paraData: paraData, count: count)
        } label: {
            HStack(alignment: .center, spacing: 10) {
                Text("第 \(index < 0 ? "—" : "\(index)") 段")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                Text(paraPreview(paraData, index: index))
                    .font(.caption)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(count)")
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(theme.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(theme.accent.opacity(0.12), in: Capsule())
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(theme.textSecondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(theme.textPrimary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("review.paragraph.\(index)")
    }

    private func paraPreview(_ paraData: String, index: Int) -> String {
        let trimmed = paraData.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "\(index)" { return "段落键 #\(index)" }
        return String(trimmed.prefix(24))
    }

    // MARK: - Detail（段落评论）

    private var detailBody: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                detailHeader
                if let message = review.actionMessage {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(theme.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(theme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .accessibilityIdentifier("review.message")
                }
                switch review.detailPhase {
                case .loading where review.detailItems.isEmpty:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在加载段评…")
                            .font(.footnote)
                            .foregroundStyle(theme.textSecondary)
                    }
                    .padding(.top, 28)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("review.detail.loading")
                case .failed(let message):
                    emptyHint(icon: "exclamationmark.triangle", title: "段评加载失败", detail: message)
                        .accessibilityIdentifier("review.detail.failed")
                    Button {
                        review.refreshDetail()
                    } label: {
                        Label("重试", systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("review.detail.retry")
                default:
                    if review.detailItems.isEmpty {
                        emptyHint(icon: "text.bubble", title: "这一段还没有评论", detail: "写下第一条段评吧。")
                            .accessibilityIdentifier("review.detail.empty")
                    } else {
                        ForEach(review.detailItems) { item in
                            reviewCard(item)
                        }
                        if review.detailNextPageUrl != nil {
                            Button {
                                review.loadMoreDetail()
                            } label: {
                                if review.detailPhase == .loading {
                                    ProgressView().frame(maxWidth: .infinity)
                                } else {
                                    Text("加载更多评论").frame(maxWidth: .infinity)
                                }
                            }
                            .buttonStyle(.bordered)
                            .disabled(review.detailPhase == .loading)
                            .accessibilityIdentifier("review.loadMore")
                        }
                    }
                }
                if review.supportsStandaloneReplies, !review.replies.isEmpty || review.repliesPhase == .loading {
                    repliesSection
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .accessibilityIdentifier("review.detail")
        .safeAreaInset(edge: .bottom) {
            composer
        }
    }

    private var detailHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if review.detailChapterTitle.isEmpty == false {
                    Text(review.detailChapterTitle)
                        .font(.caption)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Text("\(review.detailCount) 条")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(theme.accent)
            }
            if !review.detailParaData.isEmpty {
                Text("段落数据：\(review.detailParaData)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(2)
                    .accessibilityIdentifier("review.detail.paraData")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func reviewCard(_ item: ReviewRuleParser.DetailItem) -> some View {
        let myVote = review.myVote(for: item)
        let canVote = review.canVote && !(item.id ?? "").isEmpty
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                avatar(for: item)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(item.name?.isEmpty == false ? (item.name ?? "") : "匿名读者")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(1)
                        ForEach(item.badges, id: \.self) { badge in
                            Text(badge)
                                .font(.caption2)
                                .foregroundStyle(theme.accent)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(theme.accent.opacity(0.12), in: Capsule())
                        }
                    }
                    HStack(spacing: 6) {
                        if let replyTo = item.replyToName, !replyTo.isEmpty {
                            Text("回复 @\(replyTo)")
                                .font(.caption2)
                                .foregroundStyle(theme.textSecondary)
                        }
                        if let time = item.time, !time.isEmpty {
                            Text(time)
                                .font(.caption2)
                                .foregroundStyle(theme.textSecondary)
                        }
                    }
                }
                Spacer(minLength: 4)
                if review.canDelete, let id = item.id, !id.isEmpty {
                    Button(role: .destructive) {
                        Task { _ = await review.deleteReview(item) }
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption)
                            .foregroundStyle(theme.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(review.actionBusy)
                    .accessibilityLabel("删除评论")
                    .accessibilityIdentifier("review.delete.\(item.displayID)")
                }
            }
            if let content = item.content, !content.isEmpty {
                Text(content)
                    .font(.subheadline)
                    .foregroundStyle(theme.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("review.content.\(item.displayID)")
            }
            if let imageUrl = item.imageUrl, let url = URL(string: imageUrl) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFit().frame(maxHeight: 140).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    default:
                        EmptyView()
                    }
                }
            }
            if !item.replies.isEmpty {
                nestedReplies(item)
            }
            HStack(spacing: 14) {
                Button {
                    Task { review.vote(item, direction: .up) }
                } label: {
                    Label("\(review.likeCount(for: item))", systemImage: myVote == .up ? "hand.thumbsup.fill" : "hand.thumbsup")
                        .font(.caption.weight(myVote == .up ? .semibold : .regular))
                        .foregroundStyle(myVote == .up ? theme.accent : theme.textSecondary)
                }
                .buttonStyle(.plain)
                .disabled(!canVote || review.actionBusy)
                .accessibilityLabel(myVote == .up ? "取消点赞" : "点赞")
                .accessibilityIdentifier("review.vote.up.\(item.displayID)")
                Button {
                    Task { review.vote(item, direction: .down) }
                } label: {
                    Label(myVote == .down ? "已踩" : "踩", systemImage: myVote == .down ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                        .font(.caption.weight(myVote == .down ? .semibold : .regular))
                        .foregroundStyle(myVote == .down ? theme.accent : theme.textSecondary)
                }
                .buttonStyle(.plain)
                .disabled(!canVote || review.actionBusy)
                .accessibilityLabel(myVote == .down ? "取消点踩" : "点踩")
                .accessibilityIdentifier("review.vote.down.\(item.displayID)")
                Button {
                    startReply(to: item)
                } label: {
                    Label(review.canPost ? "回复" : "回复（未配置发评）", systemImage: "arrowshape.turn.up.left")
                        .font(.caption)
                        .foregroundStyle(theme.textSecondary)
                }
                .buttonStyle(.plain)
                .disabled(!review.canPost)
                .accessibilityIdentifier("review.reply.\(item.displayID)")
                if review.supportsStandaloneReplies, let replyCount = item.replyCount, replyCount > 0 {
                    Button {
                        review.loadReplies(for: item)
                        replyTarget = item
                    } label: {
                        Text("查看回复 \(replyCount)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(theme.accent)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("review.replies.load.\(item.displayID)")
                }
                Spacer(minLength: 0)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.textPrimary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityIdentifier("review.item.\(item.displayID)")
    }

    @ViewBuilder
    private func avatar(for item: ReviewRuleParser.DetailItem) -> some View {
        if let avatarUrl = item.avatar, let url = URL(string: avatarUrl) {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                default:
                    avatarPlaceholder(for: item)
                }
            }
            .frame(width: 30, height: 30)
            .clipShape(Circle())
        } else {
            avatarPlaceholder(for: item)
        }
    }

    private func avatarPlaceholder(for item: ReviewRuleParser.DetailItem) -> some View {
        let initial = String((item.name ?? "").trimmingCharacters(in: .whitespaces).prefix(1))
        return Circle()
            .fill(theme.accent.opacity(0.18))
            .frame(width: 30, height: 30)
            .overlay(
                Text(initial.isEmpty ? "读" : initial)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(theme.accent)
            )
    }

    private func replyAttributedText(_ reply: ReviewRuleParser.DetailItem) -> AttributedString {
        var content = AttributedString()
        if let name = reply.name, !name.isEmpty {
            var namePart = AttributedString("\(name)：")
            namePart.font = .caption.weight(.semibold)
            content.append(namePart)
        }
        var bodyPart = AttributedString(reply.content ?? "")
        bodyPart.font = .caption
        content.append(bodyPart)
        return content
    }

    private func nestedReplies(_ item: ReviewRuleParser.DetailItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(item.replies) { reply in
                HStack(alignment: .top, spacing: 6) {
                    Text(replyAttributedText(reply))
                        .foregroundStyle(theme.textPrimary)
                    Spacer(minLength: 0)
                    if let like = reply.likeCount, like > 0 {
                        Text("赞 \(like)")
                            .font(.caption2)
                            .foregroundStyle(theme.textSecondary)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(theme.textPrimary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

    private var repliesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("回复 \(review.repliesForName.map { "@\($0)" } ?? "")")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                Button("收起") { review.closeReplies() }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(theme.accent)
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("review.replies.close")
            }
            if review.repliesPhase == .loading {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("正在加载回复…").font(.caption).foregroundStyle(theme.textSecondary)
                }
            } else if case .failed(let message) = review.repliesPhase {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(theme.accent)
            } else if review.replies.isEmpty {
                Text("还没有回复")
                    .font(.caption)
                    .foregroundStyle(theme.textSecondary)
            } else {
                ForEach(review.replies) { reply in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(reply.name?.isEmpty == false ? (reply.name ?? "") : "匿名读者")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(theme.textPrimary)
                            if let time = reply.time, !time.isEmpty {
                                Text(time).font(.caption2).foregroundStyle(theme.textSecondary)
                            }
                            Spacer(minLength: 0)
                            if let like = reply.likeCount, like > 0 {
                                Text("赞 \(like)").font(.caption2).foregroundStyle(theme.textSecondary)
                            }
                        }
                        Text(reply.content ?? "")
                            .font(.caption)
                            .foregroundStyle(theme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.textPrimary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityIdentifier("review.replies")
    }

    // MARK: - Composer

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let replyTarget {
                HStack(spacing: 6) {
                    Text("回复 @\(replyTarget.name?.isEmpty == false ? (replyTarget.name ?? "") : "匿名读者")")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.accent)
                    Spacer(minLength: 0)
                    Button("取消回复") {
                        self.replyTarget = nil
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(theme.textSecondary)
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("review.composer.cancelReply")
                }
            }
            HStack(spacing: 8) {
                TextField(composerPlaceholder, text: $draft, axis: .vertical)
                    .font(.footnote)
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1...4)
                    .focused($composerFocused)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(theme.textPrimary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .disabled(!review.canPost || sending)
                    .accessibilityIdentifier("review.composer.field")
                Button {
                    send()
                } label: {
                    if sending {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "paperplane.fill")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(canSend ? theme.accent : theme.textSecondary.opacity(0.4), in: Circle())
                    }
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .accessibilityLabel("发送段评")
                .accessibilityIdentifier("review.composer.send")
            }
            if !review.canPost {
                Text("当前书源未配置发评（postReviewUrl / postQuoteUrl 或 JS 源 postReview）。")
                    .font(.caption2)
                    .foregroundStyle(theme.textSecondary)
                    .accessibilityIdentifier("review.composer.unavailable")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.thinMaterial)
    }

    private var composerPlaceholder: String {
        if replyTarget != nil { return "回复这条段评…" }
        return "写段评…"
    }

    private var canSend: Bool {
        review.canPost && !sending && !review.actionBusy && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func startReply(to item: ReviewRuleParser.DetailItem) {
        replyTarget = item
        composerFocused = true
    }

    private func send() {
        let content = draft
        let replyId = replyTarget?.id
        sending = true
        Task {
            defer { sending = false }
            let ok = await review.postReview(content: content, replyToId: replyId)
            if ok {
                draft = ""
                replyTarget = nil
                composerFocused = false
            }
        }
    }

    // MARK: - Shared hints

    private func emptyHint(icon: String, title: String, detail: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.largeTitle)
                .foregroundStyle(theme.accent)
            Text(title)
                .font(.headline)
                .foregroundStyle(theme.textPrimary)
            Text(detail)
                .font(.footnote)
                .foregroundStyle(theme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }
}
