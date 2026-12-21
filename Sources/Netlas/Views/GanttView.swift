import AppKit
import SwiftUI

/// 时间轴（甘特网格）：按案件/项目分组的行，周网格线，条形按 6 种状态语义着色，
/// 逾期绯红警示、法定死线盾牌标、清单进度与倒计时微标、4 类关联语义边线，今天红线。
/// 左侧行头列与顶部周头用滚动偏移补偿实现“粘性固定”。
struct GanttView: View {
    let store: AppStore
    @Environment(\.colorScheme) private var colorScheme

    private struct ActiveBarDrag: Equatable {
        let nodeID: UUID
        let mode: GanttLayout.DragMode
        var deltaDays: Int
    }

    private struct PendingStatutoryReschedule: Identifiable {
        let id = UUID()
        let nodeID: UUID
        let title: String
        let oldRange: String
        let newStart: Date
        let newEnd: Date
        let deltaDays: Int
    }

    /// 每天像素数 = 时间刻度。默认 22，范围 9–55（即 0.4–2.5 倍）。
    @State private var pxPerDay: CGFloat = 22
    @State private var scrollModel = TimelineScrollModel()
    /// 首次打开自动适应窗口只执行一次（切换视图回来时不重置用户缩放）。
    @State private var didInitialFit = false
    private let scaleRange: ClosedRange<CGFloat> = 9...55
    private let baseScale: CGFloat = 22

    @State private var layoutMemo = LayoutMemo<GanttLayout.Result>()
    /// 待执行的锚点补偿（与 NetworkGraphView 同一套缩放数学）。
    @State private var pendingAnchor: TimelineZoomAnchor?
    @State private var magnifyStart: TimelineMagnifyState?
    @State private var activeDrag: ActiveBarDrag?
    @State private var pendingStatutoryReschedule: PendingStatutoryReschedule?
    @State private var hoverDateModel = TimelineHoverDateModel()
    @State private var collapsedProjectIDs: Set<UUID> = []
    @AppStorage("netlas.ganttShowsNodeList") private var showsNodeList = true
    @AppStorage(InspectorLayoutMetrics.widthStorageKey)
    private var inspectorWidth: Double = InspectorLayoutMetrics.defaultWidth

    private var effectiveInspectorInset: CGFloat {
        InspectorLayoutMetrics.effectiveInset(
            isOpen: store.isInspectorOpen,
            storedWidth: inspectorWidth
        )
    }

    private var nodeListWidth: CGFloat {
        showsNodeList ? GanttLayout.headerWidth : 0
    }

    var body: some View {
        if store.data.projects.isEmpty {
            EmptyWorkspaceWelcomeView(store: store)
        } else {
            if store.scopedNodes.isEmpty {
                emptyState
            } else {
                ganttBody
            }
        }
    }

    private var emptyState: some View {
        ScopedNodesEmptyState(
            store: store,
            systemImage: "chart.bar",
            viewNoun: "时间轴",
            unfocusLabel: "显示全部案件"
        )
        .navigationTitle("")
    }

    private var ganttBody: some View {
        ScrollViewReader { scrollProxy in
            GeometryReader { proxy in
                let now = Date.minuteQuantizedNow
                let scopedNodes = store.scopedNodes
                let scopedProjects = store.scopedProjects
                let scopedIDs = Set(scopedNodes.map(\.id))
                let visibleLinks = store.data.links.filter {
                    scopedIDs.contains($0.sourceNodeID) && scopedIDs.contains($0.targetNodeID)
                }
                let nodeByID = Dictionary(uniqueKeysWithValues: scopedNodes.map { ($0.id, $0) })
                let related = store.relatedNodeIDs(for: store.selectedNodeID)

                let minTimelineWidth = ceil(max(0, proxy.size.width - nodeListWidth))
                let layout = layoutMemo.resolve(
                    key: layoutKey(
                        dataRevision: store.dataRevision,
                        todayDayOrdinal: CalendarDayIndex.dayOrdinal(for: now),
                        scopeHash: store.layoutScopeHash,
                        scale: pxPerDay,
                        headerWidth: nodeListWidth,
                        minWidth: minTimelineWidth,
                        extraHash: collapsedProjectsHash
                    )
                ) {
                    GanttLayout.compute(
                        nodes: scopedNodes,
                        projects: scopedProjects,
                        links: visibleLinks,
                        pxPerDay: pxPerDay,
                        relatedNodeIDs: nil,
                        today: now,
                        headerWidth: nodeListWidth,
                        minTimelineWidth: minTimelineWidth,
                        collapsedProjectIDs: collapsedProjectIDs
                    )
                }
                let canvasWidth = max(layout.size.width, proxy.size.width)
                let canvasHeight = max(layout.size.height, proxy.size.height)
                let viewportMarkers = layout.groups.flatMap { group in
                    group.rows.map { row in
                        TimelineViewportMarker(
                            nodeID: row.node.id,
                            minX: row.barRect.minX,
                            maxX: row.barRect.maxX,
                            startDate: row.node.start,
                            endDate: row.node.end
                        )
                    }
                }
                let groupBandOpacity: Double = colorScheme == .dark ? 0.06 : 0.04
                let hasAnyLines = !layout.edges.isEmpty
                    || !layout.parentLinks.isEmpty
                    || layout.groups.contains { group in
                        group.rows.contains { $0.summarySpan != nil }
                    }

                ZStack(alignment: .bottomLeading) {
                    ScrollView([.horizontal, .vertical]) {
                        ZStack(alignment: .topLeading) {
                            Color.clear
                                .frame(width: canvasWidth, height: canvasHeight)
                                .contentShape(Rectangle())
                                .onTapGesture { store.selectedNodeID = nil }
                                .onContinuousHover { phase in
                                    hoverDateModel.handleHover(
                                        phase,
                                        minX: nodeListWidth,
                                        maxX: nodeListWidth + layout.timelineWidth,
                                        origin: layout.origin,
                                        pxPerDay: pxPerDay,
                                        leadingInset: nodeListWidth,
                                        scrollOffset: scrollModel.rawOffset
                                    )
                                }

                            // 视口尺寸背景 Canvas（周末带 / 日·周网格线 / 分组横带 / 今天列）
                            GanttViewportBackgroundCanvas(
                                layout: layout,
                                scrollModel: scrollModel,
                                viewport: proxy.size,
                                canvasWidth: canvasWidth,
                                pxPerDay: pxPerDay,
                                headerWidth: nodeListWidth,
                                groupBandOpacity: groupBandOpacity
                            )

                            // 无任何边/括号/树线时完全省略整层 Canvas（Excel 导入常见 0 依赖）。
                            if hasAnyLines {
                                GanttViewportLinesCanvas(
                                    layout: layout,
                                    scrollModel: scrollModel,
                                    viewport: proxy.size,
                                    canvasWidth: canvasWidth,
                                    headerWidth: nodeListWidth,
                                    nodeByID: nodeByID,
                                    related: related,
                                    now: now,
                                    projectColors: Dictionary(
                                        uniqueKeysWithValues: scopedProjects.map {
                                            ($0.id, $0.displayColor)
                                        }
                                    ),
                                    edgeStyle: { edge, nodes, date in
                                        edge.semanticStrokeStyle(
                                            variant: .gantt,
                                            nodeByID: nodes,
                                            now: date
                                        )
                                    }
                                )
                            }

                            // 条形 + 分组底部分隔线（不读取滚动偏移）
                            GanttVisibleBars(
                                layout: layout,
                                scrollModel: scrollModel,
                                viewportHeight: proxy.size.height,
                                activeDragNodeID: activeDrag?.nodeID,
                                canvasWidth: canvasWidth,
                                rowContent: { rowBar($0, related: related, now: now) },
                                rollUpContent: { group in
                                    GanttCollapsedRollUpBar(
                                        group: group,
                                        headerWidth: nodeListWidth,
                                        onExpand: {
                                            collapsedProjectIDs.remove(group.project.id)
                                        },
                                        onFocus: {
                                            store.focusSingleCase(group.project.id)
                                        }
                                    )
                                }
                            )

                            // 顶部周头 / 左上角角落格 / 左侧行头列全部由外层
                            // GanttFixedChrome 的视口固定层统一渲染（唯一出处），
                            // 避免同层双份绘制与偏移相互抵消。
                        }
                        .frame(
                            minWidth: max(layout.size.width, proxy.size.width),
                            minHeight: max(layout.size.height, proxy.size.height),
                            alignment: .topLeading
                        )
                        .id("netlas-gantt-canvas")
                        .background {
                            ScrollOffsetObserver(onRectChange: { scrollModel.update(to: $0) })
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
                }
                .overlay(alignment: .topTrailing) {
                    ScopeStatusCapsule(
                        store: store,
                        scopedProjectCount: scopedProjects.count,
                        style: .floatingGlass(
                            focusLabel: "聚焦案件 · 显示全部",
                            contextSuffix: ""
                        )
                    )
                    .padding(.top, NetlasTheme.Layout.floatingToolbarHeight + GanttLayout.weekHeaderHeight + 10)
                    .padding(.trailing, 14)
                    .inspectorTrailingPadding(isOpen: store.isInspectorOpen)
                }
                .background(WarmCanvasBackground().ignoresSafeArea(edges: .top))
                .overlay(alignment: .bottomTrailing) {
                    CanvasZoomBar(
                        zoomPercent: Int((pxPerDay / baseScale * 100).rounded()),
                        onZoomOut: { zoomBy(1 / 1.25, viewport: proxy.size) },
                        onZoomIn: { zoomBy(1.25, viewport: proxy.size) },
                        onFit: {
                            fitToWindow(
                                viewport: proxy.size,
                                layout: layout
                            )
                        },
                        onResetZoom: {
                            zoomBy(baseScale / max(pxPerDay, 0.1), viewport: proxy.size)
                        },
                        onCenterFocus: {
                            centerOnFocus(
                                nodes: scopedNodes,
                                now: now,
                                viewport: proxy.size,
                                layout: layout,
                                scrollProxy: scrollProxy
                            )
                        },
                        canZoomOut: pxPerDay > scaleRange.lowerBound + 0.05,
                        canZoomIn: pxPerDay < scaleRange.upperBound - 0.05
                    )
                    .padding(12)
                    .inspectorTrailingPadding(isOpen: store.isInspectorOpen)
                }
                .overlay(alignment: .top) {
                    TimelineOffscreenCueBar(
                        markers: viewportMarkers,
                        visibleXRange: {
                            let minX = scrollModel.offsetX
                            let visibleWidth = max(1, proxy.size.width - nodeListWidth - effectiveInspectorInset)
                            return (minX, minX + visibleWidth)
                        },
                        onEarlier: { date, _, isExtreme in
                            scrollTimeline(
                                to: date,
                                alignment: isExtreme
                                    ? earlierRevealAlignment(viewport: proxy.size)
                                    : stepEarlierAlignment(viewport: proxy.size),
                                viewport: proxy.size,
                                layout: layout,
                                scrollProxy: scrollProxy,
                                verticalAnchor: currentVerticalAnchor(
                                    viewport: proxy.size,
                                    layout: layout
                                )
                            )
                        },
                        onLater: { date, _, isExtreme in
                            scrollTimeline(
                                to: date,
                                alignment: isExtreme
                                    ? laterRevealAlignment(viewport: proxy.size)
                                    : stepLaterAlignment(viewport: proxy.size),
                                viewport: proxy.size,
                                layout: layout,
                                scrollProxy: scrollProxy,
                                verticalAnchor: currentVerticalAnchor(
                                    viewport: proxy.size,
                                    layout: layout
                                )
                            )
                        }
                    )
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.leading, nodeListWidth)
                    .inspectorTrailingPadding(isOpen: store.isInspectorOpen)
                    .padding(.top, NetlasTheme.Layout.floatingToolbarHeight + GanttLayout.weekHeaderHeight + 10)
                }
                .overlay {
                    TimelineHoverDateOverlay(model: hoverDateModel)
                        .padding(.top, NetlasTheme.Layout.floatingToolbarHeight)
                }
                .overlay(alignment: .topLeading) {
                    GanttFixedChrome(
                        layout: layout,
                        scrollModel: scrollModel,
                        viewport: CGSize(
                            width: proxy.size.width,
                            height: max(0, proxy.size.height - NetlasTheme.Layout.floatingToolbarHeight)
                        ),
                        pxPerDay: pxPerDay,
                        headerWidth: nodeListWidth,
                        onCollapseNodeList: {
                            withAnimation(.snappy(duration: 0.2)) {
                                showsNodeList = false
                            }
                        }
                    ) {
                        if showsNodeList {
                            GanttVisibleRowHeaders(
                                layout: layout,
                                scrollModel: scrollModel,
                                viewportHeight: proxy.size.height,
                                activeDragNodeID: activeDrag?.nodeID,
                                groupContent: { groupHeader($0, scopedProjects: scopedProjects, layoutGroups: layout.groups) },
                                rowContent: { rowHeader($0, related: related, now: now) }
                            )
                        }
                    }
                    .frame(
                        width: proxy.size.width,
                        height: max(0, proxy.size.height - NetlasTheme.Layout.floatingToolbarHeight),
                        alignment: .topLeading
                    )
                    .clipped()
                    .allowsHitTesting(showsNodeList)
                    .padding(.top, NetlasTheme.Layout.floatingToolbarHeight)
                }
                .overlay(alignment: .topLeading) {
                    if !showsNodeList {
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                showsNodeList = true
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "sidebar.left")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("展开节点列表")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .glassEffect(.regular.interactive(), in: .capsule)
                            .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, NetlasTheme.Layout.floatingToolbarHeight + GanttLayout.weekHeaderHeight + 10)
                        .padding(.leading, 12)
                        .help("展开左侧节点列表")
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    LegendView()
                        .padding(.leading, nodeListWidth + 12)
                        .padding(.bottom, 12)
                        .padding(.trailing, effectiveInspectorInset + 178)
                }
                .navigationTitle("")
                .onAppear {
                    guard !didInitialFit else { return }
                    didInitialFit = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        applyInitialViewport(
                            nodes: scopedNodes,
                            now: now,
                            viewport: proxy.size,
                            layout: layout,
                            scrollProxy: scrollProxy
                        )
                    }
                }
                .onChange(of: store.focusedProjectID) { _, _ in
                    guard didInitialFit else { return }
                    recenterForScopeChange(
                        nodes: scopedNodes,
                        now: now,
                        viewport: proxy.size,
                        layout: layout,
                        scrollProxy: scrollProxy
                    )
                }
                .onChange(of: store.focusedCaseGroupID) { _, _ in
                    guard didInitialFit else { return }
                    recenterForScopeChange(
                        nodes: scopedNodes,
                        now: now,
                        viewport: proxy.size,
                        layout: layout,
                        scrollProxy: scrollProxy
                    )
                }
                .onChange(of: showsNodeList) { _, _ in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        scrollToTimelineAnchor(UnitPoint(x: 0.45, y: 0), scrollProxy: scrollProxy)
                    }
                }
                .onChange(of: pxPerDay) { _, newPx in
                    TimelineCanvasControl.applyZoomAnchor(
                        pendingAnchor,
                        newPx: newPx,
                        leadingInset: nodeListWidth,
                        currentOffsetY: scrollModel.rawOffset.y,
                        viewport: proxy.size,
                        contentSize: layout.size,
                        canvasID: "netlas-gantt-canvas",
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
                        zoomBy(baseScale / max(pxPerDay, 0.1), viewport: proxy.size)
                    case .fitToWindow:
                        fitToWindow(viewport: proxy.size, layout: layout)
                    case .centerFocus:
                        centerOnFocus(
                            nodes: scopedNodes,
                            now: now,
                            viewport: proxy.size,
                            layout: layout,
                            scrollProxy: scrollProxy
                        )
                    }
                }
                .confirmationDialog(
                    "确认调整\(store.vocabulary.hardDeadlineLabel)？",
                    isPresented: Binding(
                        get: { pendingStatutoryReschedule != nil },
                        set: { presented in
                            if !presented { pendingStatutoryReschedule = nil }
                        }
                    ),
                    titleVisibility: .visible,
                    presenting: pendingStatutoryReschedule
                ) { pending in
                    Button("确认改期", role: .destructive) {
                        store.rescheduleNode(
                            pending.nodeID,
                            start: pending.newStart,
                            end: pending.newEnd
                        )
                        pendingStatutoryReschedule = nil
                    }
                    Button("取消", role: .cancel) {
                        pendingStatutoryReschedule = nil
                    }
                } message: { pending in
                    Text(statutoryRescheduleMessage(pending))
                }
            }
        }
    }

    // MARK: - 缩放（锚点补偿，x = headerWidth + 天数 × 刻度）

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

    private func fitToWindow(viewport: CGSize, layout: GanttLayout.Result) {
        pendingAnchor = nil
        let timeline = layout.rawTimelineWidth
        guard timeline > 1 else { return }
        let target = pxPerDay * max(48, viewport.width - nodeListWidth - effectiveInspectorInset - 48) / timeline
        pxPerDay = TimelineCanvasControl.clamp(target, in: scaleRange)
    }

    /// 首次打开：短跨度完整铺满窗口；长跨度锚定今天或最密集/最接近今天的一组节点。
    private func applyInitialViewport(
        nodes: [Node],
        now: Date,
        viewport: CGSize,
        layout: GanttLayout.Result,
        scrollProxy: ScrollViewProxy
    ) {
        let spanDays = layout.rawTimelineWidth / max(pxPerDay, 1)
        if spanDays <= 150 {
            fitToWindow(viewport: viewport, layout: layout)
            scrollToTimelineAnchor(UnitPoint(x: 0, y: 0), scrollProxy: scrollProxy)
            return
        }

        let anchor = TimelineViewportMath.initialAnchorDate(nodes: nodes, now: now)
        scrollTimeline(
            to: anchor,
            alignment: 0.45,
            viewport: viewport,
            layout: layout,
            scrollProxy: scrollProxy,
            verticalAnchor: 0
        )
    }

    /// 单案/案件集切换后重新对准该范围的内容，不打断普通筛选与普通滚动。
    private func recenterForScopeChange(
        nodes: [Node],
        now: Date,
        viewport: CGSize,
        layout: GanttLayout.Result,
        scrollProxy: ScrollViewProxy
    ) {
        guard !nodes.isEmpty else { return }
        let anchor = TimelineViewportMath.initialAnchorDate(nodes: nodes, now: now)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            scrollTimeline(
                to: anchor,
                alignment: 0.45,
                viewport: viewport,
                layout: layout,
                scrollProxy: scrollProxy,
                verticalAnchor: 0
            )
        }
    }

    /// 快速回到当前焦点：选中节点优先，否则回到时间最近、密度次之的锚点。
    private func centerOnFocus(
        nodes: [Node],
        now: Date,
        viewport: CGSize,
        layout: GanttLayout.Result,
        scrollProxy: ScrollViewProxy
    ) {
        if let selectedID = store.selectedNodeID,
           let row = layout.groups.flatMap(\.rows).first(where: { $0.node.id == selectedID }) {
            let maxOffsetY = max(0, layout.size.height - viewport.height)
            let desiredY = row.y - viewport.height / 2
            let fractionY = maxOffsetY > 0 ? min(1, max(0, desiredY / maxOffsetY)) : 0
            scrollTimeline(
                to: row.node.start,
                alignment: 0.5,
                viewport: viewport,
                layout: layout,
                scrollProxy: scrollProxy,
                verticalAnchor: fractionY
            )
            return
        }

        let anchor = TimelineViewportMath.initialAnchorDate(nodes: nodes, now: now)
        scrollTimeline(
            to: anchor,
            alignment: 0.45,
            viewport: viewport,
            layout: layout,
            scrollProxy: scrollProxy,
            verticalAnchor: 0
        )
    }

    /// 将指定日期滚动到视口的 `alignment` 位置（0 = 左缘，1 = 右缘）。
    private func scrollTimeline(
        to date: Date,
        alignment: CGFloat,
        viewport: CGSize,
        layout: GanttLayout.Result,
        scrollProxy: ScrollViewProxy,
        verticalAnchor: CGFloat
    ) {
        let calendar = Calendar.current
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: layout.origin),
            to: calendar.startOfDay(for: date)
        ).day ?? 0
        let targetX = nodeListWidth + CGFloat(days) * pxPerDay
        let canvasWidth = max(layout.size.width, viewport.width)
        let maxOffsetX = max(0, canvasWidth - viewport.width)
        let desiredOffsetX = min(
            maxOffsetX,
            max(0, targetX - viewport.width * alignment)
        )
        let fractionX = maxOffsetX > 0 ? desiredOffsetX / maxOffsetX : 0
        scrollToTimelineAnchor(
            UnitPoint(x: fractionX, y: verticalAnchor),
            scrollProxy: scrollProxy
        )
    }

    /// 让最早的隐藏节点落在行头右侧约 72pt 处，而不是只滚到内容最左缘。
    private func earlierRevealAlignment(viewport: CGSize) -> CGFloat {
        min(0.82, max(0.40, (nodeListWidth + 72) / max(viewport.width, 1)))
    }

    /// 让最晚的隐藏节点落在可见时间轴右缘内侧约 72pt 处（避让已打开的 Inspector）。
    private func laterRevealAlignment(viewport: CGSize) -> CGFloat {
        let usableRight = max(nodeListWidth + 72, viewport.width - effectiveInspectorInset - 72)
        return min(0.95, max(0.40, usableRight / max(viewport.width, 1)))
    }

    /// 单步向前：让紧邻左侧的上一阶段落在可见时间轴约 75% 处，从右向左自然展开历史阶段。
    private func stepEarlierAlignment(viewport: CGSize) -> CGFloat {
        let timelineVisibleWidth = max(1, viewport.width - nodeListWidth - effectiveInspectorInset)
        let targetViewX = nodeListWidth + timelineVisibleWidth * 0.75
        return min(0.92, max(0.20, targetViewX / max(viewport.width, 1)))
    }

    /// 单步向后：让紧邻右侧的下一阶段落在可见时间轴约 25% 处，从左向右自然展开后续阶段。
    private func stepLaterAlignment(viewport: CGSize) -> CGFloat {
        let timelineVisibleWidth = max(1, viewport.width - nodeListWidth - effectiveInspectorInset)
        let targetViewX = nodeListWidth + timelineVisibleWidth * 0.25
        return min(0.85, max(0.10, targetViewX / max(viewport.width, 1)))
    }

    private func currentVerticalAnchor(
        viewport: CGSize,
        layout: GanttLayout.Result
    ) -> CGFloat {
        let maxOffsetY = max(0, layout.size.height - viewport.height)
        guard maxOffsetY > 0 else { return 0 }
        return min(1, max(0, scrollModel.offsetY / maxOffsetY))
    }

    private func scrollToTimelineAnchor(_ anchor: UnitPoint, scrollProxy: ScrollViewProxy) {
        TimelineCanvasControl.scrollInstant(canvasID: "netlas-gantt-canvas", anchor: anchor, proxy: scrollProxy)
    }

    // MARK: - 分组头

    private var collapsedProjectsHash: Int {
        var hasher = Hasher()
        for id in collapsedProjectIDs.sorted(by: uuidLessThan) {
            hasher.combine(id)
        }
        return hasher.finalize()
    }

    private func toggleProjectCollapse(
        _ projectID: UUID,
        scopedProjects: [Project],
        layoutGroups: [GanttLayout.GroupRows]
    ) {
        if NSEvent.modifierFlags.contains(.option) {
            let activeGroupIDs = Set(layoutGroups.map(\.project.id))
            let allScopedIDs = Set(scopedProjects.map(\.id))
            if !activeGroupIDs.isEmpty && activeGroupIDs.isSubset(of: collapsedProjectIDs) {
                collapsedProjectIDs.removeAll()
            } else {
                collapsedProjectIDs.formUnion(allScopedIDs)
            }
        } else if collapsedProjectIDs.contains(projectID) {
            collapsedProjectIDs.remove(projectID)
        } else {
            collapsedProjectIDs.insert(projectID)
        }
    }

    private func groupHeader(
        _ group: GanttLayout.GroupRows,
        scopedProjects: [Project],
        layoutGroups: [GanttLayout.GroupRows]
    ) -> some View {
        let projectID = group.project.id
        return GanttGroupHeaderView(
            project: group.project,
            rowCount: group.totalNodeCount,
            overdueCount: group.overdueNodeCount,
            isCollapsed: group.isCollapsed,
            onToggleCollapse: {
                toggleProjectCollapse(projectID, scopedProjects: scopedProjects, layoutGroups: layoutGroups)
            },
            onCollapseAll: {
                collapsedProjectIDs.formUnion(scopedProjects.map(\.id))
            },
            onExpandAll: {
                collapsedProjectIDs.removeAll()
            },
            onFocus: {
                store.focusSingleCase(projectID)
            },
            onOpenDossier: {
                store.openCaseDossier(projectID)
            },
            onNewNode: {
                _ = store.requestNewNode(projectID: projectID)
            },
            onEdit: {
                store.editingProjectID = projectID
            }
        )
        .frame(width: nodeListWidth, height: GanttLayout.groupHeaderHeight, alignment: .leading)
        .offset(y: group.headerY)
        .zIndex(2)
    }

    // MARK: - 行头（节点名 + 法定死线 + 清单进度 + 逾期微标，横向滚动时固定）

    private func rowHeader(_ row: GanttLayout.RowEntry, related: Set<UUID>?, now: Date) -> some View {
        let node = row.node
        let isSelected = store.selectedNodeID == node.id
        let isDimmed = related.map { !$0.contains(node.id) } ?? false
        let isOverdue = node.isOverdue(relativeTo: now)
        let isStatutoryActive = node.deadlineKind == .statutory && !node.status.isTerminal
        let isSkipped = node.status == .skipped
        let progress = node.checklistProgress

        return Button {
            store.selectedNodeID = node.id
        } label: {
            HStack(spacing: 5) {
                Image(systemName: node.status.systemImage)
                    .foregroundStyle(isOverdue ? NetlasTheme.Semantic.overdue.foreground : node.status.netlasTone.foreground)
                    .font(.system(size: 11, weight: .semibold))
                Image(systemName: node.parentID != nil
                    ? (node.isBranch ? "arrow.triangle.branch" : "arrow.turn.down.right")
                    : node.kind.systemImage)
                    .foregroundStyle(NetlasTheme.Text.secondary)
                    .font(.system(size: 10))
                if isStatutoryActive {
                    Image(systemName: "exclamationmark.shield.fill")
                        .foregroundStyle(isOverdue ? NetlasTheme.Semantic.overdue.foreground : NetlasTheme.Semantic.warning.foreground)
                        .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                }
                Text(node.title)
                    .font(isSelected ? NetlasTheme.TypeScale.bodySmallSemibold : NetlasTheme.TypeScale.bodySmall)
                    .foregroundStyle(isSkipped ? NetlasTheme.Text.secondary : NetlasTheme.Text.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if progress.total > 0 {
                    Text("\(progress.done)/\(progress.total)")
                        .font(.system(size: 10, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(progress.done == progress.total ? NetlasTheme.Semantic.success.foreground : NetlasTheme.Text.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                }
                if isOverdue {
                    let days = -node.daysUntilDeadline(relativeTo: now)
                    NetlasPill(
                        text: days > 0 ? "逾期\(days)天" : "已过时",
                        style: .solidTone(NetlasTheme.Semantic.overdue),
                        size: .compact,
                        numeric: true
                    )
                }
            }
            .opacity(isDimmed ? 0.42 : (isSkipped ? 0.82 : 1))
            .padding(.leading, 20 + row.indent)
            .padding(.trailing, 8)
            .frame(width: nodeListWidth, height: GanttLayout.rowHeight, alignment: .leading)
            .background {
                ZStack {
                    NetlasTheme.Surface.headerBar
                    if isSelected {
                        Color.accentColor.opacity(0.16)
                    }
                }
            }
            .overlay(alignment: .trailing) {
                Rectangle()
                    .fill(NetlasTheme.Stroke.subtle)
                    .frame(width: 1)
            }
        }
        .buttonStyle(.plain)
        .contextMenu { NodeContextMenu(store: store, node: node) }
        .offset(y: row.y - GanttLayout.rowHeight / 2)
        .zIndex(2)
        .help(node.tooltipText(now: now))
    }

    // MARK: - 条形 / 里程碑

    private func rowBar(_ row: GanttLayout.RowEntry, related: Set<UUID>?, now: Date) -> some View {
        let node = row.node
        let isSelected = store.selectedNodeID == node.id
        let isDimmed = related.map { !$0.contains(node.id) } ?? false
        let isOverdue = node.isOverdue(relativeTo: now)
        let isStatutoryActive = node.deadlineKind == .statutory && !node.status.isTerminal
        let isSolidBar = node.status == .done || node.status == .inProgress || node.status == .blocked
        let drag = activeDrag?.nodeID == node.id ? activeDrag : nil
        let delta = drag?.deltaDays ?? 0
        let isResizing = drag?.mode == .resizeEnd
        let previewWidth = isResizing
            ? max(max(10, pxPerDay), row.barRect.width + CGFloat(delta) * pxPerDay)
            : row.barRect.width
        let moveOffset: CGFloat = drag?.mode == .move ? CGFloat(delta) * pxPerDay : 0

        return Group {
            if let center = row.milestoneCenter {
                let milestoneColor = isOverdue
                    ? NetlasTheme.Semantic.overdue.solidBackground
                    : node.status.netlasTone.foreground
                let isHollow = !isOverdue && (node.status == .notStarted || node.status == .skipped)
                ZStack(alignment: .top) {
                    ZStack {
                        DiamondShape()
                            .stroke(NetlasTheme.Surface.surface, lineWidth: 2)
                            .frame(width: 18, height: 18)
                        if isHollow {
                            DiamondShape()
                                .fill(NetlasTheme.Surface.surface)
                                .frame(width: 18, height: 18)
                            DiamondShape()
                                .stroke(milestoneColor, lineWidth: 1.5)
                                .frame(width: 16.5, height: 16.5)
                        } else {
                            DiamondShape()
                                .fill(milestoneColor)
                                .frame(width: 18, height: 18)
                        }
                        if isStatutoryActive {
                            Image(systemName: "exclamationmark.shield.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(isOverdue ? NetlasTheme.Semantic.overdue.foreground : NetlasTheme.Semantic.warning.foreground)
                                .background(Circle().fill(NetlasTheme.Surface.surfaceRaised).padding(-1))
                                .offset(x: 9, y: -8)
                        }
                        if isSelected {
                            RoundedRectangle(cornerRadius: 5)
                                .strokeBorder(Color.accentColor, lineWidth: 2)
                                .frame(width: 26, height: 26)
                        }
                    }
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
                    .highPriorityGesture(barDragGesture(node: node, mode: .move))
                }
                .overlay(alignment: .top) {
                    if let drag, drag.deltaDays != 0 {
                        previewPill(node: node, drag: drag)
                            .fixedSize()
                            .offset(y: -24)
                            .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .center) {
                    if let drag, drag.deltaDays != 0 {
                        originalSlotGhost(width: 22, height: 22, cornerRadius: 5)
                            .offset(x: -moveOffset)
                    }
                }
                .offset(x: moveOffset)
                .position(x: nodeListWidth + center.x, y: center.y)
            } else {
                ZStack(alignment: .trailing) {
                    ZStack {
                        barShape(
                            node: node,
                            width: previewWidth,
                            isOverdue: isOverdue,
                            isStatutoryActive: isStatutoryActive
                        )
                        .frame(width: previewWidth, height: row.barRect.height)
                        if isSelected {
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(Color.accentColor, lineWidth: 2)
                                .frame(width: previewWidth + 4, height: row.barRect.height + 4)
                        }
                    }
                    .frame(width: previewWidth + 4, height: row.barRect.height + 4)
                    .contentShape(Rectangle())
                    .highPriorityGesture(barDragGesture(node: node, mode: .move))

                    if row.barRect.width >= 20 {
                        GanttResizeHandle(isSolidBar: isSolidBar)
                            .frame(width: 8, height: row.barRect.height)
                            .contentShape(Rectangle())
                            .highPriorityGesture(barDragGesture(node: node, mode: .resizeEnd))
                            .help("拖动右缘调整截止日期")
                    }
                }
                .overlay(alignment: .top) {
                    if let drag, drag.deltaDays != 0 {
                        previewPill(node: node, drag: drag)
                            .fixedSize()
                            .offset(y: -24)
                            .allowsHitTesting(false)
                    }
                }
                .frame(width: previewWidth + 4, height: row.barRect.height + 4)
                .overlay(alignment: .topLeading) {
                    if let drag, drag.deltaDays != 0 {
                        originalSlotGhost(
                            width: row.barRect.width,
                            height: row.barRect.height,
                            cornerRadius: 6
                        )
                        .offset(x: 2 - moveOffset, y: 2)
                    }
                }
                .position(
                    x: nodeListWidth + row.barRect.minX + previewWidth / 2 + moveOffset,
                    y: row.y
                )
            }
        }
        .opacity(isDimmed ? 0.36 : 1)
        .zIndex(drag == nil ? 0 : 5)
        .onTapGesture { store.selectedNodeID = node.id }
        .onTapGesture(count: 2) { store.selectedNodeID = node.id }
        .contextMenu { NodeContextMenu(store: store, node: node) }
        .help(node.tooltipText(now: now))
    }

    private func barDragGesture(node: Node, mode: GanttLayout.DragMode) -> some Gesture {
        DragGesture(minimumDistance: mode == .move ? 5 : 4)
            .onChanged { value in
                let delta = NodeScheduleMath.dayDelta(
                    translationX: value.translation.width,
                    pxPerDay: pxPerDay
                )
                let next = ActiveBarDrag(nodeID: node.id, mode: mode, deltaDays: delta)
                if activeDrag != next {
                    activeDrag = next
                }
            }
            .onEnded { value in
                let delta = NodeScheduleMath.dayDelta(
                    translationX: value.translation.width,
                    pxPerDay: pxPerDay
                )
                activeDrag = nil
                commitDrag(node: node, mode: mode, deltaDays: delta)
            }
    }

    private func commitDrag(node: Node, mode: GanttLayout.DragMode, deltaDays: Int) {
        guard deltaDays != 0 else { return }
        let shifted = NodeScheduleMath.shiftedDates(
            for: node,
            mode: mode,
            deltaDays: deltaDays
        )
        guard shifted.start != node.start || shifted.end != node.end else { return }

        if node.deadlineKind == .statutory && !node.status.isTerminal {
            pendingStatutoryReschedule = PendingStatutoryReschedule(
                nodeID: node.id,
                title: node.title,
                oldRange: DateFormats.nodeRange(node),
                newStart: shifted.start,
                newEnd: shifted.end,
                deltaDays: deltaDays
            )
        } else {
            store.rescheduleNode(node.id, start: shifted.start, end: shifted.end)
        }
    }

    private func originalSlotGhost(width: CGFloat, height: CGFloat, cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return shape
            .fill(Color.accentColor.opacity(0.05))
            .overlay {
                shape.strokeBorder(
                    Color.accentColor.opacity(0.45),
                    style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                )
            }
            .frame(width: max(width, 10), height: max(height, 8))
            .allowsHitTesting(false)
    }

    private func previewPill(node: Node, drag: ActiveBarDrag) -> some View {
        let shifted = NodeScheduleMath.shiftedDates(
            for: node,
            mode: drag.mode,
            deltaDays: drag.deltaDays
        )
        let dateText: String
        if drag.mode == .resizeEnd {
            dateText = DateFormats.weekday.string(from: shifted.end)
        } else if node.isMilestone {
            dateText = DateFormats.weekday.string(from: shifted.start)
        } else {
            let startText = DateFormats.weekday.string(from: shifted.start)
            let endText = DateFormats.weekday.string(from: shifted.end)
            dateText = startText == endText ? startText : "\(startText) – \(endText)"
        }
        let calendar = Calendar.current
        let hitsWeekend = calendar.isDateInWeekend(shifted.start)
            || calendar.isDateInWeekend(shifted.end)
        return HStack(spacing: 4) {
            Text("\(dateText) (\(signedDaysLabel(drag.deltaDays)))")
                .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                .foregroundStyle(.primary)
            if hitsWeekend {
                Text("周末")
                    .font(NetlasTheme.TypeScale.captionCompact)
                    .foregroundStyle(NetlasTheme.Semantic.warning.foreground)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(NetlasTheme.Semantic.warning.background, in: Capsule())
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.14), radius: 4, y: 2)
    }

    private func signedDaysLabel(_ days: Int) -> String {
        days >= 0 ? "+\(days)天" : "\(days)天"
    }

    private func statutoryRescheduleMessage(_ pending: PendingStatutoryReschedule) -> String {
        let newRange = DateFormats.range(pending.newStart, pending.newEnd)
        let delta = signedDaysLabel(pending.deltaDays)
        return "「\(pending.title)」原定 \(pending.oldRange)，将调整为 \(newRange)（\(delta)）。"
    }

    /// 6 种状态语义条形 + 逾期绯红描边 + 法定死线右侧盾牌徽标。
    private func barShape(
        node: Node,
        width: CGFloat,
        isOverdue: Bool,
        isStatutoryActive: Bool
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: 5)
        let tone = node.status.netlasTone
        let spec: (
            baseFill: Color,
            tintFill: Color,
            strokeColor: Color,
            strokeWidth: CGFloat,
            dash: [CGFloat],
            icon: String,
            iconColor: Color
        ) = switch node.status {
        case .done:
            (tone.solidBackground, .clear, .clear, 0, [], "checkmark", .white)
        case .inProgress:
            (tone.solidBackground, .clear, .clear, 0, [], "clock.fill", .white)
        case .blocked:
            (tone.solidBackground, .clear, .clear, 0, [], "exclamationmark", .white)
        case .waiting:
            (NetlasTheme.Surface.surface, tone.background, tone.border, 1.2, [], "hourglass", tone.foreground)
        case .notStarted:
            (NetlasTheme.Surface.surface, NetlasTheme.Control.fill, NetlasTheme.Stroke.standard, 1, [], "circle", NetlasTheme.Text.secondary)
        case .skipped:
            (NetlasTheme.Surface.surfaceSubtle, .clear, NetlasTheme.Stroke.standard, 1.2, [3, 3], "slash.circle", NetlasTheme.Text.tertiary)
        }

        return ZStack {
            shape.fill(spec.baseFill)
            if spec.tintFill != .clear {
                shape.fill(spec.tintFill)
            }
        }
        .overlay {
            if spec.strokeWidth > 0 {
                shape.strokeBorder(
                    spec.strokeColor,
                    style: StrokeStyle(lineWidth: spec.strokeWidth, dash: spec.dash)
                )
            }
        }
        .overlay(alignment: .leading) {
            if width >= 26 {
                Image(systemName: spec.icon)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(spec.iconColor)
                    .padding(.leading, 5)
            }
        }
        .overlay {
            if isOverdue {
                if node.status == .blocked {
                    RoundedRectangle(cornerRadius: 3.2)
                        .strokeBorder(NetlasTheme.Surface.surface, lineWidth: 1)
                        .padding(1.8)
                }
                shape
                    .strokeBorder(NetlasTheme.Semantic.overdue.foreground, lineWidth: 1.8)
            }
        }
        .overlay(alignment: .trailing) {
            if isStatutoryActive && width >= 18 {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(isOverdue ? NetlasTheme.Semantic.overdue.foreground : NetlasTheme.Semantic.warning.foreground)
                    .padding(2)
                    .background(NetlasTheme.Surface.surfaceRaised, in: Circle())
                    .padding(.trailing, 3)
            }
        }
    }
}

/// 条形右缘 8pt 调长手柄：悬停切换左右箭头光标，按压拖动由父视图接入 `resizeEnd`。
private struct GanttResizeHandle: View {
    let isSolidBar: Bool
    @State private var isHovering = false

    var body: some View {
        ZStack(alignment: .trailing) {
            Color.clear
            RoundedRectangle(cornerRadius: 1.5)
                .fill(
                    isSolidBar
                        ? Color.white.opacity(isHovering ? 0.95 : 0.72)
                        : NetlasTheme.Text.secondary.opacity(isHovering ? 0.95 : 0.70)
                )
                .frame(width: 2.5, height: 11)
                .padding(.trailing, 2)
                .shadow(color: isSolidBar ? .black.opacity(0.2) : .clear, radius: 1, y: 0.5)
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            guard isHovering != hovering else { return }
            isHovering = hovering
            if hovering {
                NSCursor.resizeLeftRight.push()
            } else {
                NSCursor.pop()
            }
        }
        .onDisappear {
            if isHovering {
                isHovering = false
                NSCursor.pop()
            }
        }
    }
}

/// 甘特分组头：高辨识度案件色带（左侧 3.5pt 竖向色条 + 折叠箭头 + 公文包图标 + 粗体案名 + 案号 + 计数/逾期/悬停快捷操作）。
private struct GanttGroupHeaderView: View {
    let project: Project
    let rowCount: Int
    let overdueCount: Int
    let isCollapsed: Bool
    let onToggleCollapse: () -> Void
    let onCollapseAll: () -> Void
    let onExpandAll: () -> Void
    let onFocus: () -> Void
    let onOpenDossier: () -> Void
    let onNewNode: () -> Void
    let onEdit: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(NetlasTheme.Text.secondary)
                .frame(width: 12, height: 14)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Image(systemName: "briefcase.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(project.displayColor)
                    Text(project.name)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(project.isArchived ? NetlasTheme.Text.secondary : NetlasTheme.Text.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                if let caseNumber = project.effectiveCaseNumber, !caseNumber.isEmpty {
                    Text(caseNumber)
                        .font(NetlasTheme.TypeScale.captionCompactRegular)
                        .monospacedDigit()
                        .foregroundStyle(NetlasTheme.Text.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: 4)

            if isHovering {
                HStack(spacing: 2) {
                    Button(action: onNewNode) {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(NetlasTheme.Text.secondary)
                    }
                    .buttonStyle(NetlasInteractiveButtonStyle(
                        role: .ghost,
                        shape: .circle,
                        horizontalPadding: 4,
                        verticalPadding: 4
                    ))
                    .help("在此案件下新建节点")

                    Button(action: onFocus) {
                        Image(systemName: "scope")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(NetlasTheme.Text.secondary)
                    }
                    .buttonStyle(NetlasInteractiveButtonStyle(
                        role: .ghost,
                        shape: .circle,
                        horizontalPadding: 4,
                        verticalPadding: 4
                    ))
                    .help("聚焦此案")

                    Button(action: onEdit) {
                        Image(systemName: "pencil")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(NetlasTheme.Text.secondary)
                    }
                    .buttonStyle(NetlasInteractiveButtonStyle(
                        role: .ghost,
                        shape: .circle,
                        horizontalPadding: 4,
                        verticalPadding: 4
                    ))
                    .help("编辑案件信息")
                }
            }

            Text("\(rowCount)")
                .font(NetlasTheme.TypeScale.captionCompact)
                .monospacedDigit()
                .foregroundStyle(NetlasTheme.Text.secondary)
                .fixedSize(horizontal: true, vertical: false)

            if overdueCount > 0 {
                NetlasPill(
                    text: "逾期 \(overdueCount)",
                    style: .solidTone(NetlasTheme.Semantic.overdue),
                    size: .compact,
                    numeric: true
                )
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background {
            ZStack {
                NetlasTheme.Surface.headerBar
                project.displayColor.opacity(colorScheme == .dark ? 0.14 : 0.09)
            }
        }
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(project.displayColor)
                .frame(width: 3.5)
        }
        .overlay(alignment: .top) {
            Rectangle()
                .fill(NetlasTheme.Stroke.subtle)
                .frame(height: 1)
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(NetlasTheme.Stroke.subtle)
                .frame(height: 1)
        }
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(NetlasTheme.Stroke.subtle)
                .frame(width: 1)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onToggleCollapse)
        .onHover { isHovering = $0 }
        .contextMenu {
            Button(action: onToggleCollapse) {
                Label(isCollapsed ? "展开此案" : "折叠此案", systemImage: isCollapsed ? "chevron.down" : "chevron.right")
            }
            Button(action: onCollapseAll) {
                Label("全部折叠（⌥单击）", systemImage: "rectangle.compress.vertical")
            }
            Button(action: onExpandAll) {
                Label("全部展开", systemImage: "rectangle.expand.vertical")
            }
            Divider()
            Button(action: onFocus) {
                Label("聚焦此案", systemImage: "scope")
            }
            Button(action: onOpenDossier) {
                Label("查看卷宗概览", systemImage: "doc.text.magnifyingglass")
            }
            Button(action: onNewNode) {
                Label("新建节点…", systemImage: "plus")
            }
            Button(action: onEdit) {
                Label("编辑案件信息…", systemImage: "pencil")
            }
        }
    }
}

/// 折叠案件行在时间轴区域呈现的汇总进度条 + 法定死线菱形标记。
private struct GanttCollapsedRollUpBar: View {
    let group: GanttLayout.GroupRows
    let headerWidth: CGFloat
    let onExpand: () -> Void
    let onFocus: () -> Void

    private var rollUpTooltip: String {
        var lines = ["\(group.project.name)：共 \(group.totalNodeCount) 个节点 · 已完成 \(group.doneNodeCount)/\(group.totalNodeCount)"]
        if group.overdueNodeCount > 0 {
            lines.append("已逾期 \(group.overdueNodeCount) 个")
        }
        if !group.statutoryMarkers.isEmpty {
            let markersSummary = group.statutoryMarkers
                .map { "\($0.title)（\($0.isOverdue ? "已逾期" : "待完成")）" }
                .joined(separator: "、")
            lines.append("法定死线：\(markersSummary)")
        }
        lines.append("单击展开案件 · ⌘单击聚焦此案")
        return lines.joined(separator: "\n")
    }

    var body: some View {
        if let rect = group.rollUpRect {
            let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
            let ratio: CGFloat = group.totalNodeCount > 0
                ? min(1, max(0, CGFloat(group.doneNodeCount) / CGFloat(group.totalNodeCount)))
                : 0

            ZStack(alignment: .leading) {
                shape
                    .fill(NetlasTheme.Surface.surface)
                shape
                    .fill(group.project.displayColor.opacity(0.18))

                if ratio > 0 {
                    Rectangle()
                        .fill(group.project.displayColor.opacity(0.42))
                        .frame(width: rect.width * ratio, height: rect.height)
                        .clipShape(shape)
                }

                if rect.width >= 56 {
                    Text("\(group.doneNodeCount)/\(group.totalNodeCount)")
                        .font(NetlasTheme.TypeScale.captionCompact)
                        .monospacedDigit()
                        .foregroundStyle(NetlasTheme.Text.primary)
                        .padding(.horizontal, 6)
                }

                shape
                    .strokeBorder(group.project.displayColor.opacity(0.55), lineWidth: 1)
            }
            .frame(width: rect.width, height: rect.height)
            .overlay(alignment: .topLeading) {
                ForEach(group.statutoryMarkers, id: \.nodeID) { marker in
                    let markerColor = marker.isOverdue
                        ? NetlasTheme.Semantic.overdue.foreground
                        : NetlasTheme.Semantic.warning.foreground
                    let localX = min(max(0, marker.x - rect.minX), rect.width)
                    Rectangle()
                        .fill(markerColor)
                        .overlay {
                            Rectangle()
                                .stroke(NetlasTheme.Surface.surface, lineWidth: 1.5)
                        }
                        .frame(width: 9, height: 9)
                        .rotationEffect(.degrees(45))
                        .help("\(marker.title)（\(marker.isOverdue ? "已逾期法定死线" : "法定死线")）")
                        .offset(x: localX - 4.5, y: (rect.height - 9) / 2)
                }
            }
            .contentShape(shape)
            .onTapGesture {
                if NSEvent.modifierFlags.contains(.command) {
                    onFocus()
                } else {
                    onExpand()
                }
            }
            .help(rollUpTooltip)
            .position(x: headerWidth + rect.midX, y: rect.midY)
        }
    }
}

/// 滚动时固定于左上角的角落格：承载「案件与节点」标题与一键收起按钮，避免左下角与图例碰撞。
private struct GanttStickyCornerHeader: View {
    let headerWidth: CGFloat
    let onCollapse: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 6) {
            Text("案件与节点")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer(minLength: 4)

            Button(action: onCollapse) {
                Image(systemName: "sidebar.leading")
                    .font(NetlasTheme.TypeScale.bodySmallMedium)
                    .foregroundStyle(isHovered ? .primary : .secondary)
                    .frame(width: 22, height: 22)
                    .background(
                        isHovered ? NetlasTheme.Control.hover : Color.clear,
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
            .help("收起左侧节点列表，让时间轴占满宽度")
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .frame(width: headerWidth, height: GanttLayout.weekHeaderHeight)
        .background(NetlasTheme.Surface.headerBar)
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(NetlasTheme.Stroke.subtle)
                .frame(width: 1)
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(NetlasTheme.Stroke.subtle)
                .frame(height: 1)
        }
        .zIndex(4)
    }
}

/// 横向滚动后的固定 Chrome：周头始终贴顶，节点列表始终贴左。
/// 正文条形与分组仍随内容滚动，只有此固定层读取横向偏移。
private struct GanttFixedChrome<Content: View>: View {
    let layout: GanttLayout.Result
    let scrollModel: TimelineScrollModel
    let viewport: CGSize
    let pxPerDay: CGFloat
    let headerWidth: CGFloat
    let onCollapseNodeList: () -> Void
    let content: Content

    init(
        layout: GanttLayout.Result,
        scrollModel: TimelineScrollModel,
        viewport: CGSize,
        pxPerDay: CGFloat,
        headerWidth: CGFloat,
        onCollapseNodeList: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.layout = layout
        self.scrollModel = scrollModel
        self.viewport = viewport
        self.pxPerDay = pxPerDay
        self.headerWidth = headerWidth
        self.onCollapseNodeList = onCollapseNodeList
        self.content = content()
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            TimelineViewportHeader(
                layout: layout,
                pxPerDay: pxPerDay,
                headerWidth: headerWidth,
                offsetX: scrollModel.offsetX,
                viewportWidth: viewport.width
            )

            if headerWidth > 0 {
                ZStack(alignment: .topLeading) {
                    NetlasTheme.Surface.headerBar
                        .frame(width: headerWidth, height: viewport.height)
                    content
                }
                .frame(width: headerWidth, height: viewport.height, alignment: .topLeading)
                .clipped()
                .overlay(alignment: .trailing) {
                    Rectangle()
                        .fill(NetlasTheme.Stroke.subtle)
                        .frame(width: 1)
                }
            }

            if headerWidth > 0 {
                GanttStickyCornerHeader(
                    headerWidth: headerWidth,
                    onCollapse: onCollapseNodeList
                )
            }
        }
    }
}

/// 纵向桶虚拟化行头层：>60 行时只挂载视口附近的分组头与行头，
/// 保持具体泛型视图类型（无 AnyView 擦除），保留 SwiftUI 结构化 diff。
private struct GanttVisibleRowHeaders<GroupContent: View, RowContent: View>: View {
    let layout: GanttLayout.Result
    let scrollModel: TimelineScrollModel
    let viewportHeight: CGFloat
    let activeDragNodeID: UUID?
    @ViewBuilder let groupContent: (GanttLayout.GroupRows) -> GroupContent
    @ViewBuilder let rowContent: (GanttLayout.RowEntry) -> RowContent

    var body: some View {
        let virtualize = layout.totalRowCount > 60
        let range = scrollModel.verticalRange(virtualize: virtualize, viewportHeight: viewportHeight)
        let minY = range.minY
        let maxY = range.maxY

        ForEach(layout.groups, id: \.project.id) { group in
            if !virtualize || (group.headerY <= maxY && group.headerY + group.height >= minY) {
                groupContent(group)
                ForEach(group.rows, id: \.node.id) { row in
                    if !virtualize
                        || (row.y - GanttLayout.rowHeight <= maxY
                            && row.y + GanttLayout.rowHeight >= minY)
                        || row.node.id == activeDragNodeID {
                        rowContent(row)
                    }
                }
            }
        }
        // 纵向补偿在本层内部求值：GanttView.body 不再读取连续 offsetY。
        .offset(y: -scrollModel.offsetY)
    }
}

/// 纵向桶虚拟化条形层：>60 行时只挂载视口附近的条形与分组底部分隔线，
/// 保持具体泛型视图类型（无 AnyView 擦除），拖拽中的节点始终保留。
private struct GanttVisibleBars<RowContent: View, RollUpContent: View>: View {
    let layout: GanttLayout.Result
    let scrollModel: TimelineScrollModel
    let viewportHeight: CGFloat
    let activeDragNodeID: UUID?
    let canvasWidth: CGFloat
    @ViewBuilder let rowContent: (GanttLayout.RowEntry) -> RowContent
    @ViewBuilder let rollUpContent: (GanttLayout.GroupRows) -> RollUpContent

    var body: some View {
        let virtualize = layout.totalRowCount > 60
        let range = scrollModel.verticalRange(virtualize: virtualize, viewportHeight: viewportHeight)
        let minY = range.minY
        let maxY = range.maxY

        ForEach(layout.groups, id: \.project.id) { group in
            if !virtualize || (group.headerY <= maxY && group.headerY + group.height >= minY) {
                if group.isCollapsed {
                    rollUpContent(group)
                } else {
                    ForEach(group.rows, id: \.node.id) { row in
                        if !virtualize
                            || (row.y - GanttLayout.rowHeight <= maxY
                                && row.y + GanttLayout.rowHeight >= minY)
                            || row.node.id == activeDragNodeID {
                            rowContent(row)
                        }
                    }
                }
                Rectangle()
                    .fill(NetlasTheme.Stroke.subtle)
                    .frame(width: canvasWidth, height: 1)
                    .offset(x: 0, y: group.headerY + group.height - 1)
            }
        }
    }
}

/// 视口尺寸背景 Canvas：只在本层读取滚动偏移，滚动时正文与 200 根条形不重建。
/// 画布始终不超过窗口尺寸，避免 14,414 × 9,718 pt 文档触发 Metal 2D 纹理上限。
private struct GanttViewportBackgroundCanvas: View {
    let layout: GanttLayout.Result
    let scrollModel: TimelineScrollModel
    let viewport: CGSize
    let canvasWidth: CGFloat
    let pxPerDay: CGFloat
    let headerWidth: CGFloat
    let groupBandOpacity: Double

    var body: some View {
        let overscan: CGFloat = 240
        let effectiveWidth = max(canvasWidth, viewport.width)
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
            draw(
                &context,
                originX: originX,
                originY: originY,
                canvasW: canvasW,
                canvasH: canvasH
            )
        }
        .frame(width: canvasW, height: canvasH, alignment: .topLeading)
        .offset(x: originX, y: originY)
        .allowsHitTesting(false)
    }

    private func draw(
        _ context: inout GraphicsContext,
        originX: CGFloat,
        originY: CGFloat,
        canvasW: CGFloat,
        canvasH: CGFloat
    ) {
        let effectiveHeight = max(layout.size.height, viewport.height)
        let minX = originX - 80
        let maxX = originX + canvasW + 80
        let drawMinY = max(0, originY - 20)
        let drawMaxY = min(effectiveHeight, originY + canvasH + 20)
        guard drawMaxY > drawMinY else { return }
        let bandHeight = drawMaxY - drawMinY

        // 周末带：只填充当前视口纵向范围，避免整幅 6,000pt 填充。
        for range in layout.weekendRanges {
            let x0 = headerWidth + range.lowerBound
            let x1 = headerWidth + range.upperBound
            guard x1 >= minX, x0 <= maxX else { continue }
            let clippedX0 = max(x0, minX)
            let clippedX1 = min(x1, maxX)
            guard clippedX1 > clippedX0 else { continue }
            context.fill(
                Path(CGRect(
                    x: clippedX0,
                    y: drawMinY,
                    width: clippedX1 - clippedX0,
                    height: bandHeight
                )),
                with: .color(NetlasTheme.Surface.headerBar.opacity(0.55))
            )
        }

        // 日网格：单条批处理 Path，纵向严格钳制在视口范围。
        if pxPerDay >= 16 {
            let dayCount = max(0, Int(ceil(layout.timelineWidth / pxPerDay)))
            let firstDay = max(0, Int(floor((minX - headerWidth) / pxPerDay)))
            let lastDay = min(dayCount, Int(ceil((maxX - headerWidth) / pxPerDay)))
            if firstDay <= lastDay {
                var dayLines = Path()
                for day in firstDay...lastDay {
                    let x = headerWidth + CGFloat(day) * pxPerDay
                    guard x >= minX, x <= maxX else { continue }
                    dayLines.move(to: CGPoint(x: x, y: drawMinY))
                    dayLines.addLine(to: CGPoint(x: x, y: drawMaxY))
                }
                if !dayLines.isEmpty {
                    context.stroke(dayLines, with: .color(.secondary.opacity(0.05)), lineWidth: 1)
                }
            }
        }

        // 周网格：单条批处理 Path。
        var weekLines = Path()
        for mark in layout.weekMarks {
            let x = headerWidth + mark.x
            guard x >= minX, x <= maxX else { continue }
            weekLines.move(to: CGPoint(x: x, y: drawMinY))
            weekLines.addLine(to: CGPoint(x: x, y: drawMaxY))
        }
        if !weekLines.isEmpty {
            context.stroke(weekLines, with: .color(.secondary.opacity(0.25)), lineWidth: 1)
        }

        // 分组头色带与上下分隔线：只画视口内的部分，分隔线合并为一条 Path。
        let bandMinX = max(headerWidth, minX)
        let bandMaxX = min(canvasWidth, maxX)
        var groupDividers = Path()
        if bandMaxX > bandMinX {
            for group in layout.groups {
                guard group.headerY <= drawMaxY,
                      group.headerY + group.height >= drawMinY else { continue }
                let bandTop = max(group.headerY, drawMinY)
                let bandBottom = min(group.headerY + GanttLayout.groupHeaderHeight, drawMaxY)
                if bandBottom > bandTop {
                    context.fill(
                        Path(CGRect(
                            x: bandMinX,
                            y: bandTop,
                            width: bandMaxX - bandMinX,
                            height: bandBottom - bandTop
                        )),
                        with: .color(group.project.displayColor.opacity(groupBandOpacity))
                    )
                }
                let topY = group.headerY + 0.5
                if topY >= drawMinY, topY <= drawMaxY {
                    groupDividers.move(to: CGPoint(x: bandMinX, y: topY))
                    groupDividers.addLine(to: CGPoint(x: bandMaxX, y: topY))
                }
                let bottomY = group.headerY + GanttLayout.groupHeaderHeight - 0.5
                if bottomY >= drawMinY, bottomY <= drawMaxY {
                    groupDividers.move(to: CGPoint(x: bandMinX, y: bottomY))
                    groupDividers.addLine(to: CGPoint(x: bandMaxX, y: bottomY))
                }
            }
        }
        if !groupDividers.isEmpty {
            context.stroke(groupDividers, with: .color(.secondary.opacity(0.18)), lineWidth: 1)
        }

        if let todayX = layout.todayX {
            let x = headerWidth + todayX
            if x + pxPerDay >= minX, x <= maxX {
                context.fill(
                    Path(CGRect(x: x, y: drawMinY, width: pxPerDay, height: bandHeight)),
                    with: .color(.red.opacity(0.06))
                )
                var line = Path()
                line.move(to: CGPoint(x: x, y: drawMinY))
                line.addLine(to: CGPoint(x: x, y: drawMaxY))
                context.stroke(line, with: .color(.red), lineWidth: 1.5)
            }
        }
    }
}

/// 视口尺寸线条 Canvas：滚动只重绘本层，条卡与正文保持零重建。
private struct GanttViewportLinesCanvas: View {
    let layout: GanttLayout.Result
    let scrollModel: TimelineScrollModel
    let viewport: CGSize
    let canvasWidth: CGFloat
    let headerWidth: CGFloat
    let nodeByID: [UUID: Node]
    let related: Set<UUID>?
    let now: Date
    let projectColors: [UUID: Color]
    let edgeStyle: (NetworkLayout.Edge, [UUID: Node], Date) -> (color: Color, stroke: StrokeStyle)

    var body: some View {
        let overscan: CGFloat = 240
        let effectiveWidth = max(canvasWidth, viewport.width)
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
            context.translateBy(x: headerWidth - originX, y: -originY)
            draw(
                &context,
                originX: originX,
                originY: originY,
                canvasW: canvasW,
                canvasH: canvasH
            )
        }
        .frame(width: canvasW, height: canvasH, alignment: .topLeading)
        .offset(x: originX, y: originY)
        .allowsHitTesting(false)
    }

    private func draw(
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
            let documentBounds = edge.bounds
                .offsetBy(dx: headerWidth, dy: 0)
            guard documentBounds.intersects(visible) else { continue }
            let dimmed = !touchesSelection(edge: edge)
            let style = edgeStyle(edge, nodeByID, now)
            context.opacity = dimmed ? 0.2 : 1
            context.stroke(edge.line, with: .color(style.color), style: style.stroke)
            context.fill(edge.arrow, with: .color(style.color))
        }

        for group in layout.groups {
            for row in group.rows {
                guard let span = row.summarySpan else { continue }
                let bracketY = row.y - GanttLayout.rowHeight / 2 + 4
                let bounds = CGRect(
                    x: headerWidth + span.lowerBound,
                    y: bracketY,
                    width: max(0, span.upperBound - span.lowerBound),
                    height: 5
                )
                guard bounds.intersects(visible) else { continue }
                let dimmed = related.map { !$0.contains(row.node.id) } ?? false
                context.opacity = dimmed ? 0.15 : 1
                var bracket = Path()
                bracket.move(to: CGPoint(x: span.lowerBound, y: bracketY + 5))
                bracket.addLine(to: CGPoint(x: span.lowerBound, y: bracketY))
                bracket.addLine(to: CGPoint(x: span.upperBound, y: bracketY))
                bracket.addLine(to: CGPoint(x: span.upperBound, y: bracketY + 5))
                context.stroke(
                    bracket,
                    with: .color(.primary.opacity(0.55)),
                    style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round)
                )
            }
        }

        for link in layout.parentLinks {
            let y0 = min(link.topY, link.bottomY, link.childCenters.min() ?? link.bottomY)
            let y1 = max(link.topY, link.bottomY, link.childCenters.max() ?? link.bottomY)
            let bounds = CGRect(
                x: headerWidth + link.x,
                y: y0,
                width: 10,
                height: max(0, y1 - y0)
            )
            guard bounds.intersects(visible) else { continue }
            let dimmed = related.map { !$0.contains(link.parentID) } ?? false
            context.opacity = dimmed ? 0.15 : 1
            let color = projectColors[link.projectID] ?? .secondary
            var tree = Path()
            tree.move(to: CGPoint(x: link.x, y: link.topY))
            tree.addLine(to: CGPoint(x: link.x, y: link.bottomY))
            tree.move(to: CGPoint(x: link.x, y: link.topY))
            tree.addLine(to: CGPoint(x: link.x + 10, y: link.topY))
            for cy in link.childCenters {
                tree.move(to: CGPoint(x: link.x, y: cy))
                tree.addLine(to: CGPoint(x: link.x + 6, y: cy))
            }
            context.stroke(
                tree,
                with: .color(color),
                style: StrokeStyle(lineWidth: 1.75, lineCap: .round)
            )
        }
        context.opacity = 1
    }

    private func touchesSelection(edge: NetworkLayout.Edge) -> Bool {
        guard let related else { return true }
        return related.contains(edge.fromID) && related.contains(edge.toID)
    }
}
