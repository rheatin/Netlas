import Foundation

/// 利害冲突等级：直接冲突（同一人在两案分居我方与对方）vs 关联方冲突（1 跳人员关系串联我方与对方）。
enum InterestConflictKind: Int, Comparable, Hashable, Sendable {
    case direct = 0
    case relatedParty = 1

    static func < (lhs: InterestConflictKind, rhs: InterestConflictKind) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var label: String {
        switch self {
        case .direct: return "直接利益冲突"
        case .relatedParty: return "关联方冲突"
        }
    }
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
}

/// 纯计算利害冲突引擎：只依赖项目当事人引用与人员关系，不落盘、不依赖 UI 状态。
enum InterestConflictEngine {
    /// 扫描全部在办/归档案件，检出直接与 1 跳关联方冲突。
    static func detect(in data: AppData, includeArchived: Bool = true) -> [InterestConflict] {
        let personByID = Dictionary(data.persons.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let projects = includeArchived ? data.projects : data.projects.filter { !$0.isArchived }

        var ourEntries: [(project: Project, reference: PartyReference)] = []
        var opposingEntries: [(project: Project, reference: PartyReference)] = []
        for project in projects {
            for reference in project.parties {
                switch reference.side {
                case .ours:
                    ourEntries.append((project, reference))
                case .opposing:
                    opposingEntries.append((project, reference))
                case .other, .none:
                    continue
                }
            }
        }

        var opposingByPerson: [UUID: [(project: Project, reference: PartyReference)]] = [:]
        for entry in opposingEntries {
            opposingByPerson[entry.reference.personId, default: []].append(entry)
        }

        var relationsByPerson: [UUID: [PersonRelation]] = [:]
        for relation in data.personRelations where relation.fromId != relation.toId {
            relationsByPerson[relation.fromId, default: []].append(relation)
            relationsByPerson[relation.toId, default: []].append(relation)
        }

        var conflicts: [InterestConflict] = []
        var seenIDs: Set<String> = []

        for our in ourEntries {
            for opposing in opposingByPerson[our.reference.personId] ?? []
            where our.project.id != opposing.project.id {
                let conflictID = "direct-\(our.reference.personId.uuidString)-"
                    + "\(our.project.id.uuidString)-\(opposing.project.id.uuidString)"
                guard seenIDs.insert(conflictID).inserted else { continue }
                let personName = personByID[our.reference.personId]?.name ?? "未知人员"
                let summary = "「\(personName)」在「\(our.project.name)」为我方，"
                    + "但在「\(opposing.project.name)」为对方"
                conflicts.append(InterestConflict(
                    id: conflictID,
                    kind: .direct,
                    ourProjectID: our.project.id,
                    ourPersonID: our.reference.personId,
                    ourRole: our.reference.role,
                    opposingProjectID: opposing.project.id,
                    opposingPersonID: opposing.reference.personId,
                    opposingRole: opposing.reference.role,
                    relationType: nil,
                    relationNote: nil,
                    summary: summary,
                    involvesArchivedProject: our.project.isArchived || opposing.project.isArchived
                ))
            }

            for relation in relationsByPerson[our.reference.personId] ?? [] {
                let otherPersonID = relation.fromId == our.reference.personId
                    ? relation.toId
                    : relation.fromId
                guard otherPersonID != our.reference.personId,
                      personByID[otherPersonID] != nil else { continue }
                for opposing in opposingByPerson[otherPersonID] ?? []
                where our.project.id != opposing.project.id {
                    let conflictID = "related-\(our.reference.personId.uuidString)-"
                        + "\(opposing.reference.personId.uuidString)-"
                        + "\(our.project.id.uuidString)-\(opposing.project.id.uuidString)-"
                        + relation.type.rawValue
                    guard seenIDs.insert(conflictID).inserted else { continue }
                    let ourName = personByID[our.reference.personId]?.name ?? "未知人员"
                    let opposingName = personByID[otherPersonID]?.name ?? "未知人员"
                    let summary = "我方「\(ourName)」与「\(opposing.project.name)」对方"
                        + "「\(opposingName)」存在「\(relation.type.label)」关系"
                    conflicts.append(InterestConflict(
                        id: conflictID,
                        kind: .relatedParty,
                        ourProjectID: our.project.id,
                        ourPersonID: our.reference.personId,
                        ourRole: our.reference.role,
                        opposingProjectID: opposing.project.id,
                        opposingPersonID: otherPersonID,
                        opposingRole: opposing.reference.role,
                        relationType: relation.type,
                        relationNote: relation.note,
                        summary: summary,
                        involvesArchivedProject: our.project.isArchived || opposing.project.isArchived
                    ))
                }
            }
        }

        return conflicts.sorted { lhs, rhs in
            if lhs.kind != rhs.kind { return lhs.kind < rhs.kind }
            if lhs.involvesArchivedProject != rhs.involvesArchivedProject {
                return !lhs.involvesArchivedProject
            }
            return lhs.id < rhs.id
        }
    }

    /// 保存前实时预检：在数据副本中替换/追加草稿项目，只返回涉及该草稿项目的冲突。
    static func detectForDraft(
        projectID: UUID?,
        draftParties: [PartyReference],
        draftName: String? = nil,
        in data: AppData
    ) -> [InterestConflict] {
        var working = data
        let draftProjectID: UUID
        let resolvedName = draftName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = (resolvedName?.isEmpty == false) ? resolvedName! : "未保存草稿"

        if let projectID,
           let index = working.projects.firstIndex(where: { $0.id == projectID }) {
            draftProjectID = projectID
            if let resolvedName, !resolvedName.isEmpty {
                working.projects[index].name = resolvedName
            }
            working.projects[index].parties = draftParties
            working.projects[index].clientName = nil
            working.projects[index].partyRole = nil
            working.projects[index].partySide = nil
        } else {
            let fixedID = UUID(uuidString: "F0000000-0000-0000-0000-0000000000D1")!
            draftProjectID = working.projects.contains(where: { $0.id == fixedID }) ? UUID() : fixedID
            working.projects.append(Project(
                id: draftProjectID,
                name: displayName,
                color: .blue,
                parties: draftParties
            ))
        }

        return detect(in: working, includeArchived: true).filter {
            $0.ourProjectID == draftProjectID || $0.opposingProjectID == draftProjectID
        }
    }
}
