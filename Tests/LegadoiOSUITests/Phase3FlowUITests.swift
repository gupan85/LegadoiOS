import XCTest
import UIKit

/// Phase 3 UI 冒烟：本地 TXT 导入 → 书架 → 仿真翻页阅读器（亮/暗/墨水屏/横屏双页/排版设置/目录/书签/进度持久化）
/// 以及书架分组、布局、批量移动。
final class Phase3FlowUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    override func tearDown() {
        MainActor.assumeIsolated {
            XCUIDevice.shared.orientation = .portrait
        }
        super.tearDown()
    }

    // MARK: - Test 1: 导入 + 阅读器主题/设置/目录/横屏

    @MainActor
    func testImportAndReaderThemesSettingsTOC() throws {
        // Duo 内屏 / iPad 可旋转：从竖屏开始，保证竖屏单页流程与横屏策略断言有确定起点。
        XCUIDevice.shared.orientation = .portrait
        let app = launchFresh()
        let portraitDeadline = Date().addingTimeInterval(10)
        while Date() < portraitDeadline, app.frame.width >= app.frame.height {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        importSampleBook(in: app)

        // 书架网格展示导入的书
        let card = app.buttons["bookshelf.book.测试样书"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "导入后书架未显示《测试样书》")
        attachScreenshot(named: "03-bookshelf-grid")

        // 进入阅读器
        card.tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 30), "阅读器未就绪")
        attachScreenshot(named: "04-reader-light")

        // 九宫格右侧点击 → 下一页（竖屏始终单页，iPad 竖屏同样进 1 页）
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p2/", timeout: 8), "点击右侧未翻到下一页")
        attachScreenshot(named: "05-reader-page2")

        // 九宫格中间点击 → 菜单
        openMenu(in: app)
        XCTAssertTrue(app.buttons["reader.bookmarks"].exists)
        XCTAssertTrue(app.buttons["reader.progress"].exists)
        XCTAssertTrue(app.buttons["reader.settings"].exists)
        attachScreenshot(named: "06-reader-menu")

        // 目录 → 跳到第三章
        app.buttons["reader.toc"].tap()
        XCTAssertTrue(app.navigationBars.matching(NSPredicate(format: "identifier BEGINSWITH '目录'")).firstMatch.waitForExistence(timeout: 6), "目录面板未出现")
        attachScreenshot(named: "07-reader-toc")
        // 普通扁平目录：序号左边距与书签右边距均为统一 20pt（相对行容器外沿）；iPhone 上再直接对齐搜索框左右外缘。
        let tocSearch = app.searchFields.firstMatch
        let firstRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'toc.chapter.'")).firstMatch
        XCTAssertTrue(tocSearch.exists && firstRow.waitForExistence(timeout: 4))
        let flatNum = firstRow.staticTexts["1"]
        XCTAssertTrue(flatNum.exists)
        XCTAssertEqual(flatNum.frame.minX - firstRow.frame.minX, 20, accuracy: 1.5, "普通目录序号左边距应为 20pt")
        if let flatBookmark = firstRow.images.allElementsBoundByIndex.max(by: { $0.frame.maxX < $1.frame.maxX }) {
            XCTAssertEqual(firstRow.frame.maxX - flatBookmark.frame.maxX, 20, accuracy: 2.5, "普通目录书签右边距应为 20pt")
        }
        // 紧凑宽度直板 iPhone 的系统搜索框抽屉内缩同为 20pt，可直接比对；iPad 与 Duo 外屏（466pt 宽）为 16pt 内缩。
        let isCompactSlabPhone = UIDevice.current.userInterfaceIdiom == .phone
            && min(app.frame.width, app.frame.height) < 450
        if isCompactSlabPhone {
            XCTAssertEqual(flatNum.frame.minX, tocSearch.frame.minX, accuracy: 2.5, "普通目录序号左缘应与搜索框左缘对齐")
        }
        let chapter3 = app.staticTexts["第三章 青石巷"].firstMatch
        XCTAssertTrue(chapter3.waitForExistence(timeout: 5), "目录未显示第三章")
        chapter3.tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch3.p1/", timeout: 20), "目录跳转第三章失败")
        attachScreenshot(named: "08-reader-chapter3")

        // 排版设置 → 夜间
        openMenu(in: app)
        app.buttons["reader.settings"].tap()
        XCTAssertTrue(app.navigationBars["排版设置"].waitForExistence(timeout: 6), "排版设置面板未出现")
        attachScreenshot(named: "09-reader-settings")
        // 字号 +2（触发重排）
        app.buttons["settings.textSize.plus"].tap()
        app.buttons["settings.textSize.plus"].tap()
        selectAppearance("夜间", in: app)
        attachScreenshot(named: "10-reader-settings-dark")
        closeSheet(in: app, title: "排版设置")
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch3.p", timeout: 10), "关闭设置后阅读页未恢复")
        attachScreenshot(named: "11-reader-dark")

        // 排版设置 → 墨水屏
        openMenu(in: app)
        app.buttons["reader.settings"].tap()
        XCTAssertTrue(app.navigationBars["排版设置"].waitForExistence(timeout: 6))
        selectAppearance("墨水屏", in: app)
        closeSheet(in: app, title: "排版设置")
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch3.p", timeout: 10))
        attachScreenshot(named: "12-reader-eink")

        // 横屏策略：直板 iPhone / Duo 外屏阅读锁竖屏；iPad / Duo 内屏允许横屏，且默认开启「横屏打开双页模式」
        let portraitLabel = readerStatus(in: app).label
        XCTAssertTrue(portraitLabel.contains(".dp0."), "竖屏应始终为单页")
        let expectLandscape = UIDevice.current.userInterfaceIdiom == .pad || min(app.frame.width, app.frame.height) >= 600
        XCUIDevice.shared.orientation = .landscapeLeft
        if expectLandscape {
            let rotateDeadline = Date().addingTimeInterval(15)
            while Date() < rotateDeadline, app.frame.width <= app.frame.height {
                RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            }
            XCTAssertGreaterThan(app.frame.width, app.frame.height, "横屏后窗口未旋转为横屏")
            let doubleDeadline = Date().addingTimeInterval(8)
            while Date() < doubleDeadline, !readerStatus(in: app).label.contains(".dp1.") {
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            }
            XCTAssertTrue(readerStatus(in: app).label.contains(".dp1."), "横屏默认应开启双页模式")
            sleep(1)
            XCTAssertTrue(readerStatus(in: app).label.contains(".p"), "横屏双页状态异常")
            attachScreenshot(named: "13-reader-double-page-landscape")
        } else {
            RunLoop.current.run(until: Date().addingTimeInterval(2.5))
            XCTAssertLessThan(app.frame.width, app.frame.height, "直板 iPhone / Duo 外屏阅读不应旋转横屏")
            XCTAssertEqual(readerStatus(in: app).label, portraitLabel, "锁定竖屏后分页不应变化")
            attachScreenshot(named: "13-reader-portrait-locked")
        }
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch3.p", timeout: 15), "转回竖屏后阅读页未恢复")

        // 排版设置 → 白天
        openMenu(in: app)
        app.buttons["reader.settings"].tap()
        XCTAssertTrue(app.navigationBars["排版设置"].waitForExistence(timeout: 6))
        selectAppearance("白天", in: app)
        closeSheet(in: app, title: "排版设置")
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch3.p", timeout: 10))

        // 卷曲翻页（慢速拖拽）
        let before = readerStatus(in: app).label
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.5))
        let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.16, dy: 0.5))
        from.press(forDuration: 0.15, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertTrue(waitForStatusChange(in: app, from: before, timeout: 8), "卷曲拖拽未完成翻页")
        attachScreenshot(named: "14-reader-after-curl")

        // 返回书架
        openMenu(in: app)
        app.buttons["reader.back"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["accessory.continueReading"].firstMatch.waitForExistence(timeout: 10), "返回书架未显示继续阅读入口")
        attachScreenshot(named: "15-bookshelf-continue")
    }

    // MARK: - 章末翻页

    @MainActor
    func testPageTurnAtChapterEndAdvancesToNextChapter() throws {
        let app = launchFresh()
        importSampleBook(in: app)
        let card = app.buttons["bookshelf.book.测试样书"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 30), "阅读器未就绪")

        // 一路点击右侧翻到当前章最后一页，再多点一次应进入下一章第 1 页。
        for turn in 0..<20 {
            let before = readerStatus(in: app).label
            if !before.hasPrefix("ch1.") { break }
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).tap()
            if turn == 0 {
                XCTAssertTrue(waitForStatusChange(in: app, from: before, timeout: 8), "右侧点击未翻页")
            } else if !waitForStatusChange(in: app, from: before, timeout: 8) {
                break
            }
            if !readerStatus(in: app).label.hasPrefix("ch1.") { break }
        }
        let finalLabel = readerStatus(in: app).label
        XCTAssertTrue(finalLabel.hasPrefix("ch2.p1/"), "章末点击翻页未进入下一章第1页，当前：\(finalLabel)")
        attachScreenshot(named: "15b-reader-next-chapter-by-tap")
    }

    @MainActor
    func testChapterBoundarySwipeAdvancesToNextChapter() throws {
        let app = launchFresh()
        importSampleBook(in: app)
        let card = app.buttons["bookshelf.book.测试样书"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 11))
        card.tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 30), "阅读器未就绪")

        // 点击翻到本章最后一页。
        var label = readerStatus(in: app).label
        for _ in 0..<20 {
            let pagePart = label.split(separator: ".").first(where: { $0.hasPrefix("p") })?.dropFirst()
            let counts = pagePart?.split(separator: "/")
            guard counts?.count == 2, let page = Int(counts![0]), let total = Int(counts![1]), page < total else { break }
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).tap()
            XCTAssertTrue(waitForStatusChange(in: app, from: label, timeout: 8), "未翻到下一页")
            label = readerStatus(in: app).label
        }
        XCTAssertTrue(label.hasPrefix("ch1.p"), "未停留在第一章末页：\(label)")

        // 章末左滑：应与普通翻页一致进入下一章第 1 页。
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.5))
        let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.16, dy: 0.5))
        from.press(forDuration: 0.15, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch2.p1/", timeout: 20), "章末卷曲左滑没有进入下一章")
        attachScreenshot(named: "15c-reader-next-chapter-by-swipe")

        // 反向：章首右滑回到上一章末页。
        let reverseFrom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.16, dy: 0.5))
        let reverseTo = app.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.5))
        reverseFrom.press(forDuration: 0.15, thenDragTo: reverseTo, withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p3/", timeout: 20), "章首卷曲右滑没有回到上一章末页")
    }

    // MARK: - Test 2: 书签 / 进度 / 退出重进保持 / 进度面板

    @MainActor
    func testReaderBookmarkProgressPersistence() throws {
        let app = launchFresh()
        importSampleBook(in: app)
        let card = app.buttons["bookshelf.book.测试样书"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p1/", timeout: 30), "阅读器未就绪")

        // 翻到第 3 页
        let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5))
        right.tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p2/", timeout: 8), "未翻到第 2 页")
        right.tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p3/", timeout: 8), "未翻到第 3 页")

        // 下拉手势添加书签（先等翻页卷曲动画结束，否则手势会落在转场期间被忽略）
        sleep(1)
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.26))
        let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.74))
        top.press(forDuration: 0.05, thenDragTo: bottom)
        // Toast 仅显示 1.8s，XCUITest 等待 App 空闲后可能已消失：截图留档，书签是否写入由下方书签面板断言。
        attachScreenshot(named: "16-reader-bookmark-toast")

        // 书签面板
        openMenu(in: app)
        app.buttons["reader.bookmarks"].tap()
        XCTAssertTrue(app.navigationBars.matching(NSPredicate(format: "identifier BEGINSWITH '书签'")).firstMatch.waitForExistence(timeout: 6), "书签面板未出现")
        XCTAssertTrue(app.buttons["删除书签"].firstMatch.waitForExistence(timeout: 5), "下拉书签未写入书签列表")
        attachScreenshot(named: "17-reader-bookmarks")
        closeSheet(in: app, title: "书签 · 1")

        // 退出到书架：底栏附属条应显示继续阅读入口与进度
        openMenu(in: app)
        app.buttons["reader.back"].tap()
        let continueEntry = app.descendants(matching: .any)["accessory.continueReading"].firstMatch
        XCTAssertTrue(continueEntry.waitForExistence(timeout: 10), "返回书架未显示继续阅读入口")
        XCTAssertTrue(continueEntry.label.contains("读到") || app.staticTexts.containing(NSPredicate(format: "label CONTAINS '读到：'")).firstMatch.exists, "继续阅读入口缺少进度")
        attachScreenshot(named: "18-bookshelf-continue")

        // 重进阅读器：恢复到第 1 章第 3 页
        continueEntry.tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p3/", timeout: 30), "重进阅读器未恢复到上次页码")

        // 目录跳到第五章
        openMenu(in: app)
        app.buttons["reader.toc"].tap()
        let chapter5 = app.staticTexts["第五章 故人来"].firstMatch
        XCTAssertTrue(app.navigationBars.matching(NSPredicate(format: "identifier BEGINSWITH '目录'")).firstMatch.waitForExistence(timeout: 6))
        XCTAssertTrue(chapter5.waitForExistence(timeout: 5), "目录未显示第五章")
        chapter5.tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch5.p1/", timeout: 20), "目录跳转第五章失败")
        attachScreenshot(named: "19-reader-chapter5")

        // 进度面板：下一章
        openMenu(in: app)
        app.buttons["reader.progress"].tap()
        XCTAssertTrue(app.navigationBars["阅读进度"].waitForExistence(timeout: 6), "进度面板未出现")
        attachScreenshot(named: "20-reader-progress")
        app.buttons["progress.nextChapter"].tap()
        closeSheet(in: app, title: "阅读进度")
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch6.p1/", timeout: 20), "进度面板下一章失败")
        attachScreenshot(named: "21-reader-chapter6")

        // 退出重进：恢复第六章
        openMenu(in: app)
        app.buttons["reader.back"].tap()
        XCTAssertTrue(continueEntry.waitForExistence(timeout: 10), "返回书架未显示继续阅读入口")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS '第六章'")).firstMatch.waitForExistence(timeout: 5), "继续阅读入口未更新到第六章")
        continueEntry.tap()
        XCTAssertTrue(waitForStatus(in: app, prefix: "ch6.p1/", timeout: 30), "重进阅读器未恢复第六章")
    }

    // MARK: - Test 3: 书架分组 / 批量移动 / 布局 / 删分组

    @MainActor
    func testBookshelfGroupsLayoutAndBatch() throws {
        let app = launchFresh()
        importSampleBook(in: app)
        let card = app.buttons["bookshelf.book.测试样书"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))

        // 新建分组
        let newGroup = app.buttons["bookshelf.group.new"].firstMatch
        XCTAssertTrue(newGroup.waitForExistence(timeout: 5), "缺少新建分组入口")
        newGroup.tap()
        let createAlert = app.alerts["新建分组"].firstMatch
        XCTAssertTrue(createAlert.waitForExistence(timeout: 5), "新建分组弹窗未出现")
        let field = createAlert.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        field.typeText("武侠")
        createAlert.buttons["创建"].tap()
        let createdAlert = app.alerts["提示"].firstMatch
        XCTAssertTrue(createdAlert.waitForExistence(timeout: 8), "创建分组结果提示未出现")
        XCTAssertTrue(createdAlert.staticTexts.containing(NSPredicate(format: "label CONTAINS '武侠'")).firstMatch.exists)
        createdAlert.buttons["好"].tap()
        let groupChip = app.buttons["bookshelf.group.1"].firstMatch
        XCTAssertTrue(groupChip.waitForExistence(timeout: 5), "分组筛选条未出现新分组")
        attachScreenshot(named: "22-bookshelf-group-created")

        // 编辑模式批量移动
        app.buttons["bookshelf.edit"].tap()
        XCTAssertTrue(app.buttons["bookshelf.selectAll"].waitForExistence(timeout: 5), "编辑模式批量栏未出现")
        card.tap()
        XCTAssertTrue(app.staticTexts["已选 1 本"].waitForExistence(timeout: 5), "未选中书籍")
        attachScreenshot(named: "23-bookshelf-edit-selected")
        app.buttons["bookshelf.moveMenu"].tap()
        let moveTo = app.buttons["武侠"].firstMatch
        XCTAssertTrue(moveTo.waitForExistence(timeout: 5), "移动菜单未列出分组")
        moveTo.tap()
        let movedAlert = app.alerts["提示"].firstMatch
        XCTAssertTrue(movedAlert.waitForExistence(timeout: 8), "移动结果提示未出现")
        XCTAssertTrue(movedAlert.staticTexts.containing(NSPredicate(format: "label CONTAINS '武侠'")).firstMatch.exists)
        movedAlert.buttons["好"].tap()
        XCTAssertTrue(app.staticTexts["全部"].waitForExistence(timeout: 5))

        // 筛选武侠分组
        groupChip.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 5), "武侠分组下未显示书籍")
        attachScreenshot(named: "24-bookshelf-group-filtered")

        // 切回全部并切换列表布局
        app.buttons["bookshelf.group.all"].tap()
        app.buttons["bookshelf.more"].tap()
        let layoutItem = app.buttons["布局"].firstMatch
        XCTAssertTrue(layoutItem.waitForExistence(timeout: 5), "更多菜单未出现布局项")
        layoutItem.tap()
        let gridItem = app.buttons["网格"].firstMatch
        let listItem = app.buttons["列表"].firstMatch
        XCTAssertTrue(gridItem.waitForExistence(timeout: 5), "布局子菜单未出现网格项")
        XCTAssertTrue(listItem.waitForExistence(timeout: 5), "布局子菜单未出现列表项")
        XCTAssertFalse(app.buttons["网格 2 列"].exists, "布局子菜单仍保留网格 2 列")
        XCTAssertFalse(app.buttons["网格 3 列"].exists, "布局子菜单仍保留网格 3 列")
        listItem.tap()
        XCTAssertTrue(app.staticTexts["测试作者"].waitForExistence(timeout: 5), "列表布局未显示作者")
        attachScreenshot(named: "25-bookshelf-list-layout")

        // 长按分组删除
        groupChip.press(forDuration: 1.2)
        let deleteGroup = app.buttons["删除分组"].firstMatch
        XCTAssertTrue(deleteGroup.waitForExistence(timeout: 5), "分组长按菜单未出现删除选项")
        deleteGroup.tap()
        let confirm = app.buttons["删除分组「武侠」"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "删除分组确认未出现")
        confirm.tap()
        XCTAssertTrue(groupChip.waitForNonExistence(timeout: 8), "分组删除后筛选条未更新")
        XCTAssertTrue(app.buttons["bookshelf.book.测试样书"].firstMatch.waitForExistence(timeout: 5), "删除分组后书籍丢失")
        attachScreenshot(named: "26-bookshelf-after-group-delete")
    }

    // MARK: - Test 4: 系统字体选择（苹方/宋体/楷体/圆体，按需下载）

    @MainActor
    func testReaderSystemFonts() throws {
        let app = launchFresh()
        importSampleBook(in: app)
        let card = app.buttons["bookshelf.book.测试样书"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "导入后书架未显示《测试样书》")
        card.tap()
        XCTAssertTrue(waitForStatusContains(in: app, ".f=pingfang", timeout: 30), "默认字体应为苹方")

        openMenu(in: app)
        app.buttons["reader.settings"].tap()
        XCTAssertTrue(app.navigationBars["排版设置"].waitForExistence(timeout: 6), "排版设置面板未出现")
        XCTAssertTrue(app.buttons["settings.font.pingfang"].waitForExistence(timeout: 5), "缺少字体选项")
        for key in ["pingfang", "songti", "kaiti", "yuanti"] {
            XCTAssertTrue(app.buttons["settings.font.\(key)"].exists, "缺少字体选项 \(key)")
        }
        attachScreenshot(named: "27-reader-settings-fonts")

        let cases: [(key: String, title: String, shot: String)] = [
            ("songti", "宋体", "28-reader-font-songti"),
            ("kaiti", "楷体", "29-reader-font-kaiti"),
            ("yuanti", "圆体", "30-reader-font-yuanti"),
        ]
        for item in cases {
            app.buttons["settings.font.\(item.key)"].tap()
            // 关闭面板后等待按需下载完成并应用到阅读页（已缓存通常 <1s，首次联网下载放宽到 45s）
            closeSheet(in: app, title: "排版设置")
            XCTAssertTrue(waitForStatusContains(in: app, ".f=\(item.key)", timeout: 45), "选择\(item.title)后字体未生效")
            XCTAssertTrue(waitForStatus(in: app, prefix: "ch1.p", timeout: 10), "切换字体后阅读页未恢复")
            attachScreenshot(named: item.shot)
            openMenu(in: app)
            app.buttons["reader.settings"].tap()
            XCTAssertTrue(app.navigationBars["排版设置"].waitForExistence(timeout: 6), "排版设置面板未出现")
        }

        // 回到苹方（系统内置，无需下载）
        app.buttons["settings.font.pingfang"].tap()
        closeSheet(in: app, title: "排版设置")
        XCTAssertTrue(waitForStatusContains(in: app, ".f=pingfang", timeout: 15), "切回苹方失败")
        attachScreenshot(named: "31-reader-font-pingfang")
    }

    // MARK: - Test 5: 单本移出书架使用锚定 popover

    @MainActor
    func testBookshelfRemoveAnchoredPopover() throws {
        let app = launchFresh()
        importSampleBook(in: app)
        let card = app.buttons["bookshelf.book.测试样书"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "导入后书架未显示《测试样书》")

        card.press(forDuration: 1.2)
        let remove = app.buttons["移出书架"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 5), "长按菜单未出现移出书架")
        remove.tap()

        let confirm = app.buttons["移出 1 本"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "移出书架确认 popover 未出现")
        XCTAssertTrue(app.staticTexts["移出书架"].firstMatch.exists, "popover 缺少标题")
        attachScreenshot(named: "32-bookshelf-remove-popover")

        // 取消：书还在。
        app.buttons["取消"].firstMatch.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 3), "取消后书籍不应消失")

        // 再次长按并确认：书从书架移除。
        card.press(forDuration: 1.2)
        XCTAssertTrue(remove.waitForExistence(timeout: 5), "第二次长按未出现移出书架")
        remove.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "第二次移出确认未出现")
        confirm.tap()
        XCTAssertTrue(app.staticTexts["书架还是空的"].waitForExistence(timeout: 8), "确认移出后未回到空态")
    }

    // MARK: - Helpers

    @MainActor
    private func launchFresh() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-reset"]
        app.launch()
        XCTAssertTrue(app.staticTexts["书架还是空的"].waitForExistence(timeout: 15), "书架空态未出现")
        attachScreenshot(named: "01-bookshelf-empty")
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
        attachScreenshot(named: "02-import-result")
        alert.buttons["好"].tap()
    }

    @MainActor
    private func readerStatus(in app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'ch' AND label CONTAINS '.u'")).firstMatch
    }

    @MainActor
    @discardableResult
    private func waitForStatus(in app: XCUIApplication, prefix: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let element = readerStatus(in: app)
            if element.exists, element.label.hasPrefix(prefix) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        let current = readerStatus(in: app)
        XCTFail("等待阅读器状态前缀 \(prefix) 超时，当前：\(current.exists ? current.label : "无")")
        return false
    }

    @MainActor
    private func waitForStatusChange(in app: XCUIApplication, from label: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let element = readerStatus(in: app)
            if element.exists, element.label != label { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return false
    }

    @MainActor
    @discardableResult
    private func waitForStatusContains(in app: XCUIApplication, _ needle: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let element = readerStatus(in: app)
            if element.exists, element.label.contains(needle) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        let current = readerStatus(in: app)
        XCTFail("等待阅读器状态包含 \(needle) 超时，当前：\(current.exists ? current.label : "无")")
        return false
    }

    @MainActor
    private func openMenu(in app: XCUIApplication) {
        if app.buttons["reader.toc"].waitForExistence(timeout: 0.6) { return }
        for dy in [0.78, 0.6, 0.5] {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: dy)).tap()
            if app.buttons["reader.toc"].waitForExistence(timeout: 2.5) { return }
            for cancelID in ["reader.highlightMenu.cancel", "reader.highlight.cancel"] {
                let cancel = app.descendants(matching: .any).matching(identifier: cancelID).firstMatch
                if cancel.exists { cancel.tap() }
            }
        }
        XCTAssertTrue(app.buttons["reader.toc"].waitForExistence(timeout: 6), "阅读菜单未出现")
    }

    @MainActor
    private func selectAppearance(_ label: String, in app: XCUIApplication) {
        let button = app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5), "缺少外观模式选项：\(label)")
        button.tap()
    }

    @MainActor
    private func closeSheet(in app: XCUIApplication, title: String) {
        let done = app.buttons["完成"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5), "面板缺少完成按钮")
        done.tap()
        XCTAssertTrue(app.navigationBars[title].waitForNonExistence(timeout: 6), "面板未关闭")
    }

    @MainActor
    private func attachScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
