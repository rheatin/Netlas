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
    @AppStorage(InspectorLayoutMetrics.widthStorageKey)
    private var inspectorWidth: Double = InspectorLayoutMetrics.defaultWidth

    private var effectiveInspectorInset: CGFloat {
        InspectorLayoutMetrics.effectiveInset(
            isOpen: store.selectedNodeID != nil,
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
        .navigationTitle("网络图")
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
                let layout = layoutMemo.resolve(
                    key: layoutKey(
                        dataRevision: store.dataRevision,
                        todayDayOrdinal: CalendarDayIndex.dayOrdinal(for: now),
                        scopeHash: store.layoutScopeHash,
                        scale: pxPerDay
                    )
                ) {
                    NetworkLayout.compute(
                        nodes: scopedNodes,
                        projects: scopedProjects,
                        links: visibleLinks,
                        pxPerDay: pxPerDay,
                        relatedNodeIDs: nil,
                        today: now
                    )
                }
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
                                .frame(width: layout.size.width, height: layout.size.height)
                                .contentShape(Rectangle())
                                .onTapGesture { store.selectedNodeID = nil }
                                .onContinuousHover { phase in
                                    let timelineMaxX = (layout.dayTicks.last
                                        ?? (layout.size.width - NetworkLayout.contentPadding)) + pxPerDay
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
                                now: now,
                                onEdit: { store.editingProjectID = $0 }
                            )

                            // 节点卡：>20 条时按 240pt 纵向桶虚拟化，选中节点始终保留。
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
                                now: now
                            )

                            // 选中节点时的关联交点浮窗胶囊（跨案/特殊关联或有备注时显现）
                            if store.selectedNodeID != nil {
                                ForEach(calloutEdges(from: layout.edges, related: related), id: \.id) { item in
                                    intersectionPill(kind: item.kind, text: item.text)
                                        .position(x: item.point.x, y: item.point.y)
                                        .allowsHitTesting(false)
                                        .zIndex(3)
                                }
                            }

                            // 横向滚动后原始泳道头移出视口时，在各泳道顶部 32pt 标题带内浮现案件胶囊；
                            // 放在 ScrollView 同一内容坐标系中，严格位于所有节点卡上方且不受安全区偏移影响。
                            NetworkFloatingLaneHeaders(
                                layout: layout,
                                scrollModel: scrollModel,
                                projects: scopedProjects,
                                nodesByProject: nodesByProject
                            )
                            .zIndex(4)
                        }
                        .frame(
                            minWidth: max(layout.size.width, proxy.size.width),
                            minHeight: max(layout.size.height, proxy.size.height),
                            alignment: .topLeading
                        )
                        .id("netlas-network-canvas")
                    }
                    .onScrollGeometryChange(for: CGRect.self) { geometry in
                        geometry.visibleRect
                    } action: { _, newValue in
                        scrollModel.update(to: newValue)
                    }
                    .simultaneousGesture(TimelineCanvasControl.magnifyGesture(
                        viewport: proxy.size,
                        range: scaleRange,
                        currentOffsetX: { scrollModel.rawOffset.x },
                        pxPerDay: $pxPerDay,
                        magnifyStart: $magnifyStart,
                        pendingAnchor: $pendingAnchor
                    ))

                    LegendView()
                        .padding(12)
                        .inspectorTrailingPadding(isOpen: store.selectedNodeID != nil, extra: 176)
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
                    .padding(.top, NetworkLayout.axisHeight + 10)
                    .padding(.trailing, 14)
                    .inspectorTrailingPadding(isOpen: store.selectedNodeID != nil)
                }
                .background(WarmCanvasBackground())
                .overlay(alignment: .bottomTrailing) {
                    CanvasZoomBar(
                        zoomPercent: Int((pxPerDay / basePxPerDay * 100).rounded()),
                        onZoomOut: { zoomBy(1 / 1.25, viewport: proxy.size) },
                        onZoomIn: { zoomBy(1.25, viewport: proxy.size) },
                        onFit: {
                            fitToWindow(
                                viewport: proxy.size,
                                layoutWidth: layout.size.width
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
                    .padding(12)
                    .inspectorTrailingPadding(isOpen: store.selectedNodeID != nil)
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
                    .inspectorTrailingPadding(isOpen: store.selectedNodeID != nil)
                    .padding(.top, NetworkLayout.axisHeight + 10)
                }
                .overlay {
                    TimelineHoverDateOverlay(model: hoverDateModel)
                }
                .navigationTitle("网络图")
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
            }
        }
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
        let accent: Color = (kind == .reference && colorScheme == .dark)
            ? Color(red: 0.64, green: 0.66, blue: 1.0)
            : kind.color
        return HStack(spacing: 4) {
            Image(systemName: kind.systemImage)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(accent)
            Text(text)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .frame(maxWidth: 172)
        .background(.regularMaterial, in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(accent.opacity(0.75), lineWidth: 1)
        }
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
        let target = pxPerDay * (viewport.width - 8) / layoutWidth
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

        let fitsHorizontally = layout.size.width <= viewport.width * 1.15
        let fitsVertically = layout.size.height <= viewport.height * 1.15
        if fitsHorizontally && fitsVertically {
            fitToWindow(viewport: viewport, layoutWidth: layout.size.width)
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
        let canvasW = max(1, min(layout.size.width, viewport.width))
        let canvasH = max(1, min(layout.size.height, viewport.height))
        let originX = max(0, min(scrollModel.visibleRect.minX, max(0, layout.size.width - canvasW)))
        let originY = max(0, min(scrollModel.visibleRect.minY, max(0, layout.size.height - canvasH)))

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
        let height = layout.size.height
        let drawMinY = max(0, originY - 20)
        let drawMaxY = min(height, originY + canvasH + 20)

        let bandX0 = max(0, minX)
        let bandX1 = min(layout.size.width, maxX)
        if bandX1 > bandX0, drawMinY < NetworkLayout.axisHeight {
            context.fill(
                Path(CGRect(
                    x: bandX0,
                    y: 0,
                    width: bandX1 - bandX0,
                    height: NetworkLayout.axisHeight
                )),
                with: .color(Color(nsColor: .controlBackgroundColor).opacity(0.55))
            )
        }

        var laneDividers = Path()
        for (index, rect) in layout.laneRects.enumerated() {
            guard rect.minY <= maxY, rect.maxY >= minY else { continue }
            let x0 = max(rect.minX, minX)
            let x1 = min(rect.maxX, maxX)
            guard x1 > x0 else { continue }
            if index % 2 == 0 {
                context.fill(
                    Path(CGRect(x: x0, y: rect.minY, width: x1 - x0, height: rect.height)),
                    with: .color(Color(nsColor: .controlBackgroundColor).opacity(0.4))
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
    let now: Date
    let onEdit: (UUID) -> Void

    var body: some View {
        let virtualize = layout.placed.count > 60
        let (minY, maxY) = scrollModel.verticalRange(virtualize: virtualize)
        let hideInlineForFloating = max(0, scrollModel.visibleRect.minX) > NetworkFloatingLaneHeaders.inlineHeaderHideThreshold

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

/// 横向滚动后的浮动案件名：与泳道/卡片共享同一 ScrollView 内容坐标系，
/// 严格落在每条泳道顶部 32pt 标题带内（永远位于节点卡 minY 上方），
/// 且仅在横向滚动将原始泳道标题推出视口（>160pt）或纵向滚动将泳道头推出顶缘时显现。
private struct NetworkFloatingLaneHeaders: View {
    static let inlineHeaderHideThreshold: CGFloat = 160

    let layout: NetworkLayout.Result
    let scrollModel: TimelineScrollModel
    let projects: [Project]
    let nodesByProject: [UUID: [Node]]

    var body: some View {
        let visible = scrollModel.visibleRect
        let scrollX = max(0, visible.minX)
        let scrollY = max(0, visible.minY)
        let visibleMaxY = visible.maxY
        // 视口顶端所在的泳道：当它自己的标题滚出顶部且下方仍有节点卡可见时，钉在顶缘。
        let topLaneIndex = layout.laneRects.indices.first {
            scrollY < layout.laneRects[$0].maxY
        }
        let pinY = max(scrollY + 6, NetworkLayout.axisHeight + 4)

        ZStack(alignment: .topLeading) {
            if visible.width > 0 {
                ForEach(Array(layout.laneRects.enumerated()), id: \.offset) { index, rect in
                    if let projectIndex = layout.laneProjectIndices[safe: index],
                       let project = projects[safe: projectIndex] {
                        let headerBandY = rect.minY + 4
                        let headerAbove = index == topLaneIndex
                            && rect.minY < scrollY - 4
                            && rect.maxY > scrollY + NetworkLayout.laneLabelHeight + 28
                        let floatingUnderHorizontalScroll = scrollX > Self.inlineHeaderHideThreshold
                            && rect.minY >= scrollY - 4
                            && rect.minY < visibleMaxY - NetworkLayout.laneLabelHeight
                        if headerAbove || floatingUnderHorizontalScroll {
                            pill(project: project)
                                .offset(
                                    x: scrollX + 8,
                                    y: headerAbove ? pinY : headerBandY
                                )
                        }
                    }
                }
            }
        }
        .allowsHitTesting(false)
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
                .truncationMode(.middle)
                .frame(maxWidth: 210, alignment: .leading)
            Text("\(nodesByProject[project.id]?.count ?? 0)")
                .font(.system(size: 9.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(
            Color(nsColor: .windowBackgroundColor),
            in: Capsule()
        )
        .overlay {
            Capsule()
                .strokeBorder(project.displayColor.opacity(0.42), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.14), radius: 4, y: 1.5)
    }
}

/// 纵向桶虚拟化节点卡层：只在本层读取 verticalBucket，选中节点始终保留。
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

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let virtualize = layout.placed.count > 60
        let (minY, maxY) = scrollModel.verticalRange(virtualize: virtualize)

        ForEach(layout.placed, id: \.node.id) { placed in
            if !virtualize
                || (placed.rect.maxY >= minY && placed.rect.minY <= maxY)
                || placed.node.id == selectedNodeID {
                nodeCard(placed)
            }
        }
    }

    private func nodeCard(_ placed: NetworkLayout.PlacedNode) -> some View {
        let cardNode = placed.node
        let cardSelected = selectedNodeID == cardNode.id
        let cardDimmed = related.map { !$0.contains(cardNode.id) } ?? false
        return NodeCardView(
            colorScheme: colorScheme,
            node: cardNode,
            childCount: childCounts[cardNode.id] ?? 0,
            parentTitle: cardNode.parentID.flatMap { nodeByID[$0]?.title },
            linkCount: linkCounts[cardNode.id] ?? 0,
            isSelected: cardSelected,
            isDimmed: cardDimmed,
            compact: compact,
            now: now,
            vocabulary: store.vocabulary
        )
        .equatable()
        .onTapGesture { store.selectedNodeID = placed.node.id }
        .onTapGesture(count: 2) { store.selectedNodeID = placed.node.id }
        .contextMenu { NodeContextMenu(store: store, node: placed.node) }
        .id(placed.node.id)
        .padding(.leading, placed.rect.minX)
        .padding(.top, placed.rect.minY)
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
                .font(.system(size: 13.5, weight: .bold))
                .foregroundStyle(project.isArchived ? .secondary : .primary)
            if isCrossCasePartner {
                Text("跨案关联")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color.secondary.opacity(0.14), in: Capsule())
                    .overlay {
                        Capsule()
                            .strokeBorder(Color.secondary.opacity(0.22), lineWidth: 0.75)
                    }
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
                Text("逾期 \(overdueCount)")
                    .font(.system(size: 10, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color.red.opacity(0.9), in: Capsule())
            }
            if project.isArchived {
                Text("已归档")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Color.secondary.opacity(0.14), in: Capsule())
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
