import XCTest

/// Phase 4 UI：排版设置 → 页眉页脚 6 槽位模板编辑（变量插入/预览/保存/恢复默认）与上下边距联动开关。
final class Phase4TipUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testReaderTipTemplatesAndPaddingLinkage() throws {
        let app = launchFresh()
        importSampleBook(in: app)
        let card = app.buttons["bookshelf.book.测试样书"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "导入后书架未显示《测试样书》")
        card.tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 30), "阅读器未就绪")
        attachScreenshot(named: "66-reader-native-statusbar")

        // 打开排版设置 → 页眉页脚与模板
        openMenu(in: app)
        let settingsButton = app.buttons["reader.settings"].firstMatch
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 5), "阅读菜单缺少排版入口")
        settingsButton.tap()
        XCTAssertTrue(app.navigationBars["排版设置"].waitForExistence(timeout: 8), "排版设置未出现")
        let tipsLink = anyElement(in: app, id: "settings.tipsLink")
        scrollTo(tipsLink, in: app, maxSwipes: 12)
        XCTAssertTrue(tipsLink.waitForExistence(timeout: 5), "排版设置缺少页眉页脚入口")
        attachScreenshot(named: "61-reader-settings-tip-link")
        tipsLink.tap()
        XCTAssertTrue(app.navigationBars["页眉页脚"].waitForExistence(timeout: 8), "页眉页脚设置页未出现")
        attachScreenshot(named: "62-reader-tip-settings")

        // 默认：系统状态栏开、页眉关；开启页眉以验证自定义页眉绘制
        let systemSwitch = app.switches["settings.tip.systemStatusBar"].firstMatch
        XCTAssertTrue(systemSwitch.waitForExistence(timeout: 4), "缺少系统状态栏开关")
        XCTAssertEqual(systemSwitch.value as? String, "1", "默认应显示系统状态栏")
        let headerSwitch = app.switches["settings.tip.headerVisible"].firstMatch
        XCTAssertTrue(headerSwitch.waitForExistence(timeout: 4), "缺少显示页眉开关")
        XCTAssertEqual(headerSwitch.value as? String, "0", "默认应关闭页眉")
        XCTAssertTrue(setSwitch(headerSwitch, on: true), "显示页眉开关未开启")

        // 编辑页眉左槽位：清空 → 插入 {书名} 与 {章节序号} → 预览 测试样书1 → 保存
        let headerLeft = anyElement(in: app, id: "settings.tip.headerLeft")
        XCTAssertTrue(headerLeft.waitForExistence(timeout: 5), "缺少页眉左槽位")
        XCTAssertTrue(waitForLabel(headerLeft, contains: "{时间}", timeout: 4), "默认页眉左应回退到旧版时间模板")
        headerLeft.tap()
        XCTAssertTrue(app.navigationBars["编辑页眉左模板"].waitForExistence(timeout: 6), "模板编辑页未出现")
        let clear = anyElement(in: app, id: "settings.tip.editor.clear")
        XCTAssertTrue(clear.waitForExistence(timeout: 4), "缺少清空模板按钮")
        clear.tap()
        let preview = anyElement(in: app, id: "settings.tip.editor.preview")
        XCTAssertTrue(waitForLabel(preview, contains: "空", timeout: 4), "清空后预览应显示空槽位")
        let bookVar = anyElement(in: app, id: "settings.tip.var.0")
        scrollTo(bookVar, in: app, maxSwipes: 6)
        XCTAssertTrue(bookVar.waitForExistence(timeout: 4), "缺少书名变量按钮")
        bookVar.tap()
        let chapterVar = anyElement(in: app, id: "settings.tip.var.9")
        scrollTo(chapterVar, in: app, maxSwipes: 6)
        XCTAssertTrue(chapterVar.waitForExistence(timeout: 4), "缺少章节序号变量按钮")
        chapterVar.tap()
        XCTAssertTrue(waitForLabel(preview, contains: "测试样书1", timeout: 4), "模板预览未按样本变量渲染")
        attachScreenshot(named: "63-reader-tip-template-editor")
        let save = anyElement(in: app, id: "settings.tip.editor.save")
        XCTAssertTrue(save.waitForExistence(timeout: 4), "缺少保存模板按钮")
        save.tap()
        XCTAssertTrue(app.navigationBars["编辑页眉左模板"].waitForNonExistence(timeout: 6), "模板编辑页未关闭")
        scrollTo(headerLeft, in: app, maxSwipes: 3)
        XCTAssertTrue(waitForLabel(headerLeft, contains: "{书名}{章节序号}", timeout: 5), "槽位行未显示自定义模板")
        XCTAssertTrue(waitForLabel(headerLeft, contains: "测试样书1", timeout: 3), "槽位行预览未更新")

        // 关闭页脚显示
        let footerSwitch = app.switches["settings.tip.footerVisible"].firstMatch
        scrollTo(footerSwitch, in: app, maxSwipes: 3)
        XCTAssertTrue(footerSwitch.waitForExistence(timeout: 4), "缺少显示页脚开关")
        XCTAssertTrue(setSwitch(footerSwitch, on: false), "页脚显示开关未关闭")

        // 返回排版设置：关闭上下边距联动后出现独立上/下边距
        let back = app.navigationBars["页眉页脚"].buttons.firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 4), "缺少返回排版设置按钮")
        back.tap()
        XCTAssertTrue(app.navigationBars["排版设置"].waitForExistence(timeout: 6), "未返回排版设置")
        let linked = app.switches["settings.paddingLinked"].firstMatch
        scrollTo(linked, in: app, maxSwipes: 12)
        XCTAssertTrue(linked.waitForExistence(timeout: 4), "缺少上下边距联动开关")
        XCTAssertTrue(setSwitch(linked, on: false), "上下边距联动开关未关闭")
        let topSlider = anyElement(in: app, id: "settings.paddingTop")
        scrollTo(topSlider, in: app, maxSwipes: 4)
        XCTAssertTrue(topSlider.waitForExistence(timeout: 4), "关闭联动后应出现独立上边距")
        XCTAssertTrue(anyElement(in: app, id: "settings.paddingBottom").waitForExistence(timeout: 4), "关闭联动后应出现独立下边距")
        attachScreenshot(named: "64-reader-margin-independent")

        // 关闭设置，阅读器重排后应绘制自定义页眉且不显示页脚
        let done = app.buttons["完成"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 4), "缺少完成按钮")
        done.tap()
        XCTAssertTrue(app.navigationBars["排版设置"].waitForNonExistence(timeout: 6), "排版设置未关闭")
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 20), "关闭设置后阅读器未就绪")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        attachScreenshot(named: "65-reader-custom-header-no-footer")

        // 恢复默认：页脚显示、页眉左模板回退旧版、上下边距重新联动
        openMenu(in: app)
        app.buttons["reader.settings"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["排版设置"].waitForExistence(timeout: 8), "排版设置未再次出现")
        let tipsLink2 = anyElement(in: app, id: "settings.tipsLink")
        scrollTo(tipsLink2, in: app, maxSwipes: 12)
        tipsLink2.tap()
        XCTAssertTrue(app.navigationBars["页眉页脚"].waitForExistence(timeout: 8), "页眉页脚页未再次出现")
        let footerSwitch2 = app.switches["settings.tip.footerVisible"].firstMatch
        scrollTo(footerSwitch2, in: app, maxSwipes: 3)
        XCTAssertTrue(setSwitch(footerSwitch2, on: true), "页脚显示开关未恢复")
        let headerLeft2 = anyElement(in: app, id: "settings.tip.headerLeft")
        XCTAssertTrue(headerLeft2.waitForExistence(timeout: 4), "缺少页眉左槽位")
        headerLeft2.tap()
        XCTAssertTrue(app.navigationBars["编辑页眉左模板"].waitForExistence(timeout: 6), "模板编辑页未再次出现")
        let reset = anyElement(in: app, id: "settings.tip.editor.reset")
        scrollTo(reset, in: app, maxSwipes: 6)
        XCTAssertTrue(reset.waitForExistence(timeout: 4), "缺少恢复旧版默认按钮")
        reset.tap()
        XCTAssertTrue(app.navigationBars["编辑页眉左模板"].waitForNonExistence(timeout: 6), "模板编辑页未关闭")
        XCTAssertTrue(waitForLabel(headerLeft2, contains: "{时间}", timeout: 5), "页眉左模板未恢复旧版默认")
        app.navigationBars["页眉页脚"].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["排版设置"].waitForExistence(timeout: 6), "未返回排版设置（恢复）")
        let linked2 = app.switches["settings.paddingLinked"].firstMatch
        scrollTo(linked2, in: app, maxSwipes: 12)
        XCTAssertTrue(setSwitch(linked2, on: true), "上下边距联动开关未恢复")
        XCTAssertTrue(anyElement(in: app, id: "settings.paddingTB").waitForExistence(timeout: 4), "恢复联动后应回到合并的上下边距滑块")
        app.buttons["完成"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["排版设置"].waitForNonExistence(timeout: 6), "排版设置未在恢复后关闭")
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 20), "恢复后阅读器未就绪")
    }

    @MainActor
    func testSystemStatusBarToggleRestoresImmersiveReader() throws {
        let app = launchFresh()
        importSampleBook(in: app)
        let card = app.buttons["bookshelf.book.测试样书"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "导入后书架未显示《测试样书》")
        card.tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 30), "阅读器未就绪")
        attachScreenshot(named: "67-reader-native-statusbar-default")

        // 关闭系统状态栏：恢复沉浸阅读
        openMenu(in: app)
        app.buttons["reader.settings"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["排版设置"].waitForExistence(timeout: 8), "排版设置未出现")
        let tipsLink = anyElement(in: app, id: "settings.tipsLink")
        scrollTo(tipsLink, in: app, maxSwipes: 12)
        XCTAssertTrue(tipsLink.waitForExistence(timeout: 5), "排版设置缺少页眉页脚入口")
        tipsLink.tap()
        XCTAssertTrue(app.navigationBars["页眉页脚"].waitForExistence(timeout: 8), "页眉页脚设置页未出现")
        let systemSwitch = app.switches["settings.tip.systemStatusBar"].firstMatch
        XCTAssertTrue(systemSwitch.waitForExistence(timeout: 4), "缺少系统状态栏开关")
        XCTAssertEqual(systemSwitch.value as? String, "1", "默认应显示系统状态栏")
        XCTAssertTrue(setSwitch(systemSwitch, on: false), "系统状态栏开关未关闭")
        app.navigationBars["页眉页脚"].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["排版设置"].waitForExistence(timeout: 6), "未返回排版设置")
        app.buttons["完成"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["排版设置"].waitForNonExistence(timeout: 6), "排版设置未关闭")
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 20), "关闭设置后阅读器未就绪")
        attachScreenshot(named: "68-reader-statusbar-hidden")

        // 重新开启：恢复原生状态栏
        openMenu(in: app)
        app.buttons["reader.settings"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["排版设置"].waitForExistence(timeout: 8), "排版设置未再次出现")
        let tipsLink2 = anyElement(in: app, id: "settings.tipsLink")
        scrollTo(tipsLink2, in: app, maxSwipes: 12)
        tipsLink2.tap()
        XCTAssertTrue(app.navigationBars["页眉页脚"].waitForExistence(timeout: 8), "页眉页脚页未再次出现")
        let systemSwitch2 = app.switches["settings.tip.systemStatusBar"].firstMatch
        XCTAssertTrue(systemSwitch2.waitForExistence(timeout: 4), "缺少系统状态栏开关")
        XCTAssertTrue(setSwitch(systemSwitch2, on: true), "系统状态栏开关未恢复")
        app.navigationBars["页眉页脚"].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["排版设置"].waitForExistence(timeout: 6), "未返回排版设置（恢复）")
        app.buttons["完成"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["排版设置"].waitForNonExistence(timeout: 6), "排版设置未在恢复后关闭")
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 20), "恢复后阅读器未就绪")
        attachScreenshot(named: "69-reader-statusbar-restored")
    }

    @MainActor
    func testReaderThemePresetsApplyAndPersistSelection() throws {
        let app = launchFresh()
        importSampleBook(in: app)
        let card = app.buttons["bookshelf.book.测试样书"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "导入后书架未显示《测试样书》")
        card.tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 30), "阅读器未就绪")

        // 打开排版设置：外观下默认选中「默认」预设
        openMenu(in: app)
        let settingsButton = app.buttons["reader.settings"].firstMatch
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 5), "阅读菜单缺少排版入口")
        settingsButton.tap()
        XCTAssertTrue(app.navigationBars["排版设置"].waitForExistence(timeout: 8), "排版设置未出现")
        let standard = anyElement(in: app, id: "settings.themePreset.standard")
        let paper = anyElement(in: app, id: "settings.themePreset.paper")
        let eyeCare = anyElement(in: app, id: "settings.themePreset.eyeCare")
        let inkBlue = anyElement(in: app, id: "settings.themePreset.inkBlue")
        XCTAssertTrue(standard.waitForExistence(timeout: 5), "缺少默认预设")
        XCTAssertTrue(paper.exists && eyeCare.exists && inkBlue.exists, "预设主题不完整")
        XCTAssertTrue(waitForSelected(standard, timeout: 3), "默认配置应选中「默认」预设")
        XCTAssertFalse(inkBlue.isSelected, "默认配置不应选中墨蓝")
        attachScreenshot(named: "72-reader-theme-presets-default")

        // 纸张黄
        paper.tap()
        XCTAssertTrue(waitForSelected(paper, timeout: 3), "点击后未选中「纸张」预设")
        XCTAssertFalse(standard.isSelected, "切换纸张后默认预设应取消选中")
        attachScreenshot(named: "73-reader-theme-paper-sheet")
        dismissSettings(in: app)
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 20), "应用纸张后阅读器未就绪")
        attachScreenshot(named: "74-reader-theme-paper")

        // 浅绿护眼
        openSettings(in: app)
        let eyeCare2 = anyElement(in: app, id: "settings.themePreset.eyeCare")
        XCTAssertTrue(eyeCare2.waitForExistence(timeout: 5), "缺少护眼预设")
        eyeCare2.tap()
        XCTAssertTrue(waitForSelected(eyeCare2, timeout: 3), "点击后未选中「护眼」预设")
        attachScreenshot(named: "75-reader-theme-eyecare-sheet")
        dismissSettings(in: app)
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 20), "应用护眼后阅读器未就绪")
        attachScreenshot(named: "76-reader-theme-eyecare")

        // 墨蓝（夜间）
        openSettings(in: app)
        let inkBlue2 = anyElement(in: app, id: "settings.themePreset.inkBlue")
        XCTAssertTrue(inkBlue2.waitForExistence(timeout: 5), "缺少墨蓝预设")
        inkBlue2.tap()
        XCTAssertTrue(waitForSelected(inkBlue2, timeout: 3), "点击后未选中「墨蓝」预设")
        XCTAssertFalse(anyElement(in: app, id: "settings.themePreset.eyeCare").isSelected, "切换墨蓝后护眼预设应取消选中")
        attachScreenshot(named: "77-reader-theme-inkblue-sheet")
        dismissSettings(in: app)
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 20), "应用墨蓝后阅读器未就绪")
        attachScreenshot(named: "78-reader-theme-inkblue")

        // 重新打开设置：墨蓝选中态保持（配色与外观模式已持久化）
        openSettings(in: app)
        let inkBlue3 = anyElement(in: app, id: "settings.themePreset.inkBlue")
        XCTAssertTrue(inkBlue3.waitForExistence(timeout: 5), "缺少墨蓝预设")
        XCTAssertTrue(waitForSelected(inkBlue3, timeout: 3), "重开设置后未保持墨蓝选中态")
        let standard3 = anyElement(in: app, id: "settings.themePreset.standard")
        standard3.tap()
        XCTAssertTrue(waitForSelected(standard3, timeout: 3), "未切回「默认」预设")
        XCTAssertFalse(inkBlue3.isSelected, "切回默认后墨蓝应取消选中")
        dismissSettings(in: app)
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 20), "恢复默认后阅读器未就绪")
    }

    // MARK: - Helpers

    @MainActor
    private func openSettings(in app: XCUIApplication) {
        openMenu(in: app)
        let settingsButton = app.buttons["reader.settings"].firstMatch
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 5), "阅读菜单缺少排版入口")
        settingsButton.tap()
        XCTAssertTrue(app.navigationBars["排版设置"].waitForExistence(timeout: 8), "排版设置未出现")
    }

    @MainActor
    private func dismissSettings(in app: XCUIApplication) {
        let done = app.buttons["完成"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 4), "缺少完成按钮")
        done.tap()
        XCTAssertTrue(app.navigationBars["排版设置"].waitForNonExistence(timeout: 6), "排版设置未关闭")
    }

    @MainActor
    private func waitForSelected(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists, element.isSelected { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return element.exists && element.isSelected
    }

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
    private func setSwitch(_ element: XCUIElement, on: Bool) -> Bool {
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
    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication, maxSwipes: Int = 8) {
        var swipes = 0
        while !(element.exists && element.isHittable) && swipes < maxSwipes {
            app.swipeUp(velocity: .slow)
            swipes += 1
        }
    }

    @MainActor
    private func attachScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
