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

    private var badgeBackgroundOpacity: Double {
        isDark ? 0.22 : 0.13
    }

    private var statusDisplayColor: Color {
        guard isDark else { return node.status.color }
        switch node.status {
        case .inProgress: return Color(red: 0.34, green: 0.75, blue: 1.0)
        case .blocked: return Color(red: 1.0, green: 0.42, blue: 0.42)
        case .notStarted: return Color.primary.opacity(0.78)
        case .skipped: return Color.primary.opacity(0.62)
        case .waiting, .done: return node.status.color
        }
    }

    private var linkChipTint: Color {
        isDark ? Color(red: 0.64, green: 0.66, blue: 1.0) : .indigo
    }

    private var neutralChipTint: Color {
        isDark ? Color.primary.opacity(0.78) : .secondary
    }

    private var effectiveColor: Color {
        isOverdue ? (isDark ? Color(red: 1.0, green: 0.42, blue: 0.42) : .red) : statusDisplayColor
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
            HStack(spacing: 5) {
                Image(systemName: node.status.systemImage)
                    .foregroundStyle(effectiveColor)
                    .font(.system(size: 12, weight: .semibold))
                Text(node.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isSkipped ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 2)
                if isStatutoryActive {
                    Image(systemName: "exclamationmark.shield.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(isOverdue ? .red : .orange)
                }
            }

            if !compact {
                // 2. 可选父节点/条件分支行
                if node.parentID != nil {
                    HStack(spacing: 4) {
                        Image(systemName: node.isBranch ? "arrow.triangle.branch" : "arrow.turn.down.right")
                            .font(.system(size: 9.5, weight: .medium))
                        Text(parentTitle ?? (node.isBranch ? "条件分支" : "子任务"))
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                }

                // 3. 日期/时分 & 状态/逾期徽章行
                HStack(spacing: 4) {
                    Image(systemName: node.kind.systemImage)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Text(DateFormats.cardNodeRange(node))
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(isOverdue ? .red : .secondary)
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
        HStack(spacing: 7) {
            DiamondShape()
                .fill(effectiveColor)
                .frame(width: 15, height: 15)
                .overlay {
                    if isStatutoryActive {
                        DiamondShape()
                            .stroke(isOverdue ? Color.red.opacity(0.6) : Color.orange.opacity(0.75), lineWidth: 1.5)
                            .frame(width: 20, height: 20)
                    }
                }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(node.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(isSkipped ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 2)
                    if isStatutoryActive {
                        Image(systemName: "exclamationmark.shield.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(isOverdue ? .red : .orange)
                    }
                }
                HStack(spacing: 3) {
                    Text(DateFormats.cardNodeRange(node))
                        .font(.system(size: 10))
                        .monospacedDigit()
                        .foregroundStyle(isOverdue ? .red : .secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.84)
                        .allowsTightening(true)
                        .truncationMode(.tail)
                        .layoutPriority(1)
                    Spacer(minLength: 2)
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
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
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
        Text(node.status.label)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(statusDisplayColor)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(statusDisplayColor.opacity(badgeBackgroundOpacity), in: Capsule())
    }

    private var overdueBadge: some View {
        Text(overdueBadgeText)
            .font(.system(size: 10, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(Color.red.opacity(0.92), in: Capsule())
    }

    private var metadataChipsRow: some View {
        HStack(spacing: 5) {
            let progress = node.checklistProgress
            if progress.total > 0 {
                let allDone = progress.done == progress.total
                metadataChip(
                    icon: "checkmark.square",
                    text: "\(progress.done)/\(progress.total)",
                    tint: allDone ? .green : neutralChipTint
                )
            }
            if activeReminderCount > 0 {
                metadataChip(
                    icon: "bell.fill",
                    text: "\(activeReminderCount)",
                    tint: .orange
                )
            }
            if linkCount > 0 {
                metadataChip(
                    icon: "link",
                    text: "\(linkCount)",
                    tint: linkChipTint
                )
            }
            if documentCount > 0 {
                metadataChip(
                    icon: "paperclip",
                    text: "\(documentCount)",
                    tint: neutralChipTint
                )
            }
            if let amount = node.amount {
                amountChip(amount)
            }
            if node.kind == .phase && childCount > 0 {
                metadataChip(
                    icon: nil,
                    text: "\(childCount) 项",
                    tint: neutralChipTint
                )
            }
            Spacer(minLength: 0)
        }
    }

    private func amountChip(_ amount: Double) -> some View {
        let tint: Color = switch node.paymentDirection {
        case .receivable: .teal
        case .payable: .orange
        case nil: neutralChipTint
        }
        return metadataChip(
            icon: nil,
            text: compactAmountText(amount),
            tint: tint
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
        HStack(spacing: 2.5) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 8.5, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 9.5, weight: .medium))
                .monospacedDigit()
        }
        .foregroundStyle(tint)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 5)
        .padding(.vertical, 1.5)
        .background(tint.opacity(badgeBackgroundOpacity), in: Capsule())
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
        let isDark = colorScheme == .dark
        let cardShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let baseFill = isDark
            ? Color(nsColor: .controlBackgroundColor)
            : Color(nsColor: .textBackgroundColor)
        let tintBoost: Double = isHovered && !isSelected ? 0.03 : 0

        content
            .background {
                ZStack {
                    baseFill
                    (isOverdue
                        ? Color.red.opacity((isDark ? 0.14 : 0.10) + tintBoost)
                        : accentColor.opacity((isSkipped ? 0.04 : (isDark ? 0.12 : 0.09)) + tintBoost))
                }
            }
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(accentColor.opacity(isSkipped ? 0.45 : 1))
                    .frame(width: 4)
            }
            .clipShape(cardShape)
            .overlay {
                if isSelected {
                    cardShape
                        .strokeBorder(Color.accentColor, lineWidth: 2.5)
                } else if isOverdue {
                    cardShape
                        .strokeBorder(Color.red.opacity(isHovered ? 1.0 : 0.85), lineWidth: 1.5)
                } else if isSkipped {
                    cardShape
                        .strokeBorder(
                            Color.secondary.opacity(isHovered ? 0.65 : 0.45),
                            style: StrokeStyle(lineWidth: 1.2, dash: [5, 3])
                        )
                } else {
                    cardShape
                        .strokeBorder(
                            Color.primary.opacity(isHovered
                                ? (isDark ? 0.28 : 0.22)
                                : (isDark ? 0.14 : 0.11)),
                            lineWidth: 1
                        )
                }
            }
            .onHover { isHovered = $0 }
    }
}
