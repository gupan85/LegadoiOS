import CoreText
import Foundation

/// 阅读器可选字体（对齐 iOS「图书」App 的中文字体集：苹方 / 宋体 / 楷体 / 圆体）。
///
/// - 苹方（PingFang SC）随 iOS 内置，`postScriptName` 为空串，表示沿用系统字体；
/// - 宋体 / 楷体 / 圆体是苹果字体目录中的「按需下载」字体（`com.apple.MobileAsset.Font8`），
///   首次使用需经 `ReaderFontLoader` 联网下载并激活；应用只引用名称，不分发字体文件。
public struct ReaderFontChoice: Identifiable, Hashable, Sendable {
    /// 稳定短标识（用于 UI 测试与调试探针）。
    public let key: String
    /// 界面显示名。
    public let displayName: String
    /// 持久化到 `ReadConfig.textFont` 的字体名；空串 = 系统默认（苹方）。
    public let postScriptName: String
    /// 加粗字重使用的字体名（`nil` 表示仅常规字重）。
    public let boldPostScriptName: String?
    /// 是否随系统内置（无需下载）。
    public let isBuiltIn: Bool

    public var id: String { key }
}

public enum ReaderFontCatalog {
    /// 苹方：系统默认中文字体（`textFont` 为空串时使用）。
    public static let pingfang = ReaderFontChoice(
        key: "pingfang",
        displayName: "苹方",
        postScriptName: "",
        boldPostScriptName: "PingFangSC-Semibold",
        isBuiltIn: true
    )
    /// 宋体（Songti SC）：按需下载。
    public static let songti = ReaderFontChoice(
        key: "songti",
        displayName: "宋体",
        postScriptName: "STSongti-SC-Regular",
        boldPostScriptName: "STSongti-SC-Bold",
        isBuiltIn: false
    )
    /// 楷体（Kaiti SC）：按需下载。
    public static let kaiti = ReaderFontChoice(
        key: "kaiti",
        displayName: "楷体",
        postScriptName: "STKaitiSC-Regular",
        boldPostScriptName: "STKaitiSC-Bold",
        isBuiltIn: false
    )
    /// 圆体（Yuanti SC）：按需下载。
    public static let yuanti = ReaderFontChoice(
        key: "yuanti",
        displayName: "圆体",
        postScriptName: "STYuanti-SC-Regular",
        boldPostScriptName: "STYuanti-SC-Bold",
        isBuiltIn: false
    )

    /// 排版设置「字体」分区的展示顺序。
    public static let choices: [ReaderFontChoice] = [pingfang, songti, kaiti, yuanti]

    /// 按 `ReadConfig.textFont` 解析选项；空串与未知名称都回落到苹方。
    public static func choice(for name: String) -> ReaderFontChoice {
        if name.isEmpty { return pingfang }
        return choices.first { $0.postScriptName == name } ?? pingfang
    }

    /// 是否为目录内名称（空串视为苹方）。
    public static func isKnown(_ name: String) -> Bool {
        name.isEmpty || choices.contains { $0.postScriptName == name }
    }

    /// 该字体名在给定字重下实际应使用的 PostScript 名；未知字体返回 `nil`。
    public static func postScriptName(for name: String, bold: Bool) -> String? {
        if name.isEmpty {
            return bold ? pingfang.boldPostScriptName : "PingFangSC-Regular"
        }
        guard let choice = choices.first(where: { $0.postScriptName == name }) else { return nil }
        if bold, let boldName = choice.boldPostScriptName { return boldName }
        return choice.postScriptName
    }

    /// 当前进程内字体是否已激活可用。
    ///
    /// 缺失字体时 `CTFontCreateWithName` 会回落到 Helvetica，因此通过解析后的
    /// PostScript 名是否与请求名一致判断；调用方需传入规范的 PostScript 名。
    public static func isFontActive(_ postScriptName: String) -> Bool {
        guard !postScriptName.isEmpty else { return true }
        let font = CTFontCreateWithName(postScriptName as CFString, 12, nil)
        return (CTFontCopyPostScriptName(font) as String) == postScriptName
    }

    /// 面向探针/日志的稳定短标识：`pingfang` / `songti` / `kaiti` / `yuanti`，未知字体返回 `custom`。
    public static func probeKey(for name: String) -> String {
        if name.isEmpty { return pingfang.key }
        return choices.first { $0.postScriptName == name }?.key ?? "custom"
    }
}
