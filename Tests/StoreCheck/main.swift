// Netlas v2 Models & Store 综合自检（不进 app 包）：
// 覆盖空存储、法律种子数据、持久化往返、损坏回退、v0/v1→v2 迁移、有向无环校验、
// 跨案完成联动告警幂等性、逾期与倒计时、案件归档过滤与删除级联清理、提醒触发时间计算。
import Foundation

@MainActor
var failures = 0
@MainActor
func check(_ label: String, _ cond: Bool) {
    print((cond ? "PASS" : "FAIL") + "  \(label)")
    if !cond { failures += 1 }
}

func makeDate(_ y: Int, _ m: Int, _ d: Int, hour: Int = 12, minute: Int = 0, calendar: Calendar = .current) -> Date {
    var c = DateComponents()
    c.year = y
    c.month = m
    c.day = d
    c.hour = hour
    c.minute = minute
    c.second = 0
    return calendar.date(from: c)!
}

@MainActor
func runStoreChecks() {
let calendar = Calendar.current
let anchorNow = makeDate(2026, 12, 6, hour: 10, minute: 0, calendar: calendar)

let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("netlas-v2-test-\(UUID().uuidString)")
try! FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
let url = tmp.appendingPathComponent("data.json")
let fileStore = JSONFileStore(fileURL: url)

// 1. 空文件返回 nil
check("1. 空文件返回 nil", (try? fileStore.load()) == nil)

// 2. 法律种子数据结构校验（4 案件、15 节点、连线、初始联动提醒、schemaVersion=2）
let seed = AppData.seed()
check("2.1 schemaVersion == 3", seed.schemaVersion == 3)
check("2.2 种子包含 4 个案件", seed.projects.count == 4)
check("2.3 种子包含 15 个节点", seed.nodes.count == 15)
check("2.4 种子包含跨案与案内部连线", seed.links.count == 11)
check("2.5 种子包含 1 条未处理的跨案初始提醒", seed.triggeredAlerts.count == 1 && !seed.triggeredAlerts[0].isResolved)
check("2.6 华盛案元数据完整",
      seed.projects.first { $0.id == AppData.huashengProjectID }?.caseNumber == "(2026)京0105民初12890号"
      && seed.projects.first { $0.id == AppData.huashengProjectID }?.court == "北京市朝阳区人民法院"
      && seed.projects.first { $0.id == AppData.huashengProjectID }?.parties.first?.personId == AppData.huashengPersonID
      && seed.persons.first { $0.id == AppData.huashengPersonID }?.name == "华盛建工集团")
check("2.7 华盛案含两个条件分支子节点",
      seed.nodes.filter { $0.parentID == AppData.SeedIDs.huashengJudgment && $0.kind == .branch }.count == 2)
check("2.8 2024 历史归档案件元数据完整",
      seed.projects.first { $0.id == AppData.huashengArchive2024ProjectID }?.name == "华盛2024诉前财产保全案"
      && seed.projects.first { $0.id == AppData.huashengArchive2024ProjectID }?.caseNumber == "(2024)京0105财保1128号"
      && seed.projects.first { $0.id == AppData.huashengArchive2024ProjectID }?.parties.first?.personId == AppData.huashengPersonID
      && seed.projects.first { $0.id == AppData.huashengArchive2024ProjectID }?.court == "北京市朝阳区人民法院"
      && seed.projects.first { $0.id == AppData.huashengArchive2024ProjectID }?.isArchived == true)

let archiveHubFocus = RelationFocus.node(AppData.SeedIDs.huashengPreservation)
let archiveVisibleSubgraph = RelationGraphEngine.extract(
    query: RelationQuery(focus: archiveHubFocus, maxHops: 2, includeArchived: true),
    data: seed,
    now: anchorNow
)
check("2.9 includeArchived 时 2026 节点可穿透到 2024 归档节点",
      archiveVisibleSubgraph.items.contains { $0.id == AppData.SeedIDs.huashengArchiveSeizure && $0.isArchived }
      && archiveVisibleSubgraph.items.contains { $0.id == AppData.SeedIDs.huashengArchiveInventory && $0.isArchived }
      && archiveVisibleSubgraph.hiddenArchivedCount == 0)

let archiveHiddenSubgraph = RelationGraphEngine.extract(
    query: RelationQuery(focus: archiveHubFocus, maxHops: 2, includeArchived: false),
    data: seed,
    now: anchorNow
)
check("2.10 关闭归档穿透时隐藏 2024 归档节点并报告隐藏数量",
      archiveHiddenSubgraph.items.allSatisfy { !$0.isArchived }
      && archiveHiddenSubgraph.hiddenArchivedCount > 0)

let search2024 = RelationGraphEngine.search(query: "2024", data: seed, includeArchived: true)
check("2.11 快速检索「2024」命中历史归档案件",
      search2024.first?.focus == .project(AppData.huashengArchive2024ProjectID)
      && search2024.first?.isArchived == true)

let searchDocket = RelationGraphEngine.search(query: "财保1128", data: seed, includeArchived: true)
check("2.12 快速检索「财保1128」命中归档案号",
      searchDocket.contains { $0.focus == .project(AppData.huashengArchive2024ProjectID) })

let searchArchiveNote = RelationGraphEngine.search(query: "商铺不动产权证号", data: seed, includeArchived: true)
check("2.13 快速检索「商铺不动产权证号」命中跨案备注节点",
      searchArchiveNote.contains { $0.focus == .node(AppData.SeedIDs.huashengArchiveInventory) })

let unlimitedSubgraph = RelationGraphEngine.extract(
    query: RelationQuery(focus: archiveHubFocus, maxHops: nil, includeArchived: true),
    data: seed,
    now: anchorNow
)
check("2.14 maxHops 为 nil 时无上限遍历连通分量",
      (unlimitedSubgraph.items.map(\.hop).max() ?? 0) >= 2)

let allCasesSubgraph = RelationGraphEngine.extract(
    query: RelationQuery(
        focus: .project(AppData.huashengProjectID),
        maxHops: nil,
        includeArchived: true,
        includeAllCasesInProjectMode: true
    ),
    data: seed,
    now: anchorNow
)
check("2.15 全盘案件模式包含全部 4 个案件",
      allCasesSubgraph.items.count == seed.projects.count)

let allCasesActiveSubgraph = RelationGraphEngine.extract(
    query: RelationQuery(
        focus: .project(AppData.huashengProjectID),
        maxHops: nil,
        includeArchived: false,
        includeAllCasesInProjectMode: true
    ),
    data: seed,
    now: anchorNow
)
check("2.16 全盘案件模式关闭归档时仅含 3 个在办案件并报告 1 个隐藏归档",
      allCasesActiveSubgraph.items.count == 3
      && allCasesActiveSubgraph.hiddenArchivedCount == 1)

// 3. 保存 → 重载完整往返（保留 caseNumber / deadlineKind / includesTime / checklist / reminders / links / triggeredAlerts）
try! fileStore.save(seed)
let loaded = try! fileStore.load()!
check("3.1 重载 schemaVersion == 3", loaded.schemaVersion == 3)
check("3.2 重载保留案件案号与法院",
      loaded.projects.first { $0.id == AppData.xingheProjectID }?.caseNumber == "(2026)京仲案字第0419号"
      && loaded.projects.first { $0.id == AppData.xingheProjectID }?.court == "北京仲裁委员会")
let loadedHearing = loaded.nodes.first { $0.id == AppData.SeedIDs.huashengHearing }!
check("3.3 重载保留法定死线与时分精度",
      loadedHearing.deadlineKind == .statutory
      && loadedHearing.includesTime == true
      && loadedHearing.checklist.count == 4
      && loadedHearing.reminders.count == 4
      && loadedHearing.reminders.contains {
          $0.urgency == .alarm && $0.schedule == .minutesBefore(minutes: 30)
      }
      && loadedHearing.scopeSummary == "朝阳法院第14法庭出庭应诉；含举证质证与法庭辩论")
let loadedEvidence = loaded.nodes.first { $0.id == AppData.SeedIDs.huashengEvidence }!
check("3.4 重载保留清单完成进度 2/4",
      loadedEvidence.checklistProgress.done == 2 && loadedEvidence.checklistProgress.total == 4)
check("3.5 重载保留全部 links 与 triggeredAlerts",
      loaded.links == seed.links && loaded.triggeredAlerts == seed.triggeredAlerts)

// 4. 损坏文件抛错 & AppStore 回退种子不崩溃
try! "not valid json {{{".data(using: .utf8)!.write(to: url)
var threwOnCorrupt = false
do { _ = try fileStore.load() } catch { threwOnCorrupt = true }
check("4.1 损坏文件解码抛错", threwOnCorrupt)
let fallbackStore = AppStore(store: fileStore)
check("4.2 AppStore 遇到损坏文件安全回退种子",
      fallbackStore.didFallbackToSeed && fallbackStore.data.nodes.count == 15 && fallbackStore.lastError != nil)

// 5. v0 JSON（无 schemaVersion、无案件新字段）→ v2 迁移
let v0ProjectID = UUID()
let v0NodeID = UUID()
let v0JSON = """
{
  "projects": [
    {"id": "\(v0ProjectID.uuidString)", "name": "旧项目", "color": "blue"}
  ],
  "nodes": [
    {
      "id": "\(v0NodeID.uuidString)",
      "title": "旧节点",
      "projectID": "\(v0ProjectID.uuidString)",
      "kind": "task",
      "status": "inProgress",
      "start": "2026-12-01T12:00:00Z",
      "end": "2026-12-05T12:00:00Z"
    }
  ]
}
""".data(using: .utf8)!
try! v0JSON.write(to: url)
let migratedV0 = try! fileStore.load()!
check("5.1 v0 迁移到 schemaVersion == 3", migratedV0.schemaVersion == 3)
check("5.2 v0 项目默认 isArchived == false 且元数据为 nil",
      migratedV0.projects.count == 1
      && migratedV0.projects[0].isArchived == false
      && migratedV0.projects[0].caseNumber == nil)
check("5.3 v0 节点保留基本信息与默认新字段",
      migratedV0.nodes.count == 1
      && migratedV0.nodes[0].id == v0NodeID
      && migratedV0.nodes[0].deadlineKind == .planned
      && migratedV0.nodes[0].includesTime == false
      && migratedV0.links.isEmpty)

// 6. v1 JSON（含 dependencyIDs）→ v2 NodeLink(kind: .dependency) 迁移
let v1ProjID = UUID()
let v1NodeA = UUID()
let v1NodeB = UUID()
let v1Child = UUID()
let v1JSON = """
{
  "schemaVersion": 1,
  "projects": [
    {"id": "\(v1ProjID.uuidString)", "name": "旧版 v1 项目", "color": "purple"}
  ],
  "nodes": [
    {
      "id": "\(v1NodeA.uuidString)",
      "title": "阶段 A",
      "projectID": "\(v1ProjID.uuidString)",
      "kind": "phase",
      "status": "done",
      "start": "2026-12-01T12:00:00Z",
      "end": "2026-12-03T12:00:00Z",
      "dependencyIDs": [],
      "notes": "保留备注"
    },
    {
      "id": "\(v1Child.uuidString)",
      "title": "子任务 A1",
      "projectID": "\(v1ProjID.uuidString)",
      "kind": "task",
      "status": "done",
      "start": "2026-12-02T12:00:00Z",
      "end": "2026-12-02T12:00:00Z",
      "parentID": "\(v1NodeA.uuidString)",
      "dependencyIDs": []
    },
    {
      "id": "\(v1NodeB.uuidString)",
      "title": "任务 B",
      "projectID": "\(v1ProjID.uuidString)",
      "kind": "task",
      "status": "notStarted",
      "start": "2026-12-04T12:00:00Z",
      "end": "2026-12-08T12:00:00Z",
      "dependencyIDs": ["\(v1NodeA.uuidString)"]
    }
  ]
}
""".data(using: .utf8)!
try! v1JSON.write(to: url)
let migratedV1 = try! fileStore.load()!
check("6.1 v1 迁移到 schemaVersion == 3", migratedV1.schemaVersion == 3)
check("6.2 v1 dependencyIDs 迁移为 NodeLink(.dependency)",
      migratedV1.links.count == 1
      && migratedV1.links[0].sourceNodeID == v1NodeA
      && migratedV1.links[0].targetNodeID == v1NodeB
      && migratedV1.links[0].kind == .dependency
      && migratedV1.links[0].notifyOnSourceDone == false)
check("6.3 v1 迁移保留 parentID 与 notes",
      migratedV1.nodes.first { $0.id == v1Child }?.parentID == v1NodeA
      && migratedV1.nodes.first { $0.id == v1NodeA }?.notes == "保留备注")

// 7. 连线校验：.dependency 防自连/防重/防环；.sharedEvidence 与 .conflict 不阻止成环
let appURL = tmp.appendingPathComponent("app.json")
let appStore = AppStore(store: JSONFileStore(fileURL: appURL), useSeedOnly: true)
let hearingID = AppData.SeedIDs.huashengHearing
let judgmentID = AppData.SeedIDs.huashengJudgment
let resumeID = AppData.SeedIDs.dingtaiResumeApp
let stayID = AppData.SeedIDs.dingtaiStayPending

check("7.1 禁止自连",
      appStore.canLink(from: hearingID, to: hearingID, kind: .dependency) == false
      && appStore.canLink(from: hearingID, to: hearingID, kind: .sharedEvidence) == false)
check("7.2 禁止重复同类型连线",
      appStore.canLink(from: hearingID, to: judgmentID, kind: .dependency) == false)
check("7.3 禁止 .dependency 直接或传递成环（鼎泰恢复审理 → 华盛一审开庭）",
      appStore.canLink(from: judgmentID, to: hearingID, kind: .dependency) == false
      && appStore.canLink(from: resumeID, to: hearingID, kind: .dependency) == false)
check("7.4 反向 .sharedEvidence 与 .conflict 允许建立（不强制 DAG）",
      appStore.canLink(from: judgmentID, to: hearingID, kind: .sharedEvidence) == true
      && appStore.canLink(from: judgmentID, to: hearingID, kind: .conflict) == true)
let addedShared = appStore.addLink(sourceID: judgmentID, targetID: hearingID, kind: .sharedEvidence, note: "测试共用证据")
check("7.5 addLink 成功写入非依赖连线，addLink 成环依赖被拒绝",
      addedShared != nil && appStore.addLink(sourceID: resumeID, targetID: hearingID, kind: .dependency) == nil)
if let addedShared { appStore.deleteLink(addedShared.id) }

// 8. 上游完成触发 TriggeredAlert 幂等性校验
let initialAlertCount = appStore.data.triggeredAlerts.count
appStore.setStatus(judgmentID, .done)
let alertsAfterFirstDone = appStore.data.triggeredAlerts.filter { $0.linkID == AppData.SeedIDs.linkHuashengToDingtaiStay }
check("8.1 华盛「收到一审判决书」完成时触发鼎泰案跨案联动提醒",
      appStore.data.triggeredAlerts.count == initialAlertCount + 1
      && alertsAfterFirstDone.count == 1
      && alertsAfterFirstDone[0].targetNodeID == stayID
      && !alertsAfterFirstDone[0].isResolved)
// 再次触发（切回进行中再切回完成），因未处理告警已存在，不得重复生成
appStore.setStatus(judgmentID, .inProgress)
appStore.setStatus(judgmentID, .done)
let alertsAfterSecondDone = appStore.data.triggeredAlerts.filter { $0.linkID == AppData.SeedIDs.linkHuashengToDingtaiStay }
check("8.2 重复标记完成具有幂等性（不重复生成未处理告警）", alertsAfterSecondDone.count == 1)
appStore.resolveAlert(alertsAfterFirstDone[0].id)
check("8.3 resolveAlert 标记为已处理",
      appStore.unresolvedAlerts.contains { $0.id == alertsAfterFirstDone[0].id } == false)

// 9. 逾期计算（计划/法定、自然日/精确到时分、终态不逾期、倒计时文案与带时分格式化）
let testProjID = AppData.huashengProjectID
let overdueDateOnly = Node(
    title: "自然日逾期任务", projectID: testProjID, kind: .task, status: .inProgress,
    start: makeDate(2026, 12, 1), end: makeDate(2026, 12, 4), includesTime: false, deadlineKind: .planned)
let todayDateOnly = Node(
    title: "今日截止任务", projectID: testProjID, kind: .task, status: .inProgress,
    start: makeDate(2026, 12, 4), end: makeDate(2026, 12, 6, hour: 8, minute: 0), includesTime: false, deadlineKind: .statutory)
let overdueWithTime = Node(
    title: "今日09:30开庭", projectID: testProjID, kind: .milestone, status: .notStarted,
    start: makeDate(2026, 12, 6, hour: 9, minute: 30), end: makeDate(2026, 12, 6, hour: 9, minute: 30),
    includesTime: true, deadlineKind: .statutory)
let futureWithTime = Node(
    title: "今日14:00谈话", projectID: testProjID, kind: .milestone, status: .notStarted,
    start: makeDate(2026, 12, 6, hour: 14, minute: 0), end: makeDate(2026, 12, 6, hour: 14, minute: 0),
    includesTime: true, deadlineKind: .planned)
let donePast = Node(
    title: "已完成旧任务", projectID: testProjID, kind: .task, status: .done,
    start: makeDate(2026, 11, 1), end: makeDate(2026, 11, 5), includesTime: false)
let skippedPast = Node(
    title: "未触发分支", projectID: testProjID, kind: .branch, status: .skipped,
    start: makeDate(2026, 11, 1), end: makeDate(2026, 11, 5), includesTime: false)
let future3Days = Node(
    title: "三天后截止", projectID: testProjID, kind: .task, status: .inProgress,
    start: makeDate(2026, 12, 6), end: makeDate(2026, 12, 9), includesTime: false)

check("9.1 自然日过去日期判定逾期", overdueDateOnly.isOverdue(relativeTo: anchorNow, calendar: calendar) == true)
check("9.2 自然日当天即使小时更早也不判定逾期", todayDateOnly.isOverdue(relativeTo: anchorNow, calendar: calendar) == false)
check("9.3 精确到时分的节点过点即判定逾期（09:30 < 10:00）", overdueWithTime.isOverdue(relativeTo: anchorNow, calendar: calendar) == true)
check("9.4 精确到时分的未来节点未逾期（14:00 > 10:00）", futureWithTime.isOverdue(relativeTo: anchorNow, calendar: calendar) == false)
check("9.5 终态 .done 与 .skipped 永不逾期",
      donePast.isOverdue(relativeTo: anchorNow, calendar: calendar) == false
      && skippedPast.isOverdue(relativeTo: anchorNow, calendar: calendar) == false)
check("9.6 倒计时天数与标签正确",
      overdueDateOnly.daysUntilDeadline(relativeTo: anchorNow, calendar: calendar) == -2
      && overdueDateOnly.deadlineCountdownLabel(relativeTo: anchorNow, calendar: calendar) == "已逾期 2 天"
      && todayDateOnly.deadlineCountdownLabel(relativeTo: anchorNow, calendar: calendar) == "今日截止"
      && future3Days.deadlineCountdownLabel(relativeTo: anchorNow, calendar: calendar) == "剩余 3 天")
check("9.7 DateFormats 带时分格式化包含 HH:mm",
      DateFormats.nodeRange(overdueWithTime).contains("09:30")
      && DateFormats.cardNodeRange(overdueWithTime).contains("09:30")
      && !DateFormats.nodeRange(overdueDateOnly).contains(":"))

// 10. 案件归档过滤与删除级联清理
let freshStore = AppStore(
    store: JSONFileStore(fileURL: tmp.appendingPathComponent("archive.json")),
    useSeedOnly: true
)
check("10.1 锚定 2026-12-06 时种子数据有 1 个逾期节点（鼎泰房产线索）",
      freshStore.overdueNodes(now: anchorNow).map(\.id) == [AppData.SeedIDs.dingtaiSeizureCheck])
check("10.2 种子数据有 2 个等待中节点", freshStore.waitingNodes.count == 2)

freshStore.toggleArchiveProject(AppData.dingtaiProjectID)
check("10.3 归档鼎泰案后 activeProjects=2 且 visibleNodes=10 且逾期节点被过滤",
      freshStore.activeProjects.count == 2
      && freshStore.visibleNodes.count == 10
      && freshStore.overdueNodes(now: anchorNow).isEmpty)
freshStore.showArchivedProjects = true
check("10.4 开启 showArchivedProjects 后重新显示全部 4 案件与 15 节点",
      freshStore.activeProjects.count == 4 && freshStore.visibleNodes.count == 15)
freshStore.showArchivedProjects = false

freshStore.deleteProject(AppData.dingtaiProjectID)
check("10.5 删除案件级联清理其节点、相关连线与联动提醒",
      freshStore.data.projects.count == 3
      && freshStore.data.nodes.count == 12
      && freshStore.data.nodes.allSatisfy { $0.projectID != AppData.dingtaiProjectID }
      && freshStore.data.links.allSatisfy {
          $0.sourceNodeID != AppData.SeedIDs.dingtaiSeizureCheck
          && $0.targetNodeID != AppData.SeedIDs.dingtaiSeizureCheck
          && $0.sourceNodeID != AppData.SeedIDs.dingtaiStayPending
          && $0.targetNodeID != AppData.SeedIDs.dingtaiStayPending
      }
      && freshStore.data.triggeredAlerts.isEmpty)

// 11. 提醒规则触发时间计算、预设、清单与 useSeedOnly 保护
let hearingNode = Node(
    title: "早间开庭", projectID: testProjID, kind: .milestone, status: .notStarted,
    start: makeDate(2026, 12, 15, hour: 8, minute: 30, calendar: calendar),
    end: makeDate(2026, 12, 15, hour: 8, minute: 30, calendar: calendar),
    includesTime: true, deadlineKind: .statutory)
let rule7DaysBefore = ReminderRule(daysBefore: 7, hour: 9, minute: 0, message: "提前7天准备")
let ruleSameDayLate = ReminderRule(daysBefore: 0, hour: 9, minute: 0, message: "当天提醒")
let ruleSameDayEarly = ReminderRule(daysBefore: 0, hour: 8, minute: 0, message: "当天早间提醒")

let t7 = rule7DaysBefore.triggerDate(for: hearingNode, calendar: calendar)
let tSameClamped = ruleSameDayLate.triggerDate(for: hearingNode, calendar: calendar)
let tSameEarly = ruleSameDayEarly.triggerDate(for: hearingNode, calendar: calendar)

check("11.1 提前 7 天 09:00 触发时间准确",
      calendar.dateComponents([.year, .month, .day, .hour, .minute], from: t7)
      == DateComponents(year: 2026, month: 12, day: 8, hour: 9, minute: 0))
check("11.2 includesTime 且 daysBefore==0 时触发时间钳制不超过节点截止时刻（09:00 → 08:30）",
      tSameClamped == hearingNode.end)
check("11.3 includesTime 且 daysBefore==0 但早于截止时刻时保持原设定（08:00）",
      calendar.dateComponents([.hour, .minute], from: tSameEarly) == DateComponents(hour: 8, minute: 0))
check("11.4 shortOffsetLabel 文案格式正确",
      rule7DaysBefore.shortOffsetLabel == "提前 7 天" && ruleSameDayEarly.shortOffsetLabel == "当天 08:00")
check("11.5 四个提醒预设均生成独立规则",
      ReminderPreset.appeal15Days.makeRules().count == 4
      && ReminderPreset.preservationRenewal.makeRules().count == 3
      && ReminderPreset.courtHearing.makeRules().count == 4
      && ReminderPreset.evidencePeriod.makeRules().count == 3
      && ReminderPreset.courtHearing.makeRules().contains { $0.urgency == .alarm }
      && ReminderPreset.appeal15Days.makeRules().last?.urgency == .alarm)

// 11.6 dueReminders / urgentBadgeCount / useSeedOnly 不写盘
let seedOnlyPath = tmp.appendingPathComponent("should-not-exist.json")
let seedOnlyStore = AppStore(store: JSONFileStore(fileURL: seedOnlyPath), useSeedOnly: true)
let dueToday = seedOnlyStore.dueReminders(withinDays: 0, now: anchorNow)
check("11.6 锚定 2026-12-06 时存在到期提醒（举证期限提前7天=12/02、提前3天=12/06，仲裁答辩提前5天=12/06）",
      dueToday.count >= 3)
check("11.7 urgentBadgeCount == 逾期 + 未处理联动提醒 + 今日到期提醒",
      seedOnlyStore.urgentBadgeCount(now: anchorNow)
      == seedOnlyStore.overdueNodes(now: anchorNow).count
         + seedOnlyStore.unresolvedAlerts.count
         + dueToday.count)
seedOnlyStore.addChecklistItem(nodeID: AppData.SeedIDs.huashengHearing, title: "新增核对项")
check("11.8 useSeedOnly 模式下修改状态不写入磁盘文件",
      !FileManager.default.fileExists(atPath: seedOnlyPath.path))

// 12. 真实 macOS Bookmark：改名 / 同卷移动不断链、失联检测、持久化往返与文档检索
let docsRoot = tmp.appendingPathComponent("documents-\(UUID().uuidString)")
try! FileManager.default.createDirectory(at: docsRoot, withIntermediateDirectories: true)
let evidenceURL = docsRoot.appendingPathComponent("evidence_v1.pdf")
try! Data("netlas bookmark test".utf8).write(to: evidenceURL)

let evidenceAttachment = DocumentStoreService.makeAttachment(
    from: evidenceURL,
    category: .evidence,
    note: "结算审计底稿"
)
check("12.1 makeAttachment 记录文件名、路径、分类与 Bookmark",
      evidenceAttachment.originalFileName == "evidence_v1.pdf"
      && evidenceAttachment.lastKnownPath == evidenceURL.path
      && evidenceAttachment.category == .evidence
      && evidenceAttachment.bookmarkData != nil
      && evidenceAttachment.isDirectory == false)

let initialResolution = DocumentStoreService.resolve(evidenceAttachment)
check("12.2 新建 Bookmark 解析为 available",
      {
          if case .available(let url) = initialResolution {
              return url.standardizedFileURL.path == evidenceURL.standardizedFileURL.path
          }
          return false
      }())

let archivedFolder = docsRoot.appendingPathComponent("archived_2026")
try! FileManager.default.createDirectory(at: archivedFolder, withIntermediateDirectories: true)
let movedEvidenceURL = archivedFolder.appendingPathComponent("evidence_final.pdf")
try! FileManager.default.moveItem(at: evidenceURL, to: movedEvidenceURL)

let movedResolution = DocumentStoreService.resolve(evidenceAttachment)
check("12.3 文件改名并移动到同卷子目录后 Bookmark 仍定位到新路径",
      {
          switch movedResolution {
          case .available(let url), .stale(let url, _):
              return url.standardizedFileURL.path == movedEvidenceURL.standardizedFileURL.path
                  && FileManager.default.fileExists(atPath: movedEvidenceURL.path)
          case .missing:
              return false
          }
      }())

try! FileManager.default.removeItem(at: movedEvidenceURL)
let missingResolution = DocumentStoreService.resolve(evidenceAttachment)
check("12.4 原文件删除后解析为 missing 且不崩溃",
      {
          if case .missing(let lastKnownPath) = missingResolution {
              return lastKnownPath == evidenceURL.path
          }
          return false
      }())

let folderBookmark = DocumentStoreService.makeFolderBookmark(for: docsRoot)
var roundTripData = AppData.seed()
if let projectIndex = roundTripData.projects.firstIndex(where: { $0.id == AppData.huashengProjectID }) {
    roundTripData.projects[projectIndex].folderPath = folderBookmark.path
    roundTripData.projects[projectIndex].folderBookmarkData = folderBookmark.bookmarkData
}
let liveDocumentURL = docsRoot.appendingPathComponent("live-note.txt")
try! Data("live".utf8).write(to: liveDocumentURL)
let liveAttachment = DocumentStoreService.makeAttachment(
    from: liveDocumentURL,
    category: .correspondence,
    note: "隐蔽工程签证往来函"
)
if let nodeIndex = roundTripData.nodes.firstIndex(where: { $0.id == AppData.SeedIDs.huashengEvidence }) {
    roundTripData.nodes[nodeIndex].attachments = [liveAttachment]
}

let roundTripURL = tmp.appendingPathComponent("documents-roundtrip.json")
let roundTripStore = JSONFileStore(fileURL: roundTripURL)
try! roundTripStore.save(roundTripData)
let reloadedDocuments = try! roundTripStore.load()!
let reloadedProject = reloadedDocuments.projects.first { $0.id == AppData.huashengProjectID }
let reloadedNode = reloadedDocuments.nodes.first { $0.id == AppData.SeedIDs.huashengEvidence }
check("12.5 保存/重载保留节点 attachments 与案件卷宗绑定",
      reloadedNode?.attachments.count == 1
      && reloadedNode?.attachments.first?.displayName == "live-note.txt"
      && reloadedNode?.attachments.first?.category == .correspondence
      && reloadedProject?.folderPath == docsRoot.path
      && reloadedProject?.folderBookmarkData != nil)

var searchableDocuments = reloadedDocuments
if let nodeIndex = searchableDocuments.nodes.firstIndex(where: { $0.id == AppData.SeedIDs.huashengEvidence }) {
    searchableDocuments.nodes[nodeIndex].attachments[0].displayName = "结算审计报告.pdf"
    searchableDocuments.nodes[nodeIndex].attachments[0].note = "隐蔽工程签证与结算审计"
}
let documentNameMatches = RelationGraphEngine.search(
    query: "结算审计报告",
    data: searchableDocuments,
    includeArchived: true
)
let documentNoteMatches = RelationGraphEngine.search(
    query: "隐蔽工程签证",
    data: searchableDocuments,
    includeArchived: true
)
check("12.6 ⌘K 检索命中附件 displayName 与 note",
      documentNameMatches.first?.focus == .node(AppData.SeedIDs.huashengEvidence)
      && documentNameMatches.first?.matchReason == "匹配文档：结算审计报告.pdf"
      && documentNoteMatches.contains { $0.focus == .node(AppData.SeedIDs.huashengEvidence) })

let caseFolderURL = docsRoot.appendingPathComponent("bound-case")
try! FileManager.default.createDirectory(at: caseFolderURL, withIntermediateDirectories: true)
let looseURL = docsRoot.appendingPathComponent("loose.pdf")
try! Data("loose".utf8).write(to: looseURL)
let movedIntoFolder = try! DocumentStoreService.copyOrMoveIntoCaseFolder(
    sourceURL: looseURL,
    caseFolderURL: caseFolderURL,
    nodeTitle: "一审/证据",
    move: true
)
check("12.7 移入绑定卷宗时清洗节点名并保留文件",
      movedIntoFolder.deletingLastPathComponent().lastPathComponent == "一审-证据"
      && FileManager.default.fileExists(atPath: movedIntoFolder.path)
      && !FileManager.default.fileExists(atPath: looseURL.path))

let dedupeStore = AppStore(
    store: JSONFileStore(fileURL: tmp.appendingPathComponent("dedupe.json")),
    useSeedOnly: true
)
let dedupeURL = docsRoot.appendingPathComponent("dedupe.pdf")
try! Data("dedupe".utf8).write(to: dedupeURL)
dedupeStore.addAttachments(to: AppData.SeedIDs.huashengEvidence, urls: [dedupeURL])
dedupeStore.addAttachments(to: AppData.SeedIDs.huashengEvidence, urls: [dedupeURL])
check("12.8 重复拖入同一文件按解析路径去重",
      dedupeStore.node(with: AppData.SeedIDs.huashengEvidence)?.attachments.count == 1)

// 13. 撤销 / 重做、行业模板、流程蓝图、更新解析与 ICS 导出
let undoStore = AppStore(
    store: JSONFileStore(fileURL: tmp.appendingPathComponent("undo.json")),
    useSeedOnly: true
)
let undoNodeID = AppData.SeedIDs.huashengEvidence
let originalNode = undoStore.node(with: undoNodeID)!
var editedNode = originalNode
editedNode.title = "撤销测试标题"
editedNode.status = .blocked
undoStore.updateNode(editedNode)
check("13.1 updateNode 后可撤销",
      undoStore.canUndo
      && undoStore.node(with: undoNodeID)?.title == "撤销测试标题"
      && undoStore.node(with: undoNodeID)?.status == .blocked)
undoStore.undo()
check("13.2 undo 恢复旧标题与状态",
      undoStore.node(with: undoNodeID)?.title == originalNode.title
      && undoStore.node(with: undoNodeID)?.status == originalNode.status
      && undoStore.canRedo)
undoStore.redo()
check("13.3 redo 重新应用编辑",
      undoStore.node(with: undoNodeID)?.title == "撤销测试标题"
      && undoStore.node(with: undoNodeID)?.status == .blocked)

let templateStoreURL = tmp.appendingPathComponent("workspace-template.json")
let templateStore = AppStore(store: JSONFileStore(fileURL: templateStoreURL))
templateStore.setWorkspaceTemplate(.engineering)
let reloadedTemplate = try! JSONFileStore(fileURL: templateStoreURL).load()!
check("13.4 行业模板切换持久化且默认法律模板",
      templateStore.vocabulary.projectNoun == "项目"
      && templateStore.vocabulary.codeLabel == "迭代代号"
      && templateStore.vocabulary.hardDeadlineLabel == "发布红线"
      && reloadedTemplate.workspaceTemplate == .engineering
      && AppData.seed().workspaceTemplate == .legal)

check("13.5 四个行业模板词汇彼此不同",
      WorkspaceTemplate.general.vocabulary.activeProjectsTitle == "在办项目"
      && WorkspaceTemplate.legal.vocabulary.activeProjectsTitle == "在办案件"
      && WorkspaceTemplate.engineering.vocabulary.activeProjectsTitle == "进行中项目"
      && WorkspaceTemplate.consulting.vocabulary.activeProjectsTitle == "在建项目"
      && WorkspaceTemplate.consulting.vocabulary.codeLabel == "合同编号"
      && WorkspaceTemplate.legal.vocabulary.documentLabel(for: .evidence) == "证据材料"
      && WorkspaceTemplate.engineering.vocabulary.documentLabel(for: .evidence) == "需求设计")

let blueprintStore = AppStore(
    store: JSONFileStore(fileURL: tmp.appendingPathComponent("blueprint.json")),
    useSeedOnly: true
)
blueprintStore.setWorkspaceTemplate(.engineering)
let blueprintProject = blueprintStore.createProjectWithBlueprint(
    name: "发布蓝图测试",
    color: .teal,
    caseNumber: "R26.12",
    clientName: "增长团队",
    court: "平台研发组",
    blueprintID: "eng-release"
)
let blueprintNodes = blueprintStore.nodes(in: blueprintProject.id)
let blueprintLinks = blueprintStore.data.links.filter { link in
    let ids = Set(blueprintNodes.map(\.id))
    return ids.contains(link.sourceNodeID) && ids.contains(link.targetNodeID)
}
check("13.6 createProjectWithBlueprint 生成 5 节点、4 依赖与含闹钟的提醒",
      blueprintNodes.count == 5
      && blueprintLinks.count == 4
      && blueprintLinks.allSatisfy { $0.kind == .dependency }
      && blueprintNodes.contains {
          $0.title == "提测与回归"
              && $0.reminders.count == 3
              && $0.reminders.contains { $0.urgency == .alarm }
      }
      && blueprintNodes.allSatisfy { $0.projectID == blueprintProject.id })

check("13.7 isNewerVersion 语义版本比较",
      UpdateService.isNewerVersion("0.2.0", than: "0.1.0")
      && UpdateService.isNewerVersion("1.0.0", than: "0.9.9")
      && !UpdateService.isNewerVersion("0.1.0", than: "0.1.0")
      && !UpdateService.isNewerVersion("v0.1.0", than: "0.1.0"))

let githubReleaseJSON = """
{
  "tag_name": "v0.2.0",
  "body": "修复若干问题",
  "html_url": "https://github.com/example/netlas/releases/tag/v0.2.0",
  "assets": [
    {"browser_download_url": "https://github.com/example/netlas/releases/download/v0.2.0/Netlas-0.2.0.zip"}
  ]
}
""".data(using: .utf8)!
let githubRelease = try! UpdateService.parseReleaseJSON(githubReleaseJSON)
check("13.8 parseReleaseJSON 支持 GitHub Releases",
      githubRelease.version == "v0.2.0"
      && githubRelease.notes == "修复若干问题"
      && githubRelease.downloadURL?.lastPathComponent == "Netlas-0.2.0.zip"
      && githubRelease.releasePageURL?.host == "github.com")

let customManifestJSON = """
{
  "version": "0.3.0",
  "notes": "自定义更新源",
  "downloadURL": "https://example.com/Netlas-0.3.0.zip",
  "sha256": "abc123"
}
""".data(using: .utf8)!
let customRelease = try! UpdateService.parseReleaseJSON(customManifestJSON)
check("13.9 parseReleaseJSON 支持自定义静态清单",
      customRelease.version == "0.3.0"
      && customRelease.notes == "自定义更新源"
      && customRelease.downloadURL?.absoluteString == "https://example.com/Netlas-0.3.0.zip"
      && customRelease.sha256 == "abc123")

let ics = ExportService.generateICS(nodes: seed.nodes, projects: seed.projects)
check("13.10 generateICS 输出合法 VCALENDAR/VEVENT 且含硬死线与定时节点",
      ics.hasPrefix("BEGIN:VCALENDAR\r\n")
      && ics.contains("BEGIN:VEVENT")
      && ics.contains("END:VCALENDAR")
      && ics.contains("SUMMARY:【硬死线】一审举证期限")
      && ics.contains("SUMMARY:【硬死线】一审开庭")
      && ics.contains("DTSTART:"))
check("13.11 generateICS 排除已完成 / 未触发节点",
      !ics.contains("诉前财产保全与立案")
      && !ics.contains("朝阳商铺首次查封裁定"))

// 14. 升级安全持久化：未知枚举、迁移快照、未来版本保护、损坏隔离、每日备份与扩展字段
let futureProjectID = UUID()
let futureNodeID = UUID()
let futureLinkID = UUID()
let futureAttachmentID = UUID()
let futureJSON = """
{
  "schemaVersion": 2,
  "workspaceTemplate": "future_medical",
  "projects": [
    {
      "id": "\(futureProjectID.uuidString)",
      "name": "未来行业项目",
      "color": "future_color",
      "customFields": {"sector": "medical", "risk": "high"}
    }
  ],
  "nodes": [
    {
      "id": "\(futureNodeID.uuidString)",
      "title": "未来节点标题",
      "projectID": "\(futureProjectID.uuidString)",
      "kind": "future_epic",
      "status": "future_ai_review",
      "start": "2026-12-01T12:00:00Z",
      "end": "2026-12-02T12:00:00Z",
      "deadlineKind": "future_soft",
      "notes": "必须保留的备注",
      "customFields": {"reviewMode": "ai"},
      "attachments": [
        {
          "id": "\(futureAttachmentID.uuidString)",
          "displayName": "未来音频",
          "originalFileName": "audio.m4a",
          "lastKnownPath": "/tmp/audio.m4a",
          "category": "future_audio"
        }
      ]
    }
  ],
  "links": [
    {
      "id": "\(futureLinkID.uuidString)",
      "sourceNodeID": "\(futureNodeID.uuidString)",
      "targetNodeID": "\(futureNodeID.uuidString)",
      "kind": "future_relation",
      "note": "必须保留的关系备注"
    }
  ]
}
""".data(using: .utf8)!
let futureDecoded = try! AppData.decode(from: futureJSON)
check("14.1 未知未来枚举安全回退且保留标题/日期/备注/customFields",
      futureDecoded.workspaceTemplate == .general
      && futureDecoded.projects[0].color == .blue
      && futureDecoded.projects[0].customFields?["sector"] == "medical"
      && futureDecoded.nodes[0].kind == .task
      && futureDecoded.nodes[0].status == .notStarted
      && futureDecoded.nodes[0].deadlineKind == .planned
      && futureDecoded.nodes[0].title == "未来节点标题"
      && futureDecoded.nodes[0].notes == "必须保留的备注"
      && futureDecoded.nodes[0].customFields?["reviewMode"] == "ai"
      && futureDecoded.nodes[0].attachments.first?.category == .other
      && futureDecoded.links[0].kind == .reference
      && futureDecoded.links[0].note == "必须保留的关系备注")

let migrationProjectID = UUID()
let migrationNodeID = UUID()
let v1OriginalBytes = """
{
  "schemaVersion": 1,
  "projects": [
    {"id": "\(migrationProjectID.uuidString)", "name": "迁移前的项目", "color": "blue"}
  ],
  "nodes": [
    {
      "id": "\(migrationNodeID.uuidString)",
      "title": "迁移前的节点",
      "projectID": "\(migrationProjectID.uuidString)",
      "kind": "task",
      "status": "inProgress",
      "start": "2026-12-01T12:00:00Z",
      "end": "2026-12-02T12:00:00Z",
      "dependencyIDs": []
    }
  ]
}
""".data(using: .utf8)!
let migrationURL = tmp.appendingPathComponent("pre-migration.json")
try! v1OriginalBytes.write(to: migrationURL)
let migrationStore = JSONFileStore(fileURL: migrationURL)
let migrationOutcome = try! migrationStore.loadDetailed()
var migrationBackupURL: URL?
var migrationFromVersion: Int?
var migrationData: AppData?
if case .migrated(let data, let fromVersion, let backupURL) = migrationOutcome {
    migrationData = data
    migrationFromVersion = fromVersion
    migrationBackupURL = backupURL
}
check("14.2 旧版加载返回 migrated 且备份原始 v1 字节",
      migrationFromVersion == 1
      && migrationData?.schemaVersion == AppData.currentSchemaVersion
      && migrationBackupURL != nil
      && migrationBackupURL?.lastPathComponent.hasPrefix("data-pre-v3-") == true
      && (try? Data(contentsOf: migrationBackupURL!)) == v1OriginalBytes)

let newerProjectID = UUID()
let newerNodeID = UUID()
let newerOriginalBytes = """
{
  "schemaVersion": 99,
  "workspaceTemplate": "legal",
  "projects": [
    {"id": "\(newerProjectID.uuidString)", "name": "未来版本项目", "color": "blue"}
  ],
  "nodes": [
    {
      "id": "\(newerNodeID.uuidString)",
      "title": "未来版本节点",
      "projectID": "\(newerProjectID.uuidString)",
      "kind": "task",
      "status": "notStarted",
      "start": "2026-12-01T12:00:00Z",
      "end": "2026-12-02T12:00:00Z"
    }
  ]
}
""".data(using: .utf8)!
let newerURL = tmp.appendingPathComponent("newer-schema.json")
try! newerOriginalBytes.write(to: newerURL)
let newerStore = JSONFileStore(fileURL: newerURL)
let newerProtectedStore = AppStore(store: newerStore)
check("14.3 新版本 schema 自动备份并开启只读保护",
      newerProtectedStore.isWriteProtectedForSafety
      && newerProtectedStore.safetyBannerMessage?.contains("v99") == true
      && newerProtectedStore.lastBackupURL?.lastPathComponent.hasPrefix("data-newer-v99-") == true
      && (try? Data(contentsOf: newerProtectedStore.lastBackupURL!)) == newerOriginalBytes)
if var newerNode = newerProtectedStore.node(with: newerNodeID) {
    newerNode.title = "尝试覆盖未来版本"
    newerProtectedStore.updateNode(newerNode)
}
newerProtectedStore.save()
check("14.4 只读保护下 updateNode/save 不覆盖 v99 文件",
      (try? Data(contentsOf: newerURL)) == newerOriginalBytes)

let corruptURL = tmp.appendingPathComponent("corrupt.json")
let corruptOriginalBytes = Data("this is not valid json {{{".utf8)
try! corruptOriginalBytes.write(to: corruptURL)
let corruptStore = JSONFileStore(fileURL: corruptURL)
let corruptFallbackStore = AppStore(store: corruptStore)
check("14.5 损坏文件隔离到 corrupt 快照并开启只读保护",
      corruptFallbackStore.didFallbackToSeed
      && corruptFallbackStore.isWriteProtectedForSafety
      && corruptFallbackStore.lastBackupURL?.lastPathComponent.hasPrefix("data-corrupt-") == true
      && (try? Data(contentsOf: corruptFallbackStore.lastBackupURL!)) == corruptOriginalBytes)
_ = corruptFallbackStore.addNode(title: "不应写入损坏文件")
corruptFallbackStore.save()
check("14.6 损坏回退后编辑不覆盖原损坏文件",
      (try? Data(contentsOf: corruptURL)) == corruptOriginalBytes)

let dailyURL = tmp.appendingPathComponent("daily.json")
let dailyStore = JSONFileStore(fileURL: dailyURL)
let dailyAppStore = AppStore(store: dailyStore)
try! FileManager.default.createDirectory(
    at: dailyStore.backupsDirectoryURL,
    withIntermediateDirectories: true
)
let preservedPreURL = dailyStore.backupsDirectoryURL
    .appendingPathComponent("data-pre-v2-manual.json")
try! Data("preserve-me".utf8).write(to: preservedPreURL)
for index in 1...12 {
    let name = String(format: "data-daily-2025%02d01.json", index)
    try! Data("old".utf8).write(to: dailyStore.backupsDirectoryURL.appendingPathComponent(name))
}
dailyAppStore.save()
let dailyFiles = (try? FileManager.default.contentsOfDirectory(
    at: dailyStore.backupsDirectoryURL,
    includingPropertiesForKeys: nil
)) ?? []
let dailySnapshots = dailyFiles.filter {
    $0.lastPathComponent.hasPrefix("data-daily-") && $0.pathExtension == "json"
}
let todayFormatter = DateFormatter()
todayFormatter.locale = Locale(identifier: "en_US_POSIX")
todayFormatter.dateFormat = "yyyyMMdd"
let todayDailyName = "data-daily-\(todayFormatter.string(from: Date())).json"
check("14.7 每日滚动备份最多保留 10 份且不删除升级前快照",
      dailySnapshots.count <= 10
      && FileManager.default.fileExists(atPath: preservedPreURL.path)
      && dailyFiles.contains { $0.lastPathComponent == todayDailyName })

var customFieldData = AppData.seed()
customFieldData.projects[0].customFields = ["industry": "legal", "tier": "gold"]
customFieldData.nodes[0].customFields = ["aiReview": "pending"]
let customFieldsURL = tmp.appendingPathComponent("custom-fields.json")
let customFieldsStore = JSONFileStore(fileURL: customFieldsURL)
try! customFieldsStore.save(customFieldData)
let customFieldsReloaded = try! customFieldsStore.load()!
check("14.8 Project/Node customFields 保存重载完整保留",
      customFieldsReloaded.projects[0].customFields?["industry"] == "legal"
      && customFieldsReloaded.projects[0].customFields?["tier"] == "gold"
      && customFieldsReloaded.nodes[0].customFields?["aiReview"] == "pending")

// 15. 空工作区首启、ReminderRule 双向兼容、统一 schedule 与闹钟引擎
let emptyStartURL = tmp.appendingPathComponent("empty-first-launch.json")
let emptyStartStore = AppStore(store: JSONFileStore(fileURL: emptyStartURL))
check("15.1 全新存储首启为空工作区且默认通用模板",
      emptyStartStore.data.projects.isEmpty
      && emptyStartStore.data.nodes.isEmpty
      && emptyStartStore.data.workspaceTemplate == .general)

let seedFirstLaunchStore = AppStore(
    store: JSONFileStore(fileURL: tmp.appendingPathComponent("seed-first-launch.json")),
    useSeedOnly: true
)
check("15.2 useSeedOnly 首启仍载入 4 案法律种子",
      seedFirstLaunchStore.data.projects.count == 4
      && seedFirstLaunchStore.data.nodes.count == 15
      && seedFirstLaunchStore.data.workspaceTemplate == .legal)

let legacyRuleJSON = """
{
  "id": "\(UUID().uuidString)",
  "daysBefore": 3,
  "hour": 9,
  "minute": 30,
  "message": "旧版提醒",
  "isDismissed": false
}
""".data(using: .utf8)!
let legacyRule = try! JSONDecoder().decode(ReminderRule.self, from: legacyRuleJSON)
check("15.3 旧版 v2 提醒 JSON 无 schedule 时回退 .daysBefore 且默认普通提醒",
      legacyRule.schedule == .daysBefore(days: 3, hour: 9, minute: 30)
      && legacyRule.urgency == .standard
      && legacyRule.snoozedUntil == nil
      && legacyRule.message == "旧版提醒")

let upgradedRule = ReminderRule(
    schedule: .minutesBefore(minutes: 30),
    urgency: .alarm,
    message: "开庭前到庭",
    snoozedUntil: makeDate(2026, 12, 20, hour: 8, minute: 30, calendar: calendar)
)
let upgradedEncoder = JSONEncoder()
upgradedEncoder.dateEncodingStrategy = .iso8601
let upgradedData = try! upgradedEncoder.encode(upgradedRule)
let upgradedJSON = try! JSONSerialization.jsonObject(with: upgradedData) as! [String: Any]
let upgradedDecoder = JSONDecoder()
upgradedDecoder.dateDecodingStrategy = .iso8601
let upgradedRoundTrip = try! upgradedDecoder.decode(ReminderRule.self, from: upgradedData)
check("15.4 升级版提醒同时编码新旧字段并可完整往返",
      upgradedJSON["schedule"] != nil
      && upgradedJSON["urgency"] as? String == "alarm"
      && upgradedJSON["snoozedUntil"] != nil
      && upgradedJSON["daysBefore"] as? Int == 0
      && upgradedJSON["hour"] as? Int == 9
      && upgradedJSON["minute"] as? Int == 0
      && upgradedRoundTrip == upgradedRule)

let scheduleNode = Node(
    title: "提醒时间测试",
    projectID: testProjID,
    kind: .milestone,
    status: .notStarted,
    start: makeDate(2026, 12, 15, hour: 14, minute: 0, calendar: calendar),
    end: makeDate(2026, 12, 15, hour: 14, minute: 0, calendar: calendar),
    includesTime: true,
    deadlineKind: .statutory
)
let daysRule = ReminderRule(schedule: .daysBefore(days: 2, hour: 8, minute: 30), message: "提前两天")
let minutesRule = ReminderRule(schedule: .minutesBefore(minutes: 30), message: "提前半小时")
let morningRule = ReminderRule(schedule: .allDayMorning, message: "当天晨间")
let fixedDate = makeDate(2026, 12, 1, hour: 7, minute: 15, calendar: calendar)
let exactRule = ReminderRule(schedule: .exactDate(fixedDate), message: "定点")
let daysTrigger = daysRule.triggerDate(for: scheduleNode, calendar: calendar)
let minutesTrigger = minutesRule.triggerDate(for: scheduleNode, calendar: calendar)
let morningTrigger = morningRule.triggerDate(
    for: scheduleNode,
    morningHour: 7,
    morningMinute: 45,
    calendar: calendar
)
check("15.5 四种 schedule 触发时间计算正确",
      calendar.dateComponents([.year, .month, .day, .hour, .minute], from: daysTrigger)
          == DateComponents(year: 2026, month: 12, day: 13, hour: 8, minute: 30)
      && minutesTrigger == makeDate(2026, 12, 15, hour: 13, minute: 30, calendar: calendar)
      && calendar.dateComponents([.year, .month, .day, .hour, .minute], from: morningTrigger)
          == DateComponents(year: 2026, month: 12, day: 15, hour: 7, minute: 45)
      && exactRule.triggerDate(for: scheduleNode, calendar: calendar) == fixedDate)

let snoozeStore = AppStore(
    store: JSONFileStore(fileURL: tmp.appendingPathComponent("snooze.json")),
    useSeedOnly: true
)
let snoozeNodeID = AppData.SeedIDs.huashengEvidence
let snoozeRuleID = UUID()
snoozeStore.addReminder(
    nodeID: snoozeNodeID,
    rule: ReminderRule(
        id: snoozeRuleID,
        schedule: .daysBefore(days: 3, hour: 9, minute: 0),
        message: "推迟测试"
    )
)
let snoozeRef = makeDate(2026, 12, 6, hour: 10, minute: 0, calendar: calendar)
snoozeStore.snoozeReminder(nodeID: snoozeNodeID, ruleID: snoozeRuleID, option: .hour1, now: snoozeRef)
let snoozedRule = snoozeStore.node(with: snoozeNodeID)?.reminders.first { $0.id == snoozeRuleID }
check("15.6 snoozedUntil 覆盖基础触发时间并持久化",
      snoozedRule?.snoozedUntil == snoozeRef.addingTimeInterval(3600)
      && snoozedRule.map {
          $0.triggerDate(for: snoozeStore.node(with: snoozeNodeID)!) == snoozeRef.addingTimeInterval(3600)
      } == true)

let alarmStore = AppStore(
    store: JSONFileStore(fileURL: tmp.appendingPathComponent("alarm-engine.json")),
    useSeedOnly: true
)
let alarmNodeID = AppData.SeedIDs.huashengEvidence
var alarmNodeFixture = alarmStore.node(with: alarmNodeID)!
alarmNodeFixture.reminders = []
alarmStore.updateNode(alarmNodeFixture)
let alarmNode = alarmStore.node(with: alarmNodeID)!
let dueAlarmRule = ReminderRule(
    schedule: .daysBefore(days: 3, hour: 9, minute: 0),
    urgency: .alarm,
    message: "闹钟强提醒测试"
)
let standardRule = ReminderRule(
    schedule: .daysBefore(days: 3, hour: 9, minute: 0),
    message: "普通提醒测试"
)
alarmStore.addReminder(nodeID: alarmNodeID, rule: dueAlarmRule)
alarmStore.addReminder(nodeID: alarmNodeID, rule: standardRule)
let alarmTrigger = dueAlarmRule.triggerDate(for: alarmNode)
let alarmEvalNow = alarmTrigger.addingTimeInterval(60)
alarmStore.evaluateDueAlarms(now: alarmEvalNow, playSound: false)
let firstAlarmIDs = alarmStore.activeAlarms.map(\.ruleID)
alarmStore.acknowledgeAlarm(nodeID: alarmNodeID, ruleID: dueAlarmRule.id)
alarmStore.evaluateDueAlarms(now: alarmEvalNow.addingTimeInterval(5), playSound: false)
let afterAckIDs = alarmStore.activeAlarms.map(\.ruleID)
let snoozeTarget = alarmEvalNow.addingTimeInterval(600)
alarmStore.snoozeReminder(nodeID: alarmNodeID, ruleID: dueAlarmRule.id, until: snoozeTarget)
alarmStore.evaluateDueAlarms(now: alarmEvalNow.addingTimeInterval(10), playSound: false)
let afterSnoozeIDs = alarmStore.activeAlarms.map(\.ruleID)
alarmStore.evaluateDueAlarms(now: snoozeTarget.addingTimeInterval(1), playSound: false)
let afterSnoozeDueIDs = alarmStore.activeAlarms.map(\.ruleID)
check("15.7 闹钟引擎只 surfaced .alarm 规则，确认后抑制同一时刻，推迟后按新时刻重新触发",
      firstAlarmIDs.contains(dueAlarmRule.id)
      && !firstAlarmIDs.contains(standardRule.id)
      && !afterAckIDs.contains(dueAlarmRule.id)
      && !afterSnoozeIDs.contains(dueAlarmRule.id)
      && afterSnoozeDueIDs.contains(dueAlarmRule.id))

// 16. 内置 GitHub Releases 源与定时检查触发逻辑
check("16.1 默认更新源固定指向 rheatin/Netlas Releases 静态清单",
      UpdateService.defaultFeedURL == "https://github.com/rheatin/Netlas/releases/latest/download/appcast.json")
let checkNow = Date(timeIntervalSince1970: 1_800_000_000)
check("16.2 自动检查关闭时不触发",
      !UpdateService.shouldRunScheduledCheck(enabled: false, intervalHours: 24, lastCheckedAt: nil, now: checkNow))
check("16.3 首次未检查时立即触发",
      UpdateService.shouldRunScheduledCheck(enabled: true, intervalHours: 24, lastCheckedAt: nil, now: checkNow))
check("16.4 间隔未满时不重复触发",
      !UpdateService.shouldRunScheduledCheck(
          enabled: true,
          intervalHours: 24,
          lastCheckedAt: checkNow.addingTimeInterval(-12 * 3600),
          now: checkNow
      ))
check("16.5 达到间隔后准时触发",
      UpdateService.shouldRunScheduledCheck(
          enabled: true,
          intervalHours: 24,
          lastCheckedAt: checkNow.addingTimeInterval(-24 * 3600),
          now: checkNow
      ))

// 17. v0.2.1 期限安全网与 200 节点压力测试
let conflictStore = AppStore(
    store: JSONFileStore(fileURL: tmp.appendingPathComponent("safety-conflicts.json")),
    useSeedOnly: true
)
let hearingPair = Set([AppData.SeedIDs.huashengHearing, AppData.SeedIDs.xingheHearing])
let seedConflicts = conflictStore.scheduleConflicts()
let hearingConflict = seedConflicts.contains { conflict in
    Set([conflict.nodeAID, conflict.nodeBID]) == hearingPair
        && conflict.severity == .critical
}
conflictStore.setStatus(AppData.SeedIDs.huashengHearing, .done)
let conflictsAfterDone = conflictStore.scheduleConflicts()
check("17.1 同日下午两场定时开庭自动判为时段撞车，完成后立即消失",
      hearingConflict
      && !conflictsAfterDone.contains { Set([$0.nodeAID, $0.nodeBID]) == hearingPair })

let conflictCalendar = Calendar.current
let sameDay = makeDate(2026, 12, 15, hour: 9, minute: 0, calendar: conflictCalendar)
let warningProjectA = Project(name: "同日晚间 A", color: .blue)
let warningProjectB = Project(name: "同日晚间 B", color: .green)
let quietProjectC = Project(name: "普通计划 C", color: .purple)
let quietProjectD = Project(name: "普通计划 D", color: .orange)
let statutoryA = Node(
    title: "A 项法定死线",
    projectID: warningProjectA.id,
    kind: .milestone,
    status: .notStarted,
    start: sameDay,
    end: sameDay,
    includesTime: false,
    deadlineKind: .statutory
)
let statutoryB = Node(
    title: "B 项法定死线",
    projectID: warningProjectB.id,
    kind: .milestone,
    status: .notStarted,
    start: sameDay,
    end: sameDay,
    includesTime: false,
    deadlineKind: .statutory
)
let plannedC = Node(
    title: "C 项普通计划",
    projectID: quietProjectC.id,
    kind: .task,
    status: .notStarted,
    start: sameDay,
    end: sameDay,
    includesTime: false
)
let plannedD = Node(
    title: "D 项普通计划",
    projectID: quietProjectD.id,
    kind: .task,
    status: .notStarted,
    start: sameDay,
    end: sameDay,
    includesTime: false
)
let warningData = AppData(
    projects: [warningProjectA, warningProjectB, quietProjectC, quietProjectD],
    nodes: [statutoryA, statutoryB, plannedC, plannedD],
    workspaceTemplate: .legal
)
let warningStore = AppStore(
    store: JSONFileStore(fileURL: tmp.appendingPathComponent("safety-warning.json")),
    initialDataOverride: warningData
)
let warningConflicts = warningStore.scheduleConflicts()
let statutoryPair = Set([statutoryA.id, statutoryB.id])
check("17.2 跨项目同日硬死线判为同日撞期，普通非定时计划不误报",
      warningConflicts.contains { Set([$0.nodeAID, $0.nodeBID]) == statutoryPair && $0.severity == .warning }
      && !warningConflicts.contains { Set([$0.nodeAID, $0.nodeBID]) == Set([plannedC.id, plannedD.id]) }
      && warningConflicts.count == 1)

let ladderProject = Project(name: "安全网测试项目", color: .teal)
let autoLadderNode = Node(
    title: "待切换硬死线",
    projectID: ladderProject.id,
    kind: .task,
    status: .notStarted,
    start: sameDay,
    end: makeDate(2026, 12, 20, hour: 9, minute: 0, calendar: conflictCalendar)
)
let customReminder = ReminderRule(
    schedule: .daysBefore(days: 5, hour: 10, minute: 0),
    message: "用户自有提醒"
)
let customLadderNode = Node(
    title: "已有自定义提醒",
    projectID: ladderProject.id,
    kind: .task,
    status: .notStarted,
    start: sameDay,
    end: makeDate(2026, 12, 20, hour: 9, minute: 0, calendar: conflictCalendar),
    reminders: [customReminder]
)
let ladderData = AppData(
    projects: [ladderProject],
    nodes: [autoLadderNode, customLadderNode],
    workspaceTemplate: .legal
)
let ladderStore = AppStore(
    store: JSONFileStore(fileURL: tmp.appendingPathComponent("safety-ladder.json")),
    initialDataOverride: ladderData
)
ladderStore.reminderScheduler.autoStatutorySafetyNet = true
var autoNode = ladderStore.node(with: autoLadderNode.id)!
autoNode.deadlineKind = .statutory
ladderStore.updateNode(autoNode)
let upgradedNode = ladderStore.node(with: autoLadderNode.id)!
var customNode = ladderStore.node(with: customLadderNode.id)!
customNode.deadlineKind = .statutory
ladderStore.updateNode(customNode)
let preservedCustomNode = ladderStore.node(with: customLadderNode.id)!
check("17.3 切换硬死线且无提醒时自动挂载 30/7/1/当日 四级防线，已有自定义提醒保持不变",
      upgradedNode.reminders.count == 4
      && upgradedNode.reminders.contains {
          $0.daysBefore == 30 && $0.urgency == .standard
      }
      && upgradedNode.reminders.contains {
          $0.daysBefore == 7 && $0.urgency == .standard
      }
      && upgradedNode.reminders.contains {
          $0.daysBefore == 1 && $0.urgency == .alarm
      }
      && upgradedNode.reminders.contains {
          $0.daysBefore == 0 && $0.urgency == .alarm
      }
      && preservedCustomNode.reminders.count == 1
      && preservedCustomNode.reminders.first?.message == customReminder.message)

let escalationProject = Project(name: "升级测试项目", color: .pink)
let escalationNodeID = UUID(uuidString: "E1000000-0000-0000-0000-000000000001")!
let sevenDayRuleID = UUID(uuidString: "E1000000-0000-0000-0000-000000000002")!
let oneDayRuleID = UUID(uuidString: "E1000000-0000-0000-0000-000000000003")!
let escalationEnd = makeDate(2026, 12, 16, hour: 9, minute: 0, calendar: conflictCalendar)
let escalationNow = makeDate(2026, 12, 15, hour: 10, minute: 0, calendar: conflictCalendar)
let sevenDayRule = ReminderRule(
    id: sevenDayRuleID,
    schedule: .daysBefore(days: 7, hour: 9, minute: 0),
    message: "前序 7 天复核"
)
let oneDayRule = ReminderRule(
    id: oneDayRuleID,
    schedule: .daysBefore(days: 1, hour: 9, minute: 0),
    message: "最终提交"
)
let escalationNode = Node(
    id: escalationNodeID,
    title: "硬死线升级节点",
    projectID: escalationProject.id,
    kind: .milestone,
    status: .notStarted,
    start: makeDate(2026, 12, 7, hour: 9, minute: 0, calendar: conflictCalendar),
    end: escalationEnd,
    deadlineKind: .statutory,
    reminders: [sevenDayRule, oneDayRule]
)
let escalationData = AppData(
    projects: [escalationProject],
    nodes: [escalationNode],
    workspaceTemplate: .legal
)
let escalationStore = AppStore(
    store: JSONFileStore(fileURL: tmp.appendingPathComponent("safety-escalation.json")),
    initialDataOverride: escalationData
)
let escalationSiblings = escalationStore.node(with: escalationNodeID)!.reminders
let escalatedUrgency = oneDayRule.effectiveUrgency(
    for: escalationNode,
    siblingRules: escalationSiblings,
    now: escalationNow
)
escalationStore.evaluateDueAlarms(now: escalationNow, playSound: false)
let escalatedAlarm = escalationStore.activeAlarms.first { $0.ruleID == oneDayRuleID }
escalationStore.dismissReminder(nodeID: escalationNodeID, ruleID: sevenDayRuleID)
let siblingsAfterDismiss = escalationStore.node(with: escalationNodeID)!.reminders
let urgencyAfterDismiss = oneDayRule.effectiveUrgency(
    for: escalationNode,
    siblingRules: siblingsAfterDismiss,
    now: escalationNow
)
escalationStore.evaluateDueAlarms(now: escalationNow.addingTimeInterval(30), playSound: false)
check("17.4 前序提醒逾期未确认时 1 天提醒自动升格为闹钟，确认前序后回退普通提醒",
      escalatedUrgency == .alarm
      && escalatedAlarm?.escalationReason != nil
      && urgencyAfterDismiss == .standard
      && !escalationStore.activeAlarms.contains { $0.ruleID == oneDayRuleID })

let stressData = AppData.stressTest()
let activeStressProjects = stressData.projects.filter { !$0.isArchived }.count
let archivedStressProjects = stressData.projects.filter(\.isArchived).count
let stressNodeIDs = Set(stressData.nodes.map(\.id))
let stressProjectByNode = Dictionary(uniqueKeysWithValues: stressData.nodes.map { ($0.id, $0.projectID) })
let crossCaseLinks = stressData.links.filter { link in
    guard let sourceProject = stressProjectByNode[link.sourceNodeID],
          let targetProject = stressProjectByNode[link.targetNodeID] else { return false }
    return sourceProject != targetProject
}
let stressStore = AppStore(
    store: JSONFileStore(fileURL: tmp.appendingPathComponent("stress-200.json")),
    initialDataOverride: stressData
)
let stressStart = Date()
let stressConflicts = stressStore.scheduleConflicts()
let stressElapsed = Date().timeIntervalSince(stressStart)
check("17.5 压力测试生成 20 案例 / 200 节点 / 有效跨案连线，检测至少 3 组冲突且耗时 < 20ms",
      stressData.projects.count == 20
      && activeStressProjects == 16
      && archivedStressProjects == 4
      && stressData.nodes.count == 200
      && stressData.links.allSatisfy {
          stressNodeIDs.contains($0.sourceNodeID) && stressNodeIDs.contains($0.targetNodeID)
      }
      && crossCaseLinks.count >= 30
      && Set([LinkKind.sharedEvidence, .conflict, .reference, .dependency])
          .isSubset(of: Set(crossCaseLinks.map(\.kind)))
      && stressConflicts.count >= 3
      && stressElapsed < 0.02)

let clearStore = AppStore(
    store: JSONFileStore(fileURL: tmp.appendingPathComponent("clear-workspace.json")),
    useSeedOnly: true
)
clearStore.setWorkspaceTemplate(.engineering)
clearStore.loadDemoDataForCurrentTemplate()
let beforeClearProjectCount = clearStore.data.projects.count
clearStore.resetToEmptyWorkspace()
let clearedEmpty = clearStore.data.projects.isEmpty
    && clearStore.data.nodes.isEmpty
    && clearStore.data.workspaceTemplate == .engineering
clearStore.undo()
check("17.6 resetToEmptyWorkspace 清空项目节点并保留当前行业模板，且支持 ⌘Z 撤销恢复",
      beforeClearProjectCount > 0
      && clearedEmpty
      && clearStore.data.projects.count == beforeClearProjectCount)

let ladderRules = ReminderRule.statutorySafetyLadder()
let ladderDays = ladderRules.map(\.daysBefore)
check("17.7 阶梯四档 daysBefore 互不重复（30/7/1/0），整表赋值不会产生重复档",
      ladderRules.count == 4
      && Set(ladderDays).count == 4
      && Set(ladderDays) == [30, 7, 1, 0])
let sameDayRule = ladderRules.first { $0.daysBefore == 0 }!
let allDayLadderNode = Node(
    title: "当日档触发（全天）",
    projectID: ladderProject.id,
    kind: .task,
    status: .notStarted,
    start: sameDay,
    end: makeDate(2026, 12, 20, hour: 0, minute: 0, calendar: conflictCalendar),
    includesTime: false
)
let timedLadderNode = Node(
    title: "当日档触发（带时间）",
    projectID: ladderProject.id,
    kind: .task,
    status: .notStarted,
    start: sameDay,
    end: makeDate(2026, 12, 20, hour: 8, minute: 0, calendar: conflictCalendar),
    includesTime: true
)
check("17.8 当日档触发于截止日 09:00；带具体时间且截止早于 09:00 时提前到截止时刻",
      sameDayRule.triggerDate(for: allDayLadderNode, calendar: conflictCalendar)
          == makeDate(2026, 12, 20, hour: 9, minute: 0, calendar: conflictCalendar)
      && sameDayRule.triggerDate(for: timedLadderNode, calendar: conflictCalendar)
          == makeDate(2026, 12, 20, hour: 8, minute: 0, calendar: conflictCalendar))


// 18. 月历网格纯函数（CalendarMonthGrid）与关系图谱居中 pad（centeringPad）
var gridCal = Calendar(identifier: .gregorian)
gridCal.firstWeekday = 2 // 周一起始，与 CalendarDatePicker 一致
gridCal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
func gridDays(_ y: Int, _ m: Int, _ d: Int, cal: Calendar) -> [Date] {
    CalendarMonthGrid.days(forMonthContaining: makeDate(y, m, d, calendar: cal), calendar: cal)
}
func ymd(_ date: Date, cal: Calendar) -> [Int] {
    let c = cal.dateComponents([.year, .month, .day], from: date)
    return [c.year ?? 0, c.month ?? 0, c.day ?? 0]
}
func inMonthCount(_ days: [Date], _ y: Int, _ m: Int, cal: Calendar) -> Int {
    days.filter { let c = cal.dateComponents([.year, .month], from: $0); return c.year == y && c.month == m }.count
}
let feb24 = gridDays(2024, 2, 15, cal: gridCal)
check("18.1 闰年 2 月网格 42 格，首格 2024-01-29（周一起始补位 3），末格 2024-03-10",
      feb24.count == 42 && ymd(feb24[0], cal: gridCal) == [2024, 1, 29] && ymd(feb24[41], cal: gridCal) == [2024, 3, 10])
check("18.2 闰年 2 月 1 日落在第 4 格，本月共 29 天",
      ymd(feb24[3], cal: gridCal) == [2024, 2, 1] && inMonthCount(feb24, 2024, 2, cal: gridCal) == 29)
let feb23 = gridDays(2023, 2, 15, cal: gridCal)
check("18.3 平年 2 月首格 2023-01-30，2 月 1 日在第 3 格，本月 28 天，末格 2023-03-12",
      ymd(feb23[0], cal: gridCal) == [2023, 1, 30] && ymd(feb23[2], cal: gridCal) == [2023, 2, 1]
      && inMonthCount(feb23, 2023, 2, cal: gridCal) == 28 && ymd(feb23[41], cal: gridCal) == [2023, 3, 12])
let dec26 = gridDays(2026, 12, 15, cal: gridCal)
check("18.4 跨年 12 月首格 2026-11-30，末格跨年至 2027-01-10，本月 31 天",
      ymd(dec26[0], cal: gridCal) == [2026, 11, 30] && ymd(dec26[1], cal: gridCal) == [2026, 12, 1]
      && inMonthCount(dec26, 2026, 12, cal: gridCal) == 31 && ymd(dec26[41], cal: gridCal) == [2027, 1, 10])
let sep25 = gridDays(2025, 9, 15, cal: gridCal)
check("18.5 月初恰为周一时无补位，首格即 2025-09-01，本月 30 天",
      ymd(sep25[0], cal: gridCal) == [2025, 9, 1] && inMonthCount(sep25, 2025, 9, cal: gridCal) == 30)
let feb26 = gridDays(2026, 2, 15, cal: gridCal)
check("18.6 月初为周日时补位 6 格，首格 2026-01-26，2 月 1 日在第 7 格",
      ymd(feb26[0], cal: gridCal) == [2026, 1, 26] && ymd(feb26[6], cal: gridCal) == [2026, 2, 1])
var sundayCal = Calendar(identifier: .gregorian)
sundayCal.firstWeekday = 1
sundayCal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
let feb24Sun = gridDays(2024, 2, 15, cal: sundayCal)
check("18.7 周日起始日历下 2024-02 首格 2024-01-28，2 月 1 日在第 5 格",
      ymd(feb24Sun[0], cal: sundayCal) == [2024, 1, 28] && ymd(feb24Sun[4], cal: sundayCal) == [2024, 2, 1])
let consecutive = zip(dec26, dec26.dropFirst()).allSatisfy { pair in
    gridCal.dateComponents([.day], from: pair.0, to: pair.1).day == 1
}
check("18.8 网格相邻格恒相差 1 天", consecutive && dec26.count == 42)
check("18.9 居中 pad：内容小于视口时均分富余 (1000,600)->200，(1000,0)->500",
      RelationGraphEngine.centeringPad(viewport: 1000, scaledContent: 600) == 200
      && RelationGraphEngine.centeringPad(viewport: 1000, scaledContent: 0) == 500)
check("18.10 居中 pad：内容不小于视口时为 0，奇数富余取半 (801,400)->200.5",
      RelationGraphEngine.centeringPad(viewport: 500, scaledContent: 600) == 0
      && RelationGraphEngine.centeringPad(viewport: 600, scaledContent: 600) == 0
      && RelationGraphEngine.centeringPad(viewport: 801, scaledContent: 400) == 200.5)

// 19. 自定义标识颜色：RGBHex 互转、Project 存读往返、旧数据兼容
let rgbParsed = RGBHex.components(from: "#E8850C")
check("19.1 RGBHex 解析 #E8850C 得 (232,133,12)/255，非法字符串返回 nil",
      rgbParsed != nil
      && abs(rgbParsed!.red - 232.0 / 255.0) < 0.0001
      && abs(rgbParsed!.green - 133.0 / 255.0) < 0.0001
      && abs(rgbParsed!.blue - 12.0 / 255.0) < 0.0001
      && RGBHex.components(from: "E8850") == nil
      && RGBHex.components(from: "#GGGGGG") == nil)
check("19.2 RGBHex 分量拼回十六进制与原值一致，小写 hex 也可解析",
      RGBHex.string(red: 232.0 / 255.0, green: 133.0 / 255.0, blue: 12.0 / 255.0) == "#E8850C"
      && RGBHex.components(from: "e8850c") != nil)
let customProject = Project(name: "自定义色项目", color: .custom, customColorHex: "#7048E8")
let customEncoded = try! JSONEncoder().encode(customProject)
let customDecoded = try! JSONDecoder().decode(Project.self, from: customEncoded)
check("19.3 自定义色项目 Codable 往返：color 与 customColorHex 不丢失",
      customDecoded.color == .custom && customDecoded.customColorHex == "#7048E8")
let legacyProjectJSON = """
{"id":"\(UUID().uuidString)","name":"旧数据项目","color":"blue","isArchived":false}
"""
let legacyDecoded = try! JSONDecoder().decode(Project.self, from: Data(legacyProjectJSON.utf8))
check("19.4 旧数据（无 customColorHex 字段）正常解码，hex 为 nil、颜色为预设蓝",
      legacyDecoded.color == .blue && legacyDecoded.customColorHex == nil)
let customNoHexJSON = """
{"id":"\(UUID().uuidString)","name":"缺 hex 的自定义色","color":"custom","isArchived":false}
"""
let customNoHexDecoded = try! JSONDecoder().decode(Project.self, from: Data(customNoHexJSON.utf8))
check("19.5 color=custom 但缺 hex 时解码不崩溃，hex 为 nil（视图层回退中性灰）",
      customNoHexDecoded.color == .custom && customNoHexDecoded.customColorHex == nil)

// 20. 时间粒度：Node 默认精确到时分 + TimeGrid 分钟完整精度（2026-12-09 纠正：
//     要的是「精确到时分」自动勾选，不是 10 分钟步进；snapped 只清零秒，绝不改动分钟）
let defaultNode = Node(
    title: "默认时间粒度",
    projectID: ladderProject.id,
    kind: .task,
    status: .notStarted,
    start: sameDay,
    end: sameDay
)
check("20.1 新节点默认 includesTime == true（精确到时分默认选中）",
      defaultNode.includesTime)
var snapCal = Calendar(identifier: .gregorian)
snapCal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
func snappedHM(_ h: Int, _ m: Int) -> Date {
    TimeGrid.snapped(makeDate(2026, 12, 20, hour: h, minute: m, calendar: snapCal), calendar: snapCal)
}
check("20.2 TimeGrid 步进为 1 分钟，且 snapped 不改分钟：09:37 / 09:34 / 09:35 原样保留",
      TimeGrid.stepMinutes == 1
      && snappedHM(9, 37) == makeDate(2026, 12, 20, hour: 9, minute: 37, calendar: snapCal)
      && snappedHM(9, 34) == makeDate(2026, 12, 20, hour: 9, minute: 34, calendar: snapCal)
      && snappedHM(9, 35) == makeDate(2026, 12, 20, hour: 9, minute: 35, calendar: snapCal))
var secondComps = DateComponents()
secondComps.year = 2026; secondComps.month = 12; secondComps.day = 20
secondComps.hour = 9; secondComps.minute = 37; secondComps.second = 45
let dateWithSeconds = snapCal.date(from: secondComps)!
check("20.3 TimeGrid：12:00 不变、23:57 不进位仍当日、带秒时刻仅清零秒（09:37:45→09:37:00）",
      snappedHM(12, 0) == makeDate(2026, 12, 20, hour: 12, minute: 0, calendar: snapCal)
      && snappedHM(23, 57) == makeDate(2026, 12, 20, hour: 23, minute: 57, calendar: snapCal)
      && TimeGrid.snapped(dateWithSeconds, calendar: snapCal) == makeDate(2026, 12, 20, hour: 9, minute: 37, calendar: snapCal))

// 21. 内置取色器纯逻辑：HSBColor 与 hex 互转、hex 输入解析、拖动坐标映射、取色结果存储往返
check("21.1 HSBColor(hex:) → hex 往返一致（暖橙红/薄荷绿/白/黑/中灰/藏青）",
      ["#E85C29", "#00DB9F", "#FFFFFF", "#000000", "#808080", "#1E40AF"].allSatisfy {
          HSBColor(hex: $0)?.hex == $0
      })
check("21.2 hex 输入解析：无 # 前缀合法；非法色值（坏字符/长度不足/空串）返回 nil",
      HSBColor(hex: "E85C29") != nil
      && HSBColor(hex: "#XYZ123") == nil
      && HSBColor(hex: "#12345") == nil
      && HSBColor(hex: "") == nil)
check("21.3 拖动映射：SV 方块中心 (0.5, 0.5)、左上 (0, 1)、越界钳制；色相条 1/4 处与越界钳制",
      HSBColor.saturationBrightness(x: 50, y: 50, width: 100, height: 100).saturation == 0.5
      && HSBColor.saturationBrightness(x: 50, y: 50, width: 100, height: 100).brightness == 0.5
      && HSBColor.saturationBrightness(x: 0, y: 0, width: 100, height: 100).saturation == 0
      && HSBColor.saturationBrightness(x: 0, y: 0, width: 100, height: 100).brightness == 1
      && HSBColor.saturationBrightness(x: -10, y: 150, width: 100, height: 100).saturation == 0
      && HSBColor.saturationBrightness(x: -10, y: 150, width: 100, height: 100).brightness == 0
      && HSBColor.hue(x: 25, width: 100) == 0.25
      && HSBColor.hue(x: 200, width: 100) == 1)
let pickedHex = HSBColor(hue: 0.38, saturation: 0.85, brightness: 0.72).hex
let pickedProject = Project(name: "取色往返", color: .custom, customColorHex: pickedHex)
let pickedRoundtrip = try! JSONDecoder().decode(
    Project.self,
    from: JSONEncoder().encode(pickedProject)
)
check("21.4 取色区产出的 hex 存入 Project 后 Codable 往返不丢失",
      pickedRoundtrip.color == .custom && pickedRoundtrip.customColorHex == pickedHex)

// 22. 日历同步映射：只同步法定死线、定时/全天事件字段、事件标识存读与旧数据兼容、变更指纹
let syncProject = Project(name: "同步案件", color: .blue)
let timedStatutoryNode = Node(
    title: "举证期限",
    projectID: syncProject.id,
    kind: .task,
    status: .notStarted,
    start: makeDate(2026, 12, 18, hour: 9, minute: 0, calendar: snapCal),
    end: makeDate(2026, 12, 20, hour: 15, minute: 37, calendar: snapCal),
    includesTime: true,
    deadlineKind: .statutory
)
let allDayStatutoryNode = Node(
    title: "上诉期限",
    projectID: syncProject.id,
    kind: .task,
    status: .notStarted,
    start: makeDate(2026, 12, 18, hour: 9, minute: 0, calendar: snapCal),
    end: makeDate(2026, 12, 20, hour: 15, minute: 37, calendar: snapCal),
    includesTime: false,
    deadlineKind: .statutory
)
let plannedNode = Node(
    title: "普通计划",
    projectID: syncProject.id,
    kind: .task,
    status: .notStarted,
    start: makeDate(2026, 12, 18, hour: 9, minute: 0, calendar: snapCal),
    end: makeDate(2026, 12, 20, hour: 15, minute: 37, calendar: snapCal),
    includesTime: true,
    deadlineKind: .planned
)
check("22.1 同步资格：法定死线同步、计划时间不同步，planned 节点 descriptor 为 nil",
      CalendarSyncMapping.shouldSync(timedStatutoryNode)
      && !CalendarSyncMapping.shouldSync(plannedNode)
      && CalendarSyncMapping.descriptor(for: plannedNode, project: syncProject, calendar: snapCal) == nil)
let timedDescriptor = CalendarSyncMapping.descriptor(for: timedStatutoryNode, project: syncProject, calendar: snapCal)
check("22.2 定时事件：标题「案件名 · 节点名」、起于截止时刻 15:37、时长 1 小时、非全天",
      timedDescriptor?.title == "同步案件 · 举证期限"
      && timedDescriptor?.startDate == timedStatutoryNode.end
      && timedDescriptor?.endDate == timedStatutoryNode.end.addingTimeInterval(3600)
      && timedDescriptor?.isAllDay == false)
let allDayDescriptor = CalendarSyncMapping.descriptor(for: allDayStatutoryNode, project: syncProject, calendar: snapCal)
check("22.3 全天事件：落在截止日（当日 00:00 → 次日 00:00）、isAllDay",
      allDayDescriptor?.startDate == makeDate(2026, 12, 20, hour: 0, minute: 0, calendar: snapCal)
      && allDayDescriptor?.endDate == makeDate(2026, 12, 21, hour: 0, minute: 0, calendar: snapCal)
      && allDayDescriptor?.isAllDay == true)
check("22.4 无案件时标题只用节点名",
      CalendarSyncMapping.descriptor(for: timedStatutoryNode, project: nil, calendar: snapCal)?.title == "举证期限")
var identifiedNode = timedStatutoryNode
identifiedNode.calendarEventIdentifier = "EK-TEST-1234"
let identifiedRoundtrip = try! JSONDecoder().decode(
    Node.self,
    from: JSONEncoder().encode(identifiedNode)
)
check("22.5 calendarEventIdentifier Codable 往返保留",
      identifiedRoundtrip.calendarEventIdentifier == "EK-TEST-1234")
let encodedNodeObject = try! JSONSerialization.jsonObject(
    with: JSONEncoder().encode(timedStatutoryNode)
) as! [String: Any]
var legacyNodeObject = encodedNodeObject
legacyNodeObject.removeValue(forKey: "calendarEventIdentifier")
let legacyNode = try! JSONDecoder().decode(
    Node.self,
    from: JSONSerialization.data(withJSONObject: legacyNodeObject)
)
check("22.6 旧数据无 calendarEventIdentifier 字段时解码为 nil 不崩溃",
      legacyNode.calendarEventIdentifier == nil && legacyNode.id == timedStatutoryNode.id)
var renamedNode = timedStatutoryNode
renamedNode.title = "举证期限（改）"
var postponedNode = timedStatutoryNode
postponedNode.end = makeDate(2026, 12, 22, hour: 15, minute: 37, calendar: snapCal)
check("22.7 指纹：同输入稳定；改名或改期后指纹改变",
      CalendarSyncMapping.fingerprint(for: timedStatutoryNode, project: syncProject)
        == CalendarSyncMapping.fingerprint(for: timedStatutoryNode, project: syncProject)
      && CalendarSyncMapping.fingerprint(for: renamedNode, project: syncProject)
        != CalendarSyncMapping.fingerprint(for: timedStatutoryNode, project: syncProject)
      && CalendarSyncMapping.fingerprint(for: postponedNode, project: syncProject)
        != CalendarSyncMapping.fingerprint(for: timedStatutoryNode, project: syncProject))

// 23. 时间选择纯逻辑：预设表、分钟菜单疏密档、HH:MM 文本解析（合法/非法/全角兼容）
check("23.1 预设表：6 个常用时刻，均在合法时分范围内且含 09:00 与 15:30",
      TimeSelection.presets.count == 6
      && TimeSelection.presets.allSatisfy { (0...23).contains($0.hour) && (0...59).contains($0.minute) }
      && TimeSelection.isPreset(hour: 9, minute: 0)
      && TimeSelection.isPreset(hour: 15, minute: 30)
      && !TimeSelection.isPreset(hour: 9, minute: 37))
check("23.2 分钟菜单：当前值在档位上时恰为 7 个疏密档（00/05/10/15/20/30/45）",
      TimeSelection.minuteMenuOptions(currentMinute: 0) == [0, 5, 10, 15, 20, 30, 45]
      && TimeSelection.minuteMenuOptions(currentMinute: 45) == [0, 5, 10, 15, 20, 30, 45])
check("23.3 分钟菜单：当前值不在档位上（37）时并入且升序，菜单共 8 项",
      TimeSelection.minuteMenuOptions(currentMinute: 37) == [0, 5, 10, 15, 20, 30, 37, 45])
check("23.4 文本解析合法：09:37 / 9:37 / 9:5 / 00:00 / 23:59",
      TimeSelection.parse("09:37")?.hour == 9 && TimeSelection.parse("09:37")?.minute == 37
      && TimeSelection.parse("9:37")?.hour == 9 && TimeSelection.parse("9:37")?.minute == 37
      && TimeSelection.parse("9:5")?.minute == 5
      && TimeSelection.parse("00:00")?.hour == 0 && TimeSelection.parse("00:00")?.minute == 0
      && TimeSelection.parse("23:59")?.hour == 23 && TimeSelection.parse("23:59")?.minute == 59
      && TimeSelection.parse(" 14:00 ")?.hour == 14)
check("23.5 文本解析全角兼容：全角冒号与全角数字",
      TimeSelection.parse("9：37")?.hour == 9 && TimeSelection.parse("9：37")?.minute == 37
      && TimeSelection.parse("０９：３７")?.hour == 9 && TimeSelection.parse("０９：３７")?.minute == 37)
check("23.6 文本解析非法一律 nil：越界 / 缺段 / 多段 / 非数字 / 空串",
      TimeSelection.parse("24:00") == nil
      && TimeSelection.parse("9:60") == nil
      && TimeSelection.parse("9:") == nil
      && TimeSelection.parse(":30") == nil
      && TimeSelection.parse("9:37:11") == nil
      && TimeSelection.parse("abc") == nil
      && TimeSelection.parse("") == nil
      && TimeSelection.parse("937") == nil)
check("23.7 格式化与预设标签：09:37 / 15:30 零填充",
      TimeSelection.format(hour: 9, minute: 37) == "09:37"
      && TimeSelection.presetLabel((hour: 15, minute: 30)) == "15:30")

// 24. 列表 Excel 导出：中文表头、行组装口径、XLSX 字节结构、XML 转义、CRC32
let exportNow = makeDate(2026, 12, 9, hour: 10, minute: 0, calendar: calendar)
let exportGroups: [(project: Project, nodes: [Node])] = seed.projects.prefix(1).map { project in
    (project: project, nodes: seed.nodes.filter { $0.projectID == project.id })
}
let exportRows = NodeListExport.rows(groups: exportGroups, linkCounts: [:], now: exportNow)
check("24.1 表头恰 14 列，首尾为「案件名称」「范围说明」",
      NodeListExport.headers.count == 14
      && NodeListExport.headers.first == "案件名称"
      && NodeListExport.headers.last == "范围说明")
check("24.2 行数与分组节点数一致，每行 14 列",
      exportRows.count == exportGroups[0].nodes.count
      && exportRows.allSatisfy { $0.count == NodeListExport.headers.count })
check("24.3 首行案件名与节点标题与种子一致",
      exportRows.first?[0] == "华盛建设工程施工合同纠纷"
      && exportRows.first?[2] == "诉前财产保全与立案")
check("24.4 日期格式：无时分 yyyy-MM-dd、带时刻 yyyy-MM-dd HH:mm",
      exportRows.first { $0[2] == "一审举证期限" }?[6] == "2026-12-09"
      && exportRows.first { $0[2] == "一审开庭" }?[6] == "2026-12-15 09:30")
let exportXLSX = NodeListExport.xlsxData(groups: exportGroups, linkCounts: [:], now: exportNow)
let exportXLSXText = String(decoding: exportXLSX, as: UTF8.self)
check("24.5 XLSX 字节：PK 签名、含部件名与中文表头/标题（Stored 条目原文可检）",
      exportXLSX.starts(with: [0x50, 0x4B, 0x03, 0x04])
      && exportXLSXText.contains("[Content_Types].xml")
      && exportXLSXText.contains("xl/worksheets/sheet1.xml")
      && exportXLSXText.contains("案件名称")
      && exportXLSXText.contains("一审举证期限")
      && exportXLSXText.contains("节点列表"))
check("24.6 XML 转义：& < > \" ' 全部转义",
      XlsxWriter.escapeXML("a<b>&'") == "a&lt;b&gt;&amp;&apos;"
      && XlsxWriter.escapeXML("say \"hi\"") == "say &quot;hi&quot;")
check("24.7 列字母换算：1→A、26→Z、27→AA、52→AZ",
      XlsxWriter.columnLetters(1) == "A"
      && XlsxWriter.columnLetters(26) == "Z"
      && XlsxWriter.columnLetters(27) == "AA"
      && XlsxWriter.columnLetters(52) == "AZ")
check("24.8 CRC32 已知向量：空数据为 0、\"123456789\" 为标准校验值 0xCBF43926",
      CRC32.checksum(Data()) == 0
      && CRC32.checksum(Data("123456789".utf8)) == 0xCBF4_3926)

// 25. 文档外链：URL 校验、节点存读往返、旧数据兼容、存储层增删与非法拒绝
check("25.1 URL 校验合法：kdocs 分享链、带查询参数的 https、前后空白容忍",
      DocumentLink.isValid("https://www.kdocs.cn/l/abc123")
      && DocumentLink.isValid("http://example.com/a?b=1")
      && DocumentLink.validatedURL(from: " https://www.kdocs.cn/l/x ")?.host == "www.kdocs.cn")
check("25.2 URL 校验非法：无协议 / ftp / 无主机 / 空串 / 含空格",
      !DocumentLink.isValid("www.kdocs.cn/l/x")
      && !DocumentLink.isValid("ftp://example.com/x")
      && !DocumentLink.isValid("https://")
      && !DocumentLink.isValid("")
      && !DocumentLink.isValid("https://exa mple.com"))
var linkNode = seed.nodes[0]
linkNode.documentLinks = [DocumentLink(name: "证据目录", urlString: "https://www.kdocs.cn/l/abc123")]
let linkEncoded = try! JSONEncoder().encode(linkNode)
let linkDecoded = try! JSONDecoder().decode(Node.self, from: linkEncoded)
check("25.3 节点带链接 Codable 往返不丢失，host 解析正确",
      linkDecoded.documentLinks.count == 1
      && linkDecoded.documentLinks[0].name == "证据目录"
      && linkDecoded.documentLinks[0].host == "www.kdocs.cn")
var linkJSONObject = try! JSONSerialization.jsonObject(with: linkEncoded) as! [String: Any]
linkJSONObject.removeValue(forKey: "documentLinks")
let legacyNodeData = try! JSONSerialization.data(withJSONObject: linkJSONObject)
let legacyNodeDecoded = try! JSONDecoder().decode(Node.self, from: legacyNodeData)
check("25.4 旧数据无 documentLinks 字段时解码为空数组", legacyNodeDecoded.documentLinks.isEmpty)
let linkStore = AppStore(store: JSONFileStore(fileURL: tmp.appendingPathComponent("links-data.json")), useSeedOnly: true)
let linkNodeID = linkStore.data.nodes[0].id
let addOK = linkStore.addDocumentLink(nodeID: linkNodeID, name: "WPS 证据目录", urlString: "https://www.kdocs.cn/l/abc123")
let addBad = linkStore.addDocumentLink(nodeID: linkNodeID, name: "坏链", urlString: "notaurl")
check("25.5 存储层：合法链接添加成功、非法被拒绝且未写入",
      addOK && !addBad && linkStore.node(with: linkNodeID)?.documentLinks.count == 1)
if let savedLink = linkStore.node(with: linkNodeID)?.documentLinks.first {
    linkStore.deleteDocumentLink(nodeID: linkNodeID, linkID: savedLink.id)
}
check("25.6 存储层：删除后链接归零", linkStore.node(with: linkNodeID)?.documentLinks.isEmpty == true)

// 26. 最近使用颜色：记录/去重/上限、AppData 存读往返与旧数据兼容
check("26.1 记录：新色置顶、重复使用回到顶部且不重复",
      RecentCustomColors.recording("#111111", into: []) == ["#111111"]
      && RecentCustomColors.recording("#222222", into: ["#111111"]) == ["#222222", "#111111"]
      && RecentCustomColors.recording("#111111", into: ["#222222", "#111111"]) == ["#111111", "#222222"])
check("26.2 记录：归一化（小写、无 # 统一为大写带 #），非法 hex 忽略",
      RecentCustomColors.recording("1e40af", into: []) == ["#1E40AF"]
      && RecentCustomColors.recording("zzzzzz", into: ["#111111"]) == ["#111111"])
check("26.3 记录：上限 6 个，超出截断尾部",
      RecentCustomColors.recording(
        "#FF8800",
        into: ["#AA0000", "#00AA00", "#0000AA", "#AAAA00", "#AA00AA", "#00AAAA"]
      ) == ["#FF8800", "#AA0000", "#00AA00", "#0000AA", "#AAAA00", "#AA00AA"])
var recentData = AppData.seed()
recentData.recentCustomColors = ["#1E40AF", "#92695A"]
let recentFileStore = JSONFileStore(fileURL: tmp.appendingPathComponent("recent-data.json"))
try! recentFileStore.save(recentData)
let recentLoaded = (try? recentFileStore.load()) ?? nil
check("26.4 AppData 存读往返：recentCustomColors 不丢失",
      recentLoaded?.recentCustomColors == ["#1E40AF", "#92695A"])
let recentRaw = try! Data(contentsOf: tmp.appendingPathComponent("recent-data.json"))
var recentJSONObject = try! JSONSerialization.jsonObject(with: recentRaw) as! [String: Any]
recentJSONObject.removeValue(forKey: "recentCustomColors")
let strippedRecentData = try! JSONSerialization.data(withJSONObject: recentJSONObject)
let strippedRecent = try! AppData.decode(from: strippedRecentData)
check("26.5 旧数据无 recentCustomColors 字段时解码为空数组且节点数不变",
      strippedRecent.recentCustomColors.isEmpty && strippedRecent.nodes.count == 15)

// 27. 当事人诉讼地位/归属：枚举完整性、存读往返、旧数据兼容、未知值容错、种子定档、展示文本
check("27.1 诉讼地位枚举完整：9 个值且标签齐全",
      PartyRole.allCases.count == 9
      && Set(PartyRole.allCases.map(\.label)) == ["原告", "被告", "第三人", "申请人", "被申请人", "上诉人", "被上诉人", "申请执行人", "被执行人"])
check("27.2 归属枚举完整：3 个值且标签齐全",
      PartySide.allCases.count == 3
      && Set(PartySide.allCases.map(\.label)) == ["我方", "对方", "其他"])
let partyProject = Project(name: "角色往返", color: .blue, clientName: "某公司", partyRole: .defendant, partySide: .opposing)
let partyEncoded = try! JSONEncoder().encode(partyProject)
let partyDecoded = try! JSONDecoder().decode(Project.self, from: partyEncoded)
check("27.3 存读往返：partyRole/partySide 不丢失",
      partyDecoded.partyRole == .defendant && partyDecoded.partySide == .opposing)
var partyJSONObject = try! JSONSerialization.jsonObject(with: partyEncoded) as! [String: Any]
partyJSONObject.removeValue(forKey: "partyRole")
partyJSONObject.removeValue(forKey: "partySide")
let legacyPartyData = try! JSONSerialization.data(withJSONObject: partyJSONObject)
let legacyParty = try! JSONDecoder().decode(Project.self, from: legacyPartyData)
check("27.4 旧数据无 partyRole/partySide 时解码为 nil（未定）且当事人名保留",
      legacyParty.partyRole == nil && legacyParty.partySide == nil && legacyParty.clientName == "某公司")
var unknownJSONObject = partyJSONObject
unknownJSONObject["partyRole"] = "不存在的地位"
unknownJSONObject["partySide"] = "不存在的归属"
let unknownPartyData = try! JSONSerialization.data(withJSONObject: unknownJSONObject)
let unknownParty = try! JSONDecoder().decode(Project.self, from: unknownPartyData)
check("27.5 未知枚举 raw 值容错解码为 nil，不整档拒读",
      unknownParty.partyRole == nil && unknownParty.partySide == nil)
let seedForParty = AppData.seed()
let seedByID = Dictionary(uniqueKeysWithValues: seedForParty.projects.map { ($0.id, $0) })
check("27.6 种子定档（引用）：华盛主案 原告·我方 / 鼎泰追偿 原告·我方",
      seedByID[AppData.huashengProjectID]?.effectivePartyRole == .plaintiff && seedByID[AppData.huashengProjectID]?.effectivePartySide == .ours
      && seedByID[AppData.dingtaiProjectID]?.effectivePartyRole == .plaintiff && seedByID[AppData.dingtaiProjectID]?.effectivePartySide == .ours)
check("27.7 种子定档（引用）：星河仲裁 被申请人·我方 / 华盛保全 申请人·我方",
      seedByID[AppData.xingheProjectID]?.effectivePartyRole == .respondent && seedByID[AppData.xingheProjectID]?.effectivePartySide == .ours
      && seedByID[AppData.huashengArchive2024ProjectID]?.effectivePartyRole == .applicant && seedByID[AppData.huashengArchive2024ProjectID]?.effectivePartySide == .ours)
check("27.8 展示文本：旧字段回退与引用解析都带地位前缀",
      partyProject.clientDisplayText == "被告 某公司"
      && Project(name: "无地位", color: .blue, clientName: "某公司").clientDisplayText == "某公司"
      && Project(name: "无当事人", color: .blue).clientDisplayText == nil
      && Project(name: "引用展示", color: .blue, parties: [PartyReference(personId: AppData.huashengPersonID, role: .plaintiff, side: .ours)])
          .partyDisplayText(personNames: [AppData.huashengPersonID: "华盛建工集团"]) == "原告 华盛建工集团")

// 28. 人员库：v2→v3 迁移（不按姓名合并）、种子人员/关系、Store 级 CRUD 与删人语义
let legacyV2JSON = """
{"schemaVersion":2,"projects":[
{"id":"11111111-1111-1111-1111-111111111111","name":"甲案","color":"blue","clientName":"同名公司","partyRole":"plaintiff","partySide":"ours","isArchived":false},
{"id":"22222222-2222-2222-2222-222222222222","name":"乙案","color":"purple","clientName":"同名公司","partyRole":"defendant","partySide":"opposing","isArchived":false},
{"id":"33333333-3333-3333-3333-333333333333","name":"丙案","color":"teal","isArchived":false}
],"nodes":[],"links":[],"triggeredAlerts":[],"workspaceTemplate":"legal","recentCustomColors":[]}
"""
let migratedV2 = try! AppData.decodeWithMeta(from: Data(legacyV2JSON.utf8))
check("28.1 v2 迁移：同名当事人不合并，各生成一个 Person，版本号升至 3",
      migratedV2.sourceVersion == 2 && migratedV2.data.persons.count == 2
      && migratedV2.data.schemaVersion == 3
      && Set(migratedV2.data.persons.map(\.name)) == ["同名公司"])
check("28.2 迁移保留每案地位/归属、旧字段清空、无当事人案件不生成引用",
      migratedV2.data.projects[0].parties.first?.role == .plaintiff && migratedV2.data.projects[0].parties.first?.side == .ours
      && migratedV2.data.projects[1].parties.first?.role == .defendant && migratedV2.data.projects[1].parties.first?.side == .opposing
      && migratedV2.data.projects.allSatisfy { $0.clientName == nil }
      && migratedV2.data.projects[2].parties.isEmpty)
let remigrated = try! AppData.decode(from: try! JSONEncoder().encode(migratedV2.data))
check("28.3 迁移幂等：再存再读不重复生成 Person",
      remigrated.persons.count == 2 && remigrated.projects[0].parties.count == 1)
check("28.4 种子人员库：3 人，华盛建工集团被 3 案引用且为法人",
      seedForParty.persons.count == 3
      && seedForParty.projects.filter { $0.parties.contains { $0.personId == AppData.huashengPersonID } }.count == 3
      && seedForParty.persons.first { $0.id == AppData.huashengPersonID }?.kind == .legalEntity)
check("28.5 种子关系：王建国 → 华盛建工集团 法定代表人 1 条",
      seedForParty.personRelations.count == 1
      && seedForParty.personRelations[0].type == .legalRepresentative
      && seedForParty.personRelations[0].fromId == AppData.wangJianguoPersonID
      && seedForParty.personRelations[0].toId == AppData.huashengPersonID)
check("28.6 关系类型枚举完整：6 个值且正反向称谓齐备",
      PersonRelationType.allCases.count == 6
      && PersonRelationType.agency.outgoingLabel == "代理" && PersonRelationType.agency.incomingLabel == "代理人"
      && PersonRelationType.legalRepresentative.incomingLabel == "法定代表人")
check("28.7 类型推断：机构后缀→法人，人名→自然人",
      Person.inferredKind(forName: "某某有限公司") == .legalEntity
      && Person.inferredKind(forName: "张三") == .natural)
let personStore = AppStore(store: JSONFileStore(fileURL: tmp.appendingPathComponent("persons.json")), useSeedOnly: true)
check("28.8 引用计数：华盛参与 3 案、王建国 0 案",
      personStore.caseCount(forPerson: AppData.huashengPersonID) == 3
      && personStore.caseCount(forPerson: AppData.wangJianguoPersonID) == 0)
let addedRelation = personStore.addRelation(fromId: AppData.wangJianguoPersonID, toId: AppData.xinghePersonID, type: .agency, note: "仲裁代理")
check("28.9 关系新增后双向可见",
      addedRelation != nil
      && personStore.relations(forPerson: AppData.wangJianguoPersonID).count == 2
      && personStore.relations(forPerson: AppData.xinghePersonID).count == 1)
check("28.10 关系禁止自连",
      personStore.addRelation(fromId: AppData.huashengPersonID, toId: AppData.huashengPersonID, type: .other) == nil)
personStore.deleteRelation(id: addedRelation!.id)
check("28.11 关系删除", personStore.relations(forPerson: AppData.wangJianguoPersonID).count == 1)
personStore.deletePerson(id: AppData.huashengPersonID)
check("28.12 删人语义：本人移除、3 案引用清除、涉及关系清除，其余不动",
      personStore.person(id: AppData.huashengPersonID) == nil
      && personStore.data.projects.allSatisfy { !$0.parties.contains { $0.personId == AppData.huashengPersonID } }
      && personStore.data.personRelations.isEmpty
      && personStore.data.persons.count == 2
      && personStore.data.projects.count == 4)

// 29. v0.3.1 里程碑：日历同步资格与标记、重复关系拒绝、项目+人员原子撤销、外链/人员检索与附件计数、人员跳转
var doneStatutoryNode = timedStatutoryNode
doneStatutoryNode.status = .done
var skippedStatutoryNode = timedStatutoryNode
skippedStatutoryNode.status = .skipped
let archivedSyncProject = Project(name: "归档同步案件", color: .blue, isArchived: true)
check("29.1a 日历同步资格：活跃法定死线同步；完成/未触发/归档案件的不同步",
      CalendarSyncMapping.shouldSync(timedStatutoryNode, project: syncProject)
      && !CalendarSyncMapping.shouldSync(doneStatutoryNode, project: syncProject)
      && !CalendarSyncMapping.shouldSync(skippedStatutoryNode, project: syncProject)
      && !CalendarSyncMapping.shouldSync(timedStatutoryNode, project: archivedSyncProject)
      && CalendarSyncMapping.descriptor(
          for: doneStatutoryNode,
          project: syncProject,
          calendar: snapCal
      ) == nil)
let markerNotes = CalendarSyncMapping.descriptor(
    for: timedStatutoryNode,
    project: syncProject,
    calendar: snapCal
)?.notes
check("29.1b 事件备注带 [netlas-node:<UUID>] 标记且可确定性回读",
      markerNotes?.contains(CalendarSyncMapping.marker(for: timedStatutoryNode.id)) == true
      && CalendarSyncMapping.nodeID(fromEventNotes: markerNotes) == timedStatutoryNode.id
      && CalendarSyncMapping.nodeID(fromEventNotes: "法定死线 · 由 Netlas 同步") == nil
      && CalendarSyncMapping.nodeID(fromEventNotes: nil) == nil)

let relationStore = AppStore(
    store: JSONFileStore(fileURL: tmp.appendingPathComponent("relations-dupe.json")),
    useSeedOnly: true
)
let firstDuplicateRelation = relationStore.addRelation(
    fromId: AppData.wangJianguoPersonID,
    toId: AppData.xinghePersonID,
    type: .guarantee,
    note: "第一次"
)
let duplicateRelation = relationStore.addRelation(
    fromId: AppData.wangJianguoPersonID,
    toId: AppData.xinghePersonID,
    type: .guarantee,
    note: "重复备注不应落盘"
)
check("29.2 重复 (fromId, toId, type) 关系被拒绝，不产生第二条",
      firstDuplicateRelation != nil
      && duplicateRelation == nil
      && relationStore.data.personRelations.filter {
          $0.fromId == AppData.wangJianguoPersonID
              && $0.toId == AppData.xinghePersonID
              && $0.type == .guarantee
      }.count == 1)

let atomicStore = AppStore(
    store: JSONFileStore(fileURL: tmp.appendingPathComponent("atomic-project.json")),
    useSeedOnly: true
)
let undoCountBeforeAtomicSave = atomicStore.undoStack.count
let atomicProject = atomicStore.saveProjectFromEditor(
    existingProjectID: nil,
    input: ProjectEditorInput(
        name: "原子案件",
        color: .custom,
        customColorHex: "#123456",
        caseNumber: "ATOMIC-1",
        court: nil,
        parties: [
            ProjectEditorPartyInput(
                existingPersonID: nil,
                newPersonName: "原子新当事人",
                role: .plaintiff,
                side: .ours
            )
        ],
        blueprintID: nil,
        folderPath: nil,
        folderBookmarkData: nil,
        isArchived: false
    )
)
let atomicPersonCreated = atomicStore.data.persons.first { $0.name == "原子新当事人" }
check("29.3a 项目+内联人员一次保存只产生一个撤销帧",
      atomicProject != nil
      && atomicPersonCreated != nil
      && atomicStore.project(with: atomicProject!.id) != nil
      && atomicStore.data.persons.count == seed.persons.count + 1
      && atomicStore.undoStack.count == undoCountBeforeAtomicSave + 1)
atomicStore.undo()
check("29.3b 单次 ⌘Z 同时回滚项目与内联新建人员",
      atomicProject.map { atomicStore.project(with: $0.id) == nil } == true
      && atomicPersonCreated.map { atomicStore.person(id: $0.id) == nil } == true
      && atomicStore.data.persons.count == seed.persons.count
      && atomicStore.data.projects.count == seed.projects.count)

var searchData = AppData.seed()
let searchNodeIndex = searchData.nodes.firstIndex { $0.id == AppData.SeedIDs.huashengPreservation } ?? 0
let searchNodeID = searchData.nodes[searchNodeIndex].id
let searchProjectID = searchData.nodes[searchNodeIndex].projectID
searchData.nodes[searchNodeIndex].attachments = [
    DocumentAttachment(
        displayName: "本地证据原件.pdf",
        originalFileName: "本地证据原件.pdf",
        lastKnownPath: "/tmp/本地证据原件.pdf",
        category: .evidence
    )
]
searchData.nodes[searchNodeIndex].documentLinks = [
    DocumentLink(
        name: "庭审云卷",
        note: "用于质证的关键版本",
        urlString: "https://www.kdocs.cn/l/milestone"
    )
]
let linkNameHits = RelationGraphEngine.search(query: "庭审云卷", data: searchData, includeArchived: true)
let linkNoteHits = RelationGraphEngine.search(query: "质证的关键版本", data: searchData, includeArchived: true)
check("29.4a 外链按 displayName 与 note 命中，理由为「匹配外链：displayName」",
      linkNameHits.contains { $0.focus == .node(searchNodeID) && $0.matchReason == "匹配外链：庭审云卷" }
      && linkNoteHits.contains { $0.focus == .node(searchNodeID) && $0.matchReason == "匹配外链：庭审云卷" })
let searchSubgraph = RelationGraphEngine.extract(
    query: RelationQuery(focus: .node(searchNodeID)),
    data: searchData,
    now: anchorNow
)
let searchProjectSubgraph = RelationGraphEngine.extract(
    query: RelationQuery(focus: .project(searchProjectID), includeAllCasesInProjectMode: true),
    data: searchData,
    now: anchorNow
)
let expectedProjectAttachmentCount = searchData.nodes
    .filter { $0.projectID == searchProjectID }
    .reduce(0) { $0 + $1.attachments.count + $1.documentLinks.count }
check("29.4b 附件计数：节点模式与案件模式都计入本地附件 + 云外链",
      searchSubgraph.items.first { $0.id == searchNodeID }?.attachmentCount == 2
      && searchProjectSubgraph.items.first { $0.id == searchProjectID }?.attachmentCount
          == expectedProjectAttachmentCount
      && expectedProjectAttachmentCount >= 2)
let personSearchIndex = searchData.persons.firstIndex { $0.id == AppData.wangJianguoPersonID } ?? 0
searchData.persons[personSearchIndex].phone = "13800001111"
searchData.persons[personSearchIndex].note = "本案关键联络人"
let personNameHits = RelationGraphEngine.searchPersons(query: "王建国", data: searchData)
let personPhoneHits = RelationGraphEngine.searchPersons(query: "13800001111", data: searchData)
let personNoteHits = RelationGraphEngine.searchPersons(query: "关键联络人", data: searchData)
check("29.4c 人员检索：姓名/电话/备注均可命中且指向同一人员",
      personNameHits.contains { $0.personID == AppData.wangJianguoPersonID }
      && personPhoneHits.contains {
          $0.personID == AppData.wangJianguoPersonID && $0.matchReason == "匹配联系电话"
      }
      && personNoteHits.contains {
          $0.personID == AppData.wangJianguoPersonID && $0.matchReason == "匹配人员备注"
      })

let navigationStore = AppStore(
    store: JSONFileStore(fileURL: tmp.appendingPathComponent("person-nav.json")),
    useSeedOnly: true
)
navigationStore.selectedPersonID = nil
navigationStore.requestedView = nil
navigationStore.openPerson(AppData.huashengPersonID)
check("29.5 openPerson 选中人员并请求切换到人员库",
      navigationStore.selectedPersonID == AppData.huashengPersonID
      && navigationStore.requestedView == .persons)

// 30. v0.3.2：O(1) 索引即时一致性 + 防抖后台落盘 + save 取消待写快照
let cacheStore = AppStore(
    store: JSONFileStore(fileURL: tmp.appendingPathComponent("m2-index-cache.json")),
    useSeedOnly: true
)
let cacheProject = cacheStore.addProject(name: "索引缓存案件", color: .teal)
let cachePerson = cacheStore.addPerson(name: "索引缓存人员")
cacheStore.selectedNodeID = nil
let cacheNode = cacheStore.addNode(title: "索引缓存节点", projectID: cacheProject.id)
cacheStore.selectedNodeID = nil
let cacheParent = cacheStore.addNode(title: "索引缓存父节点", projectID: cacheProject.id)
cacheStore.selectedNodeID = nil
var cacheChild = cacheStore.addNode(title: "索引缓存子节点", projectID: cacheProject.id)
cacheChild.parentID = cacheParent.id
cacheStore.updateNode(cacheChild)
cacheStore.selectedNodeID = nil
let cacheLink = cacheStore.addLink(
    sourceID: cacheNode.id,
    targetID: cacheParent.id,
    kind: .reference
)
check("30.1a 新增后 O(1) 索引立即命中 node/project/person/links/children",
      cacheStore.node(with: cacheNode.id) != nil
      && cacheStore.project(with: cacheProject.id)?.name == "索引缓存案件"
      && cacheStore.person(id: cachePerson.id)?.name == "索引缓存人员"
      && cacheLink.map { cacheStore.links(involving: cacheNode.id).contains($0) } == true
      && cacheStore.children(of: cacheParent.id).contains { $0.id == cacheChild.id })
cacheStore.setParties(
    projectId: cacheProject.id,
    parties: [PartyReference(personId: cachePerson.id, role: .plaintiff, side: .ours)]
)
check("30.1b 案件引用计数缓存：referenceCount/caseCount 立即更新",
      cacheStore.referenceCount(forPerson: cachePerson.id) == 1
      && cacheStore.caseCount(forPerson: cachePerson.id) == 1)
var cacheEditedNode = cacheStore.node(with: cacheNode.id)!
cacheEditedNode.title = "索引缓存节点·改"
cacheStore.updateNode(cacheEditedNode)
check("30.1c 编辑后索引读取新标题",
      cacheStore.node(with: cacheNode.id)?.title == "索引缓存节点·改")
cacheStore.deleteNode(cacheNode.id)
check("30.1d 删除后索引立即消失且连线清空",
      cacheStore.node(with: cacheNode.id) == nil
      && cacheStore.links(involving: cacheNode.id).isEmpty)
cacheStore.undo()
check("30.1e 撤销后索引恢复节点与连线",
      cacheStore.node(with: cacheNode.id)?.title == "索引缓存节点·改"
      && cacheStore.links(involving: cacheNode.id).count == 1)
var cacheEditedPerson = cacheStore.person(id: cachePerson.id)!
cacheEditedPerson.name = "索引缓存人员·改"
cacheStore.updatePerson(cacheEditedPerson)
check("30.1f 人员编辑后索引读取新姓名",
      cacheStore.person(id: cachePerson.id)?.name == "索引缓存人员·改")
cacheStore.deletePerson(id: cachePerson.id)
check("30.1g 删除人员后索引消失且引用计数归零",
      cacheStore.person(id: cachePerson.id) == nil
      && cacheStore.referenceCount(forPerson: cachePerson.id) == 0)
cacheStore.undo()
check("30.1h 撤销删人后人员与引用计数恢复",
      cacheStore.person(id: cachePerson.id)?.name == "索引缓存人员·改"
      && cacheStore.referenceCount(forPerson: cachePerson.id) == 1)
var cacheEditedProject = cacheStore.project(with: cacheProject.id)!
cacheEditedProject.name = "索引缓存案件·改"
cacheStore.updateProject(cacheEditedProject)
check("30.1i 项目编辑后索引读取新名称",
      cacheStore.project(with: cacheProject.id)?.name == "索引缓存案件·改")
cacheStore.deleteProject(cacheProject.id)
check("30.1j 删除项目后索引消失且其节点清空",
      cacheStore.project(with: cacheProject.id) == nil
      && cacheStore.node(with: cacheChild.id) == nil)
cacheStore.undo()
check("30.1k 撤销删项目后项目与子节点索引恢复",
      cacheStore.project(with: cacheProject.id)?.name == "索引缓存案件·改"
      && cacheStore.node(with: cacheChild.id) != nil)

let debounceURL = tmp.appendingPathComponent("m2-debounced.json")
let debounceFileStore = JSONFileStore(fileURL: debounceURL)
try! debounceFileStore.save(AppData.seed())
let debounceStore = AppStore(store: debounceFileStore, useSeedOnly: false)
let debounceNodeID = AppData.SeedIDs.huashengEvidence
var debounceNode = debounceStore.node(with: debounceNodeID)!
debounceNode.title = "防抖标题"
debounceNode.notes = "防抖备注"
debounceStore.updateNode(debounceNode, debounced: true)
check("30.2a debounced 更新立即反映于内存",
      debounceStore.node(with: debounceNodeID)?.title == "防抖标题"
      && debounceStore.node(with: debounceNodeID)?.notes == "防抖备注")
debounceStore.flushPendingSave()
let debounceReload = try! debounceFileStore.load()!
let reloadedDebounceNode = debounceReload.nodes.first { $0.id == debounceNodeID }
check("30.2b flushPendingSave 将标题与备注持久化到磁盘",
      reloadedDebounceNode?.title == "防抖标题"
      && reloadedDebounceNode?.notes == "防抖备注")

var pendingSnapshotNode = debounceStore.node(with: debounceNodeID)!
pendingSnapshotNode.title = "待写旧快照"
debounceStore.updateNode(pendingSnapshotNode, debounced: true)
var newerSnapshotNode = debounceStore.node(with: debounceNodeID)!
newerSnapshotNode.title = "同步新快照"
debounceStore.updateNode(newerSnapshotNode)
Thread.sleep(forTimeInterval: 0.35)
let latestReload = try! debounceFileStore.load()!
check("30.3 save() 取消待写防抖且不回退更新的状态",
      latestReload.nodes.first { $0.id == debounceNodeID }?.title == "同步新快照")

// 31. v0.4.0：利害冲突引擎 + 统一人员/跨案关系图谱
let m3ConflictPersonID = UUID()
let m3OtherPersonID = UUID()
let m3ThirdPersonID = UUID()
let m3DirectProjectA = UUID()
let m3DirectProjectB = UUID()
let m3ThirdPartyProject = UUID()
let m3SameSideProject = UUID()
let m3UnrelatedProject = UUID()
let m3DirectData = AppData(
    schemaVersion: AppData.currentSchemaVersion,
    projects: [
        Project(
            id: m3DirectProjectA,
            name: "直接冲突案A",
            color: .blue,
            parties: [PartyReference(
                personId: m3ConflictPersonID,
                role: .plaintiff,
                side: .ours
            )]
        ),
        Project(
            id: m3DirectProjectB,
            name: "直接冲突案B",
            color: .purple,
            parties: [PartyReference(
                personId: m3ConflictPersonID,
                role: .defendant,
                side: .opposing
            )]
        ),
        Project(
            id: m3ThirdPartyProject,
            name: "第三人案",
            color: .green,
            parties: [PartyReference(
                personId: m3ConflictPersonID,
                role: .thirdParty,
                side: .other
            )]
        ),
        Project(
            id: m3SameSideProject,
            name: "同侧案",
            color: .teal,
            parties: [PartyReference(
                personId: m3ConflictPersonID,
                role: .plaintiff,
                side: .ours
            )]
        ),
        Project(
            id: m3UnrelatedProject,
            name: "无关案",
            color: .orange,
            parties: [
                PartyReference(personId: m3OtherPersonID, role: .plaintiff, side: .ours),
                PartyReference(personId: m3ThirdPersonID, role: .defendant, side: .opposing),
            ]
        ),
    ],
    nodes: [],
    persons: [
        Person(id: m3ConflictPersonID, name: "冲突当事人"),
        Person(id: m3OtherPersonID, name: "无关人员"),
        Person(id: m3ThirdPersonID, name: "另一人员"),
    ]
)
let m3DirectConflicts = InterestConflictEngine.detect(in: m3DirectData)
check("31.1a 同一人分居两案我方/对方时检出直接利害冲突",
      m3DirectConflicts.count == 2
      && m3DirectConflicts.allSatisfy {
          $0.kind == .direct && $0.opposingProjectID == m3DirectProjectB
      }
      && Set(m3DirectConflicts.map(\.ourProjectID)) == Set([m3DirectProjectA, m3SameSideProject])
      && m3DirectConflicts.contains { $0.summary.contains("直接冲突案A") }
      && m3DirectConflicts.contains { $0.summary.contains("直接冲突案B") })
check("31.1b 第三人/同侧/无关人员不产生利害冲突误报",
      m3DirectConflicts.allSatisfy {
          $0.ourPersonID == m3ConflictPersonID
              && $0.opposingPersonID == m3ConflictPersonID
      })
let m3DirectPersonGraph = RelationGraphEngine.extract(
    query: RelationQuery(
        focus: .person(m3ConflictPersonID),
        maxHops: 1,
        includeArchived: true
    ),
    data: m3DirectData,
    now: anchorNow
)
check("31.1c 人员卡片冲突计数按冲突条数统计，直接冲突不重复计数",
      m3DirectPersonGraph.items.first { $0.id == m3ConflictPersonID }?.conflictCount == 2
      && m3DirectPersonGraph.items.first { $0.id == m3ConflictPersonID }?.nodeCount == 4)

let m3RelatedOurPersonID = UUID()
let m3RelatedOppPersonID = UUID()
let m3RelatedProjectA = UUID()
let m3RelatedProjectB = UUID()
var m3RelatedData = AppData(
    schemaVersion: AppData.currentSchemaVersion,
    projects: [
        Project(
            id: m3RelatedProjectA,
            name: "关联方我方案",
            color: .blue,
            parties: [PartyReference(
                personId: m3RelatedOurPersonID,
                role: .plaintiff,
                side: .ours
            )]
        ),
        Project(
            id: m3RelatedProjectB,
            name: "关联方对方案",
            color: .pink,
            parties: [PartyReference(
                personId: m3RelatedOppPersonID,
                role: .defendant,
                side: .opposing
            )]
        ),
    ],
    nodes: [],
    persons: [
        Person(id: m3RelatedOurPersonID, name: "关联我方人员"),
        Person(id: m3RelatedOppPersonID, name: "关联对方人员"),
    ],
    personRelations: [
        PersonRelation(
            fromId: m3RelatedOurPersonID,
            toId: m3RelatedOppPersonID,
            type: .legalRepresentative
        ),
    ]
)
let m3RelatedConflicts = InterestConflictEngine.detect(in: m3RelatedData)
check("31.2a 1 跳人员关系串联我方与对方时检出关联方冲突",
      m3RelatedConflicts.count == 1
      && m3RelatedConflicts[0].kind == .relatedParty
      && m3RelatedConflicts[0].relationType == .legalRepresentative
      && m3RelatedConflicts[0].summary.contains("法定代表人"))
m3RelatedData.personRelations = []
check("31.2b 移除人员关系后关联方冲突消失",
      InterestConflictEngine.detect(in: m3RelatedData).isEmpty)

let m3HistoryPersonID = UUID()
let m3ActiveHistoryProject = UUID()
let m3ArchivedHistoryProject = UUID()
let m3HistoryData = AppData(
    schemaVersion: AppData.currentSchemaVersion,
    projects: [
        Project(
            id: m3ActiveHistoryProject,
            name: "当前我方案",
            color: .blue,
            parties: [PartyReference(
                personId: m3HistoryPersonID,
                role: .plaintiff,
                side: .ours
            )]
        ),
        Project(
            id: m3ArchivedHistoryProject,
            name: "历史归档对方案",
            color: .orange,
            parties: [PartyReference(
                personId: m3HistoryPersonID,
                role: .defendant,
                side: .opposing
            )],
            isArchived: true
        ),
    ],
    nodes: [],
    persons: [Person(id: m3HistoryPersonID, name: "历史当事人")]
)
check("31.3a includeArchived=false 排除仅涉及归档案的历史冲突",
      InterestConflictEngine.detect(in: m3HistoryData, includeArchived: false).isEmpty)
let m3AllHistoryConflicts = InterestConflictEngine.detect(
    in: m3HistoryData,
    includeArchived: true
)
check("31.3b includeArchived=true 捕获历史归档冲突并标记包含归档案",
      m3AllHistoryConflicts.count == 1
      && m3AllHistoryConflicts[0].kind == .direct
      && m3AllHistoryConflicts[0].ourProjectID == m3ActiveHistoryProject
      && m3AllHistoryConflicts[0].opposingProjectID == m3ArchivedHistoryProject
      && m3AllHistoryConflicts[0].involvesArchivedProject)

let m3DraftStore = AppStore(
    store: JSONFileStore(fileURL: tmp.appendingPathComponent("m3-draft-conflicts.json")),
    initialDataOverride: m3HistoryData
)
let m3DraftParties = [PartyReference(
    personId: m3HistoryPersonID,
    role: .plaintiff,
    side: .ours
)]
let m3DraftConflicts = m3DraftStore.interestConflictsForDraft(
    projectID: nil,
    draftParties: m3DraftParties
)
check("31.3c 保存前草稿预检即检出与归档案件的冲突",
      m3DraftConflicts.count == 1
      && m3DraftConflicts[0].kind == .direct
      && m3DraftConflicts[0].opposingProjectID == m3ArchivedHistoryProject
      && m3DraftConflicts[0].ourProjectID != m3ActiveHistoryProject
      && m3DraftConflicts[0].involvesArchivedProject
      && m3DraftConflicts[0].summary.contains("历史归档对方案"))
let m3EditDraftConflicts = m3DraftStore.interestConflictsForDraft(
    projectID: m3ActiveHistoryProject,
    draftParties: m3DraftParties
)
check("31.3d 编辑已有案件草稿预检同样返回仅涉及该案的冲突",
      m3EditDraftConflicts.count == 1
      && m3EditDraftConflicts[0].ourProjectID == m3ActiveHistoryProject
      && m3EditDraftConflicts[0].opposingProjectID == m3ArchivedHistoryProject)
check("31.3e AppStore 冲突缓存区分 includeArchived",
      m3DraftStore.interestConflicts(includeArchived: false).isEmpty
      && m3DraftStore.interestConflicts(includeArchived: true).count == 1
      && m3DraftStore.interestConflicts(involvingPerson: m3HistoryPersonID).count == 1)

let m3PersonSeed = AppData.seed()
let m3PersonGraph = RelationGraphEngine.extract(
    query: RelationQuery(
        focus: .person(AppData.wangJianguoPersonID),
        maxHops: nil,
        includeArchived: true
    ),
    data: m3PersonSeed,
    now: anchorNow
)
let m3PersonCaseIDs = Set(
    m3PersonGraph.items.filter { !$0.isPerson }.map(\.id)
)
let m3ExpectedHuashengCaseIDs: Set<UUID> = [
    AppData.huashengProjectID,
    AppData.dingtaiProjectID,
    AppData.huashengArchive2024ProjectID,
]
check("31.4a 人员视角以王建国为中心，穿透到华盛建工集团与 3 件华盛案件",
      m3PersonGraph.centerID == AppData.wangJianguoPersonID
      && m3PersonGraph.items.contains { $0.id == AppData.wangJianguoPersonID && $0.isPerson && $0.hop == 0 }
      && m3PersonGraph.items.contains { $0.id == AppData.huashengPersonID && $0.isPerson }
      && m3PersonCaseIDs == m3ExpectedHuashengCaseIDs
      && m3PersonGraph.edges.contains {
          $0.sourceID == AppData.wangJianguoPersonID
              && $0.targetID == AppData.huashengPersonID
              && $0.label == PersonRelationType.legalRepresentative.outgoingLabel
      })
let m3PersonGraphWithoutArchive = RelationGraphEngine.extract(
    query: RelationQuery(
        focus: .person(AppData.wangJianguoPersonID),
        maxHops: nil,
        includeArchived: false
    ),
    data: m3PersonSeed,
    now: anchorNow
)
check("31.4b 人员视角关闭归档穿透时隐藏 2024 归档案并报告隐藏数量",
      !m3PersonGraphWithoutArchive.items.contains { $0.id == AppData.huashengArchive2024ProjectID }
      && m3PersonGraphWithoutArchive.hiddenArchivedCount > 0
      && m3PersonGraphWithoutArchive.items.contains { $0.id == AppData.huashengPersonID })

let m3FocusStore = AppStore(
    store: JSONFileStore(fileURL: tmp.appendingPathComponent("m3-person-focus.json")),
    initialDataOverride: m3PersonSeed
)
m3FocusStore.selectedNodeID = nil
m3FocusStore.focusPersonInRelationGraph(AppData.huashengPersonID)
check("31.4c focusPersonInRelationGraph 设置人员焦点并请求关系图谱视图",
      m3FocusStore.relationFocus == .person(AppData.huashengPersonID)
      && m3FocusStore.requestedView == .relation
      && m3FocusStore.selectedNodeID == nil)

let m3PartyLinkPersonID = UUID()
let m3PartyLinkRelatedPersonID = UUID()
let m3PartyProjectA = UUID()
let m3PartyProjectB = UUID()
let m3PartyProjectC = UUID()
let m3PartyLinkData = AppData(
    schemaVersion: AppData.currentSchemaVersion,
    projects: [
        Project(
            id: m3PartyProjectA,
            name: "共享案A",
            color: .blue,
            parties: [PartyReference(
                personId: m3PartyLinkPersonID,
                role: .plaintiff,
                side: .ours
            )]
        ),
        Project(
            id: m3PartyProjectB,
            name: "共享案B",
            color: .purple,
            parties: [PartyReference(
                personId: m3PartyLinkPersonID,
                role: .defendant,
                side: .opposing
            )]
        ),
        Project(
            id: m3PartyProjectC,
            name: "关联案C",
            color: .green,
            parties: [PartyReference(
                personId: m3PartyLinkRelatedPersonID,
                role: .plaintiff,
                side: .ours
            )]
        ),
    ],
    nodes: [],
    persons: [
        Person(id: m3PartyLinkPersonID, name: "共享当事人"),
        Person(id: m3PartyLinkRelatedPersonID, name: "关联当事人"),
    ],
    personRelations: [
        PersonRelation(
            fromId: m3PartyLinkPersonID,
            toId: m3PartyLinkRelatedPersonID,
            type: .legalRepresentative
        ),
    ]
)
let m3PartyLinkGraph = RelationGraphEngine.extract(
    query: RelationQuery(
        focus: .project(m3PartyProjectA),
        maxHops: nil,
        includeArchived: true,
        includePartyLinks: true
    ),
    data: m3PartyLinkData,
    now: anchorNow
)
let m3SharedPartyEdge = m3PartyLinkGraph.edges.first {
    ($0.sourceID == m3PartyProjectA && $0.targetID == m3PartyProjectB)
        || ($0.sourceID == m3PartyProjectB && $0.targetID == m3PartyProjectA)
}
let m3RelatedPartyEdge = m3PartyLinkGraph.edges.first {
    ($0.sourceID == m3PartyProjectA && $0.targetID == m3PartyProjectC)
        || ($0.sourceID == m3PartyProjectC && $0.targetID == m3PartyProjectA)
}
check("31.5a 案件视角合成共享当事人跨案边并标记冲突",
      m3PartyLinkGraph.items.contains { $0.id == m3PartyProjectB }
      && m3SharedPartyEdge?.label.contains("共享当事人") == true
      && m3SharedPartyEdge?.kind == .conflict
      && m3SharedPartyEdge?.isConflictHighlight == true
      && m3SharedPartyEdge?.isCrossProject == true)
check("31.5b 案件视角合成 1 跳人员关系跨案边",
      m3PartyLinkGraph.items.contains { $0.id == m3PartyProjectC }
      && m3RelatedPartyEdge?.label.contains("法定代表人关联") == true)
let m3PartyLinkGraphOff = RelationGraphEngine.extract(
    query: RelationQuery(
        focus: .project(m3PartyProjectA),
        maxHops: nil,
        includeArchived: true,
        includePartyLinks: false
    ),
    data: m3PartyLinkData,
    now: anchorNow
)
check("31.5c 关闭含当事人关联后不再合成共享当事人/人员关系跨案边",
      !m3PartyLinkGraphOff.items.contains { $0.id == m3PartyProjectB }
      && !m3PartyLinkGraphOff.items.contains { $0.id == m3PartyProjectC }
      && m3PartyLinkGraphOff.edges.isEmpty)

// 32. v0.3.4：甘特拖拽数学、列表原子批处理与分享链接智能解析
let s32Calendar = Calendar.current
let s32ProjectID = UUID()
let s32Start = makeDate(2026, 12, 15, hour: 9, minute: 30, calendar: s32Calendar)
let s32End = makeDate(2026, 12, 18, hour: 18, minute: 15, calendar: s32Calendar)
let s32Task = Node(
    title: "拖拽任务",
    projectID: s32ProjectID,
    kind: .task,
    status: .inProgress,
    start: s32Start,
    end: s32End
)
let s32Milestone = Node(
    title: "拖拽里程碑",
    projectID: s32ProjectID,
    kind: .milestone,
    status: .notStarted,
    start: s32Start,
    end: s32Start
)

let s32Move = NodeScheduleMath.shiftedDates(
    for: s32Task,
    mode: .move,
    deltaDays: 3,
    calendar: s32Calendar
)
let s32MoveStart = makeDate(2026, 12, 18, hour: 9, minute: 30, calendar: s32Calendar)
let s32MoveEnd = makeDate(2026, 12, 21, hour: 18, minute: 15, calendar: s32Calendar)
check("32.1a NodeScheduleMath .move +3 天保留时分平移起止",
      s32Move.start == s32MoveStart && s32Move.end == s32MoveEnd)

let s32MilestoneMove = NodeScheduleMath.shiftedDates(
    for: s32Milestone,
    mode: .move,
    deltaDays: 3,
    calendar: s32Calendar
)
let s32MilestoneExpected = makeDate(2026, 12, 18, hour: 9, minute: 30, calendar: s32Calendar)
check("32.1b 里程碑 .move 后 end == start",
      s32MilestoneMove.start == s32MilestoneExpected
      && s32MilestoneMove.end == s32MilestoneExpected)

let s32Resize = NodeScheduleMath.shiftedDates(
    for: s32Task,
    mode: .resizeEnd,
    deltaDays: 2,
    calendar: s32Calendar
)
let s32ResizeEnd = makeDate(2026, 12, 20, hour: 18, minute: 15, calendar: s32Calendar)
check("32.1c .resizeEnd +2 天只延长 end 且 start 不变",
      s32Resize.start == s32Start && s32Resize.end == s32ResizeEnd)

let s32Clamp = NodeScheduleMath.shiftedDates(
    for: s32Task,
    mode: .resizeEnd,
    deltaDays: -100,
    calendar: s32Calendar
)
check("32.1d .resizeEnd -100 天钳制为 end == start",
      s32Clamp.start == s32Start && s32Clamp.end == s32Start)

let s32MilestoneResize = NodeScheduleMath.shiftedDates(
    for: s32Milestone,
    mode: .resizeEnd,
    deltaDays: 2,
    calendar: s32Calendar
)
check("32.1e 里程碑 .resizeEnd 为 no-op",
      s32MilestoneResize.start == s32Start
      && s32MilestoneResize.end == s32Start)

check("32.1f dayDelta 正负与不足半日取整",
      NodeScheduleMath.dayDelta(translationX: 66, pxPerDay: 22) == 3
      && NodeScheduleMath.dayDelta(translationX: -44, pxPerDay: 22) == -2
      && NodeScheduleMath.dayDelta(translationX: -22.5, pxPerDay: 22) == -1
      && NodeScheduleMath.dayDelta(translationX: 9, pxPerDay: 22) == 0)

let s32RescheduleStore = AppStore(
    store: JSONFileStore(fileURL: tmp.appendingPathComponent("s32-reschedule.json")),
    useSeedOnly: true
)
let s32RescheduleID = AppData.SeedIDs.huashengEvidence
let s32Original = s32RescheduleStore.node(with: s32RescheduleID)!
let s32NewStart = s32Calendar.date(byAdding: .day, value: 3, to: s32Original.start)!
let s32NewEnd = s32Calendar.date(byAdding: .day, value: 3, to: s32Original.end)!
check("32.2a rescheduleNode 修改前无撤销帧", s32RescheduleStore.undoStack.isEmpty)
s32RescheduleStore.rescheduleNode(
    s32RescheduleID,
    start: s32NewStart,
    end: s32NewEnd
)
let s32Rescheduled = s32RescheduleStore.node(with: s32RescheduleID)!
check("32.2a rescheduleNode 单帧更新起止",
      s32Rescheduled.start == s32NewStart
      && s32Rescheduled.end == s32NewEnd
      && s32RescheduleStore.undoStack.count == 1)
s32RescheduleStore.rescheduleNode(
    s32RescheduleID,
    start: s32NewStart,
    end: s32NewEnd
)
check("32.2b 相同日期不新增撤销帧",
      s32RescheduleStore.undoStack.count == 1)
s32RescheduleStore.undo()
let s32RestoredReschedule = s32RescheduleStore.node(with: s32RescheduleID)!
check("32.2c undo 恢复原始起止并清空撤销栈",
      s32RestoredReschedule.start == s32Original.start
      && s32RestoredReschedule.end == s32Original.end
      && s32RescheduleStore.undoStack.isEmpty
      && s32RescheduleStore.canRedo)

let s32BatchProjectID = UUID()
let s32BatchAID = UUID()
let s32BatchBID = UUID()
let s32BatchCID = UUID()
let s32BatchTargetID = UUID()
let s32BatchStart = makeDate(2026, 12, 15, hour: 9, minute: 0, calendar: s32Calendar)
let s32BatchEnd = makeDate(2026, 12, 20, hour: 18, minute: 0, calendar: s32Calendar)
let s32BatchNodes = [
    Node(
        id: s32BatchAID,
        title: "批处理A",
        projectID: s32BatchProjectID,
        kind: .task,
        status: .inProgress,
        start: s32BatchStart,
        end: s32BatchEnd
    ),
    Node(
        id: s32BatchBID,
        title: "批处理B",
        projectID: s32BatchProjectID,
        kind: .task,
        status: .waiting,
        start: s32BatchStart,
        end: s32BatchEnd
    ),
    Node(
        id: s32BatchCID,
        title: "批处理C",
        projectID: s32BatchProjectID,
        kind: .task,
        status: .blocked,
        start: s32BatchStart,
        end: s32BatchEnd
    ),
    Node(
        id: s32BatchTargetID,
        title: "下游目标",
        projectID: s32BatchProjectID,
        kind: .task,
        status: .waiting,
        start: s32BatchStart,
        end: s32BatchEnd
    ),
]
let s32BatchLink = NodeLink(
    sourceNodeID: s32BatchAID,
    targetNodeID: s32BatchTargetID,
    kind: .dependency,
    note: "完成后续办",
    notifyOnSourceDone: true
)
let s32BatchData = AppData(
    projects: [Project(id: s32BatchProjectID, name: "批处理案", color: .blue)],
    nodes: s32BatchNodes,
    links: [s32BatchLink]
)
let s32BatchStore = AppStore(
    store: JSONFileStore(fileURL: tmp.appendingPathComponent("s32-batch-status.json")),
    useSeedOnly: true,
    initialDataOverride: s32BatchData
)
check("32.3a batchSetStatus 修改前无撤销帧", s32BatchStore.undoStack.isEmpty)
s32BatchStore.batchSetStatus(
    [s32BatchAID, s32BatchBID, s32BatchCID],
    status: .done
)
let s32DoneStatuses = [s32BatchAID, s32BatchBID, s32BatchCID].allSatisfy {
    s32BatchStore.node(with: $0)?.status == .done
}
let s32BatchAlert = s32BatchStore.data.triggeredAlerts.first {
    $0.linkID == s32BatchLink.id
}
check("32.3a 3 节点单帧完成并触发依赖告警",
      s32DoneStatuses
      && s32BatchAlert?.sourceNodeID == s32BatchAID
      && s32BatchAlert?.targetNodeID == s32BatchTargetID
      && !(s32BatchAlert?.isResolved ?? true)
      && s32BatchStore.undoStack.count == 1)
s32BatchStore.undo()
check("32.3b undo 恢复 3 节点原状态并清空告警",
      s32BatchStore.node(with: s32BatchAID)?.status == .inProgress
      && s32BatchStore.node(with: s32BatchBID)?.status == .waiting
      && s32BatchStore.node(with: s32BatchCID)?.status == .blocked
      && s32BatchStore.data.triggeredAlerts.isEmpty
      && s32BatchStore.undoStack.isEmpty)
s32BatchStore.batchSetStatus([s32BatchAID], status: .inProgress)
check("32.3c 全部已是目标状态时为 no-op",
      s32BatchStore.node(with: s32BatchAID)?.status == .inProgress
      && s32BatchStore.undoStack.isEmpty)

let s32ShiftProjectID = UUID()
let s32ShiftAID = UUID()
let s32ShiftBID = UUID()
let s32ShiftStartA = makeDate(2026, 12, 15, hour: 9, minute: 30, calendar: s32Calendar)
let s32ShiftEndA = makeDate(2026, 12, 18, hour: 18, minute: 15, calendar: s32Calendar)
let s32ShiftStartB = makeDate(2026, 12, 16, hour: 8, minute: 0, calendar: s32Calendar)
let s32ShiftEndB = makeDate(2026, 12, 19, hour: 17, minute: 0, calendar: s32Calendar)
let s32ShiftData = AppData(
    projects: [Project(id: s32ShiftProjectID, name: "顺延案", color: .teal)],
    nodes: [
        Node(
            id: s32ShiftAID,
            title: "顺延A",
            projectID: s32ShiftProjectID,
            kind: .task,
            status: .inProgress,
            start: s32ShiftStartA,
            end: s32ShiftEndA
        ),
        Node(
            id: s32ShiftBID,
            title: "顺延B",
            projectID: s32ShiftProjectID,
            kind: .task,
            status: .waiting,
            start: s32ShiftStartB,
            end: s32ShiftEndB
        ),
    ]
)
let s32ShiftStore = AppStore(
    store: JSONFileStore(fileURL: tmp.appendingPathComponent("s32-batch-shift.json")),
    useSeedOnly: true,
    initialDataOverride: s32ShiftData
)
check("32.4a batchShiftDates 修改前无撤销帧", s32ShiftStore.undoStack.isEmpty)
s32ShiftStore.batchShiftDates(
    [s32ShiftAID, s32ShiftBID],
    deltaDays: 5,
    calendar: s32Calendar
)
let s32ShiftedA = s32ShiftStore.node(with: s32ShiftAID)!
let s32ShiftedB = s32ShiftStore.node(with: s32ShiftBID)!
let s32ShiftedAStart = makeDate(2026, 12, 20, hour: 9, minute: 30, calendar: s32Calendar)
let s32ShiftedAEnd = makeDate(2026, 12, 23, hour: 18, minute: 15, calendar: s32Calendar)
let s32ShiftedBStart = makeDate(2026, 12, 21, hour: 8, minute: 0, calendar: s32Calendar)
let s32ShiftedBEnd = makeDate(2026, 12, 24, hour: 17, minute: 0, calendar: s32Calendar)
check("32.4a 2 节点单帧顺延 +5 天且保留时分",
      s32ShiftedA.start == s32ShiftedAStart
      && s32ShiftedA.end == s32ShiftedAEnd
      && s32ShiftedB.start == s32ShiftedBStart
      && s32ShiftedB.end == s32ShiftedBEnd
      && s32ShiftStore.undoStack.count == 1)
s32ShiftStore.undo()
check("32.4b undo 恢复两节点原始起止",
      s32ShiftStore.node(with: s32ShiftAID)?.start == s32ShiftStartA
      && s32ShiftStore.node(with: s32ShiftAID)?.end == s32ShiftEndA
      && s32ShiftStore.node(with: s32ShiftBID)?.start == s32ShiftStartB
      && s32ShiftStore.node(with: s32ShiftBID)?.end == s32ShiftEndB
      && s32ShiftStore.undoStack.isEmpty)
s32ShiftStore.batchShiftDates(
    [s32ShiftAID, s32ShiftBID],
    deltaDays: 0,
    calendar: s32Calendar
)
check("32.4c deltaDays == 0 为 no-op",
      s32ShiftStore.node(with: s32ShiftAID)?.start == s32ShiftStartA
      && s32ShiftStore.node(with: s32ShiftBID)?.start == s32ShiftStartB
      && s32ShiftStore.undoStack.isEmpty)

let s32DeleteProjectID = UUID()
let s32DeleteAID = UUID()
let s32DeleteBID = UUID()
let s32DeleteCID = UUID()
let s32DeleteDID = UUID()
let s32DeleteDate = makeDate(2026, 12, 15, hour: 10, minute: 0, calendar: s32Calendar)
let s32DeleteNodes = [
    Node(
        id: s32DeleteAID,
        title: "待删A",
        projectID: s32DeleteProjectID,
        kind: .task,
        status: .inProgress,
        start: s32DeleteDate,
        end: s32DeleteDate
    ),
    Node(
        id: s32DeleteBID,
        title: "待删B",
        projectID: s32DeleteProjectID,
        kind: .task,
        status: .waiting,
        start: s32DeleteDate,
        end: s32DeleteDate
    ),
    Node(
        id: s32DeleteCID,
        title: "存活子任务",
        projectID: s32DeleteProjectID,
        kind: .task,
        status: .notStarted,
        start: s32DeleteDate,
        end: s32DeleteDate,
        parentID: s32DeleteAID
    ),
    Node(
        id: s32DeleteDID,
        title: "存活节点D",
        projectID: s32DeleteProjectID,
        kind: .task,
        status: .notStarted,
        start: s32DeleteDate,
        end: s32DeleteDate
    ),
]
let s32DeleteLinkA = NodeLink(
    sourceNodeID: s32DeleteAID,
    targetNodeID: s32DeleteDID,
    kind: .dependency
)
let s32DeleteLinkB = NodeLink(
    sourceNodeID: s32DeleteBID,
    targetNodeID: s32DeleteCID,
    kind: .reference
)
let s32DeleteLinkSurvive = NodeLink(
    sourceNodeID: s32DeleteCID,
    targetNodeID: s32DeleteDID,
    kind: .reference
)
let s32DeleteAlert = TriggeredAlert(
    linkID: s32DeleteLinkA.id,
    sourceNodeID: s32DeleteAID,
    targetNodeID: s32DeleteDID,
    message: "待清理告警"
)
let s32DeleteData = AppData(
    projects: [Project(id: s32DeleteProjectID, name: "删除案", color: .orange)],
    nodes: s32DeleteNodes,
    links: [s32DeleteLinkA, s32DeleteLinkB, s32DeleteLinkSurvive],
    triggeredAlerts: [s32DeleteAlert]
)
let s32DeleteStore = AppStore(
    store: JSONFileStore(fileURL: tmp.appendingPathComponent("s32-batch-delete.json")),
    useSeedOnly: true,
    initialDataOverride: s32DeleteData
)
s32DeleteStore.selectedNodeID = s32DeleteAID
s32DeleteStore.batchDeleteNodes([s32DeleteAID, s32DeleteBID])
check("32.5a 单帧删除 2 节点并级联清理连线/告警/父引用",
      Set(s32DeleteStore.data.nodes.map(\.id)) == Set([s32DeleteCID, s32DeleteDID])
      && s32DeleteStore.node(with: s32DeleteCID)?.parentID == nil
      && s32DeleteStore.data.links.map(\.id) == [s32DeleteLinkSurvive.id]
      && s32DeleteStore.data.triggeredAlerts.isEmpty
      && s32DeleteStore.selectedNodeID == nil
      && s32DeleteStore.undoStack.count == 1)
s32DeleteStore.undo()
check("32.5b undo 恢复节点、连线与子任务父引用",
      s32DeleteStore.data.nodes.count == 4
      && s32DeleteStore.node(with: s32DeleteCID)?.parentID == s32DeleteAID
      && s32DeleteStore.data.links.count == 3
      && s32DeleteStore.data.triggeredAlerts.count == 1
      && s32DeleteStore.undoStack.isEmpty)

let s32WPS = DocumentLink.extractFromSharedText(
    "【金山文档 | WPS云文档】 证据目录清单 https://www.kdocs.cn/l/cpAbCdEf1234"
)
check("32.6a WPS 分享文本提取标题与干净链接",
      s32WPS?.title == "证据目录清单"
      && s32WPS?.urlString == "https://www.kdocs.cn/l/cpAbCdEf1234")
let s32Feishu = DocumentLink.extractFromSharedText(
    "「庭审提纲v2」https://acme.feishu.cn/docx/AbcDef123 邀请你一起协作"
)
check("32.6b 飞书分享文本剥离引号与邀请话术",
      s32Feishu?.title == "庭审提纲v2"
      && s32Feishu?.urlString == "https://acme.feishu.cn/docx/AbcDef123")
let s32Tencent = DocumentLink.extractFromSharedText(
    "点击链接查看文档：https://docs.qq.com/doc/D12345，密码：仅供测试"
)
check("32.6c 腾讯文档链接在中文逗号处截断",
      s32Tencent?.urlString == "https://docs.qq.com/doc/D12345"
      && s32Tencent?.title == nil)
let s32PlainURL = DocumentLink.extractFromSharedText(
    "https://www.kdocs.cn/l/plain123"
)
check("32.6d 纯链接无标题且链接原样保留",
      s32PlainURL?.title == nil
      && s32PlainURL?.urlString == "https://www.kdocs.cn/l/plain123")
check("32.6e 无链接文本与 ftp 链接均返回 nil",
      DocumentLink.extractFromSharedText("这里没有链接") == nil
      && DocumentLink.extractFromSharedText("ftp://example.com/a") == nil)


// 33. v0.4.0：案件台账 (.xlsx) 双向导入导出
let s33Calendar = Calendar.current

func s33Date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0, minute: Int = 0) -> Date {
    makeDate(year, month, day, hour: hour, minute: minute, calendar: s33Calendar)
}

func s33YMD(_ date: Date) -> String {
    let components = s33Calendar.dateComponents([.year, .month, .day], from: date)
    return String(
        format: "%04d-%02d-%02d",
        components.year ?? -1,
        components.month ?? -1,
        components.day ?? -1
    )
}

func s33ParseNode(_ line: String) -> ParsedLedgerNode? {
    CaseLedgerCodec.parseImportantNodes(
        raw: line,
        fallbackDate: anchorNow,
        isClosed: false,
        referenceDate: anchorNow,
        calendar: s33Calendar
    ).first
}

let s33SerialDate = XlsxReader.dateFromExcelSerial(45722)
let s33YMDDate = XlsxReader.parseDateYMD("2025-03-06")
check("33.1a Excel 序列 45722 ↔ 2025-03-06",
      s33SerialDate.map(s33YMD) == "2025-03-06"
      && s33YMDDate.map { XlsxReader.excelSerial(from: $0) } == 45722)

let s33WriterXLSX = XlsxWriter.makeMultiSheetXLSX(sheets: [
    XlsxSheetSpec(
        name: "诉讼登记",
        headers: ["名称", "数量", "日期"],
        rows: [[.text("A&B <C>\n第二行"), .integer(7), .dateSerial(45722)]],
        columnWidths: [24, 12, 14]
    ),
    XlsxSheetSpec(
        name: "破产案件登记",
        headers: ["名称", "数量", "日期"],
        rows: [],
        columnWidths: [24, 12, 14]
    ),
])
let s33WriterBook = try! XlsxReader.read(data: s33WriterXLSX)
let s33WriterEntries = (try? ZipArchiveReader.extractEntries(from: s33WriterXLSX)) ?? [:]
let s33SheetXML = s33WriterEntries["xl/worksheets/sheet1.xml"]
    .flatMap { String(data: $0, encoding: .utf8) } ?? ""
let s33SheetA = s33WriterBook.sheets.first
let s33HeaderRow = s33SheetA?.rows.first
let s33DataRow = s33SheetA?.rows.count == 2 ? s33SheetA?.rows[1] : nil
check("33.1b 多工作表写入/读取保留工作表顺序与名称",
      s33WriterBook.sheets.map(\.name) == ["诉讼登记", "破产案件登记"]
      && s33WriterBook.sheets[1].rows.count == 1)
check("33.1c 表头样式、文本/整数/日期样式与特殊字符往返",
      s33HeaderRow?.text("A") == "名称"
      && s33HeaderRow?.cells["A"]?.styleIndex == 1
      && s33DataRow?.text("A") == "A&B <C>\n第二行"
      && s33DataRow?.cells["A"]?.styleIndex == 0
      && s33DataRow?.text("B") == "7"
      && s33DataRow?.cells["B"]?.styleIndex == 3
      && s33DataRow?.text("C") == "45722"
      && s33DataRow?.cells["C"]?.styleIndex == 2)
check("33.1d 冻结首行、表头行高与自动筛选 XML 正确",
      s33SheetXML.contains("state=\"frozen\"")
      && s33SheetXML.contains("ht=\"28\"")
      && s33SheetXML.contains("<autoFilter ref=\"A1:C2\"/>"))

let s33WrapParties = CaseLedgerCodec.parseParties(
    raw: "刘志丹、金九华工程技术（苏州）有限公\n司（第三人）",
    defaultRole: .plaintiff,
    ourEntityKeyword: "苏州工业设备安装集团有限公司"
)
check("33.2a 折行公司名重连并识别第三人",
      s33WrapParties.count == 2
      && s33WrapParties[0].name == "刘志丹"
      && s33WrapParties[0].role == .plaintiff
      && s33WrapParties[0].kind == .natural
      && s33WrapParties[1].name == "金九华工程技术（苏州）有限公司"
      && s33WrapParties[1].role == .thirdParty
      && s33WrapParties[1].kind == .legalEntity)

let s33ParenParties = CaseLedgerCodec.parseParties(
    raw: "福斯流体控制（苏州）有限公司,江苏彭瑞生物医药科技有限公司",
    defaultRole: .defendant,
    ourEntityKeyword: "苏州工业设备安装集团有限公司"
)
check("33.2b 括号内公司名不被逗号错误拆分",
      s33ParenParties.count == 2
      && s33ParenParties[0].name == "福斯流体控制（苏州）有限公司"
      && s33ParenParties[1].name == "江苏彭瑞生物医药科技有限公司")

let s33ExplicitThird = CaseLedgerCodec.parseParties(
    raw: "第三人：苏州工业设备安装集团有限公司",
    defaultRole: .defendant,
    ourEntityKeyword: "苏州工业设备安装集团有限公司"
)
check("33.2c 第三人前缀 + 我方主体识别",
      s33ExplicitThird.count == 1
      && s33ExplicitThird[0].role == .thirdParty
      && s33ExplicitThird[0].side == .ours
      && s33ExplicitThird[0].kind == .legalEntity)

let s33Abbreviation = CaseLedgerCodec.parseParties(
    raw: "第三人苏安",
    defaultRole: .defendant,
    ourEntityKeyword: "苏州工业设备安装集团有限公司"
)
check("33.2d 缩写「苏安」识别为第三人证明我方主体",
      s33Abbreviation.count == 1
      && s33Abbreviation[0].name == "苏安"
      && s33Abbreviation[0].role == .thirdParty
      && s33Abbreviation[0].side == .ours)

let s33MultilineParties = CaseLedgerCodec.parseParties(
    raw: "苏州澄东房地产开发有限公司\n第三人：重庆新东原物业管理有限公司苏州分公司",
    defaultRole: .plaintiff,
    ourEntityKeyword: "苏州工业设备安装集团有限公司"
)
check("33.2e 多行原被告与第三人标记正确拆分为两人",
      s33MultilineParties.count == 2
      && s33MultilineParties[0].name == "苏州澄东房地产开发有限公司"
      && s33MultilineParties[1].name == "重庆新东原物业管理有限公司苏州分公司"
      && s33MultilineParties[1].role == .thirdParty)

let s33N1 = s33ParseNode("2026 年 01 月 27 日 14: 15 开庭")
check("33.3a 中文日期含空格与冒号时间",
      s33N1?.start == s33Date(2026, 1, 27, hour: 14, minute: 15)
      && s33N1?.end == s33N1?.start
      && s33N1?.includesTime == true
      && s33N1?.kind == .milestone
      && s33N1?.deadlineKind == .statutory
      && s33N1?.title == "开庭")

let s33N2 = s33ParseNode("2025年8月21日下午4点开庭")
let s33N3 = s33ParseNode("2025年6月13日下午15时开庭")
let s33N4 = s33ParseNode("2025年7月18下午15时00分开庭")
check("33.3b 下午 4 点 = 16:00，下午 15 时保持 15:00",
      s33N2?.start == s33Date(2025, 8, 21, hour: 16, minute: 0)
      && s33N3?.start == s33Date(2025, 6, 13, hour: 15, minute: 0))
check("33.3c 缺失「日」字符也能解析时间",
      s33N4?.start == s33Date(2025, 7, 18, hour: 15, minute: 0)
      && s33N4?.includesTime == true)

let s33N5 = s33ParseNode("20250627付50万")
let s33N6 = s33ParseNode("202507底付10万")
check("33.3d 紧凑 8 位日期与月末「底」日期",
      s33N5?.start == s33Date(2025, 6, 27)
      && s33N5?.includesTime == false
      && s33N5?.title == "付50万"
      && s33N6?.start == s33Date(2025, 7, 31)
      && s33N6?.title == "付10万")

let s33N7 = s33ParseNode("2025年6月26日下午13:30开庭（未开）")
let s33N8 = s33ParseNode("对方按调解书已付款")
check("33.3e 未开/取消识别为未触发，无日期付款事项识别为已完成",
      s33N7?.status == .skipped
      && s33N7?.includesTime == true
      && s33N8?.kind == .task
      && s33N8?.status == .done
      && s33N8?.includesTime == false)
check("33.3f 纯日期行生成「重要节点」里程碑",
      s33ParseNode("2025年3月11日")?.title == "重要节点"
      && s33ParseNode("2025年3月11日")?.kind == .milestone)

func s33LedgerRow(_ values: [Int: XlsxCellValue]) -> [XlsxCellValue] {
    (0..<CaseLedgerCodec.headers.count).map { values[$0] ?? .text("") }
}

let s33SyntheticBook = XlsxWriter.makeMultiSheetXLSX(sheets: [
    XlsxSheetSpec(
        name: CaseLedgerCodec.primarySheetName,
        headers: CaseLedgerCodec.headers,
        rows: [
            s33LedgerRow([
                0: .integer(1),
                1: .text("二分公司"),
                2: .text("包锋13915401119"),
                3: .dateSerial(45722),
                4: .text("202503001"),
                5: .text("苏州工业设备安装集团有限公司、苏州澄东房地产开发有限公司"),
                6: .text("江苏彭瑞生物医药科技有限公司\n第三人：重庆新东原物业管理有限公司苏州分公司"),
                7: .text("否"),
                9: .text("一审"),
                10: .text("2026年1月27日14:15开庭\n2025年6月26日下午13:30开庭（未开）"),
                11: .text("吴中法院"),
                12: .text("建设工程施工合同纠纷"),
                13: .text("项目：苏州某安装工程\n事由说明"),
                14: .text("(2025)苏0506民初123号"),
                15: .text("倪立15051438337"),
            ]),
            s33LedgerRow([
                0: .integer(2),
                3: .dateSerial(XlsxReader.excelSerial(from: s33Date(2025, 3, 10))),
                4: .text("202503002"),
                5: .text("苏州工业设备安装集团有限公司"),
                6: .text("福斯流体控制（苏州）有限公司"),
                7: .text("是"),
                8: .text("2025/10/31撤诉（后续可能还会起诉）"),
                9: .text("一审\n二审"),
                10: .text(""),
                11: .text("苏州工业园区人民法院"),
                12: .text("买卖合同纠纷"),
                13: .text("项目：福斯流体工程\n诉前调解结案"),
                14: .text(""),
                15: .text("张子利（实习）13915539519"),
            ]),
        ],
        columnWidths: CaseLedgerCodec.columnWidths
    ),
    XlsxSheetSpec(
        name: CaseLedgerCodec.bankruptcySheetName,
        headers: CaseLedgerCodec.headers,
        rows: [],
        columnWidths: CaseLedgerCodec.columnWidths
    ),
])
let s33SyntheticWorkbook = try! XlsxReader.read(data: s33SyntheticBook)
let s33SyntheticStore = AppStore(
    store: JSONFileStore(fileURL: tmp.appendingPathComponent("s33-ledger.json")),
    useSeedOnly: true,
    initialDataOverride: AppData.empty(template: .general)
)
var s33Options = CaseLedgerImportOptions()
s33Options.mode = .mergeByKey
s33Options.ourEntityKeyword = "苏州工业设备安装集团有限公司"
s33Options.createInitialNodeWhenEmpty = true
s33Options.referenceDate = anchorNow
let s33Plan = CaseLedgerCodec.planImport(
    workbook: s33SyntheticWorkbook,
    fileName: "s33-ledger.xlsx",
    existingData: s33SyntheticStore.data,
    options: s33Options
)
check("33.4a 合成工作簿识别我方主体、新建案件、节点与人员",
      s33Plan.detectedOurEntity == "苏州工业设备安装集团有限公司"
      && s33Plan.rows.count == 2
      && s33Plan.newProjectCount == 2
      && s33Plan.updatedProjectCount == 0
      && s33Plan.extractedNodeCount == 2
      && s33Plan.newPersonNames.count == 5)

let s33Result = s33SyntheticStore.applyCaseLedgerImport(s33Plan)
check("33.4b 单次原子导入创建 2 案 / 3 节点（含 1 个初始节点）/ 5 人并只产生 1 帧撤销",
      s33Result.createdProjects == 2
      && s33Result.updatedProjects == 0
      && s33Result.createdNodes == 3
      && s33Result.createdPersons == 5
      && s33SyntheticStore.data.projects.count == 2
      && s33SyntheticStore.data.nodes.count == 3
      && s33SyntheticStore.data.persons.count == 5
      && s33SyntheticStore.undoStack.count == 1
      && s33SyntheticStore.data.workspaceTemplate == .legal)

let s33ActiveProject = s33SyntheticStore.data.projects.first {
    $0.ledgerArchiveNumber == "202503001"
}
let s33ClosedProject = s33SyntheticStore.data.projects.first {
    $0.ledgerArchiveNumber == "202503002"
}
if let s33ActiveProject, let s33ClosedProject {
    let s33ActiveNodes = s33SyntheticStore.data.nodes.filter { $0.projectID == s33ActiveProject.id }
    let s33ClosedNodes = s33SyntheticStore.data.nodes.filter { $0.projectID == s33ClosedProject.id }
    check("33.4c 台账字段、当事人、归档状态与案号完整落库",
          s33ActiveProject.ledgerRegistrationDate == "2025-03-06"
          && s33ActiveProject.ledgerRegistrationUnit == "二分公司"
          && s33ActiveProject.ledgerArchiveNumber == "202503001"
          && s33ActiveProject.ledgerCaseStage == "一审"
          && s33ActiveProject.ledgerCauseOfAction == "建设工程施工合同纠纷"
          && s33ActiveProject.caseNumber == "(2025)苏0506民初123号"
          && s33ActiveProject.isArchived == false
          && s33ActiveProject.parties.count == 4
          && s33ClosedProject.isArchived == true
          && s33ClosedProject.ledgerClosedDate == "2025/10/31撤诉（后续可能还会起诉）")
    check("33.4d 重要节点提取 2 条，无 K 的结案案件生成 1 条合成初始节点且不导出",
          s33ActiveNodes.count == 2
          && s33ClosedNodes.count == 1
          && s33ClosedNodes[0].title == "一审"
          && s33ClosedNodes[0].scopeSummary == CaseLedgerCodec.syntheticNodeMarker
          && s33ClosedNodes[0].status == .done)

    let s33ActiveHasOurs = s33ActiveProject.parties.contains { reference in
        guard let person = s33SyntheticStore.data.persons.first(where: { $0.id == reference.personId }) else {
            return false
        }
        return person.name == "苏州工业设备安装集团有限公司"
            && reference.side == .ours
            && reference.role == .plaintiff
    }
    check("33.4e 当事人全部进入人员库且诉讼地位/归属正确",
          s33SyntheticStore.data.persons.contains { $0.name == "福斯流体控制（苏州）有限公司" }
          && s33ActiveHasOurs)
} else {
    check("33.4c 台账案件缺少", false)
    check("33.4d 台账节点缺少", false)
    check("33.4e 台账当事人缺少", false)
}

let s33ProjectCount = s33SyntheticStore.data.projects.count
let s33PersonCount = s33SyntheticStore.data.persons.count
let s33NodeCount = s33SyntheticStore.data.nodes.count
let s33Replan = CaseLedgerCodec.planImport(
    workbook: s33SyntheticWorkbook,
    fileName: "s33-ledger.xlsx",
    existingData: s33SyntheticStore.data,
    options: s33Options
)
check("33.4f 幂等重导入计划：0 新建案件/人员，全部合并更新",
      s33Replan.newProjectCount == 0
      && s33Replan.updatedProjectCount == 2
      && s33Replan.newPersonNames.isEmpty
      && s33Replan.extractedNodeCount == 2)
let s33ReimportResult = s33SyntheticStore.applyCaseLedgerImport(s33Replan)
check("33.4g 幂等重导入不新增项目/人员/节点且不叠加撤销帧",
      s33ReimportResult.createdProjects == 0
      && s33ReimportResult.createdPersons == 0
      && s33ReimportResult.createdNodes == 0
      && s33SyntheticStore.data.projects.count == s33ProjectCount
      && s33SyntheticStore.data.persons.count == s33PersonCount
      && s33SyntheticStore.data.nodes.count == s33NodeCount
      && s33SyntheticStore.undoStack.count == 1)

let s33Exported = CaseLedgerCodec.exportXLSX(data: s33SyntheticStore.data)
let s33ExportedBook = try! XlsxReader.read(data: s33Exported)
let s33ExportedPrimary = s33ExportedBook.sheets[0]
let s33ExportedBankruptcy = s33ExportedBook.sheets[1]
let s33ExportedHeadersExact = (0..<CaseLedgerCodec.headers.count).allSatisfy { index in
    s33ExportedPrimary.rows[0].text(XlsxReader.columnName(for: index + 1))
        == CaseLedgerCodec.headers[index]
}
check("33.4h 导出始终包含两张表、精确 16 列与匹配行数",
      s33ExportedBook.sheets.map(\.name) == ["诉讼登记", "破产案件登记"]
      && s33ExportedPrimary.rows.count == 3
      && s33ExportedBankruptcy.rows.count == 1
      && s33ExportedHeadersExact)

let s33ExportedActive = s33ExportedPrimary.rows.first {
    $0.text("E") == "202503001"
}
let s33ExportedClosed = s33ExportedPrimary.rows.first {
    $0.text("E") == "202503002"
}
check("33.4i 结案富文本、是否结案与重要节点重新格式化后往返",
      s33ExportedClosed?.text("I") == "2025/10/31撤诉（后续可能还会起诉）"
      && s33ExportedClosed?.text("H") == "是"
      && s33ExportedClosed?.text("J") == "一审\n二审"
      && s33ExportedClosed?.text("K") == ""
      && s33ExportedActive?.text("K").contains("2026年1月27日14:15开庭") == true
      && s33ExportedActive?.text("K").contains("2025年6月26日13:30开庭（未开）") == true)

let s33RoundtripPlan = CaseLedgerCodec.planImport(
    workbook: s33ExportedBook,
    fileName: "s33-export.xlsx",
    existingData: AppData.empty(template: .legal),
    options: s33Options
)
check("33.4j 导出文件可再次识别并解析为 2 案 / 2 节点",
      s33RoundtripPlan.rows.count == 2
      && s33RoundtripPlan.newProjectCount == 2
      && s33RoundtripPlan.extractedNodeCount == 2)

s33SyntheticStore.undo()
check("33.4k 首次导入后一次 undo 完整回到空工作区",
      s33SyntheticStore.data.projects.isEmpty
      && s33SyntheticStore.data.nodes.isEmpty
      && s33SyntheticStore.data.persons.isEmpty
      && s33SyntheticStore.undoStack.isEmpty
      && s33SyntheticStore.canRedo)

let s33RealPath = "/Users/char/Desktop/案件台账 (2)(1).xlsx"
if FileManager.default.fileExists(atPath: s33RealPath),
   let s33RealData = try? Data(contentsOf: URL(fileURLWithPath: s33RealPath)),
   let s33RealWorkbook = try? XlsxReader.read(data: s33RealData) {
    check("33.5a 真实 Deflate 工作簿读取两表且 111 行数据行",
          s33RealWorkbook.sheets.map(\.name) == ["诉讼登记", "破产案件登记"]
          && s33RealWorkbook.sheets[0].rows.count == 112
          && s33RealWorkbook.sheets[1].rows.isEmpty)

    let s33RealDetected = CaseLedgerCodec.detectDefaultOurEntity(in: s33RealWorkbook)
    check("33.5b 自动识别真实台账我方主体",
          s33RealDetected == "苏州工业设备安装集团有限公司")

    var s33RealOptions = CaseLedgerImportOptions()
    s33RealOptions.mode = .mergeByKey
    s33RealOptions.ourEntityKeyword = s33RealDetected ?? ""
    s33RealOptions.createInitialNodeWhenEmpty = true
    s33RealOptions.referenceDate = anchorNow
    let s33RealStore = AppStore(
        store: JSONFileStore(fileURL: tmp.appendingPathComponent("s33-real-ledger.json")),
        useSeedOnly: true,
        initialDataOverride: AppData.empty(template: .legal)
    )
    let s33RealPlan = CaseLedgerCodec.planImport(
        workbook: s33RealWorkbook,
        fileName: "案件台账 (2)(1).xlsx",
        existingData: s33RealStore.data,
        options: s33RealOptions
    )
    check("33.5c 真实台账规划 ≥105 案、≥90 节点、≥50 人",
          s33RealPlan.rows.count >= 105
          && s33RealPlan.extractedNodeCount >= 90
          && s33RealPlan.newPersonNames.count >= 50
          && s33RealPlan.archivedRowCount > 0)

    let s33RealResult = s33RealStore.applyCaseLedgerImport(s33RealPlan)
    check("33.5d 真实台账原子导入数量与计划一致",
          s33RealResult.createdProjects == s33RealPlan.rows.count
          && s33RealResult.createdPersons == s33RealPlan.newPersonNames.count
          && s33RealResult.createdNodes >= s33RealPlan.extractedNodeCount
          && s33RealStore.data.projects.count >= 105
          && s33RealStore.data.persons.count >= 50
          && s33RealStore.data.nodes.count >= 90
          && s33RealStore.undoStack.count == 1)

    let s33RealNormalizedPeople = Set(
        s33RealStore.data.persons.map {
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    )
    let s33RealArchives = s33RealStore.data.projects.compactMap(\.ledgerArchiveNumber)
    let s33RealNodeKeys = s33RealStore.data.nodes.map { node in
        let day = Int(s33Calendar.startOfDay(for: node.start).timeIntervalSince1970)
        let title = node.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(node.projectID)|\(title)|\(day)|\(node.includesTime)"
    }
    check("33.5e 真实台账人员/档案号/节点均无重复",
          s33RealNormalizedPeople.count == s33RealStore.data.persons.count
          && Set(s33RealArchives).count == s33RealArchives.count
          && Set(s33RealNodeKeys).count == s33RealNodeKeys.count)

    let s33RealProjectCount = s33RealStore.data.projects.count
    let s33RealPersonCount = s33RealStore.data.persons.count
    let s33RealNodeCount = s33RealStore.data.nodes.count
    let s33RealReplan = CaseLedgerCodec.planImport(
        workbook: s33RealWorkbook,
        fileName: "案件台账 (2)(1).xlsx",
        existingData: s33RealStore.data,
        options: s33RealOptions
    )
    let s33RealReimport = s33RealStore.applyCaseLedgerImport(s33RealReplan)
    check("33.5f 真实台账重导入 0 重复项目/人员/节点，撤销栈不增长",
          s33RealReplan.newProjectCount == 0
          && s33RealReimport.createdProjects == 0
          && s33RealReimport.createdPersons == 0
          && s33RealReimport.createdNodes == 0
          && s33RealStore.data.projects.count == s33RealProjectCount
          && s33RealStore.data.persons.count == s33RealPersonCount
          && s33RealStore.data.nodes.count == s33RealNodeCount
          && s33RealStore.undoStack.count == 1)

    let s33RealExported = CaseLedgerCodec.exportXLSX(data: s33RealStore.data)
    let s33RealExportedBook = try! XlsxReader.read(data: s33RealExported)
    let s33RealPrimary = s33RealExportedBook.sheets[0]
    let s33RealBankruptcy = s33RealExportedBook.sheets[1]
    let s33RealHeadersExact = (0..<CaseLedgerCodec.headers.count).allSatisfy { index in
        s33RealPrimary.rows[0].text(XlsxReader.columnName(for: index + 1))
            == CaseLedgerCodec.headers[index]
            && s33RealBankruptcy.rows[0].text(XlsxReader.columnName(for: index + 1))
            == CaseLedgerCodec.headers[index]
    }
    let s33RealExportedDataRows = (s33RealPrimary.rows.count - 1)
        + (s33RealBankruptcy.rows.count - 1)
    check("33.5g 真实台账导出保持双表、16 列与匹配行数",
          s33RealExportedBook.sheets.map(\.name) == ["诉讼登记", "破产案件登记"]
          && s33RealHeadersExact
          && s33RealExportedDataRows == s33RealStore.data.projects.count)
} else {
    print("SKIP  33.5 真实台账文件不存在或无法读取")
}

// 34. v0.4.1：台账检索、批内去重预览与 109 案规模体验
var s34SearchProject = Project(name: "台账检索案", color: .blue)
s34SearchProject.customFields = [
    Project.ledgerKeyArchiveNumber: "LEDGER-ARCH-991",
    Project.ledgerKeyRegistrationUnit: "二分公司",
    Project.ledgerKeyCauseOfAction: "建设工程施工合同纠纷",
    Project.ledgerKeyCaseStage: "一审",
]
let s34SearchData = AppData(projects: [s34SearchProject], nodes: [])

let s34ArchiveHits = RelationGraphEngine.search(
    query: "LEDGER-ARCH-991",
    data: s34SearchData,
    includeArchived: true
)
check("34.1a 档案号检索命中与副标题",
      s34ArchiveHits.first?.focus == .project(s34SearchProject.id)
      && s34ArchiveHits.first?.matchReason == "匹配档案号"
      && s34ArchiveHits.first?.subtitle.contains("档案号 LEDGER-ARCH-991") == true)

let s34UnitHits = RelationGraphEngine.search(
    query: "二分公司",
    data: s34SearchData,
    includeArchived: true
)
check("34.1b 登记单位检索命中",
      s34UnitHits.first?.focus == .project(s34SearchProject.id)
      && s34UnitHits.first?.matchReason == "匹配登记单位")

let s34CauseHits = RelationGraphEngine.search(
    query: "建设工程施工合同纠纷",
    data: s34SearchData,
    includeArchived: true
)
check("34.1c 案由检索命中",
      s34CauseHits.first?.focus == .project(s34SearchProject.id)
      && s34CauseHits.first?.matchReason == "匹配案由")

let s34StageHits = RelationGraphEngine.search(
    query: "一审",
    data: s34SearchData,
    includeArchived: true
)
check("34.1d 案件阶段检索命中",
      s34StageHits.first?.focus == .project(s34SearchProject.id)
      && s34StageHits.first?.matchReason == "匹配阶段")

let s34DuplicateBook = XlsxWriter.makeMultiSheetXLSX(sheets: [
    XlsxSheetSpec(
        name: CaseLedgerCodec.primarySheetName,
        headers: CaseLedgerCodec.headers,
        rows: [
            s33LedgerRow([
                0: .integer(1),
                1: .text("二分公司"),
                4: .text("DUP-2026-001"),
                5: .text("苏州工业设备安装集团有限公司"),
                6: .text("苏州第一建设有限公司"),
                12: .text("建设工程施工合同纠纷"),
            ]),
            s33LedgerRow([
                0: .integer(2),
                4: .text("DUP-2026-001"),
                5: .text("苏州工业设备安装集团有限公司"),
                6: .text("无锡第二建设有限公司"),
                12: .text("建设工程施工合同纠纷"),
            ]),
        ],
        columnWidths: CaseLedgerCodec.columnWidths
    ),
    XlsxSheetSpec(
        name: CaseLedgerCodec.bankruptcySheetName,
        headers: CaseLedgerCodec.headers,
        rows: [],
        columnWidths: CaseLedgerCodec.columnWidths
    ),
])
let s34DuplicateWorkbook = try! XlsxReader.read(data: s34DuplicateBook)
var s34DuplicateOptions = CaseLedgerImportOptions()
s34DuplicateOptions.mode = .mergeByKey
s34DuplicateOptions.ourEntityKeyword = "苏州工业设备安装集团有限公司"
s34DuplicateOptions.createInitialNodeWhenEmpty = false
s34DuplicateOptions.referenceDate = anchorNow
let s34DuplicatePlan = CaseLedgerCodec.planImport(
    workbook: s34DuplicateWorkbook,
    fileName: "s34-duplicate.xlsx",
    existingData: AppData.empty(template: .general),
    options: s34DuplicateOptions
)
check("34.2a 同批次重复档案号标记为合并且 KPI 计数准确",
      s34DuplicatePlan.rows.count == 2
      && s34DuplicatePlan.rows[0].mergesIntoEarlierBatchRow == false
      && s34DuplicatePlan.rows[1].mergesIntoEarlierBatchRow == true
      && s34DuplicatePlan.rows.allSatisfy { $0.matchedExistingProjectID == nil }
      && s34DuplicatePlan.newProjectCount == 1
      && s34DuplicatePlan.updatedProjectCount == 1)

let s34DuplicateStore = AppStore(
    store: JSONFileStore(fileURL: tmp.appendingPathComponent("s34-duplicate.json")),
    useSeedOnly: true,
    initialDataOverride: AppData.empty(template: .general)
)
let s34DuplicateResult = s34DuplicateStore.applyCaseLedgerImport(s34DuplicatePlan)
check("34.2b 应用结果与预览 1 新建 / 1 更新一致",
      s34DuplicateResult.createdProjects == 1
      && s34DuplicateResult.updatedProjects == 1
      && s34DuplicateStore.data.projects.count == 1)

var s34ActiveProject = Project(name: "在办台账案件", color: .blue, caseNumber: "ACT-001")
s34ActiveProject.customFields = [Project.ledgerKeyArchiveNumber: "ACT-ARCH-1"]
var s34ArchivedProject = Project(name: "归档台账案件", color: .purple, caseNumber: "ARC-001", isArchived: true)
s34ArchivedProject.customFields = [Project.ledgerKeyArchiveNumber: "ARC-ARCH-1"]
let s34ScopeStore = AppStore(
    store: JSONFileStore(fileURL: tmp.appendingPathComponent("s34-scope.json")),
    useSeedOnly: true,
    initialDataOverride: AppData(projects: [s34ActiveProject, s34ArchivedProject], nodes: [])
)

func s34DataRowCount(_ data: Data) -> Int {
    guard let workbook = try? XlsxReader.read(data: data) else { return -1 }
    return workbook.sheets.reduce(0) { total, sheet in
        total + max(0, sheet.rows.count - 1)
    }
}

let s34AllLedgerRows = s34DataRowCount(CaseLedgerCodec.exportXLSX(data: s34ScopeStore.data))
let s34ActiveLedgerRows = s34DataRowCount(
    CaseLedgerCodec.exportXLSX(data: s34ScopeStore.data, projects: s34ScopeStore.activeProjects)
)
check("34.3 全量导出含在办与归档，仅导出在办严格 1 行",
      s34ScopeStore.activeProjects.count == 1
      && s34AllLedgerRows == 2
      && s34ActiveLedgerRows == 1)

let s34RealPath = "/Users/char/Desktop/案件台账 (2)(1).xlsx"
if FileManager.default.fileExists(atPath: s34RealPath),
   let s34RealData = try? Data(contentsOf: URL(fileURLWithPath: s34RealPath)),
   let s34RealWorkbook = try? XlsxReader.read(data: s34RealData) {
    var s34RealOptions = CaseLedgerImportOptions()
    s34RealOptions.mode = .mergeByKey
    s34RealOptions.ourEntityKeyword = CaseLedgerCodec.detectDefaultOurEntity(in: s34RealWorkbook) ?? ""
    s34RealOptions.referenceDate = Date()
    let s34RealStore = AppStore(
        store: JSONFileStore(fileURL: tmp.appendingPathComponent("s34-real-ledger.json")),
        useSeedOnly: true,
        initialDataOverride: AppData.empty(template: .legal)
    )
    let s34RealPlan = CaseLedgerCodec.planImport(
        workbook: s34RealWorkbook,
        fileName: "案件台账 (2)(1).xlsx",
        existingData: s34RealStore.data,
        options: s34RealOptions
    )
    _ = s34RealStore.applyCaseLedgerImport(s34RealPlan)
    let s34RealOverdue = s34RealStore.overdueNodes(now: Date())
    check("34.4 真实 109 案导入后无历史节点误报逾期",
          s34RealStore.data.projects.count >= 105
          && s34RealOverdue.isEmpty)
} else {
    print("SKIP  34.4 真实台账文件不存在或无法读取")
}

// 35. v0.4.1 P0：Hub 团阻断、O(1) 边合并、子图预算与 109 案实账防卡死
let s35HubPersonID = UUID()
let s35BaoFengID = UUID()
let s35ConflictPersonID = UUID()
var s35Persons: [Person] = [
    Person(id: s35HubPersonID, name: "苏州工业设备安装集团有限公司", kind: .legalEntity),
    Person(id: s35BaoFengID, name: "包锋"),
    Person(id: s35ConflictPersonID, name: "冲突当事人"),
]
var s35Projects: [Project] = []
var s35ProjectIDs: [UUID] = []
for index in 0..<50 {
    let projectID = UUID()
    let fillerPersonID = UUID()
    s35ProjectIDs.append(projectID)
    s35Persons.append(Person(id: fillerPersonID, name: "对方\(index)"))
    var parties: [PartyReference] = [
        PartyReference(personId: s35HubPersonID, role: .plaintiff, side: .ours),
        PartyReference(personId: fillerPersonID, role: .defendant, side: .opposing),
    ]
    if index <= 2 {
        parties.append(PartyReference(personId: s35BaoFengID, role: .defendant, side: .opposing))
    }
    if index == 0 {
        parties.append(PartyReference(personId: s35ConflictPersonID, role: .thirdParty, side: .ours))
    }
    if index == 1 {
        parties.append(PartyReference(personId: s35ConflictPersonID, role: .defendant, side: .opposing))
    }
    s35Projects.append(Project(
        id: projectID,
        name: "Hub 压力案\(index)",
        color: .blue,
        parties: parties
    ))
}
let s35StressData = AppData(
    schemaVersion: AppData.currentSchemaVersion,
    projects: s35Projects,
    nodes: [],
    persons: s35Persons
)

let s35CaseStart = DispatchTime.now()
let s35CaseGraph = RelationGraphEngine.extract(
    query: RelationQuery(
        focus: .project(s35ProjectIDs[0]),
        includeArchived: true,
        includePartyLinks: true
    ),
    data: s35StressData,
    now: anchorNow
)
let s35CaseMS = Double(
    DispatchTime.now().uptimeNanoseconds - s35CaseStart.uptimeNanoseconds
) / 1_000_000
let s35HubEdgeCount = s35StressData.projects.reduce(0) { total, project in
    total + (project.parties.contains { $0.personId == s35HubPersonID } ? 1 : 0)
}
let s35ConflictEdge = s35CaseGraph.edges.contains { edge in
    let unorderedPair = Set([edge.sourceID, edge.targetID])
    return unorderedPair == Set([s35ProjectIDs[0], s35ProjectIDs[1]])
        && edge.kind == .conflict
        && edge.isConflictHighlight
}
let s35BaoFengEdge = s35CaseGraph.edges.contains {
    $0.label.contains("共享当事人：包锋")
}
check("35.1a 50 案同一 hub 我方主体不再生成 C(50,2)=1225 条团边",
      s35HubEdgeCount == 50
      && s35CaseGraph.edges.count <= 20
      && s35CaseGraph.edges.count < 1225
      && s35CaseMS < 150)
check("35.1b Hub 过滤后真实共享当事人（包锋）与真实利害冲突边仍保留",
      s35BaoFengEdge && s35ConflictEdge)

let s35PersonStart = DispatchTime.now()
let s35PersonGraph = RelationGraphEngine.extract(
    query: RelationQuery(
        focus: .person(s35HubPersonID),
        includeArchived: true
    ),
    data: s35StressData,
    now: anchorNow
)
let s35PersonMS = Double(
    DispatchTime.now().uptimeNanoseconds - s35PersonStart.uptimeNanoseconds
) / 1_000_000
check("35.1c 50 案 hub 人员视角快速截断到 60 项以内",
      s35PersonMS < 150
      && s35PersonGraph.items.count <= RelationGraphEngine.maxSubgraphItems
      && s35PersonGraph.items.contains { $0.id == s35HubPersonID }
      && s35PersonGraph.truncatedItemCount > 0)

let s35RealPath = "/Users/char/Desktop/案件台账 (2)(1).xlsx"
if FileManager.default.fileExists(atPath: s35RealPath),
   let s35RealData = try? Data(contentsOf: URL(fileURLWithPath: s35RealPath)),
   let s35RealWorkbook = try? XlsxReader.read(data: s35RealData) {
    var s35RealOptions = CaseLedgerImportOptions()
    s35RealOptions.mode = .mergeByKey
    s35RealOptions.ourEntityKeyword = CaseLedgerCodec.detectDefaultOurEntity(in: s35RealWorkbook) ?? ""
    s35RealOptions.referenceDate = Date()
    let s35RealStore = AppStore(
        store: JSONFileStore(fileURL: tmp.appendingPathComponent("s35-real-graph.json")),
        useSeedOnly: true,
        initialDataOverride: AppData.empty(template: .legal)
    )
    let s35RealPlan = CaseLedgerCodec.planImport(
        workbook: s35RealWorkbook,
        fileName: "案件台账 (2)(1).xlsx",
        existingData: s35RealStore.data,
        options: s35RealOptions
    )
    _ = s35RealStore.applyCaseLedgerImport(s35RealPlan)
    let s35RealData = s35RealStore.data
    let s35RealHub = s35RealData.persons.first {
        $0.name.contains("苏州工业设备安装集团有限公司")
    }
    let s35RealCounterparties = s35RealData.persons.filter {
        $0.name.contains("包锋") || $0.name.contains("刘志丹")
    }
    let s35RealCenter = s35RealData.projects.first { project in
        project.parties.contains { reference in
            s35RealCounterparties.contains { $0.id == reference.personId }
        }
    }

    if let s35RealCenter {
        let s35RealCaseStart = DispatchTime.now()
        let s35RealCaseGraph = RelationGraphEngine.extract(
            query: RelationQuery(
                focus: .project(s35RealCenter.id),
                includeArchived: true,
                includePartyLinks: true
            ),
            data: s35RealData,
            now: Date()
        )
        let s35RealCaseMS = Double(
            DispatchTime.now().uptimeNanoseconds - s35RealCaseStart.uptimeNanoseconds
        ) / 1_000_000
        let s35RealSharedEdge = s35RealCaseGraph.edges.contains {
            $0.label.contains("共享当事人：包锋")
                || $0.label.contains("共享当事人：刘志丹")
        }
        check("35.2a 真实 109 案案件视角 <200ms 且控制在 60 项 / 180 边内",
              s35RealCaseMS < 200
              && s35RealCaseGraph.items.count <= RelationGraphEngine.maxSubgraphItems
              && s35RealCaseGraph.edges.count <= RelationGraphEngine.maxSubgraphEdges)
        check("35.2b 真实 109 案截断后仍保留包锋/刘志丹共享当事人跨案边",
              s35RealSharedEdge)
    } else {
        check("35.2a 真实 109 案案件视角 <200ms 且控制在 60 项 / 180 边内", false)
        check("35.2b 真实 109 案截断后仍保留包锋/刘志丹共享当事人跨案边", false)
    }

    if let s35RealHub {
        let s35RealPersonStart = DispatchTime.now()
        let s35RealPersonGraph = RelationGraphEngine.extract(
            query: RelationQuery(
                focus: .person(s35RealHub.id),
                includeArchived: true
            ),
            data: s35RealData,
            now: Date()
        )
        let s35RealPersonMS = Double(
            DispatchTime.now().uptimeNanoseconds - s35RealPersonStart.uptimeNanoseconds
        ) / 1_000_000
        check("35.2c 真实 103 案 hub 原则上人员视角 <200ms、≤60 项且报告截断",
              s35RealPersonMS < 200
              && s35RealPersonGraph.items.count <= RelationGraphEngine.maxSubgraphItems
              && s35RealPersonGraph.truncatedItemCount > 0)
    } else {
        check("35.2c 真实 103 案 hub 原则上人员视角 <200ms、≤60 项且报告截断", false)
    }
} else {
    print("SKIP  35.2 真实台账文件不存在或无法读取")
}

// 36. v0.4.3 智能案名消歧、隐藏/结案过滤、示范清理与单位分组
func s36LedgerWorkbook(
    rows: [[XlsxCellValue]],
    hiddenRowNumbers: Set<Int> = []
) -> Data {
    XlsxWriter.makeMultiSheetXLSX(sheets: [
        XlsxSheetSpec(
            name: CaseLedgerCodec.primarySheetName,
            headers: CaseLedgerCodec.headers,
            rows: rows,
            columnWidths: CaseLedgerCodec.columnWidths,
            hiddenRowNumbers: hiddenRowNumbers
        ),
        XlsxSheetSpec(
            name: CaseLedgerCodec.bankruptcySheetName,
            headers: CaseLedgerCodec.headers,
            rows: [],
            columnWidths: CaseLedgerCodec.columnWidths
        ),
    ])
}

let s36HiddenBookData = s36LedgerWorkbook(
    rows: [
        s33LedgerRow([
            0: .integer(1),
            1: .text("二分公司"),
            4: .text("S36-VISIBLE"),
            5: .text("苏州工业设备安装集团有限公司"),
            6: .text("苏州速充新能源科技有限公司"),
            7: .text("否"),
            12: .text("建设工程施工合同纠纷"),
            13: .text("项目：上海康桥镇超级充电站电力工程"),
        ]),
        s33LedgerRow([
            0: .integer(2),
            1: .text("二分公司"),
            4: .text("S36-HIDDEN"),
            5: .text("苏州工业设备安装集团有限公司"),
            6: .text("合肥宣卓机电设备有限公司"),
            7: .text("是"),
            8: .text("2025/10/31撤诉"),
            12: .text("建设工程施工合同纠纷"),
        ]),
    ],
    hiddenRowNumbers: [3]
)
let s36HiddenBook = try! XlsxReader.read(data: s36HiddenBookData)
let s36SheetRows = Dictionary(
    uniqueKeysWithValues: s36HiddenBook.sheets[0].rows.map { ($0.rowNumber, $0) }
)
check("36.1a Excel hidden=\"1\" 行被解析为 isHidden",
      s36SheetRows[2]?.isHidden == false
      && s36SheetRows[3]?.isHidden == true)

var s36FilterOptions = CaseLedgerImportOptions()
s36FilterOptions.mode = .mergeByKey
s36FilterOptions.ourEntityKeyword = "苏州工业设备安装集团有限公司"
s36FilterOptions.createInitialNodeWhenEmpty = false
s36FilterOptions.referenceDate = anchorNow
let s36FilterEmptyData = AppData.empty(template: .legal)
let s36BasePlan = CaseLedgerCodec.planImport(
    workbook: s36HiddenBook,
    fileName: "s36-hidden.xlsx",
    existingData: s36FilterEmptyData,
    options: s36FilterOptions
)
var s36SkipHiddenOptions = s36FilterOptions
s36SkipHiddenOptions.skipHiddenRows = true
let s36SkipHiddenPlan = CaseLedgerCodec.planImport(
    workbook: s36HiddenBook,
    fileName: "s36-hidden.xlsx",
    existingData: s36FilterEmptyData,
    options: s36SkipHiddenOptions
)
var s36SkipClosedOptions = s36FilterOptions
s36SkipClosedOptions.skipClosedCases = true
let s36SkipClosedPlan = CaseLedgerCodec.planImport(
    workbook: s36HiddenBook,
    fileName: "s36-hidden.xlsx",
    existingData: s36FilterEmptyData,
    options: s36SkipClosedOptions
)
check("36.1b 隐藏行/结案行过滤与计数",
      s36BasePlan.rows.count == 2
      && s36BasePlan.totalHiddenRowsInWorkbook == 1
      && s36BasePlan.totalClosedRowsInWorkbook == 1
      && s36SkipHiddenPlan.rows.count == 1
      && s36SkipHiddenPlan.skippedHiddenCount == 1
      && s36SkipHiddenPlan.skippedClosedCount == 0
      && s36SkipClosedPlan.rows.count == 1
      && s36SkipClosedPlan.skippedClosedCount == 1
      && s36SkipClosedPlan.skippedHiddenCount == 0)

let s36ProjectBook = try! XlsxReader.read(data: s36LedgerWorkbook(rows: [
    s33LedgerRow([
        0: .integer(1),
        1: .text("二分公司"),
        4: .text("S36-P1"),
        5: .text("苏州工业设备安装集团有限公司"),
        6: .text("苏州速充新能源科技有限公司"),
        7: .text("否"),
        11: .text("上海市浦东新区人民法院"),
        12: .text("建设工程施工合同纠纷"),
        13: .text("项目：上海康桥镇超级充电站电力工程"),
    ]),
    s33LedgerRow([
        0: .integer(2),
        1: .text("二分公司"),
        4: .text("S36-P2"),
        5: .text("苏州工业设备安装集团有限公司"),
        6: .text("苏州速充新能源科技有限公司"),
        7: .text("否"),
        11: .text("上海市闵行区人民法院"),
        12: .text("建设工程施工合同纠纷"),
        13: .text("项目：摩尔广场充电站电力工程"),
    ]),
]))
let s36ProjectPlan = CaseLedgerCodec.planImport(
    workbook: s36ProjectBook,
    fileName: "s36-project.xlsx",
    existingData: s36FilterEmptyData,
    options: s36FilterOptions
)
let s36ProjectNames = Set(s36ProjectPlan.rows.map(\.caseName))
check("36.2a 项目：片段生成项目优先案名并消除克隆",
      s36ProjectNames.contains("苏州速充·上海康桥镇超级充电站")
      && s36ProjectNames.contains("苏州速充·摩尔广场充电站")
      && s36ProjectNames.count == 2)

let s36NoProjectBook = try! XlsxReader.read(data: s36LedgerWorkbook(rows: [
    s33LedgerRow([
        0: .integer(1),
        1: .text("二分公司"),
        5: .text("苏州工业设备安装集团有限公司"),
        6: .text("合肥宣卓机电设备有限公司"),
        7: .text("否"),
        12: .text("建设工程施工合同纠纷"),
    ]),
    s33LedgerRow([
        0: .integer(2),
        1: .text("二分公司"),
        5: .text("苏州工业设备安装集团有限公司"),
        6: .text("合肥宣卓机电设备有限公司"),
        7: .text("否"),
        12: .text("建设工程施工合同纠纷"),
    ]),
]))
let s36NoProjectPlan = CaseLedgerCodec.planImport(
    workbook: s36NoProjectBook,
    fileName: "s36-no-project.xlsx",
    existingData: s36FilterEmptyData,
    options: s36FilterOptions
)
let s36NoProjectNames = Set(s36NoProjectPlan.rows.map(\.caseName))
check("36.2b 无项目片段时同案名批次仍保证唯一",
      s36NoProjectPlan.rows.count == 2
      && s36NoProjectNames.count == 2
      && s36NoProjectNames.allSatisfy { $0.hasPrefix("合肥宣卓·建工施工纠纷") })

var s36CloneProjectA = Project(name: "苏州速充·建工施工纠纷", color: .blue)
s36CloneProjectA.customFields = [Project.ledgerKeyArchiveNumber: "SC-1"]
var s36CloneProjectB = Project(name: "苏州速充·建工施工纠纷", color: .purple)
s36CloneProjectB.customFields = [Project.ledgerKeyArchiveNumber: "SC-2"]
var s36CustomProject = Project(name: "我手动改的独特案名", color: .teal)
s36CustomProject.customFields = [Project.ledgerKeyArchiveNumber: "SC-3"]
let s36CloneStore = AppStore(
    store: JSONFileStore(fileURL: tmp.appendingPathComponent("s36-clone.json")),
    useSeedOnly: true,
    initialDataOverride: AppData(
        projects: [s36CloneProjectA, s36CloneProjectB, s36CustomProject],
        nodes: []
    )
)
let s36CloneBook = try! XlsxReader.read(data: s36LedgerWorkbook(rows: [
    s33LedgerRow([
        0: .integer(1),
        4: .text("SC-1"),
        5: .text("苏州工业设备安装集团有限公司"),
        6: .text("苏州速充新能源科技有限公司"),
        12: .text("建设工程施工合同纠纷"),
        13: .text("项目：上海康桥镇超级充电站电力工程"),
    ]),
    s33LedgerRow([
        0: .integer(2),
        4: .text("SC-2"),
        5: .text("苏州工业设备安装集团有限公司"),
        6: .text("苏州速充新能源科技有限公司"),
        12: .text("建设工程施工合同纠纷"),
        13: .text("项目：摩尔广场充电站电力工程"),
    ]),
    s33LedgerRow([
        0: .integer(3),
        4: .text("SC-3"),
        5: .text("苏州工业设备安装集团有限公司"),
        6: .text("苏州速充新能源科技有限公司"),
        12: .text("建设工程施工合同纠纷"),
        13: .text("项目：无锡某充电站工程"),
    ]),
]))
let s36ClonePlan = CaseLedgerCodec.planImport(
    workbook: s36CloneBook,
    fileName: "s36-clone.xlsx",
    existingData: s36CloneStore.data,
    options: s36FilterOptions
)
_ = s36CloneStore.applyCaseLedgerImport(s36ClonePlan)
let s36UpgradedA = s36CloneStore.data.projects.first {
    $0.ledgerArchiveNumber == "SC-1"
}
let s36UpgradedB = s36CloneStore.data.projects.first {
    $0.ledgerArchiveNumber == "SC-2"
}
let s36CustomAfter = s36CloneStore.data.projects.first {
    $0.ledgerArchiveNumber == "SC-3"
}
let s36CloneNames = s36CloneStore.data.projects.map(\.name)
check("36.2c 重导入自动升级重复克隆名并保留自定义唯一名",
      s36UpgradedA?.name.contains("上海康桥镇") == true
      && s36UpgradedB?.name.contains("摩尔广场") == true
      && s36CustomAfter?.name == "我手动改的独特案名"
      && Set(s36CloneNames).count == s36CloneNames.count
      && s36CloneStore.undoStack.count == 1)

let s36DemoStore = AppStore(
    store: JSONFileStore(fileURL: tmp.appendingPathComponent("s36-demo.json")),
    useSeedOnly: true,
    initialDataOverride: AppData.seed()
)
var s36DemoOptions = s36FilterOptions
s36DemoOptions.replaceDemoData = true
let s36DemoBook = try! XlsxReader.read(data: s36LedgerWorkbook(rows: [
    s33LedgerRow([
        0: .integer(1),
        1: .text("二分公司"),
        4: .text("S36-DEMO"),
        5: .text("苏州工业设备安装集团有限公司"),
        6: .text("苏州速充新能源科技有限公司"),
        7: .text("否"),
        12: .text("建设工程施工合同纠纷"),
        13: .text("项目：上海康桥镇超级充电站电力工程"),
    ]),
]))
let s36DemoPlan = CaseLedgerCodec.planImport(
    workbook: s36DemoBook,
    fileName: "s36-demo.xlsx",
    existingData: s36DemoStore.data,
    options: s36DemoOptions
)
let s36DemoResult = s36DemoStore.applyCaseLedgerImport(s36DemoPlan)
let s36DemoSeedNames = Set(AppData.seed().projects.map(\.name))
check("36.3a 清除内置示范案并单帧撤销",
      s36DemoResult.createdProjects == 1
      && s36DemoStore.data.projects.count == 1
      && s36DemoStore.data.projects.first?.ledgerArchiveNumber == "S36-DEMO"
      && s36DemoStore.data.projects.allSatisfy { !s36DemoSeedNames.contains($0.name) }
      && s36DemoStore.data.persons.allSatisfy { $0.name != "华盛建工集团" }
      && s36DemoStore.undoStack.count == 1)
s36DemoStore.undo()
check("36.3b 单次 undo 同时恢复示范案并移除导入案",
      s36DemoStore.data.projects.count == AppData.seed().projects.count
      && s36DemoStore.data.projects.contains { $0.name == "华盛建设工程施工合同纠纷" }
      && !s36DemoStore.data.projects.contains { $0.ledgerArchiveNumber == "S36-DEMO" }
      && s36DemoStore.data.persons.contains { $0.name == "华盛建工集团" }
      && s36DemoStore.undoStack.isEmpty
      && s36DemoStore.canRedo)

let s36RealPath = "/Users/char/Desktop/案件台账 (2)(1).xlsx"
if FileManager.default.fileExists(atPath: s36RealPath),
   let s36RealData = try? Data(contentsOf: URL(fileURLWithPath: s36RealPath)),
   let s36RealWorkbook = try? XlsxReader.read(data: s36RealData) {
    var s36RealOptions = CaseLedgerImportOptions()
    s36RealOptions.mode = .mergeByKey
    s36RealOptions.ourEntityKeyword = CaseLedgerCodec.detectDefaultOurEntity(in: s36RealWorkbook) ?? ""
    s36RealOptions.createInitialNodeWhenEmpty = false
    s36RealOptions.referenceDate = anchorNow
    let s36RealPlan = CaseLedgerCodec.planImport(
        workbook: s36RealWorkbook,
        fileName: "案件台账 (2)(1).xlsx",
        existingData: AppData.empty(template: .legal),
        options: s36RealOptions
    )
    let s36RealNames = Set(s36RealPlan.rows.map(\.caseName))
    check("36.4a 真实 109 案：41 隐藏 / 42 结案 / 全部案名唯一",
          s36RealPlan.rows.count == 109
          && s36RealPlan.totalHiddenRowsInWorkbook == 41
          && s36RealPlan.totalClosedRowsInWorkbook == 42
          && s36RealNames.count == s36RealPlan.rows.count)

    var s36RealHiddenOptions = s36RealOptions
    s36RealHiddenOptions.skipHiddenRows = true
    let s36RealHiddenPlan = CaseLedgerCodec.planImport(
        workbook: s36RealWorkbook,
        fileName: "案件台账 (2)(1).xlsx",
        existingData: AppData.empty(template: .legal),
        options: s36RealHiddenOptions
    )
    check("36.4b 真实台账跳过 41 隐藏行后为 68 案",
          s36RealHiddenPlan.rows.count == 68
          && s36RealHiddenPlan.skippedHiddenCount == 41)

    var s36RealClosedOptions = s36RealOptions
    s36RealClosedOptions.skipClosedCases = true
    let s36RealClosedPlan = CaseLedgerCodec.planImport(
        workbook: s36RealWorkbook,
        fileName: "案件台账 (2)(1).xlsx",
        existingData: AppData.empty(template: .legal),
        options: s36RealClosedOptions
    )
    check("36.4c 真实台账跳过 42 结案行后为 67 案",
          s36RealClosedPlan.rows.count == 67
          && s36RealClosedPlan.skippedClosedCount == 42)
} else {
    print("SKIP  36.4 真实台账文件不存在或无法读取")
}

// 37. v0.4.4 侧栏多维筛选联动右侧全部视图...
let s37ProjectAID = UUID()
let s37ProjectBID = UUID()
let s37ProjectCID = UUID()
let s37ProjectDID = UUID()
let s37ProjectEID = UUID()

func s37Project(
    id: UUID,
    name: String,
    unit: String?,
    stage: String?,
    archive: String
) -> Project {
    var project = Project(id: id, name: name, color: .blue)
    project.customFields = [
        Project.ledgerKeyArchiveNumber: archive,
        Project.ledgerKeyCaseStage: stage ?? "",
        Project.ledgerKeyRegistrationUnit: unit ?? "",
    ]
    project.ledgerArchiveNumber = archive
    project.ledgerCaseStage = stage
    project.ledgerRegistrationUnit = unit
    return project
}

func s37Node(id: UUID, title: String, projectID: UUID, status: NodeStatus) -> Node {
    Node(
        id: id,
        title: title,
        projectID: projectID,
        kind: .task,
        status: status,
        start: anchorNow,
        end: anchorNow
    )
}

let s37NodeAID = UUID()
let s37NodeBID = UUID()
let s37NodeCID = UUID()
let s37NodeDID = UUID()
let s37Data = AppData(
    projects: [
        s37Project(
            id: s37ProjectAID,
            name: "A-001 买卖合同案",
            unit: "二分公司",
            stage: "一审",
            archive: "A-001"
        ),
        s37Project(
            id: s37ProjectBID,
            name: "B-002 执行案",
            unit: "二分公司",
            stage: "强制执行",
            archive: "B-002"
        ),
        s37Project(
            id: s37ProjectCID,
            name: "C-003 一审转执行",
            unit: "一分公司",
            stage: "一审\n执行",
            archive: "C-003"
        ),
        s37Project(
            id: s37ProjectDID,
            name: "D-004 未填单位",
            unit: nil,
            stage: "一审",
            archive: "D-004"
        ),
        s37Project(
            id: s37ProjectEID,
            name: "E-005 仲裁案",
            unit: "二分公司",
            stage: "仲裁",
            archive: "E-005"
        ),
    ],
    nodes: [
        s37Node(id: s37NodeAID, title: "A 已完成", projectID: s37ProjectAID, status: .done),
        s37Node(id: s37NodeBID, title: "B 进行中", projectID: s37ProjectBID, status: .inProgress),
        s37Node(id: s37NodeCID, title: "C 未开始", projectID: s37ProjectCID, status: .notStarted),
        s37Node(id: s37NodeDID, title: "D 已完成", projectID: s37ProjectDID, status: .done),
    ]
)

let s37Store = AppStore(
    store: JSONFileStore(fileURL: tmp.appendingPathComponent("s37-filter.json")),
    useSeedOnly: true,
    initialDataOverride: s37Data
)

s37Store.caseFilter.unit = "二分公司"
let s37UnitProjects = s37Store.scopedProjects
let s37UnitNodes = s37Store.scopedNodes
let s37UnitNetwork = s37Store.networkScope()
check("37.1a 登记单位筛选同步侧栏、节点与网络图作用域",
      Set(s37UnitProjects.map(\.id)) == Set([s37ProjectAID, s37ProjectBID, s37ProjectEID])
      && Set(s37UnitNodes.map(\.projectID)) == Set([s37ProjectAID, s37ProjectBID])
      && Set(s37UnitNetwork.projects.map(\.id)) == Set(s37UnitProjects.map(\.id))
      && Set(s37UnitNetwork.nodes.map(\.id)) == Set(s37UnitNodes.map(\.id)))

s37Store.caseFilter.unit = SidebarCaseFilter.unassignedUnitKey
check("37.1a2 未填单位筛选仅命中无登记单位案件",
      Set(s37Store.scopedProjects.map(\.id)) == Set([s37ProjectDID])
      && Set(s37Store.scopedNodes.map(\.projectID)) == Set([s37ProjectDID]))

s37Store.resetCaseFilter()
s37Store.caseFilter.stage = "执行"
check("37.1b 阶段关键词命中强制执行与一审转执行并排除纯一审",
      Set(s37Store.scopedProjects.map(\.id)) == Set([s37ProjectBID, s37ProjectCID])
      && !s37Store.scopedProjects.contains { $0.id == s37ProjectAID }
      && !s37Store.scopedProjects.contains { $0.id == s37ProjectDID })

s37Store.resetCaseFilter()
s37Store.caseFilter.onlyWithActionableNodes = true
check("37.1c 仅待办只保留含未终态节点的案件",
      Set(s37Store.scopedProjects.map(\.id)) == Set([s37ProjectBID, s37ProjectCID])
      && s37Store.scopedNodes.allSatisfy { !$0.status.isTerminal }
      && !s37Store.scopedProjects.contains { $0.id == s37ProjectEID })

s37Store.resetCaseFilter()
s37Store.caseFilter.unit = "二分公司"
s37Store.caseFilter.stage = "一审"
s37Store.caseFilter.searchText = "  二分公司  "
check("37.1d 单位 + 阶段 + 关键词组合严格交集",
      Set(s37Store.scopedProjects.map(\.id)) == Set([s37ProjectAID])
      && s37Store.activeScopeSummary == "二分公司 · 一审 · 「二分公司」")

s37Store.resetCaseFilter()
check("37.1d2 resetCaseFilter 恢复全部在办案件",
      !s37Store.caseFilter.isActive
      && s37Store.scopedProjects.count == s37Data.projects.count
      && s37Store.scopedNodes.count == s37Data.nodes.count)

s37Store.caseFilter.unit = "一分公司"
s37Store.focusedProjectID = s37ProjectBID
let s37FocusedNetwork = s37Store.networkScope()
check("37.2a 单案聚焦优先于侧栏筛选",
      s37Store.scopedProjects.map(\.id) == [s37ProjectBID]
      && Set(s37Store.scopedNodes.map(\.projectID)) == [s37ProjectBID]
      && Set(s37FocusedNetwork.projects.map(\.id)) == [s37ProjectBID]
      && Set(s37FocusedNetwork.nodes.map(\.projectID)) == [s37ProjectBID])

let s37ResetStore = AppStore(
    store: JSONFileStore(fileURL: tmp.appendingPathComponent("s37-reset.json")),
    useSeedOnly: true,
    initialDataOverride: s37Data
)
s37ResetStore.caseFilter.unit = "二分公司"
s37ResetStore.caseFilter.stage = "执行"
s37ResetStore.resetToEmptyWorkspace()
check("37.3a resetToEmptyWorkspace 清空侧栏筛选",
      !s37ResetStore.caseFilter.isActive
      && s37ResetStore.data.projects.isEmpty)
s37ResetStore.caseFilter.searchText = "不会遗留"
s37ResetStore.loadDemoDataForCurrentTemplate()
check("37.3a2 loadDemoDataForCurrentTemplate 清空侧栏筛选",
      !s37ResetStore.caseFilter.isActive
      && !s37ResetStore.data.projects.isEmpty)

let s37RealPath = "/Users/char/Desktop/案件台账 (2)(1).xlsx"
if FileManager.default.fileExists(atPath: s37RealPath),
   let s37RealData = try? Data(contentsOf: URL(fileURLWithPath: s37RealPath)),
   let s37RealWorkbook = try? XlsxReader.read(data: s37RealData) {
    let s37RealStore = AppStore(
        store: JSONFileStore(fileURL: tmp.appendingPathComponent("s37-real-ledger.json")),
        useSeedOnly: true,
        initialDataOverride: AppData.empty(template: .legal)
    )
    var s37RealOptions = CaseLedgerImportOptions()
    s37RealOptions.mode = .mergeByKey
    s37RealOptions.ourEntityKeyword =
        CaseLedgerCodec.detectDefaultOurEntity(in: s37RealWorkbook) ?? ""
    s37RealOptions.createInitialNodeWhenEmpty = false
    s37RealOptions.referenceDate = anchorNow
    let s37RealPlan = CaseLedgerCodec.planImport(
        workbook: s37RealWorkbook,
        fileName: "案件台账 (2)(1).xlsx",
        existingData: s37RealStore.data,
        options: s37RealOptions
    )
    _ = s37RealStore.applyCaseLedgerImport(s37RealPlan)

    let s37ActiveCount = s37RealStore.activeProjects.count
    s37RealStore.caseFilter.unit = "二分公司"
    let s37RealScoped = s37RealStore.scopedProjects
    let s37RealNetwork = s37RealStore.networkScope()
    let s37RealStages = s37RealStore.availableCaseStages()
    check("37.4a 真实 109 案：二分公司单位筛选同步右侧且阶段菜单可用",
          s37ActiveCount > 0
          && s37RealScoped.count > 0
          && s37RealScoped.count < s37ActiveCount
          && s37RealScoped.allSatisfy { $0.ledgerRegistrationUnit == "二分公司" }
          && s37RealNetwork.projects.allSatisfy { $0.ledgerRegistrationUnit == "二分公司" }
          && s37RealNetwork.nodes.allSatisfy { node in
              s37RealScoped.contains { $0.id == node.projectID }
          }
          && s37RealStages.contains { $0.stage == "一审" }
          && s37RealStages.contains { $0.stage == "执行" })
} else {
    print("SKIP  37.4 真实台账文件不存在或无法读取")
}

s37Store.caseFilter = SidebarCaseFilter()
s37Store.focusedProjectID = nil
s37Store.caseFilter.selectedProjectIDs = Set([s37ProjectAID, s37ProjectCID])
check("37.5a 多选集合驱动右侧作用域，左侧候选列表保持完整",
      Set(s37Store.scopedProjects.map(\.id)) == Set([s37ProjectAID, s37ProjectCID])
      && Set(s37Store.scopedNodes.map(\.projectID)) == Set([s37ProjectAID, s37ProjectCID])
      && Set(s37Store.networkScope().projects.map(\.id)) == Set([s37ProjectAID, s37ProjectCID])
      && s37Store.projectMatchesCaseFilter(
          s37Store.data.projects.first { $0.id == s37ProjectBID }!,
          applyingSelection: false
      )
      && s37Store.projectMatchesCaseFilter(
          s37Store.data.projects.first { $0.id == s37ProjectDID }!,
          applyingSelection: false
      ))

s37Store.caseFilter.stage = "执行"
check("37.5b 多选与阶段筛选取交集",
      Set(s37Store.scopedProjects.map(\.id)) == Set([s37ProjectCID])
      && s37Store.caseFilter.summaryText == "已选 2 案 · 执行")

s37Store.caseFilter.selectedProjectIDs = Set([])
s37Store.caseFilter.stage = nil
s37Store.caseFilter.unit = "二分公司"
s37Store.caseFilter.selectedProjectIDs = Set([
    s37ProjectAID, s37ProjectBID, s37ProjectEID,
])
s37Store.clearCaseSelection()
check("37.5c 取消多选保留关键词/单位/阶段筛选",
      s37Store.caseFilter.selectedProjectIDs.isEmpty
      && s37Store.caseFilter.unit == "二分公司"
      && Set(s37Store.scopedProjects.map(\.id))
          == Set([s37ProjectAID, s37ProjectBID, s37ProjectEID]))

s37Store.caseFilter = SidebarCaseFilter()
s37Store.focusedProjectID = s37ProjectAID
s37Store.toggleCaseSelection(s37ProjectBID)
check("37.5d 从单案聚焦开始多选时自动纳入首个案件",
      s37Store.focusedProjectID == nil
      && s37Store.caseFilter.selectedProjectIDs == Set([s37ProjectAID, s37ProjectBID])
      && Set(s37Store.scopedProjects.map(\.id))
          == Set([s37ProjectAID, s37ProjectBID]))
s37Store.toggleCaseSelection(s37ProjectBID)
check("37.5d2 再点一次移除第二个案件并保留首个案件",
      s37Store.caseFilter.selectedProjectIDs == Set([s37ProjectAID])
      && Set(s37Store.scopedProjects.map(\.id)) == Set([s37ProjectAID]))
s37Store.toggleCaseSelection(s37ProjectAID)
check("37.5d3 取消最后一个多选恢复全部在办案件",
      s37Store.caseFilter.selectedProjectIDs.isEmpty
      && !s37Store.caseFilter.isActive
      && s37Store.scopedProjects.count == s37Data.projects.count)

s37Store.focusedProjectID = s37ProjectCID
s37Store.seedFocusedCaseIntoSelection()
check("37.5d4 点击多选按钮先纳入当前聚焦案件",
      s37Store.focusedProjectID == nil
      && s37Store.caseFilter.selectedProjectIDs == Set([s37ProjectCID])
      && Set(s37Store.scopedProjects.map(\.id)) == Set([s37ProjectCID]))
s37Store.clearCaseSelection()

s37Store.caseFilter.selectedProjectIDs = Set([s37ProjectAID, s37ProjectBID])
s37Store.focusSingleCase(s37ProjectCID)
check("37.6a 普通单击单案会清空其他多选并只聚焦该案",
      s37Store.focusedProjectID == s37ProjectCID
      && s37Store.caseFilter.selectedProjectIDs.isEmpty
      && s37Store.scopedProjects.map(\.id) == [s37ProjectCID])

s37Store.caseFilter.unit = "二分公司"
s37Store.caseFilter.selectedProjectIDs = Set([s37ProjectAID, s37ProjectBID])
s37Store.focusedProjectID = s37ProjectCID
s37Store.clearCaseFocus()
check("37.6b 离开案件作用域清空单案与多选，但保留单位筛选",
      s37Store.focusedProjectID == nil
      && s37Store.caseFilter.selectedProjectIDs.isEmpty
      && s37Store.caseFilter.unit == "二分公司"
      && Set(s37Store.scopedProjects.map(\.id))
          == Set([s37ProjectAID, s37ProjectBID, s37ProjectEID]))

s37Store.caseFilter = SidebarCaseFilter(
    selectedProjectIDs: Set([s37ProjectAID, s37ProjectCID])
)
let s37SavedGroup = s37Store.saveCaseSelectionGroup(name: "  重点两案  ")
check("37.7a 多选批次可命名保存为案件集",
      s37SavedGroup?.name == "重点两案"
      && s37SavedGroup?.projectIDs == [s37ProjectAID, s37ProjectCID]
      && s37Store.data.savedCaseGroups.count == 1
      && s37Store.data.schemaVersion == 3)

if let s37SavedGroup {
    let s37Encoded = try! JSONEncoder().encode(s37Store.data)
    let s37Decoded = try! JSONDecoder().decode(AppData.self, from: s37Encoded)
    check("37.7b 案件集随 AppData 持久化往返",
          s37Decoded.savedCaseGroups.count == 1
          && s37Decoded.savedCaseGroups[0].id == s37SavedGroup.id
          && s37Decoded.savedCaseGroups[0].name == "重点两案"
          && s37Decoded.savedCaseGroups[0].projectIDs
              == [s37ProjectAID, s37ProjectCID])

    s37Store.resetCaseFilter()
    s37Store.focusedProjectID = s37ProjectDID
    s37Store.applyCaseGroup(s37SavedGroup.id)
    check("37.7c 应用案件集进入文件夹式导航，不留下筛选或多选状态",
          s37Store.focusedProjectID == nil
          && s37Store.focusedCaseGroupID == s37SavedGroup.id
          && s37Store.caseFilter.selectedProjectIDs.isEmpty
          && !s37Store.caseFilter.isActive
          && Set(s37Store.scopedProjects.map(\.id))
              == Set([s37ProjectAID, s37ProjectCID])
          && Set(s37Store.networkScope().projects.map(\.id))
              == Set([s37ProjectAID, s37ProjectCID])
          && s37Store.activeScopeSummary == "案件集：重点两案")

    s37Store.toggleCaseSelection(s37ProjectBID)
    check("37.7d 案件集内开始多选会退出文件夹导航",
          s37Store.focusedCaseGroupID == nil
          && s37Store.caseFilter.selectedProjectIDs == Set([s37ProjectBID])
          && Set(s37Store.scopedProjects.map(\.id)) == Set([s37ProjectBID]))

    s37Store.resetCaseFilter()
    s37Store.applyCaseGroup(s37SavedGroup.id)
    s37Store.deleteCaseGroup(s37SavedGroup.id)
    check("37.7d2 删除当前案件集同时退出文件夹导航",
          s37Store.data.savedCaseGroups.isEmpty
          && s37Store.focusedCaseGroupID == nil
          && s37Store.caseFilter.selectedProjectIDs.isEmpty
          && !s37Store.caseFilter.isActive
          && s37Store.scopedProjects.count == s37Data.projects.count)
}

s37Store.caseFilter.selectedProjectIDs = Set([s37ProjectAID])
let s37EmptyNameGroup = s37Store.saveCaseSelectionGroup(name: "   ")
check("37.7e 空名称不创建案件集",
      s37EmptyNameGroup == nil
      && s37Store.data.savedCaseGroups.isEmpty)
s37Store.clearCaseSelection()

s37Store.caseFilter.selectedProjectIDs = Set([s37ProjectAID, s37ProjectCID])
if let s37ArchiveGroup = s37Store.saveCaseSelectionGroup(name: "归档联动组") {
    s37Store.resetCaseFilter()
    s37Store.applyCaseGroup(s37ArchiveGroup.id)
    s37Store.toggleArchiveProject(s37ProjectAID)
    check("37.7f 组内案件归档后从案件集作用域移除",
          Set(s37Store.scopedProjects.map(\.id)) == Set([s37ProjectCID])
          && s37Store.focusedCaseGroupID == s37ArchiveGroup.id)
    s37Store.toggleArchiveProject(s37ProjectAID)

    s37Store.applyCaseGroup(s37ArchiveGroup.id)
    s37Store.focusSingleCase(s37ProjectAID)
    check("37.7g 案件集内点开单个案件仍保留案件集上下文",
          s37Store.focusedCaseGroupID == s37ArchiveGroup.id
          && s37Store.focusedProjectID == s37ProjectAID
          && s37Store.scopedProjects.map(\.id) == [s37ProjectAID])

    s37Store.toggleCaseSelection(s37ProjectCID)
    check("37.7h 案件集内开始多选仍留在组内并包含首个案件",
          s37Store.focusedCaseGroupID == s37ArchiveGroup.id
          && s37Store.focusedProjectID == nil
          && s37Store.caseFilter.selectedProjectIDs == Set([s37ProjectAID, s37ProjectCID])
          && Set(s37Store.scopedProjects.map(\.id))
              == Set([s37ProjectAID, s37ProjectCID]))

    s37Store.clearCaseSelection()
    check("37.7i 取消组内多选回到案件集总览而不是全部案件",
          s37Store.focusedCaseGroupID == s37ArchiveGroup.id
          && s37Store.caseFilter.selectedProjectIDs.isEmpty
          && Set(s37Store.scopedProjects.map(\.id))
              == Set([s37ProjectAID, s37ProjectCID]))

    s37Store.focusSingleCase(s37ProjectBID)
    check("37.7j 案件集外案件会退出案件集",
          s37Store.focusedCaseGroupID == nil
          && s37Store.focusedProjectID == s37ProjectBID)
}

func s37TimelineNode(_ title: String, start: Date, end: Date) -> Node {
    Node(
        title: title,
        projectID: s37ProjectAID,
        kind: .task,
        status: .notStarted,
        start: start,
        end: end
    )
}

let s37OldDate = makeDate(2024, 3, 1, calendar: calendar)
let s37RecentNodes = (0..<20).map { offset in
    let day = calendar.date(byAdding: .day, value: offset - 10, to: anchorNow)!
    return s37TimelineNode("近期\(offset)", start: day, end: day)
}
let s37MixedAnchor = TimelineViewportMath.initialAnchorDate(
    nodes: [s37TimelineNode("旧案", start: s37OldDate, end: s37OldDate)] + s37RecentNodes,
    now: anchorNow,
    calendar: calendar
)
check("37.8a 长跨度数据优先锚定今天而不是最早节点",
      calendar.isDate(s37MixedAnchor, inSameDayAs: anchorNow))

let s37DenseOldDate = makeDate(2022, 5, 10, calendar: calendar)
let s37DenseOldNodes = (0..<12).map { offset in
    let day = calendar.date(byAdding: .day, value: offset, to: s37DenseOldDate)!
    return s37TimelineNode("密集\(offset)", start: day, end: day)
}
let s37LoneOldNode = s37TimelineNode(
    "孤立旧节点",
    start: makeDate(2019, 1, 5, calendar: calendar),
    end: makeDate(2019, 1, 5, calendar: calendar)
)
let s37DenseAnchor = TimelineViewportMath.initialAnchorDate(
    nodes: s37DenseOldNodes + [s37LoneOldNode],
    now: anchorNow,
    calendar: calendar
)
check("37.8b 全部为历史数据时锚定最密集一组而非孤立最早节点",
      calendar.component(.year, from: s37DenseAnchor) == 2022
      && calendar.component(.month, from: s37DenseAnchor) == 5)

let s37FarFutureNode = s37TimelineNode(
    "远期孤立节点",
    start: makeDate(2027, 12, 20, calendar: calendar),
    end: makeDate(2027, 12, 20, calendar: calendar)
)
let s37NoNearbyAnchor = TimelineViewportMath.initialAnchorDate(
    nodes: s37DenseOldNodes + [s37FarFutureNode],
    now: anchorNow,
    calendar: calendar
)
check("37.8b2 时间优先：即使远期稀疏也更靠近当前时间",
      calendar.component(.year, from: s37NoNearbyAnchor) == 2027)

let s37SparseRecent = s37TimelineNode(
    "近期稀疏节点",
    start: makeDate(2026, 10, 1, calendar: calendar),
    end: makeDate(2026, 10, 1, calendar: calendar)
)
let s37SparseRecentAnchor = TimelineViewportMath.initialAnchorDate(
    nodes: s37DenseOldNodes + [s37SparseRecent],
    now: anchorNow,
    calendar: calendar
)
check("37.8b3 稀疏但更近的节点优先于远处密集簇",
      calendar.component(.year, from: s37SparseRecentAnchor) == 2026
      && calendar.component(.month, from: s37SparseRecentAnchor) == 10)

let s37LongBar = s37TimelineNode(
    "跨年长案",
    start: makeDate(2020, 1, 1, calendar: calendar),
    end: makeDate(2027, 12, 31, calendar: calendar)
)
check("37.8c 今天落在长条跨度内时锚定今天",
      calendar.isDate(
          TimelineViewportMath.initialAnchorDate(
              nodes: [s37LongBar],
              now: anchorNow,
              calendar: calendar
          ),
          inSameDayAs: anchorNow
      ))
check("37.8d 空节点集锚定今天",
      calendar.isDate(
          TimelineViewportMath.initialAnchorDate(
              nodes: [],
              now: anchorNow,
              calendar: calendar
          ),
          inSameDayAs: anchorNow
      ))

let s37MarkerEarlier = TimelineViewportMarker(
    minX: 0,
    maxX: 40,
    startDate: makeDate(2023, 1, 1, calendar: calendar),
    endDate: makeDate(2023, 1, 2, calendar: calendar)
)
let s37MarkerSpanning = TimelineViewportMarker(
    minX: 150,
    maxX: 450,
    startDate: makeDate(2024, 1, 1, calendar: calendar),
    endDate: makeDate(2026, 1, 1, calendar: calendar)
)
let s37MarkerLater = TimelineViewportMarker(
    minX: 700,
    maxX: 760,
    startDate: makeDate(2028, 6, 1, calendar: calendar),
    endDate: makeDate(2028, 8, 1, calendar: calendar)
)
let s37Offscreen = TimelineViewportMath.offscreenSummary(
    markers: [s37MarkerEarlier, s37MarkerSpanning, s37MarkerLater],
    visibleMinX: 200,
    visibleMaxX: 600
)
check("37.8e 视口外提示只统计真正被隐藏的更早/更晚节点",
      s37Offscreen.earlierCount == 1
      && s37Offscreen.laterCount == 1
      && s37Offscreen.earlierDate == s37MarkerEarlier.startDate
      && s37Offscreen.laterDate == s37MarkerLater.endDate)

let s37EdgeOffscreen = TimelineViewportMath.offscreenSummary(
    markers: [s37MarkerSpanning],
    visibleMinX: 100,
    visibleMaxX: 500
)
check("37.8f 跨视口节点的边缘容差不会触发抖动提示",
      s37EdgeOffscreen.isEmpty)

let s37HoverOrigin = makeDate(2025, 3, 3, calendar: calendar)
let s37HoverDate = TimelineViewportMath.date(
    atContentX: 300 + 22 * 4 + 10,
    origin: s37HoverOrigin,
    pxPerDay: 22,
    leadingInset: 300,
    calendar: calendar
)
check("37.8g 时间轴空白悬浮坐标换算到完整日期（含年份）",
      s37HoverDate.map {
          calendar.component(.year, from: $0) == 2025
              && calendar.component(.month, from: $0) == 3
              && calendar.component(.day, from: $0) == 7
      } ?? false)
check("37.8h 行头列区域不产生悬浮日期",
      TimelineViewportMath.date(
          atContentX: 299,
          origin: s37HoverOrigin,
          pxPerDay: 22,
          leadingInset: 300,
          calendar: calendar
      ) == nil)

try? FileManager.default.removeItem(at: docsRoot)
try? FileManager.default.removeItem(at: tmp)
print(failures == 0 ? "ALL PASS" : "\(failures) FAILURES")
exit(failures == 0 ? 0 : 1)
}

MainActor.assumeIsolated {
    runStoreChecks()
}
