import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// 时间轴顶栏：按水平视口 O(log W + visible) 裁剪，仅渲染可见周刻度；
/// 首个可见周以及每年 1 月显示年份，使用预计算标签避免滚动帧调用 Calendar。
struct TimelineViewportHeader: View {
    let layout: GanttLayout.Result
    let pxPerDay: CGFloat
    let headerWidth: CGFloat
    var offsetX: CGFloat = 0
    var viewportWidth: CGFloat = .greatestFiniteMagnitude

    var body: some View {
        let effectiveWidth = viewportWidth.isFinite ? max(1, viewportWidth) : layout.size.width
        let weekWidth = max(1, pxPerDay * 7)
        let visibleMinMarkX = offsetX - weekWidth
        let visibleMaxMarkX = offsetX + effectiveWidth - headerWidth + weekWidth
        let range = visibleWeekRange(minMarkX: visibleMinMarkX, maxMarkX: visibleMaxMarkX)
        let firstVisibleIndex = resolveFirstVisibleIndex(in: range)

        ZStack(alignment: .topLeading) {
            NetlasTheme.Surface.headerBar
                .frame(width: effectiveWidth, height: GanttLayout.weekHeaderHeight)

            ForEach(range, id: \.self) { index in
                let mark = layout.weekMarks[index]
                if !isHiddenByTodayLabel(mark) {
                    let isFirst = index == firstVisibleIndex
                    let label = (isFirst || mark.isYearStart) ? mark.yearLabel : mark.label
                    Text(label)
                        .font(isFirst ? NetlasTheme.TypeScale.captionCompact.weight(.bold) : NetlasTheme.TypeScale.captionCompact)
                        .foregroundStyle(isFirst ? NetlasTheme.Text.primary : NetlasTheme.Text.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                        .allowsTightening(true)
                        .frame(width: max(1, weekWidth - NetlasTheme.Space.s4), alignment: .leading)
                        .padding(.leading, NetlasTheme.Space.s4)
                        .offset(x: headerWidth + mark.x - offsetX, y: 0)
                        .frame(height: GanttLayout.weekHeaderHeight)
                }
            }

            if let todayX = layout.todayX {
                let badgeX = headerWidth + todayX - 44 - offsetX
                if badgeX >= -60 && badgeX <= effectiveWidth + 60 {
                    Text("今天")
                        .font(NetlasTheme.TypeScale.caption)
                        .foregroundStyle(.white)
                        .padding(.horizontal, NetlasTheme.Space.s4)
                        .padding(.vertical, NetlasTheme.Space.s2)
                        .background(NetlasTheme.Semantic.overdue.foreground, in: RoundedRectangle(cornerRadius: 4))
                        .frame(width: 40, alignment: .trailing)
                        .offset(x: badgeX, y: 3)
                }
            }
        }
        .frame(width: effectiveWidth, height: GanttLayout.weekHeaderHeight, alignment: .topLeading)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(NetlasTheme.Stroke.subtle)
                .frame(height: 1)
        }
        .clipped()
    }

    private func visibleWeekRange(minMarkX: CGFloat, maxMarkX: CGFloat) -> Range<Int> {
        let marks = layout.weekMarks
        guard !marks.isEmpty else { return 0..<0 }

        var lo = 0
        var hi = marks.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if marks[mid].x < minMarkX {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        let start = lo

        lo = start
        hi = marks.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if marks[mid].x <= maxMarkX {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return start..<lo
    }

    private func resolveFirstVisibleIndex(in range: Range<Int>) -> Int? {
        guard !range.isEmpty else { return nil }
        var fallback: Int?
        for index in range {
            let mark = layout.weekMarks[index]
            if isHiddenByTodayLabel(mark) { continue }
            if fallback == nil { fallback = index }
            if mark.x >= offsetX - 4 {
                return index
            }
        }
        return fallback
    }

    private func isHiddenByTodayLabel(_ mark: GanttLayout.Result.WeekMark) -> Bool {
        guard let todayX = layout.todayX else { return false }
        let distance = todayX - mark.x
        return distance >= 0 && distance < 60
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

    func handleHover(
        _ phase: HoverPhase,
        minX: CGFloat,
        maxX: CGFloat,
        origin: Date,
        pxPerDay: CGFloat,
        leadingInset: CGFloat,
        scrollOffset: CGPoint
    ) {
        switch phase {
        case .active(let location):
            guard location.x >= minX,
                  location.x <= maxX,
                  let date = TimelineViewportMath.date(
                      atContentX: location.x,
                      origin: origin,
                      pxPerDay: pxPerDay,
                      leadingInset: leadingInset
                  )
            else {
                hide()
                return
            }
            update(
                viewportPoint: CGPoint(x: location.x - scrollOffset.x, y: location.y - scrollOffset.y),
                date: date
            )
        case .ended:
            hide()
        }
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

                HStack(spacing: NetlasTheme.Space.s4) {
                    Image(systemName: "calendar")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text(DateFormats.fullDay.string(from: date))
                        .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(NetlasTheme.Text.primary)
                }
                .padding(.horizontal, NetlasTheme.Space.s8)
                .padding(.vertical, NetlasTheme.Space.s4)
                .background(
                    NetlasTheme.Surface.surfaceRaised,
                    in: Capsule()
                )
                .shadow(color: .black.opacity(0.16), radius: 10, y: 3)
                .position(x: x, y: y)
            }
            .allowsHitTesting(false)
        }
    }
}

/// 视口外更早/更晚节点的高对比提示按钮。
/// 用实色而不是灰色材质，避免在深色画布上被当成普通标签忽略。
struct TimelineCuePill: View {
    enum Direction {
        case earlier
        case later
    }

    let direction: Direction
    let count: Int
    let date: Date
    let tint: Color
    let help: String
    let action: () -> Void

    var body: some View {
        let monthText = DateFormats.yearMonth.string(from: date)
        Button(action: action) {
            HStack(spacing: NetlasTheme.Space.s4) {
                if direction == .earlier {
                    Image(systemName: "arrow.left")
                        .font(.system(size: 10, weight: .bold))
                    Text("更早 \(count)")
                        .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                        .monospacedDigit()
                    Text("·")
                        .font(NetlasTheme.TypeScale.caption)
                        .foregroundStyle(.white.opacity(0.68))
                    Text(monthText)
                        .font(NetlasTheme.TypeScale.caption)
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.86))
                } else {
                    Text(monthText)
                        .font(NetlasTheme.TypeScale.caption)
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.86))
                    Text("·")
                        .font(NetlasTheme.TypeScale.caption)
                        .foregroundStyle(.white.opacity(0.68))
                    Text("更晚 \(count)")
                        .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                        .monospacedDigit()
                    Image(systemName: "arrow.right")
                        .font(.system(size: 10, weight: .bold))
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, NetlasTheme.Space.s8)
            .padding(.vertical, NetlasTheme.Space.s4)
            .background(
                Capsule().fill(
                    LinearGradient(
                        colors: [tint, tint.opacity(0.82)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            )
            .shadow(color: tint.opacity(0.30), radius: 8, y: 3)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// 甘特/网络图共用的左右离屏节点提示栏。
/// 仅在自身 `body` 内读取滚动模型的可见范围，滚动时不触发外层画布重建，且零额外数组分配。
/// 默认单击按阶段单步推进到紧邻视口外的上一/下一节点，按住 `⌥ Option` 单击直达最早/最晚极值。
struct TimelineOffscreenCueBar: View {
    let markers: [TimelineViewportMarker]
    let visibleXRange: () -> (minX: CGFloat, maxX: CGFloat)?
    var earlierHelp: String = "向前推进到上一阶段（按住 ⌥ 直达最早）"
    var laterHelp: String = "向后推进到下一阶段（按住 ⌥ 直达最晚）"
    let onEarlier: (Date, UUID?, Bool) -> Void
    let onLater: (Date, UUID?, Bool) -> Void

    var body: some View {
        if let range = visibleXRange() {
            let summary = TimelineViewportMath.offscreenSummary(
                markers: markers,
                visibleMinX: range.minX,
                visibleMaxX: range.maxX
            )
            if !summary.isEmpty {
                HStack(spacing: 8) {
                    if summary.earlierCount > 0,
                       let extremeDate = summary.earlierDate,
                       let stepDate = summary.earlierStepDate ?? summary.earlierDate {
                        TimelineCuePill(
                            direction: .earlier,
                            count: summary.earlierCount,
                            date: stepDate,
                            tint: .orange,
                            help: earlierHelp,
                            action: {
                                let isExtreme = NSEvent.modifierFlags.contains(.option)
                                let targetDate = isExtreme ? extremeDate : stepDate
                                let targetNodeID = isExtreme
                                    ? summary.earlierNodeID
                                    : (summary.earlierStepNodeID ?? summary.earlierNodeID)
                                onEarlier(targetDate, targetNodeID, isExtreme)
                            }
                        )
                    }
                    if summary.laterCount > 0,
                       let extremeDate = summary.laterDate,
                       let stepDate = summary.laterStepDate ?? summary.laterDate {
                        TimelineCuePill(
                            direction: .later,
                            count: summary.laterCount,
                            date: stepDate,
                            tint: .blue,
                            help: laterHelp,
                            action: {
                                let isExtreme = NSEvent.modifierFlags.contains(.option)
                                let targetDate = isExtreme ? extremeDate : stepDate
                                let targetNodeID = isExtreme
                                    ? summary.laterNodeID
                                    : (summary.laterStepNodeID ?? summary.laterNodeID)
                                onLater(targetDate, targetNodeID, isExtreme)
                            }
                        )
                    }
                }
            }
        }
    }
}

// MARK: - Shared Semantic Edge Stroke Style

extension LinkKind {
    enum EdgeStrokeVariant {
        case gantt
        case network
        case relation
    }

    func edgeStrokeStyle(
        variant: EdgeStrokeVariant,
        isCrossProject: Bool,
        sourceAlert: Bool = false,
        isConflictHighlight: Bool = false,
        colorScheme: ColorScheme = .light
    ) -> (color: Color, stroke: StrokeStyle) {
        let cap: CGLineCap = variant == .relation ? .round : .butt
        if isConflictHighlight {
            return (.red, StrokeStyle(lineWidth: 2.6, lineCap: cap, dash: [4, 3]))
        }
        switch self {
        case .dependency:
            let color: Color = sourceAlert
                ? .red.opacity(0.85)
                : (variant == .gantt
                    ? (isCrossProject ? .secondary : .primary.opacity(0.75))
                    : .primary.opacity(0.82))
            let dash: [CGFloat]
            if !isCrossProject {
                dash = []
            } else {
                switch variant {
                case .gantt: dash = [5, 4]
                case .network: dash = [6, 4]
                case .relation: dash = [7, 5]
                }
            }
            return (color, StrokeStyle(lineWidth: variant == .gantt ? 1.75 : 2.0, lineCap: cap, dash: dash))
        case .sharedEvidence:
            return (.teal, StrokeStyle(lineWidth: variant == .gantt ? 1.85 : 2.0, lineCap: cap, dash: [6, 3, 2, 3]))
        case .conflict:
            return (.red, StrokeStyle(lineWidth: variant == .gantt ? 2.2 : 2.4, lineCap: cap, dash: [4, 3]))
        case .reference:
            let color: Color = NetlasTheme.Semantic.reference
                .opacity(variant != .gantt && colorScheme == .dark ? 1.0 : 0.85)
            let dash: [CGFloat] = variant == .relation ? [2, 4] : [3, 4]
            return (color, StrokeStyle(lineWidth: variant == .gantt ? 1.6 : 1.8, lineCap: cap, dash: dash))
        }
    }
}

extension NetworkLayout.Edge {
    func semanticStrokeStyle(
        variant: LinkKind.EdgeStrokeVariant,
        nodeByID: [UUID: Node],
        now: Date,
        colorScheme: ColorScheme = .light
    ) -> (color: Color, stroke: StrokeStyle) {
        let kind = linkKind ?? .dependency
        let sourceAlert = kind == .dependency
            && (nodeByID[fromID].map { $0.status == .blocked || $0.isOverdue(relativeTo: now) } ?? false)
        return kind.edgeStrokeStyle(
            variant: variant,
            isCrossProject: isCrossProject,
            sourceAlert: sourceAlert,
            colorScheme: colorScheme
        )
    }
}

// MARK: - Shared Scope Capsule & Scoped Empty State

/// 单案聚焦 / 案件集 / 侧栏筛选 状态胶囊：甘特、网络图、列表与风险收件箱共用唯一实现。
struct ScopeStatusCapsule: View {
    enum Style {
        case floatingGlass(focusLabel: String, contextSuffix: String)
        case toolbarChip
        case banner
    }

    private struct Descriptor {
        let tint: Color
        let dotColor: Color?
        let icon: String?
        let title: String
        let subtitle: String?
        let help: String
        let actionTitle: String
        let action: () -> Void
    }

    let store: AppStore
    let scopedProjectCount: Int
    let style: Style

    var body: some View {
        if let desc = resolveDescriptor() {
            switch style {
            case .floatingGlass, .toolbarChip:
                let isGlass = if case .floatingGlass = style { true } else { false }
                let focusedID = store.focusedProjectID.flatMap { store.project(with: $0) != nil ? $0 : nil }
                HStack(spacing: isGlass ? NetlasTheme.Space.s6 : NetlasTheme.Space.s4) {
                    Button(action: desc.action) {
                        HStack(spacing: isGlass ? NetlasTheme.Space.s6 : NetlasTheme.Space.s4) {
                            leadingBadge(desc, dotSize: isGlass ? 7 : 6, iconSize: 11, iconWeight: isGlass ? .semibold : .regular)
                            Text(desc.title)
                                .font(NetlasTheme.TypeScale.bodySmallMedium)
                                .foregroundStyle(NetlasTheme.Text.primary)
                                .lineLimit(1)
                            Image(systemName: "xmark")
                                .font(.system(size: isGlass ? 10 : 9, weight: .semibold))
                                .foregroundStyle(NetlasTheme.Text.secondary)
                        }
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(desc.help)

                    if let focusedID {
                        Rectangle()
                            .fill(NetlasTheme.Stroke.subtle)
                            .frame(width: 1, height: isGlass ? 12 : 11)

                        Button {
                            store.openCaseDossier(focusedID)
                        } label: {
                            Image(systemName: "doc.text.magnifyingglass")
                                .font(.system(size: isGlass ? 11 : 10, weight: .semibold))
                                .foregroundStyle(desc.tint)
                                .frame(width: isGlass ? 20 : 18, height: isGlass ? 20 : 18)
                                .contentShape(Circle())
                        }
                        .buttonStyle(NetlasInteractiveButtonStyle(
                            role: .ghost,
                            shape: .circle,
                            horizontalPadding: 0,
                            verticalPadding: 0
                        ))
                        .help("打开本案卷宗与操作记录（⌘⌥I）")
                    }
                }
                .padding(.leading, NetlasTheme.Space.s12)
                .padding(.trailing, focusedID != nil ? NetlasTheme.Space.s6 : NetlasTheme.Space.s12)
                .padding(.vertical, focusedID != nil ? (isGlass ? NetlasTheme.Space.s4 : 3) : (isGlass ? NetlasTheme.Space.s6 : NetlasTheme.Space.s4))
                .modifier(ScopeChipChrome(isGlass: isGlass, tint: desc.tint))

            case .banner:
                HStack(spacing: NetlasTheme.Space.s8) {
                    leadingBadge(desc, dotSize: 8, iconSize: 12, iconWeight: .semibold)
                    Text(desc.title)
                        .font(NetlasTheme.TypeScale.bodySmallSemibold)
                        .foregroundStyle(NetlasTheme.Text.primary)
                        .lineLimit(1)
                    if let subtitle = desc.subtitle {
                        Text(subtitle)
                            .font(NetlasTheme.TypeScale.captionRegular)
                            .foregroundStyle(NetlasTheme.Text.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: NetlasTheme.Space.s8)
                    if let focusedID = store.focusedProjectID, store.project(with: focusedID) != nil {
                        Button {
                            store.openCaseDossier(focusedID)
                        } label: {
                            Image(systemName: "doc.text.magnifyingglass")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .buttonStyle(NetlasInteractiveButtonStyle(
                            role: .subtle,
                            shape: .circle,
                            horizontalPadding: 5,
                            verticalPadding: 5
                        ))
                        .help("打开本案卷宗与操作记录（⌘⌥I）")
                    }
                    Button(desc.actionTitle, action: desc.action)
                        .font(NetlasTheme.TypeScale.bodySmallMedium)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                .padding(.horizontal, NetlasTheme.Space.s16)
                .padding(.vertical, NetlasTheme.Space.s8)
                .background(desc.tint.opacity(0.08), in: Capsule())
            }
        }
    }

    private struct ScopeChipChrome: ViewModifier {
        let isGlass: Bool
        let tint: Color

        func body(content: Content) -> some View {
            if isGlass {
                content
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
            } else {
                content
                    .background(NetlasTheme.Surface.surfaceRaised, in: Capsule())
            }
        }
    }

    @ViewBuilder
    private func leadingBadge(
        _ desc: Descriptor,
        dotSize: CGFloat,
        iconSize: CGFloat,
        iconWeight: Font.Weight
    ) -> some View {
        if let dotColor = desc.dotColor {
            Circle().fill(dotColor).frame(width: dotSize, height: dotSize)
        } else if let icon = desc.icon {
            Image(systemName: icon)
                .font(.system(size: iconSize, weight: iconWeight))
                .foregroundStyle(Color.accentColor)
        }
    }

    private func resolveDescriptor() -> Descriptor? {
        let group = store.activeCaseGroup
        if let focusedID = store.focusedProjectID {
            let project = store.project(with: focusedID)
            let accent = project?.displayColor ?? .accentColor
            switch style {
            case .floatingGlass(let focusLabel, let contextSuffix):
                return Descriptor(
                    tint: accent,
                    dotColor: accent,
                    icon: nil,
                    title: group == nil ? focusLabel : "返回案件集 · \(group?.name ?? "")",
                    subtitle: nil,
                    help: group == nil
                        ? "取消单案聚焦，\(contextSuffix.isEmpty ? "显示全部在办案件" : "查看全部在办案件\(contextSuffix)")"
                        : "返回案件集「\(group?.name ?? "")」总览",
                    actionTitle: "",
                    action: { store.focusedProjectID = nil }
                )
            case .toolbarChip:
                guard let project else { return nil }
                return Descriptor(
                    tint: accent,
                    dotColor: accent,
                    icon: nil,
                    title: group == nil ? "查看全部\(store.vocabulary.projectNoun)" : "返回案件集",
                    subtitle: nil,
                    help: group == nil
                        ? "退出「\(project.name)」聚焦，显示\(store.vocabulary.allProjectsTitle)"
                        : "返回案件集「\(group?.name ?? "")」总览",
                    actionTitle: "",
                    action: { withAnimation(.snappy(duration: 0.18)) { store.focusedProjectID = nil } }
                )
            case .banner:
                guard let project else { return nil }
                return Descriptor(
                    tint: accent,
                    dotColor: accent,
                    icon: nil,
                    title: group == nil
                        ? "正在聚焦「\(project.name)」"
                        : "案件集「\(group?.name ?? "")」· 正在查看「\(project.name)」",
                    subtitle: project.effectiveCaseNumber,
                    help: "",
                    actionTitle: group == nil ? "查看全部\(store.vocabulary.projectNoun)" : "返回案件集",
                    action: { withAnimation(.snappy(duration: 0.2)) { store.focusedProjectID = nil } }
                )
            }
        }
        if let group {
            let title: String
            let help: String
            switch style {
            case .floatingGlass(_, let contextSuffix):
                title = "案件集：\(group.name) · \(scopedProjectCount) 案"
                help = "退出案件集，\(contextSuffix.isEmpty ? "显示全部在办案件" : "查看全部在办案件\(contextSuffix)")"
            case .toolbarChip:
                title = "案件集：\(group.name) · \(scopedProjectCount) 案"
                help = "退出案件集，显示全部在办案件节点"
            case .banner:
                title = "案件集「\(group.name)」 · 共 \(scopedProjectCount) 件\(store.vocabulary.projectNoun)"
                help = ""
            }
            return Descriptor(
                tint: .accentColor,
                dotColor: nil,
                icon: "folder.fill",
                title: title,
                subtitle: nil,
                help: help,
                actionTitle: "退出案件集",
                action: { store.clearCaseFocus() }
            )
        }
        if store.caseFilter.isActive {
            let summaryText = store.caseFilter
                .summaryParts(personNames: store.personNameMap)
                .joined(separator: " · ")
            switch style {
            case .floatingGlass:
                return Descriptor(
                    tint: .accentColor,
                    dotColor: nil,
                    icon: nil,
                    title: "筛选：\(summaryText) (\(scopedProjectCount)案)",
                    subtitle: nil,
                    help: "清除侧栏筛选，显示全部在办案件",
                    actionTitle: "",
                    action: { store.resetCaseFilter() }
                )
            case .toolbarChip:
                return Descriptor(
                    tint: .accentColor,
                    dotColor: nil,
                    icon: "line.3.horizontal.decrease.circle.fill",
                    title: "侧栏筛选：\(summaryText)",
                    subtitle: nil,
                    help: "清除侧栏筛选，显示全部在办案件节点",
                    actionTitle: "",
                    action: { store.resetCaseFilter() }
                )
            case .banner:
                return Descriptor(
                    tint: .accentColor,
                    dotColor: nil,
                    icon: "line.3.horizontal.decrease.circle.fill",
                    title: "侧栏筛选中：\(summaryText) · 共 \(scopedProjectCount) 件\(store.vocabulary.projectNoun)",
                    subtitle: nil,
                    help: "",
                    actionTitle: "清除筛选",
                    action: { store.resetCaseFilter() }
                )
            }
        }
        return nil
    }
}

/// 甘特、网络图与列表共用的 4 分支作用域空状态（单案聚焦 / 案件集 / 侧栏筛选 / 全部或仅归档）。
struct ScopedNodesEmptyState: View {
    let store: AppStore
    let systemImage: String
    let viewNoun: String
    let unfocusLabel: String
    var emptyNodesDescription: String = "新建一个节点，开始规划你的案件时间轴。"

    var body: some View {
        let isFocused = store.focusedProjectID != nil
        let focusedGroup = store.activeCaseGroup
        let isGrouped = store.focusedProjectID == nil && focusedGroup != nil
        let isFiltered = store.focusedProjectID == nil && !isGrouped && store.caseFilter.isActive
        let focusedName = store.focusedProjectID.flatMap { store.project(with: $0)?.name }

        ContentUnavailableView {
            Label(
                isFocused
                    ? "「\(focusedName ?? "当前案件")」还没有节点"
                    : (isGrouped
                        ? "案件集「\(focusedGroup?.name ?? "")」暂无可显示的节点"
                        : (isFiltered
                            ? "当前侧栏筛选下暂无可显示的节点"
                            : (store.data.nodes.isEmpty ? "还没有节点" : "当前没有在办案件节点"))),
                systemImage: systemImage
            )
        } description: {
            Text(
                isFocused
                    ? (focusedGroup == nil
                        ? "可为该案件新建节点，或切回查看全部案件的\(viewNoun)。"
                        : "可为该案件新建节点，或返回案件集查看组内\(viewNoun)。")
                    : (isGrouped
                        ? "组内案件可能已归档或尚无节点，可退出案件集查看全部案件。"
                        : (isFiltered
                            ? "清除侧栏筛选，或调整关键词、单位、阶段与仅待办条件。"
                            : (store.data.nodes.isEmpty
                                ? emptyNodesDescription
                                : "所有包含节点的案件已归档，可切换显示已归档案件或新建节点。")))
            )
        } actions: {
            if isFocused {
                Button(focusedGroup == nil ? unfocusLabel : "返回案件集") {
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
            Button("新建节点") { _ = store.requestNewNode() }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WarmCanvasBackground())
    }
}

/// 推迟提醒快捷菜单：闹钟横幅与期限收件箱共用。
/// 使用原生 `.bordered` 按钮 + `.popover`，外观与相邻小号按钮严格一致，避免 `NSPopUpButton` 错位箭头。
struct SnoozeReminderMenu: View {
    let store: AppStore
    let nodeID: UUID
    let ruleID: UUID
    var labelFont: Font? = nil

    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "clock.arrow.circlepath")
                Text("推迟")
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .font(labelFont)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize()
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(SnoozeOption.allCases) { option in
                    CapsuleMenuOptionRow(
                        title: option.label,
                        systemImage: "clock"
                    ) {
                        store.snoozeReminder(nodeID: nodeID, ruleID: ruleID, option: option)
                        isPresented = false
                    }
                }
            }
            .padding(6)
            .frame(minWidth: 148)
        }
    }
}

// MARK: - Shared Capsule Menu, Filter Toggle & Inspector Width Metrics

/// 统一 Inspector 抽屉宽度与动态避让度量（读取 `@AppStorage("netlas.inspectorWidth")` 并钳制到 300...420）。
enum InspectorLayoutMetrics {
    static let widthStorageKey = "netlas.inspectorWidth"
    static let defaultWidth: Double = 344
    static let widthRange: ClosedRange<CGFloat> = 300...420

    static func clampedWidth(_ raw: Double) -> CGFloat {
        min(widthRange.upperBound, max(widthRange.lowerBound, CGFloat(raw)))
    }

    static func effectiveInset(isOpen: Bool, storedWidth: Double) -> CGFloat {
        isOpen ? clampedWidth(storedWidth) : 0
    }
}

private struct InspectorTrailingInsetModifier: ViewModifier {
    let isOpen: Bool
    let extra: CGFloat
    let asOffset: Bool

    @AppStorage(InspectorLayoutMetrics.widthStorageKey)
    private var storedWidth: Double = InspectorLayoutMetrics.defaultWidth

    private var effectiveInset: CGFloat {
        InspectorLayoutMetrics.effectiveInset(isOpen: isOpen, storedWidth: storedWidth)
    }

    func body(content: Content) -> some View {
        if asOffset {
            content.offset(x: -(effectiveInset + extra))
        } else {
            content.padding(.trailing, effectiveInset + extra)
        }
    }
}

extension View {
    /// 动态按当前 Inspector 宽度（300...420）追加右侧内边距，避免抽屉遮挡工具条、徽章或 HUD。
    func inspectorTrailingPadding(isOpen: Bool, extra: CGFloat = 0) -> some View {
        modifier(InspectorTrailingInsetModifier(isOpen: isOpen, extra: extra, asOffset: false))
    }

    /// 动态按当前 Inspector 宽度（300...420）向左平移浮动控件。
    func inspectorTrailingOffset(isOpen: Bool, extra: CGFloat = 0) -> some View {
        modifier(InspectorTrailingInsetModifier(isOpen: isOpen, extra: extra, asOffset: true))
    }
}

/// 胶囊菜单弹出列表中的单行选项：自带悬停高亮、对勾选中态与计数尾标。
struct CapsuleMenuOptionRow: View {
    let title: String
    var trailingText: String? = nil
    var systemImage: String? = nil
    var iconColor: Color = .secondary
    var isSelected: Bool = false
    var isDisabled: Bool = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button {
            guard !isDisabled else { return }
            action()
        } label: {
            HStack(spacing: NetlasTheme.Space.s8) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(NetlasTheme.TypeScale.caption)
                        .foregroundStyle(isDisabled ? Color.secondary.opacity(0.45) : (isSelected ? Color.accentColor : iconColor))
                        .frame(width: 15, alignment: .center)
                }

                Text(title)
                    .font(isSelected ? NetlasTheme.TypeScale.bodySmallSemibold : NetlasTheme.TypeScale.bodySmall)
                    .foregroundStyle(isDisabled ? NetlasTheme.Text.tertiary : NetlasTheme.Text.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 10)

                if let trailingText {
                    Text(trailingText)
                        .font(NetlasTheme.TypeScale.caption)
                        .monospacedDigit()
                        .foregroundStyle(NetlasTheme.Text.secondary)
                }

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, NetlasTheme.Space.s8)
            .padding(.vertical, NetlasTheme.Space.s6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
                    .fill(
                        isHovered && !isDisabled
                            ? Color.accentColor.opacity(0.14)
                            : (isSelected ? NetlasTheme.Control.fill : Color.clear)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { isHovered = $0 }
    }
}

/// 统一 24pt 胶囊下拉菜单按钮：用原生 `Button` + `.popover` 取代 macOS `Menu`（`NSPopUpButton`），
/// 彻底消除自定义 Capsule 背景被剥离以及下拉箭头跑到左侧（`⌄ 全部单位`）的视觉退化。
struct CapsuleMenuButton<PopoverContent: View>: View {
    let title: String
    var leadingSystemImage: String? = nil
    var isActive: Bool = false
    var accentColor: Color = .accentColor
    var maxTextWidth: CGFloat? = nil
    var horizontalPadding: CGFloat = 9
    var arrowEdge: Edge = .bottom
    var popoverMinWidth: CGFloat = 176
    var popoverMaxWidth: CGFloat = 300
    var popoverMaxHeight: CGFloat = 320
    var isDisabled: Bool = false
    /// 嵌入统一胶囊控制条时去除独立胶囊描边，仅保留含蓄的悬停 / 激活底色。
    var isFlush: Bool = false
    @ViewBuilder let popoverContent: (@escaping () -> Void) -> PopoverContent

    @State private var isPresented = false
    @State private var isHovered = false

    var body: some View {
        Button {
            guard !isDisabled else { return }
            isPresented.toggle()
        } label: {
            HStack(spacing: 4) {
                if let leadingSystemImage {
                    Image(systemName: leadingSystemImage)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(isActive ? accentColor : .secondary)
                }

                Text(title)
                    .font(isActive ? NetlasTheme.TypeScale.caption.weight(.semibold) : NetlasTheme.TypeScale.caption)
                    .foregroundStyle(isActive ? accentColor : NetlasTheme.Text.primary.opacity(0.84))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: maxTextWidth, alignment: .leading)

                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(isActive ? accentColor.opacity(0.85) : NetlasTheme.Text.secondary)
            }
            .padding(.horizontal, horizontalPadding)
            .frame(height: 24)
            .background(
                Capsule().fill(
                    isFlush
                        ? (isActive
                            ? accentColor.opacity(isHovered || isPresented ? 0.20 : 0.14)
                            : (isHovered || isPresented ? NetlasTheme.Control.hover : .clear))
                        : (isActive
                            ? accentColor.opacity(isHovered || isPresented ? 0.20 : 0.14)
                            : (isHovered || isPresented ? NetlasTheme.Control.hover : NetlasTheme.Control.fill))
                )
            )
            .overlay {
                if !isFlush {
                    Capsule().strokeBorder(
                        isActive
                            ? NetlasTheme.Stroke.accent(accentColor)
                            : (isHovered || isPresented ? NetlasTheme.Stroke.standard : NetlasTheme.Stroke.subtle),
                        lineWidth: 1
                    )
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.45 : 1)
        .onHover { isHovered = $0 }
        .popover(isPresented: $isPresented, arrowEdge: arrowEdge) {
            ViewThatFits(in: .vertical) {
                VStack(alignment: .leading, spacing: 2) {
                    popoverContent { isPresented = false }
                }
                .padding(NetlasTheme.Space.s6)
                .frame(minWidth: popoverMinWidth, maxWidth: popoverMaxWidth)

                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        popoverContent { isPresented = false }
                    }
                    .padding(6)
                }
                .frame(minWidth: popoverMinWidth, maxWidth: popoverMaxWidth)
                .frame(height: popoverMaxHeight)
            }
            .frame(maxHeight: popoverMaxHeight)
        }
    }
}

/// 与 `CapsuleFilterToggle(isFlush: true)` 同源的胶囊分段选择器：
/// 统一 24pt 高度、全圆角胶囊、11pt 字号与柔和强调底色，消除旧式 `.controlSize(.mini)` 矮方框割裂感。
struct CapsuleSegmentedPicker<Option: Hashable>: View {
    struct Item: Identifiable {
        let value: Option
        let title: String
        var id: Option { value }
    }

    let items: [Item]
    @Binding var selection: Option
    var accentColor: Color = .accentColor

    @Namespace private var highlightNamespace
    @State private var hoveredValue: Option?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items) { item in
                let isSelected = item.value == selection
                let isHovered = hoveredValue == item.value
                Button {
                    guard selection != item.value else { return }
                    withAnimation(NetlasTheme.Motion.snap) {
                        selection = item.value
                    }
                } label: {
                    Text(item.title)
                        .font(isSelected ? NetlasTheme.TypeScale.caption.weight(.semibold) : NetlasTheme.TypeScale.caption)
                        .foregroundStyle(
                            isSelected
                                ? accentColor
                                : (isHovered ? NetlasTheme.Text.primary : NetlasTheme.Text.primary.opacity(0.76))
                        )
                        .lineLimit(1)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(accentColor.opacity(isHovered ? 0.20 : 0.14))
                                    .matchedGeometryEffect(id: "capsuleSegmentActive", in: highlightNamespace)
                            } else if isHovered {
                                Capsule()
                                    .fill(NetlasTheme.Control.hover)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .onHover { hovering in
                    if hovering {
                        hoveredValue = item.value
                    } else if hoveredValue == item.value {
                        hoveredValue = nil
                    }
                }
            }
        }
        .fixedSize()
    }
}

/// 与 `CapsuleMenuButton` 共享完全一致 24pt 胶囊几何、描边、字号与悬停/激活态的开关按钮。
struct CapsuleFilterToggle: View {
    let title: String
    var leadingSystemImage: String? = nil
    let isActive: Bool
    var accentColor: Color = .accentColor
    var iconColor: Color? = nil
    var horizontalPadding: CGFloat = 9
    var isDisabled: Bool = false
    /// 嵌入统一胶囊控制条时去除独立胶囊描边，仅保留含蓄的悬停 / 激活底色。
    var isFlush: Bool = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button {
            guard !isDisabled else { return }
            action()
        } label: {
            HStack(spacing: 4) {
                if let leadingSystemImage {
                    Image(systemName: leadingSystemImage)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(isActive ? (iconColor ?? accentColor) : .secondary)
                }

                Text(title)
                    .font(isActive ? NetlasTheme.TypeScale.caption.weight(.semibold) : NetlasTheme.TypeScale.caption)
                    .foregroundStyle(isActive ? accentColor : NetlasTheme.Text.primary.opacity(0.84))
                    .lineLimit(1)
            }
            .padding(.horizontal, horizontalPadding)
            .frame(height: 24)
            .background(
                Capsule().fill(
                    isFlush
                        ? (isActive
                            ? accentColor.opacity(isHovered ? 0.20 : 0.14)
                            : (isHovered ? NetlasTheme.Control.hover : .clear))
                        : (isActive
                            ? accentColor.opacity(isHovered ? 0.20 : 0.14)
                            : (isHovered ? NetlasTheme.Control.hover : NetlasTheme.Control.fill))
                )
            )
            .overlay {
                if !isFlush {
                    Capsule().strokeBorder(
                        isActive
                            ? NetlasTheme.Stroke.accent(accentColor)
                            : (isHovered ? NetlasTheme.Stroke.standard : NetlasTheme.Stroke.subtle),
                        lineWidth: 1
                    )
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.45 : 1)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Shared Timeline Scroll / Zoom / Context Menu

/// 甘特与网络图共用的滚动偏移持有者：连续坐标仅被固定 Chrome/Canvas 观察，
/// 正文条形与卡片只读 240pt 量化桶，手势数学直接读无观察 `rawOffset`。
@MainActor
@Observable
final class TimelineScrollModel {
    var offsetX: CGFloat = 0
    var offsetY: CGFloat = 0
    var visibleRect: CGRect = .zero
    var verticalBucket: Int = 0
    var viewportHeightBucket: Int = 0
    var isPastInlineHeaderThreshold = false
    @ObservationIgnored var rawOffset: CGPoint = .zero

    func update(to point: CGPoint) {
        let clamped = CGPoint(x: max(0, point.x), y: max(0, point.y))
        rawOffset = clamped
        if abs(clamped.x - offsetX) > 0.05 { offsetX = clamped.x }
        if abs(clamped.y - offsetY) > 0.05 { offsetY = clamped.y }
        let nextBucket = Int(floor(clamped.y / 240))
        if nextBucket != verticalBucket { verticalBucket = nextBucket }
        let nextPastThreshold = clamped.x > 120
        if nextPastThreshold != isPastInlineHeaderThreshold {
            isPastInlineHeaderThreshold = nextPastThreshold
        }
    }

    func update(to rect: CGRect) {
        let cx = max(0, rect.minX)
        let cy = max(0, rect.minY)
        rawOffset = CGPoint(x: cx, y: cy)
        if abs(cx - offsetX) > 0.05 { offsetX = cx }
        if abs(cy - offsetY) > 0.05 { offsetY = cy }
        if abs(rect.minX - visibleRect.minX) > 0.5
            || abs(rect.minY - visibleRect.minY) > 0.5
            || abs(rect.width - visibleRect.width) > 0.5
            || abs(rect.height - visibleRect.height) > 0.5 {
            visibleRect = rect
        }
        let nextBucket = Int(floor(cy / 240))
        let nextHeightBucket = Int(ceil(max(0, rect.height) / 240))
        if nextBucket != verticalBucket { verticalBucket = nextBucket }
        if nextHeightBucket != viewportHeightBucket { viewportHeightBucket = nextHeightBucket }
        let nextPastThreshold = cx > 120
        if nextPastThreshold != isPastInlineHeaderThreshold {
            isPastInlineHeaderThreshold = nextPastThreshold
        }
    }

    func verticalRange(virtualize: Bool, viewportHeight: CGFloat? = nil) -> (minY: CGFloat, maxY: CGFloat) {
        guard virtualize else { return (-.greatestFiniteMagnitude, .greatestFiniteMagnitude) }
        let baseY = CGFloat(verticalBucket) * 240
        let maxY = viewportHeight.map { baseY + $0 + 1200 }
            ?? (CGFloat(verticalBucket + max(viewportHeightBucket, 4)) * 240 + 1200)
        return (baseY - 960, maxY)
    }
}

struct TimelineZoomAnchor {
    var viewportPoint: CGPoint
    var contentX: CGFloat
    var startPxPerDay: CGFloat
}

struct TimelineMagnifyState {
    var pxPerDay: CGFloat
    var anchor: TimelineZoomAnchor
}

enum TimelineCanvasControl {
    static func clamp(_ value: CGFloat, in range: ClosedRange<CGFloat>) -> CGFloat {
        min(range.upperBound, max(range.lowerBound, value))
    }

    static func scrollInstant(canvasID: String, anchor: UnitPoint, proxy: ScrollViewProxy) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            proxy.scrollTo(canvasID, anchor: anchor)
        }
    }

    static func zoomBy(
        _ factor: CGFloat,
        viewport: CGSize,
        range: ClosedRange<CGFloat>,
        currentOffsetX: CGFloat,
        pxPerDay: inout CGFloat,
        pendingAnchor: inout TimelineZoomAnchor?
    ) {
        let center = CGPoint(x: viewport.width / 2, y: viewport.height / 2)
        pendingAnchor = TimelineZoomAnchor(
            viewportPoint: center,
            contentX: currentOffsetX + center.x,
            startPxPerDay: pxPerDay
        )
        pxPerDay = clamp(pxPerDay * factor, in: range)
    }

    static func magnifyGesture(
        viewport: CGSize,
        range: ClosedRange<CGFloat>,
        currentOffsetX: @escaping () -> CGFloat,
        pxPerDay: Binding<CGFloat>,
        magnifyStart: Binding<TimelineMagnifyState?>,
        pendingAnchor: Binding<TimelineZoomAnchor?>
    ) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if magnifyStart.wrappedValue == nil {
                    let point = CGPoint(
                        x: value.startAnchor.x * viewport.width,
                        y: value.startAnchor.y * viewport.height
                    )
                    let cur = pxPerDay.wrappedValue
                    magnifyStart.wrappedValue = TimelineMagnifyState(
                        pxPerDay: cur,
                        anchor: TimelineZoomAnchor(
                            viewportPoint: point,
                            contentX: currentOffsetX() + point.x,
                            startPxPerDay: cur
                        )
                    )
                }
                guard let start = magnifyStart.wrappedValue else { return }
                pendingAnchor.wrappedValue = start.anchor
                pxPerDay.wrappedValue = clamp(start.pxPerDay * value.magnification, in: range)
            }
            .onEnded { _ in
                magnifyStart.wrappedValue = nil
                pendingAnchor.wrappedValue = nil
            }
    }

    static func applyZoomAnchor(
        _ anchor: TimelineZoomAnchor?,
        newPx: CGFloat,
        leadingInset: CGFloat,
        currentOffsetY: CGFloat,
        viewport: CGSize,
        contentSize: CGSize,
        canvasID: String,
        proxy: ScrollViewProxy
    ) {
        guard let anchor else { return }
        let days = (anchor.contentX - leadingInset) / anchor.startPxPerDay
        let newOffsetX = leadingInset + days * newPx - anchor.viewportPoint.x
        let maxOffsetX = max(0, contentSize.width - viewport.width)
        let fractionX = maxOffsetX > 0 ? min(1, max(0, newOffsetX / maxOffsetX)) : 0
        let maxOffsetY = max(0, contentSize.height - viewport.height)
        let fractionY = maxOffsetY > 0 ? min(1, max(0, currentOffsetY / maxOffsetY)) : 0
        scrollInstant(canvasID: canvasID, anchor: UnitPoint(x: fractionX, y: fractionY), proxy: proxy)
    }
}

/// 甘特、网络图与列表共用的节点右键快捷菜单。
struct NodeContextMenu: View {
    let store: AppStore
    let node: Node
    var includeChildActions: Bool = true

    var body: some View {
        if let selectedID = store.selectedNodeID,
           selectedID != node.id,
           let selectedNode = store.node(with: selectedID) {
            Menu {
                Section("作为「\(selectedNode.title)」的下游") {
                    ForEach(LinkKind.allCases) { kind in
                        Button {
                            _ = store.addLink(sourceID: selectedID, targetID: node.id, kind: kind)
                        } label: {
                            Label(kind.label, systemImage: kind.systemImage)
                        }
                        .disabled(!store.canLink(from: selectedID, to: node.id, kind: kind))
                    }
                }
                Section("作为「\(selectedNode.title)」的上游") {
                    ForEach(LinkKind.allCases) { kind in
                        Button {
                            _ = store.addLink(sourceID: node.id, targetID: selectedID, kind: kind)
                        } label: {
                            Label(kind.label, systemImage: kind.systemImage)
                        }
                        .disabled(!store.canLink(from: node.id, to: selectedID, kind: kind))
                    }
                }
            } label: {
                Label("与「\(selectedNode.title)」建立关联", systemImage: "link.badge.plus")
            }
            Divider()
        }
        Menu(includeChildActions ? "更改状态" : "设置状态") {
            ForEach(NodeStatus.allCases) { status in
                Button { store.setStatus(node.id, status) } label: {
                    Label(status.label, systemImage: status.systemImage)
                }
                .disabled(includeChildActions && node.status == status)
            }
        }
        if includeChildActions {
            Button { _ = store.requestNewNode(parent: node, kind: .task) } label: {
                Label("添加子任务", systemImage: NodeKind.task.systemImage)
            }
            Button { _ = store.requestNewNode(parent: node, kind: .branch) } label: {
                Label("添加条件分支", systemImage: NodeKind.branch.systemImage)
            }
        } else {
            Divider()
        }
        Button { store.focusInRelationGraph(.node(node.id)) } label: {
            Label("在关系图谱中查看", systemImage: "point.3.connected.trianglepath.dotted")
        }
        if includeChildActions { Divider() }
        Button(role: .destructive) { store.pendingDeleteNodeID = node.id } label: {
            Label("删除节点", systemImage: "trash")
        }
    }
}

// MARK: - Shared Modal Sheet Chrome, Pickers & Utilities

struct ModalSheetChrome<Header: View, Content: View, Footer: View>: View {
    var footerVerticalPadding: CGFloat = 12
    @ViewBuilder let header: () -> Header
    @ViewBuilder let content: () -> Content
    @ViewBuilder let footer: () -> Footer

    var body: some View {
        VStack(spacing: 0) {
            header()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
                .background(NetlasTheme.Surface.headerBar.opacity(0.32))

            Rectangle()
                .fill(NetlasTheme.Stroke.subtle.opacity(0.55))
                .frame(height: 0.75)

            content()

            Rectangle()
                .fill(NetlasTheme.Stroke.subtle.opacity(0.55))
                .frame(height: 0.75)

            footer()
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 22)
                .padding(.vertical, footerVerticalPadding)
                .background(NetlasTheme.Surface.headerBar.opacity(0.28))
        }
        .netlasLiquidGlassSheet()
    }
}

struct ModalSheetConfirmFooter<Leading: View>: View {
    let primaryTitle: String
    var primaryDisabled: Bool = false
    var primaryDefaultAction: Bool = true
    let onCancel: () -> Void
    let onPrimary: () -> Void
    @ViewBuilder let leading: () -> Leading

    var body: some View {
        HStack(spacing: 10) {
            leading()
            Spacer(minLength: 8)
            Button("取消", action: onCancel)
                .buttonStyle(NetlasInteractiveButtonStyle(
                    role: .subtle,
                    shape: .roundedRect(NetlasTheme.Radius.md),
                    horizontalPadding: 14,
                    verticalPadding: 6
                ))
                .font(NetlasTheme.TypeScale.bodySmallMedium)
                .foregroundStyle(NetlasTheme.Text.primary)
                .keyboardShortcut(.cancelAction)

            if primaryDefaultAction {
                Button(primaryTitle, action: onPrimary)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .keyboardShortcut(.defaultAction)
                    .disabled(primaryDisabled)
            } else {
                Button(primaryTitle, action: onPrimary)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .disabled(primaryDisabled)
            }
        }
    }
}

extension ModalSheetConfirmFooter where Leading == EmptyView {
    init(
        primaryTitle: String,
        primaryDisabled: Bool = false,
        primaryDefaultAction: Bool = true,
        onCancel: @escaping () -> Void,
        onPrimary: @escaping () -> Void
    ) {
        self.init(
            primaryTitle: primaryTitle,
            primaryDisabled: primaryDisabled,
            primaryDefaultAction: primaryDefaultAction,
            onCancel: onCancel,
            onPrimary: onPrimary,
            leading: { EmptyView() }
        )
    }
}

/// 空白欢迎页与偏好设置共用的 2 列行业模板选择网格。
struct WorkspaceTemplateGrid: View {
    enum FooterStyle { case chips, termLines }

    let store: AppStore
    let footerStyle: FooterStyle

    var body: some View {
        let spacing: CGFloat = footerStyle == .chips ? 12 : 10
        LazyVGrid(
            columns: [GridItem(.flexible(), spacing: spacing), GridItem(.flexible(), spacing: spacing)],
            spacing: spacing
        ) {
            ForEach(WorkspaceTemplate.allCases) { template in
                templateCard(template)
            }
        }
    }

    private func templateCard(_ template: WorkspaceTemplate) -> some View {
        let selected = store.data.workspaceTemplate == template
        let vocabulary = template.vocabulary
        let isChips = footerStyle == .chips
        let radius: CGFloat = isChips ? NetlasTheme.Radius.lg : NetlasTheme.Radius.md

        return Button { store.setWorkspaceTemplate(template) } label: {
            VStack(alignment: .leading, spacing: isChips ? 8 : 7) {
                HStack(spacing: isChips ? 8 : 7) {
                    Image(systemName: template.systemImage)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    Text(template.title)
                        .font(NetlasTheme.TypeScale.bodySemibold)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 4)
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: isChips ? 13 : 12))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                Text(template.subtitle)
                    .font(NetlasTheme.TypeScale.captionRegular)
                    .foregroundStyle(NetlasTheme.Text.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                if isChips {
                    Spacer(minLength: 2)
                    HStack(spacing: 5) {
                        ForEach([vocabulary.projectNoun, vocabulary.codeLabel, vocabulary.hardDeadlineLabel], id: \.self) { text in
                            Text(text)
                                .font(NetlasTheme.TypeScale.caption)
                                .foregroundStyle(NetlasTheme.Text.secondary)
                                .lineLimit(1)
                                .padding(.horizontal, NetlasTheme.Space.s6)
                                .padding(.vertical, NetlasTheme.Space.s2)
                                .background(NetlasTheme.Control.fill, in: Capsule())
                        }
                    }
                } else {
                    Divider().opacity(0.5)
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach([("称呼", vocabulary.projectNoun), ("编号", vocabulary.codeLabel), ("死线", vocabulary.hardDeadlineLabel)], id: \.0) { label, value in
                            HStack(spacing: 4) {
                                Text(label).foregroundStyle(.tertiary)
                                Text(value).foregroundStyle(.secondary)
                            }
                            .font(NetlasTheme.TypeScale.captionRegular)
                            .lineLimit(1)
                        }
                    }
                }
            }
            .padding(NetlasTheme.Space.s12)
            .frame(maxWidth: .infinity, minHeight: isChips ? 128 : 130, alignment: .topLeading)
            .background(
                selected ? Color.accentColor.opacity(isChips ? 0.09 : 0.08) : NetlasTheme.Surface.surfaceSubtle,
                in: RoundedRectangle(cornerRadius: radius, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        selected ? Color.accentColor.opacity(isChips ? 0.6 : 0.55) : NetlasTheme.Stroke.subtle,
                        lineWidth: selected ? (isChips ? 1.5 : 1.4) : 1
                    )
            }
        }
        .buttonStyle(.plain)
        .help("切换为「\(template.title)」工作区模板")
    }
}

/// 详情页与设置页共用的「时 / 分」下拉选择器对。
struct HourMinutePicker: View {
    @Binding var hour: Int
    @Binding var minute: Int
    let minuteOptions: [Int]
    var pickerWidth: CGFloat = 74
    var disabled: Bool = false

    var body: some View {
        Picker("时", selection: $hour) {
            ForEach(0..<24, id: \.self) { h in
                Text(String(format: "%02d时", h)).tag(h)
            }
        }
        .labelsHidden()
        .frame(width: pickerWidth)
        .disabled(disabled)

        Picker("分", selection: $minute) {
            ForEach(minuteOptions, id: \.self) { m in
                Text(String(format: "%02d分", m)).tag(m)
            }
        }
        .labelsHidden()
        .frame(width: pickerWidth)
        .disabled(disabled)
    }
}

/// 卷宗文件拖放 URL 解析（InspectorView 与 DocumentManagerSheet 共用）。
func loadDroppedFileURLs(
    _ providers: [NSItemProvider],
    onURL: @escaping @MainActor (URL) -> Void
) -> Bool {
    for provider in providers {
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL? = if let data = item as? Data {
                URL(dataRepresentation: data, relativeTo: nil)
            } else if let directURL = item as? URL {
                directURL
            } else if let nsURL = item as? NSURL {
                nsURL as URL
            } else {
                nil
            }
            guard let url else { return }
            DispatchQueue.main.async { onURL(url) }
        }
    }
    return true
}

extension View {
    /// 载入示范数据 / 清空工作区 确认弹窗（ContentView 与 WorkspaceSettingsSheet 共用）。
    func workspaceResetDialogs(
        store: AppStore,
        showDemo: Binding<Bool>,
        showClear: Binding<Bool>,
        demoMessage: String? = nil,
        onDemoLoaded: (() -> Void)? = nil,
        onCleared: (() -> Void)? = nil
    ) -> some View {
        self
            .confirmationDialog("载入当前行业示范数据？", isPresented: showDemo, titleVisibility: .visible) {
                Button("替换为示范数据", role: .destructive) {
                    store.loadDemoDataForCurrentTemplate()
                    onDemoLoaded?()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text(demoMessage ?? "当前数据将被「\(store.data.workspaceTemplate.title)」示范数据替换，可使用 ⌘Z 撤销。")
            }
            .confirmationDialog("清空为空白工作区？", isPresented: showClear, titleVisibility: .visible) {
                Button("清空并回到空白页", role: .destructive) {
                    store.resetToEmptyWorkspace()
                    onCleared?()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将清空当前所有\(store.vocabulary.projectNoun)、节点与关联，保留「\(store.data.workspaceTemplate.title)」行业模板与每日自动备份。可使用 ⌘Z 撤销。")
            }
    }
}
