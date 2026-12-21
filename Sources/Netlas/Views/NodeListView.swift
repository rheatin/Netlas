import AppKit
import SwiftUI

/// 列表视图：支持关键词搜索、快捷风险筛选与按案件分组的高信息密度清单。
struct NodeListView: View {
    enum QuickFilter: String, CaseIterable, Identifiable {
        case all
        case overdue
        case statutory
        case hasDocuments
        case hasAmount

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: return "全部节点"
            case .overdue: return "已逾期"
            case .statutory: return "法定死线"
            case .hasDocuments: return "含文档"
            case .hasAmount: return "含金额"
            }
        }

        var tone: NetlasTone {
            switch self {
            case .all: return NetlasTheme.Semantic.neutral
            case .overdue: return NetlasTheme.Semantic.overdue
            case .statutory: return NetlasTheme.Semantic.warning
            case .hasDocuments: return NetlasTheme.Semantic.info
            case .hasAmount: return NetlasTheme.Semantic.success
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
    @State private var collapsedProjectIDs: Set<UUID> = []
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
            let scopedNodesByProject = Dictionary(grouping: store.scopedNodes, by: \.projectID)
            return store.scopedProjects.compactMap { project -> (project: Project, nodes: [Node])? in
                let candidates = scopedNodesByProject[project.id] ?? []
                let nodes = filteredNodes(in: project, candidates: candidates, now: now)
                return nodes.isEmpty ? nil : (project: project, nodes: nodes)
            }
        }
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
        let now = Date.minuteQuantizedNow
        let grouped = currentGroups(now: now)
        let filterCounts = quickFilterCounts(now: now)
        let visibleIDs = Set(grouped.flatMap { $0.nodes.map(\.id) })
        let activeSelectedIDs = selectedNodeIDs.intersection(visibleIDs)
        let selectedNodes = grouped.flatMap { $0.nodes }.filter {
            activeSelectedIDs.contains($0.id)
        }

        return VStack(spacing: 0) {
            filterToolbar(now: now, counts: filterCounts, hasGroups: !grouped.isEmpty)
                .padding(.top, NetlasTheme.Layout.floatingToolbarHeight)

            Divider()

            if store.scopedNodes.isEmpty {
                ScopedNodesEmptyState(
                    store: store,
                    systemImage: "list.bullet",
                    viewNoun: "列表",
                    unfocusLabel: "查看全部\(store.vocabulary.projectNoun)",
                    emptyNodesDescription: "新建一个节点，开始规划\(store.vocabulary.projectNoun)程序与期限。"
                )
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
                    visibleIDs: visibleIDs,
                    activeSelectedIDs: activeSelectedIDs,
                    selectedNodes: selectedNodes
                )
            }
        }
        .background(WarmCanvasBackground().ignoresSafeArea(edges: .top))
        .netlasTopToolbarFeather()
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
        .navigationTitle("")
    }

    private var listSelectionBinding: Binding<UUID?> {
        Binding(
            get: { isMultiSelectMode ? nil : store.selectedNodeID },
            set: { newValue in
                if !isMultiSelectMode {
                    store.selectedNodeID = newValue
                }
            }
        )
    }

    private func groupedList(
        grouped: [(project: Project, nodes: [Node])],
        now: Date,
        visibleIDs: Set<UUID>,
        activeSelectedIDs: Set<UUID>,
        selectedNodes: [Node]
    ) -> some View {
        let orderedIDs = grouped.flatMap {
            collapsedProjectIDs.contains($0.project.id) ? [] : $0.nodes.map(\.id)
        }

        return ScrollViewReader { proxy in
            List(selection: listSelectionBinding) {
                groupedSections(grouped, now: now, activeSelectedIDs: activeSelectedIDs)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if isMultiSelectMode {
                    batchBar(
                        visibleIDs: visibleIDs,
                        activeSelectedIDs: activeSelectedIDs,
                        selectedNodes: selectedNodes
                    )
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .scrollContentBackground(.hidden)
            .inspectorTrailingPadding(isOpen: store.isInspectorOpen)
            .background(WarmCanvasBackground())
            .focusable()
            .focusEffectDisabled()
            .onKeyPress(.downArrow) {
                guard !isSearchFocused, !isMultiSelectMode, !(NSApp.keyWindow?.firstResponder is NSText) else { return .ignored }
                moveListSelection(by: 1, orderedIDs: orderedIDs, proxy: proxy)
                return .handled
            }
            .onKeyPress(.upArrow) {
                guard !isSearchFocused, !isMultiSelectMode, !(NSApp.keyWindow?.firstResponder is NSText) else { return .ignored }
                moveListSelection(by: -1, orderedIDs: orderedIDs, proxy: proxy)
                return .handled
            }
            .onKeyPress(.space) {
                guard !isSearchFocused,
                      !isMultiSelectMode,
                      !(NSApp.keyWindow?.firstResponder is NSText),
                      let id = store.selectedNodeID else { return .ignored }
                store.toggleNodeDone(id)
                return .handled
            }
            .onKeyPress(.return, phases: .down) { press in
                guard !isSearchFocused,
                      !isMultiSelectMode,
                      !(NSApp.keyWindow?.firstResponder is NSText),
                      press.modifiers.contains(.command),
                      let id = store.selectedNodeID else { return .ignored }
                store.focusInRelationGraph(.node(id))
                return .handled
            }
        }
    }

    private func moveListSelection(by step: Int, orderedIDs: [UUID], proxy: ScrollViewProxy) {
        guard !orderedIDs.isEmpty else { return }
        let currentIndex = store.selectedNodeID.flatMap { orderedIDs.firstIndex(of: $0) }
        let nextIndex: Int
        if let currentIndex {
            nextIndex = min(max(currentIndex + step, 0), orderedIDs.count - 1)
        } else {
            nextIndex = step > 0 ? 0 : orderedIDs.count - 1
        }
        let targetID = orderedIDs[nextIndex]
        store.selectedNodeID = targetID
        withAnimation(NetlasTheme.Motion.snap) {
            proxy.scrollTo(targetID, anchor: .center)
        }
    }

    @ViewBuilder
    private func groupedSections(
        _ grouped: [(project: Project, nodes: [Node])],
        now: Date,
        activeSelectedIDs: Set<UUID>
    ) -> some View {
        let visibleProjectIDs = grouped.map(\.project.id)
        ForEach(grouped, id: \.project.id) { group in
            let isCollapsed = collapsedProjectIDs.contains(group.project.id)
            Section {
                if !isCollapsed {
                    ForEach(group.nodes) { node in
                        interactiveRow(node, now: now, activeSelectedIDs: activeSelectedIDs)
                            .tag(node.id)
                            .id(node.id)
                            .contextMenu { NodeContextMenu(store: store, node: node, includeChildActions: true) }
                    }
                }
            } header: {
                let overdueCount = group.nodes.filter { $0.isOverdue(relativeTo: now) }.count
                NodeListSectionHeader(
                    project: group.project,
                    count: group.nodes.count,
                    overdueCount: overdueCount,
                    isCollapsed: isCollapsed,
                    onToggleCollapse: {
                        toggleProjectCollapse(group.project.id, visibleProjectIDs: visibleProjectIDs)
                    },
                    onNewNode: {
                        _ = store.requestNewNode(projectID: group.project.id)
                    }
                )
            }
        }
    }

    private func toggleProjectCollapse(_ projectID: UUID, visibleProjectIDs: [UUID]) {
        if NSEvent.modifierFlags.contains(.option) {
            let visibleSet = Set(visibleProjectIDs)
            if !visibleSet.isEmpty && visibleSet.isSubset(of: collapsedProjectIDs) {
                collapsedProjectIDs.subtract(visibleSet)
            } else {
                collapsedProjectIDs.formUnion(visibleSet)
            }
        } else if collapsedProjectIDs.contains(projectID) {
            collapsedProjectIDs.remove(projectID)
        } else {
            collapsedProjectIDs.insert(projectID)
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

    private func batchBar(
        visibleIDs: Set<UUID>,
        activeSelectedIDs: Set<UUID>,
        selectedNodes: [Node]
    ) -> some View {
        let allSelected = !visibleIDs.isEmpty
            && activeSelectedIDs.count == visibleIDs.count

        return HStack(spacing: 10) {
            Text("已选 \(activeSelectedIDs.count) 项")
                .font(NetlasTheme.TypeScale.bodySmallSemibold)
                .monospacedDigit()

            Button(allSelected ? "取消全选" : "全选") {
                selectedNodeIDs = allSelected ? [] : visibleIDs
            }
            .buttonStyle(NetlasInteractiveButtonStyle(
                role: .ghost,
                shape: .capsule,
                horizontalPadding: NetlasTheme.Space.s6,
                verticalPadding: NetlasTheme.Space.s2
            ))
            .font(NetlasTheme.TypeScale.bodySmallMedium)
            .foregroundStyle(NetlasTheme.Text.secondary)

            Spacer(minLength: 8)

            CapsuleMenuButton(
                title: "改状态",
                arrowEdge: .top,
                popoverMinWidth: 148,
                isDisabled: activeSelectedIDs.isEmpty
            ) { dismiss in
                ForEach(NodeStatus.allCases) { status in
                    CapsuleMenuOptionRow(
                        title: status.label,
                        systemImage: status.systemImage,
                        iconColor: status.color
                    ) {
                        store.batchSetStatus(activeSelectedIDs, status: status)
                        dismiss()
                    }
                }
            }

            CapsuleMenuButton(
                title: "顺延",
                arrowEdge: .top,
                popoverMinWidth: 120,
                isDisabled: activeSelectedIDs.isEmpty
            ) { dismiss in
                ForEach([1, 3, 7, -1], id: \.self) { days in
                    CapsuleMenuOptionRow(
                        title: days > 0 ? "+\(days) 天" : "\(days) 天",
                        systemImage: days > 0 ? "calendar.badge.plus" : "calendar.badge.minus"
                    ) {
                        requestBatchShift(days, nodes: selectedNodes)
                        dismiss()
                    }
                }
            }

            Button("删除", role: .destructive) {
                pendingBatchDelete = true
            }
            .buttonStyle(NetlasInteractiveButtonStyle(
                role: .destructive,
                shape: .capsule,
                horizontalPadding: NetlasTheme.Space.s8,
                verticalPadding: NetlasTheme.Space.s4
            ))
            .disabled(activeSelectedIDs.isEmpty)
            .opacity(activeSelectedIDs.isEmpty ? 0.45 : 1)
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: Capsule())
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
                    "在当前范围内搜索节点、文档…",
                    text: $searchText
                )
                    .textFieldStyle(.plain)
                    .font(NetlasTheme.TypeScale.bodySmall)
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
                                    .font(isSelected ? NetlasTheme.TypeScale.caption.weight(.semibold) : NetlasTheme.TypeScale.caption)
                                if filter != .all && count > 0 {
                                    Text("\(count)")
                                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                                        .monospacedDigit()
                                }
                            }
                            .foregroundStyle(
                                isSelected
                                    ? Color.white
                                    : (count > 0 && filter != .all ? filter.tone.foreground : NetlasTheme.Text.secondary)
                            )
                            .padding(.horizontal, 10)
                            .frame(height: 24)
                            .background(
                                isSelected
                                    ? AnyShapeStyle(filter.tone.solidBackground)
                                    : AnyShapeStyle(.regularMaterial),
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Spacer(minLength: 0)

            CapsuleMenuButton(
                title: sortOption.title,
                leadingSystemImage: "arrow.up.arrow.down",
                isActive: sortOption != .startDate,
                popoverMinWidth: 140
            ) { dismiss in
                ForEach(SortOption.allCases) { option in
                    CapsuleMenuOptionRow(
                        title: option.title,
                        isSelected: sortOption == option
                    ) {
                        sortOption = option
                        dismiss()
                    }
                }
            }
            .help("按开始时间、截止日、状态或名称排序")

            CapsuleFilterToggle(
                title: isMultiSelectMode ? "完成" : "多选",
                leadingSystemImage: isMultiSelectMode ? "checkmark.circle.fill" : "checkmark.circle",
                isActive: isMultiSelectMode
            ) {
                withAnimation(.snappy(duration: 0.18)) {
                    isMultiSelectMode.toggle()
                    if !isMultiSelectMode { selectedNodeIDs = [] }
                }
            }
            .help(isMultiSelectMode ? "退出多选模式" : "批量改状态、顺延或删除节点")

            CapsuleFilterToggle(
                title: "导出列表",
                leadingSystemImage: "tablecells",
                isActive: false,
                isDisabled: !hasGroups
            ) {
                exportExcel(now: now)
            }
            .help("将当前筛选与排序下的节点明细导出为 Excel (.xlsx)")

            ScopeStatusCapsule(
                store: store,
                scopedProjectCount: store.scopedProjects.count,
                style: .toolbarChip
            )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .inspectorTrailingPadding(isOpen: store.isInspectorOpen)
        .background(WarmCanvasBackground())
    }

    // MARK: - Section & Row

    private func filterTitle(_ filter: QuickFilter) -> String {
        filter == .statutory ? store.vocabulary.hardDeadlineLabel : filter.title
    }

    private func nodeRow(_ node: Node, now: Date) -> some View {
        let isOverdue = node.isOverdue(relativeTo: now)
        let isSkipped = node.status == .skipped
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
                .foregroundStyle(isOverdue ? NetlasTheme.Semantic.overdue.foreground : node.status.netlasTone.foreground)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if showStatutory {
                        Image(systemName: DeadlineKind.statutory.systemImage)
                            .font(NetlasTheme.TypeScale.bodySmall)
                            .foregroundStyle(isOverdue ? NetlasTheme.Semantic.overdue.foreground : NetlasTheme.Semantic.warning.foreground)
                            .help("法定死线")
                    }

                    Text(node.title)
                        .font(NetlasTheme.TypeScale.bodySemibold)
                        .foregroundStyle(isSkipped ? NetlasTheme.Text.secondary : NetlasTheme.Text.primary)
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
        .opacity(isSkipped ? 0.78 : 1.0)
    }

    @ViewBuilder
    private func trailingBadge(for node: Node, isOverdue: Bool, now: Date) -> some View {
        if isOverdue {
            NetlasPill(
                text: node.deadlineCountdownLabel(relativeTo: now),
                style: .tone(NetlasTheme.Semantic.overdue),
                size: .compact,
                numeric: true
            )
        } else if !node.status.isTerminal && node.daysUntilDeadline(relativeTo: now) <= 14 {
            let days = node.daysUntilDeadline(relativeTo: now)
            let tone = (days == 0 || (days <= 3 && node.deadlineKind == .statutory))
                ? NetlasTheme.Semantic.warning
                : NetlasTheme.Semantic.neutral
            NetlasPill(
                text: node.deadlineCountdownLabel(relativeTo: now),
                style: .tone(tone),
                size: .compact,
                numeric: true
            )
        } else {
            NetlasPill(
                text: node.status.label,
                style: node.status == .skipped ? .subtle : .tone(node.status.netlasTone),
                size: .compact,
                systemImage: node.status.systemImage
            )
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
        if let amount = node.amount {
            let amountText = formattedAmountText(amount)
            if let direction = node.paymentDirection {
                parts.append("\(direction.label) \(amountText)")
            } else {
                parts.append(amountText)
            }
        }
        return parts.joined(separator: " · ")
    }

    private func formattedAmountText(_ amount: Double) -> String {
        if amount >= 100_000_000 {
            let yi = amount / 100_000_000
            return abs(yi.rounded() - yi) < 0.05
                ? String(format: "¥%.0f亿", yi)
                : String(format: "¥%.1f亿", yi)
        }
        if amount >= 10_000 {
            let wan = amount / 10_000
            return abs(wan.rounded() - wan) < 0.05
                ? String(format: "¥%.0f万", wan)
                : String(format: "¥%.1f万", wan)
        }
        return abs(amount.rounded() - amount) < 0.005
            ? String(format: "¥%.0f", amount)
            : String(format: "¥%.2f", amount)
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
        case .hasDocuments:
            return !node.attachments.isEmpty || !node.documentLinks.isEmpty
        case .hasAmount:
            return node.amount != nil
        }
    }

    /// 一次线性遍历同时统计全部快捷筛选计数，避免 5 次全表扫描。
    private func quickFilterCounts(now: Date) -> [QuickFilter: Int] {
        let nodes = store.scopedNodes
        var overdue = 0
        var statutory = 0
        var hasDocuments = 0
        var hasAmount = 0
        for node in nodes {
            if node.isOverdue(relativeTo: now) { overdue += 1 }
            if node.deadlineKind == .statutory && !node.status.isTerminal { statutory += 1 }
            if !node.attachments.isEmpty || !node.documentLinks.isEmpty { hasDocuments += 1 }
            if node.amount != nil { hasAmount += 1 }
        }
        return [
            .all: nodes.count,
            .overdue: overdue,
            .statutory: statutory,
            .hasDocuments: hasDocuments,
            .hasAmount: hasAmount
        ]
    }

    private func filteredNodes(in project: Project, candidates: [Node], now: Date) -> [Node] {
        let query = trimmedQuery
        let projectMatches = !query.isEmpty && matchesProjectSearch(project, query: query)

        let matched = candidates.filter { node in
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

    private func matchesProjectSearch(_ project: Project, query: String) -> Bool {
        if project.name.localizedCaseInsensitiveContains(query)
            || (project.archiveNumber?.localizedCaseInsensitiveContains(query) ?? false)
            || (project.ledgerArchiveNumber?.localizedCaseInsensitiveContains(query) ?? false)
            || (project.businessProject?.localizedCaseInsensitiveContains(query) ?? false)
            || (project.effectiveCaseNumber?.localizedCaseInsensitiveContains(query) ?? false)
            || (project.effectiveCourt?.localizedCaseInsensitiveContains(query) ?? false)
            || (project.registrationUnit?.localizedCaseInsensitiveContains(query) ?? false)
            || (project.ledgerRegistrationUnit?.localizedCaseInsensitiveContains(query) ?? false)
            || (project.causeOfAction?.localizedCaseInsensitiveContains(query) ?? false)
            || (project.ledgerCauseOfAction?.localizedCaseInsensitiveContains(query) ?? false)
            || (project.clientName?.localizedCaseInsensitiveContains(query) ?? false) {
            return true
        }
        if project.allCaseNumbers.contains(where: { $0.localizedCaseInsensitiveContains(query) }) {
            return true
        }
        if project.allCourts.contains(where: { $0.localizedCaseInsensitiveContains(query) }) {
            return true
        }
        for reference in project.parties {
            if let person = store.person(id: reference.personId), person.matches(query: query) {
                return true
            }
            if reference.role?.label.localizedCaseInsensitiveContains(query) == true
                || reference.side?.label.localizedCaseInsensitiveContains(query) == true {
                return true
            }
        }
        for handler in project.handlers {
            if let person = store.person(id: handler.personId), person.matches(query: query) {
                return true
            }
            if handler.role.label.localizedCaseInsensitiveContains(query)
                || handler.note?.localizedCaseInsensitiveContains(query) == true {
                return true
            }
        }
        return false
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
        NodeHierarchyOrdering.orderedParentFirst(nodes) { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }
}

private struct NodeListSectionHeader: View {
    let project: Project
    let count: Int
    let overdueCount: Int
    let isCollapsed: Bool
    let onToggleCollapse: () -> Void
    let onNewNode: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onToggleCollapse) {
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(NetlasTheme.Text.secondary)
                    .frame(width: 16, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isCollapsed ? "展开此案（⌥单击展开/折叠全部）" : "折叠此案（⌥单击折叠/展开全部）")

            Image(systemName: "briefcase.fill")
                .font(NetlasTheme.TypeScale.bodySmallSemibold)
                .foregroundStyle(project.displayColor)

            Text(project.name)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(NetlasTheme.Text.primary)
                .lineLimit(1)

            if let caseNumber = project.effectiveCaseNumber, !caseNumber.isEmpty {
                Text(caseNumber)
                    .font(NetlasTheme.TypeScale.captionRegular)
                    .foregroundStyle(NetlasTheme.Text.secondary)
                    .lineLimit(1)
            }

            if let court = project.effectiveCourt, !court.isEmpty {
                Text("· \(court)")
                    .font(NetlasTheme.TypeScale.captionRegular)
                    .foregroundStyle(NetlasTheme.Text.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if isHovering {
                Button(action: onNewNode) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(NetlasTheme.Text.secondary)
                }
                .buttonStyle(NetlasInteractiveButtonStyle(
                    role: .ghost,
                    shape: .circle,
                    horizontalPadding: 4,
                    verticalPadding: 4
                ))
                .help("在此案件下新建节点")
            }

            if overdueCount > 0 {
                Text("逾期 \(overdueCount)")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(NetlasTheme.Semantic.overdue.foreground)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(NetlasTheme.Semantic.overdue.background, in: Capsule())
            }

            Text("\(count) 项")
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(NetlasTheme.Text.secondary)
        }
        .padding(.leading, 9)
        .padding(.trailing, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                NetlasTheme.Surface.surface
                project.displayColor.opacity(colorScheme == .dark ? 0.14 : 0.08)
            }
        }
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(project.displayColor)
                .frame(width: 3)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
        }
        .textCase(nil)
        .padding(.top, 4)
        .padding(.bottom, 2)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
    }
}
