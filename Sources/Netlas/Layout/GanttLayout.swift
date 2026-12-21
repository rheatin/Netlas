import Foundation
import SwiftUI

/// 甘特布局引擎：纯函数，输入节点集 → 行位置 + 条形 rect + 语义关联 path。
/// 与 View 完全分离，可单测、可复用。
///
/// 布局规则：
/// - 行：按案件/项目分组，组内顶层节点按开始时间排序；子任务与条件分支紧跟父节点、缩进显示
/// - x 轴：日期 → 像素；周网格以周一为界，周末列淡底色
/// - 关联线：覆盖全部 4 种 `LinkKind`，直角/贝塞尔走线绕开条形
enum GanttLayout {
    typealias DragMode = NodeScheduleMath.DragMode

    static let rowHeight: CGFloat = 36
    static let rowGap: CGFloat = 4
    static let groupHeaderHeight: CGFloat = 42
    static let headerWidth: CGFloat = 300
    static let weekHeaderHeight: CGFloat = 28
    static let barHeight: CGFloat = 20
    static let indentPerLevel: CGFloat = 20

    struct RowEntry {
        let node: Node
        /// 行中心 y（相对内容原点，含周头高度）
        let y: CGFloat
        let indent: CGFloat
        /// 条形 rect（相对时间轴区域原点，x 不含 headerWidth）
        let barRect: CGRect
        /// 里程碑菱形中心（相对时间轴区域原点）
        let milestoneCenter: CGPoint?
        /// 父级汇总跨度（仅有子任务的节点）：整族（父+全部后代）的 x 范围，
        /// 视图据此在父行上方画汇总括号，让分组关系不用读文字也能看出来。
        var summarySpan: ClosedRange<CGFloat>? = nil
    }

    /// 父子连接线（树形括号）：x 在父条左缘外侧，竖线从父行中心垂到最后一个直接子行中心，
    /// 每个直接子行中心有一根横 tick 指向子条。坐标：x 相对时间轴区域原点，y 为内容绝对坐标。
    struct ParentLink {
        let parentID: UUID
        let projectID: UUID
        let x: CGFloat
        let topY: CGFloat
        let bottomY: CGFloat
        let childCenters: [CGFloat]
    }

    struct StatutoryMarker {
        let nodeID: UUID
        let title: String
        let x: CGFloat
        let isOverdue: Bool
    }

    struct GroupRows {
        let project: Project
        var rows: [RowEntry]
        /// 分组头 y（相对内容原点）
        let headerY: CGFloat
        /// 分组整体高度
        let height: CGFloat
        let isCollapsed: Bool
        let totalNodeCount: Int
        let doneNodeCount: Int
        let overdueNodeCount: Int
        let rollUpRect: CGRect?
        let statutoryMarkers: [StatutoryMarker]
    }

    struct Result {
        struct WeekMark {
            let x: CGFloat
            let label: String
            let yearLabel: String
            let isYearStart: Bool
            let date: Date
        }

        let groups: [GroupRows]
        /// 全部可见行数总和（供视图层 O(1) 判断虚拟化阈值）
        let totalRowCount: Int
        /// 内容总尺寸（含左侧行头列）
        let size: CGSize
        /// 时间轴区域宽度（不含行头列，已按视口宽度补齐）
        let timelineWidth: CGFloat
        /// 未按视口宽度补齐前的真实时间轴宽度（供「适应窗口」与初始缩放判断使用）
        let rawTimelineWidth: CGFloat
        /// 每周一的 x（相对时间轴区域原点）与预格式化标签
        let weekMarks: [WeekMark]
        /// 周末区间（相对时间轴区域原点），用于淡底色
        let weekendRanges: [ClosedRange<CGFloat>]
        /// 今天线的 x（相对时间轴区域原点），超出范围为 nil
        let todayX: CGFloat?
        /// 关联边（全部 `LinkKind`，路径坐标相对时间轴区域原点 + 行 y）
        let edges: [NetworkLayout.Edge]
        /// 父子连接线（树形括号）
        let parentLinks: [ParentLink]
        let origin: Date
    }

    static func compute(
        nodes: [Node],
        projects: [Project],
        links: [NodeLink] = [],
        pxPerDay: CGFloat,
        relatedNodeIDs: Set<UUID>? = nil,
        today: Date = Date(),
        headerWidth: CGFloat = GanttLayout.headerWidth,
        minTimelineWidth: CGFloat = 0,
        collapsedProjectIDs: Set<UUID> = []
    ) -> Result {
        let calendar = Calendar.current
        let nodeCount = nodes.count

        var minStart = today
        var maxEnd = today
        var nodesByProjectID: [UUID: [Int]] = [:]
        nodesByProjectID.reserveCapacity(projects.count)
        var nodeIndexByID: [UUID: Int] = [:]
        nodeIndexByID.reserveCapacity(nodeCount)

        if let first = nodes.first {
            minStart = first.start
            maxEnd = first.end
            for idx in 0..<nodeCount {
                let node = nodes[idx]
                if node.start < minStart { minStart = node.start }
                if node.end > maxEnd { maxEnd = node.end }
                nodesByProjectID[node.projectID, default: []].append(idx)
                if nodeIndexByID[node.id] == nil {
                    nodeIndexByID[node.id] = idx
                }
            }
        }

        // 同项目父子邻接表（存下标 Int，避免复制带 10 个 ARC 字段的 Node）
        let (childrenByNodeIdx, hasAnyChildren) = NodeHierarchyOrdering.buildSameProjectChildren(
            nodes: nodes,
            indexByID: nodeIndexByID
        )

        // 起点对齐到所在周的周一，终点对齐到周日
        let startMonday = calendar.startOfWeek(for: minStart)
        let endSunday = calendar.date(byAdding: .day, value: 6, to: calendar.startOfWeek(for: maxEnd))!
        let origin = startMonday
        let dayIndex = CalendarDayIndex(
            calendar: calendar,
            origin: origin,
            spanMin: min(origin, min(minStart, today)),
            spanMax: max(endSunday, max(maxEnd, today))
        )
        let rawEndDayOffset = max(7, dayIndex.dayOffset(for: endSunday))
        let rawTimelineWidth = CGFloat(rawEndDayOffset + 1) * pxPerDay
        let timelineWidth = max(minTimelineWidth, rawTimelineWidth + 40)
        let endDayOffset = pxPerDay > 0
            ? max(rawEndDayOffset, max(0, Int(ceil(timelineWidth / pxPerDay)) - 1))
            : rawEndDayOffset

        @inline(__always)
        func x(for date: Date) -> CGFloat {
            CGFloat(dayIndex.dayOffset(for: date)) * pxPerDay
        }

        // 周标记与周末区间（预计算年/月/周标签与算术周末区间，零 DateFormatter 开销）
        var weekMarks: [Result.WeekMark] = []
        var weekendRanges: [ClosedRange<CGFloat>] = []
        if endDayOffset >= 0 {
            let approxWeeks = endDayOffset / 7 + 2
            weekMarks.reserveCapacity(approxWeeks)
            weekendRanges.reserveCapacity(approxWeeks)
        }
        var cursor = origin
        var weekDay = 0
        while weekDay <= endDayOffset {
            let civil = dayIndex.civilDate(dayOffset: weekDay)
            let shortLabel = "\(civil.month)月\(civil.day)日"
            weekMarks.append(Result.WeekMark(
                x: CGFloat(weekDay) * pxPerDay,
                label: shortLabel,
                yearLabel: "\(civil.year)年\(shortLabel)",
                isYearStart: civil.month == 1,
                date: cursor
            ))
            let satX = CGFloat(weekDay + 5) * pxPerDay
            let sunEndX = CGFloat(weekDay + 6) * pxPerDay + pxPerDay
            weekendRanges.append(satX...sunEndX)
            cursor = dayIndex.advanceStartOfDay(cursor, byDays: 7)
            weekDay += 7
        }

        @inline(__always)
        func comesBefore(_ lhsIdx: Int, _ rhsIdx: Int) -> Bool {
            let lhs = nodes[lhsIdx]
            let rhs = nodes[rhsIdx]
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            if lhs.title != rhs.title { return lhs.title < rhs.title }
            return lhs.end < rhs.end
        }

        // 行：分组 + 子任务缩进（全部用扁平数组记录几何，零 Node 副本 + 零 UUID 哈希表）
        var groups: [GroupRows] = []
        groups.reserveCapacity(projects.count)
        var totalRowCount = 0
        var y: CGFloat = weekHeaderHeight

        var barMinX = [CGFloat](repeating: 0, count: nodeCount)
        var barMaxX = [CGFloat](repeating: 0, count: nodeCount)
        var barCenterY = [CGFloat](repeating: 0, count: nodeCount)
        var isLaidOut = [Bool](repeating: false, count: nodeCount)
        var linkMinX = [CGFloat](repeating: 0, count: nodeCount)
        var linkMaxX = [CGFloat](repeating: 0, count: nodeCount)
        var linkCenterY = [CGFloat](repeating: 0, count: nodeCount)
        var hasLinkAnchor = [Bool](repeating: false, count: nodeCount)
        var rowGroupIdx = [Int](repeating: -1, count: nodeCount)
        var rowEntryIdx = [Int](repeating: -1, count: nodeCount)
        var visited = [Bool](repeating: false, count: nodeCount)

        for project in projects {
            guard let projectIndices = nodesByProjectID[project.id], !projectIndices.isEmpty else { continue }
            let headerY = y
            let groupIndex = groups.count
            let isCollapsed = collapsedProjectIDs.contains(project.id)

            var totalNodeCount = 0
            var doneNodeCount = 0
            var overdueNodeCount = 0
            var minStartX = CGFloat.infinity
            var maxEndX = -CGFloat.infinity
            var statutoryMarkers: [StatutoryMarker] = []

            for idx in projectIndices {
                let node = nodes[idx]
                totalNodeCount += 1
                if node.status == .done { doneNodeCount += 1 }
                let overdue = node.isOverdue(relativeTo: today)
                if overdue { overdueNodeCount += 1 }
                if isCollapsed {
                    let startX = x(for: node.start)
                    let endX = max(startX + 10, x(for: node.end) + pxPerDay)
                    if startX < minStartX { minStartX = startX }
                    if endX > maxEndX { maxEndX = endX }
                    if node.deadlineKind == .statutory && !node.status.isTerminal {
                        statutoryMarkers.append(StatutoryMarker(
                            nodeID: node.id,
                            title: node.title,
                            x: x(for: node.end) + pxPerDay / 2,
                            isOverdue: overdue
                        ))
                    }
                }
            }

            if isCollapsed {
                y += groupHeaderHeight
                let rollUpRect: CGRect? = totalNodeCount > 0 && minStartX <= maxEndX
                    ? CGRect(
                        x: minStartX,
                        y: headerY + (groupHeaderHeight - 16) / 2,
                        width: max(10, maxEndX - minStartX),
                        height: 16
                    )
                    : nil
                if statutoryMarkers.count > 1 {
                    statutoryMarkers.sort { lhs, rhs in
                        if lhs.x != rhs.x { return lhs.x < rhs.x }
                        return lhs.title < rhs.title
                    }
                }
                if let rect = rollUpRect {
                    let anchorY = headerY + groupHeaderHeight / 2
                    for idx in projectIndices {
                        let canonicalIdx = nodeIndexByID[nodes[idx].id] ?? idx
                        linkMinX[canonicalIdx] = rect.minX
                        linkMaxX[canonicalIdx] = rect.maxX
                        linkCenterY[canonicalIdx] = anchorY
                        hasLinkAnchor[canonicalIdx] = true
                    }
                }
                groups.append(GroupRows(
                    project: project,
                    rows: [],
                    headerY: headerY,
                    height: groupHeaderHeight,
                    isCollapsed: true,
                    totalNodeCount: totalNodeCount,
                    doneNodeCount: doneNodeCount,
                    overdueNodeCount: overdueNodeCount,
                    rollUpRect: rollUpRect,
                    statutoryMarkers: statutoryMarkers
                ))
                continue
            }

            y += groupHeaderHeight
            var rows: [RowEntry] = []
            rows.reserveCapacity(projectIndices.count)

            NodeHierarchyOrdering.forEachParentFirst(
                in: projectIndices,
                projectID: project.id,
                nodes: nodes,
                indexByID: nodeIndexByID,
                childrenByIndex: childrenByNodeIdx,
                visited: &visited,
                comesBefore: comesBefore
            ) { idx, depth in
                let canonicalIdx = nodeIndexByID[nodes[idx].id] ?? idx
                let node = nodes[idx]
                let rowCenterY = y + rowHeight / 2
                let startX = x(for: node.start)
                let endX = x(for: node.end) + pxPerDay // 含结束当天
                let barRect = CGRect(x: startX, y: rowCenterY - barHeight / 2, width: max(10, endX - startX), height: barHeight)
                let milestoneCenter = node.isMilestone ? CGPoint(x: startX + pxPerDay / 2, y: rowCenterY) : nil
                let entryIndex = rows.count
                rows.append(RowEntry(
                    node: node,
                    y: rowCenterY,
                    indent: CGFloat(depth) * indentPerLevel,
                    barRect: barRect,
                    milestoneCenter: milestoneCenter
                ))
                barMinX[canonicalIdx] = barRect.minX
                barMaxX[canonicalIdx] = barRect.maxX
                barCenterY[canonicalIdx] = rowCenterY
                isLaidOut[canonicalIdx] = true
                linkMinX[canonicalIdx] = barRect.minX
                linkMaxX[canonicalIdx] = barRect.maxX
                linkCenterY[canonicalIdx] = rowCenterY
                hasLinkAnchor[canonicalIdx] = true
                rowGroupIdx[canonicalIdx] = groupIndex
                rowEntryIdx[canonicalIdx] = entryIndex
                y += rowHeight + rowGap
            }
            let height = y - headerY
            totalRowCount += rows.count
            groups.append(GroupRows(
                project: project,
                rows: rows,
                headerY: headerY,
                height: height,
                isCollapsed: false,
                totalNodeCount: totalNodeCount,
                doneNodeCount: doneNodeCount,
                overdueNodeCount: overdueNodeCount,
                rollUpRect: nil,
                statutoryMarkers: []
            ))
        }

        // 父子结构（扁平几何数组已完整）：单遍后序记忆化汇总跨度 O(N) + 树形连接线
        var parentLinks: [ParentLink] = []
        if hasAnyChildren {
            var memoMinX = [CGFloat](repeating: 0, count: nodeCount)
            var memoMaxX = [CGFloat](repeating: 0, count: nodeCount)
            var memoHasSpan = [Bool](repeating: false, count: nodeCount)
            // 0 = 未访问，1 = 递归栈中，2 = 已记忆化
            var spanState = [UInt8](repeating: 0, count: nodeCount)

            func computeSubtreeSpan(_ idx: Int) -> (minX: CGFloat, maxX: CGFloat, valid: Bool, hitCycle: Bool) {
                if spanState[idx] == 2 {
                    return (memoMinX[idx], memoMaxX[idx], memoHasSpan[idx], false)
                }
                if spanState[idx] == 1 {
                    return (0, 0, false, true)
                }
                spanState[idx] = 1

                var curMin = CGFloat.infinity
                var curMax = -CGFloat.infinity
                if isLaidOut[idx] {
                    curMin = barMinX[idx]
                    curMax = barMaxX[idx]
                }
                var sawCycle = false
                for childIdx in childrenByNodeIdx[idx] {
                    let sub = computeSubtreeSpan(childIdx)
                    if sub.hitCycle { sawCycle = true }
                    if sub.valid {
                        if sub.minX < curMin { curMin = sub.minX }
                        if sub.maxX > curMax { curMax = sub.maxX }
                    }
                }
                let valid = curMin <= curMax
                if !sawCycle {
                    memoMinX[idx] = curMin
                    memoMaxX[idx] = curMax
                    memoHasSpan[idx] = valid
                    spanState[idx] = 2
                } else {
                    spanState[idx] = 0
                }
                return (curMin, curMax, valid, sawCycle)
            }

            func computeCyclicSpanBFS(_ rootIdx: Int, directChildren: [Int]) -> ClosedRange<CGFloat>? {
                var curMin = CGFloat.infinity
                var curMax = -CGFloat.infinity
                if isLaidOut[rootIdx] {
                    curMin = barMinX[rootIdx]
                    curMax = barMaxX[rootIdx]
                }
                var seen: Set<Int> = [rootIdx]
                var queue = directChildren
                while let current = queue.popLast() {
                    guard seen.insert(current).inserted else { continue }
                    if isLaidOut[current] {
                        if barMinX[current] < curMin { curMin = barMinX[current] }
                        if barMaxX[current] > curMax { curMax = barMaxX[current] }
                    }
                    let next = childrenByNodeIdx[current]
                    if !next.isEmpty { queue.append(contentsOf: next) }
                }
                return curMin <= curMax ? (curMin...curMax) : nil
            }

            for idx in 0..<nodeCount {
                let directChildren = childrenByNodeIdx[idx]
                guard !directChildren.isEmpty, isLaidOut[idx] else { continue }

                let computed = computeSubtreeSpan(idx)
                let finalSpan: ClosedRange<CGFloat>?
                if computed.hitCycle {
                    finalSpan = computeCyclicSpanBFS(idx, directChildren: directChildren)
                } else if computed.valid {
                    finalSpan = computed.minX...computed.maxX
                } else {
                    finalSpan = nil
                }
                if let finalSpan {
                    let g = rowGroupIdx[idx]
                    let r = rowEntryIdx[idx]
                    if g >= 0 && r >= 0 {
                        groups[g].rows[r].summarySpan = finalSpan
                    }
                }

                var childCenters: [CGFloat] = []
                childCenters.reserveCapacity(directChildren.count)
                for childIdx in directChildren where isLaidOut[childIdx] {
                    childCenters.append(barCenterY[childIdx])
                }
                if childCenters.count > 1 {
                    childCenters.sort()
                }
                if let lastChildY = childCenters.last {
                    parentLinks.append(ParentLink(
                        parentID: nodes[idx].id,
                        projectID: nodes[idx].projectID,
                        x: max(2, barMinX[idx] - 10),
                        topY: barCenterY[idx],
                        bottomY: lastChildY,
                        childCenters: childCenters))
                }
            }
        }

        let size = CGSize(
            width: headerWidth + timelineWidth,
            height: max(y + 16, 300)
        )

        // 全部关联边（覆盖先决依赖、共用证据、排期冲突、关联参考）
        var edges: [NetworkLayout.Edge] = []
        edges.reserveCapacity(links.count)
        for link in links {
            guard let srcIdx = nodeIndexByID[link.sourceNodeID],
                  let dstIdx = nodeIndexByID[link.targetNodeID],
                  hasLinkAnchor[srcIdx],
                  hasLinkAnchor[dstIdx] else { continue }
            let isCross = nodes[srcIdx].projectID != nodes[dstIdx].projectID
            if !isCross && collapsedProjectIDs.contains(nodes[srcIdx].projectID) {
                continue
            }
            let from = CGPoint(x: linkMaxX[srcIdx], y: linkCenterY[srcIdx])
            let to = CGPoint(x: linkMinX[dstIdx], y: linkCenterY[dstIdx])
            let geometry = NetworkLayout.edgeGeometry(from: from, to: to, crossProject: isCross, detourHeight: rowHeight * 0.5)
            let touches = relatedNodeIDs.map { $0.contains(link.targetNodeID) && $0.contains(link.sourceNodeID) } ?? true
            edges.append(NetworkLayout.Edge(
                fromID: link.sourceNodeID,
                toID: link.targetNodeID,
                kind: .dependency,
                linkID: link.id,
                linkKind: link.kind,
                note: link.note.isEmpty ? nil : link.note,
                labelPoint: geometry.midpoint,
                line: geometry.path,
                arrow: NetworkLayout.arrowHead(at: to, size: 6.5),
                bounds: geometry.bounds,
                isCrossProject: isCross,
                touchesSelection: touches))
        }

        let todayX: CGFloat? = {
            let tx = x(for: today)
            return (tx >= 0 && tx <= timelineWidth) ? tx : nil
        }()

        return Result(
            groups: groups, totalRowCount: totalRowCount, size: size, timelineWidth: timelineWidth,
            rawTimelineWidth: rawTimelineWidth,
            weekMarks: weekMarks, weekendRanges: weekendRanges, todayX: todayX,
            edges: edges, parentLinks: parentLinks, origin: origin)
    }
}
