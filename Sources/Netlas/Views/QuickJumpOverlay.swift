import SwiftUI

/// 全局快速定位浮层：在办/归档案件、节点与跨案备注的统一检索入口。
struct QuickJumpOverlay: View {
    @ObservedObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme

    @State private var query = ""
    @State private var includeArchived = true
    @State private var selectedIndex = 0
    @FocusState private var isSearchFocused: Bool

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var results: [QuickSearchMatch] {
        if trimmedQuery.isEmpty {
            return quickPicks
        }
        return RelationGraphEngine.search(
            query: trimmedQuery,
            data: store.data,
            includeArchived: includeArchived
        )
    }

    private var resultHeader: String {
        trimmedQuery.isEmpty
            ? "快速定位 · 历史归档与跨案枢纽"
            : "搜索结果 · \(results.count)"
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.28)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    dismiss()
                }

            card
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
                    moveSelection(by: 1)
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    moveSelection(by: -1)
                    return .handled
                }
                .onKeyPress(.return) {
                    activateSelection()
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
        .onChange(of: results.count) { _, count in
            if count == 0 {
                selectedIndex = 0
            } else {
                selectedIndex = min(selectedIndex, count - 1)
            }
        }
    }

    private var card: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.secondary)

                TextField(
                    "",
                    text: $query,
                    prompt: Text("搜索在办与已归档案件、案号、当事人、节点或跨案备注…")
                )
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .focused($isSearchFocused)
                .onKeyPress(.downArrow) {
                    moveSelection(by: 1)
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    moveSelection(by: -1)
                    return .handled
                }
                .onKeyPress(.return) {
                    activateSelection()
                    return .handled
                }
                .onKeyPress(.escape) {
                    dismiss()
                    return .handled
                }
                .onSubmit {
                    activateSelection()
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
                Text(resultHeader)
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

            ScrollView {
                LazyVStack(spacing: 0) {
                    if results.isEmpty {
                        emptyResults
                    } else {
                        ForEach(results.indices, id: \.self) { index in
                            resultRow(results[index], index: index)
                        }
                    }
                }
                .padding(.bottom, 8)
            }
            .frame(maxHeight: 300)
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

    private func resultRow(_ match: QuickSearchMatch, index: Int) -> some View {
        let isSelected = index == selectedIndex

        return HStack(alignment: .top, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(match.displayColor.opacity(0.14))
                    .frame(width: 28, height: 28)

                Image(systemName: iconName(for: match))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(match.displayColor)
            }
            .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(match.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if match.isArchived {
                        archivedBadge(match.yearLabel)
                    }

                    Spacer(minLength: 4)
                }

                if !match.subtitle.isEmpty {
                    Text(match.subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Text(match.matchReason)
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
            activate(match)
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
        }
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
        let subtitle = [project.caseNumber, store.partyDisplayText(for: project)]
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
        let subtitle = [project?.name, project?.caseNumber]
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
        if let caseNumber = project.caseNumber,
           let range = caseNumber.range(of: #"\d{4}"#, options: .regularExpression) {
            return String(caseNumber[range])
        }
        if let earliest = store.data.nodes
            .filter({ $0.projectID == project.id })
            .map(\.start)
            .min() {
            return yearLabel(for: earliest)
        }
        return ""
    }

    private func yearLabel(for date: Date) -> String {
        String(Calendar.current.component(.year, from: date))
    }

    // MARK: - Selection & Dismissal

    private func moveSelection(by delta: Int) {
        guard !results.isEmpty else { return }
        selectedIndex = min(max(0, selectedIndex + delta), results.count - 1)
    }

    private func activateSelection() {
        guard results.indices.contains(selectedIndex) else { return }
        activate(results[selectedIndex])
    }

    private func activate(_ match: QuickSearchMatch) {
        store.focusInRelationGraph(match.focus)
        store.showQuickJump = false
    }

    private func dismiss() {
        store.showQuickJump = false
    }
}
