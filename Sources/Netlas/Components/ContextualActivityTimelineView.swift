import SwiftUI

/// 上下文审计时间线的作用域：单节点或单案件（供右侧抽屉 Tab 与案件编辑弹窗共用）。
enum ContextualActivityScope: Equatable {
    case node(nodeID: UUID, projectID: UUID)
    case project(projectID: UUID)

    var projectID: UUID {
        switch self {
        case .node(_, let projectID): return projectID
        case .project(let projectID): return projectID
        }
    }

    var entityID: UUID? {
        switch self {
        case .node(let nodeID, _): return nodeID
        case .project: return nil
        }
    }
}

/// 案件级上下文审计时间线的子筛选维度。
enum CaseActivitySubFilter: String, CaseIterable, Identifiable {
    case all
    case caseOnly
    case nodesOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .caseOnly: return "案件信息"
        case .nodesOnly: return "节点期限"
        }
    }
}

/// 窄栏上下文操作记录时间线：支持按天分组、案件子维度筛选、字段级 Diff 展开、
/// 内联补充变更事由以及原地选择性还原预检。
struct ContextualActivityTimelineView: View {
    private struct DaySection: Identifiable {
        let dayStart: Date
        let title: String
        let entries: [AuditLogEntry]
        var id: Date { dayStart }
    }

    let store: AppStore
    let scope: ContextualActivityScope
    var onOpenFullLog: (() -> Void)? = nil

    @State private var subFilter: CaseActivitySubFilter = .all
    @State private var revertTargetEntry: AuditLogEntry?

    private var baseEntries: [AuditLogEntry] {
        _ = store.auditStore.auditRevision
        switch scope {
        case .node(let nodeID, _):
            return store.auditStore.entries(forEntityID: nodeID)
        case .project(let projectID):
            return store.auditStore.entries(forProjectID: projectID)
        }
    }

    private var filteredEntries: [AuditLogEntry] {
        let entries = baseEntries
        guard case .project(let projectID) = scope else {
            return entries
        }
        switch subFilter {
        case .all:
            return entries
        case .caseOnly:
            return entries.filter { entry in
                entry.changes.contains { change in
                    (change.entityType == .project && change.entityID == projectID)
                        || change.entityType == .person
                        || change.entityType == .personRelation
                        || change.entityType == .caseGroup
                }
            }
        case .nodesOnly:
            return entries.filter { entry in
                entry.changes.contains { change in
                    change.entityType == .node
                        || change.entityType == .nodeLink
                        || change.entityType == .alert
                }
            }
        }
    }

    private var daySections: [DaySection] {
        let calendar = Calendar.current
        let now = Date()
        let grouped = Dictionary(grouping: filteredEntries) { entry in
            calendar.startOfDay(for: entry.recordedAt)
        }
        return grouped.keys
            .sorted(by: >)
            .map { dayStart in
                DaySection(
                    dayStart: dayStart,
                    title: formatDayHeader(dayStart, now: now, calendar: calendar),
                    entries: grouped[dayStart] ?? []
                )
            }
    }

    var body: some View {
        let sections = daySections

        VStack(spacing: 0) {
            if case .project = scope {
                projectSubFilterBar
                Divider().opacity(0.45)
            }

            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if sections.isEmpty {
                        emptyStateCard
                    } else {
                        ForEach(sections) { section in
                            dayHeader(section)

                            ForEach(section.entries) { entry in
                                ContextualActivityCard(
                                    store: store,
                                    entry: entry,
                                    scope: scope,
                                    onRequestRevert: { revertTargetEntry = entry }
                                )
                            }
                        }
                    }
                }
                .padding(NetlasTheme.Space.s12)
            }

            Divider().opacity(0.45)
            footerBar
        }
        .onAppear {
            store.sealPendingAuditTransaction()
        }
        .onChange(of: scope) { _, _ in
            subFilter = .all
        }
        .sheet(item: $revertTargetEntry) { entry in
            SelectiveRevertConfirmSheet(store: store, entry: entry)
        }
    }

    private var projectSubFilterBar: some View {
        HStack(spacing: NetlasTheme.Space.s8) {
            CapsuleSegmentedPicker(
                items: CaseActivitySubFilter.allCases.map {
                    .init(value: $0, title: $0.title)
                },
                selection: $subFilter
            )
            .padding(2)
            .background(NetlasTheme.Control.fill, in: Capsule())
            .overlay {
                Capsule().strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
            }

            Spacer(minLength: NetlasTheme.Space.s4)

            Text("\(filteredEntries.count) 条")
                .font(NetlasTheme.TypeScale.caption)
                .monospacedDigit()
                .foregroundStyle(NetlasTheme.Text.tertiary)
        }
        .padding(.horizontal, NetlasTheme.Space.s12)
        .padding(.vertical, NetlasTheme.Space.s8)
        .background(NetlasTheme.Surface.headerBar)
    }

    private func dayHeader(_ section: DaySection) -> some View {
        HStack(spacing: NetlasTheme.Space.s6) {
            Text(section.title)
                .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                .foregroundStyle(NetlasTheme.Text.secondary)
            NetlasPill(
                text: "\(section.entries.count)",
                style: .subtle,
                size: .compact,
                numeric: true
            )
            Spacer(minLength: 0)
        }
        .padding(.top, NetlasTheme.Space.s4)
    }

    private var emptyStateCard: some View {
        let isFilteredEmpty = !baseEntries.isEmpty && filteredEntries.isEmpty
        let title: String
        let description: String
        switch scope {
        case .node:
            title = "该节点暂无操作记录"
            description = "后续修改标题、期限、状态、提醒或关联后，每次变动都会自动记录在此。"
        case .project:
            if isFilteredEmpty {
                title = "「\(subFilter.title)」暂无操作记录"
                description = "可切回「全部」查看本\(store.vocabulary.projectNoun)的其余变动记录。"
            } else {
                title = "本\(store.vocabulary.projectNoun)暂无操作记录"
                description = "后续编辑\(store.vocabulary.projectNoun)信息或调整节点期限后，变动轨迹会自动留痕。"
            }
        }

        return VStack(spacing: NetlasTheme.Space.s8) {
            Image(systemName: isFilteredEmpty ? "line.3.horizontal.decrease.circle" : "clock.arrow.circlepath")
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(NetlasTheme.Text.tertiary)

            Text(title)
                .font(NetlasTheme.TypeScale.bodySmallSemibold)
                .foregroundStyle(NetlasTheme.Text.primary)

            Text(description)
                .font(NetlasTheme.TypeScale.captionRegular)
                .foregroundStyle(NetlasTheme.Text.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            if isFilteredEmpty {
                Button("查看全部") {
                    subFilter = .all
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .padding(.top, NetlasTheme.Space.s2)
            }
        }
        .padding(.horizontal, NetlasTheme.Space.s16)
        .padding(.vertical, NetlasTheme.Space.s24)
        .frame(maxWidth: .infinity)
        .background(
            NetlasTheme.Surface.surface,
            in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
        }
    }

    private var footerBar: some View {
        HStack {
            Button {
                if let onOpenFullLog {
                    onOpenFullLog()
                } else {
                    store.openActivityLog(
                        projectID: scope.projectID,
                        entityID: scope.entityID
                    )
                }
            } label: {
                HStack(spacing: NetlasTheme.Space.s6) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 11, weight: .semibold))
                    Text("在主视图中展开完整记录 ↗")
                        .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                }
            }
            .buttonStyle(NetlasInteractiveButtonStyle(
                role: .subtle,
                shape: .roundedRect(NetlasTheme.Radius.md),
                horizontalPadding: NetlasTheme.Space.s12,
                verticalPadding: NetlasTheme.Space.s6,
                fillsWidth: true
            ))
        }
        .padding(.horizontal, NetlasTheme.Space.s12)
        .padding(.vertical, NetlasTheme.Space.s8)
        .background(NetlasTheme.Surface.headerBar)
    }

    private func formatDayHeader(_ dayStart: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDateInToday(dayStart) { return "今天" }
        if calendar.isDateInYesterday(dayStart) { return "昨天" }
        if calendar.isDate(dayStart, equalTo: now, toGranularity: .year) {
            return Self.sameYearDayFormatter.string(from: dayStart)
        }
        return Self.crossYearDayFormatter.string(from: dayStart)
    }

    private static let sameYearDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日"
        return formatter
    }()

    private static let crossYearDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月d日"
        return formatter
    }()
}

// MARK: - Narrow Timeline Card

private struct ContextualActivityCard: View {
    private struct DisplayFieldItem {
        let changeKind: AuditChangeKind
        let entityTitle: String?
        let field: AuditFieldChange
    }

    let store: AppStore
    let entry: AuditLogEntry
    let scope: ContextualActivityScope
    let onRequestRevert: () -> Void

    @State private var showAllFields = false
    @State private var isComposingAnnotation = false
    @State private var annotationDraft = ""
    @FocusState private var isAnnotationInputFocused: Bool

    private var resolvedActor: (
        displayName: String,
        roleTitle: String?,
        avatarColorHex: String,
        initials: String,
        historicalNameIfRenamed: String?
    ) {
        resolvedAuditActor(for: entry.actor, in: store.operatorStore)
    }

    private var relevantChanges: [AuditEntityChange] {
        let base = entry.primaryChanges.isEmpty ? entry.changes : entry.primaryChanges
        switch scope {
        case .node(let nodeID, _):
            let matched = base.filter { $0.entityID == nodeID }
            return matched.isEmpty ? base : matched
        case .project:
            return base
        }
    }

    private var displayFieldItems: [DisplayFieldItem] {
        let changes = relevantChanges
        let showEntityTitle = changes.count > 1 || {
            if case .project = scope, let only = changes.first, only.entityType == .node {
                return true
            }
            return false
        }()
        var items: [DisplayFieldItem] = []
        for change in changes {
            let fields = change.fieldChanges.filter { !$0.isSecondarySystemDetail }
            for field in fields {
                items.append(DisplayFieldItem(
                    changeKind: change.changeKind,
                    entityTitle: showEntityTitle ? change.entityTitleSnapshot : nil,
                    field: field
                ))
            }
        }
        return items
    }

    private var liveJumpNodes: [Node] {
        guard case .project = scope, !entry.isRedacted else { return [] }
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

    var body: some View {
        VStack(alignment: .leading, spacing: NetlasTheme.Space.s8) {
            row1Header

            VStack(alignment: .leading, spacing: NetlasTheme.Space.s4) {
                Text(entry.summary)
                    .font(NetlasTheme.TypeScale.bodySmallMedium)
                    .foregroundStyle(NetlasTheme.Text.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)

                if let detail = entry.detailNote?.trimmedNonEmpty {
                    Text(detail)
                        .font(NetlasTheme.TypeScale.captionRegular)
                        .foregroundStyle(NetlasTheme.Text.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }

            if !liveJumpNodes.isEmpty {
                nodeJumpChipsRow
            }

            if entry.isRedacted {
                redactedNotice
            } else if !displayFieldItems.isEmpty {
                fieldDiffSection
            }

            if !entry.annotations.isEmpty {
                annotationsSection
            }

            if isComposingAnnotation {
                annotationComposer
            } else if !entry.isRedacted || entry.canAttemptRevert {
                footerActionsRow
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            NetlasTheme.Surface.surface,
            in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: NetlasTheme.Radius.md, style: .continuous)
                .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
        }
    }

    private var row1Header: some View {
        let actor = resolvedActor
        let nameLabel = Text(actor.displayName)
            .font(NetlasTheme.TypeScale.caption.weight(.semibold))
            .foregroundStyle(NetlasTheme.Text.primary)
            .lineLimit(1)
            .truncationMode(.tail)

        return HStack(spacing: NetlasTheme.Space.s6) {
            OperatorAvatarBadge(
                initials: actor.initials,
                colorHex: actor.avatarColorHex,
                isSystem: entry.actor.isSystem,
                size: 18
            )

            if let orig = actor.historicalNameIfRenamed {
                nameLabel.help("记录时原始署名：\(orig)")
            } else {
                nameLabel
            }

            if let delegated = entry.delegatedActor {
                Text("· 经由")
                    .font(NetlasTheme.TypeScale.captionCompactRegular)
                    .foregroundStyle(NetlasTheme.Text.tertiary)
                DelegatedAIActorBadge(delegated: delegated, compact: true)
            }

            NetlasPill(
                text: entry.source.label,
                style: .subtle,
                size: .compact
            )

            if entry.hasStatutoryRisk {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(NetlasTheme.Semantic.warning.foreground)
                    .help("涉及\(store.vocabulary.hardDeadlineLabel)/关键风控")
            }

            if entry.isRevertedLater {
                NetlasPill(text: "已还原", style: .subtle, size: .compact)
            }

            Spacer(minLength: NetlasTheme.Space.s4)

            Text(Self.shortTimeFormatter.string(from: entry.recordedAt))
                .font(NetlasTheme.TypeScale.captionCompactRegular)
                .monospacedDigit()
                .foregroundStyle(NetlasTheme.Text.tertiary)
                .fixedSize()
        }
    }

    private var nodeJumpChipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: NetlasTheme.Space.s6) {
                ForEach(liveJumpNodes) { node in
                    Button {
                        store.selectedNodeID = node.id
                    } label: {
                        HStack(spacing: NetlasTheme.Space.s4) {
                            Image(systemName: "diamond.fill")
                                .font(.system(size: 8, weight: .semibold))
                            Text("打开节点：\(node.title)")
                                .font(NetlasTheme.TypeScale.captionCompact)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.09), in: Capsule())
                        .overlay {
                            Capsule()
                                .strokeBorder(NetlasTheme.Stroke.accent(Color.accentColor), lineWidth: 0.75)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var redactedNotice: some View {
        HStack(spacing: NetlasTheme.Space.s6) {
            Image(systemName: "lock.shield.fill")
                .font(NetlasTheme.TypeScale.caption)
                .foregroundStyle(NetlasTheme.Text.secondary)
            Text("涉密历史内容已按合规要求脱敏抹除")
                .font(NetlasTheme.TypeScale.captionRegular)
                .foregroundStyle(NetlasTheme.Text.secondary)
        }
        .padding(.horizontal, NetlasTheme.Space.s8)
        .padding(.vertical, NetlasTheme.Space.s6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            NetlasTheme.Surface.surfaceSubtle,
            in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
        )
    }

    private var fieldDiffSection: some View {
        let allItems = displayFieldItems
        let displayed = showAllFields ? allItems : Array(allItems.prefix(4))

        return VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
            ForEach(Array(displayed.enumerated()), id: \.offset) { _, item in
                fieldDiffPillRow(item)
            }

            if allItems.count > 4 {
                Button {
                    withAnimation(NetlasTheme.Motion.snap) {
                        showAllFields.toggle()
                    }
                } label: {
                    Text(showAllFields ? "收起部分字段 ▴" : "展开全部 \(allItems.count) 项 ▾")
                        .font(NetlasTheme.TypeScale.caption)
                        .foregroundStyle(showAllFields ? NetlasTheme.Text.secondary : Color.accentColor)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(NetlasTheme.Space.s8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            NetlasTheme.Surface.surfaceSubtle,
            in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
                .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
        }
    }

    private func fieldDiffPillRow(_ item: DisplayFieldItem) -> some View {
        let field = item.field
        let isLongOrMultiline = (field.oldValue?.count ?? 0) > 22
            || (field.newValue?.count ?? 0) > 22
            || field.oldValue?.contains("\n") == true
            || field.newValue?.contains("\n") == true

        let labelView = HStack(spacing: 3) {
            if field.isCriticalRiskField {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(NetlasTheme.Semantic.warning.foreground)
            }
            if let entityTitle = item.entityTitle {
                Text("\(entityTitle) · \(field.fieldLabel)")
                    .font(NetlasTheme.TypeScale.caption)
                    .foregroundStyle(field.isCriticalRiskField ? NetlasTheme.Semantic.warning.foreground : NetlasTheme.Text.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else {
                Text(field.fieldLabel)
                    .font(NetlasTheme.TypeScale.caption)
                    .foregroundStyle(field.isCriticalRiskField ? NetlasTheme.Semantic.warning.foreground : NetlasTheme.Text.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }

        let inlineDiff = HStack(spacing: NetlasTheme.Space.s4) {
            Text(field.oldValue ?? "未设置")
                .font(NetlasTheme.TypeScale.captionCompactRegular)
                .monospacedDigit()
                .foregroundStyle(NetlasTheme.Text.secondary)
                .strikethrough(field.oldValue != nil && field.newValue != nil, color: NetlasTheme.Text.secondary.opacity(0.7))
                .lineLimit(1)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(NetlasTheme.Control.fill, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .fixedSize(horizontal: true, vertical: false)
                .textSelection(.enabled)

            Image(systemName: "arrow.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(NetlasTheme.Text.tertiary)

            Text(field.newValue ?? "已清空")
                .font(NetlasTheme.TypeScale.captionCompact)
                .monospacedDigit()
                .foregroundStyle(
                    field.newValue == nil
                        ? NetlasTheme.Semantic.overdue.foreground
                        : (field.isCriticalRiskField ? NetlasTheme.Semantic.warning.foreground : NetlasTheme.Text.primary)
                )
                .lineLimit(1)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(
                    field.newValue == nil
                        ? NetlasTheme.Semantic.overdue.background
                        : (field.isCriticalRiskField ? NetlasTheme.Semantic.warning.background : Color.accentColor.opacity(0.10)),
                    in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                )
                .fixedSize(horizontal: true, vertical: false)
                .textSelection(.enabled)
        }

        let stackedDiff = VStack(alignment: .leading, spacing: 3) {
            Text("原：\(field.oldValue ?? "未设置")")
                .font(NetlasTheme.TypeScale.captionCompactRegular)
                .monospacedDigit()
                .foregroundStyle(NetlasTheme.Text.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(NetlasTheme.Control.fill, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            Text("新：\(field.newValue ?? "已清空")")
                .font(NetlasTheme.TypeScale.captionCompact)
                .monospacedDigit()
                .foregroundStyle(
                    field.newValue == nil
                        ? NetlasTheme.Semantic.overdue.foreground
                        : (field.isCriticalRiskField ? NetlasTheme.Semantic.warning.foreground : NetlasTheme.Text.primary)
                )
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    field.newValue == nil
                        ? NetlasTheme.Semantic.overdue.background
                        : (field.isCriticalRiskField ? NetlasTheme.Semantic.warning.background : Color.accentColor.opacity(0.10)),
                    in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                )
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }

        return VStack(alignment: .leading, spacing: 3) {
            labelView

            if item.changeKind == .created && field.oldValue == nil {
                Text(field.newValue ?? "未设置")
                    .font(NetlasTheme.TypeScale.captionCompact)
                    .monospacedDigit()
                    .foregroundStyle(field.isCriticalRiskField ? NetlasTheme.Semantic.warning.foreground : NetlasTheme.Text.primary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        field.isCriticalRiskField ? NetlasTheme.Semantic.warning.background : Color.accentColor.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                    )
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            } else if item.changeKind == .deleted && field.newValue == nil {
                Text(field.oldValue ?? "未设置")
                    .font(NetlasTheme.TypeScale.captionCompactRegular)
                    .monospacedDigit()
                    .foregroundStyle(NetlasTheme.Semantic.overdue.foreground)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(NetlasTheme.Semantic.overdue.background, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            } else if isLongOrMultiline {
                stackedDiff
            } else {
                ViewThatFits(in: .horizontal) {
                    inlineDiff
                    stackedDiff
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var annotationsSection: some View {
        VStack(alignment: .leading, spacing: NetlasTheme.Space.s4) {
            ForEach(entry.annotations) { ann in
                let annActor = resolvedAuditActor(for: ann.author, in: store.operatorStore)
                HStack(alignment: .top, spacing: NetlasTheme.Space.s6) {
                    Image(systemName: "quote.bubble.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(NetlasTheme.Semantic.warning.foreground)
                        .padding(.top, 2)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(ann.note)
                            .font(NetlasTheme.TypeScale.captionRegular)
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
                .padding(.horizontal, NetlasTheme.Space.s8)
                .padding(.vertical, NetlasTheme.Space.s4)
                .background(
                    NetlasTheme.Semantic.warning.background,
                    in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
                        .strokeBorder(NetlasTheme.Semantic.warning.border, lineWidth: 0.75)
                }
            }
        }
    }

    private var annotationComposer: some View {
        VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
            TextField("补充变更事由，如：法院通知改期…", text: $annotationDraft)
                .textFieldStyle(.roundedBorder)
                .font(NetlasTheme.TypeScale.captionRegular)
                .focused($isAnnotationInputFocused)
                .onSubmit { submitAnnotation() }
                .onExitCommand {
                    annotationDraft = ""
                    isComposingAnnotation = false
                }

            HStack(spacing: NetlasTheme.Space.s6) {
                Spacer()
                Button("取消") {
                    annotationDraft = ""
                    isComposingAnnotation = false
                }
                .controlSize(.mini)

                Button("保存") {
                    submitAnnotation()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
                .disabled(annotationDraft.trimmedNonEmpty == nil)
            }
        }
        .onAppear {
            DispatchQueue.main.async {
                isAnnotationInputFocused = true
            }
        }
    }

    private var footerActionsRow: some View {
        HStack(spacing: NetlasTheme.Space.s8) {
            if !entry.isRedacted {
                Button {
                    isComposingAnnotation = true
                } label: {
                    Label("+ 事由", systemImage: "quote.bubble")
                        .font(NetlasTheme.TypeScale.captionCompact)
                }
                .buttonStyle(NetlasInteractiveButtonStyle(
                    role: .ghost,
                    shape: .capsule,
                    horizontalPadding: NetlasTheme.Space.s6,
                    verticalPadding: 3
                ))
                .foregroundStyle(NetlasTheme.Text.secondary)
            }

            Spacer(minLength: 0)

            if entry.canAttemptRevert {
                Button {
                    onRequestRevert()
                } label: {
                    Label("还原…", systemImage: "arrow.uturn.backward")
                        .font(NetlasTheme.TypeScale.captionCompact.weight(.semibold))
                }
                .buttonStyle(NetlasInteractiveButtonStyle(
                    role: .accent,
                    shape: .capsule,
                    horizontalPadding: NetlasTheme.Space.s8,
                    verticalPadding: 3
                ))
            }
        }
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

    private static let shortTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static let annotationTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M/d HH:mm"
        return formatter
    }()
}
