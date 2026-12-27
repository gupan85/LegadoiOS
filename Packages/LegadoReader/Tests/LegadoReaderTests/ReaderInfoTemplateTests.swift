import Testing
import Foundation
@testable import LegadoReader
import LegadoCore

@Suite("页眉页脚模板与边距联动")
struct ReaderInfoTemplateTests {

    private func values(battery: Int = 85) -> ReaderInfoValues {
        ReaderInfoValues(
            bookName: "测试样书", chapterTitle: "第一章 山雨欲来", time: "09:30",
            battery: battery, page: "3", totalPages: "12", readProgress: "5.0%",
            chapter: "2", totalChapters: "12"
        )
    }

    @Test("变量替换：书名/章节/时间/电量/页码/进度等")
    func parsePlaceholders() {
        let template = "{书名} · {章节} · {页码}/{总页数} {阅读进度} {章节序号}/{章节总数} {时间} {电量}"
        let parts = ReaderInfoTemplate.parse(template, values: values())
        #expect(parts == [.text("测试样书 · 第一章 山雨欲来 · 3/12 5.0% 2/12 09:30 85%")])

        // 电量裁剪到 0...100
        #expect(ReaderInfoTemplate.parse("{电量}", values: values(battery: 150)) == [.text("100%")])
        #expect(ReaderInfoTemplate.parse("{电量}", values: values(battery: -5)) == [.text("0%")])
    }

    @Test("电量图标、网络图标与数值图标解析为内联片段")
    func parseBatteryParts() {
        let parts = ReaderInfoTemplate.parse("{时间} {电量图标} {电量图标数值}", values: values(battery: 42))
        #expect(parts == [
            .text("09:30 "),
            .batteryIcon(level: 42, showLevel: false),
            .text(" "),
            .batteryIcon(level: 42, showLevel: true)
        ])
        #expect(ReaderInfoTemplate.parse("", values: values()).isEmpty)
        #expect(ReaderInfoTemplate.parse("纯文本", values: values()) == [.text("纯文本")])

        var networkValues = values()
        networkValues.network = .cellular
        #expect(ReaderInfoTemplate.parse("{时间}  {网络图标}  {电量图标}", values: networkValues) == [
            .text("09:30  "),
            .networkIcon(.cellular),
            .text("  "),
            .batteryIcon(level: 85, showLevel: false)
        ])
        #expect(ReaderNetworkKind.resolve(satisfied: false, usesWiFi: true, usesCellular: true) == .none)
        #expect(ReaderNetworkKind.resolve(satisfied: true, usesWiFi: true, usesCellular: true) == .wifi)
        #expect(ReaderNetworkKind.resolve(satisfied: true, usesWiFi: false, usesCellular: true) == .cellular)
        #expect(ReaderNetworkKind.resolve(satisfied: true, usesWiFi: false, usesCellular: false) == .none)
    }

    @Test("未知变量、嵌套花括号与未闭合花括号按字面量保留")
    func literalEdgeCases() {
        #expect(ReaderInfoTemplate.parse("{{书名}}", values: values()) == [.text("{{书名}}")])
        #expect(ReaderInfoTemplate.parse("{未知} {书名}", values: values()) == [.text("{未知} 测试样书")])
        #expect(ReaderInfoTemplate.parse("{未闭合", values: values()) == [.text("{未闭合")])
        #expect(ReaderInfoTemplate.parse("{a{b}c}", values: values()) == [.text("{a{b}c}")])
        #expect(ReaderInfoTemplate.placeholders.count == 12)
        #expect(Set(ReaderInfoTemplate.placeholders).count == 12)
    }

    @Test("旧版 ReadTip 映射与模板优先级")
    func legacyMappingAndEffective() {
        #expect(ReaderInfoTemplate.fromLegacy(.none) == "")
        #expect(ReaderInfoTemplate.fromLegacy(.bookName) == "{书名}")
        #expect(ReaderInfoTemplate.fromLegacy(.chapterTitle) == "{章节}")
        #expect(ReaderInfoTemplate.fromLegacy(.time) == "{时间}")
        #expect(ReaderInfoTemplate.fromLegacy(.battery) == "{电量图标}")
        #expect(ReaderInfoTemplate.fromLegacy(.batteryPercentage) == "{电量}")
        #expect(ReaderInfoTemplate.fromLegacy(.page) == "{页码}/{总页数}")
        #expect(ReaderInfoTemplate.fromLegacy(.totalProgress) == "{阅读进度}")
        #expect(ReaderInfoTemplate.fromLegacy(.pageAndTotal) == "{页码}/{总页数}  {阅读进度}")
        #expect(ReaderInfoTemplate.fromLegacy(.totalProgress1) == "{章节序号}/{章节总数}")
        #expect(ReaderInfoTemplate.fromLegacy(.timeBattery) == "{时间}  {电量图标}")
        #expect(ReaderInfoTemplate.fromLegacy(.timeBatteryPercentage) == "{时间} {电量}")

        // 模板非 nil 优先（含空串隐藏槽位）；nil 回退旧版枚举
        #expect(ReaderInfoTemplate.effective(template: nil, legacy: .time) == "{时间}")
        #expect(ReaderInfoTemplate.effective(template: "{书名}", legacy: .time) == "{书名}")
        #expect(ReaderInfoTemplate.effective(template: "", legacy: .time) == "")

        var config = ReadConfig()
        config.tipHeaderLeftTemplate = "{书名}·{章节序号}"
        config.tipHeaderMiddleTemplate = ""
        let slots = ReaderInfoTemplate.slots(for: config)
        // 默认旧版：左=时间(2)、中=无(0)、右=电量图标(3)；页脚左=章节(1)、中=书名(7)、右=页码/进度(6)
        #expect(slots.header == ["{书名}·{章节序号}", "", "{电量图标}"])
        #expect(slots.footer == ["{章节}", "{书名}", "{页码}/{总页数}  {阅读进度}"])
    }

    @Test("按设备是否隐藏系统状态栏给出默认页眉：Duo 默认含网络图标，直板默认隐藏")
    func defaultHeaderTemplatesByDevice() {
        let defaults = ReadConfig()
        #expect(ReaderInfoTemplate.defaultHeaderTemplates(for: defaults, hidesSystemStatusBar: false).isEmpty)
        #expect(ReaderInfoTemplate.defaultHeaderTemplates(for: defaults, hidesSystemStatusBar: true) == [
            "{章节}", "", "{时间}  {网络图标}  {电量图标}"
        ])
        // 用户开启页眉后，无论是否隐藏系统状态栏都使用用户配置的槽位
        var custom = ReadConfig()
        custom.headerMode = 0
        custom.tipHeaderLeftTemplate = "{书名}"
        #expect(ReaderInfoTemplate.defaultHeaderTemplates(for: custom, hidesSystemStatusBar: true) == [
            "{书名}", "", "{电量图标}"
        ])
    }

    @Test("旧版页脚中间槽位为「无」时迁移为书名；自定义页脚不迁移")
    func legacyFooterMiddleMigration() {
        var legacy = ReadConfig()
        legacy.tipFooterMiddle = ReadTip.none.rawValue
        let migrated = legacy.migrateLegacyFooterMiddleToBookName()
        #expect(migrated)
        #expect(legacy.tipFooterMiddle == ReadTip.bookName.rawValue)
        let migratedAgain = legacy.migrateLegacyFooterMiddleToBookName()
        #expect(!migratedAgain)

        var custom = ReadConfig()
        custom.tipFooterMiddle = ReadTip.none.rawValue
        custom.tipFooterMiddleTemplate = ""
        let customChanged = custom.migrateLegacyFooterMiddleToBookName()
        #expect(!customChanged)
        #expect(custom.tipFooterMiddle == ReadTip.none.rawValue)
    }

    @Test("ReadConfig 新增字段的编解码与默认值")
    func configCodable() throws {
        let bare = try JSONDecoder().decode(ReadConfig.self, from: Data("{}".utf8))
        #expect(bare.paddingTopBottomLinked == true)
        #expect(bare.tipHeaderLeftTemplate == nil)
        #expect(bare.tipFooterRightTemplate == nil)

        let partial = try JSONDecoder().decode(
            ReadConfig.self,
            from: Data(#"{"paddingTopBottomLinked":false,"tipHeaderLeftTemplate":"{书名}","tipTextSize":15}"#.utf8)
        )
        #expect(partial.paddingTopBottomLinked == false)
        #expect(partial.tipHeaderLeftTemplate == "{书名}")
        #expect(partial.tipHeaderMiddleTemplate == nil)
        #expect(partial.tipTextSize == 15)

        var config = ReadConfig()
        config.paddingTopBottomLinked = false
        config.headerPaddingTop = 12
        config.headerPaddingBottom = 4
        config.footerPaddingTop = 8
        config.footerPaddingBottom = 2
        config.tipHeaderLeftTemplate = "{书名}"
        config.tipHeaderMiddleTemplate = "{章节}"
        config.tipHeaderRightTemplate = "{时间} {电量图标}"
        config.tipFooterLeftTemplate = "{章节序号}/{章节总数}"
        config.tipFooterMiddleTemplate = ""
        config.tipFooterRightTemplate = "{阅读进度}"
        config.tipTextSize = 14
        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(ReadConfig.self, from: data)
        #expect(decoded == config)
    }

    @Test("页眉页脚高度、上下边距与正文区域联动")
    func geometryLinkage() {
        let size = CGSize(width: 393, height: 852)
        let insets = ReaderInsets(top: 59, bottom: 34, left: 0, right: 0)
        var headerConfig = ReadConfig()
        headerConfig.headerMode = 0
        let base = ReaderLayoutPlan.resolve(config: headerConfig, pageSize: size, insets: insets).geometry
        // 页眉 0+0+18+0=18；页脚 6+6+18+1=31；正文高 = 852-59-34-6-6-18-31 = 698
        #expect(base.headerHeight == CGFloat(18))
        #expect(base.footerHeight == CGFloat(31))
        #expect(base.contentHeight == CGFloat(698))
        // 正文起点 = 安全区 59 + 正文上边距 6 + 页眉高 18
        #expect(base.contentOriginY == CGFloat(83))
        // 正文不与页眉/页脚重叠，且页眉下沿 + 正文上边距 = 正文起点
        #expect(base.headerRect().maxY + base.paddingTop == base.contentRect().minY)
        #expect(base.contentRect().maxY == base.footerRect().minY)

        // 隐藏页眉：正文上移 18 且可用高度增加 18
        var noHeader = headerConfig
        noHeader.headerMode = 2
        let g1 = ReaderLayoutPlan.resolve(config: noHeader, pageSize: size, insets: insets).geometry
        #expect(g1.headerHeight == CGFloat(0))
        #expect(g1.contentOriginY == base.contentOriginY - base.headerHeight)
        #expect(g1.contentHeight == base.contentHeight + base.headerHeight)

        // 隐藏页脚：正文底部多出页脚高度
        var noFooter = headerConfig
        noFooter.footerMode = 1
        let g2 = ReaderLayoutPlan.resolve(config: noFooter, pageSize: size, insets: insets).geometry
        #expect(g2.footerHeight == CGFloat(0))
        #expect(g2.contentHeight == base.contentHeight + base.footerHeight)
        #expect(g2.contentRect().maxY == size.height - insets.bottom - g2.paddingBottom)

        // 页眉内边距 / 分割线变化联动正文起点与高度
        var padded = headerConfig
        padded.headerPaddingTop = 10
        padded.headerPaddingBottom = 4
        padded.showHeaderLine = true
        let g3 = ReaderLayoutPlan.resolve(config: padded, pageSize: size, insets: insets).geometry
        #expect(g3.headerHeight == CGFloat(10 + 4 + 18 + 1))
        #expect(g3.contentOriginY == insets.top + g3.paddingTop + g3.headerHeight)
        #expect(g3.contentHeight == base.contentHeight - (g3.headerHeight - base.headerHeight))

        // 页眉页脚字号与内边距同时变化：高度增加、正文高度减少
        var biggerTips = headerConfig
        biggerTips.tipTextSize = 18
        biggerTips.headerPaddingTop = 5
        biggerTips.headerPaddingBottom = 5
        biggerTips.footerPaddingTop = 5
        biggerTips.footerPaddingBottom = 5
        let g4 = ReaderLayoutPlan.resolve(config: biggerTips, pageSize: size, insets: insets).geometry
        #expect(g4.headerHeight == CGFloat(5 + 5 + 27))
        #expect(g4.footerHeight == CGFloat(5 + 5 + 27 + 1))
        #expect(g4.contentHeight < base.contentHeight)

        // 正文上下边距变化：起点下移、可用高度相应减少
        var bodyPadding = headerConfig
        bodyPadding.paddingTop = 20
        bodyPadding.paddingBottom = 2
        let g5 = ReaderLayoutPlan.resolve(config: bodyPadding, pageSize: size, insets: insets).geometry
        #expect(g5.contentOriginY == insets.top + 20 + g5.headerHeight)
        #expect(g5.contentHeight == CGFloat(688))
    }

    @Test("隐藏系统状态栏且关闭页脚：仍保留自绘系统页眉带，Duo 内屏上下边距保持对称")
    func systemHeaderSymmetry() {
        let size = CGSize(width: 669, height: 951)
        let insets = ReaderInsets(top: 34, bottom: 34, left: 0, right: 0)
        var footerOff = ReadConfig()
        footerOff.headerMode = 2
        footerOff.footerMode = 1
        let off = ReaderLayoutPlan.resolve(
            config: footerOff, pageSize: size, insets: insets,
            symmetricHeaderFooter: true, requiresSystemHeader: true
        ).geometry
        // 默认页眉内边距 0+0 + 行高 18 = 18；页脚关闭时对称留白 18pt，且不绘制页脚分割线。
        #expect(off.headerHeight == 18)
        #expect(off.footerHeight == 18)
        #expect(off.headerVisible)
        #expect(!off.showFooterLine)
        #expect(off.contentOriginY == off.insets.top + off.paddingTop + off.headerHeight)
        #expect(size.height - off.contentRect().maxY == off.insets.bottom + off.paddingBottom + off.footerHeight)

        // 默认 Duo 配置（页眉关闭、页脚开启）：页眉带与页脚带等高 31pt。
        var footerOn = ReadConfig()
        footerOn.headerMode = 2
        footerOn.footerMode = 0
        let on = ReaderLayoutPlan.resolve(
            config: footerOn, pageSize: size, insets: insets,
            symmetricHeaderFooter: true, requiresSystemHeader: true
        ).geometry
        #expect(on.headerHeight == 31)
        #expect(on.footerHeight == 31)
        #expect(on.contentOriginY == on.insets.top + on.paddingTop + on.headerHeight)
        #expect(size.height - on.contentRect().maxY == on.insets.bottom + on.paddingBottom + on.footerHeight)

        // 非沉浸场景（不隐藏系统状态栏）：关闭页脚后不额外撑出页眉/页脚带。
        let slab = ReaderLayoutPlan.resolve(config: footerOff, pageSize: size, insets: insets).geometry
        #expect(slab.headerHeight == 0)
        #expect(slab.footerHeight == 0)
    }
}
