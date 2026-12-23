import SwiftUI
import UIKit
import LegadoCore
import LegadoReader
import LegadoRuleEngine

/// 段评图标锚点：当前页某段落末尾的图标位置（页面坐标系，point）。
struct ReviewIconAnchor: Identifiable, Equatable {
    /// 段落序号（1 起，章节内唯一）。
    var id: Int { paraIndex }
    let paraIndex: Int
    let paraData: String
    let count: Int
    let position: CGPoint
}

/// 段评图标覆盖层排版：按段落末行计算图标位置，图标绘制在正文右侧留白区，**不参与分页、不挤压正文**。
enum ReaderReviewLayout {
    static let baseIconSide: CGFloat = 16

    static func iconSide(scale: Int) -> CGFloat {
        baseIconSide * CGFloat(max(50, min(200, scale))) / 100
    }

    /// - Parameters:
    ///   - pages: 当前翻页单元展示的页（单页 1 张 / 双页 2 张，按列顺序）。
    ///   - plan: 当前布局计划（提供各列内容区几何）。
    ///   - summary: 章节段评统计。
    ///   - iconSide: 图标边长（pt）。
    static func anchors(
        pages: [TextPage], plan: ReaderLayoutPlan, summary: ReviewRuleParser.SummaryResult, iconSide: CGFloat
    ) -> [ReviewIconAnchor] {
        guard !pages.isEmpty, !summary.isEmpty else { return [] }
        let geometry = plan.geometry
        let pageWidth = geometry.pageSize.width
        let rightInset = geometry.insets.right
        var anchors: [ReviewIconAnchor] = []
        var seen = Set<Int>()
        for (column, page) in pages.enumerated() {
            let content = geometry.contentRect(column: column)
            // 段落末行：优先 isParagraphEnd；兼容仅有段落序号的行（取该段最后一行）
            var lastLineByParagraph: [Int: TextLine] = [:]
            for line in page.lines where line.paragraphNum > 0 && !line.isImage && !line.isTitle {
                if let existing = lastLineByParagraph[line.paragraphNum] {
                    if line.isParagraphEnd || line.lineBottom >= existing.lineBottom {
                        lastLineByParagraph[line.paragraphNum] = line
                    }
                } else {
                    lastLineByParagraph[line.paragraphNum] = line
                }
            }
            for (paragraph, line) in lastLineByParagraph {
                guard let count = summary.counts[paragraph], count > 0, seen.insert(paragraph).inserted else { continue }
                let lineCenterY = content.minY + (line.lineTop + line.lineBottom) / 2
                // 正文右侧留白区；留白不足时贴右边缘（段落末行通常非满行，不会遮挡文字）
                let preferredX = content.maxX + iconSide / 2 + 1
                let maxX = pageWidth - rightInset - iconSide / 2
                let x = min(max(preferredX, content.minX + iconSide / 2), maxX)
                let y = min(max(lineCenterY, content.minY + iconSide / 2), content.maxY - iconSide / 2)
                anchors.append(ReviewIconAnchor(
                    paraIndex: paragraph,
                    paraData: summary.keys[paragraph] ?? "\(paragraph)",
                    count: count,
                    position: CGPoint(x: x, y: y)
                ))
            }
        }
        return anchors.sorted { $0.paraIndex < $1.paraIndex }
    }
}

/// 段评图标：优先按 `ReadConfig.reviewIconSvg` 模板渲染（`{{count}}` 替换评论数），
/// 模板为空或渲染失败时回退内置气泡 + 数字图标。
struct ReviewIconView: View {
    let count: Int
    let scale: Int
    let colorHex: String
    let svgTemplate: String
    let fallbackColor: Color

    private var tint: Color {
        if !colorHex.isEmpty, let parsed = Color(hex: colorHex) { return parsed }
        return fallbackColor
    }

    private var side: CGFloat {
        ReaderReviewLayout.iconSide(scale: scale)
    }

    var body: some View {
        Group {
            if !svgTemplate.isEmpty,
               let image = ReviewIconSVGRenderer.render(
                template: svgTemplate, count: count, color: UIColor(tint), size: CGSize(width: side, height: side)
               ) {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: side, height: side)
                    .accessibilityHidden(true)
            } else {
                builtinIcon
            }
        }
        .frame(width: side, height: side)
        .contentShape(Rectangle())
    }

    private var builtinIcon: some View {
        ZStack {
            Image(systemName: "text.bubble.fill")
                .font(.system(size: side * 0.86, weight: .medium))
                .foregroundStyle(tint)
            Text(count > 99 ? "99+" : "\(count)")
                .font(.system(size: side * (count > 99 ? 0.28 : 0.36), weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .frame(width: side * 0.62)
                .offset(y: side * 0.02)
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

/// 正文页上的段评图标层：仅当前页有评论统计时显示；点击图标进入该段段评详情。
struct ReaderReviewOverlay: View {
    let anchors: [ReviewIconAnchor]
    let scale: Int
    let colorHex: String
    let svgTemplate: String
    let fallbackColor: Color
    let onTap: (ReviewIconAnchor) -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .allowsHitTesting(false)
            ForEach(anchors) { anchor in
                Button {
                    onTap(anchor)
                } label: {
                    ReviewIconView(
                        count: anchor.count, scale: scale, colorHex: colorHex,
                        svgTemplate: svgTemplate, fallbackColor: fallbackColor
                    )
                }
                .buttonStyle(.plain)
                .position(anchor.position)
                .accessibilityLabel("第 \(anchor.paraIndex) 段段评 \(anchor.count) 条")
                .accessibilityIdentifier("reader.review.icon.\(anchor.paraIndex)")
            }
        }
        .allowsHitTesting(!anchors.isEmpty)
    }
}
