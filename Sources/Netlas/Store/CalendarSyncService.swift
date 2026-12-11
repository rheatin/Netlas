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
    /// 冷启动后是否已对「Netlas」日历做过一次全窗口孤儿扫描（每个进程只做一次）。
    private var didInitialCalendarScan = false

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

    /// 向标识变更表写入「清空事件标识」：Swift `[UUID: String?]` 直接下标赋 `nil` 会删键，必须用 `updateValue(nil, forKey:)`。
    static func markIdentifierCleared(_ nodeID: UUID, in changes: inout [UUID: String?]) {
        changes.updateValue(nil, forKey: nodeID)
    }

    // MARK: - 队列内执行

    private func performReconcile(nodes: [Node], projects: [Project]) -> Outcome {
        var outcome = Outcome()
        let projectByID = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        guard let calendar = ensureCalendar() else {
            outcome.error = lastError
            return outcome
        }

        let eligible = nodes.filter {
            CalendarSyncMapping.shouldSync($0, project: projectByID[$0.projectID])
        }
        let eligibleIDs = Set(eligible.map(\.id))
        var newSnapshot: [UUID: (eventIdentifier: String, fingerprint: Int)] = [:]
        var errors: [String] = []
        var removedEventIdentifiers = Set<String>()

        // 删除：快照里有、现在不再符合条件的节点（被删或取消法定死线）。
        for (nodeID, entry) in snapshot where !eligibleIDs.contains(nodeID) {
            if let event = eventStore.event(withIdentifier: entry.eventIdentifier) {
                do {
                    try eventStore.remove(event, span: .thisEvent)
                    if let identifier = event.eventIdentifier {
                        removedEventIdentifiers.insert(identifier)
                    }
                } catch {
                    errors.append("删除日历事件失败：\(error.localizedDescription)")
                }
            }
            Self.markIdentifierCleared(nodeID, in: &outcome.identifierChanges)
        }

        // 删除：仍在库里但已不符合同步条件的节点（完成/未触发/归档），即便快照丢失也要清事件。
        for node in nodes where !eligibleIDs.contains(node.id) {
            guard let identifier = node.calendarEventIdentifier else { continue }
            if !removedEventIdentifiers.contains(identifier),
               let event = eventStore.event(withIdentifier: identifier) {
                do {
                    try eventStore.remove(event, span: .thisEvent)
                    removedEventIdentifiers.insert(identifier)
                } catch {
                    errors.append("删除日历事件失败：\(error.localizedDescription)")
                }
            }
            Self.markIdentifierCleared(node.id, in: &outcome.identifierChanges)
        }

        // 冷启动孤儿扫描：窗口内带节点标记的事件，孤儿删除、合格事件回收复用，避免重复创建。
        var recoveredEvents: [UUID: EKEvent] = [:]
        if !didInitialCalendarScan {
            let now = Date()
            let dateCalendar = Calendar.current
            let rangeStart = dateCalendar.date(byAdding: .year, value: -2, to: now) ?? now
            let rangeEnd = dateCalendar.date(byAdding: .year, value: 5, to: now) ?? now
            let predicate = eventStore.predicateForEvents(
                withStart: rangeStart,
                end: rangeEnd,
                calendars: [calendar]
            )
            for event in eventStore.events(matching: predicate) {
                guard let nodeID = CalendarSyncMapping.nodeID(fromEventNotes: event.notes),
                      let identifier = event.eventIdentifier,
                      removedEventIdentifiers.contains(identifier) == false
                else { continue }
                if eligibleIDs.contains(nodeID) {
                    if recoveredEvents[nodeID] == nil {
                        recoveredEvents[nodeID] = event
                    }
                } else {
                    do {
                        try eventStore.remove(event, span: .thisEvent)
                        removedEventIdentifiers.insert(identifier)
                        Self.markIdentifierCleared(nodeID, in: &outcome.identifierChanges)
                    } catch {
                        errors.append("清理孤儿日历事件失败：\(error.localizedDescription)")
                    }
                }
            }
            didInitialCalendarScan = true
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
            let foundEvent = existingID.flatMap { eventStore.event(withIdentifier: $0) }
                ?? recoveredEvents[node.id]
            let event = foundEvent ?? EKEvent(eventStore: eventStore)
            let alreadyMatches = foundEvent != nil
                && event.title == descriptor.title
                && event.startDate == descriptor.startDate
                && event.endDate == descriptor.endDate
                && event.isAllDay == descriptor.isAllDay
                && event.notes == descriptor.notes
            event.calendar = calendar
            event.title = descriptor.title
            event.startDate = descriptor.startDate
            event.endDate = descriptor.endDate
            event.isAllDay = descriptor.isAllDay
            event.notes = descriptor.notes
            event.timeZone = descriptor.isAllDay ? nil : TimeZone.current
            if alreadyMatches {
                if let identifier = event.eventIdentifier {
                    newSnapshot[node.id] = (identifier, fingerprint)
                    if node.calendarEventIdentifier != identifier {
                        outcome.identifierChanges[node.id] = identifier
                    }
                }
            } else {
                do {
                    try eventStore.save(event, span: .thisEvent)
                    if let identifier = event.eventIdentifier {
                        newSnapshot[node.id] = (identifier, fingerprint)
                        if node.calendarEventIdentifier != identifier {
                            outcome.identifierChanges[node.id] = identifier
                        }
                    }
                } catch {
                    errors.append("同步「\(node.title)」失败：\(error.localizedDescription)")
                    if let entry = snapshot[node.id] {
                        newSnapshot[node.id] = entry
                    }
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
