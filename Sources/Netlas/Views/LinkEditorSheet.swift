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

    @ObservedObject var store: AppStore
    let currentNode: Node
    let existingLink: NodeLink?

    @Environment(\.dismiss) private var dismiss

    @State private var direction: Direction
    @State private var otherNodeID: UUID?
    @State private var kind: LinkKind
    @State private var note: String
    @State private var notifyOnSourceDone: Bool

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
            let candidates = Self.sortedCandidateNodes(in: store, excluding: currentNode.id)
            _direction = State(initialValue: .incoming)
            _otherNodeID = State(initialValue: candidates.first?.id)
            _kind = State(initialValue: .dependency)
            _note = State(initialValue: "")
            _notifyOnSourceDone = State(initialValue: false)
        }
    }

    private var isEditing: Bool { existingLink != nil }

    private var candidateNodes: [Node] {
        Self.sortedCandidateNodes(in: store, excluding: currentNode.id)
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

    private var validationError: String? {
        guard let endpoints = resolvedEndpoints else {
            return "请先选择一个关联节点"
        }
        guard endpoints.sourceID != endpoints.targetID else {
            return "不能将节点关联到自身"
        }

        let ignoreID = existingLink?.id
        let isDuplicate = store.data.links.contains {
            $0.id != ignoreID
                && $0.sourceNodeID == endpoints.sourceID
                && $0.targetNodeID == endpoints.targetID
                && $0.kind == kind
        }
        if isDuplicate {
            return "该依赖关系会形成循环或已存在"
        }

        if kind.enforcesAcyclic {
            if let ignoreID {
                if wouldCreateCycle(from: endpoints.sourceID, to: endpoints.targetID, ignoring: ignoreID) {
                    return "该依赖关系会形成循环或已存在"
                }
            } else if !store.canLink(from: endpoints.sourceID, to: endpoints.targetID, kind: kind) {
                return "该依赖关系会形成循环或已存在"
            }
        }
        return nil
    }

    private var canSave: Bool {
        resolvedEndpoints != nil && validationError == nil
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            Divider()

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
                        Picker(direction == .incoming ? "上游来源节点" : "下游影响节点", selection: $otherNodeID) {
                            ForEach(candidateNodes) { candidate in
                                Text(displayTitle(for: candidate))
                                    .tag(Optional(candidate.id))
                            }
                        }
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

            Divider()

            footerBar
        }
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var headerBar: some View {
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
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var footerBar: some View {
        HStack {
            Spacer()
            Button("取消") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)

            Button(isEditing ? "保存" : "添加") {
                save()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!canSave)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func displayTitle(for node: Node) -> String {
        let projectName = store.project(with: node.projectID)?.name ?? "未分类案件"
        return "[\(projectName)] \(node.title)"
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

    private func wouldCreateCycle(from sourceID: UUID, to targetID: UUID, ignoring linkID: UUID) -> Bool {
        var visited: Set<UUID> = []
        var stack = [targetID]
        while let current = stack.popLast() {
            if current == sourceID { return true }
            guard visited.insert(current).inserted else { continue }
            let nextIDs = store.data.links
                .filter { $0.id != linkID && $0.kind == .dependency && $0.sourceNodeID == current }
                .map(\.targetNodeID)
            stack.append(contentsOf: nextIDs)
        }
        return false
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
