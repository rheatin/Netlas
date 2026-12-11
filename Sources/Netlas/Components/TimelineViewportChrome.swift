import Observation
import SwiftUI

/// 时间轴顶栏：与内容一起横向滚动，纵向保持随内容滚动。
/// 首个可见周以及每年 1 月都显示年份，避免用户只能看到月日。
struct TimelineViewportHeader: View {
    let layout: GanttLayout.Result
    let pxPerDay: CGFloat
    let headerWidth: CGFloat

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color(nsColor: .controlBackgroundColor)
                .frame(width: layout.size.width, height: GanttLayout.weekHeaderHeight)

            ForEach(Array(layout.weekMarks.enumerated()), id: \.offset) { index, mark in
                if !isHiddenByTodayLabel(mark) {
                    let label = (isFirstVisible(mark) || isYearStart(mark.date))
                        ? "\(Calendar.current.component(.year, from: mark.date))年\(mark.label)"
                        : mark.label
                    Text(label)
                        .font(isFirstVisible(mark) ? .caption.bold() : .caption)
                        .foregroundStyle(isFirstVisible(mark) ? .primary : .secondary)
                        .frame(width: pxPerDay * 7, alignment: .leading)
                        .padding(.leading, 4)
                        .offset(x: headerWidth + mark.x, y: 0)
                        .frame(height: GanttLayout.weekHeaderHeight)
                }
            }

            if let todayX = layout.todayX {
                Text("今天")
                    .font(.caption2)
                    .fontWeight(.semibold)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.red, in: RoundedRectangle(cornerRadius: 4))
                    .frame(width: 40, alignment: .trailing)
                    .offset(x: headerWidth + todayX - 44, y: 3)
            }
        }
    }

    private func isFirstVisible(_ mark: GanttLayout.Result.WeekMark) -> Bool {
        layout.weekMarks.first(where: {
            !isHiddenByTodayLabel($0) && !isBeforeHeader($0)
        }).map {
            $0.x == mark.x
        } ?? false
    }

    private func isBeforeHeader(_ mark: GanttLayout.Result.WeekMark) -> Bool {
        mark.x + headerWidth < -pxPerDay * 7
    }

    private func isHiddenByTodayLabel(_ mark: GanttLayout.Result.WeekMark) -> Bool {
        guard let todayX = layout.todayX else { return false }
        let distance = todayX - mark.x
        return distance >= 0 && distance < 60
    }

    private func isYearStart(_ date: Date) -> Bool {
        Calendar.current.component(.month, from: date) == 1
    }
}

/// 时间轴悬浮日期的延迟展示状态。
///
/// 鼠标移动是 120Hz 高频事件，因此光标位置只写入引用盒；真正显示后，
/// 也只有这一小块浮层观察它，不会让甘特/网络图正文重新求值。
@MainActor
@Observable
final class TimelineHoverDateModel {
    private(set) var date: Date?
    private(set) var point: CGPoint?

    @ObservationIgnored private var pendingDate: Date?
    @ObservationIgnored private var pendingPoint: CGPoint?
    @ObservationIgnored private var revealTask: Task<Void, Never>?

    /// 空白时间轴上的悬浮更新。
    ///
    /// 只有指针完全停稳约半秒才出现；任何超过 2pt 的移动都会立刻隐藏
    /// 并重新计时。这样快速掠过时间轴不会闪出日期，干扰阅读。
    func update(viewportPoint: CGPoint, date: Date) {
        if let last = pendingPoint {
            let dx = viewportPoint.x - last.x
            let dy = viewportPoint.y - last.y
            if dx * dx + dy * dy < 4 {
                return
            }
        }

        pendingPoint = viewportPoint
        pendingDate = date

        revealTask?.cancel()
        revealTask = nil
        if self.date != nil { self.date = nil }
        if self.point != nil { self.point = nil }
        scheduleReveal()
    }

    func hide() {
        revealTask?.cancel()
        revealTask = nil
        pendingDate = nil
        pendingPoint = nil
        if date != nil { date = nil }
        if point != nil { point = nil }
    }

    private func scheduleReveal() {
        revealTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(520))
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            defer { self.revealTask = nil }
            guard let pendingDate = self.pendingDate,
                  let pendingPoint = self.pendingPoint else { return }
            self.date = pendingDate
            self.point = pendingPoint
        }
    }
}

/// 跟随光标的完整日期胶囊。仅观察 `TimelineHoverDateModel`，
/// 不参与甘特/网络图的布局与滚动重建。
struct TimelineHoverDateOverlay: View {
    let model: TimelineHoverDateModel

    var body: some View {
        if let date = model.date, let point = model.point {
            GeometryReader { proxy in
                let halfWidth: CGFloat = 92
                let x = min(
                    max(point.x + 18, halfWidth),
                    max(halfWidth, proxy.size.width - halfWidth)
                )
                let preferredY = point.y > 72 ? point.y - 30 : point.y + 38
                let y = min(
                    max(preferredY, 22),
                    max(22, proxy.size.height - 22)
                )

                HStack(spacing: 5) {
                    Image(systemName: "calendar")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text(DateFormats.fullDay.string(from: date))
                        .font(.system(size: 11, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    Color(nsColor: .windowBackgroundColor).opacity(0.97),
                    in: Capsule()
                )
                .overlay {
                    Capsule()
                        .strokeBorder(Color.accentColor.opacity(0.42), lineWidth: 1.1)
                }
                .shadow(color: .black.opacity(0.16), radius: 7, y: 2)
                .position(x: x, y: y)
            }
            .allowsHitTesting(false)
        }
    }
}

/// 视口外更早/更晚节点的高对比提示按钮。
/// 用实色而不是灰色材质，避免在深色画布上被当成普通标签忽略。
struct TimelineCuePill: View {
    let title: String
    let date: Date
    let systemImage: String
    let tint: Color
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .bold))
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                Text(DateFormats.yearMonth.string(from: date))
                    .font(.system(size: 10.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.82))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 4.5)
            .background(
                Capsule().fill(
                    LinearGradient(
                        colors: [tint, tint.opacity(0.82)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            )
            .overlay {
                Capsule()
                    .strokeBorder(.white.opacity(0.22), lineWidth: 0.8)
            }
            .shadow(color: tint.opacity(0.34), radius: 6, y: 2)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
