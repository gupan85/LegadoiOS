import XCTest

/// Phase 4 UI：阅读器长按标注（选色/笔记/标注页/跳转/删除）与全局高亮规则管理、阅读器自动高亮。
final class Phase4HighlightUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // MARK: - Test 1: 阅读器手动标注全流程

    @MainActor
    func testReaderManualHighlightNoteAndAnnotationSheet() throws {
        let app = launchFresh()
        importSampleBook(in: app)
        let card = app.buttons["bookshelf.book.测试样书"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "导入后书架未显示《测试样书》")
        card.tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 30), "阅读器未就绪")
        XCTAssertTrue(waitForStatusContains(in: app, ".hl0.hr0", timeout: 10), "初始标注探针应为 hl0.hr0")

        // 长按正文段落 → 弹出新建标注操作条
        let paragraphPoint = app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.4))
        paragraphPoint.press(forDuration: 0.9)
        let firstColor = anyElement(in: app, id: "reader.highlight.color.0")
        XCTAssertTrue(firstColor.waitForExistence(timeout: 6), "长按后未出现标注颜色操作条")
        attachScreenshot(named: "44-reader-highlight-selection")

        // 选择绿色底 → 生成标注并持久化
        let greenColor = anyElement(in: app, id: "reader.highlight.color.1")
        XCTAssertTrue(greenColor.waitForExistence(timeout: 4), "缺少绿色标注预设")
        greenColor.tap()
        XCTAssertTrue(waitForStatusContains(in: app, ".hl1.hr0", timeout: 8), "添加标注后探针未变为 hl1")
        XCTAssertTrue(waitForNonExistence(anyElement(in: app, id: "reader.highlight.color.0"), timeout: 5), "选色后操作条未收起")
        attachScreenshot(named: "45-reader-highlight-applied")

        // 点击已标注段落 → 已有标注操作条 → 写笔记
        paragraphPoint.tap()
        let noteButton = anyElement(in: app, id: "reader.highlightMenu.note")
        XCTAssertTrue(noteButton.waitForExistence(timeout: 6), "点击标注后未出现标注操作条")
        attachScreenshot(named: "46-reader-highlight-menu")
        noteButton.tap()
        let alert = app.alerts["标注笔记"].firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 6), "笔记编辑弹窗未出现")
        let noteField = alert.textFields.firstMatch
        XCTAssertTrue(noteField.waitForExistence(timeout: 4), "笔记输入框未出现")
        noteField.tap()
        noteField.typeText("这是一条测试笔记")
        attachScreenshot(named: "47-reader-highlight-note-editor")
        alert.buttons["保存"].firstMatch.tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5), "笔记弹窗未关闭")

        // 打开标注页：显示原文与笔记
        openMenu(in: app)
        let highlightsButton = app.buttons["reader.highlights"].firstMatch
        XCTAssertTrue(highlightsButton.waitForExistence(timeout: 5), "阅读菜单缺少标注入口")
        highlightsButton.tap()
        XCTAssertTrue(app.navigationBars["标注 · 1"].waitForExistence(timeout: 8), "标注页未出现")
        let row = anyElement(in: app, prefix: "reader.highlight.row.")
        XCTAssertTrue(row.waitForExistence(timeout: 6), "标注页未显示标注行")
        XCTAssertTrue(waitForLabel(row, contains: "这是一条测试笔记", timeout: 8), "标注行未显示笔记内容")
        // 长按点 (0.3, 0.4) 在不同屏幕尺寸会落到第一段或第二段（Pro Max 落到第二段），
        // 两者都是合法原文；断言行内出现了实际命中段的原文，而不是写死第一段。
        XCTAssertTrue(waitForLabelAny(row, contains: ["清晨的薄雾", "少年站在书阁的廊下"], timeout: 8), "标注行未显示原文片段")
        attachScreenshot(named: "48-reader-highlight-list")

        // 点击标注行跳转并关闭面板
        row.tap()
        XCTAssertTrue(app.navigationBars["标注 · 1"].waitForNonExistence(timeout: 6), "点击标注后面板未关闭")

        // 再次打开并删除标注
        openMenu(in: app)
        app.buttons["reader.highlights"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["标注 · 1"].waitForExistence(timeout: 8), "标注页未再次出现")
        let deleteButton = anyElement(in: app, prefix: "reader.highlight.delete.")
        XCTAssertTrue(deleteButton.waitForExistence(timeout: 5), "缺少删除标注按钮")
        deleteButton.tap()
        XCTAssertTrue(anyElement(in: app, id: "reader.highlights.empty").waitForExistence(timeout: 8), "删除后未显示空标注提示")
        attachScreenshot(named: "49-reader-highlight-empty")
        closeSheet(in: app, title: "标注 · 1")
        XCTAssertTrue(waitForStatusContains(in: app, ".hl0.hr0", timeout: 8), "删除标注后探针未回到 hl0")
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
