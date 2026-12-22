import Foundation

/// 行业工作区模板：只改变词汇、提醒与流程蓝图，不改动任何既有业务数据。
enum WorkspaceTemplate: String, Codable, CaseIterable, Identifiable, Sendable {
    case general
    case legal
    case engineering
    case consulting

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "通用项目"
        case .legal: return "法律办案"
        case .engineering: return "研发与产品"
        case .consulting: return "工程与咨询"
        }
    }

    var systemImage: String {
        switch self {
        case .general: return "square.grid.2x2"
        case .legal: return "scale.3d"
        case .engineering: return "hammer"
        case .consulting: return "building.2"
        }
    }

    var subtitle: String {
        switch self {
        case .general: return "适合各类跨团队与多线并行项目"
        case .legal: return "诉讼仲裁期限、保全续封与跨案证据关联"
        case .engineering: return "版本迭代、封版上线与跨服务依赖"
        case .consulting: return "标段节点、验收回款与多项目协同"
        }
    }

    var vocabulary: DomainVocabulary {
        switch self {
        case .general: return .general
        case .legal: return .legal
        case .engineering: return .engineering
        case .consulting: return .consulting
        }
    }
}

/// 单个行业的全部界面词汇与模板。
struct DomainVocabulary {
    let projectNoun: String
    let activeProjectsTitle: String
    let allProjectsTitle: String
    let archivedProjectsTitle: String
    let newProjectTitle: String
    let codeLabel: String
    let codePlaceholder: String
    let stakeholderLabel: String
    let stakeholderPlaceholder: String
    let organizationLabel: String
    let organizationPlaceholder: String
    let hardDeadlineLabel: String
    let plannedDeadlineLabel: String
    let documentCategoryLabels: [DocumentCategory: String]
    let reminderTemplates: [TemplateReminderPreset]
    let workflowBlueprints: [WorkflowBlueprint]

    func documentLabel(for category: DocumentCategory) -> String {
        documentCategoryLabels[category] ?? category.label
    }

    func deadlineLabel(for kind: DeadlineKind) -> String {
        kind == .statutory ? hardDeadlineLabel : plannedDeadlineLabel
    }
}

/// 行业定制的提醒预设。每次应用时生成全新规则 id，避免跨节点复用。
struct TemplateReminderPreset: Identifiable, Equatable, Hashable {
    let id: String
    let label: String
    private let rules: [(schedule: ReminderSchedule, urgency: ReminderUrgency, message: String)]

    static func == (lhs: TemplateReminderPreset, rhs: TemplateReminderPreset) -> Bool {
        lhs.id == rhs.id
            && lhs.label == rhs.label
            && lhs.rules.count == rhs.rules.count
            && zip(lhs.rules, rhs.rules).allSatisfy {
                $0.schedule == $1.schedule && $0.urgency == $1.urgency && $0.message == $1.message
            }
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(label)
        hasher.combine(rules.count)
        for rule in rules {
            hasher.combine(rule.schedule)
            hasher.combine(rule.urgency)
            hasher.combine(rule.message)
        }
    }

    init(
        id: String,
        label: String,
        rules: [(schedule: ReminderSchedule, urgency: ReminderUrgency, message: String)]
    ) {
        self.id = id
        self.label = label
        self.rules = rules
    }

    /// 模板概览小字（如「共 4 条 · 提前 10/5/2/0 天」）；含分钟级等混合节奏时退化为条数说明。
    var summary: String {
        if rules.isEmpty {
            return "不自动附加提醒规则"
        }
        let dayValues = rules.compactMap { rule -> Int? in
            if case .daysBefore(let days, _, _) = rule.schedule { return days }
            return nil
        }
        if !dayValues.isEmpty, dayValues.count == rules.count {
            let joined = dayValues.sorted(by: >).map(String.init).joined(separator: "/")
            return "共 \(rules.count) 条 · 提前 \(joined) 天"
        }
        return "共 \(rules.count) 条阶梯提醒"
    }

    /// 是否含闹钟级强提醒（模板菜单里用橙色图标区分）。
    var containsAlarm: Bool {
        rules.contains { $0.urgency == .alarm }
    }

    func makeRules() -> [ReminderRule] {
        rules.map {
            ReminderRule(
                schedule: $0.schedule,
                urgency: $0.urgency,
                message: $0.message
            )
        }
    }
}

/// 可一键铺开的 starter 工作流。
struct WorkflowBlueprint: Identifiable, Hashable {
    let id: String
    let title: String
    let subtitle: String
    let nodes: [BlueprintNode]
    let links: [BlueprintLink]
}

struct BlueprintNode: Hashable {
    let key: String
    let title: String
    let kind: NodeKind
    let status: NodeStatus
    let startOffsetDays: Int
    let durationDays: Int
    let startHour: Int
    let startMinute: Int
    let includesTime: Bool
    let deadlineKind: DeadlineKind
    let parentKey: String?
    let scopeSummary: String?
    let reminders: [BlueprintReminder]

    init(
        key: String,
        title: String,
        kind: NodeKind,
        status: NodeStatus = .notStarted,
        startOffsetDays: Int,
        durationDays: Int,
        startHour: Int = 9,
        startMinute: Int = 0,
        includesTime: Bool = false,
        deadlineKind: DeadlineKind = .planned,
        parentKey: String? = nil,
        scopeSummary: String? = nil,
        reminders: [BlueprintReminder] = []
    ) {
        self.key = key
        self.title = title
        self.kind = kind
        self.status = status
        self.startOffsetDays = startOffsetDays
        self.durationDays = durationDays
        self.startHour = startHour
        self.startMinute = startMinute
        self.includesTime = includesTime
        self.deadlineKind = deadlineKind
        self.parentKey = parentKey
        self.scopeSummary = scopeSummary
        self.reminders = reminders
    }
}

struct BlueprintReminder: Hashable {
    let schedule: ReminderSchedule
    let urgency: ReminderUrgency
    let message: String

    init(
        daysBefore: Int,
        hour: Int = 9,
        minute: Int = 0,
        urgency: ReminderUrgency = .standard,
        message: String
    ) {
        self.schedule = .daysBefore(days: daysBefore, hour: hour, minute: minute)
        self.urgency = urgency
        self.message = message
    }

    init(
        schedule: ReminderSchedule,
        urgency: ReminderUrgency = .standard,
        message: String
    ) {
        self.schedule = schedule
        self.urgency = urgency
        self.message = message
    }
}

struct BlueprintLink: Hashable {
    let sourceKey: String
    let targetKey: String
    let kind: LinkKind
    let note: String
    let notifyOnSourceDone: Bool

    init(
        sourceKey: String,
        targetKey: String,
        kind: LinkKind = .dependency,
        note: String = "",
        notifyOnSourceDone: Bool = false
    ) {
        self.sourceKey = sourceKey
        self.targetKey = targetKey
        self.kind = kind
        self.note = note
        self.notifyOnSourceDone = notifyOnSourceDone
    }
}

// MARK: - Built-in vocabularies

extension DomainVocabulary {
    static let general = DomainVocabulary(
        projectNoun: "项目",
        activeProjectsTitle: "在办项目",
        allProjectsTitle: "全部进行中项目",
        archivedProjectsTitle: "已归档项目",
        newProjectTitle: "新建项目",
        codeLabel: "项目编号",
        codePlaceholder: "例：PRJ-2026-018",
        stakeholderLabel: "客户或负责方",
        stakeholderPlaceholder: "例：产品委员会 / 华东客户",
        organizationLabel: "合作机构或部门",
        organizationPlaceholder: "例：交付中心 / 战略合作部",
        hardDeadlineLabel: "关键死线",
        plannedDeadlineLabel: "计划时间",
        documentCategoryLabels: [
            .evidence: "资料证据",
            .pleading: "方案文稿",
            .courtOrder: "审批批复",
            .correspondence: "沟通记录",
            .other: "其他参考",
        ],
        reminderTemplates: [
            TemplateReminderPreset(id: "general-checkpoint", label: "关键节点提醒", rules: [
                (.daysBefore(days: 7, hour: 9, minute: 0), .standard, "确认交付范围与责任人"),
                (.daysBefore(days: 3, hour: 9, minute: 0), .standard, "核对关键产出是否齐备"),
                (.daysBefore(days: 1, hour: 9, minute: 0), .alarm, "完成最终确认并同步相关方"),
            ]),
            TemplateReminderPreset(id: "general-acceptance", label: "验收评审", rules: [
                (.daysBefore(days: 5, hour: 9, minute: 0), .standard, "发出验收材料与评审议程"),
                (.allDayMorning, .standard, "验收当天晨间核对材料"),
                (.daysBefore(days: 0, hour: 9, minute: 0), .alarm, "召开验收评审会"),
            ]),
            TemplateReminderPreset(id: "general-weekly", label: "周会跟进", rules: [
                (.daysBefore(days: 3, hour: 9, minute: 0), .standard, "更新本周进度与风险"),
                (.daysBefore(days: 1, hour: 9, minute: 0), .standard, "准备周会材料"),
                (.daysBefore(days: 0, hour: 9, minute: 0), .alarm, "同步阻塞项与下周计划"),
            ]),
            TemplateReminderPreset(id: "general-retro", label: "归档复盘", rules: [
                (.daysBefore(days: 10, hour: 9, minute: 0), .standard, "整理过程资料与决策记录"),
                (.daysBefore(days: 3, hour: 9, minute: 0), .standard, "完成复盘纪要"),
                (.daysBefore(days: 0, hour: 9, minute: 0), .alarm, "归档并关闭项目"),
            ]),
        ],
        workflowBlueprints: [
            WorkflowBlueprint(
                id: "general-delivery",
                title: "标准项目交付流程",
                subtitle: "从立项到结项的 5 个关键阶段",
                nodes: [
                    BlueprintNode(key: "kickoff", title: "立项启动", kind: .phase, startOffsetDays: 0, durationDays: 4, scopeSummary: "明确目标、范围、里程碑与责任人。"),
                    BlueprintNode(key: "design", title: "方案定稿", kind: .task, startOffsetDays: 5, durationDays: 6, scopeSummary: "完成方案评审并锁定交付边界。", reminders: [BlueprintReminder(daysBefore: 2, message: "发出方案评审材料")]),
                    BlueprintNode(key: "execute", title: "核心执行", kind: .phase, startOffsetDays: 12, durationDays: 14, scopeSummary: "按计划推进核心交付物与跨团队协作。"),
                    BlueprintNode(key: "acceptance", title: "验收评审", kind: .milestone, startOffsetDays: 27, durationDays: 0, scopeSummary: "组织验收评审并记录结论。", reminders: [
                        BlueprintReminder(daysBefore: 3, message: "确认验收标准与参会人"),
                        BlueprintReminder(schedule: .allDayMorning, message: "验收当天晨间核对材料"),
                        BlueprintReminder(schedule: .daysBefore(days: 0, hour: 9, minute: 0), urgency: .alarm, message: "验收评审开始"),
                    ]),
                    BlueprintNode(key: "close", title: "结项归档", kind: .task, startOffsetDays: 28, durationDays: 3, scopeSummary: "归档资料、复盘并关闭项目。"),
                ],
                links: [
                    BlueprintLink(sourceKey: "kickoff", targetKey: "design", note: "立项完成后进入方案设计"),
                    BlueprintLink(sourceKey: "design", targetKey: "execute", note: "方案定稿后启动核心执行"),
                    BlueprintLink(sourceKey: "execute", targetKey: "acceptance", note: "核心交付完成后组织验收"),
                    BlueprintLink(sourceKey: "acceptance", targetKey: "close", note: "验收通过后结项归档"),
                ]
            ),
        ]
    )

    static let legal = DomainVocabulary(
        projectNoun: "案件",
        activeProjectsTitle: "在办案件",
        allProjectsTitle: "全部在办案件",
        archivedProjectsTitle: "已归档案件",
        newProjectTitle: "新建案件",
        codeLabel: "案号",
        codePlaceholder: "例：(2026)京0105民初12890号",
        stakeholderLabel: "当事人",
        stakeholderPlaceholder: "例：华盛建工集团",
        organizationLabel: "承办法院与机构",
        organizationPlaceholder: "例：北京市朝阳区人民法院",
        hardDeadlineLabel: "法定死线",
        plannedDeadlineLabel: "计划时间",
        documentCategoryLabels: [
            .evidence: "证据材料",
            .pleading: "法律文书",
            .courtOrder: "法院裁定",
            .correspondence: "往来函件",
            .other: "其他参考",
        ],
        reminderTemplates: [
            TemplateReminderPreset(id: "legal-appeal", label: "上诉期（15天）", rules: [
                (.daysBefore(days: 10, hour: 9, minute: 0), .standard, "确认当事人是否上诉"),
                (.daysBefore(days: 5, hour: 9, minute: 0), .standard, "完成上诉状初稿"),
                (.daysBefore(days: 2, hour: 9, minute: 0), .standard, "核对签章寄出"),
                (.daysBefore(days: 0, hour: 9, minute: 0), .alarm, "法定上诉期截止"),
            ]),
            TemplateReminderPreset(id: "legal-preservation", label: "财产保全续封", rules: [
                (.daysBefore(days: 45, hour: 9, minute: 0), .standard, "评估续保与保函"),
                (.daysBefore(days: 30, hour: 9, minute: 0), .alarm, "到达续封申请红线"),
                (.daysBefore(days: 7, hour: 9, minute: 0), .standard, "复核法院办理回执"),
            ]),
            TemplateReminderPreset(id: "legal-hearing", label: "开庭准备", rules: [
                (.daysBefore(days: 7, hour: 9, minute: 0), .standard, "核对证据与当事人辅导"),
                (.daysBefore(days: 1, hour: 9, minute: 0), .standard, "检查出庭原件与律所公函"),
                (.minutesBefore(minutes: 120), .standard, "开庭前2小时核对材料并出发"),
                (.minutesBefore(minutes: 30), .alarm, "开庭前30分钟到庭候审"),
            ]),
            TemplateReminderPreset(id: "legal-evidence", label: "举证期限", rules: [
                (.daysBefore(days: 7, hour: 9, minute: 0), .standard, "催收当事人原始凭证"),
                (.daysBefore(days: 3, hour: 9, minute: 0), .standard, "整理装订证据目录"),
                (.daysBefore(days: 1, hour: 9, minute: 0), .alarm, "提交法院并留存签收单"),
            ]),
        ],
        workflowBlueprints: [
            WorkflowBlueprint(
                id: "legal-civil-first-instance",
                title: "民事一审标准流程",
                subtitle: "保全立案到判决后的胜诉执行 / 提起上诉双分支",
                nodes: [
                    BlueprintNode(key: "filing", title: "诉前保全与立案", kind: .phase, startOffsetDays: 0, durationDays: 6, deadlineKind: .planned, scopeSummary: "完成保全申请、担保与正式立案。"),
                    BlueprintNode(key: "evidence", title: "一审举证期限", kind: .task, startOffsetDays: 7, durationDays: 8, deadlineKind: .statutory, scopeSummary: "整理并提交全部证据材料与证据目录。", reminders: [BlueprintReminder(daysBefore: 7, message: "催收原始凭证"), BlueprintReminder(daysBefore: 3, message: "装订证据目录"), BlueprintReminder(daysBefore: 1, message: "提交法院并留存签收单")]),
                    BlueprintNode(key: "hearing", title: "一审开庭", kind: .milestone, startOffsetDays: 16, durationDays: 0, startHour: 9, startMinute: 30, includesTime: true, deadlineKind: .statutory, scopeSummary: "出庭应诉，完成举证质证与法庭辩论。", reminders: [BlueprintReminder(daysBefore: 7, message: "核对证据与当事人辅导"), BlueprintReminder(daysBefore: 1, message: "检查出庭材料"), BlueprintReminder(daysBefore: 0, hour: 8, message: "复核材料并出发")]),
                    BlueprintNode(key: "judgment", title: "收到一审判决书", kind: .milestone, startOffsetDays: 29, durationDays: 0, deadlineKind: .planned, scopeSummary: "签收判决书并起算上诉期。"),
                    BlueprintNode(key: "execute", title: "分支A · 胜诉执行", kind: .branch, startOffsetDays: 30, durationDays: 17, deadlineKind: .statutory, parentKey: "judgment", scopeSummary: "判决生效后申请强制执行。"),
                    BlueprintNode(key: "appeal", title: "分支B · 提起上诉", kind: .branch, startOffsetDays: 30, durationDays: 14, deadlineKind: .statutory, parentKey: "judgment", scopeSummary: "在法定上诉期内递交上诉状。", reminders: [BlueprintReminder(daysBefore: 10, message: "确认当事人是否上诉"), BlueprintReminder(daysBefore: 5, message: "完成上诉状初稿"), BlueprintReminder(daysBefore: 0, message: "法定上诉期截止")]),
                ],
                links: [
                    BlueprintLink(sourceKey: "filing", targetKey: "evidence", note: "立案后进入举证期"),
                    BlueprintLink(sourceKey: "evidence", targetKey: "hearing", note: "举证期满后开庭"),
                    BlueprintLink(sourceKey: "hearing", targetKey: "judgment", note: "庭审后等待判决"),
                    BlueprintLink(sourceKey: "judgment", targetKey: "execute", note: "胜诉且生效后执行"),
                    BlueprintLink(sourceKey: "judgment", targetKey: "appeal", note: "不服判决则上诉"),
                ]
            ),
            WorkflowBlueprint(
                id: "legal-due-diligence",
                title: "非诉专项尽调流程",
                subtitle: "从委托立项到报告交付的 4 个阶段",
                nodes: [
                    BlueprintNode(key: "engagement", title: "委托立项", kind: .phase, startOffsetDays: 0, durationDays: 3, scopeSummary: "确认尽调范围、授权与交付标准。"),
                    BlueprintNode(key: "collection", title: "资料清单与访谈", kind: .task, startOffsetDays: 4, durationDays: 8, scopeSummary: "发出资料清单并完成关键人员访谈。"),
                    BlueprintNode(key: "draft", title: "尽调报告初稿", kind: .task, startOffsetDays: 12, durationDays: 6, deadlineKind: .statutory, scopeSummary: "形成事实梳理、风险清单与结论初稿。"),
                    BlueprintNode(key: "delivery", title: "复核交付", kind: .milestone, startOffsetDays: 18, durationDays: 0, scopeSummary: "合伙人复核并正式交付报告。"),
                ],
                links: [
                    BlueprintLink(sourceKey: "engagement", targetKey: "collection", note: "立项后启动资料收集"),
                    BlueprintLink(sourceKey: "collection", targetKey: "draft", note: "资料齐备后撰写初稿"),
                    BlueprintLink(sourceKey: "draft", targetKey: "delivery", note: "初稿复核后交付"),
                ]
            ),
        ]
    )

    static let engineering = DomainVocabulary(
        projectNoun: "项目",
        activeProjectsTitle: "进行中项目",
        allProjectsTitle: "全部研发项目",
        archivedProjectsTitle: "已归档项目",
        newProjectTitle: "新建项目",
        codeLabel: "迭代代号",
        codePlaceholder: "例：R26.12 / v3.4",
        stakeholderLabel: "业务方",
        stakeholderPlaceholder: "例：增长团队 / 企业客户",
        organizationLabel: "研发团队",
        organizationPlaceholder: "例：平台研发组 / 基础架构组",
        hardDeadlineLabel: "发布红线",
        plannedDeadlineLabel: "排期时间",
        documentCategoryLabels: [
            .evidence: "需求设计",
            .pleading: "技术方案",
            .courtOrder: "测试报告",
            .correspondence: "上线复盘",
            .other: "其他参考",
        ],
        reminderTemplates: [
            TemplateReminderPreset(id: "eng-code-freeze", label: "版本封版", rules: [
                (.daysBefore(days: 7, hour: 9, minute: 0), .standard, "确认封版范围与风险"),
                (.daysBefore(days: 3, hour: 9, minute: 0), .standard, "冻结非必要变更"),
                (.daysBefore(days: 1, hour: 9, minute: 0), .alarm, "完成封版检查清单"),
            ]),
            TemplateReminderPreset(id: "eng-qa", label: "提测回归", rules: [
                (.daysBefore(days: 5, hour: 9, minute: 0), .standard, "提测材料与环境就绪"),
                (.daysBefore(days: 2, hour: 9, minute: 0), .standard, "完成核心回归"),
                (.daysBefore(days: 1, hour: 9, minute: 0), .alarm, "清理阻断缺陷"),
            ]),
            TemplateReminderPreset(id: "eng-canary", label: "灰度观察", rules: [
                (.daysBefore(days: 3, hour: 9, minute: 0), .standard, "确认灰度指标与回滚预案"),
                (.daysBefore(days: 1, hour: 9, minute: 0), .standard, "检查灰度数据"),
                (.daysBefore(days: 0, hour: 9, minute: 0), .alarm, "决定扩量或回滚"),
            ]),
            TemplateReminderPreset(id: "eng-launch", label: "上线复盘", rules: [
                (.daysBefore(days: 2, hour: 9, minute: 0), .standard, "准备上线公告与值班表"),
                (.daysBefore(days: 0, hour: 9, minute: 0), .alarm, "执行上线并监控"),
            ]),
        ],
        workflowBlueprints: [
            WorkflowBlueprint(
                id: "eng-release",
                title: "版本迭代发布流程",
                subtitle: "需求到上线的 5 个关键关卡",
                nodes: [
                    BlueprintNode(key: "review", title: "需求评审", kind: .phase, startOffsetDays: 0, durationDays: 3, scopeSummary: "锁定需求范围、验收标准与排期。"),
                    BlueprintNode(key: "dev", title: "开发联调", kind: .task, startOffsetDays: 4, durationDays: 8, scopeSummary: "完成开发、自测与跨服务联调。"),
                    BlueprintNode(key: "qa", title: "提测与回归", kind: .task, startOffsetDays: 12, durationDays: 5, deadlineKind: .statutory, scopeSummary: "完成功能测试、回归与缺陷清理。", reminders: [
                        BlueprintReminder(daysBefore: 3, message: "确认提测材料"),
                        BlueprintReminder(daysBefore: 1, message: "清理阻断缺陷"),
                        BlueprintReminder(schedule: .minutesBefore(minutes: 30), urgency: .alarm, message: "提测窗口关闭前30分钟"),
                    ]),
                    BlueprintNode(key: "canary", title: "灰度发布", kind: .milestone, startOffsetDays: 17, durationDays: 0, scopeSummary: "按比例灰度并观察核心指标。"),
                    BlueprintNode(key: "launch", title: "正式上线", kind: .milestone, startOffsetDays: 20, durationDays: 0, deadlineKind: .statutory, scopeSummary: "全量发布并完成上线复盘。", reminders: [BlueprintReminder(schedule: .allDayMorning, message: "上线当天晨间检查发布清单")]),
                ],
                links: [
                    BlueprintLink(sourceKey: "review", targetKey: "dev", note: "评审通过后进入开发"),
                    BlueprintLink(sourceKey: "dev", targetKey: "qa", note: "开发完成后提测"),
                    BlueprintLink(sourceKey: "qa", targetKey: "canary", note: "回归通过后灰度"),
                    BlueprintLink(sourceKey: "canary", targetKey: "launch", note: "灰度稳定后全量上线"),
                ]
            ),
        ]
    )

    static let consulting = DomainVocabulary(
        projectNoun: "项目",
        activeProjectsTitle: "在建项目",
        allProjectsTitle: "全部在建项目",
        archivedProjectsTitle: "已结项目",
        newProjectTitle: "新建项目",
        codeLabel: "合同编号",
        codePlaceholder: "例：HT-2026-EC-042",
        stakeholderLabel: "甲方单位",
        stakeholderPlaceholder: "例：城投集团 / 开发区管委会",
        organizationLabel: "监理或协作方",
        organizationPlaceholder: "例：华建监理 / 设计联合体",
        hardDeadlineLabel: "验收死线",
        plannedDeadlineLabel: "计划工期",
        documentCategoryLabels: [
            .evidence: "图纸方案",
            .pleading: "验收单据",
            .courtOrder: "合同签证",
            .correspondence: "往来函件",
            .other: "其他参考",
        ],
        reminderTemplates: [
            TemplateReminderPreset(id: "consult-review", label: "报审截止", rules: [
                (.daysBefore(days: 7, hour: 9, minute: 0), .standard, "确认报审资料完整"),
                (.daysBefore(days: 3, hour: 9, minute: 0), .standard, "提交报审并跟踪受理"),
                (.daysBefore(days: 1, hour: 9, minute: 0), .alarm, "补齐补正材料"),
            ]),
            TemplateReminderPreset(id: "consult-acceptance", label: "验收节点", rules: [
                (.daysBefore(days: 5, hour: 9, minute: 0), .standard, "发出验收通知与清单"),
                (.daysBefore(days: 2, hour: 9, minute: 0), .standard, "完成现场预检"),
                (.daysBefore(days: 0, hour: 9, minute: 0), .alarm, "组织正式验收"),
            ]),
            TemplateReminderPreset(id: "consult-settlement", label: "结算回款", rules: [
                (.daysBefore(days: 15, hour: 9, minute: 0), .standard, "提交结算资料"),
                (.daysBefore(days: 7, hour: 9, minute: 0), .standard, "跟踪审核进度"),
                (.daysBefore(days: 3, hour: 9, minute: 0), .alarm, "确认回款到账"),
            ]),
            TemplateReminderPreset(id: "consult-warranty", label: "质保到期", rules: [
                (.daysBefore(days: 30, hour: 9, minute: 0), .standard, "评估质保责任与尾款"),
                (.daysBefore(days: 7, hour: 9, minute: 0), .standard, "准备质保期满确认"),
                (.daysBefore(days: 0, hour: 9, minute: 0), .alarm, "完成质保移交"),
            ]),
        ],
        workflowBlueprints: [
            WorkflowBlueprint(
                id: "consult-staged-delivery",
                title: "工程或咨询分阶段交付",
                subtitle: "签约到质保回款的 5 个阶段",
                nodes: [
                    BlueprintNode(key: "contract", title: "合同签约", kind: .phase, startOffsetDays: 0, durationDays: 3, scopeSummary: "确认合同范围、付款节点与交付标准。"),
                    BlueprintNode(key: "submission", title: "方案报审", kind: .task, startOffsetDays: 4, durationDays: 7, deadlineKind: .statutory, scopeSummary: "完成方案编制并提交报审。", reminders: [
                        BlueprintReminder(daysBefore: 3, message: "确认报审资料完整"),
                        BlueprintReminder(schedule: .allDayMorning, message: "报审截止当天晨间核对签章"),
                    ]),
                    BlueprintNode(key: "acceptance", title: "阶段验收", kind: .milestone, startOffsetDays: 12, durationDays: 0, deadlineKind: .statutory, scopeSummary: "组织阶段验收并取得签认单。"),
                    BlueprintNode(key: "settlement", title: "竣工结算", kind: .task, startOffsetDays: 13, durationDays: 10, scopeSummary: "提交结算资料并完成审核。"),
                    BlueprintNode(key: "warranty", title: "质保回款提醒", kind: .milestone, startOffsetDays: 30, durationDays: 0, deadlineKind: .statutory, scopeSummary: "跟踪质保期满与尾款回收。", reminders: [
                        BlueprintReminder(daysBefore: 7, message: "准备质保期满确认"),
                        BlueprintReminder(daysBefore: 0, urgency: .alarm, message: "完成质保移交"),
                    ]),
                ],
                links: [
                    BlueprintLink(sourceKey: "contract", targetKey: "submission", note: "签约后启动方案报审"),
                    BlueprintLink(sourceKey: "submission", targetKey: "acceptance", note: "报审通过后组织验收"),
                    BlueprintLink(sourceKey: "acceptance", targetKey: "settlement", note: "验收签认后进入结算"),
                    BlueprintLink(sourceKey: "settlement", targetKey: "warranty", note: "结算完成后跟踪质保回款"),
                ]
            ),
        ]
    )
}
