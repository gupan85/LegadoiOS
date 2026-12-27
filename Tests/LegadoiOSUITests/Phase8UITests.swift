import XCTest
import UIKit

/// Phase 8 UI：四种本地格式样书导入、PDF 阅读缩放/大纲/页码定位/进度恢复、EPUB 多级目录与 MOBI/UMD 冒烟。
final class Phase8UITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testPhase8PDFImportZoomOutlinePageJumpAndRestore() throws {
        let app = launchFreshImportingFormats()
        attachScreenshot(named: "phase8-01-imported-formats")

        let card = app.buttons["bookshelf.book.灯塔与海"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 8), "书架未显示《灯塔与海》")
        card.tap()

        let status = anyElement(in: app, id: "pdf.status")
        XCTAssertTrue(waitForLabel(status, contains: "pdf.p1/5.z100", timeout: 20), "PDF 阅读器未就绪")
        let pdfView = anyElement(in: app, id: "pdf.view")
        XCTAssertTrue(pdfView.waitForExistence(timeout: 5), "PDF 渲染视图未出现")
        attachScreenshot(named: "phase8-02-pdf-reader")

        // 顶栏：返回圆钮 + 大纲/页码胶囊；底栏：文件名 + 页码 + 滑杆两侧翻页按钮；不再有缩放按钮。
        XCTAssertTrue(anyElement(in: app, id: "pdf.back").waitForExistence(timeout: 5), "缺少返回按钮")
        XCTAssertTrue(anyElement(in: app, id: "pdf.outline").exists, "缺少大纲按钮")
        XCTAssertTrue(anyElement(in: app, id: "pdf.pageJump").exists, "缺少页码按钮")
        let fileName = anyElement(in: app, id: "pdf.fileName")
        XCTAssertTrue(waitForLabel(fileName, contains: "灯塔与海", timeout: 5), "底栏左侧应显示文件名")
        let pageLabel = anyElement(in: app, id: "pdf.pageLabel")
        XCTAssertTrue(waitForLabel(pageLabel, contains: "1/5", timeout: 4), "PDF 页码标签未更新")
        for removed in ["pdf.zoomIn", "pdf.zoomOut", "pdf.zoomReset"] {
            XCTAssertFalse(anyElement(in: app, id: removed).exists, "PDF 底栏不应再有缩放按钮 \(removed)")
        }

        // 点击页面切换顶底栏显隐；再点恢复，过程中不出现遮罩拦截。
        pdfView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(waitForGone(anyElement(in: app, id: "pdf.next"), timeout: 4), "点击页面后底栏应隐藏")
        XCTAssertTrue(waitForGone(anyElement(in: app, id: "pdf.back"), timeout: 4), "点击页面后顶栏应隐藏")
        XCTAssertTrue(pdfView.exists, "隐藏顶底栏后 PDF 视图应保持可见")
        pdfView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(anyElement(in: app, id: "pdf.next").waitForExistence(timeout: 4), "再次点击页面后底栏应恢复")
        XCTAssertTrue(anyElement(in: app, id: "pdf.back").waitForExistence(timeout: 4), "再次点击页面后顶栏应恢复")

        let next = anyElement(in: app, id: "pdf.next")
        next.tap()
        XCTAssertTrue(waitForLabel(status, contains: "pdf.p2/5.z100", timeout: 5), "PDF 下一页未推进")

        // 缩放按钮已下线：双指缩放由 PDFKit 处理，倍率回写进度探针。
        pdfView.pinch(withScale: 1.5, velocity: 1)
        XCTAssertTrue(waitForZoomChange(from: 100, in: status, timeout: 6), "双指缩放后缩放倍率未同步")
        let zoomedZoom = currentZoom(in: status.label) ?? 100
        XCTAssertNotEqual(zoomedZoom, 100, "双指缩放后缩放倍率应变化")

        let outline = anyElement(in: app, id: "pdf.outline")
        outline.tap()
        XCTAssertTrue(app.navigationBars["PDF 大纲 · 共 6 项"].waitForExistence(timeout: 6), "PDF 大纲未出现")
        let outlineRow = anyElement(in: app, id: "pdf.outline.4")
        XCTAssertTrue(outlineRow.waitForExistence(timeout: 5), "PDF 大纲缺少「第三章 风暴」")
        attachScreenshot(named: "phase8-03-pdf-outline")
        outlineRow.tap()
        XCTAssertTrue(waitForLabel(status, contains: "pdf.p4/5.", timeout: 8), "PDF 大纲跳转未到第 4 页（当前：\(status.label)）")
        XCTAssertTrue(waitForLabel(pageLabel, contains: "4/5", timeout: 4), "PDF 页码标签未更新")

        anyElement(in: app, id: "pdf.pageJump").tap()
        let field = anyElement(in: app, id: "pdf.pageField")
        XCTAssertTrue(field.waitForExistence(timeout: 5), "页码跳转面板未出现")
        field.tap()
        field.typeText("5")
        let go = anyElement(in: app, id: "pdf.pageGo")
        XCTAssertTrue(go.waitForExistence(timeout: 4), "缺少页码跳转按钮")
        go.tap()
        if field.waitForExistence(timeout: 2) {
            // 表单里键盘仍在前台时，第一次点按钮可能只结束编辑；再点一次确认提交。
            go.tap()
        }
        XCTAssertTrue(waitForLabel(status, contains: "pdf.p5/5.", timeout: 8), "PDF 页码跳转未到第 5 页（当前：\(status.label)）")
        let savedZoom = currentZoom(in: status.label) ?? 100
        XCTAssertNotEqual(savedZoom, 100, "跳页后应保持缩放倍率")
        attachScreenshot(named: "phase8-04-pdf-page5")

        anyElement(in: app, id: "pdf.back").tap()
        XCTAssertTrue(app.navigationBars["书架"].waitForExistence(timeout: 8), "未返回书架")
        XCTAssertTrue(card.waitForExistence(timeout: 5), "返回后书架未显示《灯塔与海》")
        card.tap()
        XCTAssertTrue(waitForLabel(status, contains: "pdf.p5/5.z\(savedZoom)", timeout: 20), "PDF 进度未恢复（期望 z\(savedZoom)，当前：\(status.label)）")
        attachScreenshot(named: "phase8-05-pdf-restored")
    }

    @MainActor
    func testPhase8ImportFormatsAndEPUBMultiLevelTOC() throws {
        let app = launchFreshImportingFormats()

        let epub = app.buttons["bookshelf.book.多级目录样书"].firstMatch
        epub.tap()
        XCTAssertTrue(waitForStatusPrefix(in: app, prefix: "ch1.", timeout: 25), "EPUB 阅读器未就绪")

        openMenu(in: app)
        anyElement(in: app, id: "reader.toc").tap()
        XCTAssertTrue(app.navigationBars["目录 · 共 4 章"].waitForExistence(timeout: 8), "EPUB 目录未出现")
        let group = anyElement(in: app, id: "toc.group.0")
        XCTAssertTrue(group.waitForExistence(timeout: 5), "EPUB 目录缺少卷分组")
        XCTAssertTrue(waitForLabel(group, contains: "第一卷 风起", timeout: 4), "EPUB 卷分组标题不正确")
        let nested = anyElement(in: app, id: "toc.chapter.1")
        XCTAssertTrue(nested.waitForExistence(timeout: 4), "EPUB 目录缺少嵌套章节")
        attachScreenshot(named: "phase8-06-epub-toc")

        group.tap()
        XCTAssertTrue(waitForGone(nested, timeout: 4), "点击卷分组未折叠")
        let top = anyElement(in: app, id: "toc.chapter.2")
        XCTAssertTrue(top.waitForExistence(timeout: 4), "折叠卷后顶层章节消失")
        attachScreenshot(named: "phase8-07-epub-toc-collapsed")
        group.tap()
        XCTAssertTrue(nested.waitForExistence(timeout: 4), "再次点击卷分组未展开")
        nested.tap()
        XCTAssertTrue(waitForStatusPrefix(in: app, prefix: "ch2.", timeout: 15), "EPUB 嵌套目录跳转未到第 2 章")
        attachScreenshot(named: "phase8-08-epub-chapter2")

        // 退出后重开恢复进度
        openMenu(in: app)
        anyElement(in: app, id: "reader.back").tap()
        XCTAssertTrue(app.navigationBars["书架"].waitForExistence(timeout: 8), "未返回书架")
        epub.tap()
        XCTAssertTrue(waitForStatusPrefix(in: app, prefix: "ch2.", timeout: 20), "EPUB 进度未恢复")
        openMenu(in: app)
        anyElement(in: app, id: "reader.back").tap()
        XCTAssertTrue(app.navigationBars["书架"].waitForExistence(timeout: 8), "未返回书架")

        // MOBI / UMD 冒烟
        let mobi = app.buttons["bookshelf.book.雾中山城"].firstMatch
        XCTAssertTrue(mobi.waitForExistence(timeout: 5), "书架缺少 MOBI 样书")
        mobi.tap()
        XCTAssertTrue(waitForStatusPrefix(in: app, prefix: "ch1.", timeout: 25), "MOBI 阅读器未就绪")
        attachScreenshot(named: "phase8-09-mobi-reader")
        openMenu(in: app)
        anyElement(in: app, id: "reader.back").tap()
        XCTAssertTrue(app.navigationBars["书架"].waitForExistence(timeout: 8), "未返回书架")

        let umd = app.buttons["bookshelf.book.山海旧事"].firstMatch
        XCTAssertTrue(umd.waitForExistence(timeout: 5), "书架缺少 UMD 样书")
        umd.tap()
        XCTAssertTrue(waitForStatusPrefix(in: app, prefix: "ch1.", timeout: 25), "UMD 阅读器未就绪")
        attachScreenshot(named: "phase8-10-umd-reader")
    }

    // MARK: - Helpers

    @MainActor
    func testBookshelfAdaptiveGridMarginsAndColumns() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchFreshImportingFormats()
        let portraitDeadline = Date().addingTimeInterval(8)
        while Date() < portraitDeadline, app.frame.width >= app.frame.height {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        RunLoop.current.run(until: Date().addingTimeInterval(1.0))
        XCTAssertLessThan(app.frame.width, app.frame.height, "测试开始前未回到竖屏")
        // --uitest-reset 不清 UserDefaults，显式切到网格避免受前序测试布局影响。
        app.buttons["bookshelf.more"].tap()
        XCTAssertTrue(app.buttons["导入本地书籍"].firstMatch.waitForExistence(timeout: 3), "更多菜单缺少「导入本地书籍」")
        XCTAssertFalse(app.buttons["导入本地书籍（TXT/EPUB/PDF/MOBI/UMD）"].exists, "菜单「导入本地书籍」未去掉格式括号")
        let layoutItem = app.buttons["布局"].firstMatch
        XCTAssertTrue(layoutItem.waitForExistence(timeout: 5))
        // iPad 为级联浮层菜单，偶发首次点按落到相邻子菜单，重试点按「布局」直至其子项「网格」出现。
        let gridItem = app.buttons["网格"].firstMatch
        for _ in 0..<4 where !gridItem.waitForExistence(timeout: 0.5) {
            if layoutItem.exists { layoutItem.tap() }
        }
        XCTAssertTrue(gridItem.waitForExistence(timeout: 5), "布局子菜单未展开「网格」选项")
        gridItem.tap()

        let names = ["灯塔与海", "多级目录样书", "雾中山城", "山海旧事"]
        func frames() -> [CGRect] {
            names.compactMap { name in
                let b = app.buttons["bookshelf.book.\(name)"].firstMatch
                return b.exists ? b.frame : nil
            }
        }
        func row(_ rects: [CGRect], around y: CGFloat) -> [CGRect] {
            rects.filter { abs($0.minY - y) < 2 }.sorted { $0.minX < $1.minX }
        }

        // 竖屏：按 BookGridMetrics(.adaptive(minimum: 100), spacing: 16) 与 20pt 外边距推导单行容量；
        // 容量 < 4 时 4 本书折成多行，容量 ≥ 4（如 iPad 竖屏容量为 6）时 4 本书同排前 4 列、列宽仍按整行轨道均分。
        let portrait = frames()
        XCTAssertEqual(portrait.count, 4)
        let topRow = row(portrait, around: portrait.map(\.minY).min() ?? 0)
        // 4 本书已换行说明首行排满了全部列轨道：左右页边距各 20，可由首行右缘反推内容宽度
        //（兼容 Duo 外屏右侧 84pt 系统栏/摄像头安全区）；未换行时按整屏宽度扣左右 20pt 计算。
        let contentWidth: CGFloat
        if topRow.count < 4 {
            contentWidth = topRow[topRow.count - 1].maxX - topRow[0].minX
        } else {
            contentWidth = app.frame.width - 40
        }
        let capacity = max(1, Int(((contentWidth + 16) / 116).rounded(.down)))
        let expectedWidth = (contentWidth - CGFloat(capacity - 1) * 16) / CGFloat(capacity)
        XCTAssertEqual(topRow.count, min(4, capacity), "竖屏网格首行列数不符自适应规则：\(topRow.map { $0.minX })")
        XCTAssertEqual(topRow[0].width, expectedWidth, accuracy: 1.5, "竖屏网格列宽未按整行轨道均分")
        if capacity < 4 {
            XCTAssertGreaterThan(portrait.map(\.minY).max() ?? 0, topRow[0].minY + 10, "超出单行容量的书未换行")
        }
        XCTAssertEqual(topRow[0].minX, 20, accuracy: 1.5)
        for i in 0..<(topRow.count - 1) {
            XCTAssertEqual(topRow[i + 1].minX - topRow[i].maxX, 16, accuracy: 1.5, "第 \(i) 处列间距不等于 16")
        }
        attachScreenshot(named: "phase8-grid-portrait")

        // 横屏规则：直板 iPhone / Duo 外屏锁竖屏；iPad 与 Duo 内屏允许横屏自适应增列。
        let expectLandscape = UIDevice.current.userInterfaceIdiom == .pad || min(app.frame.width, app.frame.height) >= 600
        XCUIDevice.shared.orientation = .landscapeLeft
        defer {
            XCUIDevice.shared.orientation = .portrait
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        }
        guard expectLandscape else {
            RunLoop.current.run(until: Date().addingTimeInterval(2.5))
            XCTAssertLessThan(app.frame.width, app.frame.height, "直板 iPhone / Duo 外屏不应旋转到横屏")
            let lockedPortrait = frames()
            let lockedTopRow = row(lockedPortrait, around: lockedPortrait.map(\.minY).min() ?? 0)
            XCTAssertEqual(lockedTopRow.count, min(4, capacity), "锁竖屏后书架网格应保持竖屏行容量")
            attachScreenshot(named: "phase8-portrait-locked")
            return
        }
        let deadline = Date().addingTimeInterval(10)
        var landscapeRow: [CGRect] = []
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
            let landscape = frames()
            guard app.frame.width > app.frame.height, landscape.count == 4 else { continue }
            let candidate = row(landscape, around: landscape.map(\.minY).min() ?? 0)
            if candidate.count == 4, abs((candidate[1].minX - candidate[0].maxX) - 16) < 1.5 {
                landscapeRow = candidate
                break
            }
        }
        XCTAssertEqual(landscapeRow.count, 4, "横屏未增列到至少 4 列：\(landscapeRow.map { $0.minX })")
        if landscapeRow.count == 4 {
            for i in 0..<(landscapeRow.count - 1) {
                XCTAssertEqual(landscapeRow[i + 1].minX - landscapeRow[i].maxX, 16, accuracy: 1.5, "横屏列间距不等于 16")
            }
            // 横屏刘海安全区与 20pt 外边距决定首卡位置；自适应列数可能随宽度变化，按真实列数推导整行右缘校核左右对称。
            let pitch = landscapeRow[1].minX - landscapeRow[0].minX
            let leftInset = landscapeRow[0].minX
            let symmetric = (2...12).contains { columns in
                let fullGridRight = leftInset + CGFloat(columns) * pitch - 16
                let rightInset = app.frame.width - fullGridRight
                return abs(leftInset - rightInset) < 2.5
            }
            XCTAssertTrue(symmetric, "横屏网格左右外边距不对称：left=\(leftInset), pitch=\(pitch)")
            XCTAssertLessThan(landscapeRow[0].width, 120, "横屏封面被过度拉伸")
        }
        attachScreenshot(named: "phase8-grid-landscape")
    }

    @MainActor
    func testBookshelfListRowCoverAndAlignment() throws {
        let app = launchFreshImportingFormats()
        app.buttons["bookshelf.more"].tap()
        let layoutItem = app.buttons["布局"].firstMatch
        XCTAssertTrue(layoutItem.waitForExistence(timeout: 5))
        layoutItem.tap()
        let listItem = app.buttons["列表"].firstMatch
        XCTAssertTrue(listItem.waitForExistence(timeout: 5))
        listItem.tap()

        let name = "多级目录样书"
        let row = app.buttons["bookshelf.book.\(name)"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "列表布局未显示《\(name)》行")
        let title = row.staticTexts[name].firstMatch
        let rightText = row.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '第四章'")).firstMatch
        let tagText = row.staticTexts["EPUB"].firstMatch
        let cover = app.descendants(matching: .any)["bookshelf.rowCover.\(name)"].firstMatch
        XCTAssertTrue(title.exists && rightText.exists && tagText.exists && cover.exists, "列表行子元素不完整")

        let coverFrame = cover.frame
        let titleFrame = title.frame
        let rightFrame = rightText.frame
        let tagFrame = tagText.frame

        // 封面左边距 20，与右侧章节文字右边距相等且都为 20（与网格及全局 20pt 边距一致）。
        XCTAssertEqual(coverFrame.minX, 20, accuracy: 1.0)
        XCTAssertEqual(rightFrame.maxX, app.frame.width - 20, accuracy: 1.5)
        XCTAssertEqual(coverFrame.minX, app.frame.width - rightFrame.maxX, accuracy: 1.5)
        // 封面严格 3:4，顶部与书名顶部对齐，底部与标签胶囊底部（文字下方还有 4pt 胶囊内边距）平齐。
        XCTAssertEqual(coverFrame.width / coverFrame.height, 0.75, accuracy: 0.01)
        XCTAssertEqual(coverFrame.minY, titleFrame.minY, accuracy: 1.5)
        XCTAssertEqual(coverFrame.maxY, tagFrame.maxY + 4, accuracy: 2.0)
        attachScreenshot(named: "phase8-list-row-layout")
    }

    @MainActor
    func testBottomBarAlignmentOrientationPolicyAndTabOrder() throws {
        let app = launchFreshImportingFormats()

        // 标签顺序：书架 → 榜单 → 发现 → 我的（iPhone 为悬浮底栏，iPadOS 26 为顶部悬浮标签栏，均按按钮 label 定位）。
        let expectedTitles = ["书架", "榜单", "发现", "我的"]
        for title in expectedTitles {
            XCTAssertTrue(app.buttons[title].firstMatch.waitForExistence(timeout: 5), "未找到标签按钮 \(title)")
        }
        let frames = expectedTitles.map { app.buttons[$0].firstMatch.frame }
        XCTAssertEqual(frames, frames.sorted { $0.minX < $1.minX }, "底栏 Tab 顺序应为 书架→榜单→发现→我的")

        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        // Duo 内屏 / iPad 可旋转：轮询等待窗口回到竖屏再继续（外屏与直板锁竖屏时立即满足）。
        let portraitDeadline = Date().addingTimeInterval(10)
        while Date() < portraitDeadline, app.frame.width >= app.frame.height {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        let expectLandscape = UIDevice.current.userInterfaceIdiom == .pad || min(app.frame.width, app.frame.height) >= 600

        // 文本阅读器（EPUB 样书走 ReaderView）
        let textBook = app.buttons["bookshelf.book.多级目录样书"].firstMatch
        XCTAssertTrue(textBook.waitForExistence(timeout: 8), "书架未显示 EPUB 样书")
        textBook.tap()
        openMenu(in: app)

        assertStepBar(
            in: app,
            sliderID: "reader.chapterProgress",
            prevID: "reader.prevChapter",
            nextID: "reader.nextChapter",
            prevLabel: "上一章",
            nextLabel: "下一章"
        )

        // 目录弹窗：左上角定位按钮与统一 20pt 左右边线（对齐搜索框左右缘）。
        app.buttons["reader.toc"].firstMatch.tap()
        XCTAssertTrue(app.buttons["toc.done"].firstMatch.waitForExistence(timeout: 6), "目录弹窗未出现")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        let locate = app.buttons["toc.locate"].firstMatch
        XCTAssertEqual(locate.label, "当前", "定位当前章按钮无障碍文案应保持「当前」")
        let search = app.searchFields.firstMatch
        let groupRow = app.buttons["toc.group.0"].firstMatch
        let childRow = app.buttons["toc.chapter.0"].firstMatch
        XCTAssertTrue(search.exists && groupRow.exists && childRow.exists)
        // 方案 A 契约：行容器左右外边距统一 20pt，子层级在 20pt 基础上按 depth 缩进（本例 depth=1 即 +16pt），跨 iPhone/iPad 严格成立。
        XCTAssertEqual(groupRow.frame.minX, childRow.frame.minX, accuracy: 1.5, "不同层级行容器左缘应一致")
        let rowNum = childRow.staticTexts["1"]
        let bookmarkIcon = childRow.images.allElementsBoundByIndex.max { $0.frame.maxX < $1.frame.maxX }
        XCTAssertTrue(rowNum.exists && bookmarkIcon != nil, "当前子章行序号或书签图标缺失")
        XCTAssertEqual(rowNum.frame.minX - childRow.frame.minX, 20 + 16, accuracy: 1.5, "子层级序号应在 20pt 边线上按 depth 缩进 16pt")
        if let bookmarkIcon {
            XCTAssertEqual(childRow.frame.maxX - bookmarkIcon.frame.maxX, 20, accuracy: 2.5, "当前行书签图标右边距应为 20pt")
        }
        // 紧凑宽度直板 iPhone 的系统搜索框抽屉内缩同为 20pt，可直接与搜索框左右外缘比对；
        // iPad 与 Duo 外屏（466pt 宽）的系统搜索框抽屉固定 16pt 内缩，仅校验行自身 20pt 契约。
        let isCompactSlabPhone = UIDevice.current.userInterfaceIdiom == .phone
            && min(app.frame.width, app.frame.height) < 450
        if isCompactSlabPhone {
            let groupChevron = groupRow.images.allElementsBoundByIndex.min { $0.frame.minX < $1.frame.minX }
            if let groupChevron {
                XCTAssertEqual(groupChevron.frame.minX, search.frame.minX, accuracy: 2.5, "顶层目录前缀左缘应与搜索框左缘对齐")
            }
            XCTAssertEqual(childRow.frame.maxX - 20, search.frame.maxX, accuracy: 2.5, "右侧 20pt 边线应与搜索框右缘对齐")
        }
        attachScreenshot(named: "toc-20pt-margins")
        app.buttons["toc.done"].firstMatch.tap()
        XCTAssertTrue(app.buttons["toc.done"].firstMatch.waitForNonExistence(timeout: 5), "目录弹窗未关闭")

        assertRotationPolicy(in: app, prevID: "reader.prevChapter", expectLandscape: expectLandscape)
        openMenu(in: app)
        app.buttons["reader.back"].firstMatch.tap()

        XCUIDevice.shared.orientation = .portrait
        let pdfCard = app.buttons["bookshelf.book.灯塔与海"].firstMatch
        XCTAssertTrue(pdfCard.waitForExistence(timeout: 10), "退出阅读器后未回到书架")
        pdfCard.tap()
        XCTAssertTrue(waitForLabel(anyElement(in: app, id: "pdf.status"), contains: "pdf.p1/5", timeout: 20), "PDF 阅读器未就绪")
        assertStepBar(
            in: app,
            sliderID: "pdf.pageSlider",
            prevID: "pdf.prev",
            nextID: "pdf.next",
            prevLabel: "上一页",
            nextLabel: "下一页"
        )
        assertRotationPolicy(in: app, prevID: "pdf.prev", expectLandscape: expectLandscape)
    }

    @MainActor
    func testLandscapeDoublePageToggleInSettings() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "仅 iPad 可旋转横屏验证横屏双页开关")
        let app = launchFreshImportingFormats()
        let book = app.buttons["bookshelf.book.多级目录样书"].firstMatch
        XCTAssertTrue(book.waitForExistence(timeout: 8), "书架未显示 EPUB 样书")
        book.tap()
        openMenu(in: app)
        app.buttons["reader.settings"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["排版设置"].waitForExistence(timeout: 6), "排版设置面板未出现")

        let toggle = app.switches["settings.landscapeDoublePage"].firstMatch
        scrollTo(toggle, in: app)
        XCTAssertTrue(toggle.waitForExistence(timeout: 3), "排版设置缺少「横屏打开双页模式」开关")
        XCTAssertEqual(toggle.value as? String, "1", "横屏打开双页模式默认应开启")
        XCTAssertTrue(setSwitch(toggle, on: false, in: app), "横屏打开双页模式未关闭")
        app.buttons["settings.done"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["排版设置"].waitForNonExistence(timeout: 5), "排版设置未关闭")

        // 关闭菜单后横屏：开关关闭时横屏仍应为单页。
        if app.buttons["reader.toc"].firstMatch.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        let rotateDeadline = Date().addingTimeInterval(12)
        while Date() < rotateDeadline, app.frame.width <= app.frame.height {
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        XCTAssertGreaterThan(app.frame.width, app.frame.height, "iPad 横屏未生效")
        let status = anyElement(in: app, id: "reader.status")
        let dpDeadline = Date().addingTimeInterval(8)
        while Date() < dpDeadline, !(status.exists && status.label.contains(".dp0.")) {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTAssertTrue(status.exists && status.label.contains(".dp0."), "关闭开关后横屏仍应为单页")
        attachScreenshot(named: "ipad-landscape-single-page")

        // 恢复竖屏与默认开启状态，避免影响后续测试。
        XCUIDevice.shared.orientation = .portrait
        let portraitDeadline = Date().addingTimeInterval(10)
        while Date() < portraitDeadline, app.frame.width >= app.frame.height {
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        XCTAssertLessThan(app.frame.width, app.frame.height, "未恢复竖屏")
        openMenu(in: app)
        app.buttons["reader.settings"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["排版设置"].waitForExistence(timeout: 6))
        scrollTo(toggle, in: app)
        XCTAssertTrue(toggle.waitForExistence(timeout: 3))
        XCTAssertTrue(setSwitch(toggle, on: true, in: app), "横屏双页开关未恢复开启")
        app.buttons["settings.done"].firstMatch.tap()
    }

    @MainActor
    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication, maxSwipes: Int = 8) {
        var swipes = 0
        while !(element.exists && element.isHittable) && swipes < maxSwipes {
            app.swipeUp(velocity: .slow)
            swipes += 1
        }
    }

    @MainActor
    private func waitForSwitchValue(_ element: XCUIElement, value: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if (element.value as? String) == value { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return (element.value as? String) == value
    }

    @MainActor
    private func setSwitch(_ element: XCUIElement, on: Bool, in app: XCUIApplication) -> Bool {
        let target = on ? "1" : "0"
        for _ in 0..<4 {
            if (element.value as? String) == target { return true }
            if element.exists, element.isHittable {
                element.tap()
                if waitForSwitchValue(element, value: target, timeout: 1.0) { return true }
            }
            if element.exists {
                element.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
                if waitForSwitchValue(element, value: target, timeout: 1.0) { return true }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        return element.exists && (element.value as? String) == target
    }

    @MainActor
    private func assertStepBar(
        in app: XCUIApplication,
        sliderID: String,
        prevID: String,
        nextID: String,
        prevLabel: String,
        nextLabel: String
    ) {
        let prev = app.buttons[prevID].firstMatch
        XCTAssertTrue(prev.waitForExistence(timeout: 5), "缺少按钮 \(prevID)")
        let next = app.buttons[nextID].firstMatch
        let slider = anyElement(in: app, id: sliderID)
        XCTAssertTrue(next.exists && slider.exists, "底栏翻章/进度控件未全部出现")
        XCTAssertEqual(prev.label, prevLabel)
        XCTAssertEqual(next.label, nextLabel)
        XCTAssertEqual(prev.frame.width, 50, accuracy: 1.5, "左侧按钮宽度应为 50pt")
        XCTAssertEqual(next.frame.width, 50, accuracy: 1.5, "右侧按钮宽度应为 50pt")
        // 两侧按钮同宽对称时，Slider 中点应与左右按钮外缘中点重合。
        let center = (prev.frame.minX + next.frame.maxX) / 2
        XCTAssertEqual(slider.frame.midX, center, accuracy: 1.5, "Slider 未在两侧按钮间居中")
    }

    @MainActor
    private func assertRotationPolicy(in app: XCUIApplication, prevID: String, expectLandscape: Bool) {
        XCUIDevice.shared.orientation = .landscapeLeft
        RunLoop.current.run(until: Date().addingTimeInterval(2.5))
        if expectLandscape {
            XCTAssertGreaterThan(app.frame.width, app.frame.height, "iPad / Duo 内屏应允许旋转横屏")
        } else {
            XCTAssertLessThan(app.frame.width, app.frame.height, "直板 iPhone / Duo 外屏不应旋转横屏")
        }
        if !app.buttons[prevID].firstMatch.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(app.buttons[prevID].firstMatch.waitForExistence(timeout: 4), "旋转检查后底栏按钮不可见")
        XCUIDevice.shared.orientation = .portrait
        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline, app.frame.width >= app.frame.height {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTAssertLessThan(app.frame.width, app.frame.height, "未回到竖屏")
    }

    @MainActor
    private func launchFreshImportingFormats() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-reset"]
        app.launch()
        let importButton = app.buttons["bookshelf.empty.importFormats"].firstMatch
        XCTAssertTrue(importButton.waitForExistence(timeout: 10), "缺少导入格式样书入口")
        importButton.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 30), "导入样书结果提示未出现")
        XCTAssertTrue(
            alert.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "已导入 4 本样书")).firstMatch.exists,
            "导入结果未显示 4 本样书"
        )
        alert.buttons["好"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 6), "导入提示未关闭")
        for name in ["灯塔与海", "多级目录样书", "雾中山城", "山海旧事"] {
            XCTAssertTrue(app.buttons["bookshelf.book.\(name)"].firstMatch.waitForExistence(timeout: 10), "书架未显示《\(name)》")
        }
        return app
    }

    @MainActor
    private func anyElement(in app: XCUIApplication, id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @MainActor
    private func waitForLabel(_ element: XCUIElement, contains needle: String, timeout: TimeInterval = 6) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists, element.label.contains(needle) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return element.exists && element.label.contains(needle)
    }

    @MainActor
    private func waitForGone(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !element.exists { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return !element.exists
    }

    /// 从 `pdf.status` 探针里解析缩放百分比（`...z125` → 125）。
    private func currentZoom(in label: String) -> Int? {
        guard let range = label.range(of: ".z") else { return nil }
        return Int(label[range.upperBound...].prefix(while: { $0.isNumber }))
    }

    @MainActor
    private func waitForZoomChange(from initial: Int, in element: XCUIElement, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists, let zoom = currentZoom(in: element.label), zoom != initial { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return element.exists && (currentZoom(in: element.label) ?? initial) != initial
    }

    @MainActor
    private func waitForText(in app: XCUIApplication, containing needle: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", needle)).firstMatch.exists {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", needle)).firstMatch.exists
    }

    @MainActor
    private func statusElement(in app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'ch' AND label CONTAINS '.u'")).firstMatch
    }

    @MainActor
    private func waitForStatusPrefix(in app: XCUIApplication, prefix: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let element = statusElement(in: app)
            if element.exists, element.label.hasPrefix(prefix) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        let current = statusElement(in: app)
        XCTFail("等待阅读器状态前缀 \(prefix) 超时，当前：\(current.exists ? current.label : "无")")
        return false
    }

    @MainActor
    private func openMenu(in app: XCUIApplication) {
        if app.buttons["reader.toc"].waitForExistence(timeout: 0.6) { return }
        for dy in [0.78, 0.6, 0.9] {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: dy)).tap()
            if app.buttons["reader.toc"].waitForExistence(timeout: 2.5) { return }
            for cancelID in ["reader.highlightMenu.cancel", "reader.highlight.cancel"] {
                let cancel = anyElement(in: app, id: cancelID)
                if cancel.exists { cancel.tap() }
            }
        }
        XCTAssertTrue(app.buttons["reader.toc"].waitForExistence(timeout: 6), "阅读菜单未出现")
    }

    @MainActor
    private func attachScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
