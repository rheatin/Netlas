import Foundation

/// 数据文件根结构。`schemaVersion` 用于跨版本边界迁移。
struct AppData: Codable, Equatable, Sendable {
    var schemaVersion: Int
    var projects: [Project]
    var nodes: [Node]
    var links: [NodeLink]
    var triggeredAlerts: [TriggeredAlert]
    /// 当前行业模板；仅影响词汇、提醒模板与新建流程，不改动既有数据。
    var workspaceTemplate: WorkspaceTemplate
    /// 最近使用的自定义标识颜色（"#RRGGBB"，最近优先，最多 6 个）。
    /// 旧数据无此字段，解码为空数组。
    var recentCustomColors: [String]
    /// 全局人员库（v3 起）。v2 及更旧数据无此字段，解码时由项目旧当事人字段迁移生成。
    var persons: [Person]
    /// 人员之间的关系（v3 起）。
    var personRelations: [PersonRelation]
    /// 用户保存的聚焦案件组（v3 扩展字段，旧数据为空）。
    var savedCaseGroups: [SavedCaseGroup]
    /// 已通过 AI 智能识别入库的文书指纹索引（v4 扩展字段，旧数据为空）。
    var ingestedDocuments: [IngestedDocumentRecord]

    static let currentSchemaVersion = 4

    /// 全新空工作区（首次启动不自动灌入示范数据）。
    static func empty(template: WorkspaceTemplate = .general) -> AppData {
        AppData(
            schemaVersion: currentSchemaVersion,
            projects: [],
            nodes: [],
            links: [],
            triggeredAlerts: [],
            workspaceTemplate: template
        )
    }

    init(
        schemaVersion: Int = currentSchemaVersion,
        projects: [Project],
        nodes: [Node],
        links: [NodeLink] = [],
        triggeredAlerts: [TriggeredAlert] = [],
        workspaceTemplate: WorkspaceTemplate = .legal,
        recentCustomColors: [String] = [],
        persons: [Person] = [],
        personRelations: [PersonRelation] = [],
        savedCaseGroups: [SavedCaseGroup] = [],
        ingestedDocuments: [IngestedDocumentRecord] = []
    ) {
        self.schemaVersion = schemaVersion
        self.projects = projects
        self.nodes = nodes
        self.links = links
        self.triggeredAlerts = triggeredAlerts
        self.workspaceTemplate = workspaceTemplate
        self.recentCustomColors = recentCustomColors
        self.persons = persons
        self.personRelations = personRelations
        self.savedCaseGroups = savedCaseGroups
        self.ingestedDocuments = ingestedDocuments
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, projects, nodes, links, triggeredAlerts, workspaceTemplate, recentCustomColors, persons, personRelations, savedCaseGroups, ingestedDocuments
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        self.projects = try container.decode([Project].self, forKey: .projects)
        self.nodes = try container.decode([Node].self, forKey: .nodes)
        self.links = try container.decodeIfPresent([NodeLink].self, forKey: .links) ?? []
        self.triggeredAlerts = try container.decodeIfPresent([TriggeredAlert].self, forKey: .triggeredAlerts) ?? []
        self.workspaceTemplate = container.decodeEnumOrDefault(
            WorkspaceTemplate.self,
            forKey: .workspaceTemplate,
            default: .general
        )
        self.recentCustomColors = try container.decodeIfPresent([String].self, forKey: .recentCustomColors) ?? []
        self.savedCaseGroups = try container.decodeIfPresent([SavedCaseGroup].self, forKey: .savedCaseGroups) ?? []
        self.ingestedDocuments = try container.decodeIfPresent([IngestedDocumentRecord].self, forKey: .ingestedDocuments) ?? []
        self.personRelations = try container.decodeIfPresent([PersonRelation].self, forKey: .personRelations) ?? []
        if let decodedPersons = try container.decodeIfPresent([Person].self, forKey: .persons) {
            self.persons = decodedPersons
            // 已有当事人引用的项目，旧单当事人字段一律作废，防止双写漂移。
            for index in self.projects.indices where !self.projects[index].parties.isEmpty {
                self.projects[index].clientName = nil
                self.projects[index].partyRole = nil
                self.projects[index].partySide = nil
            }
        } else {
            // v2 及更旧：把项目旧当事人字段迁移为 Person + 引用。
            self.persons = []
            self.migrateLegacyParties()
        }
    }

    /// v2 → v3 当事人迁移：每个项目的旧 clientName 各生成一个 Person 与一条引用
    /// （地位/归属随引用带过去），**不按姓名合并**——同名可能是不同人。
    /// 类型按名称机构后缀推断（公司/集团等→法人，其余→自然人），用户可在人员库修改。
    mutating func migrateLegacyParties() {
        for index in projects.indices {
            if !projects[index].parties.isEmpty {
                projects[index].clientName = nil
                projects[index].partyRole = nil
                projects[index].partySide = nil
                continue
            }
            guard let rawName = projects[index].clientName?
                .trimmingCharacters(in: .whitespacesAndNewlines), !rawName.isEmpty else { continue }
            let person = Person(name: rawName, kind: Person.inferredKind(forName: rawName))
            persons.append(person)
            projects[index].parties = [
                PartyReference(personId: person.id, role: projects[index].partyRole, side: projects[index].partySide)
            ]
            projects[index].clientName = nil
            projects[index].partyRole = nil
            projects[index].partySide = nil
        }
    }

    /// v3 → v4 案件模型升级迁移：将 `customFields["ledger.*"]` 与顶层 `court`/`caseNumber`/`isArchived`
    /// 提升为 v4 一等字段，合成多审级 `[CaseProceeding]`，解析联系人/律师为 `Person` + `Project.handlers`，
    /// 并清理已提升的遗留 `ledger.*` 键。幂等可重复调用。
    mutating func migrateV3ToV4() {
        func personKey(name: String, kind: PersonKind) -> String {
            "\(name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())|\(kind.rawValue)"
        }

        func nonEmptyLines(_ raw: String?) -> [String] {
            guard let raw else { return [] }
            return raw
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .components(separatedBy: "\n")
                .compactMap { line -> String? in
                    guard let trimmed = line.trimmedNonEmpty,
                          trimmed != "/", trimmed != "-" else { return nil }
                    return trimmed
                }
        }

        var handlerPersonIndex: [String: Int] = [:]
        handlerPersonIndex.reserveCapacity(persons.count)
        for (idx, person) in persons.enumerated() {
            let key = personKey(name: person.name, kind: person.kind)
            if handlerPersonIndex[key] == nil {
                handlerPersonIndex[key] = idx
            }
        }

        func ensureHandlerPerson(_ parsed: CaseModelParsing.ParsedContact, kind: PersonKind) -> UUID {
            let key = personKey(name: parsed.name, kind: kind)
            if let existingIdx = handlerPersonIndex[key] {
                if persons[existingIdx].phone.trimmedNonEmpty == nil, let phone = parsed.phone {
                    persons[existingIdx].phone = phone
                }
                if persons[existingIdx].lawFirm.trimmedNonEmpty == nil, let firm = parsed.lawFirm {
                    persons[existingIdx].lawFirm = firm
                }
                return persons[existingIdx].id
            }
            let newPerson = Person(
                name: parsed.name,
                kind: kind,
                phone: parsed.phone,
                lawFirm: parsed.lawFirm
            )
            handlerPersonIndex[key] = persons.count
            persons.append(newPerson)
            return newPerson.id
        }

        for index in projects.indices {
            var project = projects[index]
            let fields = project.customFields

            let rawArchive = fields?[Project.ledgerKeyArchiveNumber].trimmedNonEmpty
            let rawRegUnit = fields?[Project.ledgerKeyRegistrationUnit].trimmedNonEmpty
            let rawRegDate = fields?[Project.ledgerKeyRegistrationDate].trimmedNonEmpty
            let rawClosedDate = fields?[Project.ledgerKeyClosedDate].trimmedNonEmpty
            let rawStage = fields?[Project.ledgerKeyCaseStage].trimmedNonEmpty
            let rawCause = fields?[Project.ledgerKeyCauseOfAction].trimmedNonEmpty
            let rawSummary = fields?[Project.ledgerKeyCaseSummary].trimmedNonEmpty
            let rawExtraNote = fields?[Project.ledgerKeyExtraNote].trimmedNonEmpty
            let rawProjectContact = fields?[Project.ledgerKeyProjectContact].trimmedNonEmpty
            let rawLawyerContact = fields?[Project.ledgerKeyLawyerContact].trimmedNonEmpty

            if project.archiveNumber.trimmedNonEmpty == nil, let rawArchive {
                project.archiveNumber = rawArchive
            }
            if project.causeOfAction.trimmedNonEmpty == nil, let rawCause {
                project.causeOfAction = rawCause
            }
            if project.caseSummary.trimmedNonEmpty == nil, let rawSummary {
                project.caseSummary = rawSummary
            }
            if project.extraNote.trimmedNonEmpty == nil, let rawExtraNote {
                project.extraNote = rawExtraNote
            }
            if project.businessProject.trimmedNonEmpty == nil {
                project.businessProject = CaseLedgerCodec.extractBusinessProject(
                    from: project.caseSummary ?? rawSummary
                )
            }
            if project.registrationUnit.trimmedNonEmpty == nil, let rawRegUnit {
                let parsedUnit = CaseModelParsing.parseRegistrationUnit(rawRegUnit)
                project.registrationUnit = parsedUnit.unit
                project.registrationUnitClosed = parsedUnit.isClosed
            }
            if project.registrationDate == nil, let rawRegDate {
                project.registrationDate = CaseModelParsing.parseLeadingDate(from: rawRegDate).date
            }

            if project.isArchived {
                project.caseStatus = .closed
            } else if let stageText = rawStage ?? project.effectiveStageLabel,
                      stageText.contains("履行中") {
                project.caseStatus = .monitoring
            }

            if project.proceedings.isEmpty {
                let stageLines = nonEmptyLines(rawStage)
                let caseNumberLines = nonEmptyLines(project.caseNumber)
                let courtLines = nonEmptyLines(project.court)
                let count = max(
                    stageLines.count,
                    caseNumberLines.count,
                    courtLines.count,
                    rawClosedDate != nil ? 1 : 0
                )
                if count > 0 {
                    var synthesized: [CaseProceeding] = []
                    synthesized.reserveCapacity(count)
                    for i in 0..<count {
                        let stage: ProceedingStage
                        if i < stageLines.count {
                            stage = ProceedingStage.infer(from: stageLines[i])
                        } else if i < caseNumberLines.count {
                            stage = ProceedingStage.infer(from: caseNumberLines[i])
                        } else if let lastStage = stageLines.last {
                            stage = ProceedingStage.infer(from: lastStage)
                        } else {
                            stage = .firstInstance
                        }

                        let cn: String?
                        if caseNumberLines.count == 1 && count > 1 {
                            cn = (i == count - 1) ? caseNumberLines[0] : nil
                        } else {
                            cn = i < caseNumberLines.count ? caseNumberLines[i] : nil
                        }

                        let ct: String?
                        if courtLines.count == 1 && count > 1 {
                            ct = (i == count - 1) ? courtLines[0] : nil
                        } else {
                            ct = i < courtLines.count ? courtLines[i] : nil
                        }

                        var closedDate: Date? = nil
                        var closureMethod: ClosureMethod? = nil
                        var note: String? = nil
                        if i == count - 1, let rawClosedDate {
                            let parsedClose = CaseModelParsing.parseLeadingDate(from: rawClosedDate)
                            closedDate = parsedClose.date
                            closureMethod = ClosureMethod.infer(from: rawClosedDate)
                            note = parsedClose.isPlainDate ? nil : rawClosedDate
                        }

                        synthesized.append(CaseProceeding(
                            stage: stage,
                            caseNumber: cn,
                            court: ct,
                            closedDate: closedDate,
                            closureMethod: closureMethod,
                            note: note
                        ))
                    }
                    project.proceedings = synthesized
                    project.currentProceedingID = synthesized.last?.id
                }
            } else if project.currentProceedingID == nil {
                project.currentProceedingID = project.proceedings.last?.id
            }

            // 解析项目联系人与代理律师（跳过 "/" 占位符），按 (name, kind) 去重落入全局 Person 与 project.handlers。
            struct HandlerPair: Hashable {
                let personId: UUID
                let role: CaseHandlerRole
            }
            var seenHandlers = Set(project.handlers.map { HandlerPair(personId: $0.personId, role: $0.role) })

            for parsed in CaseModelParsing.parseContacts(raw: rawProjectContact, defaultRole: .internalContact) {
                let personID = ensureHandlerPerson(parsed, kind: .internalContact)
                let pair = HandlerPair(personId: personID, role: parsed.role)
                if seenHandlers.insert(pair).inserted {
                    project.handlers.append(CaseHandlerReference(
                        personId: personID,
                        role: parsed.role,
                        note: parsed.note
                    ))
                }
            }
            for parsed in CaseModelParsing.parseContacts(raw: rawLawyerContact, defaultRole: .ourLawyer) {
                let personID = ensureHandlerPerson(parsed, kind: .lawyer)
                let pair = HandlerPair(personId: personID, role: parsed.role)
                if seenHandlers.insert(pair).inserted {
                    project.handlers.append(CaseHandlerReference(
                        personId: personID,
                        role: parsed.role,
                        note: parsed.note
                    ))
                }
            }

            if var remainingFields = project.customFields {
                for key in Project.promotedLedgerKeys {
                    remainingFields.removeValue(forKey: key)
                }
                if let sheet = remainingFields[Project.ledgerKeySheetName]?.trimmedNonEmpty,
                   sheet == CaseLedgerCodec.primarySheetName {
                    remainingFields.removeValue(forKey: Project.ledgerKeySheetName)
                }
                project.customFields = remainingFields.isEmpty ? nil : remainingFields
            }

            projects[index] = project
        }

        self.schemaVersion = Self.currentSchemaVersion
    }

    // MARK: - 边界解码与版本迁移（v0 / v1 → v2 → v3 → v4）

    private struct VersionProbe: Decodable {
        var schemaVersion: Int?
    }

    private struct LegacyNodeV1: Decodable {
        var id: UUID
        var title: String
        var projectID: UUID
        var kind: NodeKind
        var status: NodeStatus
        var start: Date
        var end: Date
        var parentID: UUID?
        var dependencyIDs: [UUID]?
        var notes: String?
        var tags: [String]?
        var progress: Double?
    }

    private struct LegacyAppDataV1: Decodable {
        var schemaVersion: Int?
        var projects: [Project]
        var nodes: [LegacyNodeV1]
    }

    /// 从原始 UTF-8 字节的顶层 JSON 对象快速提取 `"schemaVersion"` 整数值；
    /// 严格只在深度 1 匹配键名，绝不被节点备注里的同名文本误导；若未找到清晰整数则返回 nil 交由 `VersionProbe` 兜底。
    private static func fastScanTopLevelSchemaVersion(in data: Data) -> Int? {
        let targetKey: [UInt8] = [
            0x73, 0x63, 0x68, 0x65, 0x6D, 0x61, // schema
            0x56, 0x65, 0x72, 0x73, 0x69, 0x6F, 0x6E, // Version
        ]
        return data.withUnsafeBytes { rawBuffer -> Int? in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            let count = bytes.count
            var i = 0

            // 跳过可选 UTF-8 BOM
            if count >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF {
                i = 3
            }

            @inline(__always)
            func skipWhitespace() {
                while i < count {
                    let b = bytes[i]
                    if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D {
                        i += 1
                    } else {
                        break
                    }
                }
            }

            @inline(__always)
            func skipString() -> Bool {
                guard i < count, bytes[i] == 0x22 else { return false }
                i += 1
                while i < count {
                    let b = bytes[i]
                    if b == 0x5C { // backslash escape
                        i += 2
                        continue
                    }
                    if b == 0x22 { // closing quote
                        i += 1
                        return true
                    }
                    i += 1
                }
                return false
            }

            skipWhitespace()
            guard i < count, bytes[i] == 0x7B else { return nil } // '{'
            i += 1

            while i < count {
                skipWhitespace()
                guard i < count else { return nil }
                if bytes[i] == 0x7D { return nil } // '}'
                guard bytes[i] == 0x22 else { return nil } // '"'

                let keyStart = i + 1
                i += 1
                var hasEscape = false
                while i < count {
                    let b = bytes[i]
                    if b == 0x5C {
                        hasEscape = true
                        i += 2
                        continue
                    }
                    if b == 0x22 {
                        break
                    }
                    i += 1
                }
                guard i < count, bytes[i] == 0x22 else { return nil }
                let keyEnd = i
                i += 1

                var isSchemaVersionKey = false
                if !hasEscape && (keyEnd - keyStart) == targetKey.count {
                    isSchemaVersionKey = true
                    for offset in 0..<targetKey.count {
                        if bytes[keyStart + offset] != targetKey[offset] {
                            isSchemaVersionKey = false
                            break
                        }
                    }
                }

                skipWhitespace()
                guard i < count, bytes[i] == 0x3A else { return nil } // ':'
                i += 1
                skipWhitespace()
                guard i < count else { return nil }

                if isSchemaVersionKey {
                    var negative = false
                    if bytes[i] == 0x2D { // '-'
                        negative = true
                        i += 1
                    }
                    var digitCount = 0
                    var value = 0
                    while i < count {
                        let b = bytes[i]
                        if b >= 0x30 && b <= 0x39 {
                            let digit = Int(b - 0x30)
                            let (mul, o1) = value.multipliedReportingOverflow(by: 10)
                            let (add, o2) = mul.addingReportingOverflow(digit)
                            if o1 || o2 { return nil }
                            value = add
                            digitCount += 1
                            i += 1
                        } else {
                            break
                        }
                    }
                    guard digitCount > 0 else { return nil }
                    skipWhitespace()
                    guard i < count, bytes[i] == 0x2C || bytes[i] == 0x7D else { return nil }
                    return negative ? -value : value
                }

                // 跳过非 schemaVersion 的顶层值（字符串 / 嵌套容器 / 原始字面量）
                let first = bytes[i]
                if first == 0x22 {
                    guard skipString() else { return nil }
                } else if first == 0x7B || first == 0x5B { // '{' or '['
                    var depth = 1
                    i += 1
                    while i < count && depth > 0 {
                        let b = bytes[i]
                        if b == 0x22 {
                            guard skipString() else { return nil }
                        } else if b == 0x7B || b == 0x5B {
                            depth += 1
                            i += 1
                        } else if b == 0x7D || b == 0x5D {
                            depth -= 1
                            i += 1
                        } else {
                            i += 1
                        }
                    }
                    guard depth == 0 else { return nil }
                } else {
                    while i < count {
                        let b = bytes[i]
                        if b == 0x2C || b == 0x7D || b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D {
                            break
                        }
                        i += 1
                    }
                }

                skipWhitespace()
                guard i < count else { return nil }
                if bytes[i] == 0x2C { // ','
                    i += 1
                } else if bytes[i] == 0x7D { // '}'
                    return nil
                } else {
                    return nil
                }
            }
            return nil
        }
    }

    /// 从磁盘字节解码，同时报告原始文件版本（无 schemaVersion 时为 0）。
    /// 新版本文件保持原 schemaVersion，不静默降级；旧版本走 v0/v1 → v2 迁移。
    static func decodeWithMeta(from data: Data) throws -> (data: AppData, sourceVersion: Int) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let scannedVersion = fastScanTopLevelSchemaVersion(in: data)
        let sourceVersion: Int
        if let scannedVersion {
            sourceVersion = scannedVersion
        } else {
            let probe = try decoder.decode(VersionProbe.self, from: data)
            sourceVersion = probe.schemaVersion ?? 0
        }

        if sourceVersion >= 2 {
            // v2 → v3 当事人迁移在 AppData 解码内完成（persons 缺失时触发），
            // v2/v3 → v4 的台账提升、多审级合成与经办人迁移由 migrateV3ToV4 完成。
            var decoded = try decoder.decode(AppData.self, from: data)
            let actualVersion = decoded.schemaVersion
            if actualVersion >= 2 {
                if actualVersion > currentSchemaVersion {
                    decoded.schemaVersion = actualVersion
                } else if actualVersion < currentSchemaVersion {
                    decoded.migrateV3ToV4()
                }
                return (decoded.sanitized(), actualVersion)
            }
            // 极端异常（如手工构造重复顶层 schemaVersion 且后者 < 2）：回退旧版迁移
            let legacy = try decoder.decode(LegacyAppDataV1.self, from: data)
            var migrated = migrateFromV1(legacy)
            migrated.schemaVersion = currentSchemaVersion
            return (migrated, actualVersion)
        }

        // v0（无 schemaVersion）与 v1（节点内嵌 dependencyIDs）统一迁移到 v4
        let legacy = try decoder.decode(LegacyAppDataV1.self, from: data)
        var migrated = migrateFromV1(legacy)
        migrated.schemaVersion = currentSchemaVersion
        return (migrated, sourceVersion)
    }

    /// 兼容入口：只返回解码/迁移后的数据。
    static func decode(from data: Data) throws -> AppData {
        try decodeWithMeta(from: data).data
    }

    /// 边界清洗：去重核心实体与当事人/经办人引用、保障档案号全局唯一、校验审级/财务/金额与三态同步、
    /// 修复非有限日期/倒挂区间/非法 parentID 与环、剔除自连/悬空/重复/混合成环的连线、裁剪悬空案件集与孤儿告警。
    func sanitized() -> AppData {
        var result = self

        func dedupeByID<T: Identifiable>(_ items: [T]) -> [T] where T.ID: Hashable {
            var seen: Set<T.ID> = []
            seen.reserveCapacity(items.count)
            return items.filter { seen.insert($0.id).inserted }
        }

        result.projects = dedupeByID(result.projects)
        result.nodes = dedupeByID(result.nodes)
        result.links = dedupeByID(result.links)
        result.persons = dedupeByID(result.persons)
        result.personRelations = dedupeByID(result.personRelations)
        result.savedCaseGroups = dedupeByID(result.savedCaseGroups)
        result.ingestedDocuments = dedupeByID(
            result.ingestedDocuments.compactMap { record -> IngestedDocumentRecord? in
                guard let normalizedHash = record.sourceSHA256.trimmedNonEmpty?.lowercased() else { return nil }
                var copy = record
                copy.sourceSHA256 = normalizedHash
                copy.relatedProjectIDs = Array(Set(copy.relatedProjectIDs)).sorted(by: uuidLessThan)
                return copy
            }
        )
        result.triggeredAlerts = dedupeByID(result.triggeredAlerts)

        for index in result.persons.indices {
            result.persons[index].lawFirm = result.persons[index].lawFirm.trimmedNonEmpty
            if !result.persons[index].aliases.isEmpty {
                var seenAliases: Set<String> = []
                result.persons[index].aliases = result.persons[index].aliases.compactMap { raw in
                    guard let trimmed = raw.trimmedNonEmpty,
                          seenAliases.insert(trimmed.lowercased()).inserted else { return nil }
                    return trimmed
                }
            }
        }

        let validPersonIDs = Set(result.persons.map(\.id))
        let hasPopulatedPersons = !validPersonIDs.isEmpty
        var usedArchiveNumbers: Set<String> = []
        usedArchiveNumbers.reserveCapacity(result.projects.count)
        var proceedingIDsByProjectID: [UUID: Set<UUID>] = [:]
        proceedingIDsByProjectID.reserveCapacity(result.projects.count)

        struct HandlerKey: Hashable {
            let personId: UUID
            let role: CaseHandlerRole
        }

        for index in result.projects.indices {
            // 1. 保持 isArchived 与 caseStatus 严格一致
            result.projects[index].isArchived = result.projects[index].caseStatus.isArchivedEquivalent

            // 2. 档案号去重与标准化（碰撞时追加 -2, -3, ... 确保唯一性）
            if let rawArchive = result.projects[index].archiveNumber.trimmedNonEmpty {
                if usedArchiveNumbers.insert(rawArchive).inserted {
                    result.projects[index].archiveNumber = rawArchive
                } else {
                    var suffix = 2
                    var candidate = "\(rawArchive)-\(suffix)"
                    while !usedArchiveNumbers.insert(candidate).inserted {
                        suffix += 1
                        candidate = "\(rawArchive)-\(suffix)"
                    }
                    result.projects[index].archiveNumber = candidate
                }
            } else {
                result.projects[index].archiveNumber = nil
            }

            // 3. 去重当事人引用
            var seenPersonIDs: Set<UUID> = []
            result.projects[index].parties = result.projects[index].parties.filter {
                seenPersonIDs.insert($0.personId).inserted
            }

            // 4. 去重审级记录、清洗非有限审级日期、校验 currentProceedingID
            result.projects[index].proceedings = dedupeByID(result.projects[index].proceedings)
            for pIdx in result.projects[index].proceedings.indices {
                if let filing = result.projects[index].proceedings[pIdx].filingDate,
                   !filing.timeIntervalSinceReferenceDate.isFinite {
                    result.projects[index].proceedings[pIdx].filingDate = nil
                }
                if let closed = result.projects[index].proceedings[pIdx].closedDate,
                   !closed.timeIntervalSinceReferenceDate.isFinite {
                    result.projects[index].proceedings[pIdx].closedDate = nil
                }
            }
            let procIDs = Set(result.projects[index].proceedings.map(\.id))
            proceedingIDsByProjectID[result.projects[index].id] = procIDs
            if let currentID = result.projects[index].currentProceedingID {
                if !procIDs.contains(currentID) {
                    result.projects[index].currentProceedingID = result.projects[index].proceedings.last?.id
                }
            } else if let lastID = result.projects[index].proceedings.last?.id {
                result.projects[index].currentProceedingID = lastID
            }

            // 5. 清洗财务概要、财务票据、登记日期与风险亮点
            result.projects[index].financials = result.projects[index].financials?.sanitized()
            if !result.projects[index].vouchers.isEmpty {
                result.projects[index].vouchers = dedupeByID(
                    result.projects[index].vouchers.map { $0.sanitized() }
                )
            }
            if let regDate = result.projects[index].registrationDate,
               !regDate.timeIntervalSinceReferenceDate.isFinite {
                result.projects[index].registrationDate = nil
            }
            if !result.projects[index].riskHighlights.isEmpty {
                result.projects[index].riskHighlights = result.projects[index].riskHighlights
                    .compactMap(\.trimmedNonEmpty)
            }

            // 6. 按 (personId, role) 去重经办人引用，人员库非空时裁剪悬空 personId，
            //    并清洗 representedPartyPersonId（内部联系人、不在本案 parties 中或跨阵营矛盾一律置空；去重时保留首个有效绑定）。
            let partySideByPersonID: [UUID: PartySide?] = Dictionary(
                uniqueKeysWithValues: result.projects[index].parties.map { ($0.personId, $0.side) }
            )
            var handlerIndexByKey: [HandlerKey: Int] = [:]
            var cleanHandlers: [CaseHandlerReference] = []
            cleanHandlers.reserveCapacity(result.projects[index].handlers.count)
            for var handler in result.projects[index].handlers {
                if hasPopulatedPersons && !validPersonIDs.contains(handler.personId) {
                    continue
                }
                if let repID = handler.representedPartyPersonId {
                    let isCompatible = partySideByPersonID[repID].map {
                        CaseSideSync.canRepresent(role: handler.role, partySide: $0)
                    } ?? false
                    if !isCompatible {
                        handler.representedPartyPersonId = nil
                    }
                }
                let key = HandlerKey(personId: handler.personId, role: handler.role)
                if let existingIdx = handlerIndexByKey[key] {
                    if cleanHandlers[existingIdx].representedPartyPersonId == nil,
                       let repID = handler.representedPartyPersonId {
                        cleanHandlers[existingIdx].representedPartyPersonId = repID
                    }
                } else {
                    handlerIndexByKey[key] = cleanHandlers.count
                    cleanHandlers.append(handler)
                }
            }
            result.projects[index].handlers = cleanHandlers
        }

        let fallbackEpoch = Date(timeIntervalSinceReferenceDate: 0)
        for index in result.nodes.indices {
            let startFinite = result.nodes[index].start.timeIntervalSinceReferenceDate.isFinite
            let endFinite = result.nodes[index].end.timeIntervalSinceReferenceDate.isFinite
            if !startFinite && !endFinite {
                result.nodes[index].start = fallbackEpoch
                result.nodes[index].end = fallbackEpoch
            } else if !startFinite {
                result.nodes[index].start = result.nodes[index].end
            } else if !endFinite {
                result.nodes[index].end = result.nodes[index].start
            }
            if result.nodes[index].end < result.nodes[index].start {
                result.nodes[index].end = result.nodes[index].start
            }
            if let progress = result.nodes[index].progress, !progress.isFinite {
                result.nodes[index].progress = nil
            }
            if let amount = result.nodes[index].amount, (!amount.isFinite || amount < 0) {
                result.nodes[index].amount = nil
            }
            if let proceedingID = result.nodes[index].proceedingID {
                let validIDs = proceedingIDsByProjectID[result.nodes[index].projectID]
                if validIDs?.contains(proceedingID) != true {
                    result.nodes[index].proceedingID = nil
                }
            }
        }

        let nodeProjectByID: [UUID: UUID] = Dictionary(
            uniqueKeysWithValues: result.nodes.map { ($0.id, $0.projectID) }
        )
        let nodeIndexByID: [UUID: Int] = Dictionary(
            uniqueKeysWithValues: result.nodes.enumerated().map { ($0.element.id, $0.offset) }
        )

        for index in result.nodes.indices {
            guard let parentID = result.nodes[index].parentID else { continue }
            let nodeID = result.nodes[index].id
            guard parentID != nodeID,
                  let parentProjectID = nodeProjectByID[parentID],
                  parentProjectID == result.nodes[index].projectID else {
                result.nodes[index].parentID = nil
                continue
            }
        }

        for index in result.nodes.indices {
            guard result.nodes[index].parentID != nil else { continue }
            var visited: Set<UUID> = [result.nodes[index].id]
            var currentIndex = index
            while let parentID = result.nodes[currentIndex].parentID {
                if visited.contains(parentID) {
                    result.nodes[currentIndex].parentID = nil
                    break
                }
                visited.insert(parentID)
                guard let nextIndex = nodeIndexByID[parentID] else {
                    result.nodes[currentIndex].parentID = nil
                    break
                }
                currentIndex = nextIndex
            }
        }

        var combinedDAGAdj: [UUID: [UUID]] = [:]
        combinedDAGAdj.reserveCapacity(result.nodes.count)
        for node in result.nodes {
            if let parentID = node.parentID {
                combinedDAGAdj[parentID, default: []].append(node.id)
            }
        }

        var reachVisited: Set<UUID> = []
        var reachStack: [UUID] = []
        func canReach(from start: UUID, to target: UUID) -> Bool {
            guard let firstNeighbors = combinedDAGAdj[start], !firstNeighbors.isEmpty else {
                return false
            }
            reachVisited.removeAll(keepingCapacity: true)
            reachStack.removeAll(keepingCapacity: true)
            reachVisited.insert(start)
            reachStack.append(contentsOf: firstNeighbors)
            while let current = reachStack.popLast() {
                if current == target { return true }
                guard reachVisited.insert(current).inserted else { continue }
                if let neighbors = combinedDAGAdj[current] {
                    reachStack.append(contentsOf: neighbors)
                }
            }
            return false
        }

        struct LinkTriple: Hashable {
            let source: UUID
            let target: UUID
            let kind: LinkKind
        }
        var seenTriples: Set<LinkTriple> = []
        seenTriples.reserveCapacity(result.links.count)
        var cleanLinks: [NodeLink] = []
        cleanLinks.reserveCapacity(result.links.count)
        for link in result.links {
            guard link.sourceNodeID != link.targetNodeID,
                  nodeProjectByID[link.sourceNodeID] != nil,
                  nodeProjectByID[link.targetNodeID] != nil else { continue }
            let triple = LinkTriple(
                source: link.sourceNodeID,
                target: link.targetNodeID,
                kind: link.kind
            )
            guard seenTriples.insert(triple).inserted else { continue }
            if link.kind.enforcesAcyclic {
                if canReach(from: link.targetNodeID, to: link.sourceNodeID) {
                    continue
                }
                combinedDAGAdj[link.sourceNodeID, default: []].append(link.targetNodeID)
            }
            cleanLinks.append(link)
        }
        result.links = cleanLinks

        if !result.savedCaseGroups.isEmpty {
            let projectIDSet = Set(result.projects.map(\.id))
            for index in result.savedCaseGroups.indices {
                var seenProjIDs: Set<UUID> = []
                result.savedCaseGroups[index].projectIDs = result.savedCaseGroups[index].projectIDs.filter {
                    projectIDSet.contains($0) && seenProjIDs.insert($0).inserted
                }
            }
        }

        if !result.triggeredAlerts.isEmpty {
            let linkIDSet = Set(result.links.map(\.id))
            var seenUnresolvedLinkIDs: Set<UUID> = []
            result.triggeredAlerts = result.triggeredAlerts.filter { alert in
                guard linkIDSet.contains(alert.linkID),
                      nodeProjectByID[alert.sourceNodeID] != nil,
                      nodeProjectByID[alert.targetNodeID] != nil else {
                    return false
                }
                if !alert.isResolved {
                    return seenUnresolvedLinkIDs.insert(alert.linkID).inserted
                }
                return true
            }
        }

        return result
    }

    private static func migrateFromV1(_ legacy: LegacyAppDataV1) -> AppData {
        var migratedNodes: [Node] = []
        var migratedLinks: [NodeLink] = []
        var seenDeps: Set<String> = []

        for old in legacy.nodes {
            migratedNodes.append(
                Node(
                    id: old.id,
                    title: old.title,
                    projectID: old.projectID,
                    kind: old.kind,
                    status: old.status,
                    start: old.start,
                    end: old.end,
                    includesTime: false,
                    deadlineKind: .planned,
                    parentID: old.parentID,
                    scopeSummary: nil,
                    checklist: [],
                    reminders: [],
                    notes: old.notes,
                    tags: old.tags,
                    progress: old.progress
                )
            )
            for depID in old.dependencyIDs ?? [] where depID != old.id {
                let key = "\(depID.uuidString)->\(old.id.uuidString)"
                guard seenDeps.insert(key).inserted else { continue }
                migratedLinks.append(
                    NodeLink(
                        sourceNodeID: depID,
                        targetNodeID: old.id,
                        kind: .dependency,
                        note: "",
                        notifyOnSourceDone: false
                    )
                )
            }
        }

        var migrated = AppData(
            schemaVersion: currentSchemaVersion,
            projects: legacy.projects,
            nodes: migratedNodes,
            links: migratedLinks,
            triggeredAlerts: []
        )
        migrated.migrateLegacyParties()
        migrated.migrateV3ToV4()
        return migrated.sanitized()
    }

    // MARK: - 法律案件演示种子数据（锚定 2026-12-06，固定 UUID 保证测试可复现）

    static let huashengProjectID = UUID(uuidString: "A1000000-0000-0000-0000-000000000001")!
    static let dingtaiProjectID  = UUID(uuidString: "A2000000-0000-0000-0000-000000000002")!
    static let xingheProjectID   = UUID(uuidString: "A3000000-0000-0000-0000-000000000003")!
    static let huashengArchive2024ProjectID = UUID(uuidString: "44444444-4444-4444-4444-444444444444")!
    static let huashengPersonID = UUID(uuidString: "B1000000-0000-0000-0000-000000000001")!
    static let xinghePersonID = UUID(uuidString: "B1000000-0000-0000-0000-000000000002")!
    static let wangJianguoPersonID = UUID(uuidString: "B1000000-0000-0000-0000-000000000003")!

    enum SeedIDs {
        // 案件一：华盛建设工程施工合同纠纷
        static let huashengPreservation = UUID(uuidString: "B1000000-0000-0000-0000-000000000001")!
        static let huashengEvidence     = UUID(uuidString: "B1000000-0000-0000-0000-000000000002")!
        static let huashengHearing      = UUID(uuidString: "B1000000-0000-0000-0000-000000000003")!
        static let huashengJudgment     = UUID(uuidString: "B1000000-0000-0000-0000-000000000004")!
        static let huashengBranchExec   = UUID(uuidString: "B1000000-0000-0000-0000-000000000005")!
        static let huashengBranchAppeal = UUID(uuidString: "B1000000-0000-0000-0000-000000000006")!
        static let huashengRenewal      = UUID(uuidString: "B1000000-0000-0000-0000-000000000007")!

        // 案件二：鼎泰担保追偿权纠纷
        static let dingtaiSeizureCheck  = UUID(uuidString: "B2000000-0000-0000-0000-000000000001")!
        static let dingtaiStayPending   = UUID(uuidString: "B2000000-0000-0000-0000-000000000002")!
        static let dingtaiResumeApp     = UUID(uuidString: "B2000000-0000-0000-0000-000000000003")!

        // 案件三：星河科技股权转让仲裁案
        static let xingheJurisdiction   = UUID(uuidString: "B3000000-0000-0000-0000-000000000001")!
        static let xingheDefense        = UUID(uuidString: "B3000000-0000-0000-0000-000000000002")!
        static let xingheHearing        = UUID(uuidString: "B3000000-0000-0000-0000-000000000003")!

        // 案件四：华盛2024诉前财产保全案（历史归档）
        static let huashengArchiveSeizure = UUID(uuidString: "B4000000-0000-0000-0000-000000000001")!
        static let huashengArchiveInventory = UUID(uuidString: "B4000000-0000-0000-0000-000000000002")!

        // 固定连线与初始联动提醒 UUID
        static let linkHuashengToDingtaiEvidence = UUID(uuidString: "C1000000-0000-0000-0000-000000000001")!
        static let linkHuashengToDingtaiStay     = UUID(uuidString: "C1000000-0000-0000-0000-000000000002")!
        static let linkHearingConflict           = UUID(uuidString: "C1000000-0000-0000-0000-000000000003")!
        static let linkHuashengHearingJudgment   = UUID(uuidString: "C1000000-0000-0000-0000-000000000004")!
        static let linkDingtaiStayResume         = UUID(uuidString: "C1000000-0000-0000-0000-000000000005")!
        static let linkHuashengPreservEvidence   = UUID(uuidString: "C1000000-0000-0000-0000-000000000006")!
        static let linkHuashengEvidenceHearing   = UUID(uuidString: "C1000000-0000-0000-0000-000000000007")!
        static let linkXingheJurisDefense        = UUID(uuidString: "C1000000-0000-0000-0000-000000000008")!
        static let linkXingheDefenseHearing      = UUID(uuidString: "C1000000-0000-0000-0000-000000000009")!
        static let linkArchiveSeizureToHuasheng  = UUID(uuidString: "C1000000-0000-0000-0000-000000000010")!
        static let linkArchiveInventoryToDingtai = UUID(uuidString: "C1000000-0000-0000-0000-000000000011")!

        static let initialAlertID                = UUID(uuidString: "D1000000-0000-0000-0000-000000000001")!
    }

    /// 200 节点压力测试数据集：20 个案件（16 在办 / 4 归档），每案 10 个节点。
    /// 固定 UUID 与 2026-12-07 锚定日期，便于截图、性能对比与回归可复现。
    static func stressTest(caseCount: Int = 20, nodesPerCase: Int = 10) -> AppData {
        let calendar = Calendar.current
        let base = calendar.date(
            from: DateComponents(year: 2026, month: 12, day: 7, hour: 0, minute: 0)
        ) ?? Date()
        let colors: [ProjectColor] = [.blue, .purple, .green, .orange, .pink, .teal]
        let kinds: [NodeKind] = [.phase, .task, .task, .milestone, .milestone, .branch, .task, .task, .phase, .task]

        func projectUUID(_ index: Int) -> UUID {
            UUID(uuidString: String(format: "20000000-0000-0000-0000-%012X", index + 1))!
        }
        func nodeUUID(_ globalIndex: Int) -> UUID {
            UUID(uuidString: String(format: "30000000-0000-0000-0000-%012X", globalIndex + 1))!
        }
        func nodeUUID(project: Int, offset: Int) -> UUID {
            nodeUUID(project * nodesPerCase + offset)
        }

        let archivedStart = max(0, caseCount - 4)
        let projects: [Project] = (0..<caseCount).map { index in
            Project(
                id: projectUUID(index),
                name: String(format: "压力测试案件 %02d", index + 1),
                color: colors[index % colors.count],
                caseNumber: String(format: "(2026)京0105民初%05d号", 10_000 + index),
                clientName: "示范当事人 \(index + 1)",
                court: "北京市朝阳区人民法院",
                isArchived: index >= archivedStart
            )
        }

        var nodes: [Node] = []
        nodes.reserveCapacity(caseCount * nodesPerCase)

        for projectIndex in 0..<caseCount {
            for offset in 0..<nodesPerCase {
                let globalIndex = projectIndex * nodesPerCase + offset
                let kind = kinds[offset % kinds.count]
                let isArchived = projectIndex >= archivedStart
                let isStatutory = offset == 4
                let isTimed = offset == 2 || (offset == 5 && projectIndex % 2 == 0)
                let status: NodeStatus = isArchived
                    ? .done
                    : (offset == 8 ? .inProgress : .notStarted)

                let dayOffset = projectIndex * 4 + offset
                let day = calendar.date(byAdding: .day, value: dayOffset, to: base) ?? base
                let start = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day
                var end = calendar.date(
                    byAdding: .day,
                    value: kind == .milestone ? 0 : 2,
                    to: start
                ) ?? start
                if isTimed {
                    let hour = offset == 2 ? 9 : 14
                    let minute = offset == 2 ? 30 : 0
                    end = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: end) ?? end
                }
                // 前 3 个在办案件的定时节点固定撞在同一天 09:30，制造 3 组显式冲突。
                if projectIndex < min(3, caseCount), offset == 2 {
                    let conflictDay = calendar.date(byAdding: .day, value: 10, to: base) ?? base
                    end = calendar.date(bySettingHour: 9, minute: 30, second: 0, of: conflictDay) ?? conflictDay
                }

                let parentID: UUID? = (offset == 7 || offset == 8) && nodesPerCase > 5
                    ? nodeUUID(project: projectIndex, offset: 5)
                    : nil

                nodes.append(
                    Node(
                        id: nodeUUID(globalIndex),
                        title: String(format: "案件 %02d · 节点 %02d", projectIndex + 1, offset + 1),
                        projectID: projectUUID(projectIndex),
                        kind: kind,
                        status: status,
                        start: start,
                        end: end,
                        includesTime: isTimed,
                        deadlineKind: isStatutory ? .statutory : .planned,
                        parentID: parentID,
                        scopeSummary: "压力测试节点：\(kind.label)，用于验证 200 节点下的排期、关联与提醒性能。",
                        reminders: isStatutory ? ReminderRule.statutorySafetyLadder() : []
                    )
                )
            }
        }

        var links: [NodeLink] = []
        links.reserveCapacity(caseCount * max(0, nodesPerCase - 1) + 40)

        // 案内顺序推进依赖链
        if nodesPerCase > 1 {
            for projectIndex in 0..<caseCount {
                for offset in 0..<(nodesPerCase - 1) {
                    links.append(
                        NodeLink(
                            sourceNodeID: nodeUUID(project: projectIndex, offset: offset),
                            targetNodeID: nodeUUID(project: projectIndex, offset: offset + 1),
                            kind: .dependency,
                            note: "案内顺序推进",
                            notifyOnSourceDone: offset == 3
                        )
                    )
                }
            }
        }

        // 跨案关联：共用证据、关联参考、跨案依赖与显式冲突连线。
        if nodesPerCase > 6 {
            for projectIndex in 0..<max(0, min(caseCount - 1, 8)) {
                links.append(
                    NodeLink(
                        sourceNodeID: nodeUUID(project: projectIndex, offset: 3),
                        targetNodeID: nodeUUID(project: projectIndex + 1, offset: 3),
                        kind: .sharedEvidence,
                        note: "相邻案件共用同类证据",
                        notifyOnSourceDone: false
                    )
                )
            }
            for projectIndex in 0..<max(0, min(caseCount - 3, 10)) {
                links.append(
                    NodeLink(
                        sourceNodeID: nodeUUID(project: projectIndex, offset: 6),
                        targetNodeID: nodeUUID(project: projectIndex + 3, offset: 6),
                        kind: .reference,
                        note: "跨案参考同阶段材料",
                        notifyOnSourceDone: false
                    )
                )
            }
            for projectIndex in 0..<max(0, min(caseCount - 5, 10)) {
                links.append(
                    NodeLink(
                        sourceNodeID: nodeUUID(project: projectIndex, offset: 8),
                        targetNodeID: nodeUUID(project: projectIndex + 5, offset: 8),
                        kind: .dependency,
                        note: "跨案先决条件",
                        notifyOnSourceDone: false
                    )
                )
            }
            for projectIndex in 0..<max(0, min(caseCount - 7, 4)) {
                links.append(
                    NodeLink(
                        sourceNodeID: nodeUUID(project: projectIndex, offset: 4),
                        targetNodeID: nodeUUID(project: projectIndex + 7, offset: 4),
                        kind: .reference,
                        note: "跨案同类死线复盘参考",
                        notifyOnSourceDone: false
                    )
                )
            }
        }

        if caseCount >= 3, nodesPerCase > 2 {
            for (first, second) in [(0, 1), (1, 2)] {
                links.append(
                    NodeLink(
                        sourceNodeID: nodeUUID(project: first, offset: 2),
                        targetNodeID: nodeUUID(project: second, offset: 2),
                        kind: .conflict,
                        note: "同日 09:30 定时日程撞车",
                        notifyOnSourceDone: false
                    )
                )
            }
        }

        return AppData(
            schemaVersion: currentSchemaVersion,
            projects: projects,
            nodes: nodes,
            links: links,
            triggeredAlerts: [],
            workspaceTemplate: .legal
        )
    }

    static func seed() -> AppData {
        func date(_ y: Int, _ m: Int, _ d: Int, hour: Int = 12, minute: Int = 0) -> Date {
            var c = DateComponents()
            c.year = y
            c.month = m
            c.day = d
            c.hour = hour
            c.minute = minute
            return Calendar.current.date(from: c) ?? Date()
        }

        func legalReminderRules(_ templateID: String) -> [ReminderRule] {
            DomainVocabulary.legal.reminderTemplates
                .first { $0.id == templateID }?
                .makeRules() ?? []
        }

        let huashengPreservProcID = UUID(uuidString: "E1000000-0000-0000-0000-000000000001")!
        let huashengFirstProcID = UUID(uuidString: "E1000000-0000-0000-0000-000000000002")!
        let dingtaiFirstProcID = UUID(uuidString: "E2000000-0000-0000-0000-000000000001")!
        let xingheArbProcID = UUID(uuidString: "E3000000-0000-0000-0000-000000000001")!
        let archivePreservProcID = UUID(uuidString: "E4000000-0000-0000-0000-000000000001")!

        let projects: [Project] = [
            Project(
                id: huashengProjectID,
                name: "华盛建设工程施工合同纠纷",
                color: .blue,
                caseNumber: "(2026)京0105民初12890号",
                parties: [PartyReference(personId: huashengPersonID, role: .plaintiff, side: .ours)],
                court: "北京市朝阳区人民法院",
                isArchived: false,
                archiveNumber: "202611001",
                caseStatus: .active,
                businessProject: "华盛朝阳商业综合体工程",
                causeOfAction: "建设工程施工合同纠纷",
                registrationDate: date(2026, 11, 24),
                proceedings: [
                    CaseProceeding(
                        id: huashengPreservProcID,
                        stage: .preLitigationPreservation,
                        court: "北京市朝阳区人民法院",
                        filingDate: date(2026, 11, 24),
                        closedDate: date(2026, 11, 30),
                        closureMethod: .other
                    ),
                    CaseProceeding(
                        id: huashengFirstProcID,
                        stage: .firstInstance,
                        caseNumber: "(2026)京0105民初12890号",
                        court: "北京市朝阳区人民法院",
                        filingDate: date(2026, 12, 1)
                    ),
                ],
                currentProceedingID: huashengFirstProcID,
                financials: CaseFinancials(
                    claimAmount: 12_800_000,
                    frozenAmount: 4_200_000,
                    direction: .receivable
                )
            ),
            Project(
                id: dingtaiProjectID,
                name: "鼎泰担保追偿权纠纷",
                color: .purple,
                caseNumber: "(2026)京0108民初8841号",
                parties: [PartyReference(personId: huashengPersonID, role: .plaintiff, side: .ours)],
                court: "北京市海淀区人民法院",
                isArchived: false,
                archiveNumber: "202611002",
                caseStatus: .active,
                businessProject: "华盛朝阳商业综合体工程",
                causeOfAction: "追偿权纠纷",
                registrationDate: date(2026, 11, 28),
                proceedings: [
                    CaseProceeding(
                        id: dingtaiFirstProcID,
                        stage: .firstInstance,
                        caseNumber: "(2026)京0108民初8841号",
                        court: "北京市海淀区人民法院",
                        filingDate: date(2026, 11, 28)
                    ),
                ],
                currentProceedingID: dingtaiFirstProcID
            ),
            Project(
                id: xingheProjectID,
                name: "星河科技股权转让仲裁案",
                color: .teal,
                caseNumber: "(2026)京仲案字第0419号",
                parties: [PartyReference(personId: xinghePersonID, role: .respondent, side: .ours)],
                court: "北京仲裁委员会",
                isArchived: false,
                archiveNumber: "202612001",
                caseStatus: .active,
                businessProject: "星河科技股权回购项目",
                causeOfAction: "股权转让纠纷",
                registrationDate: date(2026, 12, 2),
                proceedings: [
                    CaseProceeding(
                        id: xingheArbProcID,
                        stage: .arbitration,
                        caseNumber: "(2026)京仲案字第0419号",
                        court: "北京仲裁委员会",
                        filingDate: date(2026, 12, 2)
                    ),
                ],
                currentProceedingID: xingheArbProcID
            ),
            Project(
                id: huashengArchive2024ProjectID,
                name: "华盛2024诉前财产保全案",
                color: .orange,
                caseNumber: "(2024)京0105财保1128号",
                parties: [PartyReference(personId: huashengPersonID, role: .applicant, side: .ours)],
                court: "北京市朝阳区人民法院",
                isArchived: true,
                archiveNumber: "202408001",
                caseStatus: .closed,
                businessProject: "华盛朝阳商业综合体工程",
                causeOfAction: "诉前财产保全",
                registrationDate: date(2024, 8, 12),
                proceedings: [
                    CaseProceeding(
                        id: archivePreservProcID,
                        stage: .preLitigationPreservation,
                        caseNumber: "(2024)京0105财保1128号",
                        court: "北京市朝阳区人民法院",
                        filingDate: date(2024, 8, 12),
                        closedDate: date(2024, 8, 20),
                        closureMethod: .other
                    ),
                ],
                currentProceedingID: archivePreservProcID
            ),
        ]

        let nodes: [Node] = [
            // MARK: 案件一 · 华盛建设工程施工合同纠纷（7 节点）
            Node(
                id: SeedIDs.huashengPreservation,
                title: "诉前财产保全与立案",
                projectID: huashengProjectID,
                kind: .phase,
                status: .done,
                start: date(2026, 11, 24),
                end: date(2026, 11, 30),
                includesTime: false,
                deadlineKind: .planned,
                scopeSummary: "完成诉前保全担保保函出具、朝阳法院查封冻结裁定送达及正式立案缴费。",
                checklist: [
                    ChecklistItem(title: "提交保全申请书与保险公司保函", isDone: true),
                    ChecklistItem(title: "取得查封冻结财产清单与回执", isDone: true),
                    ChecklistItem(title: "缴纳案件受理费并领取受理通知书", isDone: true),
                ],
                notes: "已查封被告名下朝阳区两套商铺并冻结基本户余额 420 万元。"
            ),
            Node(
                id: SeedIDs.huashengEvidence,
                title: "一审举证期限",
                projectID: huashengProjectID,
                kind: .task,
                status: .inProgress,
                start: date(2026, 12, 1),
                end: date(2026, 12, 9),
                includesTime: false,
                deadlineKind: .statutory,
                scopeSummary: "按朝阳法院举证通知书要求提交施工合同、工程签证单、竣工验收及结算往来凭证。",
                checklist: [
                    ChecklistItem(title: "整理总包合同及补充协议原件复印件", isDone: true),
                    ChecklistItem(title: "核对 18 份工程签证单签章完整性", isDone: true),
                    ChecklistItem(title: "编制工程款本金及逾期利息计算表", isDone: false),
                    ChecklistItem(title: "装订证据目录并在线/窗口提交法院", isDone: false),
                ],
                reminders: legalReminderRules("legal-evidence")
            ),
            Node(
                id: SeedIDs.huashengHearing,
                title: "一审开庭",
                projectID: huashengProjectID,
                kind: .milestone,
                status: .notStarted,
                start: date(2026, 12, 15, hour: 9, minute: 30),
                end: date(2026, 12, 15, hour: 9, minute: 30),
                includesTime: true,
                deadlineKind: .statutory,
                scopeSummary: "朝阳法院第14法庭出庭应诉；含举证质证与法庭辩论",
                checklist: [
                    ChecklistItem(title: "完成当事人庭前辅导与发问提纲", isDone: false),
                    ChecklistItem(title: "核对全部证据原件与质证意见书", isDone: false),
                    ChecklistItem(title: "携带律师执业证、律所公函与授权委托书", isDone: false),
                    ChecklistItem(title: "准备工程造价鉴定申请预案", isDone: false),
                ],
                reminders: legalReminderRules("legal-hearing")
            ),
            Node(
                id: SeedIDs.huashengJudgment,
                title: "收到一审判决书",
                projectID: huashengProjectID,
                kind: .milestone,
                status: .notStarted,
                start: date(2026, 12, 28),
                end: date(2026, 12, 28),
                includesTime: false,
                deadlineKind: .planned,
                scopeSummary: "签收一审民事判决书并立即起算 15 日法定上诉期，同步评估鼎泰案恢复审理条件。"
            ),
            Node(
                id: SeedIDs.huashengBranchExec,
                title: "分支A · 胜诉且对方不上诉，申请强制执行",
                projectID: huashengProjectID,
                kind: .branch,
                status: .notStarted,
                start: date(2026, 12, 29),
                end: date(2027, 1, 15),
                includesTime: false,
                deadlineKind: .statutory,
                parentID: SeedIDs.huashengJudgment,
                scopeSummary: "一审判决生效后申请出具生效证明并立执行案，衔接已保全财产直接扣划处置。"
            ),
            Node(
                id: SeedIDs.huashengBranchAppeal,
                title: "分支B · 不服判决，15日内提起上诉",
                projectID: huashengProjectID,
                kind: .branch,
                status: .notStarted,
                start: date(2026, 12, 29),
                end: date(2027, 1, 12),
                includesTime: false,
                deadlineKind: .statutory,
                parentID: SeedIDs.huashengJudgment,
                scopeSummary: "如工程签证或违约金认定不利，在签收判决书次日起 15 日法定期间内向北京三中院递交上诉状。",
                reminders: legalReminderRules("legal-appeal")
            ),
            Node(
                id: SeedIDs.huashengRenewal,
                title: "财产保全续封红线",
                projectID: huashengProjectID,
                kind: .milestone,
                status: .waiting,
                start: date(2027, 1, 18),
                end: date(2027, 1, 18),
                includesTime: false,
                deadlineKind: .statutory,
                scopeSummary: "账户冻结满一年前30日提交续行查封申请，漏续将导致资产解封",
                reminders: legalReminderRules("legal-preservation")
            ),

            // MARK: 案件二 · 鼎泰担保追偿权纠纷（3 节点）
            Node(
                id: SeedIDs.dingtaiSeizureCheck,
                title: "核查被执行人轮候查封房产线索",
                projectID: dingtaiProjectID,
                kind: .task,
                status: .inProgress,
                start: date(2026, 11, 28),
                end: date(2026, 12, 4),
                includesTime: false,
                deadlineKind: .planned,
                scopeSummary: "比对华盛主案查封文号，核实海淀区及朝阳区不动产抵押顺位与剩余处置价值。",
                checklist: [
                    ChecklistItem(title: "提取华盛案保全裁定与查封清单", isDone: true),
                    ChecklistItem(title: "调取不动产登记中心抵押顺位证明", isDone: false),
                    ChecklistItem(title: "出具轮候查封顺位分析备忘录", isDone: false),
                ]
            ),
            Node(
                id: SeedIDs.dingtaiStayPending,
                title: "中止审理等待华盛主案判决",
                projectID: dingtaiProjectID,
                kind: .phase,
                status: .waiting,
                start: date(2026, 12, 3),
                end: date(2026, 12, 28),
                includesTime: false,
                deadlineKind: .planned,
                scopeSummary: "海淀法院裁定本案中止审理，待华盛主案一审判决确定主债权金额后恢复审理。"
            ),
            Node(
                id: SeedIDs.dingtaiResumeApp,
                title: "提交恢复审理申请书",
                projectID: dingtaiProjectID,
                kind: .task,
                status: .notStarted,
                start: date(2026, 12, 29),
                end: date(2027, 1, 4),
                includesTime: false,
                deadlineKind: .statutory,
                scopeSummary: "附华盛案判决书及生效证明提交恢复审理申请，并同步申请变更诉讼请求金额。"
            ),

            // MARK: 案件三 · 星河科技股权转让仲裁案（3 节点）
            Node(
                id: SeedIDs.xingheJurisdiction,
                title: "管辖权异议裁定驳回",
                projectID: xingheProjectID,
                kind: .milestone,
                status: .done,
                start: date(2026, 12, 2),
                end: date(2026, 12, 2),
                includesTime: false,
                deadlineKind: .planned,
                scopeSummary: "北仲驳回对方管辖权异议，仲裁程序继续推进。"
            ),
            Node(
                id: SeedIDs.xingheDefense,
                title: "整理仲裁答辩状与反请求材料",
                projectID: xingheProjectID,
                kind: .phase,
                status: .inProgress,
                start: date(2026, 12, 3),
                end: date(2026, 12, 11),
                includesTime: false,
                deadlineKind: .statutory,
                scopeSummary: "围绕对赌回购触发条件起草仲裁答辩状，并提起反请求主张违约损害赔偿。",
                checklist: [
                    ChecklistItem(title: "完成股权转让协议违约条款拆解", isDone: true),
                    ChecklistItem(title: "与财务顾问核定审计基准日利润口径", isDone: false),
                    ChecklistItem(title: "提交仲裁答辩状及反请求申请书", isDone: false),
                ],
                reminders: [
                    ReminderRule(daysBefore: 5, hour: 9, minute: 0, message: "向客户发送答辩状与反请求初稿确认"),
                    ReminderRule(daysBefore: 2, hour: 9, minute: 0, urgency: .alarm, message: "完成签章并向北仲窗口/线上提交"),
                ]
            ),
            Node(
                id: SeedIDs.xingheHearing,
                title: "仲裁庭开庭审理",
                projectID: xingheProjectID,
                kind: .milestone,
                status: .notStarted,
                start: date(2026, 12, 15, hour: 9, minute: 30),
                end: date(2026, 12, 15, hour: 9, minute: 30),
                includesTime: true,
                deadlineKind: .statutory,
                scopeSummary: "北京仲裁委员会第二仲裁庭开庭审理；注意与华盛案开庭时间冲突需协调延期或代庭。",
                reminders: legalReminderRules("legal-hearing")
            ),

            // MARK: 案件四 · 华盛2024诉前财产保全案（历史归档，2 节点）
            Node(
                id: SeedIDs.huashengArchiveSeizure,
                title: "朝阳商铺首次查封裁定",
                projectID: huashengArchive2024ProjectID,
                kind: .milestone,
                status: .done,
                start: date(2024, 8, 12),
                end: date(2024, 8, 12),
                includesTime: false,
                deadlineKind: .planned,
                scopeSummary: "查封朝阳区两套商铺并完成不动产登记中心协助执行"
            ),
            Node(
                id: SeedIDs.huashengArchiveInventory,
                title: "查封清单与财产线索归档",
                projectID: huashengArchive2024ProjectID,
                kind: .task,
                status: .done,
                start: date(2024, 8, 14),
                end: date(2024, 8, 20),
                includesTime: false,
                deadlineKind: .planned,
                parentID: SeedIDs.huashengArchiveSeizure,
                notes: "含两套商铺不动产权证号及首封顺位回执"
            ),
        ]

        let links: [NodeLink] = [
            // 华盛案内部依赖
            NodeLink(
                id: SeedIDs.linkHuashengPreservEvidence,
                sourceNodeID: SeedIDs.huashengPreservation,
                targetNodeID: SeedIDs.huashengEvidence,
                kind: .dependency,
                note: "立案受理通知书下达后启动一审举证期",
                notifyOnSourceDone: false
            ),
            NodeLink(
                id: SeedIDs.linkHuashengEvidenceHearing,
                sourceNodeID: SeedIDs.huashengEvidence,
                targetNodeID: SeedIDs.huashengHearing,
                kind: .dependency,
                note: "举证期满后进入庭审质证阶段",
                notifyOnSourceDone: false
            ),
            NodeLink(
                id: SeedIDs.linkHuashengHearingJudgment,
                sourceNodeID: SeedIDs.huashengHearing,
                targetNodeID: SeedIDs.huashengJudgment,
                kind: .dependency,
                note: "庭审结束后等待合议庭宣判并送达一审判决书",
                notifyOnSourceDone: false
            ),
            // 跨案共用证据（华盛 → 鼎泰）
            NodeLink(
                id: SeedIDs.linkHuashengToDingtaiEvidence,
                sourceNodeID: SeedIDs.huashengPreservation,
                targetNodeID: SeedIDs.dingtaiSeizureCheck,
                kind: .sharedEvidence,
                note: "复用华盛案查封清单中的朝阳区两套商铺查封文号",
                notifyOnSourceDone: true
            ),
            // 跨案先决依赖（华盛 → 鼎泰）
            NodeLink(
                id: SeedIDs.linkHuashengToDingtaiStay,
                sourceNodeID: SeedIDs.huashengJudgment,
                targetNodeID: SeedIDs.dingtaiStayPending,
                kind: .dependency,
                note: "需附华盛案一审判决书及生效证明向海淀法院申请恢复审理",
                notifyOnSourceDone: true
            ),
            // 鼎泰案内部依赖
            NodeLink(
                id: SeedIDs.linkDingtaiStayResume,
                sourceNodeID: SeedIDs.dingtaiStayPending,
                targetNodeID: SeedIDs.dingtaiResumeApp,
                kind: .dependency,
                note: "主案判决送达后及时递交恢复审理申请",
                notifyOnSourceDone: false
            ),
            // 星河案内部依赖
            NodeLink(
                id: SeedIDs.linkXingheJurisDefense,
                sourceNodeID: SeedIDs.xingheJurisdiction,
                targetNodeID: SeedIDs.xingheDefense,
                kind: .dependency,
                note: "管辖异议驳回后正式进入实体答辩与反请求阶段",
                notifyOnSourceDone: false
            ),
            NodeLink(
                id: SeedIDs.linkXingheDefenseHearing,
                sourceNodeID: SeedIDs.xingheDefense,
                targetNodeID: SeedIDs.xingheHearing,
                kind: .dependency,
                note: "答辩及反请求提交完毕后开庭审理",
                notifyOnSourceDone: false
            ),
            // 跨案排期冲突（华盛一审开庭 ↔ 星河仲裁开庭）
            NodeLink(
                id: SeedIDs.linkHearingConflict,
                sourceNodeID: SeedIDs.huashengHearing,
                targetNodeID: SeedIDs.xingheHearing,
                kind: .conflict,
                note: "与华盛案同日上午09:30开庭冲突，需提前向仲裁委申请延期或安排团队律师代庭",
                notifyOnSourceDone: false
            ),
            // 跨年历史归档 → 2026 在办案件
            NodeLink(
                id: SeedIDs.linkArchiveSeizureToHuasheng,
                sourceNodeID: SeedIDs.huashengArchiveSeizure,
                targetNodeID: SeedIDs.huashengPreservation,
                kind: .dependency,
                note: "2024年首封裁定为2026年主案续封与诉讼衔接前提",
                notifyOnSourceDone: false
            ),
            NodeLink(
                id: SeedIDs.linkArchiveInventoryToDingtai,
                sourceNodeID: SeedIDs.huashengArchiveInventory,
                targetNodeID: SeedIDs.dingtaiSeizureCheck,
                kind: .sharedEvidence,
                note: "直接复用2024年归档查封清单中的商铺不动产权证号申请轮候查封",
                notifyOnSourceDone: false
            ),
        ]

        let triggeredAlerts: [TriggeredAlert] = [
            TriggeredAlert(
                id: SeedIDs.initialAlertID,
                linkID: SeedIDs.linkHuashengToDingtaiEvidence,
                sourceNodeID: SeedIDs.huashengPreservation,
                targetNodeID: SeedIDs.dingtaiSeizureCheck,
                message: "「华盛建设工程施工合同纠纷 · 诉前财产保全与立案」已完成，请复用查封清单推进「核查被执行人轮候查封房产线索」",
                createdAt: date(2026, 11, 30, hour: 16, minute: 30),
                isResolved: false
            ),
        ]

        let persons: [Person] = [
            Person(id: huashengPersonID, name: "华盛建工集团", kind: .legalEntity),
            Person(id: xinghePersonID, name: "星河科技有限公司", kind: .legalEntity),
            Person(id: wangJianguoPersonID, name: "王建国", kind: .natural),
        ]
        let personRelations: [PersonRelation] = [
            PersonRelation(
                id: UUID(uuidString: "B2000000-0000-0000-0000-000000000001")!,
                fromId: wangJianguoPersonID,
                toId: huashengPersonID,
                type: .legalRepresentative
            ),
        ]

        return AppData(
            schemaVersion: currentSchemaVersion,
            projects: projects,
            nodes: nodes,
            links: links,
            triggeredAlerts: triggeredAlerts,
            persons: persons,
            personRelations: personRelations
        )
    }
}

extension AppData {
    /// 内置示范案件名称（法律种子 + 其他三种行业模板生成的示范项目）。
    static let builtInDemoProjectNames: Set<String> = {
        var names = Set(AppData.seed().projects.map(\.name))
        for template in WorkspaceTemplate.allCases where template != .legal {
            names.insert("\(template.title)示范项目")
        }
        return names
    }()

    /// 纯函数：移除内置示范案件及其专属节点、连线、提醒、人员与人员关系。
    static func dataByRemovingBuiltInDemoProjects(_ data: AppData) -> AppData {
        let demoProjects = data.projects.filter { builtInDemoProjectNames.contains($0.name) }
        let demoProjectIDs = Set(demoProjects.map(\.id))
        guard !demoProjectIDs.isEmpty else { return data }

        let demoNodeIDs = Set(
            data.nodes.filter { demoProjectIDs.contains($0.projectID) }.map(\.id)
        )
        var demoPersonIDs = Set(
            demoProjects.flatMap { $0.parties.map(\.personId) + $0.handlers.map(\.personId) }
        )
        demoPersonIDs.insert(AppData.wangJianguoPersonID)

        var cleaned = data
        cleaned.projects.removeAll { demoProjectIDs.contains($0.id) }
        cleaned.nodes.removeAll { demoNodeIDs.contains($0.id) }
        for index in cleaned.nodes.indices {
            if let parentID = cleaned.nodes[index].parentID, demoNodeIDs.contains(parentID) {
                cleaned.nodes[index].parentID = nil
            }
        }
        cleaned.links.removeAll {
            demoNodeIDs.contains($0.sourceNodeID) || demoNodeIDs.contains($0.targetNodeID)
        }
        let remainingLinkIDs = Set(cleaned.links.map(\.id))
        cleaned.triggeredAlerts.removeAll {
            demoNodeIDs.contains($0.sourceNodeID)
                || demoNodeIDs.contains($0.targetNodeID)
                || !remainingLinkIDs.contains($0.linkID)
        }
        for index in cleaned.savedCaseGroups.indices {
            cleaned.savedCaseGroups[index].projectIDs.removeAll { demoProjectIDs.contains($0) }
        }

        let remainingPersonIDs = Set(
            cleaned.projects.flatMap { $0.parties.map(\.personId) + $0.handlers.map(\.personId) }
        )
        let orphanDirectDemoPersonIDs = demoPersonIDs.subtracting(remainingPersonIDs)
        var demoRelatedPersonIDs: Set<UUID> = []
        var nonDemoRelatedPersonIDs: Set<UUID> = []
        for relation in cleaned.personRelations {
            let touchesDemo = orphanDirectDemoPersonIDs.contains(relation.fromId)
                || orphanDirectDemoPersonIDs.contains(relation.toId)
            if touchesDemo {
                demoRelatedPersonIDs.insert(relation.fromId)
                demoRelatedPersonIDs.insert(relation.toId)
            } else {
                nonDemoRelatedPersonIDs.insert(relation.fromId)
                nonDemoRelatedPersonIDs.insert(relation.toId)
            }
        }
        let orphanDemoPersonIDs = orphanDirectDemoPersonIDs.union(
            demoRelatedPersonIDs
                .subtracting(remainingPersonIDs)
                .subtracting(nonDemoRelatedPersonIDs)
        )
        cleaned.persons.removeAll { orphanDemoPersonIDs.contains($0.id) }
        cleaned.personRelations.removeAll {
            orphanDemoPersonIDs.contains($0.fromId) || orphanDemoPersonIDs.contains($0.toId)
        }
        return cleaned
    }
}
