import Foundation

/// 时间轴上的一个节点。纯数据结构，不依赖 UI。
/// 依赖与跨案关联从 v2 起统一存于 `AppData.links`（单一事实源）。
struct Node: Identifiable, Codable, Hashable, Sendable {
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
    /// 所属审级 / 程序记录 id（v4 起，指向所属 Project.proceedings 中的一项）。
    var proceedingID: UUID?
    /// 节点涉及款项金额（如分期履行金额）；非负有限数。
    var amount: Double?
    /// 款项收付方向（应收 / 应付）。
    var paymentDirection: PaymentDirection?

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
        customFields: [String: String]? = nil,
        proceedingID: UUID? = nil,
        amount: Double? = nil,
        paymentDirection: PaymentDirection? = nil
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
        self.proceedingID = proceedingID
        self.amount = amount
        self.paymentDirection = paymentDirection
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, projectID, kind, status, start, end
        case includesTime, deadlineKind, parentID, scopeSummary
        case checklist, reminders, attachments, documentLinks, calendarEventIdentifier, notes, tags, progress, customFields
        case proceedingID, amount, paymentDirection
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
        self.proceedingID = try container.decodeIfPresent(UUID.self, forKey: .proceedingID)
        self.amount = try container.decodeIfPresent(Double.self, forKey: .amount)
        self.paymentDirection = container.decodeOptionalEnum(PaymentDirection.self, forKey: .paymentDirection)
    }

    /// 是否里程碑（单日节点）
    var isMilestone: Bool { kind == .milestone }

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

    /// 悬停提示文案（甘特条形与网络图卡片共用）。
    func tooltipText(now: Date, vocabulary: DomainVocabulary? = nil) -> String {
        let deadlineLabel = vocabulary?.deadlineLabel(for: deadlineKind)
            ?? (deadlineKind == .statutory ? "法定死线" : "计划时间")
        var statusLine = "\(status.label) · \(kind.label)"
        if !status.isTerminal { statusLine += " · \(deadlineCountdownLabel(relativeTo: now))" }
        var lines = [title, "\(DateFormats.nodeRange(self)) · \(deadlineLabel)", statusLine]
        if let scope = scopeSummary, !scope.isEmpty { lines.append(scope) }
        return lines.joined(separator: "\n")
    }
}

/// 同项目父优先 DFS 排序（纯下标实现，甘特、网络图与列表共用，零 Node 复制且含防环兜底）。
enum NodeHierarchyOrdering {
    static func buildSameProjectChildren(
        nodes: [Node],
        indexByID: [UUID: Int]
    ) -> (childrenByIndex: [[Int]], hasAnyChildren: Bool) {
        var children = [[Int]](repeating: [], count: nodes.count)
        var hasAny = false
        for idx in 0..<nodes.count {
            if let parentID = nodes[idx].parentID,
               let parentIdx = indexByID[parentID],
               nodes[parentIdx].projectID == nodes[idx].projectID {
                children[parentIdx].append(idx)
                hasAny = true
            }
        }
        return (children, hasAny)
    }

    static func forEachParentFirst(
        in groupIndices: [Int],
        projectID: UUID,
        nodes: [Node],
        indexByID: [UUID: Int],
        childrenByIndex: [[Int]],
        visited: inout [Bool],
        comesBefore: (Int, Int) -> Bool,
        visit: (Int, Int) -> Void
    ) {
        var roots: [Int] = []
        roots.reserveCapacity(groupIndices.count)
        for idx in groupIndices {
            if let parentID = nodes[idx].parentID,
               let parentIdx = indexByID[parentID],
               nodes[parentIdx].projectID == projectID { continue }
            roots.append(idx)
        }
        if roots.count > 1 { roots.sort(by: comesBefore) }
        var emitted = 0
        func dfs(_ idx: Int, depth: Int) {
            let canon = indexByID[nodes[idx].id] ?? idx
            guard !visited[canon] else { return }
            visited[canon] = true
            emitted += 1
            visit(idx, depth)
            var children = childrenByIndex[canon]
            guard !children.isEmpty else { return }
            if children.count > 1 { children.sort(by: comesBefore) }
            for childIdx in children { dfs(childIdx, depth: depth + 1) }
        }
        for rootIdx in roots { dfs(rootIdx, depth: 0) }
        if emitted < groupIndices.count {
            for idx in groupIndices.sorted(by: comesBefore) { dfs(idx, depth: 0) }
        }
    }

    static func orderedParentFirst(_ nodes: [Node], comesBefore: (Node, Node) -> Bool) -> [Node] {
        guard nodes.count > 1 else { return nodes }
        var indexByID: [UUID: Int] = [:]
        indexByID.reserveCapacity(nodes.count)
        for idx in 0..<nodes.count where indexByID[nodes[idx].id] == nil {
            indexByID[nodes[idx].id] = idx
        }
        let (children, _) = buildSameProjectChildren(nodes: nodes, indexByID: indexByID)
        var visited = [Bool](repeating: false, count: nodes.count)
        var result: [Node] = []
        result.reserveCapacity(nodes.count)
        forEachParentFirst(
            in: Array(0..<nodes.count),
            projectID: nodes[0].projectID,
            nodes: nodes,
            indexByID: indexByID,
            childrenByIndex: children,
            visited: &visited,
            comesBefore: { comesBefore(nodes[$0], nodes[$1]) },
            visit: { idx, _ in result.append(nodes[idx]) }
        )
        return result
    }
}
