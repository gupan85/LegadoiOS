import SwiftUI
import UIKit
import LegadoUI

/// 书籍封面：异步加载 + 占位图标；支持固定尺寸（列表行）或自适应比例（网格）。
struct BookCoverView: View {
    @Environment(\.legadoTheme) private var theme

    let urlString: String?
    var width: CGFloat?
    var height: CGFloat?
    var cornerRadius: CGFloat = 8

    init(urlString: String?, width: CGFloat? = nil, height: CGFloat? = nil, cornerRadius: CGFloat = 8) {
        self.urlString = urlString
        self.width = width
        self.height = height
        self.cornerRadius = cornerRadius
    }

    var body: some View {
        content
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil, maxHeight: height == nil ? .infinity : nil)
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

    private var placeholder: some View {
        ZStack {
            theme.surfaceElevated
            Image(systemName: "book.closed.fill")
                .font(.title3)
                .foregroundStyle(theme.textSecondary.opacity(0.7))
        }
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
