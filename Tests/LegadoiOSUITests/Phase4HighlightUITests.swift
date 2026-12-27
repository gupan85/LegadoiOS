import XCTest

/// Phase 4 UI：阅读器原生长按选字标注（菜单/调色条/标注页/跳转/删除）与全局高亮规则管理、阅读器自动高亮。
final class Phase4HighlightUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // MARK: - Test 1: 阅读器手动标注全流程

    @MainActor
    func testReaderManualHighlightAndAnnotationSheet() throws {
        let app = launchFresh()
        importSampleBook(in: app)
        let card = app.buttons["bookshelf.book.测试样书"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "导入后书架未显示《测试样书》")
        card.tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 30), "阅读器未就绪")
        XCTAssertTrue(waitForStatusContains(in: app, ".hl0.hr0", timeout: 10), "初始标注探针应为 hl0.hr0")

        // 长按正文 → 原生编辑菜单（高亮标记/替换净化/复制）
        let paragraphPoint = app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.4))
        paragraphPoint.press(forDuration: 1.4)
        let highlightAction = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "高亮标记")).firstMatch
        XCTAssertTrue(highlightAction.waitForExistence(timeout: 8), "长按后未出现原生菜单「高亮标记」")
        attachScreenshot(named: "44-reader-highlight-selection")
        highlightAction.tap()

        // 调色条 → 选择绿色底 → 生成标注并持久化
        let greenColor = anyElement(in: app, id: "reader.highlight.color.1")
        XCTAssertTrue(greenColor.waitForExistence(timeout: 5), "缺少绿色标注预设")
        greenColor.tap()
        XCTAssertTrue(waitForStatusContains(in: app, ".hl1.hr0", timeout: 8), "添加标注后探针未变为 hl1")
        XCTAssertTrue(waitForNonExistence(anyElement(in: app, id: "reader.highlight.color.0"), timeout: 5), "选色后操作条未收起")
        attachScreenshot(named: "45-reader-highlight-applied")

        // 点击已标注文本 → 直接弹出 5 色调色条
        paragraphPoint.tap()
        XCTAssertTrue(anyElement(in: app, id: "reader.highlight.color.2").waitForExistence(timeout: 6), "点击标注后未出现调色条")
        attachScreenshot(named: "46-reader-highlight-menu")
        anyElement(in: app, id: "reader.highlight.color.2").tap()
        XCTAssertTrue(waitForStatusContains(in: app, ".hl1.hr0", timeout: 8), "改色后标注数应保持 1")

        // 打开标注页（顶栏更多 → 标注笔记）：显示原文与笔记
        openHighlightsSheet(in: app)
        XCTAssertTrue(app.navigationBars["标注 · 1"].waitForExistence(timeout: 8), "标注页未出现")
        let row = anyElement(in: app, prefix: "reader.highlight.row.")
        XCTAssertTrue(row.waitForExistence(timeout: 6), "标注页未显示标注行")
        // 原生选字可能选中词语/短句/段落，断言行已有内容即可。
        XCTAssertFalse(row.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "标注行未显示原文片段")
        attachScreenshot(named: "48-reader-highlight-list")

        // 点击标注行跳转并关闭面板
        row.tap()
        XCTAssertTrue(app.navigationBars["标注 · 1"].waitForNonExistence(timeout: 6), "点击标注后面板未关闭")

        // 再次打开并删除标注
        openHighlightsSheet(in: app)
        XCTAssertTrue(app.navigationBars["标注 · 1"].waitForExistence(timeout: 8), "标注页未再次出现")
        let deleteButton = anyElement(in: app, prefix: "reader.highlight.delete.")
        XCTAssertTrue(deleteButton.waitForExistence(timeout: 5), "缺少删除标注按钮")
        deleteButton.tap()
        XCTAssertTrue(anyElement(in: app, id: "reader.highlights.empty").waitForExistence(timeout: 8), "删除后未显示空标注提示")
        attachScreenshot(named: "49-reader-highlight-empty")
        closeSheet(in: app, title: "标注 · 1")
        XCTAssertTrue(waitForStatusContains(in: app, ".hl0.hr0", timeout: 8), "删除标注后探针未回到 hl0")
    }

    // MARK: - Test 1b: 双击字右半应选中当前字

    @MainActor
    func testDoubleTapRightHalfSelectsCurrentCharacter() throws {
        let app = launchFresh()
        importSampleBook(in: app)
        let card = app.buttons["bookshelf.book.测试样书"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 30), "阅读器未就绪")
        _ = app.textViews.firstMatch.waitForExistence(timeout: 10)
        Thread.sleep(forTimeInterval: 0.6)

        guard let bodyFrame = app.textViews.allElementsBoundByIndex.first(where: { $0.frame.height > 200 })?.frame else {
            XCTFail("未找到正文视图")
            return
        }
        // 默认排版首行「　　清晨的薄雾还没有散去」：「雾」约在 bodyFrame.minX+134~155，点其右半（约 152 处）。
        // 回归前原生双击在右半会选成下一个字「还」。
        let point = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: bodyFrame.minX + 152, dy: bodyFrame.minY + 14))
        point.doubleTap()
        let highlightAction = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "高亮标记")).firstMatch
        XCTAssertTrue(highlightAction.waitForExistence(timeout: 4), "双击后未弹出编辑菜单")
        highlightAction.tap()

        let greenColor = anyElement(in: app, id: "reader.highlight.color.1")
        XCTAssertTrue(greenColor.waitForExistence(timeout: 5), "选色菜单未出现")
        greenColor.tap()
        XCTAssertTrue(waitForStatusContains(in: app, ".hl1.hr0", timeout: 8), "双击选字后添加高亮失败")

        openHighlightsSheet(in: app)
        XCTAssertTrue(app.navigationBars["标注 · 1"].waitForExistence(timeout: 8), "标注页未出现")
        let row = anyElement(in: app, prefix: "reader.highlight.row.")
        XCTAssertTrue(row.waitForExistence(timeout: 6), "缺少标注行")
        XCTAssertTrue(row.label.contains("雾"), "双击「雾」右半实际标记为：\(row.label)")
        XCTAssertFalse(row.label.contains("还"), "双击「雾」右半误选了后一个字「还」：\(row.label)")
    }

    // MARK: - Test 1c: 调色条删除/笔记联动/部分选区整条删除

    @MainActor
    func testHighlightWholeDeleteNoteLinkAndPaletteActions() throws {
        let app = launchFresh()
        importSampleBook(in: app)
        let card = app.buttons["bookshelf.book.测试样书"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 30), "阅读器未就绪")
        _ = app.textViews.firstMatch.waitForExistence(timeout: 10)
        Thread.sleep(forTimeInterval: 0.6)

        let paragraphPoint = app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.4))

        func addHighlightViaLongPress() {
            paragraphPoint.press(forDuration: 1.4)
            let action = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "高亮标记")).firstMatch
            XCTAssertTrue(action.waitForExistence(timeout: 8), "长按后未出现「高亮标记」")
            action.tap()
            let green = anyElement(in: app, id: "reader.highlight.color.1")
            XCTAssertTrue(green.waitForExistence(timeout: 5))
            green.tap()
            XCTAssertTrue(waitForStatusContains(in: app, ".hl1.hr0", timeout: 8), "添加高亮失败")
            XCTAssertTrue(waitForNonExistence(anyElement(in: app, id: "reader.highlight.color.0"), timeout: 5), "调色条未收起")
        }

        func openExistingPalette() {
            paragraphPoint.tap()
            XCTAssertTrue(anyElement(in: app, id: "reader.highlight.palette.delete").waitForExistence(timeout: 6), "已有标注调色条缺少删除按钮")
            XCTAssertTrue(anyElement(in: app, id: "reader.highlight.palette.note").exists, "已有标注调色条缺少笔记按钮")
        }

        // 1. 已有标注调色条：删除按钮存在、色圆变小（20pt，原 26pt），点删除整条移除
        addHighlightViaLongPress()
        openExistingPalette()
        let circle = anyElement(in: app, id: "reader.highlight.color.0")
        XCTAssertLessThanOrEqual(circle.frame.width, 24.5, "色圆按钮未调小，实测按钮宽 \(circle.frame.width)")
        attachScreenshot(named: "47a-existing-palette-small-delete")
        anyElement(in: app, id: "reader.highlight.palette.delete").tap()
        XCTAssertTrue(waitForStatusContains(in: app, ".hl0.hr0", timeout: 8), "调色条删除后标注未清零")

        // 2. 调色条笔记入口 → 保存笔记 → 再进笔记点「删除笔记」→ 笔记与底色一起删除
        addHighlightViaLongPress()
        openExistingPalette()
        anyElement(in: app, id: "reader.highlight.palette.note").tap()
        let noteAlert = app.alerts["标注笔记"]
        XCTAssertTrue(noteAlert.waitForExistence(timeout: 5), "笔记弹窗未出现")
        let noteField = noteAlert.textFields.firstMatch
        XCTAssertTrue(noteField.waitForExistence(timeout: 5), "笔记弹窗缺少输入框")
        noteField.tap()
        noteField.typeText("UI笔记")
        noteAlert.buttons["保存"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 0.8)

        openExistingPalette()
        anyElement(in: app, id: "reader.highlight.palette.note").tap()
        XCTAssertTrue(noteAlert.waitForExistence(timeout: 5), "第二次打开笔记弹窗失败")
        let deleteNoteButton = noteAlert.buttons["删除笔记"].firstMatch
        XCTAssertTrue(deleteNoteButton.waitForExistence(timeout: 5), "已有笔记时未显示「删除笔记」按钮")
        deleteNoteButton.tap()
        XCTAssertTrue(waitForStatusContains(in: app, ".hl0.hr0", timeout: 8), "删除笔记后底色未同步删除")

        // 3. 双击只选中高亮内一个字 → 编辑菜单「删除标记」→ 整条标注删除
        addHighlightViaLongPress()
        paragraphPoint.doubleTap()
        let deleteMenu = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "删除标记")).firstMatch
        XCTAssertTrue(deleteMenu.waitForExistence(timeout: 6), "高亮内双击未出现「删除标记」菜单")
        deleteMenu.tap()
        XCTAssertTrue(waitForStatusContains(in: app, ".hl0.hr0", timeout: 8), "部分选区删除未移除整条标注")

        openHighlightsSheet(in: app)
        XCTAssertTrue(app.navigationBars["标注 · 0"].waitForExistence(timeout: 8), "标注页应显示 0 条标注")
        XCTAssertTrue(anyElement(in: app, id: "reader.highlights.empty").waitForExistence(timeout: 5), "标注页应显示空标注提示")
    }

    @MainActor
    func testLongPressRightHalfSelectsWordContainingTappedChar() throws {
        let app = launchFresh()
        importSampleBook(in: app)
        let card = app.buttons["bookshelf.book.测试样书"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 30), "阅读器未就绪")
        _ = app.textViews.firstMatch.waitForExistence(timeout: 10)
        Thread.sleep(forTimeInterval: 0.6)

        guard let bodyFrame = app.textViews.allElementsBoundByIndex.first(where: { $0.frame.height > 200 })?.frame else {
            XCTFail("未找到正文视图")
            return
        }
        // 「雾」右半（x≈151，字宽约 21pt）：原生长按从插入点边界切词会漏掉「薄雾」只选中「还」
        let point = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: bodyFrame.minX + 151, dy: bodyFrame.minY + 14))
        point.press(forDuration: 1.2)
        let highlightAction = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "高亮标记")).firstMatch
        XCTAssertTrue(highlightAction.waitForExistence(timeout: 6), "长按字右半后未弹出「高亮标记」菜单")
        attachScreenshot(named: "47b-long-press-right-half-word")
        highlightAction.tap()

        let greenColor = anyElement(in: app, id: "reader.highlight.color.1")
        XCTAssertTrue(greenColor.waitForExistence(timeout: 5), "选色菜单未出现")
        greenColor.tap()
        XCTAssertTrue(waitForStatusContains(in: app, ".hl1.hr0", timeout: 8), "长按选词添加高亮失败")

        openHighlightsSheet(in: app)
        XCTAssertTrue(app.navigationBars["标注 · 1"].waitForExistence(timeout: 8), "标注页未出现")
        let row = anyElement(in: app, prefix: "reader.highlight.row.")
        XCTAssertTrue(row.waitForExistence(timeout: 6), "缺少标注行")
        XCTAssertTrue(row.label.contains("薄雾"), "长按「雾」右半实际标记未含「薄雾」：\(row.label)")
        XCTAssertFalse(row.label.contains("还"), "长按「雾」右半误选到下一个词「还」：\(row.label)")
    }

    // MARK: - Test 2: 全局高亮规则管理 + 阅读器自动高亮

    @MainActor
    func testGlobalHighlightRulesCRUDAndReaderIntegration() throws {
        let app = launchFresh()
        importSampleBook(in: app)

        // 我的 → 高亮规则
        tabButton("我的", in: app).tap()
        openHighlightRules(in: app)
        XCTAssertTrue(app.navigationBars["高亮规则"].waitForExistence(timeout: 8), "高亮规则管理页未出现")
        XCTAssertTrue(anyElement(in: app, id: "highlightRules.empty").waitForExistence(timeout: 5), "空列表提示未出现")
        attachScreenshot(named: "50-highlight-rules-empty")

        // 新增规则
        app.buttons["highlightRules.add"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["新增高亮规则"].waitForExistence(timeout: 6), "新增规则表单未出现")
        let nameField = anyElement(in: app, id: "highlightRule.name")
        XCTAssertTrue(nameField.waitForExistence(timeout: 5), "缺少规则名称输入框")
        nameField.tap()
        nameField.typeText("薄雾高亮")
        let patternField = anyElement(in: app, id: "highlightRule.pattern")
        scrollTo(patternField, in: app)
        patternField.tap()
        patternField.typeText("薄雾")
        let regexSwitch = app.switches["highlightRule.regex"].firstMatch
        if (regexSwitch.value as? String) == "1" { regexSwitch.tap() }
        attachScreenshot(named: "51-highlight-rule-editor")
        app.buttons["highlightRule.save"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["高亮规则"].waitForExistence(timeout: 8), "保存后未返回规则列表")
        let row = anyElement(in: app, prefix: "highlightRules.row.")
        XCTAssertTrue(waitForLabel(row, contains: "薄雾高亮", timeout: 6), "规则列表未显示新规则")
        attachScreenshot(named: "52-highlight-rules-list")

        // 停用再启用
        let toggle = anyElement(in: app, prefix: "highlightRules.toggle.")
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "缺少规则启停开关")
        toggle.tap()
        XCTAssertTrue(waitForSwitchValue(toggle, value: "0", timeout: 6), "规则未停用")
        toggle.tap()
        XCTAssertTrue(waitForSwitchValue(toggle, value: "1", timeout: 6), "规则未重新启用")

        // 打开样书：自动高亮规则命中，探针 hr > 0
        tabButton("书架", in: app).tap()
        let card = app.buttons["bookshelf.book.测试样书"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 8), "书架未显示《测试样书》")
        card.tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 30), "阅读器未就绪")
        XCTAssertTrue(waitForRuleHighlightCount(in: app, atLeast: 1, timeout: 10), "自动高亮规则未命中正文")
        attachScreenshot(named: "53-reader-rule-highlight")

        // 返回书架 → 删除规则
        openMenu(in: app)
        let backButton = app.buttons["reader.back"].firstMatch
        XCTAssertTrue(backButton.waitForExistence(timeout: 5), "菜单缺少返回按钮")
        backButton.tap()
        tabButton("我的", in: app).tap()
        openHighlightRules(in: app)
        XCTAssertTrue(app.navigationBars["高亮规则"].waitForExistence(timeout: 8), "高亮规则页未出现")
        let targetRow = anyElement(in: app, prefix: "highlightRules.row.")
        XCTAssertTrue(targetRow.waitForExistence(timeout: 6), "规则行丢失")
        targetRow.swipeLeft()
        let deleteAction = app.buttons.matching(NSPredicate(format: "label == '删除'")).firstMatch
        if deleteAction.waitForExistence(timeout: 3) {
            deleteAction.tap()
        }
        XCTAssertTrue(anyElement(in: app, id: "highlightRules.empty").waitForExistence(timeout: 8), "删除后未显示空列表提示")
        attachScreenshot(named: "54-highlight-rules-after-delete")

        // 再次打开样书：探针 hr 回到 0
        tabButton("书架", in: app).tap()
        app.buttons["bookshelf.book.测试样书"].firstMatch.tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 30), "阅读器未重新就绪")
        XCTAssertTrue(waitForRuleHighlightCount(in: app, atLeast: 0, timeout: 8), "探针未加载")
        XCTAssertTrue(waitForStatusContains(in: app, ".hr0", timeout: 8), "删除规则后探针未回到 hr0")
    }

    // MARK: - Helpers

    @MainActor
    private func launchFresh() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-reset"]
        app.launch()
        return app
    }

    @MainActor
    private func importSampleBook(in app: XCUIApplication) {
        let button = app.buttons["bookshelf.empty.importSample"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 8), "缺少导入测试书入口")
        button.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 25), "导入结果提示未出现")
        XCTAssertTrue(alert.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "测试样书")).firstMatch.exists, "导入提示未包含书名")
        alert.buttons["好"].tap()
    }

    @MainActor
    private func anyElement(in app: XCUIApplication, id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @MainActor
    private func anyElement(in app: XCUIApplication, prefix: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch
    }

    @MainActor
    private func statusElement(in app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'ch' AND label CONTAINS '.u'")).firstMatch
    }

    @MainActor
    @discardableResult
    private func waitForStatus(in app: XCUIApplication, prefix: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let element = statusElement(in: app)
            if element.exists, element.label.hasPrefix(prefix) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTFail("等待阅读器状态前缀 \(prefix) 超时，当前：\(statusElement(in: app).exists ? statusElement(in: app).label : "无")")
        return false
    }

    @MainActor
    @discardableResult
    private func waitForStatusContains(in app: XCUIApplication, _ needle: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let element = statusElement(in: app)
            if element.exists, element.label.contains(needle) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        let current = statusElement(in: app)
        XCTFail("等待阅读器状态包含 \(needle) 超时，当前：\(current.exists ? current.label : "无")")
        return false
    }

    @MainActor
    @discardableResult
    private func waitForRuleHighlightCount(in app: XCUIApplication, atLeast minimum: Int, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let label = statusElement(in: app).label
            if let range = label.range(of: "hr", options: .backwards),
               let count = Int(label[range.upperBound...].prefix(while: { $0.isNumber })) {
                if count >= minimum { return true }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        let label = statusElement(in: app).exists ? statusElement(in: app).label : "无"
        XCTFail("等待自动高亮命中数 >= \(minimum) 超时，当前：\(label)")
        return false
    }


    @MainActor
    private func waitForLabelAny(_ element: XCUIElement, contains anyOf: [String], timeout: TimeInterval = 6) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists, anyOf.contains(where: { element.label.contains($0) }) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return element.exists && anyOf.contains(where: { element.label.contains($0) })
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
    private func waitForNonExistence(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !element.exists { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return !element.exists
    }

    @MainActor
    private func openMenu(in app: XCUIApplication) {
        if app.buttons["reader.toc"].waitForExistence(timeout: 0.6) { return }
        for dy in [0.78, 0.6, 0.9] {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: dy)).tap()
            if app.buttons["reader.toc"].waitForExistence(timeout: 2.5) { return }
            // 落点若命中已有标注/段落选区，先关闭标注操作条再换位置
            for cancelID in ["reader.highlightMenu.cancel", "reader.highlight.cancel"] {
                let cancel = anyElement(in: app, id: cancelID)
                if cancel.exists { cancel.tap() }
            }
        }
        XCTAssertTrue(app.buttons["reader.toc"].waitForExistence(timeout: 6), "阅读菜单未出现")
    }

    /// 标注笔记入口已移至顶栏「更多」菜单；菜单项 identifier 偶发丢失时按文案兜底。
    @MainActor
    private func openHighlightsSheet(in app: XCUIApplication) {
        openMenu(in: app)
        anyElement(in: app, id: "reader.more").tap()
        let entry = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ OR label == %@", "reader.highlights", "标注笔记"
        )).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 5), "更多菜单缺少标注笔记入口")
        entry.tap()
    }

    @MainActor
    private func closeSheet(in app: XCUIApplication, title: String) {
        let done = app.buttons["完成"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5), "面板缺少完成按钮")
        done.tap()
        XCTAssertTrue(app.navigationBars[title].waitForNonExistence(timeout: 6), "面板未关闭")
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
    private func tabButton(_ title: String, in app: XCUIApplication) -> XCUIElement {
        let inTabBar = app.tabBars.buttons[title]
        return inTabBar.exists ? inTabBar : app.buttons[title]
    }

    @MainActor
    private func openHighlightRules(in app: XCUIApplication) {
        let entry = app.buttons["profile.highlightRules"].firstMatch
        if entry.waitForExistence(timeout: 3) {
            entry.tap()
            return
        }
        let label = app.staticTexts["高亮规则"].firstMatch
        XCTAssertTrue(label.waitForExistence(timeout: 5), "我的页缺少高亮规则入口")
        label.tap()
    }

    @MainActor
    private func waitForSwitchValue(_ element: XCUIElement, value: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists, (element.value as? String) == value { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return element.exists && (element.value as? String) == value
    }

    @MainActor
    private func attachScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
