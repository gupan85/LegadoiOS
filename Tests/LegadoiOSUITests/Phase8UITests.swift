import XCTest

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
        layoutItem.tap()
        let gridItem = app.buttons["网格"].firstMatch
        XCTAssertTrue(gridItem.waitForExistence(timeout: 5))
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

        // 竖屏：4 本书按 3+1 排布，左右页面边距 20（对齐系统 20pt 档），列间距保持 16。
        let portrait = frames()
        XCTAssertEqual(portrait.count, 4)
        let topRow = row(portrait, around: portrait.map(\.minY).min() ?? 0)
        XCTAssertEqual(topRow.count, 3, "竖屏网格不是 3 列：\(topRow.map { $0.minX })")
        XCTAssertGreaterThan(portrait.map(\.minY).max() ?? 0, topRow[0].minY + 10, "第 4 本书未换行")
        XCTAssertEqual(topRow[0].minX, 20, accuracy: 1.5)
        for i in 0..<(topRow.count - 1) {
            XCTAssertEqual(topRow[i + 1].minX - topRow[i].maxX, 16, accuracy: 1.5, "第 \(i) 处列间距不等于 16")
        }
        XCTAssertEqual(app.frame.width - topRow[2].maxX, 20, accuracy: 1.5)
        attachScreenshot(named: "phase8-grid-portrait")

        // 横屏：自适应增列（4 本书落在同一行）且边距/间距仍一致；轮询跳过系统旋转动画中间帧。
        XCUIDevice.shared.orientation = .landscapeLeft
        defer {
            XCUIDevice.shared.orientation = .portrait
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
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
