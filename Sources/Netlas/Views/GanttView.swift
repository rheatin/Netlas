import AppKit
import SwiftUI
import Observation

/// 甘特滚动偏移的唯一持有者：只被固定 Chrome/虚拟化桶读取。
/// 普通条形与正文不读取它，横向滚动不会重建 200 根条形。
@MainActor
@Observable
final class GanttScrollModel {
    var offsetX: CGFloat = 0
    var offsetY: CGFloat = 0
    var verticalBucket: Int = 0

    func update(to point: CGPoint) {
        if abs(point.x - offsetX) > 0.05 { offsetX = point.x }
        if abs(point.y - offsetY) > 0.05 { offsetY = point.y }
        let nextBucket = Int(floor(max(0, point.y) / 240))
        if nextBucket != verticalBucket {
            verticalBucket = nextBucket
        }
    }
}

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
    @State private var scrollModel = GanttScrollModel()
    /// 首次打开自动适应窗口只执行一次（切换视图回来时不重置用户缩放）。
    @State private var didInitialFit = false
    private let minScale: CGFloat = 9
    private let maxScale: CGFloat = 55
    private let baseScale: CGFloat = 22

    @State private var layoutMemo = LayoutMemo<GanttLayout.Result>()
    /// 待执行的锚点补偿（与 NetworkGraphView 同一套缩放数学）。
    @State private var pendingAnchor: ZoomAnchor?
    @State private var magnifyStart: (pxPerDay: CGFloat, anchor: ZoomAnchor)?
    @State private var activeDrag: ActiveBarDrag?
    @State private var pendingStatutoryReschedule: PendingStatutoryReschedule?
    @State private var hoverDateModel = TimelineHoverDateModel()
    @AppStorage("netlas.ganttShowsNodeList") private var showsNodeList = true

    private var nodeListWidth: CGFloat {
        showsNodeList ? GanttLayout.headerWidth : 0
    }

    struct ZoomAnchor {
        var viewportPoint: CGPoint
        var contentX: CGFloat
        var startPxPerDay: CGFloat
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
        let isFocused = store.focusedProjectID != nil
        let focusedGroup = store.activeCaseGroup
        let isGrouped = store.focusedProjectID == nil && focusedGroup != nil
        let isFiltered = store.focusedProjectID == nil && !isGrouped && store.caseFilter.isActive
        let focusedName = store.focusedProjectID.flatMap { store.project(with: $0)?.name }
        return ContentUnavailableView {
            Label(
                isFocused
                    ? "「\(focusedName ?? "当前案件")」还没有节点"
                    : (isGrouped
                        ? "案件集「\(focusedGroup?.name ?? "")」暂无可显示的节点"
                        : (isFiltered
                            ? "当前侧栏筛选下暂无可显示的节点"
                            : (store.data.nodes.isEmpty ? "还没有节点" : "当前没有在办案件节点"))),
                systemImage: "chart.bar"
            )
        } description: {
            Text(
                isFocused
                    ? (focusedGroup == nil
                        ? "可为该案件新建节点，或切回查看全部案件的时间轴。"
                        : "可为该案件新建节点，或返回案件集查看组内时间轴。")
                    : (isGrouped
                        ? "组内案件可能已归档或尚无节点，可退出案件集查看全部案件。"
                        : (isFiltered
                            ? "清除侧栏筛选，或调整关键词、单位、阶段与仅待办条件。"
                            : (store.data.nodes.isEmpty
                                ? "新建一个节点，开始规划你的案件时间轴。"
                                : "所有包含节点的案件已归档，可切换显示已归档案件或新建节点。")))
            )
        } actions: {
            if isFocused {
                Button(focusedGroup == nil ? "显示全部案件" : "返回案件集") {
                    store.focusedProjectID = nil
                }
                    .buttonStyle(.bordered)
            } else if isGrouped {
                Button("退出案件集") { store.clearCaseFocus() }
                    .buttonStyle(.bordered)
            } else if isFiltered {
                Button("清除侧栏筛选") { store.resetCaseFilter() }
                    .buttonStyle(.bordered)
            } else if !store.data.nodes.isEmpty && !store.showArchivedProjects {
                Button("显示已归档案件") { store.showArchivedProjects = true }
                    .buttonStyle(.bordered)
            }
            Button("新建节点") { _ = store.addNode() }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WarmCanvasBackground())
        .navigationTitle("时间轴")
    }

    private var ganttBody: some View {
        ScrollViewReader { scrollProxy in
            GeometryReader { proxy in
                let now = minuteQuantizedNow()
                let scopedNodes = store.scopedNodes
                let scopedProjects = store.scopedProjects
                let scopedIDs = Set(scopedNodes.map(\.id))
                let visibleLinks = store.data.links.filter {
                    scopedIDs.contains($0.sourceNodeID) && scopedIDs.contains($0.targetNodeID)
                }
                let nodeByID = Dictionary(uniqueKeysWithValues: scopedNodes.map { ($0.id, $0) })
                let related = store.relatedNodeIDs(for: store.selectedNodeID)

                let layout = layoutMemo.resolve(
                    key: layoutKey(
                        nodes: scopedNodes,
                        projects: scopedProjects,
                        links: visibleLinks,
                        scale: pxPerDay,
                        // 选中态不再参与布局哈希：点击节点时时间轴几何 100% 复用。
                        related: nil,
                        headerWidth: nodeListWidth
                    )
                ) {
                    GanttLayout.compute(
                        nodes: scopedNodes,
                        projects: scopedProjects,
                        links: visibleLinks,
                        pxPerDay: pxPerDay,
                        relatedNodeIDs: nil,
                        today: now,
                        headerWidth: nodeListWidth
                    )
                }
                let canvasWidth = max(layout.size.width, proxy.size.width)
                let viewportMarkers = layout.groups.flatMap { group in
                    group.rows.map { row in
                        TimelineViewportMarker(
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
                                .frame(width: canvasWidth, height: layout.size.height)
                                .contentShape(Rectangle())
                                .onTapGesture { store.selectedNodeID = nil }
                                .onContinuousHover { phase in
                                    handleTimelineHover(phase, layout: layout)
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
                                        edgeStrokeStyle(for: edge, nodeByID: nodes, now: date)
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
                                rowContent: { rowBar($0, related: related, now: now) }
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
                            ScrollOffsetObserver { point in
                                scrollModel.update(to: CGPoint(
                                    x: max(0, point.x),
                                    y: max(0, point.y)
                                ))
                            }
                        }
                    }
                    .simultaneousGesture(magnifyGesture(viewport: proxy.size))

                    LegendView()
                        .padding(12)
                        .padding(.trailing, store.selectedNodeID != nil ? 524 : 176)
                }
                .overlay(alignment: .topTrailing) {
                    if let focusedID = store.focusedProjectID {
                        let accent = store.project(with: focusedID)?.displayColor ?? .accentColor
                        let group = store.activeCaseGroup
                        Button {
                            store.focusedProjectID = nil
                        } label: {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(accent)
                                    .frame(width: 7, height: 7)
                                Text(group == nil
                                    ? "聚焦案件 · 显示全部"
                                    : "返回案件集 · \(group?.name ?? "")")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.primary)
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .glassEffect(.regular.interactive(), in: .capsule)
                            .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, GanttLayout.weekHeaderHeight + 10)
                        .padding(.trailing, 14)
                        .help(group == nil
                            ? "取消单案聚焦，显示全部在办案件"
                            : "返回案件集「\(group?.name ?? "")」总览")
                    } else if let group = store.activeCaseGroup {
                        Button {
                            store.clearCaseFocus()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "folder.fill")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color.accentColor)
                                Text("案件集：\(group.name) · \(scopedProjects.count) 案")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .glassEffect(.regular.interactive(), in: .capsule)
                            .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, GanttLayout.weekHeaderHeight + 10)
                        .padding(.trailing, 14)
                        .help("退出案件集，显示全部在办案件")
                    } else if store.caseFilter.isActive {
                        Button {
                            store.resetCaseFilter()
                        } label: {
                            HStack(spacing: 6) {
                                Text("筛选：\(store.caseFilter.summaryText) (\(scopedProjects.count)案)")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .glassEffect(.regular.interactive(), in: .capsule)
                            .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, GanttLayout.weekHeaderHeight + 10)
                        .padding(.trailing, 14)
                        .help("清除侧栏筛选，显示全部在办案件")
                    }
                }
                .background(WarmCanvasBackground())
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
                        onCenterFocus: {
                            centerOnFocus(
                                nodes: scopedNodes,
                                now: now,
                                viewport: proxy.size,
                                layout: layout,
                                scrollProxy: scrollProxy
                            )
                        }
                    )
                    .padding(12)
                    .offset(x: store.selectedNodeID != nil ? -348 : 0)
                }
                .overlay(alignment: .bottomLeading) {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            showsNodeList.toggle()
                        }
                    } label: {
                        Label(
                            showsNodeList ? "收起节点列表" : "展开节点列表",
                            systemImage: showsNodeList ? "sidebar.leading" : "sidebar.left"
                        )
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(.regularMaterial, in: Capsule())
                        .overlay {
                            Capsule()
                                .strokeBorder(Color.secondary.opacity(0.20), lineWidth: 1)
                        }
                        .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, 12)
                    .padding(.bottom, 64)
                    .help(showsNodeList
                        ? "收起左侧节点列表，让时间轴占满宽度"
                        : "展开左侧节点列表")
                }
                .overlay(alignment: .top) {
                    GanttTimelineCueBar(
                        scrollModel: scrollModel,
                        viewportWidth: proxy.size.width,
                        markers: viewportMarkers,
                        headerWidth: nodeListWidth,
                        onEarlier: { date in
                            scrollTimeline(
                                to: date,
                                alignment: earlierRevealAlignment(viewport: proxy.size),
                                viewport: proxy.size,
                                layout: layout,
                                scrollProxy: scrollProxy,
                                verticalAnchor: currentVerticalAnchor(
                                    viewport: proxy.size,
                                    layout: layout
                                )
                            )
                        },
                        onLater: { date in
                            scrollTimeline(
                                to: date,
                                alignment: laterRevealAlignment(viewport: proxy.size),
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
                    .padding(.top, GanttLayout.weekHeaderHeight + 10)
                }
                .overlay {
                    TimelineHoverDateOverlay(model: hoverDateModel)
                }
                .overlay(alignment: .topLeading) {
                    GanttFixedChrome(
                        layout: layout,
                        scrollModel: scrollModel,
                        viewport: proxy.size,
                        pxPerDay: pxPerDay,
                        headerWidth: nodeListWidth
                    ) {
                        if showsNodeList {
                            GanttVisibleRowHeaders(
                                layout: layout,
                                scrollModel: scrollModel,
                                viewportHeight: proxy.size.height,
                                activeDragNodeID: activeDrag?.nodeID,
                                groupContent: { groupHeader($0, now: now) },
                                rowContent: { rowHeader($0, related: related, now: now) }
                            )
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
                    .allowsHitTesting(showsNodeList)
                }
                .navigationTitle("时间轴")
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
                    applyPendingAnchor(
                        newPx: newPx,
                        viewport: proxy.size,
                        layout: layout,
                        scrollProxy: scrollProxy
                    )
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

    // MARK: - 语义边样式（与 NetworkGraphView 一致）

    /// 每分钟量化一次：卡片等值比较不会被毫秒级 Date 击穿。
    private func minuteQuantizedNow() -> Date {
        Date(timeIntervalSinceReferenceDate: floor(Date().timeIntervalSinceReferenceDate / 60) * 60)
    }

    private func edgeStrokeStyle(
        for edge: NetworkLayout.Edge,
        nodeByID: [UUID: Node],
        now: Date
    ) -> (color: Color, stroke: StrokeStyle) {
        let kind = edge.linkKind ?? .dependency
        switch kind {
        case .dependency:
            let sourceAlert = nodeByID[edge.fromID].map {
                $0.status == .blocked || $0.isOverdue(relativeTo: now)
            } ?? false
            let color: Color = sourceAlert
                ? .red.opacity(0.85)
                : (edge.isCrossProject ? .secondary : .primary.opacity(0.75))
            return (color, StrokeStyle(lineWidth: 1.75, dash: edge.isCrossProject ? [5, 4] : []))
        case .sharedEvidence:
            return (.teal, StrokeStyle(lineWidth: 1.85, dash: [6, 3, 2, 3]))
        case .conflict:
            return (.red, StrokeStyle(lineWidth: 2.2, dash: [4, 3]))
        case .reference:
            return (.indigo.opacity(0.85), StrokeStyle(lineWidth: 1.6, dash: [3, 4]))
        }
    }

    // MARK: - 缩放（锚点补偿，x = headerWidth + 天数 × 刻度）

    private func magnifyGesture(viewport: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if magnifyStart == nil {
                    let anchorPoint = CGPoint(
                        x: value.startAnchor.x * viewport.width,
                        y: value.startAnchor.y * viewport.height
                    )
                    magnifyStart = (pxPerDay, ZoomAnchor(
                        viewportPoint: anchorPoint,
                        contentX: scrollModel.offsetX + anchorPoint.x,
                        startPxPerDay: pxPerDay
                    ))
                }
                guard let start = magnifyStart else { return }
                pendingAnchor = start.anchor
                pxPerDay = min(maxScale, max(minScale, start.pxPerDay * value.magnification))
            }
            .onEnded { _ in
                magnifyStart = nil
                pendingAnchor = nil
            }
    }

    private func zoomBy(_ factor: CGFloat, viewport: CGSize) {
        let center = CGPoint(x: viewport.width / 2, y: viewport.height / 2)
        pendingAnchor = ZoomAnchor(
            viewportPoint: center,
            contentX: scrollModel.offsetX + center.x,
            startPxPerDay: pxPerDay
        )
        pxPerDay = min(maxScale, max(minScale, pxPerDay * factor))
    }

    private func fitToWindow(viewport: CGSize, layout: GanttLayout.Result) {
        pendingAnchor = nil
        let timeline = layout.size.width - nodeListWidth - 40
        guard timeline > 1 else { return }
        let target = pxPerDay * (viewport.width - nodeListWidth - 48) / timeline
        pxPerDay = min(maxScale, max(minScale, target))
    }

    /// 首次打开：短跨度完整铺满窗口；长跨度锚定今天或最密集/最接近今天的一组节点。
    private func applyInitialViewport(
        nodes: [Node],
        now: Date,
        viewport: CGSize,
        layout: GanttLayout.Result,
        scrollProxy: ScrollViewProxy
    ) {
        let spanDays = layout.timelineWidth / max(pxPerDay, 1)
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

    /// 让最晚的隐藏节点落在视口右缘内侧约 72pt 处。
    private func laterRevealAlignment(viewport: CGSize) -> CGFloat {
        max(0.58, 1 - 72 / max(viewport.width, 1))
    }

    private func currentVerticalAnchor(
        viewport: CGSize,
        layout: GanttLayout.Result
    ) -> CGFloat {
        let maxOffsetY = max(0, layout.size.height - viewport.height)
        guard maxOffsetY > 0 else { return 0 }
        return min(1, max(0, scrollModel.offsetY / maxOffsetY))
    }

    private func handleTimelineHover(
        _ phase: HoverPhase,
        layout: GanttLayout.Result
    ) {
        switch phase {
        case .active(let location):
            guard location.x >= nodeListWidth,
                  location.x <= nodeListWidth + layout.timelineWidth,
                  let date = TimelineViewportMath.date(
                      atContentX: location.x,
                      origin: layout.origin,
                      pxPerDay: pxPerDay,
                      leadingInset: nodeListWidth
                  )
            else {
                hoverDateModel.hide()
                return
            }
            hoverDateModel.update(
                viewportPoint: CGPoint(
                    x: location.x - scrollModel.offsetX,
                    y: location.y - scrollModel.offsetY
                ),
                date: date
            )
        case .ended:
            hoverDateModel.hide()
        }
    }

    private func scrollToTimelineAnchor(
        _ anchor: UnitPoint,
        scrollProxy: ScrollViewProxy
    ) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            scrollProxy.scrollTo("netlas-gantt-canvas", anchor: anchor)
        }
    }

    private func applyPendingAnchor(
        newPx: CGFloat,
        viewport: CGSize,
        layout: GanttLayout.Result,
        scrollProxy: ScrollViewProxy
    ) {
        guard let anchor = pendingAnchor else { return }
        let days = (anchor.contentX - nodeListWidth) / anchor.startPxPerDay
        let newContentX = nodeListWidth + days * newPx
        let newOffsetX = newContentX - anchor.viewportPoint.x
        let maxOffsetX = max(0, layout.size.width - viewport.width)
        let fractionX = maxOffsetX > 0 ? min(1, max(0, newOffsetX / maxOffsetX)) : 0
        let maxOffsetY = max(0, layout.size.height - viewport.height)
        let fractionY = maxOffsetY > 0 ? min(1, max(0, scrollModel.offsetY / maxOffsetY)) : 0
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            scrollProxy.scrollTo(
                "netlas-gantt-canvas",
                anchor: UnitPoint(x: fractionX, y: fractionY)
            )
        }
    }

    // MARK: - 分组头

    private func groupHeader(_ group: GanttLayout.GroupRows, now: Date) -> some View {
        let overdueCount = group.rows.filter { $0.node.isOverdue(relativeTo: now) }.count
        return GanttGroupHeaderView(
            project: group.project,
            rowCount: group.rows.count,
            overdueCount: overdueCount,
            onEdit: { store.editingProjectID = group.project.id }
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
                    .foregroundStyle(isOverdue ? .red : node.status.color)
                    .font(.system(size: 11, weight: .semibold))
                Image(systemName: node.parentID != nil
                    ? (node.isBranch ? "arrow.triangle.branch" : "arrow.turn.down.right")
                    : node.kind.systemImage)
                    .foregroundStyle(.secondary)
                    .font(.system(size: 9.5))
                if isStatutoryActive {
                    Image(systemName: "exclamationmark.shield.fill")
                        .foregroundStyle(isOverdue ? .red : .orange)
                        .font(.system(size: 10.5, weight: .semibold))
                }
                Text(node.title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSkipped ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if progress.total > 0 {
                    Text("\(progress.done)/\(progress.total)")
                        .font(.system(size: 10, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(progress.done == progress.total ? .green : .secondary)
                        .fixedSize(horizontal: true, vertical: false)
                }
                if isOverdue {
                    let days = -node.daysUntilDeadline(relativeTo: now)
                    Text(days > 0 ? "逾期\(days)天" : "已过时")
                        .font(.system(size: 9.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.red.opacity(0.9), in: Capsule())
                }
            }
            .opacity(isDimmed ? 0.42 : (isSkipped ? 0.72 : 1))
            .padding(.leading, 20 + row.indent)
            .padding(.trailing, 8)
            .frame(width: nodeListWidth, height: GanttLayout.rowHeight, alignment: .leading)
            .background {
                ZStack {
                    Color(nsColor: .controlBackgroundColor)
                    if isSelected {
                        Color.accentColor.opacity(0.16)
                    }
                }
            }
            .overlay(alignment: .trailing) {
                Rectangle()
                    .fill(Color.secondary.opacity(0.22))
                    .frame(width: 1)
            }
        }
        .buttonStyle(.plain)
        .contextMenu { nodeContextMenu(for: node) }
        .offset(y: row.y - GanttLayout.rowHeight / 2)
        .zIndex(2)
        .help(tooltipText(for: node, now: now))
    }

    // MARK: - 条形 / 里程碑

    private func rowBar(_ row: GanttLayout.RowEntry, related: Set<UUID>?, now: Date) -> some View {
        let node = row.node
        let isSelected = store.selectedNodeID == node.id
        let isDimmed = related.map { !$0.contains(node.id) } ?? false
        let isOverdue = node.isOverdue(relativeTo: now)
        let isStatutoryActive = node.deadlineKind == .statutory && !node.status.isTerminal
        let isSkipped = node.status == .skipped
        let drag = activeDrag?.nodeID == node.id ? activeDrag : nil
        let delta = drag?.deltaDays ?? 0
        let isResizing = drag?.mode == .resizeEnd
        let previewWidth = isResizing
            ? max(max(10, pxPerDay), row.barRect.width + CGFloat(delta) * pxPerDay)
            : row.barRect.width
        let moveOffset: CGFloat = drag?.mode == .move ? CGFloat(delta) * pxPerDay : 0

        return Group {
            if let center = row.milestoneCenter {
                ZStack(alignment: .top) {
                    ZStack {
                        DiamondShape()
                            .fill(isOverdue ? Color.red : node.status.color)
                            .frame(width: 18, height: 18)
                        if isStatutoryActive {
                            Image(systemName: "exclamationmark.shield.fill")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(isOverdue ? .red : .orange)
                                .background(Circle().fill(Color(nsColor: .windowBackgroundColor)).padding(-1))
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
                        GanttResizeHandle()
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
                .position(
                    x: nodeListWidth + row.barRect.minX + previewWidth / 2 + moveOffset,
                    y: row.y
                )
            }
        }
        .opacity(isDimmed ? 0.36 : (isSkipped ? 0.68 : 1))
        .zIndex(drag == nil ? 0 : 5)
        .onTapGesture { store.selectedNodeID = node.id }
        .onTapGesture(count: 2) { store.selectedNodeID = node.id }
        .contextMenu { nodeContextMenu(for: node) }
        .help(tooltipText(for: node, now: now))
    }

    private func barDragGesture(node: Node, mode: GanttLayout.DragMode) -> some Gesture {
        DragGesture(minimumDistance: mode == .move ? 5 : 4)
            .onChanged { value in
                let delta = GanttLayout.dayDelta(
                    translationX: value.translation.width,
                    pxPerDay: pxPerDay
                )
                let next = ActiveBarDrag(nodeID: node.id, mode: mode, deltaDays: delta)
                if activeDrag != next {
                    activeDrag = next
                }
            }
            .onEnded { value in
                let delta = GanttLayout.dayDelta(
                    translationX: value.translation.width,
                    pxPerDay: pxPerDay
                )
                activeDrag = nil
                commitDrag(node: node, mode: mode, deltaDays: delta)
            }
    }

    private func commitDrag(node: Node, mode: GanttLayout.DragMode, deltaDays: Int) {
        guard deltaDays != 0 else { return }
        let shifted = GanttLayout.shiftedDates(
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

    private func previewPill(node: Node, drag: ActiveBarDrag) -> some View {
        let shifted = GanttLayout.shiftedDates(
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
        return Text("\(dateText) (\(signedDaysLabel(drag.deltaDays)))")
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(.regularMaterial, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 1)
            }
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
        let color = node.status.color
        let showLeadingIcon = width >= 26
        let showTrailingShield = isStatutoryActive && width >= 18

        return Group {
            switch node.status {
            case .done:
                RoundedRectangle(cornerRadius: 5)
                    .fill(color)
                    .overlay(alignment: .leading) {
                        if showLeadingIcon {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.leading, 5)
                        }
                    }
            case .inProgress:
                RoundedRectangle(cornerRadius: 5)
                    .fill(color)
                    .overlay(alignment: .leading) {
                        if showLeadingIcon {
                            Image(systemName: "clock.fill")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.leading, 5)
                        }
                    }
            case .blocked:
                RoundedRectangle(cornerRadius: 5)
                    .fill(color)
                    .overlay(alignment: .leading) {
                        if showLeadingIcon {
                            Image(systemName: "exclamationmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.leading, 5)
                        }
                    }
            case .waiting:
                RoundedRectangle(cornerRadius: 5)
                    .fill(color.opacity(0.20))
                    .overlay {
                        RoundedRectangle(cornerRadius: 5)
                            .strokeBorder(color, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    }
                    .overlay(alignment: .leading) {
                        if showLeadingIcon {
                            Image(systemName: "hourglass")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(color)
                                .padding(.leading, 5)
                        }
                    }
            case .notStarted:
                RoundedRectangle(cornerRadius: 5)
                    .fill(color.opacity(0.14))
                    .overlay {
                        RoundedRectangle(cornerRadius: 5)
                            .strokeBorder(color, lineWidth: 1.5)
                    }
            case .skipped:
                RoundedRectangle(cornerRadius: 5)
                    .fill(color.opacity(0.07))
                    .overlay {
                        RoundedRectangle(cornerRadius: 5)
                            .strokeBorder(
                                color.opacity(0.55),
                                style: StrokeStyle(lineWidth: 1.2, dash: [3, 3])
                            )
                    }
            }
        }
        .overlay {
            if isOverdue {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(Color.red, lineWidth: 1.8)
            }
        }
        .overlay(alignment: .trailing) {
            if showTrailingShield {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(isOverdue ? .red : .orange)
                    .padding(2)
                    .background(Color(nsColor: .windowBackgroundColor).opacity(0.88), in: Circle())
                    .padding(.trailing, 3)
            }
        }
    }

    // MARK: - 右键快捷菜单与悬停提示

    @ViewBuilder
    private func nodeContextMenu(for node: Node) -> some View {
        Menu("更改状态") {
            ForEach(NodeStatus.allCases) { status in
                Button {
                    store.setStatus(node.id, status)
                } label: {
                    Label(status.label, systemImage: status.systemImage)
                }
                .disabled(node.status == status)
            }
        }
        Button {
            addChildNode(parent: node, kind: .task)
        } label: {
            Label("添加子任务", systemImage: NodeKind.task.systemImage)
        }
        Button {
            addChildNode(parent: node, kind: .branch)
        } label: {
            Label("添加条件分支", systemImage: NodeKind.branch.systemImage)
        }
        Button {
            store.focusInRelationGraph(.node(node.id))
        } label: {
            Label("在关系图谱中查看", systemImage: "point.3.connected.trianglepath.dotted")
        }
        Divider()
        Button(role: .destructive) {
            store.pendingDeleteNodeID = node.id
        } label: {
            Label("删除节点", systemImage: "trash")
        }
    }

    private func addChildNode(parent: Node, kind: NodeKind) {
        let cal = Calendar.current
        let start = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: parent.end)) ?? parent.end
        let end = cal.date(byAdding: .day, value: 3, to: start) ?? start
        let title = kind == .branch ? "新条件分支" : "新子任务"
        store.selectedNodeID = nil
        var created = store.addNode(title: title, projectID: parent.projectID)
        created.kind = kind
        created.parentID = parent.id
        created.start = start
        created.end = end
        created.includesTime = false
        store.updateNode(created)
    }

    private func tooltipText(for node: Node, now: Date) -> String {
        var lines: [String] = [node.title]
        let deadlineSuffix = node.deadlineKind == .statutory ? " · 法定死线" : " · 计划时间"
        lines.append("\(DateFormats.nodeRange(node))\(deadlineSuffix)")
        var statusLine = "\(node.status.label) · \(node.kind.label)"
        if !node.status.isTerminal {
            statusLine += " · \(node.deadlineCountdownLabel(relativeTo: now))"
        }
        lines.append(statusLine)
        if let scope = node.scopeSummary, !scope.isEmpty {
            lines.append(scope)
        }
        return lines.joined(separator: "\n")
    }
}

/// 条形右缘 8pt 调长手柄：悬停切换左右箭头光标，按压拖动由父视图接入 `resizeEnd`。
private struct GanttResizeHandle: View {
    @State private var isHovering = false

    var body: some View {
        ZStack(alignment: .trailing) {
            Color.clear
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Color.white.opacity(isHovering ? 0.95 : 0.6))
                .frame(width: 2.5, height: 11)
                .padding(.trailing, 2)
                .shadow(color: .black.opacity(0.2), radius: 1, y: 0.5)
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

/// 视口外的更早/更晚节点提示。只读取滚动模型，滚动时不会重建条形或分组。
private struct GanttTimelineCueBar: View {
    let scrollModel: GanttScrollModel
    let viewportWidth: CGFloat
    let markers: [TimelineViewportMarker]
    let headerWidth: CGFloat
    let onEarlier: (Date) -> Void
    let onLater: (Date) -> Void

    var body: some View {
        let visibleMinX = scrollModel.offsetX - headerWidth
        let summary = TimelineViewportMath.offscreenSummary(
            markers: markers,
            visibleMinX: visibleMinX,
            visibleMaxX: visibleMinX + viewportWidth
        )

        if !summary.isEmpty {
            HStack(spacing: 8) {
                if summary.earlierCount > 0, let date = summary.earlierDate {
                    TimelineCuePill(
                        title: "更早 \(summary.earlierCount)",
                        date: date,
                        systemImage: "arrow.left",
                        tint: .orange,
                        help: "视口左侧还有更早的节点，点击跳到最早处",
                        action: { onEarlier(date) }
                    )
                }
                if summary.laterCount > 0, let date = summary.laterDate {
                    TimelineCuePill(
                        title: "更晚 \(summary.laterCount)",
                        date: date,
                        systemImage: "arrow.right",
                        tint: .blue,
                        help: "视口右侧还有更晚的节点，点击跳到最晚处",
                        action: { onLater(date) }
                    )
                }
            }
        }
    }
}

/// 甘特分组头：高辨识度案件色带（左侧 3.5pt 竖向色条 + 公文包图标 + 粗体案名 + 案号 + 计数/逾期/悬停编辑）。
private struct GanttGroupHeaderView: View {
    let project: Project
    let rowCount: Int
    let overdueCount: Int
    let onEdit: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 7) {
            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 5) {
                    Image(systemName: "briefcase.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(project.displayColor)
                    Text(project.name)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(project.isArchived ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                if let caseNumber = project.caseNumber, !caseNumber.isEmpty {
                    Text(caseNumber)
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 4)
            Text("\(rowCount)")
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
            if overdueCount > 0 {
                Text("逾期 \(overdueCount)")
                    .font(.system(size: 9.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.red.opacity(0.9), in: Capsule())
            }
            if isHovering {
                Button(action: onEdit) {
                    Image(systemName: "pencil")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("编辑案件信息")
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background {
            ZStack {
                Color(nsColor: .controlBackgroundColor)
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
                .fill(Color.secondary.opacity(0.22))
                .frame(height: 1)
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.secondary.opacity(0.22))
                .frame(height: 1)
        }
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(Color.secondary.opacity(0.22))
                .frame(width: 1)
        }
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
    }
}

/// 滚动时固定于左上角的角落格。
private struct GanttStickyCornerHeader: View {
    let headerWidth: CGFloat

    var body: some View {
        Rectangle()
            .fill(Color(nsColor: .controlBackgroundColor))
            .frame(width: headerWidth, height: GanttLayout.weekHeaderHeight)
            .overlay(alignment: .trailing) {
                Rectangle()
                    .fill(Color.secondary.opacity(0.22))
                    .frame(width: 1)
            }
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Color.secondary.opacity(0.22))
                    .frame(height: 1)
            }
            .zIndex(4)
    }
}

/// 横向滚动后的固定 Chrome：周头始终贴顶，节点列表始终贴左。
/// 正文条形与分组仍随内容滚动，只有此固定层读取横向偏移。
private struct GanttFixedChrome<Content: View>: View {
    let layout: GanttLayout.Result
    let scrollModel: GanttScrollModel
    let viewport: CGSize
    let pxPerDay: CGFloat
    let headerWidth: CGFloat
    let content: Content

    init(
        layout: GanttLayout.Result,
        scrollModel: GanttScrollModel,
        viewport: CGSize,
        pxPerDay: CGFloat,
        headerWidth: CGFloat,
        @ViewBuilder content: () -> Content
    ) {
        self.layout = layout
        self.scrollModel = scrollModel
        self.viewport = viewport
        self.pxPerDay = pxPerDay
        self.headerWidth = headerWidth
        self.content = content()
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            TimelineViewportHeader(
                layout: layout,
                pxPerDay: pxPerDay,
                headerWidth: headerWidth
            )
            .frame(width: layout.size.width, height: GanttLayout.weekHeaderHeight)
            // 周头横向跟随内容；纵向必须钉在顶部（固定层本身不滚动）。
            .offset(x: -scrollModel.offsetX, y: 0)

            if headerWidth > 0 {
                ZStack(alignment: .topLeading) {
                    Color(nsColor: .controlBackgroundColor)
                        .frame(width: headerWidth, height: viewport.height)
                    content
                }
                .frame(width: headerWidth, height: viewport.height, alignment: .topLeading)
                .clipped()
                .overlay(alignment: .trailing) {
                    Rectangle()
                        .fill(Color.secondary.opacity(0.22))
                        .frame(width: 1)
                }
            }

            if headerWidth > 0 {
                GanttStickyCornerHeader(headerWidth: headerWidth)
            }
        }
    }
}

/// 纵向桶虚拟化行头层：>200 个分组时只挂载视口附近的分组头与行头，
/// 保持具体泛型视图类型（无 AnyView 擦除），保留 SwiftUI 结构化 diff。
private struct GanttVisibleRowHeaders<GroupContent: View, RowContent: View>: View {
    let layout: GanttLayout.Result
    let scrollModel: GanttScrollModel
    let viewportHeight: CGFloat
    let activeDragNodeID: UUID?
    @ViewBuilder let groupContent: (GanttLayout.GroupRows) -> GroupContent
    @ViewBuilder let rowContent: (GanttLayout.RowEntry) -> RowContent

    var body: some View {
        let virtualize = layout.groups.count > 200
        // 只读 240pt 量化桶：连续 offsetY 变化不再逐像素重建本层。
        let verticalBucket = scrollModel.verticalBucket
        let range: (minY: CGFloat, maxY: CGFloat) = virtualize
            ? (
                CGFloat(verticalBucket) * 240 - 960,
                CGFloat(verticalBucket) * 240 + viewportHeight + 1200
            )
            : (-.greatestFiniteMagnitude, .greatestFiniteMagnitude)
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

/// 纵向桶虚拟化条形层：>200 个分组时只挂载视口附近的条形与分组底部分隔线，
/// 保持具体泛型视图类型（无 AnyView 擦除），拖拽中的节点始终保留。
private struct GanttVisibleBars<RowContent: View>: View {
    let layout: GanttLayout.Result
    let scrollModel: GanttScrollModel
    let viewportHeight: CGFloat
    let activeDragNodeID: UUID?
    let canvasWidth: CGFloat
    @ViewBuilder let rowContent: (GanttLayout.RowEntry) -> RowContent

    var body: some View {
        let virtualize = layout.groups.count > 200
        // 只读 240pt 量化桶：连续 offsetY 变化不再逐像素重建本层。
        let verticalBucket = scrollModel.verticalBucket
        let range: (minY: CGFloat, maxY: CGFloat) = virtualize
            ? (
                CGFloat(verticalBucket) * 240 - 960,
                CGFloat(verticalBucket) * 240 + viewportHeight + 1200
            )
            : (-.greatestFiniteMagnitude, .greatestFiniteMagnitude)
        let minY = range.minY
        let maxY = range.maxY

        ForEach(layout.groups, id: \.project.id) { group in
            if !virtualize || (group.headerY <= maxY && group.headerY + group.height >= minY) {
                ForEach(group.rows, id: \.node.id) { row in
                    if !virtualize
                        || (row.y - GanttLayout.rowHeight <= maxY
                            && row.y + GanttLayout.rowHeight >= minY)
                        || row.node.id == activeDragNodeID {
                        rowContent(row)
                    }
                }
                Rectangle()
                    .fill(Color.secondary.opacity(0.2))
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
    let scrollModel: GanttScrollModel
    let viewport: CGSize
    let canvasWidth: CGFloat
    let pxPerDay: CGFloat
    let headerWidth: CGFloat
    let groupBandOpacity: Double

    var body: some View {
        let canvasW = max(1, min(canvasWidth, viewport.width))
        let canvasH = max(1, min(layout.size.height, viewport.height))
        let originX = max(0, min(scrollModel.offsetX, max(0, canvasWidth - canvasW)))
        let originY = max(0, min(scrollModel.offsetY, max(0, layout.size.height - canvasH)))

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
        .frame(width: canvasW, height: canvasH)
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
        let height = layout.size.height
        let minX = originX - 80
        let maxX = originX + canvasW + 80
        let drawMinY = max(0, originY - 20)
        let drawMaxY = min(height, originY + canvasH + 20)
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
                with: .color(Color(nsColor: .controlBackgroundColor).opacity(0.55))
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
    let scrollModel: GanttScrollModel
    let viewport: CGSize
    let canvasWidth: CGFloat
    let headerWidth: CGFloat
    let nodeByID: [UUID: Node]
    let related: Set<UUID>?
    let now: Date
    let projectColors: [UUID: Color]
    let edgeStyle: (NetworkLayout.Edge, [UUID: Node], Date) -> (color: Color, stroke: StrokeStyle)

    var body: some View {
        let canvasW = max(1, min(canvasWidth, viewport.width))
        let canvasH = max(1, min(layout.size.height, viewport.height))
        let originX = max(0, min(scrollModel.offsetX, max(0, canvasWidth - canvasW)))
        let originY = max(0, min(scrollModel.offsetY, max(0, layout.size.height - canvasH)))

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
        .frame(width: canvasW, height: canvasH)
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
            let documentBounds = edge.line.boundingRect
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
