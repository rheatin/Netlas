import Foundation
import SwiftUI
import AppKit
import Observation

enum FeedbackAction: Equatable {
    case none
    case undo
    case openChangelog
}

enum CanvasViewportCommand: String, Sendable {
    case zoomIn
    case zoomOut
    case resetZoom
    case fitToWindow
    case centerFocus
}

/// 轻量瞬时操作反馈（纯 UI 状态，不进入持久化数据，也不污染撤销栈）。
struct TransientFeedback: Equatable, Identifiable {
    let id: UUID
    let icon: String
    let tint: Color
    let message: String
    let canUndo: Bool
    let action: FeedbackAction

    init(
        id: UUID = UUID(),
        icon: String,
        tint: Color = .accentColor,
        message: String,
        canUndo: Bool = false,
        action: FeedbackAction = .none
    ) {
        self.id = id
        self.icon = icon
        self.tint = tint
        self.message = message
        self.canUndo = canUndo
        self.action = action
    }
}

/// 新建节点确认草稿（纯 UI 态：用户点「确认创建」前绝不写入 `data.nodes` / `data.links` 或磁盘）。
struct NewNodeDraft: Identifiable, Equatable {
    let id: UUID
    var projectID: UUID
    var title: String
    var kind: NodeKind
    var deadlineKind: DeadlineKind
    var start: Date
    var end: Date
    var includesTime: Bool
    var parentID: UUID?
    var parentTitle: String?
    var predecessorNodeID: UUID?
    var predecessorTitle: String?
    var linkToPredecessor: Bool
    var proceedingID: UUID?
    var notes: String
    var reminderPreset: TemplateReminderPreset? = nil
}

/// 项目编辑器提交的当事人草稿：引用人员库已有人员，或现场新建人员。
struct ProjectEditorPartyInput {
    var existingPersonID: UUID?
    var newPersonName: String?
    var role: PartyRole?
    var side: PartySide?
}

/// 项目编辑器提交的经办人员草稿：引用人员库已有人员，或现场新建律师/内部项目联系人。
struct ProjectEditorHandlerInput {
    var existingPersonID: UUID?
    var newPersonName: String?
    var newPersonPhone: String? = nil
    var newPersonLawFirm: String? = nil
    var role: CaseHandlerRole
    var note: String? = nil
    /// 所代理的已有当事人 `Person.id`（仅代理律师角色有效）。
    var representedPartyPersonId: UUID? = nil
    /// 所代理的 `ProjectEditorInput.parties` 草稿下标（支持在同一撤销帧内绑定现场新建的当事人）。
    var representedPartyDraftIndex: Int? = nil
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
    var archiveNumber: String? = nil
    var caseStatus: CaseLifecycleStatus? = nil
    var businessProject: String? = nil
    var causeOfAction: String? = nil
    var caseSummary: String? = nil
    var registrationUnit: String? = nil
    var registrationUnitClosed: Bool? = nil
    var registrationDate: Date? = nil
    var clearRegistrationDate: Bool = false
    var riskHighlights: [String]? = nil
    var extraNote: String? = nil
    var proceedings: [CaseProceeding]? = nil
    var currentProceedingID: UUID? = nil
    var financials: CaseFinancials? = nil
    var handlers: [CaseHandlerReference]? = nil
    var handlerInputs: [ProjectEditorHandlerInput]? = nil
    /// 更新已有案件时，是否在同一撤销帧内同步翻转该案件全部带收付方向款项节点的方向（应收 ↔ 应付）。
    var flipPaymentNodeDirections: Bool = false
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
/// 视图只通过这里读写数据；持久化走 JSONFileStore。
@MainActor
@Observable
final class AppStore {
    private(set) var data: AppData {
        didSet { dataRevision &+= 1 }
    }
    var selectedNodeID: UUID? {
        didSet {
            if selectedNodeID != oldValue {
                sealPendingAuditTransaction()
            }
            if selectedNodeID != nil {
                pendingNewNodeDraft = nil
                dossierProjectID = nil
            }
        }
    }
    var selectedProjectID: UUID?
    /// 人员库当前选中的人员（⌘K 人员跳转与列表共用）。
    var selectedPersonID: UUID?
    /// 待确认删除的节点 id（由菜单/右键菜单发起，ContentView 弹确认框）。
    var pendingDeleteNodeID: UUID?
    /// 是否显示已归档案件/项目。
    var showArchivedProjects: Bool = false
    /// 正在编辑的案件/项目 id（供项目编辑 sheet 使用）。
    var editingProjectID: UUID?
    /// 当前在侧栏聚焦的单个案件 id；nil 表示查看「全部在办案件」。
    var focusedProjectID: UUID?
    /// 最近单案聚焦过的案件 MRU 列表（最多 8 个；供 ⌘K 空查询快速定位使用）。
    private(set) var recentProjectIDs: [UUID] = []
    /// 侧栏置顶的案件 ID 列表（按置顶顺序持久化至 UserDefaults）。
    private(set) var pinnedProjectIDs: [UUID] = []
    /// 当前通过侧栏案件集导航进入的案件集合；nil 表示未进入案件集。
    var focusedCaseGroupID: UUID?
    /// 右侧卷宗概览抽屉正在展示的案件 ID（与 `selectedNodeID` 互斥）。
    var dossierProjectID: UUID? = nil
    /// 侧栏统一筛选：驱动侧栏行集与全部右侧视图的数据范围。
    var caseFilter = SidebarCaseFilter()
    /// 关系图谱当前聚焦的节点或案件；nil 时由 RelationGraphView 自动解析。
    var relationFocus: RelationFocus?
    /// 关系图谱历史导航栈（⌘[ / ⌘]，各自最多保留 24 步）。
    private(set) var relationBackStack: [RelationFocus] = []
    private(set) var relationForwardStack: [RelationFocus] = []
    private static let relationHistoryLimit = 24
    var canNavigateRelationBack: Bool { !relationBackStack.isEmpty }
    var canNavigateRelationForward: Bool { !relationForwardStack.isEmpty }
    /// 画布标准视口命令（⌘= / ⌘- / ⌘0 / ⇧⌘0 / ⌘J）分发令牌与最近命令。
    private(set) var canvasCommandToken: UInt64 = 0
    private(set) var lastCanvasCommand: CanvasViewportCommand? = nil
    /// 是否显示全局快速定位浮层（⌘K）。
    var showQuickJump: Bool = false
    /// 右下角瞬时操作反馈（纯 UI 状态；绝不递增 dataRevision、不落盘、不入撤销栈）。
    var transientFeedback: TransientFeedback?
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
    /// 待确认的新建节点草稿（纯 UI 态：不递增 dataRevision、不落盘、不入撤销栈）。
    var pendingNewNodeDraft: NewNodeDraft?

    /// 右侧 Inspector 抽屉当前是否应处于展开态（新建节点草稿 / 节点详情 / 案件卷宗概览）。
    var isInspectorOpen: Bool {
        pendingNewNodeDraft != nil || selectedNodeID != nil || dossierProjectID != nil
    }
    /// 由其他视图发起的视图切换请求，ContentView 消费后清空。
    var requestedView: AppView?
    /// 请求切回用户上次使用的工作台视图（如从人员库「筛选此人案件」返回时保留上次甘特/网络图/列表）。
    var requestReturnToWorkspace: Bool = false
    /// 撤销 / 重做快照（AppData 为纯值类型，最多保留 40 步）。
    private(set) var undoStack: [AppData] = []
    private(set) var redoStack: [AppData] = []

    /// 本地操作人身份与链式审计日志（Phase 3 审计流水线）。
    let operatorStore: OperatorProfileStore
    let auditStore: AuditLogStore
    /// AI 端点/多角色档案存储与文档智能识别工作台控制器。
    let aiProfileStore: AIProfileStore
    private(set) var aiController: AIIngestionController! = nil
    var isAIWorkbenchPresented: Bool = false
    var activityFilterProjectID: UUID?
    var activityFilterEntityID: UUID?
    var activityHighlightEntryID: UUID?
    private(set) var activityNavigationToken: UInt64 = 0
    var showOperatorPopover = false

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

    @ObservationIgnored private let store: JSONFileStore
    @ObservationIgnored private let useSeedOnly: Bool
    @ObservationIgnored private let nowProvider: () -> Date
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
    @ObservationIgnored private var feedbackDismissTask: Task<Void, Never>?
    @ObservationIgnored private var feedbackPaused = false
    @ObservationIgnored private var isFeedbackHovered = false
    @ObservationIgnored private var pinsFeedbackForDemo = false

    // MARK: - O(1) 索引缓存（按 dataRevision 懒刷新）

    private struct OrderedNodePair: Hashable {
        let first: UUID
        let second: UUID

        @inline(__always)
        init(_ a: UUID, _ b: UUID) {
            if uuidLessThan(a, b) {
                self.first = a
                self.second = b
            } else {
                self.first = b
                self.second = a
            }
        }
    }

    @ObservationIgnored private var indexCacheRevision: UInt64 = .max
    @ObservationIgnored private var nodeByIDCache: [UUID: Node] = [:]
    @ObservationIgnored private var projectByIDCache: [UUID: Project] = [:]
    @ObservationIgnored private var personByIDCache: [UUID: Person] = [:]
    @ObservationIgnored private var personNameMapCache: [UUID: String] = [:]
    @ObservationIgnored private var linksByNodeIDCache: [UUID: [NodeLink]] = [:]
    @ObservationIgnored private var childrenByParentIDCache: [UUID: [Node]] = [:]
    @ObservationIgnored private var referenceCountByPersonIDCache: [UUID: Int] = [:]
    @ObservationIgnored private var participationsByPersonIDCache: [UUID: [(project: Project, reference: PartyReference)]] = [:]
    @ObservationIgnored private var handlerParticipationsByPersonIDCache: [UUID: [(project: Project, handler: CaseHandlerReference)]] = [:]
    @ObservationIgnored private var adjacencyCache: [UUID: [UUID]] = [:]
    @ObservationIgnored private var nodesByProjectIDCache: [UUID: [Node]] = [:]
    @ObservationIgnored private var conflictLinkPairsCache: Set<OrderedNodePair> = []
    @ObservationIgnored private var conflictLinkNodeIDsCache: Set<UUID> = []

    private static let timedConflictReasons: [String] = (0...120).map { minutes in
        minutes == 0
            ? "同一时刻两场定时日程冲突"
            : "同一天两场定时日程仅相隔 \(minutes) 分钟"
    }
    private static let statutoryBothReason = "跨项目同日两项硬死线撞期"
    private static let statutoryMixedReason = "跨项目同日重要日程与死线重叠"
    private static let upperHexBytes: [UInt8] = Array("0123456789ABCDEF".utf8)

    @inline(__always)
    private static func writeUUIDHex(_ uuid: UUID, to dst: UnsafeMutablePointer<UInt8>) {
        let hex = upperHexBytes
        let b = uuid.uuid
        @inline(__always)
        func put(_ byte: UInt8, at offset: Int) {
            dst[offset] = hex[Int(byte >> 4)]
            dst[offset + 1] = hex[Int(byte & 0x0F)]
        }
        put(b.0, at: 0); put(b.1, at: 2); put(b.2, at: 4); put(b.3, at: 6)
        dst[8] = 0x2D
        put(b.4, at: 9); put(b.5, at: 11)
        dst[13] = 0x2D
        put(b.6, at: 14); put(b.7, at: 16)
        dst[18] = 0x2D
        put(b.8, at: 19); put(b.9, at: 21)
        dst[23] = 0x2D
        put(b.10, at: 24); put(b.11, at: 26); put(b.12, at: 28)
        put(b.13, at: 30); put(b.14, at: 32); put(b.15, at: 34)
    }

    // MARK: - 排期冲突派生缓存（按 dataRevision + showArchivedProjects + dayBucket 懒刷新）

    @ObservationIgnored private var scheduleConflictCacheRevision: UInt64 = .max
    @ObservationIgnored private var scheduleConflictCacheShowArchived = false
    @ObservationIgnored private var scheduleConflictCacheDayBucket: Int64 = .min
    @ObservationIgnored private var scheduleConflictCacheCalendar: Calendar?
    @ObservationIgnored private var scheduleConflictCacheValue: [ScheduleConflict] = []

    // MARK: - 利害冲突派生缓存（按 dataRevision + includeArchived 懒刷新）

    @ObservationIgnored private var conflictCacheRevision: UInt64 = .max
    @ObservationIgnored private var conflictCacheIncludeArchived = true
    @ObservationIgnored private var conflictCacheAll: [InterestConflict] = []
    @ObservationIgnored private var conflictCacheByPersonID: [UUID: [InterestConflict]] = [:]

    // MARK: - 防抖后台落盘与审计事务协调

    private struct PendingAuditBuffer {
        let baselineBefore: AppData
        let actor: AuditActorSnapshot
        let delegatedActor: AuditDelegatedActorSnapshot?
        let source: AuditActionSource
        let coalescingKey: String
        let summaryHint: String?
        let detailNote: String?
        var lastUpdatedAt: Date
    }

    @ObservationIgnored private let saveQueue: DispatchQueue
    @ObservationIgnored private var debouncedSaveWorkItem: DispatchWorkItem?
    @ObservationIgnored private var hasPendingDebouncedSave = false
    @ObservationIgnored private var saveGeneration: UInt64 = 0
    @ObservationIgnored private var pendingAuditBuffer: PendingAuditBuffer?
    @ObservationIgnored private var auditCoalesceWorkItem: DispatchWorkItem?
    @ObservationIgnored private var auditCoalesceGeneration: UInt64 = 0
    @ObservationIgnored private var transactionDepth = 0
    @ObservationIgnored private var outermostSource: AuditActionSource?
    @ObservationIgnored private var outermostDelegatedActor: AuditDelegatedActorSnapshot?
    @ObservationIgnored private var outermostSummaryHint: String?
    @ObservationIgnored private var outermostDetailNote: String?
    @ObservationIgnored private var deferredSaveInTransaction = false

    private static let recentProjectIDsDefaultsKey = "netlas.recentProjectIDs.v1"
    private static let pinnedProjectIDsDefaultsKey = "netlas.pinnedProjectIDs.v1"

    private var shouldPersistAuditToDisk: Bool {
        !useSeedOnly && !isWriteProtectedForSafety
    }

    init(
        store: JSONFileStore = JSONFileStore(),
        useSeedOnly: Bool = false,
        initialDataOverride: AppData? = nil,
        operatorStore: OperatorProfileStore? = nil,
        aiProfileStore: AIProfileStore? = nil,
        aiTransport: (any AIHTTPTransport)? = nil,
        nowProvider: @escaping () -> Date = Date.init
    ) {
        let persistQueue = DispatchQueue(
            label: "com.char.netlas.persist",
            qos: .utility
        )
        let effectiveUseSeedOnly = (initialDataOverride != nil) ? true : useSeedOnly
        let resolvedOperatorStore = operatorStore ?? OperatorProfileStore.make(
            useSeedOnly: effectiveUseSeedOnly,
            isCustomStoreFileURL: store.isCustomLocation
        )
        let resolvedAuditStore = AuditLogStore(
            fileURL: effectiveUseSeedOnly
                ? nil
                : store.fileURL.deletingLastPathComponent().appendingPathComponent("activity-log.jsonl"),
            backupsDirectoryURL: store.backupDirectoryURL(),
            ioQueue: persistQueue,
            inMemoryOnly: effectiveUseSeedOnly
        )
        let resolvedAIProfileStore: AIProfileStore
        if let aiProfileStore {
            resolvedAIProfileStore = aiProfileStore
        } else if effectiveUseSeedOnly {
            resolvedAIProfileStore = AIProfileStore(
                fileURL: nil,
                keychainStore: AIKeychainStore(inMemory: true),
                inMemoryOnly: true
            )
        } else if store.isCustomLocation {
            resolvedAIProfileStore = AIProfileStore(
                fileURL: store.fileURL.deletingLastPathComponent().appendingPathComponent("ai-profiles.json"),
                keychainStore: AIKeychainStore(inMemory: true),
                inMemoryOnly: false
            )
        } else {
            resolvedAIProfileStore = AIProfileStore(
                fileURL: store.fileURL.deletingLastPathComponent().appendingPathComponent("ai-profiles.json"),
                keychainStore: AIKeychainStore(inMemory: false),
                inMemoryOnly: false
            )
        }
        let resolvedCapturesDir: URL = effectiveUseSeedOnly
            ? FileManager.default.temporaryDirectory
                .appendingPathComponent("netlas-seed-ai-captures-\(UUID().uuidString)", isDirectory: true)
            : store.fileURL.deletingLastPathComponent()
                .appendingPathComponent("AI-Captures", isDirectory: true)

        self.store = store
        self.saveQueue = persistQueue
        self.nowProvider = nowProvider
        self.useSeedOnly = effectiveUseSeedOnly
        self.operatorStore = resolvedOperatorStore
        self.auditStore = resolvedAuditStore
        self.aiProfileStore = resolvedAIProfileStore

        var pendingMigrationAudit: (fromVersion: Int, backupURL: URL?)? = nil

        if let override = initialDataOverride {
            // 内存态数据集（截图 / 压力测试）：永不写回磁盘 data.json。
            self.data = override
        } else if effectiveUseSeedOnly {
            self.data = AppData.seed()
        } else {
            do {
                switch try store.loadDetailed() {
                case .empty:
                    self.data = AppData.empty()
                case .loaded(let loaded):
                    self.data = loaded
                case .migrated(let loaded, let fromVersion, let backupURL):
                    self.data = loaded
                    self.lastBackupURL = backupURL
                    do {
                        try store.save(loaded)
                        self.lastError = nil
                        pendingMigrationAudit = (fromVersion, backupURL)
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

        self.aiController = AIIngestionController(
            store: self,
            profileStore: resolvedAIProfileStore,
            transport: aiTransport,
            capturesDirectoryURL: resolvedCapturesDir,
            nowProvider: nowProvider
        )
        self.operatorStore.onWillSwitchOperator = { [weak self] in
            self?.sealPendingAuditTransaction()
        }

        if let migration = pendingMigrationAudit {
            self.auditStore.appendEntry(
                actor: .system,
                source: .schemaMigration,
                summary: "数据结构自动升级（v\(migration.fromVersion) → v\(AppData.currentSchemaVersion)）",
                detailNote: migration.backupURL.map { "升级前快照：\($0.lastPathComponent)" },
                relatedProjectIDs: [],
                changes: [],
                recordedAt: self.nowProvider(),
                persistToDisk: !effectiveUseSeedOnly && !self.isWriteProtectedForSafety
            )
        }

        self.calendarAuthState = calendarSync.authorization
        if !effectiveUseSeedOnly && !store.isCustomLocation {
            let existingIDs = Set(self.data.projects.map(\.id))
            if let rawIDs = UserDefaults.standard.stringArray(forKey: Self.recentProjectIDsDefaultsKey) {
                var seen = Set<UUID>()
                var loaded: [UUID] = []
                for raw in rawIDs {
                    if let uuid = UUID(uuidString: raw),
                       existingIDs.contains(uuid),
                       seen.insert(uuid).inserted {
                        loaded.append(uuid)
                        if loaded.count == 8 { break }
                    }
                }
                self.recentProjectIDs = loaded
            }
            if let rawPinnedIDs = UserDefaults.standard.stringArray(forKey: Self.pinnedProjectIDsDefaultsKey) {
                var seen = Set<UUID>()
                var loaded: [UUID] = []
                for raw in rawPinnedIDs {
                    if let uuid = UUID(uuidString: raw),
                       existingIDs.contains(uuid),
                       seen.insert(uuid).inserted {
                        loaded.append(uuid)
                    }
                }
                self.pinnedProjectIDs = loaded
            }
        }
        configureReminderScheduler()
        syncRemindersAndBadge()
        let args = ProcessInfo.processInfo.arguments
        if self.useSeedOnly,
           let index = args.firstIndex(of: "-demoToast"),
           index + 1 < args.count,
           args[index + 1] == "YES" {
            pinsFeedbackForDemo = true
            transientFeedback = TransientFeedback(
                icon: "trash",
                tint: Color.red,
                message: "已删除节点「一审举证期限」",
                canUndo: true
            )
        }
        if self.useSeedOnly {
            let demoNewNodeFlags = ["-demoNewNodeSheet", "-demoNewNodeDrawer"]
            if demoNewNodeFlags.contains(where: { flag in
                guard let index = args.firstIndex(of: flag), index + 1 < args.count else { return false }
                return args[index + 1] == "YES"
            }) {
                _ = requestNewNode()
            }
        }
    }

    // MARK: - 瞬时操作反馈

    func showFeedback(
        icon: String,
        tint: Color = .accentColor,
        message: String,
        canUndo: Bool = false,
        action: FeedbackAction = .none,
        duration: Double = 4.0
    ) {
        feedbackDismissTask?.cancel()
        feedbackDismissTask = nil
        transientFeedback = TransientFeedback(
            icon: icon,
            tint: tint,
            message: message,
            canUndo: canUndo,
            action: action
        )
        if isFeedbackHovered {
            feedbackPaused = true
        } else {
            feedbackPaused = false
            if duration > 0 {
                scheduleFeedbackDismiss(after: duration)
            }
        }
    }

    func setFeedbackHovered(_ hovered: Bool) {
        isFeedbackHovered = hovered
        guard transientFeedback != nil else {
            feedbackPaused = false
            return
        }
        if hovered {
            feedbackPaused = true
            feedbackDismissTask?.cancel()
            feedbackDismissTask = nil
        } else if feedbackPaused {
            feedbackPaused = false
            scheduleFeedbackDismiss(after: 2.0)
        }
    }

    func dismissFeedback() {
        feedbackDismissTask?.cancel()
        feedbackDismissTask = nil
        feedbackPaused = false
        isFeedbackHovered = false
        transientFeedback = nil
    }

    private func scheduleFeedbackDismiss(after seconds: Double) {
        guard !pinsFeedbackForDemo else { return }
        feedbackDismissTask?.cancel()
        feedbackDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
            guard !Task.isCancelled else { return }
            self?.dismissFeedback()
        }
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

    // MARK: - 撤销 / 重做与审计事务协调

    func undo() {
        sealPendingAuditTransaction()
        flushPendingSave()
        guard let previous = undoStack.popLast() else { return }
        let before = data
        redoStack.append(data)
        trimUndoStacks()
        data = previous
        lastUndoCoalescingKey = nil
        lastUndoTime = .distantPast
        validateSelections()
        if let diffOut = AppDataDiffEngine.diff(
            before: before,
            after: data,
            source: .undo,
            vocabulary: vocabulary
        ) {
            auditStore.appendEntry(
                actor: operatorStore.currentActorSnapshot,
                source: .undo,
                summary: diffOut.summary,
                detailNote: diffOut.detailNote,
                relatedProjectIDs: diffOut.relatedProjectIDs,
                changes: diffOut.changes,
                recordedAt: nowProvider(),
                persistToDisk: shouldPersistAuditToDisk
            )
        }
        save()
        showFeedback(
            icon: "arrow.uturn.backward",
            tint: Color.blue,
            message: "已撤销",
            canUndo: false,
            duration: 2.0
        )
    }

    func redo() {
        sealPendingAuditTransaction()
        flushPendingSave()
        guard let next = redoStack.popLast() else { return }
        let before = data
        undoStack.append(data)
        trimUndoStacks()
        data = next
        lastUndoCoalescingKey = nil
        lastUndoTime = .distantPast
        validateSelections()
        if let diffOut = AppDataDiffEngine.diff(
            before: before,
            after: data,
            source: .redo,
            vocabulary: vocabulary
        ) {
            auditStore.appendEntry(
                actor: operatorStore.currentActorSnapshot,
                source: .redo,
                summary: diffOut.summary,
                detailNote: diffOut.detailNote,
                relatedProjectIDs: diffOut.relatedProjectIDs,
                changes: diffOut.changes,
                recordedAt: nowProvider(),
                persistToDisk: shouldPersistAuditToDisk
            )
        }
        save()
        showFeedback(
            icon: "arrow.uturn.forward",
            tint: Color.blue,
            message: "已重做",
            canUndo: false,
            duration: 2.0
        )
    }

    private func recordUndoSnapshot(coalescingKey: String? = nil) {
        let now = nowProvider()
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

    /// 打开 AI 文书/截图识别工作台（可选锁定目标案件）。
    func openAIWorkbench(lockingProjectID: UUID? = nil) {
        aiController.lockedProjectID = lockingProjectID
        isAIWorkbenchPresented = true
    }

    /// 接收拖放的文件 URL，打开 AI 识别工作台并启动批量识别流水线。
    func ingestDroppedURLsWithAI(_ urls: [URL], lockingProjectID: UUID? = nil) {
        guard !urls.isEmpty else { return }
        aiController.lockedProjectID = lockingProjectID
        isAIWorkbenchPresented = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.aiController.ingestFiles(urls: urls, lockedProjectID: lockingProjectID)
        }
    }

    func showAIIngestFeedback(message: String, canUndo: Bool) {
        showFeedback(
            icon: "sparkles",
            tint: Color.accentColor,
            message: message,
            canUndo: canUndo,
            duration: 4.5
        )
    }

    /// 执行由 AI 角色协助、经当前人工操作人确认入库的审计事务（写入双署名哈希链）。
    @discardableResult
    func performAIAuditedMutation<R>(
        delegatedActor: AuditDelegatedActorSnapshot,
        summaryHint: String? = nil,
        detailNote: String? = nil,
        mutate: @MainActor () -> R
    ) -> R {
        let beforeData = data
        return performAuditedMutation(
            source: .aiDocumentIngest,
            delegatedActor: delegatedActor,
            summaryHint: summaryHint,
            detailNote: detailNote
        ) {
            let result = mutate()
            if data != beforeData {
                save()
            }
            return result
        }
    }

    /// 在单一双署名审计事务内原子化变更 `AppData`（自动执行边界清洗、索引失效与选中态校验，并返回新建审计条目 ID）。
    @discardableResult
    func performAIAuditedDataMutation<R>(
        delegatedActor: AuditDelegatedActorSnapshot,
        summaryHint: String? = nil,
        detailNote: String? = nil,
        mutate: @MainActor (inout AppData) -> R
    ) -> (result: R, auditEntryID: UUID?) {
        let previousTopEntryID = auditStore.entries.first?.id
        let result = performAIAuditedMutation(
            delegatedActor: delegatedActor,
            summaryHint: summaryHint,
            detailNote: detailNote
        ) {
            var working = data
            let out = mutate(&working)
            data = working.sanitized()
            validateSelections()
            return out
        }
        let newestEntryID = auditStore.entries.first?.id
        let createdEntryID = (newestEntryID != previousTopEntryID) ? newestEntryID : nil
        return (result, createdEntryID)
    }

    /// 向指定案件追加结构化财务票据（支持独立审计或参与 `performAIAuditedMutation` 事务合并）。
    @discardableResult
    func addVoucher(_ voucher: FinancialVoucher, toProject projectID: UUID) -> Bool {
        guard let projectIdx = data.projects.firstIndex(where: { $0.id == projectID }) else {
            return false
        }
        let cleaned = voucher.sanitized()
        return performAuditedMutation(source: .editProject) {
            if let existingIdx = data.projects[projectIdx].vouchers.firstIndex(where: { $0.id == cleaned.id }) {
                data.projects[projectIdx].vouchers[existingIdx] = cleaned
            } else {
                data.projects[projectIdx].vouchers.append(cleaned)
            }
            save()
            return true
        }
    }

    /// 从指定案件移除一条财务票据。
    @discardableResult
    func removeVoucher(id voucherID: UUID, fromProject projectID: UUID) -> Bool {
        guard let projectIdx = data.projects.firstIndex(where: { $0.id == projectID }),
              data.projects[projectIdx].vouchers.contains(where: { $0.id == voucherID }) else {
            return false
        }
        return performAuditedMutation(source: .editProject) {
            data.projects[projectIdx].vouchers.removeAll { $0.id == voucherID }
            save()
            return true
        }
    }

    /// 记录已入库文书的 SHA-256 指纹（按哈希去重幂等写入并落盘）。
    func recordIngestedDocument(_ record: IngestedDocumentRecord) {
        guard let normalizedHash = record.sourceSHA256.trimmedNonEmpty?.lowercased() else { return }
        var normalized = record
        normalized.sourceSHA256 = normalizedHash
        normalized.relatedProjectIDs = Array(Set(record.relatedProjectIDs)).sorted(by: uuidLessThan)
        if let idx = data.ingestedDocuments.firstIndex(where: { $0.sourceSHA256 == normalizedHash }) {
            data.ingestedDocuments[idx] = normalized
        } else {
            data.ingestedDocuments.append(normalized)
        }
        save()
    }

    @discardableResult
    private func performAuditedMutation<R>(
        source: AuditActionSource,
        delegatedActor: AuditDelegatedActorSnapshot? = nil,
        coalescingKey: String? = nil,
        coalesceAudit: Bool = false,
        summaryHint: String? = nil,
        detailNote: String? = nil,
        mutate: @MainActor () -> R
    ) -> R {
        if transactionDepth > 0 {
            return mutate()
        }

        if coalesceAudit {
            let now = nowProvider()
            let key = coalescingKey ?? "coalesced"
            let currentActor = operatorStore.currentActorSnapshot

            if var pending = pendingAuditBuffer,
               pending.coalescingKey == key,
               pending.actor.actorID == currentActor.actorID,
               pending.delegatedActor == delegatedActor,
               now.timeIntervalSince(pending.lastUpdatedAt) < 1.2 {
                pending.lastUpdatedAt = now
                pendingAuditBuffer = pending
                lastUndoTime = now
                deferredSaveInTransaction = false
                transactionDepth = 1
                let result = mutate()
                let needsSave = deferredSaveInTransaction
                transactionDepth = 0
                deferredSaveInTransaction = false
                if needsSave {
                    save()
                }
                scheduleAuditCoalesceTimer()
                return result
            } else {
                sealPendingAuditTransaction()
                let baselineBefore = data
                let savedUndoStack = undoStack
                let savedRedoStack = redoStack
                let savedKey = lastUndoCoalescingKey
                let savedTime = lastUndoTime
                undoStack.append(baselineBefore)
                trimUndoStacks()
                redoStack.removeAll()
                lastUndoCoalescingKey = key
                lastUndoTime = now
                pendingAuditBuffer = PendingAuditBuffer(
                    baselineBefore: baselineBefore,
                    actor: currentActor,
                    delegatedActor: delegatedActor,
                    source: source,
                    coalescingKey: key,
                    summaryHint: summaryHint,
                    detailNote: detailNote,
                    lastUpdatedAt: now
                )
                deferredSaveInTransaction = false
                transactionDepth = 1
                let result = mutate()
                let needsSave = deferredSaveInTransaction
                transactionDepth = 0
                deferredSaveInTransaction = false
                if data == baselineBefore,
                   AppDataDiffEngine.diff(
                       before: baselineBefore,
                       after: data,
                       source: source,
                       vocabulary: vocabulary
                   ) == nil {
                    undoStack = savedUndoStack
                    redoStack = savedRedoStack
                    lastUndoCoalescingKey = savedKey
                    lastUndoTime = savedTime
                    pendingAuditBuffer = nil
                    return result
                }
                if needsSave {
                    save()
                }
                scheduleAuditCoalesceTimer()
                return result
            }
        }

        sealPendingAuditTransaction()
        let beforeData = data
        let savedUndoStack = undoStack
        let savedRedoStack = redoStack
        let savedKey = lastUndoCoalescingKey
        let savedTime = lastUndoTime
        recordUndoSnapshot(coalescingKey: nil)

        transactionDepth = 1
        outermostSource = source
        outermostDelegatedActor = delegatedActor
        outermostSummaryHint = summaryHint
        outermostDetailNote = detailNote
        deferredSaveInTransaction = false

        let result = mutate()

        let effectiveSource = outermostSource ?? source
        let effectiveDelegatedActor = outermostDelegatedActor ?? delegatedActor
        let effectiveSummaryHint = outermostSummaryHint ?? summaryHint
        let effectiveDetailNote = outermostDetailNote ?? detailNote
        let needsSave = deferredSaveInTransaction

        transactionDepth = 0
        outermostSource = nil
        outermostDelegatedActor = nil
        outermostSummaryHint = nil
        outermostDetailNote = nil
        deferredSaveInTransaction = false

        if let diffOut = AppDataDiffEngine.diff(
            before: beforeData,
            after: data,
            source: effectiveSource,
            customSummaryHint: effectiveSummaryHint,
            detailNote: effectiveDetailNote,
            vocabulary: vocabulary
        ) {
            auditStore.appendEntry(
                actor: operatorStore.currentActorSnapshot,
                delegatedActor: effectiveDelegatedActor,
                source: effectiveSource,
                summary: diffOut.summary,
                detailNote: diffOut.detailNote,
                relatedProjectIDs: diffOut.relatedProjectIDs,
                changes: diffOut.changes,
                recordedAt: nowProvider(),
                persistToDisk: shouldPersistAuditToDisk
            )
        } else if beforeData == data {
            undoStack = savedUndoStack
            redoStack = savedRedoStack
            lastUndoCoalescingKey = savedKey
            lastUndoTime = savedTime
        }

        if needsSave {
            save()
        }

        return result
    }

    private func scheduleAuditCoalesceTimer() {
        auditCoalesceWorkItem?.cancel()
        auditCoalesceGeneration &+= 1
        let generation = auditCoalesceGeneration
        let workItem = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.auditCoalesceGeneration == generation else { return }
                self.sealPendingAuditTransaction()
            }
        }
        auditCoalesceWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: workItem)
    }

    func sealPendingAuditTransaction() {
        auditCoalesceWorkItem?.cancel()
        auditCoalesceWorkItem = nil
        auditCoalesceGeneration &+= 1
        lastUndoCoalescingKey = nil
        lastUndoTime = .distantPast

        guard let pending = pendingAuditBuffer else { return }
        pendingAuditBuffer = nil

        if let diffOut = AppDataDiffEngine.diff(
            before: pending.baselineBefore,
            after: data,
            source: pending.source,
            customSummaryHint: pending.summaryHint,
            detailNote: pending.detailNote,
            vocabulary: vocabulary
        ) {
            auditStore.appendEntry(
                actor: pending.actor,
                delegatedActor: pending.delegatedActor,
                source: pending.source,
                summary: diffOut.summary,
                detailNote: diffOut.detailNote,
                relatedProjectIDs: diffOut.relatedProjectIDs,
                changes: diffOut.changes,
                recordedAt: pending.lastUpdatedAt,
                persistToDisk: shouldPersistAuditToDisk
            )
        } else if undoStack.last == pending.baselineBefore {
            undoStack.removeLast()
            lastUndoCoalescingKey = nil
            lastUndoTime = .distantPast
        }
    }

    // MARK: - 公开审计与选择性还原 API

    @discardableResult
    func revertAuditEntry(
        _ entryID: UUID,
        reasonNote: String? = nil
    ) -> Result<[String], AuditRevertError> {
        if isWriteProtectedForSafety {
            return .failure(.corruptPayload(
                isNewerSchemaProtected
                    ? "当前处于高版本数据只读保护状态，无法执行还原。"
                    : "当前处于数据恢复只读保护状态，请先点击顶部横幅「开始新数据」或从备份恢复后再执行还原。"
            ))
        }
        flushPendingSave()
        guard let entry = auditStore.entry(with: entryID) else {
            return .failure(.missingRevertPayload)
        }
        switch AuditRevertEngine.preflightAndApply(
            entry: entry,
            currentData: data,
            vocabulary: vocabulary
        ) {
        case .failure(let error):
            return .failure(error)
        case .success(let outcome):
            let beforeData = data
            undoStack.append(beforeData)
            trimUndoStacks()
            redoStack.removeAll()
            lastUndoCoalescingKey = nil
            lastUndoTime = .distantPast

            data = outcome.updatedData
            validateSelections()

            var noteParts: [String] = []
            if let reason = reasonNote.trimmedNonEmpty {
                noteParts.append(reason)
            }
            if !outcome.warnings.isEmpty {
                noteParts.append("注意：\(outcome.warnings.joined(separator: "；"))")
            }
            let combinedNote: String? = noteParts.isEmpty ? nil : noteParts.joined(separator: "；")

            let diffOut = AppDataDiffEngine.diff(
                before: beforeData,
                after: data,
                source: .selectiveRevert,
                customSummaryHint: outcome.summary,
                detailNote: combinedNote,
                vocabulary: vocabulary
            )
            auditStore.appendEntry(
                actor: operatorStore.currentActorSnapshot,
                source: .selectiveRevert,
                revertedTargetEntryID: entry.id,
                summary: outcome.summary,
                detailNote: combinedNote,
                relatedProjectIDs: diffOut?.relatedProjectIDs ?? entry.relatedProjectIDs,
                changes: diffOut?.changes ?? [],
                recordedAt: nowProvider(),
                persistToDisk: shouldPersistAuditToDisk
            )
            save()
            showFeedback(
                icon: "arrow.uturn.backward.circle.fill",
                tint: .accentColor,
                message: "已还原历史变动",
                canUndo: true,
                duration: 4.0
            )
            return .success(outcome.warnings)
        }
    }

    @discardableResult
    func addAuditAnnotation(entryID: UUID, note: String) -> Bool {
        sealPendingAuditTransaction()
        return auditStore.appendAnnotation(
            entryID: entryID,
            note: note,
            actor: operatorStore.currentActorSnapshot,
            now: nowProvider(),
            persistToDisk: shouldPersistAuditToDisk
        ) != nil
    }

    @discardableResult
    func redactProjectAuditHistory(
        projectID: UUID,
        reasonLabel: String = "涉密案卷历史脱敏清除"
    ) -> Int {
        sealPendingAuditTransaction()
        undoStack.removeAll { snapshotDiffersFromLiveData($0, forProjectID: projectID) }
        redoStack.removeAll { snapshotDiffersFromLiveData($0, forProjectID: projectID) }
        lastUndoCoalescingKey = nil
        lastUndoTime = .distantPast

        let redactedCount = auditStore.redactProjectHistory(
            projectID: projectID,
            reasonLabel: reasonLabel,
            actor: operatorStore.currentActorSnapshot,
            now: nowProvider(),
            persistToDisk: shouldPersistAuditToDisk
        )

        if activityFilterProjectID == projectID && project(with: projectID) == nil {
            activityFilterProjectID = nil
            activityFilterEntityID = nil
            activityHighlightEntryID = nil
        } else if let entityID = activityFilterEntityID,
                  node(with: entityID) == nil,
                  project(with: entityID) == nil,
                  person(id: entityID) == nil,
                  auditStore.entries(forEntityID: entityID, limit: 1).isEmpty {
            activityFilterEntityID = nil
            activityHighlightEntryID = nil
        }
        if let highlightID = activityHighlightEntryID,
           auditStore.entry(with: highlightID)?.isRedacted == true {
            activityHighlightEntryID = nil
        }

        if redactedCount > 0 {
            showFeedback(
                icon: "lock.shield.fill",
                tint: .secondary,
                message: "已脱敏抹除 \(redactedCount) 条操作记录",
                canUndo: false,
                duration: 3.5
            )
        }

        return redactedCount
    }

    private func snapshotDiffersFromLiveData(_ snapshot: AppData, forProjectID projectID: UUID) -> Bool {
        let liveProject = data.projects.first(where: { $0.id == projectID })
        let snapProject = snapshot.projects.first(where: { $0.id == projectID })
        if liveProject != snapProject {
            return true
        }

        let liveNodes = data.nodes.filter { $0.projectID == projectID }
        let snapNodes = snapshot.nodes.filter { $0.projectID == projectID }
        if liveNodes.count != snapNodes.count {
            return true
        }
        let liveNodesByID = Dictionary(liveNodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let snapNodesByID = Dictionary(snapNodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if liveNodesByID != snapNodesByID {
            return true
        }

        let relevantNodeIDs = Set(liveNodesByID.keys).union(snapNodesByID.keys)
        let liveLinks = data.links.filter {
            relevantNodeIDs.contains($0.sourceNodeID) || relevantNodeIDs.contains($0.targetNodeID)
        }
        let snapLinks = snapshot.links.filter {
            relevantNodeIDs.contains($0.sourceNodeID) || relevantNodeIDs.contains($0.targetNodeID)
        }
        if liveLinks.count != snapLinks.count {
            return true
        }
        let liveLinksByID = Dictionary(liveLinks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let snapLinksByID = Dictionary(snapLinks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if liveLinksByID != snapLinksByID {
            return true
        }

        let relevantLinkIDs = Set(liveLinksByID.keys).union(snapLinksByID.keys)
        let liveAlerts = data.triggeredAlerts.filter {
            relevantNodeIDs.contains($0.sourceNodeID)
                || relevantNodeIDs.contains($0.targetNodeID)
                || relevantLinkIDs.contains($0.linkID)
        }
        let snapAlerts = snapshot.triggeredAlerts.filter {
            relevantNodeIDs.contains($0.sourceNodeID)
                || relevantNodeIDs.contains($0.targetNodeID)
                || relevantLinkIDs.contains($0.linkID)
        }
        if liveAlerts.count != snapAlerts.count {
            return true
        }
        let liveAlertsByID = Dictionary(liveAlerts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let snapAlertsByID = Dictionary(snapAlerts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if liveAlertsByID != snapAlertsByID {
            return true
        }

        let liveGroups = data.savedCaseGroups.filter { $0.projectIDs.contains(projectID) }
        let snapGroups = snapshot.savedCaseGroups.filter { $0.projectIDs.contains(projectID) }
        if liveGroups.count != snapGroups.count {
            return true
        }
        let liveGroupsByID = Dictionary(liveGroups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let snapGroupsByID = Dictionary(snapGroups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if liveGroupsByID != snapGroupsByID {
            return true
        }

        var relevantPersonIDs: Set<UUID> = []
        for project in [liveProject, snapProject].compactMap({ $0 }) {
            for party in project.parties {
                relevantPersonIDs.insert(party.personId)
            }
            for handler in project.handlers {
                relevantPersonIDs.insert(handler.personId)
                if let repID = handler.representedPartyPersonId {
                    relevantPersonIDs.insert(repID)
                }
            }
        }
        if !relevantPersonIDs.isEmpty {
            let livePersons = data.persons.filter { relevantPersonIDs.contains($0.id) }
            let snapPersons = snapshot.persons.filter { relevantPersonIDs.contains($0.id) }
            if livePersons.count != snapPersons.count {
                return true
            }
            let livePersonsByID = Dictionary(livePersons.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let snapPersonsByID = Dictionary(snapPersons.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            if livePersonsByID != snapPersonsByID {
                return true
            }

            let liveRelations = data.personRelations.filter {
                relevantPersonIDs.contains($0.fromId) || relevantPersonIDs.contains($0.toId)
            }
            let snapRelations = snapshot.personRelations.filter {
                relevantPersonIDs.contains($0.fromId) || relevantPersonIDs.contains($0.toId)
            }
            if liveRelations.count != snapRelations.count {
                return true
            }
            let liveRelationsByID = Dictionary(liveRelations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let snapRelationsByID = Dictionary(snapRelations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            if liveRelationsByID != snapRelationsByID {
                return true
            }
        }

        return false
    }

    @discardableResult
    func pruneAuditHistory(keepingMaxEntries maxEntries: Int) -> Int {
        sealPendingAuditTransaction()
        return auditStore.pruneOldEntries(
            keepingMaxEntries: maxEntries,
            actor: operatorStore.currentActorSnapshot,
            now: nowProvider(),
            persistToDisk: shouldPersistAuditToDisk
        )
    }

    func verifyAuditIntegrity() -> AuditChainVerificationResult {
        auditStore.verifyIntegrity()
    }

    func flushPendingAudit() {
        sealPendingAuditTransaction()
        auditStore.flushDiskQueue()
    }

    func openActivityLog(
        projectID: UUID? = nil,
        entityID: UUID? = nil,
        highlightEntryID: UUID? = nil
    ) {
        sealPendingAuditTransaction()
        if let projectID, project(with: projectID) != nil, focusedProjectID != projectID {
            focusSingleCase(projectID)
        }
        activityFilterProjectID = projectID
        activityFilterEntityID = entityID
        activityHighlightEntryID = highlightEntryID
        activityNavigationToken &+= 1
        requestReturnToWorkspace = false
        requestedView = .activity
    }

    private func validateSelections() {
        ensureIndexCache()
        if let selectedNodeID, node(with: selectedNodeID) == nil { self.selectedNodeID = nil }
        if let selectedProjectID, project(with: selectedProjectID) == nil { self.selectedProjectID = nil }
        if let selectedPersonID, person(id: selectedPersonID) == nil { self.selectedPersonID = nil }
        if let pendingDeleteNodeID, node(with: pendingDeleteNodeID) == nil { self.pendingDeleteNodeID = nil }
        if let focusedProjectID, project(with: focusedProjectID) == nil { self.focusedProjectID = nil }
        if let dossierProjectID, project(with: dossierProjectID) == nil { self.dossierProjectID = nil }
        if let focusedCaseGroupID,
           !data.savedCaseGroups.contains(where: { $0.id == focusedCaseGroupID }) {
            self.focusedCaseGroupID = nil
        }
        if let editingProjectID, project(with: editingProjectID) == nil { self.editingProjectID = nil }
        if !recentProjectIDs.isEmpty {
            let filtered = recentProjectIDs.filter { project(with: $0) != nil }
            if filtered != recentProjectIDs {
                recentProjectIDs = filtered
                persistRecentProjectIDs()
            }
        }
        if !pinnedProjectIDs.isEmpty {
            let filtered = pinnedProjectIDs.filter { project(with: $0) != nil }
            if filtered != pinnedProjectIDs {
                pinnedProjectIDs = filtered
                persistPinnedProjectIDs()
            }
        }
        if !caseFilter.selectedProjectIDs.isEmpty {
            caseFilter.selectedProjectIDs = caseFilter.selectedProjectIDs.filter {
                guard let project = project(with: $0) else { return false }
                return !project.isArchived
            }
        }
        if !caseFilter.personIDs.isEmpty {
            caseFilter.personIDs = caseFilter.personIDs.filter { person(id: $0) != nil }
        }
        if !activeAlarms.isEmpty {
            activeAlarms.removeAll { alarm in
                guard let node = node(with: alarm.nodeID),
                      !node.status.isTerminal,
                      let project = project(with: node.projectID),
                      !project.isArchived else {
                    return true
                }
                return !node.reminders.contains { $0.id == alarm.ruleID && !$0.isDismissed }
            }
        }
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
        pruneInvalidRelationHistory()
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

    /// 侧栏聚焦筛选后的案件列表（未聚焦时为全部在办案件；开启显示归档或筛选「含已结归档」时包含已归档案件）。
    var scopedProjects: [Project] {
        if let fid = focusedProjectID, let focused = project(with: fid) {
            return [focused]
        }
        let now = Date()
        let calendar = Calendar.current
        if let group = activeCaseGroup {
            // 案件集默认收在办案件；显式选择「含已结归档」时允许组内归档成员进入作用域。
            let groupPool = caseFilter.statusFilter == .includingArchived
                ? data.projects
                : data.projects.filter { !$0.isArchived }
            let poolByID = Dictionary(
                groupPool.map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let groupProjects = group.projectIDs.compactMap { poolByID[$0] }
            guard caseFilter.isActive else { return groupProjects }
            return groupProjects.filter {
                projectMatchesCaseFilter($0, now: now, calendar: calendar)
            }
        }
        let baseProjects: [Project] = (showArchivedProjects || caseFilter.statusFilter == .includingArchived)
            ? data.projects
            : data.projects.filter { !$0.isArchived }
        guard caseFilter.isActive else { return baseProjects }
        return baseProjects.filter {
            projectMatchesCaseFilter($0, now: now, calendar: calendar)
        }
    }

    /// 侧栏聚焦筛选后的节点列表（供时间轴、列表与聚焦态提醒总览使用）。
    /// 当时间筛选启用且基准为「按节点期限」时，只返回命中该时间范围的节点。
    var scopedNodes: [Node] {
        let baseNodes: [Node]
        if let fid = focusedProjectID, project(with: fid) != nil {
            ensureIndexCache()
            baseNodes = nodesByProjectIDCache[fid] ?? []
        } else {
            let ids = Set(scopedProjects.map(\.id))
            baseNodes = data.nodes.filter { ids.contains($0.projectID) }
        }
        guard caseFilter.timePreset != .all,
              caseFilter.timeBasis == .nodeDeadline else {
            return baseNodes
        }
        let now = Date()
        let calendar = Calendar.current
        return baseNodes.filter {
            nodeMatchesTimeFilter($0, now: now, calendar: calendar)
        }
    }

    /// O(1) 视图作用域哈希（供甘特图 / 网络图 LayoutMemo 按 revision 键缓存）。
    /// `caseFilter` 已囊括时间预设/基准/起止日、人员集合与案件状态，任一维度变更即刻失效缓存。
    var layoutScopeHash: Int {
        var hasher = Hasher()
        hasher.combine(focusedProjectID)
        hasher.combine(focusedCaseGroupID)
        hasher.combine(showArchivedProjects)
        hasher.combine(caseFilter)
        hasher.combine(caseFilter.timePreset)
        hasher.combine(caseFilter.timeBasis)
        hasher.combine(caseFilter.customStartDate)
        hasher.combine(caseFilter.customEndDate)
        hasher.combine(caseFilter.personIDs)
        hasher.combine(caseFilter.statusFilter)
        hasher.combine(PartyRole.allCases.filter { caseFilter.partyRoles.contains($0) })
        return hasher.finalize()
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

    /// 打开指定案件的右侧卷宗概览抽屉。
    func openCaseDossier(_ projectID: UUID) {
        guard project(with: projectID) != nil else { return }
        pendingNewNodeDraft = nil
        selectedNodeID = nil
        dossierProjectID = projectID
    }

    /// 关闭右侧抽屉（新建节点草稿 / 节点详情 / 案件卷宗概览）。
    func closeInspector() {
        pendingNewNodeDraft = nil
        selectedNodeID = nil
        dossierProjectID = nil
    }

    /// 单案聚焦是更窄的临时状态，进入时清空其他多选案件。
    func focusSingleCase(_ projectID: UUID) {
        guard project(with: projectID) != nil else { return }
        clearCaseSelection()
        if !projectBelongsToActiveGroup(projectID) {
            focusedCaseGroupID = nil
        }
        focusedProjectID = projectID
        activityFilterEntityID = nil
        activityHighlightEntryID = nil
        if activityFilterProjectID != nil && activityFilterProjectID != projectID {
            activityFilterProjectID = nil
        }
        if dossierProjectID != nil {
            dossierProjectID = focusedProjectID
        }
        recordRecentProject(projectID)
    }

    func isProjectPinned(_ projectID: UUID) -> Bool {
        pinnedProjectIDs.contains(projectID)
    }

    func togglePinProject(_ projectID: UUID) {
        guard let proj = project(with: projectID) else { return }
        let isPinned: Bool
        if let index = pinnedProjectIDs.firstIndex(of: projectID) {
            pinnedProjectIDs.remove(at: index)
            isPinned = false
        } else {
            pinnedProjectIDs.append(projectID)
            isPinned = true
        }
        persistPinnedProjectIDs()
        showFeedback(
            icon: isPinned ? "pin.fill" : "pin.slash",
            tint: .accentColor,
            message: isPinned ? "已置顶「\(proj.name)」" : "已取消置顶",
            canUndo: false,
            duration: 2.5
        )
    }

    private func persistPinnedProjectIDs() {
        guard !useSeedOnly, !store.isCustomLocation else { return }
        UserDefaults.standard.set(
            pinnedProjectIDs.map(\.uuidString),
            forKey: Self.pinnedProjectIDsDefaultsKey
        )
    }

    private func recordRecentProject(_ projectID: UUID) {
        var next = recentProjectIDs.filter { $0 != projectID }
        next.insert(projectID, at: 0)
        if next.count > 8 {
            next = Array(next.prefix(8))
        }
        if next != recentProjectIDs {
            recentProjectIDs = next
            persistRecentProjectIDs()
        }
    }

    private func persistRecentProjectIDs() {
        guard !useSeedOnly, !store.isCustomLocation else { return }
        UserDefaults.standard.set(
            recentProjectIDs.map(\.uuidString),
            forKey: Self.recentProjectIDsDefaultsKey
        )
    }

    private func projectBelongsToActiveGroup(_ projectID: UUID) -> Bool {
        activeCaseGroup?.projectIDs.contains(projectID) == true
    }

    /// 离开案件作用域：清空单案聚焦、案件集与多选批次，保留关键词等筛选条件。
    func clearCaseFocus() {
        focusedProjectID = nil
        focusedCaseGroupID = nil
        activityFilterProjectID = nil
        activityFilterEntityID = nil
        activityHighlightEntryID = nil
        clearCaseSelection()
        if dossierProjectID != nil {
            dossierProjectID = focusedProjectID
        }
    }

    /// 将当前多选批次保存为可复用的案件集，并立即进入该案件集导航。
    @discardableResult
    func saveCaseSelectionGroup(name: String) -> SavedCaseGroup? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let selected = caseFilter.selectedProjectIDs
        let orderedIDs = data.projects
            .filter { selected.contains($0.id) && !$0.isArchived }
            .map(\.id)
        guard !orderedIDs.isEmpty else { return nil }

        return createCaseGroup(name: trimmed, projectIDs: orderedIDs)
    }

    /// 直接创建包含指定案件的案件集并进入导航。
    @discardableResult
    func createCaseGroup(name: String, projectIDs: [UUID]) -> SavedCaseGroup? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var seen = Set<UUID>()
        let validIDs = projectIDs.filter { project(with: $0) != nil && seen.insert($0).inserted }
        guard !validIDs.isEmpty else { return nil }

        let group = SavedCaseGroup(name: trimmed, projectIDs: validIDs)
        performAuditedMutation(source: .saveCaseGroup) {
            data.savedCaseGroups.append(group)
            focusedCaseGroupID = nil
            save()
        }
        applyCaseGroup(group.id)
        showFeedback(
            icon: "square.stack.3d.up.fill",
            tint: Color.accentColor,
            message: "已保存案件集「\(trimmed)」",
            canUndo: true
        )
        return group
    }

    @discardableResult
    func renameCaseGroup(_ groupID: UUID, newName: String) -> Bool {
        guard let trimmed = newName.trimmedNonEmpty,
              let index = data.savedCaseGroups.firstIndex(where: { $0.id == groupID }) else {
            return false
        }
        guard data.savedCaseGroups[index].name != trimmed else { return true }
        performAuditedMutation(
            source: .saveCaseGroup,
            summaryHint: "重命名案件集「\(trimmed)」"
        ) {
            data.savedCaseGroups[index].name = trimmed
            save()
        }
        showFeedback(
            icon: "pencil",
            tint: Color.accentColor,
            message: "已重命名案件集「\(trimmed)」",
            canUndo: true
        )
        return true
    }

    func updateCaseGroupMembers(_ groupID: UUID, projectIDs: [UUID]) {
        guard let index = data.savedCaseGroups.firstIndex(where: { $0.id == groupID }) else { return }
        var seen = Set<UUID>()
        let deduped = projectIDs.filter { project(with: $0) != nil && seen.insert($0).inserted }
        guard data.savedCaseGroups[index].projectIDs != deduped else { return }
        let groupName = data.savedCaseGroups[index].name
        performAuditedMutation(
            source: .saveCaseGroup,
            summaryHint: "更新案件集「\(groupName)」成员"
        ) {
            data.savedCaseGroups[index].projectIDs = deduped
            if focusedCaseGroupID == groupID,
               let focusedID = focusedProjectID,
               !deduped.contains(focusedID) {
                focusedProjectID = nil
                if dossierProjectID == focusedID {
                    dossierProjectID = nil
                }
            }
            if focusedCaseGroupID == groupID {
                caseFilter.selectedProjectIDs = caseFilter.selectedProjectIDs.intersection(Set(deduped))
            }
            save()
        }
        showFeedback(
            icon: "square.stack.3d.up.fill",
            tint: Color.accentColor,
            message: "已更新案件集「\(groupName)」",
            canUndo: true
        )
    }

    func addProjectToCaseGroup(_ projectID: UUID, groupID: UUID) {
        guard project(with: projectID) != nil,
              let index = data.savedCaseGroups.firstIndex(where: { $0.id == groupID }) else {
            return
        }
        let groupName = data.savedCaseGroups[index].name
        guard !data.savedCaseGroups[index].projectIDs.contains(projectID) else {
            showFeedback(
                icon: "checkmark.circle",
                tint: .secondary,
                message: "已在案件集「\(groupName)」中",
                canUndo: false,
                duration: 2.0
            )
            return
        }
        performAuditedMutation(
            source: .saveCaseGroup,
            summaryHint: "将案件加入「\(groupName)」"
        ) {
            data.savedCaseGroups[index].projectIDs.append(projectID)
            save()
        }
        showFeedback(
            icon: "folder.badge.plus",
            tint: Color.accentColor,
            message: "已加入案件集「\(groupName)」",
            canUndo: true
        )
    }

    func removeProjectFromCaseGroup(_ projectID: UUID, groupID: UUID) {
        guard let index = data.savedCaseGroups.firstIndex(where: { $0.id == groupID }),
              data.savedCaseGroups[index].projectIDs.contains(projectID) else {
            return
        }
        let groupName = data.savedCaseGroups[index].name
        performAuditedMutation(
            source: .saveCaseGroup,
            summaryHint: "将案件移出「\(groupName)」"
        ) {
            data.savedCaseGroups[index].projectIDs.removeAll { $0 == projectID }
            if focusedCaseGroupID == groupID, focusedProjectID == projectID {
                focusedProjectID = nil
                if dossierProjectID == projectID {
                    dossierProjectID = nil
                }
            }
            caseFilter.selectedProjectIDs.remove(projectID)
            save()
        }
        showFeedback(
            icon: "folder.badge.minus",
            tint: Color.secondary,
            message: "已从案件集移出",
            canUndo: true
        )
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
        activityFilterProjectID = nil
        activityFilterEntityID = nil
        activityHighlightEntryID = nil
        // 进入案件集即重置范围：残留的 relationFocus 会指向组外案件/节点。
        relationFocus = nil
        caseFilter = SidebarCaseFilter()
    }

    func deleteCaseGroup(_ groupID: UUID) {
        guard let group = data.savedCaseGroups.first(where: { $0.id == groupID }) else {
            return
        }
        performAuditedMutation(source: .deleteCaseGroup) {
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
        showFeedback(
            icon: "trash",
            tint: Color.red,
            message: "已删除案件集「\(group.name)」",
            canUndo: true
        )
    }

    static let canonicalStageCategories: [String] = [
        "诉前保全", "诉前调解", "一审", "二审", "再审", "仲裁", "执行", "破产债权申报", "信访/其他",
    ]

    /// 判断案件是否命中指定阶段筛选类目（结构化 `proceedings` 与遗留文本统一口径，避免破产债权申报重复出签）。
    func project(_ project: Project, matchesStageFilter stage: String) -> Bool {
        if !project.proceedings.isEmpty {
            let stages = project.proceedings.map(\.stage)
            switch stage {
            case "诉前保全":
                return stages.contains(.preLitigationPreservation)
            case "诉前调解", "诉前调":
                return stages.contains(.preLitigationMediation)
            case "一审":
                return stages.contains(.firstInstance)
            case "二审":
                return stages.contains(.secondInstance)
            case "再审":
                return stages.contains(.retrial)
            case "仲裁":
                return stages.contains { $0 == .arbitration || $0 == .laborArbitration }
            case "执行":
                return stages.contains {
                    $0 == .firstExecution || $0 == .resumedExecution || $0 == .executionObjection
                }
            case "破产债权申报", "破产", "债权申报":
                return stages.contains(.bankruptcyClaim)
            case "信访/其他":
                return stages.contains(.petitionOrOther)
            default:
                return stages.contains { $0.label.localizedCaseInsensitiveContains(stage) }
            }
        }
        guard let raw = project.ledgerCaseStage?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return false
        }
        switch stage {
        case "破产债权申报":
            return raw.localizedCaseInsensitiveContains("破产")
                || raw.localizedCaseInsensitiveContains("债权申报")
        case "诉前调解":
            return raw.localizedCaseInsensitiveContains("诉前调")
                || raw.localizedCaseInsensitiveContains("诉调")
                || raw.localizedCaseInsensitiveContains("先行调解")
        default:
            return raw.localizedCaseInsensitiveContains(stage)
        }
    }

    /// 阶段筛选菜单：按案件阶段关键词统计在办案件。
    func availableCaseStages(in projects: [Project]? = nil) -> [(stage: String, count: Int)] {
        let pool = projects ?? activeProjects
        var counts: [(stage: String, count: Int)] = []
        for stage in Self.canonicalStageCategories {
            let count = pool.filter { project in
                self.project(project, matchesStageFilter: stage)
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

    /// 业务/工程项目筛选菜单：按 `businessProject` 统计在办案件数量。
    func availableBusinessProjects(in projects: [Project]? = nil) -> [(name: String, count: Int)] {
        let pool = projects ?? activeProjects
        var counts: [String: Int] = [:]
        for project in pool {
            if let name = project.businessProject.trimmedNonEmpty {
                counts[name, default: 0] += 1
            }
        }
        return counts
            .map { (name: $0.key, count: $0.value) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.name < rhs.name
            }
    }

    /// 生成下一个可用档案号（`YYYYMMNNN`，当月最小未用 `>= 1` 序号）。
    func nextArchiveNumber(now: Date = Date(), calendar: Calendar = .current) -> String {
        let existing = Set(data.projects.compactMap { $0.archiveNumber.trimmedNonEmpty ?? $0.ledgerArchiveNumber })
        return ArchiveNumberGenerator.nextArchiveNumber(existing: existing, now: now, calendar: calendar)
    }

    /// 检查候选档案号是否未被其他案件占用；空/纯空白视为可用（不强制填档案号）。
    func isArchiveNumberAvailable(_ candidate: String, excludingProjectID: UUID? = nil) -> Bool {
        guard let normalized = candidate.trimmedNonEmpty else { return true }
        return !data.projects.contains { project in
            if let excludingProjectID, project.id == excludingProjectID { return false }
            let existing = project.archiveNumber.trimmedNonEmpty ?? project.ledgerArchiveNumber
            return existing == normalized
        }
    }

    /// 判断单个节点是否命中当前时间筛选条件。
    func nodeMatchesTimeFilter(
        _ node: Node,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Bool {
        switch caseFilter.timePreset {
        case .all:
            return true
        case .overdue:
            return node.isOverdue(relativeTo: now, calendar: calendar)
        case .next7Days, .thisMonth, .thisQuarter, .thisYear, .custom:
            if caseFilter.timePreset == .custom,
               caseFilter.customStartDate == nil,
               caseFilter.customEndDate == nil {
                return true
            }
            let range = caseFilter.dateRange(now: now, calendar: calendar)
            let rangeStart = range.start ?? .distantPast
            let rangeEnd = range.end ?? .distantFuture
            let rawEnd = max(node.start, node.end)
            let nodeStart = node.includesTime ? node.start : calendar.startOfDay(for: node.start)
            let nodeEnd = node.includesTime ? rawEnd : calendar.startOfDay(for: rawEnd)
            return nodeStart <= rangeEnd && nodeEnd >= rangeStart
        }
    }

    /// 侧栏与右侧视图共用的唯一案件匹配实现。
    func projectMatchesCaseFilter(
        _ project: Project,
        applyingSelection: Bool = true,
        applyingStatus: Bool = true,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Bool {
        if applyingStatus {
            switch caseFilter.statusFilter {
            case .allActive:
                guard !project.isArchived else { return false }
            case .activeOnly:
                guard project.caseStatus == .active else { return false }
            case .monitoringOnly:
                guard project.caseStatus == .monitoring else { return false }
            case .includingArchived:
                break
            }
        }

        guard caseFilter.isActive else { return true }
        ensureIndexCache()

        if applyingSelection, !caseFilter.selectedProjectIDs.isEmpty {
            guard caseFilter.selectedProjectIDs.contains(project.id) else { return false }
        }

        if !caseFilter.personIDs.isEmpty {
            let matchesParty = project.parties.contains { caseFilter.personIDs.contains($0.personId) }
            let matchesHandler = project.handlers.contains { caseFilter.personIDs.contains($0.personId) }
            guard matchesParty || matchesHandler else { return false }
        }

        if !caseFilter.partyRoles.isEmpty {
            if let role = project.effectivePartyRole, caseFilter.partyRoles.contains(role) {
                // matched
            } else {
                return false
            }
        }

        if caseFilter.timePreset != .all {
            switch caseFilter.timeBasis {
            case .nodeDeadline:
                let projectNodes = nodesByProjectIDCache[project.id] ?? []
                guard projectNodes.contains(where: {
                    nodeMatchesTimeFilter($0, now: now, calendar: calendar)
                }) else { return false }
            case .registrationDate:
                guard let regDate = project.registrationDate else { return false }
                if caseFilter.timePreset != .custom
                    || caseFilter.customStartDate != nil
                    || caseFilter.customEndDate != nil {
                    let range = caseFilter.dateRange(now: now, calendar: calendar)
                    if let start = range.start, regDate < start { return false }
                    if let end = range.end, regDate > end { return false }
                }
            }
        }

        if let unit = caseFilter.unit {
            let displayUnit = project.ledgerRegistrationUnit?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let baseUnit = project.registrationUnit?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let unitKey = displayUnit.isEmpty ? SidebarCaseFilter.unassignedUnitKey : displayUnit
            guard unitKey == unit || (!baseUnit.isEmpty && baseUnit == unit) else { return false }
        }

        if let businessProject = caseFilter.businessProject {
            let projectBiz = project.businessProject.trimmedNonEmpty ?? ""
            guard projectBiz == businessProject else { return false }
        }

        if let stage = caseFilter.stage {
            guard self.project(project, matchesStageFilter: stage) else { return false }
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
        let directFields: [String?] = [
            project.name, project.caseNumber, project.court,
            project.archiveNumber, project.ledgerArchiveNumber,
            project.businessProject,
            project.registrationUnit, project.ledgerRegistrationUnit,
            project.causeOfAction, project.ledgerCauseOfAction,
            project.caseSummary, project.ledgerCaseSummary,
            project.extraNote, project.ledgerExtraNote,
            project.effectiveStageLabel, project.ledgerCaseStage,
            project.ledgerProjectContact, project.ledgerLawyerContact,
        ]
        if directFields.contains(where: matches) { return true }
        if project.allCaseNumbers.contains(where: { $0.localizedCaseInsensitiveContains(query) }) { return true }
        if project.allCourts.contains(where: { $0.localizedCaseInsensitiveContains(query) }) { return true }
        if project.riskHighlights.contains(where: { $0.localizedCaseInsensitiveContains(query) }) { return true }
        for proceeding in project.proceedings {
            if proceeding.stage.label.localizedCaseInsensitiveContains(query)
                || matches(proceeding.note) {
                return true
            }
        }
        for reference in project.parties {
            if let person = personByIDCache[reference.personId], person.matches(query: query) { return true }
            if matches(reference.role?.label) || matches(reference.side?.label) { return true }
        }
        for handler in project.handlers {
            if let person = personByIDCache[handler.personId], person.matches(query: query) { return true }
            if handler.role.label.localizedCaseInsensitiveContains(query) || matches(handler.note) { return true }
        }
        if project.parties.isEmpty,
           [project.clientName, project.partyRole?.label, project.partySide?.label].contains(where: matches) {
            return true
        }
        return false
    }

    /// 将关系图谱聚焦到指定节点、案件或人员，记录历史栈并请求切换到关系图谱视图。
    func focusInRelationGraph(_ focus: RelationFocus) {
        if let current = relationFocus, current != focus, isValidRelationFocus(current) {
            if relationBackStack.last != current {
                relationBackStack.append(current)
            }
            if relationBackStack.count > Self.relationHistoryLimit {
                relationBackStack.removeFirst(relationBackStack.count - Self.relationHistoryLimit)
            }
        }
        if relationFocus != focus {
            relationForwardStack.removeAll()
        }
        relationFocus = focus
        if case .node(let id) = focus {
            selectedNodeID = id
        }
        requestReturnToWorkspace = false
        requestedView = .relation
    }

    /// 关系图谱后退到上一个图谱中心（⌘[）。
    func navigateRelationBack() {
        pruneInvalidRelationHistory()
        guard let target = relationBackStack.popLast() else { return }
        if let current = relationFocus, current != target, isValidRelationFocus(current) {
            if relationForwardStack.last != current {
                relationForwardStack.append(current)
            }
            if relationForwardStack.count > Self.relationHistoryLimit {
                relationForwardStack.removeFirst(relationForwardStack.count - Self.relationHistoryLimit)
            }
        }
        relationFocus = target
        if case .node(let id) = target {
            selectedNodeID = id
        }
        requestReturnToWorkspace = false
        requestedView = .relation
    }

    /// 关系图谱前进到下一个图谱中心（⌘]）。
    func navigateRelationForward() {
        pruneInvalidRelationHistory()
        guard let target = relationForwardStack.popLast() else { return }
        if let current = relationFocus, current != target, isValidRelationFocus(current) {
            if relationBackStack.last != current {
                relationBackStack.append(current)
            }
            if relationBackStack.count > Self.relationHistoryLimit {
                relationBackStack.removeFirst(relationBackStack.count - Self.relationHistoryLimit)
            }
        }
        relationFocus = target
        if case .node(let id) = target {
            selectedNodeID = id
        }
        requestReturnToWorkspace = false
        requestedView = .relation
    }

    /// 分发画布标准视口缩放/居中命令。
    func triggerCanvasCommand(_ command: CanvasViewportCommand) {
        lastCanvasCommand = command
        canvasCommandToken &+= 1
    }

    private func isValidRelationFocus(_ focus: RelationFocus) -> Bool {
        switch focus {
        case .node(let id):
            return node(with: id) != nil
        case .project(let id):
            return project(with: id) != nil
        case .person(let id):
            return person(id: id) != nil
        }
    }

    private func pruneInvalidRelationHistory() {
        if !relationBackStack.isEmpty {
            relationBackStack = Self.deduplicatingAdjacentHistory(
                relationBackStack.filter { isValidRelationFocus($0) }
            )
            if let relationFocus {
                while relationBackStack.last == relationFocus {
                    relationBackStack.removeLast()
                }
            }
        }
        if !relationForwardStack.isEmpty {
            relationForwardStack = Self.deduplicatingAdjacentHistory(
                relationForwardStack.filter { isValidRelationFocus($0) }
            )
            if let relationFocus {
                while relationForwardStack.last == relationFocus {
                    relationForwardStack.removeLast()
                }
            }
        }
    }

    private static func deduplicatingAdjacentHistory(_ stack: [RelationFocus]) -> [RelationFocus] {
        var result: [RelationFocus] = []
        result.reserveCapacity(stack.count)
        for item in stack where result.last != item {
            result.append(item)
        }
        return result
    }

    /// 从人员库/提醒总览跳转到人员视角关系图谱。
    func focusPersonInRelationGraph(_ personID: UUID) {
        guard person(id: personID) != nil else { return }
        focusInRelationGraph(.person(personID))
    }

    /// 跳转到人员库并选中指定人员（⌘K 人员命中与关系行点击共用）。
    func openPerson(_ personID: UUID) {
        guard person(id: personID) != nil else { return }
        selectedPersonID = personID
        requestReturnToWorkspace = false
        requestedView = .persons
    }

    /// 按指定人员全局筛选全部案件（清空单案/案件集/多选聚焦与旧筛选条件；若仅关联归档案件则自动包含已归档）。
    func filterByPerson(_ personID: UUID, switchToWorkspace: Bool = true) {
        guard person(id: personID) != nil else { return }
        focusedProjectID = nil
        focusedCaseGroupID = nil
        var next = SidebarCaseFilter()
        next.personIDs = [personID]
        var hasActiveMatch = false
        var hasArchivedMatch = false
        for project in data.projects {
            let matches = project.parties.contains { $0.personId == personID }
                || project.handlers.contains { $0.personId == personID }
            guard matches else { continue }
            if project.isArchived {
                hasArchivedMatch = true
            } else {
                hasActiveMatch = true
                break
            }
        }
        if !hasActiveMatch && hasArchivedMatch {
            next.statusFilter = .includingArchived
        }
        caseFilter = next
        if switchToWorkspace {
            requestReturnToWorkspace = true
            requestedView = .network
        }
    }

    /// 菜单 ⌘⌥I：请求切换右侧详情/卷宗抽屉显隐。
    func requestToggleInspector() {
        toggleInspectorTrigger &+= 1
    }

    /// 网络图专用作用域：单案聚焦时保留该案件全部节点以及与它有直接跨案连线的对端节点，
    /// 确保查看单个案件时跨案交集关系依然完整可见。
    func networkScope() -> (projects: [Project], nodes: [Node]) {
        guard let fid = focusedProjectID, let focused = project(with: fid) else {
            return (scopedProjects, scopedNodes)
        }
        ensureIndexCache()
        let ownNodes = nodesByProjectIDCache[fid] ?? []
        var ownIDs = Set<UUID>()
        ownIDs.reserveCapacity(ownNodes.count)
        for node in ownNodes { ownIDs.insert(node.id) }

        var partnerNodeIDs: Set<UUID> = []
        for node in ownNodes {
            for link in linksByNodeIDCache[node.id] ?? [] {
                if ownIDs.contains(link.sourceNodeID) && !ownIDs.contains(link.targetNodeID) {
                    partnerNodeIDs.insert(link.targetNodeID)
                } else if ownIDs.contains(link.targetNodeID) && !ownIDs.contains(link.sourceNodeID) {
                    partnerNodeIDs.insert(link.sourceNodeID)
                }
            }
        }
        guard !partnerNodeIDs.isEmpty else {
            return ([focused], ownNodes)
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

    /// 返回指定案件下设置了收付方向（`paymentDirection != nil`）的款项节点数量。
    func paymentDirectionNodeCount(in projectID: UUID) -> Int {
        ensureIndexCache()
        return (nodesByProjectIDCache[projectID] ?? []).reduce(0) { count, node in
            count + (node.paymentDirection != nil ? 1 : 0)
        }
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
        var participationsByPersonID: [UUID: [(project: Project, reference: PartyReference)]] = [:]
        participationsByPersonID.reserveCapacity(data.persons.count)
        var handlerParticipationsByPersonID: [UUID: [(project: Project, handler: CaseHandlerReference)]] = [:]
        for project in data.projects {
            projectByID[project.id] = project
            if project.parties.count <= 1 {
                if let reference = project.parties.first {
                    referenceCountByPersonID[reference.personId, default: 0] += 1
                    participationsByPersonID[reference.personId, default: []].append((project, reference))
                }
            } else {
                var seenInProject: Set<UUID> = []
                for reference in project.parties {
                    referenceCountByPersonID[reference.personId, default: 0] += 1
                    if seenInProject.insert(reference.personId).inserted {
                        participationsByPersonID[reference.personId, default: []].append((project, reference))
                    }
                }
            }
            if !project.handlers.isEmpty {
                var seenHandlersInProject: Set<UUID> = []
                for handler in project.handlers {
                    referenceCountByPersonID[handler.personId, default: 0] += 1
                    if seenHandlersInProject.insert(handler.personId).inserted {
                        handlerParticipationsByPersonID[handler.personId, default: []].append((project, handler))
                    }
                }
            }
        }

        var personByID: [UUID: Person] = [:]
        personByID.reserveCapacity(data.persons.count)
        var personNameMap: [UUID: String] = [:]
        personNameMap.reserveCapacity(data.persons.count)
        for person in data.persons {
            if personByID[person.id] == nil {
                personByID[person.id] = person
                personNameMap[person.id] = person.name
            }
        }

        var linksByNodeID: [UUID: [NodeLink]] = [:]
        linksByNodeID.reserveCapacity(data.nodes.count)
        var conflictLinkPairs: Set<OrderedNodePair> = []
        var conflictLinkNodeIDs: Set<UUID> = []
        for link in data.links {
            linksByNodeID[link.sourceNodeID, default: []].append(link)
            linksByNodeID[link.targetNodeID, default: []].append(link)
            adjacency[link.sourceNodeID, default: []].append(link.targetNodeID)
            adjacency[link.targetNodeID, default: []].append(link.sourceNodeID)
            if link.kind == .conflict {
                conflictLinkPairs.insert(OrderedNodePair(link.sourceNodeID, link.targetNodeID))
                conflictLinkNodeIDs.insert(link.sourceNodeID)
                conflictLinkNodeIDs.insert(link.targetNodeID)
            }
        }

        nodeByIDCache = nodeByID
        projectByIDCache = projectByID
        personByIDCache = personByID
        personNameMapCache = personNameMap
        linksByNodeIDCache = linksByNodeID
        childrenByParentIDCache = childrenByParentID
        referenceCountByPersonIDCache = referenceCountByPersonID
        participationsByPersonIDCache = participationsByPersonID
        handlerParticipationsByPersonIDCache = handlerParticipationsByPersonID
        adjacencyCache = adjacency
        nodesByProjectIDCache = nodesByProjectID
        conflictLinkPairsCache = conflictLinkPairs
        conflictLinkNodeIDsCache = conflictLinkNodeIDs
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

    /// 是否允许建立从 `sourceID` 到 `targetID`、类型为 `kind` 的关联：
    /// 禁止自连、禁止完全重复 `(source, target, kind)`；仅当 `kind.enforcesAcyclic` 时校验无环。
    func canLink(
        from sourceID: UUID,
        to targetID: UUID,
        kind: LinkKind,
        ignoringLinkID: UUID? = nil
    ) -> Bool {
        guard sourceID != targetID else { return false }
        ensureIndexCache()
        let duplicate = (linksByNodeIDCache[sourceID] ?? []).contains {
            $0.id != ignoringLinkID
                && $0.sourceNodeID == sourceID
                && $0.targetNodeID == targetID
                && $0.kind == kind
        }
        guard !duplicate else { return false }
        guard kind.enforcesAcyclic else { return true }

        return !wouldCreateDependencyCycle(from: sourceID, to: targetID, ignoringLinkID: ignoringLinkID)
    }

    private func wouldCreateDependencyCycle(from sourceID: UUID, to targetID: UUID, ignoringLinkID: UUID?) -> Bool {
        // 若从 targetID 沿现有 .dependency 有向边与父子边（parent -> child）能到达 sourceID，则新增 sourceID -> targetID 会成环。
        ensureIndexCache()
        var visited: Set<UUID> = []
        var stack = [targetID]
        while let current = stack.popLast() {
            if current == sourceID { return true }
            guard visited.insert(current).inserted else { continue }
            for link in linksByNodeIDCache[current] ?? []
            where link.sourceNodeID == current && link.id != ignoringLinkID && link.kind == .dependency {
                stack.append(link.targetNodeID)
            }
            for child in childrenByParentIDCache[current] ?? [] {
                stack.append(child.id)
            }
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

    /// 自动排期冲突检测：预索引冲突边 + 整数日桶 + 零 String 比较，按 `(dataRevision, showArchivedProjects, dayBucket)` 缓存。
    func scheduleConflicts(calendar: Calendar = .current) -> [ScheduleConflict] {
        let dayBucket = CalendarDayIndex.dayOrdinal(for: Date(), calendar: calendar)
        if scheduleConflictCacheRevision == dataRevision,
           scheduleConflictCacheShowArchived == showArchivedProjects,
           scheduleConflictCacheDayBucket == dayBucket,
           scheduleConflictCacheCalendar == calendar {
            return scheduleConflictCacheValue
        }

        let computed = computeScheduleConflicts(calendar: calendar)
        scheduleConflictCacheRevision = dataRevision
        scheduleConflictCacheShowArchived = showArchivedProjects
        scheduleConflictCacheDayBucket = dayBucket
        scheduleConflictCacheCalendar = calendar
        scheduleConflictCacheValue = computed
        return computed
    }

    private func computeScheduleConflicts(calendar: Calendar) -> [ScheduleConflict] {
        ensureIndexCache()

        @inline(__always)
        func uuidKey(_ id: UUID) -> (UInt64, UInt64) {
            let b = id.uuid
            let hi = (UInt64(b.0) << 56) | (UInt64(b.1) << 48) | (UInt64(b.2) << 40) | (UInt64(b.3) << 32)
                | (UInt64(b.4) << 24) | (UInt64(b.5) << 16) | (UInt64(b.6) << 8) | UInt64(b.7)
            let lo = (UInt64(b.8) << 56) | (UInt64(b.9) << 48) | (UInt64(b.10) << 40) | (UInt64(b.11) << 32)
                | (UInt64(b.12) << 24) | (UInt64(b.13) << 16) | (UInt64(b.14) << 8) | UInt64(b.15)
            return (hi, lo)
        }

        struct ConflictCandidate {
            let id: UUID
            let keyHi: UInt64
            let keyLo: UInt64
            let projectID: UUID
            let endTime: TimeInterval
            let includesTime: Bool
            let isStatutory: Bool
        }

        var candidates: [ConflictCandidate] = []
        candidates.reserveCapacity(data.nodes.count)
        var minEnd = Date.distantFuture
        var maxEnd = Date.distantPast
        for node in data.nodes where !node.status.isTerminal {
            guard let project = projectByIDCache[node.projectID],
                  showArchivedProjects || !project.isArchived else { continue }
            let key = uuidKey(node.id)
            candidates.append(ConflictCandidate(
                id: node.id,
                keyHi: key.0,
                keyLo: key.1,
                projectID: node.projectID,
                endTime: node.end.timeIntervalSinceReferenceDate,
                includesTime: node.includesTime,
                isStatutory: node.deadlineKind == .statutory
            ))
            if node.end < minEnd { minEnd = node.end }
            if node.end > maxEnd { maxEnd = node.end }
        }
        guard candidates.count > 1 else { return [] }

        let dayIndex = CalendarDayIndex(
            calendar: calendar,
            origin: calendar.startOfDay(for: minEnd),
            spanMin: minEnd,
            spanMax: maxEnd
        )

        // 单节点日只记单个下标，零数组分配；只有同日 ≥2 个节点时才建碰撞桶。
        var firstByDay: [Int64: Int] = [:]
        firstByDay.reserveCapacity(candidates.count)
        var multiBuckets: [Int64: [Int]] = [:]
        for idx in 0..<candidates.count {
            let day = dayIndex.unixDay(for: Date(timeIntervalSinceReferenceDate: candidates[idx].endTime))
            if let existing = firstByDay[day] {
                if existing >= 0 {
                    multiBuckets[day] = [existing, idx]
                    firstByDay[day] = -1
                } else {
                    multiBuckets[day]!.append(idx)
                }
            } else {
                firstByDay[day] = idx
            }
        }
        guard !multiBuckets.isEmpty else { return [] }

        // 只对进入多节点碰撞桶的候选节点分配稠密 UUID 序秩，使 RawConflict 排序零间接寻址。
        var collidingCandidates: [Int] = []
        for (_, indices) in multiBuckets {
            collidingCandidates.append(contentsOf: indices)
        }
        collidingCandidates.sort { lhsIdx, rhsIdx in
            let lhs = candidates[lhsIdx]
            let rhs = candidates[rhsIdx]
            if lhs.keyHi != rhs.keyHi { return lhs.keyHi < rhs.keyHi }
            return lhs.keyLo < rhs.keyLo
        }
        var uuidRankByCandidate = [UInt32](repeating: 0, count: candidates.count)
        for (rank, candIdx) in collidingCandidates.enumerated() {
            uuidRankByCandidate[candIdx] = UInt32(rank)
        }

        struct RawConflict {
            let severityRaw: UInt8
            let conflictDateTime: TimeInterval
            let pairRankKey: UInt64
            let minIdx: Int32
            let maxIdx: Int32
            let nodeAIdx: Int32
            let nodeBIdx: Int32
            let gapMinutes: Int16
            let flags: UInt8 // bit 0: bothStatutory, bit 1: hasLink
        }

        let conflictLinkPairs = conflictLinkPairsCache
        let conflictLinkNodeIDs = conflictLinkNodeIDsCache
        let hasAnyConflictLinks = !conflictLinkPairs.isEmpty
        var rawConflicts: [RawConflict] = []

        for (_, indices) in multiBuckets {
            let ordered = indices.sorted { lhsIdx, rhsIdx in
                let lhs = candidates[lhsIdx]
                let rhs = candidates[rhsIdx]
                if lhs.endTime != rhs.endTime { return lhs.endTime < rhs.endTime }
                return uuidRankByCandidate[lhsIdx] < uuidRankByCandidate[rhsIdx]
            }
            var cachedDayStartTime: TimeInterval?
            let count = ordered.count
            var nodeHasLink = [Bool](repeating: false, count: count)
            if hasAnyConflictLinks {
                for i in 0..<count where conflictLinkNodeIDs.contains(candidates[ordered[i]].id) {
                    nodeHasLink[i] = true
                }
            }

            let maxPairs = count * (count - 1) / 2
            if rawConflicts.capacity < rawConflicts.count + maxPairs {
                rawConflicts.reserveCapacity(rawConflicts.count + maxPairs)
            }

            for firstPos in 0..<(count - 1) {
                let firstIdx = ordered[firstPos]
                let first = candidates[firstIdx]
                let firstRank = uuidRankByCandidate[firstIdx]
                let firstEligibleWarning = first.isStatutory || first.includesTime
                let firstHasLink = nodeHasLink[firstPos]

                for secondPos in (firstPos + 1)..<count {
                    let secondIdx = ordered[secondPos]
                    let second = candidates[secondIdx]
                    let severityRaw: UInt8
                    let gapMinutes: Int16
                    var flags: UInt8 = 0

                    if first.includesTime && second.includesTime {
                        let gap = abs(second.endTime - first.endTime)
                        if gap <= 7_200 {
                            severityRaw = 0
                            gapMinutes = Int16(round(gap / 60))
                        } else if first.projectID != second.projectID {
                            severityRaw = 1
                            gapMinutes = -1
                            if first.isStatutory && second.isStatutory { flags |= 1 }
                        } else {
                            continue
                        }
                    } else if firstEligibleWarning,
                              first.projectID != second.projectID,
                              (second.isStatutory || second.includesTime) {
                        severityRaw = 1
                        gapMinutes = -1
                        if first.isStatutory && second.isStatutory { flags |= 1 }
                    } else {
                        continue
                    }

                    let secondRank = uuidRankByCandidate[secondIdx]
                    let firstSmaller = firstRank < secondRank
                    let minIdx = Int32(firstSmaller ? firstIdx : secondIdx)
                    let maxIdx = Int32(firstSmaller ? secondIdx : firstIdx)
                    let minRank = firstSmaller ? firstRank : secondRank
                    let maxRank = firstSmaller ? secondRank : firstRank
                    let pairRankKey = (UInt64(minRank) << 32) | UInt64(maxRank)

                    let conflictDateTime: TimeInterval
                    if first.includesTime {
                        conflictDateTime = first.endTime
                    } else {
                        if cachedDayStartTime == nil {
                            cachedDayStartTime = calendar
                                .startOfDay(for: Date(timeIntervalSinceReferenceDate: first.endTime))
                                .timeIntervalSinceReferenceDate
                        }
                        conflictDateTime = cachedDayStartTime!
                    }
                    if firstHasLink && nodeHasLink[secondPos] {
                        let pair = OrderedNodePair(first.id, second.id)
                        if conflictLinkPairs.contains(pair) {
                            flags |= 2
                        }
                    }
                    rawConflicts.append(RawConflict(
                        severityRaw: severityRaw,
                        conflictDateTime: conflictDateTime,
                        pairRankKey: pairRankKey,
                        minIdx: minIdx,
                        maxIdx: maxIdx,
                        nodeAIdx: Int32(firstIdx),
                        nodeBIdx: Int32(secondIdx),
                        gapMinutes: gapMinutes,
                        flags: flags
                    ))
                }
            }
        }

        guard !rawConflicts.isEmpty else { return [] }
        rawConflicts.sort { lhs, rhs in
            if lhs.severityRaw != rhs.severityRaw { return lhs.severityRaw < rhs.severityRaw }
            if lhs.conflictDateTime != rhs.conflictDateTime { return lhs.conflictDateTime < rhs.conflictDateTime }
            return lhs.pairRankKey < rhs.pairRankKey
        }

        // 只为真正参与冲突的节点一次性预格式化 36 字节 ASCII UUID
        var hexSlotByCandidate = [Int32](repeating: -1, count: candidates.count)
        var uniqueColliding: [Int] = []
        uniqueColliding.reserveCapacity(collidingCandidates.count)
        for item in rawConflicts {
            let a = Int(item.minIdx)
            if hexSlotByCandidate[a] < 0 {
                hexSlotByCandidate[a] = Int32(uniqueColliding.count)
                uniqueColliding.append(a)
            }
            let b = Int(item.maxIdx)
            if hexSlotByCandidate[b] < 0 {
                hexSlotByCandidate[b] = Int32(uniqueColliding.count)
                uniqueColliding.append(b)
            }
        }
        var hexTable = [UInt8](repeating: 0, count: uniqueColliding.count * 36)
        hexTable.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            for (slot, candIdx) in uniqueColliding.enumerated() {
                Self.writeUUIDHex(candidates[candIdx].id, to: base + slot * 36)
            }
        }

        var result: [ScheduleConflict] = []
        result.reserveCapacity(rawConflicts.count)
        let timedReasons = Self.timedConflictReasons
        hexTable.withUnsafeBufferPointer { hexBuf in
            let hexBase = hexBuf.baseAddress!
            for item in rawConflicts {
                let slotA = Int(hexSlotByCandidate[Int(item.minIdx)]) * 36
                let slotB = Int(hexSlotByCandidate[Int(item.maxIdx)]) * 36
                let idString = String(unsafeUninitializedCapacity: 73) { dst in
                    let p = dst.baseAddress!
                    p.initialize(from: hexBase + slotA, count: 36)
                    p[36] = 0x2D
                    (p + 37).initialize(from: hexBase + slotB, count: 36)
                    return 73
                }
                let severity: ConflictSeverity = item.severityRaw == 0 ? .critical : .warning
                let reason: String
                if item.severityRaw == 0 {
                    let mins = Int(item.gapMinutes)
                    reason = (0...120).contains(mins)
                        ? timedReasons[mins]
                        : "同一天两场定时日程仅相隔 \(mins) 分钟"
                } else {
                    reason = (item.flags & 1) != 0 ? Self.statutoryBothReason : Self.statutoryMixedReason
                }
                result.append(ScheduleConflict(
                    id: idString,
                    nodeAID: candidates[Int(item.nodeAIdx)].id,
                    nodeBID: candidates[Int(item.nodeBIdx)].id,
                    severity: severity,
                    conflictDate: Date(timeIntervalSinceReferenceDate: item.conflictDateTime),
                    reason: reason,
                    hasExistingConflictLink: (item.flags & 2) != 0
                ))
            }
        }
        return result
    }

    // MARK: - 持久化与演示数据重置

    func save() {
        if transactionDepth > 0 {
            deferredSaveInTransaction = true
            return
        }
        flushPendingSave()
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
    /// 内存状态立即生效，磁盘写入与提醒/角标同步在 0.25s 防抖到期后执行，避免每次按键阻塞主线程。
    func saveDebounced(delay: TimeInterval = 0.25) {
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

    /// 同步冲刷任何待写防抖快照与待封口审计事务；退出应用、撤销/导入/重置与显式 save 前调用。
    func flushPendingSave() {
        sealPendingAuditTransaction()
        debouncedSaveWorkItem?.cancel()
        debouncedSaveWorkItem = nil
        saveGeneration &+= 1
        if hasPendingDebouncedSave {
            hasPendingDebouncedSave = false
            if !useSeedOnly, !isWriteProtectedForSafety {
                do {
                    try saveQueue.sync { try store.save(data) }
                    lastError = nil
                } catch {
                    lastError = "保存失败：\(error.localizedDescription)"
                    syncRemindersAndBadge()
                    auditStore.flushDiskQueue()
                    return
                }
                syncRemindersAndBadge()
                syncCalendarAfterSave()
            } else {
                syncRemindersAndBadge()
            }
        }
        if !useSeedOnly && !isWriteProtectedForSafety {
            auditStore.flushDiskQueue()
        }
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
        guard !changes.isEmpty, !useSeedOnly, !isWriteProtectedForSafety else { return }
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
        guard !useSeedOnly, !isWriteProtectedForSafety else { return }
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

    /// 是否因加载了更高版本 schema 文件而处于只读保护（此时禁止工作区重置/导入覆盖原文件）。
    private var isNewerSchemaProtected: Bool {
        isWriteProtectedForSafety && data.schemaVersion > AppData.currentSchemaVersion
    }

    func reportError(_ message: String) {
        lastError = message
    }

    func unlockSafetyWriteProtection() {
        isWriteProtectedForSafety = false
        safetyBannerMessage = nil
        didFallbackToSeed = false
    }

    func adoptCurrentStateAfterSafetyUnlock() {
        sealPendingAuditTransaction()
        unlockSafetyWriteProtection()
        save()
        if shouldPersistAuditToDisk {
            auditStore.appendEntry(
                actor: operatorStore.currentActorSnapshot,
                source: .safetyRecoveryBaseline,
                summary: "解除只读保护并以当前工作区作为新数据基线",
                relatedProjectIDs: data.projects.map(\.id),
                changes: [],
                recordedAt: nowProvider(),
                persistToDisk: true
            )
            auditStore.flushDiskQueue()
        }
    }

    func openBackupsFolder() {
        guard let url = store.backupDirectoryURL() else { return }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    /// 清空当前工作区回到全新空白欢迎页（保留所选行业模板，且支持 ⌘Z 撤销）。
    func resetToEmptyWorkspace() {
        if isNewerSchemaProtected {
            lastError = "当前数据为更新版本 (v\(data.schemaVersion)) 只读保护状态，请先更新 Netlas 后再操作。"
            return
        }
        flushPendingSave()
        performAuditedMutation(source: .resetWorkspace) {
            unlockSafetyWriteProtection()
            data = AppData.empty(template: data.workspaceTemplate)
            selectedNodeID = nil
            selectedProjectID = nil
            selectedPersonID = nil
            focusedProjectID = nil
            dossierProjectID = nil
            focusedCaseGroupID = nil
            if !recentProjectIDs.isEmpty {
                recentProjectIDs = []
                persistRecentProjectIDs()
            }
            if !pinnedProjectIDs.isEmpty {
                pinnedProjectIDs = []
                persistPinnedProjectIDs()
            }
            activityFilterProjectID = nil
            activityFilterEntityID = nil
            activityHighlightEntryID = nil
            resetCaseFilter()
            relationFocus = nil
            relationBackStack.removeAll()
            relationForwardStack.removeAll()
            editingProjectID = nil
            pendingDeleteNodeID = nil
            didFallbackToSeed = false
            validateSelections()
            save()
        }
    }

    // MARK: - 行业模板与流程蓝图

    func setWorkspaceTemplate(_ template: WorkspaceTemplate) {
        guard data.workspaceTemplate != template else { return }
        performAuditedMutation(source: .switchTemplate) {
            data.workspaceTemplate = template
            save()
        }
    }

    /// 项目编辑器唯一保存入口：创建/编辑、v4 一等字段、内联人员、流程模板、卷宗绑定与最近用色
    /// 合并为一次撤销快照与一次落盘，避免多帧撤销和多次磁盘写入；强制校验档案号全局唯一性。
    @discardableResult
    func saveProjectFromEditor(
        existingProjectID: UUID?,
        input: ProjectEditorInput,
        archiveNumber: String? = nil,
        caseStatus: CaseLifecycleStatus? = nil,
        businessProject: String? = nil,
        causeOfAction: String? = nil,
        caseSummary: String? = nil,
        registrationUnit: String? = nil,
        registrationUnitClosed: Bool? = nil,
        registrationDate: Date? = nil,
        riskHighlights: [String]? = nil,
        extraNote: String? = nil,
        proceedings: [CaseProceeding]? = nil,
        currentProceedingID: UUID? = nil,
        financials: CaseFinancials? = nil,
        handlers: [CaseHandlerReference]? = nil
    ) -> Project? {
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

        let explicitArchiveNumber = archiveNumber ?? input.archiveNumber
        let candidateArchive: String?
        if let explicitArchiveNumber {
            candidateArchive = explicitArchiveNumber.trimmedNonEmpty
        } else if let ledgerArchive = input.ledgerFields?[Project.ledgerKeyArchiveNumber] {
            candidateArchive = ledgerArchive.trimmedNonEmpty
        } else if let index = targetIndex {
            candidateArchive = data.projects[index].archiveNumber.trimmedNonEmpty
        } else {
            candidateArchive = nil
        }
        if let candidateArchive,
           !isArchiveNumberAvailable(candidateArchive, excludingProjectID: existingProjectID) {
            lastError = "档案号「\(candidateArchive)」已被其他案件使用"
            return nil
        }

        let resolvedCaseStatus = caseStatus ?? input.caseStatus
        let resolvedBusinessProject = businessProject ?? input.businessProject
        let resolvedCauseOfAction = causeOfAction ?? input.causeOfAction
        let resolvedCaseSummary = caseSummary ?? input.caseSummary
        let resolvedRegistrationUnit = registrationUnit ?? input.registrationUnit
        let resolvedRegistrationUnitClosed = registrationUnitClosed ?? input.registrationUnitClosed
        let resolvedRegistrationDate = registrationDate ?? input.registrationDate
        let resolvedRiskHighlights = riskHighlights ?? input.riskHighlights
        let resolvedExtraNote = extraNote ?? input.extraNote
        let resolvedProceedings = proceedings ?? input.proceedings
        let resolvedCurrentProceedingID = currentProceedingID ?? input.currentProceedingID
        let resolvedFinancials = financials ?? input.financials

        let initialSource: AuditActionSource = (targetIndex == nil) ? .createProject : .editProject
        return performAuditedMutation(source: initialSource) {
            let resolvedPartiesResult = resolveEditorParties(input.parties)
            let references = resolvedPartiesResult.references
            let partySideByPersonID: [UUID: PartySide?] = Dictionary(
                uniqueKeysWithValues: references.map { ($0.personId, $0.side) }
            )
            let resolvedHandlers: [CaseHandlerReference]?
            if let handlers {
                resolvedHandlers = handlers
            } else if let handlerInputs = input.handlerInputs {
                resolvedHandlers = resolveEditorHandlers(
                    handlerInputs,
                    partyPersonIDByInputIndex: resolvedPartiesResult.personIDByInputIndex,
                    partySideByPersonID: partySideByPersonID
                )
            } else {
                resolvedHandlers = input.handlers
            }
            let customHex = input.color == .custom ? input.customColorHex.trimmedNonEmpty : nil

            @MainActor func applyV4Fields(to project: inout Project, isEdit: Bool) {
                func clearLegacyKey(_ key: String) {
                    guard var fields = project.customFields, fields.removeValue(forKey: key) != nil else { return }
                    project.customFields = fields.isEmpty ? nil : fields
                }
                if let ledgerFields = input.ledgerFields {
                    project.applyLedgerFieldValues(ledgerFields)
                }
                if let explicitArchiveNumber {
                    project.archiveNumber = explicitArchiveNumber.trimmedNonEmpty
                    clearLegacyKey(Project.ledgerKeyArchiveNumber)
                }
                if let resolvedCaseStatus {
                    project.caseStatus = resolvedCaseStatus
                } else {
                    project.isArchived = input.isArchived
                }
                if let resolvedBusinessProject {
                    project.businessProject = resolvedBusinessProject.trimmedNonEmpty
                }
                if let resolvedCauseOfAction {
                    project.causeOfAction = resolvedCauseOfAction.trimmedNonEmpty
                    clearLegacyKey(Project.ledgerKeyCauseOfAction)
                }
                if let resolvedCaseSummary {
                    project.caseSummary = resolvedCaseSummary.trimmedNonEmpty
                    clearLegacyKey(Project.ledgerKeyCaseSummary)
                }
                if let resolvedRegistrationUnit {
                    let parsed = CaseModelParsing.parseRegistrationUnit(resolvedRegistrationUnit)
                    project.registrationUnit = parsed.unit
                    project.registrationUnitClosed = resolvedRegistrationUnitClosed ?? parsed.isClosed
                    clearLegacyKey(Project.ledgerKeyRegistrationUnit)
                } else if let resolvedRegistrationUnitClosed {
                    project.registrationUnitClosed = resolvedRegistrationUnitClosed
                }
                if let resolvedRegistrationDate {
                    project.registrationDate = resolvedRegistrationDate.timeIntervalSinceReferenceDate.isFinite
                        ? resolvedRegistrationDate
                        : nil
                    clearLegacyKey(Project.ledgerKeyRegistrationDate)
                } else if input.clearRegistrationDate {
                    project.registrationDate = nil
                    clearLegacyKey(Project.ledgerKeyRegistrationDate)
                }
                if let resolvedRiskHighlights {
                    project.riskHighlights = resolvedRiskHighlights.compactMap(\.trimmedNonEmpty)
                }
                if let resolvedExtraNote {
                    project.extraNote = resolvedExtraNote.trimmedNonEmpty
                    clearLegacyKey(Project.ledgerKeyExtraNote)
                }
                if let resolvedProceedings {
                    var seenProcIDs: Set<UUID> = []
                    let deduped = resolvedProceedings.filter { seenProcIDs.insert($0.id).inserted }
                    project.proceedings = deduped
                    clearLegacyKey(Project.ledgerKeyCaseStage)
                    if !deduped.isEmpty {
                        clearLegacyKey(Project.ledgerKeyClosedDate)
                    }
                    let validIDs = Set(deduped.map(\.id))
                    if let candidateCurrent = resolvedCurrentProceedingID, validIDs.contains(candidateCurrent) {
                        project.currentProceedingID = candidateCurrent
                    } else if let existingCurrent = project.currentProceedingID, validIDs.contains(existingCurrent) {
                        project.currentProceedingID = existingCurrent
                    } else {
                        project.currentProceedingID = deduped.last?.id
                    }
                    if !deduped.isEmpty {
                        project.caseNumber = project.effectiveCaseNumber ?? input.caseNumber.trimmedNonEmpty
                        project.court = project.effectiveCourt ?? input.court.trimmedNonEmpty
                    }
                } else if let resolvedCurrentProceedingID,
                          project.proceedings.contains(where: { $0.id == resolvedCurrentProceedingID }) {
                    project.currentProceedingID = resolvedCurrentProceedingID
                    project.caseNumber = project.effectiveCaseNumber ?? project.caseNumber
                    project.court = project.effectiveCourt ?? project.court
                } else if isEdit,
                          project.proceedings.count == 1,
                          let singleIndex = project.proceedings.indices.first {
                    // 旧版单框编辑器修改 caseNumber/court 时，同步到唯一审级记录防止投影漂移。
                    project.proceedings[singleIndex].caseNumber = input.caseNumber.trimmedNonEmpty
                    project.proceedings[singleIndex].court = input.court.trimmedNonEmpty
                }
                if let resolvedFinancials {
                    project.financials = resolvedFinancials.sanitized()
                }
                let projectPartySideByID: [UUID: PartySide?] = Dictionary(
                    project.parties.map { ($0.personId, $0.side) },
                    uniquingKeysWith: { first, _ in first }
                )
                if let resolvedHandlers {
                    struct HandlerKey: Hashable { let personId: UUID; let role: CaseHandlerRole }
                    let validPersonIDs = Set(data.persons.map(\.id))
                    let hasPersons = !validPersonIDs.isEmpty
                    var indexByKey: [HandlerKey: Int] = [:]
                    var cleanHandlers: [CaseHandlerReference] = []
                    cleanHandlers.reserveCapacity(resolvedHandlers.count)
                    for var handler in resolvedHandlers {
                        if hasPersons && !validPersonIDs.contains(handler.personId) { continue }
                        if let repID = handler.representedPartyPersonId {
                            let isCompatible = projectPartySideByID[repID].map {
                                CaseSideSync.canRepresent(role: handler.role, partySide: $0)
                            } ?? false
                            if !isCompatible {
                                handler.representedPartyPersonId = nil
                            }
                        }
                        let key = HandlerKey(personId: handler.personId, role: handler.role)
                        if let existingIdx = indexByKey[key] {
                            if cleanHandlers[existingIdx].representedPartyPersonId == nil,
                               let repID = handler.representedPartyPersonId {
                                cleanHandlers[existingIdx].representedPartyPersonId = repID
                            }
                        } else {
                            indexByKey[key] = cleanHandlers.count
                            cleanHandlers.append(handler)
                        }
                    }
                    project.handlers = cleanHandlers
                } else if !project.handlers.isEmpty {
                    for hIdx in project.handlers.indices {
                        if let repID = project.handlers[hIdx].representedPartyPersonId {
                            let isCompatible = projectPartySideByID[repID].map {
                                CaseSideSync.canRepresent(role: project.handlers[hIdx].role, partySide: $0)
                            } ?? false
                            if !isCompatible {
                                project.handlers[hIdx].representedPartyPersonId = nil
                            }
                        }
                    }
                }
            }

            if let index = targetIndex {
                let beforeProject = data.projects[index]
                let previousStatus = beforeProject.caseStatus
                var project = beforeProject
                project.name = trimmedName
                project.color = input.color
                project.customColorHex = customHex
                project.caseNumber = input.caseNumber.trimmedNonEmpty
                project.parties = references
                project.clientName = nil
                project.partyRole = nil
                project.partySide = nil
                project.court = input.court.trimmedNonEmpty
                project.folderPath = input.folderPath
                project.folderBookmarkData = input.folderBookmarkData
                applyV4Fields(to: &project, isEdit: true)
                data.projects[index] = project
                if resolvedProceedings != nil {
                    let validProcIDs = Set(project.proceedings.map(\.id))
                    for nodeIdx in data.nodes.indices where data.nodes[nodeIdx].projectID == project.id {
                        if let pid = data.nodes[nodeIdx].proceedingID, !validProcIDs.contains(pid) {
                            data.nodes[nodeIdx].proceedingID = nil
                        }
                    }
                }
                var flippedPaymentNodeCount = 0
                if input.flipPaymentNodeDirections {
                    for nodeIdx in data.nodes.indices where data.nodes[nodeIdx].projectID == project.id {
                        if let dir = data.nodes[nodeIdx].paymentDirection {
                            data.nodes[nodeIdx].paymentDirection = CaseSideSync.flippedDirection(dir)
                            flippedPaymentNodeCount += 1
                        }
                    }
                }
                let oldSideByPerson = Dictionary(
                    beforeProject.parties.compactMap { ref -> (UUID, PartySide)? in
                        guard let side = ref.side, side == .ours || side == .opposing else { return nil }
                        return (ref.personId, side)
                    },
                    uniquingKeysWith: { first, _ in first }
                )
                let didFlipPartySide = references.contains { ref in
                    guard let newSide = ref.side,
                          let oldSide = oldSideByPerson[ref.personId] else { return false }
                    return newSide == CaseSideSync.flippedSide(oldSide)
                }
                if flippedPaymentNodeCount > 0 || didFlipPartySide {
                    outermostSource = .swapPartySides
                    if flippedPaymentNodeCount > 0 {
                        outermostDetailNote = "同步翻转 \(flippedPaymentNodeCount) 个款项节点收付方向"
                    }
                }
                if project.isArchived {
                    caseFilter.selectedProjectIDs.remove(project.id)
                    let archivedNodeIDs = Set(data.nodes.filter { $0.projectID == project.id }.map(\.id))
                    activeAlarms.removeAll { archivedNodeIDs.contains($0.nodeID) }
                }
                recordEditorCustomColor(customHex)
                save()
                if project.caseStatus != previousStatus {
                    let message: String
                    if project.caseStatus.isArchivedEquivalent {
                        message = "已归档「\(project.name)」"
                    } else if previousStatus.isArchivedEquivalent {
                        message = "已恢复「\(project.name)」"
                    } else {
                        message = "「\(project.name)」已设为\(project.caseStatus.label)"
                    }
                    showFeedback(
                        icon: "archivebox",
                        tint: Color.blue,
                        message: message,
                        canUndo: true
                    )
                }
                return project
            }

            var project = Project(
                name: trimmedName,
                color: input.color,
                customColorHex: customHex,
                caseNumber: input.caseNumber.trimmedNonEmpty,
                parties: references,
                court: input.court.trimmedNonEmpty,
                isArchived: input.isArchived,
                folderPath: input.folderPath,
                folderBookmarkData: input.folderBookmarkData
            )
            applyV4Fields(to: &project, isEdit: false)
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
            showFeedback(
                icon: "folder.badge.plus",
                tint: Color.accentColor,
                message: "已新建「\(project.name)」",
                canUndo: true
            )
            return project
        }
    }

    private func resolveEditorParties(
        _ inputs: [ProjectEditorPartyInput]
    ) -> (references: [PartyReference], personIDByInputIndex: [Int: UUID]) {
        var references: [PartyReference] = []
        var personIDByInputIndex: [Int: UUID] = [:]
        var seen = Set<UUID>()
        for (inputIndex, input) in inputs.enumerated() {
            if let personID = input.existingPersonID {
                guard data.persons.contains(where: { $0.id == personID }) else { continue }
                personIDByInputIndex[inputIndex] = personID
                guard seen.insert(personID).inserted else { continue }
                references.append(PartyReference(personId: personID, role: input.role, side: input.side))
            } else if let rawName = input.newPersonName {
                let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                let person = Person(name: name, kind: Person.inferredKind(forName: name))
                data.persons.append(person)
                personIDByInputIndex[inputIndex] = person.id
                guard seen.insert(person.id).inserted else { continue }
                references.append(PartyReference(personId: person.id, role: input.role, side: input.side))
            }
        }
        return (references, personIDByInputIndex)
    }

    private func resolveEditorHandlers(
        _ inputs: [ProjectEditorHandlerInput],
        partyPersonIDByInputIndex: [Int: UUID],
        partySideByPersonID: [UUID: PartySide?]
    ) -> [CaseHandlerReference] {
        struct HandlerKey: Hashable {
            let personId: UUID
            let role: CaseHandlerRole
        }
        func resolvedRepresentedPartyID(for input: ProjectEditorHandlerInput) -> UUID? {
            guard input.role != .internalContact else { return nil }
            let candidate: UUID?
            if let draftIndex = input.representedPartyDraftIndex,
               let mappedID = partyPersonIDByInputIndex[draftIndex] {
                candidate = mappedID
            } else {
                candidate = input.representedPartyPersonId
            }
            guard let candidate,
                  let partySide = partySideByPersonID[candidate],
                  CaseSideSync.canRepresent(role: input.role, partySide: partySide) else {
                return nil
            }
            return candidate
        }

        var references: [CaseHandlerReference] = []
        var indexByKey: [HandlerKey: Int] = [:]
        for input in inputs {
            let repID = resolvedRepresentedPartyID(for: input)
            if let personID = input.existingPersonID {
                guard data.persons.contains(where: { $0.id == personID }) else { continue }
                let key = HandlerKey(personId: personID, role: input.role)
                if let existingIdx = indexByKey[key] {
                    if references[existingIdx].representedPartyPersonId == nil, let repID {
                        references[existingIdx].representedPartyPersonId = repID
                    }
                    continue
                }
                indexByKey[key] = references.count
                references.append(
                    CaseHandlerReference(
                        personId: personID,
                        role: input.role,
                        note: input.note.trimmedNonEmpty,
                        representedPartyPersonId: repID
                    )
                )
            } else if let name = input.newPersonName.trimmedNonEmpty {
                let kind: PersonKind = (input.role == .internalContact) ? .internalContact : .lawyer
                let lawFirm: String? = (input.role == .internalContact) ? nil : input.newPersonLawFirm.trimmedNonEmpty
                let person = Person(
                    name: name,
                    kind: kind,
                    phone: input.newPersonPhone.trimmedNonEmpty,
                    lawFirm: lawFirm
                )
                data.persons.append(person)
                let key = HandlerKey(personId: person.id, role: input.role)
                guard indexByKey[key] == nil else { continue }
                indexByKey[key] = references.count
                references.append(
                    CaseHandlerReference(
                        personId: person.id,
                        role: input.role,
                        note: input.note.trimmedNonEmpty,
                        representedPartyPersonId: repID
                    )
                )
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

    func loadDemoDataForCurrentTemplate() {
        if isNewerSchemaProtected {
            lastError = "当前数据为更新版本 (v\(data.schemaVersion)) 只读保护状态，请先更新 Netlas 后再操作。"
            return
        }
        flushPendingSave()
        performAuditedMutation(source: .loadDemo) {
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
            selectedPersonID = nil
            focusedProjectID = nil
            dossierProjectID = nil
            focusedCaseGroupID = nil
            activityFilterProjectID = nil
            activityFilterEntityID = nil
            activityHighlightEntryID = nil
            resetCaseFilter()
            relationFocus = nil
            editingProjectID = nil
            pendingDeleteNodeID = nil
            didFallbackToSeed = false
            validateSelections()
            save()
        }
    }

    func importBackup(_ imported: AppData) {
        if isNewerSchemaProtected {
            lastError = "当前数据为更新版本 (v\(data.schemaVersion)) 只读保护状态，请先更新 Netlas 后再导入备份。"
            return
        }
        if imported.schemaVersion > AppData.currentSchemaVersion {
            lastError = "备份文件由更新版本的 Netlas (v\(imported.schemaVersion)) 创建，请先更新应用后再恢复。"
            return
        }
        flushPendingSave()
        performAuditedMutation(source: .importBackup) {
            unlockSafetyWriteProtection()
            data = imported.sanitized()
            selectedNodeID = nil
            selectedProjectID = nil
            selectedPersonID = nil
            focusedProjectID = nil
            dossierProjectID = nil
            focusedCaseGroupID = nil
            activityFilterProjectID = nil
            activityFilterEntityID = nil
            activityHighlightEntryID = nil
            resetCaseFilter()
            relationFocus = nil
            editingProjectID = nil
            pendingDeleteNodeID = nil
            didFallbackToSeed = false
            validateSelections()
            save()
        }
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

    /// 弹出系统保存面板导出原生标准 Excel 台账（汇报精简版 / 4 表全量归档版）。
    @discardableResult
    func exportStandardLedgerToPanel(
        preset: StandardLedgerExportPreset,
        projects: [Project]? = nil
    ) -> URL? {
        ExportService.exportStandardLedger(
            from: self,
            preset: preset,
            projects: projects
        )
    }

    /// 导出原生标准 Excel 台账（汇报精简版 / 4 表全量归档版），默认按当前侧栏聚焦作用域 `scopedProjects`。
    func exportStandardLedgerXLSX(
        preset: StandardLedgerExportPreset,
        projects: [Project]? = nil,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Data {
        StandardLedgerExporter.exportXLSX(
            data: data,
            projects: projects ?? scopedProjects,
            preset: preset,
            now: now,
            calendar: calendar
        )
    }

    /// 导出工作区全量案件（含已结归档）为原生标准 Excel 台账。
    func exportAllStandardLedgerXLSX(
        preset: StandardLedgerExportPreset,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Data {
        StandardLedgerExporter.exportXLSX(
            data: data,
            projects: data.projects,
            preset: preset,
            now: now,
            calendar: calendar
        )
    }

    var hasBuiltInDemoProjects: Bool {
        data.projects.contains { AppData.builtInDemoProjectNames.contains($0.name) }
    }

    @discardableResult
    func applyCaseLedgerImport(_ plan: CaseLedgerImportPlan) -> CaseLedgerImportResult {
        let zero = CaseLedgerImportResult(
            createdProjects: 0,
            updatedProjects: 0,
            createdNodes: 0,
            createdPersons: 0
        )
        if isNewerSchemaProtected {
            lastError = "当前数据为更新版本 (v\(data.schemaVersion)) 只读保护状态，请先更新 Netlas 后再导入。"
            return zero
        }
        guard !plan.rows.isEmpty else { return zero }

        flushPendingSave()
        let calendar = Calendar.current
        var next = data
        var didMutate = false
        if plan.options.replaceDemoData {
            let cleaned = AppData.dataByRemovingBuiltInDemoProjects(next)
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

        var personIndexByKey: [String: Int] = [:]
        for (idx, person) in next.persons.enumerated() {
            let key = ledgerNormalizedName(person.name)
            if !key.isEmpty, personIndexByKey[key] == nil {
                personIndexByKey[key] = idx
            }
            for alias in person.aliases {
                let aliasKey = ledgerNormalizedName(alias)
                if !aliasKey.isEmpty, personIndexByKey[aliasKey] == nil {
                    personIndexByKey[aliasKey] = idx
                }
            }
        }

        var localArchives: [String: UUID] = [:]
        var localCaseNumbers: [String: UUID] = [:]
        var localNamesAndDates: [String: UUID] = [:]
        var litigantPersonIDs: Set<UUID> = []
        for project in next.projects {
            if let archive = project.archiveNumber.trimmedNonEmpty ?? project.ledgerArchiveNumber {
                localArchives[archive] = project.id
            }
            for cn in project.allCaseNumbers where !cn.isEmpty {
                localCaseNumbers[cn] = project.id
            }
            localNamesAndDates[ledgerNameDateKey(project.name, project.ledgerRegistrationDate)] = project.id
            for ref in project.parties {
                litigantPersonIDs.insert(ref.personId)
            }
        }

        // 预先统计本批次全部当事人姓名：若同一人在本批次同时作为诉讼当事人与经办人（如项目联系人），保留其当事人 Person.kind。
        var plannedLitigantKindByKey: [String: PersonKind] = [:]
        for row in plan.rows {
            for party in row.parties {
                let key = ledgerNormalizedName(party.name)
                if !key.isEmpty, plannedLitigantKindByKey[key] == nil {
                    plannedLitigantKindByKey[key] = party.kind == .natural ? .natural : .legalEntity
                }
            }
        }

        func uniqueArchiveNumber(_ raw: String?, excludingProjectID: UUID?) -> String? {
            guard let base = raw.trimmedNonEmpty else { return nil }
            if let ownerID = localArchives[base], ownerID != excludingProjectID {
                var suffix = 2
                var candidate = "\(base)-\(suffix)"
                while let candidateOwner = localArchives[candidate], candidateOwner != excludingProjectID {
                    suffix += 1
                    candidate = "\(base)-\(suffix)"
                }
                return candidate
            }
            return base
        }

        var nodeKeys: [UUID: Set<String>] = [:]
        for node in next.nodes {
            nodeKeys[node.projectID, default: []].insert(ledgerNodeKey(node, calendar: calendar))
        }

        func mergeAliases(_ aliases: [String], intoPersonAt idx: Int) {
            guard !aliases.isEmpty else { return }
            let primaryKey = ledgerNormalizedName(next.persons[idx].name)
            for rawAlias in aliases {
                guard let alias = rawAlias.trimmedNonEmpty else { continue }
                let aliasKey = ledgerNormalizedName(alias)
                guard aliasKey != primaryKey else { continue }
                if !next.persons[idx].aliases.contains(where: { ledgerNormalizedName($0) == aliasKey }) {
                    next.persons[idx].aliases.append(alias)
                    didMutate = true
                }
                if personIndexByKey[aliasKey] == nil {
                    personIndexByKey[aliasKey] = idx
                }
            }
        }

        func ensurePersonID(for party: ParsedLedgerParty) -> UUID? {
            let key = ledgerNormalizedName(party.name)
            guard !key.isEmpty else { return nil }
            if let existingIdx = personIndexByKey[key] {
                mergeAliases(party.aliases, intoPersonAt: existingIdx)
                let id = next.persons[existingIdx].id
                litigantPersonIDs.insert(id)
                return id
            }
            let dedupedAliases = party.aliases.compactMap(\.trimmedNonEmpty).filter {
                ledgerNormalizedName($0) != key
            }
            let person = Person(
                name: party.name,
                kind: party.kind == .natural ? .natural : .legalEntity,
                aliases: dedupedAliases
            )
            let newIdx = next.persons.count
            next.persons.append(person)
            personIndexByKey[key] = newIdx
            for alias in dedupedAliases {
                let aliasKey = ledgerNormalizedName(alias)
                if personIndexByKey[aliasKey] == nil {
                    personIndexByKey[aliasKey] = newIdx
                }
            }
            litigantPersonIDs.insert(person.id)
            createdPersons += 1
            didMutate = true
            return person.id
        }

        func ensureHandlerPersonID(for handler: ParsedLedgerHandler) -> UUID? {
            let key = ledgerNormalizedName(handler.name)
            guard !key.isEmpty else { return nil }
            if let existingIdx = personIndexByKey[key] {
                let existingID = next.persons[existingIdx].id
                let isLitigant = litigantPersonIDs.contains(existingID)
                    || plannedLitigantKindByKey[key] != nil
                if !isLitigant && next.persons[existingIdx].kind == .natural {
                    next.persons[existingIdx].kind = handler.kind
                    didMutate = true
                }
                if let phone = handler.phone.trimmedNonEmpty {
                    if let existingPhone = next.persons[existingIdx].phone.trimmedNonEmpty {
                        if !existingPhone.contains(phone) && !phone.contains(existingPhone) {
                            next.persons[existingIdx].phone = "\(existingPhone) / \(phone)"
                            didMutate = true
                        } else if phone.count > existingPhone.count && phone.contains(existingPhone) {
                            next.persons[existingIdx].phone = phone
                            didMutate = true
                        }
                    } else {
                        next.persons[existingIdx].phone = phone
                        didMutate = true
                    }
                }
                if next.persons[existingIdx].lawFirm.trimmedNonEmpty == nil,
                   let firm = handler.lawFirm.trimmedNonEmpty {
                    next.persons[existingIdx].lawFirm = firm
                    didMutate = true
                }
                return existingID
            }
            let resolvedKind = plannedLitigantKindByKey[key] ?? handler.kind
            let person = Person(
                name: handler.name,
                kind: resolvedKind,
                phone: handler.phone,
                lawFirm: handler.lawFirm
            )
            let newIdx = next.persons.count
            next.persons.append(person)
            personIndexByKey[key] = newIdx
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

        func handlerReferences(
            for row: CaseLedgerParsedRow,
            parties: [PartyReference],
            existingHandlers: [CaseHandlerReference]? = nil
        ) -> [CaseHandlerReference] {
            guard plan.options.importHandlers else { return [] }
            let ourParties = parties.filter { $0.side == .ours }
            let opposingParties = parties.filter { $0.side == .opposing }
            let singleOurPartyID: UUID? = ourParties.count == 1 ? ourParties[0].personId : nil
            let singleOpposingPartyID: UUID? = opposingParties.count == 1 ? opposingParties[0].personId : nil
            let partySideByID: [UUID: PartySide?] = Dictionary(
                parties.map { ($0.personId, $0.side) },
                uniquingKeysWith: { first, _ in first }
            )
            struct HandlerKey: Hashable {
                let personID: UUID
                let role: CaseHandlerRole
            }
            var existingByKey: [HandlerKey: CaseHandlerReference] = [:]
            if let existingHandlers {
                existingByKey.reserveCapacity(existingHandlers.count)
                for existing in existingHandlers {
                    let key = HandlerKey(personID: existing.personId, role: existing.role)
                    if existingByKey[key] == nil {
                        existingByKey[key] = existing
                    }
                }
            }
            var refs: [CaseHandlerReference] = []
            var seen: Set<HandlerKey> = []
            for handler in row.handlers {
                guard let personID = ensureHandlerPersonID(for: handler) else { continue }
                let key = HandlerKey(personID: personID, role: handler.role)
                guard seen.insert(key).inserted else { continue }
                let defaultRepresentedID: UUID?
                switch handler.role {
                case .ourLawyer:
                    defaultRepresentedID = singleOurPartyID
                case .opposingLawyer:
                    defaultRepresentedID = singleOpposingPartyID
                case .internalContact:
                    defaultRepresentedID = nil
                }
                let representedID: UUID?
                if handler.role == .internalContact {
                    representedID = nil
                } else if let existing = existingByKey[key] {
                    if let existingRepID = existing.representedPartyPersonId {
                        if let partySide = partySideByID[existingRepID],
                           CaseSideSync.canRepresent(role: handler.role, partySide: partySide) {
                            representedID = existingRepID
                        } else {
                            representedID = defaultRepresentedID
                        }
                    } else {
                        representedID = nil
                    }
                } else {
                    representedID = defaultRepresentedID
                }
                refs.append(CaseHandlerReference(
                    personId: personID,
                    role: handler.role,
                    note: handler.note,
                    representedPartyPersonId: representedID
                ))
            }
            return refs
        }

        func mergeProceedings(
            existing: [CaseProceeding],
            incoming: [CaseProceeding],
            incomingCurrentIndex: Int?
        ) -> (proceedings: [CaseProceeding], currentID: UUID?) {
            guard !incoming.isEmpty else {
                return (existing, existing.last?.id)
            }
            var usedExistingIndices: Set<Int> = []
            var merged: [CaseProceeding] = []
            merged.reserveCapacity(incoming.count)

            for (idx, item) in incoming.enumerated() {
                var matchedExistingIdx: Int? = nil
                if let cn = item.caseNumber.trimmedNonEmpty {
                    matchedExistingIdx = existing.indices.first {
                        !usedExistingIndices.contains($0)
                            && existing[$0].stage == item.stage
                            && existing[$0].caseNumber.trimmedNonEmpty == cn
                    }
                }
                if matchedExistingIdx == nil,
                   existing.indices.contains(idx),
                   !usedExistingIndices.contains(idx),
                   existing[idx].stage == item.stage {
                    matchedExistingIdx = idx
                }
                if matchedExistingIdx == nil {
                    matchedExistingIdx = existing.indices.first {
                        !usedExistingIndices.contains($0) && existing[$0].stage == item.stage
                    }
                }
                var copy = item
                if let existingIdx = matchedExistingIdx {
                    usedExistingIndices.insert(existingIdx)
                    copy.id = existing[existingIdx].id
                }
                merged.append(copy)
            }

            let resolvedCurrentID: UUID?
            if let currentIdx = incomingCurrentIndex, merged.indices.contains(currentIdx) {
                resolvedCurrentID = merged[currentIdx].id
            } else {
                resolvedCurrentID = merged.last?.id
            }
            return (merged, resolvedCurrentID)
        }

        func appendNodes(
            from row: CaseLedgerParsedRow,
            project: Project,
            isNewProject: Bool
        ) {
            let projectID = project.id
            for parsed in row.nodes {
                let procID: UUID?
                if let procIdx = parsed.proceedingIndex, project.proceedings.indices.contains(procIdx) {
                    procID = project.proceedings[procIdx].id
                } else {
                    procID = project.currentProceedingID
                }
                let node = Node(
                    title: parsed.title,
                    projectID: projectID,
                    kind: parsed.kind,
                    status: parsed.status,
                    start: parsed.start,
                    end: parsed.end,
                    includesTime: parsed.includesTime,
                    deadlineKind: parsed.deadlineKind,
                    proceedingID: procID,
                    amount: parsed.amount,
                    paymentDirection: parsed.paymentDirection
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
                scopeSummary: CaseLedgerCodec.syntheticNodeMarker,
                proceedingID: project.currentProceedingID
            )
            let key = ledgerNodeKey(synthetic, calendar: calendar)
            guard nodeKeys[projectID, default: []].insert(key).inserted else { return }
            next.nodes.append(synthetic)
            createdNodes += 1
            didMutate = true
        }

        func applyStructuredRowFields(
            _ row: CaseLedgerParsedRow,
            to project: inout Project,
            handlers: [CaseHandlerReference],
            isUpdate: Bool
        ) {
            if let archive = uniqueArchiveNumber(
                row.archiveNumber,
                excludingProjectID: isUpdate ? project.id : nil
            ) {
                project.archiveNumber = archive
            } else if !isUpdate {
                project.archiveNumber = nil
            }
            if let unit = row.registrationUnit.trimmedNonEmpty {
                project.registrationUnit = unit
                project.registrationUnitClosed = row.registrationUnitClosed
            } else if !isUpdate {
                project.registrationUnit = nil
                project.registrationUnitClosed = false
            }
            if let regDate = row.registrationDate.trimmedNonEmpty {
                project.ledgerRegistrationDate = regDate
            } else if !isUpdate {
                project.ledgerRegistrationDate = nil
            }
            if let bp = row.businessProject.trimmedNonEmpty {
                project.businessProject = bp
            } else if !isUpdate {
                project.businessProject = nil
            }
            if let cause = row.causeOfAction.trimmedNonEmpty {
                project.causeOfAction = cause
            } else if !isUpdate {
                project.causeOfAction = nil
            }
            if let summary = row.caseSummary.trimmedNonEmpty {
                project.caseSummary = summary
            } else if !isUpdate {
                project.caseSummary = nil
            }
            if !row.riskHighlights.isEmpty {
                project.riskHighlights = row.riskHighlights
            } else if !isUpdate {
                project.riskHighlights = []
            }
            if let extraNote = row.extraNote.trimmedNonEmpty {
                project.extraNote = extraNote
            } else if !isUpdate {
                project.extraNote = nil
            }
            if let financials = row.financials {
                project.financials = financials
            } else if !isUpdate {
                project.financials = nil
            }

            if !row.proceedings.isEmpty {
                let merged = mergeProceedings(
                    existing: isUpdate ? project.proceedings : [],
                    incoming: row.proceedings,
                    incomingCurrentIndex: row.currentProceedingIndex
                )
                project.proceedings = merged.proceedings
                project.currentProceedingID = merged.currentID
            } else if !isUpdate {
                project.proceedings = []
                project.currentProceedingID = nil
                if let closedDate = row.closedDate.trimmedNonEmpty {
                    project.ledgerClosedDate = closedDate
                }
            }

            if plan.options.importHandlers {
                if !handlers.isEmpty {
                    project.handlers = handlers
                } else if !isUpdate {
                    project.handlers = []
                }
                project.ledgerProjectContact = nil
                project.ledgerLawyerContact = nil
            } else {
                if let contact = row.projectContact.trimmedNonEmpty {
                    project.ledgerProjectContact = contact
                } else if !isUpdate {
                    project.ledgerProjectContact = nil
                }
                if let lawyer = row.lawyerContact.trimmedNonEmpty {
                    project.ledgerLawyerContact = lawyer
                } else if !isUpdate {
                    project.ledgerLawyerContact = nil
                }
            }

            project.caseStatus = row.caseStatus
            project.ledgerSheetName = row.sheetName

            // 清理已提升的一等字段在 customFields 中的遗留副本
            if var fields = project.customFields {
                for key in [
                    Project.ledgerKeyArchiveNumber,
                    Project.ledgerKeyRegistrationUnit,
                    Project.ledgerKeyCaseStage,
                    Project.ledgerKeyCauseOfAction,
                    Project.ledgerKeyCaseSummary,
                    Project.ledgerKeyExtraNote,
                ] {
                    fields.removeValue(forKey: key)
                }
                if !project.proceedings.isEmpty {
                    fields.removeValue(forKey: Project.ledgerKeyClosedDate)
                }
                project.customFields = fields.isEmpty ? nil : fields
            }
        }

        func localMatch(_ row: CaseLedgerParsedRow) -> UUID? {
            if let archive = row.archiveNumber.trimmedNonEmpty {
                return localArchives[archive]
            }
            if let rawCN = row.caseNumber.trimmedNonEmpty {
                let dockets = rawCN
                    .replacingOccurrences(of: "\r\n", with: "\n")
                    .replacingOccurrences(of: "\r", with: "\n")
                    .components(separatedBy: "\n")
                    .compactMap(\.trimmedNonEmpty)
                for docket in dockets {
                    if let id = localCaseNumbers[docket] {
                        return id
                    }
                }
                return nil
            }
            return localNamesAndDates[ledgerNameDateKey(row.caseName, row.registrationDate)]
        }

        for (rowIndex, row) in plan.rows.enumerated() {
            let matchedID: UUID? = plan.options.mode == .mergeByKey
                ? (row.matchedExistingProjectID ?? localMatch(row))
                : nil
            let projectReferences = references(for: row)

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
                if !projectReferences.isEmpty {
                    project.parties = projectReferences
                }
                let projectHandlers = handlerReferences(
                    for: row,
                    parties: project.parties,
                    existingHandlers: project.handlers
                )
                let currentName = project.name.trimmingCharacters(in: .whitespacesAndNewlines)
                if currentName.isEmpty || (existingNameCounts[currentName] ?? 0) > 1 {
                    project.name = row.caseName
                }
                applyStructuredRowFields(row, to: &project, handlers: projectHandlers, isUpdate: true)
                if project != original {
                    didMutate = true
                }
                next.projects[index] = project
                updatedProjects += 1
                appendNodes(from: row, project: project, isNewProject: false)

                if let archive = project.archiveNumber.trimmedNonEmpty {
                    localArchives[archive] = matchedID
                }
                for cn in project.allCaseNumbers where !cn.isEmpty { localCaseNumbers[cn] = matchedID }
                localNamesAndDates[ledgerNameDateKey(project.name, row.registrationDate)] = matchedID
            } else {
                let projectHandlers = handlerReferences(for: row, parties: projectReferences)
                var project = Project(
                    name: row.caseName,
                    color: ProjectColor.presets[rowIndex % ProjectColor.presets.count],
                    caseNumber: row.caseNumber,
                    parties: projectReferences,
                    court: row.court,
                    caseStatus: row.caseStatus
                )
                applyStructuredRowFields(row, to: &project, handlers: projectHandlers, isUpdate: false)
                next.projects.append(project)
                createdProjects += 1
                didMutate = true
                appendNodes(from: row, project: project, isNewProject: true)

                if let archive = project.archiveNumber.trimmedNonEmpty {
                    localArchives[archive] = project.id
                }
                for cn in project.allCaseNumbers where !cn.isEmpty { localCaseNumbers[cn] = project.id }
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

        next = next.sanitized()
        performAuditedMutation(source: .importLedger) {
            data = next
            if wasEmpty || plan.options.replaceDemoData {
                resetCaseFilter()
            }
            if wasEmpty {
                focusedProjectID = nil
                dossierProjectID = nil
                focusedCaseGroupID = nil
                selectedNodeID = nil
                selectedProjectID = nil
            }
            validateSelections()
            save()
        }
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
        if node.includesTime {
            let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: node.start)
            let stamp = String(
                format: "%04d-%02d-%02d-%02d-%02d",
                comps.year ?? 0, comps.month ?? 0, comps.day ?? 0,
                comps.hour ?? 0, comps.minute ?? 0
            )
            return "\(title)|\(stamp)|true"
        }
        let day = calendar.startOfDay(for: node.start)
        return "\(title)|\(Int(day.timeIntervalSince1970))|false"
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
        performAuditedMutation(
            source: .editNode,
            coalescingKey: "node-\(node.id.uuidString)",
            coalesceAudit: debounced
        ) {
            let oldNode = data.nodes[index]
            var fixed = node

            let fallbackEpoch = Date(timeIntervalSinceReferenceDate: 0)
            if !fixed.start.timeIntervalSinceReferenceDate.isFinite {
                if oldNode.start.timeIntervalSinceReferenceDate.isFinite {
                    fixed.start = oldNode.start
                } else if fixed.end.timeIntervalSinceReferenceDate.isFinite {
                    fixed.start = fixed.end
                } else {
                    fixed.start = fallbackEpoch
                }
            }
            if !fixed.end.timeIntervalSinceReferenceDate.isFinite {
                fixed.end = oldNode.end.timeIntervalSinceReferenceDate.isFinite ? oldNode.end : fixed.start
            }
            if fixed.end < fixed.start { fixed.end = fixed.start }
            if fixed.kind == .milestone { fixed.end = fixed.start }
            if let progress = fixed.progress, !progress.isFinite { fixed.progress = nil }
            if let amount = fixed.amount, (!amount.isFinite || amount < 0) { fixed.amount = nil }
            if let proceedingID = fixed.proceedingID {
                let belongsToProject = project(with: fixed.projectID)?.proceedings.contains { $0.id == proceedingID } ?? false
                if !belongsToProject { fixed.proceedingID = nil }
            }

            if let candidateParentID = fixed.parentID {
                let validParent: Bool
                if candidateParentID == fixed.id {
                    validParent = false
                } else if let parentNode = self.node(with: candidateParentID),
                          parentNode.projectID == fixed.projectID,
                          !wouldCreateDependencyCycle(from: candidateParentID, to: fixed.id, ignoringLinkID: nil) {
                    validParent = true
                } else {
                    validParent = false
                }
                if !validParent {
                    fixed.parentID = nil
                }
            }

            if reminderScheduler.autoStatutorySafetyNet,
               oldNode.deadlineKind != .statutory,
               fixed.deadlineKind == .statutory,
               fixed.reminders.isEmpty {
                fixed.reminders = ReminderRule.statutorySafetyLadder()
            }
            data.nodes[index] = fixed

            if fixed.projectID != oldNode.projectID {
                for childIndex in data.nodes.indices
                where data.nodes[childIndex].parentID == fixed.id
                    && data.nodes[childIndex].projectID != fixed.projectID {
                    data.nodes[childIndex].parentID = nil
                }
            }

            if fixed.status.isTerminal {
                activeAlarms.removeAll { $0.nodeID == fixed.id }
            }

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
    }

    func setStatus(_ nodeID: UUID, _ status: NodeStatus) {
        guard var node = node(with: nodeID), node.status != status else { return }
        let title = node.title
        node.status = status
        performAuditedMutation(source: .setNodeStatus) {
            updateNode(node)
        }
        if status == .done {
            showFeedback(
                icon: "checkmark.circle.fill",
                tint: Color.green,
                message: "已完成「\(title)」",
                canUndo: true
            )
        } else {
            showFeedback(
                icon: status.systemImage,
                tint: status.color,
                message: "「\(title)」已设为\(status.label)",
                canUndo: true
            )
        }
    }

    /// 列表键盘导航用：切换节点完成态（统一由 `setStatus` 给出反馈）。
    func toggleNodeDone(_ nodeID: UUID) {
        guard let node = node(with: nodeID) else { return }
        setStatus(nodeID, node.status == .done ? .notStarted : .done)
    }

    /// 甘特拖拽改期的原子入口：里程碑归并为单日，无变化不落撤销帧。
    func rescheduleNode(_ id: UUID, start: Date, end: Date) {
        guard start.timeIntervalSinceReferenceDate.isFinite,
              end.timeIntervalSinceReferenceDate.isFinite else { return }
        guard let index = data.nodes.firstIndex(where: { $0.id == id }) else { return }
        let existing = data.nodes[index]
        let normalizedEnd = existing.isMilestone ? start : max(start, end)
        guard existing.start != start || existing.end != normalizedEnd else { return }
        let oldStart = existing.start
        let title = existing.title
        performAuditedMutation(source: .rescheduleNode) {
            data.nodes[index].start = start
            data.nodes[index].end = normalizedEnd
            save()
        }
        let calendar = Calendar.current
        let dayDelta = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: oldStart),
            to: calendar.startOfDay(for: start)
        ).day ?? 0
        let deltaText = dayDelta == 0 ? "同日" : (dayDelta > 0 ? "+\(dayDelta)天" : "\(dayDelta)天")
        showFeedback(
            icon: "calendar.badge.clock",
            tint: .accentColor,
            message: "已改期「\(title)」(\(deltaText))",
            canUndo: true
        )
    }

    /// 批量改状态：至多一帧撤销、一次落盘；完成态仍按同一条 `notifyOnSourceDone` 逻辑触发联动告警。
    func batchSetStatus(_ ids: Set<UUID>, status: NodeStatus) {
        let indices = data.nodes.indices.filter {
            ids.contains(data.nodes[$0].id) && data.nodes[$0].status != status
        }
        guard !indices.isEmpty else { return }
        performAuditedMutation(source: .batchSetStatus) {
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
        showFeedback(
            icon: "checkmark.circle.fill",
            tint: status == .done ? Color.green : Color.accentColor,
            message: "已更新 \(indices.count) 个节点状态",
            canUndo: true
        )
    }

    /// 批量顺延：保留时分，里程碑保持单日；零天或无可改节点直接返回。
    func batchShiftDates(_ ids: Set<UUID>, deltaDays: Int, calendar: Calendar = .current) {
        guard deltaDays != 0 else { return }
        let indices = data.nodes.indices.filter { ids.contains(data.nodes[$0].id) }
        guard !indices.isEmpty else { return }
        performAuditedMutation(source: .batchShiftDates) {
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
        showFeedback(
            icon: "calendar.badge.clock",
            tint: .accentColor,
            message: "已顺延 \(indices.count) 个节点",
            canUndo: true
        )
    }

    /// 批量删除：与 `deleteNode` 保持同一级联语义（不删磁盘原件），一帧撤销可整体恢复。
    func batchDeleteNodes(_ ids: Set<UUID>) {
        let existingIDs = Set(data.nodes.map(\.id))
        let targetIDs = ids.intersection(existingIDs)
        guard !targetIDs.isEmpty else { return }
        performAuditedMutation(source: .batchDeleteNodes) {
            data.nodes.removeAll { targetIDs.contains($0.id) }
            for index in data.nodes.indices {
                if let parentID = data.nodes[index].parentID, targetIDs.contains(parentID) {
                    data.nodes[index].parentID = nil
                }
            }
            data.links.removeAll {
                targetIDs.contains($0.sourceNodeID) || targetIDs.contains($0.targetNodeID)
            }
            let remainingLinkIDs = Set(data.links.map(\.id))
            data.triggeredAlerts.removeAll {
                targetIDs.contains($0.sourceNodeID)
                    || targetIDs.contains($0.targetNodeID)
                    || !remainingLinkIDs.contains($0.linkID)
            }
            if let selectedNodeID, targetIDs.contains(selectedNodeID) {
                self.selectedNodeID = nil
            }
            if let pendingDeleteNodeID, targetIDs.contains(pendingDeleteNodeID) {
                self.pendingDeleteNodeID = nil
            }
            activeAlarms.removeAll { targetIDs.contains($0.nodeID) }
            if case .node(let focusedNodeID) = relationFocus, targetIDs.contains(focusedNodeID) {
                relationFocus = nil
            }
            pruneInvalidRelationHistory()
            save()
        }
        showFeedback(
            icon: "trash",
            tint: Color.red,
            message: "已删除 \(targetIDs.count) 个节点",
            canUndo: true
        )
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

    /// 请求打开新建节点确认草稿（点击任何「新建节点 / 添加子任务 / 添加条件分支」入口）。
    /// 纯 UI 状态：不改动 `data.nodes` / `data.links`，不落盘。
    @discardableResult
    func requestNewNode(projectID: UUID? = nil, parent: Node? = nil, kind: NodeKind = .task) -> Bool {
        let candidates: [UUID?] = [
            parent?.projectID,
            projectID,
            focusedProjectID,
            selectedProjectID,
            activeProjects.first?.id,
            data.projects.first?.id,
        ]
        guard let pid = candidates.compactMap({ $0 }).first(where: { project(with: $0) != nil }),
              let targetProject = project(with: pid) else { return false }

        let cal = Calendar.current
        let start: Date
        let end: Date
        if let parent {
            let parentDay = cal.startOfDay(for: parent.end)
            start = cal.date(byAdding: .day, value: 1, to: parentDay) ?? parent.end
            end = cal.date(byAdding: .day, value: 3, to: start) ?? start
        } else {
            let today = cal.startOfDay(for: nowProvider())
            start = today
            end = today
        }

        let predecessor: Node? = {
            guard parent == nil, let selected = selectedNodeID else { return nil }
            return node(with: selected)
        }()

        let parentProceedingID: UUID? = parent?.proceedingID.flatMap { id in
            targetProject.proceedings.contains(where: { $0.id == id }) ? id : nil
        }
        let proceedingID = parentProceedingID ?? targetProject.proceedings.last?.id

        pendingNewNodeDraft = NewNodeDraft(
            id: UUID(),
            projectID: pid,
            title: "",
            kind: kind,
            deadlineKind: .planned,
            start: start,
            end: end,
            includesTime: false,
            parentID: parent?.id,
            parentTitle: parent?.title,
            predecessorNodeID: predecessor?.id,
            predecessorTitle: predecessor?.title,
            linkToPredecessor: predecessor != nil,
            proceedingID: proceedingID,
            notes: "",
            reminderPreset: nil
        )
        return true
    }

    @discardableResult
    func commitNewNodeDraft(_ draft: NewNodeDraft) -> Node? {
        let trimmedTitle = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty,
              let targetProject = project(with: draft.projectID) else { return nil }

        let normalizedEnd = draft.kind == .milestone ? draft.start : max(draft.start, draft.end)
        let validProceedingID = draft.proceedingID.flatMap { id in
            targetProject.proceedings.contains(where: { $0.id == id }) ? id : nil
        }
        let validParentID = draft.parentID.flatMap { id in
            node(with: id) != nil ? id : nil
        }
        let initialReminders: [ReminderRule]
        if let preset = draft.reminderPreset {
            initialReminders = preset.makeRules()
        } else if draft.deadlineKind == .statutory && reminderScheduler.autoStatutorySafetyNet {
            initialReminders = ReminderRule.statutorySafetyLadder()
        } else {
            initialReminders = []
        }

        let mutationSource: AuditActionSource = (draft.parentID != nil) ? .createChildNode : .createNode
        let createdNode = performAuditedMutation(source: mutationSource) {
            let node = Node(
                title: trimmedTitle,
                projectID: draft.projectID,
                kind: draft.kind,
                status: .notStarted,
                start: draft.start,
                end: normalizedEnd,
                includesTime: draft.includesTime,
                deadlineKind: draft.deadlineKind,
                parentID: validParentID,
                reminders: initialReminders,
                notes: draft.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : draft.notes,
                proceedingID: validProceedingID
            )
            data.nodes.append(node)
            if draft.linkToPredecessor,
               let predID = draft.predecessorNodeID,
               self.node(with: predID) != nil {
                data.links.append(
                    NodeLink(
                        sourceNodeID: predID,
                        targetNodeID: node.id,
                        kind: .dependency,
                        note: "",
                        notifyOnSourceDone: false
                    )
                )
            }
            pendingNewNodeDraft = nil
            selectedNodeID = node.id
            save()
            return node
        }
        showFeedback(
            icon: "plus.circle.fill",
            tint: .accentColor,
            message: "已创建节点「\(createdNode.title)」",
            canUndo: true
        )
        return createdNode
    }

    func cancelNewNodeDraft() {
        pendingNewNodeDraft = nil
    }

    /// 新建节点。若当前无任何项目或显式传入的 projectID 不存在，返回 nil 且不写入孤儿节点。
    /// 若当前有选中节点，默认将其设为新节点的先决依赖（写入 data.links）。
    @discardableResult
    func addNode(title: String = "新节点", projectID: UUID? = nil) -> Node? {
        let resolvedProjectID: UUID?
        if let projectID {
            resolvedProjectID = project(with: projectID) != nil ? projectID : nil
        } else {
            let candidates: [UUID?] = [
                focusedProjectID,
                selectedProjectID,
                activeProjects.first?.id,
                data.projects.first?.id,
            ]
            resolvedProjectID = candidates.compactMap { $0 }.first { project(with: $0) != nil }
        }
        guard let pid = resolvedProjectID else { return nil }

        return performAuditedMutation(source: .createNode) {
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
    }

    /// 为父节点快速追加子任务或条件分支（单帧撤销、单次落盘、单条 `.createChildNode` 审计记录）。
    func addChildNode(parent: Node, kind: NodeKind) {
        guard project(with: parent.projectID) != nil else { return }
        let cal = Calendar.current
        let start = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: parent.end)) ?? parent.end
        let end = cal.date(byAdding: .day, value: 3, to: start) ?? start
        performAuditedMutation(source: .createChildNode) {
            selectedNodeID = nil
            guard var created = addNode(
                title: kind == .branch ? "新条件分支" : "新子任务",
                projectID: parent.projectID
            ) else {
                return
            }
            created.kind = kind
            created.parentID = parent.id
            created.start = start
            created.end = end
            created.includesTime = false
            updateNode(created)
        }
    }

    /// 批量生成调解/和解分期履行里程碑节点（单帧撤销、一次落盘）。
    @discardableResult
    func generateInstallmentNodes(
        projectID: UUID,
        proceedingID: UUID? = nil,
        titlePrefix: String,
        firstDueDate: Date,
        periodCount: Int,
        dayOfMonth: Int,
        amountPerPeriod: Double,
        direction: PaymentDirection,
        deadlineKind: DeadlineKind = .statutory,
        calendar: Calendar = .current
    ) -> [Node] {
        guard let targetProject = project(with: projectID) else { return [] }
        let validatedProceedingID: UUID?
        if let proceedingID, targetProject.proceedings.contains(where: { $0.id == proceedingID }) {
            validatedProceedingID = proceedingID
        } else {
            validatedProceedingID = nil
        }
        let generated = InstallmentPlanGenerator.generateNodes(
            projectID: projectID,
            proceedingID: validatedProceedingID,
            titlePrefix: titlePrefix,
            firstDueDate: firstDueDate,
            periodCount: periodCount,
            dayOfMonth: dayOfMonth,
            amountPerPeriod: amountPerPeriod,
            direction: direction,
            deadlineKind: deadlineKind,
            calendar: calendar
        )
        guard !generated.isEmpty else { return [] }
        performAuditedMutation(source: .generateInstallments) {
            data.nodes.append(contentsOf: generated)
            save()
        }
        return generated
    }

    func deleteNode(_ nodeID: UUID) {
        let title = node(with: nodeID)?.title
        performAuditedMutation(source: .deleteNode) {
            data.nodes.removeAll { $0.id == nodeID }
            for i in data.nodes.indices where data.nodes[i].parentID == nodeID {
                data.nodes[i].parentID = nil
            }
            data.links.removeAll { $0.sourceNodeID == nodeID || $0.targetNodeID == nodeID }
            let remainingLinkIDs = Set(data.links.map(\.id))
            data.triggeredAlerts.removeAll {
                $0.sourceNodeID == nodeID
                    || $0.targetNodeID == nodeID
                    || !remainingLinkIDs.contains($0.linkID)
            }
            if selectedNodeID == nodeID { selectedNodeID = nil }
            if pendingDeleteNodeID == nodeID { pendingDeleteNodeID = nil }
            activeAlarms.removeAll { $0.nodeID == nodeID }
            if case .node(let focusedNodeID) = relationFocus, focusedNodeID == nodeID {
                relationFocus = nil
            }
            pruneInvalidRelationHistory()
            save()
        }
        let message = title.map { "已删除节点「\($0)」" } ?? "已删除节点"
        showFeedback(
            icon: "trash",
            tint: Color.red,
            message: message,
            canUndo: true
        )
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
        let effectiveMoveIntoFolder = moveIntoCaseFolder && !isWriteProtectedForSafety
        let boundFolder = effectiveMoveIntoFolder
            ? DocumentStoreService.resolveFolder(
                path: project?.folderPath,
                bookmarkData: project?.folderBookmarkData
            )
            : nil

        var seenPaths = Set(data.nodes[nodeIndex].attachments.map { canonicalDocumentPath(for: $0) })
        var pendingAttachments: [DocumentAttachment] = []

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
            pendingAttachments.append(attachment)
        }

        guard !pendingAttachments.isEmpty else { return }
        performAuditedMutation(source: .attachmentChange) {
            guard let liveIndex = data.nodes.firstIndex(where: { $0.id == nodeID }) else { return }
            data.nodes[liveIndex].attachments.append(contentsOf: pendingAttachments)
            save()
        }
    }

    func updateAttachment(nodeID: UUID, attachment: DocumentAttachment) {
        guard let nodeIndex = data.nodes.firstIndex(where: { $0.id == nodeID }),
              let attachmentIndex = data.nodes[nodeIndex].attachments.firstIndex(where: { $0.id == attachment.id })
        else { return }
        performAuditedMutation(
            source: .attachmentChange,
            coalescingKey: "attachment-\(attachment.id.uuidString)"
        ) {
            data.nodes[nodeIndex].attachments[attachmentIndex] = attachment
            save()
        }
    }

    func deleteAttachment(nodeID: UUID, attachmentID: UUID) {
        guard let nodeIndex = data.nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        guard data.nodes[nodeIndex].attachments.contains(where: { $0.id == attachmentID }) else { return }
        performAuditedMutation(source: .attachmentChange) {
            data.nodes[nodeIndex].attachments.removeAll { $0.id == attachmentID }
            save()
        }
    }

    // MARK: 文档外链（WPS 金山文档等云文档，链接式接入）

    /// 添加文档外链：名称为空或 URL 非法（非 http/https、无主机名）直接拒绝，不落盘。
    @discardableResult
    func addDocumentLink(nodeID: UUID, name: String, note: String? = nil, urlString: String) -> Bool {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, DocumentLink.isValid(trimmedURL) else { return false }
        guard let nodeIndex = data.nodes.firstIndex(where: { $0.id == nodeID }) else { return false }
        performAuditedMutation(source: .documentLinkChange) {
            data.nodes[nodeIndex].documentLinks.append(
                DocumentLink(
                    name: trimmedName,
                    note: note.trimmedNonEmpty,
                    urlString: trimmedURL
                )
            )
            save()
        }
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
        performAuditedMutation(
            source: .documentLinkChange,
            coalescingKey: "doclink-\(link.id.uuidString)"
        ) {
            var updated = link
            updated.name = trimmedName
            updated.note = updated.note.trimmedNonEmpty
            updated.urlString = trimmedURL
            data.nodes[nodeIndex].documentLinks[linkIndex] = updated
            save()
        }
        return true
    }

    func deleteDocumentLink(nodeID: UUID, linkID: UUID) {
        guard let nodeIndex = data.nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        guard data.nodes[nodeIndex].documentLinks.contains(where: { $0.id == linkID }) else { return }
        performAuditedMutation(source: .documentLinkChange) {
            data.nodes[nodeIndex].documentLinks.removeAll { $0.id == linkID }
            save()
        }
    }

    func relocateAttachment(nodeID: UUID, attachmentID: UUID, newURL: URL) {
        guard let nodeIndex = data.nodes.firstIndex(where: { $0.id == nodeID }),
              let attachmentIndex = data.nodes[nodeIndex].attachments.firstIndex(where: { $0.id == attachmentID })
        else { return }
        performAuditedMutation(source: .attachmentChange) {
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
    }

    // MARK: - 人员库（Person / 当事人引用 / 人员关系）

    /// 人员 id → 姓名，供各视图把当事人引用解析为文本。
    var personNameMap: [UUID: String] {
        ensureIndexCache()
        return personNameMapCache
    }

    func person(id: UUID) -> Person? {
        ensureIndexCache()
        return personByIDCache[id]
    }

    /// 某人参与的全部案件（项目 + 该案的当事人引用），按项目顺序。
    func participations(forPerson id: UUID) -> [(project: Project, reference: PartyReference)] {
        ensureIndexCache()
        return participationsByPersonIDCache[id] ?? []
    }

    /// 某人作为经办人员（代理律师 / 内部联系人）参与的全部案件，按项目顺序。
    func handlerParticipations(forPerson id: UUID) -> [(project: Project, handler: CaseHandlerReference)] {
        ensureIndexCache()
        return handlerParticipationsByPersonIDCache[id] ?? []
    }

    func referenceCount(forPerson id: UUID) -> Int {
        ensureIndexCache()
        return referenceCountByPersonIDCache[id] ?? 0
    }

    /// 某人参与的不重复案件总数（合并诉讼当事人与经办人员角色）。
    func caseCount(forPerson id: UUID) -> Int {
        ensureIndexCache()
        let partyIDs = (participationsByPersonIDCache[id] ?? []).map(\.project.id)
        let handlerIDs = (handlerParticipationsByPersonIDCache[id] ?? []).map(\.project.id)
        if handlerIDs.isEmpty { return partyIDs.count }
        if partyIDs.isEmpty { return handlerIDs.count }
        var seen = Set(partyIDs)
        for pid in handlerIDs { seen.insert(pid) }
        return seen.count
    }

    /// 统一筛选弹窗用的人员分组列表：仅包含至少关联 1 个案件的人员，
    /// 分为「诉讼当事人 / 代理律师 / 内部联系人」，组内按涉案数降序、姓名升序排列。
    var filterablePersonsGrouped: [(title: String, persons: [Person])] {
        ensureIndexCache()
        var partiesBucket: [(person: Person, count: Int)] = []
        var lawyersBucket: [(person: Person, count: Int)] = []
        var internalsBucket: [(person: Person, count: Int)] = []

        for person in data.persons {
            let partyEntries = participationsByPersonIDCache[person.id] ?? []
            let handlerEntries = handlerParticipationsByPersonIDCache[person.id] ?? []
            guard !partyEntries.isEmpty || !handlerEntries.isEmpty else { continue }

            let count = caseCount(forPerson: person.id)
            let hasLawyerHandler = handlerEntries.contains {
                $0.handler.role == .ourLawyer || $0.handler.role == .opposingLawyer
            }
            let hasInternalHandler = handlerEntries.contains {
                $0.handler.role == .internalContact
            }

            if person.kind == .lawyer || (partyEntries.isEmpty && hasLawyerHandler) {
                lawyersBucket.append((person, count))
            } else if person.kind == .internalContact || (partyEntries.isEmpty && hasInternalHandler) {
                internalsBucket.append((person, count))
            } else {
                partiesBucket.append((person, count))
            }
        }

        func sortedPersons(_ items: [(person: Person, count: Int)]) -> [Person] {
            items.sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                if lhs.person.name != rhs.person.name { return lhs.person.name < rhs.person.name }
                return uuidLessThan(lhs.person.id, rhs.person.id)
            }.map(\.person)
        }

        var result: [(title: String, persons: [Person])] = []
        let parties = sortedPersons(partiesBucket)
        if !parties.isEmpty { result.append((title: "诉讼当事人", persons: parties)) }
        let lawyers = sortedPersons(lawyersBucket)
        if !lawyers.isEmpty { result.append((title: "代理律师", persons: lawyers)) }
        let internals = sortedPersons(internalsBucket)
        if !internals.isEmpty { result.append((title: "内部联系人", persons: internals)) }
        return result
    }

    // MARK: - 利害冲突（纯派生 + O(1) 缓存读取）

    /// 全部利害冲突（默认纳入历史归档案；缓存按 dataRevision + includeArchived 失效）。
    func interestConflicts(includeArchived: Bool = true) -> [InterestConflict] {
        ensureConflictCache(includeArchived: includeArchived)
        return conflictCacheAll
    }

    /// 涉及某人的冲突（直接冲突、关联方冲突与代理律师软提示的双向两端都计入）。
    func interestConflicts(involvingPerson personID: UUID, includeArchived: Bool = true) -> [InterestConflict] {
        ensureConflictCache(includeArchived: includeArchived)
        return conflictCacheByPersonID[personID] ?? []
    }

    /// 仅实质利害冲突（排除经办律师侧软提示 `isSoftHint`）。
    func substantiveInterestConflicts(includeArchived: Bool = true) -> [InterestConflict] {
        interestConflicts(includeArchived: includeArchived).filter { !$0.isSoftHint }
    }

    /// 涉及某人的实质利害冲突（排除经办律师侧软提示 `isSoftHint`）。
    func substantiveInterestConflicts(involvingPerson personID: UUID, includeArchived: Bool = true) -> [InterestConflict] {
        interestConflicts(involvingPerson: personID, includeArchived: includeArchived).filter { !$0.isSoftHint }
    }

    /// 保存前的草稿实时预检（不落盘、不影响撤销栈）。
    func interestConflictsForDraft(
        projectID: UUID?,
        draftParties: [PartyReference],
        draftHandlers: [CaseHandlerReference] = [],
        draftName: String? = nil
    ) -> [InterestConflict] {
        InterestConflictEngine.detectForDraft(
            projectID: projectID,
            draftParties: draftParties,
            draftHandlers: draftHandlers,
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
        ensureIndexCache()
        if let primary = project.primaryParty,
           let name = personByIDCache[primary.personId]?.name,
           !name.isEmpty {
            if let role = primary.role {
                return "\(role.label) \(name)"
            }
            return name
        }
        return project.clientDisplayText
    }

    @discardableResult
    func addPerson(
        name: String,
        kind: PersonKind = .natural,
        phone: String? = nil,
        note: String? = nil,
        lawFirm: String? = nil,
        aliases: [String] = []
    ) -> Person {
        performAuditedMutation(source: .createPerson) {
            let person = Person(
                name: name,
                kind: kind,
                phone: phone,
                note: note,
                lawFirm: lawFirm,
                aliases: aliases
            )
            data.persons.append(person)
            save()
            return person
        }
    }

    func updatePerson(_ person: Person, debounced: Bool = false) {
        guard let index = data.persons.firstIndex(where: { $0.id == person.id }) else { return }
        performAuditedMutation(
            source: .editPerson,
            coalescingKey: "person-\(person.id.uuidString)",
            coalesceAudit: debounced
        ) {
            var sanitized = person
            sanitized.name = sanitized.name.trimmedNonEmpty ?? data.persons[index].name
            sanitized.phone = sanitized.phone.trimmedNonEmpty
            sanitized.note = sanitized.note.trimmedNonEmpty
            sanitized.lawFirm = sanitized.lawFirm.trimmedNonEmpty
            let primaryKey = sanitized.name.lowercased()
            var seen: Set<String> = []
            sanitized.aliases = sanitized.aliases.compactMap { raw in
                guard let trimmed = raw.trimmedNonEmpty else { return nil }
                let key = trimmed.lowercased()
                guard key != primaryKey, seen.insert(key).inserted else { return nil }
                return trimmed
            }
            data.persons[index] = sanitized
            if debounced {
                saveDebounced()
            } else {
                save()
            }
        }
    }

    func updatePerson(
        id: UUID,
        name: String,
        kind: PersonKind,
        phone: String? = nil,
        note: String? = nil,
        lawFirm: String? = nil,
        aliases: [String] = [],
        debounced: Bool = false
    ) {
        guard var existing = person(id: id) else { return }
        if let trimmedName = name.trimmedNonEmpty {
            existing.name = trimmedName
        }
        existing.kind = kind
        existing.phone = phone.trimmedNonEmpty
        existing.note = note.trimmedNonEmpty
        existing.lawFirm = lawFirm.trimmedNonEmpty
        existing.aliases = aliases
        updatePerson(existing, debounced: debounced)
    }

    /// 无损合并重复人员：将 `sourceID` 的姓名/别名、联系方式、律所、备注合并到 `targetID`，
    /// 并将全部案件当事人、经办人员、代理绑定与人物关系无损迁移到 `targetID`（自动去重并校验阵营兼容），
    /// 最后移除 `sourceID` 并同步 UI 焦点。单次原子审计帧，支持 `⌘Z` 一键撤销。
    @discardableResult
    func mergePerson(sourceID: UUID, into targetID: UUID) -> Bool {
        guard !isNewerSchemaProtected,
              sourceID != targetID,
              let source = person(id: sourceID),
              let targetIndex = data.persons.firstIndex(where: { $0.id == targetID })
        else { return false }

        let targetName = data.persons[targetIndex].name

        performAuditedMutation(
            source: .mergePerson,
            summaryHint: "将人员「\(source.name)」无损合并至「\(targetName)」"
        ) {
            // 1. Metadata merge onto target
            var target = data.persons[targetIndex]
            let primaryKey = target.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            var seenAliasKeys: Set<String> = []
            var mergedAliases: [String] = []
            for candidate in target.aliases + [source.name] + source.aliases {
                guard let trimmed = candidate.trimmedNonEmpty else { continue }
                let key = trimmed.lowercased()
                guard key != primaryKey, seenAliasKeys.insert(key).inserted else { continue }
                mergedAliases.append(trimmed)
            }
            target.aliases = mergedAliases
            if target.phone.trimmedNonEmpty == nil {
                target.phone = source.phone.trimmedNonEmpty
            }
            if target.lawFirm.trimmedNonEmpty == nil {
                target.lawFirm = source.lawFirm.trimmedNonEmpty
            }
            if let srcNote = source.note.trimmedNonEmpty {
                if let existingNote = target.note.trimmedNonEmpty {
                    if !existingNote.contains(srcNote) {
                        target.note = "\(existingNote)\n\(srcNote)"
                    }
                } else {
                    target.note = srcNote
                }
            }
            data.persons[targetIndex] = target

            // 2. Migrate data.projects references without data loss
            for pIdx in data.projects.indices {
                var rewrittenParties: [PartyReference] = []
                var targetPartyIdx: Int? = nil
                for var party in data.projects[pIdx].parties {
                    if party.personId == sourceID {
                        party.personId = targetID
                    }
                    if party.personId == targetID {
                        if let existingIdx = targetPartyIdx {
                            if rewrittenParties[existingIdx].role == nil {
                                rewrittenParties[existingIdx].role = party.role
                            }
                            if rewrittenParties[existingIdx].side == nil {
                                rewrittenParties[existingIdx].side = party.side
                            }
                        } else {
                            targetPartyIdx = rewrittenParties.count
                            rewrittenParties.append(party)
                        }
                    } else {
                        rewrittenParties.append(party)
                    }
                }
                data.projects[pIdx].parties = rewrittenParties

                let partySideByPersonID: [UUID: PartySide?] = Dictionary(
                    rewrittenParties.map { ($0.personId, $0.side) },
                    uniquingKeysWith: { first, _ in first }
                )
                struct HandlerKey: Hashable {
                    let personId: UUID
                    let role: CaseHandlerRole
                }
                var rewrittenHandlers: [CaseHandlerReference] = []
                var handlerIdxByKey: [HandlerKey: Int] = [:]
                for var handler in data.projects[pIdx].handlers {
                    if handler.personId == sourceID {
                        handler.personId = targetID
                    }
                    if handler.representedPartyPersonId == sourceID {
                        handler.representedPartyPersonId = targetID
                    }
                    if let repID = handler.representedPartyPersonId {
                        if let partySide = partySideByPersonID[repID],
                           CaseSideSync.canRepresent(role: handler.role, partySide: partySide) {
                            // keep compatible binding
                        } else {
                            handler.representedPartyPersonId = nil
                        }
                    }
                    let key = HandlerKey(personId: handler.personId, role: handler.role)
                    if let existingIdx = handlerIdxByKey[key] {
                        if rewrittenHandlers[existingIdx].representedPartyPersonId == nil,
                           let repID = handler.representedPartyPersonId {
                            rewrittenHandlers[existingIdx].representedPartyPersonId = repID
                        }
                        if let incomingNote = handler.note.trimmedNonEmpty {
                            if let currentNote = rewrittenHandlers[existingIdx].note.trimmedNonEmpty {
                                if !currentNote.contains(incomingNote) {
                                    rewrittenHandlers[existingIdx].note = "\(currentNote)；\(incomingNote)"
                                }
                            } else {
                                rewrittenHandlers[existingIdx].note = incomingNote
                            }
                        }
                    } else {
                        handlerIdxByKey[key] = rewrittenHandlers.count
                        rewrittenHandlers.append(handler)
                    }
                }
                data.projects[pIdx].handlers = rewrittenHandlers
            }

            // 3. Migrate data.personRelations
            struct RelationKey: Hashable {
                let fromId: UUID
                let toId: UUID
                let type: PersonRelationType
            }
            var migratedRelations: [PersonRelation] = []
            var relationIdxByKey: [RelationKey: Int] = [:]
            for var rel in data.personRelations {
                if rel.fromId == sourceID { rel.fromId = targetID }
                if rel.toId == sourceID { rel.toId = targetID }
                guard rel.fromId != rel.toId else { continue }
                let key = RelationKey(fromId: rel.fromId, toId: rel.toId, type: rel.type)
                if let existingIdx = relationIdxByKey[key] {
                    if let incomingNote = rel.note.trimmedNonEmpty {
                        if let existingNote = migratedRelations[existingIdx].note.trimmedNonEmpty {
                            if !existingNote.contains(incomingNote) {
                                migratedRelations[existingIdx].note = "\(existingNote)；\(incomingNote)"
                            }
                        } else {
                            migratedRelations[existingIdx].note = incomingNote
                        }
                    }
                } else {
                    relationIdxByKey[key] = migratedRelations.count
                    migratedRelations.append(rel)
                }
            }
            data.personRelations = migratedRelations

            // 4. Delete source and clean UI selections
            data.persons.removeAll { $0.id == sourceID }
            if selectedPersonID == sourceID {
                selectedPersonID = targetID
            }
            if caseFilter.personIDs.remove(sourceID) != nil {
                caseFilter.personIDs.insert(targetID)
            }
            if case .some(.person(let focusedID)) = relationFocus, focusedID == sourceID {
                relationFocus = .person(targetID)
            }
            let rewriteFocus: (RelationFocus) -> RelationFocus = { entry in
                if case .person(let id) = entry, id == sourceID {
                    return .person(targetID)
                }
                return entry
            }
            relationBackStack = Self.deduplicatingAdjacentHistory(
                relationBackStack.map(rewriteFocus).filter { isValidRelationFocus($0) }
            )
            relationForwardStack = Self.deduplicatingAdjacentHistory(
                relationForwardStack.map(rewriteFocus).filter { isValidRelationFocus($0) }
            )
            if let relationFocus {
                while relationBackStack.last == relationFocus {
                    relationBackStack.removeLast()
                }
                while relationForwardStack.last == relationFocus {
                    relationForwardStack.removeLast()
                }
            }
            save()
        }

        showFeedback(
            icon: "arrow.triangle.merge",
            tint: .accentColor,
            message: "已将「\(source.name)」合并至「\(targetName)」",
            canUndo: true,
            duration: 4.0
        )
        return true
    }

    /// 删除人员：连同其在各项目的当事人引用、经办人员引用、以及涉及他的人员关系一并移除。
    /// 调用方（UI）须先向用户列出受影响案件并取得确认。
    func deletePerson(id: UUID) {
        let name = person(id: id)?.name
        performAuditedMutation(source: .deletePerson) {
            data.persons.removeAll { $0.id == id }
            for index in data.projects.indices {
                data.projects[index].parties.removeAll { $0.personId == id }
                data.projects[index].handlers.removeAll { $0.personId == id }
                for hIdx in data.projects[index].handlers.indices
                where data.projects[index].handlers[hIdx].representedPartyPersonId == id {
                    data.projects[index].handlers[hIdx].representedPartyPersonId = nil
                }
            }
            data.personRelations.removeAll { $0.fromId == id || $0.toId == id }
            if selectedPersonID == id { selectedPersonID = nil }
            caseFilter.personIDs.remove(id)
            if case .some(.person(let focusedID)) = relationFocus, focusedID == id {
                relationFocus = nil
            }
            pruneInvalidRelationHistory()
            save()
        }
        let message = name.map { "已删除人员「\($0)」" } ?? "已删除人员"
        showFeedback(
            icon: "trash",
            tint: Color.red,
            message: message,
            canUndo: true
        )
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
        return performAuditedMutation(source: .createRelation) {
            let relation = PersonRelation(fromId: fromId, toId: toId, type: type, note: note)
            data.personRelations.append(relation)
            save()
            return relation
        }
    }

    func deleteRelation(id: UUID) {
        performAuditedMutation(source: .deleteRelation) {
            data.personRelations.removeAll { $0.id == id }
            save()
        }
    }

    func toggleArchiveProject(_ projectID: UUID) {
        guard let index = data.projects.firstIndex(where: { $0.id == projectID }) else { return }
        let name = data.projects[index].name
        let targetSource: AuditActionSource = (data.projects[index].caseStatus == .closed)
            ? .unarchiveProject
            : .archiveProject
        let isArchived = performAuditedMutation(source: targetSource) {
            data.projects[index].caseStatus = data.projects[index].caseStatus == .closed ? .active : .closed
            if data.projects[index].isArchived {
                caseFilter.selectedProjectIDs.remove(projectID)
                let archivedNodeIDs = Set(data.nodes.filter { $0.projectID == projectID }.map(\.id))
                activeAlarms.removeAll { archivedNodeIDs.contains($0.nodeID) }
            }
            let archivedNow = data.projects[index].isArchived
            save()
            return archivedNow
        }
        showFeedback(
            icon: "archivebox",
            tint: Color.blue,
            message: isArchived ? "已归档「\(name)」" : "已恢复「\(name)」",
            canUndo: true
        )
    }

    func deleteProject(_ projectID: UUID) {
        let name = project(with: projectID)?.name
        performAuditedMutation(source: .deleteProject) {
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
            for i in data.savedCaseGroups.indices {
                data.savedCaseGroups[i].projectIDs.removeAll { $0 == projectID }
            }
            data.projects.removeAll { $0.id == projectID }
            caseFilter.selectedProjectIDs.remove(projectID)
            if selectedProjectID == projectID { selectedProjectID = nil }
            if focusedProjectID == projectID { focusedProjectID = nil }
            if dossierProjectID == projectID { dossierProjectID = nil }
            if recentProjectIDs.contains(projectID) {
                recentProjectIDs.removeAll { $0 == projectID }
                persistRecentProjectIDs()
            }
            if pinnedProjectIDs.contains(projectID) {
                pinnedProjectIDs.removeAll { $0 == projectID }
                persistPinnedProjectIDs()
            }
            if let selectedNodeID, removedNodeIDs.contains(selectedNodeID) {
                self.selectedNodeID = nil
            }
            if let pendingDeleteNodeID, removedNodeIDs.contains(pendingDeleteNodeID) {
                self.pendingDeleteNodeID = nil
            }
            activeAlarms.removeAll { removedNodeIDs.contains($0.nodeID) }
            switch relationFocus {
            case .some(.node(let nodeID)) where removedNodeIDs.contains(nodeID):
                relationFocus = nil
            case .some(.project(let focusedProjectID)) where focusedProjectID == projectID:
                relationFocus = nil
            default:
                break
            }
            pruneInvalidRelationHistory()
            if editingProjectID == projectID { editingProjectID = nil }
            save()
        }
        let message = name.map { "已删除「\($0)」" } ?? "已删除\(vocabulary.projectNoun)"
        showFeedback(
            icon: "trash",
            tint: Color.red,
            message: message,
            canUndo: true
        )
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
        let link = performAuditedMutation(source: .createNodeLink) {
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
        showFeedback(
            icon: "link.badge.plus",
            tint: Color.accentColor,
            message: "已建立关联",
            canUndo: true
        )
        return link
    }

    func updateLink(_ link: NodeLink) {
        guard let index = data.links.firstIndex(where: { $0.id == link.id }) else { return }
        guard link.sourceNodeID != link.targetNodeID else { return }
        ensureIndexCache()
        let duplicate = (linksByNodeIDCache[link.sourceNodeID] ?? []).contains {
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
        performAuditedMutation(
            source: .editNodeLink,
            coalescingKey: "link-\(link.id.uuidString)"
        ) {
            data.links[index] = link
            save()
        }
    }

    func deleteLink(_ linkID: UUID) {
        performAuditedMutation(source: .deleteNodeLink) {
            data.links.removeAll { $0.id == linkID }
            data.triggeredAlerts.removeAll { $0.linkID == linkID }
            save()
        }
        showFeedback(
            icon: "link.badge.minus",
            tint: Color.secondary,
            message: "已移除关联",
            canUndo: true
        )
    }

    func resolveAlert(_ alertID: UUID) {
        guard let index = data.triggeredAlerts.firstIndex(where: { $0.id == alertID }) else { return }
        performAuditedMutation(source: .resolveAlert) {
            data.triggeredAlerts[index].isResolved = true
            save()
        }
    }

    func resolveAllAlerts(ids: Set<UUID>? = nil) {
        let matchingIndices = data.triggeredAlerts.indices.filter { index in
            let alert = data.triggeredAlerts[index]
            guard !alert.isResolved else { return false }
            if let ids { return ids.contains(alert.id) }
            return true
        }
        guard !matchingIndices.isEmpty else { return }
        performAuditedMutation(
            source: .resolveAlert,
            summaryHint: "批量将 \(matchingIndices.count) 条跨案联动提醒标为已读"
        ) {
            for index in matchingIndices {
                data.triggeredAlerts[index].isResolved = true
            }
            save()
        }
        showFeedback(
            icon: "checkmark.circle.fill",
            tint: Color.green,
            message: "已将 \(matchingIndices.count) 条联动提醒标为已读",
            canUndo: true,
            duration: 3.5
        )
    }

    // MARK: - 清单与提醒操作

    func toggleChecklistItem(nodeID: UUID, itemID: UUID) {
        guard var node = node(with: nodeID),
              let itemIndex = node.checklist.firstIndex(where: { $0.id == itemID }) else { return }
        node.checklist[itemIndex].isDone.toggle()
        performAuditedMutation(source: .checklistChange) {
            updateNode(node)
        }
    }

    func addChecklistItem(nodeID: UUID, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var node = node(with: nodeID) else { return }
        node.checklist.append(ChecklistItem(title: trimmed, isDone: false))
        performAuditedMutation(source: .checklistChange) {
            updateNode(node)
        }
    }

    func deleteChecklistItem(nodeID: UUID, itemID: UUID) {
        guard var node = node(with: nodeID) else { return }
        node.checklist.removeAll { $0.id == itemID }
        performAuditedMutation(source: .checklistChange) {
            updateNode(node)
        }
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
        performAuditedMutation(source: .reminderChange) {
            updateNode(node)
        }
    }

    func addReminder(nodeID: UUID, rule: ReminderRule) {
        guard var node = node(with: nodeID) else { return }
        node.reminders.append(rule)
        performAuditedMutation(source: .reminderChange) {
            updateNode(node)
        }
    }

    func dismissReminder(nodeID: UUID, ruleID: UUID) {
        guard var node = node(with: nodeID),
              let ruleIndex = node.reminders.firstIndex(where: { $0.id == ruleID }) else { return }
        node.reminders[ruleIndex].isDismissed = true
        performAuditedMutation(source: .reminderChange) {
            updateNode(node)
        }
    }

    func deleteReminder(nodeID: UUID, ruleID: UUID) {
        guard var node = node(with: nodeID) else { return }
        node.reminders.removeAll { $0.id == ruleID }
        performAuditedMutation(source: .reminderChange) {
            updateNode(node)
        }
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
        performAuditedMutation(source: .reminderChange) {
            updateNode(node)
        }
        activeAlarms.removeAll { $0.nodeID == nodeID && $0.ruleID == ruleID }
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
                alarmKey(
                    nodeID: nodeID,
                    ruleID: ruleID,
                    triggerDate: alarmTriggerDate(nodeID: nodeID, ruleID: ruleID)
                )
            )
        } else {
            for alarm in activeAlarms where alarm.nodeID == nodeID {
                acknowledgedAlarmKeys.insert(
                    alarmKey(nodeID: alarm.nodeID, ruleID: alarm.ruleID, triggerDate: alarm.triggerDate)
                )
            }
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
            guard let project = project(with: node.projectID), !project.isArchived else { continue }
            for rule in node.reminders where !rule.isDismissed {
                let triggerDate = rule.triggerDate(
                    for: node,
                    morningHour: morningHour,
                    morningMinute: morningMinute
                )
                guard triggerDate <= now, triggerDate >= windowStart else { continue }
                let resolved = rule.resolvedUrgency(
                    for: node,
                    siblingRules: node.reminders,
                    now: now,
                    morningHour: morningHour,
                    morningMinute: morningMinute
                )
                guard resolved.urgency == .alarm else { continue }
                let escalation = resolved.state
                let key = alarmKey(nodeID: node.id, ruleID: rule.id, triggerDate: triggerDate)
                guard !acknowledgedAlarmKeys.contains(key) else { continue }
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

    private func alarmKey(nodeID: UUID, ruleID: UUID, triggerDate: Date) -> String {
        "\(nodeID.uuidString)-\(ruleID.uuidString)-\(Int(triggerDate.timeIntervalSince1970))"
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
