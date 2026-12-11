import Foundation

/// 甘特拖拽改期的纯日期运算：与 SwiftUI 布局彻底分离，供视图与无 UI 自检共用。
enum NodeScheduleMath {
    enum DragMode: Equatable {
        case move
        case resizeEnd
    }

    /// 横向拖动像素 → 整天数（四舍五入，半日以内归零）。
    static func dayDelta(translationX: CGFloat, pxPerDay: CGFloat) -> Int {
        guard translationX.isFinite, pxPerDay.isFinite, pxPerDay > 0 else { return 0 }
        let scale = max(1, pxPerDay)
        let raw = (translationX / scale).rounded()
        guard raw.isFinite,
              raw >= CGFloat(Int.min / 2),
              raw <= CGFloat(Int.max / 2) else {
            return 0
        }
        return Int(raw)
    }

    /// 按拖拽模式计算新起止日期：保留时分秒，里程碑始终 end == start。
    static func shiftedDates(
        for node: Node,
        mode: DragMode,
        deltaDays: Int,
        calendar: Calendar = .current
    ) -> (start: Date, end: Date) {
        guard deltaDays != 0 else { return (node.start, node.end) }

        switch mode {
        case .move:
            let newStart = calendar.date(byAdding: .day, value: deltaDays, to: node.start)
                ?? node.start
            if node.isMilestone {
                return (newStart, newStart)
            }
            var newEnd = calendar.date(byAdding: .day, value: deltaDays, to: node.end)
                ?? node.end
            if node.includesTime && node.end > node.start && newEnd <= newStart {
                let duration = node.end.timeIntervalSince(node.start)
                if duration.isFinite && duration > 0 {
                    newEnd = newStart.addingTimeInterval(duration)
                }
            }
            return (newStart, max(newStart, newEnd))

        case .resizeEnd:
            guard !node.isMilestone else { return (node.start, node.end) }
            let candidateEnd = calendar.date(byAdding: .day, value: deltaDays, to: node.end)
                ?? node.end
            return (node.start, max(node.start, candidateEnd))
        }
    }
}
