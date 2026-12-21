import AppKit
import SwiftUI

enum SidebarCaseSortOrder: String, CaseIterable, Identifiable {
    case defaultOrder
    case urgentFirst
    case archiveNumber
    case registrationDateDesc
    case nameAsc

    var id: String { rawValue }

    var label: String {
        switch self {
        case .defaultOrder: return "默认顺序"
        case .urgentFirst: return "逾期与临期优先"
        case .archiveNumber: return "按档案号"
        case .registrationDateDesc: return "按登记日期"
        case .nameAsc: return "按名称"
        }
    }
}

/// 侧栏：Case-First 导航器（工作台 + 在办案件 + 已归档案件 + 新建案件入口）。
/// 侧栏只管理「视图与案件聚焦」，具体节点统一由右侧画布承载，避免与时间轴/列表重复渲染。
struct SidebarView: View {
    @Bindable var store: AppStore
    @Binding var currentView: AppView
    @Environment(\.showOnboardingTour) private var showOnboardingTour

    @State private var lastNonInboxView: AppView = .network
    @FocusState private var isSearchFocused: Bool
    @State private var showFilterPopover = false
    @State private var showSortPopover = false
    @State private var showLedgerMenu = false
    @State private var showNewProjectSheet = false
    @State private var pendingDeleteProject: Project?
    @State private var isMultiSelectMode = false
    @State private var showSaveGroupAlert = false
    @State private var newGroupName = ""
    @State private var pendingNewGroupProjectID: UUID?
    @State private var renamingCaseGroup: SavedCaseGroup?
    @State private var renameGroupText = ""
    @State private var showRenameGroupAlert = false
    @State private var managingCaseGroup: SavedCaseGroup?
    @AppStorage("netlas.sidebarCaseSort") private var caseSortOrderRaw: String = SidebarCaseSortOrder.defaultOrder.rawValue

    private var caseSortOrder: SidebarCaseSortOrder {
        SidebarCaseSortOrder(rawValue: caseSortOrderRaw) ?? .defaultOrder
    }

    var body: some View {
        let now = Date.minuteQuantizedNow
        let activeCases = store.data.projects.filter { !$0.isArchived }
        let archivedCases = store.data.projects.filter(\.isArchived)
        let statsByProject = projectNodeStatsByID(now: now)
        let focusedGroup = store.activeCaseGroup

        let dimensionPool = store.caseFilter.statusFilter == .includingArchived
            ? store.data.projects
            : activeCases
        let availableUnits = unitItems(from: dimensionPool)
        let availableBusinessProjects = store.availableBusinessProjects(in: dimensionPool)
        let availableStages = store.availableCaseStages(in: dimensionPool)
        let unassignedCount = dimensionPool.filter {
            projectUnitKey($0) == SidebarCaseFilter.unassignedUnitKey
        }.count
        let filteredActiveCases: [Project] = {
            if let focusedGroup {
                let activeByID = Dictionary(uniqueKeysWithValues: activeCases.map { ($0.id, $0) })
                return focusedGroup.projectIDs.compactMap { activeByID[$0] }.filter {
                    store.projectMatchesCaseFilter($0, applyingSelection: false)
                }
            }
            return activeCases.filter {
                store.projectMatchesCaseFilter($0, applyingSelection: false)
            }
        }()
        let visibleActiveCases = sortActiveCases(filteredActiveCases, statsByProject: statsByProject)
        let visibleArchivedCases: [Project] = {
            let applyStatus = store.caseFilter.statusFilter != .allActive
            if let focusedGroup {
                let archivedByID = Dictionary(uniqueKeysWithValues: archivedCases.map { ($0.id, $0) })
                return focusedGroup.projectIDs.compactMap { archivedByID[$0] }.filter {
                    store.projectMatchesCaseFilter(
                        $0,
                        applyingSelection: false,
                        applyingStatus: applyStatus
                    )
                }
            }
            return archivedCases.filter {
                store.projectMatchesCaseFilter(
                    $0,
                    applyingSelection: false,
                    applyingStatus: applyStatus
                )
            }
        }()
        let urgentCount = store.urgentBadgeCount(now: now)
        let hasOverdue = !store.overdueNodes(now: now).isEmpty

        ScrollView(.vertical, showsIndicators: true) {
            LazyVStack(alignment: .leading, spacing: NetlasTheme.Space.s2) {
                // MARK: 工作台
                sectionCaption("工作台")
                    .padding(.top, NetlasTheme.Space.s4)

                SidebarNavRow(
                    icon: "bell.badge.fill",
                    iconColor: urgentCount > 0 ? (hasOverdue ? .red : .orange) : .secondary,
                    title: "提醒总览",
                    badgeText: urgentCount > 0 ? "\(urgentCount)" : nil,
                    badgeColor: .red,
                    badgeEmphasis: true,
                    isSelected: currentView == .inbox && store.focusedProjectID == nil,
                    action: {
                        store.clearCaseFocus()
                        isMultiSelectMode = false
                        currentView = .inbox
                    }
                )
                .onboardingTourAnchor(.reminders)

                SidebarNavRow(
                    icon: "square.stack.3d.up.fill",
                    iconColor: .accentColor,
                    title: store.vocabulary.allProjectsTitle,
                    badgeText: "\(activeCases.count)",
                    badgeColor: .secondary,
                    badgeEmphasis: false,
                    isSelected: AppView.workspaceViews.contains(currentView)
                        && store.focusedProjectID == nil
                        && store.focusedCaseGroupID == nil,
                    action: {
                        store.clearCaseFocus()
                        isMultiSelectMode = false
                        if !AppView.workspaceViews.contains(currentView) {
                            currentView = lastNonInboxView
                        }
                    }
                )

                ForEach(store.data.savedCaseGroups) { group in
                    let groupCases = group.projectIDs.compactMap { store.project(with: $0) }.filter { !$0.isArchived }
                    SidebarCaseGroupDeckRow(
                        name: group.name,
                        caseCount: savedGroupValidCount(group),
                        cases: groupCases,
                        isSelected: isSavedGroupSelected(group),
                        onSelect: {
                            store.applyCaseGroup(group.id)
                            isMultiSelectMode = false
                            if !AppView.workspaceViews.contains(currentView) {
                                currentView = lastNonInboxView
                            }
                        },
                        onDropProject: { droppedID in
                            guard store.project(with: droppedID) != nil else { return false }
                            store.addProjectToCaseGroup(droppedID, groupID: group.id)
                            return true
                        }
                    )
                    .contextMenu {
                        Button("重命名案件集…") {
                            renamingCaseGroup = group
                            renameGroupText = group.name
                            showRenameGroupAlert = true
                        }
                        Button("管理组内\(store.vocabulary.projectNoun)…") {
                            managingCaseGroup = group
                        }
                        Divider()
                        Button("删除案件集", role: .destructive) {
                            store.deleteCaseGroup(group.id)
                            isMultiSelectMode = false
                        }
                    }
                }

                SidebarNavRow(
                    icon: "person.2.fill",
                    iconColor: .secondary,
                    title: "人员库",
                    badgeText: store.data.persons.isEmpty ? nil : "\(store.data.persons.count)",
                    badgeColor: .secondary,
                    badgeEmphasis: false,
                    isSelected: currentView == .persons && store.focusedProjectID == nil,
                    action: {
                        store.clearCaseFocus()
                        isMultiSelectMode = false
                        currentView = .persons
                    }
                )

                SidebarNavRow(
                    icon: "clock.arrow.circlepath",
                    iconColor: .secondary,
                    title: "操作记录",
                    badgeText: store.auditStore.entries.isEmpty ? nil : "\(store.auditStore.entries.count)",
                    badgeColor: .secondary,
                    badgeEmphasis: false,
                    isSelected: currentView == .activity && store.activityFilterProjectID == nil,
                    action: {
                        store.clearCaseFocus()
                        isMultiSelectMode = false
                        store.openActivityLog(projectID: nil)
                        currentView = .activity
                    }
                )

                // MARK: 在办案件
                activeSectionHeader(
                    activeCount: (focusedGroup == nil && !store.caseFilter.hasFilterCriteria)
                        ? activeCases.count
                        : visibleActiveCases.count
                )
                .padding(.top, NetlasTheme.Space.s8)

                if visibleActiveCases.isEmpty {
                    Text(!store.caseFilter.isActive
                         ? "暂无\(store.vocabulary.activeProjectsTitle)"
                         : "未找到匹配的\(store.vocabulary.projectNoun)")
                        .font(NetlasTheme.TypeScale.bodySmall)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, NetlasTheme.Space.s8)
                        .padding(.vertical, NetlasTheme.Space.s6)
                } else {
                    ForEach(visibleActiveCases) { project in
                        activeCaseRow(for: project, statsByProject: statsByProject)
                    }
                }

                // MARK: 已归档案件
                if !visibleArchivedCases.isEmpty {
                    archivedSectionHeader(count: visibleArchivedCases.count)
                        .padding(.top, NetlasTheme.Space.s8)
                    if store.caseFilter.hasFilterCriteria || store.showArchivedProjects {
                        ForEach(visibleArchivedCases) { project in
                            SidebarArchivedCaseRow(
                                project: project,
                                partyText: caseRowSubtitle(for: project),
                                isSelected: currentView == .activity
                                    ? store.activityFilterProjectID == project.id
                                    : store.focusedProjectID == project.id,
                                projectNoun: store.vocabulary.projectNoun,
                                onSelect: {
                                    store.focusSingleCase(project.id)
                                    isMultiSelectMode = false
                                    if !AppView.workspaceViews.contains(currentView) {
                                        currentView = lastNonInboxView
                                    }
                                },
                                onOpenDossier: {
                                    store.focusSingleCase(project.id)
                                    isMultiSelectMode = false
                                    store.openCaseDossier(project.id)
                                },
                                onFocusGraph: {
                                    store.focusInRelationGraph(.project(project.id))
                                },
                                onViewActivityLog: {
                                    store.focusSingleCase(project.id)
                                    isMultiSelectMode = false
                                    store.openActivityLog(projectID: project.id)
                                },
                                onToggleArchive: {
                                    store.toggleArchiveProject(project.id)
                                },
                                onEdit: {
                                    store.editingProjectID = project.id
                                },
                                onDelete: {
                                    pendingDeleteProject = project
                                }
                            )
                        }
                    }
                }
            }
            .padding(.horizontal, NetlasTheme.Space.s8)
            .padding(.top, NetlasTheme.Space.s2)
            .padding(.bottom, 60)
        }
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .background(NetlasTheme.Surface.headerBar)
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                // 默认态只有：搜索框 + 单行筛选/仅待办，活跃提示只在真正生效时出现。
                VStack(spacing: 0) {
                    searchBar
                    if !store.data.projects.isEmpty {
                        filterControlsBar(
                            availableUnits: availableUnits,
                            unassignedCount: unassignedCount,
                            availableBusinessProjects: availableBusinessProjects,
                            availableStages: availableStages
                        )
                        if store.caseFilter.activePopoverCriteriaCount > 0 {
                            activeFilterChipsStrip
                        }
                    }
                }
                .onboardingTourAnchor(.sidebarFilters)
                if AppView.workspaceViews.contains(currentView) || currentView == .inbox {
                    if let focusedGroup {
                        scopeHairline
                        groupScopeBar(focusedGroup)
                    }
                    if store.caseFilter.isActive || isMultiSelectMode {
                        scopeHairline
                        activeFilterSyncBar(activeCount: store.scopedProjects.count)
                    }
                    if !store.caseFilter.selectedProjectIDs.isEmpty {
                        scopeHairline
                        if let group = matchingSavedGroup {
                            savedGroupIndicator(group)
                        } else {
                            saveCaseGroupButton
                        }
                    } else if showOnboardingTour {
                        saveCaseGroupButton
                            .disabled(true)
                    }
                }
            }
            .background(NetlasTheme.Surface.headerBar)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(NetlasTheme.Stroke.subtle)
                    .frame(height: 1)
            }
        }
        .overlay(alignment: .bottom) {
            floatingBottomDock
        }
        .onAppear {
            if AppView.workspaceViews.contains(currentView) {
                lastNonInboxView = currentView
            }
        }
        .onChange(of: currentView) { _, newValue in
            if newValue == .persons || newValue == .activity {
                if newValue == .persons {
                    store.clearCaseFocus()
                }
                isMultiSelectMode = false
            }
            if AppView.workspaceViews.contains(newValue) {
                lastNonInboxView = newValue
            }
        }
        .sheet(isPresented: $showNewProjectSheet) {
            ProjectEditorSheet(store: store)
        }
        .sheet(item: $managingCaseGroup) { group in
            CaseGroupMembersSheet(store: store, group: group)
        }
        .alert("保存为案件集", isPresented: $showSaveGroupAlert) {
            TextField("分组名称", text: $newGroupName)
            Button("取消", role: .cancel) {
                newGroupName = ""
                pendingNewGroupProjectID = nil
            }
            Button("保存") {
                if let seedID = pendingNewGroupProjectID {
                    _ = store.createCaseGroup(name: newGroupName, projectIDs: [seedID])
                } else {
                    _ = store.saveCaseSelectionGroup(name: newGroupName)
                }
                newGroupName = ""
                pendingNewGroupProjectID = nil
                isMultiSelectMode = false
            }
        } message: {
            if pendingNewGroupProjectID != nil {
                Text("新建案件集并将当前\(store.vocabulary.projectNoun)加入其中。")
            } else {
                Text(
                    "将当前 \(store.caseFilter.selectedProjectIDs.count) 个案件"
                        + "保存到「全部」下方的案件集。"
                )
            }
        }
        .alert("重命名案件集", isPresented: $showRenameGroupAlert) {
            TextField("案件集名称", text: $renameGroupText)
            Button("取消", role: .cancel) {
                renamingCaseGroup = nil
                renameGroupText = ""
            }
            Button("保存") {
                if let group = renamingCaseGroup {
                    _ = store.renameCaseGroup(group.id, newName: renameGroupText)
                }
                renamingCaseGroup = nil
                renameGroupText = ""
            }
        } message: {
            Text("输入新的案件集名称。")
        }
        .confirmationDialog(
            "删除\(store.vocabulary.projectNoun)「\(pendingDeleteProject?.name ?? "")」？",
            isPresented: deleteProjectDialogBinding,
            titleVisibility: .visible
        ) {
            Button("删除\(store.vocabulary.projectNoun)（保留操作记录，可还原）", role: .destructive) {
                if let project = pendingDeleteProject {
                    store.deleteProject(project.id)
                }
                pendingDeleteProject = nil
            }
            Button("删除并脱敏抹除历史记录", role: .destructive) {
                if let project = pendingDeleteProject {
                    store.deleteProject(project.id)
                    _ = store.redactProjectAuditHistory(projectID: project.id)
                }
                pendingDeleteProject = nil
            }
            Button("取消", role: .cancel) {
                pendingDeleteProject = nil
            }
        } message: {
            Text("将同时删除该\(store.vocabulary.projectNoun)下所有节点与关联；若保留操作记录，可随时在「操作记录」中定向还原。")
        }
    }

    // MARK: - Search & Bottom Chrome

    private var scopeHairline: some View {
        Rectangle()
            .fill(NetlasTheme.Stroke.subtle)
            .frame(height: 1)
            .padding(.horizontal, NetlasTheme.Space.s8)
    }

    private var searchBar: some View {
        HStack(spacing: NetlasTheme.Space.s6) {
            Image(systemName: "magnifyingglass")
                .font(NetlasTheme.TypeScale.bodySmall)
                .foregroundStyle(NetlasTheme.Text.secondary)

            TextField(
                "筛选\(store.vocabulary.projectNoun)、\(store.vocabulary.codeLabel)或单位…",
                text: $store.caseFilter.searchText
            )
                .textFieldStyle(.plain)
                .font(NetlasTheme.TypeScale.bodyMedium)
                .help("支持搜索\(store.vocabulary.projectNoun)、\(store.vocabulary.codeLabel)、项目、档案号、单位或当事人")
                .focused($isSearchFocused)
                .onAppear {
                    DispatchQueue.main.async {
                        isSearchFocused = false
                        (NSApp.keyWindow ?? NSApp.mainWindow)?.makeFirstResponder(nil)
                    }
                }

            if !store.caseFilter.searchText.isEmpty {
                Button {
                    store.caseFilter.searchText = ""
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
                .help("清空筛选")
            }
        }
        .padding(.horizontal, NetlasTheme.Space.s12)
        .padding(.vertical, NetlasTheme.Space.s6)
        .background(NetlasTheme.Surface.input, in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
        }
        .padding(.horizontal, NetlasTheme.Space.s8)
        .padding(.top, NetlasTheme.Space.s8)
        .padding(.bottom, NetlasTheme.Space.s6)
    }

    private func filterControlsBar(
        availableUnits: [SidebarUnitItem],
        unassignedCount: Int,
        availableBusinessProjects: [(name: String, count: Int)],
        availableStages: [(stage: String, count: Int)]
    ) -> some View {
        let popoverCount = store.caseFilter.activePopoverCriteriaCount
        return HStack(spacing: NetlasTheme.Space.s6) {
            SidebarFilterTriggerButton(
                title: popoverCount > 0 ? "筛选 · \(popoverCount)" : "筛选",
                isActive: popoverCount > 0,
                isPresented: $showFilterPopover
            ) {
                SidebarFilterPopover(
                    store: store,
                    availableUnits: availableUnits,
                    unassignedCount: unassignedCount,
                    availableBusinessProjects: availableBusinessProjects,
                    availableStages: availableStages,
                    onDismiss: { showFilterPopover = false }
                )
            }
            .help("按时间范围、涉及人员、办理状态与案件维度全局筛选")

            CapsuleFilterToggle(
                title: "仅待办",
                isActive: store.caseFilter.onlyWithActionableNodes,
                horizontalPadding: NetlasTheme.Space.s8
            ) {
                store.caseFilter.onlyWithActionableNodes.toggle()
            }
            .help("仅显示有未完成节点的案件")

            Spacer(minLength: NetlasTheme.Space.s4)

            if store.caseFilter.hasFilterCriteria {
                Button("重置") {
                    store.resetCaseFilter()
                    isMultiSelectMode = false
                }
                .buttonStyle(NetlasInteractiveButtonStyle(
                    role: .ghost,
                    shape: .roundedRect(NetlasTheme.Radius.sm),
                    horizontalPadding: NetlasTheme.Space.s6,
                    verticalPadding: NetlasTheme.Space.s4
                ))
                .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .fixedSize()
                .help("清除所有筛选条件并恢复全部在办案件")
            }
        }
        .padding(.horizontal, NetlasTheme.Space.s8)
        .padding(.bottom, popoverCount > 0 ? NetlasTheme.Space.s6 : NetlasTheme.Space.s8)
    }

    private var activeFilterChipsStrip: some View {
        let personNameMap = store.personNameMap
        let sortedPersonIDs = store.caseFilter.personIDs.sorted { lhs, rhs in
            let lName = personNameMap[lhs] ?? ""
            let rName = personNameMap[rhs] ?? ""
            if lName != rName { return lName.localizedStandardCompare(rName) == .orderedAscending }
            return uuidLessThan(lhs, rhs)
        }

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                if let timeSummary = store.caseFilter.timeFilterSummary() {
                    let chipTitle = store.caseFilter.timeBasis == .registrationDate
                        ? "登记·\(timeSummary)"
                        : timeSummary
                    SidebarActiveFilterChip(
                        systemImage: "calendar",
                        title: chipTitle
                    ) {
                        store.caseFilter.timePreset = .all
                        store.caseFilter.customStartDate = nil
                        store.caseFilter.customEndDate = nil
                    }
                }

                ForEach(sortedPersonIDs, id: \.self) { personID in
                    let person = store.person(id: personID)
                    SidebarActiveFilterChip(
                        systemImage: person?.kind.systemImage ?? "person",
                        title: person?.name ?? personNameMap[personID] ?? "未知人员"
                    ) {
                        store.caseFilter.personIDs.remove(personID)
                    }
                }

                if store.caseFilter.statusFilter != .allActive {
                    SidebarActiveFilterChip(
                        systemImage: "flag",
                        title: store.caseFilter.statusFilter.label
                    ) {
                        store.caseFilter.statusFilter = .allActive
                    }
                }

                if let unit = store.caseFilter.unit {
                    SidebarActiveFilterChip(
                        systemImage: "building.2",
                        title: unit == SidebarCaseFilter.unassignedUnitKey ? "未填单位" : unit
                    ) {
                        store.caseFilter.unit = nil
                    }
                }

                if let businessProject = store.caseFilter.businessProject {
                    SidebarActiveFilterChip(
                        systemImage: "folder",
                        title: businessProject
                    ) {
                        store.caseFilter.businessProject = nil
                    }
                }

                if let stage = store.caseFilter.stage {
                    SidebarActiveFilterChip(
                        systemImage: "list.number",
                        title: stage
                    ) {
                        store.caseFilter.stage = nil
                    }
                }
            }
            .padding(.horizontal, NetlasTheme.Space.s8)
        }
        .padding(.bottom, NetlasTheme.Space.s6)
    }

    private func activeFilterSyncBar(activeCount: Int) -> some View {
        let selectedCount = store.caseFilter.selectedProjectIDs.count
        return HStack(spacing: 6) {
            Image(systemName: selectedCount > 0
                ? "checkmark.square.fill"
                : (isMultiSelectMode ? "checkmark.circle.fill" : "arrow.right.circle.fill"))
                .font(NetlasTheme.TypeScale.captionRegular)
                .foregroundStyle(Color.accentColor)

            Text(selectedCount > 0
                ? "已选 \(selectedCount) 案"
                : (isMultiSelectMode
                    ? "点选加入多选"
                    : "已同步 \(activeCount) 件"))
                .font(NetlasTheme.TypeScale.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            Spacer(minLength: 4)

            if selectedCount > 0 {
                Button("取消多选") {
                    store.clearCaseSelection()
                    isMultiSelectMode = false
                }
                .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .capsule, horizontalPadding: NetlasTheme.Space.s6, verticalPadding: NetlasTheme.Space.s2))
                .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .fixedSize()
                .help("取消多选案件，保留其他筛选条件")
            } else if isMultiSelectMode {
                Button("完成") {
                    isMultiSelectMode = false
                }
                .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .capsule, horizontalPadding: NetlasTheme.Space.s6, verticalPadding: NetlasTheme.Space.s2))
                .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .fixedSize()
                .help("退出多选模式")
            }
        }
        .padding(.horizontal, NetlasTheme.Space.s8)
        .padding(.bottom, NetlasTheme.Space.s6)
    }

    private func groupScopeBar(_ group: SavedCaseGroup) -> some View {
        let focusedCaseName = store.focusedProjectID
            .flatMap { store.project(with: $0)?.name }
        let scopeText = focusedCaseName.map {
            "案件集：\(group.name) · \(savedGroupValidCount(group)) 案 · 查看「\($0)」"
        } ?? "案件集：\(group.name) · \(savedGroupValidCount(group)) 案"
        return HStack(spacing: NetlasTheme.Space.s4) {
            Image(systemName: "folder.fill")
                .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                .foregroundStyle(Color.accentColor)

            Text(scopeText)
                .font(NetlasTheme.TypeScale.caption)
                .foregroundStyle(NetlasTheme.Text.secondary)
                .lineLimit(1)

            Spacer(minLength: NetlasTheme.Space.s4)

            Button("退出") {
                store.clearCaseFocus()
                isMultiSelectMode = false
            }
            .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .capsule, horizontalPadding: NetlasTheme.Space.s6, verticalPadding: NetlasTheme.Space.s2))
            .font(NetlasTheme.TypeScale.caption.weight(.semibold))
            .foregroundStyle(Color.accentColor)
            .help("退出案件集，回到全部在办案件")
        }
        .padding(.horizontal, NetlasTheme.Space.s8)
        .padding(.bottom, NetlasTheme.Space.s6)
    }

    private var saveCaseGroupButton: some View {
        Button {
            pendingNewGroupProjectID = nil
            newGroupName = ""
            showSaveGroupAlert = true
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "folder.badge.plus")
                    .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                Text("保存为案件集…")
                    .font(NetlasTheme.TypeScale.caption)
                Spacer(minLength: 0)
            }
            .foregroundStyle(Color.accentColor)
        }
        .buttonStyle(NetlasInteractiveButtonStyle(
            role: .accent,
            shape: .roundedRect(NetlasTheme.Radius.md),
            horizontalPadding: NetlasTheme.Space.s8,
            verticalPadding: NetlasTheme.Space.s4,
            fillsWidth: true
        ))
        .padding(.horizontal, NetlasTheme.Space.s8)
        .padding(.bottom, NetlasTheme.Space.s6)
        .help("将当前多选案件保存为命名案件集")
        .onboardingTourAnchor(.caseSets)
    }

    private func savedGroupIndicator(_ group: SavedCaseGroup) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "checkmark.circle.fill")
                .font(NetlasTheme.TypeScale.caption.weight(.semibold))
            Text("已保存为「\(group.name)」")
                .font(NetlasTheme.TypeScale.caption)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, NetlasTheme.Space.s8)
        .padding(.vertical, NetlasTheme.Space.s4)
        .background(NetlasTheme.Control.fill, in: RoundedRectangle(
            cornerRadius: NetlasTheme.Radius.md,
            style: .continuous
        ))
        .padding(.horizontal, NetlasTheme.Space.s8)
        .padding(.bottom, NetlasTheme.Space.s6)
    }

    private var matchingSavedGroup: SavedCaseGroup? {
        let selected = store.caseFilter.selectedProjectIDs
        guard !selected.isEmpty else { return nil }
        return store.data.savedCaseGroups.first { Set($0.projectIDs) == selected }
    }

    private var floatingBottomDock: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 2) {
                SidebarOperatorProfileButton(store: store)

                Spacer(minLength: 4)

                Rectangle()
                    .fill(NetlasTheme.Stroke.subtle)
                    .frame(width: 1, height: 14)
                    .padding(.horizontal, 3)

                SidebarDockIconButton(
                    systemImage: "tablecells",
                    help: "导出标准案件台账或从旧版手工台账迁移导入 (.xlsx)",
                    isActive: showLedgerMenu
                ) {
                    showLedgerMenu.toggle()
                }
                .onboardingTourAnchor(.ledger)
                .popover(isPresented: $showLedgerMenu, arrowEdge: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        CapsuleMenuOptionRow(
                            title: "导出标准台账 · 汇报精简版 (.xlsx)…",
                            systemImage: "doc.text",
                            isDisabled: store.scopedProjects.isEmpty && store.activeProjects.isEmpty
                        ) {
                            showLedgerMenu = false
                            let targets = store.scopedProjects.isEmpty ? store.activeProjects : store.scopedProjects
                            _ = store.exportStandardLedgerToPanel(preset: .executiveSummary, projects: targets)
                        }

                        CapsuleMenuOptionRow(
                            title: "导出标准台账 · 当前范围全量版 (4表)…",
                            systemImage: "tablecells",
                            isDisabled: store.scopedProjects.isEmpty
                        ) {
                            showLedgerMenu = false
                            _ = store.exportStandardLedgerToPanel(preset: .fullArchive, projects: store.scopedProjects)
                        }

                        CapsuleMenuOptionRow(
                            title: "导出标准台账 · 全库归档版 (含已结案)…",
                            systemImage: "archivebox",
                            isDisabled: store.data.projects.isEmpty
                        ) {
                            showLedgerMenu = false
                            _ = store.exportStandardLedgerToPanel(preset: .fullArchive, projects: store.data.projects)
                        }

                        Divider().padding(.vertical, 2)

                        CapsuleMenuOptionRow(
                            title: "从旧版手工台账迁移导入 (.xlsx)…",
                            systemImage: "square.and.arrow.down"
                        ) {
                            showLedgerMenu = false
                            store.beginLedgerImportFromPanel()
                        }
                    }
                    .padding(NetlasTheme.Space.s6)
                    .frame(minWidth: 276, maxWidth: 320)
                }

                SidebarDockIconButton(
                    systemImage: "plus",
                    help: "新建\(store.vocabulary.projectNoun)（⌘⇧N）"
                ) {
                    showNewProjectSheet = true
                }

                SidebarDockIconButton(
                    systemImage: "gearshape",
                    help: "行业模板、备份与更新设置（⌘,）"
                ) {
                    store.workspaceSettingsTab = 0
                    store.showWorkspaceSettings = true
                }
                .onboardingTourAnchor(.settings)
            }
            .padding(.horizontal, NetlasTheme.Space.s6)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity)
            .glassEffect(.regular, in: .capsule)
            .overlay {
                Capsule()
                    .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
            }
            .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
        }
        .padding(.horizontal, NetlasTheme.Space.s8)
        .padding(.bottom, 10)
    }

    // MARK: - Section Caption

    private func sectionCaption(_ title: String) -> some View {
        Text(title)
            .font(NetlasTheme.TypeScale.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(nil)
            .padding(.horizontal, NetlasTheme.Space.s4)
            .padding(.top, NetlasTheme.Space.s4)
    }

    private func archivedSectionHeader(count: Int) -> some View {
        let forceExpanded = store.caseFilter.hasFilterCriteria
        let isExpanded = forceExpanded || store.showArchivedProjects
        return Button {
            guard !forceExpanded else { return }
            store.showArchivedProjects.toggle()
        } label: {
            HStack(spacing: NetlasTheme.Space.s4) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(NetlasTheme.Text.secondary)
                    .frame(width: 12)
                Text("\(store.vocabulary.archivedProjectsTitle) (\(count))")
                    .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                    .foregroundStyle(NetlasTheme.Text.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, NetlasTheme.Space.s4)
            .padding(.vertical, NetlasTheme.Space.s2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(forceExpanded)
    }

    private func activeSectionHeader(activeCount: Int) -> some View {
        let selectionCount = store.caseFilter.selectedProjectIDs.count
        let isSelectionActive = isMultiSelectMode || selectionCount > 0
        let isCustomSort = caseSortOrder != .defaultOrder
        return HStack(alignment: .center, spacing: 5) {
            sectionCaption("\(store.vocabulary.activeProjectsTitle) (\(activeCount))")
            Spacer(minLength: 4)
            Button {
                showSortPopover.toggle()
            } label: {
                Image(systemName: "arrow.up.arrow.down")
                    .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                    .foregroundStyle(isCustomSort ? Color.accentColor : Color.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        isCustomSort
                            ? Color.accentColor.opacity(0.12)
                            : NetlasTheme.Control.fill,
                        in: Capsule()
                    )
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help("排序：\(caseSortOrder.label)")
            .popover(isPresented: $showSortPopover, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(SidebarCaseSortOrder.allCases) { order in
                        CapsuleMenuOptionRow(
                            title: order.label,
                            isSelected: caseSortOrder == order
                        ) {
                            caseSortOrderRaw = order.rawValue
                            showSortPopover = false
                        }
                    }
                }
                .padding(NetlasTheme.Space.s6)
                .frame(minWidth: 164)
            }

            Button {
                if isMultiSelectMode {
                    isMultiSelectMode = false
                } else {
                    isMultiSelectMode = true
                    store.seedFocusedCaseIntoSelection()
                    if !AppView.workspaceViews.contains(currentView) && currentView != .inbox {
                        currentView = lastNonInboxView
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: isSelectionActive
                        ? "checkmark.circle.fill"
                        : "checkmark.circle")
                        .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                    Text(
                        isMultiSelectMode
                            ? "完成"
                            : (selectionCount > 0 ? "多选 (\(selectionCount))" : "多选")
                    )
                        .font(NetlasTheme.TypeScale.caption)
                }
                .foregroundStyle(isSelectionActive ? Color.accentColor : Color.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    isSelectionActive
                        ? Color.accentColor.opacity(0.12)
                        : NetlasTheme.Control.fill,
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help(isMultiSelectMode
                ? "退出多选，单击案件恢复单案聚焦"
                : (selectionCount > 0
                    ? "已选 \(selectionCount) 案；点击继续多选，普通单击其他案件将只聚焦该案"
                    : "按住 ⌘ 点案件直接多选；也可点此进入多选模式"))
        }
        .padding(.horizontal, NetlasTheme.Space.s4)
        .onboardingTourAnchor(.multiSelect)
    }

    private func compactCaseNumber(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
    }

    private func caseRowSubtitle(for project: Project) -> String? {
        let rawPrimary = project.effectiveCaseNumber
            ?? project.businessProject.trimmedNonEmpty
            ?? project.effectiveCourt
        let compactPrimary = rawPrimary.map(compactCaseNumber) ?? ""
        if let archive = project.archiveNumber.trimmedNonEmpty {
            var primary = compactPrimary
            let yearPrefix = "(\(archive.prefix(4)))"
            if archive.prefix(4).allSatisfy(\.isNumber), primary.hasPrefix(yearPrefix) {
                primary.removeFirst(yearPrefix.count)
            }
            return primary.isEmpty ? archive : "\(archive) · \(primary)"
        }
        return compactPrimary.isEmpty ? nil : compactPrimary
    }

    private func activeCaseRow(
        for project: Project,
        statsByProject: [UUID: SidebarProjectStats]
    ) -> some View {
        let stats = statsByProject[project.id] ?? SidebarProjectStats()
        let isPinned = store.isProjectPinned(project.id)
        return SidebarActiveCaseRow(
            project: project,
            partyText: caseRowSubtitle(for: project),
            nodeCount: stats.total,
            doneCount: stats.done,
            overdueCount: stats.overdue,
            isSelected: currentView == .activity
                ? store.activityFilterProjectID == project.id
                : store.focusedProjectID == project.id,
            isMultiSelected: (AppView.workspaceViews.contains(currentView) || currentView == .inbox)
                && store.caseFilter.selectedProjectIDs.contains(project.id),
            isMultiSelectMode: isMultiSelectMode,
            isPinned: isPinned,
            projectNoun: store.vocabulary.projectNoun,
            savedCaseGroups: store.data.savedCaseGroups,
            activeCaseGroupID: store.focusedCaseGroupID,
            onSelect: {
                store.focusSingleCase(project.id)
                isMultiSelectMode = false
                if !AppView.workspaceViews.contains(currentView) {
                    currentView = lastNonInboxView
                }
            },
            onOpenDossier: {
                store.focusSingleCase(project.id)
                isMultiSelectMode = false
                store.openCaseDossier(project.id)
            },
            onTogglePin: {
                store.togglePinProject(project.id)
            },
            onToggleSelection: {
                store.toggleCaseSelection(project.id)
                if !AppView.workspaceViews.contains(currentView) && currentView != .inbox {
                    currentView = lastNonInboxView
                }
            },
            onToggleCaseGroup: { groupID in
                if let group = store.data.savedCaseGroups.first(where: { $0.id == groupID }),
                   group.projectIDs.contains(project.id) {
                    store.removeProjectFromCaseGroup(project.id, groupID: groupID)
                } else {
                    store.addProjectToCaseGroup(project.id, groupID: groupID)
                }
            },
            onCreateGroupAndAdd: {
                pendingNewGroupProjectID = project.id
                newGroupName = ""
                showSaveGroupAlert = true
            },
            onRemoveFromActiveGroup: {
                if let groupID = store.focusedCaseGroupID {
                    store.removeProjectFromCaseGroup(project.id, groupID: groupID)
                }
            },
            onCreateNode: {
                _ = store.requestNewNode(projectID: project.id)
            },
            onEdit: {
                store.editingProjectID = project.id
            },
            onFocusGraph: {
                store.focusInRelationGraph(.project(project.id))
            },
            onViewActivityLog: {
                store.focusSingleCase(project.id)
                isMultiSelectMode = false
                store.openActivityLog(projectID: project.id)
            },
            onToggleArchive: {
                store.toggleArchiveProject(project.id)
            },
            onDelete: {
                pendingDeleteProject = project
            }
        )
    }

    private func sortActiveCases(
        _ cases: [Project],
        statsByProject: [UUID: SidebarProjectStats]
    ) -> [Project] {
        guard cases.count > 1 else { return cases }
        var defaultIndexByID: [UUID: Int] = [:]
        defaultIndexByID.reserveCapacity(cases.count)
        for (idx, item) in cases.enumerated() {
            defaultIndexByID[item.id] = idx
        }
        var pinnedIndexByID: [UUID: Int] = [:]
        for (idx, id) in store.pinnedProjectIDs.enumerated() {
            pinnedIndexByID[id] = idx
        }
        let sortOrder = caseSortOrder
        return cases.sorted { lhs, rhs in
            let lhsPinnedIdx = pinnedIndexByID[lhs.id]
            let rhsPinnedIdx = pinnedIndexByID[rhs.id]
            let lhsPinned = lhsPinnedIdx != nil
            let rhsPinned = rhsPinnedIdx != nil
            if lhsPinned != rhsPinned {
                return lhsPinned
            }
            if lhsPinned && rhsPinned && sortOrder == .defaultOrder {
                return (lhsPinnedIdx ?? 0) < (rhsPinnedIdx ?? 0)
            }

            let lhsDefault = defaultIndexByID[lhs.id] ?? 0
            let rhsDefault = defaultIndexByID[rhs.id] ?? 0

            switch sortOrder {
            case .defaultOrder:
                return lhsDefault < rhsDefault
            case .urgentFirst:
                let lhsStats = statsByProject[lhs.id] ?? SidebarProjectStats()
                let rhsStats = statsByProject[rhs.id] ?? SidebarProjectStats()
                if lhsStats.overdue != rhsStats.overdue {
                    return lhsStats.overdue > rhsStats.overdue
                }
                let lhsEnd = lhsStats.earliestUnfinishedEnd ?? .distantFuture
                let rhsEnd = rhsStats.earliestUnfinishedEnd ?? .distantFuture
                if lhsEnd != rhsEnd {
                    return lhsEnd < rhsEnd
                }
                return lhsDefault < rhsDefault
            case .archiveNumber:
                let lhsNum = lhs.archiveNumber.trimmedNonEmpty ?? lhs.ledgerArchiveNumber
                let rhsNum = rhs.archiveNumber.trimmedNonEmpty ?? rhs.ledgerArchiveNumber
                switch (lhsNum, rhsNum) {
                case let (a?, b?):
                    let cmp = a.localizedStandardCompare(b)
                    if cmp != .orderedSame { return cmp == .orderedAscending }
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    break
                }
                return lhsDefault < rhsDefault
            case .registrationDateDesc:
                let lhsDate = lhs.registrationDate ?? CaseModelParsing.parseLeadingDate(from: lhs.ledgerRegistrationDate).date
                let rhsDate = rhs.registrationDate ?? CaseModelParsing.parseLeadingDate(from: rhs.ledgerRegistrationDate).date
                switch (lhsDate, rhsDate) {
                case let (a?, b?):
                    if a != b { return a > b }
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    break
                }
                return lhsDefault < rhsDefault
            case .nameAsc:
                let cmp = lhs.name.localizedStandardCompare(rhs.name)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return lhsDefault < rhsDefault
            }
        }
    }

    private func projectUnitKey(_ project: Project) -> String {
        let unit = project.ledgerRegistrationUnit?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return unit.isEmpty ? SidebarCaseFilter.unassignedUnitKey : unit
    }

    private func savedGroupValidCount(_ group: SavedCaseGroup) -> Int {
        group.projectIDs.reduce(into: 0) { count, projectID in
            guard let project = store.project(with: projectID), !project.isArchived else {
                return
            }
            count += 1
        }
    }

    private func isSavedGroupSelected(_ group: SavedCaseGroup) -> Bool {
        AppView.workspaceViews.contains(currentView) && store.focusedCaseGroupID == group.id
    }

    private func unitItems(from projects: [Project]) -> [SidebarUnitItem] {
        let grouped = Dictionary(
            grouping: projects.filter {
                projectUnitKey($0) != SidebarCaseFilter.unassignedUnitKey
            },
            by: projectUnitKey
        )
        return grouped.map {
            SidebarUnitItem(unit: $0.key, count: $0.value.count)
        }.sorted(by: unitItemSort)
    }

    private func unitItemSort(_ lhs: SidebarUnitItem, _ rhs: SidebarUnitItem) -> Bool {
        if lhs.unit == SidebarCaseFilter.unassignedUnitKey { return false }
        if rhs.unit == SidebarCaseFilter.unassignedUnitKey { return true }
        if lhs.count != rhs.count { return lhs.count > rhs.count }
        return lhs.unit.localizedStandardCompare(rhs.unit) == .orderedAscending
    }

    // MARK: - Cached Row Stats

    private func projectNodeStatsByID(now: Date) -> [UUID: SidebarProjectStats] {
        var statsByProject: [UUID: SidebarProjectStats] = [:]
        statsByProject.reserveCapacity(store.data.projects.count)
        for node in store.data.nodes {
            var stats = statsByProject[node.projectID] ?? SidebarProjectStats()
            stats.total += 1
            if node.status == .done {
                stats.done += 1
            }
            if node.isOverdue(relativeTo: now) {
                stats.overdue += 1
            }
            if !node.status.isTerminal {
                if let existing = stats.earliestUnfinishedEnd {
                    if node.end < existing { stats.earliestUnfinishedEnd = node.end }
                } else {
                    stats.earliestUnfinishedEnd = node.end
                }
            }
            statsByProject[node.projectID] = stats
        }
        return statsByProject
    }

    private var deleteProjectDialogBinding: Binding<Bool> {
        Binding(
            get: { pendingDeleteProject != nil },
            set: { if !$0 { pendingDeleteProject = nil } }
        )
    }
}

private struct SidebarProjectStats {
    var total = 0
    var done = 0
    var overdue = 0
    var earliestUnfinishedEnd: Date? = nil
}

private struct SidebarUnitItem: Identifiable {
    let unit: String
    let count: Int
    var id: String { unit }
}

/// 侧栏顶部「筛选」24pt 胶囊触发按钮（与 `CapsuleMenuButton` 几何、描边与悬停态完全一致）。
private struct SidebarFilterTriggerButton<PopoverContent: View>: View {
    let title: String
    let isActive: Bool
    @Binding var isPresented: Bool
    @ViewBuilder let popoverContent: () -> PopoverContent

    @State private var isHovered = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isActive ? Color.accentColor : Color.secondary)

                Text(title)
                    .font(isActive ? NetlasTheme.TypeScale.caption.weight(.semibold) : NetlasTheme.TypeScale.caption)
                    .monospacedDigit()
                    .foregroundStyle(isActive ? Color.accentColor : NetlasTheme.Text.primary.opacity(0.84))
                    .lineLimit(1)

                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(isActive ? Color.accentColor.opacity(0.85) : NetlasTheme.Text.secondary)
            }
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(
                Capsule().fill(
                    isActive
                        ? Color.accentColor.opacity(isHovered || isPresented ? 0.20 : 0.14)
                        : (isHovered || isPresented ? NetlasTheme.Control.hover : NetlasTheme.Control.fill)
                )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { isHovered = $0 }
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            popoverContent()
        }
    }
}

/// 侧栏已激活筛选条件的可移除 22pt 胶囊标签。
private struct SidebarActiveFilterChip: View {
    let systemImage: String
    let title: String
    let onRemove: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onRemove) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.accentColor.opacity(0.88))

                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 148, alignment: .leading)

                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.accentColor.opacity(isHovered ? 1 : 0.72))
            }
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(
                Capsule().fill(Color.accentColor.opacity(isHovered ? 0.18 : 0.11))
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { isHovered = $0 }
        .help("点击移除「\(title)」筛选")
    }
}

/// 侧栏统一全局筛选弹窗：时间范围 / 涉及人员 / 办理状态 / 案件维度。
private struct SidebarFilterPopover: View {
    @Bindable var store: AppStore
    let availableUnits: [SidebarUnitItem]
    let unassignedCount: Int
    let availableBusinessProjects: [(name: String, count: Int)]
    let availableStages: [(stage: String, count: Int)]
    let onDismiss: () -> Void

    @State private var personSearchText = ""
    @State private var showStartDatePicker = false
    @State private var showEndDatePicker = false

    private let popoverWidth: CGFloat = 332
    private let maxBodyHeight: CGFloat = 572

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            ViewThatFits(in: .vertical) {
                sectionsBody
                ScrollView(.vertical, showsIndicators: true) {
                    sectionsBody
                }
                .frame(height: maxBodyHeight)
            }
            .frame(maxHeight: maxBodyHeight)
        }
        .frame(width: popoverWidth)
        .frame(maxHeight: 620)
    }

    // MARK: - Header

    private var headerBar: some View {
        let count = store.caseFilter.activePopoverCriteriaCount
        return HStack(spacing: 7) {
            Text("筛选条件")
                .font(NetlasTheme.TypeScale.bodySemibold)
                .foregroundStyle(.primary)

            if count > 0 {
                Text("\(count)")
                    .font(NetlasTheme.TypeScale.caption.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
            }

            Spacer(minLength: 4)

            if count > 0 {
                Button("清空") {
                    clearPopoverCriteria()
                }
                .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .roundedRect(NetlasTheme.Radius.sm), horizontalPadding: NetlasTheme.Space.s6, verticalPadding: NetlasTheme.Space.s2))
                .font(NetlasTheme.TypeScale.bodySmallMedium)
                .foregroundStyle(NetlasTheme.Text.secondary)
                .help("清空弹窗内所有筛选维度")
            }

            Button("完成", action: onDismiss)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Sections Body

    private var sectionsBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            timeRangeSection
            Divider().opacity(0.6)
            personsSection
            Divider().opacity(0.6)
            statusSection
            Divider().opacity(0.6)
            dimensionsSection
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
    }

    // MARK: - Section 1: 时间范围

    private var timeRangeSection: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 4)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionLabel("时间范围")
                Spacer(minLength: 4)
                if store.caseFilter.timePreset != .all {
                    Button("不限") {
                        store.caseFilter.timePreset = .all
                        store.caseFilter.customStartDate = nil
                        store.caseFilter.customEndDate = nil
                    }
                    .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .roundedRect(NetlasTheme.Radius.sm), horizontalPadding: NetlasTheme.Space.s6, verticalPadding: NetlasTheme.Space.s2))
                    .font(NetlasTheme.TypeScale.caption)
                    .foregroundStyle(Color.accentColor)
                }
            }

            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(CaseTimeFilterPreset.allCases) { preset in
                    let isSelected = store.caseFilter.timePreset == preset
                    let pillTint: Color = preset == .overdue ? .red : .accentColor
                    FilterPopoverPill(
                        title: preset.label,
                        isSelected: isSelected,
                        tint: pillTint
                    ) {
                        store.caseFilter.timePreset = preset
                        if preset != .custom {
                            store.caseFilter.customStartDate = nil
                            store.caseFilter.customEndDate = nil
                        }
                    }
                }
            }

            if store.caseFilter.timePreset != .all {
                HStack(spacing: 4) {
                    ForEach(CaseTimeFilterBasis.allCases) { basis in
                        let isSelected = store.caseFilter.timeBasis == basis
                        Button {
                            store.caseFilter.timeBasis = basis
                        } label: {
                            Text(basis.label)
                                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                                .frame(maxWidth: .infinity)
                                .frame(height: 24)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
                                )
                                .overlay {
                                    if isSelected {
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .strokeBorder(NetlasTheme.Stroke.accent(Color.accentColor), lineWidth: 1)
                                    }
                                }
                                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(NetlasTheme.Control.fill)
                )
            }

            if store.caseFilter.timePreset == .custom {
                HStack(spacing: 8) {
                    customDateField(
                        label: "开始日期",
                        date: $store.caseFilter.customStartDate,
                        isPresented: $showStartDatePicker
                    )
                    customDateField(
                        label: "结束日期",
                        date: $store.caseFilter.customEndDate,
                        isPresented: $showEndDatePicker
                    )
                }
            }
        }
    }

    private func customDateField(
        label: String,
        date: Binding<Date?>,
        isPresented: Binding<Bool>
    ) -> some View {
        let pickerSelection = Binding<Date>(
            get: { date.wrappedValue ?? Date() },
            set: { date.wrappedValue = $0 }
        )
        return VStack(alignment: .leading, spacing: 3.5) {
            Text(label)
                .font(NetlasTheme.TypeScale.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 5) {
                Button {
                    isPresented.wrappedValue.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "calendar")
                            .font(NetlasTheme.TypeScale.caption)
                            .foregroundStyle(date.wrappedValue != nil ? Color.accentColor : Color.secondary)

                        Text(date.wrappedValue.map(formatSlashDate) ?? "不限")
                            .font(date.wrappedValue != nil ? NetlasTheme.TypeScale.bodySmallMedium : NetlasTheme.TypeScale.bodySmall)
                            .monospacedDigit()
                            .foregroundStyle(date.wrappedValue != nil ? .primary : .secondary)
                            .lineLimit(1)

                        Spacer(minLength: 2)
                    }
                    .frame(maxWidth: .infinity, minHeight: 26, maxHeight: 26, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .popover(isPresented: isPresented, arrowEdge: .bottom) {
                    CalendarDatePicker(selection: pickerSelection) {
                        isPresented.wrappedValue = false
                    }
                    .padding(12)
                    .frame(width: 260)
                }

                if date.wrappedValue != nil {
                    Button {
                        date.wrappedValue = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(NetlasTheme.Text.secondary)
                    }
                    .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .circle, horizontalPadding: 4, verticalPadding: 4))
                    .help("清除\(label)")
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(
                NetlasTheme.Surface.surfaceSubtle,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(
                        date.wrappedValue != nil
                            ? Color.accentColor.opacity(0.38)
                            : NetlasTheme.Stroke.standard,
                        lineWidth: 1
                    )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Section 2: 涉及人员

    private var personsSection: some View {
        let trimmedQuery = personSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let grouped = filteredPersonGroups(query: trimmedQuery)
        let selectedIDs = sortedSelectedPersonIDs

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionLabel("涉及人员")
                if !selectedIDs.isEmpty {
                    Text("已选 \(selectedIDs.count)")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                }
                Spacer(minLength: 4)
                if !selectedIDs.isEmpty {
                    Button("清空") {
                        store.caseFilter.personIDs.removeAll()
                    }
                    .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .roundedRect(NetlasTheme.Radius.sm), horizontalPadding: NetlasTheme.Space.s6, verticalPadding: NetlasTheme.Space.s2))
                    .font(NetlasTheme.TypeScale.caption)
                    .foregroundStyle(Color.accentColor)
                }
            }

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                TextField("搜索当事人、律师或联系人…", text: $personSearchText)
                    .textFieldStyle(.plain)
                    .font(NetlasTheme.TypeScale.bodySmall)

                if !personSearchText.isEmpty {
                    Button {
                        personSearchText = ""
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(NetlasTheme.Text.secondary)
                    }
                    .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .circle, horizontalPadding: 4, verticalPadding: 4))
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(NetlasTheme.Surface.surfaceSubtle, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 1)
            }

            if !selectedIDs.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(selectedIDs, id: \.self) { personID in
                            let person = store.person(id: personID)
                            SidebarActiveFilterChip(
                                systemImage: person?.kind.systemImage ?? "person",
                                title: person?.name ?? store.personNameMap[personID] ?? "未知人员"
                            ) {
                                store.caseFilter.personIDs.remove(personID)
                            }
                        }
                    }
                }
            }

            Group {
                if grouped.isEmpty {
                    Text(trimmedQuery.isEmpty ? "暂无涉案人员" : "未找到匹配的人员")
                        .font(NetlasTheme.TypeScale.bodySmall)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                } else {
                    ViewThatFits(in: .vertical) {
                        personGroupsList(grouped)
                        ScrollView(.vertical, showsIndicators: true) {
                            personGroupsList(grouped)
                        }
                        .frame(height: 112)
                    }
                    .frame(maxHeight: 112)
                }
            }
            .background(
                NetlasTheme.Surface.surfaceSubtle,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
        }
    }

    private func personGroupsList(_ groups: [(title: String, persons: [Person])]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(groups, id: \.title) { group in
                VStack(alignment: .leading, spacing: 2) {
                    Text(group.title)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 8)
                        .padding(.top, 3)

                    ForEach(group.persons) { person in
                        let isSelected = store.caseFilter.personIDs.contains(person.id)
                        CapsuleMenuOptionRow(
                            title: person.name,
                            trailingText: "\(store.caseCount(forPerson: person.id)) 案",
                            systemImage: person.kind.systemImage,
                            iconColor: sidebarPersonKindTint(person.kind),
                            isSelected: isSelected
                        ) {
                            if isSelected {
                                store.caseFilter.personIDs.remove(person.id)
                            } else {
                                store.caseFilter.personIDs.insert(person.id)
                            }
                        }
                    }
                }
            }
        }
        .padding(5)
    }

    private func filteredPersonGroups(query: String) -> [(title: String, persons: [Person])] {
        let base = store.filterablePersonsGrouped
        guard !query.isEmpty else { return base }
        return base.compactMap { group in
            let matches = group.persons.filter { $0.matches(query: query) }
            return matches.isEmpty ? nil : (title: group.title, persons: matches)
        }
    }

    private var sortedSelectedPersonIDs: [UUID] {
        let names = store.personNameMap
        return store.caseFilter.personIDs.sorted { lhs, rhs in
            let lName = names[lhs] ?? ""
            let rName = names[rhs] ?? ""
            if lName != rName { return lName.localizedStandardCompare(rName) == .orderedAscending }
            return uuidLessThan(lhs, rhs)
        }
    }

    // MARK: - Section 3: 办理状态

    private var statusSection: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 2)
        return VStack(alignment: .leading, spacing: 8) {
            sectionLabel("办理状态")

            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(CaseStatusFilter.allCases) { status in
                    FilterPopoverPill(
                        title: status.label,
                        isSelected: store.caseFilter.statusFilter == status,
                        tint: status == .monitoringOnly ? .teal : .accentColor
                    ) {
                        store.caseFilter.statusFilter = status
                    }
                }
            }
        }
    }

    // MARK: - Section 4: 案件维度

    private var dimensionsSection: some View {
        let hasUnitOptions = !availableUnits.isEmpty || unassignedCount > 0 || store.caseFilter.unit != nil
        let hasProjectOptions = !availableBusinessProjects.isEmpty || store.caseFilter.businessProject != nil
        let hasStageOptions = !availableStages.isEmpty || store.caseFilter.stage != nil

        return VStack(alignment: .leading, spacing: 8) {
            sectionLabel("案件维度")

            VStack(spacing: 7) {
                dimensionRow("登记单位") {
                    FilterPopoverSelectButton(
                        title: currentUnitLabel,
                        isPlaceholder: store.caseFilter.unit == nil,
                        isActive: store.caseFilter.unit != nil,
                        isDisabled: !hasUnitOptions,
                        popoverMinWidth: 210
                    ) { dismiss in
                        CapsuleMenuOptionRow(
                            title: "全部单位",
                            isSelected: store.caseFilter.unit == nil
                        ) {
                            store.caseFilter.unit = nil
                            dismiss()
                        }
                        if !availableUnits.isEmpty {
                            Divider().padding(.vertical, 2)
                            ForEach(availableUnits) { item in
                                CapsuleMenuOptionRow(
                                    title: item.unit,
                                    trailingText: "\(item.count)",
                                    isSelected: store.caseFilter.unit == item.unit
                                ) {
                                    store.caseFilter.unit = item.unit
                                    dismiss()
                                }
                            }
                        }
                        if unassignedCount > 0 {
                            Divider().padding(.vertical, 2)
                            CapsuleMenuOptionRow(
                                title: "未填单位",
                                trailingText: "\(unassignedCount)",
                                isSelected: store.caseFilter.unit == SidebarCaseFilter.unassignedUnitKey
                            ) {
                                store.caseFilter.unit = SidebarCaseFilter.unassignedUnitKey
                                dismiss()
                            }
                        }
                    }
                }

                dimensionRow("涉案项目") {
                    FilterPopoverSelectButton(
                        title: store.caseFilter.businessProject ?? (hasProjectOptions ? "全部项目" : "暂无项目"),
                        isPlaceholder: store.caseFilter.businessProject == nil,
                        isActive: store.caseFilter.businessProject != nil,
                        isDisabled: !hasProjectOptions,
                        popoverMinWidth: 224
                    ) { dismiss in
                        CapsuleMenuOptionRow(
                            title: "全部项目",
                            isSelected: store.caseFilter.businessProject == nil
                        ) {
                            store.caseFilter.businessProject = nil
                            dismiss()
                        }
                        if !availableBusinessProjects.isEmpty {
                            Divider().padding(.vertical, 2)
                            ForEach(availableBusinessProjects, id: \.name) { item in
                                CapsuleMenuOptionRow(
                                    title: item.name,
                                    trailingText: "\(item.count)",
                                    isSelected: store.caseFilter.businessProject == item.name
                                ) {
                                    store.caseFilter.businessProject = item.name
                                    dismiss()
                                }
                            }
                        }
                    }
                }

                dimensionRow("程序阶段") {
                    FilterPopoverSelectButton(
                        title: store.caseFilter.stage ?? (hasStageOptions ? "全部阶段" : "暂无阶段"),
                        isPlaceholder: store.caseFilter.stage == nil,
                        isActive: store.caseFilter.stage != nil,
                        isDisabled: !hasStageOptions,
                        popoverMinWidth: 190
                    ) { dismiss in
                        CapsuleMenuOptionRow(
                            title: "全部阶段",
                            isSelected: store.caseFilter.stage == nil
                        ) {
                            store.caseFilter.stage = nil
                            dismiss()
                        }
                        if !availableStages.isEmpty {
                            Divider().padding(.vertical, 2)
                            ForEach(availableStages, id: \.stage) { item in
                                CapsuleMenuOptionRow(
                                    title: item.stage,
                                    trailingText: "\(item.count)",
                                    isSelected: store.caseFilter.stage == item.stage
                                ) {
                                    store.caseFilter.stage = item.stage
                                    dismiss()
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func dimensionRow<Content: View>(
        _ label: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(NetlasTheme.TypeScale.bodySmallMedium)
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .leading)
            content()
        }
    }

    private var currentUnitLabel: String {
        guard let unit = store.caseFilter.unit else {
            return (availableUnits.isEmpty && unassignedCount == 0) ? "暂无单位" : "全部单位"
        }
        return unit == SidebarCaseFilter.unassignedUnitKey ? "未填单位" : unit
    }

    private func clearPopoverCriteria() {
        store.caseFilter.timePreset = .all
        store.caseFilter.timeBasis = .nodeDeadline
        store.caseFilter.customStartDate = nil
        store.caseFilter.customEndDate = nil
        store.caseFilter.personIDs.removeAll()
        store.caseFilter.statusFilter = .allActive
        store.caseFilter.unit = nil
        store.caseFilter.businessProject = nil
        store.caseFilter.stage = nil
    }

    private func formatSlashDate(_ date: Date) -> String {
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return "\(comps.year ?? 0)/\(comps.month ?? 1)/\(comps.day ?? 1)"
    }
}

/// 筛选弹窗内等宽圆角选项胶囊。
private struct FilterPopoverPill: View {
    let title: String
    let isSelected: Bool
    var tint: Color = .accentColor
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(isSelected ? NetlasTheme.TypeScale.caption.weight(.semibold) : NetlasTheme.TypeScale.caption)
                .foregroundStyle(isSelected ? tint : NetlasTheme.Text.primary.opacity(0.84))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity)
                .frame(height: 26)
                .padding(.horizontal, 4)
                .background(
                    Capsule().fill(
                        isSelected
                            ? tint.opacity(isHovered ? 0.20 : 0.14)
                            : (isHovered ? NetlasTheme.Control.hover : NetlasTheme.Control.fill)
                    )
                )
                .overlay {
                    Capsule().strokeBorder(
                        isSelected
                            ? tint.opacity(0.42)
                            : (isHovered ? NetlasTheme.Stroke.standard : NetlasTheme.Stroke.subtle),
                        lineWidth: 1
                    )
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

/// 筛选弹窗内 `SubCard` 风格 28pt 下拉选择框（原生 Button + Popover，杜绝 `NSPopUpButton` 错位箭头）。
private struct FilterPopoverSelectButton<PopoverContent: View>: View {
    let title: String
    var isPlaceholder: Bool = false
    var isActive: Bool = false
    var isDisabled: Bool = false
    var popoverMinWidth: CGFloat = 184
    var popoverMaxWidth: CGFloat = 290
    var popoverMaxHeight: CGFloat = 260
    @ViewBuilder let popoverContent: (@escaping () -> Void) -> PopoverContent

    @State private var isPresented = false
    @State private var isHovered = false

    var body: some View {
        Button {
            guard !isDisabled else { return }
            isPresented.toggle()
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                    .foregroundStyle(
                        isDisabled
                            ? NetlasTheme.Text.tertiary
                            : (isActive ? Color.accentColor : (isPlaceholder ? Color.secondary : Color.primary))
                    )
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(isActive ? Color.accentColor.opacity(0.85) : .secondary)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 28, alignment: .leading)
            .background(
                (isActive
                    ? Color.accentColor.opacity(isHovered || isPresented ? 0.12 : 0.08)
                    : (isHovered || isPresented ? NetlasTheme.Surface.surfaceRaised : NetlasTheme.Surface.surfaceSubtle)),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.55 : 1)
        .onHover { isHovered = $0 }
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            ViewThatFits(in: .vertical) {
                VStack(alignment: .leading, spacing: 2) {
                    popoverContent { isPresented = false }
                }
                .padding(6)
                .frame(minWidth: popoverMinWidth, maxWidth: popoverMaxWidth)

                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        popoverContent { isPresented = false }
                    }
                    .padding(6)
                }
                .frame(minWidth: popoverMinWidth, maxWidth: popoverMaxWidth)
                .frame(height: popoverMaxHeight)
            }
            .frame(maxHeight: popoverMaxHeight)
        }
    }
}

private func sidebarPersonKindTint(_ kind: PersonKind) -> Color {
    switch kind {
    case .natural: return .blue
    case .legalEntity: return .indigo
    case .otherOrganization: return .purple
    case .lawyer: return .teal
    case .internalContact: return .orange
    }
}

private struct SidebarDockIconButton: View {
    let systemImage: String
    let help: String
    var isActive: Bool = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(NetlasTheme.TypeScale.bodySmallMedium)
                .foregroundStyle(isHovered || isActive ? NetlasTheme.Text.primary : NetlasTheme.Text.secondary)
                .frame(width: 26, height: 26)
                .background(
                    Circle().fill(isHovered || isActive ? NetlasTheme.Control.hover : .clear)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(NetlasTheme.Motion.hover, value: isHovered)
        .help(help)
    }
}

private struct SidebarRowSelectionBackground: View {
    let isSelected: Bool
    let isHovered: Bool
    let cornerRadius: CGFloat

    @ViewBuilder
    var body: some View {
        if isSelected {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.accentColor.opacity(0.15))
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(NetlasTheme.Stroke.accent(Color.accentColor), lineWidth: 1)
                }
        } else if isHovered {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(NetlasTheme.Control.fill)
        }
    }
}

/// 自持有 hover 状态的导航行：光标移动不再触发 SidebarView.body 重建。
private struct SidebarNavRow: View {
    let icon: String
    let iconColor: Color
    let title: String
    let badgeText: String?
    let badgeColor: Color
    let badgeEmphasis: Bool
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: NetlasTheme.Space.s8) {
            Image(systemName: icon)
                .font(NetlasTheme.TypeScale.bodyMedium)
                .foregroundStyle(iconColor)
                .frame(width: 20, height: 20, alignment: .center)

            Text(title)
                .font(isSelected ? NetlasTheme.TypeScale.bodySemibold : NetlasTheme.TypeScale.bodyMedium)
                .foregroundStyle(NetlasTheme.Text.primary)
                .lineLimit(1)

            Spacer(minLength: NetlasTheme.Space.s4)

            if let badgeText {
                if badgeEmphasis {
                    NetlasPill(
                        text: badgeText,
                        style: .solid(badgeColor),
                        size: .compact,
                        numeric: true
                    )
                } else {
                    Text(badgeText)
                        .font(NetlasTheme.TypeScale.caption)
                        .monospacedDigit()
                        .foregroundStyle(badgeColor)
                }
            }
        }
        .padding(.horizontal, NetlasTheme.Space.s8)
        .padding(.vertical, NetlasTheme.Space.s6)
        .background {
            SidebarRowSelectionBackground(
                isSelected: isSelected,
                isHovered: isHovered,
                cornerRadius: NetlasTheme.Radius.md
            )
        }
        .contentShape(RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous))
        .onTapGesture(perform: action)
        .onHover { isHovered = $0 }
    }
}

/// 案件集叠层卡片：背卡露边（背卡层数随案件数 0/1/2）+ 前 3 个案件的叠放迷你首字徽标，
/// 悬停时徽标扇开、背卡微微上浮。自持有 hover 状态，不触发侧栏整体重建。
private struct SidebarCaseGroupDeckRow: View {
    let name: String
    let caseCount: Int
    let cases: [Project]
    let isSelected: Bool
    let onSelect: () -> Void
    let onDropProject: (UUID) -> Bool

    @State private var isHovered = false
    @State private var isDropTargeted = false

    private var peekCount: Int {
        if cases.count >= 3 { return 2 }
        if cases.count == 2 { return 1 }
        return 0
    }

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
    }

    var body: some View {
        ZStack(alignment: .top) {
            if peekCount >= 2 {
                peekLayer(
                    inset: 12,
                    y: isHovered ? -9.5 : -7,
                    tint: cases[2].displayColor,
                    fill: NetlasTheme.Surface.surfaceSubtle
                )
            }
            if peekCount >= 1 {
                peekLayer(
                    inset: 6,
                    y: isHovered ? -5 : -3.5,
                    tint: cases[1].displayColor,
                    fill: NetlasTheme.Surface.surface
                )
            }
            mainCard
        }
        .padding(.top, peekCount >= 2 ? 11 : (peekCount == 1 ? 6 : 0))
        .animation(NetlasTheme.Motion.snap, value: isHovered)
        .animation(NetlasTheme.Motion.hover, value: isDropTargeted)
        .onHover { isHovered = $0 }
        .dropDestination(for: String.self) { items, _ in
            var handled = false
            for raw in items {
                guard let uuid = UUID(uuidString: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
                      onDropProject(uuid) else {
                    return false
                }
                handled = true
            }
            return handled
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
    }

    private func peekLayer(inset: CGFloat, y: CGFloat, tint: Color, fill: Color) -> some View {
        cardShape
            .fill(fill)
            .overlay { cardShape.fill(tint.opacity(0.06)) }
            .overlay { cardShape.strokeBorder(tint.opacity(0.42), lineWidth: 0.75) }
            .padding(.horizontal, inset)
            .frame(height: 22)
            .offset(y: y)
    }

    private var mainCard: some View {
        HStack(spacing: NetlasTheme.Space.s8) {
            monogramChips

            Text(name)
                .font(NetlasTheme.TypeScale.bodyMedium)
                .foregroundStyle(NetlasTheme.Text.primary)
                .lineLimit(1)

            Spacer(minLength: NetlasTheme.Space.s4)

            Text("\(caseCount)")
                .font(NetlasTheme.TypeScale.caption)
                .monospacedDigit()
                .foregroundStyle(NetlasTheme.Text.secondary)
        }
        .padding(.horizontal, NetlasTheme.Space.s8)
        .padding(.vertical, NetlasTheme.Space.s6)
        .background {
            ZStack {
                cardShape.fill(NetlasTheme.Surface.surface)
                SidebarRowSelectionBackground(
                    isSelected: isSelected,
                    isHovered: isHovered,
                    cornerRadius: NetlasTheme.Radius.md
                )
                if isDropTargeted {
                    cardShape.fill(Color.accentColor.opacity(0.10))
                }
            }
        }
        .overlay {
            if isDropTargeted {
                cardShape.strokeBorder(Color.accentColor, lineWidth: 1.5)
            }
        }
        .contentShape(cardShape)
        .onTapGesture(perform: onSelect)
    }

    @ViewBuilder
    private var monogramChips: some View {
        if cases.isEmpty {
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(NetlasTheme.Text.secondary)
                .frame(width: 20, height: 20)
        } else {
            HStack(spacing: isHovered ? -4 : -7) {
                ForEach(Array(cases.prefix(3).enumerated()), id: \.element.id) { _, project in
                    NetlasCaseMonogramBadge(
                        name: project.name,
                        color: project.displayColor,
                        size: .mini
                    )
                    .padding(1.5)
                    .background(
                        NetlasTheme.Surface.surface,
                        in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
                    )
                }
            }
            .animation(NetlasTheme.Motion.snap, value: isHovered)
            .frame(minWidth: 20, alignment: .leading)
        }
    }
}

/// 自持有 hover 状态的在办案件行：紧凑两行密度 + 首字徽标（进度细线 / 状态圆点）。
/// 统计由父视图一次遍历后注入；hover 时右侧计数切换为 + / ⋯ 快捷操作。
private struct SidebarActiveCaseRow: View {
    let project: Project
    let partyText: String?
    let nodeCount: Int
    let doneCount: Int
    let overdueCount: Int
    let isSelected: Bool
    let isMultiSelected: Bool
    let isMultiSelectMode: Bool
    let isPinned: Bool
    let projectNoun: String
    let savedCaseGroups: [SavedCaseGroup]
    let activeCaseGroupID: UUID?
    let onSelect: () -> Void
    let onOpenDossier: () -> Void
    let onTogglePin: () -> Void
    let onToggleSelection: () -> Void
    let onToggleCaseGroup: (UUID) -> Void
    let onCreateGroupAndAdd: () -> Void
    let onRemoveFromActiveGroup: () -> Void
    let onCreateNode: () -> Void
    let onEdit: () -> Void
    let onFocusGraph: () -> Void
    let onViewActivityLog: () -> Void
    let onToggleArchive: () -> Void
    let onDelete: () -> Void

    @State private var isHovered = false

    private var ratio: Double {
        nodeCount > 0 ? Double(doneCount) / Double(nodeCount) : 0
    }

    private var statusDot: Color? {
        if overdueCount > 0 { return NetlasTheme.Semantic.overdue.foreground }
        if project.caseStatus == .monitoring { return .teal }
        return nil
    }

    private var partyBadgeColor: Color {
        switch project.effectivePartySide {
        case .ours: return project.displayColor
        case .opposing: return NetlasTheme.Semantic.overdue.foreground
        case .other, nil: return NetlasTheme.Text.secondary
        }
    }

    private var rowHelpText: String {
        var identity: [String] = []
        if let archive = project.archiveNumber.trimmedNonEmpty {
            identity.append("档案号：\(archive)")
        }
        if let caseNumber = project.effectiveCaseNumber?.trimmedNonEmpty {
            identity.append("案号：\(caseNumber)")
        }
        if let court = project.effectiveCourt?.trimmedNonEmpty {
            identity.append("法院：\(court)")
        }
        var context: [String] = []
        if let stage = project.effectiveStageLabel {
            context.append("阶段：\(stage)")
        }
        if let bp = project.businessProject.trimmedNonEmpty {
            context.append("项目：\(bp)")
        }
        let actionHint = isMultiSelectMode
            ? "单击加入或移出多选聚焦"
            : "单击聚焦此案；开启多选后单击即可加选，按住 Command 也可多选"
        context.append(actionHint)
        var lines = [project.name]
        if !identity.isEmpty { lines.append(identity.joined(separator: " · ")) }
        lines.append(context.joined(separator: " · "))
        return lines.joined(separator: "\n")
    }

    var body: some View {
        HStack(alignment: .center, spacing: NetlasTheme.Space.s8) {
            leadingBadge

            VStack(alignment: .leading, spacing: NetlasTheme.Space.s2) {
                // 第 1 行：案件名 + 右侧计数（悬停原地切为两枚紧致图标，不改行高、不包实白大胶囊）
                HStack(alignment: .center, spacing: NetlasTheme.Space.s4) {
                    if isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(project.displayColor)
                            .help("已置顶")
                    }

                    Text(project.name)
                        .font(NetlasTheme.TypeScale.bodyMedium)
                        .foregroundStyle(NetlasTheme.Text.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)

                    Spacer(minLength: NetlasTheme.Space.s4)

                    if isHovered && !isMultiSelectMode {
                        hoverActions
                    } else {
                        Text("\(doneCount)/\(nodeCount)")
                            .font(NetlasTheme.TypeScale.captionRegular)
                            .netlasNumeric()
                            .foregroundStyle(NetlasTheme.Text.tertiary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .frame(minHeight: 20)

                // 第 2 行：副标题（案号/档案号）+ 克制状态胶囊
                HStack(alignment: .center, spacing: NetlasTheme.Space.s4) {
                    if let partyText {
                        Text(partyText)
                            .font(NetlasTheme.TypeScale.captionRegular)
                            .foregroundStyle(NetlasTheme.Text.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .layoutPriority(0)
                    }

                    Spacer(minLength: 0)

                    if overdueCount > 0 {
                        NetlasPill(
                            text: "逾\(overdueCount)",
                            style: .tone(NetlasTheme.Semantic.overdue),
                            size: .compact,
                            numeric: true
                        )
                        .help("\(overdueCount) 个节点已逾期")
                    } else if project.caseStatus == .monitoring {
                        NetlasPill(text: "履行中", style: .tinted(.teal), size: .compact)
                            .help("案件处于履行监控中（调解/和解分期或执行跟进）")
                    }

                    if let role = project.effectivePartyRole {
                        NetlasPill(
                            text: role.label,
                            style: .tinted(partyBadgeColor),
                            size: .compact,
                            shrinkable: true
                        )
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(0)
                        .help(
                            project.effectivePartySide.map {
                                "当事人归属：\($0.label)"
                            } ?? "当事人诉讼地位"
                        )
                    }
                }
            }
        }
        .padding(.horizontal, NetlasTheme.Space.s8)
        .padding(.vertical, NetlasTheme.Space.s6)
        .background {
            SidebarRowSelectionBackground(
                isSelected: isSelected || isMultiSelected,
                isHovered: isHovered,
                cornerRadius: NetlasTheme.Radius.md
            )
        }
        .contentShape(RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous))
        .onTapGesture {
            if isMultiSelectMode || NSEvent.modifierFlags.contains(.command) {
                onToggleSelection()
            } else {
                onSelect()
            }
        }
        .onHover { isHovered = $0 }
        .help(rowHelpText)
        .draggable(project.id.uuidString)
        .contextMenu {
            Button("查看\(projectNoun)卷宗概览", action: onOpenDossier)
            Button(isPinned ? "取消置顶" : "置顶此\(projectNoun)", action: onTogglePin)
            Button(
                isMultiSelected ? "移出多选聚焦" : "加入多选聚焦",
                action: onToggleSelection
            )

            Menu("加入案件集") {
                ForEach(savedCaseGroups) { group in
                    let isMember = group.projectIDs.contains(project.id)
                    Button {
                        onToggleCaseGroup(group.id)
                    } label: {
                        if isMember {
                            Label(group.name, systemImage: "checkmark")
                        } else {
                            Text(group.name)
                        }
                    }
                }
                if !savedCaseGroups.isEmpty {
                    Divider()
                }
                Button("+ 新建案件集并加入…", action: onCreateGroupAndAdd)
            }

            if let activeCaseGroupID,
               savedCaseGroups.first(where: { $0.id == activeCaseGroupID })?.projectIDs.contains(project.id) == true {
                Button("移出当前案件集", action: onRemoveFromActiveGroup)
            }

            Divider()
            Button("在关系图谱中查看", action: onFocusGraph)
            Button("查看操作记录", action: onViewActivityLog)
            Button("新建节点", action: onCreateNode)
            Button("编辑\(projectNoun)信息", action: onEdit)
            Button("归档\(projectNoun)", action: onToggleArchive)
            Divider()
            Button("删除\(projectNoun)", role: .destructive, action: onDelete)
        }
    }

    @ViewBuilder
    private var leadingBadge: some View {
        if isMultiSelectMode {
            Image(systemName: isMultiSelected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(isMultiSelected ? Color.accentColor : NetlasTheme.Text.secondary)
                .frame(width: 20, height: 20)
        } else {
            NetlasCaseMonogramBadge(
                name: project.name,
                color: project.displayColor,
                progressRatio: ratio,
                statusDot: statusDot
            )
        }
    }

    private var hoverActions: some View {
        HStack(spacing: NetlasTheme.Space.s2) {
            Button(action: onCreateNode) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 20, height: 20)
                    .contentShape(Circle())
            }
            .buttonStyle(NetlasInteractiveButtonStyle(
                role: .ghost,
                shape: .circle,
                horizontalPadding: 0,
                verticalPadding: 0
            ))
            .help("在「\(project.name)」新建节点")

            Button(action: onEdit) {
                Image(systemName: "ellipsis")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 20, height: 20)
                    .contentShape(Circle())
            }
            .buttonStyle(NetlasInteractiveButtonStyle(
                role: .ghost,
                shape: .circle,
                horizontalPadding: 0,
                verticalPadding: 0
            ))
            .help("编辑案件信息")
        }
        .foregroundStyle(NetlasTheme.Text.secondary)
        .fixedSize()
        .transition(.opacity)
    }
}

/// 自持有 hover 状态的归档案件行：与在办行同一 20pt 首字徽标 + 两行紧凑结构。
private struct SidebarArchivedCaseRow: View {
    let project: Project
    let partyText: String?
    let isSelected: Bool
    let projectNoun: String
    let onSelect: () -> Void
    let onOpenDossier: () -> Void
    let onFocusGraph: () -> Void
    let onViewActivityLog: () -> Void
    let onToggleArchive: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: NetlasTheme.Space.s8) {
            NetlasCaseMonogramBadge(
                name: project.name,
                color: project.displayColor
            )
            .opacity(isSelected ? 1 : 0.72)

            VStack(alignment: .leading, spacing: NetlasTheme.Space.s2) {
                Text(project.name)
                    .font(isSelected ? NetlasTheme.TypeScale.bodySmallSemibold : NetlasTheme.TypeScale.bodySmallMedium)
                    .foregroundStyle(isSelected ? NetlasTheme.Text.primary : NetlasTheme.Text.secondary)
                    .lineLimit(1)

                if let partyText {
                    Text(partyText)
                        .font(NetlasTheme.TypeScale.captionRegular)
                        .foregroundStyle(NetlasTheme.Text.tertiary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: NetlasTheme.Space.s4)
        }
        .padding(.horizontal, NetlasTheme.Space.s8)
        .padding(.vertical, NetlasTheme.Space.s4)
        .background {
            SidebarRowSelectionBackground(
                isSelected: isSelected,
                isHovered: isHovered,
                cornerRadius: NetlasTheme.Radius.md
            )
        }
        .contentShape(RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous))
        .onTapGesture(perform: onSelect)
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("查看\(projectNoun)卷宗概览", action: onOpenDossier)
            Divider()
            Button("在关系图谱中查看", action: onFocusGraph)
            Button("查看操作记录", action: onViewActivityLog)
            Button("取消归档", action: onToggleArchive)
            Button("编辑\(projectNoun)信息", action: onEdit)
            Divider()
            Button("删除\(projectNoun)", role: .destructive, action: onDelete)
        }
    }
}

/// 案件集成员管理 Sheet：支持按名称/案号/档案号搜索并批量勾选组内案件。
private struct CaseGroupMembersSheet: View {
    let store: AppStore
    let group: SavedCaseGroup

    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @State private var selectedIDs: Set<UUID>

    init(store: AppStore, group: SavedCaseGroup) {
        self.store = store
        self.group = group
        _selectedIDs = State(initialValue: Set(group.projectIDs))
    }

    private var candidateProjects: [Project] {
        let memberSet = Set(group.projectIDs)
        let pool = store.data.projects.filter { !$0.isArchived || memberSet.contains($0.id) }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return pool }
        return pool.filter { project in
            if project.name.localizedCaseInsensitiveContains(query) { return true }
            if let archive = project.archiveNumber, archive.localizedCaseInsensitiveContains(query) { return true }
            if let ledgerArchive = project.ledgerArchiveNumber, ledgerArchive.localizedCaseInsensitiveContains(query) { return true }
            if project.allCaseNumbers.contains(where: { $0.localizedCaseInsensitiveContains(query) }) { return true }
            if project.allCourts.contains(where: { $0.localizedCaseInsensitiveContains(query) }) { return true }
            if let biz = project.businessProject, biz.localizedCaseInsensitiveContains(query) { return true }
            return false
        }
    }

    var body: some View {
        let candidates = candidateProjects
        ModalSheetChrome {
            HStack(spacing: NetlasTheme.Space.s8) {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: NetlasTheme.Space.s2) {
                    Text("管理「\(group.name)」成员")
                        .font(NetlasTheme.TypeScale.title)
                        .foregroundStyle(NetlasTheme.Text.primary)
                    Text("已选 \(selectedIDs.count) 个\(store.vocabulary.projectNoun)")
                        .font(NetlasTheme.TypeScale.captionRegular)
                        .netlasNumeric()
                        .foregroundStyle(NetlasTheme.Text.secondary)
                }
                Spacer(minLength: 0)
            }
        } content: {
            VStack(spacing: 0) {
                HStack(spacing: NetlasTheme.Space.s6) {
                    Image(systemName: "magnifyingglass")
                        .font(NetlasTheme.TypeScale.bodySmall)
                        .foregroundStyle(NetlasTheme.Text.secondary)
                    TextField(
                        "搜索\(store.vocabulary.projectNoun)名称、档案号或案号…",
                        text: $searchText
                    )
                    .textFieldStyle(.plain)
                    .font(NetlasTheme.TypeScale.body)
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
                .padding(.horizontal, NetlasTheme.Space.s12)
                .padding(.vertical, NetlasTheme.Space.s6)
                .background(NetlasTheme.Surface.input, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
                }
                .padding(.horizontal, NetlasTheme.Space.s16)
                .padding(.vertical, NetlasTheme.Space.s12)

                Divider()

                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: NetlasTheme.Space.s4) {
                        if candidates.isEmpty {
                            Text("未找到匹配的\(store.vocabulary.projectNoun)")
                                .font(NetlasTheme.TypeScale.bodySmall)
                                .foregroundStyle(NetlasTheme.Text.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, NetlasTheme.Space.s24)
                        } else {
                            ForEach(candidates) { project in
                                memberRow(project)
                            }
                        }
                    }
                    .padding(NetlasTheme.Space.s12)
                }
                .frame(minHeight: 260, maxHeight: 380)
            }
            .background(NetlasTheme.Surface.surfaceSubtle)
        } footer: {
            ModalSheetConfirmFooter(
                primaryTitle: "保存",
                onCancel: { dismiss() },
                onPrimary: {
                    let kept = group.projectIDs.filter { selectedIDs.contains($0) }
                    let keptSet = Set(kept)
                    let added = store.data.projects
                        .filter { selectedIDs.contains($0.id) && !keptSet.contains($0.id) }
                        .map(\.id)
                    store.updateCaseGroupMembers(group.id, projectIDs: kept + added)
                    dismiss()
                }
            )
        }
        .frame(width: 440)
    }

    private func memberRow(_ project: Project) -> some View {
        let isSelected = selectedIDs.contains(project.id)
        let subtitle = [
            project.archiveNumber.trimmedNonEmpty ?? project.ledgerArchiveNumber.trimmedNonEmpty,
            project.effectiveCaseNumber,
        ].compactMap { $0 }.joined(separator: " · ")

        return Button {
            if isSelected {
                selectedIDs.remove(project.id)
            } else {
                selectedIDs.insert(project.id)
            }
        } label: {
            HStack(spacing: NetlasTheme.Space.s8) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isSelected ? Color.accentColor : NetlasTheme.Text.tertiary)

                NetlasCaseMonogramBadge(
                    name: project.name,
                    color: project.displayColor
                )

                VStack(alignment: .leading, spacing: NetlasTheme.Space.s2) {
                    HStack(spacing: NetlasTheme.Space.s6) {
                        Text(project.name)
                            .font(NetlasTheme.TypeScale.bodyMedium)
                            .foregroundStyle(NetlasTheme.Text.primary)
                            .lineLimit(1)
                        if project.isArchived {
                            NetlasPill(text: "已归档", style: .subtle, size: .compact)
                        }
                    }
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(NetlasTheme.TypeScale.captionRegular)
                            .netlasNumeric()
                            .foregroundStyle(NetlasTheme.Text.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, NetlasTheme.Space.s8)
            .padding(.vertical, NetlasTheme.Space.s6)
            .background(
                isSelected ? Color.accentColor.opacity(0.10) : NetlasTheme.Surface.surface,
                in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                    .strokeBorder(
                        isSelected ? NetlasTheme.Stroke.accent(Color.accentColor) : NetlasTheme.Stroke.subtle,
                        lineWidth: 0.75
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
