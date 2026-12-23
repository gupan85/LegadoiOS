import Testing
import Foundation
import LegadoCore
import LegadoStorage
import LegadoNetwork
import LegadoTransfer

private struct StubHTTP: HTTPClient {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        HTTPResponse(url: request.url, statusCode: 200, data: Data("{}".utf8))
    }
}

private func shanghaiCalendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
    return calendar
}

private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0, calendar: Calendar) -> Date {
    calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
}

@Suite("Phase 6 Cron 解析与自动任务协议")
struct CronAndAutoTaskTests {

    // MARK: - Cron

    @Test("Cron：通配/步长/列表/范围/别名/日月或语义与 nextDate")
    func cronParsingAndNextDate() throws {
        let cal = shanghaiCalendar()
        let everyMinute = try CronExpression("* * * * *")
        #expect(everyMinute.matches(date(2026, 1, 1, 10, 0, 30, calendar: cal), calendar: cal))
        #expect(everyMinute.nextDate(after: date(2026, 1, 1, 10, 0, 30, calendar: cal), calendar: cal) == date(2026, 1, 1, 10, 1, calendar: cal))

        let step = try CronExpression("*/15 * * * *")
        #expect(step.minute.values == [0, 15, 30, 45])
        #expect(step.nextDate(after: date(2026, 1, 1, 10, 1, calendar: cal), calendar: cal) == date(2026, 1, 1, 10, 15, calendar: cal))

        let list = try CronExpression("0,30 9,18 * * *")
        #expect(list.hour.values == [9, 18])
        #expect(list.nextDate(after: date(2026, 1, 1, 9, 0, calendar: cal), calendar: cal) == date(2026, 1, 1, 9, 30, calendar: cal))
        #expect(list.nextDate(after: date(2026, 1, 1, 9, 30, calendar: cal), calendar: cal) == date(2026, 1, 1, 18, 0, calendar: cal))

        // 工作日 9 点：2026-01-03 为周六 → 下一次为 2026-01-05（周一）09:00
        let weekday = try CronExpression("0 9 * * 1-5")
        #expect(weekday.nextDate(after: date(2026, 1, 3, 10, 0, calendar: cal), calendar: cal) == date(2026, 1, 5, 9, 0, calendar: cal))
        #expect(weekday.dayOfWeek.values == [1, 2, 3, 4, 5])

        // 步长范围与月份别名：每年 1 月与 7 月的 1 日 0 点
        let halfYear = try CronExpression("0 0 1 1,7 *")
        #expect(halfYear.nextDate(after: date(2026, 2, 1, 0, 0, calendar: cal), calendar: cal) == date(2026, 7, 1, 0, 0, calendar: cal))
        let namedMonth = try CronExpression("0 0 1 JAN,JUL *")
        #expect(namedMonth.month.values == [1, 7])
        let rangeStep = try CronExpression("0 8-18/2 * * *")
        #expect(rangeStep.hour.values == [8, 10, 12, 14, 16, 18])

        // 周日 7 与 0 等价
        let sunday = try CronExpression("0 0 * * 7")
        #expect(sunday.dayOfWeek.values == [0])
        #expect(sunday.nextDate(after: date(2026, 1, 3, 0, 0, calendar: cal), calendar: cal) == date(2026, 1, 4, 0, 0, calendar: cal))

        // 日/周同时受限 → 或语义：13 号或周五
        let either = try CronExpression("0 0 13 * 5")
        #expect(either.matches(date(2026, 1, 9, 0, 0, calendar: cal), calendar: cal))   // 周五
        #expect(either.matches(date(2026, 1, 13, 0, 0, calendar: cal), calendar: cal))  // 13 号（周二）
        #expect(!either.matches(date(2026, 1, 14, 0, 0, calendar: cal), calendar: cal))
        // 日受限、周为 * → 只看日期
        let domOnly = try CronExpression("0 0 13 * *")
        #expect(!domOnly.matches(date(2026, 1, 9, 0, 0, calendar: cal), calendar: cal))
        #expect(domOnly.matches(date(2026, 1, 13, 0, 0, calendar: cal), calendar: cal))

        // 跨月/跨年推进
        let monthly = try CronExpression("30 23 31 * *")
        #expect(monthly.nextDate(after: date(2026, 1, 31, 23, 30, calendar: cal), calendar: cal) == date(2026, 3, 31, 23, 30, calendar: cal))
    }

    @Test("Cron：非法输入报错且 isValid 为 false")
    func cronInvalidInputs() {
        let invalid = ["* * * *", "* * * * * *", "60 * * * *", "* 24 * * *", "* * 0 * *", "* * 32 * *", "* * * 13 *", "* * * * 8", "abc * * * *", "*/0 * * * *", "5-1 * * * *", "1,,2 * * * *", "* * * * 1-", "*/x * * * *"]
        for expression in invalid {
            #expect(!CronExpression.isValid(expression), "应判为非法：\(expression)")
            #expect((try? CronExpression(expression)) == nil)
        }
        #expect(throws: CronError.fieldCount(4)) { try CronExpression("* * * *") }
        #expect(throws: CronError.outOfRange(field: "分钟", value: 60, range: 0...59)) { try CronExpression("60 * * * *") }
        #expect(throws: CronError.invalidStep(field: "分钟", token: "*/0")) { try CronExpression("*/0 * * * *") }
        #expect(throws: CronError.invalidRange(field: "分钟", token: "5-1")) { try CronExpression("5-1 * * * *") }
        #expect(throws: CronError.emptyField("分钟")) { try CronExpression(",, * * * *") }
        #expect(CronExpression.isValid("*/5 0-23/2 1,15 * 1-5"))
    }

    // MARK: - Action parser

    @Test("自动任务动作解析：数组/对象/包装/JSON 字符串、notify 截断、非法动作报错")
    func actionParser() throws {
        let array = try AutoTaskActionParser.parse([
            ["type": "refreshtoc", "bookUrl": "https://example.com/book/1"],
            ["type": "notify", "title": "更新完成", "content": "《测试》已更新 3 章"]
        ] as [Any])
        #expect(array == [
            .refreshToc(bookUrl: "https://example.com/book/1"),
            .notify(title: "更新完成", content: "《测试》已更新 3 章")
        ])

        let single = try AutoTaskActionParser.parse(["action": "refresh_toc", "url": "https://example.com/b2"] as [String: Any])
        #expect(single == [.refreshToc(bookUrl: "https://example.com/b2")])

        let wrapped = try AutoTaskActionParser.parse(["actions": [["type": "notify", "message": "仅正文"]]] as [String: Any])
        #expect(wrapped == [.notify(title: "", content: "仅正文")])

        let jsonString = "[{\"type\":\"refreshtoc\",\"bookUrl\":\"u1\"},{\"type\":\"notify\",\"title\":\"t\",\"content\":\"c\"}]"
        let fromString = try AutoTaskActionParser.parse(jsonString)
        #expect(fromString.count == 2)
        #expect(fromString[0] == .refreshToc(bookUrl: "u1"))
        #expect(fromString[1] == .notify(title: "t", content: "c"))

        // 超长通知截断：标题 ≤200、正文 ≤4000
        let longTitle = String(repeating: "标", count: 250)
        let longContent = String(repeating: "文", count: 5000)
        let truncated = try AutoTaskActionParser.parse(["type": "notify", "title": longTitle, "content": longContent] as [String: Any])
        guard case .notify(let title, let content) = truncated.first else {
            Issue.record("应解析为 notify")
            return
        }
        #expect(title.count == AutoTaskAction.maxNotifyTitleLength)
        #expect(content.count == AutoTaskAction.maxNotifyContentLength)
        #expect(title.count == 200 && content.count == 4000)

        #expect(throws: AutoTaskError.missingBookUrl) {
            try AutoTaskActionParser.parse(["type": "refreshtoc"] as [String: Any])
        }
        #expect(throws: AutoTaskError.unsupportedAction("deleteBook")) {
            try AutoTaskActionParser.parse(["type": "deleteBook"] as [String: Any])
        }
        #expect(throws: AutoTaskError.emptyActions) { try AutoTaskActionParser.parse([] as [Any]) }
        #expect(throws: AutoTaskError.emptyActions) { try AutoTaskActionParser.parse(nil) }
        #expect(throws: AutoTaskError.invalidResult("not json")) { try AutoTaskActionParser.parse("not json") }
    }

    @Test("book_update 单书任务生成：脚本在临时书源上下文求值并返回 refreshtoc")
    func bookUpdateTaskGeneration() throws {
        let book = Book(bookUrl: "https://example.com/book/\"quoted\"", origin: "s1", name: "测试书", author: "作者甲")
        let task = AutoTaskContext.bookUpdateTask(for: book, cron: "30 7 * * *", id: 9)
        #expect(task.id == 9)
        #expect(task.name == "更新《测试书》")
        #expect(task.cron == "30 7 * * *")
        #expect(AutoTaskContext.bookUpdateTaskID(bookUrl: book.bookUrl) == "book_update:https://example.com/book/\"quoted\"")

        let executor = AutoTaskExecutor(http: StubHTTP())
        let evaluated = try executor.evaluate(script: task.script, task: task)
        #expect(evaluated.actions == [.refreshToc(bookUrl: book.bookUrl)])
    }

    @Test("自动任务脚本上下文：source 字段（loginUrl/header/jsLib）与 task 绑定、@js: 前缀")
    func scriptContextBindings() throws {
        var task = AutoTaskRule(id: 3, name: "签到", cron: "0 8 * * *", script: "")
        task.loginUrl = "https://example.com/login"
        task.header = "{\"User-Agent\":\"Legado\"}"
        task.jsLib = "function greet(n) { return 'hi ' + n; }"
        task.concurrentRate = "1000/2"
        let executor = AutoTaskExecutor(http: StubHTTP())
        let script = "@js:(function(){ return [{type:'notify', title: source.bookSourceName + ':' + task.name, content: source.loginUrl + '|' + greet('x') + '|' + source.header}]; })()"
        let evaluated = try executor.evaluate(script: script, task: task)
        #expect(evaluated.actions == [.notify(title: "签到:签到", content: "https://example.com/login|hi x|{\"User-Agent\":\"Legado\"}")])
        #expect(AutoTaskContext.source(for: task).bookSourceUrl == "auto_task:3")
    }

    // MARK: - Schedule & runner

    @Test("调度策略：到期判断、下一次触发、前台补跑 missedTasks")
    func schedulePolicy() throws {
        let cal = shanghaiCalendar()
        let now = date(2026, 1, 5, 9, 5, calendar: cal)
        var task = AutoTaskRule(id: 1, name: "每日", cron: "0 9 * * *", script: "[]")
        // 从未运行：当天 9:00 已过 → 到期
        #expect(AutoTaskSchedulePolicy.isDue(task: task, now: now, calendar: cal))
        // 从未运行：当天 8:00 前 → 未到期
        #expect(!AutoTaskSchedulePolicy.isDue(task: task, now: date(2026, 1, 5, 8, 30, calendar: cal), calendar: cal))
        // 上次运行在当天 9:00 之后 → 未到期
        task.lastRunTime = Int64(date(2026, 1, 5, 9, 0, 30, calendar: cal).timeIntervalSince1970 * 1000)
        #expect(!AutoTaskSchedulePolicy.isDue(task: task, now: now, calendar: cal))
        // 上次运行在昨天 → 到期
        task.lastRunTime = Int64(date(2026, 1, 4, 9, 0, 10, calendar: cal).timeIntervalSince1970 * 1000)
        #expect(AutoTaskSchedulePolicy.isDue(task: task, now: now, calendar: cal))
        // 禁用 / 非法 cron → 不到期
        task.enabled = false
        #expect(!AutoTaskSchedulePolicy.isDue(task: task, now: now, calendar: cal))
        task.enabled = true
        task.cron = "bad"
        #expect(!AutoTaskSchedulePolicy.isDue(task: task, now: now, calendar: cal))
        #expect(AutoTaskSchedulePolicy.nextRunDate(for: task, after: now, calendar: cal) == nil)

        task.cron = "0 9 * * *"
        #expect(AutoTaskSchedulePolicy.nextRunDate(for: task, after: now, calendar: cal) == date(2026, 1, 6, 9, 0, calendar: cal))

        // 前台补跑：lastCheck 为昨天 9:10，期间 9:00 触发过且晚于 lastRun
        var due = AutoTaskRule(id: 2, name: "补跑", cron: "0 9 * * *", script: "[]")
        due.lastRunTime = Int64(date(2026, 1, 3, 9, 0, calendar: cal).timeIntervalSince1970 * 1000)
        let missed = AutoTaskSchedulePolicy.missedTasks([due, AutoTaskRule(id: 3, name: "已跑", cron: "0 9 * * *", script: "[]", lastRunTime: Int64(date(2026, 1, 5, 9, 1, calendar: cal).timeIntervalSince1970 * 1000))], lastCheck: date(2026, 1, 4, 9, 10, calendar: cal), now: now, calendar: cal)
        #expect(missed.map(\.id) == [2])
        #expect(AutoTaskSchedulePolicy.missedTasks([due], lastCheck: nil, now: now, calendar: cal).isEmpty)
        #expect(AutoTaskSchedulePolicy.missedTasks([due], lastCheck: now, now: now, calendar: cal).isEmpty)
    }

    @Test("自动任务运行器：执行 refreshtoc/notify、写回 lastRunTime/lastLog、日志落库与失败处理")
    func runnerExecution() async throws {
        let store = try LegadoStore.inMemory()
        let recorder = ActionRecorder()
        let runner = AutoTaskRunner(
            store: store, http: StubHTTP(),
            refreshToc: { bookUrl in
                if bookUrl == "bad" { throw LegadoError.network("目录拉取失败") }
                await recorder.recordRefresh(bookUrl)
                return "新增 2 章"
            },
            notify: { title, content in
                await recorder.recordNotify(title: title, content: content)
            }
        )
        let task = AutoTaskRule(
            id: 1, name: "双动作", cron: "* * * * *",
            script: "[{type:'refreshtoc', bookUrl:'b1'}, {type:'notify', title:'完成', content:'ok'}]"
        )
        try await store.saveAutoTaskRule(task)
        let taskID = task.id
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let result = await runner.run(task: task, now: now)
        #expect(result.success)
        #expect(result.actions.count == 2)
        #expect(result.message.contains("刷新目录 1") && result.message.contains("通知 1"))
        #expect(result.ranAt == 1_800_000_000_000)
        #expect(await recorder.refreshes == ["b1"])
        #expect(await recorder.notifications.first?.title == "完成")
        #expect(result.log.contains("新增 2 章"))

        let stored = try await store.autoTaskRules().first
        #expect(stored?.lastRunTime == 1_800_000_000_000)
        #expect(stored?.lastLog?.contains("notify [完成]") == true)
        let logs = try await store.autoTaskLogs(limit: 10)
        #expect(logs.count == 1)
        #expect(logs.first?.taskId == taskID)
        #expect(logs.first?.success == true)

        // 失败动作：success=false 并记录错误
        let failing = AutoTaskRule(id: 2, name: "失败任务", cron: "* * * * *", script: "[{type:'refreshtoc', bookUrl:'bad'}]")
        try await store.saveAutoTaskRule(failing)
        let failed = await runner.run(task: failing, now: now)
        #expect(!failed.success)
        #expect(failed.message.contains("目录拉取失败"))
        #expect(try await store.autoTaskLogs(limit: 10).first?.success == false)

        // JS 异常：失败并落日志
        let broken = AutoTaskRule(id: 3, name: "语法错误", cron: "* * * * *", script: "throw new Error('boom')")
        try await store.saveAutoTaskRule(broken)
        let brokenResult = await runner.run(task: broken, now: now)
        #expect(!brokenResult.success)
        #expect(brokenResult.log.contains("boom"))

        // runDue：只执行到期且启用的任务
        let dueTask = AutoTaskRule(id: 4, name: "到期", cron: "0 9 * * *", script: "[{type:'notify', title:'due', content:'x'}]", enabled: true)
        try await store.saveAutoTaskRule(dueTask)
        let future = date(2026, 1, 10, 9, 30, calendar: shanghaiCalendar())
        let dueResults = await runner.runDue(now: future)
        #expect(dueResults.contains { $0.taskId == dueTask.id && $0.success })
        let again = await runner.runDue(now: future.addingTimeInterval(60))
        #expect(!again.contains { $0.taskId == dueTask.id })
    }
}

private actor ActionRecorder {
    private(set) var refreshes: [String] = []
    private(set) var notifications: [(title: String, content: String)] = []

    func recordRefresh(_ url: String) { refreshes.append(url) }
    func recordNotify(title: String, content: String) { notifications.append((title, content)) }
}
