import SwiftUI

/// Liquid Glass 卡片容器：iOS 26+ 使用系统 glassEffect，旧平台回退到材质背景。
public struct LegadoGlassCard<Content: View>: View {
    private let cornerRadius: CGFloat
    private let content: Content

    public init(cornerRadius: CGFloat = 24, @ViewBuilder content: () -> Content) {
        self.cornerRadius = cornerRadius
        self.content = content()
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(LegadoGlassSurface(shape: shape))
    }
}

private struct LegadoGlassSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.legadoTheme) private var theme

    func body(content: Content) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            content
                .glassEffect(.regular, in: shape)
        } else {
            content
                .background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(theme.separator.opacity(0.6), lineWidth: 0.5))
        }
    }
}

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
