import Foundation

/// 月历网格纯函数：从 CalendarDatePicker 抽出以便单测（行为与原实现逐行一致）。
/// 给定任意日期与日历，返回其所在月份的 6 行 × 7 列共 42 格日期：
/// 以 calendar.firstWeekday 为周首，月初之前用上月日期补位，月末之后用下月日期补足。
enum CalendarMonthGrid {
    static func days(forMonthContaining date: Date, calendar: Calendar) -> [Date] {
        guard let monthStart = calendar.date(
            from: calendar.dateComponents([.year, .month], from: date)
        ) else { return [] }
        let weekday = calendar.component(.weekday, from: monthStart)
        let leading = (weekday - calendar.firstWeekday + 7) % 7
        guard let firstCell = calendar.date(byAdding: .day, value: -leading, to: monthStart) else {
            return []
        }
        return (0..<42).compactMap { calendar.date(byAdding: .day, value: $0, to: firstCell) }
    }
}
