import Foundation

// MARK: - Wire Structured Extraction DTO

/// LLM 结构化抽取响应线协议模型（支持单文书 1..N 条提案及非标准 Excel 列映射）。
struct AIWireExtractionResponse: Codable, Equatable, Hashable, Sendable {
    var items: [AIWireExtractedItem]
    var excelColumnMapping: AIExcelColumnMapping?
    var summaryNote: String?

    init(
        items: [AIWireExtractedItem] = [],
        excelColumnMapping: AIExcelColumnMapping? = nil,
        summaryNote: String? = nil
    ) {
        self.items = items
        self.excelColumnMapping = excelColumnMapping
        self.summaryNote = summaryNote
    }

    private enum CodingKeys: String, CodingKey {
        case items, excelColumnMapping, summaryNote
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.excelColumnMapping = try? container.decodeIfPresent(AIExcelColumnMapping.self, forKey: .excelColumnMapping)
        self.summaryNote = try? container.decodeIfPresent(String.self, forKey: .summaryNote)

        if let decodedItems = try? container.decodeIfPresent([AIWireExtractedItem].self, forKey: .items) {
            self.items = decodedItems
        } else if let singleItem = try? AIWireExtractedItem(from: decoder), singleItem.hasMeaningfulContent {
            self.items = [singleItem]
        } else {
            self.items = []
        }
    }

    static let schemaDescription: String = """
    {
      "items": [
        {
          "title": "string (提案标题)",
          "documentKind": "courtSummons|courtRulingOrJudgment|pleadingOrEvidence|deliveryReceipt|invoiceOrReceipt|erpScreenshot|chatScreenshot|excelLedger|generalNotice",
          "recommendedIntent": "createOrUpdateCaseAndNodes|recordFulfilledVoucher|createPaymentTodoNode|rescheduleExistingNode|appendProceedingStage|attachArchiveOnly|draftNoticeOnly",
          "intentAlternatives": [{"id": "AIProposalIntentKind", "title": "string", "subtitle": "string", "isRecommended": true, "confidence": "low|medium|high"}],
          "confidence": "low|medium|high",
          "caseNumber": "string|null",
          "caseNumbers": ["string"],
          "caseName": "string|null",
          "court": "string|null",
          "causeOfAction": "string|null",
          "caseSummary": "string|null",
          "businessProject": "string|null",
          "registrationUnit": "string|null",
          "claimAmount": 0.0,
          "frozenAmount": 0.0,
          "direction": "receivable|payable|null",
          "riskHighlights": ["string"],
          "extraNote": "string|null",
          "proceedingStage": "firstInstance|secondInstance|firstExecution|arbitration|...|null",
          "proceedingFilingDateISO": "YYYY-MM-DD|null",
          "proceedingClosedDateISO": "YYYY-MM-DD|null",
          "proceedingClosureMethod": "judgment|mediation|withdrawal|terminated|award|other|null",
          "deliveryDateISO": "YYYY-MM-DD|null (仅送达回证/EMS签收单填写实际签收日)",
          "deliveryDateLabel": "string|null",
          "parties": [{"name": "string", "role": "plaintiff|defendant|...|null", "side": "ours|opposing|other|null", "quote": "string|null", "pageRef": "string|null"}],
          "nodes": [
            {
              "title": "string",
              "kind": "milestone|phase|task|branch",
              "status": "notStarted|inProgress|waiting|done|blocked|skipped",
              "startDateISO": "YYYY-MM-DD|ISO8601|null",
              "endDateISO": "YYYY-MM-DD|ISO8601|null",
              "includesTime": false,
              "deadlineKind": "planned|statutory",
              "scopeSummary": "string|null",
              "notes": "string|null",
              "amount": 0.0,
              "paymentDirection": "receivable|payable|null",
              "checklistTitles": ["string"],
              "statutoryTrigger": {"triggerEvent": "string", "anchorDateISO": "YYYY-MM-DD|null", "periodDays": 15, "excludeAnchorDay": true, "rollWeekendEndToWorkday": true, "statutoryBasis": "string|null"},
              "relativeDatePhrase": "string|null (如 下周三/明天/三日内)",
              "quote": "string|null",
              "pageRef": "string|null"
            }
          ],
          "vouchers": [
            {
              "kind": "invoice|receipt|bankSlip|courtFee|erpApproval|other",
              "voucherNumber": "string|null",
              "issueDateISO": "YYYY-MM-DD|null",
              "amount": 0.0,
              "taxAmount": 0.0,
              "direction": "receivable|payable",
              "counterpartyName": "string|null",
              "countsTowardFulfilled": true,
              "note": "string|null",
              "quote": "string|null",
              "pageRef": "string|null"
            }
          ],
          "noticeDraft": {"title": "string", "recipientSuggestion": "string|null", "body": "string", "quote": "string|null"},
          "sourceQuote": "string|null",
          "pageRef": "string|null"
        }
      ],
      "excelColumnMapping": {"sheetName": "string|null", "headerRowNumber": 1, "caseNameColumn": "string|null", "caseNumberColumn": "string|null", "courtColumn": "string|null", "plaintiffColumn": "string|null", "defendantColumn": "string|null", "claimAmountColumn": "string|null", "fulfilledAmountColumn": "string|null", "deadlineDateColumn": "string|null", "deadlineTitleColumn": "string|null", "noteColumn": "string|null"},
      "summaryNote": "string|null"
    }
    """
}

struct AIWireIntentOption: Codable, Equatable, Hashable, Sendable {
    var id: String
    var title: String?
    var subtitle: String?
    var isRecommended: Bool?
    var confidence: String?
}

struct AIWireParty: Codable, Equatable, Hashable, Sendable {
    var name: String
    var role: String?
    var side: String?
    var quote: String?
    var pageRef: String?

    init(name: String, role: String? = nil, side: String? = nil, quote: String? = nil, pageRef: String? = nil) {
        self.name = name
        self.role = role
        self.side = side
        self.quote = quote
        self.pageRef = pageRef
    }
}

struct AIWireStatutoryTrigger: Codable, Equatable, Hashable, Sendable {
    var triggerEvent: String
    var anchorDateISO: String?
    var periodDays: Int
    var excludeAnchorDay: Bool?
    var rollWeekendEndToWorkday: Bool?
    var statutoryBasis: String?

    init(
        triggerEvent: String,
        anchorDateISO: String? = nil,
        periodDays: Int,
        excludeAnchorDay: Bool? = true,
        rollWeekendEndToWorkday: Bool? = true,
        statutoryBasis: String? = nil
    ) {
        self.triggerEvent = triggerEvent
        self.anchorDateISO = anchorDateISO
        self.periodDays = periodDays
        self.excludeAnchorDay = excludeAnchorDay
        self.rollWeekendEndToWorkday = rollWeekendEndToWorkday
        self.statutoryBasis = statutoryBasis
    }

    private enum CodingKeys: String, CodingKey {
        case triggerEvent, anchorDateISO, periodDays, excludeAnchorDay, rollWeekendEndToWorkday, statutoryBasis
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.triggerEvent = (try? container.decodeIfPresent(String.self, forKey: .triggerEvent)) ?? "法定期限"
        self.anchorDateISO = try? container.decodeIfPresent(String.self, forKey: .anchorDateISO)
        self.periodDays = decodeFlexibleInt(container, forKey: .periodDays) ?? 0
        self.excludeAnchorDay = try? container.decodeIfPresent(Bool.self, forKey: .excludeAnchorDay)
        self.rollWeekendEndToWorkday = try? container.decodeIfPresent(Bool.self, forKey: .rollWeekendEndToWorkday)
        self.statutoryBasis = try? container.decodeIfPresent(String.self, forKey: .statutoryBasis)
    }
}

struct AIWireNode: Codable, Equatable, Hashable, Sendable {
    var title: String
    var kind: String?
    var status: String?
    var startDateISO: String?
    var endDateISO: String?
    var includesTime: Bool?
    var deadlineKind: String?
    var scopeSummary: String?
    var notes: String?
    var amount: Double?
    var paymentDirection: String?
    var checklistTitles: [String]?
    var statutoryTrigger: AIWireStatutoryTrigger?
    var relativeDatePhrase: String?
    var quote: String?
    var pageRef: String?

    init(
        title: String,
        kind: String? = nil,
        status: String? = nil,
        startDateISO: String? = nil,
        endDateISO: String? = nil,
        includesTime: Bool? = nil,
        deadlineKind: String? = nil,
        scopeSummary: String? = nil,
        notes: String? = nil,
        amount: Double? = nil,
        paymentDirection: String? = nil,
        checklistTitles: [String]? = nil,
        statutoryTrigger: AIWireStatutoryTrigger? = nil,
        relativeDatePhrase: String? = nil,
        quote: String? = nil,
        pageRef: String? = nil
    ) {
        self.title = title
        self.kind = kind
        self.status = status
        self.startDateISO = startDateISO
        self.endDateISO = endDateISO
        self.includesTime = includesTime
        self.deadlineKind = deadlineKind
        self.scopeSummary = scopeSummary
        self.notes = notes
        self.amount = amount
        self.paymentDirection = paymentDirection
        self.checklistTitles = checklistTitles
        self.statutoryTrigger = statutoryTrigger
        self.relativeDatePhrase = relativeDatePhrase
        self.quote = quote
        self.pageRef = pageRef
    }

    private enum CodingKeys: String, CodingKey {
        case title, kind, status, startDateISO, endDateISO, includesTime, deadlineKind
        case scopeSummary, notes, amount, paymentDirection, checklistTitles
        case statutoryTrigger, relativeDatePhrase, quote, pageRef
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.title = (try? container.decodeIfPresent(String.self, forKey: .title)) ?? ""
        self.kind = try? container.decodeIfPresent(String.self, forKey: .kind)
        self.status = try? container.decodeIfPresent(String.self, forKey: .status)
        self.startDateISO = try? container.decodeIfPresent(String.self, forKey: .startDateISO)
        self.endDateISO = try? container.decodeIfPresent(String.self, forKey: .endDateISO)
        self.includesTime = try? container.decodeIfPresent(Bool.self, forKey: .includesTime)
        self.deadlineKind = try? container.decodeIfPresent(String.self, forKey: .deadlineKind)
        self.scopeSummary = try? container.decodeIfPresent(String.self, forKey: .scopeSummary)
        self.notes = try? container.decodeIfPresent(String.self, forKey: .notes)
        self.amount = decodeFlexibleDouble(container, forKey: .amount)
        self.paymentDirection = try? container.decodeIfPresent(String.self, forKey: .paymentDirection)
        self.checklistTitles = try? container.decodeIfPresent([String].self, forKey: .checklistTitles)
        self.statutoryTrigger = try? container.decodeIfPresent(AIWireStatutoryTrigger.self, forKey: .statutoryTrigger)
        self.relativeDatePhrase = try? container.decodeIfPresent(String.self, forKey: .relativeDatePhrase)
        self.quote = try? container.decodeIfPresent(String.self, forKey: .quote)
        self.pageRef = try? container.decodeIfPresent(String.self, forKey: .pageRef)
    }
}

struct AIWireVoucher: Codable, Equatable, Hashable, Sendable {
    var kind: String?
    var voucherNumber: String?
    var issueDateISO: String?
    var amount: Double
    var taxAmount: Double?
    var direction: String?
    var counterpartyName: String?
    var countsTowardFulfilled: Bool?
    var note: String?
    var quote: String?
    var pageRef: String?

    init(
        kind: String? = nil,
        voucherNumber: String? = nil,
        issueDateISO: String? = nil,
        amount: Double,
        taxAmount: Double? = nil,
        direction: String? = nil,
        counterpartyName: String? = nil,
        countsTowardFulfilled: Bool? = true,
        note: String? = nil,
        quote: String? = nil,
        pageRef: String? = nil
    ) {
        self.kind = kind
        self.voucherNumber = voucherNumber
        self.issueDateISO = issueDateISO
        self.amount = amount
        self.taxAmount = taxAmount
        self.direction = direction
        self.counterpartyName = counterpartyName
        self.countsTowardFulfilled = countsTowardFulfilled
        self.note = note
        self.quote = quote
        self.pageRef = pageRef
    }

    private enum CodingKeys: String, CodingKey {
        case kind, voucherNumber, issueDateISO, amount, taxAmount, direction
        case counterpartyName, countsTowardFulfilled, note, quote, pageRef
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.kind = try? container.decodeIfPresent(String.self, forKey: .kind)
        self.voucherNumber = try? container.decodeIfPresent(String.self, forKey: .voucherNumber)
        self.issueDateISO = try? container.decodeIfPresent(String.self, forKey: .issueDateISO)
        self.amount = decodeFlexibleDouble(container, forKey: .amount) ?? 0
        self.taxAmount = decodeFlexibleDouble(container, forKey: .taxAmount)
        self.direction = try? container.decodeIfPresent(String.self, forKey: .direction)
        self.counterpartyName = try? container.decodeIfPresent(String.self, forKey: .counterpartyName)
        self.countsTowardFulfilled = try? container.decodeIfPresent(Bool.self, forKey: .countsTowardFulfilled)
        self.note = try? container.decodeIfPresent(String.self, forKey: .note)
        self.quote = try? container.decodeIfPresent(String.self, forKey: .quote)
        self.pageRef = try? container.decodeIfPresent(String.self, forKey: .pageRef)
    }
}

struct AIWireNoticeDraft: Codable, Equatable, Hashable, Sendable {
    var title: String
    var recipientSuggestion: String?
    var body: String
    var quote: String?
}

struct AIWireExtractedItem: Codable, Equatable, Hashable, Sendable {
    var title: String?
    var documentKind: String?
    var recommendedIntent: String?
    var intentAlternatives: [AIWireIntentOption]?
    var confidence: String?
    var caseNumber: String?
    var caseNumbers: [String]?
    var caseName: String?
    var court: String?
    var causeOfAction: String?
    var caseSummary: String?
    var businessProject: String?
    var registrationUnit: String?
    var claimAmount: Double?
    var frozenAmount: Double?
    var direction: String?
    var riskHighlights: [String]?
    var extraNote: String?
    var proceedingStage: String?
    var proceedingFilingDateISO: String?
    var proceedingClosedDateISO: String?
    var proceedingClosureMethod: String?
    var deliveryDateISO: String?
    var deliveryDateLabel: String?
    var parties: [AIWireParty]?
    var nodes: [AIWireNode]?
    var vouchers: [AIWireVoucher]?
    var noticeDraft: AIWireNoticeDraft?
    var sourceQuote: String?
    var pageRef: String?

    init(
        title: String? = nil,
        documentKind: String? = nil,
        recommendedIntent: String? = nil,
        intentAlternatives: [AIWireIntentOption]? = nil,
        confidence: String? = nil,
        caseNumber: String? = nil,
        caseNumbers: [String]? = nil,
        caseName: String? = nil,
        court: String? = nil,
        causeOfAction: String? = nil,
        caseSummary: String? = nil,
        businessProject: String? = nil,
        registrationUnit: String? = nil,
        claimAmount: Double? = nil,
        frozenAmount: Double? = nil,
        direction: String? = nil,
        riskHighlights: [String]? = nil,
        extraNote: String? = nil,
        proceedingStage: String? = nil,
        proceedingFilingDateISO: String? = nil,
        proceedingClosedDateISO: String? = nil,
        proceedingClosureMethod: String? = nil,
        deliveryDateISO: String? = nil,
        deliveryDateLabel: String? = nil,
        parties: [AIWireParty]? = nil,
        nodes: [AIWireNode]? = nil,
        vouchers: [AIWireVoucher]? = nil,
        noticeDraft: AIWireNoticeDraft? = nil,
        sourceQuote: String? = nil,
        pageRef: String? = nil
    ) {
        self.title = title
        self.documentKind = documentKind
        self.recommendedIntent = recommendedIntent
        self.intentAlternatives = intentAlternatives
        self.confidence = confidence
        self.caseNumber = caseNumber
        self.caseNumbers = caseNumbers
        self.caseName = caseName
        self.court = court
        self.causeOfAction = causeOfAction
        self.caseSummary = caseSummary
        self.businessProject = businessProject
        self.registrationUnit = registrationUnit
        self.claimAmount = claimAmount
        self.frozenAmount = frozenAmount
        self.direction = direction
        self.riskHighlights = riskHighlights
        self.extraNote = extraNote
        self.proceedingStage = proceedingStage
        self.proceedingFilingDateISO = proceedingFilingDateISO
        self.proceedingClosedDateISO = proceedingClosedDateISO
        self.proceedingClosureMethod = proceedingClosureMethod
        self.deliveryDateISO = deliveryDateISO
        self.deliveryDateLabel = deliveryDateLabel
        self.parties = parties
        self.nodes = nodes
        self.vouchers = vouchers
        self.noticeDraft = noticeDraft
        self.sourceQuote = sourceQuote
        self.pageRef = pageRef
    }

    private enum CodingKeys: String, CodingKey {
        case title, documentKind, recommendedIntent, intentAlternatives, confidence
        case caseNumber, caseNumbers, caseName, court, causeOfAction, caseSummary
        case businessProject, registrationUnit, claimAmount, frozenAmount, direction
        case riskHighlights, extraNote, proceedingStage, proceedingFilingDateISO
        case proceedingClosedDateISO, proceedingClosureMethod, deliveryDateISO, deliveryDateLabel
        case parties, nodes, vouchers, noticeDraft, sourceQuote, pageRef
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.title = try? container.decodeIfPresent(String.self, forKey: .title)
        self.documentKind = try? container.decodeIfPresent(String.self, forKey: .documentKind)
        self.recommendedIntent = try? container.decodeIfPresent(String.self, forKey: .recommendedIntent)
        self.intentAlternatives = try? container.decodeIfPresent([AIWireIntentOption].self, forKey: .intentAlternatives)
        self.confidence = try? container.decodeIfPresent(String.self, forKey: .confidence)
        self.caseNumber = try? container.decodeIfPresent(String.self, forKey: .caseNumber)
        self.caseNumbers = try? container.decodeIfPresent([String].self, forKey: .caseNumbers)
        self.caseName = try? container.decodeIfPresent(String.self, forKey: .caseName)
        self.court = try? container.decodeIfPresent(String.self, forKey: .court)
        self.causeOfAction = try? container.decodeIfPresent(String.self, forKey: .causeOfAction)
        self.caseSummary = try? container.decodeIfPresent(String.self, forKey: .caseSummary)
        self.businessProject = try? container.decodeIfPresent(String.self, forKey: .businessProject)
        self.registrationUnit = try? container.decodeIfPresent(String.self, forKey: .registrationUnit)
        self.claimAmount = decodeFlexibleDouble(container, forKey: .claimAmount)
        self.frozenAmount = decodeFlexibleDouble(container, forKey: .frozenAmount)
        self.direction = try? container.decodeIfPresent(String.self, forKey: .direction)
        self.riskHighlights = try? container.decodeIfPresent([String].self, forKey: .riskHighlights)
        self.extraNote = try? container.decodeIfPresent(String.self, forKey: .extraNote)
        self.proceedingStage = try? container.decodeIfPresent(String.self, forKey: .proceedingStage)
        self.proceedingFilingDateISO = try? container.decodeIfPresent(String.self, forKey: .proceedingFilingDateISO)
        self.proceedingClosedDateISO = try? container.decodeIfPresent(String.self, forKey: .proceedingClosedDateISO)
        self.proceedingClosureMethod = try? container.decodeIfPresent(String.self, forKey: .proceedingClosureMethod)
        self.deliveryDateISO = try? container.decodeIfPresent(String.self, forKey: .deliveryDateISO)
        self.deliveryDateLabel = try? container.decodeIfPresent(String.self, forKey: .deliveryDateLabel)
        self.parties = try? container.decodeIfPresent([AIWireParty].self, forKey: .parties)
        self.nodes = try? container.decodeIfPresent([AIWireNode].self, forKey: .nodes)
        self.vouchers = try? container.decodeIfPresent([AIWireVoucher].self, forKey: .vouchers)
        self.noticeDraft = try? container.decodeIfPresent(AIWireNoticeDraft.self, forKey: .noticeDraft)
        self.sourceQuote = try? container.decodeIfPresent(String.self, forKey: .sourceQuote)
        self.pageRef = try? container.decodeIfPresent(String.self, forKey: .pageRef)
    }

    var hasMeaningfulContent: Bool {
        title.trimmedNonEmpty != nil
            || caseNumber.trimmedNonEmpty != nil
            || !(caseNumbers ?? []).isEmpty
            || caseName.trimmedNonEmpty != nil
            || !(parties ?? []).isEmpty
            || !(nodes ?? []).isEmpty
            || !(vouchers ?? []).isEmpty
            || deliveryDateISO.trimmedNonEmpty != nil
            || noticeDraft != nil
    }
}

private func decodeFlexibleDouble<K: CodingKey>(
    _ container: KeyedDecodingContainer<K>,
    forKey key: K
) -> Double? {
    if let value = try? container.decodeIfPresent(Double.self, forKey: key) {
        return value.isFinite ? value : nil
    }
    if let intVal = try? container.decodeIfPresent(Int.self, forKey: key) {
        return Double(intVal)
    }
    if let raw = try? container.decodeIfPresent(String.self, forKey: key) {
        return AIRelativeDateResolver.parseAmountString(raw)
    }
    return nil
}

private func decodeFlexibleInt<K: CodingKey>(
    _ container: KeyedDecodingContainer<K>,
    forKey key: K
) -> Int? {
    if let value = try? container.decodeIfPresent(Int.self, forKey: key) {
        return value
    }
    if let doubleVal = try? container.decodeIfPresent(Double.self, forKey: key), doubleVal.isFinite {
        return Int(doubleVal.rounded())
    }
    if let raw = try? container.decodeIfPresent(String.self, forKey: key) {
        return Int(raw.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    return nil
}

// MARK: - Deterministic Date, Amount & Chinese Relative Time Resolver

/// 确定性日期解析与中文相对时间短语计算引擎（绝不依赖 LLM 算日期）。
enum AIRelativeDateResolver {
    static func parseDate(
        _ raw: String?,
        referenceDate: Date,
        calendar: Calendar = .current
    ) -> (date: Date, includesTime: Bool)? {
        guard let trimmed = raw.trimmedNonEmpty else { return nil }

        // 1. ISO-8601 带时区 / 毫秒
        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = isoFrac.date(from: trimmed) {
            return (d, true)
        }
        let isoStd = ISO8601DateFormatter()
        isoStd.formatOptions = [.withInternetDateTime]
        if let d = isoStd.date(from: trimmed) {
            return (d, true)
        }

        // 2. 年月日 + 可选时分（2026-12-20 09:30 / 2026年12月20日 14时30分）
        let ns = trimmed as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        if let match = ymdTimeRegex.firstMatch(in: trimmed, range: fullRange) {
            let y = Int(ns.substring(with: match.range(at: 1))) ?? 0
            let m = Int(ns.substring(with: match.range(at: 2))) ?? 0
            let d = Int(ns.substring(with: match.range(at: 3))) ?? 0
            var comps = DateComponents()
            comps.year = y
            comps.month = m
            comps.day = d
            var hasTime = false
            if match.range(at: 4).location != NSNotFound,
               match.range(at: 5).location != NSNotFound,
               let hour = Int(ns.substring(with: match.range(at: 4))),
               let minute = Int(ns.substring(with: match.range(at: 5))),
               (0...23).contains(hour), (0...59).contains(minute) {
                comps.hour = hour
                comps.minute = minute
                hasTime = true
            }
            if let date = calendar.date(from: comps) {
                return (date, hasTime)
            }
        }

        // 3. 缺省年份的月日（12月20日）
        if let match = mdRegex.firstMatch(in: trimmed, range: fullRange) {
            let m = Int(ns.substring(with: match.range(at: 1))) ?? 0
            let d = Int(ns.substring(with: match.range(at: 2))) ?? 0
            let refYear = calendar.component(.year, from: referenceDate)
            var comps = DateComponents()
            comps.year = refYear
            comps.month = m
            comps.day = d
            if let date = calendar.date(from: comps) {
                return (date, false)
            }
        }

        // 4. 兜底识别中文相对时间短语
        if let relative = resolveRelativePhrase(trimmed, relativeTo: referenceDate, calendar: calendar) {
            return (relative, false)
        }

        return nil
    }

    /// 按 ISO 周一至周日规则将中文相对日期短语确定性解析为自然日。
    static func resolveRelativePhrase(
        _ phrase: String,
        relativeTo referenceDate: Date,
        calendar: Calendar = .current
    ) -> Date? {
        let cleaned = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        let baseDay = calendar.startOfDay(for: referenceDate)

        if cleaned.contains("今天") || cleaned.contains("今日") || cleaned.contains("当天") {
            return baseDay
        }
        if cleaned.contains("明天") || cleaned.contains("明日") {
            return calendar.date(byAdding: .day, value: 1, to: baseDay)
        }
        if cleaned.contains("后天") {
            return calendar.date(byAdding: .day, value: 2, to: baseDay)
        }
        if cleaned.contains("昨天") || cleaned.contains("昨日") {
            return calendar.date(byAdding: .day, value: -1, to: baseDay)
        }

        // 周一=0 ... 周日=6
        let weekday = calendar.component(.weekday, from: baseDay)
        let mondayOffset = (weekday + 5) % 7
        let thisMonday = calendar.date(byAdding: .day, value: -mondayOffset, to: baseDay) ?? baseDay

        let ns = cleaned as NSString
        let range = NSRange(location: 0, length: ns.length)
        if let match = weekdayPhraseRegex.firstMatch(in: cleaned, range: range) {
            let prefix = match.range(at: 1).location != NSNotFound ? ns.substring(with: match.range(at: 1)) : ""
            let dayToken = ns.substring(with: match.range(at: 2))
            if let targetMonIdx = chineseWeekdayToMondayIndex(dayToken) {
                if prefix.contains("下下") {
                    return calendar.date(byAdding: .day, value: 14 + targetMonIdx, to: thisMonday)
                } else if prefix.contains("下") {
                    return calendar.date(byAdding: .day, value: 7 + targetMonIdx, to: thisMonday)
                } else if prefix.contains("本") || prefix.contains("这") {
                    return calendar.date(byAdding: .day, value: targetMonIdx, to: thisMonday)
                } else {
                    let candidate = calendar.date(byAdding: .day, value: targetMonIdx, to: thisMonday) ?? baseDay
                    if candidate < baseDay {
                        return calendar.date(byAdding: .day, value: 7, to: candidate)
                    }
                    return candidate
                }
            }
        }

        // N日内 / N天内 / N日后 / N天后（支持中文数字如「三日内」「十五日内」）
        if let match = relativeDaysRegex.firstMatch(in: cleaned, range: range) {
            let token = ns.substring(with: match.range(at: 1))
            if let days = parseSmallPositiveInt(token), days > 0 {
                return calendar.date(byAdding: .day, value: days, to: baseDay)
            }
        }

        if cleaned.contains("下月底") || cleaned.contains("下月末") {
            if let nextMonth = calendar.date(byAdding: .month, value: 1, to: baseDay) {
                return endOfMonth(for: nextMonth, calendar: calendar)
            }
        }
        if cleaned.contains("月底") || cleaned.contains("月末") {
            return endOfMonth(for: baseDay, calendar: calendar)
        }
        if cleaned.contains("年底") || cleaned.contains("年末") {
            let year = calendar.component(.year, from: baseDay)
            return calendar.date(from: DateComponents(year: year, month: 12, day: 31))
        }

        return nil
    }

    static func extractRelativePhrase(from text: String) -> String? {
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        if let match = weekdayPhraseRegex.firstMatch(in: text, range: range) {
            return ns.substring(with: match.range)
        }
        if let match = relativeDaysRegex.firstMatch(in: text, range: range) {
            return ns.substring(with: match.range)
        }
        for literal in ["下月底前", "下月底", "本月底前", "月底前", "本月底", "年底前", "后天", "明天", "明日", "今天", "今日"] {
            if text.contains(literal) {
                return literal
            }
        }
        return nil
    }

    static func parseAmountString(_ raw: String) -> Double? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let isWan = text.contains("万")
        text = text
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "￥", with: "")
            .replacingOccurrences(of: "人民币", with: "")
            .replacingOccurrences(of: "RMB", with: "")
            .replacingOccurrences(of: "万元", with: "")
            .replacingOccurrences(of: "万", with: "")
            .replacingOccurrences(of: "元", with: "")
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "，", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(text), value.isFinite else { return nil }
        return isWan ? value * 10_000.0 : value
    }

    private static func endOfMonth(for date: Date, calendar: Calendar) -> Date? {
        let comps = calendar.dateComponents([.year, .month], from: date)
        guard let monthStart = calendar.date(from: comps),
              let nextMonth = calendar.date(byAdding: .month, value: 1, to: monthStart) else {
            return nil
        }
        return calendar.date(byAdding: .day, value: -1, to: nextMonth)
    }

    private static func chineseWeekdayToMondayIndex(_ token: String) -> Int? {
        switch token {
        case "一": return 0
        case "二": return 1
        case "三": return 2
        case "四": return 3
        case "五": return 4
        case "六": return 5
        case "日", "天": return 6
        default: return nil
        }
    }

    private static func parseSmallPositiveInt(_ token: String) -> Int? {
        if let arabic = Int(token), arabic > 0 {
            return arabic
        }
        let digitMap: [Character: Int] = [
            "零": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
            "五": 5, "六": 6, "七": 7, "八": 8, "九": 9,
        ]
        if token == "十" { return 10 }
        let chars = Array(token)
        if chars.count == 1, let v = digitMap[chars[0]] {
            return v
        }
        if let tenIdx = chars.firstIndex(of: "十") {
            let tensPart = tenIdx == 0 ? 1 : (digitMap[chars[tenIdx - 1]] ?? 0)
            let onesPart = (tenIdx + 1 < chars.count) ? (digitMap[chars[tenIdx + 1]] ?? 0) : 0
            let total = tensPart * 10 + onesPart
            return total > 0 ? total : nil
        }
        return nil
    }

    private static let ymdTimeRegex = try! NSRegularExpression(
        pattern: #"((?:19|20)\d{2})[-/.年](\d{1,2})[-/.月](\d{1,2})日?(?:[T\s]+(\d{1,2})[:时](\d{1,2}))?"#
    )

    private static let mdRegex = try! NSRegularExpression(
        pattern: #"(\d{1,2})月(\d{1,2})日"#
    )

    private static let weekdayPhraseRegex = try! NSRegularExpression(
        pattern: #"(下下|下|本|这)?(?:星期|周)([一二三四五六日天])"#
    )

    private static let relativeDaysRegex = try! NSRegularExpression(
        pattern: #"(\d{1,3}|[一二两三四五六七八九十]{1,3})\s*(?:个工作)?[日天](?:内|之内|以内|后|之后)"#
    )
}

// MARK: - Offline Local Rule-Based Fallback Engine

/// 离线规则兜底抽取引擎：当未配置/连不上 AI 端点或用户显式开启纯离线规则模式时，
/// 仍可直接从预处理文书中产出结构化提案供 5 类消歧审核。
enum LocalHeuristicExtractionEngine {
    static func extract(
        from doc: PreparedIngestDocument,
        referenceDate: Date,
        calendar: Calendar = .current
    ) -> AIWireExtractionResponse {
        // 1. Excel 工作簿：自动生成列映射 + 样本/全量行提案
        if let excelPreview = doc.excelPreview, let primarySheet = excelPreview.primarySheet {
            let mapping = inferExcelMapping(from: primarySheet)
            if let sourceURL = doc.sourceURL,
               let xlsxData = try? Data(contentsOf: sourceURL),
               let expanded = try? DocumentIngestionService.expandExcelRows(xlsxData: xlsxData, mapping: mapping),
               !expanded.isEmpty {
                let items = expanded.prefix(200).map { mapExcelRowToWireItem($0, fileName: doc.sourceFileName) }
                return AIWireExtractionResponse(
                    items: items,
                    excelColumnMapping: mapping,
                    summaryNote: "离线规则引擎已按表头自动映射展开 \(items.count) 条台账记录"
                )
            }
            return AIWireExtractionResponse(
                items: [],
                excelColumnMapping: mapping,
                summaryNote: "离线规则引擎已生成 Excel 列映射建议"
            )
        }

        let fullText = doc.combinedText
        let kind = doc.detectedKindHint

        // 2. ERP Markdown 表格截图：按行拆分为多条独立提案
        if let erpItems = extractERPMarkdownTableItems(from: fullText, fileName: doc.sourceFileName),
           !erpItems.isEmpty {
            return AIWireExtractionResponse(
                items: erpItems,
                summaryNote: "离线规则引擎从表格中解析出 \(erpItems.count) 条业务记录"
            )
        }

        let caseNumbers = doc.allDetectedCaseNumbers
        let primaryDocket = caseNumbers.first
        let court = extractCourt(from: fullText)
        let parties = extractParties(from: fullText)
        let dates = doc.pages.flatMap(\.detectedDates)
        let amounts = extractNumericAmounts(from: fullText)

        switch kind {
        case .deliveryReceipt:
            let deliveryISO = extractLabeledDate(
                in: fullText,
                labels: ["签收日期", "送达日期", "投递日期", "签收时间", "送达时间"]
            ) ?? dates.last ?? dates.first
            let item = AIWireExtractedItem(
                title: "送达回证：\(doc.sourceFileName)",
                documentKind: AIDocumentKind.deliveryReceipt.rawValue,
                recommendedIntent: AIProposalIntentKind.attachArchiveOnly.rawValue,
                confidence: AIConfidenceLevel.medium.rawValue,
                caseNumber: primaryDocket,
                caseNumbers: caseNumbers,
                caseName: buildCaseName(docket: primaryDocket, parties: parties, fallback: doc.sourceFileName),
                court: court,
                deliveryDateISO: deliveryISO,
                deliveryDateLabel: fullText.contains("EMS") ? "EMS 送达签收日" : "送达回证签收日",
                parties: parties,
                sourceQuote: String(fullText.prefix(160)),
                pageRef: "第1页"
            )
            return AIWireExtractionResponse(items: [item])

        case .courtSummons:
            let isReschedule = ["延期", "改期", "变更为", "调整至", "顺延至", "推迟至"].contains { fullText.contains($0) }
            let hearingDate = extractLabeledDate(
                in: fullText,
                labels: ["变更为", "调整至", "开庭时间", "开庭日期", "传唤时间"]
            ) ?? dates.last ?? dates.first
            let stage: ProceedingStage = primaryDocket.map(ProceedingStage.infer(from:)) ?? .firstInstance
            let nodeTitle = stage == .secondInstance ? "二审开庭" : "一审开庭"
            let hearingNode = AIWireNode(
                title: nodeTitle,
                kind: NodeKind.milestone.rawValue,
                status: NodeStatus.notStarted.rawValue,
                endDateISO: hearingDate,
                includesTime: hearingDate?.contains(":") ?? false,
                deadlineKind: DeadlineKind.statutory.rawValue,
                notes: isReschedule ? "法院通知开庭时间变更" : "法院传票载明开庭时间",
                quote: String(fullText.prefix(140)),
                pageRef: "第1页"
            )
            let item = AIWireExtractedItem(
                title: isReschedule ? "开庭改期通知：\(doc.sourceFileName)" : "法院传票：\(doc.sourceFileName)",
                documentKind: AIDocumentKind.courtSummons.rawValue,
                recommendedIntent: (isReschedule ? AIProposalIntentKind.rescheduleExistingNode : AIProposalIntentKind.createOrUpdateCaseAndNodes).rawValue,
                confidence: AIConfidenceLevel.medium.rawValue,
                caseNumber: primaryDocket,
                caseNumbers: caseNumbers,
                caseName: buildCaseName(docket: primaryDocket, parties: parties, fallback: doc.sourceFileName),
                court: court,
                proceedingStage: stage.rawValue,
                parties: parties,
                nodes: [hearingNode],
                sourceQuote: String(fullText.prefix(160)),
                pageRef: "第1页"
            )
            return AIWireExtractionResponse(items: [item])

        case .courtRulingOrJudgment:
            let isRuling = fullText.contains("裁定书") || fullText.contains("裁定如下")
            let appealDays = isRuling ? 10 : 15
            let explicitServiceDate = extractLabeledDate(
                in: fullText,
                labels: ["签收日期", "送达日期", "送达回证"]
            )
            let appealNode = AIWireNode(
                title: isRuling ? "裁定上诉期届满" : "判决上诉期届满",
                kind: NodeKind.milestone.rawValue,
                status: NodeStatus.notStarted.rawValue,
                deadlineKind: DeadlineKind.statutory.rawValue,
                notes: "自法律文书送达次日起 \(appealDays) 日内",
                statutoryTrigger: AIWireStatutoryTrigger(
                    triggerEvent: isRuling ? "民事裁定书送达" : "民事判决书送达",
                    anchorDateISO: explicitServiceDate,
                    periodDays: appealDays,
                    excludeAnchorDay: true,
                    rollWeekendEndToWorkday: true,
                    statutoryBasis: isRuling ? "《民事诉讼法》第171条（裁定上诉期10日）" : "《民事诉讼法》第171条（判决上诉期15日）"
                ),
                quote: String(fullText.prefix(160)),
                pageRef: "第\(doc.pages.count)页"
            )
            let item = AIWireExtractedItem(
                title: isRuling ? "民事裁定书：\(doc.sourceFileName)" : "民事判决书：\(doc.sourceFileName)",
                documentKind: AIDocumentKind.courtRulingOrJudgment.rawValue,
                recommendedIntent: AIProposalIntentKind.createOrUpdateCaseAndNodes.rawValue,
                confidence: AIConfidenceLevel.medium.rawValue,
                caseNumber: primaryDocket,
                caseNumbers: caseNumbers,
                caseName: buildCaseName(docket: primaryDocket, parties: parties, fallback: doc.sourceFileName),
                court: court,
                claimAmount: amounts.max(),
                proceedingStage: primaryDocket.map(ProceedingStage.infer(from:))?.rawValue,
                parties: parties,
                nodes: [appealNode],
                sourceQuote: String(fullText.prefix(160)),
                pageRef: "第1页"
            )
            return AIWireExtractionResponse(items: [item])

        case .invoiceOrReceipt:
            let voucherKind: VoucherKind
            if fullText.contains("诉讼费") || fullText.contains("保全费") {
                voucherKind = .courtFee
            } else if fullText.contains("银行回单") || fullText.contains("电子回单") || fullText.contains("流水") {
                voucherKind = .bankSlip
            } else if fullText.contains("收据") {
                voucherKind = .receipt
            } else {
                voucherKind = .invoice
            }
            let voucherNumber = extractVoucherNumber(from: fullText)
            let amount = amounts.max() ?? 0
            let counterparty = parties.first?.name ?? extractCounterparty(from: fullText)
            let voucher = AIWireVoucher(
                kind: voucherKind.rawValue,
                voucherNumber: voucherNumber,
                issueDateISO: dates.first,
                amount: amount,
                direction: fullText.contains("付款") || fullText.contains("应付") ? PaymentDirection.payable.rawValue : PaymentDirection.receivable.rawValue,
                counterpartyName: counterparty,
                countsTowardFulfilled: voucherKind != .courtFee,
                note: doc.sourceFileName,
                quote: String(fullText.prefix(160)),
                pageRef: "第1页"
            )
            let item = AIWireExtractedItem(
                title: "\(voucherKind.label)：\(doc.sourceFileName)",
                documentKind: AIDocumentKind.invoiceOrReceipt.rawValue,
                recommendedIntent: AIProposalIntentKind.recordFulfilledVoucher.rawValue,
                confidence: AIConfidenceLevel.medium.rawValue,
                caseNumber: primaryDocket,
                caseNumbers: caseNumbers,
                caseName: buildCaseName(docket: primaryDocket, parties: parties, fallback: doc.sourceFileName),
                parties: counterparty.map { [AIWireParty(name: $0)] } ?? parties,
                vouchers: amount > 0 ? [voucher] : [],
                sourceQuote: String(fullText.prefix(160)),
                pageRef: "第1页"
            )
            return AIWireExtractionResponse(items: [item])

        case .chatScreenshot, .generalNotice, .pleadingOrEvidence, .erpScreenshot, .excelLedger:
            let relativePhrase = AIRelativeDateResolver.extractRelativePhrase(from: fullText)
            let paidAmount = extractPatternAmount(in: fullText, prefixes: ["先付", "实付", "已付", "首期付", "先转", "已转", "收到"])
            let remainderAmount = extractPatternAmount(in: fullText, prefixes: ["余", "剩余", "尾款", "差额"])
            var nodes: [AIWireNode] = []

            if let paidAmount, let remainderAmount {
                nodes.append(AIWireNode(
                    title: "实付款项确认",
                    kind: NodeKind.milestone.rawValue,
                    status: NodeStatus.done.rawValue,
                    endDateISO: dates.first ?? XlsxReader.formatDateYMD(referenceDate),
                    deadlineKind: DeadlineKind.planned.rawValue,
                    notes: "沟通记录载明先行支付 ¥\(AIEntityResolutionEngine.formatCurrency(paidAmount))",
                    amount: paidAmount,
                    paymentDirection: PaymentDirection.receivable.rawValue,
                    quote: String(fullText.prefix(160)),
                    pageRef: "第1页"
                ))
                nodes.append(AIWireNode(
                    title: "尾款结清待办",
                    kind: NodeKind.task.rawValue,
                    status: NodeStatus.notStarted.rawValue,
                    deadlineKind: DeadlineKind.planned.rawValue,
                    notes: "沟通记录约定剩余尾款 ¥\(AIEntityResolutionEngine.formatCurrency(remainderAmount))",
                    amount: remainderAmount,
                    paymentDirection: PaymentDirection.receivable.rawValue,
                    relativeDatePhrase: relativePhrase,
                    quote: String(fullText.prefix(160)),
                    pageRef: "第1页"
                ))
            } else if relativePhrase != nil || !dates.isEmpty || !amounts.isEmpty {
                let isPayment = !amounts.isEmpty
                nodes.append(AIWireNode(
                    title: isPayment ? "款项跟进待办" : "沟通事项跟进",
                    kind: NodeKind.task.rawValue,
                    status: NodeStatus.notStarted.rawValue,
                    endDateISO: relativePhrase == nil ? dates.first : nil,
                    deadlineKind: DeadlineKind.planned.rawValue,
                    notes: String(fullText.prefix(200)),
                    amount: paidAmount ?? remainderAmount ?? amounts.first,
                    paymentDirection: isPayment ? PaymentDirection.receivable.rawValue : nil,
                    relativeDatePhrase: relativePhrase,
                    quote: String(fullText.prefix(160)),
                    pageRef: "第1页"
                ))
            }

            let draft = AIWireNoticeDraft(
                title: "事项同步纪要：\(doc.sourceFileName)",
                recipientSuggestion: parties.first?.name,
                body: String(fullText.prefix(400)),
                quote: String(fullText.prefix(120))
            )
            let intent: AIProposalIntentKind = !nodes.isEmpty
                ? ((paidAmount != nil || remainderAmount != nil || !amounts.isEmpty) ? .createPaymentTodoNode : .createOrUpdateCaseAndNodes)
                : .draftNoticeOnly

            let item = AIWireExtractedItem(
                title: doc.sourceFileName,
                documentKind: kind.rawValue,
                recommendedIntent: intent.rawValue,
                confidence: AIConfidenceLevel.low.rawValue,
                caseNumber: primaryDocket,
                caseNumbers: caseNumbers,
                caseName: buildCaseName(docket: primaryDocket, parties: parties, fallback: doc.sourceFileName),
                court: court,
                claimAmount: amounts.max(),
                parties: parties,
                nodes: nodes,
                noticeDraft: draft,
                sourceQuote: String(fullText.prefix(160)),
                pageRef: "第1页"
            )
            return AIWireExtractionResponse(items: [item])
        }
    }

    // MARK: - Heuristic Helpers

    private static func inferExcelMapping(from sheet: AIExcelSheetSample) -> AIExcelColumnMapping {
        var mapping = AIExcelColumnMapping(sheetName: sheet.sheetName, headerRowNumber: sheet.headerRowNumber)
        for (col, rawHeader) in zip(sheet.columnLetters, sheet.headers) {
            let h = rawHeader.trimmingCharacters(in: .whitespacesAndNewlines)
            if mapping.caseNumberColumn == nil && (h.contains("案号") || h.contains("字号")) {
                mapping.caseNumberColumn = col
            } else if mapping.caseNameColumn == nil && (h.contains("案件名") || h.contains("项目名") || h == "案件") {
                mapping.caseNameColumn = col
            } else if mapping.archiveNumberColumn == nil && h.contains("档案号") {
                mapping.archiveNumberColumn = col
            } else if mapping.courtColumn == nil && (h.contains("法院") || h.contains("仲裁")) {
                mapping.courtColumn = col
            } else if mapping.causeOfActionColumn == nil && h.contains("案由") {
                mapping.causeOfActionColumn = col
            } else if mapping.plaintiffColumn == nil && (h.contains("原告") || h.contains("申请人")) {
                mapping.plaintiffColumn = col
            } else if mapping.defendantColumn == nil && (h.contains("被告") || h.contains("被申请人") || h.contains("对方")) {
                mapping.defendantColumn = col
            } else if mapping.stageColumn == nil && (h.contains("阶段") || h.contains("审级")) {
                mapping.stageColumn = col
            } else if mapping.fulfilledAmountColumn == nil && (h.contains("已履行") || h.contains("已回款") || h.contains("实付")) {
                mapping.fulfilledAmountColumn = col
            } else if mapping.claimAmountColumn == nil && (h.contains("标的") || h.contains("金额") || h.contains("应收")) {
                mapping.claimAmountColumn = col
            } else if mapping.deadlineDateColumn == nil && (h.contains("日期") || h.contains("期限") || h.contains("截止")) {
                mapping.deadlineDateColumn = col
            } else if mapping.deadlineTitleColumn == nil && (h.contains("事项") || h.contains("节点")) {
                mapping.deadlineTitleColumn = col
            } else if mapping.noteColumn == nil && (h.contains("备注") || h.contains("说明")) {
                mapping.noteColumn = col
            }
        }
        return mapping
    }

    static func mapExcelRowToWireItem(_ row: AIExcelMappedRow, fileName: String) -> AIWireExtractedItem {
        var parties: [AIWireParty] = []
        if let p = row.plaintiff.trimmedNonEmpty {
            parties.append(AIWireParty(name: p, role: PartyRole.plaintiff.rawValue))
        }
        if let d = row.defendant.trimmedNonEmpty {
            parties.append(AIWireParty(name: d, role: PartyRole.defendant.rawValue))
        }
        var nodes: [AIWireNode] = []
        if let dateStr = row.deadlineDateText.trimmedNonEmpty {
            nodes.append(AIWireNode(
                title: row.deadlineTitle.trimmedNonEmpty ?? "台账到期事项",
                kind: NodeKind.milestone.rawValue,
                status: NodeStatus.notStarted.rawValue,
                endDateISO: dateStr,
                deadlineKind: DeadlineKind.planned.rawValue,
                notes: row.note,
                pageRef: "\(row.sheetName)#R\(row.rowNumber)"
            ))
        }
        var vouchers: [AIWireVoucher] = []
        if let fulfilled = row.fulfilledAmount, fulfilled > 0 {
            vouchers.append(AIWireVoucher(
                kind: VoucherKind.other.rawValue,
                amount: fulfilled,
                counterpartyName: row.defendant ?? row.plaintiff,
                countsTowardFulfilled: true,
                note: row.note,
                pageRef: "\(row.sheetName)#R\(row.rowNumber)"
            ))
        }
        let title = row.caseName.trimmedNonEmpty
            ?? row.caseNumber.trimmedNonEmpty
            ?? "\(fileName) 第\(row.rowNumber)行"
        return AIWireExtractedItem(
            title: title,
            documentKind: AIDocumentKind.excelLedger.rawValue,
            recommendedIntent: AIProposalIntentKind.createOrUpdateCaseAndNodes.rawValue,
            confidence: AIConfidenceLevel.medium.rawValue,
            caseNumber: row.caseNumber,
            caseName: row.caseName,
            court: row.court,
            causeOfAction: row.causeOfAction,
            claimAmount: row.claimAmount,
            extraNote: row.note,
            proceedingStage: row.stage.map { ProceedingStage.infer(from: $0).rawValue },
            parties: parties,
            nodes: nodes,
            vouchers: vouchers,
            pageRef: "\(row.sheetName)#R\(row.rowNumber)"
        )
    }

    private static func extractERPMarkdownTableItems(
        from text: String,
        fileName: String
    ) -> [AIWireExtractedItem]? {
        let lines = text.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.hasPrefix("|") && $0.hasSuffix("|") }
        guard lines.count >= 3 else { return nil }

        func parseCells(_ line: String) -> [String] {
            var inner = line
            if inner.hasPrefix("|") { inner.removeFirst() }
            if inner.hasSuffix("|") { inner.removeLast() }
            return inner.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        }

        let headers = parseCells(lines[0])
        let dataLines = lines.dropFirst(2)
        guard !headers.isEmpty, !dataLines.isEmpty else { return nil }

        var items: [AIWireExtractedItem] = []
        for (idx, rowLine) in dataLines.enumerated() {
            let cells = parseCells(rowLine)
            guard cells.contains(where: { !$0.isEmpty }) else { continue }

            var counterparty: String? = nil
            var amount: Double? = nil
            var dateStr: String? = nil
            var voucherNumber: String? = nil
            var statusStr: String? = nil
            var summaryParts: [String] = []

            for (colIdx, cell) in cells.enumerated() where !cell.isEmpty {
                let header = colIdx < headers.count ? headers[colIdx] : ""
                summaryParts.append(header.isEmpty ? cell : "\(header):\(cell)")
                if amount == nil,
                   (header.contains("金额") || header.contains("款项") || cell.contains("¥") || cell.contains("￥") || cell.contains("元")),
                   let parsed = AIRelativeDateResolver.parseAmountString(cell), parsed > 0 {
                    amount = parsed
                } else if counterparty == nil,
                          (header.contains("对方") || header.contains("单位") || header.contains("供应商") || header.contains("客户") || header.contains("收款")) {
                    counterparty = cell
                } else if dateStr == nil,
                          (header.contains("日期") || header.contains("时间")),
                          !DocumentIngestionService.extractDates(from: cell).isEmpty {
                    dateStr = DocumentIngestionService.extractDates(from: cell).first
                } else if voucherNumber == nil,
                          (header.contains("单号") || header.contains("编号") || header.contains("流水")) {
                    voucherNumber = cell
                } else if statusStr == nil,
                          (header.contains("状态") || header.contains("审批")) {
                    statusStr = cell
                }
            }

            if amount == nil {
                for cell in cells {
                    if let parsed = AIRelativeDateResolver.parseAmountString(cell), parsed > 0 {
                        amount = parsed
                        break
                    }
                }
            }

            let isPaid = statusStr.map { $0.contains("已付") || $0.contains("已支付") || $0.contains("已完成") || $0.contains("通过") } ?? true
            let amt = amount ?? 0
            let voucher = AIWireVoucher(
                kind: VoucherKind.erpApproval.rawValue,
                voucherNumber: voucherNumber,
                issueDateISO: dateStr,
                amount: amt,
                direction: PaymentDirection.receivable.rawValue,
                counterpartyName: counterparty,
                countsTowardFulfilled: isPaid,
                note: summaryParts.joined(separator: " | "),
                quote: rowLine,
                pageRef: "表格第\(idx + 1)行"
            )
            let intent: AIProposalIntentKind = isPaid ? .recordFulfilledVoucher : .createPaymentTodoNode
            var nodes: [AIWireNode] = []
            if !isPaid {
                nodes.append(AIWireNode(
                    title: "ERP 审批付款待办（\(counterparty ?? "第\(idx + 1)行")）",
                    kind: NodeKind.task.rawValue,
                    status: NodeStatus.notStarted.rawValue,
                    endDateISO: dateStr,
                    deadlineKind: DeadlineKind.planned.rawValue,
                    amount: amt > 0 ? amt : nil,
                    paymentDirection: PaymentDirection.payable.rawValue,
                    quote: rowLine,
                    pageRef: "表格第\(idx + 1)行"
                ))
            }

            items.append(AIWireExtractedItem(
                title: "\(fileName) · \(counterparty ?? "第\(idx + 1)行")",
                documentKind: AIDocumentKind.erpScreenshot.rawValue,
                recommendedIntent: intent.rawValue,
                confidence: AIConfidenceLevel.medium.rawValue,
                caseNumber: DocumentIngestionService.extractCaseNumbers(from: rowLine).first,
                parties: counterparty.map { [AIWireParty(name: $0)] } ?? [],
                nodes: nodes,
                vouchers: amt > 0 ? [voucher] : [],
                sourceQuote: rowLine,
                pageRef: "表格第\(idx + 1)行"
            ))
        }
        return items.isEmpty ? nil : items
    }

    private static func extractCourt(from text: String) -> String? {
        let ns = text as NSString
        if let match = courtRegex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
            return ns.substring(with: match.range).trimmedNonEmpty
        }
        return nil
    }

    private static func extractParties(from text: String) -> [AIWireParty] {
        let patterns: [(label: String, role: PartyRole)] = [
            ("原告", .plaintiff),
            ("被告", .defendant),
            ("上诉人", .appellant),
            ("被上诉人", .appellee),
            ("申请人", .applicant),
            ("被申请人", .respondent),
            ("申请执行人", .enforcementApplicant),
            ("被执行人", .enforcementDebtor),
            ("第三人", .thirdParty),
        ]
        var result: [AIWireParty] = []
        var seen: Set<String> = []
        let lines = text.components(separatedBy: .newlines)
        for line in lines {
            for entry in patterns {
                for sep in ["：", ":"] {
                    let marker = entry.label + sep
                    if let range = line.range(of: marker) {
                        var candidate = String(line[range.upperBound...])
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        for stopChar in ["，", ",", "。", "；", ";", "（", "("] {
                            if let stopIdx = candidate.range(of: stopChar)?.lowerBound {
                                candidate = String(candidate[..<stopIdx])
                            }
                        }
                        candidate = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
                        if candidate.count >= 2, candidate.count <= 40, seen.insert(candidate.lowercased()).inserted {
                            result.append(AIWireParty(name: candidate, role: entry.role.rawValue, quote: line))
                        }
                    }
                }
            }
        }
        return result
    }

    private static func extractCounterparty(from text: String) -> String? {
        for label in ["销售方名称", "购买方名称", "收款方", "付款方", "对手方", "往来单位", "单位名称", "户名"] {
            for sep in ["：", ":"] {
                if let range = text.range(of: label + sep) {
                    var rest = String(text[range.upperBound...])
                    if let nl = rest.firstIndex(of: "\n") {
                        rest = String(rest[..<nl])
                    }
                    for stop in ["，", ",", "；", ";", "。"] {
                        if let s = rest.range(of: stop)?.lowerBound {
                            rest = String(rest[..<s])
                        }
                    }
                    if let clean = rest.trimmedNonEmpty, clean.count >= 2, clean.count <= 40 {
                        return clean
                    }
                }
            }
        }
        return nil
    }

    private static func extractVoucherNumber(from text: String) -> String? {
        let ns = text as NSString
        if let match = voucherNoRegex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
           match.numberOfRanges >= 2 {
            return ns.substring(with: match.range(at: 1)).trimmedNonEmpty
        }
        return nil
    }

    private static func extractLabeledDate(in text: String, labels: [String]) -> String? {
        for label in labels {
            if let range = text.range(of: label) {
                let tail = String(text[range.upperBound...].prefix(40))
                if let found = DocumentIngestionService.extractDates(from: tail).first {
                    return found
                }
            }
        }
        return nil
    }

    private static func extractNumericAmounts(from text: String) -> [Double] {
        var values: [Double] = []
        for raw in DocumentIngestionService.extractAmounts(from: text) {
            if let v = AIRelativeDateResolver.parseAmountString(raw), v > 0 {
                values.append(v)
            }
        }
        let ns = text as NSString
        for match in bareWanRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let token = ns.substring(with: match.range)
            if let v = AIRelativeDateResolver.parseAmountString(token), v > 0 {
                values.append(v)
            }
        }
        return values
    }

    private static func extractPatternAmount(in text: String, prefixes: [String]) -> Double? {
        for prefix in prefixes {
            if let range = text.range(of: prefix) {
                let slice = String(text[range.upperBound...].prefix(20))
                let ns = slice as NSString
                if let m = leadingNumberUnitRegex.firstMatch(in: slice, range: NSRange(location: 0, length: ns.length)) {
                    let raw = ns.substring(with: m.range)
                    if let val = AIRelativeDateResolver.parseAmountString(raw), val > 0 {
                        return val
                    }
                }
            }
        }
        return nil
    }

    private static func buildCaseName(docket: String?, parties: [AIWireParty], fallback: String) -> String {
        if parties.count >= 2 {
            return "\(parties[0].name)诉\(parties[1].name)"
        }
        if let docket = docket.trimmedNonEmpty {
            return "案件 \(docket)"
        }
        return fallback
    }

    private static let courtRegex = try! NSRegularExpression(
        pattern: #"[\u4e00-\u9fff]{2,18}(?:人民法院|仲裁委员会)"#
    )

    private static let voucherNoRegex = try! NSRegularExpression(
        pattern: #"(?:发票号码|票据号|回单号|流水号|单据编号|凭证号)[：:\s]*([A-Za-z0-9\-]{5,32})"#
    )

    private static let bareWanRegex = try! NSRegularExpression(
        pattern: #"\d+(?:\.\d{1,2})?\s*万"#
    )

    private static let leadingNumberUnitRegex = try! NSRegularExpression(
        pattern: #"^\s*[¥￥]?\s*\d[\d,]*(?:\.\d{1,2})?\s*(?:万元|万|元)?"#
    )
}
