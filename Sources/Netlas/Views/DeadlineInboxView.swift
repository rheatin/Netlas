import AppKit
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
    @FocusState private var isInboxFocused: Bool
    /// 风险快照缓存：按数据版本 + 聚焦案件 + 归档开关 + 当前分钟失效。
    /// 点击任意节点只改变选中态，不再重跑逾期/提醒/冲突全表扫描。
    @State private var snapshotMemo = LayoutMemo<InboxSnapshot>()

    private struct InboxSnapshot {
        let alerts: [TriggeredAlert]
        let conflicts: [ScheduleConflict]
        let interestConflicts: [InterestConflict]
        let lawyerSoftHints: [InterestConflict]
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
        let now = Date.minuteQuantizedNow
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
        let lawyerSoftHints = snapshot.lawyerSoftHints
        let overdue = snapshot.overdue
        let reminders7 = snapshot.reminders7
        let upcoming7 = snapshot.upcoming7
        let upcoming30 = snapshot.upcoming30
        let waiting = snapshot.waiting
        let urgentCount = snapshot.urgentCount

        let allEmpty = alerts.isEmpty
            && conflicts.isEmpty
            && interestConflicts.isEmpty
            && lawyerSoftHints.isEmpty
            && overdue.isEmpty
            && reminders7.isEmpty
            && upcoming7.isEmpty
            && upcoming30.isEmpty
            && waiting.isEmpty

        let activeCaseCount = snapshot.activeCaseCount

        let showAlerts = !alerts.isEmpty && (activeFilter == .all || activeFilter == .alerts)
        let showConflicts = !conflicts.isEmpty
            && (activeFilter == .all || activeFilter == .alerts || activeFilter == .conflicts)
        let showInterestConflicts = !interestConflicts.isEmpty
            && (activeFilter == .all || activeFilter == .alerts || activeFilter == .conflicts)
        let showLawyerSoftHints = !lawyerSoftHints.isEmpty
            && (activeFilter == .all || activeFilter == .alerts || activeFilter == .conflicts)
        let showOverdue = !overdue.isEmpty && (activeFilter == .all || activeFilter == .overdue)
        let showReminders = !reminders7.isEmpty && (activeFilter == .all || activeFilter == .upcoming7)
        let showUpcoming7 = !upcoming7.isEmpty && (activeFilter == .all || activeFilter == .upcoming7)
        let showUpcoming30 = !upcoming30.isEmpty && activeFilter == .all
        let showWaiting = !waiting.isEmpty && (activeFilter == .all || activeFilter == .waiting)

        let orderedIDs = navigableNodeIDs(
            alerts: showAlerts ? alerts : [],
            overdue: showOverdue ? overdue : [],
            reminders7: showReminders ? reminders7 : [],
            upcoming7: showUpcoming7 ? upcoming7 : [],
            upcoming30: showUpcoming30 ? upcoming30 : [],
            waiting: showWaiting ? waiting : []
        )

        var claimedNodeIDs: Set<UUID> = []
        let alertsAnchorIDs: Set<UUID> = showAlerts
            ? Set(alerts.map(\.targetNodeID).filter { claimedNodeIDs.insert($0).inserted })
            : []
        let overdueAnchorIDs: Set<UUID> = showOverdue
            ? Set(overdue.map(\.id).filter { claimedNodeIDs.insert($0).inserted })
            : []
        let remindersAnchorIDs: Set<UUID> = showReminders
            ? Set(reminders7.map(\.node.id).filter { claimedNodeIDs.insert($0).inserted })
            : []
        let upcoming7AnchorIDs: Set<UUID> = showUpcoming7
            ? Set(upcoming7.map(\.id).filter { claimedNodeIDs.insert($0).inserted })
            : []
        let upcoming30AnchorIDs: Set<UUID> = showUpcoming30
            ? Set(upcoming30.map(\.id).filter { claimedNodeIDs.insert($0).inserted })
            : []
        let waitingAnchorIDs: Set<UUID> = showWaiting
            ? Set(waiting.map(\.id).filter { claimedNodeIDs.insert($0).inserted })
            : []

        return ScrollViewReader { proxy in
            ZStack {
                WarmCanvasBackground()
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        isInboxFocused = true
                        store.selectedNodeID = nil
                    }

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        VStack(alignment: .leading, spacing: 12) {
                            headerSection(now: now, activeCaseCount: activeCaseCount, urgentCount: urgentCount)

                            ScopeStatusCapsule(
                                store: store,
                                scopedProjectCount: activeCaseCount,
                                style: .banner
                            )
                        }

                        kpiStrip(
                            overdueCount: overdue.count,
                            alertsCount: alerts.count,
                            upcoming7Count: upcoming7.count,
                            waitingCount: waiting.count,
                            conflictsCount: conflicts.count,
                            interestConflictsCount: interestConflicts.count,
                            lawyerSoftHintsCount: lawyerSoftHints.count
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
                                                : "\(store.vocabulary.allProjectsTitle)均在可控范围内。"))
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
                            if !showAlerts && !showConflicts && !showInterestConflicts && !showLawyerSoftHints
                                && !showOverdue && !showReminders && !showUpcoming7 && !showUpcoming30 && !showWaiting {
                                filteredEmptyCard
                            } else {
                                if showAlerts {
                                    alertsSection(alerts, anchorNodeIDs: alertsAnchorIDs)
                                }
                                if showConflicts {
                                    conflictsSection(conflicts)
                                }
                                if showInterestConflicts {
                                    interestConflictsSection(interestConflicts)
                                }
                                if showLawyerSoftHints {
                                    lawyerSoftHintsSection(lawyerSoftHints)
                                }
                                if showOverdue {
                                    overdueSection(overdue, anchorNodeIDs: overdueAnchorIDs, now: now)
                                }
                                if showReminders {
                                    remindersSection(reminders7, anchorNodeIDs: remindersAnchorIDs, now: now)
                                }
                                if showUpcoming7 {
                                    deadlineGroupSection(
                                        sectionKey: "upcoming7",
                                        title: "近 7 日截止节点",
                                        systemImage: "exclamationmark.shield.fill",
                                        tint: .orange,
                                        nodes: upcoming7,
                                        anchorNodeIDs: upcoming7AnchorIDs,
                                        now: now
                                    )
                                }
                                if showUpcoming30 {
                                    deadlineGroupSection(
                                        sectionKey: "upcoming30",
                                        title: "未来 8–30 日期限",
                                        systemImage: "calendar",
                                        tint: .secondary,
                                        nodes: upcoming30,
                                        anchorNodeIDs: upcoming30AnchorIDs,
                                        now: now
                                    )
                                }
                                if showWaiting {
                                    waitingSection(waiting, anchorNodeIDs: waitingAnchorIDs, now: now)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: 920, alignment: .leading)
                    .padding(.horizontal, 28)
                    .padding(.top, NetlasTheme.Layout.floatingToolbarHeight + NetlasTheme.Space.s8)
                    .padding(.bottom, NetlasTheme.Space.s24)
                    .frame(maxWidth: .infinity)
                    .inspectorTrailingPadding(isOpen: store.isInspectorOpen)
                }
            }
            .focusable()
            .focused($isInboxFocused)
            .focusEffectDisabled()
            .onKeyPress(.downArrow) {
                guard !(NSApp.keyWindow?.firstResponder is NSText),
                      store.pendingNewNodeDraft == nil,
                      !orderedIDs.isEmpty else { return .ignored }
                moveInboxSelection(by: 1, orderedIDs: orderedIDs, proxy: proxy)
                return .handled
            }
            .onKeyPress(.upArrow) {
                guard !(NSApp.keyWindow?.firstResponder is NSText),
                      store.pendingNewNodeDraft == nil,
                      !orderedIDs.isEmpty else { return .ignored }
                moveInboxSelection(by: -1, orderedIDs: orderedIDs, proxy: proxy)
                return .handled
            }
            .onKeyPress(.space) {
                guard !(NSApp.keyWindow?.firstResponder is NSText),
                      store.pendingNewNodeDraft == nil,
                      let id = store.selectedNodeID,
                      store.node(with: id) != nil else { return .ignored }
                store.toggleNodeDone(id)
                return .handled
            }
            .netlasTopToolbarFeather()
            .navigationTitle("")
        }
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
        let allInterestConflicts = store.interestConflicts(includeArchived: true).filter { conflict in
            guard let scopedProjectIDs else { return true }
            return scopedProjectIDs.contains(conflict.ourProjectID)
                || scopedProjectIDs.contains(conflict.opposingProjectID)
        }
        let interestConflicts = allInterestConflicts.filter { !$0.isSoftHint }
        let lawyerSoftHints = allInterestConflicts.filter(\.isSoftHint)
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
            lawyerSoftHints: lawyerSoftHints,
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
                _ = store.requestNewNode()
            } label: {
                Label("新建节点", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
        }
    }

    // MARK: - KPI Strip

    private func kpiStrip(
        overdueCount: Int,
        alertsCount: Int,
        upcoming7Count: Int,
        waitingCount: Int,
        conflictsCount: Int,
        interestConflictsCount: Int,
        lawyerSoftHintsCount: Int
    ) -> some View {
        let totalConflicts = conflictsCount + interestConflictsCount
        return HStack(alignment: .top, spacing: 12) {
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
                count: totalConflicts,
                systemImage: "exclamationmark.triangle.fill",
                accent: totalConflicts > 0 ? .red : (lawyerSoftHintsCount > 0 ? .orange : .secondary),
                subtitle: lawyerSoftHintsCount > 0 ? "+\(lawyerSoftHintsCount) 提示" : nil
            )
            kpiCard(
                filter: .waiting,
                title: "等待外部",
                count: waitingCount,
                systemImage: "hourglass",
                accent: waitingCount > 0 ? .blue : .secondary
            )
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func kpiCard(
        filter: SectionFilter,
        title: String,
        count: Int,
        systemImage: String,
        accent: Color,
        subtitle: String? = nil
    ) -> some View {
        let isSelected = activeFilter == filter
        return InboxKPICard(
            title: title,
            count: count,
            subtitle: subtitle,
            systemImage: systemImage,
            accent: accent,
            isSelected: isSelected,
            cardSurfaceColor: cardSurfaceColor,
            subtleBorderColor: subtleBorderColor
        ) {
            withAnimation(.snappy(duration: 0.2)) {
                activeFilter = isSelected ? .all : filter
            }
        }
    }

    private var activeFilterBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal.decrease.circle.fill")
                .foregroundStyle(Color.accentColor)
                .font(.system(size: 13))
            Text("当前仅显示「\(filterDisplayTitle(activeFilter))」相关事项")
                .font(NetlasTheme.TypeScale.bodySmall)
                .foregroundStyle(.secondary)
            Spacer()
            Button("显示全部") {
                withAnimation(.snappy(duration: 0.2)) {
                    activeFilter = .all
                }
            }
            .buttonStyle(.link)
            .font(NetlasTheme.TypeScale.bodySmallMedium)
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
                .font(NetlasTheme.TypeScale.bodyMedium)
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

    private func alertsSection(_ alerts: [TriggeredAlert], anchorNodeIDs: Set<UUID>) -> some View {
        let firstAlertIDByTarget: [UUID: UUID] = alerts.reduce(into: [:]) { dict, alert in
            if dict[alert.targetNodeID] == nil {
                dict[alert.targetNodeID] = alert.id
            }
        }
        return inboxSectionWithTrailing(
            "跨案联动提醒",
            count: alerts.count,
            systemImage: "arrow.triangle.2.circlepath",
            tint: .indigo
        ) {
            if alerts.count >= 2 {
                Button("全部标为已读") {
                    store.resolveAllAlerts(ids: Set(alerts.map(\.id)))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        } content: {
            ForEach(alerts) { alert in
                let isTargetAnchor = anchorNodeIDs.contains(alert.targetNodeID)
                    && firstAlertIDByTarget[alert.targetNodeID] == alert.id
                alertCard(alert)
                    .id(isTargetAnchor ? AnyHashable(alert.targetNodeID) : AnyHashable(alert.id))
            }
        }
    }

    private func alertCard(_ alert: TriggeredAlert) -> some View {
        let sourceNode = store.node(with: alert.sourceNodeID)
        let targetNode = store.node(with: alert.targetNodeID)
        let sourceProject = sourceNode.flatMap { store.project(with: $0.projectID) }
        let targetProject = targetNode.flatMap { store.project(with: $0.projectID) }
        let isSelected = store.selectedNodeID == alert.targetNodeID

        return stripedCard(
            stripe: .indigo,
            leadingPadding: 18,
            trailingPadding: 16,
            verticalPadding: 14,
            borderColor: isSelected ? .accentColor : NetlasTheme.Stroke.subtle,
            borderWidth: isSelected ? 2 : 1
        ) {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        if let sourceProject { caseBadge(sourceProject) }
                        if let sourceNode {
                            Text(sourceNode.title)
                                .font(NetlasTheme.TypeScale.bodySmallMedium)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Image(systemName: "arrow.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.indigo)
                        if let targetProject { caseBadge(targetProject) }
                        if let targetNode {
                            Text(targetNode.title)
                                .font(NetlasTheme.TypeScale.bodySmallSemibold)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                    }

                    Text(alert.message)
                        .font(NetlasTheme.TypeScale.bodyMedium)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("触发于 \(DateFormats.shortWithTime.string(from: alert.createdAt))")
                        .font(NetlasTheme.TypeScale.captionRegular)
                        .monospacedDigit()
                        .foregroundStyle(NetlasTheme.Text.secondary)
                }

                Spacer(minLength: 12)

                HStack(spacing: 8) {
                    Button("前往处理") {
                        isInboxFocused = true
                        store.selectedNodeID = alert.targetNodeID
                    }
                        .buttonStyle(.borderedProminent)
                        .tint(.indigo)
                        .controlSize(.small)

                    Button("已读") { store.resolveAlert(alert.id) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
        }
        .contextMenu {
            Button("在关系图谱中查看") { store.focusInRelationGraph(.node(alert.targetNodeID)) }
        }
        .onTapGesture {
            isInboxFocused = true
            store.selectedNodeID = alert.targetNodeID
        }
    }

    // MARK: - Section 1.5: 自动排期撞车预警

    private func conflictsSection(_ conflicts: [ScheduleConflict]) -> some View {
        inboxSection("自动排期撞车预警", count: conflicts.count, systemImage: "calendar.badge.exclamationmark", tint: .red) {
            ForEach(conflicts) { conflictCard($0) }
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

        return stripedCard(stripe: tint, borderColor: tint.opacity(0.28)) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(NetlasTheme.TypeScale.bodySemibold)
                        .foregroundStyle(tint)

                    Text(conflict.severity.label)
                        .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(tint.opacity(0.14), in: Capsule())

                    Text(dateText)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Spacer(minLength: 8)

                    if conflict.hasExistingConflictLink {
                        Button("关系图谱") { store.focusInRelationGraph(.node(conflict.nodeAID)) }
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

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        conflictNodePill(nodeA, project: projectA)
                            .fixedSize(horizontal: true, vertical: false)
                        Image(systemName: "arrow.left.and.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                        conflictNodePill(nodeB, project: projectB)
                            .fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 0)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        conflictNodePill(nodeA, project: projectA)
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.up.arrow.down")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.leading, 8)
                            conflictNodePill(nodeB, project: projectB)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func conflictNodePill(_ node: Node?, project: Project?) -> some View {
        if let node {
            Button {
                isInboxFocused = true
                store.selectedNodeID = node.id
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(project?.displayColor ?? .gray)
                        .frame(width: 7, height: 7)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(project?.name ?? "未知\(store.vocabulary.projectNoun)")
                            .font(NetlasTheme.TypeScale.captionRegular)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text(node.title)
                            .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    Text(DateFormats.nodeRange(node))
                        .font(NetlasTheme.TypeScale.captionRegular)
                        .monospacedDigit()
                        .foregroundStyle(NetlasTheme.Text.tertiary)
                        .lineLimit(1)
                }
                .padding(.horizontal, NetlasTheme.Space.s8)
                .padding(.vertical, NetlasTheme.Space.s4)
                .background(
                    NetlasTheme.Surface.surfaceSubtle,
                    in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous))
            }
            .buttonStyle(NetlasInteractiveButtonStyle(
                role: .ghost,
                shape: .roundedRect(NetlasTheme.Radius.md),
                horizontalPadding: 0,
                verticalPadding: 0
            ))
            .help("在 Inspector 中查看「\(node.title)」")
        }
    }

    // MARK: - Section 1.6: 利害冲突预警

    private func interestConflictsSection(_ conflicts: [InterestConflict]) -> some View {
        inboxSection("利害冲突预警", count: conflicts.count, systemImage: "exclamationmark.shield.fill", tint: .red) {
            ForEach(conflicts) { interestConflictCard($0) }
        }
    }

    // MARK: - Section 1.7: 代理历史关联提示（经办律师侧软提示，不计入实质冲突 KPI）

    private func lawyerSoftHintsSection(_ hints: [InterestConflict]) -> some View {
        inboxSection("代理历史关联提示", count: hints.count, systemImage: "info.circle.fill", tint: .orange) {
            ForEach(hints) { interestConflictCard($0) }
        }
    }

    private func interestConflictCard(_ conflict: InterestConflict) -> some View {
        let tint: Color = switch conflict.kind {
        case .direct: .red
        case .relatedParty: .orange
        case .opposingLawyerPriorOurs: .orange
        }
        let iconName = conflict.isSoftHint ? "info.circle.fill" : "exclamationmark.triangle.fill"
        return stripedCard(stripe: tint, borderColor: tint.opacity(conflict.isSoftHint ? 0.24 : 0.30)) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 7) {
                    Image(systemName: iconName)
                        .font(NetlasTheme.TypeScale.bodySemibold)
                        .foregroundStyle(tint)

                    Text(conflict.kind.label)
                        .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(tint.opacity(0.14), in: Capsule())

                    if conflict.involvesArchivedProject {
                        Text("含归档案")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(NetlasTheme.Control.fill, in: Capsule())
                    }

                    Spacer(minLength: 8)

                    Button("查看人员") { store.openPerson(conflict.ourPersonID) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                    Button("关系图谱") { store.focusPersonInRelationGraph(conflict.ourPersonID) }
                        .buttonStyle(.borderedProminent)
                        .tint(tint)
                        .controlSize(.small)
                }

                Text(conflict.summary)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        interestConflictProjectPill(conflict.ourProjectID)
                            .fixedSize(horizontal: true, vertical: false)
                        Image(systemName: "arrow.left.and.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                        interestConflictProjectPill(conflict.opposingProjectID)
                            .fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 0)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        interestConflictProjectPill(conflict.ourProjectID)
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.up.arrow.down")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.leading, 8)
                            interestConflictProjectPill(conflict.opposingProjectID)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func interestConflictProjectPill(_ projectID: UUID) -> some View {
        if let project = store.project(with: projectID) {
            Button {
                store.focusSingleCase(project.id)
                store.selectedProjectID = project.id
                store.requestedView = .list
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(project.displayColor)
                        .frame(width: 7, height: 7)
                    Text(project.name)
                        .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if project.isArchived {
                        Text("已归档")
                            .font(NetlasTheme.TypeScale.captionRegular)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(NetlasTheme.Control.fill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(NetlasInteractiveButtonStyle(
                role: .ghost,
                shape: .roundedRect(NetlasTheme.Radius.sm),
                horizontalPadding: 0,
                verticalPadding: 0
            ))
            .help("打开「\(project.name)」")
        }
    }

    // MARK: - Section 2: 已逾期事项

    private func overdueSection(_ nodes: [Node], anchorNodeIDs: Set<UUID>, now: Date) -> some View {
        let keyedNodes = nodes.map { (node: $0, rowKey: "overdue-\($0.id.uuidString)") }
        return inboxSection("已逾期事项", count: nodes.count, systemImage: "exclamationmark.octagon.fill", tint: .red) {
            ForEach(keyedNodes, id: \.rowKey) { item in
                let isAnchor = anchorNodeIDs.contains(item.node.id)
                overdueCard(item.node, now: now)
                    .id(isAnchor ? AnyHashable(item.node.id) : AnyHashable(item.rowKey))
            }
        }
    }

    private func overdueCard(_ node: Node, now: Date) -> some View {
        let project = store.project(with: node.projectID)
        let progress = node.checklistProgress
        let isSelected = store.selectedNodeID == node.id

        return stripedCard(
            stripe: .red,
            leadingPadding: 18,
            trailingPadding: 16,
            verticalPadding: 14,
            borderColor: isSelected ? .accentColor : NetlasTheme.Stroke.subtle,
            borderWidth: isSelected ? 2 : 1
        ) {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        if let project { caseBadge(project) }
                        if node.deadlineKind == .statutory { statutoryPill }
                        if progress.total > 0 { checklistPill(done: progress.done, total: progress.total) }
                    }
                    Text(node.title)
                        .font(NetlasTheme.TypeScale.section)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let summary = node.scopeSummary, !summary.isEmpty {
                        Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Text(DateFormats.nodeRange(node))
                        .font(NetlasTheme.TypeScale.captionRegular)
                        .monospacedDigit()
                        .foregroundStyle(NetlasTheme.Text.secondary)
                }
                Spacer(minLength: 12)
                HStack(spacing: 10) {
                    Text(node.deadlineCountdownLabel(relativeTo: now))
                        .font(NetlasTheme.TypeScale.bodySmallSemibold)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.red.opacity(0.12), in: Capsule())
                    Button("标记完成") { store.setStatus(node.id, .done) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contextMenu {
            Button("在关系图谱中查看") { store.focusInRelationGraph(.node(node.id)) }
        }
        .onTapGesture {
            isInboxFocused = true
            store.selectedNodeID = node.id
        }
    }

    // MARK: - Section 3: 今日与近 7 日提醒

    private func remindersSection(
        _ items: [(node: Node, project: Project?, rule: ReminderRule, triggerDate: Date)],
        anchorNodeIDs: Set<UUID>,
        now: Date
    ) -> some View {
        let hasPastDue = items.contains { $0.triggerDate < Calendar.current.startOfDay(for: now) }
        let firstReminderIDByNode: [UUID: UUID] = items.reduce(into: [:]) { dict, item in
            if dict[item.node.id] == nil {
                dict[item.node.id] = item.rule.id
            }
        }
        return inboxSection(
            hasPastDue ? "已到期与近 7 日提醒" : "今日与近 7 日提醒",
            count: items.count,
            systemImage: "bell.badge.fill",
            tint: .orange,
            itemSpacing: 8
        ) {
            ForEach(items, id: \.rule.id) { item in
                let isNodeAnchor = anchorNodeIDs.contains(item.node.id)
                    && firstReminderIDByNode[item.node.id] == item.rule.id
                reminderCard(item, now: now)
                    .id(isNodeAnchor ? AnyHashable(item.node.id) : AnyHashable(item.rule.id))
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
        let resolved = item.rule.resolvedUrgency(
            for: item.node,
            siblingRules: item.node.reminders,
            now: now,
            morningHour: morningHour,
            morningMinute: morningMinute
        )
        let escalation = resolved.state
        let isAlarm = resolved.urgency == .alarm

        return HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill((isAlarm ? Color.red : bellColor).opacity(0.14))
                    .frame(width: 32, height: 32)
                Image(systemName: isAlarm ? "alarm.fill" : (isTodayOrPast ? "bell.badge.fill" : "bell.fill"))
                    .font(NetlasTheme.TypeScale.bodySemibold)
                    .foregroundStyle(isAlarm ? Color.red : bellColor)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    if isAlarm {
                        Text("闹钟")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.red)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.red.opacity(0.13), in: Capsule())
                    }

                    if escalation.isEscalated {
                        Text("未确认升级")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }

                    Text(item.rule.message)
                        .font(NetlasTheme.TypeScale.bodySemibold)
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(DateFormats.shortWithTime.string(from: item.triggerDate))
                        .font(NetlasTheme.TypeScale.bodySmallMedium)
                        .monospacedDigit()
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

            SnoozeReminderMenu(
                store: store,
                nodeID: item.node.id,
                ruleID: item.rule.id,
                labelFont: NetlasTheme.TypeScale.caption
            )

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
            isInboxFocused = true
            store.selectedNodeID = item.node.id
        }
    }

    // MARK: - Sections 4 & 5: 截止节点分组

    private func deadlineGroupSection(
        sectionKey: String,
        title: String,
        systemImage: String,
        tint: Color,
        nodes: [Node],
        anchorNodeIDs: Set<UUID>,
        now: Date
    ) -> some View {
        inboxGroupedSection(
            sectionKey: sectionKey,
            title,
            systemImage: systemImage,
            tint: tint,
            nodes: nodes,
            anchorNodeIDs: anchorNodeIDs
        ) {
            deadlineRow($0, now: now)
        }
    }

    private func deadlineRow(_ node: Node, now: Date) -> some View {
        let project = store.project(with: node.projectID)
        let progress = node.checklistProgress
        let days = node.daysUntilDeadline(relativeTo: now)
        let isSelected = store.selectedNodeID == node.id

        let countdownTone: NetlasTone = (days == 0 || (days <= 3 && node.deadlineKind == .statutory))
            ? NetlasTheme.Semantic.warning
            : NetlasTheme.Semantic.neutral

        return HStack(spacing: 12) {
            Image(systemName: node.status.systemImage)
                .font(.system(size: 14))
                .foregroundStyle(node.status.netlasTone.foreground)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if node.deadlineKind == .statutory {
                        Image(systemName: DeadlineKind.statutory.systemImage)
                            .font(NetlasTheme.TypeScale.bodySmall)
                            .foregroundStyle(NetlasTheme.Semantic.warning.foreground)
                            .help("法定死线")
                    }
                    Text(node.title)
                        .font(NetlasTheme.TypeScale.bodySemibold)
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if let project {
                        caseBadge(project)
                    }
                }

                HStack(spacing: 6) {
                    Text(DateFormats.nodeRange(node))
                        .font(NetlasTheme.TypeScale.captionRegular)
                        .monospacedDigit()
                        .foregroundStyle(NetlasTheme.Text.secondary)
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

                NetlasPill(
                    text: node.deadlineCountdownLabel(relativeTo: now),
                    style: .tone(countdownTone),
                    size: .compact,
                    numeric: true
                )

                Button {
                    store.setStatus(node.id, .done)
                } label: {
                    Label("完成", systemImage: "checkmark")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("标记完成")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
        .contentShape(Rectangle())
        .contextMenu {
            NodeContextMenu(store: store, node: node, includeChildActions: true)
        }
        .onTapGesture {
            isInboxFocused = true
            store.selectedNodeID = node.id
        }
    }

    // MARK: - Section 6: 等待外部反馈

    private func waitingSection(_ nodes: [Node], anchorNodeIDs: Set<UUID>, now: Date) -> some View {
        inboxGroupedSection(
            sectionKey: "waiting",
            "等待外部反馈",
            systemImage: "hourglass",
            tint: .blue,
            nodes: nodes,
            anchorNodeIDs: anchorNodeIDs
        ) {
            waitingRow($0, now: now)
        }
    }

    private func waitingRow(_ node: Node, now: Date) -> some View {
        let project = store.project(with: node.projectID)
        let isSelected = store.selectedNodeID == node.id
        let previewText = node.scopeSummary.trimmedNonEmpty ?? node.notes.trimmedNonEmpty
        let isOverdue = node.isOverdue(relativeTo: now)

        return HStack(spacing: 12) {
            Image(systemName: node.status.systemImage)
                .font(NetlasTheme.TypeScale.body)
                .foregroundStyle(node.status.netlasTone.foreground)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(node.title)
                        .font(NetlasTheme.TypeScale.bodySemibold)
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

            HStack(spacing: 10) {
                VStack(alignment: .trailing, spacing: 3) {
                    Text(DateFormats.nodeRange(node))
                        .font(NetlasTheme.TypeScale.captionRegular)
                        .monospacedDigit()
                        .foregroundStyle(NetlasTheme.Text.secondary)
                    NetlasPill(
                        text: node.deadlineCountdownLabel(relativeTo: now),
                        style: .tone(isOverdue ? NetlasTheme.Semantic.overdue : node.status.netlasTone),
                        size: .compact,
                        numeric: true
                    )
                }

                Button {
                    store.setStatus(node.id, .done)
                } label: {
                    Label("完成", systemImage: "checkmark")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("标记完成")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
        .contentShape(Rectangle())
        .contextMenu {
            NodeContextMenu(store: store, node: node, includeChildActions: true)
        }
        .onTapGesture {
            isInboxFocused = true
            store.selectedNodeID = node.id
        }
    }

    // MARK: - Shared UI Helpers

    private func inboxSection<Content: View>(
        _ title: String,
        count: Int,
        systemImage: String,
        tint: Color,
        itemSpacing: CGFloat = 10,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader(title, count: count, systemImage: systemImage, tint: tint)
            LazyVStack(spacing: itemSpacing) { content() }
        }
    }

    private func inboxSectionWithTrailing<Trailing: View, Content: View>(
        _ title: String,
        count: Int,
        systemImage: String,
        tint: Color,
        itemSpacing: CGFloat = 10,
        @ViewBuilder trailing: () -> Trailing,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader(title, count: count, systemImage: systemImage, tint: tint, trailing: trailing)
            LazyVStack(spacing: itemSpacing) { content() }
        }
    }

    private func inboxGroupedSection<Row: View>(
        sectionKey: String,
        _ title: String,
        systemImage: String,
        tint: Color,
        nodes: [Node],
        anchorNodeIDs: Set<UUID>,
        @ViewBuilder row: @escaping (Node) -> Row
    ) -> some View {
        let keyedNodes = Array(nodes.enumerated()).map {
            (index: $0.offset, node: $0.element, rowKey: "\(sectionKey)-\($0.element.id.uuidString)")
        }
        return VStack(alignment: .leading, spacing: 10) {
            sectionHeader(title, count: nodes.count, systemImage: systemImage, tint: tint)
            VStack(spacing: 0) {
                ForEach(keyedNodes, id: \.rowKey) { item in
                    let isAnchor = anchorNodeIDs.contains(item.node.id)
                    row(item.node)
                        .id(isAnchor ? AnyHashable(item.node.id) : AnyHashable(item.rowKey))
                    if item.index < nodes.count - 1 { Divider().padding(.leading, 40) }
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

    private func stripedCard<Content: View>(
        stripe: Color,
        leadingPadding: CGFloat = 16,
        trailingPadding: CGFloat = 14,
        verticalPadding: CGFloat = 12,
        borderColor: Color,
        borderWidth: CGFloat = 1,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .padding(.leading, leadingPadding)
            .padding(.trailing, trailingPadding)
            .padding(.vertical, verticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(cardSurfaceColor)
            .overlay(alignment: .leading) { Rectangle().fill(stripe).frame(width: 3) }
            .clipShape(RoundedRectangle(cornerRadius: NetlasTheme.Radius.lg, style: .continuous))
            .overlay {
                if borderWidth > 0 {
                    RoundedRectangle(cornerRadius: NetlasTheme.Radius.lg, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: borderWidth)
                }
            }
    }

    private var cardSurfaceColor: AnyShapeStyle {
        AnyShapeStyle(NetlasTheme.Surface.surface)
    }

    private var subtleBorderColor: Color {
        NetlasTheme.Stroke.subtle
    }

    private func sectionHeader(_ title: String, count: Int, systemImage: String, tint: Color) -> some View {
        sectionHeader(title, count: count, systemImage: systemImage, tint: tint) { EmptyView() }
    }

    private func sectionHeader<Trailing: View>(
        _ title: String,
        count: Int,
        systemImage: String,
        tint: Color,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 7) {
            Image(systemName: systemImage)
                .font(NetlasTheme.TypeScale.bodySemibold)
                .foregroundStyle(tint)
            Text(title)
                .font(NetlasTheme.TypeScale.section)
                .foregroundStyle(.primary)
            Text("\(count)")
                .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(tint)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(tint.opacity(0.12), in: Capsule())
            Spacer()
            trailing()
        }
    }

    private func navigableNodeIDs(
        alerts: [TriggeredAlert],
        overdue: [Node],
        reminders7: [(node: Node, project: Project?, rule: ReminderRule, triggerDate: Date)],
        upcoming7: [Node],
        upcoming30: [Node],
        waiting: [Node]
    ) -> [UUID] {
        var result: [UUID] = []
        var seen: Set<UUID> = []
        let candidates = alerts.map(\.targetNodeID)
            + overdue.map(\.id)
            + reminders7.map(\.node.id)
            + upcoming7.map(\.id)
            + upcoming30.map(\.id)
            + waiting.map(\.id)
        result.reserveCapacity(candidates.count)
        for id in candidates where seen.insert(id).inserted {
            result.append(id)
        }
        return result
    }

    private func moveInboxSelection(by step: Int, orderedIDs: [UUID], proxy: ScrollViewProxy) {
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

    private func caseBadge(_ project: Project) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(project.displayColor)
                .frame(width: 6, height: 6)
            Text(project.name)
                .font(NetlasTheme.TypeScale.caption)
                .foregroundStyle(NetlasTheme.Text.primary)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(project.displayColor.opacity(0.12), in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
        }
    }

    private var statutoryPill: some View {
        HStack(spacing: 3) {
            Image(systemName: DeadlineKind.statutory.systemImage)
                .font(.system(size: 10, weight: .semibold))
            Text("法定死线")
                .font(NetlasTheme.TypeScale.caption.weight(.semibold))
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
}

/// 自持有悬停态的晨间 KPI 卡片：防止单字竖排换行、等高对齐并提供克制悬停提亮与 `+N 提示` 副标。
private struct InboxKPICard: View {
    let title: String
    let count: Int
    let subtitle: String?
    let systemImage: String
    let accent: Color
    let isSelected: Bool
    let cardSurfaceColor: AnyShapeStyle
    let subtleBorderColor: Color
    let action: () -> Void

    @State private var isHovered = false

    private var isQuietZero: Bool { count == 0 && !isSelected }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 4) {
                    Image(systemName: systemImage)
                        .font(NetlasTheme.TypeScale.section)
                        .foregroundStyle(isQuietZero ? NetlasTheme.Text.tertiary : accent)
                    Spacer(minLength: 4)
                    if isSelected {
                        Text("筛选中")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(accent)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(accent.opacity(0.14), in: Capsule())
                    }
                }

                Spacer(minLength: 0)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text("\(count)")
                            .font(.system(size: 25, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(isQuietZero ? NetlasTheme.Text.tertiary : (count > 0 ? accent : Color.primary))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        if let subtitle {
                            Text(subtitle)
                                .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(.orange)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                    }

                    Text(title)
                        .font(NetlasTheme.TypeScale.bodySmallMedium)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .frame(maxWidth: .infinity, minHeight: 92, maxHeight: .infinity, alignment: .topLeading)
            .background {
                RoundedRectangle(cornerRadius: NetlasTheme.Radius.xl, style: .continuous)
                    .fill(isQuietZero ? AnyShapeStyle(NetlasTheme.Surface.surfaceSubtle) : cardSurfaceColor)
                    .overlay {
                        if isSelected {
                            RoundedRectangle(cornerRadius: NetlasTheme.Radius.xl, style: .continuous)
                                .fill(accent.opacity(0.09))
                        } else if isHovered {
                            RoundedRectangle(cornerRadius: NetlasTheme.Radius.xl, style: .continuous)
                                .fill(NetlasTheme.Surface.surfaceRaised)
                        }
                    }
            }
            .overlay {
                RoundedRectangle(cornerRadius: NetlasTheme.Radius.xl, style: .continuous)
                    .strokeBorder(
                        isSelected
                            ? NetlasTheme.Stroke.accent(accent)
                            : (isHovered ? NetlasTheme.Stroke.standard : subtleBorderColor),
                        lineWidth: isSelected ? 1.5 : 1
                    )
                    .opacity(isQuietZero ? 0.65 : 1)
            }
            .shadow(
                color: .black.opacity(isHovered ? 0.08 : 0.0),
                radius: isHovered ? 6 : 0,
                y: isHovered ? 2 : 0
            )
            .animation(NetlasTheme.Motion.hover, value: isHovered)
            .contentShape(RoundedRectangle(cornerRadius: NetlasTheme.Radius.xl, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}
