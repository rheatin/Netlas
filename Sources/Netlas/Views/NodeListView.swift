import AppKit
import SwiftUI

/// 列表视图：支持关键词搜索、快捷风险筛选与按案件分组的高信息密度清单。
struct NodeListView: View {
    enum QuickFilter: String, CaseIterable, Identifiable {
        case all
        case overdue
        case statutory
        case waiting
        case blocked

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: return "全部"
            case .overdue: return "已逾期"
            case .statutory: return "法定死线"
            case .waiting: return "等待中"
            case .blocked: return "阻塞"
            }
        }

        var tint: Color {
            switch self {
            case .all: return .accentColor
            case .overdue: return .red
            case .statutory: return .orange
            case .waiting: return .orange
            case .blocked: return .red
            }
        }
    }

    @ObservedObject var store: AppStore

    @State private var searchText = ""
    @FocusState private var isSearchFocused: Bool
    @State private var quickFilter: QuickFilter = .all

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        if store.data.projects.isEmpty {
            EmptyWorkspaceWelcomeView(store: store)
        } else {
            populatedBody
        }
    }

    /// 当前筛选（搜索 + 快捷筛选 + 案件范围）与排序下的分组结果；
    /// 列表呈现与 Excel 导出共用同一份，保证导出与所见一致。
    private func currentGroups(now: Date) -> [(project: Project, nodes: [Node])] {
        store.scopedProjects.compactMap { project -> (project: Project, nodes: [Node])? in
            let nodes = filteredNodes(in: project, now: now)
            return nodes.isEmpty ? nil : (project: project, nodes: nodes)
        }
    }

    private var populatedBody: some View {
        let now = Date()
        let grouped = currentGroups(now: now)

        return VStack(spacing: 0) {
            filterToolbar(now: now)

            Divider()

            if store.scopedNodes.isEmpty {
                ContentUnavailableView {
                    Label("还没有节点", systemImage: "list.bullet")
                } description: {
                    Text("新建一个节点，开始规划\(store.vocabulary.projectNoun)程序与期限。")
                } actions: {
                    Button("新建节点") { _ = store.addNode() }
                        .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(WarmCanvasBackground())
            } else if grouped.isEmpty {
                ContentUnavailableView {
                    Label("没有匹配的节点", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text("尝试调整筛选条件或清空搜索关键词。")
                } actions: {
                    Button("重置筛选") {
                        searchText = ""
                        quickFilter = .all
                    }
                    .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(WarmCanvasBackground())
            } else {
                List(selection: $store.selectedNodeID) {
                    ForEach(grouped, id: \.project.id) { group in
                        Section {
                            ForEach(group.nodes) { node in
                                nodeRow(node, now: now)
                                    .tag(node.id)
                                    .contextMenu {
                                        Menu("设置状态") {
                                            ForEach(NodeStatus.allCases) { status in
                                                Button {
                                                    store.setStatus(node.id, status)
                                                } label: {
                                                    Label(status.label, systemImage: status.systemImage)
                                                }
                                            }
                                        }
                                        Divider()
                                        Button("在关系图谱中查看") {
                                            store.focusInRelationGraph(.node(node.id))
                                        }
                                        Button("删除节点", role: .destructive) {
                                            store.pendingDeleteNodeID = node.id
                                        }
                                    }
                            }
                        } header: {
                            let overdueCount = group.nodes.filter { $0.isOverdue(relativeTo: now) }.count
                            projectSectionHeader(group.project, count: group.nodes.count, overdueCount: overdueCount)
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .background(WarmCanvasBackground())
            }
        }
        .navigationTitle("列表")
    }

    // MARK: - Top Filter Chrome

    private func filterToolbar(now: Date) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                TextField(
                    "搜索节点、\(store.vocabulary.codeLabel)、范围说明…",
                    text: $searchText
                )
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .focused($isSearchFocused)
                    .onAppear {
                        DispatchQueue.main.async {
                            isSearchFocused = false
                            (NSApp.keyWindow ?? NSApp.mainWindow)?.makeFirstResponder(nil)
                        }
                    }
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: 260)
            .background(.regularMaterial, in: Capsule())

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(QuickFilter.allCases) { filter in
                        let count = filterCount(filter, now: now)
                        let isSelected = quickFilter == filter

                        Button {
                            withAnimation(.snappy(duration: 0.18)) {
                                quickFilter = filter
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(filterTitle(filter))
                                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                                if filter != .all && count > 0 {
                                    Text("\(count)")
                                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                        .monospacedDigit()
                                }
                            }
                            .foregroundStyle(isSelected ? Color.white : (count > 0 && filter != .all ? filter.tint : Color.secondary))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                isSelected
                                    ? AnyShapeStyle(filter.tint)
                                    : AnyShapeStyle(.regularMaterial),
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Spacer(minLength: 0)

            Button {
                exportExcel(now: now)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "tablecells")
                        .font(.system(size: 12))
                    Text("导出 Excel")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.regularMaterial, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(currentGroups(now: now).isEmpty)
            .help("把当前筛选与排序下的列表导出为 Excel 文件")

            if let focusedID = store.focusedProjectID, let focusedProject = store.project(with: focusedID) {
                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        store.focusedProjectID = nil
                    }
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(focusedProject.displayColor)
                            .frame(width: 6.5, height: 6.5)
                        Text("查看全部\(store.vocabulary.projectNoun)")
                            .font(.system(size: 12, weight: .medium))
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.regularMaterial, in: Capsule())
                    .overlay {
                        Capsule()
                            .strokeBorder(focusedProject.displayColor.opacity(0.35), lineWidth: 1)
                    }
                }
                .buttonStyle(.plain)
                .help("退出「\(focusedProject.name)」聚焦，显示\(store.vocabulary.allProjectsTitle)")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(WarmCanvasBackground())
    }

    // MARK: - Section & Row

    private func filterTitle(_ filter: QuickFilter) -> String {
        filter == .statutory ? store.vocabulary.hardDeadlineLabel : filter.title
    }

    private func projectSectionHeader(_ project: Project, count: Int, overdueCount: Int) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "briefcase.fill")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(project.displayColor)

            Text(project.name)
                .font(.system(size: 13.5, weight: .bold))
                .foregroundStyle(.primary)
                .lineLimit(1)

            if let caseNumber = project.caseNumber, !caseNumber.isEmpty {
                Text(caseNumber)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if let court = project.court, !court.isEmpty {
                Text("· \(court)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if overdueCount > 0 {
                Text("逾期 \(overdueCount)")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.red)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.red.opacity(0.14), in: Capsule())
            }

            Text("\(count) 项")
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.leading, 13)
        .padding(.trailing, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(project.displayColor.opacity(0.08))
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(project.displayColor)
                .frame(width: 3)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .textCase(nil)
        .padding(.top, 4)
        .padding(.bottom, 2)
    }

    private func nodeRow(_ node: Node, now: Date) -> some View {
        let isOverdue = node.isOverdue(relativeTo: now)
        let showStatutory = node.deadlineKind == .statutory && !node.status.isTerminal
        let progress = node.checklistProgress
        let activeReminders = node.reminders.filter { !$0.isDismissed }.count
        let linkCount = store.links(involving: node.id).count
        let isSelected = store.selectedNodeID == node.id

        return HStack(alignment: .center, spacing: 10) {
            if node.parentID != nil {
                Image(systemName: node.kind == .branch ? "arrow.triangle.branch" : "arrow.turn.down.right")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary.opacity(0.75))
            }

            Image(systemName: node.status.systemImage)
                .font(.system(size: 14))
                .foregroundStyle(node.status.color)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if showStatutory {
                        Image(systemName: DeadlineKind.statutory.systemImage)
                            .font(.system(size: 11.5))
                            .foregroundStyle(isOverdue ? .red : .orange)
                            .help("法定死线")
                    }

                    Text(node.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }

                Text(metaLine(node: node, progress: progress, activeReminders: activeReminders, linkCount: linkCount))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if let summary = node.scopeSummary, !summary.isEmpty {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(isSelected ? Color.primary.opacity(0.75) : Color.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            trailingBadge(for: node, isOverdue: isOverdue, now: now)
        }
        .padding(.leading, node.parentID == nil ? 10 : 28)
        .padding(.vertical, 3)
    }

    @ViewBuilder
    private func trailingBadge(for node: Node, isOverdue: Bool, now: Date) -> some View {
        if isOverdue {
            Text(node.deadlineCountdownLabel(relativeTo: now))
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.red)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.red.opacity(0.12), in: Capsule())
        } else if !node.status.isTerminal && node.daysUntilDeadline(relativeTo: now) <= 14 {
            let days = node.daysUntilDeadline(relativeTo: now)
            let tint: Color = (days == 0 || (days <= 3 && node.deadlineKind == .statutory)) ? .orange : .secondary
            Text(node.deadlineCountdownLabel(relativeTo: now))
                .font(.system(size: 11.5, weight: days == 0 ? .semibold : .medium))
                .foregroundStyle(tint)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(tint.opacity(days == 0 ? 0.14 : 0.10), in: Capsule())
        } else {
            Text(node.status.label)
                .font(.caption)
                .foregroundStyle(node.status.color)
        }
    }

    private func metaLine(
        node: Node,
        progress: (done: Int, total: Int),
        activeReminders: Int,
        linkCount: Int
    ) -> String {
        var parts = [
            node.kind.label,
            DateFormats.nodeRange(node)
        ]
        if progress.total > 0 {
            parts.append("清单 \(progress.done)/\(progress.total)")
        }
        if activeReminders > 0 {
            parts.append("提醒 \(activeReminders)")
        }
        if linkCount > 0 {
            parts.append("关联 \(linkCount)")
        }
        let documentCount = node.attachments.count + node.documentLinks.count
        if documentCount > 0 {
            parts.append("文档 \(documentCount)")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Filtering

    /// 导出当前筛选/排序下的列表为 .xlsx（行组装在 NodeListExport，保存面板在 ExportService）。
    private func exportExcel(now: Date) {
        let groups = currentGroups(now: now)
        guard !groups.isEmpty else { return }
        var linkCounts: [UUID: Int] = [:]
        for link in store.data.links {
            linkCounts[link.sourceNodeID, default: 0] += 1
            linkCounts[link.targetNodeID, default: 0] += 1
        }
        let xlsx = NodeListExport.xlsxData(groups: groups, linkCounts: linkCounts, now: now)
        _ = ExportService.exportNodeListXLSX(xlsx)
    }

    private func matchesQuickFilter(_ node: Node, filter: QuickFilter, now: Date) -> Bool {
        switch filter {
        case .all:
            return true
        case .overdue:
            return node.isOverdue(relativeTo: now)
        case .statutory:
            return node.deadlineKind == .statutory && !node.status.isTerminal
        case .waiting:
            return node.status == .waiting
        case .blocked:
            return node.status == .blocked
        }
    }

    private func filterCount(_ filter: QuickFilter, now: Date) -> Int {
        store.scopedNodes.filter { matchesQuickFilter($0, filter: filter, now: now) }.count
    }

    private func filteredNodes(in project: Project, now: Date) -> [Node] {
        let query = trimmedQuery
        let projectMatches = !query.isEmpty && (
            project.name.localizedCaseInsensitiveContains(query)
                || (project.caseNumber?.localizedCaseInsensitiveContains(query) ?? false)
                || (project.court?.localizedCaseInsensitiveContains(query) ?? false)
        )

        let matched = store.nodes(in: project.id).filter { node in
            guard matchesQuickFilter(node, filter: quickFilter, now: now) else { return false }
            guard !query.isEmpty else { return true }
            if projectMatches { return true }
            return node.title.localizedCaseInsensitiveContains(query)
                || (node.scopeSummary?.localizedCaseInsensitiveContains(query) ?? false)
                || (node.notes?.localizedCaseInsensitiveContains(query) ?? false)
        }
        return orderedParentFirst(matched)
    }

    private func orderedParentFirst(_ nodes: [Node]) -> [Node] {
        let nodeIDs = Set(nodes.map(\.id))
        let sortOrder: (Node, Node) -> Bool = { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }

        var childrenByParent: [UUID: [Node]] = [:]
        var roots: [Node] = []

        for node in nodes {
            if let parentID = node.parentID, nodeIDs.contains(parentID) {
                childrenByParent[parentID, default: []].append(node)
            } else {
                roots.append(node)
            }
        }

        roots.sort(by: sortOrder)
        for parentID in childrenByParent.keys {
            childrenByParent[parentID]?.sort(by: sortOrder)
        }

        var result: [Node] = []
        result.reserveCapacity(nodes.count)
        var visited: Set<UUID> = []

        func appendSubtree(_ node: Node) {
            guard visited.insert(node.id).inserted else { return }
            result.append(node)
            if let children = childrenByParent[node.id] {
                for child in children {
                    appendSubtree(child)
                }
            }
        }

        for root in roots {
            appendSubtree(root)
        }
        if result.count < nodes.count {
            for node in nodes.sorted(by: sortOrder) where !visited.contains(node.id) {
                appendSubtree(node)
            }
        }

        return result
    }
}
