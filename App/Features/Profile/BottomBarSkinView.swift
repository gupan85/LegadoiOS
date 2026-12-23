import SwiftUI
import UIKit
import LegadoCore
import LegadoUI

/// 底栏图集皮肤选择页（Phase 9）：5 套内置皮肤（默认玻璃 / 水墨 / 暖纸 / 星夜 / 青竹），
/// 以系统材质 + 渐变 + SF Symbol 纹理绘制，不引入外部图片资源。
struct BottomBarSkinView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme

    private var selectedID: String { app.settings.bottomBarSkin }

    var body: some View {
        List {
            Section {
                ForEach(BottomBarSkinCatalog.all) { skin in
                    Button {
                        app.selectBottomBarSkin(skin.id)
                    } label: {
                        row(skin)
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("bottomBarSkin.\(skin.id)")
                }
            } header: {
                Text("底栏图集皮肤")
            } footer: {
                Text("皮肤作用于底栏材质、底栏上方继续阅读附属条与强调色。默认玻璃保持系统 Liquid Glass 外观；其它皮肤叠加渐变底图与 SF Symbol 纹理。")
            }
            Section("当前皮肤") {
                Text("\(app.bottomBarSkin.name)（\(app.bottomBarSkin.id)）")
                    .font(.footnote)
                    .foregroundStyle(theme.textSecondary)
                    .accessibilityIdentifier("bottomBarSkin.current")
            }
        }
        .scrollContentBackground(.hidden)
        .background(theme.background)
        .navigationTitle("底栏皮肤")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ skin: BottomBarSkin) -> some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(hex: skin.topColor) ?? .gray, Color(hex: skin.bottomColor) ?? .gray],
                        startPoint: .top, endPoint: .bottom
                    )
                )
                .frame(width: 54, height: 40)
                .overlay(
                    Image(systemName: skin.symbolName)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color(hex: skin.accentColor) ?? .primary)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                )
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(skin.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                Text("\(skin.usesGlass ? "玻璃材质" : "实色材质") · 强调 \(skin.accentColor)")
                    .font(.caption)
                    .foregroundStyle(theme.textSecondary)
            }
            Spacer(minLength: 4)
            if skin.id == selectedID {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color(hex: skin.accentColor) ?? theme.accent)
                    .accessibilityIdentifier("bottomBarSkin.selected")
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

/// 把底栏皮肤应用到 `UITabBar`：渐变底图 + 强调色 tint。
/// 默认皮肤还原系统默认外观（不覆盖 Liquid Glass）。
struct BottomBarSkinAppearance: UIViewControllerRepresentable {
    let skin: BottomBarSkin

    func makeUIViewController(context: Context) -> SkinHostController {
        let controller = SkinHostController()
        controller.apply(skin: skin)
        return controller
    }

    func updateUIViewController(_ controller: SkinHostController, context: Context) {
        controller.apply(skin: skin)
    }

    final class SkinHostController: UIViewController {
        private var skin: BottomBarSkin = BottomBarSkinCatalog.skin(id: BottomBarSkinCatalog.defaultID)

        override func loadView() {
            let view = UIView()
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
            self.view = view
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            applyToTabBar()
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            applyToTabBar()
        }

        func apply(skin: BottomBarSkin) {
            self.skin = skin
            applyToTabBar()
        }

        private func applyToTabBar() {
            guard isViewLoaded, let tabBar = findTabBar() else { return }
            guard skin.id != BottomBarSkinCatalog.defaultID else {
                let appearance = UITabBarAppearance()
                appearance.configureWithDefaultBackground()
                tabBar.standardAppearance = appearance
                tabBar.scrollEdgeAppearance = appearance
                return
            }
            let appearance = UITabBarAppearance()
            if skin.usesGlass {
                appearance.configureWithDefaultBackground()
            } else {
                appearance.configureWithOpaqueBackground()
            }
            appearance.backgroundImage = Self.gradientImage(top: skin.topColor, bottom: skin.bottomColor)
            appearance.backgroundColor = UIColor(hexString: skin.topColor)
            if let accent = UIColor(hexString: skin.accentColor) {
                tabBar.tintColor = accent
            }
            tabBar.standardAppearance = appearance
            tabBar.scrollEdgeAppearance = appearance
        }

        private func findTabBar() -> UITabBar? {
            var current: UIViewController? = self
            var guardCount = 0
            while let vc = current, guardCount < 12 {
                if let tabBar = vc.tabBarController?.tabBar { return tabBar }
                if let tabBar = (vc as? UITabBarController)?.tabBar { return tabBar }
                current = vc.parent ?? vc.presentingViewController
                guardCount += 1
            }
            // 兜底：从窗口根控制器向下查找首个可见的 UITabBarController。
            var queue: [UIViewController] = []
            if let root = view.window?.rootViewController { queue.append(root) }
            var visited = 0
            while !queue.isEmpty, visited < 64 {
                let vc = queue.removeFirst()
                visited += 1
                if let tab = vc as? UITabBarController { return tab.tabBar }
                queue.append(contentsOf: vc.children)
                if let presented = vc.presentedViewController { queue.append(presented) }
            }
            return nil
        }

        static func gradientImage(top: String, bottom: String) -> UIImage? {
            let topColor = UIColor(hexString: top) ?? .systemBackground
            let bottomColor = UIColor(hexString: bottom) ?? .secondarySystemBackground
            let size = CGSize(width: 48, height: 96)
            let renderer = UIGraphicsImageRenderer(size: size)
            return renderer.image { context in
                let colors = [topColor.cgColor, bottomColor.cgColor] as CFArray
                let space = CGColorSpaceCreateDeviceRGB()
                guard let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1]) else { return }
                context.cgContext.drawLinearGradient(
                    gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: []
                )
            }
        }
    }
}

extension UIColor {
    /// 解析 `#RRGGBB` / `#AARRGGBB`（失败返回 nil）。
    convenience init?(hexString: String) {
        var value = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6 || value.count == 8, let int = UInt64(value, radix: 16) else { return nil }
        if value.count == 8 {
            self.init(
                red: CGFloat((int >> 24) & 0xFF) / 255, green: CGFloat((int >> 16) & 0xFF) / 255,
                blue: CGFloat((int >> 8) & 0xFF) / 255, alpha: CGFloat(int & 0xFF) / 255
            )
        } else {
            self.init(
                red: CGFloat((int >> 16) & 0xFF) / 255, green: CGFloat((int >> 8) & 0xFF) / 255,
                blue: CGFloat(int & 0xFF) / 255, alpha: 1
            )
        }
    }
}
