import SwiftUI
import LegadoUI

/// 无封面书籍的默认封面：8 款低饱和「素面纸感」模板（3:4 纯矢量绘制）。
/// 按书名 + 作者的稳定哈希确定性选款，同一本书始终显示同一款，不占图片资源。
struct DefaultBookCover: View {
    private let title: String
    private let author: String
    private let style: DefaultCoverStyle

    /// 小于该宽度（如列表行 48×64）不排字，只保留底色与小标记。
    private static let textMinimumWidth: CGFloat = 72

    init(title: String?, author: String?) {
        let normalizedTitle = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedAuthor = (author ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = normalizedTitle
        self.author = normalizedAuthor
        self.style = DefaultCoverStyle.forSeed("\(normalizedTitle)|\(normalizedAuthor)")
    }

    var body: some View {
        GeometryReader { proxy in
            let design = DefaultCoverStyle.designSize
            let scale = min(proxy.size.width / design.width, proxy.size.height / design.height)
            ZStack(alignment: .topLeading) {
                style.background
                Group {
                    if proxy.size.width >= Self.textMinimumWidth {
                        fullLayout
                    } else {
                        compactLayout
                    }
                }
                .frame(width: design.width, height: design.height, alignment: .topLeading)
                .scaleEffect(scale, anchor: .topLeading)
                // scaleEffect 不改布局尺寸，补一层实际尺寸外框，避免 240×320 设计画布溢出并污染无障碍 frame。
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            }
            .accessibilityHidden(true)
        }
    }

    // MARK: - Full layout (design space 240×320)

    @ViewBuilder
    private var fullLayout: some View {
        switch style.layout {
        case .leftTop:
            VStack(alignment: .leading, spacing: 0) {
                rule(style.sub, width: 24)
                Spacer().frame(height: 16)
                titleText(alignment: .leading)
                Spacer(minLength: 8)
                authorText(alignment: .leading)
            }
            .padding(.horizontal, 24)
            .padding(.top, 44)
            .padding(.bottom, 16)
        case .leftDot:
            VStack(alignment: .leading, spacing: 0) {
                Circle()
                    .fill(style.ink.opacity(0.55))
                    .frame(width: 8, height: 8)
                Spacer().frame(height: 16)
                titleText(alignment: .leading)
                Spacer(minLength: 8)
                authorText(alignment: .leading)
            }
            .padding(.horizontal, 24)
            .padding(.top, 42)
            .padding(.bottom, 16)
        case .leftBar:
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 14) {
                    Rectangle()
                        .fill(style.sub)
                        .frame(width: 2, height: 44)
                    titleText(alignment: .leading)
                }
                Spacer(minLength: 8)
                authorText(alignment: .leading)
            }
            .padding(.horizontal, 24)
            .padding(.top, 48)
            .padding(.bottom, 16)
        case .center:
            VStack(spacing: 0) {
                rule(style.sub, width: 28)
                Spacer(minLength: 0)
                titleText(alignment: .center)
                Spacer(minLength: 0)
                authorText(alignment: .center)
            }
            .padding(.horizontal, 28)
            .padding(.top, 47)
            .padding(.bottom, 16)
        case .centerRule:
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                titleText(alignment: .center)
                Spacer().frame(height: 16)
                rule(style.sub, width: 28)
                Spacer(minLength: 0)
                authorText(alignment: .center)
            }
            .padding(.horizontal, 28)
            .padding(.top, 40)
            .padding(.bottom, 16)
        case .topBottom:
            VStack(spacing: 0) {
                rule(style.sub, width: 28)
                Spacer(minLength: 0)
                titleText(alignment: .center)
                Spacer(minLength: 0)
                rule(style.sub, width: 28)
                Spacer().frame(height: 12)
                authorText(alignment: .center)
            }
            .padding(.horizontal, 28)
            .padding(.top, 49)
            .padding(.bottom, 16)
        }
    }

    private func rule(_ color: Color, width: CGFloat) -> some View {
        Rectangle()
            .fill(color)
            .frame(width: width, height: 1.5)
    }

    private func titleText(alignment: TextAlignment) -> some View {
        Text(title)
            .font(.system(size: 34, weight: .bold, design: .serif))
            .foregroundStyle(style.ink)
            .lineLimit(2)
            .minimumScaleFactor(0.6)
            .multilineTextAlignment(alignment)
            .frame(maxWidth: .infinity, alignment: alignment == .leading ? .leading : .center)
    }

    @ViewBuilder
    private func authorText(alignment: TextAlignment) -> some View {
        if !author.isEmpty {
            Text("\(author) 著")
                .font(.system(size: 12))
                .tracking(2)
                .foregroundStyle(style.sub)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, alignment: alignment == .leading ? .leading : .center)
        }
    }

    // MARK: - Compact layout (no text)

    @ViewBuilder
    private var compactLayout: some View {
        let isLeading = style.layout == .leftTop || style.layout == .leftBar || style.layout == .leftDot
        Group {
            if style.layout == .leftDot {
                Circle().fill(style.ink.opacity(0.55)).frame(width: 16, height: 16)
            } else {
                Rectangle().fill(style.sub).frame(width: 44, height: 6)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isLeading ? .topLeading : .top)
        .padding(isLeading ? 20 : 0)
        .padding(.top, isLeading ? 0 : 28)
    }
}

/// 默认封面的 8 款固定配色与排版变体（与设计稿 v2 一致）。
struct DefaultCoverStyle {
    enum Layout {
        case leftTop, center, leftDot, centerRule, leftBar, topBottom
    }

    let layout: Layout
    let background: Color
    let ink: Color
    let sub: Color

    private init(layout: Layout, background: String, ink: String, sub: String) {
        self.layout = layout
        self.background = Color(hex: background) ?? .gray
        self.ink = Color(hex: ink) ?? .gray
        self.sub = Color(hex: sub) ?? .gray
    }

    static let designSize = CGSize(width: 240, height: 320)

    static let all: [DefaultCoverStyle] = [
        DefaultCoverStyle(layout: .leftTop, background: "#F2EDE3", ink: "#35332E", sub: "#8C8577"),
        DefaultCoverStyle(layout: .center, background: "#E7DFCE", ink: "#433D33", sub: "#938872"),
        DefaultCoverStyle(layout: .leftDot, background: "#D8DFD5", ink: "#344038", sub: "#7F8C82"),
        DefaultCoverStyle(layout: .centerRule, background: "#D4DCE1", ink: "#2E3944", sub: "#7D8A94"),
        DefaultCoverStyle(layout: .leftBar, background: "#E5D8D4", ink: "#463633", sub: "#97847F"),
        DefaultCoverStyle(layout: .topBottom, background: "#E0D4C1", ink: "#42392D", sub: "#93856F"),
        DefaultCoverStyle(layout: .leftTop, background: "#2F3C37", ink: "#EDE7DA", sub: "#A9B5AD"),
        DefaultCoverStyle(layout: .center, background: "#2C3543", ink: "#ECE8DE", sub: "#A7B0BC"),
    ]

    static func forSeed(_ seed: String) -> DefaultCoverStyle {
        all[styleIndex(forSeed: seed)]
    }

    /// FNV-1a 取模选款：不能用 Swift 自带 Hasher（每次进程启动随机化），否则同一本书每次打开款式会变。
    static func styleIndex(forSeed seed: String) -> Int {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in seed.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return Int(hash % UInt64(all.count))
    }
}
