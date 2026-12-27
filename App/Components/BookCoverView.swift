import SwiftUI
import UIKit
import LegadoUI

/// 书籍封面：异步加载 + 占位图标；固定宽高时严格按给定尺寸，宽高均不传时按 3:4 比例填满容器宽度。
struct BookCoverView: View {
    /// 全局统一封面宽高比（宽:高 = 3:4）与列表行封面尺寸。
    static let aspectRatio: CGFloat = 3.0 / 4.0
    static let listSize = CGSize(width: 48, height: 64)

    @Environment(\.legadoTheme) private var theme

    let urlString: String?
    var title: String?
    var author: String?
    var width: CGFloat?
    var height: CGFloat?
    var cornerRadius: CGFloat = 8

    init(
        urlString: String?,
        title: String? = nil,
        author: String? = nil,
        width: CGFloat? = nil,
        height: CGFloat? = nil,
        cornerRadius: CGFloat = 8
    ) {
        self.urlString = urlString
        self.title = title
        self.author = author
        self.width = width
        self.height = height
        self.cornerRadius = cornerRadius
    }

    var body: some View {
        // 先用 Color.clear 锁定外框尺寸，再 overlay 填图裁切：防止 Image.resizable() 携带的原始宽高比
        // 反向撑大封面框（否则瘦高/宽图会让同一网格内封面高宽比不一致）。
        Color.clear
            .frame(width: width, height: height)
            .aspectRatio(width == nil && height == nil ? Self.aspectRatio : nil, contentMode: .fit)
            .overlay { content }
            .clipShape(shape)
            .overlay(shape.strokeBorder(theme.separator, lineWidth: 0.5))
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    @ViewBuilder
    private var content: some View {
        if let local = Self.localImage(urlString) {
            Image(uiImage: local)
                .resizable()
                .scaledToFill()
        } else if let url = Self.resolve(urlString) {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                case .empty:
                    placeholder
                case .failure:
                    placeholder
                @unknown default:
                    placeholder
                }
            }
        } else {
            placeholder
        }
    }

    /// 本地封面（TXT/EPUB 导入时落盘的 cover.jpg/png）：绝对路径或 file:// URL。
    static func localImage(_ raw: String?) -> UIImage? {
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        var path = text
        if text.hasPrefix("file://"), let url = URL(string: text) {
            path = url.path
        }
        guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path) else { return nil }
        return UIImage(contentsOfFile: path)
    }

    /// 无封面 / 加载中 / 加载失败时的默认封面：按书名+作者确定性选款，同一本书始终同一款。
    private var placeholder: some View {
        DefaultBookCover(title: title, author: author)
    }

    static func resolve(_ raw: String?) -> URL? {
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        if text.hasPrefix("//") { return URL(string: "https:" + text) }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return nil
        }
        return url
    }
}

// MARK: - Shared book grid

/// 书架与发现页共用的网格参数：自适应最小列宽 100、列间距 16、纵向行距 18（页面左右外边距由 LegadoLayoutMetrics 提供 20）。
enum BookGridMetrics {
    static let minColumnWidth: CGFloat = 100
    static let spacing: CGFloat = 16
    static let rowSpacing: CGFloat = 18

    static var columns: [GridItem] {
        [GridItem(.adaptive(minimum: minColumnWidth), spacing: spacing, alignment: .top)]
    }
}

/// 共享网格容器（不自带水平内边距，由调用方或外层容器统一施加 `LegadoLayoutMetrics.contentHorizontalInset`）。
struct BookGridView<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        LazyVGrid(columns: BookGridMetrics.columns, spacing: BookGridMetrics.rowSpacing) {
            content
        }
    }
}

/// 共享网格卡片外壳：3:4 封面、选择勾选圈与选中描边、左上角角标插槽 + 调用方提供的卡片文字（footer）。
struct BookGridCard<Footer: View, Badge: View>: View {
    @Environment(\.legadoTheme) private var theme

    let urlString: String?
    var title: String?
    var author: String?
    var isSelecting: Bool = false
    var isSelected: Bool = false
    @ViewBuilder var badge: () -> Badge
    @ViewBuilder var footer: () -> Footer

    init(
        urlString: String?,
        title: String? = nil,
        author: String? = nil,
        isSelecting: Bool = false,
        isSelected: Bool = false,
        @ViewBuilder badge: @escaping () -> Badge,
        @ViewBuilder footer: @escaping () -> Footer
    ) {
        self.urlString = urlString
        self.title = title
        self.author = author
        self.isSelecting = isSelecting
        self.isSelected = isSelected
        self.badge = badge
        self.footer = footer
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            BookCoverView(urlString: urlString, title: title, author: author, cornerRadius: 10)
                .overlay(alignment: .topTrailing) {
                    if isSelecting {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(
                                isSelected ? theme.accent : Color.white.opacity(0.9),
                                isSelected ? Color.white : Color.black.opacity(0.35)
                            )
                            .padding(6)
                            .background(Circle().fill(isSelected ? theme.accent : Color.black.opacity(0.25)).padding(4))
                            .padding(4)
                    }
                }
                .overlay(alignment: .topLeading) {
                    badge()
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(isSelected ? theme.accent : Color.clear, lineWidth: 2)
                )
            footer()
        }
    }
}

extension BookGridCard where Badge == EmptyView {
    init(
        urlString: String?,
        title: String? = nil,
        author: String? = nil,
        isSelecting: Bool = false,
        isSelected: Bool = false,
        @ViewBuilder footer: @escaping () -> Footer
    ) {
        self.init(
            urlString: urlString,
            title: title,
            author: author,
            isSelecting: isSelecting,
            isSelected: isSelected,
            badge: { EmptyView() },
            footer: footer
        )
    }
}
