import SwiftUI

/// 应用内常驻闹钟横幅：置顶显示最近一条到期闹钟，支持查看、推迟、标记处理与确认。
struct AlarmOverlayBanner: View {
    @ObservedObject var store: AppStore

    var body: some View {
        if let alarm = store.activeAlarms.first {
            banner(alarm, extraCount: store.activeAlarms.count - 1)
        }
    }

    private func banner(_ alarm: ActiveAlarmItem, extraCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(Color.red.opacity(0.16))
                        .frame(width: 26, height: 26)
                    Image(systemName: "alarm.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.red)
                }

                Text("闹钟提醒")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color.red)

                if alarm.escalationReason != nil {
                    Text("未确认自动升级")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.orange.opacity(0.14), in: Capsule())
                }

                Text(DateFormats.shortWithTime.string(from: alarm.triggerDate))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)

                if alarm.isStatutory {
                    Text("法定死线")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.orange.opacity(0.14), in: Capsule())
                }

                Spacer(minLength: 6)

                if extraCount > 0 {
                    Text("+\(extraCount) 条更多")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                }
            }

            HStack(spacing: 6) {
                Circle()
                    .fill(alarm.projectColor.color)
                    .frame(width: 7, height: 7)
                Text(alarm.projectName)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text("·")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                Text(alarm.nodeTitle)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }

            Text(alarm.message)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button("查看节点") {
                    store.selectedNodeID = alarm.nodeID
                    store.acknowledgeAlarm(nodeID: alarm.nodeID, ruleID: alarm.ruleID)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Menu {
                    ForEach(SnoozeOption.allCases) { option in
                        Button(option.label) {
                            store.snoozeReminder(
                                nodeID: alarm.nodeID,
                                ruleID: alarm.ruleID,
                                option: option
                            )
                        }
                    }
                } label: {
                    Label("推迟", systemImage: "clock.arrow.circlepath")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .controlSize(.small)

                Button("已处理") {
                    store.dismissReminder(nodeID: alarm.nodeID, ruleID: alarm.ruleID)
                    store.acknowledgeAlarm(nodeID: alarm.nodeID, ruleID: alarm.ruleID)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer(minLength: 6)

                Button("知道了") {
                    store.acknowledgeAlarm(nodeID: alarm.nodeID, ruleID: alarm.ruleID)
                }
                .buttonStyle(.plain)
                .controlSize(.small)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .frame(maxWidth: 460, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.red.opacity(0.42), lineWidth: 1.2)
        }
        .shadow(color: .black.opacity(0.16), radius: 10, y: 4)
    }
}
