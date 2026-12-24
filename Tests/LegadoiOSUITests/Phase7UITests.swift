import XCTest

/// Phase 7 UI：RSS 刷新/阅读模式/收藏/记录，以及「我的」页订阅与规则入口和字典查词。
final class Phase7UITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private let feedURL = "https://rss.fixture.test/feed"
    private let firstArticleURL = "https://rss.fixture.test/post/1"

    @MainActor
    func testPhase7RSSRefreshReadStarAndModes() throws {
        let app = launchFreshRSS()
        tabButton("我的", in: app).tap()
        let articlesEntry = anyElement(in: app, id: "profile.rssArticles")
        scrollTo(articlesEntry, in: app, maxSwipes: 10)
        XCTAssertTrue(articlesEntry.waitForExistence(timeout: 5), "我的页缺少订阅文章入口")
        articlesEntry.tap()
        XCTAssertTrue(app.navigationBars["订阅"].waitForExistence(timeout: 8), "订阅页未出现")

        let chip = anyElement(in: app, id: "rss.sourceChip.\(feedURL)")
        XCTAssertTrue(chip.waitForExistence(timeout: 8), "夹具订阅源未加载")
        attachScreenshot(named: "phase7-01-rss-seeded")

        let refresh = anyElement(in: app, id: "rss.refresh")
        XCTAssertTrue(refresh.waitForExistence(timeout: 5), "缺少刷新按钮")
        refresh.tap()

        let article = anyElement(in: app, id: "rss.article.\(firstArticleURL)")
        scrollTo(article, in: app)
        XCTAssertTrue(article.waitForExistence(timeout: 20), "刷新后未出现夹具文章")
        XCTAssertTrue(waitForLabel(article, contains: "夹具文章一：晨间随笔", timeout: 5), "文章行标题不正确")
        attachScreenshot(named: "phase7-02-rss-articles")

        article.tap()
        XCTAssertTrue(app.navigationBars["测试订阅源"].waitForExistence(timeout: 8), "RSS 阅读页未出现")
        let title = anyElement(in: app, id: "rssReader.title")
        XCTAssertTrue(title.waitForExistence(timeout: 15), "阅读页未显示文章标题")
        XCTAssertTrue(waitForLabel(title, contains: "夹具文章一：晨间随笔", timeout: 5), "阅读页标题不正确")
        XCTAssertTrue(waitForText(in: app, containing: "这是第一篇夹具正文", timeout: 10), "阅读页未显示缓存正文")
        attachScreenshot(named: "phase7-03-rss-reader")

        let star = anyElement(in: app, id: "rssReader.star")
        XCTAssertTrue(star.waitForExistence(timeout: 5), "阅读页缺少收藏按钮")
        star.tap()
        XCTAssertTrue(waitForLabel(star, contains: "取消收藏", timeout: 5), "收藏后按钮未变为取消收藏")

        let webSegment = app.segmentedControls["rssReader.mode"].buttons["网页"]
        if webSegment.waitForExistence(timeout: 3) {
            webSegment.tap()
        } else {
            app.buttons["网页"].firstMatch.tap()
        }
        XCTAssertTrue(anyElement(in: app, id: "rssReader.webView").waitForExistence(timeout: 10), "网页阅读模式未出现")
        attachScreenshot(named: "phase7-04-rss-reader-web")

        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["订阅"].waitForExistence(timeout: 8), "未回到订阅列表")

        let starSegment = segmentStarting(with: "收藏", in: app)
        XCTAssertTrue(starSegment.waitForExistence(timeout: 5), "缺少收藏分区")
        starSegment.tap()
        let starRow = anyElement(in: app, id: "rss.starRow.\(firstArticleURL)")
        XCTAssertTrue(starRow.waitForExistence(timeout: 8), "收藏分区未显示已收藏文章")
        attachScreenshot(named: "phase7-05-rss-stars")

        let recordSegment = segmentStarting(with: "记录", in: app)
        XCTAssertTrue(recordSegment.waitForExistence(timeout: 5), "缺少记录分区")
        recordSegment.tap()
        let recordRow = anyElement(in: app, prefix: "rss.recordRow.")
        XCTAssertTrue(recordRow.waitForExistence(timeout: 8), "阅读记录分区为空")
        XCTAssertTrue(waitForLabel(recordRow, contains: "夹具文章一", timeout: 5), "阅读记录未包含刚读的文章")
        attachScreenshot(named: "phase7-06-rss-records")
    }

    @MainActor
    func testPhase7ProfileRulesEntriesAndDictLookup() throws {
        let app = launchFreshRSS()
        tabButton("我的", in: app).tap()

        // 订阅源管理
        let sourcesEntry = anyElement(in: app, id: "profile.rssSources")
        scrollTo(sourcesEntry, in: app, maxSwipes: 10)
        XCTAssertTrue(sourcesEntry.waitForExistence(timeout: 5), "我的页缺少订阅源管理入口")
        sourcesEntry.tap()
        XCTAssertTrue(app.navigationBars["订阅源管理"].waitForExistence(timeout: 8), "订阅源管理页未出现")
        XCTAssertTrue(anyElement(in: app, id: "rssSources.add").waitForExistence(timeout: 5), "缺少添加订阅源按钮")
        XCTAssertTrue(app.staticTexts["测试订阅源"].firstMatch.waitForExistence(timeout: 5), "未显示夹具订阅源")
        attachScreenshot(named: "phase7-07-rss-source-list")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // 规则订阅：检查更新 → 确认应用
        let ruleSubsEntry = anyElement(in: app, id: "profile.ruleSubs")
        scrollTo(ruleSubsEntry, in: app)
        XCTAssertTrue(ruleSubsEntry.waitForExistence(timeout: 5), "我的页缺少规则订阅入口")
        ruleSubsEntry.tap()
        XCTAssertTrue(app.navigationBars["规则订阅"].waitForExistence(timeout: 8), "规则订阅页未出现")
        // 行容器的 ruleSubs.row.1 identifier 会覆盖子元素 identifier，用按钮标题定位。
        let check = app.buttons.matching(NSPredicate(format: "label == %@", "检查更新")).firstMatch
        XCTAssertTrue(check.waitForExistence(timeout: 5), "缺少规则订阅检查按钮")
        attachScreenshot(named: "phase7-08-rule-subs")
        check.tap()
        let apply = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "应用更新")).firstMatch
        if apply.waitForExistence(timeout: 6) {
            apply.tap()
        }
        XCTAssertTrue(waitForText(in: app, containing: "已应用", timeout: 10), "规则订阅应用后未显示结果")
        attachScreenshot(named: "phase7-09-rule-subs-applied")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // 字典规则 → 选词查词 → 夹具结果
        let dictEntry = anyElement(in: app, id: "profile.dictRules")
        scrollTo(dictEntry, in: app)
        XCTAssertTrue(dictEntry.waitForExistence(timeout: 5), "我的页缺少字典规则入口")
        dictEntry.tap()
        XCTAssertTrue(app.navigationBars["字典规则"].waitForExistence(timeout: 8), "字典规则页未出现")
        attachScreenshot(named: "phase7-10a-dict-rules")
        let lookupButton = anyElement(in: app, id: "dictRules.lookup")
        XCTAssertTrue(lookupButton.waitForExistence(timeout: 5), "缺少选词查词入口")
        lookupButton.tap()
        XCTAssertTrue(app.navigationBars["选词查词"].waitForExistence(timeout: 8), "选词查词页未出现")
        let keyField = anyElement(in: app, id: "dictLookup.key")
        XCTAssertTrue(keyField.waitForExistence(timeout: 5), "缺少查词输入框")
        keyField.tap()
        keyField.typeText("测试")
        anyElement(in: app, id: "dictLookup.search").tap()
        let result = anyElement(in: app, id: "dictLookup.result")
        XCTAssertTrue(result.waitForExistence(timeout: 15), "查词结果未出现")
        XCTAssertTrue(waitForLabel(result, contains: "考查、测验某物的性能或效果", timeout: 6), "查词结果未包含夹具释义")
        attachScreenshot(named: "phase7-10-dict-lookup")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["字典规则"].waitForExistence(timeout: 8), "未回到字典规则页")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // TXT 目录规则
        let txtEntry = anyElement(in: app, id: "profile.txtTocRules")
        scrollTo(txtEntry, in: app)
        XCTAssertTrue(txtEntry.waitForExistence(timeout: 5), "我的页缺少 TXT 目录规则入口")
        txtEntry.tap()
        XCTAssertTrue(app.navigationBars["TXT 目录规则"].waitForExistence(timeout: 8), "TXT 目录规则页未出现")
        XCTAssertTrue(anyElement(in: app, id: "txtRules.verify").waitForExistence(timeout: 5), "缺少 TXT 分章验证入口")
        attachScreenshot(named: "phase7-11-txt-rules")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // 订阅缓存
        let cacheEntry = anyElement(in: app, id: "profile.rssCache")
        scrollTo(cacheEntry, in: app)
        XCTAssertTrue(cacheEntry.waitForExistence(timeout: 5), "我的页缺少订阅缓存入口")
        cacheEntry.tap()
        XCTAssertTrue(app.navigationBars["订阅缓存"].waitForExistence(timeout: 8), "订阅缓存页未出现")
        XCTAssertTrue(anyElement(in: app, id: "rssCache.maxPerSource").waitForExistence(timeout: 5), "缺少订阅缓存上限设置")
        attachScreenshot(named: "phase7-12-rss-cache")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // 高亮规则（夹具提供多分组 / 启停状态规则）
        for _ in 0..<8 { app.swipeDown(velocity: .fast) }
        let highlightEntry = anyElement(in: app, id: "profile.highlightRules")
        scrollTo(highlightEntry, in: app)
        XCTAssertTrue(highlightEntry.waitForExistence(timeout: 5), "我的页缺少高亮规则入口")
        highlightEntry.tap()
        XCTAssertTrue(app.navigationBars["高亮规则"].waitForExistence(timeout: 8), "高亮规则页未出现")
        XCTAssertTrue(anyElement(in: app, id: "highlightRules.groupChip.all").waitForExistence(timeout: 5), "缺少高亮规则分组筛选")
        attachScreenshot(named: "phase7-13-highlight-rules")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // 替换净化（夹具提供 3 条规则）
        for _ in 0..<8 { app.swipeDown(velocity: .fast) }
        let replaceEntry = anyElement(in: app, id: "profile.replaceRules")
        scrollTo(replaceEntry, in: app)
        XCTAssertTrue(replaceEntry.waitForExistence(timeout: 5), "我的页缺少替换净化入口")
        replaceEntry.tap()
        XCTAssertTrue(app.navigationBars["替换净化"].waitForExistence(timeout: 8), "替换净化页未出现")
        XCTAssertTrue(anyElement(in: app, id: "replaceRules.add").waitForExistence(timeout: 5), "缺少新增替换规则按钮")
        attachScreenshot(named: "phase7-14-replace-rules")
    }

    // MARK: - Helpers

    @MainActor
    private func launchFreshRSS() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-reset", "--uitest-rss-fixture"]
        app.launch()
        return app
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
    private func waitForLabel(_ element: XCUIElement, contains needle: String, timeout: TimeInterval = 6) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists, element.label.contains(needle) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return element.exists && element.label.contains(needle)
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
    /// 底部悬浮“继续阅读”+ TabBar 会盖住表尾，isHittable 对被盖住的行仍为 true。
    /// 滚到目标行完整露在悬浮条上方再返回。
    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication, maxSwipes: Int = 8) {
        let accessory = app.descendants(matching: .any)["accessory.continueReading"].firstMatch
        var swipes = 0
        while swipes < maxSwipes {
            let limit = accessory.exists ? accessory.frame.minY - 8 : app.frame.height - 140
            if element.exists && element.isHittable && element.frame.maxY <= limit { break }
            if element.exists && element.frame.minY < 120 { app.swipeDown(velocity: .slow) } else { app.swipeUp(velocity: .slow) }
            swipes += 1
        }
    }

    @MainActor
    private func tabButton(_ title: String, in app: XCUIApplication) -> XCUIElement {
        let inTabBar = app.tabBars.buttons[title]
        return inTabBar.exists ? inTabBar : app.buttons[title]
    }

    @MainActor
    private func segmentStarting(with prefix: String, in app: XCUIApplication) -> XCUIElement {
        let predicate = NSPredicate(format: "label BEGINSWITH %@", prefix)
        let segmented = app.segmentedControls.buttons.matching(predicate).firstMatch
        return segmented.exists ? segmented : app.buttons.matching(predicate).firstMatch
    }

    @MainActor
    private func attachScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
