import Foundation
import UserNotifications

/// 本地系统通知调度器（包装 UNUserNotificationCenter）。
/// 仅在以 `.app` Bundle 形态运行时生效；CLI 单测与非 Bundle 环境安全空操作，避免抛出 NSInternalInconsistencyException。
@MainActor
final class ReminderScheduler {
    private static let identifierPrefix = "netlas.reminder."
    private static let maxScheduledNotifications = 60

    private struct ScheduledItem: Sendable {
        let identifier: String
        let title: String
        let subtitle: String
        let body: String
        let triggerComponents: DateComponents
    }

    private var canUseNotificationCenter: Bool {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
    }

    func requestAuthorizationIfNeeded() {
        guard canUseNotificationCenter else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func sync(nodes: [Node], projects: [Project], now: Date = Date(), calendar: Calendar = .current) {
        guard canUseNotificationCenter else { return }

        let activeProjectsByID = Dictionary(
            uniqueKeysWithValues: projects.filter { !$0.isArchived }.map { ($0.id, $0) }
        )

        var candidates: [(triggerDate: Date, item: ScheduledItem)] = []
        for node in nodes {
            guard !node.status.isTerminal,
                  let project = activeProjectsByID[node.projectID] else { continue }
            for rule in node.reminders where !rule.isDismissed {
                let triggerDate = rule.triggerDate(for: node, calendar: calendar)
                guard triggerDate > now else { continue }
                let components = calendar.dateComponents(
                    [.year, .month, .day, .hour, .minute, .second],
                    from: triggerDate
                )
                let identifier = "\(Self.identifierPrefix)\(node.id.uuidString).\(rule.id.uuidString)"
                let title = "\(project.name) · \(node.title)"
                let subtitle = node.deadlineKind == .statutory ? "法定死线提醒" : "案件节点提醒"
                let body = rule.message.isEmpty ? rule.shortOffsetLabel : rule.message
                candidates.append((
                    triggerDate,
                    ScheduledItem(
                        identifier: identifier,
                        title: title,
                        subtitle: subtitle,
                        body: body,
                        triggerComponents: components
                    )
                ))
            }
        }

        let upcoming = candidates
            .sorted { $0.triggerDate < $1.triggerDate }
            .prefix(Self.maxScheduledNotifications)
            .map(\.item)

        let prefix = Self.identifierPrefix
        Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            let existing = await center.pendingNotificationRequests()
            let staleIDs = existing
                .map(\.identifier)
                .filter { $0.hasPrefix(prefix) }
            if !staleIDs.isEmpty {
                center.removePendingNotificationRequests(withIdentifiers: staleIDs)
            }
            for item in upcoming {
                let content = UNMutableNotificationContent()
                content.title = item.title
                content.subtitle = item.subtitle
                content.body = item.body
                content.sound = .default
                let trigger = UNCalendarNotificationTrigger(
                    dateMatching: item.triggerComponents,
                    repeats: false
                )
                let request = UNNotificationRequest(
                    identifier: item.identifier,
                    content: content,
                    trigger: trigger
                )
                try? await center.add(request)
            }
        }
    }
}
