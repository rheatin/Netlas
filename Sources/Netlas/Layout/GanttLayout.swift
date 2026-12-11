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

    /// 拖拽像素 → 整天数；实现委托给 Foundation-only 的 `NodeScheduleMath`
    /// （StoreCheck 无需编译本文件即可测试同一套数学）。
    static func dayDelta(translationX: CGFloat, pxPerDay: CGFloat) -> Int {
        NodeScheduleMath.dayDelta(translationX: translationX, pxPerDay: pxPerDay)
    }

    /// 拖拽预览/提交用的日期偏移；规则见 `NodeScheduleMath.shiftedDates`。
    static func shiftedDates(
        for node: Node,
        mode: DragMode,
        deltaDays: Int,
        calendar: Calendar = .current
    ) -> (start: Date, end: Date) {
        NodeScheduleMath.shiftedDates(
            for: node,
            mode: mode,
            deltaDays: deltaDays,
            calendar: calendar
        )
    }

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

    struct GroupRows {
        let project: Project
        let rows: [RowEntry]
        /// 分组头 y（相对内容原点）
        let headerY: CGFloat
        /// 分组整体高度
        let height: CGFloat
    }

    struct Result {
        typealias WeekMark = (x: CGFloat, label: String, date: Date)

        let groups: [GroupRows]
        /// 内容总尺寸（含左侧行头列）
        let size: CGSize
        /// 时间轴区域宽度（不含行头列）
        let timelineWidth: CGFloat
        /// 每周一的 x（相对时间轴区域原点）与标签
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
        headerWidth: CGFloat = GanttLayout.headerWidth
    ) -> Result {
        let calendar = Calendar.current
        let minStart = nodes.map(\.start).min() ?? today
        let maxEnd = nodes.map(\.end).max() ?? today
        // 起点对齐到所在周的周一，终点对齐到周日
        let startMonday = startOfWeek(calendar.startOfDay(for: minStart))
        let endSunday = calendar.date(byAdding: .day, value: 6, to: startOfWeek(calendar.startOfDay(for: maxEnd)))!
        let origin = startMonday
        let totalDays = max(7, calendar.dateComponents([.day], from: origin, to: endSunday).day ?? 7) + 1
        let timelineWidth = CGFloat(totalDays) * pxPerDay

        func x(for date: Date) -> CGFloat {
            let days = calendar.dateComponents([.day], from: origin, to: calendar.startOfDay(for: date)).day ?? 0
            return CGFloat(days) * pxPerDay
        }

        // 周标记与周末区间
        var weekMarks: [(x: CGFloat, label: String, date: Date)] = []
        var weekendRanges: [ClosedRange<CGFloat>] = []
        var cursor = origin
        let labelFormatter = DateFormats.weekday
        while cursor <= endSunday {
            weekMarks.append((
                x: x(for: cursor),
                label: labelFormatter.string(from: cursor),
                date: cursor
            ))
            // 本周六日
            let sat = calendar.date(byAdding: .day, value: 5, to: cursor)!
            let sun = calendar.date(byAdding: .day, value: 6, to: cursor)!
            weekendRanges.append(x(for: sat)...(x(for: sun) + pxPerDay))
            cursor = calendar.date(byAdding: .day, value: 7, to: cursor)!
        }

        // 行：分组 + 子任务缩进
        var groups: [GroupRows] = []
        var y: CGFloat = weekHeaderHeight
        var barRects: [UUID: (rect: CGRect, rowCenterY: CGFloat, node: Node)] = [:]
        for project in projects {
            let projectNodes = nodes.filter { $0.projectID == project.id }
            guard !projectNodes.isEmpty else { continue }
            let headerY = y
            y += groupHeaderHeight
            var rows: [RowEntry] = []
            let projectNodeIDs = Set(projectNodes.map(\.id))
            let topLevel = projectNodes
                .filter { $0.parentID == nil || !projectNodeIDs.contains($0.parentID!) }
                .sorted { ($0.start, $0.title, $0.end) < ($1.start, $1.title, $1.end) }
            var visited: Set<UUID> = []
            for node in topLevel {
                appendRow(node, indent: 0, rows: &rows, y: &y, projectNodes: projectNodes, visited: &visited, x: x, pxPerDay: pxPerDay, barRects: &barRects)
            }
            // 防环兜底：未访问到的按时间序补在末尾
            for node in projectNodes.sorted(by: { ($0.start, $0.title, $0.end) < ($1.start, $1.title, $1.end) }) where !visited.contains(node.id) {
                appendRow(node, indent: 0, rows: &rows, y: &y, projectNodes: projectNodes, visited: &visited, x: x, pxPerDay: pxPerDay, barRects: &barRects)
            }
            let height = y - headerY
            groups.append(GroupRows(project: project, rows: rows, headerY: headerY, height: height))
        }

        // 父子结构（barRects 已完整）：汇总跨度 + 树形连接线
        var summarySpans: [UUID: ClosedRange<CGFloat>] = [:]
        var parentLinks: [ParentLink] = []
        for node in nodes {
            let directChildren = nodes.filter { $0.parentID == node.id && $0.projectID == node.projectID }
            guard !directChildren.isEmpty, let parentInfo = barRects[node.id] else { continue }
            // 整族（父 + 全部后代）x 范围
            var family: [Node] = [node]
            var seenFamily: Set<UUID> = [node.id]
            var queue = directChildren
            while let current = queue.popLast() {
                guard seenFamily.insert(current.id).inserted else { continue }
                family.append(current)
                queue.append(contentsOf: nodes.filter { $0.parentID == current.id && $0.projectID == node.projectID })
            }
            let familyRects = family.compactMap { barRects[$0.id]?.rect }
            if let minX = familyRects.map(\.minX).min(), let maxX = familyRects.map(\.maxX).max() {
                summarySpans[node.id] = minX...maxX
            }
            let childCenters = directChildren.compactMap { barRects[$0.id]?.rowCenterY }.sorted()
            if let lastChildY = childCenters.max() {
                parentLinks.append(ParentLink(
                    parentID: node.id,
                    projectID: node.projectID,
                    x: max(2, parentInfo.rect.minX - 10),
                    topY: parentInfo.rowCenterY,
                    bottomY: lastChildY,
                    childCenters: childCenters))
            }
        }
        if !summarySpans.isEmpty {
            groups = groups.map { group in
                let patchedRows = group.rows.map { row -> RowEntry in
                    var row = row
                    row.summarySpan = summarySpans[row.node.id]
                    return row
                }
                return GroupRows(project: group.project, rows: patchedRows, headerY: group.headerY, height: group.height)
            }
        }

        let size = CGSize(
            width: headerWidth + timelineWidth + 40,
            height: max(y + 16, 300)
        )

        // 全部关联边（覆盖先决依赖、共用证据、排期冲突、关联参考）
        var edges: [NetworkLayout.Edge] = []
        for link in links {
            guard let source = barRects[link.sourceNodeID],
                  let target = barRects[link.targetNodeID] else { continue }
            let from = CGPoint(x: source.rect.maxX, y: source.rowCenterY)
            let to = CGPoint(x: target.rect.minX, y: target.rowCenterY)
            let isCross = source.node.projectID != target.node.projectID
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
                isCrossProject: isCross,
                touchesSelection: touches))
        }

        let todayX: CGFloat? = {
            let tx = x(for: today)
            return (tx >= 0 && tx <= timelineWidth) ? tx : nil
        }()

        return Result(
            groups: groups, size: size, timelineWidth: timelineWidth,
            weekMarks: weekMarks, weekendRanges: weekendRanges, todayX: todayX,
            edges: edges, parentLinks: parentLinks, origin: origin)
    }

    private static func appendRow(
        _ node: Node, indent: CGFloat, rows: inout [RowEntry], y: inout CGFloat,
        projectNodes: [Node], visited: inout Set<UUID>, x: (Date) -> CGFloat, pxPerDay: CGFloat,
        barRects: inout [UUID: (rect: CGRect, rowCenterY: CGFloat, node: Node)]
    ) {
        guard visited.insert(node.id).inserted else { return }
        let rowCenterY = y + rowHeight / 2
        let startX = x(node.start)
        let endX = x(node.end) + pxPerDay // 含结束当天
        let barWidth = max(10, endX - startX)
        let barRect = CGRect(x: startX, y: rowCenterY - barHeight / 2, width: barWidth, height: barHeight)
        let milestoneCenter = node.isMilestone ? CGPoint(x: startX + pxPerDay / 2, y: rowCenterY) : nil
        rows.append(RowEntry(node: node, y: rowCenterY, indent: indent, barRect: barRect, milestoneCenter: milestoneCenter))
        barRects[node.id] = (barRect, rowCenterY, node)
        y += rowHeight + rowGap
        // 子任务与条件分支紧跟父节点
        let children = projectNodes.filter { $0.parentID == node.id }
            .sorted { ($0.start, $0.title, $0.end) < ($1.start, $1.title, $1.end) }
        for child in children {
            appendRow(child, indent: indent + indentPerLevel, rows: &rows, y: &y, projectNodes: projectNodes, visited: &visited, x: x, pxPerDay: pxPerDay, barRects: &barRects)
        }
    }

    /// 给定日期所在周的周一
    private static func startOfWeek(_ date: Date) -> Date {
        let calendar = Calendar.current
        let weekday = calendar.component(.weekday, from: date) // 1=周日
        let daysFromMonday = (weekday + 5) % 7
        return calendar.date(byAdding: .day, value: -daysFromMonday, to: date)!
    }
}
