import EventKit
import Foundation

/// 法定死线节点 → 系统日历「Netlas」的增量直写同步（EventKit）。
///
/// 语义（已锁定决定）：专用日历「Netlas」；只同步法定死线节点；节点改期/改名更新事件；
/// 节点删除或取消法定死线属性时删除事件。事件标识保存在 `Node.calendarEventIdentifier`。
///
/// 纪律：只在已获「完全访问」授权时工作；未授权时静默跳过（由设置页入口负责请求授权）；
/// 同步失败不抛进主流程，错误写入 `lastError` 留痕。所有 EventKit 读写在专用串行队列执行。
final class CalendarSyncService {
    enum Authorization: Equatable {
        case notDetermined
        case fullAccess
        case writeOnly
        case denied
        case restricted

        init(_ status: EKAuthorizationStatus) {
            switch status {
            case .fullAccess: self = .fullAccess
            case .writeOnly: self = .writeOnly
            case .denied: self = .denied
            case .restricted: self = .restricted
            case .notDetermined: self = .notDetermined
            @unknown default: self = .denied
            }
        }
    }

    /// reconcile 完成回调携带的结果：标识变更（nodeID → 新标识；值为 nil 表示事件已删、需清字段）。
    struct Outcome {
        var identifierChanges: [UUID: String?] = [:]
        var error: String?
        var syncDate: Date?
        var syncedEventCount: Int = 0
    }

    private let eventStore = EKEventStore()
    private let queue = DispatchQueue(label: "com.char.netlas.calendar-sync")
    /// 上次成功同步的快照（nodeID → 事件标识 + 内容指纹），增量 diff 的依据（仅内存）。
    private var snapshot: [UUID: (eventIdentifier: String, fingerprint: Int)] = [:]

    private(set) var lastError: String?
    private(set) var lastSyncDate: Date?
    private(set) var syncedEventCount: Int = 0

    var authorization: Authorization {
        Authorization(EKEventStore.authorizationStatus(for: .event))
    }

    /// 请求日历完全访问授权（会触发系统授权弹窗，只能由用户在界面上点）。
    func requestFullAccess() async -> Bool {
        (try? await eventStore.requestFullAccessToEvents()) ?? false
    }

    /// 增量同步：与快照 diff 后只对新增/变更/删除的节点动 EventKit。
    /// 未获完全访问授权时直接返回（completion 不回调，调用方状态保持原样）。
    func reconcile(
        nodes: [Node],
        projects: [Project],
        completion: @escaping (Outcome) -> Void
    ) {
        guard authorization == .fullAccess else { return }
        queue.async { [weak self] in
            guard let self else { return }
            completion(self.performReconcile(nodes: nodes, projects: projects))
        }
    }

    // MARK: - 队列内执行

    private func performReconcile(nodes: [Node], projects: [Project]) -> Outcome {
        var outcome = Outcome()
        let projectByID = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })

        guard let calendar = ensureCalendar() else {
            outcome.error = lastError
            return outcome
        }

        let eligible = nodes.filter { CalendarSyncMapping.shouldSync($0) }
        let eligibleIDs = Set(eligible.map(\.id))
        var newSnapshot: [UUID: (eventIdentifier: String, fingerprint: Int)] = [:]
        var errors: [String] = []

        // 删除：快照里有、现在不再符合条件的节点（被删或取消法定死线）。
        for (nodeID, entry) in snapshot where !eligibleIDs.contains(nodeID) {
            if let event = eventStore.event(withIdentifier: entry.eventIdentifier) {
                do {
                    try eventStore.remove(event, span: .thisEvent)
                } catch {
                    errors.append("删除日历事件失败：\(error.localizedDescription)")
                }
            }
            outcome.identifierChanges.updateValue(nil, forKey: nodeID)
        }

        // 新增 / 更新。
        for node in eligible {
            let project = projectByID[node.projectID]
            guard let descriptor = CalendarSyncMapping.descriptor(for: node, project: project) else {
                continue
            }
            let fingerprint = CalendarSyncMapping.fingerprint(for: node, project: project)
            if let entry = snapshot[node.id], entry.fingerprint == fingerprint {
                newSnapshot[node.id] = entry
                continue
            }
            let existingID = snapshot[node.id]?.eventIdentifier ?? node.calendarEventIdentifier
            let event: EKEvent
            if let existingID, let found = eventStore.event(withIdentifier: existingID) {
                event = found
            } else {
                event = EKEvent(eventStore: eventStore)
            }
            event.calendar = calendar
            event.title = descriptor.title
            event.startDate = descriptor.startDate
            event.endDate = descriptor.endDate
            event.isAllDay = descriptor.isAllDay
            event.notes = descriptor.notes
            event.timeZone = descriptor.isAllDay ? nil : TimeZone.current
            do {
                try eventStore.save(event, span: .thisEvent)
                newSnapshot[node.id] = (event.eventIdentifier, fingerprint)
                if existingID != event.eventIdentifier {
                    outcome.identifierChanges[node.id] = event.eventIdentifier
                }
            } catch {
                errors.append("同步「\(node.title)」失败：\(error.localizedDescription)")
                if let entry = snapshot[node.id] {
                    newSnapshot[node.id] = entry
                }
            }
        }

        snapshot = newSnapshot
        syncedEventCount = newSnapshot.count
        lastSyncDate = Date()
        lastError = errors.isEmpty ? nil : errors.joined(separator: "；")
        outcome.error = lastError
        outcome.syncDate = lastSyncDate
        outcome.syncedEventCount = syncedEventCount
        return outcome
    }

    /// 找到或创建专用日历「Netlas」。
    private func ensureCalendar() -> EKCalendar? {
        if let existing = eventStore.calendars(for: .event).first(where: {
            $0.title == CalendarSyncMapping.calendarTitle && $0.allowsContentModifications
        }) {
            return existing
        }
        let calendar = EKCalendar(for: .event, eventStore: eventStore)
        calendar.title = CalendarSyncMapping.calendarTitle
        let source = eventStore.defaultCalendarForNewEvents?.source
            ?? eventStore.sources.first(where: { $0.sourceType == .calDAV })
            ?? eventStore.sources.first
        guard let source else {
            lastError = "未找到可写的日历账户，无法创建「Netlas」日历"
            return nil
        }
        calendar.source = source
        calendar.cgColor = CGColor(red: 0.91, green: 0.36, blue: 0.16, alpha: 1)
        do {
            try eventStore.saveCalendar(calendar, commit: true)
            return calendar
        } catch {
            lastError = "创建日历「Netlas」失败：\(error.localizedDescription)"
            return nil
        }
    }
}
