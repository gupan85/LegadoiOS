import SwiftUI
import Testing
import UIKit
@testable import LegadoiOS

@Suite("阅读器顶底栏几何")
struct ReaderChromeMetricsTests {

    @Test("iPhone 竖屏：左右 20pt、底距 22pt，底栏与顶栏左右对齐")
    func compactPortrait() {
        let proMax = ReaderChromeMetrics.resolve(
            windowSize: CGSize(width: 440, height: 956),
            safeArea: UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0),
            compactHeight: false
        )
        #expect(proMax.leading == 20)
        #expect(proMax.trailing == 20)
        #expect(proMax.top == 62)
        #expect(proMax.bottom == 22)
        #expect(proMax.barWidth == 400)
        #expect(proMax.barLeading == 20)
        #expect(proMax.barTrailing == 20)

        let regular = ReaderChromeMetrics.resolve(
            windowSize: CGSize(width: 393, height: 852),
            safeArea: UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0),
            compactHeight: false
        )
        #expect(regular.top == 59)
        #expect(regular.bottom == 22)
        #expect(regular.barWidth == 353)
        #expect(regular.barLeading == 20)
    }

    @Test("iPhone 横屏紧凑高度：顶栏避让侧边安全区，底栏封顶 520 居中")
    func compactLandscape() {
        let m = ReaderChromeMetrics.resolve(
            windowSize: CGSize(width: 956, height: 440),
            safeArea: UIEdgeInsets(top: 0, left: 62, bottom: 21, right: 62),
            compactHeight: true
        )
        #expect(m.leading == 78)
        #expect(m.trailing == 78)
        #expect(m.top == 16)
        #expect(m.bottom == 20)
        #expect(m.barWidth == 520)
        #expect(m.barLeading == 218)
        #expect(m.barTrailing == 218)
    }

    @Test("iPad 非紧凑高度横竖屏均封顶 640 居中，边距随宽度档位")
    func ipadTiers() {
        let portrait = ReaderChromeMetrics.resolve(
            windowSize: CGSize(width: 834, height: 1194),
            safeArea: UIEdgeInsets(top: 24, left: 0, bottom: 20, right: 0),
            compactHeight: false
        )
        #expect(portrait.leading == 20)
        #expect(portrait.top == 24)
        #expect(portrait.bottom == 20)
        #expect(portrait.barWidth == 640)
        #expect(portrait.barLeading == 97)
        #expect(portrait.barTrailing == 97)

        let landscape = ReaderChromeMetrics.resolve(
            windowSize: CGSize(width: 1194, height: 834),
            safeArea: UIEdgeInsets(top: 24, left: 0, bottom: 20, right: 0),
            compactHeight: false
        )
        #expect(landscape.leading == 24)
        #expect(landscape.top == 24)
        #expect(landscape.bottom == 20)
        #expect(landscape.barWidth == 640)
        #expect(landscape.barLeading == 277)
        #expect(landscape.barTrailing == 277)
    }

    @Test("折叠屏外屏侧边摄像头：右侧按安全区避让，底栏在可用区居中")
    func foldedOuterCameraOnTrailingEdge() {
        let m = ReaderChromeMetrics.resolve(
            windowSize: CGSize(width: 412, height: 892),
            safeArea: UIEdgeInsets(top: 16, left: 0, bottom: 32, right: 56),
            compactHeight: false
        )
        #expect(m.leading == 20)
        #expect(m.trailing == 72)
        #expect(m.top == 16)
        #expect(m.bottom == 20)
        #expect(m.barWidth == 320)
        #expect(m.barLeading == 20)
        #expect(m.barTrailing == 72)
    }

    @Test("底栏圆角：默认四角 34，仅微圆角（<20pt）的屏幕下角跟随屏幕")
    func bottomBarCornerRadiiRules() {
        #expect(ReaderChromeMetrics.bottomBarCornerRadii() == .init(
            topLeading: 34, topTrailing: 34, bottomLeading: 34, bottomTrailing: 34
        ))

        let microLeading = RectangleCornerInsets(
            topLeading: CGSize(width: 62, height: 62),
            topTrailing: CGSize(width: 62, height: 62),
            bottomLeading: CGSize(width: 8, height: 8),
            bottomTrailing: CGSize(width: 44, height: 44)
        )
        #expect(ReaderChromeMetrics.bottomBarCornerRadii(containerCorners: microLeading) == .init(
            topLeading: 34, topTrailing: 34, bottomLeading: 8, bottomTrailing: 34
        ))

        let boundary = RectangleCornerInsets(
            topLeading: .zero,
            topTrailing: .zero,
            bottomLeading: CGSize(width: 20, height: 20),
            bottomTrailing: CGSize(width: 0, height: 0)
        )
        #expect(ReaderChromeMetrics.bottomBarCornerRadii(containerCorners: boundary) == .init(
            topLeading: 34, topTrailing: 34, bottomLeading: 34, bottomTrailing: 2
        ))
    }
}
