import AppKit
import SwiftUI

/// 侧栏：Case-First 导航器（工作台 + 在办案件 + 已归档案件 + 新建案件入口）。
/// 侧栏只管理「视图与案件聚焦」，具体节点统一由右侧画布承载，避免与时间轴/列表重复渲染。
struct SidebarView: View {
    @Bindable var store: AppStore
    @Binding var currentView: AppView

    @State private var lastNonInboxView: AppView = .network
    @State private var searchText = ""
    @FocusState private var isSearchFocused: Bool
    @State private var showNewProjectSheet = false
    @State private var pendingDeleteProject: Project?
    @State private var selectedUnitFilter: String? = nil
    @State private var groupByUnit = true
    @State private var expandedUnits: Set<String> = []
    @State private var collapsedUnits: Set<String> = []

    private static let unassignedUnitKey = "其他 / 未填单位"

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        let now = minuteQuantizedNow()
        let activeCases = store.data.projects.filter { !$0.isArchived }
        let archivedCases = store.data.projects.filter(\.isArchived)
        let statsByProject = projectNodeStatsByID(now: now)

        let availableUnits = unitItems(from: activeCases)
        let unassignedActiveCount = activeCases.filter {
            projectUnitKey($0) == Self.unassignedUnitKey
        }.count
        let visibleActiveCases = filteredProjects(from: activeCases)
            .filter(projectMatchesSelectedUnit)
        let visibleArchivedCases = filteredProjects(from: archivedCases)
            .filter(projectMatchesSelectedUnit)
        let visibleUnitGroups = unitGroups(from: visibleActiveCases)
        let shouldGroupActive = groupByUnit
            && selectedUnitFilter == nil
            && availableUnits.count >= 2
            && activeCases.count >= 12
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
                        store.focusedProjectID = nil
                        currentView = .inbox
                    }
                )
                .listRowInsets(EdgeInsets(top: 1.5, leading: 6, bottom: 1.5, trailing: 6))
                .listRowSeparator(.hidden)

                SidebarNavRow(
                    icon: "square.stack.3d.up.fill",
                    iconColor: .accentColor,
                    title: store.vocabulary.allProjectsTitle,
                    badgeText: "\(activeCases.count)",
                    badgeColor: .secondary,
                    badgeEmphasis: false,
                    isSelected: currentView != .inbox
                        && currentView != .persons
                        && store.focusedProjectID == nil,
                    action: {
                        store.focusedProjectID = nil
                        if currentView == .inbox || currentView == .persons {
                            currentView = lastNonInboxView
                        }
                    }
                )
                .listRowInsets(EdgeInsets(top: 1.5, leading: 6, bottom: 1.5, trailing: 6))
                .listRowSeparator(.hidden)

                SidebarNavRow(
                    icon: "person.2.fill",
                    iconColor: .secondary,
                    title: "人员库",
                    badgeText: store.data.persons.isEmpty ? nil : "\(store.data.persons.count)",
                    badgeColor: .secondary,
                    badgeEmphasis: false,
                    isSelected: currentView == .persons && store.focusedProjectID == nil,
                    action: {
                        store.focusedProjectID = nil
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
                    Text(trimmedQuery.isEmpty
                         ? "暂无\(store.vocabulary.activeProjectsTitle)"
                         : "未找到匹配的\(store.vocabulary.projectNoun)")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .listRowInsets(EdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 6))
                        .listRowSeparator(.hidden)
                } else if shouldGroupActive {
                    ForEach(visibleUnitGroups) { group in
                        DisclosureGroup(
                            isExpanded: unitExpansionBinding(
                                for: group.unit,
                                defaultExpanded: visibleActiveCases.count <= 24
                            )
                        ) {
                            ForEach(group.projects) { project in
                                activeCaseRow(for: project, statsByProject: statsByProject)
                            }
                        } label: {
                            Text("\(group.unit) (\(group.projects.count))")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .listRowInsets(EdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 6))
                        .listRowSeparator(.hidden)
                    }
                } else {
                    ForEach(visibleActiveCases) { project in
                        activeCaseRow(for: project, statsByProject: statsByProject)
                    }
                }
            } header: {
                activeSectionHeader(
                    activeCount: activeCases.count,
                    availableUnits: availableUnits,
                    unassignedCount: unassignedActiveCount
                )
            }

            if !archivedCases.isEmpty && (trimmedQuery.isEmpty || !visibleArchivedCases.isEmpty) {
                Section {
                    DisclosureGroup(
                        "\(store.vocabulary.archivedProjectsTitle) (\(archivedCases.count))",
                        isExpanded: trimmedQuery.isEmpty
                            ? $store.showArchivedProjects
                            : Binding.constant(true)
                    ) {
                        ForEach(visibleArchivedCases) { project in
                            SidebarArchivedCaseRow(
                                project: project,
                                partyText: nonEmpty(project.caseNumber) ?? nonEmpty(project.court),
                                isSelected: store.focusedProjectID == project.id,
                                projectNoun: store.vocabulary.projectNoun,
                                onSelect: {
                                    store.focusedProjectID = project.id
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
        .safeAreaInset(edge: .top, spacing: 0) {
            searchBar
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
            if AppView.workspaceViews.contains(newValue) {
                lastNonInboxView = newValue
            }
        }
        .sheet(isPresented: $showNewProjectSheet) {
            ProjectEditorSheet(store: store)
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
                "筛选\(store.vocabulary.projectNoun)、\(store.vocabulary.codeLabel)、档案号或单位…",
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
                .help("清空筛选")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.65), in: Capsule())
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    private var bottomBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                Button {
                    showNewProjectSheet = true
                } label: {
                    Label(store.vocabulary.newProjectTitle, systemImage: "plus")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())

                Menu {
                    Button {
                        store.beginLedgerImportFromPanel()
                    } label: {
                        Label("导入案件台账 (.xlsx)…", systemImage: "square.and.arrow.down")
                    }
                    Divider()
                    Button {
                        _ = store.exportCaseLedgerToPanel()
                    } label: {
                        Label("导出全量案件台账 (.xlsx)…", systemImage: "square.and.arrow.up")
                    }
                    .disabled(store.data.projects.isEmpty)
                    Button {
                        _ = store.exportCaseLedgerToPanel(projects: store.activeProjects)
                    } label: {
                        Label("仅导出在办案件台账 (.xlsx)…", systemImage: "briefcase")
                    }
                    .disabled(store.activeProjects.isEmpty)
                } label: {
                    Label("台账", systemImage: "tablecells")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .menuStyle(.borderlessButton)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .fixedSize()
                .help("导入或导出案件台账 (.xlsx)")

                Spacer()

                Button {
                    store.workspaceSettingsTab = 0
                    store.showWorkspaceSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 13, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("行业模板、备份与更新设置（⌘,）")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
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

    private func activeSectionHeader(
        activeCount: Int,
        availableUnits: [SidebarUnitItem],
        unassignedCount: Int
    ) -> some View {
        HStack(alignment: .center, spacing: 5) {
            sectionCaption("\(store.vocabulary.activeProjectsTitle) (\(activeCount))")
            Spacer(minLength: 4)
            if availableUnits.count >= 2 {
                unitFilterMenu(availableUnits, unassignedCount: unassignedCount)
                Button {
                    groupByUnit.toggle()
                } label: {
                    Image(systemName: groupByUnit ? "folder" : "list.bullet")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help(groupByUnit ? "按登记单位分组显示" : "平铺显示全部案件")
            }
        }
        .padding(.trailing, 8)
    }

    private func unitFilterMenu(
        _ units: [SidebarUnitItem],
        unassignedCount: Int
    ) -> some View {
        Menu {
            Button("全部单位") { selectedUnitFilter = nil }
            Divider()
            ForEach(units) { item in
                Button("\(item.unit) (\(item.count))") {
                    selectedUnitFilter = item.unit
                }
            }
            if unassignedCount > 0 {
                Divider()
                Button("未填单位 (\(unassignedCount))") {
                    selectedUnitFilter = Self.unassignedUnitKey
                }
            }
        } label: {
            HStack(spacing: 2) {
                Text(unitFilterLabel)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .medium))
            }
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private var unitFilterLabel: String {
        guard let selectedUnitFilter else { return "全部分公司" }
        return selectedUnitFilter == Self.unassignedUnitKey ? "未填单位" : selectedUnitFilter
    }

    private func unitExpansionBinding(for unit: String, defaultExpanded: Bool) -> Binding<Bool> {
        Binding(
            get: {
                if !trimmedQuery.isEmpty { return true }
                if expandedUnits.contains(unit) { return true }
                if collapsedUnits.contains(unit) { return false }
                return defaultExpanded
            },
            set: { isExpanded in
                if isExpanded {
                    collapsedUnits.remove(unit)
                    expandedUnits.insert(unit)
                } else {
                    expandedUnits.remove(unit)
                    collapsedUnits.insert(unit)
                }
            }
        )
    }

    private func activeCaseRow(
        for project: Project,
        statsByProject: [UUID: SidebarProjectStats]
    ) -> some View {
        let stats = statsByProject[project.id] ?? SidebarProjectStats()
        return SidebarActiveCaseRow(
            project: project,
            partyText: nonEmpty(project.caseNumber) ?? nonEmpty(project.court),
            nodeCount: stats.total,
            doneCount: stats.done,
            overdueCount: stats.overdue,
            isSelected: store.focusedProjectID == project.id,
            projectNoun: store.vocabulary.projectNoun,
            onSelect: {
                store.focusedProjectID = project.id
                if currentView == .inbox || currentView == .persons {
                    currentView = lastNonInboxView
                }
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

    private func projectMatchesSelectedUnit(_ project: Project) -> Bool {
        guard let selectedUnitFilter else { return true }
        return projectUnitKey(project) == selectedUnitFilter
    }

    private func projectUnitKey(_ project: Project) -> String {
        let unit = project.ledgerRegistrationUnit?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return unit.isEmpty ? Self.unassignedUnitKey : unit
    }

    private func unitItems(from projects: [Project]) -> [SidebarUnitItem] {
        let grouped = Dictionary(
            grouping: projects.filter { projectUnitKey($0) != Self.unassignedUnitKey },
            by: projectUnitKey
        )
        return grouped.map {
            SidebarUnitItem(unit: $0.key, count: $0.value.count)
        }.sorted(by: unitItemSort)
    }

    private func unitItemSort(_ lhs: SidebarUnitItem, _ rhs: SidebarUnitItem) -> Bool {
        if lhs.unit == Self.unassignedUnitKey { return false }
        if rhs.unit == Self.unassignedUnitKey { return true }
        if lhs.count != rhs.count { return lhs.count > rhs.count }
        return lhs.unit.localizedStandardCompare(rhs.unit) == .orderedAscending
    }

    private func unitGroups(from projects: [Project]) -> [SidebarUnitGroup] {
        let grouped = Dictionary(grouping: projects, by: projectUnitKey)
        return grouped.map {
            SidebarUnitGroup(unit: $0.key, projects: $0.value)
        }.sorted { lhs, rhs in
            if lhs.unit == Self.unassignedUnitKey { return false }
            if rhs.unit == Self.unassignedUnitKey { return true }
            if lhs.projects.count != rhs.projects.count {
                return lhs.projects.count > rhs.projects.count
            }
            return lhs.unit.localizedStandardCompare(rhs.unit) == .orderedAscending
        }
    }

    // MARK: - Workspace Rows

    private func inboxNavRow(urgentCount: Int, hasOverdue: Bool) -> some View {
        let isSelected = currentView == .inbox && store.focusedProjectID == nil
        let isHovered = false
        let bellColor: Color = urgentCount > 0 ? (hasOverdue ? .red : .orange) : .secondary

        return HStack(spacing: 9) {
            Image(systemName: "bell.badge.fill")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(bellColor)
                .frame(width: 20, alignment: .center)

            Text("提醒总览")
                .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)

            Spacer(minLength: 4)

            if urgentCount > 0 {
                Text("\(urgentCount)")
                    .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 1.5)
                    .background(Color.red, in: Capsule())
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background {
            navSelectionBackground(isSelected: isSelected, isHovered: isHovered, cornerRadius: 8)
        }
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture {
            store.focusedProjectID = nil
            currentView = .inbox
        }
        .listRowInsets(EdgeInsets(top: 1.5, leading: 6, bottom: 1.5, trailing: 6))
        .listRowSeparator(.hidden)
    }

    private func personsNavRow(personCount: Int) -> some View {
        let isSelected = currentView == .persons && store.focusedProjectID == nil
        let isHovered = false

        return HStack(spacing: 9) {
            Image(systemName: "person.2.fill")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 20, alignment: .center)

            Text("人员库")
                .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)

            Spacer(minLength: 4)

            if personCount > 0 {
                Text("\(personCount)")
                    .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background {
            navSelectionBackground(isSelected: isSelected, isHovered: isHovered, cornerRadius: 8)
        }
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture {
            store.focusedProjectID = nil
            currentView = .persons
        }
        .listRowInsets(EdgeInsets(top: 1.5, leading: 6, bottom: 1.5, trailing: 6))
        .listRowSeparator(.hidden)
    }

    private func allCasesNavRow(activeCaseCount: Int) -> some View {
        let isSelected = currentView != .inbox && currentView != .persons && store.focusedProjectID == nil
        let isHovered = false

        return HStack(spacing: 9) {
            Image(systemName: "square.stack.3d.up.fill")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 20, alignment: .center)

            Text(store.vocabulary.allProjectsTitle)
                .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)

            Spacer(minLength: 4)

            Text("\(activeCaseCount)")
                .font(.system(size: 11.5, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background {
            navSelectionBackground(isSelected: isSelected, isHovered: isHovered, cornerRadius: 8)
        }
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture {
            store.focusedProjectID = nil
            if currentView == .inbox || currentView == .persons {
                currentView = lastNonInboxView
            }
        }
        .listRowInsets(EdgeInsets(top: 1.5, leading: 6, bottom: 1.5, trailing: 6))
        .listRowSeparator(.hidden)
    }

    // MARK: - Case Rows

    private func activeCaseRow(_ project: Project, now: Date) -> some View {
        let nodes = store.nodes(in: project.id)
        let total = nodes.count
        let done = nodes.filter { $0.status == .done }.count
        let overdueCount = nodes.filter { $0.isOverdue(relativeTo: now) }.count
        let ratio: CGFloat = total > 0 ? CGFloat(done) / CGFloat(total) : 0
        let subtitle = nonEmpty(project.caseNumber) ?? nonEmpty(project.court)
        let isSelected = store.focusedProjectID == project.id
        let isHovered = false

        return HStack(alignment: .top, spacing: 10) {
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

                    Spacer(minLength: 4)

                    HStack(spacing: 5) {
                        Button {
                            _ = store.addNode(projectID: project.id)
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .buttonStyle(.plain)
                        .help("在「\(project.name)」新建节点")

                        Button {
                            store.editingProjectID = project.id
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.system(size: 12))
                        }
                        .buttonStyle(.plain)
                        .help("编辑案件信息")
                    }
                    .foregroundStyle(.secondary)
                    .opacity(isHovered ? 1 : 0)
                    .allowsHitTesting(isHovered)
                }

                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                HStack(spacing: 6) {
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.09))
                            .frame(width: 44, height: 4)
                        if ratio > 0 {
                            Capsule()
                                .fill(project.displayColor)
                                .frame(width: max(4, 44 * ratio), height: 4)
                        }
                    }

                    Text("已完成 \(done)/\(total)")
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    if overdueCount > 0 {
                        Text("逾\(overdueCount)")
                            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.red)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.red.opacity(0.14), in: Capsule())
                            .fixedSize(horizontal: true, vertical: false)
                            .layoutPriority(1)
                            .help("\(overdueCount) 个节点已逾期")
                    }

                    if let role = project.effectivePartyRole {
                        Text(role.label)
                            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(partyBadgeColor(project))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(partyBadgeColor(project).opacity(0.14), in: Capsule())
                            // 地位标签是本行新增信息载体，不许被压缩截断；宽度不足时先截「已完成」文本。
                            .fixedSize(horizontal: true, vertical: false)
                            .layoutPriority(1)
                            .help(project.effectivePartySide.map { "当事人归属：\($0.label)" } ?? "当事人诉讼地位")
                    }
                }
                .padding(.top, 1)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background {
            navSelectionBackground(isSelected: isSelected, isHovered: isHovered, cornerRadius: 10)
        }
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture {
            store.focusedProjectID = project.id
            if currentView == .inbox || currentView == .persons {
                currentView = lastNonInboxView
            }
        }
        .contextMenu {
            Button("在关系图谱中查看") {
                store.focusInRelationGraph(.project(project.id))
            }
            Button("新建节点") {
                _ = store.addNode(projectID: project.id)
            }
            Button("编辑\(store.vocabulary.projectNoun)信息") {
                store.editingProjectID = project.id
            }
            Button("归档\(store.vocabulary.projectNoun)") {
                store.toggleArchiveProject(project.id)
            }
            Divider()
            Button("删除\(store.vocabulary.projectNoun)", role: .destructive) {
                pendingDeleteProject = project
            }
        }
        .listRowInsets(EdgeInsets(top: 2.5, leading: 6, bottom: 2.5, trailing: 6))
        .listRowSeparator(.hidden)
    }

    private func archivedCaseRow(_ project: Project) -> some View {
        let isSelected = store.focusedProjectID == project.id
        let isHovered = false
        let subtitle = nonEmpty(project.caseNumber) ?? nonEmpty(project.court)

        return HStack(spacing: 8) {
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

                if let subtitle {
                    Text(subtitle)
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
            navSelectionBackground(isSelected: isSelected, isHovered: isHovered, cornerRadius: 8)
        }
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture {
            store.focusedProjectID = project.id
            if currentView == .inbox || currentView == .persons {
                currentView = lastNonInboxView
            }
        }
        .contextMenu {
            Button("在关系图谱中查看") {
                store.focusInRelationGraph(.project(project.id))
            }
            Button("取消归档") {
                store.toggleArchiveProject(project.id)
            }
            Button("编辑\(store.vocabulary.projectNoun)信息") {
                store.editingProjectID = project.id
            }
            Divider()
            Button("删除\(store.vocabulary.projectNoun)", role: .destructive) {
                pendingDeleteProject = project
            }
        }
        .listRowInsets(EdgeInsets(top: 1.5, leading: 2, bottom: 1.5, trailing: 2))
        .listRowSeparator(.hidden)
    }

    // MARK: - Selection Chrome

    @ViewBuilder
    private func navSelectionBackground(isSelected: Bool, isHovered: Bool, cornerRadius: CGFloat) -> some View {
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

    // MARK: - Cached Row Stats

    private func minuteQuantizedNow() -> Date {
        Date(timeIntervalSinceReferenceDate: floor(Date().timeIntervalSinceReferenceDate / 60) * 60)
    }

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

    // MARK: - Filtering Helpers

    private func projectMatchesQuery(_ project: Project) -> Bool {
        let q = trimmedQuery
        guard !q.isEmpty else { return true }
        if project.name.localizedCaseInsensitiveContains(q) { return true }
        if let caseNumber = project.caseNumber, caseNumber.localizedCaseInsensitiveContains(q) { return true }
        let personNames = store.personNameMap
        for reference in project.parties {
            if let name = personNames[reference.personId], name.localizedCaseInsensitiveContains(q) { return true }
            if let role = reference.role, role.label.localizedCaseInsensitiveContains(q) { return true }
            if let side = reference.side, side.label.localizedCaseInsensitiveContains(q) { return true }
        }
        if project.parties.isEmpty {
            if let client = project.clientName, client.localizedCaseInsensitiveContains(q) { return true }
            if let role = project.partyRole, role.label.localizedCaseInsensitiveContains(q) { return true }
            if let side = project.partySide, side.label.localizedCaseInsensitiveContains(q) { return true }
        }
        if let court = project.court, court.localizedCaseInsensitiveContains(q) { return true }
        if let archive = project.ledgerArchiveNumber, archive.localizedCaseInsensitiveContains(q) { return true }
        if let unit = project.ledgerRegistrationUnit, unit.localizedCaseInsensitiveContains(q) { return true }
        if let cause = project.ledgerCauseOfAction, cause.localizedCaseInsensitiveContains(q) { return true }
        if let stage = project.ledgerCaseStage, stage.localizedCaseInsensitiveContains(q) { return true }
        if let contact = project.ledgerProjectContact, contact.localizedCaseInsensitiveContains(q) { return true }
        if let lawyer = project.ledgerLawyerContact, lawyer.localizedCaseInsensitiveContains(q) { return true }
        return false
    }

    private func filteredProjects(from projects: [Project]) -> [Project] {
        guard !trimmedQuery.isEmpty else { return projects }
        return projects.filter(projectMatchesQuery)
    }

    /// 当事人地位胶囊的着色：我方跟随案件标识色，对方用红色（与逾期胶囊同语义），其他/未定用中性灰。
    private func partyBadgeColor(_ project: Project) -> Color {
        switch project.effectivePartySide {
        case .ours: return project.displayColor
        case .opposing: return .red
        case .other, nil: return .secondary
        }
    }

    private func nonEmpty(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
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

private struct SidebarUnitGroup: Identifiable {
    let unit: String
    let projects: [Project]
    var id: String { unit }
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
    let projectNoun: String
    let onSelect: () -> Void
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

                    Spacer(minLength: 4)

                    HStack(spacing: 5) {
                        Button(action: onCreateNode) {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .buttonStyle(.plain)
                        .help("在「\(project.name)」新建节点")

                        Button(action: onEdit) {
                            Image(systemName: "ellipsis.circle")
                                .font(.system(size: 12))
                        }
                        .buttonStyle(.plain)
                        .help("编辑案件信息")
                    }
                    .foregroundStyle(.secondary)
                    .opacity(isHovered ? 1 : 0)
                    .allowsHitTesting(isHovered)
                }

                if let partyText {
                    Text(partyText)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                HStack(spacing: 6) {
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.09))
                            .frame(width: 44, height: 4)
                        if ratio > 0 {
                            Capsule()
                                .fill(project.displayColor)
                                .frame(width: max(4, 44 * ratio), height: 4)
                        }
                    }

                    Text("已完成 \(doneCount)/\(nodeCount)")
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    if overdueCount > 0 {
                        Text("逾\(overdueCount)")
                            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.red)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.red.opacity(0.14), in: Capsule())
                            .fixedSize(horizontal: true, vertical: false)
                            .layoutPriority(1)
                            .help("\(overdueCount) 个节点已逾期")
                    }

                    if let role = project.effectivePartyRole {
                        Text(role.label)
                            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(partyBadgeColor)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(partyBadgeColor.opacity(0.14), in: Capsule())
                            .fixedSize(horizontal: true, vertical: false)
                            .layoutPriority(1)
                            .help(
                                project.effectivePartySide.map {
                                    "当事人归属：\($0.label)"
                                } ?? "当事人诉讼地位"
                            )
                    }
                }
                .padding(.top, 1)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background {
            SidebarRowSelectionBackground(
                isSelected: isSelected,
                isHovered: isHovered,
                cornerRadius: 10
            )
        }
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture(perform: onSelect)
        .onHover { isHovered = $0 }
        .contextMenu {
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
