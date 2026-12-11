import Foundation

/// 本地化日期显示（唯一出处）。一律显示「12月5日 周六」这类本地化格式，不用裸 ISO。
enum DateFormats {
    /// "12月5日 周六"
    static let short: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 EEE"
        return f
    }()

    /// 周头标签："12月7日"
    static let weekday: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日"
        return f
    }()

    /// 悬浮完整日期："2025年3月14日 周五"（周头只显示月日，年份靠它补足）。
    static let fullDay: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy年M月d日 EEE"
        return f
    }()

    /// 跨年时间轴提示："2024年3月"
    static let yearMonth: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy年M月"
        return f
    }()

    /// 纯时间："09:30"
    static let timeOnly: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "HH:mm"
        return f
    }()

    /// 带星期与时分："12月15日 周二 09:30"
    static let shortWithTime: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 EEE HH:mm"
        return f
    }()

    /// 卡片紧凑带时分："12月15日 09:30"
    static let weekdayWithTime: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 HH:mm"
        return f
    }()

    /// 日期范围：同日只显示一次，否则 "12月5日 周六 → 12月12日 周六"
    static func range(_ start: Date, _ end: Date) -> String {
        if Calendar.current.isDate(start, inSameDayAs: end) {
            return short.string(from: start)
        }
        return "\(short.string(from: start)) → \(short.string(from: end))"
    }

    /// 卡片专用紧凑范围：单日带星期（"12月5日 周六"），跨日去掉星期（"12月4日 → 12月5日"）。
    /// 卡片宽 204pt，带星期的完整范围会溢出截断（v2 实拍发现），故卡面用紧凑版，
    /// 完整版仍用于工具提示、侧栏与列表。
    static func cardRange(_ start: Date, _ end: Date) -> String {
        if Calendar.current.isDate(start, inSameDayAs: end) {
            return short.string(from: start)
        }
        return "\(weekday.string(from: start)) → \(weekday.string(from: end))"
    }

    /// 节点完整日期/时间范围：当 `node.includesTime == true` 时包含 HH:mm。
    static func nodeRange(_ node: Node) -> String {
        guard node.includesTime else {
            return range(node.start, node.end)
        }
        let cal = Calendar.current
        if cal.isDate(node.start, inSameDayAs: node.end) {
            let startText = shortWithTime.string(from: node.start)
            if timeOnly.string(from: node.start) == timeOnly.string(from: node.end) {
                return startText
            }
            return "\(startText)–\(timeOnly.string(from: node.end))"
        }
        return "\(shortWithTime.string(from: node.start)) → \(shortWithTime.string(from: node.end))"
    }

    /// 节点卡片紧凑日期/时间范围：当 `node.includesTime == true` 时包含 HH:mm。
    static func cardNodeRange(_ node: Node) -> String {
        guard node.includesTime else {
            return cardRange(node.start, node.end)
        }
        let cal = Calendar.current
        if cal.isDate(node.start, inSameDayAs: node.end) {
            let startText = weekdayWithTime.string(from: node.start)
            if timeOnly.string(from: node.start) == timeOnly.string(from: node.end) {
                return startText
            }
            return "\(startText)–\(timeOnly.string(from: node.end))"
        }
        return "\(weekdayWithTime.string(from: node.start)) → \(weekdayWithTime.string(from: node.end))"
    }
}
