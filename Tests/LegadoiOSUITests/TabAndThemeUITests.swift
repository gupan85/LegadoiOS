import XCTest

/// Phase 0 UI 冒烟：四 Tab 可切换 + 外观模式切换（白天 / 夜间 / 墨水屏 / 跟随系统）。
/// 截图以 XCTAttachment 形式附在 xcresult 中，便于人工复核 Liquid Glass 底栏与主题效果。
final class TabAndThemeUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testTabsAndThemeSwitching() throws {
        let app = XCUIApplication()
        app.launch()

        // 1. 四个 Tab 均存在
        let tabBar = app.tabBars.firstMatch
        XCTAssertTrue(tabBar.waitForExistence(timeout: 10), "底部 Tab 栏未出现")
        for title in ["书架", "发现", "订阅", "我的"] {
            XCTAssertTrue(tabButton(title, in: app).waitForExistence(timeout: 5), "缺少 Tab：\(title)")
        }
        attachScreenshot(named: "01-bookshelf")

        // 2. 发现
        tabButton("发现", in: app).tap()
        XCTAssertTrue(app.navigationBars["发现"].waitForExistence(timeout: 5), "发现页未出现")
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 5), "发现页搜索框未出现")
        // 发现页内容：无书源为空态；有书源时显示批量入口或最近搜索
        let exploreEmpty = app.staticTexts["暂无可用的发现书源"]
        let exploreBatch = app.buttons["批量"]
        let exploreHistory = app.staticTexts["最近搜索"]
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline && !exploreEmpty.exists && !exploreBatch.exists && !exploreHistory.exists {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTAssertTrue(exploreEmpty.exists || exploreBatch.exists || exploreHistory.exists, "发现页内容未出现")
        attachScreenshot(named: "02-explore")

        // 3. 订阅
        tabButton("订阅", in: app).tap()
        // Phase 7 起订阅页有文章/空态多种展示，用导航标题作为稳定的到达断言。
        XCTAssertTrue(app.navigationBars["订阅"].waitForExistence(timeout: 5), "订阅页未出现")
        attachScreenshot(named: "03-rss")

        // 4. 我的 + 外观模式切换
        tabButton("我的", in: app).tap()
        // Phase 10 在「我的」顶部新增了「工具与帮助」区块，List 懒加载下「外观」不再出现在首屏层级里；
        // 向上滚动直到它被渲染出来。
        var profileSwipes = 0
        while profileSwipes < 10 && !app.staticTexts["外观"].exists {
            app.swipeUp(velocity: .slow)
            profileSwipes += 1
        }
        XCTAssertTrue(app.staticTexts["外观"].waitForExistence(timeout: 5), "我的页未出现")
        attachScreenshot(named: "04-profile-light")

        for (label, shot) in [("夜间", "05-profile-dark"), ("墨水屏", "06-profile-eink"), ("跟随系统", "07-profile-system")] {
            let predicate = NSPredicate(format: "label BEGINSWITH %@", label)
            let segment = app.buttons.matching(predicate).firstMatch
            XCTAssertTrue(segment.waitForExistence(timeout: 5), "缺少外观模式选项：\(label)")
            scrollToClearArea(segment, in: app)
            segment.tap()
            // 等待界面与主题切换稳定
            _ = app.staticTexts["外观"].waitForExistence(timeout: 2)
            attachScreenshot(named: shot)
        }

        // 5. 回到书架（确认切换后仍可正常导航）
        // 上滚会让悬浮 TabBar 按 onScrollDown 最小化；先滚回顶部让它恢复，再切回书架。
        var restoreSwipes = 0
        while restoreSwipes < 4 && !tabButton("书架", in: app).exists {
            app.swipeDown(velocity: .slow)
            restoreSwipes += 1
        }
        XCTAssertTrue(tabButton("书架", in: app).waitForExistence(timeout: 5), "滚动后 TabBar 未恢复")
        tabButton("书架", in: app).tap()
        XCTAssertTrue(app.staticTexts["书架"].waitForExistence(timeout: 5), "未能回到书架")
        attachScreenshot(named: "08-bookshelf-final")
    }

    // MARK: - Helpers

    @MainActor
    /// 底部悬浮“继续阅读”会盖住表尾，这时外观选项虽 isHittable 为 true，点击可能落到悬浮条上。
    /// 将目标滚到悬浮条上方再点击。
    private func scrollToClearArea(_ element: XCUIElement, in app: XCUIApplication, maxSwipes: Int = 8) {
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
