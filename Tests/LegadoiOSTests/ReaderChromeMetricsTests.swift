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

    @Test("iPhone 横屏紧凑高度：顶栏避让侧边安全区，底栏封顶 460 居中")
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
        #expect(m.barWidth == 460)
        #expect(m.barLeading == 248)
        #expect(m.barTrailing == 248)
    }

    @Test("横屏紧凑底栏槽位预算：扣除两侧对称固定槽与按钮后 Slider 剩余 176pt")
    func compactLandscapeSlotBudget() {
        // ReaderBottomBarSurface 紧凑高度水平内边距为左右各 12pt
        let innerWidth = ReaderChromeMetrics.compactBarMaxWidth - 24
        let fixedSlots = 2 * (ReaderChromeMetrics.compactSideSlotWidth + ReaderChromeMetrics.stepButtonWidth)
        let gaps = 4 * ReaderChromeMetrics.compactProgressSpacing
        #expect(innerWidth - fixedSlots - gaps == 176)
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

    @Test("底栏圆角：默认四角 34，仅微圆角（<20pt）的屏幕下角跟随屏幕；外屏强制四角统一")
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
        // 外屏：不跟随容器左下微圆角，四角统一 34pt。
        #expect(ReaderChromeMetrics.bottomBarCornerRadii(containerCorners: microLeading, uniform: true) == .init(
            topLeading: 34, topTrailing: 34, bottomLeading: 34, bottomTrailing: 34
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

    @Test("底栏纵向节奏：章节页码顶距 16pt = 底部内边距 11pt + 工具按钮下内边距 5pt；章节页码内缩 8pt")
    func bottomBarVerticalRhythm() {
        #expect(ReaderChromeMetrics.surfaceTopPadding == 16)
        #expect(ReaderChromeMetrics.surfaceBottomPadding == 11)
        #expect(ReaderChromeMetrics.toolButtonVerticalPadding == 5)
        #expect(ReaderChromeMetrics.surfaceTopPadding == ReaderChromeMetrics.surfaceBottomPadding + ReaderChromeMetrics.toolButtonVerticalPadding)
        #expect(ReaderChromeMetrics.progressSideInset == 8)
    }

    @Test("Duo 外屏沉浸：顶栏移到摄像头下方且右侧不留白，底栏按整屏居中；内屏顶栏仍在顶部")
    func outerDisplayImmersiveChrome() {
        // Duo 外屏 466×678，摄像头/右侧系统栏安全区 84pt，状态栏隐藏。
        let outer = ReaderChromeMetrics.resolve(
            windowSize: CGSize(width: 466, height: 678),
            safeArea: UIEdgeInsets(top: 0, left: 0, bottom: 34, right: 84),
            compactHeight: false,
            statusBarHidden: true,
            outerDisplay: true
        )
        #expect(outer.top == 70) // 摄像头底缘约 63pt：顶栏按钮从页眉带下方 70pt 起，右侧不再避让摄像头安全区
        #expect(outer.leading == 20)
        #expect(outer.trailing == 20)
        #expect(outer.bottom == 22)
        #expect(outer.barWidth == 426)
        #expect(outer.barLeading == 20)
        #expect(outer.barTrailing == 20)

        // 外屏若状态栏未隐藏，底栏仍避让右侧 84pt 安全区，但顶栏仍在摄像头下方并铺到右侧 20pt 边距。
        let visibleStatusBar = ReaderChromeMetrics.resolve(
            windowSize: CGSize(width: 466, height: 678),
            safeArea: UIEdgeInsets(top: 0, left: 0, bottom: 34, right: 84),
            compactHeight: false,
            statusBarHidden: false,
            outerDisplay: true
        )
        #expect(visibleStatusBar.top == 70)
        #expect(visibleStatusBar.leading == 20)
        #expect(visibleStatusBar.trailing == 20)
        #expect(visibleStatusBar.barWidth == 346)
        #expect(visibleStatusBar.barLeading == 20)
        #expect(visibleStatusBar.barTrailing == 100)

        // Duo 内屏：非外屏模式，顶栏仍保持在顶部（安全区顶部或最小 16pt），不套用外屏 70pt 规则。
        let inner = ReaderChromeMetrics.resolve(
            windowSize: CGSize(width: 669, height: 951),
            safeArea: UIEdgeInsets(top: 24, left: 0, bottom: 34, right: 0),
            compactHeight: false,
            statusBarHidden: false,
            outerDisplay: false
        )
        #expect(inner.top == 24)
        #expect(inner.leading == 20)
        #expect(inner.trailing == 20)

        let innerNoStatusBar = ReaderChromeMetrics.resolve(
            windowSize: CGSize(width: 669, height: 951),
            safeArea: UIEdgeInsets(top: 0, left: 0, bottom: 34, right: 0),
            compactHeight: false,
            statusBarHidden: true,
            outerDisplay: false
        )
        #expect(innerNoStatusBar.top == 16)
    }
}

@Suite("全 App 横竖屏策略（hinge 判定）")
struct InterfaceOrientationPolicyTests {

    @Test("iPad 恒允许旋转横屏")
    func ipadAllowsLandscape() {
        #expect(InterfaceOrientationPolicy.allowsLandscape(idiom: .pad, hingeAvailable: false, isFolded: false))
        #expect(InterfaceOrientationPolicy.mask(idiom: .pad, hingeAvailable: false, isFolded: false) == .all)
        #expect(InterfaceOrientationPolicy.mask(idiom: .pad, hingeAvailable: true, isFolded: true) == .all)
    }

    @Test("Duo 内屏（有铰链且未闭合）允许横屏，不含倒置竖屏")
    func duoInnerAllowsLandscape() {
        #expect(InterfaceOrientationPolicy.allowsLandscape(idiom: .phone, hingeAvailable: true, isFolded: false))
        #expect(InterfaceOrientationPolicy.mask(idiom: .phone, hingeAvailable: true, isFolded: false) == .allButUpsideDown)
    }

    @Test("Duo 外屏（铰链闭合）与直板 iPhone（无铰链）均锁竖屏")
    func outerAndSlabLockedPortrait() {
        #expect(InterfaceOrientationPolicy.mask(idiom: .phone, hingeAvailable: true, isFolded: true) == .portrait)
        #expect(!InterfaceOrientationPolicy.allowsLandscape(idiom: .phone, hingeAvailable: true, isFolded: true))
        #expect(InterfaceOrientationPolicy.mask(idiom: .phone, hingeAvailable: false, isFolded: false) == .portrait)
        #expect(!InterfaceOrientationPolicy.allowsLandscape(idiom: .phone, hingeAvailable: false, isFolded: false))
    }

    @Test("DevicePosture：由铰链回调更新能力与折叠态，外屏判定仅在铰链闭合时成立")
    @MainActor
    func devicePostureTransitions() {
        let posture = DevicePosture()
        #expect(!posture.hingeAvailable && !posture.isFolded && !posture.isOuterDisplay)

        posture.apply(hingeAvailable: true, isFolded: false)
        #expect(posture.hingeAvailable && !posture.isFolded && !posture.isOuterDisplay)

        posture.apply(hingeAvailable: true, isFolded: true)
        #expect(posture.hingeAvailable && posture.isFolded && posture.isOuterDisplay)

        posture.apply(hingeAvailable: true, isFolded: false)
        #expect(posture.hingeAvailable && !posture.isOuterDisplay)

        posture.apply(hingeAvailable: false, isFolded: false)
        #expect(!posture.hingeAvailable && !posture.isFolded && !posture.isOuterDisplay)
    }
}
