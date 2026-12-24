import SwiftUI

/// 记录列表行/网格卡片中心在指定命名坐标系中的位置，供 popover 的 `.point` 锚点使用。
/// 用普通引用类型缓存，避免滚动时几何刷新触发整套 SwiftUI 视图重绘。
@MainActor
public final class AnchoredPopoverRowCache {
    public var points: [String: CGPoint] = [:]

    public init() {}

    public subscript(key: String) -> CGPoint? {
        get { points[key] }
        set { points[key] = newValue }
    }
}

public extension View {
    /// 记录此视图在给定坐标空间里的中心点。用于把确认 popover 锚定到被操作的那一行/卡片。
    func anchoredPopoverRow(_ id: String, in space: String, cache: AnchoredPopoverRowCache) -> some View {
        onGeometryChange(for: CGPoint.self) { proxy in
            let frame = proxy.frame(in: .named(space))
            return CGPoint(x: frame.midX, y: frame.midY)
        } action: { point in
            cache[id] = point
        }
    }
}

/// 由被操作行中心点计算 popover 锚点和箭头方向。
/// 下方空间不足时翻到上方、箭头朝下；横向锚点跟随卡片的真实中心（例如网格的左右列）。
public struct AnchoredPopoverPlacement {
    public let anchor: PopoverAttachmentAnchor
    public let arrowEdge: Edge

    public init(midPoint: CGPoint?, in size: CGSize) {
        let width = max(size.width, 1)
        let height = max(size.height, 1)
        let point = midPoint ?? CGPoint(x: width / 2, y: height / 2)
        let unitX = min(max(point.x / width, 0.05), 0.95)
        let unitY = min(max(point.y / height, 0.03), 0.97)
        anchor = .point(UnitPoint(x: unitX, y: unitY))
        arrowEdge = point.y > height * 0.55 ? .bottom : .top
    }
}

/// 单条记录操作确认气泡：固定宽度、说明文字可纵向自然换行、按钮不折行。
public struct AnchoredConfirmPopover: View {
    let title: String
    let subject: String?
    let message: String
    let confirmTitle: String
    let cancelTitle: String
    let destructive: Bool
    let onCancel: () -> Void
    let onConfirm: () -> Void
    @Environment(\.legadoTheme) private var theme

    public init(
        title: String,
        subject: String? = nil,
        message: String,
        confirmTitle: String,
        cancelTitle: String = "取消",
        destructive: Bool = true,
        onCancel: @escaping () -> Void,
        onConfirm: @escaping () -> Void
    ) {
        self.title = title
        self.subject = subject
        self.message = message
        self.confirmTitle = confirmTitle
        self.cancelTitle = cancelTitle
        self.destructive = destructive
        self.onCancel = onCancel
        self.onConfirm = onConfirm
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            if let subject, !subject.isEmpty {
                Text(subject)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Text(message)
                .font(.footnote)
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Spacer(minLength: 0)
                Button(cancelTitle, role: .cancel) { onCancel() }
                    .buttonStyle(.bordered)
                    .lineLimit(1)
                if destructive {
                    Button(confirmTitle, role: .destructive) { onConfirm() }
                        .buttonStyle(.borderedProminent)
                        .lineLimit(1)
                } else {
                    Button(confirmTitle) { onConfirm() }
                        .buttonStyle(.borderedProminent)
                        .lineLimit(1)
                }
            }
            .padding(.top, 4)
        }
        .padding(18)
        .frame(width: 300)
        .fixedSize(horizontal: false, vertical: true)
    }
}
