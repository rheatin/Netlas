import SwiftUI

/// 网络图（PERT）：混合布局（拓扑分层定列 + 时间主轴，见 NetworkLayout v2）；
/// 泳道按案件/项目分，支持 4 类语义连线（先决依赖 / 共用证据 / 排期冲突 / 关联参考）
/// 与父子/条件分支竖向点线；选中节点时自动浮现跨案与备注交点胶囊。
///
/// 性能（2026-12-06 二轮优化保留）：
/// - 布局结果按全字段哈希缓存（LayoutMemo），滚动/hover 不重算；
/// - 全部静态背景与边线各自合并为单次 Canvas 绘制；
/// - 滚动偏移存无观察字段（rawOffset），滚动不触发 body 求值；
/// - 节点卡用 `.regularMaterial` 而非逐卡 `.glassEffect`，滚动零采样。
struct NetworkGraphView: View {
    struct ActiveLinkDrag {
        let sourceNodeID: UUID
        let startPoint: CGPoint
        var currentPoint: CGPoint
        var hoveredTargetID: UUID?
    }

    struct PendingCanvasLinkCommit: Identifiable {
        let id = UUID()
        let sourceNodeID: UUID
        let targetNodeID: UUID
        let anchorPoint: CGPoint
    }

    let store: AppStore
    @Environment(\.colorScheme) private var colorScheme

    /// 每天像素数 = 时间刻度。默认 30，范围 12–75（即 0.4–2.5 倍）。
    @State private var pxPerDay: CGFloat = 30
    private let scaleRange: ClosedRange<CGFloat> = 12...75
    private let basePxPerDay: CGFloat = 30

    @State private var layoutMemo = LayoutMemo<NetworkLayout.Result>()
    @State private var scrollModel = TimelineScrollModel()
    /// 待执行的锚点补偿（捏合/按钮缩放时设置，pxPerDay 变化后在 onChange 里用新布局执行）。
    @State private var pendingAnchor: TimelineZoomAnchor?
    /// 捏合手势的起始快照（手势期间不许被中间状态污染）。
    @State private var magnifyStart: TimelineMagnifyState?
    /// 首次打开自动适应窗口只执行一次（切换视图回来时不重置用户缩放）。
    @State private var didInitialFit = false
    @State private var hoverDateModel = TimelineHoverDateModel()
    @State private var activeLinkDrag: ActiveLinkDrag?
    @State private var pendingLinkCommit: PendingCanvasLinkCommit?
    @AppStorage(InspectorLayoutMetrics.widthStorageKey)
    private var inspectorWidth: Double = InspectorLayoutMetrics.defaultWidth
    @AppStorage("netlas.networkShowsFloatingLaneNames")
    private var showFloatingLaneNames: Bool = true

    private var effectiveInspectorInset: CGFloat {
        InspectorLayoutMetrics.effectiveInset(
            isOpen: store.isInspectorOpen,
            storedWidth: inspectorWidth
        )
    }

    var body: some View {
        if store.data.projects.isEmpty {
            EmptyWorkspaceWelcomeView(store: store)
        } else {
            let scope = store.networkScope()
            if scope.nodes.isEmpty {
                emptyState
            } else {
                graphBody(scope: scope)
            }
        }
    }

    private var emptyState: some View {
        ScopedNodesEmptyState(
            store: store,
            systemImage: "point.3.connected.trianglepath.dotted",
            viewNoun: "网络图",
            unfocusLabel: "查看全部案件"
        )
        .navigationTitle("")
    }

    private func graphBody(scope: (projects: [Project], nodes: [Node])) -> some View {
        ScrollViewReader { scrollProxy in
            GeometryReader { proxy in
                let now = Date.minuteQuantizedNow
                let scopedNodes = scope.nodes
                let scopedProjects = scope.projects
                let visibleIDs = Set(scopedNodes.map(\.id))
                let visibleLinks = store.data.links.filter {
                    visibleIDs.contains($0.sourceNodeID) && visibleIDs.contains($0.targetNodeID)
                }
                let nodeByID = Dictionary(uniqueKeysWithValues: scopedNodes.map { ($0.id, $0) })
                let nodesByProject = Dictionary(grouping: scopedNodes, by: \.projectID)
                let linkCounts = computeLinkCounts(for: visibleLinks)
                let related = store.relatedNodeIDs(for: store.selectedNodeID)
                let childCounts = computeChildCounts(for: scopedNodes)
                let viewportMinWidth = ceil(max(0, proxy.size.width))
                let layout = layoutMemo.resolve(
                    key: layoutKey(
                        dataRevision: store.dataRevision,
                        todayDayOrdinal: CalendarDayIndex.dayOrdinal(for: now),
                        scopeHash: store.layoutScopeHash,
                        scale: pxPerDay,
                        minWidth: viewportMinWidth
                    )
                ) {
                    NetworkLayout.compute(
                        nodes: scopedNodes,
                        projects: scopedProjects,
                        links: visibleLinks,
                        pxPerDay: pxPerDay,
                        relatedNodeIDs: nil,
                        today: now,
                        minWidth: viewportMinWidth
                    )
                }
                let canvasWidth = max(layout.size.width, proxy.size.width)
                let canvasHeight = max(layout.size.height, proxy.size.height)
                let cueMarkers = layout.placed.map { placed in
                    TimelineViewportMarker(
                        nodeID: placed.node.id,
                        minX: placed.rect.minX,
                        maxX: placed.rect.maxX,
                        startDate: placed.node.start,
                        endDate: placed.node.end
                    )
                }
                let compact = pxPerDay < 16

                ZStack(alignment: .bottomLeading) {
                    ScrollView([.horizontal, .vertical]) {
                        ZStack(alignment: .topLeading) {
                            Color.clear
                                .frame(width: canvasWidth, height: canvasHeight)
                                .contentShape(Rectangle())
                                .onTapGesture { store.selectedNodeID = nil }
                                .onContinuousHover { phase in
                                    let timelineMaxX = (layout.dayTicks.last
                                        ?? (canvasWidth - NetworkLayout.contentPadding)) + pxPerDay
                                    hoverDateModel.handleHover(
                                        phase,
                                        minX: NetworkLayout.contentPadding,
                                        maxX: timelineMaxX,
                                        origin: layout.origin,
                                        pxPerDay: pxPerDay,
                                        leadingInset: NetworkLayout.contentPadding,
                                        scrollOffset: scrollModel.rawOffset
                                    )
                                }

                            NetworkViewportCanvasLayer(
                                layout: layout,
                                scrollModel: scrollModel,
                                viewport: proxy.size,
                                pxPerDay: pxPerDay,
                                nodeByID: nodeByID,
                                related: related,
                                now: now,
                                edgeStyle: { edge, nodes, date in
                                    edge.semanticStrokeStyle(
                                        variant: .network,
                                        nodeByID: nodes,
                                        now: date,
                                        colorScheme: colorScheme
                                    )
                                },
                                parentColor: { parentColor(for: $0) }
                            )

                            // 今天徽标（单 View，浮在今天线上方）
                            if let todayX = layout.todayX {
                                Text("今天")
                                    .font(.caption2)
                                    .fontWeight(.semibold)
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(Color.red, in: RoundedRectangle(cornerRadius: 4))
                                    .offset(x: todayX + 4, y: 4)
                            }

                            // 泳道头：>20 条时按 240pt 纵向桶虚拟化，滚动平滑帧零重建。
                            NetworkVisibleLanesLayer(
                                layout: layout,
                                scrollModel: scrollModel,
                                scopedProjects: scopedProjects,
                                nodesByProject: nodesByProject,
                                focusedProjectID: store.focusedProjectID,
                                showFloatingLaneNames: showFloatingLaneNames,
                                now: now,
                                onEdit: { store.editingProjectID = $0 }
                            )

                            // 节点卡：>60 条时按 240pt 纵向桶虚拟化，选中节点与链接目标始终保留。
                            NetworkVisibleCardsLayer(
                                store: store,
                                layout: layout,
                                scrollModel: scrollModel,
                                nodeByID: nodeByID,
                                childCounts: childCounts,
                                linkCounts: linkCounts,
                                related: related,
                                selectedNodeID: store.selectedNodeID,
                                compact: compact,
                                now: now,
                                activeLinkDrag: activeLinkDrag,
                                pendingLinkCommit: $pendingLinkCommit,
                                onLinkDragChanged: { sourceID, startPoint, location in
                                    let hoveredTargetID = layout.placed.first { candidate in
                                        candidate.node.id != sourceID
                                            && candidate.rect.insetBy(dx: -6, dy: -6).contains(location)
                                    }?.node.id
                                    activeLinkDrag = ActiveLinkDrag(
                                        sourceNodeID: sourceID,
                                        startPoint: startPoint,
                                        currentPoint: location,
                                        hoveredTargetID: hoveredTargetID
                                    )
                                },
                                onLinkDragEnded: { sourceID, location in
                                    let targetPlaced = layout.placed.first { candidate in
                                        candidate.node.id != sourceID
                                            && candidate.rect.insetBy(dx: -6, dy: -6).contains(location)
                                    }
                                    activeLinkDrag = nil
                                    if let targetPlaced {
                                        pendingLinkCommit = PendingCanvasLinkCommit(
                                            sourceNodeID: sourceID,
                                            targetNodeID: targetPlaced.node.id,
                                            anchorPoint: CGPoint(x: targetPlaced.rect.midX, y: targetPlaced.rect.midY)
                                        )
                                    }
                                },
                                onLinkDragCancelled: { sourceID in
                                    if activeLinkDrag?.sourceNodeID == sourceID {
                                        activeLinkDrag = nil
                                    }
                                }
                            )

                            if let drag = activeLinkDrag {
                                NetworkLinkDragPreviewLayer(
                                    drag: drag,
                                    placedNodes: layout.placed
                                )
                                .zIndex(6)
                            }

                            // 选中节点时的关联交点浮窗胶囊（跨案/特殊关联或有备注时显现）
                            if store.selectedNodeID != nil {
                                ForEach(calloutEdges(from: layout.edges, related: related), id: \.id) { item in
                                    intersectionPill(kind: item.kind, text: item.text)
                                        .position(x: item.point.x, y: item.point.y)
                                        .allowsHitTesting(false)
                                        .zIndex(3)
                                }
                            }
                        }
                        .frame(
                            minWidth: max(layout.size.width, proxy.size.width),
                            minHeight: max(layout.size.height, proxy.size.height),
                            alignment: .topLeading
                        )
                        .coordinateSpace(name: "netlas-network-canvas")
                        .id("netlas-network-canvas")
                        .background {
                            ScrollOffsetObserver(onRectChange: { rect in
                                scrollModel.update(to: rect)
                            })
                        }
                    }
                    .simultaneousGesture(TimelineCanvasControl.magnifyGesture(
                        viewport: proxy.size,
                        range: scaleRange,
                        currentOffsetX: { scrollModel.rawOffset.x },
                        pxPerDay: $pxPerDay,
                        magnifyStart: $magnifyStart,
                        pendingAnchor: $pendingAnchor
                    ))
                    .padding(.top, NetlasTheme.Layout.floatingToolbarHeight)

                    if showFloatingLaneNames {
                        NetworkFloatingLaneHeaders(
                            scrollModel: scrollModel,
                            layout: layout,
                            projects: scopedProjects,
                            nodesByProject: nodesByProject,
                            viewport: proxy.size,
                            onFocusProject: { store.focusSingleCase($0) }
                        )
                        .frame(
                            width: proxy.size.width,
                            height: max(0, proxy.size.height - NetlasTheme.Layout.floatingToolbarHeight),
                            alignment: .topLeading
                        )
                        .clipped()
                        .padding(.top, NetlasTheme.Layout.floatingToolbarHeight)
                    }

                    LegendView()
                        .padding(12)
                        .inspectorTrailingPadding(isOpen: store.isInspectorOpen, extra: 276)
                }
                .overlay(alignment: .topTrailing) {
                    ScopeStatusCapsule(
                        store: store,
                        scopedProjectCount: scopedProjects.count,
                        style: .floatingGlass(
                            focusLabel: "正在聚焦单案 · 查看全部案件",
                            contextSuffix: "网络图"
                        )
                    )
                    .padding(.top, NetlasTheme.Layout.floatingToolbarHeight + NetworkLayout.axisHeight + 10)
                    .padding(.trailing, 14)
                    .inspectorTrailingPadding(isOpen: store.isInspectorOpen)
                }
                .background(WarmCanvasBackground().ignoresSafeArea(edges: .top))
                .overlay(alignment: .bottomTrailing) {
                    GlassEffectContainer(spacing: 0) {
                        HStack(spacing: NetlasTheme.Space.s8) {
                            floatingLaneNamesToggle

                            CanvasZoomBar(
                                zoomPercent: Int((pxPerDay / basePxPerDay * 100).rounded()),
                                onZoomOut: { zoomBy(1 / 1.25, viewport: proxy.size) },
                                onZoomIn: { zoomBy(1.25, viewport: proxy.size) },
                                onFit: {
                                    fitToWindow(
                                        viewport: proxy.size,
                                        layoutWidth: layout.rawContentWidth
                                    )
                                },
                                onResetZoom: {
                                    zoomBy(basePxPerDay / max(pxPerDay, 0.1), viewport: proxy.size)
                                },
                                onCenterFocus: {
                                    centerOnFocus(
                                        nodes: scopedNodes,
                                        links: visibleLinks,
                                        now: now,
                                        viewport: proxy.size,
                                        layout: layout,
                                        scrollProxy: scrollProxy,
                                        animated: true
                                    )
                                },
                                canZoomOut: pxPerDay > scaleRange.lowerBound + 0.05,
                                canZoomIn: pxPerDay < scaleRange.upperBound - 0.05
                            )
                        }
                    }
                    .padding(12)
                    .inspectorTrailingPadding(isOpen: store.isInspectorOpen)
                }
                .overlay(alignment: .top) {
                    TimelineOffscreenCueBar(
                        markers: cueMarkers,
                        visibleXRange: {
                            let visible = scrollModel.visibleRect
                            let usableWidth = max(1, visible.width - effectiveInspectorInset)
                            return visible.width > 0 ? (visible.minX, visible.minX + usableWidth) : nil
                        },
                        onEarlier: { _, nodeID, isExtreme in
                            guard let nodeID else { return }
                            scrollToNode(
                                nodeID,
                                viewport: proxy.size,
                                layout: layout,
                                scrollProxy: scrollProxy,
                                animated: true,
                                horizontalAnchor: isExtreme ? 0.25 : 0.72
                            )
                        },
                        onLater: { _, nodeID, isExtreme in
                            guard let nodeID else { return }
                            scrollToNode(
                                nodeID,
                                viewport: proxy.size,
                                layout: layout,
                                scrollProxy: scrollProxy,
                                animated: true,
                                horizontalAnchor: isExtreme ? 0.75 : 0.28
                            )
                        }
                    )
                    .frame(maxWidth: .infinity, alignment: .center)
                    .inspectorTrailingPadding(isOpen: store.isInspectorOpen)
                    .padding(.top, NetlasTheme.Layout.floatingToolbarHeight + NetworkLayout.axisHeight + 10)
                }
                .overlay {
                    TimelineHoverDateOverlay(model: hoverDateModel)
                        .padding(.top, NetlasTheme.Layout.floatingToolbarHeight)
                }
                .navigationTitle("")
                .onAppear {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        if let selectedID = store.selectedNodeID {
                            scrollToNode(
                                selectedID,
                                viewport: proxy.size,
                                layout: layout,
                                scrollProxy: scrollProxy,
                                animated: false
                            )
                        } else if !didInitialFit {
                            // 首次打开无选中节点：小图适应窗口，大图按“时间优先、密度次之”定位。
                            didInitialFit = true
                            centerOnFocus(
                                nodes: scopedNodes,
                                links: visibleLinks,
                                now: now,
                                viewport: proxy.size,
                                layout: layout,
                                scrollProxy: scrollProxy,
                                animated: false
                            )
                        }
                    }
                }
                .onChange(of: store.focusedProjectID) { _, _ in
                    guard didInitialFit else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        centerOnFocus(
                            nodes: scopedNodes,
                            links: visibleLinks,
                            now: now,
                            viewport: proxy.size,
                            layout: layout,
                            scrollProxy: scrollProxy,
                            animated: true
                        )
                    }
                }
                .onChange(of: store.focusedCaseGroupID) { _, _ in
                    guard didInitialFit else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        centerOnFocus(
                            nodes: scopedNodes,
                            links: visibleLinks,
                            now: now,
                            viewport: proxy.size,
                            layout: layout,
                            scrollProxy: scrollProxy,
                            animated: true
                        )
                    }
                }
                .onChange(of: store.selectedNodeID) { _, newID in
                    guard let newID else { return }
                    scrollToNode(
                        newID,
                        viewport: proxy.size,
                        layout: layout,
                        scrollProxy: scrollProxy,
                        animated: true
                    )
                }
                .onChange(of: pxPerDay) { _, newPx in
                    TimelineCanvasControl.applyZoomAnchor(
                        pendingAnchor,
                        newPx: newPx,
                        leadingInset: NetworkLayout.contentPadding,
                        currentOffsetY: scrollModel.rawOffset.y,
                        viewport: proxy.size,
                        contentSize: layout.size,
                        canvasID: "netlas-network-canvas",
                        proxy: scrollProxy
                    )
                }
                .onChange(of: store.canvasCommandToken) { _, _ in
                    guard let command = store.lastCanvasCommand else { return }
                    switch command {
                    case .zoomIn:
                        zoomBy(1.25, viewport: proxy.size)
                    case .zoomOut:
                        zoomBy(1 / 1.25, viewport: proxy.size)
                    case .resetZoom:
                        zoomBy(basePxPerDay / max(pxPerDay, 0.1), viewport: proxy.size)
                    case .fitToWindow:
                        fitToWindow(viewport: proxy.size, layoutWidth: layout.rawContentWidth)
                    case .centerFocus:
                        centerOnFocus(
                            nodes: scopedNodes,
                            links: visibleLinks,
                            now: now,
                            viewport: proxy.size,
                            layout: layout,
                            scrollProxy: scrollProxy,
                            animated: true
                        )
                    }
                }
            }
        }
    }

    // MARK: - 浮动案名开关

    private var floatingLaneNamesToggle: some View {
        Button {
            withAnimation(NetlasTheme.Motion.snap) {
                showFloatingLaneNames.toggle()
            }
        } label: {
            HStack(spacing: NetlasTheme.Space.s4) {
                Image(systemName: showFloatingLaneNames ? "tag.fill" : "tag")
                    .font(.system(size: 11, weight: .medium))
                Text("浮动案名")
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(showFloatingLaneNames ? Color.accentColor : NetlasTheme.Text.secondary)
            .padding(.horizontal, NetlasTheme.Space.s12)
            .frame(height: 34)
            .background(
                Capsule().fill(
                    showFloatingLaneNames
                        ? Color.accentColor.opacity(0.10)
                        : Color.clear
                )
            )
            .glassEffect(.regular, in: .capsule)
            .overlay {
                Capsule()
                    .strokeBorder(
                        showFloatingLaneNames
                            ? NetlasTheme.Stroke.accent(Color.accentColor)
                            : NetlasTheme.Stroke.subtle,
                        lineWidth: 0.75
                    )
            }
            .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(showFloatingLaneNames ? "隐藏左侧浮动案件名" : "滚动时在左侧固定显示浮动案件名")
    }

    // MARK: - 交点浮窗

    private struct CalloutItem: Identifiable {
        let id: UUID
        let kind: LinkKind
        let text: String
        let point: CGPoint
    }

    private func touchesSelection(edge: NetworkLayout.Edge, related: Set<UUID>?) -> Bool {
        guard let related else { return true }
        return related.contains(edge.fromID) && related.contains(edge.toID)
    }

    private func calloutEdges(from edges: [NetworkLayout.Edge], related: Set<UUID>?) -> [CalloutItem] {
        edges.compactMap { edge in
            guard touchesSelection(edge: edge, related: related),
                  edge.kind == .dependency,
                  let linkID = edge.linkID,
                  let linkKind = edge.linkKind,
                  let anchor = edge.labelPoint else { return nil }
            guard edge.isCrossProject || linkKind == .conflict || linkKind == .sharedEvidence else {
                return nil
            }
            let noteText = (edge.note ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return CalloutItem(
                id: linkID,
                kind: linkKind,
                text: noteText.isEmpty ? linkKind.label : noteText,
                point: anchor
            )
        }
    }

    private func intersectionPill(kind: LinkKind, text: String) -> some View {
        let accent: Color = kind == .reference ? NetlasTheme.Semantic.reference : kind.color
        return HStack(spacing: 4) {
            Image(systemName: kind.systemImage)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(accent)
            Text(text)
                .font(NetlasTheme.TypeScale.caption)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .frame(maxWidth: 172)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.12), radius: 4, y: 1.5)
    }

    private func computeLinkCounts(for links: [NodeLink]) -> [UUID: Int] {
        var counts: [UUID: Int] = [:]
        for link in links {
            counts[link.sourceNodeID, default: 0] += 1
            counts[link.targetNodeID, default: 0] += 1
        }
        return counts
    }

    private func computeChildCounts(for nodes: [Node]) -> [UUID: Int] {
        var counts: [UUID: Int] = [:]
        for node in nodes {
            guard let parentID = node.parentID else { continue }
            counts[parentID, default: 0] += 1
        }
        return counts
    }

    // MARK: - 缩放（锚点补偿）

    private func zoomBy(_ factor: CGFloat, viewport: CGSize) {
        TimelineCanvasControl.zoomBy(
            factor,
            viewport: viewport,
            range: scaleRange,
            currentOffsetX: scrollModel.rawOffset.x,
            pxPerDay: &pxPerDay,
            pendingAnchor: &pendingAnchor
        )
    }

    private func fitToWindow(viewport: CGSize, layoutWidth: CGFloat) {
        pendingAnchor = nil
        guard layoutWidth > 1 else { return }
        let avail = max(120, viewport.width - effectiveInspectorInset - 8)
        let fixed = NetworkLayout.contentPadding * 2 + NetworkLayout.cardWidth + 24
        let scalable = layoutWidth - fixed
        let target: CGFloat
        if scalable > 1, avail > fixed {
            target = pxPerDay * (avail - fixed) / scalable
        } else {
            target = pxPerDay * avail / layoutWidth
        }
        pxPerDay = TimelineCanvasControl.clamp(target, in: scaleRange)
    }

    /// 快速回到当前焦点：选中节点优先；否则按“时间最近、密度次之”选一个簇中心。
    private func centerOnFocus(
        nodes: [Node],
        links: [NodeLink],
        now: Date,
        viewport: CGSize,
        layout: NetworkLayout.Result,
        scrollProxy: ScrollViewProxy,
        animated: Bool
    ) {
        if let selectedID = store.selectedNodeID,
           layout.placed.contains(where: { $0.node.id == selectedID }) {
            scrollToNode(
                selectedID,
                viewport: viewport,
                layout: layout,
                scrollProxy: scrollProxy,
                animated: animated
            )
            return
        }

        let avail = max(120, viewport.width - effectiveInspectorInset - 8)
        let fitsHorizontally = layout.rawContentWidth <= avail * 1.15
        let fitsVertically = layout.size.height <= viewport.height * 1.15
        if fitsHorizontally && fitsVertically {
            fitToWindow(viewport: viewport, layoutWidth: layout.rawContentWidth)
            return
        }

        guard let anchorID = anchorNodeID(nodes: nodes, links: links, now: now) else {
            return
        }
        scrollToNode(
            anchorID,
            viewport: viewport,
            layout: layout,
            scrollProxy: scrollProxy,
            animated: animated
        )
    }

    private func anchorNodeID(nodes: [Node], links: [NodeLink], now: Date) -> UUID? {
        guard !nodes.isEmpty else { return nil }
        let anchorDate = TimelineViewportMath.initialAnchorDate(nodes: nodes, now: now)
        let linkCounts = computeLinkCounts(for: links)
        let nearbyWindow: TimeInterval = 45 * 24 * 60 * 60
        let nearby = nodes.filter { node in
            if node.start <= anchorDate && anchorDate <= node.end { return true }
            return abs(node.start.timeIntervalSince(anchorDate)) <= nearbyWindow
                || abs(node.end.timeIntervalSince(anchorDate)) <= nearbyWindow
        }
        let pool = nearby.isEmpty ? nodes : nearby
        return pool.max { lhs, rhs in
            let lhsDegree = linkCounts[lhs.id] ?? 0
            let rhsDegree = linkCounts[rhs.id] ?? 0
            if lhsDegree != rhsDegree { return lhsDegree < rhsDegree }
            let lhsDistance = abs(lhs.start.timeIntervalSince(anchorDate))
            let rhsDistance = abs(rhs.start.timeIntervalSince(anchorDate))
            if lhsDistance != rhsDistance { return lhsDistance > rhsDistance }
            return lhs.id.uuidString > rhs.id.uuidString
        }?.id
    }

    /// 将目标节点滚动到视口指定水平锚点位置（默认 0.5 居中；与缩放锚点同一套 UnitPoint 坐标数学，2D ScrollView 下确定生效）。
    private func scrollToNode(
        _ nodeID: UUID,
        viewport: CGSize,
        layout: NetworkLayout.Result,
        scrollProxy: ScrollViewProxy,
        animated: Bool,
        horizontalAnchor: CGFloat = 0.5
    ) {
        guard let placed = layout.placed.first(where: { $0.node.id == nodeID }) else { return }
        let contentWidth = max(layout.size.width, viewport.width)
        let contentHeight = max(layout.size.height, viewport.height)
        let maxOffsetX = max(0, contentWidth - viewport.width)
        let maxOffsetY = max(0, contentHeight - viewport.height)
        let usableWidth = max(1, viewport.width - effectiveInspectorInset)
        let targetOffsetX = placed.rect.midX - usableWidth * horizontalAnchor
        let targetOffsetY = placed.rect.midY - viewport.height / 2
        let fractionX = maxOffsetX > 0 ? min(1, max(0, targetOffsetX / maxOffsetX)) : 0
        let fractionY = maxOffsetY > 0 ? min(1, max(0, targetOffsetY / maxOffsetY)) : 0
        let anchor = UnitPoint(x: fractionX, y: fractionY)
        if animated {
            withAnimation(.easeInOut(duration: 0.22)) {
                scrollProxy.scrollTo("netlas-network-canvas", anchor: anchor)
            }
        } else {
            TimelineCanvasControl.scrollInstant(canvasID: "netlas-network-canvas", anchor: anchor, proxy: scrollProxy)
        }
    }

    /// 父子边颜色 = 父节点所属项目的颜色（点线与项目色呼应）。
    private func parentColor(for parentID: UUID) -> Color {
        guard let parent = store.node(with: parentID),
              let project = store.project(with: parent.projectID)
        else { return .secondary }
        return project.displayColor
    }
}

/// 视口尺寸 Canvas：只在本层读取 scrollModel，滚动时父视图与节点卡不重建。
private struct NetworkViewportCanvasLayer: View {
    let layout: NetworkLayout.Result
    let scrollModel: TimelineScrollModel
    let viewport: CGSize
    let pxPerDay: CGFloat
    let nodeByID: [UUID: Node]
    let related: Set<UUID>?
    let now: Date
    let edgeStyle: (NetworkLayout.Edge, [UUID: Node], Date) -> (color: Color, stroke: StrokeStyle)
    let parentColor: (UUID) -> Color

    var body: some View {
        let overscan: CGFloat = 240
        let effectiveWidth = max(layout.size.width, viewport.width)
        let effectiveHeight = max(layout.size.height, viewport.height)
        let visW = max(viewport.width, scrollModel.visibleRect.width)
        let visH = max(viewport.height, scrollModel.visibleRect.height)
        let rawMinX = scrollModel.offsetX
        let rawMinY = scrollModel.offsetY
        let originX = max(0, min(rawMinX - overscan, max(0, effectiveWidth - 1)))
        let originY = max(0, min(rawMinY - overscan, max(0, effectiveHeight - 1)))
        let maxX = min(effectiveWidth, rawMinX + visW + overscan)
        let maxY = min(effectiveHeight, rawMinY + visH + overscan)
        let canvasW = max(1, maxX - originX)
        let canvasH = max(1, maxY - originY)

        Canvas { context, _ in
            context.translateBy(x: -originX, y: -originY)
            drawBackdrop(
                &context,
                originX: originX,
                originY: originY,
                canvasW: canvasW,
                canvasH: canvasH
            )
            if !layout.edges.isEmpty {
                drawEdges(
                    &context,
                    originX: originX,
                    originY: originY,
                    canvasW: canvasW,
                    canvasH: canvasH
                )
            }
        }
        .frame(width: canvasW, height: canvasH, alignment: .topLeading)
        .offset(x: originX, y: originY)
        .allowsHitTesting(false)
    }

    private func drawBackdrop(
        _ context: inout GraphicsContext,
        originX: CGFloat,
        originY: CGFloat,
        canvasW: CGFloat,
        canvasH: CGFloat
    ) {
        let minX = originX - 80
        let maxX = originX + canvasW + 80
        let minY = originY - 80
        let maxY = originY + canvasH + 80
        let effectiveWidth = max(layout.size.width, viewport.width)
        let effectiveHeight = max(layout.size.height, viewport.height)
        let drawMinY = max(0, originY - 20)
        let drawMaxY = min(effectiveHeight, originY + canvasH + 20)

        let bandX0 = max(0, minX)
        let bandX1 = min(effectiveWidth, maxX)
        if bandX1 > bandX0, drawMinY < NetworkLayout.axisHeight {
            context.fill(
                Path(CGRect(
                    x: bandX0,
                    y: 0,
                    width: bandX1 - bandX0,
                    height: NetworkLayout.axisHeight
                )),
                with: .color(NetlasTheme.Surface.headerBar.opacity(0.55))
            )
        }

        var laneDividers = Path()
        for (index, rect) in layout.laneRects.enumerated() {
            guard rect.minY <= maxY, rect.maxY >= minY else { continue }
            let x0 = max(rect.minX, minX)
            let x1 = min(effectiveWidth, maxX)
            guard x1 > x0 else { continue }
            if index % 2 == 0 {
                context.fill(
                    Path(CGRect(x: x0, y: rect.minY, width: x1 - x0, height: rect.height)),
                    with: .color(NetlasTheme.Surface.surfaceSubtle.opacity(0.4))
                )
            }
            laneDividers.move(to: CGPoint(x: x0, y: rect.maxY))
            laneDividers.addLine(to: CGPoint(x: x1, y: rect.maxY))
        }
        if !laneDividers.isEmpty {
            context.stroke(laneDividers, with: .color(.secondary.opacity(0.25)), lineWidth: 1)
        }

        if pxPerDay >= 16, !layout.dayTicks.isEmpty {
            let firstIdx = max(0, Int(floor((minX - NetworkLayout.contentPadding) / pxPerDay)))
            let lastIdx = min(layout.dayTicks.count - 1, Int(ceil((maxX - NetworkLayout.contentPadding) / pxPerDay)))
            if firstIdx <= lastIdx {
                var dayLines = Path()
                let tickMinY = max(NetworkLayout.axisHeight, drawMinY)
                for idx in firstIdx...lastIdx {
                    let x = layout.dayTicks[idx]
                    guard x >= minX && x <= maxX else { continue }
                    dayLines.move(to: CGPoint(x: x, y: tickMinY))
                    dayLines.addLine(to: CGPoint(x: x, y: drawMaxY))
                }
                if !dayLines.isEmpty {
                    context.stroke(dayLines, with: .color(.secondary.opacity(0.05)), lineWidth: 1)
                }
            }
        }

        let skipLabels = pxPerDay < 14
        let drawAxisLabels = originY < NetworkLayout.axisHeight + 40
        let marks = layout.axisMarks
        var startMarkIndex = 0
        var hiMarkIndex = marks.count
        while startMarkIndex < hiMarkIndex {
            let mid = (startMarkIndex + hiMarkIndex) >> 1
            if marks[mid].x < minX {
                startMarkIndex = mid + 1
            } else {
                hiMarkIndex = mid
            }
        }
        var endMarkIndex = startMarkIndex
        while endMarkIndex < marks.count && marks[endMarkIndex].x <= maxX {
            endMarkIndex += 1
        }
        let firstVisibleLabelIndex: Int? = {
            for index in startMarkIndex..<endMarkIndex {
                let mark = marks[index]
                let overlapsToday = layout.todayX.map { (-58...58).contains(mark.x - $0) } ?? false
                if overlapsToday { continue }
                if skipLabels && index % 2 != 0 { continue }
                return index
            }
            return nil
        }()
        var axisLines = Path()
        for index in startMarkIndex..<endMarkIndex {
            let mark = marks[index]
            axisLines.move(to: CGPoint(x: mark.x, y: drawMinY))
            axisLines.addLine(to: CGPoint(x: mark.x, y: drawMaxY))
            let overlapsToday = layout.todayX.map { (-58...58).contains(mark.x - $0) } ?? false
            if drawAxisLabels, (!skipLabels || index % 2 == 0), !overlapsToday {
                let isFirstVisible = firstVisibleLabelIndex == index
                let label = (isFirstVisible || mark.isYearStart) ? mark.yearLabel : mark.label
                context.draw(
                    Text(label)
                        .font(isFirstVisible ? .caption.bold() : .caption)
                        .foregroundStyle(isFirstVisible ? Color.primary : Color.secondary),
                    at: CGPoint(x: mark.x + 5, y: 15),
                    anchor: .leading
                )
            }
        }
        if !axisLines.isEmpty {
            context.stroke(axisLines, with: .color(.secondary.opacity(0.13)), lineWidth: 1)
        }

        if bandX1 > bandX0, drawMinY <= NetworkLayout.axisHeight, drawMaxY >= NetworkLayout.axisHeight {
            var axisBottom = Path()
            axisBottom.move(to: CGPoint(x: bandX0, y: NetworkLayout.axisHeight))
            axisBottom.addLine(to: CGPoint(x: bandX1, y: NetworkLayout.axisHeight))
            context.stroke(axisBottom, with: .color(.secondary.opacity(0.25)), lineWidth: 1)
        }

        if let todayX = layout.todayX, todayX >= minX, todayX <= maxX {
            var line = Path()
            line.move(to: CGPoint(x: todayX, y: drawMinY))
            line.addLine(to: CGPoint(x: todayX, y: drawMaxY))
            context.stroke(line, with: .color(.red.opacity(0.75)), lineWidth: 1.5)
        }
    }

    private func drawEdges(
        _ context: inout GraphicsContext,
        originX: CGFloat,
        originY: CGFloat,
        canvasW: CGFloat,
        canvasH: CGFloat
    ) {
        let visible = CGRect(
            x: originX,
            y: originY,
            width: canvasW,
            height: canvasH
        ).insetBy(dx: -120, dy: -120)

        for edge in layout.edges {
            guard edge.bounds.intersects(visible) else { continue }
            let dimmed = !(related.map {
                $0.contains(edge.fromID) && $0.contains(edge.toID)
            } ?? true)
            context.opacity = dimmed ? 0.14 : 1
            switch edge.kind {
            case .dependency:
                let style = edgeStyle(edge, nodeByID, now)
                context.stroke(edge.line, with: .color(style.color), style: style.stroke)
                context.fill(edge.arrow, with: .color(style.color))
            case .parentChild:
                let color = parentColor(edge.fromID)
                context.stroke(
                    edge.line,
                    with: .color(color),
                    style: StrokeStyle(
                        lineWidth: 2.6,
                        lineCap: .round,
                        dash: [0.1, 5.5]
                    )
                )
                context.fill(edge.arrow, with: .color(color))
            }
        }
        context.opacity = 1
    }
}

/// 纵向桶虚拟化泳道头：只在本层读取 verticalBucket，滚动不重建主视图。
private struct NetworkVisibleLanesLayer: View {
    let layout: NetworkLayout.Result
    let scrollModel: TimelineScrollModel
    let scopedProjects: [Project]
    let nodesByProject: [UUID: [Node]]
    let focusedProjectID: UUID?
    let showFloatingLaneNames: Bool
    let now: Date
    let onEdit: (UUID) -> Void

    var body: some View {
        let virtualize = layout.placed.count > 60
        let (minY, maxY) = scrollModel.verticalRange(virtualize: virtualize)
        let hideInlineForFloating = showFloatingLaneNames && scrollModel.isPastInlineHeaderThreshold

        ForEach(Array(layout.laneRects.enumerated()), id: \.offset) { index, rect in
            if !virtualize || (rect.maxY >= minY && rect.minY <= maxY),
               let projectIndex = layout.laneProjectIndices[safe: index],
               let project = scopedProjects[safe: projectIndex] {
                let projectNodes = nodesByProject[project.id] ?? []
                let overdueCount = projectNodes.reduce(into: 0) { count, node in
                    if node.isOverdue(relativeTo: now) { count += 1 }
                }
                let isCrossCasePartner = focusedProjectID != nil && project.id != focusedProjectID
                LaneHeaderView(
                    project: project,
                    nodeCount: projectNodes.count,
                    overdueCount: overdueCount,
                    isCrossCasePartner: isCrossCasePartner,
                    onEdit: { onEdit(project.id) }
                )
                .frame(height: NetworkLayout.laneLabelHeight, alignment: .leading)
                .offset(x: rect.minX, y: rect.minY)
                .opacity(hideInlineForFloating ? 0 : 1)
                .allowsHitTesting(!hideInlineForFloating)
            }
        }
    }
}

/// 视口固定层的左侧浮动案件名胶囊：挂载在 ScrollView 之外，严格使用视口坐标（x = 10），
/// 彻底避免随画布横向滚动被裁切出左缘；横向滚动超过阈值（>120pt）或纵向滚动使顶栏泳道标题离屏时显现。
private struct NetworkFloatingLaneHeaders: View {
    static let inlineHeaderHideThreshold: CGFloat = 120

    let scrollModel: TimelineScrollModel
    let layout: NetworkLayout.Result
    let projects: [Project]
    let nodesByProject: [UUID: [Node]]
    let viewport: CGSize
    let onFocusProject: (UUID) -> Void

    var body: some View {
        let scrollX = scrollModel.offsetX
        let scrollY = scrollModel.offsetY
        let visH = max(
            viewport.height - NetlasTheme.Layout.floatingToolbarHeight,
            scrollModel.visibleRect.height
        )
        let topLaneIndex = layout.laneRects.indices.first {
            scrollY < layout.laneRects[$0].maxY
        }

        ZStack(alignment: .topLeading) {
            if viewport.width > 0 {
                ForEach(Array(layout.laneRects.enumerated()), id: \.offset) { index, rect in
                    if let projectIndex = layout.laneProjectIndices[safe: index],
                       let project = projects[safe: projectIndex] {
                        let headerAbove = index == topLaneIndex
                            && rect.minY < scrollY - 4
                            && rect.maxY > scrollY + NetworkLayout.laneLabelHeight + 28
                        let floatingUnderHorizontalScroll = scrollX > Self.inlineHeaderHideThreshold
                            && rect.minY >= scrollY - 4
                        if headerAbove || floatingUnderHorizontalScroll {
                            let y: CGFloat = headerAbove ? 6 : (rect.minY - scrollY + 4)
                            if y >= -24 && y <= visH - 20 {
                                Button {
                                    onFocusProject(project.id)
                                } label: {
                                    pill(project: project)
                                }
                                .buttonStyle(.plain)
                                .allowsHitTesting(true)
                                .help("聚焦案件「\(project.name)」")
                                .offset(x: 10, y: y)
                            }
                        }
                    }
                }
            }
        }
    }

    private func pill(project: Project) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(project.displayColor)
                .frame(width: 3, height: 12)
            Text(project.name)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            Text("\(nodesByProject[project.id]?.count ?? 0)")
                .font(.system(size: 10, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(
            NetlasTheme.Surface.surfaceRaised.opacity(0.92),
            in: Capsule()
        )
        .overlay {
            Capsule()
                .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
        }
        .shadow(color: .black.opacity(0.14), radius: 4, y: 1.5)
        .frame(maxWidth: 230, alignment: .leading)
        .contentShape(Capsule())
    }
}

/// 纵向桶虚拟化节点卡层：只在本层读取 verticalBucket，选中节点与链接提交目标始终保留。
private struct NetworkVisibleCardsLayer: View {
    let store: AppStore
    let layout: NetworkLayout.Result
    let scrollModel: TimelineScrollModel
    let nodeByID: [UUID: Node]
    let childCounts: [UUID: Int]
    let linkCounts: [UUID: Int]
    let related: Set<UUID>?
    let selectedNodeID: UUID?
    let compact: Bool
    let now: Date
    let activeLinkDrag: NetworkGraphView.ActiveLinkDrag?
    @Binding var pendingLinkCommit: NetworkGraphView.PendingCanvasLinkCommit?
    let onLinkDragChanged: (UUID, CGPoint, CGPoint) -> Void
    let onLinkDragEnded: (UUID, CGPoint) -> Void
    let onLinkDragCancelled: (UUID) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let virtualize = layout.placed.count > 60
        let (minY, maxY) = scrollModel.verticalRange(virtualize: virtualize)

        ForEach(layout.placed, id: \.node.id) { placed in
            if !virtualize
                || (placed.rect.maxY >= minY && placed.rect.minY <= maxY)
                || placed.node.id == selectedNodeID
                || placed.node.id == activeLinkDrag?.sourceNodeID
                || placed.node.id == pendingLinkCommit?.targetNodeID {
                let cardNode = placed.node
                let cardSelected = selectedNodeID == cardNode.id
                let cardDimmed = related.map { !$0.contains(cardNode.id) } ?? false
                let isDragSource = activeLinkDrag?.sourceNodeID == cardNode.id
                let isDropTarget = activeLinkDrag?.hoveredTargetID == cardNode.id
                let isAnyDragging = activeLinkDrag != nil

                NetworkCardHostView(
                    store: store,
                    colorScheme: colorScheme,
                    placed: placed,
                    childCount: childCounts[cardNode.id] ?? 0,
                    parentTitle: cardNode.parentID.flatMap { nodeByID[$0]?.title },
                    linkCount: linkCounts[cardNode.id] ?? 0,
                    isSelected: cardSelected,
                    isDimmed: cardDimmed,
                    compact: compact,
                    now: now,
                    isDragSource: isDragSource,
                    isDropTarget: isDropTarget,
                    isAnyDragging: isAnyDragging,
                    pendingLinkCommit: $pendingLinkCommit,
                    onLinkDragChanged: onLinkDragChanged,
                    onLinkDragEnded: onLinkDragEnded,
                    onLinkDragCancelled: { onLinkDragCancelled(cardNode.id) }
                )
                .id(placed.node.id)
                .padding(.leading, placed.rect.minX)
                .padding(.top, placed.rect.minY)
            }
        }
    }
}

private struct NetworkCardHostView: View {
    let store: AppStore
    let colorScheme: ColorScheme
    let placed: NetworkLayout.PlacedNode
    let childCount: Int
    let parentTitle: String?
    let linkCount: Int
    let isSelected: Bool
    let isDimmed: Bool
    let compact: Bool
    let now: Date
    let isDragSource: Bool
    let isDropTarget: Bool
    let isAnyDragging: Bool
    @Binding var pendingLinkCommit: NetworkGraphView.PendingCanvasLinkCommit?
    let onLinkDragChanged: (UUID, CGPoint, CGPoint) -> Void
    let onLinkDragEnded: (UUID, CGPoint) -> Void
    let onLinkDragCancelled: () -> Void

    @State private var isCardHovered = false
    @State private var isPortHovered = false
    @GestureState private var isDraggingLink = false

    var body: some View {
        let cardNode = placed.node
        let showPort = (isCardHovered || isPortHovered || isSelected || isDragSource)
            && (!isAnyDragging || isDragSource)

        NodeCardView(
            colorScheme: colorScheme,
            node: cardNode,
            childCount: childCount,
            parentTitle: parentTitle,
            linkCount: linkCount,
            isSelected: isSelected,
            isDimmed: isDimmed,
            compact: compact,
            now: now,
            vocabulary: store.vocabulary
        )
        .equatable()
        .onHover { isCardHovered = $0 }
        .onTapGesture { store.selectedNodeID = cardNode.id }
        .onTapGesture(count: 2) { store.selectedNodeID = cardNode.id }
        .contextMenu { NodeContextMenu(store: store, node: cardNode) }
        .overlay {
            if isDropTarget {
                let shape = RoundedRectangle(cornerRadius: NetlasTheme.Radius.lg, style: .continuous)
                shape
                    .fill(Color.accentColor.opacity(0.08))
                    .overlay {
                        shape.strokeBorder(Color.accentColor, lineWidth: 2)
                    }
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .trailing) {
            if showPort {
                ZStack {
                    Circle()
                        .fill(NetlasTheme.Surface.surfaceRaised)
                    Circle()
                        .strokeBorder(Color.accentColor, lineWidth: 1.5)
                    Image(systemName: "plus")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                }
                .frame(width: 14, height: 14)
                .shadow(color: .black.opacity(0.14), radius: 2, y: 1)
                .frame(width: 22, height: 22)
                .contentShape(Circle())
                .onHover { isPortHovered = $0 }
                .highPriorityGesture(
                    DragGesture(minimumDistance: 3, coordinateSpace: .named("netlas-network-canvas"))
                        .updating($isDraggingLink) { _, state, _ in
                            state = true
                        }
                        .onChanged { value in
                            let startPoint = CGPoint(x: placed.rect.maxX, y: placed.rect.midY)
                            onLinkDragChanged(cardNode.id, startPoint, value.location)
                        }
                        .onEnded { value in
                            onLinkDragEnded(cardNode.id, value.location)
                        }
                )
                .help("拖拽至其他节点以建立关联")
                .offset(x: 11)
            }
        }
        .onChange(of: isDraggingLink) { _, active in
            if !active {
                onLinkDragCancelled()
            }
        }
        .popover(
            isPresented: Binding(
                get: { pendingLinkCommit?.targetNodeID == cardNode.id },
                set: { presented in
                    if !presented && pendingLinkCommit?.targetNodeID == cardNode.id {
                        pendingLinkCommit = nil
                    }
                }
            ),
            arrowEdge: .leading
        ) {
            if let pending = pendingLinkCommit, pending.targetNodeID == cardNode.id {
                CanvasLinkCommitPopover(
                    store: store,
                    sourceNodeID: pending.sourceNodeID,
                    targetNodeID: pending.targetNodeID,
                    onCancel: { pendingLinkCommit = nil },
                    onCommit: { kind, notify in
                        _ = store.addLink(
                            sourceID: pending.sourceNodeID,
                            targetID: pending.targetNodeID,
                            kind: kind,
                            notifyOnSourceDone: notify
                        )
                        pendingLinkCommit = nil
                    }
                )
            }
        }
    }
}

private struct NetworkLinkDragPreviewLayer: View {
    let drag: NetworkGraphView.ActiveLinkDrag
    let placedNodes: [NetworkLayout.PlacedNode]

    var body: some View {
        let targetPoint: CGPoint = {
            if let targetID = drag.hoveredTargetID,
               let target = placedNodes.first(where: { $0.node.id == targetID }) {
                return CGPoint(x: target.rect.minX, y: target.rect.midY)
            }
            return drag.currentPoint
        }()
        let from = drag.startPoint
        let to = targetPoint
        let dx = max(48, abs(to.x - from.x) * 0.45)
        let c1 = CGPoint(x: from.x + dx, y: from.y)
        let c2 = CGPoint(x: to.x - dx, y: to.y)

        ZStack(alignment: .topLeading) {
            Path { path in
                path.move(to: from)
                path.addCurve(to: to, control1: c1, control2: c2)
            }
            .stroke(
                Color.accentColor,
                style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [6, 4])
            )

            orientedArrowHead(at: to, from: c2, size: 9)
                .fill(Color.accentColor)
        }
        .allowsHitTesting(false)
    }

    private func orientedArrowHead(at tip: CGPoint, from control: CGPoint, size: CGFloat) -> Path {
        let vx = tip.x - control.x
        let vy = tip.y - control.y
        let angle = (vx * vx + vy * vy) > 0.5 ? atan2(vy, vx) : 0
        let cosA = cos(angle)
        let sinA = sin(angle)
        let baseX = tip.x - size * cosA
        let baseY = tip.y - size * sinA
        let perpX = -sinA * (size * 0.5)
        let perpY = cosA * (size * 0.5)
        var path = Path()
        path.move(to: tip)
        path.addLine(to: CGPoint(x: baseX + perpX, y: baseY + perpY))
        path.addLine(to: CGPoint(x: baseX - perpX, y: baseY - perpY))
        path.closeSubpath()
        return path
    }
}

private struct CanvasLinkCommitPopover: View {
    let store: AppStore
    let sourceNodeID: UUID
    let targetNodeID: UUID
    let onCancel: () -> Void
    let onCommit: (LinkKind, Bool) -> Void

    @State private var selectedKind: LinkKind = .dependency
    @State private var notifyOnSourceDone = false

    private var sourceTitle: String {
        store.node(with: sourceNodeID)?.title ?? "上游节点"
    }

    private var targetTitle: String {
        store.node(with: targetNodeID)?.title ?? "下游节点"
    }

    private var canLinkSelectedKind: Bool {
        store.canLink(from: sourceNodeID, to: targetNodeID, kind: selectedKind)
    }

    private var validationErrorText: String? {
        guard !canLinkSelectedKind else { return nil }
        let duplicate = store.data.links.contains {
            $0.sourceNodeID == sourceNodeID
                && $0.targetNodeID == targetNodeID
                && $0.kind == selectedKind
        }
        if duplicate {
            return "已存在相同的「\(selectedKind.label)」关联"
        }
        return "该先决依赖会形成循环，无法建立"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: NetlasTheme.Space.s12) {
            HStack(spacing: NetlasTheme.Space.s6) {
                Image(systemName: "link.badge.plus")
                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                    .foregroundStyle(Color.accentColor)
                Text("建立节点关联")
                    .font(NetlasTheme.TypeScale.bodySemibold)
                    .foregroundStyle(NetlasTheme.Text.primary)
            }

            HStack(spacing: NetlasTheme.Space.s6) {
                Text(sourceTitle)
                    .font(NetlasTheme.TypeScale.caption)
                    .foregroundStyle(NetlasTheme.Text.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "arrow.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(NetlasTheme.Text.secondary)
                Text(targetTitle)
                    .font(NetlasTheme.TypeScale.caption)
                    .foregroundStyle(NetlasTheme.Text.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, NetlasTheme.Space.s8)
            .padding(.vertical, NetlasTheme.Space.s6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                NetlasTheme.Surface.surfaceSubtle,
                in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
            )

            VStack(alignment: .leading, spacing: NetlasTheme.Space.s4) {
                ForEach(LinkKind.allCases) { kind in
                    let isSelected = selectedKind == kind
                    let isValid = store.canLink(from: sourceNodeID, to: targetNodeID, kind: kind)
                    let kindTint = kind == .reference ? NetlasTheme.Semantic.reference : kind.color
                    Button {
                        selectedKind = kind
                    } label: {
                        HStack(spacing: NetlasTheme.Space.s8) {
                            Image(systemName: kind.systemImage)
                                .font(NetlasTheme.TypeScale.caption)
                                .foregroundStyle(kindTint)
                                .frame(width: 14)
                            Text(kind.label)
                                .font(isSelected ? NetlasTheme.TypeScale.bodySmallSemibold : NetlasTheme.TypeScale.bodySmall)
                                .foregroundStyle(NetlasTheme.Text.primary)
                            Spacer(minLength: 8)
                            if !isValid {
                                Text(kind == .dependency ? "成环/重复" : "重复")
                                    .font(NetlasTheme.TypeScale.captionCompact)
                                    .foregroundStyle(NetlasTheme.Semantic.overdue.foreground)
                            } else if isSelected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .padding(.horizontal, NetlasTheme.Space.s8)
                        .padding(.vertical, NetlasTheme.Space.s6)
                        .background(
                            RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
                                .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }

            if let error = validationErrorText {
                HStack(spacing: NetlasTheme.Space.s6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(NetlasTheme.TypeScale.caption)
                        .foregroundStyle(NetlasTheme.Semantic.overdue.foreground)
                    Text(error)
                        .font(NetlasTheme.TypeScale.caption)
                        .foregroundStyle(NetlasTheme.Semantic.overdue.foreground)
                }
            }

            Toggle("上游完成后联动提醒", isOn: $notifyOnSourceDone)
                .font(NetlasTheme.TypeScale.bodySmall)
                .toggleStyle(.checkbox)

            HStack(spacing: NetlasTheme.Space.s8) {
                Spacer(minLength: 0)
                Button("取消", action: onCancel)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button("建立关联") {
                    onCommit(selectedKind, notifyOnSourceDone)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!canLinkSelectedKind)
            }
        }
        .padding(NetlasTheme.Space.s12)
        .frame(width: 276)
    }
}

/// 泳道头视图：独立承载 hover 状态以显示案件编辑按钮，不触发主画布重算。
private struct LaneHeaderView: View {
    let project: Project
    let nodeCount: Int
    let overdueCount: Int
    let isCrossCasePartner: Bool
    let onEdit: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "briefcase.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(project.displayColor)
                .frame(width: 22, height: 22)
                .background(
                    project.displayColor.opacity(0.16),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
            Text(project.name)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(project.isArchived ? .secondary : .primary)
            if isCrossCasePartner {
                NetlasPill(text: "跨案关联", style: .subtle, size: .compact)
            }
            if let caseNumber = project.effectiveCaseNumber, !caseNumber.isEmpty {
                Text(caseNumber)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text("\(nodeCount) 项")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            if overdueCount > 0 {
                NetlasPill(
                    text: "逾期 \(overdueCount)",
                    style: .solid(NetlasTheme.Semantic.overdue.foreground),
                    size: .compact,
                    numeric: true
                )
            }
            if project.isArchived {
                NetlasPill(text: "已归档", style: .subtle, size: .compact)
            }
            Button(action: onEdit) {
                Image(systemName: "pencil")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(4)
                    .background(.quaternary.opacity(0.6), in: Circle())
            }
            .buttonStyle(.plain)
            .opacity(isHovering ? 1 : 0)
            .help("编辑案件信息")
        }
        .padding(.horizontal, 12)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
