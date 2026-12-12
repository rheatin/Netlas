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

    /// 统一行模型：关系图谱命中与人员命中共用同一选择/键盘导航。
    private struct JumpRow: Identifiable {
        let id: String
        let target: QuickJumpTarget
        let title: String
        let subtitle: String
        let matchReason: String
        let displayColor: Color
        let isArchived: Bool
        let yearLabel: String
        let score: Int
        let iconName: String
    }

    private func currentRows() -> [JumpRow] {
        var hasher = Hasher()
        hasher.combine(store.dataRevision)
        hasher.combine(trimmedQuery)
        hasher.combine(includeArchived)
        return rowsMemo.resolve(key: hasher.finalize()) {
            computeRows()
        }
    }

    private func computeRows() -> [JumpRow] {
        if trimmedQuery.isEmpty {
            return quickPicks.map(makeRow)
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
        return (entityRows + personRows).sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.isArchived != rhs.isArchived { return !lhs.isArchived }
            if lhs.yearLabel != rhs.yearLabel { return lhs.yearLabel > rhs.yearLabel }
            if lhs.title != rhs.title { return lhs.title < rhs.title }
            return lhs.id < rhs.id
        }
    }

    private func resultHeader(count: Int) -> String {
        trimmedQuery.isEmpty
            ? "快速定位 · 历史归档与跨案枢纽"
            : "搜索结果 · \(count)"
    }

    var body: some View {
        let rows = currentRows()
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
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.20 : 0.10), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.30), radius: 28, y: 14)
                .onKeyPress(.downArrow) {
                    moveSelection(by: 1, rows: currentRows())
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    moveSelection(by: -1, rows: currentRows())
                    return .handled
                }
                .onKeyPress(.return) {
                    activateSelection(rows: currentRows())
                    return .handled
                }
                .onKeyPress(.escape) {
                    dismiss()
                    return .handled
                }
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
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.secondary)

                TextField(
                    "",
                    text: $query,
                    prompt: Text("搜索案件、案号、当事人、节点、文档、外链或人员…")
                )
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .focused($isSearchFocused)
                .onKeyPress(.downArrow) {
                    moveSelection(by: 1, rows: currentRows())
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    moveSelection(by: -1, rows: currentRows())
                    return .handled
                }
                .onKeyPress(.return) {
                    activateSelection(rows: currentRows())
                    return .handled
                }
                .onKeyPress(.escape) {
                    dismiss()
                    return .handled
                }
                .onSubmit {
                    activateSelection(rows: currentRows())
                }

                Toggle("含已归档", isOn: $includeArchived)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.system(size: 11))
                    .fixedSize()

                if !query.isEmpty {
                    Button {
                        query = ""
                        isSearchFocused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("清空搜索")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            HStack {
                Text(resultHeader(count: rows.count))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("↑↓ 选择 · ↩ 定位 · esc 关闭")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.top, 9)
            .padding(.bottom, 5)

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
                    .padding(.bottom, 8)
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
        }
    }

    private var emptyResults: some View {
        VStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 20, weight: .light))
                .foregroundStyle(.tertiary)
            Text("未找到匹配项")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(includeArchived ? "可尝试案号、当事人、节点标题或跨案备注片段。" : "打开「含已归档」可同时检索历史归档案件。")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }

    private func resultRow(_ row: JumpRow, index: Int) -> some View {
        let isSelected = index == selectedIndex

        return HStack(alignment: .top, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(row.displayColor.opacity(0.14))
                    .frame(width: 28, height: 28)

                Image(systemName: row.iconName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(row.displayColor)
            }
            .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(row.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if row.isArchived {
                        archivedBadge(row.yearLabel)
                    }

                    Spacer(minLength: 4)
                }

                if !row.subtitle.isEmpty {
                    Text(row.subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Text(row.matchReason)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 0)

            Image(systemName: "arrow.turn.down.left")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.tertiary)
                .padding(.top, 4)
                .opacity(isSelected ? 1 : 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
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
            activate(row)
        }
        .onHover { hovering in
            if hovering {
                selectedIndex = index
            }
        }
    }

    private func archivedBadge(_ year: String) -> some View {
        Text(year.isEmpty ? "已归档" : "已归档 · \(year)")
            .font(.system(size: 8.5, weight: .semibold))
            .foregroundStyle(colorScheme == .dark ? Color.orange.opacity(0.95) : Color(red: 0.62, green: 0.40, blue: 0.12))
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(Color.orange.opacity(0.14), in: Capsule())
            .overlay {
                Capsule().strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.75)
            }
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
            target: match.quickJumpTarget,
            title: match.title,
            subtitle: match.subtitle,
            matchReason: match.matchReason,
            displayColor: match.displayColor,
            isArchived: match.isArchived,
            yearLabel: match.yearLabel,
            score: match.score,
            iconName: iconName(for: match)
        )
    }

    private func makePersonRow(_ match: PersonSearchMatch) -> JumpRow {
        JumpRow(
            id: match.id,
            target: match.target,
            title: match.name,
            subtitle: match.subtitle,
            matchReason: match.matchReason,
            displayColor: .teal,
            isArchived: false,
            yearLabel: "",
            score: match.score,
            iconName: match.kind.systemImage
        )
    }

    // MARK: - Quick Picks

    private var quickPicks: [QuickSearchMatch] {
        var picks: [QuickSearchMatch] = []

        let archivedProjects = store.data.projects
            .filter(\.isArchived)
            .sorted { $0.name < $1.name }
        for project in archivedProjects {
            picks.append(makeProjectPick(project, reason: "历史归档案件"))
        }

        let crossDegrees = crossCaseDegrees()
        let hubNodes = store.data.nodes
            .filter { (crossDegrees[$0.id] ?? 0) > 0 }
            .sorted { lhs, rhs in
                let lhsDegree = crossDegrees[lhs.id] ?? 0
                let rhsDegree = crossDegrees[rhs.id] ?? 0
                if lhsDegree != rhsDegree { return lhsDegree > rhsDegree }
                if lhs.start != rhs.start { return lhs.start > rhs.start }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            .prefix(6)

        for node in hubNodes {
            picks.append(makeHubPick(node, degree: crossDegrees[node.id] ?? 0))
        }

        if includeArchived {
            return picks
        }
        return picks.filter { !$0.isArchived }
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

    private func activateSelection(rows: [JumpRow]) {
        guard rows.indices.contains(selectedIndex) else { return }
        activate(rows[selectedIndex])
    }

    private func activate(_ row: JumpRow) {
        switch row.target {
        case .focus(let focus):
            store.focusInRelationGraph(focus)
        case .person(let personID):
            store.openPerson(personID)
        }
        store.showQuickJump = false
    }

    private func dismiss() {
        store.showQuickJump = false
    }
}
