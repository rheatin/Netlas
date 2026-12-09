import Foundation

/// 时间轴上的一个节点。纯数据结构，不依赖 UI。
/// 依赖与跨案关联从 v2 起统一存于 `AppData.links`（单一事实源）。
struct Node: Identifiable, Codable, Hashable {
    var id: UUID
    var title: String
    var projectID: UUID
    var kind: NodeKind
    var status: NodeStatus
    var start: Date
    var end: Date
    /// 是否精确到时分（如开庭时间 09:30）；false 表示按自然日处理。
    var includesTime: Bool
    /// 截止性质：计划时间 / 法定死线。
    var deadlineKind: DeadlineKind
    /// 子任务或条件分支指向父节点 id；nil 表示顶层节点。
    var parentID: UUID?
    /// 工作范围/庭审要点摘要。
    var scopeSummary: String?
    /// 节点内嵌核对清单。
    var checklist: [ChecklistItem]
    /// 相对截止时间的多级提醒规则。
    var reminders: [ReminderRule]
    /// 原地引用的卷宗文档（macOS Bookmark）。
    var attachments: [DocumentAttachment]
    /// 文档外链（WPS 金山文档等云文档分享链接，链接式接入）。旧数据无此字段，解码为空数组。
    var documentLinks: [DocumentLink]
    /// 已同步到系统日历「Netlas」的事件标识（EKEvent.eventIdentifier）；未同步为 nil。
    /// 旧数据无此字段，解码为 nil。
    var calendarEventIdentifier: String?
    /// 预留/扩展字段
    var notes: String?
    var tags: [String]?
    var progress: Double?
    /// 未来行业模板可附加的结构化扩展字段，不改变核心 schema。
    var customFields: [String: String]?

    init(
        id: UUID = UUID(),
        title: String,
        projectID: UUID,
        kind: NodeKind,
        status: NodeStatus,
        start: Date,
        end: Date,
        includesTime: Bool = true,
        deadlineKind: DeadlineKind = .planned,
        parentID: UUID? = nil,
        scopeSummary: String? = nil,
        checklist: [ChecklistItem] = [],
        reminders: [ReminderRule] = [],
        attachments: [DocumentAttachment] = [],
        documentLinks: [DocumentLink] = [],
        calendarEventIdentifier: String? = nil,
        notes: String? = nil,
        tags: [String]? = nil,
        progress: Double? = nil,
        customFields: [String: String]? = nil
    ) {
        self.id = id
        self.title = title
        self.projectID = projectID
        self.kind = kind
        self.status = status
        self.start = start
        self.end = end
        self.includesTime = includesTime
        self.deadlineKind = deadlineKind
        self.parentID = parentID
        self.scopeSummary = scopeSummary
        self.checklist = checklist
        self.reminders = reminders
        self.attachments = attachments
        self.documentLinks = documentLinks
        self.calendarEventIdentifier = calendarEventIdentifier
        self.notes = notes
        self.tags = tags
        self.progress = progress
        self.customFields = customFields
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, projectID, kind, status, start, end
        case includesTime, deadlineKind, parentID, scopeSummary
        case checklist, reminders, attachments, documentLinks, calendarEventIdentifier, notes, tags, progress, customFields
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.title = try container.decode(String.self, forKey: .title)
        self.projectID = try container.decode(UUID.self, forKey: .projectID)
        self.kind = container.decodeEnumOrDefault(NodeKind.self, forKey: .kind, default: .task)
        self.status = container.decodeEnumOrDefault(NodeStatus.self, forKey: .status, default: .notStarted)
        self.start = try container.decode(Date.self, forKey: .start)
        self.end = try container.decode(Date.self, forKey: .end)
        self.includesTime = try container.decodeIfPresent(Bool.self, forKey: .includesTime) ?? false
        self.deadlineKind = container.decodeEnumOrDefault(
            DeadlineKind.self,
            forKey: .deadlineKind,
            default: .planned
        )
        self.parentID = try container.decodeIfPresent(UUID.self, forKey: .parentID)
        self.scopeSummary = try container.decodeIfPresent(String.self, forKey: .scopeSummary)
        self.checklist = try container.decodeIfPresent([ChecklistItem].self, forKey: .checklist) ?? []
        self.reminders = try container.decodeIfPresent([ReminderRule].self, forKey: .reminders) ?? []
        self.attachments = try container.decodeIfPresent([DocumentAttachment].self, forKey: .attachments) ?? []
        self.documentLinks = try container.decodeIfPresent([DocumentLink].self, forKey: .documentLinks) ?? []
        self.calendarEventIdentifier = try container.decodeIfPresent(String.self, forKey: .calendarEventIdentifier)
        self.notes = try container.decodeIfPresent(String.self, forKey: .notes)
        self.tags = try container.decodeIfPresent([String].self, forKey: .tags)
        self.progress = try container.decodeIfPresent(Double.self, forKey: .progress)
        self.customFields = try container.decodeIfPresent([String: String].self, forKey: .customFields)
    }

    /// 是否里程碑（单日节点）
    var isMilestone: Bool { kind == .milestone }

    /// 是否子任务
    var isSubtask: Bool { parentID != nil }

    /// 是否条件分支节点
    var isBranch: Bool { kind == .branch }

    /// 清单完成进度
    var checklistProgress: (done: Int, total: Int) {
        (checklist.filter(\.isDone).count, checklist.count)
    }

    /// 是否已逾期。终态（已完成 / 未触发）永不计为逾期。
    func isOverdue(relativeTo now: Date = Date(), calendar: Calendar = .current) -> Bool {
        if status.isTerminal { return false }
        if includesTime {
            return end < now
        }
        return calendar.startOfDay(for: end) < calendar.startOfDay(for: now)
    }

    /// 距离截止日期的天数差（负数表示已逾期，0 表示今天，正数表示剩余天数）。
    func daysUntilDeadline(relativeTo now: Date = Date(), calendar: Calendar = .current) -> Int {
        let startNow = calendar.startOfDay(for: now)
        let startEnd = calendar.startOfDay(for: end)
        return calendar.dateComponents([.day], from: startNow, to: startEnd).day ?? 0
    }

    /// 截止倒计时标签（如「已逾期 2 天」「今日截止」「剩余 3 天」）。
    func deadlineCountdownLabel(relativeTo now: Date = Date(), calendar: Calendar = .current) -> String {
        let days = daysUntilDeadline(relativeTo: now, calendar: calendar)
        if days < 0 {
            return "已逾期 \(-days) 天"
        } else if days == 0 {
            return "今日截止"
        } else {
            return "剩余 \(days) 天"
        }
    }
}
