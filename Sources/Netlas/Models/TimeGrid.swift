import Foundation

/// 节点时刻的分钟网格：时间编辑器以 1 分钟步进提供完整精度（00–59 任意分钟可选）。
/// 2026-12-09 纠正：Char 的要求是「精确到时分」自动勾选，不是把分钟限制到 10 分档位；
/// 此前的 10 分钟吸附已撤销，`snapped(_:)` 只清零秒数，绝不改动小时/分钟。
enum TimeGrid {
    static let stepMinutes = 1

    /// 归一化时刻：保留原小时与分钟，仅清零秒与小数秒。
    static func snapped(_ date: Date, calendar: Calendar = .current) -> Date {
        let startOfDay = calendar.startOfDay(for: date)
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        let totalMinutes = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        return startOfDay.addingTimeInterval(TimeInterval(totalMinutes * 60))
    }
}
