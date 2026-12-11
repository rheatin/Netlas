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
        let isCrossProject: Bool
        /// 与选中节点是否相关（无关的边在选中时变暗，借鉴 MS Project）
        var touchesSelection: Bool = false
    }

    struct Result {
        let placed: [PlacedNode]
        let edges: [Edge]
        let size: CGSize
        /// 每个泳道的背景 rect（含标签行）
        let laneRects: [CGRect]
        /// 与 laneRects 平行：该泳道对应的 projects 下标（空项目会被跳过）
        let laneProjectIndices: [Int]
        /// 今天线的 x 坐标（相对内容原点），若超出范围为 nil
        let todayX: CGFloat?
        /// 时间轴刻度（每周一的 x 与标签）
        let axisMarks: [(x: CGFloat, label: String, date: Date)]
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
        today: Date = Date()
    ) -> Result {
        let calendar = Calendar.current
        guard let minStart = nodes.map(\.start).min(),
              let maxEnd = nodes.map(\.end).max()
        else {
            return Result(
                placed: [],
                edges: [],
                size: CGSize(width: 400, height: 200),
                laneRects: [],
                laneProjectIndices: [],
                todayX: nil,
                axisMarks: [],
                origin: calendar.startOfDay(for: today),
                dayTicks: []
            )
        }
        let origin = calendar.date(byAdding: .day, value: -2, to: calendar.startOfDay(for: minStart))!
        let end = calendar.date(byAdding: .day, value: 3, to: calendar.startOfDay(for: maxEnd))!
        let totalDays = max(1, calendar.dateComponents([.day], from: origin, to: end).day ?? 1)
        let timeContentWidth = contentPadding + CGFloat(totalDays) * pxPerDay + contentPadding

        func x(for date: Date) -> CGFloat {
            let days = calendar.dateComponents([.day], from: origin, to: calendar.startOfDay(for: date)).day ?? 0
            return contentPadding + CGFloat(days) * pxPerDay
        }

        let layerOf = computeLayers(nodes: nodes, links: links)

        // 每日刻度（供视图层画日网格线，密度由视图按 pxPerDay 决定）
        var dayTicks: [CGFloat] = []
        var dayCursor = origin
        while dayCursor <= end {
            dayTicks.append(x(for: dayCursor))
            dayCursor = calendar.date(byAdding: .day, value: 1, to: dayCursor)!
        }

        // 时间轴刻度：origin 所在周的周一起，每周一个刻度
        var axisMarks: [(x: CGFloat, label: String, date: Date)] = []
        var tick = startOfWeek(origin)
        if x(for: tick) < contentPadding { tick = calendar.date(byAdding: .day, value: 7, to: tick)! }
        while tick <= end {
            axisMarks.append((
                x: x(for: tick),
                label: DateFormats.weekday.string(from: tick),
                date: tick
            ))
            tick = calendar.date(byAdding: .day, value: 7, to: tick)!
        }

        var placed: [PlacedNode] = []
        var laneRects: [CGRect] = []
        var laneProjectIndices: [Int] = []
        var y: CGFloat = axisHeight

        for (laneIndex, project) in projects.enumerated() {
            let laneNodes = nodes.filter { $0.projectID == project.id }
            guard !laneNodes.isEmpty else { continue }
            let ordered = dfsOrder(laneNodes)

            // 子行打包：每行记录已占用的最右端与行高
            var subRows: [(lastMaxX: CGFloat, height: CGFloat)] = []
            var items: [(node: Node, rect: CGRect, subRow: Int)] = []
            for node in ordered {
                let w = node.isMilestone ? milestoneWidth : cardWidth
                let h = node.isMilestone ? milestoneHeight : cardHeight
                let layerX = contentPadding + CGFloat(layerOf[node.id] ?? 0) * layerStride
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
                items.append((node, CGRect(x: finalX, y: 0, width: w, height: h), rowIndex))
            }

            // 子行 y 累加
            var subRowY: [CGFloat] = []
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
                placed.append(PlacedNode(node: item.node, rect: r, laneIndex: laneIndex))
            }
            y += laneHeight + 22
        }

        // 内容宽度取时间跨度与最右卡片的较大者，保证最右节点完整可达
        let maxCardX = placed.map(\.rect.maxX).max() ?? 0
        let contentWidth = max(timeContentWidth, maxCardX + contentPadding + 24)
        // 泳道背景补齐到最终宽度
        laneRects = laneRects.map { CGRect(x: $0.minX, y: $0.minY, width: contentWidth, height: $0.height) }
        let size = CGSize(width: contentWidth, height: max(y + 8, 200))
        let byID: [UUID: PlacedNode] = Dictionary(uniqueKeysWithValues: placed.map { ($0.node.id, $0) })

        var edges: [Edge] = []

        // 全部显式关联边（先决依赖 / 共用证据 / 排期冲突 / 关联参考）
        for link in links {
            guard let source = byID[link.sourceNodeID],
                  let target = byID[link.targetNodeID] else { continue }
            let from = CGPoint(x: source.rect.maxX, y: source.rect.midY)
            let to = CGPoint(x: target.rect.minX, y: target.rect.midY)
            let isCross = source.node.projectID != target.node.projectID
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
                isCrossProject: isCross,
                touchesSelection: touches))
        }

        // 父子/分支边：父卡下缘（或上缘）→ 子卡上缘（或下缘）的竖向折线，
        // 与横向关联边形成明确区分，一眼能看出从属/分支关系。
        for node in nodes {
            guard let parentID = node.parentID,
                  let parent = byID[parentID],
                  let child = byID[node.id] else { continue }
            let childBelow = child.rect.minY >= parent.rect.maxY - 1
            let start = CGPoint(
                x: parent.rect.midX,
                y: childBelow ? parent.rect.maxY : parent.rect.minY)
            let finish = CGPoint(
                x: child.rect.midX,
                y: childBelow ? child.rect.minY : child.rect.maxY)
            let midY = (start.y + finish.y) / 2
            var line = Path()
            line.move(to: start)
            line.addLine(to: CGPoint(x: start.x, y: midY))
            line.addLine(to: CGPoint(x: finish.x, y: midY))
            line.addLine(to: finish)
            let touches = relatedNodeIDs.map { $0.contains(node.id) && $0.contains(parentID) } ?? true
            edges.append(Edge(
                fromID: parentID,
                toID: node.id,
                kind: .parentChild,
                linkID: nil,
                linkKind: nil,
                note: nil,
                labelPoint: nil,
                line: line,
                arrow: verticalArrowHead(at: finish, pointingDown: childBelow),
                isCrossProject: parent.node.projectID != child.node.projectID,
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
            laneRects: laneRects,
            laneProjectIndices: laneProjectIndices,
            todayX: todayX,
            axisMarks: axisMarks,
            origin: origin,
            dayTicks: dayTicks
        )
    }

    // MARK: - 拓扑层（长路径分层，迭代到稳定，天然防环）

    /// 前置关系 = 仅 `.dependency` 先决依赖 + 父节点。layer(n) = 0（无前置）或 1 + max(layer(前置))。
    static func computeLayers(nodes: [Node], links: [NodeLink] = []) -> [UUID: Int] {
        let ids = Set(nodes.map(\.id))
        var layer: [UUID: Int] = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, 0) })
        let depsByTarget: [UUID: [UUID]] = Dictionary(
            grouping: links.filter { $0.kind == .dependency && ids.contains($0.sourceNodeID) && ids.contains($0.targetNodeID) },
            by: \.targetNodeID
        ).mapValues { $0.map(\.sourceNodeID) }
        func predecessors(of node: Node) -> [UUID] {
            var result = depsByTarget[node.id] ?? []
            if let parent = node.parentID, ids.contains(parent) { result.append(parent) }
            return result
        }
        for _ in 0..<max(nodes.count, 1) {
            var changed = false
            for node in nodes {
                for pre in predecessors(of: node) {
                    let want = (layer[pre] ?? 0) + 1
                    if want > (layer[node.id] ?? 0) {
                        layer[node.id] = want
                        changed = true
                    }
                }
            }
            if !changed { break }
        }
        return layer
    }

    // MARK: - DFS 顺序（父在前、子紧随，保证同族卡片在打包时彼此靠近）

    static func dfsOrder(_ projectNodes: [Node]) -> [Node] {
        let ids = Set(projectNodes.map(\.id))
        func key(_ n: Node) -> (Date, Date, String) { (n.start, n.end, n.title) }
        let childrenOf = Dictionary(grouping: projectNodes.filter { $0.parentID != nil && ids.contains($0.parentID!) }) { $0.parentID! }
        let roots = projectNodes
            .filter { $0.parentID == nil || !ids.contains($0.parentID!) }
            .sorted { key($0) < key($1) }
        var out: [Node] = []
        var visited: Set<UUID> = []
        func visit(_ node: Node) {
            guard visited.insert(node.id).inserted else { return }
            out.append(node)
            for child in (childrenOf[node.id] ?? []).sorted(by: { key($0) < key($1) }) {
                visit(child)
            }
        }
        for root in roots { visit(root) }
        // 防环兜底：未访问到的按时间序补在末尾
        for node in projectNodes.sorted(by: { key($0) < key($1) }) where !visited.contains(node.id) {
            out.append(node)
        }
        return out
    }

    // MARK: - 边线形状与几何中点

    /// 计算边线路径及其几何中点（供交点标注胶囊锚定）。
    /// 每条边均保证从目标左缘水平向右切入，与 `arrowHead(at: to)` 完全贴合：
    /// - 正向且水平跨度 ≥ 32pt：跨项目用三次贝塞尔曲线（中点 B(0.5)），同项目用直角折线 smoothStep；
    /// - 逆向或同列（`to.x < from.x + 32`）：经中间水平走廊绕行，末尾自 `(to.x - lead, to.y)` 水平切入 `to`，
    ///   中点落在泳道间水平走廊正中，避免遮挡卡片或泳道头。
    static func edgeGeometry(
        from: CGPoint,
        to: CGPoint,
        crossProject: Bool,
        detourHeight: CGFloat = 20
    ) -> (path: Path, midpoint: CGPoint) {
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
                return (path, midpoint)
            } else {
                let midX = (from.x + to.x) / 2
                path.move(to: from)
                path.addLine(to: CGPoint(x: midX, y: from.y))
                path.addLine(to: CGPoint(x: midX, y: to.y))
                path.addLine(to: to)
                return (path, CGPoint(x: midX, y: (from.y + to.y) / 2))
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
            return (path, CGPoint(x: (exitX + entryX) / 2, y: midY))
        }
    }

    /// 便捷入口：仅返回边线路径。
    static func edgeLine(from: CGPoint, to: CGPoint, crossProject: Bool) -> Path {
        edgeGeometry(from: from, to: to, crossProject: crossProject).path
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

    /// 给定日期所在周的周一
    static func startOfWeek(_ date: Date) -> Date {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: date)
        let weekday = calendar.component(.weekday, from: start) // 1=周日
        let daysFromMonday = (weekday + 5) % 7
        return calendar.date(byAdding: .day, value: -daysFromMonday, to: start)!
    }
}
