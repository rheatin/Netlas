import AppKit
import SwiftUI

/// 全局「操作记录」主视图：按天分组、多维筛选、字段级新旧值 Diff、事后批注与安全定向还原。
struct ActivityLogView: View {
    private enum EntryKindFilter: String, CaseIterable, Identifiable {
        case all
        case statutoryRisk
        case created
        case updated
        case deleted
        case revertAndUndo

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: return "全部"
            case .statutoryRisk: return "法定死线 / 高风险"
            case .created: return "新建"
            case .updated: return "修改"
            case .deleted: return "删除"
            case .revertAndUndo: return "还原与撤销"
            }
        }

        var systemImage: String? {
            switch self {
            case .all: return nil
            case .statutoryRisk: return "exclamationmark.triangle.fill"
            case .created: return "plus.circle"
            case .updated: return "pencil"
            case .deleted: return "trash"
            case .revertAndUndo: return "arrow.uturn.backward"
            }
        }
    }

    private enum ActorFilterSelection: Hashable {
        case human(UUID)
        case allAIDelegated
        case aiProfile(UUID, String)
    }

    private struct ActorFilterOption: Identifiable, Hashable {
        let actorID: UUID
        let displayName: String
        let roleTitle: String?
        let avatarColorHex: String
        let isSystem: Bool
        var id: UUID { actorID }
    }

    private struct AIRoleFilterOption: Identifiable, Hashable {
        let profileID: UUID
        let displayName: String
        let roleTitle: String
        let avatarColorHex: String
        var id: UUID { profileID }
    }

    private struct DaySection: Identifiable {
        let dayStart: Date
        let title: String
        let entries: [AuditLogEntry]
        var id: Date { dayStart }
    }

    private enum TimelineRow: Identifiable {
        case dayHeader(id: String, title: String, count: Int)
        case entry(AuditLogEntry)

        var id: String {
            switch self {
            case .dayHeader(let id, _, _): return id
            case .entry(let entry): return "entry-\(entry.id.uuidString)"
            }
        }
    }

    let store: AppStore

    @State private var searchText = ""
    @State private var selectedActorFilter: ActorFilterSelection?
    @State private var kindFilter: EntryKindFilter = .all
    @State private var showSystemSideEffects = false

    @State private var verificationResult: AuditChainVerificationResult?
    @State private var showIntegrityPopover = false
    @State private var exportFeedback: String?

    @State private var welcomeNameDraft = ""
    @State private var welcomeRoleDraft = ""

    @State private var revertTargetEntry: AuditLogEntry?
    @State private var highlightClearTask: Task<Void, Never>?

    private var effectiveProjectID: UUID? {
        store.activityFilterProjectID ?? store.focusedProjectID
    }

    private var hasScopedSidebarFilter: Bool {
        effectiveProjectID == nil
            && store.activityFilterEntityID == nil
            && (store.activeCaseGroup != nil || store.caseFilter.isActive)
    }

    private var hasActiveFilters: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || selectedActorFilter != nil
            || kindFilter != .all
            || store.activityFilterEntityID != nil
            || effectiveProjectID != nil
            || hasScopedSidebarFilter
    }

    private var actorOptions: [ActorFilterOption] {
        var map: [UUID: ActorFilterOption] = [:]
        for op in store.operatorStore.operators {
            map[op.id] = ActorFilterOption(
                actorID: op.id,
                displayName: op.displayName,
                roleTitle: op.roleTitle,
                avatarColorHex: op.avatarColorHex,
                isSystem: false
            )
        }
        for entry in store.auditStore.entries {
            if map[entry.actor.actorID] == nil {
                map[entry.actor.actorID] = ActorFilterOption(
                    actorID: entry.actor.actorID,
                    displayName: entry.actor.displayName,
                    roleTitle: entry.actor.roleTitle,
                    avatarColorHex: entry.actor.avatarColorHex,
                    isSystem: entry.actor.isSystem
                )
            }
        }
        return map.values.sorted { lhs, rhs in
            if lhs.isSystem != rhs.isSystem { return !lhs.isSystem }
            if lhs.actorID == store.operatorStore.currentOperatorID { return true }
            if rhs.actorID == store.operatorStore.currentOperatorID { return false }
            return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
        }
    }

    private var aiRoleFilterOptions: [AIRoleFilterOption] {
        var map: [UUID: AIRoleFilterOption] = [:]
        for role in store.aiProfileStore.roleProfiles {
            map[role.id] = AIRoleFilterOption(
                profileID: role.id,
                displayName: role.name,
                roleTitle: role.roleTitle,
                avatarColorHex: role.avatarColorHex
            )
        }
        for entry in store.auditStore.entries {
            if let delegated = entry.delegatedActor, map[delegated.profileID] == nil {
                map[delegated.profileID] = AIRoleFilterOption(
                    profileID: delegated.profileID,
                    displayName: delegated.displayName,
                    roleTitle: delegated.roleTitle,
                    avatarColorHex: delegated.avatarColorHex
                )
            }
        }
        return map.values.sorted { lhs, rhs in
            lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
        }
    }

    private var filteredEntries: [AuditLogEntry] {
        _ = store.auditStore.auditRevision
        let baseEntries: [AuditLogEntry]
        if let entityID = store.activityFilterEntityID {
            baseEntries = store.auditStore.entries(forEntityID: entityID)
        } else if let projectID = effectiveProjectID {
            baseEntries = store.auditStore.entries(forProjectID: projectID)
        } else if hasScopedSidebarFilter {
            let scopedIDs = Set(store.scopedProjects.map(\.id))
            baseEntries = store.auditStore.entries.filter { entry in
                entry.relatedProjectIDs.contains { scopedIDs.contains($0) }
            }
        } else {
            baseEntries = store.auditStore.entries
        }

        let trimmedQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines)

        return baseEntries.filter { entry in
            if let projectID = effectiveProjectID,
               store.activityFilterEntityID != nil,
               !entry.relatedProjectIDs.contains(projectID)
                && !entry.changes.contains(where: { $0.relatedProjectIDs.contains(projectID) || ($0.entityType == .project && $0.entityID == projectID) }) {
                return false
            }

            if let filter = selectedActorFilter {
                switch filter {
                case .human(let actorID):
                    if entry.actor.actorID != actorID { return false }
                case .allAIDelegated:
                    if entry.delegatedActor == nil { return false }
                case .aiProfile(let profileID, _):
                    if entry.delegatedActor?.profileID != profileID { return false }
                }
            }

            switch kindFilter {
            case .all:
                break
            case .statutoryRisk:
                if !entry.hasStatutoryRisk { return false }
            case .created:
                if !entry.changes.contains(where: { $0.changeKind == .created }) { return false }
            case .updated:
                if !entry.changes.contains(where: { $0.changeKind == .updated }) { return false }
            case .deleted:
                if !entry.changes.contains(where: { $0.changeKind == .deleted }) { return false }
            case .revertAndUndo:
                if ![.undo, .redo, .selectiveRevert].contains(entry.source) { return false }
            }

            if !trimmedQuery.isEmpty && !entryMatchesQuery(entry, query: trimmedQuery) {
                return false
            }
            return true
        }
    }

    private var groupedDaySections: [DaySection] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: filteredEntries) { entry in
            calendar.startOfDay(for: entry.recordedAt)
        }
        return grouped.keys
            .sorted(by: >)
            .map { dayStart in
                DaySection(
                    dayStart: dayStart,
                    title: formatDayHeader(dayStart, calendar: calendar),
                    entries: grouped[dayStart] ?? []
                )
            }
    }

    private var timelineRows: [TimelineRow] {
        var rows: [TimelineRow] = []
        for section in groupedDaySections {
            rows.append(
                .dayHeader(
                    id: "day-\(Int64(section.dayStart.timeIntervalSince1970))",
                    title: section.title,
                    count: section.entries.count
                )
            )
            for entry in section.entries {
                rows.append(.entry(entry))
            }
        }
        return rows
    }

    var body: some View {
        let rows = timelineRows

        return ZStack {
            WarmCanvasBackground()
                .ignoresSafeArea()

            ScrollViewReader { scrollProxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: NetlasTheme.Space.s12) {
                        headerSection

                        if let issue = store.auditStore.diskRecoveryIssue {
                            diskRecoveryBanner(issue: issue)
                        }

                        if !store.operatorStore.hasConfirmedIdentity {
                            firstTimeNamingCard
                        }

                        if effectiveProjectID != nil || store.activityFilterEntityID != nil || hasScopedSidebarFilter {
                            activeScopeChipsRow
                        }

                        filterControlsSection

                        if rows.isEmpty {
                            emptyStateCard
                        } else {
                            ForEach(rows) { row in
                                switch row {
                                case .dayHeader(_, let title, let count):
                                    HStack(spacing: NetlasTheme.Space.s8) {
                                        Text(title)
                                            .font(NetlasTheme.TypeScale.bodySemibold)
                                            .foregroundStyle(NetlasTheme.Text.secondary)
                                        NetlasPill(
                                            text: "\(count) 条",
                                            style: .subtle,
                                            size: .compact,
                                            numeric: true
                                        )
                                        Spacer()
                                    }
                                    .padding(.top, NetlasTheme.Space.s8)

                                case .entry(let entry):
                                    ActivityLogEntryCard(
                                        store: store,
                                        entry: entry,
                                        showSystemSideEffects: showSystemSideEffects,
                                        isAllCasesScope: effectiveProjectID == nil,
                                        isHighlighted: store.activityHighlightEntryID == entry.id,
                                        onRequestRevert: { revertTargetEntry = entry }
                                    )
                                    .id("entry-\(entry.id.uuidString)")
                                }
                            }
                        }
                    }
                    .frame(maxWidth: 960, alignment: .leading)
                    .padding(.horizontal, 28)
                    .padding(.top, NetlasTheme.Layout.floatingToolbarHeight + NetlasTheme.Space.s8)
                    .padding(.bottom, 72)
                    .frame(maxWidth: .infinity)
                    .inspectorTrailingPadding(isOpen: store.isInspectorOpen)
                }
                .onAppear {
                    store.sealPendingAuditTransaction()
                    refreshIntegrity()
                    syncWelcomeDrafts()
                    if let highlightID = store.activityHighlightEntryID {
                        DispatchQueue.main.async {
                            withAnimation(.easeOut(duration: 0.2)) {
                                scrollProxy.scrollTo("entry-\(highlightID.uuidString)", anchor: .center)
                            }
                        }
                        scheduleHighlightAutoClear()
                    }
                }
                .onDisappear {
                    clearHighlight()
                }
                .onChange(of: store.activityHighlightEntryID) { _, highlightID in
                    guard let highlightID else {
                        highlightClearTask?.cancel()
                        highlightClearTask = nil
                        return
                    }
                    DispatchQueue.main.async {
                        withAnimation(.easeOut(duration: 0.2)) {
                            scrollProxy.scrollTo("entry-\(highlightID.uuidString)", anchor: .center)
                        }
                    }
                    scheduleHighlightAutoClear()
                }
                .onChange(of: store.activityNavigationToken) { _, _ in
                    searchText = ""
                    selectedActorFilter = nil
                    kindFilter = .all
                    if let highlightID = store.activityHighlightEntryID {
                        DispatchQueue.main.async {
                            withAnimation(.easeOut(duration: 0.2)) {
                                scrollProxy.scrollTo("entry-\(highlightID.uuidString)", anchor: .center)
                            }
                        }
                        scheduleHighlightAutoClear()
                    }
                }
            }
        }
        .netlasTopToolbarFeather()
        .navigationTitle("")
        .onChange(of: store.auditStore.auditRevision) { _, _ in
            refreshIntegrity()
        }
        .onChange(of: store.operatorStore.currentOperator) { _, _ in
            syncWelcomeDrafts()
        }
        .sheet(item: $revertTargetEntry) { entry in
            SelectiveRevertConfirmSheet(store: store, entry: entry)
        }
    }

    // MARK: - Header & Integrity Shield

    private var headerTitleAndSubtitle: (title: String, subtitle: String) {
        if let entityID = store.activityFilterEntityID {
            let entityLabel = resolveEntityLabel(for: entityID)
            let subtitle: String
            if let projectID = effectiveProjectID {
                subtitle = "所属\(store.vocabulary.projectNoun)：\(resolveProjectName(for: projectID)) · 仅展示当前对象的历史变动"
            } else {
                subtitle = "仅展示当前对象的历史变动"
            }
            return ("\(entityLabel) · 操作记录", subtitle)
        }
        if let projectID = effectiveProjectID {
            let projectName = resolveProjectName(for: projectID)
            return (
                "\(projectName) · 操作记录",
                "仅展示本\(store.vocabulary.projectNoun)及其节点的历史变动"
            )
        }
        if hasScopedSidebarFilter {
            let scopeTitle = store.activeCaseGroup?.name
                ?? "已筛选 \(store.scopedProjects.count) 个\(store.vocabulary.projectNoun)"
            return (
                "操作记录 · \(scopeTitle)",
                "当前范围内的变动自动留痕 · 支持按人按案筛选、补充变更事由与定向还原"
            )
        }
        return (
            "操作记录",
            "全库每一次变动自动留痕 · 支持按人按案筛选、补充变更事由与定向还原"
        )
    }

    private var headerSection: some View {
        let headerMeta = headerTitleAndSubtitle
        let titleBlock = VStack(alignment: .leading, spacing: NetlasTheme.Space.s4) {
            Text(headerMeta.title)
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(NetlasTheme.Text.primary)
                .lineLimit(2)
                .truncationMode(.tail)
            Text(headerMeta.subtitle)
                .font(NetlasTheme.TypeScale.body)
                .foregroundStyle(NetlasTheme.Text.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }

        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 14) {
                titleBlock
                    .frame(minWidth: 260, maxWidth: .infinity, alignment: .leading)

                integrityShieldPill
            }

            VStack(alignment: .leading, spacing: 10) {
                titleBlock
                integrityShieldPill
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func diskRecoveryBanner(issue: String) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(NetlasTheme.Semantic.warning.foreground)

            Text(issue)
                .font(NetlasTheme.TypeScale.bodySmallMedium)
                .foregroundStyle(NetlasTheme.Text.primary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 8)

            Button("打开备份目录") {
                store.openBackupsFolder()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button("知道了") {
                store.auditStore.dismissDiskRecoveryIssue()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            NetlasTheme.Semantic.warning.background,
            in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.lg, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: NetlasTheme.Radius.lg, style: .continuous)
                .strokeBorder(NetlasTheme.Semantic.warning.border, lineWidth: 1)
        }
    }

    private var integrityShieldPill: some View {
        let verification = verificationResult ?? store.verifyAuditIntegrity()
        let isValid = verification.isValid
        let tint: Color = isValid ? .teal : NetlasTheme.Semantic.overdue.foreground

        return Button {
            refreshIntegrity()
            exportFeedback = nil
            showIntegrityPopover.toggle()
        } label: {
            HStack(spacing: NetlasTheme.Space.s6) {
                Image(systemName: isValid ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                    .foregroundStyle(tint)

                if isValid {
                    Text("哈希链完整 · \(store.auditStore.entries.count) 条")
                        .font(NetlasTheme.TypeScale.bodySmallSemibold)
                        .monospacedDigit()
                        .foregroundStyle(NetlasTheme.Text.primary)
                        .lineLimit(1)
                } else {
                    Text("完整性校验异常（#\(verification.firstBrokenSequence ?? 0)）")
                        .font(NetlasTheme.TypeScale.bodySmallSemibold)
                        .monospacedDigit()
                        .foregroundStyle(NetlasTheme.Semantic.overdue.foreground)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, NetlasTheme.Space.s6)
            .fixedSize(horizontal: true, vertical: false)
            .background(NetlasTheme.Surface.surfaceRaised, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(tint.opacity(0.32), lineWidth: 1)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .popover(isPresented: $showIntegrityPopover, arrowEdge: .bottom) {
            integrityDetailsPopover(verification: verification)
        }
    }

    private func integrityDetailsPopover(verification: AuditChainVerificationResult) -> some View {
        let fileSizeText = ByteCountFormatter.string(
            fromByteCount: store.auditStore.logFileSizeBytes,
            countStyle: .file
        )
        return VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: NetlasTheme.Space.s8) {
                Image(systemName: verification.isValid ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                    .font(NetlasTheme.TypeScale.section)
                    .foregroundStyle(verification.isValid ? Color.teal : NetlasTheme.Semantic.overdue.foreground)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verification.isValid ? "SHA-256 链式校验通过" : "审计链完整性异常")
                        .font(NetlasTheme.TypeScale.bodySemibold)
                    if let reason = verification.failureReason {
                        Text(reason)
                            .font(NetlasTheme.TypeScale.captionRegular)
                            .foregroundStyle(NetlasTheme.Semantic.overdue.foreground)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("所有记录序号、载荷承诺与前置哈希均连续一致")
                            .font(NetlasTheme.TypeScale.captionRegular)
                            .foregroundStyle(NetlasTheme.Text.secondary)
                    }
                }
            }

            Divider()

            VStack(spacing: NetlasTheme.Space.s6) {
                integrityStatRow("已校验链式记录", value: "\(verification.verifiedRecordCount) 条")
                integrityStatRow("当前活跃条目", value: "\(verification.activeEntryCount) 条")
                integrityStatRow("已脱敏抹除条目", value: "\(verification.redactedEntryCount) 条")
                if let prunedSeq = verification.prunedThroughSequence {
                    integrityStatRow("检查点归档起点", value: "序号 #\(prunedSeq)（累计裁剪 \(store.auditStore.prunedEntryCountTotal) 条）")
                }
                integrityStatRow("日志文件体积", value: fileSizeText)
            }

            if let exportFeedback {
                Text(exportFeedback)
                    .font(NetlasTheme.TypeScale.captionRegular)
                    .foregroundStyle(NetlasTheme.Text.secondary)
            }

            Divider()

            VStack(alignment: .leading, spacing: NetlasTheme.Space.s8) {
                if hasActiveFilters {
                    HStack(spacing: NetlasTheme.Space.s8) {
                        Button("导出当前筛选范围（\(filteredEntries.count) 条）…") {
                            exportAuditJSON(entries: filteredEntries)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(filteredEntries.isEmpty)

                        Button("导出全库（\(store.auditStore.entries.count) 条）…") {
                            exportAuditJSON(entries: nil)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(store.auditStore.entries.isEmpty)
                    }

                    Button("在 Finder 中显示日志") {
                        revealLogFileInFinder()
                    }
                    .controlSize(.small)
                } else {
                    HStack(spacing: NetlasTheme.Space.s8) {
                        Button("在 Finder 中显示日志") {
                            revealLogFileInFinder()
                        }
                        .controlSize(.small)

                        Button("导出 JSON 审计报告（\(store.auditStore.entries.count) 条）…") {
                            exportAuditJSON(entries: nil)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(store.auditStore.entries.isEmpty)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 368)
    }

    private func revealLogFileInFinder() {
        if let url = store.auditStore.logFileURL,
           FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            store.openBackupsFolder()
        }
    }

    private func exportAuditJSON(entries: [AuditLogEntry]?) {
        do {
            let json = try store.auditStore.exportEntriesJSON(
                entries: entries,
                includeInternalSnapshots: false
            )
            if let url = ExportService.exportAuditLogJSON(json) {
                exportFeedback = "已导出：\(url.lastPathComponent)"
                store.showFeedback(
                    icon: "checkmark.circle.fill",
                    tint: NetlasTheme.Semantic.success.foreground,
                    message: "已导出审计报告：\(url.lastPathComponent)",
                    canUndo: false,
                    duration: 3.0
                )
            }
        } catch {
            exportFeedback = "导出失败：\(error.localizedDescription)"
        }
    }

    private func integrityStatRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title)
                .font(NetlasTheme.TypeScale.captionRegular)
                .foregroundStyle(NetlasTheme.Text.secondary)
            Spacer()
            Text(value)
                .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(NetlasTheme.Text.primary)
        }
    }

    // MARK: - First-Time Naming Card

    private var firstTimeNamingCard: some View {
        let current = store.operatorStore.currentOperator
        return HStack(alignment: .top, spacing: NetlasTheme.Space.s12) {
            OperatorAvatarBadge(
                initials: OperatorIdentity.makeInitials(
                    from: welcomeNameDraft.trimmedNonEmpty ?? current.displayName
                ),
                colorHex: current.avatarColorHex,
                size: 32
            )
            .padding(.top, 2)

            VStack(alignment: .leading, spacing: NetlasTheme.Space.s8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("设置你的操作署名")
                        .font(NetlasTheme.TypeScale.bodySemibold)
                        .foregroundStyle(NetlasTheme.Text.primary)
                    Text("当前默认使用「\(current.displayName)」记录操作。未来多人协作或交接复盘时，可清晰区分是谁修改了期限与案情。")
                        .font(NetlasTheme.TypeScale.bodySmall)
                        .foregroundStyle(NetlasTheme.Text.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: NetlasTheme.Space.s8) {
                        TextField("你的姓名或称呼", text: $welcomeNameDraft)
                            .textFieldStyle(.roundedBorder)
                            .font(NetlasTheme.TypeScale.bodySmall)
                            .frame(minWidth: 120, idealWidth: 140, maxWidth: 180)
                            .onSubmit { confirmWelcomeIdentity() }

                        TextField("职务（选填）", text: $welcomeRoleDraft)
                            .textFieldStyle(.roundedBorder)
                            .font(NetlasTheme.TypeScale.bodySmall)
                            .frame(minWidth: 100, idealWidth: 110, maxWidth: 140)
                            .onSubmit { confirmWelcomeIdentity() }

                        welcomeRoleMenu
                        welcomeConfirmButton
                    }

                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: NetlasTheme.Space.s8) {
                            TextField("你的姓名或称呼", text: $welcomeNameDraft)
                                .textFieldStyle(.roundedBorder)
                                .font(NetlasTheme.TypeScale.bodySmall)
                                .frame(maxWidth: 200)
                                .onSubmit { confirmWelcomeIdentity() }

                            TextField("职务（选填）", text: $welcomeRoleDraft)
                                .textFieldStyle(.roundedBorder)
                                .font(NetlasTheme.TypeScale.bodySmall)
                                .frame(maxWidth: 160)
                                .onSubmit { confirmWelcomeIdentity() }
                        }

                        HStack(spacing: NetlasTheme.Space.s8) {
                            welcomeRoleMenu
                            welcomeConfirmButton
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            NetlasTheme.Semantic.warning.background,
            in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.lg, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: NetlasTheme.Radius.lg, style: .continuous)
                .strokeBorder(NetlasTheme.Semantic.warning.border, lineWidth: 1)
        }
    }

    private var welcomeRoleMenu: some View {
        Menu {
            Button("不填职务") { welcomeRoleDraft = "" }
            Divider()
            ForEach(OperatorIdentity.roleSuggestions(for: store.data.workspaceTemplate), id: \.self) { role in
                Button(role) { welcomeRoleDraft = role }
            }
        } label: {
            Text("常用")
                .font(NetlasTheme.TypeScale.caption)
        }
        .controlSize(.small)
        .fixedSize()
    }

    private var welcomeConfirmButton: some View {
        Button("确认使用") {
            confirmWelcomeIdentity()
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .fixedSize()
        .disabled(welcomeNameDraft.trimmedNonEmpty == nil)
    }

    // MARK: - Scope & Filter Bar

    private var activeScopeChipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: NetlasTheme.Space.s8) {
                if let entityID = store.activityFilterEntityID {
                    let entityLabel = resolveEntityLabel(for: entityID)
                    scopeChip(
                        icon: "scope",
                        title: "仅看当前对象：\(entityLabel)",
                        clearTitle: "×"
                    ) {
                        store.activityFilterEntityID = nil
                        store.activityHighlightEntryID = nil
                    }
                }

                if let projectID = effectiveProjectID {
                    let projectName = resolveProjectName(for: projectID)
                    scopeChip(
                        icon: "folder.fill",
                        title: "所属\(store.vocabulary.projectNoun)：\(projectName)",
                        clearTitle: "× 查看全库"
                    ) {
                        resetToFullRepositoryScope()
                    }
                } else if hasScopedSidebarFilter {
                    let groupName = store.activeCaseGroup?.name
                    let scopeLabel = groupName ?? "已筛选 \(store.scopedProjects.count) 个\(store.vocabulary.projectNoun)"
                    scopeChip(
                        icon: groupName != nil ? "folder.fill" : "line.3.horizontal.decrease.circle.fill",
                        title: "当前范围：\(scopeLabel)",
                        clearTitle: "× 查看全库"
                    ) {
                        resetToFullRepositoryScope()
                    }
                }
            }
        }
    }

    private func scopeChip(
        icon: String,
        title: String,
        clearTitle: String,
        onClear: @escaping () -> Void
    ) -> some View {
        HStack(spacing: NetlasTheme.Space.s6) {
            Image(systemName: icon)
                .font(NetlasTheme.TypeScale.caption)
                .foregroundStyle(Color.accentColor)
            Text(title)
                .font(NetlasTheme.TypeScale.bodySmallMedium)
                .foregroundStyle(NetlasTheme.Text.primary)
                .lineLimit(1)
            Button(clearTitle, action: onClear)
                .buttonStyle(.plain)
                .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                .foregroundStyle(Color.accentColor)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.accentColor.opacity(0.11), in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(NetlasTheme.Stroke.accent(Color.accentColor), lineWidth: 1)
        }
    }

    private func searchFieldCapsule(minWidth: CGFloat?) -> some View {
        HStack(spacing: NetlasTheme.Space.s6) {
            Image(systemName: "magnifyingglass")
                .font(NetlasTheme.TypeScale.bodySmall)
                .foregroundStyle(NetlasTheme.Text.secondary)

            TextField(
                "搜索变动摘要、字段新旧值、案件、节点、操作人或变更事由…",
                text: Binding(
                    get: { searchText },
                    set: { newValue in
                        if searchText != newValue {
                            searchText = newValue
                            clearHighlight()
                        }
                    }
                )
            )
            .textFieldStyle(.plain)
            .font(NetlasTheme.TypeScale.body)

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                    clearHighlight()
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
        .padding(.vertical, NetlasTheme.Space.s6)
        .frame(minWidth: minWidth, idealWidth: minWidth, maxWidth: .infinity)
        .background(NetlasTheme.Surface.input, in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 1)
        }
    }

    private var filterMenusRow: some View {
        HStack(spacing: NetlasTheme.Space.s8) {
            actorFilterMenu

            caseFilterMenu

            CapsuleFilterToggle(
                title: "显示系统联动明细",
                leadingSystemImage: "gearshape.2",
                isActive: showSystemSideEffects
            ) {
                showSystemSideEffects.toggle()
            }
            .help("展开自动触发的联动提醒与提醒推迟/确认等次要系统明细")
        }
    }

    private var filterControlsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: NetlasTheme.Space.s8) {
                    searchFieldCapsule(minWidth: 200)
                    filterMenusRow
                }

                VStack(alignment: .leading, spacing: NetlasTheme.Space.s8) {
                    searchFieldCapsule(minWidth: nil)
                    ScrollView(.horizontal, showsIndicators: false) {
                        filterMenusRow
                    }
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: NetlasTheme.Space.s6) {
                    ForEach(EntryKindFilter.allCases) { filter in
                        let isStatutory = filter == .statutoryRisk
                        CapsuleFilterToggle(
                            title: filter.title,
                            leadingSystemImage: filter.systemImage,
                            isActive: kindFilter == filter,
                            accentColor: isStatutory ? NetlasTheme.Semantic.warning.foreground : .accentColor,
                            iconColor: isStatutory ? NetlasTheme.Semantic.warning.foreground : nil
                        ) {
                            kindFilter = filter
                            clearHighlight()
                        }
                    }

                    if hasActiveFilters {
                        Button("重置全部筛选") {
                            clearAllFilters()
                        }
                        .buttonStyle(NetlasInteractiveButtonStyle(
                            role: .ghost,
                            shape: .roundedRect(NetlasTheme.Radius.sm),
                            horizontalPadding: NetlasTheme.Space.s6,
                            verticalPadding: NetlasTheme.Space.s2
                        ))
                        .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.leading, NetlasTheme.Space.s4)
                    }
                }
            }
        }
    }

    private var actorFilterMenu: some View {
        let menuTitle: String
        let menuIcon: String
        switch selectedActorFilter {
        case .none:
            menuTitle = "全部操作人"
            menuIcon = "person.2"
        case .human(let id):
            menuTitle = actorOptions.first(where: { $0.actorID == id })?.displayName ?? "指定操作人"
            menuIcon = "person.fill"
        case .allAIDelegated:
            menuTitle = "全部 AI 辅助记录"
            menuIcon = "sparkles"
        case .aiProfile(let id, let fallbackName):
            menuTitle = aiRoleFilterOptions.first(where: { $0.profileID == id })?.displayName ?? fallbackName
            menuIcon = "sparkles"
        }

        return CapsuleMenuButton(
            title: menuTitle,
            leadingSystemImage: menuIcon,
            isActive: selectedActorFilter != nil,
            maxTextWidth: 140,
            popoverMinWidth: 220,
            popoverMaxWidth: 280
        ) { dismiss in
            Button {
                selectedActorFilter = nil
                clearHighlight()
                dismiss()
            } label: {
                HStack(spacing: NetlasTheme.Space.s8) {
                    Image(systemName: "person.2")
                        .font(NetlasTheme.TypeScale.caption)
                        .foregroundStyle(NetlasTheme.Text.secondary)
                        .frame(width: 18)
                    Text("全部操作人")
                        .font(NetlasTheme.TypeScale.bodySmall)
                    Spacer()
                    if selectedActorFilter == nil {
                        Image(systemName: "checkmark")
                            .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .padding(.horizontal, NetlasTheme.Space.s8)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Divider().padding(.vertical, 2)

            ForEach(actorOptions) { option in
                Button {
                    selectedActorFilter = .human(option.actorID)
                    clearHighlight()
                    dismiss()
                } label: {
                    HStack(spacing: NetlasTheme.Space.s8) {
                        OperatorAvatarBadge(
                            initials: option.isSystem ? "系" : OperatorIdentity.makeInitials(from: option.displayName),
                            colorHex: option.avatarColorHex,
                            isSystem: option.isSystem,
                            size: 16
                        )
                        Text(option.displayName)
                            .font(NetlasTheme.TypeScale.bodySmall)
                            .lineLimit(1)
                        if let role = option.roleTitle?.trimmedNonEmpty {
                            Text(role)
                                .font(NetlasTheme.TypeScale.captionCompact)
                                .foregroundStyle(NetlasTheme.Text.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        if selectedActorFilter == .human(option.actorID) {
                            Image(systemName: "checkmark")
                                .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .padding(.horizontal, NetlasTheme.Space.s8)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Divider().padding(.vertical, 2)

            Text("AI 辅助署名")
                .font(NetlasTheme.TypeScale.captionCompact)
                .foregroundStyle(NetlasTheme.Text.tertiary)
                .padding(.horizontal, NetlasTheme.Space.s8)
                .padding(.top, 2)
                .padding(.bottom, 2)

            Button {
                selectedActorFilter = .allAIDelegated
                clearHighlight()
                dismiss()
            } label: {
                HStack(spacing: NetlasTheme.Space.s8) {
                    Image(systemName: "sparkles")
                        .font(NetlasTheme.TypeScale.caption)
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 18)
                    Text("全部 AI 辅助记录")
                        .font(NetlasTheme.TypeScale.bodySmall)
                    Spacer()
                    if selectedActorFilter == .allAIDelegated {
                        Image(systemName: "checkmark")
                            .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .padding(.horizontal, NetlasTheme.Space.s8)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            ForEach(aiRoleFilterOptions) { aiRole in
                let targetFilter = ActorFilterSelection.aiProfile(aiRole.profileID, aiRole.displayName)
                Button {
                    selectedActorFilter = targetFilter
                    clearHighlight()
                    dismiss()
                } label: {
                    HStack(spacing: NetlasTheme.Space.s8) {
                        ZStack {
                            Circle()
                                .fill(operatorAvatarColor(hex: aiRole.avatarColorHex).opacity(0.18))
                            Image(systemName: "sparkles")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(operatorAvatarColor(hex: aiRole.avatarColorHex))
                        }
                        .frame(width: 16, height: 16)
                        Text(aiRole.displayName)
                            .font(NetlasTheme.TypeScale.bodySmall)
                            .lineLimit(1)
                        if let title = aiRole.roleTitle.trimmedNonEmpty {
                            Text(title)
                                .font(NetlasTheme.TypeScale.captionCompact)
                                .foregroundStyle(NetlasTheme.Text.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        if case .aiProfile(let selectedID, _) = selectedActorFilter, selectedID == aiRole.profileID {
                            Image(systemName: "checkmark")
                                .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .padding(.horizontal, NetlasTheme.Space.s8)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private enum CaseFilterSelection: Hashable {
        case all
        case project(UUID)
    }

    private var caseFilterMenu: some View {
        let _ = store.auditStore.auditRevision
        let liveActive = store.data.projects.filter { !$0.isArchived }
        let liveArchived = store.data.projects.filter(\.isArchived)
        let liveIDs = Set(store.data.projects.map(\.id))
        let historical = store.auditStore.redactableHistoricalProjects(excludingLiveProjectIDs: liveIDs)
        let selectedLabel = effectiveProjectID.map { resolveProjectName(for: $0) }
            ?? "全部\(store.vocabulary.projectNoun)"
        let currentSelection: CaseFilterSelection = effectiveProjectID.map { .project($0) } ?? .all

        var items: [SearchablePickerItem<CaseFilterSelection>] = [
            SearchablePickerItem(
                id: .all,
                title: "全部\(store.vocabulary.projectNoun)",
                systemImage: "square.stack.3d.up"
            )
        ]

        func projectMetaSubtitle(_ project: Project) -> String? {
            let parts: [String] = [
                project.archiveNumber.trimmedNonEmpty.map { "档 \($0)" },
                project.effectiveCaseNumber,
                project.effectiveCourt,
                project.businessProject.trimmedNonEmpty,
            ].compactMap { $0 }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }

        func projectSearchTokens(_ project: Project) -> [String] {
            [
                project.archiveNumber,
                project.effectiveCaseNumber,
                project.effectiveCourt,
                project.businessProject,
            ].compactMap(\.trimmedNonEmpty) + project.allCaseNumbers + project.allCourts
        }

        for project in liveActive {
            items.append(SearchablePickerItem(
                id: .project(project.id),
                title: project.name,
                subtitle: projectMetaSubtitle(project),
                sectionTitle: store.vocabulary.activeProjectsTitle,
                badgeColor: project.displayColor,
                searchTokens: projectSearchTokens(project)
            ))
        }

        for project in liveArchived {
            items.append(SearchablePickerItem(
                id: .project(project.id),
                title: project.name,
                subtitle: projectMetaSubtitle(project),
                trailingText: "已归档",
                sectionTitle: store.vocabulary.archivedProjectsTitle,
                systemImage: "archivebox",
                iconColor: project.displayColor.opacity(0.75),
                searchTokens: projectSearchTokens(project)
            ))
        }

        for item in historical {
            items.append(SearchablePickerItem(
                id: .project(item.id),
                title: item.name,
                trailingText: "历史",
                sectionTitle: "已删除的历史\(store.vocabulary.projectNoun)",
                systemImage: "clock.arrow.circlepath",
                iconColor: .secondary
            ))
        }

        let archivedIDs = Set(liveArchived.map(\.id))
        let liveProjectIDSet = liveIDs

        return SearchableCapsulePickerButton(
            title: selectedLabel,
            leadingSystemImage: effectiveProjectID == nil ? "folder" : "folder.fill",
            isActive: effectiveProjectID != nil,
            maxTextWidth: 140,
            popoverWidth: 310,
            popoverMaxHeight: 320,
            items: items,
            selectedID: currentSelection,
            searchPlaceholder: "搜索\(store.vocabulary.projectNoun)名称、档案号、案号或历史记录…",
            emptyText: "未找到匹配的\(store.vocabulary.projectNoun)"
        ) { selection in
            switch selection {
            case .all:
                resetToFullRepositoryScope()
            case .project(let projectID):
                if store.activityFilterProjectID != projectID {
                    store.activityFilterEntityID = nil
                    clearHighlight()
                }
                store.activityFilterProjectID = projectID
                if archivedIDs.contains(projectID) && !store.showArchivedProjects {
                    store.showArchivedProjects = true
                }
                if liveProjectIDSet.contains(projectID) {
                    store.focusSingleCase(projectID)
                } else if store.focusedProjectID != nil {
                    store.clearCaseFocus()
                }
                store.activityFilterProjectID = projectID
            }
        }
    }

    // MARK: - Empty State

    private var emptyStateCard: some View {
        let isStoreEmpty = store.auditStore.entries.isEmpty
        return ContentUnavailableView {
            Label(
                isStoreEmpty ? "暂无任何操作记录" : "没有符合当前筛选条件的操作记录",
                systemImage: isStoreEmpty ? "clock.arrow.circlepath" : "line.3.horizontal.decrease.circle"
            )
        } description: {
            Text(
                isStoreEmpty
                    ? "当你新建或修改\(store.vocabulary.projectNoun)、节点、期限后，每次变动都会自动记录在这里"
                    : "可尝试放宽时间/类型条件、更换搜索关键词或切换到查看全库记录。"
            )
        } actions: {
            if !isStoreEmpty && hasActiveFilters {
                Button("清除筛选") {
                    clearAllFilters()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .background(
            NetlasTheme.Surface.surface,
            in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.lg, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: NetlasTheme.Radius.lg, style: .continuous)
                .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
        }
    }

    // MARK: - Helpers

    private func refreshIntegrity() {
        verificationResult = store.verifyAuditIntegrity()
    }

    private func syncWelcomeDrafts() {
        welcomeNameDraft = store.operatorStore.currentOperator.displayName
        welcomeRoleDraft = store.operatorStore.currentOperator.roleTitle ?? ""
    }

    private func scheduleHighlightAutoClear() {
        highlightClearTask?.cancel()
        highlightClearTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            store.activityHighlightEntryID = nil
        }
    }

    private func clearHighlight() {
        highlightClearTask?.cancel()
        highlightClearTask = nil
        if store.activityHighlightEntryID != nil {
            store.activityHighlightEntryID = nil
        }
    }

    private func confirmWelcomeIdentity() {
        guard let trimmed = welcomeNameDraft.trimmedNonEmpty else { return }
        _ = store.operatorStore.renameCurrentOperator(
            displayName: trimmed,
            roleTitle: welcomeRoleDraft.trimmedNonEmpty
        )
    }

    private func resetToFullRepositoryScope() {
        store.activityFilterProjectID = nil
        store.activityFilterEntityID = nil
        clearHighlight()
        store.clearCaseFocus()
        if store.caseFilter.isActive {
            store.resetCaseFilter()
        }
    }

    private func clearAllFilters() {
        searchText = ""
        selectedActorFilter = nil
        kindFilter = .all
        resetToFullRepositoryScope()
    }

    private func resolveProjectName(for id: UUID) -> String {
        if let live = store.project(with: id) {
            return live.name
        }
        for entry in store.auditStore.entries(forProjectID: id) {
            if let snap = entry.changes.first(where: { $0.entityType == .project && $0.entityID == id })?.entityTitleSnapshot {
                return snap
            }
            if let snap = entry.changes.first(where: { $0.relatedProjectIDs.contains(id) })?.projectNameSnapshot {
                return snap
            }
        }
        return "历史\(store.vocabulary.projectNoun)"
    }

    private func resolveEntityLabel(for id: UUID) -> String {
        if let node = store.node(with: id) { return node.title }
        if let project = store.project(with: id) { return project.name }
        if let person = store.person(id: id) { return person.name }
        if let first = store.auditStore.entries(forEntityID: id, limit: 1).first,
           let change = first.changes.first(where: { $0.entityID == id }) {
            return change.entityTitleSnapshot
        }
        return "历史对象"
    }

    private func entryMatchesQuery(_ entry: AuditLogEntry, query: String) -> Bool {
        if entry.summary.localizedCaseInsensitiveContains(query) { return true }
        if let detail = entry.detailNote, detail.localizedCaseInsensitiveContains(query) { return true }
        let resolvedActor = resolvedAuditActor(for: entry.actor, in: store.operatorStore)
        if resolvedActor.displayName.localizedCaseInsensitiveContains(query) { return true }
        if entry.actor.displayName.localizedCaseInsensitiveContains(query) { return true }
        if let liveRole = resolvedActor.roleTitle, liveRole.localizedCaseInsensitiveContains(query) { return true }
        if let snapRole = entry.actor.roleTitle, snapRole.localizedCaseInsensitiveContains(query) { return true }
        if let delegated = entry.delegatedActor {
            if delegated.displayName.localizedCaseInsensitiveContains(query) { return true }
            if delegated.roleTitle.localizedCaseInsensitiveContains(query) { return true }
            if delegated.modelIdentifier.localizedCaseInsensitiveContains(query) { return true }
            if delegated.providerKind.localizedCaseInsensitiveContains(query) { return true }
        }
        if entry.source.label.localizedCaseInsensitiveContains(query) { return true }
        for ann in entry.annotations {
            let resolvedAuthor = resolvedAuditActor(for: ann.author, in: store.operatorStore)
            if ann.note.localizedCaseInsensitiveContains(query)
                || resolvedAuthor.displayName.localizedCaseInsensitiveContains(query)
                || ann.author.displayName.localizedCaseInsensitiveContains(query) {
                return true
            }
        }
        for change in entry.changes {
            if change.entityTitleSnapshot.localizedCaseInsensitiveContains(query) { return true }
            if let proj = change.projectNameSnapshot, proj.localizedCaseInsensitiveContains(query) { return true }
            for field in change.fieldChanges {
                if field.fieldLabel.localizedCaseInsensitiveContains(query) { return true }
                if let oldV = field.oldValue, oldV.localizedCaseInsensitiveContains(query) { return true }
                if let newV = field.newValue, newV.localizedCaseInsensitiveContains(query) { return true }
            }
        }
        return false
    }

    private func formatDayHeader(_ dayStart: Date, calendar: Calendar) -> String {
        if calendar.isDateInToday(dayStart) { return "今天" }
        if calendar.isDateInYesterday(dayStart) { return "昨天" }
        return Self.dayHeaderFormatter.string(from: dayStart)
    }

    private static let dayHeaderFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月d日 EEEE"
        return formatter
    }()
}

// MARK: - Entry Card

private struct ActivityLogEntryCard: View {
    let store: AppStore
    let entry: AuditLogEntry
    let showSystemSideEffects: Bool
    let isAllCasesScope: Bool
    let isHighlighted: Bool
    let onRequestRevert: () -> Void

    @State private var showAllEntities = false
    @State private var expandLocalSystemDetails = false
    @State private var isComposingAnnotation = false
    @State private var annotationDraft = ""
    @FocusState private var isAnnotationInputFocused: Bool

    private var visibleChanges: [AuditEntityChange] {
        (showSystemSideEffects || expandLocalSystemDetails) ? entry.changes : entry.primaryChanges
    }

    private var resolvedActor: (displayName: String, roleTitle: String?, avatarColorHex: String, initials: String, historicalNameIfRenamed: String?) {
        resolvedAuditActor(for: entry.actor, in: store.operatorStore)
    }

    private var liveJumpNodes: [Node] {
        var result: [Node] = []
        var seen: Set<UUID> = []
        for change in entry.changes where change.entityType == .node {
            if seen.insert(change.entityID).inserted,
               let live = store.node(with: change.entityID) {
                result.append(live)
                if result.count >= 2 { break }
            }
        }
        return result
    }

    private var liveJumpProjects: [Project] {
        var result: [Project] = []
        var seen: Set<UUID> = []
        for pid in entry.relatedProjectIDs {
            if seen.insert(pid).inserted,
               let live = store.project(with: pid) {
                result.append(live)
                if result.count >= 2 { break }
            }
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerRow
            summaryAndJumpRow

            if entry.isRedacted {
                redactedBanner
            } else if !visibleChanges.isEmpty {
                diffBlock
                if !showSystemSideEffects && expandLocalSystemDetails && entry.primaryChanges.isEmpty {
                    Button {
                        withAnimation(NetlasTheme.Motion.snap) {
                            expandLocalSystemDetails = false
                        }
                    } label: {
                        Text("收起系统联动明细 ▴")
                            .font(NetlasTheme.TypeScale.caption)
                            .foregroundStyle(NetlasTheme.Text.secondary)
                    }
                    .buttonStyle(.plain)
                }
            } else if !entry.systemSideEffectChanges.isEmpty {
                Button {
                    withAnimation(NetlasTheme.Motion.snap) {
                        expandLocalSystemDetails = true
                    }
                } label: {
                    Text("含 \(entry.systemSideEffectChanges.count) 项提醒/系统联动明细（点击展开）")
                        .font(NetlasTheme.TypeScale.caption)
                        .foregroundStyle(NetlasTheme.Text.secondary)
                }
                .buttonStyle(.plain)
            }

            if !entry.annotations.isEmpty {
                annotationsBlock
            }

            if isComposingAnnotation {
                annotationComposerRow
            } else if !entry.isRedacted || entry.canAttemptRevert {
                actionFooterRow
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            NetlasTheme.Surface.surface,
            in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.lg, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: NetlasTheme.Radius.lg, style: .continuous)
                .strokeBorder(
                    isHighlighted
                        ? NetlasTheme.Stroke.accent(Color.accentColor)
                        : NetlasTheme.Stroke.subtle,
                    lineWidth: isHighlighted ? 1.5 : 0.75
                )
        }
    }

    private var headerRow: some View {
        let actor = resolvedActor
        let avatarBadge = OperatorAvatarBadge(
            initials: actor.initials,
            colorHex: actor.avatarColorHex,
            isSystem: entry.actor.isSystem,
            size: 22
        )
        let roleBadge = actor.roleTitle?.trimmedNonEmpty.map { role in
            NetlasPill(text: role, style: .subtle, size: .compact, shrinkable: true)
        }
        let sourceBadge = NetlasPill(
            text: entry.source.label,
            style: .subtle,
            size: .compact,
            systemImage: entry.source.systemImage
        )
        let statutoryRiskBadge = entry.hasStatutoryRisk
            ? NetlasPill(
                text: "涉及\(store.vocabulary.hardDeadlineLabel)/关键风控",
                style: .tone(NetlasTheme.Semantic.warning),
                size: .compact,
                systemImage: "exclamationmark.triangle.fill"
            )
            : nil
        let revertedLaterBadge = entry.isRevertedLater
            ? NetlasPill(text: "后续已还原", style: .subtle, size: .compact)
            : nil

        let sequenceLabel = Text("#\(entry.sequence)")
            .font(NetlasTheme.TypeScale.monoCaption)
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(NetlasTheme.Text.tertiary)

        let timeLabel = Text(Self.timeFormatter.string(from: entry.recordedAt))
            .font(NetlasTheme.TypeScale.caption)
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(NetlasTheme.Text.secondary)

        let hashLabel = Text("#\(entry.recordHash.prefix(7))")
            .font(.system(size: 10, design: .monospaced))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(NetlasTheme.Text.tertiary)
            .help("记录哈希：\(entry.recordHash)\n前置哈希：\(entry.previousHash)")

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 7) {
                avatarBadge
                actorNameView(actor)
                    .fixedSize(horizontal: true, vertical: false)
                if let roleBadge {
                    roleBadge
                        .fixedSize(horizontal: true, vertical: false)
                }
                if let delegated = entry.delegatedActor {
                    Text("· 经由")
                        .font(NetlasTheme.TypeScale.captionCompactRegular)
                        .foregroundStyle(NetlasTheme.Text.tertiary)
                        .fixedSize()
                    DelegatedAIActorBadge(delegated: delegated, compact: true)
                }
                sourceBadge
                if let statutoryRiskBadge {
                    statutoryRiskBadge
                }
                if let revertedLaterBadge {
                    revertedLaterBadge
                }

                Spacer(minLength: 8)

                sequenceLabel
                timeLabel
                hashLabel
            }

            VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
                HStack(spacing: 7) {
                    avatarBadge
                    actorNameView(actor)
                    if let roleBadge {
                        roleBadge
                    }
                    if let delegated = entry.delegatedActor {
                        Text("· 经由")
                            .font(NetlasTheme.TypeScale.captionCompactRegular)
                            .foregroundStyle(NetlasTheme.Text.tertiary)
                            .fixedSize()
                        DelegatedAIActorBadge(delegated: delegated, compact: true)
                    }

                    Spacer(minLength: 8)

                    sequenceLabel
                    timeLabel
                    hashLabel
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: NetlasTheme.Space.s6) {
                        sourceBadge
                        if let statutoryRiskBadge {
                            statutoryRiskBadge
                        }
                        if let revertedLaterBadge {
                            revertedLaterBadge
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func actorNameView(
        _ actor: (displayName: String, roleTitle: String?, avatarColorHex: String, initials: String, historicalNameIfRenamed: String?)
    ) -> some View {
        let label = Text(actor.displayName)
            .font(NetlasTheme.TypeScale.bodyMedium.weight(.semibold))
            .foregroundStyle(NetlasTheme.Text.primary)
            .lineLimit(1)
            .truncationMode(.tail)
        if let orig = actor.historicalNameIfRenamed {
            label.help("记录时原始署名：\(orig)")
        } else {
            label
        }
    }

    private var summaryAndJumpRow: some View {
        let jumpNodes = entry.isRedacted ? [] : liveJumpNodes
        let jumpProjects = entry.isRedacted ? [] : liveJumpProjects
        let hasJumpPills = !jumpNodes.isEmpty || !jumpProjects.isEmpty

        let summaryText = Text(entry.summary)
            .font(NetlasTheme.TypeScale.bodyMedium)
            .foregroundStyle(NetlasTheme.Text.primary)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)

        let jumpPillsRow = HStack(spacing: NetlasTheme.Space.s6) {
            ForEach(jumpNodes) { node in
                Button {
                    store.selectedNodeID = node.id
                } label: {
                    Text("打开节点：\(node.title) →")
                        .font(NetlasTheme.TypeScale.caption)
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 180)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.09), in: Capsule())
                        .overlay {
                            Capsule()
                                .strokeBorder(NetlasTheme.Stroke.accent(Color.accentColor), lineWidth: 0.75)
                        }
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
            }

            if jumpNodes.isEmpty {
                ForEach(jumpProjects) { project in
                    Button {
                        if project.isArchived {
                            store.showArchivedProjects = true
                        }
                        store.focusSingleCase(project.id)
                        store.requestReturnToWorkspace = true
                    } label: {
                        Text("定位\(store.vocabulary.projectNoun)：\(project.name) →")
                            .font(NetlasTheme.TypeScale.caption)
                            .foregroundStyle(Color.accentColor)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: 180)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.accentColor.opacity(0.09), in: Capsule())
                            .overlay {
                                Capsule()
                                    .strokeBorder(NetlasTheme.Stroke.accent(Color.accentColor), lineWidth: 0.75)
                            }
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
        }

        return VStack(alignment: .leading, spacing: 5) {
            if hasJumpPills {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: NetlasTheme.Space.s8) {
                        summaryText
                            .frame(minWidth: 180, maxWidth: .infinity, alignment: .leading)

                        jumpPillsRow
                    }

                    VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
                        summaryText
                        ScrollView(.horizontal, showsIndicators: false) {
                            jumpPillsRow
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                summaryText
            }

            if let detail = entry.detailNote?.trimmedNonEmpty {
                Text(detail)
                    .font(NetlasTheme.TypeScale.bodySmall)
                    .foregroundStyle(NetlasTheme.Text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
    }

    private var redactedBanner: some View {
        HStack(spacing: 7) {
            Image(systemName: "lock.shield.fill")
                .font(NetlasTheme.TypeScale.bodySmall)
                .foregroundStyle(NetlasTheme.Text.secondary)
            Text("该条涉密历史内容已按合规要求永久脱敏抹除（SHA-256 链校验保留）")
                .font(NetlasTheme.TypeScale.bodySmall)
                .foregroundStyle(NetlasTheme.Text.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, NetlasTheme.Space.s8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            NetlasTheme.Surface.surfaceSubtle,
            in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
        )
    }

    private var diffBlock: some View {
        let displayed = showAllEntities ? visibleChanges : Array(visibleChanges.prefix(4))
        let remaining = visibleChanges.count - displayed.count

        return VStack(alignment: .leading, spacing: NetlasTheme.Space.s8) {
            ForEach(displayed) { change in
                entityDiffCard(change)
            }

            if remaining > 0 {
                Button {
                    withAnimation(NetlasTheme.Motion.snap) {
                        showAllEntities = true
                    }
                } label: {
                    Text("展开其余 \(remaining) 项变动明细 ▾")
                        .font(NetlasTheme.TypeScale.caption)
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            } else if showAllEntities && visibleChanges.count > 4 {
                Button {
                    withAnimation(NetlasTheme.Motion.snap) {
                        showAllEntities = false
                    }
                } label: {
                    Text("收起部分变动明细 ▴")
                        .font(NetlasTheme.TypeScale.caption)
                        .foregroundStyle(NetlasTheme.Text.secondary)
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
        }
    }

    private func entityDiffCard(_ change: AuditEntityChange) -> some View {
        let visibleFields = change.fieldChanges.filter {
            showSystemSideEffects || !$0.isSecondarySystemDetail
        }
        let kindTone: NetlasTone = {
            switch change.changeKind {
            case .created: return NetlasTheme.Semantic.success
            case .updated: return NetlasTheme.Semantic.info
            case .deleted: return NetlasTheme.Semantic.overdue
            }
        }()
        let kindPrefix: String = {
            switch change.changeKind {
            case .created: return "+ 新建"
            case .updated: return "✎ 修改"
            case .deleted: return "− 删除"
            }
        }()

        return VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
            HStack(spacing: NetlasTheme.Space.s6) {
                NetlasPill(text: kindPrefix, style: .tone(kindTone), size: .compact)

                Text(change.entityType.displayName(vocabulary: store.vocabulary))
                    .font(NetlasTheme.TypeScale.caption)
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(NetlasTheme.Text.secondary)

                Text(change.entityTitleSnapshot)
                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                    .foregroundStyle(NetlasTheme.Text.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)

                if isAllCasesScope,
                   let projectName = change.projectNameSnapshot?.trimmedNonEmpty,
                   change.entityType != .project {
                    Text("· \(projectName)")
                        .font(NetlasTheme.TypeScale.captionRegular)
                        .foregroundStyle(NetlasTheme.Text.tertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 0)
            }

            if !visibleFields.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(visibleFields.enumerated()), id: \.offset) { _, field in
                        fieldDiffRow(field, changeKind: change.changeKind)
                    }
                }
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            NetlasTheme.Surface.surfaceSubtle,
            in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
        }
    }

    private func fieldDiffRow(_ field: AuditFieldChange, changeKind: AuditChangeKind) -> some View {
        let isLongOrMultiline = (field.oldValue?.count ?? 0) > 44
            || (field.newValue?.count ?? 0) > 44
            || field.oldValue?.contains("\n") == true
            || field.newValue?.contains("\n") == true

        let stackedDiffValues = VStack(alignment: .leading, spacing: 5) {
            VStack(alignment: .leading, spacing: 2) {
                Text("修改前")
                    .font(NetlasTheme.TypeScale.captionCompact)
                    .foregroundStyle(NetlasTheme.Text.tertiary)
                Text(field.oldValue ?? "未设置")
                    .font(NetlasTheme.TypeScale.captionRegular)
                    .monospacedDigit()
                    .foregroundStyle(NetlasTheme.Text.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(NetlasTheme.Control.fill, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("修改后")
                    .font(NetlasTheme.TypeScale.captionCompact)
                    .foregroundStyle(field.newValue == nil ? NetlasTheme.Semantic.overdue.foreground : Color.accentColor)
                Text(field.newValue ?? "已清空")
                    .font(NetlasTheme.TypeScale.caption)
                    .monospacedDigit()
                    .foregroundStyle(field.newValue == nil ? NetlasTheme.Semantic.overdue.foreground : NetlasTheme.Text.primary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        field.newValue == nil ? NetlasTheme.Semantic.overdue.background : Color.accentColor.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                    )
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        let inlineDiffValues = HStack(alignment: .center, spacing: NetlasTheme.Space.s6) {
            Text(field.oldValue ?? "未设置")
                .font(NetlasTheme.TypeScale.captionRegular)
                .monospacedDigit()
                .foregroundStyle(NetlasTheme.Text.secondary)
                .strikethrough(field.oldValue != nil && field.newValue != nil, color: NetlasTheme.Text.secondary.opacity(0.7))
                .lineLimit(1)
                .padding(.horizontal, NetlasTheme.Space.s6)
                .padding(.vertical, 2)
                .background(NetlasTheme.Control.fill, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .fixedSize(horizontal: true, vertical: false)
                .textSelection(.enabled)

            Image(systemName: "arrow.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(NetlasTheme.Text.tertiary)

            Text(field.newValue ?? "已清空")
                .font(NetlasTheme.TypeScale.caption)
                .monospacedDigit()
                .foregroundStyle(field.newValue == nil ? NetlasTheme.Semantic.overdue.foreground : NetlasTheme.Text.primary)
                .lineLimit(1)
                .padding(.horizontal, NetlasTheme.Space.s6)
                .padding(.vertical, 2)
                .background(
                    field.newValue == nil ? NetlasTheme.Semantic.overdue.background : Color.accentColor.opacity(0.10),
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
                .fixedSize(horizontal: true, vertical: false)
                .textSelection(.enabled)
        }

        return HStack(alignment: .top, spacing: NetlasTheme.Space.s8) {
            HStack(spacing: 3) {
                if field.isCriticalRiskField {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(NetlasTheme.Semantic.warning.foreground)
                }
                Text(field.fieldLabel)
                    .font(NetlasTheme.TypeScale.bodySmallMedium)
                    .foregroundStyle(field.isCriticalRiskField ? NetlasTheme.Semantic.warning.foreground : NetlasTheme.Text.secondary)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .frame(minWidth: 76, alignment: .leading)
            .padding(.top, 2)

            if changeKind == .created && field.oldValue == nil {
                Text(field.newValue ?? "未设置")
                    .font(NetlasTheme.TypeScale.caption)
                    .monospacedDigit()
                    .foregroundStyle(NetlasTheme.Text.primary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            } else if changeKind == .deleted && field.newValue == nil {
                Text(field.oldValue ?? "未设置")
                    .font(NetlasTheme.TypeScale.captionRegular)
                    .monospacedDigit()
                    .foregroundStyle(NetlasTheme.Text.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(NetlasTheme.Semantic.overdue.background, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            } else if isLongOrMultiline {
                stackedDiffValues
            } else {
                ViewThatFits(in: .horizontal) {
                    inlineDiffValues
                    stackedDiffValues
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var annotationsBlock: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(entry.annotations) { ann in
                let annActor = resolvedAuditActor(for: ann.author, in: store.operatorStore)
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "quote.bubble.fill")
                        .font(NetlasTheme.TypeScale.caption)
                        .foregroundStyle(NetlasTheme.Semantic.warning.foreground)
                        .padding(.top, 2)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(ann.note)
                            .font(NetlasTheme.TypeScale.bodySmall)
                            .foregroundStyle(NetlasTheme.Text.primary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                        Text("\(annActor.displayName) · \(Self.annotationTimeFormatter.string(from: ann.annotatedAt))")
                            .font(NetlasTheme.TypeScale.captionCompactRegular)
                            .monospacedDigit()
                            .foregroundStyle(NetlasTheme.Text.tertiary)
                    }

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, NetlasTheme.Space.s6)
                .background(NetlasTheme.Semantic.warning.background, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(NetlasTheme.Semantic.warning.border, lineWidth: 0.75)
                }
            }
        }
    }

    private var annotationComposerRow: some View {
        HStack(spacing: NetlasTheme.Space.s8) {
            TextField("填写修改原因，如：法院通知改期、客户确认…", text: $annotationDraft)
                .textFieldStyle(.roundedBorder)
                .font(NetlasTheme.TypeScale.bodySmall)
                .focused($isAnnotationInputFocused)
                .onSubmit { submitAnnotation() }
                .onExitCommand {
                    annotationDraft = ""
                    isComposingAnnotation = false
                }

            Button("保存") {
                submitAnnotation()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(annotationDraft.trimmedNonEmpty == nil)

            Button("取消") {
                annotationDraft = ""
                isComposingAnnotation = false
            }
            .controlSize(.small)
        }
        .onAppear {
            DispatchQueue.main.async {
                isAnnotationInputFocused = true
            }
        }
    }

    private var actionFooterRow: some View {
        HStack(spacing: NetlasTheme.Space.s12) {
            if !entry.isRedacted {
                Button {
                    isComposingAnnotation = true
                } label: {
                    Label("+ 补充变更事由", systemImage: "quote.bubble")
                        .font(NetlasTheme.TypeScale.caption)
                }
                .buttonStyle(NetlasInteractiveButtonStyle(
                    role: .ghost,
                    shape: .capsule,
                    horizontalPadding: NetlasTheme.Space.s8,
                    verticalPadding: 3
                ))
                .foregroundStyle(NetlasTheme.Text.secondary)
            }

            Spacer()

            if entry.canAttemptRevert {
                Button {
                    onRequestRevert()
                } label: {
                    Label("还原此变动…", systemImage: "arrow.uturn.backward")
                        .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                }
                .buttonStyle(NetlasInteractiveButtonStyle(
                    role: .accent,
                    shape: .capsule,
                    horizontalPadding: 9,
                    verticalPadding: 4
                ))
            }
        }
        .padding(.top, 2)
    }

    private func submitAnnotation() {
        guard let trimmed = annotationDraft.trimmedNonEmpty else { return }
        if store.addAuditAnnotation(entryID: entry.id, note: trimmed) {
            annotationDraft = ""
            isComposingAnnotation = false
            store.showFeedback(
                icon: "quote.bubble.fill",
                tint: NetlasTheme.Semantic.warning.foreground,
                message: "已补充变更事由",
                canUndo: false,
                duration: 2.5
            )
        }
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private static let annotationTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter
    }()
}

// MARK: - Selective Revert Confirm Sheet (Dry-Run Preflight)

struct SelectiveRevertConfirmSheet: View {
    let store: AppStore
    let entry: AuditLogEntry

    @Environment(\.dismiss) private var dismiss
    @State private var revertReason = ""
    @State private var executeError: String?
    @State private var preflightResult: Result<(outcome: AuditRevertPlanOutcome, diff: AuditDiffOutput?), AuditRevertError>?
    @State private var expandedChangeIDs: Set<String> = []

    private func computePreflightResult() -> Result<(outcome: AuditRevertPlanOutcome, diff: AuditDiffOutput?), AuditRevertError> {
        switch AuditRevertEngine.preflightAndApply(
            entry: entry,
            currentData: store.data,
            vocabulary: store.vocabulary
        ) {
        case .failure(let err):
            return .failure(err)
        case .success(let outcome):
            let diff = AppDataDiffEngine.diff(
                before: store.data,
                after: outcome.updatedData,
                source: .selectiveRevert,
                vocabulary: store.vocabulary
            )
            return .success((outcome, diff))
        }
    }

    var body: some View {
        let preflight = preflightResult ?? computePreflightResult()
        let actor = resolvedAuditActor(for: entry.actor, in: store.operatorStore)

        return ModalSheetChrome {
            HStack(spacing: 10) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(NetlasTheme.TypeScale.title)
                    .foregroundStyle(Color.accentColor)

                VStack(alignment: .leading, spacing: 2) {
                    Text("选择性还原预检")
                        .font(NetlasTheme.TypeScale.section)
                    Text("基于当前工作区最新状态只读预演，绝不破坏其他后续无关修改")
                        .font(NetlasTheme.TypeScale.captionRegular)
                        .foregroundStyle(NetlasTheme.Text.secondary)
                }

                Spacer()

                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(NetlasTheme.Text.secondary)
                }
                .buttonStyle(NetlasInteractiveButtonStyle(role: .ghost, shape: .circle, horizontalPadding: 5, verticalPadding: 5))
            }
        } content: {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // 目标记录摘要
                    VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
                        HStack(spacing: NetlasTheme.Space.s6) {
                            OperatorAvatarBadge(
                                initials: actor.initials,
                                colorHex: actor.avatarColorHex,
                                isSystem: entry.actor.isSystem,
                                size: 18
                            )
                            if let orig = actor.historicalNameIfRenamed {
                                Text(actor.displayName)
                                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                                    .help("记录时原始署名：\(orig)")
                            } else {
                                Text(actor.displayName)
                                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                            }
                            Text("· #\(entry.sequence)")
                                .font(NetlasTheme.TypeScale.monoCaption)
                                .foregroundStyle(NetlasTheme.Text.tertiary)
                            Spacer()
                            Text(AuditHashDateFormatter.string(from: entry.recordedAt))
                                .font(NetlasTheme.TypeScale.captionRegular)
                                .monospacedDigit()
                                .foregroundStyle(NetlasTheme.Text.secondary)
                        }
                        Text(entry.summary)
                            .font(NetlasTheme.TypeScale.bodyMedium)
                    }
                    .padding(11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        NetlasTheme.Surface.surface,
                        in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                            .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 1)
                    }

                    switch preflight {
                    case .success(let preview):
                        if !preview.outcome.warnings.isEmpty {
                            VStack(alignment: .leading, spacing: 5) {
                                Label("预检提示", systemImage: "exclamationmark.triangle.fill")
                                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                                    .foregroundStyle(NetlasTheme.Semantic.warning.foreground)
                                ForEach(preview.outcome.warnings, id: \.self) { warning in
                                    Text("• \(warning)")
                                        .font(NetlasTheme.TypeScale.bodySmall)
                                        .foregroundStyle(NetlasTheme.Text.primary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .padding(11)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                NetlasTheme.Semantic.warning.background,
                                in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                                    .strokeBorder(NetlasTheme.Semantic.warning.border, lineWidth: 1)
                            }
                        }

                        if let diff = preview.diff {
                            VStack(alignment: .leading, spacing: NetlasTheme.Space.s8) {
                                Text("即将执行的恢复变动预览")
                                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                                    .foregroundStyle(NetlasTheme.Text.secondary)

                                ForEach(diff.changes) { change in
                                    let isExpanded = expandedChangeIDs.contains(change.id)
                                    let displayedFields = (change.fieldChanges.count > 8 && !isExpanded)
                                        ? Array(change.fieldChanges.prefix(8))
                                        : change.fieldChanges
                                    let hiddenCount = change.fieldChanges.count - displayedFields.count

                                    VStack(alignment: .leading, spacing: NetlasTheme.Space.s4) {
                                        HStack(spacing: NetlasTheme.Space.s6) {
                                            NetlasPill(text: change.changeKind.label, style: .tinted(Color.accentColor), size: .compact)
                                            Text(change.entityType.displayName(vocabulary: store.vocabulary))
                                                .font(NetlasTheme.TypeScale.captionRegular)
                                                .foregroundStyle(NetlasTheme.Text.secondary)
                                            Text(change.entityTitleSnapshot)
                                                .font(NetlasTheme.TypeScale.bodySmallSemibold)
                                                .lineLimit(1)
                                        }

                                        ForEach(Array(displayedFields.enumerated()), id: \.offset) { _, field in
                                            HStack(alignment: .top, spacing: NetlasTheme.Space.s6) {
                                                Text(field.fieldLabel)
                                                    .font(NetlasTheme.TypeScale.captionRegular)
                                                    .foregroundStyle(NetlasTheme.Text.secondary)
                                                    .frame(minWidth: 68, alignment: .leading)
                                                    .fixedSize(horizontal: true, vertical: false)
                                                Text(field.oldValue ?? "未设置")
                                                    .font(NetlasTheme.TypeScale.captionRegular)
                                                    .foregroundStyle(NetlasTheme.Text.secondary)
                                                    .fixedSize(horizontal: false, vertical: true)
                                                Image(systemName: "arrow.right")
                                                    .font(.system(size: 9))
                                                    .foregroundStyle(NetlasTheme.Text.tertiary)
                                                    .padding(.top, 3)
                                                Text(field.newValue ?? "已清空")
                                                    .font(NetlasTheme.TypeScale.caption)
                                                    .foregroundStyle(NetlasTheme.Text.primary)
                                                    .fixedSize(horizontal: false, vertical: true)
                                            }
                                        }

                                        if hiddenCount > 0 {
                                            Button("展开其余 \(hiddenCount) 项字段变动") {
                                                expandedChangeIDs.insert(change.id)
                                            }
                                            .buttonStyle(.plain)
                                            .font(NetlasTheme.TypeScale.caption)
                                            .foregroundStyle(Color.accentColor)
                                            .padding(.top, 2)
                                        }
                                    }
                                    .padding(9)
                                    .frame(maxWidth: .infinity, alignment: .leading)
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

                        VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
                            Text("还原事由（选填，将记入操作记录）")
                                .font(NetlasTheme.TypeScale.caption)
                                .foregroundStyle(NetlasTheme.Text.secondary)
                            TextField("如：误删恢复、恢复原开庭时间…", text: $revertReason)
                                .textFieldStyle(.roundedBorder)
                                .font(NetlasTheme.TypeScale.bodySmall)
                        }

                        if let executeError {
                            Label(executeError, systemImage: "xmark.octagon.fill")
                                .font(NetlasTheme.TypeScale.bodySmall)
                                .foregroundStyle(NetlasTheme.Semantic.overdue.foreground)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                    case .failure(let error):
                        VStack(alignment: .leading, spacing: NetlasTheme.Space.s8) {
                            Label("当前无法直接执行此还原", systemImage: "exclamationmark.octagon.fill")
                                .font(NetlasTheme.TypeScale.bodySemibold)
                                .foregroundStyle(NetlasTheme.Semantic.overdue.foreground)
                            Text(error.localizedDescription)
                                .font(NetlasTheme.TypeScale.bodySmall)
                                .foregroundStyle(NetlasTheme.Text.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(NetlasTheme.Space.s12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            NetlasTheme.Semantic.overdue.background,
                            in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                                .strokeBorder(NetlasTheme.Semantic.overdue.border, lineWidth: 1)
                        }
                    }
                }
                .padding(20)
            }
        } footer: {
            switch preflight {
            case .success:
                ModalSheetConfirmFooter(
                    primaryTitle: "确认还原",
                    onCancel: { dismiss() },
                    onPrimary: {
                        switch store.revertAuditEntry(entry.id, reasonNote: revertReason) {
                        case .success:
                            dismiss()
                        case .failure(let err):
                            executeError = err.localizedDescription
                        }
                    }
                )
            case .failure:
                HStack {
                    Spacer()
                    Button("知道了") { dismiss() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .frame(width: 520)
        .frame(minHeight: 320, maxHeight: 580)
        .background(WarmCanvasBackground())
        .onAppear {
            preflightResult = computePreflightResult()
        }
        .onChange(of: store.dataRevision) { _, _ in
            preflightResult = computePreflightResult()
        }
    }
}

private enum AuditHashDateFormatter {
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    static func string(from date: Date) -> String {
        formatter.string(from: date)
    }
}
