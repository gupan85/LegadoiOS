import Foundation
import LegadoCore

extension Book {
    /// 按当前章节位置估算的阅读进度（下限 2%，上限 100%）；无有效章节信息时为 nil。
    var readingProgressFraction: Double? {
        guard durChapterTime > 0 || durChapterIndex > 0, totalChapterNum > 0 else { return nil }
        let current = Double(min(max(0, durChapterIndex), totalChapterNum - 1))
        return min(1, max(0.02, (current + 1) / Double(totalChapterNum)))
    }

    /// 阅读进度百分比文本（如 "2%"）；无有效章节信息时为 nil。
    var readingProgressPercent: String? {
        guard let fraction = readingProgressFraction else { return nil }
        return String(format: "%.0f%%", fraction * 100)
    }
}
