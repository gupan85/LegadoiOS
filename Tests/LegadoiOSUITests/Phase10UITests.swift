import XCTest

/// Phase 10 UI：我的→工具与帮助（Web/MCP 服务、日志与诊断、帮助中心、检查更新）。
final class Phase10UITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testPhase10ProfileToolsScreens() throws {
        let app = launchFresh()
        tabButton("我的", in: app).tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 8), "我的页未出现")

        // 工具与帮助在「我的」页最下方，先滚到 Web 与 MCP 服务入口。
        let webEntry = anyElement(in: app, id: "profile.webService")
        scrollTo(webEntry, in: app, maxSwipes: 24)
        XCTAssertTrue(webEntry.waitForExistence(timeout: 5), "我的页缺少 Web 与 MCP 服务入口")
        attachScreenshot(named: "phase10-01-profile-tools")

        webEntry.tap()
        XCTAssertTrue(app.navigationBars["Web 与 MCP 服务"].waitForExistence(timeout: 8), "Web 与 MCP 服务页未出现")
        XCTAssertTrue(anyElement(in: app, id: "web.overallStatus").waitForExistence(timeout: 5), "缺少 Web 总状态")
        XCTAssertTrue(anyElement(in: app, id: "web.toggle").exists, "缺少 Web 服务开关")
        let token = anyElement(in: app, id: "web.token")
        scrollTo(token, in: app, maxSwipes: 12)
        XCTAssertTrue(token.waitForExistence(timeout: 5), "缺少访问令牌")
        attachScreenshot(named: "phase10-02-web-mcp-service")
        back(app)

        let diagnosticsEntry = anyElement(in: app, id: "profile.diagnostics")
        scrollTo(diagnosticsEntry, in: app, maxSwipes: 24)
        XCTAssertTrue(diagnosticsEntry.waitForExistence(timeout: 5), "我的页缺少日志与诊断入口")
        diagnosticsEntry.tap()
        XCTAssertTrue(app.navigationBars["日志与诊断"].waitForExistence(timeout: 8), "日志与诊断页未出现")
        XCTAssertTrue(anyElement(in: app, id: "diagnostics.httpLogCount").waitForExistence(timeout: 5), "缺少 HTTP 日志计数")
        XCTAssertTrue(anyElement(in: app, id: "diagnostics.httpLogToggle").exists, "缺少 HTTP 日志开关")
        attachScreenshot(named: "phase10-03-diagnostics")
        back(app)

        let helpEntry = anyElement(in: app, id: "profile.helpCenter")
        scrollTo(helpEntry, in: app, maxSwipes: 24)
        XCTAssertTrue(helpEntry.waitForExistence(timeout: 5), "我的页缺少帮助中心入口")
        helpEntry.tap()
        XCTAssertTrue(app.navigationBars["帮助中心"].waitForExistence(timeout: 8), "帮助中心未出现")
        let helpCount = anyElement(in: app, id: "help.count")
        XCTAssertTrue(helpCount.waitForExistence(timeout: 5), "帮助中心缺少文档数量")
        XCTAssertTrue(helpCount.label.contains("18"), "帮助中心应内置 18 篇文档，实际：\(helpCount.label)")
        XCTAssertTrue(anyElement(in: app, id: "help.search").exists, "帮助中心缺少搜索框")
        attachScreenshot(named: "phase10-04-help-center")

        let helpDoc = anyElement(in: app, id: "help.doc.appHelp")
        scrollTo(helpDoc, in: app, maxSwipes: 8)
        XCTAssertTrue(helpDoc.waitForExistence(timeout: 5), "帮助中心缺少 appHelp 文档")
        helpDoc.tap()
        XCTAssertTrue(anyElement(in: app, id: "help.detail.title").waitForExistence(timeout: 5), "帮助详情缺少标题")
        XCTAssertTrue(anyElement(in: app, id: "help.detail.body").exists, "帮助详情缺少正文")
        attachScreenshot(named: "phase10-05-help-detail")
        back(app)
        back(app)

        let updatesEntry = anyElement(in: app, id: "profile.updates")
        scrollTo(updatesEntry, in: app, maxSwipes: 24)
        XCTAssertTrue(updatesEntry.waitForExistence(timeout: 5), "我的页缺少检查更新入口")
        updatesEntry.tap()
        XCTAssertTrue(app.navigationBars["检查更新"].waitForExistence(timeout: 8), "检查更新页未出现")
        XCTAssertTrue(anyElement(in: app, id: "updates.currentVersion").waitForExistence(timeout: 5), "缺少当前版本")
        XCTAssertTrue(anyElement(in: app, id: "updates.check").exists, "缺少检查更新按钮")
        XCTAssertTrue(anyElement(in: app, id: "updates.idleHint").exists, "缺少更新页提示")
        attachScreenshot(named: "phase10-06-update-check")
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
    private func back(_ app: XCUIApplication) {
        app.navigationBars.buttons.element(boundBy: 0).tap()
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
