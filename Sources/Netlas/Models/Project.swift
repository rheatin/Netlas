import Foundation
import SwiftUI

/// 项目配色：存枚举 rawValue，视图层再映射到 SwiftUI Color。
/// `.custom` 的具体色值单独存放在 `Project.customColorHex`。
enum ProjectColor: String, Codable, CaseIterable, Identifiable, Sendable {
    case blue
    case purple
    case green
    case orange
    case pink
    case teal
    case custom

    var id: String { rawValue }

    var label: String {
        switch self {
        case .blue: return "蓝色"
        case .purple: return "紫色"
        case .green: return "绿色"
        case .orange: return "橙色"
        case .pink: return "粉色"
        case .teal: return "青色"
        case .custom: return "自定义"
        }
    }

    /// 编辑器预设行展示的固定颜色（`.custom` 一格单独渲染为色轮入口）。
    static var presets: [ProjectColor] {
        [.blue, .purple, .green, .orange, .pink, .teal]
    }
}

extension ProjectColor {
    var color: Color {
        switch self {
        case .blue: return .blue
        case .purple: return .purple
        case .green: return .green
        case .orange: return .orange
        case .pink: return .pink
        case .teal: return .teal
        case .custom: return .gray // 占位回退：真实颜色走 resolvedColor(customHex:)
        }
    }

    /// 解析最终显示颜色：`.custom` 时取项目保存的十六进制色，缺失/非法时回退中性灰。
    func resolvedColor(customHex: String?) -> Color {
        guard self == .custom else { return color }
        if let hex = customHex, let rgb = RGBHex.components(from: hex) {
            return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
        }
        return .gray
    }
}

/// `#RRGGBB` 十六进制颜色与 RGB 分量互转（纯函数，模型层与单测共用）。
enum RGBHex {
    static func components(from hex: String) -> (red: Double, green: Double, blue: Double)? {
        var text = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        return (
            red: Double((value >> 16) & 0xFF) / 255.0,
            green: Double((value >> 8) & 0xFF) / 255.0,
            blue: Double(value & 0xFF) / 255.0
        )
    }

    static func string(red: Double, green: Double, blue: Double) -> String {
        func byte(_ component: Double) -> Int {
            Int((min(max(component, 0), 1) * 255).rounded())
        }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }
}

/// 当事人诉讼地位（法律模板）：单选，与归属正交。
/// 第三人暂不区分有无独立请求权，保持单项，避免过度建模。
enum PartyRole: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case plaintiff
    case defendant
    case thirdParty
    case applicant
    case respondent
    case appellant
    case appellee
    case enforcementApplicant
    case enforcementDebtor

    var id: String { rawValue }

    var label: String {
        switch self {
        case .plaintiff: return "原告"
        case .defendant: return "被告"
        case .thirdParty: return "第三人"
        case .applicant: return "申请人"
        case .respondent: return "被申请人"
        case .appellant: return "上诉人"
        case .appellee: return "被上诉人"
        case .enforcementApplicant: return "申请执行人"
        case .enforcementDebtor: return "被执行人"
        }
    }
}

/// 当事人归属（办案视角的站队标记）：与诉讼地位正交——原告可能是我方，也可能是对方。
enum PartySide: String, Codable, CaseIterable, Identifiable, Sendable {
    case ours
    case opposing
    case other

    var id: String { rawValue }

    var label: String {
        switch self {
        case .ours: return "我方"
        case .opposing: return "对方"
        case .other: return "其他"
        }
    }
}

/// 项目 / 案件：一条时间轴泳道对应一个项目/案件。
struct Project: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var color: ProjectColor
    /// `color == .custom` 时的自选色（`#RRGGBB`）；旧数据无此字段，解码为 nil。
    var customColorHex: String?
    var caseNumber: String?
    var clientName: String?
    /// 当事人的诉讼地位（原告/被告/…）；旧数据无此字段，解码为 nil（未定）。
    var partyRole: PartyRole?
    /// 当事人的归属（我方/对方/其他）；旧数据无此字段，解码为 nil（未定）。
    var partySide: PartySide?
    /// 当事人引用列表（指向全局人员库 Person）。clientName/partyRole/partySide 为
    /// 旧版单当事人字段，仅作解码输入：AppData 解码时迁移为 Person + 引用并清空。
    var parties: [PartyReference]
    var court: String?
    var isArchived: Bool {
        didSet {
            if isArchived {
                if caseStatus != .closed { caseStatus = .closed }
            } else if caseStatus == .closed {
                caseStatus = .active
            }
        }
    }
    /// 绑定的本地案件卷宗文件夹路径。
    var folderPath: String?
    /// 案件卷宗文件夹的 macOS Bookmark。
    var folderBookmarkData: Data?
    /// 未来行业模板可附加的结构化扩展字段，不改变核心 schema。
    var customFields: [String: String]?
    /// 档案号（v4 一等字段，全局唯一，如 `202612001`）。
    var archiveNumber: String?
    /// 案件生命周期三态（在办 / 履行监控中 / 已结归档）；与 `isArchived` 保持严格同步。
    var caseStatus: CaseLifecycleStatus {
        didSet {
            let archived = caseStatus.isArchivedEquivalent
            if isArchived != archived { isArchived = archived }
        }
    }
    /// 所属工程 / 业务项目（用于跨案聚合与筛选）。
    var businessProject: String?
    /// 案由。
    var causeOfAction: String?
    /// 事由 / 案情概要。
    var caseSummary: String?
    /// 登记单位 / 归属分公司（已剥离注销标记）。
    var registrationUnit: String?
    /// 登记单位是否已注销。
    var registrationUnitClosed: Bool
    /// 登记日期。
    var registrationDate: Date?
    /// 风险亮点 / 重点提醒标签。
    var riskHighlights: [String]
    /// 补充备注。
    var extraNote: String?
    /// 多审级 / 程序历程列表（按时间推进顺序）。
    var proceedings: [CaseProceeding]
    /// 当前生效审级 id（指向 `proceedings` 中的某一项）。
    var currentProceedingID: UUID?
    /// 案件标的与财务概要。
    var financials: CaseFinancials?
    /// 经办人员引用（我方代理律师 / 对方代理律师 / 内部项目联系人）。
    var handlers: [CaseHandlerReference]
    /// 案件关联的结构化财务票据（发票 / 收据 / 银行回单 / 诉讼费票据等）。
    var vouchers: [FinancialVoucher]

    init(
        id: UUID = UUID(),
        name: String,
        color: ProjectColor,
        customColorHex: String? = nil,
        caseNumber: String? = nil,
        clientName: String? = nil,
        partyRole: PartyRole? = nil,
        partySide: PartySide? = nil,
        parties: [PartyReference] = [],
        court: String? = nil,
        isArchived: Bool = false,
        folderPath: String? = nil,
        folderBookmarkData: Data? = nil,
        customFields: [String: String]? = nil,
        archiveNumber: String? = nil,
        caseStatus: CaseLifecycleStatus? = nil,
        businessProject: String? = nil,
        causeOfAction: String? = nil,
        caseSummary: String? = nil,
        registrationUnit: String? = nil,
        registrationUnitClosed: Bool = false,
        registrationDate: Date? = nil,
        riskHighlights: [String] = [],
        extraNote: String? = nil,
        proceedings: [CaseProceeding] = [],
        currentProceedingID: UUID? = nil,
        financials: CaseFinancials? = nil,
        handlers: [CaseHandlerReference] = [],
        vouchers: [FinancialVoucher] = []
    ) {
        let resolvedStatus = caseStatus ?? (isArchived ? .closed : .active)
        self.id = id
        self.name = name
        self.color = color
        self.customColorHex = customColorHex
        self.caseNumber = caseNumber
        self.clientName = clientName
        self.partyRole = partyRole
        self.partySide = partySide
        self.parties = parties
        self.court = court
        self.isArchived = resolvedStatus.isArchivedEquivalent
        self.folderPath = folderPath
        self.folderBookmarkData = folderBookmarkData
        self.customFields = customFields
        self.archiveNumber = archiveNumber
        self.caseStatus = resolvedStatus
        self.businessProject = businessProject
        self.causeOfAction = causeOfAction
        self.caseSummary = caseSummary
        self.registrationUnit = registrationUnit
        self.registrationUnitClosed = registrationUnitClosed
        self.registrationDate = registrationDate
        self.riskHighlights = riskHighlights
        self.extraNote = extraNote
        self.proceedings = proceedings
        self.currentProceedingID = currentProceedingID ?? proceedings.last?.id
        self.financials = financials
        self.handlers = handlers
        self.vouchers = vouchers
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, color, customColorHex, caseNumber, clientName, partyRole, partySide, parties, court, isArchived
        case folderPath, folderBookmarkData, customFields
        case archiveNumber, caseStatus, businessProject, causeOfAction, caseSummary
        case registrationUnit, registrationUnitClosed, registrationDate
        case riskHighlights, extraNote, proceedings, currentProceedingID, financials, handlers, vouchers
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.color = container.decodeEnumOrDefault(ProjectColor.self, forKey: .color, default: .blue)
        self.customColorHex = try container.decodeIfPresent(String.self, forKey: .customColorHex)
        self.caseNumber = try container.decodeIfPresent(String.self, forKey: .caseNumber)
        self.clientName = try container.decodeIfPresent(String.self, forKey: .clientName)
        // 诉讼地位/归属：缺字段或未知 raw 值（新版本数据/手改 JSON）一律容错为 nil（未定），不整档拒读。
        self.partyRole = container.decodeOptionalEnum(PartyRole.self, forKey: .partyRole)
        self.partySide = container.decodeOptionalEnum(PartySide.self, forKey: .partySide)
        self.parties = try container.decodeIfPresent([PartyReference].self, forKey: .parties) ?? []
        self.court = try container.decodeIfPresent(String.self, forKey: .court)
        let decodedArchived = try container.decodeIfPresent(Bool.self, forKey: .isArchived) ?? false
        if let decodedStatus = container.decodeOptionalEnum(CaseLifecycleStatus.self, forKey: .caseStatus) {
            self.caseStatus = decodedStatus
            self.isArchived = decodedStatus.isArchivedEquivalent
        } else {
            self.isArchived = decodedArchived
            self.caseStatus = decodedArchived ? .closed : .active
        }
        self.folderPath = try container.decodeIfPresent(String.self, forKey: .folderPath)
        self.folderBookmarkData = try container.decodeIfPresent(Data.self, forKey: .folderBookmarkData)
        self.customFields = try container.decodeIfPresent([String: String].self, forKey: .customFields)
        self.archiveNumber = try container.decodeIfPresent(String.self, forKey: .archiveNumber)
        self.businessProject = try container.decodeIfPresent(String.self, forKey: .businessProject)
        self.causeOfAction = try container.decodeIfPresent(String.self, forKey: .causeOfAction)
        self.caseSummary = try container.decodeIfPresent(String.self, forKey: .caseSummary)
        self.registrationUnit = try container.decodeIfPresent(String.self, forKey: .registrationUnit)
        self.registrationUnitClosed = try container.decodeIfPresent(Bool.self, forKey: .registrationUnitClosed) ?? false
        self.registrationDate = try container.decodeIfPresent(Date.self, forKey: .registrationDate)
        self.riskHighlights = try container.decodeIfPresent([String].self, forKey: .riskHighlights) ?? []
        self.extraNote = try container.decodeIfPresent(String.self, forKey: .extraNote)
        self.proceedings = try container.decodeIfPresent([CaseProceeding].self, forKey: .proceedings) ?? []
        self.currentProceedingID = try container.decodeIfPresent(UUID.self, forKey: .currentProceedingID)
        self.financials = try container.decodeIfPresent(CaseFinancials.self, forKey: .financials)
        self.handlers = try container.decodeIfPresent([CaseHandlerReference].self, forKey: .handlers) ?? []
        self.vouchers = try container.decodeIfPresent([FinancialVoucher].self, forKey: .vouchers) ?? []
    }
}

extension Project {
    /// 计入已履行金额的财务票据总额（仅汇总 `countsTowardFulfilled` 且金额非负有限的票据）。
    var fulfilledVoucherSum: Double {
        vouchers.reduce(0) { sum, voucher in
            guard voucher.countsTowardFulfilled, voucher.amount.isFinite, voucher.amount >= 0 else {
                return sum
            }
            return sum + voucher.amount
        }
    }

    /// 视图层统一入口：预设色或自定义色的最终显示颜色。
    var displayColor: Color { color.resolvedColor(customHex: customColorHex) }

    /// 当前生效审级：优先匹配 `currentProceedingID`，缺失时回退最新一条审级记录。
    var currentProceeding: CaseProceeding? {
        if let currentProceedingID,
           let matched = proceedings.first(where: { $0.id == currentProceedingID }) {
            return matched
        }
        return proceedings.last
    }

    /// 生效案号：优先当前审级案号，再回退最近非空审级案号，最后回退顶层 `caseNumber`。
    var effectiveCaseNumber: String? {
        currentProceeding?.caseNumber.trimmedNonEmpty
            ?? proceedings.reversed().compactMap(\.caseNumber.trimmedNonEmpty).first
            ?? caseNumber.trimmedNonEmpty
    }

    /// 生效管辖法院/机构：优先当前审级法院，再回退最近非空审级法院，最后回退顶层 `court`。
    var effectiveCourt: String? {
        currentProceeding?.court.trimmedNonEmpty
            ?? proceedings.reversed().compactMap(\.court.trimmedNonEmpty).first
            ?? court.trimmedNonEmpty
    }

    /// 生效阶段展示标签：优先当前审级阶段，缺失时回退遗留台账阶段文本。
    var effectiveStageLabel: String? {
        if let current = currentProceeding {
            return current.stage.label
        }
        return customFields?[Self.ledgerKeyCaseStage].trimmedNonEmpty
    }

    /// 案件全部去重案号（含全部审级与顶层多行案号，保持出现顺序）。
    var allCaseNumbers: [String] {
        var result: [String] = []
        var seen: Set<String> = []
        for proceeding in proceedings {
            if let cn = proceeding.caseNumber.trimmedNonEmpty, seen.insert(cn).inserted {
                result.append(cn)
            }
        }
        if let raw = caseNumber.trimmedNonEmpty {
            if raw.contains("\n") {
                for line in raw.components(separatedBy: .newlines) {
                    if let cn = line.trimmedNonEmpty, seen.insert(cn).inserted {
                        result.append(cn)
                    }
                }
            } else if seen.insert(raw).inserted {
                result.append(raw)
            }
        }
        return result
    }

    /// 案件全部去重法院/机构（含全部审级与顶层多行法院，保持出现顺序）。
    var allCourts: [String] {
        var result: [String] = []
        var seen: Set<String> = []
        for proceeding in proceedings {
            if let c = proceeding.court.trimmedNonEmpty, seen.insert(c).inserted {
                result.append(c)
            }
        }
        if let raw = court.trimmedNonEmpty {
            if raw.contains("\n") {
                for line in raw.components(separatedBy: .newlines) {
                    if let c = line.trimmedNonEmpty, seen.insert(c).inserted {
                        result.append(c)
                    }
                }
            } else if seen.insert(raw).inserted {
                result.append(raw)
            }
        }
        return result
    }

    /// 搜索与副标题用的当事人文本：已定诉讼地位时前缀地位标签，如「原告 华盛建工集团」；未定则仅当事人名。
    var clientDisplayText: String? {
        guard let clientName, !clientName.isEmpty else { return nil }
        if let partyRole {
            return "\(partyRole.label) \(clientName)"
        }
        return clientName
    }

    /// 首要当事人引用（优先首个我方当事人，无我方时回退列表首个）；展示与徽章以它为准。
    var primaryParty: PartyReference? {
        parties.first(where: { $0.side == .ours }) ?? parties.first
    }

    /// 生效的诉讼地位：优先引用上的，其次旧字段（迁移前构造的项目）。
    var effectivePartyRole: PartyRole? { primaryParty?.role ?? partyRole }

    /// 生效的归属：优先引用上的，其次旧字段。
    var effectivePartySide: PartySide? { primaryParty?.side ?? partySide }

    /// 人员库解析后的当事人展示文本：优先首要引用（地位前缀 + 人员姓名），无引用时回退旧字段文本。
    func partyDisplayText(personNames: [UUID: String]) -> String? {
        if let primary = primaryParty, let name = personNames[primary.personId], !name.isEmpty {
            if let role = primary.role {
                return "\(role.label) \(name)"
            }
            return name
        }
        return clientDisplayText
    }
}

/// 时间范围筛选预设（全局生效：案件侧栏、时间轴、网络图、列表与提醒总览共用）。
enum CaseTimeFilterPreset: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case all
    case overdue
    case next7Days
    case thisMonth
    case thisQuarter
    case thisYear
    case custom

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "全部时间"
        case .overdue: return "已逾期"
        case .next7Days: return "未来 7 天"
        case .thisMonth: return "本月"
        case .thisQuarter: return "本季度"
        case .thisYear: return "今年"
        case .custom: return "自定义"
        }
    }
}

/// 时间筛选基准：按案件内节点期限，或按案件登记日期。
enum CaseTimeFilterBasis: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case nodeDeadline
    case registrationDate

    var id: String { rawValue }

    var label: String {
        switch self {
        case .nodeDeadline: return "按节点期限"
        case .registrationDate: return "按登记日期"
        }
    }
}

/// 案件生命周期三态筛选（全部在办 / 仅在办 / 仅履行监控 / 含已结归档）。
enum CaseStatusFilter: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case allActive
    case activeOnly
    case monitoringOnly
    case includingArchived

    var id: String { rawValue }

    var label: String {
        switch self {
        case .allActive: return "全部在办"
        case .activeOnly: return "仅在办"
        case .monitoringOnly: return "仅履行监控"
        case .includingArchived: return "含已结归档"
        }
    }
}

/// 侧栏统一案件筛选：关键词、登记单位、案件阶段、业务项目、时间范围、人员、案件状态与“仅待办”条件。
/// 右栏所有视图共享同一实例，确保左侧行集与右侧数据范围完全一致。
struct SidebarCaseFilter: Equatable, Hashable, Sendable {
    static let unassignedUnitKey = "__UNASSIGNED_UNIT__"

    var searchText: String = ""
    /// nil = 全部单位；unassignedUnitKey = 未填登记单位；其他为具体登记单位名。
    var unit: String? = nil
    /// nil = 全部阶段；否则按案件阶段关键词过滤。
    var stage: String? = nil
    /// nil = 全部业务项目；否则按所属工程/业务项目名过滤。
    var businessProject: String? = nil
    /// 仅显示含至少一个未完成节点的案件。
    var onlyWithActionableNodes: Bool = false
    /// 显式勾选的案件。空集合表示不额外收窄；非空时与其余筛选条件取交集。
    var selectedProjectIDs: Set<UUID> = []
    /// 时间范围预设（`.all` 表示不限时间）。
    var timePreset: CaseTimeFilterPreset = .all
    /// 时间筛选基准（按节点期限 / 按登记日期）。
    var timeBasis: CaseTimeFilterBasis = .nodeDeadline
    /// 自定义时间范围起点（仅 `timePreset == .custom` 时生效）。
    var customStartDate: Date? = nil
    /// 自定义时间范围终点（仅 `timePreset == .custom` 时生效）。
    var customEndDate: Date? = nil
    /// 人员筛选集合（空表示不限；非空时命中当事人或经办人员任一即可）。
    var personIDs: Set<UUID> = []
    /// 案件状态筛选（默认全部在办，即在办 + 履行监控中，不含已结归档）。
    var statusFilter: CaseStatusFilter = .allActive
    /// 诉讼身份多选筛选（空表示不限；非空时按 `project.effectivePartyRole` 取并集匹配）。
    var partyRoles: Set<PartyRole> = []

    var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isActive: Bool {
        hasFilterCriteria || !selectedProjectIDs.isEmpty
    }

    /// 统一筛选弹窗内启用的非默认维度数（时间、身份、人员、状态、单位、项目、阶段各计 1 维）。
    var activePopoverCriteriaCount: Int {
        var count = 0
        if timePreset != .all { count += 1 }
        if !partyRoles.isEmpty { count += 1 }
        if !personIDs.isEmpty { count += 1 }
        if statusFilter != .allActive { count += 1 }
        if unit != nil { count += 1 }
        if businessProject != nil { count += 1 }
        if stage != nil { count += 1 }
        return count
    }

    /// 关键词、单位、阶段、业务项目、仅待办、时间、人员、身份与状态是否至少有一项启用。多选集合不算筛选条件。
    var hasFilterCriteria: Bool {
        !trimmedSearch.isEmpty
            || unit != nil
            || stage != nil
            || businessProject != nil
            || onlyWithActionableNodes
            || timePreset != .all
            || !partyRoles.isEmpty
            || !personIDs.isEmpty
            || statusFilter != .allActive
    }

    private static func endOfDay(for date: Date, calendar: Calendar) -> Date {
        let start = calendar.startOfDay(for: date)
        if let nextDay = calendar.date(byAdding: .day, value: 1, to: start) {
            return nextDay.addingTimeInterval(-0.001)
        }
        return start.addingTimeInterval(86_399.999)
    }

    private static func formatSlashDate(_ date: Date, calendar: Calendar) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(comps.year ?? 0)/\(comps.month ?? 1)/\(comps.day ?? 1)"
    }

    /// 计算当前时间筛选对应的闭区间 `[start, end]`（开端为 `nil` 表示该侧无界）。
    func dateRange(now: Date = Date(), calendar: Calendar = .current) -> (start: Date?, end: Date?) {
        switch timePreset {
        case .all:
            return (nil, nil)
        case .overdue:
            if timeBasis == .registrationDate {
                return (nil, calendar.startOfDay(for: now))
            }
            return (nil, now)
        case .next7Days:
            let startOfToday = calendar.startOfDay(for: now)
            let plus7 = calendar.date(byAdding: .day, value: 7, to: startOfToday) ?? startOfToday
            return (startOfToday, Self.endOfDay(for: plus7, calendar: calendar))
        case .thisMonth:
            let comps = calendar.dateComponents([.year, .month], from: now)
            let startOfMonth = calendar.date(from: comps) ?? calendar.startOfDay(for: now)
            let endOfMonth = calendar.date(byAdding: .month, value: 1, to: startOfMonth)
                .map { $0.addingTimeInterval(-0.001) }
                ?? Self.endOfDay(for: now, calendar: calendar)
            return (startOfMonth, endOfMonth)
        case .thisQuarter:
            let comps = calendar.dateComponents([.year, .month], from: now)
            let month = comps.month ?? 1
            let quarterStartMonth = ((month - 1) / 3) * 3 + 1
            let startOfQuarter = calendar.date(
                from: DateComponents(year: comps.year, month: quarterStartMonth, day: 1)
            ) ?? calendar.startOfDay(for: now)
            let endOfQuarter = calendar.date(byAdding: .month, value: 3, to: startOfQuarter)
                .map { $0.addingTimeInterval(-0.001) }
                ?? Self.endOfDay(for: now, calendar: calendar)
            return (startOfQuarter, endOfQuarter)
        case .thisYear:
            let year = calendar.component(.year, from: now)
            let startOfYear = calendar.date(
                from: DateComponents(year: year, month: 1, day: 1)
            ) ?? calendar.startOfDay(for: now)
            let endOfYear = calendar.date(byAdding: .year, value: 1, to: startOfYear)
                .map { $0.addingTimeInterval(-0.001) }
                ?? Self.endOfDay(for: now, calendar: calendar)
            return (startOfYear, endOfYear)
        case .custom:
            if let rawStart = customStartDate, let rawEnd = customEndDate {
                if calendar.startOfDay(for: rawStart) > calendar.startOfDay(for: rawEnd) {
                    return (
                        calendar.startOfDay(for: rawEnd),
                        Self.endOfDay(for: rawStart, calendar: calendar)
                    )
                }
                return (
                    calendar.startOfDay(for: rawStart),
                    Self.endOfDay(for: rawEnd, calendar: calendar)
                )
            }
            return (
                customStartDate.map { calendar.startOfDay(for: $0) },
                customEndDate.map { Self.endOfDay(for: $0, calendar: calendar) }
            )
        }
    }

    /// 时间筛选摘要文案（`.all` 返回 `nil`；标准预设返回中文标签；`.custom` 返回 `yyyy/M/d–yyyy/M/d`）。
    func timeFilterSummary(calendar: Calendar = .current) -> String? {
        switch timePreset {
        case .all:
            return nil
        case .overdue, .next7Days, .thisMonth, .thisQuarter, .thisYear:
            return timePreset.label
        case .custom:
            if let rawStart = customStartDate, let rawEnd = customEndDate {
                let swapped = calendar.startOfDay(for: rawStart) > calendar.startOfDay(for: rawEnd)
                let lo = swapped ? rawEnd : rawStart
                let hi = swapped ? rawStart : rawEnd
                return "\(Self.formatSlashDate(lo, calendar: calendar))–\(Self.formatSlashDate(hi, calendar: calendar))"
            }
            if let rawStart = customStartDate {
                return "\(Self.formatSlashDate(rawStart, calendar: calendar)) 起"
            }
            if let rawEnd = customEndDate {
                return "至 \(Self.formatSlashDate(rawEnd, calendar: calendar))"
            }
            return timePreset.label
        }
    }

    func summaryParts(personNames: [UUID: String], calendar: Calendar = .current) -> [String] {
        var parts: [String] = []
        if !selectedProjectIDs.isEmpty {
            parts.append("已选 \(selectedProjectIDs.count) 案")
        }
        if statusFilter != .allActive {
            parts.append(statusFilter.label)
        }
        if let timeText = timeFilterSummary(calendar: calendar) {
            parts.append(timeBasis == .registrationDate ? "登记·\(timeText)" : timeText)
        }
        if !personIDs.isEmpty {
            let resolvedNames = personIDs
                .compactMap { personNames[$0]?.trimmedNonEmpty }
                .sorted()
            if resolvedNames.count == 1, personIDs.count == 1 {
                parts.append(resolvedNames[0])
            } else if let first = resolvedNames.first {
                parts.append("\(first) 等 \(personIDs.count) 人")
            } else {
                parts.append("\(personIDs.count) 位人员")
            }
        }
        if !partyRoles.isEmpty {
            let ordered = PartyRole.allCases.filter { partyRoles.contains($0) }
            if ordered.count <= 2 {
                parts.append(ordered.map(\.label).joined(separator: "/"))
            } else {
                parts.append("\(ordered[0].label) 等 \(ordered.count) 身份")
            }
        }
        if let unit {
            parts.append(unit == Self.unassignedUnitKey ? "未填单位" : unit)
        }
        if let businessProject {
            parts.append(businessProject)
        }
        if let stage {
            parts.append(stage)
        }
        if onlyWithActionableNodes {
            parts.append("仅待办")
        }
        if !trimmedSearch.isEmpty {
            parts.append("「\(trimmedSearch)」")
        }
        return parts
    }

    var summaryParts: [String] {
        summaryParts(personNames: [:])
    }

    var summaryText: String {
        summaryParts.joined(separator: " · ")
    }
}
