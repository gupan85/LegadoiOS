import XCTest

/// Phase 5 UI：阅读器朗读面板（播放/暂停/上下句/语速/定时/高亮/跟随/快捷条/停止）与朗读引擎管理（增删改/选择）。
final class Phase5UITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testReaderReadAloudControlsHighlightAndQuickBar() throws {
        let app = launchFresh()
        importSampleBook(in: app)
        let card = app.buttons["bookshelf.book.测试样书"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "导入后书架未显示《测试样书》")
        card.tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 30), "阅读器未就绪")
        XCTAssertTrue(waitForStatusContains(in: app, ".tts0.al0", timeout: 8), "初始探针应为 tts0.al0")

        // 播放控制行的朗读设置入口打开面板；面板内不再含播放控制与停止按钮
        openReadAloudSheet(in: app)
        let status = anyElement(in: app, id: "reader.aloud.status")
        XCTAssertTrue(waitForLabel(status, contains: "未开始", timeout: 6), "初始应显示未开始")
        XCTAssertFalse(anyElement(in: app, id: "reader.aloud.prevParagraph").exists, "面板不应再有上一段按钮")
        XCTAssertFalse(anyElement(in: app, id: "reader.aloud.nextParagraph").exists, "面板不应再有下一段按钮")
        attachScreenshot(named: "76-reader-readaloud-sheet")
        app.buttons["reader.aloud.done"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["朗读"].waitForNonExistence(timeout: 6), "朗读面板未关闭")

        // 底栏播放控制行：未朗读时仅播放/暂停与朗读设置可点
        openMenu(in: app)
        let playPause = app.buttons["reader.aloud.playPause"].firstMatch
        let stop = app.buttons["reader.aloud.stop"].firstMatch
        let nextChapter = app.buttons["reader.aloud.nextChapter"].firstMatch
        let nextSentence = app.buttons["reader.aloud.nextSentence"].firstMatch
        let readAloudEntry = app.buttons["reader.readAloud"].firstMatch
        XCTAssertTrue(playPause.waitForExistence(timeout: 5), "播放控制行缺少播放按钮")
        XCTAssertEqual(app.buttons.matching(identifier: "reader.aloud.playPause").count, 1, "播放/暂停按钮应只有一处")
        XCTAssertFalse(stop.isEnabled, "未朗读时停止按钮应禁用")
        XCTAssertFalse(nextChapter.isEnabled, "未朗读时下一章按钮应禁用")
        XCTAssertFalse(nextSentence.isEnabled, "未朗读时下一句按钮应禁用")
        XCTAssertTrue(playPause.isEnabled && readAloudEntry.isEnabled)
        XCTAssertLessThan(playPause.frame.midY, app.buttons["reader.toc"].firstMatch.frame.minY, "播放控制行应位于底栏功能行上方")
        // 除播放/暂停外，各控制按钮点击区不得小于停止与朗读设置的 40×48；播放/暂停略大。
        for button in [nextChapter, nextSentence, stop, readAloudEntry] {
            XCTAssertGreaterThanOrEqual(button.frame.width, 40, "播放控制按钮宽度不应小于 40")
            XCTAssertGreaterThanOrEqual(button.frame.height, 48, "播放控制按钮高度不应小于 48")
        }
        XCTAssertGreaterThanOrEqual(playPause.frame.width, stop.frame.width, "播放/暂停按钮不应小于停止按钮")

        // 底栏播放 → 下一句
        playPause.tap()
        XCTAssertTrue(waitForStatusContains(in: app, ".tts1", timeout: 12), "点击底栏播放后未进入朗读中")
        XCTAssertTrue(waitForLabel(playPause, contains: "暂停", timeout: 5), "播放中按钮应切换为暂停")
        XCTAssertTrue(stop.isEnabled && nextChapter.isEnabled, "朗读激活后停止与下一章应可用")
        attachScreenshot(named: "76b-reader-playback-row-playing")
        nextSentence.tap()
        XCTAssertTrue(waitForAloudIndex(in: app, atLeast: 2, timeout: 8), "下一句后朗读索引应至少为 2")

        // 重新打开面板确认播放态与当前句，再调语速 + 定时
        openReadAloudSheet(in: app)
        XCTAssertTrue(waitForLabel(status, contains: "朗读中", timeout: 8), "面板状态应为朗读中")
        let current = anyElement(in: app, id: "reader.aloud.currentText")
        XCTAssertTrue(current.waitForExistence(timeout: 8), "未显示当前朗读句")
        attachScreenshot(named: "77-reader-readaloud-playing")
        let rateUp = anyElement(in: app, id: "reader.aloud.rateUp")
        scrollTo(rateUp, in: app, maxSwipes: 6)
        XCTAssertTrue(rateUp.waitForExistence(timeout: 5), "缺少语速加按钮")
        rateUp.tap()
        rateUp.tap()
        let rateValue = anyElement(in: app, id: "reader.aloud.rateValue")
        XCTAssertTrue(waitForLabel(rateValue, contains: "1.2x", timeout: 5), "连续加速两次应显示 1.2x")
        let timer30 = anyElement(in: app, id: "reader.aloud.timer.3")
        scrollTo(timer30, in: app, maxSwipes: 8)
        XCTAssertTrue(timer30.waitForExistence(timeout: 5), "缺少 30 分钟定时选项")
        timer30.tap()
        let timerStatus = anyElement(in: app, id: "reader.aloud.timerStatus")
        XCTAssertTrue(waitForLabel(timerStatus, contains: "30 分钟", timeout: 5), "定时状态应显示 30 分钟")
        attachScreenshot(named: "78-reader-readaloud-controls")

        // 关闭面板：保持播放并推进到第 2 句以后；页面显示朗读高亮
        let done = app.buttons["reader.aloud.done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5), "缺少完成按钮")
        done.tap()
        XCTAssertTrue(app.navigationBars["朗读"].waitForNonExistence(timeout: 6), "朗读面板未关闭")
        XCTAssertTrue(waitForStatusContains(in: app, ".tts1", timeout: 6), "关闭面板后应保持播放（tts1）")
        XCTAssertTrue(waitForAloudIndex(in: app, atLeast: 2, timeout: 8), "朗读索引应至少为 2")
        attachScreenshot(named: "79-reader-readaloud-highlight")

        // 手动翻页：脱离跟随并显示快捷条；点击回到朗读位置
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.45)).tap()
        let returnButton = anyElement(in: app, id: "reader.aloud.return")
        XCTAssertTrue(returnButton.waitForExistence(timeout: 8), "手动翻页后未出现回到朗读位置快捷条")
        attachScreenshot(named: "80-reader-readaloud-return-bar")
        returnButton.tap()
        XCTAssertTrue(waitForNonExistence(returnButton, timeout: 6), "回到朗读位置后快捷条未消失")
        XCTAssertTrue(waitForStatusContains(in: app, ".tts1", timeout: 5), "回到朗读位置后应仍在播放")

        // 底栏暂停 → 面板确认已暂停 → 底栏停止 → 面板确认未开始
        openMenu(in: app)
        if !waitForLabel(playPause, contains: "暂停", timeout: 2) {
            playPause.tap()
            XCTAssertTrue(waitForStatusContains(in: app, ".tts1", timeout: 10))
            XCTAssertTrue(waitForLabel(playPause, contains: "暂停", timeout: 5))
        }
        playPause.tap()
        XCTAssertTrue(waitForStatusContains(in: app, ".tts2", timeout: 8), "底栏暂停后应为暂停态 tts2")
        openReadAloudSheet(in: app)
        XCTAssertTrue(waitForLabel(status, contains: "已暂停", timeout: 8), "面板状态应为已暂停")
        attachScreenshot(named: "81-reader-readaloud-paused")
        app.buttons["reader.aloud.done"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["朗读"].waitForNonExistence(timeout: 6), "朗读面板未关闭")

        openMenu(in: app)
        XCTAssertTrue(stop.waitForExistence(timeout: 5), "缺少停止朗读按钮")
        stop.tap()
        XCTAssertTrue(waitForStatusContains(in: app, ".tts0.al0", timeout: 8), "停止后探针应恢复 tts0.al0")
        XCTAssertFalse(stop.isEnabled, "停止后停止按钮应禁用")
        openReadAloudSheet(in: app)
        XCTAssertTrue(waitForLabel(status, contains: "未开始", timeout: 8), "停止后状态应为未开始")
        attachScreenshot(named: "82-reader-readaloud-stopped")
        app.buttons["reader.aloud.done"].firstMatch.tap()
    }

    @MainActor
    func testTTSEngineManagementCRUDAndReaderIntegration() throws {
        let app = launchFresh()
        importSampleBook(in: app)
        tabButton("我的", in: app).tap()
        openTTSEngines(in: app)
        XCTAssertTrue(app.navigationBars["朗读引擎"].waitForExistence(timeout: 8), "朗读引擎页未出现")
        XCTAssertTrue(anyElement(in: app, id: "ttsEngines.useSystem").waitForExistence(timeout: 5), "缺少系统朗读条目")
        XCTAssertTrue(anyElement(in: app, id: "ttsEngines.empty").waitForExistence(timeout: 5), "初始应显示无 HTTP 引擎提示")
        attachScreenshot(named: "83-tts-engines-empty")

        // 新增：空字段校验
        let add = app.buttons["ttsEngines.add"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5), "缺少新增按钮")
        add.tap()
        XCTAssertTrue(app.navigationBars["新增朗读引擎"].waitForExistence(timeout: 8), "新增引擎表单未出现")
        let save = anyElement(in: app, id: "ttsEngine.save")
        XCTAssertTrue(save.waitForExistence(timeout: 5), "缺少保存按钮")
        save.tap()
        let error = anyElement(in: app, id: "ttsEngine.error")
        XCTAssertTrue(error.waitForExistence(timeout: 6), "空名称/URL 应显示校验错误")
        attachScreenshot(named: "84-tts-engine-validation")

        // 填写并保存
        let nameField = anyElement(in: app, id: "ttsEngine.name")
        XCTAssertTrue(nameField.waitForExistence(timeout: 5), "缺少名称输入框")
        nameField.tap()
        nameField.typeText("测试引擎")
        let urlField = anyElement(in: app, id: "ttsEngine.url")
        XCTAssertTrue(urlField.waitForExistence(timeout: 5), "缺少 URL 输入框")
        urlField.tap()
        urlField.typeText("https://tts.example/tts?text=hello")
        save.tap()
        XCTAssertTrue(app.navigationBars["朗读引擎"].waitForExistence(timeout: 8), "保存后未返回列表")
        XCTAssertTrue(app.staticTexts["测试引擎"].firstMatch.waitForExistence(timeout: 6), "列表未显示新引擎")
        XCTAssertTrue(app.buttons["ttsEngines.export"].firstMatch.exists, "缺少导出按钮")
        XCTAssertTrue(app.buttons["ttsEngines.import"].firstMatch.exists, "缺少导入按钮")
        attachScreenshot(named: "85-tts-engines-list")

        // 选择新建的 HTTP 引擎
        let row = anyElement(in: app, id: "ttsEngines.use.1")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "缺少新建引擎行")
        row.tap()

        // 打开阅读器朗读面板：显示所选 HTTP 引擎
        tabButton("书架", in: app).tap()
        let card = app.buttons["bookshelf.book.测试样书"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 8), "书架未显示测试样书")
        card.tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 30), "阅读器未就绪")
        openReadAloudSheet(in: app)
        let summary = anyElement(in: app, id: "reader.aloud.engineSummary")
        XCTAssertTrue(summary.waitForExistence(timeout: 6), "朗读面板缺少当前引擎摘要")
        XCTAssertTrue(waitForLabel(summary, contains: "测试引擎", timeout: 5), "朗读面板应显示已选 HTTP 引擎")
        attachScreenshot(named: "86-reader-readaloud-engine-selected")
        let done = anyElement(in: app, id: "reader.aloud.done")
        done.tap()
        XCTAssertTrue(app.navigationBars["朗读"].waitForNonExistence(timeout: 6), "朗读面板未关闭")
        openMenu(in: app)
        let backButton = app.buttons["reader.back"].firstMatch
        XCTAssertTrue(backButton.waitForExistence(timeout: 5), "菜单缺少返回按钮")
        backButton.tap()

        // 编辑引擎名称
        tabButton("我的", in: app).tap()
        openTTSEngines(in: app)
        XCTAssertTrue(app.navigationBars["朗读引擎"].waitForExistence(timeout: 8), "朗读引擎页未再次出现")
        let targetRow = anyElement(in: app, id: "ttsEngines.use.1")
        XCTAssertTrue(targetRow.waitForExistence(timeout: 6), "引擎行丢失")
        targetRow.swipeLeft()
        let editAction = app.buttons.matching(NSPredicate(format: "label == '编辑'")).firstMatch
        if editAction.waitForExistence(timeout: 3) {
            editAction.tap()
        } else {
            anyElement(in: app, id: "ttsEngines.edit.1").tap()
        }
        XCTAssertTrue(app.navigationBars["编辑朗读引擎"].waitForExistence(timeout: 8), "编辑表单未出现")
        let editName = anyElement(in: app, id: "ttsEngine.name")
        XCTAssertTrue(editName.waitForExistence(timeout: 5), "编辑表单缺少名称输入框")
        editName.tap()
        editName.typeText("-改")
        anyElement(in: app, id: "ttsEngine.save").tap()
        XCTAssertTrue(app.navigationBars["朗读引擎"].waitForExistence(timeout: 8), "保存编辑后未返回列表")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "测试引擎-改")).firstMatch.waitForExistence(timeout: 6), "编辑后的名称未显示")
        attachScreenshot(named: "87-tts-engine-edited")

        // 删除引擎
        let editedRow = anyElement(in: app, id: "ttsEngines.use.1")
        XCTAssertTrue(editedRow.waitForExistence(timeout: 5), "编辑后的引擎行丢失")
        editedRow.swipeLeft()
        let swipeDelete = app.buttons.matching(NSPredicate(format: "label == '删除'")).firstMatch
        XCTAssertTrue(swipeDelete.waitForExistence(timeout: 4), "缺少删除操作")
        swipeDelete.tap()
        // 确认对话框中的「删除」
        let confirm = app.buttons.matching(NSPredicate(format: "label == '删除'")).firstMatch
        if confirm.waitForExistence(timeout: 3) {
            confirm.tap()
        }
        XCTAssertTrue(anyElement(in: app, id: "ttsEngines.empty").waitForExistence(timeout: 8), "删除后未显示空列表提示")
        attachScreenshot(named: "88-tts-engines-deleted")
    }

    @MainActor
    func testAccessoryReadAloudEntryControls() throws {
        let app = launchFresh()
        importSampleBook(in: app)

        // 附属条：左侧继续阅读 + 右侧两键（停止 / 播放暂停）
        let continueEntry = anyElement(in: app, id: "accessory.continueReading")
        XCTAssertTrue(continueEntry.waitForExistence(timeout: 10), "缺少继续阅读入口")
        let playPause = anyElement(in: app, id: "accessory.playPause")
        let stop = anyElement(in: app, id: "accessory.stop")
        XCTAssertTrue(playPause.waitForExistence(timeout: 5), "附属条缺少播放/暂停按钮")
        XCTAssertTrue(stop.waitForExistence(timeout: 5), "附属条缺少停止按钮")
        XCTAssertFalse(anyElement(in: app, id: "accessory.previousSentence").exists, "附属条不应再有上一句按钮")
        XCTAssertFalse(anyElement(in: app, id: "accessory.nextSentence").exists, "附属条不应再有下一句按钮")
        XCTAssertTrue(playPause.isHittable, "播放/暂停按钮不可点击")
        XCTAssertFalse(stop.isEnabled, "未朗读时停止按钮应禁用")
        XCTAssertEqual(playPause.label, "开始朗读")
        attachScreenshot(named: "89-accessory-readaloud-idle")

        // 未激活点播放：进入阅读器并自动开始朗读
        playPause.tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 30), "点附属条播放未进入阅读器")
        XCTAssertTrue(waitForStatusContains(in: app, ".tts1", timeout: 12), "进入阅读器后未自动开始朗读")
        XCTAssertTrue(waitForAloudIndex(in: app, atLeast: 1, timeout: 6), "朗读索引未就绪")

        // 顶栏无播放键；播放控制行含播放/暂停，朗读图标在最右；底栏功能行不再含朗读
        openMenu(in: app)
        XCTAssertFalse(app.buttons["reader.readAloud.toggle"].exists, "顶栏不应再有播放/暂停按钮")
        let readAloudEntry = app.buttons["reader.readAloud"].firstMatch
        XCTAssertTrue(readAloudEntry.waitForExistence(timeout: 5), "缺少朗读设置入口")
        let toolRowAnchor = app.buttons["reader.toc"].firstMatch
        let nextChapterButton = app.buttons["reader.aloud.nextChapter"].firstMatch
        XCTAssertLessThan(readAloudEntry.frame.midY, toolRowAnchor.frame.minY, "朗读图标应在播放控制行而非底栏功能行")
        XCTAssertGreaterThan(readAloudEntry.frame.minX, nextChapterButton.frame.maxX, "朗读图标应位于下一章右侧")
        XCTAssertEqual(app.buttons.matching(identifier: "reader.readAloud").count, 1)
        let dockToggle = app.buttons["reader.aloud.playPause"].firstMatch
        XCTAssertTrue(dockToggle.waitForExistence(timeout: 5), "播放控制行缺少播放/暂停键")
        attachScreenshot(named: "90-reader-bottombar-readaloud-playing")
        dockToggle.tap()
        XCTAssertTrue(waitForStatusContains(in: app, ".tts2", timeout: 8), "底栏暂停后应为暂停态 tts2")
        dockToggle.tap()
        XCTAssertTrue(waitForStatusContains(in: app, ".tts1", timeout: 8), "底栏继续后应恢复播放 tts1")

        // 朗读图标打开朗读面板（设置入口指向不变）
        readAloudEntry.tap()
        XCTAssertTrue(app.navigationBars["朗读"].waitForExistence(timeout: 8), "点击朗读图标未打开朗读面板")
        app.buttons["reader.aloud.done"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["朗读"].waitForNonExistence(timeout: 6), "朗读面板未关闭")
        openMenu(in: app)

        // 退出阅读器：朗读继续，不停播；由附属条两键接管控制
        let back = app.buttons["reader.back"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5), "缺少返回按钮")
        back.tap()
        XCTAssertTrue(anyElement(in: app, id: "accessory.playPause").waitForExistence(timeout: 10), "返回书架后未显示附属条")
        XCTAssertFalse(anyElement(in: app, id: "reader.toast").exists, "退出阅读器不应出现错误提示")
        let shelfPlayPause = anyElement(in: app, id: "accessory.playPause")
        let shelfStop = anyElement(in: app, id: "accessory.stop")
        XCTAssertEqual(shelfPlayPause.label, "暂停朗读", "退出阅读器后朗读应继续播放")
        XCTAssertTrue(shelfStop.isEnabled, "朗读继续时停止按钮应可用")
        attachScreenshot(named: "91-accessory-playing-after-reader-exit")

        // 附属条暂停/继续：原地控制，不重新进入阅读器
        shelfPlayPause.tap()
        XCTAssertTrue(waitForLabel(shelfPlayPause, contains: "继续朗读", timeout: 5), "附属条暂停后应显示继续朗读")
        XCTAssertFalse(anyElement(in: app, id: "reader.status").exists, "附属条暂停不应打开阅读器")
        shelfPlayPause.tap()
        XCTAssertTrue(waitForLabel(shelfPlayPause, contains: "暂停朗读", timeout: 5), "附属条继续后应恢复暂停朗读")

        // 附属条停止：回到未激活态
        shelfStop.tap()
        XCTAssertTrue(waitForLabel(shelfPlayPause, contains: "开始朗读", timeout: 5), "附属条停止后应显示开始朗读")
        XCTAssertFalse(shelfStop.isEnabled, "停止后停止按钮应禁用")

        // 停止后普通继续阅读：不自动朗读
        anyElement(in: app, id: "accessory.continueReading").tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 30), "普通进入阅读器失败")
        XCTAssertTrue(waitForStatusContains(in: app, ".tts0.al0", timeout: 8), "停止后普通进入阅读器不应自动朗读")
        openMenu(in: app)
        app.buttons["reader.back"].firstMatch.tap()
        XCTAssertTrue(anyElement(in: app, id: "accessory.playPause").waitForExistence(timeout: 10), "返回书架失败")

        // 未激活点附属条播放：进入阅读器并自动开始朗读
        anyElement(in: app, id: "accessory.playPause").tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 30), "点附属条播放未进入阅读器")
        XCTAssertTrue(waitForStatusContains(in: app, ".tts1", timeout: 12), "点附属条播放未自动朗读")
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
        let current = statusElement(in: app)
        XCTFail("等待阅读器状态前缀 \(prefix) 超时，当前：\(current.exists ? current.label : "无")")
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
    private func waitForAloudIndex(in app: XCUIApplication, atLeast minimum: Int, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let label = statusElement(in: app).label
            if let range = label.range(of: ".al", options: .backwards) {
                let digits = label[range.upperBound...].prefix(while: { $0.isNumber })
                if let index = Int(digits), index >= minimum { return true }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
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
            for cancelID in ["reader.highlightMenu.cancel", "reader.highlight.cancel"] {
                let cancel = anyElement(in: app, id: cancelID)
                if cancel.exists { cancel.tap() }
            }
        }
        XCTAssertTrue(app.buttons["reader.toc"].waitForExistence(timeout: 6), "阅读菜单未出现")
    }

    @MainActor
    private func openReadAloudSheet(in app: XCUIApplication) {
        openMenu(in: app)
        let readAloud = app.buttons["reader.readAloud"].firstMatch
        XCTAssertTrue(readAloud.waitForExistence(timeout: 5), "缺少朗读设置入口")
        readAloud.tap()
        XCTAssertTrue(app.navigationBars["朗读"].waitForExistence(timeout: 8), "朗读面板未出现")
    }

    @MainActor
    private func openTTSEngines(in app: XCUIApplication) {
        let entry = app.buttons["profile.ttsEngines"].firstMatch
        if entry.waitForExistence(timeout: 3) {
            entry.tap()
            return
        }
        let label = app.staticTexts["朗读引擎"].firstMatch
        XCTAssertTrue(label.waitForExistence(timeout: 5), "我的页缺少朗读引擎入口")
        label.tap()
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
    private func attachScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
