import Foundation
import SwiftUI

/// 关系图谱的聚焦主体：可以是单个诉讼节点，也可以是整件案件。
enum RelationFocus: Hashable {
    case node(UUID)
    case project(UUID)
    case person(UUID)
}

/// 快速定位（⌘K）的跳转目标：关系图谱聚焦，或人员库中的某位人员。
enum QuickJumpTarget: Hashable {
    case focus(RelationFocus)
    case person(UUID)
}

/// 节点/案件相对中心焦点的因果方位。
enum RelationSide: String, Hashable {
    case center
    case upstream
    case downstream
    case lateral
}

/// 关系图谱提取查询参数。
struct RelationQuery: Hashable {
    var focus: RelationFocus
    var maxHops: Int?
    var includeArchived: Bool
    var allowedLinkKinds: Set<LinkKind>
    var includeAllCasesInProjectMode: Bool
    var includePartyLinks: Bool

    init(
        focus: RelationFocus,
        maxHops: Int? = nil,
        includeArchived: Bool = true,
        allowedLinkKinds: Set<LinkKind> = Set(LinkKind.allCases),
        includeAllCasesInProjectMode: Bool = false,
        includePartyLinks: Bool = true
    ) {
        self.focus = focus
        self.maxHops = maxHops
        self.includeArchived = includeArchived
        self.allowedLinkKinds = allowedLinkKinds
        self.includeAllCasesInProjectMode = includeAllCasesInProjectMode
        self.includePartyLinks = includePartyLinks
    }
}

/// 关系子图中的单张卡片实体（节点模式对应 Node，案件模式对应 Project）。
struct RelationItem: Identifiable, Hashable {
    let id: UUID
    let hop: Int
    let side: RelationSide
    let title: String
    let caseName: String
    let caseNumber: String?
    let color: ProjectColor
    let customColorHex: String?
    let isArchived: Bool
    let yearLabel: String
    let status: NodeStatus?
    let deadlineKind: DeadlineKind?
    let isOverdue: Bool
    let parentHopItemID: UUID?
    let nodeCount: Int
    let attachmentCount: Int
    /// 人员视角卡片（人员/机构）标记；节点/案件卡片为 false。
    var isPerson: Bool = false
    var personKind: PersonKind? = nil
    /// 涉及该人员的利害冲突数量（仅人员卡片 > 0）。
    var conflictCount: Int = 0

    /// 卡片展示色：与项目 displayColor 同一解析规则。
    var displayColor: Color { color.resolvedColor(customHex: customColorHex) }
}

/// 关系子图中的有向/语义连线。
struct RelationEdge: Identifiable, Hashable {
    let id: String
    let sourceID: UUID
    let targetID: UUID
    let kind: LinkKind
    let note: String
    let linkCount: Int
    let isCrossProject: Bool
    /// 合成语义边的可读标签（当事人参与 / 人员关系 / 共享当事人）。
    var label: String = ""
    /// 边是否参与利害冲突，用于红色高亮。
    var isConflictHighlight: Bool = false
}

/// 提取出的无时间轴局部 ego-subgraph。
struct RelationSubgraph: Hashable {
    let focus: RelationFocus
    let centerID: UUID
    let items: [RelationItem]
    let edges: [RelationEdge]
    let hiddenArchivedCount: Int
    var truncatedItemCount: Int = 0
}

/// 全局快速检索命中结果（跨案件、节点与跨案连线备注）。
struct QuickSearchMatch: Identifiable, Hashable {
    let id: String
    let focus: RelationFocus
    let title: String
    let subtitle: String
    let matchReason: String
    let color: ProjectColor
    let customColorHex: String?
    let isArchived: Bool
    let yearLabel: String
    let score: Int

    /// 命中结果展示色：与项目 displayColor 同一解析规则。
    var displayColor: Color { color.resolvedColor(customHex: customColorHex) }

    var quickJumpTarget: QuickJumpTarget { .focus(focus) }
}

/// 人员库快速检索命中结果（姓名 / 电话 / 备注）。
struct PersonSearchMatch: Identifiable, Hashable {
    let id: String
    let personID: UUID
    let name: String
    let kind: PersonKind
    let subtitle: String
    let matchReason: String
    let score: Int

    var target: QuickJumpTarget { .person(personID) }
}

/// 无时间轴关系图谱引擎：纯 Swift、完全确定性、不依赖任何 UI 状态。
enum RelationGraphEngine {
    static let maxPartyCliqueProjects = 12
    static let maxOurSideCliqueProjects = 4
    static let maxRelationCrossProduct = 64
    static let maxSubgraphItems = 60
    static let maxSubgraphEdges = 180

    private static let gregorianCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        return cal
    }()

    // MARK: - Centering

    /// 居中 pad：内容（已按 zoom 缩放）小于视口时把富余空间均分到两侧，内容更大时为 0。
    /// 渲染 offset 与命中换算（contentPoint）共用此公式，两处必须一致。
    static func centeringPad(viewport: CGFloat, scaledContent: CGFloat) -> CGFloat {
        max(0, (viewport - scaledContent) / 2)
    }

    // MARK: - Subgraph Extraction

    static func extract(
        query: RelationQuery,
        data: AppData,
        now: Date = Date()
    ) -> RelationSubgraph {
        switch query.focus {
        case .node(let centerNodeID):
            return extractNodeSubgraph(
                centerID: centerNodeID,
                maxHops: query.maxHops,
                includeArchived: query.includeArchived,
                allowedLinkKinds: query.allowedLinkKinds,
                data: data,
                now: now
            )
        case .project(let centerProjectID):
            return extractProjectSubgraph(
                centerID: centerProjectID,
                maxHops: query.maxHops,
                includeArchived: query.includeArchived,
                allowedLinkKinds: query.allowedLinkKinds,
                includeAllCasesInProjectMode: query.includeAllCasesInProjectMode,
                includePartyLinks: query.includePartyLinks,
                data: data,
                now: now
            )
        case .person(let centerPersonID):
            return extractPersonSubgraph(
                centerID: centerPersonID,
                maxHops: query.maxHops,
                includeArchived: query.includeArchived,
                data: data,
                now: now
            )
        }
    }

    // MARK: - Node Mode Extraction

    private struct RawEdge {
        let id: String
        let sourceID: UUID
        let targetID: UUID
        let kind: LinkKind
        let note: String
        let linkCount: Int
        let isCrossProject: Bool
        var label: String = ""
        var isConflictHighlight: Bool = false

        var relationEdge: RelationEdge {
            RelationEdge(
                id: id,
                sourceID: sourceID,
                targetID: targetID,
                kind: kind,
                note: note,
                linkCount: linkCount,
                isCrossProject: isCrossProject,
                label: label,
                isConflictHighlight: isConflictHighlight
            )
        }
    }

    private static func rawEdgeDeterministicOrder(_ lhs: RawEdge, _ rhs: RawEdge) -> Bool {
        let lPrio = linkKindSortPriority(lhs.kind)
        let rPrio = linkKindSortPriority(rhs.kind)
        if lPrio != rPrio { return lPrio < rPrio }
        if lhs.sourceID.uuidString != rhs.sourceID.uuidString {
            return lhs.sourceID.uuidString < rhs.sourceID.uuidString
        }
        if lhs.targetID.uuidString != rhs.targetID.uuidString {
            return lhs.targetID.uuidString < rhs.targetID.uuidString
        }
        return lhs.id < rhs.id
    }

    private static func projectRelationItem(
        project: Project,
        hop: Int,
        side: RelationSide,
        parentHopItemID: UUID?,
        nodes: [Node],
        now: Date
    ) -> RelationItem {
        RelationItem(
            id: project.id,
            hop: hop,
            side: side,
            title: project.name,
            caseName: project.name,
            caseNumber: project.effectiveCaseNumber,
            color: project.color,
            customColorHex: project.customColorHex,
            isArchived: project.isArchived,
            yearLabel: projectYearLabel(project: project, nodes: nodes, fallback: now),
            status: nil,
            deadlineKind: nil,
            isOverdue: nodes.contains { $0.isOverdue(relativeTo: now, calendar: gregorianCalendar) },
            parentHopItemID: parentHopItemID,
            nodeCount: nodes.count,
            attachmentCount: nodes.reduce(0) { $0 + $1.attachments.count + $1.documentLinks.count }
        )
    }

    private static func extractNodeSubgraph(
        centerID: UUID,
        maxHops: Int?,
        includeArchived: Bool,
        allowedLinkKinds: Set<LinkKind>,
        data: AppData,
        now: Date
    ) -> RelationSubgraph {
        let projectByID = Dictionary(data.projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let nodeByID = Dictionary(data.nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        guard let centerNode = nodeByID[centerID] else {
            return RelationSubgraph(
                focus: .node(centerID),
                centerID: centerID,
                items: [],
                edges: [],
                hiddenArchivedCount: 0
            )
        }

        // 1. 收集全部有效连线：data.links 为主，补充中心节点的直接父子/分支关系。
        var rawEdges: [RawEdge] = []
        rawEdges.reserveCapacity(data.links.count + 4)
        var existingPairs: Set<String> = []

        for link in data.links {
            guard allowedLinkKinds.contains(link.kind),
                  link.sourceNodeID != link.targetNodeID,
                  let srcNode = nodeByID[link.sourceNodeID],
                  let dstNode = nodeByID[link.targetNodeID] else { continue }
            let pairKey = "\(link.sourceNodeID.uuidString)->\(link.targetNodeID.uuidString)"
            existingPairs.insert(pairKey)
            rawEdges.append(RawEdge(
                id: link.id.uuidString,
                sourceID: link.sourceNodeID,
                targetID: link.targetNodeID,
                kind: link.kind,
                note: link.note,
                linkCount: 1,
                isCrossProject: srcNode.projectID != dstNode.projectID
            ))
        }

        if allowedLinkKinds.contains(.dependency) {
            // 中心节点的直接父节点
            if let parentID = centerNode.parentID,
               parentID != centerID,
               let parentNode = nodeByID[parentID] {
                let pairKey = "\(parentID.uuidString)->\(centerID.uuidString)"
                if !existingPairs.contains(pairKey) {
                    existingPairs.insert(pairKey)
                    rawEdges.append(RawEdge(
                        id: "branch-\(parentID.uuidString)-\(centerID.uuidString)",
                        sourceID: parentID,
                        targetID: centerID,
                        kind: .dependency,
                        note: "程序分支",
                        linkCount: 1,
                        isCrossProject: parentNode.projectID != centerNode.projectID
                    ))
                }
            }
            // 中心节点的直接子节点/条件分支
            for node in data.nodes where node.parentID == centerID && node.id != centerID {
                let pairKey = "\(centerID.uuidString)->\(node.id.uuidString)"
                if !existingPairs.contains(pairKey) {
                    existingPairs.insert(pairKey)
                    rawEdges.append(RawEdge(
                        id: "branch-\(centerID.uuidString)-\(node.id.uuidString)",
                        sourceID: centerID,
                        targetID: node.id,
                        kind: .dependency,
                        note: "程序分支",
                        linkCount: 1,
                        isCrossProject: centerNode.projectID != node.projectID
                    ))
                }
            }
        }

        // 按确定性顺序排列边（先决依赖优先，便于 hop-2 归属到因果父节点）
        rawEdges.sort(by: rawEdgeDeterministicOrder)

        // 建立邻接表
        var adjacency: [UUID: [RawEdge]] = [:]
        for edge in rawEdges {
            adjacency[edge.sourceID, default: []].append(edge)
            adjacency[edge.targetID, default: []].append(edge)
        }

        func isNodeArchived(_ id: UUID) -> Bool {
            guard let node = nodeByID[id], let project = projectByID[node.projectID] else { return false }
            return project.isArchived
        }

        // 2. 执行确定性 BFS
        let (hopOf, sideOf, parentOf) = runBFS(
            centerID: centerID,
            maxHops: maxHops,
            adjacency: adjacency,
            includeArchived: includeArchived,
            isArchived: isNodeArchived,
            sortKey: { id in
                guard let n = nodeByID[id] else { return ("", "", id.uuidString) }
                let y = yearString(from: n.start)
                return (y, n.title, id.uuidString)
            }
        )

        // 3. 若关闭归档，计算在未过滤图谱中可达的归档节点数
        let hiddenArchivedCount: Int
        if includeArchived {
            hiddenArchivedCount = 0
        } else {
            let (fullHopOf, _, _) = runBFS(
                centerID: centerID,
                maxHops: maxHops,
                adjacency: adjacency,
                includeArchived: true,
                isArchived: isNodeArchived,
                sortKey: { id in ("", "", id.uuidString) }
            )
            hiddenArchivedCount = fullHopOf.keys.reduce(into: 0) { count, id in
                if id != centerID && isNodeArchived(id) {
                    count += 1
                }
            }
        }

        // 4. 组装 RelationItem（确定性排序）
        var items: [RelationItem] = []
        items.reserveCapacity(hopOf.count)
        for (id, hop) in hopOf {
            guard let node = nodeByID[id] else { continue }
            let project = projectByID[node.projectID]
            let item = RelationItem(
                id: id,
                hop: hop,
                side: sideOf[id] ?? .lateral,
                title: node.title,
                caseName: project?.name ?? "未分组案件",
                caseNumber: project?.effectiveCaseNumber,
                color: project?.color ?? .blue,
                customColorHex: project?.customColorHex,
                isArchived: project?.isArchived ?? false,
                yearLabel: yearString(from: node.start),
                status: node.status,
                deadlineKind: node.deadlineKind,
                isOverdue: node.isOverdue(relativeTo: now, calendar: gregorianCalendar),
                parentHopItemID: parentOf[id],
                nodeCount: 1,
                attachmentCount: node.attachments.count + node.documentLinks.count
            )
            items.append(item)
        }
        items.sort(by: itemDeterministicOrder)

        // 5. 收集两端均在子图中的边
        let includedIDs = Set(items.map(\.id))
        let edges: [RelationEdge] = rawEdges
            .filter { includedIDs.contains($0.sourceID) && includedIDs.contains($0.targetID) }
            .map(\.relationEdge)

        return RelationSubgraph(
            focus: .node(centerID),
            centerID: centerID,
            items: items,
            edges: edges,
            hiddenArchivedCount: hiddenArchivedCount
        )
    }

    // MARK: - Project (Case-to-Case) Mode Extraction

    private static func extractProjectSubgraph(
        centerID: UUID,
        maxHops: Int?,
        includeArchived: Bool,
        allowedLinkKinds: Set<LinkKind>,
        includeAllCasesInProjectMode: Bool,
        includePartyLinks: Bool,
        data: AppData,
        now: Date
    ) -> RelationSubgraph {
        let projectByID = Dictionary(data.projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard projectByID[centerID] != nil else {
            return RelationSubgraph(
                focus: .project(centerID),
                centerID: centerID,
                items: [],
                edges: [],
                hiddenArchivedCount: 0
            )
        }

        let nodeByID = Dictionary(data.nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let nodesByProject = Dictionary(grouping: data.nodes, by: \.projectID)

        // 1. 将所有跨案 NodeLink 聚合为案件级 RelationEdge
        struct PairAccumulator {
            var sourceID: UUID
            var targetID: UUID
            var kinds: [LinkKind]
            var notes: [String]
            var seenNotes: Set<String>
            var count: Int
        }

        // 先按有向对 (srcProject, dstProject) 聚合；若仅含非依赖边且存在反向非依赖边，后续合并为单条规范边避免重叠
        var directedBuckets: [String: PairAccumulator] = [:]
        for link in data.links {
            guard allowedLinkKinds.contains(link.kind),
                  let srcNode = nodeByID[link.sourceNodeID],
                  let dstNode = nodeByID[link.targetNodeID],
                  srcNode.projectID != dstNode.projectID,
                  projectByID[srcNode.projectID] != nil,
                  projectByID[dstNode.projectID] != nil else { continue }

            let key = "\(srcNode.projectID.uuidString)->\(dstNode.projectID.uuidString)"
            var acc = directedBuckets[key] ?? PairAccumulator(
                sourceID: srcNode.projectID,
                targetID: dstNode.projectID,
                kinds: [],
                notes: [],
                seenNotes: [],
                count: 0
            )
            acc.kinds.append(link.kind)
            let trimmed = link.note.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && acc.seenNotes.insert(trimmed).inserted {
                acc.notes.append(trimmed)
            }
            acc.count += 1
            directedBuckets[key] = acc
        }

        // 对无向对称跨案关系（双方均无 .dependency）合并成单条边
        var mergedBuckets: [String: PairAccumulator] = [:]
        let sortedKeys = directedBuckets.keys.sorted()
        for key in sortedKeys {
            guard let acc = directedBuckets[key] else { continue }
            let hasDep = acc.kinds.contains(.dependency)
            let revKey = "\(acc.targetID.uuidString)->\(acc.sourceID.uuidString)"
            let revHasDep = directedBuckets[revKey]?.kinds.contains(.dependency) ?? false

            if !hasDep && !revHasDep {
                let a = acc.sourceID.uuidString < acc.targetID.uuidString ? acc.sourceID : acc.targetID
                let b = acc.sourceID.uuidString < acc.targetID.uuidString ? acc.targetID : acc.sourceID
                let canonKey = "undir:\(a.uuidString)<->\(b.uuidString)"
                if var existing = mergedBuckets[canonKey] {
                    existing.kinds.append(contentsOf: acc.kinds)
                    for n in acc.notes where existing.seenNotes.insert(n).inserted {
                        existing.notes.append(n)
                    }
                    existing.count += acc.count
                    mergedBuckets[canonKey] = existing
                } else {
                    mergedBuckets[canonKey] = PairAccumulator(
                        sourceID: a,
                        targetID: b,
                        kinds: acc.kinds,
                        notes: acc.notes,
                        seenNotes: acc.seenNotes,
                        count: acc.count
                    )
                }
            } else {
                mergedBuckets[key] = acc
            }
        }

        var rawEdges: [RawEdge] = mergedBuckets.keys.sorted().compactMap { key in
            guard let acc = mergedBuckets[key] else { return nil }
            let dominantKind = acc.kinds.min(by: { linkKindSortPriority($0) < linkKindSortPriority($1) }) ?? .reference
            let summaryNote: String
            if acc.notes.isEmpty {
                summaryNote = "\(acc.count) 项跨案关联"
            } else {
                summaryNote = acc.notes.prefix(2).joined(separator: "；")
            }
            return RawEdge(
                id: "proj-\(acc.sourceID.uuidString)-\(acc.targetID.uuidString)-\(dominantKind.rawValue)",
                sourceID: acc.sourceID,
                targetID: acc.targetID,
                kind: dominantKind,
                note: summaryNote,
                linkCount: acc.count,
                isCrossProject: true
            )
        }

        var rawEdgeIndexByPair: [String: Int] = [:]
        for (index, edge) in rawEdges.enumerated() {
            let pairKey = canonicalProjectPair(edge.sourceID, edge.targetID)
            if rawEdgeIndexByPair[pairKey] == nil {
                rawEdgeIndexByPair[pairKey] = index
            }
        }

        if includePartyLinks {
            let personByID = Dictionary(data.persons.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let conflicts = InterestConflictEngine.detect(in: data, includeArchived: includeArchived)
                .filter { !$0.isSoftHint }
            let conflictProjectPairs = Set(conflicts.map {
                canonicalProjectPair($0.ourProjectID, $0.opposingProjectID)
            })

            struct PartyPairAccumulator {
                var sourceID: UUID
                var targetID: UUID
                var labels: [String]
                var seenLabels: Set<String>
                var isConflict: Bool
            }
            var partyPairs: [String: PartyPairAccumulator] = [:]

            func addPartyPair(_ first: UUID, _ second: UUID, label: String) {
                guard first != second else { return }
                let pairKey = canonicalProjectPair(first, second)
                let sourceID = first.uuidString < second.uuidString ? first : second
                let targetID = first.uuidString < second.uuidString ? second : first
                var accumulator = partyPairs[pairKey] ?? PartyPairAccumulator(
                    sourceID: sourceID,
                    targetID: targetID,
                    labels: [],
                    seenLabels: [],
                    isConflict: conflictProjectPairs.contains(pairKey)
                )
                if accumulator.seenLabels.insert(label).inserted {
                    accumulator.labels.append(label)
                }
                accumulator.isConflict = accumulator.isConflict
                    || conflictProjectPairs.contains(pairKey)
                partyPairs[pairKey] = accumulator
            }

            // 真实利害冲突永远先入图，绝不因 hub 过滤而丢失。
            for conflict in conflicts {
                addPartyPair(
                    conflict.ourProjectID,
                    conflict.opposingProjectID,
                    label: "利害冲突"
                )
            }

            var projectIDsByPerson: [UUID: [UUID]] = [:]
            var ourProjectIDsByPerson: [UUID: Set<UUID>] = [:]
            for project in data.projects {
                for reference in project.parties {
                    if reference.side == .ours {
                        ourProjectIDsByPerson[reference.personId, default: []].insert(project.id)
                    }
                    if let existing = projectIDsByPerson[reference.personId],
                       existing.contains(project.id) {
                        continue
                    }
                    projectIDsByPerson[reference.personId, default: []].append(project.id)
                }
            }

            for personID in projectIDsByPerson.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
                let projectIDs = (projectIDsByPerson[personID] ?? [])
                    .sorted { $0.uuidString < $1.uuidString }
                guard projectIDs.count > 1 else { continue }
                guard projectIDs.count <= maxPartyCliqueProjects else { continue }
                let personName = personByID[personID]?.name ?? "当事人"
                let ourProjectIDs = ourProjectIDsByPerson[personID] ?? []
                for i in 0..<projectIDs.count {
                    for j in (i + 1)..<projectIDs.count {
                        if projectIDs.count > maxOurSideCliqueProjects,
                           ourProjectIDs.contains(projectIDs[i]),
                           ourProjectIDs.contains(projectIDs[j]) {
                            continue
                        }
                        addPartyPair(projectIDs[i], projectIDs[j], label: "共享当事人：\(personName)")
                    }
                }
            }

            for relation in data.personRelations.sorted(by: { $0.id.uuidString < $1.id.uuidString })
            where relation.fromId != relation.toId {
                let fromProjects = (projectIDsByPerson[relation.fromId] ?? [])
                    .sorted { $0.uuidString < $1.uuidString }
                let toProjects = (projectIDsByPerson[relation.toId] ?? [])
                    .sorted { $0.uuidString < $1.uuidString }
                guard !fromProjects.isEmpty, !toProjects.isEmpty else { continue }
                guard fromProjects.count * toProjects.count <= maxRelationCrossProduct else { continue }
                for fromProject in fromProjects {
                    for toProject in toProjects where fromProject != toProject {
                        addPartyPair(
                            fromProject,
                            toProject,
                            label: "\(relation.type.label)关联"
                        )
                    }
                }
            }

            for pairKey in partyPairs.keys.sorted() {
                guard let accumulator = partyPairs[pairKey] else { continue }
                let note = accumulator.labels.joined(separator: "；")
                let label = accumulator.labels.first(where: { $0.hasPrefix("共享当事人") })
                    ?? accumulator.labels.first(where: { $0.hasSuffix("关联") })
                    ?? accumulator.labels.first ?? ""
                if let existingIndex = rawEdgeIndexByPair[pairKey] {
                    let existing = rawEdges[existingIndex]
                    let mergedNote = existing.note.isEmpty ? note : "\(existing.note)；\(note)"
                    let mergedLabel = existing.label.isEmpty ? label : "\(existing.label)；\(label)"
                    let mergedKind: LinkKind = (accumulator.isConflict && existing.kind != .dependency)
                        ? .conflict
                        : existing.kind
                    rawEdges[existingIndex] = RawEdge(
                        id: existing.id,
                        sourceID: existing.sourceID,
                        targetID: existing.targetID,
                        kind: mergedKind,
                        note: mergedNote,
                        linkCount: existing.linkCount,
                        isCrossProject: true,
                        label: mergedLabel,
                        isConflictHighlight: existing.isConflictHighlight || accumulator.isConflict
                    )
                    continue
                }
                rawEdges.append(RawEdge(
                    id: "party-\(accumulator.sourceID.uuidString)-\(accumulator.targetID.uuidString)",
                    sourceID: accumulator.sourceID,
                    targetID: accumulator.targetID,
                    kind: accumulator.isConflict ? .conflict : .reference,
                    note: note,
                    linkCount: 1,
                    isCrossProject: true,
                    label: label,
                    isConflictHighlight: accumulator.isConflict
                ))
                rawEdgeIndexByPair[pairKey] = rawEdges.count - 1
            }
        }

        rawEdges.sort(by: rawEdgeDeterministicOrder)

        var adjacency: [UUID: [RawEdge]] = [:]
        for edge in rawEdges {
            adjacency[edge.sourceID, default: []].append(edge)
            adjacency[edge.targetID, default: []].append(edge)
        }

        func isProjectArchived(_ id: UUID) -> Bool {
            projectByID[id]?.isArchived ?? false
        }

        let (hopOf, sideOf, parentOf) = runBFS(
            centerID: centerID,
            maxHops: maxHops,
            adjacency: adjacency,
            includeArchived: includeArchived,
            isArchived: isProjectArchived,
            sortKey: { id in
                guard let p = projectByID[id] else { return ("", "", id.uuidString) }
                let y = projectYearLabel(project: p, nodes: nodesByProject[id] ?? [], fallback: now)
                return (y, p.name, id.uuidString)
            }
        )

        var finalHopOf = hopOf
        var finalSideOf = sideOf
        let finalParentOf = parentOf

        if includeAllCasesInProjectMode {
            let maxConnectedHop = hopOf.values.max() ?? 0
            let isolatedHop = maxConnectedHop + 1
            for project in data.projects where includeArchived || !project.isArchived {
                guard finalHopOf[project.id] == nil else { continue }
                finalHopOf[project.id] = isolatedHop
                finalSideOf[project.id] = .lateral
            }
        }

        let hiddenArchivedCount: Int
        if includeAllCasesInProjectMode {
            hiddenArchivedCount = includeArchived
                ? 0
                : data.projects.filter { $0.isArchived && $0.id != centerID }.count
        } else if includeArchived {
            hiddenArchivedCount = 0
        } else {
            let (fullHopOf, _, _) = runBFS(
                centerID: centerID,
                maxHops: maxHops,
                adjacency: adjacency,
                includeArchived: true,
                isArchived: isProjectArchived,
                sortKey: { id in ("", "", id.uuidString) }
            )
            hiddenArchivedCount = fullHopOf.keys.reduce(into: 0) { count, id in
                if id != centerID && isProjectArchived(id) {
                    count += 1
                }
            }
        }

        var items: [RelationItem] = []
        items.reserveCapacity(finalHopOf.count)
        for (id, hop) in finalHopOf {
            guard let project = projectByID[id] else { continue }
            items.append(projectRelationItem(
                project: project,
                hop: hop,
                side: finalSideOf[id] ?? .lateral,
                parentHopItemID: finalParentOf[id],
                nodes: nodesByProject[id] ?? [],
                now: now
            ))
        }
        items.sort(by: itemDeterministicOrder)

        let includedIDs = Set(items.map(\.id))
        let edges: [RelationEdge] = rawEdges
            .filter { includedIDs.contains($0.sourceID) && includedIDs.contains($0.targetID) }
            .map(\.relationEdge)

        let budgeted = pruneToBudget(
            items: items,
            edges: edges,
            centerID: centerID
        )
        return RelationSubgraph(
            focus: .project(centerID),
            centerID: centerID,
            items: budgeted.items,
            edges: budgeted.edges,
            hiddenArchivedCount: hiddenArchivedCount,
            truncatedItemCount: budgeted.truncatedItemCount
        )
    }

    // MARK: - Person (Unified People) Mode Extraction

    /// 人员模式图顶点键：隔离 Person.id 与 Project.id，避免跨实体 UUID 碰撞。
    private enum EntityKey: Hashable {
        case person(UUID)
        case project(UUID)

        var rawID: UUID {
            switch self {
            case .person(let id), .project(let id): return id
            }
        }
    }

    private struct KeyedRawEdge {
        let sourceKey: EntityKey
        let targetKey: EntityKey
        let raw: RawEdge
    }

    private static func extractPersonSubgraph(
        centerID: UUID,
        maxHops: Int?,
        includeArchived: Bool,
        data: AppData,
        now: Date
    ) -> RelationSubgraph {
        let personByID = Dictionary(data.persons.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard personByID[centerID] != nil else {
            return RelationSubgraph(
                focus: .person(centerID),
                centerID: centerID,
                items: [],
                edges: [],
                hiddenArchivedCount: 0
            )
        }

        let projectByID = Dictionary(data.projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let nodesByProject = Dictionary(grouping: data.nodes, by: \.projectID)
        let conflicts = InterestConflictEngine.detect(in: data, includeArchived: includeArchived)
            .filter { !$0.isSoftHint }

        var conflictPersonProjectPairs: Set<String> = []
        var conflictRelationPairs: Set<String> = []
        var conflictCountByPerson: [UUID: Int] = [:]
        for conflict in conflicts {
            conflictPersonProjectPairs.insert(
                personProjectKey(conflict.ourPersonID, conflict.ourProjectID)
            )
            conflictPersonProjectPairs.insert(
                personProjectKey(conflict.opposingPersonID, conflict.opposingProjectID)
            )
            conflictCountByPerson[conflict.ourPersonID, default: 0] += 1
            if conflict.opposingPersonID != conflict.ourPersonID {
                conflictCountByPerson[conflict.opposingPersonID, default: 0] += 1
            }
            if let relationType = conflict.relationType {
                conflictRelationPairs.insert(
                    personPairKey(
                        conflict.ourPersonID,
                        conflict.opposingPersonID,
                        relationType
                    )
                )
            }
        }

        var projectsByPerson: [UUID: Set<UUID>] = [:]
        var keyedEdges: [KeyedRawEdge] = []
        var seenEdgeIDs: Set<String> = []

        for project in data.projects {
            for reference in project.parties where personByID[reference.personId] != nil {
                projectsByPerson[reference.personId, default: []].insert(project.id)
                let edgeID = "party-\(reference.personId.uuidString)-\(project.id.uuidString)"
                guard seenEdgeIDs.insert(edgeID).inserted else { continue }
                let roleText = reference.role?.label ?? "当事人"
                let sideText = reference.side?.label ?? "未定"
                let label = "\(roleText)·\(sideText)"
                keyedEdges.append(KeyedRawEdge(
                    sourceKey: .person(reference.personId),
                    targetKey: .project(project.id),
                    raw: RawEdge(
                        id: edgeID,
                        sourceID: reference.personId,
                        targetID: project.id,
                        kind: .reference,
                        note: label,
                        linkCount: 1,
                        isCrossProject: false,
                        label: label,
                        isConflictHighlight: conflictPersonProjectPairs.contains(
                            personProjectKey(reference.personId, project.id)
                        )
                    )
                ))
            }
            for handler in project.handlers where personByID[handler.personId] != nil {
                projectsByPerson[handler.personId, default: []].insert(project.id)
                let edgeID = "handler-\(handler.personId.uuidString)-\(project.id.uuidString)-\(handler.role.rawValue)"
                guard seenEdgeIDs.insert(edgeID).inserted else { continue }
                let label = handler.role.label
                keyedEdges.append(KeyedRawEdge(
                    sourceKey: .person(handler.personId),
                    targetKey: .project(project.id),
                    raw: RawEdge(
                        id: edgeID,
                        sourceID: handler.personId,
                        targetID: project.id,
                        kind: .reference,
                        note: handler.note.trimmedNonEmpty ?? label,
                        linkCount: 1,
                        isCrossProject: false,
                        label: label,
                        isConflictHighlight: false
                    )
                ))
            }
        }

        for relation in data.personRelations
        where relation.fromId != relation.toId
            && personByID[relation.fromId] != nil
            && personByID[relation.toId] != nil {
            let edgeID = "personrel-\(relation.id.uuidString)"
            guard seenEdgeIDs.insert(edgeID).inserted else { continue }
            let label = relation.type.outgoingLabel
            let trimmedNote = relation.note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            keyedEdges.append(KeyedRawEdge(
                sourceKey: .person(relation.fromId),
                targetKey: .person(relation.toId),
                raw: RawEdge(
                    id: edgeID,
                    sourceID: relation.fromId,
                    targetID: relation.toId,
                    kind: .reference,
                    note: trimmedNote.isEmpty ? label : trimmedNote,
                    linkCount: 1,
                    isCrossProject: false,
                    label: label,
                    isConflictHighlight: conflictRelationPairs.contains(
                        personPairKey(relation.fromId, relation.toId, relation.type)
                    )
                )
            ))
        }

        keyedEdges.sort { rawEdgeDeterministicOrder($0.raw, $1.raw) }

        var adjacency: [EntityKey: [KeyedRawEdge]] = [:]
        for edge in keyedEdges {
            adjacency[edge.sourceKey, default: []].append(edge)
            adjacency[edge.targetKey, default: []].append(edge)
        }

        func isArchivedKey(_ key: EntityKey) -> Bool {
            switch key {
            case .person: return false
            case .project(let id): return projectByID[id]?.isArchived ?? false
            }
        }

        let centerKey = EntityKey.person(centerID)
        let (hopOf, sideOf, parentOf) = runBFS(
            centerID: centerKey,
            maxHops: maxHops,
            adjacency: adjacency,
            endpoints: { ($0.sourceKey, $0.targetKey, $0.raw.kind) },
            includeArchived: includeArchived,
            isArchived: isArchivedKey,
            sortKey: { key in
                switch key {
                case .person(let id):
                    guard let person = personByID[id] else { return ("", "", id.uuidString) }
                    return ("人员", person.name, id.uuidString)
                case .project(let id):
                    guard let project = projectByID[id] else { return ("", "", id.uuidString) }
                    let year = projectYearLabel(
                        project: project,
                        nodes: nodesByProject[id] ?? [],
                        fallback: now
                    )
                    return (year, project.name, id.uuidString)
                }
            },
            shouldExpand: { key, _ in
                guard case .person = key else { return true }
                let projectEdgeCount = (adjacency[key] ?? []).reduce(into: 0) { count, edge in
                    let other = edge.sourceKey == key ? edge.targetKey : edge.sourceKey
                    if case .project = other { count += 1 }
                }
                return projectEdgeCount <= 20
            }
        )

        let hiddenArchivedCount: Int
        if includeArchived {
            hiddenArchivedCount = 0
        } else {
            let (fullHopOf, _, _) = runBFS(
                centerID: centerKey,
                maxHops: maxHops,
                adjacency: adjacency,
                endpoints: { ($0.sourceKey, $0.targetKey, $0.raw.kind) },
                includeArchived: true,
                isArchived: isArchivedKey,
                sortKey: { key in ("", "", key.rawID.uuidString) }
            )
            hiddenArchivedCount = fullHopOf.keys.reduce(into: 0) { count, key in
                if key != centerKey && isArchivedKey(key) {
                    count += 1
                }
            }
        }

        var items: [RelationItem] = []
        items.reserveCapacity(hopOf.count)
        for (key, hop) in hopOf {
            switch key {
            case .person(let id):
                guard let person = personByID[id] else { continue }
                let caseCount = (projectsByPerson[id] ?? []).filter {
                    includeArchived || !(projectByID[$0]?.isArchived ?? false)
                }.count
                items.append(RelationItem(
                    id: id,
                    hop: hop,
                    side: sideOf[key] ?? .lateral,
                    title: person.name,
                    caseName: person.kind.label,
                    caseNumber: nil,
                    color: personColor(for: person.kind),
                    customColorHex: nil,
                    isArchived: false,
                    yearLabel: "",
                    status: nil,
                    deadlineKind: nil,
                    isOverdue: false,
                    parentHopItemID: parentOf[key]?.rawID,
                    nodeCount: caseCount,
                    attachmentCount: 0,
                    isPerson: true,
                    personKind: person.kind,
                    conflictCount: conflictCountByPerson[id] ?? 0
                ))
            case .project(let id):
                guard let project = projectByID[id] else { continue }
                items.append(projectRelationItem(
                    project: project,
                    hop: hop,
                    side: sideOf[key] ?? .lateral,
                    parentHopItemID: parentOf[key]?.rawID,
                    nodes: nodesByProject[id] ?? [],
                    now: now
                ))
            }
        }
        items.sort(by: itemDeterministicOrder)

        let includedKeys = Set(items.map {
            $0.isPerson ? EntityKey.person($0.id) : EntityKey.project($0.id)
        })
        let edges: [RelationEdge] = keyedEdges
            .filter { includedKeys.contains($0.sourceKey) && includedKeys.contains($0.targetKey) }
            .map(\.raw.relationEdge)

        let directRelationIDs = Set(data.personRelations.compactMap { relation -> UUID? in
            if relation.fromId == centerID { return relation.toId }
            if relation.toId == centerID { return relation.fromId }
            return nil
        })
        let budgeted = pruneToBudget(
            items: items,
            edges: edges,
            centerID: centerID,
            directRelationIDs: directRelationIDs,
            prioritizeDirectAndConflictBeforeHop: true
        )
        return RelationSubgraph(
            focus: .person(centerID),
            centerID: centerID,
            items: budgeted.items,
            edges: budgeted.edges,
            hiddenArchivedCount: hiddenArchivedCount,
            truncatedItemCount: budgeted.truncatedItemCount
        )
    }

    // MARK: - Deterministic Unlimited BFS

    private static func pruneToBudget(
        items: [RelationItem],
        edges: [RelationEdge],
        centerID: UUID,
        directRelationIDs: Set<UUID> = [],
        prioritizeDirectAndConflictBeforeHop: Bool = false
    ) -> (items: [RelationItem], edges: [RelationEdge], truncatedItemCount: Int) {
        guard items.count > maxSubgraphItems else {
            return (items, cappedEdges(edges, items: items), 0)
        }

        let conflictIDs = Set(edges.filter {
            $0.isConflictHighlight || $0.kind == .conflict
        }.flatMap { [$0.sourceID, $0.targetID] })
        var degreeByID: [UUID: Int] = [:]
        for edge in edges {
            degreeByID[edge.sourceID, default: 0] += 1
            degreeByID[edge.targetID, default: 0] += 1
        }

        let ranked = items.sorted { lhs, rhs in
            let lhsCenter = (lhs.id == centerID && lhs.hop == 0) ? 0 : 1
            let rhsCenter = (rhs.id == centerID && rhs.hop == 0) ? 0 : 1
            if lhsCenter != rhsCenter { return lhsCenter < rhsCenter }
            let lhsDirect = (lhs.isPerson && directRelationIDs.contains(lhs.id)) ? 0 : 1
            let rhsDirect = (rhs.isPerson && directRelationIDs.contains(rhs.id)) ? 0 : 1
            let lhsConflict = conflictIDs.contains(lhs.id) || lhs.conflictCount > 0 ? 0 : 1
            let rhsConflict = conflictIDs.contains(rhs.id) || rhs.conflictCount > 0 ? 0 : 1
            if prioritizeDirectAndConflictBeforeHop {
                if lhsDirect != rhsDirect { return lhsDirect < rhsDirect }
                if lhsConflict != rhsConflict { return lhsConflict < rhsConflict }
                if lhs.hop != rhs.hop { return lhs.hop < rhs.hop }
            } else {
                if lhs.hop != rhs.hop { return lhs.hop < rhs.hop }
                if lhsDirect != rhsDirect { return lhsDirect < rhsDirect }
                if lhsConflict != rhsConflict { return lhsConflict < rhsConflict }
            }
            if lhs.isArchived != rhs.isArchived { return !lhs.isArchived && rhs.isArchived }
            let lhsDegree = degreeByID[lhs.id, default: 0] + lhs.conflictCount
            let rhsDegree = degreeByID[rhs.id, default: 0] + rhs.conflictCount
            if lhsDegree != rhsDegree { return lhsDegree > rhsDegree }
            if lhs.yearLabel != rhs.yearLabel { return lhs.yearLabel > rhs.yearLabel }
            if lhs.title != rhs.title { return lhs.title < rhs.title }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        let kept = Array(ranked.prefix(maxSubgraphItems))
        let keptIDs = Set(kept.map(\.id))
        let keptEdges = edges.filter {
            keptIDs.contains($0.sourceID) && keptIDs.contains($0.targetID)
        }
        return (
            kept,
            cappedEdges(keptEdges, items: kept),
            items.count - kept.count
        )
    }

    private static func cappedEdges(
        _ edges: [RelationEdge],
        items: [RelationItem]
    ) -> [RelationEdge] {
        guard edges.count > maxSubgraphEdges else { return edges }
        let hopByID = Dictionary(items.map { ($0.id, $0.hop) }, uniquingKeysWith: { min($0, $1) })
        let sorted = edges.sorted { lhs, rhs in
            let lhsConflict = lhs.isConflictHighlight || lhs.kind == .conflict
            let rhsConflict = rhs.isConflictHighlight || rhs.kind == .conflict
            if lhsConflict != rhsConflict { return lhsConflict && !rhsConflict }
            let lhsHop = min(
                hopByID[lhs.sourceID] ?? Int.max,
                hopByID[lhs.targetID] ?? Int.max
            )
            let rhsHop = min(
                hopByID[rhs.sourceID] ?? Int.max,
                hopByID[rhs.targetID] ?? Int.max
            )
            if lhsHop != rhsHop { return lhsHop < rhsHop }
            let lhsPriority = linkKindSortPriority(lhs.kind)
            let rhsPriority = linkKindSortPriority(rhs.kind)
            if lhsPriority != rhsPriority { return lhsPriority < rhsPriority }
            return lhs.id < rhs.id
        }
        return Array(sorted.prefix(maxSubgraphEdges))
    }

    private static func runBFS(
        centerID: UUID,
        maxHops: Int?,
        adjacency: [UUID: [RawEdge]],
        includeArchived: Bool,
        isArchived: (UUID) -> Bool,
        sortKey: (UUID) -> (String, String, String),
        shouldExpand: (UUID, Int) -> Bool = { _, _ in true }
    ) -> (hopOf: [UUID: Int], sideOf: [UUID: RelationSide], parentOf: [UUID: UUID]) {
        runBFS(
            centerID: centerID,
            maxHops: maxHops,
            adjacency: adjacency,
            endpoints: { ($0.sourceID, $0.targetID, $0.kind) },
            includeArchived: includeArchived,
            isArchived: isArchived,
            sortKey: sortKey,
            shouldExpand: shouldExpand
        )
    }

    private static func runBFS<Vertex: Hashable, Edge>(
        centerID: Vertex,
        maxHops: Int?,
        adjacency: [Vertex: [Edge]],
        endpoints: (Edge) -> (source: Vertex, target: Vertex, kind: LinkKind),
        includeArchived: Bool,
        isArchived: (Vertex) -> Bool,
        sortKey: (Vertex) -> (String, String, String),
        shouldExpand: (Vertex, Int) -> Bool = { _, _ in true }
    ) -> (hopOf: [Vertex: Int], sideOf: [Vertex: RelationSide], parentOf: [Vertex: Vertex]) {
        var hopOf: [Vertex: Int] = [centerID: 0]
        var sideOf: [Vertex: RelationSide] = [centerID: .center]
        var parentOf: [Vertex: Vertex] = [:]

        // Hop 1 发现与方位判定
        let centerEdges = adjacency[centerID] ?? []
        var hop1EdgeMap: [Vertex: [(source: Vertex, target: Vertex, kind: LinkKind)]] = [:]
        for edge in centerEdges {
            let ep = endpoints(edge)
            let other = ep.source == centerID ? ep.target : ep.source
            guard other != centerID else { continue }
            if !includeArchived && isArchived(other) { continue }
            hop1EdgeMap[other, default: []].append(ep)
        }

        var hop1IDs: [Vertex] = []
        hop1IDs.reserveCapacity(hop1EdgeMap.count)
        for (neighbor, edges) in hop1EdgeMap {
            hopOf[neighbor] = 1
            let hasUpstreamDep = edges.contains { $0.kind == .dependency && $0.source == neighbor && $0.target == centerID }
            let hasDownstreamDep = edges.contains { $0.kind == .dependency && $0.source == centerID && $0.target == neighbor }
            if hasUpstreamDep && !hasDownstreamDep {
                sideOf[neighbor] = .upstream
            } else if hasDownstreamDep && !hasUpstreamDep {
                sideOf[neighbor] = .downstream
            } else {
                sideOf[neighbor] = .lateral
            }
            hop1IDs.append(neighbor)
        }

        // Hop 1 确定性排序（先因果上游/下游，再横向关联，确保 Hop 2 优先归属到因果链）
        sortFrontier(&hop1IDs, sideOf: sideOf, sortKey: sortKey)

        // 逐层推进：每层先经由 .dependency 边发现，再经由非依赖边发现。
        // 这样既保持 Hop 1/2 的历史结果完全一致，也能无上限地遍历整个连通分量。
        var frontier = hop1IDs
        var currentHop = 1

        while !frontier.isEmpty {
            if let maxHops, currentHop >= maxHops { break }
            let nextHop = currentHop + 1
            var discovered: [Vertex] = []

            for dependencyOnly in [true, false] {
                for parentID in frontier {
                    guard shouldExpand(parentID, currentHop) else { continue }
                    let parentSide = sideOf[parentID] ?? .lateral
                    for edge in adjacency[parentID] ?? [] {
                        let ep = endpoints(edge)
                        if dependencyOnly && ep.kind != .dependency { continue }
                        if !dependencyOnly && ep.kind == .dependency { continue }
                        let candidate = ep.source == parentID ? ep.target : ep.source
                        guard hopOf[candidate] == nil else { continue }
                        if !includeArchived && isArchived(candidate) { continue }
                        hopOf[candidate] = nextHop
                        sideOf[candidate] = parentSide
                        parentOf[candidate] = parentID
                        discovered.append(candidate)
                    }
                }
            }

            sortFrontier(&discovered, sideOf: sideOf, sortKey: sortKey)
            frontier = discovered
            currentHop = nextHop
        }

        return (hopOf, sideOf, parentOf)
    }

    private static func sortFrontier<Vertex: Hashable>(
        _ ids: inout [Vertex],
        sideOf: [Vertex: RelationSide],
        sortKey: (Vertex) -> (String, String, String)
    ) {
        ids.sort { lhs, rhs in
            let lSide = sideSortPriority(sideOf[lhs] ?? .lateral)
            let rSide = sideSortPriority(sideOf[rhs] ?? .lateral)
            if lSide != rSide { return lSide < rSide }
            return sortKey(lhs) < sortKey(rhs)
        }
    }

    // MARK: - Fast Global Search

    static func search(
        query: String,
        data: AppData,
        includeArchived: Bool
    ) -> [QuickSearchMatch] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let needle = trimmed.lowercased()

        let projectByID = Dictionary(data.projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let personByID = Dictionary(data.persons.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let personNameMap = personByID.mapValues(\.name)
        let nodeByID = Dictionary(data.nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let nodesByProject = Dictionary(grouping: data.nodes, by: \.projectID)
        let now = Date()

        var bestByFocus: [RelationFocus: QuickSearchMatch] = [:]

        func record(_ candidate: QuickSearchMatch) {
            if let existing = bestByFocus[candidate.focus] {
                if candidate.score > existing.score {
                    bestByFocus[candidate.focus] = candidate
                }
            } else {
                bestByFocus[candidate.focus] = candidate
            }
        }

        // 1. 检索案件（案号 / 档案号 / 案名 / 业务项目 / 法院 / 登记单位 / 案由 / 阶段 / 事由 / 风险提示 / 当事人 / 经办人）
        for project in data.projects {
            if !includeArchived && project.isArchived { continue }
            let year = projectYearLabel(project: project, nodes: nodesByProject[project.id] ?? [], fallback: now)
            let displayCaseNumber = project.effectiveCaseNumber
            let displayCourt = project.effectiveCourt
            let displayArchive = project.archiveNumber.trimmedNonEmpty ?? project.ledgerArchiveNumber
            var subtitleParts: [String] = []
            if displayCaseNumber == nil, let archive = displayArchive, !archive.isEmpty {
                subtitleParts.append("档案号 \(archive)")
            }
            subtitleParts.append(contentsOf: [displayCaseNumber, displayCourt]
                .compactMap { $0 }
                .filter { !$0.isEmpty })
            let subtitle = subtitleParts.isEmpty ? (project.partyDisplayText(personNames: personNameMap) ?? "案件") : subtitleParts.joined(separator: " · ")

            var bestScore = 0
            var bestReason = ""

            for cn in project.allCaseNumbers {
                considerMatch(cn, needle: needle, exact: 1000, prefix: 950, contains: 900, reason: "匹配案号", bestScore: &bestScore, bestReason: &bestReason)
            }
            let projectFields: [(String?, Int, Int, Int, String)] = [
                (displayArchive, 990, 940, 890, "匹配档案号"),
                (project.name, 980, 920, 820, "匹配案件"),
                (project.businessProject, 860, 790, 720, "匹配项目"),
                (project.registrationUnit, 760, 690, 630, "匹配登记单位"),
                (project.ledgerRegistrationUnit, 760, 690, 630, "匹配登记单位"),
                (project.ledgerCauseOfAction, 750, 680, 620, "匹配案由"),
                (project.ledgerCaseStage, 720, 650, 590, "匹配阶段"),
                (project.ledgerCaseSummary, 650, 610, 570, "匹配事由"),
            ]
            for (text, e, p, c, reason) in projectFields {
                considerMatch(text, needle: needle, exact: e, prefix: p, contains: c, reason: reason, bestScore: &bestScore, bestReason: &bestReason)
            }
            for court in project.allCourts {
                considerMatch(court, needle: needle, exact: 740, prefix: 660, contains: 600, reason: "匹配法院", bestScore: &bestScore, bestReason: &bestReason)
            }
            for proceeding in project.proceedings {
                considerMatch(proceeding.stage.label, needle: needle, exact: 720, prefix: 650, contains: 590, reason: "匹配阶段", bestScore: &bestScore, bestReason: &bestReason)
            }
            for highlight in project.riskHighlights {
                considerMatch(highlight, needle: needle, exact: 710, prefix: 645, contains: 585, reason: "匹配风险提示", bestScore: &bestScore, bestReason: &bestReason)
            }

            // 当事人：遍历引用（人员姓名 / 别名 / 律所 / 地位 / 归属都可命中）；无引用时回退旧字段。
            var hasPartyRefs = false
            for reference in project.parties {
                hasPartyRefs = true
                if let person = personByID[reference.personId] {
                    considerMatch(person.name, needle: needle, exact: 840, prefix: 760, contains: 700, reason: "匹配当事人", bestScore: &bestScore, bestReason: &bestReason)
                    for alias in person.aliases {
                        considerMatch(alias, needle: needle, exact: 830, prefix: 750, contains: 690, reason: "匹配当事人", bestScore: &bestScore, bestReason: &bestReason)
                    }
                    considerMatch(person.lawFirm, needle: needle, exact: 730, prefix: 665, contains: 605, reason: "匹配当事人", bestScore: &bestScore, bestReason: &bestReason)
                }
                considerMatch(reference.role?.label, needle: needle, exact: 840, prefix: 760, contains: 700, reason: "匹配当事人", bestScore: &bestScore, bestReason: &bestReason)
                considerMatch(reference.side?.label, needle: needle, exact: 840, prefix: 760, contains: 700, reason: "匹配当事人", bestScore: &bestScore, bestReason: &bestReason)
            }
            if !hasPartyRefs {
                for text in [project.clientName, project.partyRole?.label, project.partySide?.label] {
                    considerMatch(text, needle: needle, exact: 840, prefix: 760, contains: 700, reason: "匹配当事人", bestScore: &bestScore, bestReason: &bestReason)
                }
            }

            // 经办人员（代理律师 / 内部联系人）
            for handler in project.handlers {
                if let person = personByID[handler.personId] {
                    considerMatch(person.name, needle: needle, exact: 800, prefix: 730, contains: 670, reason: "匹配经办人员", bestScore: &bestScore, bestReason: &bestReason)
                    for alias in person.aliases {
                        considerMatch(alias, needle: needle, exact: 790, prefix: 720, contains: 660, reason: "匹配经办人员", bestScore: &bestScore, bestReason: &bestReason)
                    }
                    considerMatch(person.lawFirm, needle: needle, exact: 750, prefix: 685, contains: 625, reason: "匹配律所", bestScore: &bestScore, bestReason: &bestReason)
                }
                considerMatch(handler.role.label, needle: needle, exact: 700, prefix: 640, contains: 580, reason: "匹配经办人员", bestScore: &bestScore, bestReason: &bestReason)
                considerMatch(handler.note, needle: needle, exact: 640, prefix: 600, contains: 560, reason: "匹配经办人员", bestScore: &bestScore, bestReason: &bestReason)
            }

            if bestScore > 0 {
                record(QuickSearchMatch(
                    id: "project-\(project.id.uuidString)",
                    focus: .project(project.id),
                    title: project.name,
                    subtitle: subtitle,
                    matchReason: bestReason,
                    color: project.color,
                    customColorHex: project.customColorHex,
                    isArchived: project.isArchived,
                    yearLabel: year,
                    score: bestScore
                ))
            }
        }

        // 2. 检索节点（标题 / 摘要 / 备注）
        for node in data.nodes {
            let project = projectByID[node.projectID]
            let archived = project?.isArchived ?? false
            if !includeArchived && archived { continue }

            var bestScore = 0
            var bestReason = ""

            for (text, e, p, c, reason) in [
                (node.title as String?, 960, 900, 800, "匹配节点"),
                (node.scopeSummary, 620, 590, 560, "匹配节点摘要"),
                (node.notes, 580, 550, 520, "匹配节点备注"),
            ] {
                considerMatch(text, needle: needle, exact: e, prefix: p, contains: c, reason: reason, bestScore: &bestScore, bestReason: &bestReason)
            }
            for attachment in node.attachments {
                let reason = "匹配文档：\(attachment.displayName)"
                for (text, e, p, c) in [
                    (attachment.displayName as String?, 995, 965, 940),
                    (attachment.originalFileName as String?, 990, 960, 935),
                    (attachment.note, 625, 595, 565),
                ] {
                    considerMatch(text, needle: needle, exact: e, prefix: p, contains: c, reason: reason, bestScore: &bestScore, bestReason: &bestReason)
                }
            }
            for link in node.documentLinks {
                let reason = "匹配外链：\(link.displayName)"
                for (text, e, p, c) in [
                    (link.displayName as String?, 930, 900, 870),
                    (link.note.flatMap { $0.isEmpty ? nil : $0 }, 640, 610, 575),
                    (link.urlString as String?, 600, 575, 545),
                ] {
                    considerMatch(text, needle: needle, exact: e, prefix: p, contains: c, reason: reason, bestScore: &bestScore, bestReason: &bestReason)
                }
            }

            if bestScore > 0 {
                let subtitle = [project?.name, project?.effectiveCaseNumber].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                record(QuickSearchMatch(
                    id: "node-\(node.id.uuidString)",
                    focus: .node(node.id),
                    title: node.title,
                    subtitle: subtitle,
                    matchReason: bestReason,
                    color: project?.color ?? .blue,
                    customColorHex: project?.customColorHex,
                    isArchived: archived,
                    yearLabel: yearString(from: node.start),
                    score: bestScore
                ))
            }
        }

        // 3. 检索连线备注（返回关联源/目标节点，保留原备注片段）
        for link in data.links where !link.note.isEmpty {
            guard let s = matchScore(text: link.note, needle: needle, exact: 890, prefix: 860, contains: 750) else {
                continue
            }
            guard let srcNode = nodeByID[link.sourceNodeID],
                  let dstNode = nodeByID[link.targetNodeID] else { continue }
            let srcProject = projectByID[srcNode.projectID]
            let dstProject = projectByID[dstNode.projectID]
            let srcArchived = srcProject?.isArchived ?? false
            let dstArchived = dstProject?.isArchived ?? false

            let chosenNode: Node
            let chosenProject: Project?
            let chosenArchived: Bool
            if includeArchived || !srcArchived {
                chosenNode = srcNode
                chosenProject = srcProject
                chosenArchived = srcArchived
            } else if !dstArchived {
                chosenNode = dstNode
                chosenProject = dstProject
                chosenArchived = dstArchived
            } else {
                continue
            }

            let snippet = link.note.count > 26 ? String(link.note.prefix(26)) + "…" : link.note
            let isCross = srcNode.projectID != dstNode.projectID
            let prefixLabel = isCross ? "匹配跨案备注：" : "匹配关联备注："
            let subtitle = [chosenProject?.name, chosenProject?.caseNumber].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")

            record(QuickSearchMatch(
                id: "link-\(link.id.uuidString)-\(chosenNode.id.uuidString)",
                focus: .node(chosenNode.id),
                title: chosenNode.title,
                subtitle: subtitle,
                matchReason: "\(prefixLabel)\(snippet)",
                color: chosenProject?.color ?? .blue,
                customColorHex: chosenProject?.customColorHex,
                isArchived: chosenArchived,
                yearLabel: yearString(from: chosenNode.start),
                score: s
            ))
        }

        return bestByFocus.values.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.isArchived != rhs.isArchived { return !lhs.isArchived }
            if lhs.yearLabel != rhs.yearLabel { return lhs.yearLabel > rhs.yearLabel }
            if lhs.title != rhs.title { return lhs.title < rhs.title }
            return lhs.id < rhs.id
        }
    }

    /// 人员库快速检索：姓名 / 别名 / 律所 / 联系电话 / 备注。与关系图谱检索独立，供 ⌘K 人员跳转使用。
    static func searchPersons(query: String, data: AppData) -> [PersonSearchMatch] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let needle = trimmed.lowercased()

        var matches: [PersonSearchMatch] = []
        for person in data.persons {
            var bestScore = 0
            var bestReason = ""

            for (text, e, p, c, reason) in [
                (person.name as String?, 880, 820, 760, "匹配人员姓名"),
                (person.lawFirm, 790, 730, 670, "匹配律所"),
                (person.phone, 780, 720, 660, "匹配联系电话"),
                (person.note, 620, 590, 560, "匹配人员备注"),
            ] {
                considerMatch(text, needle: needle, exact: e, prefix: p, contains: c, reason: reason, bestScore: &bestScore, bestReason: &bestReason)
            }
            for alias in person.aliases {
                considerMatch(alias, needle: needle, exact: 850, prefix: 790, contains: 730, reason: "匹配人员别名", bestScore: &bestScore, bestReason: &bestReason)
            }

            guard bestScore > 0 else { continue }
            let subtitle = [person.kind.label, person.lawFirm, person.phone]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
            matches.append(PersonSearchMatch(
                id: "person-\(person.id.uuidString)",
                personID: person.id,
                name: person.name,
                kind: person.kind,
                subtitle: subtitle,
                matchReason: bestReason,
                score: bestScore
            ))
        }

        return matches.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.name != rhs.name { return lhs.name < rhs.name }
            return lhs.id < rhs.id
        }
    }

    // MARK: - Helpers

    private static func considerMatch(
        _ text: String?,
        needle: String,
        exact: Int,
        prefix: Int,
        contains: Int,
        reason: String,
        bestScore: inout Int,
        bestReason: inout String
    ) {
        guard let text,
              let s = matchScore(text: text, needle: needle, exact: exact, prefix: prefix, contains: contains),
              s > bestScore else { return }
        bestScore = s
        bestReason = reason
    }

    private static func matchScore(
        text: String,
        needle: String,
        exact: Int,
        prefix: Int,
        contains: Int
    ) -> Int? {
        let lower = text.lowercased()
        if lower == needle { return exact }
        if lower.hasPrefix(needle) { return prefix }
        if lower.contains(needle) { return contains }
        return nil
    }

    private static func canonicalProjectPair(_ first: UUID, _ second: UUID) -> String {
        first.uuidString < second.uuidString
            ? "\(first.uuidString)|\(second.uuidString)"
            : "\(second.uuidString)|\(first.uuidString)"
    }

    private static func personProjectKey(_ personID: UUID, _ projectID: UUID) -> String {
        "\(personID.uuidString)|\(projectID.uuidString)"
    }

    private static func personPairKey(
        _ first: UUID,
        _ second: UUID,
        _ type: PersonRelationType?
    ) -> String {
        let low = first.uuidString < second.uuidString
            ? first.uuidString
            : second.uuidString
        let high = first.uuidString < second.uuidString
            ? second.uuidString
            : first.uuidString
        return type.map { "\(low)|\(high)|\($0.rawValue)" } ?? "\(low)|\(high)|*"
    }

    private static func personColor(for kind: PersonKind) -> ProjectColor {
        switch kind {
        case .natural: return .blue
        case .legalEntity: return .teal
        case .otherOrganization: return .orange
        case .lawyer: return .purple
        case .internalContact: return .green
        }
    }

    private static func linkKindSortPriority(_ kind: LinkKind) -> Int {
        switch kind {
        case .dependency: return 0
        case .conflict: return 1
        case .sharedEvidence: return 2
        case .reference: return 3
        }
    }

    private static func sideSortPriority(_ side: RelationSide) -> Int {
        switch side {
        case .center: return 0
        case .upstream: return 1
        case .downstream: return 2
        case .lateral: return 3
        }
    }

    private static func itemDeterministicOrder(_ lhs: RelationItem, _ rhs: RelationItem) -> Bool {
        if lhs.hop != rhs.hop { return lhs.hop < rhs.hop }
        let ls = sideSortPriority(lhs.side)
        let rs = sideSortPriority(rhs.side)
        if ls != rs { return ls < rs }
        if lhs.yearLabel != rhs.yearLabel { return lhs.yearLabel < rhs.yearLabel }
        if lhs.caseName != rhs.caseName { return lhs.caseName < rhs.caseName }
        if lhs.title != rhs.title { return lhs.title < rhs.title }
        if lhs.id.uuidString != rhs.id.uuidString { return lhs.id.uuidString < rhs.id.uuidString }
        return lhs.isPerson && !rhs.isPerson
    }

    private static func yearString(from date: Date) -> String {
        String(gregorianCalendar.component(.year, from: date))
    }

    private static func projectYearLabel(project: Project, nodes: [Node], fallback: Date) -> String {
        if let cn = project.effectiveCaseNumber, let parsed = extractFirstYear(from: cn) {
            return parsed
        }
        if let earliest = nodes.map(\.start).min() {
            return yearString(from: earliest)
        }
        return yearString(from: fallback)
    }

    private static func extractFirstYear(from text: String) -> String? {
        let scalars = Array(text.unicodeScalars)
        guard scalars.count >= 4 else { return nil }
        for i in 0...(scalars.count - 4) {
            let s0 = scalars[i].value
            let s1 = scalars[i + 1].value
            let s2 = scalars[i + 2].value
            let s3 = scalars[i + 3].value
            // ASCII digits '0' (48) .. '9' (57)
            if (s0 == 50 && s1 == 48) // "20xx"
                && (s2 >= 48 && s2 <= 57)
                && (s3 >= 48 && s3 <= 57) {
                return String(String.UnicodeScalarView(scalars[i..<(i + 4)]))
            }
        }
        return nil
    }
}
