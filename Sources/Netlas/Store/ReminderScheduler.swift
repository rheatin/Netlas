import AppKit
import Foundation
import UserNotifications

/// 本地系统通知 / 晨间汇总 / 闹钟动作调度器（包装 UNUserNotificationCenter）。
/// 仅在以 `.app` Bundle 形态运行时生效；CLI 单测与非 Bundle 环境安全空操作，避免抛出 NSInternalInconsistencyException。
@MainActor
final class ReminderScheduler: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let identifierPrefix = "netlas.reminder."
    static let digestPrefix = "netlas.digest."
    static let categoryIdentifier = "netlas.reminder.category"
    static let actionSnooze1h = "netlas.action.snooze1h"
    static let actionMarkDone = "netlas.action.done"
    private static let maxScheduledNotifications = 60

    // MARK: - 持久化设置

    @Published var dailyBriefingEnabled: Bool {
        didSet {
            guard dailyBriefingEnabled != oldValue else { return }
            UserDefaults.standard.set(dailyBriefingEnabled, forKey: Keys.dailyBriefingEnabled)
            onSettingsChanged?()
        }
    }

    @Published var dailyBriefingHour: Int {
        didSet {
            guard dailyBriefingHour != oldValue else { return }
            UserDefaults.standard.set(dailyBriefingHour, forKey: Keys.dailyBriefingHour)
            onSettingsChanged?()
        }
    }

    @Published var dailyBriefingMinute: Int {
        didSet {
            guard dailyBriefingMinute != oldValue else { return }
            UserDefaults.standard.set(dailyBriefingMinute, forKey: Keys.dailyBriefingMinute)
            onSettingsChanged?()
        }
    }

    @Published var alarmSoundEnabled: Bool {
        didSet {
            guard alarmSoundEnabled != oldValue else { return }
            UserDefaults.standard.set(alarmSoundEnabled, forKey: Keys.alarmSoundEnabled)
            onSettingsChanged?()
        }
    }

    @Published var autoStatutorySafetyNet: Bool {
        didSet {
            guard autoStatutorySafetyNet != oldValue else { return }
            UserDefaults.standard.set(autoStatutorySafetyNet, forKey: Keys.autoStatutorySafetyNet)
            onSettingsChanged?()
        }
    }

    @Published private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    @Published private(set) var lastTestFeedback: String?

    // MARK: - 回调（由 AppStore 接线）

    var onSettingsChanged: (() -> Void)?
    var onOpenNode: ((UUID) -> Void)?
    var onSnoozeRule: ((UUID, UUID, TimeInterval) -> Void)?
    var onDismissRule: ((UUID, UUID) -> Void)?

    private enum Keys {
        static let dailyBriefingEnabled = "netlas.notifications.dailyBriefingEnabled"
        static let dailyBriefingHour = "netlas.notifications.dailyBriefingHour"
        static let dailyBriefingMinute = "netlas.notifications.dailyBriefingMinute"
        static let alarmSoundEnabled = "netlas.notifications.alarmSoundEnabled"
        static let autoStatutorySafetyNet = "netlas.notifications.autoStatutorySafetyNet"
    }

    private struct ScheduledItem {
        let identifier: String
        let title: String
        let subtitle: String
        let body: String
        let triggerDate: Date
        let isAlarm: Bool
        let nodeID: UUID?
        let ruleID: UUID?
    }

    override init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Keys.dailyBriefingEnabled) == nil {
            dailyBriefingEnabled = true
        } else {
            dailyBriefingEnabled = defaults.bool(forKey: Keys.dailyBriefingEnabled)
        }
        dailyBriefingHour = defaults.object(forKey: Keys.dailyBriefingHour) as? Int ?? 9
        dailyBriefingMinute = defaults.object(forKey: Keys.dailyBriefingMinute) as? Int ?? 0
        if defaults.object(forKey: Keys.alarmSoundEnabled) == nil {
            alarmSoundEnabled = true
        } else {
            alarmSoundEnabled = defaults.bool(forKey: Keys.alarmSoundEnabled)
        }
        if defaults.object(forKey: Keys.autoStatutorySafetyNet) == nil {
            autoStatutorySafetyNet = true
        } else {
            autoStatutorySafetyNet = defaults.bool(forKey: Keys.autoStatutorySafetyNet)
        }
        super.init()
    }

    var canUseNotificationCenter: Bool {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
    }

    // MARK: - 授权与分类

    func configureDelegateAndCategories() {
        guard canUseNotificationCenter else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self

        let snooze = UNNotificationAction(
            identifier: Self.actionSnooze1h,
            title: "推迟 1 小时",
            options: []
        )
        let markDone = UNNotificationAction(
            identifier: Self.actionMarkDone,
            title: "标记已处理",
            options: []
        )
        let category = UNNotificationCategory(
            identifier: Self.categoryIdentifier,
            actions: [snooze, markDone],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([category])
        refreshAuthorizationStatus()
    }

    func requestAuthorizationIfNeeded() {
        guard canUseNotificationCenter else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { [weak self] _, _ in
            Task { @MainActor in
                self?.refreshAuthorizationStatus()
            }
        }
    }

    func refreshAuthorizationStatus() {
        guard canUseNotificationCenter else {
            authorizationStatus = .notDetermined
            return
        }
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            Task { @MainActor in
                self?.authorizationStatus = settings.authorizationStatus
            }
        }
    }

    func openSystemNotificationSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    // MARK: - 同步待发通知与 Dock 角标

    func sync(
        nodes: [Node],
        projects: [Project],
        urgentCount: Int = 0,
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        guard canUseNotificationCenter else { return }

        NSApp.dockTile.badgeLabel = urgentCount > 0 ? "\(urgentCount)" : nil

        let activeProjectsByID = Dictionary(
            projects.filter { !$0.isArchived }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let briefingHour = dailyBriefingHour
        let briefingMinute = dailyBriefingMinute

        var individualCandidates: [ScheduledItem] = []
        for node in nodes {
            guard !node.status.isTerminal,
                  let project = activeProjectsByID[node.projectID] else { continue }
            for rule in node.reminders where !rule.isDismissed {
                let triggerDate = rule.triggerDate(
                    for: node,
                    morningHour: briefingHour,
                    morningMinute: briefingMinute,
                    calendar: calendar
                )
                guard triggerDate > now else { continue }

                let resolved = rule.resolvedUrgency(
                    for: node,
                    siblingRules: node.reminders,
                    now: now,
                    morningHour: briefingHour,
                    morningMinute: briefingMinute,
                    calendar: calendar
                )
                let escalation = resolved.state
                let effective = resolved.urgency
                if case .allDayMorning = rule.schedule,
                   effective == .standard,
                   rule.snoozedUntil == nil,
                   dailyBriefingEnabled {
                    continue
                }

                let isAlarm = effective == .alarm
                let subtitle: String
                if escalation.isEscalated {
                    subtitle = "未确认自动升级 · \(project.name)"
                } else if isAlarm {
                    subtitle = "闹钟强提醒 · \(project.name)"
                } else {
                    subtitle = node.deadlineKind == .statutory ? "法定死线提醒" : "节点提醒"
                }
                individualCandidates.append(
                    ScheduledItem(
                        identifier: "\(Self.identifierPrefix)\(node.id.uuidString).\(rule.id.uuidString)",
                        title: "\(project.name) · \(node.title)",
                        subtitle: subtitle,
                        body: rule.message.isEmpty ? rule.shortOffsetLabel : rule.message,
                        triggerDate: triggerDate,
                        isAlarm: isAlarm,
                        nodeID: node.id,
                        ruleID: rule.id
                    )
                )
            }
        }

        var digestCandidates: [ScheduledItem] = []
        if dailyBriefingEnabled {
            for entry in Self.dailyBriefingEntries(
                nodes: nodes,
                projects: projects,
                briefingHour: briefingHour,
                briefingMinute: briefingMinute,
                now: now,
                calendar: calendar
            ) {
                let body = entry.summaries.prefix(3).joined(separator: "；")
                    + (entry.summaries.count > 3 ? " 等 \(entry.summaries.count) 项" : "")
                digestCandidates.append(
                    ScheduledItem(
                        identifier: "\(Self.digestPrefix)\(Self.dayKey.string(from: entry.dayStart))",
                        title: "Netlas 今日期限晨报（共 \(entry.summaries.count) 项）",
                        subtitle: "每日 \(String(format: "%02d:%02d", briefingHour, briefingMinute)) 汇总",
                        body: body,
                        triggerDate: entry.triggerDate,
                        isAlarm: false,
                        nodeID: nil,
                        ruleID: nil
                    )
                )
            }
        }

        let scheduled = (digestCandidates + individualCandidates)
            .sorted { $0.triggerDate < $1.triggerDate }
            .prefix(Self.maxScheduledNotifications)

        let soundEnabled = alarmSoundEnabled
        Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            let existing = await center.pendingNotificationRequests()
            let staleIDs = existing
                .map(\.identifier)
                .filter {
                    $0.hasPrefix(Self.identifierPrefix) || $0.hasPrefix(Self.digestPrefix)
                }
            if !staleIDs.isEmpty {
                center.removePendingNotificationRequests(withIdentifiers: staleIDs)
            }

            for item in scheduled {
                let content = UNMutableNotificationContent()
                content.title = item.title
                content.subtitle = item.subtitle
                content.body = item.body
                content.categoryIdentifier = Self.categoryIdentifier
                content.interruptionLevel = item.isAlarm ? .timeSensitive : .active
                if item.isAlarm {
                    content.sound = soundEnabled ? .default : nil
                } else {
                    content.sound = .default
                }
                if let nodeID = item.nodeID, let ruleID = item.ruleID {
                    content.userInfo = [
                        "nodeID": nodeID.uuidString,
                        "ruleID": ruleID.uuidString,
                    ]
                }
                let components = calendar.dateComponents(
                    [.year, .month, .day, .hour, .minute, .second],
                    from: item.triggerDate
                )
                let trigger = UNCalendarNotificationTrigger(
                    dateMatching: components,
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

    /// 纯计算未来 8 天晨报条目（便于无 UI 测试验证 `.allDayMorning` 不跨天重复）。
    nonisolated static func dailyBriefingEntries(
        nodes: [Node],
        projects: [Project],
        briefingHour: Int,
        briefingMinute: Int,
        now: Date,
        calendar: Calendar = .current
    ) -> [(dayStart: Date, triggerDate: Date, summaries: [String])] {
        let startToday = calendar.startOfDay(for: now)
        var candidateDays: [(dayStart: Date, triggerDate: Date)] = []
        candidateDays.reserveCapacity(8)
        for offset in 0...7 {
            guard let dayStart = calendar.date(byAdding: .day, value: offset, to: startToday),
                  let digestDate = calendar.date(
                      bySettingHour: briefingHour,
                      minute: briefingMinute,
                      second: 0,
                      of: dayStart
                  ),
                  digestDate > now else { continue }
            candidateDays.append((dayStart: dayStart, triggerDate: digestDate))
        }
        guard let firstDayStart = candidateDays.first?.dayStart,
              let lastDayStart = candidateDays.last?.dayStart,
              let windowEndExclusive = calendar.date(byAdding: .day, value: 1, to: lastDayStart) else {
            return []
        }

        let activeProjectsByID = Dictionary(
            projects.filter { !$0.isArchived }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        guard !activeProjectsByID.isEmpty else { return [] }

        var summariesByDayStart: [Date: [String]] = [:]
        for node in nodes {
            guard !node.status.isTerminal,
                  node.end >= firstDayStart,
                  node.end < windowEndExclusive,
                  let project = activeProjectsByID[node.projectID] else { continue }
            let endDay = calendar.startOfDay(for: node.end)
            summariesByDayStart[endDay, default: []].append("\(project.name) · \(node.title)")
        }

        var entries: [(dayStart: Date, triggerDate: Date, summaries: [String])] = []
        entries.reserveCapacity(candidateDays.count)
        for candidate in candidateDays {
            guard let summaries = summariesByDayStart[candidate.dayStart], !summaries.isEmpty else {
                continue
            }
            entries.append((
                dayStart: candidate.dayStart,
                triggerDate: candidate.triggerDate,
                summaries: summaries
            ))
        }
        return entries
    }

    // MARK: - 测试通道

    func sendTestNotification() {
        guard canUseNotificationCenter else {
            lastTestFeedback = "当前环境不支持系统通知（仅 .app 运行时可用）。"
            return
        }
        let soundEnabled = alarmSoundEnabled
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { [weak self] granted, _ in
            Task { @MainActor in
                guard let self else { return }
                self.refreshAuthorizationStatus()
                guard granted else {
                    self.lastTestFeedback = "系统通知权限未开启，请先在系统设置中允许 Netlas 通知。"
                    return
                }
                let content = UNMutableNotificationContent()
                content.title = "Netlas 测试提醒"
                content.body = "系统通知与闹钟通道工作正常，可点击推迟或打开节点。"
                content.categoryIdentifier = Self.categoryIdentifier
                content.interruptionLevel = .timeSensitive
                content.sound = soundEnabled ? .default : nil
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 2, repeats: false)
                let request = UNNotificationRequest(
                    identifier: "\(Self.identifierPrefix)test.\(UUID().uuidString)",
                    content: content,
                    trigger: trigger
                )
                try? await UNUserNotificationCenter.current().add(request)
                self.lastTestFeedback = "已发送测试通知，约 2 秒后在右上角弹出。"
            }
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let userInfo = response.notification.request.content.userInfo
        let nodeID = (userInfo["nodeID"] as? String).flatMap(UUID.init(uuidString:))
        let ruleID = (userInfo["ruleID"] as? String).flatMap(UUID.init(uuidString:))
        let actionIdentifier = response.actionIdentifier

        await MainActor.run {
            guard let nodeID else { return }
            switch actionIdentifier {
            case Self.actionSnooze1h:
                if let ruleID { self.onSnoozeRule?(nodeID, ruleID, 3600) }
            case Self.actionMarkDone:
                if let ruleID { self.onDismissRule?(nodeID, ruleID) }
            default:
                NSApp.activate(ignoringOtherApps: true)
                self.onOpenNode?(nodeID)
            }
        }
    }

    private static let dayKey: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd"
        return formatter
    }()
}
