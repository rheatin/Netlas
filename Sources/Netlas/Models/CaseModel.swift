import Foundation

/// 案件生命周期三态：在办 / 履行监控中 / 已结归档。
/// `isArchivedEquivalent` 与 `Project.isArchived` 严格同步（仅 `.closed` 等价归档）。
enum CaseLifecycleStatus: String, Codable, CaseIterable, Identifiable, Sendable {
    case active
    case monitoring
    case closed

    var id: String { rawValue }

    var label: String {
        switch self {
        case .active: return "在办"
        case .monitoring: return "履行监控中"
        case .closed: return "已结归档"
        }
    }

    var isArchivedEquivalent: Bool { self == .closed }
}

/// 审级 / 法律程序阶段（覆盖真实企业台账全部 19+ 种中文阶段表述）。
enum ProceedingStage: String, Codable, CaseIterable, Identifiable, Sendable {
    case preLitigationPreservation
    case preLitigationMediation
    case firstInstance
    case secondInstance
    case retrial
    case arbitration
    case laborArbitration
    case firstExecution
    case resumedExecution
    case executionObjection
    case bankruptcyClaim
    case petitionOrOther

    var id: String { rawValue }

    var label: String {
        switch self {
        case .preLitigationPreservation: return "诉前保全"
        case .preLitigationMediation: return "诉前调解"
        case .firstInstance: return "一审"
        case .secondInstance: return "二审"
        case .retrial: return "再审"
        case .arbitration: return "仲裁"
        case .laborArbitration: return "劳动仲裁"
        case .firstExecution: return "首次执行"
        case .resumedExecution: return "恢复/二次执行"
        case .executionObjection: return "执行异议"
        case .bankruptcyClaim: return "破产债权申报"
        case .petitionOrOther: return "信访/其他"
        }
    }

    /// 从台账中文阶段文本或案号字号推断结构化审级阶段。
    /// 优先级按「专有程序 → 后序程序 → 先序程序」排列，确保复合词（如「劳动仲裁」「执行异议」「恢复执行」「一审调解」）不误归入泛化分支。
    static func infer(from raw: String) -> ProceedingStage {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .petitionOrOther }

        // 1. 破产债权申报（破产 / 破产清算 / 破产重整 / 债权申报 / 破申）
        if text.contains("破产")
            || text.contains("债权申报")
            || text.contains("申报债权")
            || text.contains("破申")
            || text.contains("破字") {
            return .bankruptcyClaim
        }

        // 2. 诉前保全（诉前保全 / 诉前财产保全 / 财产保全 / 财保 / 执保 / 诉保）
        if text.contains("诉前保全")
            || text.contains("诉前财产保全")
            || text.contains("财产保全")
            || text.contains("财保")
            || text.contains("执保")
            || text.contains("诉保") {
            return .preLitigationPreservation
        }

        // 3. 诉前调解（诉前调解 / 诉前调 / 诉调 / 先行调解 / 诉前和解 / 民调 / 民特（调））
        if text.contains("诉前调")
            || text.contains("诉调")
            || text.contains("先行调解")
            || text.contains("诉前和解")
            || text.contains("民调")
            || text.contains("民特（调）")
            || text.contains("民特(调)") {
            return .preLitigationMediation
        }

        // 4. 劳动仲裁（必须在通用「仲裁」之前）
        if text.contains("劳动仲裁")
            || text.contains("劳动人事")
            || text.contains("劳动争议仲裁")
            || text.contains("劳仲") {
            return .laborArbitration
        }

        // 5. 商事仲裁（含仲裁委案号如「京仲」「苏仲」「锡仲（2023）」「贸仲」，避开「中止」）
        if text.contains("仲裁")
            || text.contains("仲案")
            || text.contains("仲字")
            || text.contains("贸仲")
            || text.contains("仲（")
            || text.contains("仲(") {
            return .arbitration
        }

        // 6. 执行异议 / 执行复议 / 执异（必须在通用「执行」之前）
        if text.contains("执行异议")
            || text.contains("执异")
            || text.contains("执行复议")
            || text.contains("执复")
            || text.contains("执行监督")
            || text.contains("案外人异议") {
            return .executionObjection
        }

        // 7. 恢复 / 二次执行（必须在通用「执行」之前）
        if text.contains("恢复执行")
            || text.contains("恢复/二次")
            || text.contains("二次执行")
            || text.contains("再次执行")
            || text.contains("续行执行")
            || text.contains("执恢")
            || (text.contains("恢复") && text.contains("执行"))
            || (text.contains("二次") && text.contains("执行")) {
            return .resumedExecution
        }

        // 8. 首次执行 / 强制执行 / 终本 / 执行和解 / 执前督 / 法院执行案号「执+数字」
        if text.contains("首次执行")
            || text.contains("强制执行")
            || text.contains("申请执行")
            || text.contains("执行")
            || text.contains("终本")
            || text.contains("执前督")
            || containsExecutionDocketCode(text) {
            return .firstExecution
        }

        // 9. 再审 / 申诉 / 抗诉 / 发回重审 / 民再 / 民申
        if text.contains("再审")
            || text.contains("申诉")
            || text.contains("抗诉")
            || text.contains("重审")
            || text.contains("民再")
            || text.contains("民申") {
            return .retrial
        }

        // 10. 二审 / 上诉 / 终审 / 民终
        if text.contains("二审")
            || text.contains("上诉")
            || text.contains("终审")
            || text.contains("民终") {
            return .secondInstance
        }

        // 11. 一审 / 初审 / 民初 / 起诉 / 立案 / 诉中 / 审理 / 开庭 / 管辖 / 鉴定 / 诉讼
        if text.contains("一审")
            || text.contains("初审")
            || text.contains("民初")
            || text.contains("起诉")
            || text.contains("立案")
            || text.contains("诉中")
            || text.contains("审理")
            || text.contains("开庭")
            || text.contains("管辖")
            || text.contains("鉴定")
            || text.contains("诉讼") {
            return .firstInstance
        }

        // 12. 独立「保全」
        if text.contains("保全") {
            return .preLitigationPreservation
        }

        // 13. 独立「调解」/「和解」
        if text.contains("调解") || text.contains("和解") {
            return .preLitigationMediation
        }

        // 14. 信访 / 律师函 / 发函 / 催告 / 协商 / 非诉 / 其他
        return .petitionOrOther
    }

    private static func containsExecutionDocketCode(_ text: String) -> Bool {
        var idx = text.startIndex
        while let range = text[idx...].range(of: "执") {
            if range.upperBound < text.endIndex, text[range.upperBound].isNumber {
                return true
            }
            idx = range.upperBound
        }
        return false
    }
}

/// 审级结案方式。
enum ClosureMethod: String, Codable, CaseIterable, Identifiable, Sendable {
    case judgment
    case mediation
    case withdrawal
    case terminated
    case award
    case other

    var id: String { rawValue }

    var label: String {
        switch self {
        case .judgment: return "判决"
        case .mediation: return "调解"
        case .withdrawal: return "撤诉"
        case .terminated: return "终本"
        case .award: return "裁决"
        case .other: return "其他"
        }
    }

    /// 从结案说明文本中推断结案方式；纯日期或空文本返回 nil。
    static func infer(from raw: String) -> ClosureMethod? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text != "/", text != "-" else { return nil }

        if text.contains("终本") || text.contains("终结本次") || text.contains("终结执行") {
            return .terminated
        }
        if text.contains("撤诉") || text.contains("撤回") {
            return .withdrawal
        }
        if text.contains("调解") || text.contains("和解") {
            return .mediation
        }
        if text.contains("裁决") || text.contains("仲裁") {
            return .award
        }
        if text.contains("判决") || text.contains("判令") || text.contains("胜诉") || text.contains("败诉") {
            return .judgment
        }
        if text.contains("驳回")
            || text.contains("裁定")
            || text.contains("结案")
            || text.contains("履行完毕")
            || text.contains("执行完毕")
            || text.contains("已结")
            || text.contains("其他") {
            return .other
        }
        return nil
    }
}

/// 单个审级 / 程序记录：一件案件可依次经历多个审级（如 诉前保全 → 一审 → 二审 → 首次执行 → 恢复执行）。
struct CaseProceeding: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: UUID
    var stage: ProceedingStage
    var caseNumber: String?
    var court: String?
    var filingDate: Date?
    var closedDate: Date?
    var closureMethod: ClosureMethod?
    var note: String?

    init(
        id: UUID = UUID(),
        stage: ProceedingStage,
        caseNumber: String? = nil,
        court: String? = nil,
        filingDate: Date? = nil,
        closedDate: Date? = nil,
        closureMethod: ClosureMethod? = nil,
        note: String? = nil
    ) {
        self.id = id
        self.stage = stage
        self.caseNumber = caseNumber
        self.court = court
        self.filingDate = filingDate
        self.closedDate = closedDate
        self.closureMethod = closureMethod
        self.note = note
    }

    private enum CodingKeys: String, CodingKey {
        case id, stage, caseNumber, court, filingDate, closedDate, closureMethod, note
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.stage = container.decodeEnumOrDefault(
            ProceedingStage.self,
            forKey: .stage,
            default: .petitionOrOther
        )
        self.caseNumber = try container.decodeIfPresent(String.self, forKey: .caseNumber)
        self.court = try container.decodeIfPresent(String.self, forKey: .court)
        self.filingDate = try container.decodeIfPresent(Date.self, forKey: .filingDate)
        self.closedDate = try container.decodeIfPresent(Date.self, forKey: .closedDate)
        self.closureMethod = container.decodeOptionalEnum(ClosureMethod.self, forKey: .closureMethod)
        self.note = try container.decodeIfPresent(String.self, forKey: .note)
    }
}

/// 款项收付方向。
enum PaymentDirection: String, Codable, CaseIterable, Identifiable, Sendable {
    case receivable
    case payable

    var id: String { rawValue }

    var label: String {
        switch self {
        case .receivable: return "应收"
        case .payable: return "应付"
        }
    }
}

/// 案件标的与财务概要。
struct CaseFinancials: Codable, Equatable, Hashable, Sendable {
    var claimAmount: Double?
    var frozenAmount: Double?
    var direction: PaymentDirection?
    var fulfilledAmount: Double?
    var attorneyFeeNote: String?

    init(
        claimAmount: Double? = nil,
        frozenAmount: Double? = nil,
        direction: PaymentDirection? = nil,
        fulfilledAmount: Double? = nil,
        attorneyFeeNote: String? = nil
    ) {
        self.claimAmount = claimAmount
        self.frozenAmount = frozenAmount
        self.direction = direction
        self.fulfilledAmount = fulfilledAmount
        self.attorneyFeeNote = attorneyFeeNote
    }

    private enum CodingKeys: String, CodingKey {
        case claimAmount, frozenAmount, direction, fulfilledAmount, attorneyFeeNote
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.claimAmount = try container.decodeIfPresent(Double.self, forKey: .claimAmount)
        self.frozenAmount = try container.decodeIfPresent(Double.self, forKey: .frozenAmount)
        self.direction = container.decodeOptionalEnum(PaymentDirection.self, forKey: .direction)
        self.fulfilledAmount = try container.decodeIfPresent(Double.self, forKey: .fulfilledAmount)
        self.attorneyFeeNote = try container.decodeIfPresent(String.self, forKey: .attorneyFeeNote)
    }

    var isEmpty: Bool {
        claimAmount == nil
            && frozenAmount == nil
            && direction == nil
            && fulfilledAmount == nil
            && attorneyFeeNote.trimmedNonEmpty == nil
    }

    /// 清洗非法（非有限/负数）金额并裁剪空白备注；全空时返回 nil。
    func sanitized() -> CaseFinancials? {
        func clean(_ value: Double?) -> Double? {
            guard let value, value.isFinite, value >= 0 else { return nil }
            return value
        }
        let cleaned = CaseFinancials(
            claimAmount: clean(claimAmount),
            frozenAmount: clean(frozenAmount),
            direction: direction,
            fulfilledAmount: clean(fulfilledAmount),
            attorneyFeeNote: attorneyFeeNote.trimmedNonEmpty
        )
        return cleaned.isEmpty ? nil : cleaned
    }
}

/// 案件经办人员角色（与诉讼当事人 `PartyReference` 正交，不触发当事人利益冲突）。
enum CaseHandlerRole: String, Codable, CaseIterable, Identifiable, Sendable {
    case ourLawyer
    case opposingLawyer
    case internalContact

    var id: String { rawValue }

    var label: String {
        switch self {
        case .ourLawyer: return "我方代理律师"
        case .opposingLawyer: return "对方代理律师"
        case .internalContact: return "内部项目联系人"
        }
    }
}

/// 案件对经办人员（代理律师 / 内部项目联系人）的引用。
struct CaseHandlerReference: Codable, Equatable, Hashable, Sendable {
    var personId: UUID
    var role: CaseHandlerRole
    var note: String?
    /// 所代理的诉讼当事人（指向同案件 `parties` 中的 `personId`）；仅代理律师角色有效，内部联系人恒为 nil。
    var representedPartyPersonId: UUID?

    init(
        personId: UUID,
        role: CaseHandlerRole,
        note: String? = nil,
        representedPartyPersonId: UUID? = nil
    ) {
        self.personId = personId
        self.role = role
        self.note = note
        self.representedPartyPersonId = representedPartyPersonId
    }

    private enum CodingKeys: String, CodingKey {
        case personId, role, note, representedPartyPersonId
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.personId = try container.decode(UUID.self, forKey: .personId)
        self.role = container.decodeEnumOrDefault(
            CaseHandlerRole.self,
            forKey: .role,
            default: .ourLawyer
        )
        self.note = try container.decodeIfPresent(String.self, forKey: .note)
        self.representedPartyPersonId = try container.decodeIfPresent(
            UUID.self,
            forKey: .representedPartyPersonId
        )
    }
}

/// 我方 / 对方阵营同步纯函数集：收付方向推断、阵营互换、代理律师角色联动。
enum CaseSideSync {
    private static func directionalPayment(for role: PartyRole?) -> PaymentDirection? {
        switch role {
        case .plaintiff, .applicant, .appellant, .enforcementApplicant:
            return .receivable
        case .defendant, .respondent, .appellee, .enforcementDebtor:
            return .payable
        case .thirdParty, .none:
            return nil
        }
    }

    /// 根据当事人（诉讼地位, 阵营归属）列表推断案件默认收付方向：
    /// 1. 优先取首位 `.ours` 且诉讼地位具方向性的当事人；
    /// 2. 若无此类我方当事人，则取首位 `.opposing` 且诉讼地位具方向性的当事人并取反；
    /// 3. 否则返回 `nil`。
    static func inferredPaymentDirection(
        from parties: [(role: PartyRole?, side: PartySide?)]
    ) -> PaymentDirection? {
        for party in parties where party.side == .ours {
            if let direction = directionalPayment(for: party.role) {
                return direction
            }
        }
        for party in parties where party.side == .opposing {
            if let direction = directionalPayment(for: party.role) {
                return flippedDirection(direction)
            }
        }
        return nil
    }

    /// 便捷重载：直接从 `[PartyReference]` 推断默认收付方向。
    static func inferredPaymentDirection(from parties: [PartyReference]) -> PaymentDirection? {
        inferredPaymentDirection(from: parties.map { ($0.role, $0.side) })
    }

    /// 互换当事人归属（`.ours ↔ .opposing`，`.other` 与 `nil` 保持不变）。
    static func flippedSide(_ side: PartySide?) -> PartySide? {
        switch side {
        case .ours: return .opposing
        case .opposing: return .ours
        case .other: return .other
        case .none: return nil
        }
    }

    /// 互换代理律师角色（`.ourLawyer ↔ .opposingLawyer`，`.internalContact` 保持不变）。
    static func flippedLawyerRole(_ role: CaseHandlerRole) -> CaseHandlerRole {
        switch role {
        case .ourLawyer: return .opposingLawyer
        case .opposingLawyer: return .ourLawyer
        case .internalContact: return .internalContact
        }
    }

    /// 翻转款项收付方向（`.receivable ↔ .payable`，`nil` 保持不变）。
    static func flippedDirection(_ direction: PaymentDirection?) -> PaymentDirection? {
        switch direction {
        case .receivable: return .payable
        case .payable: return .receivable
        case .none: return nil
        }
    }

    /// 按所代理当事人的阵营同步律师角色（`.internalContact` 恒保持不变；`.other`/`nil` 保持原角色）。
    static func syncedLawyerRole(
        for side: PartySide?,
        currentRole: CaseHandlerRole
    ) -> CaseHandlerRole {
        guard currentRole != .internalContact else { return .internalContact }
        switch side {
        case .ours: return .ourLawyer
        case .opposing: return .opposingLawyer
        case .other, .none: return currentRole
        }
    }

    /// 校验经办人角色是否允许代理指定阵营的当事人：
    /// 内部联系人不可代理任何当事人；我方代理律师不可代理对方当事人；对方代理律师不可代理我方当事人；
    /// `.other` 与 `nil` 阵营允许任意代理律师角色绑定。
    static func canRepresent(role: CaseHandlerRole, partySide: PartySide?) -> Bool {
        switch role {
        case .internalContact:
            return false
        case .ourLawyer:
            return partySide != .opposing
        case .opposingLawyer:
            return partySide != .ours
        }
    }
}

/// 调解/和解分期履行节点批量生成器。
enum InstallmentPlanGenerator {
    static func generateNodes(
        projectID: UUID,
        proceedingID: UUID? = nil,
        titlePrefix: String,
        firstDueDate: Date,
        periodCount: Int,
        dayOfMonth: Int,
        amountPerPeriod: Double,
        direction: PaymentDirection,
        deadlineKind: DeadlineKind = .statutory,
        calendar: Calendar = .current
    ) -> [Node] {
        let count = min(max(periodCount, 1), 120)
        let targetDay = min(max(dayOfMonth, 1), 31)
        let sanitizedAmount: Double? = (amountPerPeriod.isFinite && amountPerPeriod >= 0)
            ? amountPerPeriod
            : nil
        let prefix = titlePrefix.trimmedNonEmpty
            ?? (direction == .receivable ? "分期收款" : "分期付款")

        let baseComponents = calendar.dateComponents([.year, .month], from: firstDueDate)
        let baseMonthStart = calendar.date(
            from: DateComponents(year: baseComponents.year, month: baseComponents.month, day: 1)
        ) ?? calendar.startOfDay(for: firstDueDate)

        var nodes: [Node] = []
        nodes.reserveCapacity(count)

        for index in 0..<count {
            let targetMonthStart = calendar.date(byAdding: .month, value: index, to: baseMonthStart)
                ?? baseMonthStart
            let monthComps = calendar.dateComponents([.year, .month], from: targetMonthStart)
            let daysInMonth = calendar.range(of: .day, in: .month, for: targetMonthStart)?.count ?? 28
            let clampedDay = min(targetDay, daysInMonth)
            let dueDate = calendar.date(
                from: DateComponents(year: monthComps.year, month: monthComps.month, day: clampedDay)
            ).map { calendar.startOfDay(for: $0) } ?? calendar.startOfDay(for: targetMonthStart)

            nodes.append(
                Node(
                    title: "\(prefix) 第\(index + 1)/\(count)期",
                    projectID: projectID,
                    kind: .milestone,
                    status: .notStarted,
                    start: dueDate,
                    end: dueDate,
                    includesTime: false,
                    deadlineKind: deadlineKind,
                    proceedingID: proceedingID,
                    amount: sanitizedAmount,
                    paymentDirection: direction
                )
            )
        }
        return nodes
    }
}

/// 档案号自动生成器：格式 `YYYYMMNNN`（如 `202612001`），取当月最小未用 `>= 1` 序号。
enum ArchiveNumberGenerator {
    static func nextArchiveNumber(
        existing: Set<String>,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        let comps = calendar.dateComponents([.year, .month], from: now)
        let year = comps.year ?? 2026
        let month = comps.month ?? 1
        let prefix = String(format: "%04d%02d", year, month)

        let normalizedExisting = Set(existing.compactMap(\.trimmedNonEmpty))
        var sequence = 1
        while true {
            let candidate = String(format: "%@%03d", prefix, sequence)
            if !normalizedExisting.contains(candidate) {
                return candidate
            }
            sequence += 1
        }
    }
}

// MARK: - v3 → v4 迁移与台账解析辅助

enum CaseModelParsing {
    struct ParsedContact: Equatable {
        let name: String
        let phone: String?
        let lawFirm: String?
        let note: String?
        let role: CaseHandlerRole
    }

    private static let placeholderTokens: Set<String> = [
        "/", "//", "-", "--", "—", "无", "暂无", "无律师", "未委托", "n/a", "na", "null", "none",
    ]

    private static let leadingDateRegex = try? NSRegularExpression(
        pattern: #"^\s*(\d{4})\s*(?:[-/.]|年)\s*(\d{1,2})\s*(?:[-/.]|月)\s*(\d{1,2})\s*日?"#,
        options: []
    )

    private static let chineseFullDateRegex = try? NSRegularExpression(
        pattern: #"^(\d{4})年(\d{1,2})月(\d{1,2})日$"#,
        options: []
    )

    private static let phoneRegex = try? NSRegularExpression(
        pattern: #"(?:\+?86[-\s]?)?(?:1[3-9]\d(?:[-\s]?\d{4}){2}|1[3-9]\d{8}|0\d{2,3}[-\s]?\d{7,8})"#,
        options: []
    )

    /// 剥离登记单位的注销标记（如「三分公司（注销）」→ `("三分公司", true)`）。
    static func parseRegistrationUnit(_ raw: String?) -> (unit: String?, isClosed: Bool) {
        guard var text = raw.trimmedNonEmpty else { return (nil, false) }
        var isClosed = false
        let markers = ["（已注销）", "(已注销)", "（注销）", "(注销)", "已注销", "注销"]
        for marker in markers {
            if let range = text.range(of: marker) {
                isClosed = true
                text.removeSubrange(range)
                text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return (text.trimmedNonEmpty, isClosed)
    }

    /// 解析完整或带后缀说明的日期文本（兼容 `yyyy-MM-dd`、`yyyy/MM/dd`、`yyyy.MM.dd`、`yyyy年M月d日`）。
    static func parseLeadingDate(from raw: String?, calendar: Calendar = .current) -> (date: Date?, isPlainDate: Bool) {
        guard let trimmed = raw.trimmedNonEmpty else { return (nil, false) }
        if let exact = XlsxReader.parseDateYMD(trimmed, calendar: calendar) {
            return (exact, true)
        }
        guard let regex = leadingDateRegex,
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              let yRange = Range(match.range(at: 1), in: trimmed),
              let mRange = Range(match.range(at: 2), in: trimmed),
              let dRange = Range(match.range(at: 3), in: trimmed),
              let year = Int(trimmed[yRange]),
              let month = Int(trimmed[mRange]),
              let day = Int(trimmed[dRange]),
              (1900...2100).contains(year),
              (1...12).contains(month),
              (1...31).contains(day),
              let date = calendar.date(from: DateComponents(year: year, month: month, day: day)) else {
            return (nil, false)
        }
        let check = calendar.dateComponents([.year, .month, .day], from: date)
        guard check.year == year, check.month == month, check.day == day else {
            return (nil, false)
        }
        let isPlain = match.range.length == trimmed.utf16.count
        return (calendar.startOfDay(for: date), isPlain)
    }

    /// 严格全串解析用户输入的灵活日期格式（`yyyy-MM-dd`、`yyyy/M/d`、`yyyy.M.d`、`yyyyMMdd`、`yyyy年M月d日`）。
    /// 非法日历日期（如 `2026-02-30`）或含尾部杂字符一律返回 `nil`，便于编辑器显式报错而非静默置空。
    static func parseFlexibleDate(_ raw: String?, calendar: Calendar = .current) -> Date? {
        guard let trimmed = raw.trimmedNonEmpty else { return nil }
        let year: Int
        let month: Int
        let day: Int

        func isAllASCIIDigits(_ s: Substring) -> Bool {
            !s.isEmpty && s.allSatisfy { $0.isASCII && $0.isNumber }
        }

        if trimmed.count == 8 && isAllASCIIDigits(trimmed[...]) {
            let yEnd = trimmed.index(trimmed.startIndex, offsetBy: 4)
            let mEnd = trimmed.index(yEnd, offsetBy: 2)
            guard let y = Int(trimmed[..<yEnd]),
                  let m = Int(trimmed[yEnd..<mEnd]),
                  let d = Int(trimmed[mEnd...]) else {
                return nil
            }
            year = y; month = m; day = d
        } else if let sep = [Character("-"), Character("/"), Character(".")].first(where: { trimmed.contains($0) }) {
            let parts = trimmed.split(separator: sep, omittingEmptySubsequences: false)
            guard parts.count == 3,
                  parts[0].count == 4,
                  (1...2).contains(parts[1].count),
                  (1...2).contains(parts[2].count),
                  parts.allSatisfy(isAllASCIIDigits),
                  let y = Int(parts[0]),
                  let m = Int(parts[1]),
                  let d = Int(parts[2]) else {
                return nil
            }
            year = y; month = m; day = d
        } else if let regex = chineseFullDateRegex,
                  let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
                  let yRange = Range(match.range(at: 1), in: trimmed),
                  let mRange = Range(match.range(at: 2), in: trimmed),
                  let dRange = Range(match.range(at: 3), in: trimmed),
                  let y = Int(trimmed[yRange]),
                  let m = Int(trimmed[mRange]),
                  let d = Int(trimmed[dRange]) {
            year = y; month = m; day = d
        } else {
            return nil
        }

        guard (1900...2100).contains(year),
              (1...12).contains(month),
              (1...31).contains(day),
              let date = calendar.date(from: DateComponents(year: year, month: month, day: day)) else {
            return nil
        }
        let check = calendar.dateComponents([.year, .month, .day], from: date)
        guard check.year == year, check.month == month, check.day == day else {
            return nil
        }
        return calendar.startOfDay(for: date)
    }

    /// 判断文本是否以日期开头（用于 `ledgerClosedDate` 桥接属性区分富文本结案说明与普通审级备注）。
    static func startsWithDate(_ raw: String?) -> Bool {
        parseLeadingDate(from: raw).date != nil
    }

    /// 解析「项目联系人」或「律师及电话」单元格为结构化经办人列表；跳过 `"/"` 等占位符。
    static func parseContacts(
        raw: String?,
        defaultRole: CaseHandlerRole
    ) -> [ParsedContact] {
        guard let trimmed = raw.trimmedNonEmpty,
              !isPlaceholder(trimmed) else { return [] }

        let normalized = trimmed
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let rawSegments = splitContactSegments(normalized)

        var results: [ParsedContact] = []
        var pendingLawFirm: String? = nil

        for segment in rawSegments {
            let token = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty, !isPlaceholder(token) else { continue }

            // 纯电话行：并入前一位联系人（若已有号码则去重追加）
            if isPurePhone(token) {
                if let lastIdx = results.indices.last {
                    let prev = results[lastIdx]
                    let normalized = normalizePhone(token)
                    let mergedPhone: String
                    if let existing = prev.phone.trimmedNonEmpty {
                        if existing.contains(normalized) {
                            mergedPhone = existing
                        } else {
                            mergedPhone = "\(existing) / \(normalized)"
                        }
                    } else {
                        mergedPhone = normalized
                    }
                    results[lastIdx] = ParsedContact(
                        name: prev.name,
                        phone: mergedPhone,
                        lawFirm: prev.lawFirm,
                        note: prev.note,
                        role: prev.role
                    )
                }
                continue
            }

            // 独立律所名行：缓存并附加到下一位律师
            if isPureLawFirm(token) {
                pendingLawFirm = token
                continue
            }

            if var parsed = parseSingleContact(token, defaultRole: defaultRole) {
                if parsed.lawFirm == nil, let firm = pendingLawFirm {
                    parsed = ParsedContact(
                        name: parsed.name,
                        phone: parsed.phone,
                        lawFirm: firm,
                        note: parsed.note,
                        role: parsed.role
                    )
                    pendingLawFirm = nil
                }
                results.append(parsed)
            }
        }
        return results
    }

    private static func isPlaceholder(_ text: String) -> Bool {
        placeholderTokens.contains(text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    private static func splitContactSegments(_ text: String) -> [String] {
        var segments: [String] = []
        var buffer = ""
        var depth = 0
        for ch in text {
            switch ch {
            case "(", "（":
                depth += 1
                buffer.append(ch)
            case ")", "）":
                depth = max(0, depth - 1)
                buffer.append(ch)
            case "\n", "、", "，", ",", "；", ";", "/":
                if depth == 0 {
                    if let s = buffer.trimmedNonEmpty { segments.append(s) }
                    buffer = ""
                } else {
                    buffer.append(ch)
                }
            default:
                buffer.append(ch)
            }
        }
        if let s = buffer.trimmedNonEmpty { segments.append(s) }
        return segments
    }

    private static func isPurePhone(_ text: String) -> Bool {
        let stripped = text.trimmingCharacters(in: CharacterSet(charactersIn: "()（）:： "))
        guard !stripped.isEmpty else { return false }
        let allowed = CharacterSet(charactersIn: "0123456789-+ ")
        guard stripped.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return false }
        let digits = stripped.filter(\.isNumber)
        return (7...15).contains(digits.count)
    }

    private static func isPureLawFirm(_ text: String) -> Bool {
        guard extractPhone(from: text) == nil else { return false }
        return (text.hasSuffix("律师事务所") || text.hasSuffix("律所"))
            && !text.contains(" ")
    }

    private static func normalizePhone(_ raw: String) -> String {
        raw.trimmingCharacters(in: CharacterSet(charactersIn: "()（）:： "))
            .replacingOccurrences(of: " ", with: "")
    }

    private static func extractPhone(from text: String) -> (phone: String, range: Range<String.Index>)? {
        guard let regex = phoneRegex,
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text) else {
            return nil
        }
        return (normalizePhone(String(text[range])), range)
    }

    private static func parseSingleContact(_ raw: String, defaultRole: CaseHandlerRole) -> ParsedContact? {
        var working = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var role = defaultRole

        let opposingPrefixes = ["对方代理律师：", "对方代理律师:", "对方律师：", "对方律师:", "对方代理：", "对方代理:"]
        for prefix in opposingPrefixes where working.hasPrefix(prefix) {
            role = .opposingLawyer
            working.removeFirst(prefix.count)
            working = working.trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }
        let ourPrefixes = ["我方代理律师：", "我方代理律师:", "我方律师：", "我方律师:", "代理律师：", "代理律师:", "律师：", "律师:", "联系人：", "联系人:"]
        for prefix in ourPrefixes where working.hasPrefix(prefix) {
            working.removeFirst(prefix.count)
            working = working.trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }

        var phone: String? = nil
        if let found = extractPhone(from: working) {
            phone = found.phone
            working.removeSubrange(found.range)
        }

        // 清理电话移除后残留的空括号与标点
        working = working
            .replacingOccurrences(of: "（）", with: "")
            .replacingOccurrences(of: "()", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: " :：-—，,"))

        var lawFirm: String? = nil
        var note: String? = nil

        // 提取括号中的律所或角色标注（如「（实习）」「（某某律师事务所）」）
        for (open, close) in [("（", "）"), ("(", ")")] {
            while let openRange = working.range(of: open),
                  let closeRange = working[openRange.upperBound...].range(of: close) {
                let inner = String(working[openRange.upperBound..<closeRange.lowerBound])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if inner.contains("律所") || inner.contains("律师事务所") {
                    lawFirm = lawFirm ?? inner
                    working.removeSubrange(openRange.lowerBound..<closeRange.upperBound)
                } else if ["实习", "主办", "协办", "经办", "合伙人", "实习律师"].contains(where: { inner.contains($0) }) {
                    note = note ?? inner
                    working.removeSubrange(openRange.lowerBound..<closeRange.upperBound)
                } else {
                    break
                }
                working = working.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        // 提取空格分隔的前置/后置律所名（如「江苏金禾律师事务所 陈明」）
        let whitespaceParts = working
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        if whitespaceParts.count >= 2 {
            var remaining: [String] = []
            for part in whitespaceParts {
                if lawFirm == nil && (part.contains("律师事务所") || part.hasSuffix("律所")) {
                    lawFirm = part
                } else {
                    remaining.append(part)
                }
            }
            working = remaining.joined(separator: " ")
        }

        let name = working
            .trimmingCharacters(in: CharacterSet(charactersIn: " :：-—，,()（）"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !isPlaceholder(name) else { return nil }
        return ParsedContact(name: name, phone: phone, lawFirm: lawFirm, note: note, role: role)
    }
}
