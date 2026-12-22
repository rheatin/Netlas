import Foundation

/// 审计快照编解码与字节预算控制器（含 Bookmark 哨兵优化，零 UI/Store 依赖）。
enum AuditSnapshotCodec {
    static let preservedBookmarkSentinel = Data("__NETLAS_KEEP_LIVE_BOOKMARK__".utf8)
    static let bookmarkStripThresholdBytes = 512_000
    static let maxTransactionSnapshotBytes = 1_048_576

    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }

    static func encodeString<T: Encodable>(_ value: T) -> String? {
        let encoder = makeEncoder()
        guard let data = try? encoder.encode(value) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func decode<T: Decodable>(_ type: T.Type, from json: String) throws -> T {
        let decoder = makeDecoder()
        return try decoder.decode(T.self, from: Data(json.utf8))
    }

    struct WorkspaceTemplateSnapshot: Codable, Equatable, Sendable {
        var workspaceTemplate: WorkspaceTemplate
    }
}

/// `AppDataDiffEngine` 的输出结果。
struct AuditDiffOutput: Sendable {
    var changes: [AuditEntityChange]
    var relatedProjectIDs: [UUID]
    var summary: String
    var detailNote: String?
}

/// 纯函数领域状态差分引擎：对比操作前后的 `AppData`，生成中文化字段级差异与受控大小的可还原快照。
enum AppDataDiffEngine {
    private static let workspaceEntityID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    private struct PendingSnapshotChange {
        var change: AuditEntityChange
        var beforePayload: SnapshotPayload?
        var afterPayload: SnapshotPayload?
    }

    private enum SnapshotPayload {
        case workspace(AuditSnapshotCodec.WorkspaceTemplateSnapshot)
        case project(Project)
        case node(Node)
        case person(Person)
        case personRelation(PersonRelation)
        case nodeLink(NodeLink)
        case caseGroup(SavedCaseGroup)
        case alert(TriggeredAlert)

        func encodedJSON(stripAllBookmarks: Bool) -> String? {
            switch self {
            case .workspace(let value):
                return AuditSnapshotCodec.encodeString(value)
            case .project(var value):
                if stripAllBookmarks {
                    value.folderBookmarkData = nil
                }
                return AuditSnapshotCodec.encodeString(value)
            case .node(var value):
                value.calendarEventIdentifier = nil
                if stripAllBookmarks {
                    for idx in value.attachments.indices {
                        value.attachments[idx].bookmarkData = nil
                    }
                }
                return AuditSnapshotCodec.encodeString(value)
            case .person(let value):
                return AuditSnapshotCodec.encodeString(value)
            case .personRelation(let value):
                return AuditSnapshotCodec.encodeString(value)
            case .nodeLink(let value):
                return AuditSnapshotCodec.encodeString(value)
            case .caseGroup(let value):
                return AuditSnapshotCodec.encodeString(value)
            case .alert(let value):
                return AuditSnapshotCodec.encodeString(value)
            }
        }
    }

    static func diff(
        before: AppData,
        after: AppData,
        source: AuditActionSource,
        customSummaryHint: String? = nil,
        detailNote: String? = nil,
        vocabulary: DomainVocabulary
    ) -> AuditDiffOutput? {
        var pending: [PendingSnapshotChange] = []

        // 全局查找表（合并 before + after，保证删除/改名后仍能解析名称与项目归属）
        var projectNameByID: [UUID: String] = [:]
        for p in before.projects { projectNameByID[p.id] = p.name }
        for p in after.projects { projectNameByID[p.id] = p.name }

        var personNameByID: [UUID: String] = [:]
        for p in before.persons { personNameByID[p.id] = p.name }
        for p in after.persons { personNameByID[p.id] = p.name }

        var nodeTitleByID: [UUID: String] = [:]
        var nodeProjectByID: [UUID: UUID] = [:]
        for n in before.nodes {
            nodeTitleByID[n.id] = n.title
            nodeProjectByID[n.id] = n.projectID
        }
        for n in after.nodes {
            nodeTitleByID[n.id] = n.title
            nodeProjectByID[n.id] = n.projectID
        }

        var proceedingLabelByID: [UUID: String] = [:]
        for p in before.projects {
            for proc in p.proceedings {
                proceedingLabelByID[proc.id] = formatProceedingShort(proc)
            }
        }
        for p in after.projects {
            for proc in p.proceedings {
                proceedingLabelByID[proc.id] = formatProceedingShort(proc)
            }
        }

        var personProjectIDs: [UUID: Set<UUID>] = [:]
        for p in before.projects {
            for party in p.parties { personProjectIDs[party.personId, default: []].insert(p.id) }
            for handler in p.handlers { personProjectIDs[handler.personId, default: []].insert(p.id) }
        }
        for p in after.projects {
            for party in p.parties { personProjectIDs[party.personId, default: []].insert(p.id) }
            for handler in p.handlers { personProjectIDs[handler.personId, default: []].insert(p.id) }
        }

        // 1. workspaceTemplate
        if before.workspaceTemplate != after.workspaceTemplate {
            let change = AuditEntityChange(
                entityType: .workspace,
                entityID: workspaceEntityID,
                changeKind: .updated,
                entityTitleSnapshot: "工作区模板",
                projectNameSnapshot: nil,
                relatedProjectIDs: [],
                isStatutoryRisk: false,
                fieldChanges: [
                    AuditFieldChange(
                        fieldKey: "workspaceTemplate",
                        fieldLabel: "行业模板",
                        oldValue: before.workspaceTemplate.title,
                        newValue: after.workspaceTemplate.title
                    )
                ]
            )
            pending.append(PendingSnapshotChange(
                change: change,
                beforePayload: .workspace(.init(workspaceTemplate: before.workspaceTemplate)),
                afterPayload: .workspace(.init(workspaceTemplate: after.workspaceTemplate))
            ))
        }

        // 2. persons
        let beforePersonByID = Dictionary(before.persons.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let afterPersonByID = Dictionary(after.persons.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let allPersonIDs = Set(beforePersonByID.keys).union(afterPersonByID.keys).sorted(by: uuidLessThan)

        for personID in allPersonIDs {
            let b = beforePersonByID[personID]
            let a = afterPersonByID[personID]
            let related = Array(personProjectIDs[personID] ?? []).sorted(by: uuidLessThan)
            switch (b, a) {
            case (nil, let created?):
                let change = AuditEntityChange(
                    entityType: .person,
                    entityID: personID,
                    changeKind: .created,
                    entityTitleSnapshot: created.name,
                    relatedProjectIDs: related,
                    fieldChanges: personCreationFields(created)
                )
                pending.append(PendingSnapshotChange(change: change, beforePayload: nil, afterPayload: .person(created)))
            case (let deleted?, nil):
                let change = AuditEntityChange(
                    entityType: .person,
                    entityID: personID,
                    changeKind: .deleted,
                    entityTitleSnapshot: deleted.name,
                    relatedProjectIDs: related,
                    fieldChanges: [
                        AuditFieldChange(fieldKey: "name", fieldLabel: "姓名", oldValue: deleted.name, newValue: nil),
                        AuditFieldChange(fieldKey: "kind", fieldLabel: "主体类型", oldValue: deleted.kind.label, newValue: nil),
                    ]
                )
                pending.append(PendingSnapshotChange(change: change, beforePayload: .person(deleted), afterPayload: nil))
            case (let bVal?, let aVal?) where bVal != aVal:
                let fields = diffPerson(before: bVal, after: aVal)
                if !fields.isEmpty {
                    let change = AuditEntityChange(
                        entityType: .person,
                        entityID: personID,
                        changeKind: .updated,
                        entityTitleSnapshot: aVal.name,
                        relatedProjectIDs: related,
                        fieldChanges: fields
                    )
                    pending.append(PendingSnapshotChange(change: change, beforePayload: .person(bVal), afterPayload: .person(aVal)))
                }
            default:
                break
            }
        }

        // 3. projects
        let beforeProjectByID = Dictionary(before.projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let afterProjectByID = Dictionary(after.projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let allProjectIDs = Set(beforeProjectByID.keys).union(afterProjectByID.keys).sorted(by: uuidLessThan)

        for projectID in allProjectIDs {
            let b = beforeProjectByID[projectID]
            let a = afterProjectByID[projectID]
            switch (b, a) {
            case (nil, let created?):
                let change = AuditEntityChange(
                    entityType: .project,
                    entityID: projectID,
                    changeKind: .created,
                    entityTitleSnapshot: created.name,
                    projectNameSnapshot: created.name,
                    relatedProjectIDs: [projectID],
                    fieldChanges: projectCreationFields(created, vocabulary: vocabulary, personNames: personNameByID)
                )
                pending.append(PendingSnapshotChange(change: change, beforePayload: nil, afterPayload: .project(created)))
            case (let deleted?, nil):
                let change = AuditEntityChange(
                    entityType: .project,
                    entityID: projectID,
                    changeKind: .deleted,
                    entityTitleSnapshot: deleted.name,
                    projectNameSnapshot: deleted.name,
                    relatedProjectIDs: [projectID],
                    fieldChanges: projectDeletionFields(deleted, vocabulary: vocabulary)
                )
                pending.append(PendingSnapshotChange(change: change, beforePayload: .project(deleted), afterPayload: nil))
            case (let bVal?, let aVal?) where bVal != aVal:
                let fields = diffProject(before: bVal, after: aVal, vocabulary: vocabulary, personNames: personNameByID)
                if !fields.isEmpty {
                    var bSnapshot = bVal
                    var aSnapshot = aVal
                    if bSnapshot.folderBookmarkData != nil,
                       bSnapshot.folderBookmarkData == aSnapshot.folderBookmarkData,
                       bSnapshot.folderPath == aSnapshot.folderPath {
                        bSnapshot.folderBookmarkData = AuditSnapshotCodec.preservedBookmarkSentinel
                        aSnapshot.folderBookmarkData = AuditSnapshotCodec.preservedBookmarkSentinel
                    }
                    let change = AuditEntityChange(
                        entityType: .project,
                        entityID: projectID,
                        changeKind: .updated,
                        entityTitleSnapshot: aVal.name,
                        projectNameSnapshot: aVal.name,
                        relatedProjectIDs: [projectID],
                        fieldChanges: fields
                    )
                    pending.append(PendingSnapshotChange(
                        change: change,
                        beforePayload: .project(bSnapshot),
                        afterPayload: .project(aSnapshot)
                    ))
                }
            default:
                break
            }
        }

        // 4. nodes (ignoring calendarEventIdentifier!)
        let beforeNodeByID = Dictionary(before.nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let afterNodeByID = Dictionary(after.nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let allNodeIDs = Set(beforeNodeByID.keys).union(afterNodeByID.keys).sorted(by: uuidLessThan)

        for nodeID in allNodeIDs {
            var b = beforeNodeByID[nodeID]
            var a = afterNodeByID[nodeID]
            b?.calendarEventIdentifier = nil
            a?.calendarEventIdentifier = nil

            switch (b, a) {
            case (nil, let created?):
                let projName = projectNameByID[created.projectID]
                let change = AuditEntityChange(
                    entityType: .node,
                    entityID: nodeID,
                    changeKind: .created,
                    entityTitleSnapshot: created.title,
                    projectNameSnapshot: projName,
                    relatedProjectIDs: [created.projectID],
                    isStatutoryRisk: created.deadlineKind == .statutory,
                    fieldChanges: nodeCreationFields(created, vocabulary: vocabulary)
                )
                pending.append(PendingSnapshotChange(change: change, beforePayload: nil, afterPayload: .node(created)))
            case (let deleted?, nil):
                let projName = projectNameByID[deleted.projectID]
                let change = AuditEntityChange(
                    entityType: .node,
                    entityID: nodeID,
                    changeKind: .deleted,
                    entityTitleSnapshot: deleted.title,
                    projectNameSnapshot: projName,
                    relatedProjectIDs: [deleted.projectID],
                    isStatutoryRisk: deleted.deadlineKind == .statutory,
                    fieldChanges: nodeDeletionFields(deleted, vocabulary: vocabulary)
                )
                pending.append(PendingSnapshotChange(change: change, beforePayload: .node(deleted), afterPayload: nil))
            case (let bVal?, let aVal?) where bVal != aVal:
                let fields = diffNode(
                    before: bVal,
                    after: aVal,
                    vocabulary: vocabulary,
                    projectNames: projectNameByID,
                    nodeTitles: nodeTitleByID,
                    proceedingLabels: proceedingLabelByID
                )
                if !fields.isEmpty {
                    var bSnapshot = bVal
                    var aSnapshot = aVal
                    applyAttachmentBookmarkSentinels(before: &bSnapshot, after: &aSnapshot)

                    var relProjIDs: [UUID] = [aVal.projectID]
                    if bVal.projectID != aVal.projectID {
                        relProjIDs = [bVal.projectID, aVal.projectID].sorted(by: uuidLessThan)
                    }
                    let isStatutory = bVal.deadlineKind == .statutory || aVal.deadlineKind == .statutory
                    let change = AuditEntityChange(
                        entityType: .node,
                        entityID: nodeID,
                        changeKind: .updated,
                        entityTitleSnapshot: aVal.title,
                        projectNameSnapshot: projectNameByID[aVal.projectID],
                        relatedProjectIDs: relProjIDs,
                        isStatutoryRisk: isStatutory,
                        fieldChanges: fields
                    )
                    pending.append(PendingSnapshotChange(
                        change: change,
                        beforePayload: .node(bSnapshot),
                        afterPayload: .node(aSnapshot)
                    ))
                }
            default:
                break
            }
        }

        // 5. personRelations
        let beforeRelByID = Dictionary(before.personRelations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let afterRelByID = Dictionary(after.personRelations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let allRelIDs = Set(beforeRelByID.keys).union(afterRelByID.keys).sorted(by: uuidLessThan)

        for relID in allRelIDs {
            let b = beforeRelByID[relID]
            let a = afterRelByID[relID]
            let refRel = a ?? b!
            var relatedSet: Set<UUID> = []
            if let b {
                relatedSet.formUnion(personProjectIDs[b.fromId] ?? [])
                relatedSet.formUnion(personProjectIDs[b.toId] ?? [])
            }
            if let a {
                relatedSet.formUnion(personProjectIDs[a.fromId] ?? [])
                relatedSet.formUnion(personProjectIDs[a.toId] ?? [])
            }
            let related = Array(relatedSet).sorted(by: uuidLessThan)
            let fromName = personNameByID[refRel.fromId] ?? "未知人员"
            let toName = personNameByID[refRel.toId] ?? "未知人员"
            let title = "\(fromName) \(refRel.type.outgoingLabel) \(toName)"

            switch (b, a) {
            case (nil, let created?):
                let change = AuditEntityChange(
                    entityType: .personRelation,
                    entityID: relID,
                    changeKind: .created,
                    entityTitleSnapshot: title,
                    relatedProjectIDs: related,
                    fieldChanges: [
                        AuditFieldChange(fieldKey: "relation", fieldLabel: "关系内容", oldValue: nil, newValue: title)
                    ]
                )
                pending.append(PendingSnapshotChange(change: change, beforePayload: nil, afterPayload: .personRelation(created)))
            case (let deleted?, nil):
                let change = AuditEntityChange(
                    entityType: .personRelation,
                    entityID: relID,
                    changeKind: .deleted,
                    entityTitleSnapshot: title,
                    relatedProjectIDs: related,
                    fieldChanges: [
                        AuditFieldChange(fieldKey: "relation", fieldLabel: "关系内容", oldValue: title, newValue: nil)
                    ]
                )
                pending.append(PendingSnapshotChange(change: change, beforePayload: .personRelation(deleted), afterPayload: nil))
            case (let bVal?, let aVal?) where bVal != aVal:
                var fields: [AuditFieldChange] = []
                if bVal.type != aVal.type {
                    fields.append(AuditFieldChange(fieldKey: "type", fieldLabel: "关系类型", oldValue: bVal.type.label, newValue: aVal.type.label))
                }
                if bVal.fromId != aVal.fromId {
                    fields.append(AuditFieldChange(fieldKey: "fromId", fieldLabel: "主动方", oldValue: personNameByID[bVal.fromId], newValue: personNameByID[aVal.fromId]))
                }
                if bVal.toId != aVal.toId {
                    fields.append(AuditFieldChange(fieldKey: "toId", fieldLabel: "被动方", oldValue: personNameByID[bVal.toId], newValue: personNameByID[aVal.toId]))
                }
                if bVal.note.trimmedNonEmpty != aVal.note.trimmedNonEmpty {
                    fields.append(AuditFieldChange(fieldKey: "note", fieldLabel: "关系备注", oldValue: bVal.note.trimmedNonEmpty, newValue: aVal.note.trimmedNonEmpty))
                }
                if !fields.isEmpty {
                    let change = AuditEntityChange(
                        entityType: .personRelation,
                        entityID: relID,
                        changeKind: .updated,
                        entityTitleSnapshot: title,
                        relatedProjectIDs: related,
                        fieldChanges: fields
                    )
                    pending.append(PendingSnapshotChange(change: change, beforePayload: .personRelation(bVal), afterPayload: .personRelation(aVal)))
                }
            default:
                break
            }
        }

        // 6. links
        let beforeLinkByID = Dictionary(before.links.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let afterLinkByID = Dictionary(after.links.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let allLinkIDs = Set(beforeLinkByID.keys).union(afterLinkByID.keys).sorted(by: uuidLessThan)

        for linkID in allLinkIDs {
            let b = beforeLinkByID[linkID]
            let a = afterLinkByID[linkID]
            let refLink = a ?? b!
            let srcTitle = nodeTitleByID[refLink.sourceNodeID] ?? "未知节点"
            let dstTitle = nodeTitleByID[refLink.targetNodeID] ?? "未知节点"
            let title = "\(srcTitle) → \(dstTitle)（\(refLink.kind.label)）"

            var projSet: Set<UUID> = []
            if let b {
                if let p1 = nodeProjectByID[b.sourceNodeID] { projSet.insert(p1) }
                if let p2 = nodeProjectByID[b.targetNodeID] { projSet.insert(p2) }
            }
            if let a {
                if let p1 = nodeProjectByID[a.sourceNodeID] { projSet.insert(p1) }
                if let p2 = nodeProjectByID[a.targetNodeID] { projSet.insert(p2) }
            }
            let related = Array(projSet).sorted(by: uuidLessThan)
            let projNames = related.compactMap { projectNameByID[$0] }
            let projSnapshot: String? = projNames.isEmpty ? nil : projNames.joined(separator: " ↔ ")

            switch (b, a) {
            case (nil, let created?):
                var fields = [
                    AuditFieldChange(fieldKey: "kind", fieldLabel: "关联类型", oldValue: nil, newValue: created.kind.label),
                    AuditFieldChange(fieldKey: "endpoints", fieldLabel: "连线端点", oldValue: nil, newValue: "\(srcTitle) → \(dstTitle)"),
                ]
                if let note = created.note.trimmedNonEmpty {
                    fields.append(AuditFieldChange(fieldKey: "note", fieldLabel: "连线备注", oldValue: nil, newValue: note))
                }
                if created.notifyOnSourceDone {
                    fields.append(AuditFieldChange(fieldKey: "notifyOnSourceDone", fieldLabel: "完成时联动提醒", oldValue: nil, newValue: "开启"))
                }
                let change = AuditEntityChange(
                    entityType: .nodeLink,
                    entityID: linkID,
                    changeKind: .created,
                    entityTitleSnapshot: title,
                    projectNameSnapshot: projSnapshot,
                    relatedProjectIDs: related,
                    fieldChanges: fields
                )
                pending.append(PendingSnapshotChange(change: change, beforePayload: nil, afterPayload: .nodeLink(created)))
            case (let deleted?, nil):
                let change = AuditEntityChange(
                    entityType: .nodeLink,
                    entityID: linkID,
                    changeKind: .deleted,
                    entityTitleSnapshot: title,
                    projectNameSnapshot: projSnapshot,
                    relatedProjectIDs: related,
                    fieldChanges: [
                        AuditFieldChange(fieldKey: "kind", fieldLabel: "关联类型", oldValue: deleted.kind.label, newValue: nil),
                        AuditFieldChange(fieldKey: "endpoints", fieldLabel: "连线端点", oldValue: "\(srcTitle) → \(dstTitle)", newValue: nil),
                    ]
                )
                pending.append(PendingSnapshotChange(change: change, beforePayload: .nodeLink(deleted), afterPayload: nil))
            case (let bVal?, let aVal?) where bVal != aVal:
                var fields: [AuditFieldChange] = []
                if bVal.sourceNodeID != aVal.sourceNodeID || bVal.targetNodeID != aVal.targetNodeID {
                    let oldSrc = nodeTitleByID[bVal.sourceNodeID] ?? "未知节点"
                    let oldDst = nodeTitleByID[bVal.targetNodeID] ?? "未知节点"
                    let newSrc = nodeTitleByID[aVal.sourceNodeID] ?? "未知节点"
                    let newDst = nodeTitleByID[aVal.targetNodeID] ?? "未知节点"
                    fields.append(AuditFieldChange(
                        fieldKey: "endpoints",
                        fieldLabel: "关联端点",
                        oldValue: "\(oldSrc) → \(oldDst)",
                        newValue: "\(newSrc) → \(newDst)",
                        isCriticalRiskField: bVal.kind == .dependency || aVal.kind == .dependency,
                        isSecondarySystemDetail: false
                    ))
                }
                if bVal.kind != aVal.kind {
                    fields.append(AuditFieldChange(fieldKey: "kind", fieldLabel: "关联类型", oldValue: bVal.kind.label, newValue: aVal.kind.label))
                }
                if bVal.note.trimmedNonEmpty != aVal.note.trimmedNonEmpty {
                    fields.append(AuditFieldChange(fieldKey: "note", fieldLabel: "连线备注", oldValue: bVal.note.trimmedNonEmpty, newValue: aVal.note.trimmedNonEmpty))
                }
                if bVal.notifyOnSourceDone != aVal.notifyOnSourceDone {
                    fields.append(AuditFieldChange(
                        fieldKey: "notifyOnSourceDone",
                        fieldLabel: "完成时联动提醒",
                        oldValue: bVal.notifyOnSourceDone ? "开启" : "关闭",
                        newValue: aVal.notifyOnSourceDone ? "开启" : "关闭"
                    ))
                }
                if !fields.isEmpty {
                    let change = AuditEntityChange(
                        entityType: .nodeLink,
                        entityID: linkID,
                        changeKind: .updated,
                        entityTitleSnapshot: title,
                        projectNameSnapshot: projSnapshot,
                        relatedProjectIDs: related,
                        fieldChanges: fields
                    )
                    pending.append(PendingSnapshotChange(change: change, beforePayload: .nodeLink(bVal), afterPayload: .nodeLink(aVal)))
                }
            default:
                break
            }
        }

        // 7. savedCaseGroups
        let beforeGroupByID = Dictionary(before.savedCaseGroups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let afterGroupByID = Dictionary(after.savedCaseGroups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let allGroupIDs = Set(beforeGroupByID.keys).union(afterGroupByID.keys).sorted(by: uuidLessThan)

        for groupID in allGroupIDs {
            let b = beforeGroupByID[groupID]
            let a = afterGroupByID[groupID]
            let projIDs = Array(Set((b?.projectIDs ?? []) + (a?.projectIDs ?? []))).sorted(by: uuidLessThan)
            let title = (a ?? b!).name

            switch (b, a) {
            case (nil, let created?):
                let names = created.projectIDs.compactMap { projectNameByID[$0] }.joined(separator: "、")
                let change = AuditEntityChange(
                    entityType: .caseGroup,
                    entityID: groupID,
                    changeKind: .created,
                    entityTitleSnapshot: title,
                    relatedProjectIDs: projIDs,
                    fieldChanges: [
                        AuditFieldChange(fieldKey: "name", fieldLabel: "案件组名称", oldValue: nil, newValue: created.name),
                        AuditFieldChange(fieldKey: "projectIDs", fieldLabel: "包含\(vocabulary.projectNoun)", oldValue: nil, newValue: names.isEmpty ? nil : names),
                    ]
                )
                pending.append(PendingSnapshotChange(change: change, beforePayload: nil, afterPayload: .caseGroup(created)))
            case (let deleted?, nil):
                let change = AuditEntityChange(
                    entityType: .caseGroup,
                    entityID: groupID,
                    changeKind: .deleted,
                    entityTitleSnapshot: title,
                    relatedProjectIDs: projIDs,
                    fieldChanges: [
                        AuditFieldChange(fieldKey: "name", fieldLabel: "案件组名称", oldValue: deleted.name, newValue: nil),
                    ]
                )
                pending.append(PendingSnapshotChange(change: change, beforePayload: .caseGroup(deleted), afterPayload: nil))
            case (let bVal?, let aVal?) where bVal != aVal:
                var fields: [AuditFieldChange] = []
                if bVal.name != aVal.name {
                    fields.append(AuditFieldChange(fieldKey: "name", fieldLabel: "案件组名称", oldValue: bVal.name, newValue: aVal.name))
                }
                if bVal.projectIDs != aVal.projectIDs {
                    let oldNames = bVal.projectIDs.compactMap { projectNameByID[$0] }.joined(separator: "、")
                    let newNames = aVal.projectIDs.compactMap { projectNameByID[$0] }.joined(separator: "、")
                    fields.append(AuditFieldChange(
                        fieldKey: "projectIDs",
                        fieldLabel: "包含\(vocabulary.projectNoun)",
                        oldValue: oldNames.isEmpty ? nil : oldNames,
                        newValue: newNames.isEmpty ? nil : newNames
                    ))
                }
                if !fields.isEmpty {
                    let change = AuditEntityChange(
                        entityType: .caseGroup,
                        entityID: groupID,
                        changeKind: .updated,
                        entityTitleSnapshot: title,
                        relatedProjectIDs: projIDs,
                        fieldChanges: fields
                    )
                    pending.append(PendingSnapshotChange(change: change, beforePayload: .caseGroup(bVal), afterPayload: .caseGroup(aVal)))
                }
            default:
                break
            }
        }

        // 8. triggeredAlerts
        let beforeAlertByID = Dictionary(before.triggeredAlerts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let afterAlertByID = Dictionary(after.triggeredAlerts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let allAlertIDs = Set(beforeAlertByID.keys).union(afterAlertByID.keys).sorted(by: uuidLessThan)

        for alertID in allAlertIDs {
            let b = beforeAlertByID[alertID]
            let a = afterAlertByID[alertID]
            let refAlert = a ?? b!
            var projSet: Set<UUID> = []
            if let p1 = nodeProjectByID[refAlert.sourceNodeID] { projSet.insert(p1) }
            if let p2 = nodeProjectByID[refAlert.targetNodeID] { projSet.insert(p2) }
            let related = Array(projSet).sorted(by: uuidLessThan)
            let projNames = related.compactMap { projectNameByID[$0] }
            let projSnapshot: String? = projNames.isEmpty ? nil : projNames.joined(separator: " ↔ ")

            switch (b, a) {
            case (nil, let created?):
                let change = AuditEntityChange(
                    entityType: .alert,
                    entityID: alertID,
                    changeKind: .created,
                    entityTitleSnapshot: created.message,
                    projectNameSnapshot: projSnapshot,
                    relatedProjectIDs: related,
                    fieldChanges: [
                        AuditFieldChange(fieldKey: "message", fieldLabel: "联动提醒", oldValue: nil, newValue: created.message),
                    ]
                )
                pending.append(PendingSnapshotChange(change: change, beforePayload: nil, afterPayload: .alert(created)))
            case (let deleted?, nil):
                let change = AuditEntityChange(
                    entityType: .alert,
                    entityID: alertID,
                    changeKind: .deleted,
                    entityTitleSnapshot: deleted.message,
                    projectNameSnapshot: projSnapshot,
                    relatedProjectIDs: related,
                    fieldChanges: [
                        AuditFieldChange(fieldKey: "message", fieldLabel: "联动提醒", oldValue: deleted.message, newValue: nil),
                    ]
                )
                pending.append(PendingSnapshotChange(change: change, beforePayload: .alert(deleted), afterPayload: nil))
            case (let bVal?, let aVal?) where bVal != aVal:
                var fields: [AuditFieldChange] = []
                if bVal.isResolved != aVal.isResolved {
                    fields.append(AuditFieldChange(
                        fieldKey: "isResolved",
                        fieldLabel: "处理状态",
                        oldValue: bVal.isResolved ? "已处理" : "未处理",
                        newValue: aVal.isResolved ? "已处理" : "未处理"
                    ))
                }
                if bVal.message != aVal.message {
                    fields.append(AuditFieldChange(fieldKey: "message", fieldLabel: "提醒内容", oldValue: bVal.message, newValue: aVal.message))
                }
                if !fields.isEmpty {
                    let change = AuditEntityChange(
                        entityType: .alert,
                        entityID: alertID,
                        changeKind: .updated,
                        entityTitleSnapshot: aVal.message,
                        projectNameSnapshot: projSnapshot,
                        relatedProjectIDs: related,
                        fieldChanges: fields
                    )
                    pending.append(PendingSnapshotChange(change: change, beforePayload: .alert(bVal), afterPayload: .alert(aVal)))
                }
            default:
                break
            }
        }

        guard !pending.isEmpty else { return nil }

        // 序列化快照并执行字节预算控制
        var finalizedChanges = materializeSnapshots(pending: pending, source: source)
        let allRelatedProjects = Array(
            Set(finalizedChanges.flatMap(\.relatedProjectIDs))
        ).sorted(by: uuidLessThan)

        let summary: String
        if let hint = customSummaryHint.trimmedNonEmpty {
            summary = hint
        } else {
            summary = buildSummary(
                source: source,
                changes: finalizedChanges,
                afterTemplate: after.workspaceTemplate,
                vocabulary: vocabulary
            )
        }

        // 确保每个 change 的 relatedProjectIDs 排序去重
        for idx in finalizedChanges.indices {
            finalizedChanges[idx].relatedProjectIDs = Array(Set(finalizedChanges[idx].relatedProjectIDs)).sorted(by: uuidLessThan)
        }

        return AuditDiffOutput(
            changes: finalizedChanges,
            relatedProjectIDs: allRelatedProjects,
            summary: summary,
            detailNote: detailNote.trimmedNonEmpty
        )
    }

    // MARK: - Snapshot Budget & Bookmark Sentinel

    private static func applyAttachmentBookmarkSentinels(before: inout Node, after: inout Node) {
        let beforeByID = Dictionary(before.attachments.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let afterByID = Dictionary(after.attachments.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var unchangedIDs: Set<UUID> = []
        for (attID, bAtt) in beforeByID {
            if let aAtt = afterByID[attID],
               bAtt.bookmarkData != nil,
               bAtt.bookmarkData == aAtt.bookmarkData,
               bAtt.lastKnownPath == aAtt.lastKnownPath {
                unchangedIDs.insert(attID)
            }
        }
        guard !unchangedIDs.isEmpty else { return }
        for idx in before.attachments.indices where unchangedIDs.contains(before.attachments[idx].id) {
            before.attachments[idx].bookmarkData = AuditSnapshotCodec.preservedBookmarkSentinel
        }
        for idx in after.attachments.indices where unchangedIDs.contains(after.attachments[idx].id) {
            after.attachments[idx].bookmarkData = AuditSnapshotCodec.preservedBookmarkSentinel
        }
    }

    private static func materializeSnapshots(
        pending: [PendingSnapshotChange],
        source: AuditActionSource
    ) -> [AuditEntityChange] {
        if source.isBulkWorkspaceReplace {
            return pending.map(\.change)
        }

        var result = pending.map { item -> AuditEntityChange in
            var c = item.change
            c.beforeJSON = item.beforePayload?.encodedJSON(stripAllBookmarks: false)
            c.afterJSON = item.afterPayload?.encodedJSON(stripAllBookmarks: false)
            return c
        }

        func totalJSONBytes(_ changes: [AuditEntityChange]) -> Int {
            changes.reduce(0) { sum, c in
                sum + (c.beforeJSON?.utf8.count ?? 0) + (c.afterJSON?.utf8.count ?? 0)
            }
        }

        if totalJSONBytes(result) > AuditSnapshotCodec.bookmarkStripThresholdBytes {
            result = pending.map { item -> AuditEntityChange in
                var c = item.change
                c.beforeJSON = item.beforePayload?.encodedJSON(stripAllBookmarks: true)
                c.afterJSON = item.afterPayload?.encodedJSON(stripAllBookmarks: true)
                return c
            }
        }

        if totalJSONBytes(result) > AuditSnapshotCodec.maxTransactionSnapshotBytes {
            for idx in result.indices {
                result[idx].beforeJSON = nil
                result[idx].afterJSON = nil
            }
        }

        return result
    }

    // MARK: - Field Diffing Helpers

    private static func diffPerson(before b: Person, after a: Person) -> [AuditFieldChange] {
        var fields: [AuditFieldChange] = []
        if b.name != a.name {
            fields.append(AuditFieldChange(fieldKey: "name", fieldLabel: "姓名", oldValue: b.name, newValue: a.name))
        }
        if b.kind != a.kind {
            fields.append(AuditFieldChange(fieldKey: "kind", fieldLabel: "主体类型", oldValue: b.kind.label, newValue: a.kind.label))
        }
        if b.phone.trimmedNonEmpty != a.phone.trimmedNonEmpty {
            fields.append(AuditFieldChange(fieldKey: "phone", fieldLabel: "电话", oldValue: b.phone.trimmedNonEmpty, newValue: a.phone.trimmedNonEmpty))
        }
        if b.lawFirm.trimmedNonEmpty != a.lawFirm.trimmedNonEmpty {
            fields.append(AuditFieldChange(fieldKey: "lawFirm", fieldLabel: "所属律所", oldValue: b.lawFirm.trimmedNonEmpty, newValue: a.lawFirm.trimmedNonEmpty))
        }
        if b.aliases != a.aliases {
            let oldText = b.aliases.isEmpty ? nil : b.aliases.joined(separator: "、")
            let newText = a.aliases.isEmpty ? nil : a.aliases.joined(separator: "、")
            fields.append(AuditFieldChange(fieldKey: "aliases", fieldLabel: "别名", oldValue: oldText, newValue: newText))
        }
        if b.note.trimmedNonEmpty != a.note.trimmedNonEmpty {
            fields.append(AuditFieldChange(fieldKey: "note", fieldLabel: "备注", oldValue: b.note.trimmedNonEmpty, newValue: a.note.trimmedNonEmpty))
        }
        return fields
    }

    private static func personCreationFields(_ p: Person) -> [AuditFieldChange] {
        var fields: [AuditFieldChange] = [
            AuditFieldChange(fieldKey: "name", fieldLabel: "姓名", oldValue: nil, newValue: p.name),
            AuditFieldChange(fieldKey: "kind", fieldLabel: "主体类型", oldValue: nil, newValue: p.kind.label),
        ]
        if let firm = p.lawFirm.trimmedNonEmpty {
            fields.append(AuditFieldChange(fieldKey: "lawFirm", fieldLabel: "所属律所", oldValue: nil, newValue: firm))
        }
        if let phone = p.phone.trimmedNonEmpty {
            fields.append(AuditFieldChange(fieldKey: "phone", fieldLabel: "电话", oldValue: nil, newValue: phone))
        }
        return fields
    }

    private static func diffProject(
        before b: Project,
        after a: Project,
        vocabulary: DomainVocabulary,
        personNames: [UUID: String]
    ) -> [AuditFieldChange] {
        var fields: [AuditFieldChange] = []
        if b.name != a.name {
            fields.append(AuditFieldChange(fieldKey: "name", fieldLabel: "\(vocabulary.projectNoun)名称", oldValue: b.name, newValue: a.name))
        }
        if b.archiveNumber.trimmedNonEmpty != a.archiveNumber.trimmedNonEmpty {
            fields.append(AuditFieldChange(fieldKey: "archiveNumber", fieldLabel: "档案号", oldValue: b.archiveNumber.trimmedNonEmpty, newValue: a.archiveNumber.trimmedNonEmpty))
        }
        if b.caseStatus != a.caseStatus {
            fields.append(AuditFieldChange(fieldKey: "caseStatus", fieldLabel: "\(vocabulary.projectNoun)状态", oldValue: b.caseStatus.label, newValue: a.caseStatus.label))
        }
        if b.color != a.color || b.customColorHex != a.customColorHex {
            fields.append(AuditFieldChange(fieldKey: "color", fieldLabel: "标识颜色", oldValue: formatProjectColor(b.color, hex: b.customColorHex), newValue: formatProjectColor(a.color, hex: a.customColorHex)))
        }
        if b.caseNumber.trimmedNonEmpty != a.caseNumber.trimmedNonEmpty {
            fields.append(AuditFieldChange(fieldKey: "caseNumber", fieldLabel: vocabulary.codeLabel, oldValue: b.caseNumber.trimmedNonEmpty, newValue: a.caseNumber.trimmedNonEmpty))
        }
        if b.court.trimmedNonEmpty != a.court.trimmedNonEmpty {
            fields.append(AuditFieldChange(fieldKey: "court", fieldLabel: vocabulary.organizationLabel, oldValue: b.court.trimmedNonEmpty, newValue: a.court.trimmedNonEmpty))
        }
        if b.businessProject.trimmedNonEmpty != a.businessProject.trimmedNonEmpty {
            fields.append(AuditFieldChange(fieldKey: "businessProject", fieldLabel: "业务项目", oldValue: b.businessProject.trimmedNonEmpty, newValue: a.businessProject.trimmedNonEmpty))
        }
        if b.causeOfAction.trimmedNonEmpty != a.causeOfAction.trimmedNonEmpty {
            fields.append(AuditFieldChange(fieldKey: "causeOfAction", fieldLabel: "案由", oldValue: b.causeOfAction.trimmedNonEmpty, newValue: a.causeOfAction.trimmedNonEmpty))
        }
        if b.caseSummary.trimmedNonEmpty != a.caseSummary.trimmedNonEmpty {
            fields.append(AuditFieldChange(fieldKey: "caseSummary", fieldLabel: "事由概要", oldValue: b.caseSummary.trimmedNonEmpty, newValue: a.caseSummary.trimmedNonEmpty))
        }
        if b.registrationUnit.trimmedNonEmpty != a.registrationUnit.trimmedNonEmpty || b.registrationUnitClosed != a.registrationUnitClosed {
            fields.append(AuditFieldChange(
                fieldKey: "registrationUnit",
                fieldLabel: "登记单位",
                oldValue: formatRegistrationUnit(b.registrationUnit, closed: b.registrationUnitClosed),
                newValue: formatRegistrationUnit(a.registrationUnit, closed: a.registrationUnitClosed)
            ))
        }
        if b.registrationDate != a.registrationDate {
            fields.append(AuditFieldChange(
                fieldKey: "registrationDate",
                fieldLabel: "登记日期",
                oldValue: b.registrationDate.map { formatDate($0, includesTime: false) },
                newValue: a.registrationDate.map { formatDate($0, includesTime: false) }
            ))
        }
        if b.riskHighlights != a.riskHighlights {
            fields.append(AuditFieldChange(
                fieldKey: "riskHighlights",
                fieldLabel: "风险亮点",
                oldValue: b.riskHighlights.isEmpty ? nil : b.riskHighlights.joined(separator: "、"),
                newValue: a.riskHighlights.isEmpty ? nil : a.riskHighlights.joined(separator: "、")
            ))
        }
        if b.extraNote.trimmedNonEmpty != a.extraNote.trimmedNonEmpty {
            fields.append(AuditFieldChange(fieldKey: "extraNote", fieldLabel: "补充备注", oldValue: b.extraNote.trimmedNonEmpty, newValue: a.extraNote.trimmedNonEmpty))
        }
        if b.folderPath.trimmedNonEmpty != a.folderPath.trimmedNonEmpty {
            fields.append(AuditFieldChange(fieldKey: "folderPath", fieldLabel: "关联卷宗目录", oldValue: b.folderPath.trimmedNonEmpty, newValue: a.folderPath.trimmedNonEmpty))
        }
        if b.parties != a.parties {
            let oldVal = formatParties(b.parties, personNames: personNames)
            let newVal = formatParties(a.parties, personNames: personNames)
            if oldVal != newVal {
                fields.append(AuditFieldChange(
                    fieldKey: "parties",
                    fieldLabel: vocabulary.stakeholderLabel,
                    oldValue: oldVal,
                    newValue: newVal
                ))
            }
        }
        if b.handlers != a.handlers {
            let oldVal = formatHandlers(b.handlers, personNames: personNames)
            let newVal = formatHandlers(a.handlers, personNames: personNames)
            if oldVal != newVal {
                fields.append(AuditFieldChange(
                    fieldKey: "handlers",
                    fieldLabel: "经办人员",
                    oldValue: oldVal,
                    newValue: newVal
                ))
            }
        }
        if b.proceedings != a.proceedings {
            let oldVal = formatProceedings(b.proceedings)
            let newVal = formatProceedings(a.proceedings)
            if oldVal != newVal {
                fields.append(AuditFieldChange(
                    fieldKey: "proceedings",
                    fieldLabel: "审级与程序",
                    oldValue: oldVal,
                    newValue: newVal
                ))
            }
        }
        if b.currentProceedingID != a.currentProceedingID {
            let oldProc = b.currentProceedingID.flatMap { id in b.proceedings.first { $0.id == id } }.map(formatProceedingShort)
            let newProc = a.currentProceedingID.flatMap { id in a.proceedings.first { $0.id == id } }.map(formatProceedingShort)
            if oldProc != newProc {
                fields.append(AuditFieldChange(fieldKey: "currentProceedingID", fieldLabel: "当前审级", oldValue: oldProc, newValue: newProc))
            }
        }
        if b.financials != a.financials {
            let oldVal = formatFinancials(b.financials)
            let newVal = formatFinancials(a.financials)
            if oldVal != newVal {
                fields.append(AuditFieldChange(
                    fieldKey: "financials",
                    fieldLabel: "标的与财务",
                    oldValue: oldVal,
                    newValue: newVal
                ))
            }
        }
        if b.vouchers != a.vouchers {
            var oldVal = formatVouchers(b.vouchers, includeDetails: false)
            var newVal = formatVouchers(a.vouchers, includeDetails: false)
            if oldVal == newVal {
                oldVal = formatVouchers(b.vouchers, includeDetails: true)
                newVal = formatVouchers(a.vouchers, includeDetails: true)
            }
            if oldVal != newVal {
                fields.append(AuditFieldChange(
                    fieldKey: "vouchers",
                    fieldLabel: "财务票据",
                    oldValue: oldVal,
                    newValue: newVal
                ))
            }
        }
        if b.customFields != a.customFields {
            let oldVal = formatCustomFields(b.customFields)
            let newVal = formatCustomFields(a.customFields)
            if oldVal != newVal {
                fields.append(AuditFieldChange(
                    fieldKey: "customFields",
                    fieldLabel: "扩展字段",
                    oldValue: oldVal,
                    newValue: newVal
                ))
            }
        }
        return fields
    }

    private static func projectCreationFields(
        _ p: Project,
        vocabulary: DomainVocabulary,
        personNames: [UUID: String]
    ) -> [AuditFieldChange] {
        var fields: [AuditFieldChange] = [
            AuditFieldChange(fieldKey: "name", fieldLabel: "\(vocabulary.projectNoun)名称", oldValue: nil, newValue: p.name),
            AuditFieldChange(fieldKey: "caseStatus", fieldLabel: "\(vocabulary.projectNoun)状态", oldValue: nil, newValue: p.caseStatus.label),
        ]
        if let archive = p.archiveNumber.trimmedNonEmpty {
            fields.append(AuditFieldChange(fieldKey: "archiveNumber", fieldLabel: "档案号", oldValue: nil, newValue: archive))
        }
        if let code = p.effectiveCaseNumber {
            fields.append(AuditFieldChange(fieldKey: "caseNumber", fieldLabel: vocabulary.codeLabel, oldValue: nil, newValue: code))
        }
        if let partiesText = formatParties(p.parties, personNames: personNames) {
            fields.append(AuditFieldChange(fieldKey: "parties", fieldLabel: vocabulary.stakeholderLabel, oldValue: nil, newValue: partiesText))
        }
        if let vouchersText = formatVouchers(p.vouchers, includeDetails: false) {
            fields.append(AuditFieldChange(fieldKey: "vouchers", fieldLabel: "财务票据", oldValue: nil, newValue: vouchersText))
        }
        return fields
    }

    private static func projectDeletionFields(_ p: Project, vocabulary: DomainVocabulary) -> [AuditFieldChange] {
        var fields: [AuditFieldChange] = [
            AuditFieldChange(fieldKey: "name", fieldLabel: "\(vocabulary.projectNoun)名称", oldValue: p.name, newValue: nil),
        ]
        if let code = p.effectiveCaseNumber {
            fields.append(AuditFieldChange(fieldKey: "caseNumber", fieldLabel: vocabulary.codeLabel, oldValue: code, newValue: nil))
        }
        return fields
    }

    private static func diffNode(
        before b: Node,
        after a: Node,
        vocabulary: DomainVocabulary,
        projectNames: [UUID: String],
        nodeTitles: [UUID: String],
        proceedingLabels: [UUID: String]
    ) -> [AuditFieldChange] {
        var fields: [AuditFieldChange] = []
        let involvesStatutory = (b.deadlineKind == .statutory || a.deadlineKind == .statutory)

        if b.title != a.title {
            fields.append(AuditFieldChange(fieldKey: "title", fieldLabel: "节点名称", oldValue: b.title, newValue: a.title))
        }
        if b.projectID != a.projectID {
            fields.append(AuditFieldChange(
                fieldKey: "projectID",
                fieldLabel: "所属\(vocabulary.projectNoun)",
                oldValue: projectNames[b.projectID],
                newValue: projectNames[a.projectID]
            ))
        }
        if b.kind != a.kind {
            fields.append(AuditFieldChange(fieldKey: "kind", fieldLabel: "节点类型", oldValue: b.kind.label, newValue: a.kind.label))
        }
        if b.status != a.status {
            fields.append(AuditFieldChange(
                fieldKey: "status",
                fieldLabel: "状态",
                oldValue: b.status.label,
                newValue: a.status.label,
                isCriticalRiskField: involvesStatutory
            ))
        }
        if b.deadlineKind != a.deadlineKind {
            fields.append(AuditFieldChange(
                fieldKey: "deadlineKind",
                fieldLabel: "期限性质",
                oldValue: vocabulary.deadlineLabel(for: b.deadlineKind),
                newValue: vocabulary.deadlineLabel(for: a.deadlineKind),
                isCriticalRiskField: true
            ))
        }
        if b.start != a.start || b.end != a.end || b.includesTime != a.includesTime {
            fields.append(AuditFieldChange(
                fieldKey: "schedule",
                fieldLabel: "起止时间",
                oldValue: formatNodeSchedule(b),
                newValue: formatNodeSchedule(a),
                isCriticalRiskField: involvesStatutory
            ))
        }
        if b.parentID != a.parentID {
            fields.append(AuditFieldChange(
                fieldKey: "parentID",
                fieldLabel: "父节点",
                oldValue: b.parentID.flatMap { nodeTitles[$0] },
                newValue: a.parentID.flatMap { nodeTitles[$0] }
            ))
        }
        if b.proceedingID != a.proceedingID {
            fields.append(AuditFieldChange(
                fieldKey: "proceedingID",
                fieldLabel: "所属审级",
                oldValue: b.proceedingID.flatMap { proceedingLabels[$0] },
                newValue: a.proceedingID.flatMap { proceedingLabels[$0] }
            ))
        }
        if b.scopeSummary.trimmedNonEmpty != a.scopeSummary.trimmedNonEmpty {
            fields.append(AuditFieldChange(
                fieldKey: "scopeSummary",
                fieldLabel: "要点摘要",
                oldValue: b.scopeSummary.trimmedNonEmpty,
                newValue: a.scopeSummary.trimmedNonEmpty
            ))
        }
        if b.notes.trimmedNonEmpty != a.notes.trimmedNonEmpty {
            fields.append(AuditFieldChange(
                fieldKey: "notes",
                fieldLabel: "备注",
                oldValue: b.notes.trimmedNonEmpty,
                newValue: a.notes.trimmedNonEmpty
            ))
        }
        if b.amount != a.amount || b.paymentDirection != a.paymentDirection {
            fields.append(AuditFieldChange(
                fieldKey: "amount",
                fieldLabel: "款项金额",
                oldValue: formatNodeAmount(b.amount, direction: b.paymentDirection),
                newValue: formatNodeAmount(a.amount, direction: a.paymentDirection)
            ))
        }
        if b.progress != a.progress {
            fields.append(AuditFieldChange(
                fieldKey: "progress",
                fieldLabel: "进度",
                oldValue: b.progress.map { "\(Int(($0 * 100).rounded()))%" },
                newValue: a.progress.map { "\(Int(($0 * 100).rounded()))%" }
            ))
        }
        if (b.tags ?? []) != (a.tags ?? []) {
            let oldTags = (b.tags ?? []).isEmpty ? nil : (b.tags ?? []).joined(separator: "、")
            let newTags = (a.tags ?? []).isEmpty ? nil : (a.tags ?? []).joined(separator: "、")
            fields.append(AuditFieldChange(fieldKey: "tags", fieldLabel: "标签", oldValue: oldTags, newValue: newTags))
        }
        if b.checklist != a.checklist {
            fields.append(diffChecklist(before: b.checklist, after: a.checklist))
        }
        if b.reminders != a.reminders {
            fields.append(diffReminders(before: b.reminders, after: a.reminders))
        }
        if b.attachments != a.attachments {
            var oldVal = formatAttachments(b.attachments, vocabulary: vocabulary, includePathHint: false)
            var newVal = formatAttachments(a.attachments, vocabulary: vocabulary, includePathHint: false)
            if oldVal == newVal {
                oldVal = formatAttachments(b.attachments, vocabulary: vocabulary, includePathHint: true)
                newVal = formatAttachments(a.attachments, vocabulary: vocabulary, includePathHint: true)
            }
            if oldVal != newVal {
                fields.append(AuditFieldChange(
                    fieldKey: "attachments",
                    fieldLabel: "卷宗附件",
                    oldValue: oldVal,
                    newValue: newVal
                ))
            }
        }
        if b.documentLinks != a.documentLinks {
            let oldVal = formatDocumentLinks(b.documentLinks)
            let newVal = formatDocumentLinks(a.documentLinks)
            if oldVal != newVal {
                fields.append(AuditFieldChange(
                    fieldKey: "documentLinks",
                    fieldLabel: "文档外链",
                    oldValue: oldVal,
                    newValue: newVal
                ))
            }
        }
        if b.customFields != a.customFields {
            let oldVal = formatCustomFields(b.customFields)
            let newVal = formatCustomFields(a.customFields)
            if oldVal != newVal {
                fields.append(AuditFieldChange(
                    fieldKey: "customFields",
                    fieldLabel: "扩展字段",
                    oldValue: oldVal,
                    newValue: newVal
                ))
            }
        }
        return fields
    }

    private static func nodeCreationFields(_ n: Node, vocabulary: DomainVocabulary) -> [AuditFieldChange] {
        var fields: [AuditFieldChange] = [
            AuditFieldChange(fieldKey: "title", fieldLabel: "节点名称", oldValue: nil, newValue: n.title),
            AuditFieldChange(fieldKey: "kind", fieldLabel: "节点类型", oldValue: nil, newValue: n.kind.label),
            AuditFieldChange(fieldKey: "status", fieldLabel: "状态", oldValue: nil, newValue: n.status.label),
            AuditFieldChange(
                fieldKey: "deadlineKind",
                fieldLabel: "期限性质",
                oldValue: nil,
                newValue: vocabulary.deadlineLabel(for: n.deadlineKind),
                isCriticalRiskField: n.deadlineKind == .statutory
            ),
            AuditFieldChange(
                fieldKey: "schedule",
                fieldLabel: "起止时间",
                oldValue: nil,
                newValue: formatNodeSchedule(n),
                isCriticalRiskField: n.deadlineKind == .statutory
            ),
        ]
        if let amountText = formatNodeAmount(n.amount, direction: n.paymentDirection) {
            fields.append(AuditFieldChange(fieldKey: "amount", fieldLabel: "款项金额", oldValue: nil, newValue: amountText))
        }
        return fields
    }

    private static func nodeDeletionFields(_ n: Node, vocabulary: DomainVocabulary) -> [AuditFieldChange] {
        [
            AuditFieldChange(fieldKey: "title", fieldLabel: "节点名称", oldValue: n.title, newValue: nil),
            AuditFieldChange(
                fieldKey: "deadlineKind",
                fieldLabel: "期限性质",
                oldValue: vocabulary.deadlineLabel(for: n.deadlineKind),
                newValue: nil,
                isCriticalRiskField: n.deadlineKind == .statutory
            ),
            AuditFieldChange(
                fieldKey: "schedule",
                fieldLabel: "起止时间",
                oldValue: formatNodeSchedule(n),
                newValue: nil,
                isCriticalRiskField: n.deadlineKind == .statutory
            ),
        ]
    }

    private static func diffChecklist(before b: [ChecklistItem], after a: [ChecklistItem]) -> AuditFieldChange {
        let bDone = b.filter(\.isDone).count
        let aDone = a.filter(\.isDone).count
        let bByID = Dictionary(b.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let aByID = Dictionary(a.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var notes: [String] = []
        for item in a where bByID[item.id] == nil {
            notes.append("新增「\(item.title)」")
        }
        for item in b where aByID[item.id] == nil {
            notes.append("移除「\(item.title)」")
        }
        for item in a {
            if let old = bByID[item.id], old.isDone != item.isDone {
                notes.append("\(item.isDone ? "完成" : "取消完成")「\(item.title)」")
            } else if let old = bByID[item.id], old.title != item.title {
                notes.append("重命名「\(old.title)」→「\(item.title)」")
            }
        }
        let oldSummary = b.isEmpty ? "无清单" : "\(bDone)/\(b.count) 已完成"
        let newBase = a.isEmpty ? "无清单" : "\(aDone)/\(a.count) 已完成"
        let newSummary = notes.isEmpty ? newBase : "\(newBase)（\(notes.prefix(3).joined(separator: "；"))）"
        return AuditFieldChange(fieldKey: "checklist", fieldLabel: "核对清单", oldValue: oldSummary, newValue: newSummary)
    }

    private static func diffReminders(before b: [ReminderRule], after a: [ReminderRule]) -> AuditFieldChange {
        let isOnlySnoozeOrDismiss: Bool = {
            guard b.count == a.count else { return false }
            let bByID = Dictionary(b.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for ruleA in a {
                guard let ruleB = bByID[ruleA.id],
                      ruleB.schedule == ruleA.schedule,
                      ruleB.urgency == ruleA.urgency,
                      ruleB.message == ruleA.message else {
                    return false
                }
            }
            return true
        }()

        func formatRules(_ list: [ReminderRule]) -> String? {
            guard !list.isEmpty else { return nil }
            let dismissedCount = list.filter(\.isDismissed).count
            let snoozedCount = list.filter { $0.snoozedUntil != nil }.count
            let labels = list.prefix(3).map { "\($0.shortOffsetLabel)·\($0.message)" }.joined(separator: "；")
            var suffix = ""
            if dismissedCount > 0 || snoozedCount > 0 {
                suffix = "（已确认 \(dismissedCount) / 推迟 \(snoozedCount)）"
            }
            let head = list.count > 3 ? "共 \(list.count) 条：\(labels)…" : "共 \(list.count) 条：\(labels)"
            return head + suffix
        }

        return AuditFieldChange(
            fieldKey: "reminders",
            fieldLabel: "提醒规则",
            oldValue: formatRules(b),
            newValue: formatRules(a),
            isSecondarySystemDetail: isOnlySnoozeOrDismiss
        )
    }

    // MARK: - Formatting Helpers

    static func formatDate(_ date: Date, includesTime: Bool) -> String {
        let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let y = comps.year ?? 0
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        if includesTime {
            return String(format: "%04d-%02d-%02d %02d:%02d", y, m, d, comps.hour ?? 0, comps.minute ?? 0)
        }
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    static func formatCurrency(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        let numberText = formatter.string(from: NSNumber(value: value)) ?? String(format: "%.2f", value)
        return "¥\(numberText)"
    }

    private static func formatNodeSchedule(_ node: Node) -> String {
        let startStr = formatDate(node.start, includesTime: node.includesTime)
        let endStr = formatDate(node.end, includesTime: node.includesTime)
        return startStr == endStr ? startStr : "\(startStr) → \(endStr)"
    }

    private static func formatNodeAmount(_ amount: Double?, direction: PaymentDirection?) -> String? {
        guard amount != nil || direction != nil else { return nil }
        var parts: [String] = []
        if let direction { parts.append(direction.label) }
        if let amount { parts.append(formatCurrency(amount)) }
        return parts.joined(separator: " ")
    }

    private static func formatProjectColor(_ color: ProjectColor, hex: String?) -> String {
        if color == .custom, let hex = hex.trimmedNonEmpty {
            return "\(color.label)（\(hex)）"
        }
        return color.label
    }

    private static func formatRegistrationUnit(_ unit: String?, closed: Bool) -> String? {
        guard let text = unit.trimmedNonEmpty else { return nil }
        return closed ? "\(text)（已注销）" : text
    }

    private static func formatParties(_ parties: [PartyReference], personNames: [UUID: String]) -> String? {
        guard !parties.isEmpty else { return nil }
        return parties.map { ref in
            var parts: [String] = []
            if let side = ref.side { parts.append(side.label) }
            if let role = ref.role { parts.append(role.label) }
            parts.append(personNames[ref.personId] ?? "未知人员")
            return parts.joined(separator: " ")
        }.joined(separator: "；")
    }

    private static func formatHandlers(_ handlers: [CaseHandlerReference], personNames: [UUID: String]) -> String? {
        guard !handlers.isEmpty else { return nil }
        return handlers.map { h in
            let name = personNames[h.personId] ?? "未知人员"
            var text = "\(h.role.label) \(name)"
            var details: [String] = []
            if let repID = h.representedPartyPersonId, let repName = personNames[repID] {
                details.append("代理 \(repName)")
            }
            if let note = h.note.trimmedNonEmpty {
                details.append(note)
            }
            if !details.isEmpty {
                text += "（\(details.joined(separator: "；"))）"
            }
            return text
        }.joined(separator: "；")
    }

    private static func formatProceedingShort(_ proc: CaseProceeding) -> String {
        var parts = [proc.stage.label]
        if let cn = proc.caseNumber.trimmedNonEmpty { parts.append(cn) }
        if let court = proc.court.trimmedNonEmpty { parts.append(court) }
        return parts.joined(separator: " · ")
    }

    private static func formatProceedingDetail(_ proc: CaseProceeding) -> String {
        var parts = [proc.stage.label]
        if let cn = proc.caseNumber.trimmedNonEmpty { parts.append(cn) }
        if let court = proc.court.trimmedNonEmpty { parts.append(court) }
        if let filing = proc.filingDate { parts.append("立案 \(formatDate(filing, includesTime: false))") }
        if let closed = proc.closedDate { parts.append("结案 \(formatDate(closed, includesTime: false))") }
        if let method = proc.closureMethod { parts.append("结案方式：\(method.label)") }
        if let note = proc.note.trimmedNonEmpty { parts.append("备注：\(note)") }
        return parts.joined(separator: " · ")
    }

    private static func formatProceedings(_ proceedings: [CaseProceeding]) -> String? {
        guard !proceedings.isEmpty else { return nil }
        return proceedings.map(formatProceedingDetail).joined(separator: "；")
    }

    private static func formatFinancials(_ financials: CaseFinancials?) -> String? {
        guard let fin = financials, !fin.isEmpty else { return nil }
        var parts: [String] = []
        if let dir = fin.direction { parts.append(dir.label) }
        if let claim = fin.claimAmount { parts.append("标的 \(formatCurrency(claim))") }
        if let frozen = fin.frozenAmount { parts.append("保全 \(formatCurrency(frozen))") }
        if let fulfilled = fin.fulfilledAmount { parts.append("已履行 \(formatCurrency(fulfilled))") }
        if let fee = fin.attorneyFeeNote.trimmedNonEmpty { parts.append("律师费 \(fee)") }
        return parts.isEmpty ? nil : parts.joined(separator: "，")
    }

    private static func formatVouchers(_ vouchers: [FinancialVoucher], includeDetails: Bool) -> String? {
        guard !vouchers.isEmpty else { return nil }
        let total = vouchers.reduce(0.0) { sum, voucher in
            guard voucher.amount.isFinite, voucher.amount >= 0 else { return sum }
            return sum + voucher.amount
        }
        let fulfilled = vouchers.reduce(0.0) { sum, voucher in
            guard voucher.countsTowardFulfilled, voucher.amount.isFinite, voucher.amount >= 0 else { return sum }
            return sum + voucher.amount
        }
        var summary = "共 \(vouchers.count) 张，合计 \(formatCurrency(total))"
        if abs(fulfilled - total) > 0.005 {
            summary += "（计入履行 \(formatCurrency(fulfilled))）"
        }
        guard includeDetails else { return summary }
        let details = vouchers.map { voucher -> String in
            var parts = [voucher.kind.label, "\(voucher.direction.label) \(formatCurrency(voucher.amount))"]
            if let num = voucher.voucherNumber.trimmedNonEmpty { parts.append("#\(num)") }
            if let cp = voucher.counterpartyName.trimmedNonEmpty { parts.append(cp) }
            if !voucher.countsTowardFulfilled { parts.append("不计履行") }
            if let note = voucher.note.trimmedNonEmpty { parts.append(note) }
            return parts.joined(separator: " ")
        }.joined(separator: "；")
        return "\(summary)：\(details)"
    }

    private static func attachmentPathHint(_ rawPath: String) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let url = URL(fileURLWithPath: trimmed)
        let file = url.lastPathComponent
        let parent = url.deletingLastPathComponent().lastPathComponent
        if !parent.isEmpty && parent != "/" {
            return " <\(parent)/\(file)>"
        }
        return file.isEmpty ? "" : " <\(file)>"
    }

    private static func formatAttachments(
        _ attachments: [DocumentAttachment],
        vocabulary: DomainVocabulary,
        includePathHint: Bool
    ) -> String? {
        guard !attachments.isEmpty else { return nil }
        return attachments.map { att in
            var text = "[\(vocabulary.documentLabel(for: att.category))] \(att.displayName)"
            if let note = att.note.trimmedNonEmpty {
                text += "（\(note)）"
            }
            if includePathHint {
                text += attachmentPathHint(att.lastKnownPath)
            }
            return text
        }.joined(separator: "、")
    }

    private static func formatDocumentLinks(_ links: [DocumentLink]) -> String? {
        guard !links.isEmpty else { return nil }
        return links.map { link in
            let stripped = link.urlString
                .replacingOccurrences(of: "https://", with: "")
                .replacingOccurrences(of: "http://", with: "")
            let shortURL = stripped.count > 48 ? "\(stripped.prefix(45))…" : stripped
            var text = shortURL.isEmpty ? link.name : "\(link.name) [\(shortURL)]"
            if let note = link.note.trimmedNonEmpty {
                text += "（\(note)）"
            }
            return text
        }.joined(separator: "、")
    }

    private static func formatCustomFields(_ dict: [String: String]?) -> String? {
        guard let dict, !dict.isEmpty else { return nil }
        return dict.keys.sorted().map { "\($0)=\(dict[$0] ?? "")" }.joined(separator: "；")
    }

    // MARK: - Summary Generator

    private static func buildSummary(
        source: AuditActionSource,
        changes: [AuditEntityChange],
        afterTemplate: WorkspaceTemplate,
        vocabulary: DomainVocabulary
    ) -> String {
        let projectChange = changes.first { $0.entityType == .project }
        let nodeChanges = changes.filter { $0.entityType == .node }
        let firstNode = nodeChanges.first
        let personChange = changes.first { $0.entityType == .person }
        let relChange = changes.first { $0.entityType == .personRelation }
        let linkChange = changes.first { $0.entityType == .nodeLink }
        let groupChange = changes.first { $0.entityType == .caseGroup }

        func fieldSummarySuffix(_ fields: [AuditFieldChange]) -> String {
            let labels = fields.filter { !$0.isSecondarySystemDetail }.map(\.fieldLabel)
            guard !labels.isEmpty, labels.count <= 3 else { return "" }
            return "（修改 \(labels.joined(separator: "、"))）"
        }

        switch source {
        case .createProject:
            return "新建\(vocabulary.projectNoun)「\(projectChange?.entityTitleSnapshot ?? "未命名")」"
        case .editProject:
            let name = projectChange?.entityTitleSnapshot ?? "未知\(vocabulary.projectNoun)"
            let suffix = projectChange.map { fieldSummarySuffix($0.fieldChanges) } ?? ""
            return "编辑\(vocabulary.projectNoun)「\(name)」\(suffix)"
        case .swapPartySides:
            return "互换\(vocabulary.projectNoun)「\(projectChange?.entityTitleSnapshot ?? "")」我方/对方阵营"
        case .archiveProject:
            return "结案归档\(vocabulary.projectNoun)「\(projectChange?.entityTitleSnapshot ?? "")」"
        case .unarchiveProject:
            return "恢复在办\(vocabulary.projectNoun)「\(projectChange?.entityTitleSnapshot ?? "")」"
        case .deleteProject:
            return "删除\(vocabulary.projectNoun)「\(projectChange?.entityTitleSnapshot ?? "")」"
        case .createNode:
            return "新建节点「\(firstNode?.entityTitleSnapshot ?? "未命名")」"
        case .createChildNode:
            return "新建子节点「\(firstNode?.entityTitleSnapshot ?? "未命名")」"
        case .editNode:
            let title = firstNode?.entityTitleSnapshot ?? "节点"
            let suffix = firstNode.map { fieldSummarySuffix($0.fieldChanges) } ?? ""
            return "编辑节点「\(title)」\(suffix)"
        case .rescheduleNode:
            return "调整节点「\(firstNode?.entityTitleSnapshot ?? "节点")」排期"
        case .setNodeStatus:
            let title = firstNode?.entityTitleSnapshot ?? "节点"
            let newStatus = firstNode?.fieldChanges.first { $0.fieldKey == "status" }?.newValue
            if let newStatus {
                return "变更节点「\(title)」状态为「\(newStatus)」"
            }
            return "变更节点「\(title)」状态"
        case .batchSetStatus:
            return "批量更新 \(nodeChanges.count) 个节点状态"
        case .batchShiftDates:
            return "批量调整 \(nodeChanges.count) 个节点排期"
        case .batchDeleteNodes:
            return "批量删除 \(nodeChanges.count) 个节点"
        case .generateInstallments:
            return "批量生成 \(nodeChanges.count) 期分期履行节点"
        case .deleteNode:
            return "删除节点「\(firstNode?.entityTitleSnapshot ?? "")」"
        case .checklistChange:
            return "更新节点「\(firstNode?.entityTitleSnapshot ?? "")」核对清单"
        case .reminderChange:
            return "更新节点「\(firstNode?.entityTitleSnapshot ?? "")」提醒规则"
        case .attachmentChange:
            return "更新节点「\(firstNode?.entityTitleSnapshot ?? "")」卷宗附件"
        case .documentLinkChange:
            return "更新节点「\(firstNode?.entityTitleSnapshot ?? "")」文档外链"
        case .createPerson:
            return "新建人员「\(personChange?.entityTitleSnapshot ?? "")」"
        case .editPerson:
            return "编辑人员「\(personChange?.entityTitleSnapshot ?? "")」"
        case .mergePerson:
            return "合并重复人员「\(personChange?.entityTitleSnapshot ?? "")」"
        case .deletePerson:
            return "删除人员「\(personChange?.entityTitleSnapshot ?? "")」"
        case .createRelation:
            return "建立人员关系「\(relChange?.entityTitleSnapshot ?? "")」"
        case .deleteRelation:
            return "移除人员关系「\(relChange?.entityTitleSnapshot ?? "")」"
        case .createNodeLink:
            return "建立关联连线「\(linkChange?.entityTitleSnapshot ?? "")」"
        case .editNodeLink:
            return "编辑关联连线「\(linkChange?.entityTitleSnapshot ?? "")」"
        case .deleteNodeLink:
            return "移除关联连线「\(linkChange?.entityTitleSnapshot ?? "")」"
        case .resolveAlert:
            return "处理跨案联动提醒"
        case .saveCaseGroup:
            return "保存聚焦\(vocabulary.projectNoun)组「\(groupChange?.entityTitleSnapshot ?? "")」"
        case .deleteCaseGroup:
            return "删除聚焦\(vocabulary.projectNoun)组「\(groupChange?.entityTitleSnapshot ?? "")」"
        case .switchTemplate:
            return "切换工作区模板为「\(afterTemplate.title)」"
        case .importLedger:
            let pCount = changes.filter { $0.entityType == .project }.count
            return "导入案件台账（涉及 \(pCount) 个\(vocabulary.projectNoun)）"
        case .importBackup:
            return "导入备份恢复工作区"
        case .aiDocumentIngest:
            let pCount = changes.filter { $0.entityType == .project }.count
            let nCount = nodeChanges.count
            var parts: [String] = []
            if pCount > 0 { parts.append("\(pCount) 个\(vocabulary.projectNoun)") }
            if nCount > 0 { parts.append("\(nCount) 个节点") }
            if parts.isEmpty {
                return "AI 智能识别入库"
            }
            return "AI 智能识别入库（\(parts.joined(separator: "、"))）"
        case .loadDemo:
            return "载入行业示范数据"
        case .resetWorkspace:
            return "重置为空白工作区"
        case .undo:
            return "撤销上一步操作"
        case .redo:
            return "重做上一步操作"
        case .selectiveRevert:
            return "选择性还原历史变动"
        case .schemaMigration:
            return "升级工作区数据结构"
        case .safetyRecoveryBaseline:
            return "建立安全基线快照"
        }
    }
}

// MARK: - 选择性还原预检与执行引擎

enum AuditRevertError: LocalizedError, Equatable, Sendable {
    case entryRedacted
    case bulkOperationNotRevertible
    case missingRevertPayload
    case missingParentProject(projectName: String, projectNoun: String)
    case missingLinkEndpoints
    case dependencyCycleConflict
    case alreadyAtTargetState
    case corruptPayload(String)

    var errorDescription: String? {
        switch self {
        case .entryRedacted:
            return "该条记录已完成脱敏清除，无法还原历史内容。"
        case .bulkOperationNotRevertible:
            return "批量导入或工作区级重置不支持单步选择性还原，请从每日安全备份恢复。"
        case .missingRevertPayload:
            return "该条记录缺少完整还原快照（可能超出单次事务体积上限），无法自动还原。"
        case .missingParentProject(let projectName, let projectNoun):
            return "所属\(projectNoun)「\(projectName)」当前不存在，请先还原该\(projectNoun)后再恢复其下属节点。"
        case .missingLinkEndpoints:
            return "关联连线的一端或两端节点已不存在，无法恢复该连线。"
        case .dependencyCycleConflict:
            return "恢复该先决依赖连线会与现有层级或依赖形成闭环冲突，已阻止还原。"
        case .alreadyAtTargetState:
            return "当前工作区数据已与还原前状态一致，无需再次还原。"
        case .corruptPayload(let detail):
            return "审计快照数据损坏，无法还原：\(detail)"
        }
    }
}

struct AuditRevertPlanOutcome: Equatable, Sendable {
    var updatedData: AppData
    var warnings: [String]
    var summary: String
}

enum AuditRevertEngine {
    static func preflightAndApply(
        entry: AuditLogEntry,
        currentData: AppData,
        vocabulary: DomainVocabulary
    ) -> Result<AuditRevertPlanOutcome, AuditRevertError> {
        guard !entry.isRedacted else {
            return .failure(.entryRedacted)
        }
        guard !entry.source.isBulkWorkspaceReplace else {
            return .failure(.bulkOperationNotRevertible)
        }
        guard entry.changes.contains(where: { $0.beforeJSON != nil || $0.afterJSON != nil }) else {
            return .failure(.missingRevertPayload)
        }

        var updatedData = currentData
        var warnings: [String] = []

        do {
            if entry.source == .deletePerson {
                try applyDeletePersonSurgicalRevert(
                    entry: entry,
                    updatedData: &updatedData,
                    warnings: &warnings
                )
            } else if entry.source == .mergePerson {
                try applyMergePersonSurgicalRevert(
                    entry: entry,
                    updatedData: &updatedData,
                    vocabulary: vocabulary,
                    warnings: &warnings
                )
            } else {
                if let failure = try applyGeneralRevert(
                    entry: entry,
                    updatedData: &updatedData,
                    vocabulary: vocabulary,
                    warnings: &warnings
                ) {
                    return .failure(failure)
                }
            }
        } catch let revertError as AuditRevertError {
            return .failure(revertError)
        } catch {
            return .failure(.corruptPayload(error.localizedDescription))
        }

        if entry.source == .aiDocumentIngest {
            updatedData.ingestedDocuments.removeAll { $0.auditEntryID == entry.id }
        }

        updatedData = updatedData.sanitized()

        guard AppDataDiffEngine.diff(
            before: currentData,
            after: updatedData,
            source: .selectiveRevert,
            vocabulary: vocabulary
        ) != nil else {
            return .failure(.alreadyAtTargetState)
        }

        return .success(AuditRevertPlanOutcome(
            updatedData: updatedData,
            warnings: warnings,
            summary: "还原变动：\(entry.summary)"
        ))
    }

    // MARK: - Surgical DeletePerson Revert

    private static func applyDeletePersonSurgicalRevert(
        entry: AuditLogEntry,
        updatedData: inout AppData,
        warnings: inout [String]
    ) throws {
        var restoredPersonIDs: Set<UUID> = []

        for change in entry.changes where change.entityType == .person && change.changeKind == .deleted {
            guard let json = change.beforeJSON else { throw AuditRevertError.missingRevertPayload }
            let person = try AuditSnapshotCodec.decode(Person.self, from: json)
            if !updatedData.persons.contains(where: { $0.id == person.id }) {
                updatedData.persons.append(person)
            }
            restoredPersonIDs.insert(person.id)
        }

        let validPersonIDs = Set(updatedData.persons.map(\.id))
        var skippedRelations = 0
        for change in entry.changes where change.entityType == .personRelation && change.changeKind == .deleted {
            guard let json = change.beforeJSON else { continue }
            let rel = try AuditSnapshotCodec.decode(PersonRelation.self, from: json)
            guard validPersonIDs.contains(rel.fromId) && validPersonIDs.contains(rel.toId) else {
                skippedRelations += 1
                continue
            }
            if !updatedData.personRelations.contains(where: { $0.id == rel.id }) {
                updatedData.personRelations.append(rel)
            }
        }
        if skippedRelations > 0 {
            warnings.append("有 \(skippedRelations) 条人员关系因对方人员已不存在而跳过恢复")
        }

        // 仅外科手术式恢复被删人员在现存案件中的当事人/经办人引用及代理绑定，绝不覆盖案件当前其余字段。
        for change in entry.changes where change.entityType == .project && change.changeKind == .updated {
            guard let json = change.beforeJSON else { continue }
            let beforeProject = try AuditSnapshotCodec.decode(Project.self, from: json)
            guard let liveIdx = updatedData.projects.firstIndex(where: { $0.id == beforeProject.id }) else {
                warnings.append("案件「\(change.entityTitleSnapshot)」已不存在，未能恢复人员关联")
                continue
            }

            var liveProject = updatedData.projects[liveIdx]
            for party in beforeProject.parties where restoredPersonIDs.contains(party.personId) {
                if !liveProject.parties.contains(where: { $0.personId == party.personId }) {
                    liveProject.parties.append(party)
                }
            }

            for handler in beforeProject.handlers where restoredPersonIDs.contains(handler.personId) {
                let alreadyExists = liveProject.handlers.contains {
                    $0.personId == handler.personId && $0.role == handler.role
                }
                if !alreadyExists {
                    var candidate = handler
                    if let repID = candidate.representedPartyPersonId {
                        let matchingParty = liveProject.parties.first { $0.personId == repID }
                        if let matchingParty, CaseSideSync.canRepresent(role: candidate.role, partySide: matchingParty.side) {
                            // keep repID
                        } else {
                            candidate.representedPartyPersonId = nil
                        }
                    }
                    liveProject.handlers.append(candidate)
                }
            }

            // 恢复既有在场律师对已恢复当事人的 representedPartyPersonId 绑定（仅当当前为 nil 且阵营兼容时）
            for hIdx in liveProject.handlers.indices where liveProject.handlers[hIdx].representedPartyPersonId == nil {
                let liveHandler = liveProject.handlers[hIdx]
                if let beforeMatch = beforeProject.handlers.first(where: {
                    $0.personId == liveHandler.personId && $0.role == liveHandler.role
                }),
                   let repID = beforeMatch.representedPartyPersonId,
                   restoredPersonIDs.contains(repID),
                   let partyRef = liveProject.parties.first(where: { $0.personId == repID }),
                   CaseSideSync.canRepresent(role: liveHandler.role, partySide: partyRef.side) {
                    liveProject.handlers[hIdx].representedPartyPersonId = repID
                }
            }

            updatedData.projects[liveIdx] = liveProject
        }
    }

    // MARK: - Surgical MergePerson Revert

    private static func applyMergePersonSurgicalRevert(
        entry: AuditLogEntry,
        updatedData: inout AppData,
        vocabulary: DomainVocabulary,
        warnings: inout [String]
    ) throws {
        // 1. 恢复被合并删除的源人员（source Person）
        var restoredSourcePersonIDs: Set<UUID> = []
        for change in entry.changes where change.entityType == .person && change.changeKind == .deleted {
            guard let json = change.beforeJSON else { throw AuditRevertError.missingRevertPayload }
            let person = try AuditSnapshotCodec.decode(Person.self, from: json)
            if !updatedData.persons.contains(where: { $0.id == person.id }) {
                updatedData.persons.append(person)
            }
            restoredSourcePersonIDs.insert(person.id)
        }

        // 2. 目标人员（target Person）若仍存在，对其标量字段与 aliases 做三路合并；若已被后续删除则告警且不复活。
        var targetPersonID: UUID?
        for change in entry.changes where change.entityType == .person && change.changeKind == .updated {
            guard let beforeJSON = change.beforeJSON else { throw AuditRevertError.missingRevertPayload }
            let beforePerson = try AuditSnapshotCodec.decode(Person.self, from: beforeJSON)
            targetPersonID = beforePerson.id
            guard let liveIdx = updatedData.persons.firstIndex(where: { $0.id == beforePerson.id }) else {
                warnings.append("目标人员「\(change.entityTitleSnapshot)」在此合并之后已被删除，已跳过恢复其合并前资料")
                continue
            }
            if let afterJSON = change.afterJSON {
                let afterPerson = try AuditSnapshotCodec.decode(Person.self, from: afterJSON)
                let livePerson = updatedData.persons[liveIdx]
                var merged = livePerson
                mergeField(\.name, label: "姓名", before: beforePerson, after: afterPerson, live: livePerson, into: &merged, entityTitle: change.entityTitleSnapshot, warnings: &warnings)
                mergeField(\.kind, label: "主体类型", before: beforePerson, after: afterPerson, live: livePerson, into: &merged, entityTitle: change.entityTitleSnapshot, warnings: &warnings)
                mergeField(\.phone, label: "电话", before: beforePerson, after: afterPerson, live: livePerson, into: &merged, entityTitle: change.entityTitleSnapshot, warnings: &warnings)
                mergeField(\.note, label: "备注", before: beforePerson, after: afterPerson, live: livePerson, into: &merged, entityTitle: change.entityTitleSnapshot, warnings: &warnings)
                mergeField(\.lawFirm, label: "所属律所", before: beforePerson, after: afterPerson, live: livePerson, into: &merged, entityTitle: change.entityTitleSnapshot, warnings: &warnings)

                if beforePerson.aliases != afterPerson.aliases {
                    let normalize: (String) -> String = {
                        $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    }
                    let beforeKeys = Set(beforePerson.aliases.map(normalize))
                    let afterKeys = Set(afterPerson.aliases.map(normalize))
                    let addedByMergeKeys = afterKeys.subtracting(beforeKeys)
                    merged.aliases = livePerson.aliases.filter { !addedByMergeKeys.contains(normalize($0)) }
                }
                updatedData.persons[liveIdx] = merged
            } else {
                updatedData.persons[liveIdx] = beforePerson
            }
        }

        // 若目标人员元数据未发生变更（未生成 .updated person change），尝试从关系或案件快照推断 targetPersonID
        if targetPersonID == nil {
            for change in entry.changes where change.entityType == .personRelation && change.changeKind == .updated {
                guard let bJSON = change.beforeJSON, let aJSON = change.afterJSON else { continue }
                let bRel = try AuditSnapshotCodec.decode(PersonRelation.self, from: bJSON)
                let aRel = try AuditSnapshotCodec.decode(PersonRelation.self, from: aJSON)
                if restoredSourcePersonIDs.contains(bRel.fromId), !restoredSourcePersonIDs.contains(aRel.fromId) {
                    targetPersonID = aRel.fromId
                    break
                }
                if restoredSourcePersonIDs.contains(bRel.toId), !restoredSourcePersonIDs.contains(aRel.toId) {
                    targetPersonID = aRel.toId
                    break
                }
            }
        }
        if targetPersonID == nil {
            for change in entry.changes where change.entityType == .project && change.changeKind == .updated {
                guard let bJSON = change.beforeJSON, let aJSON = change.afterJSON else { continue }
                let bProj = try AuditSnapshotCodec.decode(Project.self, from: bJSON)
                let aProj = try AuditSnapshotCodec.decode(Project.self, from: aJSON)
                let bPartyIDs = Set(bProj.parties.map(\.personId))
                if let migratedParty = aProj.parties.first(where: { !bPartyIDs.contains($0.personId) }) {
                    targetPersonID = migratedParty.personId
                    break
                }
                let bHandlerIDs = Set(bProj.handlers.map(\.personId))
                if let migratedHandler = aProj.handlers.first(where: { !bHandlerIDs.contains($0.personId) }) {
                    targetPersonID = migratedHandler.personId
                    break
                }
            }
        }

        let validPersonIDs = Set(updatedData.persons.map(\.id))

        // 3. 外科手术式还原现存案件中被合并的当事人/经办人引用及代理绑定（绝不复活已删案件，绝不覆盖后续新增当事人或案件名等无关字段）
        for change in entry.changes where change.entityType == .project && change.changeKind == .updated {
            guard let beforeJSON = change.beforeJSON else { continue }
            let beforeProject = try AuditSnapshotCodec.decode(Project.self, from: beforeJSON)
            let afterProject = try change.afterJSON.map { try AuditSnapshotCodec.decode(Project.self, from: $0) }

            guard let liveIdx = updatedData.projects.firstIndex(where: { $0.id == beforeProject.id }) else {
                warnings.append("\(vocabulary.projectNoun)「\(change.entityTitleSnapshot)」已不存在，未能恢复人员关联")
                continue
            }

            var liveProject = updatedData.projects[liveIdx]
            let sourceParties = beforeProject.parties.filter {
                restoredSourcePersonIDs.contains($0.personId) && validPersonIDs.contains($0.personId)
            }

            if let targetID = targetPersonID {
                let targetWasInBeforeParties = beforeProject.parties.contains { $0.personId == targetID }
                if !targetWasInBeforeParties && !sourceParties.isEmpty {
                    liveProject.parties.removeAll { $0.personId == targetID }
                } else if targetWasInBeforeParties,
                          let beforeTargetParty = beforeProject.parties.first(where: { $0.personId == targetID }),
                          let afterTargetParty = afterProject?.parties.first(where: { $0.personId == targetID }),
                          let liveTargetPartyIdx = liveProject.parties.firstIndex(where: { $0.personId == targetID }) {
                    if beforeTargetParty.role != afterTargetParty.role,
                       liveProject.parties[liveTargetPartyIdx].role == afterTargetParty.role {
                        liveProject.parties[liveTargetPartyIdx].role = beforeTargetParty.role
                    }
                    if beforeTargetParty.side != afterTargetParty.side,
                       liveProject.parties[liveTargetPartyIdx].side == afterTargetParty.side {
                        liveProject.parties[liveTargetPartyIdx].side = beforeTargetParty.side
                    }
                }
            }

            for party in sourceParties {
                if !liveProject.parties.contains(where: { $0.personId == party.personId }) {
                    liveProject.parties.append(party)
                }
            }

            let sourceHandlers = beforeProject.handlers.filter {
                restoredSourcePersonIDs.contains($0.personId) && validPersonIDs.contains($0.personId)
            }

            for beforeHandler in sourceHandlers {
                if let targetID = targetPersonID {
                    let targetRoleExisted = beforeProject.handlers.contains {
                        $0.personId == targetID && $0.role == beforeHandler.role
                    }
                    if !targetRoleExisted {
                        liveProject.handlers.removeAll {
                            $0.personId == targetID && $0.role == beforeHandler.role
                        }
                    } else if let beforeTargetHandler = beforeProject.handlers.first(where: {
                        $0.personId == targetID && $0.role == beforeHandler.role
                    }),
                              let afterTargetHandler = afterProject?.handlers.first(where: {
                                  $0.personId == targetID && $0.role == beforeHandler.role
                              }),
                              let liveTargetHandlerIdx = liveProject.handlers.firstIndex(where: {
                                  $0.personId == targetID && $0.role == beforeHandler.role
                              }) {
                        if beforeTargetHandler.note != afterTargetHandler.note,
                           liveProject.handlers[liveTargetHandlerIdx].note == afterTargetHandler.note {
                            liveProject.handlers[liveTargetHandlerIdx].note = beforeTargetHandler.note
                        }
                        if beforeTargetHandler.representedPartyPersonId != afterTargetHandler.representedPartyPersonId,
                           liveProject.handlers[liveTargetHandlerIdx].representedPartyPersonId == afterTargetHandler.representedPartyPersonId {
                            liveProject.handlers[liveTargetHandlerIdx].representedPartyPersonId = beforeTargetHandler.representedPartyPersonId
                        }
                    }
                }

                let alreadyExists = liveProject.handlers.contains {
                    $0.personId == beforeHandler.personId && $0.role == beforeHandler.role
                }
                if !alreadyExists {
                    var candidate = beforeHandler
                    if let repID = candidate.representedPartyPersonId {
                        if let partyRef = liveProject.parties.first(where: { $0.personId == repID }),
                           CaseSideSync.canRepresent(role: candidate.role, partySide: partyRef.side) {
                            // keep repID
                        } else {
                            candidate.representedPartyPersonId = nil
                        }
                    }
                    liveProject.handlers.append(candidate)
                }
            }

            // 恢复既有经办律师对源当事人的 representedPartyPersonId 绑定（仅当当前未改绑其他第三方且阵营兼容时）
            for hIdx in liveProject.handlers.indices {
                let liveHandler = liveProject.handlers[hIdx]
                guard let beforeMatch = beforeProject.handlers.first(where: {
                    $0.personId == liveHandler.personId && $0.role == liveHandler.role
                }),
                      let repID = beforeMatch.representedPartyPersonId,
                      restoredSourcePersonIDs.contains(repID) else {
                    continue
                }
                let afterMatch = afterProject?.handlers.first(where: {
                    $0.personId == liveHandler.personId && $0.role == liveHandler.role
                })
                let isUntouchedSinceMerge = liveHandler.representedPartyPersonId == nil
                    || liveHandler.representedPartyPersonId == targetPersonID
                    || (afterMatch != nil && liveHandler.representedPartyPersonId == afterMatch?.representedPartyPersonId)
                if isUntouchedSinceMerge,
                   let partyRef = liveProject.parties.first(where: { $0.personId == repID }),
                   CaseSideSync.canRepresent(role: liveHandler.role, partySide: partyRef.side) {
                    liveProject.handlers[hIdx].representedPartyPersonId = repID
                }
            }

            // 清理不再存在或阵营不兼容的 representedPartyPersonId
            let livePartyByPersonID = Dictionary(
                liveProject.parties.map { ($0.personId, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            for hIdx in liveProject.handlers.indices {
                guard let repID = liveProject.handlers[hIdx].representedPartyPersonId else { continue }
                if liveProject.handlers[hIdx].role == .internalContact
                    || livePartyByPersonID[repID].map({ !CaseSideSync.canRepresent(role: liveProject.handlers[hIdx].role, partySide: $0.side) }) ?? true {
                    liveProject.handlers[hIdx].representedPartyPersonId = nil
                }
            }

            updatedData.projects[liveIdx] = liveProject
        }

        // 4. 恢复/还原人员关系（先处理 .updated 再恢复 .deleted，校验两端存在并按 (fromId, toId, type) 去重）
        var skippedRelations = 0
        for change in entry.changes where change.entityType == .personRelation && change.changeKind == .updated {
            guard let beforeJSON = change.beforeJSON else { continue }
            let beforeRel = try AuditSnapshotCodec.decode(PersonRelation.self, from: beforeJSON)
            let liveIdx = updatedData.personRelations.firstIndex(where: { $0.id == beforeRel.id })
            let rel: PersonRelation
            if let liveIdx, let afterJSON = change.afterJSON {
                let afterRel = try AuditSnapshotCodec.decode(PersonRelation.self, from: afterJSON)
                rel = mergePersonRelation(
                    before: beforeRel,
                    after: afterRel,
                    live: updatedData.personRelations[liveIdx],
                    entityTitle: change.entityTitleSnapshot,
                    warnings: &warnings
                )
            } else {
                rel = beforeRel
            }
            guard validPersonIDs.contains(rel.fromId) && validPersonIDs.contains(rel.toId) else {
                skippedRelations += 1
                continue
            }
            if let liveIdx {
                let duplicateElsewhere = updatedData.personRelations.enumerated().contains { idx, existing in
                    idx != liveIdx && existing.fromId == rel.fromId && existing.toId == rel.toId && existing.type == rel.type
                }
                if !duplicateElsewhere {
                    updatedData.personRelations[liveIdx] = rel
                }
            } else {
                let duplicate = updatedData.personRelations.contains {
                    $0.id == rel.id || ($0.fromId == rel.fromId && $0.toId == rel.toId && $0.type == rel.type)
                }
                if !duplicate {
                    updatedData.personRelations.append(rel)
                }
            }
        }

        for change in entry.changes where change.entityType == .personRelation && change.changeKind == .deleted {
            guard let beforeJSON = change.beforeJSON else { continue }
            let rel = try AuditSnapshotCodec.decode(PersonRelation.self, from: beforeJSON)
            guard validPersonIDs.contains(rel.fromId) && validPersonIDs.contains(rel.toId) else {
                skippedRelations += 1
                continue
            }
            let duplicate = updatedData.personRelations.contains {
                $0.id == rel.id || ($0.fromId == rel.fromId && $0.toId == rel.toId && $0.type == rel.type)
            }
            if !duplicate {
                updatedData.personRelations.append(rel)
            }
        }

        if skippedRelations > 0 {
            warnings.append("有 \(skippedRelations) 条人员关系因对方人员已不存在而跳过恢复")
        }
    }

    // MARK: - General Dependency-Ordered Revert

    private static func applyGeneralRevert(
        entry: AuditLogEntry,
        updatedData: inout AppData,
        vocabulary: DomainVocabulary,
        warnings: inout [String]
    ) throws -> AuditRevertError? {
        // Step A: workspaceTemplate
        for change in entry.changes where change.entityType == .workspace && change.changeKind == .updated {
            guard let json = change.beforeJSON else { return .missingRevertPayload }
            let snapshot = try AuditSnapshotCodec.decode(AuditSnapshotCodec.WorkspaceTemplateSnapshot.self, from: json)
            updatedData.workspaceTemplate = snapshot.workspaceTemplate
        }

        // Step B: Person (.deleted / .updated)
        for change in entry.changes where change.entityType == .person && change.changeKind != .created {
            guard let json = change.beforeJSON else { return .missingRevertPayload }
            let beforePerson = try AuditSnapshotCodec.decode(Person.self, from: json)
            if let idx = updatedData.persons.firstIndex(where: { $0.id == beforePerson.id }) {
                if change.changeKind == .updated, let afterJSON = change.afterJSON {
                    let afterPerson = try AuditSnapshotCodec.decode(Person.self, from: afterJSON)
                    let livePerson = updatedData.persons[idx]
                    updatedData.persons[idx] = mergePerson(
                        before: beforePerson,
                        after: afterPerson,
                        live: livePerson,
                        entityTitle: change.entityTitleSnapshot,
                        warnings: &warnings
                    )
                } else {
                    updatedData.persons[idx] = beforePerson
                }
            } else {
                updatedData.persons.append(beforePerson)
            }
        }

        // Step C: Project (.deleted / .updated)
        let validPersonIDs = Set(updatedData.persons.map(\.id))

        for change in entry.changes where change.entityType == .project && change.changeKind != .created {
            guard let json = change.beforeJSON else { return .missingRevertPayload }
            let beforeProject = try AuditSnapshotCodec.decode(Project.self, from: json)
            let liveIndex = updatedData.projects.firstIndex(where: { $0.id == beforeProject.id })
            let liveProject = liveIndex.map { updatedData.projects[$0] }

            var project: Project
            if change.changeKind == .updated, let liveProject, let afterJSON = change.afterJSON {
                let afterProject = try AuditSnapshotCodec.decode(Project.self, from: afterJSON)
                project = mergeProject(
                    before: beforeProject,
                    after: afterProject,
                    live: liveProject,
                    entityTitle: change.entityTitleSnapshot,
                    vocabulary: vocabulary,
                    warnings: &warnings
                )
            } else {
                project = beforeProject
            }

            // Re-hydrate folderBookmarkData sentinel or stripped nil bookmark from live project
            if project.folderPath?.trimmedNonEmpty == nil {
                project.folderBookmarkData = nil
            } else if let liveProject, project.folderPath == liveProject.folderPath {
                if project.folderBookmarkData == AuditSnapshotCodec.preservedBookmarkSentinel
                    || project.folderBookmarkData == nil {
                    project.folderBookmarkData = liveProject.folderBookmarkData
                }
            } else if project.folderBookmarkData == AuditSnapshotCodec.preservedBookmarkSentinel {
                project.folderBookmarkData = nil
                warnings.append("\(vocabulary.projectNoun)「\(project.name)」的卷宗书签已失效，仅保留路径引用")
            }

            // Archive number collision guard
            if let rawArchive = project.archiveNumber.trimmedNonEmpty {
                let otherArchives = Set(
                    updatedData.projects
                        .filter { $0.id != project.id }
                        .compactMap(\.archiveNumber.trimmedNonEmpty)
                )
                if otherArchives.contains(rawArchive) {
                    var candidate = "\(rawArchive)-恢复"
                    var suffix = 2
                    while otherArchives.contains(candidate) {
                        candidate = "\(rawArchive)-恢复\(suffix)"
                        suffix += 1
                    }
                    project.archiveNumber = candidate
                    warnings.append("档案号「\(rawArchive)」与现有\(vocabulary.projectNoun)冲突，已自动调整为「\(candidate)」")
                }
            }

            // Strip dangling person references (even when updatedData.persons is empty)
            let originalPartyCount = project.parties.count
            project.parties.removeAll { !validPersonIDs.contains($0.personId) }
            let originalHandlerCount = project.handlers.count
            project.handlers.removeAll { !validPersonIDs.contains($0.personId) }
            if project.parties.count < originalPartyCount || project.handlers.count < originalHandlerCount {
                warnings.append("\(vocabulary.projectNoun)「\(project.name)」中有部分关联人员已不存在，已跳过悬空引用")
            }

            // Validate handler representedPartyPersonId against live/restored parties
            let partyByPersonID = Dictionary(
                project.parties.map { ($0.personId, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            var clearedIncompatibleBinding = false
            for hIdx in project.handlers.indices {
                let handler = project.handlers[hIdx]
                guard let repID = handler.representedPartyPersonId else { continue }
                if handler.role != .internalContact,
                   let party = partyByPersonID[repID],
                   CaseSideSync.canRepresent(role: handler.role, partySide: party.side) {
                    continue
                }
                project.handlers[hIdx].representedPartyPersonId = nil
                clearedIncompatibleBinding = true
            }
            if clearedIncompatibleBinding {
                warnings.append("「\(project.name)」中部分代理律师的委托当事人阵营已变动或移除，已自动解除不兼容的代理绑定")
            }

            if let liveIndex {
                updatedData.projects[liveIndex] = project
            } else {
                updatedData.projects.append(project)
            }
        }

        // Step D: Node (.deleted / .updated)
        var restoredOrUpdatedNodeIDs: [UUID] = []
        for change in entry.changes where change.entityType == .node && change.changeKind != .created {
            guard let json = change.beforeJSON else { return .missingRevertPayload }
            let beforeNode = try AuditSnapshotCodec.decode(Node.self, from: json)

            let liveIndex = updatedData.nodes.firstIndex(where: { $0.id == beforeNode.id })
            let liveNode = liveIndex.map { updatedData.nodes[$0] }

            var node: Node
            if change.changeKind == .updated, let liveNode, let afterJSON = change.afterJSON {
                let afterNode = try AuditSnapshotCodec.decode(Node.self, from: afterJSON)
                node = mergeNode(
                    before: beforeNode,
                    after: afterNode,
                    live: liveNode,
                    entityTitle: change.entityTitleSnapshot,
                    vocabulary: vocabulary,
                    warnings: &warnings
                )
            } else {
                node = beforeNode
            }

            guard updatedData.projects.contains(where: { $0.id == node.projectID }) else {
                return .missingParentProject(
                    projectName: change.projectNameSnapshot ?? "未知\(vocabulary.projectNoun)",
                    projectNoun: vocabulary.projectNoun
                )
            }

            // Preserve live calendarEventIdentifier on update; nil on resurrection
            node.calendarEventIdentifier = liveNode?.calendarEventIdentifier

            // Re-hydrate attachment bookmark sentinels or stripped nil bookmarks
            if !node.attachments.isEmpty {
                let liveAttByID = Dictionary(
                    (liveNode?.attachments ?? []).map { ($0.id, $0) },
                    uniquingKeysWith: { first, _ in first }
                )
                for idx in node.attachments.indices {
                    let att = node.attachments[idx]
                    if att.bookmarkData == AuditSnapshotCodec.preservedBookmarkSentinel || att.bookmarkData == nil {
                        if let liveAtt = liveAttByID[att.id],
                           liveAtt.lastKnownPath == att.lastKnownPath,
                           let liveBookmark = liveAtt.bookmarkData {
                            node.attachments[idx].bookmarkData = liveBookmark
                        } else if att.bookmarkData == AuditSnapshotCodec.preservedBookmarkSentinel {
                            node.attachments[idx].bookmarkData = nil
                        }
                    }
                }
            }

            if let liveIndex {
                updatedData.nodes[liveIndex] = node
            } else {
                updatedData.nodes.append(node)
            }
            restoredOrUpdatedNodeIDs.append(node.id)
        }

        // Validate parentID & proceedingID on restored/updated nodes
        let currentNodeProjectByID = Dictionary(
            updatedData.nodes.map { ($0.id, $0.projectID) },
            uniquingKeysWith: { first, _ in first }
        )
        let currentProjectByID = Dictionary(
            updatedData.projects.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for nodeID in restoredOrUpdatedNodeIDs {
            guard let idx = updatedData.nodes.firstIndex(where: { $0.id == nodeID }) else { continue }
            if let pid = updatedData.nodes[idx].parentID {
                if pid == nodeID || currentNodeProjectByID[pid] != updatedData.nodes[idx].projectID {
                    updatedData.nodes[idx].parentID = nil
                    warnings.append("节点「\(updatedData.nodes[idx].title)」的原父节点已不存在，已调整为顶层节点")
                }
            }
            if let procID = updatedData.nodes[idx].proceedingID {
                let validProcs = currentProjectByID[updatedData.nodes[idx].projectID]?.proceedings ?? []
                if !validProcs.contains(where: { $0.id == procID }) {
                    updatedData.nodes[idx].proceedingID = nil
                    warnings.append("节点「\(updatedData.nodes[idx].title)」的原所属审级已不存在，已清除审级绑定")
                }
            }
        }

        // Step E: Delete .created entities in reverse dependency order
        let createdAlertIDs = Set(entry.changes.filter { $0.entityType == .alert && $0.changeKind == .created }.map(\.entityID))
        if !createdAlertIDs.isEmpty {
            updatedData.triggeredAlerts.removeAll { createdAlertIDs.contains($0.id) }
        }

        let createdGroupIDs = Set(entry.changes.filter { $0.entityType == .caseGroup && $0.changeKind == .created }.map(\.entityID))
        if !createdGroupIDs.isEmpty {
            updatedData.savedCaseGroups.removeAll { createdGroupIDs.contains($0.id) }
        }

        let createdLinkIDs = Set(entry.changes.filter { $0.entityType == .nodeLink && $0.changeKind == .created }.map(\.entityID))
        if !createdLinkIDs.isEmpty {
            updatedData.links.removeAll { createdLinkIDs.contains($0.id) }
            updatedData.triggeredAlerts.removeAll { createdLinkIDs.contains($0.linkID) }
        }

        let createdRelIDs = Set(entry.changes.filter { $0.entityType == .personRelation && $0.changeKind == .created }.map(\.entityID))
        if !createdRelIDs.isEmpty {
            updatedData.personRelations.removeAll { createdRelIDs.contains($0.id) }
        }

        let createdNodeIDs = Set(entry.changes.filter { $0.entityType == .node && $0.changeKind == .created }.map(\.entityID))
        let createdProjectIDs = Set(entry.changes.filter { $0.entityType == .project && $0.changeKind == .created }.map(\.entityID))

        if !createdNodeIDs.isEmpty || !createdProjectIDs.isEmpty {
            let extraNodes = updatedData.nodes.filter {
                createdProjectIDs.contains($0.projectID) && !createdNodeIDs.contains($0.id)
            }.count
            let projectCascadeNodeIDs = Set(
                updatedData.nodes.filter { createdProjectIDs.contains($0.projectID) }.map(\.id)
            )
            let allRemovedNodeIDs = createdNodeIDs.union(projectCascadeNodeIDs)
            let extraLinks = updatedData.links.filter {
                allRemovedNodeIDs.contains($0.sourceNodeID) || allRemovedNodeIDs.contains($0.targetNodeID)
            }.count
            if extraNodes > 0 || extraLinks > 0 {
                warnings.append("将一并移除后续新增的 \(extraNodes) 个下属节点与 \(extraLinks) 条关联连线")
            }
        }

        if !createdNodeIDs.isEmpty {
            updatedData.nodes.removeAll { createdNodeIDs.contains($0.id) }
            for idx in updatedData.nodes.indices {
                if let pid = updatedData.nodes[idx].parentID, createdNodeIDs.contains(pid) {
                    updatedData.nodes[idx].parentID = nil
                }
            }
            updatedData.links.removeAll { createdNodeIDs.contains($0.sourceNodeID) || createdNodeIDs.contains($0.targetNodeID) }
            let remainingLinks = Set(updatedData.links.map(\.id))
            updatedData.triggeredAlerts.removeAll {
                createdNodeIDs.contains($0.sourceNodeID) || createdNodeIDs.contains($0.targetNodeID) || !remainingLinks.contains($0.linkID)
            }
        }

        if !createdProjectIDs.isEmpty {
            let cascadeNodeIDs = Set(updatedData.nodes.filter { createdProjectIDs.contains($0.projectID) }.map(\.id))
            updatedData.nodes.removeAll { createdProjectIDs.contains($0.projectID) }
            for idx in updatedData.nodes.indices {
                if let pid = updatedData.nodes[idx].parentID, cascadeNodeIDs.contains(pid) {
                    updatedData.nodes[idx].parentID = nil
                }
            }
            updatedData.links.removeAll { cascadeNodeIDs.contains($0.sourceNodeID) || cascadeNodeIDs.contains($0.targetNodeID) }
            let remainingLinks = Set(updatedData.links.map(\.id))
            updatedData.triggeredAlerts.removeAll {
                cascadeNodeIDs.contains($0.sourceNodeID) || cascadeNodeIDs.contains($0.targetNodeID) || !remainingLinks.contains($0.linkID)
            }
            for idx in updatedData.savedCaseGroups.indices {
                updatedData.savedCaseGroups[idx].projectIDs.removeAll { createdProjectIDs.contains($0) }
            }
            updatedData.projects.removeAll { createdProjectIDs.contains($0.id) }
        }

        let createdPersonIDs = Set(entry.changes.filter { $0.entityType == .person && $0.changeKind == .created }.map(\.entityID))
        if !createdPersonIDs.isEmpty {
            for personID in createdPersonIDs {
                let referencedElsewhere = updatedData.projects.contains { proj in
                    proj.parties.contains { $0.personId == personID } || proj.handlers.contains { $0.personId == personID }
                }
                if referencedElsewhere, let personName = updatedData.persons.first(where: { $0.id == personID })?.name {
                    warnings.append("人员「\(personName)」已被其他\(vocabulary.projectNoun)引用，还原时已同步解除关联")
                }
            }
            updatedData.persons.removeAll { createdPersonIDs.contains($0.id) }
            updatedData.personRelations.removeAll { createdPersonIDs.contains($0.fromId) || createdPersonIDs.contains($0.toId) }
            for idx in updatedData.projects.indices {
                updatedData.projects[idx].parties.removeAll { createdPersonIDs.contains($0.personId) }
                updatedData.projects[idx].handlers.removeAll { createdPersonIDs.contains($0.personId) }
                for hIdx in updatedData.projects[idx].handlers.indices {
                    if let repID = updatedData.projects[idx].handlers[hIdx].representedPartyPersonId,
                       createdPersonIDs.contains(repID) {
                        updatedData.projects[idx].handlers[hIdx].representedPartyPersonId = nil
                    }
                }
            }
        }

        // Step F: PersonRelation, NodeLink, SavedCaseGroup, TriggeredAlert (.deleted / .updated)
        let currentPersonIDSet = Set(updatedData.persons.map(\.id))
        for change in entry.changes where change.entityType == .personRelation && change.changeKind != .created {
            guard let json = change.beforeJSON else { return .missingRevertPayload }
            let beforeRel = try AuditSnapshotCodec.decode(PersonRelation.self, from: json)
            let liveIdx = updatedData.personRelations.firstIndex(where: { $0.id == beforeRel.id })
            let rel: PersonRelation
            if change.changeKind == .updated, let liveIdx, let afterJSON = change.afterJSON {
                let afterRel = try AuditSnapshotCodec.decode(PersonRelation.self, from: afterJSON)
                rel = mergePersonRelation(
                    before: beforeRel,
                    after: afterRel,
                    live: updatedData.personRelations[liveIdx],
                    entityTitle: change.entityTitleSnapshot,
                    warnings: &warnings
                )
            } else {
                rel = beforeRel
            }
            guard currentPersonIDSet.contains(rel.fromId) && currentPersonIDSet.contains(rel.toId) else {
                if entry.changes.count == 1 {
                    return .corruptPayload("关联人员已不存在，无法恢复人员关系")
                }
                warnings.append("人员关系「\(change.entityTitleSnapshot)」因相关人员已不存在而跳过恢复")
                continue
            }
            if let liveIdx {
                updatedData.personRelations[liveIdx] = rel
            } else {
                updatedData.personRelations.append(rel)
            }
        }

        let currentNodeIDSet = Set(updatedData.nodes.map(\.id))
        for change in entry.changes where change.entityType == .nodeLink && change.changeKind != .created {
            guard let json = change.beforeJSON else { return .missingRevertPayload }
            let beforeLink = try AuditSnapshotCodec.decode(NodeLink.self, from: json)
            let liveIdx = updatedData.links.firstIndex(where: { $0.id == beforeLink.id })
            let link: NodeLink
            if change.changeKind == .updated, let liveIdx, let afterJSON = change.afterJSON {
                let afterLink = try AuditSnapshotCodec.decode(NodeLink.self, from: afterJSON)
                link = mergeNodeLink(
                    before: beforeLink,
                    after: afterLink,
                    live: updatedData.links[liveIdx],
                    entityTitle: change.entityTitleSnapshot,
                    warnings: &warnings
                )
            } else {
                link = beforeLink
            }
            guard link.sourceNodeID != link.targetNodeID,
                  currentNodeIDSet.contains(link.sourceNodeID),
                  currentNodeIDSet.contains(link.targetNodeID) else {
                if entry.changes.count == 1 {
                    return .missingLinkEndpoints
                }
                warnings.append("关联连线「\(change.entityTitleSnapshot)」因端点节点已不存在而跳过恢复")
                continue
            }
            if link.kind.enforcesAcyclic,
               wouldCreateDependencyCycle(in: updatedData, adding: link) {
                if entry.changes.count == 1 {
                    return .dependencyCycleConflict
                }
                warnings.append("关联连线「\(change.entityTitleSnapshot)」与现存依赖形成闭环，已跳过恢复")
                continue
            }
            if let liveIdx {
                updatedData.links[liveIdx] = link
            } else {
                updatedData.links.append(link)
            }
        }

        let currentProjectIDSet = Set(updatedData.projects.map(\.id))
        for change in entry.changes where change.entityType == .caseGroup && change.changeKind != .created {
            guard let json = change.beforeJSON else { return .missingRevertPayload }
            let beforeGroup = try AuditSnapshotCodec.decode(SavedCaseGroup.self, from: json)
            let liveIdx = updatedData.savedCaseGroups.firstIndex(where: { $0.id == beforeGroup.id })
            var group: SavedCaseGroup
            if change.changeKind == .updated, let liveIdx, let afterJSON = change.afterJSON {
                let afterGroup = try AuditSnapshotCodec.decode(SavedCaseGroup.self, from: afterJSON)
                group = mergeCaseGroup(
                    before: beforeGroup,
                    after: afterGroup,
                    live: updatedData.savedCaseGroups[liveIdx],
                    entityTitle: change.entityTitleSnapshot,
                    vocabulary: vocabulary,
                    warnings: &warnings
                )
            } else {
                group = beforeGroup
            }
            let beforeCount = group.projectIDs.count
            group.projectIDs.removeAll { !currentProjectIDSet.contains($0) }
            if group.projectIDs.count < beforeCount {
                warnings.append("聚焦\(vocabulary.projectNoun)组「\(group.name)」中的部分\(vocabulary.projectNoun)已不存在，已自动剔除")
            }
            if let liveIdx {
                updatedData.savedCaseGroups[liveIdx] = group
            } else {
                updatedData.savedCaseGroups.append(group)
            }
        }

        let currentLinkIDSet = Set(updatedData.links.map(\.id))
        for change in entry.changes where change.entityType == .alert && change.changeKind != .created {
            guard let json = change.beforeJSON else { return .missingRevertPayload }
            let beforeAlert = try AuditSnapshotCodec.decode(TriggeredAlert.self, from: json)
            let liveIdx = updatedData.triggeredAlerts.firstIndex(where: { $0.id == beforeAlert.id })
            let alert: TriggeredAlert
            if change.changeKind == .updated, let liveIdx, let afterJSON = change.afterJSON {
                let afterAlert = try AuditSnapshotCodec.decode(TriggeredAlert.self, from: afterJSON)
                alert = mergeAlert(
                    before: beforeAlert,
                    after: afterAlert,
                    live: updatedData.triggeredAlerts[liveIdx],
                    entityTitle: change.entityTitleSnapshot,
                    warnings: &warnings
                )
            } else {
                alert = beforeAlert
            }
            guard currentLinkIDSet.contains(alert.linkID),
                  currentNodeIDSet.contains(alert.sourceNodeID),
                  currentNodeIDSet.contains(alert.targetNodeID) else {
                warnings.append("联动提醒「\(alert.message)」因关联连线或节点已不存在而跳过恢复")
                continue
            }
            if let liveIdx {
                updatedData.triggeredAlerts[liveIdx] = alert
            } else {
                updatedData.triggeredAlerts.append(alert)
            }
        }

        return nil
    }

    // MARK: - 3-Way Property Merge Helpers (Before vs After vs Live)

    private static func mergeField<Entity, Value: Equatable>(
        _ keyPath: WritableKeyPath<Entity, Value>,
        label: String,
        before: Entity,
        after: Entity,
        live: Entity,
        into merged: inout Entity,
        entityTitle: String,
        warnings: inout [String]
    ) {
        let bVal = before[keyPath: keyPath]
        let aVal = after[keyPath: keyPath]
        guard bVal != aVal else { return }
        let lVal = live[keyPath: keyPath]
        if lVal != aVal && lVal != bVal {
            warnings.append("「\(entityTitle)」的「\(label)」在此记录之后曾被再次修改，还原将覆盖最新值")
        }
        merged[keyPath: keyPath] = bVal
    }

    private static func mergePerson(
        before: Person,
        after: Person,
        live: Person,
        entityTitle: String,
        warnings: inout [String]
    ) -> Person {
        var merged = live
        mergeField(\.name, label: "姓名", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.kind, label: "主体类型", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.phone, label: "电话", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.note, label: "备注", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.lawFirm, label: "所属律所", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.aliases, label: "别名", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        return merged
    }

    private static func mergeProject(
        before: Project,
        after: Project,
        live: Project,
        entityTitle: String,
        vocabulary: DomainVocabulary,
        warnings: inout [String]
    ) -> Project {
        var merged = live
        mergeField(\.name, label: "\(vocabulary.projectNoun)名称", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        if before.color != after.color || before.customColorHex != after.customColorHex {
            let liveChanged = (live.color != after.color || live.customColorHex != after.customColorHex)
                && (live.color != before.color || live.customColorHex != before.customColorHex)
            if liveChanged {
                warnings.append("「\(entityTitle)」的「标识颜色」在此记录之后曾被再次修改，还原将覆盖最新值")
            }
            merged.color = before.color
            merged.customColorHex = before.customColorHex
        }
        mergeField(\.caseNumber, label: vocabulary.codeLabel, before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.clientName, label: "旧版当事人名称", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.partyRole, label: "旧版当事人地位", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.partySide, label: "旧版当事人归属", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.parties, label: vocabulary.stakeholderLabel, before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.court, label: vocabulary.organizationLabel, before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)

        if before.caseStatus != after.caseStatus || before.isArchived != after.isArchived {
            if live.caseStatus != after.caseStatus && live.caseStatus != before.caseStatus {
                warnings.append("「\(entityTitle)」的「\(vocabulary.projectNoun)状态」在此记录之后曾被再次修改，还原将覆盖最新值")
            }
            merged.caseStatus = before.caseStatus
            if before.caseStatus == after.caseStatus {
                merged.isArchived = before.isArchived
            }
        }

        if before.folderPath != after.folderPath {
            if live.folderPath != after.folderPath && live.folderPath != before.folderPath {
                warnings.append("「\(entityTitle)」的「关联卷宗目录」在此记录之后曾被再次修改，还原将覆盖最新值")
            }
            merged.folderPath = before.folderPath
            merged.folderBookmarkData = (before.folderPath?.trimmedNonEmpty == nil) ? nil : before.folderBookmarkData
        } else if before.folderBookmarkData != after.folderBookmarkData,
                  merged.folderPath == before.folderPath {
            merged.folderBookmarkData = (merged.folderPath?.trimmedNonEmpty == nil) ? nil : before.folderBookmarkData
        }
        if merged.folderPath?.trimmedNonEmpty == nil {
            merged.folderBookmarkData = nil
        }

        mergeField(\.customFields, label: "扩展字段", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.archiveNumber, label: "档案号", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.businessProject, label: "业务项目", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.causeOfAction, label: "案由", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.caseSummary, label: "事由概要", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.registrationUnit, label: "登记单位", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.registrationUnitClosed, label: "登记单位状态", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.registrationDate, label: "登记日期", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.riskHighlights, label: "风险亮点", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.extraNote, label: "补充备注", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.proceedings, label: "审级与程序", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.currentProceedingID, label: "当前审级", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        if let curID = merged.currentProceedingID,
           !merged.proceedings.contains(where: { $0.id == curID }) {
            merged.currentProceedingID = merged.proceedings.last?.id
        }
        mergeField(\.financials, label: "标的与财务", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.vouchers, label: "财务票据", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.handlers, label: "经办人员", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        return merged
    }

    private static func mergeNode(
        before: Node,
        after: Node,
        live: Node,
        entityTitle: String,
        vocabulary: DomainVocabulary,
        warnings: inout [String]
    ) -> Node {
        var merged = live
        mergeField(\.title, label: "节点名称", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.projectID, label: "所属\(vocabulary.projectNoun)", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.kind, label: "节点类型", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.status, label: "状态", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.start, label: "开始时间", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.end, label: "截止时间", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.includesTime, label: "时间精度", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        if merged.kind == .milestone {
            merged.end = merged.start
        } else if merged.end < merged.start {
            merged.end = merged.start
        }
        mergeField(\.deadlineKind, label: "期限性质", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.parentID, label: "父节点", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.scopeSummary, label: "要点摘要", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.checklist, label: "核对清单", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.reminders, label: "提醒规则", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.attachments, label: "卷宗附件", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.documentLinks, label: "文档外链", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.notes, label: "备注", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.tags, label: "标签", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.progress, label: "进度", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.customFields, label: "扩展字段", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.proceedingID, label: "所属审级", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.amount, label: "款项金额", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.paymentDirection, label: "收付方向", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        // NEVER touch live.calendarEventIdentifier
        merged.calendarEventIdentifier = live.calendarEventIdentifier
        return merged
    }

    private static func mergePersonRelation(
        before: PersonRelation,
        after: PersonRelation,
        live: PersonRelation,
        entityTitle: String,
        warnings: inout [String]
    ) -> PersonRelation {
        var merged = live
        mergeField(\.fromId, label: "主动方", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.toId, label: "被动方", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.type, label: "关系类型", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.note, label: "关系备注", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        return merged
    }

    private static func mergeNodeLink(
        before: NodeLink,
        after: NodeLink,
        live: NodeLink,
        entityTitle: String,
        warnings: inout [String]
    ) -> NodeLink {
        var merged = live
        mergeField(\.sourceNodeID, label: "起点节点", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.targetNodeID, label: "终点节点", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.kind, label: "关联类型", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.note, label: "连线备注", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.notifyOnSourceDone, label: "完成时联动提醒", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        return merged
    }

    private static func mergeCaseGroup(
        before: SavedCaseGroup,
        after: SavedCaseGroup,
        live: SavedCaseGroup,
        entityTitle: String,
        vocabulary: DomainVocabulary,
        warnings: inout [String]
    ) -> SavedCaseGroup {
        var merged = live
        mergeField(\.name, label: "案件组名称", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.projectIDs, label: "包含\(vocabulary.projectNoun)", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        return merged
    }

    private static func mergeAlert(
        before: TriggeredAlert,
        after: TriggeredAlert,
        live: TriggeredAlert,
        entityTitle: String,
        warnings: inout [String]
    ) -> TriggeredAlert {
        var merged = live
        mergeField(\.linkID, label: "关联连线", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.sourceNodeID, label: "起点节点", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.targetNodeID, label: "终点节点", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.message, label: "提醒内容", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.createdAt, label: "创建时间", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        mergeField(\.isResolved, label: "处理状态", before: before, after: after, live: live, into: &merged, entityTitle: entityTitle, warnings: &warnings)
        return merged
    }

    private static func wouldCreateDependencyCycle(in data: AppData, adding candidate: NodeLink) -> Bool {
        var adj: [UUID: [UUID]] = [:]
        for node in data.nodes {
            if let pid = node.parentID {
                adj[pid, default: []].append(node.id)
            }
        }
        for link in data.links where link.id != candidate.id && link.kind.enforcesAcyclic {
            adj[link.sourceNodeID, default: []].append(link.targetNodeID)
        }

        var visited: Set<UUID> = [candidate.targetNodeID]
        var stack: [UUID] = [candidate.targetNodeID]
        while let current = stack.popLast() {
            if current == candidate.sourceNodeID { return true }
            for next in adj[current] ?? [] {
                if visited.insert(next).inserted {
                    stack.append(next)
                }
            }
        }
        return false
    }
}
