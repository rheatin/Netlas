import Foundation

/// 利害冲突等级：直接冲突（同一人在两案分居我方与对方）、关联方冲突（1 跳人员关系串联我方与对方），
/// 以及软提示（对方代理律师曾代理我方）。
enum InterestConflictKind: Int, Comparable, Hashable, Sendable {
    case direct = 0
    case relatedParty = 1
    case opposingLawyerPriorOurs = 2

    static func < (lhs: InterestConflictKind, rhs: InterestConflictKind) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var label: String {
        switch self {
        case .direct: return "直接利益冲突"
        case .relatedParty: return "关联方冲突"
        case .opposingLawyerPriorOurs: return "对方律师曾代理我方"
        }
    }

    var isSoftHint: Bool { self == .opposingLawyerPriorOurs }
}

/// 单条利害冲突记录（纯派生，不落盘）。
struct InterestConflict: Identifiable, Hashable, Sendable {
    let id: String
    let kind: InterestConflictKind
    let ourProjectID: UUID
    let ourPersonID: UUID
    let ourRole: PartyRole?
    let opposingProjectID: UUID
    let opposingPersonID: UUID
    let opposingRole: PartyRole?
    /// 关联方冲突时，连接 ourPersonID 与 opposingPersonID 的那条人员关系。
    let relationType: PersonRelationType?
    let relationNote: String?
    let summary: String
    /// 是否涉及已归档案件（历史利害冲突审查仍需标记，便于界面提示）。
    let involvesArchivedProject: Bool

    /// 是否为经办律师侧软提示（不计入核心当事人利益冲突）。
    var isSoftHint: Bool { kind == .opposingLawyerPriorOurs }
}

/// 纯计算利害冲突引擎：核心冲突只依赖当事人引用与人员关系，软提示只依赖代理律师引用；不落盘、不依赖 UI 状态。
enum InterestConflictEngine {
    private typealias PartyEntry = (project: Project, reference: PartyReference)
    private typealias SideEndpoint = (
        projectID: UUID, projectName: String, isArchived: Bool,
        personName: String, ref: PartyReference
    )
    private typealias ProjectSummary = (id: UUID, name: String, isArchived: Bool)

    /// 扫描全部在办/归档案件，检出直接冲突、1 跳关联方冲突及代理律师软提示。
    static func detect(in data: AppData, includeArchived: Bool = true) -> [InterestConflict] {
        let personByID = Dictionary(data.persons.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let projects = (includeArchived ? data.projects : data.projects.filter { !$0.isArchived })
            .sorted { uuidLessThan($0.id, $1.id) }

        var ourEntries: [PartyEntry] = []
        var opposingByPerson: [UUID: [PartyEntry]] = [:]
        var ourLawyerEntries: [(project: ProjectSummary, personID: UUID)] = []
        var opposingLawyerByPerson: [UUID: [ProjectSummary]] = [:]

        for project in projects {
            for reference in project.parties.sorted(by: { uuidLessThan($0.personId, $1.personId) })
            where personByID[reference.personId] != nil {
                switch reference.side {
                case .ours: ourEntries.append((project, reference))
                case .opposing: opposingByPerson[reference.personId, default: []].append((project, reference))
                case .other, .none: continue
                }
            }
            if !project.handlers.isEmpty {
                let summary: ProjectSummary = (project.id, project.name, project.isArchived)
                for handler in project.handlers.sorted(by: { uuidLessThan($0.personId, $1.personId) })
                where personByID[handler.personId] != nil {
                    switch handler.role {
                    case .ourLawyer:
                        ourLawyerEntries.append((summary, handler.personId))
                    case .opposingLawyer:
                        opposingLawyerByPerson[handler.personId, default: []].append(summary)
                    case .internalContact:
                        continue
                    }
                }
            }
        }

        var relationsByPerson: [UUID: [PersonRelation]] = [:]
        for relation in data.personRelations.filter({ $0.fromId != $0.toId }).sorted(by: relationComesBefore) {
            relationsByPerson[relation.fromId, default: []].append(relation)
            relationsByPerson[relation.toId, default: []].append(relation)
        }

        var conflicts: [InterestConflict] = []
        var seenIDs: Set<String> = []
        for our in ourEntries {
            guard let ourPerson = personByID[our.reference.personId] else { continue }
            let ourSide: SideEndpoint = (our.project.id, our.project.name, our.project.isArchived, ourPerson.name, our.reference)
            for opposing in opposingByPerson[our.reference.personId] ?? [] where our.project.id != opposing.project.id {
                let oppSide: SideEndpoint = (opposing.project.id, opposing.project.name, opposing.project.isArchived, ourPerson.name, opposing.reference)
                appendDirectConflict(our: ourSide, opposing: oppSide, seenIDs: &seenIDs, into: &conflicts)
            }
            for relation in relationsByPerson[our.reference.personId] ?? [] {
                let otherID = relation.fromId == our.reference.personId ? relation.toId : relation.fromId
                guard otherID != our.reference.personId, let opposingPerson = personByID[otherID] else { continue }
                for opposing in opposingByPerson[otherID] ?? [] where our.project.id != opposing.project.id {
                    // 若我们在对方案中本就代理 ourPerson 对抗 opposingPerson，则在其他案件继续代理 ourPerson 不构成与 opposingPerson 的关联冲突。
                    if opposing.project.parties.contains(where: { $0.personId == our.reference.personId && $0.side == .ours }) {
                        continue
                    }
                    let oppSide: SideEndpoint = (opposing.project.id, opposing.project.name, opposing.project.isArchived, opposingPerson.name, opposing.reference)
                    appendRelatedConflict(our: ourSide, opposing: oppSide, relation: relation, seenIDs: &seenIDs, into: &conflicts)
                }
            }
        }

        for ourLawyer in ourLawyerEntries {
            guard let lawyerPerson = personByID[ourLawyer.personID] else { continue }
            for opposingProject in opposingLawyerByPerson[ourLawyer.personID] ?? []
            where ourLawyer.project.id != opposingProject.id {
                appendLawyerSoftHint(
                    personID: ourLawyer.personID,
                    personName: lawyerPerson.name,
                    ourProject: ourLawyer.project,
                    opposingProject: opposingProject,
                    seenIDs: &seenIDs,
                    into: &conflicts
                )
            }
        }

        return conflicts.sorted(by: conflictComesBefore)
    }

    /// 保存前实时预检：仅计算涉及草稿项目的冲突（含代理律师软提示），不克隆 AppData 也不扫描无关项目对，
    /// 与全库 `detect` 按 `draftProjectID` 过滤的结果严格逐项等价。
    static func detectForDraft(
        projectID: UUID?,
        draftParties: [PartyReference],
        draftHandlers: [CaseHandlerReference] = [],
        draftName: String? = nil,
        in data: AppData
    ) -> [InterestConflict] {
        var rawDraftOurs: [PartyReference] = []
        var rawDraftOpposing: [PartyReference] = []
        var draftOurPersonIDs: Set<UUID> = []
        var draftPersonIDs: Set<UUID> = []
        for ref in draftParties {
            switch ref.side {
            case .ours:
                rawDraftOurs.append(ref)
                draftOurPersonIDs.insert(ref.personId)
                draftPersonIDs.insert(ref.personId)
            case .opposing:
                rawDraftOpposing.append(ref)
                draftPersonIDs.insert(ref.personId)
            case .other, .none:
                continue
            }
        }

        var draftOurLawyerIDSet: Set<UUID> = []
        var draftOpposingLawyerIDSet: Set<UUID> = []
        for handler in draftHandlers {
            switch handler.role {
            case .ourLawyer:
                draftOurLawyerIDSet.insert(handler.personId)
            case .opposingLawyer:
                draftOpposingLawyerIDSet.insert(handler.personId)
            case .internalContact:
                continue
            }
        }
        guard !draftPersonIDs.isEmpty || !draftOurLawyerIDSet.isEmpty || !draftOpposingLawyerIDSet.isEmpty else {
            return []
        }

        let resolvedName = draftName.trimmedNonEmpty
        let draftProjectID: UUID
        let draftProjectName: String
        let draftProjectIsArchived: Bool
        if let projectID, let existing = data.projects.first(where: { $0.id == projectID }) {
            draftProjectID = projectID
            draftProjectName = resolvedName ?? existing.name
            draftProjectIsArchived = existing.isArchived
        } else {
            let fixedID = UUID(uuidString: "F0000000-0000-0000-0000-0000000000D1")!
            draftProjectID = data.projects.contains(where: { $0.id == fixedID }) ? UUID() : fixedID
            draftProjectName = resolvedName ?? "未保存草稿"
            draftProjectIsArchived = false
        }

        var relevantRelations: [PersonRelation] = []
        if !draftPersonIDs.isEmpty {
            relevantRelations = data.personRelations.filter {
                $0.fromId != $0.toId && (draftPersonIDs.contains($0.fromId) || draftPersonIDs.contains($0.toId))
            }
            if relevantRelations.count > 1 { relevantRelations.sort(by: relationComesBefore) }
        }

        var relationsByDraftPerson: [UUID: [PersonRelation]] = [:]
        var neededPersonIDs = draftPersonIDs
        neededPersonIDs.formUnion(draftOurLawyerIDSet)
        neededPersonIDs.formUnion(draftOpposingLawyerIDSet)
        for relation in relevantRelations {
            if draftPersonIDs.contains(relation.fromId) {
                relationsByDraftPerson[relation.fromId, default: []].append(relation)
                neededPersonIDs.insert(relation.toId)
            }
            if draftPersonIDs.contains(relation.toId) {
                relationsByDraftPerson[relation.toId, default: []].append(relation)
                neededPersonIDs.insert(relation.fromId)
            }
        }

        var personByID: [UUID: Person] = [:]
        personByID.reserveCapacity(neededPersonIDs.count)
        for person in data.persons where neededPersonIDs.contains(person.id) && personByID[person.id] == nil {
            personByID[person.id] = person
        }

        let draftOurs = rawDraftOurs.filter { personByID[$0.personId] != nil }.sorted { uuidLessThan($0.personId, $1.personId) }
        let draftOpposing = rawDraftOpposing.filter { personByID[$0.personId] != nil }.sorted { uuidLessThan($0.personId, $1.personId) }
        let draftOurLawyers = draftOurLawyerIDSet.filter { personByID[$0] != nil }.sorted(by: uuidLessThan)
        let draftOpposingLawyers = draftOpposingLawyerIDSet.filter { personByID[$0] != nil }.sorted(by: uuidLessThan)
        guard !draftOurs.isEmpty || !draftOpposing.isEmpty || !draftOurLawyers.isEmpty || !draftOpposingLawyers.isEmpty else {
            return []
        }

        let wantOtherOpposingIDs = expandOneHopIDs(from: draftOurs, relationsByPerson: relationsByDraftPerson, personByID: personByID)
        let wantOtherOurIDs = expandOneHopIDs(from: draftOpposing, relationsByPerson: relationsByDraftPerson, personByID: personByID)
        let wantOtherOpposingLawyers = Set(draftOurLawyers)
        let wantOtherOurLawyers = Set(draftOpposingLawyers)

        var otherOpposingByPerson: [UUID: [PartyEntry]] = [:]
        var otherOurByPerson: [UUID: [PartyEntry]] = [:]
        var otherOpposingLawyerProjects: [UUID: [ProjectSummary]] = [:]
        var otherOurLawyerProjects: [UUID: [ProjectSummary]] = [:]

        for project in data.projects where project.id != draftProjectID {
            for ref in project.parties {
                if ref.side == .opposing, wantOtherOpposingIDs.contains(ref.personId) {
                    otherOpposingByPerson[ref.personId, default: []].append((project, ref))
                } else if ref.side == .ours, wantOtherOurIDs.contains(ref.personId) {
                    otherOurByPerson[ref.personId, default: []].append((project, ref))
                }
            }
            if !project.handlers.isEmpty && (!wantOtherOpposingLawyers.isEmpty || !wantOtherOurLawyers.isEmpty) {
                let summary: ProjectSummary = (project.id, project.name, project.isArchived)
                for handler in project.handlers {
                    if handler.role == .opposingLawyer, wantOtherOpposingLawyers.contains(handler.personId) {
                        otherOpposingLawyerProjects[handler.personId, default: []].append(summary)
                    } else if handler.role == .ourLawyer, wantOtherOurLawyers.contains(handler.personId) {
                        otherOurLawyerProjects[handler.personId, default: []].append(summary)
                    }
                }
            }
        }
        sortEntriesByProjectID(&otherOpposingByPerson)
        sortEntriesByProjectID(&otherOurByPerson)
        sortSummariesByProjectID(&otherOpposingLawyerProjects)
        sortSummariesByProjectID(&otherOurLawyerProjects)

        var conflicts: [InterestConflict] = []
        var seenIDs: Set<String> = []

        // 方向 A：草稿作为我方，既有案件作为对方
        for ourRef in draftOurs {
            guard let ourPerson = personByID[ourRef.personId] else { continue }
            let ourSide: SideEndpoint = (draftProjectID, draftProjectName, draftProjectIsArchived, ourPerson.name, ourRef)
            for opposing in otherOpposingByPerson[ourRef.personId] ?? [] {
                let oppSide: SideEndpoint = (opposing.project.id, opposing.project.name, opposing.project.isArchived, ourPerson.name, opposing.reference)
                appendDirectConflict(our: ourSide, opposing: oppSide, seenIDs: &seenIDs, into: &conflicts)
            }
            for relation in relationsByDraftPerson[ourRef.personId] ?? [] {
                let otherID = relation.fromId == ourRef.personId ? relation.toId : relation.fromId
                guard otherID != ourRef.personId, let opposingPerson = personByID[otherID] else { continue }
                for opposing in otherOpposingByPerson[otherID] ?? [] {
                    if opposing.project.parties.contains(where: { $0.personId == ourRef.personId && $0.side == .ours }) {
                        continue
                    }
                    let oppSide: SideEndpoint = (opposing.project.id, opposing.project.name, opposing.project.isArchived, opposingPerson.name, opposing.reference)
                    appendRelatedConflict(our: ourSide, opposing: oppSide, relation: relation, seenIDs: &seenIDs, into: &conflicts)
                }
            }
        }

        // 方向 B：既有案件作为我方，草稿作为对方
        for oppRef in draftOpposing {
            guard let oppPerson = personByID[oppRef.personId] else { continue }
            let oppSide: SideEndpoint = (draftProjectID, draftProjectName, draftProjectIsArchived, oppPerson.name, oppRef)
            for our in otherOurByPerson[oppRef.personId] ?? [] {
                let ourSide: SideEndpoint = (our.project.id, our.project.name, our.project.isArchived, oppPerson.name, our.reference)
                appendDirectConflict(our: ourSide, opposing: oppSide, seenIDs: &seenIDs, into: &conflicts)
            }
            for relation in relationsByDraftPerson[oppRef.personId] ?? [] {
                let otherID = relation.fromId == oppRef.personId ? relation.toId : relation.fromId
                guard otherID != oppRef.personId,
                      !draftOurPersonIDs.contains(otherID),
                      let ourPerson = personByID[otherID] else { continue }
                for our in otherOurByPerson[otherID] ?? [] {
                    let ourSide: SideEndpoint = (our.project.id, our.project.name, our.project.isArchived, ourPerson.name, our.reference)
                    appendRelatedConflict(our: ourSide, opposing: oppSide, relation: relation, seenIDs: &seenIDs, into: &conflicts)
                }
            }
        }

        // 代理律师软提示：双向对称
        let draftSummary: ProjectSummary = (draftProjectID, draftProjectName, draftProjectIsArchived)
        for lawyerID in draftOurLawyers {
            guard let lawyerPerson = personByID[lawyerID] else { continue }
            for opposingProject in otherOpposingLawyerProjects[lawyerID] ?? [] {
                appendLawyerSoftHint(
                    personID: lawyerID,
                    personName: lawyerPerson.name,
                    ourProject: draftSummary,
                    opposingProject: opposingProject,
                    seenIDs: &seenIDs,
                    into: &conflicts
                )
            }
        }
        for lawyerID in draftOpposingLawyers {
            guard let lawyerPerson = personByID[lawyerID] else { continue }
            for ourProject in otherOurLawyerProjects[lawyerID] ?? [] {
                appendLawyerSoftHint(
                    personID: lawyerID,
                    personName: lawyerPerson.name,
                    ourProject: ourProject,
                    opposingProject: draftSummary,
                    seenIDs: &seenIDs,
                    into: &conflicts
                )
            }
        }

        return conflicts.sorted(by: conflictComesBefore)
    }

    // MARK: - Shared helpers

    @inline(__always)
    private static func relationComesBefore(_ lhs: PersonRelation, _ rhs: PersonRelation) -> Bool {
        if lhs.fromId != rhs.fromId { return uuidLessThan(lhs.fromId, rhs.fromId) }
        if lhs.toId != rhs.toId { return uuidLessThan(lhs.toId, rhs.toId) }
        if lhs.type.rawValue != rhs.type.rawValue { return lhs.type.rawValue < rhs.type.rawValue }
        return uuidLessThan(lhs.id, rhs.id)
    }

    @inline(__always)
    private static func conflictComesBefore(_ lhs: InterestConflict, _ rhs: InterestConflict) -> Bool {
        if lhs.kind != rhs.kind { return lhs.kind < rhs.kind }
        if lhs.involvesArchivedProject != rhs.involvesArchivedProject { return !lhs.involvesArchivedProject }
        return lhs.id < rhs.id
    }

    private static func expandOneHopIDs(
        from refs: [PartyReference],
        relationsByPerson: [UUID: [PersonRelation]],
        personByID: [UUID: Person]
    ) -> Set<UUID> {
        var ids: Set<UUID> = []
        for ref in refs {
            ids.insert(ref.personId)
            for relation in relationsByPerson[ref.personId] ?? [] {
                let otherID = relation.fromId == ref.personId ? relation.toId : relation.fromId
                if otherID != ref.personId, personByID[otherID] != nil { ids.insert(otherID) }
            }
        }
        return ids
    }

    private static func sortEntriesByProjectID(_ map: inout [UUID: [PartyEntry]]) {
        for key in map.keys where map[key]!.count > 1 {
            map[key]!.sort { uuidLessThan($0.project.id, $1.project.id) }
        }
    }

    private static func sortSummariesByProjectID(_ map: inout [UUID: [ProjectSummary]]) {
        for key in map.keys where map[key]!.count > 1 {
            map[key]!.sort { uuidLessThan($0.id, $1.id) }
        }
    }

    @inline(__always)
    private static func appendDirectConflict(
        our: SideEndpoint,
        opposing: SideEndpoint,
        seenIDs: inout Set<String>,
        into conflicts: inout [InterestConflict]
    ) {
        let conflictID = "direct-\(our.ref.personId.uuidString)-\(our.projectID.uuidString)-\(opposing.projectID.uuidString)"
        guard seenIDs.insert(conflictID).inserted else { return }
        conflicts.append(InterestConflict(
            id: conflictID,
            kind: .direct,
            ourProjectID: our.projectID,
            ourPersonID: our.ref.personId,
            ourRole: our.ref.role,
            opposingProjectID: opposing.projectID,
            opposingPersonID: opposing.ref.personId,
            opposingRole: opposing.ref.role,
            relationType: nil,
            relationNote: nil,
            summary: "「\(our.personName)」在「\(our.projectName)」为我方，但在「\(opposing.projectName)」为对方",
            involvesArchivedProject: our.isArchived || opposing.isArchived
        ))
    }

    @inline(__always)
    private static func appendRelatedConflict(
        our: SideEndpoint,
        opposing: SideEndpoint,
        relation: PersonRelation,
        seenIDs: inout Set<String>,
        into conflicts: inout [InterestConflict]
    ) {
        let conflictID = "related-\(our.ref.personId.uuidString)-\(opposing.ref.personId.uuidString)-\(our.projectID.uuidString)-\(opposing.projectID.uuidString)-\(relation.type.rawValue)"
        guard seenIDs.insert(conflictID).inserted else { return }
        conflicts.append(InterestConflict(
            id: conflictID,
            kind: .relatedParty,
            ourProjectID: our.projectID,
            ourPersonID: our.ref.personId,
            ourRole: our.ref.role,
            opposingProjectID: opposing.projectID,
            opposingPersonID: opposing.ref.personId,
            opposingRole: opposing.ref.role,
            relationType: relation.type,
            relationNote: relation.note,
            summary: "我方「\(our.personName)」与「\(opposing.projectName)」对方「\(opposing.personName)」存在「\(relation.type.label)」关系",
            involvesArchivedProject: our.isArchived || opposing.isArchived
        ))
    }

    @inline(__always)
    private static func appendLawyerSoftHint(
        personID: UUID,
        personName: String,
        ourProject: ProjectSummary,
        opposingProject: ProjectSummary,
        seenIDs: inout Set<String>,
        into conflicts: inout [InterestConflict]
    ) {
        let conflictID = "lawyer-hint-\(personID.uuidString)-\(ourProject.id.uuidString)-\(opposingProject.id.uuidString)"
        guard seenIDs.insert(conflictID).inserted else { return }
        conflicts.append(InterestConflict(
            id: conflictID,
            kind: .opposingLawyerPriorOurs,
            ourProjectID: ourProject.id,
            ourPersonID: personID,
            ourRole: nil,
            opposingProjectID: opposingProject.id,
            opposingPersonID: personID,
            opposingRole: nil,
            relationType: nil,
            relationNote: nil,
            summary: "律师「\(personName)」在「\(opposingProject.name)」为对方代理律师，但在「\(ourProject.name)」曾为我方代理律师",
            involvesArchivedProject: ourProject.isArchived || opposingProject.isArchived
        ))
    }
}
