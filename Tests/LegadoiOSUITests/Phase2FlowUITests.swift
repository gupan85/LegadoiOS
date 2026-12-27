import XCTest
import UIKit

/// Phase 2 UI 冒烟：书源导入/管理/编辑/调试 + 发现页搜索 + 书架空态导航。
/// 每个用例通过 `--uitest-reset` 从干净数据库启动，截图附在 xcresult 中。
final class Phase2FlowUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testSourceImportManagementAndDebug() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-reset"]
        app.launch()

        // 1. 我的 → 书源管理
        tabButton("我的", in: app).tap()
        let sourceEntry = app.staticTexts["书源管理"]
        XCTAssertTrue(sourceEntry.waitForExistence(timeout: 10), "我的页缺少书源管理入口")
        attachScreenshot(named: "01-profile-source-entry")
        sourceEntry.tap()
        XCTAssertTrue(app.navigationBars["书源管理"].waitForExistence(timeout: 8), "书源管理页未出现")
        XCTAssertTrue(app.staticTexts["还没有书源"].waitForExistence(timeout: 8), "书源空态未出现")
        attachScreenshot(named: "02-source-empty")

        // 2. 导入内置示例书源
        app.buttons["导入内置示例书源"].firstMatch.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 15), "导入结果提示未出现")
        attachScreenshot(named: "03-source-import-result")
        alert.buttons["好"].tap()
        XCTAssertTrue(app.staticTexts["消消乐听书"].waitForExistence(timeout: 8), "导入后的书源未显示")
        attachScreenshot(named: "04-source-list")
        let editButton = app.buttons["sources.edit"].firstMatch
        XCTAssertTrue(editButton.waitForExistence(timeout: 5), "书源管理顶部缺少编辑按钮")
        XCTAssertEqual(editButton.label, "编辑", "书源管理顶部编辑按钮应显示中文「编辑」")
        editButton.tap()
        let selectAll = app.buttons["sources.selectAll"].firstMatch
        XCTAssertTrue(selectAll.waitForExistence(timeout: 5), "书源编辑模式缺少全选按钮")
        XCTAssertEqual(selectAll.label, "全选")
        selectAll.tap()
        XCTAssertEqual(selectAll.label, "取消全选", "全选后应变为取消全选")
        selectAll.tap()
        XCTAssertEqual(selectAll.label, "全选", "取消全选后应恢复全选文案")
        editButton.tap()

        // 3. 搜索过滤
        let searchField = app.searchFields.firstMatch
        XCTAssertTrue(searchField.waitForExistence(timeout: 5), "书源搜索框未出现")
        searchField.tap()
        searchField.typeText("消消乐")
        XCTAssertTrue(app.staticTexts["消消乐听书"].waitForExistence(timeout: 5), "过滤后书源未显示")
        attachScreenshot(named: "05-source-filtered")

        // 4. 编辑书源
        app.staticTexts["消消乐听书"].tap()
        XCTAssertTrue(app.navigationBars["编辑书源"].waitForExistence(timeout: 8), "编辑页未出现")
        XCTAssertTrue(app.staticTexts["基础"].waitForExistence(timeout: 5), "编辑表单未加载")
        attachScreenshot(named: "06-source-editor")

        // 5. 调试页
        let debugButton = app.buttons["调试"].firstMatch
        XCTAssertTrue(debugButton.waitForExistence(timeout: 5), "编辑页缺少调试入口")
        debugButton.tap()
        XCTAssertTrue(app.navigationBars["调试书源"].waitForExistence(timeout: 8), "调试页未出现")
        XCTAssertTrue(app.buttons["开始调试"].waitForExistence(timeout: 5), "调试页缺少开始按钮")
        attachScreenshot(named: "07-source-debug")
        app.navigationBars["调试书源"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["编辑书源"].waitForExistence(timeout: 5))

        // 6. cURL 转换面板（滚动到搜索 URL 区域）
        let curlButton = app.buttons["从 cURL 转换"].firstMatch
        // 底部悬浮“继续阅读”+ TabBar 会盖住表尾；isHittable 对被盖住的按钮仍为 true，
        // 直接点会点中悬浮条。滚到按钮完整露出在悬浮条上方再点。
        let accessory = app.descendants(matching: .any)["accessory.continueReading"].firstMatch
        func clearOfOverlayLimit() -> CGFloat { accessory.exists ? accessory.frame.minY - 8 : app.frame.height - 140 }
        var attempts = 0
        while attempts < 8 {
            if curlButton.exists && curlButton.isHittable && curlButton.frame.maxY <= clearOfOverlayLimit() { break }
            if curlButton.exists && curlButton.frame.minY < 120 { app.swipeDown() } else { app.swipeUp() }
            attempts += 1
        }
        XCTAssertTrue(curlButton.exists && curlButton.isHittable && curlButton.frame.maxY <= clearOfOverlayLimit(), "滚动后 cURL 转换按钮仍被底部悬浮条遮挡")
        curlButton.tap()
        XCTAssertTrue(app.navigationBars["cURL 转换"].waitForExistence(timeout: 5), "cURL 转换面板未出现")
        attachScreenshot(named: "08-curl-sheet")
        app.buttons["取消"].firstMatch.tap()
        app.navigationBars["编辑书源"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["书源管理"].waitForExistence(timeout: 5))

        // 7. 滑动删除并回到空态
        let row = app.staticTexts["消消乐听书"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.swipeLeft()
        let deleteButton = app.buttons["删除"].firstMatch
        XCTAssertTrue(deleteButton.waitForExistence(timeout: 5), "滑动删除按钮未出现")
        deleteButton.tap()
        let confirm = app.buttons["删除 1 个书源"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "删除确认未出现")
        attachScreenshot(named: "08b-source-delete-popover")
        confirm.tap()
        XCTAssertTrue(app.staticTexts["还没有书源"].waitForExistence(timeout: 8), "删除后应回到空态")
        attachScreenshot(named: "09-source-empty-after-delete")
    }

    @MainActor
    func testNetworkSourceImportSheet() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-reset", "--uitest-rss-fixture"]
        app.launch()

        tabButton("我的", in: app).tap()
        let sourceEntry = app.staticTexts["书源管理"]
        XCTAssertTrue(sourceEntry.waitForExistence(timeout: 10), "我的页缺少书源管理入口")
        sourceEntry.tap()
        XCTAssertTrue(app.navigationBars["书源管理"].waitForExistence(timeout: 8), "书源管理页未出现")

        let networkImport = app.buttons["网络导入"].firstMatch
        XCTAssertTrue(networkImport.waitForExistence(timeout: 5), "缺少网络导入入口")
        XCTAssertTrue(networkImport.isEnabled, "网络导入入口不应置灰")
        XCTAssertTrue(app.buttons["二维码导入"].firstMatch.isEnabled, "二维码导入入口不应置灰")
        networkImport.tap()

        XCTAssertTrue(app.navigationBars["网络导入"].waitForExistence(timeout: 5), "网络导入面板未出现")
        let field = app.textFields["sourceNetworkImport.url"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "缺少书源链接输入框")
        field.tap()
        field.typeText("https://source.fixture.test/books.json")
        app.buttons["sourceNetworkImport.import"].firstMatch.tap()

        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10), "网络导入结果提示未出现")
        XCTAssertTrue(alert.staticTexts.containing(NSPredicate(format: "label CONTAINS '新增 1'")).firstMatch.exists)
        alert.buttons["好"].tap()
        XCTAssertTrue(app.staticTexts["夹具网络源"].waitForExistence(timeout: 8), "网络导入的书源未显示")
    }

    @MainActor
    func testExploreSearchAndBookshelfNavigation() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-reset"]
        app.launch()

        // 1. 书架空态 → 管理书源
        XCTAssertTrue(app.staticTexts["书架还是空的"].waitForExistence(timeout: 10), "书架空态未出现")
        attachScreenshot(named: "10-bookshelf-empty")
        app.buttons["管理书源"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["书源管理"].waitForExistence(timeout: 8), "未跳转到书源管理")

        // 2. 导入内置示例书源并返回书架
        app.buttons["导入内置示例书源"].firstMatch.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 15), "导入结果提示未出现")
        alert.buttons["好"].tap()
        XCTAssertTrue(app.staticTexts["消消乐听书"].waitForExistence(timeout: 8))
        app.navigationBars["书源管理"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.staticTexts["书架还是空的"].waitForExistence(timeout: 8), "未返回书架")

        // 3. 发现页显示可用书源
        tabButton("发现", in: app).tap()
        XCTAssertTrue(app.navigationBars["发现"].waitForExistence(timeout: 5), "发现页未出现")
        XCTAssertTrue(app.buttons["消消乐听书"].waitForExistence(timeout: 10), "发现页未显示书源")
        attachScreenshot(named: "11-explore-source")

        // 4. 提交搜索进入结果页
        let searchField = app.searchFields.firstMatch
        XCTAssertTrue(searchField.waitForExistence(timeout: 5), "发现页搜索框未出现")
        searchField.tap()
        searchField.typeText("斗破苍穹\n")
        let summary = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "斗破苍穹")).firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 10), "提交搜索后未进入搜索结果页")
        attachScreenshot(named: "12-explore-search")

        // 若仍在搜索中则取消，避免影响用例退出
        let cancel = app.buttons["取消"].firstMatch
        if cancel.waitForExistence(timeout: 2) {
            cancel.tap()
            attachScreenshot(named: "13-explore-search-cancelled")
        }
    }

    @MainActor
    func testSystemEditMenuFollowsChineseLocalization() throws {
        UIPasteboard.general.string = "粘贴测试"
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-reset", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()

        tabButton("发现", in: app).tap()
        let searchField = app.searchFields.firstMatch
        XCTAssertTrue(searchField.waitForExistence(timeout: 5), "发现页搜索框未出现")
        searchField.tap()
        searchField.press(forDuration: 1.5)
        attachScreenshot(named: "14-edit-menu-zh")

        XCTAssertTrue(app.menuItems["粘贴"].firstMatch.waitForExistence(timeout: 4), "输入框系统编辑菜单未使用中文")
        XCTAssertTrue(app.menuItems["自动填充"].firstMatch.exists, "系统编辑菜单缺少「自动填充」")
        XCTAssertFalse(app.menuItems["Paste"].firstMatch.exists, "输入框系统编辑菜单仍显示英文")
    }

    // MARK: - Helpers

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
