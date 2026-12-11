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

    enum SortOption: String, CaseIterable, Identifiable {
        case startDate
        case deadline
        case status
        case title

        var id: String { rawValue }

        var title: String {
            switch self {
            case .startDate: return "默认排序"
            case .deadline: return "按截止日"
            case .status: return "按状态"
            case .title: return "按名称"
            }
        }
    }

    @Bindable var store: AppStore

    @State private var searchText = ""
    @FocusState private var isSearchFocused: Bool
    @State private var quickFilter: QuickFilter = .all
    @State private var sortOption: SortOption = .startDate
    @State private var isMultiSelectMode = false
    @State private var selectedNodeIDs: Set<UUID> = []
    @State private var pendingBatchDelete = false
    @State private var pendingBatchShiftDays: Int?
    /// 分组结果缓存：数据/范围/搜索/筛选/排序/分钟均不变时复用，点击行或打开 Inspector 不重算。
    @State private var groupsMemo = LayoutMemo<[(project: Project, nodes: [Node])]>()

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
        groupsMemo.resolve(key: groupsKey(now: now)) {
            store.scopedProjects.compactMap { project -> (project: Project, nodes: [Node])? in
                let nodes = filteredNodes(in: project, now: now)
                return nodes.isEmpty ? nil : (project: project, nodes: nodes)
            }
        }
    }

    private func minuteQuantizedNow() -> Date {
        Date(timeIntervalSinceReferenceDate: floor(Date().timeIntervalSinceReferenceDate / 60) * 60)
    }

    private func groupsKey(now: Date) -> Int {
        var hasher = Hasher()
        hasher.combine(store.dataRevision)
        hasher.combine(store.focusedProjectID)
        hasher.combine(store.focusedCaseGroupID)
        hasher.combine(store.showArchivedProjects)
        hasher.combine(store.caseFilter)
        hasher.combine(trimmedQuery)
        hasher.combine(quickFilter.rawValue)
        hasher.combine(sortOption.rawValue)
        hasher.combine(Int(floor(now.timeIntervalSinceReferenceDate / 60)))
        return hasher.finalize()
    }

    private var populatedBody: some View {
        let now = minuteQuantizedNow()
        let grouped = currentGroups(now: now)
        let filterCounts = quickFilterCounts(now: now)
        let visibleIDs = Set(grouped.flatMap { $0.nodes.map(\.id) })
        let activeSelectedIDs = selectedNodeIDs.intersection(visibleIDs)
        let selectedNodes = grouped.flatMap { $0.nodes }.filter {
            activeSelectedIDs.contains($0.id)
        }

        return VStack(spacing: 0) {
            filterToolbar(now: now, counts: filterCounts, hasGroups: !grouped.isEmpty)

            Divider()

            if store.scopedNodes.isEmpty {
                let focusedGroup = store.activeCaseGroup
                let isGrouped = store.focusedProjectID == nil && focusedGroup != nil
                ContentUnavailableView {
                    Label(
                        isGrouped
                            ? "案件集「\(focusedGroup?.name ?? "")」暂无节点"
                            : (store.caseFilter.isActive
                                ? "当前侧栏筛选下没有匹配节点"
                                : "还没有节点"),
                        systemImage: "list.bullet"
                    )
                } description: {
                    Text(
                        isGrouped
                            ? "组内案件可能已归档或尚无节点，可退出案件集查看全部案件。"
                            : (store.caseFilter.isActive
                                ? "清除侧栏筛选，或调整关键词、单位、阶段与仅待办条件。"
                                : "新建一个节点，开始规划\(store.vocabulary.projectNoun)程序与期限。")
                    )
                } actions: {
                    if isGrouped {
                        Button("退出案件集") { store.clearCaseFocus() }
                            .buttonStyle(.bordered)
                    } else if store.caseFilter.isActive {
                        Button("清除侧栏筛选") { store.resetCaseFilter() }
                            .buttonStyle(.bordered)
                    }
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
                        store.resetCaseFilter()
                    }
                    .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(WarmCanvasBackground())
            } else {
                groupedList(
                    grouped: grouped,
                    now: now,
                    activeSelectedIDs: activeSelectedIDs
                )
            }
        }
        .overlay(alignment: .bottom) {
            if isMultiSelectMode {
                batchBar(
                    visibleIDs: visibleIDs,
                    activeSelectedIDs: activeSelectedIDs,
                    selectedNodes: selectedNodes
                )
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onChange(of: visibleIDs) { _, newIDs in
            selectedNodeIDs.formIntersection(newIDs)
        }
        .confirmationDialog(
            "确认删除已选 \(activeSelectedIDs.count) 个节点？",
            isPresented: $pendingBatchDelete,
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                store.batchDeleteNodes(activeSelectedIDs)
                selectedNodeIDs = []
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除后可用 ⌘Z 整体撤销；关联连线、联动提醒与父级引用会一并清理。")
        }
        .confirmationDialog(
            "确认顺延法定死线？",
            isPresented: Binding(
                get: { pendingBatchShiftDays != nil },
                set: { presented in
                    if !presented { pendingBatchShiftDays = nil }
                }
            ),
            titleVisibility: .visible,
            presenting: pendingBatchShiftDays
        ) { days in
            Button("确认顺延", role: .destructive) {
                store.batchShiftDates(activeSelectedIDs, deltaDays: days)
                pendingBatchShiftDays = nil
            }
            Button("取消", role: .cancel) {
                pendingBatchShiftDays = nil
            }
        } message: { days in
            Text("所选节点包含法定死线，顺延 \(days) 天可能影响程序期限，请确认后再改期。")
        }
        .navigationTitle("列表")
    }

    @ViewBuilder
    private func groupedList(
        grouped: [(project: Project, nodes: [Node])],
        now: Date,
        activeSelectedIDs: Set<UUID>
    ) -> some View {
        if isMultiSelectMode {
            List {
                groupedSections(grouped, now: now, activeSelectedIDs: activeSelectedIDs)
            }
            .scrollContentBackground(.hidden)
            .background(WarmCanvasBackground())
        } else {
            List(selection: $store.selectedNodeID) {
                groupedSections(grouped, now: now, activeSelectedIDs: activeSelectedIDs)
            }
            .scrollContentBackground(.hidden)
            .background(WarmCanvasBackground())
        }
    }

    @ViewBuilder
    private func groupedSections(
        _ grouped: [(project: Project, nodes: [Node])],
        now: Date,
        activeSelectedIDs: Set<UUID>
    ) -> some View {
        ForEach(grouped, id: \.project.id) { group in
            Section {
                ForEach(group.nodes) { node in
                    interactiveRow(node, now: now, activeSelectedIDs: activeSelectedIDs)
                        .tag(node.id)
                        .contextMenu { nodeContextMenu(for: node) }
                }
            } header: {
                let overdueCount = group.nodes.filter { $0.isOverdue(relativeTo: now) }.count
                projectSectionHeader(
                    group.project,
                    count: group.nodes.count,
                    overdueCount: overdueCount
                )
            }
        }
    }

    @ViewBuilder
    private func interactiveRow(
        _ node: Node,
        now: Date,
        activeSelectedIDs: Set<UUID>
    ) -> some View {
        if isMultiSelectMode {
            Button {
                toggleSelection(node.id)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: activeSelectedIDs.contains(node.id)
                        ? "checkmark.circle.fill"
                        : "circle")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(
                            activeSelectedIDs.contains(node.id)
                                ? Color.accentColor
                                : Color.secondary
                        )
                    nodeRow(node, now: now)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .listRowBackground(
                activeSelectedIDs.contains(node.id)
                    ? Color.accentColor.opacity(0.08)
                    : Color.clear
            )
        } else {
            nodeRow(node, now: now)
        }
    }

    @ViewBuilder
    private func nodeContextMenu(for node: Node) -> some View {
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

    private func batchBar(
        visibleIDs: Set<UUID>,
        activeSelectedIDs: Set<UUID>,
        selectedNodes: [Node]
    ) -> some View {
        let allSelected = !visibleIDs.isEmpty
            && activeSelectedIDs.count == visibleIDs.count

        return HStack(spacing: 10) {
            Text("已选 \(activeSelectedIDs.count) 项")
                .font(.system(size: 12.5, weight: .semibold))
                .monospacedDigit()

            Button(allSelected ? "取消全选" : "全选") {
                selectedNodeIDs = allSelected ? [] : visibleIDs
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)

            Spacer(minLength: 8)

            Menu("改状态") {
                ForEach(NodeStatus.allCases) { status in
                    Button {
                        store.batchSetStatus(activeSelectedIDs, status: status)
                    } label: {
                        Label(status.label, systemImage: status.systemImage)
                    }
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(activeSelectedIDs.isEmpty)

            Menu("顺延") {
                ForEach([1, 3, 7, -1], id: \.self) { days in
                    Button(days > 0 ? "+\(days) 天" : "\(days) 天") {
                        requestBatchShift(days, nodes: selectedNodes)
                    }
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(activeSelectedIDs.isEmpty)

            Button("删除", role: .destructive) {
                pendingBatchDelete = true
            }
            .disabled(activeSelectedIDs.isEmpty)
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
    }

    private func toggleSelection(_ id: UUID) {
        if selectedNodeIDs.contains(id) {
            selectedNodeIDs.remove(id)
        } else {
            selectedNodeIDs.insert(id)
        }
    }

    private func requestBatchShift(_ days: Int, nodes: [Node]) {
        if nodes.contains(where: {
            $0.deadlineKind == .statutory && !$0.status.isTerminal
        }) {
            pendingBatchShiftDays = days
        } else {
            store.batchShiftDates(Set(nodes.map(\.id)), deltaDays: days)
        }
    }

    // MARK: - Top Filter Chrome

    private func filterToolbar(now: Date, counts: [QuickFilter: Int], hasGroups: Bool) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                TextField(
                    "搜索节点、\(store.vocabulary.codeLabel)、当事人、文档…",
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
                        let count = counts[filter] ?? 0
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

            Menu {
                ForEach(SortOption.allCases) { option in
                    Button {
                        sortOption = option
                    } label: {
                        if sortOption == option {
                            Label(option.title, systemImage: "checkmark")
                        } else {
                            Text(option.title)
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 12))
                    Text(sortOption.title)
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.regularMaterial, in: Capsule())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("按开始时间、截止日、状态或名称排序")

            Button {
                withAnimation(.snappy(duration: 0.18)) {
                    isMultiSelectMode.toggle()
                    if !isMultiSelectMode { selectedNodeIDs = [] }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: isMultiSelectMode
                        ? "checkmark.circle.fill"
                        : "checkmark.circle")
                        .font(.system(size: 12))
                    Text(isMultiSelectMode ? "完成" : "多选")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(isMultiSelectMode ? Color.accentColor : Color.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.regularMaterial, in: Capsule())
            }
            .buttonStyle(.plain)
            .help(isMultiSelectMode ? "退出多选模式" : "批量改状态、顺延或删除节点")

            Button {
                exportExcel(now: now)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "tablecells")
                        .font(.system(size: 12))
                    Text("导出列表")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.regularMaterial, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!hasGroups)
            .help("将当前筛选与排序下的节点明细导出为 Excel (.xlsx)")

            if let focusedID = store.focusedProjectID, let focusedProject = store.project(with: focusedID) {
                let group = store.activeCaseGroup
                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        store.focusedProjectID = nil
                    }
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(focusedProject.displayColor)
                            .frame(width: 6.5, height: 6.5)
                        Text(group == nil
                            ? "查看全部\(store.vocabulary.projectNoun)"
                            : "返回案件集")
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
                .help(group == nil
                    ? "退出「\(focusedProject.name)」聚焦，显示\(store.vocabulary.allProjectsTitle)"
                    : "返回案件集「\(group?.name ?? "")」总览")
            } else if let group = store.activeCaseGroup {
                Button {
                    store.clearCaseFocus()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.accentColor)
                        Text("案件集：\(group.name) · \(store.scopedProjects.count) 案")
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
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
                            .strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 1)
                    }
                }
                .buttonStyle(.plain)
                .help("退出案件集，显示全部在办案件节点")
            } else if store.caseFilter.isActive {
                Button {
                    store.resetCaseFilter()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "line.3.horizontal.decrease.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.accentColor)
                        Text("侧栏筛选：\(store.caseFilter.summaryText)")
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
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
                            .strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 1)
                    }
                }
                .buttonStyle(.plain)
                .help("清除侧栏筛选，显示全部在办案件节点")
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

    /// 一次线性遍历同时统计全部快捷筛选计数，避免 5 次全表扫描。
    private func quickFilterCounts(now: Date) -> [QuickFilter: Int] {
        let nodes = store.scopedNodes
        var overdue = 0
        var statutory = 0
        var waiting = 0
        var blocked = 0
        for node in nodes {
            if node.isOverdue(relativeTo: now) { overdue += 1 }
            if node.deadlineKind == .statutory && !node.status.isTerminal { statutory += 1 }
            if node.status == .waiting { waiting += 1 }
            if node.status == .blocked { blocked += 1 }
        }
        return [
            .all: nodes.count,
            .overdue: overdue,
            .statutory: statutory,
            .waiting: waiting,
            .blocked: blocked
        ]
    }

    private func filteredNodes(in project: Project, now: Date) -> [Node] {
        let query = trimmedQuery
        let projectMatches = !query.isEmpty && (
            project.name.localizedCaseInsensitiveContains(query)
                || (project.caseNumber?.localizedCaseInsensitiveContains(query) ?? false)
                || (project.court?.localizedCaseInsensitiveContains(query) ?? false)
                || partySearchText(for: project).localizedCaseInsensitiveContains(query)
                || (project.ledgerArchiveNumber?.localizedCaseInsensitiveContains(query) ?? false)
                || (project.ledgerRegistrationUnit?.localizedCaseInsensitiveContains(query) ?? false)
                || (project.ledgerCauseOfAction?.localizedCaseInsensitiveContains(query) ?? false)
        )

        let matched = store.nodes(in: project.id).filter { node in
            guard matchesQuickFilter(node, filter: quickFilter, now: now) else { return false }
            guard !query.isEmpty else { return true }
            if projectMatches { return true }
            return node.title.localizedCaseInsensitiveContains(query)
                || (node.scopeSummary?.localizedCaseInsensitiveContains(query) ?? false)
                || (node.notes?.localizedCaseInsensitiveContains(query) ?? false)
                || node.documentLinks.contains {
                    $0.name.localizedCaseInsensitiveContains(query)
                        || ($0.note?.localizedCaseInsensitiveContains(query) ?? false)
                        || $0.urlString.localizedCaseInsensitiveContains(query)
                }
                || node.attachments.contains {
                    $0.displayName.localizedCaseInsensitiveContains(query)
                }
        }
        return sortedNodes(matched, now: now)
    }

    private func partySearchText(for project: Project) -> String {
        var parts: [String] = []
        if let clientName = project.clientName, !clientName.isEmpty {
            parts.append(clientName)
        }
        for reference in project.parties {
            if let person = store.person(id: reference.personId) {
                parts.append(person.name)
                if let phone = person.phone { parts.append(phone) }
                if let note = person.note { parts.append(note) }
            }
        }
        return parts.joined(separator: " ")
    }

    private func sortedNodes(_ nodes: [Node], now: Date) -> [Node] {
        switch sortOption {
        case .startDate:
            return orderedParentFirst(nodes)
        case .deadline:
            return nodes.sorted { lhs, rhs in
                if lhs.end != rhs.end { return lhs.end < rhs.end }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
        case .status:
            return nodes.sorted { lhs, rhs in
                let leftRank = statusSortRank(lhs, now: now)
                let rightRank = statusSortRank(rhs, now: now)
                if leftRank != rightRank { return leftRank < rightRank }
                if lhs.end != rhs.end { return lhs.end < rhs.end }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
        case .title:
            return nodes.sorted {
                $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
        }
    }

    private func statusSortRank(_ node: Node, now: Date) -> Int {
        if node.isOverdue(relativeTo: now) { return 0 }
        switch node.status {
        case .blocked: return 1
        case .inProgress: return 2
        case .waiting: return 3
        case .notStarted: return 4
        case .skipped: return 5
        case .done: return 6
        }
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
