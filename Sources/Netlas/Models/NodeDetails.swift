import Foundation

/// 截止时间性质：普通计划时间 vs 不可逾越的法定死线。
enum DeadlineKind: String, Codable, CaseIterable, Identifiable {
    case planned
    case statutory

    var id: String { rawValue }

    var label: String {
        switch self {
        case .planned: return "计划时间"
        case .statutory: return "法定死线"
        }
    }

    var systemImage: String {
        switch self {
        case .planned: return "calendar"
        case .statutory: return "exclamationmark.shield.fill"
        }
    }
}

/// 节点内嵌清单项（如庭前核对项、证据提交清单）。
struct ChecklistItem: Identifiable, Codable, Hashable {
    var id: UUID
    var title: String
    var isDone: Bool

    init(id: UUID = UUID(), title: String, isDone: Bool = false) {
        self.id = id
        self.title = title
        self.isDone = isDone
    }
}

/// 节点提醒规则：相对节点截止时间提前若干天、指定时分触发。
struct ReminderRule: Identifiable, Codable, Hashable {
    var id: UUID
    var daysBefore: Int
    var hour: Int
    var minute: Int
    var message: String
    var isDismissed: Bool

    init(
        id: UUID = UUID(),
        daysBefore: Int,
        hour: Int = 9,
        minute: Int = 0,
        message: String,
        isDismissed: Bool = false
    ) {
        self.id = id
        self.daysBefore = daysBefore
        self.hour = hour
        self.minute = minute
        self.message = message
        self.isDismissed = isDismissed
    }

    /// 计算该规则对指定节点的实际触发时间。
    /// 若节点精确到时分且为当天提醒（daysBefore == 0），则不超过节点截止时刻。
    func triggerDate(for node: Node, calendar: Calendar = .current) -> Date {
        let endDay = calendar.startOfDay(for: node.end)
        let targetDay = calendar.date(byAdding: .day, value: -daysBefore, to: endDay) ?? endDay
        let candidate = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: targetDay) ?? targetDay
        if node.includesTime && daysBefore == 0 {
            return min(candidate, node.end)
        }
        return candidate
    }

    var shortOffsetLabel: String {
        if daysBefore == 0 {
            return String(format: "当天 %02d:%02d", hour, minute)
        }
        return "提前 \(daysBefore) 天"
    }
}

/// 常见诉讼/仲裁场景的多级提醒预设模板。
enum ReminderPreset: String, CaseIterable, Identifiable {
    case appeal15Days
    case preservationRenewal
    case courtHearing
    case evidencePeriod

    var id: String { rawValue }

    var label: String {
        switch self {
        case .appeal15Days: return "上诉期（15天）"
        case .preservationRenewal: return "财产保全续封"
        case .courtHearing: return "开庭准备"
        case .evidencePeriod: return "举证期限"
        }
    }

    func makeRules() -> [ReminderRule] {
        switch self {
        case .appeal15Days:
            return [
                ReminderRule(daysBefore: 10, hour: 9, minute: 0, message: "确认当事人是否上诉"),
                ReminderRule(daysBefore: 5, hour: 9, minute: 0, message: "完成上诉状初稿"),
                ReminderRule(daysBefore: 2, hour: 9, minute: 0, message: "核对签章寄出"),
                ReminderRule(daysBefore: 0, hour: 9, minute: 0, message: "法定上诉期截止"),
            ]
        case .preservationRenewal:
            return [
                ReminderRule(daysBefore: 45, hour: 9, minute: 0, message: "评估续保与保函"),
                ReminderRule(daysBefore: 30, hour: 9, minute: 0, message: "到达续封申请红线"),
                ReminderRule(daysBefore: 7, hour: 9, minute: 0, message: "复核法院办理回执"),
            ]
        case .courtHearing:
            return [
                ReminderRule(daysBefore: 7, hour: 9, minute: 0, message: "核对证据与当事人辅导"),
                ReminderRule(daysBefore: 1, hour: 9, minute: 0, message: "检查出庭原件与律所公函"),
                ReminderRule(daysBefore: 0, hour: 8, minute: 0, message: "复核出庭材料并出发"),
            ]
        case .evidencePeriod:
            return [
                ReminderRule(daysBefore: 7, hour: 9, minute: 0, message: "催收当事人原始凭证"),
                ReminderRule(daysBefore: 3, hour: 9, minute: 0, message: "整理装订证据目录"),
                ReminderRule(daysBefore: 1, hour: 9, minute: 0, message: "提交法院并留存签收单"),
            ]
        }
    }
}
