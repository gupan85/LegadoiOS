import XCTest

/// Phase 4 UI：阅读器书内搜索（关键词/正则/范围/替换净化选项、结果列表、跳转与页内高亮）。
final class Phase4SearchUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testReaderBookSearchResultsJumpAndScope() throws {
        let app = launchFresh()
        importSampleBook(in: app)
        let card = app.buttons["bookshelf.book.测试样书"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "导入后书架未显示《测试样书》")
        card.tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 30), "阅读器未就绪")
        XCTAssertTrue(waitForStatusContains(in: app, ".sr0", timeout: 10), "初始搜索探针应为 sr0")

        openMenu(in: app)
        let searchButton = app.buttons["reader.search"].firstMatch
        XCTAssertTrue(searchButton.waitForExistence(timeout: 5), "底栏缺少搜索入口")
        XCTAssertEqual(searchButton.label, "搜索", "底栏搜索按钮无障碍名称应为「搜索」")
        XCTAssertEqual(app.buttons.matching(identifier: "reader.search").count, 1, "搜索入口应只保留底栏一处")
        let bookmarksButton = app.buttons["reader.bookmarks"].firstMatch
        let progressButton = app.buttons["reader.progress"].firstMatch
        XCTAssertGreaterThan(searchButton.frame.minX, bookmarksButton.frame.maxX - 1, "搜索按钮应位于底栏书签右侧")
        XCTAssertLessThan(searchButton.frame.maxX, progressButton.frame.minX + 1, "搜索按钮应位于底栏进度左侧")
        searchButton.tap()
        XCTAssertTrue(app.navigationBars["书内搜索"].waitForExistence(timeout: 8), "书内搜索面板未出现")
        attachScreenshot(named: "55-reader-search-idle")

        // 输入关键词并搜索
        let field = anyElement(in: app, id: "reader.search.field")
        XCTAssertTrue(field.waitForExistence(timeout: 5), "缺少搜索输入框")
        field.tap()
        field.typeText("薄雾")
        let submit = anyElement(in: app, id: "reader.search.submit")
        XCTAssertTrue(submit.waitForExistence(timeout: 4), "缺少搜索按钮")
        submit.tap()
        let summary = anyElement(in: app, id: "reader.search.summary")
        XCTAssertTrue(waitForLabel(summary, contains: "找到 32 处", timeout: 12), "全书搜索「薄雾」应找到 32 处")
        XCTAssertTrue(waitForLabel(summary, contains: "覆盖 12 章", timeout: 4), "搜索应覆盖 12 章")
        XCTAssertTrue(waitForStatusContains(in: app, ".sr32", timeout: 8), "搜索探针应更新为 sr32")
        let firstRow = anyElement(in: app, prefix: "reader.search.row.")
        XCTAssertTrue(firstRow.waitForExistence(timeout: 6), "搜索结果列表为空")
        XCTAssertTrue(waitForLabel(firstRow, contains: "第一章", timeout: 4), "首条结果应属于第一章")
        XCTAssertTrue(waitForLabel(firstRow, contains: "薄雾", timeout: 4), "首条结果片段应包含关键词")
        attachScreenshot(named: "56-reader-search-results")

        // 点击第二章结果：跳转跨章并显示页内搜索高亮
        let secondChapterRow = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "reader.search.row.", "第二章")
        ).firstMatch
        XCTAssertTrue(secondChapterRow.waitForExistence(timeout: 6), "结果列表缺少第二章命中")
        secondChapterRow.tap()
        XCTAssertTrue(app.navigationBars["书内搜索"].waitForNonExistence(timeout: 6), "点击结果后面板未关闭")
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch2.", timeout: 20), "跳转后应进入第二章")
        XCTAssertTrue(waitForStatusContains(in: app, ".sr32", timeout: 8), "跳转后搜索探针应保持 sr32")
        attachScreenshot(named: "57-reader-search-jump-highlight")

        // 重新打开搜索：条件与结果保留，切换范围为「向前」
        openMenu(in: app)
        app.buttons["reader.search"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["书内搜索"].waitForExistence(timeout: 8), "书内搜索面板未再次出现")
        XCTAssertTrue(waitForLabel(summary, contains: "找到 32 处", timeout: 5), "重新打开后应保留上次结果")
        let upSegment = app.segmentedControls["reader.search.scope"].buttons["向前"]
        if upSegment.waitForExistence(timeout: 4) {
            upSegment.tap()
        } else {
            let fallback = app.buttons["向前"].firstMatch
            XCTAssertTrue(fallback.waitForExistence(timeout: 4), "缺少「向前」范围选项")
            fallback.tap()
        }
        submit.tap()
        XCTAssertTrue(waitForLabel(summary, contains: "找到", timeout: 12), "向前搜索未完成")
        let upRow = anyElement(in: app, prefix: "reader.search.row.")
        XCTAssertTrue(upRow.waitForExistence(timeout: 6), "向前搜索结果为空")
        XCTAssertTrue(waitForLabel(upRow, contains: "第一章", timeout: 6), "向前搜索首条应来自第一章")
        attachScreenshot(named: "58-reader-search-scope-up")

        let done = anyElement(in: app, id: "reader.search.done")
        XCTAssertTrue(done.waitForExistence(timeout: 4), "缺少完成按钮")
        done.tap()
        XCTAssertTrue(app.navigationBars["书内搜索"].waitForNonExistence(timeout: 6), "搜索面板未关闭")
    }

    @MainActor
    func testReaderBookSearchRegexErrorEmptyStateAndClear() throws {
        let app = launchFresh()
        importSampleBook(in: app)
        let card = app.buttons["bookshelf.book.测试样书"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "导入后书架未显示《测试样书》")
        card.tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 30), "阅读器未就绪")

        openMenu(in: app)
        app.buttons["reader.search"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["书内搜索"].waitForExistence(timeout: 8), "书内搜索面板未出现")
        let field = anyElement(in: app, id: "reader.search.field")
        let submit = anyElement(in: app, id: "reader.search.submit")
        let summary = anyElement(in: app, id: "reader.search.summary")
        XCTAssertTrue(field.waitForExistence(timeout: 5), "缺少搜索输入框")

        // 开启正则并输入非法表达式
        let regexSwitch = app.switches["reader.search.regex"].firstMatch
        XCTAssertTrue(regexSwitch.waitForExistence(timeout: 4), "缺少正则开关")
        XCTAssertTrue(setSwitch(regexSwitch, on: true, in: app), "正则开关未开启")
        field.tap()
        field.typeText("(")
        submit.tap()
        XCTAssertTrue(waitForLabel(summary, contains: "正则表达式无效", timeout: 8), "非法正则应显示校验错误")
        attachScreenshot(named: "59-reader-search-invalid-regex")

        // 关闭正则、清空后搜索不存在的关键词 → 空结果态
        XCTAssertTrue(setSwitch(regexSwitch, on: false, in: app), "正则开关未关闭")
        let clear = anyElement(in: app, id: "reader.search.clear")
        XCTAssertTrue(clear.waitForExistence(timeout: 4), "缺少清空按钮")
        clear.tap()
        XCTAssertTrue(waitForLabel(summary, contains: "支持全书", timeout: 5), "清空后应回到初始提示")
        field.tap()
        field.typeText("不存在的词组")
        submit.tap()
        XCTAssertTrue(waitForLabel(summary, contains: "未找到", timeout: 10), "无结果时应显示未找到提示")
        let empty = anyElement(in: app, id: "reader.search.empty")
        XCTAssertTrue(empty.waitForExistence(timeout: 6), "无结果时应显示空态占位")
        attachScreenshot(named: "60-reader-search-empty")

        // 清空并关闭面板
        clear.tap()
        XCTAssertTrue(waitForLabel(summary, contains: "支持全书", timeout: 5), "再次清空后应回到初始提示")
        let done = anyElement(in: app, id: "reader.search.done")
        done.tap()
        XCTAssertTrue(app.navigationBars["书内搜索"].waitForNonExistence(timeout: 6), "搜索面板未关闭")
        XCTAssertTrue(waitForStatusContains(in: app, ".sr0", timeout: 8), "清空后搜索探针应回到 sr0")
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
    private func waitForLabel(_ element: XCUIElement, contains needle: String, timeout: TimeInterval = 6) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists, element.label.contains(needle) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return element.exists && element.label.contains(needle)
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

    /// 可靠地切换 SwiftUI Toggle：优先点元素中心，未生效则点右侧开关本体；每次重试前等待动画结束。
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
    private func attachScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
