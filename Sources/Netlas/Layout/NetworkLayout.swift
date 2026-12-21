import Foundation
import SwiftUI

/// 网络图布局引擎：纯函数，输入节点集 → 每节点 frame + 每条边 path。
/// 与 View 完全分离，可单测、可复用。
///
/// 布局策略 v2（法律案件多维协同升级）：
/// - **列 = 拓扑层**：仅 `.dependency` 先决依赖与父子关系参与分层，保证有向无环流程自左向右；
///   非依赖关联（`.sharedEvidence` / `.conflict` / `.reference`）不扭曲拓扑层，但完整渲染连线与交点锚点；
/// - **期望 x = max(时间位置, 层位置)**：时间仍是主轴（越晚越靠右），层保证结构可读；
/// - **泳道内 DFS 打包**：父节点紧跟其子任务/条件分支填子行，放不下才换行；
/// - **顶部时间轴**：周刻度标签 + 竖向网格线贯穿画布，配合卡片上的精确日期/时分读时间；
/// - **语义边线**：支持 4 种 `LinkKind` + 父子/分支竖向点线，并计算几何中点 `labelPoint` 供选中态浮窗标注。
enum NetworkLayout {
    static let cardWidth: CGFloat = 224
    /// 100 = 标题行 + 从属/分支行 + 日期状态行 + 元数据胶囊行，四行舒展不裁剪
    static let cardHeight: CGFloat = 100
    static let milestoneWidth: CGFloat = 168
    static let milestoneHeight: CGFloat = 60
    static let laneLabelHeight: CGFloat = 32
    static let axisHeight: CGFloat = 30
    static let horizontalGap: CGFloat = 44
    static let verticalGap: CGFloat = 16
    /// 每向下游一层，x 至少推进的距离（卡片宽 + 间隙 + 余量）
    static let layerStride: CGFloat = 288
    /// 打包时允许卡片偏离其期望 x 的上限
    static let maxShift: CGFloat = 240
    static let contentPadding: CGFloat = 16

    enum EdgeKind {
        case dependency
        case parentChild
    }

    struct PlacedNode {
        let node: Node
        let rect: CGRect
        let laneIndex: Int
    }

    struct Edge {
        let fromID: UUID
        let toID: UUID
        let kind: EdgeKind
        /// 对应 `NodeLink.id`（父子边为 nil）
        let linkID: UUID?
        /// 语义连线类型（父子边为 nil）
        let linkKind: LinkKind?
        /// 连线备注（供选中态交点胶囊显示）
        let note: String?
        /// 边线几何中点（供选中态渲染跨案/关联浮窗胶囊）
        let labelPoint: CGPoint?
        /// 边线（不含箭头）
        let line: Path
        /// 箭头（闭合三角形，填充用）
        let arrow: Path
        /// 预计算包围盒（供滚动帧 O(1) 视口裁剪，避免逐帧调用 Path.boundingRect）
        let bounds: CGRect
        let isCrossProject: Bool
        /// 与选中节点是否相关（无关的边在选中时变暗，借鉴 MS Project）
        var touchesSelection: Bool = false
    }

    struct AxisMark {
        let x: CGFloat
        let label: String
        let yearLabel: String
        let isYearStart: Bool
        let date: Date
    }

    struct Result {
        let placed: [PlacedNode]
        let edges: [Edge]
        let size: CGSize
        /// 未按视口宽度补齐前的真实内容宽度（供「适应窗口」缩放计算使用）
        let rawContentWidth: CGFloat
        /// 每个泳道的背景 rect（含标签行）
        let laneRects: [CGRect]
        /// 与 laneRects 平行：该泳道对应的 projects 下标（空项目会被跳过）
        let laneProjectIndices: [Int]
        /// 今天线的 x 坐标（相对内容原点），若超出范围为 nil
        let todayX: CGFloat?
        /// 时间轴刻度（每周一的 x、预格式化标签与日期）
        let axisMarks: [AxisMark]
        /// 时间轴日期原点（内容 x = contentPadding 对应的日期）
        let origin: Date
        /// 每日刻度的 x（视图层按缩放密度决定画不画）
        let dayTicks: [CGFloat]
    }

    /// 主入口：计算全部布局。
    /// - Parameter relatedNodeIDs: 与选中节点相关的节点集合（传递关联闭包）；nil 表示无选中，全部全亮。
    static func compute(
        nodes: [Node],
        projects: [Project],
        links: [NodeLink] = [],
        pxPerDay: CGFloat,
        relatedNodeIDs: Set<UUID>? = nil,
        today: Date = Date(),
        minWidth: CGFloat = 0
    ) -> Result {
        let calendar = Calendar.current
        guard let firstNode = nodes.first else {
            let emptyWidth = max(400, minWidth)
            return Result(
                placed: [],
                edges: [],
                size: CGSize(width: emptyWidth, height: 200),
                rawContentWidth: 400,
                laneRects: [],
                laneProjectIndices: [],
                todayX: nil,
                axisMarks: [],
                origin: calendar.startOfDay(for: today),
                dayTicks: []
            )
        }

        let nodeCount = nodes.count
        var minStart = firstNode.start
        var maxEnd = firstNode.end
        var nodesByProjectID: [UUID: [Int]] = [:]
        nodesByProjectID.reserveCapacity(projects.count)
        var indexByID: [UUID: Int] = [:]
        indexByID.reserveCapacity(nodeCount)
        for idx in 0..<nodeCount {
            let node = nodes[idx]
            if node.start < minStart { minStart = node.start }
            if node.end > maxEnd { maxEnd = node.end }
            nodesByProjectID[node.projectID, default: []].append(idx)
            if indexByID[node.id] == nil {
                indexByID[node.id] = idx
            }
        }

        let origin = calendar.date(byAdding: .day, value: -2, to: calendar.startOfDay(for: minStart))!
        let end = calendar.date(byAdding: .day, value: 3, to: calendar.startOfDay(for: maxEnd))!
        let dayIndex = CalendarDayIndex(
            calendar: calendar,
            origin: origin,
            spanMin: min(origin, min(minStart, today)),
            spanMax: max(end, max(maxEnd, today))
        )
        let rawDaySpan = dayIndex.dayOffset(for: end)
        let minDaysForViewport = minWidth > contentPadding * 2 && pxPerDay > 0
            ? Int(ceil((minWidth - contentPadding * 2) / pxPerDay))
            : 0
        let effectiveDaySpan = max(rawDaySpan, minDaysForViewport)
        let rawTotalDays = max(1, rawDaySpan)
        let totalDays = max(1, effectiveDaySpan)
        let rawTimeContentWidth = contentPadding + CGFloat(rawTotalDays) * pxPerDay + contentPadding
        let timeContentWidth = max(minWidth, contentPadding + CGFloat(totalDays) * pxPerDay + contentPadding)

        @inline(__always)
        func x(for date: Date) -> CGFloat {
            contentPadding + CGFloat(dayIndex.dayOffset(for: date)) * pxPerDay
        }

        let layerByIndex = computeLayersDense(nodes: nodes, links: links, indexByID: indexByID)

        // 泳道内同项目父子邻接表（扁平下标数组，零 Node 复制）
        let (childrenByNodeIdx, _) = NodeHierarchyOrdering.buildSameProjectChildren(
            nodes: nodes,
            indexByID: indexByID
        )

        @inline(__always)
        func comesBeforeDFS(_ lhsIdx: Int, _ rhsIdx: Int) -> Bool {
            let lhs = nodes[lhsIdx]
            let rhs = nodes[rhsIdx]
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            if lhs.end != rhs.end { return lhs.end < rhs.end }
            return lhs.title < rhs.title
        }

        var placed: [PlacedNode] = []
        placed.reserveCapacity(nodeCount)
        var placedRect = [CGRect](repeating: .zero, count: nodeCount)
        var isPlaced = [Bool](repeating: false, count: nodeCount)
        var laneRects: [CGRect] = []
        laneRects.reserveCapacity(projects.count)
        var laneProjectIndices: [Int] = []
        laneProjectIndices.reserveCapacity(projects.count)
        var dfsVisited = [Bool](repeating: false, count: nodeCount)
        var y: CGFloat = axisHeight

        for (laneIndex, project) in projects.enumerated() {
            guard let laneIndices = nodesByProjectID[project.id], !laneIndices.isEmpty else { continue }

            var ordered: [Int] = []
            ordered.reserveCapacity(laneIndices.count)
            NodeHierarchyOrdering.forEachParentFirst(
                in: laneIndices,
                projectID: project.id,
                nodes: nodes,
                indexByID: indexByID,
                childrenByIndex: childrenByNodeIdx,
                visited: &dfsVisited,
                comesBefore: comesBeforeDFS
            ) { idx, _ in ordered.append(idx) }

            // 子行打包：每行记录已占用的最右端与行高
            var subRows: [(lastMaxX: CGFloat, height: CGFloat)] = []
            var items: [(nodeIdx: Int, rect: CGRect, subRow: Int)] = []
            items.reserveCapacity(ordered.count)
            for idx in ordered {
                let node = nodes[idx]
                let w = node.isMilestone ? milestoneWidth : cardWidth
                let h = node.isMilestone ? milestoneHeight : cardHeight
                let canon = indexByID[node.id] ?? idx
                let layerX = contentPadding + CGFloat(layerByIndex[canon]) * layerStride
                let desired = max(x(for: node.start), layerX)
                var targetRow: Int?
                var finalX = desired
                for (i, row) in subRows.enumerated() {
                    let fx = max(desired, row.lastMaxX + horizontalGap)
                    if fx - desired <= maxShift {
                        targetRow = i
                        finalX = fx
                        break
                    }
                }
                let rowIndex: Int
                if let r = targetRow {
                    rowIndex = r
                    subRows[r].lastMaxX = finalX + w
                    subRows[r].height = max(subRows[r].height, h)
                } else {
                    rowIndex = subRows.count
                    subRows.append((lastMaxX: finalX + w, height: h))
                }
                items.append((idx, CGRect(x: finalX, y: 0, width: w, height: h), rowIndex))
            }

            // 子行 y 累加
            var subRowY: [CGFloat] = []
            subRowY.reserveCapacity(subRows.count)
            var acc = y + laneLabelHeight
            for row in subRows {
                subRowY.append(acc)
                acc += row.height + verticalGap
            }
            let laneHeight = acc - verticalGap - y + 6
            laneRects.append(CGRect(x: 0, y: y, width: timeContentWidth, height: laneHeight))
            laneProjectIndices.append(laneIndex)
            for item in items {
                var r = item.rect
                r.origin.y = subRowY[item.subRow]
                let node = nodes[item.nodeIdx]
                let canon = indexByID[node.id] ?? item.nodeIdx
                placedRect[canon] = r
                isPlaced[canon] = true
                placed.append(PlacedNode(node: node, rect: r, laneIndex: laneIndex))
            }
            y += laneHeight + 22
        }

        // 内容宽度取时间跨度与最右卡片的较大者，保证最右节点完整可达
        var maxCardX: CGFloat = 0
        for item in placed where item.rect.maxX > maxCardX {
            maxCardX = item.rect.maxX
        }
        let rawContentWidth = max(rawTimeContentWidth, maxCardX + contentPadding + 24)
        let contentWidth = max(timeContentWidth, maxCardX + contentPadding + 24)
        // 每日刻度与顶部周轴刻度按最终 contentWidth 生成，确保拓扑推宽时最右侧仍可达
        let finalDaySpan = max(
            effectiveDaySpan,
            pxPerDay > 0 ? Int(ceil((contentWidth - contentPadding * 2) / pxPerDay)) : 0
        )
        let dayTicks: [CGFloat]
        if finalDaySpan >= 0 {
            var ticks: [CGFloat] = []
            ticks.reserveCapacity(finalDaySpan + 1)
            for i in 0...finalDaySpan {
                ticks.append(contentPadding + CGFloat(i) * pxPerDay)
            }
            dayTicks = ticks
        } else {
            dayTicks = []
        }

        var axisMarks: [AxisMark] = []
        if finalDaySpan >= 0 {
            axisMarks.reserveCapacity(finalDaySpan / 7 + 2)
        }
        var tick = calendar.startOfWeek(for: origin)
        var tickDay = dayIndex.dayOffset(for: tick)
        if contentPadding + CGFloat(tickDay) * pxPerDay < contentPadding {
            tick = dayIndex.advanceStartOfDay(tick, byDays: 7)
            tickDay += 7
        }
        while tickDay <= finalDaySpan {
            let civil = dayIndex.civilDate(dayOffset: tickDay)
            let shortLabel = "\(civil.month)月\(civil.day)日"
            axisMarks.append(AxisMark(
                x: contentPadding + CGFloat(tickDay) * pxPerDay,
                label: shortLabel,
                yearLabel: "\(civil.year)年\(shortLabel)",
                isYearStart: civil.month == 1,
                date: tick
            ))
            tick = dayIndex.advanceStartOfDay(tick, byDays: 7)
            tickDay += 7
        }
        // 泳道背景补齐到最终宽度
        for i in laneRects.indices {
            laneRects[i].size.width = contentWidth
        }
        let size = CGSize(width: contentWidth, height: max(y + 8, 200))

        var edges: [Edge] = []
        edges.reserveCapacity(links.count + nodeCount)

        // 全部显式关联边（先决依赖 / 共用证据 / 排期冲突 / 关联参考）
        for link in links {
            guard let srcIdx = indexByID[link.sourceNodeID],
                  let dstIdx = indexByID[link.targetNodeID],
                  isPlaced[srcIdx],
                  isPlaced[dstIdx] else { continue }
            let srcRect = placedRect[srcIdx]
            let dstRect = placedRect[dstIdx]
            let from = CGPoint(x: srcRect.maxX, y: srcRect.midY)
            let to = CGPoint(x: dstRect.minX, y: dstRect.midY)
            let isCross = nodes[srcIdx].projectID != nodes[dstIdx].projectID
            let geometry = edgeGeometry(from: from, to: to, crossProject: isCross, detourHeight: cardHeight * 0.5 + 16)
            let touches = relatedNodeIDs.map { $0.contains(link.targetNodeID) && $0.contains(link.sourceNodeID) } ?? true
            edges.append(Edge(
                fromID: link.sourceNodeID,
                toID: link.targetNodeID,
                kind: .dependency,
                linkID: link.id,
                linkKind: link.kind,
                note: link.note.isEmpty ? nil : link.note,
                labelPoint: geometry.midpoint,
                line: geometry.path,
                arrow: arrowHead(at: to),
                bounds: geometry.bounds,
                isCrossProject: isCross,
                touchesSelection: touches))
        }

        // 父子/分支边：父卡下缘（或上缘）→ 子卡上缘（或下缘）的竖向折线，
        // 与横向关联边形成明确区分，一眼能看出从属/分支关系。
        for idx in 0..<nodeCount {
            guard let parentID = nodes[idx].parentID,
                  let parentIdx = indexByID[parentID],
                  let childIdx = indexByID[nodes[idx].id],
                  isPlaced[parentIdx],
                  isPlaced[childIdx] else { continue }
            let parentRect = placedRect[parentIdx]
            let childRect = placedRect[childIdx]
            let childBelow = childRect.minY >= parentRect.maxY - 1
            let start = CGPoint(
                x: parentRect.midX,
                y: childBelow ? parentRect.maxY : parentRect.minY)
            let finish = CGPoint(
                x: childRect.midX,
                y: childBelow ? childRect.minY : childRect.maxY)
            let midY = (start.y + finish.y) / 2
            var line = Path()
            line.move(to: start)
            line.addLine(to: CGPoint(x: start.x, y: midY))
            line.addLine(to: CGPoint(x: finish.x, y: midY))
            line.addLine(to: finish)
            let minX = min(start.x, finish.x)
            let minY = min(start.y, finish.y)
            let bounds = CGRect(
                x: minX,
                y: minY,
                width: max(1, abs(finish.x - start.x)),
                height: max(1, abs(finish.y - start.y))
            )
            let childID = nodes[idx].id
            let touches = relatedNodeIDs.map { $0.contains(childID) && $0.contains(parentID) } ?? true
            edges.append(Edge(
                fromID: parentID,
                toID: childID,
                kind: .parentChild,
                linkID: nil,
                linkKind: nil,
                note: nil,
                labelPoint: nil,
                line: line,
                arrow: verticalArrowHead(at: finish, pointingDown: childBelow),
                bounds: bounds,
                isCrossProject: nodes[parentIdx].projectID != nodes[childIdx].projectID,
                touchesSelection: touches))
        }

        let todayX: CGFloat? = {
            let tx = x(for: today)
            return (tx >= 0 && tx <= contentWidth) ? tx : nil
        }()

        return Result(
            placed: placed,
            edges: edges,
            size: size,
            rawContentWidth: rawContentWidth,
            laneRects: laneRects,
            laneProjectIndices: laneProjectIndices,
            todayX: todayX,
            axisMarks: axisMarks,
            origin: origin,
            dayTicks: dayTicks
        )
    }

    // MARK: - 拓扑层（Kahn O(V + E) 拓扑排序，残留环优雅破环不爆炸）

    /// 前置关系 = 仅 `.dependency` 先决依赖 + 父节点。layer(n) = 0（无前置）或 1 + max(layer(前置))。
    static func computeLayers(nodes: [Node], links: [NodeLink] = []) -> [UUID: Int] {
        let count = nodes.count
        guard count > 0 else { return [:] }
        var indexByID: [UUID: Int] = [:]
        indexByID.reserveCapacity(count)
        for idx in 0..<count where indexByID[nodes[idx].id] == nil {
            indexByID[nodes[idx].id] = idx
        }
        let layers = computeLayersDense(nodes: nodes, links: links, indexByID: indexByID)
        var result: [UUID: Int] = [:]
        result.reserveCapacity(indexByID.count)
        for (id, idx) in indexByID {
            result[id] = layers[idx]
        }
        return result
    }

    private static func computeLayersDense(
        nodes: [Node],
        links: [NodeLink],
        indexByID: [UUID: Int]
    ) -> [Int] {
        let count = nodes.count
        guard count > 0 else { return [] }

        var adj = [[Int]](repeating: [], count: count)
        var inDegree = [Int](repeating: 0, count: count)

        for link in links where link.kind == .dependency {
            guard let u = indexByID[link.sourceNodeID],
                  let v = indexByID[link.targetNodeID],
                  u != v else { continue }
            adj[u].append(v)
            inDegree[v] += 1
        }
        for idx in 0..<count {
            guard let parentID = nodes[idx].parentID,
                  let u = indexByID[parentID],
                  let v = indexByID[nodes[idx].id],
                  u != v else { continue }
            adj[u].append(v)
            inDegree[v] += 1
        }

        var layer = [Int](repeating: 0, count: count)
        var queue: [Int] = []
        queue.reserveCapacity(count)
        for i in 0..<count where inDegree[i] == 0 {
            queue.append(i)
        }

        var head = 0
        while head < queue.count {
            let u = queue[head]
            head += 1
            let nextLayer = layer[u] + 1
            for v in adj[u] {
                if nextLayer > layer[v] {
                    layer[v] = nextLayer
                }
                inDegree[v] -= 1
                if inDegree[v] == 0 {
                    queue.append(v)
                }
            }
        }

        // 防环兜底：残留环节点逐个单次破环推进，保证 O(V + E) 且不发生层级爆炸。
        if head < count {
            var scanCursor = 0
            while head < count {
                var seed: Int?
                while scanCursor < count {
                    if inDegree[scanCursor] > 0 {
                        seed = scanCursor
                        scanCursor += 1
                        break
                    }
                    scanCursor += 1
                }
                guard let start = seed else { break }
                inDegree[start] = 0
                queue.append(start)
                while head < queue.count {
                    let u = queue[head]
                    head += 1
                    let nextLayer = layer[u] + 1
                    for v in adj[u] where inDegree[v] > 0 {
                        if nextLayer > layer[v] {
                            layer[v] = nextLayer
                        }
                        inDegree[v] -= 1
                        if inDegree[v] == 0 {
                            queue.append(v)
                        }
                    }
                }
            }
        }

        return layer
    }

    // MARK: - DFS 顺序（父在前、子紧随，保证同族卡片在打包时彼此靠近）

    static func dfsOrder(_ projectNodes: [Node]) -> [Node] {
        var ids = Set<UUID>()
        ids.reserveCapacity(projectNodes.count)
        for node in projectNodes { ids.insert(node.id) }

        @inline(__always)
        func comesBefore(_ lhs: Node, _ rhs: Node) -> Bool {
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            if lhs.end != rhs.end { return lhs.end < rhs.end }
            return lhs.title < rhs.title
        }

        var childrenOf: [UUID: [Node]] = [:]
        var roots: [Node] = []
        roots.reserveCapacity(projectNodes.count)
        for node in projectNodes {
            if let parentID = node.parentID, ids.contains(parentID) {
                childrenOf[parentID, default: []].append(node)
            } else {
                roots.append(node)
            }
        }
        roots.sort(by: comesBefore)

        var out: [Node] = []
        out.reserveCapacity(projectNodes.count)
        var visited: Set<UUID> = []
        visited.reserveCapacity(projectNodes.count)
        func visit(_ node: Node) {
            guard visited.insert(node.id).inserted else { return }
            out.append(node)
            if var children = childrenOf[node.id] {
                if children.count > 1 {
                    children.sort(by: comesBefore)
                }
                for child in children {
                    visit(child)
                }
            }
        }
        for root in roots { visit(root) }
        if visited.count < projectNodes.count {
            for node in projectNodes.sorted(by: comesBefore) where !visited.contains(node.id) {
                out.append(node)
            }
        }
        return out
    }

    // MARK: - 边线形状与几何中点

    /// 计算边线路径、几何中点与保守包围盒（供交点标注胶囊锚定与滚动帧 O(1) 视口裁剪）。
    /// 每条边均保证从目标左缘水平向右切入，与 `arrowHead(at: to)` 完全贴合：
    /// - 正向且水平跨度 ≥ 32pt：跨项目用三次贝塞尔曲线（中点 B(0.5)），同项目用直角折线 smoothStep；
    /// - 逆向或同列（`to.x < from.x + 32`）：经中间水平走廊绕行，末尾自 `(to.x - lead, to.y)` 水平切入 `to`，
    ///   中点落在泳道间水平走廊正中，避免遮挡卡片或泳道头。
    static func edgeGeometry(
        from: CGPoint,
        to: CGPoint,
        crossProject: Bool,
        detourHeight: CGFloat = 20
    ) -> (path: Path, midpoint: CGPoint, bounds: CGRect) {
        var path = Path()
        if to.x >= from.x + 32 {
            if crossProject {
                let dx = max(44, (to.x - from.x) * 0.48)
                let c1 = CGPoint(x: from.x + dx, y: from.y)
                let c2 = CGPoint(x: to.x - dx, y: to.y)
                path.move(to: from)
                path.addCurve(to: to, control1: c1, control2: c2)
                let midpoint = CGPoint(
                    x: (from.x + 3 * c1.x + 3 * c2.x + to.x) / 8,
                    y: (from.y + 3 * c1.y + 3 * c2.y + to.y) / 8
                )
                let minX = min(min(from.x, to.x), min(c1.x, c2.x))
                let maxX = max(max(from.x, to.x), max(c1.x, c2.x))
                let minY = min(from.y, to.y)
                let maxY = max(from.y, to.y)
                let bounds = CGRect(x: minX, y: minY, width: max(1, maxX - minX), height: max(1, maxY - minY))
                return (path, midpoint, bounds)
            } else {
                let midX = (from.x + to.x) / 2
                path.move(to: from)
                path.addLine(to: CGPoint(x: midX, y: from.y))
                path.addLine(to: CGPoint(x: midX, y: to.y))
                path.addLine(to: to)
                let minX = min(from.x, to.x)
                let maxX = max(from.x, to.x)
                let minY = min(from.y, to.y)
                let maxY = max(from.y, to.y)
                let bounds = CGRect(x: minX, y: minY, width: max(1, maxX - minX), height: max(1, maxY - minY))
                return (path, CGPoint(x: midX, y: (from.y + to.y) / 2), bounds)
            }
        } else {
            let lead: CGFloat = 20
            let exitX = from.x + lead
            let entryX = to.x - lead
            let midY: CGFloat = abs(from.y - to.y) >= 40 ? (from.y + to.y) / 2 : from.y + detourHeight
            let p1 = CGPoint(x: exitX, y: from.y)
            let p2 = CGPoint(x: exitX, y: midY)
            let p3 = CGPoint(x: entryX, y: midY)
            let p4 = CGPoint(x: entryX, y: to.y)
            let cornerRadius = min(
                6,
                lead * 0.4,
                abs(exitX - entryX) * 0.45,
                abs(midY - from.y) * 0.45,
                abs(to.y - midY) * 0.45
            )
            path.move(to: from)
            if cornerRadius >= 1 {
                path.addArc(tangent1End: p1, tangent2End: p2, radius: cornerRadius)
                path.addArc(tangent1End: p2, tangent2End: p3, radius: cornerRadius)
                path.addArc(tangent1End: p3, tangent2End: p4, radius: cornerRadius)
                path.addArc(tangent1End: p4, tangent2End: to, radius: cornerRadius)
                path.addLine(to: to)
            } else {
                path.addLine(to: p1)
                path.addLine(to: p2)
                path.addLine(to: p3)
                path.addLine(to: p4)
                path.addLine(to: to)
            }
            let minX = min(entryX, from.x)
            let maxX = max(exitX, to.x)
            let minY = min(from.y, min(midY, to.y))
            let maxY = max(from.y, max(midY, to.y))
            let bounds = CGRect(x: minX, y: minY, width: max(1, maxX - minX), height: max(1, maxY - minY))
            return (path, CGPoint(x: (exitX + entryX) / 2, y: midY), bounds)
        }
    }

    /// 横向箭头：尖端在目标左缘、从左向右指向目标的闭合三角形（基底在目标外侧 `tip.x - size`，绝不被卡片/条形遮挡）。
    static func arrowHead(at tip: CGPoint, size: CGFloat = 10) -> Path {
        var path = Path()
        path.move(to: tip)
        path.addLine(to: CGPoint(x: tip.x - size, y: tip.y - size * 0.5))
        path.addLine(to: CGPoint(x: tip.x - size, y: tip.y + size * 0.5))
        path.closeSubpath()
        return path
    }

    /// 竖向箭头（父子边用）：尖端在子卡边缘，朝向子卡。
    static func verticalArrowHead(at tip: CGPoint, pointingDown: Bool, size: CGFloat = 10) -> Path {
        var path = Path()
        let dir: CGFloat = pointingDown ? -1 : 1 // 基底在尖端反方向
        path.move(to: tip)
        path.addLine(to: CGPoint(x: tip.x - size * 0.5, y: tip.y + dir * size))
        path.addLine(to: CGPoint(x: tip.x + size * 0.5, y: tip.y + dir * size))
        path.closeSubpath()
        return path
    }
}
