import Foundation

/// 甘特/网络图节点在时间轴上的横向位置与日期，用于计算视口外提示，不参与布局计算。
struct TimelineViewportMarker: Equatable, Sendable {
    let nodeID: UUID?
    let minX: CGFloat
    let maxX: CGFloat
    let startDate: Date
    let endDate: Date

    init(
        nodeID: UUID? = nil,
        minX: CGFloat,
        maxX: CGFloat,
        startDate: Date,
        endDate: Date
    ) {
        self.nodeID = nodeID
        self.minX = minX
        self.maxX = maxX
        self.startDate = startDate
        self.endDate = endDate
    }
}

/// 当前视口左右两侧被隐藏的节点摘要（同时保留极值端点与单步步进目标）。
struct TimelineOffscreenSummary: Equatable, Sendable {
    let earlierCount: Int
    let earlierDate: Date?
    let earlierNodeID: UUID?
    let earlierStepDate: Date?
    let earlierStepNodeID: UUID?
    let earlierStepX: CGFloat?
    let laterCount: Int
    let laterDate: Date?
    let laterNodeID: UUID?
    let laterStepDate: Date?
    let laterStepNodeID: UUID?
    let laterStepX: CGFloat?

    init(
        earlierCount: Int,
        earlierDate: Date?,
        earlierNodeID: UUID?,
        earlierStepDate: Date? = nil,
        earlierStepNodeID: UUID? = nil,
        earlierStepX: CGFloat? = nil,
        laterCount: Int,
        laterDate: Date?,
        laterNodeID: UUID?,
        laterStepDate: Date? = nil,
        laterStepNodeID: UUID? = nil,
        laterStepX: CGFloat? = nil
    ) {
        self.earlierCount = earlierCount
        self.earlierDate = earlierDate
        self.earlierNodeID = earlierNodeID
        self.earlierStepDate = earlierStepDate
        self.earlierStepNodeID = earlierStepNodeID
        self.earlierStepX = earlierStepX
        self.laterCount = laterCount
        self.laterDate = laterDate
        self.laterNodeID = laterNodeID
        self.laterStepDate = laterStepDate
        self.laterStepNodeID = laterStepNodeID
        self.laterStepX = laterStepX
    }

    var isEmpty: Bool {
        earlierCount == 0 && laterCount == 0
    }
}

/// 时间轴初始视口与越界提示的纯数学实现。
enum TimelineViewportMath {
    private struct DateCluster {
        var firstStart: Date
        var lastStart: Date
        var end: Date
        var starts: [Date]

        var count: Int { starts.count }
        var middle: Date { starts[starts.count / 2] }

        func distance(to date: Date) -> TimeInterval {
            if date < firstStart { return firstStart.timeIntervalSince(date) }
            if date > end { return date.timeIntervalSince(end) }
            return 0
        }
    }

    /// 首次打开时间轴时的锚点日期。
    ///
    /// 排序规则（按你的要求）：离当前时间最近的节点簇优先，密度只在时间距离相同时
    /// 作为第二排序键。这样不会为了“节点多”跳到很远的历史区，同时远处内容仍由
    /// 左右两侧的离屏提示兜底。
    static func initialAnchorDate(
        nodes: [Node],
        now: Date,
        calendar: Calendar = .current
    ) -> Date {
        guard !nodes.isEmpty else { return now }

        var clusters: [DateCluster] = []
        let sorted = nodes.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        for node in sorted {
            let start = calendar.startOfDay(for: node.start)
            let end = calendar.startOfDay(for: max(node.start, node.end))
            if var last = clusters.last,
               let clusterLimit = calendar.date(byAdding: .day, value: 45, to: last.lastStart),
               start <= clusterLimit {
                last.lastStart = start
                last.end = max(last.end, end)
                last.starts.append(start)
                clusters[clusters.count - 1] = last
            } else {
                clusters.append(DateCluster(
                    firstStart: start,
                    lastStart: start,
                    end: end,
                    starts: [start]
                ))
            }
        }

        guard var best = clusters.first else { return now }
        for cluster in clusters.dropFirst() {
            let distance = cluster.distance(to: now)
            let bestDistance = best.distance(to: now)
            if distance < bestDistance
                || (distance == bestDistance && cluster.count > best.count)
                || (distance == bestDistance && cluster.count == best.count
                    && abs(cluster.middle.timeIntervalSince(now))
                        < abs(best.middle.timeIntervalSince(now))) {
                best = cluster
            }
        }

        if now >= best.firstStart && now <= best.end {
            return now
        }
        return best.middle
    }

    /// 统计视口左右两侧被隐藏的节点数量、极值端点（最早/最晚）与单步步进目标（紧邻视口外最近节点）。
    /// 包含视口边缘的节点不算越界，避免滚动时提示闪烁。
    static func offscreenSummary(
        markers: [TimelineViewportMarker],
        visibleMinX: CGFloat,
        visibleMaxX: CGFloat,
        tolerance: CGFloat = 8
    ) -> TimelineOffscreenSummary {
        var earlierCount = 0
        var earlierDate: Date?
        var earlierNodeID: UUID?
        var earlierStepDate: Date?
        var earlierStepNodeID: UUID?
        var earlierStepX: CGFloat?

        var laterCount = 0
        var laterDate: Date?
        var laterNodeID: UUID?
        var laterStepDate: Date?
        var laterStepNodeID: UUID?
        var laterStepX: CGFloat?

        for marker in markers {
            if marker.maxX < visibleMinX + tolerance {
                earlierCount += 1
                if earlierDate == nil || marker.startDate < earlierDate! {
                    earlierDate = marker.startDate
                    earlierNodeID = marker.nodeID
                }
                if earlierStepX == nil
                    || marker.maxX > earlierStepX!
                    || (marker.maxX == earlierStepX! && marker.startDate > earlierStepDate!) {
                    earlierStepX = marker.maxX
                    earlierStepDate = marker.startDate
                    earlierStepNodeID = marker.nodeID
                }
            } else if marker.minX > visibleMaxX - tolerance {
                laterCount += 1
                if laterDate == nil || marker.endDate > laterDate! {
                    laterDate = marker.endDate
                    laterNodeID = marker.nodeID
                }
                if laterStepX == nil
                    || marker.minX < laterStepX!
                    || (marker.minX == laterStepX! && marker.startDate < laterStepDate!) {
                    laterStepX = marker.minX
                    laterStepDate = marker.startDate
                    laterStepNodeID = marker.nodeID
                }
            }
        }

        return TimelineOffscreenSummary(
            earlierCount: earlierCount,
            earlierDate: earlierDate,
            earlierNodeID: earlierNodeID,
            earlierStepDate: earlierStepDate,
            earlierStepNodeID: earlierStepNodeID,
            earlierStepX: earlierStepX,
            laterCount: laterCount,
            laterDate: laterDate,
            laterNodeID: laterNodeID,
            laterStepDate: laterStepDate,
            laterStepNodeID: laterStepNodeID,
            laterStepX: laterStepX
        )
    }

    /// 连续悬浮坐标 → 时间轴日期。
    ///
    /// `contentX` 是滚动内容坐标（`onContinuousHover` 的本地坐标），
    /// `leadingInset` 是行头列/内容内边距；不足一个像素也按当天算，
    /// 确保悬浮读数与周头、今天线使用同一套日期基准。
    static func date(
        atContentX contentX: CGFloat,
        origin: Date,
        pxPerDay: CGFloat,
        leadingInset: CGFloat,
        calendar: Calendar = .current
    ) -> Date? {
        guard contentX.isFinite,
              pxPerDay.isFinite,
              leadingInset.isFinite,
              origin.timeIntervalSinceReferenceDate.isFinite,
              pxPerDay > 0,
              contentX >= leadingInset else { return nil }
        let rawOffset = floor((contentX - leadingInset) / pxPerDay)
        guard rawOffset.isFinite,
              rawOffset >= CGFloat(Int.min / 2),
              rawOffset <= CGFloat(Int.max / 2) else {
            return nil
        }
        let dayOffset = Int(rawOffset)
        return calendar.date(
            byAdding: .day,
            value: dayOffset,
            to: calendar.startOfDay(for: origin)
        )
    }
}
