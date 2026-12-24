import SwiftUI

/// 全局快速定位浮层：在办/归档案件、节点与跨案备注的统一检索入口。
struct QuickJumpOverlay: View {
    let store: AppStore
    @Environment(\.colorScheme) private var colorScheme

    @State private var query = ""
    @State private var includeArchived = true
    @State private var selectedIndex = 0
    @State private var keyboardScrollToken = 0
    @State private var rowsMemo = LayoutMemo<[JumpRow]>()
    @FocusState private var isSearchFocused: Bool

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private enum JumpRowAction {
        case target(QuickJumpTarget)
        case openActivityLog
        case selectOperator(UUID)
    }

    private enum JumpRowBadge {
        case none
        case archived(String)
        case tone(String, NetlasTone)
        case subtle(String)
    }

    /// 统一行模型：关系图谱命中、人员命中与导航目的地共用同一选择/键盘导航。
    private struct JumpRow: Identifiable {
        let id: String
        let action: JumpRowAction
        let title: String
        let subtitle: String
        let matchReason: String
        let displayColor: Color
        let isArchived: Bool
        let yearLabel: String
        let score: Int
        let iconName: String
        let badge: JumpRowBadge
    }

    private func currentRows() -> [JumpRow] {
        var hasher = Hasher()
        hasher.combine(store.dataRevision)
        hasher.combine(store.auditStore.auditRevision)
        hasher.combine(store.operatorStore.operators)
        hasher.combine(store.operatorStore.currentOperatorID)
        hasher.combine(store.recentProjectIDs)
        hasher.combine(Date.minuteQuantizedNow)
        hasher.combine(trimmedQuery)
        hasher.combine(includeArchived)
        return rowsMemo.resolve(key: hasher.finalize()) {
            computeRows()
        }
    }

    private func computeRows() -> [JumpRow] {
        if trimmedQuery.isEmpty {
            return quickPickRows()
        }
        let entityRows = RelationGraphEngine.search(
            query: trimmedQuery,
            data: store.data,
            includeArchived: includeArchived
        ).map(makeRow)
        let personRows = RelationGraphEngine.searchPersons(
            query: trimmedQuery,
            data: store.data
        ).map(makePersonRow)
        var combined = entityRows + personRows
        if let activityScore = matchesActivityLogQuery(trimmedQuery) {
            combined.append(makeActivityLogRow(score: activityScore))
        }
        combined.append(contentsOf: matchingOperatorRows(for: trimmedQuery))
        return combined.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.isArchived != rhs.isArchived { return !lhs.isArchived }
            if lhs.yearLabel != rhs.yearLabel { return lhs.yearLabel > rhs.yearLabel }
            if lhs.title != rhs.title { return lhs.title < rhs.title }
            return lhs.id < rhs.id
        }
    }

    private func matchesActivityLogQuery(_ query: String) -> Int? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return nil }
        let keywords = [
            "操作记录", "变动记录", "历史记录", "审计日志", "操作历史",
            "activity", "history", "audit", "audit log"
        ]
        if keywords.contains(where: { $0.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }) {
            return 900
        }
        if keywords.contains(where: { $0.localizedCaseInsensitiveContains(trimmed) }) {
            return 620
        }
        return nil
    }

    private func matchingOperatorRows(for query: String) -> [JumpRow] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return [] }
        return store.operatorStore.operators.compactMap { op in
            let nameExact = op.displayName.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
            let nameMatch = op.displayName.localizedCaseInsensitiveContains(trimmed)
            let roleMatch = op.roleTitle?.trimmedNonEmpty?.localizedCaseInsensitiveContains(trimmed) == true
            guard nameMatch || roleMatch else { return nil }

            let isActive = op.id == store.operatorStore.currentOperatorID
            let score = nameExact ? 860 : (nameMatch ? 640 : 540)
            let roleText = op.roleTitle?.trimmedNonEmpty
            return JumpRow(
                id: "quick-operator-\(op.id.uuidString)",
                action: .selectOperator(op.id),
                title: op.displayName,
                subtitle: roleText.map { "本机操作人 · \($0)" } ?? "本机操作人身份",
                matchReason: isActive
                    ? "当前使用中的操作身份 · 回车查看操作记录（⌘7）"
                    : "本机协作身份 · 回车切换为此操作人",
                displayColor: operatorAvatarColor(hex: op.avatarColorHex),
                isArchived: false,
                yearLabel: "",
                score: score,
                iconName: isActive ? "person.crop.circle.badge.checkmark" : "person.crop.circle",
                badge: .none
            )
        }
    }

    private func makeActivityLogRow(score: Int) -> JumpRow {
        let count = store.auditStore.entries.count
        return JumpRow(
            id: "quick-activity-log",
            action: .openActivityLog,
            title: "操作记录",
            subtitle: "查看全库变动历史、字段新旧值与选择性还原（⌘7）",
            matchReason: count == 0 ? "全库操作审计日志" : "共 \(count) 条操作记录 · 支持筛选与定向还原",
            displayColor: .teal,
            isArchived: false,
            yearLabel: "",
            score: score,
            iconName: "clock.arrow.circlepath",
            badge: .none
        )
    }

    private func resultHeader(count: Int) -> String {
        trimmedQuery.isEmpty
            ? "快速定位 · 临近死线、最近在办、操作记录与跨案枢纽"
            : "搜索结果 · \(count)"
    }

    var body: some View {
        let rows = currentRows()
        let cardShape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return ZStack {
            Color.black.opacity(0.28)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    dismiss()
                }

            card(rows: rows)
                .frame(width: 560)
                .frame(maxHeight: 460)
                .background {
                    ZStack {
                        cardShape.fill(.ultraThinMaterial)
                        cardShape.fill(
                            NetlasTheme.Surface.surfaceRaised
                                .opacity(colorScheme == .dark ? 0.56 : 0.74)
                        )
                    }
                }
                .glassEffect(.regular, in: cardShape)
                .clipShape(cardShape)
                .overlay {
                    cardShape.strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(colorScheme == .dark ? 0.16 : 0.75),
                                NetlasTheme.Stroke.subtle,
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
                }
                .contentShape(cardShape)
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.38 : 0.22), radius: 28, y: 12)
                .onKeyPress(.downArrow) {
                    moveSelection(by: 1, rows: currentRows())
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    moveSelection(by: -1, rows: currentRows())
                    return .handled
                }
                .onKeyPress(.return, phases: .down) { press in
                    guard !isSearchFocused else { return .ignored }
                    activateSelection(
                        rows: currentRows(),
                        openInRelationGraph: press.modifiers.contains(.command)
                    )
                    return .handled
                }
                .onKeyPress(.escape) {
                    dismiss()
                    return .handled
                }

            Button("") {
                activateSelection(rows: currentRows(), openInRelationGraph: true)
            }
            .keyboardShortcut(.return, modifiers: [.command])
            .frame(width: 0, height: 0)
            .opacity(0)
        }
        .onExitCommand {
            dismiss()
        }
        .onAppear {
            DispatchQueue.main.async {
                isSearchFocused = true
            }
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
        .onChange(of: includeArchived) { _, _ in
            selectedIndex = 0
        }
        .onChange(of: rows.count) { _, count in
            if count == 0 {
                selectedIndex = 0
            } else {
                selectedIndex = min(selectedIndex, count - 1)
            }
        }
    }

    private func card(rows: [JumpRow]) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: NetlasTheme.Space.s8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(NetlasTheme.Text.secondary)

                TextField(
                    "",
                    text: $query,
                    prompt: Text("搜索案件、案号、当事人、节点、文档、外链或人员…")
                )
                .textFieldStyle(.plain)
                .font(NetlasTheme.TypeScale.section)
                .focused($isSearchFocused)
                .onKeyPress(.downArrow) {
                    moveSelection(by: 1, rows: currentRows())
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    moveSelection(by: -1, rows: currentRows())
                    return .handled
                }
                .onKeyPress(.escape) {
                    dismiss()
                    return .handled
                }
                .onSubmit {
                    activateSelection(
                        rows: currentRows(),
                        openInRelationGraph: NSEvent.modifierFlags.contains(.command)
                    )
                }

                Toggle("含已归档", isOn: $includeArchived)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(NetlasTheme.TypeScale.caption)
                    .fixedSize()

                if !query.isEmpty {
                    Button {
                        query = ""
                        isSearchFocused = true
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
                    .help("清空搜索")
                }
            }
            .padding(.horizontal, NetlasTheme.Space.s16)
            .padding(.vertical, NetlasTheme.Space.s12)

            Rectangle()
                .fill(NetlasTheme.Stroke.subtle.opacity(0.55))
                .frame(height: 0.75)

            HStack {
                Text(resultHeader(count: rows.count))
                    .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                    .foregroundStyle(NetlasTheme.Text.secondary)
                Spacer()
            }
            .padding(.horizontal, NetlasTheme.Space.s16)
            .padding(.top, NetlasTheme.Space.s8)
            .padding(.bottom, NetlasTheme.Space.s4)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if rows.isEmpty {
                            emptyResults
                        } else {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                                resultRow(row, index: index)
                                    .id(row.id)
                            }
                        }
                    }
                    .padding(.bottom, NetlasTheme.Space.s8)
                }
                .frame(maxHeight: 300)
                .onChange(of: keyboardScrollToken) { _, _ in
                    let latest = currentRows()
                    guard latest.indices.contains(selectedIndex) else { return }
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo(latest[selectedIndex].id)
                    }
                }
                .onChange(of: query) { _, _ in
                    if let first = currentRows().first {
                        proxy.scrollTo(first.id, anchor: .top)
                    }
                }
                .onChange(of: includeArchived) { _, _ in
                    if let first = currentRows().first {
                        proxy.scrollTo(first.id, anchor: .top)
                    }
                }
            }

            Rectangle()
                .fill(NetlasTheme.Stroke.subtle.opacity(0.55))
                .frame(height: 0.75)

            HStack {
                Text("↩ 聚焦定位 · ⌘↩ 关系图谱 · ↑↓ 选择 · Esc 关闭")
                    .font(NetlasTheme.TypeScale.captionCompact)
                    .foregroundStyle(NetlasTheme.Text.tertiary)
                Spacer()
            }
            .padding(.horizontal, NetlasTheme.Space.s16)
            .frame(height: 26)
            .background(NetlasTheme.Surface.headerBar.opacity(0.28))
        }
    }

    private var emptyResults: some View {
        VStack(spacing: NetlasTheme.Space.s6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 20, weight: .light))
                .foregroundStyle(NetlasTheme.Text.tertiary)
            Text("未找到匹配项")
                .font(NetlasTheme.TypeScale.bodySmallSemibold)
                .foregroundStyle(NetlasTheme.Text.secondary)
            Text(includeArchived ? "可尝试案号、当事人、节点标题或跨案备注片段。" : "打开「含已归档」可同时检索历史归档案件。")
                .font(NetlasTheme.TypeScale.captionRegular)
                .foregroundStyle(NetlasTheme.Text.tertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }

    private func resultRow(_ row: JumpRow, index: Int) -> some View {
        let isSelected = index == selectedIndex

        return HStack(alignment: .top, spacing: NetlasTheme.Space.s8) {
            ZStack {
                RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
                    .fill(row.displayColor.opacity(0.14))
                    .frame(width: 28, height: 28)

                Image(systemName: row.iconName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(row.displayColor)
            }
            .padding(.top, 1)

            VStack(alignment: .leading, spacing: NetlasTheme.Space.s2) {
                HStack(spacing: NetlasTheme.Space.s6) {
                    Text(row.title)
                        .font(NetlasTheme.TypeScale.bodySmallSemibold)
                        .foregroundStyle(NetlasTheme.Text.primary)
                        .lineLimit(1)

                    rowBadgeView(row.badge)

                    Spacer(minLength: 4)
                }

                if !row.subtitle.isEmpty {
                    Text(row.subtitle)
                        .font(NetlasTheme.TypeScale.captionRegular)
                        .foregroundStyle(NetlasTheme.Text.secondary)
                        .lineLimit(1)
                }

                Text(row.matchReason)
                    .font(NetlasTheme.TypeScale.captionRegular)
                    .foregroundStyle(NetlasTheme.Text.tertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 0)

            Image(systemName: "arrow.turn.down.left")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(NetlasTheme.Text.tertiary)
                .padding(.top, NetlasTheme.Space.s4)
                .opacity(isSelected ? 1 : 0)
        }
        .padding(.horizontal, NetlasTheme.Space.s16)
        .padding(.vertical, NetlasTheme.Space.s8)
        .background(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
        .overlay(alignment: .leading) {
            if isSelected {
                Rectangle()
                    .fill(Color.accentColor)
                    .frame(width: 2)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            activate(row, openInRelationGraph: NSEvent.modifierFlags.contains(.command))
        }
        .onHover { hovering in
            if hovering {
                selectedIndex = index
            }
        }
    }

    @ViewBuilder
    private func rowBadgeView(_ badge: JumpRowBadge) -> some View {
        switch badge {
        case .none:
            EmptyView()
        case .archived(let year):
            archivedBadge(year)
        case .tone(let text, let tone):
            NetlasPill(
                text: text,
                style: .tone(tone),
                size: .compact
            )
        case .subtle(let text):
            NetlasPill(
                text: text,
                style: .subtle,
                size: .compact
            )
        }
    }

    private func archivedBadge(_ year: String) -> some View {
        NetlasPill(
            text: year.isEmpty ? "已归档" : "已归档 · \(year)",
            style: .tone(NetlasTheme.Semantic.warning),
            size: .compact
        )
    }

    private func iconName(for match: QuickSearchMatch) -> String {
        switch match.focus {
        case .project:
            return "briefcase.fill"
        case .node(let nodeID):
            return store.node(with: nodeID)?.kind.systemImage ?? "circle.fill"
        case .person(let personID):
            return store.person(id: personID)?.kind.systemImage ?? "person.fill"
        }
    }

    private func makeRow(_ match: QuickSearchMatch) -> JumpRow {
        JumpRow(
            id: match.id,
            action: .target(match.quickJumpTarget),
            title: match.title,
            subtitle: match.subtitle,
            matchReason: match.matchReason,
            displayColor: match.displayColor,
            isArchived: match.isArchived,
            yearLabel: match.yearLabel,
            score: match.score,
            iconName: iconName(for: match),
            badge: match.isArchived ? .archived(match.yearLabel) : .none
        )
    }

    private func makePersonRow(_ match: PersonSearchMatch) -> JumpRow {
        JumpRow(
            id: match.id,
            action: .target(match.target),
            title: match.name,
            subtitle: match.subtitle,
            matchReason: match.matchReason,
            displayColor: .teal,
            isArchived: false,
            yearLabel: "",
            score: match.score,
            iconName: match.kind.systemImage,
            badge: .none
        )
    }

    // MARK: - Quick Picks

    private func quickPickRows() -> [JumpRow] {
        let now = Date.minuteQuantizedNow
        let activeByID = Dictionary(
            store.data.projects.filter { !$0.isArchived }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        // 1. 逾期或 7 天内临近法定死线节点（最多 4 条）
        let urgentNodes = Array(
            store.data.nodes
                .filter { node in
                    guard activeByID[node.projectID] != nil, !node.status.isTerminal else { return false }
                    if node.isOverdue(relativeTo: now) { return true }
                    return node.deadlineKind == .statutory && node.daysUntilDeadline(relativeTo: now) <= 7
                }
                .sorted { lhs, rhs in
                    let lhsOverdue = lhs.isOverdue(relativeTo: now)
                    let rhsOverdue = rhs.isOverdue(relativeTo: now)
                    if lhsOverdue != rhsOverdue { return lhsOverdue }
                    let lhsStatutory = lhs.deadlineKind == .statutory
                    let rhsStatutory = rhs.deadlineKind == .statutory
                    if lhsStatutory != rhsStatutory { return lhsStatutory }
                    if lhs.end != rhs.end { return lhs.end < rhs.end }
                    return lhs.id.uuidString < rhs.id.uuidString
                }
                .prefix(4)
        )
        let urgentRows = urgentNodes.compactMap { node -> JumpRow? in
            guard let project = activeByID[node.projectID] else { return nil }
            let isOverdue = node.isOverdue(relativeTo: now)
            let subtitle = [project.name, project.effectiveCaseNumber]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
            let deadlineLabel = store.vocabulary.deadlineLabel(for: node.deadlineKind)
            let countdown = node.deadlineCountdownLabel(relativeTo: now)
            return JumpRow(
                id: "quick-urgent-\(node.id.uuidString)",
                action: .target(.focus(.node(node.id))),
                title: node.title,
                subtitle: subtitle,
                matchReason: "\(deadlineLabel) · \(countdown)",
                displayColor: project.displayColor,
                isArchived: false,
                yearLabel: yearLabel(for: node.end),
                score: 0,
                iconName: node.kind.systemImage,
                badge: .tone("逾期 / 临近死线", isOverdue ? NetlasTheme.Semantic.overdue : NetlasTheme.Semantic.warning)
            )
        }

        // 2. 最近在办案件（最多 5 条：MRU 优先，不足从在办列表补足）
        var pickedProjectIDs = Set<UUID>()
        var recentRows: [JumpRow] = []
        for pid in store.recentProjectIDs {
            guard let project = activeByID[pid], pickedProjectIDs.insert(pid).inserted else { continue }
            recentRows.append(makeActiveProjectRow(project, isRecent: true))
            if recentRows.count == 5 { break }
        }
        if recentRows.count < 5 {
            for project in store.activeProjects where !project.isArchived {
                guard pickedProjectIDs.insert(project.id).inserted else { continue }
                recentRows.append(makeActiveProjectRow(project, isRecent: false))
                if recentRows.count == 5 { break }
            }
        }

        // 3. 操作记录（⌘7）
        let activityRow = makeActivityLogRow(score: 0)

        // 4. 跨案枢纽节点（最多 3 条）+ 历史归档案件（开启「含已归档」时最多 2 条）
        let urgentNodeIDs = Set(urgentNodes.map(\.id))
        let crossDegrees = crossCaseDegrees()
        let hubNodes = store.data.nodes
            .filter { node in
                guard (crossDegrees[node.id] ?? 0) > 0 else { return false }
                if urgentNodeIDs.contains(node.id) { return false }
                if !includeArchived, store.project(with: node.projectID)?.isArchived == true {
                    return false
                }
                return true
            }
            .sorted { lhs, rhs in
                let lhsDegree = crossDegrees[lhs.id] ?? 0
                let rhsDegree = crossDegrees[rhs.id] ?? 0
                if lhsDegree != rhsDegree { return lhsDegree > rhsDegree }
                if lhs.start != rhs.start { return lhs.start > rhs.start }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            .prefix(3)
        let hubRows = hubNodes.map { makeRow(makeHubPick($0, degree: crossDegrees[$0.id] ?? 0)) }

        let archivedRows: [JumpRow] = includeArchived
            ? store.data.projects
                .filter(\.isArchived)
                .sorted { $0.name < $1.name }
                .prefix(2)
                .map { makeRow(makeProjectPick($0, reason: "历史归档\(store.vocabulary.projectNoun)")) }
            : []

        return urgentRows + recentRows + [activityRow] + hubRows + archivedRows
    }

    private func makeActiveProjectRow(_ project: Project, isRecent: Bool) -> JumpRow {
        let subtitle = [project.effectiveCaseNumber, store.partyDisplayText(for: project)]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        let noun = store.vocabulary.projectNoun
        let badge: JumpRowBadge = isRecent
            ? .tone("最近在办", NetlasTheme.Semantic.info)
            : .subtle("在办\(noun)")
        let reason = isRecent
            ? "最近聚焦\(noun) · ↩ 聚焦 · ⌘↩ 关系图谱"
            : "在办\(noun) · ↩ 聚焦 · ⌘↩ 关系图谱"
        return JumpRow(
            id: "quick-recent-\(project.id.uuidString)",
            action: .target(.focus(.project(project.id))),
            title: project.name,
            subtitle: subtitle,
            matchReason: reason,
            displayColor: project.displayColor,
            isArchived: false,
            yearLabel: projectYearLabel(project),
            score: 0,
            iconName: "briefcase.fill",
            badge: badge
        )
    }

    private func makeProjectPick(_ project: Project, reason: String) -> QuickSearchMatch {
        let subtitle = [project.effectiveCaseNumber, store.partyDisplayText(for: project)]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        return QuickSearchMatch(
            id: "quick-project-\(project.id.uuidString)",
            focus: .project(project.id),
            title: project.name,
            subtitle: subtitle,
            matchReason: reason,
            color: project.color,
            customColorHex: project.customColorHex,
            isArchived: project.isArchived,
            yearLabel: projectYearLabel(project),
            score: 0
        )
    }

    private func makeHubPick(_ node: Node, degree: Int) -> QuickSearchMatch {
        let project = store.project(with: node.projectID)
        let subtitle = [project?.name, project?.effectiveCaseNumber]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        return QuickSearchMatch(
            id: "quick-hub-\(node.id.uuidString)",
            focus: .node(node.id),
            title: node.title,
            subtitle: subtitle,
            matchReason: "跨案枢纽 · \(degree) 条跨案关联",
            color: project?.color ?? .blue,
            customColorHex: project?.customColorHex,
            isArchived: project?.isArchived ?? false,
            yearLabel: yearLabel(for: node.start),
            score: 0
        )
    }

    private func crossCaseDegrees() -> [UUID: Int] {
        let projectByNodeID = Dictionary(uniqueKeysWithValues: store.data.nodes.map { ($0.id, $0.projectID) })
        var degrees: [UUID: Int] = [:]
        for link in store.data.links {
            guard let sourceProject = projectByNodeID[link.sourceNodeID],
                  let targetProject = projectByNodeID[link.targetNodeID],
                  sourceProject != targetProject else { continue }
            degrees[link.sourceNodeID, default: 0] += 1
            degrees[link.targetNodeID, default: 0] += 1
        }
        return degrees
    }

    private func projectYearLabel(_ project: Project) -> String {
        if let caseNumber = project.effectiveCaseNumber,
           let range = caseNumber.range(of: #"\d{4}"#, options: .regularExpression) {
            return String(caseNumber[range])
        }
        if let earliest = store.nodes(in: project.id).first?.start {
            return yearLabel(for: earliest)
        }
        return ""
    }

    private func yearLabel(for date: Date) -> String {
        String(Calendar.current.component(.year, from: date))
    }

    // MARK: - Selection & Dismissal

    private func moveSelection(by delta: Int, rows: [JumpRow]) {
        guard !rows.isEmpty else { return }
        selectedIndex = min(max(0, selectedIndex + delta), rows.count - 1)
        keyboardScrollToken &+= 1
    }

    private func activateSelection(rows: [JumpRow], openInRelationGraph: Bool = false) {
        guard rows.indices.contains(selectedIndex) else { return }
        activate(rows[selectedIndex], openInRelationGraph: openInRelationGraph)
    }

    private func activate(_ row: JumpRow, openInRelationGraph: Bool = false) {
        guard store.showQuickJump else { return }
        switch row.action {
        case .target(let target):
            switch target {
            case .focus(let focus):
                switch focus {
                case .project(let projectID):
                    if store.project(with: projectID)?.isArchived == true {
                        store.showArchivedProjects = true
                    }
                    store.focusSingleCase(projectID)
                    if openInRelationGraph {
                        store.focusInRelationGraph(.project(projectID))
                    } else {
                        store.requestReturnToWorkspace = true
                    }
                case .node(let nodeID):
                    if openInRelationGraph {
                        store.focusInRelationGraph(.node(nodeID))
                    } else if let node = store.node(with: nodeID) {
                        if store.project(with: node.projectID)?.isArchived == true {
                            store.showArchivedProjects = true
                        }
                        store.focusSingleCase(node.projectID)
                        store.selectedNodeID = node.id
                        store.requestReturnToWorkspace = true
                    }
                case .person(let personID):
                    if openInRelationGraph {
                        store.focusPersonInRelationGraph(personID)
                    } else {
                        store.openPerson(personID)
                    }
                }
            case .person(let personID):
                if openInRelationGraph {
                    store.focusPersonInRelationGraph(personID)
                } else {
                    store.openPerson(personID)
                }
            }
        case .openActivityLog:
            store.openActivityLog()
        case .selectOperator(let operatorID):
            if operatorID == store.operatorStore.currentOperatorID {
                store.openActivityLog()
            } else {
                _ = store.operatorStore.selectOperator(id: operatorID)
            }
        }
        dismiss()
    }

    private func dismiss() {
        store.showQuickJump = false
    }
}
