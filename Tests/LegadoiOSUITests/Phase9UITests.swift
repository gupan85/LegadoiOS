import XCTest

/// Phase 9 UI：生态增强页面（主题包导出、底栏皮肤、应用图标、辅助键盘、欢迎页）与高亮规则分组。
final class Phase9UITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testPhase9ProfileEcosystemScreensAndThemeArchive() throws {
        let app = launchFresh()
        tabButton("我的", in: app).tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 8), "我的页未出现")

        // 辅助键盘入口在「我的」页上部，先访问，避免从下方返回时 List 惰性回收导致找不到。
        let keyboardEntry = anyElement(in: app, id: "profile.keyboardAssist")
        scrollTo(keyboardEntry, in: app, maxSwipes: 8)
        XCTAssertTrue(keyboardEntry.waitForExistence(timeout: 5), "我的页缺少辅助键盘入口")
        keyboardEntry.tap()
        XCTAssertTrue(app.navigationBars["辅助键盘"].waitForExistence(timeout: 8), "辅助键盘页未出现")
        let newKey = anyElement(in: app, id: "keyboardAssist.newKey")
        let newValue = anyElement(in: app, id: "keyboardAssist.newValue")
        XCTAssertTrue(newKey.waitForExistence(timeout: 5), "辅助键盘页缺少新增输入框")
        let countLabel = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '/50'")).firstMatch
        XCTAssertTrue(countLabel.exists, "辅助键盘页缺少数量计数")
        let countBefore = Int(countLabel.label.replacingOccurrences(of: "新增（", with: "").components(separatedBy: "/").first ?? "") ?? 0
        // 上一次运行已把 @test: 写入 UserDefaults，重复条目会被拒绝；用带时间戳的触发词保证可添加。
        let unique = Int(Date().timeIntervalSince1970) % 100000
        newKey.tap()
        newKey.typeText("@ui\(unique):")
        newValue.tap()
        newValue.typeText("<\(unique)>")
        anyElement(in: app, id: "keyboardAssist.add").tap()
        // 新行在键盘下方/列表惰性渲染，不保证在无障碍树里；计数由 N 变为 N+1 即证明已添加。
        XCTAssertTrue(waitForLabel(countLabel, contains: "\(countBefore + 1)/50", timeout: 6), "新增辅助按键计数未更新")
        attachScreenshot(named: "phase9-07-keyboard-assist")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        let themeEntry = anyElement(in: app, id: "profile.themeArchive")
        scrollTo(themeEntry, in: app, maxSwipes: 12)
        XCTAssertTrue(themeEntry.waitForExistence(timeout: 5), "我的页缺少主题导入导出入口")
        attachScreenshot(named: "phase9-01-profile-ecosystem")
        themeEntry.tap()
        XCTAssertTrue(app.navigationBars["主题导入导出"].waitForExistence(timeout: 8), "主题导入导出页未出现")
        let exportButton = anyElement(in: app, id: "themeArchive.export")
        XCTAssertTrue(exportButton.waitForExistence(timeout: 5), "缺少生成主题包按钮")
        attachScreenshot(named: "phase9-02-theme-archive")
        exportButton.tap()
        XCTAssertTrue(anyElement(in: app, id: "themeArchive.preview").waitForExistence(timeout: 8), "导出后未显示主题包预览")
        // List 惰性渲染：成功状态在更下方，滚动后才进入无障碍树。
        let status = anyElement(in: app, id: "themeArchive.status")
        scrollTo(status, in: app, maxSwipes: 6)
        XCTAssertTrue(waitForLabel(status, contains: "已生成主题包", timeout: 8), "主题包导出未显示成功状态")
        attachScreenshot(named: "phase9-03-theme-archive-exported")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        let skinEntry = anyElement(in: app, id: "profile.bottomBarSkin")
        scrollTo(skinEntry, in: app, maxSwipes: 12)
        XCTAssertTrue(skinEntry.waitForExistence(timeout: 5), "我的页缺少底栏皮肤入口")
        skinEntry.tap()
        XCTAssertTrue(app.navigationBars["底栏皮肤"].waitForExistence(timeout: 8), "底栏皮肤页未出现")
        let inkSkin = anyElement(in: app, id: "bottomBarSkin.ink")
        XCTAssertTrue(inkSkin.waitForExistence(timeout: 5), "缺少水墨皮肤选项")
        attachScreenshot(named: "phase9-04-bottom-bar-skin")
        inkSkin.tap()
        let currentSkin = anyElement(in: app, id: "bottomBarSkin.current")
        XCTAssertTrue(waitForLabel(currentSkin, contains: "水墨", timeout: 6), "切换底栏皮肤未生效")
        attachScreenshot(named: "phase9-05-bottom-bar-skin-ink")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        let iconEntry = anyElement(in: app, id: "profile.appIcon")
        scrollTo(iconEntry, in: app, maxSwipes: 12)
        XCTAssertTrue(iconEntry.waitForExistence(timeout: 5), "我的页缺少应用图标入口")
        iconEntry.tap()
        XCTAssertTrue(app.navigationBars["应用图标"].waitForExistence(timeout: 8), "应用图标页未出现")
        XCTAssertTrue(anyElement(in: app, id: "appIcon.current").waitForExistence(timeout: 5), "应用图标页缺少当前图标")
        XCTAssertTrue(anyElement(in: app, id: "appIcon.night").waitForExistence(timeout: 5), "应用图标页缺少夜读图标")
        attachScreenshot(named: "phase9-06-app-icon")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        let welcomeEntry = anyElement(in: app, id: "profile.welcome")
        scrollTo(welcomeEntry, in: app, maxSwipes: 12)
        XCTAssertTrue(welcomeEntry.waitForExistence(timeout: 5), "我的页缺少欢迎页入口")
        welcomeEntry.tap()
        XCTAssertTrue(app.navigationBars["欢迎页"].waitForExistence(timeout: 8), "欢迎页未出现")
        XCTAssertTrue(anyElement(in: app, id: "welcome.hero").waitForExistence(timeout: 5), "欢迎页缺少头图")
        attachScreenshot(named: "phase9-08-welcome")
        let start = anyElement(in: app, id: "welcome.start")
        scrollTo(start, in: app, maxSwipes: 8)
        XCTAssertTrue(start.waitForExistence(timeout: 5), "欢迎页缺少开始按钮")
        attachScreenshot(named: "phase9-09-welcome-bottom")
        start.tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 8), "欢迎页确认后未返回我的页")

        // 数据与关于分组：只读统计行与免责声明带图标，且免责声明仍可正常进入合规页
        let disclaimerEntry = anyElement(in: app, id: "profile.disclaimer")
        scrollTo(disclaimerEntry, in: app, maxSwipes: 6)
        XCTAssertTrue(disclaimerEntry.waitForExistence(timeout: 5), "我的页缺少免责声明入口")
        XCTAssertEqual(disclaimerEntry.label, "免责声明、隐私与开源许可", "免责声明菜单文案应保持不变")
        for label in ["藏书", "书源", "数据库", "版本", "开源许可"] {
            XCTAssertTrue(app.staticTexts[label].firstMatch.exists, "缺少信息行：\(label)")
        }
        attachScreenshot(named: "phase9-10-profile-info-icons")
        disclaimerEntry.tap()
        XCTAssertTrue(app.navigationBars["免责声明与开源许可"].waitForExistence(timeout: 8), "免责声明页未出现")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 8), "免责声明页未返回我的页")
    }

    @MainActor
    func testPhase9HighlightRulesGroupCreate() throws {
        let app = launchFresh()
        tabButton("我的", in: app).tap()
        let rulesEntry = anyElement(in: app, id: "profile.highlightRules")
        scrollTo(rulesEntry, in: app, maxSwipes: 8)
        XCTAssertTrue(rulesEntry.waitForExistence(timeout: 5), "我的页缺少高亮规则入口")
        rulesEntry.tap()
        XCTAssertTrue(app.navigationBars["高亮规则"].waitForExistence(timeout: 8), "高亮规则页未出现")
        let add = anyElement(in: app, id: "highlightRules.add")
        XCTAssertTrue(add.waitForExistence(timeout: 5), "缺少新增高亮规则按钮")
        add.tap()
        XCTAssertTrue(app.navigationBars["新增高亮规则"].waitForExistence(timeout: 6), "新增高亮规则页未出现")

        let name = anyElement(in: app, id: "highlightRule.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5), "缺少规则名称输入框")
        name.tap()
        name.typeText("测试分组规则")
        let group = anyElement(in: app, id: "highlightRule.group")
        group.tap()
        group.typeText("测试分组")
        let pattern = anyElement(in: app, id: "highlightRule.pattern")
        scrollTo(pattern, in: app, maxSwipes: 5)
        XCTAssertTrue(pattern.waitForExistence(timeout: 4), "缺少匹配内容输入框")
        pattern.tap()
        pattern.typeText("测试")
        anyElement(in: app, id: "highlightRule.save").tap()

        XCTAssertTrue(app.navigationBars["高亮规则"].waitForExistence(timeout: 8), "保存后未回到高亮规则页")
        let chip = anyElement(in: app, id: "highlightRules.groupChip.测试分组")
        XCTAssertTrue(chip.waitForExistence(timeout: 8), "保存后未出现分组筛选")
        attachScreenshot(named: "phase9-10-highlight-rules-group")
        chip.tap()
        let row = anyElement(in: app, prefix: "highlightRules.row.")
        XCTAssertTrue(row.waitForExistence(timeout: 6), "按分组筛选后应显示规则")
        XCTAssertTrue(waitForLabel(row, contains: "测试分组规则", timeout: 4), "分组筛选后的规则名称不正确")
        attachScreenshot(named: "phase9-11-highlight-rules-filtered")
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
            if app.descendants(matching: .any).containing(NSPredicate(format: "label CONTAINS %@", needle)).firstMatch.exists {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return app.descendants(matching: .any).containing(NSPredicate(format: "label CONTAINS %@", needle)).firstMatch.exists
    }

    @MainActor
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
    private func attachScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
