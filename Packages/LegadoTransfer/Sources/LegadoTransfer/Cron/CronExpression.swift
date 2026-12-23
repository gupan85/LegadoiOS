import Foundation

/// 五段 Cron 表达式解析错误。
public enum CronError: Error, LocalizedError, Sendable, Equatable {
    case fieldCount(Int)
    case emptyField(String)
    case invalidValue(field: String, token: String)
    case outOfRange(field: String, value: Int, range: ClosedRange<Int>)
    case invalidRange(field: String, token: String)
    case invalidStep(field: String, token: String)
    case emptyResult(field: String, token: String)

    public var errorDescription: String? {
        switch self {
        case .fieldCount(let count): return "Cron 表达式需要 5 个字段（分 时 日 月 周），实际 \(count) 个"
        case .emptyField(let field): return "Cron \(field) 字段为空"
        case .invalidValue(let field, let token): return "Cron \(field) 字段含非法值：\(token)"
        case .outOfRange(let field, let value, let range): return "Cron \(field) 字段值 \(value) 超出范围 \(range.lowerBound)-\(range.upperBound)"
        case .invalidRange(let field, let token): return "Cron \(field) 字段范围非法：\(token)"
        case .invalidStep(let field, let token): return "Cron \(field) 字段步长非法：\(token)"
        case .emptyResult(let field, let token): return "Cron \(field) 字段没有匹配值：\(token)"
        }
    }
}

/// 单个 Cron 字段：允许值集合 + 是否通配（`*`）。
public struct CronField: Sendable, Equatable, Hashable {
    public let values: Set<Int>
    public let isWildcard: Bool
    public let raw: String

    /// 解析字段。`range` 为允许值范围；`names` 可提供别名（如月份 JAN、星期 SUN）。
    public static func parse(_ raw: String, name: String, range: ClosedRange<Int>, names: [String: Int] = [:]) throws -> CronField {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { throw CronError.emptyField(name) }
        let wildcard = trimmed == "*"
        var result: Set<Int> = []
        for part in trimmed.split(separator: ",", omittingEmptySubsequences: false) {
            let token = String(part)
            guard !token.isEmpty else { throw CronError.emptyField(name) }
            let segments = token.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard segments.count <= 2 else { throw CronError.invalidStep(field: name, token: token) }
            let base = segments[0]
            var step = 1
            if segments.count == 2 {
                guard let parsed = Int(segments[1]), parsed > 0 else {
                    throw CronError.invalidStep(field: name, token: token)
                }
                step = parsed
            }
            let values: [Int]
            if base == "*" {
                values = Array(range.lowerBound...range.upperBound)
            } else if base.contains("-") {
                let bounds = base.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
                guard bounds.count == 2, let lower = value(bounds[0], names: names), let upper = value(bounds[1], names: names) else {
                    throw CronError.invalidRange(field: name, token: token)
                }
                guard range.contains(lower), range.contains(upper) else {
                    let bad = range.contains(lower) ? upper : lower
                    throw CronError.outOfRange(field: name, value: bad, range: range)
                }
                guard lower <= upper else { throw CronError.invalidRange(field: name, token: token) }
                values = Array(lower...upper)
            } else if let single = value(base, names: names) {
                guard range.contains(single) else { throw CronError.outOfRange(field: name, value: single, range: range) }
                values = [single]
            } else {
                throw CronError.invalidValue(field: name, token: token)
            }
            var index = 0
            for value in values {
                if index % step == 0 { result.insert(value) }
                index += 1
            }
        }
        guard !result.isEmpty else { throw CronError.emptyResult(field: name, token: trimmed) }
        return CronField(values: result, isWildcard: wildcard, raw: trimmed)
    }

    private static func value(_ token: String, names: [String: Int]) -> Int? {
        if let number = Int(token) { return number }
        let upper = token.uppercased()
        if let mapped = names[upper] { return mapped }
        return nil
    }

    func matches(_ value: Int) -> Bool { values.contains(value) }
}

/// 五段 Cron 表达式（分 时 日 月 周），支持 `*`、步长 `*/n`、列表 `a,b`、范围 `a-b`、范围步长 `a-b/n`。
///
/// 日/周同时受限时按标准 Cron 语义取「或」：任一匹配即触发；其中一个为 `*` 时只按另一个判断。
public struct CronExpression: Sendable, Equatable, Hashable {
    public let raw: String
    public let minute: CronField
    public let hour: CronField
    public let dayOfMonth: CronField
    public let month: CronField
    public let dayOfWeek: CronField

    private static let monthNames: [String: Int] = [
        "JAN": 1, "FEB": 2, "MAR": 3, "APR": 4, "MAY": 5, "JUN": 6,
        "JUL": 7, "AUG": 8, "SEP": 9, "OCT": 10, "NOV": 11, "DEC": 12
    ]
    private static let weekdayNames: [String: Int] = [
        "SUN": 0, "MON": 1, "TUE": 2, "WED": 3, "THU": 4, "FRI": 5, "SAT": 6
    ]

    public init(_ expression: String) throws {
        let parts = expression.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" })
            .map(String.init)
        guard parts.count == 5 else { throw CronError.fieldCount(parts.count) }
        self.raw = parts.joined(separator: " ")
        self.minute = try CronField.parse(parts[0], name: "分钟", range: 0...59)
        self.hour = try CronField.parse(parts[1], name: "小时", range: 0...23)
        self.dayOfMonth = try CronField.parse(parts[2], name: "日期", range: 1...31)
        self.month = try CronField.parse(parts[3], name: "月份", range: 1...12, names: Self.monthNames)
        var weekday = try CronField.parse(parts[4], name: "星期", range: 0...7, names: Self.weekdayNames)
        // 7 与 0 都表示周日
        if weekday.values.contains(7) {
            var values = weekday.values
            values.remove(7)
            values.insert(0)
            weekday = CronField(values: values, isWildcard: weekday.isWildcard, raw: weekday.raw)
        }
        self.dayOfWeek = weekday
    }

    public static func isValid(_ expression: String) -> Bool {
        (try? CronExpression(expression)) != nil
    }

    /// 判断某个时间点（按分钟）是否命中表达式。
    public func matches(_ date: Date, calendar: Calendar = CronExpression.gregorian) -> Bool {
        let components = calendar.dateComponents([.minute, .hour, .day, .month, .weekday], from: date)
        guard let minuteValue = components.minute, let hourValue = components.hour,
              let day = components.day, let monthValue = components.month,
              let weekdayValue = components.weekday else { return false }
        // Calendar.weekday: 1=周日 ... 7=周六 → 转为 0=周日 ... 6=周六
        let cronWeekday = weekdayValue - 1
        guard self.minute.matches(minuteValue), self.hour.matches(hourValue), self.month.matches(monthValue) else { return false }
        let domMatches = self.dayOfMonth.matches(day)
        let dowMatches = self.dayOfWeek.matches(cronWeekday)
        if self.dayOfMonth.isWildcard && self.dayOfWeek.isWildcard { return true }
        if self.dayOfMonth.isWildcard { return dowMatches }
        if self.dayOfWeek.isWildcard { return domMatches }
        return domMatches || dowMatches
    }

    /// 严格晚于 `date` 的下一次触发时间；最多向后搜索 5 年，找不到返回 nil。
    public func nextDate(after date: Date, calendar: Calendar = CronExpression.gregorian) -> Date? {
        let start = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        guard let startYear = start.year, let startMonth = start.month, let startDay = start.day else { return nil }
        let startHour = start.hour ?? 0
        let startMinute = start.minute ?? 0
        let hours = hour.values.sorted()
        let minutes = minute.values.sorted()

        // 从当天开始逐日向后搜索（最多 5 年）
        var dayDate = calendar.date(from: DateComponents(year: startYear, month: startMonth, day: startDay)) ?? date
        for offset in 0..<(366 * 5) {
            let components = calendar.dateComponents([.year, .month, .day, .weekday], from: dayDate)
            guard let year = components.year, let monthValue = components.month, let day = components.day,
                  let weekdayValue = components.weekday else { return nil }
            let cronWeekday = weekdayValue - 1
            let monthOK = self.month.matches(monthValue)
            let domMatches = self.dayOfMonth.matches(day)
            let dowMatches = self.dayOfWeek.matches(cronWeekday)
            let dayOK: Bool
            if self.dayOfMonth.isWildcard && self.dayOfWeek.isWildcard {
                dayOK = true
            } else if self.dayOfMonth.isWildcard {
                dayOK = dowMatches
            } else if self.dayOfWeek.isWildcard {
                dayOK = domMatches
            } else {
                dayOK = domMatches || dowMatches
            }
            if monthOK && dayOK {
                for hour in hours {
                    if offset == 0 && hour < startHour { continue }
                    for minute in minutes {
                        if offset == 0 {
                            if hour == startHour && minute <= startMinute { continue }
                            if hour < startHour { continue }
                        }
                        if let candidate = calendar.date(from: DateComponents(year: year, month: monthValue, day: day, hour: hour, minute: minute, second: 0)),
                           candidate > date {
                            return candidate
                        }
                    }
                }
            }
            guard let nextDay = calendar.date(byAdding: .day, value: 1, to: dayDate) else { return nil }
            dayDate = nextDay
        }
        return nil
    }

    /// 下一次触发时间（含当前分钟边界之后）。
    public func nextDate(from date: Date, calendar: Calendar = CronExpression.gregorian) -> Date? {
        nextDate(after: date, calendar: calendar)
    }

    public static var gregorian: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        return calendar
    }
}
