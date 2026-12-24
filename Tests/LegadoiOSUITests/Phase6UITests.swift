import XCTest

/// Phase 6 UI：我的页缓存管理/备份恢复/WebDAV/自动任务入口，书籍详情「缓存与导出」与导出流程。
final class Phase6UITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testPhase6ProfileEntriesAndBackupCreate() throws {
        let app = launchFresh()
        importSampleBook(in: app)

        tabButton("我的", in: app).tap()

        let cacheEntry = anyElement(in: app, id: "profile.cacheManagement")
        scrollTo(cacheEntry, in: app)
        XCTAssertTrue(cacheEntry.waitForExistence(timeout: 5), "我的页缺少缓存管理入口")
        cacheEntry.tap()
        XCTAssertTrue(app.navigationBars["缓存管理"].waitForExistence(timeout: 8), "缓存管理页未出现")
        XCTAssertTrue(anyElement(in: app, id: "cache.audio.maxBytes").waitForExistence(timeout: 5), "缺少音频缓存上限设置")
        let preDownload = anyElement(in: app, id: "cache.chapter.preDownloadNum")
        scrollTo(preDownload, in: app)
        XCTAssertTrue(preDownload.waitForExistence(timeout: 5), "缺少阅读预下载章数设置")
        attachScreenshot(named: "phase6-01-cache-management")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        let backupEntry = anyElement(in: app, id: "profile.backup")
        scrollTo(backupEntry, in: app)
        XCTAssertTrue(backupEntry.waitForExistence(timeout: 5), "我的页缺少备份与恢复入口")
        backupEntry.tap()
        XCTAssertTrue(app.navigationBars["备份与恢复"].waitForExistence(timeout: 8), "备份与恢复页未出现")
        let password = anyElement(in: app, id: "backup.password")
        XCTAssertTrue(password.waitForExistence(timeout: 5), "缺少加密密码输入框")
        password.tap()
        password.typeText("uitest-pass")
        let restorePredicate = NSPredicate(format: "identifier BEGINSWITH 'backup.restore.'")
        let restoreButtons = app.descendants(matching: .any).matching(restorePredicate)
        // SwiftUI List 只实例化可见窗口的行：行数达到 5 后，新增备份时最底行会出窗，
        // count 不变但顶部会出现新的 backup.restore.<file> 标识。按标识集合差判断。
        let beforeIDs = Set(restoreButtons.allElementsBoundByIndex.map(\.identifier))
        let create = anyElement(in: app, id: "backup.create")
        XCTAssertTrue(create.waitForExistence(timeout: 5), "缺少立即备份按钮")
        create.tap()
        let deadline = Date().addingTimeInterval(25)
        var hasNewBackup = false
        while Date() < deadline {
            let ids = Set(restoreButtons.allElementsBoundByIndex.map(\.identifier))
            if !ids.subtracting(beforeIDs).isEmpty {
                hasNewBackup = true
                break
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        XCTAssertTrue(hasNewBackup, "备份列表未显示新建的备份")
        attachScreenshot(named: "phase6-02-backup-created")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        let webDavEntry = anyElement(in: app, id: "profile.webDav")
        scrollTo(webDavEntry, in: app)
        XCTAssertTrue(webDavEntry.waitForExistence(timeout: 5), "我的页缺少 WebDAV 同步入口")
        webDavEntry.tap()
        XCTAssertTrue(app.navigationBars["WebDAV 同步"].waitForExistence(timeout: 8), "WebDAV 页未出现")
        XCTAssertTrue(anyElement(in: app, id: "webdav.add").waitForExistence(timeout: 5), "缺少添加 WebDAV 按钮")
        attachScreenshot(named: "phase6-03-webdav")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        let autoTaskEntry = anyElement(in: app, id: "profile.autoTask")
        scrollTo(autoTaskEntry, in: app)
        XCTAssertTrue(autoTaskEntry.waitForExistence(timeout: 5), "我的页缺少自动任务入口")
        autoTaskEntry.tap()
        XCTAssertTrue(app.navigationBars["自动任务"].waitForExistence(timeout: 8), "自动任务页未出现")
        let add = anyElement(in: app, id: "autoTask.add")
        XCTAssertTrue(add.waitForExistence(timeout: 5), "缺少添加自动任务按钮")
        add.tap()
        XCTAssertTrue(app.navigationBars["添加自动任务"].waitForExistence(timeout: 8), "自动任务编辑页未出现")
        attachScreenshot(named: "phase6-04-autotask-editor")
        app.buttons["取消"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["自动任务"].waitForExistence(timeout: 5), "取消编辑后未回到自动任务页")
    }

    @MainActor
    func testPhase6BookDetailExportFlow() throws {
        let app = launchFresh()
        importSampleBook(in: app)

        let card = app.buttons["bookshelf.book.测试样书"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "导入后书架未显示《测试样书》")
        card.press(forDuration: 1.5)
        let detail = app.buttons["书籍详情"].firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 5), "长按书籍未出现「书籍详情」菜单")
        detail.tap()
        XCTAssertTrue(app.navigationBars["测试样书"].waitForExistence(timeout: 8), "书籍详情页未出现")

        let entry = anyElement(in: app, id: "bookDetail.cacheExport")
        scrollTo(entry, in: app)
        XCTAssertTrue(entry.waitForExistence(timeout: 5), "书籍详情页缺少「缓存与导出」入口")
        entry.tap()
        XCTAssertTrue(app.navigationBars["缓存与导出"].waitForExistence(timeout: 8), "缓存与导出页未出现")
        XCTAssertTrue(app.staticTexts["缓存"].firstMatch.waitForExistence(timeout: 8), "未显示缓存区")
        attachScreenshot(named: "phase6-05-book-cache-export")

        let export = anyElement(in: app, id: "cacheExport.export")
        scrollTo(export, in: app, maxSwipes: 10)
        XCTAssertTrue(export.waitForExistence(timeout: 5), "缺少导出按钮")
        export.tap()
        XCTAssertTrue(waitForText(in: app, containing: "导出完成", timeout: 30), "导出完成提示未出现")
        attachScreenshot(named: "phase6-06-exported")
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
    private func attachScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
