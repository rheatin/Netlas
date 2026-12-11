import Foundation

// MARK: - Typed ledger metadata on Project

extension Project {
    static let ledgerKeyRegistrationUnit = "ledger.registrationUnit"
    static let ledgerKeyProjectContact = "ledger.projectContact"
    static let ledgerKeyRegistrationDate = "ledger.registrationDate"
    static let ledgerKeyArchiveNumber = "ledger.archiveNumber"
    static let ledgerKeyClosedDate = "ledger.closedDate"
    static let ledgerKeyCaseStage = "ledger.caseStage"
    static let ledgerKeyCauseOfAction = "ledger.causeOfAction"
    static let ledgerKeyCaseSummary = "ledger.caseSummary"
    static let ledgerKeyLawyerContact = "ledger.lawyerContact"
    static let ledgerKeySheetName = "ledger.sheetName"
    static let ledgerKeyExtraNote = "ledger.extraNote"

    static let promotedLedgerKeys: [String] = [
        ledgerKeyArchiveNumber, ledgerKeyRegistrationUnit, ledgerKeyRegistrationDate,
        ledgerKeyCaseStage, ledgerKeyClosedDate, ledgerKeyCauseOfAction,
        ledgerKeyCaseSummary, ledgerKeyExtraNote, ledgerKeyProjectContact,
        ledgerKeyLawyerContact,
    ]

    var ledgerRegistrationUnit: String? {
        get {
            if let unit = registrationUnit.trimmedNonEmpty {
                return registrationUnitClosed ? "\(unit)（注销）" : unit
            }
            return ledgerValue(Self.ledgerKeyRegistrationUnit)
        }
        set {
            let parsed = CaseModelParsing.parseRegistrationUnit(newValue)
            registrationUnit = parsed.unit
            registrationUnitClosed = parsed.isClosed
            setLedgerValue(Self.ledgerKeyRegistrationUnit, nil)
        }
    }

    var ledgerProjectContact: String? {
        get { ledgerValue(Self.ledgerKeyProjectContact) }
        set { setLedgerValue(Self.ledgerKeyProjectContact, newValue) }
    }

    var ledgerRegistrationDate: String? {
        get {
            if let registrationDate {
                return XlsxReader.formatDateYMD(registrationDate)
            }
            return ledgerValue(Self.ledgerKeyRegistrationDate)
        }
        set {
            if let trimmed = newValue.trimmedNonEmpty {
                if let parsed = XlsxReader.parseDateYMD(trimmed) {
                    registrationDate = parsed
                    setLedgerValue(Self.ledgerKeyRegistrationDate, nil)
                } else {
                    registrationDate = nil
                    setLedgerValue(Self.ledgerKeyRegistrationDate, trimmed)
                }
            } else {
                registrationDate = nil
                setLedgerValue(Self.ledgerKeyRegistrationDate, nil)
            }
        }
    }

    var ledgerArchiveNumber: String? {
        get { archiveNumber.trimmedNonEmpty ?? ledgerValue(Self.ledgerKeyArchiveNumber) }
        set {
            archiveNumber = newValue.trimmedNonEmpty
            setLedgerValue(Self.ledgerKeyArchiveNumber, nil)
        }
    }

    var ledgerClosedDate: String? {
        get {
            if let current = currentProceeding {
                if let note = current.note.trimmedNonEmpty,
                   CaseModelParsing.startsWithDate(note) {
                    return note
                }
                if let closedDate = current.closedDate {
                    return XlsxReader.formatDateYMD(closedDate)
                }
                if current.closureMethod != nil, let note = current.note.trimmedNonEmpty {
                    return note
                }
            }
            return ledgerValue(Self.ledgerKeyClosedDate)
        }
        set {
            let trimmed = newValue.trimmedNonEmpty
            guard let targetIndex = currentProceedingIndex else {
                setLedgerValue(Self.ledgerKeyClosedDate, trimmed)
                return
            }
            if let trimmed {
                let parsed = CaseModelParsing.parseLeadingDate(from: trimmed)
                let method = ClosureMethod.infer(from: trimmed)
                proceedings[targetIndex].closedDate = parsed.date
                proceedings[targetIndex].closureMethod = method
                proceedings[targetIndex].note = parsed.isPlainDate ? nil : trimmed
                setLedgerValue(Self.ledgerKeyClosedDate, nil)
            } else {
                proceedings[targetIndex].closedDate = nil
                proceedings[targetIndex].closureMethod = nil
                if CaseModelParsing.startsWithDate(proceedings[targetIndex].note) {
                    proceedings[targetIndex].note = nil
                }
                setLedgerValue(Self.ledgerKeyClosedDate, nil)
            }
        }
    }

    var ledgerCaseStage: String? {
        get {
            if !proceedings.isEmpty {
                return proceedings.map(\.stage.label).joined(separator: "\n")
            }
            return ledgerValue(Self.ledgerKeyCaseStage)
        }
        set {
            guard let trimmed = newValue.trimmedNonEmpty else {
                proceedings = []
                currentProceedingID = nil
                setLedgerValue(Self.ledgerKeyCaseStage, nil)
                return
            }
            let lines = trimmed
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .components(separatedBy: "\n")
                .compactMap(\.trimmedNonEmpty)
            if lines.isEmpty {
                proceedings = []
                currentProceedingID = nil
            } else if proceedings.count == lines.count {
                // 保持既有审级 UUID 稳定，确保幂等重导入不产生虚假变更。
                for i in lines.indices {
                    proceedings[i].stage = ProceedingStage.infer(from: lines[i])
                }
                if currentProceedingID == nil || !proceedings.contains(where: { $0.id == currentProceedingID }) {
                    currentProceedingID = proceedings.last?.id
                }
            } else {
                let preservedCaseNumber = effectiveCaseNumber
                let preservedCourt = effectiveCourt
                let preservedClosedDate = currentProceeding?.closedDate
                let preservedClosureMethod = currentProceeding?.closureMethod
                let preservedNote = currentProceeding?.note
                var next = lines.map { CaseProceeding(stage: ProceedingStage.infer(from: $0)) }
                if let lastIdx = next.indices.last {
                    next[lastIdx].caseNumber = preservedCaseNumber
                    next[lastIdx].court = preservedCourt
                    next[lastIdx].closedDate = preservedClosedDate
                    next[lastIdx].closureMethod = preservedClosureMethod
                    next[lastIdx].note = preservedNote
                }
                proceedings = next
                currentProceedingID = next.last?.id
            }
            setLedgerValue(Self.ledgerKeyCaseStage, nil)
        }
    }

    var ledgerCauseOfAction: String? {
        get { causeOfAction.trimmedNonEmpty ?? ledgerValue(Self.ledgerKeyCauseOfAction) }
        set {
            causeOfAction = newValue.trimmedNonEmpty
            setLedgerValue(Self.ledgerKeyCauseOfAction, nil)
        }
    }

    var ledgerCaseSummary: String? {
        get { caseSummary.trimmedNonEmpty ?? ledgerValue(Self.ledgerKeyCaseSummary) }
        set {
            caseSummary = newValue.trimmedNonEmpty
            if businessProject.trimmedNonEmpty == nil {
                businessProject = CaseLedgerCodec.extractBusinessProject(from: caseSummary)
            }
            setLedgerValue(Self.ledgerKeyCaseSummary, nil)
        }
    }

    var ledgerLawyerContact: String? {
        get { ledgerValue(Self.ledgerKeyLawyerContact) }
        set { setLedgerValue(Self.ledgerKeyLawyerContact, newValue) }
    }

    var ledgerSheetName: String? {
        get { ledgerValue(Self.ledgerKeySheetName) }
        set { setLedgerValue(Self.ledgerKeySheetName, newValue) }
    }

    var ledgerExtraNote: String? {
        get { extraNote.trimmedNonEmpty ?? ledgerValue(Self.ledgerKeyExtraNote) }
        set {
            extraNote = newValue.trimmedNonEmpty
            setLedgerValue(Self.ledgerKeyExtraNote, nil)
        }
    }

    var hasLedgerMetadata: Bool {
        archiveNumber.trimmedNonEmpty != nil
            || registrationUnit.trimmedNonEmpty != nil
            || registrationDate != nil
            || causeOfAction.trimmedNonEmpty != nil
            || caseSummary.trimmedNonEmpty != nil
            || extraNote.trimmedNonEmpty != nil
            || businessProject.trimmedNonEmpty != nil
            || !proceedings.isEmpty
            || !handlers.isEmpty
            || (customFields?.contains { $0.key.hasPrefix("ledger.") && $0.value.trimmedNonEmpty != nil } ?? false)
    }

    mutating func applyLedgerFieldValues(_ values: [String: String]) {
        // 先写阶段再写结案时间，使结案日期/方式直接落入新合成的当前审级记录。
        if let value = values[Self.ledgerKeyArchiveNumber] { ledgerArchiveNumber = value }
        if let value = values[Self.ledgerKeyRegistrationUnit] { ledgerRegistrationUnit = value }
        if let value = values[Self.ledgerKeyRegistrationDate] { ledgerRegistrationDate = value }
        if let value = values[Self.ledgerKeyCaseStage] { ledgerCaseStage = value }
        if let value = values[Self.ledgerKeyClosedDate] { ledgerClosedDate = value }
        if let value = values[Self.ledgerKeyCauseOfAction] { ledgerCauseOfAction = value }
        if let value = values[Self.ledgerKeyCaseSummary] { ledgerCaseSummary = value }
        if let value = values[Self.ledgerKeyExtraNote] { ledgerExtraNote = value }
        if let value = values[Self.ledgerKeyProjectContact] { ledgerProjectContact = value }
        if let value = values[Self.ledgerKeyLawyerContact] { ledgerLawyerContact = value }
        if let value = values[Self.ledgerKeySheetName] { ledgerSheetName = value }
    }

    private var currentProceedingIndex: Int? {
        if let currentProceedingID,
           let idx = proceedings.firstIndex(where: { $0.id == currentProceedingID }) {
            return idx
        }
        return proceedings.indices.last
    }

    private func ledgerValue(_ key: String) -> String? {
        customFields?[key].trimmedNonEmpty
    }

    private mutating func setLedgerValue(_ key: String, _ raw: String?) {
        var fields = customFields ?? [:]
        if let trimmed = raw.trimmedNonEmpty {
            fields[key] = trimmed
        } else {
            fields.removeValue(forKey: key)
        }
        customFields = fields.isEmpty ? nil : fields
    }
}

// MARK: - Import value types

struct ParsedLedgerParty: Equatable {
    let name: String
    let role: PartyRole
    let side: PartySide
    let kind: PersonKind
    let aliases: [String]

    init(
        name: String,
        role: PartyRole,
        side: PartySide,
        kind: PersonKind,
        aliases: [String] = []
    ) {
        self.name = name
        self.role = role
        self.side = side
        self.kind = kind
        self.aliases = aliases
    }
}

struct ParsedLedgerHandler: Equatable {
    let name: String
    let phone: String?
    let lawFirm: String?
    let note: String?
    let role: CaseHandlerRole
    let kind: PersonKind
}

struct ParsedLedgerNode: Equatable {
    let title: String
    let start: Date
    let end: Date
    let includesTime: Bool
    let kind: NodeKind
    let status: NodeStatus
    let deadlineKind: DeadlineKind
    let sourceLine: String
    let isUndatedFallback: Bool
    let proceedingIndex: Int?
    let amount: Double?
    let paymentDirection: PaymentDirection?

    init(
        title: String,
        start: Date,
        end: Date,
        includesTime: Bool,
        kind: NodeKind,
        status: NodeStatus,
        deadlineKind: DeadlineKind,
        sourceLine: String,
        isUndatedFallback: Bool = false,
        proceedingIndex: Int? = nil,
        amount: Double? = nil,
        paymentDirection: PaymentDirection? = nil
    ) {
        self.title = title
        self.start = start
        self.end = end
        self.includesTime = includesTime
        self.kind = kind
        self.status = status
        self.deadlineKind = deadlineKind
        self.sourceLine = sourceLine
        self.isUndatedFallback = isUndatedFallback
        self.proceedingIndex = proceedingIndex
        self.amount = amount
        self.paymentDirection = paymentDirection
    }
}

struct LedgerImportAnomaly: Identifiable, Equatable, Hashable {
    enum Kind: String, CaseIterable, Equatable, Hashable {
        case closedMissingDate
        case blankClosedFlag
        case nonDateClosedNote
        case undatedMilestone
        case chronologySuspect
        case placeholderFiltered
        case aliasMerged
        case visibleClosedFilterMismatch

        var label: String {
            switch self {
            case .closedMissingDate: return "已结案缺结案日期"
            case .blankClosedFlag: return "是否结案为空"
            case .nonDateClosedNote: return "结案时间含非日期备注"
            case .undatedMilestone: return "重要节点缺日期"
            case .chronologySuspect: return "节点时间疑似倒挂"
            case .placeholderFiltered: return "已过滤占位符"
            case .aliasMerged: return "主体别名已归并"
            case .visibleClosedFilterMismatch: return "已结案但未隐藏"
            }
        }
    }

    let id: String
    let sheetName: String
    let rowNumber: Int
    let archiveNumber: String?
    let kind: Kind
    let field: String
    let message: String
}

enum CaseLedgerImportMode: String, CaseIterable, Identifiable {
    case mergeByKey
    case appendNew

    var id: String { rawValue }

    var label: String {
        switch self {
        case .mergeByKey: return "合并更新（按档案号/案号去重）"
        case .appendNew: return "全部追加为新案件"
        }
    }
}

struct CaseLedgerImportOptions: Equatable {
    var mode: CaseLedgerImportMode = .mergeByKey
    var ourEntityKeyword: String = ""
    var ourEntityAliases: [String] = []
    var importHandlers: Bool = true
    var createInitialNodeWhenEmpty: Bool = true
    var skipClosedCases: Bool = false
    var skipHiddenRows: Bool = false
    var replaceDemoData: Bool = false
    var referenceDate: Date = Date()
}

typealias CaseLedgerRowPlan = CaseLedgerParsedRow

struct CaseLedgerParsedRow: Identifiable, Equatable {
    let id: String
    let sheetName: String
    let rowNumber: Int
    let archiveNumber: String?
    var caseName: String
    let caseNumber: String?
    let court: String?
    let registrationUnit: String?
    let registrationUnitClosed: Bool
    let projectContact: String?
    let registrationDate: String?
    let closedDate: String?
    let caseStage: String?
    let causeOfAction: String?
    let caseSummary: String?
    var businessProject: String?
    let lawyerContact: String?
    let extraNote: String?
    let rawIsClosedFlag: Bool
    let caseStatus: CaseLifecycleStatus
    let isArchived: Bool
    let proceedings: [CaseProceeding]
    let currentProceedingIndex: Int?
    let financials: CaseFinancials?
    let riskHighlights: [String]
    let parties: [ParsedLedgerParty]
    let handlers: [ParsedLedgerHandler]
    let nodes: [ParsedLedgerNode]
    var anomalies: [LedgerImportAnomaly]
    var matchedExistingProjectID: UUID?
    var mergesIntoEarlierBatchRow: Bool
}

struct CaseLedgerImportPlan: Equatable {
    let sourceFileName: String
    let detectedOurEntity: String?
    let rows: [CaseLedgerParsedRow]
    let warnings: [String]
    let anomalies: [LedgerImportAnomaly]
    let newProjectCount: Int
    let updatedProjectCount: Int
    let archivedRowCount: Int
    let monitoringRowCount: Int
    let extractedNodeCount: Int
    let newPersonNames: [String]
    let totalHiddenRowsInWorkbook: Int
    let totalClosedRowsInWorkbook: Int
    let skippedHiddenCount: Int
    let skippedClosedCount: Int
    let options: CaseLedgerImportOptions
}

enum CaseLedgerCodec {
    static let primarySheetName = "诉讼登记"
    static let bankruptcySheetName = "破产案件登记"
    static let syntheticNodeMarker = "[台账登记]"

    static let headers: [String] = [
        "序号", "登记单位", "项目联系人", "登记日期", "档案号",
        "原告", "被告", "是否结案", "结案时间", "案件阶段",
        "重要节点", "法院", "案由", "事由", "案号", "律师及电话",
    ]

    static let columnWidths: [Double] = [
        8, 14, 18, 13, 13,
        24, 26, 10, 14, 13,
        30, 16, 20, 54, 26, 20,
    ]

    // MARK: - Party parsing

    static func effectiveOurEntityAliases(
        for keyword: String,
        customAliases: [String] = []
    ) -> [String] {
        let trimmedKeyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        var aliases: [String] = []
        var seen: Set<String> = []
        if !trimmedKeyword.isEmpty {
            seen.insert(normalizedName(trimmedKeyword))
        }
        if trimmedKeyword.contains("苏州工业设备安装"),
           seen.insert(normalizedName("苏安")).inserted {
            aliases.append("苏安")
        }
        for raw in customAliases {
            guard let trimmed = raw.trimmedNonEmpty else { continue }
            if seen.insert(normalizedName(trimmed)).inserted {
                aliases.append(trimmed)
            }
        }
        return aliases
    }

    static func parseParties(
        raw: String,
        defaultRole: PartyRole,
        ourEntityKeyword: String
    ) -> [ParsedLedgerParty] {
        parseParties(
            raw: raw,
            defaultRole: defaultRole,
            ourEntityKeyword: ourEntityKeyword,
            ourEntityAliases: [],
            canonicalizeOurEntity: false
        ).parties
    }

    static func parseParties(
        raw: String,
        defaultRole: PartyRole,
        ourEntityKeyword: String,
        ourEntityAliases: [String],
        canonicalizeOurEntity: Bool = true
    ) -> (parties: [ParsedLedgerParty], aliasMergeNotes: [String]) {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, normalized != "/", normalized != "-" else { return ([], []) }

        let effectiveAliases = effectiveOurEntityAliases(
            for: ourEntityKeyword,
            customAliases: ourEntityAliases
        )

        let lines = normalized
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var rejoined: [String] = []
        for line in lines {
            if let last = rejoined.last, shouldRejoinBrokenLine(last, line) {
                rejoined[rejoined.count - 1] += line
            } else {
                rejoined.append(line)
            }
        }

        let tokens = splitParenthesisAware(rejoined.joined(separator: "\n"))
        var parties: [ParsedLedgerParty] = []
        var aliasMergeNotes: [String] = []
        var indexByKey: [String: Int] = [:]
        for token in tokens {
            guard let parsed = parsePartyToken(
                token,
                defaultRole: defaultRole,
                ourEntityKeyword: ourEntityKeyword,
                ourEntityAliases: effectiveAliases,
                canonicalizeOurEntity: canonicalizeOurEntity
            ) else { continue }
            aliasMergeNotes.append(contentsOf: parsed.aliasNotes)
            let party = parsed.party
            let key = "\(normalizedName(party.name))|\(party.role.rawValue)"
            if let existingIdx = indexByKey[key] {
                if !party.aliases.isEmpty {
                    let existing = parties[existingIdx]
                    var mergedAliases = existing.aliases
                    for alias in party.aliases where !mergedAliases.contains(where: { normalizedName($0) == normalizedName(alias) }) {
                        mergedAliases.append(alias)
                    }
                    parties[existingIdx] = ParsedLedgerParty(
                        name: existing.name,
                        role: existing.role,
                        side: existing.side,
                        kind: existing.kind,
                        aliases: mergedAliases
                    )
                }
                continue
            }
            indexByKey[key] = parties.count
            parties.append(party)
        }
        return (parties, aliasMergeNotes)
    }

    private static func shouldRejoinBrokenLine(_ previous: String, _ next: String) -> Bool {
        let nextPrefixes = ["司", "公司", "（第三人）", "(第三人)"]
        if nextPrefixes.contains(where: { next.hasPrefix($0) }) { return true }
        let previousSuffixes = ["有限公", "股份有限", "工程技术", "发展有限", "有限责任"]
        return previousSuffixes.contains(where: { previous.hasSuffix($0) })
    }

    private static func splitParenthesisAware(_ text: String) -> [String] {
        var tokens: [String] = []
        var buffer = ""
        var depth = 0
        for character in text {
            switch character {
            case "(", "（":
                depth += 1
                buffer.append(character)
            case ")", "）":
                depth = max(0, depth - 1)
                buffer.append(character)
            case "、", ",", "，", ";", "；", "\n":
                if depth == 0 {
                    if !buffer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        tokens.append(buffer)
                    }
                    buffer = ""
                } else {
                    buffer.append(character)
                }
            default:
                buffer.append(character)
            }
        }
        if !buffer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            tokens.append(buffer)
        }
        return tokens
    }

    private static func splitTrailingEntityAlias(_ rawName: String) -> (primary: String, alias: String)? {
        let pairs: [(Character, Character)] = [("（", "）"), ("(", ")")]
        for (openChar, closeChar) in pairs where rawName.last == closeChar {
            guard let openIndex = rawName.lastIndex(of: openChar) else { continue }
            let primary = String(rawName[..<openIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            let innerStart = rawName.index(after: openIndex)
            let innerEnd = rawName.index(before: rawName.endIndex)
            guard innerStart < innerEnd else { continue }
            let inner = String(rawName[innerStart..<innerEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard primary.count >= 4, inner.count >= 4 else { continue }
            let roleTokens = ["第三人", "原告", "被告", "申请人", "被申请人", "注销", "代理", "挂靠"]
            if roleTokens.contains(where: { inner.contains($0) }) { continue }
            let entitySuffixes = ["公司", "集团", "厂", "院", "部", "中心", "事务所", "合作社"]
            if entitySuffixes.contains(where: { inner.hasSuffix($0) }) {
                return (primary, inner)
            }
        }
        return nil
    }

    private static func parsePartyToken(
        _ rawToken: String,
        defaultRole: PartyRole,
        ourEntityKeyword: String,
        ourEntityAliases: [String],
        canonicalizeOurEntity: Bool
    ) -> (party: ParsedLedgerParty, aliasNotes: [String])? {
        var name = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }

        for prefix in ["原告：", "原告:", "被告：", "被告:"] where name.hasPrefix(prefix) {
            name.removeFirst(prefix.count)
            name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var isThirdParty = false
        for prefix in ["第三人：", "第三人:", "第三人 ", "第三人、", "（第三人）", "(第三人)"]
        where name.hasPrefix(prefix) {
            name.removeFirst(prefix.count)
            name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            isThirdParty = true
            break
        }
        // 仅在紧贴我方主体/简称（如「第三人苏安」）时剥离无分隔符的「第三人」前缀，
        // 绝不误伤「第三人民医院」「第三人民法院」「第三人寿」等含「第三人」的机构名。
        if !isThirdParty, name.hasPrefix("第三人"), !name.hasPrefix("第三人民") {
            let trimmedKeyword = ourEntityKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
            let remainder = String(name.dropFirst("第三人".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if remainder.count >= 2,
               !trimmedKeyword.isEmpty,
               !name.localizedCaseInsensitiveContains(trimmedKeyword),
               isOurEntity(name: remainder, keyword: trimmedKeyword, aliases: ourEntityAliases) {
                name = remainder
                isThirdParty = true
            }
        }
        for suffix in ["（第三人）", "(第三人)"] where name.hasSuffix(suffix) {
            name.removeLast(suffix.count)
            name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            isThirdParty = true
        }
        guard !name.isEmpty else { return nil }

        var aliases: [String] = []
        var aliasNotes: [String] = []

        if let split = splitTrailingEntityAlias(name) {
            name = split.primary
            aliases.append(split.alias)
            aliasNotes.append("主体「\(split.primary)」识别括号别名「\(split.alias)」")
        }

        let trimmedKeyword = ourEntityKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let matchedOurEntity = isOurEntity(name: name, keyword: trimmedKeyword, aliases: ourEntityAliases)
        if canonicalizeOurEntity,
           !trimmedKeyword.isEmpty,
           matchedOurEntity,
           normalizedName(name) != normalizedName(trimmedKeyword),
           ourEntityAliases.contains(where: { normalizedName($0) == normalizedName(name) }) {
            let originalAlias = name
            name = trimmedKeyword
            if !aliases.contains(where: { normalizedName($0) == normalizedName(originalAlias) }) {
                aliases.append(originalAlias)
            }
            aliasNotes.append("主体别名「\(originalAlias)」已归并至「\(trimmedKeyword)」")
        }

        let role = isThirdParty ? PartyRole.thirdParty : defaultRole
        let kind = isOrganization(name) ? PersonKind.legalEntity : PersonKind.natural
        let side: PartySide
        if matchedOurEntity {
            side = .ours
        } else if role == .thirdParty {
            side = .other
        } else {
            side = .opposing
        }
        return (ParsedLedgerParty(name: name, role: role, side: side, kind: kind, aliases: aliases), aliasNotes)
    }

    private static func isOrganization(_ name: String) -> Bool {
        let markers = [
            "公司", "集团", "分公司", "中心", "事务所", "研究院", "设计院", "医院",
            "法院", "局", "部", "厂", "合作社", "委员会", "政府", "银行", "学校",
            "大学", "酒店", "经营部", "服务部", "工作室", "合伙", "协会", "学会",
            "基金", "信托", "苏安",
        ]
        if markers.contains(where: { name.contains($0) }) { return true }
        return name.count >= 6
            && ["企业", "工程", "科技", "建设"].contains(where: { name.contains($0) })
    }

    private static func isOurEntity(name: String, keyword: String, aliases: [String] = []) -> Bool {
        let trimmedKeyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKeyword.isEmpty else { return false }
        if name.localizedCaseInsensitiveContains(trimmedKeyword) { return true }
        if name.count >= 2, trimmedKeyword.localizedCaseInsensitiveContains(name) { return true }
        let normalizedTarget = normalizedName(name)
        if aliases.contains(where: { normalizedName($0) == normalizedTarget }) { return true }
        if trimmedKeyword.contains("苏州工业设备安装"), name.contains("苏安") { return true }
        if name.contains("苏州工业设备安装"), trimmedKeyword.contains("苏安") { return true }
        return false
    }

    // MARK: - Milestone parsing

    static func parseImportantNodes(
        raw: String,
        fallbackDate: Date,
        isClosed: Bool,
        referenceDate: Date = Date(),
        calendar: Calendar = .current,
        defaultDirection: PaymentDirection? = nil,
        proceedings: [CaseProceeding] = [],
        currentProceedingIndex: Int? = nil
    ) -> [ParsedLedgerNode] {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        return lines.map { line in
            if let node = parseDatedMilestone(
                line,
                isClosed: isClosed,
                referenceDate: referenceDate,
                calendar: calendar,
                defaultDirection: defaultDirection,
                proceedings: proceedings,
                currentProceedingIndex: currentProceedingIndex
            ) {
                return node
            }
            let day = calendar.startOfDay(for: fallbackDate)
            let title = line
            let payment = parsePaymentAmount(from: title, defaultDirection: defaultDirection)
            let procIdx = inferProceedingIndex(
                forNodeTitle: title,
                proceedings: proceedings,
                currentProceedingIndex: currentProceedingIndex
            )
            return ParsedLedgerNode(
                title: title,
                start: day,
                end: day,
                includesTime: false,
                kind: .task,
                status: status(
                    title: title,
                    start: day,
                    isClosed: isClosed,
                    referenceDate: referenceDate,
                    calendar: calendar
                ),
                deadlineKind: .planned,
                sourceLine: line,
                isUndatedFallback: true,
                proceedingIndex: procIdx,
                amount: payment?.amount,
                paymentDirection: payment?.direction
            )
        }
    }

    private static let chineseDateRegex = try? NSRegularExpression(
        pattern: #"^\s*(\d{4})\s*年\s*(\d{1,2})\s*月\s*(\d{1,2})\s*日?\s*(?:(上午|下午|中午|晚上)\s*)?(?:(\d{1,2})\s*(?:[:：时点]\s*(\d{1,2})?\s*分?))?"#,
        options: []
    )
    private static let compactDateRegex = try? NSRegularExpression(
        pattern: #"^\s*(20\d{2})(0[1-9]|1[0-2])(0[1-9]|[12]\d|3[01])"#,
        options: []
    )
    private static let monthEndRegex = try? NSRegularExpression(
        pattern: #"^\s*(20\d{2})(0[1-9]|1[0-2])\s*底"#,
        options: []
    )
    private static let slashDateRegex = try? NSRegularExpression(
        pattern: #"^\s*(20\d{2})[/-](\d{1,2})[/-](\d{1,2})"#,
        options: []
    )
    private static let nodePaymentAmountRegex = try? NSRegularExpression(
        pattern: #"([0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\s*\.\s*([0-9]+))?\s*(万元|万|元)"#,
        options: []
    )

    private static func firstRegexMatch(
        _ regex: NSRegularExpression?,
        in line: String
    ) -> (match: NSTextCheckingResult, groups: [String?])? {
        guard let regex,
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let groups = captureGroups(match: match, regex: regex, text: line) else { return nil }
        return (match, groups)
    }

    private static func parseDatedMilestone(
        _ line: String,
        isClosed: Bool,
        referenceDate: Date,
        calendar: Calendar,
        defaultDirection: PaymentDirection?,
        proceedings: [CaseProceeding],
        currentProceedingIndex: Int?
    ) -> ParsedLedgerNode? {
        let parsed: (match: NSTextCheckingResult, date: Date, includesTime: Bool)? = {
            if let (match, g) = firstRegexMatch(chineseDateRegex, in: line),
               let y = g[0].flatMap(Int.init), let m = g[1].flatMap(Int.init), let d = g[2].flatMap(Int.init) {
                let rawHour = g[4].flatMap(Int.init)
                var hour = rawHour ?? 0
                if let meridiem = g[3], ["下午", "晚上", "中午"].contains(meridiem), (1...11).contains(hour) {
                    hour += 12
                }
                let includesTime = rawHour != nil
                guard let date = validDate(
                    year: y, month: m, day: d,
                    hour: includesTime ? hour : 0,
                    minute: includesTime ? (g[5].flatMap(Int.init) ?? 0) : 0,
                    calendar: calendar
                ) else { return nil }
                return (match, date, includesTime)
            }
            for regex in [compactDateRegex, slashDateRegex] {
                if let (match, g) = firstRegexMatch(regex, in: line),
                   let y = g[0].flatMap(Int.init), let m = g[1].flatMap(Int.init), let d = g[2].flatMap(Int.init),
                   let date = validDate(year: y, month: m, day: d, hour: 0, minute: 0, calendar: calendar) {
                    return (match, calendar.startOfDay(for: date), false)
                }
            }
            if let (match, g) = firstRegexMatch(monthEndRegex, in: line),
               let y = g[0].flatMap(Int.init), let m = g[1].flatMap(Int.init),
               let firstOfMonth = calendar.date(from: DateComponents(year: y, month: m, day: 1)),
               let dayRange = calendar.range(of: .day, in: .month, for: firstOfMonth),
               let date = validDate(year: y, month: m, day: dayRange.count, hour: 0, minute: 0, calendar: calendar) {
                return (match, calendar.startOfDay(for: date), false)
            }
            return nil
        }()
        guard let parsed else { return nil }
        return makeMilestone(
            line: line,
            match: parsed.match,
            date: parsed.date,
            includesTime: parsed.includesTime,
            isClosed: isClosed,
            referenceDate: referenceDate,
            calendar: calendar,
            defaultDirection: defaultDirection,
            proceedings: proceedings,
            currentProceedingIndex: currentProceedingIndex
        )
    }

    private static func makeMilestone(
        line: String,
        match: NSTextCheckingResult,
        date: Date,
        includesTime: Bool,
        isClosed: Bool,
        referenceDate: Date,
        calendar: Calendar,
        defaultDirection: PaymentDirection?,
        proceedings: [CaseProceeding],
        currentProceedingIndex: Int?
    ) -> ParsedLedgerNode {
        let suffix: String
        if let range = Range(match.range, in: line) {
            suffix = String(line[range.upperBound...])
        } else {
            suffix = ""
        }
        let title: String
        if suffix.hasPrefix("｜") {
            let literal = String(suffix.dropFirst())
            title = literal.isEmpty ? "重要节点" : literal
        } else {
            title = cleanedTitle(suffix)
        }
        let start = includesTime ? date : calendar.startOfDay(for: date)
        let payment = parsePaymentAmount(from: title, defaultDirection: defaultDirection)
        let procIdx = inferProceedingIndex(
            forNodeTitle: title,
            proceedings: proceedings,
            currentProceedingIndex: currentProceedingIndex
        )
        return ParsedLedgerNode(
            title: title,
            start: start,
            end: start,
            includesTime: includesTime,
            kind: .milestone,
            status: status(
                title: title,
                start: start,
                isClosed: isClosed,
                referenceDate: referenceDate,
                calendar: calendar
            ),
            deadlineKind: deadlineKind(for: title),
            sourceLine: line,
            isUndatedFallback: false,
            proceedingIndex: procIdx,
            amount: payment?.amount,
            paymentDirection: payment?.direction
        )
    }

    static func parsePaymentAmount(
        from title: String,
        defaultDirection: PaymentDirection?
    ) -> (amount: Double, direction: PaymentDirection?)? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let (match, g) = firstRegexMatch(nodePaymentAmountRegex, in: trimmed),
              let wholeStr = g[0]?.replacingOccurrences(of: ",", with: ""),
              let unit = g[2] else { return nil }
        let matchedFullTitle = match.range.length == trimmed.utf16.count
        let paymentKeywords = ["付", "还", "收", "款", "执行款", "补偿", "赔偿", "违约金", "保证金", "利息", "费", "退"]
        guard matchedFullTitle || paymentKeywords.contains(where: { trimmed.contains($0) }) else {
            return nil
        }
        let numString = g[1].map { "\(wholeStr).\($0)" } ?? wholeStr
        guard var value = Double(numString), value.isFinite, value > 0 else { return nil }
        if unit == "万" || unit == "万元" {
            value *= 10_000.0
        }
        let direction: PaymentDirection?
        if trimmed.contains("收款") || trimmed.contains("收回") || trimmed.contains("回款") || trimmed.contains("退费") {
            direction = .receivable
        } else if trimmed.contains("我方付") || trimmed.contains("苏安付") {
            direction = .payable
        } else if trimmed.contains("对方付") {
            direction = .receivable
        } else {
            direction = defaultDirection
        }
        return (value, direction)
    }

    private static func inferProceedingIndex(
        forNodeTitle title: String,
        proceedings: [CaseProceeding],
        currentProceedingIndex: Int?
    ) -> Int? {
        guard !proceedings.isEmpty else { return nil }
        if proceedings.count == 1 { return 0 }

        func firstIndex(of stages: [ProceedingStage]) -> Int? {
            proceedings.firstIndex(where: { stages.contains($0.stage) })
        }
        func lastIndex(of stages: [ProceedingStage]) -> Int? {
            proceedings.lastIndex(where: { stages.contains($0.stage) })
        }

        if title.contains("二审") || title.contains("上诉") {
            if let idx = lastIndex(of: [.secondInstance]) { return idx }
        }
        if title.contains("再审") || title.contains("重审") || title.contains("抗诉") {
            if let idx = lastIndex(of: [.retrial]) { return idx }
        }
        if title.contains("恢复执行") || title.contains("二次执行") {
            if let idx = lastIndex(of: [.resumedExecution]) { return idx }
        }
        if title.contains("执行异议") {
            if let idx = lastIndex(of: [.executionObjection]) { return idx }
        }
        if title.contains("执行") || title.contains("终本") {
            if let idx = lastIndex(of: [.firstExecution, .resumedExecution]) { return idx }
        }
        if title.contains("仲裁") {
            if let idx = lastIndex(of: [.arbitration, .laborArbitration]) { return idx }
        }
        if title.contains("保全") || title.contains("查封") || title.contains("解封") {
            if let idx = firstIndex(of: [.preLitigationPreservation]) { return idx }
        }
        if title.contains("申报债权") || title.contains("破产") {
            if let idx = lastIndex(of: [.bankruptcyClaim]) { return idx }
        }
        if title.contains("一审") {
            if let idx = firstIndex(of: [.firstInstance]) { return idx }
        }

        // 通用庭审/判决/调解/撤诉/立案优先关联实质审理审级（而非保全程序）
        let trialKeywords = ["开庭", "判决", "调解", "撤诉", "立案", "用印", "和解", "付款", "支付"]
        if trialKeywords.contains(where: { title.contains($0) }) {
            if let idx = firstIndex(of: [.firstInstance, .arbitration, .laborArbitration, .secondInstance, .retrial]) {
                return idx
            }
        }
        return currentProceedingIndex ?? (proceedings.count - 1)
    }

    private static func cleanedTitle(_ suffix: String) -> String {
        var title = suffix.trimmingCharacters(in: .whitespacesAndNewlines)
        while let first = title.first, "，,：:、-—。.".contains(first) {
            title.removeFirst()
            title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return title.isEmpty ? "重要节点" : title
    }

    private static func deadlineKind(for title: String) -> DeadlineKind {
        let keywords = ["开庭", "举证", "上诉", "答辩", "申报债权", "听证", "质证", "期限"]
        return keywords.contains(where: { title.contains($0) }) ? .statutory : .planned
    }

    private static func status(
        title: String,
        start: Date,
        isClosed: Bool,
        referenceDate: Date,
        calendar: Calendar
    ) -> NodeStatus {
        if title.contains("未开") || title.contains("取消") { return .skipped }
        if start < calendar.startOfDay(for: referenceDate) { return .done }
        if title.contains("暂未") || title.contains("待") { return .waiting }
        let doneKeywords = [
            "判决", "裁定", "撤诉", "撤回", "调解书", "调解结案", "收到", "已付款",
            "完成付款", "用印", "立案", "支付", "达成和解", "签订", "付执行款", "撤诉解封",
        ]
        if isClosed || doneKeywords.contains(where: { title.contains($0) }) { return .done }
        return .notStarted
    }

    private static func validDate(
        year: Int,
        month: Int,
        day: Int,
        hour: Int,
        minute: Int,
        calendar: Calendar
    ) -> Date? {
        guard (1900...2100).contains(year),
              (1...12).contains(month),
              (1...31).contains(day),
              (0...23).contains(hour),
              (0...59).contains(minute) else { return nil }
        guard let date = calendar.date(from: DateComponents(
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: 0
        )) else { return nil }
        let check = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        guard check.year == year,
              check.month == month,
              check.day == day,
              check.hour == hour,
              check.minute == minute else { return nil }
        return date
    }

    private static func captureGroups(
        match: NSTextCheckingResult,
        regex: NSRegularExpression,
        text: String
    ) -> [String?]? {
        guard regex.numberOfCaptureGroups > 0 else { return [] }
        var groups: [String?] = []
        for index in 1...regex.numberOfCaptureGroups {
            if let range = Range(match.range(at: index), in: text) {
                groups.append(String(text[range]))
            } else {
                groups.append(nil)
            }
        }
        return groups
    }

    // MARK: - Entity detection

    static func detectDefaultOurEntity(in workbook: XlsxWorkbook) -> String? {
        var rowCounts: [String: Int] = [:]
        var firstSeen: [String: Int] = [:]
        var nextOrder = 0
        var totalRows = 0

        for sheet in workbook.sheets {
            guard let layout = ledgerLayout(for: sheet) else { continue }
            for row in sheet.rows where row.rowNumber > layout.headerRowNumber {
                guard hasLedgerContent(row: row, layout: layout) else { continue }
                totalRows += 1
                let plaintiffs = parseParties(
                    raw: row.text(layout.columns["原告"] ?? "F"),
                    defaultRole: .plaintiff,
                    ourEntityKeyword: ""
                )
                let defendants = parseParties(
                    raw: row.text(layout.columns["被告"] ?? "G"),
                    defaultRole: .defendant,
                    ourEntityKeyword: ""
                )
                var namesInRow: Set<String> = []
                for party in plaintiffs + defendants where party.kind != .natural {
                    namesInRow.insert(party.name)
                }
                for name in namesInRow {
                    if firstSeen[name] == nil {
                        firstSeen[name] = nextOrder
                        nextOrder += 1
                    }
                    rowCounts[name, default: 0] += 1
                }
            }
        }

        guard totalRows > 0, let top = rowCounts.max(by: { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value < rhs.value }
            return (firstSeen[lhs.key] ?? Int.max) > (firstSeen[rhs.key] ?? Int.max)
        }) else {
            return nil
        }
        guard top.value >= 2, Double(top.value) / Double(totalRows) >= 0.2 else { return nil }
        return top.key
    }

    // MARK: - Import planning

    static func planImport(
        workbook: XlsxWorkbook,
        fileName: String,
        existingData: AppData,
        options: CaseLedgerImportOptions
    ) -> CaseLedgerImportPlan {
        let calendar = Calendar.current
        let detected = detectDefaultOurEntity(in: workbook)
        let trimmedKeyword = options.ourEntityKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveKeyword = trimmedKeyword.isEmpty ? (detected ?? "") : trimmedKeyword
        let effectiveAliases = effectiveOurEntityAliases(
            for: effectiveKeyword,
            customAliases: options.ourEntityAliases
        )

        var warnings: [String] = []
        var rows: [CaseLedgerParsedRow] = []
        var skippedBlankRows = 0
        var recognizedAnySheet = false
        var totalHiddenRowsInWorkbook = 0
        var totalClosedRowsInWorkbook = 0
        var skippedHiddenCount = 0
        var skippedClosedCount = 0

        let effectiveExistingData = options.replaceDemoData
            ? AppData.dataByRemovingBuiltInDemoProjects(existingData)
            : existingData
        let matchIndex = LedgerMatchIndex(data: effectiveExistingData)

        var knownPersonKeys: Set<String> = []
        for person in effectiveExistingData.persons {
            let key = normalizedName(person.name)
            if !key.isEmpty { knownPersonKeys.insert(key) }
            for alias in person.aliases {
                let aliasKey = normalizedName(alias)
                if !aliasKey.isEmpty { knownPersonKeys.insert(aliasKey) }
            }
        }
        var newPersonNames: [String] = []

        func registerPersonNameIfNew(_ name: String, aliases: [String] = []) {
            let key = normalizedName(name)
            guard !key.isEmpty else { return }
            if knownPersonKeys.insert(key).inserted {
                newPersonNames.append(name)
            }
            for alias in aliases {
                let aliasKey = normalizedName(alias)
                if !aliasKey.isEmpty {
                    knownPersonKeys.insert(aliasKey)
                }
            }
        }

        for sheet in workbook.sheets {
            guard let layout = ledgerLayout(for: sheet) else { continue }
            recognizedAnySheet = true
            if layout.missingHeaders > 0 {
                warnings.append("工作表「\(sheet.name)」表头不完整，已按标准列序回退读取。")
            }

            let closedColumn = layout.columns["是否结案"] ?? "H"
            let sheetHasHiddenClosedRows = sheet.rows.contains { row in
                row.rowNumber > layout.headerRowNumber
                    && hasLedgerContent(row: row, layout: layout)
                    && row.isHidden
                    && row.text(closedColumn).trimmingCharacters(in: .whitespacesAndNewlines) == "是"
            }

            for row in sheet.rows where row.rowNumber > layout.headerRowNumber {
                guard hasLedgerContent(row: row, layout: layout) else {
                    skippedBlankRows += 1
                    continue
                }

                let archiveNumber = row.text(layout.columns["档案号"] ?? "E").trimmedNonEmpty
                let caseNumber = row.text(layout.columns["案号"] ?? "O").trimmedNonEmpty
                let registrationDate = normalizedDateText(row.text(layout.columns["登记日期"] ?? "D"))
                let rawClosedDateCell = row.text(layout.columns["结案时间"] ?? "I")
                let closedDate = normalizedDateText(rawClosedDateCell)
                let rawClosedFlagText = row.text(closedColumn).trimmingCharacters(in: .whitespacesAndNewlines)
                let rawIsClosedFlag = rawClosedFlagText == "是"
                let fallbackDate = registrationDate.flatMap { XlsxReader.parseDateYMD($0, calendar: calendar) }
                    ?? options.referenceDate

                if row.isHidden {
                    totalHiddenRowsInWorkbook += 1
                }
                if rawIsClosedFlag {
                    totalClosedRowsInWorkbook += 1
                }
                if options.skipHiddenRows, row.isHidden {
                    skippedHiddenCount += 1
                    continue
                }
                if options.skipClosedCases, rawIsClosedFlag {
                    skippedClosedCount += 1
                    continue
                }

                var rowAnomalies: [LedgerImportAnomaly] = []
                func appendAnomaly(kind: LedgerImportAnomaly.Kind, field: String, message: String) {
                    let seq = rowAnomalies.count + 1
                    rowAnomalies.append(LedgerImportAnomaly(
                        id: "\(sheet.name)#\(row.rowNumber)-\(kind.rawValue)-\(seq)",
                        sheetName: sheet.name,
                        rowNumber: row.rowNumber,
                        archiveNumber: archiveNumber,
                        kind: kind,
                        field: field,
                        message: message
                    ))
                }

                // H / I / hidden 异常扫描
                if rawClosedFlagText.isEmpty {
                    appendAnomaly(
                        kind: .blankClosedFlag,
                        field: "是否结案",
                        message: "第 \(row.rowNumber) 行「是否结案」为空，暂按在办导入，请核对。"
                    )
                }
                if rawIsClosedFlag, closedDate == nil {
                    appendAnomaly(
                        kind: .closedMissingDate,
                        field: "结案时间",
                        message: "第 \(row.rowNumber) 行标记为已结案但未填写结案时间。"
                    )
                }
                if let closedDate {
                    let parsedClosed = CaseModelParsing.parseLeadingDate(from: closedDate, calendar: calendar)
                    if !parsedClosed.isPlainDate {
                        appendAnomaly(
                            kind: .nonDateClosedNote,
                            field: "结案时间",
                            message: "第 \(row.rowNumber) 行结案时间包含非纯日期备注：\(closedDate)"
                        )
                    }
                }
                if sheetHasHiddenClosedRows, rawIsClosedFlag, !row.isHidden {
                    appendAnomaly(
                        kind: .visibleClosedFilterMismatch,
                        field: "是否结案",
                        message: "第 \(row.rowNumber) 行标记已结案但未在 Excel 中隐藏（与其他已结案隐藏行口径不一致）。"
                    )
                }

                // 登记单位（剥离注销标记，多行拆分至备注）
                let rawUnitText = row.text(layout.columns["登记单位"] ?? "B")
                let parsedUnit = parseRegistrationUnitCell(rawUnitText)
                let rawQNote = row.text("Q").trimmedNonEmpty
                let combinedExtraNote = mergeNotes(parsedUnit.extraLines, rawQNote)

                let court = row.text(layout.columns["法院"] ?? "L").trimmedNonEmpty
                let causeOfAction = normalizeCauseOfAction(row.text(layout.columns["案由"] ?? "M"))
                let caseStage = row.text(layout.columns["案件阶段"] ?? "J").trimmedNonEmpty
                let summaryCol = layout.columns["事由"] ?? "N"
                let caseSummary = row.text(summaryCol).trimmedNonEmpty
                let riskHighlights = row.redHighlights(summaryCol)
                let businessProject = extractBusinessProject(from: caseSummary)

                // 结构化多审级解析
                let parsedProcs = parseProceedings(
                    stageRaw: caseStage,
                    caseNumberRaw: caseNumber,
                    courtRaw: court,
                    registrationDate: registrationDate.flatMap { XlsxReader.parseDateYMD($0, calendar: calendar) },
                    closedDateRaw: closedDate,
                    isClosed: rawIsClosedFlag,
                    calendar: calendar
                )

                // 阶段感知当事人角色 + 实体别名归一化
                let (defaultFRole, defaultGRole) = defaultPartyRoles(
                    for: parsedProcs.proceedings,
                    caseStageRaw: caseStage
                )
                let parsedF = parseParties(
                    raw: row.text(layout.columns["原告"] ?? "F"),
                    defaultRole: defaultFRole,
                    ourEntityKeyword: effectiveKeyword,
                    ourEntityAliases: effectiveAliases,
                    canonicalizeOurEntity: true
                )
                let parsedG = parseParties(
                    raw: row.text(layout.columns["被告"] ?? "G"),
                    defaultRole: defaultGRole,
                    ourEntityKeyword: effectiveKeyword,
                    ourEntityAliases: effectiveAliases,
                    canonicalizeOurEntity: true
                )
                let parties = parsedF.parties + parsedG.parties
                for note in parsedF.aliasMergeNotes + parsedG.aliasMergeNotes {
                    appendAnomaly(kind: .aliasMerged, field: "当事人", message: note)
                }

                // 标的与财务解析
                let direction = inferPaymentDirection(from: parties)
                let financials = parseFinancials(from: caseSummary, direction: direction)

                // 重要节点解析（先按未结案解析以识别未来未付分期，再据此确定三态 caseStatus）
                let rawImportantText = row.text(layout.columns["重要节点"] ?? "K")
                let initialNodes = parseImportantNodes(
                    raw: rawImportantText,
                    fallbackDate: fallbackDate,
                    isClosed: false,
                    referenceDate: options.referenceDate,
                    calendar: calendar,
                    defaultDirection: direction,
                    proceedings: parsedProcs.proceedings,
                    currentProceedingIndex: parsedProcs.currentIndex
                )

                let startOfReferenceDay = calendar.startOfDay(for: options.referenceDate)
                let hasFutureUnpaidInstallment = initialNodes.contains { node in
                    !node.isUndatedFallback
                        && node.amount != nil
                        && node.start >= startOfReferenceDay
                        && node.status != .done
                        && node.status != .skipped
                }
                let caseStatus: CaseLifecycleStatus
                if caseStage?.contains("履行中") == true
                    || (rawIsClosedFlag && hasFutureUnpaidInstallment) {
                    caseStatus = .monitoring
                } else if rawIsClosedFlag {
                    caseStatus = .closed
                } else {
                    caseStatus = .active
                }
                let isArchived = caseStatus.isArchivedEquivalent

                let nodes: [ParsedLedgerNode]
                if caseStatus == .closed {
                    nodes = parseImportantNodes(
                        raw: rawImportantText,
                        fallbackDate: fallbackDate,
                        isClosed: true,
                        referenceDate: options.referenceDate,
                        calendar: calendar,
                        defaultDirection: direction,
                        proceedings: parsedProcs.proceedings,
                        currentProceedingIndex: parsedProcs.currentIndex
                    )
                } else {
                    nodes = initialNodes
                }

                // K 列异常扫描：缺日期节点 & 日期倒挂
                var previousDated: (day: Date, line: String)? = nil
                for node in nodes {
                    if node.isUndatedFallback {
                        appendAnomaly(
                            kind: .undatedMilestone,
                            field: "重要节点",
                            message: "第 \(row.rowNumber) 行重要节点缺少日期，已暂挂登记日期：\(node.sourceLine)"
                        )
                    } else {
                        let currentDay = calendar.startOfDay(for: node.start)
                        if let prev = previousDated, currentDay < prev.day {
                            appendAnomaly(
                                kind: .chronologySuspect,
                                field: "重要节点",
                                message: "第 \(row.rowNumber) 行重要节点日期倒挂：「\(prev.line)」晚于后续「\(node.sourceLine)」"
                            )
                        }
                        previousDated = (currentDay, node.sourceLine)
                    }
                }

                // 经办人（C 项目联系人 / P 律师及电话）解析与占位符过滤
                let rawContactCell = row.text(layout.columns["项目联系人"] ?? "C").trimmedNonEmpty
                let rawLawyerCell = row.text(layout.columns["律师及电话"] ?? "P").trimmedNonEmpty
                if let rawContactCell, isPlaceholderToken(rawContactCell) {
                    appendAnomaly(
                        kind: .placeholderFiltered,
                        field: "项目联系人",
                        message: "第 \(row.rowNumber) 行项目联系人占位符「\(rawContactCell)」已过滤。"
                    )
                }
                if let rawLawyerCell, isPlaceholderToken(rawLawyerCell) {
                    appendAnomaly(
                        kind: .placeholderFiltered,
                        field: "律师及电话",
                        message: "第 \(row.rowNumber) 行律师及电话占位符「\(rawLawyerCell)」已过滤。"
                    )
                }

                let sanitizedProjectContact = rawContactCell.flatMap { isPlaceholderToken($0) ? nil : $0 }
                let sanitizedLawyerContact = rawLawyerCell.flatMap { isPlaceholderToken($0) ? nil : $0 }

                var parsedHandlers: [ParsedLedgerHandler] = []
                if options.importHandlers {
                    var seenHandlers: Set<String> = []
                    for contact in CaseModelParsing.parseContacts(raw: sanitizedProjectContact, defaultRole: .internalContact) {
                        let key = "\(normalizedName(contact.name))|\(contact.role.rawValue)"
                        if seenHandlers.insert(key).inserted {
                            parsedHandlers.append(ParsedLedgerHandler(
                                name: contact.name,
                                phone: contact.phone,
                                lawFirm: contact.lawFirm,
                                note: contact.note,
                                role: contact.role,
                                kind: .internalContact
                            ))
                        }
                    }
                    for lawyer in CaseModelParsing.parseContacts(raw: sanitizedLawyerContact, defaultRole: .ourLawyer) {
                        let key = "\(normalizedName(lawyer.name))|\(lawyer.role.rawValue)"
                        if seenHandlers.insert(key).inserted {
                            parsedHandlers.append(ParsedLedgerHandler(
                                name: lawyer.name,
                                phone: lawyer.phone,
                                lawFirm: lawyer.lawFirm,
                                note: lawyer.note,
                                role: lawyer.role,
                                kind: .lawyer
                            ))
                        }
                    }
                }

                let caseName = synthesizeCaseName(
                    parties: parties,
                    causeOfAction: causeOfAction,
                    caseStage: caseStage,
                    caseSummary: caseSummary,
                    businessProject: businessProject,
                    archiveNumber: archiveNumber,
                    rowNumber: row.rowNumber
                )

                rows.append(CaseLedgerParsedRow(
                    id: "\(sheet.name)#\(row.rowNumber)",
                    sheetName: sheet.name,
                    rowNumber: row.rowNumber,
                    archiveNumber: archiveNumber,
                    caseName: caseName,
                    caseNumber: caseNumber,
                    court: court,
                    registrationUnit: parsedUnit.unit,
                    registrationUnitClosed: parsedUnit.isClosed,
                    projectContact: sanitizedProjectContact,
                    registrationDate: registrationDate,
                    closedDate: closedDate,
                    caseStage: caseStage,
                    causeOfAction: causeOfAction,
                    caseSummary: caseSummary,
                    businessProject: businessProject,
                    lawyerContact: sanitizedLawyerContact,
                    extraNote: combinedExtraNote,
                    rawIsClosedFlag: rawIsClosedFlag,
                    caseStatus: caseStatus,
                    isArchived: isArchived,
                    proceedings: parsedProcs.proceedings,
                    currentProceedingIndex: parsedProcs.currentIndex,
                    financials: financials,
                    riskHighlights: riskHighlights,
                    parties: parties,
                    handlers: parsedHandlers,
                    nodes: nodes,
                    anomalies: rowAnomalies,
                    matchedExistingProjectID: nil,
                    mergesIntoEarlierBatchRow: false
                ))

                for party in parties {
                    registerPersonNameIfNew(party.name, aliases: party.aliases)
                }
                if options.importHandlers {
                    for handler in parsedHandlers {
                        registerPersonNameIfNew(handler.name)
                    }
                }
            }
        }

        // 同批次关联案号反查所属项目（如执行异议之诉事由引用主案案号）
        var projectByNormalizedDocket: [String: String] = [:]
        for row in rows {
            guard let bp = row.businessProject.trimmedNonEmpty else { continue }
            for proc in row.proceedings {
                if let cn = proc.caseNumber.trimmedNonEmpty {
                    let norm = normalizedDocketKey(cn)
                    if !norm.isEmpty, projectByNormalizedDocket[norm] == nil {
                        projectByNormalizedDocket[norm] = bp
                    }
                }
            }
        }
        if !projectByNormalizedDocket.isEmpty {
            for index in rows.indices where rows[index].businessProject == nil {
                guard let summary = rows[index].caseSummary else { continue }
                for referencedDocket in extractDocketReferences(from: summary) {
                    let norm = normalizedDocketKey(referencedDocket)
                    if let inherited = projectByNormalizedDocket[norm] {
                        rows[index].businessProject = inherited
                        break
                    }
                }
            }
        }

        rows = disambiguatingCaseNames(rows)

        var seenArchiveNumbers: Set<String> = []
        var seenCaseNumbers: Set<String> = []
        var seenNamesAndDates: Set<String> = []
        for index in rows.indices {
            let row = rows[index]
            let matchedID: UUID?
            if options.mode == .appendNew {
                matchedID = nil
            } else {
                matchedID = matchIndex.match(
                    archiveNumber: row.archiveNumber,
                    caseNumber: row.caseNumber,
                    caseName: row.caseName,
                    registrationDate: row.registrationDate
                )
            }

            let rowCaseNumbers = splitNonEmptyLines(row.caseNumber)
            var mergesIntoEarlierBatchRow = false
            if options.mode == .mergeByKey, matchedID == nil {
                if let archiveNumber = row.archiveNumber, !archiveNumber.isEmpty {
                    mergesIntoEarlierBatchRow = seenArchiveNumbers.contains(archiveNumber)
                } else if !rowCaseNumbers.isEmpty {
                    mergesIntoEarlierBatchRow = rowCaseNumbers.contains(where: { seenCaseNumbers.contains($0) })
                } else {
                    mergesIntoEarlierBatchRow = seenNamesAndDates.contains(
                        LedgerMatchIndex.nameDateKey(row.caseName, row.registrationDate)
                    )
                }
            }
            if options.mode == .mergeByKey {
                if let archiveNumber = row.archiveNumber, !archiveNumber.isEmpty {
                    seenArchiveNumbers.insert(archiveNumber)
                } else if !rowCaseNumbers.isEmpty {
                    for cn in rowCaseNumbers { seenCaseNumbers.insert(cn) }
                } else {
                    seenNamesAndDates.insert(
                        LedgerMatchIndex.nameDateKey(row.caseName, row.registrationDate)
                    )
                }
            }
            rows[index].matchedExistingProjectID = matchedID
            rows[index].mergesIntoEarlierBatchRow = mergesIntoEarlierBatchRow
        }

        if !recognizedAnySheet {
            warnings.append("未识别到「诉讼登记」或「破产案件登记」工作表。")
        }
        if let detected, !detected.isEmpty {
            if effectiveKeyword.isEmpty {
                warnings.append("已自动识别我方主体：\(detected)。")
            }
        } else {
            warnings.append("未能自动识别我方主体，请在导入前填写 Keyword。")
        }
        if skippedBlankRows > 0 {
            warnings.append("已跳过 \(skippedBlankRows) 行仅有序号、无案件内容的空白行。")
        }
        if skippedHiddenCount > 0 {
            warnings.append("已按选项跳过 \(skippedHiddenCount) 行 Excel 隐藏行。")
        }
        if skippedClosedCount > 0 {
            warnings.append("已按选项跳过 \(skippedClosedCount) 条已结案记录。")
        }

        let existingArchiveCounts = Dictionary(grouping: rows.compactMap(\.archiveNumber), by: { $0 })
            .filter { $0.value.count > 1 }
        if !existingArchiveCounts.isEmpty {
            warnings.append("工作簿内存在重复档案号，合并模式将按首个匹配进行更新。")
        }

        let allAnomalies = rows.flatMap(\.anomalies)
        let newProjectCount = rows.filter {
            $0.matchedExistingProjectID == nil && !$0.mergesIntoEarlierBatchRow
        }.count
        let updatedProjectCount = rows.count - newProjectCount
        return CaseLedgerImportPlan(
            sourceFileName: fileName,
            detectedOurEntity: detected,
            rows: rows,
            warnings: warnings,
            anomalies: allAnomalies,
            newProjectCount: newProjectCount,
            updatedProjectCount: updatedProjectCount,
            archivedRowCount: rows.filter(\.isArchived).count,
            monitoringRowCount: rows.filter { $0.caseStatus == .monitoring }.count,
            extractedNodeCount: rows.reduce(0) { $0 + $1.nodes.count },
            newPersonNames: newPersonNames,
            totalHiddenRowsInWorkbook: totalHiddenRowsInWorkbook,
            totalClosedRowsInWorkbook: totalClosedRowsInWorkbook,
            skippedHiddenCount: skippedHiddenCount,
            skippedClosedCount: skippedClosedCount,
            options: options
        )
    }

    // MARK: - v4 structured extraction helpers

    private static let placeholderTokens: Set<String> = [
        "/", "//", "-", "--", "—", "无", "暂无", "n/a", "na", "null", "none",
    ]

    private static func isPlaceholderToken(_ raw: String) -> Bool {
        placeholderTokens.contains(raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    private static func splitNonEmptyLines(_ raw: String?) -> [String] {
        guard let raw else { return [] }
        return raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .compactMap { line -> String? in
                guard let trimmed = line.trimmedNonEmpty, !isPlaceholderToken(trimmed) else { return nil }
                return trimmed
            }
    }

    private static func parseRegistrationUnitCell(_ raw: String) -> (unit: String?, isClosed: Bool, extraLines: [String]) {
        let lines = splitNonEmptyLines(raw)
        guard let first = lines.first else { return (nil, false, []) }
        let parsed = CaseModelParsing.parseRegistrationUnit(first)
        let extras = Array(lines.dropFirst())
        return (parsed.unit, parsed.isClosed, extras)
    }

    private static func mergeNotes(_ extraLines: [String], _ qNote: String?) -> String? {
        var parts = extraLines.compactMap(\.trimmedNonEmpty)
        if let qNote = qNote.trimmedNonEmpty {
            parts.append(qNote)
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    private static func normalizeCauseOfAction(_ raw: String) -> String? {
        let cleaned = raw
            .replacingOccurrences(of: "\r\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func defaultPartyRoles(
        for proceedings: [CaseProceeding],
        caseStageRaw: String?
    ) -> (fRole: PartyRole, gRole: PartyRole) {
        let stages = proceedings.map(\.stage)
        let hasArbitration = stages.contains(where: { $0 == .arbitration || $0 == .laborArbitration })
            || (caseStageRaw?.contains("仲裁") == true)
        let hasCourtTrial = stages.contains(where: {
            $0 == .firstInstance || $0 == .secondInstance || $0 == .retrial
        })
        if hasArbitration && !hasCourtTrial {
            return (.applicant, .respondent)
        }
        let executionStages: Set<ProceedingStage> = [.firstExecution, .resumedExecution, .executionObjection]
        if !stages.isEmpty && stages.allSatisfy({ executionStages.contains($0) }) {
            return (.enforcementApplicant, .enforcementDebtor)
        }
        return (.plaintiff, .defendant)
    }

    private static func inferPaymentDirection(from parties: [ParsedLedgerParty]) -> PaymentDirection? {
        guard let ours = parties.first(where: { $0.side == .ours }) else { return nil }
        switch ours.role {
        case .plaintiff, .applicant, .enforcementApplicant:
            return .receivable
        case .defendant, .respondent, .enforcementDebtor:
            return .payable
        case .appellant, .appellee, .thirdParty:
            return nil
        }
    }

    private static func stageProgressionRank(_ stage: ProceedingStage) -> Int {
        switch stage {
        case .preLitigationPreservation: return 0
        case .preLitigationMediation: return 1
        case .laborArbitration, .arbitration: return 2
        case .firstInstance: return 3
        case .secondInstance: return 4
        case .retrial: return 5
        case .firstExecution: return 6
        case .resumedExecution: return 7
        case .executionObjection: return 8
        case .bankruptcyClaim: return 9
        case .petitionOrOther: return 10
        }
    }

    private static func inferStageFromDocket(_ docket: String) -> ProceedingStage? {
        if docket.contains("财保") || docket.contains("执保") || docket.contains("诉保") {
            return .preLitigationPreservation
        }
        if docket.contains("诉前调") || docket.contains("民调")
            || docket.contains("民特（调）") || docket.contains("民特(调)") || docket.contains("诉调") {
            return .preLitigationMediation
        }
        if docket.contains("劳仲") { return .laborArbitration }
        if docket.contains("仲裁") || docket.contains("仲案") || docket.contains("仲字")
            || docket.contains("贸仲") || docket.contains("仲（") || docket.contains("仲(") {
            return .arbitration
        }
        if docket.contains("执异") || docket.contains("执复") { return .executionObjection }
        if docket.contains("执恢") { return .resumedExecution }
        if docket.contains("执前督") { return .firstExecution }
        // 法院执行案号：执+数字
        var idx = docket.startIndex
        while let range = docket[idx...].range(of: "执") {
            if range.upperBound < docket.endIndex, docket[range.upperBound].isNumber {
                return .firstExecution
            }
            idx = range.upperBound
        }
        if docket.contains("民再") || docket.contains("民申") { return .retrial }
        if docket.contains("民终") { return .secondInstance }
        if docket.contains("民初") || docket.contains("行初") || docket.contains("刑初") || docket.contains("商初") {
            return .firstInstance
        }
        if docket.contains("破申") || docket.contains("破字") { return .bankruptcyClaim }
        return nil
    }

    static func parseProceedings(
        stageRaw: String?,
        caseNumberRaw: String?,
        courtRaw: String?,
        registrationDate: Date?,
        closedDateRaw: String?,
        isClosed: Bool,
        calendar: Calendar = .current
    ) -> (proceedings: [CaseProceeding], currentIndex: Int?) {
        let stageLines = splitNonEmptyLines(stageRaw)
        let docketLines = splitNonEmptyLines(caseNumberRaw)
        let courtLines = splitNonEmptyLines(courtRaw)

        if stageLines.isEmpty && docketLines.isEmpty && courtLines.isEmpty && closedDateRaw.trimmedNonEmpty == nil {
            return ([], nil)
        }

        // 1. 从 J 列阶段行初始化审级列表
        var proceedings: [CaseProceeding] = []
        for line in stageLines {
            if line.contains("一审") && (line.contains("财保") || line.contains("保全")) {
                proceedings.append(CaseProceeding(stage: .firstInstance))
            } else {
                proceedings.append(CaseProceeding(stage: ProceedingStage.infer(from: line)))
            }
        }

        // 2. 将 O 列案号按案号字号归位或补充对应审级
        var insertedFromDocket = false
        for docket in docketLines {
            let inferred = inferStageFromDocket(docket)
            if let inferred,
               let matchIdx = proceedings.firstIndex(where: { $0.stage == inferred && $0.caseNumber == nil }) {
                proceedings[matchIdx].caseNumber = docket
            } else if inferred == nil,
                      let emptyIdx = proceedings.firstIndex(where: { $0.caseNumber == nil }) {
                proceedings[emptyIdx].caseNumber = docket
            } else if let inferred {
                proceedings.append(CaseProceeding(stage: inferred, caseNumber: docket))
                insertedFromDocket = true
            } else if let lastStage = proceedings.last?.stage {
                proceedings.append(CaseProceeding(stage: lastStage, caseNumber: docket))
                insertedFromDocket = true
            } else {
                proceedings.append(CaseProceeding(stage: .petitionOrOther, caseNumber: docket))
                insertedFromDocket = true
            }
        }

        // 若仅有法院或结案信息而无阶段/案号，补一条占位审级
        if proceedings.isEmpty {
            proceedings.append(CaseProceeding(stage: .petitionOrOther))
        }

        // 若由案号补充了跨审级记录，按法定程序先后顺序稳定排序
        if insertedFromDocket && proceedings.count > 1 {
            let indexed = proceedings.enumerated().sorted { lhs, rhs in
                let lr = stageProgressionRank(lhs.element.stage)
                let rr = stageProgressionRank(rhs.element.stage)
                if lr != rr { return lr < rr }
                return lhs.offset < rhs.offset
            }
            proceedings = indexed.map(\.element)
        }

        // 3. 匹配法院/仲裁机构到审级
        if courtLines.count == 1 {
            let singleCourt = courtLines[0]
            if singleCourt.contains("仲裁") {
                var assigned = false
                for i in proceedings.indices where proceedings[i].stage == .arbitration || proceedings[i].stage == .laborArbitration {
                    proceedings[i].court = singleCourt
                    assigned = true
                }
                if !assigned, let lastIdx = proceedings.indices.last {
                    proceedings[lastIdx].court = singleCourt
                }
            } else {
                for i in proceedings.indices where proceedings[i].court == nil {
                    proceedings[i].court = singleCourt
                }
            }
        } else if courtLines.count > 1 {
            var remainingCourts: [String] = []
            for court in courtLines {
                if court.contains("仲裁") {
                    if let idx = proceedings.firstIndex(where: {
                        ($0.stage == .arbitration || $0.stage == .laborArbitration) && $0.court == nil
                    }) {
                        proceedings[idx].court = court
                    } else {
                        remainingCourts.append(court)
                    }
                } else if court.contains("中院") || court.contains("中级") || court.contains("高院") || court.contains("高级") {
                    if let idx = proceedings.firstIndex(where: {
                        ($0.stage == .secondInstance || $0.stage == .retrial) && $0.court == nil
                    }) {
                        proceedings[idx].court = court
                    } else {
                        remainingCourts.append(court)
                    }
                } else {
                    if let idx = proceedings.firstIndex(where: {
                        ($0.stage == .firstInstance || $0.stage == .preLitigationPreservation || $0.stage == .preLitigationMediation)
                            && $0.court == nil
                    }) {
                        proceedings[idx].court = court
                    } else if let idx = proceedings.firstIndex(where: { $0.court == nil }) {
                        proceedings[idx].court = court
                    } else {
                        remainingCourts.append(court)
                    }
                }
            }
            for court in remainingCourts {
                if let idx = proceedings.firstIndex(where: { $0.court == nil }) {
                    proceedings[idx].court = court
                }
            }
            // 将基层法院也补给未配法院的同案首次执行审级（如 Row 4：阜宁法院一审+执行、盐城中院二审）
            if let grassroots = courtLines.first(where: {
                !$0.contains("中院") && !$0.contains("中级") && !$0.contains("高院") && !$0.contains("高级") && !$0.contains("仲裁")
            }) {
                for i in proceedings.indices where proceedings[i].court == nil && proceedings[i].stage == .firstExecution {
                    proceedings[i].court = grassroots
                }
            }
        }

        // 4. 写入登记/立案日期与结案时间/结案方式/备注
        if let registrationDate, !proceedings.isEmpty {
            proceedings[0].filingDate = registrationDate
        }
        if let closedRaw = closedDateRaw.trimmedNonEmpty, let lastIdx = proceedings.indices.last {
            let parsedClosed = CaseModelParsing.parseLeadingDate(from: closedRaw, calendar: calendar)
            let method = ClosureMethod.infer(from: closedRaw)
                ?? (stageRaw?.contains("调解") == true ? .mediation : nil)
            proceedings[lastIdx].closedDate = parsedClosed.date
            proceedings[lastIdx].closureMethod = method
            proceedings[lastIdx].note = parsedClosed.isPlainDate ? nil : closedRaw
        } else if stageRaw?.contains("调解") == true, let lastIdx = proceedings.indices.last {
            proceedings[lastIdx].closureMethod = .mediation
        }

        // 5. 确定当前审级索引：未结案取最新未结审级，已结案取末审级
        let currentIndex: Int?
        if isClosed {
            currentIndex = proceedings.indices.last
        } else {
            currentIndex = proceedings.lastIndex(where: { $0.closedDate == nil }) ?? proceedings.indices.last
        }
        return (proceedings, currentIndex)
    }

    // MARK: - Financials parsing

    private static let frozenAmountRegex = try? NSRegularExpression(
        pattern: #"(?:诉前财产保全|财产保全|被保全|申请保全|保全|被冻结|冻结|查封)(?:银行存款|资产|金额|款项|账户)?(?:共计|合计|人民币|约|为|：|:|\s)*([0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\s*\.\s*([0-9]+))?\s*(万元|万|元)?"#,
        options: []
    )
    private static let claimTier1Regex = try? NSRegularExpression(
        pattern: #"(?:起诉金额|涉案金额|最终合算总金额明细|第1、2项合计|合计|共计|总计)(?:工程款|货款|诉讼请求|金额|人民币|约|为|：|:|=|\s)*([0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\s*\.\s*([0-9]+))?\s*(万元|万|元)?"#,
        options: []
    )
    private static let claimTier2Regex = try? NSRegularExpression(
        pattern: #"(?:尚欠|欠付|欠款|拖欠|剩余|还剩|未支付|未付款|未付|仍有|暂计|起诉|主张|追回|归还|退还|赔付|赔偿|申请执行|判决[^，。\n]{0,12}?支付|裁决[^，。\n]{0,12}?支付|确认[^，。\n]{0,8}?欠|付款|质保金|工程款|货款|劳务费|违约金|手续费|保证金|报酬|工资|尾款|执行金额|不能清偿部分|赠与[^，。\n]{0,6}?|欠[^，。\n]{0,8}?)(?:原告|被告|我方|工程款|货款|劳务费|本金|费用|损失|垫付款|人民币|约|为|：|:|\s)*([0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\s*\.\s*([0-9]+))?\s*(万元|万|元)?"#,
        options: []
    )
    private static let equationTotalRegex = try? NSRegularExpression(
        pattern: #"=\s*([0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\s*\.\s*([0-9]+))?\s*(万元|万|元)"#,
        options: []
    )

    private static func parseMatchedAmount(whole: String?, frac: String?, unit: String?) -> Double? {
        guard let rawWhole = whole?.replacingOccurrences(of: ",", with: ""), !rawWhole.isEmpty else { return nil }
        let numStr = frac.map { "\(rawWhole).\($0)" } ?? rawWhole
        guard var value = Double(numStr), value.isFinite, value > 0 else { return nil }
        if unit == "万" || unit == "万元" {
            value *= 10_000.0
        }
        return value
    }

    static func parseFinancials(from rawSummary: String?, direction: PaymentDirection?) -> CaseFinancials? {
        guard let raw = rawSummary.trimmedNonEmpty else { return nil }
        let text = raw.replacingOccurrences(of: "\u{00A0}", with: " ")
        let fullRange = NSRange(text.startIndex..., in: text)

        // 1. 保全 / 冻结 / 查封金额
        var frozenAmount: Double? = nil
        if let regex = frozenAmountRegex {
            for match in regex.matches(in: text, range: fullRange) {
                guard let groups = captureGroups(match: match, regex: regex, text: text),
                      let val = parseMatchedAmount(whole: groups[0], frac: groups[1], unit: groups[2]),
                      val >= 100 else { continue }
                frozenAmount = val
                break
            }
        }

        // 2. 代理费 / 律师费 / 风险代理 / 诉讼费说明
        let feeKeywords = ["代理费", "律师费", "风险代理", "诉讼费", "案件受理费", "受理费", "仲裁费", "保全费", "执行费"]
        var feeClauses: [String] = []
        var seenFeeClauses: Set<String> = []
        let sentences = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: CharacterSet(charactersIn: "\n。；;"))
        for sentence in sentences {
            let trimmed = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, feeKeywords.contains(where: { trimmed.contains($0) }) else { continue }
            if trimmed.count > 64 {
                let subs = trimmed.components(separatedBy: CharacterSet(charactersIn: "，,"))
                for sub in subs {
                    let s = sub.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !s.isEmpty, feeKeywords.contains(where: { s.contains($0) }), seenFeeClauses.insert(s).inserted {
                        feeClauses.append(s)
                    }
                }
            } else if seenFeeClauses.insert(trimmed).inserted {
                feeClauses.append(trimmed)
            }
        }
        let attorneyFeeNote = feeClauses.isEmpty ? nil : feeClauses.joined(separator: "；")

        // 3. 涉案标的金额（优先显式合计/诉请总额，其次欠付/工程款/货款，最后回退保全额）
        var claimAmount: Double? = nil
        let feeOnlyContext = ["诉讼费", "受理费", "保全费", "案件处理费"]
        let principalContext = ["工程款", "货款", "本金", "利息", "违约金", "欠款", "劳务费", "保证金"]

        if let regex = claimTier1Regex {
            for match in regex.matches(in: text, range: fullRange) {
                guard let matchRange = Range(match.range, in: text),
                      let groups = captureGroups(match: match, regex: regex, text: text) else { continue }
                let beforeStart = text.index(matchRange.lowerBound, offsetBy: -20, limitedBy: text.startIndex) ?? text.startIndex
                let beforeText = String(text[beforeStart..<matchRange.lowerBound])
                let afterEnd = text.index(matchRange.upperBound, offsetBy: 6, limitedBy: text.endIndex) ?? text.endIndex
                let matchedText = String(text[matchRange.lowerBound..<afterEnd])
                if feeOnlyContext.contains(where: { matchedText.contains($0) })
                    || (feeOnlyContext.contains(where: { beforeText.contains($0) })
                        && !principalContext.contains(where: { beforeText.contains($0) })) {
                    continue
                }
                if let val = parseMatchedAmount(whole: groups[0], frac: groups[1], unit: groups[2]),
                   (groups[2] != nil || val >= 1000), val >= 100 {
                    claimAmount = val
                    break
                }
            }
        }

        if claimAmount == nil, let regex = equationTotalRegex {
            for match in regex.matches(in: text, range: fullRange) {
                guard let groups = captureGroups(match: match, regex: regex, text: text),
                      let val = parseMatchedAmount(whole: groups[0], frac: groups[1], unit: groups[2]),
                      val >= 100 else { continue }
                claimAmount = val
                break
            }
        }

        if claimAmount == nil, let regex = claimTier2Regex {
            for match in regex.matches(in: text, range: fullRange) {
                guard let groups = captureGroups(match: match, regex: regex, text: text),
                      let val = parseMatchedAmount(whole: groups[0], frac: groups[1], unit: groups[2]),
                      (groups[2] != nil || val >= 1000), val >= 100 else { continue }
                claimAmount = val
                break
            }
        }

        if claimAmount == nil {
            claimAmount = frozenAmount
        }

        guard claimAmount != nil || frozenAmount != nil || attorneyFeeNote != nil else {
            return nil
        }
        return CaseFinancials(
            claimAmount: claimAmount,
            frozenAmount: frozenAmount,
            direction: direction,
            fulfilledAmount: nil,
            attorneyFeeNote: attorneyFeeNote
        ).sanitized()
    }

    private static let docketRefRegex = try? NSRegularExpression(
        pattern: #"[（(]\s*(20\d{2})\s*[)）]\s*[\u4e00-\u9fff0-9A-Za-z（）()\s]{2,20}?号"#,
        options: []
    )

    private static func extractDocketReferences(from text: String) -> [String] {
        guard let regex = docketRefRegex else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            Range(match.range, in: text).map { String(text[$0]) }
        }
    }

    private static func normalizedDocketKey(_ docket: String) -> String {
        docket
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
            .lowercased()
    }

    // MARK: - Layout helpers

    private struct LedgerLayout {
        let headerRowNumber: Int
        let columns: [String: String]
        let missingHeaders: Int
    }

    private static let fallbackColumns = [
        "A", "B", "C", "D", "E", "F", "G", "H",
        "I", "J", "K", "L", "M", "N", "O", "P",
    ]

    private static func ledgerLayout(for sheet: XlsxSheet) -> LedgerLayout? {
        for row in sheet.rows {
            var columns: [String: String] = [:]
            for (column, cell) in row.cells {
                let header = cell.value.trimmingCharacters(in: .whitespacesAndNewlines)
                if headers.contains(header) {
                    columns[header] = column
                }
            }
            guard columns.count >= 3 else { continue }
            guard columns["档案号"] != nil || columns["案号"] != nil || columns["原告"] != nil else {
                continue
            }
            return LedgerLayout(
                headerRowNumber: row.rowNumber,
                columns: columns,
                missingHeaders: headers.filter { columns[$0] == nil }.count
            )
        }
        return nil
    }

    private static func hasLedgerContent(row: XlsxRow, layout: LedgerLayout) -> Bool {
        for (index, header) in headers.enumerated() where header != "序号" {
            let column = layout.columns[header] ?? fallbackColumns[index]
            if !row.text(column).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return true
            }
        }
        return false
    }

    private static func normalizedDateText(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let serial = Double(trimmed),
           serial >= 1, serial <= 73_415,
           let date = XlsxReader.dateFromExcelSerial(serial) {
            return XlsxReader.formatDateYMD(date)
        }
        return trimmed
    }

    private static func normalizedName(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    // MARK: - Matching

    private struct LedgerMatchIndex {
        var archives: [String: UUID] = [:]
        var caseNumbers: [String: UUID] = [:]
        var namesAndDates: [String: UUID] = [:]

        init(data: AppData) {
            for project in data.projects {
                if let archive = project.ledgerArchiveNumber, !archive.isEmpty {
                    archives[archive] = project.id
                }
                for cn in project.allCaseNumbers where !cn.isEmpty {
                    caseNumbers[cn] = project.id
                }
                let key = Self.nameDateKey(project.name, project.ledgerRegistrationDate)
                namesAndDates[key] = project.id
            }
        }

        func match(
            archiveNumber: String?,
            caseNumber: String?,
            caseName: String,
            registrationDate: String?
        ) -> UUID? {
            // 非空档案号为唯一主键，绝不跨档案号回退到案号或案名误合并
            if let archiveNumber = archiveNumber.trimmedNonEmpty {
                return archives[archiveNumber]
            }
            let dockets = CaseLedgerCodec.splitNonEmptyLines(caseNumber)
            if !dockets.isEmpty {
                for docket in dockets {
                    if let id = caseNumbers[docket] {
                        return id
                    }
                }
                return nil
            }
            return namesAndDates[Self.nameDateKey(caseName, registrationDate)]
        }

        static func nameDateKey(_ name: String, _ date: String?) -> String {
            "\(normalizedName(name))|\(date?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")"
        }
    }

    // MARK: - Case name synthesis

    private static func synthesizeCaseName(
        parties: [ParsedLedgerParty],
        causeOfAction: String?,
        caseStage: String?,
        caseSummary: String?,
        businessProject: String? = nil,
        archiveNumber: String?,
        rowNumber: Int
    ) -> String {
        let opposingOrganizations = parties.filter {
            $0.side == .opposing && ($0.kind == .legalEntity || $0.kind == .otherOrganization)
        }
        let opposing = opposingOrganizations.first ?? parties.first { $0.side == .opposing }
        let projectSnippet = (businessProject ?? extractBusinessProject(from: caseSummary))
            .map { shortenProjectSnippet($0) }

        if let opposing {
            let partyName = shortOrganizationName(opposing.name)
            if let snippet = projectSnippet {
                return "\(partyName)·\(snippet)"
            }
            let cause = shortCauseOfAction(causeOfAction)
                ?? firstLine(caseStage).map { String($0.prefix(10)) }
                ?? "诉讼案件"
            return "\(partyName)·\(cause)"
        }

        if let summary = projectSnippet {
            return summary
        }
        if let archiveNumber, !archiveNumber.isEmpty {
            return archiveNumber
        }
        return "案件 #\(rowNumber)"
    }

    private static func shortOrganizationName(_ raw: String) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffixes = [
            "新能源科技发展有限公司", "新能源科技有限公司",
            "建设工程有限责任公司", "建设工程有限公司",
            "机电安装工程有限公司", "机电安装有限公司", "机电设备有限公司",
            "装饰装潢工程服务部", "工程技术有限公司", "房地产开发有限公司",
            "科技发展有限公司", "科技有限公司", "股份有限公司",
            "有限责任公司", "有限公司", "集团公司",
        ]
        for suffix in suffixes where name.hasSuffix(suffix) {
            let remainder = String(name.dropLast(suffix.count))
            if remainder.count >= 2 {
                name = remainder
                break
            }
        }
        return String(name.prefix(12))
    }

    private static func shortCauseOfAction(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let mappings: [(String, String)] = [
            ("建设工程分包合同纠纷", "建工分包纠纷"),
            ("建设工程施工合同纠纷", "建工施工纠纷"),
            ("建设工程合同纠纷", "建工合同纠纷"),
            ("买卖合同纠纷", "买卖合同纠纷"),
            ("票据纠纷", "票据纠纷"),
            ("债权人代位权纠纷", "代位权纠纷"),
            ("破产", "破产债权"),
            ("借款", "借款纠纷"),
            ("租赁", "租赁纠纷"),
            ("股权", "股权纠纷"),
            ("建设工程", "建工纠纷"),
        ]
        for (needle, replacement) in mappings where text.contains(needle) {
            return replacement
        }
        return String(text.prefix(14))
    }

    private static func firstLine(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let line = raw
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        return line
    }

    private static let quotedProjectRegex = try? NSRegularExpression(
        pattern: #"[“"《]([^”"》\n]{2,40})[”"》]\s*(项目|工程)"#,
        options: []
    )
    private static let unprefixedProjectRegexes: [NSRegularExpression] = [
        #"(?:就|因|承揽|承接|用于|参与|关于|涉案)([^，。；\n：:]{2,36}?(?:项目|工程))"#,
        #"(?:签订|签署)了?《?([^，。；\n《》]{2,30}?工程)(?:施工|安装|专业分包|分包|总承包)?(?:合同)?"#,
        #"与([^，。；\n]{2,18}?)合作([^，。；\n]{2,20}?项目)"#,
        #"合作([^，。；\n]{2,26}?项目)"#,
        #"系([^，。；\n]{2,24}?项目)"#,
        #"在([^，。；\n]{4,28}?工地)"#,
        #"^([^，。；\n：:]{3,30}?(?:项目|工程))"#,
    ].compactMap { try? NSRegularExpression(pattern: $0, options: []) }

    private static let genericProjectNames: Set<String> = [
        "该项目", "案涉项目", "涉案项目", "本项目", "多个项目", "项目",
        "该工程", "案涉工程", "涉案工程", "本工程", "工程",
    ]
    private static let nonProjectPrefixes: [String] = [
        "原告", "被告", "双方", "原被告", "苏安", "我司", "本案", "201", "202",
    ]

    /// 从「事由」多行文本中提取完整的业务/工程项目名称（兼容「项目：」「工程：」前缀及无前缀开篇工程/项目表述）。
    static func extractBusinessProject(from raw: String?) -> String? {
        guard let raw else { return nil }
        let markers = [
            "涉案项目：", "涉案项目:", "工程名称：", "工程名称:",
            "项目名称：", "项目名称:", "项目：", "项目:", "工程：", "工程:",
        ]
        let lines = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        for trimmedLine in lines {
            for marker in markers {
                guard let range = trimmedLine.range(of: marker) else { continue }
                var snippet = String(trimmedLine[range.upperBound...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                while let last = snippet.last, "。，；,;".contains(last) {
                    snippet.removeLast()
                }
                snippet = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
                if !snippet.isEmpty {
                    return snippet
                }
            }
        }

        // 无前缀回退：从前 3 行中提取引号/介词引导的工程或项目名称
        let openingText = lines.prefix(3).joined(separator: "\n")
        guard !openingText.isEmpty else { return nil }
        let openingRange = NSRange(openingText.startIndex..., in: openingText)

        if let regex = quotedProjectRegex,
           let match = regex.firstMatch(in: openingText, range: openingRange),
           let groups = captureGroups(match: match, regex: regex, text: openingText),
           let inner = groups[0]?.trimmingCharacters(in: .whitespacesAndNewlines),
           let suffix = groups[1],
           inner.count >= 2 {
            let candidate = inner.hasSuffix(suffix) ? inner : (inner + suffix)
            if !genericProjectNames.contains(candidate) {
                return candidate
            }
        }

        for regex in unprefixedProjectRegexes {
            for match in regex.matches(in: openingText, range: openingRange) {
                guard let groups = captureGroups(match: match, regex: regex, text: openingText) else { continue }
                var candidate: String
                if groups.count == 2, let partner = groups[0], let proj = groups[1] {
                    candidate = partner + "合作" + proj
                } else if let first = groups.first ?? nil {
                    candidate = first
                } else {
                    continue
                }
                candidate = candidate.trimmingCharacters(in: CharacterSet(charactersIn: "“”\"《》()（） "))
                if candidate.count > 22, let deRange = candidate.range(of: "的", options: .backwards) {
                    let tail = String(candidate[deRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if tail.count >= 4 { candidate = tail }
                }
                guard candidate.count >= 4,
                      !genericProjectNames.contains(candidate),
                      !nonProjectPrefixes.contains(where: { candidate.hasPrefix($0) }) else {
                    continue
                }
                return candidate
            }
        }
        return nil
    }

    /// 从完整业务/工程项目名称裁剪精简项目名片段，用于智能案名合成。
    private static func shortenProjectSnippet(_ raw: String) -> String {
        let snippet = shorteningVerboseProjectSuffix(raw)
        var capped = String(snippet.prefix(14))
        for (open, close) in [("（", "）"), ("(", ")")] {
            if let openRange = capped.range(of: open, options: .backwards),
               capped[openRange.upperBound...].range(of: close) == nil {
                let beforeOpen = String(capped[..<openRange.lowerBound])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if beforeOpen.count >= 4 {
                    capped = beforeOpen
                }
            }
        }
        return capped
    }

    private static func shorteningVerboseProjectSuffix(_ raw: String) -> String {
        let suffixes = [
            "工程总承包项目", "机电安装工程", "电力工程",
            "安装工程", "建筑工程", "施工工程", "工程",
        ]
        for suffix in suffixes where raw.hasSuffix(suffix) {
            let remainder = String(raw.dropLast(suffix.count))
            if remainder.count >= 4 {
                return remainder
            }
        }
        return raw
    }

    // MARK: - Batch-wide unique names

    private static func disambiguatingCaseNames(_ rows: [CaseLedgerParsedRow]) -> [CaseLedgerParsedRow] {
        var counts: [String: Int] = [:]
        for row in rows {
            counts[row.caseName, default: 0] += 1
        }
        let duplicateNames = Set(counts.filter { $0.value > 1 }.keys)
        guard !duplicateNames.isEmpty else { return rows }

        var grouped: [String: [CaseLedgerParsedRow]] = [:]
        for row in rows where duplicateNames.contains(row.caseName) {
            grouped[row.caseName, default: []].append(row)
        }
        var generated: [String: String] = [:]
        var usedNames = Set(rows.filter { !duplicateNames.contains($0.caseName) }.map(\.caseName))

        for baseName in grouped.keys.sorted() {
            guard let group = grouped[baseName] else { continue }
            let shortCourts = group.map { shortCourtName($0.court) }
            if shortCourts.allSatisfy({ $0 != nil }),
               Set(shortCourts.compactMap { $0 }).count == group.count {
                let courtNames = group.compactMap { row -> String? in
                    guard let court = shortCourtName(row.court) else { return nil }
                    return "\(baseName)（\(court)）"
                }
                if courtNames.count == group.count,
                   Set(courtNames).count == group.count,
                   courtNames.allSatisfy({ !usedNames.contains($0) }) {
                    for (row, name) in zip(group, courtNames) {
                        generated[row.id] = name
                        usedNames.insert(name)
                    }
                    continue
                }
            }

            for row in group {
                var candidate = baseName
                if let archive = row.archiveNumber, !archive.isEmpty {
                    let suffix = archive.count <= 5 ? archive : String(archive.suffix(5))
                    candidate += " #\(suffix)"
                } else {
                    candidate += " #\(row.rowNumber)"
                }
                var unique = candidate
                var attempt = 1
                while usedNames.contains(unique) {
                    unique = "\(candidate) \(attempt)"
                    attempt += 1
                }
                generated[row.id] = unique
                usedNames.insert(unique)
            }
        }

        return rows.map { row in
            guard let name = generated[row.id] else { return row }
            var updated = row
            updated.caseName = name
            return updated
        }
    }

    private static func shortCourtName(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let line = raw
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        guard var text = line, !text.isEmpty else { return nil }
        for suffix in ["人民法院", "法院"] where text.hasSuffix(suffix) {
            text.removeLast(suffix.count)
            break
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    // MARK: - Export

    static func exportXLSX(data: AppData, projects: [Project]? = nil) -> Data {
        let sourceProjects = projects ?? data.projects
        let personByID = Dictionary(data.persons.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let personNames = personByID.mapValues(\.name)
        var importantNodesByProjectID: [UUID: [Node]] = [:]
        importantNodesByProjectID.reserveCapacity(sourceProjects.count)
        var minStart = Date.distantFuture
        var maxStart = Date.distantPast
        for node in data.nodes where node.scopeSummary != syntheticNodeMarker {
            importantNodesByProjectID[node.projectID, default: []].append(node)
            if node.start < minStart { minStart = node.start }
            if node.start > maxStart { maxStart = node.start }
        }
        let calendar = Calendar.current
        let dayIndex: CalendarDayIndex?
        if minStart <= maxStart {
            dayIndex = CalendarDayIndex(
                calendar: calendar,
                origin: calendar.startOfDay(for: minStart),
                spanMin: minStart,
                spanMax: maxStart
            )
        } else {
            dayIndex = nil
        }

        let primaryProjects = sourceProjects.filter {
            ($0.ledgerSheetName ?? primarySheetName) != bankruptcySheetName
        }
        let bankruptcyProjects = sourceProjects.filter {
            ($0.ledgerSheetName ?? primarySheetName) == bankruptcySheetName
        }

        let primarySheet = XlsxSheetSpec(
            name: primarySheetName,
            headers: headers,
            rows: primaryProjects.enumerated().map { index, project in
                exportRow(
                    project: project,
                    index: index + 1,
                    projectNodes: importantNodesByProjectID[project.id] ?? [],
                    personNames: personNames,
                    personByID: personByID,
                    calendar: calendar,
                    dayIndex: dayIndex
                )
            },
            columnWidths: columnWidths
        )
        let bankruptcySheet = XlsxSheetSpec(
            name: bankruptcySheetName,
            headers: headers,
            rows: bankruptcyProjects.enumerated().map { index, project in
                exportRow(
                    project: project,
                    index: index + 1,
                    projectNodes: importantNodesByProjectID[project.id] ?? [],
                    personNames: personNames,
                    personByID: personByID,
                    calendar: calendar,
                    dayIndex: dayIndex
                )
            },
            columnWidths: columnWidths
        )
        return XlsxWriter.makeMultiSheetXLSX(sheets: [primarySheet, bankruptcySheet])
    }

    private static func exportRow(
        project: Project,
        index: Int,
        projectNodes: [Node],
        personNames: [UUID: String],
        personByID: [UUID: Person],
        calendar: Calendar,
        dayIndex: CalendarDayIndex?
    ) -> [XlsxCellValue] {
        let plaintiffs = partyNames(
            references: project.parties,
            roles: [.plaintiff, .applicant, .appellant, .enforcementApplicant],
            personNames: personNames,
            oursSide: .ours
        )
        var defendants = partyNames(
            references: project.parties,
            roles: [.defendant, .respondent, .appellee, .enforcementDebtor],
            personNames: personNames,
            oursSide: .opposing
        )
        for reference in project.parties where reference.role == .thirdParty {
            if let name = personNames[reference.personId], !name.isEmpty {
                defendants.append("\(name)（第三人）")
            }
        }

        let importantNodes = projectNodes.sorted {
            if $0.start != $1.start { return $0.start < $1.start }
            return $0.title < $1.title
        }
        let importantText = importantNodes
            .map { exportNodeLine($0, calendar: calendar, dayIndex: dayIndex) }
            .joined(separator: "\n")

        let registrationCell: XlsxCellValue
        if let raw = project.ledgerRegistrationDate,
           let date = XlsxReader.parseDateYMD(raw) {
            registrationCell = .dateSerial(XlsxReader.excelSerial(from: date))
        } else {
            registrationCell = .text(project.ledgerRegistrationDate ?? "")
        }
        let closedCell: XlsxCellValue
        if let raw = project.ledgerClosedDate,
           let date = XlsxReader.parseDateYMD(raw) {
            closedCell = .dateSerial(XlsxReader.excelSerial(from: date))
        } else {
            closedCell = .text(project.ledgerClosedDate ?? "")
        }

        let projectContactText = project.ledgerProjectContact
            ?? formatHandlers(project.handlers, roles: [.internalContact], personByID: personByID)
        let lawyerContactText = project.ledgerLawyerContact
            ?? formatHandlers(project.handlers, roles: [.ourLawyer, .opposingLawyer], personByID: personByID)
        let courtText = project.allCourts.isEmpty
            ? (project.court ?? "")
            : project.allCourts.joined(separator: "\n")
        let caseNumberText = project.allCaseNumbers.isEmpty
            ? (project.caseNumber ?? "")
            : project.allCaseNumbers.joined(separator: "\n")

        return [
            .integer(index),
            .text(project.ledgerRegistrationUnit ?? ""),
            .text(projectContactText),
            registrationCell,
            .text(project.ledgerArchiveNumber ?? ""),
            .text(plaintiffs.joined(separator: "\n")),
            .text(defendants.joined(separator: "\n")),
            .text(project.isArchived ? "是" : "否"),
            closedCell,
            .text(project.ledgerCaseStage ?? ""),
            .text(importantText),
            .text(courtText),
            .text(project.ledgerCauseOfAction ?? ""),
            .text(project.ledgerCaseSummary ?? ""),
            .text(caseNumberText),
            .text(lawyerContactText),
        ]
    }

    private static func formatHandlers(
        _ handlers: [CaseHandlerReference],
        roles: [CaseHandlerRole],
        personByID: [UUID: Person]
    ) -> String {
        handlers.compactMap { handler -> String? in
            guard roles.contains(handler.role),
                  let person = personByID[handler.personId] else { return nil }
            if let phone = person.phone.trimmedNonEmpty {
                return "\(person.name) \(phone)"
            }
            return person.name
        }.joined(separator: "\n")
    }

    private static func partyNames(
        references: [PartyReference],
        roles: [PartyRole],
        personNames: [UUID: String],
        oursSide: PartySide
    ) -> [String] {
        references.compactMap { reference in
            guard let name = personNames[reference.personId], !name.isEmpty else { return nil }
            if let role = reference.role {
                guard roles.contains(role) else { return nil }
            } else {
                guard reference.side == oursSide else { return nil }
            }
            return name
        }
    }

    private static func hasLeadingTimeLikePrefix(_ title: String) -> Bool {
        if title.hasPrefix("上午") || title.hasPrefix("下午")
            || title.hasPrefix("中午") || title.hasPrefix("晚上") {
            return true
        }
        let scalars = title.unicodeScalars
        var idx = scalars.startIndex
        var digits = 0
        while idx < scalars.endIndex && digits < 2 {
            let s = scalars[idx]
            let isDigit = (s.value >= 0x30 && s.value <= 0x39)
                || (s.value >= 0x0660 && s.properties.numericType == .decimal)
            guard isDigit else { break }
            digits += 1
            idx = scalars.index(after: idx)
        }
        guard digits > 0 else { return false }
        while idx < scalars.endIndex && scalars[idx].properties.isWhitespace {
            idx = scalars.index(after: idx)
        }
        guard idx < scalars.endIndex else { return false }
        let v = scalars[idx].value
        return v == 0x3A || v == 0xFF1A || v == 0x65F6 || v == 0x70B9 // : ： 时 点
    }

    private static func exportNodeLine(
        _ node: Node,
        calendar: Calendar,
        dayIndex: CalendarDayIndex?
    ) -> String {
        let dt: (year: Int, month: Int, day: Int, hour: Int, minute: Int)
        if let dayIndex {
            dt = dayIndex.localDateTime(for: node.start)
        } else {
            let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: node.start)
            dt = (
                components.year ?? 0,
                components.month ?? 0,
                components.day ?? 0,
                components.hour ?? 0,
                components.minute ?? 0
            )
        }
        var text = "\(dt.year)年\(dt.month)月\(dt.day)日"
        if node.includesTime {
            let hh = dt.hour < 10 ? "0\(dt.hour)" : "\(dt.hour)"
            let mm = dt.minute < 10 ? "0\(dt.minute)" : "\(dt.minute)"
            text += "\(hh):\(mm)"
        }
        let title = node.title
        let needsDelimiter: Bool = {
            guard let first = title.first else { return false }
            if "，,：:、-—。.｜".contains(first) || first.isWhitespace {
                return true
            }
            if node.includesTime {
                return first == "分"
            }
            return hasLeadingTimeLikePrefix(title)
        }()
        if needsDelimiter {
            text += "｜"
        }
        text += title
        if node.status == .skipped, !title.contains("未开") {
            text += "（未开）"
        }
        return text
    }
}
