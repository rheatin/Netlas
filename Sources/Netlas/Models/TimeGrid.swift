import Foundation

/// 节点时刻的 10 分钟网格：时间编辑器的分钟步进与「精确到时分」开启时的吸附共用同一规则。
enum TimeGrid {
    static let stepMinutes = 10

    /// 把时刻吸附到最近的 10 分钟（四舍五入，秒清零；23:55 及以后进位到次日 00:00）。
    static func snapped(_ date: Date, calendar: Calendar = .current) -> Date {
        let startOfDay = calendar.startOfDay(for: date)
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        let totalMinutes = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        let snappedMinutes = (totalMinutes + stepMinutes / 2) / stepMinutes * stepMinutes
        return startOfDay.addingTimeInterval(TimeInterval(snappedMinutes * 60))
    }
}
