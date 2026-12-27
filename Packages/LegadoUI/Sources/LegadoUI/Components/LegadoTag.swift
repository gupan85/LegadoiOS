import SwiftUI

/// 圆角胶囊标签（分组、状态等）。
public struct LegadoTag: View {
    private let text: String
    private let systemImage: String?
    @Environment(\.legadoTheme) private var theme

    public init(_ text: String, systemImage: String? = nil) {
        self.text = text
        self.systemImage = systemImage
    }

    public var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage).font(.caption2)
            }
            // 标签文字始终单行；行宽不够时由外层决定换行/流动，不把「文本」拆成两字。
            Text(text).font(.caption.weight(.medium)).lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .foregroundStyle(theme.textSecondary)
        .background(theme.surfaceElevated.opacity(0.8), in: .capsule)
        .overlay(Capsule().strokeBorder(theme.separator, lineWidth: 0.5))
    }
}
