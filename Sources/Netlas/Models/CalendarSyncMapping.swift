import Foundation

/// 日历同步的纯逻辑：哪些节点该同步、节点 → 事件字段的映射、变更指纹。
/// EventKit 的实际读写在 CalendarSyncService；这里不依赖 EventKit，便于单测。
struct CalendarEventDescriptor: Equatable {
    var title: String
    var startDate: Date
    var endDate: Date
    var isAllDay: Bool
    var notes: String
}

enum CalendarSyncMapping {
    /// 专用日历名（已锁定决定）。
    static let calendarTitle = "Netlas"

    /// 定时事件的时长：截止时刻起 1 小时。
    static let timedEventDuration: TimeInterval = 3600

    /// 只同步法定死线节点（已锁定决定）。
    static func shouldSync(_ node: Node) -> Bool {
        node.deadlineKind == .statutory
    }

    /// 节点 → 事件描述：
    /// - 标题含案件名与节点名（「案件名 · 节点名」；无案件时只用节点名）。
    /// - 带时分：定时事件，起于截止时刻，时长 1 小时。
    /// - 不带时分：全天事件，落在截止日（end 为次日 00:00，EventKit 全天事件的排他结束）。
    static func descriptor(
        for node: Node,
        project: Project?,
        calendar: Calendar = .current
    ) -> CalendarEventDescriptor? {
        guard shouldSync(node) else { return nil }
        let title = project.map { "\($0.name) · \(node.title)" } ?? node.title
        let notes = "法定死线 · 由 Netlas 同步"
        if node.includesTime {
            return CalendarEventDescriptor(
                title: title,
                startDate: node.end,
                endDate: node.end.addingTimeInterval(timedEventDuration),
                isAllDay: false,
                notes: notes
            )
        }
        let dayStart = calendar.startOfDay(for: node.end)
        let nextDay = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart
        return CalendarEventDescriptor(
            title: title,
            startDate: dayStart,
            endDate: nextDay,
            isAllDay: true,
            notes: notes
        )
    }

    /// 变更指纹：标题、案件名、截止时刻或时分精度变化时指纹改变，同步层据此决定是否更新事件。
    static func fingerprint(for node: Node, project: Project?) -> Int {
        var hasher = Hasher()
        hasher.combine(node.title)
        hasher.combine(project?.name ?? "")
        hasher.combine(node.end.timeIntervalSince1970)
        hasher.combine(node.includesTime)
        return hasher.finalize()
    }
}
