// Netlas v2 Models & Store 综合自检（不进 app 包）：
// 覆盖空存储、法律种子数据、持久化往返、损坏回退、v0/v1→v2 迁移、有向无环校验、
// 跨案完成联动告警幂等性、逾期与倒计时、案件归档过滤与删除级联清理、提醒触发时间计算。
import AppKit
import CoreGraphics
import Foundation
import PDFKit

@MainActor
var failures = 0
@MainActor
func check(_ label: String, _ cond: Bool) {
    print((cond ? "PASS" : "FAIL") + "  \(label)")
    if !cond { failures += 1 }
}

/// 零依赖确定性伪随机数生成器（SplitMix64），供 Section 38 属性测试使用。
struct SeededRNG {
    var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func nextUInt64() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func nextInt(in range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound) + 1
        return range.lowerBound + Int(nextUInt64() % span)
    }

    mutating func nextBool(probabilityPercent: Int = 50) -> Bool {
        nextInt(in: 0...99) < probabilityPercent
    }

    mutating func nextDouble() -> Double {
        Double(nextUInt64() >> 11) * (1.0 / Double(UInt64(1) << 53))
    }

    mutating func pick<T>(_ array: [T]) -> T {
        array[nextInt(in: 0...(array.count - 1))]
    }

    mutating func shuffle<T>(_ array: inout [T]) {
        guard array.count > 1 else { return }
        for i in stride(from: array.count - 1, through: 1, by: -1) {
            let j = nextInt(in: 0...i)
            if i != j { array.swapAt(i, j) }
        }
    }

    mutating func nextUUID() -> UUID {
        let a = nextUInt64()
        let b = nextUInt64()
        let bytes: uuid_t = (
            UInt8(truncatingIfNeeded: a >> 56), UInt8(truncatingIfNeeded: a >> 48),
            UInt8(truncatingIfNeeded: a >> 40), UInt8(truncatingIfNeeded: a >> 32),
            UInt8(truncatingIfNeeded: a >> 24), UInt8(truncatingIfNeeded: a >> 16),
            UInt8(truncatingIfNeeded: a >> 8),  UInt8(truncatingIfNeeded: a),
            UInt8(truncatingIfNeeded: b >> 56), UInt8(truncatingIfNeeded: b >> 48),
            UInt8(truncatingIfNeeded: b >> 40), UInt8(truncatingIfNeeded: b >> 32),
            UInt8(truncatingIfNeeded: b >> 24), UInt8(truncatingIfNeeded: b >> 16),
            UInt8(truncatingIfNeeded: b >> 8),  UInt8(truncatingIfNeeded: b)
        )
        return UUID(uuid: bytes)
    }
}

@MainActor
func checkProperty(
    _ label: String,
    seed: UInt64,
    trials: Int = 200,
    _ body: @MainActor (inout SeededRNG, Int) -> String?
) {
    var rng = SeededRNG(seed: seed)
    for trial in 0..<trials {
        if let reason = body(&rng, trial) {
            print("FAIL  \(label) [seed=\(seed) trial=\(trial)]: \(reason)")
            failures += 1
            return
        }
    }
    print("PASS  \(label) (\(trials) trials)")
}

@MainActor
var cachedRealLedgerFixture: (loaded: Bool, workbook: XlsxWorkbook?, fileName: String) = (
    false, nil, "案件台账 (2)(1).xlsx"
)

@MainActor
func loadRealLedgerFixture() -> (workbook: XlsxWorkbook, fileName: String)? {
    if !cachedRealLedgerFixture.loaded {
        cachedRealLedgerFixture.loaded = true
        let candidatePaths = [
            "/Users/char/Desktop/案件台账 (2)(1).xlsx",
            "/Users/char/Downloads/案件台账 (2)(1) 2.xlsx",
        ]
        for path in candidatePaths {
            if FileManager.default.fileExists(atPath: path),
               let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
               let workbook = try? XlsxReader.read(data: data) {
                cachedRealLedgerFixture.workbook = workbook
                cachedRealLedgerFixture.fileName = URL(fileURLWithPath: path).lastPathComponent
                break
            }
        }
    }
    guard let workbook = cachedRealLedgerFixture.workbook else { return nil }
    return (workbook, cachedRealLedgerFixture.fileName)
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

// 2. 法律种子数据结构校验（4 案件、15 节点、连线、初始联动提醒、schemaVersion=4）
let seed = AppData.seed()
check("2.1 schemaVersion == 4", seed.schemaVersion == 4)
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
check("3.1 重载 schemaVersion == 4", loaded.schemaVersion == 4)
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
check("5.1 v0 迁移到 schemaVersion == 4", migratedV0.schemaVersion == 4)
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
check("6.1 v1 迁移到 schemaVersion == 4", migratedV1.schemaVersion == 4)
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
let legalTemplates = Dictionary(uniqueKeysWithValues: DomainVocabulary.legal.reminderTemplates.map { ($0.id, $0) })
check("11.5 四个法律提醒模板均生成独立规则",
      legalTemplates["legal-appeal"]?.makeRules().count == 4
      && legalTemplates["legal-preservation"]?.makeRules().count == 3
      && legalTemplates["legal-hearing"]?.makeRules().count == 4
      && legalTemplates["legal-evidence"]?.makeRules().count == 3
      && legalTemplates["legal-hearing"]?.makeRules().contains { $0.urgency == .alarm } == true
      && legalTemplates["legal-appeal"]?.makeRules().last?.urgency == .alarm)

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
let blueprintProject = blueprintStore.saveProjectFromEditor(
    existingProjectID: nil,
    input: ProjectEditorInput(
        name: "发布蓝图测试",
        color: .teal,
        customColorHex: nil,
        caseNumber: "R26.12",
        court: "平台研发组",
        parties: [ProjectEditorPartyInput(existingPersonID: nil, newPersonName: "增长团队", role: nil, side: nil)],
        blueprintID: "eng-release",
        folderPath: nil,
        folderBookmarkData: nil,
        isArchived: false
    )
)!
let blueprintNodes = blueprintStore.nodes(in: blueprintProject.id)
let blueprintLinks = blueprintStore.data.links.filter { link in
    let ids = Set(blueprintNodes.map(\.id))
    return ids.contains(link.sourceNodeID) && ids.contains(link.targetNodeID)
}
check("13.6 saveProjectFromEditor 携蓝图生成 5 节点、4 依赖与含闹钟的提醒",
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
let futureTargetNodeID = UUID()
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
    },
    {
      "id": "\(futureTargetNodeID.uuidString)",
      "title": "未来目标节点",
      "projectID": "\(futureProjectID.uuidString)",
      "kind": "task",
      "status": "notStarted",
      "start": "2026-12-03T12:00:00Z",
      "end": "2026-12-04T12:00:00Z"
    }
  ],
  "links": [
    {
      "id": "\(futureLinkID.uuidString)",
      "sourceNodeID": "\(futureNodeID.uuidString)",
      "targetNodeID": "\(futureTargetNodeID.uuidString)",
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
      && migrationBackupURL?.lastPathComponent.hasPrefix("data-pre-v4-") == true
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

// 20. 时间粒度：Node 默认精确到时分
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
var snapCal = Calendar(identifier: .gregorian)
snapCal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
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
      && TimeSelection.presets.contains { $0.hour == 9 && $0.minute == 0 }
      && TimeSelection.presets.contains { $0.hour == 15 && $0.minute == 30 }
      && !TimeSelection.presets.contains { $0.hour == 9 && $0.minute == 37 })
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
check("28.1 v2 迁移：同名当事人不合并，各生成一个 Person，版本号升至 4",
      migratedV2.sourceVersion == 2 && migratedV2.data.persons.count == 2
      && migratedV2.data.schemaVersion == 4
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
      personStore.referenceCount(forPerson: AppData.huashengPersonID) == 3
      && personStore.referenceCount(forPerson: AppData.wangJianguoPersonID) == 0)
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
let cacheProject = cacheStore.saveProjectFromEditor(
    existingProjectID: nil,
    input: ProjectEditorInput(
        name: "索引缓存案件",
        color: .teal,
        customColorHex: nil,
        caseNumber: nil,
        court: nil,
        parties: [],
        blueprintID: nil,
        folderPath: nil,
        folderBookmarkData: nil,
        isArchived: false
    )
)!
let cachePerson = cacheStore.addPerson(name: "索引缓存人员")
cacheStore.selectedNodeID = nil
let cacheNode = cacheStore.addNode(title: "索引缓存节点", projectID: cacheProject.id)!
cacheStore.selectedNodeID = nil
let cacheParent = cacheStore.addNode(title: "索引缓存父节点", projectID: cacheProject.id)!
cacheStore.selectedNodeID = nil
var cacheChild = cacheStore.addNode(title: "索引缓存子节点", projectID: cacheProject.id)!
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
_ = cacheStore.saveProjectFromEditor(
    existingProjectID: cacheProject.id,
    input: ProjectEditorInput(
        name: cacheProject.name,
        color: cacheProject.color,
        customColorHex: nil,
        caseNumber: nil,
        court: nil,
        parties: [ProjectEditorPartyInput(existingPersonID: cachePerson.id, newPersonName: nil, role: .plaintiff, side: .ours)],
        blueprintID: nil,
        folderPath: nil,
        folderBookmarkData: nil,
        isArchived: false
    )
)
check("30.1b 案件引用计数缓存：referenceCount 立即更新",
      cacheStore.referenceCount(forPerson: cachePerson.id) == 1)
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
let cacheEditedProject = cacheStore.project(with: cacheProject.id)!
_ = cacheStore.saveProjectFromEditor(
    existingProjectID: cacheEditedProject.id,
    input: ProjectEditorInput(
        name: "索引缓存案件·改",
        color: cacheEditedProject.color,
        customColorHex: cacheEditedProject.customColorHex,
        caseNumber: cacheEditedProject.caseNumber,
        court: cacheEditedProject.court,
        parties: cacheEditedProject.parties.map {
            ProjectEditorPartyInput(existingPersonID: $0.personId, newPersonName: nil, role: $0.role, side: $0.side)
        },
        blueprintID: nil,
        folderPath: cacheEditedProject.folderPath,
        folderBookmarkData: cacheEditedProject.folderBookmarkData,
        isArchived: cacheEditedProject.isArchived
    )
)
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
s33Options.importHandlers = false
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

if let (s33RealWorkbook, s33RealFileName) = loadRealLedgerFixture() {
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
        fileName: s33RealFileName,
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

if let (s34RealWorkbook, s34RealFileName) = loadRealLedgerFixture() {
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
        fileName: s34RealFileName,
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

if let (s35RealWorkbook, s35RealFileName) = loadRealLedgerFixture() {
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
        fileName: s35RealFileName,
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

if let (s36RealWorkbook, s36RealFileName) = loadRealLedgerFixture() {
    var s36RealOptions = CaseLedgerImportOptions()
    s36RealOptions.mode = .mergeByKey
    s36RealOptions.ourEntityKeyword = CaseLedgerCodec.detectDefaultOurEntity(in: s36RealWorkbook) ?? ""
    s36RealOptions.createInitialNodeWhenEmpty = false
    s36RealOptions.referenceDate = anchorNow
    let s36RealPlan = CaseLedgerCodec.planImport(
        workbook: s36RealWorkbook,
        fileName: s36RealFileName,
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
      && s37Store.caseFilter.summaryText == "二分公司 · 一审 · 「二分公司」")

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

if let (s37RealWorkbook, s37RealFileName) = loadRealLedgerFixture() {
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
        fileName: s37RealFileName,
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
      && s37Store.data.schemaVersion == 4)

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
          && s37Store.activeCaseGroup?.name == "重点两案")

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

// 38. 确定性属性测试套件（SplitMix64，覆盖所有历史缺陷修复与隐式不变量）
runPropertyChecks(tmp: tmp, calendar: calendar, anchorNow: anchorNow)

// 39. v0.5 (schemaVersion = 4) 一等中国法律案件模型、v3→v4 迁移、软冲突提示、分期节点生成与不变量属性校验
runSection39CaseModelChecks(tmp: tmp, calendar: calendar, anchorNow: anchorNow)

// 40. v0.5 Wave B：红字风险高亮提取、完整旧台账 v4 迁移与异常体检清单、原生 4 表标准 Excel 导出
runSection40WaveBChecks(tmp: tmp, calendar: calendar, anchorNow: anchorNow)

// 41. 全局时间/人员/状态筛选与「更早 / 更晚」步进导航
runSection41GlobalFilterAndSteppedViewportChecks(tmp: tmp, calendar: calendar, anchorNow: anchorNow)

// 42. 我方 / 对方（PartySide）全链路联动、律师代理当事人绑定、单帧款项节点翻转与 150 轮不变量属性校验 (含 Section 43 新建节点草稿流)
runSection42PartySideSyncChecks(tmp: tmp, calendar: calendar, anchorNow: anchorNow)

// 44. 本地多操作人身份、加密链式审计日志、防抖合并/零差回滚、脱敏/裁剪、选择性还原与 100 轮随机属性测试
runSection44AuditLogAndOperatorChecks(tmp: tmp, calendar: calendar, anchorNow: anchorNow)

// 48. AI 文档/截图识别领域模型、端点探测、法定期限确定性算子、财务票据与双署名加密审计链
runSection48AIModelsAndDualAuditChecks(tmp: tmp, calendar: calendar, anchorNow: anchorNow)

// 49. AI 多协议适配器、Keychain/角色持久化、本地 PII 脱敏、PDF/Vision/Excel/Docx 预处理与 5 工具运行时
runSection49AIProvidersAndIngestionChecks(tmp: tmp, calendar: calendar, anchorNow: anchorNow)

// 50. AI 5 类消歧引擎、跨文档日期锚点/金额冲突合成、幂等门禁与双署名原子入库/撤销/选择性还原
runSection50AIIngestionEngineAndDisambiguationChecks(tmp: tmp, calendar: calendar, anchorNow: anchorNow)

try? FileManager.default.removeItem(at: docsRoot)
try? FileManager.default.removeItem(at: tmp)
print(failures == 0 ? "ALL PASS" : "\(failures) FAILURES")
exit(failures == 0 ? 0 : 1)
}

// MARK: - Section 38: Deterministic Property-Based Test Suite

private func p38CombinedGraphHasCycle(nodes: [Node], links: [NodeLink]) -> Bool {
    let nodeIDs = Set(nodes.map(\.id))
    var inDegree: [UUID: Int] = [:]
    var adj: [UUID: [UUID]] = [:]
    for id in nodeIDs { inDegree[id] = 0 }
    for node in nodes {
        if let parentID = node.parentID {
            guard nodeIDs.contains(parentID) else { return true }
            adj[parentID, default: []].append(node.id)
            inDegree[node.id, default: 0] += 1
        }
    }
    for link in links where link.kind.enforcesAcyclic {
        guard nodeIDs.contains(link.sourceNodeID), nodeIDs.contains(link.targetNodeID) else {
            return true
        }
        adj[link.sourceNodeID, default: []].append(link.targetNodeID)
        inDegree[link.targetNodeID, default: 0] += 1
    }
    var queue = inDegree.filter { $0.value == 0 }.map(\.key)
    var visitedCount = 0
    var head = 0
    while head < queue.count {
        let cur = queue[head]
        head += 1
        visitedCount += 1
        for next in adj[cur] ?? [] {
            let deg = (inDegree[next] ?? 0) - 1
            inDegree[next] = deg
            if deg == 0 { queue.append(next) }
        }
    }
    return visitedCount != nodeIDs.count
}

private func p38ValidateSanitizedData(_ data: AppData) -> String? {
    if Set(data.projects.map(\.id)).count != data.projects.count { return "duplicate project ID" }
    if Set(data.nodes.map(\.id)).count != data.nodes.count { return "duplicate node ID" }
    if Set(data.links.map(\.id)).count != data.links.count { return "duplicate link ID" }
    if Set(data.persons.map(\.id)).count != data.persons.count { return "duplicate person ID" }
    if Set(data.personRelations.map(\.id)).count != data.personRelations.count {
        return "duplicate personRelation ID"
    }
    if Set(data.savedCaseGroups.map(\.id)).count != data.savedCaseGroups.count {
        return "duplicate savedCaseGroup ID"
    }
    if Set(data.triggeredAlerts.map(\.id)).count != data.triggeredAlerts.count {
        return "duplicate triggeredAlert ID"
    }
    for project in data.projects {
        if Set(project.parties.map(\.personId)).count != project.parties.count {
            return "duplicate party personId in project \(project.id)"
        }
    }
    let nodeByID = Dictionary(uniqueKeysWithValues: data.nodes.map { ($0.id, $0) })
    for node in data.nodes {
        if !node.start.timeIntervalSinceReferenceDate.isFinite
            || !node.end.timeIntervalSinceReferenceDate.isFinite {
            return "non-finite node date"
        }
        if node.end < node.start { return "inverted node dates" }
        if let progress = node.progress, !progress.isFinite { return "non-finite progress" }
        if let parentID = node.parentID {
            if parentID == node.id { return "self parentID" }
            guard let parent = nodeByID[parentID] else { return "dangling parentID" }
            if parent.projectID != node.projectID { return "cross-project parentID" }
        }
    }
    if p38CombinedGraphHasCycle(nodes: data.nodes, links: data.links) {
        return "cycle in combined parentID + dependency graph"
    }
    struct Triple: Hashable { let s: UUID; let t: UUID; let k: LinkKind }
    var seenLinks = Set<Triple>()
    for link in data.links {
        if link.sourceNodeID == link.targetNodeID { return "self link" }
        if nodeByID[link.sourceNodeID] == nil || nodeByID[link.targetNodeID] == nil {
            return "dangling link"
        }
        if !seenLinks.insert(Triple(s: link.sourceNodeID, t: link.targetNodeID, k: link.kind)).inserted {
            return "duplicate link triple"
        }
    }
    let projectIDs = Set(data.projects.map(\.id))
    for group in data.savedCaseGroups {
        if Set(group.projectIDs).count != group.projectIDs.count {
            return "duplicate projectID in savedCaseGroup"
        }
        if group.projectIDs.contains(where: { !projectIDs.contains($0) }) {
            return "dangling projectID in savedCaseGroup"
        }
    }
    let linkIDs = Set(data.links.map(\.id))
    var unresolvedByLink = Set<UUID>()
    for alert in data.triggeredAlerts {
        if !linkIDs.contains(alert.linkID)
            || nodeByID[alert.sourceNodeID] == nil
            || nodeByID[alert.targetNodeID] == nil {
            return "dangling triggeredAlert"
        }
        if !alert.isResolved && !unresolvedByLink.insert(alert.linkID).inserted {
            return "duplicate unresolved alert for linkID"
        }
    }
    return nil
}

private func p38ExpectedXlsxCell(_ raw: String) -> String {
    var filtered = ""
    filtered.reserveCapacity(raw.count)
    for scalar in raw.unicodeScalars {
        if (scalar.value < 0x20 && scalar.value != 0x09 && scalar.value != 0x0A && scalar.value != 0x0D)
            || scalar.value == 0xFFFE
            || scalar.value == 0xFFFF {
            continue
        }
        filtered.unicodeScalars.append(scalar)
    }
    return filtered
        .replacingOccurrences(of: "\r\n", with: "\n")
        .replacingOccurrences(of: "\r", with: "\n")
}

@MainActor
func runPropertyChecks(tmp: URL, calendar: Calendar, anchorNow: Date) {
    // 38.1 HSBColor & RGBHex round-trip (commits e332d61, 4e03075, Counterexample #1)
    checkProperty("38.1a HSBColor 全 360° 色相扫描与 240°-300° 扇区保真", seed: 0x3801_0001, trials: 360) { rng, deg in
        let hue = Double(deg) / 360.0
        let pure = HSBColor(hue: hue, saturation: 1.0, brightness: 1.0)
        let pureRGB = pure.rgbComponents
        if (240..<300).contains(deg) {
            if abs(pureRGB.blue - 1.0) > 1e-9 || abs(pureRGB.green) > 1e-9 {
                return "sector [240,300) pure color mismatch at \(deg)°: \(pureRGB)"
            }
        }
        let sat = 0.2 + rng.nextDouble() * 0.8
        let bri = 0.2 + rng.nextDouble() * 0.8
        let color = HSBColor(hue: hue, saturation: sat, brightness: bri)
        let hex = color.hex
        guard let rgb1 = RGBHex.components(from: hex),
              let roundTripped = HSBColor(hex: hex),
              let rgb2 = RGBHex.components(from: roundTripped.hex) else {
            return "failed to round-trip hex \(hex)"
        }
        let dr = abs(Int((rgb1.red * 255).rounded()) - Int((rgb2.red * 255).rounded()))
        let dg = abs(Int((rgb1.green * 255).rounded()) - Int((rgb2.green * 255).rounded()))
        let db = abs(Int((rgb1.blue * 255).rounded()) - Int((rgb2.blue * 255).rounded()))
        if max(dr, max(dg, db)) > 2 {
            return "deg=\(deg) hex=\(hex) -> \(roundTripped.hex) drift=(\(dr),\(dg),\(db))"
        }
        return nil
    }

    checkProperty("38.1b RGBHex 精确往返与随机 RGB 经 HSB 误差 ≤ 2", seed: 0x3801_0002, trials: 500) { rng, _ in
        let r = rng.nextInt(in: 0...255)
        let g = rng.nextInt(in: 0...255)
        let b = rng.nextInt(in: 0...255)
        let hex = String(format: "#%02X%02X%02X", r, g, b)
        guard let comps = RGBHex.components(from: hex) else {
            return "RGBHex.components returned nil for \(hex)"
        }
        let exact = RGBHex.string(red: comps.red, green: comps.green, blue: comps.blue)
        if exact != hex { return "RGBHex exact round-trip failed: \(hex) -> \(exact)" }
        guard let hsbHex = HSBColor(hex: hex)?.hex,
              let rt = RGBHex.components(from: hsbHex) else {
            return "HSBColor round-trip returned nil for \(hex)"
        }
        let dr = abs(r - Int((rt.red * 255).rounded()))
        let dg = abs(g - Int((rt.green * 255).rounded()))
        let db = abs(b - Int((rt.blue * 255).rounded()))
        if max(dr, max(dg, db)) > 2 {
            return "HSBColor drift > 2 for \(hex) -> \(hsbHex) (\(dr),\(dg),\(db))"
        }
        return nil
    }

    // 38.2 TimeSelection parse/format & DST-safe NodeScheduleMath (commits f37a317, 4d211e6, CE #7)
    checkProperty("38.2a TimeSelection 合法解析/全角归一化与非法输入拒绝", seed: 0x3802_0001, trials: 300) { rng, _ in
        let h = rng.nextInt(in: 0...23)
        let m = rng.nextInt(in: 0...59)
        let formatted = TimeSelection.format(hour: h, minute: m)
        guard let p1 = TimeSelection.parse(formatted), p1.hour == h, p1.minute == m else {
            return "formatted parse mismatch for \(formatted)"
        }
        let fullwidthDigits = Array("０１２３４５６７８９")
        func toFullwidth(_ n: Int, padded: Bool) -> String {
            let s = padded ? String(format: "%02d", n) : "\(n)"
            return String(s.map { ch in
                if let d = ch.wholeNumberValue { return fullwidthDigits[d] }
                return ch
            })
        }
        let sep = rng.nextBool() ? "：" : ":"
        let fwText = "  \(toFullwidth(h, padded: rng.nextBool()))\(sep)\(toFullwidth(m, padded: rng.nextBool()))  "
        guard let p2 = TimeSelection.parse(fwText), p2.hour == h, p2.minute == m else {
            return "fullwidth parse mismatch for '\(fwText)' expected (\(h),\(m))"
        }
        let invalidCandidates = [
            "\(rng.nextInt(in: 24...99)):00",
            "\(h):\(rng.nextInt(in: 60...99))",
            "-\(h):\(m)",
            "\(h):\(m):00",
            "\(h)",
            ":\(m)",
            "\(h):",
            "ab:cd",
            "   ",
            "123:00",
        ]
        let bad = rng.pick(invalidCandidates)
        if TimeSelection.parse(bad) != nil {
            return "invalid time '\(bad)' was unexpectedly accepted"
        }
        return nil
    }

    checkProperty("38.2b DST 安全排期平移与非有限数防护", seed: 0x3802_0002, trials: 300) { rng, _ in
        let tzID = rng.nextBool(probabilityPercent: 70) ? "America/Los_Angeles" : "Asia/Shanghai"
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: tzID) ?? .current
        let baseDay: (Int, Int, Int)
        if tzID == "America/Los_Angeles" && rng.nextBool(probabilityPercent: 80) {
            baseDay = rng.nextBool()
                ? (2026, 3, rng.nextInt(in: 7...9))
                : (2026, 10, rng.nextInt(in: 30...31))
        } else {
            baseDay = (2026, rng.nextInt(in: 1...12), rng.nextInt(in: 1...28))
        }
        let isMilestone = rng.nextBool(probabilityPercent: 25)
        let includesTime = !isMilestone && rng.nextBool(probabilityPercent: 65)
        let startHour = includesTime ? rng.nextInt(in: 0...23) : 0
        let startMin = includesTime ? rng.nextInt(in: 0...59) : 0
        var comps = DateComponents()
        comps.year = baseDay.0
        comps.month = baseDay.1
        comps.day = baseDay.2
        comps.hour = startHour
        comps.minute = startMin
        guard let start = cal.date(from: comps) else { return nil }
        let end: Date
        if isMilestone {
            end = start
        } else if includesTime {
            end = start.addingTimeInterval(Double(rng.nextInt(in: 15...360)) * 60)
        } else {
            end = cal.date(byAdding: .day, value: rng.nextInt(in: 0...14), to: start) ?? start
        }
        let node = Node(
            title: "P38",
            projectID: rng.nextUUID(),
            kind: isMilestone ? .milestone : .task,
            status: .notStarted,
            start: start,
            end: end,
            includesTime: includesTime
        )
        let delta = rng.nextInt(in: -30...30)
        let moved = NodeScheduleMath.shiftedDates(for: node, mode: .move, deltaDays: delta, calendar: cal)
        if !moved.start.timeIntervalSinceReferenceDate.isFinite
            || !moved.end.timeIntervalSinceReferenceDate.isFinite {
            return "non-finite moved dates"
        }
        if moved.start > moved.end { return "moved start > end in \(tzID)" }
        if isMilestone && moved.start != moved.end { return "milestone move broke start == end" }
        if includesTime && node.end > node.start && moved.end <= moved.start {
            return "timed move collapsed positive duration in \(tzID) delta=\(delta)"
        }
        let resized = NodeScheduleMath.shiftedDates(for: node, mode: .resizeEnd, deltaDays: delta, calendar: cal)
        if resized.start > resized.end { return "resized start > end" }
        if isMilestone && (resized.start != node.start || resized.end != node.end) {
            return "milestone resizeEnd mutated dates"
        }
        let nonFinites: [CGFloat] = [.nan, .infinity, -.infinity, 1e30, -1e30]
        let nf = rng.pick(nonFinites)
        if NodeScheduleMath.dayDelta(translationX: nf, pxPerDay: 22) != 0 {
            return "non-finite translationX did not return 0"
        }
        if NodeScheduleMath.dayDelta(translationX: 100, pxPerDay: nf) != 0 {
            return "non-finite pxPerDay did not return 0"
        }
        if TimelineViewportMath.date(
            atContentX: nf, origin: start, pxPerDay: 22, leadingInset: 100, calendar: cal
        ) != nil {
            return "non-finite contentX did not return nil"
        }
        if TimelineViewportMath.date(
            atContentX: 400, origin: start, pxPerDay: 0, leadingInset: 100, calendar: cal
        ) != nil {
            return "zero pxPerDay did not return nil"
        }
        return nil
    }

    // 38.3 AppData.sanitized() & Duplicate-UUID Crash Immunity (Invariants 1.1..3.1)
    checkProperty("38.3 AppData.sanitized 对抗图清洗、JSON 往返与幂等性", seed: 0x3803_0001, trials: 200) { rng, _ in
        let projPool = (0..<rng.nextInt(in: 2...4)).map { _ in rng.nextUUID() }
        let nodePool = (0..<rng.nextInt(in: 4...9)).map { _ in rng.nextUUID() }
        let linkPool = (0..<rng.nextInt(in: 3...8)).map { _ in rng.nextUUID() }
        let personPool = (0..<rng.nextInt(in: 2...5)).map { _ in rng.nextUUID() }
        let relPool = (0..<rng.nextInt(in: 2...5)).map { _ in rng.nextUUID() }
        let groupPool = (0..<rng.nextInt(in: 1...3)).map { _ in rng.nextUUID() }
        let alertPool = (0..<rng.nextInt(in: 2...5)).map { _ in rng.nextUUID() }

        let baseEpoch = Double(Int(anchorNow.timeIntervalSinceReferenceDate))
        let persons: [Person] = (0..<rng.nextInt(in: 3...7)).map { idx in
            Person(id: rng.pick(personPool), name: "P\(idx)")
        }
        let projects: [Project] = (0..<rng.nextInt(in: 3...6)).map { idx in
            let partyCount = rng.nextInt(in: 0...5)
            let parties = (0..<partyCount).map { _ in
                PartyReference(
                    personId: rng.pick(personPool),
                    role: rng.nextBool() ? .plaintiff : .defendant,
                    side: rng.nextBool() ? .ours : .opposing
                )
            }
            return Project(id: rng.pick(projPool), name: "C\(idx)", color: .blue, parties: parties)
        }
        let nodes: [Node] = (0..<rng.nextInt(in: 6...14)).map { idx in
            let id = rng.pick(nodePool)
            let pid = rng.pick(projPool)
            let parentID: UUID?
            switch rng.nextInt(in: 0...4) {
            case 0: parentID = nil
            case 1: parentID = id // self-loop
            case 2: parentID = rng.nextUUID() // dangling
            default: parentID = rng.pick(nodePool) // may cross-project or cycle
            }
            let startSec = baseEpoch + Double(rng.nextInt(in: -30...30) * 86_400)
            let endSec = startSec + Double(rng.nextInt(in: -10...10) * 86_400)
            let startDate: Date = rng.nextBool(probabilityPercent: 10)
                ? Date(timeIntervalSinceReferenceDate: rng.nextBool() ? .nan : .infinity)
                : Date(timeIntervalSinceReferenceDate: startSec)
            let endDate: Date = rng.nextBool(probabilityPercent: 10)
                ? Date(timeIntervalSinceReferenceDate: rng.nextBool() ? .nan : -.infinity)
                : Date(timeIntervalSinceReferenceDate: endSec)
            let progress: Double? = rng.nextBool(probabilityPercent: 20)
                ? (rng.nextBool() ? .nan : .infinity)
                : (rng.nextBool() ? 0.5 : nil)
            return Node(
                id: id,
                title: "N\(idx)",
                projectID: pid,
                kind: .task,
                status: .notStarted,
                start: startDate,
                end: endDate,
                parentID: parentID,
                progress: progress
            )
        }
        let links: [NodeLink] = (0..<rng.nextInt(in: 5...15)).map { _ in
            let s = rng.nextBool(probabilityPercent: 15) ? rng.nextUUID() : rng.pick(nodePool)
            let t = rng.nextBool(probabilityPercent: 15) ? rng.nextUUID() : rng.pick(nodePool)
            let kind: LinkKind = rng.nextBool(probabilityPercent: 70) ? .dependency : .reference
            return NodeLink(id: rng.pick(linkPool), sourceNodeID: s, targetNodeID: t, kind: kind)
        }
        let relations: [PersonRelation] = (0..<rng.nextInt(in: 2...6)).map { _ in
            PersonRelation(
                id: rng.pick(relPool),
                fromId: rng.pick(personPool),
                toId: rng.pick(personPool),
                type: .shareholder
            )
        }
        let groups: [SavedCaseGroup] = (0..<rng.nextInt(in: 2...5)).map { idx in
            let members = (0..<rng.nextInt(in: 1...5)).map { _ in
                rng.nextBool(probabilityPercent: 25) ? rng.nextUUID() : rng.pick(projPool)
            }
            return SavedCaseGroup(id: rng.pick(groupPool), name: "G\(idx)", projectIDs: members)
        }
        let alerts: [TriggeredAlert] = (0..<rng.nextInt(in: 3...8)).map { _ in
            let linkID = rng.nextBool(probabilityPercent: 25) ? rng.nextUUID() : rng.pick(linkPool)
            return TriggeredAlert(
                id: rng.pick(alertPool),
                linkID: linkID,
                sourceNodeID: rng.nextBool(probabilityPercent: 20) ? rng.nextUUID() : rng.pick(nodePool),
                targetNodeID: rng.nextBool(probabilityPercent: 20) ? rng.nextUUID() : rng.pick(nodePool),
                message: "联动提示",
                createdAt: Date(timeIntervalSinceReferenceDate: baseEpoch),
                isResolved: rng.nextBool(probabilityPercent: 25)
            )
        }
        let raw = AppData(
            schemaVersion: AppData.currentSchemaVersion,
            projects: projects,
            nodes: nodes,
            links: links,
            triggeredAlerts: alerts,
            workspaceTemplate: .legal,
            persons: persons,
            personRelations: relations,
            savedCaseGroups: groups
        )
        let sanitized = raw.sanitized()
        if let err = p38ValidateSanitizedData(sanitized) {
            return "sanitized() violation: \(err)"
        }
        if sanitized.sanitized() != sanitized {
            return "sanitized() is not idempotent"
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let encoded = try? encoder.encode(sanitized),
              let decoded = try? AppData.decodeWithMeta(from: encoded) else {
            return "JSON round-trip encode/decode failed"
        }
        if let err = p38ValidateSanitizedData(decoded.data) {
            return "decoded round-trip violation: \(err)"
        }
        if decoded.data.sanitized() != decoded.data {
            return "decoded round-trip not idempotent"
        }
        return nil
    }

    // 38.4 AppStore Stateful Mutation, Cascade Delete, Orphan Prevention & Undo/Redo
    checkProperty("38.4 AppStore 随机变更、级联删除、孤儿防护与单帧撤销重做", seed: 0x3804_0001, trials: 200) { rng, trial in
        let storeURL = tmp.appendingPathComponent("p38-4-\(trial).json")
        let seededPerson = Person(id: rng.nextUUID(), name: "固定当事人\(trial)")
        var initialEmpty = AppData.empty(template: .legal)
        initialEmpty.persons = [seededPerson]
        let store = AppStore(
            store: JSONFileStore(fileURL: storeURL),
            useSeedOnly: true,
            initialDataOverride: initialEmpty
        )

        @MainActor func verifyStoreInvariants(_ context: String) -> String? {
            if let err = p38ValidateSanitizedData(store.data) {
                return "\(context): \(err)"
            }
            let projectByID = Dictionary(uniqueKeysWithValues: store.data.projects.map { ($0.id, $0) })
            let nodeByID = Dictionary(uniqueKeysWithValues: store.data.nodes.map { ($0.id, $0) })
            let groupIDs = Set(store.data.savedCaseGroups.map(\.id))
            for node in store.data.nodes where projectByID[node.projectID] == nil {
                return "\(context): orphan node whose projectID does not exist"
            }
            for pid in store.caseFilter.selectedProjectIDs {
                guard let proj = projectByID[pid] else {
                    return "\(context): dead UUID in caseFilter.selectedProjectIDs"
                }
                if proj.isArchived {
                    return "\(context): archived project remained in caseFilter.selectedProjectIDs"
                }
            }
            if let fpid = store.focusedProjectID, projectByID[fpid] == nil {
                return "\(context): dead focusedProjectID"
            }
            if let fgid = store.focusedCaseGroupID, !groupIDs.contains(fgid) {
                return "\(context): dead focusedCaseGroupID"
            }
            if let snid = store.selectedNodeID, nodeByID[snid] == nil {
                return "\(context): dead selectedNodeID"
            }
            if let spid = store.selectedProjectID, projectByID[spid] == nil {
                return "\(context): dead selectedProjectID"
            }
            for alarm in store.activeAlarms {
                guard let node = nodeByID[alarm.nodeID],
                      !node.status.isTerminal,
                      let proj = projectByID[node.projectID],
                      !proj.isArchived else {
                    return "\(context): stale/archived/terminal activeAlarm"
                }
            }
            if store.data.projects.isEmpty {
                let orphan = store.addNode(title: "不应创建")
                if orphan != nil || !store.data.nodes.isEmpty {
                    return "\(context): addNode() created orphan on empty workspace"
                }
            }
            return nil
        }

        if let err = verifyStoreInvariants("initial") { return err }

        for step in 0..<14 {
            let op = rng.nextInt(in: 0...13)
            let beforeData = store.data
            let undoCountBefore = store.undoStack.count
            var checkExactSingleUndo = false

            switch op {
            case 0, 1: // saveProjectFromEditor (new or edit, with intentional duplicate personId)
                let existingID = (!store.data.projects.isEmpty && rng.nextBool())
                    ? rng.pick(store.data.projects).id
                    : nil
                let dupParties = [
                    ProjectEditorPartyInput(existingPersonID: seededPerson.id, role: .plaintiff, side: .ours),
                    ProjectEditorPartyInput(existingPersonID: seededPerson.id, role: .defendant, side: .opposing),
                ]
                let input = ProjectEditorInput(
                    name: "案\(step)",
                    color: .blue,
                    customColorHex: nil,
                    caseNumber: nil,
                    court: nil,
                    parties: dupParties,
                    blueprintID: nil,
                    folderPath: nil,
                    folderBookmarkData: nil,
                    isArchived: existingID != nil && rng.nextBool(probabilityPercent: 30)
                )
                _ = store.saveProjectFromEditor(existingProjectID: existingID, input: input)
                checkExactSingleUndo = true

            case 2, 3: // addNode
                let targetProj = store.data.projects.isEmpty ? nil : rng.pick(store.data.projects).id
                _ = store.addNode(title: "节点\(step)", projectID: targetProj)
                checkExactSingleUndo = true

            case 4, 5: // updateNode (parentID, cross-project move, dates, alarm rule)
                guard !store.data.nodes.isEmpty else { break }
                var node = rng.pick(store.data.nodes)
                let mutKind = rng.nextInt(in: 0...4)
                if mutKind == 0 {
                    node.parentID = rng.nextBool() ? node.id : rng.pick(store.data.nodes).id
                } else if mutKind == 1 && store.data.projects.count >= 2 {
                    node.projectID = rng.pick(store.data.projects).id
                } else if mutKind == 2 {
                    node.start = Date(timeIntervalSinceReferenceDate: .nan)
                    node.progress = .nan
                } else if mutKind == 3 {
                    node.status = rng.nextBool() ? .done : .inProgress
                } else {
                    node.reminders = [ReminderRule(
                        schedule: .exactDate(anchorNow.addingTimeInterval(-300)),
                        urgency: .alarm,
                        message: "即时闹钟"
                    )]
                }
                store.updateNode(node)
                store.evaluateDueAlarms(now: anchorNow, playSound: false)

            case 6: // addLink (including cycle-inducing dependency)
                guard store.data.nodes.count >= 2 else { break }
                let a = rng.pick(store.data.nodes).id
                let b = rng.pick(store.data.nodes).id
                let kind: LinkKind = rng.nextBool(probabilityPercent: 75) ? .dependency : .reference
                _ = store.addLink(sourceID: a, targetID: b, kind: kind, notifyOnSourceDone: rng.nextBool())
                checkExactSingleUndo = true

            case 7: // updateLink
                guard !store.data.links.isEmpty, store.data.nodes.count >= 2 else { break }
                var link = rng.pick(store.data.links)
                link.kind = rng.nextBool() ? .dependency : .sharedEvidence
                if rng.nextBool() {
                    let s = link.sourceNodeID
                    link.sourceNodeID = link.targetNodeID
                    link.targetNodeID = s
                }
                store.updateLink(link)

            case 8: // deleteNode
                guard !store.data.nodes.isEmpty else { break }
                store.deleteNode(rng.pick(store.data.nodes).id)
                checkExactSingleUndo = true

            case 9: // deleteLink or deleteProject
                if rng.nextBool(), !store.data.links.isEmpty {
                    store.deleteLink(rng.pick(store.data.links).id)
                    checkExactSingleUndo = true
                } else if !store.data.projects.isEmpty {
                    store.deleteProject(rng.pick(store.data.projects).id)
                    checkExactSingleUndo = true
                }

            case 10: // multi-case filter / focus / case group
                if !store.activeProjects.isEmpty {
                    let p = rng.pick(store.activeProjects).id
                    if rng.nextBool() {
                        store.toggleCaseSelection(p)
                        _ = store.saveCaseSelectionGroup(name: "组\(step)")
                    } else {
                        store.focusSingleCase(p)
                    }
                } else if !store.data.savedCaseGroups.isEmpty {
                    store.deleteCaseGroup(rng.pick(store.data.savedCaseGroups).id)
                }

            case 11: // toggleArchiveProject
                guard !store.data.projects.isEmpty else { break }
                store.toggleArchiveProject(rng.pick(store.data.projects).id)
                checkExactSingleUndo = true

            case 12: // resetToEmptyWorkspace (only occasionally)
                if rng.nextBool(probabilityPercent: 20) && !store.data.projects.isEmpty {
                    store.resetToEmptyWorkspace()
                    checkExactSingleUndo = true
                }

            default: // undo / redo
                if rng.nextBool(), store.canUndo {
                    store.undo()
                } else if store.canRedo {
                    store.redo()
                }
            }

            if let err = verifyStoreInvariants("step=\(step) op=\(op)") { return err }

            if checkExactSingleUndo
                && store.data != beforeData
                && store.undoStack.count == undoCountBefore + 1 {
                let afterData = store.data
                store.undo()
                if store.data != beforeData {
                    return "step=\(step) op=\(op): single-frame undo did not restore exact state"
                }
                if let err = verifyStoreInvariants("step=\(step) after-undo") { return err }
                store.redo()
                if store.data != afterData {
                    return "step=\(step) op=\(op): redo did not restore post-op state"
                }
                if let err = verifyStoreInvariants("step=\(step) after-redo") { return err }
            }
        }
        return nil
    }

    // 38.5 RelationGraphEngine Hub-Clique Guard, Subgraph Budget & Cross-Entity Disjointness
    checkProperty("38.5 RelationGraphEngine 枢纽防护、预算上限与跨实体 UUID 隔离", seed: 0x3805_0001, trials: 200) { rng, _ in
        let hubPersonID = rng.nextUUID()
        let conflictPersonID = rng.nextUUID()
        let collidingID = rng.nextUUID() // intentional Person.id == Project.id collision
        let hubCaseCount = rng.nextInt(in: 16...40)

        var persons = [
            Person(id: hubPersonID, name: "枢纽主体集团"),
            Person(id: conflictPersonID, name: "直接冲突方"),
            Person(id: collidingID, name: "同UUID主体"),
        ]
        for i in 0..<rng.nextInt(in: 3...8) {
            persons.append(Person(id: rng.nextUUID(), name: "关联人\(i)"))
        }

        var projects: [Project] = []
        let conflictProjA = Project(
            id: rng.nextUUID(),
            name: "冲突甲案",
            color: .blue,
            parties: [
                PartyReference(personId: conflictPersonID, role: .plaintiff, side: .ours),
                PartyReference(personId: hubPersonID, role: .thirdParty, side: .other),
            ]
        )
        let conflictProjB = Project(
            id: rng.nextUUID(),
            name: "冲突乙案",
            color: .pink,
            parties: [
                PartyReference(personId: conflictPersonID, role: .defendant, side: .opposing),
                PartyReference(personId: hubPersonID, role: .plaintiff, side: .ours),
            ]
        )
        let collidingProj = Project(
            id: collidingID,
            name: "同UUID案件",
            color: .green,
            parties: [
                PartyReference(personId: collidingID, role: .plaintiff, side: .ours),
                PartyReference(personId: hubPersonID, role: .defendant, side: .opposing),
            ]
        )
        projects.append(contentsOf: [conflictProjA, conflictProjB, collidingProj])

        for i in 0..<hubCaseCount {
            let extraPerson = rng.pick(persons)
            var partyRefs = [
                PartyReference(personId: hubPersonID, role: .plaintiff, side: .ours),
            ]
            if extraPerson.id != hubPersonID {
                partyRefs.append(PartyReference(
                    personId: extraPerson.id,
                    role: .defendant,
                    side: rng.nextBool() ? .opposing : .other
                ))
            }
            projects.append(Project(
                id: rng.nextUUID(),
                name: "枢纽案\(i)",
                color: .purple,
                parties: partyRefs,
                isArchived: rng.nextBool(probabilityPercent: 20)
            ))
        }

        let data = AppData(
            schemaVersion: AppData.currentSchemaVersion,
            projects: projects,
            nodes: [],
            persons: persons
        )

        let projectSubgraph = RelationGraphEngine.extract(
            query: RelationQuery(focus: .project(conflictProjA.id), maxHops: 2, includeArchived: true),
            data: data,
            now: anchorNow
        )
        if projectSubgraph.items.count > RelationGraphEngine.maxSubgraphItems {
            return "project subgraph exceeded maxSubgraphItems: \(projectSubgraph.items.count)"
        }
        if projectSubgraph.edges.count > RelationGraphEngine.maxSubgraphEdges {
            return "project subgraph exceeded maxSubgraphEdges: \(projectSubgraph.edges.count)"
        }
        var seenUnordered = Set<String>()
        for edge in projectSubgraph.edges {
            let lo = min(edge.sourceID.uuidString, edge.targetID.uuidString)
            let hi = max(edge.sourceID.uuidString, edge.targetID.uuidString)
            let key = "\(lo)|\(hi)|\(edge.kind.rawValue)"
            if !seenUnordered.insert(key).inserted {
                return "duplicate unordered edge in project subgraph: \(key)"
            }
        }
        let hasGenuineConflictEdge = projectSubgraph.edges.contains { edge in
            ((edge.sourceID == conflictProjA.id && edge.targetID == conflictProjB.id)
                || (edge.sourceID == conflictProjB.id && edge.targetID == conflictProjA.id))
                && (edge.kind == .conflict || edge.isConflictHighlight)
        }
        if !hasGenuineConflictEdge {
            return "genuine direct conflict edge between conflictProjA and conflictProjB was lost"
        }

        let personSubgraph = RelationGraphEngine.extract(
            query: RelationQuery(focus: .person(collidingID), maxHops: 2, includeArchived: true),
            data: data,
            now: anchorNow
        )
        if personSubgraph.items.count > RelationGraphEngine.maxSubgraphItems {
            return "person subgraph exceeded maxSubgraphItems: \(personSubgraph.items.count)"
        }
        if personSubgraph.edges.count > RelationGraphEngine.maxSubgraphEdges {
            return "person subgraph exceeded maxSubgraphEdges: \(personSubgraph.edges.count)"
        }
        let hasCollidingPerson = personSubgraph.items.contains { $0.id == collidingID && $0.isPerson }
        let hasCollidingProject = personSubgraph.items.contains { $0.id == collidingID && !$0.isPerson }
        if !hasCollidingPerson || !hasCollidingProject {
            return "Person.id == Project.id collision dropped entity (person=\(hasCollidingPerson), project=\(hasCollidingProject))"
        }
        return nil
    }

    // 38.6 InterestConflictEngine Symmetry, Permutation Invariance & Same-Client Soundness
    checkProperty("38.6 InterestConflictEngine 对称性、置换不变性与同委托人无误报", seed: 0x3806_0001, trials: 200) { rng, _ in
        let personCount = rng.nextInt(in: 4...8)
        let projectCount = rng.nextInt(in: 4...9)
        let persons = (0..<personCount).map { Person(id: rng.nextUUID(), name: "人\($0)") }
        let sides: [PartySide?] = [.ours, .opposing, .other, nil]
        let roles: [PartyRole?] = [.plaintiff, .defendant, .thirdParty, nil]
        let projects: [Project] = (0..<projectCount).map { idx in
            var used = Set<UUID>()
            var parties: [PartyReference] = []
            for _ in 0..<rng.nextInt(in: 1...4) {
                let p = rng.pick(persons)
                guard used.insert(p.id).inserted else { continue }
                parties.append(PartyReference(personId: p.id, role: rng.pick(roles), side: rng.pick(sides)))
            }
            return Project(
                id: rng.nextUUID(),
                name: "案\(idx)",
                color: .blue,
                parties: parties,
                isArchived: rng.nextBool(probabilityPercent: 25)
            )
        }
        let relTypes = PersonRelationType.allCases
        let relations: [PersonRelation] = (0..<rng.nextInt(in: 2...8)).map { _ in
            PersonRelation(
                id: rng.nextUUID(),
                fromId: rng.pick(persons).id,
                toId: rng.pick(persons).id,
                type: rng.pick(relTypes),
                note: nil
            )
        }
        let baseData = AppData(
            schemaVersion: AppData.currentSchemaVersion,
            projects: projects,
            nodes: [],
            persons: persons,
            personRelations: relations
        )
        let baseConflicts = InterestConflictEngine.detect(in: baseData, includeArchived: true)

        // 1. Relation reversal symmetry
        let reversedRelations = relations.map {
            PersonRelation(id: $0.id, fromId: $0.toId, toId: $0.fromId, type: $0.type, note: $0.note)
        }
        var reversedData = baseData
        reversedData.personRelations = reversedRelations
        if InterestConflictEngine.detect(in: reversedData, includeArchived: true) != baseConflicts {
            return "reversing PersonRelation changed conflicts"
        }

        // 2. Permutation invariance
        var shuffledProjects = projects.map { proj -> Project in
            var copy = proj
            rng.shuffle(&copy.parties)
            return copy
        }
        var shuffledPersons = persons
        var shuffledRelations = relations
        rng.shuffle(&shuffledProjects)
        rng.shuffle(&shuffledPersons)
        rng.shuffle(&shuffledRelations)
        let permutedData = AppData(
            schemaVersion: AppData.currentSchemaVersion,
            projects: shuffledProjects,
            nodes: [],
            persons: shuffledPersons,
            personRelations: shuffledRelations
        )
        if InterestConflictEngine.detect(in: permutedData, includeArchived: true) != baseConflicts {
            return "shuffling projects/persons/relations/parties changed conflicts"
        }

        // 3. Self-relations yield zero conflicts
        let selfA = Person(id: rng.nextUUID(), name: "自反甲")
        let selfB = Person(id: rng.nextUUID(), name: "自反乙")
        let selfOnlyData = AppData(
            schemaVersion: AppData.currentSchemaVersion,
            projects: [
                Project(id: rng.nextUUID(), name: "S1", color: .blue, parties: [
                    PartyReference(personId: selfA.id, role: .plaintiff, side: .ours),
                ]),
                Project(id: rng.nextUUID(), name: "S2", color: .green, parties: [
                    PartyReference(personId: selfB.id, role: .defendant, side: .opposing),
                ]),
            ],
            nodes: [],
            persons: [selfA, selfB],
            personRelations: [
                PersonRelation(id: rng.nextUUID(), fromId: selfA.id, toId: selfA.id, type: .shareholder),
                PersonRelation(id: rng.nextUUID(), fromId: selfB.id, toId: selfB.id, type: .kinship),
            ]
        )
        if !InterestConflictEngine.detect(in: selfOnlyData, includeArchived: true).isEmpty {
            return "self-relations produced false conflicts"
        }

        // 4. Same-client multi-case representation yields zero false-positive .relatedParty conflicts
        let clientA = Person(id: rng.nextUUID(), name: "常年客户A")
        let foeB = Person(id: rng.nextUUID(), name: "原对手B")
        let sameClientData = AppData(
            schemaVersion: AppData.currentSchemaVersion,
            projects: [
                Project(id: rng.nextUUID(), name: "C1", color: .blue, parties: [
                    PartyReference(personId: clientA.id, role: .plaintiff, side: .ours),
                    PartyReference(personId: foeB.id, role: .defendant, side: .opposing),
                ]),
                Project(id: rng.nextUUID(), name: "C2", color: .green, parties: [
                    PartyReference(personId: clientA.id, role: .plaintiff, side: .ours),
                ]),
            ],
            nodes: [],
            persons: [clientA, foeB],
            personRelations: [
                PersonRelation(id: rng.nextUUID(), fromId: clientA.id, toId: foeB.id, type: rng.pick(relTypes)),
            ]
        )
        let sameClientRelated = InterestConflictEngine.detect(in: sameClientData, includeArchived: true)
            .filter { $0.kind == .relatedParty }
        if !sameClientRelated.isEmpty {
            return "same-client multi-case emitted false-positive .relatedParty conflict"
        }

        // 5. Genuine direct & cross-client related conflicts are always detected
        let clientC = Person(id: rng.nextUUID(), name: "另案客户C")
        let p1 = rng.nextUUID()
        let p2 = rng.nextUUID()
        let p3 = rng.nextUUID()
        let genuineData = AppData(
            schemaVersion: AppData.currentSchemaVersion,
            projects: [
                Project(id: p1, name: "G1", color: .blue, parties: [
                    PartyReference(personId: clientA.id, role: .plaintiff, side: .ours),
                ]),
                Project(id: p2, name: "G2", color: .pink, parties: [
                    PartyReference(personId: clientA.id, role: .defendant, side: .opposing),
                ]),
                Project(id: p3, name: "G3", color: .orange, parties: [
                    PartyReference(personId: clientC.id, role: .plaintiff, side: .ours),
                    PartyReference(personId: foeB.id, role: .defendant, side: .opposing),
                ]),
            ],
            nodes: [],
            persons: [clientA, foeB, clientC],
            personRelations: [
                PersonRelation(id: rng.nextUUID(), fromId: clientA.id, toId: foeB.id, type: .shareholder),
            ]
        )
        let genuine = InterestConflictEngine.detect(in: genuineData, includeArchived: true)
        let hasDirect = genuine.contains {
            $0.kind == .direct && $0.ourPersonID == clientA.id
                && $0.ourProjectID == p1 && $0.opposingProjectID == p2
        }
        let hasRelated = genuine.contains {
            $0.kind == .relatedParty && $0.ourPersonID == clientA.id
                && $0.opposingPersonID == foeB.id
                && $0.ourProjectID == p1 && $0.opposingProjectID == p3
        }
        if !hasDirect || !hasRelated {
            return "missed genuine conflict (direct=\(hasDirect), related=\(hasRelated))"
        }

        // 6. detectForDraft matches full detect filtered to draftProjectID (existing edit + brand-new draft)
        let targetProject = rng.pick(projects)
        var editDraftParties: [PartyReference] = []
        for _ in 0..<rng.nextInt(in: 0...4) {
            let p = rng.pick(persons)
            editDraftParties.append(PartyReference(personId: p.id, role: rng.pick(roles), side: rng.pick(sides)))
        }
        let editDraftName: String? = rng.nextBool() ? "草稿改名-\(rng.nextInt(in: 1...99))" : (rng.nextBool() ? "   " : nil)
        var workingExisting = baseData
        if let idx = workingExisting.projects.firstIndex(where: { $0.id == targetProject.id }) {
            let trimmedEdit = editDraftName?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let trimmedEdit, !trimmedEdit.isEmpty {
                workingExisting.projects[idx].name = trimmedEdit
            }
            workingExisting.projects[idx].parties = editDraftParties
            workingExisting.projects[idx].clientName = nil
            workingExisting.projects[idx].partyRole = nil
            workingExisting.projects[idx].partySide = nil
        }
        let expectedExisting = InterestConflictEngine.detect(in: workingExisting, includeArchived: true)
            .filter { $0.ourProjectID == targetProject.id || $0.opposingProjectID == targetProject.id }
        let actualExisting = InterestConflictEngine.detectForDraft(
            projectID: targetProject.id,
            draftParties: editDraftParties,
            draftName: editDraftName,
            in: baseData
        )
        if actualExisting != expectedExisting {
            return "detectForDraft(existing) mismatch: expected \(expectedExisting.count), got \(actualExisting.count)"
        }

        var newDraftParties: [PartyReference] = []
        for _ in 0..<rng.nextInt(in: 0...4) {
            let p = rng.pick(persons)
            newDraftParties.append(PartyReference(personId: p.id, role: rng.pick(roles), side: rng.pick(sides)))
        }
        let newDraftName: String? = rng.nextBool() ? "新建草稿-\(rng.nextInt(in: 1...99))" : nil
        let fixedDraftID = UUID(uuidString: "F0000000-0000-0000-0000-0000000000D1")!
        let resolvedNewName = newDraftName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayNewName = (resolvedNewName?.isEmpty == false) ? resolvedNewName! : "未保存草稿"
        var workingNew = baseData
        workingNew.projects.append(Project(id: fixedDraftID, name: displayNewName, color: .blue, parties: newDraftParties))
        let expectedNew = InterestConflictEngine.detect(in: workingNew, includeArchived: true)
            .filter { $0.ourProjectID == fixedDraftID || $0.opposingProjectID == fixedDraftID }
        let actualNew = InterestConflictEngine.detectForDraft(
            projectID: nil,
            draftParties: newDraftParties,
            draftName: newDraftName,
            in: baseData
        )
        if actualNew != expectedNew {
            return "detectForDraft(new) mismatch: expected \(expectedNew.count), got \(actualNew.count)"
        }
        return nil
    }

    // 38.7 CaseLedgerCodec History Status, Batch Dedup, Round-Trip & Search Recall
    checkProperty("38.7 CaseLedgerCodec 历史状态、批内去重、往返保真与检索召回", seed: 0x3807_0001, trials: 200) { rng, trial in
        let token = String(format: "T%04d", trial)
        let archiveNo = "DA-\(token)-\(rng.nextInt(in: 100...999))"
        let caseNo = "(2026)苏05民初\(1000 + trial)号"
        let courtName = "苏州市\(token)区人民法院"
        let partyName = "星辰\(token)科技有限公司"
        let extraNote = "内部补充备注-\(token)-\(rng.nextInt(in: 10...99))"

        let pastOffset = -rng.nextInt(in: 2...45)
        let futureOffset = rng.nextInt(in: 3...40)
        let pastDate = calendar.date(byAdding: .day, value: pastOffset, to: anchorNow)!
        let futureDate = calendar.date(byAdding: .day, value: futureOffset, to: anchorNow)!
        func cnDay(_ d: Date) -> String {
            let c = calendar.dateComponents([.year, .month, .day], from: d)
            return "\(c.year!)年\(c.month!)月\(c.day!)日"
        }
        let importantText = [
            "\(cnDay(pastDate))｜- 补充证据",
            "\(cnDay(anchorNow))｜15:00 提交证据",
            "\(cnDay(futureDate))09:30一审开庭",
            "\(cnDay(futureDate))14:30庭后质证",
        ].joined(separator: "\n")

        let row1: [XlsxCellValue] = [
            .integer(1), .text("一部"), .text("联系人"), .text("2026-01-10"), .text(archiveNo),
            .text("我方总公司\n第三人民医院"), .text("\(partyName)\n第三人：张三"),
            .text("否"), .text(""), .text("一审"), .text(importantText),
            .text(courtName), .text("建设工程施工合同纠纷"),
            .text("项目：\(token)工程项目施工争议"), .text(caseNo), .text("王律师"),
        ]
        // Intra-batch duplicate key (same archiveNo)
        let rowDup: [XlsxCellValue] = [
            .integer(2), .text("一部"), .text("联系人"), .text("2026-01-10"), .text(archiveNo),
            .text("我方总公司"), .text(partyName),
            .text("否"), .text(""), .text("一审"), .text("\(cnDay(pastDate))历史交底"),
            .text(courtName), .text("建设工程施工合同纠纷"),
            .text("重复台账行"), .text(caseNo), .text("王律师"),
        ]
        let sheet = XlsxSheetSpec(
            name: CaseLedgerCodec.primarySheetName,
            headers: CaseLedgerCodec.headers,
            rows: [row1, rowDup],
            columnWidths: CaseLedgerCodec.columnWidths
        )
        let xlsx = XlsxWriter.makeMultiSheetXLSX(sheets: [sheet])
        guard let wb = try? XlsxReader.read(data: xlsx) else {
            return "failed to read generated ledger xlsx"
        }
        var opts = CaseLedgerImportOptions()
        opts.mode = .mergeByKey
        opts.ourEntityKeyword = "我方总公司"
        opts.referenceDate = anchorNow
        let plan = CaseLedgerCodec.planImport(
            workbook: wb,
            fileName: "p38.xlsx",
            existingData: AppData.empty(template: .legal),
            options: opts
        )
        guard plan.rows.count == 2 else { return "expected 2 parsed rows, got \(plan.rows.count)" }
        let startToday = calendar.startOfDay(for: anchorNow)
        for row in plan.rows {
            for node in row.nodes where node.start < startToday {
                if node.status != .done {
                    return "historical node '\(node.title)' had status \(node.status) instead of .done"
                }
            }
        }
        if !plan.rows[1].mergesIntoEarlierBatchRow {
            return "intra-batch duplicate row did not set mergesIntoEarlierBatchRow"
        }
        let row1Parties = plan.rows[0].parties
        if !row1Parties.contains(where: { $0.name == "第三人民医院" && $0.role != .thirdParty }) {
            return "第三人民医院 was mangled or misclassified: \(row1Parties)"
        }
        if !row1Parties.contains(where: { $0.name == "张三" && $0.role == .thirdParty }) {
            return "第三人：张三 was not parsed as thirdParty: \(row1Parties)"
        }

        let store = AppStore(
            store: JSONFileStore(fileURL: tmp.appendingPathComponent("p38-7-\(trial).json")),
            useSeedOnly: true,
            initialDataOverride: AppData.empty(template: .legal)
        )
        _ = store.applyCaseLedgerImport(plan)
        guard store.data.projects.count == 1 else {
            return "expected 1 merged project, got \(store.data.projects.count)"
        }
        let importedProj = store.data.projects[0]
        _ = store.saveProjectFromEditor(
            existingProjectID: importedProj.id,
            input: ProjectEditorInput(
                name: importedProj.name,
                color: importedProj.color,
                customColorHex: importedProj.customColorHex,
                caseNumber: importedProj.caseNumber,
                court: importedProj.court,
                parties: importedProj.parties.map {
                    ProjectEditorPartyInput(existingPersonID: $0.personId, role: $0.role, side: $0.side)
                },
                blueprintID: nil,
                folderPath: importedProj.folderPath,
                folderBookmarkData: importedProj.folderBookmarkData,
                isArchived: importedProj.isArchived,
                ledgerFields: [Project.ledgerKeyExtraNote: extraNote]
            )
        )
        let countBeforeRoundTrip = store.data.nodes.count

        // Export -> Re-import mergeByKey round-trip
        let exported = CaseLedgerCodec.exportXLSX(data: store.data)
        guard let reWB = try? XlsxReader.read(data: exported) else {
            return "failed to read exported ledger xlsx"
        }
        let rePlan = CaseLedgerCodec.planImport(
            workbook: reWB,
            fileName: "re.xlsx",
            existingData: store.data,
            options: opts
        )
        _ = store.applyCaseLedgerImport(rePlan)
        if store.data.projects.count != 1 {
            return "re-import created duplicate project"
        }
        if store.data.projects[0].ledgerExtraNote != extraNote {
            return "re-import lost ledgerExtraNote"
        }
        if store.data.nodes.count != countBeforeRoundTrip {
            return "re-import duplicated ambiguous/timed nodes: \(countBeforeRoundTrip) -> \(store.data.nodes.count)"
        }
        let futureHearingTimes = store.data.nodes.filter {
            calendar.isDate($0.start, inSameDayAs: futureDate) && $0.includesTime
        }.map {
            let c = calendar.dateComponents([.hour, .minute], from: $0.start)
            return "\(c.hour ?? -1):\(c.minute ?? -1)"
        }
        if !futureHearingTimes.contains("9:30") || !futureHearingTimes.contains("14:30") {
            return "same-day multi-time hearings lost: \(futureHearingTimes)"
        }

        // 100% search recall on caseNumber, archiveNumber, court, party
        let pid = store.data.projects[0].id
        for needle in [caseNo, archiveNo, courtName, partyName] {
            store.caseFilter.searchText = needle
            if !store.scopedProjects.contains(where: { $0.id == pid }) {
                return "AppStore search missed needle '\(needle)'"
            }
        }
        store.caseFilter.searchText = ""
        for needle in [caseNo, courtName, partyName] {
            let hits = RelationGraphEngine.search(query: needle, data: store.data, includeArchived: true)
            if !hits.contains(where: { $0.focus == .project(pid) }) {
                return "RelationGraphEngine.search missed needle '\(needle)'"
            }
        }
        return nil
    }

    // 38.8 XlsxWriter <-> XlsxReader Fuzz Round-Trip & Error Propagation
    checkProperty("38.8a XlsxWriter <-> XlsxReader 随机多表与特殊字符往返", seed: 0x3808_0001, trials: 200) { rng, trial in
        let fragments = [
            "&", "<tag>", ">", "\"quote\"", "'apos'", "]]>", "a&b<c>d",
            "\u{0000}", "\u{0001}", "\u{0007}", "\u{000B}", "\u{001F}",
            "\u{FFFE}", "\u{FFFF}", "\t", "\n", "诉讼案件", "第三人民医院", "⚖️", "📋", "  pad  ",
        ]
        func randCell() -> String {
            let count = rng.nextInt(in: 1...4)
            return (0..<count).map { _ in rng.pick(fragments) }.joined()
        }
        let sheetCount = rng.nextInt(in: 1...3)
        var specs: [XlsxSheetSpec] = []
        var expectedText: [[(row: Int, col: String, val: String)]] = []
        for sIdx in 0..<sheetCount {
            let emptyHeaders = (sIdx == 0 && rng.nextBool(probabilityPercent: 20))
            let colCount = emptyHeaders ? 0 : rng.nextInt(in: 1...5)
            let headers = (0..<colCount).map { _ in randCell() }
            let rowCount = rng.nextInt(in: 0...4)
            var rows: [[XlsxCellValue]] = []
            var sheetExpect: [(row: Int, col: String, val: String)] = []
            for (cIdx, h) in headers.enumerated() {
                let cleaned = p38ExpectedXlsxCell(h)
                if !cleaned.isEmpty {
                    sheetExpect.append((1, XlsxWriter.columnLetters(cIdx + 1), cleaned))
                }
            }
            let cellCols = max(colCount, rng.nextInt(in: 1...3))
            for rIdx in 0..<rowCount {
                var rowVals: [XlsxCellValue] = []
                for cIdx in 0..<cellCols {
                    let raw = randCell()
                    rowVals.append(.text(raw))
                    let cleaned = p38ExpectedXlsxCell(raw)
                    if !cleaned.isEmpty {
                        sheetExpect.append((rIdx + 2, XlsxWriter.columnLetters(cIdx + 1), cleaned))
                    }
                }
                rows.append(rowVals)
            }
            specs.append(XlsxSheetSpec(
                name: "表\(sIdx)_\(rng.nextBool() ? "A&B" : "案件")",
                headers: headers,
                rows: rows,
                columnWidths: Array(repeating: 16, count: colCount)
            ))
            expectedText.append(sheetExpect)
        }
        let data = XlsxWriter.makeMultiSheetXLSX(sheets: specs)
        guard let wb = try? XlsxReader.read(data: data) else {
            return "XlsxReader failed to parse writer output"
        }
        if wb.sheets.count != specs.count {
            return "sheet count mismatch: \(wb.sheets.count) != \(specs.count)"
        }
        for (sIdx, expectList) in expectedText.enumerated() {
            let rowMap = Dictionary(uniqueKeysWithValues: wb.sheets[sIdx].rows.map { ($0.rowNumber, $0) })
            for item in expectList {
                let got = rowMap[item.row]?.text(item.col) ?? ""
                if got != item.val {
                    return "sheet \(sIdx) cell \(item.col)\(item.row) mismatch: got='\(got)' expected='\(item.val)'"
                }
            }
        }
        // Also test single-sheet makeXLSX on even trials
        if trial % 2 == 0 {
            let singleHeaders = (0..<rng.nextInt(in: 0...3)).map { _ in randCell() }
            let singleRows = [[randCell(), randCell()]]
            let singleData = XlsxWriter.makeXLSX(
                sheetName: "单表&测试",
                headers: singleHeaders,
                rows: singleRows,
                columnWidths: [14, 14]
            )
            guard let singleWB = try? XlsxReader.read(data: singleData),
                  let firstSheet = singleWB.sheets.first else {
                return "single-sheet makeXLSX round-trip failed"
            }
            let r2 = firstSheet.rows.first(where: { $0.rowNumber == 2 })
            for (cIdx, raw) in singleRows[0].enumerated() {
                let exp = p38ExpectedXlsxCell(raw)
                if !exp.isEmpty && (r2?.text(XlsxWriter.columnLetters(cIdx + 1)) ?? "") != exp {
                    return "single-sheet cell mismatch at col \(cIdx + 1)"
                }
            }
        }
        return nil
    }

    checkProperty("38.8b XlsxReader 越界或损坏 sharedStrings 始终抛错", seed: 0x3808_0002, trials: 200) { rng, _ in
        let ct = """
        <?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/></Types>
        """
        let wb = """
        <?xml version="1.0" encoding="UTF-8"?><workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="S1" sheetId="1" r:id="rId1"/></sheets></workbook>
        """
        let rels = """
        <?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/></Relationships>
        """
        var zip = ZipArchiveBuilder()
        zip.add(name: "[Content_Types].xml", content: Data(ct.utf8))
        zip.add(name: "xl/workbook.xml", content: Data(wb.utf8))
        zip.add(name: "xl/_rels/workbook.xml.rels", content: Data(rels.utf8))
        if rng.nextBool() {
            // Out-of-bounds or non-numeric sharedStrings index
            let badIdx = rng.pick(["-1", "1", "2", "999", "notAnInt"])
            let sst = """
            <?xml version="1.0" encoding="UTF-8"?><sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><si><t>only0</t></si></sst>
            """
            let sheet = """
            <?xml version="1.0" encoding="UTF-8"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData><row r="1"><c r="A1" t="s"><v>\(badIdx)</v></c></row></sheetData></worksheet>
            """
            zip.add(name: "xl/sharedStrings.xml", content: Data(sst.utf8))
            zip.add(name: "xl/worksheets/sheet1.xml", content: Data(sheet.utf8))
        } else {
            // Malformed sharedStrings XML
            let brokenSST = "<?xml version=\"1.0\"?><sst><si><t>unclosed-\(rng.nextInt(in: 0...999))"
            let sheet = """
            <?xml version="1.0" encoding="UTF-8"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData><row r="1"><c r="A1" t="s"><v>0</v></c></row></sheetData></worksheet>
            """
            zip.add(name: "xl/sharedStrings.xml", content: Data(brokenSST.utf8))
            zip.add(name: "xl/worksheets/sheet1.xml", content: Data(sheet.utf8))
        }
        do {
            _ = try XlsxReader.read(data: zip.finish())
            return "corrupt/out-of-bounds sharedStrings succeeded instead of throwing"
        } catch {
            return nil
        }
    }

    // 38.9 ReminderScheduler, Archived Alarms, CalendarSyncService, v1 Migration, Schema > 3 & SemVer
    checkProperty("38.9a 归档零闹钟零晨报与 allDayMorning 单日触发", seed: 0x3809_0001, trials: 200) { rng, trial in
        let now = calendar.date(byAdding: .day, value: rng.nextInt(in: -15...15), to: anchorNow)!
        let activeProj = Project(id: rng.nextUUID(), name: "在办案\(trial)", color: .blue, isArchived: false)
        let archivedProj = Project(id: rng.nextUUID(), name: "归档案\(trial)", color: .teal, isArchived: true)

        let dueTime = now.addingTimeInterval(-Double(rng.nextInt(in: 60...7200)))
        let activeAlarmNode = Node(
            id: rng.nextUUID(),
            title: "在办闹钟",
            projectID: activeProj.id,
            kind: .milestone,
            status: .inProgress,
            start: now,
            end: now,
            reminders: [ReminderRule(schedule: .exactDate(dueTime), urgency: .alarm, message: "到期")]
        )
        let archivedAlarmNode = Node(
            id: rng.nextUUID(),
            title: "归档闹钟",
            projectID: archivedProj.id,
            kind: .milestone,
            status: .inProgress,
            start: now,
            end: now,
            reminders: [ReminderRule(schedule: .exactDate(dueTime), urgency: .alarm, message: "归档不应响")]
        )
        let probeOffset = rng.nextInt(in: 1...6)
        let probeEndDay = calendar.date(byAdding: .day, value: probeOffset, to: calendar.startOfDay(for: now))!
        let probeMorningNode = Node(
            id: rng.nextUUID(),
            title: "晨报探针\(trial)",
            projectID: activeProj.id,
            kind: .task,
            status: .notStarted,
            start: calendar.startOfDay(for: now),
            end: probeEndDay,
            reminders: [ReminderRule(schedule: .allDayMorning, urgency: .standard, message: "当天晨报")]
        )
        let archivedMorningNode = Node(
            id: rng.nextUUID(),
            title: "归档晨报\(trial)",
            projectID: archivedProj.id,
            kind: .task,
            status: .notStarted,
            start: probeEndDay,
            end: probeEndDay,
            reminders: [ReminderRule(schedule: .allDayMorning, urgency: .standard, message: "归档晨报")]
        )

        let initData = AppData(
            schemaVersion: AppData.currentSchemaVersion,
            projects: [activeProj, archivedProj],
            nodes: [activeAlarmNode, archivedAlarmNode, probeMorningNode, archivedMorningNode]
        )
        let store = AppStore(
            store: JSONFileStore(fileURL: tmp.appendingPathComponent("p38-9a-\(trial).json")),
            useSeedOnly: true,
            initialDataOverride: initData
        )
        store.evaluateDueAlarms(now: now, playSound: false)
        if store.activeAlarms.contains(where: { $0.nodeID == archivedAlarmNode.id }) {
            return "archived project emitted activeAlarm"
        }
        if !store.activeAlarms.contains(where: { $0.nodeID == activeAlarmNode.id }) {
            return "active project alarm was unexpectedly missing"
        }

        // Archiving active project via either toggleArchiveProject or saveProjectFromEditor must clear alarms
        if trial % 2 == 0 {
            store.toggleArchiveProject(activeProj.id)
        } else {
            let input = ProjectEditorInput(
                name: activeProj.name,
                color: activeProj.color,
                customColorHex: nil,
                caseNumber: nil,
                court: nil,
                parties: [],
                blueprintID: nil,
                folderPath: nil,
                folderBookmarkData: nil,
                isArchived: true
            )
            _ = store.saveProjectFromEditor(existingProjectID: activeProj.id, input: input)
        }
        if !store.activeAlarms.isEmpty {
            return "archiving active project left stale activeAlarms (via \(trial % 2 == 0 ? "toggleArchiveProject" : "saveProjectFromEditor"))"
        }

        // Daily briefing checks
        let entries = ReminderScheduler.dailyBriefingEntries(
            nodes: [activeAlarmNode, archivedAlarmNode, probeMorningNode, archivedMorningNode],
            projects: [activeProj, archivedProj],
            briefingHour: 9,
            briefingMinute: 0,
            now: now,
            calendar: calendar
        )
        for entry in entries {
            if entry.summaries.contains(where: { $0.contains(archivedProj.name) }) {
                return "archived project appeared in daily briefing"
            }
        }
        let probeDays = entries.filter { entry in
            entry.summaries.contains(where: { $0.contains(probeMorningNode.title) })
        }
        if probeDays.count != 1 || !calendar.isDate(probeDays[0].dayStart, inSameDayAs: probeEndDay) {
            return "allDayMorning probe appeared on \(probeDays.count) days instead of only node.end day"
        }
        return nil
    }

    checkProperty("38.9b 日历清空标记、v1 迁移、v5+ 拒绝、视图转移与 SemVer 弱序", seed: 0x3809_0002, trials: 200) { rng, trial in
        // 1. CalendarSyncService.markIdentifierCleared stores .some(nil)
        var changes: [UUID: String?] = [:]
        let clearID = rng.nextUUID()
        if rng.nextBool() { changes[clearID] = "EK-\(trial)" }
        CalendarSyncService.markIdentifierCleared(clearID, in: &changes)
        guard let stored = changes[clearID], stored == nil else {
            return "markIdentifierCleared did not store .some(nil)"
        }

        // 2. v1 JSON with clientName migrates into persons + parties + dependency links
        let pID = rng.nextUUID()
        let n1 = rng.nextUUID()
        let n2 = rng.nextUUID()
        let client = "旧版客户\(trial)有限公司"
        let versionField = rng.nextBool() ? "\"schemaVersion\": 1," : ""
        let v1JSON = """
        {
          \(versionField)
          "projects": [{
            "id": "\(pID.uuidString)",
            "name": "旧版案\(trial)",
            "color": "blue",
            "clientName": "\(client)",
            "partyRole": "plaintiff",
            "partySide": "ours",
            "isArchived": false
          }],
          "nodes": [
            {"id":"\(n1.uuidString)","title":"A","projectID":"\(pID.uuidString)","kind":"task","status":"notStarted","start":"2026-12-01T00:00:00Z","end":"2026-12-02T00:00:00Z"},
            {"id":"\(n2.uuidString)","title":"B","projectID":"\(pID.uuidString)","kind":"task","status":"notStarted","start":"2026-12-03T00:00:00Z","end":"2026-12-04T00:00:00Z","dependencyIDs":["\(n1.uuidString)"]}
          ]
        }
        """
        guard let migrated = try? AppData.decodeWithMeta(from: Data(v1JSON.utf8)) else {
            return "v1 JSON decode failed"
        }
        if migrated.data.schemaVersion != AppData.currentSchemaVersion {
            return "v1 migration did not bump schemaVersion"
        }
        guard let migratedPerson = migrated.data.persons.first(where: { $0.name == client }),
              let migratedProj = migrated.data.projects.first(where: { $0.id == pID }),
              migratedProj.parties.contains(where: { $0.personId == migratedPerson.id }),
              migratedProj.clientName == nil,
              migrated.data.links.contains(where: {
                  $0.sourceNodeID == n1 && $0.targetNodeID == n2 && $0.kind == .dependency
              }) else {
            return "v1 clientName/dependencyIDs migration incomplete"
        }

        // 3. Schema > 4 backup decode throws newerSchemaVersion
        let futureVer = rng.nextInt(in: 5...99)
        let futureJSON = """
        {"schemaVersion":\(futureVer),"projects":[],"nodes":[]}
        """
        do {
            _ = try ExportService.decodeBackupJSON(from: Data(futureJSON.utf8))
            return "v\(futureVer) backup decode succeeded instead of throwing newerSchemaVersion"
        } catch let err as ExportService.BackupImportError {
            if err != .newerSchemaVersion(futureVer) {
                return "wrong BackupImportError: \(err)"
            }
        } catch {
            return "unexpected error for v\(futureVer): \(error)"
        }

        // 4. Random AppView transitions keep lastNonInboxView in AppView.workspaceViews
        var lastNonInboxView = rng.pick(AppView.workspaceViews)
        for _ in 0..<20 {
            let nextView = rng.pick(AppView.allCases)
            if AppView.workspaceViews.contains(nextView) {
                lastNonInboxView = nextView
            }
            if !AppView.workspaceViews.contains(lastNonInboxView) {
                return "lastNonInboxView escaped workspaceViews: \(lastNonInboxView)"
            }
        }

        // 5. UpdateService.isNewerVersion strict weak ordering on random SemVer triples
        func randSemVer() -> String {
            let prefix = rng.nextBool() ? "v" : ""
            let parts = rng.nextInt(in: 2...4)
            let nums = (0..<parts).map { _ in "\(rng.nextInt(in: 0...5))" }.joined(separator: ".")
            let suffix = rng.nextBool(probabilityPercent: 20) ? "-beta" : ""
            return "\(prefix)\(nums)\(suffix)"
        }
        let a = randSemVer()
        let b = randSemVer()
        let c = randSemVer()
        let gt: (String, String) -> Bool = { UpdateService.isNewerVersion($0, than: $1) }
        if gt(a, a) || gt(b, b) || gt(c, c) {
            return "SemVer not irreflexive for (\(a), \(b), \(c))"
        }
        if (gt(a, b) && gt(b, a)) || (gt(b, c) && gt(c, b)) || (gt(a, c) && gt(c, a)) {
            return "SemVer not asymmetric for (\(a), \(b), \(c))"
        }
        if gt(a, b) && gt(b, c) && !gt(a, c) {
            return "SemVer not transitive for \(a) > \(b) > \(c)"
        }
        let eq: (String, String) -> Bool = { !gt($0, $1) && !gt($1, $0) }
        if eq(a, b) && eq(b, c) && !eq(a, c) {
            return "SemVer equivalence not transitive for (\(a), \(b), \(c))"
        }
        return nil
    }

    // 38.10 Wave 4 Performance Equivalence: CalendarDayIndex (DST), Kahn computeLayers, Fast JSON Version Scan
    checkProperty("38.10 CalendarDayIndex DST 等价、Kahn 分层等价与顶层 schemaVersion 扫描防误导", seed: 0x3810_0001, trials: 100) { rng, trial in
        // 1. CalendarDayIndex exactness across DST & non-DST timezones
        let tzIDs = ["Asia/Shanghai", "America/Los_Angeles", "Europe/London", "America/Sao_Paulo", "UTC"]
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: tzIDs[trial % tzIDs.count])!
        let origin = cal.date(from: DateComponents(year: 2020, month: 1, day: 6))!
        let spanMax = cal.date(from: DateComponents(year: 2030, month: 12, day: 31))!
        let dayIndex = CalendarDayIndex(calendar: cal, origin: origin, spanMin: origin, spanMax: spanMax)
        for _ in 0..<25 {
            let randomSec = Double(rng.nextInt(in: 0...(10 * 365 * 86_400)))
            let sample = origin.addingTimeInterval(randomSec)
            let expectedDays = cal.dateComponents([.day], from: origin, to: cal.startOfDay(for: sample)).day ?? 0
            let actualDays = dayIndex.dayOffset(for: sample)
            if actualDays != expectedDays {
                return "CalendarDayIndex dayOffset mismatch in \(cal.timeZone.identifier): got \(actualDays), want \(expectedDays)"
            }
            let expectedComps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: sample)
            let actualDT = dayIndex.localDateTime(for: sample)
            if actualDT.year != expectedComps.year || actualDT.month != expectedComps.month
                || actualDT.day != expectedComps.day || actualDT.hour != expectedComps.hour
                || actualDT.minute != expectedComps.minute {
                return "CalendarDayIndex localDateTime mismatch in \(cal.timeZone.identifier)"
            }
            let expectedCivil = cal.dateComponents([.year, .month, .day], from: cal.date(byAdding: .day, value: expectedDays, to: origin)!)
            let actualCivil = dayIndex.civilDate(dayOffset: actualDays)
            if actualCivil.year != expectedCivil.year || actualCivil.month != expectedCivil.month || actualCivil.day != expectedCivil.day {
                return "CalendarDayIndex civilDate mismatch"
            }
        }

        // 2. NetworkLayout.computeLayers Kahn O(V+E) vs Bellman-Ford reference on random DAGs
        let projID = rng.nextUUID()
        let nodeCount = rng.nextInt(in: 6...24)
        var dagNodes: [Node] = []
        for i in 0..<nodeCount {
            let parentID: UUID? = (i > 0 && rng.nextBool(probabilityPercent: 30))
                ? dagNodes[rng.nextInt(in: 0...(i - 1))].id
                : nil
            dagNodes.append(Node(
                id: rng.nextUUID(),
                title: "N\(i)",
                projectID: projID,
                kind: .task,
                status: .notStarted,
                start: origin,
                end: origin,
                parentID: parentID
            ))
        }
        var dagLinks: [NodeLink] = []
        for i in 0..<nodeCount {
            for j in (i + 1)..<nodeCount where rng.nextBool(probabilityPercent: 20) {
                dagLinks.append(NodeLink(
                    sourceNodeID: dagNodes[i].id,
                    targetNodeID: dagNodes[j].id,
                    kind: rng.nextBool(probabilityPercent: 75) ? .dependency : .reference
                ))
            }
        }
        // Reference Bellman-Ford
        let ids = Set(dagNodes.map(\.id))
        var refLayer = Dictionary(uniqueKeysWithValues: dagNodes.map { ($0.id, 0) })
        let depsByTarget = Dictionary(
            grouping: dagLinks.filter { $0.kind == .dependency && ids.contains($0.sourceNodeID) && ids.contains($0.targetNodeID) },
            by: \.targetNodeID
        ).mapValues { $0.map(\.sourceNodeID) }
        for _ in 0..<nodeCount {
            var changed = false
            for n in dagNodes {
                var preds = depsByTarget[n.id] ?? []
                if let p = n.parentID, ids.contains(p) { preds.append(p) }
                for pre in preds {
                    let want = (refLayer[pre] ?? 0) + 1
                    if want > (refLayer[n.id] ?? 0) {
                        refLayer[n.id] = want
                        changed = true
                    }
                }
            }
            if !changed { break }
        }
        let kahnLayer = NetworkLayout.computeLayers(nodes: dagNodes, links: dagLinks)
        if kahnLayer != refLayer {
            return "computeLayers Kahn mismatch vs Bellman-Ford reference"
        }

        // Cycle safety: adding back-edges must never explode layers past nodeCount
        var cyclicLinks = dagLinks
        if nodeCount >= 3 {
            cyclicLinks.append(NodeLink(sourceNodeID: dagNodes[nodeCount - 1].id, targetNodeID: dagNodes[0].id, kind: .dependency))
        }
        let cyclicLayers = NetworkLayout.computeLayers(nodes: dagNodes, links: cyclicLinks)
        if cyclicLayers.count != nodeCount || cyclicLayers.values.contains(where: { $0 < 0 || $0 >= nodeCount }) {
            return "computeLayers cyclic graph exploded layers"
        }

        // 3. Fast schemaVersion scan immune to decoy `"schemaVersion": 99` inside notes on v1 JSON
        let pid = rng.nextUUID()
        let nid = rng.nextUUID()
        let decoyV1 = """
        {
          "projects": [{"id":"\(pid.uuidString)","name":"P","color":"blue","isArchived":false}],
          "nodes": [{"id":"\(nid.uuidString)","title":"T","projectID":"\(pid.uuidString)","kind":"task","status":"notStarted","start":"2026-12-01T00:00:00Z","end":"2026-12-02T00:00:00Z","notes":"decoy \\"schemaVersion\\": 99 inside notes"}],
          "schemaVersion": 1
        }
        """
        guard let decV1 = try? AppData.decodeWithMeta(from: Data(decoyV1.utf8)),
              decV1.sourceVersion == 1,
              decV1.data.schemaVersion == AppData.currentSchemaVersion else {
            return "fastScanTopLevelSchemaVersion misled by decoy notes in v1 JSON"
        }
        return nil
    }
}

// MARK: - Section 39: v0.5 CaseModel, v3->v4 Migration, Soft Lawyer Hint & Installments

@MainActor
func runSection39CaseModelChecks(tmp: URL, calendar: Calendar, anchorNow: Date) {
    // 39.1 ProceedingStage.infer & ClosureMethod.infer across all Chinese stage variants
    let stageSamples: [(String, ProceedingStage)] = [
        ("诉前保全", .preLitigationPreservation),
        ("诉前财产保全", .preLitigationPreservation),
        ("财产保全", .preLitigationPreservation),
        ("诉前调", .preLitigationMediation),
        ("诉前调解", .preLitigationMediation),
        ("诉调对接", .preLitigationMediation),
        ("一审", .firstInstance),
        ("一审（调解履行中）", .firstInstance),
        ("起诉立案", .firstInstance),
        ("二审", .secondInstance),
        ("上诉中", .secondInstance),
        ("再审", .retrial),
        ("发回重审", .retrial),
        ("仲裁", .arbitration),
        ("商事仲裁", .arbitration),
        ("劳动仲裁", .laborArbitration),
        ("劳动争议仲裁", .laborArbitration),
        ("首次执行", .firstExecution),
        ("强制执行", .firstExecution),
        ("终本", .firstExecution),
        ("恢复执行", .resumedExecution),
        ("二次执行", .resumedExecution),
        ("恢复/二次执行", .resumedExecution),
        ("执行异议", .executionObjection),
        ("执行异议之诉", .executionObjection),
        ("破产", .bankruptcyClaim),
        ("破产债权申报", .bankruptcyClaim),
        ("债权申报", .bankruptcyClaim),
        ("信访", .petitionOrOther),
        ("律师函", .petitionOrOther),
        ("其他", .petitionOrOther),
        ("(2025)苏0506执恢12号", .resumedExecution),
        ("(2025)苏0506执异8号", .executionObjection),
        ("(2025)苏0506财保3号", .preLitigationPreservation),
        ("(2025)苏05民终88号", .secondInstance),
        ("(2025)苏0506民初99号", .firstInstance),
    ]
    check("39.1a ProceedingStage.infer 精确覆盖全部 36 种中文阶段与案号变体",
          stageSamples.allSatisfy { ProceedingStage.infer(from: $0.0) == $0.1 })

    check("39.1b ClosureMethod.infer 覆盖判决/调解/撤诉/终本/裁决/其他及纯日期 nil",
          ClosureMethod.infer(from: "一审判决生效") == .judgment
          && ClosureMethod.infer(from: "2025/05/01调解结案") == .mediation
          && ClosureMethod.infer(from: "2025/10/31撤诉（后续可能还会起诉）") == .withdrawal
          && ClosureMethod.infer(from: "终本结案") == .terminated
          && ClosureMethod.infer(from: "仲裁裁决") == .award
          && ClosureMethod.infer(from: "裁定驳回") == .other
          && ClosureMethod.infer(from: "2025-10-31") == nil
          && ClosureMethod.infer(from: "/") == nil)

    // 39.2 v3 -> v4 自动迁移（保留台账字段、剥离注销标记、跳过 "/" 律师占位、联系人/律师去重、清除遗留 customFields）
    let v3Proj1ID = UUID()
    let v3Proj2ID = UUID()
    let v3Proj3ID = UUID()
    let v3PartyID = UUID()
    let v3JSON = """
    {
      "schemaVersion": 3,
      "workspaceTemplate": "legal",
      "persons": [
        {"id": "\(v3PartyID.uuidString)", "name": "张伟", "kind": "natural"}
      ],
      "projects": [
        {
          "id": "\(v3Proj1ID.uuidString)",
          "name": "福斯建工纠纷案",
          "color": "blue",
          "caseNumber": "(2025)苏0506民初123号\\n(2025)苏0506执456号",
          "court": "吴中法院\\n吴中法院执行局",
          "isArchived": true,
          "parties": [{"personId": "\(v3PartyID.uuidString)", "role": "plaintiff", "side": "ours"}],
          "customFields": {
            "ledger.archiveNumber": "202503001",
            "ledger.registrationUnit": "三分公司（注销）",
            "ledger.registrationDate": "2025-03-06",
            "ledger.caseStage": "一审\\n强制执行",
            "ledger.closedDate": "2025/10/31撤诉（后续可能还会起诉）",
            "ledger.causeOfAction": "建设工程施工合同纠纷",
            "ledger.caseSummary": "项目：福斯流体工程\\n一审及执行概要",
            "ledger.extraNote": "重点关注质保金",
            "ledger.projectContact": "张伟 13812345678",
            "ledger.lawyerContact": "江苏金禾律师事务所 倪立15051438337",
            "ledger.sheetName": "诉讼登记"
          }
        },
        {
          "id": "\(v3Proj2ID.uuidString)",
          "name": "履行监控案",
          "color": "teal",
          "caseNumber": "(2025)苏0506民初888号",
          "court": "园区法院",
          "isArchived": false,
          "parties": [],
          "customFields": {
            "ledger.archiveNumber": "202504002",
            "ledger.registrationUnit": "二分公司",
            "ledger.caseStage": "一审（调解履行中）",
            "ledger.projectContact": "张伟",
            "ledger.lawyerContact": "/"
          }
        },
        {
          "id": "\(v3Proj3ID.uuidString)",
          "name": "破产保留键测试案",
          "color": "orange",
          "isArchived": false,
          "parties": [],
          "customFields": {
            "ledger.archiveNumber": "202505003",
            "ledger.caseStage": "破产债权申报",
            "ledger.lawyerContact": "倪立 15051438337",
            "ledger.sheetName": "破产案件登记",
            "custom.tag": "keep-me"
          }
        }
      ],
      "nodes": [],
      "links": [],
      "triggeredAlerts": []
    }
    """
    let v3Decoded = try! AppData.decodeWithMeta(from: Data(v3JSON.utf8))
    let v4Data = v3Decoded.data
    let p1 = v4Data.projects.first { $0.id == v3Proj1ID }!
    let p2 = v4Data.projects.first { $0.id == v3Proj2ID }!
    let p3 = v4Data.projects.first { $0.id == v3Proj3ID }!

    check("39.2a v3→v4 迁移版本号升级并保留所有一等字段与注销标记",
          v3Decoded.sourceVersion == 3
          && v4Data.schemaVersion == 4
          && p1.archiveNumber == "202503001"
          && p1.registrationUnit == "三分公司"
          && p1.registrationUnitClosed == true
          && p1.ledgerRegistrationUnit == "三分公司（注销）"
          && p1.ledgerRegistrationDate == "2025-03-06"
          && p1.businessProject == "福斯流体工程"
          && p1.causeOfAction == "建设工程施工合同纠纷"
          && p1.caseSummary == "项目：福斯流体工程\n一审及执行概要"
          && p1.extraNote == "重点关注质保金"
          && p1.caseStatus == .closed
          && p1.isArchived == true
          && p1.customFields == nil)

    check("39.2b v3→v4 多行阶段/案号/法院合成多审级并解析结案方式",
          p1.proceedings.count == 2
          && p1.proceedings[0].stage == .firstInstance
          && p1.proceedings[0].caseNumber == "(2025)苏0506民初123号"
          && p1.proceedings[0].court == "吴中法院"
          && p1.proceedings[1].stage == .firstExecution
          && p1.proceedings[1].caseNumber == "(2025)苏0506执456号"
          && p1.proceedings[1].court == "吴中法院执行局"
          && p1.proceedings[1].closureMethod == .withdrawal
          && p1.proceedings[1].closedDate != nil
          && p1.currentProceedingID == p1.proceedings[1].id
          && p1.ledgerClosedDate == "2025/10/31撤诉（后续可能还会起诉）")

    let migratedContacts = v4Data.persons.filter { $0.kind == .internalContact }
    let migratedLawyers = v4Data.persons.filter { $0.kind == .lawyer }
    check("39.2c 跳过 \"/\" 律师占位符，联系人与律师按 (name, kind) 跨案去重并识别履行监控中",
          p2.caseStatus == .monitoring
          && !p2.isArchived
          && migratedContacts.count == 1
          && migratedContacts[0].name == "张伟"
          && migratedContacts[0].phone == "13812345678"
          && migratedLawyers.count == 1
          && migratedLawyers[0].name == "倪立"
          && migratedLawyers[0].phone == "15051438337"
          && migratedLawyers[0].lawFirm == "江苏金禾律师事务所"
          && !v4Data.persons.contains { $0.name == "/" }
          && p1.handlers.count == 2
          && p2.handlers.count == 1
          && p2.handlers[0].role == .internalContact
          && p2.handlers[0].personId == migratedContacts[0].id
          && p3.handlers.count == 1
          && p3.handlers[0].role == .ourLawyer
          && p3.handlers[0].personId == migratedLawyers[0].id
          && p2.customFields == nil
          && p3.customFields == ["ledger.sheetName": "破产案件登记", "custom.tag": "keep-me"])

    let isoEncoder = JSONEncoder()
    isoEncoder.dateEncodingStrategy = .iso8601
    let reEncodedV4 = try! isoEncoder.encode(v4Data)
    let reDecodedV4 = try! AppData.decodeWithMeta(from: reEncodedV4)
    check("39.2d v4 往返编码解码幂等且保持 schemaVersion == 4",
          reDecodedV4.sourceVersion == 4
          && reDecodedV4.data == v4Data)

    // 39.3 ArchiveNumberGenerator & AppStore 档案号唯一性强制
    let dec2026 = makeDate(2026, 12, 12, calendar: calendar)
    check("39.3a ArchiveNumberGenerator 生成 YYYYMMNNN 且填补最小空缺",
          ArchiveNumberGenerator.nextArchiveNumber(existing: [], now: dec2026, calendar: calendar) == "202612001"
          && ArchiveNumberGenerator.nextArchiveNumber(existing: ["202612001", "202612003"], now: dec2026, calendar: calendar) == "202612002"
          && ArchiveNumberGenerator.nextArchiveNumber(existing: ["202612001", "202612002", "202611001"], now: dec2026, calendar: calendar) == "202612003")

    let s39Store = AppStore(
        store: JSONFileStore(fileURL: tmp.appendingPathComponent("s39.json")),
        useSeedOnly: true,
        initialDataOverride: AppData.empty(template: .legal)
    )
    let createdA = s39Store.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "档案测试案A",
            color: .blue,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false
        ),
        archiveNumber: "202612001",
        caseStatus: .monitoring,
        businessProject: "重点园区工程",
        causeOfAction: "建设工程施工合同纠纷",
        riskHighlights: ["涉案金额超千万", "  "],
        proceedings: [
            CaseProceeding(stage: .preLitigationPreservation, caseNumber: "(2026)苏05财保1号", court: "苏州中院"),
            CaseProceeding(stage: .firstInstance, caseNumber: "(2026)苏05民初2号", court: "苏州工业园区法院"),
        ],
        financials: CaseFinancials(claimAmount: 15_000_000, frozenAmount: -100, direction: .receivable, attorneyFeeNote: "  风险代理  ")
    )
    let undoCountAfterA = s39Store.undoStack.count
    let rejectedDup = s39Store.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "重复档案案B",
            color: .teal,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false
        ),
        archiveNumber: "202612001"
    )
    check("39.3b saveProjectFromEditor 强制档案号唯一、同步投影并清洗财务与风险提示",
          createdA != nil
          && createdA?.archiveNumber == "202612001"
          && createdA?.caseStatus == .monitoring
          && createdA?.isArchived == false
          && createdA?.caseNumber == "(2026)苏05民初2号"
          && createdA?.court == "苏州工业园区法院"
          && createdA?.allCaseNumbers == ["(2026)苏05财保1号", "(2026)苏05民初2号"]
          && createdA?.allCourts == ["苏州中院", "苏州工业园区法院"]
          && createdA?.riskHighlights == ["涉案金额超千万"]
          && createdA?.financials?.claimAmount == 15_000_000
          && createdA?.financials?.frozenAmount == nil
          && createdA?.financials?.attorneyFeeNote == "风险代理"
          && s39Store.nextArchiveNumber(now: dec2026, calendar: calendar) == "202612002"
          && !s39Store.isArchiveNumberAvailable("202612001")
          && s39Store.isArchiveNumberAvailable("202612001", excludingProjectID: createdA?.id)
          && rejectedDup == nil
          && s39Store.undoStack.count == undoCountAfterA
          && s39Store.data.projects.count == 1)

    // 39.4 InstallmentPlanGenerator（闰年 / 非闰年 2 月 28/29 钳位与单帧撤销）
    let nonLeapNodes = InstallmentPlanGenerator.generateNodes(
        projectID: createdA!.id,
        proceedingID: createdA!.currentProceedingID,
        titlePrefix: "调解分期",
        firstDueDate: makeDate(2026, 1, 31, calendar: calendar),
        periodCount: 4,
        dayOfMonth: 31,
        amountPerPeriod: 500_000,
        direction: .receivable,
        calendar: calendar
    )
    let nonLeapYMDs = nonLeapNodes.map { XlsxReader.formatDateYMD($0.start, calendar: calendar) }
    let leapNodes = InstallmentPlanGenerator.generateNodes(
        projectID: createdA!.id,
        titlePrefix: "闰年分期",
        firstDueDate: makeDate(2024, 1, 31, calendar: calendar),
        periodCount: 3,
        dayOfMonth: 31,
        amountPerPeriod: 200_000,
        direction: .payable,
        calendar: calendar
    )
    let leapYMDs = leapNodes.map { XlsxReader.formatDateYMD($0.start, calendar: calendar) }
    let clampedMin = InstallmentPlanGenerator.generateNodes(
        projectID: createdA!.id,
        titlePrefix: "",
        firstDueDate: makeDate(2026, 2, 1, calendar: calendar),
        periodCount: 0,
        dayOfMonth: 99,
        amountPerPeriod: -50,
        direction: .receivable,
        calendar: calendar
    )
    let clampedMax = InstallmentPlanGenerator.generateNodes(
        projectID: createdA!.id,
        titlePrefix: "上限",
        firstDueDate: makeDate(2026, 1, 1, calendar: calendar),
        periodCount: 999,
        dayOfMonth: 15,
        amountPerPeriod: 100,
        direction: .receivable,
        calendar: calendar
    )
    check("39.4a InstallmentPlanGenerator 月末/闰年安全钳位、期数 1...120 与字段完备",
          nonLeapYMDs == ["2026-01-31", "2026-02-28", "2026-03-31", "2026-04-30"]
          && leapYMDs == ["2024-01-31", "2024-02-29", "2024-03-31"]
          && nonLeapNodes.allSatisfy {
              $0.kind == .milestone && !$0.includesTime && $0.amount == 500_000
                  && $0.paymentDirection == .receivable
                  && $0.proceedingID == createdA!.currentProceedingID
                  && $0.deadlineKind == .statutory
          }
          && clampedMin.count == 1
          && clampedMin[0].amount == nil
          && XlsxReader.formatDateYMD(clampedMin[0].start, calendar: calendar) == "2026-02-28"
          && clampedMax.count == 120)

    let undoBeforeInstallment = s39Store.undoStack.count
    let addedInstallments = s39Store.generateInstallmentNodes(
        projectID: createdA!.id,
        proceedingID: createdA!.currentProceedingID,
        titlePrefix: "执行和解分期",
        firstDueDate: makeDate(2026, 1, 31, calendar: calendar),
        periodCount: 3,
        dayOfMonth: 31,
        amountPerPeriod: 300_000,
        direction: .receivable,
        calendar: calendar
    )
    let countAfterInstallment = s39Store.data.nodes.count
    s39Store.undo()
    check("39.4b AppStore.generateInstallmentNodes 单帧撤销原子回滚",
          addedInstallments.count == 3
          && countAfterInstallment == 3
          && s39Store.undoStack.count == undoBeforeInstallment
          && s39Store.data.nodes.isEmpty)

    // 39.5 CaseLifecycleStatus 三态同步与切换
    s39Store.toggleArchiveProject(createdA!.id)
    let afterArchive = s39Store.project(with: createdA!.id)!
    s39Store.toggleArchiveProject(createdA!.id)
    let afterUnarchive = s39Store.project(with: createdA!.id)!
    check("39.5 CaseLifecycleStatus 与 isArchived 三态同步及 toggleArchiveProject",
          afterArchive.caseStatus == .closed
          && afterArchive.isArchived == true
          && afterUnarchive.caseStatus == .active
          && afterUnarchive.isArchived == false)

    // 39.6 对方律师曾代理我方软提示 vs 当事人核心冲突隔离、图谱展示与删人清理
    let lawyer = s39Store.addPerson(
        name: "陈律师",
        kind: .lawyer,
        phone: "13900008888",
        lawFirm: "金杜律师事务所",
        aliases: ["陈大状", "老陈"]
    )
    let internalContact = s39Store.addPerson(
        name: "周经理",
        kind: .internalContact,
        phone: "13700009999"
    )
    let casePriorOurs = s39Store.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "历史我方代理案",
            color: .purple,
            customColorHex: nil,
            caseNumber: "(2024)苏05民初10号",
            court: "苏州法院",
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: true
        ),
        caseStatus: .closed,
        handlers: [
            CaseHandlerReference(personId: lawyer.id, role: .ourLawyer),
            CaseHandlerReference(personId: internalContact.id, role: .internalContact),
        ]
    )!
    let caseNowOpposing = s39Store.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "当前对方代理案",
            color: .orange,
            customColorHex: nil,
            caseNumber: "(2026)苏05民初20号",
            court: "苏州法院",
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false
        ),
        handlers: [
            CaseHandlerReference(personId: lawyer.id, role: .opposingLawyer),
            CaseHandlerReference(personId: internalContact.id, role: .internalContact),
        ]
    )!

    let allConflicts = s39Store.interestConflicts(includeArchived: true)
    let lawyerHints = allConflicts.filter { $0.kind == .opposingLawyerPriorOurs }
    let corePartyConflicts = allConflicts.filter { !$0.isSoftHint }
    let activeOnlyConflicts = s39Store.interestConflicts(includeArchived: false)

    let draftAsOpposing = s39Store.interestConflictsForDraft(
        projectID: nil,
        draftParties: [],
        draftHandlers: [CaseHandlerReference(personId: lawyer.id, role: .opposingLawyer)],
        draftName: "新草稿案"
    )
    let draftAsOurs = s39Store.interestConflictsForDraft(
        projectID: nil,
        draftParties: [],
        draftHandlers: [CaseHandlerReference(personId: lawyer.id, role: .ourLawyer)],
        draftName: "新草稿案2"
    )

    check("39.6a 对方律师曾代理我方触发软提示且不污染核心当事人冲突，双向草稿预检对称",
          lawyerHints.count == 1
          && lawyerHints[0].isSoftHint
          && lawyerHints[0].ourProjectID == casePriorOurs.id
          && lawyerHints[0].opposingProjectID == caseNowOpposing.id
          && lawyerHints[0].involvesArchivedProject == true
          && corePartyConflicts.isEmpty
          && activeOnlyConflicts.isEmpty
          && draftAsOpposing.count == 1
          && draftAsOpposing[0].kind == .opposingLawyerPriorOurs
          && draftAsOpposing[0].ourProjectID == casePriorOurs.id
          && draftAsOurs.count == 1
          && draftAsOurs[0].kind == .opposingLawyerPriorOurs
          && draftAsOurs[0].opposingProjectID == caseNowOpposing.id)

    let lawyerSubgraph = RelationGraphEngine.extract(
        query: RelationQuery(focus: .person(lawyer.id), maxHops: 2, includeArchived: true),
        data: s39Store.data,
        now: anchorNow
    )
    let projectSubgraph = RelationGraphEngine.extract(
        query: RelationQuery(focus: .project(caseNowOpposing.id), maxHops: 2, includeArchived: true),
        data: s39Store.data,
        now: anchorNow
    )
    let directLawyerEdges = lawyerSubgraph.edges.filter {
        $0.sourceID == lawyer.id || $0.targetID == lawyer.id
    }
    check("39.6b 关系图谱人员视角展示经办角色且不高亮为当事人冲突；案件视角无红冲突边",
          directLawyerEdges.count == 2
          && Set(directLawyerEdges.map(\.label)) == ["我方代理律师", "对方代理律师"]
          && lawyerSubgraph.edges.count == 4
          && lawyerSubgraph.edges.allSatisfy { !$0.isConflictHighlight }
          && !projectSubgraph.edges.contains(where: { $0.isConflictHighlight || $0.kind == .conflict })
          && s39Store.referenceCount(forPerson: lawyer.id) == 2
          && s39Store.handlerParticipations(forPerson: lawyer.id).count == 2)

    // 39.7 Person.matches、业务项目筛选与 v4 全局检索覆盖
    check("39.7a Person.matches 与 v4 检索命中别名、律所、业务项目、多审级案号、风险提示与经办人",
          lawyer.matches(query: "金杜")
          && lawyer.matches(query: "陈大状")
          && lawyer.matches(query: "8888")
          && !lawyer.matches(query: "不存在关键词")
          && s39Store.availableBusinessProjects().first?.name == "重点园区工程"
          && RelationGraphEngine.searchPersons(query: "陈大状", data: s39Store.data).first?.personID == lawyer.id
          && RelationGraphEngine.searchPersons(query: "金杜", data: s39Store.data).first?.personID == lawyer.id
          && RelationGraphEngine.search(query: "重点园区工程", data: s39Store.data, includeArchived: true).contains { $0.focus == .project(createdA!.id) }
          && RelationGraphEngine.search(query: "苏05财保1号", data: s39Store.data, includeArchived: true).contains { $0.focus == .project(createdA!.id) }
          && RelationGraphEngine.search(query: "涉案金额超千万", data: s39Store.data, includeArchived: true).contains { $0.focus == .project(createdA!.id) }
          && RelationGraphEngine.search(query: "陈大状", data: s39Store.data, includeArchived: true).contains { $0.focus == .project(caseNowOpposing.id) })

    s39Store.caseFilter = SidebarCaseFilter(businessProject: "重点园区工程")
    check("39.7b SidebarCaseFilter.businessProject 精确筛选并计入 summaryParts",
          s39Store.caseFilter.hasFilterCriteria
          && s39Store.caseFilter.summaryParts.contains("重点园区工程")
          && s39Store.scopedProjects.map(\.id) == [createdA!.id])
    s39Store.resetCaseFilter()

    s39Store.deletePerson(id: lawyer.id)
    check("39.7c deletePerson 级联清除所有案件的 handlers 引用",
          s39Store.person(id: lawyer.id) == nil
          && s39Store.data.projects.allSatisfy { !$0.handlers.contains { $0.personId == lawyer.id } }
          && s39Store.referenceCount(forPerson: lawyer.id) == 0)

    // 39.8 属性测试：AppData.sanitized() v4 不变量 + 幂等性 + detectForDraft 含 handlers 严格等价
    checkProperty("39.8a AppData.sanitized() v4 档案号唯一/审级/金额/经办人不变量与幂等性", seed: 0x3908_0001, trials: 200) { rng, _ in
        let personPool = (0..<rng.nextInt(in: 2...5)).map { idx in
            Person(
                id: rng.nextUUID(),
                name: "P\(idx)",
                kind: rng.pick(PersonKind.allCases),
                lawFirm: rng.nextBool() ? "  某律所  " : "   ",
                aliases: [" 别名\(idx) ", "别名\(idx)", "  "]
            )
        }
        let danglingPersonID = rng.nextUUID()
        let archivePool = ["202612001", " 202612001 ", "202612001-2", "   ", "202612002"]

        var projects: [Project] = []
        var allProcIDsByProj: [UUID: [UUID]] = [:]
        for pIdx in 0..<rng.nextInt(in: 2...6) {
            let pid = rng.nextUUID()
            let dupProcID = rng.nextUUID()
            var procs: [CaseProceeding] = []
            for k in 0..<rng.nextInt(in: 0...4) {
                let procID = (k == 1 && rng.nextBool()) ? dupProcID : rng.nextUUID()
                procs.append(CaseProceeding(
                    id: procID,
                    stage: rng.pick(ProceedingStage.allCases),
                    filingDate: rng.nextBool(probabilityPercent: 20) ? Date(timeIntervalSinceReferenceDate: .nan) : anchorNow,
                    closedDate: rng.nextBool(probabilityPercent: 20) ? Date(timeIntervalSinceReferenceDate: .infinity) : nil
                ))
            }
            allProcIDsByProj[pid] = procs.map(\.id)
            var handlers: [CaseHandlerReference] = []
            for _ in 0..<rng.nextInt(in: 0...5) {
                let targetPersonID = rng.nextBool(probabilityPercent: 25) ? danglingPersonID : rng.pick(personPool).id
                handlers.append(CaseHandlerReference(personId: targetPersonID, role: rng.pick(CaseHandlerRole.allCases)))
            }
            let status = rng.pick(CaseLifecycleStatus.allCases)
            var proj = Project(
                id: pid,
                name: "案\(pIdx)",
                color: .blue,
                archiveNumber: rng.nextBool() ? rng.pick(archivePool) : nil,
                caseStatus: status,
                riskHighlights: [" 风险 ", "   "],
                proceedings: procs,
                currentProceedingID: rng.nextBool() ? rng.nextUUID() : procs.first?.id,
                financials: CaseFinancials(
                    claimAmount: rng.pick([-100.0, Double.nan, Double.infinity, 0.0, 5000.0]),
                    frozenAmount: rng.pick([-1.0, Double.nan, 100.0]),
                    direction: rng.nextBool() ? .receivable : nil,
                    fulfilledAmount: rng.pick([-5.0, 200.0]),
                    attorneyFeeNote: rng.nextBool() ? "  " : " 费率5% "
                ),
                handlers: handlers
            )
            // 故意破坏 isArchived 与 caseStatus 同步，校验 sanitized 修复
            if rng.nextBool() {
                proj.caseStatus = status
            }
            projects.append(proj)
        }

        var nodes: [Node] = []
        for nIdx in 0..<rng.nextInt(in: 2...8) {
            let proj = rng.pick(projects)
            let procID: UUID? = rng.nextBool() ? rng.nextUUID() : allProcIDsByProj[proj.id]?.first
            nodes.append(Node(
                id: rng.nextUUID(),
                title: "N\(nIdx)",
                projectID: proj.id,
                kind: .milestone,
                status: .notStarted,
                start: anchorNow,
                end: anchorNow,
                proceedingID: procID,
                amount: rng.pick([-10.0, Double.nan, Double.infinity, 0.0, 1234.5])
            ))
        }

        let raw = AppData(
            schemaVersion: AppData.currentSchemaVersion,
            projects: projects,
            nodes: nodes,
            persons: personPool
        )
        let clean = raw.sanitized()
        if let err = p38ValidateSanitizedData(clean) { return err }

        // 检查全部 v4 不变量
        let archives = clean.projects.compactMap(\.archiveNumber)
        if Set(archives).count != archives.count {
            return "duplicate archiveNumber after sanitized: \(archives)"
        }
        if archives.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines) != $0 || $0.isEmpty }) {
            return "untrimmed or empty archiveNumber after sanitized"
        }
        let validPersonIDs = Set(clean.persons.map(\.id))
        var procIDsByProj: [UUID: Set<UUID>] = [:]
        for p in clean.projects {
            if p.isArchived != (p.caseStatus == .closed) {
                return "isArchived/caseStatus desync: \(p.isArchived) vs \(p.caseStatus)"
            }
            let pIDs = Set(p.proceedings.map(\.id))
            if pIDs.count != p.proceedings.count { return "duplicate proceeding ID" }
            procIDsByProj[p.id] = pIDs
            if let cur = p.currentProceedingID, !pIDs.contains(cur) {
                return "dangling currentProceedingID"
            }
            if !p.proceedings.isEmpty && p.currentProceedingID == nil {
                return "missing currentProceedingID with non-empty proceedings"
            }
            if let fin = p.financials {
                if fin.isEmpty { return "empty CaseFinancials not collapsed to nil" }
                for val in [fin.claimAmount, fin.frozenAmount, fin.fulfilledAmount].compactMap({ $0 }) {
                    if !val.isFinite || val < 0 { return "invalid financial amount: \(val)" }
                }
            }
            struct HK: Hashable { let id: UUID; let role: CaseHandlerRole }
            var seenHK: Set<HK> = []
            for h in p.handlers {
                if !validPersonIDs.contains(h.personId) { return "dangling handler personId" }
                if !seenHK.insert(HK(id: h.personId, role: h.role)).inserted { return "duplicate handler (personId, role)" }
            }
        }
        for n in clean.nodes {
            if let amount = n.amount, (!amount.isFinite || amount < 0) {
                return "invalid node.amount after sanitized: \(amount)"
            }
            if let pid = n.proceedingID, procIDsByProj[n.projectID]?.contains(pid) != true {
                return "dangling node.proceedingID after sanitized"
            }
        }
        if clean.sanitized() != clean {
            return "v4 sanitized() is not idempotent"
        }
        return nil
    }

    checkProperty("39.8b detectForDraft 含 draftHandlers 与全库 detect 严格等价", seed: 0x3908_0002, trials: 150) { rng, _ in
        let persons = (0..<rng.nextInt(in: 3...7)).map {
            Person(id: rng.nextUUID(), name: "律\($0)", kind: rng.pick(PersonKind.allCases))
        }
        let roles: [PartyRole?] = [.plaintiff, .defendant, nil]
        let sides: [PartySide?] = [.ours, .opposing, .other, nil]
        let projects: [Project] = (0..<rng.nextInt(in: 3...7)).map { idx in
            var parties: [PartyReference] = []
            var handlers: [CaseHandlerReference] = []
            for _ in 0..<rng.nextInt(in: 0...3) {
                parties.append(PartyReference(personId: rng.pick(persons).id, role: rng.pick(roles), side: rng.pick(sides)))
            }
            for _ in 0..<rng.nextInt(in: 0...3) {
                handlers.append(CaseHandlerReference(personId: rng.pick(persons).id, role: rng.pick(CaseHandlerRole.allCases)))
            }
            return Project(
                id: rng.nextUUID(),
                name: "案\(idx)",
                color: .blue,
                parties: parties,
                isArchived: rng.nextBool(probabilityPercent: 30),
                handlers: handlers
            )
        }
        let data = AppData(schemaVersion: AppData.currentSchemaVersion, projects: projects, nodes: [], persons: persons)
        let target = rng.pick(projects)
        let draftParties = (0..<rng.nextInt(in: 0...3)).map { _ in
            PartyReference(personId: rng.pick(persons).id, role: rng.pick(roles), side: rng.pick(sides))
        }
        let draftHandlers = (0..<rng.nextInt(in: 0...3)).map { _ in
            CaseHandlerReference(personId: rng.pick(persons).id, role: rng.pick(CaseHandlerRole.allCases))
        }
        var working = data
        if let idx = working.projects.firstIndex(where: { $0.id == target.id }) {
            working.projects[idx].parties = draftParties
            working.projects[idx].handlers = draftHandlers
        }
        let expected = InterestConflictEngine.detect(in: working, includeArchived: true)
            .filter { $0.ourProjectID == target.id || $0.opposingProjectID == target.id }
        let actual = InterestConflictEngine.detectForDraft(
            projectID: target.id,
            draftParties: draftParties,
            draftHandlers: draftHandlers,
            in: data
        )
        if actual != expected {
            return "detectForDraft(handlers) mismatch: expected \(expected.count), got \(actual.count)"
        }
        return nil
    }
}

// MARK: - Section 40: v0.5 Wave B Red-Text Extraction, Legacy Migration & 4-Sheet Standard Exporter

@MainActor
private func runSection40WaveBChecks(tmp: URL, calendar: Calendar, anchorNow: Date) {
    // 40.1 合成红字提取（sharedStrings ARGB/RGB + inlineStr + 忽略单元格填充色）与真实台账 7 行红字校验
    var syntheticZip = ZipArchiveBuilder()
    let syntheticContentTypes = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/><Override PartName="/xl/sharedStrings.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/></Types>
    """
    let syntheticRootRels = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>
    """
    let syntheticWorkbook = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="测试" sheetId="1" r:id="rId1"/></sheets></workbook>
    """
    let syntheticWorkbookRels = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/sharedStrings" Target="sharedStrings.xml"/><Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/></Relationships>
    """
    let syntheticStyles = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts><fills count="3"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill><fill><patternFill patternType="solid"><fgColor rgb="FFFF0000"/></patternFill></fill></fills><borders count="1"><border/></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="2"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="0" fontId="0" fillId="2" borderId="0" xfId="0"/></cellXfs></styleSheet>
    """
    let syntheticSharedStrings = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="2" uniqueCount="2"><si><r><rPr><color rgb="FF222222"/></rPr><t>前文：</t></r><r><rPr><color rgb="FFFF0000"/></rPr><t>  红字重点A  </t></r><r><rPr><color rgb="FF000000"/></rPr><t>，中段，</t></r><r><rPr><color rgb="C00000"/></rPr><t>暗红重点B</t></r></si><si><t>纯填充底色文本</t></si></sst>
    """
    let syntheticSheet = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData><row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s" s="1"><v>1</v></c><c r="C1" t="inlineStr"><is><r><t>普通</t></r><r><rPr><color rgb="FF0000"/></rPr><t>内联红字</t></r></is></c><c r="D1"><v>12345.67</v></c></row></sheetData></worksheet>
    """
    syntheticZip.add(name: "[Content_Types].xml", content: Data(syntheticContentTypes.utf8))
    syntheticZip.add(name: "_rels/.rels", content: Data(syntheticRootRels.utf8))
    syntheticZip.add(name: "xl/workbook.xml", content: Data(syntheticWorkbook.utf8))
    syntheticZip.add(name: "xl/_rels/workbook.xml.rels", content: Data(syntheticWorkbookRels.utf8))
    syntheticZip.add(name: "xl/styles.xml", content: Data(syntheticStyles.utf8))
    syntheticZip.add(name: "xl/sharedStrings.xml", content: Data(syntheticSharedStrings.utf8))
    syntheticZip.add(name: "xl/worksheets/sheet1.xml", content: Data(syntheticSheet.utf8))

    let s40SynBook = try! XlsxReader.read(data: syntheticZip.finish())
    let s40SynRow = s40SynBook.sheets[0].rows[0]
    check("40.1a 合成 XLSX 提取 sharedStrings/inlineStr 红字，忽略单元格底色并保持文本原值不变",
          s40SynRow.text("A") == "前文：  红字重点A  ，中段，暗红重点B"
          && s40SynRow.redHighlights("A") == ["红字重点A", "暗红重点B"]
          && s40SynRow.text("B") == "纯填充底色文本"
          && s40SynRow.redHighlights("B").isEmpty
          && s40SynRow.text("C") == "普通内联红字"
          && s40SynRow.redHighlights("C") == ["内联红字"]
          && s40SynRow.text("D") == "12345.67"
          && XlsxReader.isRedColorHex("FF0000")
          && XlsxReader.isRedColorHex("FFFF0000")
          && XlsxReader.isRedColorHex("C00000")
          && !XlsxReader.isRedColorHex("FF222222")
          && !XlsxReader.isRedColorHex("FF00FF00"))

    // 40.1b + 40.2 真实 109 行台账红字提取 + 完整 v4 迁移与异常体检验证
    guard let (realWorkbook, realFileName) = loadRealLedgerFixture() else {
        check("40.1b 真实台账文件必须存在且可读", false)
        return
    }

    let realSheet1 = realWorkbook.sheets[0]
    let realRedRows = realSheet1.rows.filter { $0.rowNumber > 1 && !$0.redHighlights("N").isEmpty }
    let realRedRowNumbers = Set(realRedRows.map(\.rowNumber))
    let row57Red = realSheet1.rows.first { $0.rowNumber == 57 }?.redHighlights("N") ?? []
    let row56Red = realSheet1.rows.first { $0.rowNumber == 56 }?.redHighlights("N") ?? []
    check("40.1b 真实台账精确提取 7 行 N 列红字风险高亮（含 Row 57 双段与 Row 56 代理费）",
          realRedRows.count == 7
          && realRedRowNumbers == Set([49, 52, 53, 56, 57, 58, 81])
          && row57Red == ["272794元", "2027年6月30日前付款本金265000元。"]
          && row56Red == ["二审产生代理费18560元"])

    // 验证主键优先规则：不同档案号共享同一案号绝不误合并；同时验证 H=="是" + 未来未付分期 -> .monitoring
    let keyIsolationData = XlsxWriter.makeMultiSheetXLSX(sheets: [
        XlsxSheetSpec(
            name: CaseLedgerCodec.primarySheetName,
            headers: CaseLedgerCodec.headers,
            rows: [
                [
                    .integer(1), .text("二分公司"), .text(""), .text("2025-05-01"), .text("ARCH-A"),
                    .text("苏州工业设备安装集团有限公司"), .text("甲公司"), .text("是"), .text("2025-06-01"),
                    .text("一审"), .text("20270630付26.5万"), .text("吴中法院"), .text("建设工程施工合同纠纷"),
                    .text("项目：未来分期监控项目"), .text("(2025)苏0506民初777号"), .text("/"),
                ],
                [
                    .integer(2), .text("二分公司"), .text(""), .text("2025-05-02"), .text("ARCH-B"),
                    .text("苏州工业设备安装集团有限公司"), .text("乙公司"), .text("否"), .text(""),
                    .text("执行"), .text(""), .text("吴中法院"), .text("执行异议之诉"),
                    .text("因关联案号起诉"), .text("(2025)苏0506民初777号"), .text(""),
                ],
            ],
            columnWidths: CaseLedgerCodec.columnWidths
        ),
    ])
    let keyIsolationBook = try! XlsxReader.read(data: keyIsolationData)
    let keyIsolationStore = AppStore(
        store: JSONFileStore(fileURL: tmp.appendingPathComponent("s40-key-iso.json")),
        useSeedOnly: true,
        initialDataOverride: AppData.empty(template: .legal)
    )
    var keyIsolationOpts = CaseLedgerImportOptions()
    keyIsolationOpts.mode = .mergeByKey
    keyIsolationOpts.ourEntityKeyword = "苏州工业设备安装集团有限公司"
    keyIsolationOpts.referenceDate = anchorNow
    let keyIsolationPlan = CaseLedgerCodec.planImport(
        workbook: keyIsolationBook,
        fileName: "key-iso.xlsx",
        existingData: keyIsolationStore.data,
        options: keyIsolationOpts
    )
    _ = keyIsolationStore.applyCaseLedgerImport(keyIsolationPlan)
    let archAProj = keyIsolationStore.data.projects.first { $0.archiveNumber == "ARCH-A" }
    let archANodes = keyIsolationStore.data.nodes.filter { $0.projectID == archAProj?.id }
    check("40.2a 不同档案号共享同一案号不误合并；H=是 含未来未付分期自动置 .monitoring",
          keyIsolationPlan.newProjectCount == 2
          && keyIsolationPlan.rows[1].mergesIntoEarlierBatchRow == false
          && keyIsolationStore.data.projects.count == 2
          && archAProj?.caseStatus == .monitoring
          && archAProj?.isArchived == false
          && archANodes.first?.amount == 265_000
          && archANodes.first?.status == .notStarted)

    // 完整 109 行真实台账迁移
    let s40Store = AppStore(
        store: JSONFileStore(fileURL: tmp.appendingPathComponent("s40-real-v4.json")),
        useSeedOnly: true,
        initialDataOverride: AppData.empty(template: .legal)
    )
    var s40Opts = CaseLedgerImportOptions()
    s40Opts.mode = .mergeByKey
    s40Opts.ourEntityKeyword = CaseLedgerCodec.detectDefaultOurEntity(in: realWorkbook) ?? ""
    s40Opts.importHandlers = true
    s40Opts.skipClosedCases = false
    s40Opts.skipHiddenRows = false
    s40Opts.createInitialNodeWhenEmpty = false
    s40Opts.referenceDate = anchorNow

    let s40Plan = CaseLedgerCodec.planImport(
        workbook: realWorkbook,
        fileName: realFileName,
        existingData: s40Store.data,
        options: s40Opts
    )
    let s40Result = s40Store.applyCaseLedgerImport(s40Plan)
    let s40Projects = s40Store.data.projects
    let s40Persons = s40Store.data.persons
    let s40Nodes = s40Store.data.nodes
    let s40Archives = s40Projects.compactMap(\.archiveNumber)

    check("40.2b 真实台账完整导入 109 案且档案号全部非空唯一",
          s40Plan.rows.count == 109
          && s40Result.createdProjects == 109
          && s40Projects.count == 109
          && s40Archives.count == 109
          && Set(s40Archives).count == 109)

    let multiProcCount = s40Projects.filter { $0.proceedings.count >= 2 }.count
    let projRow4 = s40Projects.first { $0.archiveNumber == "202503003" }
    let projRow33 = s40Projects.first { $0.archiveNumber == "202507005" }
    let projRow22 = s40Projects.first { $0.archiveNumber == "202505005" }
    let projRow81 = s40Projects.first { $0.archiveNumber == "202606003" }
    let row22Nodes = s40Nodes.filter { $0.projectID == projRow22?.id }
    let row22FirstProc = projRow22?.proceedings.first { $0.stage == .firstInstance }
    let row22SecondProc = projRow22?.proceedings.first { $0.stage == .secondInstance }
    let row22FirstJudge = row22Nodes.first { $0.title.contains("一审判决") }
    let row22SecondHear = row22Nodes.first { $0.title.contains("二审开庭") }
    let row81Nodes = s40Nodes.filter { $0.projectID == projRow81?.id }
    let row81ArbProc = projRow81?.proceedings.first { $0.stage == .arbitration }
    let row81ExecProc = projRow81?.proceedings.first { $0.stage == .firstExecution }
    let row81Hear = row81Nodes.first { $0.title.contains("开庭") }
    let row81PayExec = row81Nodes.first { $0.title.contains("执行款") }
    check("40.2c 多审级解析（≥15 件多审级）、Row 4 三审级配法院、Row 33 撤诉备注与节点 proceedingID 关联",
          multiProcCount >= 15
          && projRow4?.proceedings.count == 3
          && projRow4?.proceedings.first(where: { $0.stage == .secondInstance })?.court == "盐城中院"
          && projRow33?.currentProceeding?.closureMethod == .withdrawal
          && projRow33?.currentProceeding?.closedDate == XlsxReader.parseDateYMD("2025-10-31", calendar: calendar)
          && projRow33?.currentProceeding?.note == "2025/10/31撤诉（后续可能还会起诉）"
          && row22FirstProc != nil && row22SecondProc != nil
          && row22FirstJudge?.proceedingID == row22FirstProc?.id
          && row22SecondHear?.proceedingID == row22SecondProc?.id
          && row81ArbProc != nil && row81ExecProc != nil
          && row81Hear?.proceedingID == row81ArbProc?.id
          && row81PayExec?.proceedingID == row81ExecProc?.id)

    let bpCount = s40Projects.filter { $0.businessProject.trimmedNonEmpty != nil }.count
    let causeNoNewlines = s40Projects.compactMap(\.causeOfAction).allSatisfy { !$0.contains("\n") }
    let hasShareholderCause = s40Projects.contains { $0.causeOfAction == "股东损害公司债权人利益责任纠纷" }
    let financialsCount = s40Projects.filter { $0.financials != nil }.count
    let projRow12 = s40Projects.first { $0.archiveNumber == "202504005" }
    let row12Nodes = s40Nodes.filter { $0.projectID == projRow12?.id }
    let row12Pay50 = row12Nodes.first { $0.title.contains("50万") }
    let row12Pay10 = row12Nodes.first { $0.title.contains("付10万") }
    let redProjectsCount = s40Projects.filter { !$0.riskHighlights.isEmpty }.count
    check("40.2d 所属项目(≥70)、案由去换行、标的财务(≥80)、Row 12 履行监控与分期金额、7 案红字风险高亮",
          bpCount >= 70
          && causeNoNewlines
          && hasShareholderCause
          && financialsCount >= 80
          && projRow12?.caseStatus == .monitoring
          && projRow12?.isArchived == false
          && row12Pay50?.amount == 500_000
          && row12Pay10?.amount == 100_000
          && row12Pay10?.paymentDirection == .payable
          && redProjectsCount == 7)

    let ourPerson = s40Persons.first { $0.name == "苏州工业设备安装集团有限公司" }
    let hasStandaloneSuAn = s40Persons.contains { $0.name == "苏安" }
    let hasSlashPerson = s40Persons.contains { $0.name == "/" }
    let dongxuanPerson = s40Persons.first { $0.name == "上海东玄创业孵化器管理有限公司" }
    let baoFengPerson = s40Persons.first { $0.name == "包锋" }
    let closedUnits = s40Projects.filter(\.registrationUnitClosed)
    let xiangguanProj = s40Projects.first { $0.registrationUnit == "项管中心" }
    let projRow15Arb = s40Projects.first { $0.archiveNumber == "202504008" }
    let projRow2Exec = s40Projects.first { $0.archiveNumber == "202503001" }
    check("40.2e 实体归一化（苏安归并别名/东玄括号别名）、阶段角色感知、注销单位剥离、律师/联系人导入过滤占位符",
          ourPerson?.aliases.contains("苏安") == true
          && !hasStandaloneSuAn
          && !hasSlashPerson
          && dongxuanPerson?.aliases.contains("昆山天镜企业管理咨询有限公司") == true
          && baoFengPerson?.phone?.contains("13915401119") == true
          && baoFengPerson?.phone?.contains("18913155800") == true
          && closedUnits.count >= 6
          && xiangguanProj?.registrationUnitClosed == true
          && xiangguanProj?.extraNote?.contains("镇江安装公司挂靠") == true
          && projRow15Arb?.parties.contains(where: { $0.role == .applicant || $0.role == .respondent }) == true
          && projRow2Exec?.parties.contains(where: { $0.role == .enforcementApplicant || $0.role == .enforcementDebtor }) == true
          && s40Projects.filter({ !$0.handlers.isEmpty }).count >= 80)

    let anomalies = s40Plan.anomalies
    let missingDateAnoms = anomalies.filter { $0.kind == .closedMissingDate }
    let blankClosedAnoms = anomalies.filter { $0.kind == .blankClosedFlag }
    let nonDateAnoms = anomalies.filter { $0.kind == .nonDateClosedNote }
    let undatedAnoms = anomalies.filter { $0.kind == .undatedMilestone }
    let chronoAnoms = anomalies.filter { $0.kind == .chronologySuspect }
    let placeholderAnoms = anomalies.filter { $0.kind == .placeholderFiltered }
    let aliasAnoms = anomalies.filter { $0.kind == .aliasMerged }
    let visibleClosedAnoms = anomalies.filter { $0.kind == .visibleClosedFilterMismatch }
    check("40.2f 异常体检清单全类别检出（Row 33/Row 22/Row 97/6 缺结案日+1 非纯日期/4 空结案/2 无日期节点/6 占位符/3 别名）",
          missingDateAnoms.count == 6
          && Set(missingDateAnoms.map(\.rowNumber)) == Set([25, 37, 44, 69, 71, 97])
          && nonDateAnoms.count == 1 && nonDateAnoms[0].rowNumber == 33
          && (missingDateAnoms.count + nonDateAnoms.count) == 7
          && blankClosedAnoms.count == 4
          && Set(blankClosedAnoms.map(\.rowNumber)) == Set([21, 29, 61, 67])
          && undatedAnoms.count == 2
          && Set(undatedAnoms.map(\.rowNumber)) == Set([27, 29])
          && chronoAnoms.contains(where: { $0.rowNumber == 22 })
          && placeholderAnoms.count == 6
          && visibleClosedAnoms.count == 1 && visibleClosedAnoms[0].rowNumber == 97
          && aliasAnoms.count == 3
          && Set(aliasAnoms.map(\.rowNumber)) == Set([26, 32, 90]))

    // 40.3 StandardLedgerExporter（汇报精简版 + 4 表全量归档版 + AppStore 作用域导出 + 100 轮随机属性测试）
    let execXLSX = s40Store.exportAllStandardLedgerXLSX(preset: .executiveSummary, now: anchorNow, calendar: calendar)
    let execBook = try! XlsxReader.read(data: execXLSX)
    let execSheet = execBook.sheets[0]
    let execHeaders = (1...StandardLedgerExporter.executiveOverviewHeaders.count).map {
        execSheet.rows[0].text(XlsxReader.columnName(for: $0))
    }
    let execAllCellValues = execSheet.rows.flatMap { $0.cells.values.map(\.value) }
    let execClaimCol = XlsxReader.columnName(
        for: (StandardLedgerExporter.executiveOverviewHeaders.firstIndex(of: "涉案标的(元)") ?? 0) + 1
    )
    let execNumericClaimCells = execSheet.rows.dropFirst().compactMap { $0.cells[execClaimCol] }.filter { !$0.value.isEmpty }
    check("40.3a 汇报精简版单表「案件总览」、省略代理费/事由摘要/内部备注、金额列原生数值单元格往返可读",
          execBook.sheets.count == 1
          && execSheet.name == "案件总览"
          && execSheet.rows.count == 110
          && execHeaders == StandardLedgerExporter.executiveOverviewHeaders
          && !execHeaders.contains("代理费/风险代理")
          && !execHeaders.contains("事由摘要")
          && !execHeaders.contains("内部备注")
          && !execAllCellValues.contains(where: { $0.contains("本材料暂不提交") || $0.contains("二审律师费5000元") })
          && execNumericClaimCells.count >= 75
          && execNumericClaimCells.allSatisfy { $0.styleIndex == 4 && $0.type == nil && Double($0.value) != nil })

    let fullXLSX = s40Store.exportAllStandardLedgerXLSX(preset: .fullArchive, now: anchorNow, calendar: calendar)
    let fullBook = try! XlsxReader.read(data: fullXLSX)
    let fullNames = fullBook.sheets.map(\.name)
    let overviewArchives = Set(fullBook.sheets[0].rows.dropFirst().map { $0.text("A") })
    let procArchives = Set(fullBook.sheets[1].rows.dropFirst().map { $0.text("A") })
    let nodeArchives = Set(fullBook.sheets[2].rows.dropFirst().map { $0.text("A") })
    let partArchives = Set(fullBook.sheets[3].rows.dropFirst().map { $0.text("A") })
    let fullNodeAmtCol = XlsxReader.columnName(
        for: (StandardLedgerExporter.nodesHeaders.firstIndex(of: "金额(元)") ?? 0) + 1
    )
    let fullNodeNumericCells = fullBook.sheets[2].rows.dropFirst().compactMap { $0.cells[fullNodeAmtCol] }.filter { !$0.value.isEmpty }
    check("40.3b 全量归档版 4 表规范导出、档案号全表外键一致、节点金额原生数值单元格往返可读",
          fullNames == ["案件总览", "程序与案号明细", "重要节点与期限日程", "当事人与办案人员"]
          && fullBook.sheets[0].rows.count == 110
          && fullBook.sheets[1].rows.count > 120
          && fullBook.sheets[2].rows.count > 90
          && fullBook.sheets[3].rows.count > 300
          && procArchives.isSubset(of: overviewArchives)
          && nodeArchives.isSubset(of: overviewArchives)
          && partArchives.isSubset(of: overviewArchives)
          && fullNodeNumericCells.count >= 3
          && fullNodeNumericCells.allSatisfy { $0.styleIndex == 4 && $0.type == nil && Double($0.value) != nil })

    // 验证 AppStore.exportStandardLedgerXLSX 默认跟随 scopedProjects
    s40Store.caseFilter.unit = "二分公司"
    let scopedExecXLSX = s40Store.exportStandardLedgerXLSX(preset: .executiveSummary, now: anchorNow, calendar: calendar)
    let scopedExecBook = try! XlsxReader.read(data: scopedExecXLSX)
    check("40.3c AppStore.exportStandardLedgerXLSX 默认按侧栏聚焦 scopedProjects 导出",
          scopedExecBook.sheets[0].rows.count == s40Store.scopedProjects.count + 1
          && s40Store.scopedProjects.count > 0
          && s40Store.scopedProjects.count < s40Store.data.projects.count)
    s40Store.resetCaseFilter()

    // 40.3d 100 轮随机 v4 工作区 SplitMix64 属性测试
    checkProperty("40.3d StandardLedgerExporter 100 轮随机 v4 工作区双向预设往返与外键/数值不变量", seed: 0x4003_0001, trials: 100) { rng, trial in
        let persons: [Person] = (0..<rng.nextInt(in: 2...8)).map { idx in
            Person(
                id: rng.nextUUID(),
                name: "主体\(trial)_\(idx)",
                kind: rng.pick(PersonKind.allCases),
                phone: rng.nextBool() ? "1380000\(String(format: "%04d", idx))" : nil,
                lawFirm: rng.nextBool() ? "律所\(idx)" : nil,
                aliases: rng.nextBool() ? ["简称\(idx)"] : []
            )
        }
        var projects: [Project] = []
        var nodes: [Node] = []
        let projectCount = rng.nextInt(in: 0...6)
        for pIdx in 0..<projectCount {
            let pid = rng.nextUUID()
            let procCount = rng.nextInt(in: 0...3)
            var procs: [CaseProceeding] = []
            for k in 0..<procCount {
                procs.append(CaseProceeding(
                    id: rng.nextUUID(),
                    stage: rng.pick(ProceedingStage.allCases),
                    caseNumber: rng.nextBool() ? "(2026)苏05民初\(trial * 100 + pIdx * 10 + k)号" : nil,
                    court: rng.nextBool() ? "法院\(k)" : nil,
                    filingDate: rng.nextBool() ? anchorNow : nil,
                    closedDate: rng.nextBool(probabilityPercent: 30) ? anchorNow : nil,
                    closureMethod: rng.nextBool(probabilityPercent: 30) ? rng.pick(ClosureMethod.allCases) : nil,
                    note: rng.nextBool(probabilityPercent: 25) ? "程序备注<\(k)>&" : nil
                ))
            }
            let claimVal: Double? = rng.nextBool() ? Double(rng.nextInt(in: 100...9_999_999)) / 100.0 : nil
            let frozenVal: Double? = rng.nextBool() ? Double(rng.nextInt(in: 100...999_999)) / 100.0 : nil
            let fulfilledVal: Double? = rng.nextBool() ? Double(rng.nextInt(in: 0...500_000)) / 100.0 : nil
            let secretToken = "SECRET_FEE_NOTE_\(trial)_\(pIdx)"
            let fin = CaseFinancials(
                claimAmount: claimVal,
                frozenAmount: frozenVal,
                direction: rng.nextBool() ? rng.pick(PaymentDirection.allCases) : nil,
                fulfilledAmount: fulfilledVal,
                attorneyFeeNote: secretToken
            ).sanitized()

            var parties: [PartyReference] = []
            for _ in 0..<rng.nextInt(in: 0...3) {
                parties.append(PartyReference(
                    personId: rng.pick(persons).id,
                    role: rng.pick(PartyRole.allCases),
                    side: rng.pick(PartySide.allCases)
                ))
            }
            var handlers: [CaseHandlerReference] = []
            for _ in 0..<rng.nextInt(in: 0...2) {
                handlers.append(CaseHandlerReference(
                    personId: rng.pick(persons).id,
                    role: rng.pick(CaseHandlerRole.allCases)
                ))
            }
            let archiveNo = "202612\(String(format: "%03d", pIdx + 1))"
            let proj = Project(
                id: pid,
                name: "随机案\(trial)-\(pIdx)",
                color: .blue,
                parties: parties,
                archiveNumber: archiveNo,
                caseStatus: rng.pick(CaseLifecycleStatus.allCases),
                businessProject: rng.nextBool() ? "业务项目\(pIdx)" : nil,
                causeOfAction: rng.nextBool() ? "建工合同纠纷" : nil,
                caseSummary: "SECRET_SUMMARY_\(trial)_\(pIdx)",
                registrationUnit: rng.nextBool() ? "二分公司" : nil,
                registrationUnitClosed: rng.nextBool(),
                registrationDate: anchorNow,
                riskHighlights: rng.nextBool() ? ["红字风险\(pIdx)"] : [],
                extraNote: "SECRET_EXTRA_\(trial)_\(pIdx)",
                proceedings: procs,
                currentProceedingID: procs.last?.id,
                financials: fin,
                handlers: handlers
            )
            projects.append(proj)

            for nIdx in 0..<rng.nextInt(in: 0...3) {
                let d = calendar.date(byAdding: .day, value: rng.nextInt(in: -30...30), to: anchorNow)!
                let amt: Double? = rng.nextBool() ? Double(rng.nextInt(in: 100...999_999)) / 100.0 : nil
                nodes.append(Node(
                    id: rng.nextUUID(),
                    title: "节点\(nIdx)",
                    projectID: pid,
                    kind: rng.pick(NodeKind.allCases),
                    status: rng.pick(NodeStatus.allCases),
                    start: d,
                    end: d,
                    includesTime: rng.nextBool(),
                    deadlineKind: rng.pick(DeadlineKind.allCases),
                    proceedingID: procs.isEmpty ? nil : rng.pick(procs).id,
                    amount: amt,
                    paymentDirection: amt == nil ? nil : rng.pick(PaymentDirection.allCases)
                ))
            }
        }
        let cleanData = AppData(
            schemaVersion: AppData.currentSchemaVersion,
            projects: projects,
            nodes: nodes,
            persons: persons
        ).sanitized()

        let execBytes = StandardLedgerExporter.exportXLSX(
            data: cleanData,
            preset: .executiveSummary,
            now: anchorNow,
            calendar: calendar
        )
        guard let execWB = try? XlsxReader.read(data: execBytes) else {
            return "executiveSummary XLSX unreadable"
        }
        if execWB.sheets.count != 1 || execWB.sheets[0].name != "案件总览" {
            return "executiveSummary unexpected sheets: \(execWB.sheets.map(\.name))"
        }
        if execWB.sheets[0].rows.count != cleanData.projects.count + 1 {
            return "executiveSummary row count mismatch"
        }
        for row in execWB.sheets[0].rows {
            for cell in row.cells.values {
                if cell.value.contains("SECRET_FEE_NOTE_")
                    || cell.value.contains("SECRET_SUMMARY_")
                    || cell.value.contains("SECRET_EXTRA_") {
                    return "executiveSummary leaked internal field: \(cell.value)"
                }
            }
        }

        let fullBytes = StandardLedgerExporter.exportXLSX(
            data: cleanData,
            preset: .fullArchive,
            now: anchorNow,
            calendar: calendar
        )
        guard let fullWB = try? XlsxReader.read(data: fullBytes) else {
            return "fullArchive XLSX unreadable"
        }
        if fullWB.sheets.map(\.name) != ["案件总览", "程序与案号明细", "重要节点与期限日程", "当事人与办案人员"] {
            return "fullArchive sheet names mismatch"
        }
        if fullWB.sheets[0].rows.count != cleanData.projects.count + 1 {
            return "fullArchive overview row count mismatch"
        }
        if fullWB.sheets[2].rows.count != cleanData.nodes.count + 1 {
            return "fullArchive nodes row count mismatch"
        }
        let validArchives = Set(cleanData.projects.map { $0.archiveNumber ?? "" })
        for sheetIdx in 1...3 {
            for row in fullWB.sheets[sheetIdx].rows.dropFirst() {
                if !validArchives.contains(row.text("A")) {
                    return "sheet \(sheetIdx) orphan archiveNumber '\(row.text("A"))'"
                }
            }
        }
        // 核对总览表涉案标的数值往返精确度
        let claimCol = XlsxReader.columnName(
            for: (StandardLedgerExporter.fullOverviewHeaders.firstIndex(of: "涉案标的(元)") ?? 0) + 1
        )
        for (pIdx, proj) in cleanData.projects.enumerated() {
            let cell = fullWB.sheets[0].rows[pIdx + 1].cells[claimCol]
            if let expected = proj.financials?.claimAmount {
                guard let gotStr = cell?.value, let got = Double(gotStr), abs(got - expected) < 0.01 else {
                    return "claimAmount mismatch for \(proj.name): expected \(expected), got \(cell?.value ?? "nil")"
                }
                if cell?.styleIndex != 4 || cell?.type != nil {
                    return "claimAmount cell not native numeric style"
                }
            } else if let gotStr = cell?.value, !gotStr.isEmpty {
                return "unexpected non-empty claimAmount cell: \(gotStr)"
            }
        }
        return nil
    }

    // 40.4 Wave C：saveProjectFromEditor 内联新建经办人单帧撤销 + updatePerson lawFirm/aliases 持久化 + 清空 v4 字段
    let s40WaveCURL = tmp.appendingPathComponent("s40-wave-c.json")
    let s40WaveCStore = AppStore(
        store: JSONFileStore(fileURL: s40WaveCURL),
        useSeedOnly: false
    )
    let proc1 = CaseProceeding(
        stage: .firstInstance,
        caseNumber: "(2026)苏0506民初888号",
        court: "吴中法院",
        closedDate: XlsxReader.parseDateYMD("2026-06-30", calendar: calendar),
        closureMethod: .mediation,
        note: "调解分期履行"
    )
    let waveCInput = ProjectEditorInput(
        name: "苏安·分期履行示范案",
        color: .teal,
        customColorHex: nil,
        caseNumber: nil,
        court: nil,
        parties: [
            ProjectEditorPartyInput(
                existingPersonID: nil,
                newPersonName: "苏州工业设备安装集团有限公司",
                role: .plaintiff,
                side: .ours
            ),
        ],
        blueprintID: nil,
        folderPath: nil,
        folderBookmarkData: nil,
        isArchived: false,
        archiveNumber: "202612001",
        caseStatus: .monitoring,
        businessProject: "上海康桥镇超级充电站电力工程",
        causeOfAction: "建设工程施工合同纠纷",
        caseSummary: "一审调解确认分期付款",
        registrationUnit: "二分公司",
        registrationUnitClosed: true,
        riskHighlights: ["2027年6月30日前付款265000元"],
        extraNote: "内部风险监控备注",
        proceedings: [proc1],
        currentProceedingID: proc1.id,
        financials: CaseFinancials(
            claimAmount: 265_000,
            frozenAmount: 100_000,
            direction: .receivable,
            fulfilledAmount: 50_000,
            attorneyFeeNote: "风险代理10%"
        ),
        handlerInputs: [
            ProjectEditorHandlerInput(
                existingPersonID: nil,
                newPersonName: "张伟律师",
                newPersonPhone: "13800138000",
                newPersonLawFirm: "江苏金禾律师事务所",
                role: .ourLawyer,
                note: "主办"
            ),
            ProjectEditorHandlerInput(
                existingPersonID: nil,
                newPersonName: "李敏律师",
                newPersonPhone: "13900139000",
                newPersonLawFirm: "上海锦天城律师事务所",
                role: .opposingLawyer,
                note: nil
            ),
            ProjectEditorHandlerInput(
                existingPersonID: nil,
                newPersonName: "王强",
                newPersonPhone: "13700137000",
                newPersonLawFirm: "应忽略的律所字段",
                role: .internalContact,
                note: "项目经理"
            ),
        ]
    )
    let waveCCreated = s40WaveCStore.saveProjectFromEditor(existingProjectID: nil, input: waveCInput)
    let createdOurLawyer = s40WaveCStore.data.persons.first { $0.name == "张伟律师" }
    let createdOppLawyer = s40WaveCStore.data.persons.first { $0.name == "李敏律师" }
    let createdInternal = s40WaveCStore.data.persons.first { $0.name == "王强" }
    check("40.4a saveProjectFromEditor 原子新建当事人与经办律师/内部联系人仅落 1 帧撤销",
          waveCCreated != nil
          && s40WaveCStore.undoStack.count == 1
          && s40WaveCStore.data.projects.count == 1
          && s40WaveCStore.data.persons.count == 4
          && waveCCreated?.handlers.count == 3
          && waveCCreated?.caseStatus == .monitoring
          && waveCCreated?.registrationUnit == "二分公司"
          && waveCCreated?.registrationUnitClosed == true
          && waveCCreated?.caseNumber == "(2026)苏0506民初888号"
          && waveCCreated?.court == "吴中法院"
          && createdOurLawyer?.kind == .lawyer
          && createdOurLawyer?.phone == "13800138000"
          && createdOurLawyer?.lawFirm == "江苏金禾律师事务所"
          && createdOppLawyer?.kind == .lawyer
          && createdOppLawyer?.lawFirm == "上海锦天城律师事务所"
          && createdInternal?.kind == .internalContact
          && createdInternal?.lawFirm == nil)

    s40WaveCStore.undo()
    check("40.4b 单步 undo 同时回滚新建案件与全部内联新建经办人/当事人",
          s40WaveCStore.data.projects.isEmpty
          && s40WaveCStore.data.persons.isEmpty
          && s40WaveCStore.undoStack.isEmpty
          && s40WaveCStore.canRedo)

    s40WaveCStore.redo()
    let restoredLawyerID = s40WaveCStore.data.persons.first { $0.name == "张伟律师" }?.id
    let restoredPartyID = s40WaveCStore.data.persons.first { $0.name == "苏州工业设备安装集团有限公司" }?.id
    if let restoredLawyerID, let restoredPartyID {
        s40WaveCStore.updatePerson(
            id: restoredLawyerID,
            name: "张伟律师",
            kind: .lawyer,
            phone: "13800138001",
            note: "资深建工律师",
            lawFirm: "  江苏汇业律师事务所  ",
            aliases: ["张律师", "张伟律师", "张律师", "  "]
        )
        s40WaveCStore.updatePerson(
            id: restoredPartyID,
            name: "苏州工业设备安装集团有限公司",
            kind: .legalEntity,
            phone: nil,
            note: nil,
            lawFirm: nil,
            aliases: ["苏安", "苏州安装"]
        )
    }
    let reloadedWaveC = AppStore(store: JSONFileStore(fileURL: s40WaveCURL), useSeedOnly: false)
    let persistedLawyer = reloadedWaveC.data.persons.first { $0.id == restoredLawyerID }
    let persistedParty = reloadedWaveC.data.persons.first { $0.id == restoredPartyID }
    check("40.4c updatePerson 清洗并持久化 lawFirm 与 aliases 且 matches(query:) 命中且 JSON 往返一致",
          persistedLawyer?.lawFirm == "江苏汇业律师事务所"
          && persistedLawyer?.phone == "13800138001"
          && persistedLawyer?.aliases == ["张律师"]
          && persistedLawyer?.matches(query: "汇业") == true
          && persistedLawyer?.matches(query: "张律师") == true
          && persistedParty?.aliases == ["苏安", "苏州安装"]
          && persistedParty?.matches(query: "苏安") == true)

    // 40.4d 验证默认导出文件名规范与编辑清空 v4 字段
    if let editID = s40WaveCStore.data.projects.first?.id {
        let clearedInput = ProjectEditorInput(
            name: "苏安·分期履行示范案",
            color: .blue,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false,
            archiveNumber: "",
            caseStatus: .active,
            businessProject: "",
            causeOfAction: "",
            caseSummary: "",
            registrationUnit: "",
            registrationUnitClosed: false,
            riskHighlights: [],
            extraNote: "",
            proceedings: [],
            currentProceedingID: nil,
            financials: CaseFinancials(),
            handlerInputs: []
        )
        let cleared = s40WaveCStore.saveProjectFromEditor(existingProjectID: editID, input: clearedInput)
        check("40.4d 编辑清空 v4 字段生效且 StandardLedgerExportPreset 文件名前缀符合规范",
              cleared?.archiveNumber == nil
              && cleared?.businessProject == nil
              && cleared?.financials == nil
              && cleared?.proceedings.isEmpty == true
              && cleared?.handlers.isEmpty == true
              && cleared?.caseNumber == nil
              && cleared?.court == nil
              && StandardLedgerExportPreset.executiveSummary.defaultFileStem == "Netlas-案件台账-汇报精简版"
              && StandardLedgerExportPreset.fullArchive.defaultFileStem == "Netlas-案件台账-全量归档版")
    } else {
        check("40.4d 编辑清空 v4 字段前置案件应存在", false)
    }

    // 40.5 v0.5 Wave D 审计修复回归验证
    do {
        let s405Cal = Calendar(identifier: .gregorian)
        let s405Ref = s405Cal.date(from: DateComponents(year: 2026, month: 5, day: 10))!

        // 40.5a 经办律师软提示从实质利害冲突计数隔离（全局与按人维度）
        let s405ConflictStore = AppStore(
            store: JSONFileStore(fileURL: tmp.appendingPathComponent("s405-soft-hint.json")),
            useSeedOnly: true,
            initialDataOverride: AppData.empty(template: .legal)
        )
        let lawyerA = s405ConflictStore.addPerson(name: "李软提示律师", kind: .lawyer, lawFirm: "江苏测试所")
        let partyOur = s405ConflictStore.addPerson(name: "我方甲公司", kind: .legalEntity)
        let partyOpp = s405ConflictStore.addPerson(name: "对方乙公司", kind: .legalEntity)
        _ = s405ConflictStore.saveProjectFromEditor(
            existingProjectID: nil,
            input: ProjectEditorInput(
                name: "历史我方代理案",
                color: .blue,
                customColorHex: nil,
                caseNumber: nil,
                court: nil,
                parties: [
                    ProjectEditorPartyInput(existingPersonID: partyOur.id, newPersonName: nil, role: .plaintiff, side: .ours),
                ],
                blueprintID: nil,
                folderPath: nil,
                folderBookmarkData: nil,
                isArchived: false,
                handlers: [CaseHandlerReference(personId: lawyerA.id, role: .ourLawyer)]
            )
        )
        _ = s405ConflictStore.saveProjectFromEditor(
            existingProjectID: nil,
            input: ProjectEditorInput(
                name: "当前对方代理案",
                color: .orange,
                customColorHex: nil,
                caseNumber: nil,
                court: nil,
                parties: [
                    ProjectEditorPartyInput(existingPersonID: partyOpp.id, newPersonName: nil, role: .defendant, side: .opposing),
                ],
                blueprintID: nil,
                folderPath: nil,
                folderBookmarkData: nil,
                isArchived: false,
                handlers: [CaseHandlerReference(personId: lawyerA.id, role: .opposingLawyer)]
            )
        )
        let all405Conflicts = s405ConflictStore.interestConflicts(includeArchived: true)
        let substantive405 = s405ConflictStore.substantiveInterestConflicts(includeArchived: true)
        let lawyerAll405 = s405ConflictStore.interestConflicts(involvingPerson: lawyerA.id, includeArchived: true)
        let lawyerSubstantive405 = s405ConflictStore.substantiveInterestConflicts(involvingPerson: lawyerA.id, includeArchived: true)
        check("40.5a 代理律师软提示不计入实质冲突统计（全局与按人均为 0，总列表含 1 条软提示）",
              all405Conflicts.count == 1
              && all405Conflicts[0].isSoftHint
              && substantive405.isEmpty
              && lawyerAll405.count == 1
              && lawyerAll405[0].isSoftHint
              && lawyerSubstantive405.isEmpty)

        // 40.5b .appendNew 台账导入 archiveNumber 自动去重 + 同名当事人与项目联系人（包锋）保留当事人 Person.kind
        let s405LedgerStore = AppStore(
            store: JSONFileStore(fileURL: tmp.appendingPathComponent("s405-ledger-dedupe.json")),
            useSeedOnly: true,
            initialDataOverride: AppData.empty(template: .legal)
        )
        func s405Row(_ values: [Int: XlsxCellValue]) -> [XlsxCellValue] {
            (0..<CaseLedgerCodec.headers.count).map { values[$0] ?? .text("") }
        }
        let s405Sheet = XlsxSheetSpec(
            name: "诉讼登记",
            headers: CaseLedgerCodec.headers,
            rows: [
                s405Row([
                    0: .integer(1),
                    1: .text("二分公司"),
                    2: .text("王经理 13800001111"),
                    3: .text("2026-03-01"),
                    4: .text("202603001"),
                    5: .text("苏州安装集团"),
                    6: .text("包锋"),
                    7: .text("否"),
                    9: .text("一审"),
                    11: .text("苏州工业园区法院"),
                    12: .text("买卖合同纠纷"),
                    13: .text("项目：示范工程A\n一审起诉"),
                    14: .text("(2026)苏05民初101号"),
                    15: .text("陈律师 13900002222"),
                ]),
                s405Row([
                    0: .integer(2),
                    1: .text("二分公司"),
                    2: .text("包锋 13700003333"),
                    3: .text("2026-03-02"),
                    4: .text("202603002"),
                    5: .text("苏州安装集团"),
                    6: .text("某建材公司"),
                    7: .text("否"),
                    9: .text("一审"),
                    11: .text("苏州工业园区法院"),
                    12: .text("施工合同纠纷"),
                    13: .text("项目：示范工程B\n一审审理"),
                    14: .text("(2026)苏05民初102号"),
                    15: .text("陈律师 13900002222"),
                ]),
                // 反向顺序：第 3 行先出现联系人「周双身份」，第 4 行再作为自然人当事人出现
                s405Row([
                    0: .integer(3),
                    1: .text("二分公司"),
                    2: .text("周双身份 13600004444"),
                    3: .text("2026-03-03"),
                    4: .text("202603003"),
                    5: .text("苏州安装集团"),
                    6: .text("某租赁公司"),
                    7: .text("否"),
                    9: .text("诉前保全"),
                    11: .text("苏州工业园区法院"),
                    12: .text("租赁合同纠纷"),
                    13: .text("项目：示范工程C"),
                    14: .text("(2026)苏05财保10号"),
                ]),
                s405Row([
                    0: .integer(4),
                    1: .text("二分公司"),
                    3: .text("2026-03-04"),
                    4: .text("202603004"),
                    5: .text("苏州安装集团"),
                    6: .text("周双身份"),
                    7: .text("否"),
                    9: .text("再审"),
                    11: .text("江苏省高级人民法院"),
                    12: .text("借贷纠纷"),
                    13: .text("项目：示范工程D"),
                    14: .text("(2026)苏民再5号"),
                ]),
            ],
            columnWidths: CaseLedgerCodec.columnWidths
        )
        let s405XlsxBytes = XlsxWriter.makeMultiSheetXLSX(sheets: [s405Sheet])
        let s405Workbook = try! XlsxReader.read(data: s405XlsxBytes)
        var s405Options = CaseLedgerImportOptions()
        s405Options.mode = .mergeByKey
        s405Options.ourEntityKeyword = "苏州安装集团"
        s405Options.createInitialNodeWhenEmpty = false
        s405Options.referenceDate = s405Ref
        let s405Plan1 = CaseLedgerCodec.planImport(
            workbook: s405Workbook,
            fileName: "s405.xlsx",
            existingData: s405LedgerStore.data,
            options: s405Options
        )
        _ = s405LedgerStore.applyCaseLedgerImport(s405Plan1)

        // 再以 .appendNew 模式重导入同一份台账，验证 archiveNumber 去重且全部项目通过 isArchiveNumberAvailable
        var s405AppendOptions = s405Options
        s405AppendOptions.mode = .appendNew
        let s405Plan2 = CaseLedgerCodec.planImport(
            workbook: s405Workbook,
            fileName: "s405-append.xlsx",
            existingData: s405LedgerStore.data,
            options: s405AppendOptions
        )
        _ = s405LedgerStore.applyCaseLedgerImport(s405Plan2)

        let s405Archives = s405LedgerStore.data.projects.compactMap(\.archiveNumber)
        let s405AllArchivesUniqueAndAvailable = s405LedgerStore.data.projects.allSatisfy { proj in
            guard let archive = proj.archiveNumber else { return false }
            return s405LedgerStore.isArchiveNumberAvailable(archive, excludingProjectID: proj.id)
        }
        check("40.5b .appendNew 台账导入自动去重 archiveNumber 且每案满足 isArchiveNumberAvailable",
              s405LedgerStore.data.projects.count == 8
              && s405Archives.count == 8
              && Set(s405Archives).count == 8
              && s405Archives.contains("202603001")
              && s405Archives.contains("202603001-2")
              && s405AllArchivesUniqueAndAvailable)

        let baofengMatches = s405LedgerStore.data.persons.filter { $0.name == "包锋" }
        let zhouMatches = s405LedgerStore.data.persons.filter { $0.name == "周双身份" }
        let wangMatches = s405LedgerStore.data.persons.filter { $0.name == "王经理" }
        let chenMatches = s405LedgerStore.data.persons.filter { $0.name == "陈律师" }
        check("40.5c 同名当事人与联系人（包锋/周双身份）零重名且保留当事人 kind，纯经办人保留律师/内部联系人 kind",
              baofengMatches.count == 1
              && baofengMatches[0].kind == .natural
              && baofengMatches[0].phone == "13700003333"
              && zhouMatches.count == 1
              && zhouMatches[0].kind == .natural
              && wangMatches.count == 1
              && wangMatches[0].kind == .internalContact
              && chenMatches.count == 1
              && chenMatches[0].kind == .lawyer)

        // 40.5d availableCaseStages 去重破产债权申报并覆盖诉前保全/再审
        let s405StageStore = AppStore(
            store: JSONFileStore(fileURL: tmp.appendingPathComponent("s405-stages.json")),
            useSeedOnly: true,
            initialDataOverride: AppData(
                projects: [
                    Project(
                        name: "破产案",
                        color: .blue,
                        proceedings: [CaseProceeding(stage: .bankruptcyClaim, caseNumber: "(2026)苏05破1号")]
                    ),
                    Project(
                        name: "诉前保全案",
                        color: .green,
                        proceedings: [CaseProceeding(stage: .preLitigationPreservation, caseNumber: "(2026)苏05财保1号")]
                    ),
                    Project(
                        name: "再审案",
                        color: .purple,
                        proceedings: [CaseProceeding(stage: .retrial, caseNumber: "(2026)苏民再1号")]
                    ),
                ],
                nodes: []
            )
        )
        let s405Stages = s405StageStore.availableCaseStages()
        let s405StageNames = s405Stages.map(\.stage)
        let bankruptcyPillCount = s405StageNames.filter { $0.contains("破产") || $0.contains("债权申报") }.count
        s405StageStore.caseFilter.stage = "诉前保全"
        let matchedPreservation = s405StageStore.scopedProjects.map(\.name)
        s405StageStore.caseFilter.stage = "再审"
        let matchedRetrial = s405StageStore.scopedProjects.map(\.name)
        s405StageStore.caseFilter.stage = "破产债权申报"
        let matchedBankruptcy = s405StageStore.scopedProjects.map(\.name)
        check("40.5d availableCaseStages 破产债权申报仅出 1 枚筛选胶囊且覆盖诉前保全/再审",
              bankruptcyPillCount == 1
              && s405StageNames.contains("破产债权申报")
              && s405StageNames.contains("诉前保全")
              && s405StageNames.contains("再审")
              && matchedPreservation == ["诉前保全案"]
              && matchedRetrial == ["再审案"]
              && matchedBankruptcy == ["破产案"])

        // 40.5e StandardLedgerExporter：closedDate + note 共存仍输出 .dateSerial；nextMilestoneText 按 node.end 排序与格式化
        let closedDay = s405Cal.date(from: DateComponents(year: 2026, month: 4, day: 20))!
        let earlierStartLaterEndStart = s405Cal.date(from: DateComponents(year: 2026, month: 5, day: 1))!
        let earlierStartLaterEndEnd = s405Cal.date(from: DateComponents(year: 2026, month: 5, day: 30))!
        let laterStartEarlierEndStart = s405Cal.date(from: DateComponents(year: 2026, month: 5, day: 5))!
        let laterStartEarlierEndEnd = s405Cal.date(from: DateComponents(year: 2026, month: 5, day: 15))!

        let s405ExportProj = Project(
            name: "导出日期与死线验证案",
            color: .teal,
            caseNumber: "旧顶层多行案号1\n旧顶层多行案号2",
            archiveNumber: "202605001",
            proceedings: [
                CaseProceeding(
                    stage: .firstInstance,
                    caseNumber: "(2026)苏05民初888号",
                    court: "苏州工业园区人民法院",
                    closedDate: closedDay,
                    closureMethod: .mediation,
                    note: "调解结案且含程序备注"
                ),
            ]
        )
        let s405ExportData = AppData(
            projects: [s405ExportProj],
            nodes: [
                Node(
                    title: "先开始但晚截止节点",
                    projectID: s405ExportProj.id,
                    kind: .task,
                    status: .inProgress,
                    start: earlierStartLaterEndStart,
                    end: earlierStartLaterEndEnd,
                    includesTime: false
                ),
                Node(
                    title: "晚开始但先截止死线",
                    projectID: s405ExportProj.id,
                    kind: .milestone,
                    status: .notStarted,
                    start: laterStartEarlierEndStart,
                    end: laterStartEarlierEndEnd,
                    includesTime: false,
                    deadlineKind: .statutory
                ),
            ]
        )
        let s405Specs = StandardLedgerExporter.sheetSpecs(
            data: s405ExportData,
            preset: .fullArchive,
            now: s405Ref,
            calendar: s405Cal
        )
        let closedColIdx = StandardLedgerExporter.fullOverviewHeaders.firstIndex(of: "结案时间")!
        let nextMilestoneColIdx = StandardLedgerExporter.fullOverviewHeaders.firstIndex(of: "下一重要节点")!
        let overviewRow = s405Specs[0].rows[0]
        let expectedClosedSerial = XlsxReader.excelSerial(from: closedDay, calendar: s405Cal)
        let exportedNodeListRow = NodeListExport.row(
            project: s405ExportProj,
            node: s405ExportData.nodes[1],
            linkCount: 0,
            now: s405Ref
        )
        check("40.5e StandardLedgerExporter 有 note 时结案时间仍为 .dateSerial，下一重要节点按 node.end 排序，NodeListExport 使用 effectiveCaseNumber",
              overviewRow[closedColIdx] == .dateSerial(expectedClosedSerial)
              && overviewRow[nextMilestoneColIdx] == .text("2026-05-15 晚开始但先截止死线")
              && exportedNodeListRow[1] == "(2026)苏05民初888号")

        // 40.5f CaseModelParsing.parseFlexibleDate 支持 5 种格式并拒绝非法日期与尾部杂字符
        let expectedFlexDate = s405Cal.date(from: DateComponents(year: 2026, month: 4, day: 5))!
        check("40.5f 灵活日期解析支持 yyyy-MM-dd / yyyy/M/d / yyyy.M.d / yyyyMMdd / yyyy年M月d日 并拒绝非法输入",
              CaseModelParsing.parseFlexibleDate("2026-04-05", calendar: s405Cal) == expectedFlexDate
              && CaseModelParsing.parseFlexibleDate("2026/4/5", calendar: s405Cal) == expectedFlexDate
              && CaseModelParsing.parseFlexibleDate("2026.4.5", calendar: s405Cal) == expectedFlexDate
              && CaseModelParsing.parseFlexibleDate("20260405", calendar: s405Cal) == expectedFlexDate
              && CaseModelParsing.parseFlexibleDate("2026年4月5日", calendar: s405Cal) == expectedFlexDate
              && CaseModelParsing.parseFlexibleDate("2026-02-30", calendar: s405Cal) == nil
              && CaseModelParsing.parseFlexibleDate("2026-04-05abc", calendar: s405Cal) == nil
              && CaseModelParsing.parseFlexibleDate("非日期文本", calendar: s405Cal) == nil)
    }
}

// MARK: - Section 41: Global Filtering (Time / Person / Status) & Stepped Timeline Navigation

@MainActor
private func runSection41GlobalFilterAndSteppedViewportChecks(
    tmp: URL,
    calendar: Calendar,
    anchorNow: Date
) {
    func d(_ year: Int, _ month: Int, _ day: Int, hour: Int = 10, minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    // 41.1 TimelineViewportMath.offscreenSummary 步进目标与极值目标 + 5 年多簇逐级遍历无跳漏
    let id2022 = UUID()
    let id2023 = UUID()
    let id2024 = UUID()
    let id2025 = UUID()
    let id2026 = UUID()
    let m2022 = TimelineViewportMarker(nodeID: id2022, minX: 100, maxX: 180, startDate: d(2022, 3, 10), endDate: d(2022, 3, 20))
    let m2023 = TimelineViewportMarker(nodeID: id2023, minX: 600, maxX: 680, startDate: d(2023, 5, 10), endDate: d(2023, 5, 25))
    let m2024 = TimelineViewportMarker(nodeID: id2024, minX: 1100, maxX: 1180, startDate: d(2024, 7, 10), endDate: d(2024, 7, 20))
    let m2025 = TimelineViewportMarker(nodeID: id2025, minX: 1600, maxX: 1680, startDate: d(2025, 9, 10), endDate: d(2025, 9, 25))
    let m2026 = TimelineViewportMarker(nodeID: id2026, minX: 2100, maxX: 2180, startDate: d(2026, 11, 10), endDate: d(2026, 11, 28))
    let fiveClusters = [m2022, m2023, m2024, m2025, m2026]

    let midSummary = TimelineViewportMath.offscreenSummary(
        markers: fiveClusters,
        visibleMinX: 1000,
        visibleMaxX: 1300
    )
    check("41.1a offscreenSummary 区分极值端点（最早/最晚）与紧邻步进目标（earlierStep/laterStep）",
          midSummary.earlierCount == 2
          && midSummary.earlierDate == m2022.startDate
          && midSummary.earlierNodeID == id2022
          && midSummary.earlierStepDate == m2023.startDate
          && midSummary.earlierStepNodeID == id2023
          && midSummary.earlierStepX == m2023.maxX
          && midSummary.laterCount == 2
          && midSummary.laterDate == m2026.endDate
          && midSummary.laterNodeID == id2026
          && midSummary.laterStepDate == m2025.startDate
          && midSummary.laterStepNodeID == id2025
          && midSummary.laterStepX == m2025.minX)

    // 同坐标 tie-break：左侧取最晚 startDate，右侧取最早 startDate
    let leftTieEarly = UUID()
    let leftTieLate = UUID()
    let rightTieEarly = UUID()
    let rightTieLate = UUID()
    let tieSummary = TimelineViewportMath.offscreenSummary(
        markers: [
            TimelineViewportMarker(nodeID: leftTieEarly, minX: 100, maxX: 300, startDate: d(2023, 1, 1), endDate: d(2023, 2, 1)),
            TimelineViewportMarker(nodeID: leftTieLate, minX: 180, maxX: 300, startDate: d(2023, 1, 20), endDate: d(2023, 2, 1)),
            TimelineViewportMarker(nodeID: rightTieLate, minX: 900, maxX: 980, startDate: d(2025, 6, 15), endDate: d(2025, 6, 20)),
            TimelineViewportMarker(nodeID: rightTieEarly, minX: 900, maxX: 990, startDate: d(2025, 6, 1), endDate: d(2025, 6, 20)),
        ],
        visibleMinX: 400,
        visibleMaxX: 800
    )
    check("41.1b 步进目标同坐标按时间序稳定 tie-break（左取最晚 startDate，右取最早 startDate）",
          tieSummary.earlierStepNodeID == leftTieLate
          && tieSummary.earlierStepDate == d(2023, 1, 20)
          && tieSummary.laterStepNodeID == rightTieEarly
          && tieSummary.laterStepDate == d(2025, 6, 1))

    // 5 年多簇从 2026 逐步向更早步进，再从 2022 逐步向更晚步进，逐簇命中零跳漏
    let viewportWidth: CGFloat = 300
    var earlierVisited: [UUID] = []
    var cursorMinX: CGFloat = 2000
    while true {
        let s = TimelineViewportMath.offscreenSummary(
            markers: fiveClusters,
            visibleMinX: cursorMinX,
            visibleMaxX: cursorMinX + viewportWidth
        )
        guard s.earlierCount > 0, let stepID = s.earlierStepNodeID, let stepX = s.earlierStepX else { break }
        earlierVisited.append(stepID)
        cursorMinX = stepX - viewportWidth / 2
    }
    var laterVisited: [UUID] = []
    cursorMinX = 0
    while true {
        let s = TimelineViewportMath.offscreenSummary(
            markers: fiveClusters,
            visibleMinX: cursorMinX,
            visibleMaxX: cursorMinX + viewportWidth
        )
        guard s.laterCount > 0, let stepID = s.laterStepNodeID, let stepX = s.laterStepX else { break }
        laterVisited.append(stepID)
        cursorMinX = stepX - viewportWidth / 2
    }
    check("41.1c 5 簇跨年迭代步进按顺序完整访问全部簇（无跳过）",
          earlierVisited == [id2025, id2024, id2023, id2022]
          && laterVisited == [id2023, id2024, id2025, id2026])

    // 41.2 SidebarCaseFilter 时间预设（全部 7 种预设 + 倒置自定义区间 + nodeDeadline / registrationDate 双基准）
    let refNow = d(2026, 5, 15, hour: 14, minute: 30)
    let pOverdue = Project(name: "逾期案", color: .orange, registrationDate: d(2026, 4, 20, hour: 0))
    let pNext7 = Project(name: "7日案", color: .blue, registrationDate: d(2026, 5, 18, hour: 0))
    let pMonth = Project(name: "本月案", color: .green, registrationDate: d(2026, 5, 29, hour: 0))
    let pQuarter = Project(name: "本季案", color: .purple, registrationDate: d(2026, 6, 15, hour: 0))
    let pYear = Project(name: "今年案", color: .teal, registrationDate: d(2026, 11, 20, hour: 0))
    let pNextYear = Project(name: "明年案", color: .pink, registrationDate: d(2027, 2, 10, hour: 0))
    let pUndated = Project(name: "无登记日案", color: .blue, registrationDate: nil)

    let nOverdue = Node(
        title: "已逾期节点", projectID: pOverdue.id, kind: .milestone, status: .notStarted,
        start: d(2026, 5, 10, hour: 9), end: d(2026, 5, 10, hour: 9), includesTime: false
    )
    let nDonePast = Node(
        title: "已完成历史节点", projectID: pNext7.id, kind: .milestone, status: .done,
        start: d(2026, 5, 1, hour: 9), end: d(2026, 5, 1, hour: 9), includesTime: false
    )
    let nNext7 = Node(
        title: "未来5天开庭", projectID: pNext7.id, kind: .milestone, status: .inProgress,
        start: d(2026, 5, 20, hour: 9, minute: 30), end: d(2026, 5, 20, hour: 11, minute: 0), includesTime: true
    )
    let nMonthSpan = Node(
        title: "跨月末任务", projectID: pMonth.id, kind: .task, status: .notStarted,
        start: d(2026, 5, 28, hour: 0), end: d(2026, 6, 3, hour: 0), includesTime: false
    )
    let nQuarter = Node(
        title: "六月中旬节点", projectID: pQuarter.id, kind: .milestone, status: .notStarted,
        start: d(2026, 6, 18, hour: 0), end: d(2026, 6, 18, hour: 0), includesTime: false
    )
    let nYear = Node(
        title: "十月节点", projectID: pYear.id, kind: .milestone, status: .notStarted,
        start: d(2026, 10, 8, hour: 0), end: d(2026, 10, 8, hour: 0), includesTime: false
    )
    let nNextYear = Node(
        title: "明年节点", projectID: pNextYear.id, kind: .milestone, status: .notStarted,
        start: d(2027, 3, 1, hour: 0), end: d(2027, 3, 1, hour: 0), includesTime: false
    )

    let s41TimeData = AppData(
        projects: [pOverdue, pNext7, pMonth, pQuarter, pYear, pNextYear, pUndated],
        nodes: [nOverdue, nDonePast, nNext7, nMonthSpan, nQuarter, nYear, nNextYear]
    )
    let s41TimeStore = AppStore(
        store: JSONFileStore(fileURL: tmp.appendingPathComponent("s41-time.json")),
        initialDataOverride: s41TimeData
    )

    // 验证 dateRange、timeFilterSummary 与 activePopoverCriteriaCount
    var fProbe = SidebarCaseFilter()
    let allRange = fProbe.dateRange(now: refNow, calendar: calendar)
    fProbe.timePreset = .thisQuarter
    let qRange = fProbe.dateRange(now: refNow, calendar: calendar)
    fProbe.timePreset = .thisYear
    let yRange = fProbe.dateRange(now: refNow, calendar: calendar)
    fProbe.timePreset = .custom
    fProbe.customStartDate = d(2026, 6, 20, hour: 15)
    fProbe.customEndDate = d(2026, 5, 18, hour: 8)
    let swappedRange = fProbe.dateRange(now: refNow, calendar: calendar)
    let swappedSummary = fProbe.timeFilterSummary(calendar: calendar)
    fProbe.unit = "一分公司"
    fProbe.statusFilter = .monitoringOnly
    check("41.2a dateRange / timeFilterSummary / activePopoverCriteriaCount（含倒置自定义日期安全交换）",
          allRange.start == nil && allRange.end == nil
          && qRange.start == d(2026, 4, 1, hour: 0)
          && qRange.end.map { calendar.isDate($0, inSameDayAs: d(2026, 6, 30, hour: 0)) } == true
          && yRange.start == d(2026, 1, 1, hour: 0)
          && yRange.end.map { calendar.isDate($0, inSameDayAs: d(2026, 12, 31, hour: 0)) } == true
          && swappedRange.start == d(2026, 5, 18, hour: 0)
          && swappedRange.end.map { calendar.isDate($0, inSameDayAs: d(2026, 6, 20, hour: 0)) } == true
          && swappedSummary == "2026/5/18–2026/6/20"
          && fProbe.activePopoverCriteriaCount == 3
          && fProbe.hasFilterCriteria)

    func matchedIDs(
        preset: CaseTimeFilterPreset,
        basis: CaseTimeFilterBasis,
        customStart: Date? = nil,
        customEnd: Date? = nil
    ) -> Set<UUID> {
        s41TimeStore.caseFilter = SidebarCaseFilter(
            timePreset: preset,
            timeBasis: basis,
            customStartDate: customStart,
            customEndDate: customEnd
        )
        return Set(s41TimeStore.data.projects.filter {
            s41TimeStore.projectMatchesCaseFilter($0, now: refNow, calendar: calendar)
        }.map(\.id))
    }

    let overdueByNode = matchedIDs(preset: .overdue, basis: .nodeDeadline)
    let next7ByNode = matchedIDs(preset: .next7Days, basis: .nodeDeadline)
    let monthByNode = matchedIDs(preset: .thisMonth, basis: .nodeDeadline)
    let quarterByNode = matchedIDs(preset: .thisQuarter, basis: .nodeDeadline)
    let yearByNode = matchedIDs(preset: .thisYear, basis: .nodeDeadline)
    let customSwappedByNode = matchedIDs(
        preset: .custom,
        basis: .nodeDeadline,
        customStart: d(2026, 6, 20),
        customEnd: d(2026, 5, 18)
    )
    check("41.2b 按节点期限（.nodeDeadline）覆盖全部预设：逾期/未来7天/本月/本季度/今年/倒置自定义",
          overdueByNode == Set([pOverdue.id])
          && next7ByNode == Set([pNext7.id])
          && monthByNode == Set([pOverdue.id, pNext7.id, pMonth.id])
          && quarterByNode == Set([pOverdue.id, pNext7.id, pMonth.id, pQuarter.id])
          && yearByNode == Set([pOverdue.id, pNext7.id, pMonth.id, pQuarter.id, pYear.id])
          && customSwappedByNode == Set([pNext7.id, pMonth.id, pQuarter.id]))

    let overdueByReg = matchedIDs(preset: .overdue, basis: .registrationDate)
    let next7ByReg = matchedIDs(preset: .next7Days, basis: .registrationDate)
    let monthByReg = matchedIDs(preset: .thisMonth, basis: .registrationDate)
    let quarterByReg = matchedIDs(preset: .thisQuarter, basis: .registrationDate)
    let yearByReg = matchedIDs(preset: .thisYear, basis: .registrationDate)
    let customSwappedByReg = matchedIDs(
        preset: .custom,
        basis: .registrationDate,
        customStart: d(2026, 6, 20),
        customEnd: d(2026, 5, 18)
    )
    check("41.2c 按登记日期（.registrationDate）覆盖全部预设且无登记日案件不命中",
          overdueByReg == Set([pOverdue.id])
          && next7ByReg == Set([pNext7.id])
          && monthByReg == Set([pNext7.id, pMonth.id])
          && quarterByReg == Set([pOverdue.id, pNext7.id, pMonth.id, pQuarter.id])
          && yearByReg == Set([pOverdue.id, pNext7.id, pMonth.id, pQuarter.id, pYear.id])
          && customSwappedByReg == Set([pNext7.id, pMonth.id, pQuarter.id])
          && !yearByReg.contains(pUndated.id))

    // 验证 scopedProjects 与 scopedNodes：.nodeDeadline 同步过滤节点，.registrationDate 保留命中案件全部节点
    s41TimeStore.caseFilter = SidebarCaseFilter(
        timePreset: .custom,
        timeBasis: .nodeDeadline,
        customStartDate: d(2026, 5, 25),
        customEndDate: d(2026, 5, 19)
    )
    let scopedNodeDeadlineProjects = Set(s41TimeStore.scopedProjects.map(\.id))
    let scopedNodeDeadlineNodes = Set(s41TimeStore.scopedNodes.map(\.id))
    s41TimeStore.caseFilter = SidebarCaseFilter(
        timePreset: .custom,
        timeBasis: .registrationDate,
        customStartDate: d(2026, 5, 17),
        customEndDate: d(2026, 5, 19)
    )
    let scopedRegProjects = Set(s41TimeStore.scopedProjects.map(\.id))
    let scopedRegNodes = Set(s41TimeStore.scopedNodes.map(\.id))
    // 再验证相对今天的 .overdue / .next7Days 直接驱动 scopedProjects 与 scopedNodes
    let liveTodayStart = calendar.startOfDay(for: Date())
    let livePast = calendar.date(byAdding: .day, value: -10, to: liveTodayStart)!
    let liveIn3Days = calendar.date(byAdding: .day, value: 3, to: liveTodayStart)!
    let liveIn40Days = calendar.date(byAdding: .day, value: 40, to: liveTodayStart)!
    let liveProjOverdue = Project(name: "实时逾期案", color: .orange, registrationDate: livePast)
    let liveProjSoon = Project(name: "实时临期案", color: .blue, registrationDate: liveIn3Days)
    let liveNodeOverdue = Node(title: "实时逾期", projectID: liveProjOverdue.id, kind: .milestone, status: .notStarted, start: livePast, end: livePast, includesTime: false)
    let liveNodeSoon = Node(title: "实时临期", projectID: liveProjSoon.id, kind: .milestone, status: .inProgress, start: liveIn3Days, end: liveIn3Days, includesTime: false)
    let liveNodeFar = Node(title: "实时远期", projectID: liveProjSoon.id, kind: .milestone, status: .notStarted, start: liveIn40Days, end: liveIn40Days, includesTime: false)
    let liveStore = AppStore(
        store: JSONFileStore(fileURL: tmp.appendingPathComponent("s41-live.json")),
        initialDataOverride: AppData(projects: [liveProjOverdue, liveProjSoon], nodes: [liveNodeOverdue, liveNodeSoon, liveNodeFar])
    )
    liveStore.caseFilter.timePreset = .next7Days
    let liveNext7Projects = Set(liveStore.scopedProjects.map(\.id))
    let liveNext7Nodes = Set(liveStore.scopedNodes.map(\.id))
    liveStore.caseFilter.timePreset = .overdue
    let liveOverdueNodes = Set(liveStore.scopedNodes.map(\.id))
    check("41.2d scopedProjects/scopedNodes 按 .nodeDeadline 精准收窄节点、按 .registrationDate 保留整案节点",
          scopedNodeDeadlineProjects == Set([pNext7.id])
          && scopedNodeDeadlineNodes == Set([nNext7.id])
          && !scopedNodeDeadlineNodes.contains(nDonePast.id)
          && scopedRegProjects == Set([pNext7.id])
          && scopedRegNodes == Set([nDonePast.id, nNext7.id])
          && liveNext7Projects == Set([liveProjSoon.id])
          && liveNext7Nodes == Set([liveNodeSoon.id])
          && liveOverdueNodes == Set([liveNodeOverdue.id]))

    // 41.3 全局人员筛选（当事人 + 经办人 + 多人并集 + deletePerson 清理 + filterByPerson + filterablePersonsGrouped）与三态案件状态筛选 + layoutScopeHash
    let partyA = Person(name: "华盛建工集团", kind: .legalEntity)
    let partyB = Person(name: "星河机电公司", kind: .legalEntity)
    let lawyerA = Person(name: "陈律师", kind: .lawyer, lawFirm: "金杜")
    let internalA = Person(name: "李项目经理", kind: .internalContact)
    let unusedPerson = Person(name: "未关联人员", kind: .natural)

    let cActive = Project(
        name: "在办案甲", color: .blue,
        parties: [PartyReference(personId: partyA.id, role: .plaintiff, side: .ours)],
        caseStatus: .active,
        handlers: [CaseHandlerReference(personId: lawyerA.id, role: .ourLawyer)]
    )
    let cMonitoring = Project(
        name: "监控案乙", color: .purple,
        parties: [
            PartyReference(personId: partyA.id, role: .applicant, side: .ours),
            PartyReference(personId: partyB.id, role: .respondent, side: .opposing),
        ],
        caseStatus: .monitoring,
        handlers: [CaseHandlerReference(personId: internalA.id, role: .internalContact)]
    )
    let cArchived = Project(
        name: "归档案丙", color: .green,
        parties: [PartyReference(personId: partyB.id, role: .defendant, side: .opposing)],
        caseStatus: .closed,
        handlers: [CaseHandlerReference(personId: lawyerA.id, role: .opposingLawyer)]
    )
    let s41Store = AppStore(
        store: JSONFileStore(fileURL: tmp.appendingPathComponent("s41-person-status.json")),
        initialDataOverride: AppData(
            projects: [cActive, cMonitoring, cArchived],
            nodes: [],
            persons: [partyA, partyB, lawyerA, internalA, unusedPerson]
        )
    )

    // 案件状态筛选 4 态验证（showArchivedProjects == false）+ applyingStatus: false 保留侧栏已归档分组
    s41Store.caseFilter = SidebarCaseFilter(statusFilter: .allActive)
    let stAllActive = Set(s41Store.scopedProjects.map(\.id))
    let archivedBypassWhenAllActive = s41Store.projectMatchesCaseFilter(
        cArchived,
        applyingSelection: false,
        applyingStatus: false
    ) && !s41Store.projectMatchesCaseFilter(
        cArchived,
        applyingSelection: false,
        applyingStatus: true
    )
    s41Store.caseFilter = SidebarCaseFilter(personIDs: [partyB.id], statusFilter: .allActive)
    let archivedBypassAppliesOtherCriteria = s41Store.projectMatchesCaseFilter(
        cArchived,
        applyingSelection: false,
        applyingStatus: false
    ) && !s41Store.projectMatchesCaseFilter(
        cActive,
        applyingSelection: false,
        applyingStatus: false
    )
    s41Store.caseFilter = SidebarCaseFilter(statusFilter: .activeOnly)
    let stActiveOnly = Set(s41Store.scopedProjects.map(\.id))
    let archivedExcludedOnActiveOnly = !s41Store.projectMatchesCaseFilter(
        cArchived,
        applyingSelection: false,
        applyingStatus: true
    )
    s41Store.caseFilter = SidebarCaseFilter(statusFilter: .monitoringOnly)
    let stMonitoringOnly = Set(s41Store.scopedProjects.map(\.id))
    s41Store.caseFilter = SidebarCaseFilter(statusFilter: .includingArchived)
    let stIncludingArchived = Set(s41Store.scopedProjects.map(\.id))
    check("41.3a CaseStatusFilter 四态精确驱动 scopedProjects 且 applyingStatus: false 保留已归档分组可浏览/可检索",
          stAllActive == Set([cActive.id, cMonitoring.id])
          && archivedBypassWhenAllActive
          && archivedBypassAppliesOtherCriteria
          && archivedExcludedOnActiveOnly
          && stActiveOnly == Set([cActive.id])
          && stMonitoringOnly == Set([cMonitoring.id])
          && stIncludingArchived == Set([cActive.id, cMonitoring.id, cArchived.id]))

    // 人员筛选：当事人 / 经办人 / 多人并集 / summaryParts(personNames:)
    s41Store.caseFilter = SidebarCaseFilter(personIDs: [partyB.id], statusFilter: .includingArchived)
    let byPartyB = Set(s41Store.scopedProjects.map(\.id))
    s41Store.caseFilter = SidebarCaseFilter(personIDs: [lawyerA.id], statusFilter: .includingArchived)
    let byLawyerA = Set(s41Store.scopedProjects.map(\.id))
    s41Store.caseFilter = SidebarCaseFilter(personIDs: [internalA.id])
    let byInternalA = Set(s41Store.scopedProjects.map(\.id))
    s41Store.caseFilter = SidebarCaseFilter(personIDs: [lawyerA.id, internalA.id])
    let byUnion = Set(s41Store.scopedProjects.map(\.id))
    let unionSummary = s41Store.caseFilter.summaryParts(personNames: s41Store.personNameMap)
    check("41.3b 人员筛选同时命中 parties 与 handlers、多人取并集并输出摘要",
          byPartyB == Set([cMonitoring.id, cArchived.id])
          && byLawyerA == Set([cActive.id, cArchived.id])
          && byInternalA == Set([cMonitoring.id])
          && byUnion == Set([cActive.id, cMonitoring.id])
          && unionSummary.contains { $0.contains("等 2 人") })

    // filterablePersonsGrouped 分组与涉案数降序排序（不含未关联人员）
    let grouped = s41Store.filterablePersonsGrouped
    let groupTitles = grouped.map(\.title)
    let allGroupedIDs = Set(grouped.flatMap { $0.persons.map(\.id) })
    let partyGroupIDs = grouped.first(where: { $0.title == "诉讼当事人" })?.persons.map(\.id) ?? []
    check("41.3c filterablePersonsGrouped 分为诉讼当事人/代理律师/内部联系人、按涉案数降序并过滤零引用人员",
          groupTitles == ["诉讼当事人", "代理律师", "内部联系人"]
          && !allGroupedIDs.contains(unusedPerson.id)
          && partyGroupIDs.count == 2
          && grouped.first(where: { $0.title == "代理律师" })?.persons.map(\.id) == [lawyerA.id]
          && grouped.first(where: { $0.title == "内部联系人" })?.persons.map(\.id) == [internalA.id])

    // filterByPerson 清理单案/案件集/多选聚焦并切换工作台
    s41Store.focusedProjectID = cActive.id
    s41Store.caseFilter.selectedProjectIDs = [cActive.id]
    s41Store.requestedView = nil
    s41Store.requestReturnToWorkspace = false
    s41Store.filterByPerson(lawyerA.id, switchToWorkspace: true)
    let filterByPersonOK = s41Store.focusedProjectID == nil
        && s41Store.focusedCaseGroupID == nil
        && s41Store.caseFilter.selectedProjectIDs.isEmpty
        && s41Store.caseFilter.personIDs == [lawyerA.id]
        && s41Store.requestedView == .network
        && s41Store.requestReturnToWorkspace

    // layoutScopeHash 对全部 6 个新维度敏感
    s41Store.resetCaseFilter()
    let baseHash = s41Store.layoutScopeHash
    s41Store.caseFilter.timePreset = .thisMonth
    let hTimePreset = s41Store.layoutScopeHash
    s41Store.caseFilter.timeBasis = .registrationDate
    let hTimeBasis = s41Store.layoutScopeHash
    s41Store.caseFilter.timePreset = .custom
    s41Store.caseFilter.customStartDate = d(2026, 1, 1)
    let hStart = s41Store.layoutScopeHash
    s41Store.caseFilter.customEndDate = d(2026, 12, 31)
    let hEnd = s41Store.layoutScopeHash
    s41Store.caseFilter.personIDs = [partyA.id]
    let hPerson = s41Store.layoutScopeHash
    s41Store.caseFilter.statusFilter = .monitoringOnly
    let hStatus = s41Store.layoutScopeHash
    let distinctHashes = Set([baseHash, hTimePreset, hTimeBasis, hStart, hEnd, hPerson, hStatus])

    // deletePerson 立即清理 caseFilter.personIDs 中的失效人员 ID
    s41Store.caseFilter.personIDs = [lawyerA.id, partyA.id]
    s41Store.deletePerson(id: lawyerA.id)
    let prunedAfterDelete = s41Store.caseFilter.personIDs == [partyA.id]
    // undo 恢复后再注入悬挂 ID 并验证 validateSelections 清理
    s41Store.undo()
    let phantomPersonID = UUID()
    s41Store.caseFilter.personIDs = [partyA.id, phantomPersonID]
    s41Store.redo()
    let prunedAfterValidate = s41Store.caseFilter.personIDs == [partyA.id]
    check("41.3d filterByPerson 聚焦复位、layoutScopeHash 全维度失效、deletePerson 与 validateSelections 清理失效 personIDs",
          filterByPersonOK
          && distinctHashes.count == 7
          && prunedAfterDelete
          && prunedAfterValidate)

    // 41.3e filterByPerson 清理旧筛选条件，并对仅涉归档案件的人员自动切换为 .includingArchived
    let activeContact = Person(name: "张主办", kind: .internalContact)
    let archivedOnlyContact = Person(name: "焦总", kind: .internalContact)
    let cActiveForContact = Project(
        name: "在办主案", color: .blue,
        caseStatus: .active,
        handlers: [CaseHandlerReference(personId: activeContact.id, role: .internalContact)]
    )
    let cArchivedForActive = Project(
        name: "归档兼案", color: .green,
        caseStatus: .closed,
        handlers: [CaseHandlerReference(personId: activeContact.id, role: .internalContact)]
    )
    let cArchivedOnly1 = Project(
        name: "历史归档案一", color: .orange,
        parties: [PartyReference(personId: archivedOnlyContact.id, role: .defendant, side: .opposing)],
        caseStatus: .closed
    )
    let cArchivedOnly2 = Project(
        name: "历史归档案二", color: .purple,
        caseStatus: .closed,
        handlers: [CaseHandlerReference(personId: archivedOnlyContact.id, role: .internalContact)]
    )
    let s41eStore = AppStore(
        store: JSONFileStore(fileURL: tmp.appendingPathComponent("s41e-filter-person-archived.json")),
        initialDataOverride: AppData(
            projects: [cActiveForContact, cArchivedForActive, cArchivedOnly1, cArchivedOnly2],
            nodes: [],
            persons: [activeContact, archivedOnlyContact]
        )
    )
    s41eStore.caseFilter = SidebarCaseFilter(
        searchText: "无关词",
        unit: "旧单位",
        stage: "执行",
        onlyWithActionableNodes: true,
        timePreset: .overdue,
        statusFilter: .monitoringOnly
    )
    s41eStore.filterByPerson(activeContact.id, switchToWorkspace: false)
    let activePersonFilterOK = s41eStore.caseFilter.personIDs == [activeContact.id]
        && s41eStore.caseFilter.statusFilter == .allActive
        && s41eStore.caseFilter.searchText.isEmpty
        && s41eStore.caseFilter.unit == nil
        && s41eStore.caseFilter.stage == nil
        && !s41eStore.caseFilter.onlyWithActionableNodes
        && s41eStore.caseFilter.timePreset == .all
        && Set(s41eStore.scopedProjects.map(\.id)) == Set([cActiveForContact.id])

    s41eStore.caseFilter.timePreset = .thisMonth
    s41eStore.caseFilter.onlyWithActionableNodes = true
    s41eStore.filterByPerson(archivedOnlyContact.id, switchToWorkspace: true)
    let archivedOnlyFilterOK = s41eStore.caseFilter.personIDs == [archivedOnlyContact.id]
        && s41eStore.caseFilter.statusFilter == .includingArchived
        && s41eStore.caseFilter.timePreset == .all
        && !s41eStore.caseFilter.onlyWithActionableNodes
        && Set(s41eStore.scopedProjects.map(\.id)) == Set([cArchivedOnly1.id, cArchivedOnly2.id])
        && !s41eStore.scopedProjects.isEmpty
        && s41eStore.requestedView == .network
        && s41eStore.requestReturnToWorkspace
    check("41.3e filterByPerson 清空冲突旧筛选，在办人员保持 .allActive，仅涉归档人员自动切为 .includingArchived 且 scopedProjects 非空",
          activePersonFilterOK && archivedOnlyFilterOK)

    // 41.3f 诉讼身份（PartyRole）多选筛选：按 effectivePartyRole 匹配（双边案件不误命中对端身份）、摘要与计数/哈希联动
    let roleOurSide = Person(name: "我方公司", kind: .legalEntity)
    let roleOpposingSide = Person(name: "对方公司", kind: .legalEntity)
    let cBilateralDefendant = Project(
        name: "双边被诉案", color: .pink,
        parties: [
            PartyReference(personId: roleOpposingSide.id, role: .plaintiff, side: .opposing),
            PartyReference(personId: roleOurSide.id, role: .defendant, side: .ours),
        ],
        caseStatus: .active
    )
    let cPlaintiffCase = Project(
        name: "原告主诉案", color: .blue,
        parties: [
            PartyReference(personId: roleOurSide.id, role: .plaintiff, side: .ours),
            PartyReference(personId: roleOpposingSide.id, role: .defendant, side: .opposing),
        ],
        caseStatus: .active
    )
    let cApplicantCase = Project(
        name: "申请人仲裁案", color: .teal,
        parties: [PartyReference(personId: roleOurSide.id, role: .applicant, side: .ours)],
        caseStatus: .monitoring
    )
    let cUnassignedRoleCase = Project(
        name: "未定身份案", color: .orange,
        caseStatus: .active
    )
    let s41RoleStore = AppStore(
        store: JSONFileStore(fileURL: tmp.appendingPathComponent("s41f-party-role.json")),
        initialDataOverride: AppData(
            projects: [cBilateralDefendant, cPlaintiffCase, cApplicantCase, cUnassignedRoleCase],
            nodes: [],
            persons: [roleOurSide, roleOpposingSide]
        )
    )
    let hashEmptyRoles = s41RoleStore.layoutScopeHash
    s41RoleStore.caseFilter = SidebarCaseFilter(partyRoles: [.defendant])
    let defMatched = Set(s41RoleStore.scopedProjects.map(\.id))
    let hashDef = s41RoleStore.layoutScopeHash
    s41RoleStore.caseFilter = SidebarCaseFilter(partyRoles: [.plaintiff])
    let plfMatched = Set(s41RoleStore.scopedProjects.map(\.id))
    s41RoleStore.caseFilter = SidebarCaseFilter(partyRoles: [.defendant, .applicant])
    let multiMatched = Set(s41RoleStore.scopedProjects.map(\.id))
    let hashMulti = s41RoleStore.layoutScopeHash
    let twoRoleSummary = s41RoleStore.caseFilter.summaryParts
    let twoRoleCount = s41RoleStore.caseFilter.activePopoverCriteriaCount
    let twoRoleHasCriteria = s41RoleStore.caseFilter.hasFilterCriteria
    s41RoleStore.caseFilter = SidebarCaseFilter(partyRoles: [.plaintiff, .defendant, .applicant])
    let threeRoleSummary = s41RoleStore.caseFilter.summaryParts
    check("41.3f SidebarCaseFilter.partyRoles 按 effectivePartyRole 多选并集过滤（双边案不误命中对端）、更新计数/摘要与 layoutScopeHash",
          cBilateralDefendant.effectivePartyRole == .defendant
          && defMatched == Set([cBilateralDefendant.id])
          && plfMatched == Set([cPlaintiffCase.id])
          && !plfMatched.contains(cBilateralDefendant.id)
          && multiMatched == Set([cBilateralDefendant.id, cApplicantCase.id])
          && twoRoleCount == 1
          && twoRoleHasCriteria
          && twoRoleSummary.contains("被告/申请人")
          && threeRoleSummary.contains("原告 等 3 身份")
          && Set([hashEmptyRoles, hashDef, hashMulti]).count == 3)

    // 41.4 150 轮 SplitMix64 属性测试：随机跨年分布下 earlierStep / laterStep 单调性与必然终止
    let baseEpoch = d(2020, 1, 1, hour: 0)
    checkProperty("41.4 150 轮随机跨年时间轴步进导航：earlierStep/laterStep 单调性、极值有序性与有界终止", seed: 0x4104_2026, trials: 150) { rng, trial in
        let count = rng.nextInt(in: 12...60)
        let pxPerDay: CGFloat = 1.5
        let tolerance: CGFloat = 8
        let viewW = CGFloat(rng.nextInt(in: 160...600))
        var markers: [TimelineViewportMarker] = []
        markers.reserveCapacity(count)

        for _ in 0..<count {
            let startDay = rng.nextInt(in: 0...3650)
            let spanDays = rng.nextInt(in: 0...90)
            let sDate = calendar.date(byAdding: .day, value: startDay, to: baseEpoch)!
            let eDate = calendar.date(byAdding: .day, value: startDay + spanDays, to: baseEpoch)!
            let minX = CGFloat(startDay) * pxPerDay
            let maxX = minX + max(16, CGFloat(spanDays) * pxPerDay)
            markers.append(TimelineViewportMarker(
                nodeID: rng.nextUUID(),
                minX: minX,
                maxX: maxX,
                startDate: sDate,
                endDate: eDate
            ))
        }

        let startMinX = CGFloat(rng.nextInt(in: 0...5400))
        let initial = TimelineViewportMath.offscreenSummary(
            markers: markers,
            visibleMinX: startMinX,
            visibleMaxX: startMinX + viewW,
            tolerance: tolerance
        )

        if initial.earlierCount > 0 {
            guard let stepX = initial.earlierStepX,
                  let stepDate = initial.earlierStepDate,
                  let extDate = initial.earlierDate else {
                return "trial \(trial): earlierCount > 0 but step/extreme nil"
            }
            if stepX >= startMinX + tolerance {
                return "trial \(trial): earlierStepX (\(stepX)) not strictly left of visibleMinX+tol"
            }
            if extDate > stepDate {
                return "trial \(trial): earlierDate > earlierStepDate"
            }
        } else if initial.earlierStepX != nil || initial.earlierStepDate != nil || initial.earlierDate != nil {
            return "trial \(trial): earlierCount == 0 but earlier fields non-nil"
        }

        if initial.laterCount > 0 {
            guard let stepX = initial.laterStepX,
                  let stepDate = initial.laterStepDate,
                  let extDate = initial.laterDate else {
                return "trial \(trial): laterCount > 0 but step/extreme nil"
            }
            if stepX <= startMinX + viewW - tolerance {
                return "trial \(trial): laterStepX (\(stepX)) not strictly right of visibleMaxX-tol"
            }
            if stepDate > extDate {
                return "trial \(trial): laterStepDate > laterDate"
            }
        } else if initial.laterStepX != nil || initial.laterStepDate != nil || initial.laterDate != nil {
            return "trial \(trial): laterCount == 0 but later fields non-nil"
        }

        // 向更早迭代步进：earlierCount 严格递减、earlierStepX 严格递减、必然在 <= count 步内终止
        var vMin = startMinX
        var prevCount = Int.max
        var prevStepX = CGFloat.infinity
        var steps = 0
        while true {
            let s = TimelineViewportMath.offscreenSummary(
                markers: markers,
                visibleMinX: vMin,
                visibleMaxX: vMin + viewW,
                tolerance: tolerance
            )
            if s.earlierCount == 0 { break }
            guard let stepX = s.earlierStepX else {
                return "trial \(trial): missing earlierStepX at step \(steps)"
            }
            if s.earlierCount >= prevCount {
                return "trial \(trial): earlierCount did not strictly decrease (\(prevCount) -> \(s.earlierCount))"
            }
            if stepX >= prevStepX {
                return "trial \(trial): earlierStepX did not strictly decrease (\(prevStepX) -> \(stepX))"
            }
            prevCount = s.earlierCount
            prevStepX = stepX
            vMin = stepX - viewW / 2
            steps += 1
            if steps > markers.count {
                return "trial \(trial): earlier stepping exceeded marker count (\(steps))"
            }
        }

        // 向更晚迭代步进：laterCount 严格递减、laterStepX 严格递增、必然在 <= count 步内终止
        vMin = startMinX
        prevCount = Int.max
        prevStepX = -CGFloat.infinity
        steps = 0
        while true {
            let s = TimelineViewportMath.offscreenSummary(
                markers: markers,
                visibleMinX: vMin,
                visibleMaxX: vMin + viewW,
                tolerance: tolerance
            )
            if s.laterCount == 0 { break }
            guard let stepX = s.laterStepX else {
                return "trial \(trial): missing laterStepX at step \(steps)"
            }
            if s.laterCount >= prevCount {
                return "trial \(trial): laterCount did not strictly decrease (\(prevCount) -> \(s.laterCount))"
            }
            if stepX <= prevStepX {
                return "trial \(trial): laterStepX did not strictly increase (\(prevStepX) -> \(stepX))"
            }
            prevCount = s.laterCount
            prevStepX = stepX
            vMin = stepX - viewW / 2
            steps += 1
            if steps > markers.count {
                return "trial \(trial): later stepping exceeded marker count (\(steps))"
            }
        }
        return nil
    }
    _ = anchorNow
}

// MARK: - Section 42: PartySide Synchronization, Lawyer Represented Party Binding & Payment Direction Flip

@MainActor
private func runSection42PartySideSyncChecks(tmp: URL, calendar: Calendar, anchorNow: Date) {
    // 42.1 CaseSideSync 纯函数：收付方向推断、阵营/角色/方向翻转与律师角色联动
    let pOurPlaintiff = PartyReference(personId: UUID(), role: .plaintiff, side: .ours)
    let pOurDefendant = PartyReference(personId: UUID(), role: .defendant, side: .ours)
    let pOurThird = PartyReference(personId: UUID(), role: .thirdParty, side: .ours)
    let pOppPlaintiff = PartyReference(personId: UUID(), role: .plaintiff, side: .opposing)
    let pOppDefendant = PartyReference(personId: UUID(), role: .defendant, side: .opposing)
    let pOtherPlaintiff = PartyReference(personId: UUID(), role: .plaintiff, side: .other)

    let claimantRoles: [PartyRole] = [.plaintiff, .applicant, .appellant, .enforcementApplicant]
    let debtorRoles: [PartyRole] = [.defendant, .respondent, .appellee, .enforcementDebtor]
    let oursClaimantOK = claimantRoles.allSatisfy {
        CaseSideSync.inferredPaymentDirection(from: [($0, .ours)]) == .receivable
    }
    let oursDebtorOK = debtorRoles.allSatisfy {
        CaseSideSync.inferredPaymentDirection(from: [($0, .ours)]) == .payable
    }
    let opposingInvertedOK = claimantRoles.allSatisfy {
        CaseSideSync.inferredPaymentDirection(from: [($0, .opposing)]) == .payable
    } && debtorRoles.allSatisfy {
        CaseSideSync.inferredPaymentDirection(from: [($0, .opposing)]) == .receivable
    }
    let priorityAndFallbackOK =
        CaseSideSync.inferredPaymentDirection(from: [pOppPlaintiff, pOurPlaintiff]) == .receivable
        && CaseSideSync.inferredPaymentDirection(from: [pOurThird, pOurDefendant]) == .payable
        && CaseSideSync.inferredPaymentDirection(from: [pOurThird, pOppPlaintiff]) == .payable
        && CaseSideSync.inferredPaymentDirection(from: [pOurThird, pOppDefendant]) == .receivable
        && CaseSideSync.inferredPaymentDirection(from: [pOurThird, pOtherPlaintiff]) == nil
        && CaseSideSync.inferredPaymentDirection(from: [(nil, .ours), (nil, .opposing)]) == nil

    let flipRulesOK =
        CaseSideSync.flippedSide(.ours) == .opposing
        && CaseSideSync.flippedSide(.opposing) == .ours
        && CaseSideSync.flippedSide(.other) == .other
        && CaseSideSync.flippedSide(nil) == nil
        && CaseSideSync.flippedLawyerRole(.ourLawyer) == .opposingLawyer
        && CaseSideSync.flippedLawyerRole(.opposingLawyer) == .ourLawyer
        && CaseSideSync.flippedLawyerRole(.internalContact) == .internalContact
        && CaseSideSync.flippedDirection(.receivable) == .payable
        && CaseSideSync.flippedDirection(.payable) == .receivable
        && CaseSideSync.flippedDirection(nil) == nil

    let syncRoleOK =
        CaseSideSync.syncedLawyerRole(for: .ours, currentRole: .opposingLawyer) == .ourLawyer
        && CaseSideSync.syncedLawyerRole(for: .opposing, currentRole: .ourLawyer) == .opposingLawyer
        && CaseSideSync.syncedLawyerRole(for: .other, currentRole: .ourLawyer) == .ourLawyer
        && CaseSideSync.syncedLawyerRole(for: nil, currentRole: .opposingLawyer) == .opposingLawyer
        && CaseSideSync.syncedLawyerRole(for: .ours, currentRole: .internalContact) == .internalContact
        && CaseSideSync.syncedLawyerRole(for: .opposing, currentRole: .internalContact) == .internalContact

    let canRepresentOK =
        CaseSideSync.canRepresent(role: .ourLawyer, partySide: .ours) == true
        && CaseSideSync.canRepresent(role: .ourLawyer, partySide: .opposing) == false
        && CaseSideSync.canRepresent(role: .ourLawyer, partySide: .other) == true
        && CaseSideSync.canRepresent(role: .ourLawyer, partySide: nil) == true
        && CaseSideSync.canRepresent(role: .opposingLawyer, partySide: .ours) == false
        && CaseSideSync.canRepresent(role: .opposingLawyer, partySide: .opposing) == true
        && CaseSideSync.canRepresent(role: .opposingLawyer, partySide: .other) == true
        && CaseSideSync.canRepresent(role: .opposingLawyer, partySide: nil) == true
        && CaseSideSync.canRepresent(role: .internalContact, partySide: .ours) == false
        && CaseSideSync.canRepresent(role: .internalContact, partySide: .opposing) == false
        && CaseSideSync.canRepresent(role: .internalContact, partySide: .other) == false
        && CaseSideSync.canRepresent(role: .internalContact, partySide: nil) == false

    check("42.1 CaseSideSync 推断、翻转、律师角色联动与 canRepresent 阵营兼容规则（含 .other / .internalContact 不变性）",
          oursClaimantOK && oursDebtorOK && opposingInvertedOK && priorityAndFallbackOK && flipRulesOK && syncRoleOK && canRepresentOK)

    // 42.2 Project.primaryParty 优先首个 .ours，缺失时回退 .first
    let oppPersonID = UUID()
    let ourPersonID = UUID()
    let otherPersonID = UUID()
    let nameMap = [
        oppPersonID: "甲对方公司",
        ourPersonID: "我方集团",
        otherPersonID: "第三人机构",
    ]
    let projOursSecond = Project(
        name: "对方在前的案件",
        color: .blue,
        parties: [
            PartyReference(personId: oppPersonID, role: .plaintiff, side: .opposing),
            PartyReference(personId: ourPersonID, role: .defendant, side: .ours),
        ]
    )
    let projNoOurs = Project(
        name: "无我方标记案件",
        color: .purple,
        parties: [
            PartyReference(personId: oppPersonID, role: .plaintiff, side: .opposing),
            PartyReference(personId: otherPersonID, role: .thirdParty, side: .other),
        ]
    )
    let projEmptyParties = Project(name: "空当事人案件", color: .teal, parties: [])
    check("42.2 Project.primaryParty 优先首个 .ours 当事人，无 .ours 时回退 .first",
          projOursSecond.primaryParty?.personId == ourPersonID
          && projOursSecond.effectivePartySide == .ours
          && projOursSecond.effectivePartyRole == .defendant
          && projOursSecond.partyDisplayText(personNames: nameMap) == "被告 我方集团"
          && projNoOurs.primaryParty?.personId == oppPersonID
          && projNoOurs.effectivePartySide == .opposing
          && projNoOurs.partyDisplayText(personNames: nameMap) == "原告 甲对方公司"
          && projEmptyParties.primaryParty == nil)

    // 42.3 CaseHandlerReference.representedPartyPersonId Codable 往返、v4 向后兼容解码、sanitized()/saveProjectFromEditor 跨阵营清洗与 deletePerson 级联清理
    let s42PartyA = Person(name: "华盛建工", kind: .legalEntity)
    let s42PartyB = Person(name: "鼎泰开发", kind: .legalEntity)
    let s42PartyOther = Person(name: "第三人银行", kind: .legalEntity)
    let s42Lawyer = Person(name: "陈律师", kind: .lawyer, lawFirm: "金杜律所")
    let s42Lawyer2 = Person(name: "吴律师", kind: .lawyer, lawFirm: "中伦律所")
    let s42Lawyer3 = Person(name: "孙律师", kind: .lawyer, lawFirm: "君合律所")
    let s42Internal = Person(name: "周联系人", kind: .internalContact)
    let s42GhostPartyID = UUID()

    let boundRef = CaseHandlerReference(
        personId: s42Lawyer.id,
        role: .ourLawyer,
        note: "主办",
        representedPartyPersonId: s42PartyA.id
    )
    let encodedRef = try! JSONEncoder().encode(boundRef)
    let decodedRef = try! JSONDecoder().decode(CaseHandlerReference.self, from: encodedRef)

    let legacyV4HandlerJSON = """
    {"personId":"\(s42Lawyer.id.uuidString)","role":"ourLawyer","note":"旧版无代理字段"}
    """
    let decodedLegacyRef = try! JSONDecoder().decode(
        CaseHandlerReference.self,
        from: Data(legacyV4HandlerJSON.utf8)
    )

    let dirtyData = AppData(
        projects: [
            Project(
                name: "清洗验证案",
                color: .blue,
                parties: [
                    PartyReference(personId: s42PartyA.id, role: .plaintiff, side: .ours),
                    PartyReference(personId: s42PartyB.id, role: .defendant, side: .opposing),
                    PartyReference(personId: s42PartyOther.id, role: .thirdParty, side: .other),
                ],
                handlers: [
                    // 重复 (personId, role)：首条 nil，次条有合法绑定 → 去重后应保留合法绑定
                    CaseHandlerReference(personId: s42Lawyer.id, role: .ourLawyer, note: "主办", representedPartyPersonId: nil),
                    CaseHandlerReference(personId: s42Lawyer.id, role: .ourLawyer, note: "重复", representedPartyPersonId: s42PartyA.id),
                    // 悬空 representedPartyPersonId（不在本案 parties 中）→ 置 nil
                    CaseHandlerReference(personId: s42Lawyer.id, role: .opposingLawyer, representedPartyPersonId: s42GhostPartyID),
                    // 跨阵营矛盾：我方律师代理对方当事人 → 置 nil
                    CaseHandlerReference(personId: s42Lawyer2.id, role: .ourLawyer, representedPartyPersonId: s42PartyB.id),
                    // 跨阵营矛盾：对方律师代理我方当事人 → 置 nil
                    CaseHandlerReference(personId: s42Lawyer2.id, role: .opposingLawyer, representedPartyPersonId: s42PartyA.id),
                    // 合法绑定：我方律师代理 .other 第三人 → 保留
                    CaseHandlerReference(personId: s42Lawyer3.id, role: .ourLawyer, representedPartyPersonId: s42PartyOther.id),
                    // 内部联系人带有 representedPartyPersonId → 强制置 nil
                    CaseHandlerReference(personId: s42Internal.id, role: .internalContact, representedPartyPersonId: s42PartyA.id),
                ]
            ),
        ],
        nodes: [],
        persons: [s42PartyA, s42PartyB, s42PartyOther, s42Lawyer, s42Lawyer2, s42Lawyer3, s42Internal]
    )
    let cleanedData = dirtyData.sanitized()
    let cleanedHandlers = cleanedData.projects[0].handlers
    let cleanedOurLawyer = cleanedHandlers.first { $0.personId == s42Lawyer.id && $0.role == .ourLawyer }
    let cleanedOppLawyer = cleanedHandlers.first { $0.personId == s42Lawyer.id && $0.role == .opposingLawyer }
    let cleanedCrossOur = cleanedHandlers.first { $0.personId == s42Lawyer2.id && $0.role == .ourLawyer }
    let cleanedCrossOpp = cleanedHandlers.first { $0.personId == s42Lawyer2.id && $0.role == .opposingLawyer }
    let cleanedOtherBound = cleanedHandlers.first { $0.personId == s42Lawyer3.id && $0.role == .ourLawyer }
    let cleanedInternal = cleanedHandlers.first { $0.personId == s42Internal.id && $0.role == .internalContact }

    let delStore = AppStore(
        store: JSONFileStore(fileURL: tmp.appendingPathComponent("s42-delete-party.json")),
        initialDataOverride: cleanedData
    )
    let delProjID = delStore.data.projects[0].id
    // saveProjectFromEditor：1) 直接传入跨阵营 handlerInputs 被拒绝置 nil；2) 仅改 parties 阵营且 resolvedHandlers == nil 时自动清空失效绑定
    let crossRejectSaved = delStore.saveProjectFromEditor(
        existingProjectID: delProjID,
        input: ProjectEditorInput(
            name: "清洗验证案",
            color: .blue,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [
                ProjectEditorPartyInput(existingPersonID: s42PartyA.id, newPersonName: nil, role: .plaintiff, side: .ours),
                ProjectEditorPartyInput(existingPersonID: s42PartyB.id, newPersonName: nil, role: .defendant, side: .opposing),
            ],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false,
            handlerInputs: [
                ProjectEditorHandlerInput(
                    existingPersonID: s42Lawyer.id,
                    newPersonName: nil,
                    role: .ourLawyer,
                    representedPartyDraftIndex: 0
                ),
                ProjectEditorHandlerInput(
                    existingPersonID: s42Lawyer2.id,
                    newPersonName: nil,
                    role: .ourLawyer,
                    representedPartyDraftIndex: 1 // 跨阵营：我方律师指向对方当事人 → 必须置 nil
                ),
            ]
        )
    )
    let crossRejectOK = crossRejectSaved?.handlers.first(where: { $0.personId == s42Lawyer.id })?.representedPartyPersonId == s42PartyA.id
        && crossRejectSaved?.handlers.first(where: { $0.personId == s42Lawyer2.id })?.representedPartyPersonId == nil

    // 仅翻转 partyA 阵营为 .opposing 且不传 handlerInputs/handlers（resolvedHandlers == nil）→ s42Lawyer 的绑定必须自动置 nil
    let partiesOnlyFlipSaved = delStore.saveProjectFromEditor(
        existingProjectID: delProjID,
        input: ProjectEditorInput(
            name: "清洗验证案",
            color: .blue,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [
                ProjectEditorPartyInput(existingPersonID: s42PartyA.id, newPersonName: nil, role: .plaintiff, side: .opposing),
                ProjectEditorPartyInput(existingPersonID: s42PartyB.id, newPersonName: nil, role: .defendant, side: .ours),
            ],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false
        )
    )
    let partiesOnlyFlipOK = partiesOnlyFlipSaved?.handlers.first(where: { $0.personId == s42Lawyer.id })?.representedPartyPersonId == nil

    // 还原到 cleanedData 验证 deletePerson 级联清理与撤销恢复
    let delStore2 = AppStore(
        store: JSONFileStore(fileURL: tmp.appendingPathComponent("s42-delete-party-2.json")),
        initialDataOverride: cleanedData
    )
    delStore2.deletePerson(id: s42PartyA.id)
    let lawyerAfterPartyDelete = delStore2.data.projects[0].handlers.first {
        $0.personId == s42Lawyer.id && $0.role == .ourLawyer
    }
    delStore2.undo()
    let lawyerAfterUndo = delStore2.data.projects[0].handlers.first {
        $0.personId == s42Lawyer.id && $0.role == .ourLawyer
    }
    check("42.3 representedPartyPersonId 编解码往返、v4 兼容、sanitized()/saveProjectFromEditor 跨阵营清洗与 deletePerson 级联置空及撤销",
          decodedRef == boundRef
          && decodedLegacyRef.representedPartyPersonId == nil
          && decodedLegacyRef.note == "旧版无代理字段"
          && cleanedHandlers.count == 6
          && cleanedOurLawyer?.representedPartyPersonId == s42PartyA.id
          && cleanedOppLawyer?.representedPartyPersonId == nil
          && cleanedCrossOur?.representedPartyPersonId == nil
          && cleanedCrossOpp?.representedPartyPersonId == nil
          && cleanedOtherBound?.representedPartyPersonId == s42PartyOther.id
          && cleanedInternal?.representedPartyPersonId == nil
          && crossRejectOK
          && partiesOnlyFlipOK
          && lawyerAfterPartyDelete != nil
          && lawyerAfterPartyDelete?.representedPartyPersonId == nil
          && lawyerAfterUndo?.representedPartyPersonId == s42PartyA.id)

    // 42.4 saveProjectFromEditor 解析 representedPartyDraftIndex + flipPaymentNodeDirections 单帧原子落盘与单步 ⌘Z 撤销
    let s42EditorStore = AppStore(
        store: JSONFileStore(fileURL: tmp.appendingPathComponent("s42-editor.json")),
        useSeedOnly: false
    )
    let controlProj = Project(name: "对照他案", color: .green)
    let controlNode = Node(
        title: "他案应收节点",
        projectID: controlProj.id,
        kind: .milestone,
        status: .notStarted,
        start: anchorNow,
        end: anchorNow,
        amount: 50_000,
        paymentDirection: .receivable
    )
    let s42CreateInput = ProjectEditorInput(
        name: "阵营同步演示案",
        color: .blue,
        customColorHex: nil,
        caseNumber: nil,
        court: nil,
        parties: [
            // 前置空草稿行，验证按输入下标精准映射不偏移
            ProjectEditorPartyInput(existingPersonID: nil, newPersonName: "   ", role: .thirdParty, side: .other),
            ProjectEditorPartyInput(existingPersonID: nil, newPersonName: "苏安安装集团", role: .plaintiff, side: .ours),
            ProjectEditorPartyInput(existingPersonID: nil, newPersonName: "宏达置业公司", role: .defendant, side: .opposing),
        ],
        blueprintID: nil,
        folderPath: nil,
        folderBookmarkData: nil,
        isArchived: false,
        financials: CaseFinancials(claimAmount: 800_000, direction: .receivable),
        handlerInputs: [
            ProjectEditorHandlerInput(
                existingPersonID: nil,
                newPersonName: "林主办律师",
                newPersonLawFirm: "金禾律所",
                role: .ourLawyer,
                note: "一审主办",
                representedPartyDraftIndex: 1
            ),
            ProjectEditorHandlerInput(
                existingPersonID: nil,
                newPersonName: "赵对方律师",
                role: .opposingLawyer,
                representedPartyDraftIndex: 2
            ),
            ProjectEditorHandlerInput(
                existingPersonID: nil,
                newPersonName: "钱内联",
                role: .internalContact,
                representedPartyDraftIndex: 1 // 内部联系人必须强制置 nil
            ),
        ]
    )
    let createdProj = s42EditorStore.saveProjectFromEditor(existingProjectID: nil, input: s42CreateInput)
    let newOurParty = s42EditorStore.data.persons.first { $0.name == "苏安安装集团" }
    let newOppParty = s42EditorStore.data.persons.first { $0.name == "宏达置业公司" }
    let linHandler = createdProj?.handlers.first { $0.role == .ourLawyer }
    let zhaoHandler = createdProj?.handlers.first { $0.role == .opposingLawyer }
    let qianHandler = createdProj?.handlers.first { $0.role == .internalContact }
    let createBindingOK = createdProj != nil
        && s42EditorStore.undoStack.count == 1
        && newOurParty != nil && newOppParty != nil
        && linHandler?.representedPartyPersonId == newOurParty?.id
        && zhaoHandler?.representedPartyPersonId == newOppParty?.id
        && qianHandler?.representedPartyPersonId == nil

    // 注入 3 个本案节点（2 个带方向，1 个无方向）及 1 个他案节点
    let targetProjID = createdProj!.id
    let payNode1 = Node(
        title: "首期收款",
        projectID: targetProjID,
        kind: .milestone,
        status: .notStarted,
        start: anchorNow,
        end: anchorNow,
        amount: 300_000,
        paymentDirection: .receivable
    )
    let payNode2 = Node(
        title: "反诉应付补偿",
        projectID: targetProjID,
        kind: .milestone,
        status: .notStarted,
        start: anchorNow,
        end: anchorNow,
        amount: 40_000,
        paymentDirection: .payable
    )
    let nonPayNode = Node(
        title: "一审开庭",
        projectID: targetProjID,
        kind: .milestone,
        status: .notStarted,
        start: anchorNow,
        end: anchorNow,
        paymentDirection: nil
    )
    let seededFlipData = AppData(
        projects: s42EditorStore.data.projects + [controlProj],
        nodes: [payNode1, payNode2, nonPayNode, controlNode],
        persons: s42EditorStore.data.persons
    )
    let flipStore = AppStore(
        store: JSONFileStore(fileURL: tmp.appendingPathComponent("s42-flip.json")),
        initialDataOverride: seededFlipData
    )
    let paymentCountBefore = flipStore.paymentDirectionNodeCount(in: targetProjID)
    let undoCountBeforeFlip = flipStore.undoStack.count

    let swappedEditInput = ProjectEditorInput(
        name: "阵营同步演示案",
        color: .blue,
        customColorHex: nil,
        caseNumber: nil,
        court: nil,
        parties: [
            ProjectEditorPartyInput(existingPersonID: newOurParty!.id, newPersonName: nil, role: .plaintiff, side: .opposing),
            ProjectEditorPartyInput(existingPersonID: newOppParty!.id, newPersonName: nil, role: .defendant, side: .ours),
        ],
        blueprintID: nil,
        folderPath: nil,
        folderBookmarkData: nil,
        isArchived: false,
        financials: CaseFinancials(claimAmount: 800_000, direction: .payable),
        handlerInputs: [
            ProjectEditorHandlerInput(
                existingPersonID: linHandler!.personId,
                newPersonName: nil,
                role: .opposingLawyer,
                note: "一审主办",
                representedPartyDraftIndex: 0
            ),
            ProjectEditorHandlerInput(
                existingPersonID: zhaoHandler!.personId,
                newPersonName: nil,
                role: .ourLawyer,
                representedPartyDraftIndex: 1
            ),
            ProjectEditorHandlerInput(
                existingPersonID: qianHandler!.personId,
                newPersonName: nil,
                role: .internalContact
            ),
        ],
        flipPaymentNodeDirections: true
    )
    let updatedProj = flipStore.saveProjectFromEditor(existingProjectID: targetProjID, input: swappedEditInput)
    let flipAppliedOK = updatedProj != nil
        && flipStore.undoStack.count == undoCountBeforeFlip + 1
        && paymentCountBefore == 2
        && flipStore.node(with: payNode1.id)?.paymentDirection == .payable
        && flipStore.node(with: payNode2.id)?.paymentDirection == .receivable
        && flipStore.node(with: nonPayNode.id)?.paymentDirection == nil
        && flipStore.node(with: controlNode.id)?.paymentDirection == .receivable
        && updatedProj?.financials?.direction == .payable
        && updatedProj?.primaryParty?.personId == newOppParty?.id
        && updatedProj?.handlers.first(where: { $0.personId == linHandler!.personId })?.role == .opposingLawyer
        && updatedProj?.handlers.first(where: { $0.personId == linHandler!.personId })?.representedPartyPersonId == newOurParty?.id

    // 单步 undo 同时恢复项目字段与全部款项节点的原收付方向
    flipStore.undo()
    let restoredProj = flipStore.project(with: targetProjID)
    let undoRestoredOK = flipStore.undoStack.count == undoCountBeforeFlip
        && restoredProj?.financials?.direction == .receivable
        && restoredProj?.primaryParty?.personId == newOurParty?.id
        && restoredProj?.handlers.first(where: { $0.personId == linHandler!.personId })?.role == .ourLawyer
        && flipStore.node(with: payNode1.id)?.paymentDirection == .receivable
        && flipStore.node(with: payNode2.id)?.paymentDirection == .payable
        && flipStore.node(with: nonPayNode.id)?.paymentDirection == nil
        && flipStore.node(with: controlNode.id)?.paymentDirection == .receivable

    flipStore.redo()
    let redoOK = flipStore.project(with: targetProjID)?.financials?.direction == .payable
        && flipStore.node(with: payNode1.id)?.paymentDirection == .payable
        && flipStore.node(with: payNode2.id)?.paymentDirection == .receivable

    check("42.4 saveProjectFromEditor 解析新建当事人 draftIndex 并单帧原子翻转款项节点方向且单步 ⌘Z 完整回滚",
          createBindingOK && flipAppliedOK && undoRestoredOK && redoOK)

    // 42.5 旧台账导入自动绑定律师所代理当事人 + StandardLedgerExporter Sheet 4 导出「代理：…」
    let s42LedgerBytes = XlsxWriter.makeMultiSheetXLSX(sheets: [
        XlsxSheetSpec(
            name: CaseLedgerCodec.primarySheetName,
            headers: CaseLedgerCodec.headers,
            rows: [
                [
                    .integer(1),
                    .text("二分公司"),
                    .text("王强 13700137000"),
                    .text("2026-03-01"),
                    .text("202603001"),
                    .text("苏州工业设备安装集团有限公司"),
                    .text("甲建筑有限公司"),
                    .text("否"),
                    .text(""),
                    .text("一审"),
                    .text("2026-05-10 开庭"),
                    .text("吴中法院"),
                    .text("建设工程施工合同纠纷"),
                    .text("项目：园区厂房工程\n尚欠工程款120万元"),
                    .text("(2026)苏0506民初101号"),
                    .text("江苏金禾律师事务所 张伟（主办）13800138000\n对方代理律师：李敏 13900139000"),
                ],
            ],
            columnWidths: CaseLedgerCodec.columnWidths
        ),
    ])
    let s42Book = try! XlsxReader.read(data: s42LedgerBytes)
    let s42ImportStore = AppStore(
        store: JSONFileStore(fileURL: tmp.appendingPathComponent("s42-ledger.json")),
        initialDataOverride: AppData.empty(template: .legal)
    )
    var s42ImportOpts = CaseLedgerImportOptions()
    s42ImportOpts.ourEntityKeyword = "苏州工业设备安装集团有限公司"
    s42ImportOpts.referenceDate = anchorNow
    let s42Plan = CaseLedgerCodec.planImport(
        workbook: s42Book,
        fileName: "s42-sync.xlsx",
        existingData: s42ImportStore.data,
        options: s42ImportOpts
    )
    _ = s42ImportStore.applyCaseLedgerImport(s42Plan)
    let importedProj = s42ImportStore.data.projects.first
    let importedOursID = importedProj?.parties.first(where: { $0.side == .ours })?.personId
    let importedOppID = importedProj?.parties.first(where: { $0.side == .opposing })?.personId
    let importedOurLawyer = importedProj?.handlers.first(where: { $0.role == .ourLawyer })
    let importedOppLawyer = importedProj?.handlers.first(where: { $0.role == .opposingLawyer })
    let importedInternal = importedProj?.handlers.first(where: { $0.role == .internalContact })

    // 幂等重导入不产生虚假变更
    let undoDepthAfterFirstImport = s42ImportStore.undoStack.count
    let s42Replan = CaseLedgerCodec.planImport(
        workbook: s42Book,
        fileName: "s42-sync.xlsx",
        existingData: s42ImportStore.data,
        options: s42ImportOpts
    )
    _ = s42ImportStore.applyCaseLedgerImport(s42Replan)
    let reimportIdempotent = s42ImportStore.undoStack.count == undoDepthAfterFirstImport

    let exportedFullXLSX = s42ImportStore.exportAllStandardLedgerXLSX(
        preset: .fullArchive,
        now: anchorNow,
        calendar: calendar
    )
    let exportedBook = try! XlsxReader.read(data: exportedFullXLSX)
    let sheet4 = exportedBook.sheets[3]
    let sheet4Rows = sheet4.rows.dropFirst()
    let noteCol = XlsxReader.columnName(
        for: (StandardLedgerExporter.participantsHeaders.firstIndex(of: "备注") ?? 10) + 1
    )
    let nameCol = XlsxReader.columnName(
        for: (StandardLedgerExporter.participantsHeaders.firstIndex(of: "姓名/主体名称") ?? 5) + 1
    )
    let ourLawyerRowNote = sheet4Rows.first(where: { $0.text(nameCol) == "张伟" })?.text(noteCol)
    let oppLawyerRowNote = sheet4Rows.first(where: { $0.text(nameCol) == "李敏" })?.text(noteCol)
    let internalRowNote = sheet4Rows.first(where: { $0.text(nameCol) == "王强" })?.text(noteCol)

    // 多我方共同原告台账：首次导入不猜绑（保持 nil）；手动绑定至第 2 位共同原告后按 .mergeByKey 重导保留自定义绑定且无虚假变更；
    // Sheet 4 备注已含「代理：…」时不重复拼接前缀。
    let multiPartyLedgerBytes = XlsxWriter.makeMultiSheetXLSX(sheets: [
        XlsxSheetSpec(
            name: CaseLedgerCodec.primarySheetName,
            headers: CaseLedgerCodec.headers,
            rows: [
                [
                    .integer(1),
                    .text("一分公司"),
                    .text("刘内联 13600136000"),
                    .text("2026-03-10"),
                    .text("202603099"),
                    .text("苏州工业设备安装集团有限公司\n苏州工业设备安装集团设备工程分公司"),
                    .text("乙建设有限公司"),
                    .text("否"),
                    .text(""),
                    .text("一审"),
                    .text("2026-06-01 开庭"),
                    .text("园区法院"),
                    .text("建设工程施工合同纠纷"),
                    .text("共同原告索赔200万元"),
                    .text("(2026)苏0591民初202号"),
                    .text("江苏金禾律师事务所 周主办律师 13500135000"),
                ],
            ],
            columnWidths: CaseLedgerCodec.columnWidths
        ),
    ])
    let multiPartyBook = try! XlsxReader.read(data: multiPartyLedgerBytes)
    let multiImportStore = AppStore(
        store: JSONFileStore(fileURL: tmp.appendingPathComponent("s42-ledger-multi.json")),
        initialDataOverride: AppData.empty(template: .legal)
    )
    var multiOpts = CaseLedgerImportOptions()
    multiOpts.ourEntityKeyword = "苏州工业设备安装集团"
    multiOpts.referenceDate = anchorNow
    let multiPlan1 = CaseLedgerCodec.planImport(
        workbook: multiPartyBook,
        fileName: "s42-multi.xlsx",
        existingData: multiImportStore.data,
        options: multiOpts
    )
    _ = multiImportStore.applyCaseLedgerImport(multiPlan1)
    let multiProj1 = multiImportStore.data.projects.first
    let multiOurParties = multiProj1?.parties.filter { $0.side == .ours } ?? []
    let multiInitialLawyer = multiProj1?.handlers.first(where: { $0.role == .ourLawyer })
    let multiNoAutoBindOK = multiOurParties.count == 2 && multiInitialLawyer?.representedPartyPersonId == nil

    // 手动将我方代理律师绑定到第 2 位共同原告，并验证 .mergeByKey 重导保留自定义绑定且不增加 undoStack
    let secondCoPlaintiffID = multiOurParties.count == 2 ? multiOurParties[1].personId : UUID()
    if let p = multiProj1, let lawyer = multiInitialLawyer {
        _ = multiImportStore.saveProjectFromEditor(
            existingProjectID: p.id,
            input: ProjectEditorInput(
                name: p.name,
                color: p.color,
                customColorHex: p.customColorHex,
                caseNumber: p.caseNumber,
                court: p.court,
                parties: p.parties.map {
                    ProjectEditorPartyInput(existingPersonID: $0.personId, newPersonName: nil, role: $0.role, side: $0.side)
                },
                blueprintID: nil,
                folderPath: p.folderPath,
                folderBookmarkData: p.folderBookmarkData,
                isArchived: p.isArchived,
                handlers: p.handlers.map { h in
                    if h.personId == lawyer.personId && h.role == .ourLawyer {
                        return CaseHandlerReference(
                            personId: h.personId,
                            role: h.role,
                            note: h.note,
                            representedPartyPersonId: secondCoPlaintiffID
                        )
                    }
                    return h
                }
            )
        )
    }
    let undoDepthBeforeMultiMerge = multiImportStore.undoStack.count
    let multiPlan2 = CaseLedgerCodec.planImport(
        workbook: multiPartyBook,
        fileName: "s42-multi.xlsx",
        existingData: multiImportStore.data,
        options: multiOpts
    )
    _ = multiImportStore.applyCaseLedgerImport(multiPlan2)
    let multiLawyerAfterMerge = multiImportStore.data.projects.first?.handlers.first(where: { $0.role == .ourLawyer })
    let multiMergePreservedOK = multiLawyerAfterMerge?.representedPartyPersonId == secondCoPlaintiffID
        && multiImportStore.undoStack.count == undoDepthBeforeMultiMerge

    // 验证 Sheet 4 对已含「代理：…」备注的律师不重复拼接前缀
    let dedupPersonA = Person(name: "华盛建工", kind: .legalEntity)
    let dedupLawyer1 = Person(name: "已含前缀律师", kind: .lawyer)
    let dedupLawyer2 = Person(name: "中段含代理律师", kind: .lawyer)
    let dedupData = AppData(
        projects: [
            Project(
                name: "备注去重测试案",
                color: .blue,
                parties: [PartyReference(personId: dedupPersonA.id, role: .plaintiff, side: .ours)],
                handlers: [
                    CaseHandlerReference(
                        personId: dedupLawyer1.id,
                        role: .ourLawyer,
                        note: "代理：华盛建工；一审主办",
                        representedPartyPersonId: dedupPersonA.id
                    ),
                    CaseHandlerReference(
                        personId: dedupLawyer2.id,
                        role: .ourLawyer,
                        note: "一审主办；代理：华盛建工",
                        representedPartyPersonId: dedupPersonA.id
                    ),
                ]
            ),
        ],
        nodes: [],
        persons: [dedupPersonA, dedupLawyer1, dedupLawyer2]
    )
    let dedupExportBytes = StandardLedgerExporter.exportXLSX(
        data: dedupData,
        preset: .fullArchive,
        now: anchorNow,
        calendar: calendar
    )
    let dedupSheet4Rows = try! XlsxReader.read(data: dedupExportBytes).sheets[3].rows.dropFirst()
    let dedupNote1 = dedupSheet4Rows.first(where: { $0.text(nameCol) == "已含前缀律师" })?.text(noteCol)
    let dedupNote2 = dedupSheet4Rows.first(where: { $0.text(nameCol) == "中段含代理律师" })?.text(noteCol)
    let sheet4NoDoublePrefixOK = dedupNote1 == "代理：华盛建工；一审主办"
        && dedupNote2 == "一审主办；代理：华盛建工"

    check("42.5 台账导入单主体自动绑定、多共同原告 .mergeByKey 保留自定义绑定且无虚假变更、Sheet 4 备注无重复「代理：」前缀",
          importedOursID != nil && importedOppID != nil
          && importedOurLawyer?.representedPartyPersonId == importedOursID
          && importedOppLawyer?.representedPartyPersonId == importedOppID
          && importedInternal?.representedPartyPersonId == nil
          && reimportIdempotent
          && sheet4.name == StandardLedgerExporter.participantsSheetName
          && ourLawyerRowNote == "代理：苏州工业设备安装集团有限公司；主办"
          && oppLawyerRowNote == "代理：甲建筑有限公司"
          && internalRowNote?.contains("代理：") == false
          && multiNoAutoBindOK
          && multiMergePreservedOK
          && sheet4NoDoublePrefixOK)

    // 42.6 150 轮 SplitMix64 属性测试：CaseSideSync 双重互换对合律、.internalContact / .other 不变性与 sanitized() 幂等性
    checkProperty("42.6 150 轮 CaseSideSync 对合律、不可变角色/阵营不变量与随机 v4 handler 绑定 sanitized() 幂等性", seed: 0x4206_2026, trials: 150) { rng, trial in
        let sidePool: [PartySide?] = [.ours, .opposing, .other, nil]
        let rolePool: [PartyRole?] = PartyRole.allCases.map(Optional.some) + [nil]
        let dirPool: [PaymentDirection?] = [.receivable, .payable, nil]

        let partyCount = rng.nextInt(in: 0...8)
        let parties: [(role: PartyRole?, side: PartySide?)] = (0..<partyCount).map { _ in
            (rng.pick(rolePool), rng.pick(sidePool))
        }
        let swappedOnce = parties.map { (role: $0.role, side: CaseSideSync.flippedSide($0.side)) }
        let swappedTwice = swappedOnce.map { (role: $0.role, side: CaseSideSync.flippedSide($0.side)) }
        for i in 0..<partyCount {
            if swappedTwice[i].side != parties[i].side {
                return "trial \(trial): party side double-flip failed at \(i)"
            }
            if parties[i].side == .other && swappedOnce[i].side != .other {
                return "trial \(trial): .other side mutated on swap"
            }
            if parties[i].side == nil && swappedOnce[i].side != nil {
                return "trial \(trial): nil side mutated on swap"
            }
        }

        let dir0 = CaseSideSync.inferredPaymentDirection(from: parties)
        let dir2 = CaseSideSync.inferredPaymentDirection(from: swappedTwice)
        if dir0 != dir2 {
            return "trial \(trial): inferredPaymentDirection not invariant under double swap"
        }

        for dir in dirPool {
            if CaseSideSync.flippedDirection(CaseSideSync.flippedDirection(dir)) != dir {
                return "trial \(trial): flippedDirection involution failed"
            }
        }

        for hRole in CaseHandlerRole.allCases {
            let flipped = CaseSideSync.flippedLawyerRole(hRole)
            if CaseSideSync.flippedLawyerRole(flipped) != hRole {
                return "trial \(trial): flippedLawyerRole involution failed for \(hRole)"
            }
            if hRole == .internalContact && flipped != .internalContact {
                return "trial \(trial): .internalContact mutated on flippedLawyerRole"
            }
            for side in sidePool {
                let synced = CaseSideSync.syncedLawyerRole(for: side, currentRole: hRole)
                if hRole == .internalContact && synced != .internalContact {
                    return "trial \(trial): .internalContact mutated on syncedLawyerRole"
                }
                if hRole != .internalContact {
                    if side == .ours && synced != .ourLawyer {
                        return "trial \(trial): syncedLawyerRole(.ours) != .ourLawyer"
                    }
                    if side == .opposing && synced != .opposingLawyer {
                        return "trial \(trial): syncedLawyerRole(.opposing) != .opposingLawyer"
                    }
                    if (side == .other || side == nil) && synced != hRole {
                        return "trial \(trial): syncedLawyerRole(.other/nil) mutated role"
                    }
                }
            }
        }

        // 随机 v4 AppData：校验 primaryParty 优先 .ours + sanitized() 清洗与幂等性
        let persons = (0..<rng.nextInt(in: 2...7)).map { idx in
            Person(id: rng.nextUUID(), name: "主体\(trial)_\(idx)", kind: rng.pick(PersonKind.allCases))
        }
        let danglingID = rng.nextUUID()
        let partyRefs: [PartyReference] = (0..<rng.nextInt(in: 0...5)).map { _ in
            PartyReference(
                personId: rng.pick(persons).id,
                role: rng.pick(rolePool),
                side: rng.pick(sidePool)
            )
        }
        let handlerRefs: [CaseHandlerReference] = (0..<rng.nextInt(in: 0...7)).map { _ in
            let repChoice: UUID?
            let roll = rng.nextInt(in: 0...3)
            if roll == 0 {
                repChoice = nil
            } else if roll == 1, !partyRefs.isEmpty {
                repChoice = rng.pick(partyRefs).personId
            } else if roll == 2 {
                repChoice = rng.pick(persons).id
            } else {
                repChoice = danglingID
            }
            return CaseHandlerReference(
                personId: rng.nextBool(probabilityPercent: 20) ? danglingID : rng.pick(persons).id,
                role: rng.pick(CaseHandlerRole.allCases),
                note: rng.nextBool() ? "备注" : nil,
                representedPartyPersonId: repChoice
            )
        }
        let rawData = AppData(
            projects: [
                Project(
                    id: rng.nextUUID(),
                    name: "随机同步案\(trial)",
                    color: .blue,
                    parties: partyRefs,
                    handlers: handlerRefs
                ),
            ],
            nodes: [],
            persons: persons
        )
        let s1 = rawData.sanitized()
        let s2 = s1.sanitized()
        if s1 != s2 {
            return "trial \(trial): sanitized() not idempotent"
        }
        let proj = s1.projects[0]
        let partySideByID: [UUID: PartySide?] = Dictionary(
            uniqueKeysWithValues: proj.parties.map { ($0.personId, $0.side) }
        )
        if let firstOurs = proj.parties.first(where: { $0.side == .ours }) {
            if proj.primaryParty != firstOurs {
                return "trial \(trial): primaryParty did not prefer first .ours party"
            }
        } else if proj.primaryParty != proj.parties.first {
            return "trial \(trial): primaryParty did not fall back to .first"
        }
        for handler in proj.handlers {
            if handler.role == .internalContact && handler.representedPartyPersonId != nil {
                return "trial \(trial): sanitized() left non-nil representedPartyPersonId on .internalContact"
            }
            if let repID = handler.representedPartyPersonId {
                guard let partySide = partySideByID[repID] else {
                    return "trial \(trial): sanitized() left dangling representedPartyPersonId"
                }
                if !CaseSideSync.canRepresent(role: handler.role, partySide: partySide) {
                    return "trial \(trial): sanitized() left cross-side representedPartyPersonId (\(handler.role) -> \(String(describing: partySide)))"
                }
            }
        }
        return nil
    }

    // MARK: - Section 43: Explicit New Node Confirmation Draft & Sheet Flow
    let newNodeStore = AppStore(
        store: JSONFileStore(fileURL: tmp.appendingPathComponent("newnode-confirm-data.json")),
        useSeedOnly: true
    )
    if let seedProject = newNodeStore.data.projects.first,
       let existingPred = newNodeStore.data.nodes.first(where: { $0.projectID == seedProject.id }) {
        let nodesBefore = newNodeStore.data.nodes.count
        let linksBefore = newNodeStore.data.links.count
        let revisionBefore = newNodeStore.dataRevision

        newNodeStore.selectedNodeID = nil
        let openedWithoutSelection = newNodeStore.requestNewNode(projectID: seedProject.id)
        let inspectorOpensOnDraft = openedWithoutSelection
            && newNodeStore.selectedNodeID == nil
            && newNodeStore.isInspectorOpen
        newNodeStore.cancelNewNodeDraft()
        let inspectorClosesOnCancel = newNodeStore.pendingNewNodeDraft == nil
            && newNodeStore.selectedNodeID == nil
            && !newNodeStore.isInspectorOpen
        let draftOnlyDidNotMutate = newNodeStore.data.nodes.count == nodesBefore
            && newNodeStore.data.links.count == linksBefore

        newNodeStore.selectedNodeID = existingPred.id

        let opened = newNodeStore.requestNewNode(projectID: seedProject.id)
        let draftRequested = newNodeStore.pendingNewNodeDraft
        let requestPureUI = opened
            && draftRequested != nil
            && draftRequested?.includesTime == false
            && draftRequested?.reminderPreset == nil
            && draftRequested?.predecessorNodeID == existingPred.id
            && draftRequested?.predecessorTitle == existingPred.title
            && draftRequested?.linkToPredecessor == true
            && newNodeStore.data.nodes.count == nodesBefore
            && newNodeStore.data.links.count == linksBefore
            && newNodeStore.dataRevision == revisionBefore

        newNodeStore.cancelNewNodeDraft()
        let cancelClean = newNodeStore.pendingNewNodeDraft == nil
            && newNodeStore.data.nodes.count == nodesBefore
            && newNodeStore.data.links.count == linksBefore

        _ = newNodeStore.requestNewNode(projectID: seedProject.id)
        var blankDraft = newNodeStore.pendingNewNodeDraft
        blankDraft?.title = "   \n  "
        let blankCommitRejected: Bool = {
            guard let blankDraft else { return false }
            return newNodeStore.commitNewNodeDraft(blankDraft) == nil
        }()
        let blankDidNotMutate = blankCommitRejected
            && newNodeStore.data.nodes.count == nodesBefore
            && newNodeStore.data.links.count == linksBefore

        var validDraft = newNodeStore.pendingNewNodeDraft
        let startDate = makeDate(2026, 12, 20, hour: 9, minute: 30)
        let endDate = makeDate(2026, 12, 22, hour: 17, minute: 0)
        validDraft?.title = "  一审举证期限  "
        validDraft?.deadlineKind = .statutory
        validDraft?.start = startDate
        validDraft?.end = endDate
        validDraft?.includesTime = true
        validDraft?.linkToPredecessor = true
        validDraft?.notes = "提交证据清单"
        let createdNode: Node? = validDraft.flatMap { newNodeStore.commitNewNodeDraft($0) }
        let createdLink = createdNode.flatMap { node in
            newNodeStore.data.links.first {
                $0.sourceNodeID == existingPred.id && $0.targetNodeID == node.id
            }
        }
        let commitOK = createdNode != nil
            && createdNode?.title == "一审举证期限"
            && createdNode?.deadlineKind == .statutory
            && createdNode?.reminders.count == 4
            && createdNode?.start == startDate
            && createdNode?.end == endDate
            && createdNode?.includesTime == true
            && createdNode?.notes == "提交证据清单"
            && createdLink?.kind == .dependency
            && newNodeStore.selectedNodeID == createdNode?.id
            && newNodeStore.pendingNewNodeDraft == nil
            && newNodeStore.data.nodes.count == nodesBefore + 1
            && newNodeStore.data.links.count == linksBefore + 1
            && newNodeStore.transientFeedback?.canUndo == true
            && newNodeStore.transientFeedback?.message.contains("已创建节点「一审举证期限」") == true
        let inspectorStaysOpenOnCommit = newNodeStore.isInspectorOpen
            && newNodeStore.pendingNewNodeDraft == nil
            && newNodeStore.selectedNodeID == createdNode?.id

        newNodeStore.undo()
        let nodeRemoved = createdNode.map { newNodeStore.node(with: $0.id) == nil } ?? false
        let linkRemoved = createdNode.map { node in
            !newNodeStore.data.links.contains { $0.targetNodeID == node.id }
        } ?? false
        let undoClean = nodeRemoved
            && linkRemoved
            && newNodeStore.data.nodes.count == nodesBefore
            && newNodeStore.data.links.count == linksBefore

        check("43.1 requestNewNode 仅打开 pendingNewNodeDraft，不改变 nodes/links/dataRevision", requestPureUI)
        check("43.2 cancelNewNodeDraft 清空草稿且不改变 nodes/links", cancelClean)
        check("43.3 commitNewNodeDraft 拒绝空白标题且不写入节点", blankDidNotMutate)
        check("43.4 commitNewNodeDraft 创建法定死线节点、先决依赖、选中与可撤销反馈，undo 完整回退",
              commitOK && undoClean)
        check("43.5 isInspectorOpen 在草稿打开/取消/提交间无缝切换且不污染数据",
              inspectorOpensOnDraft && inspectorClosesOnCancel && draftOnlyDidNotMutate && inspectorStaysOpenOnCommit)
        check("43.6 ReleaseChangelog 最新版本为 0.7.2 且包含亮点，保留 0.7.1 记录，且 0.7.2 > 0.7.1",
              ReleaseChangelog.latest.version == "0.7.2"
              && !ReleaseChangelog.latest.highlights.isEmpty
              && ReleaseChangelog.entry(for: "0.7.1") != nil
              && UpdateService.isNewerVersion("0.7.2", than: "0.7.1"))

        // 43.7 Wave B: 新建节点默认全天不出生即逾期 + 法定死线自动四级防线与显式预设
        let noonToday = calendar.date(
            bySettingHour: 12,
            minute: 30,
            second: 0,
            of: calendar.startOfDay(for: anchorNow)
        )!
        let waveBStore = AppStore(
            store: JSONFileStore(fileURL: tmp.appendingPathComponent("waveb-newnode.json")),
            useSeedOnly: true,
            nowProvider: { noonToday }
        )
        let waveBProject = waveBStore.data.projects.first!
        _ = waveBStore.requestNewNode(projectID: waveBProject.id)
        var allDayDraft = waveBStore.pendingNewNodeDraft!
        allDayDraft.title = "当日新节点"
        let allDayNode = waveBStore.commitNewNodeDraft(allDayDraft)
        let bornNotOverdueOK = allDayDraft.includesTime == false
            && allDayNode != nil
            && allDayNode?.includesTime == false
            && !(allDayNode?.isOverdue(relativeTo: noonToday, calendar: calendar) ?? true)

        var presetDraft = waveBStore.requestNewNode(projectID: waveBProject.id)
            ? waveBStore.pendingNewNodeDraft
            : nil
        let appealPreset = DomainVocabulary.legal.reminderTemplates.first { $0.id == "legal-appeal" }!
        presetDraft?.title = "法定上诉期"
        presetDraft?.deadlineKind = .statutory
        presetDraft?.reminderPreset = appealPreset
        let presetNode = presetDraft.flatMap { waveBStore.commitNewNodeDraft($0) }
        let presetRulesOK = presetNode != nil
            && presetNode?.reminders.count == appealPreset.makeRules().count
            && presetNode?.reminders.map(\.message) == appealPreset.makeRules().map(\.message)

        check("43.7 Wave B：requestNewNode 默认 includesTime==false 不出生即逾期，commitNewNodeDraft 挂载四级防线或显式预设",
              bornNotOverdueOK && presetRulesOK)

        // 43.8 Wave B: MRU recentProjectIDs 排序/去重/上限8/删除与重置剪枝
        let mruStore = AppStore(
            store: JSONFileStore(fileURL: tmp.appendingPathComponent("waveb-mru.json")),
            useSeedOnly: true
        )
        var createdProjIDs: [UUID] = []
        for idx in 1...10 {
            if let p = mruStore.saveProjectFromEditor(
                existingProjectID: nil,
                input: ProjectEditorInput(
                    name: "MRU测试案-\(idx)",
                    color: .blue,
                    customColorHex: nil,
                    caseNumber: nil,
                    court: nil,
                    parties: [],
                    blueprintID: nil,
                    folderPath: nil,
                    folderBookmarkData: nil,
                    isArchived: false
                )
            ) {
                createdProjIDs.append(p.id)
            }
        }
        for pid in createdProjIDs {
            mruStore.focusSingleCase(pid)
        }
        // Re-focusing an older one moves it to front without duplicating
        let refocusedID = createdProjIDs[5]
        mruStore.focusSingleCase(refocusedID)
        let mruOrderOK = mruStore.recentProjectIDs.count == 8
            && mruStore.recentProjectIDs.first == refocusedID
            && Set(mruStore.recentProjectIDs).count == 8
            && !mruStore.recentProjectIDs.contains(createdProjIDs[0])
            && !mruStore.recentProjectIDs.contains(createdProjIDs[1])

        mruStore.deleteProject(refocusedID)
        let mruDeletePrunedOK = !mruStore.recentProjectIDs.contains(refocusedID)
            && mruStore.recentProjectIDs.count == 7

        mruStore.resetToEmptyWorkspace()
        let mruResetClearedOK = mruStore.recentProjectIDs.isEmpty

        check("43.8 Wave B：focusSingleCase 维护最多 8 条 MRU recentProjectIDs，并在删除/清空工作区时剪枝",
              mruOrderOK && mruDeletePrunedOK && mruResetClearedOK)
    } else {
        check("43.1 requestNewNode 仅打开 pendingNewNodeDraft，不改变 nodes/links/dataRevision", false)
        check("43.2 cancelNewNodeDraft 清空草稿且不改变 nodes/links", false)
        check("43.3 commitNewNodeDraft 拒绝空白标题且不写入节点", false)
        check("43.4 commitNewNodeDraft 创建法定死线节点、先决依赖、选中与可撤销反馈，undo 完整回退", false)
        check("43.5 isInspectorOpen 在草稿打开/取消/提交间无缝切换且不污染数据", false)
        check("43.6 ReleaseChangelog 最新版本为 0.7.2 且包含亮点，保留 0.7.1 记录，且 0.7.2 > 0.7.1", false)
        check("43.7 Wave B：requestNewNode 默认 includesTime==false 不出生即逾期，commitNewNodeDraft 挂载四级防线或显式预设", false)
        check("43.8 Wave B：focusSingleCase 维护最多 8 条 MRU recentProjectIDs，并在删除/清空工作区时剪枝", false)
    }
    _ = anchorNow
}

// MARK: - Section 44: Audit Log, Operator Identity, Selective Revert, v0.6.0 Draft/Toast & Fuzz Checks

@MainActor
private func runSection44AuditLogAndOperatorChecks(tmp: URL, calendar: Calendar, anchorNow: Date) {
    _ = calendar

    // 44.1 OperatorIdentity & OperatorProfileStore
    let rejectedInputs = ["Char's MacBook Pro", "iMac", "localhost", "admin", ""]
    let sanitizeRejectedOK = rejectedInputs.allSatisfy {
        OperatorIdentity.sanitizeSystemFullName($0) == "办案人员"
    }
    let sanitizePreservedOK = OperatorIdentity.sanitizeSystemFullName("王明律师") == "王明律师"

    let initialsOK = OperatorIdentity(displayName: "张律师").initials == "张"
        && OperatorIdentity(displayName: "王明").initials == "王"
        && OperatorIdentity(displayName: "Char Wang").initials == "CW"

    let suiteName1 = "netlas.s44.profile.\(UUID().uuidString)"
    let defaults1 = UserDefaults(suiteName: suiteName1)!
    defer { defaults1.removePersistentDomain(forName: suiteName1) }

    let profileStore1 = OperatorProfileStore(
        defaults: defaults1,
        isDemoOrSeedMode: false,
        defaultNameProvider: { "Char's MacBook Pro" }
    )
    let initialSanitizedOK = profileStore1.currentOperator.displayName == "办案人员"
        && !profileStore1.hasConfirmedIdentity
    let renameOK = profileStore1.renameCurrentOperator(displayName: "王明律师", roleTitle: "主办律师")
    let opA = profileStore1.currentOperator
    let opB = profileStore1.addOperator(displayName: "张助理", roleTitle: "律师助理", selectImmediately: true)

    let profileStore2 = OperatorProfileStore(defaults: defaults1, isDemoOrSeedMode: false)
    let persistenceOK = profileStore2.operators.count == 2
        && profileStore2.currentOperatorID == opB?.id
        && profileStore2.currentOperator.displayName == "张助理"
        && profileStore2.currentOperator.roleTitle == "律师助理"
        && profileStore2.hasConfirmedIdentity

    var capturedBeforeSelect: UUID?
    profileStore2.onWillSwitchOperator = {
        capturedBeforeSelect = profileStore2.currentOperatorID
    }
    let selectOK = profileStore2.selectOperator(id: opA.id)
    let selectHookBeforeChangeOK = selectOK
        && capturedBeforeSelect == opB?.id
        && profileStore2.currentOperatorID == opA.id

    var capturedBeforeAdd: UUID?
    profileStore2.onWillSwitchOperator = {
        capturedBeforeAdd = profileStore2.currentOperatorID
    }
    let opC = profileStore2.addOperator(displayName: "李合伙人", roleTitle: "合伙人", selectImmediately: true)
    let addHookBeforeChangeOK = opC != nil
        && capturedBeforeAdd == opA.id
        && profileStore2.currentOperatorID == opC?.id

    // 联动 AppStore：切换操作人前立即封口未结束的防抖合并编辑并正确归因
    let suiteNameSwitch = "netlas.s44.switch.\(UUID().uuidString)"
    let defaultsSwitch = UserDefaults(suiteName: suiteNameSwitch)!
    defer { defaultsSwitch.removePersistentDomain(forName: suiteNameSwitch) }
    let switchOpStore = OperatorProfileStore(
        defaults: defaultsSwitch,
        isDemoOrSeedMode: false,
        defaultNameProvider: { "甲律师" }
    )
    let opFirst = switchOpStore.currentOperator
    let opSecond = switchOpStore.addOperator(displayName: "乙律师", roleTitle: "协办律师", selectImmediately: false)!

    var switchNow = anchorNow
    let switchDir = tmp.appendingPathComponent("s44-op-switch", isDirectory: true)
    try! FileManager.default.createDirectory(at: switchDir, withIntermediateDirectories: true)
    let switchAppStore = AppStore(
        store: JSONFileStore(fileURL: switchDir.appendingPathComponent("data.json")),
        useSeedOnly: false,
        operatorStore: switchOpStore,
        nowProvider: { switchNow }
    )
    let switchProj = switchAppStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "操作人切换案",
            color: .blue,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false
        )
    )!
    let switchNode = switchAppStore.addNode(title: "原始节点", projectID: switchProj.id)!
    switchAppStore.flushPendingSave()

    let entriesBeforeSwitchEdit = switchAppStore.auditStore.entries.count
    var editedByA = switchAppStore.node(with: switchNode.id)!
    editedByA.title = "甲律师防抖编辑"
    switchAppStore.updateNode(editedByA, debounced: true)
    let bufferedBeforeSwitchOK = switchAppStore.auditStore.entries.count == entriesBeforeSwitchEdit

    _ = switchOpStore.selectOperator(id: opSecond.id)
    let sealedBySelectOK = switchAppStore.auditStore.entries.count == entriesBeforeSwitchEdit + 1
        && switchAppStore.auditStore.entries[0].actor.actorID == opFirst.id
        && switchAppStore.auditStore.entries[0].actor.displayName == "甲律师"

    switchNow = switchNow.addingTimeInterval(0.3)
    var editedByB = switchAppStore.node(with: switchNode.id)!
    editedByB.title = "乙律师接手编辑"
    switchAppStore.updateNode(editedByB, debounced: true)
    let opThird = switchOpStore.addOperator(displayName: "丙律师", selectImmediately: true)
    let sealedByAddOK = opThird != nil
        && switchAppStore.auditStore.entries.count == entriesBeforeSwitchEdit + 2
        && switchAppStore.auditStore.entries[0].actor.actorID == opSecond.id
        && switchAppStore.auditStore.entries[0].actor.displayName == "乙律师"
    switchAppStore.flushPendingSave()

    check("44.1 OperatorIdentity 清洗/缩写、OperatorProfileStore 持久化与切人前封口归因不串人",
          sanitizeRejectedOK && sanitizePreservedOK && initialsOK
          && initialSanitizedOK && renameOK && persistenceOK
          && selectHookBeforeChangeOK && addHookBeforeChangeOK
          && bufferedBeforeSwitchOK && sealedBySelectOK && sealedByAddOK)

    // 44.2 Full Mutation Coverage & Nested Call Deduplication
    let mutDir = tmp.appendingPathComponent("s44-mutations", isDirectory: true)
    try! FileManager.default.createDirectory(at: mutDir, withIntermediateDirectories: true)
    let mutNow = anchorNow
    let mutStore = AppStore(
        store: JSONFileStore(fileURL: mutDir.appendingPathComponent("data.json")),
        useSeedOnly: false,
        nowProvider: { mutNow }
    )

    let pOur = mutStore.addPerson(name: "华东建设公司", kind: .legalEntity)
    let pOpp = mutStore.addPerson(name: "宏泰地产公司", kind: .legalEntity)
    let entriesAfterPersons = mutStore.auditStore.entries.count

    let mutProj = mutStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "复合变更测试案",
            color: .blue,
            customColorHex: nil,
            caseNumber: "(2026)沪01民初100号",
            court: "上海市一中院",
            parties: [
                ProjectEditorPartyInput(existingPersonID: pOur.id, newPersonName: nil, role: .plaintiff, side: .ours),
                ProjectEditorPartyInput(existingPersonID: pOpp.id, newPersonName: nil, role: .defendant, side: .opposing),
            ],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false,
            financials: CaseFinancials(claimAmount: 500_000, direction: .receivable)
        )
    )!
    let createProjDedupOK = mutStore.auditStore.entries.count == entriesAfterPersons + 1
        && mutStore.auditStore.entries[0].source == .createProject

    let parentNode = mutStore.addNode(title: "主节点", projectID: mutProj.id)!
    mutStore.selectedNodeID = nil
    let payNodeBase = mutStore.addNode(title: "款项里程碑", projectID: mutProj.id)!
    var payNodeEdited = payNodeBase
    payNodeEdited.paymentDirection = .receivable
    payNodeEdited.amount = 200_000
    mutStore.updateNode(payNodeEdited)

    let countBeforeStatus = mutStore.auditStore.entries.count
    mutStore.setStatus(parentNode.id, .inProgress)
    let setStatusOK = mutStore.auditStore.entries.count == countBeforeStatus + 1
        && mutStore.auditStore.entries[0].source == .setNodeStatus

    let countBeforeChecklistAdd = mutStore.auditStore.entries.count
    mutStore.addChecklistItem(nodeID: parentNode.id, title: "核对原件")
    let checklistAddOK = mutStore.auditStore.entries.count == countBeforeChecklistAdd + 1
        && mutStore.auditStore.entries[0].source == .checklistChange

    let checklistItemID = mutStore.node(with: parentNode.id)!.checklist[0].id
    let countBeforeChecklistToggle = mutStore.auditStore.entries.count
    mutStore.toggleChecklistItem(nodeID: parentNode.id, itemID: checklistItemID)
    let checklistToggleOK = mutStore.auditStore.entries.count == countBeforeChecklistToggle + 1
        && mutStore.auditStore.entries[0].source == .checklistChange

    let remRule = ReminderRule(
        schedule: .daysBefore(days: 3, hour: 9, minute: 0),
        urgency: .standard,
        message: "提前3天准备"
    )
    let countBeforeRemAdd = mutStore.auditStore.entries.count
    mutStore.addReminder(nodeID: parentNode.id, rule: remRule)
    let remAddOK = mutStore.auditStore.entries.count == countBeforeRemAdd + 1
        && mutStore.auditStore.entries[0].source == .reminderChange

    let countBeforeRemSnooze = mutStore.auditStore.entries.count
    mutStore.snoozeReminder(nodeID: parentNode.id, ruleID: remRule.id, until: anchorNow.addingTimeInterval(3600))
    let remSnoozeOK = mutStore.auditStore.entries.count == countBeforeRemSnooze + 1
        && mutStore.auditStore.entries[0].source == .reminderChange

    let countBeforeRemDismiss = mutStore.auditStore.entries.count
    mutStore.dismissReminder(nodeID: parentNode.id, ruleID: remRule.id)
    let remDismissOK = mutStore.auditStore.entries.count == countBeforeRemDismiss + 1
        && mutStore.auditStore.entries[0].source == .reminderChange

    let undoBeforeChild = mutStore.undoStack.count
    let entriesBeforeChild = mutStore.auditStore.entries.count
    mutStore.addChildNode(parent: mutStore.node(with: parentNode.id)!, kind: .task)
    let childNodeDedupOK = mutStore.undoStack.count == undoBeforeChild + 1
        && mutStore.auditStore.entries.count == entriesBeforeChild + 1
        && mutStore.auditStore.entries[0].source == .createChildNode

    let entriesBeforeEditProj = mutStore.auditStore.entries.count
    _ = mutStore.saveProjectFromEditor(
        existingProjectID: mutProj.id,
        input: ProjectEditorInput(
            name: "复合变更测试案",
            color: .blue,
            customColorHex: nil,
            caseNumber: "(2026)沪01民初100号",
            court: "上海市二中院",
            parties: [
                ProjectEditorPartyInput(existingPersonID: pOur.id, newPersonName: nil, role: .plaintiff, side: .ours),
                ProjectEditorPartyInput(existingPersonID: pOpp.id, newPersonName: nil, role: .defendant, side: .opposing),
            ],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false,
            financials: CaseFinancials(claimAmount: 500_000, direction: .receivable)
        )
    )
    let editProjOK = mutStore.auditStore.entries.count == entriesBeforeEditProj + 1
        && mutStore.auditStore.entries[0].source == .editProject

    let entriesBeforeSwap = mutStore.auditStore.entries.count
    _ = mutStore.saveProjectFromEditor(
        existingProjectID: mutProj.id,
        input: ProjectEditorInput(
            name: "复合变更测试案",
            color: .blue,
            customColorHex: nil,
            caseNumber: "(2026)沪01民初100号",
            court: "上海市二中院",
            parties: [
                ProjectEditorPartyInput(existingPersonID: pOur.id, newPersonName: nil, role: .plaintiff, side: .opposing),
                ProjectEditorPartyInput(existingPersonID: pOpp.id, newPersonName: nil, role: .defendant, side: .ours),
            ],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false,
            financials: CaseFinancials(claimAmount: 500_000, direction: .payable),
            flipPaymentNodeDirections: true
        )
    )
    let swapEntry = mutStore.auditStore.entries[0]
    let swapProjOK = mutStore.auditStore.entries.count == entriesBeforeSwap + 1
        && swapEntry.source == .swapPartySides
        && (swapEntry.detailNote?.contains("1 个款项节点") ?? false)
        && mutStore.node(with: payNodeBase.id)?.paymentDirection == .payable

    let entriesBeforeUndo = mutStore.auditStore.entries.count
    mutStore.undo()
    let undoAppendOK = mutStore.auditStore.entries.count == entriesBeforeUndo + 1
        && mutStore.auditStore.entries[0].source == .undo
        && mutStore.node(with: payNodeBase.id)?.paymentDirection == .receivable
        && mutStore.transientFeedback?.message == "已撤销"

    let entriesBeforeRedo = mutStore.auditStore.entries.count
    mutStore.redo()
    let redoAppendOK = mutStore.auditStore.entries.count == entriesBeforeRedo + 1
        && mutStore.auditStore.entries[0].source == .redo
        && mutStore.node(with: payNodeBase.id)?.paymentDirection == .payable
        && mutStore.transientFeedback?.message == "已重做"
    mutStore.flushPendingSave()

    check("44.2 复合变更去重（精确 +1/+1）、清单/提醒/状态/子任务/阵营互换与 undo/redo 追加不删史且保留反馈",
          createProjDedupOK && setStatusOK && checklistAddOK && checklistToggleOK
          && remAddOK && remSnoozeOK && remDismissOK && childNodeDedupOK
          && editProjOK && swapProjOK && undoAppendOK && redoAppendOK)

    // 44.3 Debounced Coalescing (nowProvider Virtual Clock), Zero-Diff Rollback, & Termination Sealing
    let debDir = tmp.appendingPathComponent("s44-debounce", isDirectory: true)
    try! FileManager.default.createDirectory(at: debDir, withIntermediateDirectories: true)
    var fakeNow = anchorNow
    let debStore = AppStore(
        store: JSONFileStore(fileURL: debDir.appendingPathComponent("data.json")),
        useSeedOnly: false,
        nowProvider: { fakeNow }
    )
    let debProj = debStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "防抖合并案",
            color: .green,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false
        )
    )!
    let nodeA = debStore.addNode(title: "初始标题", projectID: debProj.id)!
    debStore.selectedNodeID = nil
    let nodeB = debStore.addNode(title: "节点B", projectID: debProj.id)!
    debStore.selectedNodeID = nodeA.id
    debStore.flushPendingSave()

    let undoBase = debStore.undoStack.count
    let entriesBase = debStore.auditStore.entries.count

    for step in 1...5 {
        if step > 1 { fakeNow = fakeNow.addingTimeInterval(0.2) }
        var n = debStore.node(with: nodeA.id)!
        n.title = "标题\(step)"
        debStore.updateNode(n, debounced: true)
    }
    let rapidUndoCoalescedOK = debStore.undoStack.count == undoBase + 1
        && debStore.auditStore.entries.count == entriesBase

    // 虚拟时钟推进 +2.0s 并触发新动作 -> 自动封口前一段防抖事务（"初始标题" -> "标题5"）
    fakeNow = fakeNow.addingTimeInterval(2.0)
    var bEdit = debStore.node(with: nodeB.id)!
    bEdit.title = "节点B已更新"
    debStore.updateNode(bEdit, debounced: true)
    let sealedByClockAdvanceOK = debStore.auditStore.entries.count == entriesBase + 1
        && debStore.auditStore.entries[0].source == .editNode
        && debStore.auditStore.entries[0].changes.first?.fieldChanges.first(where: { $0.fieldKey == "title" })?.oldValue == "初始标题"
        && debStore.auditStore.entries[0].changes.first?.fieldChanges.first(where: { $0.fieldKey == "title" })?.newValue == "标题5"

    debStore.flushPendingSave()
    let flushedNodeBOK = debStore.auditStore.entries.count == entriesBase + 2

    // 零差回滚："标题5" -> "临时" -> "标题5"（0.4s 内），seal 后 0 新条目且 undoStack 回退
    let undoBeforeZero = debStore.undoStack.count
    let entriesBeforeZero = debStore.auditStore.entries.count
    var zeroN1 = debStore.node(with: nodeA.id)!
    zeroN1.title = "临时"
    debStore.updateNode(zeroN1, debounced: true)
    fakeNow = fakeNow.addingTimeInterval(0.4)
    var zeroN2 = debStore.node(with: nodeA.id)!
    zeroN2.title = "标题5"
    debStore.updateNode(zeroN2, debounced: true)
    debStore.sealPendingAuditTransaction()
    let zeroDiffRollbackOK = debStore.auditStore.entries.count == entriesBeforeZero
        && debStore.undoStack.count == undoBeforeZero
    debStore.flushPendingSave()

    // 切换选中节点立即封口
    debStore.selectedNodeID = nodeA.id
    let entriesBeforeNodeSwitch = debStore.auditStore.entries.count
    var switchSealNode = debStore.node(with: nodeA.id)!
    switchSealNode.title = "切节点封口标题"
    debStore.updateNode(switchSealNode, debounced: true)
    let stillBufferedOK = debStore.auditStore.entries.count == entriesBeforeNodeSwitch
    debStore.selectedNodeID = nodeB.id
    let sealedOnSelectionChangeOK = debStore.auditStore.entries.count == entriesBeforeNodeSwitch + 1
        && debStore.auditStore.entries[0].changes.first?.entityID == nodeA.id
        && debStore.auditStore.entries[0].changes.first?.fieldChanges.first(where: { $0.fieldKey == "title" })?.newValue == "切节点封口标题"
    debStore.flushPendingSave()

    check("44.3 防抖合并（虚拟时钟）、+2.0s 自动封口、零差回滚撤销帧与切换选中节点即时封口",
          rapidUndoCoalescedOK && sealedByClockAdvanceOK && flushedNodeBOK
          && zeroDiffRollbackOK && stillBufferedOK && sealedOnSelectionChangeOK)

    // 44.4 isWriteProtectedForSafety, Torn Tail Recovery, Bookmark Sentinel & Calendar Sync Exclusion
    // 44.4a Newer schema v99
    let v99Dir = tmp.appendingPathComponent("s44-v99", isDirectory: true)
    try! FileManager.default.createDirectory(at: v99Dir, withIntermediateDirectories: true)
    let v99DataURL = v99Dir.appendingPathComponent("data.json")
    let v99LogURL = v99Dir.appendingPathComponent("activity-log.jsonl")
    let v99Payload = AppData(
        schemaVersion: 99,
        projects: [Project(name: "未来版本案", color: .purple)],
        nodes: []
    )
    let v99Encoder = JSONEncoder()
    v99Encoder.dateEncodingStrategy = .iso8601
    let v99Bytes = try! v99Encoder.encode(v99Payload)
    try! v99Bytes.write(to: v99DataURL, options: [.atomic])

    let v99Store = AppStore(store: JSONFileStore(fileURL: v99DataURL), useSeedOnly: false, nowProvider: { anchorNow })
    let v99ProtectedOK = v99Store.isWriteProtectedForSafety
    _ = v99Store.addNode(title: "只读保护期内存节点")
    v99Store.flushPendingAudit()
    let v99NoDiskLogOK = !FileManager.default.fileExists(atPath: v99LogURL.path)
        && ((try? Data(contentsOf: v99DataURL)) == v99Bytes)

    v99Store.adoptCurrentStateAfterSafetyUnlock()
    let v99UnlockedOK = !v99Store.isWriteProtectedForSafety
        && FileManager.default.fileExists(atPath: v99LogURL.path)
        && v99Store.auditStore.entries.first?.source == .safetyRecoveryBaseline
    let v99Reloaded = AppStore(store: JSONFileStore(fileURL: v99DataURL), useSeedOnly: false)
    let v99ReloadOK = v99Reloaded.verifyAuditIntegrity().isValid
        && v99Reloaded.auditStore.entries.contains(where: { $0.source == .safetyRecoveryBaseline })
        && v99Reloaded.data.nodes.contains(where: { $0.title == "只读保护期内存节点" })

    // 44.4b Corrupt data.json
    let corruptDir = tmp.appendingPathComponent("s44-corrupt", isDirectory: true)
    try! FileManager.default.createDirectory(at: corruptDir, withIntermediateDirectories: true)
    let corruptDataURL = corruptDir.appendingPathComponent("data.json")
    let corruptLogURL = corruptDir.appendingPathComponent("activity-log.jsonl")
    try! Data("{corrupt json".utf8).write(to: corruptDataURL, options: [.atomic])

    let corruptStore = AppStore(store: JSONFileStore(fileURL: corruptDataURL), useSeedOnly: false, nowProvider: { anchorNow })
    let corruptProtectedOK = corruptStore.isWriteProtectedForSafety && corruptStore.didFallbackToSeed
    _ = corruptStore.addNode(title: "损坏保护测试节点")
    corruptStore.flushPendingAudit()
    let corruptNoDiskLogOK = !FileManager.default.fileExists(atPath: corruptLogURL.path)
    corruptStore.adoptCurrentStateAfterSafetyUnlock()
    let corruptReloaded = AppStore(store: JSONFileStore(fileURL: corruptDataURL), useSeedOnly: false)
    let corruptUnlockOK = !corruptStore.isWriteProtectedForSafety
        && corruptReloaded.verifyAuditIntegrity().isValid
        && corruptReloaded.auditStore.entries.contains(where: { $0.source == .safetyRecoveryBaseline })

    // 44.4c Torn trailing JSONL line recovery
    let tornDir = tmp.appendingPathComponent("s44-torn", isDirectory: true)
    try! FileManager.default.createDirectory(at: tornDir, withIntermediateDirectories: true)
    let tornDataURL = tornDir.appendingPathComponent("data.json")
    let tornLogURL = tornDir.appendingPathComponent("activity-log.jsonl")
    let tornStore = AppStore(store: JSONFileStore(fileURL: tornDataURL), useSeedOnly: false, nowProvider: { anchorNow })
    let tornProj = tornStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "断尾测试案",
            color: .orange,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false
        )
    )!
    let tornNode = tornStore.addNode(title: "正常节点", projectID: tornProj.id)!
    var tornNodeEdit = tornNode
    tornNodeEdit.title = "正常节点2"
    tornStore.updateNode(tornNodeEdit)
    tornStore.flushPendingSave()

    let priorEntries = tornStore.auditStore.entries
    let priorCount = priorEntries.count
    let priorHashes = priorEntries.map(\.recordHash)

    var existingLogBytes = try! Data(contentsOf: tornLogURL)
    existingLogBytes.append(Data("{\"sequence\":999,\"broken".utf8))
    try! existingLogBytes.write(to: tornLogURL, options: [.atomic])

    let reloadedTorn = AppStore(store: JSONFileStore(fileURL: tornDataURL), useSeedOnly: false)
    let backupsFiles = (try? FileManager.default.contentsOfDirectory(
        at: tornDir.appendingPathComponent("Backups", isDirectory: true),
        includingPropertiesForKeys: nil
    )) ?? []
    let tornQuarantinedOK = backupsFiles.contains {
        $0.lastPathComponent.hasPrefix("activity-log-torn-") && $0.pathExtension == "bin"
    }
    let tornRecoveryOK = reloadedTorn.auditStore.hadTornTailRecovery
        && reloadedTorn.auditStore.entries.count == priorCount
        && reloadedTorn.auditStore.entries.map(\.recordHash) == priorHashes
        && reloadedTorn.verifyAuditIntegrity().isValid
        && tornQuarantinedOK

    // 44.4d Bookmark sentinel optimization & calendarEventIdentifier exclusion
    let bigBookmark = Data(repeating: 0xAB, count: 8192)
    let sentinelDir = tmp.appendingPathComponent("s44-bookmark", isDirectory: true)
    try! FileManager.default.createDirectory(at: sentinelDir, withIntermediateDirectories: true)
    let sentinelStore = AppStore(
        store: JSONFileStore(fileURL: sentinelDir.appendingPathComponent("data.json")),
        useSeedOnly: false,
        nowProvider: { anchorNow }
    )
    let sProj = sentinelStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "书签哨兵案",
            color: .teal,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false
        )
    )!
    var attNode = sentinelStore.addNode(title: "旧附件节点", projectID: sProj.id)!
    attNode.calendarEventIdentifier = "EK-LIVE-ID-001"
    attNode.attachments = [
        DocumentAttachment(
            displayName: "证据卷宗.pdf",
            originalFileName: "evidence.pdf",
            lastKnownPath: "/tmp/evidence.pdf",
            bookmarkData: bigBookmark
        )
    ]
    sentinelStore.updateNode(attNode)
    sentinelStore.flushPendingSave()

    var calOnlyBefore = sentinelStore.data
    var calOnlyAfter = sentinelStore.data
    calOnlyBefore.nodes[0].calendarEventIdentifier = "EK-A"
    calOnlyAfter.nodes[0].calendarEventIdentifier = "EK-B"
    let calendarExcludedOK = AppDataDiffEngine.diff(
        before: calOnlyBefore,
        after: calOnlyAfter,
        source: .editNode,
        vocabulary: sentinelStore.vocabulary
    ) == nil

    var renamedAttNode = sentinelStore.node(with: attNode.id)!
    renamedAttNode.title = "新附件节点"
    sentinelStore.updateNode(renamedAttNode)
    let titleEditEntry = sentinelStore.auditStore.entries[0]
    let nodeChange = titleEditEntry.changes.first { $0.entityType == .node }
    let beforeLen = nodeChange?.beforeJSON?.utf8.count ?? Int.max
    let afterLen = nodeChange?.afterJSON?.utf8.count ?? Int.max
    let sentinelBase64 = AuditSnapshotCodec.preservedBookmarkSentinel.base64EncodedString()
    let sentinelCompactOK = beforeLen < 4096 && afterLen < 4096
        && (nodeChange?.beforeJSON?.contains(sentinelBase64) ?? false)
        && (nodeChange?.afterJSON?.contains(sentinelBase64) ?? false)

    let bookmarkRevertRes = sentinelStore.revertAuditEntry(titleEditEntry.id)
    let revertedAttNode = sentinelStore.node(with: attNode.id)
    let bookmarkPreservedOK = (try? bookmarkRevertRes.get()) != nil
        && revertedAttNode?.title == "旧附件节点"
        && revertedAttNode?.attachments.first?.bookmarkData == bigBookmark
        && revertedAttNode?.calendarEventIdentifier == "EK-LIVE-ID-001"
        && sentinelStore.transientFeedback?.message == "已还原历史变动"
        && sentinelStore.transientFeedback?.canUndo == true
    sentinelStore.flushPendingSave()

    check("44.4 只读安全保护（v99 与损坏文件）不写日志、安全解锁基线、断尾隔离恢复、日历排除与 8KB 书签哨兵保真还原",
          v99ProtectedOK && v99NoDiskLogOK && v99UnlockedOK && v99ReloadOK
          && corruptProtectedOK && corruptNoDiskLogOK && corruptUnlockOK
          && tornRecoveryOK && calendarExcludedOK && sentinelCompactOK && bookmarkPreservedOK)

    // 44.5 Cryptographic SHA-256 Chain, Chained Annotations, Redaction, & Pruning
    let cryptoDir = tmp.appendingPathComponent("s44-crypto", isDirectory: true)
    try! FileManager.default.createDirectory(at: cryptoDir, withIntermediateDirectories: true)
    let cryptoDataURL = cryptoDir.appendingPathComponent("data.json")
    let cryptoLogURL = cryptoDir.appendingPathComponent("activity-log.jsonl")
    var cryptoNow = anchorNow
    let cryptoStore = AppStore(
        store: JSONFileStore(fileURL: cryptoDataURL),
        useSeedOnly: false,
        nowProvider: { cryptoNow }
    )

    let secretProj = cryptoStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "绝密并购案_XYZ987",
            color: .pink,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false
        )
    )!
    let secretNode = cryptoStore.addNode(title: "绝密尽调清单", projectID: secretProj.id)!
    var secretNodeEdit = secretNode
    secretNodeEdit.title = "绝密尽调清单v2"
    cryptoStore.updateNode(secretNodeEdit)

    let normalProj = cryptoStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "普通民事案",
            color: .blue,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false
        )
    )!
    let normalNode = cryptoStore.addNode(title: "普通节点0", projectID: normalProj.id)!
    let targetForAnnotation = cryptoStore.auditStore.entries[0]

    let annotatedOK = cryptoStore.addAuditAnnotation(entryID: targetForAnnotation.id, note: "变更事由")
    cryptoStore.flushPendingSave()
    let reloadedAnnotated = AppStore(store: JSONFileStore(fileURL: cryptoDataURL), useSeedOnly: false)
    let annotationPersistedOK = annotatedOK
        && reloadedAnnotated.auditStore.entry(with: targetForAnnotation.id)?.annotations.map(\.note) == ["变更事由"]
        && reloadedAnnotated.verifyAuditIntegrity().isValid

    // Tamper test 1: 篡改 1 个字符的批注文本
    let tamper1Dir = tmp.appendingPathComponent("s44-tamper1", isDirectory: true)
    try! FileManager.default.createDirectory(at: tamper1Dir, withIntermediateDirectories: true)
    try! Data(contentsOf: cryptoDataURL).write(to: tamper1Dir.appendingPathComponent("data.json"))
    let logStr1 = try! String(contentsOf: cryptoLogURL, encoding: .utf8)
    let tamperedStr1 = logStr1.replacingOccurrences(of: "变更事由", with: "篡改事由")
    try! tamperedStr1.write(to: tamper1Dir.appendingPathComponent("activity-log.jsonl"), atomically: true, encoding: .utf8)
    let tamper1Store = AppStore(store: JSONFileStore(fileURL: tamper1Dir.appendingPathComponent("data.json")), useSeedOnly: false)
    let tamper1DetectedOK = !tamper1Store.verifyAuditIntegrity().isValid

    // Case Redaction
    let redactedCount = cryptoStore.redactProjectAuditHistory(projectID: secretProj.id)
    let redactToastOK = cryptoStore.transientFeedback?.message == "已脱敏抹除 \(redactedCount) 条操作记录"
        && cryptoStore.transientFeedback?.canUndo == false
    cryptoStore.flushPendingAudit()
    let rawDiskAfterRedact = try! String(contentsOf: cryptoLogURL, encoding: .utf8)
    let reloadedAfterRedact = AppStore(store: JSONFileStore(fileURL: cryptoDataURL), useSeedOnly: false)
    let redactVerify = reloadedAfterRedact.verifyAuditIntegrity()
    let redactionOK = redactedCount > 0
        && redactToastOK
        && !rawDiskAfterRedact.contains("绝密并购案_XYZ987")
        && redactVerify.isValid
        && redactVerify.redactedEntryCount == redactedCount

    // Tamper test 2: 未经 .redaction 授权私自擦除 entryPayload
    let tamper2Dir = tmp.appendingPathComponent("s44-tamper2", isDirectory: true)
    try! FileManager.default.createDirectory(at: tamper2Dir, withIntermediateDirectories: true)
    try! Data(contentsOf: cryptoDataURL).write(to: tamper2Dir.appendingPathComponent("data.json"))
    let rawLines = rawDiskAfterRedact.split(separator: "\n", omittingEmptySubsequences: true)
    let encoder2 = AuditHashChain.makeCanonicalEncoder()
    let decoder2 = JSONDecoder()
    var didStripUnredacted = false
    var tamperedLines: [String] = []
    for line in rawLines {
        if !didStripUnredacted,
           var rec = try? decoder2.decode(ChainedAuditRecord.self, from: Data(line.utf8)),
           rec.kind == .entry,
           !rec.isRedacted {
            rec.isRedacted = true
            rec.entryPayload = nil
            let reencoded = try! encoder2.encode(rec)
            tamperedLines.append(String(decoding: reencoded, as: UTF8.self))
            didStripUnredacted = true
        } else {
            tamperedLines.append(String(line))
        }
    }
    try! (tamperedLines.joined(separator: "\n") + "\n")
        .write(to: tamper2Dir.appendingPathComponent("activity-log.jsonl"), atomically: true, encoding: .utf8)
    let tamper2Store = AppStore(store: JSONFileStore(fileURL: tamper2Dir.appendingPathComponent("data.json")), useSeedOnly: false)
    let tamper2DetectedOK = didStripUnredacted && !tamper2Store.verifyAuditIntegrity().isValid

    // Checkpoint Pruning: 生成至少 25 条后裁剪至 8 条
    for i in 1...22 {
        cryptoNow = cryptoNow.addingTimeInterval(1.0)
        var n = cryptoStore.node(with: normalNode.id)!
        n.title = "普通节点_\(i)"
        cryptoStore.updateNode(n)
    }
    let countBeforePrune = cryptoStore.auditStore.entries.count
    let prunedCount = cryptoStore.pruneAuditHistory(keepingMaxEntries: 8)
    cryptoStore.flushPendingAudit()
    let reloadedPruned = AppStore(store: JSONFileStore(fileURL: cryptoDataURL), useSeedOnly: false)
    let pruneVerify = reloadedPruned.verifyAuditIntegrity()
    let pruningOK = countBeforePrune >= 25
        && prunedCount == countBeforePrune - 8
        && reloadedPruned.auditStore.entries.count == 8
        && pruneVerify.isValid
        && pruneVerify.prunedThroughSequence != nil

    check("44.5 SHA-256 哈希链、追记批注与防篡改、涉密脱敏零明文泄露+Toast、未授权空载荷检出与检查点裁剪",
          annotationPersistedOK && tamper1DetectedOK && redactionOK && tamper2DetectedOK && pruningOK)

    // 44.6 Selective Revert (AuditRevertEngine) & Referential Integrity Edge Cases
    let revDir = tmp.appendingPathComponent("s44-revert", isDirectory: true)
    try! FileManager.default.createDirectory(at: revDir, withIntermediateDirectories: true)
    let revStore = AppStore(
        store: JSONFileStore(fileURL: revDir.appendingPathComponent("data.json")),
        useSeedOnly: false,
        nowProvider: { anchorNow }
    )

    // 44.6a 整案删除（55 个节点 + 跨案连线）+ 档案号冲突自动重命名 -恢复
    let ctrlProj = revStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "对照保留案",
            color: .green,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false
        )
    )!
    let ctrlNode = revStore.addNode(title: "对照节点", projectID: ctrlProj.id)!
    revStore.selectedNodeID = nil

    let bigProj = revStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "大案卷删除还原案",
            color: .blue,
            customColorHex: nil,
            caseNumber: "(2026)京01民初555号",
            court: "北京一中院",
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false,
            archiveNumber: "202612001"
        )
    )!
    var bigNodes: [Node] = []
    for i in 1...55 {
        revStore.selectedNodeID = nil
        if let created = revStore.addNode(title: "卷宗节点\(i)", projectID: bigProj.id) {
            bigNodes.append(created)
        }
    }
    let crossLink = revStore.addLink(
        sourceID: bigNodes[0].id,
        targetID: ctrlNode.id,
        kind: .reference,
        note: "跨案证据引用"
    )!
    revStore.deleteProject(bigProj.id)
    let deleteBigProjEntry = revStore.auditStore.entries[0]

    let collisionProj = revStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "占用同档案号新案",
            color: .orange,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false,
            archiveNumber: "202612001"
        )
    )!

    let bigRevertRes = revStore.revertAuditEntry(deleteBigProjEntry.id)
    let bigRevertOK: Bool
    switch bigRevertRes {
    case .success(let warnings):
        bigRevertOK = !warnings.isEmpty
            && revStore.project(with: bigProj.id) != nil
            && revStore.nodes(in: bigProj.id).count == 55
            && revStore.data.links.contains(where: { $0.id == crossLink.id })
            && revStore.project(with: collisionProj.id)?.archiveNumber == "202612001"
            && revStore.project(with: bigProj.id)?.archiveNumber == "202612001-恢复"
    case .failure:
        bigRevertOK = false
    }

    // 44.6b 父案件已被删后尝试还原其节点改动 -> .missingParentProject 且不污染 store.data
    let orphanProj = revStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "短命案件",
            color: .purple,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false
        )
    )!
    revStore.selectedNodeID = nil
    var orphanNode = revStore.addNode(title: "短命节点", projectID: orphanProj.id)!
    orphanNode.title = "短命节点已改"
    revStore.updateNode(orphanNode)
    let orphanNodeEditEntry = revStore.auditStore.entries[0]
    revStore.deleteProject(orphanProj.id)

    let dataBeforeOrphanFail = revStore.data
    let orphanFailRes = revStore.revertAuditEntry(orphanNodeEditEntry.id)
    let missingParentRejectedOK: Bool
    if case .failure(.missingParentProject) = orphanFailRes {
        missingParentRejectedOK = (revStore.data == dataBeforeOrphanFail)
    } else {
        missingParentRejectedOK = false
    }

    // 44.6c 外科手术式 .deletePerson 还原：恢复人员、parties 与律师代理绑定且不覆盖案件最新案名/案由，支持 ⌘Z 撤销
    let partyPersonA = revStore.addPerson(name: "甲委托人公司", kind: .legalEntity)
    let lawyerPersonL = revStore.addPerson(name: "刘律师", kind: .lawyer)
    let surgicalProj = revStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "原案名",
            color: .blue,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [
                ProjectEditorPartyInput(existingPersonID: partyPersonA.id, newPersonName: nil, role: .plaintiff, side: .ours),
            ],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false,
            causeOfAction: "原案由",
            handlerInputs: [
                ProjectEditorHandlerInput(
                    existingPersonID: lawyerPersonL.id,
                    newPersonName: nil,
                    role: .ourLawyer,
                    representedPartyPersonId: partyPersonA.id
                ),
            ]
        )
    )!
    revStore.deletePerson(id: partyPersonA.id)
    let deletePersonEntry = revStore.auditStore.entries[0]

    _ = revStore.saveProjectFromEditor(
        existingProjectID: surgicalProj.id,
        input: ProjectEditorInput(
            name: "新案名_不可覆盖",
            color: .blue,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false,
            causeOfAction: "新案由",
            handlerInputs: [
                ProjectEditorHandlerInput(
                    existingPersonID: lawyerPersonL.id,
                    newPersonName: nil,
                    role: .ourLawyer,
                    representedPartyPersonId: nil
                ),
            ]
        )
    )

    let surgicalRevertRes = revStore.revertAuditEntry(deletePersonEntry.id)
    let projAfterSurgical = revStore.project(with: surgicalProj.id)
    let lawyerAfterSurgical = projAfterSurgical?.handlers.first { $0.personId == lawyerPersonL.id }
    let surgicalOK = (try? surgicalRevertRes.get()) != nil
        && revStore.person(id: partyPersonA.id) != nil
        && (projAfterSurgical?.parties.contains(where: { $0.personId == partyPersonA.id }) ?? false)
        && lawyerAfterSurgical?.representedPartyPersonId == partyPersonA.id
        && projAfterSurgical?.name == "新案名_不可覆盖"
        && projAfterSurgical?.causeOfAction == "新案由"

    revStore.undo()
    let projAfterSurgicalUndo = revStore.project(with: surgicalProj.id)
    let surgicalUndoOK = revStore.person(id: partyPersonA.id) == nil
        && !(projAfterSurgicalUndo?.parties.contains(where: { $0.personId == partyPersonA.id }) ?? true)
        && projAfterSurgicalUndo?.handlers.first(where: { $0.personId == lawyerPersonL.id })?.representedPartyPersonId == nil
        && projAfterSurgicalUndo?.name == "新案名_不可覆盖"
        && projAfterSurgicalUndo?.causeOfAction == "新案由"

    // 44.6d 成环依赖连线还原拦截 (.dependencyCycleConflict)
    revStore.selectedNodeID = nil
    let nodeX = revStore.addNode(title: "节点X", projectID: surgicalProj.id)!
    revStore.selectedNodeID = nil
    let nodeY = revStore.addNode(title: "节点Y", projectID: surgicalProj.id)!
    let linkXY = revStore.addLink(sourceID: nodeX.id, targetID: nodeY.id, kind: .dependency)!
    revStore.deleteLink(linkXY.id)
    let deleteLinkEntry = revStore.auditStore.entries[0]
    _ = revStore.addLink(sourceID: nodeY.id, targetID: nodeX.id, kind: .dependency)
    let cycleFailRes = revStore.revertAuditEntry(deleteLinkEntry.id)
    let cycleRejectedOK = cycleFailRes == .failure(.dependencyCycleConflict)
    revStore.flushPendingSave()

    check("44.6 选择性还原：55 节点整案恢复与档案号冲突、缺父案拦截、外科手术式删人还原+⌘Z 与成环依赖拦截",
          bigRevertOK && missingParentRejectedOK && surgicalOK && surgicalUndoOK && cycleRejectedOK)

    // 44.7 100-Trial Deterministic Property-Based Fuzz Test
    checkProperty("44.7 100 轮随机多操作人/防抖/撤销/批注/还原/脱敏/裁剪：sanitized() 与 SHA-256 哈希链及重载一致性", seed: 0x4407_2026, trials: 100) { rng, trial in
        let fuzzSuite = "netlas.s44.fuzz.\(trial).\(UUID().uuidString)"
        let fuzzDefaults = UserDefaults(suiteName: fuzzSuite)!
        let fuzzDir = tmp.appendingPathComponent("s44-fuzz-\(trial)", isDirectory: true)
        try! FileManager.default.createDirectory(at: fuzzDir, withIntermediateDirectories: true)
        defer {
            fuzzDefaults.removePersistentDomain(forName: fuzzSuite)
            try? FileManager.default.removeItem(at: fuzzDir)
        }

        let fuzzDataURL = fuzzDir.appendingPathComponent("data.json")
        let fuzzOpStore = OperatorProfileStore(
            defaults: fuzzDefaults,
            isDemoOrSeedMode: false,
            defaultNameProvider: { "主办律师\(trial)" }
        )
        _ = fuzzOpStore.addOperator(displayName: "协办律师\(trial)", roleTitle: "协办律师", selectImmediately: false)

        var fuzzNow = anchorNow
        let store = AppStore(
            store: JSONFileStore(fileURL: fuzzDataURL),
            useSeedOnly: false,
            operatorStore: fuzzOpStore,
            nowProvider: { fuzzNow }
        )

        let steps = rng.nextInt(in: 14...22)
        for step in 0..<steps {
            fuzzNow = fuzzNow.addingTimeInterval(rng.nextBool(probabilityPercent: 60) ? 0.3 : 1.5)
            let action = rng.nextInt(in: 0...14)

            switch action {
            case 0: // 切换操作人或新增操作人
                if fuzzOpStore.operators.count < 4 && rng.nextBool(probabilityPercent: 30) {
                    _ = fuzzOpStore.addOperator(displayName: "律师\(step)", selectImmediately: true)
                } else {
                    let chosen = rng.pick(fuzzOpStore.operators)
                    _ = fuzzOpStore.selectOperator(id: chosen.id)
                }

            case 1: // 新建案件
                let partyChoice: [ProjectEditorPartyInput] = store.data.persons.isEmpty
                    ? []
                    : [ProjectEditorPartyInput(
                        existingPersonID: rng.pick(store.data.persons).id,
                        newPersonName: nil,
                        role: .plaintiff,
                        side: rng.nextBool() ? .ours : .opposing
                    )]
                _ = store.saveProjectFromEditor(
                    existingProjectID: nil,
                    input: ProjectEditorInput(
                        name: "随机案\(trial)_\(step)",
                        color: rng.pick(ProjectColor.allCases.filter { $0 != .custom }),
                        customColorHex: nil,
                        caseNumber: rng.nextBool() ? "(2026)民初\(step)号" : nil,
                        court: rng.nextBool() ? "随机法院" : nil,
                        parties: partyChoice,
                        blueprintID: nil,
                        folderPath: nil,
                        folderBookmarkData: nil,
                        isArchived: false
                    )
                )

            case 2: // 编辑或归档案件
                if !store.data.projects.isEmpty {
                    let proj = rng.pick(store.data.projects)
                    if rng.nextBool() {
                        store.toggleArchiveProject(proj.id)
                    } else {
                        _ = store.saveProjectFromEditor(
                            existingProjectID: proj.id,
                            input: ProjectEditorInput(
                                name: "改名案\(trial)_\(step)",
                                color: proj.color,
                                customColorHex: proj.customColorHex,
                                caseNumber: proj.caseNumber,
                                court: proj.court,
                                parties: proj.parties.map {
                                    ProjectEditorPartyInput(existingPersonID: $0.personId, newPersonName: nil, role: $0.role, side: $0.side)
                                },
                                blueprintID: nil,
                                folderPath: proj.folderPath,
                                folderBookmarkData: proj.folderBookmarkData,
                                isArchived: proj.isArchived,
                                causeOfAction: "随机案由\(step)"
                            )
                        )
                    }
                }

            case 3: // 删除案件
                if store.data.projects.count > 1 {
                    let proj = rng.pick(store.data.projects)
                    store.deleteProject(proj.id)
                }

            case 4: // 新建节点或子节点
                if !store.data.projects.isEmpty {
                    let proj = rng.pick(store.data.projects)
                    if !store.data.nodes.isEmpty && rng.nextBool(probabilityPercent: 35) {
                        let parent = rng.pick(store.data.nodes)
                        store.addChildNode(parent: parent, kind: rng.nextBool() ? .task : .branch)
                    } else {
                        store.selectedNodeID = nil
                        _ = store.addNode(title: "节点\(step)", projectID: proj.id)
                    }
                }

            case 5, 6: // 更新节点（含防抖合并与零差路径）或改状态
                if !store.data.nodes.isEmpty {
                    var node = rng.pick(store.data.nodes)
                    if action == 5 {
                        node.title = rng.nextBool(probabilityPercent: 20) ? node.title : "更新节点\(step)"
                        node.notes = "备注\(step)"
                        store.updateNode(node, debounced: rng.nextBool())
                    } else {
                        store.setStatus(node.id, rng.pick(NodeStatus.allCases))
                    }
                }

            case 7: // 删除节点
                if !store.data.nodes.isEmpty {
                    let node = rng.pick(store.data.nodes)
                    store.deleteNode(node.id)
                }

            case 8: // 新建 / 编辑 / 删除人员
                let pRoll = rng.nextInt(in: 0...2)
                if pRoll == 0 || store.data.persons.isEmpty {
                    _ = store.addPerson(name: "人员\(trial)_\(step)", kind: rng.pick(PersonKind.allCases))
                } else if pRoll == 1 {
                    var p = rng.pick(store.data.persons)
                    p.name = "改名人员\(step)"
                    store.updatePerson(p)
                } else {
                    let p = rng.pick(store.data.persons)
                    store.deletePerson(id: p.id)
                }

            case 9: // 新建 / 删除连线
                if store.data.nodes.count >= 2 && (store.data.links.isEmpty || rng.nextBool(probabilityPercent: 65)) {
                    let a = rng.pick(store.data.nodes)
                    let b = rng.pick(store.data.nodes)
                    _ = store.addLink(sourceID: a.id, targetID: b.id, kind: rng.pick(LinkKind.allCases))
                } else if !store.data.links.isEmpty {
                    let link = rng.pick(store.data.links)
                    store.deleteLink(link.id)
                }

            case 10: // 撤销 / 重做
                if rng.nextBool() {
                    store.undo()
                } else {
                    store.redo()
                }

            case 11: // 追记批注
                if !store.auditStore.entries.isEmpty {
                    let entry = rng.pick(store.auditStore.entries)
                    _ = store.addAuditAnnotation(entryID: entry.id, note: "批注\(step)")
                }

            case 12: // 选择性还原
                let revertible = store.auditStore.entries.filter(\.canAttemptRevert)
                if !revertible.isEmpty {
                    let target = rng.pick(revertible)
                    _ = store.revertAuditEntry(target.id, reasonNote: "随机还原\(step)")
                }

            case 13: // 涉密案卷脱敏（低频）
                if !store.data.projects.isEmpty && rng.nextBool(probabilityPercent: 25) {
                    let proj = rng.pick(store.data.projects)
                    _ = store.redactProjectAuditHistory(projectID: proj.id)
                }

            default: // 检查点裁剪（低频）
                if store.auditStore.entries.count > 8 && rng.nextBool(probabilityPercent: 30) {
                    _ = store.pruneAuditHistory(keepingMaxEntries: rng.nextInt(in: 3...8))
                }
            }

            if store.data != store.data.sanitized() {
                return "step \(step): store.data != store.data.sanitized()"
            }
            let liveCheck = store.verifyAuditIntegrity()
            if !liveCheck.isValid {
                return "step \(step): live verifyAuditIntegrity failed: \(liveCheck.failureReason ?? "unknown")"
            }
        }

        store.flushPendingSave()
        if store.data != store.data.sanitized() {
            return "post-flush: store.data != store.data.sanitized()"
        }
        let postFlushCheck = store.verifyAuditIntegrity()
        if !postFlushCheck.isValid {
            return "post-flush verifyAuditIntegrity failed: \(postFlushCheck.failureReason ?? "unknown")"
        }

        let reloaded = AppStore(store: JSONFileStore(fileURL: fuzzDataURL), useSeedOnly: false)
        if reloaded.data != reloaded.data.sanitized() {
            return "reloaded.data != reloaded.data.sanitized()"
        }
        let reloadCheck = reloaded.verifyAuditIntegrity()
        if !reloadCheck.isValid {
            return "reloaded verifyAuditIntegrity failed: \(reloadCheck.failureReason ?? "unknown")"
        }
        if reloaded.auditStore.entries.count != store.auditStore.entries.count {
            return "reloaded entry count \(reloaded.auditStore.entries.count) != live \(store.auditStore.entries.count)"
        }
        return nil
    }

    // 44.8 Wave 6A Regression Checks (P0-1, P0-2, P0-3, P0-5, P1-1, P1-2, P2-3)
    // 44.8.1 P0-1: Redacting a project scrubs .annotation cleartext on disk + redactableHistoricalProjects
    let w6RedactDir = tmp.appendingPathComponent("s44-w6-redact", isDirectory: true)
    try! FileManager.default.createDirectory(at: w6RedactDir, withIntermediateDirectories: true)
    let w6RedactDataURL = w6RedactDir.appendingPathComponent("data.json")
    let w6RedactLogURL = w6RedactDir.appendingPathComponent("activity-log.jsonl")
    let w6RedactStore = AppStore(
        store: JSONFileStore(fileURL: w6RedactDataURL),
        useSeedOnly: false,
        nowProvider: { anchorNow }
    )
    let w6SecretProj = w6RedactStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "涉密并购案_W6",
            color: .pink,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false
        )
    )!
    _ = w6RedactStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "保留民事案_W6",
            color: .blue,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false
        )
    )!
    let w6DeletedProj = w6RedactStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "已删涉密历史案_W6",
            color: .orange,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false
        )
    )!
    let w6SecretEntry = w6RedactStore.auditStore.entries(forProjectID: w6SecretProj.id).first!
    let w6AnnAdded = w6RedactStore.addAuditAnnotation(entryID: w6SecretEntry.id, note: "绝密批注_SECRET_ANN_999")
    w6RedactStore.deleteProject(w6DeletedProj.id)
    let liveProjIDs = Set(w6RedactStore.data.projects.map(\.id))
    let historicalRedactable = w6RedactStore.auditStore.redactableHistoricalProjects(excludingLiveProjectIDs: liveProjIDs)
    let historicalFoundOK = historicalRedactable.contains { $0.id == w6DeletedProj.id && $0.name == "已删涉密历史案_W6" }

    let w6RedactedEntries = w6RedactStore.redactProjectAuditHistory(projectID: w6SecretProj.id)
    w6RedactStore.flushPendingAudit()
    let w6DiskAfterRedact = try! String(contentsOf: w6RedactLogURL, encoding: .utf8)
    let w6ReloadRedact = AppStore(store: JSONFileStore(fileURL: w6RedactDataURL), useSeedOnly: false)
    let w6RedactVerify = w6ReloadRedact.verifyAuditIntegrity()
    let w6AnnotationScrubbedOK = w6AnnAdded
        && historicalFoundOK
        && w6RedactedEntries > 0
        && !w6DiskAfterRedact.contains("绝密批注_SECRET_ANN_999")
        && !w6DiskAfterRedact.contains("涉密并购案_W6")
        && w6DiskAfterRedact.contains("保留民事案_W6")
        && w6RedactVerify.isValid
        && w6RedactVerify.redactedEntryCount == w6RedactedEntries

    // 44.8.2 P0-2: Middle-line JSONL corruption truncation + diskRecoveryIssue + reload persistence
    let w6CorruptDir = tmp.appendingPathComponent("s44-w6-midcorrupt", isDirectory: true)
    try! FileManager.default.createDirectory(at: w6CorruptDir, withIntermediateDirectories: true)
    let w6CorruptDataURL = w6CorruptDir.appendingPathComponent("data.json")
    let w6CorruptLogURL = w6CorruptDir.appendingPathComponent("activity-log.jsonl")
    let w6CorruptStore = AppStore(
        store: JSONFileStore(fileURL: w6CorruptDataURL),
        useSeedOnly: false,
        nowProvider: { anchorNow }
    )
    let w6CProj = w6CorruptStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "中段损坏恢复案",
            color: .teal,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false
        )
    )!
    let w6CNode = w6CorruptStore.addNode(title: "有效节点1", projectID: w6CProj.id)!
    var w6CNode2 = w6CNode
    w6CNode2.title = "有效节点2"
    w6CorruptStore.updateNode(w6CNode2)
    w6CorruptStore.flushPendingSave()

    let originalLines = (try! String(contentsOf: w6CorruptLogURL, encoding: .utf8))
        .split(separator: "\n", omittingEmptySubsequences: true)
        .map(String.init)
    let injectedCorrupt = ([originalLines[0], originalLines[1], "{corrupt-middle-line", originalLines[2]]).joined(separator: "\n") + "\n"
    try! injectedCorrupt.write(to: w6CorruptLogURL, atomically: true, encoding: .utf8)

    let w6RecoveredStore = AppStore(
        store: JSONFileStore(fileURL: w6CorruptDataURL),
        useSeedOnly: false,
        nowProvider: { anchorNow }
    )
    let w6HadRecoveryIssue = w6RecoveredStore.auditStore.hadTornTailRecovery
        && w6RecoveredStore.auditStore.diskRecoveryIssue != nil
        && w6RecoveredStore.auditStore.entries.count == 2
        && w6RecoveredStore.verifyAuditIntegrity().isValid
    w6RecoveredStore.auditStore.dismissDiskRecoveryIssue()
    let w6DismissedOK = w6RecoveredStore.auditStore.diskRecoveryIssue == nil

    var w6AfterRecoverNode = w6RecoveredStore.node(with: w6CNode.id)!
    w6AfterRecoverNode.title = "恢复后新增节点"
    w6RecoveredStore.updateNode(w6AfterRecoverNode)
    w6RecoveredStore.flushPendingSave()

    let w6SecondReload = AppStore(store: JSONFileStore(fileURL: w6CorruptDataURL), useSeedOnly: false)
    let w6MidCorruptSurvivesReloadOK = w6HadRecoveryIssue
        && w6DismissedOK
        && w6SecondReload.auditStore.entries.count == 3
        && w6SecondReload.auditStore.entries.first?.changes.first?.entityTitleSnapshot == "恢复后新增节点"
        && w6SecondReload.verifyAuditIntegrity().isValid

    // 44.8.3 P0-3: 3-Way Field Merge on .updated revert + same-field conflict warning + cascade warning
    let w6MergeDir = tmp.appendingPathComponent("s44-w6-merge", isDirectory: true)
    try! FileManager.default.createDirectory(at: w6MergeDir, withIntermediateDirectories: true)
    let w6MergeStore = AppStore(
        store: JSONFileStore(fileURL: w6MergeDir.appendingPathComponent("data.json")),
        useSeedOnly: false,
        nowProvider: { anchorNow }
    )
    let w6MProj = w6MergeStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "三路合并测试案",
            color: .blue,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false
        )
    )!
    let w6MNode = w6MergeStore.addNode(title: "合并节点", projectID: w6MProj.id)!
    let originalEnd = w6MNode.end

    // Edit #1: change notes only
    var m1 = w6MergeStore.node(with: w6MNode.id)!
    m1.notes = "第一次备注"
    w6MergeStore.updateNode(m1)
    let edit1Entry = w6MergeStore.auditStore.entries[0]

    // Edit #2: change end date & status only
    let laterEnd = originalEnd.addingTimeInterval(86400 * 5)
    var m2 = w6MergeStore.node(with: w6MNode.id)!
    m2.end = laterEnd
    m2.status = .inProgress
    w6MergeStore.updateNode(m2)

    let mergeRes = w6MergeStore.revertAuditEntry(edit1Entry.id)
    let mergedNode = w6MergeStore.node(with: w6MNode.id)!
    let threeWayPreserveOK: Bool
    if case .success(let mergeWarnings) = mergeRes {
        threeWayPreserveOK = mergedNode.notes == nil
            && mergedNode.end == laterEnd
            && mergedNode.status == .inProgress
            && mergeWarnings.isEmpty
    } else {
        threeWayPreserveOK = false
    }

    // Same-field conflict warning
    var c1 = w6MergeStore.node(with: w6MNode.id)!
    c1.notes = "冲突版本1"
    w6MergeStore.updateNode(c1)
    let conflictEntry = w6MergeStore.auditStore.entries[0]

    var c2 = w6MergeStore.node(with: w6MNode.id)!
    c2.notes = "冲突版本2"
    w6MergeStore.updateNode(c2)

    let conflictRes = w6MergeStore.revertAuditEntry(conflictEntry.id)
    let conflictWarningOK: Bool
    if case .success(let conflictWarnings) = conflictRes {
        conflictWarningOK = w6MergeStore.node(with: w6MNode.id)?.notes == nil
            && conflictWarnings.contains(where: { $0.contains("在此记录之后曾被再次修改") })
    } else {
        conflictWarningOK = false
    }

    // Cascade delete warning when reverting .created project that gained nodes/links afterward
    let w6CasProj = w6MergeStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "级联警告案",
            color: .green,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false
        )
    )!
    let casProjCreateEntry = w6MergeStore.auditStore.entries[0]
    w6MergeStore.selectedNodeID = nil
    let casN1 = w6MergeStore.addNode(title: "后续节点1", projectID: w6CasProj.id)!
    w6MergeStore.selectedNodeID = nil
    let casN2 = w6MergeStore.addNode(title: "后续节点2", projectID: w6CasProj.id)!
    _ = w6MergeStore.addLink(sourceID: casN1.id, targetID: casN2.id, kind: .reference)!
    let casRevertRes = w6MergeStore.revertAuditEntry(casProjCreateEntry.id)
    let cascadeWarningOK: Bool
    if case .success(let casWarnings) = casRevertRes {
        cascadeWarningOK = casWarnings.contains(where: { $0.contains("后续新增的 2 个下属节点与 1 条关联连线") })
            && w6MergeStore.project(with: w6CasProj.id) == nil
    } else {
        cascadeWarningOK = false
    }
    w6MergeStore.flushPendingSave()

    // 44.8.4 P1-1: NodeLink endpoint diff ("关联端点")
    w6MergeStore.selectedNodeID = nil
    let linkNodeA = w6MergeStore.addNode(title: "端点甲", projectID: w6MProj.id)!
    w6MergeStore.selectedNodeID = nil
    let linkNodeB = w6MergeStore.addNode(title: "端点乙", projectID: w6MProj.id)!
    w6MergeStore.selectedNodeID = nil
    let linkNodeC = w6MergeStore.addNode(title: "端点丙", projectID: w6MProj.id)!
    var mutableLink = w6MergeStore.addLink(sourceID: linkNodeA.id, targetID: linkNodeB.id, kind: .reference)!
    mutableLink.sourceNodeID = linkNodeB.id
    mutableLink.targetNodeID = linkNodeC.id
    w6MergeStore.updateLink(mutableLink)
    let linkUpdateEntry = w6MergeStore.auditStore.entries[0]
    let endpointField = linkUpdateEntry.changes.first(where: { $0.entityType == .nodeLink })?.fieldChanges.first(where: { $0.fieldKey == "endpoints" })
    let linkEndpointDiffOK = linkUpdateEntry.source == .editNodeLink
        && endpointField?.fieldLabel == "关联端点"
        && endpointField?.oldValue == "端点甲 → 端点乙"
        && endpointField?.newValue == "端点乙 → 端点丙"

    // 44.8.5 P1-2 & P0-5: No-op updateNode / saveProjectFromEditor does NOT push undoStack or wipe redoStack + sanitized export
    var nForRedo = w6MergeStore.node(with: linkNodeA.id)!
    nForRedo.title = "端点甲_改"
    w6MergeStore.updateNode(nForRedo)
    w6MergeStore.undo()
    let undoDepthBeforeNoOp = w6MergeStore.undoStack.count
    let redoDepthBeforeNoOp = w6MergeStore.redoStack.count
    let liveNodeA = w6MergeStore.node(with: linkNodeA.id)!
    w6MergeStore.updateNode(liveNodeA)
    let liveMProj = w6MergeStore.project(with: w6MProj.id)!
    _ = w6MergeStore.saveProjectFromEditor(
        existingProjectID: liveMProj.id,
        input: ProjectEditorInput(
            name: liveMProj.name,
            color: liveMProj.color,
            customColorHex: liveMProj.customColorHex,
            caseNumber: liveMProj.caseNumber,
            court: liveMProj.court,
            parties: [],
            blueprintID: nil,
            folderPath: liveMProj.folderPath,
            folderBookmarkData: liveMProj.folderBookmarkData,
            isArchived: liveMProj.isArchived
        )
    )
    let noOpUndoPreservedOK = redoDepthBeforeNoOp > 0
        && w6MergeStore.undoStack.count == undoDepthBeforeNoOp
        && w6MergeStore.redoStack.count == redoDepthBeforeNoOp

    let exportedData = try! w6MergeStore.auditStore.exportEntriesJSON()
    let exportedEntries = try! JSONDecoder().decode([AuditLogEntry].self, from: exportedData)
    let exportSanitizedOK = !exportedEntries.isEmpty
        && exportedEntries.flatMap(\.changes).allSatisfy { $0.beforeJSON == nil && $0.afterJSON == nil }

    // 44.8.6 P2-3(2): pruneOldEntries preserves original sequence and recordHash of surviving entries
    let w6PruneDir = tmp.appendingPathComponent("s44-w6-prune", isDirectory: true)
    try! FileManager.default.createDirectory(at: w6PruneDir, withIntermediateDirectories: true)
    let w6PruneStore = AppStore(
        store: JSONFileStore(fileURL: w6PruneDir.appendingPathComponent("data.json")),
        useSeedOnly: false,
        nowProvider: { anchorNow }
    )
    let w6PProj = w6PruneStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "裁剪保号案",
            color: .purple,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false
        )
    )!
    let w6PNode = w6PruneStore.addNode(title: "裁剪节点", projectID: w6PProj.id)!
    for idx in 1...15 {
        var pn = w6PruneStore.node(with: w6PNode.id)!
        pn.title = "裁剪节点_\(idx)"
        w6PruneStore.updateNode(pn)
    }
    let expectedSurvivors = Array(w6PruneStore.auditStore.entries.prefix(5)).map { ($0.id, $0.sequence, $0.recordHash) }
    let prunedImmCount = w6PruneStore.pruneAuditHistory(keepingMaxEntries: 5)
    w6PruneStore.flushPendingAudit()
    let actualSurvivors = w6PruneStore.auditStore.entries.map { ($0.id, $0.sequence, $0.recordHash) }
    let pruneVerifyImm = w6PruneStore.verifyAuditIntegrity()
    let pruneImmutableOK = prunedImmCount > 0
        && pruneVerifyImm.isValid
        && actualSurvivors.count == expectedSurvivors.count
        && zip(expectedSurvivors, actualSurvivors).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 && $0.2 == $1.2 }

    // 44.8.7 P2-3(3): OperatorIdentity.makeInitials, sanitizeSystemFullName, & roleSuggestions(for:)
    let operatorRulesOK = OperatorIdentity.makeInitials(from: "@张律师") == "张"
        && OperatorIdentity.makeInitials(from: "alex 王明") == "王"
        && OperatorIdentity.makeInitials(from: "@alice") == "A"
        && OperatorIdentity.sanitizeSystemFullName("张三的Mac") == "办案人员"
        && OperatorIdentity.roleSuggestions(for: .engineering).contains("技术负责人")
        && OperatorIdentity.roleSuggestions(for: .legal).contains("主办律师")

    check("44.8 Wave 6A 回归：批注脱敏、中段损坏修复、三路外科合并+冲突/级联警告、连线端点差异、零差不压撤销栈、裁剪保号及人员缩写",
          w6AnnotationScrubbedOK && w6MidCorruptSurvivesReloadOK
          && threeWayPreserveOK && conflictWarningOK && cascadeWarningOK
          && linkEndpointDiffOK && noOpUndoPreservedOK && exportSanitizedOK
          && pruneImmutableOK && operatorRulesOK)

    // 44.9 Wave 6C Regression Checks (P1-1, P1-2, P2-1; P1-4 openActivityLog + AppView.activity wired in Step 4)
    // 44.9.1 P1-1: pruneAuditHistory(keepingMaxEntries: 0) -> addNode + addAuditAnnotation + redactProjectAuditHistory + reload
    let w6cPrune0Dir = tmp.appendingPathComponent("s44-w6c-prune0", isDirectory: true)
    try! FileManager.default.createDirectory(at: w6cPrune0Dir, withIntermediateDirectories: true)
    let w6cPrune0DataURL = w6cPrune0Dir.appendingPathComponent("data.json")
    let w6cPrune0Store = AppStore(
        store: JSONFileStore(fileURL: w6cPrune0DataURL),
        useSeedOnly: false,
        nowProvider: { anchorNow }
    )
    let w6cPrune0Proj = w6cPrune0Store.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "零保留裁剪案",
            color: .teal,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false
        )
    )!
    _ = w6cPrune0Store.addNode(title: "裁剪前节点", projectID: w6cPrune0Proj.id)!
    let pruned0Count = w6cPrune0Store.pruneAuditHistory(keepingMaxEntries: 0)
    let postPrune0Valid = w6cPrune0Store.verifyAuditIntegrity().isValid
    w6cPrune0Store.selectedNodeID = nil
    _ = w6cPrune0Store.addNode(title: "裁剪归零后节点", projectID: w6cPrune0Proj.id)!
    let postPrune0Entry = w6cPrune0Store.auditStore.entries.first!
    let postPrune0AnnOK = w6cPrune0Store.addAuditAnnotation(entryID: postPrune0Entry.id, note: "归零后批注")
    let postPrune0Redacted = w6cPrune0Store.redactProjectAuditHistory(projectID: w6cPrune0Proj.id)
    w6cPrune0Store.flushPendingAudit()
    let w6cPrune0Reload = AppStore(store: JSONFileStore(fileURL: w6cPrune0DataURL), useSeedOnly: false)
    let w6cPrune0ReloadVerify = w6cPrune0Reload.verifyAuditIntegrity()
    let w6cPrune0ChainOK = pruned0Count >= 2
        && postPrune0Valid
        && postPrune0AnnOK
        && postPrune0Redacted == 1
        && w6cPrune0Store.verifyAuditIntegrity().isValid
        && w6cPrune0ReloadVerify.isValid
        && w6cPrune0Reload.auditStore.entries.count == 1
        && w6cPrune0Reload.auditStore.entries.first?.isRedacted == true
        && w6cPrune0Reload.auditStore.prunedEntryCountTotal == pruned0Count

    // 44.9.2 P1-2: 3-way Project revert where Entry #1 changed folderBookmarkData on "/Cases/A" and Entry #2 cleared folderPath = nil
    let w6cDir = tmp.appendingPathComponent("s44-w6c-revert", isDirectory: true)
    try! FileManager.default.createDirectory(at: w6cDir, withIntermediateDirectories: true)
    let w6cStore = AppStore(
        store: JSONFileStore(fileURL: w6cDir.appendingPathComponent("data.json")),
        useSeedOnly: false,
        nowProvider: { anchorNow }
    )
    let w6cFolderProj = w6cStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "书签防泄漏案",
            color: .blue,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [],
            blueprintID: nil,
            folderPath: "/Cases/A",
            folderBookmarkData: Data("bm1".utf8),
            isArchived: false
        )
    )!
    _ = w6cStore.saveProjectFromEditor(
        existingProjectID: w6cFolderProj.id,
        input: ProjectEditorInput(
            name: "书签防泄漏案",
            color: .blue,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [],
            blueprintID: nil,
            folderPath: "/Cases/A",
            folderBookmarkData: Data("bm2".utf8),
            isArchived: false,
            extraNote: "更新书签版本"
        )
    )!
    let w6cBookmarkEntry1 = w6cStore.auditStore.entries[0]
    _ = w6cStore.saveProjectFromEditor(
        existingProjectID: w6cFolderProj.id,
        input: ProjectEditorInput(
            name: "书签防泄漏案",
            color: .blue,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false,
            extraNote: "更新书签版本"
        )
    )!
    let w6cFolderRevertRes = w6cStore.revertAuditEntry(w6cBookmarkEntry1.id)
    let w6cFolderAfter = w6cStore.project(with: w6cFolderProj.id)
    let w6cBookmarkGuardOK: Bool
    if case .success = w6cFolderRevertRes {
        w6cBookmarkGuardOK = w6cFolderAfter?.folderPath == nil
            && w6cFolderAfter?.folderBookmarkData == nil
            && w6cFolderAfter?.extraNote == nil
    } else {
        w6cBookmarkGuardOK = false
    }

    // 44.9.3 P2-1: 3-way Project revert where reverting parties invalidates live handler's representedPartyPersonId
    let w6cPartyP = w6cStore.addPerson(name: "乙当事人", kind: .legalEntity)
    let w6cLawyerL = w6cStore.addPerson(name: "陈律师", kind: .lawyer)
    let w6cRepProj = w6cStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "代理绑定兼容案",
            color: .purple,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [
                ProjectEditorPartyInput(existingPersonID: w6cPartyP.id, newPersonName: nil, role: .plaintiff, side: .ours),
            ],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false,
            handlerInputs: [
                ProjectEditorHandlerInput(
                    existingPersonID: w6cLawyerL.id,
                    newPersonName: nil,
                    role: .ourLawyer,
                    representedPartyPersonId: nil
                ),
            ]
        )
    )!
    _ = w6cStore.saveProjectFromEditor(
        existingProjectID: w6cRepProj.id,
        input: ProjectEditorInput(
            name: "代理绑定兼容案",
            color: .purple,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [
                ProjectEditorPartyInput(existingPersonID: w6cPartyP.id, newPersonName: nil, role: .defendant, side: .opposing),
            ],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false,
            handlerInputs: [
                ProjectEditorHandlerInput(
                    existingPersonID: w6cLawyerL.id,
                    newPersonName: nil,
                    role: .ourLawyer,
                    representedPartyPersonId: nil
                ),
            ]
        )
    )!
    let w6cPartiesFlipEntry = w6cStore.auditStore.entries[0]
    _ = w6cStore.saveProjectFromEditor(
        existingProjectID: w6cRepProj.id,
        input: ProjectEditorInput(
            name: "代理绑定兼容案",
            color: .purple,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [
                ProjectEditorPartyInput(existingPersonID: w6cPartyP.id, newPersonName: nil, role: .defendant, side: .opposing),
            ],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false,
            handlerInputs: [
                ProjectEditorHandlerInput(
                    existingPersonID: w6cLawyerL.id,
                    newPersonName: nil,
                    role: .opposingLawyer,
                    representedPartyPersonId: w6cPartyP.id
                ),
            ]
        )
    )!
    let w6cRepRevertRes = w6cStore.revertAuditEntry(w6cPartiesFlipEntry.id)
    let w6cRepAfter = w6cStore.project(with: w6cRepProj.id)
    let w6cRepHandlerAfter = w6cRepAfter?.handlers.first(where: { $0.personId == w6cLawyerL.id })
    let w6cRepPartyAfter = w6cRepAfter?.parties.first(where: { $0.personId == w6cPartyP.id })
    let w6cRepCompatWarningOK: Bool
    if case .success(let repWarnings) = w6cRepRevertRes {
        w6cRepCompatWarningOK = w6cRepHandlerAfter?.representedPartyPersonId == nil
            && w6cRepHandlerAfter?.role == .opposingLawyer
            && w6cRepPartyAfter?.side == .ours
            && repWarnings.contains("「代理绑定兼容案」中部分代理律师的委托当事人阵营已变动或移除，已自动解除不兼容的代理绑定")
    } else {
        w6cRepCompatWarningOK = false
    }
    // 44.9.4 P1-4: openActivityLog increments activityNavigationToken on repeated calls with identical parameters
    let navToken0 = w6cStore.activityNavigationToken
    w6cStore.requestReturnToWorkspace = true
    w6cStore.openActivityLog(projectID: w6cRepProj.id, entityID: nil, highlightEntryID: w6cPartiesFlipEntry.id)
    let navToken1 = w6cStore.activityNavigationToken
    let navClearedReturn1 = !w6cStore.requestReturnToWorkspace && w6cStore.requestedView == .activity
    w6cStore.openActivityLog(projectID: w6cRepProj.id, entityID: nil, highlightEntryID: w6cPartiesFlipEntry.id)
    let navToken2 = w6cStore.activityNavigationToken
    let w6cNavTokenOK = navToken1 == navToken0 &+ 1
        && navToken2 == navToken0 &+ 2
        && navClearedReturn1
        && !w6cStore.requestReturnToWorkspace
    w6cStore.flushPendingSave()

    check("44.9 Wave 6C 回归：零保留检查点续链、卷宗书签空路径防泄漏、代理绑定不兼容解除警告及重复导航令牌递增",
          w6cPrune0ChainOK && w6cBookmarkGuardOK && w6cRepCompatWarningOK && w6cNavTokenOK)

    // 44.10 Wave 6D Regression Checks (P1-1, P2-3)
    // 44.10.1 deleteProject(secretID) + redactProjectAuditHistory(projectID: secretID) + undo()
    let w6dDir = tmp.appendingPathComponent("s44-w6d-redact-undo", isDirectory: true)
    try! FileManager.default.createDirectory(at: w6dDir, withIntermediateDirectories: true)
    let w6dDataURL = w6dDir.appendingPathComponent("data.json")
    let w6dLogURL = w6dDir.appendingPathComponent("activity-log.jsonl")
    let w6dStore = AppStore(
        store: JSONFileStore(fileURL: w6dDataURL),
        useSeedOnly: false,
        nowProvider: { anchorNow }
    )
    let w6dKeepProj = w6dStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "普通留存案_W6D",
            color: .teal,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false
        )
    )!
    let w6dSecretProj = w6dStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "绝密特级并购案_W6D",
            color: .orange,
            customColorHex: nil,
            caseNumber: "W6D-SECRET-001",
            court: nil,
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false
        )
    )!
    let w6dSecretNode1 = w6dStore.addNode(title: "绝密节点一_W6D", projectID: w6dSecretProj.id)!
    let w6dSecretNode2 = w6dStore.addNode(title: "绝密节点二_W6D", projectID: w6dSecretProj.id)!
    _ = w6dStore.addLink(sourceID: w6dSecretNode1.id, targetID: w6dSecretNode2.id, kind: .dependency)
    w6dStore.selectedNodeID = nil
    w6dStore.activityFilterProjectID = w6dSecretProj.id
    w6dStore.activityFilterEntityID = w6dSecretNode1.id
    w6dStore.activityHighlightEntryID = w6dStore.auditStore.entries.first?.id

    w6dStore.deleteProject(w6dSecretProj.id)
    let w6dRedactedCount = w6dStore.redactProjectAuditHistory(projectID: w6dSecretProj.id)
    let w6dFilterClearedOnDeleteRedact = w6dStore.activityFilterProjectID == nil
        && w6dStore.activityFilterEntityID == nil
        && w6dStore.activityHighlightEntryID == nil

    // 尝试连续 undo() 验证绝密案件、节点与连线快照已被彻底清除，绝不可复活或再次写入明文
    while w6dStore.canUndo {
        w6dStore.undo()
    }
    w6dStore.flushPendingAudit()
    let w6dDiskAfterUndo = try! String(contentsOf: w6dLogURL, encoding: .utf8)
    let w6dReloaded = AppStore(store: JSONFileStore(fileURL: w6dDataURL), useSeedOnly: false)
    let w6dRedactUndoOK = w6dRedactedCount >= 4
        && w6dFilterClearedOnDeleteRedact
        && w6dStore.project(with: w6dSecretProj.id) == nil
        && w6dStore.node(with: w6dSecretNode1.id) == nil
        && w6dStore.node(with: w6dSecretNode2.id) == nil
        && !w6dDiskAfterUndo.contains("绝密特级并购案_W6D")
        && !w6dDiskAfterUndo.contains("绝密节点一_W6D")
        && !w6dDiskAfterUndo.contains("W6D-SECRET-001")
        && w6dStore.verifyAuditIntegrity().isValid
        && w6dReloaded.verifyAuditIntegrity().isValid
        && w6dReloaded.project(with: w6dSecretProj.id) == nil
        && w6dKeepProj.name == "普通留存案_W6D"

    // 44.10.2 resetToEmptyWorkspace() clears activityFilterProjectID, activityFilterEntityID, activityHighlightEntryID
    let w6dResetStore = AppStore(useSeedOnly: true, nowProvider: { anchorNow })
    let w6dResetProj = w6dResetStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "重置清筛测试案",
            color: .blue,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false
        )
    )!
    let w6dResetNode = w6dResetStore.addNode(title: "重置测试节点", projectID: w6dResetProj.id)!
    w6dResetStore.activityFilterProjectID = w6dResetProj.id
    w6dResetStore.activityFilterEntityID = w6dResetNode.id
    w6dResetStore.activityHighlightEntryID = w6dResetStore.auditStore.entries.first?.id
    w6dResetStore.resetToEmptyWorkspace()
    let w6dResetClearsFiltersOK = w6dResetStore.activityFilterProjectID == nil
        && w6dResetStore.activityFilterEntityID == nil
        && w6dResetStore.activityHighlightEntryID == nil

    // 44.10.3 programmatic zero-diff updateNode(unchangedNode, debounced: true) preserves existing redoStack
    let w6dZeroDiffStore = AppStore(useSeedOnly: true, nowProvider: { anchorNow })
    let w6dZeroProj = w6dZeroDiffStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "零差防抖重做栈保护案",
            color: .purple,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false
        )
    )!
    var w6dZeroNode = w6dZeroDiffStore.addNode(title: "原节点标题", projectID: w6dZeroProj.id)!
    w6dZeroNode.title = "修改后节点标题"
    w6dZeroDiffStore.updateNode(w6dZeroNode, debounced: false)
    w6dZeroDiffStore.undo()
    let redoCountBefore = w6dZeroDiffStore.redoStack.count
    let auditCountBefore = w6dZeroDiffStore.auditStore.entries.count
    let unchangedSnapshotNode = w6dZeroDiffStore.node(with: w6dZeroNode.id)!
    w6dZeroDiffStore.updateNode(unchangedSnapshotNode, debounced: true)
    let redoCountAfter = w6dZeroDiffStore.redoStack.count
    let auditCountAfter = w6dZeroDiffStore.auditStore.entries.count
    w6dZeroDiffStore.redo()
    let w6dZeroDiffPreservesRedoOK = redoCountBefore == 1
        && redoCountAfter == 1
        && auditCountAfter == auditCountBefore
        && w6dZeroDiffStore.node(with: w6dZeroNode.id)?.title == "修改后节点标题"

    // 44.10.4 live-project redaction purges resolveAlert / updatePerson / saveCaseSelectionGroup undo snapshots
    let w6dLiveDir = tmp.appendingPathComponent("s44-w6d-live-redact-undo", isDirectory: true)
    try! FileManager.default.createDirectory(at: w6dLiveDir, withIntermediateDirectories: true)
    let w6dLiveDataURL = w6dLiveDir.appendingPathComponent("data.json")
    let w6dLiveLogURL = w6dLiveDir.appendingPathComponent("activity-log.jsonl")
    let w6dLiveStore = AppStore(
        store: JSONFileStore(fileURL: w6dLiveDataURL),
        useSeedOnly: false,
        nowProvider: { anchorNow }
    )
    let w6dLiveSecretProj = w6dLiveStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "在办绝密案_W6D_Live",
            color: .orange,
            customColorHex: nil,
            caseNumber: "W6D-LIVE-001",
            court: nil,
            parties: [
                ProjectEditorPartyInput(
                    existingPersonID: nil,
                    newPersonName: "绝密当事人原名_W6D",
                    role: .plaintiff,
                    side: .ours
                )
            ],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false
        )
    )!
    let w6dLivePartyPersonID = w6dLiveSecretProj.parties.first!.personId
    let w6dLiveSrcNode = w6dLiveStore.addNode(title: "在办绝密上游节点_W6D", projectID: w6dLiveSecretProj.id)!
    w6dLiveStore.selectedNodeID = nil
    let w6dLiveDstNode = w6dLiveStore.addNode(title: "在办绝密下游节点_W6D", projectID: w6dLiveSecretProj.id)!
    let w6dLiveAlertLink = w6dLiveStore.addLink(
        sourceID: w6dLiveSrcNode.id,
        targetID: w6dLiveDstNode.id,
        kind: .dependency,
        notifyOnSourceDone: true
    )!
    w6dLiveStore.setStatus(w6dLiveSrcNode.id, .done)
    let w6dLiveAlertID = w6dLiveStore.data.triggeredAlerts.first(where: { $0.linkID == w6dLiveAlertLink.id })!.id
    w6dLiveStore.resolveAlert(w6dLiveAlertID)
    w6dLiveStore.updatePerson(
        id: w6dLivePartyPersonID,
        name: "绝密当事人改名_W6D",
        kind: .legalEntity,
        phone: "13900001111",
        note: "绝密人员备注_W6D"
    )
    w6dLiveStore.toggleCaseSelection(w6dLiveSecretProj.id)
    let w6dLiveSavedGroup = w6dLiveStore.saveCaseSelectionGroup(name: "绝密聚焦组_W6D")
    let w6dLivePreRedactUndoCount = w6dLiveStore.undoStack.count

    let w6dLiveRedactedCount = w6dLiveStore.redactProjectAuditHistory(projectID: w6dLiveSecretProj.id)
    let w6dLivePostRedactUndoCount = w6dLiveStore.undoStack.count
    while w6dLiveStore.canUndo {
        w6dLiveStore.undo()
    }
    w6dLiveStore.flushPendingAudit()
    let w6dLiveDiskAfterUndo = try! String(contentsOf: w6dLiveLogURL, encoding: .utf8)
    let w6dLiveReloaded = AppStore(store: JSONFileStore(fileURL: w6dLiveDataURL), useSeedOnly: false)
    let w6dLiveRedactOK = w6dLiveSavedGroup != nil
        && w6dLivePreRedactUndoCount >= 6
        && w6dLivePostRedactUndoCount == 0
        && w6dLiveRedactedCount >= 6
        && w6dLiveStore.project(with: w6dLiveSecretProj.id) != nil
        && w6dLiveStore.data.triggeredAlerts.first(where: { $0.id == w6dLiveAlertID })?.isResolved == true
        && w6dLiveStore.person(id: w6dLivePartyPersonID)?.name == "绝密当事人改名_W6D"
        && !w6dLiveDiskAfterUndo.contains("绝密当事人原名_W6D")
        && !w6dLiveDiskAfterUndo.contains("绝密当事人改名_W6D")
        && !w6dLiveDiskAfterUndo.contains("绝密人员备注_W6D")
        && !w6dLiveDiskAfterUndo.contains("绝密聚焦组_W6D")
        && !w6dLiveDiskAfterUndo.contains("在办绝密案_W6D_Live")
        && w6dLiveStore.verifyAuditIntegrity().isValid
        && w6dLiveReloaded.verifyAuditIntegrity().isValid

    check("44.10 Wave 6D 回归：脱敏防撤销复活与清筛、工作区重置清空操作记录筛选、程序零差防抖不清空重做栈、在办项目脱敏清除告警/人员/案件组撤销栈",
          w6dRedactUndoOK && w6dResetClearsFiltersOK && w6dZeroDiffPreservesRedoOK && w6dLiveRedactOK)

    // 44.11 v0.6.0 commitNewNodeDraft Atomic Audit Transaction (.createNode + .createChildNode) & Pure-UI Isolation
    let draftDir = tmp.appendingPathComponent("s44-draft-audit", isDirectory: true)
    try! FileManager.default.createDirectory(at: draftDir, withIntermediateDirectories: true)
    let draftStore = AppStore(
        store: JSONFileStore(fileURL: draftDir.appendingPathComponent("data.json")),
        useSeedOnly: false,
        nowProvider: { anchorNow }
    )
    let draftProj = draftStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "草稿原子审计案",
            color: .blue,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false
        )
    )!
    let predNode = draftStore.addNode(title: "前置主节点", projectID: draftProj.id)!
    draftStore.flushPendingSave()

    // Pure UI actions must emit 0 audit entries
    let auditBeforeUI = draftStore.auditStore.entries.count
    draftStore.selectedNodeID = predNode.id
    _ = draftStore.requestNewNode(projectID: draftProj.id)
    draftStore.showFeedback(icon: "info.circle", message: "纯UI提示")
    draftStore.cancelNewNodeDraft()
    draftStore.dismissFeedback()
    let pureUINoAuditOK = draftStore.auditStore.entries.count == auditBeforeUI

    // Atomic .createNode with predecessor dependency link
    draftStore.selectedNodeID = predNode.id
    _ = draftStore.requestNewNode(projectID: draftProj.id)
    var rootDraft = draftStore.pendingNewNodeDraft!
    rootDraft.title = "提交新节点"
    rootDraft.deadlineKind = .statutory
    rootDraft.linkToPredecessor = true
    let committedRoot = draftStore.commitNewNodeDraft(rootDraft)
    let rootEntry = draftStore.auditStore.entries.first
    let rootAtomicOK = committedRoot != nil
        && draftStore.auditStore.entries.count == auditBeforeUI + 1
        && rootEntry?.source == .createNode
        && rootEntry?.changes.contains(where: { $0.entityType == .node && $0.entityID == committedRoot?.id }) == true
        && rootEntry?.changes.contains(where: { $0.entityType == .nodeLink }) == true

    // Atomic .createChildNode when parentID != nil
    let auditBeforeChildDraft = draftStore.auditStore.entries.count
    _ = draftStore.requestNewNode(projectID: draftProj.id, parent: predNode, kind: .branch)
    var childDraft = draftStore.pendingNewNodeDraft!
    childDraft.title = "提交子分支"
    let committedChild = draftStore.commitNewNodeDraft(childDraft)
    let childEntry = draftStore.auditStore.entries.first
    let childAtomicOK = committedChild != nil
        && committedChild?.parentID == predNode.id
        && draftStore.auditStore.entries.count == auditBeforeChildDraft + 1
        && childEntry?.source == .createChildNode
        && childEntry?.changes.contains(where: { $0.entityType == .node && $0.entityID == committedChild?.id }) == true
    draftStore.flushPendingSave()

    check("44.11 v0.6.0 新建节点草稿：纯 UI 操作零审计日志，commitNewNodeDraft 原子产出单条 .createNode（含先决连线）与 .createChildNode 审计记录",
          pureUINoAuditOK && rootAtomicOK && childAtomicOK)

    // Section 45: Wave C — mergePerson & debounced updatePerson
    let mergeDir = tmp.appendingPathComponent("s45-merge-person", isDirectory: true)
    try! FileManager.default.createDirectory(at: mergeDir, withIntermediateDirectories: true)
    var mergeClock = anchorNow
    let mergeDataURL = mergeDir.appendingPathComponent("data.json")
    let mergeStore = AppStore(
        store: JSONFileStore(fileURL: mergeDataURL),
        useSeedOnly: false,
        nowProvider: { mergeClock }
    )
    let targetPerson = mergeStore.addPerson(
        name: "华盛建筑集团有限公司",
        kind: .legalEntity,
        phone: nil,
        note: "总包方",
        lawFirm: nil,
        aliases: ["华盛集团"]
    )
    let sourcePerson = mergeStore.addPerson(
        name: "华盛建工",
        kind: .legalEntity,
        phone: "13800138000",
        note: "历史简称",
        lawFirm: nil,
        aliases: ["华盛集团", "HSJG"]
    )
    let lawyerPerson = mergeStore.addPerson(
        name: "陈律师",
        kind: .lawyer,
        lawFirm: "金禾所"
    )
    let thirdPerson = mergeStore.addPerson(name: "王总", kind: .natural)

    // 45.1 debounced updatePerson coalescing
    let auditBeforeDebouncedEdit = mergeStore.auditStore.entries.count
    mergeStore.updatePerson(
        id: lawyerPerson.id,
        name: "陈律师",
        kind: .lawyer,
        phone: "13911112222",
        note: "第一版",
        lawFirm: "金禾所",
        aliases: [],
        debounced: true
    )
    mergeClock = mergeClock.addingTimeInterval(0.2)
    mergeStore.updatePerson(
        id: lawyerPerson.id,
        name: "陈律师",
        kind: .lawyer,
        phone: "13911112222",
        note: "第二版",
        lawFirm: "金禾律所",
        aliases: ["陈律"],
        debounced: true
    )
    mergeStore.flushPendingSave()
    let reloadedAfterDebounce = try! JSONFileStore(fileURL: mergeDataURL).load()!
    let debouncedPersonOK = mergeStore.auditStore.entries.count == auditBeforeDebouncedEdit + 1
        && reloadedAfterDebounce.persons.first(where: { $0.id == lawyerPerson.id })?.note == "第二版"
        && reloadedAfterDebounce.persons.first(where: { $0.id == lawyerPerson.id })?.lawFirm == "金禾律所"
    check("45.1 updatePerson(debounced: true) 合并防抖审计并经 flushPendingSave 持久化", debouncedPersonOK)

    // Setup projects & relations referencing both sourcePerson and targetPerson
    let mergeProj1 = mergeStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "合并测试案一",
            color: .blue,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [
                ProjectEditorPartyInput(existingPersonID: targetPerson.id, newPersonName: nil, role: nil, side: .ours),
                ProjectEditorPartyInput(existingPersonID: sourcePerson.id, newPersonName: nil, role: .plaintiff, side: nil),
            ],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false,
            handlerInputs: [
                ProjectEditorHandlerInput(
                    existingPersonID: lawyerPerson.id,
                    role: .ourLawyer,
                    note: "主办",
                    representedPartyPersonId: sourcePerson.id
                ),
                ProjectEditorHandlerInput(
                    existingPersonID: sourcePerson.id,
                    role: .internalContact,
                    note: "旧对接"
                ),
            ]
        )
    )!
    let mergeProj2 = mergeStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "合并测试案二",
            color: .teal,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [
                ProjectEditorPartyInput(existingPersonID: sourcePerson.id, newPersonName: nil, role: .defendant, side: .opposing),
            ],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false,
            handlerInputs: [
                ProjectEditorHandlerInput(
                    existingPersonID: lawyerPerson.id,
                    role: .opposingLawyer,
                    representedPartyPersonId: sourcePerson.id
                ),
            ]
        )
    )!

    _ = mergeStore.addRelation(fromId: thirdPerson.id, toId: sourcePerson.id, type: .legalRepresentative, note: "来源备注")
    _ = mergeStore.addRelation(fromId: thirdPerson.id, toId: targetPerson.id, type: .legalRepresentative, note: nil)
    _ = mergeStore.addRelation(fromId: sourcePerson.id, toId: targetPerson.id, type: .other, note: "自关联应移除")

    mergeStore.selectedPersonID = sourcePerson.id
    mergeStore.caseFilter.personIDs = [sourcePerson.id]
    mergeStore.relationFocus = .person(sourcePerson.id)

    let mergedOK = mergeStore.mergePerson(sourceID: sourcePerson.id, into: targetPerson.id)
    let updatedTarget = mergeStore.person(id: targetPerson.id)
    let updatedProj1 = mergeStore.project(with: mergeProj1.id)!
    let updatedProj2 = mergeStore.project(with: mergeProj2.id)!
    let migratedRels = mergeStore.relations(forPerson: targetPerson.id)
    let mergeEntry = mergeStore.auditStore.entries.first

    let metadataMergedOK = mergedOK
        && mergeStore.person(id: sourcePerson.id) == nil
        && updatedTarget?.aliases == ["华盛集团", "华盛建工", "HSJG"]
        && updatedTarget?.phone == "13800138000"
        && updatedTarget?.note == "总包方\n历史简称"
    let projectsMigratedOK = updatedProj1.parties.count == 1
        && updatedProj1.parties[0].personId == targetPerson.id
        && updatedProj1.parties[0].role == .plaintiff
        && updatedProj1.parties[0].side == .ours
        && updatedProj1.handlers.first(where: { $0.personId == lawyerPerson.id })?.representedPartyPersonId == targetPerson.id
        && updatedProj1.handlers.contains(where: { $0.personId == targetPerson.id && $0.role == .internalContact })
        && updatedProj2.parties.count == 1
        && updatedProj2.parties[0].personId == targetPerson.id
        && updatedProj2.handlers.first(where: { $0.personId == lawyerPerson.id })?.representedPartyPersonId == targetPerson.id
    let relationsAndFocusOK = migratedRels.count == 1
        && migratedRels[0].fromId == thirdPerson.id
        && migratedRels[0].toId == targetPerson.id
        && migratedRels[0].note == "来源备注"
        && mergeStore.selectedPersonID == targetPerson.id
        && mergeStore.caseFilter.personIDs == [targetPerson.id]
        && mergeStore.relationFocus == .person(targetPerson.id)
        && mergeEntry?.source == .mergePerson
    check("45.2 mergePerson 无损合并元数据、案件引用去重、关系去自环/去重、UI焦点与 .mergePerson 审计",
          metadataMergedOK && projectsMigratedOK && relationsAndFocusOK)

    // 45.3 Undo restores sourcePerson, projects, and relations
    mergeStore.undo()
    let undoMergedOK = mergeStore.person(id: sourcePerson.id) != nil
        && mergeStore.person(id: targetPerson.id)?.aliases == ["华盛集团"]
        && mergeStore.project(with: mergeProj1.id)?.parties.count == 2
        && mergeStore.project(with: mergeProj2.id)?.parties.first?.personId == sourcePerson.id
        && mergeStore.data.personRelations.count == 3
    check("45.3 mergePerson 支持 ⌘Z 单帧原子撤销恢复", undoMergedOK)

    // 45.4 外科手术式 .mergePerson 选择性还原：保留合并后新增的 Party C、案件改名与目标人员新增别名
    let partyCPerson = mergeStore.addPerson(name: "丙第三人公司", kind: .legalEntity)
    _ = mergeStore.mergePerson(sourceID: sourcePerson.id, into: targetPerson.id)
    let surgicalMergeEntryID = mergeStore.auditStore.entries.first!.id

    // 合并后为 targetPerson 追加一个新别名，测试 3-way alias 合并保留后续别名
    if let liveTarget = mergeStore.person(id: targetPerson.id) {
        mergeStore.updatePerson(
            id: liveTarget.id,
            name: liveTarget.name,
            kind: liveTarget.kind,
            phone: liveTarget.phone,
            note: liveTarget.note,
            lawFirm: liveTarget.lawFirm,
            aliases: liveTarget.aliases + ["后期新别名"],
            debounced: false
        )
    }

    // 在 mergeProj2（合并前仅有 sourcePerson）上新增 Party C 并修改 Project.name
    let liveProj2BeforeRevert = mergeStore.project(with: mergeProj2.id)!
    let updatedPartyInputs = liveProj2BeforeRevert.parties.map {
        ProjectEditorPartyInput(existingPersonID: $0.personId, newPersonName: nil, role: $0.role, side: $0.side)
    } + [
        ProjectEditorPartyInput(existingPersonID: partyCPerson.id, newPersonName: nil, role: .thirdParty, side: .ours),
    ]
    let updatedHandlerInputs = liveProj2BeforeRevert.handlers.map {
        ProjectEditorHandlerInput(
            existingPersonID: $0.personId,
            newPersonName: nil,
            role: $0.role,
            note: $0.note,
            representedPartyPersonId: $0.representedPartyPersonId
        )
    }
    _ = mergeStore.saveProjectFromEditor(
        existingProjectID: mergeProj2.id,
        input: ProjectEditorInput(
            name: "合并测试案二_最新名称",
            color: liveProj2BeforeRevert.color,
            customColorHex: liveProj2BeforeRevert.customColorHex,
            caseNumber: liveProj2BeforeRevert.caseNumber,
            court: liveProj2BeforeRevert.court,
            parties: updatedPartyInputs,
            blueprintID: nil,
            folderPath: liveProj2BeforeRevert.folderPath,
            folderBookmarkData: liveProj2BeforeRevert.folderBookmarkData,
            isArchived: liveProj2BeforeRevert.isArchived,
            handlerInputs: updatedHandlerInputs
        )
    )

    let mergeSurgicalRevertRes = mergeStore.revertAuditEntry(surgicalMergeEntryID)
    let revertedTargetPerson = mergeStore.person(id: targetPerson.id)
    let revertedProj2 = mergeStore.project(with: mergeProj2.id)
    let revertedProj1 = mergeStore.project(with: mergeProj1.id)
    let mergeSurgicalRevertOK = (try? mergeSurgicalRevertRes.get()) != nil
        && mergeStore.person(id: sourcePerson.id) != nil
        && revertedTargetPerson?.aliases == ["华盛集团", "后期新别名"]
        && revertedProj2?.name == "合并测试案二_最新名称"
        && (revertedProj2?.parties.contains(where: { $0.personId == sourcePerson.id }) ?? false)
        && (revertedProj2?.parties.contains(where: { $0.personId == partyCPerson.id }) ?? false)
        && !(revertedProj2?.parties.contains(where: { $0.personId == targetPerson.id }) ?? true)
        && revertedProj2?.handlers.first(where: { $0.personId == lawyerPerson.id })?.representedPartyPersonId == sourcePerson.id
        && revertedProj1?.parties.count == 2
        && mergeStore.data.personRelations.count == 3
    check("45.4 .mergePerson 外科手术式选择性还原：恢复源人员与关系、保留后续 Party C/新案名/新别名", mergeSurgicalRevertOK)

    // 46. Wave D：CaseDossierInspector 状态流、案件置顶、SavedCaseGroup 完整生命周期
    let waveDDir = tmp.appendingPathComponent("s46-wave-d", isDirectory: true)
    try! FileManager.default.createDirectory(at: waveDDir, withIntermediateDirectories: true)
    let waveDStore = AppStore(
        store: JSONFileStore(fileURL: waveDDir.appendingPathComponent("data.json")),
        useSeedOnly: true
    )

    let dProjA = AppData.huashengProjectID
    let dProjB = AppData.dingtaiProjectID
    let dProjC = AppData.xingheProjectID
    let dNodeA = AppData.SeedIDs.huashengJudgment

    waveDStore.selectedNodeID = dNodeA
    waveDStore.openCaseDossier(dProjA)
    let dossierOpenOK = waveDStore.isInspectorOpen
        && waveDStore.dossierProjectID == dProjA
        && waveDStore.selectedNodeID == nil
    waveDStore.focusSingleCase(dProjB)
    let dossierLiveSwitchOK = waveDStore.dossierProjectID == dProjB
    waveDStore.selectedNodeID = dNodeA
    let dossierToNodeOK = waveDStore.selectedNodeID == dNodeA
        && waveDStore.dossierProjectID == nil
        && waveDStore.isInspectorOpen
    waveDStore.openCaseDossier(dProjA)
    waveDStore.clearCaseFocus()
    let dossierClearFocusOK = waveDStore.dossierProjectID == nil && !waveDStore.isInspectorOpen
    waveDStore.openCaseDossier(dProjA)
    waveDStore.closeInspector()
    let dossierCloseOK = waveDStore.dossierProjectID == nil
        && waveDStore.selectedNodeID == nil
        && !waveDStore.isInspectorOpen
    waveDStore.openCaseDossier(dProjB)
    waveDStore.deleteProject(dProjB)
    let dossierDeletePruneOK = waveDStore.dossierProjectID == nil
    waveDStore.undo()
    check("46.1 CaseDossier 状态流：与 selectedNodeID 互斥、focusSingleCase/clearCaseFocus 同步、closeInspector 与删除清理",
          dossierOpenOK && dossierLiveSwitchOK && dossierToNodeOK && dossierClearFocusOK && dossierCloseOK && dossierDeletePruneOK)

    waveDStore.togglePinProject(dProjA)
    let pinAddedOK = waveDStore.isProjectPinned(dProjA)
        && waveDStore.pinnedProjectIDs == [dProjA]
    waveDStore.togglePinProject(dProjB)
    waveDStore.togglePinProject(dProjA)
    let pinToggledOK = !waveDStore.isProjectPinned(dProjA)
        && waveDStore.isProjectPinned(dProjB)
        && waveDStore.pinnedProjectIDs == [dProjB]
    waveDStore.deleteProject(dProjB)
    let pinPrunedOnDeleteOK = waveDStore.pinnedProjectIDs.isEmpty
    waveDStore.undo()
    waveDStore.togglePinProject(dProjA)
    waveDStore.resetToEmptyWorkspace()
    let pinPrunedOnResetOK = waveDStore.pinnedProjectIDs.isEmpty && waveDStore.dossierProjectID == nil
    waveDStore.undo()
    check("46.2 案件置顶 togglePinProject 与删除/清空剪枝",
          pinAddedOK && pinToggledOK && pinPrunedOnDeleteOK && pinPrunedOnResetOK)

    waveDStore.caseFilter.selectedProjectIDs = Set([dProjA, dProjB])
    let createdGroup = waveDStore.saveCaseSelectionGroup(name: "WaveD专班")
    let groupSavedAndAppliedOK = createdGroup != nil
        && waveDStore.focusedCaseGroupID == createdGroup?.id
        && waveDStore.transientFeedback?.canUndo == true
    if let gid = createdGroup?.id {
        let renamed = waveDStore.renameCaseGroup(gid, newName: "WaveD核心专班")
        waveDStore.addProjectToCaseGroup(dProjC, groupID: gid)
        let addedMemberOK = waveDStore.data.savedCaseGroups.first(where: { $0.id == gid })?.projectIDs.contains(dProjC) == true
            && waveDStore.transientFeedback?.canUndo == true
        waveDStore.removeProjectFromCaseGroup(dProjB, groupID: gid)
        let removedMemberOK = waveDStore.data.savedCaseGroups.first(where: { $0.id == gid })?.projectIDs == [dProjA, dProjC]
            && waveDStore.transientFeedback?.canUndo == true
        waveDStore.updateCaseGroupMembers(gid, projectIDs: [dProjB, dProjC])
        let updatedMembersOK = waveDStore.data.savedCaseGroups.first(where: { $0.id == gid })?.projectIDs == [dProjB, dProjC]
            && waveDStore.data.savedCaseGroups.first(where: { $0.id == gid })?.name == "WaveD核心专班"
        waveDStore.undo()
        let undoMembersOK = waveDStore.data.savedCaseGroups.first(where: { $0.id == gid })?.projectIDs == [dProjA, dProjC]
        check("46.3 SavedCaseGroup 完整生命周期：创建即进入、重命名、增删改成员与单步撤销",
              groupSavedAndAppliedOK && renamed && addedMemberOK && removedMemberOK && updatedMembersOK && undoMembersOK)
    } else {
        check("46.3 SavedCaseGroup 完整生命周期：创建即进入、重命名、增删改成员与单步撤销", false)
    }

    // 47. Wave E2: RelationGraph 历史栈 / 画布命令 / 批量已读联动提醒
    let e2Dir = tmp.appendingPathComponent("s47-wave-e2", isDirectory: true)
    try! FileManager.default.createDirectory(at: e2Dir, withIntermediateDirectories: true)
    let e2Store = AppStore(
        store: JSONFileStore(fileURL: e2Dir.appendingPathComponent("data.json")),
        useSeedOnly: true,
        nowProvider: { anchorNow }
    )
    let seedProj1 = e2Store.data.projects[0].id
    let seedProj2 = e2Store.data.projects[1].id
    let seedNode1 = e2Store.data.nodes[0].id
    let seedNode2 = e2Store.data.nodes[1].id

    e2Store.focusInRelationGraph(.project(seedProj1))
    e2Store.focusInRelationGraph(.project(seedProj1)) // same focus should not duplicate
    e2Store.focusInRelationGraph(.node(seedNode1))
    e2Store.focusInRelationGraph(.node(seedNode2))
    let histPushOK = e2Store.relationBackStack == [.project(seedProj1), .node(seedNode1)]
        && e2Store.relationForwardStack.isEmpty
        && e2Store.canNavigateRelationBack
        && !e2Store.canNavigateRelationForward
    e2Store.navigateRelationBack()
    let histBackOK = e2Store.relationFocus == .node(seedNode1)
        && e2Store.relationBackStack == [.project(seedProj1)]
        && e2Store.relationForwardStack == [.node(seedNode2)]
        && e2Store.canNavigateRelationForward
    e2Store.navigateRelationForward()
    let histForwardOK = e2Store.relationFocus == .node(seedNode2)
        && e2Store.relationBackStack == [.project(seedProj1), .node(seedNode1)]
        && e2Store.relationForwardStack.isEmpty
    e2Store.navigateRelationBack()
    e2Store.focusInRelationGraph(.project(seedProj2))
    let histClearForwardOK = e2Store.relationForwardStack.isEmpty
        && e2Store.relationFocus == .project(seedProj2)
    // Verify 24-entry cap
    for idx in 0..<30 {
        let p = e2Store.data.projects[idx % e2Store.data.projects.count].id
        let n = e2Store.data.nodes[idx % e2Store.data.nodes.count].id
        e2Store.focusInRelationGraph(idx % 2 == 0 ? .project(p) : .node(n))
    }
    let histCapOK = e2Store.relationBackStack.count <= 24
    check("47.1 RelationGraph 历史栈：入栈/去重/24上限/后退前进/新焦点清空Forward",
          histPushOK && histBackOK && histForwardOK && histClearForwardOK && histCapOK)

    // 47.2 Pruning & merge rewrite
    let pruneStore = AppStore(
        store: JSONFileStore(fileURL: e2Dir.appendingPathComponent("prune.json")),
        useSeedOnly: true,
        nowProvider: { anchorNow }
    )
    let pTemp = pruneStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "待删案件",
            color: .blue,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false
        )
    )!
    let nTempA = pruneStore.addNode(title: "待删节点A", projectID: pTemp.id)!
    let nTempB = pruneStore.addNode(title: "待删节点B", projectID: pTemp.id)!
    let personSrc = pruneStore.addPerson(name: "源人员E2")
    let personDst = pruneStore.addPerson(name: "目标人员E2")
    let survivorProj = pruneStore.data.projects[0].id

    pruneStore.focusInRelationGraph(.node(nTempA.id))
    pruneStore.focusInRelationGraph(.node(nTempB.id))
    pruneStore.focusInRelationGraph(.person(personSrc.id))
    pruneStore.focusInRelationGraph(.project(pTemp.id))
    pruneStore.focusInRelationGraph(.project(survivorProj))
    pruneStore.navigateRelationBack() // focus = .project(pTemp.id), forward = [.project(survivorProj)]
    pruneStore.navigateRelationBack() // focus = .person(personSrc.id), forward = [.project(survivorProj), .project(pTemp.id)]
    _ = pruneStore.mergePerson(sourceID: personSrc.id, into: personDst.id)
    let mergeRewriteOK = pruneStore.relationFocus == .person(personDst.id)
    pruneStore.navigateRelationBack() // focus = .node(nTempB.id), forward has .person(personDst.id)
    let mergeForwardRewriteOK = pruneStore.relationForwardStack.contains(.person(personDst.id))
        && !pruneStore.relationForwardStack.contains(.person(personSrc.id))
    pruneStore.deleteNode(nTempA.id)
    let deleteNodePrunedOK = !pruneStore.relationBackStack.contains(.node(nTempA.id))
    pruneStore.batchDeleteNodes(Set([nTempB.id]))
    let batchDeletePrunedOK = pruneStore.relationFocus == nil
        && !pruneStore.relationBackStack.contains(.node(nTempB.id))
    pruneStore.deleteProject(pTemp.id)
    let deleteProjPrunedOK = !pruneStore.relationForwardStack.contains(.project(pTemp.id))
    pruneStore.deletePerson(id: personDst.id)
    let deletePersonPrunedOK = !pruneStore.relationForwardStack.contains(.person(personDst.id))
    pruneStore.resetToEmptyWorkspace()
    let resetClearedOK = pruneStore.relationBackStack.isEmpty && pruneStore.relationForwardStack.isEmpty
    check("47.2 RelationGraph 历史栈剪枝与 mergePerson 重写",
          mergeRewriteOK && mergeForwardRewriteOK && deleteNodePrunedOK && batchDeletePrunedOK
          && deleteProjPrunedOK && deletePersonPrunedOK && resetClearedOK)

    // 47.3 CanvasViewportCommand token & dispatch
    let beforeToken = e2Store.canvasCommandToken
    e2Store.triggerCanvasCommand(.fitToWindow)
    let cmdOK = e2Store.canvasCommandToken == beforeToken + 1
        && e2Store.lastCanvasCommand == .fitToWindow
    e2Store.triggerCanvasCommand(.centerFocus)
    let cmd2OK = e2Store.canvasCommandToken == beforeToken + 2
        && e2Store.lastCanvasCommand == .centerFocus
    check("47.3 CanvasViewportCommand 令牌递增与最近命令记录", cmdOK && cmd2OK)

    // 47.4 resolveAllAlerts batch resolve + undo
    let alertStore = AppStore(
        store: JSONFileStore(fileURL: e2Dir.appendingPathComponent("alerts.json")),
        useSeedOnly: true,
        nowProvider: { anchorNow }
    )
    let aProj = alertStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "联动测试案",
            color: .purple,
            customColorHex: nil,
            caseNumber: nil,
            court: nil,
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false
        )
    )!
    alertStore.selectedNodeID = nil
    let src1 = alertStore.addNode(title: "源1", projectID: aProj.id)!
    alertStore.selectedNodeID = nil
    let dst1 = alertStore.addNode(title: "目1", projectID: aProj.id)!
    alertStore.selectedNodeID = nil
    let src2 = alertStore.addNode(title: "源2", projectID: aProj.id)!
    alertStore.selectedNodeID = nil
    let dst2 = alertStore.addNode(title: "目2", projectID: aProj.id)!
    _ = alertStore.addLink(sourceID: src1.id, targetID: dst1.id, kind: .dependency, notifyOnSourceDone: true)
    _ = alertStore.addLink(sourceID: src2.id, targetID: dst2.id, kind: .dependency, notifyOnSourceDone: true)
    alertStore.setStatus(src1.id, .done)
    alertStore.setStatus(src2.id, .done)
    let unresolvedBefore = alertStore.unresolvedAlerts
    let countBefore = unresolvedBefore.count
    let subsetIDs = Set(unresolvedBefore.prefix(2).map(\.id))
    alertStore.resolveAllAlerts(ids: subsetIDs)
    let afterSubset = alertStore.unresolvedAlerts.count
    alertStore.undo()
    let afterUndo = alertStore.unresolvedAlerts.count
    alertStore.resolveAllAlerts()
    let afterAll = alertStore.unresolvedAlerts.count
    check("47.4 resolveAllAlerts 批量已读（子集/全量）与单步撤销",
          countBefore >= 2 && afterSubset == countBefore - 2 && afterUndo == countBefore && afterAll == 0)

    // 47.5 Carbon Part 2 regressions: A → B → A revisit cycle + same-ID selection clears pendingNewNodeDraft
    let revisitStore = AppStore(
        store: JSONFileStore(fileURL: e2Dir.appendingPathComponent("revisit.json")),
        useSeedOnly: true,
        nowProvider: { anchorNow }
    )
    let revA: RelationFocus = .project(revisitStore.data.projects[0].id)
    let revB: RelationFocus = .project(revisitStore.data.projects[1].id)
    revisitStore.focusInRelationGraph(revA)
    revisitStore.focusInRelationGraph(revB)
    revisitStore.focusInRelationGraph(revA)
    let revPushedOK = revisitStore.relationFocus == revA
        && revisitStore.relationBackStack == [revA, revB]
        && revisitStore.relationForwardStack.isEmpty
    revisitStore.navigateRelationBack()
    let revBack1OK = revisitStore.relationFocus == revB
        && revisitStore.relationBackStack == [revA]
        && revisitStore.relationForwardStack == [revA]
    revisitStore.navigateRelationBack()
    let revBack2OK = revisitStore.relationFocus == revA
        && revisitStore.relationBackStack.isEmpty
        && revisitStore.relationForwardStack == [revA, revB]
    revisitStore.navigateRelationForward()
    let revFwd1OK = revisitStore.relationFocus == revB
        && revisitStore.relationBackStack == [revA]
        && revisitStore.relationForwardStack == [revA]
    revisitStore.navigateRelationForward()
    let revFwd2OK = revisitStore.relationFocus == revA
        && revisitStore.relationBackStack == [revA, revB]
        && revisitStore.relationForwardStack.isEmpty

    let sameNodeID = revisitStore.data.nodes[0].id
    revisitStore.selectedNodeID = sameNodeID
    let openedDraftOK = revisitStore.requestNewNode(projectID: revisitStore.data.nodes[0].projectID)
        && revisitStore.pendingNewNodeDraft != nil
    revisitStore.selectedNodeID = sameNodeID
    let clearedDraftOnSameIDOK = revisitStore.pendingNewNodeDraft == nil
        && revisitStore.selectedNodeID == sameNodeID
    check("47.5 Carbon Part 2 回归：RelationGraph A→B→A 重访历史保留 & 同节点再选清空新建草稿",
          revPushedOK && revBack1OK && revBack2OK && revFwd1OK && revFwd2OK
          && openedDraftOK && clearedDraftOnSameIDOK)
}

// MARK: - Section 48: AI Ingestion Domain Models, Statutory Deadline Calc, Vouchers & Dual-Attribution Audit Chain

@MainActor
private func runSection48AIModelsAndDualAuditChecks(tmp: URL, calendar: Calendar, anchorNow: Date) {
    let s48Dir = tmp.appendingPathComponent("section48-ai-models", isDirectory: true)
    try? FileManager.default.createDirectory(at: s48Dir, withIntermediateDirectories: true)

    // 48.1 AIEndpointDetector + AIProviderEndpointConfig.normalizeBaseURL
    let openAIRes = AIEndpointDetector.detect(from: "  https://api.openai.com/v1/chat/completions/  ")
    let openAIOK = openAIRes.protocolKind == .openAICompatible
        && openAIRes.normalizedBaseURL == "https://api.openai.com/v1"
        && openAIRes.vendorLabel == "OpenAI"
        && openAIRes.suggestedPrivacyMode == .cloudRedactedPII
        && openAIRes.confidence == .high

    let anthropicURLRes = AIEndpointDetector.detect(from: "https://api.anthropic.com/v1/messages/")
    let anthropicKeyRes = AIEndpointDetector.detect(
        from: "https://proxy.firm.example/claude/",
        apiKeyHint: "sk-ant-api03-secret-demo"
    )
    let anthropicMsgStrip = AIProviderEndpointConfig.normalizeBaseURL("https://api.anthropic.com/messages/")
    let anthropicOK = anthropicURLRes.protocolKind == .anthropicMessages
        && anthropicURLRes.normalizedBaseURL == "https://api.anthropic.com"
        && anthropicURLRes.vendorLabel == "Anthropic Claude"
        && anthropicURLRes.suggestedPrivacyMode == .cloudRedactedPII
        && anthropicKeyRes.protocolKind == .anthropicMessages
        && anthropicKeyRes.normalizedBaseURL == "https://proxy.firm.example/claude"
        && anthropicKeyRes.suggestedPrivacyMode == .cloudRedactedPII
        && anthropicMsgStrip == "https://api.anthropic.com"

    let ollamaTagsRes = AIEndpointDetector.detect(from: "http://127.0.0.1:11434/api/tags")
    let ollamaChatRes = AIEndpointDetector.detect(from: "http://localhost:11434/api/chat/")
    let ollamaOK = ollamaTagsRes.protocolKind == .ollamaNative
        && ollamaTagsRes.normalizedBaseURL == "http://127.0.0.1:11434"
        && ollamaTagsRes.vendorLabel == "Ollama 本地模型"
        && ollamaTagsRes.suggestedPrivacyMode == .localOffline
        && AIProviderProtocol.ollamaNative.supportsZeroDataLeaveByDefault
        && ollamaChatRes.protocolKind == .ollamaNative
        && ollamaChatRes.normalizedBaseURL == "http://localhost:11434"

    let lmStudioRes = AIEndpointDetector.detect(from: "127.0.0.1:1234/v1/chat/completions")
    let lmStudioOK = lmStudioRes.protocolKind == .openAICompatible
        && lmStudioRes.normalizedBaseURL == "http://127.0.0.1:1234/v1"
        && lmStudioRes.vendorLabel == "本地 OpenAI 兼容服务"
        && lmStudioRes.suggestedPrivacyMode == .localOffline
        && lmStudioRes.probeOrder == [.ollamaNative, .openAICompatible, .anthropicMessages]
        && AIProviderEndpointConfig.isLoopbackHost(lmStudioRes.normalizedBaseURL)
        && AIProviderEndpointConfig.isLoopbackHost("http://[::1]:8080/v1")

    let deepSeekRes = AIEndpointDetector.detect(from: "https://api.deepseek.com/chat/completions")
    let dashScopeRes = AIEndpointDetector.detect(from: "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions")
    let customRes = AIEndpointDetector.detect(from: "https://ai-gateway.internal.example/v1/")
    let cloudAndCustomOK = deepSeekRes.protocolKind == .openAICompatible
        && deepSeekRes.normalizedBaseURL == "https://api.deepseek.com"
        && deepSeekRes.vendorLabel == "DeepSeek"
        && deepSeekRes.suggestedPrivacyMode == .cloudRedactedPII
        && dashScopeRes.normalizedBaseURL == "https://dashscope.aliyuncs.com/compatible-mode/v1"
        && dashScopeRes.vendorLabel.contains("DashScope")
        && customRes.protocolKind == .openAICompatible
        && customRes.normalizedBaseURL == "https://ai-gateway.internal.example/v1"
        && customRes.vendorLabel == "自定义 AI 端点"
        && customRes.suggestedPrivacyMode == .cloudRedactedPII
        && customRes.probeOrder == [.openAICompatible, .anthropicMessages, .ollamaNative]
        && customRes.confidence == .medium
        && !AIProviderEndpointConfig.isLoopbackHost(customRes.normalizedBaseURL)

    check("48.1 AIEndpointDetector 协议识别与 normalizeBaseURL（OpenAI/Anthropic/Ollama/LM Studio/DeepSeek/自定义）",
          openAIOK && anthropicOK && ollamaOK && lmStudioOK && cloudAndCustomOK)

    // 48.2 AIRoleProfile 预设、隐私边界、置信度排序与 ContentFingerprint SHA-256
    let presets = AIRoleProfile.builtInPresets
    let presetIDsUnique = Set(presets.map(\.id)).count == 4
    let recommendedOK = AIRoleProfile.recommendedRole(for: .courtSummons) == .deadlineGuard
        && AIRoleProfile.recommendedRole(for: .invoiceOrReceipt) == .voucherFinance
        && AIRoleProfile.recommendedRole(for: .chatScreenshot) == .chatTriage
        && AIRoleProfile.recommendedRole(for: .pleadingOrEvidence) == .caseIntake
    let privacyOK = AIPrivacyMode.localOffline.allowsImageUpload
        && !AIPrivacyMode.localOffline.requiresPIIRedaction
        && !AIPrivacyMode.cloudRedactedPII.allowsImageUpload
        && AIPrivacyMode.cloudRedactedPII.requiresPIIRedaction
        && !AIPrivacyMode.cloudRawTextOnly.allowsImageUpload
        && !AIPrivacyMode.cloudRawTextOnly.requiresPIIRedaction
        && AIPrivacyMode.cloudFullMultimodal.allowsImageUpload
        && !AIPrivacyMode.cloudFullMultimodal.requiresPIIRedaction
    let confidenceOK = AIConfidenceLevel.low < AIConfidenceLevel.medium
        && AIConfidenceLevel.medium < AIConfidenceLevel.high
    let sha256VectorOK = ContentFingerprint.sha256Hex(Data("abc".utf8))
        == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    let delegatedFromRole = presets[0].makeDelegatedActorSnapshot(
        providerKind: AIProviderProtocol.ollamaNative.rawValue,
        modelIdentifier: "qwen2.5vl:7b",
        sourceCount: 3
    )
    let delegatedSnapOK = delegatedFromRole.profileID == AIRoleBuiltInKind.caseIntake.fixedProfileID
        && delegatedFromRole.displayName == "案卷录入助手"
        && delegatedFromRole.sourceCount == 3
        && !delegatedFromRole.initials.isEmpty
        && delegatedFromRole.displayBadgeText.contains("qwen2.5vl:7b")
    check("48.2 AIRoleProfile 四角色预设、推荐路由、隐私模式边界与 SHA-256 指纹",
          presets.count == 4 && presetIDsUnique && recommendedOK && privacyOK && confidenceOK && sha256VectorOK && delegatedSnapOK)

    // 48.3 StatutoryDeadlineCalculator: 15-day appeal, Sunday & Saturday rollover, missing anchor guard, 4-tier rules
    var greg = Calendar(identifier: .gregorian)
    greg.timeZone = TimeZone(secondsFromGMT: 8 * 3600) ?? .current

    // 2026-12-01 (Tue) + 15 days = 2026-12-16 (Wed), no rollover
    let servedWeekday = makeDate(2026, 12, 1, calendar: greg)
    let appealNormal = StatutoryDeadlineCalculator.compute(
        spec: StatutoryTriggerSpec(
            triggerEvent: "一审判决送达",
            anchorDate: servedWeekday,
            periodDays: 15,
            statutoryBasis: "民诉法第171条、第85条"
        ),
        calendar: greg
    )
    let expectedDec16 = greg.startOfDay(for: makeDate(2026, 12, 16, calendar: greg))
    let appealNormalOK = appealNormal.deadline == expectedDec16
        && !appealNormal.rolledFromWeekend
        && !appealNormal.missingAnchorWarning

    // 2026-12-05 (Sat) + 15 days = 2026-12-20 (Sun) -> rolls to 2026-12-21 (Mon)
    let servedSunRoll = makeDate(2026, 12, 5, calendar: greg)
    let appealSunRoll = StatutoryDeadlineCalculator.compute(
        spec: StatutoryTriggerSpec(triggerEvent: "一审判决送达", anchorDate: servedSunRoll, periodDays: 15),
        calendar: greg
    )
    let expectedDec21 = greg.startOfDay(for: makeDate(2026, 12, 21, calendar: greg))
    let sunRollOK = appealSunRoll.deadline == expectedDec21
        && appealSunRoll.rolledFromWeekend
        && !appealSunRoll.missingAnchorWarning

    // 2026-12-04 (Fri) + 15 days = 2026-12-19 (Sat) -> rolls to 2026-12-21 (Mon)
    let servedSatRoll = makeDate(2026, 12, 4, calendar: greg)
    let appealSatRoll = StatutoryDeadlineCalculator.compute(
        spec: StatutoryTriggerSpec(triggerEvent: "一审判决送达", anchorDate: servedSatRoll, periodDays: 15),
        calendar: greg
    )
    let satRollOK = appealSatRoll.deadline == expectedDec21
        && appealSatRoll.rolledFromWeekend
        && !appealSatRoll.missingAnchorWarning

    // anchorDate == nil -> never fabricates dates!
    let missingAnchor = StatutoryDeadlineCalculator.compute(
        spec: StatutoryTriggerSpec(triggerEvent: "判决送达", anchorDate: nil, periodDays: 15),
        calendar: greg
    )
    let invalidPeriod = StatutoryDeadlineCalculator.compute(
        spec: StatutoryTriggerSpec(triggerEvent: "判决送达", anchorDate: servedWeekday, periodDays: 0),
        calendar: greg
    )
    let guardOK = missingAnchor.deadline == nil
        && missingAnchor.missingAnchorWarning
        && !missingAnchor.rolledFromWeekend
        && invalidPeriod.deadline == nil
        && invalidPeriod.missingAnchorWarning

    let safetyRules = StatutoryDeadlineCalculator.safetyReminderRules(for: "上诉届满")
    let rulesOK = safetyRules.count == 4
        && safetyRules.map(\.daysBefore) == [7, 3, 1, 0]
        && safetyRules.map(\.urgency) == [.standard, .standard, .alarm, .alarm]

    check("48.3 StatutoryDeadlineCalculator 15日上诉期、周六/周日顺延周一、缺基准日拒算与4级提醒规则",
          appealNormalOK && sunRollOK && satRollOK && guardOK && rulesOK)

    // 48.4 AIExtractionProposal 5类消歧守卫与 Codable 往返
    let optA = AIFieldConflictOption(label: "按银行回单 ¥50,000", resolvedAmount: 50_000, followUpTodoAmount: 10_000, sourceDescription: "回单")
    let optB = AIFieldConflictOption(label: "按发票 ¥60,000", resolvedAmount: 60_000, sourceDescription: "发票")
    let unresolvedConflict = AIFieldConflict(
        fieldTitle: "收款金额冲突",
        reason: "回单与发票相差 ¥10,000",
        options: [optA, optB],
        selectedOptionID: UUID() // not matching optA or optB
    )
    let missingAnchorNode = AIProposedNodeItem(
        title: "上诉期限",
        deadlineKind: .statutory,
        statutorySpec: StatutoryTriggerSpec(triggerEvent: "判决送达", anchorDate: nil, periodDays: 15)
    )
    var blockedProposal = AIExtractionProposal(
        sourceDisplayTitle: "一审判决书.pdf",
        documentKind: .courtRulingOrJudgment,
        assignedRoleID: AIRoleBuiltInKind.deadlineGuard.fixedProfileID,
        intentOptions: [
            AIIntentOption(id: .createOrUpdateCaseAndNodes, title: "写入案件与法定期限", subtitle: "新增上诉死线", isRecommended: true, confidence: .high),
            AIIntentOption(id: .attachArchiveOnly, title: "仅归档", subtitle: "不建节点", isRecommended: false, confidence: .low),
        ],
        selectedIntent: .createOrUpdateCaseAndNodes,
        targetChoice: .needsUserSelection,
        proposedNodes: [missingAnchorNode],
        fieldConflicts: [unresolvedConflict],
        confidence: .medium
    )
    let blockedStateOK = blockedProposal.hasMissingStatutoryAnchor
        && blockedProposal.hasUnresolvedDisambiguation
        && !blockedProposal.isReadyToCommit
        && blockedProposal.priorityRank == 0

    // Resolve anchor + target + conflict -> becomes ready to commit
    let anchorCand = AIDateAnchorCandidate(label: "送达回证签收日", date: servedSunRoll, sourceDocumentName: "送达回证.jpg", isRecommended: true)
    blockedProposal.proposedNodes[0].dateAnchorCandidates = [anchorCand]
    blockedProposal.proposedNodes[0].selectedDateAnchorID = anchorCand.id
    blockedProposal.targetChoice = .existingCase(AppData.huashengProjectID)
    blockedProposal.fieldConflicts[0].selectedOptionID = optA.id
    let resolvedDates = blockedProposal.proposedNodes[0].resolvedDates(calendar: greg)
    let resolvedStateOK = !blockedProposal.hasMissingStatutoryAnchor
        && !blockedProposal.hasUnresolvedDisambiguation
        && blockedProposal.isReadyToCommit
        && blockedProposal.priorityRank == 2
        && resolvedDates?.end == expectedDec21

    let proposalEncoder = JSONEncoder()
    proposalEncoder.dateEncodingStrategy = .iso8601
    let proposalDecoder = JSONDecoder()
    proposalDecoder.dateDecodingStrategy = .iso8601
    let proposalRoundTripOK: Bool = {
        guard let encoded = try? proposalEncoder.encode(blockedProposal),
              let decoded = try? proposalDecoder.decode(AIExtractionProposal.self, from: encoded) else {
            return false
        }
        return decoded == blockedProposal
    }()
    check("48.4 AIExtractionProposal 五类消歧守卫、跨文档基准日解析与 Codable 往返",
          blockedStateOK && resolvedStateOK && proposalRoundTripOK)

    // 48.5 Project.vouchers & AppData.ingestedDocuments JSON 往返 + 兼容旧版 v4 JSON
    let v1 = FinancialVoucher(
        kind: .bankSlip,
        voucherNumber: "BK-2026-001",
        issueDate: anchorNow,
        amount: 50_000,
        direction: .receivable,
        counterpartyName: "华盛建工集团",
        countsTowardFulfilled: true,
        note: "首期回款",
        sourceSHA256: ContentFingerprint.sha256Hex(Data("bank-slip-1".utf8)),
        createdAt: anchorNow
    )
    let v2 = FinancialVoucher(
        kind: .courtFee,
        voucherNumber: "CF-2026-002",
        issueDate: anchorNow,
        amount: 2_500,
        taxAmount: 0,
        direction: .payable,
        counterpartyName: "朝阳区法院",
        countsTowardFulfilled: false,
        note: "诉讼费暂不计入履行额",
        createdAt: anchorNow
    )
    let projWithVouchers = Project(
        name: "票据测试案",
        color: .teal,
        caseNumber: "(2026)京0105民初8888号",
        vouchers: [v1, v2]
    )
    let ingestedRec = IngestedDocumentRecord(
        sourceSHA256: v1.sourceSHA256!,
        originalFileName: "回单.pdf",
        ingestedAt: anchorNow,
        auditEntryID: UUID(),
        aiRoleName: "票据财务助理",
        relatedProjectIDs: [projWithVouchers.id]
    )
    let sampleData = AppData(
        schemaVersion: AppData.currentSchemaVersion,
        projects: [projWithVouchers],
        nodes: [],
        ingestedDocuments: [ingestedRec]
    )
    let isoEncoder = JSONEncoder()
    isoEncoder.dateEncodingStrategy = .iso8601
    let roundTripV4OK: Bool = {
        guard AppData.currentSchemaVersion == 4,
              let bytes = try? isoEncoder.encode(sampleData),
              let decoded = try? AppData.decode(from: bytes),
              decoded.schemaVersion == 4,
              decoded.projects.count == 1,
              decoded.projects[0].vouchers.count == 2,
              abs(decoded.projects[0].fulfilledVoucherSum - 50_000.0) < 0.001,
              decoded.ingestedDocuments.count == 1,
              decoded.ingestedDocuments[0].sourceSHA256 == v1.sourceSHA256 else {
            return false
        }
        return true
    }()

    // Strip "vouchers" and "ingestedDocuments" from encoded v4 JSON to simulate pre-AI v4 data.json
    let legacyV4CompatOK: Bool = {
        guard let bytes = try? isoEncoder.encode(sampleData),
              var rootObj = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any],
              var projArr = rootObj["projects"] as? [[String: Any]] else {
            return false
        }
        rootObj.removeValue(forKey: "ingestedDocuments")
        for idx in projArr.indices {
            projArr[idx].removeValue(forKey: "vouchers")
        }
        rootObj["projects"] = projArr
        guard let strippedBytes = try? JSONSerialization.data(withJSONObject: rootObj),
              let decoded = try? AppData.decode(from: strippedBytes) else {
            return false
        }
        return decoded.schemaVersion == 4
            && decoded.projects.count == 1
            && decoded.projects[0].vouchers.isEmpty
            && decoded.projects[0].fulfilledVoucherSum == 0
            && decoded.ingestedDocuments.isEmpty
    }()

    // Verify sanitization clamps negative voucher amounts and dedupes ingestedDocuments
    var dirtyData = sampleData
    dirtyData.projects[0].vouchers.append(FinancialVoucher(kind: .invoice, amount: -999, countsTowardFulfilled: true))
    dirtyData.ingestedDocuments.append(ingestedRec)
    let cleanData = dirtyData.sanitized()
    let sanitizeVouchersOK = cleanData.projects[0].vouchers.count == 3
        && cleanData.projects[0].vouchers[2].amount == 0
        && abs(cleanData.projects[0].fulfilledVoucherSum - 50_000.0) < 0.001
        && cleanData.ingestedDocuments.count == 1

    check("48.5 Project.vouchers / fulfilledVoucherSum / AppData.ingestedDocuments v4 往返、旧版 JSON 兼容与清洗",
          roundTripV4OK && legacyV4CompatOK && sanitizeVouchersOK)

    // 48.6 Legacy 11-segment hash invariance + tolerant ChainedAuditRecord.source decoding
    let legacyActor = AuditActorSnapshot(
        actorID: UUID(uuidString: "11111111-1111-4111-8111-111111111111")!,
        displayName: "张主办律师",
        roleTitle: "主办律师",
        avatarColorHex: "#3B6EA5",
        isSystem: false
    )
    let legacyEntryID = UUID(uuidString: "22222222-2222-4222-8222-222222222222")!
    let legacyCommitment = String(repeating: "a", count: 64)
    let legacyHashOK: Bool = {
        guard let computed = try? AuditHashChain.computeRecordHash(
            formatVersion: 1,
            sequence: 1,
            kind: .entry,
            entryID: legacyEntryID,
            recordedAtEpochMillis: 1_765_000_000_000,
            actor: legacyActor,
            delegatedActor: nil,
            source: .createProject,
            revertedTargetEntryID: nil,
            payloadCommitment: legacyCommitment,
            previousHash: AuditHashChain.genesisPreviousHash
        ),
        let actorBytes = try? AuditHashChain.makeCanonicalEncoder().encode(legacyActor) else {
            return false
        }
        let actorJSON = String(decoding: actorBytes, as: UTF8.self)
        let exact11Segments = "netlas.audit.record.v1|1|1|entry|\(legacyEntryID.uuidString)|1765000000000|\(actorJSON)|createProject||\(legacyCommitment)|GENESIS"
        let expected = AuditHashChain.sha256Hex(Data(exact11Segments.utf8))
        return computed == expected
    }()

    let tolerantSourceOK: Bool = {
        let unknownSourceJSON = """
        {"formatVersion":1,"sequence":1,"kind":"entry","entryID":"\(legacyEntryID.uuidString)","recordedAtEpochMillis":1765000000000,"actor":{"actorID":"\(legacyActor.actorID.uuidString)","avatarColorHex":"#3B6EA5","displayName":"张主办律师","isSystem":false,"roleTitle":"主办律师"},"source":"futureUnknownAction","isRedacted":false,"payloadCommitment":"\(legacyCommitment)","previousHash":"GENESIS","recordHash":"\(legacyCommitment)"}
        """
        guard let decoded = try? JSONDecoder().decode(ChainedAuditRecord.self, from: Data(unknownSourceJSON.utf8)) else {
            return false
        }
        return decoded.source == nil && decoded.delegatedActor == nil
    }()

    check("48.6 传统 11 段哈希链零漂移 & ChainedAuditRecord.source 未知枚举容错解码",
          legacyHashOK && tolerantSourceOK)

    // 48.7 Dual-attribution AuditLogStore + AppStore.performAIAuditedMutation + disk reload + redact + tamper + revert
    let auditDir = s48Dir.appendingPathComponent("dual-audit", isDirectory: true)
    try? FileManager.default.createDirectory(at: auditDir, withIntermediateDirectories: true)
    let dataURL = auditDir.appendingPathComponent("data.json")
    let auditLogURL = auditDir.appendingPathComponent("activity-log.jsonl")

    let opStore = OperatorProfileStore(
        defaults: nil,
        isDemoOrSeedMode: false,
        defaultNameProvider: { "张主办律师" }
    )
    _ = opStore.updateOperator(
        id: opStore.currentOperatorID,
        displayName: "张主办律师",
        roleTitle: "主办律师",
        avatarColorHex: "#3B6EA5"
    )

    let dualStore = AppStore(
        store: JSONFileStore(fileURL: dataURL),
        useSeedOnly: false,
        operatorStore: opStore,
        nowProvider: { anchorNow }
    )

    // Step 1: Human-only mutation (seq 1, delegatedActor == nil)
    let projectA = dualStore.saveProjectFromEditor(
        existingProjectID: nil,
        input: ProjectEditorInput(
            name: "华盛工程款纠纷",
            color: .blue,
            customColorHex: nil,
            caseNumber: "(2026)京0105民初1001号",
            court: "北京市朝阳区人民法院",
            parties: [],
            blueprintID: nil,
            folderPath: nil,
            folderBookmarkData: nil,
            isArchived: false
        )
    )!

    // Step 2: AI-assisted dual-attribution mutation on Project A (adds voucher + statutory node)
    let voucherRole = AIRoleProfile.builtInPresets.first { $0.builtInKind == .voucherFinance }!
    let aiDelegated = voucherRole.makeDelegatedActorSnapshot(
        providerKind: AIProviderProtocol.ollamaNative.rawValue,
        modelIdentifier: "qwen2.5vl:7b",
        sourceCount: 2
    )
    let ingestedVoucher = FinancialVoucher(
        kind: .bankSlip,
        voucherNumber: "BS-20261206-01",
        issueDate: anchorNow,
        amount: 120_000,
        direction: .receivable,
        counterpartyName: "华盛建工集团",
        countsTowardFulfilled: true,
        note: "AI识别银行回单",
        createdAt: anchorNow
    )
    var aiNodeID: UUID?
    dualStore.performAIAuditedMutation(
        delegatedActor: aiDelegated,
        summaryHint: "AI 识别回单与上诉期限并入库",
        detailNote: "来源：银行回单.pdf、一审判决书.pdf"
    ) {
        _ = dualStore.addVoucher(ingestedVoucher, toProject: projectA.id)
        if var createdNode = dualStore.addNode(title: "一审判决上诉期限", projectID: projectA.id) {
            createdNode.kind = .milestone
            createdNode.start = expectedDec21
            createdNode.end = expectedDec21
            createdNode.deadlineKind = .statutory
            createdNode.reminders = StatutoryDeadlineCalculator.safetyReminderRules(for: createdNode.title)
            dualStore.updateNode(createdNode)
            aiNodeID = createdNode.id
        }
    }

    // Step 3: Second AI-assisted mutation creating a confidential Project B (to test redaction on AI record)
    let intakeRole = AIRoleProfile.builtInPresets.first { $0.builtInKind == .caseIntake }!
    let intakeDelegated = intakeRole.makeDelegatedActorSnapshot(
        providerKind: AIProviderProtocol.anthropicMessages.rawValue,
        modelIdentifier: "claude-sonnet-4-5",
        sourceCount: 1
    )
    var projectBID: UUID?
    dualStore.performAIAuditedMutation(
        delegatedActor: intakeDelegated,
        summaryHint: "AI 建档涉密案卷 B"
    ) {
        let pB = dualStore.saveProjectFromEditor(
            existingProjectID: nil,
            input: ProjectEditorInput(
                name: "涉密商业秘密案 B",
                color: .purple,
                customColorHex: nil,
                caseNumber: "(2026)京0108民初9999号",
                court: "北京市海淀区人民法院",
                parties: [],
                blueprintID: nil,
                folderPath: nil,
                folderBookmarkData: nil,
                isArchived: false
            )
        )
        projectBID = pB?.id
    }

    dualStore.flushPendingSave()
    dualStore.auditStore.flushDiskQueue()

    let aiEntryA = dualStore.auditStore.entries.first { $0.summary == "AI 识别回单与上诉期限并入库" }
    let humanEntry = dualStore.auditStore.entries.first { $0.source == AuditActionSource.createProject }
    let hasVoucherFieldDiff = aiEntryA?.changes.contains { change in
        change.entityType == .project && change.fieldChanges.contains { $0.fieldKey == "vouchers" }
    } == true
    let hasCreatedAINodeDiff = aiEntryA?.changes.contains { change in
        change.entityType == .node && change.changeKind == .created && change.entityID == aiNodeID
    } == true
    let inMemoryDualOK = aiEntryA != nil
        && aiEntryA?.source == AuditActionSource.aiDocumentIngest
        && aiEntryA?.actor.displayName == "张主办律师"
        && aiEntryA?.delegatedActor == aiDelegated
        && humanEntry?.delegatedActor == nil
        && hasVoucherFieldDiff
        && hasCreatedAINodeDiff
        && dualStore.auditStore.verifyIntegrity().isValid

    // Reload from disk and verify mixed legacy + AI-attributed chain
    let reloadedOpStore = OperatorProfileStore(
        defaults: nil,
        isDemoOrSeedMode: false,
        defaultNameProvider: { "张主办律师" }
    )
    let reloadedStore = AppStore(
        store: JSONFileStore(fileURL: dataURL),
        useSeedOnly: false,
        operatorStore: reloadedOpStore,
        nowProvider: { anchorNow }
    )
    let reloadedAIEntry = aiEntryA.flatMap { reloadedStore.auditStore.entry(with: $0.id) }
    let reloadedVerify = reloadedStore.auditStore.verifyIntegrity()
    let reloadedProjA = reloadedStore.data.projects.first { $0.id == projectA.id }
    let diskReloadOK = reloadedVerify.isValid
        && reloadedAIEntry?.delegatedActor == aiDelegated
        && reloadedAIEntry?.actor.displayName == "张主办律师"
        && reloadedAIEntry?.source == AuditActionSource.aiDocumentIngest
        && reloadedProjA?.vouchers.count == 1
        && abs((reloadedProjA?.fulfilledVoucherSum ?? 0) - 120_000) < 0.001

    // Redact confidential AI-ingested Project B -> chain must stay valid after reload
    let redactedCount = projectBID.map {
        reloadedStore.auditStore.redactProjectHistory(
            projectID: $0,
            actor: reloadedStore.operatorStore.currentActorSnapshot,
            now: anchorNow
        )
    } ?? 0
    reloadedStore.auditStore.flushDiskQueue()
    let postRedactAudit = AuditLogStore(
        fileURL: auditLogURL,
        backupsDirectoryURL: auditDir.appendingPathComponent("Backups"),
        ioQueue: DispatchQueue(label: "com.char.netlas.s48.redact"),
        inMemoryOnly: false
    )
    let postRedactVerify = postRedactAudit.verifyIntegrity()
    let redactedEntryPreservesDelegated = postRedactAudit.entries.contains {
        $0.isRedacted && $0.delegatedActor == intakeDelegated
    }
    let redactChainOK = redactedCount == 1
        && postRedactVerify.isValid
        && postRedactVerify.redactedEntryCount == 1
        && redactedEntryPreservesDelegated

    // Tamper delegatedActor.modelIdentifier on disk -> verifyChain MUST fail at aiEntryA.sequence!
    let tamperedLogURL = s48Dir.appendingPathComponent("tampered-activity-log.jsonl")
    let tamperDetectedOK: Bool = {
        guard let rawText = try? String(contentsOf: auditLogURL, encoding: .utf8),
              rawText.contains("qwen2.5vl:7b") else {
            return false
        }
        let tamperedText = rawText.replacingOccurrences(of: "qwen2.5vl:7b", with: "tampered-model-99b")
        do {
            try Data(tamperedText.utf8).write(to: tamperedLogURL, options: [.atomic])
        } catch {
            return false
        }
        let tamperedAudit = AuditLogStore(
            fileURL: tamperedLogURL,
            backupsDirectoryURL: auditDir.appendingPathComponent("Backups"),
            ioQueue: DispatchQueue(label: "com.char.netlas.s48.tamper"),
            inMemoryOnly: false
        )
        let verifyTampered = tamperedAudit.verifyIntegrity()
        return !verifyTampered.isValid && verifyTampered.firstBrokenSequence == aiEntryA?.sequence
    }()

    // Selective revert of AI-ingested Project A voucher + node mutation
    let revertOK: Bool = {
        guard let targetID = aiEntryA?.id else { return false }
        let res = reloadedStore.revertAuditEntry(targetID, reasonNote: "核对发现回单归属误判")
        reloadedStore.flushPendingSave()
        reloadedStore.auditStore.flushDiskQueue()
        guard case .success = res else { return false }
        let projAfter = reloadedStore.data.projects.first { $0.id == projectA.id }
        let nodeRemoved = aiNodeID.map { id in !reloadedStore.data.nodes.contains { $0.id == id } } ?? false
        let entryMarkedReverted = reloadedStore.auditStore.entry(with: targetID)?.isRevertedLater == true
        let chainStillValid = reloadedStore.auditStore.verifyIntegrity().isValid
        return projAfter != nil
            && projAfter!.vouchers.isEmpty
            && projAfter!.fulfilledVoucherSum == 0
            && nodeRemoved
            && entryMarkedReverted
            && chainStillValid
    }()

    check("48.7 双署名审计链：performAIAuditedMutation、磁盘重载、涉密脱敏保链、篡改 delegatedActor 检出与选择性还原票据/节点",
          inMemoryDualOK && diskReloadOK && redactChainOK && tamperDetectedOK && revertOK)
}

// MARK: - Section 49: AI Providers, Keychain/Profiles, PII Guard, Local Ingestion & Read-Only Tools

private final class MockAIHTTPTransport: AIHTTPTransport, @unchecked Sendable {
    struct RecordedRequest {
        let method: String
        let url: String
        let headers: [String: String]
        let bodyString: String
    }

    private let lock = NSLock()
    private var _recordedRequests: [RecordedRequest] = []
    private let handler: @Sendable (URLRequest, Int) throws -> (Int, Data)

    init(handler: @escaping @Sendable (URLRequest, Int) throws -> (Int, Data)) {
        self.handler = handler
    }

    var recordedRequests: [RecordedRequest] {
        lock.lock()
        defer { lock.unlock() }
        return _recordedRequests
    }

    func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let bodyStr = request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
        let callIndex: Int = {
            lock.lock()
            defer { lock.unlock() }
            let idx = _recordedRequests.count
            _recordedRequests.append(RecordedRequest(
                method: request.httpMethod ?? "GET",
                url: request.url?.absoluteString ?? "",
                headers: request.allHTTPHeaderFields ?? [:],
                bodyString: bodyStr
            ))
            return idx
        }()

        let (status, data) = try handler(request, callIndex)
        let url = request.url ?? URL(string: "http://localhost")!
        let response = HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return (data, response)
    }
}

private struct UncheckedSendableBox<T>: @unchecked Sendable {
    let value: T
}

private final class AsyncResultHolder<T>: @unchecked Sendable {
    var result: Result<T, Error>?
}

private func runAsyncSync<T: Sendable>(
    _ operation: @escaping @Sendable () async throws -> T
) -> Result<T, Error> {
    let holder = AsyncResultHolder<T>()
    let semaphore = DispatchSemaphore(value: 0)
    Task.detached {
        do {
            holder.result = .success(try await operation())
        } catch {
            holder.result = .failure(error)
        }
        semaphore.signal()
    }
    semaphore.wait()
    return holder.result!
}

private func makeSyntheticTextCGImage(lines: [String], width: Int = 1200, height: Int = 600) -> CGImage? {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: width,
        pixelsHigh: height,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )
    guard let rep, let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    NSColor.white.setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()

    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 34, weight: .semibold),
        .foregroundColor: NSColor.black,
    ]
    var y = CGFloat(height) - 90
    for line in lines {
        NSAttributedString(string: line, attributes: attrs)
            .draw(at: NSPoint(x: 60, y: y))
        y -= 72
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.cgImage
}

private func makeTextPDFPageData(pages: [String]) -> Data {
    let data = NSMutableData()
    var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
    guard let consumer = CGDataConsumer(data: data as CFMutableData),
          let pdfCtx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
        return Data()
    }
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont(name: "PingFang SC", size: 16) ?? NSFont.systemFont(ofSize: 16),
        .foregroundColor: NSColor.black,
    ]
    for pageText in pages {
        pdfCtx.beginPDFPage(nil)
        let nsCtx = NSGraphicsContext(cgContext: pdfCtx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        let rect = NSRect(x: 48, y: 60, width: 516, height: 672)
        NSAttributedString(string: pageText, attributes: attrs).draw(in: rect)
        NSGraphicsContext.restoreGraphicsState()
        pdfCtx.endPDFPage()
    }
    pdfCtx.closePDF()
    return data as Data
}

private func makeStoredZipArchive(entries: [(name: String, data: Data)]) -> Data {
    func appendLE16(_ buf: inout Data, _ v: UInt16) {
        buf.append(UInt8(v & 0xFF))
        buf.append(UInt8((v >> 8) & 0xFF))
    }
    func appendLE32(_ buf: inout Data, _ v: UInt32) {
        buf.append(UInt8(v & 0xFF))
        buf.append(UInt8((v >> 8) & 0xFF))
        buf.append(UInt8((v >> 16) & 0xFF))
        buf.append(UInt8((v >> 24) & 0xFF))
    }
    func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? ((crc >> 1) ^ 0xEDB8_8320) : (crc >> 1)
            }
        }
        return ~crc
    }

    var body = Data()
    var central = Data()
    for (name, payload) in entries {
        let nameBytes = Data(name.utf8)
        let checksum = crc32(payload)
        let localOffset = UInt32(body.count)

        appendLE32(&body, 0x0403_4B50)
        appendLE16(&body, 20)
        appendLE16(&body, 0)
        appendLE16(&body, 0) // Stored
        appendLE16(&body, 0)
        appendLE16(&body, 0)
        appendLE32(&body, checksum)
        appendLE32(&body, UInt32(payload.count))
        appendLE32(&body, UInt32(payload.count))
        appendLE16(&body, UInt16(nameBytes.count))
        appendLE16(&body, 0)
        body.append(nameBytes)
        body.append(payload)

        appendLE32(&central, 0x0201_4B50)
        appendLE16(&central, 20)
        appendLE16(&central, 20)
        appendLE16(&central, 0)
        appendLE16(&central, 0)
        appendLE16(&central, 0)
        appendLE16(&central, 0)
        appendLE32(&central, checksum)
        appendLE32(&central, UInt32(payload.count))
        appendLE32(&central, UInt32(payload.count))
        appendLE16(&central, UInt16(nameBytes.count))
        appendLE16(&central, 0)
        appendLE16(&central, 0)
        appendLE16(&central, 0)
        appendLE16(&central, 0)
        appendLE32(&central, 0)
        appendLE32(&central, localOffset)
        central.append(nameBytes)
    }

    let centralOffset = UInt32(body.count)
    body.append(central)
    appendLE32(&body, 0x0605_4B50)
    appendLE16(&body, 0)
    appendLE16(&body, 0)
    appendLE16(&body, UInt16(entries.count))
    appendLE16(&body, UInt16(entries.count))
    appendLE32(&body, UInt32(central.count))
    appendLE32(&body, centralOffset)
    appendLE16(&body, 0)
    return body
}

private struct MockExtractedCasePayload: Codable, Equatable, Sendable {
    var caseNumber: String
    var summary: String
    var partyID: String?
    var contactPhone: String?
    var amount: Double?
}

@MainActor
private func runSection49AIProvidersAndIngestionChecks(tmp: URL, calendar: Calendar, anchorNow: Date) {
    let s49Dir = tmp.appendingPathComponent("section49-ai-services", isDirectory: true)
    try? FileManager.default.createDirectory(at: s49Dir, withIntermediateDirectories: true)

    // 49.1 AIKeychainStore(inMemory: true) + AIProfileStore persistence, URL upsert, built-in role protection, custom CRUD & routing
    let memKeychain = AIKeychainStore(inMemory: true)
    let probeKeyID = UUID()
    memKeychain.saveKey("  sk-demo-001  ", for: probeKeyID)
    let kcRead1 = memKeychain.readKey(for: probeKeyID) == "sk-demo-001"
    memKeychain.saveKey("sk-demo-002", for: probeKeyID)
    let kcRead2 = memKeychain.readKey(for: probeKeyID) == "sk-demo-002"
    memKeychain.saveKey("   ", for: probeKeyID)
    let kcClearedByBlank = memKeychain.readKey(for: probeKeyID) == nil
    memKeychain.saveKey("sk-demo-003", for: probeKeyID)
    memKeychain.deleteKey(for: probeKeyID)
    let kcDeleted = memKeychain.readKey(for: probeKeyID) == nil

    let profilesURL = s49Dir.appendingPathComponent("ai-profiles.json")
    let profileStore = AIProfileStore(fileURL: profilesURL, keychainStore: memKeychain)
    let seededOllamaOK = profileStore.endpoints.count == 1
        && profileStore.endpoints[0].baseURL == "http://localhost:11434"
        && profileStore.endpoints[0].protocolKind == .ollamaNative
        && profileStore.endpoints[0].privacyMode == .localOffline
        && profileStore.roleProfiles.count == 4

    let openAIEndpoint = profileStore.upsertEndpointFromURL(
        "https://api.openai.com/v1/chat/completions/",
        apiKey: "sk-live-secret-999"
    )
    let claudeEndpoint = profileStore.upsertEndpointFromURL(
        "https://proxy.firm.example/claude/",
        name: "律所 Claude 代理",
        apiKey: "sk-ant-secret-888"
    )
    let rawProfileJSON = (try? String(contentsOf: profilesURL, encoding: .utf8)) ?? ""
    let endpointUpsertOK = openAIEndpoint.protocolKind == .openAICompatible
        && openAIEndpoint.baseURL == "https://api.openai.com/v1"
        && openAIEndpoint.privacyMode == .cloudRedactedPII
        && profileStore.apiKey(for: openAIEndpoint.id) == "sk-live-secret-999"
        && claudeEndpoint.protocolKind == .anthropicMessages
        && claudeEndpoint.name == "律所 Claude 代理"
        && profileStore.apiKey(for: claudeEndpoint.id) == "sk-ant-secret-888"
        && !rawProfileJSON.contains("sk-live-secret-999")
        && !rawProfileJSON.contains("sk-ant-secret-888")

    // Built-in role customization, deletion protection, preferred endpoint routing & reset
    let deadlineRoleID = AIRoleBuiltInKind.deadlineGuard.fixedProfileID
    var customDeadlineRole = profileStore.roleProfiles.first { $0.id == deadlineRoleID }!
    customDeadlineRole.systemPrompt = "自定义期限风控提示词"
    customDeadlineRole.preferredEndpointID = openAIEndpoint.id
    profileStore.upsertRoleProfile(customDeadlineRole)
    let builtInDeleteBlocked = !profileStore.deleteCustomRoleProfile(id: deadlineRoleID)

    // Custom role CRUD
    let customRole = AIRoleProfile(
        name: "破产管理人助理",
        roleTitle: "债权申报核查",
        systemPrompt: "核查破产债权申报表与利息计算",
        allowedEntityTypes: [.project, .node, .person],
        preferredEndpointID: claudeEndpoint.id
    )
    profileStore.upsertRoleProfile(customRole)

    // Reload from disk and verify everything survived
    let reloadedProfiles = AIProfileStore(fileURL: profilesURL, keychainStore: memKeychain)
    let persistedDeadline = reloadedProfiles.roleProfiles.first { $0.id == deadlineRoleID }
    let persistedCustom = reloadedProfiles.roleProfiles.first { $0.id == customRole.id }
    let reloadAndRouteOK = reloadedProfiles.endpoints.count == 3
        && reloadedProfiles.roleProfiles.count == 5
        && persistedDeadline?.systemPrompt == "自定义期限风控提示词"
        && persistedDeadline?.builtInKind == .deadlineGuard
        && reloadedProfiles.resolvedEndpoint(for: persistedDeadline)?.id == openAIEndpoint.id
        && reloadedProfiles.resolvedEndpoint(for: persistedCustom)?.id == claudeEndpoint.id
        && reloadedProfiles.roleProfile(for: .courtSummons).id == deadlineRoleID
        && reloadedProfiles.roleProfile(for: .invoiceOrReceipt).id == AIRoleBuiltInKind.voucherFinance.fixedProfileID
        && reloadedProfiles.roleProfile(for: .chatScreenshot).id == AIRoleBuiltInKind.chatTriage.fixedProfileID
        && reloadedProfiles.roleProfile(for: .pleadingOrEvidence).id == AIRoleBuiltInKind.caseIntake.fixedProfileID

    reloadedProfiles.autoRouteRoles = false
    reloadedProfiles.selectedRoleID = customRole.id
    let manualRoleOK = reloadedProfiles.roleProfile(for: .courtSummons).id == customRole.id
        && reloadedProfiles.roleProfile(for: .invoiceOrReceipt).id == customRole.id

    let resetBuiltInOK = reloadedProfiles.resetBuiltInRoleProfile(id: deadlineRoleID)
        && reloadedProfiles.roleProfiles.first { $0.id == deadlineRoleID }?.systemPrompt
            == AIRoleProfile.builtInPresets.first { $0.id == deadlineRoleID }?.systemPrompt
    let deleteCustomOK = reloadedProfiles.deleteCustomRoleProfile(id: customRole.id)
        && reloadedProfiles.roleProfiles.count == 4

    reloadedProfiles.removeEndpoint(id: openAIEndpoint.id)
    let removeEndpointCleansKeychainOK = reloadedProfiles.apiKey(for: openAIEndpoint.id) == nil
        && !reloadedProfiles.endpoints.contains { $0.id == openAIEndpoint.id }

    check("49.1 AIKeychainStore(inMemory) 与 AIProfileStore 持久化、URL自动探测建档、内置角色保护/重置、自定义角色与路由",
          kcRead1 && kcRead2 && kcClearedByBlank && kcDeleted
          && seededOllamaOK && endpointUpsertOK && builtInDeleteBlocked
          && reloadAndRouteOK && manualRoleOK && resetBuiltInOK && deleteCustomOK && removeEndpointCleansKeychainOK)

    // 49.2 PIIRedactor & PIIRedactionMap deterministic masking, legal/financial preservation, & full rehydration
    let redactor = PIIRedactor(knownSensitiveTerms: ["星湖绝密地块A9"])
    let samplePII = """
    案件案号：(2026)苏05民初128号，关联执行案号（2025）京0105执12345号。
    开庭日期：2026-12-22（2026年12月22日），标的金额：¥350,000.00。
    原告法定代表人身份证32050119900101123X，复核身份证：32050119900101123X。
    企业统一社会信用代码：91320500MA1X23456K。
    收款银行账号：6222021001123456789，备用卡号：6222 0210 0112 3456。
    联系电话：13800138000，座机：0512-65234567，邮箱：partner@netlas-law.cn。
    项目秘密代号：星湖绝密地块A9。
    """
    let secondBatchText = "补充通知：请联系 13800138000 核对 32050119900101123X 与 (2026)苏05民初128号。"
    let (redactedTexts, piiMap) = redactor.redactBatch([samplePII, secondBatchText])
    let redacted1 = redactedTexts[0]
    let redacted2 = redactedTexts[1]

    let sensitiveStrippedOK = !redacted1.contains("32050119900101123X")
        && !redacted1.contains("91320500MA1X23456K")
        && !redacted1.contains("6222021001123456789")
        && !redacted1.contains("6222 0210 0112 3456")
        && !redacted1.contains("13800138000")
        && !redacted1.contains("0512-65234567")
        && !redacted1.contains("partner@netlas-law.cn")
        && !redacted1.contains("星湖绝密地块A9")
    let legalPreservedOK = redacted1.contains("(2026)苏05民初128号")
        && redacted1.contains("（2025）京0105执12345号")
        && redacted1.contains("2026-12-22")
        && redacted1.contains("2026年12月22日")
        && redacted1.contains("¥350,000.00")
    let tokenReuseOK = redacted1.contains("[身份证_1]")
        && !redacted1.contains("[身份证_2]")
        && redacted1.contains("[信用代码_1]")
        && redacted1.contains("[银行账号_1]")
        && redacted1.contains("[银行账号_2]")
        && redacted1.contains("[电话_1]")
        && redacted1.contains("[电话_2]")
        && redacted1.contains("[邮箱_1]")
        && redacted1.contains("[敏感词_1]")
        && redacted2.contains("[电话_1]")
        && redacted2.contains("[身份证_1]")
    let roundTripTextOK = piiMap.rehydrate(redacted1) == samplePII
        && piiMap.rehydrate(redacted2) == secondBatchText

    let redactedProposal = AIExtractionProposal(
        sourceDisplayTitle: "案卷-[敏感词_1].pdf",
        documentKind: .pleadingOrEvidence,
        proposedProject: AIProposedProjectFields(
            name: "华盛[敏感词_1]纠纷",
            caseNumber: "(2026)苏05民初128号",
            extraNote: "信用代码 [信用代码_1]，银行账号 [银行账号_1]"
        ),
        parties: [
            AIPartyResolutionItem(
                extractedName: "张三（[身份证_1]）",
                rawAliasInDoc: "[电话_1]",
                grounding: AIGroundedSpan(quote: "联系邮箱 [邮箱_1]")
            ),
        ],
        proposedNodes: [
            AIProposedNodeItem(
                title: "联系[电话_1]确认签收",
                notes: "座机 [电话_2]",
                reminders: [ReminderRule(daysBefore: 1, message: "拨打 [电话_1] 复核")]
            ),
        ],
        proposedVouchers: [
            AIProposedVoucherItem(amount: 350_000, counterpartyName: "收款方([银行账号_1])"),
        ],
        noticeDraft: AINoticeDraft(title: "函告", recipientSuggestion: "[邮箱_1]", body: "涉案地块：[敏感词_1]")
    )
    let rehydratedProposal = piiMap.rehydrateProposal(redactedProposal)
    let proposalRehydrateOK = rehydratedProposal.sourceDisplayTitle == "案卷-星湖绝密地块A9.pdf"
        && rehydratedProposal.proposedProject?.extraNote == "信用代码 91320500MA1X23456K，银行账号 6222021001123456789"
        && rehydratedProposal.parties.first?.extractedName == "张三（32050119900101123X）"
        && rehydratedProposal.parties.first?.grounding?.quote == "联系邮箱 partner@netlas-law.cn"
        && rehydratedProposal.proposedNodes.first?.reminders.first?.message == "拨打 13800138000 复核"
        && rehydratedProposal.proposedVouchers.first?.counterpartyName == "收款方(6222021001123456789)"
        && rehydratedProposal.noticeDraft?.recipientSuggestion == "partner@netlas-law.cn"

    check("49.2 PIIRedactor 脱敏与可逆回填（身份证/信用代码/银行卡/手机座机/邮箱/自定义词脱敏，案号/日期/金额无损保留）",
          sensitiveStrippedOK && legalPreservedOK && tokenReuseOK && roundTripTextOK && proposalRehydrateOK)

    // 49.3 VisionLayoutReconstructor + Real CoreGraphics/Vision OCR + Multi-page PDFKit (native text + scanned OCR page)
    let convertedBox = VisionLayoutReconstructor.convertVisionBoundingBox(
        CGRect(x: 0.1, y: 0.7, width: 0.4, height: 0.1)
    )
    let coordOK = abs(convertedBox.x - 0.1) < 1e-9
        && abs(convertedBox.y - 0.2) < 1e-9
        && abs(convertedBox.width - 0.4) < 1e-9
        && abs(convertedBox.height - 0.1) < 1e-9

    // Synthetic ERP table regions
    let erpRegions: [OCRTextRegion] = [
        OCRTextRegion(text: "付款审批台账", topLeftBoundingBox: CGRectCodable(x: 0.05, y: 0.04, width: 0.25, height: 0.03)),
        OCRTextRegion(text: "单据号", topLeftBoundingBox: CGRectCodable(x: 0.05, y: 0.14, width: 0.12, height: 0.03)),
        OCRTextRegion(text: "供应商", topLeftBoundingBox: CGRectCodable(x: 0.28, y: 0.145, width: 0.14, height: 0.03)),
        OCRTextRegion(text: "金额(元)", topLeftBoundingBox: CGRectCodable(x: 0.56, y: 0.14, width: 0.14, height: 0.03)),
        OCRTextRegion(text: "审批状态", topLeftBoundingBox: CGRectCodable(x: 0.80, y: 0.142, width: 0.14, height: 0.03)),
        OCRTextRegion(text: "FK-2026-001", topLeftBoundingBox: CGRectCodable(x: 0.05, y: 0.22, width: 0.15, height: 0.03)),
        OCRTextRegion(text: "华盛建工", topLeftBoundingBox: CGRectCodable(x: 0.28, y: 0.223, width: 0.14, height: 0.03)),
        OCRTextRegion(text: "¥120,000.00", topLeftBoundingBox: CGRectCodable(x: 0.56, y: 0.221, width: 0.16, height: 0.03)),
        OCRTextRegion(text: "已打款", topLeftBoundingBox: CGRectCodable(x: 0.80, y: 0.22, width: 0.12, height: 0.03)),
        OCRTextRegion(text: "FK-2026-002", topLeftBoundingBox: CGRectCodable(x: 0.05, y: 0.30, width: 0.15, height: 0.03)),
        OCRTextRegion(text: "鼎泰实业", topLeftBoundingBox: CGRectCodable(x: 0.28, y: 0.302, width: 0.14, height: 0.03)),
        OCRTextRegion(text: "¥85,000.00", topLeftBoundingBox: CGRectCodable(x: 0.56, y: 0.30, width: 0.15, height: 0.03)),
        OCRTextRegion(text: "待审批", topLeftBoundingBox: CGRectCodable(x: 0.80, y: 0.301, width: 0.12, height: 0.03)),
    ]
    let erpLayout = VisionLayoutReconstructor.reconstruct(regions: erpRegions)
    let erpOK = erpLayout.isTabularERP
        && !erpLayout.isChatTranscript
        && erpLayout.text.contains("| 单据号 | 供应商 | 金额(元) | 审批状态 |")
        && erpLayout.text.contains("| --- | --- | --- | --- |")
        && erpLayout.text.contains("| FK-2026-001 | 华盛建工 | ¥120,000.00 | 已打款 |")

    // Synthetic chat transcript regions
    let chatRegions: [OCRTextRegion] = [
        OCRTextRegion(text: "华盛案沟通群(5)", topLeftBoundingBox: CGRectCodable(x: 0.34, y: 0.02, width: 0.32, height: 0.03)),
        OCRTextRegion(text: "昨天 14:20", topLeftBoundingBox: CGRectCodable(x: 0.41, y: 0.10, width: 0.18, height: 0.025)),
        OCRTextRegion(text: "张律，法院通知开庭改期到下周三上午9:30", topLeftBoundingBox: CGRectCodable(x: 0.12, y: 0.18, width: 0.50, height: 0.035)),
        OCRTextRegion(text: "收到，我立即调整排期并告知委托人", topLeftBoundingBox: CGRectCodable(x: 0.38, y: 0.28, width: 0.48, height: 0.035)),
        OCRTextRegion(text: "另外首期5万元银行回单已发邮箱", topLeftBoundingBox: CGRectCodable(x: 0.12, y: 0.38, width: 0.46, height: 0.035)),
    ]
    let chatLayout = VisionLayoutReconstructor.reconstruct(regions: chatRegions)
    let chatOK = chatLayout.isChatTranscript
        && !chatLayout.isTabularERP
        && chatLayout.text.contains("[对方/群消息] 张律，法院通知开庭改期到下周三上午9:30")
        && chatLayout.text.contains("[我方消息] 收到，我立即调整排期并告知委托人")
        && chatLayout.text.contains("[时间] 昨天 14:20")

    // Normal court pleading should NOT be misclassified as chat
    let letterRegions: [OCRTextRegion] = [
        OCRTextRegion(text: "尊敬的审判长：", topLeftBoundingBox: CGRectCodable(x: 0.08, y: 0.10, width: 0.20, height: 0.03)),
        OCRTextRegion(text: "关于本案工程款结算事实说明第一段全文内容如下请查收", topLeftBoundingBox: CGRectCodable(x: 0.08, y: 0.18, width: 0.84, height: 0.03)),
        OCRTextRegion(text: "关于本案工程款结算事实说明第二段全文内容如下请查收", topLeftBoundingBox: CGRectCodable(x: 0.08, y: 0.25, width: 0.84, height: 0.03)),
        OCRTextRegion(text: "关于本案工程款结算事实说明第三段全文内容如下请查收", topLeftBoundingBox: CGRectCodable(x: 0.08, y: 0.32, width: 0.84, height: 0.03)),
        OCRTextRegion(text: "关于本案工程款结算事实说明第四段全文内容如下请查收", topLeftBoundingBox: CGRectCodable(x: 0.08, y: 0.39, width: 0.84, height: 0.03)),
        OCRTextRegion(text: "具状人：华盛建工", topLeftBoundingBox: CGRectCodable(x: 0.65, y: 0.72, width: 0.25, height: 0.03)),
    ]
    let letterLayout = VisionLayoutReconstructor.reconstruct(regions: letterRegions)
    let letterNotChatOK = !letterLayout.isChatTranscript && !letterLayout.isTabularERP

    // Real CoreGraphics CGImage -> Vision OCR via DocumentIngestionService.prepareCGImage
    let renderedImageOK: Bool = {
        guard let cgImg = makeSyntheticTextCGImage(lines: [
            "COURT SUMMONS 2026-12-28",
            "CASE NO (2026) 12800",
            "AMOUNT RMB 350000.00",
        ]),
        let prepared = try? DocumentIngestionService.prepareCGImage(
            cgImg,
            fileName: "summons-scan.jpg"
        ) else {
            return false
        }
        let jpeg = prepared.previewJPEGDataByPage[1]
        let isValidJPEG = (jpeg?.count ?? 0) > 100
            && jpeg?[0] == 0xFF
            && jpeg?[1] == 0xD8
        let text = prepared.pages.first?.reconstructedText ?? ""
        let regionsValid = !(prepared.pages.first?.ocrRegions.isEmpty ?? true)
            && (prepared.pages.first?.ocrRegions.allSatisfy {
                $0.topLeftBoundingBox.x >= 0 && $0.topLeftBoundingBox.x <= 1
                    && $0.topLeftBoundingBox.y >= 0 && $0.topLeftBoundingBox.y <= 1
            } ?? false)
        return isValidJPEG
            && regionsValid
            && (text.contains("2026") || text.contains("SUMMONS") || text.contains("350000"))
    }()

    // Real 6-page PDFKit document (pages 1..4 native text, page 5 scanned image-only, page 6 native ruling)
    let multiPagePDFOK: Bool = {
        let nativeData = makeTextPDFPageData(pages: [
            "苏州市中级人民法院 民事判决书\n案号：(2026)苏05民初128号\n立案日期：2026-06-01",
            "第二页普通正文说明，无特殊关键标记，仅陈述双方前期沟通背景情况与日常履约过程。",
            "第三页普通正文说明，继续陈述现场施工进度记录与常规会议备忘内容。",
            "第四页普通正文说明，汇总历史往来函件清单与附件目录索引。",
            "判决如下：被告于本判决生效之日起十日内支付工程款人民币350,000.00元。\n如不服本判决，可在判决书送达之日起十五日内上诉。\n2026年12月20日",
        ])
        guard let pdfDoc = PDFDocument(data: nativeData),
              let scanCG = makeSyntheticTextCGImage(lines: [
                  "BANK SLIP 2026-12-22",
                  "PAID RMB 120000.00",
                  "REF BK-2026-888",
              ]) else {
            return false
        }
        let scanNSImage = NSImage(cgImage: scanCG, size: NSSize(width: scanCG.width, height: scanCG.height))
        guard let scannedPage = PDFPage(image: scanNSImage) else { return false }
        pdfDoc.insert(scannedPage, at: 4) // 1-based page 5 is scanned image-only!
        guard let combinedPDFData = pdfDoc.dataRepresentation(),
              let preparedPDF = try? DocumentIngestionService.preparePDFData(
                  combinedPDFData,
                  fileName: "一审判决书及回单.pdf"
              ) else {
            return false
        }
        let hotspots = Set(preparedPDF.hotspotPageNumbers)
        let scannedPage5 = preparedPDF.pages[4]
        return preparedPDF.pages.count == 6
            && preparedPDF.detectedKindHint == .courtRulingOrJudgment
            && hotspots.contains(1)
            && hotspots.contains(6)
            && !hotspots.contains(2)
            && !hotspots.contains(3)
            && !hotspots.contains(4)
            && !scannedPage5.ocrRegions.isEmpty
            && !scannedPage5.reconstructedText.isEmpty
            && preparedPDF.allDetectedCaseNumbers.contains("(2026)苏05民初128号")
            && preparedPDF.pages[0].reconstructedText.contains("人民法院")
            && preparedPDF.pages[5].detectedAmounts.contains(where: { $0.contains("350,000.00") })
            && preparedPDF.previewJPEGDataByPage[1] != nil
    }()

    check("49.3 VisionLayoutReconstructor（ERP Markdown表/微信气泡/坐标系转换）+ 真实 Vision OCR 与多页含扫描页 PDF 解析",
          coordOK && erpOK && chatOK && letterNotChatOK && renderedImageOK && multiPagePDFOK)

    // 49.4 Excel (.xlsx) Standard Ledger Fast Path + 500-Row Custom Sampling/Expansion + Word (.docx)
    let seedAppData = AppData.seed()
    let standardLedgerBytes = CaseLedgerCodec.exportXLSX(data: seedAppData)
    let standardPrepared = try? DocumentIngestionService.prepareXlsxData(
        standardLedgerBytes,
        fileName: "标准16列台账.xlsx"
    )
    let standardFastPathOK = standardPrepared?.isStandardLedgerFastPath == true
        && standardPrepared?.detectedKindHint == .excelLedger
        && (standardPrepared?.excelPreview?.totalRowCount ?? 0) >= seedAppData.projects.count

    let customHeaders = ["单据编号", "案件简称", "法院案号", "对方单位", "应收金额", "截止日", "备注"]
    var customRows500: [[String]] = []
    customRows500.reserveCapacity(500)
    for i in 1...500 {
        customRows500.append([
            String(format: "ERP-%03d", i),
            "自定义工程款案-\(i)",
            "(2026)苏05民初\(1000 + i)号",
            "对方建工公司\(i)",
            "¥\(i * 1000).50",
            "2026-12-\(String(format: "%02d", (i % 28) + 1))",
            "批次备注\(i)",
        ])
    }
    let customXlsx500 = XlsxWriter.makeXLSX(
        sheetName: "ERP导出明细",
        headers: customHeaders,
        rows: customRows500,
        columnWidths: [14, 24, 26, 22, 16, 14, 20]
    )
    let customPrepared = try? DocumentIngestionService.prepareXlsxData(
        customXlsx500,
        fileName: "自定义500行ERP导出.xlsx"
    )
    let sampleCappedOK = customPrepared?.isStandardLedgerFastPath == false
        && customPrepared?.excelPreview?.primarySheet?.totalRowCount == 500
        && customPrepared?.excelPreview?.primarySheet?.sampleRows.count == 5
        && (customPrepared?.pages.first?.reconstructedText.count ?? Int.max) < 2000

    let colMapping = AIExcelColumnMapping(
        sheetName: "ERP导出明细",
        caseNameColumn: "B",
        caseNumberColumn: "法院案号",
        defendantColumn: "对方单位",
        claimAmountColumn: "应收金额",
        deadlineDateColumn: "F",
        noteColumn: "备注",
        extraColumnMappings: ["erpCode": "单据编号"]
    )
    let expanded500 = (try? DocumentIngestionService.expandExcelRows(xlsxData: customXlsx500, mapping: colMapping)) ?? []
    let expand500OK = expanded500.count == 500
        && expanded500.first?.caseName == "自定义工程款案-1"
        && expanded500.first?.caseNumber == "(2026)苏05民初1001号"
        && abs((expanded500.first?.claimAmount ?? 0) - 1000.50) < 0.001
        && expanded500.first?.extraFields["erpCode"] == "ERP-001"
        && expanded500.last?.caseName == "自定义工程款案-500"
        && expanded500.last?.caseNumber == "(2026)苏05民初1500号"
        && abs((expanded500.last?.claimAmount ?? 0) - 500_000.50) < 0.001

    let docxXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
      <w:body>
        <w:p><w:r><w:t>民事起诉状 （2026）苏05民初128号</w:t></w:r></w:p>
        <w:tbl>
          <w:tr><w:tc><w:p><w:r><w:t>项目</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>金额</w:t></w:r></w:p></w:tc></w:tr>
          <w:tr><w:tc><w:p><w:r><w:t>工程尾款</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>¥350,000.00</w:t></w:r></w:p></w:tc></w:tr>
        </w:tbl>
        <w:p><w:r><w:br w:type="page"/></w:r></w:p>
        <w:p><w:r><w:t>第二页：诉讼请求与事实理由</w:t></w:r></w:p>
      </w:body>
    </w:document>
    """
    let docxBytes = makeStoredZipArchive(entries: [("word/document.xml", Data(docxXML.utf8))])
    let docxPrepared = try? DocumentIngestionService.prepareDocxData(docxBytes, fileName: "起诉状.docx")
    let docxOK = docxPrepared?.pages.count == 2
        && docxPrepared?.detectedKindHint == .pleadingOrEvidence
        && (docxPrepared?.pages[0].reconstructedText.contains("| 项目 | 金额 |") ?? false)
        && (docxPrepared?.pages[0].reconstructedText.contains("| 工程尾款 | ¥350,000.00 |") ?? false)
        && (docxPrepared?.pages[1].reconstructedText.contains("第二页：诉讼请求与事实理由") ?? false)
        && (docxPrepared?.allDetectedCaseNumbers.contains("（2026）苏05民初128号") ?? false)

    check("49.4 Excel 标准台账快通道、500 行自定义表 5 行抽样与本地列映射全量展开 + Word (.docx) 段落/表格/分页解析",
          standardFastPathOK && sampleCappedOK && expand500OK && docxOK)

    // 49.5 AILocalToolRuntime: all 5 read-only tools + smart initial context
    let toolDoc = PreparedIngestDocument(
        sourceFileName: "长卷宗判决书.pdf",
        contentSHA256: ContentFingerprint.sha256Hex(Data("long-doc".utf8)),
        mimeOrUTType: "com.adobe.pdf",
        detectedKindHint: .courtRulingOrJudgment,
        pages: [
            PreparedDocumentPage(
                pageNumber: 1,
                reconstructedText: "封面 案号：（2026）苏05民初128号 原告：华盛建工集团",
                detectedCaseNumbers: ["（2026）苏05民初128号"],
                isHotspot: true
            ),
            PreparedDocumentPage(pageNumber: 2, reconstructedText: "第二页普通事实经过陈述。", isHotspot: false),
            PreparedDocumentPage(pageNumber: 3, reconstructedText: "第三页举证质证笔录摘要。", isHotspot: false),
            PreparedDocumentPage(pageNumber: 4, reconstructedText: "第四页庭审发问记录。", isHotspot: false),
            PreparedDocumentPage(pageNumber: 5, reconstructedText: "第五页法院查明事实部分。", isHotspot: false),
            PreparedDocumentPage(
                pageNumber: 6,
                reconstructedText: "判决如下：被告支付工程款¥350,000.00，上诉期15日。",
                detectedAmounts: ["¥350,000.00"],
                isHotspot: true
            ),
        ]
    )

    var toolAppData = AppData.seed()
    let targetProj = toolAppData.projects[0]
    let targetPerson = Person(
        name: "苏州工业设备安装集团有限公司",
        kind: .legalEntity,
        lawFirm: nil,
        aliases: ["苏安", "苏安集团"]
    )
    toolAppData.persons.append(targetPerson)
    toolAppData.projects[0].parties.append(PartyReference(personId: targetPerson.id, role: .plaintiff, side: .ours))
    toolAppData.projects[0].caseNumber = "（2026）苏05民初128号"

    let sampleActor = AuditActorSnapshot(
        actorID: UUID(),
        displayName: "张主办律师",
        roleTitle: "主办律师",
        avatarColorHex: "#3B6EA5",
        isSystem: false
    )
    let sampleDelegated = AIRoleProfile.builtInPresets[1].makeDelegatedActorSnapshot(
        providerKind: AIProviderProtocol.ollamaNative.rawValue,
        modelIdentifier: "qwen2.5vl:7b",
        sourceCount: 1
    )
    let activeAudit = AuditLogEntry(
        id: UUID(),
        sequence: 5,
        recordedAtEpochMillis: Int64(anchorNow.timeIntervalSince1970 * 1000),
        actor: sampleActor,
        delegatedActor: sampleDelegated,
        source: .aiDocumentIngest,
        revertedTargetEntryID: nil,
        relatedProjectIDs: [targetProj.id],
        isRedacted: false,
        summary: "AI 识别开庭传票并更新节点",
        detailNote: nil,
        changes: [
            AuditEntityChange(
                entityType: .node,
                entityID: UUID(),
                changeKind: .updated,
                entityTitleSnapshot: "一审开庭",
                relatedProjectIDs: [targetProj.id],
                fieldChanges: [AuditFieldChange(fieldKey: "end", fieldLabel: "截止日期", oldValue: "2026-12-20", newValue: "2026-12-28")]
            ),
        ],
        annotations: [],
        isRevertedLater: false,
        recordHash: String(repeating: "a", count: 64),
        previousHash: String(repeating: "b", count: 64)
    )
    let redactedAudit = AuditLogEntry(
        id: UUID(),
        sequence: 4,
        recordedAtEpochMillis: Int64(anchorNow.timeIntervalSince1970 * 1000) - 10_000,
        actor: sampleActor,
        delegatedActor: nil,
        source: .editProject,
        revertedTargetEntryID: nil,
        relatedProjectIDs: [targetProj.id],
        isRedacted: true,
        summary: "绝密已脱敏",
        detailNote: nil,
        changes: [],
        annotations: [],
        isRevertedLater: false,
        recordHash: String(repeating: "c", count: 64),
        previousHash: String(repeating: "d", count: 64)
    )

    let toolRuntime = AILocalToolRuntime(
        documents: [toolDoc],
        appData: toolAppData,
        auditEntries: [activeAudit, redactedAudit]
    )

    let manifestOut = toolRuntime.executeToolCall(
        name: "get_document_manifest",
        argumentsJSON: #"{"doc_id":"\#(toolDoc.id.uuidString)"}"#
    )
    let readPagesOut = toolRuntime.executeToolCall(
        name: "read_pages",
        argumentsJSON: #"{"doc_id":"\#(toolDoc.id.uuidString)","pages":[2,6]}"#
    )
    let searchOut = toolRuntime.executeToolCall(
        name: "search_in_document",
        argumentsJSON: #"{"doc_id":"\#(toolDoc.id.uuidString)","query":"判决如下"}"#
    )
    let lookupOut = toolRuntime.executeToolCall(
        name: "lookup_workspace_entities",
        argumentsJSON: #"{"query":"苏安"}"#
    )
    let auditOut = toolRuntime.executeToolCall(
        name: "get_case_recent_audit",
        argumentsJSON: #"{"project_id":"\#(targetProj.id.uuidString)"}"#
    )

    let smartContextLong = toolRuntime.buildSmartInitialContext(for: toolDoc, lockedProjectID: targetProj.id)
    let shortDoc = DocumentIngestionService.preparePlainText("短文书全文：案号（2026）苏05民初128号", fileName: "短通知.txt")
    let smartContextShort = toolRuntime.buildSmartInitialContext(for: shortDoc, lockedProjectID: nil)

    let toolsOK = manifestOut.contains(#""page_count":6"#)
        && manifestOut.contains("（2026）苏05民初128号")
        && readPagesOut.contains("第二页普通事实经过陈述")
        && readPagesOut.contains("判决如下：被告支付工程款¥350,000.00")
        && !readPagesOut.contains("第三页举证质证笔录摘要")
        && searchOut.contains(#""match_count":1"#)
        && searchOut.contains(#""page_number":6"#)
        && lookupOut.contains(targetPerson.id.uuidString)
        && lookupOut.contains(targetProj.id.uuidString)
        && auditOut.contains("AI 识别开庭传票并更新节点")
        && auditOut.contains("期限风控助理")
        && !auditOut.contains("绝密已脱敏")
        && smartContextLong.contains("长文档目录与热点页")
        && smartContextLong.contains("当前锁定案件")
        && smartContextLong.contains("判决如下")
        && smartContextShort.contains("文档全文")

    check("49.5 AILocalToolRuntime 全部 5 个本地只读工具与长/短文书智能首轮上下文组装", toolsOK)

    // 49.6 AIProviderClient: auto-probe (Ollama/OpenAI/Anthropic), tool loop, PII wire guard & rehydration, validation retry
    // 49.6a Auto-probe across Ollama, OpenAI (including local LM Studio fallback), and Anthropic (both /v1/models & /v1/messages fallback)
    let probeTransport = MockAIHTTPTransport { request, _ in
        let urlStr = request.url?.absoluteString ?? ""
        if urlStr == "http://localhost:11434/api/tags" {
            return (200, Data(#"{"models":[{"name":"llama3.2:3b"},{"name":"qwen2.5vl:7b"}]}"#.utf8))
        }
        if urlStr == "http://127.0.0.1:1234/api/tags" {
            return (404, Data(#"{"error":"not ollama"}"#.utf8))
        }
        if urlStr == "http://127.0.0.1:1234/v1/models" {
            return (200, Data(#"{"data":[{"id":"qwen2.5-vl-7b-instruct"}]}"#.utf8))
        }
        if urlStr == "https://api.openai.com/v1/models" {
            return (200, Data(#"{"data":[{"id":"gpt-4o-mini"},{"id":"gpt-4o"}]}"#.utf8))
        }
        if urlStr == "https://api.anthropic.com/v1/models" {
            return (404, Data(#"{"error":"no models endpoint"}"#.utf8))
        }
        if urlStr == "https://api.anthropic.com/v1/messages" {
            return (200, Data(#"{"id":"msg_1","type":"message","model":"claude-sonnet-4-5","content":[{"type":"text","text":"pong"}]}"#.utf8))
        }
        return (404, Data(#"{"error":"unexpected"}"#.utf8))
    }
    let probeClient = AIProviderClient(transport: probeTransport)

    let ollamaProbe = try? runAsyncSync { try await probeClient.probeAndDiscover(rawURL: "http://localhost:11434/api/chat", apiKey: nil) }.get()
    let lmStudioProbe = try? runAsyncSync { try await probeClient.probeAndDiscover(rawURL: "127.0.0.1:1234", apiKey: nil) }.get()
    let openAIProbe = try? runAsyncSync { try await probeClient.probeAndDiscover(rawURL: "https://api.openai.com/v1/chat/completions", apiKey: "sk-test") }.get()
    let anthropicProbe = try? runAsyncSync { try await probeClient.probeAndDiscover(rawURL: "https://api.anthropic.com/v1/messages", apiKey: "sk-ant-test") }.get()

    let probesOK = ollamaProbe?.protocolKind == .ollamaNative
        && ollamaProbe?.recommendedModel == "qwen2.5vl:7b"
        && ollamaProbe?.supportsVision == true
        && ollamaProbe?.suggestedPrivacyMode == .localOffline
        && lmStudioProbe?.protocolKind == .openAICompatible
        && lmStudioProbe?.normalizedBaseURL == "http://127.0.0.1:1234/v1"
        && lmStudioProbe?.recommendedModel == "qwen2.5-vl-7b-instruct"
        && openAIProbe?.protocolKind == .openAICompatible
        && openAIProbe?.recommendedModel == "gpt-4o"
        && openAIProbe?.supportsVision == true
        && anthropicProbe?.protocolKind == .anthropicMessages
        && anthropicProbe?.recommendedModel == "claude-sonnet-4-5"
        && anthropicProbe?.supportsVision == true

    // 49.6b Multi-round tool call loop (get_document_manifest -> read_pages -> fenced JSON) on OpenAI protocol
    let toolDocID = toolDoc.id.uuidString
    let toolLoopTransport = MockAIHTTPTransport { request, idx in
        let parsedBody = request.httpBody.flatMap { try? JSONDecoder().decode(AIJSONValue.self, from: $0) }
        let toolMessages = (parsedBody?["messages"]?.arrayValue ?? [])
            .filter { $0["role"]?.stringValue == "tool" }
            .compactMap { $0["content"]?.stringValue }
            .joined(separator: "\n")
        switch idx {
        case 0:
            let resp = """
            {"choices":[{"message":{"role":"assistant","content":null,"tool_calls":[{"id":"call_1","type":"function","function":{"name":"get_document_manifest","arguments":"{\\"doc_id\\":\\"\(toolDocID)\\"}"}}]}}],"usage":{"prompt_tokens":200,"completion_tokens":30}}
            """
            return (200, Data(resp.utf8))
        case 1:
            guard toolMessages.contains(#""page_count":6"#) else {
                return (400, Data(#"{"error":"missing manifest tool result"}"#.utf8))
            }
            let resp = """
            {"choices":[{"message":{"role":"assistant","content":null,"tool_calls":[{"id":"call_2","type":"function","function":{"name":"read_pages","arguments":"{\\"doc_id\\":\\"\(toolDocID)\\",\\"pages\\":[6]}"}}]}}],"usage":{"prompt_tokens":320,"completion_tokens":25}}
            """
            return (200, Data(resp.utf8))
        default:
            guard toolMessages.contains("判决如下：被告支付工程款¥350,000.00") else {
                return (400, Data(#"{"error":"missing read_pages tool result"}"#.utf8))
            }
            let resp = """
            {"choices":[{"message":{"role":"assistant","content":"```json\\n{\\"caseNumber\\":\\"（2026）苏05民初128号\\",\\"summary\\":\\"判决支付工程款35万元\\",\\"amount\\":350000}\\n```"}}],"usage":{"prompt_tokens":410,"completion_tokens":55}}
            """
            return (200, Data(resp.utf8))
        }
    }
    let toolLoopEndpoint = AIProviderEndpointConfig(
        name: "本地兼容服务",
        baseURL: "http://127.0.0.1:1234/v1",
        protocolKind: .openAICompatible,
        selectedModel: "qwen2.5-vl-7b-instruct",
        supportsVision: false,
        privacyMode: .localOffline
    )
    let runtimeBox = UncheckedSendableBox(value: toolRuntime)
    let toolLoopResult = try? runAsyncSync {
        try await AIProviderClient(transport: toolLoopTransport).extractRawPayload(
            endpoint: toolLoopEndpoint,
            apiKey: nil,
            role: AIRoleProfile.builtInPresets[1],
            documents: [toolDoc],
            initialContext: "请先查看目录再读取判决页并提取 JSON",
            responseSchemaDescription: #"{"caseNumber":string,"summary":string,"amount":number}"#,
            toolRuntime: runtimeBox.value,
            payloadType: MockExtractedCasePayload.self
        )
    }.get()
    let toolLoopOK = toolLoopResult?.payload.caseNumber == "（2026）苏05民初128号"
        && toolLoopResult?.payload.amount == 350_000
        && toolLoopResult?.usage.toolCallsCount == 2
        && toolLoopResult?.usage.inputTokens == 930
        && toolLoopResult?.usage.outputTokens == 110
        && toolLoopTransport.recordedRequests.count == 3

    // 49.6c Cloud PII redaction on wire + image upload blocked + local rehydration (Anthropic protocol) + local Ollama image send
    let piiDocWithImage = PreparedIngestDocument(
        sourceFileName: "涉敏证据.jpg",
        contentSHA256: ContentFingerprint.sha256Hex(Data("pii-img".utf8)),
        mimeOrUTType: "public.jpeg",
        detectedKindHint: .pleadingOrEvidence,
        pages: [
            PreparedDocumentPage(
                pageNumber: 1,
                reconstructedText: "案号(2026)苏05民初128号，当事人身份证32050119900101123X，手机13800138000。",
                detectedCaseNumbers: ["(2026)苏05民初128号"],
                isHotspot: true
            ),
        ],
        previewJPEGDataByPage: [1: Data([0xFF, 0xD8, 0xFF, 0xD9])]
    )
    let piiRuntimeBox = UncheckedSendableBox(value: AILocalToolRuntime(documents: [piiDocWithImage], appData: toolAppData))

    let cloudPIITransport = MockAIHTTPTransport { _, _ in
        let resp = """
        {"id":"msg_pii","type":"message","content":[{"type":"text","text":"{\\"caseNumber\\":\\"(2026)苏05民初128号\\",\\"summary\\":\\"原告核验完成\\",\\"partyID\\":\\"[身份证_1]\\",\\"contactPhone\\":\\"[电话_1]\\"}"}],"usage":{"input_tokens":180,"output_tokens":45}}
        """
        return (200, Data(resp.utf8))
    }
    let cloudAnthropicEndpoint = AIProviderEndpointConfig(
        name: "Anthropic",
        baseURL: "https://api.anthropic.com",
        protocolKind: .anthropicMessages,
        selectedModel: "claude-sonnet-4-5",
        supportsVision: true,
        privacyMode: .cloudRedactedPII
    )
    let cloudPIIResult = try? runAsyncSync {
        try await AIProviderClient(transport: cloudPIITransport).extractRawPayload(
            endpoint: cloudAnthropicEndpoint,
            apiKey: "sk-ant-key",
            role: AIRoleProfile.builtInPresets[0],
            documents: [piiDocWithImage],
            initialContext: piiDocWithImage.pages[0].reconstructedText,
            responseSchemaDescription: #"{"caseNumber":string,"summary":string,"partyID":string,"contactPhone":string}"#,
            toolRuntime: piiRuntimeBox.value,
            payloadType: MockExtractedCasePayload.self
        )
    }.get()
    let cloudWireBody = cloudPIITransport.recordedRequests.first?.bodyString ?? ""
    let cloudPIIOK = !cloudWireBody.contains("32050119900101123X")
        && !cloudWireBody.contains("13800138000")
        && cloudWireBody.contains("[身份证_1]")
        && cloudWireBody.contains("[电话_1]")
        && cloudWireBody.contains("(2026)苏05民初128号")
        && !cloudWireBody.contains(#""type":"image""#)
        && cloudPIIResult?.didRedactPII == true
        && cloudPIIResult?.didSendImages == false
        && (cloudPIIResult?.piiPlaceholderCount ?? 0) == 2
        && cloudPIIResult?.payload.partyID == "32050119900101123X"
        && cloudPIIResult?.payload.contactPhone == "13800138000"

    // Local Ollama offline multimodal DOES send images and does NOT redact PII
    let ollamaTransport = MockAIHTTPTransport { _, _ in
        let resp = """
        {"message":{"role":"assistant","content":"{\\"caseNumber\\":\\"(2026)苏05民初128号\\",\\"summary\\":\\"本地视觉识别\\",\\"partyID\\":\\"32050119900101123X\\",\\"contactPhone\\":\\"13800138000\\"}"},"prompt_eval_count":150,"eval_count":40}
        """
        return (200, Data(resp.utf8))
    }
    let localOllamaEndpoint = AIProviderEndpointConfig(
        name: "Ollama",
        baseURL: "http://localhost:11434",
        protocolKind: .ollamaNative,
        selectedModel: "qwen2.5vl:7b",
        supportsVision: true,
        privacyMode: .localOffline
    )
    let localOllamaResult = try? runAsyncSync {
        try await AIProviderClient(transport: ollamaTransport).extractRawPayload(
            endpoint: localOllamaEndpoint,
            apiKey: nil,
            role: AIRoleProfile.builtInPresets[0],
            documents: [piiDocWithImage],
            initialContext: piiDocWithImage.pages[0].reconstructedText,
            responseSchemaDescription: #"{"caseNumber":string,"summary":string}"#,
            toolRuntime: piiRuntimeBox.value,
            payloadType: MockExtractedCasePayload.self
        )
    }.get()
    let ollamaWireBody = ollamaTransport.recordedRequests.first?.bodyString ?? ""
    let localOllamaVisionOK = ollamaWireBody.contains(#""images""#)
        && ollamaWireBody.contains("32050119900101123X")
        && localOllamaResult?.didSendImages == true
        && localOllamaResult?.didRedactPII == false
        && localOllamaResult?.usage.totalTokens == 190

    // 49.6d Automatic validation-error retry (malformed JSON turn 1 -> feedback -> valid JSON turn 2) + exhaustion error
    let retryTransport = MockAIHTTPTransport { request, idx in
        let body = request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
        if idx == 0 {
            return (200, Data(#"{"choices":[{"message":{"role":"assistant","content":"解析如下：{broken json without closing"}}],"usage":{"prompt_tokens":100,"completion_tokens":20}}"#.utf8))
        }
        guard body.contains("校验失败") else {
            return (400, Data(#"{"error":"missing validation feedback"}"#.utf8))
        }
        return (200, Data(#"{"choices":[{"message":{"role":"assistant","content":"{\"caseNumber\":\"(2026)苏05民初128号\",\"summary\":\"重试修正成功\"}"}}],"usage":{"prompt_tokens":140,"completion_tokens":30}}"#.utf8))
    }
    let retryResult = try? runAsyncSync {
        try await AIProviderClient(transport: retryTransport).extractRawPayload(
            endpoint: toolLoopEndpoint,
            apiKey: nil,
            role: AIRoleProfile.builtInPresets[0],
            documents: [piiDocWithImage],
            initialContext: "提取案件摘要",
            responseSchemaDescription: #"{"caseNumber":string,"summary":string}"#,
            toolRuntime: piiRuntimeBox.value,
            payloadType: MockExtractedCasePayload.self,
            maxValidationRetries: 2
        )
    }.get()
    let retryRecoveryOK = retryResult?.payload.summary == "重试修正成功"
        && retryTransport.recordedRequests.count == 2

    let alwaysBrokenTransport = MockAIHTTPTransport { _, _ in
        return (200, Data(#"{"choices":[{"message":{"role":"assistant","content":"not json at all"}}],"usage":{"prompt_tokens":50,"completion_tokens":10}}"#.utf8))
    }
    let exhaustedOutcome = runAsyncSync {
        try await AIProviderClient(transport: alwaysBrokenTransport).extractRawPayload(
            endpoint: toolLoopEndpoint,
            apiKey: nil,
            role: AIRoleProfile.builtInPresets[0],
            documents: [piiDocWithImage],
            initialContext: "提取案件摘要",
            responseSchemaDescription: #"{"caseNumber":string,"summary":string}"#,
            toolRuntime: piiRuntimeBox.value,
            payloadType: MockExtractedCasePayload.self,
            maxValidationRetries: 2
        )
    }
    let exhaustedOK: Bool = {
        if case .failure(let err) = exhaustedOutcome,
           case .validationRetriesExhausted = err as? AIProviderError {
            return alwaysBrokenTransport.recordedRequests.count == 3
        }
        return false
    }()

    check("49.6 AIProviderClient 自动探测（Ollama/OpenAI/Anthropic）、多轮工具循环、云端 PII 脱敏/回填与断图保护、校验失败自动重试",
          probesOK && toolLoopOK && cloudPIIOK && localOllamaVisionOK && retryRecoveryOK && exhaustedOK)
}

// MARK: - Section 50: AI 5-Class Disambiguation Engine, Cross-Doc Synthesis & Atomic Dual-Attribution Commit

@MainActor
private func runMainActorAsync(_ operation: @escaping @MainActor () async -> Void) {
    var finished = false
    Task { @MainActor in
        await operation()
        finished = true
    }
    let deadline = Date().addingTimeInterval(30)
    while !finished && Date() < deadline {
        RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.005))
    }
}

private func makeSyntheticPNGData(lines: [String], width: Int = 900, height: Int = 420) -> Data {
    guard let cg = makeSyntheticTextCGImage(lines: lines, width: width, height: height) else {
        return Data()
    }
    let rep = NSBitmapImageRep(cgImage: cg)
    return rep.representation(using: .png, properties: [:]) ?? Data()
}

private func makeOpenAIJSONResponse(_ wireJSON: String) -> Data {
    let payload: AIJSONValue = .object([
        "choices": .array([
            .object([
                "message": .object([
                    "role": .string("assistant"),
                    "content": .string(wireJSON),
                ]),
            ]),
        ]),
        "usage": .object([
            "prompt_tokens": .int(220),
            "completion_tokens": .int(95),
        ]),
    ])
    return (try? JSONEncoder().encode(payload)) ?? Data()
}

@MainActor
private func runSection50AIIngestionEngineAndDisambiguationChecks(tmp: URL, calendar: Calendar, anchorNow: Date) {
    let s50Dir = tmp.appendingPathComponent("section50-ai-engine", isDirectory: true)
    try? FileManager.default.createDirectory(at: s50Dir, withIntermediateDirectories: true)

    func makeDate(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min)) ?? anchorNow
    }

    func makeTestEndpointStore(at dir: URL) -> AIProfileStore {
        let profilesURL = dir.appendingPathComponent("ai-profiles.json")
        let kc = AIKeychainStore(inMemory: true)
        let ps = AIProfileStore(fileURL: profilesURL, keychainStore: kc, inMemoryOnly: false)
        var ep = ps.upsertEndpointFromURL("https://api.openai.com/v1", name: "Mock OpenAI", apiKey: "sk-test-50")
        ep.selectedModel = "gpt-4o"
        ep.supportsVision = false
        ep.supportsStructuredOutputs = true
        ep.privacyMode = .cloudRawTextOnly
        ps.updateEndpoint(ep)
        ps.activeEndpointID = ep.id
        return ps
    }

    // -------------------------------------------------------------------------
    // 50.1 Class 1 & 2: ERP Multi-Row Screenshot + Ambiguous Multi-Case Client
    //                   + Alias Learning + Persisted Screenshot Attachment
    // -------------------------------------------------------------------------
    let dir1 = s50Dir.appendingPathComponent("case1-erp", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir1, withIntermediateDirectories: true)
    let now1 = makeDate(2026, 12, 22, 10, 0)

    let suanPerson = Person(
        name: "苏州工业设备安装集团有限公司",
        kind: .legalEntity,
        aliases: []
    )
    let caseMonitoring = Project(
        name: "苏安集团厂房安装尾款执行案",
        color: .orange,
        caseNumber: "(2026)苏05执101号",
        parties: [PartyReference(personId: suanPerson.id, role: .enforcementDebtor, side: .opposing)],
        court: "苏州市工业园区人民法院",
        caseStatus: .monitoring,
        financials: CaseFinancials(claimAmount: 500_000, direction: .receivable, fulfilledAmount: 150_000)
    )
    let caseActive = Project(
        name: "苏安集团二期机电合同纠纷",
        color: .blue,
        caseNumber: "(2026)苏05民初202号",
        parties: [PartyReference(personId: suanPerson.id, role: .defendant, side: .opposing)],
        court: "苏州市工业园区人民法院",
        caseStatus: .active,
        financials: CaseFinancials(claimAmount: 600_000, direction: .receivable, fulfilledAmount: 0)
    )
    let seed1 = AppData(
        projects: [caseMonitoring, caseActive],
        nodes: [],
        persons: [suanPerson]
    )
    let storeFile1 = JSONFileStore(fileURL: dir1.appendingPathComponent("data.json"))
    try? storeFile1.save(seed1)

    let erpWireJSON = """
    {
      "items": [
        {
          "title": "ERP回款单 #1（苏安集团 ¥350,000）",
          "documentKind": "erpScreenshot",
          "recommendedIntent": "recordFulfilledVoucher",
          "confidence": "high",
          "parties": [{"name": "苏安集团", "role": "enforcementDebtor", "side": "opposing"}],
          "vouchers": [
            {
              "kind": "erpApproval",
              "voucherNumber": "ERP-2026-001",
              "issueDateISO": "2026-12-20",
              "amount": 350000,
              "direction": "receivable",
              "counterpartyName": "苏安集团",
              "countsTowardFulfilled": true,
              "note": "一期安装尾款回款"
            }
          ]
        },
        {
          "title": "ERP回款单 #2（苏安集团 ¥80,000）",
          "documentKind": "erpScreenshot",
          "recommendedIntent": "recordFulfilledVoucher",
          "confidence": "medium",
          "parties": [{"name": "苏安集团", "role": "defendant", "side": "opposing"}],
          "vouchers": [
            {
              "kind": "erpApproval",
              "voucherNumber": "ERP-2026-002",
              "issueDateISO": "2026-12-21",
              "amount": 80000,
              "direction": "receivable",
              "counterpartyName": "苏安集团",
              "countsTowardFulfilled": true,
              "note": "二期进度款"
            }
          ]
        }
      ]
    }
    """
    let transport1 = MockAIHTTPTransport { _, _ in
        (200, makeOpenAIJSONResponse(erpWireJSON))
    }
    let profileStore1 = makeTestEndpointStore(at: dir1)
    let appStore1 = AppStore(
        store: storeFile1,
        useSeedOnly: false,
        aiProfileStore: profileStore1,
        aiTransport: transport1,
        nowProvider: { now1 }
    )
    let controller1 = appStore1.aiController!
    let erpPNG = makeSyntheticPNGData(lines: [
        "ERP 付款审批汇总",
        "苏安集团  ERP-2026-001  ¥350,000  已支付",
        "苏安集团  ERP-2026-002  ¥80,000   已支付",
    ])

    runMainActorAsync {
        await controller1.ingestImageData(erpPNG, suggestedName: "ERP付款审批截图.png")
    }

    let erpTwoProposalsOK = controller1.proposals.count == 2
    let row350 = controller1.proposals.first { $0.proposedVouchers.first?.amount == 350_000 }
    let row80 = controller1.proposals.first { $0.proposedVouchers.first?.amount == 80_000 }
    let ambiguityGateOK = row350?.targetChoice == .needsUserSelection
        && row80?.targetChoice == .needsUserSelection
        && row350?.caseCandidates.count == 2
        && row350?.caseCandidates.first?.id == caseMonitoring.id
        && (row350?.caseCandidates.first?.matchReasons.contains(where: { $0.contains("未履行余额匹配") }) ?? false)
        && (row350?.caseCandidates.first?.matchReasons.contains(where: { $0.contains("简称") }) ?? false)
        && controller1.proposalClusters.first?.kind == .needsDisambiguation

    let aliasSuggestionOK = row350?.parties.first?.matchedPersonID == suanPerson.id
        && row350?.parties.first?.rememberAsAlias == true
        && row350?.parties.first?.rawAliasInDoc == "苏安集团"

    let blockedBeforeDisambigOK: Bool = {
        if case .failure(.unresolvedDisambiguation) = controller1.commitApprovedProposals() {
            return true
        }
        return false
    }()

    // 人工消歧：为两行 ERP 记录分别选择目标案件、确认记住别名并确认「登记已履行财务票据」
    if let r1 = row350, let r2 = row80 {
        controller1.selectTargetCase(.existingCase(caseMonitoring.id), for: r1.id)
        controller1.selectIntent(.recordFulfilledVoucher, for: r1.id)
        if let partyID = r1.parties.first?.id {
            controller1.toggleRememberAlias(true, partyItemID: partyID, in: r1.id)
        }
        controller1.selectTargetCase(.existingCase(caseActive.id), for: r2.id)
        controller1.selectIntent(.recordFulfilledVoucher, for: r2.id)
    }

    let commitResult1 = controller1.commitApprovedProposals()
    let commit1OK: Bool = {
        guard case .success(let report) = commitResult1 else { return false }
        let updatedPerson = appStore1.data.persons.first { $0.id == suanPerson.id }
        let updatedMonitoring = appStore1.data.projects.first { $0.id == caseMonitoring.id }
        let updatedActive = appStore1.data.projects.first { $0.id == caseActive.id }
        let aliasLearned = updatedPerson?.aliases.contains("苏安集团") == true
        let vouchersRecorded = updatedMonitoring?.vouchers.count == 1
            && abs((updatedMonitoring?.vouchers.first?.amount ?? 0) - 350_000) < 0.01
            && abs((updatedMonitoring?.financials?.fulfilledAmount ?? 0) - 500_000) < 0.01
            && updatedActive?.vouchers.count == 1
            && abs((updatedActive?.vouchers.first?.amount ?? 0) - 80_000) < 0.01
            && abs((updatedActive?.financials?.fulfilledAmount ?? 0) - 80_000) < 0.01
        let attID = updatedMonitoring?.vouchers.first?.attachmentID
        let persistedAttachment = appStore1.data.nodes
            .filter { $0.projectID == caseMonitoring.id }
            .flatMap(\.attachments)
            .first { $0.id == attID }
        let attachmentResolvedOK: Bool = {
            guard let att = persistedAttachment else { return false }
            if case .available(let url) = DocumentStoreService.resolve(att) {
                return FileManager.default.fileExists(atPath: url.path)
            }
            return false
        }()
        return report.auditEntryID != nil
            && report.createdVoucherIDs.count == 2
            && report.updatedPersonAliasIDs == [suanPerson.id]
            && aliasLearned
            && vouchersRecorded
            && attachmentResolvedOK
            && appStore1.transientFeedback != nil
    }()

    check("50.1 Class 1 & 2：多行 ERP 截图拆分提案、多案简称歧义门禁、别名自学习、票据/已履行累加与剪贴板截图持久化附件",
          erpTwoProposalsOK && ambiguityGateOK && aliasSuggestionOK && blockedBeforeDisambigOK && commit1OK)

    // -------------------------------------------------------------------------
    // 50.2 Class 3: Postponement Notice -> Reschedule Existing Node (No Dup)
    // -------------------------------------------------------------------------
    let dir2 = s50Dir.appendingPathComponent("case2-reschedule", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir2, withIntermediateDirectories: true)

    let caseHearing = Project(
        name: "星河机电承揽合同案",
        color: .purple,
        caseNumber: "(2026)苏05民初308号",
        court: "苏州市虎丘区人民法院"
    )
    let existingHearingNode = Node(
        title: "一审开庭",
        projectID: caseHearing.id,
        kind: .milestone,
        status: .notStarted,
        start: makeDate(2026, 12, 20, 9, 0),
        end: makeDate(2026, 12, 20, 9, 0),
        includesTime: true,
        deadlineKind: .statutory
    )
    let storeFile2 = JSONFileStore(fileURL: dir2.appendingPathComponent("data.json"))
    try? storeFile2.save(AppData(projects: [caseHearing], nodes: [existingHearingNode]))

    let noticeURL = dir2.appendingPathComponent("延期开庭通知.txt")
    try? "延期开庭通知书：（2026）苏05民初308号，原定一审开庭时间变更为2026-12-28 09:30。".write(
        to: noticeURL,
        atomically: true,
        encoding: .utf8
    )

    let rescheduleWireJSON = """
    {
      "items": [
        {
          "title": "开庭改期通知",
          "documentKind": "courtSummons",
          "recommendedIntent": "createOrUpdateCaseAndNodes",
          "confidence": "high",
          "caseNumber": "(2026)苏05民初308号",
          "nodes": [
            {
              "title": "一审开庭",
              "kind": "milestone",
              "status": "notStarted",
              "endDateISO": "2026-12-28 09:30",
              "includesTime": true,
              "deadlineKind": "statutory",
              "notes": "法院通知延期改期至2026年12月28日09:30"
            }
          ]
        }
      ]
    }
    """
    let transport2 = MockAIHTTPTransport { _, _ in
        (200, makeOpenAIJSONResponse(rescheduleWireJSON))
    }
    let appStore2 = AppStore(
        store: storeFile2,
        useSeedOnly: false,
        aiProfileStore: makeTestEndpointStore(at: dir2),
        aiTransport: transport2,
        nowProvider: { now1 }
    )
    let controller2 = appStore2.aiController!
    runMainActorAsync {
        await controller2.ingestFiles(urls: [noticeURL])
    }

    let rescheduleProposal = controller2.proposals.first
    let strategyMatchedOK: Bool = {
        guard let p = rescheduleProposal,
              case .existingCase(let pid) = p.targetChoice,
              pid == caseHearing.id,
              let nodeItem = p.proposedNodes.first,
              case .rescheduleExisting(let targetID, _, _) = nodeItem.mutationStrategy else {
            return false
        }
        return targetID == existingHearingNode.id && p.selectedIntent == .rescheduleExistingNode
    }()

    let commit2 = controller2.commitApprovedProposals()
    let commit2OK: Bool = {
        guard case .success(let report) = commit2 else { return false }
        let nodes = appStore2.data.nodes.filter { $0.projectID == caseHearing.id }
        guard nodes.count == 1, let updated = nodes.first else { return false }
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: updated.end)
        let dateUpdated = comps.year == 2026 && comps.month == 12 && comps.day == 28 && comps.hour == 9 && comps.minute == 30
        let attOK = updated.attachments.count == 1
            && updated.attachments.first?.originalFileName == "延期开庭通知.txt"
        return report.rescheduledNodeIDs == [existingHearingNode.id]
            && report.createdNodeIDs.isEmpty
            && dateUpdated
            && attOK
    }()

    check("50.2 Class 3：延期开庭通知自动匹配既有节点改期策略（不重复新建）、更新截止时分并挂接通知原件",
          strategyMatchedOK && commit2OK)

    // -------------------------------------------------------------------------
    // 50.3 Class 4: Cross-Document Statutory Anchor Synthesis (Judgment + EMS)
    // -------------------------------------------------------------------------
    let dir3 = s50Dir.appendingPathComponent("case3-statutory", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir3, withIntermediateDirectories: true)

    let caseAppeal = Project(
        name: "宏远建设工程施工合同案",
        color: .teal,
        caseNumber: "(2026)苏05民初512号",
        court: "苏州市姑苏区人民法院"
    )
    let storeFile3 = JSONFileStore(fileURL: dir3.appendingPathComponent("data.json"))
    try? storeFile3.save(AppData(projects: [caseAppeal], nodes: []))

    let judgmentPDFURL = dir3.appendingPathComponent("民事判决书-512号.pdf")
    let judgmentPDFData = makeTextPDFPageData(pages: [
        "苏州市姑苏区人民法院民事判决书\n案号：（2026）苏05民初512号\n判决如下：如不服本判决，可在判决书送达之日起十五日内向本院递交上诉状。",
    ])
    try? judgmentPDFData.write(to: judgmentPDFURL)

    let emsPNGURL = dir3.appendingPathComponent("EMS送达回证截图.png")
    let emsPNGData = makeSyntheticPNGData(lines: [
        "EMS 司法专邮送达回证",
        "案号：(2026)苏05民初512号",
        "签收日期：2026-12-05",
    ])
    try? emsPNGData.write(to: emsPNGURL)

    let judgmentWireJSON = """
    {
      "items": [
        {
          "title": "一审判决上诉期限",
          "documentKind": "courtRulingOrJudgment",
          "recommendedIntent": "createOrUpdateCaseAndNodes",
          "confidence": "high",
          "caseNumber": "(2026)苏05民初512号",
          "nodes": [
            {
              "title": "判决上诉期届满",
              "kind": "milestone",
              "status": "notStarted",
              "endDateISO": "2026-12-18",
              "deadlineKind": "statutory",
              "statutoryTrigger": {
                "triggerEvent": "民事判决书送达",
                "anchorDateISO": null,
                "periodDays": 15,
                "excludeAnchorDay": true,
                "rollWeekendEndToWorkday": true,
                "statutoryBasis": "《民事诉讼法》第171条"
              }
            }
          ]
        }
      ]
    }
    """
    let emsWireJSON = """
    {
      "items": [
        {
          "title": "EMS 送达回证",
          "documentKind": "deliveryReceipt",
          "recommendedIntent": "attachArchiveOnly",
          "confidence": "high",
          "caseNumber": "(2026)苏05民初512号",
          "deliveryDateISO": "2026-12-05",
          "deliveryDateLabel": "EMS 邮寄送达签收日"
        }
      ]
    }
    """
    let transport3 = MockAIHTTPTransport { request, _ in
        let body = request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
        if body.contains("EMS送达回证截图.png") {
            return (200, makeOpenAIJSONResponse(emsWireJSON))
        }
        return (200, makeOpenAIJSONResponse(judgmentWireJSON))
    }
    let appStore3 = AppStore(
        store: storeFile3,
        useSeedOnly: false,
        aiProfileStore: makeTestEndpointStore(at: dir3),
        aiTransport: transport3,
        nowProvider: { now1 }
    )
    let controller3 = appStore3.aiController!

    // Step 1: 单独导入判决书（缺少送达基准日）必须阻断入库且绝不采信模型臆造的 2026-12-18
    runMainActorAsync {
        await controller3.ingestFiles(urls: [judgmentPDFURL])
    }
    let judgmentMissingAnchorOK = controller3.proposals.count == 1
        && controller3.proposals[0].hasMissingStatutoryAnchor == true
        && controller3.proposals[0].proposedNodes.first?.end == nil
    let blockedMissingAnchorOK: Bool = {
        if case .failure(.missingStatutoryAnchors(let titles)) = controller3.commitApprovedProposals() {
            return titles.contains("判决上诉期届满")
        }
        return false
    }()

    // Step 2: 导入 EMS 送达回证截图（2026-12-05 签收 -> +15 天 = 2026-12-20 周日 -> 顺延周一 2026-12-21）
    runMainActorAsync {
        await controller3.ingestFiles(urls: [emsPNGURL])
    }
    let judgmentAfterSynthesis = controller3.proposals.first { $0.documentKind == .courtRulingOrJudgment }
    let appealNodeDraft = judgmentAfterSynthesis?.proposedNodes.first
    let synthesizedDateOK: Bool = {
        guard let end = appealNodeDraft?.end else { return false }
        let comps = calendar.dateComponents([.year, .month, .day], from: end)
        return comps.year == 2026 && comps.month == 12 && comps.day == 21
    }()
    let synthesisResolvedOK = judgmentAfterSynthesis?.hasMissingStatutoryAnchor == false
        && (appealNodeDraft?.dateAnchorCandidates.contains(where: { $0.isRecommended && $0.sourceDocumentName.contains("EMS") }) ?? false)
        && synthesizedDateOK
        && (appealNodeDraft?.reminders.count == 4)
        && (appealNodeDraft?.reminders.filter { $0.urgency == .alarm }.count == 2)

    let commit3 = controller3.commitApprovedProposals()
    let commit3OK: Bool = {
        guard case .success = commit3 else { return false }
        guard let appealNode = appStore3.data.nodes.first(where: { $0.title == "判决上诉期届满" }) else {
            return false
        }
        let comps = calendar.dateComponents([.year, .month, .day], from: appealNode.end)
        return appealNode.deadlineKind == .statutory
            && comps.year == 2026 && comps.month == 12 && comps.day == 21
            && appealNode.reminders.count == 4
            && !appealNode.attachments.isEmpty
    }()

    check("50.3 Class 4：缺送达日判决书阻断入库（拒绝 LLM 心算）→ 跨文档合成 EMS 送达日（12-05+15日逢周日顺延至12-21）与四级闹钟提醒",
          judgmentMissingAnchorOK && blockedMissingAnchorOK && synthesisResolvedOK && commit3OK)

    // -------------------------------------------------------------------------
    // 50.4 Class 5: Cross-Doc Amount Conflict + Relative Fuzzy Time ("下周三")
    // -------------------------------------------------------------------------
    let dir4 = s50Dir.appendingPathComponent("case4-conflict", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir4, withIntermediateDirectories: true)

    // 2026-12-22 为周二，下周三确定为 2026-12-30
    let tuesdayNow = makeDate(2026, 12, 22, 11, 0)
    let huashengPerson = Person(name: "华盛建工有限公司", kind: .legalEntity)
    let caseConflict = Project(
        name: "华盛建工设备采购结算案",
        color: .green,
        caseNumber: "(2026)苏05民初888号",
        parties: [PartyReference(personId: huashengPerson.id, role: .defendant, side: .opposing)],
        financials: CaseFinancials(claimAmount: 120_000, direction: .receivable, fulfilledAmount: 0)
    )
    let storeFile4 = JSONFileStore(fileURL: dir4.appendingPathComponent("data.json"))
    try? storeFile4.save(AppData(projects: [caseConflict], nodes: [], persons: [huashengPerson]))

    let invoiceFileURL = dir4.appendingPathComponent("增值税发票-12万.txt")
    try? "增值税专用发票 发票号码：INV-2026-888 案号：（2026）苏05民初888号 购买方：华盛建工有限公司 价税合计：¥120,000.00 开票日期：2026-12-22".write(
        to: invoiceFileURL,
        atomically: true,
        encoding: .utf8
    )

    let invoiceWireJSON = """
    {
      "items": [
        {
          "title": "增值税发票 INV-2026-888",
          "documentKind": "invoiceOrReceipt",
          "recommendedIntent": "recordFulfilledVoucher",
          "confidence": "high",
          "caseNumber": "(2026)苏05民初888号",
          "parties": [{"name": "华盛建工有限公司"}],
          "vouchers": [
            {
              "kind": "invoice",
              "voucherNumber": "INV-2026-888",
              "issueDateISO": "2026-12-22",
              "amount": 120000,
              "direction": "receivable",
              "counterpartyName": "华盛建工有限公司",
              "countsTowardFulfilled": true
            }
          ]
        }
      ]
    }
    """
    let chatWireJSON = """
    {
      "items": [
        {
          "title": "客户付款沟通纪要",
          "documentKind": "chatScreenshot",
          "recommendedIntent": "createPaymentTodoNode",
          "confidence": "high",
          "caseNumber": "(2026)苏05民初888号",
          "parties": [{"name": "华盛建工有限公司"}],
          "nodes": [
            {
              "title": "实付首笔款",
              "kind": "milestone",
              "status": "done",
              "endDateISO": "2026-12-22",
              "amount": 100000,
              "paymentDirection": "receivable"
            },
            {
              "title": "尾款结清待办",
              "kind": "task",
              "status": "notStarted",
              "amount": 20000,
              "paymentDirection": "receivable",
              "relativeDatePhrase": "下周三",
              "notes": "客户承诺下周三结清剩余2万尾款"
            }
          ]
        }
      ]
    }
    """
    let transport4 = MockAIHTTPTransport { request, _ in
        let body = request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
        if body.contains("先付10万") || body.contains("粘贴文本") {
            return (200, makeOpenAIJSONResponse(chatWireJSON))
        }
        return (200, makeOpenAIJSONResponse(invoiceWireJSON))
    }
    let appStore4 = AppStore(
        store: storeFile4,
        useSeedOnly: false,
        aiProfileStore: makeTestEndpointStore(at: dir4),
        aiTransport: transport4,
        nowProvider: { tuesdayNow }
    )
    let controller4 = appStore4.aiController!
    runMainActorAsync {
        await controller4.ingestFiles(urls: [invoiceFileURL])
        await controller4.ingestPastedText("（2026）苏05民初888号 华盛建工有限公司：先付10万，余2万下周三结", suggestedName: "微信付款确认.txt")
    }

    let invoiceProposal4 = controller4.proposals.first { $0.documentKind == .invoiceOrReceipt }
    let conflict4 = invoiceProposal4?.fieldConflicts.first
    let splitOption4 = conflict4?.options.first { ($0.followUpTodoAmount ?? 0) > 0 }
    let conflictGeneratedOK: Bool = {
        guard let inv = invoiceProposal4,
              let conf = conflict4,
              let opt = splitOption4,
              let resolvedDue = opt.resolvedDate else {
            return false
        }
        let comps = calendar.dateComponents([.year, .month, .day], from: resolvedDue)
        return inv.hasUnresolvedDisambiguation
            && conf.options.count == 2
            && abs((opt.resolvedAmount ?? 0) - 100_000) < 0.01
            && abs((opt.followUpTodoAmount ?? 0) - 20_000) < 0.01
            && comps.year == 2026 && comps.month == 12 && comps.day == 30
    }()

    let conflictBlockedBeforeChoiceOK: Bool = {
        if case .failure(.unresolvedDisambiguation) = controller4.commitApprovedProposals() {
            return true
        }
        return false
    }()

    if let inv = invoiceProposal4, let conf = conflict4, let opt = splitOption4 {
        controller4.selectFieldConflictOption(opt.id, conflictID: conf.id, in: inv.id)
    }
    let commit4 = controller4.commitApprovedProposals()
    let commit4OK: Bool = {
        guard case .success = commit4 else { return false }
        let proj = appStore4.data.projects.first { $0.id == caseConflict.id }
        let voucherOK = proj?.vouchers.count == 1
            && abs((proj?.vouchers.first?.amount ?? 0) - 100_000) < 0.01
            && abs((proj?.financials?.fulfilledAmount ?? 0) - 100_000) < 0.01
        let openTodos = appStore4.data.nodes.filter {
            $0.projectID == caseConflict.id && !$0.status.isTerminal && abs(($0.amount ?? 0) - 20_000) < 0.01
        }
        guard openTodos.count == 1, let todo = openTodos.first else { return false }
        let comps = calendar.dateComponents([.year, .month, .day], from: todo.end)
        return voucherOK && comps.year == 2026 && comps.month == 12 && comps.day == 30
    }()

    check("50.4 Class 5：跨文档金额冲突（12万发票 vs 先付10万余2万下周三结）裁决后精确入账10万票据并生成12-30的2万尾款待办",
          conflictGeneratedOK && conflictBlockedBeforeChoiceOK && commit4OK)

    // -------------------------------------------------------------------------
    // 50.5 Idempotency + Dual-Attribution Audit + Undo & Selective Revert + Offline Fallback
    // -------------------------------------------------------------------------
    // 50.5a Re-ingesting identical ERP PNG bytes into appStore1 must skip with 0 new HTTP requests
    let httpCallsBeforeDup = transport1.recordedRequests.count
    runMainActorAsync {
        await controller1.ingestImageData(erpPNG, suggestedName: "重复粘贴的ERP截图.png")
    }
    let skippedDupOK: Bool = {
        guard transport1.recordedRequests.count == httpCallsBeforeDup,
              let lastItem = controller1.sourceItems.last,
              case .skippedDuplicate(let rec) = lastItem.state else {
            return false
        }
        return rec.sourceSHA256 == ContentFingerprint.sha256Hex(erpPNG)
    }()

    // 50.5b Dual-attribution audit entry + integrity verification
    let aiAuditEntry1 = appStore1.auditStore.entries.first { $0.source == .aiDocumentIngest }
    let dualAuditOK = aiAuditEntry1 != nil
        && !(aiAuditEntry1?.actor.displayName.isEmpty ?? true)
        && aiAuditEntry1?.delegatedActor?.displayName == AIRoleBuiltInKind.voucherFinance.label
        && aiAuditEntry1?.delegatedActor?.modelIdentifier == "gpt-4o"
        && appStore1.auditStore.verifyIntegrity().isValid

    // 50.5c Single-step store.undo() cleanly reverts the entire multi-entity AI commit
    appStore1.undo()
    let undoCleanOK = appStore1.data.persons.first(where: { $0.id == suanPerson.id })?.aliases.isEmpty == true
        && appStore1.data.projects.first(where: { $0.id == caseMonitoring.id })?.vouchers.isEmpty == true
        && abs((appStore1.data.projects.first(where: { $0.id == caseMonitoring.id })?.financials?.fulfilledAmount ?? 0) - 150_000) < 0.01
        && appStore1.data.projects.first(where: { $0.id == caseActive.id })?.vouchers.isEmpty == true
        && appStore1.data.nodes.isEmpty
        && appStore1.data.ingestedDocuments.isEmpty

    // 50.5d store.redo() restores commit, then store.revertAuditEntry(entryID) selectively reverts ALL AI entities + clears fingerprint
    appStore1.redo()
    let redoRestoredOK = appStore1.data.persons.first(where: { $0.id == suanPerson.id })?.aliases.contains("苏安集团") == true
        && appStore1.data.projects.first(where: { $0.id == caseMonitoring.id })?.vouchers.count == 1
        && appStore1.data.ingestedDocuments.count == 1

    let revertRes: Result<[String], AuditRevertError> = aiAuditEntry1.map {
        appStore1.revertAuditEntry($0.id, reasonNote: "测试选择性还原 AI 入库")
    } ?? .failure(.missingRevertPayload)
    let selectiveRevertOK: Bool = {
        guard case .success = revertRes else { return false }
        return appStore1.data.persons.first(where: { $0.id == suanPerson.id })?.aliases.isEmpty == true
            && appStore1.data.projects.first(where: { $0.id == caseMonitoring.id })?.vouchers.isEmpty == true
            && abs((appStore1.data.projects.first(where: { $0.id == caseMonitoring.id })?.financials?.fulfilledAmount ?? 0) - 150_000) < 0.01
            && appStore1.data.projects.first(where: { $0.id == caseActive.id })?.vouchers.isEmpty == true
            && appStore1.data.nodes.isEmpty
            && appStore1.data.ingestedDocuments.isEmpty
            && appStore1.auditStore.verifyIntegrity().isValid
    }()

    // 50.5e Offline heuristic fallback mode + AppStore workbench open helper
    let offlineStore = AppStore(useSeedOnly: true, nowProvider: { tuesdayNow })
    offlineStore.openAIWorkbench(lockingProjectID: offlineStore.data.projects.first?.id)
    let workbenchPresentedOK = offlineStore.isAIWorkbenchPresented
        && offlineStore.aiController.lockedProjectID == offlineStore.data.projects.first?.id
    offlineStore.aiController.useOfflineHeuristicOnly = true
    let erpMarkdownTable = """
    | 单据编号 | 对方单位 | 金额 | 日期 | 审批状态 |
    | --- | --- | --- | --- | --- |
    | OA-001 | 华盛建工 | ¥60,000 | 2026-12-20 | 已支付 |
    | OA-002 | 宏远科技 | ¥45,000 | 2026-12-21 | 待审批 |
    """
    runMainActorAsync {
        await offlineStore.aiController.ingestPastedText(erpMarkdownTable, suggestedName: "离线ERP表格.md")
    }
    let offlineFallbackOK = offlineStore.aiController.proposals.count == 2
        && offlineStore.aiController.sourceItems.first?.usedOfflineFallback == true
        && offlineStore.aiController.statusBanner != nil
        && offlineStore.aiController.proposals.allSatisfy { $0.targetChoice == .existingCase(offlineStore.data.projects[0].id) }

    check("50.5 SHA-256 零 Token 重复拦截、双署名加密审计链、一键 Undo/Redo、选择性审计还原（含指纹清理）与离线规则兜底引擎",
          skippedDupOK && dualAuditOK && undoCleanOK && redoRestoredOK && selectiveRevertOK && workbenchPresentedOK && offlineFallbackOK)

    // -------------------------------------------------------------------------
    // 50.6 Follow-up linked strategy, semantic duplicate warning, manual anchor & role rerun
    // -------------------------------------------------------------------------
    let isolatedProject6 = Project(
        name: "独立测试案件-50.6",
        color: .blue,
        caseNumber: "(2026)苏05民初906号",
        vouchers: [
            FinancialVoucher(
                kind: .invoice,
                voucherNumber: "DUP-INV-900",
                issueDate: makeDate(2026, 12, 10),
                amount: 50_000
            ),
        ]
    )
    let existingJudgmentNode6 = Node(
        title: "一审宣判",
        projectID: isolatedProject6.id,
        kind: .milestone,
        status: .done,
        start: makeDate(2026, 12, 1),
        end: makeDate(2026, 12, 1),
        deadlineKind: .planned
    )
    let appData6 = AppData(projects: [isolatedProject6], nodes: [existingJudgmentNode6])

    let appealProposalNode = AIProposedNodeItem(
        title: "二审上诉期届满",
        kind: .milestone,
        deadlineKind: .statutory,
        statutorySpec: StatutoryTriggerSpec(triggerEvent: "判决送达", anchorDate: nil, periodDays: 15)
    )
    let followUpSuggestion = AIEntityResolutionEngine.matchExistingNodes(
        for: appealProposalNode,
        documentText: "判决书上诉期15日",
        targetProjectID: isolatedProject6.id,
        appData: appData6
    )
    let followUpOK: Bool = {
        if case .createFollowUpLinked(let predID, _, let kind) = followUpSuggestion.recommendedStrategy {
            return predID == existingJudgmentNode6.id && kind == .dependency
        }
        return false
    }()

    let dupVoucherProposal = AIExtractionProposal(
        sourceDisplayTitle: "重复发票.pdf",
        documentKind: .invoiceOrReceipt,
        selectedIntent: .recordFulfilledVoucher,
        targetChoice: .existingCase(isolatedProject6.id),
        proposedVouchers: [
            AIProposedVoucherItem(
                kind: .invoice,
                voucherNumber: "DUP-INV-900",
                issueDate: makeDate(2026, 12, 10),
                amount: 50_000
            ),
        ]
    )
    let dupWarning = AIEntityResolutionEngine.detectSemanticDuplicateWarning(
        for: dupVoucherProposal,
        targetProjectID: isolatedProject6.id,
        appData: appData6,
        auditEntries: [],
        calendar: calendar
    )
    let semanticDupOK = dupWarning?.contains("DUP-INV-900") == true

    // Manual statutory anchor + rerunSourceItem with different role + clearCompleted + resetAll
    let rerunCtrl = offlineStore.aiController!
    let firstSourceID = rerunCtrl.sourceItems.first?.id
    let targetRoleID = AIRoleBuiltInKind.caseIntake.fixedProfileID
    if let sid = firstSourceID {
        runMainActorAsync {
            await rerunCtrl.rerunSourceItem(sid, withRoleID: targetRoleID)
        }
    }
    let rerunOK = rerunCtrl.sourceItems.first?.assignedRoleID == targetRoleID
        && rerunCtrl.proposals.allSatisfy { $0.assignedRoleID == targetRoleID }

    var manualProposal = AIExtractionProposal(
        sourceDisplayTitle: "手录基准日测试.pdf",
        documentKind: .courtRulingOrJudgment,
        targetChoice: .existingCase(offlineStore.data.projects[0].id),
        proposedNodes: [appealProposalNode]
    )
    rerunCtrl.proposals.append(manualProposal)
    // 2026-12-04 (周五) + 15 日 = 2026-12-19 (周六) -> 顺延至周一 2026-12-21
    rerunCtrl.setManualStatutoryAnchorDate(
        makeDate(2026, 12, 4),
        nodeItemID: appealProposalNode.id,
        in: manualProposal.id
    )
    manualProposal = rerunCtrl.proposals.first { $0.id == manualProposal.id } ?? manualProposal
    let manualAnchorOK: Bool = {
        guard let end = manualProposal.proposedNodes.first?.end else { return false }
        let comps = calendar.dateComponents([.year, .month, .day], from: end)
        return !manualProposal.hasMissingStatutoryAnchor
            && comps.year == 2026 && comps.month == 12 && comps.day == 21
            && manualProposal.proposedNodes.first?.reminders.count == 4
    }()

    rerunCtrl.clearCompleted()
    let clearCompletedOK = rerunCtrl.sourceItems.isEmpty
    rerunCtrl.resetAll()
    let resetAllOK = rerunCtrl.proposals.isEmpty && rerunCtrl.lockedProjectID == nil && rerunCtrl.statusBanner == nil

    check("50.6 后续依赖节点匹配(.createFollowUpLinked)、语义重复票据告警、手动基准日重算、换角色重跑与队列清理",
          followUpOK && semanticDupOK && rerunOK && manualAnchorOK && clearCompletedOK && resetAllOK)

    // -------------------------------------------------------------------------
    // 50.7 Role allowedEntityTypes, Standard Ledger 0-Token Fast Path,
    //      OCR Quote Bounding-Box Grounding, Reasoning Budget & Reversible Conflict
    // -------------------------------------------------------------------------
    let dir7 = s50Dir.appendingPathComponent("case7-polish", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir7, withIntermediateDirectories: true)
    let now7 = makeDate(2026, 12, 22, 11, 0)

    let naturalClient7 = Person(name: "王建国", kind: .natural, phone: "13912345678")
    let seedProject7 = Project(
        name: "王建国买卖合同纠纷",
        color: .blue,
        caseNumber: "(2026)苏05民初707号",
        parties: [PartyReference(personId: naturalClient7.id, role: .plaintiff, side: .ours)],
        court: "苏州市姑苏区人民法院"
    )
    let seedData7 = AppData(projects: [seedProject7], nodes: [], persons: [naturalClient7])
    let storeFile7 = JSONFileStore(fileURL: dir7.appendingPathComponent("data.json"))
    try? storeFile7.save(seedData7)

    // 50.7a AIRoleProfile.allowedEntityTypes enforcement (.node removed -> strips proposedNodes; .project removed -> strips proposedProject)
    let roleScopeWireJSON = """
    {
      "items": [
        {
          "title": "权限裁切测试传票.txt",
          "documentKind": "courtSummons",
          "recommendedIntent": "createOrUpdateCaseAndNodes",
          "confidence": "high",
          "caseNumber": "(2026)苏05民初707号",
          "caseName": "王建国买卖合同纠纷",
          "parties": [{"name": "新陌生当事人甲", "role": "defendant", "side": "opposing"}],
          "nodes": [
            {"title": "应被权限过滤的开庭节点", "kind": "milestone", "endDateISO": "2026-12-28", "deadlineKind": "statutory"}
          ],
          "vouchers": [
            {"kind": "invoice", "voucherNumber": "INV-707", "issueDateISO": "2026-12-20", "amount": 8000, "direction": "receivable", "countsTowardFulfilled": true}
          ]
        }
      ]
    }
    """
    let roleScopeTransport = MockAIHTTPTransport { request, idx in
        let body = request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
        if idx == 0 && body.contains(#""reasoning_effort":"medium""#) {
            return (400, Data(#"{"error":{"message":"Unknown parameter: 'reasoning_effort'"}}"#.utf8))
        }
        return (200, makeOpenAIJSONResponse(roleScopeWireJSON))
    }
    let ps7 = makeTestEndpointStore(at: dir7)
    if var ep7 = ps7.activeEndpoint {
        ep7.privacyMode = .cloudRedactedPII
        ps7.updateEndpoint(ep7)
    }
    let noNodeRole = AIRoleProfile(
        name: "无节点写入权限角色",
        roleTitle: "仅核验票据",
        systemPrompt: "测试角色",
        allowedEntityTypes: [.project],
        defaultReasoningBudget: .medium,
        isEnabled: true
    )
    ps7.upsertRoleProfile(noNodeRole)
    ps7.autoRouteRoles = false
    ps7.selectedRoleID = noNodeRole.id

    let store7 = AppStore(
        store: storeFile7,
        useSeedOnly: false,
        aiProfileStore: ps7,
        aiTransport: roleScopeTransport,
        nowProvider: { now7 }
    )
    let ctrl7 = AIIngestionController(
        store: store7,
        profileStore: ps7,
        transport: roleScopeTransport,
        capturesDirectoryURL: dir7.appendingPathComponent("captures", isDirectory: true),
        nowProvider: { now7 },
        calendar: calendar
    )
    runMainActorAsync {
        await ctrl7.ingestPastedText(
            "案号(2026)苏05民初707号，当事人王建国，联系电话13912345678，开庭时间2026-12-28。",
            suggestedName: "权限与脱敏测试.txt"
        )
    }
    let wireReq0 = roleScopeTransport.recordedRequests.first?.bodyString ?? ""
    let wireReq1 = roleScopeTransport.recordedRequests.dropFirst().first?.bodyString ?? ""
    let reasoning400RetryOK = roleScopeTransport.recordedRequests.count == 2
        && wireReq0.contains(#""reasoning_effort":"medium""#)
        && !wireReq1.contains("reasoning_effort")
    let workspacePIIRedactOK = !wireReq0.contains("王建国")
        && !wireReq0.contains("13912345678")
    let nodeStrippedOK = ctrl7.proposals.count == 1
        && ctrl7.proposals[0].proposedNodes.isEmpty
        && ctrl7.proposals[0].proposedLinks.isEmpty

    // Also verify .person disallowed blocks creating brand-new Person on commit
    let commitRes7 = ctrl7.commitApprovedProposals()
    let noNewPersonCreatedOK: Bool = {
        if case .success(let rep) = commitRes7 {
            return rep.createdPersonIDs.isEmpty
                && !store7.data.persons.contains(where: { $0.name == "新陌生当事人甲" })
        }
        return false
    }()

    // Verify .project disallowed strips proposedProject and avoids .createNewCase
    let noProjectRole = AIRoleProfile(
        name: "禁止新建案件角色",
        roleTitle: "仅追加节点",
        systemPrompt: "测试角色",
        allowedEntityTypes: [.node],
        defaultReasoningBudget: .none,
        isEnabled: true
    )
    ps7.upsertRoleProfile(noProjectRole)
    ps7.selectedRoleID = noProjectRole.id
    let noProjectTransport = MockAIHTTPTransport { _, _ in
        let wire = #"{"items":[{"title":"陌生新案文书.txt","documentKind":"generalNotice","caseName":"全新案件名称","nodes":[{"title":"跟进节点","endDateISO":"2026-12-29"}]}]}"#
        return (200, makeOpenAIJSONResponse(wire))
    }
    let ctrlNoProj = AIIngestionController(
        store: store7,
        profileStore: ps7,
        transport: noProjectTransport,
        capturesDirectoryURL: dir7.appendingPathComponent("captures-noproj", isDirectory: true),
        nowProvider: { now7 },
        calendar: calendar
    )
    runMainActorAsync {
        await ctrlNoProj.ingestPastedText("全新案件通知：2026-12-29 跟进。", suggestedName: "陌生新案文书.txt")
    }
    let projectStrippedOK = ctrlNoProj.proposals.count == 1
        && ctrlNoProj.proposals[0].proposedProject == nil
        && ctrlNoProj.proposals[0].targetChoice == .needsUserSelection

    // 50.7b Standard 16-column Ledger .xlsx -> 0 HTTP transport calls (zero-token fast path)
    let standardLedgerBytes7 = CaseLedgerCodec.exportXLSX(data: seedData7)
    let standardLedgerURL7 = dir7.appendingPathComponent("standard-ledger-50.7.xlsx")
    try? standardLedgerBytes7.write(to: standardLedgerURL7)

    let zeroCallTransport = MockAIHTTPTransport { _, _ in
        return (500, Data(#"{"error":"should never be called on standard ledger fast path"}"#.utf8))
    }
    let psFast = makeTestEndpointStore(at: dir7.appendingPathComponent("fast-profiles", isDirectory: true))
    try? FileManager.default.createDirectory(at: dir7.appendingPathComponent("fast-profiles", isDirectory: true), withIntermediateDirectories: true)
    let ctrlFast = AIIngestionController(
        store: store7,
        profileStore: psFast,
        transport: zeroCallTransport,
        capturesDirectoryURL: dir7.appendingPathComponent("captures-fast", isDirectory: true),
        nowProvider: { now7 },
        calendar: calendar
    )
    runMainActorAsync {
        await ctrlFast.ingestFiles(urls: [standardLedgerURL7])
    }
    let standardLedgerFastPathOK = zeroCallTransport.recordedRequests.isEmpty
        && ctrlFast.sourceItems.first?.prepared?.isStandardLedgerFastPath == true
        && ctrlFast.totalTokenUsage.totalTokens == 0
        && ctrlFast.proposals.count >= 1
        && (ctrlFast.statusBanner?.contains("快通道") == true)

    // 50.7c makeGrounding resolves text quote against PreparedDocumentPage.ocrRegions -> boundingBox != nil
    let expectedOCRBox = CGRectCodable(x: 0.12, y: 0.34, width: 0.45, height: 0.05)
    let ocrPreparedDoc = PreparedIngestDocument(
        sourceFileName: "开庭传票扫描件.png",
        contentSHA256: ContentFingerprint.sha256Hex(Data("ocr-grounding-50.7".utf8)),
        mimeOrUTType: "public.png",
        detectedKindHint: .courtSummons,
        pages: [
            PreparedDocumentPage(pageNumber: 1, reconstructedText: "封面页", ocrRegions: []),
            PreparedDocumentPage(
                pageNumber: 2,
                reconstructedText: "开庭时间：2026-12-28 09:30",
                ocrRegions: [
                    OCRTextRegion(
                        text: "开庭时间：2026-12-28 09:30",
                        confidence: 0.98,
                        topLeftBoundingBox: expectedOCRBox
                    ),
                ]
            ),
        ]
    )
    let groundedSpan = ctrlFast.makeGrounding(
        sourceID: UUID(),
        prepared: ocrPreparedDoc,
        pageRef: nil,
        quote: "2026-12-28 09:30",
        confidence: "high"
    )
    let ocrGroundingOK = groundedSpan?.boundingBox == expectedOCRBox
        && groundedSpan?.pageOrRegionRef == "第 2 页"

    // 50.7d Ollama reasoningBudget == .none sends "think":false + reversible selectFieldConflictOption
    let ollamaThinkTransport = MockAIHTTPTransport { _, _ in
        return (200, Data(#"{"message":{"role":"assistant","content":"{\"caseNumber\":\"(2026)苏05民初707号\",\"summary\":\"极速关闭思考\"}"},"prompt_eval_count":40,"eval_count":15}"#.utf8))
    }
    let ollamaEndpoint7 = AIProviderEndpointConfig(
        name: "Ollama Fast",
        baseURL: "http://127.0.0.1:11434",
        protocolKind: .ollamaNative,
        selectedModel: "qwen3:8b",
        privacyMode: .localOffline,
        reasoningBudget: .none
    )
    let ollamaToolRuntime7 = AILocalToolRuntime(documents: [ocrPreparedDoc], appData: seedData7)
    let ollamaThinkResult = try? runAsyncSync {
        try await AIProviderClient(transport: ollamaThinkTransport).extractRawPayload(
            endpoint: ollamaEndpoint7,
            apiKey: nil,
            role: AIRoleProfile.builtInPresets[0],
            documents: [ocrPreparedDoc],
            initialContext: "测试关闭思考",
            responseSchemaDescription: #"{"caseNumber":string,"summary":string}"#,
            toolRuntime: ollamaToolRuntime7,
            payloadType: MockExtractedCasePayload.self,
            reasoningBudget: .none
        )
    }.get()
    let ollamaThinkWire = ollamaThinkTransport.recordedRequests.first?.bodyString ?? ""
    let ollamaThinkFalseOK = ollamaThinkResult?.payload.summary == "极速关闭思考"
        && ollamaThinkWire.contains(#""think":false"#)

    // Reversible selectFieldConflictOption: split -> full -> split restores remainder node selection
    let revSplitOpt = AIFieldConflictOption(label: "实付10万+尾款2万", resolvedAmount: 100_000, followUpTodoAmount: 20_000)
    let revFullOpt = AIFieldConflictOption(label: "全额12万", resolvedAmount: 120_000, followUpTodoAmount: nil)
    let revConflict = AIFieldConflict(fieldTitle: "核销金额冲突", reason: "差额2万", options: [revSplitOpt, revFullOpt], selectedOptionID: nil)
    let revInvoiceProp = AIExtractionProposal(
        sourceDisplayTitle: "发票-rev.pdf",
        documentKind: .invoiceOrReceipt,
        selectedIntent: .recordFulfilledVoucher,
        targetChoice: .existingCase(seedProject7.id),
        proposedVouchers: [AIProposedVoucherItem(kind: .invoice, amount: 120_000)],
        fieldConflicts: [revConflict]
    )
    let revPaidDoneNode = AIProposedNodeItem(title: "已付10万", status: .done, amount: 100_000)
    let revRemNode = AIProposedNodeItem(title: "尾款2万待办", status: .notStarted, amount: 20_000)
    let revChatProp = AIExtractionProposal(
        sourceDisplayTitle: "聊天-rev.png",
        documentKind: .chatScreenshot,
        selectedIntent: .createPaymentTodoNode,
        targetChoice: .existingCase(seedProject7.id),
        proposedNodes: [revPaidDoneNode, revRemNode]
    )
    ctrlFast.resetAll()
    ctrlFast.proposals = [revInvoiceProp, revChatProp]
    let unresolvedInitOK = revConflict.selectedOptionID == nil && !revConflict.isResolved
    ctrlFast.selectFieldConflictOption(revSplitOpt.id, conflictID: revConflict.id, in: revInvoiceProp.id)
    let afterSplitChat = ctrlFast.proposals.first { $0.id == revChatProp.id }
    let afterSplitOK = afterSplitChat?.proposedNodes.first(where: { $0.id == revPaidDoneNode.id })?.isSelected == false
        && afterSplitChat?.proposedNodes.first(where: { $0.id == revRemNode.id })?.isSelected == true
    ctrlFast.selectFieldConflictOption(revFullOpt.id, conflictID: revConflict.id, in: revInvoiceProp.id)
    let afterFullChat = ctrlFast.proposals.first { $0.id == revChatProp.id }
    let afterFullOK = afterFullChat?.proposedNodes.first(where: { $0.id == revPaidDoneNode.id })?.isSelected == true
        && afterFullChat?.proposedNodes.first(where: { $0.id == revRemNode.id })?.isSelected == false
    ctrlFast.selectFieldConflictOption(revSplitOpt.id, conflictID: revConflict.id, in: revInvoiceProp.id)
    let afterBackSplitChat = ctrlFast.proposals.first { $0.id == revChatProp.id }
    let reversibleConflictOK = unresolvedInitOK && afterSplitOK && afterFullOK
        && afterBackSplitChat?.proposedNodes.first(where: { $0.id == revPaidDoneNode.id })?.isSelected == false
        && afterBackSplitChat?.proposedNodes.first(where: { $0.id == revRemNode.id })?.isSelected == true

    check("50.7 角色权限实体裁切(allowedEntityTypes)、标准16列台账零Token快通道、OCR原文框定锚点、思考预算(Ollama think:false / OpenAI 400降级)、工作区敏感词脱敏与冲突裁决可逆切换",
          reasoning400RetryOK && workspacePIIRedactOK && nodeStrippedOK && noNewPersonCreatedOK && projectStrippedOK && standardLedgerFastPathOK && ocrGroundingOK && ollamaThinkFalseOK && reversibleConflictOK)

    // 50.8 全应用文本拖放 UUID 防误劫持校验与快速文本直入 (ingestDirectText)
    let proj8 = Project(name: "苏州机电买卖合同纠纷", color: .blue, caseNumber: "(2026)苏0506民初808号")
    let dir8 = tmp.appendingPathComponent("ai-drop-50.8", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir8, withIntermediateDirectories: true)
    let store8 = AppStore(
        store: JSONFileStore(fileURL: dir8.appendingPathComponent("store8.json")),
        useSeedOnly: true,
        initialDataOverride: AppData(projects: [proj8], nodes: [])
    )
    store8.aiController.useOfflineHeuristicOnly = true
    let existingIDs8 = Set(store8.data.projects.map(\.id))

    let dropTypesOK = AppStore.aiAcceptedDropTypes.contains(.fileURL)
        && AppStore.aiAcceptedDropTypes.contains(.pdf)
        && AppStore.aiAcceptedDropTypes.contains(.image)
        && AppStore.aiAcceptedDropTypes.contains(.utf8PlainText)
        && AppStore.aiAcceptedDropTypes.contains(.plainText)
        && AppStore.aiAcceptedDropTypes.contains(.text)

    let guardRejectsBlank = AppStore.sanitizedDraggedTextForAI("   \n\t  ", existingProjectIDs: existingIDs8) == nil
    let guardRejectsFileURL = AppStore.sanitizedDraggedTextForAI("file:///Users/test/demo.pdf", existingProjectIDs: existingIDs8) == nil
    let guardRejectsExistingUUID = AppStore.sanitizedDraggedTextForAI("  \(proj8.id.uuidString)\n", existingProjectIDs: existingIDs8) == nil
    let erpWeChatText = "【微信同步】案号(2026)苏0506民初808号 苏州机电买卖合同纠纷，开庭时间 2026-12-29 14:00，被告已转账 80000 元，尚欠尾款 20000 元。"
    let guardAcceptsRealText = AppStore.sanitizedDraggedTextForAI("  \(erpWeChatText)  ", existingProjectIDs: existingIDs8) == erpWeChatText

    let directRejectsUUID = store8.ingestDirectText(proj8.id.uuidString) == false
        && store8.isAIWorkbenchPresented == false
        && store8.aiController.sourceItems.isEmpty

    let directAcceptsText = store8.ingestDirectText(erpWeChatText, lockingProjectID: proj8.id) == true
        && store8.isAIWorkbenchPresented == true
        && store8.aiController.lockedProjectID == proj8.id

    // Drain the spawned MainActor task so offline heuristic completes deterministically
    runMainActorAsync {
        for _ in 0..<40 {
            if !store8.aiController.sourceItems.isEmpty && !store8.aiController.isProcessing {
                break
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
    }
    let directIngestedOK = store8.aiController.sourceItems.count == 1
        && store8.aiController.sourceItems.first?.pastedRawText == erpWeChatText

    check("50.8 全应用 AI 文本拖放防侧栏案件 UUID 劫持与快速直输识别 (ingestDirectText)",
          dropTypesOK && guardRejectsBlank && guardRejectsFileURL && guardRejectsExistingUUID && guardAcceptsRealText && directRejectsUUID && directAcceptsText && directIngestedOK)
}

MainActor.assumeIsolated {
    runStoreChecks()
}
