import SwiftUI
import LegadoCore
import LegadoNetwork
import LegadoUI

/// 「我的 → 检查更新」：点击后请求 GitHub Release 并比较版本；不自动联网、不自动下载安装。
struct UpdateCheckView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme

    private enum Phase: Equatable {
        case idle
        case checking
        case result(UpdateCheckResult)
        case failed(String)
    }

    @State private var phase: Phase = .idle

    var body: some View {
        List {
            Section("当前版本") {
                LabeledContent("版本", value: "\(app.currentAppVersion) (\(app.currentBuildNumber))")
                    .accessibilityIdentifier("updates.currentVersion")
                Button {
                    Task { await check() }
                } label: {
                    HStack {
                        Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
                        if phase == .checking {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .accessibilityIdentifier("updates.check")
                .disabled(phase == .checking)
            }

            switch phase {
            case .idle:
                Section {
                    Text("点击「检查更新」后将访问 GitHub Releases 获取最新版本信息；仅展示结果，不会自动下载或安装。")
                        .font(.footnote)
                        .foregroundStyle(theme.textSecondary)
                        .accessibilityIdentifier("updates.idleHint")
                }
            case .checking:
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在检查更新…")
                            .font(.footnote)
                            .foregroundStyle(theme.textSecondary)
                    }
                }
            case .result(let result):
                Section("检查结果") {
                    if result.updateAvailable {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("发现新版本 \(result.latestVersion)")
                                .font(.headline)
                                .foregroundStyle(theme.accent)
                                .accessibilityIdentifier("updates.status")
                            Text("当前版本 \(result.currentVersion)，最新版本 \(result.latestVersion)\(result.isPrerelease ? "（预发布）" : "")")
                                .font(.footnote)
                                .foregroundStyle(theme.textSecondary)
                            Text("发布标题：\(result.releaseTitle)")
                                .font(.footnote)
                                .foregroundStyle(theme.textSecondary)
                            if let date = result.publishedAt {
                                Text("发布时间：\(DiagnosticsView.format(date: date))")
                                    .font(.footnote)
                                    .foregroundStyle(theme.textSecondary)
                            }
                        }
                    } else {
                        Text("当前已是最新版本（\(result.latestVersion)）")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(theme.textPrimary)
                            .accessibilityIdentifier("updates.status")
                    }
                    if !result.releaseNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("更新说明")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(theme.textSecondary)
                            Text(result.releaseNotes)
                                .font(.footnote)
                                .foregroundStyle(theme.textPrimary)
                                .accessibilityIdentifier("updates.releaseNotes")
                        }
                    }
                    if let url = result.releaseURL {
                        Link(destination: url) {
                            Label("打开发布页面", systemImage: "safari")
                        }
                        .accessibilityIdentifier("updates.openRelease")
                    }
                }
            case .failed(let message):
                Section("检查结果") {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("updates.error")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(theme.background)
        .navigationTitle("检查更新")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func check() async {
        phase = .checking
        let checker = UpdateChecker(client: app.httpClient)
        do {
            let result = try await checker.check(currentVersion: app.currentAppVersion)
            phase = .result(result)
        } catch {
            phase = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }
}

#Preview {
    NavigationStack {
        UpdateCheckView().environment(AppEnvironment()).legadoTheme(.light)
    }
}
