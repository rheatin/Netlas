import SwiftUI

/// 新建 / 编辑节点关联与跨案交集弹窗。
/// 锚定到 `currentNode`，支持选择方向（上游来源 / 下游影响）、4 种关联类型、交集说明与完成联动提醒。
struct LinkEditorSheet: View {
    enum Direction: String, CaseIterable, Identifiable {
        case incoming
        case outgoing

        var id: String { rawValue }

        var label: String {
            switch self {
            case .incoming: return "指向本节点（上游来源）"
            case .outgoing: return "从本节点指向（下游影响）"
            }
        }
    }

    let store: AppStore
    let currentNode: Node
    let existingLink: NodeLink?

    @Environment(\.dismiss) private var dismiss

    @State private var direction: Direction
    @State private var otherNodeID: UUID?
    @State private var kind: LinkKind
    @State private var note: String
    @State private var notifyOnSourceDone: Bool
    @State private var searchText = ""

    init(store: AppStore, currentNode: Node, existingLink: NodeLink? = nil) {
        self.store = store
        self.currentNode = currentNode
        self.existingLink = existingLink

        if let link = existingLink {
            if link.targetNodeID == currentNode.id {
                _direction = State(initialValue: .incoming)
                _otherNodeID = State(initialValue: link.sourceNodeID)
            } else {
                _direction = State(initialValue: .outgoing)
                _otherNodeID = State(initialValue: link.targetNodeID)
            }
            _kind = State(initialValue: link.kind)
            _note = State(initialValue: link.note)
            _notifyOnSourceDone = State(initialValue: link.notifyOnSourceDone)
        } else {
            _direction = State(initialValue: .incoming)
            _otherNodeID = State(initialValue: nil)
            _kind = State(initialValue: .dependency)
            _note = State(initialValue: "")
            _notifyOnSourceDone = State(initialValue: false)
        }
    }

    private var isEditing: Bool { existingLink != nil }

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var candidateNodes: [Node] {
        Self.sortedCandidateNodes(in: store, excluding: currentNode.id)
    }

    /// 与当前节点所在案件共享至少一位当事人或经办人员的跨案项目 ID 集合。
    private var sharedPersonProjectIDs: Set<UUID> {
        guard let currentProject = store.project(with: currentNode.projectID) else { return [] }
        let currentPersonIDs = Set(
            currentProject.parties.map(\.personId) + currentProject.handlers.map(\.personId)
        )
        guard !currentPersonIDs.isEmpty else { return [] }
        var matched: Set<UUID> = []
        for project in store.data.projects where project.id != currentProject.id {
            let otherIDs = project.parties.map(\.personId) + project.handlers.map(\.personId)
            if otherIDs.contains(where: { currentPersonIDs.contains($0) }) {
                matched.insert(project.id)
            }
        }
        return matched
    }

    private struct CandidateSection: Identifiable {
        let id: String
        let title: String
        let nodes: [Node]
    }

    private var filteredCandidateNodes: [Node] {
        let q = trimmedSearch
        guard !q.isEmpty else { return candidateNodes }
        return candidateNodes.filter { node in
            if node.title.localizedCaseInsensitiveContains(q) { return true }
            if let project = store.project(with: node.projectID) {
                if project.name.localizedCaseInsensitiveContains(q) { return true }
                if let archive = project.archiveNumber, archive.localizedCaseInsensitiveContains(q) { return true }
                if let cn = project.effectiveCaseNumber, cn.localizedCaseInsensitiveContains(q) { return true }
                if project.allCaseNumbers.contains(where: { $0.localizedCaseInsensitiveContains(q) }) {
                    return true
                }
            }
            return false
        }
    }

    private var candidateSections: [CandidateSection] {
        let pool = filteredCandidateNodes
        guard !pool.isEmpty else { return [] }

        let archivedIDs = Set(store.data.projects.filter(\.isArchived).map(\.id))

        if trimmedSearch.isEmpty {
            let sharedIDs = sharedPersonProjectIDs
            let recommended = pool.filter { node in
                node.projectID == currentNode.projectID || sharedIDs.contains(node.projectID)
            }.sorted { lhs, rhs in
                let lhsSameCase = lhs.projectID == currentNode.projectID
                let rhsSameCase = rhs.projectID == currentNode.projectID
                if lhsSameCase != rhsSameCase { return lhsSameCase }
                let lhsArchived = archivedIDs.contains(lhs.projectID)
                let rhsArchived = archivedIDs.contains(rhs.projectID)
                if lhsArchived != rhsArchived { return !lhsArchived }
                if lhs.start != rhs.start { return lhs.start < rhs.start }
                return lhs.title < rhs.title
            }
            let recommendedIDs = Set(recommended.map(\.id))
            let otherActive = pool.filter {
                !recommendedIDs.contains($0.id) && !archivedIDs.contains($0.projectID)
            }
            let otherArchived = pool.filter {
                !recommendedIDs.contains($0.id) && archivedIDs.contains($0.projectID)
            }

            var sections: [CandidateSection] = []
            if !recommended.isEmpty {
                sections.append(CandidateSection(id: "recommended", title: "推荐关联节点", nodes: recommended))
            }
            if !otherActive.isEmpty {
                sections.append(CandidateSection(
                    id: "other-active",
                    title: "其他在办\(store.vocabulary.projectNoun)节点",
                    nodes: otherActive
                ))
            }
            if !otherArchived.isEmpty {
                sections.append(CandidateSection(
                    id: "other-archived",
                    title: "已归档\(store.vocabulary.projectNoun)节点",
                    nodes: otherArchived
                ))
            }
            return sections
        } else {
            let activeHits = pool.filter { !archivedIDs.contains($0.projectID) }
            let archivedHits = pool.filter { archivedIDs.contains($0.projectID) }
            var sections: [CandidateSection] = []
            if !activeHits.isEmpty {
                sections.append(CandidateSection(
                    id: "search-active",
                    title: "在办匹配节点（\(activeHits.count)）",
                    nodes: activeHits
                ))
            }
            if !archivedHits.isEmpty {
                sections.append(CandidateSection(
                    id: "search-archived",
                    title: "已归档匹配节点（\(archivedHits.count)）",
                    nodes: archivedHits
                ))
            }
            return sections
        }
    }

    private var resolvedEndpoints: (sourceID: UUID, targetID: UUID)? {
        guard let otherID = otherNodeID else { return nil }
        switch direction {
        case .incoming:
            return (sourceID: otherID, targetID: currentNode.id)
        case .outgoing:
            return (sourceID: currentNode.id, targetID: otherID)
        }
    }

    private func canLinkCandidate(_ candidateID: UUID) -> Bool {
        let sourceID = direction == .incoming ? candidateID : currentNode.id
        let targetID = direction == .incoming ? currentNode.id : candidateID
        return store.canLink(
            from: sourceID,
            to: targetID,
            kind: kind,
            ignoringLinkID: existingLink?.id
        )
    }

    private var validationError: String? {
        guard let endpoints = resolvedEndpoints else { return "请先选择一个关联节点" }
        guard endpoints.sourceID != endpoints.targetID else { return "不能将节点关联到自身" }
        let ok = store.canLink(
            from: endpoints.sourceID,
            to: endpoints.targetID,
            kind: kind,
            ignoringLinkID: existingLink?.id
        )
        return ok ? nil : "该依赖关系会形成循环或已存在"
    }

    private var canSave: Bool {
        resolvedEndpoints != nil && validationError == nil
    }

    var body: some View {
        ModalSheetChrome {
            HStack(spacing: 10) {
                Image(systemName: kind.systemImage)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(kind.color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(isEditing ? "编辑节点关联" : "添加关联 / 跨案交集")
                        .font(.headline)
                    Text("当前节点：\(currentNode.title)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
        } content: {
            Form {
                Section("关联方向与对象") {
                    Picker("方向", selection: $direction) {
                        ForEach(Direction.allCases) { item in
                            Text(item.label).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    if candidateNodes.isEmpty {
                        Text("暂无其他节点可供关联")
                            .foregroundStyle(.secondary)
                    } else {
                        selectedTargetSummaryBar
                        searchableNodeSelector
                    }
                }

                Section("关联类型") {
                    Picker("类型", selection: $kind) {
                        ForEach(LinkKind.allCases) { item in
                            Label(item.label, systemImage: item.systemImage)
                                .tag(item)
                        }
                    }

                    Text(kindDescription(kind))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if let error = validationError, otherNodeID != nil {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                        .padding(.vertical, 2)
                    } else if otherNodeID != nil {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(NetlasTheme.Semantic.success.foreground)
                            Text("关联有效，无循环或重复冲突")
                                .font(.caption)
                                .foregroundStyle(NetlasTheme.Semantic.success.foreground)
                        }
                        .padding(.vertical, 2)
                    }
                }

                Section("交集说明与联动") {
                    TextField(
                        "交集与关联说明",
                        text: $note,
                        prompt: Text("例如：复用A案查封清单中的商铺文号，或B案需附A案生效判决申请恢复审理"),
                        axis: .vertical
                    )
                    .lineLimit(2...4)

                    Toggle("上游节点完成后，自动生成跨案联动提醒", isOn: $notifyOnSourceDone)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        } footer: {
            ModalSheetConfirmFooter(
                primaryTitle: isEditing ? "保存" : "添加",
                primaryDisabled: !canSave,
                onCancel: { dismiss() },
                onPrimary: save
            )
        }
        .frame(width: 520)
        .frame(minHeight: 540, maxHeight: 680)
    }

    @ViewBuilder
    private var selectedTargetSummaryBar: some View {
        let directionLabel = direction == .incoming ? "上游来源" : "下游影响"
        if let selectedID = otherNodeID, let selectedNode = store.node(with: selectedID) {
            let project = store.project(with: selectedNode.projectID)
            let isLinkable = canLinkCandidate(selectedID)
            HStack(spacing: NetlasTheme.Space.s8) {
                Circle()
                    .fill(project?.displayColor ?? .secondary)
                    .frame(width: 8, height: 8)
                Text("\(directionLabel)：")
                    .font(NetlasTheme.TypeScale.caption)
                    .foregroundStyle(NetlasTheme.Text.secondary)
                Text(selectedNode.title)
                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                    .foregroundStyle(NetlasTheme.Text.primary)
                    .lineLimit(1)
                if let projectName = project?.name {
                    Text("· \(projectName)")
                        .font(NetlasTheme.TypeScale.caption)
                        .foregroundStyle(NetlasTheme.Text.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: isLinkable ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(NetlasTheme.TypeScale.caption)
                    .foregroundStyle(isLinkable ? NetlasTheme.Semantic.success.foreground : NetlasTheme.Semantic.overdue.foreground)
            }
            .padding(.horizontal, NetlasTheme.Space.s8)
            .padding(.vertical, NetlasTheme.Space.s6)
            .background(
                (isLinkable ? Color.accentColor.opacity(0.08) : NetlasTheme.Semantic.overdue.background),
                in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
            )
        } else {
            HStack(spacing: NetlasTheme.Space.s6) {
                Image(systemName: "cursorarrow.click")
                    .font(NetlasTheme.TypeScale.caption)
                    .foregroundStyle(NetlasTheme.Text.secondary)
                Text("请在下方搜索并点选\(directionLabel)节点")
                    .font(NetlasTheme.TypeScale.caption)
                    .foregroundStyle(NetlasTheme.Text.secondary)
            }
            .padding(.vertical, 2)
        }
    }

    private var searchableNodeSelector: some View {
        let sections = candidateSections
        return VStack(spacing: 0) {
            HStack(spacing: NetlasTheme.Space.s6) {
                Image(systemName: "magnifyingglass")
                    .font(NetlasTheme.TypeScale.caption)
                    .foregroundStyle(NetlasTheme.Text.secondary)

                TextField("搜索节点名称、案件名称、档案号或案号…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(NetlasTheme.TypeScale.bodySmall)

                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(NetlasTheme.Text.secondary)
                    }
                    .buttonStyle(NetlasInteractiveButtonStyle(
                        role: .ghost,
                        shape: .circle,
                        horizontalPadding: 4,
                        verticalPadding: 4
                    ))
                    .help("清空搜索")
                }
            }
            .padding(.horizontal, NetlasTheme.Space.s8)
            .frame(height: 28)
            .background(
                NetlasTheme.Surface.input,
                in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
                    .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
            }
            .padding(.bottom, NetlasTheme.Space.s6)

            if sections.isEmpty {
                VStack(spacing: NetlasTheme.Space.s6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 16, weight: .light))
                        .foregroundStyle(NetlasTheme.Text.tertiary)
                    Text("未找到匹配的节点")
                        .font(NetlasTheme.TypeScale.bodySmall)
                        .foregroundStyle(NetlasTheme.Text.secondary)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 110)
                .background(
                    NetlasTheme.Surface.surfaceSubtle,
                    in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                )
            } else {
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(sections) { section in
                            Text(section.title)
                                .font(NetlasTheme.TypeScale.captionCompact.weight(.semibold))
                                .foregroundStyle(NetlasTheme.Text.tertiary)
                                .padding(.horizontal, NetlasTheme.Space.s8)
                                .padding(.top, section.id == sections.first?.id ? 2 : 6)
                                .padding(.bottom, 2)

                            ForEach(section.nodes) { candidate in
                                let project = store.project(with: candidate.projectID)
                                let isLinkable = canLinkCandidate(candidate.id)
                                LinkCandidateNodeRow(
                                    nodeTitle: candidate.title,
                                    projectSubtitle: nodeSubtitle(candidate: candidate, project: project),
                                    projectColor: project?.displayColor ?? .secondary,
                                    isSameCase: candidate.projectID == currentNode.projectID,
                                    isArchived: project?.isArchived ?? false,
                                    isSelected: otherNodeID == candidate.id,
                                    isConflict: !isLinkable
                                ) {
                                    otherNodeID = candidate.id
                                }
                            }
                        }
                    }
                    .padding(NetlasTheme.Space.s6)
                }
                .frame(height: 204)
                .background(
                    NetlasTheme.Surface.surfaceSubtle,
                    in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                        .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
                }
            }
        }
    }

    private func nodeSubtitle(candidate: Node, project: Project?) -> String {
        var parts: [String] = []
        if let project {
            parts.append(project.name)
            if let archive = project.archiveNumber.trimmedNonEmpty {
                parts.append("档 \(archive)")
            }
            if let cn = project.effectiveCaseNumber {
                parts.append(cn)
            }
        }
        parts.append(DateFormats.short.string(from: candidate.end))
        return parts.joined(separator: " · ")
    }

    private func kindDescription(_ kind: LinkKind) -> String {
        switch kind {
        case .dependency:
            return "上游完成后下游方可推进，系统自动校验依赖图无环。"
        case .sharedEvidence:
            return "两个节点共用证据材料、司法鉴定或财产线索，便于双向复用与核对。"
        case .conflict:
            return "标记开庭撞期、人员冲突或程序互斥，便于尽早协调改期。"
        case .reference:
            return "无强制先后顺序，用于跨案策略参照与结案复盘回溯。"
        }
    }

    private func save() {
        guard let endpoints = resolvedEndpoints, validationError == nil else { return }
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)

        if var existing = existingLink {
            existing.sourceNodeID = endpoints.sourceID
            existing.targetNodeID = endpoints.targetID
            existing.kind = kind
            existing.note = trimmedNote
            existing.notifyOnSourceDone = notifyOnSourceDone
            store.updateLink(existing)
        } else {
            _ = store.addLink(
                sourceID: endpoints.sourceID,
                targetID: endpoints.targetID,
                kind: kind,
                note: trimmedNote,
                notifyOnSourceDone: notifyOnSourceDone
            )
        }
        dismiss()
    }

    private static func sortedCandidateNodes(in store: AppStore, excluding nodeID: UUID) -> [Node] {
        let projectOrder: [UUID: Int] = Dictionary(
            uniqueKeysWithValues: store.data.projects.enumerated().map { ($0.element.id, $0.offset) }
        )
        let archivedIDs = Set(store.data.projects.filter(\.isArchived).map(\.id))

        return store.data.nodes
            .filter { $0.id != nodeID }
            .sorted { lhs, rhs in
                let lhsArchived = archivedIDs.contains(lhs.projectID)
                let rhsArchived = archivedIDs.contains(rhs.projectID)
                if lhsArchived != rhsArchived { return !lhsArchived }
                let lhsProj = projectOrder[lhs.projectID] ?? Int.max
                let rhsProj = projectOrder[rhs.projectID] ?? Int.max
                if lhsProj != rhsProj { return lhsProj < rhsProj }
                if lhs.start != rhs.start { return lhs.start < rhs.start }
                return lhs.title < rhs.title
            }
    }
}

private struct LinkCandidateNodeRow: View, Equatable {
    let nodeTitle: String
    let projectSubtitle: String
    let projectColor: Color
    let isSameCase: Bool
    let isArchived: Bool
    let isSelected: Bool
    let isConflict: Bool
    let onSelect: () -> Void

    @State private var isHovered = false

    static func == (lhs: LinkCandidateNodeRow, rhs: LinkCandidateNodeRow) -> Bool {
        lhs.nodeTitle == rhs.nodeTitle
            && lhs.projectSubtitle == rhs.projectSubtitle
            && lhs.projectColor == rhs.projectColor
            && lhs.isSameCase == rhs.isSameCase
            && lhs.isArchived == rhs.isArchived
            && lhs.isSelected == rhs.isSelected
            && lhs.isConflict == rhs.isConflict
    }

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: NetlasTheme.Space.s8) {
                Circle()
                    .fill(projectColor)
                    .frame(width: 8, height: 8)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(nodeTitle)
                            .font(isSelected ? NetlasTheme.TypeScale.bodySmallSemibold : NetlasTheme.TypeScale.bodySmallMedium)
                            .foregroundStyle(isArchived ? NetlasTheme.Text.secondary : NetlasTheme.Text.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if isSameCase {
                            NetlasPill(text: "本案", style: .tinted(projectColor), size: .compact)
                        }
                        if isArchived {
                            NetlasPill(text: "已归档", style: .subtle, size: .compact)
                        }
                    }

                    Text(projectSubtitle)
                        .font(NetlasTheme.TypeScale.captionCompactRegular)
                        .foregroundStyle(NetlasTheme.Text.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 6)

                if isConflict {
                    Text("环/重复")
                        .font(NetlasTheme.TypeScale.captionCompact)
                        .foregroundStyle(NetlasTheme.Semantic.overdue.foreground)
                }

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, NetlasTheme.Space.s8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
                    .fill(
                        isHovered
                            ? Color.accentColor.opacity(0.14)
                            : (isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}
