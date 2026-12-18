import SwiftUI

/// 应用内常驻闹钟横幅：置顶显示最近一条到期闹钟，支持查看、推迟、标记处理与确认。
struct AlarmOverlayBanner: View {
    let store: AppStore

    var body: some View {
        if let alarm = store.activeAlarms.first {
            banner(alarm, extraCount: store.activeAlarms.count - 1)
        }
    }

    private func banner(_ alarm: ActiveAlarmItem, extraCount: Int) -> some View {
        VStack(alignment: .leading, spacing: NetlasTheme.Space.s8) {
            HStack(spacing: NetlasTheme.Space.s8) {
                ZStack {
                    Circle()
                        .fill(Color.red.opacity(0.16))
                        .frame(width: 26, height: 26)
                    Image(systemName: "alarm.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(NetlasTheme.Semantic.overdue.foreground)
                }

                Text("闹钟提醒")
                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                    .foregroundStyle(NetlasTheme.Semantic.overdue.foreground)

                if alarm.escalationReason != nil {
                    NetlasPill(
                        text: "未确认自动升级",
                        style: .tone(NetlasTheme.Semantic.warning),
                        size: .compact
                    )
                }

                Text(DateFormats.shortWithTime.string(from: alarm.triggerDate))
                    .font(NetlasTheme.TypeScale.caption)
                    .netlasNumeric()
                    .foregroundStyle(NetlasTheme.Text.secondary)

                if alarm.isStatutory {
                    NetlasPill(
                        text: "法定死线",
                        style: .tone(NetlasTheme.Semantic.warning),
                        size: .compact
                    )
                }

                Spacer(minLength: NetlasTheme.Space.s6)

                if extraCount > 0 {
                    NetlasPill(
                        text: "+\(extraCount) 条更多",
                        style: .subtle,
                        size: .compact,
                        numeric: true
                    )
                }
            }

            HStack(spacing: NetlasTheme.Space.s6) {
                Circle()
                    .fill(alarm.displayColor)
                    .frame(width: 7, height: 7)
                Text(alarm.projectName)
                    .font(NetlasTheme.TypeScale.captionRegular)
                    .foregroundStyle(NetlasTheme.Text.secondary)
                Text("·")
                    .font(NetlasTheme.TypeScale.captionRegular)
                    .foregroundStyle(NetlasTheme.Text.tertiary)
                Text(alarm.nodeTitle)
                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                    .foregroundStyle(NetlasTheme.Text.primary)
                    .lineLimit(1)
            }

            Text(alarm.message)
                .font(NetlasTheme.TypeScale.bodySmall)
                .foregroundStyle(NetlasTheme.Text.primary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: NetlasTheme.Space.s8) {
                Button("查看节点") {
                    store.selectedNodeID = alarm.nodeID
                    store.acknowledgeAlarm(nodeID: alarm.nodeID, ruleID: alarm.ruleID)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                SnoozeReminderMenu(
                    store: store,
                    nodeID: alarm.nodeID,
                    ruleID: alarm.ruleID
                )

                Button("已处理") {
                    store.dismissReminder(nodeID: alarm.nodeID, ruleID: alarm.ruleID)
                    store.acknowledgeAlarm(nodeID: alarm.nodeID, ruleID: alarm.ruleID)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer(minLength: NetlasTheme.Space.s6)

                Button("知道了") {
                    store.acknowledgeAlarm(nodeID: alarm.nodeID, ruleID: alarm.ruleID)
                }
                .buttonStyle(NetlasInteractiveButtonStyle(
                    role: .ghost,
                    shape: .roundedRect(NetlasTheme.Radius.sm),
                    horizontalPadding: NetlasTheme.Space.s8,
                    verticalPadding: NetlasTheme.Space.s4
                ))
                .controlSize(.small)
                .foregroundStyle(NetlasTheme.Text.secondary)
            }
        }
        .padding(.horizontal, NetlasTheme.Space.s12)
        .padding(.vertical, NetlasTheme.Space.s12)
        .frame(maxWidth: 460, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.lg, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: NetlasTheme.Radius.lg, style: .continuous)
                .strokeBorder(NetlasTheme.Stroke.accent(NetlasTheme.Semantic.overdue.foreground), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.16), radius: 10, y: 3)
    }
}
