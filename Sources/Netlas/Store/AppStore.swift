import Foundation
import SwiftUI
import AppKit
import Observation

/// 项目编辑器提交的当事人草稿：引用人员库已有人员，或现场新建人员。
struct ProjectEditorPartyInput {
    var existingPersonID: UUID?
    var newPersonName: String?
    var role: PartyRole?
    var side: PartySide?
}

/// 项目编辑器的一次原子提交：项目字段、内联新建人员、流程模板、卷宗绑定与最近用色
/// 都在同一份快照与同一次落盘内完成，⌘Z 一次即可整体回滚。
struct ProjectEditorInput {
    var name: String
    var color: ProjectColor
    var customColorHex: String?
    var caseNumber: String?
    var court: String?
    var parties: [ProjectEditorPartyInput]
    var blueprintID: String?
    var folderPath: String?
    var folderBookmarkData: Data?
    var isArchived: Bool
    var ledgerFields: [String: String]? = nil
}

struct PendingLedgerImport: Identifiable {
    let id = UUID()
    let fileName: String
    let data: Data
}

struct CaseLedgerImportResult: Equatable {
    let createdProjects: Int
    let updatedProjects: Int
    let createdNodes: Int
    let createdPersons: Int
}

/// 应用状态中心：持有全部数据，是视图的单一事实源。
/// 视图只通过这里读写数据；持久化走 DataStore 协议。
@MainActor
@Observable
final class AppStore {
    private(set) var data: AppData {
        didSet { dataRevision &+= 1 }
    }
    var selectedNodeID: UUID?
    var selectedProjectID: UUID?
    /// 人员库当前选中的人员（⌘K 人员跳转与列表共用）。
    var selectedPersonID: UUID?
    /// 待确认删除的节点 id（由菜单/右键菜单发起，ContentView 弹确认框）。
    var pendingDeleteNodeID: UUID?
    /// 待确认载入律师示例数据（由菜单发起，ContentView 弹确认框）。
    var pendingResetToSeed: Bool = false
    /// 是否显示已归档案件/项目。
    var showArchivedProjects: Bool = false
    /// 正在编辑的案件/项目 id（供项目编辑 sheet 使用）。
    var editingProjectID: UUID?
    /// 当前在侧栏聚焦的单个案件 id；nil 表示查看「全部在办案件」。
    var focusedProjectID: UUID?
    /// 当前通过侧栏案件集导航进入的案件集合；nil 表示未进入案件集。
    var focusedCaseGroupID: UUID?
    /// 侧栏统一筛选：驱动侧栏行集与全部右侧视图的数据范围。
    var caseFilter = SidebarCaseFilter()
    /// 关系图谱当前聚焦的节点或案件；nil 时由 RelationGraphView 自动解析。
    var relationFocus: RelationFocus?
    /// 是否显示全局快速定位浮层（⌘K）。
    var showQuickJump: Bool = false
    /// 菜单 ⌘⌥I 触发节点详情显隐；ContentView 消费后按工具栏同一逻辑切换。
    var toggleInspectorTrigger: UInt64 = 0
    /// 是否显示行业模板 / 备份 / 更新设置。
    var showWorkspaceSettings: Bool = false
    /// 首次启动的新手引导（也可从设置里重新打开）。
    var showOnboardingSheet: Bool = false
    /// 待预览确认的案件台账导入文件（由打开面板后置位）。
    var pendingLedgerImport: PendingLedgerImport?
    /// 设置面板初始标签：0 行业模板 / 1 通知与闹钟 / 2 数据备份与导出 / 3 软件更新。
    var workspaceSettingsTab: Int = 0
    /// 新建项目弹窗（工具栏与空工作区欢迎页共用）。
    var showNewProjectSheet: Bool = false
    /// 待确认载入当前行业示范数据。
    var pendingDemoReset: Bool = false
    /// 待确认清空当前工作区回到空白欢迎页。
    var pendingClearWorkspace: Bool = false
    /// 由其他视图发起的视图切换请求，ContentView 消费后清空。
    var requestedView: AppView?
    /// 撤销 / 重做快照（AppData 为纯值类型，最多保留 40 步）。
    private(set) var undoStack: [AppData] = []
    private(set) var redoStack: [AppData] = []

    /// 数据文件损坏时回退到种子数据，置位供界面/报告说明。
    private(set) var didFallbackToSeed = false
    /// 数据内容版本号：任何写回数据的路径都会自增，供画布/总览缓存失效；
    /// 选中节点等纯 UI 状态绝不自增（v0.2.2 点击性能）。
    private(set) var dataRevision: UInt64 = 0
    private(set) var lastError: String?
    /// 未来版本数据或损坏文件回退时开启只读保护，绝不覆盖磁盘原文件。
    private(set) var isWriteProtectedForSafety: Bool = false
    private(set) var safetyBannerMessage: String? = nil
    private(set) var lastBackupURL: URL? = nil
    /// 当前触发的应用内闹钟（需用户确认或推迟）。
    private(set) var activeAlarms: [ActiveAlarmItem] = []

    @ObservationIgnored private let store: DataStore
    @ObservationIgnored private let useSeedOnly: Bool
    let reminderScheduler = ReminderScheduler()
    let calendarSync = CalendarSyncService()
    /// 日历同步状态镜像（供设置页展示；服务本身在后台队列工作）。
    private(set) var calendarAuthState: CalendarSyncService.Authorization = .notDetermined
    private(set) var calendarLastSyncError: String?
    private(set) var calendarLastSyncDate: Date?
    private(set) var calendarSyncedCount: Int = 0
    /// 正在回写日历事件标识时置位，避免回写触发的落盘再次进入同步。
    @ObservationIgnored private var isApplyingCalendarIdentifiers = false
    @ObservationIgnored private var lastUndoCoalescingKey: String?
    @ObservationIgnored private var lastUndoTime: Date = .distantPast
    @ObservationIgnored private var acknowledgedAlarmKeys: Set<String> = []
    @ObservationIgnored private var alarmTickerTask: Task<Void, Never>?

    // MARK: - O(1) 索引缓存（按 dataRevision 懒刷新）

    @ObservationIgnored private var indexCacheRevision: UInt64 = .max
    @ObservationIgnored private var nodeByIDCache: [UUID: Node] = [:]
    @ObservationIgnored private var projectByIDCache: [UUID: Project] = [:]
    @ObservationIgnored private var personByIDCache: [UUID: Person] = [:]
    @ObservationIgnored private var linksByNodeIDCache: [UUID: [NodeLink]] = [:]
    @ObservationIgnored private var childrenByParentIDCache: [UUID: [Node]] = [:]
    @ObservationIgnored private var referenceCountByPersonIDCache: [UUID: Int] = [:]
    @ObservationIgnored private var adjacencyCache: [UUID: [UUID]] = [:]
    @ObservationIgnored private var nodesByProjectIDCache: [UUID: [Node]] = [:]

    // MARK: - 利害冲突派生缓存（按 dataRevision + includeArchived 懒刷新）

    @ObservationIgnored private var conflictCacheRevision: UInt64 = .max
    @ObservationIgnored private var conflictCacheIncludeArchived = true
    @ObservationIgnored private var conflictCacheAll: [InterestConflict] = []
    @ObservationIgnored private var conflictCacheByPersonID: [UUID: [InterestConflict]] = [:]

    // MARK: - 防抖后台落盘

    @ObservationIgnored private let saveQueue = DispatchQueue(
        label: "com.char.netlas.persist",
        qos: .utility
    )
    @ObservationIgnored private var debouncedSaveWorkItem: DispatchWorkItem?
    @ObservationIgnored private var hasPendingDebouncedSave = false
    @ObservationIgnored private var saveGeneration: UInt64 = 0

    init(
        store: DataStore = JSONFileStore(),
        useSeedOnly: Bool = false,
        initialDataOverride: AppData? = nil
    ) {
        self.store = store
        if let override = initialDataOverride {
            // 内存态数据集（截图 / 压力测试）：永不写回磁盘 data.json。
            self.useSeedOnly = true
            self.data = override
        } else {
            self.useSeedOnly = useSeedOnly
            if useSeedOnly {
                self.data = AppData.seed()
            } else {
                do {
                    switch try store.loadDetailed() {
                    case .empty:
                        self.data = AppData.empty()
                    case .loaded(let loaded):
                        self.data = loaded
                    case .migrated(let loaded, _, let backupURL):
                        self.data = loaded
                        self.lastBackupURL = backupURL
                        do {
                            try store.save(loaded)
                            self.lastError = nil
                        } catch {
                            self.lastError = "迁移后保存失败：\(error.localizedDescription)"
                        }
                    case .newerSchema(let loaded, let fileVersion, let backupURL):
                        self.data = loaded
                        self.lastBackupURL = backupURL
                        self.isWriteProtectedForSafety = true
                        self.safetyBannerMessage = "当前数据由更新版本的 Netlas (v\(fileVersion)) 创建，已自动备份并开启只读保护，请先更新应用后再保存修改。"
                    }
                } catch {
                    // 数据文件损坏：回退种子数据，不崩溃。
                    self.data = AppData.seed()
                    self.didFallbackToSeed = true
                    self.isWriteProtectedForSafety = true
                    self.lastBackupURL = store.quarantineCorruptFile()
                    self.lastError = "数据文件损坏，已回退到种子数据：\(error.localizedDescription)"
                    self.safetyBannerMessage = "数据文件无法读取，已隔离原文件并开启只读保护。请从备份恢复或开始新数据后再保存修改。"
                }
            }
        }
        self.calendarAuthState = calendarSync.authorization
        configureReminderScheduler()
        syncRemindersAndBadge()
    }

    private func configureReminderScheduler() {
        reminderScheduler.onSettingsChanged = { [weak self] in
            guard let self else { return }
            self.syncRemindersAndBadge()
        }
        reminderScheduler.onOpenNode = { [weak self] nodeID in
            guard let self, self.node(with: nodeID) != nil else { return }
            self.selectedNodeID = nodeID
            self.acknowledgeAlarm(nodeID: nodeID, ruleID: nil)
        }
        reminderScheduler.onSnoozeRule = { [weak self] nodeID, ruleID, interval in
            guard let self else { return }
            self.snoozeReminder(
                nodeID: nodeID,
                ruleID: ruleID,
                until: Date().addingTimeInterval(interval)
            )
        }
        reminderScheduler.onDismissRule = { [weak self] nodeID, ruleID in
            self?.dismissReminder(nodeID: nodeID, ruleID: ruleID)
        }
        reminderScheduler.configureDelegateAndCategories()
        reminderScheduler.requestAuthorizationIfNeeded()
    }

    // MARK: - 基础查询

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var vocabulary: DomainVocabulary { data.workspaceTemplate.vocabulary }

    // MARK: - 撤销 / 重做

    func undo() {
        flushPendingSave()
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(data)
        trimUndoStacks()
        data = previous
        lastUndoCoalescingKey = nil
        lastUndoTime = .distantPast
        validateSelections()
        save()
    }

    func redo() {
        flushPendingSave()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(data)
        trimUndoStacks()
        data = next
        lastUndoCoalescingKey = nil
        lastUndoTime = .distantPast
        validateSelections()
        save()
    }

    private func recordUndoSnapshot(coalescingKey: String? = nil) {
        let now = Date()
        if let coalescingKey,
           coalescingKey == lastUndoCoalescingKey,
           now.timeIntervalSince(lastUndoTime) < 1.2 {
            lastUndoTime = now
            return
        }
        undoStack.append(data)
        trimUndoStacks()
        redoStack.removeAll()
        lastUndoCoalescingKey = coalescingKey
        lastUndoTime = now
    }

    private func trimUndoStacks() {
        if undoStack.count > 40 { undoStack.removeFirst(undoStack.count - 40) }
        if redoStack.count > 40 { redoStack.removeFirst(redoStack.count - 40) }
    }

    private func validateSelections() {
        if let selectedNodeID, node(with: selectedNodeID) == nil { self.selectedNodeID = nil }
        if let selectedProjectID, project(with: selectedProjectID) == nil { self.selectedProjectID = nil }
        if let selectedPersonID, person(id: selectedPersonID) == nil { self.selectedPersonID = nil }
        if let focusedProjectID, project(with: focusedProjectID) == nil { self.focusedProjectID = nil }
        if let focusedCaseGroupID,
           !data.savedCaseGroups.contains(where: { $0.id == focusedCaseGroupID }) {
            self.focusedCaseGroupID = nil
        }
        if let editingProjectID, project(with: editingProjectID) == nil { self.editingProjectID = nil }
        switch relationFocus {
        case .some(.node(let id)) where node(with: id) == nil:
            relationFocus = nil
        case .some(.project(let id)) where project(with: id) == nil:
            relationFocus = nil
        case .some(.person(let id)) where person(id: id) == nil:
            relationFocus = nil
        default:
            break
        }
    }

    /// 当前可见项目（未归档项目；开启 `showArchivedProjects` 时包含全部项目）。
    var activeProjects: [Project] {
        showArchivedProjects ? data.projects : data.projects.filter { !$0.isArchived }
    }

    /// 属于当前可见项目的节点集合。
    var visibleNodes: [Node] {
        let visibleProjectIDs = Set(activeProjects.map(\.id))
        return data.nodes.filter { visibleProjectIDs.contains($0.projectID) }
    }

    /// 侧栏聚焦筛选后的案件列表（未聚焦时为全部在办案件）。
    var scopedProjects: [Project] {
        if let fid = focusedProjectID, let focused = project(with: fid) {
            return [focused]
        }
        if let group = activeCaseGroup {
            // 案件集只收在办案件：即使开启「显示归档」，组内已归档成员也不进入右侧作用域，
            // 与侧栏案件集行与计数保持一致。
            let activeByID = Dictionary(
                uniqueKeysWithValues: data.projects.filter { !$0.isArchived }.map { ($0.id, $0) }
            )
            let groupProjects = group.projectIDs.compactMap { activeByID[$0] }
            guard caseFilter.isActive else { return groupProjects }
            return groupProjects.filter { projectMatchesCaseFilter($0) }
        }
        guard caseFilter.isActive else { return activeProjects }
        return activeProjects.filter { projectMatchesCaseFilter($0) }
    }

    /// 侧栏聚焦筛选后的节点列表（供时间轴、列表与聚焦态提醒总览使用）。
    var scopedNodes: [Node] {
        let ids = Set(scopedProjects.map(\.id))
        return data.nodes.filter { ids.contains($0.projectID) }
    }

    /// 清空侧栏筛选，恢复全部在办案件。
    func resetCaseFilter() {
        caseFilter = SidebarCaseFilter()
    }

    /// 当前案件集（仍存在于数据中的命名分组）。
    var activeCaseGroup: SavedCaseGroup? {
        guard let focusedCaseGroupID else { return nil }
        return data.savedCaseGroups.first { $0.id == focusedCaseGroupID }
    }

    /// 是否处于任一案件范围（单案、案件集或侧栏筛选）。
    var hasCaseScope: Bool {
        focusedProjectID != nil || activeCaseGroup != nil || caseFilter.isActive
    }

    /// 勾选或取消勾选一个案件。勾选立即退出单案聚焦，让右侧显示勾选集合。
    func toggleCaseSelection(_ projectID: UUID) {
        guard project(with: projectID) != nil else { return }
        if caseFilter.selectedProjectIDs.isEmpty,
           let focusedID = focusedProjectID {
            caseFilter.selectedProjectIDs.insert(focusedID)
            focusedProjectID = nil
            if !projectBelongsToActiveGroup(focusedID) {
                focusedCaseGroupID = nil
            }
            if focusedID == projectID {
                return
            }
        }
        if caseFilter.selectedProjectIDs.contains(projectID) {
            caseFilter.selectedProjectIDs.remove(projectID)
        } else {
            caseFilter.selectedProjectIDs.insert(projectID)
            focusedProjectID = nil
            if !projectBelongsToActiveGroup(projectID) {
                focusedCaseGroupID = nil
            }
        }
    }

    /// 从单案聚焦进入多选时，把当前案件作为第一个勾选项，避免首个案件被丢掉。
    func seedFocusedCaseIntoSelection() {
        guard caseFilter.selectedProjectIDs.isEmpty,
              let focusedProjectID,
              project(with: focusedProjectID) != nil else {
            return
        }
        caseFilter.selectedProjectIDs.insert(focusedProjectID)
        self.focusedProjectID = nil
        if !projectBelongsToActiveGroup(focusedProjectID) {
            focusedCaseGroupID = nil
        }
    }

    /// 只清空勾选集合，保留关键词、单位与阶段筛选。
    func clearCaseSelection() {
        caseFilter.selectedProjectIDs.removeAll()
    }

    /// 单案聚焦是更窄的临时状态，进入时清空其他多选案件。
    func focusSingleCase(_ projectID: UUID) {
        guard project(with: projectID) != nil else { return }
        clearCaseSelection()
        if !projectBelongsToActiveGroup(projectID) {
            focusedCaseGroupID = nil
        }
        focusedProjectID = projectID
    }

    private func projectBelongsToActiveGroup(_ projectID: UUID) -> Bool {
        activeCaseGroup?.projectIDs.contains(projectID) == true
    }

    /// 离开案件作用域：清空单案聚焦、案件集与多选批次，保留关键词等筛选条件。
    func clearCaseFocus() {
        focusedProjectID = nil
        focusedCaseGroupID = nil
        clearCaseSelection()
    }

    /// 将当前多选批次保存为可复用的案件集。
    @discardableResult
    func saveCaseSelectionGroup(name: String) -> SavedCaseGroup? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let selected = caseFilter.selectedProjectIDs
        let orderedIDs = data.projects
            .filter { selected.contains($0.id) && !$0.isArchived }
            .map(\.id)
        guard !orderedIDs.isEmpty else { return nil }

        let group = SavedCaseGroup(name: trimmed, projectIDs: orderedIDs)
        recordUndoSnapshot()
        data.savedCaseGroups.append(group)
        focusedCaseGroupID = nil
        save()
        return group
    }

    /// 进入案件集导航（等同打开文件夹）：清空筛选与多选，只显示组内仍在办的案件。
    func applyCaseGroup(_ groupID: UUID) {
        guard data.savedCaseGroups.contains(where: { $0.id == groupID }) else {
            return
        }
        // 组内案件可能已全部归档或删除：此时仍然进入案件集，
        // 侧栏范围条会显示「0 案」并保留「退出」，比点击无反应更容易理解。
        focusedProjectID = nil
        focusedCaseGroupID = groupID
        // 进入案件集即重置范围：残留的 relationFocus 会指向组外案件/节点。
        relationFocus = nil
        caseFilter = SidebarCaseFilter()
    }

    func deleteCaseGroup(_ groupID: UUID) {
        guard let group = data.savedCaseGroups.first(where: { $0.id == groupID }) else {
            return
        }
        recordUndoSnapshot()
        let isCurrentlyFocused = focusedCaseGroupID == groupID
        let wasSelectedAsBatch = caseFilter.selectedProjectIDs == Set(group.projectIDs)
        data.savedCaseGroups.removeAll { $0.id == groupID }
        if isCurrentlyFocused {
            focusedCaseGroupID = nil
        }
        if wasSelectedAsBatch {
            clearCaseSelection()
        }
        save()
    }

    /// 右侧视图统一使用的范围摘要（单案聚焦时由各视图展示自己的聚焦提示）。
    var activeScopeSummary: String? {
        guard focusedProjectID == nil else { return nil }
        if let group = activeCaseGroup {
            return "案件集：\(group.name)"
        }
        guard caseFilter.isActive else { return nil }
        return caseFilter.summaryText
    }

    static let canonicalStageCategories: [String] = [
        "一审", "二审", "执行", "仲裁", "债权申报", "破产", "诉前调",
    ]

    /// 阶段筛选菜单：按案件阶段关键词统计在办案件。
    func availableCaseStages(in projects: [Project]? = nil) -> [(stage: String, count: Int)] {
        let pool = projects ?? activeProjects
        var counts: [(stage: String, count: Int)] = []
        for stage in Self.canonicalStageCategories {
            let count = pool.filter { project in
                project.ledgerCaseStage?.localizedCaseInsensitiveContains(stage) == true
            }.count
            if count > 0 {
                counts.append((stage: stage, count: count))
            }
        }
        return counts.sorted { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            let lhsIndex = Self.canonicalStageCategories.firstIndex(of: lhs.stage) ?? Int.max
            let rhsIndex = Self.canonicalStageCategories.firstIndex(of: rhs.stage) ?? Int.max
            return lhsIndex < rhsIndex
        }
    }

    /// 侧栏与右侧视图共用的唯一案件匹配实现。
    func projectMatchesCaseFilter(
        _ project: Project,
        applyingSelection: Bool = true
    ) -> Bool {
        guard caseFilter.isActive else { return true }
        ensureIndexCache()

        if applyingSelection, !caseFilter.selectedProjectIDs.isEmpty {
            guard caseFilter.selectedProjectIDs.contains(project.id) else { return false }
        }

        if let unit = caseFilter.unit {
            let projectUnit = project.ledgerRegistrationUnit?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let unitKey = projectUnit.isEmpty ? SidebarCaseFilter.unassignedUnitKey : projectUnit
            guard unitKey == unit else { return false }
        }

        if let stage = caseFilter.stage {
            guard project.ledgerCaseStage?
                .localizedCaseInsensitiveContains(stage) == true else { return false }
        }

        if caseFilter.onlyWithActionableNodes {
            let hasActionable = nodesByProjectIDCache[project.id]?.contains {
                !$0.status.isTerminal
            } ?? false
            guard hasActionable else { return false }
        }

        let query = caseFilter.trimmedSearch
        guard !query.isEmpty else { return true }

        func matches(_ value: String?) -> Bool {
            value?.localizedCaseInsensitiveContains(query) == true
        }
        if matches(project.name)
            || matches(project.caseNumber)
            || matches(project.court)
            || matches(project.ledgerArchiveNumber)
            || matches(project.ledgerRegistrationUnit)
            || matches(project.ledgerCauseOfAction)
            || matches(project.ledgerCaseStage)
            || matches(project.ledgerProjectContact)
            || matches(project.ledgerLawyerContact) {
            return true
        }
        for reference in project.parties {
            if matches(personByIDCache[reference.personId]?.name)
                || matches(reference.role?.label)
                || matches(reference.side?.label) {
                return true
            }
        }
        if project.parties.isEmpty {
            if matches(project.clientName)
                || matches(project.partyRole?.label)
                || matches(project.partySide?.label) {
                return true
            }
        }
        return false
    }

    /// 将关系图谱聚焦到指定节点或案件，并请求切换到关系图谱视图。
    func focusInRelationGraph(_ focus: RelationFocus) {
        relationFocus = focus
        if case .node(let id) = focus {
            selectedNodeID = id
        }
        requestedView = .relation
    }

    /// 从人员库/提醒总览跳转到人员视角关系图谱。
    func focusPersonInRelationGraph(_ personID: UUID) {
        guard person(id: personID) != nil else { return }
        relationFocus = .person(personID)
        requestedView = .relation
    }

    /// 跳转到人员库并选中指定人员（⌘K 人员命中与关系行点击共用）。
    func openPerson(_ personID: UUID) {
        guard person(id: personID) != nil else { return }
        selectedPersonID = personID
        requestedView = .persons
    }

    /// 菜单 ⌘⌥I：请求切换节点详情（Inspector）显隐。
    func requestToggleInspector() {
        toggleInspectorTrigger &+= 1
    }

    /// 网络图专用作用域：单案聚焦时保留该案件全部节点以及与它有直接跨案连线的对端节点，
    /// 确保查看单个案件时跨案交集关系依然完整可见。
    func networkScope() -> (projects: [Project], nodes: [Node]) {
        guard let fid = focusedProjectID, let focused = project(with: fid) else {
            return (scopedProjects, scopedNodes)
        }
        let ownNodes = data.nodes.filter { $0.projectID == fid }
        let ownIDs = Set(ownNodes.map(\.id))
        var partnerNodeIDs: Set<UUID> = []
        for link in data.links {
            if ownIDs.contains(link.sourceNodeID) && !ownIDs.contains(link.targetNodeID) {
                partnerNodeIDs.insert(link.targetNodeID)
            } else if ownIDs.contains(link.targetNodeID) && !ownIDs.contains(link.sourceNodeID) {
                partnerNodeIDs.insert(link.sourceNodeID)
            }
        }
        let partnerNodes = data.nodes.filter { partnerNodeIDs.contains($0.id) }
        let allNodes = ownNodes + partnerNodes
        let partnerProjectIDs = Set(partnerNodes.map(\.projectID))
        let partnerProjects = data.projects.filter { $0.id != fid && partnerProjectIDs.contains($0.id) }
        return ([focused] + partnerProjects, allNodes)
    }

    func project(with id: UUID) -> Project? {
        ensureIndexCache()
        return projectByIDCache[id]
    }

    func node(with id: UUID) -> Node? {
        ensureIndexCache()
        return nodeByIDCache[id]
    }

    func nodes(in projectID: UUID) -> [Node] {
        ensureIndexCache()
        return (nodesByProjectIDCache[projectID] ?? [])
            .sorted { ($0.start, $0.title) < ($1.start, $1.title) }
    }

    /// 按 `dataRevision` 懒重建全部 O(1) 索引；任何 `data` 变更都会让 revision 前进，
    /// 因此本方法返回后缓存永不陈旧。
    private func ensureIndexCache() {
        guard indexCacheRevision != dataRevision else { return }

        var nodeByID: [UUID: Node] = [:]
        nodeByID.reserveCapacity(data.nodes.count)
        var nodesByProjectID: [UUID: [Node]] = [:]
        nodesByProjectID.reserveCapacity(data.projects.count)
        var childrenByParentID: [UUID: [Node]] = [:]
        var adjacency: [UUID: [UUID]] = [:]
        adjacency.reserveCapacity(data.nodes.count)

        for node in data.nodes {
            nodeByID[node.id] = node
            nodesByProjectID[node.projectID, default: []].append(node)
            if let parentID = node.parentID {
                childrenByParentID[parentID, default: []].append(node)
                adjacency[node.id, default: []].append(parentID)
                adjacency[parentID, default: []].append(node.id)
            }
        }

        var projectByID: [UUID: Project] = [:]
        projectByID.reserveCapacity(data.projects.count)
        var referenceCountByPersonID: [UUID: Int] = [:]
        for project in data.projects {
            projectByID[project.id] = project
            for reference in project.parties {
                referenceCountByPersonID[reference.personId, default: 0] += 1
            }
        }

        var personByID: [UUID: Person] = [:]
        personByID.reserveCapacity(data.persons.count)
        for person in data.persons {
            personByID[person.id] = person
        }

        var linksByNodeID: [UUID: [NodeLink]] = [:]
        linksByNodeID.reserveCapacity(data.nodes.count)
        for link in data.links {
            linksByNodeID[link.sourceNodeID, default: []].append(link)
            linksByNodeID[link.targetNodeID, default: []].append(link)
            adjacency[link.sourceNodeID, default: []].append(link.targetNodeID)
            adjacency[link.targetNodeID, default: []].append(link.sourceNodeID)
        }

        nodeByIDCache = nodeByID
        projectByIDCache = projectByID
        personByIDCache = personByID
        linksByNodeIDCache = linksByNodeID
        childrenByParentIDCache = childrenByParentID
        referenceCountByPersonIDCache = referenceCountByPersonID
        adjacencyCache = adjacency
        nodesByProjectIDCache = nodesByProjectID
        indexCacheRevision = dataRevision
    }

    func children(of nodeID: UUID) -> [Node] {
        ensureIndexCache()
        return (childrenByParentIDCache[nodeID] ?? [])
            .sorted { ($0.start, $0.title) < ($1.start, $1.title) }
    }

    // MARK: - 关联查询（以 data.links 为单一事实源）

    func links(from nodeID: UUID) -> [NodeLink] {
        ensureIndexCache()
        return (linksByNodeIDCache[nodeID] ?? []).filter { $0.sourceNodeID == nodeID }
    }

    func links(to nodeID: UUID) -> [NodeLink] {
        ensureIndexCache()
        return (linksByNodeIDCache[nodeID] ?? []).filter { $0.targetNodeID == nodeID }
    }

    func links(involving nodeID: UUID) -> [NodeLink] {
        ensureIndexCache()
        return linksByNodeIDCache[nodeID] ?? []
    }

    /// 该节点所有先决依赖的上游源节点 id 列表。
    func dependencySourceIDs(of nodeID: UUID) -> [UUID] {
        links(to: nodeID)
            .filter { $0.kind == .dependency }
            .map(\.sourceNodeID)
    }

    /// 依赖于该节点的下游节点（反向先决依赖，Inspector「被依赖」区用）。
    func dependents(of nodeID: UUID) -> [Node] {
        let targetIDs = Set(
            links(from: nodeID)
                .filter { $0.kind == .dependency }
                .map(\.targetNodeID)
        )
        ensureIndexCache()
        return data.nodes.filter { targetIDs.contains($0.id) }
    }

    /// 是否允许建立从 `sourceID` 到 `targetID`、类型为 `kind` 的关联：
    /// 禁止自连、禁止完全重复 `(source, target, kind)`；仅当 `kind.enforcesAcyclic` 时校验无环。
    func canLink(from sourceID: UUID, to targetID: UUID, kind: LinkKind) -> Bool {
        guard sourceID != targetID else { return false }
        let duplicate = data.links.contains {
            $0.sourceNodeID == sourceID && $0.targetNodeID == targetID && $0.kind == kind
        }
        guard !duplicate else { return false }
        guard kind.enforcesAcyclic else { return true }

        return !wouldCreateDependencyCycle(from: sourceID, to: targetID, ignoringLinkID: nil)
    }

    /// 兼容辅助：`nodeID` 是否可先决依赖于 `sourceID`（即建立 `sourceID -> nodeID` 的 `.dependency` 连线）。
    func canDepend(nodeID: UUID, on sourceID: UUID) -> Bool {
        canLink(from: sourceID, to: nodeID, kind: .dependency)
    }

    private func wouldCreateDependencyCycle(from sourceID: UUID, to targetID: UUID, ignoringLinkID: UUID?) -> Bool {
        // 若从 targetID 沿现有 .dependency 有向边能到达 sourceID，则新增 sourceID -> targetID 会成环。
        var visited: Set<UUID> = []
        var stack = [targetID]
        while let current = stack.popLast() {
            if current == sourceID { return true }
            guard visited.insert(current).inserted else { continue }
            let nextIDs = links(from: current)
                .filter { $0.id != ignoringLinkID && $0.kind == .dependency }
                .map(\.targetNodeID)
            stack.append(contentsOf: nextIDs)
        }
        return false
    }

    /// 与选中节点相关的节点集合（全部连线传递闭包 + 父子关系），用于选中时变暗无关节点/连线。
    /// nil 表示无选中。
    func relatedNodeIDs(for selectedID: UUID?) -> Set<UUID>? {
        guard let selectedID else { return nil }
        ensureIndexCache()

        var related: Set<UUID> = [selectedID]
        var stack = [selectedID]
        while let current = stack.popLast() {
            guard let neighbors = adjacencyCache[current] else { continue }
            for neighbor in neighbors where related.insert(neighbor).inserted {
                stack.append(neighbor)
            }
        }
        return related
    }

    // MARK: - 风险收件箱 / 待办查询（纯计算，可注入 now 便于测试）

    var unresolvedAlerts: [TriggeredAlert] {
        data.triggeredAlerts
            .filter { !$0.isResolved }
            .sorted { $0.createdAt > $1.createdAt }
    }

    func overdueNodes(now: Date = Date()) -> [Node] {
        visibleNodes
            .filter { $0.isOverdue(relativeTo: now) }
            .sorted { ($0.end, $0.title) < ($1.end, $1.title) }
    }

    func upcomingDeadlines(withinDays: Int, fromOffsetDays: Int = 0, now: Date = Date()) -> [Node] {
        visibleNodes
            .filter { node in
                guard !node.status.isTerminal, !node.isOverdue(relativeTo: now) else { return false }
                let diff = node.daysUntilDeadline(relativeTo: now)
                return diff >= fromOffsetDays && diff <= withinDays
            }
            .sorted { lhs, rhs in
                if lhs.end != rhs.end { return lhs.end < rhs.end }
                if lhs.deadlineKind != rhs.deadlineKind { return lhs.deadlineKind == .statutory }
                return lhs.title < rhs.title
            }
    }

    func dueReminders(
        withinDays: Int,
        now: Date = Date()
    ) -> [(node: Node, project: Project?, rule: ReminderRule, triggerDate: Date)] {
        let cal = Calendar.current
        let startToday = cal.startOfDay(for: now)
        let windowEnd = cal.date(byAdding: .day, value: withinDays + 1, to: startToday) ?? now
        var results: [(node: Node, project: Project?, rule: ReminderRule, triggerDate: Date)] = []
        let morningHour = reminderScheduler.dailyBriefingHour
        let morningMinute = reminderScheduler.dailyBriefingMinute

        for node in visibleNodes where !node.status.isTerminal {
            let proj = project(with: node.projectID)
            for rule in node.reminders where !rule.isDismissed {
                let triggerDate = rule.triggerDate(
                    for: node,
                    morningHour: morningHour,
                    morningMinute: morningMinute,
                    calendar: cal
                )
                if triggerDate < windowEnd {
                    results.append((node: node, project: proj, rule: rule, triggerDate: triggerDate))
                }
            }
        }
        return results.sorted { $0.triggerDate < $1.triggerDate }
    }

    var waitingNodes: [Node] {
        visibleNodes
            .filter { $0.status == .waiting }
            .sorted { ($0.end, $0.title) < ($1.end, $1.title) }
    }

    /// 紧急角标数：逾期节点 + 未处理的跨案联动提醒 + 今日及已到期未关闭的节点提醒。
    func urgentBadgeCount(now: Date = Date()) -> Int {
        overdueNodes(now: now).count
            + unresolvedAlerts.count
            + dueReminders(withinDays: 0, now: now).count
    }

    /// 自动排期冲突检测：按截止日分桶后逐日两两比较，200+ 节点仍保持线性级开销。
    func scheduleConflicts(calendar: Calendar = .current) -> [ScheduleConflict] {
        let activeNodes = visibleNodes.filter { !$0.status.isTerminal }
        var buckets: [Date: [Node]] = [:]
        for node in activeNodes {
            buckets[calendar.startOfDay(for: node.end), default: []].append(node)
        }

        var conflicts: [ScheduleConflict] = []
        for (dayStart, nodesInDay) in buckets {
            let ordered = nodesInDay.sorted { lhs, rhs in
                if lhs.end != rhs.end { return lhs.end < rhs.end }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            guard ordered.count > 1 else { continue }

            for firstIndex in 0..<(ordered.count - 1) {
                for secondIndex in (firstIndex + 1)..<ordered.count {
                    let first = ordered[firstIndex]
                    let second = ordered[secondIndex]
                    let gap = abs(second.end.timeIntervalSince(first.end))

                    let severity: ConflictSeverity
                    let reason: String
                    if first.includesTime && second.includesTime && gap <= 7_200 {
                        severity = .critical
                        let gapMinutes = Int(round(gap / 60))
                        reason = gapMinutes == 0
                            ? "同一时刻两场定时日程冲突"
                            : "同一天两场定时日程仅相隔 \(gapMinutes) 分钟"
                    } else if first.projectID != second.projectID,
                              (first.deadlineKind == .statutory || first.includesTime),
                              (second.deadlineKind == .statutory || second.includesTime) {
                        severity = .warning
                        reason = (first.deadlineKind == .statutory && second.deadlineKind == .statutory)
                            ? "跨项目同日两项硬死线撞期"
                            : "跨项目同日重要日程与死线重叠"
                    } else {
                        continue
                    }

                    let firstID = min(first.id.uuidString, second.id.uuidString)
                    let secondID = max(first.id.uuidString, second.id.uuidString)
                    let hasExistingConflictLink = data.links.contains { link in
                        guard link.kind == .conflict else { return false }
                        return (link.sourceNodeID == first.id && link.targetNodeID == second.id)
                            || (link.sourceNodeID == second.id && link.targetNodeID == first.id)
                    }
                    conflicts.append(
                        ScheduleConflict(
                            id: "\(firstID)-\(secondID)",
                            nodeAID: first.id,
                            nodeBID: second.id,
                            severity: severity,
                            conflictDate: first.includesTime ? first.end : dayStart,
                            reason: reason,
                            hasExistingConflictLink: hasExistingConflictLink
                        )
                    )
                }
            }
        }

        return conflicts.sorted { lhs, rhs in
            if lhs.severity != rhs.severity { return lhs.severity < rhs.severity }
            if lhs.conflictDate != rhs.conflictDate { return lhs.conflictDate < rhs.conflictDate }
            return lhs.id < rhs.id
        }
    }

    // MARK: - 持久化与演示数据重置

    func save() {
        flushPendingSave()
        // 任何 save 路径都代表数据可能已改变；先自增再走种子/只读早退，保证内存态缓存也失效。
        dataRevision &+= 1
        syncRemindersAndBadge()
        guard !useSeedOnly else { return }
        guard !isWriteProtectedForSafety else { return }
        do {
            try saveQueue.sync { try store.save(data) }
            lastError = nil
        } catch {
            lastError = "保存失败：\(error.localizedDescription)"
            return
        }
        syncCalendarAfterSave()
    }

    /// 高频输入（Inspector 标题/备注、人员备注）用的防抖后台落盘：
    /// 内存状态立即生效，磁盘写入在 0.25s 后于串行 I/O 队列执行。
    func saveDebounced(delay: TimeInterval = 0.25) {
        dataRevision &+= 1
        syncRemindersAndBadge()
        guard !useSeedOnly, !isWriteProtectedForSafety else { return }

        hasPendingDebouncedSave = true
        debouncedSaveWorkItem?.cancel()
        saveGeneration &+= 1
        let generation = saveGeneration
        let snapshot = data
        let store = self.store

        let workItem = DispatchWorkItem { [weak self] in
            let errorMessage: String?
            do {
                try store.save(snapshot)
                errorMessage = nil
            } catch {
                errorMessage = "保存失败：\(error.localizedDescription)"
            }
            Task { @MainActor in
                guard let self else { return }
                if self.saveGeneration == generation {
                    self.hasPendingDebouncedSave = false
                    if let errorMessage { self.lastError = errorMessage }
                }
                self.syncRemindersAndBadge()
                self.syncCalendarAfterSave()
            }
        }
        debouncedSaveWorkItem = workItem
        saveQueue.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    /// 同步冲刷任何待写防抖快照；退出应用、撤销/导入/重置与显式 save 前调用。
    func flushPendingSave() {
        debouncedSaveWorkItem?.cancel()
        debouncedSaveWorkItem = nil
        saveGeneration &+= 1
        guard hasPendingDebouncedSave else { return }
        hasPendingDebouncedSave = false
        guard !useSeedOnly, !isWriteProtectedForSafety else {
            syncRemindersAndBadge()
            return
        }
        do {
            try saveQueue.sync { try store.save(data) }
            lastError = nil
        } catch {
            lastError = "保存失败：\(error.localizedDescription)"
            syncRemindersAndBadge()
            return
        }
        syncRemindersAndBadge()
        syncCalendarAfterSave()
    }

    // MARK: - 日历同步（EventKit 直写）

    /// 数据落盘成功后增量同步法定死线到系统日历（未授权时服务内部直接跳过，不打扰主流程）。
    private func syncCalendarAfterSave() {
        guard !useSeedOnly, !isWriteProtectedForSafety, !isApplyingCalendarIdentifiers else { return }
        calendarSync.reconcile(nodes: data.nodes, projects: data.projects) { [weak self] outcome in
            Task { @MainActor in
                guard let self else { return }
                self.applyCalendarIdentifiers(outcome.identifierChanges)
                self.calendarLastSyncError = outcome.error
                self.calendarLastSyncDate = outcome.syncDate
                self.calendarSyncedCount = outcome.syncedEventCount
            }
        }
    }

    /// 把同步服务回写的事件标识落进节点并直接落盘（不走 save()，避免递归同步）。
    private func applyCalendarIdentifiers(_ changes: [UUID: String?]) {
        guard !changes.isEmpty else { return }
        isApplyingCalendarIdentifiers = true
        defer { isApplyingCalendarIdentifiers = false }
        var touched = false
        for (nodeID, identifier) in changes {
            if let index = data.nodes.firstIndex(where: { $0.id == nodeID }),
               data.nodes[index].calendarEventIdentifier != identifier {
                data.nodes[index].calendarEventIdentifier = identifier
                touched = true
            }
        }
        guard touched else { return }
        dataRevision &+= 1
        try? saveQueue.sync { try store.save(data) }
    }

    /// 设置页入口：请求日历完全访问授权（系统弹窗由用户点）；获批后立即做一次对账同步。
    func requestCalendarAccess() {
        Task { @MainActor in
            _ = await calendarSync.requestFullAccess()
            calendarAuthState = calendarSync.authorization
            if calendarAuthState == .fullAccess {
                syncCalendarAfterSave()
            }
        }
    }

    /// 设置页入口：手动立即同步一次。
    func syncCalendarNow() {
        calendarAuthState = calendarSync.authorization
        syncCalendarAfterSave()
    }

    /// 设置页展示时刷新授权与同步状态。
    func refreshCalendarStatus() {
        calendarAuthState = calendarSync.authorization
        calendarLastSyncError = calendarSync.lastError
        calendarLastSyncDate = calendarSync.lastSyncDate
        calendarSyncedCount = calendarSync.syncedEventCount
    }

    func unlockSafetyWriteProtection() {
        isWriteProtectedForSafety = false
        safetyBannerMessage = nil
        didFallbackToSeed = false
    }

    func openBackupsFolder() {
        guard let url = store.backupDirectoryURL() else { return }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    func loadLegalSeed() {
        flushPendingSave()
        recordUndoSnapshot()
        unlockSafetyWriteProtection()
        data = AppData.seed()
        selectedNodeID = nil
        selectedProjectID = nil
        focusedProjectID = nil
        focusedCaseGroupID = nil
        resetCaseFilter()
        relationFocus = nil
        editingProjectID = nil
        pendingDeleteNodeID = nil
        didFallbackToSeed = false
        save()
    }

    func loadSeed() {
        loadLegalSeed()
    }

    /// 清空当前工作区回到全新空白欢迎页（保留所选行业模板，且支持 ⌘Z 撤销）。
    func resetToEmptyWorkspace() {
        flushPendingSave()
        recordUndoSnapshot()
        unlockSafetyWriteProtection()
        data = AppData.empty(template: data.workspaceTemplate)
        selectedNodeID = nil
        selectedProjectID = nil
        focusedProjectID = nil
        focusedCaseGroupID = nil
        resetCaseFilter()
        relationFocus = nil
        editingProjectID = nil
        pendingDeleteNodeID = nil
        didFallbackToSeed = false
        save()
    }

    // MARK: - 行业模板与流程蓝图

    func setWorkspaceTemplate(_ template: WorkspaceTemplate) {
        guard data.workspaceTemplate != template else { return }
        recordUndoSnapshot()
        data.workspaceTemplate = template
        save()
    }

    func applyWorkspaceTemplate(_ template: WorkspaceTemplate) {
        setWorkspaceTemplate(template)
    }

    @discardableResult
    func createProjectWithBlueprint(
        name: String,
        color: ProjectColor,
        customColorHex: String? = nil,
        caseNumber: String? = nil,
        clientName: String? = nil,
        partyRole: PartyRole? = nil,
        partySide: PartySide? = nil,
        parties: [PartyReference] = [],
        court: String? = nil,
        blueprintID: String? = nil
    ) -> Project {
        var partyInputs = parties.map {
            ProjectEditorPartyInput(
                existingPersonID: $0.personId,
                newPersonName: nil,
                role: $0.role,
                side: $0.side
            )
        }
        // 兼容旧调用：只给了当事人姓名时，现场建 Person 并生成引用（不与库内同名者合并）。
        if partyInputs.isEmpty, let clientName, !clientName.isEmpty {
            partyInputs = [
                ProjectEditorPartyInput(
                    existingPersonID: nil,
                    newPersonName: clientName,
                    role: partyRole,
                    side: partySide
                )
            ]
        }
        let input = ProjectEditorInput(
            name: name,
            color: color,
            customColorHex: customColorHex,
            caseNumber: caseNumber,
            court: court,
            parties: partyInputs,
            blueprintID: blueprintID,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false
        )
        guard let project = saveProjectFromEditor(existingProjectID: nil, input: input) else {
            preconditionFailure("createProjectWithBlueprint requires a non-empty name")
        }
        return project
    }

    /// 项目编辑器唯一保存入口：创建/编辑、内联人员、流程模板、卷宗绑定与最近用色
    /// 合并为一次撤销快照与一次落盘，避免多帧撤销和多次磁盘写入。
    @discardableResult
    func saveProjectFromEditor(existingProjectID: UUID?, input: ProjectEditorInput) -> Project? {
        let trimmedName = input.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return nil }

        let targetIndex: Int?
        if let existingProjectID {
            guard let index = data.projects.firstIndex(where: { $0.id == existingProjectID }) else {
                return nil
            }
            targetIndex = index
        } else {
            targetIndex = nil
        }

        recordUndoSnapshot()
        let references = resolveEditorParties(input.parties)
        let customHex = input.color == .custom ? normalizedEditorHex(input.customColorHex) : nil

        if let index = targetIndex {
            var project = data.projects[index]
            project.name = trimmedName
            project.color = input.color
            project.customColorHex = customHex
            project.caseNumber = normalizedEditorOptional(input.caseNumber)
            project.parties = references
            project.clientName = nil
            project.partyRole = nil
            project.partySide = nil
            project.court = normalizedEditorOptional(input.court)
            project.isArchived = input.isArchived
            project.folderPath = input.folderPath
            project.folderBookmarkData = input.folderBookmarkData
            if let ledgerFields = input.ledgerFields {
                project.applyLedgerFieldValues(ledgerFields)
            }
            data.projects[index] = project
            recordEditorCustomColor(customHex)
            save()
            return project
        }

        var project = Project(
            name: trimmedName,
            color: input.color,
            customColorHex: customHex,
            caseNumber: normalizedEditorOptional(input.caseNumber),
            parties: references,
            court: normalizedEditorOptional(input.court),
            isArchived: input.isArchived,
            folderPath: input.folderPath,
            folderBookmarkData: input.folderBookmarkData
        )
        if let ledgerFields = input.ledgerFields {
            project.applyLedgerFieldValues(ledgerFields)
        }
        data.projects.append(project)

        if let blueprintID = input.blueprintID,
           let blueprint = vocabulary.workflowBlueprints.first(where: { $0.id == blueprintID }) {
            let built = buildBlueprint(project: project, blueprint: blueprint)
            data.nodes.append(contentsOf: built.nodes)
            data.links.append(contentsOf: built.links)
        }

        recordEditorCustomColor(customHex)
        selectedProjectID = project.id
        save()
        return project
    }

    private func resolveEditorParties(_ inputs: [ProjectEditorPartyInput]) -> [PartyReference] {
        var references: [PartyReference] = []
        var seen = Set<UUID>()
        for input in inputs {
            if let personID = input.existingPersonID {
                guard data.persons.contains(where: { $0.id == personID }),
                      seen.insert(personID).inserted else { continue }
                references.append(PartyReference(personId: personID, role: input.role, side: input.side))
            } else if let rawName = input.newPersonName {
                let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                let person = Person(name: name, kind: Person.inferredKind(forName: name))
                data.persons.append(person)
                guard seen.insert(person.id).inserted else { continue }
                references.append(PartyReference(personId: person.id, role: input.role, side: input.side))
            }
        }
        return references
    }

    private func recordEditorCustomColor(_ hex: String?) {
        guard let hex else { return }
        let updated = RecentCustomColors.recording(hex, into: data.recentCustomColors)
        if updated != data.recentCustomColors {
            data.recentCustomColors = updated
        }
    }

    private func normalizedEditorOptional(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func normalizedEditorHex(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func loadDemoDataForCurrentTemplate() {
        flushPendingSave()
        recordUndoSnapshot()
        unlockSafetyWriteProtection()
        let template = data.workspaceTemplate
        if template == .legal {
            data = AppData.seed()
        } else {
            let project = Project(
                name: "\(template.title)示范项目",
                color: template == .engineering ? .teal : (template == .consulting ? .orange : .blue),
                caseNumber: template == .engineering ? "R26.12" : "DEMO-2026-001",
                clientName: template == .consulting ? "示范甲方单位" : "示范业务方",
                court: template == .consulting ? "示范监理单位" : "示范协作团队",
                isArchived: false
            )
            var nodes: [Node] = []
            var links: [NodeLink] = []
            if let blueprint = template.vocabulary.workflowBlueprints.first {
                let built = buildBlueprint(project: project, blueprint: blueprint)
                nodes = built.nodes
                links = built.links
            }
            data = AppData(
                schemaVersion: AppData.currentSchemaVersion,
                projects: [project],
                nodes: nodes,
                links: links,
                triggeredAlerts: [],
                workspaceTemplate: template
            )
        }
        selectedNodeID = nil
        selectedProjectID = nil
        focusedProjectID = nil
        focusedCaseGroupID = nil
        resetCaseFilter()
        relationFocus = nil
        editingProjectID = nil
        pendingDeleteNodeID = nil
        didFallbackToSeed = false
        save()
    }

    func importBackup(_ imported: AppData) {
        flushPendingSave()
        recordUndoSnapshot()
        unlockSafetyWriteProtection()
        data = imported
        selectedNodeID = nil
        selectedProjectID = nil
        focusedProjectID = nil
        focusedCaseGroupID = nil
        resetCaseFilter()
        relationFocus = nil
        editingProjectID = nil
        pendingDeleteNodeID = nil
        didFallbackToSeed = false
        save()
    }

    // MARK: - 案件台账 (.xlsx)

    func beginLedgerImportFromPanel() {
        guard let picked = ExportService.pickExcelForImport() else { return }
        pendingLedgerImport = PendingLedgerImport(
            fileName: picked.url.lastPathComponent,
            data: picked.data
        )
    }

    @discardableResult
    func exportCaseLedgerToPanel(projects: [Project]? = nil) -> URL? {
        let xlsx = CaseLedgerCodec.exportXLSX(data: data, projects: projects)
        return ExportService.exportCaseLedgerXLSX(xlsx)
    }

    nonisolated static let builtInDemoProjectNames = AppData.builtInDemoProjectNames

    var hasBuiltInDemoProjects: Bool {
        data.projects.contains { Self.builtInDemoProjectNames.contains($0.name) }
    }

    /// 纯函数：移除内置示范案件及其专属节点、连线、提醒、人员与人员关系。
    nonisolated static func dataByRemovingBuiltInDemoProjects(_ data: AppData) -> AppData {
        AppData.dataByRemovingBuiltInDemoProjects(data)
    }

    @discardableResult
    func applyCaseLedgerImport(_ plan: CaseLedgerImportPlan) -> CaseLedgerImportResult {
        let zero = CaseLedgerImportResult(
            createdProjects: 0,
            updatedProjects: 0,
            createdNodes: 0,
            createdPersons: 0
        )
        guard !plan.rows.isEmpty else { return zero }

        flushPendingSave()
        let calendar = Calendar.current
        var next = data
        var didMutate = false
        if plan.options.replaceDemoData {
            let cleaned = Self.dataByRemovingBuiltInDemoProjects(next)
            if cleaned.projects.count != next.projects.count
                || cleaned.nodes.count != next.nodes.count
                || cleaned.persons.count != next.persons.count {
                next = cleaned
                didMutate = true
            }
        }
        let wasEmpty = next.projects.isEmpty
        if wasEmpty {
            next.workspaceTemplate = .legal
            didMutate = true
        }

        var createdProjects = 0
        var updatedProjects = 0
        var createdNodes = 0
        var createdPersons = 0

        let existingNameCounts = Dictionary(
            grouping: next.projects,
            by: { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }
        ).mapValues(\.count)

        var personIDs: [String: UUID] = [:]
        for person in next.persons {
            let key = ledgerNormalizedName(person.name)
            if !key.isEmpty, personIDs[key] == nil {
                personIDs[key] = person.id
            }
        }

        var localArchives: [String: UUID] = [:]
        var localCaseNumbers: [String: UUID] = [:]
        var localNamesAndDates: [String: UUID] = [:]
        for project in next.projects {
            if let archive = project.ledgerArchiveNumber {
                localArchives[archive] = project.id
            }
            if let caseNumber = project.caseNumber?
                .trimmingCharacters(in: .whitespacesAndNewlines), !caseNumber.isEmpty {
                localCaseNumbers[caseNumber] = project.id
            }
            localNamesAndDates[ledgerNameDateKey(project.name, project.ledgerRegistrationDate)] = project.id
        }

        var nodeKeys: [UUID: Set<String>] = [:]
        for node in next.nodes {
            nodeKeys[node.projectID, default: []].insert(ledgerNodeKey(node, calendar: calendar))
        }

        func ensurePersonID(for party: ParsedLedgerParty) -> UUID? {
            let key = ledgerNormalizedName(party.name)
            guard !key.isEmpty else { return nil }
            if let existing = personIDs[key] { return existing }
            let person = Person(
                name: party.name,
                kind: party.kind == .natural ? .natural : .legalEntity
            )
            next.persons.append(person)
            personIDs[key] = person.id
            createdPersons += 1
            didMutate = true
            return person.id
        }

        func references(for row: CaseLedgerParsedRow) -> [PartyReference] {
            var references: [PartyReference] = []
            var seen: Set<UUID> = []
            for party in row.parties {
                guard let personID = ensurePersonID(for: party),
                      seen.insert(personID).inserted else { continue }
                references.append(PartyReference(personId: personID, role: party.role, side: party.side))
            }
            return references
        }

        func appendNodes(
            from row: CaseLedgerParsedRow,
            projectID: UUID,
            isNewProject: Bool
        ) {
            for parsed in row.nodes {
                let node = Node(
                    title: parsed.title,
                    projectID: projectID,
                    kind: parsed.kind,
                    status: parsed.status,
                    start: parsed.start,
                    end: parsed.end,
                    includesTime: parsed.includesTime,
                    deadlineKind: parsed.deadlineKind
                )
                let key = ledgerNodeKey(node, calendar: calendar)
                guard nodeKeys[projectID, default: []].insert(key).inserted else { continue }
                next.nodes.append(node)
                createdNodes += 1
                didMutate = true
            }

            guard isNewProject, row.nodes.isEmpty, plan.options.createInitialNodeWhenEmpty else {
                return
            }
            let title = ledgerFirstLine(row.caseStage) ?? "案件登记"
            let date = row.registrationDate.flatMap { XlsxReader.parseDateYMD($0) }
                ?? plan.options.referenceDate
            let day = calendar.startOfDay(for: date)
            let isHistorical = day < calendar.startOfDay(for: plan.options.referenceDate)
            let synthetic = Node(
                title: title,
                projectID: projectID,
                kind: .task,
                status: (row.isArchived || isHistorical) ? .done : .inProgress,
                start: day,
                end: day,
                includesTime: false,
                scopeSummary: CaseLedgerCodec.syntheticNodeMarker
            )
            let key = ledgerNodeKey(synthetic, calendar: calendar)
            guard nodeKeys[projectID, default: []].insert(key).inserted else { return }
            next.nodes.append(synthetic)
            createdNodes += 1
            didMutate = true
        }

        func ledgerValues(for row: CaseLedgerParsedRow) -> [String: String] {
            [
                Project.ledgerKeyRegistrationUnit: row.registrationUnit ?? "",
                Project.ledgerKeyProjectContact: row.projectContact ?? "",
                Project.ledgerKeyRegistrationDate: row.registrationDate ?? "",
                Project.ledgerKeyArchiveNumber: row.archiveNumber ?? "",
                Project.ledgerKeyClosedDate: row.closedDate ?? "",
                Project.ledgerKeyCaseStage: row.caseStage ?? "",
                Project.ledgerKeyCauseOfAction: row.causeOfAction ?? "",
                Project.ledgerKeyCaseSummary: row.caseSummary ?? "",
                Project.ledgerKeyLawyerContact: row.lawyerContact ?? "",
                Project.ledgerKeySheetName: row.sheetName,
                Project.ledgerKeyExtraNote: row.extraNote ?? "",
            ]
        }

        func localMatch(_ row: CaseLedgerParsedRow) -> UUID? {
            if let archive = row.archiveNumber, let id = localArchives[archive] {
                return id
            }
            if let caseNumber = row.caseNumber, let id = localCaseNumbers[caseNumber] {
                return id
            }
            if row.archiveNumber == nil, row.caseNumber == nil {
                return localNamesAndDates[ledgerNameDateKey(row.caseName, row.registrationDate)]
            }
            return nil
        }

        for (rowIndex, row) in plan.rows.enumerated() {
            let matchedID: UUID? = plan.options.mode == .mergeByKey
                ? (row.matchedExistingProjectID ?? localMatch(row))
                : nil
            let projectReferences = references(for: row)
            let values = ledgerValues(for: row)

            if let matchedID,
               let index = next.projects.firstIndex(where: { $0.id == matchedID }) {
                var project = next.projects[index]
                let original = project
                if let court = row.court, !court.isEmpty {
                    project.court = court
                }
                if let caseNumber = row.caseNumber, !caseNumber.isEmpty {
                    project.caseNumber = caseNumber
                }
                project.isArchived = row.isArchived
                if !projectReferences.isEmpty {
                    project.parties = projectReferences
                }
                let currentName = project.name.trimmingCharacters(in: .whitespacesAndNewlines)
                if currentName.isEmpty || (existingNameCounts[currentName] ?? 0) > 1 {
                    project.name = row.caseName
                }
                project.applyLedgerFieldValues(values)
                if project != original {
                    didMutate = true
                }
                next.projects[index] = project
                updatedProjects += 1
                appendNodes(from: row, projectID: matchedID, isNewProject: false)

                if let archive = row.archiveNumber { localArchives[archive] = matchedID }
                if let caseNumber = row.caseNumber { localCaseNumbers[caseNumber] = matchedID }
                localNamesAndDates[ledgerNameDateKey(project.name, row.registrationDate)] = matchedID
            } else {
                var project = Project(
                    name: row.caseName,
                    color: ProjectColor.presets[rowIndex % ProjectColor.presets.count],
                    caseNumber: row.caseNumber,
                    parties: projectReferences,
                    court: row.court,
                    isArchived: row.isArchived
                )
                project.applyLedgerFieldValues(values)
                next.projects.append(project)
                createdProjects += 1
                didMutate = true
                appendNodes(from: row, projectID: project.id, isNewProject: true)

                if let archive = row.archiveNumber { localArchives[archive] = project.id }
                if let caseNumber = row.caseNumber { localCaseNumbers[caseNumber] = project.id }
                localNamesAndDates[ledgerNameDateKey(project.name, row.registrationDate)] = project.id
            }
        }

        let result = CaseLedgerImportResult(
            createdProjects: createdProjects,
            updatedProjects: updatedProjects,
            createdNodes: createdNodes,
            createdPersons: createdPersons
        )
        guard didMutate else { return result }

        recordUndoSnapshot()
        data = next
        if wasEmpty || plan.options.replaceDemoData {
            resetCaseFilter()
        }
        if wasEmpty {
            focusedProjectID = nil
            focusedCaseGroupID = nil
            selectedNodeID = nil
            selectedProjectID = nil
        }
        save()
        return result
    }

    private func ledgerNormalizedName(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func ledgerNameDateKey(_ name: String, _ date: String?) -> String {
        "\(ledgerNormalizedName(name))|\(date?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")"
    }

    private func ledgerNodeKey(_ node: Node, calendar: Calendar) -> String {
        let title = node.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let day = calendar.startOfDay(for: node.start)
        return "\(title)|\(Int(day.timeIntervalSince1970))|\(node.includesTime)"
    }

    private func ledgerFirstLine(_ raw: String?) -> String? {
        guard let raw else { return nil }
        return raw
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    private func buildBlueprint(
        project: Project,
        blueprint: WorkflowBlueprint
    ) -> (nodes: [Node], links: [NodeLink]) {
        let calendar = Calendar.current
        let base = calendar.startOfDay(for: Date())
        var idsByKey: [String: UUID] = [:]

        let nodes: [Node] = blueprint.nodes.map { blueprintNode in
            let day = calendar.date(
                byAdding: .day,
                value: blueprintNode.startOffsetDays,
                to: base
            ) ?? base
            let start = calendar.date(
                bySettingHour: blueprintNode.startHour,
                minute: blueprintNode.startMinute,
                second: 0,
                of: day
            ) ?? day
            let end = blueprintNode.durationDays > 0
                ? (calendar.date(byAdding: .day, value: blueprintNode.durationDays, to: start) ?? start)
                : start
            let node = Node(
                title: blueprintNode.title,
                projectID: project.id,
                kind: blueprintNode.kind,
                status: blueprintNode.status,
                start: start,
                end: end,
                includesTime: blueprintNode.includesTime,
                deadlineKind: blueprintNode.deadlineKind,
                parentID: blueprintNode.parentKey.flatMap { idsByKey[$0] },
                scopeSummary: blueprintNode.scopeSummary,
                reminders: blueprintNode.reminders.map {
                    ReminderRule(
                        schedule: $0.schedule,
                        urgency: $0.urgency,
                        message: $0.message
                    )
                }
            )
            idsByKey[blueprintNode.key] = node.id
            return node
        }

        let links: [NodeLink] = blueprint.links.compactMap { blueprintLink in
            guard let sourceID = idsByKey[blueprintLink.sourceKey],
                  let targetID = idsByKey[blueprintLink.targetKey] else { return nil }
            return NodeLink(
                sourceNodeID: sourceID,
                targetNodeID: targetID,
                kind: blueprintLink.kind,
                note: blueprintLink.note,
                notifyOnSourceDone: blueprintLink.notifyOnSourceDone
            )
        }
        return (nodes, links)
    }

    // MARK: - 节点变更

    func updateNode(_ node: Node, debounced: Bool = false) {
        guard let index = data.nodes.firstIndex(where: { $0.id == node.id }) else { return }
        recordUndoSnapshot(coalescingKey: "node-\(node.id.uuidString)")
        let oldNode = data.nodes[index]
        var fixed = node
        if fixed.end < fixed.start { fixed.end = fixed.start }
        if reminderScheduler.autoStatutorySafetyNet,
           oldNode.deadlineKind != .statutory,
           fixed.deadlineKind == .statutory,
           fixed.reminders.isEmpty {
            fixed.reminders = ReminderRule.statutorySafetyLadder()
        }
        data.nodes[index] = fixed

        // 跨案/下游完成联动触发：状态从非 .done 切换为 .done 时，按 notifyOnSourceDone 生成 TriggeredAlert（幂等防重）。
        if oldNode.status != .done && fixed.status == .done {
            triggerCompletionAlerts(for: fixed)
        }

        if debounced {
            saveDebounced()
        } else {
            save()
        }
    }

    func setStatus(_ nodeID: UUID, _ status: NodeStatus) {
        guard var node = node(with: nodeID) else { return }
        node.status = status
        updateNode(node)
    }

    /// 甘特拖拽改期的原子入口：里程碑归并为单日，无变化不落撤销帧。
    func rescheduleNode(_ id: UUID, start: Date, end: Date) {
        guard let index = data.nodes.firstIndex(where: { $0.id == id }) else { return }
        let existing = data.nodes[index]
        let normalizedEnd = existing.isMilestone ? start : max(start, end)
        guard existing.start != start || existing.end != normalizedEnd else { return }
        recordUndoSnapshot()
        data.nodes[index].start = start
        data.nodes[index].end = normalizedEnd
        save()
    }

    /// 批量改状态：至多一帧撤销、一次落盘；完成态仍按同一条 `notifyOnSourceDone` 逻辑触发联动告警。
    func batchSetStatus(_ ids: Set<UUID>, status: NodeStatus) {
        let indices = data.nodes.indices.filter {
            ids.contains(data.nodes[$0].id) && data.nodes[$0].status != status
        }
        guard !indices.isEmpty else { return }
        recordUndoSnapshot()
        for index in indices {
            data.nodes[index].status = status
        }
        if status == .done {
            for index in indices {
                triggerCompletionAlerts(for: data.nodes[index])
            }
        }
        save()
    }

    /// 批量顺延：保留时分，里程碑保持单日；零天或无可改节点直接返回。
    func batchShiftDates(_ ids: Set<UUID>, deltaDays: Int, calendar: Calendar = .current) {
        guard deltaDays != 0 else { return }
        let indices = data.nodes.indices.filter { ids.contains(data.nodes[$0].id) }
        guard !indices.isEmpty else { return }
        recordUndoSnapshot()
        for index in indices {
            let shifted = NodeScheduleMath.shiftedDates(
                for: data.nodes[index],
                mode: .move,
                deltaDays: deltaDays,
                calendar: calendar
            )
            data.nodes[index].start = shifted.start
            data.nodes[index].end = shifted.end
        }
        save()
    }

    /// 批量删除：与 `deleteNode` 保持同一级联语义（不删磁盘原件），一帧撤销可整体恢复。
    func batchDeleteNodes(_ ids: Set<UUID>) {
        let existingIDs = Set(data.nodes.map(\.id))
        let targetIDs = ids.intersection(existingIDs)
        guard !targetIDs.isEmpty else { return }
        recordUndoSnapshot()
        data.nodes.removeAll { targetIDs.contains($0.id) }
        for index in data.nodes.indices {
            if let parentID = data.nodes[index].parentID, targetIDs.contains(parentID) {
                data.nodes[index].parentID = nil
            }
        }
        data.links.removeAll {
            targetIDs.contains($0.sourceNodeID) || targetIDs.contains($0.targetNodeID)
        }
        data.triggeredAlerts.removeAll {
            targetIDs.contains($0.sourceNodeID) || targetIDs.contains($0.targetNodeID)
        }
        if let selectedNodeID, targetIDs.contains(selectedNodeID) {
            self.selectedNodeID = nil
        }
        if case .node(let focusedNodeID) = relationFocus, targetIDs.contains(focusedNodeID) {
            relationFocus = nil
        }
        save()
    }

    /// 一个节点刚变为 `.done` 时的跨案/下游联动告警（幂等防重，批处理与单条编辑共用）。
    private func triggerCompletionAlerts(for completedNode: Node) {
        let triggerLinks = data.links.filter {
            $0.sourceNodeID == completedNode.id && $0.notifyOnSourceDone
        }
        for link in triggerLinks {
            guard let target = self.node(with: link.targetNodeID),
                  !target.status.isTerminal else { continue }
            let alreadyExists = data.triggeredAlerts.contains {
                $0.linkID == link.id && !$0.isResolved
            }
            guard !alreadyExists else { continue }

            let sourcePrefix = project(with: completedNode.projectID).map { "\($0.name) · " } ?? ""
            let notePart = link.note.isEmpty ? "" : "（\(link.note)）"
            let message = "「\(sourcePrefix)\(completedNode.title)」已完成，请推进「\(target.title)」\(notePart)"
            data.triggeredAlerts.append(
                TriggeredAlert(
                    linkID: link.id,
                    sourceNodeID: completedNode.id,
                    targetNodeID: target.id,
                    message: message,
                    createdAt: Date(),
                    isResolved: false
                )
            )
        }
    }

    /// 新建节点。若当前有选中节点，默认将其设为新节点的先决依赖（写入 data.links）。
    @discardableResult
    func addNode(title: String = "新节点", projectID: UUID? = nil) -> Node {
        recordUndoSnapshot()
        let pid = projectID
            ?? focusedProjectID
            ?? selectedProjectID
            ?? activeProjects.first?.id
            ?? data.projects.first?.id
            ?? AppData.huashengProjectID
        let today = Calendar.current.startOfDay(for: Date())
        let node = Node(
            title: title,
            projectID: pid,
            kind: .task,
            status: .notStarted,
            start: today,
            end: today
        )
        data.nodes.append(node)
        if let selected = selectedNodeID, self.node(with: selected) != nil {
            data.links.append(
                NodeLink(
                    sourceNodeID: selected,
                    targetNodeID: node.id,
                    kind: .dependency,
                    note: "",
                    notifyOnSourceDone: false
                )
            )
        }
        selectedNodeID = node.id
        save()
        return node
    }

    func deleteNode(_ nodeID: UUID) {
        recordUndoSnapshot()
        data.nodes.removeAll { $0.id == nodeID }
        for i in data.nodes.indices where data.nodes[i].parentID == nodeID {
            data.nodes[i].parentID = nil
        }
        data.links.removeAll { $0.sourceNodeID == nodeID || $0.targetNodeID == nodeID }
        data.triggeredAlerts.removeAll { $0.sourceNodeID == nodeID || $0.targetNodeID == nodeID }
        if selectedNodeID == nodeID { selectedNodeID = nil }
        if case .node(let focusedNodeID) = relationFocus, focusedNodeID == nodeID {
            relationFocus = nil
        }
        save()
    }

    // MARK: - 文档与卷宗

    /// 为节点添加原地引用文档。默认不移动原件；开启 moveIntoCaseFolder 且案件已绑定卷宗时移入
    /// `<卷宗>/<节点标题>/`，再为移动后的文件创建 Bookmark。按解析后的真实路径去重。
    func addAttachments(
        to nodeID: UUID,
        urls: [URL],
        category: DocumentCategory = .other,
        moveIntoCaseFolder: Bool = false
    ) {
        guard !urls.isEmpty else { return }
        guard let nodeIndex = data.nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        let project = project(with: data.nodes[nodeIndex].projectID)
        let boundFolder = moveIntoCaseFolder
            ? DocumentStoreService.resolveFolder(
                path: project?.folderPath,
                bookmarkData: project?.folderBookmarkData
            )
            : nil

        var seenPaths = Set(data.nodes[nodeIndex].attachments.map { canonicalDocumentPath(for: $0) })
        var didChange = false
        var didRecordUndo = false

        for sourceURL in urls {
            var finalURL = sourceURL
            if let boundFolder {
                if let moved = try? DocumentStoreService.copyOrMoveIntoCaseFolder(
                    sourceURL: sourceURL,
                    caseFolderURL: boundFolder,
                    nodeTitle: data.nodes[nodeIndex].title,
                    move: true
                ) {
                    finalURL = moved
                }
            }

            let attachment = DocumentStoreService.makeAttachment(from: finalURL, category: category)
            let path = canonicalDocumentPath(for: attachment)
            guard seenPaths.insert(path).inserted else { continue }
            if !didRecordUndo {
                recordUndoSnapshot()
                didRecordUndo = true
            }
            data.nodes[nodeIndex].attachments.append(attachment)
            didChange = true
        }

        if didChange { save() }
    }

    func updateAttachment(nodeID: UUID, attachment: DocumentAttachment) {
        guard let nodeIndex = data.nodes.firstIndex(where: { $0.id == nodeID }),
              let attachmentIndex = data.nodes[nodeIndex].attachments.firstIndex(where: { $0.id == attachment.id })
        else { return }
        recordUndoSnapshot(coalescingKey: "attachment-\(attachment.id.uuidString)")
        data.nodes[nodeIndex].attachments[attachmentIndex] = attachment
        save()
    }

    func deleteAttachment(nodeID: UUID, attachmentID: UUID) {
        guard let nodeIndex = data.nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        guard data.nodes[nodeIndex].attachments.contains(where: { $0.id == attachmentID }) else { return }
        recordUndoSnapshot()
        data.nodes[nodeIndex].attachments.removeAll { $0.id == attachmentID }
        save()
    }

    // MARK: 文档外链（WPS 金山文档等云文档，链接式接入）

    /// 添加文档外链：名称为空或 URL 非法（非 http/https、无主机名）直接拒绝，不落盘。
    @discardableResult
    func addDocumentLink(nodeID: UUID, name: String, note: String? = nil, urlString: String) -> Bool {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, DocumentLink.isValid(trimmedURL) else { return false }
        guard let nodeIndex = data.nodes.firstIndex(where: { $0.id == nodeID }) else { return false }
        recordUndoSnapshot()
        data.nodes[nodeIndex].documentLinks.append(
            DocumentLink(
                name: trimmedName,
                note: normalizedEditorOptional(note),
                urlString: trimmedURL
            )
        )
        save()
        return true
    }

    @discardableResult
    func updateDocumentLink(nodeID: UUID, link: DocumentLink) -> Bool {
        let trimmedName = link.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = link.urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, DocumentLink.isValid(trimmedURL) else { return false }
        guard let nodeIndex = data.nodes.firstIndex(where: { $0.id == nodeID }),
              let linkIndex = data.nodes[nodeIndex].documentLinks.firstIndex(where: { $0.id == link.id })
        else { return false }
        recordUndoSnapshot(coalescingKey: "doclink-\(link.id.uuidString)")
        var updated = link
        updated.name = trimmedName
        updated.note = normalizedEditorOptional(updated.note)
        updated.urlString = trimmedURL
        data.nodes[nodeIndex].documentLinks[linkIndex] = updated
        save()
        return true
    }

    func deleteDocumentLink(nodeID: UUID, linkID: UUID) {
        guard let nodeIndex = data.nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        guard data.nodes[nodeIndex].documentLinks.contains(where: { $0.id == linkID }) else { return }
        recordUndoSnapshot()
        data.nodes[nodeIndex].documentLinks.removeAll { $0.id == linkID }
        save()
    }

    func relocateAttachment(nodeID: UUID, attachmentID: UUID, newURL: URL) {
        guard let nodeIndex = data.nodes.firstIndex(where: { $0.id == nodeID }),
              let attachmentIndex = data.nodes[nodeIndex].attachments.firstIndex(where: { $0.id == attachmentID })
        else { return }
        recordUndoSnapshot()
        let old = data.nodes[nodeIndex].attachments[attachmentIndex]
        var replacement = DocumentStoreService.makeAttachment(
            from: newURL,
            category: old.category,
            note: old.note
        )
        replacement.id = old.id
        replacement.displayName = old.displayName
        replacement.addedAt = old.addedAt
        data.nodes[nodeIndex].attachments[attachmentIndex] = replacement
        save()
    }

    /// 解析文档；若 Bookmark 过期则自动持久化刷新后的书签与最新路径。
    @discardableResult
    func refreshStaleBookmarkIfNeeded(nodeID: UUID, attachmentID: UUID) -> URL? {
        guard let nodeIndex = data.nodes.firstIndex(where: { $0.id == nodeID }),
              let attachmentIndex = data.nodes[nodeIndex].attachments.firstIndex(where: { $0.id == attachmentID })
        else { return nil }

        let attachment = data.nodes[nodeIndex].attachments[attachmentIndex]
        switch DocumentStoreService.resolve(attachment) {
        case .available(let url):
            return url
        case .stale(let url, let refreshedBookmark):
            recordUndoSnapshot()
            data.nodes[nodeIndex].attachments[attachmentIndex].lastKnownPath = url.path
            if let refreshedBookmark {
                data.nodes[nodeIndex].attachments[attachmentIndex].bookmarkData = refreshedBookmark
            }
            save()
            return url
        case .missing:
            return nil
        }
    }

    // MARK: - 案件/项目变更

    @discardableResult
    func addProject(
        name: String,
        color: ProjectColor,
        customColorHex: String? = nil,
        caseNumber: String? = nil,
        clientName: String? = nil,
        court: String? = nil
    ) -> Project {
        recordUndoSnapshot()
        let project = Project(
            id: UUID(),
            name: name,
            color: color,
            customColorHex: customColorHex,
            caseNumber: caseNumber,
            clientName: clientName,
            court: court,
            isArchived: false
        )
        data.projects.append(project)
        selectedProjectID = project.id
        save()
        return project
    }

    func updateProject(_ project: Project) {
        guard let index = data.projects.firstIndex(where: { $0.id == project.id }) else { return }
        recordUndoSnapshot(coalescingKey: "project-\(project.id.uuidString)")
        data.projects[index] = project
        save()
    }

    // MARK: - 人员库（Person / 当事人引用 / 人员关系）

    /// 人员 id → 姓名，供各视图把当事人引用解析为文本。
    var personNameMap: [UUID: String] {
        Dictionary(uniqueKeysWithValues: data.persons.map { ($0.id, $0.name) })
    }

    func person(id: UUID) -> Person? {
        ensureIndexCache()
        return personByIDCache[id]
    }

    /// 某人参与的全部案件（项目 + 该案的引用），按项目顺序。
    func participations(forPerson id: UUID) -> [(project: Project, reference: PartyReference)] {
        data.projects.compactMap { project in
            guard let reference = project.parties.first(where: { $0.personId == id }) else { return nil }
            return (project, reference)
        }
    }

    func referenceCount(forPerson id: UUID) -> Int {
        ensureIndexCache()
        return referenceCountByPersonIDCache[id] ?? 0
    }

    func caseCount(forPerson id: UUID) -> Int {
        referenceCount(forPerson: id)
    }

    // MARK: - 利害冲突（纯派生 + O(1) 缓存读取）

    /// 全部利害冲突（默认纳入历史归档案；缓存按 dataRevision + includeArchived 失效）。
    func interestConflicts(includeArchived: Bool = true) -> [InterestConflict] {
        ensureConflictCache(includeArchived: includeArchived)
        return conflictCacheAll
    }

    /// 涉及某人的冲突（直接冲突与关联方冲突的双向两端都计入）。
    func interestConflicts(involvingPerson personID: UUID, includeArchived: Bool = true) -> [InterestConflict] {
        ensureConflictCache(includeArchived: includeArchived)
        return conflictCacheByPersonID[personID] ?? []
    }

    /// 保存前的草稿实时预检（不落盘、不影响撤销栈）。
    func interestConflictsForDraft(
        projectID: UUID?,
        draftParties: [PartyReference],
        draftName: String? = nil
    ) -> [InterestConflict] {
        InterestConflictEngine.detectForDraft(
            projectID: projectID,
            draftParties: draftParties,
            draftName: draftName,
            in: data
        )
    }

    private func ensureConflictCache(includeArchived: Bool) {
        guard conflictCacheRevision != dataRevision
            || conflictCacheIncludeArchived != includeArchived else { return }

        let conflicts = InterestConflictEngine.detect(in: data, includeArchived: includeArchived)
        var byPerson: [UUID: [InterestConflict]] = [:]
        for conflict in conflicts {
            byPerson[conflict.ourPersonID, default: []].append(conflict)
            if conflict.opposingPersonID != conflict.ourPersonID {
                byPerson[conflict.opposingPersonID, default: []].append(conflict)
            }
        }
        conflictCacheAll = conflicts
        conflictCacheByPersonID = byPerson
        conflictCacheIncludeArchived = includeArchived
        conflictCacheRevision = dataRevision
    }

    /// 视图统一入口：项目的当事人展示文本（人员库解析）。
    func partyDisplayText(for project: Project) -> String? {
        project.partyDisplayText(personNames: personNameMap)
    }

    @discardableResult
    func addPerson(name: String, kind: PersonKind = .natural, phone: String? = nil, note: String? = nil) -> Person {
        recordUndoSnapshot()
        let person = Person(name: name, kind: kind, phone: phone, note: note)
        data.persons.append(person)
        save()
        return person
    }

    func updatePerson(_ person: Person) {
        guard let index = data.persons.firstIndex(where: { $0.id == person.id }) else { return }
        recordUndoSnapshot(coalescingKey: "person-\(person.id.uuidString)")
        data.persons[index] = person
        save()
    }

    /// 删除人员：连同其在各项目的当事人引用、以及涉及他的人员关系一并移除。
    /// 调用方（UI）须先向用户列出受影响案件并取得确认。
    func deletePerson(id: UUID) {
        recordUndoSnapshot()
        data.persons.removeAll { $0.id == id }
        for index in data.projects.indices {
            data.projects[index].parties.removeAll { $0.personId == id }
        }
        data.personRelations.removeAll { $0.fromId == id || $0.toId == id }
        if selectedPersonID == id { selectedPersonID = nil }
        if case .some(.person(let focusedID)) = relationFocus, focusedID == id {
            relationFocus = nil
        }
        save()
    }

    /// 整体替换某项目的当事人引用列表（编辑器保存路径）。
    func setParties(projectId: UUID, parties: [PartyReference]) {
        guard let index = data.projects.firstIndex(where: { $0.id == projectId }) else { return }
        recordUndoSnapshot(coalescingKey: "parties-\(projectId.uuidString)")
        data.projects[index].parties = parties
        save()
    }

    /// 涉及某人的全部关系（出入两个方向）。
    func relations(forPerson id: UUID) -> [PersonRelation] {
        data.personRelations.filter { $0.fromId == id || $0.toId == id }
    }

    @discardableResult
    func addRelation(fromId: UUID, toId: UUID, type: PersonRelationType, note: String? = nil) -> PersonRelation? {
        guard fromId != toId else { return nil }
        guard !data.personRelations.contains(where: {
            $0.fromId == fromId && $0.toId == toId && $0.type == type
        }) else { return nil }
        recordUndoSnapshot()
        let relation = PersonRelation(fromId: fromId, toId: toId, type: type, note: note)
        data.personRelations.append(relation)
        save()
        return relation
    }

    func deleteRelation(id: UUID) {
        recordUndoSnapshot()
        data.personRelations.removeAll { $0.id == id }
        save()
    }

    /// 记录最近使用的自定义标识颜色（取色区「最近用过」的数据源）；无变化时不落盘。
    func recordRecentCustomColor(_ hex: String) {
        let updated = RecentCustomColors.recording(hex, into: data.recentCustomColors)
        guard updated != data.recentCustomColors else { return }
        data.recentCustomColors = updated
        save()
    }

    func setProjectFolder(projectID: UUID, folderURL: URL?) {
        guard let index = data.projects.firstIndex(where: { $0.id == projectID }) else { return }
        recordUndoSnapshot()
        if let folderURL {
            let bookmark = DocumentStoreService.makeFolderBookmark(for: folderURL)
            data.projects[index].folderPath = bookmark.path
            data.projects[index].folderBookmarkData = bookmark.bookmarkData
        } else {
            data.projects[index].folderPath = nil
            data.projects[index].folderBookmarkData = nil
        }
        save()
    }

    func toggleArchiveProject(_ projectID: UUID) {
        guard let index = data.projects.firstIndex(where: { $0.id == projectID }) else { return }
        recordUndoSnapshot()
        data.projects[index].isArchived.toggle()
        if data.projects[index].isArchived {
            caseFilter.selectedProjectIDs.remove(projectID)
        }
        save()
    }

    func deleteProject(_ projectID: UUID) {
        recordUndoSnapshot()
        let removedNodeIDs = Set(data.nodes.filter { $0.projectID == projectID }.map(\.id))
        data.nodes.removeAll { $0.projectID == projectID }
        for i in data.nodes.indices {
            if let parentID = data.nodes[i].parentID, removedNodeIDs.contains(parentID) {
                data.nodes[i].parentID = nil
            }
        }
        data.links.removeAll {
            removedNodeIDs.contains($0.sourceNodeID) || removedNodeIDs.contains($0.targetNodeID)
        }
        let remainingLinkIDs = Set(data.links.map(\.id))
        data.triggeredAlerts.removeAll {
            removedNodeIDs.contains($0.sourceNodeID)
                || removedNodeIDs.contains($0.targetNodeID)
                || !remainingLinkIDs.contains($0.linkID)
        }
        data.projects.removeAll { $0.id == projectID }
        caseFilter.selectedProjectIDs.remove(projectID)
        if selectedProjectID == projectID { selectedProjectID = nil }
        if focusedProjectID == projectID { focusedProjectID = nil }
        if let selectedNodeID, removedNodeIDs.contains(selectedNodeID) {
            self.selectedNodeID = nil
        }
        switch relationFocus {
        case .some(.node(let nodeID)) where removedNodeIDs.contains(nodeID):
            relationFocus = nil
        case .some(.project(let focusedProjectID)) where focusedProjectID == projectID:
            relationFocus = nil
        default:
            break
        }
        if editingProjectID == projectID { editingProjectID = nil }
        save()
    }

    // MARK: - 关联连线与联动提醒变更

    @discardableResult
    func addLink(
        sourceID: UUID,
        targetID: UUID,
        kind: LinkKind,
        note: String = "",
        notifyOnSourceDone: Bool = false
    ) -> NodeLink? {
        guard canLink(from: sourceID, to: targetID, kind: kind) else { return nil }
        recordUndoSnapshot()
        let link = NodeLink(
            sourceNodeID: sourceID,
            targetNodeID: targetID,
            kind: kind,
            note: note,
            notifyOnSourceDone: notifyOnSourceDone
        )
        data.links.append(link)
        save()
        return link
    }

    func updateLink(_ link: NodeLink) {
        guard let index = data.links.firstIndex(where: { $0.id == link.id }) else { return }
        guard link.sourceNodeID != link.targetNodeID else { return }
        let duplicate = data.links.contains {
            $0.id != link.id
                && $0.sourceNodeID == link.sourceNodeID
                && $0.targetNodeID == link.targetNodeID
                && $0.kind == link.kind
        }
        guard !duplicate else { return }
        if link.kind.enforcesAcyclic,
           wouldCreateDependencyCycle(from: link.sourceNodeID, to: link.targetNodeID, ignoringLinkID: link.id) {
            return
        }
        recordUndoSnapshot(coalescingKey: "link-\(link.id.uuidString)")
        data.links[index] = link
        save()
    }

    func deleteLink(_ linkID: UUID) {
        recordUndoSnapshot()
        data.links.removeAll { $0.id == linkID }
        data.triggeredAlerts.removeAll { $0.linkID == linkID }
        save()
    }

    /// 快捷切换先决依赖（`nodeID` 依赖 `targetID`，对应边 `targetID -> nodeID`）。
    func toggleDependency(nodeID: UUID, targetID: UUID) {
        if let existing = data.links.first(where: {
            $0.sourceNodeID == targetID && $0.targetNodeID == nodeID && $0.kind == .dependency
        }) {
            deleteLink(existing.id)
        } else {
            _ = addLink(sourceID: targetID, targetID: nodeID, kind: .dependency)
        }
    }

    func resolveAlert(_ alertID: UUID) {
        guard let index = data.triggeredAlerts.firstIndex(where: { $0.id == alertID }) else { return }
        recordUndoSnapshot()
        data.triggeredAlerts[index].isResolved = true
        save()
    }

    // MARK: - 清单与提醒操作

    func toggleChecklistItem(nodeID: UUID, itemID: UUID) {
        guard var node = node(with: nodeID),
              let itemIndex = node.checklist.firstIndex(where: { $0.id == itemID }) else { return }
        node.checklist[itemIndex].isDone.toggle()
        updateNode(node)
    }

    func addChecklistItem(nodeID: UUID, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var node = node(with: nodeID) else { return }
        node.checklist.append(ChecklistItem(title: trimmed, isDone: false))
        updateNode(node)
    }

    func deleteChecklistItem(nodeID: UUID, itemID: UUID) {
        guard var node = node(with: nodeID) else { return }
        node.checklist.removeAll { $0.id == itemID }
        updateNode(node)
    }

    func applyReminderPreset(nodeID: UUID, preset: ReminderPreset) {
        guard var node = node(with: nodeID) else { return }
        let newRules = preset.makeRules()
        for rule in newRules {
            let exists = node.reminders.contains {
                $0.schedule == rule.schedule && $0.message == rule.message
            }
            if !exists {
                node.reminders.append(rule)
            }
        }
        updateNode(node)
    }

    func applyReminderTemplate(nodeID: UUID, preset: TemplateReminderPreset) {
        guard var node = node(with: nodeID) else { return }
        for rule in preset.makeRules() {
            let exists = node.reminders.contains {
                $0.schedule == rule.schedule && $0.message == rule.message
            }
            if !exists {
                node.reminders.append(rule)
            }
        }
        updateNode(node)
    }

    func addReminder(nodeID: UUID, rule: ReminderRule) {
        guard var node = node(with: nodeID) else { return }
        node.reminders.append(rule)
        updateNode(node)
    }

    func dismissReminder(nodeID: UUID, ruleID: UUID) {
        guard var node = node(with: nodeID),
              let ruleIndex = node.reminders.firstIndex(where: { $0.id == ruleID }) else { return }
        node.reminders[ruleIndex].isDismissed = true
        updateNode(node)
    }

    func deleteReminder(nodeID: UUID, ruleID: UUID) {
        guard var node = node(with: nodeID) else { return }
        node.reminders.removeAll { $0.id == ruleID }
        updateNode(node)
    }

    // MARK: - 通知、推迟与闹钟引擎

    /// 同步系统通知、晨报与 Dock 角标。
    func syncRemindersAndBadge(now: Date = Date()) {
        reminderScheduler.sync(
            nodes: data.nodes,
            projects: data.projects,
            urgentCount: urgentBadgeCount(now: now),
            now: now
        )
    }

    func snoozeReminder(nodeID: UUID, ruleID: UUID, until date: Date) {
        guard var node = node(with: nodeID),
              let ruleIndex = node.reminders.firstIndex(where: { $0.id == ruleID }) else { return }
        node.reminders[ruleIndex].snoozedUntil = date
        node.reminders[ruleIndex].isDismissed = false
        updateNode(node)
        activeAlarms.removeAll { $0.ruleID == ruleID }
    }

    func snoozeReminder(
        nodeID: UUID,
        ruleID: UUID,
        option: SnoozeOption,
        now: Date = Date()
    ) {
        let calendar = Calendar.current
        let target: Date
        switch option {
        case .minutes10:
            target = now.addingTimeInterval(600)
        case .hour1:
            target = now.addingTimeInterval(3600)
        case .tomorrowMorning:
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
            target = calendar.date(
                bySettingHour: reminderScheduler.dailyBriefingHour,
                minute: reminderScheduler.dailyBriefingMinute,
                second: 0,
                of: tomorrow
            ) ?? tomorrow
        }
        snoozeReminder(nodeID: nodeID, ruleID: ruleID, until: target)
    }

    /// 确认（关闭）某条闹钟，不再在本次触发时间重复弹出。
    func acknowledgeAlarm(nodeID: UUID, ruleID: UUID?) {
        if let ruleID {
            acknowledgedAlarmKeys.insert(
                alarmKey(ruleID: ruleID, triggerDate: alarmTriggerDate(nodeID: nodeID, ruleID: ruleID))
            )
        }
        activeAlarms.removeAll { alarm in
            alarm.nodeID == nodeID && (ruleID == nil || alarm.ruleID == ruleID)
        }
    }

    /// 评估当前到期的闹钟强提醒，刷新 `activeAlarms`（应用内常驻横幅）。
    func evaluateDueAlarms(now: Date = Date(), playSound: Bool = true) {
        let morningHour = reminderScheduler.dailyBriefingHour
        let morningMinute = reminderScheduler.dailyBriefingMinute
        let windowStart = now.addingTimeInterval(-86_400)
        var due: [ActiveAlarmItem] = []

        for node in data.nodes where !node.status.isTerminal {
            guard let project = project(with: node.projectID) else { continue }
            for rule in node.reminders where !rule.isDismissed {
                let effective = rule.effectiveUrgency(
                    for: node,
                    siblingRules: node.reminders,
                    now: now,
                    morningHour: morningHour,
                    morningMinute: morningMinute
                )
                guard effective == .alarm else { continue }
                let triggerDate = rule.triggerDate(
                    for: node,
                    morningHour: morningHour,
                    morningMinute: morningMinute
                )
                guard triggerDate <= now, triggerDate >= windowStart else { continue }
                let key = alarmKey(ruleID: rule.id, triggerDate: triggerDate)
                guard !acknowledgedAlarmKeys.contains(key) else { continue }
                let escalation = rule.escalationState(
                    for: node,
                    siblingRules: node.reminders,
                    now: now,
                    morningHour: morningHour,
                    morningMinute: morningMinute
                )
                due.append(
                    ActiveAlarmItem(
                        nodeID: node.id,
                        ruleID: rule.id,
                        projectName: project.name,
                        projectColor: project.color,
                        projectCustomColorHex: project.customColorHex,
                        nodeTitle: node.title,
                        message: rule.message.isEmpty ? rule.shortOffsetLabel : rule.message,
                        triggerDate: triggerDate,
                        isStatutory: node.deadlineKind == .statutory,
                        escalationReason: escalation.reason
                    )
                )
            }
        }

        due.sort { $0.triggerDate < $1.triggerDate }
        let previousIDs = Set(activeAlarms.map(\.id))
        let hasNewAlarm = due.contains { !previousIDs.contains($0.id) }
        activeAlarms = due

        if hasNewAlarm, playSound, reminderScheduler.alarmSoundEnabled, NSApp != nil {
            NSSound(named: NSSound.Name("Glass"))?.play()
        }
    }

    /// 从设置面板一键预览应用内闹钟横幅。
    func triggerSampleAlarmPreview() {
        let preview = ActiveAlarmItem(
            nodeID: UUID(),
            ruleID: UUID(),
            projectName: "Netlas 预览",
            projectColor: .orange,
            nodeTitle: "闹钟横幅示例",
            message: "这是应用内常驻闹钟横幅，可查看、推迟或确认处理。",
            triggerDate: Date(),
            isStatutory: true
        )
        activeAlarms = [preview] + activeAlarms
        if reminderScheduler.alarmSoundEnabled, NSApp != nil {
            NSSound(named: NSSound.Name("Glass"))?.play()
        }
    }

    /// 前台闹钟轮询：启动时立即评估一次，随后每 30 秒评估。由 ContentView.onAppear 显式启动。
    func startAlarmTicker() {
        guard alarmTickerTask == nil else { return }
        evaluateDueAlarms()
        alarmTickerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { break }
                self?.evaluateDueAlarms()
            }
        }
    }

    private func alarmTriggerDate(nodeID: UUID, ruleID: UUID) -> Date {
        guard let node = node(with: nodeID),
              let rule = node.reminders.first(where: { $0.id == ruleID }) else {
            return Date()
        }
        return rule.triggerDate(
            for: node,
            morningHour: reminderScheduler.dailyBriefingHour,
            morningMinute: reminderScheduler.dailyBriefingMinute
        )
    }

    private func alarmKey(ruleID: UUID, triggerDate: Date) -> String {
        "\(ruleID.uuidString)-\(Int(triggerDate.timeIntervalSince1970))"
    }

    // MARK: - Private helpers

    private func canonicalDocumentPath(for attachment: DocumentAttachment) -> String {
        let path: String
        switch DocumentStoreService.resolve(attachment) {
        case .available(let url), .stale(let url, _):
            path = url.path
        case .missing(let lastKnownPath):
            path = lastKnownPath
        }
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }
}
