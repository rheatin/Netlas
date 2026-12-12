import AppKit
import SwiftUI

/// 侧栏：Case-First 导航器（工作台 + 在办案件 + 已归档案件 + 新建案件入口）。
/// 侧栏只管理「视图与案件聚焦」，具体节点统一由右侧画布承载，避免与时间轴/列表重复渲染。
struct SidebarView: View {
    @Bindable var store: AppStore
    @Binding var currentView: AppView
    @Environment(\.showOnboardingTour) private var showOnboardingTour

    @State private var lastNonInboxView: AppView = .network
    @FocusState private var isSearchFocused: Bool
    @State private var showNewProjectSheet = false
    @State private var pendingDeleteProject: Project?
    @State private var isMultiSelectMode = false
    @State private var showSaveGroupAlert = false
    @State private var newGroupName = ""

    var body: some View {
        let now = Date.minuteQuantizedNow
        let activeCases = store.data.projects.filter { !$0.isArchived }
        let archivedCases = store.data.projects.filter(\.isArchived)
        let statsByProject = projectNodeStatsByID(now: now)
        let focusedGroup = store.activeCaseGroup

        let availableUnits = unitItems(from: activeCases)
        let availableBusinessProjects = store.availableBusinessProjects(in: activeCases)
        let availableStages = store.availableCaseStages()
        let unassignedActiveCount = activeCases.filter {
            projectUnitKey($0) == SidebarCaseFilter.unassignedUnitKey
        }.count
        let visibleActiveCases: [Project] = {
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
        let visibleArchivedCases: [Project] = {
            if let focusedGroup {
                let archivedByID = Dictionary(uniqueKeysWithValues: archivedCases.map { ($0.id, $0) })
                return focusedGroup.projectIDs.compactMap { archivedByID[$0] }.filter {
                    store.projectMatchesCaseFilter($0, applyingSelection: false)
                }
            }
            return archivedCases.filter {
                store.projectMatchesCaseFilter($0, applyingSelection: false)
            }
        }()
        let urgentCount = store.urgentBadgeCount(now: now)
        let hasOverdue = !store.overdueNodes(now: now).isEmpty

        List {
            Section {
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
                .listRowInsets(EdgeInsets(top: 1.5, leading: 6, bottom: 1.5, trailing: 6))
                .listRowSeparator(.hidden)
                .onboardingTourAnchor(.reminders)

                SidebarNavRow(
                    icon: "square.stack.3d.up.fill",
                    iconColor: .accentColor,
                    title: store.vocabulary.allProjectsTitle,
                    badgeText: "\(activeCases.count)",
                    badgeColor: .secondary,
                    badgeEmphasis: false,
                    isSelected: currentView != .inbox
                        && currentView != .persons
                        && store.focusedProjectID == nil
                        && store.focusedCaseGroupID == nil,
                    action: {
                        store.clearCaseFocus()
                        isMultiSelectMode = false
                        if currentView == .inbox || currentView == .persons {
                            currentView = lastNonInboxView
                        }
                    }
                )
                .listRowInsets(EdgeInsets(top: 1.5, leading: 6, bottom: 1.5, trailing: 6))
                .listRowSeparator(.hidden)

                ForEach(store.data.savedCaseGroups) { group in
                    SidebarNavRow(
                        icon: "folder.fill",
                        iconColor: .accentColor,
                        title: group.name,
                        badgeText: "\(savedGroupValidCount(group))",
                        badgeColor: .secondary,
                        badgeEmphasis: false,
                        isSelected: isSavedGroupSelected(group),
                        action: {
                            store.applyCaseGroup(group.id)
                            isMultiSelectMode = false
                            if currentView == .inbox || currentView == .persons {
                                currentView = lastNonInboxView
                            }
                        }
                    )
                    .contextMenu {
                        Button("删除案件集", role: .destructive) {
                            store.deleteCaseGroup(group.id)
                            isMultiSelectMode = false
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 1.5, leading: 6, bottom: 1.5, trailing: 6))
                    .listRowSeparator(.hidden)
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
                .listRowInsets(EdgeInsets(top: 1.5, leading: 6, bottom: 1.5, trailing: 6))
                .listRowSeparator(.hidden)
            } header: {
                sectionCaption("工作台")
            }

            Section {
                if visibleActiveCases.isEmpty {
                    Text(!store.caseFilter.isActive
                         ? "暂无\(store.vocabulary.activeProjectsTitle)"
                         : "未找到匹配的\(store.vocabulary.projectNoun)")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .listRowInsets(EdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 6))
                        .listRowSeparator(.hidden)
                } else {
                    ForEach(visibleActiveCases) { project in
                        activeCaseRow(for: project, statsByProject: statsByProject)
                    }
                }
            } header: {
                activeSectionHeader(
                    activeCount: focusedGroup == nil ? activeCases.count : visibleActiveCases.count
                )
            }

            if !archivedCases.isEmpty && (store.caseFilter.isActive || !visibleArchivedCases.isEmpty) {
                Section {
                    DisclosureGroup(
                        "\(store.vocabulary.archivedProjectsTitle) (\(focusedGroup == nil ? archivedCases.count : visibleArchivedCases.count))",
                        isExpanded: store.caseFilter.hasFilterCriteria
                            ? Binding.constant(true)
                            : $store.showArchivedProjects
                    ) {
                        ForEach(visibleArchivedCases) { project in
                            SidebarArchivedCaseRow(
                                project: project,
                                partyText: caseRowSubtitle(for: project),
                                isSelected: store.focusedProjectID == project.id,
                                projectNoun: store.vocabulary.projectNoun,
                                onSelect: {
                                    store.focusSingleCase(project.id)
                                    isMultiSelectMode = false
                                    if currentView == .inbox || currentView == .persons {
                                        currentView = lastNonInboxView
                                    }
                                },
                                onFocusGraph: {
                                    store.focusInRelationGraph(.project(project.id))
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
                            .listRowInsets(EdgeInsets(top: 1.5, leading: 2, bottom: 1.5, trailing: 2))
                            .listRowSeparator(.hidden)
                        }
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .listRowInsets(EdgeInsets(top: 2, leading: 8, bottom: 2, trailing: 8))
                    .listRowSeparator(.hidden)
                }
            }
        }
        .listStyle(.sidebar)
        .scrollEdgeEffectStyle(.none, for: .top)
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    searchBar
                    if !store.data.projects.isEmpty {
                        filterControlsBar(
                            availableUnits: availableUnits,
                            unassignedCount: unassignedActiveCount,
                            availableBusinessProjects: availableBusinessProjects,
                            availableStages: availableStages
                        )
                    }
                }
                .onboardingTourAnchor(.sidebarFilters)
                if let focusedGroup {
                    groupScopeBar(focusedGroup)
                }
                if store.caseFilter.isActive || isMultiSelectMode {
                    activeFilterSyncBar(activeCount: store.scopedProjects.count)
                }
                if !store.caseFilter.selectedProjectIDs.isEmpty {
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
            .background(.bar)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Color(nsColor: .separatorColor).opacity(0.55))
                    .frame(height: 1)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            bottomBar
        }
        .onAppear {
            if AppView.workspaceViews.contains(currentView) {
                lastNonInboxView = currentView
            }
        }
        .onChange(of: currentView) { _, newValue in
            if newValue == .persons {
                store.clearCaseFocus()
                isMultiSelectMode = false
            }
            if AppView.workspaceViews.contains(newValue) {
                lastNonInboxView = newValue
            }
        }
        .sheet(isPresented: $showNewProjectSheet) {
            ProjectEditorSheet(store: store)
        }
        .alert("保存为案件集", isPresented: $showSaveGroupAlert) {
            TextField("分组名称", text: $newGroupName)
            Button("取消", role: .cancel) {
                newGroupName = ""
            }
            Button("保存") {
                _ = store.saveCaseSelectionGroup(name: newGroupName)
                newGroupName = ""
            }
        } message: {
            Text(
                "将当前 \(store.caseFilter.selectedProjectIDs.count) 个案件"
                    + "保存到「全部」下方的案件集。"
            )
        }
        .confirmationDialog(
            "删除\(store.vocabulary.projectNoun)「\(pendingDeleteProject?.name ?? "")」？",
            isPresented: deleteProjectDialogBinding,
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let project = pendingDeleteProject {
                    store.deleteProject(project.id)
                }
                pendingDeleteProject = nil
            }
            Button("取消", role: .cancel) {
                pendingDeleteProject = nil
            }
        } message: {
            Text("将同时删除该\(store.vocabulary.projectNoun)下所有节点与关联，可使用 ⌘Z 撤销。")
        }
    }

    // MARK: - Search & Bottom Chrome

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)

            TextField(
                "筛选\(store.vocabulary.projectNoun)、\(store.vocabulary.codeLabel)、项目、档案号或单位…",
                text: $store.caseFilter.searchText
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

            if !store.caseFilter.searchText.isEmpty {
                Button {
                    store.caseFilter.searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("清空筛选")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.65), in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    private func filterControlsBar(
        availableUnits: [SidebarUnitItem],
        unassignedCount: Int,
        availableBusinessProjects: [(name: String, count: Int)],
        availableStages: [(stage: String, count: Int)]
    ) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                if !availableUnits.isEmpty || unassignedCount > 0 {
                    CapsuleMenuButton(
                        title: unitFilterLabel,
                        isActive: store.caseFilter.unit != nil,
                        maxTextWidth: 74,
                        horizontalPadding: 7,
                        popoverMinWidth: 184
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
                    .help("按登记单位筛选")
                }

                if !availableBusinessProjects.isEmpty {
                    CapsuleMenuButton(
                        title: store.caseFilter.businessProject ?? "项目",
                        isActive: store.caseFilter.businessProject != nil,
                        maxTextWidth: 74,
                        horizontalPadding: 7,
                        popoverMinWidth: 204
                    ) { dismiss in
                        CapsuleMenuOptionRow(
                            title: "全部项目",
                            isSelected: store.caseFilter.businessProject == nil
                        ) {
                            store.caseFilter.businessProject = nil
                            dismiss()
                        }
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
                    .help("按涉案工程 / 业务项目筛选")
                }

                if !availableStages.isEmpty {
                    CapsuleMenuButton(
                        title: store.caseFilter.stage ?? "阶段",
                        isActive: store.caseFilter.stage != nil,
                        maxTextWidth: 74,
                        horizontalPadding: 7,
                        popoverMinWidth: 172
                    ) { dismiss in
                        CapsuleMenuOptionRow(
                            title: "全部阶段",
                            isSelected: store.caseFilter.stage == nil
                        ) {
                            store.caseFilter.stage = nil
                            dismiss()
                        }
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
                    .help("按案件阶段筛选")
                }

                CapsuleFilterToggle(
                    title: "仅待办",
                    isActive: store.caseFilter.onlyWithActionableNodes,
                    horizontalPadding: 7
                ) {
                    store.caseFilter.onlyWithActionableNodes.toggle()
                }
                .help("仅显示有未完成节点的案件")
            }
            .padding(.horizontal, 10)
        }
        .padding(.bottom, 7)
    }

    private func activeFilterSyncBar(activeCount: Int) -> some View {
        let selectedCount = store.caseFilter.selectedProjectIDs.count
        return HStack(spacing: 6) {
            Image(systemName: selectedCount > 0
                ? "checkmark.square.fill"
                : (isMultiSelectMode ? "checkmark.circle.fill" : "arrow.right.circle.fill"))
                .font(.system(size: 10.5))
                .foregroundStyle(Color.accentColor)

            Text(selectedCount > 0
                ? "已选 \(selectedCount) 案"
                : (isMultiSelectMode
                    ? "点选加入多选"
                    : "已同步 \(activeCount) 件"))
                .font(.system(size: 10.5, weight: .medium))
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
                .buttonStyle(.plain)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .fixedSize()
                .help("取消多选案件，保留其他筛选条件")
            } else if isMultiSelectMode {
                Button("完成") {
                    isMultiSelectMode = false
                }
                .buttonStyle(.plain)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .fixedSize()
                .help("退出多选模式")
            }

            if store.caseFilter.isActive {
                Button("清除") {
                    store.resetCaseFilter()
                    isMultiSelectMode = false
                }
                .buttonStyle(.plain)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .fixedSize()
                .help("清除侧栏筛选并恢复全部在办案件")
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }

    private func groupScopeBar(_ group: SavedCaseGroup) -> some View {
        let focusedCaseName = store.focusedProjectID
            .flatMap { store.project(with: $0)?.name }
        let scopeText = focusedCaseName.map {
            "案件集：\(group.name) · \(savedGroupValidCount(group)) 案 · 查看「\($0)」"
        } ?? "案件集：\(group.name) · \(savedGroupValidCount(group)) 案"
        return HStack(spacing: 5) {
            Image(systemName: "folder.fill")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Color.accentColor)

            Text(scopeText)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer(minLength: 4)

            Button("退出") {
                store.clearCaseFocus()
                isMultiSelectMode = false
            }
            .buttonStyle(.plain)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(Color.accentColor)
            .help("退出案件集，回到全部在办案件")
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 6)
    }

    private var saveCaseGroupButton: some View {
        Button {
            newGroupName = ""
            showSaveGroupAlert = true
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 10.5, weight: .semibold))
                Text("保存为案件集…")
                    .font(.system(size: 10.5, weight: .medium))
                Spacer(minLength: 0)
            }
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(
                cornerRadius: 8,
                style: .continuous
            ))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
        .help("将当前多选案件保存为命名案件集")
        .onboardingTourAnchor(.caseSets)
    }

    private func savedGroupIndicator(_ group: SavedCaseGroup) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 10.5, weight: .semibold))
            Text("已保存为「\(group.name)」")
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(
            cornerRadius: 8,
            style: .continuous
        ))
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
    }

    private var matchingSavedGroup: SavedCaseGroup? {
        let selected = store.caseFilter.selectedProjectIDs
        guard !selected.isEmpty else { return nil }
        return store.data.savedCaseGroups.first { Set($0.projectIDs) == selected }
    }

    private var bottomBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 7) {
                CapsuleMenuButton(
                    title: "台账",
                    leadingSystemImage: "tablecells",
                    arrowEdge: .top,
                    popoverMinWidth: 276,
                    popoverMaxWidth: 320
                ) { dismiss in
                    CapsuleMenuOptionRow(
                        title: "导出标准台账 · 汇报精简版 (.xlsx)…",
                        systemImage: "doc.text",
                        isDisabled: store.scopedProjects.isEmpty && store.activeProjects.isEmpty
                    ) {
                        dismiss()
                        let targets = store.scopedProjects.isEmpty ? store.activeProjects : store.scopedProjects
                        _ = store.exportStandardLedgerToPanel(preset: .executiveSummary, projects: targets)
                    }

                    CapsuleMenuOptionRow(
                        title: "导出标准台账 · 当前范围全量版 (4表)…",
                        systemImage: "tablecells",
                        isDisabled: store.scopedProjects.isEmpty
                    ) {
                        dismiss()
                        _ = store.exportStandardLedgerToPanel(preset: .fullArchive, projects: store.scopedProjects)
                    }

                    CapsuleMenuOptionRow(
                        title: "导出标准台账 · 全库归档版 (含已结案)…",
                        systemImage: "archivebox",
                        isDisabled: store.data.projects.isEmpty
                    ) {
                        dismiss()
                        _ = store.exportStandardLedgerToPanel(preset: .fullArchive, projects: store.data.projects)
                    }

                    Divider().padding(.vertical, 2)

                    CapsuleMenuOptionRow(
                        title: "从旧版手工台账迁移导入 (.xlsx)…",
                        systemImage: "square.and.arrow.down"
                    ) {
                        dismiss()
                        store.beginLedgerImportFromPanel()
                    }
                }
                .help("导出标准案件台账或从旧版手工台账迁移导入 (.xlsx)")
                .onboardingTourAnchor(.ledger)

                CapsuleFilterToggle(
                    title: store.vocabulary.newProjectTitle,
                    leadingSystemImage: "plus",
                    isActive: false
                ) {
                    showNewProjectSheet = true
                }
                .help("新建\(store.vocabulary.projectNoun)（⌘⇧N）")

                Spacer(minLength: 4)

                SidebarBottomIconButton(
                    systemImage: "gearshape",
                    help: "行业模板、备份与更新设置（⌘,）"
                ) {
                    store.workspaceSettingsTab = 0
                    store.showWorkspaceSettings = true
                }
                .onboardingTourAnchor(.settings)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .background(.bar)
    }

    // MARK: - Section Caption

    private func sectionCaption(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.secondary)
            .textCase(nil)
            .padding(.leading, 4)
            .padding(.top, 4)
    }

    private func activeSectionHeader(activeCount: Int) -> some View {
        let selectionCount = store.caseFilter.selectedProjectIDs.count
        let isSelectionActive = isMultiSelectMode || selectionCount > 0
        return HStack(alignment: .center, spacing: 5) {
            sectionCaption("\(store.vocabulary.activeProjectsTitle) (\(activeCount))")
            Spacer(minLength: 4)
            Button {
                if isMultiSelectMode {
                    isMultiSelectMode = false
                } else {
                    isMultiSelectMode = true
                    store.seedFocusedCaseIntoSelection()
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: isSelectionActive
                        ? "checkmark.circle.fill"
                        : "checkmark.circle")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text(
                        isMultiSelectMode
                            ? "完成"
                            : (selectionCount > 0 ? "多选 (\(selectionCount))" : "多选")
                    )
                        .font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(isSelectionActive ? Color.accentColor : Color.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    isSelectionActive
                        ? Color.accentColor.opacity(0.12)
                        : Color.primary.opacity(0.05),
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
        .padding(.trailing, 8)
        .onboardingTourAnchor(.multiSelect)
    }

    private var unitFilterLabel: String {
        guard let unit = store.caseFilter.unit else { return "单位" }
        return unit == SidebarCaseFilter.unassignedUnitKey ? "未填单位" : unit
    }

    private func caseRowSubtitle(for project: Project) -> String? {
        let primary = project.effectiveCaseNumber
            ?? project.businessProject.trimmedNonEmpty
            ?? project.effectiveCourt
        if let archive = project.archiveNumber.trimmedNonEmpty {
            if let primary {
                return "\(archive) · \(primary)"
            }
            return archive
        }
        return primary
    }

    private func activeCaseRow(
        for project: Project,
        statsByProject: [UUID: SidebarProjectStats]
    ) -> some View {
        let stats = statsByProject[project.id] ?? SidebarProjectStats()
        return SidebarActiveCaseRow(
            project: project,
            partyText: caseRowSubtitle(for: project),
            nodeCount: stats.total,
            doneCount: stats.done,
            overdueCount: stats.overdue,
            isSelected: store.focusedProjectID == project.id,
            isMultiSelected: store.caseFilter.selectedProjectIDs.contains(project.id),
            isMultiSelectMode: isMultiSelectMode,
            projectNoun: store.vocabulary.projectNoun,
            onSelect: {
                store.focusSingleCase(project.id)
                isMultiSelectMode = false
                if currentView == .inbox || currentView == .persons {
                    currentView = lastNonInboxView
                }
            },
            onToggleSelection: {
                store.toggleCaseSelection(project.id)
            },
            onCreateNode: {
                _ = store.addNode(projectID: project.id)
            },
            onEdit: {
                store.editingProjectID = project.id
            },
            onFocusGraph: {
                store.focusInRelationGraph(.project(project.id))
            },
            onToggleArchive: {
                store.toggleArchiveProject(project.id)
            },
            onDelete: {
                pendingDeleteProject = project
            }
        )
        .listRowInsets(EdgeInsets(top: 2.5, leading: 6, bottom: 2.5, trailing: 6))
        .listRowSeparator(.hidden)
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
        store.focusedCaseGroupID == group.id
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
}

private struct SidebarUnitItem: Identifiable {
    let unit: String
    let count: Int
    var id: String { unit }
}

private struct SidebarBottomIconButton: View {
    let systemImage: String
    let help: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(isHovered ? .primary : .secondary)
                .frame(width: 24, height: 24)
                .background(
                    Circle().fill(Color.primary.opacity(isHovered ? 0.09 : 0.055))
                )
                .overlay {
                    Circle().strokeBorder(
                        Color.primary.opacity(isHovered ? 0.18 : 0.11),
                        lineWidth: 1
                    )
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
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
                        .strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 1)
                }
        } else if isHovered {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.primary.opacity(0.05))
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
        HStack(spacing: 9) {
            Image(systemName: icon)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(iconColor)
                .frame(width: 20, alignment: .center)

            Text(title)
                .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)

            Spacer(minLength: 4)

            if let badgeText {
                if badgeEmphasis {
                    Text(badgeText)
                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 1.5)
                        .background(badgeColor, in: Capsule())
                } else {
                    Text(badgeText)
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(badgeColor)
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background {
            SidebarRowSelectionBackground(
                isSelected: isSelected,
                isHovered: isHovered,
                cornerRadius: 8
            )
        }
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture(perform: action)
        .onHover { isHovered = $0 }
    }
}

/// 自持有 hover 状态的在办案件行；统计由父视图一次遍历后注入。
private struct SidebarActiveCaseRow: View {
    let project: Project
    let partyText: String?
    let nodeCount: Int
    let doneCount: Int
    let overdueCount: Int
    let isSelected: Bool
    let isMultiSelected: Bool
    let isMultiSelectMode: Bool
    let projectNoun: String
    let onSelect: () -> Void
    let onToggleSelection: () -> Void
    let onCreateNode: () -> Void
    let onEdit: () -> Void
    let onFocusGraph: () -> Void
    let onToggleArchive: () -> Void
    let onDelete: () -> Void

    @State private var isHovered = false

    private var ratio: CGFloat {
        nodeCount > 0 ? CGFloat(doneCount) / CGFloat(nodeCount) : 0
    }

    private var partyBadgeColor: Color {
        switch project.effectivePartySide {
        case .ours: return project.displayColor
        case .opposing: return .red
        case .other, nil: return .secondary
        }
    }

    private var rowHelpText: String {
        var meta: [String] = []
        if let archive = project.archiveNumber.trimmedNonEmpty {
            meta.append("档案号：\(archive)")
        }
        if let bp = project.businessProject.trimmedNonEmpty {
            meta.append("项目：\(bp)")
        }
        if let stage = project.effectiveStageLabel {
            meta.append("阶段：\(stage)")
        }
        let actionHint = isMultiSelectMode
            ? "单击加入或移出多选聚焦"
            : "单击聚焦此案；开启多选后单击即可加选，按住 Command 也可多选"
        return meta.isEmpty ? actionHint : (meta.joined(separator: " · ") + "\n" + actionHint)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(project.displayColor.opacity(0.16))
                    .frame(width: 28, height: 28)

                Image(systemName: "briefcase.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(project.displayColor)
            }
            .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .center, spacing: 4) {
                    Text(project.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if isMultiSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .fixedSize()
                            .help("已加入多选聚焦")
                    }

                    Spacer(minLength: 0)
                }
                .overlay(alignment: .trailing) {
                    if isHovered {
                        HStack(spacing: 3) {
                            Button(action: onCreateNode) {
                                Image(systemName: "plus")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .frame(width: 20, height: 18)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .help("在「\(project.name)」新建节点")

                            Button(action: onEdit) {
                                Image(systemName: "ellipsis.circle")
                                    .font(.system(size: 11.5))
                                    .frame(width: 20, height: 18)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .help("编辑案件信息")
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 3)
                        .padding(.vertical, 1)
                        .background(.regularMaterial, in: Capsule())
                        .overlay {
                            Capsule()
                                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
                        }
                    }
                }

                if let partyText {
                    Text(partyText)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                HStack(spacing: 5) {
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.09))
                            .frame(width: 28, height: 4)
                        if ratio > 0 {
                            Capsule()
                                .fill(project.displayColor)
                                .frame(width: max(4, 28 * ratio), height: 4)
                        }
                    }

                    Text("\(doneCount)/\(nodeCount)")
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(3)

                    if overdueCount > 0 {
                        Text("逾\(overdueCount)")
                            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.red)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.red.opacity(0.14), in: Capsule())
                            .fixedSize(horizontal: true, vertical: false)
                            .layoutPriority(2)
                            .help("\(overdueCount) 个节点已逾期")
                    }

                    if project.caseStatus == .monitoring {
                        Text("履行中")
                            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(.teal)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.teal.opacity(0.14), in: Capsule())
                            .fixedSize(horizontal: true, vertical: false)
                            .layoutPriority(1.5)
                            .help("案件处于履行监控中（调解/和解分期或执行跟进）")
                    }

                    if let role = project.effectivePartyRole {
                        Text(role.label)
                            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(partyBadgeColor)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .minimumScaleFactor(0.85)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(partyBadgeColor.opacity(0.14), in: Capsule())
                            .layoutPriority(0)
                            .help(
                                project.effectivePartySide.map {
                                    "当事人归属：\($0.label)"
                                } ?? "当事人诉讼地位"
                            )
                    }

                    Spacer(minLength: 0)
                }
                .padding(.top, 1)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background {
            SidebarRowSelectionBackground(
                isSelected: isSelected || isMultiSelected,
                isHovered: isHovered,
                cornerRadius: 10
            )
        }
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture {
            if isMultiSelectMode || NSEvent.modifierFlags.contains(.command) {
                onToggleSelection()
            } else {
                onSelect()
            }
        }
        .onHover { isHovered = $0 }
        .help(rowHelpText)
        .contextMenu {
            Button(
                isMultiSelected ? "移出多选聚焦" : "加入多选聚焦",
                action: onToggleSelection
            )
            Divider()
            Button("在关系图谱中查看", action: onFocusGraph)
            Button("新建节点", action: onCreateNode)
            Button("编辑\(projectNoun)信息", action: onEdit)
            Button("归档\(projectNoun)", action: onToggleArchive)
            Divider()
            Button("删除\(projectNoun)", role: .destructive, action: onDelete)
        }
    }
}

/// 自持有 hover 状态的归档案件行。
private struct SidebarArchivedCaseRow: View {
    let project: Project
    let partyText: String?
    let isSelected: Bool
    let projectNoun: String
    let onSelect: () -> Void
    let onFocusGraph: () -> Void
    let onToggleArchive: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(project.displayColor.opacity(0.12))
                    .frame(width: 22, height: 22)

                Image(systemName: "briefcase.fill")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(project.displayColor.opacity(0.65))
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(project.name)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)

                if let partyText {
                    Text(partyText)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background {
            SidebarRowSelectionBackground(
                isSelected: isSelected,
                isHovered: isHovered,
                cornerRadius: 8
            )
        }
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture(perform: onSelect)
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("在关系图谱中查看", action: onFocusGraph)
            Button("取消归档", action: onToggleArchive)
            Button("编辑\(projectNoun)信息", action: onEdit)
            Divider()
            Button("删除\(projectNoun)", role: .destructive, action: onDelete)
        }
    }
}
