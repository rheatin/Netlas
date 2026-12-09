import Foundation
import SwiftUI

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

/// 统一提醒时间表达：相对天数、日程前分钟、当天晨间汇总或绝对时刻。
enum ReminderSchedule: Codable, Hashable, Sendable {
    case daysBefore(days: Int, hour: Int, minute: Int)
    case minutesBefore(minutes: Int)
    case allDayMorning
    case exactDate(Date)

    private enum CodingKeys: String, CodingKey {
        case kind, days, hour, minute, minutes, date
    }

    private enum Kind: String, Codable {
        case daysBefore, minutesBefore, allDayMorning, exactDate
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = (try? container.decode(Kind.self, forKey: .kind)) ?? .daysBefore
        switch kind {
        case .daysBefore:
            let days = (try? container.decode(Int.self, forKey: .days)) ?? 0
            let hour = (try? container.decode(Int.self, forKey: .hour)) ?? 9
            let minute = (try? container.decode(Int.self, forKey: .minute)) ?? 0
            self = .daysBefore(days: days, hour: hour, minute: minute)
        case .minutesBefore:
            let minutes = (try? container.decode(Int.self, forKey: .minutes)) ?? 0
            self = .minutesBefore(minutes: minutes)
        case .allDayMorning:
            self = .allDayMorning
        case .exactDate:
            let date = (try? container.decode(Date.self, forKey: .date)) ?? Date()
            self = .exactDate(date)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .daysBefore(let days, let hour, let minute):
            try container.encode(Kind.daysBefore, forKey: .kind)
            try container.encode(days, forKey: .days)
            try container.encode(hour, forKey: .hour)
            try container.encode(minute, forKey: .minute)
        case .minutesBefore(let minutes):
            try container.encode(Kind.minutesBefore, forKey: .kind)
            try container.encode(minutes, forKey: .minutes)
        case .allDayMorning:
            try container.encode(Kind.allDayMorning, forKey: .kind)
        case .exactDate(let date):
            try container.encode(Kind.exactDate, forKey: .kind)
            try container.encode(date, forKey: .date)
        }
    }
}

/// 提醒强度：普通横幅通知 vs 时效性闹钟强提醒。
enum ReminderUrgency: String, Codable, CaseIterable, Identifiable, Sendable {
    case standard
    case alarm

    var id: String { rawValue }

    var label: String {
        switch self {
        case .standard: return "普通提醒"
        case .alarm: return "闹钟强提醒"
        }
    }

    var systemImage: String {
        switch self {
        case .standard: return "bell.fill"
        case .alarm: return "alarm.fill"
        }
    }
}

/// 推迟提醒的快捷选项。
enum SnoozeOption: String, CaseIterable, Identifiable, Sendable {
    case minutes10
    case hour1
    case tomorrowMorning

    var id: String { rawValue }

    var label: String {
        switch self {
        case .minutes10: return "推迟 10 分钟"
        case .hour1: return "推迟 1 小时"
        case .tomorrowMorning: return "明天早 9 点"
        }
    }
}

/// 节点提醒规则：统一 schedule + urgency，并保留旧版 daysBefore/hour/minute 兼容键。
struct ReminderRule: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var schedule: ReminderSchedule
    var urgency: ReminderUrgency
    var message: String
    var isDismissed: Bool
    var snoozedUntil: Date?

    init(
        id: UUID = UUID(),
        schedule: ReminderSchedule,
        urgency: ReminderUrgency = .standard,
        message: String,
        isDismissed: Bool = false,
        snoozedUntil: Date? = nil
    ) {
        self.id = id
        self.schedule = schedule
        self.urgency = urgency
        self.message = message
        self.isDismissed = isDismissed
        self.snoozedUntil = snoozedUntil
    }

    /// 旧版便捷构造（v0.1.0 调用点无需改动）。
    init(
        id: UUID = UUID(),
        daysBefore: Int,
        hour: Int = 9,
        minute: Int = 0,
        urgency: ReminderUrgency = .standard,
        message: String,
        isDismissed: Bool = false,
        snoozedUntil: Date? = nil
    ) {
        self.init(
            id: id,
            schedule: .daysBefore(days: daysBefore, hour: hour, minute: minute),
            urgency: urgency,
            message: message,
            isDismissed: isDismissed,
            snoozedUntil: snoozedUntil
        )
    }

    // MARK: - 兼容计算属性

    var daysBefore: Int {
        if case .daysBefore(let days, _, _) = schedule { return days }
        return 0
    }

    var hour: Int {
        if case .daysBefore(_, let hour, _) = schedule { return hour }
        return 9
    }

    var minute: Int {
        if case .daysBefore(_, _, let minute) = schedule { return minute }
        return 0
    }

    // MARK: - Codable（双向兼容 v0.1.0 ↔ v0.2.0）

    private enum CodingKeys: String, CodingKey {
        case id, schedule, urgency, message, isDismissed, snoozedUntil
        case daysBefore, hour, minute
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? container.decode(UUID.self, forKey: .id)) ?? UUID()
        self.message = (try? container.decode(String.self, forKey: .message)) ?? ""
        self.isDismissed = (try? container.decode(Bool.self, forKey: .isDismissed)) ?? false

        if let schedule = try? container.decode(ReminderSchedule.self, forKey: .schedule) {
            self.schedule = schedule
        } else {
            let days = (try? container.decode(Int.self, forKey: .daysBefore)) ?? 0
            let hour = (try? container.decode(Int.self, forKey: .hour)) ?? 9
            let minute = (try? container.decode(Int.self, forKey: .minute)) ?? 0
            self.schedule = .daysBefore(days: days, hour: hour, minute: minute)
        }

        self.urgency = container.decodeEnumOrDefault(
            ReminderUrgency.self,
            forKey: .urgency,
            default: .standard
        )
        self.snoozedUntil = try? container.decodeIfPresent(Date.self, forKey: .snoozedUntil)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(schedule, forKey: .schedule)
        try container.encode(urgency, forKey: .urgency)
        try container.encode(message, forKey: .message)
        try container.encode(isDismissed, forKey: .isDismissed)
        try container.encodeIfPresent(snoozedUntil, forKey: .snoozedUntil)
        // 旧版兼容键：让 v0.1.0 构建仍能解码同一份 JSON。
        try container.encode(daysBefore, forKey: .daysBefore)
        try container.encode(hour, forKey: .hour)
        try container.encode(minute, forKey: .minute)
    }

    // MARK: - 触发时间

    /// 计算该规则对指定节点的实际触发时间；已推迟的规则以 snoozedUntil 为准。
    func triggerDate(
        for node: Node,
        morningHour: Int = 9,
        morningMinute: Int = 0,
        calendar: Calendar = .current
    ) -> Date {
        if let snoozedUntil { return snoozedUntil }

        switch schedule {
        case .daysBefore(let days, let hour, let minute):
            let endDay = calendar.startOfDay(for: node.end)
            let targetDay = calendar.date(byAdding: .day, value: -days, to: endDay) ?? endDay
            let candidate = calendar.date(
                bySettingHour: hour,
                minute: minute,
                second: 0,
                of: targetDay
            ) ?? targetDay
            if node.includesTime && days == 0 {
                return min(candidate, node.end)
            }
            return candidate
        case .minutesBefore(let minutes):
            return calendar.date(byAdding: .minute, value: -minutes, to: node.end) ?? node.end
        case .allDayMorning:
            let endDay = calendar.startOfDay(for: node.end)
            return calendar.date(
                bySettingHour: morningHour,
                minute: morningMinute,
                second: 0,
                of: endDay
            ) ?? endDay
        case .exactDate(let date):
            return date
        }
    }

    var shortOffsetLabel: String {
        switch schedule {
        case .daysBefore(let days, let hour, let minute):
            return days == 0
                ? String(format: "当天 %02d:%02d", hour, minute)
                : "提前 \(days) 天"
        case .minutesBefore(let minutes):
            if minutes >= 60 && minutes % 60 == 0 {
                return "提前 \(minutes / 60) 小时"
            }
            return "提前 \(minutes) 分钟"
        case .allDayMorning:
            return "当天晨间汇总"
        case .exactDate:
            return "定点提醒"
        }
    }

    // MARK: - 硬死线安全网

    /// 切换为法定死线且尚无提醒时，自动挂载的 30 / 7 / 1 / 当日四级防线。
    static func statutorySafetyLadder() -> [ReminderRule] {
        [
            ReminderRule(
                daysBefore: 30, hour: 9, minute: 0,
                urgency: .standard,
                message: "硬死线前 30 天准备与核查"
            ),
            ReminderRule(
                daysBefore: 7, hour: 9, minute: 0,
                urgency: .standard,
                message: "硬死线前 7 天复核关键材料"
            ),
            ReminderRule(
                daysBefore: 1, hour: 9, minute: 0,
                urgency: .alarm,
                message: "硬死线前 1 天最终确认与提交"
            ),
            ReminderRule(
                daysBefore: 0, hour: 9, minute: 0,
                urgency: .alarm,
                message: "硬死线当日最终确认与提交"
            ),
        ]
    }

    /// 前序提醒逾期未确认时，临近硬死线的后续提醒自动升格为闹钟。
    /// 纯计算，不修改存储中的 `urgency`。
    func escalationState(
        for node: Node,
        siblingRules: [ReminderRule],
        now: Date,
        morningHour: Int = 9,
        morningMinute: Int = 0,
        calendar: Calendar = .current
    ) -> ReminderEscalationState {
        guard !isDismissed,
              !node.status.isTerminal,
              node.deadlineKind == .statutory,
              urgency != .alarm else {
            return .normal
        }

        let selfTrigger = triggerDate(
            for: node,
            morningHour: morningHour,
            morningMinute: morningMinute,
            calendar: calendar
        )
        let hasEarlierUnacknowledged = siblingRules.contains { other in
            guard other.id != self.id, !other.isDismissed else { return false }
            let otherTrigger = other.triggerDate(
                for: node,
                morningHour: morningHour,
                morningMinute: morningMinute,
                calendar: calendar
            )
            return otherTrigger < selfTrigger && otherTrigger <= now
        }
        guard hasEarlierUnacknowledged else { return .normal }

        let isDueOrNearDeadline = selfTrigger <= now
            || node.end.timeIntervalSince(selfTrigger) <= 86_400 * 2
        guard isDueOrNearDeadline else { return .normal }
        return .escalated(reason: "前序提醒未确认，已自动升格为闹钟强提醒")
    }

    /// 实际生效的提醒强度：显式闹钟或动态升级都返回 `.alarm`。
    func effectiveUrgency(
        for node: Node,
        siblingRules: [ReminderRule],
        now: Date,
        morningHour: Int = 9,
        morningMinute: Int = 0,
        calendar: Calendar = .current
    ) -> ReminderUrgency {
        if urgency == .alarm { return .alarm }
        return escalationState(
            for: node,
            siblingRules: siblingRules,
            now: now,
            morningHour: morningHour,
            morningMinute: morningMinute,
            calendar: calendar
        ).isEscalated ? .alarm : .standard
    }
}

/// 应用内常驻闹钟横幅的数据项。
struct ActiveAlarmItem: Identifiable, Equatable {
    var id: UUID { ruleID }
    let nodeID: UUID
    let ruleID: UUID
    let projectName: String
    let projectColor: ProjectColor
    let projectCustomColorHex: String?
    let nodeTitle: String
    let message: String
    let triggerDate: Date
    let isStatutory: Bool
    /// 非 nil 表示该闹钟由「前序提醒未确认」自动升格而来。
    let escalationReason: String?

    init(
        nodeID: UUID,
        ruleID: UUID,
        projectName: String,
        projectColor: ProjectColor,
        projectCustomColorHex: String? = nil,
        nodeTitle: String,
        message: String,
        triggerDate: Date,
        isStatutory: Bool,
        escalationReason: String? = nil
    ) {
        self.nodeID = nodeID
        self.ruleID = ruleID
        self.projectName = projectName
        self.projectColor = projectColor
        self.projectCustomColorHex = projectCustomColorHex
        self.nodeTitle = nodeTitle
        self.message = message
        self.triggerDate = triggerDate
        self.isStatutory = isStatutory
        self.escalationReason = escalationReason
    }

    /// 横幅展示色：与项目 displayColor 同一解析规则。
    var displayColor: Color { projectColor.resolvedColor(customHex: projectCustomColorHex) }
}

/// 自动排期冲突等级。
enum ConflictSeverity: Int, Comparable, Hashable, Sendable {
    case critical = 0
    case warning = 1

    static func < (lhs: ConflictSeverity, rhs: ConflictSeverity) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var label: String {
        switch self {
        case .critical: return "时段撞车"
        case .warning: return "同日撞期"
        }
    }
}

/// 自动检测到的排期冲突。
struct ScheduleConflict: Identifiable, Hashable, Sendable {
    let id: String
    let nodeAID: UUID
    let nodeBID: UUID
    let severity: ConflictSeverity
    let conflictDate: Date
    let reason: String
    let hasExistingConflictLink: Bool
}

/// 法定死线提醒的动态升级状态（不写回存储）。
enum ReminderEscalationState: Equatable, Sendable {
    case normal
    case escalated(reason: String)

    var isEscalated: Bool {
        if case .escalated = self { return true }
        return false
    }

    var reason: String? {
        if case .escalated(let text) = self { return text }
        return nil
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
                ReminderRule(schedule: .daysBefore(days: 10, hour: 9, minute: 0), message: "确认当事人是否上诉"),
                ReminderRule(schedule: .daysBefore(days: 5, hour: 9, minute: 0), message: "完成上诉状初稿"),
                ReminderRule(schedule: .daysBefore(days: 2, hour: 9, minute: 0), message: "核对签章寄出"),
                ReminderRule(
                    schedule: .daysBefore(days: 0, hour: 9, minute: 0),
                    urgency: .alarm,
                    message: "法定上诉期截止"
                ),
            ]
        case .preservationRenewal:
            return [
                ReminderRule(schedule: .daysBefore(days: 45, hour: 9, minute: 0), message: "评估续保与保函"),
                ReminderRule(
                    schedule: .daysBefore(days: 30, hour: 9, minute: 0),
                    urgency: .alarm,
                    message: "到达续封申请红线"
                ),
                ReminderRule(schedule: .daysBefore(days: 7, hour: 9, minute: 0), message: "复核法院办理回执"),
            ]
        case .courtHearing:
            return [
                ReminderRule(schedule: .daysBefore(days: 7, hour: 9, minute: 0), message: "核对证据与当事人辅导"),
                ReminderRule(schedule: .daysBefore(days: 1, hour: 9, minute: 0), message: "检查出庭原件与律所公函"),
                ReminderRule(schedule: .minutesBefore(minutes: 120), message: "开庭前2小时核对材料并出发"),
                ReminderRule(
                    schedule: .minutesBefore(minutes: 30),
                    urgency: .alarm,
                    message: "开庭前30分钟到庭候审"
                ),
            ]
        case .evidencePeriod:
            return [
                ReminderRule(schedule: .daysBefore(days: 7, hour: 9, minute: 0), message: "催收当事人原始凭证"),
                ReminderRule(schedule: .daysBefore(days: 3, hour: 9, minute: 0), message: "整理装订证据目录"),
                ReminderRule(
                    schedule: .daysBefore(days: 1, hour: 9, minute: 0),
                    urgency: .alarm,
                    message: "提交法院并留存签收单"
                ),
            ]
        }
    }
}
