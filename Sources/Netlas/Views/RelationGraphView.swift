import SwiftUI

private enum RelationPerspective: String, CaseIterable, Identifiable, Hashable {
    case node
    case project
    case person

    var id: String { rawValue }

    var title: String {
        switch self {
        case .node: return "节点"
        case .project: return "案件"
        case .person: return "人员"
        }
    }
}

private enum RelationLayoutMode: String, CaseIterable, Identifiable, Hashable {
    case flow
    case radial

    var id: String { rawValue }

    var title: String {
        switch self {
        case .flow: return "流式"
        case .radial: return "辐射"
        }
    }
}

private enum RelationLOD {
    case detail
    case compact
    case overview

    static func forZoom(_ zoom: CGFloat) -> RelationLOD {
        if zoom >= 0.70 { return .detail }
        if zoom >= 0.42 { return .compact }
        return .overview
    }
}

/// 无时间轴关系图谱：以焦点为中心、可无限穿透的语义关系网。
struct RelationGraphView: View {
    let store: AppStore
    @Environment(\.colorScheme) private var colorScheme

    @State private var layoutMode: RelationLayoutMode = .flow
    @State private var includeArchived = true
    @State private var includeAllCasesInProjectMode = false
    @State private var includePartyLinks = true
    @State private var allowedLinkKinds = Set(LinkKind.allCases)
    @State private var zoom: CGFloat = 1
    @State private var pinchBaseZoom: CGFloat?
    @State private var pinchAnchorContent: CGPoint?
    @State private var zoomAnchor: CGPoint?
    @State private var zoomAnchorViewport: UnitPoint = .center
    @State private var scrollOffsetBox = ScrollOffsetBox()
    @State private var highlightedItemID: UUID?
    @State private var lastViewportWidth: CGFloat = 0
    /// 图谱子集与布局缓存：hover / 缩放 / 开合 Inspector 不再重跑 BFS 或布局。
    @State private var subgraphMemo = LayoutMemo<RelationSubgraph>()
    @State private var layoutMemo = LayoutMemo<RelationLayoutResult>()

    private struct FitKey: Hashable {
        let focus: RelationFocus?
        let layoutMode: RelationLayoutMode
        let includeArchived: Bool
        let allowedLinkKinds: Set<LinkKind>
        let includeAllCasesInProjectMode: Bool
        let includePartyLinks: Bool
    }

    private struct ColumnHeader: Identifiable {
        let id: String
        let title: String
        let x: CGFloat
        let y: CGFloat
        let tint: Color
    }

    var body: some View {
        if store.data.projects.isEmpty {
            EmptyWorkspaceWelcomeView(store: store)
        } else {
            populatedBody
        }
    }

    private var populatedBody: some View {
        ZStack {
            WarmCanvasBackground()

            VStack(spacing: 0) {
                controlBar

                if let current = currentSubgraph(), !includeArchived, current.hiddenArchivedCount > 0 {
                    hiddenArchiveBanner(count: current.hiddenArchivedCount)
                }

                graphArea
            }
            .padding(.top, NetlasTheme.Layout.floatingToolbarHeight)
        }
        .netlasTopToolbarFeather()
        .navigationTitle("")
    }

    // MARK: - Focus Resolution

    private var effectiveFocus: RelationFocus? {
        store.relationFocus ?? defaultFocus
    }

    private var defaultFocus: RelationFocus? {
        let prefersScoped = store.focusedProjectID == nil
            && (store.activeCaseGroup != nil || store.caseFilter.isActive)
        if let selectedNodeID = store.selectedNodeID,
           store.node(with: selectedNodeID) != nil,
           !prefersScoped || store.scopedNodes.contains(where: { $0.id == selectedNodeID }) {
            return .node(selectedNodeID)
        }
        if let focusedProjectID = store.focusedProjectID, store.project(with: focusedProjectID) != nil {
            return .project(focusedProjectID)
        }

        // 案件集 / 侧栏筛选生效时严格使用范围内数据：范围为空则返回 nil，
        // 由视图显示空态，绝不回退到组外全量数据。
        let nodePool = prefersScoped ? store.scopedNodes : store.data.nodes
        let projectPool = prefersScoped ? store.scopedProjects : store.data.projects
        let degrees = linkDegreeByNode()
        if let hub = nodePool.sorted(by: { lhs, rhs in
            let lhsDegree = degrees[lhs.id] ?? 0
            let rhsDegree = degrees[rhs.id] ?? 0
            if lhsDegree != rhsDegree { return lhsDegree > rhsDegree }
            return lhs.id.uuidString < rhs.id.uuidString
        }).first {
            return .node(hub.id)
        }
        if let project = projectPool.first {
            return .project(project.id)
        }
        return nil
    }

    private var defaultProjectID: UUID? {
        if store.focusedProjectID == nil
            && (store.activeCaseGroup != nil || store.caseFilter.isActive) {
            // 范围内为空时不给默认案件，避免把视图拉回组外全量数据。
            return store.scopedProjects.first?.id
        }
        return store.data.projects.first?.id
    }

    private func linkDegreeByNode() -> [UUID: Int] {
        var degrees: [UUID: Int] = [:]
        for link in store.data.links {
            degrees[link.sourceNodeID, default: 0] += 1
            degrees[link.targetNodeID, default: 0] += 1
        }
        return degrees
    }

    private var isCaseMode: Bool {
        switch effectiveFocus {
        case .some(.project):
            return true
        default:
            return false
        }
    }

    private var isPersonMode: Bool {
        switch effectiveFocus {
        case .some(.person):
            return true
        default:
            return false
        }
    }

    private var perspective: RelationPerspective {
        switch effectiveFocus {
        case .some(.project):
            return .project
        case .some(.person):
            return .person
        default:
            return .node
        }
    }

    private var perspectiveBinding: Binding<RelationPerspective> {
        Binding(
            get: { perspective },
            set: { newValue in
                switch newValue {
                case .node:
                    switch effectiveFocus {
                    case .some(.node):
                        break
                    case .some(.project(let projectID)):
                        if let nodeID = representativeNodeID(in: projectID) {
                            store.focusInRelationGraph(.node(nodeID))
                        }
                    case .some(.person(let personID)):
                        if let projectID = store.participations(forPerson: personID).first?.project.id,
                           let nodeID = representativeNodeID(in: projectID) {
                            store.focusInRelationGraph(.node(nodeID))
                        } else if let focus = defaultFocus {
                            store.focusInRelationGraph(focus)
                        }
                    case .none:
                        if let focus = defaultFocus {
                            store.focusInRelationGraph(focus)
                        }
                    }
                case .project:
                    switch effectiveFocus {
                    case .some(.node(let nodeID)):
                        if let node = store.node(with: nodeID) {
                            store.focusInRelationGraph(.project(node.projectID))
                        }
                    case .some(.project):
                        break
                    case .some(.person(let personID)):
                        if let projectID = store.participations(forPerson: personID).first?.project.id {
                            store.focusInRelationGraph(.project(projectID))
                        } else if let projectID = defaultProjectID {
                            store.focusInRelationGraph(.project(projectID))
                        }
                    case .none:
                        if let projectID = defaultProjectID {
                            store.focusInRelationGraph(.project(projectID))
                        }
                    }
                case .person:
                    switch effectiveFocus {
                    case .some(.person):
                        break
                    case .some(.node(let nodeID)):
                        let projectID = store.node(with: nodeID)?.projectID
                        if let focus = defaultPersonFocus(preferringProject: projectID) {
                            store.focusInRelationGraph(focus)
                        }
                    case .some(.project(let projectID)):
                        if let focus = defaultPersonFocus(preferringProject: projectID) {
                            store.focusInRelationGraph(focus)
                        }
                    case .none:
                        if let focus = defaultPersonFocus() {
                            store.focusInRelationGraph(focus)
                        }
                    }
                }
            }
        )
    }

    private func defaultPersonFocus(preferringProject projectID: UUID? = nil) -> RelationFocus? {
        guard !store.data.persons.isEmpty else { return nil }
        if let selectedPersonID = store.selectedPersonID,
           store.person(id: selectedPersonID) != nil {
            return .person(selectedPersonID)
        }

        func conflictCount(for personID: UUID) -> Int {
            store.interestConflicts(involvingPerson: personID).filter { !$0.isSoftHint }.count
        }

        let candidates: [Person]
        if let projectID {
            let inProject = store.data.persons.filter { person in
                store.participations(forPerson: person.id).contains { $0.project.id == projectID }
            }
            candidates = inProject.isEmpty ? store.data.persons : inProject
        } else {
            candidates = store.data.persons
        }

        let list = candidates.isEmpty ? store.data.persons : candidates
        guard let first = list.sorted(by: { lhs, rhs in
            let lhsConflicts = conflictCount(for: lhs.id)
            let rhsConflicts = conflictCount(for: rhs.id)
            if lhsConflicts != rhsConflicts { return lhsConflicts > rhsConflicts }
            let lhsCases = store.referenceCount(forPerson: lhs.id)
            let rhsCases = store.referenceCount(forPerson: rhs.id)
            if lhsConflicts == 0, rhsConflicts == 0 {
                let lhsBridge = lhsCases >= 2 && lhsCases <= RelationGraphEngine.maxPartyCliqueProjects
                let rhsBridge = rhsCases >= 2 && rhsCases <= RelationGraphEngine.maxPartyCliqueProjects
                if lhsBridge != rhsBridge { return lhsBridge }
            }
            if lhsCases != rhsCases { return lhsCases > rhsCases }
            if lhs.name != rhs.name { return lhs.name < rhs.name }
            return lhs.id.uuidString < rhs.id.uuidString
        }).first else { return nil }

        return .person(first.id)
    }

    private func representativeNodeID(in projectID: UUID) -> UUID? {
        if let selectedNodeID = store.selectedNodeID,
           store.node(with: selectedNodeID)?.projectID == projectID {
            return selectedNodeID
        }

        let degrees = linkDegreeByNode()
        return store.nodes(in: projectID).sorted { lhs, rhs in
            let lhsDegree = degrees[lhs.id] ?? 0
            let rhsDegree = degrees[rhs.id] ?? 0
            if lhsDegree != rhsDegree { return lhsDegree > rhsDegree }
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            return lhs.id.uuidString < rhs.id.uuidString
        }.first?.id
    }

    // MARK: - Graph Data

    private func subgraphCacheKey() -> Int {
        var hasher = Hasher()
        hasher.combine(store.dataRevision)
        hasher.combine(effectiveFocus)
        hasher.combine(includeArchived)
        hasher.combine(isCaseMode)
        hasher.combine(includeAllCasesInProjectMode)
        hasher.combine(includePartyLinks)
        for kind in allowedLinkKinds.sorted(by: { $0.rawValue < $1.rawValue }) {
            hasher.combine(kind.rawValue)
        }
        return hasher.finalize()
    }

    private func currentSubgraph() -> RelationSubgraph? {
        guard let focus = effectiveFocus else { return nil }
        let key = subgraphCacheKey()
        return subgraphMemo.resolve(key: key) {
            RelationGraphEngine.extract(
                query: RelationQuery(
                    focus: focus,
                    maxHops: nil,
                    includeArchived: includeArchived,
                    allowedLinkKinds: allowedLinkKinds,
                    includeAllCasesInProjectMode: isCaseMode && includeAllCasesInProjectMode,
                    includePartyLinks: includePartyLinks
                ),
                data: store.data
            )
        }
    }

    private func layoutResult(for subgraph: RelationSubgraph) -> RelationLayoutResult {
        var hasher = Hasher()
        hasher.combine(subgraphCacheKey())
        hasher.combine(layoutMode)
        let key = hasher.finalize()
        return layoutMemo.resolve(key: key) {
            switch layoutMode {
            case .flow:
                return FlowRelationLayout.compute(subgraph: subgraph)
            case .radial:
                return RadialRelationLayout.compute(subgraph: subgraph)
            }
        }
    }

    private var fitKey: FitKey {
        FitKey(
            focus: effectiveFocus,
            layoutMode: layoutMode,
            includeArchived: includeArchived,
            allowedLinkKinds: allowedLinkKinds,
            includeAllCasesInProjectMode: includeAllCasesInProjectMode,
            includePartyLinks: includePartyLinks
        )
    }

    // MARK: - Control Strip

    private var controlBar: some View {
        ViewThatFits(in: .horizontal) {
            unifiedControlBarPill(scrollable: false)
            unifiedControlBarPill(scrollable: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 2)
        .inspectorTrailingPadding(isOpen: store.isInspectorOpen)
    }

    private func unifiedControlBarPill(scrollable: Bool) -> some View {
        GlassEffectContainer(spacing: 8) {
            unifiedControlBarContent(scrollable: scrollable)
                .padding(.horizontal, 10)
                .frame(height: 34)
                .glassEffect(.regular, in: .capsule)
                .overlay {
                    Capsule().strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
                }
                .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
        }
    }

    private var controlDivider: some View {
        Rectangle()
            .fill(NetlasTheme.Stroke.subtle)
            .frame(width: 1, height: 16)
    }

    @ViewBuilder
    private var relationBarControls: some View {
        if let activeFocus = store.relationFocus,
           let badge = focusBadgeInfo(for: activeFocus) {
            relationFocusBadge(info: badge)
            controlDivider
        }
        perspectivePicker
        if isCaseMode {
            controlDivider
            scopePicker
        }
        controlDivider
        layoutPicker
        controlDivider
        archiveToggle
        if isCaseMode {
            controlDivider
            partyLinksToggle
        }
        controlDivider
        linkKindMenu
    }

    @ViewBuilder
    private func unifiedControlBarContent(scrollable: Bool) -> some View {
        HStack(spacing: 8) {
            relationHistoryButtons
            controlDivider
            if scrollable {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        relationBarControls
                    }
                }
            } else {
                relationBarControls
            }
            controlDivider
            itemCountSummary
        }
    }

    private var relationHistoryButtons: some View {
        HStack(spacing: 2) {
            Button {
                store.navigateRelationBack()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(
                        NetlasTheme.Text.primary.opacity(store.canNavigateRelationBack ? 0.85 : 0.28)
                    )
                    .frame(width: 22, height: 24)
                    .contentShape(Circle())
            }
            .buttonStyle(NetlasInteractiveButtonStyle(
                role: .ghost,
                shape: .circle,
                horizontalPadding: 0,
                verticalPadding: 0
            ))
            .disabled(!store.canNavigateRelationBack)
            .help("返回上一个图谱中心（⌘[）")

            Button {
                store.navigateRelationForward()
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(
                        NetlasTheme.Text.primary.opacity(store.canNavigateRelationForward ? 0.85 : 0.28)
                    )
                    .frame(width: 22, height: 24)
                    .contentShape(Circle())
            }
            .buttonStyle(NetlasInteractiveButtonStyle(
                role: .ghost,
                shape: .circle,
                horizontalPadding: 0,
                verticalPadding: 0
            ))
            .disabled(!store.canNavigateRelationForward)
            .help("前进到下一个图谱中心（⌘]）")
        }
        .fixedSize()
    }

    private struct FocusBadgeInfo {
        let title: String
        let systemImage: String
        let tint: Color
    }

    private func focusBadgeInfo(for focus: RelationFocus) -> FocusBadgeInfo? {
        switch focus {
        case .node(let id):
            guard let node = store.node(with: id) else { return nil }
            let tint = store.project(with: node.projectID)?.displayColor ?? .accentColor
            return FocusBadgeInfo(title: node.title, systemImage: node.kind.systemImage, tint: tint)
        case .project(let id):
            guard let project = store.project(with: id) else { return nil }
            return FocusBadgeInfo(title: project.name, systemImage: "briefcase.fill", tint: project.displayColor)
        case .person(let id):
            guard let person = store.person(id: id) else { return nil }
            return FocusBadgeInfo(title: person.name, systemImage: person.kind.systemImage, tint: .teal)
        }
    }

    private func relationFocusBadge(info: FocusBadgeInfo) -> some View {
        HStack(spacing: 4) {
            Image(systemName: info.systemImage)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(info.tint)
            Text(info.title)
                .font(NetlasTheme.TypeScale.caption)
                .foregroundStyle(NetlasTheme.Text.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 140, alignment: .leading)
            Button {
                store.relationFocus = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(NetlasTheme.Text.secondary)
                    .frame(width: 16, height: 16)
                    .contentShape(Circle())
            }
            .buttonStyle(NetlasInteractiveButtonStyle(
                role: .ghost,
                shape: .circle,
                horizontalPadding: 0,
                verticalPadding: 0
            ))
            .help("清除当前图谱焦点")
        }
        .padding(.leading, 7)
        .padding(.trailing, 3)
        .frame(height: 24)
        .background(info.tint.opacity(0.12), in: Capsule())
        .overlay {
            Capsule().strokeBorder(info.tint.opacity(0.28), lineWidth: 0.75)
        }
    }

    private var perspectivePicker: some View {
        CapsuleSegmentedPicker(
            items: RelationPerspective.allCases.map { perspective in
                .init(
                    value: perspective,
                    title: perspective == .project ? store.vocabulary.projectNoun : perspective.title
                )
            },
            selection: perspectiveBinding
        )
    }

    private var scopePicker: some View {
        CapsuleSegmentedPicker(
            items: [
                .init(value: false, title: "仅关联链路"),
                .init(value: true, title: "全盘\(store.vocabulary.projectNoun)")
            ],
            selection: $includeAllCasesInProjectMode
        )
    }

    private var layoutPicker: some View {
        CapsuleSegmentedPicker(
            items: RelationLayoutMode.allCases.map { mode in
                .init(value: mode, title: mode.title)
            },
            selection: $layoutMode
        )
    }

    private var archiveToggle: some View {
        CapsuleFilterToggle(
            title: "穿透归档",
            leadingSystemImage: "archivebox",
            isActive: includeArchived,
            accentColor: Color.accentColor,
            iconColor: Color.accentColor,
            isFlush: true
        ) {
            includeArchived.toggle()
        }
        .help(includeArchived ? "当前会穿透显示历史归档关联项" : "当前隐藏历史归档关联项")
    }

    private var partyLinksToggle: some View {
        CapsuleFilterToggle(
            title: "含当事人关联",
            leadingSystemImage: "person.2.fill",
            isActive: includePartyLinks,
            accentColor: .teal,
            iconColor: .teal,
            isFlush: true
        ) {
            includePartyLinks.toggle()
        }
        .help(includePartyLinks
            ? "当前显示共享当事人与 1 跳人员关系合成的跨案连线"
            : "当前隐藏共享当事人与人员关系合成连线")
    }

    private var linkKindMenu: some View {
        let isFiltered = allowedLinkKinds.count < LinkKind.allCases.count
        return CapsuleMenuButton(
            title: linkKindMenuTitle,
            leadingSystemImage: "line.3.horizontal.decrease.circle",
            isActive: isFiltered,
            popoverMinWidth: 168,
            isFlush: true
        ) { dismiss in
            CapsuleMenuOptionRow(
                title: "全部类型",
                isSelected: allowedLinkKinds.count == LinkKind.allCases.count
            ) {
                allowedLinkKinds = Set(LinkKind.allCases)
                dismiss()
            }
            Divider().padding(.vertical, 2)
            ForEach(LinkKind.allCases) { kind in
                CapsuleMenuOptionRow(
                    title: kind.label,
                    systemImage: kind.systemImage,
                    iconColor: menuKindAccent(kind),
                    isSelected: allowedLinkKinds.contains(kind)
                ) {
                    if allowedLinkKinds.contains(kind) {
                        allowedLinkKinds.remove(kind)
                    } else {
                        allowedLinkKinds.insert(kind)
                    }
                }
            }
        }
        .help("筛选关系类型")
    }

    private func menuKindAccent(_ kind: LinkKind) -> Color {
        switch kind {
        case .dependency: return .secondary
        case .sharedEvidence: return .teal
        case .conflict: return .red
        case .reference:
            return NetlasTheme.Semantic.reference
        }
    }

    private var linkKindMenuTitle: String {
        if allowedLinkKinds.count == LinkKind.allCases.count {
            return "全部类型"
        }
        if allowedLinkKinds.count == 1, let only = allowedLinkKinds.first {
            return only.label
        }
        return "\(allowedLinkKinds.count) 类关联"
    }

    private var itemCountSummary: some View {
        let count = currentSubgraph()?.items.count ?? 0
        return Text("\(count) 项")
            .font(NetlasTheme.TypeScale.captionCompact)
            .netlasNumeric()
            .foregroundStyle(NetlasTheme.Text.secondary)
            .lineLimit(1)
            .fixedSize()
            .help("共 \(count) 项 · 双指捏合或滚轮自由缩放")
    }

    private func hiddenArchiveBanner(count: Int) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "archivebox.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.orange)

            Text("另有 \(count) 个历史归档关联项已隐藏")
                .font(NetlasTheme.TypeScale.bodySmallMedium)
                .foregroundStyle(.primary)

            Spacer(minLength: 8)

            Button("立即穿透显示") {
                includeArchived = true
            }
            .buttonStyle(NetlasInteractiveButtonStyle(
                role: .accent,
                shape: .capsule,
                horizontalPadding: NetlasTheme.Space.s6,
                verticalPadding: NetlasTheme.Space.s4
            ))
            .font(NetlasTheme.TypeScale.caption.weight(.semibold))
            .foregroundStyle(NetlasTheme.Semantic.reference)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(
            LinearGradient(
                colors: [Color.orange.opacity(0.16), Color.indigo.opacity(0.10)],
                startPoint: .leading,
                endPoint: .trailing
            ),
            in: Capsule()
        )
        .padding(.horizontal, 14)
        .padding(.top, 8)
    }

    // MARK: - Graph Area

    private var graphArea: some View {
        GeometryReader { proxy in
            ScrollViewReader { scrollProxy in
                let currentSubgraph = currentSubgraph()
                let currentLayout = currentSubgraph.map(layoutResult(for:))

                ZStack(alignment: .topLeading) {
                    if let currentSubgraph, let currentLayout {
                        graphCanvas(
                            subgraph: currentSubgraph,
                            layout: currentLayout,
                            viewport: proxy.size,
                            scrollProxy: scrollProxy
                        )

                        if currentSubgraph.items.count <= 1 {
                            isolatedOverlay
                        }
                    } else {
                        emptyGraphState
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if let currentLayout {
                        CanvasZoomBar(
                            zoomPercent: Int((zoom * 100).rounded()),
                            onZoomOut: {
                                applyZoom(
                                    zoom / 1.25,
                                    anchor: viewportCenterContentPoint(
                                        viewport: proxy.size,
                                        layout: currentLayout
                                    ),
                                    viewportAnchor: .center,
                                    scrollProxy: scrollProxy,
                                    animated: true
                                )
                            },
                            onZoomIn: {
                                applyZoom(
                                    zoom * 1.25,
                                    anchor: viewportCenterContentPoint(
                                        viewport: proxy.size,
                                        layout: currentLayout
                                    ),
                                    viewportAnchor: .center,
                                    scrollProxy: scrollProxy,
                                    animated: true
                                )
                            },
                            onFit: {
                                fitAndCenter(
                                    viewport: proxy.size,
                                    scrollProxy: scrollProxy,
                                    animated: true
                                )
                            },
                            onResetZoom: {
                                applyZoom(
                                    1.0,
                                    anchor: viewportCenterContentPoint(
                                        viewport: proxy.size,
                                        layout: currentLayout
                                    ),
                                    viewportAnchor: .center,
                                    scrollProxy: scrollProxy,
                                    animated: true
                                )
                            },
                            onCenterFocus: {
                                centerFocus(
                                    viewport: proxy.size,
                                    scrollProxy: scrollProxy,
                                    animated: true
                                )
                            },
                            canZoomOut: zoom > 0.22 + 0.005,
                            canZoomIn: zoom < 2.20 - 0.005
                        )
                        .padding(12)
                        .inspectorTrailingPadding(isOpen: store.isInspectorOpen)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if let currentSubgraph, currentSubgraph.truncatedItemCount > 0 {
                        truncationBanner(
                            itemCount: currentSubgraph.items.count,
                            truncatedCount: currentSubgraph.truncatedItemCount
                        )
                        .padding(.leading, 12)
                        .padding(.top, 8)
                        .allowsHitTesting(false)
                    }
                }
                .onAppear {
                    if store.relationFocus == nil, let focus = defaultFocus {
                        store.relationFocus = focus
                    }
                    lastViewportWidth = proxy.size.width
                    DispatchQueue.main.async {
                        focusAtReadableZoom(
                            viewport: proxy.size,
                            scrollProxy: scrollProxy,
                            animated: false
                        )
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        focusAtReadableZoom(
                            viewport: proxy.size,
                            scrollProxy: scrollProxy,
                            animated: false
                        )
                    }
                }
                .onChange(of: fitKey) { _, _ in
                    DispatchQueue.main.async {
                        focusAtReadableZoom(
                            viewport: proxy.size,
                            scrollProxy: scrollProxy,
                            animated: true
                        )
                    }
                }
                .onChange(of: proxy.size.width) { _, newWidth in
                    let changedSignificantly = abs(newWidth - lastViewportWidth) > 40
                    lastViewportWidth = newWidth
                    guard changedSignificantly else { return }
                    DispatchQueue.main.async {
                        focusAtReadableZoom(
                            viewport: proxy.size,
                            scrollProxy: scrollProxy,
                            animated: true
                        )
                    }
                }
                .onChange(of: store.canvasCommandToken) { _, _ in
                    guard let command = store.lastCanvasCommand else { return }
                    switch command {
                    case .zoomIn:
                        guard let currentLayout else { return }
                        applyZoom(
                            zoom * 1.25,
                            anchor: viewportCenterContentPoint(
                                viewport: proxy.size,
                                layout: currentLayout
                            ),
                            viewportAnchor: .center,
                            scrollProxy: scrollProxy,
                            animated: true
                        )
                    case .zoomOut:
                        guard let currentLayout else { return }
                        applyZoom(
                            zoom / 1.25,
                            anchor: viewportCenterContentPoint(
                                viewport: proxy.size,
                                layout: currentLayout
                            ),
                            viewportAnchor: .center,
                            scrollProxy: scrollProxy,
                            animated: true
                        )
                    case .resetZoom:
                        guard let currentLayout else { return }
                        applyZoom(
                            1.0,
                            anchor: viewportCenterContentPoint(
                                viewport: proxy.size,
                                layout: currentLayout
                            ),
                            viewportAnchor: .center,
                            scrollProxy: scrollProxy,
                            animated: true
                        )
                    case .fitToWindow:
                        fitAndCenter(
                            viewport: proxy.size,
                            scrollProxy: scrollProxy,
                            animated: true
                        )
                    case .centerFocus:
                        centerFocus(
                            viewport: proxy.size,
                            scrollProxy: scrollProxy,
                            animated: true
                        )
                    }
                }
            }
        }
    }

    private func graphCanvas(
        subgraph: RelationSubgraph,
        layout: RelationLayoutResult,
        viewport: CGSize,
        scrollProxy: ScrollViewProxy
    ) -> some View {
        let scaledSize = CGSize(
            width: layout.size.width * zoom,
            height: layout.size.height * zoom
        )
        let lod = RelationLOD.forZoom(zoom)
        let primaryKinds = primaryLinkKindByItem(layout: layout)

        return ScrollView([.horizontal, .vertical]) {
            ZStack(alignment: .topLeading) {
                Color.clear
                    .frame(width: layout.size.width, height: layout.size.height)
                    .contentShape(Rectangle())
                    .onTapGesture { store.selectedNodeID = nil }

                canvasBackdrop(layout: layout)
                edgeCanvas(layout: layout)
                    .zIndex(0)

                // 适配缩放常落在 compact（0.42–0.70）：列头与边注是图谱关键信息，
                // 只在 overview（<0.42）隐藏，compact 也显示，否则默认视图丢信息。
                if layoutMode == .flow && lod != .overview {
                    columnHeaders(layout: layout, subgraph: subgraph)
                    lateralShelfHeader(layout: layout)
                }

                if lod != .overview {
                    edgePills(layout: layout)
                }

                ForEach(layout.placed) { placed in
                    RelationCardView(
                        placed: placed,
                        isCaseMode: isCaseMode,
                        isPersonMode: isPersonMode,
                        isHighlighted: highlightedItemID == placed.item.id,
                        lod: lod,
                        projectNoun: store.vocabulary.projectNoun,
                        primaryLinkKind: primaryKinds[placed.item.id],
                        onSelect: { select(placed.item) },
                        onRecenter: { recenter(placed.item) },
                        onShowNode: { showNode(placed.item) },
                        onSwitchCase: { switchToCase(placed.item) },
                        onOpenPerson: { store.openPerson(placed.item.id) },
                        onOpenInGantt: {
                            store.focusSingleCase(placed.item.id)
                            store.requestedView = .gantt
                        },
                        onOpenInNetwork: {
                            store.focusSingleCase(placed.item.id)
                            store.requestedView = .network
                        },
                        onOpenDossier: {
                            store.focusSingleCase(placed.item.id)
                            store.openCaseDossier(placed.item.id)
                        },
                        onEditProject: {
                            store.editingProjectID = placed.item.id
                        },
                        onReturnToWorkspace: {
                            store.focusSingleCase(placed.item.id)
                            store.requestReturnToWorkspace = true
                        }
                    )
                    .equatable()
                    .position(x: placed.rect.midX, y: placed.rect.midY)
                }

                Color.clear
                    .frame(width: 1, height: 1)
                    .position(x: layout.centerPoint.x, y: layout.centerPoint.y)
                    .id("relation-focus-anchor")
                    .allowsHitTesting(false)

                if let zoomAnchor {
                    Color.clear
                        .frame(width: 1, height: 1)
                        .position(x: zoomAnchor.x, y: zoomAnchor.y)
                        .id("relation-zoom-anchor")
                        .allowsHitTesting(false)
                }
            }
            .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
            .scaleEffect(zoom, anchor: .topLeading)
            .frame(
                width: max(scaledSize.width, viewport.width),
                height: max(scaledSize.height, viewport.height),
                alignment: .topLeading
            )
            // 内容小于视口的轴上把富余空间均分到两侧（纵向居中）：
            // 该轴同时没有滚动范围，offset 只平移渲染位置，不影响滚动几何。
            .offset(
                x: RelationGraphEngine.centeringPad(viewport: viewport.width, scaledContent: scaledSize.width),
                y: RelationGraphEngine.centeringPad(viewport: viewport.height, scaledContent: scaledSize.height)
            )
            .id("relation-canvas")
        }
        .onScrollGeometryChange(for: CGPoint.self) { geometry in
            CGPoint(x: max(0, geometry.visibleRect.minX), y: max(0, geometry.visibleRect.minY))
        } action: { _, newValue in
            scrollOffsetBox.value = newValue
        }
        .simultaneousGesture(
            magnifyGesture(
                scrollProxy: scrollProxy,
                viewport: viewport,
                layout: layout
            )
        )
    }

    private func truncationBanner(itemCount: Int, truncatedCount: Int) -> some View {
        Label(
            "已精选展示 \(itemCount) 项（另省略 \(truncatedCount) 项，可用 ⌘K 精准定位）",
            systemImage: "line.3.horizontal.decrease.circle"
        )
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.regularMaterial, in: Capsule())
        .allowsHitTesting(false)
    }

    private func magnifyGesture(
        scrollProxy: ScrollViewProxy,
        viewport: CGSize,
        layout: RelationLayoutResult
    ) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if pinchBaseZoom == nil {
                    pinchBaseZoom = zoom
                    let viewportPoint = CGPoint(
                        x: value.startAnchor.x * viewport.width,
                        y: value.startAnchor.y * viewport.height
                    )
                    pinchAnchorContent = contentPoint(
                        for: viewportPoint,
                        viewport: viewport,
                        layout: layout
                    )
                }
                guard let base = pinchBaseZoom, let anchor = pinchAnchorContent else { return }
                applyZoom(
                    base * value.magnification,
                    anchor: anchor,
                    viewportAnchor: value.startAnchor,
                    scrollProxy: scrollProxy,
                    animated: false
                )
            }
            .onEnded { _ in
                pinchBaseZoom = nil
                pinchAnchorContent = nil
            }
    }

    private func clampedZoom(_ value: CGFloat) -> CGFloat {
        min(2.20, max(0.22, value))
    }

    private func contentPoint(
        for viewportPoint: CGPoint,
        viewport: CGSize,
        layout: RelationLayoutResult
    ) -> CGPoint {
        // 与 graphCanvas 的居中 offset 对齐：渲染位置 = pad + p * zoom − scrollOffset。
        let scrollOffset = scrollOffsetBox.value
        let padX = RelationGraphEngine.centeringPad(viewport: viewport.width, scaledContent: layout.size.width * zoom)
        let padY = RelationGraphEngine.centeringPad(viewport: viewport.height, scaledContent: layout.size.height * zoom)
        let point = CGPoint(
            x: (scrollOffset.x + viewportPoint.x - padX) / max(zoom, 0.0001),
            y: (scrollOffset.y + viewportPoint.y - padY) / max(zoom, 0.0001)
        )
        return CGPoint(
            x: min(max(point.x, 0), layout.size.width),
            y: min(max(point.y, 0), layout.size.height)
        )
    }

    private func viewportCenterContentPoint(
        viewport: CGSize,
        layout: RelationLayoutResult
    ) -> CGPoint {
        contentPoint(
            for: CGPoint(x: viewport.width * 0.5, y: viewport.height * 0.5),
            viewport: viewport,
            layout: layout
        )
    }

    private func applyZoom(
        _ newZoom: CGFloat,
        anchor: CGPoint,
        viewportAnchor: UnitPoint,
        scrollProxy: ScrollViewProxy,
        animated: Bool
    ) {
        let target = clampedZoom(newZoom)
        guard abs(target - zoom) > 0.0001 else { return }
        zoomAnchor = anchor
        zoomAnchorViewport = viewportAnchor
        if animated {
            withAnimation(.snappy(duration: 0.18)) {
                zoom = target
            }
        } else {
            zoom = target
        }
        DispatchQueue.main.async {
            if animated {
                withAnimation(.snappy(duration: 0.18)) {
                    scrollProxy.scrollTo("relation-zoom-anchor", anchor: zoomAnchorViewport)
                }
            } else {
                TimelineCanvasControl.scrollInstant(canvasID: "relation-zoom-anchor", anchor: zoomAnchorViewport, proxy: scrollProxy)
            }
        }
    }

    private func primaryLinkKindByItem(layout: RelationLayoutResult) -> [UUID: LinkKind] {
        var result: [UUID: LinkKind] = [:]
        for routed in layout.edges {
            let edge = routed.edge
            for id in [edge.sourceID, edge.targetID] {
                if let existing = result[id] {
                    if linkKindPriority(edge.kind) < linkKindPriority(existing) {
                        result[id] = edge.kind
                    }
                } else {
                    result[id] = edge.kind
                }
            }
        }
        return result
    }

    private func linkKindPriority(_ kind: LinkKind) -> Int {
        switch kind {
        case .dependency: return 0
        case .conflict: return 1
        case .sharedEvidence: return 2
        case .reference: return 3
        }
    }

    /// 初始打开或切换焦点时，以清晰可读比例（默认 0.80–1.0）居中到焦点卡片，
    /// 让用户一眼看清焦点与直接关联；需要看全貌时可双指捏合缩小或点击「适应窗口」。
    private func focusAtReadableZoom(
        viewport: CGSize,
        scrollProxy: ScrollViewProxy,
        animated: Bool
    ) {
        guard let subgraph = currentSubgraph() else { return }
        let layout = layoutResult(for: subgraph)
        let availableWidth = max(1, viewport.width - 56)
        let availableHeight = max(1, viewport.height - 56)
        let naturalFit = min(
            availableWidth / max(1, layout.size.width),
            availableHeight / max(1, layout.size.height)
        )
        // 下限 0.55（v3 规格 P0 #2）：保证全部列入框；种子数据 naturalFit 约 0.76，仍为 detail LOD。
        let target = min(1.0, max(0.55, naturalFit))
        zoomAnchor = nil
        zoom = target
        scrollToPoint(
            layout.centerPoint,
            in: layout,
            zoom: target,
            viewport: viewport,
            scrollProxy: scrollProxy,
            animated: animated
        )
    }

    private func fitAndCenter(
        viewport: CGSize,
        scrollProxy: ScrollViewProxy,
        animated: Bool
    ) {
        guard let subgraph = currentSubgraph() else { return }
        let layout = layoutResult(for: subgraph)
        let availableWidth = max(1, viewport.width - 56)
        let availableHeight = max(1, viewport.height - 56)
        let target = min(
            1.0,
            max(
                0.22,
                min(
                    availableWidth / max(1, layout.size.width),
                    availableHeight / max(1, layout.size.height)
                )
            )
        )
        zoomAnchor = nil
        zoom = target
        scrollToPoint(
            layout.centerPoint,
            in: layout,
            zoom: target,
            viewport: viewport,
            scrollProxy: scrollProxy,
            animated: animated
        )
    }

    private func centerFocus(
        viewport: CGSize,
        scrollProxy: ScrollViewProxy,
        animated: Bool
    ) {
        guard let subgraph = currentSubgraph() else { return }
        let layout = layoutResult(for: subgraph)
        scrollToPoint(
            layout.centerPoint,
            in: layout,
            zoom: zoom,
            viewport: viewport,
            scrollProxy: scrollProxy,
            animated: animated
        )
    }

    /// 确定性 2D ScrollView 居中定位：按缩放后的像素坐标换算 UnitPoint 锚点。
    private func scrollToPoint(
        _ point: CGPoint,
        in layout: RelationLayoutResult,
        zoom targetZoom: CGFloat,
        viewport: CGSize,
        scrollProxy: ScrollViewProxy,
        animated: Bool
    ) {
        let contentW = max(layout.size.width * targetZoom, viewport.width)
        let contentH = max(layout.size.height * targetZoom, viewport.height)
        let maxX = max(0, contentW - viewport.width)
        let maxY = max(0, contentH - viewport.height)
        let targetOffsetX = point.x * targetZoom - viewport.width / 2
        let targetOffsetY = point.y * targetZoom - viewport.height / 2
        let fractionX = maxX > 0 ? min(1, max(0, targetOffsetX / maxX)) : 0
        let fractionY = maxY > 0 ? min(1, max(0, targetOffsetY / maxY)) : 0
        let unit = UnitPoint(x: fractionX, y: fractionY)

        DispatchQueue.main.async {
            if animated {
                withAnimation(.snappy(duration: 0.22)) {
                    scrollProxy.scrollTo("relation-canvas", anchor: unit)
                }
            } else {
                TimelineCanvasControl.scrollInstant(canvasID: "relation-canvas", anchor: unit, proxy: scrollProxy)
            }
        }
    }

    // MARK: - Canvas Layers

    private func canvasBackdrop(layout: RelationLayoutResult) -> some View {
        let safeGlowRadius = min(220, min(layout.size.width, layout.size.height) * 0.42)
        return ZStack {
            if safeGlowRadius > 40 {
                RadialGradient(
                    colors: [
                        Color.accentColor.opacity(colorScheme == .dark ? 0.08 : 0.045),
                        Color.clear,
                    ],
                    center: UnitPoint(
                        x: layout.centerPoint.x / max(1, layout.size.width),
                        y: layout.centerPoint.y / max(1, layout.size.height)
                    ),
                    startRadius: 0,
                    endRadius: safeGlowRadius
                )
            }

            Canvas { context, size in
                let step: CGFloat = 26
                let radius: CGFloat = 0.75
                let opacity = colorScheme == .dark ? 0.14 : 0.09
                var x = step
                while x < size.width {
                    var y = step
                    while y < size.height {
                        context.fill(
                            Path(ellipseIn: CGRect(
                                x: x - radius,
                                y: y - radius,
                                width: radius * 2,
                                height: radius * 2
                            )),
                            with: .color(Color.secondary.opacity(opacity))
                        )
                        y += step
                    }
                    x += step
                }
            }
        }
        .frame(width: layout.size.width, height: layout.size.height)
        .allowsHitTesting(false)
    }

    private func edgeCanvas(layout: RelationLayoutResult) -> some View {
        Canvas { context, _ in
            for routed in layout.edges {
                let style = edgeStyle(for: routed.edge)
                context.stroke(routed.line, with: .color(style.color), style: style.stroke)
                context.fill(routed.arrow, with: .color(style.color))
            }
        }
        .frame(width: layout.size.width, height: layout.size.height)
        .allowsHitTesting(false)
    }

    private func edgeStyle(for edge: RelationEdge) -> (color: Color, stroke: StrokeStyle) {
        edge.kind.edgeStrokeStyle(
            variant: .relation,
            isCrossProject: edge.isCrossProject,
            isConflictHighlight: edge.isConflictHighlight,
            colorScheme: colorScheme
        )
    }

    private func columnHeaders(
        layout: RelationLayoutResult,
        subgraph: RelationSubgraph
    ) -> some View {
        ForEach(flowColumnHeaders(layout: layout, subgraph: subgraph)) { header in
            Text(header.title)
                .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                .tracking(1.2)
                .foregroundStyle(header.tint)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(NetlasTheme.Control.fill, in: Capsule())
                .position(x: header.x, y: header.y)
        }
        .allowsHitTesting(false)
    }

    private func flowColumnHeaders(
        layout: RelationLayoutResult,
        subgraph: RelationSubgraph
    ) -> [ColumnHeader] {
        guard let center = layout.placed.first(where: { $0.item.id == subgraph.centerID }) else {
            return []
        }

        let topY = max(16, (layout.placed.map(\.rect.minY).min() ?? 48) - 30)
        var headers: [ColumnHeader] = []

        let upstream = Dictionary(grouping: layout.placed.filter {
            $0.item.side == .upstream && $0.item.hop > 0
        }, by: \.item.hop)
        let nearestUpstreamHop = upstream.keys.min()
        for hop in upstream.keys.sorted() {
            guard let group = upstream[hop], !group.isEmpty else { continue }
            let x = group.map(\.rect.midX).reduce(0, +) / CGFloat(group.count)
            headers.append(ColumnHeader(
                id: "upstream-\(hop)",
                title: hop == nearestUpstreamHop ? "历史上游" : "更早上游",
                x: x,
                y: topY,
                tint: .secondary
            ))
        }

        headers.append(ColumnHeader(
            id: "focus",
            title: "当前焦点",
            x: center.rect.midX,
            y: topY,
            tint: .accentColor
        ))

        let downstream = Dictionary(grouping: layout.placed.filter {
            $0.item.side == .downstream && $0.item.hop > 0
        }, by: \.item.hop)
        let nearestDownstreamHop = downstream.keys.min()
        for hop in downstream.keys.sorted() {
            guard let group = downstream[hop], !group.isEmpty else { continue }
            let x = group.map(\.rect.midX).reduce(0, +) / CGFloat(group.count)
            headers.append(ColumnHeader(
                id: "downstream-\(hop)",
                title: hop == nearestDownstreamHop ? "直接后续" : "远期影响",
                x: x,
                y: topY,
                tint: .secondary
            ))
        }

        return headers
    }

    @ViewBuilder
    private func lateralShelfHeader(layout: RelationLayoutResult) -> some View {
        let lateral = layout.placed.filter { $0.item.side == .lateral }
        if !lateral.isEmpty {
            let topY = (lateral.map(\.rect.minY).min() ?? 0) - 58
            let x = lateral.map(\.rect.midX).reduce(0, +) / CGFloat(lateral.count)
            let background: Color = colorScheme == .dark
                ? NetlasTheme.Surface.surfaceRaised
                : NetlasTheme.Surface.surfaceRaised

            HStack(spacing: 8) {
                Rectangle()
                    .fill(NetlasTheme.Stroke.subtle)
                    .frame(height: 1)
                Text(
                    isPersonMode
                        ? "当事人参与 · 人员关系 · 利害冲突"
                        : "跨\(store.vocabulary.projectNoun)共用证据 · 冲突 · 参考"
                )
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(background, in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
                    }
                Rectangle()
                    .fill(NetlasTheme.Stroke.subtle)
                    .frame(height: 1)
            }
            .frame(width: 300)
            .position(x: x, y: topY)
            .zIndex(3)
            .allowsHitTesting(false)
        }
    }

    private func edgePills(layout: RelationLayoutResult) -> some View {
        let placedByID = Dictionary(uniqueKeysWithValues: layout.placed.map { ($0.id, $0) })
        return ForEach(layout.edges.filter { shouldShowPill(for: $0.edge) }) { routed in
            let accent = pillAccent(for: routed.edge)
            let pillY = edgePillY(for: routed, placedByID: placedByID)
            let maxWidth = edgePillMaxWidth(for: routed, placedByID: placedByID)

            RelationEdgeLabelView(
                systemImage: routed.edge.kind.systemImage,
                text: pillText(for: routed.edge),
                expandedText: fullPillText(for: routed.edge),
                accent: accent,
                maxWidth: maxWidth
            )
            .position(x: routed.labelPoint.x, y: pillY)
            .zIndex(30)
        }
    }

    private func edgePillMaxWidth(
        for routed: RoutedRelationEdge,
        placedByID: [UUID: PlacedRelationItem]
    ) -> CGFloat {
        guard let source = placedByID[routed.edge.sourceID],
              let target = placedByID[routed.edge.targetID],
              source.item.side != .lateral,
              target.item.side != .lateral else {
            return 220
        }
        // 横向相邻列之间的直线边，把胶囊宽度限制在两卡净空内，避免压住左右卡片；
        // 顶部绕行弧线或纵向边不受两卡净空限制，完整使用 220pt。
        let topClearOfCards = routed.labelPoint.y < min(source.rect.minY, target.rect.minY) - 6
        if topClearOfCards {
            return 220
        }
        let horizontalGap = max(target.rect.minX - source.rect.maxX, source.rect.minX - target.rect.maxX)
        if horizontalGap > 40 {
            return min(220, max(116, horizontalGap - 14))
        }
        return 220
    }

    private func edgePillY(
        for routed: RoutedRelationEdge,
        placedByID: [UUID: PlacedRelationItem]
    ) -> CGFloat {
        let source = placedByID[routed.edge.sourceID]
        let target = placedByID[routed.edge.targetID]

        let lateralPlaced: PlacedRelationItem? = {
            if let source, source.item.side == .lateral { return source }
            if let target, target.item.side == .lateral { return target }
            return nil
        }()
        if let lateralPlaced {
            return lateralPlaced.rect.minY - 26
        }

        if let source, let target,
           abs(source.rect.midX - target.rect.midX) > abs(source.rect.midY - target.rect.midY) {
            return routed.labelPoint.y - 15
        }

        return routed.labelPoint.y - 12
    }

    private var edgePillBackground: Color {
        NetlasTheme.Surface.surfaceRaised
    }

    private func shouldShowPill(for edge: RelationEdge) -> Bool {
        !edge.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !edge.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || edge.linkCount > 1
    }

    private func pillText(for edge: RelationEdge) -> String {
        if isCaseMode && edge.linkCount > 1 {
            return "\(edge.linkCount) 处交集"
        }
        let note = edge.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !note.isEmpty {
            return note
        }
        let label = edge.label.trimmingCharacters(in: .whitespacesAndNewlines)
        if !label.isEmpty {
            return label
        }
        return "\(edge.linkCount) 处交集"
    }

    private func fullPillText(for edge: RelationEdge) -> String {
        var parts: [String] = []
        let relationTitle = edge.label.trimmingCharacters(in: .whitespacesAndNewlines)
        parts.append(relationTitle.isEmpty ? edge.kind.label : relationTitle)
        if isCaseMode && edge.linkCount > 1 {
            parts.append("\(edge.linkCount) 处交集")
        }
        let note = edge.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !note.isEmpty {
            parts.append(note)
        }
        return parts.joined(separator: " · ")
    }

    private func pillAccent(for edge: RelationEdge) -> Color {
        if edge.isConflictHighlight {
            return .red
        }
        switch edge.kind {
        case .dependency:
            return .secondary
        case .sharedEvidence:
            return .teal
        case .conflict:
            return .red
        case .reference:
            return NetlasTheme.Semantic.reference
        }
    }

    // MARK: - Card Actions

    private func select(_ item: RelationItem) {
        highlightedItemID = item.id
        if !isCaseMode && !isPersonMode {
            store.selectedNodeID = item.id
        }
    }

    private func recenter(_ item: RelationItem) {
        if isPersonMode {
            if item.isPerson {
                store.focusInRelationGraph(.person(item.id))
            } else {
                store.focusInRelationGraph(.project(item.id))
            }
        } else if isCaseMode {
            store.focusInRelationGraph(.project(item.id))
        } else {
            store.focusInRelationGraph(.node(item.id))
        }
    }

    private func showNode(_ item: RelationItem) {
        guard !isCaseMode, !isPersonMode else { return }
        store.selectedNodeID = item.id
    }

    private func switchToCase(_ item: RelationItem) {
        if isPersonMode {
            if item.isPerson {
                if let projectID = store.participations(forPerson: item.id).first?.project.id {
                    store.focusInRelationGraph(.project(projectID))
                }
            } else {
                store.focusInRelationGraph(.project(item.id))
            }
        } else if isCaseMode {
            store.focusInRelationGraph(.project(item.id))
        } else if let node = store.node(with: item.id) {
            store.focusInRelationGraph(.project(node.projectID))
        }
    }

    // MARK: - Empty & Isolated States

    private var emptyGraphState: some View {
        ContentUnavailableView {
            Label("没有可显示的关系", systemImage: "network")
        } description: {
            Text("选择一个节点、\(store.vocabulary.projectNoun)或人员，或调整关系类型与归档筛选。")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WarmCanvasBackground())
    }

    private var isolatedOverlay: some View {
        VStack(spacing: 5) {
            Label("当前焦点暂无更多关联", systemImage: "circle.dashed")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.primary)
            Text(
                isPersonMode
                    ? "可尝试打开穿透归档或切换人员/\(store.vocabulary.projectNoun)视角。"
                    : "可尝试打开穿透归档、切换\(store.vocabulary.projectNoun)视角或全盘\(store.vocabulary.projectNoun)范围。"
            )
                .font(NetlasTheme.TypeScale.captionRegular)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, NetlasTheme.Space.s12)
        .padding(.vertical, NetlasTheme.Space.s8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.lg, style: .continuous))
        .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .inspectorTrailingPadding(isOpen: store.isInspectorOpen)
        .allowsHitTesting(false)
    }
}

/// 滚动偏移不参与 SwiftUI Observation：仅由缩放锚点数学按需读取，滚动时不触发整树重建。
private final class ScrollOffsetBox {
    var value: CGPoint = .zero
}

// MARK: - Relation Card

private struct RelationCardView: View {
    let placed: PlacedRelationItem
    let isCaseMode: Bool
    let isPersonMode: Bool
    let isHighlighted: Bool
    let lod: RelationLOD
    let projectNoun: String
    let primaryLinkKind: LinkKind?
    let onSelect: () -> Void
    let onRecenter: () -> Void
    let onShowNode: () -> Void
    let onSwitchCase: () -> Void
    let onOpenPerson: () -> Void
    let onOpenInGantt: () -> Void
    let onOpenInNetwork: () -> Void
    let onOpenDossier: () -> Void
    let onEditProject: () -> Void
    let onReturnToWorkspace: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private var item: RelationItem { placed.item }
    private var isCenter: Bool { item.hop == 0 }
    private var isProjectCard: Bool { isCaseMode || (isPersonMode && !item.isPerson) }
    private var accent: Color { item.displayColor }

    private var archivedTint: Color {
        NetlasTheme.Semantic.archived
    }

    var body: some View {
        Group {
            switch lod {
            case .detail:
                detailBody
            case .compact:
                compactBody
            case .overview:
                overviewBody
            }
        }
        .frame(width: placed.rect.width, height: placed.rect.height, alignment: .topLeading)
        .background(cardSurface)
        .overlay(cardBorder)
        .modifier(CenterCardShadow(accent: accent, isCenter: isCenter))
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture(count: 2) {
            if isPersonMode && item.isPerson {
                onOpenPerson()
            } else if isCaseMode && isCenter {
                onReturnToWorkspace()
            } else {
                onRecenter()
            }
        }
        .onTapGesture {
            onSelect()
        }
        .onHover { hovering in
            isHovered = hovering
        }
        .contextMenu {
            if !isCenter {
                Button {
                    onRecenter()
                } label: {
                    Label("设为图谱中心", systemImage: "scope")
                }
            }

            if !isCaseMode && !isPersonMode {
                Button {
                    onShowNode()
                } label: {
                    Label("查看节点详情", systemImage: "sidebar.right")
                }
            }

            if isPersonMode && item.isPerson {
                Button {
                    onOpenPerson()
                } label: {
                    Label("在人员库查看", systemImage: "person.crop.circle")
                }
            }

            if !isCaseMode {
                Button {
                    onSwitchCase()
                } label: {
                    Label("切到\(projectNoun)级图谱", systemImage: "briefcase")
                }
            }

            if isProjectCard {
                Divider()
                Button {
                    onOpenInGantt()
                } label: {
                    Label("在时间轴中查看", systemImage: "chart.bar.xaxis")
                }
                Button {
                    onOpenInNetwork()
                } label: {
                    Label("在网络图中查看", systemImage: "point.3.connected.trianglepath.dotted")
                }
                Button {
                    onOpenDossier()
                } label: {
                    Label("查看\(projectNoun)卷宗概览", systemImage: "folder")
                }
                Button {
                    onEditProject()
                } label: {
                    Label("编辑\(projectNoun)信息…", systemImage: "pencil")
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            if isHovered && lod == .detail && !isCenter {
                Button(action: onRecenter) {
                    Label("设为中心", systemImage: "scope")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(.regularMaterial, in: Capsule())
                }
                .buttonStyle(NetlasInteractiveButtonStyle(
                    role: .subtle,
                    shape: .capsule,
                    horizontalPadding: 0,
                    verticalPadding: 0
                ))
                .padding(6)
                .help("设为中心")
            }
        }
    }

    private var focusPill: some View {
        NetlasPill(
            text: "焦点",
            style: .tone(NetlasTheme.Semantic.tone(for: accent, colorScheme: colorScheme)),
            size: .compact
        )
    }

    private var compactBody: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(accent)
                .frame(width: 4)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    if isCenter {
                        focusPill
                    }

                    if let status = item.status {
                        Circle()
                            .fill(status.netlasTone.foreground)
                            .frame(width: 7, height: 7)
                    }

                    Spacer(minLength: 0)

                    if item.isArchived {
                        indicator(systemImage: "archivebox.fill", color: archivedTint)
                    }
                    if item.isOverdue {
                        indicator(systemImage: "exclamationmark.circle.fill", color: NetlasTheme.Semantic.overdue.foreground)
                    }
                }

                Text(item.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .truncationMode(.tail)

                HStack(spacing: 4) {
                    if item.isPerson {
                        compactPersonBadge
                        if item.conflictCount > 0 {
                            conflictBadge
                        }
                    } else if let kind = primaryLinkKind {
                        compactKindBadge(kind)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var overviewBody: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                if isCenter {
                    focusPill
                }

                Spacer(minLength: 0)

                if item.isPerson {
                    indicator(
                        systemImage: personIcon,
                        color: accent
                    )
                    if item.conflictCount > 0 {
                        indicator(systemImage: "exclamationmark.triangle.fill", color: NetlasTheme.Semantic.overdue.foreground)
                    }
                }
                if item.isArchived {
                    indicator(systemImage: "archivebox.fill", color: archivedTint)
                }
                if item.isOverdue {
                    indicator(systemImage: "exclamationmark.circle.fill", color: NetlasTheme.Semantic.overdue.foreground)
                }
            }

            Text(item.title)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .truncationMode(.tail)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var detailBody: some View {
        VStack(alignment: .leading, spacing: isCenter ? 5 : 4) {
            headerRow

            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(item.title)
                    .font(.system(size: isCenter ? 13 : 12, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(isCenter ? 2 : 1)
                    .truncationMode(.tail)

                if isCenter {
                    focusPill
                }

                Spacer(minLength: 0)
            }

            HStack(spacing: 5) {
                if item.isPerson {
                    personKindBadge
                    personCaseBadge
                    if item.conflictCount > 0 {
                        conflictBadge
                    }
                } else if isCaseMode {
                    nodeCountBadge
                } else if let status = item.status {
                    statusBadge(status)
                }

                if item.isArchived {
                    archivedBadge
                }

                if item.isOverdue {
                    overdueBadge
                }

                if item.attachmentCount > 0 {
                    documentBadge
                }

                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, isCenter ? 12 : 10)
        .padding(.vertical, isCenter ? 10 : 8)
    }

    private var headerRow: some View {
        HStack(spacing: 5) {
            if item.isPerson {
                Image(systemName: personIcon)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(accent)
            } else {
                Circle()
                    .fill(accent)
                    .frame(width: 6, height: 6)
            }

            Text(
                item.isPerson
                    ? (item.personKind?.label ?? "人员")
                    : (isCaseMode ? (item.caseNumber ?? item.caseName) : item.caseName)
            )
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 3)

            if item.isPerson {
                Text("\(item.nodeCount) 案")
                    .font(.system(size: 9, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
            } else if !item.isArchived {
                Text(item.yearLabel)
                    .font(.system(size: 9, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var personIcon: String { item.personKind?.systemImage ?? "person.fill" }

    private var personKindBadge: some View {
        capsuleBadge(icon: personIcon, text: item.personKind?.label ?? "人员", tint: accent)
    }

    private var compactPersonBadge: some View {
        capsuleBadge(icon: personIcon, text: item.personKind?.label ?? "人员", tint: accent, weight: .medium, bgOpacity: 0.10)
    }

    private var personCaseBadge: some View {
        capsuleBadge(icon: "briefcase.fill", text: "\(item.nodeCount) 案", tint: .secondary, bgOpacity: 0.10)
    }

    private var conflictBadge: some View {
        capsuleBadge(icon: "exclamationmark.triangle.fill", text: "冲突 \(item.conflictCount)", tint: .red, weight: .bold, bgOpacity: 0.13, borderOpacity: 0.24)
    }

    private var archivedBadge: some View {
        capsuleBadge(text: "已归档 · \(item.yearLabel)", tint: archivedTint, fontSize: 9, bgOpacity: 0.14, borderOpacity: 0.28)
    }

    private var overdueBadge: some View {
        NetlasPill(
            text: "逾期",
            style: .tone(NetlasTheme.Semantic.overdue),
            size: .compact
        )
    }

    private var documentBadge: some View {
        capsuleBadge(icon: "paperclip", iconSize: 8, iconWeight: .semibold, text: "\(item.attachmentCount)", tint: .secondary, fontSize: 9, bgOpacity: 0.11)
    }

    private func indicator(systemImage: String, color: Color) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(color)
    }

    private func compactKindBadge(_ kind: LinkKind) -> some View {
        capsuleBadge(icon: kind.systemImage, iconWeight: .semibold, text: kind.label, tint: kindAccent(kind), weight: .medium, bgOpacity: 0.10)
    }

    private func kindAccent(_ kind: LinkKind) -> Color {
        switch kind {
        case .dependency: return .secondary
        case .sharedEvidence: return .teal
        case .conflict: return .red
        case .reference: return NetlasTheme.Semantic.reference
        }
    }

    private var nodeCountBadge: some View {
        capsuleBadge(icon: "square.stack.3d.up.fill", text: "\(item.nodeCount) 个节点", tint: .secondary, bgOpacity: 0.10)
    }

    private func statusBadge(_ status: NodeStatus) -> some View {
        NetlasPill(
            text: status.label,
            style: status == .skipped ? .subtle : .tone(status.netlasTone),
            size: .compact,
            systemImage: status.systemImage
        )
    }

    private func capsuleBadge(
        icon: String? = nil,
        iconSize: CGFloat = 9,
        iconWeight: Font.Weight = .regular,
        text: String,
        tint: Color,
        fontSize: CGFloat = 10,
        weight: Font.Weight = .semibold,
        bgOpacity: Double = 0.12,
        borderOpacity: Double? = nil
    ) -> some View {
        HStack(spacing: 3) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: iconSize, weight: iconWeight))
            }
            Text(text)
                .font(.system(size: fontSize, weight: weight))
                .monospacedDigit()
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 5)
        .padding(.vertical, 1.5)
        .background(tint.opacity(bgOpacity), in: Capsule())
        .overlay {
            if let borderOpacity {
                Capsule().strokeBorder(tint.opacity(borderOpacity), lineWidth: 0.75)
            }
        }
    }

    @ViewBuilder
    private var cardSurface: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        switch lod {
        case .overview:
            shape
                .fill(NetlasTheme.Surface.surfaceRaised)
                .overlay {
                    shape.fill(accent.opacity(colorScheme == .dark ? 0.20 : 0.10))
                }
                .overlay {
                    if item.isOverdue {
                        shape.fill(NetlasTheme.Semantic.overdue.background)
                    }
                }
        case .compact:
            shape
                .fill(NetlasTheme.Surface.surface)
                .overlay {
                    if item.isOverdue {
                        shape.fill(NetlasTheme.Semantic.overdue.background)
                    }
                }
        case .detail:
            shape
                .fill(NetlasTheme.Surface.surfaceRaised)
                .overlay {
                    if item.isOverdue {
                        shape.fill(NetlasTheme.Semantic.overdue.background)
                    }
                }
        }
    }

    @ViewBuilder
    private var cardBorder: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        switch lod {
        case .overview:
            shape.strokeBorder(accent.opacity(0.95), lineWidth: isCenter ? 3 : 2.5)
        case .compact:
            if isCenter {
                shape.strokeBorder(accent.opacity(0.90), lineWidth: 2)
            } else if item.isArchived {
                shape.strokeBorder(
                    archivedTint.opacity(0.55),
                    style: StrokeStyle(lineWidth: 1.2, dash: [5, 3])
                )
            } else if isHighlighted {
                shape.strokeBorder(accent.opacity(0.65), lineWidth: 1.5)
            } else if item.isOverdue {
                shape.strokeBorder(
                    NetlasTheme.Semantic.overdue.foreground.opacity(colorScheme == .dark ? 0.65 : 0.55),
                    lineWidth: 1.5
                )
            } else if item.status == .skipped {
                shape.strokeBorder(
                    NetlasTheme.Stroke.standard,
                    style: StrokeStyle(lineWidth: 1.2, dash: [5, 3])
                )
            } else {
                shape.strokeBorder(isHovered ? NetlasTheme.Stroke.standard : NetlasTheme.Stroke.subtle, lineWidth: 1)
            }
        case .detail:
            if isCenter {
                shape.strokeBorder(accent.opacity(0.95), lineWidth: 2)
            } else if item.isArchived {
                shape.strokeBorder(
                    archivedTint.opacity(0.55),
                    style: StrokeStyle(lineWidth: 1.2, dash: [5, 3])
                )
            } else if isHighlighted {
                shape.strokeBorder(accent.opacity(0.65), lineWidth: 1.5)
            } else if item.isOverdue {
                shape.strokeBorder(
                    NetlasTheme.Semantic.overdue.foreground.opacity(colorScheme == .dark ? 0.65 : 0.55),
                    lineWidth: 1.5
                )
            } else if item.status == .skipped {
                shape.strokeBorder(
                    NetlasTheme.Stroke.standard,
                    style: StrokeStyle(lineWidth: 1.2, dash: [5, 3])
                )
            } else {
                shape.strokeBorder(isHovered ? NetlasTheme.Stroke.standard : NetlasTheme.Stroke.subtle, lineWidth: 1)
            }
        }
    }
}

/// 仅中心卡片保留柔和投影；其余卡片用描边区分，避免滚动时逐卡 offscreen blur。
private struct CenterCardShadow: ViewModifier {
    let accent: Color
    let isCenter: Bool

    func body(content: Content) -> some View {
        if isCenter {
            content.shadow(color: accent.opacity(0.24), radius: 12, y: 3)
        } else {
            content
        }
    }
}

extension RelationCardView: Equatable {
    static func == (lhs: RelationCardView, rhs: RelationCardView) -> Bool {
        lhs.placed.item == rhs.placed.item
            && lhs.placed.rect == rhs.placed.rect
            && lhs.isCaseMode == rhs.isCaseMode
            && lhs.isPersonMode == rhs.isPersonMode
            && lhs.isHighlighted == rhs.isHighlighted
            && lhs.lod == rhs.lod
            && lhs.projectNoun == rhs.projectNoun
            && lhs.primaryLinkKind == rhs.primaryLinkKind
            && lhs.colorScheme == rhs.colorScheme
    }
}

/// 关系图连线标签：静止时单行紧凑胶囊，悬停展开为完整类型 + 备注抬升卡片。
private struct RelationEdgeLabelView: View {
    let systemImage: String
    let text: String
    let expandedText: String
    let accent: Color
    let maxWidth: CGFloat

    @State private var isHovered = false

    var body: some View {
        let expanded = isHovered
        let corner = expanded ? NetlasTheme.Radius.md : 11
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        HStack(alignment: expanded ? .top : .center, spacing: 4) {
            Image(systemName: systemImage)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(accent)
            Text(expanded ? expandedText : text)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(expanded ? nil : 1)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: expanded)
        }
        .padding(.horizontal, expanded ? NetlasTheme.Space.s8 : 7)
        .padding(.vertical, expanded ? NetlasTheme.Space.s6 : 3)
        .frame(maxWidth: expanded ? 260 : maxWidth, alignment: .leading)
        .background(NetlasTheme.Surface.surfaceRaised, in: shape)
        .overlay {
            shape.strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
        }
        .shadow(color: .black.opacity(expanded ? 0.18 : 0.10), radius: expanded ? 10 : 4, y: expanded ? 4 : 1.5)
        .contentShape(shape)
        .onHover { isHovered = $0 }
        .animation(NetlasTheme.Motion.hover, value: isHovered)
    }
}
