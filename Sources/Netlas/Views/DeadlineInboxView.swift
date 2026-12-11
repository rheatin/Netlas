import SwiftUI

/// 律师晨间风险与期限总览（Flagship Morning Risk Dashboard）。
/// 汇总跨案联动提醒、已逾期事项、近 7 日阶梯提醒、7 日内/30 日内截止节点与等待外部反馈节点。
struct DeadlineInboxView: View {
    enum SectionFilter: String, CaseIterable, Identifiable {
        case all
        case overdue
        case alerts
        case conflicts
        case upcoming7
        case waiting

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: return "全部"
            case .overdue: return "已逾期"
            case .alerts: return "跨案联动"
            case .conflicts: return "冲突预警"
            case .upcoming7: return "7日内死线"
            case .waiting: return "等待外部"
            }
        }
    }

    let store: AppStore
    @Environment(\.colorScheme) private var colorScheme

    @State private var activeFilter: SectionFilter = .all
    /// 风险快照缓存：按数据版本 + 聚焦案件 + 归档开关 + 当前分钟失效。
    /// 点击任意节点只改变选中态，不再重跑逾期/提醒/冲突全表扫描。
    @State private var snapshotMemo = LayoutMemo<InboxSnapshot>()

    private struct InboxSnapshot {
        let alerts: [TriggeredAlert]
        let conflicts: [ScheduleConflict]
        let interestConflicts: [InterestConflict]
        let overdue: [Node]
        let reminders7: [(node: Node, project: Project?, rule: ReminderRule, triggerDate: Date)]
        let upcoming7: [Node]
        let upcoming30: [Node]
        let waiting: [Node]
        let urgentCount: Int
        let activeCaseCount: Int
    }

    var body: some View {
        if store.data.projects.isEmpty {
            EmptyWorkspaceWelcomeView(store: store)
        } else {
            populatedBody
        }
    }

    private var populatedBody: some View {
        let now = minuteQuantizedNow()
        let focusedProject = store.focusedProjectID.flatMap { store.project(with: $0) }
        let focusedGroup = store.activeCaseGroup
        let focusedID = focusedProject?.id

        let snapshot = snapshotMemo.resolve(
            key: inboxSnapshotKey(focusedID: focusedID, now: now)
        ) {
            makeSnapshot(focusedID: focusedID, now: now)
        }
        let alerts = snapshot.alerts
        let conflicts = snapshot.conflicts
        let interestConflicts = snapshot.interestConflicts
        let overdue = snapshot.overdue
        let reminders7 = snapshot.reminders7
        let upcoming7 = snapshot.upcoming7
        let upcoming30 = snapshot.upcoming30
        let waiting = snapshot.waiting
        let urgentCount = snapshot.urgentCount

        let allEmpty = alerts.isEmpty
            && conflicts.isEmpty
            && interestConflicts.isEmpty
            && overdue.isEmpty
            && reminders7.isEmpty
            && upcoming7.isEmpty
            && upcoming30.isEmpty
            && waiting.isEmpty

        let activeCaseCount = snapshot.activeCaseCount

        return ZStack {
            WarmCanvasBackground()
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { store.selectedNodeID = nil }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 12) {
                        headerSection(now: now, activeCaseCount: activeCaseCount, urgentCount: urgentCount)

                        if let focusedProject {
                            focusCaseBanner(focusedProject)
                        } else if let focusedGroup {
                            groupScopeBanner(focusedGroup, activeCaseCount: activeCaseCount)
                        } else if store.caseFilter.isActive {
                            sidebarFilterBanner(activeCaseCount: activeCaseCount)
                        }
                    }

                    kpiStrip(
                        overdueCount: overdue.count,
                        alertsCount: alerts.count,
                        upcoming7Count: upcoming7.count,
                        waitingCount: waiting.count,
                        conflictsCount: conflicts.count,
                        interestConflictsCount: interestConflicts.count
                    )

                    if activeFilter != .all {
                        activeFilterBanner
                    }

                    if allEmpty {
                        ContentUnavailableView {
                            Label("当前无紧急期限风险", systemImage: "checkmark.shield.fill")
                        } description: {
                            Text(
                                focusedProject.map { "「\($0.name)」当前在可控范围内。" }
                                    ?? (focusedGroup != nil
                                        ? "案件集「\(focusedGroup?.name ?? "")」当前没有紧急事项。"
                                        : (store.caseFilter.isActive
                                            ? "当前侧栏筛选下没有紧急事项。"
                                            : "所有\(store.vocabulary.allProjectsTitle)均在可控范围内。"))
                            )
                        } actions: {
                            if focusedGroup != nil {
                                Button("退出案件集") {
                                    store.clearCaseFocus()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            } else if store.caseFilter.isActive && focusedProject == nil {
                                Button("清除侧栏筛选") {
                                    store.resetCaseFilter()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 56)
                    } else {
                        let showAlerts = !alerts.isEmpty && (activeFilter == .all || activeFilter == .alerts)
                        let showConflicts = !conflicts.isEmpty
                            && (activeFilter == .all || activeFilter == .alerts || activeFilter == .conflicts)
                        let showInterestConflicts = !interestConflicts.isEmpty
                            && (activeFilter == .all || activeFilter == .alerts || activeFilter == .conflicts)
                        let showOverdue = !overdue.isEmpty && (activeFilter == .all || activeFilter == .overdue)
                        let showReminders = !reminders7.isEmpty && (activeFilter == .all || activeFilter == .upcoming7)
                        let showUpcoming7 = !upcoming7.isEmpty && (activeFilter == .all || activeFilter == .upcoming7)
                        let showUpcoming30 = !upcoming30.isEmpty && activeFilter == .all
                        let showWaiting = !waiting.isEmpty && (activeFilter == .all || activeFilter == .waiting)

                        if !showAlerts && !showConflicts && !showInterestConflicts && !showOverdue
                            && !showReminders && !showUpcoming7 && !showUpcoming30 && !showWaiting {
                            filteredEmptyCard
                        } else {
                            if showAlerts {
                                alertsSection(alerts)
                            }
                            if showConflicts {
                                conflictsSection(conflicts)
                            }
                            if showInterestConflicts {
                                interestConflictsSection(interestConflicts)
                            }
                            if showOverdue {
                                overdueSection(overdue, now: now)
                            }
                            if showReminders {
                                remindersSection(reminders7, now: now)
                            }
                            if showUpcoming7 {
                                deadlineGroupSection(
                                    title: "近 7 日截止节点",
                                    systemImage: "exclamationmark.shield.fill",
                                    tint: .orange,
                                    nodes: upcoming7,
                                    now: now
                                )
                            }
                            if showUpcoming30 {
                                deadlineGroupSection(
                                    title: "未来 8–30 日期限",
                                    systemImage: "calendar",
                                    tint: .secondary,
                                    nodes: upcoming30,
                                    now: now
                                )
                            }
                            if showWaiting {
                                waitingSection(waiting, now: now)
                            }
                        }
                    }
                }
                .frame(maxWidth: 920, alignment: .leading)
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
                .padding(.trailing, store.selectedNodeID != nil ? 344 : 0)
            }
        }
        .navigationTitle("提醒总览")
    }

    private func minuteQuantizedNow() -> Date {
        Date(timeIntervalSinceReferenceDate: floor(Date().timeIntervalSinceReferenceDate / 60) * 60)
    }

    private func inboxSnapshotKey(focusedID: UUID?, now: Date) -> Int {
        var hasher = Hasher()
        hasher.combine(store.dataRevision)
        hasher.combine(focusedID)
        hasher.combine(store.focusedCaseGroupID)
        hasher.combine(store.showArchivedProjects)
        hasher.combine(store.caseFilter)
        hasher.combine(Int(floor(now.timeIntervalSinceReferenceDate / 60)))
        return hasher.finalize()
    }

    private func makeSnapshot(focusedID: UUID?, now: Date) -> InboxSnapshot {
        let scopedProjectIDs: Set<UUID>?
        if let focusedID {
            scopedProjectIDs = [focusedID]
        } else if store.focusedCaseGroupID != nil || store.caseFilter.isActive {
            scopedProjectIDs = Set(store.scopedProjects.map(\.id))
        } else {
            scopedProjectIDs = nil
        }

        let alerts = store.unresolvedAlerts.filter { alert in
            guard let scopedProjectIDs else { return true }
            let sourceProjectID = store.node(with: alert.sourceNodeID)?.projectID
            let targetProjectID = store.node(with: alert.targetNodeID)?.projectID
            return sourceProjectID.map(scopedProjectIDs.contains) == true
                || targetProjectID.map(scopedProjectIDs.contains) == true
        }
        let overdue = store.overdueNodes(now: now).filter {
            scopedProjectIDs?.contains($0.projectID) ?? true
        }
        let reminders7 = store.dueReminders(withinDays: 7, now: now).filter {
            scopedProjectIDs?.contains($0.node.projectID) ?? true
        }
        let upcoming7 = store.upcomingDeadlines(withinDays: 7, now: now).filter {
            scopedProjectIDs?.contains($0.projectID) ?? true
        }
        let upcoming30 = store.upcomingDeadlines(withinDays: 30, fromOffsetDays: 8, now: now).filter {
            scopedProjectIDs?.contains($0.projectID) ?? true
        }
        let waiting = store.waitingNodes.filter {
            scopedProjectIDs?.contains($0.projectID) ?? true
        }
        let conflicts = store.scheduleConflicts().filter { conflict in
            guard let scopedProjectIDs else { return true }
            let projectA = store.node(with: conflict.nodeAID)?.projectID
            let projectB = store.node(with: conflict.nodeBID)?.projectID
            return projectA.map(scopedProjectIDs.contains) == true
                || projectB.map(scopedProjectIDs.contains) == true
        }
        let interestConflicts = store.interestConflicts(includeArchived: true).filter { conflict in
            guard let scopedProjectIDs else { return true }
            return scopedProjectIDs.contains(conflict.ourProjectID)
                || scopedProjectIDs.contains(conflict.opposingProjectID)
        }
        let urgentCount: Int = {
            guard let scopedProjectIDs else { return store.urgentBadgeCount(now: now) }
            let dueTodayCount = store.dueReminders(withinDays: 0, now: now).filter {
                scopedProjectIDs.contains($0.node.projectID)
            }.count
            return overdue.count + alerts.count + dueTodayCount
        }()
        let activeCaseCount = scopedProjectIDs?.count
            ?? store.data.projects.filter { !$0.isArchived }.count
        return InboxSnapshot(
            alerts: alerts,
            conflicts: conflicts,
            interestConflicts: interestConflicts,
            overdue: overdue,
            reminders7: reminders7,
            upcoming7: upcoming7,
            upcoming30: upcoming30,
            waiting: waiting,
            urgentCount: urgentCount,
            activeCaseCount: activeCaseCount
        )
    }

    // MARK: - Header

    private func headerSection(now: Date, activeCaseCount: Int, urgentCount: Int) -> some View {
        HStack(alignment: .bottom, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text("今日风险与期限总览")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(.primary)

                HStack(spacing: 8) {
                    Text(DateFormats.short.string(from: now))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Text("\(activeCaseCount) 个\(store.vocabulary.activeProjectsTitle)")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    if urgentCount > 0 {
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text("\(urgentCount) 项需立即关注")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.red)
                    }
                }
            }

            Spacer()

            Button {
                _ = store.addNode()
            } label: {
                Label("新建节点", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
        }
    }

    private func focusCaseBanner(_ project: Project) -> some View {
        let group = store.activeCaseGroup
        return HStack(spacing: 10) {
            Circle()
                .fill(project.displayColor)
                .frame(width: 8, height: 8)

            Text(group == nil
                ? "正在聚焦「\(project.name)」"
                : "案件集「\(group?.name ?? "")」· 正在查看「\(project.name)」")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)

            if let caseNumber = nonEmpty(project.caseNumber) {
                Text(caseNumber)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    store.focusedProjectID = nil
                }
            } label: {
                Text(group == nil
                    ? "查看全部\(store.vocabulary.projectNoun)"
                    : "返回案件集")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(project.displayColor.opacity(0.08), in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(project.displayColor.opacity(0.28), lineWidth: 1)
        }
    }

    private func sidebarFilterBanner(activeCaseCount: Int) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal.decrease.circle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.accentColor)

            Text(
                "侧栏筛选中：\(store.caseFilter.summaryText)"
                    + " · 共 \(activeCaseCount) 件\(store.vocabulary.projectNoun)"
            )
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)

            Spacer(minLength: 8)

            Button {
                store.resetCaseFilter()
            } label: {
                Text("清除筛选")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.08), in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(Color.accentColor.opacity(0.28), lineWidth: 1)
        }
    }

    private func groupScopeBanner(_ group: SavedCaseGroup, activeCaseCount: Int) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "folder.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.accentColor)

            Text("案件集「\(group.name)」 · 共 \(activeCaseCount) 件\(store.vocabulary.projectNoun)")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)

            Spacer(minLength: 8)

            Button {
                store.clearCaseFocus()
            } label: {
                Text("退出案件集")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.08), in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(Color.accentColor.opacity(0.28), lineWidth: 1)
        }
    }

    // MARK: - KPI Strip

    private func kpiStrip(
        overdueCount: Int,
        alertsCount: Int,
        upcoming7Count: Int,
        waitingCount: Int,
        conflictsCount: Int,
        interestConflictsCount: Int
    ) -> some View {
        HStack(spacing: 12) {
            kpiCard(
                filter: .overdue,
                title: "已逾期",
                count: overdueCount,
                systemImage: "exclamationmark.octagon.fill",
                accent: overdueCount > 0 ? .red : .secondary
            )
            kpiCard(
                filter: .alerts,
                title: "跨\(store.vocabulary.projectNoun)联动",
                count: alertsCount,
                systemImage: "arrow.triangle.2.circlepath",
                accent: alertsCount > 0 ? .indigo : .secondary
            )
            kpiCard(
                filter: .upcoming7,
                title: "7日内\(store.vocabulary.hardDeadlineLabel)",
                count: upcoming7Count,
                systemImage: "exclamationmark.shield.fill",
                accent: upcoming7Count > 0 ? .orange : .secondary
            )
            kpiCard(
                filter: .conflicts,
                title: "冲突预警",
                count: conflictsCount + interestConflictsCount,
                systemImage: "exclamationmark.triangle.fill",
                accent: conflictsCount + interestConflictsCount > 0 ? .red : .secondary
            )
            kpiCard(
                filter: .waiting,
                title: "等待外部",
                count: waitingCount,
                systemImage: "hourglass",
                accent: waitingCount > 0 ? .blue : .secondary
            )
        }
    }

    private func kpiCard(
        filter: SectionFilter,
        title: String,
        count: Int,
        systemImage: String,
        accent: Color
    ) -> some View {
        let isSelected = activeFilter == filter

        return Button {
            withAnimation(.snappy(duration: 0.2)) {
                activeFilter = isSelected ? .all : filter
            }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: systemImage)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(accent)
                    Spacer()
                    if isSelected {
                        Text("筛选中")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(accent.opacity(0.14), in: Capsule())
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("\(count)")
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(count > 0 ? accent : Color.primary)
                    Text(title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(cardSurfaceColor)
                    .overlay {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(accent.opacity(0.08))
                        }
                    }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isSelected ? accent.opacity(0.75) : subtleBorderColor,
                        lineWidth: isSelected ? 1.5 : 1
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var activeFilterBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal.decrease.circle.fill")
                .foregroundStyle(Color.accentColor)
                .font(.system(size: 13))
            Text("当前仅显示「\(filterDisplayTitle(activeFilter))」相关事项")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
            Spacer()
            Button("显示全部") {
                withAnimation(.snappy(duration: 0.2)) {
                    activeFilter = .all
                }
            }
            .buttonStyle(.link)
            .font(.system(size: 12.5, weight: .medium))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(cardSurfaceColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(subtleBorderColor, lineWidth: 1)
        }
    }

    private var filteredEmptyCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 26))
                .foregroundStyle(.secondary)
            Text("「\(filterDisplayTitle(activeFilter))」分类下暂无待处理事项")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
            Button("查看全部") {
                withAnimation(.snappy(duration: 0.2)) {
                    activeFilter = .all
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .background(cardSurfaceColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(subtleBorderColor, lineWidth: 1)
        }
    }

    // MARK: - Section 1: 跨案联动提醒

    private func alertsSection(_ alerts: [TriggeredAlert]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("跨案联动提醒", count: alerts.count, systemImage: "arrow.triangle.2.circlepath", tint: .indigo)

            LazyVStack(spacing: 10) {
                ForEach(alerts) { alert in
                    alertCard(alert)
                }
            }
        }
    }

    private func alertCard(_ alert: TriggeredAlert) -> some View {
        let sourceNode = store.node(with: alert.sourceNodeID)
        let targetNode = store.node(with: alert.targetNodeID)
        let sourceProject = sourceNode.flatMap { store.project(with: $0.projectID) }
        let targetProject = targetNode.flatMap { store.project(with: $0.projectID) }
        let isSelected = store.selectedNodeID == alert.targetNodeID

        return HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                // 来源 -> 目标面包屑
                HStack(spacing: 6) {
                    if let sourceProject {
                        caseBadge(sourceProject)
                    }
                    if let sourceNode {
                        Text(sourceNode.title)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Image(systemName: "arrow.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.indigo)

                    if let targetProject {
                        caseBadge(targetProject)
                    }
                    if let targetNode {
                        Text(targetNode.title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                }

                Text(alert.message)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                Text("触发于 \(DateFormats.shortWithTime.string(from: alert.createdAt))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 12)

            HStack(spacing: 8) {
                Button("前往处理") {
                    store.selectedNodeID = alert.targetNodeID
                }
                .buttonStyle(.borderedProminent)
                .tint(.indigo)
                .controlSize(.small)

                Button("已读") {
                    store.resolveAlert(alert.id)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardSurfaceColor)
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(Color.indigo)
                .frame(width: 4)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isSelected ? Color.accentColor : subtleBorderColor,
                    lineWidth: isSelected ? 2 : 1
                )
        }
        .contextMenu {
            Button("在关系图谱中查看") {
                store.focusInRelationGraph(.node(alert.targetNodeID))
            }
        }
    }

    // MARK: - Section 1.5: 自动排期撞车预警

    private func conflictsSection(_ conflicts: [ScheduleConflict]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader(
                "自动排期撞车预警",
                count: conflicts.count,
                systemImage: "calendar.badge.exclamationmark",
                tint: .red
            )

            LazyVStack(spacing: 10) {
                ForEach(conflicts) { conflict in
                    conflictCard(conflict)
                }
            }
        }
    }

    private func conflictCard(_ conflict: ScheduleConflict) -> some View {
        let tint: Color = conflict.severity == .critical ? .red : .orange
        let nodeA = store.node(with: conflict.nodeAID)
        let nodeB = store.node(with: conflict.nodeBID)
        let projectA = nodeA.flatMap { store.project(with: $0.projectID) }
        let projectB = nodeB.flatMap { store.project(with: $0.projectID) }
        let showsTime = (nodeA?.includesTime ?? false) || (nodeB?.includesTime ?? false)
        let dateText = showsTime
            ? DateFormats.shortWithTime.string(from: conflict.conflictDate)
            : DateFormats.short.string(from: conflict.conflictDate)

        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint)

                Text(conflict.severity.label)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(tint.opacity(0.14), in: Capsule())

                Text(dateText)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer(minLength: 8)

                if conflict.hasExistingConflictLink {
                    Button("关系图谱") {
                        store.focusInRelationGraph(.node(conflict.nodeAID))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else {
                    Button("标记冲突连线") {
                        _ = store.addLink(
                            sourceID: conflict.nodeAID,
                            targetID: conflict.nodeBID,
                            kind: .conflict,
                            note: conflict.reason,
                            notifyOnSourceDone: false
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(tint)
                    .controlSize(.small)
                }
            }

            Text(conflict.reason)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                conflictNodePill(nodeA, project: projectA)
                Image(systemName: "arrow.left.and.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                conflictNodePill(nodeB, project: projectB)
                Spacer(minLength: 0)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardSurfaceColor)
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(tint)
                .frame(width: 4)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(tint.opacity(0.28), lineWidth: 1)
        }
    }

    @ViewBuilder
    private func conflictNodePill(_ node: Node?, project: Project?) -> some View {
        if let node {
            Button {
                store.selectedNodeID = node.id
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(project?.displayColor ?? .gray)
                        .frame(width: 7, height: 7)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(project?.name ?? "未知\(store.vocabulary.projectNoun)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text(node.title)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    Text(DateFormats.nodeRange(node))
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.secondary.opacity(0.14), lineWidth: 1)
                }
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("在 Inspector 中查看「\(node.title)」")
        }
    }

    // MARK: - Section 1.6: 利害冲突预警

    private func interestConflictsSection(_ conflicts: [InterestConflict]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader(
                "利害冲突预警",
                count: conflicts.count,
                systemImage: "exclamationmark.shield.fill",
                tint: .red
            )

            LazyVStack(spacing: 10) {
                ForEach(conflicts) { conflict in
                    interestConflictCard(conflict)
                }
            }
        }
    }

    private func interestConflictCard(_ conflict: InterestConflict) -> some View {
        let tint: Color = conflict.kind == .direct ? .red : .orange
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint)

                Text(conflict.kind.label)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(tint.opacity(0.14), in: Capsule())

                if conflict.involvesArchivedProject {
                    Text("含归档案")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.secondary.opacity(0.11), in: Capsule())
                }

                Spacer(minLength: 8)

                Button("查看人员") {
                    store.openPerson(conflict.ourPersonID)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("关系图谱") {
                    store.focusPersonInRelationGraph(conflict.ourPersonID)
                }
                .buttonStyle(.borderedProminent)
                .tint(tint)
                .controlSize(.small)
            }

            Text(conflict.summary)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                interestConflictProjectPill(conflict.ourProjectID)
                Image(systemName: "arrow.left.and.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                interestConflictProjectPill(conflict.opposingProjectID)
                Spacer(minLength: 0)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardSurfaceColor)
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(tint)
                .frame(width: 4)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(tint.opacity(0.30), lineWidth: 1)
        }
    }

    @ViewBuilder
    private func interestConflictProjectPill(_ projectID: UUID) -> some View {
        if let project = store.project(with: projectID) {
            Button {
                store.focusedProjectID = project.id
                store.selectedProjectID = project.id
                store.requestedView = .list
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(project.displayColor)
                        .frame(width: 7, height: 7)
                    Text(project.name)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if project.isArchived {
                        Text("已归档")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.secondary.opacity(0.14), lineWidth: 1)
                }
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("打开「\(project.name)」")
        }
    }

    // MARK: - Section 2: 已逾期事项

    private func overdueSection(_ nodes: [Node], now: Date) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("已逾期事项", count: nodes.count, systemImage: "exclamationmark.octagon.fill", tint: .red)

            LazyVStack(spacing: 10) {
                ForEach(nodes) { node in
                    overdueCard(node, now: now)
                }
            }
        }
    }

    private func overdueCard(_ node: Node, now: Date) -> some View {
        let project = store.project(with: node.projectID)
        let progress = node.checklistProgress
        let isSelected = store.selectedNodeID == node.id

        return HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    if let project {
                        caseBadge(project)
                    }
                    if node.deadlineKind == .statutory {
                        statutoryPill
                    }
                    if progress.total > 0 {
                        checklistPill(done: progress.done, total: progress.total)
                    }
                }

                Text(node.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if let summary = node.scopeSummary, !summary.isEmpty {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Text(DateFormats.nodeRange(node))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 12)

            HStack(spacing: 10) {
                Text(node.deadlineCountdownLabel(relativeTo: now))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.red)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.red.opacity(0.12), in: Capsule())

                Button("标记完成") {
                    store.setStatus(node.id, .done)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardSurfaceColor)
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(Color.red)
                .frame(width: 4)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isSelected ? Color.accentColor : subtleBorderColor,
                    lineWidth: isSelected ? 2 : 1
                )
        }
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contextMenu {
            Button("在关系图谱中查看") {
                store.focusInRelationGraph(.node(node.id))
            }
        }
        .onTapGesture {
            store.selectedNodeID = node.id
        }
    }

    // MARK: - Section 3: 今日与近 7 日提醒

    private func remindersSection(
        _ items: [(node: Node, project: Project?, rule: ReminderRule, triggerDate: Date)],
        now: Date
    ) -> some View {
        let startOfToday = Calendar.current.startOfDay(for: now)
        let hasPastDue = items.contains { $0.triggerDate < startOfToday }
        let title = hasPastDue ? "已到期与近 7 日提醒" : "今日与近 7 日提醒"

        return VStack(alignment: .leading, spacing: 10) {
            sectionHeader(title, count: items.count, systemImage: "bell.badge.fill", tint: .orange)

            LazyVStack(spacing: 8) {
                ForEach(items, id: \.rule.id) { item in
                    reminderCard(item, now: now)
                }
            }
        }
    }

    private func reminderCard(
        _ item: (node: Node, project: Project?, rule: ReminderRule, triggerDate: Date),
        now: Date
    ) -> some View {
        let cal = Calendar.current
        let isTodayOrPast = item.triggerDate <= now || cal.isDate(item.triggerDate, inSameDayAs: now)
        let isPast = item.triggerDate < now && !cal.isDate(item.triggerDate, inSameDayAs: now)
        let bellColor: Color = isPast ? .red : (isTodayOrPast ? .orange : .blue)
        let isSelected = store.selectedNodeID == item.node.id
        let morningHour = store.reminderScheduler.dailyBriefingHour
        let morningMinute = store.reminderScheduler.dailyBriefingMinute
        let escalation = item.rule.escalationState(
            for: item.node,
            siblingRules: item.node.reminders,
            now: now,
            morningHour: morningHour,
            morningMinute: morningMinute
        )
        let isAlarm = item.rule.effectiveUrgency(
            for: item.node,
            siblingRules: item.node.reminders,
            now: now,
            morningHour: morningHour,
            morningMinute: morningMinute
        ) == .alarm

        return HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill((isAlarm ? Color.red : bellColor).opacity(0.14))
                    .frame(width: 32, height: 32)
                Image(systemName: isAlarm ? "alarm.fill" : (isTodayOrPast ? "bell.badge.fill" : "bell.fill"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isAlarm ? Color.red : bellColor)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    if isAlarm {
                        Text("闹钟")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.red)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.red.opacity(0.13), in: Capsule())
                    }

                    if escalation.isEscalated {
                        Text("未确认升级")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }

                    Text(item.rule.message)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(DateFormats.shortWithTime.string(from: item.triggerDate))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(bellColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(bellColor.opacity(0.12), in: Capsule())

                    if item.rule.snoozedUntil != nil {
                        Text("已推迟")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.blue)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.blue.opacity(0.12), in: Capsule())
                    }
                }

                HStack(spacing: 6) {
                    if let project = item.project {
                        Circle()
                            .fill(project.displayColor)
                            .frame(width: 7, height: 7)
                        Text(project.name)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("·")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    Text(item.node.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text("·")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    Text(item.rule.shortOffsetLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 10)

            Menu {
                ForEach(SnoozeOption.allCases) { option in
                    Button(option.label) {
                        store.snoozeReminder(
                            nodeID: item.node.id,
                            ruleID: item.rule.id,
                            option: option
                        )
                    }
                }
            } label: {
                Label("推迟", systemImage: "clock.arrow.circlepath")
                    .font(.system(size: 11.5))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .controlSize(.small)

            Button("完成提醒") {
                store.dismissReminder(nodeID: item.node.id, ruleID: item.rule.id)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardSurfaceColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isSelected ? Color.accentColor : subtleBorderColor,
                    lineWidth: isSelected ? 2 : 1
                )
        }
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contextMenu {
            Button("在关系图谱中查看") {
                store.focusInRelationGraph(.node(item.node.id))
            }
        }
        .onTapGesture {
            store.selectedNodeID = item.node.id
        }
    }

    // MARK: - Sections 4 & 5: 截止节点分组

    private func deadlineGroupSection(
        title: String,
        systemImage: String,
        tint: Color,
        nodes: [Node],
        now: Date
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader(title, count: nodes.count, systemImage: systemImage, tint: tint)

            VStack(spacing: 0) {
                ForEach(Array(nodes.enumerated()), id: \.element.id) { index, node in
                    deadlineRow(node, now: now)
                    if index < nodes.count - 1 {
                        Divider()
                            .padding(.leading, 40)
                    }
                }
            }
            .background(cardSurfaceColor)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(subtleBorderColor, lineWidth: 1)
            }
        }
    }

    private func deadlineRow(_ node: Node, now: Date) -> some View {
        let project = store.project(with: node.projectID)
        let progress = node.checklistProgress
        let days = node.daysUntilDeadline(relativeTo: now)
        let isSelected = store.selectedNodeID == node.id

        let countdownTint: Color = {
            if days == 0 { return .orange }
            if days <= 3 && node.deadlineKind == .statutory { return .orange }
            return .secondary
        }()

        return HStack(spacing: 12) {
            Image(systemName: node.status.systemImage)
                .font(.system(size: 14))
                .foregroundStyle(node.status.color)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if node.deadlineKind == .statutory {
                        Image(systemName: DeadlineKind.statutory.systemImage)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.orange)
                            .help("法定死线")
                    }
                    Text(node.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if let project {
                        caseBadge(project)
                    }
                }

                HStack(spacing: 6) {
                    Text(DateFormats.nodeRange(node))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let summary = node.scopeSummary, !summary.isEmpty {
                        Text("·")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                        Text(summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 10)

            HStack(spacing: 8) {
                if progress.total > 0 {
                    checklistPill(done: progress.done, total: progress.total)
                }

                Text(node.deadlineCountdownLabel(relativeTo: now))
                    .font(.system(size: 11.5, weight: days == 0 ? .semibold : .medium))
                    .foregroundStyle(countdownTint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(countdownTint.opacity(days == 0 ? 0.14 : 0.10), in: Capsule())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            store.selectedNodeID = node.id
        }
    }

    // MARK: - Section 6: 等待外部反馈

    private func waitingSection(_ nodes: [Node], now: Date) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("等待外部反馈", count: nodes.count, systemImage: "hourglass", tint: .blue)

            VStack(spacing: 0) {
                ForEach(Array(nodes.enumerated()), id: \.element.id) { index, node in
                    waitingRow(node, now: now)
                    if index < nodes.count - 1 {
                        Divider()
                            .padding(.leading, 40)
                    }
                }
            }
            .background(cardSurfaceColor)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(subtleBorderColor, lineWidth: 1)
            }
        }
    }

    private func waitingRow(_ node: Node, now: Date) -> some View {
        let project = store.project(with: node.projectID)
        let isSelected = store.selectedNodeID == node.id
        let previewText = nonEmpty(node.scopeSummary) ?? nonEmpty(node.notes)
        let isOverdue = node.isOverdue(relativeTo: now)

        return HStack(spacing: 12) {
            Image(systemName: "hourglass")
                .font(.system(size: 13.5))
                .foregroundStyle(.orange)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(node.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let project {
                        caseBadge(project)
                    }
                }

                if let previewText {
                    Text(previewText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 10)

            VStack(alignment: .trailing, spacing: 2) {
                Text(DateFormats.nodeRange(node))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(node.deadlineCountdownLabel(relativeTo: now))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isOverdue ? Color.red : Color.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            store.selectedNodeID = node.id
        }
    }

    // MARK: - Shared UI Helpers

    private var cardSurfaceColor: AnyShapeStyle {
        colorScheme == .light
            ? AnyShapeStyle(Color.white.opacity(0.86))
            : AnyShapeStyle(.regularMaterial)
    }

    private var subtleBorderColor: Color {
        colorScheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.08)
    }

    private func sectionHeader(_ title: String, count: Int, systemImage: String, tint: Color) -> some View {
        HStack(spacing: 7) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary)
            Text("\(count)")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(tint.opacity(0.12), in: Capsule())
            Spacer()
        }
    }

    private func caseBadge(_ project: Project) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(project.displayColor)
                .frame(width: 6, height: 6)
            Text(project.name)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(project.displayColor.opacity(0.12), in: Capsule())
    }

    private var statutoryPill: some View {
        HStack(spacing: 3) {
            Image(systemName: DeadlineKind.statutory.systemImage)
                .font(.system(size: 9.5, weight: .semibold))
            Text("法定死线")
                .font(.system(size: 10.5, weight: .semibold))
        }
        .foregroundStyle(.orange)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Color.orange.opacity(0.14), in: Capsule())
    }

    private func checklistPill(done: Int, total: Int) -> some View {
        let complete = done == total
        let color: Color = complete ? .green : .secondary
        return HStack(spacing: 3) {
            Image(systemName: complete ? "checkmark.circle.fill" : "checklist")
                .font(.system(size: 10))
            Text("\(done)/\(total)")
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .monospacedDigit()
        }
        .foregroundStyle(color)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(color.opacity(0.12), in: Capsule())
    }

    private func filterDisplayTitle(_ filter: SectionFilter) -> String {
        switch filter {
        case .alerts:
            return "跨\(store.vocabulary.projectNoun)联动"
        case .upcoming7:
            return "7日内\(store.vocabulary.hardDeadlineLabel)"
        default:
            return filter.title
        }
    }

    private func nonEmpty(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
