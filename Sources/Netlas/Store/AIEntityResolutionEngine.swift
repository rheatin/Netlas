import Foundation

/// 确定性本地实体消歧、候选案件排序、既有节点策略匹配与语义重复检测引擎。
/// 全部方法为纯函数，不访问网络、磁盘或 UI，便于单测与跨文档二次合成。
enum AIEntityResolutionEngine {
    // MARK: - Input / Output Types

    struct ExtractedPartyInput: Equatable, Hashable, Sendable {
        var extractedName: String
        var role: PartyRole?
        var side: PartySide?
        var grounding: AIGroundedSpan?

        init(
            extractedName: String,
            role: PartyRole? = nil,
            side: PartySide? = nil,
            grounding: AIGroundedSpan? = nil
        ) {
            self.extractedName = extractedName
            self.role = role
            self.side = side
            self.grounding = grounding
        }
    }

    struct CaseRankingQuery: Equatable, Hashable, Sendable {
        var extractedCaseNumbers: [String]
        var extractedPartyNames: [String]
        var resolvedParties: [AIPartyResolutionItem]
        var extractedAmounts: [Double]
        var businessProjectHint: String?
        var registrationUnitHint: String?
        var courtHint: String?
        var stageHint: ProceedingStage?
        var documentTextHint: String?
        var lockedProjectID: UUID?

        init(
            extractedCaseNumbers: [String] = [],
            extractedPartyNames: [String] = [],
            resolvedParties: [AIPartyResolutionItem] = [],
            extractedAmounts: [Double] = [],
            businessProjectHint: String? = nil,
            registrationUnitHint: String? = nil,
            courtHint: String? = nil,
            stageHint: ProceedingStage? = nil,
            documentTextHint: String? = nil,
            lockedProjectID: UUID? = nil
        ) {
            self.extractedCaseNumbers = extractedCaseNumbers
            self.extractedPartyNames = extractedPartyNames
            self.resolvedParties = resolvedParties
            self.extractedAmounts = extractedAmounts
            self.businessProjectHint = businessProjectHint
            self.registrationUnitHint = registrationUnitHint
            self.courtHint = courtHint
            self.stageHint = stageHint
            self.documentTextHint = documentTextHint
            self.lockedProjectID = lockedProjectID
        }
    }

    struct CaseRankingResult: Equatable, Hashable, Sendable {
        var candidates: [AICaseMatchCandidate]
        var targetChoice: AICaseTargetChoice
        var exactCaseNumberMatched: Bool
    }

    struct NodeStrategySuggestion: Equatable, Hashable, Sendable {
        var recommendedStrategy: AINodeMutationStrategy
        var alternativeStrategies: [AINodeMutationStrategy]
    }

    // MARK: - Normalization & CJK Abbreviation Matching

    private static let genericOrgSuffixTokens: [String] = [
        "有限责任公司",
        "股份有限公司",
        "集团有限公司",
        "有限合伙企业",
        "律师事务所",
        "有限公司",
        "股份公司",
        "合伙企业",
        "集团公司",
        "总公司",
        "分公司",
        "子公司",
        "委员会",
        "合作社",
        "基金会",
        "事务所",
        "集团",
        "公司",
        "银行",
        "中心",
        "学院",
        "医院",
        "法院",
        "律所",
        "工厂",
        "厂",
        "局",
        "院",
        "所",
        "部",
        "处",
        "店",
    ]

    /// 归一化中国诉讼/仲裁案号：统一全半角括号与数字、剔除空白并忽略「第」字差异。
    static func normalizeCaseNumber(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        var output = ""
        output.reserveCapacity(trimmed.count)
        for scalar in trimmed.unicodeScalars {
            switch scalar.value {
            case 0xFF10...0xFF19:
                if let ascii = UnicodeScalar(scalar.value - 0xFF10 + 0x30) {
                    output.unicodeScalars.append(ascii)
                }
            case 0xFF21...0xFF3A:
                if let ascii = UnicodeScalar(scalar.value - 0xFF21 + 0x61) {
                    output.unicodeScalars.append(ascii)
                }
            case 0xFF41...0xFF5A:
                if let ascii = UnicodeScalar(scalar.value - 0xFF41 + 0x61) {
                    output.unicodeScalars.append(ascii)
                }
            default:
                let ch = Character(scalar)
                if ch.isWhitespace {
                    continue
                }
                switch ch {
                case "（", "[", "〔", "【", "「":
                    output.append("(")
                case "）", "]", "〕", "】", "」":
                    output.append(")")
                default:
                    output.append(ch.lowercased())
                }
            }
        }
        // 忽略「第128号」与「128号」差异
        output = output.replacingOccurrences(of: "第", with: "")
        return output
    }

    /// 提取字符串中的全部 CJK 统一表意汉字。
    static func extractHanCharacters(_ text: String) -> [Character] {
        text.filter { ch in
            guard let scalar = ch.unicodeScalars.first else { return false }
            let v = scalar.value
            return (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v)
        }
    }

    /// 剥离机构通用后缀后提取区分性核心汉字（防止「公司」「集团」误命中所有法人）。
    static func distinctiveOrgCoreHan(_ text: String) -> [Character] {
        var stripped = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var changed = true
        while changed {
            changed = false
            for suffix in genericOrgSuffixTokens {
                if stripped.hasSuffix(suffix) && stripped.count > suffix.count {
                    stripped.removeLast(suffix.count)
                    changed = true
                    break
                } else if stripped == suffix {
                    return []
                }
            }
        }
        return extractHanCharacters(stripped)
    }

    /// 判断中文简称（如「苏安」「苏安集团」）是否为目标机构全称（如「苏州工业设备安装集团有限公司」）的有序汉字子序列。
    static func isCJKAbbreviationSubsequence(short: String, full: String) -> Bool {
        let shortHan = extractHanCharacters(short)
        let fullHan = extractHanCharacters(full)
        guard shortHan.count >= 2, fullHan.count > shortHan.count else {
            return false
        }

        let coreHan = distinctiveOrgCoreHan(short)
        guard coreHan.count >= 2 else {
            return false
        }

        if isOrderedSubsequence(shortHan, in: fullHan) {
            return true
        }
        // 兼容简称末尾为「公司」而全称写「集团有限公司」或反之的情况：核心区分汉字必须有序命中全称。
        if coreHan.count < shortHan.count, isOrderedSubsequence(coreHan, in: fullHan) {
            let fullLooksLikeOrg = Person.inferredKind(forName: full) == .legalEntity
            return fullLooksLikeOrg
        }
        return false
    }

    private static func isOrderedSubsequence(_ needle: [Character], in haystack: [Character]) -> Bool {
        guard !needle.isEmpty, needle.count <= haystack.count else { return false }
        var nIdx = 0
        for ch in haystack {
            if ch == needle[nIdx] {
                nIdx += 1
                if nIdx == needle.count {
                    return true
                }
            }
        }
        return false
    }

    private static func isOrganizationPerson(_ person: Person) -> Bool {
        switch person.kind {
        case .legalEntity, .otherOrganization:
            return true
        case .natural, .lawyer, .internalContact:
            return Person.inferredKind(forName: person.name) == .legalEntity
        }
    }

    // MARK: - 1. Person & Alias Resolution

    private struct PersonMatchScore {
        var person: Person
        var score: Int
        var reason: String
        var isExactCanonicalName: Bool
        var isExistingAlias: Bool
    }

    private static func scorePersonMatch(extractedName: String, person: Person) -> PersonMatchScore? {
        guard let trimmed = extractedName.trimmedNonEmpty else { return nil }
        let queryLower = trimmed.lowercased()
        let personLower = person.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if queryLower == personLower {
            return PersonMatchScore(
                person: person,
                score: 100,
                reason: "姓名完全匹配",
                isExactCanonicalName: true,
                isExistingAlias: false
            )
        }

        if let matchedAlias = person.aliases.first(where: {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == queryLower
        }) {
            return PersonMatchScore(
                person: person,
                score: 95,
                reason: "命中已有别名「\(matchedAlias)」",
                isExactCanonicalName: false,
                isExistingAlias: true
            )
        }

        let isOrg = isOrganizationPerson(person)
        let queryCore = distinctiveOrgCoreHan(trimmed)

        if isOrg && queryCore.count >= 2 {
            if personLower.contains(queryLower) || queryLower.contains(personLower) {
                return PersonMatchScore(
                    person: person,
                    score: 82,
                    reason: "机构名称包含匹配「\(trimmed)」→「\(person.name)」",
                    isExactCanonicalName: false,
                    isExistingAlias: false
                )
            }
            if isCJKAbbreviationSubsequence(short: trimmed, full: person.name) {
                let firstMatches = extractHanCharacters(trimmed).first == extractHanCharacters(person.name).first
                let bonus = firstMatches ? 7 : 0
                return PersonMatchScore(
                    person: person,
                    score: 68 + bonus,
                    reason: "简称缩写匹配「\(trimmed)」→「\(person.name)」",
                    isExactCanonicalName: false,
                    isExistingAlias: false
                )
            }
        }

        // 别名包含/缩写匹配
        for alias in person.aliases {
            let aliasTrimmed = alias.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !aliasTrimmed.isEmpty else { continue }
            if aliasTrimmed.lowercased().contains(queryLower) && queryLower.count >= 2 {
                return PersonMatchScore(
                    person: person,
                    score: 76,
                    reason: "别名包含匹配「\(aliasTrimmed)」",
                    isExactCanonicalName: false,
                    isExistingAlias: false
                )
            }
            if isOrg && isCJKAbbreviationSubsequence(short: trimmed, full: aliasTrimmed) {
                return PersonMatchScore(
                    person: person,
                    score: 66,
                    reason: "别名简称匹配「\(trimmed)」→「\(aliasTrimmed)」",
                    isExactCanonicalName: false,
                    isExistingAlias: false
                )
            }
        }

        return nil
    }

    static func resolveParties(
        _ inputs: [ExtractedPartyInput],
        appData: AppData
    ) -> [AIPartyResolutionItem] {
        var seenNames: Set<String> = []
        var items: [AIPartyResolutionItem] = []

        for input in inputs {
            guard let trimmedName = input.extractedName.trimmedNonEmpty else { continue }
            let dedupeKey = "\(trimmedName.lowercased())|\(input.role?.rawValue ?? "")"
            guard seenNames.insert(dedupeKey).inserted else { continue }

            let matches = appData.persons
                .compactMap { scorePersonMatch(extractedName: trimmedName, person: $0) }
                .sorted { lhs, rhs in
                    if lhs.score != rhs.score { return lhs.score > rhs.score }
                    return lhs.person.name.localizedCompare(rhs.person.name) == .orderedAscending
                }

            let topCandidates = matches.prefix(5).map { match in
                AIPersonCandidate(
                    personID: match.person.id,
                    name: match.person.name,
                    kind: match.person.kind,
                    score: match.score,
                    reason: match.reason
                )
            }

            var matchedPersonID: UUID? = nil
            var rawAliasInDoc: String? = nil
            var rememberAsAlias = false

            if let top = matches.first {
                let secondScore = matches.dropFirst().first?.score ?? 0
                if top.isExactCanonicalName {
                    matchedPersonID = top.person.id
                    rawAliasInDoc = nil
                    rememberAsAlias = false
                } else if top.isExistingAlias {
                    matchedPersonID = top.person.id
                    rawAliasInDoc = trimmedName
                    rememberAsAlias = false
                } else if top.score >= 65 {
                    let hasClearLead = matches.count == 1 || (top.score - secondScore) >= 10
                    if hasClearLead {
                        matchedPersonID = top.person.id
                    }
                    let alreadySavedAlias = top.person.aliases.contains {
                        $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == trimmedName.lowercased()
                    }
                    if !alreadySavedAlias {
                        rawAliasInDoc = trimmedName
                        rememberAsAlias = true
                    }
                }
            }

            items.append(AIPartyResolutionItem(
                extractedName: trimmedName,
                rawAliasInDoc: rawAliasInDoc,
                role: input.role,
                side: input.side,
                matchedPersonID: matchedPersonID,
                candidates: topCandidates,
                rememberAsAlias: rememberAsAlias,
                grounding: input.grounding
            ))
        }

        return items
    }

    // MARK: - 2. Case Candidate Ranking & Ambiguity Gate

    static func rankCases(
        query: CaseRankingQuery,
        appData: AppData,
        auditEntries: [AuditLogEntry],
        now: Date = Date()
    ) -> CaseRankingResult {
        let personByID = Dictionary(
            appData.persons.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let recentAuditByProjectID = buildRecentAuditMap(auditEntries: auditEntries, now: now)
        let nodesByProjectID = Dictionary(grouping: appData.nodes, by: \.projectID)

        // 1. 显式锁定目标案件（拖放至具体案件行/在案件卷宗内发起识别）
        if let lockedID = query.lockedProjectID,
           let lockedProject = appData.projects.first(where: { $0.id == lockedID }) {
            let lockedCandidate = AICaseMatchCandidate(
                id: lockedProject.id,
                projectName: lockedProject.name,
                caseNumber: lockedProject.effectiveCaseNumber,
                partyRole: lockedProject.effectivePartyRole,
                score: 1000,
                matchReasons: ["已锁定拖放目标案件"],
                recentAuditHint: recentAuditByProjectID[lockedProject.id]
            )
            return CaseRankingResult(
                candidates: [lockedCandidate],
                targetChoice: .existingCase(lockedProject.id),
                exactCaseNumberMatched: false
            )
        }

        // 准备当事人解析结果
        let effectiveParties: [AIPartyResolutionItem]
        if !query.resolvedParties.isEmpty {
            effectiveParties = query.resolvedParties
        } else {
            effectiveParties = resolveParties(
                query.extractedPartyNames.map { ExtractedPartyInput(extractedName: $0) },
                appData: appData
            )
        }

        let extractedNamesAll: [String] = {
            var set: Set<String> = []
            var list: [String] = []
            for p in effectiveParties {
                if let n = p.extractedName.trimmedNonEmpty, set.insert(n.lowercased()).inserted {
                    list.append(n)
                }
            }
            for raw in query.extractedPartyNames {
                if let n = raw.trimmedNonEmpty, set.insert(n.lowercased()).inserted {
                    list.append(n)
                }
            }
            return list
        }()

        let normalizedQueryDockets: [(raw: String, normalized: String)] = query.extractedCaseNumbers.compactMap { raw in
            let norm = normalizeCaseNumber(raw)
            return norm.isEmpty ? nil : (raw.trimmingCharacters(in: .whitespacesAndNewlines), norm)
        }

        let positiveAmounts = query.extractedAmounts.filter { $0.isFinite && $0 > 0 }
        let businessHint = query.businessProjectHint.trimmedNonEmpty
        let unitHint = query.registrationUnitHint.trimmedNonEmpty
        let courtHint = query.courtHint.trimmedNonEmpty
        let docTextHint = query.documentTextHint.trimmedNonEmpty

        struct ScoredProject {
            var candidate: AICaseMatchCandidate
            var exactDocketHit: Bool
            var isClosed: Bool
        }

        var scored: [ScoredProject] = []
        scored.reserveCapacity(appData.projects.count)

        for project in appData.projects {
            var score = 0
            var reasons: [String] = []
            var exactDocketHit = false
            var matchedRole: PartyRole? = nil

            // A. 规范化案号匹配 (+120 精确 / +75 高度包含)
            if !normalizedQueryDockets.isEmpty {
                let projectDockets = project.allCaseNumbers.map { (raw: $0, normalized: normalizeCaseNumber($0)) }
                var bestDocketBonus = 0
                var bestDocketReason: String? = nil

                for qDocket in normalizedQueryDockets {
                    for pDocket in projectDockets where !pDocket.normalized.isEmpty {
                        if qDocket.normalized == pDocket.normalized {
                            bestDocketBonus = 120
                            exactDocketHit = true
                            bestDocketReason = "案号精确匹配「\(pDocket.raw)」"
                            break
                        } else if min(qDocket.normalized.count, pDocket.normalized.count) >= 8,
                                  (qDocket.normalized.contains(pDocket.normalized)
                                   || pDocket.normalized.contains(qDocket.normalized)) {
                            if bestDocketBonus < 75 {
                                bestDocketBonus = 75
                                bestDocketReason = "案号高度相似「\(pDocket.raw)」"
                            }
                        }
                    }
                    if exactDocketHit { break }
                }

                if bestDocketBonus > 0, let reason = bestDocketReason {
                    score += bestDocketBonus
                    reasons.append(reason)
                }
            }

            // B. 当事人姓名 / 别名 / 中文简称缩写匹配 (+35..+55；多方同时命中叠加奖励)
            var matchedPartyBonus = 0
            var distinctMatchedProjectPersonIDs: Set<UUID> = []
            var partyReasons: [String] = []

            for partyRef in project.parties {
                guard let person = personByID[partyRef.personId] else { continue }
                var bestForThisParty = 0
                var reasonForThisParty: String? = nil

                // 优先利用已解析的 partyItem 候选
                for item in effectiveParties {
                    let candidateHit = item.candidates.first(where: { $0.personID == person.id })
                    let directHit: PersonMatchScore?
                    if candidateHit == nil {
                        directHit = scorePersonMatch(extractedName: item.extractedName, person: person)
                    } else {
                        directHit = nil
                    }

                    let rawScore = candidateHit?.score ?? directHit?.score ?? 0
                    guard rawScore >= 65 else { continue }

                    let weight: Int
                    let reasonText: String
                    if rawScore >= 100 {
                        weight = 55
                        reasonText = "当事人完全匹配「\(person.name)」"
                    } else if rawScore >= 95 {
                        weight = 48
                        reasonText = "当事人别名匹配「\(item.extractedName)」→「\(person.name)」"
                    } else if rawScore >= 80 {
                        weight = 44
                        reasonText = "当事人名称匹配「\(item.extractedName)」→「\(person.name)」"
                    } else {
                        weight = 40
                        reasonText = "当事人简称匹配「\(item.extractedName)」→「\(person.name)」"
                    }

                    if weight > bestForThisParty {
                        bestForThisParty = weight
                        reasonForThisParty = reasonText
                        if matchedRole == nil {
                            matchedRole = partyRef.role
                        }
                    }
                }

                // 若 effectiveParties 未覆盖的原始姓名，补充检查
                if bestForThisParty == 0 {
                    for rawName in extractedNamesAll {
                        if let m = scorePersonMatch(extractedName: rawName, person: person), m.score >= 65 {
                            let weight = m.score >= 100 ? 55 : (m.score >= 95 ? 48 : 38)
                            if weight > bestForThisParty {
                                bestForThisParty = weight
                                reasonForThisParty = "当事人匹配「\(rawName)」→「\(person.name)」"
                                if matchedRole == nil {
                                    matchedRole = partyRef.role
                                }
                            }
                        }
                    }
                }

                if bestForThisParty > 0, let reasonText = reasonForThisParty {
                    distinctMatchedProjectPersonIDs.insert(person.id)
                    if matchedPartyBonus == 0 {
                        matchedPartyBonus = bestForThisParty
                        partyReasons.append(reasonText)
                    } else {
                        matchedPartyBonus += 35
                        partyReasons.append("双方当事人共同命中「\(person.name)」")
                    }
                }
            }

            // 兼容旧版 clientName 字段
            if distinctMatchedProjectPersonIDs.isEmpty,
               let legacyClient = project.clientName.trimmedNonEmpty {
                for rawName in extractedNamesAll {
                    if legacyClient.localizedCaseInsensitiveCompare(rawName) == .orderedSame {
                        matchedPartyBonus = 50
                        partyReasons.append("当事人匹配「\(legacyClient)」")
                        break
                    } else if isCJKAbbreviationSubsequence(short: rawName, full: legacyClient) {
                        matchedPartyBonus = 38
                        partyReasons.append("当事人简称匹配「\(rawName)」→「\(legacyClient)」")
                        break
                    }
                }
            }

            if matchedPartyBonus > 0 {
                score += matchedPartyBonus
                reasons.append(contentsOf: partyReasons)
            }

            // C. 金额匹配（未履行余额 / 标的额 / 待办款项节点，履行监控中案件加权）
            if !positiveAmounts.isEmpty {
                var bestAmountBonus = 0
                var bestAmountReason: String? = nil

                let claim = project.financials?.claimAmount ?? 0
                let recordedFulfilled = project.financials?.fulfilledAmount ?? 0
                let voucherFulfilled = project.fulfilledVoucherSum
                let effectiveFulfilled = max(recordedFulfilled, voucherFulfilled)
                let unfulfilled = claim > 0 ? max(0, claim - effectiveFulfilled) : 0
                let openPaymentAmounts = (nodesByProjectID[project.id] ?? [])
                    .filter { !$0.status.isTerminal }
                    .compactMap(\.amount)
                    .filter { $0.isFinite && $0 > 0 }

                for amt in positiveAmounts {
                    if unfulfilled > 0 && amountsClose(amt, unfulfilled) {
                        let bonus = project.caseStatus == .monitoring ? 35 : 30
                        if bonus > bestAmountBonus {
                            bestAmountBonus = bonus
                            let statusSuffix = project.caseStatus == .monitoring ? "（履行监控中）" : ""
                            bestAmountReason = "未履行余额匹配 ¥\(formatCurrency(unfulfilled))\(statusSuffix)"
                        }
                    } else if claim > 0 && amountsClose(amt, claim) {
                        let bonus = 28
                        if bonus > bestAmountBonus {
                            bestAmountBonus = bonus
                            bestAmountReason = "标的额匹配 ¥\(formatCurrency(claim))"
                        }
                    } else if let openNodeAmt = openPaymentAmounts.first(where: { amountsClose(amt, $0) }) {
                        let bonus = 26
                        if bonus > bestAmountBonus {
                            bestAmountBonus = bonus
                            bestAmountReason = "待办款项节点匹配 ¥\(formatCurrency(openNodeAmt))"
                        }
                    }
                }

                if bestAmountBonus > 0, let reason = bestAmountReason {
                    score += bestAmountBonus
                    reasons.append(reason)
                }
            }

            // D. 业务项目 / 登记单位 / 法院 / 审级 / 案件名匹配
            if let bpHint = businessHint,
               let projectBP = project.businessProject.trimmedNonEmpty,
               (projectBP.localizedCaseInsensitiveContains(bpHint) || bpHint.localizedCaseInsensitiveContains(projectBP)) {
                score += 20
                reasons.append("业务项目匹配「\(projectBP)」")
            }

            if let uHint = unitHint,
               let projectUnit = project.registrationUnit.trimmedNonEmpty,
               (projectUnit.localizedCaseInsensitiveContains(uHint) || uHint.localizedCaseInsensitiveContains(projectUnit)) {
                score += 20
                reasons.append("登记单位匹配「\(projectUnit)」")
            }

            if let cHint = courtHint,
               let matchedCourt = project.allCourts.first(where: {
                   $0.localizedCaseInsensitiveContains(cHint) || cHint.localizedCaseInsensitiveContains($0)
               }) {
                score += 20
                reasons.append("管辖法院匹配「\(matchedCourt)」")
            }

            if let sHint = query.stageHint,
               let currentStage = project.currentProceeding?.stage,
               currentStage == sHint,
               score > 0 {
                score += 8
                reasons.append("当前审级一致（\(currentStage.label)）")
            }

            if let docText = docTextHint,
               project.name.count >= 4,
               docText.localizedCaseInsensitiveContains(project.name) {
                score += 25
                reasons.append("文书直接提及案件名称")
            }

            // E. 近 14 天审计活跃度加权 (+8 + recentAuditHint)
            let recentHint = recentAuditByProjectID[project.id]
            if score > 0, recentHint != nil {
                score += 8
                reasons.append("近 14 天有办案审计动态")
            }

            if score > 0 {
                // 已结归档案件在非精确案号命中时略微降权，优先在办与履行监控案件
                if project.caseStatus == .closed && !exactDocketHit {
                    score = max(1, score - 5)
                }
                let candidate = AICaseMatchCandidate(
                    id: project.id,
                    projectName: project.name,
                    caseNumber: project.effectiveCaseNumber,
                    partyRole: matchedRole ?? project.effectivePartyRole,
                    score: score,
                    matchReasons: reasons,
                    recentAuditHint: recentHint
                )
                scored.append(ScoredProject(
                    candidate: candidate,
                    exactDocketHit: exactDocketHit,
                    isClosed: project.caseStatus == .closed
                ))
            }
        }

        scored.sort { lhs, rhs in
            if lhs.candidate.score != rhs.candidate.score {
                return lhs.candidate.score > rhs.candidate.score
            }
            if lhs.isClosed != rhs.isClosed {
                return !lhs.isClosed
            }
            return lhs.candidate.projectName.localizedCompare(rhs.candidate.projectName) == .orderedAscending
        }

        let topSlice = Array(scored.prefix(5))
        let topCandidates = topSlice.map(\.candidate)

        guard let top = topSlice.first else {
            return CaseRankingResult(
                candidates: [],
                targetChoice: .createNewCase,
                exactCaseNumberMatched: false
            )
        }

        let second = topSlice.dropFirst().first
        let uniqueExactDocket = top.exactDocketHit && !(second?.exactDocketHit ?? false)

        if uniqueExactDocket {
            return CaseRankingResult(
                candidates: topCandidates,
                targetChoice: .existingCase(top.candidate.id),
                exactCaseNumberMatched: true
            )
        }

        if top.candidate.score < 30 {
            return CaseRankingResult(
                candidates: topCandidates,
                targetChoice: .createNewCase,
                exactCaseNumberMatched: false
            )
        }

        let margin = top.candidate.score - (second?.candidate.score ?? 0)
        if top.candidate.score >= 85 && margin >= 30 {
            return CaseRankingResult(
                candidates: topCandidates,
                targetChoice: .existingCase(top.candidate.id),
                exactCaseNumberMatched: false
            )
        }

        return CaseRankingResult(
            candidates: topCandidates,
            targetChoice: .needsUserSelection,
            exactCaseNumberMatched: false
        )
    }

    private static func buildRecentAuditMap(
        auditEntries: [AuditLogEntry],
        now: Date
    ) -> [UUID: String] {
        let cutoff = now.addingTimeInterval(-14 * 86_400)
        var latestByProject: [UUID: AuditLogEntry] = [:]

        for entry in auditEntries where !entry.isRedacted {
            guard entry.recordedAt >= cutoff else { continue }
            for pid in entry.relatedProjectIDs {
                if let existing = latestByProject[pid] {
                    if entry.recordedAtEpochMillis > existing.recordedAtEpochMillis
                        || (entry.recordedAtEpochMillis == existing.recordedAtEpochMillis && entry.sequence > existing.sequence) {
                        latestByProject[pid] = entry
                    }
                } else {
                    latestByProject[pid] = entry
                }
            }
        }

        var result: [UUID: String] = [:]
        result.reserveCapacity(latestByProject.count)
        for (pid, entry) in latestByProject {
            result[pid] = "\(entry.summary)（\(XlsxReader.formatDateYMD(entry.recordedAt))）"
        }
        return result
    }

    // MARK: - 3. Existing Node Reschedule / Follow-Up Matcher

    private enum LegalEventBucket: String {
        case preservation
        case defense
        case evidence
        case hearing
        case mediation
        case judgment
        case appeal
        case execution
        case payment
    }

    private static let rescheduleKeywords: [String] = [
        "延期", "改期", "变更为", "变更开庭", "调整至", "顺延至", "推迟至",
        "另行安排", "重新安排", "延期开庭", "改期开庭", "时间变更", "开庭时间调整",
    ]

    private static let bucketKeywords: [(bucket: LegalEventBucket, keywords: [String])] = [
        (.hearing, ["开庭", "庭审", "质证", "听证", "谈话"]),
        (.evidence, ["举证", "证据提交", "证据交换", "提交证据"]),
        (.defense, ["答辩", "反诉"]),
        (.appeal, ["上诉", "二审"]),
        (.execution, ["执行", "强制执行", "恢复执行", "终本"]),
        (.preservation, ["保全", "续封", "查封", "冻结"]),
        (.mediation, ["调解", "和解"]),
        (.judgment, ["判决", "裁定", "宣判", "裁决"]),
        (.payment, ["付款", "收款", "回款", "分期", "尾款", "支付"]),
    ]

    private static let downstreamPredecessorMap: [LegalEventBucket: [LegalEventBucket]] = [
        .hearing: [.evidence, .defense, .preservation],
        .judgment: [.hearing, .mediation],
        .appeal: [.judgment, .hearing],
        .execution: [.judgment, .appeal, .mediation],
        .payment: [.mediation, .judgment, .execution],
    ]

    private static func classifyBucket(_ text: String) -> LegalEventBucket? {
        for entry in bucketKeywords {
            if entry.keywords.contains(where: { text.contains($0) }) {
                return entry.bucket
            }
        }
        return nil
    }

    private static func normalizedTitle(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .lowercased()
    }

    private static func sharedCJKBigramCount(_ a: String, _ b: String) -> Int {
        let charsA = extractHanCharacters(a)
        let charsB = extractHanCharacters(b)
        guard charsA.count >= 2, charsB.count >= 2 else { return 0 }
        var bigramsA: Set<String> = []
        for i in 0..<(charsA.count - 1) {
            bigramsA.insert("\(charsA[i])\(charsA[i + 1])")
        }
        var hits = 0
        var seen: Set<String> = []
        for i in 0..<(charsB.count - 1) {
            let bg = "\(charsB[i])\(charsB[i + 1])"
            if bigramsA.contains(bg), seen.insert(bg).inserted {
                hits += 1
            }
        }
        return hits
    }

    static func matchExistingNodes(
        for proposedNode: AIProposedNodeItem,
        documentText: String,
        targetProjectID: UUID,
        appData: AppData
    ) -> NodeStrategySuggestion {
        let projectNodes = appData.nodes.filter { $0.projectID == targetProjectID }
        guard !projectNodes.isEmpty else {
            return NodeStrategySuggestion(recommendedStrategy: .createNew, alternativeStrategies: [])
        }

        let openNodes = projectNodes.filter { !$0.status.isTerminal }
        let combinedSignal = "\(proposedNode.title)\n\(proposedNode.notes ?? "")\n\(documentText)"
        let hasRescheduleCue = rescheduleKeywords.contains { combinedSignal.contains($0) }
        let proposedBucket = classifyBucket(proposedNode.title)
            ?? classifyBucket(proposedNode.notes ?? "")
        let normProposedTitle = normalizedTitle(proposedNode.title)

        // 1. 尝试匹配可改期的既有未完成节点
        var bestRescheduleNode: Node? = nil
        var bestRescheduleScore = 0

        for existing in openNodes {
            let normExistingTitle = normalizedTitle(existing.title)
            let existingBucket = classifyBucket(existing.title)
            var s = 0

            if !normProposedTitle.isEmpty && normProposedTitle == normExistingTitle {
                s = 100
            } else if !normProposedTitle.isEmpty && !normExistingTitle.isEmpty,
                      (normProposedTitle.contains(normExistingTitle) || normExistingTitle.contains(normProposedTitle)) {
                s = 80
            } else if let pB = proposedBucket, let eB = existingBucket, pB == eB {
                s = 60
                if (proposedNode.title.contains("一审") && existing.title.contains("一审"))
                    || (proposedNode.title.contains("二审") && existing.title.contains("二审")) {
                    s += 12
                }
            } else if existing.kind == proposedNode.kind,
                      sharedCJKBigramCount(proposedNode.title, existing.title) >= 2 {
                s = 50
            }

            if s > bestRescheduleScore {
                bestRescheduleScore = s
                bestRescheduleNode = existing
            }
        }

        var alternatives: [AINodeMutationStrategy] = []

        if let target = bestRescheduleNode,
           (hasRescheduleCue && bestRescheduleScore >= 55) || bestRescheduleScore >= 80 {
            let rescheduleStrategy = AINodeMutationStrategy.rescheduleExisting(
                existingNodeID: target.id,
                existingTitle: target.title,
                oldEnd: target.end
            )
            alternatives.append(.createNew)
            return NodeStrategySuggestion(
                recommendedStrategy: rescheduleStrategy,
                alternativeStrategies: alternatives
            )
        }

        // 2. 尝试匹配先序节点，建立后续依赖链（.dependency）
        if let pBucket = proposedBucket,
           let predecessorBuckets = downstreamPredecessorMap[pBucket] {
            for predBucket in predecessorBuckets {
                let matchingPreds = projectNodes
                    .filter { classifyBucket($0.title) == predBucket }
                    .sorted { $0.end > $1.end }
                if let pred = matchingPreds.first {
                    let followUp = AINodeMutationStrategy.createFollowUpLinked(
                        predecessorNodeID: pred.id,
                        predecessorTitle: pred.title,
                        linkKind: .dependency
                    )
                    alternatives.append(.createNew)
                    if let target = bestRescheduleNode, bestRescheduleScore >= 50 {
                        alternatives.append(.rescheduleExisting(
                            existingNodeID: target.id,
                            existingTitle: target.title,
                            oldEnd: target.end
                        ))
                    }
                    return NodeStrategySuggestion(
                        recommendedStrategy: followUp,
                        alternativeStrategies: alternatives
                    )
                }
            }
        }

        if let target = bestRescheduleNode, bestRescheduleScore >= 50 {
            alternatives.append(.rescheduleExisting(
                existingNodeID: target.id,
                existingTitle: target.title,
                oldEnd: target.end
            ))
        }

        return NodeStrategySuggestion(
            recommendedStrategy: .createNew,
            alternativeStrategies: alternatives
        )
    }

    static func applyNodeMatching(
        to nodes: [AIProposedNodeItem],
        documentText: String,
        targetProjectID: UUID,
        appData: AppData
    ) -> [AIProposedNodeItem] {
        nodes.map { item in
            var updated = item
            let suggestion = matchExistingNodes(
                for: item,
                documentText: documentText,
                targetProjectID: targetProjectID,
                appData: appData
            )
            updated.mutationStrategy = suggestion.recommendedStrategy
            return updated
        }
    }

    // MARK: - 4. Audit & Ledger Semantic Duplicate Detector

    static func detectSemanticDuplicateWarning(
        for proposal: AIExtractionProposal,
        targetProjectID: UUID,
        appData: AppData,
        auditEntries: [AuditLogEntry],
        calendar: Calendar = .current
    ) -> String? {
        guard let project = appData.projects.first(where: { $0.id == targetProjectID }) else {
            return nil
        }

        var warnings: [String] = []
        var seenWarnings: Set<String> = []
        func appendWarning(_ text: String) {
            if seenWarnings.insert(text).inserted {
                warnings.append(text)
            }
        }

        // 1. 既有财务票据去重检查（相同票据号 或 相同金额+相同开票日）
        for proposedVoucher in proposal.proposedVouchers where proposedVoucher.isSelected {
            if let num = proposedVoucher.voucherNumber.trimmedNonEmpty {
                let normNum = num.lowercased()
                if project.vouchers.contains(where: {
                    $0.voucherNumber.trimmedNonEmpty?.lowercased() == normNum
                }) {
                    appendWarning("该案件已存在相同票据号「\(num)」的财务凭证，请核对是否重复登记")
                }
            }
            if let issueDate = proposedVoucher.issueDate {
                if project.vouchers.contains(where: { existing in
                    guard let existingDate = existing.issueDate else { return false }
                    return calendar.isDate(existingDate, inSameDayAs: issueDate)
                        && abs(existing.amount - proposedVoucher.amount) < 0.01
                }) {
                    let ymd = XlsxReader.formatDateYMD(issueDate)
                    appendWarning("该案件在 \(ymd) 已登记相同金额 ¥\(formatCurrency(proposedVoucher.amount)) 的财务凭证，请确认非重复录入")
                }
            }
        }

        // 2. 既有节点同标题+同截止日重复检查（排除显式改期策略）
        let projectNodes = appData.nodes.filter { $0.projectID == targetProjectID }
        for proposedNode in proposal.proposedNodes where proposedNode.isSelected {
            if case .rescheduleExisting = proposedNode.mutationStrategy {
                continue
            }
            guard let dates = proposedNode.resolvedDates(calendar: calendar) else { continue }
            let normProposed = normalizedTitle(proposedNode.title)
            guard !normProposed.isEmpty else { continue }

            if let dup = projectNodes.first(where: { existing in
                let normExisting = normalizedTitle(existing.title)
                let titleSimilar = normExisting == normProposed
                    || (min(normExisting.count, normProposed.count) >= 3
                        && (normExisting.contains(normProposed) || normProposed.contains(normExisting)))
                return titleSimilar && calendar.isDate(existing.end, inSameDayAs: dates.end)
            }) {
                let ymd = XlsxReader.formatDateYMD(dup.end)
                appendWarning("该案件在 \(ymd) 已有同名节点「\(dup.title)」，建议改为调整原节点或取消勾选")
            }
        }

        // 3. 近期审计日志语义重复检查
        let recentEntries = auditEntries
            .filter { !$0.isRedacted && $0.relatedProjectIDs.contains(targetProjectID) }
            .sorted { lhs, rhs in
                if lhs.recordedAtEpochMillis != rhs.recordedAtEpochMillis {
                    return lhs.recordedAtEpochMillis > rhs.recordedAtEpochMillis
                }
                return lhs.sequence > rhs.sequence
            }
            .prefix(15)

        let proposedVoucherNumbers = Set(
            proposal.proposedVouchers
                .filter(\.isSelected)
                .compactMap { $0.voucherNumber.trimmedNonEmpty?.lowercased() }
        )
        let sourceTitleClean = proposal.sourceDisplayTitle.trimmedNonEmpty

        for entry in recentEntries {
            let entryCorpus = [
                entry.summary,
                entry.detailNote ?? "",
                entry.changes.map(\.entityTitleSnapshot).joined(separator: " "),
                entry.changes.flatMap(\.fieldChanges).compactMap(\.newValue).joined(separator: " "),
            ].joined(separator: " ")

            if let matchedNum = proposedVoucherNumbers.first(where: { entryCorpus.lowercased().contains($0) }) {
                let ymd = XlsxReader.formatDateYMD(entry.recordedAt)
                appendWarning("近期审计日志（\(ymd)）已记录票据「\(matchedNum)」入库，请确认非重复提交")
                break
            }
            if entry.source == .aiDocumentIngest,
               let sourceTitleClean,
               sourceTitleClean.count >= 4,
               entryCorpus.contains(sourceTitleClean) {
                let ymd = XlsxReader.formatDateYMD(entry.recordedAt)
                appendWarning("近期审计日志（\(ymd)）已含同名文书「\(sourceTitleClean)」的 AI 入库记录")
                break
            }
        }

        return warnings.isEmpty ? nil : warnings.joined(separator: "；")
    }

    // MARK: - Formatting & Numeric Helpers

    static func amountsClose(_ lhs: Double, _ rhs: Double) -> Bool {
        guard lhs.isFinite, rhs.isFinite, lhs > 0, rhs > 0 else { return false }
        let tolerance = max(1.0, max(lhs, rhs) * 0.02)
        return abs(lhs - rhs) <= tolerance
    }

    static func formatCurrency(_ amount: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = (amount.rounded() == amount) ? 0 : 2
        formatter.minimumFractionDigits = 0
        return formatter.string(from: NSNumber(value: amount)) ?? String(format: "%.2f", amount)
    }
}
