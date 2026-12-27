import XCTest

/// Phase 4 UI：阅读器替换净化预览（临时跳过/原文对比）、本书手动替换规则增删、全局替换规则管理。
final class Phase4ReplaceUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // MARK: - Test 1: 阅读器替换预览 + 手动替换

    @MainActor
    func testReaderReplacePreviewAndManualRule() throws {
        let app = launchFresh()
        importSampleBook(in: app)
        let card = app.buttons["bookshelf.book.测试样书"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "导入后书架未显示《测试样书》")
        card.tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 30), "阅读器未就绪")
        XCTAssertTrue(waitForStatusContains(in: app, ".r0.rm0", timeout: 10), "无规则时替换探针应为 r0.rm0")

        // 打开替换面板
        openReplacePreview(in: app)
        XCTAssertTrue(app.navigationBars["替换净化 · 本章预览"].waitForExistence(timeout: 8), "替换面板未出现")
        let summary = anyElement(in: app, id: "replace.preview.summary")
        XCTAssertTrue(summary.waitForExistence(timeout: 8), "替换预览摘要未出现")
        XCTAssertTrue(anyElement(in: app, id: "replace.preview.empty").waitForExistence(timeout: 5), "空规则提示未出现")
        attachScreenshot(named: "32-reader-replace-empty")

        // 添加本书手动替换规则：清晨的薄雾 → 黎明的薄雾
        let patternField = anyElement(in: app, id: "replace.manual.pattern")
        scrollTo(patternField, in: app)
        patternField.tap()
        patternField.typeText("清晨的薄雾")
        let replacementField = anyElement(in: app, id: "replace.manual.replacement")
        scrollTo(replacementField, in: app)
        replacementField.tap()
        replacementField.typeText("黎明的薄雾")
        XCTAssertEqual(patternField.value as? String, "清晨的薄雾", "手动规则查找内容输入异常")
        XCTAssertEqual(replacementField.value as? String, "黎明的薄雾", "手动规则替换内容输入异常")
        let addButton = app.buttons["replace.manual.add"].firstMatch
        scrollTo(addButton, in: app)
        addButton.tap()

        let manualRow = anyElement(in: app, prefix: "replace.manual.row.")
        XCTAssertTrue(manualRow.waitForExistence(timeout: 10), "添加手动规则后未显示规则行")
        let previewText = anyElement(in: app, id: "replace.preview.text")
        let summaryElement = anyElement(in: app, id: "replace.preview.summary")
        XCTAssertTrue(waitForLabel(summaryElement, contains: "命中 1 条规则", timeout: 10), "预览摘要未显示命中 1 条规则")
        XCTAssertTrue(waitForLabel(summaryElement, contains: "适用规则 1 条", timeout: 10), "预览摘要未显示适用规则 1 条")
        XCTAssertTrue(waitForLabel(previewText, contains: "黎明的薄雾", timeout: 10), "净化后文本未包含替换结果")
        attachScreenshot(named: "33-reader-replace-manual")

        // 切换到原文对比
        let originalSegment = segmentButton("原文", in: app)
        scrollTo(originalSegment, in: app, direction: .down)
        XCTAssertTrue(originalSegment.waitForExistence(timeout: 5), "对比模式缺少原文选项")
        selectSegment("原文", in: app, expecting: previewText, contains: "清晨的薄雾")
        XCTAssertFalse(previewText.label.contains("黎明的薄雾"), "原文视图不应包含替换后文本")
        attachScreenshot(named: "34-reader-replace-original")

        // 切回净化后，临时跳过该规则 → 文本回退原文，恢复后重新生效
        selectSegment("净化后", in: app, expecting: previewText, contains: "黎明的薄雾")
        let ruleSwitch = anyElement(in: app, prefix: "replace.preview.rule.")
        scrollTo(ruleSwitch, in: app, direction: .down)
        ruleSwitch.tap()
        XCTAssertTrue(waitForLabel(previewText, contains: "清晨的薄雾", timeout: 8), "临时跳过规则后预览未回退原文")
        let restore = app.buttons["replace.preview.restoreAll"].firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: 5), "缺少恢复全部按钮")
        attachScreenshot(named: "35-reader-replace-excluded")
        restore.tap()
        XCTAssertTrue(waitForLabel(previewText, contains: "黎明的薄雾", timeout: 8), "恢复规则后预览未重新生效")

        // 完成关闭面板：阅读页已应用替换净化
        closeSheet(in: app, title: "替换净化 · 本章预览")
        XCTAssertTrue(waitForStatusContains(in: app, ".r1.rm", timeout: 10), "关闭面板后替换探针未显示命中")
        attachScreenshot(named: "36-reader-replace-applied")

        // 重新打开面板删除手动规则
        openReplacePreview(in: app)
        XCTAssertTrue(app.navigationBars["替换净化 · 本章预览"].waitForExistence(timeout: 8), "替换面板未再次出现")
        let deleteButton = anyElement(in: app, prefix: "replace.manual.delete.")
        scrollTo(deleteButton, in: app)
        XCTAssertTrue(deleteButton.waitForExistence(timeout: 5), "缺少删除手动规则按钮")
        deleteButton.tap()
        XCTAssertTrue(waitForNonExistence(anyElement(in: app, prefix: "replace.manual.row."), timeout: 8), "删除手动规则后规则行仍存在")
        attachScreenshot(named: "37-reader-replace-after-delete")
        closeSheet(in: app, title: "替换净化 · 本章预览")
        XCTAssertTrue(waitForStatusContains(in: app, ".r0.rm0", timeout: 10), "删除手动规则后探针未回到 r0.rm0")
    }

    // MARK: - Test 1b: 选字菜单「替换净化」预填且面板可交互

    @MainActor
    func testReplaceFromSelectionPrefillsManualPattern() throws {
        let app = launchFresh()
        importSampleBook(in: app)
        let card = app.buttons["bookshelf.book.测试样书"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "导入后书架未显示《测试样书》")
        card.tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 30), "阅读器未就绪")

        let paragraphPoint = app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.4))
        paragraphPoint.press(forDuration: 1.4)
        let replaceAction = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "替换净化")).firstMatch
        XCTAssertTrue(replaceAction.waitForExistence(timeout: 8), "长按后未出现「替换净化」菜单")
        replaceAction.tap()

        let title = "替换净化 · 本章预览"
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 10), "选字进入替换面板未出现")
        let patternField = anyElement(in: app, id: "replace.manual.pattern")
        XCTAssertTrue(patternField.waitForExistence(timeout: 5), "替换面板缺少手动规则输入框")
        let value = (patternField.value as? String) ?? ""
        XCTAssertFalse(value.isEmpty, "选字进入时查找内容未预填")
        XCTAssertNotEqual(value, "查找内容（字面量或正则）", "查找内容仍是占位文案，未预填选中文字")
        attachScreenshot(named: "38-reader-replace-from-selection")

        // 面板必须可交互：完成按钮能正常关闭（回归整页无响应）
        closeSheet(in: app, title: title)
    }

    // MARK: - Test 2: 全局替换规则管理 + 阅读器生效

    @MainActor
    func testGlobalReplaceRulesCRUDAndReaderIntegration() throws {
        let app = launchFresh()
        importSampleBook(in: app)

        // 我的 → 替换净化
        tabButton("我的", in: app).tap()
        openReplaceRules(in: app)
        XCTAssertTrue(app.navigationBars["替换净化"].waitForExistence(timeout: 8), "替换净化管理页未出现")
        XCTAssertTrue(app.staticTexts["还没有替换净化规则"].waitForExistence(timeout: 5), "空列表提示未出现")
        attachScreenshot(named: "38-replace-rules-empty")

        // 新增规则
        app.buttons["replaceRules.add"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["新增替换规则"].waitForExistence(timeout: 6), "新增规则表单未出现")
        let nameField = anyElement(in: app, id: "replaceRule.name")
        XCTAssertTrue(nameField.waitForExistence(timeout: 5), "缺少规则名称输入框")
        nameField.tap()
        nameField.typeText("清晨替换")
        let patternField = anyElement(in: app, id: "replaceRule.pattern")
        scrollTo(patternField, in: app)
        patternField.tap()
        patternField.typeText("清晨的薄雾")
        let replacementField = anyElement(in: app, id: "replaceRule.replacement")
        scrollTo(replacementField, in: app)
        replacementField.tap()
        replacementField.typeText("黎明的薄雾")
        attachScreenshot(named: "39-replace-rule-editor")
        app.buttons["replaceRule.save"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["替换净化"].waitForExistence(timeout: 8), "保存后未返回规则列表")
        let row = anyElement(in: app, prefix: "replaceRules.row.")
        XCTAssertTrue(waitForLabel(row, contains: "清晨替换", timeout: 6), "规则列表未显示新规则")
        attachScreenshot(named: "40-replace-rules-list")

        // 停用再启用
        let toggle = anyElement(in: app, prefix: "replaceRules.toggle.")
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "缺少规则启停开关")
        toggle.tap()
        XCTAssertTrue(waitForSwitchValue(toggle, value: "0", timeout: 6), "规则未停用")
        toggle.tap()
        XCTAssertTrue(waitForSwitchValue(toggle, value: "1", timeout: 6), "规则未重新启用")

        // 左滑编辑（校验回填后取消）
        row.swipeLeft()
        let edit = app.buttons["编辑"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 5), "左滑未出现编辑按钮")
        edit.tap()
        XCTAssertTrue(app.navigationBars["编辑替换规则"].waitForExistence(timeout: 6), "编辑表单未出现")
        let editName = anyElement(in: app, id: "replaceRule.name")
        XCTAssertEqual(editName.value as? String, "清晨替换", "编辑表单未回填规则名称")
        attachScreenshot(named: "41-replace-rule-edit")
        app.buttons["replaceRule.cancel"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["替换净化"].waitForExistence(timeout: 6), "取消编辑后未返回列表")

        // 回到书架进入阅读器：全局规则已生效
        tabButton("书架", in: app).tap()
        let card = app.buttons["bookshelf.book.测试样书"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 8), "书架未显示测试书")
        card.tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 30), "阅读器未就绪")
        XCTAssertTrue(waitForStatusContains(in: app, ".r1.rm", timeout: 10), "阅读器未应用全局替换规则")
        openReplacePreview(in: app)
        XCTAssertTrue(app.navigationBars["替换净化 · 本章预览"].waitForExistence(timeout: 8), "替换面板未出现")
        let previewText = anyElement(in: app, id: "replace.preview.text")
        XCTAssertTrue(waitForLabel(previewText, contains: "黎明的薄雾", timeout: 8), "全局规则预览未包含替换结果")
        XCTAssertFalse(previewText.label.contains("清晨的薄雾"), "全局规则预览仍包含原文")
        attachScreenshot(named: "42-reader-global-replace")
        closeSheet(in: app, title: "替换净化 · 本章预览")
        openMenu(in: app)
        app.buttons["reader.back"].firstMatch.tap()
        XCTAssertTrue(anyElement(in: app, id: "accessory.continueReading").waitForExistence(timeout: 10), "返回书架失败")

        // 回到我的 → 替换净化删除规则
        tabButton("我的", in: app).tap()
        if !app.navigationBars["替换净化"].waitForExistence(timeout: 2) {
            openReplaceRules(in: app)
        }
        XCTAssertTrue(app.navigationBars["替换净化"].waitForExistence(timeout: 6), "未回到替换净化管理页")
        let rowAgain = anyElement(in: app, prefix: "replaceRules.row.")
        XCTAssertTrue(rowAgain.waitForExistence(timeout: 5), "规则行未显示")
        rowAgain.swipeLeft()
        let delete = app.buttons["删除"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 5), "左滑未出现删除按钮")
        delete.tap()
        XCTAssertTrue(app.staticTexts["还没有替换净化规则"].waitForExistence(timeout: 8), "删除规则后列表未清空")
        attachScreenshot(named: "43-replace-rules-after-delete")
    }

    // MARK: - Helpers

    @MainActor
    private func launchFresh() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-reset"]
        app.launch()
        XCTAssertTrue(app.staticTexts["书架还是空的"].waitForExistence(timeout: 15), "书架空态未出现")
        attachScreenshot(named: "01-bookshelf-empty")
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
        attachScreenshot(named: "02-import-result")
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
    private func readerStatus(in app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'ch' AND label CONTAINS '.u'")).firstMatch
    }

    @MainActor
    @discardableResult
    private func waitForStatus(in app: XCUIApplication, prefix: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let element = readerStatus(in: app)
            if element.exists, element.label.hasPrefix(prefix) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        let current = readerStatus(in: app)
        XCTFail("等待阅读器状态前缀 \(prefix) 超时，当前：\(current.exists ? current.label : "无")")
        return false
    }

    @MainActor
    @discardableResult
    private func waitForStatusContains(in app: XCUIApplication, _ needle: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let element = readerStatus(in: app)
            if element.exists, element.label.contains(needle) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        let current = readerStatus(in: app)
        XCTFail("等待阅读器状态包含 \(needle) 超时，当前：\(current.exists ? current.label : "无")")
        return false
    }

    @MainActor
    private func segmentButton(_ label: String, in app: XCUIApplication) -> XCUIElement {
        let segmented = app.segmentedControls.buttons[label].firstMatch
        return segmented.exists ? segmented : app.buttons[label].firstMatch
    }

    @MainActor
    private func selectSegment(
        _ label: String, in app: XCUIApplication, expecting element: XCUIElement, contains needle: String
    ) {
        var attempts = 0
        while attempts < 3 {
            let button = segmentButton(label, in: app)
            guard button.waitForExistence(timeout: 3) else { break }
            button.tap()
            if waitForLabel(element, contains: needle, timeout: 3) { return }
            attempts += 1
        }
        XCTFail("切换对比模式「\(label)」失败，当前文本：\(element.exists ? String(element.label.prefix(60)) : "无")")
    }

    @MainActor
    private func waitForLabel(_ element: XCUIElement, contains needle: String, timeout: TimeInterval) -> Bool {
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
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["reader.toc"].waitForExistence(timeout: 6), "阅读菜单未出现")
    }

    /// 替换净化已移至顶栏「更多」菜单；菜单项 identifier 偶发丢失时按文案兜底。
    @MainActor
    private func openReplacePreview(in app: XCUIApplication) {
        openMenu(in: app)
        anyElement(in: app, id: "reader.more").tap()
        let replace = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ OR label == %@", "reader.replace", "替换净化"
        )).firstMatch
        XCTAssertTrue(replace.waitForExistence(timeout: 5), "更多菜单缺少替换净化入口")
        replace.tap()
    }

    @MainActor
    private func closeSheet(in app: XCUIApplication, title: String) {
        let done = app.buttons["完成"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5), "面板缺少完成按钮")
        done.tap()
        XCTAssertTrue(app.navigationBars[title].waitForNonExistence(timeout: 6), "面板未关闭")
    }

    private enum SwipeDirection { case up, down }

    @MainActor
    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication, direction: SwipeDirection = .up, maxSwipes: Int = 8) {
        var swipes = 0
        while !(element.exists && element.isHittable) && swipes < maxSwipes {
            if direction == .up {
                app.swipeUp(velocity: .slow)
            } else {
                app.swipeDown(velocity: .slow)
            }
            swipes += 1
        }
    }

    @MainActor
    private func tabButton(_ title: String, in app: XCUIApplication) -> XCUIElement {
        let inTabBar = app.tabBars.buttons[title]
        return inTabBar.exists ? inTabBar : app.buttons[title]
    }

    @MainActor
    private func openReplaceRules(in app: XCUIApplication) {
        let entry = app.buttons["profile.replaceRules"].firstMatch
        if entry.waitForExistence(timeout: 3) {
            entry.tap()
            return
        }
        let label = app.staticTexts["替换净化"].firstMatch
        XCTAssertTrue(label.waitForExistence(timeout: 5), "我的页缺少替换净化入口")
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
