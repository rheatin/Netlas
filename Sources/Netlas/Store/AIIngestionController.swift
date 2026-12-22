import Foundation
import Observation

// MARK: - Queue, Cluster & Commit Report Types

/// 单个待识别文书/截图在本地预处理与 AI 抽取流水线中的状态。
enum AIIngestionItemState: Equatable, Hashable, Sendable {
    case queued
    case parsingLocal
    case skippedDuplicate(IngestedDocumentRecord)
    case extractingAI(roleName: String)
    case completed(proposalCount: Int)
    case failed(String)

    var isInFlight: Bool {
        switch self {
        case .queued, .parsingLocal, .extractingAI:
            return true
        case .skippedDuplicate, .completed, .failed:
            return false
        }
    }

    var isFinished: Bool {
        switch self {
        case .skippedDuplicate, .completed:
            return true
        case .queued, .parsingLocal, .extractingAI, .failed:
            return false
        }
    }

    var statusLabel: String {
        switch self {
        case .queued:
            return "等待识别"
        case .parsingLocal:
            return "本地预处理中"
        case .skippedDuplicate(let record):
            return "已跳过重复文书（原记录：\(record.originalFileName)）"
        case .extractingAI(let roleName):
            return "「\(roleName)」识别中"
        case .completed(let count):
            return "已完成（\(count) 条提案）"
        case .failed(let message):
            return "识别失败：\(message)"
        }
    }
}

/// 队列中的单个输入源（本地文件、剪贴板截图 PNG 或粘贴文本）。
struct AIIngestionSourceItem: Identifiable, Equatable, Hashable, Sendable {
    var id: UUID
    var displayName: String
    var sourceURL: URL?
    var pastedImagePNGData: Data?
    var pastedRawText: String?
    var contentSHA256: String
    var state: AIIngestionItemState
    var prepared: PreparedIngestDocument?
    var tokenUsage: AITokenUsage?
    var usedOfflineFallback: Bool
    var lockedProjectID: UUID?
    var assignedRoleID: UUID?
    var extractedDeliveryDate: Date?
    var extractedDeliveryDateLabel: String?

    init(
        id: UUID = UUID(),
        displayName: String,
        sourceURL: URL? = nil,
        pastedImagePNGData: Data? = nil,
        pastedRawText: String? = nil,
        contentSHA256: String,
        state: AIIngestionItemState = .queued,
        prepared: PreparedIngestDocument? = nil,
        tokenUsage: AITokenUsage? = nil,
        usedOfflineFallback: Bool = false,
        lockedProjectID: UUID? = nil,
        assignedRoleID: UUID? = nil,
        extractedDeliveryDate: Date? = nil,
        extractedDeliveryDateLabel: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.sourceURL = sourceURL
        self.pastedImagePNGData = pastedImagePNGData
        self.pastedRawText = pastedRawText
        self.contentSHA256 = contentSHA256
        self.state = state
        self.prepared = prepared
        self.tokenUsage = tokenUsage
        self.usedOfflineFallback = usedOfflineFallback
        self.lockedProjectID = lockedProjectID
        self.assignedRoleID = assignedRoleID
        self.extractedDeliveryDate = extractedDeliveryDate
        self.extractedDeliveryDateLabel = extractedDeliveryDateLabel
    }
}

/// 按归属案件聚合的审核提案分组（待消歧 / 既有案件 / 拟建新案 / 仅草稿）。
struct AIProposalCluster: Identifiable, Equatable, Hashable, Sendable {
    enum Kind: Equatable, Hashable, Sendable {
        case needsDisambiguation
        case existingCase(projectID: UUID, projectName: String, caseNumber: String?)
        case newCase(suggestedName: String)
        case draftOnly
    }

    var id: String
    var kind: Kind
    var title: String
    var proposalIDs: [UUID]
}

/// 单次原子化确认入库后的执行汇总报告。
struct AICommitReport: Equatable, Hashable, Sendable {
    var auditEntryID: UUID?
    var createdProjectIDs: [UUID]
    var updatedProjectIDs: [UUID]
    var createdNodeIDs: [UUID]
    var rescheduledNodeIDs: [UUID]
    var createdLinkIDs: [UUID]
    var createdVoucherIDs: [UUID]
    var createdPersonIDs: [UUID]
    var updatedPersonAliasIDs: [UUID]
    var recordedDocumentHashes: [String]
    var noticeDrafts: [AINoticeDraft]
    var summaryMessage: String
}

/// 确认入库前置阻断与校验错误。
enum AICommitError: Error, LocalizedError, Equatable, Sendable {
    case noSelectedProposals
    case writeProtected(String)
    case unresolvedDisambiguation(proposalTitles: [String])
    case missingStatutoryAnchors(nodeTitles: [String])
    case missingNewCaseName(proposalTitles: [String])
    case targetProjectNotFound(UUID)
    case captureSaveFailed(String)

    var errorDescription: String? {
        switch self {
        case .noSelectedProposals:
            return "尚未勾选任何待入库提案"
        case .writeProtected(let reason):
            return reason
        case .unresolvedDisambiguation(let titles):
            return "以下提案尚未完成归属或冲突消歧：\(titles.joined(separator: "、"))"
        case .missingStatutoryAnchors(let titles):
            return "以下法定死线节点缺少起算基准日，禁止直接入库：\(titles.joined(separator: "、"))"
        case .missingNewCaseName(let titles):
            return "以下新建案件提案缺少案件名称：\(titles.joined(separator: "、"))"
        case .targetProjectNotFound(let id):
            return "目标既有案件不存在（\(id.uuidString)）"
        case .captureSaveFailed(let detail):
            return "无法保存剪贴板截图附件：\(detail)"
        }
    }
}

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

// MARK: - Sendable Snapshot Box for Background Read-Only Tool Runtime

private struct SendableToolRuntimeBox: @unchecked Sendable {
    let runtime: AILocalToolRuntime
}

// MARK: - AI Ingestion Controller

/// AI 文档/截图批量识别、5 类交互式消歧、跨文档二次合成与单事务双署名审计提交控制器。
@MainActor
@Observable
final class AIIngestionController {
    static let maxConcurrentLanes = 3

    private(set) var sourceItems: [AIIngestionSourceItem] = []
    var proposals: [AIExtractionProposal] = []
    var lockedProjectID: UUID? = nil
    var useOfflineHeuristicOnly: Bool = false
    var statusBanner: String? = nil
    private(set) var lastCommitReport: AICommitReport? = nil

    @ObservationIgnored private weak var store: AppStore?
    @ObservationIgnored let profileStore: AIProfileStore
    @ObservationIgnored let providerClient: AIProviderClient
    @ObservationIgnored let capturesDirectoryURL: URL
    @ObservationIgnored private let nowProvider: () -> Date
    @ObservationIgnored private let calendar: Calendar

    var isProcessing: Bool {
        sourceItems.contains { $0.state.isInFlight }
    }

    var totalTokenUsage: AITokenUsage {
        sourceItems.reduce(into: AITokenUsage()) { acc, item in
            guard let u = item.tokenUsage else { return }
            acc.inputTokens += u.inputTokens
            acc.outputTokens += u.outputTokens
            acc.toolCallsCount += u.toolCallsCount
            acc.latencyMillis += u.latencyMillis
        }
    }

    /// 按归属案件聚合审核提案（待消歧 → 既有案件 → 拟建新案 → 仅草稿）。
    var proposalClusters: [AIProposalCluster] {
        var needsDisambigIDs: [UUID] = []
        var existingOrder: [UUID] = []
        var existingMap: [UUID: [UUID]] = [:]
        var newCaseOrder: [String] = []
        var newCaseNameByKey: [String: String] = [:]
        var newCaseMap: [String: [UUID]] = [:]
        var draftOnlyIDs: [UUID] = []

        for proposal in proposals {
            if proposal.selectedIntent == .draftNoticeOnly {
                draftOnlyIDs.append(proposal.id)
                continue
            }
            switch proposal.targetChoice {
            case .needsUserSelection:
                needsDisambigIDs.append(proposal.id)
            case .existingCase(let projectID):
                if existingMap[projectID] == nil {
                    existingOrder.append(projectID)
                }
                existingMap[projectID, default: []].append(proposal.id)
            case .createNewCase:
                let suggested = proposal.proposedProject?.name.trimmedNonEmpty
                    ?? proposal.sourceDisplayTitle.trimmedNonEmpty
                    ?? "未命名新案件"
                let key = suggested.lowercased()
                if newCaseMap[key] == nil {
                    newCaseOrder.append(key)
                    newCaseNameByKey[key] = suggested
                }
                newCaseMap[key, default: []].append(proposal.id)
            }
        }

        var clusters: [AIProposalCluster] = []
        if !needsDisambigIDs.isEmpty {
            clusters.append(AIProposalCluster(
                id: "cluster-disambig",
                kind: .needsDisambiguation,
                title: "待人工确认归属案件（\(needsDisambigIDs.count)）",
                proposalIDs: needsDisambigIDs
            ))
        }

        for pid in existingOrder {
            let project = store?.data.projects.first(where: { $0.id == pid })
            let name = project?.name ?? "既有案件"
            let docket = project?.effectiveCaseNumber
            clusters.append(AIProposalCluster(
                id: "cluster-existing-\(pid.uuidString)",
                kind: .existingCase(projectID: pid, projectName: name, caseNumber: docket),
                title: docket.map { "\(name)（\($0)）" } ?? name,
                proposalIDs: existingMap[pid] ?? []
            ))
        }

        for key in newCaseOrder {
            let name = newCaseNameByKey[key] ?? "未命名新案件"
            clusters.append(AIProposalCluster(
                id: "cluster-new-\(key)",
                kind: .newCase(suggestedName: name),
                title: "新建案件：\(name)",
                proposalIDs: newCaseMap[key] ?? []
            ))
        }

        if !draftOnlyIDs.isEmpty {
            clusters.append(AIProposalCluster(
                id: "cluster-drafts",
                kind: .draftOnly,
                title: "仅生成告知/汇报草稿（\(draftOnlyIDs.count)）",
                proposalIDs: draftOnlyIDs
            ))
        }
        return clusters
    }

    init(
        store: AppStore,
        profileStore: AIProfileStore,
        transport: (any AIHTTPTransport)? = nil,
        capturesDirectoryURL: URL? = nil,
        nowProvider: @escaping () -> Date = Date.init,
        calendar: Calendar = .current
    ) {
        self.store = store
        self.profileStore = profileStore
        self.providerClient = AIProviderClient(transport: transport ?? URLSessionAIHTTPTransport())
        if let capturesDirectoryURL {
            self.capturesDirectoryURL = capturesDirectoryURL
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.capturesDirectoryURL = base.appendingPathComponent("Netlas/AI-Captures", isDirectory: true)
        }
        self.nowProvider = nowProvider
        self.calendar = calendar
    }

    // MARK: - 1. Ingestion Entry Points (Files / Clipboard Image / Pasted Text)

    func ingestFiles(urls: [URL], lockedProjectID: UUID? = nil) async {
        guard !urls.isEmpty else { return }
        let effectiveLock = lockedProjectID ?? self.lockedProjectID

        var toProcess: [PendingIngestJob] = []
        for url in urls {
            let fileName = url.lastPathComponent
            let rawData: Data
            do {
                rawData = try Data(contentsOf: url)
            } catch {
                sourceItems.append(AIIngestionSourceItem(
                    displayName: fileName,
                    sourceURL: url,
                    contentSHA256: "",
                    state: .failed("无法读取文件：\(error.localizedDescription)"),
                    lockedProjectID: effectiveLock
                ))
                continue
            }

            let sha256 = ContentFingerprint.sha256Hex(rawData)
            if let dupRecord = findDuplicateRecord(forSHA256: sha256) {
                sourceItems.append(AIIngestionSourceItem(
                    displayName: fileName,
                    sourceURL: url,
                    contentSHA256: sha256,
                    state: .skippedDuplicate(dupRecord),
                    lockedProjectID: effectiveLock
                ))
                continue
            }

            let item = AIIngestionSourceItem(
                displayName: fileName,
                sourceURL: url,
                contentSHA256: sha256,
                state: .queued,
                lockedProjectID: effectiveLock
            )
            sourceItems.append(item)
            toProcess.append(PendingIngestJob(
                itemID: item.id,
                payload: .fileURL(url),
                lockedProjectID: effectiveLock,
                forcedRoleID: nil
            ))
        }

        await runBoundedBatch(toProcess)
    }

    func ingestImageData(
        _ data: Data,
        suggestedName: String = "剪贴板截图.png",
        lockedProjectID: UUID? = nil
    ) async {
        let effectiveLock = lockedProjectID ?? self.lockedProjectID
        let sha256 = ContentFingerprint.sha256Hex(data)

        if let dupRecord = findDuplicateRecord(forSHA256: sha256) {
            sourceItems.append(AIIngestionSourceItem(
                displayName: suggestedName,
                pastedImagePNGData: data,
                contentSHA256: sha256,
                state: .skippedDuplicate(dupRecord),
                lockedProjectID: effectiveLock
            ))
            return
        }

        let item = AIIngestionSourceItem(
            displayName: suggestedName,
            pastedImagePNGData: data,
            contentSHA256: sha256,
            state: .queued,
            lockedProjectID: effectiveLock
        )
        sourceItems.append(item)
        await runBoundedBatch([
            PendingIngestJob(
                itemID: item.id,
                payload: .imageData(data: data, fileName: suggestedName),
                lockedProjectID: effectiveLock,
                forcedRoleID: nil
            ),
        ])
    }

    func ingestPastedText(
        _ text: String,
        suggestedName: String = "粘贴文本.txt",
        lockedProjectID: UUID? = nil
    ) async {
        guard let trimmed = text.trimmedNonEmpty else { return }
        let effectiveLock = lockedProjectID ?? self.lockedProjectID
        let rawBytes = Data(trimmed.utf8)
        let sha256 = ContentFingerprint.sha256Hex(rawBytes)

        if let dupRecord = findDuplicateRecord(forSHA256: sha256) {
            sourceItems.append(AIIngestionSourceItem(
                displayName: suggestedName,
                pastedRawText: trimmed,
                contentSHA256: sha256,
                state: .skippedDuplicate(dupRecord),
                lockedProjectID: effectiveLock
            ))
            return
        }

        let item = AIIngestionSourceItem(
            displayName: suggestedName,
            pastedRawText: trimmed,
            contentSHA256: sha256,
            state: .queued,
            lockedProjectID: effectiveLock
        )
        sourceItems.append(item)
        await runBoundedBatch([
            PendingIngestJob(
                itemID: item.id,
                payload: .plainText(text: trimmed, fileName: suggestedName, rawBytes: rawBytes),
                lockedProjectID: effectiveLock,
                forcedRoleID: nil
            ),
        ])
    }

    // MARK: - 2. Bounded 3-Lane Concurrency Pipeline

    private enum IngestJobPayload: Sendable {
        case fileURL(URL)
        case imageData(data: Data, fileName: String)
        case plainText(text: String, fileName: String, rawBytes: Data)
        case alreadyPrepared(PreparedIngestDocument)
    }

    private struct PendingIngestJob: Sendable {
        var itemID: UUID
        var payload: IngestJobPayload
        var lockedProjectID: UUID?
        var forcedRoleID: UUID?
    }

    private struct LaneExecutionOutcome: Sendable {
        var itemID: UUID
        var prepared: PreparedIngestDocument?
        var wireResponse: AIWireExtractionResponse?
        var assignedRoleID: UUID?
        var tokenUsage: AITokenUsage?
        var usedOfflineFallback: Bool
        var fallbackReason: String?
        var errorMessage: String?
    }

    private func runBoundedBatch(_ jobs: [PendingIngestJob]) async {
        guard !jobs.isEmpty else { return }

        var nextIndex = 0
        await withTaskGroup(of: LaneExecutionOutcome.self) { group in
            let initialLaunch = min(Self.maxConcurrentLanes, jobs.count)
            while nextIndex < initialLaunch {
                let job = jobs[nextIndex]
                nextIndex += 1
                spawnLaneTask(job: job, into: &group)
            }

            while let outcome = await group.next() {
                applyLaneOutcome(outcome)
                if nextIndex < jobs.count {
                    let nextJob = jobs[nextIndex]
                    nextIndex += 1
                    spawnLaneTask(job: nextJob, into: &group)
                }
            }
        }

        runCrossDocumentSynthesis()
        sortProposals()
    }

    private func spawnLaneTask(
        job: PendingIngestJob,
        into group: inout TaskGroup<LaneExecutionOutcome>
    ) {
        updateItemState(job.itemID, to: .parsingLocal)

        let appDataSnapshot = store?.data ?? AppData.empty()
        let auditEntriesSnapshot = store?.auditStore.entries ?? []
        let offlineOnly = useOfflineHeuristicOnly
        let now = nowProvider()
        let cal = calendar
        let client = providerClient
        let roleProfilesSnapshot = profileStore.roleProfiles
        let autoRoute = profileStore.autoRouteRoles
        let selectedRoleSnapshot = profileStore.selectedRoleProfile
        let endpointsSnapshot = profileStore.endpoints
        let activeEndpointSnapshot = profileStore.activeEndpoint
        let apiKeysByEndpointID: [UUID: String] = Dictionary(
            uniqueKeysWithValues: endpointsSnapshot.compactMap { ep in
                profileStore.apiKey(for: ep.id).map { (ep.id, $0) }
            }
        )

        group.addTask {
            // Stage A: Layer 0 local preparation (zero LLM tokens)
            let prepared: PreparedIngestDocument
            do {
                switch job.payload {
                case .fileURL(let url):
                    prepared = try DocumentIngestionService.prepareURL(url)
                case .imageData(let data, let fileName):
                    prepared = try DocumentIngestionService.prepareImageData(
                        data,
                        fileName: fileName,
                        sourceURL: nil,
                        fileDate: now
                    )
                case .plainText(let text, let fileName, let rawBytes):
                    prepared = DocumentIngestionService.preparePlainText(
                        text,
                        fileName: fileName,
                        fileDate: now,
                        rawBytesForHash: rawBytes
                    )
                case .alreadyPrepared(let existing):
                    prepared = existing
                }
            } catch {
                return LaneExecutionOutcome(
                    itemID: job.itemID,
                    prepared: nil,
                    wireResponse: nil,
                    assignedRoleID: nil,
                    tokenUsage: nil,
                    usedOfflineFallback: false,
                    fallbackReason: nil,
                    errorMessage: error.localizedDescription
                )
            }

            // Determine role & endpoint snapshot
            let role: AIRoleProfile = {
                if let forcedID = job.forcedRoleID,
                   let found = roleProfilesSnapshot.first(where: { $0.id == forcedID }) {
                    return found
                }
                if !autoRoute {
                    return selectedRoleSnapshot
                }
                let recKind = AIRoleProfile.recommendedRole(for: prepared.detectedKindHint)
                if let matched = roleProfilesSnapshot.first(where: { $0.builtInKind == recKind && $0.isEnabled }) {
                    return matched
                }
                return selectedRoleSnapshot
            }()

            await self.updateItemPreparedAndState(
                job.itemID,
                prepared: prepared,
                roleID: role.id,
                state: .extractingAI(roleName: role.name)
            )

            let referenceDate = prepared.fileCreatedOrModifiedAt ?? now
            let endpoint: AIProviderEndpointConfig? = {
                if let prefID = role.preferredEndpointID,
                   let matched = endpointsSnapshot.first(where: { $0.id == prefID }) {
                    return matched
                }
                return activeEndpointSnapshot
            }()

            let resolvedModel = role.preferredModelOverride.trimmedNonEmpty
                ?? endpoint?.selectedModel.trimmedNonEmpty
                ?? endpoint?.discoveredModels.first?.trimmedNonEmpty

            if offlineOnly || endpoint == nil || resolvedModel == nil || endpoint?.baseURL.trimmedNonEmpty == nil {
                let heuristic = LocalHeuristicExtractionEngine.extract(
                    from: prepared,
                    referenceDate: referenceDate,
                    calendar: cal
                )
                let reason = offlineOnly
                    ? "已启用纯离线规则模式，由本地启发式引擎完成结构化提取"
                    : "未配置可用 AI 模型端点，已自动切换本地离线规则引擎完成识别"
                return LaneExecutionOutcome(
                    itemID: job.itemID,
                    prepared: prepared,
                    wireResponse: heuristic,
                    assignedRoleID: role.id,
                    tokenUsage: AITokenUsage(),
                    usedOfflineFallback: true,
                    fallbackReason: reason,
                    errorMessage: nil
                )
            }

            let activeEndpoint = endpoint!
            let apiKey = apiKeysByEndpointID[activeEndpoint.id]
            let runtimeBox = SendableToolRuntimeBox(runtime: AILocalToolRuntime(
                documents: [prepared],
                appData: appDataSnapshot,
                auditEntries: auditEntriesSnapshot
            ))
            let initialContext = runtimeBox.runtime.buildSmartInitialContext(
                for: prepared,
                lockedProjectID: job.lockedProjectID
            )

            do {
                let extraction = try await client.extractRawPayload(
                    endpoint: activeEndpoint,
                    apiKey: apiKey,
                    role: role,
                    documents: [prepared],
                    initialContext: initialContext,
                    responseSchemaDescription: AIWireExtractionResponse.schemaDescription,
                    toolRuntime: runtimeBox.runtime,
                    payloadType: AIWireExtractionResponse.self
                )
                return LaneExecutionOutcome(
                    itemID: job.itemID,
                    prepared: prepared,
                    wireResponse: extraction.payload,
                    assignedRoleID: role.id,
                    tokenUsage: extraction.usage,
                    usedOfflineFallback: false,
                    fallbackReason: nil,
                    errorMessage: nil
                )
            } catch let providerError as AIProviderError {
                switch providerError {
                case .networkError, .missingModel, .invalidURL, .probeFailed:
                    let heuristic = LocalHeuristicExtractionEngine.extract(
                        from: prepared,
                        referenceDate: referenceDate,
                        calendar: cal
                    )
                    return LaneExecutionOutcome(
                        itemID: job.itemID,
                        prepared: prepared,
                        wireResponse: heuristic,
                        assignedRoleID: role.id,
                        tokenUsage: AITokenUsage(),
                        usedOfflineFallback: true,
                        fallbackReason: "AI 端点暂不可达（\(providerError.localizedDescription)），已回退本地离线规则引擎识别",
                        errorMessage: nil
                    )
                case .httpError, .invalidResponse, .decodingFailed, .validationRetriesExhausted:
                    return LaneExecutionOutcome(
                        itemID: job.itemID,
                        prepared: prepared,
                        wireResponse: nil,
                        assignedRoleID: role.id,
                        tokenUsage: nil,
                        usedOfflineFallback: false,
                        fallbackReason: nil,
                        errorMessage: providerError.localizedDescription
                    )
                }
            } catch {
                return LaneExecutionOutcome(
                    itemID: job.itemID,
                    prepared: prepared,
                    wireResponse: nil,
                    assignedRoleID: role.id,
                    tokenUsage: nil,
                    usedOfflineFallback: false,
                    fallbackReason: nil,
                    errorMessage: error.localizedDescription
                )
            }
        }
    }

    private func applyLaneOutcome(_ outcome: LaneExecutionOutcome) {
        guard let idx = sourceItems.firstIndex(where: { $0.id == outcome.itemID }) else { return }

        if let prepared = outcome.prepared {
            sourceItems[idx].prepared = prepared
        }
        if let roleID = outcome.assignedRoleID {
            sourceItems[idx].assignedRoleID = roleID
        }
        if let usage = outcome.tokenUsage {
            sourceItems[idx].tokenUsage = usage
        }
        sourceItems[idx].usedOfflineFallback = outcome.usedOfflineFallback

        if let fallbackReason = outcome.fallbackReason {
            statusBanner = fallbackReason
        }

        if let err = outcome.errorMessage {
            sourceItems[idx].state = .failed(err)
            return
        }

        guard let prepared = sourceItems[idx].prepared,
              let wireResponse = outcome.wireResponse else {
            sourceItems[idx].state = .failed("未产出有效识别结果")
            return
        }

        let roleID = outcome.assignedRoleID ?? profileStore.selectedRoleProfile.id
        let lockedID = sourceItems[idx].lockedProjectID ?? lockedProjectID
        let referenceDate = prepared.fileCreatedOrModifiedAt ?? nowProvider()

        // 捕获该源文档的送达/签收基准日元数据（供 Class 4 跨文档合成）
        for wireItem in wireResponse.items {
            if let parsed = AIRelativeDateResolver.parseDate(
                wireItem.deliveryDateISO,
                referenceDate: referenceDate,
                calendar: calendar
            ) {
                sourceItems[idx].extractedDeliveryDate = calendar.startOfDay(for: parsed.date)
                sourceItems[idx].extractedDeliveryDateLabel = wireItem.deliveryDateLabel.trimmedNonEmpty
                    ?? (prepared.detectedKindHint == .deliveryReceipt ? "送达回证签收日" : "跨文档签收基准日")
                break
            }
        }

        let built = materializeProposals(
            from: wireResponse,
            prepared: prepared,
            sourceItemID: outcome.itemID,
            assignedRoleID: roleID,
            lockedProjectID: lockedID,
            referenceDate: referenceDate
        )

        proposals.append(contentsOf: built)
        sourceItems[idx].state = .completed(proposalCount: built.count)

        runCrossDocumentSynthesis()
        sortProposals()
    }

    private func updateItemState(_ itemID: UUID, to state: AIIngestionItemState) {
        if let idx = sourceItems.firstIndex(where: { $0.id == itemID }) {
            sourceItems[idx].state = state
        }
    }

    private func updateItemPreparedAndState(
        _ itemID: UUID,
        prepared: PreparedIngestDocument,
        roleID: UUID,
        state: AIIngestionItemState
    ) {
        if let idx = sourceItems.firstIndex(where: { $0.id == itemID }) {
            sourceItems[idx].prepared = prepared
            sourceItems[idx].assignedRoleID = roleID
            sourceItems[idx].state = state
        }
    }

    // MARK: - 3. Proposal Materialization (Wire -> Grounded Domain Proposals)

    private func materializeProposals(
        from wire: AIWireExtractionResponse,
        prepared: PreparedIngestDocument,
        sourceItemID: UUID,
        assignedRoleID: UUID,
        lockedProjectID: UUID?,
        referenceDate: Date
    ) -> [AIExtractionProposal] {
        let appData = store?.data ?? AppData.empty()
        let auditEntries = store?.auditStore.entries ?? []

        var effectiveWireItems = wire.items

        // 非标准 Excel 列映射在本地确定性展开全部数据行（零额外 Token）
        if effectiveWireItems.isEmpty,
           let mapping = wire.excelColumnMapping,
           let url = prepared.sourceURL,
           let xlsxData = try? Data(contentsOf: url),
           let expanded = try? DocumentIngestionService.expandExcelRows(xlsxData: xlsxData, mapping: mapping) {
            effectiveWireItems = expanded.prefix(300).map {
                LocalHeuristicExtractionEngine.mapExcelRowToWireItem($0, fileName: prepared.sourceFileName)
            }
        }

        let isMultiItemBatch = effectiveWireItems.count > 1
        var output: [AIExtractionProposal] = []
        output.reserveCapacity(effectiveWireItems.count)

        for (itemIndex, wireItem) in effectiveWireItems.enumerated() {
            let docKind = wireItem.documentKind
                .flatMap { AIDocumentKind(rawValue: $0) }
                ?? prepared.detectedKindHint

            let displayTitle = wireItem.title.trimmedNonEmpty
                ?? (isMultiItemBatch
                    ? "\(prepared.sourceFileName) #\(itemIndex + 1)"
                    : prepared.sourceFileName)

            // 1. 解析当事人并执行本地别名/简称匹配
            var partyInputs: [AIEntityResolutionEngine.ExtractedPartyInput] = (wireItem.parties ?? []).compactMap { wp in
                guard let name = wp.name.trimmedNonEmpty else { return nil }
                return AIEntityResolutionEngine.ExtractedPartyInput(
                    extractedName: name,
                    role: wp.role.flatMap(parsePartyRole),
                    side: wp.side.flatMap(parsePartySide),
                    grounding: makeGrounding(sourceID: sourceItemID, pageRef: wp.pageRef, quote: wp.quote, confidence: wireItem.confidence)
                )
            }
            for wv in (wireItem.vouchers ?? []) {
                if let cp = wv.counterpartyName.trimmedNonEmpty,
                   !partyInputs.contains(where: { $0.extractedName.lowercased() == cp.lowercased() }) {
                    partyInputs.append(AIEntityResolutionEngine.ExtractedPartyInput(
                        extractedName: cp,
                        grounding: makeGrounding(sourceID: sourceItemID, pageRef: wv.pageRef, quote: wv.quote, confidence: wireItem.confidence)
                    ))
                }
            }
            let resolvedParties = AIEntityResolutionEngine.resolveParties(partyInputs, appData: appData)

            // 2. 汇集案号与金额信号
            var caseNumbers: [String] = []
            var seenCN: Set<String> = []
            func appendCN(_ raw: String?) {
                guard let clean = raw.trimmedNonEmpty else { return }
                let norm = AIEntityResolutionEngine.normalizeCaseNumber(clean)
                guard !norm.isEmpty, seenCN.insert(norm).inserted else { return }
                caseNumbers.append(clean)
            }
            appendCN(wireItem.caseNumber)
            for cn in (wireItem.caseNumbers ?? []) { appendCN(cn) }
            if !isMultiItemBatch {
                for cn in prepared.allDetectedCaseNumbers { appendCN(cn) }
            }

            var amounts: [Double] = []
            if let c = wireItem.claimAmount, c.isFinite, c > 0 { amounts.append(c) }
            for wv in (wireItem.vouchers ?? []) where wv.amount.isFinite && wv.amount > 0 {
                amounts.append(wv.amount)
            }
            for wn in (wireItem.nodes ?? []) {
                if let a = wn.amount, a.isFinite, a > 0 { amounts.append(a) }
            }

            let stageHint = wireItem.proceedingStage.map(parseProceedingStage)
            let rankingQuery = AIEntityResolutionEngine.CaseRankingQuery(
                extractedCaseNumbers: caseNumbers,
                extractedPartyNames: partyInputs.map(\.extractedName),
                resolvedParties: resolvedParties,
                extractedAmounts: amounts,
                businessProjectHint: wireItem.businessProject,
                registrationUnitHint: wireItem.registrationUnit,
                courtHint: wireItem.court,
                stageHint: stageHint,
                documentTextHint: isMultiItemBatch ? (wireItem.sourceQuote ?? wireItem.caseSummary) : prepared.combinedText,
                lockedProjectID: lockedProjectID
            )
            let ranking = AIEntityResolutionEngine.rankCases(
                query: rankingQuery,
                appData: appData,
                auditEntries: auditEntries,
                now: nowProvider()
            )

            // 3. 物化节点草稿（法定死线强制走 StatutoryDeadlineCalculator，禁止 LLM 心算）
            var proposedNodes: [AIProposedNodeItem] = (wireItem.nodes ?? []).compactMap { wn in
                materializeNode(
                    from: wn,
                    sourceItemID: sourceItemID,
                    sourceFileName: prepared.sourceFileName,
                    referenceDate: referenceDate,
                    defaultConfidence: wireItem.confidence
                )
            }

            // 4. 物化财务票据草稿
            let proposedVouchers: [AIProposedVoucherItem] = (wireItem.vouchers ?? []).compactMap { wv in
                guard wv.amount.isFinite, wv.amount > 0 else { return nil }
                let issueDate = AIRelativeDateResolver.parseDate(
                    wv.issueDateISO,
                    referenceDate: referenceDate,
                    calendar: calendar
                )?.date
                let kind = wv.kind.flatMap { VoucherKind(rawValue: $0) } ?? .other
                let direction = wv.direction.flatMap(parsePaymentDirection) ?? .receivable
                return AIProposedVoucherItem(
                    isSelected: true,
                    kind: kind,
                    voucherNumber: wv.voucherNumber.trimmedNonEmpty,
                    issueDate: issueDate,
                    amount: wv.amount,
                    taxAmount: wv.taxAmount,
                    direction: direction,
                    counterpartyName: wv.counterpartyName.trimmedNonEmpty ?? resolvedParties.first?.extractedName,
                    countsTowardFulfilled: wv.countsTowardFulfilled ?? (kind != .courtFee),
                    note: wv.note.trimmedNonEmpty,
                    sourceSHA256: prepared.contentSHA256,
                    grounding: makeGrounding(sourceID: sourceItemID, pageRef: wv.pageRef, quote: wv.quote, confidence: wireItem.confidence)
                )
            }

            // 5. 若已确定目标既有案件，立即运行第 3 类节点改期/后续依赖匹配
            let docSignalText = isMultiItemBatch
                ? [wireItem.title, wireItem.sourceQuote, wireItem.caseSummary, wireItem.extraNote].compactMap { $0 }.joined(separator: "\n")
                : prepared.combinedText
            if case .existingCase(let targetPID) = ranking.targetChoice {
                proposedNodes = AIEntityResolutionEngine.applyNodeMatching(
                    to: proposedNodes,
                    documentText: docSignalText,
                    targetProjectID: targetPID,
                    appData: appData
                )
            }

            // 6. 构建第 1 类意图候选项与默认推荐意图
            let hasRescheduleStrategy = proposedNodes.contains {
                if case .rescheduleExisting = $0.mutationStrategy { return true }
                return false
            }
            let (selectedIntent, intentOptions) = buildIntentOptions(
                wireItem: wireItem,
                docKind: docKind,
                hasVouchers: !proposedVouchers.isEmpty,
                hasNodes: !proposedNodes.isEmpty,
                hasNoticeDraft: wireItem.noticeDraft != nil,
                hasRescheduleStrategy: hasRescheduleStrategy
            )

            // 7. 构建案件元数据草稿与审级草稿
            let proposedProject = buildProposedProjectFields(
                from: wireItem,
                displayTitle: displayTitle,
                caseNumbers: caseNumbers,
                resolvedParties: resolvedParties,
                sourceItemID: sourceItemID
            )

            let proposedProceeding: CaseProceeding? = {
                guard let stage = stageHint else { return nil }
                return CaseProceeding(
                    stage: stage,
                    caseNumber: caseNumbers.first,
                    court: wireItem.court.trimmedNonEmpty,
                    filingDate: AIRelativeDateResolver.parseDate(wireItem.proceedingFilingDateISO, referenceDate: referenceDate, calendar: calendar)?.date,
                    closedDate: AIRelativeDateResolver.parseDate(wireItem.proceedingClosedDateISO, referenceDate: referenceDate, calendar: calendar)?.date,
                    closureMethod: wireItem.proceedingClosureMethod.flatMap { ClosureMethod(rawValue: $0) ?? ClosureMethod.infer(from: $0) },
                    note: wireItem.extraNote.trimmedNonEmpty
                )
            }()

            let noticeDraft = wireItem.noticeDraft.map { wd in
                AINoticeDraft(
                    title: wd.title,
                    recipientSuggestion: wd.recipientSuggestion.trimmedNonEmpty,
                    body: wd.body,
                    grounding: makeGrounding(sourceID: sourceItemID, pageRef: wireItem.pageRef, quote: wd.quote, confidence: wireItem.confidence)
                )
            }

            var proposal = AIExtractionProposal(
                sourceItemIDs: [sourceItemID],
                sourceDisplayTitle: displayTitle,
                documentKind: docKind,
                assignedRoleID: assignedRoleID,
                isSelected: true,
                intentOptions: intentOptions,
                selectedIntent: selectedIntent,
                caseCandidates: ranking.candidates,
                targetChoice: ranking.targetChoice,
                proposedProject: proposedProject,
                proposedProceeding: proposedProceeding,
                parties: resolvedParties,
                proposedNodes: proposedNodes,
                proposedLinks: [],
                proposedVouchers: proposedVouchers,
                fieldConflicts: [],
                noticeDraft: noticeDraft,
                duplicateAuditWarning: nil,
                confidence: parseConfidence(wireItem.confidence)
            )

            if case .existingCase(let targetPID) = proposal.targetChoice {
                proposal.duplicateAuditWarning = AIEntityResolutionEngine.detectSemanticDuplicateWarning(
                    for: proposal,
                    targetProjectID: targetPID,
                    appData: appData,
                    auditEntries: auditEntries,
                    calendar: calendar
                )
            }

            output.append(proposal)
        }

        return output
    }

    private func materializeNode(
        from wn: AIWireNode,
        sourceItemID: UUID,
        sourceFileName: String,
        referenceDate: Date,
        defaultConfidence: String?
    ) -> AIProposedNodeItem? {
        guard let cleanTitle = wn.title.trimmedNonEmpty else { return nil }

        let kind = wn.kind.flatMap { NodeKind(rawValue: $0) } ?? .milestone
        let status = wn.status.flatMap { NodeStatus(rawValue: $0) } ?? .notStarted
        var deadlineKind = wn.deadlineKind.flatMap { DeadlineKind(rawValue: $0) } ?? .planned
        var notes = wn.notes.trimmedNonEmpty
        var start: Date? = AIRelativeDateResolver.parseDate(wn.startDateISO, referenceDate: referenceDate, calendar: calendar)?.date
        var end: Date? = nil
        var includesTime = wn.includesTime ?? false
        var statutorySpec: StatutoryTriggerSpec? = nil
        var anchorCandidates: [AIDateAnchorCandidate] = []
        var selectedAnchorID: UUID? = nil
        var fuzzyExpr = wn.relativeDatePhrase.trimmedNonEmpty
        var reminders: [ReminderRule] = []

        // 法定期限：严禁采用 LLM 心算日期，必须由 StatutoryDeadlineCalculator 确定性求解
        if let trigger = wn.statutoryTrigger, trigger.periodDays > 0 {
            deadlineKind = .statutory
            let anchorDate = AIRelativeDateResolver.parseDate(
                trigger.anchorDateISO,
                referenceDate: referenceDate,
                calendar: calendar
            ).map { calendar.startOfDay(for: $0.date) }

            let spec = StatutoryTriggerSpec(
                triggerEvent: trigger.triggerEvent.trimmedNonEmpty ?? cleanTitle,
                anchorDate: anchorDate,
                periodDays: trigger.periodDays,
                excludeAnchorDay: trigger.excludeAnchorDay ?? true,
                rollWeekendEndToWorkday: trigger.rollWeekendEndToWorkday ?? true,
                statutoryBasis: trigger.statutoryBasis.trimmedNonEmpty
            )
            statutorySpec = spec

            if let anchorDate {
                let candidate = AIDateAnchorCandidate(
                    label: "\(spec.triggerEvent)起算日",
                    date: anchorDate,
                    sourceDocumentName: sourceFileName,
                    isRecommended: true
                )
                anchorCandidates.append(candidate)
                selectedAnchorID = candidate.id
            }

            let computed = StatutoryDeadlineCalculator.compute(spec: spec, calendar: calendar)
            if let deadline = computed.deadline {
                end = deadline
                start = start.map { min($0, deadline) } ?? deadline
                reminders = StatutoryDeadlineCalculator.safetyReminderRules(for: cleanTitle)
            } else {
                // 缺少基准日：强制置空 end，让 isMissingStatutoryAnchor 阻断未确认提交
                end = nil
            }
            notes = appendUniqueNote(notes, computed.explanation)
        } else {
            if let parsedEnd = AIRelativeDateResolver.parseDate(wn.endDateISO, referenceDate: referenceDate, calendar: calendar) {
                end = parsedEnd.date
                includesTime = includesTime || parsedEnd.includesTime
                start = start.map { min($0, parsedEnd.date) } ?? parsedEnd.date
            } else if let phrase = fuzzyExpr,
                      let resolved = AIRelativeDateResolver.resolveRelativePhrase(phrase, relativeTo: referenceDate, calendar: calendar) {
                end = resolved
                start = start.map { min($0, resolved) } ?? resolved
                let refYMD = XlsxReader.formatDateYMD(referenceDate)
                let resYMD = XlsxReader.formatDateYMD(resolved)
                notes = appendUniqueNote(notes, "相对时间「\(phrase)」按参考日 \(refYMD) 解析为 \(resYMD)")
            }

            if fuzzyExpr == nil, let rawEnd = wn.endDateISO.trimmedNonEmpty,
               let extractedPhrase = AIRelativeDateResolver.extractRelativePhrase(from: rawEnd) {
                fuzzyExpr = extractedPhrase
            }

            if deadlineKind == .statutory && end != nil {
                reminders = StatutoryDeadlineCalculator.safetyReminderRules(for: cleanTitle)
            }
        }

        return AIProposedNodeItem(
            isSelected: true,
            title: cleanTitle,
            kind: kind,
            status: status,
            start: start,
            end: end,
            includesTime: includesTime,
            deadlineKind: deadlineKind,
            scopeSummary: wn.scopeSummary.trimmedNonEmpty,
            notes: notes,
            amount: wn.amount.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil },
            paymentDirection: wn.paymentDirection.flatMap(parsePaymentDirection),
            checklistTitles: (wn.checklistTitles ?? []).compactMap(\.trimmedNonEmpty),
            reminders: reminders,
            mutationStrategy: .createNew,
            statutorySpec: statutorySpec,
            dateAnchorCandidates: anchorCandidates,
            selectedDateAnchorID: selectedAnchorID,
            fuzzyTimeExpression: fuzzyExpr,
            grounding: makeGrounding(sourceID: sourceItemID, pageRef: wn.pageRef, quote: wn.quote, confidence: defaultConfidence)
        )
    }

    private func buildIntentOptions(
        wireItem: AIWireExtractedItem,
        docKind: AIDocumentKind,
        hasVouchers: Bool,
        hasNodes: Bool,
        hasNoticeDraft: Bool,
        hasRescheduleStrategy: Bool
    ) -> (AIProposalIntentKind, [AIIntentOption]) {
        var recommended: AIProposalIntentKind
        if let raw = wireItem.recommendedIntent.trimmedNonEmpty,
           let parsed = AIProposalIntentKind(rawValue: raw) {
            recommended = parsed
        } else {
            switch docKind {
            case .invoiceOrReceipt, .erpScreenshot:
                recommended = hasVouchers ? .recordFulfilledVoucher : .createPaymentTodoNode
            case .courtSummons:
                recommended = hasRescheduleStrategy ? .rescheduleExistingNode : .createOrUpdateCaseAndNodes
            case .deliveryReceipt:
                recommended = hasNodes ? .createOrUpdateCaseAndNodes : .attachArchiveOnly
            case .chatScreenshot:
                recommended = hasNodes ? .createPaymentTodoNode : (hasNoticeDraft ? .draftNoticeOnly : .attachArchiveOnly)
            case .courtRulingOrJudgment, .pleadingOrEvidence, .excelLedger, .generalNotice:
                recommended = .createOrUpdateCaseAndNodes
            }
        }

        if hasRescheduleStrategy && recommended == .createOrUpdateCaseAndNodes {
            recommended = .rescheduleExistingNode
        }

        var options: [AIIntentOption] = []
        var seen: Set<AIProposalIntentKind> = []

        func addOption(_ kind: AIProposalIntentKind, title: String? = nil, subtitle: String, conf: AIConfidenceLevel = .medium) {
            guard seen.insert(kind).inserted else { return }
            options.append(AIIntentOption(
                id: kind,
                title: title ?? kind.label,
                subtitle: subtitle,
                isRecommended: kind == recommended,
                confidence: kind == recommended ? max(conf, .medium) : conf
            ))
        }

        for alt in (wireItem.intentAlternatives ?? []) {
            if let kind = AIProposalIntentKind(rawValue: alt.id) {
                addOption(
                    kind,
                    title: alt.title.trimmedNonEmpty,
                    subtitle: alt.subtitle.trimmedNonEmpty ?? defaultIntentSubtitle(for: kind),
                    conf: parseConfidence(alt.confidence)
                )
            }
        }

        addOption(recommended, subtitle: defaultIntentSubtitle(for: recommended))

        switch docKind {
        case .invoiceOrReceipt, .erpScreenshot:
            addOption(.recordFulfilledVoucher, subtitle: "计入案件财务票据并累加已履行金额")
            addOption(.createPaymentTodoNode, subtitle: "仅创建待付款/审批提醒节点，不计入已履行金额")
            addOption(.attachArchiveOnly, subtitle: "仅保存原件/截图附件留痕，不改财务台账")
        case .courtSummons:
            addOption(.rescheduleExistingNode, subtitle: "直接更新已有开庭/程序节点排期并附加通知")
            addOption(.createOrUpdateCaseAndNodes, subtitle: "新建程序节点或建档案件")
            addOption(.attachArchiveOnly, subtitle: "仅归档传票原件")
        case .courtRulingOrJudgment:
            addOption(.createOrUpdateCaseAndNodes, subtitle: "同步案件信息并生成法定期限节点与四级闹钟")
            addOption(.appendProceedingStage, subtitle: "为既有案件追加新审级历程与案号")
            addOption(.attachArchiveOnly, subtitle: "仅归档裁判文书")
        case .deliveryReceipt:
            addOption(.attachArchiveOnly, subtitle: "归档送达回证并向同案法定死线提供起算基准日")
            addOption(.createOrUpdateCaseAndNodes, subtitle: "归档并补充关联案件节点")
        case .chatScreenshot, .generalNotice:
            addOption(.createPaymentTodoNode, subtitle: "提取付款/催办承诺为待办节点")
            addOption(.createOrUpdateCaseAndNodes, subtitle: "写入案件待办节点与备注")
            addOption(.draftNoticeOnly, subtitle: "仅生成对外告知/内部汇报草稿，不修改案件数据")
            addOption(.attachArchiveOnly, subtitle: "仅归档沟通截图留痕")
        case .pleadingOrEvidence, .excelLedger:
            addOption(.createOrUpdateCaseAndNodes, subtitle: "建档或补全案件主体、标的与节点")
            addOption(.appendProceedingStage, subtitle: "作为既有案件的新增程序阶段挂接")
            addOption(.attachArchiveOnly, subtitle: "仅作为证据/材料归档")
        }

        // 确保仅 recommended 选项标记为 isRecommended
        for idx in options.indices {
            options[idx].isRecommended = (options[idx].id == recommended)
        }
        return (recommended, options)
    }

    private func defaultIntentSubtitle(for intent: AIProposalIntentKind) -> String {
        switch intent {
        case .createOrUpdateCaseAndNodes: return "建档/补全案件元数据并写入时间轴节点"
        case .recordFulfilledVoucher: return "登记为结构化财务票据并计入已履行金额"
        case .createPaymentTodoNode: return "创建待办付款/收款提醒节点，暂不计入已履行"
        case .rescheduleExistingNode: return "原地更新既有未完成节点的排期并附加依据"
        case .appendProceedingStage: return "向既有案件追加新审级程序记录"
        case .attachArchiveOnly: return "仅归档原件/截图附件留痕"
        case .draftNoticeOnly: return "仅生成告知函或汇报纪要草稿，不写库"
        }
    }

    private func buildProposedProjectFields(
        from wireItem: AIWireExtractedItem,
        displayTitle: String,
        caseNumbers: [String],
        resolvedParties: [AIPartyResolutionItem],
        sourceItemID: UUID
    ) -> AIProposedProjectFields? {
        let name = wireItem.caseName.trimmedNonEmpty
            ?? (resolvedParties.count >= 2 ? "\(resolvedParties[0].extractedName)诉\(resolvedParties[1].extractedName)" : nil)
            ?? caseNumbers.first.map { "案件 \($0)" }
            ?? displayTitle
        return AIProposedProjectFields(
            name: name,
            color: .blue,
            caseNumber: caseNumbers.first,
            court: wireItem.court.trimmedNonEmpty,
            causeOfAction: wireItem.causeOfAction.trimmedNonEmpty,
            caseSummary: wireItem.caseSummary.trimmedNonEmpty,
            businessProject: wireItem.businessProject.trimmedNonEmpty,
            registrationUnit: wireItem.registrationUnit.trimmedNonEmpty,
            claimAmount: wireItem.claimAmount.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil },
            frozenAmount: wireItem.frozenAmount.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil },
            direction: wireItem.direction.flatMap(parsePaymentDirection),
            riskHighlights: (wireItem.riskHighlights ?? []).compactMap(\.trimmedNonEmpty),
            extraNote: wireItem.extraNote.trimmedNonEmpty,
            grounding: makeGrounding(sourceID: sourceItemID, pageRef: wireItem.pageRef, quote: wireItem.sourceQuote, confidence: wireItem.confidence)
        )
    }

    // MARK: - 4. Cross-Document Synthesis (Class 4 Date Anchor & Class 5 Amount Conflict)

    func runCrossDocumentSynthesis() {
        guard proposals.count >= 2 else { return }

        synthesizeCrossDocumentDateAnchors()
        synthesizeCrossDocumentAmountConflicts()
    }

    /// Class 4：将同案集群内送达回证 / EMS 签收截图的送达日期注入判决/裁定书的法定死线基准日候选并计算顺延后的精确死线。
    private func synthesizeCrossDocumentDateAnchors() {
        struct DeliveryAnchorInfo {
            var proposalID: UUID
            var date: Date
            var label: String
            var docName: String
        }

        let sourceByID = Dictionary(sourceItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var anchorProviders: [DeliveryAnchorInfo] = []

        for proposal in proposals {
            let relatedSources = proposal.sourceItemIDs.compactMap { sourceByID[$0] }
            let primarySource = relatedSources.first
            let sourceText = relatedSources.compactMap { $0.prepared?.combinedText }.joined(separator: "\n")
            let isDeliveryLike = proposal.documentKind == .deliveryReceipt
                || primarySource?.extractedDeliveryDate != nil
                || ["送达回证", "签收日期", "EMS", "电子送达确认", "邮寄送达", "已签收"].contains {
                    proposal.sourceDisplayTitle.contains($0) || sourceText.contains($0)
                }
            guard isDeliveryLike else { continue }

            var resolvedDate: Date? = primarySource?.extractedDeliveryDate
            let label = primarySource?.extractedDeliveryDateLabel
                ?? (proposal.sourceDisplayTitle.contains("EMS") || sourceText.contains("EMS") ? "EMS 送达签收日" : "送达回证签收日")

            if resolvedDate == nil {
                for node in proposal.proposedNodes {
                    if let d = node.resolvedDates(calendar: calendar)?.end {
                        resolvedDate = calendar.startOfDay(for: d)
                        break
                    }
                }
            }
            if resolvedDate == nil, let voucherDate = proposal.proposedVouchers.first?.issueDate {
                resolvedDate = calendar.startOfDay(for: voucherDate)
            }
            if resolvedDate == nil, let prepared = primarySource?.prepared {
                let refDate = prepared.fileCreatedOrModifiedAt ?? nowProvider()
                for rawDate in prepared.pages.flatMap(\.detectedDates) {
                    if let parsed = AIRelativeDateResolver.parseDate(rawDate, referenceDate: refDate, calendar: calendar) {
                        resolvedDate = calendar.startOfDay(for: parsed.date)
                        break
                    }
                }
            }

            if let anchorDate = resolvedDate {
                anchorProviders.append(DeliveryAnchorInfo(
                    proposalID: proposal.id,
                    date: anchorDate,
                    label: label,
                    docName: proposal.sourceDisplayTitle
                ))
            }
        }

        guard !anchorProviders.isEmpty else { return }

        for idx in proposals.indices {
            guard proposals[idx].proposedNodes.contains(where: { $0.statutorySpec != nil || $0.deadlineKind == .statutory }) else {
                continue
            }

            for provider in anchorProviders where provider.proposalID != proposals[idx].id {
                guard let providerProposal = proposals.first(where: { $0.id == provider.proposalID }),
                      proposalsShareCluster(proposals[idx], providerProposal) else {
                    continue
                }

                for nIdx in proposals[idx].proposedNodes.indices {
                    guard proposals[idx].proposedNodes[nIdx].statutorySpec != nil else { continue }

                    let alreadyHasCandidate = proposals[idx].proposedNodes[nIdx].dateAnchorCandidates.contains { cand in
                        cand.sourceDocumentName == provider.docName
                            && calendar.isDate(cand.date, inSameDayAs: provider.date)
                    }

                    let candidateID: UUID
                    if let existing = proposals[idx].proposedNodes[nIdx].dateAnchorCandidates.first(where: {
                        $0.sourceDocumentName == provider.docName && calendar.isDate($0.date, inSameDayAs: provider.date)
                    }) {
                        candidateID = existing.id
                    } else {
                        for cIdx in proposals[idx].proposedNodes[nIdx].dateAnchorCandidates.indices {
                            proposals[idx].proposedNodes[nIdx].dateAnchorCandidates[cIdx].isRecommended = false
                        }
                        let newCandidate = AIDateAnchorCandidate(
                            label: "\(provider.label)（来自 \(provider.docName)）",
                            date: provider.date,
                            sourceDocumentName: provider.docName,
                            isRecommended: true
                        )
                        proposals[idx].proposedNodes[nIdx].dateAnchorCandidates.append(newCandidate)
                        candidateID = newCandidate.id
                    }

                    // 仅当该节点尚无基准日（且未经人工锁定）时，自动采用推荐送达基准日并确定性重算法定死线
                    if proposals[idx].proposedNodes[nIdx].statutorySpec?.anchorDate == nil
                        && proposals[idx].proposedNodes[nIdx].selectedDateAnchorID == nil {
                        proposals[idx].proposedNodes[nIdx].selectedDateAnchorID = candidateID
                        proposals[idx].proposedNodes[nIdx].statutorySpec?.anchorDate = provider.date
                        if let spec = proposals[idx].proposedNodes[nIdx].statutorySpec {
                            let computed = StatutoryDeadlineCalculator.compute(spec: spec, calendar: calendar)
                            if let deadline = computed.deadline {
                                proposals[idx].proposedNodes[nIdx].end = deadline
                                let existingStart = proposals[idx].proposedNodes[nIdx].start
                                proposals[idx].proposedNodes[nIdx].start = existingStart.map { min($0, deadline) } ?? deadline
                                if proposals[idx].proposedNodes[nIdx].reminders.isEmpty {
                                    proposals[idx].proposedNodes[nIdx].reminders = StatutoryDeadlineCalculator.safetyReminderRules(
                                        for: proposals[idx].proposedNodes[nIdx].title
                                    )
                                }
                                proposals[idx].proposedNodes[nIdx].notes = appendUniqueNote(
                                    proposals[idx].proposedNodes[nIdx].notes,
                                    "跨文档锚点合成：\(computed.explanation)"
                                )
                            }
                        }
                    } else if !alreadyHasCandidate {
                        // 即使已有基准日，也保留新候选供用户切换
                        continue
                    }
                }
            }
        }
    }

    /// Class 5：同案/同对手方集群中，跨文书发票/票据金额与聊天/回单实付金额冲突时，生成可裁决的字段冲突方案。
    private func synthesizeCrossDocumentAmountConflicts() {
        for i in proposals.indices {
            guard let primaryVoucher = proposals[i].proposedVouchers.first(where: { $0.isSelected && $0.amount > 0 }) else {
                continue
            }
            let voucherAmount = primaryVoucher.amount
            let primaryVoucherNum = primaryVoucher.voucherNumber.trimmedNonEmpty?.lowercased()
            let sourcesA = Set(proposals[i].sourceItemIDs)
            var activePairs: [(paid: Double, full: Double)] = []

            for j in proposals.indices where j != i {
                // 同一份多行 ERP/Excel 拆分出的不同业务行绝不互相判定为「跨文档金额冲突」
                let sourcesB = Set(proposals[j].sourceItemIDs)
                if !sourcesA.isEmpty && !sourcesB.isEmpty && !sourcesA.isDisjoint(with: sourcesB) {
                    continue
                }
                guard proposalsShareCluster(proposals[i], proposals[j]) else { continue }

                guard let peerSignal = extractConflictingPaymentSignal(
                    from: proposals[j],
                    comparedToVoucherAmount: voucherAmount,
                    primaryVoucherNumber: primaryVoucherNum
                ) else {
                    continue
                }

                let paidAmount = peerSignal.paidAmount
                let diff = voucherAmount - paidAmount
                guard diff > 1.0 else { continue }
                activePairs.append((paid: paidAmount, full: voucherAmount))

                // 幂等检查：相同金额对冲突已存在时保留用户既有裁决
                let alreadyExists = proposals[i].fieldConflicts.contains { conflict in
                    conflict.fieldTitle == "核销金额冲突"
                        && conflict.options.contains(where: { abs(($0.resolvedAmount ?? -1) - paidAmount) < 0.01 })
                        && conflict.options.contains(where: { abs(($0.resolvedAmount ?? -1) - voucherAmount) < 0.01 })
                }
                if alreadyExists { continue }

                let paidStr = AIEntityResolutionEngine.formatCurrency(paidAmount)
                let diffStr = AIEntityResolutionEngine.formatCurrency(diff)
                let fullStr = AIEntityResolutionEngine.formatCurrency(voucherAmount)

                let dueDateHint: String = peerSignal.remainderDueDate.map {
                    "（到期日 \(XlsxReader.formatDateYMD($0))）"
                } ?? ""

                let splitOption = AIFieldConflictOption(
                    label: "按实付 ¥\(paidStr) 入账 + 生成 ¥\(diffStr) 尾款待办",
                    resolvedAmount: paidAmount,
                    resolvedDate: peerSignal.remainderDueDate,
                    followUpTodoAmount: diff,
                    sourceDescription: "结合「\(proposals[j].sourceDisplayTitle)」实付金额与「\(proposals[i].sourceDisplayTitle)」票面差额\(dueDateHint)"
                )
                let fullOption = AIFieldConflictOption(
                    label: "按票面 ¥\(fullStr) 全额入账",
                    resolvedAmount: voucherAmount,
                    resolvedDate: nil,
                    followUpTodoAmount: nil,
                    sourceDescription: "以「\(proposals[i].sourceDisplayTitle)」票面金额为准全额核销"
                )

                // selectedOptionID 初始置为未匹配哨兵，强制用户主动裁决（Class 5 消歧门禁）
                let conflict = AIFieldConflict(
                    fieldTitle: "核销金额冲突",
                    reason: "「\(proposals[i].sourceDisplayTitle)」票面 ¥\(fullStr) 与「\(proposals[j].sourceDisplayTitle)」实付 ¥\(paidStr) 相差 ¥\(diffStr)，请选择核销方案",
                    options: [splitOption, fullOption],
                    selectedOptionID: UUID()
                )
                proposals[i].fieldConflicts.append(conflict)
            }

            // 当用户将两份文书分派到不同案件后，清理不再成立的未决跨文档金额冲突
            proposals[i].fieldConflicts.removeAll { conflict in
                guard conflict.fieldTitle == "核销金额冲突", !conflict.isResolved else { return false }
                return !activePairs.contains { pair in
                    conflict.options.contains(where: { abs(($0.resolvedAmount ?? -1) - pair.paid) < 0.01 })
                        && conflict.options.contains(where: { abs(($0.resolvedAmount ?? -1) - pair.full) < 0.01 })
                }
            }
        }
    }

    private struct ConflictingPaymentSignal {
        var paidAmount: Double
        var remainderDueDate: Date?
    }

    private func extractConflictingPaymentSignal(
        from peer: AIExtractionProposal,
        comparedToVoucherAmount voucherAmount: Double,
        primaryVoucherNumber: String?
    ) -> ConflictingPaymentSignal? {
        // 1. 优先从对方提案的票据中寻找较小实付金额（排除明确不同票据号的两笔独立票据）
        if let peerVoucher = peer.proposedVouchers.first(where: { v in
            guard v.isSelected && v.amount > 0 && v.amount < voucherAmount - 1.0 else { return false }
            if let numA = primaryVoucherNumber,
               let numB = v.voucherNumber.trimmedNonEmpty?.lowercased(),
               numA != numB {
                return false
            }
            return true
        }) {
            let diff = voucherAmount - peerVoucher.amount
            let dueDate = findRemainderDueDate(in: peer, targetRemainder: diff)
            return ConflictingPaymentSignal(paidAmount: peerVoucher.amount, remainderDueDate: dueDate)
        }

        // 2. 从对方提案的节点（如聊天提取的「先付10万」「余2万下周三结」）寻找实付金额与尾款到期日
        let amountNodes = peer.proposedNodes.compactMap { node -> (node: AIProposedNodeItem, amount: Double)? in
            guard let amt = node.amount, amt > 0 else { return nil }
            return (node, amt)
        }

        if !amountNodes.isEmpty {
            // 若存在一对节点之和精确等于票面金额（如 10万 + 2万 = 12万）
            for a in amountNodes {
                for b in amountNodes where a.node.id != b.node.id {
                    if abs((a.amount + b.amount) - voucherAmount) < 1.0 {
                        let aLooksLikeRemainder = looksLikeRemainderNode(a.node)
                        let bLooksLikeRemainder = looksLikeRemainderNode(b.node)
                        let paidNode: (node: AIProposedNodeItem, amount: Double)
                        let remNode: (node: AIProposedNodeItem, amount: Double)
                        if bLooksLikeRemainder && !aLooksLikeRemainder {
                            paidNode = a
                            remNode = b
                        } else if aLooksLikeRemainder && !bLooksLikeRemainder {
                            paidNode = b
                            remNode = a
                        } else {
                            paidNode = a.amount >= b.amount ? a : b
                            remNode = a.amount >= b.amount ? b : a
                        }
                        return ConflictingPaymentSignal(
                            paidAmount: paidNode.amount,
                            remainderDueDate: remNode.node.resolvedDates(calendar: calendar)?.end
                        )
                    }
                }
            }

            // 若只有一个非尾款实付节点且金额小于票面金额
            if let paidCandidate = amountNodes
                .filter({ !looksLikeRemainderNode($0.node) && $0.amount < voucherAmount - 1.0 })
                .max(by: { $0.amount < $1.amount }) {
                let diff = voucherAmount - paidCandidate.amount
                let dueDate = findRemainderDueDate(in: peer, targetRemainder: diff)
                return ConflictingPaymentSignal(paidAmount: paidCandidate.amount, remainderDueDate: dueDate)
            }

            // 若聊天只提取了尾款待办节点（如 2万，下周三）且原文包含「先付10万」
            if let remNode = amountNodes.first(where: { looksLikeRemainderNode($0.node) && $0.amount < voucherAmount - 1.0 }) {
                let impliedPaid = voucherAmount - remNode.amount
                if impliedPaid > 1.0 {
                    return ConflictingPaymentSignal(
                        paidAmount: impliedPaid,
                        remainderDueDate: remNode.node.resolvedDates(calendar: calendar)?.end
                    )
                }
            }
        }

        // 3. 兜底扫描对方源文本中的「先付/实付/已付」金额
        let sourceByID = Dictionary(sourceItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let peerText = peer.sourceItemIDs.compactMap { sourceByID[$0]?.prepared?.combinedText }.joined(separator: "\n")
        if !peerText.isEmpty {
            for prefix in ["先付", "实付", "已付", "先转", "已转"] {
                if let range = peerText.range(of: prefix) {
                    let slice = String(peerText[range.upperBound...].prefix(18))
                    if let amt = parseLeadingAmount(slice), amt > 0, amt < voucherAmount - 1.0 {
                        let diff = voucherAmount - amt
                        let dueDate = findRemainderDueDate(in: peer, targetRemainder: diff)
                            ?? AIRelativeDateResolver.extractRelativePhrase(from: peerText).flatMap {
                                AIRelativeDateResolver.resolveRelativePhrase($0, relativeTo: nowProvider(), calendar: calendar)
                            }
                        return ConflictingPaymentSignal(paidAmount: amt, remainderDueDate: dueDate)
                    }
                }
            }
        }

        return nil
    }

    private func findRemainderDueDate(in peer: AIExtractionProposal, targetRemainder: Double) -> Date? {
        if let exact = peer.proposedNodes.first(where: {
            guard let amt = $0.amount else { return false }
            return abs(amt - targetRemainder) < max(1.0, targetRemainder * 0.02)
        }), let d = exact.resolvedDates(calendar: calendar)?.end {
            return d
        }
        if let rem = peer.proposedNodes.first(where: { looksLikeRemainderNode($0) }),
           let d = rem.resolvedDates(calendar: calendar)?.end {
            return d
        }
        if let fuzzy = peer.proposedNodes.first(where: { $0.fuzzyTimeExpression != nil }),
           let d = fuzzy.resolvedDates(calendar: calendar)?.end {
            return d
        }
        return peer.proposedNodes.compactMap { $0.resolvedDates(calendar: calendar)?.end }.last
    }

    private func looksLikeRemainderNode(_ node: AIProposedNodeItem) -> Bool {
        let text = "\(node.title) \(node.notes ?? "")"
        return ["尾款", "余款", "余", "结清", "剩余", "差额"].contains { text.contains($0) }
    }

    private func parseLeadingAmount(_ slice: String) -> Double? {
        let ns = slice as NSString
        guard let regex = try? NSRegularExpression(pattern: #"^\s*[¥￥]?\s*\d[\d,]*(?:\.\d{1,2})?\s*(?:万元|万|元)?"#),
              let m = regex.firstMatch(in: slice, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        return AIRelativeDateResolver.parseAmountString(ns.substring(with: m.range))
    }

    private func proposalsShareCluster(_ lhs: AIExtractionProposal, _ rhs: AIExtractionProposal) -> Bool {
        // 1. 若两者均已明确绑定既有案件，仅相同案件 ID 才属于同一集群
        if case .existingCase(let pidA) = lhs.targetChoice,
           case .existingCase(let pidB) = rhs.targetChoice {
            return pidA == pidB
        }

        // 2. 同一显式锁定案件
        let sourceByID = Dictionary(sourceItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let lockA = lhs.sourceItemIDs.compactMap { sourceByID[$0]?.lockedProjectID }.first
        let lockB = rhs.sourceItemIDs.compactMap { sourceByID[$0]?.lockedProjectID }.first
        if let lockA, let lockB, lockA == lockB {
            return true
        }

        // 3. 归一化案号重叠
        let docketsA = normalizedDockets(for: lhs, sourceByID: sourceByID)
        let docketsB = normalizedDockets(for: rhs, sourceByID: sourceByID)
        if !docketsA.isEmpty && !docketsA.isDisjoint(with: docketsB) {
            return true
        }

        // 4. 命中同一人员库 ID 或简称缩写重叠
        let personIDsA = Set(lhs.parties.compactMap(\.matchedPersonID))
        let personIDsB = Set(rhs.parties.compactMap(\.matchedPersonID))
        if !personIDsA.isEmpty && !personIDsA.isDisjoint(with: personIDsB) {
            return true
        }

        let namesA = partyAndCounterpartyNames(for: lhs)
        let namesB = partyAndCounterpartyNames(for: rhs)
        for na in namesA {
            for nb in namesB {
                if na.lowercased() == nb.lowercased()
                    || AIEntityResolutionEngine.isCJKAbbreviationSubsequence(short: na, full: nb)
                    || AIEntityResolutionEngine.isCJKAbbreviationSubsequence(short: nb, full: na) {
                    return true
                }
            }
        }

        // 5. 同一高分候选案件
        if let topA = lhs.caseCandidates.first, let topB = rhs.caseCandidates.first,
           topA.id == topB.id, topA.score >= 40, topB.score >= 40 {
            return true
        }

        return false
    }

    private func normalizedDockets(
        for proposal: AIExtractionProposal,
        sourceByID: [UUID: AIIngestionSourceItem]
    ) -> Set<String> {
        var result: Set<String> = []
        if let cn = proposal.proposedProject?.caseNumber {
            let norm = AIEntityResolutionEngine.normalizeCaseNumber(cn)
            if !norm.isEmpty { result.insert(norm) }
        }
        if let cn = proposal.proposedProceeding?.caseNumber {
            let norm = AIEntityResolutionEngine.normalizeCaseNumber(cn)
            if !norm.isEmpty { result.insert(norm) }
        }
        for sid in proposal.sourceItemIDs {
            if let doc = sourceByID[sid]?.prepared {
                for cn in doc.allDetectedCaseNumbers {
                    let norm = AIEntityResolutionEngine.normalizeCaseNumber(cn)
                    if !norm.isEmpty { result.insert(norm) }
                }
            }
        }
        return result
    }

    private func partyAndCounterpartyNames(for proposal: AIExtractionProposal) -> [String] {
        var names: [String] = []
        for p in proposal.parties {
            if let n = p.extractedName.trimmedNonEmpty { names.append(n) }
        }
        for v in proposal.proposedVouchers {
            if let cp = v.counterpartyName.trimmedNonEmpty { names.append(cp) }
        }
        return names
    }

    // MARK: - 5. Interactive 5-Class Disambiguation Mutators

    func selectIntent(_ intent: AIProposalIntentKind, for proposalID: UUID) {
        guard let idx = proposals.firstIndex(where: { $0.id == proposalID }) else { return }
        proposals[idx].selectedIntent = intent
        if !proposals[idx].intentOptions.contains(where: { $0.id == intent }) {
            proposals[idx].intentOptions.append(AIIntentOption(
                id: intent,
                title: intent.label,
                subtitle: defaultIntentSubtitle(for: intent),
                isRecommended: false,
                confidence: .medium
            ))
        }

        // 若切为待付款待办但暂无节点，从既有票据自动合成一条待办节点草稿
        if intent == .createPaymentTodoNode && proposals[idx].proposedNodes.isEmpty,
           let firstVoucher = proposals[idx].proposedVouchers.first {
            let dueDate = firstVoucher.issueDate ?? calendar.startOfDay(for: nowProvider())
            proposals[idx].proposedNodes.append(AIProposedNodeItem(
                title: "待付款/收款跟进（\(firstVoucher.counterpartyName ?? proposals[idx].sourceDisplayTitle)）",
                kind: .task,
                status: .notStarted,
                start: dueDate,
                end: dueDate,
                includesTime: false,
                deadlineKind: .planned,
                notes: firstVoucher.note,
                amount: firstVoucher.amount,
                paymentDirection: firstVoucher.direction
            ))
        }

        if intent == .recordFulfilledVoucher {
            for vIdx in proposals[idx].proposedVouchers.indices {
                proposals[idx].proposedVouchers[vIdx].isSelected = true
                proposals[idx].proposedVouchers[vIdx].countsTowardFulfilled = true
            }
        }

        if intent == .rescheduleExistingNode,
           case .existingCase(let pid) = proposals[idx].targetChoice,
           let store {
            let docText = combinedSourceText(for: proposals[idx])
            proposals[idx].proposedNodes = AIEntityResolutionEngine.applyNodeMatching(
                to: proposals[idx].proposedNodes,
                documentText: docText,
                targetProjectID: pid,
                appData: store.data
            )
        }

        refreshDuplicateWarning(at: idx)
        sortProposals()
    }

    func selectTargetCase(_ choice: AICaseTargetChoice, for proposalID: UUID) {
        guard let idx = proposals.firstIndex(where: { $0.id == proposalID }) else { return }
        proposals[idx].targetChoice = choice

        switch choice {
        case .existingCase(let projectID):
            if let store {
                let docText = combinedSourceText(for: proposals[idx])
                proposals[idx].proposedNodes = AIEntityResolutionEngine.applyNodeMatching(
                    to: proposals[idx].proposedNodes,
                    documentText: docText,
                    targetProjectID: projectID,
                    appData: store.data
                )
                proposals[idx].duplicateAuditWarning = AIEntityResolutionEngine.detectSemanticDuplicateWarning(
                    for: proposals[idx],
                    targetProjectID: projectID,
                    appData: store.data,
                    auditEntries: store.auditStore.entries,
                    calendar: calendar
                )
            }
        case .createNewCase:
            for nIdx in proposals[idx].proposedNodes.indices {
                proposals[idx].proposedNodes[nIdx].mutationStrategy = .createNew
            }
            if proposals[idx].proposedProject == nil {
                proposals[idx].proposedProject = AIProposedProjectFields(name: proposals[idx].sourceDisplayTitle)
            }
            proposals[idx].duplicateAuditWarning = nil
        case .needsUserSelection:
            proposals[idx].duplicateAuditWarning = nil
        }

        runCrossDocumentSynthesis()
        sortProposals()
    }

    func toggleRememberAlias(_ remember: Bool, partyItemID: UUID, in proposalID: UUID) {
        guard let pIdx = proposals.firstIndex(where: { $0.id == proposalID }),
              let partyIdx = proposals[pIdx].parties.firstIndex(where: { $0.id == partyItemID }) else {
            return
        }
        proposals[pIdx].parties[partyIdx].rememberAsAlias = remember
        if remember && proposals[pIdx].parties[partyIdx].rawAliasInDoc.trimmedNonEmpty == nil {
            proposals[pIdx].parties[partyIdx].rawAliasInDoc = proposals[pIdx].parties[partyIdx].extractedName
        }
    }

    func selectMatchedPerson(_ personID: UUID?, partyItemID: UUID, in proposalID: UUID) {
        guard let pIdx = proposals.firstIndex(where: { $0.id == proposalID }),
              let partyIdx = proposals[pIdx].parties.firstIndex(where: { $0.id == partyItemID }) else {
            return
        }
        proposals[pIdx].parties[partyIdx].matchedPersonID = personID
        if let personID, let person = store?.data.persons.first(where: { $0.id == personID }) {
            let extracted = proposals[pIdx].parties[partyIdx].extractedName
            let sameAsPrimary = person.name.localizedCaseInsensitiveCompare(extracted) == .orderedSame
            let alreadyAlias = person.aliases.contains { $0.localizedCaseInsensitiveCompare(extracted) == .orderedSame }
            if !sameAsPrimary && !alreadyAlias {
                proposals[pIdx].parties[partyIdx].rawAliasInDoc = extracted
                proposals[pIdx].parties[partyIdx].rememberAsAlias = true
            }
        }
    }

    func selectNodeMutationStrategy(
        _ strategy: AINodeMutationStrategy,
        nodeItemID: UUID,
        in proposalID: UUID
    ) {
        guard let pIdx = proposals.firstIndex(where: { $0.id == proposalID }),
              let nIdx = proposals[pIdx].proposedNodes.firstIndex(where: { $0.id == nodeItemID }) else {
            return
        }
        proposals[pIdx].proposedNodes[nIdx].mutationStrategy = strategy
        refreshDuplicateWarning(at: pIdx)
    }

    func selectStatutoryAnchor(
        _ anchorID: UUID,
        nodeItemID: UUID,
        in proposalID: UUID
    ) {
        guard let pIdx = proposals.firstIndex(where: { $0.id == proposalID }),
              let nIdx = proposals[pIdx].proposedNodes.firstIndex(where: { $0.id == nodeItemID }),
              let candidate = proposals[pIdx].proposedNodes[nIdx].dateAnchorCandidates.first(where: { $0.id == anchorID }) else {
            return
        }

        proposals[pIdx].proposedNodes[nIdx].selectedDateAnchorID = anchorID
        recomputeNodeWithAnchorDate(candidate.date, proposalIndex: pIdx, nodeIndex: nIdx)
        refreshDuplicateWarning(at: pIdx)
        sortProposals()
    }

    func setManualStatutoryAnchorDate(
        _ date: Date,
        nodeItemID: UUID,
        in proposalID: UUID
    ) {
        guard let pIdx = proposals.firstIndex(where: { $0.id == proposalID }),
              let nIdx = proposals[pIdx].proposedNodes.firstIndex(where: { $0.id == nodeItemID }) else {
            return
        }

        let normalizedDay = calendar.startOfDay(for: date)
        let candidateID: UUID
        if let existingIdx = proposals[pIdx].proposedNodes[nIdx].dateAnchorCandidates.firstIndex(where: {
            $0.sourceDocumentName == "人工录入"
        }) {
            proposals[pIdx].proposedNodes[nIdx].dateAnchorCandidates[existingIdx].date = normalizedDay
            proposals[pIdx].proposedNodes[nIdx].dateAnchorCandidates[existingIdx].isRecommended = true
            candidateID = proposals[pIdx].proposedNodes[nIdx].dateAnchorCandidates[existingIdx].id
        } else {
            let manual = AIDateAnchorCandidate(
                label: "人工指定起算基准日",
                date: normalizedDay,
                sourceDocumentName: "人工录入",
                isRecommended: true
            )
            proposals[pIdx].proposedNodes[nIdx].dateAnchorCandidates.append(manual)
            candidateID = manual.id
        }

        proposals[pIdx].proposedNodes[nIdx].selectedDateAnchorID = candidateID
        recomputeNodeWithAnchorDate(normalizedDay, proposalIndex: pIdx, nodeIndex: nIdx)
        refreshDuplicateWarning(at: pIdx)
        sortProposals()
    }

    func selectFieldConflictOption(
        _ optionID: UUID,
        conflictID: UUID,
        in proposalID: UUID
    ) {
        guard let pIdx = proposals.firstIndex(where: { $0.id == proposalID }),
              let cIdx = proposals[pIdx].fieldConflicts.firstIndex(where: { $0.id == conflictID }),
              let option = proposals[pIdx].fieldConflicts[cIdx].options.first(where: { $0.id == optionID }) else {
            return
        }

        proposals[pIdx].fieldConflicts[cIdx].selectedOptionID = optionID

        // 同步更新该提案的主票据金额，并抑制同案集群中冗余的重复付款票据/实付已办节点
        if let resolvedAmount = option.resolvedAmount, resolvedAmount > 0 {
            if let vIdx = proposals[pIdx].proposedVouchers.firstIndex(where: \.isSelected) {
                proposals[pIdx].proposedVouchers[vIdx].amount = resolvedAmount
            }

            for otherIdx in proposals.indices where otherIdx != pIdx {
                guard proposalsShareCluster(proposals[pIdx], proposals[otherIdx]) else { continue }
                for vIdx in proposals[otherIdx].proposedVouchers.indices {
                    if abs(proposals[otherIdx].proposedVouchers[vIdx].amount - resolvedAmount) < 1.0 {
                        proposals[otherIdx].proposedVouchers[vIdx].isSelected = false
                    }
                }
                // 若裁决为「全额入账」，取消勾选对方提案中仅用于拆分尾款的待办节点；
                // 若裁决为「实付 + 尾款待办」，取消勾选对方提案中与该笔实付重复的已完成付款记录节点
                for nIdx in proposals[otherIdx].proposedNodes.indices {
                    let otherNode = proposals[otherIdx].proposedNodes[nIdx]
                    if option.followUpTodoAmount == nil {
                        if looksLikeRemainderNode(otherNode) {
                            proposals[otherIdx].proposedNodes[nIdx].isSelected = false
                        }
                    } else if otherNode.status == .done,
                              let amt = otherNode.amount,
                              abs(amt - resolvedAmount) < 1.0 {
                        proposals[otherIdx].proposedNodes[nIdx].isSelected = false
                    }
                }
            }
        }

        refreshDuplicateWarning(at: pIdx)
        sortProposals()
    }

    func rerunSourceItem(_ itemID: UUID, withRoleID roleID: UUID) async {
        guard let idx = sourceItems.firstIndex(where: { $0.id == itemID }) else { return }

        proposals.removeAll { $0.sourceItemIDs == [itemID] }
        sourceItems[idx].assignedRoleID = roleID
        sourceItems[idx].state = .queued

        let payload: IngestJobPayload
        if let prepared = sourceItems[idx].prepared {
            payload = .alreadyPrepared(prepared)
        } else if let url = sourceItems[idx].sourceURL {
            payload = .fileURL(url)
        } else if let png = sourceItems[idx].pastedImagePNGData {
            payload = .imageData(data: png, fileName: sourceItems[idx].displayName)
        } else if let text = sourceItems[idx].pastedRawText {
            payload = .plainText(text: text, fileName: sourceItems[idx].displayName, rawBytes: Data(text.utf8))
        } else {
            sourceItems[idx].state = .failed("缺少可重新识别的原始内容")
            return
        }

        let job = PendingIngestJob(
            itemID: itemID,
            payload: payload,
            lockedProjectID: sourceItems[idx].lockedProjectID ?? lockedProjectID,
            forcedRoleID: roleID
        )
        await runBoundedBatch([job])
    }

    func clearCompleted() {
        let removedIDs = Set(sourceItems.filter { $0.state.isFinished }.map(\.id))
        sourceItems.removeAll { $0.state.isFinished }
        proposals.removeAll { proposal in
            !proposal.sourceItemIDs.isEmpty && proposal.sourceItemIDs.allSatisfy { removedIDs.contains($0) }
        }
        if sourceItems.isEmpty {
            statusBanner = nil
        }
    }

    func resetAll() {
        sourceItems.removeAll()
        proposals.removeAll()
        lockedProjectID = nil
        statusBanner = nil
        lastCommitReport = nil
    }

    // MARK: - 6. Single-Transaction Atomic Audited Commit

    @discardableResult
    func commitApprovedProposals() -> Result<AICommitReport, AICommitError> {
        guard let store else {
            return .failure(.writeProtected("应用状态存储已释放，无法提交"))
        }
        if store.isWriteProtectedForSafety {
            return .failure(.writeProtected(store.safetyBannerMessage ?? "工作区当前处于只读保护状态，无法入库"))
        }

        let selected = proposals.filter(\.isSelected)
        guard !selected.isEmpty else {
            return .failure(.noSelectedProposals)
        }

        // Pre-flight 1: 阻断缺少法定起算基准日的节点
        let missingAnchorNodeTitles = selected.flatMap { proposal -> [String] in
            guard proposal.hasMissingStatutoryAnchor else { return [] }
            return proposal.proposedNodes
                .filter { $0.isSelected && $0.isMissingStatutoryAnchor }
                .map(\.title)
        }
        if !missingAnchorNodeTitles.isEmpty {
            return .failure(.missingStatutoryAnchors(nodeTitles: missingAnchorNodeTitles))
        }

        // Pre-flight 2: 阻断未解决的 5 类消歧项
        let unresolvedTitles = selected
            .filter(\.hasUnresolvedDisambiguation)
            .map(\.sourceDisplayTitle)
        if !unresolvedTitles.isEmpty {
            return .failure(.unresolvedDisambiguation(proposalTitles: unresolvedTitles))
        }

        // Pre-flight 3: 校验目标案件存在性与新建案件名称
        let existingProjectIDs = Set(store.data.projects.map(\.id))
        var missingNewNames: [String] = []
        for proposal in selected where proposal.selectedIntent != .draftNoticeOnly {
            switch proposal.targetChoice {
            case .existingCase(let pid):
                if !existingProjectIDs.contains(pid) {
                    return .failure(.targetProjectNotFound(pid))
                }
            case .createNewCase:
                if proposal.proposedProject?.name.trimmedNonEmpty == nil {
                    missingNewNames.append(proposal.sourceDisplayTitle)
                }
            case .needsUserSelection:
                return .failure(.unresolvedDisambiguation(proposalTitles: [proposal.sourceDisplayTitle]))
            }
        }
        if !missingNewNames.isEmpty {
            return .failure(.missingNewCaseName(proposalTitles: missingNewNames))
        }

        // Pre-flight 4: 将剪贴板截图 PNG 持久化到受管的 AI-Captures 目录，确保 Bookmark 附件真实可用
        let sourceByID = Dictionary(sourceItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let referencedSourceIDs = Set(selected.flatMap(\.sourceItemIDs))
        var resolvedFileURLBySourceID: [UUID: URL] = [:]
        var newlyPersistedCaptureBySourceID: [UUID: URL] = [:]

        for sid in referencedSourceIDs {
            guard let item = sourceByID[sid] else { continue }
            if let existingURL = item.sourceURL {
                resolvedFileURLBySourceID[sid] = existingURL
            } else if let pngData = item.pastedImagePNGData {
                do {
                    let savedURL = try persistPastedCapture(
                        data: pngData,
                        displayName: item.displayName,
                        sha256: item.contentSHA256
                    )
                    resolvedFileURLBySourceID[sid] = savedURL
                    newlyPersistedCaptureBySourceID[sid] = savedURL
                } catch {
                    return .failure(.captureSaveFailed(error.localizedDescription))
                }
            }
        }

        // 构建 AI 代理角色双署名审计快照
        let primaryRoleID = selected.first?.assignedRoleID
        let primaryRole = profileStore.roleProfiles.first(where: { $0.id == primaryRoleID })
            ?? profileStore.selectedRoleProfile
        let resolvedEndpoint = profileStore.resolvedEndpoint(for: primaryRole)
        let referencedItems = referencedSourceIDs.compactMap { sourceByID[$0] }
        let allOffline = !referencedItems.isEmpty && referencedItems.allSatisfy(\.usedOfflineFallback)
        let providerKind = allOffline
            ? "localOfflineRuleEngine"
            : (resolvedEndpoint?.protocolKind.rawValue ?? "openAICompatible")
        let modelIdentifier = allOffline
            ? "LocalHeuristicEngine"
            : (primaryRole.preferredModelOverride.trimmedNonEmpty
                ?? resolvedEndpoint?.selectedModel.trimmedNonEmpty
                ?? resolvedEndpoint?.discoveredModels.first?.trimmedNonEmpty
                ?? "unknown")
        let delegatedActor = primaryRole.makeDelegatedActorSnapshot(
            providerKind: providerKind,
            modelIdentifier: modelIdentifier,
            sourceCount: max(1, referencedSourceIDs.count)
        )

        let now = nowProvider()
        let nowStartOfDay = calendar.startOfDay(for: now)
        let fileNamesSummary = referencedItems.map(\.displayName).prefix(3).joined(separator: "、")
        let detailNote = fileNamesSummary.isEmpty ? nil : "来源文书：\(fileNamesSummary)"
        let summaryHint = "AI 识别入库（\(primaryRole.name) · \(selected.count) 项提案）"

        struct MutationAccumulator {
            var createdProjectIDs: [UUID] = []
            var updatedProjectIDs: [UUID] = []
            var createdNodeIDs: [UUID] = []
            var rescheduledNodeIDs: [UUID] = []
            var createdLinkIDs: [UUID] = []
            var createdVoucherIDs: [UUID] = []
            var createdPersonIDs: [UUID] = []
            var updatedPersonAliasIDs: [UUID] = []
            var noticeDrafts: [AINoticeDraft] = []
            var projectIDsBySourceID: [UUID: Set<UUID>] = [:]
        }

        let hasDataMutatingProposals = selected.contains { $0.selectedIntent != .draftNoticeOnly }

        let (acc, auditEntryID): (MutationAccumulator, UUID?)
        if hasDataMutatingProposals {
            (acc, auditEntryID) = store.performAIAuditedDataMutation(
                delegatedActor: delegatedActor,
                summaryHint: summaryHint,
                detailNote: detailNote
            ) { working in
                var state = MutationAccumulator()
                var newPersonIDByLowerName: [String: UUID] = [:]
                var newProjectIDByLowerName: [String: UUID] = [:]
                var proposedNodeIDToRealNodeID: [UUID: UUID] = [:]
                var committedPaymentNodeKeys: [(projectID: UUID, amount: Double, day: Date)] = []
                var resolvedTargetProjectIDByProposalID: [UUID: UUID] = [:]
                var sourceAttachmentsByProposalID: [UUID: [DocumentAttachment]] = [:]
                var touchedAnyNodeByProposalID: [UUID: Bool] = [:]

                // Pass 1: 处理主体人员创建与别名自学习
                var resolvedPartyRefsByProposalID: [UUID: [PartyReference]] = [:]
                for proposal in selected where proposal.selectedIntent != .draftNoticeOnly {
                    var refs: [PartyReference] = []
                    for party in proposal.parties {
                        var finalPersonID: UUID? = nil

                        if let matchedID = party.matchedPersonID,
                           let personIdx = working.persons.firstIndex(where: { $0.id == matchedID }) {
                            finalPersonID = matchedID
                            if party.rememberAsAlias,
                               let aliasText = (party.rawAliasInDoc.trimmedNonEmpty ?? party.extractedName.trimmedNonEmpty) {
                                let sameAsPrimary = working.persons[personIdx].name.localizedCaseInsensitiveCompare(aliasText) == .orderedSame
                                let alreadySaved = working.persons[personIdx].aliases.contains {
                                    $0.localizedCaseInsensitiveCompare(aliasText) == .orderedSame
                                }
                                if !sameAsPrimary && !alreadySaved {
                                    working.persons[personIdx].aliases.append(aliasText)
                                    if !state.updatedPersonAliasIDs.contains(matchedID) {
                                        state.updatedPersonAliasIDs.append(matchedID)
                                    }
                                }
                            }
                        } else if let cleanName = party.extractedName.trimmedNonEmpty {
                            let lowerKey = cleanName.lowercased()
                            if let existing = working.persons.first(where: { $0.name.lowercased() == lowerKey }) {
                                finalPersonID = existing.id
                            } else if let cachedNew = newPersonIDByLowerName[lowerKey] {
                                finalPersonID = cachedNew
                            } else {
                                let created = Person(
                                    name: cleanName,
                                    kind: Person.inferredKind(forName: cleanName)
                                )
                                working.persons.append(created)
                                newPersonIDByLowerName[lowerKey] = created.id
                                state.createdPersonIDs.append(created.id)
                                finalPersonID = created.id
                            }
                        }

                        if let pid = finalPersonID,
                           !refs.contains(where: { $0.personId == pid }) {
                            refs.append(PartyReference(personId: pid, role: party.role, side: party.side))
                        }
                    }
                    resolvedPartyRefsByProposalID[proposal.id] = refs
                }

                // Pass 2: 逐条提案应用案件、审级、财务票据、节点与附件变更
                for proposal in selected {
                    if proposal.selectedIntent == .draftNoticeOnly {
                        if let draft = proposal.noticeDraft {
                            state.noticeDrafts.append(draft)
                        }
                        continue
                    }

                    // 2a. 解析或新建目标案件
                    let targetProjectID: UUID
                    switch proposal.targetChoice {
                    case .existingCase(let pid):
                        targetProjectID = pid
                        if let pIdx = working.projects.firstIndex(where: { $0.id == pid }) {
                            applyProjectEnrichment(
                                to: &working.projects[pIdx],
                                proposal: proposal,
                                partyRefs: resolvedPartyRefsByProposalID[proposal.id] ?? []
                            )
                            if !state.updatedProjectIDs.contains(pid) {
                                state.updatedProjectIDs.append(pid)
                            }
                        }

                    case .createNewCase:
                        let fields = proposal.proposedProject ?? AIProposedProjectFields(name: proposal.sourceDisplayTitle)
                        let cleanName = fields.name.trimmedNonEmpty ?? proposal.sourceDisplayTitle
                        let nameKey = cleanName.lowercased()
                        if let existingNewID = newProjectIDByLowerName[nameKey],
                           let pIdx = working.projects.firstIndex(where: { $0.id == existingNewID }) {
                            targetProjectID = existingNewID
                            applyProjectEnrichment(
                                to: &working.projects[pIdx],
                                proposal: proposal,
                                partyRefs: resolvedPartyRefsByProposalID[proposal.id] ?? []
                            )
                        } else {
                            let initialProceedings: [CaseProceeding]
                            if let proc = proposal.proposedProceeding {
                                initialProceedings = [proc]
                            } else if fields.caseNumber.trimmedNonEmpty != nil || fields.court.trimmedNonEmpty != nil {
                                let inferredStage = fields.caseNumber.map(ProceedingStage.infer(from:)) ?? .firstInstance
                                initialProceedings = [
                                    CaseProceeding(
                                        stage: inferredStage,
                                        caseNumber: fields.caseNumber.trimmedNonEmpty,
                                        court: fields.court.trimmedNonEmpty
                                    ),
                                ]
                            } else {
                                initialProceedings = []
                            }

                            let initialFinancials = CaseFinancials(
                                claimAmount: fields.claimAmount,
                                frozenAmount: fields.frozenAmount,
                                direction: fields.direction
                            ).sanitized()

                            let newProject = Project(
                                name: cleanName,
                                color: fields.color,
                                caseNumber: fields.caseNumber.trimmedNonEmpty,
                                parties: resolvedPartyRefsByProposalID[proposal.id] ?? [],
                                court: fields.court.trimmedNonEmpty,
                                caseStatus: .active,
                                businessProject: fields.businessProject.trimmedNonEmpty,
                                causeOfAction: fields.causeOfAction.trimmedNonEmpty,
                                caseSummary: fields.caseSummary.trimmedNonEmpty,
                                registrationUnit: fields.registrationUnit.trimmedNonEmpty,
                                riskHighlights: fields.riskHighlights,
                                extraNote: fields.extraNote.trimmedNonEmpty,
                                proceedings: initialProceedings,
                                currentProceedingID: initialProceedings.last?.id,
                                financials: initialFinancials
                            )
                            working.projects.append(newProject)
                            newProjectIDByLowerName[nameKey] = newProject.id
                            state.createdProjectIDs.append(newProject.id)
                            targetProjectID = newProject.id
                        }

                    case .needsUserSelection:
                        continue
                    }

                    for sid in proposal.sourceItemIDs {
                        state.projectIDsBySourceID[sid, default: []].insert(targetProjectID)
                    }
                    resolvedTargetProjectIDByProposalID[proposal.id] = targetProjectID

                    // 为该提案关联源文件/截图构建 DocumentAttachment 列表
                    let docCategory = documentCategory(for: proposal.documentKind)
                    let sourceAttachments: [DocumentAttachment] = proposal.sourceItemIDs.compactMap { sid in
                        guard let url = resolvedFileURLBySourceID[sid] else { return nil }
                        return DocumentStoreService.makeAttachment(
                            from: url,
                            category: docCategory,
                            note: "AI 识别原件（\(primaryRole.name)）"
                        )
                    }
                    sourceAttachmentsByProposalID[proposal.id] = sourceAttachments

                    var touchedAnyNodeForProposal = false

                    // 2b. 登记财务票据并累加已履行金额
                    let shouldRecordVouchers = proposal.selectedIntent == .recordFulfilledVoucher
                        || (proposal.selectedIntent == .createOrUpdateCaseAndNodes && !proposal.proposedVouchers.isEmpty)
                    if shouldRecordVouchers,
                       let pIdx = working.projects.firstIndex(where: { $0.id == targetProjectID }) {
                        let resolvedConflictAmount = proposal.fieldConflicts
                            .compactMap { $0.selectedOption?.resolvedAmount }
                            .first(where: { $0.isFinite && $0 > 0 })
                        var appliedConflictOverride = false

                        for proposedVoucher in proposal.proposedVouchers where proposedVoucher.isSelected {
                            var adjusted = proposedVoucher
                            if !appliedConflictOverride, let overrideAmount = resolvedConflictAmount {
                                adjusted.amount = overrideAmount
                                appliedConflictOverride = true
                            }
                            let voucher = adjusted.toFinancialVoucher(
                                attachmentID: sourceAttachments.first?.id,
                                createdAt: now
                            )
                            guard voucher.amount > 0 else { continue }
                            if let existingVIdx = working.projects[pIdx].vouchers.firstIndex(where: { $0.id == voucher.id }) {
                                working.projects[pIdx].vouchers[existingVIdx] = voucher
                            } else {
                                working.projects[pIdx].vouchers.append(voucher)
                            }
                            state.createdVoucherIDs.append(voucher.id)

                            if voucher.countsTowardFulfilled {
                                var fin = working.projects[pIdx].financials ?? CaseFinancials(direction: voucher.direction)
                                fin.fulfilledAmount = (fin.fulfilledAmount ?? 0) + voucher.amount
                                if fin.direction == nil {
                                    fin.direction = voucher.direction
                                }
                                working.projects[pIdx].financials = fin.sanitized()
                            }
                        }
                    }

                    // 2c. 写入 / 改期时间轴节点
                    let shouldMutateNodes: Bool = {
                        switch proposal.selectedIntent {
                        case .createOrUpdateCaseAndNodes, .createPaymentTodoNode, .rescheduleExistingNode, .appendProceedingStage:
                            return true
                        case .recordFulfilledVoucher, .attachArchiveOnly, .draftNoticeOnly:
                            return false
                        }
                    }()

                    let currentProceedingID = working.projects.first(where: { $0.id == targetProjectID })?.currentProceedingID

                    if shouldMutateNodes {
                        for proposedNode in proposal.proposedNodes where proposedNode.isSelected {
                            let dates = proposedNode.resolvedDates(calendar: calendar)
                                ?? (start: nowStartOfDay, end: nowStartOfDay)
                            let finalReminders: [ReminderRule]
                            if proposedNode.deadlineKind == .statutory && proposedNode.reminders.isEmpty {
                                finalReminders = StatutoryDeadlineCalculator.safetyReminderRules(for: proposedNode.title)
                            } else {
                                finalReminders = proposedNode.reminders
                            }

                            switch proposedNode.mutationStrategy {
                            case .rescheduleExisting(let existingNodeID, _, _):
                                if let nIdx = working.nodes.firstIndex(where: { $0.id == existingNodeID }) {
                                    working.nodes[nIdx].end = dates.end
                                    if working.nodes[nIdx].start > dates.end || working.nodes[nIdx].isMilestone {
                                        working.nodes[nIdx].start = min(dates.start, dates.end)
                                    }
                                    if proposedNode.includesTime {
                                        working.nodes[nIdx].includesTime = true
                                    }
                                    if proposedNode.deadlineKind == .statutory {
                                        working.nodes[nIdx].deadlineKind = .statutory
                                        if working.nodes[nIdx].reminders.isEmpty {
                                            working.nodes[nIdx].reminders = finalReminders
                                        }
                                    }
                                    appendUniqueAttachments(sourceAttachments, into: &working.nodes[nIdx].attachments)
                                    if let noteText = proposedNode.notes.trimmedNonEmpty {
                                        working.nodes[nIdx].notes = appendUniqueNote(working.nodes[nIdx].notes, noteText)
                                    }
                                    proposedNodeIDToRealNodeID[proposedNode.id] = existingNodeID
                                    state.rescheduledNodeIDs.append(existingNodeID)
                                    touchedAnyNodeForProposal = true
                                    continue
                                }
                                // 找不到既有节点时降级为新建
                                let created = makeNode(
                                    from: proposedNode,
                                    projectID: targetProjectID,
                                    proceedingID: currentProceedingID,
                                    dates: dates,
                                    reminders: finalReminders,
                                    attachments: sourceAttachments
                                )
                                working.nodes.append(created)
                                proposedNodeIDToRealNodeID[proposedNode.id] = created.id
                                state.createdNodeIDs.append(created.id)
                                if let amt = created.amount {
                                    committedPaymentNodeKeys.append((targetProjectID, amt, calendar.startOfDay(for: created.end)))
                                }
                                touchedAnyNodeForProposal = true

                            case .createNew:
                                let created = makeNode(
                                    from: proposedNode,
                                    projectID: targetProjectID,
                                    proceedingID: currentProceedingID,
                                    dates: dates,
                                    reminders: finalReminders,
                                    attachments: sourceAttachments
                                )
                                working.nodes.append(created)
                                proposedNodeIDToRealNodeID[proposedNode.id] = created.id
                                state.createdNodeIDs.append(created.id)
                                if let amt = created.amount {
                                    committedPaymentNodeKeys.append((targetProjectID, amt, calendar.startOfDay(for: created.end)))
                                }
                                touchedAnyNodeForProposal = true

                            case .createFollowUpLinked(let predecessorNodeID, _, let linkKind):
                                let created = makeNode(
                                    from: proposedNode,
                                    projectID: targetProjectID,
                                    proceedingID: currentProceedingID,
                                    dates: dates,
                                    reminders: finalReminders,
                                    attachments: sourceAttachments
                                )
                                working.nodes.append(created)
                                proposedNodeIDToRealNodeID[proposedNode.id] = created.id
                                state.createdNodeIDs.append(created.id)
                                if let amt = created.amount {
                                    committedPaymentNodeKeys.append((targetProjectID, amt, calendar.startOfDay(for: created.end)))
                                }
                                touchedAnyNodeForProposal = true

                                if working.nodes.contains(where: { $0.id == predecessorNodeID }) && predecessorNodeID != created.id {
                                    let link = NodeLink(
                                        sourceNodeID: predecessorNodeID,
                                        targetNodeID: created.id,
                                        kind: linkKind,
                                        note: "AI 识别后续程序关联"
                                    )
                                    working.links.append(link)
                                    state.createdLinkIDs.append(link.id)
                                }
                            }
                        }
                    }

                    touchedAnyNodeByProposalID[proposal.id] = touchedAnyNodeForProposal
                }

                // Pass 2.5: 处理已裁决的 Class 5 尾款待办与纯凭证/归档附件承载节点（与提案顺序无关，杜绝重复建节点）
                for proposal in selected where proposal.selectedIntent != .draftNoticeOnly {
                    guard let targetProjectID = resolvedTargetProjectIDByProposalID[proposal.id] else { continue }
                    let currentProceedingID = working.projects.first(where: { $0.id == targetProjectID })?.currentProceedingID
                    let sourceAttachments = sourceAttachmentsByProposalID[proposal.id] ?? []
                    var touchedAnyNodeForProposal = touchedAnyNodeByProposalID[proposal.id] ?? false

                    for conflict in proposal.fieldConflicts {
                        guard let opt = conflict.selectedOption,
                              let todoAmount = opt.followUpTodoAmount,
                              todoAmount > 0 else {
                            continue
                        }
                        let dueDate = opt.resolvedDate
                            ?? calendar.date(byAdding: .day, value: 7, to: nowStartOfDay)
                            ?? nowStartOfDay
                        let dueDay = calendar.startOfDay(for: dueDate)

                        let alreadyCommitted = committedPaymentNodeKeys.contains { entry in
                            entry.projectID == targetProjectID
                                && abs(entry.amount - todoAmount) < 1.0
                                && calendar.isDate(entry.day, inSameDayAs: dueDay)
                        }
                        if !alreadyCommitted {
                            let counterparty = proposal.proposedVouchers.first?.counterpartyName
                                ?? proposal.parties.first?.extractedName
                                ?? proposal.sourceDisplayTitle
                            let direction = proposal.proposedVouchers.first?.direction ?? .receivable
                            let todoNode = Node(
                                title: "尾款待办（\(counterparty)）",
                                projectID: targetProjectID,
                                kind: .task,
                                status: .notStarted,
                                start: dueDay,
                                end: dueDay,
                                includesTime: false,
                                deadlineKind: .planned,
                                scopeSummary: "跨文档金额核销差额尾款跟进",
                                attachments: sourceAttachments,
                                notes: opt.sourceDescription.trimmedNonEmpty,
                                proceedingID: currentProceedingID,
                                amount: todoAmount,
                                paymentDirection: direction
                            )
                            working.nodes.append(todoNode)
                            state.createdNodeIDs.append(todoNode.id)
                            committedPaymentNodeKeys.append((targetProjectID, todoAmount, dueDay))
                            touchedAnyNodeForProposal = true
                        }
                    }

                    // 归档模式 或 纯财务票据模式（含原件/截图附件且尚未触达任何节点）：创建已完成归档节点承载附件引用
                    if !touchedAnyNodeForProposal && !sourceAttachments.isEmpty
                        && (proposal.selectedIntent == .attachArchiveOnly || proposal.selectedIntent == .recordFulfilledVoucher) {
                        let firstVoucher = proposal.proposedVouchers.first(where: \.isSelected)
                        let archiveDate = firstVoucher?.issueDate.map { calendar.startOfDay(for: $0) } ?? nowStartOfDay
                        let archiveTitle = proposal.selectedIntent == .attachArchiveOnly
                            ? "归档文书：\(proposal.sourceDisplayTitle)"
                            : "财务凭证登记：\(proposal.sourceDisplayTitle)"
                        let archiveNode = Node(
                            title: archiveTitle,
                            projectID: targetProjectID,
                            kind: .milestone,
                            status: .done,
                            start: archiveDate,
                            end: archiveDate,
                            includesTime: false,
                            deadlineKind: .planned,
                            attachments: sourceAttachments,
                            notes: "AI 识别原件/截图持久化归档",
                            proceedingID: currentProceedingID,
                            amount: firstVoucher?.amount,
                            paymentDirection: firstVoucher?.direction
                        )
                        working.nodes.append(archiveNode)
                        state.createdNodeIDs.append(archiveNode.id)
                        touchedAnyNodeForProposal = true
                    }
                    touchedAnyNodeByProposalID[proposal.id] = touchedAnyNodeForProposal
                }

                // Pass 3: 写入显式 proposedLinks
                for proposal in selected where proposal.selectedIntent != .draftNoticeOnly {
                    for proposedLink in proposal.proposedLinks where proposedLink.isSelected {
                        guard let srcID = proposedLink.sourceExistingNodeID ?? proposedLink.sourceProposedNodeID.flatMap({ proposedNodeIDToRealNodeID[$0] }),
                              let dstID = proposedLink.targetExistingNodeID ?? proposedLink.targetProposedNodeID.flatMap({ proposedNodeIDToRealNodeID[$0] }),
                              srcID != dstID,
                              working.nodes.contains(where: { $0.id == srcID }),
                              working.nodes.contains(where: { $0.id == dstID }) else {
                            continue
                        }
                        let duplicate = working.links.contains {
                            $0.sourceNodeID == srcID && $0.targetNodeID == dstID && $0.kind == proposedLink.kind
                        }
                        if !duplicate {
                            let link = NodeLink(
                                sourceNodeID: srcID,
                                targetNodeID: dstID,
                                kind: proposedLink.kind,
                                note: proposedLink.note,
                                notifyOnSourceDone: proposedLink.notifyOnSourceDone
                            )
                            working.links.append(link)
                            state.createdLinkIDs.append(link.id)
                        }
                    }
                }

                return state
            }
        } else {
            var draftAcc = MutationAccumulator()
            draftAcc.noticeDrafts = selected.compactMap(\.noticeDraft)
            (acc, auditEntryID) = (draftAcc, nil)
        }

        // 记录源文书 SHA-256 指纹（用于后续重复导入零 Token 幂等拦截）
        var recordedHashes: [String] = []
        if let auditEntryID {
            for sid in referencedSourceIDs {
                guard let item = sourceByID[sid], !item.contentSHA256.isEmpty else { continue }
                let relatedPIDs = Array(acc.projectIDsBySourceID[sid] ?? [])
                let record = IngestedDocumentRecord(
                    sourceSHA256: item.contentSHA256,
                    originalFileName: item.displayName,
                    ingestedAt: now,
                    auditEntryID: auditEntryID,
                    aiRoleName: primaryRole.name,
                    relatedProjectIDs: relatedPIDs
                )
                store.recordIngestedDocument(record)
                recordedHashes.append(record.sourceSHA256)
            }
        }

        // 回写持久化的剪贴板截图 URL 到 sourceItems
        for (sid, savedURL) in newlyPersistedCaptureBySourceID {
            if let idx = sourceItems.firstIndex(where: { $0.id == sid }) {
                sourceItems[idx].sourceURL = savedURL
            }
        }

        // 移除已提交提案
        let committedIDs = Set(selected.map(\.id))
        proposals.removeAll { committedIDs.contains($0.id) }

        let summary = buildCommitSummaryMessage(
            createdProjects: acc.createdProjectIDs.count,
            createdNodes: acc.createdNodeIDs.count,
            rescheduledNodes: acc.rescheduledNodeIDs.count,
            createdVouchers: acc.createdVoucherIDs.count,
            learnedAliases: acc.updatedPersonAliasIDs.count,
            drafts: acc.noticeDrafts.count
        )
        let report = AICommitReport(
            auditEntryID: auditEntryID,
            createdProjectIDs: acc.createdProjectIDs,
            updatedProjectIDs: acc.updatedProjectIDs,
            createdNodeIDs: acc.createdNodeIDs,
            rescheduledNodeIDs: acc.rescheduledNodeIDs,
            createdLinkIDs: acc.createdLinkIDs,
            createdVoucherIDs: acc.createdVoucherIDs,
            createdPersonIDs: acc.createdPersonIDs,
            updatedPersonAliasIDs: acc.updatedPersonAliasIDs,
            recordedDocumentHashes: recordedHashes,
            noticeDrafts: acc.noticeDrafts,
            summaryMessage: summary
        )
        lastCommitReport = report
        store.showAIIngestFeedback(message: summary, canUndo: auditEntryID != nil)
        return .success(report)
    }

    // MARK: - Private Helpers

    private func findDuplicateRecord(forSHA256 sha256: String) -> IngestedDocumentRecord? {
        let normalized = sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return nil }

        if let persisted = store?.data.ingestedDocuments.first(where: { $0.sourceSHA256 == normalized }) {
            return persisted
        }
        if let activeInBatch = sourceItems.first(where: { item in
            guard item.contentSHA256 == normalized else { return false }
            if case .failed = item.state { return false }
            return true
        }) {
            return IngestedDocumentRecord(
                sourceSHA256: normalized,
                originalFileName: activeInBatch.displayName,
                ingestedAt: nowProvider(),
                auditEntryID: UUID(),
                aiRoleName: "当前识别队列"
            )
        }
        return nil
    }

    private func recomputeNodeWithAnchorDate(_ anchorDate: Date, proposalIndex pIdx: Int, nodeIndex nIdx: Int) {
        if proposals[pIdx].proposedNodes[nIdx].statutorySpec != nil {
            proposals[pIdx].proposedNodes[nIdx].statutorySpec?.anchorDate = anchorDate
            if let spec = proposals[pIdx].proposedNodes[nIdx].statutorySpec {
                let computed = StatutoryDeadlineCalculator.compute(spec: spec, calendar: calendar)
                if let deadline = computed.deadline {
                    proposals[pIdx].proposedNodes[nIdx].end = deadline
                    let existingStart = proposals[pIdx].proposedNodes[nIdx].start
                    proposals[pIdx].proposedNodes[nIdx].start = existingStart.map { min($0, deadline) } ?? deadline
                    if proposals[pIdx].proposedNodes[nIdx].reminders.isEmpty {
                        proposals[pIdx].proposedNodes[nIdx].reminders = StatutoryDeadlineCalculator.safetyReminderRules(
                            for: proposals[pIdx].proposedNodes[nIdx].title
                        )
                    }
                    proposals[pIdx].proposedNodes[nIdx].notes = appendUniqueNote(
                        proposals[pIdx].proposedNodes[nIdx].notes,
                        computed.explanation
                    )
                }
            }
        } else {
            let day = calendar.startOfDay(for: anchorDate)
            proposals[pIdx].proposedNodes[nIdx].end = day
            proposals[pIdx].proposedNodes[nIdx].start = proposals[pIdx].proposedNodes[nIdx].start.map { min($0, day) } ?? day
        }
    }

    private func refreshDuplicateWarning(at idx: Int) {
        guard proposals.indices.contains(idx), let store else { return }
        if case .existingCase(let pid) = proposals[idx].targetChoice {
            proposals[idx].duplicateAuditWarning = AIEntityResolutionEngine.detectSemanticDuplicateWarning(
                for: proposals[idx],
                targetProjectID: pid,
                appData: store.data,
                auditEntries: store.auditStore.entries,
                calendar: calendar
            )
        } else {
            proposals[idx].duplicateAuditWarning = nil
        }
    }

    private func combinedSourceText(for proposal: AIExtractionProposal) -> String {
        let sourceByID = Dictionary(sourceItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return proposal.sourceItemIDs
            .compactMap { sourceByID[$0]?.prepared?.combinedText }
            .joined(separator: "\n")
    }

    private func sortProposals() {
        proposals.sort { lhs, rhs in
            if lhs.priorityRank != rhs.priorityRank {
                return lhs.priorityRank < rhs.priorityRank
            }
            if lhs.sourceDisplayTitle != rhs.sourceDisplayTitle {
                return lhs.sourceDisplayTitle.localizedCompare(rhs.sourceDisplayTitle) == .orderedAscending
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    private func applyProjectEnrichment(
        to project: inout Project,
        proposal: AIExtractionProposal,
        partyRefs: [PartyReference]
    ) {
        // 合并尚未关联的当事人引用
        for ref in partyRefs {
            if !project.parties.contains(where: { $0.personId == ref.personId }) {
                project.parties.append(ref)
            }
        }

        if let fields = proposal.proposedProject,
           proposal.selectedIntent == .createOrUpdateCaseAndNodes || proposal.selectedIntent == .appendProceedingStage {
            if project.caseNumber.trimmedNonEmpty == nil, let cn = fields.caseNumber.trimmedNonEmpty {
                project.caseNumber = cn
            }
            if project.court.trimmedNonEmpty == nil, let court = fields.court.trimmedNonEmpty {
                project.court = court
            }
            if project.causeOfAction.trimmedNonEmpty == nil, let cause = fields.causeOfAction.trimmedNonEmpty {
                project.causeOfAction = cause
            }
            if project.caseSummary.trimmedNonEmpty == nil, let summary = fields.caseSummary.trimmedNonEmpty {
                project.caseSummary = summary
            }
            if project.businessProject.trimmedNonEmpty == nil, let bp = fields.businessProject.trimmedNonEmpty {
                project.businessProject = bp
            }
            if project.registrationUnit.trimmedNonEmpty == nil, let unit = fields.registrationUnit.trimmedNonEmpty {
                project.registrationUnit = unit
            }
            for risk in fields.riskHighlights where !project.riskHighlights.contains(risk) {
                project.riskHighlights.append(risk)
            }
            if let claim = fields.claimAmount, claim > 0, project.financials?.claimAmount == nil {
                var fin = project.financials ?? CaseFinancials()
                fin.claimAmount = claim
                if fin.direction == nil { fin.direction = fields.direction }
                project.financials = fin.sanitized()
            }
        }

        // 追加新审级程序记录
        if let proc = proposal.proposedProceeding,
           proposal.selectedIntent == .appendProceedingStage || proposal.selectedIntent == .createOrUpdateCaseAndNodes {
            let normNewCN = proc.caseNumber.map(AIEntityResolutionEngine.normalizeCaseNumber) ?? ""
            let alreadyExists = project.proceedings.contains { existing in
                let normOld = existing.caseNumber.map(AIEntityResolutionEngine.normalizeCaseNumber) ?? ""
                if !normNewCN.isEmpty && !normOld.isEmpty {
                    return normOld == normNewCN
                }
                return existing.stage == proc.stage && normNewCN.isEmpty
            }
            if !alreadyExists && (proposal.selectedIntent == .appendProceedingStage || !normNewCN.isEmpty) {
                project.proceedings.append(proc)
                project.currentProceedingID = proc.id
            }
        }
    }

    private func makeNode(
        from proposed: AIProposedNodeItem,
        projectID: UUID,
        proceedingID: UUID?,
        dates: (start: Date, end: Date),
        reminders: [ReminderRule],
        attachments: [DocumentAttachment]
    ) -> Node {
        Node(
            id: proposed.id,
            title: proposed.title,
            projectID: projectID,
            kind: proposed.kind,
            status: proposed.status,
            start: dates.start,
            end: dates.end,
            includesTime: proposed.includesTime,
            deadlineKind: proposed.deadlineKind,
            scopeSummary: proposed.scopeSummary.trimmedNonEmpty,
            checklist: proposed.checklistTitles.map { ChecklistItem(title: $0) },
            reminders: reminders,
            attachments: attachments,
            notes: proposed.notes.trimmedNonEmpty,
            proceedingID: proceedingID,
            amount: proposed.amount,
            paymentDirection: proposed.paymentDirection
        )
    }

    private func appendUniqueAttachments(
        _ incoming: [DocumentAttachment],
        into existing: inout [DocumentAttachment]
    ) {
        for att in incoming {
            if !existing.contains(where: { $0.lastKnownPath == att.lastKnownPath }) {
                existing.append(att)
            }
        }
    }

    private func persistPastedCapture(
        data: Data,
        displayName: String,
        sha256: String
    ) throws -> URL {
        try FileManager.default.createDirectory(
            at: capturesDirectoryURL,
            withIntermediateDirectories: true
        )
        let invalidChars = CharacterSet(charactersIn: "/:\\?%*|\"<>").union(.newlines).union(.controlCharacters)
        let baseName = displayName
            .components(separatedBy: invalidChars)
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = baseName.isEmpty ? "capture.png" : baseName
        let fileNameWithExt = cleaned.lowercased().hasSuffix(".png") ? cleaned : "\(cleaned).png"
        let prefix = sha256.isEmpty ? UUID().uuidString.prefix(8) : sha256.prefix(16)
        let targetURL = capturesDirectoryURL.appendingPathComponent("\(prefix)-\(fileNameWithExt)")
        if !FileManager.default.fileExists(atPath: targetURL.path) {
            try data.write(to: targetURL, options: [.atomic])
        }
        return targetURL
    }

    private func documentCategory(for kind: AIDocumentKind) -> DocumentCategory {
        switch kind {
        case .courtSummons, .courtRulingOrJudgment, .deliveryReceipt:
            return .courtOrder
        case .pleadingOrEvidence:
            return .pleading
        case .invoiceOrReceipt, .erpScreenshot:
            return .evidence
        case .chatScreenshot, .generalNotice:
            return .correspondence
        case .excelLedger:
            return .other
        }
    }

    private func buildCommitSummaryMessage(
        createdProjects: Int,
        createdNodes: Int,
        rescheduledNodes: Int,
        createdVouchers: Int,
        learnedAliases: Int,
        drafts: Int
    ) -> String {
        var parts: [String] = []
        if createdProjects > 0 { parts.append("新建 \(createdProjects) 个案件") }
        if createdNodes > 0 { parts.append("新增 \(createdNodes) 个节点") }
        if rescheduledNodes > 0 { parts.append("调整 \(rescheduledNodes) 个既有节点排期") }
        if createdVouchers > 0 { parts.append("登记 \(createdVouchers) 张财务票据") }
        if learnedAliases > 0 { parts.append("记住 \(learnedAliases) 个简称别名") }
        if drafts > 0 { parts.append("生成 \(drafts) 份草稿") }
        if parts.isEmpty {
            return "AI 识别结果已同步"
        }
        return "AI 入库完成：\(parts.joined(separator: "、"))"
    }

    private func makeGrounding(
        sourceID: UUID,
        pageRef: String?,
        quote: String?,
        confidence: String?
    ) -> AIGroundedSpan? {
        guard pageRef.trimmedNonEmpty != nil || quote.trimmedNonEmpty != nil else { return nil }
        return AIGroundedSpan(
            sourceFileID: sourceID,
            pageOrRegionRef: pageRef.trimmedNonEmpty,
            quote: quote.trimmedNonEmpty,
            confidence: parseConfidence(confidence)
        )
    }

    private func appendUniqueNote(_ existing: String?, _ addition: String) -> String {
        guard let cleanAdd = addition.trimmedNonEmpty else { return existing ?? "" }
        guard let current = existing.trimmedNonEmpty else { return cleanAdd }
        if current.contains(cleanAdd) { return current }
        return "\(current)\n\(cleanAdd)"
    }

    private func parseConfidence(_ raw: String?) -> AIConfidenceLevel {
        guard let lower = raw.trimmedNonEmpty?.lowercased() else { return .medium }
        return AIConfidenceLevel(rawValue: lower) ?? .medium
    }

    private func parsePartyRole(_ raw: String) -> PartyRole? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = PartyRole(rawValue: trimmed) { return exact }
        for role in PartyRole.allCases where role.label == trimmed {
            return role
        }
        return nil
    }

    private func parsePartySide(_ raw: String) -> PartySide? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = PartySide(rawValue: trimmed) { return exact }
        for side in PartySide.allCases where side.label == trimmed {
            return side
        }
        return nil
    }

    private func parsePaymentDirection(_ raw: String) -> PaymentDirection? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = PaymentDirection(rawValue: trimmed) { return exact }
        if trimmed.contains("应收") || trimmed.contains("收款") || trimmed.contains("回款") { return .receivable }
        if trimmed.contains("应付") || trimmed.contains("付款") || trimmed.contains("支付") { return .payable }
        return nil
    }

    private func parseProceedingStage(_ raw: String) -> ProceedingStage {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = ProceedingStage(rawValue: trimmed) { return exact }
        return ProceedingStage.infer(from: trimmed)
    }
}
