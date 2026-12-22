import Foundation

/// 本地脱敏实体类别。
enum PIICategory: String, Codable, CaseIterable, Hashable, Sendable {
    case residentID
    case unifiedSocialCreditCode
    case bankAccount
    case phone
    case email
    case customTerm

    var placeholderPrefix: String {
        switch self {
        case .residentID: return "身份证"
        case .unifiedSocialCreditCode: return "信用代码"
        case .bankAccount: return "银行账号"
        case .phone: return "电话"
        case .email: return "邮箱"
        case .customTerm: return "敏感词"
        }
    }
}

/// 可逆 PII 占位符映射表（跨批次复用同一占位符，支持纯文本与完整提案回填）。
struct PIIRedactionMap: Codable, Equatable, Hashable, Sendable {
    private(set) var placeholderToOriginal: [String: String]
    private(set) var originalToPlaceholder: [String: String]
    private(set) var counters: [PIICategory: Int]

    init(
        placeholderToOriginal: [String: String] = [:],
        originalToPlaceholder: [String: String] = [:],
        counters: [PIICategory: Int] = [:]
    ) {
        self.placeholderToOriginal = placeholderToOriginal
        self.originalToPlaceholder = originalToPlaceholder
        self.counters = counters
    }

    var placeholderCount: Int { placeholderToOriginal.count }
    var isEmpty: Bool { placeholderToOriginal.isEmpty }

    /// 为原始敏感串分配或复用确定性占位符（如 `[电话_1]`）。
    mutating func placeholder(for original: String, category: PIICategory) -> String {
        if let existing = originalToPlaceholder[original] {
            return existing
        }
        let nextIndex = (counters[category] ?? 0) + 1
        counters[category] = nextIndex
        let token = "[\(category.placeholderPrefix)_\(nextIndex)]"
        originalToPlaceholder[original] = token
        placeholderToOriginal[token] = original
        return token
    }

    /// 单遍正则回填所有占位符，避免原始值意外包含其他占位符时发生二次展开。
    func rehydrate(_ text: String) -> String {
        guard !placeholderToOriginal.isEmpty, text.contains("[") else {
            return text
        }
        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        let matches = Self.placeholderRegex.matches(in: text, range: fullRange)
        guard !matches.isEmpty else { return text }

        var output = ""
        output.reserveCapacity(text.count)
        var cursor = 0
        for match in matches {
            if match.range.location > cursor {
                output += nsText.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            }
            let token = nsText.substring(with: match.range)
            if let original = placeholderToOriginal[token] {
                output += original
            } else {
                output += token
            }
            cursor = match.range.location + match.range.length
        }
        if cursor < nsText.length {
            output += nsText.substring(with: NSRange(location: cursor, length: nsText.length - cursor))
        }
        return output
    }

    func rehydrateOptional(_ text: String?) -> String? {
        text.map { rehydrate($0) }
    }

    private func rehydrateSpan(_ span: AIGroundedSpan?) -> AIGroundedSpan? {
        guard var copy = span else { return nil }
        copy.pageOrRegionRef = rehydrateOptional(copy.pageOrRegionRef)
        copy.quote = rehydrateOptional(copy.quote)
        return copy
    }

    /// 递归回填整份 AI 抽取提案中的所有文本字段。
    func rehydrateProposal(_ proposal: AIExtractionProposal) -> AIExtractionProposal {
        guard !placeholderToOriginal.isEmpty else { return proposal }
        var copy = proposal
        copy.sourceDisplayTitle = rehydrate(copy.sourceDisplayTitle)
        copy.duplicateAuditWarning = rehydrateOptional(copy.duplicateAuditWarning)

        copy.intentOptions = copy.intentOptions.map { option in
            var item = option
            item.title = rehydrate(item.title)
            item.subtitle = rehydrate(item.subtitle)
            return item
        }

        copy.caseCandidates = copy.caseCandidates.map { candidate in
            var item = candidate
            item.projectName = rehydrate(item.projectName)
            item.caseNumber = rehydrateOptional(item.caseNumber)
            item.matchReasons = item.matchReasons.map { rehydrate($0) }
            item.recentAuditHint = rehydrateOptional(item.recentAuditHint)
            return item
        }

        if var project = copy.proposedProject {
            project.name = rehydrate(project.name)
            project.caseNumber = rehydrateOptional(project.caseNumber)
            project.court = rehydrateOptional(project.court)
            project.causeOfAction = rehydrateOptional(project.causeOfAction)
            project.caseSummary = rehydrateOptional(project.caseSummary)
            project.businessProject = rehydrateOptional(project.businessProject)
            project.registrationUnit = rehydrateOptional(project.registrationUnit)
            project.riskHighlights = project.riskHighlights.map { rehydrate($0) }
            project.extraNote = rehydrateOptional(project.extraNote)
            project.grounding = rehydrateSpan(project.grounding)
            copy.proposedProject = project
        }

        if var proceeding = copy.proposedProceeding {
            proceeding.caseNumber = rehydrateOptional(proceeding.caseNumber)
            proceeding.court = rehydrateOptional(proceeding.court)
            proceeding.note = rehydrateOptional(proceeding.note)
            copy.proposedProceeding = proceeding
        }

        copy.parties = copy.parties.map { party in
            var item = party
            item.extractedName = rehydrate(item.extractedName)
            item.rawAliasInDoc = rehydrateOptional(item.rawAliasInDoc)
            item.candidates = item.candidates.map { candidate in
                var cand = candidate
                cand.name = rehydrate(cand.name)
                cand.reason = rehydrate(cand.reason)
                return cand
            }
            item.grounding = rehydrateSpan(item.grounding)
            return item
        }

        copy.proposedNodes = copy.proposedNodes.map { node in
            var item = node
            item.title = rehydrate(item.title)
            item.scopeSummary = rehydrateOptional(item.scopeSummary)
            item.notes = rehydrateOptional(item.notes)
            item.checklistTitles = item.checklistTitles.map { rehydrate($0) }
            item.reminders = item.reminders.map { rule in
                var r = rule
                r.message = rehydrate(r.message)
                return r
            }
            switch item.mutationStrategy {
            case .createNew:
                break
            case .rescheduleExisting(let existingID, let existingTitle, let oldEnd):
                item.mutationStrategy = .rescheduleExisting(
                    existingNodeID: existingID,
                    existingTitle: rehydrate(existingTitle),
                    oldEnd: oldEnd
                )
            case .createFollowUpLinked(let predID, let predTitle, let linkKind):
                item.mutationStrategy = .createFollowUpLinked(
                    predecessorNodeID: predID,
                    predecessorTitle: rehydrate(predTitle),
                    linkKind: linkKind
                )
            }
            if var spec = item.statutorySpec {
                spec.triggerEvent = rehydrate(spec.triggerEvent)
                spec.statutoryBasis = rehydrateOptional(spec.statutoryBasis)
                item.statutorySpec = spec
            }
            item.dateAnchorCandidates = item.dateAnchorCandidates.map { anchor in
                var a = anchor
                a.label = rehydrate(a.label)
                a.sourceDocumentName = rehydrate(a.sourceDocumentName)
                return a
            }
            item.fuzzyTimeExpression = rehydrateOptional(item.fuzzyTimeExpression)
            item.grounding = rehydrateSpan(item.grounding)
            return item
        }

        copy.proposedLinks = copy.proposedLinks.map { link in
            var item = link
            item.note = rehydrate(item.note)
            return item
        }

        copy.proposedVouchers = copy.proposedVouchers.map { voucher in
            var item = voucher
            item.voucherNumber = rehydrateOptional(item.voucherNumber)
            item.counterpartyName = rehydrateOptional(item.counterpartyName)
            item.note = rehydrateOptional(item.note)
            item.grounding = rehydrateSpan(item.grounding)
            return item
        }

        copy.fieldConflicts = copy.fieldConflicts.map { conflict in
            var item = conflict
            item.fieldTitle = rehydrate(item.fieldTitle)
            item.reason = rehydrate(item.reason)
            item.options = item.options.map { option in
                var opt = option
                opt.label = rehydrate(opt.label)
                opt.sourceDescription = rehydrate(opt.sourceDescription)
                return opt
            }
            return item
        }

        if var draft = copy.noticeDraft {
            draft.title = rehydrate(draft.title)
            draft.recipientSuggestion = rehydrateOptional(draft.recipientSuggestion)
            draft.body = rehydrate(draft.body)
            draft.grounding = rehydrateSpan(draft.grounding)
            copy.noticeDraft = draft
        }

        return copy
    }

    private static let placeholderRegex: NSRegularExpression = {
        try! NSRegularExpression(
            pattern: #"\[(?:身份证|信用代码|银行账号|电话|邮箱|敏感词)_\d+\]"#
        )
    }()
}

/// 可逆本地敏感信息脱敏器：保护中国居民身份证、统一社会信用代码、银行账号、电话与邮箱，同时无损保留案号、日期与金额。
struct PIIRedactor: Sendable {
    let knownSensitiveTerms: [String]

    init(knownSensitiveTerms: [String] = []) {
        var seen: Set<String> = []
        var cleaned: [String] = []
        for raw in knownSensitiveTerms {
            guard let term = raw.trimmedNonEmpty,
                  !term.contains("["), !term.contains("]"),
                  seen.insert(term).inserted else {
                continue
            }
            cleaned.append(term)
        }
        self.knownSensitiveTerms = cleaned.sorted { $0.count > $1.count }
    }

    func redact(_ text: String) -> (redactedText: String, map: PIIRedactionMap) {
        var map = PIIRedactionMap()
        let result = redact(text, into: &map)
        return (result, map)
    }

    func redactBatch(_ texts: [String]) -> (redactedTexts: [String], map: PIIRedactionMap) {
        var map = PIIRedactionMap()
        let redacted = texts.map { redact($0, into: &map) }
        return (redacted, map)
    }

    func redact(_ text: String, into map: inout PIIRedactionMap) -> String {
        guard !text.isEmpty else { return text }

        var current = text
        current = applyRegex(Self.residentIDRegex, category: .residentID, to: current, map: &map)
        current = applyRegex(
            Self.usccRegex,
            category: .unifiedSocialCreditCode,
            to: current,
            map: &map,
            predicate: Self.isLikelyUSCC
        )
        current = applyRegex(Self.contiguousBankAccountRegex, category: .bankAccount, to: current, map: &map)
        current = applyRegex(
            Self.groupedBankAccountRegex,
            category: .bankAccount,
            to: current,
            map: &map,
            predicate: Self.isLikelyGroupedBankAccount
        )
        current = applyRegex(Self.emailRegex, category: .email, to: current, map: &map)
        current = applyRegex(
            Self.mobilePhoneRegex,
            category: .phone,
            to: current,
            map: &map,
            predicate: Self.isSafePhoneMatch
        )
        current = applyRegex(
            Self.landlinePhoneRegex,
            category: .phone,
            to: current,
            map: &map,
            predicate: Self.isSafePhoneMatch
        )

        if !knownSensitiveTerms.isEmpty {
            current = applyKnownSensitiveTerms(to: current, map: &map)
        }
        return current
    }

    // MARK: - Replacement Engine

    private func applyRegex(
        _ regex: NSRegularExpression,
        category: PIICategory,
        to text: String,
        map: inout PIIRedactionMap,
        predicate: ((String, NSRange, NSString) -> Bool)? = nil
    ) -> String {
        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        let matches = regex.matches(in: text, range: fullRange)
        guard !matches.isEmpty else { return text }

        let protectedRanges = Self.protectedLegalAndFinancialRanges(in: text, fullRange: fullRange)

        var output = ""
        output.reserveCapacity(text.count)
        var cursor = 0
        var didReplace = false

        for match in matches {
            let range = match.range
            guard range.location >= cursor else { continue }
            let matchedText = nsText.substring(with: range)

            let overlapsProtected = protectedRanges.contains { NSIntersectionRange($0, range).length > 0 }
            let allowed = !overlapsProtected && (predicate?(matchedText, range, nsText) ?? true)

            if range.location > cursor {
                output += nsText.substring(with: NSRange(location: cursor, length: range.location - cursor))
            }
            if allowed {
                output += map.placeholder(for: matchedText, category: category)
                didReplace = true
            } else {
                output += matchedText
            }
            cursor = range.location + range.length
        }

        guard didReplace else { return text }
        if cursor < nsText.length {
            output += nsText.substring(with: NSRange(location: cursor, length: nsText.length - cursor))
        }
        return output
    }

    private func applyKnownSensitiveTerms(to text: String, map: inout PIIRedactionMap) -> String {
        var current = text
        for term in knownSensitiveTerms {
            guard current.contains(term) else { continue }
            let escaped = NSRegularExpression.escapedPattern(for: term)
            guard let regex = try? NSRegularExpression(pattern: escaped) else { continue }
            current = applyRegex(regex, category: .customTerm, to: current, map: &map)
        }
        return current
    }

    // MARK: - Protected Legal & Financial Spans

    private static func protectedLegalAndFinancialRanges(
        in text: String,
        fullRange: NSRange
    ) -> [NSRange] {
        var ranges: [NSRange] = []
        for regex in [existingPlaceholderRegex, caseNumberRegex, isoOrChineseDateRegex, currencyAmountRegex] {
            for match in regex.matches(in: text, range: fullRange) {
                ranges.append(match.range)
            }
        }
        return ranges
    }

    // MARK: - Predicates

    private static let usccKnownPrefixes: Set<String> = [
        "91", "92", "93", "51", "52", "53", "59", "11", "12", "13", "19", "Y1",
    ]

    private static func isLikelyUSCC(_ matched: String, _ range: NSRange, _ source: NSString) -> Bool {
        let prefix2 = String(matched.prefix(2))
        if usccKnownPrefixes.contains(prefix2) {
            return true
        }
        return matched.unicodeScalars.contains { scalar in
            scalar.value >= 0x41 && scalar.value <= 0x5A
        }
    }

    private static func isLikelyGroupedBankAccount(_ matched: String, _ range: NSRange, _ source: NSString) -> Bool {
        let hasSpace = matched.contains(" ")
        let hasHyphen = matched.contains("-")
        if hasSpace && hasHyphen {
            return false
        }
        let digitCount = matched.filter(\.isNumber).count
        return (16...22).contains(digitCount)
    }

    private static func isSafePhoneMatch(_ matched: String, _ range: NSRange, _ source: NSString) -> Bool {
        if range.location > 0 {
            let prev = source.substring(with: NSRange(location: range.location - 1, length: 1))
            if prev == "¥" || prev == "￥" || prev == "$" {
                return false
            }
        }
        let end = range.location + range.length
        if end < source.length {
            let next = source.substring(with: NSRange(location: end, length: 1))
            if next == "." || next == "元" || next == "万" || next == "%" {
                return false
            }
        }
        return true
    }

    // MARK: - Compiled Regex Patterns

    private static let existingPlaceholderRegex = try! NSRegularExpression(
        pattern: #"\[(?:身份证|信用代码|银行账号|电话|邮箱|敏感词)_\d+\]"#
    )

    private static let caseNumberRegex = try! NSRegularExpression(
        pattern: #"[（(\[〔【]\s*(?:19|20)\d{2}\s*[）)\]〕】]\s*[\u4e00-\u9fff]{1,6}\d{0,4}[\u4e00-\u9fff]{1,8}第?\d{1,8}号"#
    )

    private static let isoOrChineseDateRegex = try! NSRegularExpression(
        pattern: #"(?:19|20)\d{2}(?:[-/.]\d{1,2}[-/.]\d{1,2}|年\d{1,2}月\d{1,2}日)"#
    )

    private static let currencyAmountRegex = try! NSRegularExpression(
        pattern: #"(?:[¥￥]|人民币\s*)\d[\d,]*(?:\.\d{1,2})?(?:万?元)?"#
    )

    private static let residentIDRegex = try! NSRegularExpression(
        pattern: #"(?<![0-9A-Za-z])[1-8]\d{5}(?:19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])\d{3}[0-9Xx](?![0-9A-Za-z])"#
    )

    private static let usccRegex = try! NSRegularExpression(
        pattern: #"(?<![0-9A-Za-z])[0-9A-HJ-NPQRTUWXY]{2}\d{6}[0-9A-HJ-NPQRTUWXY]{10}(?![0-9A-Za-z])"#
    )

    private static let contiguousBankAccountRegex = try! NSRegularExpression(
        pattern: #"(?<![0-9A-Za-z])\d{16,22}(?![0-9A-Za-z])"#
    )

    private static let groupedBankAccountRegex = try! NSRegularExpression(
        pattern: #"(?<![0-9A-Za-z])\d{4}(?:[ -]\d{4}){3}(?:[ -]\d{1,6})?(?![0-9A-Za-z])"#
    )

    private static let emailRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9._%+-])[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}(?![A-Za-z0-9._%+-])"#
    )

    private static let mobilePhoneRegex = try! NSRegularExpression(
        pattern: #"(?<![0-9A-Za-z])(?:\+?86[-\s]?)?1[3-9]\d(?:[-\s]?\d{4}){2}(?![0-9A-Za-z])"#
    )

    private static let landlinePhoneRegex = try! NSRegularExpression(
        pattern: #"(?<![0-9A-Za-z])0(?:10|2\d|[3-9]\d{2})[-\s]\d{7,8}(?:-\d{1,4})?(?![0-9A-Za-z])"#
    )
}
