import Foundation

/// 本地化日期显示（唯一出处）。一律显示「12月5日 周六」这类本地化格式，不用裸 ISO。
enum DateFormats {
    private static func make(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = format
        return f
    }

    /// "12月5日 周六"
    static let short = make("M月d日 EEE")
    /// 周头标签："12月7日"
    static let weekday = make("M月d日")
    /// 悬浮完整日期："2025年3月14日 周五"（周头只显示月日，年份靠它补足）。
    static let fullDay = make("yyyy年M月d日 EEE")
    /// 跨年时间轴提示："2024年3月"
    static let yearMonth = make("yyyy年M月")
    /// 纯时间："09:30"
    static let timeOnly = make("HH:mm")
    /// 带星期与时分："12月15日 周二 09:30"
    static let shortWithTime = make("M月d日 EEE HH:mm")
    /// 卡片紧凑带时分："12月15日 09:30"
    static let weekdayWithTime = make("M月d日 HH:mm")

    /// 日期范围：同日只显示一次，否则 "12月5日 周六 → 12月12日 周六"
    static func range(_ start: Date, _ end: Date) -> String {
        Calendar.current.isDate(start, inSameDayAs: end)
            ? short.string(from: start)
            : "\(short.string(from: start)) → \(short.string(from: end))"
    }

    /// 卡片专用紧凑范围：单日带星期（"12月5日 周六"），跨日去掉星期（"12月4日 → 12月5日"）。
    static func cardRange(_ start: Date, _ end: Date) -> String {
        Calendar.current.isDate(start, inSameDayAs: end)
            ? short.string(from: start)
            : "\(weekday.string(from: start)) → \(weekday.string(from: end))"
    }

    /// 节点完整日期/时间范围：当 `node.includesTime == true` 时包含 HH:mm。
    static func nodeRange(_ node: Node) -> String {
        formattedNodeRange(node, allDay: range, withTime: shortWithTime)
    }

    /// 节点卡片紧凑日期/时间范围：当 `node.includesTime == true` 时包含 HH:mm。
    static func cardNodeRange(_ node: Node) -> String {
        formattedNodeRange(node, allDay: cardRange, withTime: weekdayWithTime)
    }

    private static func formattedNodeRange(
        _ node: Node,
        allDay: (Date, Date) -> String,
        withTime: DateFormatter
    ) -> String {
        guard node.includesTime else { return allDay(node.start, node.end) }
        if Calendar.current.isDate(node.start, inSameDayAs: node.end) {
            let startText = withTime.string(from: node.start)
            let endTime = timeOnly.string(from: node.end)
            return timeOnly.string(from: node.start) == endTime ? startText : "\(startText)–\(endTime)"
        }
        return "\(withTime.string(from: node.start)) → \(withTime.string(from: node.end))"
    }
}

extension Date {
    /// 每分钟量化一次当前时间：避免毫秒级 Date 击穿视图缓存/等值比较。
    static var minuteQuantizedNow: Date {
        Date(timeIntervalSinceReferenceDate: floor(Date().timeIntervalSinceReferenceDate / 60) * 60)
    }
}

extension Calendar {
    /// 给定日期所在周的周一零点。
    func startOfWeek(for date: Date) -> Date {
        let start = startOfDay(for: date)
        let daysFromMonday = (component(.weekday, from: start) + 5) % 7
        return self.date(byAdding: .day, value: -daysFromMonday, to: start)!
    }
}

extension String {
    /// 去除首尾空白后的非空字符串；全为空白时返回 `nil`。
    var trimmedNonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

extension Optional where Wrapped == String {
    /// 去除首尾空白后的非空字符串；为 `nil` 或全为空白时返回 `nil`。
    var trimmedNonEmpty: String? {
        self?.trimmedNonEmpty
    }
}

/// 零分配 UUID 字节序比较，与 `lhs.uuidString < rhs.uuidString` 全域等价。
@inline(__always)
func uuidLessThan(_ lhs: UUID, _ rhs: UUID) -> Bool {
    let a = lhs.uuid
    let b = rhs.uuid
    if a.0 != b.0 { return a.0 < b.0 }
    if a.1 != b.1 { return a.1 < b.1 }
    if a.2 != b.2 { return a.2 < b.2 }
    if a.3 != b.3 { return a.3 < b.3 }
    if a.4 != b.4 { return a.4 < b.4 }
    if a.5 != b.5 { return a.5 < b.5 }
    if a.6 != b.6 { return a.6 < b.6 }
    if a.7 != b.7 { return a.7 < b.7 }
    if a.8 != b.8 { return a.8 < b.8 }
    if a.9 != b.9 { return a.9 < b.9 }
    if a.10 != b.10 { return a.10 < b.10 }
    if a.11 != b.11 { return a.11 < b.11 }
    if a.12 != b.12 { return a.12 < b.12 }
    if a.13 != b.13 { return a.13 < b.13 }
    if a.14 != b.14 { return a.14 < b.14 }
    return a.15 < b.15
}

/// 高速且 DST 精确的公历日索引：预扫描窗口内的夏令时跳变点，
/// 将 `Date → 日偏移 / 年月日时分` 从逐节点 Foundation Calendar 调用降为纯整数运算，
/// 非公历日历或极端越界时间戳自动回退到 `Calendar`。
struct CalendarDayIndex {
    private let calendar: Calendar
    private let timeZone: TimeZone
    private let isGregorian: Bool
    private let origin: Date
    private let windowStart: TimeInterval
    private let windowEnd: TimeInterval
    private let initialOffset: Int64
    private let transitions: [(at: TimeInterval, offsetAfter: Int64)]
    let originUnixDay: Int64

    init(calendar: Calendar = .current, origin: Date, spanMin: Date, spanMax: Date) {
        self.calendar = calendar
        let tz = calendar.timeZone
        self.timeZone = tz
        let gregorian = calendar.identifier == .gregorian
        self.isGregorian = gregorian
        self.origin = origin

        let tOrigin = origin.timeIntervalSince1970
        let tMin = min(tOrigin, spanMin.timeIntervalSince1970)
        let tMax = max(tOrigin, spanMax.timeIntervalSince1970)

        if gregorian,
           tMin.isFinite, tMax.isFinite,
           abs(tMin) < 1e13, abs(tMax) < 1e13 {
            let wStart = tMin - 86_400
            let wEnd = tMax + 86_400
            self.windowStart = wStart
            self.initialOffset = Int64(tz.secondsFromGMT(for: Date(timeIntervalSince1970: wStart)))

            var collected: [(at: TimeInterval, offsetAfter: Int64)] = []
            var cursor = Date(timeIntervalSince1970: wStart)
            var coveredEnd = wEnd
            var guardCount = 0
            while let next = tz.nextDaylightSavingTimeTransition(after: cursor) {
                let nextT = next.timeIntervalSince1970
                guard nextT > cursor.timeIntervalSince1970, nextT <= wEnd else { break }
                collected.append((at: nextT, offsetAfter: Int64(tz.secondsFromGMT(for: next))))
                cursor = next
                guardCount += 1
                if guardCount >= 1024 {
                    coveredEnd = nextT
                    break
                }
            }
            self.windowEnd = coveredEnd
            self.transitions = collected
            let originSec = Int64(floor(tOrigin)) + Self.lookupOffset(
                tOrigin,
                windowStart: wStart,
                windowEnd: coveredEnd,
                initialOffset: self.initialOffset,
                transitions: collected,
                timeZone: tz
            )
            self.originUnixDay = Self.floorDiv(originSec, 86_400)
        } else {
            self.windowStart = 0
            self.windowEnd = -1
            self.initialOffset = 0
            self.transitions = []
            self.originUnixDay = 0
        }
    }

    @inline(__always)
    private static func lookupOffset(
        _ t: TimeInterval,
        windowStart: TimeInterval,
        windowEnd: TimeInterval,
        initialOffset: Int64,
        transitions: [(at: TimeInterval, offsetAfter: Int64)],
        timeZone: TimeZone
    ) -> Int64 {
        if t >= windowStart && t <= windowEnd {
            if transitions.isEmpty {
                return initialOffset
            }
            var lo = 0
            var hi = transitions.count
            while lo < hi {
                let mid = (lo + hi) >> 1
                if transitions[mid].at <= t {
                    lo = mid + 1
                } else {
                    hi = mid
                }
            }
            return lo == 0 ? initialOffset : transitions[lo - 1].offsetAfter
        }
        return Int64(timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: t)))
    }

    @inline(__always)
    private func offsetSeconds(for t: TimeInterval) -> Int64 {
        Self.lookupOffset(
            t,
            windowStart: windowStart,
            windowEnd: windowEnd,
            initialOffset: initialOffset,
            transitions: transitions,
            timeZone: timeZone
        )
    }

    @inline(__always)
    func unixDay(for date: Date) -> Int64 {
        let t = date.timeIntervalSince1970
        guard isGregorian, t.isFinite, abs(t) < 1e13 else {
            let days = calendar.dateComponents([.day], from: origin, to: calendar.startOfDay(for: date)).day ?? 0
            return originUnixDay + Int64(days)
        }
        let sec = Int64(floor(t)) + offsetSeconds(for: t)
        return Self.floorDiv(sec, 86_400)
    }

    @inline(__always)
    func dayOffset(for date: Date) -> Int {
        Int(unixDay(for: date) - originUnixDay)
    }

    @inline(__always)
    func civilDate(dayOffset: Int) -> (year: Int, month: Int, day: Int) {
        if isGregorian {
            return Self.civilDate(fromUnixDay: originUnixDay + Int64(dayOffset))
        }
        let target = calendar.date(byAdding: .day, value: dayOffset, to: origin) ?? origin
        let comps = calendar.dateComponents([.year, .month, .day], from: target)
        return (comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }

    @inline(__always)
    func localDateTime(for date: Date) -> (year: Int, month: Int, day: Int, hour: Int, minute: Int) {
        let t = date.timeIntervalSince1970
        guard isGregorian, t.isFinite, abs(t) < 1e13 else {
            let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            return (comps.year ?? 0, comps.month ?? 0, comps.day ?? 0, comps.hour ?? 0, comps.minute ?? 0)
        }
        let sec = Int64(floor(t)) + offsetSeconds(for: t)
        let dayNum = Self.floorDiv(sec, 86_400)
        let secOfDay = Int(sec - dayNum * 86_400)
        let civil = Self.civilDate(fromUnixDay: dayNum)
        return (civil.year, civil.month, civil.day, secOfDay / 3600, (secOfDay % 3600) / 60)
    }

    /// 将当日零点按天数推进，无 DST 跨越时纯算术完成，跨 DST 周委托给 Calendar 保证精确。
    @inline(__always)
    func advanceStartOfDay(_ date: Date, byDays days: Int) -> Date {
        guard isGregorian else {
            return calendar.date(byAdding: .day, value: days, to: date)!
        }
        let t0 = date.timeIntervalSince1970
        guard t0.isFinite, abs(t0) < 1e13 else {
            return calendar.date(byAdding: .day, value: days, to: date)!
        }
        let t1 = t0 + Double(days) * 86_400.0
        if transitions.isEmpty && t0 >= windowStart && t1 >= windowStart && t1 <= windowEnd {
            return Date(timeIntervalSince1970: t1)
        }
        if t0 >= windowStart && t1 >= windowStart && t1 <= windowEnd {
            let o0 = offsetSeconds(for: t0)
            let o1 = offsetSeconds(for: t1)
            if o0 == o1 && offsetSeconds(for: t1 - 1) == o1 && offsetSeconds(for: t1 + 3600) == o1 {
                return Date(timeIntervalSince1970: t1)
            }
        }
        return calendar.date(byAdding: .day, value: days, to: date)!
    }

    /// O(1) 本地日序号，供布局缓存跨午夜自动失效。
    @inline(__always)
    static func dayOrdinal(for date: Date, calendar: Calendar = .current) -> Int64 {
        let t = date.timeIntervalSince1970
        guard calendar.identifier == .gregorian, t.isFinite, abs(t) < 1e13 else {
            return Int64(floor(calendar.startOfDay(for: date).timeIntervalSinceReferenceDate / 86_400))
        }
        let sec = Int64(floor(t)) + Int64(calendar.timeZone.secondsFromGMT(for: date))
        return floorDiv(sec, 86_400)
    }

    /// 欧几里得向下整除（正确处理 1970 年前负时间戳）。
    @inline(__always)
    static func floorDiv(_ a: Int64, _ b: Int64) -> Int64 {
        let q = a / b
        let r = a % b
        return r < 0 ? (q - 1) : q
    }

    /// Howard Hinnant 公历日期算法：1970-01-01 起的日序号 → (year, month, day)。
    @inline(__always)
    static func civilDate(fromUnixDay z: Int64) -> (year: Int, month: Int, day: Int) {
        let z2 = z + 719_468
        let era = (z2 >= 0 ? z2 : z2 - 146_096) / 146_097
        let doe = z2 - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp + (mp < 10 ? 3 : -9)
        let year = y + (m <= 2 ? 1 : 0)
        return (Int(year), Int(m), Int(d))
    }
}
