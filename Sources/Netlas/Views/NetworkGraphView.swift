import SwiftUI
import Observation

@MainActor
@Observable
final class NetworkScrollModel {
    var visibleRect: CGRect = .zero
    var verticalBucket: Int = 0
    var viewportHeightBucket: Int = 0

    func update(to rect: CGRect) {
        if abs(rect.minX - visibleRect.minX) > 0.5
            || abs(rect.minY - visibleRect.minY) > 0.5
            || abs(rect.width - visibleRect.width) > 0.5
            || abs(rect.height - visibleRect.height) > 0.5 {
            visibleRect = rect
        }
        let nextBucket = Int(floor(max(0, rect.minY) / 240))
        let nextHeightBucket = Int(ceil(max(0, rect.height) / 240))
        if nextBucket != verticalBucket {
            verticalBucket = nextBucket
        }
        if nextHeightBucket != viewportHeightBucket {
            viewportHeightBucket = nextHeightBucket
        }
    }
}

/// 网络图（PERT）：混合布局（拓扑分层定列 + 时间主轴，见 NetworkLayout v2）；
/// 泳道按案件/项目分，支持 4 类语义连线（先决依赖 / 共用证据 / 排期冲突 / 关联参考）
/// 与父子/条件分支竖向点线；选中节点时自动浮现跨案与备注交点胶囊。
///
/// 性能（2026-12-06 二轮优化保留）：
/// - 布局结果按全字段哈希缓存（LayoutMemo），滚动/hover 不重算；
/// - 全部静态背景与边线各自合并为单次 Canvas 绘制；
/// - 滚动偏移存引用盒（OffsetBox），滚动不触发 body 求值；
/// - 节点卡用 `.regularMaterial` 而非逐卡 `.glassEffect`，滚动零采样。
struct NetworkGraphView: View {
    let store: AppStore
    @Environment(\.colorScheme) private var colorScheme

    /// 每天像素数 = 时间刻度。默认 30，范围 12–75（即 0.4–2.5 倍）。
    @State private var pxPerDay: CGFloat = 30
    private let minPxPerDay: CGFloat = 12
    private let maxPxPerDay: CGFloat = 75
    private let basePxPerDay: CGFloat = 30

    @State private var layoutMemo = LayoutMemo<NetworkLayout.Result>()
    @State private var scrollModel = NetworkScrollModel()
    /// 滚动偏移（引用盒，写入不触发重渲染）；手势锚点数学的读取源。
    @State private var offsetBox = OffsetBox()
    /// 待执行的锚点补偿（捏合/按钮缩放时设置，pxPerDay 变化后在 onChange 里用新布局执行）。
    @State private var pendingAnchor: ZoomAnchor?
    /// 捏合手势的起始快照（手势期间不许被中间状态污染）。
    @State private var magnifyStart: MagnifyStart?
    /// 首次打开自动适应窗口只执行一次（切换视图回来时不重置用户缩放）。
    @State private var didInitialFit = false
    @State private var hoverDateModel = TimelineHoverDateModel()

    private struct ZoomAnchor {
        var viewportPoint: CGPoint
        var contentX: CGFloat
        var startPxPerDay: CGFloat
    }

    private struct MagnifyStart {
        var pxPerDay: CGFloat
        var anchor: ZoomAnchor
    }

    fileprivate struct ViewportCueMarker: Identifiable {
        let nodeID: UUID
        let minX: CGFloat
        let maxX: CGFloat
        let startDate: Date
        let endDate: Date

        var id: UUID { nodeID }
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
                systemImage: "point.3.connected.trianglepath.dotted"
            )
        } description: {
            Text(
                isFocused
                    ? (focusedGroup == nil
                        ? "可为该案件新建节点，或切回查看全部案件网络图。"
                        : "可为该案件新建节点，或返回案件集查看组内网络图。")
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
                Button(focusedGroup == nil ? "查看全部案件" : "返回案件集") {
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
        .navigationTitle("网络图")
    }

    private func graphBody(scope: (projects: [Project], nodes: [Node])) -> some View {
        ScrollViewReader { scrollProxy in
            GeometryReader { proxy in
                let now = minuteQuantizedNow()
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
                        nodes: scopedNodes,
                        projects: scopedProjects,
                        links: visibleLinks,
                        scale: pxPerDay,
                        // 点击节点不再让布局失效：布局几何与选中态完全解耦，变暗在 Canvas 层处理。
                        related: nil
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
                    ViewportCueMarker(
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
                                    handleTimelineHover(phase, layout: layout)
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
                                    edgeStrokeStyle(for: edge, nodeByID: nodes, now: date)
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
                                now: now,
                                onAddChild: { node, kind in
                                    addChildNode(parent: node, kind: kind)
                                }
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
                        offsetBox.offset = CGPoint(
                            x: max(0, newValue.minX),
                            y: max(0, newValue.minY)
                        )
                    }
                    .simultaneousGesture(magnifyGesture(viewport: proxy.size))

                    // 横向滚动后原始泳道头会离开视口；这层浮动标签让案件名始终可见。
                    // 不参与命中测试，滚轮/触控板事件直接穿透到画布。
                    NetworkFloatingLaneHeaders(
                        layout: layout,
                        scrollModel: scrollModel,
                        projects: scopedProjects,
                        nodesByProject: nodesByProject,
                        viewportHeight: proxy.size.height
                    )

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
                                    ? "正在聚焦单案 · 查看全部案件"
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
                        .padding(.top, NetworkLayout.axisHeight + 10)
                        .padding(.trailing, 14)
                        .help(group == nil
                            ? "取消单案聚焦，查看全部在办案件网络图"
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
                        .padding(.top, NetworkLayout.axisHeight + 10)
                        .padding(.trailing, 14)
                        .help("退出案件集，查看全部在办案件网络图")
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
                        .padding(.top, NetworkLayout.axisHeight + 10)
                        .padding(.trailing, 14)
                        .help("清除侧栏筛选，显示全部在办案件")
                    }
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
                        }
                    )
                    .padding(12)
                    .offset(x: store.selectedNodeID != nil ? -348 : 0)
                }
                .overlay(alignment: .top) {
                    NetworkOffscreenCueBar(
                        scrollModel: scrollModel,
                        markers: cueMarkers,
                        onEarlier: { nodeID in
                            scrollToNode(
                                nodeID,
                                viewport: proxy.size,
                                layout: layout,
                                scrollProxy: scrollProxy,
                                animated: true
                            )
                        },
                        onLater: { nodeID in
                            scrollToNode(
                                nodeID,
                                viewport: proxy.size,
                                layout: layout,
                                scrollProxy: scrollProxy,
                                animated: true
                            )
                        }
                    )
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
                    applyPendingAnchor(
                        newPx: newPx,
                        viewport: proxy.size,
                        layout: layout,
                        scrollProxy: scrollProxy
                    )
                }
            }
        }
    }

    // MARK: - 语义边样式与交点浮窗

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
            let color = sourceAlert ? Color.red.opacity(0.85) : Color.primary.opacity(0.82)
            return (color, StrokeStyle(lineWidth: 2.0, dash: edge.isCrossProject ? [6, 4] : []))
        case .sharedEvidence:
            return (.teal, StrokeStyle(lineWidth: 2.0, dash: [6, 3, 2, 3]))
        case .conflict:
            return (.red, StrokeStyle(lineWidth: 2.4, dash: [4, 3]))
        case .reference:
            let color: Color = colorScheme == .dark
                ? Color(red: 0.60, green: 0.62, blue: 1.0)
                : .indigo.opacity(0.85)
            return (color, StrokeStyle(lineWidth: 1.8, dash: [3, 4]))
        }
    }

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

    /// 每分钟量化一次当前时间：卡片等值比较不会因为毫秒级 Date 变化而整画布重渲染。
    private func minuteQuantizedNow() -> Date {
        Date(timeIntervalSinceReferenceDate: floor(Date().timeIntervalSinceReferenceDate / 60) * 60)
    }

    private func handleTimelineHover(
        _ phase: HoverPhase,
        layout: NetworkLayout.Result
    ) {
        switch phase {
        case .active(let location):
            // 上限取时间轴自身的右边界（最后一个日刻度 + 一天），而非整张画布宽度：
            // 拓扑层卡片可能比时间轴更宽，右侧留白不应被换算成不存在的未来日期。
            let timelineMaxX = (layout.dayTicks.last
                ?? (layout.size.width - NetworkLayout.contentPadding)) + pxPerDay
            guard location.x >= NetworkLayout.contentPadding,
                  location.x <= timelineMaxX,
                  let date = TimelineViewportMath.date(
                      atContentX: location.x,
                      origin: layout.origin,
                      pxPerDay: pxPerDay,
                      leadingInset: NetworkLayout.contentPadding
                  )
            else {
                hoverDateModel.hide()
                return
            }
            hoverDateModel.update(
                viewportPoint: CGPoint(
                    x: location.x - scrollModel.visibleRect.minX,
                    y: location.y - scrollModel.visibleRect.minY
                ),
                date: date
            )
        case .ended:
            hoverDateModel.hide()
        }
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

    // MARK: - 右键快捷菜单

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
        // 清空当前选中以避免 addNode 误创建无关先决依赖
        store.selectedNodeID = nil
        var created = store.addNode(title: title, projectID: parent.projectID)
        created.kind = kind
        created.parentID = parent.id
        created.start = start
        created.end = end
        created.includesTime = false
        store.updateNode(created)
    }

    // MARK: - 缩放（锚点补偿）

    private func magnifyGesture(viewport: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if magnifyStart == nil {
                    let anchorPoint = CGPoint(
                        x: value.startAnchor.x * viewport.width,
                        y: value.startAnchor.y * viewport.height
                    )
                    magnifyStart = MagnifyStart(
                        pxPerDay: pxPerDay,
                        anchor: ZoomAnchor(
                            viewportPoint: anchorPoint,
                            contentX: offsetBox.offset.x + anchorPoint.x,
                            startPxPerDay: pxPerDay
                        )
                    )
                }
                guard let start = magnifyStart else { return }
                pendingAnchor = start.anchor
                pxPerDay = min(maxPxPerDay, max(minPxPerDay, start.pxPerDay * value.magnification))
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
            contentX: offsetBox.offset.x + center.x,
            startPxPerDay: pxPerDay
        )
        pxPerDay = min(maxPxPerDay, max(minPxPerDay, pxPerDay * factor))
    }

    private func fitToWindow(viewport: CGSize, layoutWidth: CGFloat) {
        pendingAnchor = nil
        guard layoutWidth > 1 else { return }
        let target = pxPerDay * (viewport.width - 8) / layoutWidth
        pxPerDay = min(maxPxPerDay, max(minPxPerDay, target))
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

    /// 将选中节点滚动到视口居中位置（与缩放锚点同一套 UnitPoint 坐标数学，2D ScrollView 下确定生效）。
    private func scrollToNode(
        _ nodeID: UUID,
        viewport: CGSize,
        layout: NetworkLayout.Result,
        scrollProxy: ScrollViewProxy,
        animated: Bool
    ) {
        guard let placed = layout.placed.first(where: { $0.node.id == nodeID }) else { return }
        let contentWidth = max(layout.size.width, viewport.width)
        let contentHeight = max(layout.size.height, viewport.height)
        let maxOffsetX = max(0, contentWidth - viewport.width)
        let maxOffsetY = max(0, contentHeight - viewport.height)
        let targetOffsetX = placed.rect.midX - viewport.width / 2
        let targetOffsetY = placed.rect.midY - viewport.height / 2
        let fractionX = maxOffsetX > 0 ? min(1, max(0, targetOffsetX / maxOffsetX)) : 0
        let fractionY = maxOffsetY > 0 ? min(1, max(0, targetOffsetY / maxOffsetY)) : 0
        let anchor = UnitPoint(x: fractionX, y: fractionY)
        if animated {
            withAnimation(.easeInOut(duration: 0.22)) {
                scrollProxy.scrollTo("netlas-network-canvas", anchor: anchor)
            }
        } else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                scrollProxy.scrollTo("netlas-network-canvas", anchor: anchor)
            }
        }
    }

    private func applyPendingAnchor(
        newPx: CGFloat,
        viewport: CGSize,
        layout: NetworkLayout.Result,
        scrollProxy: ScrollViewProxy
    ) {
        guard let anchor = pendingAnchor else { return }
        let days = (anchor.contentX - NetworkLayout.contentPadding) / anchor.startPxPerDay
        let newContentX = NetworkLayout.contentPadding + days * newPx
        let newOffsetX = newContentX - anchor.viewportPoint.x
        let maxOffsetX = max(0, layout.size.width - viewport.width)
        let fractionX = maxOffsetX > 0 ? min(1, max(0, newOffsetX / maxOffsetX)) : 0
        let maxOffsetY = max(0, layout.size.height - viewport.height)
        let fractionY = maxOffsetY > 0 ? min(1, max(0, offsetBox.offset.y / maxOffsetY)) : 0
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            scrollProxy.scrollTo(
                "netlas-network-canvas",
                anchor: UnitPoint(x: fractionX, y: fractionY)
            )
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
    let scrollModel: NetworkScrollModel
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

        if pxPerDay >= 16 {
            var dayLines = Path()
            for x in layout.dayTicks where x >= minX && x <= maxX {
                dayLines.move(to: CGPoint(x: x, y: max(NetworkLayout.axisHeight, drawMinY)))
                dayLines.addLine(to: CGPoint(x: x, y: drawMaxY))
            }
            if !dayLines.isEmpty {
                context.stroke(dayLines, with: .color(.secondary.opacity(0.05)), lineWidth: 1)
            }
        }

        let skipLabels = pxPerDay < 14
        let drawAxisLabels = originY < NetworkLayout.axisHeight + 40
        let firstVisibleLabelIndex = layout.axisMarks.indices.first { index in
            let mark = layout.axisMarks[index]
            guard mark.x >= minX, mark.x <= maxX else { return false }
            let overlapsToday = layout.todayX.map { (-58...58).contains(mark.x - $0) } ?? false
            if overlapsToday { return false }
            if skipLabels && index % 2 != 0 { return false }
            return true
        }
        var axisLines = Path()
        for (index, mark) in layout.axisMarks.enumerated() where mark.x >= minX && mark.x <= maxX {
            axisLines.move(to: CGPoint(x: mark.x, y: drawMinY))
            axisLines.addLine(to: CGPoint(x: mark.x, y: drawMaxY))
            let overlapsToday = layout.todayX.map { (-58...58).contains(mark.x - $0) } ?? false
            if drawAxisLabels, (!skipLabels || index % 2 == 0), !overlapsToday {
                let isFirstVisible = firstVisibleLabelIndex == index
                let isYearStart = Calendar.current.component(.month, from: mark.date) == 1
                let label = (isFirstVisible || isYearStart)
                    ? "\(Calendar.current.component(.year, from: mark.date))年\(mark.label)"
                    : mark.label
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
            guard edge.line.boundingRect.intersects(visible) else { continue }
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
    let scrollModel: NetworkScrollModel
    let scopedProjects: [Project]
    let nodesByProject: [UUID: [Node]]
    let focusedProjectID: UUID?
    let now: Date
    let onEdit: (UUID) -> Void

    var body: some View {
        let virtualize = layout.laneRects.count > 200
        let range: (minY: CGFloat, maxY: CGFloat) = virtualize
            ? (
                CGFloat(scrollModel.verticalBucket) * 240 - 960,
                CGFloat(scrollModel.verticalBucket + max(scrollModel.viewportHeightBucket, 4)) * 240 + 1200
            )
            : (-.greatestFiniteMagnitude, .greatestFiniteMagnitude)
        let minY = range.minY
        let maxY = range.maxY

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
            }
        }
    }
}

/// 横向滚动后的浮动案件名：原始泳道头会随内容移出视口，
/// 这层只读滚动偏移、不参与命中测试，因此不会阻挡画布滚动。
private struct NetworkFloatingLaneHeaders: View {
    let layout: NetworkLayout.Result
    let scrollModel: NetworkScrollModel
    let projects: [Project]
    let nodesByProject: [UUID: [Node]]
    let viewportHeight: CGFloat

    var body: some View {
        let visible = scrollModel.visibleRect
        // 视口顶端所在的泳道：它自己的标题一旦滚出视口，就把胶囊钉在顶部，
        // 这样纵向滚在高泳道中间也不会忘记自己正在看哪个案件。
        let topLaneIndex = layout.laneRects.indices.first {
            visible.minY < layout.laneRects[$0].maxY
        }
        // 时间轴刻度带还在视口内时钉在它下方，滚过之后贴到顶。
        let pinY = max(6, NetworkLayout.axisHeight - visible.minY + 6)

        ZStack(alignment: .topLeading) {
            if visible.width > 0 {
                ForEach(Array(layout.laneRects.enumerated()), id: \.offset) { index, rect in
                    if let projectIndex = layout.laneProjectIndices[safe: index],
                       let project = projects[safe: projectIndex] {
                        let screenY = rect.minY - visible.minY
                        let headerAbove = index == topLaneIndex && screenY < -2
                        // 横向滚动后原始泳道头会离开视口，这时每条泳道各挂一枚浮动胶囊。
                        let floatingUnderScroll = visible.minX > 12
                            && screenY < viewportHeight + 40
                            && screenY + rect.height > -40
                        if headerAbove || floatingUnderScroll {
                            pill(project: project)
                                .offset(x: 8, y: headerAbove ? pinY : max(6, screenY + 6))
                        }
                    }
                }
            }
        }
        // 铺满视口：否则这个 ZStack 会收缩成胶囊大小，被父级 ZStack(.bottomLeading)
        // 锚到左下角，浮动标签就永远落在屏幕外。
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    private func pill(project: Project) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(project.displayColor)
                .frame(width: 3, height: 14)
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
        .padding(.vertical, 4.5)
        .background(
            Color(nsColor: .windowBackgroundColor).opacity(0.94),
            in: Capsule()
        )
        .overlay {
            Capsule()
                .strokeBorder(project.displayColor.opacity(0.42), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
    }
}

/// 纵向桶虚拟化节点卡层：只在本层读取 verticalBucket，选中节点始终保留。
private struct NetworkVisibleCardsLayer: View {
    let store: AppStore
    let layout: NetworkLayout.Result
    let scrollModel: NetworkScrollModel
    let nodeByID: [UUID: Node]
    let childCounts: [UUID: Int]
    let linkCounts: [UUID: Int]
    let related: Set<UUID>?
    let selectedNodeID: UUID?
    let compact: Bool
    let now: Date
    let onAddChild: (Node, NodeKind) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let virtualize = layout.laneRects.count > 200
        let range: (minY: CGFloat, maxY: CGFloat) = virtualize
            ? (
                CGFloat(scrollModel.verticalBucket) * 240 - 960,
                CGFloat(scrollModel.verticalBucket + max(scrollModel.viewportHeightBucket, 4)) * 240 + 1200
            )
            : (-.greatestFiniteMagnitude, .greatestFiniteMagnitude)
        let minY = range.minY
        let maxY = range.maxY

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
        .contextMenu { nodeContextMenu(for: placed.node) }
        .id(placed.node.id)
        .padding(.leading, placed.rect.minX)
        .padding(.top, placed.rect.minY)
    }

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
            onAddChild(node, .task)
        } label: {
            Label("添加子任务", systemImage: NodeKind.task.systemImage)
        }
        Button {
            onAddChild(node, .branch)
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
            if let caseNumber = project.caseNumber, !caseNumber.isEmpty {
                Text(caseNumber)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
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

/// 网络图左右离屏节点提示。只读取滚动模型，滚动时不重建卡片与连线。
private struct NetworkOffscreenCueBar: View {
    let scrollModel: NetworkScrollModel
    let markers: [NetworkGraphView.ViewportCueMarker]
    let onEarlier: (UUID) -> Void
    let onLater: (UUID) -> Void

    var body: some View {
        let visible = scrollModel.visibleRect
        let earlier = markers.filter { $0.maxX < visible.minX + 8 }
        let later = markers.filter { $0.minX > visible.maxX - 8 }
        let earlierTarget = earlier.min { $0.startDate < $1.startDate }
        let laterTarget = later.max { $0.endDate < $1.endDate }

        Group {
            if visible.width > 0, earlierTarget != nil || laterTarget != nil {
                HStack(spacing: 8) {
                    if let earlierTarget {
                        TimelineCuePill(
                            title: "更早 \(earlier.count)",
                            date: earlierTarget.startDate,
                            systemImage: "arrow.left",
                            tint: .orange,
                            help: "视口左侧还有更早的节点，点击跳转",
                            action: { onEarlier(earlierTarget.nodeID) }
                        )
                    }
                    if let laterTarget {
                        TimelineCuePill(
                            title: "更晚 \(later.count)",
                            date: laterTarget.endDate,
                            systemImage: "arrow.right",
                            tint: .blue,
                            help: "视口右侧还有更晚的节点，点击跳转",
                            action: { onLater(laterTarget.nodeID) }
                        )
                    }
                }
            }
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

/// 滚动偏移的引用盒：滚动是高频事件，写它不能触发 body 求值，
/// 但手势数学需要随时读到最新值。
final class OffsetBox {
    var offset: CGPoint = .zero
}
