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

    var ledgerRegistrationUnit: String? {
        get { ledgerValue(Project.ledgerKeyRegistrationUnit) }
        set { setLedgerValue(Project.ledgerKeyRegistrationUnit, newValue) }
    }

    var ledgerProjectContact: String? {
        get { ledgerValue(Project.ledgerKeyProjectContact) }
        set { setLedgerValue(Project.ledgerKeyProjectContact, newValue) }
    }

    var ledgerRegistrationDate: String? {
        get { ledgerValue(Project.ledgerKeyRegistrationDate) }
        set { setLedgerValue(Project.ledgerKeyRegistrationDate, newValue) }
    }

    var ledgerArchiveNumber: String? {
        get { ledgerValue(Project.ledgerKeyArchiveNumber) }
        set { setLedgerValue(Project.ledgerKeyArchiveNumber, newValue) }
    }

    var ledgerClosedDate: String? {
        get { ledgerValue(Project.ledgerKeyClosedDate) }
        set { setLedgerValue(Project.ledgerKeyClosedDate, newValue) }
    }

    var ledgerCaseStage: String? {
        get { ledgerValue(Project.ledgerKeyCaseStage) }
        set { setLedgerValue(Project.ledgerKeyCaseStage, newValue) }
    }

    var ledgerCauseOfAction: String? {
        get { ledgerValue(Project.ledgerKeyCauseOfAction) }
        set { setLedgerValue(Project.ledgerKeyCauseOfAction, newValue) }
    }

    var ledgerCaseSummary: String? {
        get { ledgerValue(Project.ledgerKeyCaseSummary) }
        set { setLedgerValue(Project.ledgerKeyCaseSummary, newValue) }
    }

    var ledgerLawyerContact: String? {
        get { ledgerValue(Project.ledgerKeyLawyerContact) }
        set { setLedgerValue(Project.ledgerKeyLawyerContact, newValue) }
    }

    var ledgerSheetName: String? {
        get { ledgerValue(Project.ledgerKeySheetName) }
        set { setLedgerValue(Project.ledgerKeySheetName, newValue) }
    }

    var ledgerExtraNote: String? {
        get { ledgerValue(Project.ledgerKeyExtraNote) }
        set { setLedgerValue(Project.ledgerKeyExtraNote, newValue) }
    }

    var hasLedgerMetadata: Bool {
        guard let customFields else { return false }
        return customFields.contains { key, value in
            key.hasPrefix("ledger.") && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    mutating func applyLedgerFieldValues(_ values: [String: String]) {
        if let value = values[Project.ledgerKeyRegistrationUnit] {
            ledgerRegistrationUnit = value
        }
        if let value = values[Project.ledgerKeyProjectContact] {
            ledgerProjectContact = value
        }
        if let value = values[Project.ledgerKeyRegistrationDate] {
            ledgerRegistrationDate = value
        }
        if let value = values[Project.ledgerKeyArchiveNumber] {
            ledgerArchiveNumber = value
        }
        if let value = values[Project.ledgerKeyClosedDate] {
            ledgerClosedDate = value
        }
        if let value = values[Project.ledgerKeyCaseStage] {
            ledgerCaseStage = value
        }
        if let value = values[Project.ledgerKeyCauseOfAction] {
            ledgerCauseOfAction = value
        }
        if let value = values[Project.ledgerKeyCaseSummary] {
            ledgerCaseSummary = value
        }
        if let value = values[Project.ledgerKeyLawyerContact] {
            ledgerLawyerContact = value
        }
        if let value = values[Project.ledgerKeySheetName] {
            ledgerSheetName = value
        }
        if let value = values[Project.ledgerKeyExtraNote] {
            ledgerExtraNote = value
        }
    }

    private func ledgerValue(_ key: String) -> String? {
        guard let raw = customFields?[key] else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private mutating func setLedgerValue(_ key: String, _ raw: String?) {
        var fields = customFields ?? [:]
        if let raw {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                fields.removeValue(forKey: key)
            } else {
                fields[key] = trimmed
            }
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
    var createInitialNodeWhenEmpty: Bool = true
    var skipClosedCases: Bool = false
    var skipHiddenRows: Bool = false
    var replaceDemoData: Bool = false
    var referenceDate: Date = Date()
}

struct CaseLedgerParsedRow: Identifiable, Equatable {
    let id: String
    let sheetName: String
    let rowNumber: Int
    let archiveNumber: String?
    var caseName: String
    let caseNumber: String?
    let court: String?
    let registrationUnit: String?
    let projectContact: String?
    let registrationDate: String?
    let closedDate: String?
    let caseStage: String?
    let causeOfAction: String?
    let caseSummary: String?
    let lawyerContact: String?
    let extraNote: String?
    let isArchived: Bool
    let parties: [ParsedLedgerParty]
    let nodes: [ParsedLedgerNode]
    var matchedExistingProjectID: UUID?
    var mergesIntoEarlierBatchRow: Bool
}

struct CaseLedgerImportPlan: Equatable {
    let sourceFileName: String
    let detectedOurEntity: String?
    let rows: [CaseLedgerParsedRow]
    let warnings: [String]
    let newProjectCount: Int
    let updatedProjectCount: Int
    let archivedRowCount: Int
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

    static func parseParties(
        raw: String,
        defaultRole: PartyRole,
        ourEntityKeyword: String
    ) -> [ParsedLedgerParty] {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, normalized != "/", normalized != "-" else { return [] }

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
        var seen: Set<String> = []
        for token in tokens {
            guard let party = parsePartyToken(
                token,
                defaultRole: defaultRole,
                ourEntityKeyword: ourEntityKeyword
            ) else { continue }
            let key = "\(party.name)|\(party.role.rawValue)"
            guard seen.insert(key).inserted else { continue }
            parties.append(party)
        }
        return parties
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

    private static func parsePartyToken(
        _ rawToken: String,
        defaultRole: PartyRole,
        ourEntityKeyword: String
    ) -> ParsedLedgerParty? {
        var name = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }

        for prefix in ["原告：", "原告:", "被告：", "被告:"] where name.hasPrefix(prefix) {
            name.removeFirst(prefix.count)
            name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var isThirdParty = false
        for prefix in ["第三人：", "第三人:"] where name.hasPrefix(prefix) {
            name.removeFirst(prefix.count)
            name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            isThirdParty = true
        }
        if !isThirdParty, name.hasPrefix("第三人 ") {
            name.removeFirst("第三人 ".count)
            name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            isThirdParty = true
        }
        if !isThirdParty, name.hasPrefix("第三人") {
            let remainder = String(name.dropFirst("第三人".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if remainder.count >= 2 {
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

        let role = isThirdParty ? PartyRole.thirdParty : defaultRole
        let kind = isOrganization(name) ? PersonKind.legalEntity : PersonKind.natural
        let side: PartySide
        if isOurEntity(name: name, keyword: ourEntityKeyword) {
            side = .ours
        } else if role == .thirdParty {
            side = .other
        } else {
            side = .opposing
        }
        return ParsedLedgerParty(name: name, role: role, side: side, kind: kind)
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

    private static func isOurEntity(name: String, keyword: String) -> Bool {
        let trimmedKeyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKeyword.isEmpty else { return false }
        if name.localizedCaseInsensitiveContains(trimmedKeyword) { return true }
        if name.count >= 2, trimmedKeyword.localizedCaseInsensitiveContains(name) { return true }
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
        calendar: Calendar = .current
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
                calendar: calendar
            ) {
                return node
            }
            let day = calendar.startOfDay(for: fallbackDate)
            let title = line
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
                sourceLine: line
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

    private static func parseDatedMilestone(
        _ line: String,
        isClosed: Bool,
        referenceDate: Date,
        calendar: Calendar
    ) -> ParsedLedgerNode? {
        if let regex = chineseDateRegex,
           let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
           let groups = captureGroups(match: match, regex: regex, text: line),
           let year = groups[0].flatMap(Int.init),
           let month = groups[1].flatMap(Int.init),
           let day = groups[2].flatMap(Int.init) {
            let meridiem = groups[3]
            let rawHour = groups[4].flatMap(Int.init)
            let rawMinute = groups[5].flatMap(Int.init) ?? 0
            var hour = rawHour ?? 0
            if let meridiem,
               ["下午", "晚上", "中午"].contains(meridiem),
               (1...11).contains(hour) {
                hour += 12
            }
            let includesTime = rawHour != nil
            guard let date = validDate(
                year: year,
                month: month,
                day: day,
                hour: includesTime ? hour : 0,
                minute: includesTime ? rawMinute : 0,
                calendar: calendar
            ) else { return nil }
            return makeMilestone(
                line: line,
                match: match,
                date: date,
                includesTime: includesTime,
                isClosed: isClosed,
                referenceDate: referenceDate,
                calendar: calendar
            )
        }

        if let regex = compactDateRegex,
           let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
           let groups = captureGroups(match: match, regex: regex, text: line),
           let year = groups[0].flatMap(Int.init),
           let month = groups[1].flatMap(Int.init),
           let day = groups[2].flatMap(Int.init),
           let date = validDate(year: year, month: month, day: day, hour: 0, minute: 0, calendar: calendar) {
            return makeMilestone(
                line: line,
                match: match,
                date: calendar.startOfDay(for: date),
                includesTime: false,
                isClosed: isClosed,
                referenceDate: referenceDate,
                calendar: calendar
            )
        }

        if let regex = monthEndRegex,
           let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
           let groups = captureGroups(match: match, regex: regex, text: line),
           let year = groups[0].flatMap(Int.init),
           let month = groups[1].flatMap(Int.init),
           let firstOfMonth = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
           let dayRange = calendar.range(of: .day, in: .month, for: firstOfMonth),
           let date = validDate(
               year: year,
               month: month,
               day: dayRange.count,
               hour: 0,
               minute: 0,
               calendar: calendar
           ) {
            return makeMilestone(
                line: line,
                match: match,
                date: calendar.startOfDay(for: date),
                includesTime: false,
                isClosed: isClosed,
                referenceDate: referenceDate,
                calendar: calendar
            )
        }

        if let regex = slashDateRegex,
           let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
           let groups = captureGroups(match: match, regex: regex, text: line),
           let year = groups[0].flatMap(Int.init),
           let month = groups[1].flatMap(Int.init),
           let day = groups[2].flatMap(Int.init),
           let date = validDate(year: year, month: month, day: day, hour: 0, minute: 0, calendar: calendar) {
            return makeMilestone(
                line: line,
                match: match,
                date: calendar.startOfDay(for: date),
                includesTime: false,
                isClosed: isClosed,
                referenceDate: referenceDate,
                calendar: calendar
            )
        }
        return nil
    }

    private static func makeMilestone(
        line: String,
        match: NSTextCheckingResult,
        date: Date,
        includesTime: Bool,
        isClosed: Bool,
        referenceDate: Date,
        calendar: Calendar
    ) -> ParsedLedgerNode {
        let suffix: String
        if let range = Range(match.range, in: line) {
            suffix = String(line[range.upperBound...])
        } else {
            suffix = ""
        }
        let title = cleanedTitle(suffix)
        let start = includesTime ? date : calendar.startOfDay(for: date)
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
            sourceLine: line
        )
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
        let detected = detectDefaultOurEntity(in: workbook)
        let trimmedKeyword = options.ourEntityKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveKeyword = trimmedKeyword.isEmpty ? (detected ?? "") : trimmedKeyword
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
        let existingNames = Set(
            effectiveExistingData.persons.map {
                normalizedName($0.name)
            }
        )
        var newPersonNames: [String] = []
        var seenNewPersonNames: Set<String> = []

        for sheet in workbook.sheets {
            guard let layout = ledgerLayout(for: sheet) else { continue }
            recognizedAnySheet = true
            if layout.missingHeaders > 0 {
                warnings.append("工作表「\(sheet.name)」表头不完整，已按标准列序回退读取。")
            }

            for row in sheet.rows where row.rowNumber > layout.headerRowNumber {
                guard hasLedgerContent(row: row, layout: layout) else {
                    skippedBlankRows += 1
                    continue
                }

                let archiveNumber = optionalText(row.text(layout.columns["档案号"] ?? "E"))
                let caseNumber = optionalText(row.text(layout.columns["案号"] ?? "O"))
                let registrationDate = normalizedDateText(row.text(layout.columns["登记日期"] ?? "D"))
                let closedDate = normalizedDateText(row.text(layout.columns["结案时间"] ?? "I"))
                let isArchived = row.text(layout.columns["是否结案"] ?? "H")
                    .trimmingCharacters(in: .whitespacesAndNewlines) == "是"
                let fallbackDate = registrationDate.flatMap { XlsxReader.parseDateYMD($0) }
                    ?? options.referenceDate
                if row.isHidden {
                    totalHiddenRowsInWorkbook += 1
                }
                if isArchived {
                    totalClosedRowsInWorkbook += 1
                }
                if options.skipHiddenRows, row.isHidden {
                    skippedHiddenCount += 1
                    continue
                }
                if options.skipClosedCases, isArchived {
                    skippedClosedCount += 1
                    continue
                }

                let parties = parseParties(
                    raw: row.text(layout.columns["原告"] ?? "F"),
                    defaultRole: .plaintiff,
                    ourEntityKeyword: effectiveKeyword
                ) + parseParties(
                    raw: row.text(layout.columns["被告"] ?? "G"),
                    defaultRole: .defendant,
                    ourEntityKeyword: effectiveKeyword
                )
                let nodes = parseImportantNodes(
                    raw: row.text(layout.columns["重要节点"] ?? "K"),
                    fallbackDate: fallbackDate,
                    isClosed: isArchived,
                    referenceDate: options.referenceDate
                )
                let causeOfAction = optionalText(row.text(layout.columns["案由"] ?? "M"))
                let caseStage = optionalText(row.text(layout.columns["案件阶段"] ?? "J"))
                let caseSummary = optionalText(row.text(layout.columns["事由"] ?? "N"))
                let caseName = synthesizeCaseName(
                    parties: parties,
                    causeOfAction: causeOfAction,
                    caseStage: caseStage,
                    caseSummary: caseSummary,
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
                    court: optionalText(row.text(layout.columns["法院"] ?? "L")),
                    registrationUnit: optionalText(row.text(layout.columns["登记单位"] ?? "B")),
                    projectContact: optionalText(row.text(layout.columns["项目联系人"] ?? "C")),
                    registrationDate: registrationDate,
                    closedDate: closedDate,
                    caseStage: caseStage,
                    causeOfAction: causeOfAction,
                    caseSummary: caseSummary,
                    lawyerContact: optionalText(row.text(layout.columns["律师及电话"] ?? "P")),
                    extraNote: optionalText(row.text("Q")),
                    isArchived: isArchived,
                    parties: parties,
                    nodes: nodes,
                    matchedExistingProjectID: nil,
                    mergesIntoEarlierBatchRow: false
                ))

                for party in parties {
                    let key = normalizedName(party.name)
                    guard !key.isEmpty, !existingNames.contains(key) else { continue }
                    if seenNewPersonNames.insert(key).inserted {
                        newPersonNames.append(party.name)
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

            var mergesIntoEarlierBatchRow = false
            if options.mode == .mergeByKey, matchedID == nil {
                if let archiveNumber = row.archiveNumber,
                   !archiveNumber.isEmpty,
                   seenArchiveNumbers.contains(archiveNumber) {
                    mergesIntoEarlierBatchRow = true
                } else if let caseNumber = row.caseNumber,
                          !caseNumber.isEmpty,
                          seenCaseNumbers.contains(caseNumber) {
                    mergesIntoEarlierBatchRow = true
                } else if row.archiveNumber == nil, row.caseNumber == nil {
                    mergesIntoEarlierBatchRow = seenNamesAndDates.contains(
                        LedgerMatchIndex.nameDateKey(row.caseName, row.registrationDate)
                    )
                }
            }
            if options.mode == .mergeByKey {
                if let archiveNumber = row.archiveNumber, !archiveNumber.isEmpty {
                    seenArchiveNumbers.insert(archiveNumber)
                }
                if let caseNumber = row.caseNumber, !caseNumber.isEmpty {
                    seenCaseNumbers.insert(caseNumber)
                }
                if row.archiveNumber == nil, row.caseNumber == nil {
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

        let newProjectCount = rows.filter {
            $0.matchedExistingProjectID == nil && !$0.mergesIntoEarlierBatchRow
        }.count
        let updatedProjectCount = rows.count - newProjectCount
        return CaseLedgerImportPlan(
            sourceFileName: fileName,
            detectedOurEntity: detected,
            rows: rows,
            warnings: warnings,
            newProjectCount: newProjectCount,
            updatedProjectCount: updatedProjectCount,
            archivedRowCount: rows.filter(\.isArchived).count,
            extractedNodeCount: rows.reduce(0) { $0 + $1.nodes.count },
            newPersonNames: newPersonNames,
            totalHiddenRowsInWorkbook: totalHiddenRowsInWorkbook,
            totalClosedRowsInWorkbook: totalClosedRowsInWorkbook,
            skippedHiddenCount: skippedHiddenCount,
            skippedClosedCount: skippedClosedCount,
            options: options
        )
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

    private static func optionalText(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func normalizedDateText(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let serial = Double(trimmed),
           serial >= 25_569, serial <= 73_050,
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
                if let caseNumber = project.caseNumber?
                    .trimmingCharacters(in: .whitespacesAndNewlines), !caseNumber.isEmpty {
                    caseNumbers[caseNumber] = project.id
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
            if let archiveNumber, !archiveNumber.isEmpty, let id = archives[archiveNumber] {
                return id
            }
            if let caseNumber, !caseNumber.isEmpty, let id = caseNumbers[caseNumber] {
                return id
            }
            if archiveNumber == nil, caseNumber == nil {
                return namesAndDates[Self.nameDateKey(caseName, registrationDate)]
            }
            return nil
        }

        mutating func record(
            id: UUID,
            archiveNumber: String?,
            caseNumber: String?,
            caseName: String,
            registrationDate: String?
        ) {
            if let archiveNumber, !archiveNumber.isEmpty {
                archives[archiveNumber] = id
            }
            if let caseNumber, !caseNumber.isEmpty {
                caseNumbers[caseNumber] = id
            }
            namesAndDates[Self.nameDateKey(caseName, registrationDate)] = id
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
        archiveNumber: String?,
        rowNumber: Int
    ) -> String {
        let opposingOrganizations = parties.filter {
            $0.side == .opposing && ($0.kind == .legalEntity || $0.kind == .otherOrganization)
        }
        let opposing = opposingOrganizations.first ?? parties.first { $0.side == .opposing }

        if let opposing {
            let partyName = shortOrganizationName(opposing.name)
            if let snippet = extractProjectSnippet(from: caseSummary) {
                return "\(partyName)·\(snippet)"
            }
            let cause = shortCauseOfAction(causeOfAction)
                ?? firstLine(caseStage).map { String($0.prefix(10)) }
                ?? "诉讼案件"
            return "\(partyName)·\(cause)"
        }

        if let summary = projectTitleFromSummary(caseSummary) {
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

    private static func projectTitleFromSummary(_ raw: String?) -> String? {
        extractProjectSnippet(from: raw)
    }

    /// 从「事由」多行文本中提取项目名，兼容 WPS/Excel 的常见字段前缀。
    private static func extractProjectSnippet(from raw: String?) -> String? {
        guard let raw else { return nil }
        let markers = [
            "涉案项目：", "涉案项目:", "工程名称：", "工程名称:",
            "项目：", "项目:",
        ]
        let lines = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")

        for line in lines {
            let trimmedLine = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedLine.isEmpty else { continue }
            for marker in markers {
                guard let range = trimmedLine.range(of: marker) else { continue }
                var snippet = String(trimmedLine[range.upperBound...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                while let last = snippet.last, "。，；,;".contains(last) {
                    snippet.removeLast()
                }
                snippet = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !snippet.isEmpty else { continue }
                snippet = shorteningVerboseProjectSuffix(snippet)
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
        }
        return nil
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
        let personNames = Dictionary(uniqueKeysWithValues: data.persons.map { ($0.id, $0.name) })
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
                    nodes: data.nodes,
                    personNames: personNames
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
                    nodes: data.nodes,
                    personNames: personNames
                )
            },
            columnWidths: columnWidths
        )
        return XlsxWriter.makeMultiSheetXLSX(sheets: [primarySheet, bankruptcySheet])
    }

    private static func exportRow(
        project: Project,
        index: Int,
        nodes: [Node],
        personNames: [UUID: String]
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

        let importantNodes = nodes
            .filter {
                $0.projectID == project.id
                    && $0.scopeSummary != syntheticNodeMarker
            }
            .sorted { ($0.start, $0.title) < ($1.start, $1.title) }
        let importantText = importantNodes.map(exportNodeLine).joined(separator: "\n")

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

        return [
            .integer(index),
            .text(project.ledgerRegistrationUnit ?? ""),
            .text(project.ledgerProjectContact ?? ""),
            registrationCell,
            .text(project.ledgerArchiveNumber ?? ""),
            .text(plaintiffs.joined(separator: "\n")),
            .text(defendants.joined(separator: "\n")),
            .text(project.isArchived ? "是" : "否"),
            closedCell,
            .text(project.ledgerCaseStage ?? ""),
            .text(importantText),
            .text(project.court ?? ""),
            .text(project.ledgerCauseOfAction ?? ""),
            .text(project.ledgerCaseSummary ?? ""),
            .text(project.caseNumber ?? ""),
            .text(project.ledgerLawyerContact ?? ""),
        ]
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

    private static func exportNodeLine(_ node: Node) -> String {
        let calendar = Calendar.current
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: node.start)
        let year = components.year ?? 0
        let month = components.month ?? 0
        let day = components.day ?? 0
        var text = "\(year)年\(month)月\(day)日"
        if node.includesTime {
            text += String(format: "%02d:%02d", components.hour ?? 0, components.minute ?? 0)
        }
        text += node.title
        if node.status == .skipped, !node.title.contains("未开") {
            text += "（未开）"
        }
        return text
    }
}
