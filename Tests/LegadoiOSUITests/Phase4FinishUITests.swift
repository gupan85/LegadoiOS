import XCTest

/// Phase 4 收尾 UI：自动翻页/段落模式/本书备忘/段评占位/中文排版/本书独立配置/目录反转/排版包导出。
final class Phase4FinishUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testReaderAutoPageParagraphModeMemoAndReviewPlaceholder() throws {
        let app = launchFresh()
        importSampleBook(in: app)
        let card = app.buttons["bookshelf.book.测试样书"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "导入后书架未显示《测试样书》")
        card.tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 30), "阅读器未就绪")

        // 更多菜单 → 自动翻页
        openMenu(in: app)
        let more = anyElement(in: app, id: "reader.more")
        XCTAssertTrue(more.waitForExistence(timeout: 5), "缺少更多菜单")
        more.tap()
        // SwiftUI Menu 项偶尔在 XCUITest 快照里只暴露 label、不带 accessibilityIdentifier（曾全量复跑偶发命中）。
        // 同时按 identifier 与中英文/状态文案匹配，避免把菜单已弹出误判为缺少入口。
        let autoPage = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ OR label == %@ OR label == %@",
            "reader.autoPage", "自动翻页", "停止自动翻页"
        )).firstMatch
        XCTAssertTrue(autoPage.waitForExistence(timeout: 5), "更多菜单缺少自动翻页")
        attachScreenshot(named: "66-reader-more-menu")
        autoPage.tap()
        XCTAssertTrue(waitForStatusContains(in: app, ".ap1", timeout: 6), "自动翻页未开启（探针 ap1）")
        // 关闭菜单等待自动翻页推进（默认 15 秒）
        let dim = anyElement(in: app, id: "reader.dim")
        XCTAssertTrue(dim.waitForExistence(timeout: 3), "关闭自动翻页菜单前遮罩不存在")
        // 不用 dim.tap()：SwiftUI 的零内容遮罩在 Pro Max 上激活点是底部“目录”按钮中心，会误开目录面板。
        // 直接点遮罩覆盖的正文区域，与真实用户点空白处收菜单一致。
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap()
        XCTAssertTrue(waitForGone(dim, timeout: 3), "点 dim 后菜单未收起")
        XCTAssertTrue(waitForStatusAwayFrom(in: app, prefix: "ch1.p1/", timeout: 22), "自动翻页未推进页面")
        attachScreenshot(named: "67-reader-auto-page-advanced")
        openMenu(in: app)
        more.tap()
        autoPage.waitForExistence(timeout: 4)
        autoPage.tap()
        XCTAssertTrue(waitForStatusContains(in: app, ".ap0", timeout: 6), "自动翻页未停止")

        // 更多菜单 → 段落模式
        more.tap()
        let paragraphButton = anyElement(in: app, id: "reader.paragraphMode")
        XCTAssertTrue(paragraphButton.waitForExistence(timeout: 5), "缺少段落模式入口")
        paragraphButton.tap()
        let paragraphTitle = anyElement(in: app, id: "reader.paragraph.chapterTitle")
        // 段落模式会自动滚到当前阅读段，Pro Max 上章节标题位于可视区上方（LazyVStack 尚未创建）。
        // 动手向上滑回顶部再断言标题，这才是用户看得到的标题。
        XCTAssertTrue(revealParagraphTitle(paragraphTitle, in: app), "段落模式未显示章节标题")
        XCTAssertTrue(waitForLabel(paragraphTitle, contains: "山雨欲来", timeout: 5), "段落模式标题应为当前章节")
        let paragraph = anyElement(in: app, id: "reader.paragraph.2")
        XCTAssertTrue(paragraph.waitForExistence(timeout: 5), "段落模式缺少段落条目")
        attachScreenshot(named: "68-reader-paragraph-mode")
        // 不能只用 label 查「下一章」：普通阅读页的隐藏快捷键按钮也叫这个文案（1×20pt，不可点）。
        // 段落模式根视图的 accessibilityIdentifier 会覆盖子按钮 id，因此用「根 id + label」锁定底部那一枚。
        let nextChapter = app.buttons.matching(identifier: "reader.paragraphMode")
            .matching(NSPredicate(format: "label == %@", "下一章")).firstMatch
        XCTAssertTrue(nextChapter.waitForExistence(timeout: 4), "段落模式缺少下一章按钮")
        nextChapter.tap()
        XCTAssertTrue(waitForStatusContains(in: app, "ch2.", timeout: 15), "段落模式下一章未切换")
        XCTAssertTrue(revealParagraphTitle(paragraphTitle, in: app), "段落模式下一章未显示章节标题")
        XCTAssertTrue(waitForLabel(paragraphTitle, contains: "夜行船", timeout: 8), "段落模式下一章标题未更新")
        XCTAssertTrue(waitForStatusContains(in: app, ".pm1", timeout: 6), "段落模式探针应为 pm1")
        attachScreenshot(named: "69-reader-paragraph-mode-ch2")
        let exit = app.buttons["返回阅读"].firstMatch
        XCTAssertTrue(exit.waitForExistence(timeout: 4), "缺少返回阅读按钮")
        exit.tap()
        XCTAssertTrue(waitForStatusContains(in: app, ".pm0", timeout: 6), "退出段落模式后探针应为 pm0")
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch2.p", timeout: 10), "退出段落模式后应回到第 2 章阅读页")

        // 本书备忘
        openMenu(in: app)
        more.tap()
        let memoButton = anyElement(in: app, id: "reader.memo")
        XCTAssertTrue(memoButton.waitForExistence(timeout: 5), "缺少本书备忘入口")
        memoButton.tap()
        let memoAlert = app.alerts["本书备忘"].firstMatch
        XCTAssertTrue(memoAlert.waitForExistence(timeout: 5), "备忘弹窗未出现")
        let memoField = memoAlert.textFields.firstMatch
        XCTAssertTrue(memoField.waitForExistence(timeout: 4), "备忘输入框未出现")
        memoField.tap()
        memoField.typeText("这是本书备忘内容")
        memoAlert.buttons["保存"].firstMatch.tap()
        XCTAssertTrue(memoAlert.waitForNonExistence(timeout: 5), "备忘弹窗未关闭")
        openMenu(in: app)
        more.tap()
        memoButton.waitForExistence(timeout: 4)
        memoButton.tap()
        XCTAssertTrue(memoAlert.waitForExistence(timeout: 5), "备忘弹窗未再次出现")
        XCTAssertTrue(waitForValue(memoAlert.textFields.firstMatch, contains: "这是本书备忘内容", timeout: 5), "备忘内容未持久化")
        attachScreenshot(named: "70-reader-book-memo")
        memoAlert.buttons["取消"].firstMatch.tap()
        XCTAssertTrue(memoAlert.waitForNonExistence(timeout: 5), "备忘弹窗未关闭")

        // 段评面板（Phase 9 起为真实段评面板：本地测试书无书源 → 显示未配置提示）
        openMenu(in: app)
        more.tap()
        let reviewButton = anyElement(in: app, id: "reader.reviews")
        XCTAssertTrue(reviewButton.waitForExistence(timeout: 5), "缺少段落评论入口")
        XCTAssertEqual(reviewButton.label, "段落评论", "更多菜单中应保持四字「段落评论」文案")
        reviewButton.tap()
        XCTAssertTrue(app.navigationBars["段评"].waitForExistence(timeout: 6), "段评面板未出现")
        XCTAssertTrue(
            anyElement(in: app, id: "review.empty.unconfigured").waitForExistence(timeout: 5)
                || app.staticTexts["本章还没有段评"].waitForExistence(timeout: 2),
            "段评面板空态说明缺失"
        )
        attachScreenshot(named: "71-reader-reviews-panel")
        anyElement(in: app, id: "reader.reviews.done").tap()
        XCTAssertTrue(app.navigationBars["段评"].waitForNonExistence(timeout: 5), "段评面板未关闭")
    }

    @MainActor
    func testTypographyIndependentBookConfigReverseTocAndLayoutArchive() throws {
        let app = launchFresh()
        importSampleBook(in: app)
        let card = app.buttons["bookshelf.book.测试样书"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "导入后书架未显示《测试样书》")
        card.tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 30), "阅读器未就绪")

        // 本书独立排版开关（开关与字号位于设置上半部）
        openMenu(in: app)
        app.buttons["reader.settings"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["排版设置"].waitForExistence(timeout: 8), "排版设置未出现")
        let independent = app.switches["settings.bookIndependent"].firstMatch
        scrollTo(independent, in: app, maxSwipes: 6)
        XCTAssertTrue(independent.waitForExistence(timeout: 5), "缺少本书独立排版开关")
        XCTAssertTrue(setSwitch(independent, on: true), "本书独立排版未开启")
        let plus = app.buttons["settings.textSize.plus"].firstMatch
        XCTAssertTrue(plus.waitForExistence(timeout: 4), "缺少增大字号按钮")
        plus.tap()
        plus.tap()
        attachScreenshot(named: "72-reader-book-independent-config")

        // 中文排版设置（标点挤压 + 段首悬挂）
        let hangingSwitch = app.switches["settings.hangingPunctuation"].firstMatch
        scrollTo(hangingSwitch, in: app, maxSwipes: 10)
        XCTAssertTrue(hangingSwitch.waitForExistence(timeout: 4), "缺少段首标点悬挂开关")
        XCTAssertTrue(setSwitch(hangingSwitch, on: true), "段首标点悬挂未开启")
        let compressPicker = anyElement(in: app, id: "settings.punctuationCompress")
        if compressPicker.exists && compressPicker.isHittable {
            compressPicker.tap()
            let option = app.buttons["全部标点挤压"].firstMatch
            if option.waitForExistence(timeout: 2.5) { option.tap() }
        }
        attachScreenshot(named: "73-reader-typography-settings")
        app.buttons["完成"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["排版设置"].waitForNonExistence(timeout: 6), "排版设置未关闭")
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p", timeout: 15), "关闭设置后阅读页未恢复")

        // 重新进入阅读器：本书独立排版仍开启；随后关闭恢复全局
        openMenu(in: app)
        let back = app.buttons["reader.back"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5), "缺少返回按钮")
        back.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 8), "未返回书架")
        card.tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p", timeout: 30), "重新打开阅读器失败")
        openMenu(in: app)
        app.buttons["reader.settings"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["排版设置"].waitForExistence(timeout: 8), "排版设置未再次出现")
        let independent2 = app.switches["settings.bookIndependent"].firstMatch
        XCTAssertTrue(independent2.waitForExistence(timeout: 5), "缺少本书独立排版开关")
        XCTAssertTrue(waitForSwitchValue(independent2, value: "1", timeout: 4), "本书独立排版状态未持久化")
        XCTAssertTrue(setSwitch(independent2, on: false), "本书独立排版未关闭")
        app.buttons["完成"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["排版设置"].waitForNonExistence(timeout: 6), "排版设置未关闭")

        // 目录升降序：目录行倒序显示，阅读器章节与页码保持不变；再次点击恢复正序
        openMenu(in: app)
        app.buttons["reader.toc"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["目录 · 共 12 章"].waitForExistence(timeout: 8), "目录未出现")
        let locate = anyElement(in: app, id: "toc.locate")
        XCTAssertTrue(locate.waitForExistence(timeout: 5), "目录缺少定位按钮")
        XCTAssertEqual(locate.label, "当前", "目录定位按钮文案应为「当前」")
        let reverse = anyElement(in: app, id: "toc.reverse")
        XCTAssertTrue(reverse.waitForExistence(timeout: 5), "目录缺少升降序按钮")
        XCTAssertEqual(reverse.label, "反转目录", "升降序按钮应保留无障碍名称「反转目录」")
        let statusBefore = statusElement(in: app).label
        let chapterPageBefore = String(statusBefore.components(separatedBy: ".u").first ?? statusBefore)

        // 先点「当前」使当前第 1 行贴顶对齐，取得正常顶部基准与行距（消除旧 scrollTo 越界偏移干扰）
        locate.tap()
        Thread.sleep(forTimeInterval: 0.6)
        let ch0 = app.descendants(matching: .any)["toc.chapter.0"].firstMatch
        let ch5 = app.descendants(matching: .any)["toc.chapter.5"].firstMatch
        XCTAssertTrue(ch0.exists && ch5.exists, "目录第 1、6 章行未渲染")
        let expectedTopMinY = ch0.frame.minY
        let rowPitch = (ch5.frame.minY - ch0.frame.minY) / 5
        XCTAssertGreaterThan(rowPitch, 20, "目录行距异常：\(rowPitch)")

        reverse.tap()
        XCTAssertTrue(waitForValue(anyElement(in: app, id: "toc.reverse"), equals: "倒序", timeout: 5), "点击后升降序按钮状态未变为倒序")
        Thread.sleep(forTimeInterval: 1.0)
        assertTOCNoBlankGap(in: app, chapterCount: 12, expectedTopMinY: expectedTopMinY, rowPitch: rowPitch, currentIndex: 0)
        let statusAfter = statusElement(in: app)
        XCTAssertTrue(statusAfter.label.hasPrefix(chapterPageBefore + "."), "切换目录升降序触发了翻页/切章：\(chapterPageBefore) -> \(statusAfter.label)")
        attachScreenshot(named: "74-reader-toc-reversed")

        // 不关闭面板连续切回正序，再切一次倒序：均不应出现顶部空白
        reverse.tap()
        XCTAssertTrue(waitForValue(anyElement(in: app, id: "toc.reverse"), equals: "正序", timeout: 5), "连续点击后未恢复正序")
        Thread.sleep(forTimeInterval: 1.0)
        assertTOCNoBlankGap(in: app, chapterCount: 12, expectedTopMinY: expectedTopMinY, rowPitch: rowPitch, currentIndex: 0)
        reverse.tap()
        XCTAssertTrue(waitForValue(anyElement(in: app, id: "toc.reverse"), equals: "倒序", timeout: 5), "再次连续点击后未恢复倒序")
        Thread.sleep(forTimeInterval: 1.0)
        assertTOCNoBlankGap(in: app, chapterCount: 12, expectedTopMinY: expectedTopMinY, rowPitch: rowPitch, currentIndex: 0)
        XCTAssertTrue(statusElement(in: app).label.hasPrefix(chapterPageBefore + "."), "连续反转目录后页码发生了变化")

        app.buttons["完成"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["目录 · 共 12 章"].waitForNonExistence(timeout: 6), "目录未关闭")
        XCTAssertTrue(statusElement(in: app).label.hasPrefix(chapterPageBefore + "."), "关闭目录后页码发生了变化")
        openMenu(in: app)
        app.buttons["reader.toc"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["目录 · 共 12 章"].waitForExistence(timeout: 8), "目录未再次出现")
        anyElement(in: app, id: "toc.reverse").tap()
        XCTAssertTrue(waitForValue(anyElement(in: app, id: "toc.reverse"), equals: "正序", timeout: 5), "重进面板后未恢复正序")
        XCTAssertTrue(statusElement(in: app).label.hasPrefix(chapterPageBefore + "."), "恢复正序后页码发生了变化")
        app.buttons["完成"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["目录 · 共 12 章"].waitForNonExistence(timeout: 6), "目录未关闭")

        // 退出阅读器 → 我的 → 排版导入导出 → 导出排版包
        openMenu(in: app)
        app.buttons["reader.back"].firstMatch.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 8), "未返回书架")
        tabButton("我的", in: app).tap()
        let archiveEntry = anyElement(in: app, id: "profile.layoutArchive")
        scrollTo(archiveEntry, in: app, maxSwipes: 8)
        XCTAssertTrue(archiveEntry.waitForExistence(timeout: 5), "我的页缺少排版导入导出入口")
        archiveEntry.tap()
        XCTAssertTrue(app.navigationBars["排版导入导出"].waitForExistence(timeout: 8), "排版导入导出页未出现")
        XCTAssertTrue(anyElement(in: app, id: "layoutArchive.summary").waitForExistence(timeout: 4), "缺少当前排版摘要")
        anyElement(in: app, id: "layoutArchive.export").tap()
        let status = anyElement(in: app, id: "layoutArchive.status")
        XCTAssertTrue(status.waitForExistence(timeout: 6), "导出后未显示状态")
        XCTAssertTrue(waitForLabel(status, contains: "已生成排版包", timeout: 5), "导出状态异常")
        XCTAssertTrue(anyElement(in: app, id: "layoutArchive.share").waitForExistence(timeout: 4), "缺少分享排版包按钮")
        attachScreenshot(named: "75-reader-layout-archive-export")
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
    private func waitForGone(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !element.exists { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return !element.exists
    }


    /// 段落模式自动滚到当前阅读段后章节标题可能已在屏外；向上滑动直到标题重新出现。
    @MainActor
    private func revealParagraphTitle(_ title: XCUIElement, in app: XCUIApplication, maxSwipes: Int = 6) -> Bool {
        var swipes = 0
        while !title.exists && swipes < maxSwipes {
            app.swipeDown(velocity: .slow)
            swipes += 1
        }
        return title.exists
    }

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
    @discardableResult
    private func waitForStatusAwayFrom(in app: XCUIApplication, prefix: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let element = statusElement(in: app)
            if element.exists, !element.label.hasPrefix(prefix) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        let current = statusElement(in: app)
        XCTFail("等待阅读器状态离开 \(prefix) 超时，当前：\(current.exists ? current.label : "无")")
        return false
    }

    @MainActor
    /// 校验目录列表顶部无越界空白带、相邻可见行间距均匀且当前章在可视区内。
    private func assertTOCNoBlankGap(
        in app: XCUIApplication,
        chapterCount: Int,
        expectedTopMinY: CGFloat,
        rowPitch: CGFloat,
        currentIndex: Int
    ) {
        let minVisibleY = expectedTopMinY - rowPitch
        let maxVisibleY = app.frame.height - 30
        var visibleMinYs: [CGFloat] = []
        for index in 0..<chapterCount {
            let row = app.descendants(matching: .any)["toc.chapter.\(index)"].firstMatch
            guard row.exists else { continue }
            let frame = row.frame
            guard frame.height > 0, frame.minY < maxVisibleY, frame.maxY > minVisibleY else { continue }
            visibleMinYs.append(frame.minY)
        }
        visibleMinYs.sort()
        XCTAssertFalse(visibleMinYs.isEmpty, "目录无可视章节行")
        if let topMinY = visibleMinYs.first {
            XCTAssertLessThanOrEqual(topMinY, expectedTopMinY + rowPitch * 0.25, "目录顶部出现越界空白：最上方行 minY=\(topMinY)，正常贴顶=\(expectedTopMinY)")
        }
        for i in 1..<visibleMinYs.count {
            let gap = visibleMinYs[i] - visibleMinYs[i - 1]
            XCTAssertEqual(gap, rowPitch, accuracy: 3, "目录行之间存在异常空洞或重叠")
        }
        let current = app.descendants(matching: .any)["toc.chapter.\(currentIndex)"].firstMatch
        XCTAssertTrue(current.exists, "缺少当前章行 toc.chapter.\(currentIndex)")
        XCTAssertLessThan(current.frame.maxY, maxVisibleY + 1, "切换升降序后当前章未滚入可视区")
        XCTAssertGreaterThan(current.frame.minY, minVisibleY - 1, "当前章位置异常偏上")
    }

    private func waitForValue(_ element: XCUIElement, equals expected: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists, (element.value as? String) == expected { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return element.exists && (element.value as? String) == expected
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
    private func waitForValue(_ element: XCUIElement, contains needle: String, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists, let value = element.value as? String, value.contains(needle) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return element.exists && ((element.value as? String) ?? "").contains(needle)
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
