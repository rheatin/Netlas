import Foundation
import SwiftUI

// MARK: - Deterministic Stress Dataset (3 Years / 40 Cases / 300 Nodes / ~110 Links)

struct StressFixture {
    let data: AppData
    let now: Date
    let hubProjectID: UUID
    let hubJudgmentNodeID: UUID
    let chain2023ProjectID: UUID
    let chain2023Docket: String
    let chain2023NodeID: UUID
    let chain2026NodeID: UUID
    let chainDistinctLinkNote: String
    let isolatedArchivedProjectID: UUID
    let isolatedActiveProjectID: UUID
}

func makeUUID(group: UInt32, index: UInt32) -> UUID {
    let hex = String(format: "%08X-0000-4000-8000-%012X", group, UInt64(index))
    return UUID(uuidString: hex)!
}

func makeDate(_ year: Int, _ month: Int, _ day: Int, hour: Int = 10, minute: Int = 0) -> Date {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone.current
    var c = DateComponents()
    c.year = year
    c.month = month
    c.day = day
    c.hour = hour
    c.minute = minute
    return cal.date(from: c) ?? Date()
}

func makeStressData() -> StressFixture {
    let now = makeDate(2026, 12, 6, hour: 12, minute: 0)

    let courts = [
        "北京市朝阳区人民法院",
        "北京市海淀区人民法院",
        "北京市第三中级人民法院",
        "上海市浦东新区人民法院",
        "深圳市南山区人民法院",
        "北京仲裁委员会",
        "杭州市中级人民法院",
        "广州互联网法院",
    ]
    let clients = [
        "华盛建工集团",
        "鼎泰实业有限公司",
        "星河科技有限公司",
        "锦绣置业集团",
        "远洋物流股份",
        "宏图新材料有限公司",
        "明德医疗科技",
        "北辰能源集团",
    ]
    let disputeTypes = [
        "建设工程施工合同纠纷",
        "担保追偿权纠纷",
        "股权转让仲裁案",
        "金融借款合同纠纷",
        "财产保全执行异议案",
        "商业地产租赁违约案",
        "买卖合同货款追索案",
        "知识产权侵权纠纷",
    ]
    let nodeTemplates: [(title: String, kind: NodeKind, deadline: DeadlineKind)] = [
        ("诉前财产保全与立案", .phase, .planned),
        ("提交起诉状与证据目录", .task, .statutory),
        ("一审举证期限截止", .task, .statutory),
        ("庭前证据交换与质证", .task, .planned),
        ("一审开庭审理", .milestone, .statutory),
        ("签收一审判决书", .milestone, .planned),
        ("强制执行申请与查控", .task, .statutory),
        ("财产保全续封红线", .milestone, .statutory),
    ]
    let colors = ProjectColor.presets

    var projects: [Project] = []
    var nodes: [Node] = []
    var links: [NodeLink] = []
    var projectNodeIDs: [[UUID]] = [] // projectIndex -> [nodeID]

    // 案件规划（共 40 件：0..19 归档 2023-2025，20..39 活跃 2026）：
    // - 0: 2023 归档 4-hop 链起点（主合同）
    // - 1: 2024 归档 4-hop 链第二环（保全）
    // - 2: 2025 归档 4-hop 链第三环（判决）
    // - 3: 2024 归档高扇出 Hub 主案（hubProjectID，节点 5 为 hubJudgmentNodeID）
    // - 4..9: 2024-2025 归档关联案件（部分接 Hub，部分接客户集群）
    // - 10..15: 2023-2025 归档普通案件（含客户集群归档件）
    // - 16..19: 2023-2025 归档孤立案件（0 连线）
    // - 20: 2026 活跃 4-hop 链终点（执行案）
    // - 21..28: 2026 活跃 Hub 下游执行/追偿/证据复用案件
    // - 29..34: 2026 活跃客户集群与跨案联动案件
    // - 35: 2026 活跃普通案件
    // - 36..39: 2026 活跃孤立案件（0 连线）

    let chain2023Docket = "(2023)京0105民初03018号"
    let chainDistinctLinkNote = "依据2023年主合同仲裁条款延续查封顺位"

    var nextNodeOrdinal: UInt32 = 1
    var nextLinkOrdinal: UInt32 = 1

    func addLink(
        from: UUID,
        to: UUID,
        kind: LinkKind,
        note: String,
        notify: Bool = false
    ) {
        links.append(NodeLink(
            id: makeUUID(group: 0x3000, index: nextLinkOrdinal),
            sourceNodeID: from,
            targetNodeID: to,
            kind: kind,
            note: note,
            notifyOnSourceDone: notify
        ))
        nextLinkOrdinal += 1
    }

    for pIdx in 0..<40 {
        let pID = makeUUID(group: 0x1000, index: UInt32(pIdx + 1))
        let isArchived = pIdx < 20
        let year: Int
        let baseMonth: Int
        if pIdx == 0 {
            year = 2023; baseMonth = 6
        } else if pIdx == 1 || pIdx == 3 {
            year = 2024; baseMonth = 4
        } else if pIdx == 2 {
            year = 2025; baseMonth = 5
        } else if isArchived {
            let years = [2023, 2024, 2025]
            year = years[pIdx % 3]
            baseMonth = 2 + (pIdx * 3) % 8
        } else {
            year = 2026
            baseMonth = 1 + (pIdx - 20) % 10
        }

        let court = courts[pIdx % courts.count]
        let client: String
        if pIdx == 3 || (pIdx >= 21 && pIdx <= 26) {
            client = "华盛建工集团"
        } else if (pIdx >= 10 && pIdx <= 12) || (pIdx >= 29 && pIdx <= 31) {
            client = "锦绣置业集团"
        } else {
            client = clients[pIdx % clients.count]
        }

        let caseName: String
        let caseNumber: String
        switch pIdx {
        case 0:
            caseName = "华盛2023主合同履约争议案"
            caseNumber = chain2023Docket
        case 1:
            caseName = "华盛2024诉前财产保全案"
            caseNumber = "(2024)京0105财保01422号"
        case 2:
            caseName = "华盛2025工程款一审判决案"
            caseNumber = "(2025)京0105民初09174号"
        case 3:
            caseName = "华盛2024建设工程生效主案"
            caseNumber = "(2024)京0108民初11806号"
        case 20:
            caseName = "华盛2026联动强制执行案"
            caseNumber = "(2026)京0105执08831号"
        default:
            let dispute = disputeTypes[pIdx % disputeTypes.count]
            caseName = "\(client.prefix(4))\(year)\(dispute)#\(pIdx + 1)"
            caseNumber = String(format: "(%d)京01%02d民初%05d号", year, (pIdx % 8) + 1, 10000 + pIdx * 137)
        }

        projects.append(Project(
            id: pID,
            name: caseName,
            color: colors[pIdx % colors.count],
            caseNumber: caseNumber,
            clientName: client,
            court: court,
            isArchived: isArchived
        ))

        // 前 20 个案件各 7 节点，后 20 个案件各 8 节点 -> 总计恰好 300 节点
        let nodeCount = pIdx < 20 ? 7 : 8
        var idsForProject: [UUID] = []
        idsForProject.reserveCapacity(nodeCount)

        for nIdx in 0..<nodeCount {
            let nID = makeUUID(group: 0x2000, index: nextNodeOrdinal)
            nextNodeOrdinal += 1
            idsForProject.append(nID)

            let tpl = nodeTemplates[nIdx % nodeTemplates.count]
            let startMonth = min(12, baseMonth + nIdx / 2)
            let startDay = min(25, 2 + (nIdx * 4) % 22)
            let startDate = makeDate(year, startMonth, startDay)
            let endDate = makeDate(year, startMonth, min(28, startDay + 3))

            let status: NodeStatus
            if isArchived {
                status = .done
            } else if nIdx <= 2 {
                status = .done
            } else if nIdx <= 4 {
                status = .inProgress
            } else if nIdx == 5 {
                status = .waiting
            } else {
                status = .notStarted
            }

            var title = tpl.title
            if pIdx == 0 && nIdx == 5 { title = "2023主合同效力确认裁决" }
            if pIdx == 1 && nIdx == 2 { title = "2024不动产首封裁定送达" }
            if pIdx == 2 && nIdx == 5 { title = "2025一审判决债权确认" }
            if pIdx == 3 && nIdx == 5 { title = "2024主案生效判决书（枢纽）" }
            if pIdx == 20 && nIdx == 6 { title = "2026查封商铺拍卖分配执行" }
            if pIdx == 20 && nIdx == 7 { title = "执行异议之诉应对预案" }

            let parentID: UUID? = (pIdx == 20 && nIdx == 7) ? idsForProject[6] : nil

            nodes.append(Node(
                id: nID,
                title: title,
                projectID: pID,
                kind: parentID != nil ? .branch : tpl.kind,
                status: status,
                start: startDate,
                end: endDate,
                includesTime: tpl.kind == .milestone,
                deadlineKind: tpl.deadline,
                parentID: parentID,
                scopeSummary: "\(caseName) · \(title) 关键程序节点",
                notes: nIdx == 5 ? "核心文书归档编号 DOC-\(year)-\(pIdx + 1)" : nil
            ))
        }
        projectNodeIDs.append(idsForProject)
    }

    // 1. 高扇出枢纽（Hub）：pIdx=3 (2024 归档主案) 节点 5 作为枢纽
    let hubProjectID = projects[3].id
    let hubJudgment = projectNodeIDs[3][5]
    let hubHearing = projectNodeIDs[3][4]
    let hubPreserv = projectNodeIDs[3][0]
    let hubEvidence = projectNodeIDs[3][2]

    // 上游因果（2 个 hop-1 上游 + 2 个 hop-2 上游）
    addLink(from: hubPreserv, to: hubEvidence, kind: .dependency, note: "2024诉前保全完成后提交举证")
    addLink(from: hubEvidence, to: hubHearing, kind: .dependency, note: "举证质证后开庭审理")
    addLink(from: hubHearing, to: hubJudgment, kind: .dependency, note: "一审庭审完毕宣判")
    addLink(from: projectNodeIDs[4][5], to: hubJudgment, kind: .dependency, note: "2024造价鉴定子案结论作为主案判项依据")
    addLink(from: projectNodeIDs[4][2], to: projectNodeIDs[4][5], kind: .dependency, note: "工程造价鉴定初稿复核")

    // 10 个 Hub 关联节点（跨 2024-2026，覆盖 dependency / sharedEvidence / reference）
    let hubDownstreamTargets: [(p: Int, n: Int, kind: LinkKind, note: String)] = [
        (5, 6, .dependency, "依据2024主案生效判决立2025首次执行案"),
        (6, 5, .dependency, "2025担保人追偿案以主案判决额为准"),
        (21, 0, .dependency, "2026追加被执行人申请依据主案判决"),
        (22, 6, .dependency, "2026轮候查封转正强制执行"),
        (23, 4, .dependency, "2026连带保证责任诉讼先决依据"),
        (24, 1, .sharedEvidence, "复用2024主案竣工结算审核报告"),
        (25, 2, .sharedEvidence, "复用2024主案工程签证单原件"),
        (7, 3, .sharedEvidence, "复用2024主案保全查封资产清单"),
        (26, 4, .reference, "参考2024主案违约金利率裁判尺度"),
        (27, 2, .reference, "参考2024主案管辖权认定理由"),
    ]
    for target in hubDownstreamTargets {
        addLink(
            from: hubJudgment,
            to: projectNodeIDs[target.p][target.n],
            kind: target.kind,
            note: target.note,
            notify: target.kind == .dependency
        )
    }

    // 6 个 Hub 的 Hop-2 下游/延伸节点（形成完整 2-hop 压力图）
    addLink(from: projectNodeIDs[5][6], to: projectNodeIDs[28][0], kind: .dependency, note: "2025终本执行案恢复至2026新财产线索执行")
    addLink(from: projectNodeIDs[6][5], to: projectNodeIDs[28][4], kind: .dependency, note: "追偿案判决后启动反担保抵押物处置")
    addLink(from: projectNodeIDs[21][0], to: projectNodeIDs[21][6], kind: .dependency, note: "追加被执行人裁定生效后实施扣划")
    addLink(from: projectNodeIDs[22][6], to: projectNodeIDs[22][7], kind: .dependency, note: "执行中同步监控查封续封红线")
    addLink(from: projectNodeIDs[23][4], to: projectNodeIDs[23][6], kind: .dependency, note: "保证责任开庭后衔接强制执行")
    addLink(from: projectNodeIDs[24][1], to: projectNodeIDs[24][4], kind: .sharedEvidence, note: "共用审计底稿用于2026开庭质证")
    // 补充两条 Hop-1 间跨案关联，真实考验交叉与绕行
    addLink(from: projectNodeIDs[21][0], to: projectNodeIDs[22][6], kind: .sharedEvidence, note: "两起2026执行案共享同一被执行人房产查控线索")
    addLink(from: projectNodeIDs[24][1], to: projectNodeIDs[25][2], kind: .conflict, note: "两案证据原件调取档期冲突")

    // 2. 跨 3 年 4-hop 因果链：2023 归档主合同 -> 2024 归档保全 -> 2025 归档判决 -> 2026 活跃执行
    let chain2023Node = projectNodeIDs[0][5]
    let chain2024Node = projectNodeIDs[1][2]
    let chain2025Node = projectNodeIDs[2][5]
    let chain2026Node = projectNodeIDs[20][6]

    addLink(from: projectNodeIDs[0][2], to: chain2023Node, kind: .dependency, note: "2023举证完成进入效力确认")
    addLink(from: chain2023Node, to: chain2024Node, kind: .dependency, note: "依据2023主合同裁决申请2024首封保全", notify: true)
    addLink(from: chain2024Node, to: chain2025Node, kind: .dependency, note: "2024保全裁定支撑2025实体判决执行力", notify: true)
    addLink(from: chain2025Node, to: chain2026Node, kind: .dependency, note: "2025生效判决转入2026强制拍卖分配", notify: true)
    // 直接共用证据边让 2026 执行节点在 2-hop 内同时溯源到 2023 主合同归档案
    addLink(from: chain2023Node, to: chain2025Node, kind: .sharedEvidence, note: chainDistinctLinkNote)
    addLink(from: chain2026Node, to: projectNodeIDs[20][5], kind: .reference, note: "核对执行标的与原判利息分段计算表")
    addLink(from: projectNodeIDs[20][4], to: chain2026Node, kind: .dependency, note: "执行听证结束后进入拍卖分配")

    // 3. 多案客户集群（6 件锦绣置业案件：pIdx 10, 11, 12 归档 + 29, 30, 31 活跃）
    let clusterCases = [10, 11, 12, 29, 30, 31]
    for i in 0..<(clusterCases.count - 1) {
        let a = clusterCases[i]
        let b = clusterCases[i + 1]
        addLink(from: projectNodeIDs[a][5], to: projectNodeIDs[b][1], kind: .sharedEvidence, note: "锦绣置业系列案共用土地出让金凭证")
        addLink(from: projectNodeIDs[a][4], to: projectNodeIDs[b][4], kind: i % 2 == 0 ? .conflict : .reference, note: "锦绣置业系列案同庭期/同法条协同")
    }
    addLink(from: projectNodeIDs[10][5], to: projectNodeIDs[29][6], kind: .dependency, note: "2023旧案判决抵扣2026系列案执行款")
    addLink(from: projectNodeIDs[11][5], to: projectNodeIDs[30][5], kind: .dependency, note: "2024担保裁决衔接2026追偿审判")
    addLink(from: projectNodeIDs[12][5], to: projectNodeIDs[31][6], kind: .dependency, note: "2025工程结算案衔接2026清偿执行")

    // 4. 其余非孤立案件的内部依赖链与跨案参考（孤立案件 16..19、36..39 严格保持 0 连线）
    let activeNonIsolated = [8, 9, 13, 14, 15, 32, 33, 34, 35]
    for pIdx in activeNonIsolated {
        let ids = projectNodeIDs[pIdx]
        for k in 0..<min(5, ids.count - 1) {
            addLink(from: ids[k], to: ids[k + 1], kind: .dependency, note: "案号内部程序推进")
        }
    }
    // 若干跨案关联把总连线数补足到 ~110 条，同时保持 16..19、36..39 严格孤立
    let crossPairs: [(Int, Int, LinkKind, String)] = [
        (8, 32, .dependency, "2025旧案结算结论导入2026新诉"),
        (9, 33, .sharedEvidence, "复用2024审计评估报告"),
        (13, 34, .reference, "参考2024同类违约金裁判文书"),
        (14, 35, .dependency, "2025先决确权后推进2026执行"),
        (32, 33, .conflict, "2026年12月同日上午开庭排期冲突"),
        (33, 34, .sharedEvidence, "共享同一供应链对账单原件"),
        (34, 35, .reference, "同合议庭关联案件参考"),
        (15, 32, .reference, "复用2025年保全担保函模板"),
        (8, 9, .sharedEvidence, "2024-2025关联保理合同共用账册"),
        (26, 27, .conflict, "两案答辩期与开庭窗口重叠"),
        (27, 28, .reference, "参考2026执行异议复议裁定"),
        (13, 14, .dependency, "前置确权案完结后立后续案"),
        (29, 32, .reference, "参考同类商业地产违约金标准"),
        (30, 34, .sharedEvidence, "复用共同担保人征信与房产查询记录"),
        (31, 35, .conflict, "主审律师同日异地开庭冲突"),
        (5, 7, .sharedEvidence, "2025执行案复用查封清单"),
        (6, 7, .reference, "担保案参考同院查封顺位裁定"),
    ]
    for (pa, pb, kind, note) in crossPairs {
        addLink(from: projectNodeIDs[pa][4], to: projectNodeIDs[pb][2], kind: kind, note: note)
    }

    let appData = AppData(
        schemaVersion: AppData.currentSchemaVersion,
        projects: projects,
        nodes: nodes,
        links: links,
        triggeredAlerts: []
    )

    return StressFixture(
        data: appData,
        now: now,
        hubProjectID: hubProjectID,
        hubJudgmentNodeID: hubJudgment,
        chain2023ProjectID: projects[0].id,
        chain2023Docket: chain2023Docket,
        chain2023NodeID: chain2023Node,
        chain2026NodeID: chain2026Node,
        chainDistinctLinkNote: chainDistinctLinkNote,
        isolatedArchivedProjectID: projects[16].id,
        isolatedActiveProjectID: projects[36].id
    )
}

// MARK: - Exact 2D Geometry Metrics

func pointDist(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
    hypot(a.x - b.x, a.y - b.y)
}

func cross2D(_ o: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
    (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
}

/// 严格内部相交检测（排除端点重合与共线端点接触）。
func segmentsProperlyIntersect(_ p1: CGPoint, _ p2: CGPoint, _ q1: CGPoint, _ q2: CGPoint) -> Bool {
    // 排除共享端点的邻近段
    let eps: CGFloat = 2.5
    if pointDist(p1, q1) < eps || pointDist(p1, q2) < eps || pointDist(p2, q1) < eps || pointDist(p2, q2) < eps {
        return false
    }
    // 快速 AABB 排斥
    if max(p1.x, p2.x) < min(q1.x, q2.x) || max(q1.x, q2.x) < min(p1.x, p2.x) { return false }
    if max(p1.y, p2.y) < min(q1.y, q2.y) || max(q1.y, q2.y) < min(p1.y, p2.y) { return false }

    let d1 = cross2D(p1, p2, q1)
    let d2 = cross2D(p1, p2, q2)
    let d3 = cross2D(q1, q2, p1)
    let d4 = cross2D(q1, q2, p2)

    if ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0)) {
        return true
    }
    return false
}

/// 线段与矩形内部相交检测（Liang-Barsky 裁剪算法，精确判断穿卡）。
func segmentIntersectsRectInterior(_ a: CGPoint, _ b: CGPoint, rect: CGRect) -> Bool {
    let r = rect.insetBy(dx: 1.5, dy: 1.5)
    guard r.width > 0 && r.height > 0 else { return false }

    let dx = b.x - a.x
    let dy = b.y - a.y
    let p: [CGFloat] = [-dx, dx, -dy, dy]
    let q: [CGFloat] = [a.x - r.minX, r.maxX - a.x, a.y - r.minY, r.maxY - a.y]

    var t0: CGFloat = 0
    var t1: CGFloat = 1
    for i in 0..<4 {
        if abs(p[i]) < 1e-6 {
            if q[i] <= 0 { return false }
        } else {
            let t = q[i] / p[i]
            if p[i] < 0 {
                if t > t1 { return false }
                if t > t0 { t0 = t }
            } else {
                if t < t0 { return false }
                if t < t1 { t1 = t }
            }
        }
    }
    return t0 < t1 - 1e-4
}

struct LayoutAuditMetrics {
    let nodeCount: Int
    let edgeCount: Int
    let cardOverlaps: Int
    let edgeCrossings: Int
    let edgeCardCollisions: Int
    let width: CGFloat
    let height: CGFloat
    let fitPercentAt1280x800: Double
    let visiblePercentAt100: Double
    let bfsMedianMs: Double
    let bfsP95Ms: Double
    let layoutMedianMs: Double
    let layoutP95Ms: Double
}

func auditLayoutGeometry(_ result: RelationLayoutResult) -> (overlaps: Int, crossings: Int, cardCollisions: Int, fitPct: Double, visPct: Double) {
    // 1. 卡片 AABB 严格重叠计数
    var overlaps = 0
    let placed = result.placed
    for i in 0..<placed.count {
        for j in (i + 1)..<placed.count {
            let a = placed[i].rect
            let b = placed[j].rect
            let ox = min(a.maxX, b.maxX) - max(a.minX, b.minX)
            let oy = min(a.maxY, b.maxY) - max(a.minY, b.minY)
            if ox > 0.5 && oy > 0.5 {
                overlaps += 1
            }
        }
    }

    // 2. 边-边精确相交计数（不同边对之间，忽略共享端点）
    var crossings = 0
    let edges = result.edges
    for i in 0..<edges.count {
        for j in (i + 1)..<edges.count {
            let ei = edges[i]
            let ej = edges[j]
            var pairCrossed = false
            for si in ei.segments {
                for sj in ej.segments {
                    if segmentsProperlyIntersect(si.0, si.1, sj.0, sj.1) {
                        crossings += 1
                        pairCrossed = true
                        break
                    }
                }
                if pairCrossed { break }
            }
        }
    }

    // 3. 边穿非端点卡片计数（统计有多少条边的路径穿过至少一张无关卡片内部）
    var cardCollisions = 0
    for edge in edges {
        var hitCard = false
        for card in placed where card.id != edge.edge.sourceID && card.id != edge.edge.targetID {
            for seg in edge.segments {
                if segmentIntersectsRectInterior(seg.0, seg.1, rect: card.rect) {
                    hitCard = true
                    break
                }
            }
            if hitCard { break }
        }
        if hitCard { cardCollisions += 1 }
    }

    // 4. 1280×800 窗口内有效画布（1020×720）适配缩放比 & 100% 缩放可见卡片比例
    let vpW: CGFloat = 1020
    let vpH: CGFloat = 720
    let fitScale = min(1.0, min(vpW / max(1, result.size.width), vpH / max(1, result.size.height)))
    let fitPct = Double(fitScale) * 100.0

    let viewportRect = CGRect(
        x: result.centerPoint.x - vpW * 0.5,
        y: result.centerPoint.y - vpH * 0.5,
        width: vpW,
        height: vpH
    )
    let visibleCount = placed.filter { viewportRect.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) }.count
    let visPct = placed.isEmpty ? 100.0 : (Double(visibleCount) / Double(placed.count)) * 100.0

    return (overlaps, crossings, cardCollisions, fitPct, visPct)
}

func percentile(_ sorted: [Double], _ p: Double) -> Double {
    guard !sorted.isEmpty else { return 0 }
    let idx = min(sorted.count - 1, max(0, Int(ceil(p * Double(sorted.count))) - 1))
    return sorted[idx]
}

func measureMs(iterations: Int = 50, warmup: Int = 5, _ block: () -> Void) -> (median: Double, p95: Double) {
    for _ in 0..<warmup { block() }
    var samples: [Double] = []
    samples.reserveCapacity(iterations)
    for _ in 0..<iterations {
        let t0 = DispatchTime.now().uptimeNanoseconds
        block()
        let t1 = DispatchTime.now().uptimeNanoseconds
        samples.append(Double(t1 - t0) / 1_000_000.0)
    }
    samples.sort()
    return (percentile(samples, 0.50), percentile(samples, 0.95))
}

// MARK: - SVG Prototype Renderer

func escapeXML(_ text: String) -> String {
    text
        .replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
        .replacingOccurrences(of: "\"", with: "&quot;")
}

func hexColor(for color: ProjectColor) -> String {
    switch color {
    case .blue: return "#2563EB"
    case .purple: return "#7C3AED"
    case .green: return "#16A34A"
    case .orange: return "#EA580C"
    case .pink: return "#DB2777"
    case .teal: return "#0D9488"
    case .custom: return "#6B7280"
    }
}

func hexStroke(for kind: LinkKind) -> (color: String, dash: String) {
    switch kind {
    case .dependency: return ("#334155", "")
    case .sharedEvidence: return ("#0D9488", "6,4")
    case .conflict: return ("#DC2626", "4,3")
    case .reference: return ("#4F46E5", "2,3")
    }
}

func truncateText(_ s: String, maxChars: Int) -> String {
    if s.count <= maxChars { return s }
    return String(s.prefix(maxChars - 1)) + "…"
}

func renderSVG(
    title: String,
    subtitle: String,
    result: RelationLayoutResult,
    metrics: LayoutAuditMetrics,
    outputPath: String
) throws {
    let headerH: CGFloat = 54
    let w = max(640, ceil(result.size.width))
    let h = ceil(result.size.height + headerH)

    var svg = ""
    svg += "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
    svg += "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(Int(w))\" height=\"\(Int(h))\" viewBox=\"0 0 \(Int(w)) \(Int(h))\">\n"
    svg += "<defs>\n"
    svg += "  <filter id=\"shadow\" x=\"-6%\" y=\"-8%\" width=\"112%\" height=\"124%\">\n"
    svg += "    <feDropShadow dx=\"0\" dy=\"2\" stdDeviation=\"3\" flood-color=\"#0F172A\" flood-opacity=\"0.08\"/>\n"
    svg += "  </filter>\n"
    svg += "</defs>\n"

    // 画布背景 + 顶部标题栏
    svg += "<rect width=\"\(Int(w))\" height=\"\(Int(h))\" fill=\"#F8FAFC\"/>\n"
    svg += "<rect x=\"0\" y=\"0\" width=\"\(Int(w))\" height=\"\(Int(headerH))\" fill=\"#0F172A\"/>\n"
    svg += "<text x=\"20\" y=\"24\" font-family=\"-apple-system, PingFang SC, sans-serif\" font-size=\"15\" font-weight=\"700\" fill=\"#F8FAFC\">\(escapeXML(title))</text>\n"
    let statsLine = String(
        format: "%@  |  Nodes: %d  Edges: %d  Overlaps: %d  Crossings: %d  CardCollisions: %d  Size: %.0f×%.0f  Fit@1280×800: %.1f%%",
        subtitle, metrics.nodeCount, metrics.edgeCount, metrics.cardOverlaps, metrics.edgeCrossings, metrics.edgeCardCollisions, metrics.width, metrics.height, metrics.fitPercentAt1280x800
    )
    svg += "<text x=\"20\" y=\"43\" font-family=\"-apple-system, PingFang SC, sans-serif\" font-size=\"11\" fill=\"#94A3B8\">\(escapeXML(statsLine))</text>\n"

    // 边线图层
    svg += "<g transform=\"translate(0, \(Int(headerH)))\">\n"
    for routed in result.edges {
        let style = hexStroke(for: routed.edge.kind)
        let dashAttr = style.dash.isEmpty ? "" : " stroke-dasharray=\"\(style.dash)\""
        if let first = routed.segments.first {
            var d = String(format: "M %.1f %.1f", first.0.x, first.0.y)
            for seg in routed.segments {
                d += String(format: " L %.1f %.1f", seg.1.x, seg.1.y)
            }
            svg += "  <path d=\"\(d)\" fill=\"none\" stroke=\"\(style.color)\" stroke-width=\"1.8\" stroke-opacity=\"0.85\"\(dashAttr)/>\n"
            // 渲染箭头三角形
            if let last = routed.segments.last {
                let tip = last.1
                let prev = last.0
                let dx = tip.x - prev.x
                let dy = tip.y - prev.y
                let dist = max(0.001, hypot(dx, dy))
                let ux = dx / dist
                let uy = dy / dist
                let bx = tip.x - ux * 9.5
                let by = tip.y - uy * 9.5
                let nx = -uy * 4.2
                let ny = ux * 4.2
                let pts = String(format: "%.1f,%.1f %.1f,%.1f %.1f,%.1f", tip.x, tip.y, bx + nx, by + ny, bx - nx, by - ny)
                svg += "  <polygon points=\"\(pts)\" fill=\"\(style.color)\"/>\n"
            }
        }
    }

    // 卡片图层
    for p in result.placed {
        let r = p.rect
        let accent = hexColor(for: p.item.color)
        let isCenter = p.item.hop == 0
        let fill = isCenter ? "#EFF6FF" : (p.item.isArchived ? "#F1F5F9" : "#FFFFFF")
        let stroke = isCenter ? accent : (p.item.isArchived ? "#94A3B8" : "#CBD5E1")
        let strokeW = isCenter ? "2.4" : "1.2"

        svg += "  <g filter=\"url(#shadow)\">\n"
        svg += String(format: "    <rect x=\"%.1f\" y=\"%.1f\" width=\"%.1f\" height=\"%.1f\" rx=\"10\" fill=\"%@\" stroke=\"%@\" stroke-width=\"%@\"/>\n", r.minX, r.minY, r.width, r.height, fill, stroke, strokeW)
        svg += String(format: "    <rect x=\"%.1f\" y=\"%.1f\" width=\"5\" height=\"%.1f\" rx=\"2.5\" fill=\"%@\"/>\n", r.minX + 1, r.minY + 6, r.height - 12, accent)

        let hopBadge = isCenter ? "焦点" : "H\(p.item.hop)·\(p.item.side.rawValue)"
        let archiveTag = p.item.isArchived ? "\(p.item.yearLabel)·已归档" : "\(p.item.yearLabel)·在办"
        let titleText = escapeXML(truncateText(p.item.title, maxChars: isCenter ? 15 : 13))
        let caseText = escapeXML(truncateText(p.item.caseName, maxChars: 15))

        svg += String(format: "    <text x=\"%.1f\" y=\"%.1f\" font-family=\"-apple-system, PingFang SC, sans-serif\" font-size=\"10\" font-weight=\"600\" fill=\"%@\">%@  |  %@</text>\n", r.minX + 14, r.minY + 20, accent, escapeXML(hopBadge), escapeXML(archiveTag))
        svg += String(format: "    <text x=\"%.1f\" y=\"%.1f\" font-family=\"-apple-system, PingFang SC, sans-serif\" font-size=\"%d\" font-weight=\"700\" fill=\"#0F172A\">%@</text>\n", r.minX + 14, r.minY + (isCenter ? 46 : 42), isCenter ? 14 : 12, titleText)
        svg += String(format: "    <text x=\"%.1f\" y=\"%.1f\" font-family=\"-apple-system, PingFang SC, sans-serif\" font-size=\"10.5\" fill=\"#475569\">%@</text>\n", r.minX + 14, r.minY + (isCenter ? 68 : 62), caseText)
        if let cn = p.item.caseNumber {
            svg += String(format: "    <text x=\"%.1f\" y=\"%.1f\" font-family=\"-apple-system, PingFang SC, sans-serif\" font-size=\"9.5\" fill=\"#64748B\">%@</text>\n", r.minX + 14, r.minY + (isCenter ? 84 : 76), escapeXML(truncateText(cn, maxChars: 24)))
        }
        svg += "  </g>\n"
    }
    svg += "</g>\n"
    svg += "</svg>\n"

    let url = URL(fileURLWithPath: outputPath)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try svg.write(to: url, atomically: true, encoding: .utf8)
}

// MARK: - Main Benchmark & Assertions

func assertCheck(_ condition: Bool, _ message: String) {
    if !condition {
        fputs("❌ ASSERTION FAILED: \(message)\n", stderr)
        exit(1)
    }
}

let fixture = makeStressData()
let data = fixture.data

// 数据集规模断言
let archivedCount = data.projects.filter(\.isArchived).count
let activeCount = data.projects.filter { !$0.isArchived }.count
assertCheck(data.projects.count == 40, "Expected 40 cases, got \(data.projects.count)")
assertCheck(archivedCount == 20 && activeCount == 20, "Expected 20 archived + 20 active, got \(archivedCount)+\(activeCount)")
assertCheck(data.nodes.count == 300, "Expected 300 nodes, got \(data.nodes.count)")
assertCheck(data.links.count >= 100 && data.links.count <= 130, "Expected ~110 links, got \(data.links.count)")

print("=== Netlas Relation Graph Engine & Layout Head-to-Head Benchmark ===")
print("Dataset: \(data.projects.count) cases (\(archivedCount) archived 2023–2025, \(activeCount) active 2026) | \(data.nodes.count) nodes | \(data.links.count) links")
print("")

// 功能与边界断言
let hiddenCheckHub = RelationGraphEngine.extract(
    query: RelationQuery(focus: .node(fixture.hubJudgmentNodeID), maxHops: 2, includeArchived: false),
    data: data,
    now: fixture.now
)
assertCheck(hiddenCheckHub.hiddenArchivedCount > 0, "Expected hiddenArchivedCount > 0 when includeArchived=false on Hub-2Hop")
assertCheck(
    hiddenCheckHub.items.filter { $0.id != fixture.hubJudgmentNodeID }.allSatisfy { !$0.isArchived },
    "Non-center items must all be non-archived when includeArchived=false"
)

let hiddenCheckChain = RelationGraphEngine.extract(
    query: RelationQuery(focus: .node(fixture.chain2026NodeID), maxHops: 2, includeArchived: false),
    data: data,
    now: fixture.now
)
assertCheck(hiddenCheckChain.hiddenArchivedCount > 0, "Expected hiddenArchivedCount > 0 on 3YearChain-2Hop")

let fullChainSubgraph = RelationGraphEngine.extract(
    query: RelationQuery(focus: .node(fixture.chain2026NodeID), maxHops: 2, includeArchived: true),
    data: data,
    now: fixture.now
)
assertCheck(
    fullChainSubgraph.items.contains { $0.id == fixture.chain2023NodeID && $0.isArchived && $0.yearLabel == "2023" },
    "3YearChain-2Hop must trace back to 2023 archived contract node"
)

// 孤立案件边界检查
for isoID in [fixture.isolatedArchivedProjectID, fixture.isolatedActiveProjectID] {
    let isoSub = RelationGraphEngine.extract(
        query: RelationQuery(focus: .project(isoID), maxHops: 2, includeArchived: true),
        data: data,
        now: fixture.now
    )
    assertCheck(isoSub.items.count == 1 && isoSub.edges.isEmpty, "Isolated case must return 1 item and 0 edges")
    let rRad = RadialRelationLayout.compute(subgraph: isoSub)
    let rFlow = FlowRelationLayout.compute(subgraph: isoSub)
    assertCheck(auditLayoutGeometry(rRad).overlaps == 0 && auditLayoutGeometry(rFlow).overlaps == 0, "Isolated case layout overlaps")
}

// 搜索断言与耗时基准
let docketHits = RelationGraphEngine.search(query: fixture.chain2023Docket, data: data, includeArchived: true)
assertCheck(!docketHits.isEmpty, "Docket search must return matches")
assertCheck(
    docketHits[0].focus == .project(fixture.chain2023ProjectID),
    "2023 archived docket search must rank target case #1, got \(docketHits[0].title)"
)

let linkNoteHits = RelationGraphEngine.search(query: "延续查封顺位", data: data, includeArchived: true)
assertCheck(!linkNoteHits.isEmpty, "Link note search must return matches")
assertCheck(
    linkNoteHits[0].focus == .node(fixture.chain2023NodeID) && linkNoteHits[0].matchReason.contains("匹配跨案备注"),
    "Link note search must rank target node #1 with link note reason, got \(linkNoteHits[0])"
)

let searchQueries = [
    fixture.chain2023Docket,
    "延续查封顺位",
    "锦绣置业",
    "朝阳区人民法院",
    "生效判决",
    "排期冲突",
]
var searchSink = 0
let searchTiming = measureMs(iterations: 50, warmup: 5) {
    for q in searchQueries {
        searchSink &+= RelationGraphEngine.search(query: q, data: data, includeArchived: true).count
    }
}
let perQuerySearchMedian = searchTiming.median / Double(searchQueries.count)
let perQuerySearchP95 = searchTiming.p95 / Double(searchQueries.count)

// 4 组核心压测场景
struct BenchScenario {
    let name: String
    let query: RelationQuery
    let svgBaseName: String?
}

let scenarios: [BenchScenario] = [
    BenchScenario(
        name: "Hub-1Hop",
        query: RelationQuery(focus: .node(fixture.hubJudgmentNodeID), maxHops: 1, includeArchived: true),
        svgBaseName: nil
    ),
    BenchScenario(
        name: "Hub-2Hop",
        query: RelationQuery(focus: .node(fixture.hubJudgmentNodeID), maxHops: 2, includeArchived: true),
        svgBaseName: "hub-2hop"
    ),
    BenchScenario(
        name: "3YearChain-2Hop",
        query: RelationQuery(focus: .node(fixture.chain2026NodeID), maxHops: 2, includeArchived: true),
        svgBaseName: "chain-2hop"
    ),
    BenchScenario(
        name: "CaseMap-2Hop",
        query: RelationQuery(focus: .project(fixture.hubProjectID), maxHops: 2, includeArchived: true),
        svgBaseName: nil
    ),
    BenchScenario(
        name: "Unlimited-FullComponent",
        query: RelationQuery(
            focus: .node(fixture.chain2026NodeID),
            maxHops: nil,
            includeArchived: true
        ),
        svgBaseName: nil
    ),
]

let svgOutDir = "/Users/char/.gemini/antigravity-cli/brain/a5b78095-dca1-4cca-83df-cb974eca6486/scratch/prototypes"

print("| Scenario | Layout | Nodes | Edges | Overlaps | Crossings | Edge->Card | Size (W×H) | Fit%@1280×800 | Vis@100% | BFS med/p95 ms | Layout med/p95 ms |")
print("| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")

var totalRadialCrossings = 0
var totalFlowCrossings = 0
var totalRadialCollisions = 0
var totalFlowCollisions = 0

for sc in scenarios {
    var extractedSubgraph = RelationGraphEngine.extract(query: sc.query, data: data, now: fixture.now)
    let bfsTime = measureMs(iterations: 50, warmup: 5) {
        extractedSubgraph = RelationGraphEngine.extract(query: sc.query, data: data, now: fixture.now)
    }

    if sc.name == "Unlimited-FullComponent" {
        let maxHop = extractedSubgraph.items.map(\.hop).max() ?? 0
        assertCheck(maxHop >= 3, "Unlimited-FullComponent must reach hop >= 3, got \(maxHop)")
    }

    let variants: [(label: String, slug: String, compute: (RelationSubgraph) -> RelationLayoutResult)] = [
        ("A: Radial", "radial", RadialRelationLayout.compute),
        ("B: Flow", "flow", FlowRelationLayout.compute),
    ]

    for v in variants {
        var layoutResult = v.compute(extractedSubgraph)
        let layoutTime = measureMs(iterations: 50, warmup: 5) {
            layoutResult = v.compute(extractedSubgraph)
        }
        let geom = auditLayoutGeometry(layoutResult)
        assertCheck(geom.overlaps == 0, "\(sc.name) [\(v.label)] had \(geom.overlaps) card overlaps (must be 0)")
        if sc.name == "Unlimited-FullComponent" && v.slug == "flow" {
            assertCheck(
                geom.cardCollisions == 0,
                "Unlimited-FullComponent [Flow] had \(geom.cardCollisions) edge-through-card collisions (must be 0)"
            )
            assertCheck(
                layoutTime.median < 16,
                "Unlimited-FullComponent [Flow] layout median \(layoutTime.median)ms must be < 16ms"
            )
        }

        let metrics = LayoutAuditMetrics(
            nodeCount: extractedSubgraph.items.count,
            edgeCount: extractedSubgraph.edges.count,
            cardOverlaps: geom.overlaps,
            edgeCrossings: geom.crossings,
            edgeCardCollisions: geom.cardCollisions,
            width: layoutResult.size.width,
            height: layoutResult.size.height,
            fitPercentAt1280x800: geom.fitPct,
            visiblePercentAt100: geom.visPct,
            bfsMedianMs: bfsTime.median,
            bfsP95Ms: bfsTime.p95,
            layoutMedianMs: layoutTime.median,
            layoutP95Ms: layoutTime.p95
        )

        if v.slug == "radial" {
            totalRadialCrossings += geom.crossings
            totalRadialCollisions += geom.cardCollisions
        } else {
            totalFlowCrossings += geom.crossings
            totalFlowCollisions += geom.cardCollisions
        }

        let row = String(
            format: "| %@ | %@ | %d | %d | %d | %d | %d | %.0f×%.0f | %.1f%% | %.1f%% | %.3f / %.3f | %.3f / %.3f |",
            sc.name, v.label, metrics.nodeCount, metrics.edgeCount,
            metrics.cardOverlaps, metrics.edgeCrossings, metrics.edgeCardCollisions,
            metrics.width, metrics.height, metrics.fitPercentAt1280x800, metrics.visiblePercentAt100,
            metrics.bfsMedianMs, metrics.bfsP95Ms, metrics.layoutMedianMs, metrics.layoutP95Ms
        )
        print(row)

        if let base = sc.svgBaseName {
            let outFile = "\(svgOutDir)/\(base)-\(v.slug).svg"
            try renderSVG(
                title: "\(sc.name) — \(v.label)",
                subtitle: "Netlas Relation Graph Prototype",
                result: layoutResult,
                metrics: metrics,
                outputPath: outFile
            )
        }
    }
}

print("")
print(String(
    format: "Search Benchmark (40 cases / 300 nodes / %d links, 50 iters × %d queries, sink=%d): per-query median = %.3f ms, p95 = %.3f ms (batch6 median = %.3f ms)",
    data.links.count, searchQueries.count, searchSink, perQuerySearchMedian, perQuerySearchP95, searchTiming.median
))
print("Archived Filter Checks: Hub-2Hop hiddenArchivedCount = \(hiddenCheckHub.hiddenArchivedCount), 3YearChain-2Hop hiddenArchivedCount = \(hiddenCheckChain.hiddenArchivedCount)")
print("Search Rank-1 Checks: 2023 docket -> \(docketHits[0].title) (\(docketHits[0].matchReason)); Link note -> \(linkNoteHits[0].title) (\(linkNoteHits[0].matchReason))")
print("Aggregate Totals across 4 scenarios: Radial [crossings=\(totalRadialCrossings), edge->card=\(totalRadialCollisions)] vs Flow [crossings=\(totalFlowCrossings), edge->card=\(totalFlowCollisions)]")
print("SVGs written to: \(svgOutDir)")
print("✅ ALL BENCHMARKS AND ASSERTIONS PASSED")
