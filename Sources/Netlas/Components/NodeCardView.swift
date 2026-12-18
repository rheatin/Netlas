import SwiftUI

/// 网络图节点卡（v2 法律案件管理升级版）。
/// 视觉编码原则（Apple HIG macOS 26）：
/// - 卡面使用不透明语义表面 + 1px 描边（绝不逐卡实时磨砂或投影），保证大画布 60/120fps 顺滑滚动；
/// - 逾期任务：绯红微染 + 1.5pt 红色描边 + 醒目「逾期 N 天」红底胶囊；
/// - 法定死线：标题右侧呈现橙/红盾牌图标（`exclamationmark.shield.fill`），与普通计划时间一眼区分；
/// - 未触发分支（`.skipped`）：柔和透明度 + 虚线描边，保留复盘可读性而不与在办任务争抢注意力；
/// - 四行舒展排布（224×100）：标题行 → 从属/分支行（可选）→ 日期/时分与状态行 → 元数据胶囊行（可选）。
struct NodeCardView: View {
    let colorScheme: ColorScheme

    let node: Node
    let childCount: Int
    /// 父节点标题（子任务/分支卡用，把从属关系写在卡面上，与父子边互相印证）
    let parentTitle: String?
    let linkCount: Int
    let isSelected: Bool
    let isDimmed: Bool
    let compact: Bool
    var now: Date = Date()
    var vocabulary: DomainVocabulary = WorkspaceTemplate.legal.vocabulary

    private var isOverdue: Bool {
        node.isOverdue(relativeTo: now)
    }

    private var overdueBadgeText: String {
        let days = -node.daysUntilDeadline(relativeTo: now)
        return days > 0 ? "逾期 \(days) 天" : "已过时"
    }

    private var isStatutoryActive: Bool {
        node.deadlineKind == .statutory && !node.status.isTerminal
    }

    private var isSkipped: Bool {
        node.status == .skipped
    }

    private var activeReminderCount: Int {
        node.reminders.filter { !$0.isDismissed }.count
    }

    private var isDark: Bool {
        colorScheme == .dark
    }

    private var statusDisplayColor: Color {
        switch node.status {
        case .blocked: return NetlasTheme.Semantic.overdue.foreground
        case .inProgress: return NetlasTheme.Semantic.info.foreground
        case .notStarted: return NetlasTheme.Text.secondary
        case .skipped: return NetlasTheme.Text.tertiary
        case .waiting, .done: return node.status.color
        }
    }

    private var effectiveColor: Color {
        isOverdue ? NetlasTheme.Semantic.overdue.foreground : statusDisplayColor
    }

    private var effectiveOpacity: Double {
        if isDimmed { return 0.36 }
        if isSkipped { return 0.68 }
        return 1.0
    }

    private var documentCount: Int {
        node.attachments.count + node.documentLinks.count
    }

    private var hasMetadataChips: Bool {
        !node.checklist.isEmpty
            || activeReminderCount > 0
            || linkCount > 0
            || documentCount > 0
            || node.amount != nil
            || (node.kind == .phase && childCount > 0)
    }

    var body: some View {
        if node.isMilestone {
            milestoneBody
        } else {
            standardBody
        }
    }

    // MARK: - 标准节点卡（224×100）

    private var standardBody: some View {
        VStack(alignment: .leading, spacing: 4) {
            // 1. 标题行：状态图标 + 标题 + 法定死线盾牌
            HStack(spacing: NetlasTheme.Space.s4) {
                Image(systemName: node.status.systemImage)
                    .foregroundStyle(effectiveColor)
                    .font(.system(size: 12, weight: .semibold))
                Text(node.title)
                    .font(NetlasTheme.TypeScale.bodyMedium)
                    .foregroundStyle(isSkipped ? NetlasTheme.Text.secondary : NetlasTheme.Text.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 2)
                if isStatutoryActive {
                    Image(systemName: "exclamationmark.shield.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(isOverdue
                            ? NetlasTheme.Semantic.overdue.foreground
                            : NetlasTheme.Semantic.warning.foreground)
                }
            }

            if !compact {
                // 2. 可选父节点/条件分支行
                if node.parentID != nil {
                    HStack(spacing: NetlasTheme.Space.s4) {
                        Image(systemName: node.isBranch ? "arrow.triangle.branch" : "arrow.turn.down.right")
                            .font(.system(size: 10, weight: .medium))
                        Text(parentTitle ?? (node.isBranch ? "条件分支" : "子任务"))
                    }
                    .font(NetlasTheme.TypeScale.captionRegular)
                    .foregroundStyle(NetlasTheme.Text.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                }

                // 3. 日期/时分 & 状态/逾期徽章行
                HStack(spacing: NetlasTheme.Space.s4) {
                    Image(systemName: node.kind.systemImage)
                        .font(.system(size: 10))
                        .foregroundStyle(NetlasTheme.Text.secondary)
                    Text(DateFormats.cardNodeRange(node))
                        .font(NetlasTheme.TypeScale.caption)
                        .monospacedDigit()
                        .foregroundStyle(isOverdue ? NetlasTheme.Semantic.overdue.foreground : NetlasTheme.Text.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.88)
                        .allowsTightening(true)
                        .truncationMode(.tail)
                        .layoutPriority(1)
                    Spacer(minLength: 2)
                    if isOverdue {
                        overdueBadge
                    } else {
                        statusBadge
                    }
                }

                // 4. 元数据胶囊行（清单 / 提醒 / 关联 / 阶段子项）
                if hasMetadataChips {
                    metadataChipsRow
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(width: NetworkLayout.cardWidth, height: NetworkLayout.cardHeight, alignment: .leading)
        .modifier(CardSurface(
            accentColor: effectiveColor,
            isSelected: isSelected,
            isOverdue: isOverdue,
            isSkipped: isSkipped
        ))
        .opacity(effectiveOpacity)
        .help(tooltipText)
    }

    // MARK: - 里程碑卡（168×60）

    private var milestoneBody: some View {
        HStack(spacing: NetlasTheme.Space.s6) {
            DiamondShape()
                .fill(effectiveColor)
                .frame(width: 15, height: 15)
                .overlay {
                    if isStatutoryActive {
                        DiamondShape()
                            .stroke(isOverdue ? NetlasTheme.Semantic.overdue.foreground.opacity(0.6) : NetlasTheme.Semantic.warning.foreground.opacity(0.75), lineWidth: 1.5)
                            .frame(width: 20, height: 20)
                    }
                }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(node.title)
                        .font(NetlasTheme.TypeScale.bodySmallSemibold)
                        .foregroundStyle(isSkipped ? NetlasTheme.Text.secondary : NetlasTheme.Text.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 2)
                    if isStatutoryActive {
                        Image(systemName: "exclamationmark.shield.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(isOverdue
                                ? NetlasTheme.Semantic.overdue.foreground
                                : NetlasTheme.Semantic.warning.foreground)
                    }
                }
                HStack(spacing: NetlasTheme.Space.s4) {
                    // 开庭时刻永不被截断：10pt 紧凑刻度 + 等宽数字 + 固有宽度 + 最高布局优先级。
                    Text(DateFormats.cardNodeRange(node))
                        .font(NetlasTheme.TypeScale.captionCompact)
                        .monospacedDigit()
                        .foregroundStyle(isOverdue ? NetlasTheme.Semantic.overdue.foreground : NetlasTheme.Text.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(2)
                    Spacer(minLength: 0)
                    if let amount = node.amount {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 3) {
                                amountChip(amount)
                                if isOverdue {
                                    overdueBadge
                                } else {
                                    statusBadge
                                }
                            }
                            if isOverdue {
                                overdueBadge
                            } else {
                                statusBadge
                            }
                        }
                    } else if isOverdue {
                        overdueBadge
                    } else {
                        statusBadge
                    }
                }
            }
        }
        .padding(.horizontal, NetlasTheme.Space.s8)
        .padding(.vertical, NetlasTheme.Space.s6)
        .frame(width: NetworkLayout.milestoneWidth, height: NetworkLayout.milestoneHeight, alignment: .leading)
        .modifier(CardSurface(
            accentColor: effectiveColor,
            isSelected: isSelected,
            isOverdue: isOverdue,
            isSkipped: isSkipped
        ))
        .opacity(effectiveOpacity)
        .help(tooltipText)
    }

    // MARK: - 徽章与元数据胶囊

    private var statusBadge: some View {
        NetlasPill(text: node.status.label, style: .subtle, size: .compact)
    }

    private var overdueBadge: some View {
        NetlasPill(
            text: overdueBadgeText,
            style: .solid(NetlasTheme.Semantic.overdue.foreground),
            size: .compact,
            numeric: true
        )
    }

    private var metadataChipsRow: some View {
        HStack(spacing: 5) {
            let progress = node.checklistProgress
            if progress.total > 0 {
                metadataChip(
                    icon: "checkmark.square",
                    text: "\(progress.done)/\(progress.total)",
                    tint: NetlasTheme.Text.secondary
                )
            }
            if activeReminderCount > 0 {
                metadataChip(
                    icon: "bell.fill",
                    text: "\(activeReminderCount)",
                    tint: NetlasTheme.Semantic.warning.foreground
                )
            }
            if linkCount > 0 {
                metadataChip(
                    icon: "link",
                    text: "\(linkCount)",
                    tint: NetlasTheme.Text.secondary
                )
            }
            if documentCount > 0 {
                metadataChip(
                    icon: "paperclip",
                    text: "\(documentCount)",
                    tint: NetlasTheme.Text.secondary
                )
            }
            if let amount = node.amount {
                amountChip(amount)
            }
            if node.kind == .phase && childCount > 0 {
                metadataChip(
                    icon: nil,
                    text: "\(childCount) 项",
                    tint: NetlasTheme.Text.secondary
                )
            }
            Spacer(minLength: 0)
        }
    }

    private func amountChip(_ amount: Double) -> some View {
        metadataChip(
            icon: nil,
            text: compactAmountText(amount),
            tint: NetlasTheme.Text.secondary
        )
    }

    private func compactAmountText(_ amount: Double) -> String {
        if amount >= 100_000_000 {
            let yi = amount / 100_000_000
            return abs(yi.rounded() - yi) < 0.05
                ? String(format: "¥%.0f亿", yi)
                : String(format: "¥%.1f亿", yi)
        }
        if amount >= 10_000 {
            let wan = amount / 10_000
            return abs(wan.rounded() - wan) < 0.05
                ? String(format: "¥%.0f万", wan)
                : String(format: "¥%.1f万", wan)
        }
        if abs(amount.rounded() - amount) < 0.005 {
            return String(format: "¥%.0f", amount)
        }
        return String(format: "¥%.2f", amount)
    }

    private func metadataChip(icon: String?, text: String, tint: Color) -> some View {
        HStack(spacing: NetlasTheme.Space.s2) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 9, weight: .semibold))
            }
            Text(text)
                .font(NetlasTheme.TypeScale.captionRegular)
                .monospacedDigit()
        }
        .foregroundStyle(tint)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, NetlasTheme.Space.s4)
        .padding(.vertical, NetlasTheme.Space.s2)
        .background(NetlasTheme.Control.fill, in: Capsule())
    }

    // MARK: - 悬停提示

    private var tooltipText: String {
        node.tooltipText(now: now, vocabulary: vocabulary)
    }
}

/// 点击节点时只重渲染 `isSelected` / `isDimmed` 真正变化的卡面；
/// 颜色模式显式作为输入参与比较，切换明暗外观仍会刷新。
extension NodeCardView: Equatable {
    static func == (lhs: NodeCardView, rhs: NodeCardView) -> Bool {
        lhs.node == rhs.node
            && lhs.childCount == rhs.childCount
            && lhs.parentTitle == rhs.parentTitle
            && lhs.linkCount == rhs.linkCount
            && lhs.isSelected == rhs.isSelected
            && lhs.isDimmed == rhs.isDimmed
            && lhs.compact == rhs.compact
            && lhs.now == rhs.now
            && lhs.colorScheme == rhs.colorScheme
            && lhs.vocabulary.projectNoun == rhs.vocabulary.projectNoun
    }
}

/// 卡面（性能取舍）：使用不透明语义表面 + 1px 描边，避免滚动时逐卡 backdrop blur / shadow。
/// 支持逾期绯红强调、未触发虚线边框、选中聚焦环与轻量悬停描边提亮；整卡经 continuous RoundedRectangle 裁剪，
/// 确保左侧 4pt 色条与圆角严丝合缝不外探。
private struct CardSurface: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    let accentColor: Color
    let isSelected: Bool
    let isOverdue: Bool
    let isSkipped: Bool

    func body(content: Content) -> some View {
        let cardShape = RoundedRectangle(cornerRadius: NetlasTheme.Radius.lg, style: .continuous)
        let tone = NetlasTheme.Semantic.tone(for: accentColor, colorScheme: colorScheme)
        let fill = isHovered && !isSelected
            ? NetlasTheme.Surface.surfaceRaised
            : NetlasTheme.Surface.surface

        content
            .background {
                ZStack {
                    fill
                    if isOverdue {
                        NetlasTheme.Semantic.overdue.background
                    }
                }
            }
            .overlay(alignment: .leading) {
                // 单一 3pt 竖向语义色条：逾期用警示红，其余用状态色。
                Rectangle()
                    .fill(isOverdue
                        ? NetlasTheme.Semantic.overdue.foreground
                        : accentColor.opacity(isSkipped ? 0.45 : 0.9))
                    .frame(width: 3)
            }
            .clipShape(cardShape)
            .overlay {
                if isSelected {
                    cardShape
                        .strokeBorder(NetlasTheme.Control.focusRing, lineWidth: 4)
                    cardShape
                        .strokeBorder(Color.accentColor, lineWidth: 1.5)
                } else if isOverdue {
                    cardShape
                        .strokeBorder(tone.border, lineWidth: 1.5)
                } else if isSkipped {
                    cardShape
                        .strokeBorder(
                            NetlasTheme.Stroke.standard,
                            style: StrokeStyle(lineWidth: 1.2, dash: [5, 3])
                        )
                } else {
                    cardShape
                        .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 1)
                }
            }
            .onHover { isHovered = $0 }
    }
}
