import Foundation
import SwiftUI

/// 布局后已定位的关系卡片。
struct PlacedRelationItem: Identifiable {
    var id: UUID { item.id }
    let item: RelationItem
    let rect: CGRect
}

/// 布局后已布线的关系边（包含 SwiftUI Path 与用于几何验证的折线近似分段）。
struct RoutedRelationEdge: Identifiable {
    var id: String { edge.id }
    let edge: RelationEdge
    let line: Path
    let arrow: Path
    let labelPoint: CGPoint
    let segments: [(CGPoint, CGPoint)]
}

/// 关系图谱布局结果。
struct RelationLayoutResult {
    let placed: [PlacedRelationItem]
    let edges: [RoutedRelationEdge]
    let size: CGSize
    let centerPoint: CGPoint
}

/// 共享几何常量与路径/箭头辅助函数。
enum RelationLayoutMetrics {
    static let centerCardSize = CGSize(width: 244, height: 96)
    static let neighborCardSize = CGSize(width: 216, height: 84)
    static let canvasPadding: CGFloat = 48

    static func cardSize(for item: RelationItem) -> CGSize {
        item.hop == 0 ? centerCardSize : neighborCardSize
    }

    /// 射线 `(from -> to)` 与矩形 `rect` 边界的交点（假设 `from` 在 `rect` 内）。
    static func rectBorderAnchor(from rect: CGRect, toward target: CGPoint) -> CGPoint {
        let cx = rect.midX
        let cy = rect.midY
        let dx = target.x - cx
        let dy = target.y - cy
        if abs(dx) < 0.001 && abs(dy) < 0.001 {
            return CGPoint(x: rect.maxX, y: cy)
        }
        let hw = rect.width * 0.5
        let hh = rect.height * 0.5
        let tx = abs(dx) > 0.001 ? hw / abs(dx) : CGFloat.greatestFiniteMagnitude
        let ty = abs(dy) > 0.001 ? hh / abs(dy) : CGFloat.greatestFiniteMagnitude
        let t = min(tx, ty)
        return CGPoint(x: cx + dx * t, y: cy + dy * t)
    }

    /// 沿方向向量 `(from -> tip)` 绘制实心闭合箭头，尖端精确落于 `tip`。
    static func orientedArrow(at tip: CGPoint, from prev: CGPoint, length: CGFloat = 10, halfWidth: CGFloat = 4.5) -> Path {
        let dx = tip.x - prev.x
        let dy = tip.y - prev.y
        let dist = hypot(dx, dy)
        guard dist > 0.001 else { return Path() }
        let ux = dx / dist
        let uy = dy / dist
        let bx = tip.x - ux * length
        let by = tip.y - uy * length
        let nx = -uy * halfWidth
        let ny = ux * halfWidth

        var path = Path()
        path.move(to: tip)
        path.addLine(to: CGPoint(x: bx + nx, y: by + ny))
        path.addLine(to: CGPoint(x: bx - nx, y: by - ny))
        path.closeSubpath()
        return path
    }

    /// 将三次贝塞尔曲线采样为折线段集合（用于几何相交/穿卡指标精确计算）。
    static func sampleCubic(
        p0: CGPoint,
        c1: CGPoint,
        c2: CGPoint,
        p3: CGPoint,
        steps: Int = 12
    ) -> [(CGPoint, CGPoint)] {
        let count = max(2, steps)
        var pts: [CGPoint] = []
        pts.reserveCapacity(count + 1)
        for i in 0...count {
            let t = CGFloat(i) / CGFloat(count)
            let mt = 1 - t
            let mt2 = mt * mt
            let t2 = t * t
            let x = mt2 * mt * p0.x + 3 * mt2 * t * c1.x + 3 * mt * t2 * c2.x + t2 * t * p3.x
            let y = mt2 * mt * p0.y + 3 * mt2 * t * c1.y + 3 * mt * t2 * c2.y + t2 * t * p3.y
            pts.append(CGPoint(x: x, y: y))
        }
        var segs: [(CGPoint, CGPoint)] = []
        segs.reserveCapacity(count)
        for i in 0..<count {
            segs.append((pts[i], pts[i + 1]))
        }
        return segs
    }

    /// 将二次贝塞尔曲线采样为折线段集合。
    static func sampleQuadratic(
        p0: CGPoint,
        control: CGPoint,
        p2: CGPoint,
        steps: Int = 10
    ) -> [(CGPoint, CGPoint)] {
        let count = max(2, steps)
        var pts: [CGPoint] = []
        pts.reserveCapacity(count + 1)
        for i in 0...count {
            let t = CGFloat(i) / CGFloat(count)
            let mt = 1 - t
            let x = mt * mt * p0.x + 2 * mt * t * control.x + t * t * p2.x
            let y = mt * mt * p0.y + 2 * mt * t * control.y + t * t * p2.y
            pts.append(CGPoint(x: x, y: y))
        }
        var segs: [(CGPoint, CGPoint)] = []
        segs.reserveCapacity(count)
        for i in 0..<count {
            segs.append((pts[i], pts[i + 1]))
        }
        return segs
    }

    /// 将折线控制点转为圆角路径与精确分段。
    static func polylinePathAndSegments(points: [CGPoint]) -> (path: Path, segments: [(CGPoint, CGPoint)], midpoint: CGPoint) {
        guard points.count >= 2 else {
            return (Path(), [], points.first ?? .zero)
        }
        var path = Path()
        path.move(to: points[0])
        var segs: [(CGPoint, CGPoint)] = []
        segs.reserveCapacity(points.count - 1)
        var totalLen: CGFloat = 0
        for i in 0..<(points.count - 1) {
            let a = points[i]
            let b = points[i + 1]
            path.addLine(to: b)
            segs.append((a, b))
            totalLen += hypot(b.x - a.x, b.y - a.y)
        }

        // 按弧长一半取几何中点
        let halfLen = totalLen * 0.5
        var acc: CGFloat = 0
        var midpoint = points[points.count / 2]
        for (a, b) in segs {
            let segLen = hypot(b.x - a.x, b.y - a.y)
            if acc + segLen >= halfLen && segLen > 0.001 {
                let ratio = (halfLen - acc) / segLen
                midpoint = CGPoint(x: a.x + (b.x - a.x) * ratio, y: a.y + (b.y - a.y) * ratio)
                break
            }
            acc += segLen
        }
        return (path, segs, midpoint)
    }
}

// MARK: - Prototype A: Concentric Radial Ego-Graph

/// 原型 A：同心椭圆径向自我中心图（Radial Ego-Graph）。
/// - 中心焦点卡片居中；
/// - 每一跳都拥有独立同心环，Hop-1 均匀分布，Hop-2+ 围绕父节点角向聚簇；
/// - 确定性 AABB 分离迭代确保严格 0 重叠。
enum RadialRelationLayout {
    static let minCardMargin: CGFloat = 18

    static func compute(subgraph: RelationSubgraph) -> RelationLayoutResult {
        guard !subgraph.items.isEmpty else {
            return RelationLayoutResult(
                placed: [],
                edges: [],
                size: CGSize(width: 480, height: 320),
                centerPoint: CGPoint(x: 240, y: 160)
            )
        }

        let centerItem = subgraph.items.first(where: { $0.id == subgraph.centerID }) ?? subgraph.items[0]
        let nw = RelationLayoutMetrics.neighborCardSize.width
        let nh = RelationLayoutMetrics.neighborCardSize.height
        let cw = RelationLayoutMetrics.centerCardSize.width
        let ch = RelationLayoutMetrics.centerCardSize.height

        var angleOf: [UUID: CGFloat] = [centerItem.id: 0]
        var centers: [UUID: CGPoint] = [centerItem.id: .zero]
        let levels = Set(subgraph.items.filter { $0.hop > 0 }.map(\.hop)).sorted()
        var prevRx: CGFloat = 0
        var prevRy: CGFloat = 0

        for hop in levels {
            let hopItems: [RelationItem]
            if hop == 1 {
                hopItems = orderedHop1(subgraph.items.filter { $0.hop == 1 })
            } else {
                hopItems = subgraph.items.filter { $0.hop == hop }
            }
            guard !hopItems.isEmpty else { continue }

            let count = hopItems.count
            let baseRx: CGFloat = hop == 1
                ? cw * 0.5 + nw * 0.5 + 84
                : prevRx + nw + 78
            let baseRy: CGFloat = hop == 1
                ? ch * 0.5 + nh * 0.5 + 88
                : prevRy + nh + 82
            let perimRx = CGFloat(count) * (nw + minCardMargin) / (2 * .pi) * 0.72
            let perimRy = CGFloat(count) * (nh + minCardMargin) / (2 * .pi) * 1.18
            let rx = max(baseRx, perimRx)
            let ry = max(baseRy, perimRy, rx * 0.62)

            if hop == 1 {
                let step = (2 * CGFloat.pi) / CGFloat(count)
                let startAngle: CGFloat = -.pi * 0.25
                for (idx, item) in hopItems.enumerated() {
                    let theta = startAngle + CGFloat(idx) * step
                    angleOf[item.id] = theta
                    centers[item.id] = CGPoint(x: cos(theta) * rx, y: sin(theta) * ry)
                }
            } else {
                let grouped = Dictionary(grouping: hopItems, by: { $0.parentHopItemID ?? centerItem.id })
                var desiredAngles: [(item: RelationItem, theta: CGFloat)] = []
                desiredAngles.reserveCapacity(count)

                let sortedParentIDs = grouped.keys.sorted { lhs, rhs in
                    let la = normalizeAngle(angleOf[lhs] ?? 0)
                    let ra = normalizeAngle(angleOf[rhs] ?? 0)
                    if abs(la - ra) > 0.0001 { return la < ra }
                    return lhs.uuidString < rhs.uuidString
                }

                let baseSubSpread: CGFloat = min(0.32, (2 * CGFloat.pi) / CGFloat(max(count, 4)) * 0.75)
                for pid in sortedParentIDs {
                    let children = (grouped[pid] ?? []).sorted { $0.id.uuidString < $1.id.uuidString }
                    let parentTheta = normalizeAngle(angleOf[pid] ?? 0)
                    for (i, child) in children.enumerated() {
                        let offset = (CGFloat(i) - CGFloat(children.count - 1) * 0.5) * baseSubSpread
                        desiredAngles.append((child, normalizeAngle(parentTheta + offset)))
                    }
                }

                desiredAngles.sort { $0.theta < $1.theta }
                let minGapAngle = (2 * CGFloat.pi) / CGFloat(max(count, 1)) * 0.82
                var angles = desiredAngles.map(\.theta)
                if angles.count > 1 {
                    for _ in 0..<24 {
                        var changed = false
                        for i in 0..<angles.count {
                            let nextIdx = (i + 1) % angles.count
                            var diff = angles[nextIdx] - angles[i]
                            if nextIdx == 0 { diff += 2 * .pi }
                            if diff < minGapAngle {
                                let push = (minGapAngle - diff) * 0.5
                                angles[i] = normalizeAngle(angles[i] - push)
                                angles[nextIdx] = normalizeAngle(angles[nextIdx] + push)
                                changed = true
                            }
                        }
                        if !changed { break }
                    }
                }

                for (idx, entry) in desiredAngles.enumerated() {
                    let theta = angles[idx]
                    angleOf[entry.item.id] = theta
                    centers[entry.item.id] = CGPoint(x: cos(theta) * rx, y: sin(theta) * ry)
                }
            }

            prevRx = rx
            prevRy = ry
        }

        // 构造初始矩形并执行确定性 AABB 分离迭代，严格保证 0 重叠
        var workingItems: [(item: RelationItem, rect: CGRect)] = subgraph.items.map { item in
            let size = RelationLayoutMetrics.cardSize(for: item)
            let point = centers[item.id] ?? .zero
            return (
                item,
                CGRect(
                    x: point.x - size.width * 0.5,
                    y: point.y - size.height * 0.5,
                    width: size.width,
                    height: size.height
                )
            )
        }

        resolveAABBOverlaps(&workingItems, centerID: centerItem.id, margin: minCardMargin)

        // 平移到正坐标空间并计算画布尺寸
        let pad = RelationLayoutMetrics.canvasPadding
        let minX = workingItems.map(\.rect.minX).min() ?? 0
        let minY = workingItems.map(\.rect.minY).min() ?? 0
        let shiftX = pad - minX
        let shiftY = pad - minY

        let placed: [PlacedRelationItem] = workingItems.map { entry in
            PlacedRelationItem(
                item: entry.item,
                rect: entry.rect.offsetBy(dx: shiftX, dy: shiftY)
            )
        }
        let maxX = placed.map(\.rect.maxX).max() ?? pad
        let maxY = placed.map(\.rect.maxY).max() ?? pad
        let canvasSize = CGSize(width: max(maxX + pad, 480), height: max(maxY + pad, 320))

        let placedByID = Dictionary(uniqueKeysWithValues: placed.map { ($0.id, $0) })
        let centerRect = placedByID[centerItem.id]?.rect ?? CGRect(
            x: canvasSize.width * 0.5,
            y: canvasSize.height * 0.5,
            width: cw,
            height: ch
        )
        let centerPoint = CGPoint(x: centerRect.midX, y: centerRect.midY)

        // 路由边线：径向直连（父子/中心直连）+ 跨弦轻度外拱二次贝塞尔曲线
        var routedEdges: [RoutedRelationEdge] = []
        routedEdges.reserveCapacity(subgraph.edges.count)

        for edge in subgraph.edges {
            guard let src = placedByID[edge.sourceID],
                  let dst = placedByID[edge.targetID] else { continue }
            let srcCenter = CGPoint(x: src.rect.midX, y: src.rect.midY)
            let dstCenter = CGPoint(x: dst.rect.midX, y: dst.rect.midY)

            let start = RelationLayoutMetrics.rectBorderAnchor(from: src.rect, toward: dstCenter)
            let end = RelationLayoutMetrics.rectBorderAnchor(from: dst.rect, toward: srcCenter)

            let isRadialSpoke =
                src.item.hop == 0 || dst.item.hop == 0 ||
                dst.item.parentHopItemID == src.id || src.item.parentHopItemID == dst.id

            let line: Path
            let segments: [(CGPoint, CGPoint)]
            let labelPoint: CGPoint
            let arrowPrev: CGPoint

            if isRadialSpoke {
                var p = Path()
                p.move(to: start)
                p.addLine(to: end)
                line = p
                segments = [(start, end)]
                labelPoint = CGPoint(x: (start.x + end.x) * 0.5, y: (start.y + end.y) * 0.5)
                arrowPrev = start
            } else {
                // 同环或跨父节点弦边：向远离中心点方向适度外拱，减少穿过中心区
                let mid = CGPoint(x: (start.x + end.x) * 0.5, y: (start.y + end.y) * 0.5)
                let dx = end.x - start.x
                let dy = end.y - start.y
                let dist = max(1, hypot(dx, dy))
                var nx = -dy / dist
                var ny = dx / dist
                let outX = mid.x - centerPoint.x
                let outY = mid.y - centerPoint.y
                if nx * outX + ny * outY < 0 {
                    nx = -nx
                    ny = -ny
                }
                let bow = min(56, max(22, dist * 0.16))
                let ctrl = CGPoint(x: mid.x + nx * bow, y: mid.y + ny * bow)

                var p = Path()
                p.move(to: start)
                p.addQuadCurve(to: end, control: ctrl)
                line = p
                segments = RelationLayoutMetrics.sampleQuadratic(p0: start, control: ctrl, p2: end, steps: 10)
                labelPoint = CGPoint(
                    x: 0.25 * start.x + 0.5 * ctrl.x + 0.25 * end.x,
                    y: 0.25 * start.y + 0.5 * ctrl.y + 0.25 * end.y
                )
                arrowPrev = segments.last?.0 ?? ctrl
            }

            let arrow = RelationLayoutMetrics.orientedArrow(at: end, from: arrowPrev)
            routedEdges.append(RoutedRelationEdge(
                edge: edge,
                line: line,
                arrow: arrow,
                labelPoint: labelPoint,
                segments: segments
            ))
        }

        return RelationLayoutResult(
            placed: placed,
            edges: routedEdges,
            size: canvasSize,
            centerPoint: centerPoint
        )
    }

    private static func orderedHop1(_ items: [RelationItem]) -> [RelationItem] {
        // 顺时针分区：downstream（右侧）→ lateral（下方）→ upstream（左侧）
        func sector(_ side: RelationSide) -> Int {
            switch side {
            case .downstream: return 0
            case .lateral: return 1
            case .upstream: return 2
            case .center: return 3
            }
        }
        return items.sorted { lhs, rhs in
            let ls = sector(lhs.side)
            let rs = sector(rhs.side)
            if ls != rs { return ls < rs }
            if lhs.yearLabel != rhs.yearLabel { return lhs.yearLabel < rhs.yearLabel }
            if lhs.title != rhs.title { return lhs.title < rhs.title }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    private static func normalizeAngle(_ angle: CGFloat) -> CGFloat {
        let twoPi = 2 * CGFloat.pi
        var a = angle.truncatingRemainder(dividingBy: twoPi)
        if a < 0 { a += twoPi }
        return a
    }

    private static func resolveAABBOverlaps(
        _ items: inout [(item: RelationItem, rect: CGRect)],
        centerID: UUID,
        margin: CGFloat
    ) {
        let halfPad = margin * 0.5
        let maxIterations = 120

        for _ in 0..<maxIterations {
            var moved = false
            for i in 0..<items.count {
                for j in (i + 1)..<items.count {
                    let ri = items[i].rect.insetBy(dx: -halfPad, dy: -halfPad)
                    let rj = items[j].rect.insetBy(dx: -halfPad, dy: -halfPad)
                    guard ri.intersects(rj) else { continue }

                    let overlapX = min(ri.maxX, rj.maxX) - max(ri.minX, rj.minX)
                    let overlapY = min(ri.maxY, rj.maxY) - max(ri.minY, rj.minY)
                    guard overlapX > 0.01 && overlapY > 0.01 else { continue }

                    moved = true
                    let dxCenter = items[j].rect.midX - items[i].rect.midX
                    let dyCenter = items[j].rect.midY - items[i].rect.midY

                    let pushX: CGFloat
                    let pushY: CGFloat
                    if overlapX < overlapY {
                        let sign: CGFloat = dxCenter >= 0 ? 1 : -1
                        pushX = sign * (overlapX + 0.5)
                        pushY = 0
                    } else {
                        let sign: CGFloat = dyCenter >= 0 ? 1 : -1
                        pushX = 0
                        pushY = sign * (overlapY + 0.5)
                    }

                    let iIsCenter = items[i].item.id == centerID
                    let jIsCenter = items[j].item.id == centerID
                    if iIsCenter {
                        items[j].rect = items[j].rect.offsetBy(dx: pushX, dy: pushY)
                    } else if jIsCenter {
                        items[i].rect = items[i].rect.offsetBy(dx: -pushX, dy: -pushY)
                    } else {
                        items[i].rect = items[i].rect.offsetBy(dx: -pushX * 0.5, dy: -pushY * 0.5)
                        items[j].rect = items[j].rect.offsetBy(dx: pushX * 0.5, dy: pushY * 0.5)
                    }
                }
            }
            if !moved { break }
        }
    }
}

// MARK: - Prototype B: Left-Center-Right Causal Flow + Lateral Shelf Ego-Graph

/// 原型 B：任意深度左上游 / 中焦点 / 右下游因果流 + 底部横向关联托架。
/// - 上游列从远到近为 `-K ... -1`，中心为 `0`，下游列为 `+1 ... +M`；
/// - Hop-1 居中排布，Hop-2+ 逐列使用重心法排序；
/// - 所有横向关联卡片按亲和力排序后以每行最多 4 张铺在底部托架；
/// - 边线按相邻列、同列、跨列、托架行内/跨行分别绕行，保证 0 卡片重叠与 0 穿卡。
enum FlowRelationLayout {
    static let columnGap: CGFloat = 168
    static let rowGap: CGFloat = 18
    static let lateralHorizontalGap: CGFloat = 18
    static let lateralCorridorGap: CGFloat = 100
    static let lateralSecondRowGap: CGFloat = 60
    static let lateralRowCapacity = 4

    private enum ColumnSlot: Hashable {
        case main(Int)
        case lateral(Int)
    }

    private struct ColumnPlan {
        let offset: Int
        let items: [RelationItem]
    }

    static func compute(subgraph: RelationSubgraph) -> RelationLayoutResult {
        guard !subgraph.items.isEmpty else {
            return RelationLayoutResult(
                placed: [],
                edges: [],
                size: CGSize(width: 480, height: 320),
                centerPoint: CGPoint(x: 240, y: 160)
            )
        }

        let centerItem = subgraph.items.first(where: { $0.id == subgraph.centerID }) ?? subgraph.items[0]
        let cardW = RelationLayoutMetrics.neighborCardSize.width
        let cardH = RelationLayoutMetrics.neighborCardSize.height
        let centerW = RelationLayoutMetrics.centerCardSize.width
        let centerH = RelationLayoutMetrics.centerCardSize.height
        let pad = RelationLayoutMetrics.canvasPadding

        var neighborsOf: [UUID: Set<UUID>] = [:]
        for edge in subgraph.edges {
            neighborsOf[edge.sourceID, default: []].insert(edge.targetID)
            neighborsOf[edge.targetID, default: []].insert(edge.sourceID)
        }

        let lateralItems = subgraph.items.filter { $0.side == .lateral }
        let lateralIDs = Set(lateralItems.map(\.id))
        let upstreamItems = subgraph.items.filter { $0.side == .upstream && $0.hop > 0 }
        let downstreamItems = subgraph.items.filter { $0.side == .downstream && $0.hop > 0 }

        let upLevels = Set(upstreamItems.map(\.hop)).sorted(by: >)
        let downLevels = Set(downstreamItems.map(\.hop)).sorted()

        var plans: [ColumnPlan] = []
        for (idx, level) in upLevels.enumerated() {
            plans.append(ColumnPlan(
                offset: -(upLevels.count - idx),
                items: upstreamItems.filter { $0.hop == level }
            ))
        }
        plans.append(ColumnPlan(offset: 0, items: [centerItem]))
        for (idx, level) in downLevels.enumerated() {
            plans.append(ColumnPlan(
                offset: idx + 1,
                items: downstreamItems.filter { $0.hop == level }
            ))
        }
        plans.sort { $0.offset < $1.offset }

        var colX: [Int: CGFloat] = [:]
        var cursorX = pad
        for plan in plans {
            colX[plan.offset] = cursorX
            let width = plan.offset == 0 ? centerW : cardW
            cursorX += width + columnGap
        }

        func stackHeight(_ count: Int) -> CGFloat {
            guard count > 0 else { return 0 }
            return CGFloat(count) * cardH + CGFloat(count - 1) * rowGap
        }

        let mainFlowHeight = max(centerH, plans.map { stackHeight($0.items.count) }.max() ?? 0)
        let topDetourAllowance: CGFloat = 34
        let mainTopY = pad + topDetourAllowance
        let centerY = mainTopY + mainFlowHeight * 0.5

        var slotOf: [UUID: ColumnSlot] = [centerItem.id: .main(0)]
        var rectOf: [UUID: CGRect] = [:]

        let centerRect = CGRect(
            x: colX[0] ?? pad,
            y: centerY - centerH * 0.5,
            width: centerW,
            height: centerH
        )
        rectOf[centerItem.id] = centerRect

        func sortHop1Flow(_ items: [RelationItem]) -> [RelationItem] {
            items.sorted { lhs, rhs in
                let lTouchesLat = !(neighborsOf[lhs.id]?.isDisjoint(with: lateralIDs) ?? true)
                let rTouchesLat = !(neighborsOf[rhs.id]?.isDisjoint(with: lateralIDs) ?? true)
                if lTouchesLat != rTouchesLat { return !lTouchesLat }
                if lhs.yearLabel != rhs.yearLabel { return lhs.yearLabel < rhs.yearLabel }
                if lhs.caseName != rhs.caseName { return lhs.caseName < rhs.caseName }
                if lhs.title != rhs.title { return lhs.title < rhs.title }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        }

        func targetY(for item: RelationItem, innerIDs: Set<UUID>) -> CGFloat {
            let connected = (neighborsOf[item.id] ?? []).filter { innerIDs.contains($0) }
            let ys = connected.compactMap { rectOf[$0]?.midY }
            if !ys.isEmpty {
                return ys.reduce(0, +) / CGFloat(ys.count)
            }
            if let pid = item.parentHopItemID, let pr = rectOf[pid] {
                return pr.midY
            }
            return centerY
        }

        func barycenterOrder(_ items: [RelationItem], innerIDs: Set<UUID>) -> [RelationItem] {
            items.sorted { lhs, rhs in
                let ly = targetY(for: lhs, innerIDs: innerIDs)
                let ry = targetY(for: rhs, innerIDs: innerIDs)
                if abs(ly - ry) > 0.5 { return ly < ry }
                let lpy = lhs.parentHopItemID.flatMap { rectOf[$0]?.midY } ?? centerY
                let rpy = rhs.parentHopItemID.flatMap { rectOf[$0]?.midY } ?? centerY
                if abs(lpy - rpy) > 0.5 { return lpy < rpy }
                if lhs.yearLabel != rhs.yearLabel { return lhs.yearLabel < rhs.yearLabel }
                if lhs.title != rhs.title { return lhs.title < rhs.title }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        }

        func placeCentered(_ items: [RelationItem], offset: Int) {
            guard !items.isEmpty, let x = colX[offset] else { return }
            let height = stackHeight(items.count)
            var y = centerY - height * 0.5
            for item in items {
                rectOf[item.id] = CGRect(x: x, y: y, width: cardW, height: cardH)
                slotOf[item.id] = .main(offset)
                y += cardH + rowGap
            }
        }

        func placeBarycenter(_ items: [RelationItem], offset: Int, innerIDs: Set<UUID>) {
            guard !items.isEmpty, let x = colX[offset] else { return }
            let ordered = barycenterOrder(items, innerIDs: innerIDs)
            let count = ordered.count
            let minTop = mainTopY
            let maxBottom = mainTopY + mainFlowHeight
            var tops = ordered.map { item -> CGFloat in
                let desired = targetY(for: item, innerIDs: innerIDs) - cardH * 0.5
                return min(max(desired, minTop), maxBottom - cardH)
            }
            if count > 1 {
                for i in 1..<count {
                    tops[i] = max(tops[i], tops[i - 1] + cardH + rowGap)
                }
            }
            if let last = tops.last, last + cardH > maxBottom {
                tops[count - 1] = maxBottom - cardH
                if count > 1 {
                    for i in stride(from: count - 2, through: 0, by: -1) {
                        tops[i] = min(tops[i], tops[i + 1] - cardH - rowGap)
                    }
                }
            }
            for (idx, item) in ordered.enumerated() {
                rectOf[item.id] = CGRect(x: x, y: tops[idx], width: cardW, height: cardH)
                slotOf[item.id] = .main(offset)
            }
        }

        let placementOrder = plans
            .filter { $0.offset != 0 }
            .sorted { abs($0.offset) < abs($1.offset) }

        for plan in placementOrder {
            if abs(plan.offset) == 1 {
                placeCentered(sortHop1Flow(plan.items), offset: plan.offset)
            } else {
                let innerOffset = plan.offset < 0 ? plan.offset + 1 : plan.offset - 1
                let innerIDs = Set((plans.first { $0.offset == innerOffset }?.items ?? []).map(\.id))
                placeBarycenter(plan.items, offset: plan.offset, innerIDs: innerIDs)
            }
        }

        let mainBottomY = rectOf.values.map(\.maxY).max() ?? centerRect.maxY
        let centerMidX = centerRect.midX

        let lateralOrdered = lateralItems.sorted { lhs, rhs in
            func affinityX(_ item: RelationItem) -> CGFloat {
                let connected = neighborsOf[item.id] ?? []
                let xs = connected.compactMap { rectOf[$0]?.midX }
                if !xs.isEmpty {
                    return xs.reduce(0, +) / CGFloat(xs.count)
                }
                if let pid = item.parentHopItemID, let pr = rectOf[pid] {
                    return pr.midX
                }
                return centerMidX
            }
            let lx = affinityX(lhs)
            let rx = affinityX(rhs)
            if abs(lx - rx) > 0.5 { return lx < rx }
            if lhs.yearLabel != rhs.yearLabel { return lhs.yearLabel < rhs.yearLabel }
            if lhs.title != rhs.title { return lhs.title < rhs.title }
            return lhs.id.uuidString < rhs.id.uuidString
        }

        var lateralRowTopY: [Int: CGFloat] = [:]
        var rowTop = mainBottomY + lateralCorridorGap
        var rowIndex = 0
        var cursor = 0
        while cursor < lateralOrdered.count {
            let end = min(cursor + lateralRowCapacity, lateralOrdered.count)
            let rowItems = Array(lateralOrdered[cursor..<end])
            lateralRowTopY[rowIndex] = rowTop
            let rowWidth = CGFloat(rowItems.count) * cardW
                + CGFloat(max(0, rowItems.count - 1)) * lateralHorizontalGap
            var x = centerMidX - rowWidth * 0.5
            for item in rowItems {
                rectOf[item.id] = CGRect(x: x, y: rowTop, width: cardW, height: cardH)
                slotOf[item.id] = .lateral(rowIndex)
                x += cardW + lateralHorizontalGap
            }
            rowTop += cardH + lateralSecondRowGap
            rowIndex += 1
            cursor = end
        }

        let lateralRects = lateralOrdered.compactMap { rectOf[$0.id] }
        let lateralOuterMinX = lateralRects.map(\.minX).min() ?? centerMidX
        let lateralOuterMaxX = lateralRects.map(\.maxX).max() ?? centerMidX

        // 坐标归一化到正象限
        let rawMinX = rectOf.values.map(\.minX).min() ?? pad
        let rawMinY = rectOf.values.map(\.minY).min() ?? pad
        let shiftX = pad - min(rawMinX, pad)
        let shiftY = max(0, pad + topDetourAllowance - rawMinY)
        if shiftX != 0 || shiftY != 0 {
            for (key, rect) in rectOf {
                rectOf[key] = rect.offsetBy(dx: shiftX, dy: shiftY)
            }
        }

        let finalMainTopY = mainTopY + shiftY
        let finalCorridorY = mainBottomY + shiftY + lateralCorridorGap * 0.5
        let finalLateralRowTopY = lateralRowTopY.mapValues { $0 + shiftY }

        let placed: [PlacedRelationItem] = subgraph.items.compactMap { item in
            guard let rect = rectOf[item.id] else { return nil }
            return PlacedRelationItem(item: item, rect: rect)
        }
        let placedByID = Dictionary(uniqueKeysWithValues: placed.map { ($0.id, $0) })
        let finalCenterRect = rectOf[centerItem.id] ?? centerRect
        let finalCenterPoint = CGPoint(x: finalCenterRect.midX, y: finalCenterRect.midY)

        // 为从中心连向底部第一行横向关联卡片的边分配均匀出线槽位
        let centerLatEdges = subgraph.edges.filter { edge in
            guard let sourceSlot = slotOf[edge.sourceID],
                  let targetSlot = slotOf[edge.targetID] else { return false }
            return (sourceSlot == .main(0) && lateralRow(targetSlot) == 0)
                || (targetSlot == .main(0) && lateralRow(sourceSlot) == 0)
        }.sorted { lhs, rhs in
            let lOther = lhs.sourceID == centerItem.id ? lhs.targetID : lhs.sourceID
            let rOther = rhs.sourceID == centerItem.id ? rhs.targetID : rhs.sourceID
            let lx = rectOf[lOther]?.midX ?? 0
            let rx = rectOf[rOther]?.midX ?? 0
            if abs(lx - rx) > 0.5 { return lx < rx }
            return lhs.id < rhs.id
        }

        var centerBottomAnchorX: [String: CGFloat] = [:]
        if !centerLatEdges.isEmpty {
            let inset: CGFloat = 34
            let usableWidth = max(20, finalCenterRect.width - inset * 2)
            for (idx, edge) in centerLatEdges.enumerated() {
                let fraction = centerLatEdges.count == 1
                    ? 0.5
                    : CGFloat(idx) / CGFloat(centerLatEdges.count - 1)
                centerBottomAnchorX[edge.id] = finalCenterRect.minX + inset + usableWidth * fraction
            }
        }

        // 记录每列最底卡片，用于判断能否直接向下进入底部走廊
        var bottomMostInSlot: [ColumnSlot: UUID] = [:]
        for item in placed {
            guard let slot = slotOf[item.id] else { continue }
            if let existingID = bottomMostInSlot[slot], let existingRect = rectOf[existingID] {
                if item.rect.maxY > existingRect.maxY {
                    bottomMostInSlot[slot] = item.id
                }
            } else {
                bottomMostInSlot[slot] = item.id
            }
        }

        var routedEdges: [RoutedRelationEdge] = []
        routedEdges.reserveCapacity(subgraph.edges.count)
        var topDetourLane = 0
        var sameColLane = 0

        for edge in subgraph.edges {
            guard let src = placedByID[edge.sourceID],
                  let dst = placedByID[edge.targetID],
                  let sourceSlot = slotOf[edge.sourceID],
                  let targetSlot = slotOf[edge.targetID] else { continue }

            let routed = routeFlowEdge(
                edge: edge,
                src: src,
                dst: dst,
                sSlot: sourceSlot,
                tSlot: targetSlot,
                centerBottomAnchorX: centerBottomAnchorX[edge.id],
                finalMainTopY: finalMainTopY,
                finalCorridorY: finalCorridorY,
                finalCenterMidX: finalCenterRect.midX,
                lateralRowTopY: finalLateralRowTopY,
                lateralOuterMinX: lateralOuterMinX + shiftX,
                lateralOuterMaxX: lateralOuterMaxX + shiftX,
                bottomMostInSlot: bottomMostInSlot,
                topDetourLane: &topDetourLane,
                sameColLane: &sameColLane
            )
            routedEdges.append(routed)
        }

        // 依据所有卡片与绕行边线计算最终画布尺寸
        var maxX = placed.map(\.rect.maxX).max() ?? 480
        var maxY = placed.map(\.rect.maxY).max() ?? 320
        for edge in routedEdges {
            for (a, b) in edge.segments {
                maxX = max(maxX, max(a.x, b.x))
                maxY = max(maxY, max(a.y, b.y))
            }
        }

        return RelationLayoutResult(
            placed: placed,
            edges: routedEdges,
            size: CGSize(width: max(maxX + pad, 480), height: max(maxY + pad, 320)),
            centerPoint: finalCenterPoint
        )
    }

    private static func mainOffset(_ slot: ColumnSlot) -> Int? {
        if case .main(let offset) = slot { return offset }
        return nil
    }

    private static func lateralRow(_ slot: ColumnSlot) -> Int? {
        if case .lateral(let row) = slot { return row }
        return nil
    }

    private static func routeFlowEdge(
        edge: RelationEdge,
        src: PlacedRelationItem,
        dst: PlacedRelationItem,
        sSlot: ColumnSlot,
        tSlot: ColumnSlot,
        centerBottomAnchorX: CGFloat?,
        finalMainTopY: CGFloat,
        finalCorridorY: CGFloat,
        finalCenterMidX: CGFloat,
        lateralRowTopY: [Int: CGFloat],
        lateralOuterMinX: CGFloat,
        lateralOuterMaxX: CGFloat,
        bottomMostInSlot: [ColumnSlot: UUID],
        topDetourLane: inout Int,
        sameColLane: inout Int
    ) -> RoutedRelationEdge {
        // Case 1: 主因果区相邻列 —— 水平平滑三次贝塞尔
        if let sOffset = mainOffset(sSlot), let tOffset = mainOffset(tSlot) {
            if abs(sOffset - tOffset) == 1 {
                let leftToRight = src.rect.midX < dst.rect.midX
                let start = CGPoint(x: leftToRight ? src.rect.maxX : src.rect.minX, y: src.rect.midY)
                let end = CGPoint(x: leftToRight ? dst.rect.minX : dst.rect.maxX, y: dst.rect.midY)
                let dx = max(32, abs(end.x - start.x) * 0.45)
                let direction: CGFloat = leftToRight ? 1 : -1
                let c1 = CGPoint(x: start.x + direction * dx, y: start.y)
                let c2 = CGPoint(x: end.x - direction * dx, y: end.y)
                return cubicEdge(edge: edge, start: start, c1: c1, c2: c2, end: end)
            }

            // Case 2: 主因果区同列 —— 紧邻直连，跨卡沿列外侧空走廊 C 形绕行
            if sOffset == tOffset {
                let verticalDistance = abs(src.rect.midY - dst.rect.midY)
                if verticalDistance <= RelationLayoutMetrics.neighborCardSize.height + rowGap + 4 {
                    let goingDown = src.rect.midY < dst.rect.midY
                    let start = CGPoint(x: src.rect.midX, y: goingDown ? src.rect.maxY : src.rect.minY)
                    let end = CGPoint(x: dst.rect.midX, y: goingDown ? dst.rect.minY : dst.rect.maxY)
                    return polylineEdge(edge: edge, points: [start, end])
                }
                let laneOffset = CGFloat(sameColLane % 4) * 10
                sameColLane += 1
                let useRightSide = sOffset >= 0
                let start = CGPoint(x: useRightSide ? src.rect.maxX : src.rect.minX, y: src.rect.midY)
                let end = CGPoint(x: useRightSide ? dst.rect.maxX : dst.rect.minX, y: dst.rect.midY)
                let gutterX = useRightSide
                    ? max(src.rect.maxX, dst.rect.maxX) + 22 + laneOffset
                    : min(src.rect.minX, dst.rect.minX) - 22 - laneOffset
                return polylineEdge(edge: edge, points: [
                    start,
                    CGPoint(x: gutterX, y: start.y),
                    CGPoint(x: gutterX, y: end.y),
                    end
                ])
            }

            // Case 3: 主因果区跨列 —— 顶部空闲走廊拱形绕行
            let detourY = finalMainTopY - 18 - CGFloat(topDetourLane % 4) * 10
            topDetourLane += 1
            let leftToRight = src.rect.midX < dst.rect.midX
            let start = CGPoint(x: leftToRight ? src.rect.maxX : src.rect.minX, y: src.rect.midY)
            let end = CGPoint(x: leftToRight ? dst.rect.minX : dst.rect.maxX, y: dst.rect.midY)
            let exitX = leftToRight ? src.rect.maxX + 22 : src.rect.minX - 22
            let entryX = leftToRight ? dst.rect.minX - 22 : dst.rect.maxX + 22
            return polylineEdge(edge: edge, points: [
                start,
                CGPoint(x: exitX, y: start.y),
                CGPoint(x: exitX, y: detourY),
                CGPoint(x: entryX, y: detourY),
                CGPoint(x: entryX, y: end.y),
                end
            ])
        }

        // Case 4: 主因果区 ↔ 底部横向托架
        if let sOffset = mainOffset(sSlot), let tRow = lateralRow(tSlot) {
            return routeMainToLateral(
                edge: edge,
                main: src,
                lateral: dst,
                mainColumnOffset: sOffset,
                lateralRowIndex: tRow,
                mainIsSource: true,
                centerBottomAnchorX: centerBottomAnchorX,
                finalCorridorY: finalCorridorY,
                finalCenterMidX: finalCenterMidX,
                lateralRowTopY: lateralRowTopY,
                lateralOuterMinX: lateralOuterMinX,
                lateralOuterMaxX: lateralOuterMaxX,
                bottomMostInSlot: bottomMostInSlot
            )
        }
        if let tOffset = mainOffset(tSlot), let sRow = lateralRow(sSlot) {
            return routeMainToLateral(
                edge: edge,
                main: dst,
                lateral: src,
                mainColumnOffset: tOffset,
                lateralRowIndex: sRow,
                mainIsSource: false,
                centerBottomAnchorX: centerBottomAnchorX,
                finalCorridorY: finalCorridorY,
                finalCenterMidX: finalCenterMidX,
                lateralRowTopY: lateralRowTopY,
                lateralOuterMinX: lateralOuterMinX,
                lateralOuterMaxX: lateralOuterMaxX,
                bottomMostInSlot: bottomMostInSlot
            )
        }

        // Case 5: 横向托架内部
        if let sRow = lateralRow(sSlot), let tRow = lateralRow(tSlot) {
            if sRow == tRow {
                let sameRow = abs(src.rect.midY - dst.rect.midY) < 10
                let horizontalDistance = abs(src.rect.midX - dst.rect.midX)
                if sameRow && horizontalDistance <= RelationLayoutMetrics.neighborCardSize.width + lateralHorizontalGap + 6 {
                    let leftToRight = src.rect.midX < dst.rect.midX
                    let start = CGPoint(x: leftToRight ? src.rect.maxX : src.rect.minX, y: src.rect.midY)
                    let end = CGPoint(x: leftToRight ? dst.rect.minX : dst.rect.maxX, y: dst.rect.midY)
                    return polylineEdge(edge: edge, points: [start, end])
                }
                let laneOffset = CGFloat(sameColLane % 4) * 9
                sameColLane += 1
                let detourY = max(src.rect.maxY, dst.rect.maxY) + 18 + laneOffset
                return polylineEdge(edge: edge, points: [
                    CGPoint(x: src.rect.midX, y: src.rect.maxY),
                    CGPoint(x: src.rect.midX, y: detourY),
                    CGPoint(x: dst.rect.midX, y: detourY),
                    CGPoint(x: dst.rect.midX, y: dst.rect.maxY)
                ])
            }

            let goingDown = sRow < tRow
            if abs(sRow - tRow) == 1 {
                let gapY: CGFloat
                if goingDown {
                    gapY = (src.rect.maxY + dst.rect.minY) * 0.5
                } else {
                    gapY = (dst.rect.maxY + src.rect.minY) * 0.5
                }
                let points: [CGPoint]
                if goingDown {
                    points = [
                        CGPoint(x: src.rect.midX, y: src.rect.maxY),
                        CGPoint(x: src.rect.midX, y: gapY),
                        CGPoint(x: dst.rect.midX, y: gapY),
                        CGPoint(x: dst.rect.midX, y: dst.rect.minY)
                    ]
                } else {
                    points = [
                        CGPoint(x: src.rect.midX, y: src.rect.minY),
                        CGPoint(x: src.rect.midX, y: gapY),
                        CGPoint(x: dst.rect.midX, y: gapY),
                        CGPoint(x: dst.rect.midX, y: dst.rect.maxY)
                    ]
                }
                return polylineEdge(edge: edge, points: points)
            }

            let useRightGutter = (src.rect.midX + dst.rect.midX) * 0.5 >= finalCenterMidX
            let outerGutterX = useRightGutter ? lateralOuterMaxX + 26 : lateralOuterMinX - 26
            let points: [CGPoint]
            if goingDown {
                let exitY = src.rect.maxY + 14
                let entryY = dst.rect.minY - 14
                points = [
                    CGPoint(x: src.rect.midX, y: src.rect.maxY),
                    CGPoint(x: src.rect.midX, y: exitY),
                    CGPoint(x: outerGutterX, y: exitY),
                    CGPoint(x: outerGutterX, y: entryY),
                    CGPoint(x: dst.rect.midX, y: entryY),
                    CGPoint(x: dst.rect.midX, y: dst.rect.minY)
                ]
            } else {
                let exitY = src.rect.minY - 14
                let entryY = dst.rect.maxY + 14
                points = [
                    CGPoint(x: src.rect.midX, y: src.rect.minY),
                    CGPoint(x: src.rect.midX, y: exitY),
                    CGPoint(x: outerGutterX, y: exitY),
                    CGPoint(x: outerGutterX, y: entryY),
                    CGPoint(x: dst.rect.midX, y: entryY),
                    CGPoint(x: dst.rect.midX, y: dst.rect.maxY)
                ]
            }
            return polylineEdge(edge: edge, points: points)
        }

        // 兜底：直接连线
        return polylineEdge(edge: edge, points: [
            CGPoint(x: src.rect.midX, y: src.rect.midY),
            CGPoint(x: dst.rect.midX, y: dst.rect.midY)
        ])
    }

    private static func routeMainToLateral(
        edge: RelationEdge,
        main: PlacedRelationItem,
        lateral: PlacedRelationItem,
        mainColumnOffset: Int,
        lateralRowIndex: Int,
        mainIsSource: Bool,
        centerBottomAnchorX: CGFloat?,
        finalCorridorY: CGFloat,
        finalCenterMidX: CGFloat,
        lateralRowTopY: [Int: CGFloat],
        lateralOuterMinX: CGFloat,
        lateralOuterMaxX: CGFloat,
        bottomMostInSlot: [ColumnSlot: UUID]
    ) -> RoutedRelationEdge {
        let mainRect = main.rect
        let latRect = lateral.rect
        let mainSlot = ColumnSlot.main(mainColumnOffset)
        var points: [CGPoint] = []

        if let anchorX = centerBottomAnchorX, mainColumnOffset == 0, lateralRowIndex == 0 {
            points.append(CGPoint(x: anchorX, y: mainRect.maxY))
            points.append(CGPoint(x: anchorX, y: finalCorridorY))
        } else if bottomMostInSlot[mainSlot] == main.id {
            let bottom = CGPoint(x: mainRect.midX, y: mainRect.maxY)
            points.append(bottom)
            points.append(CGPoint(x: bottom.x, y: finalCorridorY))
        } else {
            let exitRight: Bool
            if mainColumnOffset > 0 {
                exitRight = true
            } else if mainColumnOffset < 0 {
                exitRight = false
            } else {
                exitRight = latRect.midX >= mainRect.midX
            }
            let sidePoint = CGPoint(
                x: exitRight ? mainRect.maxX : mainRect.minX,
                y: mainRect.midY
            )
            let gutterX = exitRight ? mainRect.maxX + 20 : mainRect.minX - 20
            points.append(sidePoint)
            points.append(CGPoint(x: gutterX, y: sidePoint.y))
            points.append(CGPoint(x: gutterX, y: finalCorridorY))
        }

        if lateralRowIndex == 0 {
            points.append(CGPoint(x: latRect.midX, y: finalCorridorY))
            points.append(CGPoint(x: latRect.midX, y: latRect.minY))
        } else {
            let useRightGutter = latRect.midX >= finalCenterMidX
            let outerGutterX = useRightGutter ? lateralOuterMaxX + 26 : lateralOuterMinX - 26
            let rowTop = lateralRowTopY[lateralRowIndex] ?? latRect.minY
            points.append(CGPoint(x: outerGutterX, y: finalCorridorY))
            points.append(CGPoint(x: outerGutterX, y: rowTop - 14))
            points.append(CGPoint(x: latRect.midX, y: rowTop - 14))
            points.append(CGPoint(x: latRect.midX, y: latRect.minY))
        }

        let ordered = mainIsSource ? points : Array(points.reversed())
        return polylineEdge(edge: edge, points: ordered)
    }

    private static func cubicEdge(
        edge: RelationEdge,
        start: CGPoint,
        c1: CGPoint,
        c2: CGPoint,
        end: CGPoint
    ) -> RoutedRelationEdge {
        var path = Path()
        path.move(to: start)
        path.addCurve(to: end, control1: c1, control2: c2)
        let segments = RelationLayoutMetrics.sampleCubic(p0: start, c1: c1, c2: c2, p3: end, steps: 12)
        let labelPoint = CGPoint(
            x: (start.x + 3 * c1.x + 3 * c2.x + end.x) / 8,
            y: (start.y + 3 * c1.y + 3 * c2.y + end.y) / 8
        )
        let arrow = RelationLayoutMetrics.orientedArrow(at: end, from: segments.last?.0 ?? c2)
        return RoutedRelationEdge(
            edge: edge,
            line: path,
            arrow: arrow,
            labelPoint: labelPoint,
            segments: segments
        )
    }

    private static func polylineEdge(edge: RelationEdge, points: [CGPoint]) -> RoutedRelationEdge {
        let poly = RelationLayoutMetrics.polylinePathAndSegments(points: points)
        let end = points.last ?? .zero
        let arrow = RelationLayoutMetrics.orientedArrow(
            at: end,
            from: poly.segments.last?.0 ?? points.first ?? .zero
        )
        return RoutedRelationEdge(
            edge: edge,
            line: poly.path,
            arrow: arrow,
            labelPoint: poly.midpoint,
            segments: poly.segments
        )
    }
}
