import SwiftUI
import LegadoCore
import LegadoUI

/// 应用图标预览：按 `AppIconCatalog` 的配色在代码中绘制（与 AppIcon*.appiconset 资源同风格），
/// 不依赖从资源目录读取桌面图标。
struct AppIconPreviewView: View {
    let option: AppIconOption
    var size: CGFloat = 64

    private var background: Color {
        switch option.id {
        case "night": Color(hex: "#1F2430") ?? .black
        case "jade": Color(hex: "#2F6B4F") ?? .green
        default: Color(hex: "#F7F3E9") ?? .white
        }
    }

    private var glyph: Color {
        switch option.id {
        case "night": Color(hex: "#E8C37A") ?? .yellow
        case "jade": Color(hex: "#FFFFFF") ?? .white
        default: Color(hex: "#7A1F1F") ?? .red
        }
    }

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [background, background.opacity(0.92)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
            )
            .frame(width: size, height: size)
            .overlay(
                Text("讀")
                    .font(.system(size: size * 0.56, weight: .bold, design: .serif))
                    .foregroundStyle(glyph)
            )
            .overlay(
                RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
            )
            .accessibilityHidden(true)
    }
}

/// 应用图标切换页（Phase 9）：主图标「讀」+ 夜读 / 青竹 两个 alternate icon。
struct AppIconView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme

    @State private var applyingID: String?
    @State private var errorMessage: String?

    private var current: AppIconOption { app.currentAppIconOption }

    var body: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    AppIconPreviewView(option: current, size: 72)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(current.name)
                            .font(.headline)
                            .foregroundStyle(theme.textPrimary)
                        Text(current.detail)
                            .font(.caption)
                            .foregroundStyle(theme.textSecondary)
                    }
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("appIcon.current")
            } header: {
                Text("当前图标")
            } footer: {
                if !app.supportsAlternateAppIcons {
                    Text("当前设备不支持切换桌面图标。")
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("appIcon.unsupported")
                }
            }

            Section {
                ForEach(AppIconCatalog.all) { option in
                    Button {
                        apply(option)
                    } label: {
                        row(option)
                    }
                    .buttonStyle(.plain)
                    .disabled(applyingID != nil)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("appIcon.\(option.id)")
                }
            } header: {
                Text("多图标")
            } footer: {
                Text("切换后系统主屏图标更新为所选样式，并在桌面弹出系统确认提示；主图标「讀」为默认品牌图标（米白底暗红字形）。")
            }

            if let errorMessage {
                Section("状态") {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("appIcon.error")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(theme.background)
        .navigationTitle("应用图标")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ option: AppIconOption) -> some View {
        HStack(spacing: 12) {
            AppIconPreviewView(option: option, size: 52)
            VStack(alignment: .leading, spacing: 3) {
                Text(option.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                Text(option.detail)
                    .font(.caption)
                    .foregroundStyle(theme.textSecondary)
            }
            Spacer(minLength: 4)
            if applyingID == option.id {
                ProgressView().controlSize(.small)
            } else if option.id == current.id {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(theme.accent)
                    .accessibilityIdentifier("appIcon.selected")
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private func apply(_ option: AppIconOption) {
        applyingID = option.id
        errorMessage = nil
        Task {
            let error = await app.applyAppIcon(id: option.id)
            applyingID = nil
            if let error { errorMessage = error }
        }
    }
}
