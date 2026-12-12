import Foundation

/// 标准规范化案件台账导出预设：面向对外汇报精简版与 4 表全量归档版。
enum StandardLedgerExportPreset: String, CaseIterable, Identifiable, Equatable, Sendable {
    case executiveSummary
    case fullArchive

    var id: String { rawValue }

    var label: String {
        switch self {
        case .executiveSummary: return "汇报精简版"
        case .fullArchive: return "全量归档版"
        }
    }

    var summary: String {
        switch self {
        case .executiveSummary:
            return "单表「案件总览」，隐藏代理费、事由摘要与内部备注，适合向上或对外汇报"
        case .fullArchive:
            return "4 表规范化全量归档（案件总览 / 程序与案号明细 / 重要节点与期限日程 / 当事人与办案人员），以档案号关联"
        }
    }

    var defaultFileStem: String {
        switch self {
        case .executiveSummary: return "Netlas-案件台账-汇报精简版"
        case .fullArchive: return "Netlas-案件台账-全量归档版"
        }
    }
}

/// 原生 4 表标准 Excel 导出器：零第三方依赖，金额列写入原生数值单元格（支持 Excel SUM / 数据透视表）。
enum StandardLedgerExporter {
    static let overviewSheetName = "案件总览"
    static let proceedingsSheetName = "程序与案号明细"
    static let nodesSheetName = "重要节点与期限日程"
    static let participantsSheetName = "当事人与办案人员"

    static let executiveOverviewHeaders: [String] = [
        "档案号", "案件名称", "案件状态", "登记单位", "单位已注销", "登记日期",
        "所属项目", "当前阶段", "当前案号", "当前管辖法院", "案由",
        "我方主体", "对方主体", "收付方向",
        "涉案标的(元)", "保全/冻结额(元)", "已履行额(元)",
        "风险提示", "下一重要节点",
    ]

    static let executiveOverviewWidths: [Double] = [
        14, 28, 12, 14, 11, 13,
        24, 14, 24, 20, 20,
        24, 26, 10,
        16, 16, 16,
        32, 26,
    ]

    static let fullOverviewHeaders: [String] = executiveOverviewHeaders + [
        "代理费/风险代理", "事由摘要", "内部备注",
        "结案时间", "结案方式", "我方代理律师", "内部项目联系人",
    ]

    static let fullOverviewWidths: [Double] = executiveOverviewWidths + [
        28, 48, 28,
        14, 12, 22, 22,
    ]

    static let proceedingsHeaders: [String] = [
        "档案号", "案件名称", "程序序号", "是否当前阶段", "审级/阶段",
        "案号", "管辖法院/机构", "立案/登记日期", "结案日期", "结案方式", "程序备注",
    ]

    static let proceedingsWidths: [Double] = [
        14, 28, 10, 12, 14,
        26, 22, 14, 14, 12, 32,
    ]

    static let nodesHeaders: [String] = [
        "档案号", "案件名称", "所属审级", "所属案号",
        "节点标题", "节点类型", "节点状态",
        "开始时间", "截止时间", "期限性质", "剩余/逾期",
        "款项方向", "金额(元)", "说明/备注",
    ]

    static let nodesWidths: [Double] = [
        14, 28, 14, 24,
        28, 10, 10,
        17, 17, 10, 12,
        10, 16, 36,
    ]

    static let participantsHeaders: [String] = [
        "档案号", "案件名称", "参与类别", "角色/诉讼地位", "阵营归属",
        "姓名/主体名称", "主体类型", "别名/曾用名", "所属律所", "联系电话", "备注",
    ]

    static let participantsWidths: [Double] = [
        14, 28, 12, 14, 10,
        26, 12, 24, 24, 18, 28,
    ]

    static func exportXLSX(
        data: AppData,
        projects: [Project]? = nil,
        preset: StandardLedgerExportPreset,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Data {
        let specs = sheetSpecs(
            data: data,
            projects: projects,
            preset: preset,
            now: now,
            calendar: calendar
        )
        return XlsxWriter.makeMultiSheetXLSX(sheets: specs)
    }

    static func sheetSpecs(
        data: AppData,
        projects: [Project]? = nil,
        preset: StandardLedgerExportPreset,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [XlsxSheetSpec] {
        let sourceProjects = projects ?? data.projects
        let personByID = Dictionary(
            data.persons.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        var nodesByProjectID: [UUID: [Node]] = [:]
        nodesByProjectID.reserveCapacity(sourceProjects.count)
        for node in data.nodes where node.scopeSummary != CaseLedgerCodec.syntheticNodeMarker {
            nodesByProjectID[node.projectID, default: []].append(node)
        }
        for key in nodesByProjectID.keys {
            nodesByProjectID[key]?.sort { lhs, rhs in
                if lhs.start != rhs.start { return lhs.start < rhs.start }
                return lhs.title < rhs.title
            }
        }

        let overviewSheet = makeOverviewSheet(
            projects: sourceProjects,
            nodesByProjectID: nodesByProjectID,
            personByID: personByID,
            preset: preset,
            now: now,
            calendar: calendar
        )

        switch preset {
        case .executiveSummary:
            return [overviewSheet]
        case .fullArchive:
            let proceedingsSheet = makeProceedingsSheet(
                projects: sourceProjects,
                calendar: calendar
            )
            let nodesSheet = makeNodesSheet(
                projects: sourceProjects,
                nodesByProjectID: nodesByProjectID,
                now: now,
                calendar: calendar
            )
            let participantsSheet = makeParticipantsSheet(
                projects: sourceProjects,
                personByID: personByID
            )
            return [overviewSheet, proceedingsSheet, nodesSheet, participantsSheet]
        }
    }

    // MARK: - Sheet 1: 案件总览

    private static func makeOverviewSheet(
        projects: [Project],
        nodesByProjectID: [UUID: [Node]],
        personByID: [UUID: Person],
        preset: StandardLedgerExportPreset,
        now: Date,
        calendar: Calendar
    ) -> XlsxSheetSpec {
        let includeInternal = preset == .fullArchive
        let rows: [[XlsxCellValue]] = projects.map { project in
            let archiveNo = project.archiveNumber.trimmedNonEmpty ?? project.ledgerArchiveNumber ?? ""
            let projectNodes = nodesByProjectID[project.id] ?? []
            let ourParties = formatParties(project.parties, side: .ours, personByID: personByID)
            let opposingParties = formatParties(project.parties, side: .opposing, personByID: personByID)
            let fin = project.financials?.sanitized()

            var cells: [XlsxCellValue] = [
                .text(archiveNo),
                .text(project.name),
                .text(project.caseStatus.label),
                .text(project.registrationUnit ?? ""),
                .text(project.registrationUnitClosed ? "是" : "否"),
                dateCell(project.registrationDate, fallbackText: project.ledgerRegistrationDate, calendar: calendar),
                .text(project.businessProject ?? ""),
                .text(project.effectiveStageLabel ?? ""),
                .text(project.effectiveCaseNumber ?? ""),
                .text(project.effectiveCourt ?? ""),
                .text(project.causeOfAction ?? ""),
                .text(ourParties),
                .text(opposingParties),
                .text(fin?.direction?.label ?? ""),
                amountCell(fin?.claimAmount),
                amountCell(fin?.frozenAmount),
                amountCell(fin?.fulfilledAmount),
                .text(project.riskHighlights.joined(separator: "；")),
                .text(nextMilestoneText(in: projectNodes, now: now, calendar: calendar)),
            ]

            if includeInternal {
                let closedCell = dateCell(
                    project.currentProceeding?.closedDate,
                    fallbackText: project.ledgerClosedDate,
                    calendar: calendar
                )

                cells.append(contentsOf: [
                    .text(fin?.attorneyFeeNote ?? ""),
                    .text(project.caseSummary ?? ""),
                    .text(project.extraNote ?? ""),
                    closedCell,
                    .text(project.currentProceeding?.closureMethod?.label ?? ""),
                    .text(formatHandlers(project.handlers, roles: [.ourLawyer], personByID: personByID)),
                    .text(formatHandlers(project.handlers, roles: [.internalContact], personByID: personByID)),
                ])
            }
            return cells
        }

        return XlsxSheetSpec(
            name: overviewSheetName,
            headers: includeInternal ? fullOverviewHeaders : executiveOverviewHeaders,
            rows: rows,
            columnWidths: includeInternal ? fullOverviewWidths : executiveOverviewWidths
        )
    }

    // MARK: - Sheet 2: 程序与案号明细

    private static func makeProceedingsSheet(
        projects: [Project],
        calendar: Calendar
    ) -> XlsxSheetSpec {
        var rows: [[XlsxCellValue]] = []
        for project in projects {
            let archiveNo = project.archiveNumber.trimmedNonEmpty ?? project.ledgerArchiveNumber ?? ""
            if project.proceedings.isEmpty {
                let fallbackStage = project.effectiveStageLabel ?? ""
                let fallbackDocket = project.effectiveCaseNumber ?? ""
                let fallbackCourt = project.effectiveCourt ?? ""
                if !fallbackStage.isEmpty || !fallbackDocket.isEmpty || !fallbackCourt.isEmpty {
                    rows.append([
                        .text(archiveNo),
                        .text(project.name),
                        .integer(1),
                        .text("是"),
                        .text(fallbackStage),
                        .text(fallbackDocket),
                        .text(fallbackCourt),
                        dateCell(project.registrationDate, fallbackText: project.ledgerRegistrationDate, calendar: calendar),
                        .text(project.ledgerClosedDate ?? ""),
                        .text(""),
                        .text(""),
                    ])
                }
                continue
            }

            let activeID = project.currentProceeding?.id
            for (index, proc) in project.proceedings.enumerated() {
                rows.append([
                    .text(archiveNo),
                    .text(project.name),
                    .integer(index + 1),
                    .text(proc.id == activeID ? "是" : "否"),
                    .text(proc.stage.label),
                    .text(proc.caseNumber ?? ""),
                    .text(proc.court ?? ""),
                    dateCell(proc.filingDate, fallbackText: nil, calendar: calendar),
                    dateCell(proc.closedDate, fallbackText: nil, calendar: calendar),
                    .text(proc.closureMethod?.label ?? ""),
                    .text(proc.note ?? ""),
                ])
            }
        }
        return XlsxSheetSpec(
            name: proceedingsSheetName,
            headers: proceedingsHeaders,
            rows: rows,
            columnWidths: proceedingsWidths
        )
    }

    // MARK: - Sheet 3: 重要节点与期限日程

    private static func makeNodesSheet(
        projects: [Project],
        nodesByProjectID: [UUID: [Node]],
        now: Date,
        calendar: Calendar
    ) -> XlsxSheetSpec {
        var rows: [[XlsxCellValue]] = []
        for project in projects {
            let archiveNo = project.archiveNumber.trimmedNonEmpty ?? project.ledgerArchiveNumber ?? ""
            let procByID = Dictionary(
                project.proceedings.map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let projectNodes = nodesByProjectID[project.id] ?? []
            for node in projectNodes {
                let proc = node.proceedingID.flatMap { procByID[$0] }
                let countdown: String
                if node.isOverdue(relativeTo: now, calendar: calendar) || !node.status.isTerminal {
                    countdown = node.deadlineCountdownLabel(relativeTo: now, calendar: calendar)
                } else {
                    countdown = node.status.label
                }
                rows.append([
                    .text(archiveNo),
                    .text(project.name),
                    .text(proc?.stage.label ?? ""),
                    .text(proc?.caseNumber ?? ""),
                    .text(node.title),
                    .text(node.kind.label),
                    .text(node.status.label),
                    .text(formatNodeDateTime(node.start, includesTime: node.includesTime, calendar: calendar)),
                    .text(formatNodeDateTime(node.end, includesTime: node.includesTime, calendar: calendar)),
                    .text(node.deadlineKind.label),
                    .text(countdown),
                    .text(node.paymentDirection?.label ?? ""),
                    amountCell(node.amount),
                    .text(node.scopeSummary.trimmedNonEmpty ?? node.notes.trimmedNonEmpty ?? ""),
                ])
            }
        }
        return XlsxSheetSpec(
            name: nodesSheetName,
            headers: nodesHeaders,
            rows: rows,
            columnWidths: nodesWidths
        )
    }

    // MARK: - Sheet 4: 当事人与办案人员

    private static func makeParticipantsSheet(
        projects: [Project],
        personByID: [UUID: Person]
    ) -> XlsxSheetSpec {
        var rows: [[XlsxCellValue]] = []
        for project in projects {
            let archiveNo = project.archiveNumber.trimmedNonEmpty ?? project.ledgerArchiveNumber ?? ""
            for party in project.parties {
                guard let person = personByID[party.personId] else { continue }
                rows.append([
                    .text(archiveNo),
                    .text(project.name),
                    .text("当事人"),
                    .text(party.role?.label ?? ""),
                    .text(party.side?.label ?? ""),
                    .text(person.name),
                    .text(person.kind.label),
                    .text(person.aliases.joined(separator: "、")),
                    .text(person.lawFirm ?? ""),
                    .text(person.phone ?? ""),
                    .text(person.note ?? ""),
                ])
            }
            for handler in project.handlers {
                guard let person = personByID[handler.personId] else { continue }
                let sideLabel: String = handler.role == .opposingLawyer ? "对方" : "我方"
                let baseNote = handler.note.trimmedNonEmpty ?? person.note.trimmedNonEmpty
                let representedPrefix: String?
                if handler.role != .internalContact,
                   let repID = handler.representedPartyPersonId,
                   let partyName = personByID[repID]?.name.trimmedNonEmpty {
                    let candidate = "代理：\(partyName)"
                    if let baseNote,
                       baseNote.contains(candidate) || baseNote.hasPrefix("代理：") {
                        representedPrefix = nil
                    } else {
                        representedPrefix = candidate
                    }
                } else {
                    representedPrefix = nil
                }
                let combinedNote = [representedPrefix, baseNote].compactMap { $0 }.joined(separator: "；")
                rows.append([
                    .text(archiveNo),
                    .text(project.name),
                    .text("经办人员"),
                    .text(handler.role.label),
                    .text(sideLabel),
                    .text(person.name),
                    .text(person.kind.label),
                    .text(person.aliases.joined(separator: "、")),
                    .text(person.lawFirm ?? ""),
                    .text(person.phone ?? ""),
                    .text(combinedNote),
                ])
            }
        }
        return XlsxSheetSpec(
            name: participantsSheetName,
            headers: participantsHeaders,
            rows: rows,
            columnWidths: participantsWidths
        )
    }

    // MARK: - Cell formatting helpers

    private static func amountCell(_ value: Double?) -> XlsxCellValue {
        guard let value, value.isFinite, value >= 0 else { return .text("") }
        return .number(value)
    }

    private static func dateCell(
        _ date: Date?,
        fallbackText: String?,
        calendar: Calendar
    ) -> XlsxCellValue {
        if let date, date.timeIntervalSinceReferenceDate.isFinite {
            return .dateSerial(XlsxReader.excelSerial(from: date, calendar: calendar))
        }
        if let fallbackText = fallbackText.trimmedNonEmpty {
            if let parsed = XlsxReader.parseDateYMD(fallbackText, calendar: calendar) {
                return .dateSerial(XlsxReader.excelSerial(from: parsed, calendar: calendar))
            }
            return .text(fallbackText)
        }
        return .text("")
    }

    private static func formatNodeDateTime(
        _ date: Date,
        includesTime: Bool,
        calendar: Calendar
    ) -> String {
        guard date.timeIntervalSinceReferenceDate.isFinite else { return "" }
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let y = comps.year ?? 0
        let m = comps.month ?? 0
        let d = comps.day ?? 0
        if includesTime {
            return String(format: "%04d-%02d-%02d %02d:%02d", y, m, d, comps.hour ?? 0, comps.minute ?? 0)
        }
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    private static func formatParties(
        _ references: [PartyReference],
        side: PartySide,
        personByID: [UUID: Person]
    ) -> String {
        references.compactMap { ref -> String? in
            guard ref.side == side, let person = personByID[ref.personId] else { return nil }
            if let role = ref.role {
                return "\(person.name)（\(role.label)）"
            }
            return person.name
        }.joined(separator: "、")
    }

    private static func formatHandlers(
        _ handlers: [CaseHandlerReference],
        roles: [CaseHandlerRole],
        personByID: [UUID: Person]
    ) -> String {
        handlers.compactMap { handler -> String? in
            guard roles.contains(handler.role),
                  let person = personByID[handler.personId] else { return nil }
            var parts: [String] = [person.name]
            if let firm = person.lawFirm.trimmedNonEmpty {
                parts.append("(\(firm))")
            }
            if let phone = person.phone.trimmedNonEmpty {
                parts.append(phone)
            }
            return parts.joined(separator: " ")
        }.joined(separator: "；")
    }

    private static func nextMilestoneText(
        in nodes: [Node],
        now: Date,
        calendar: Calendar
    ) -> String {
        let upcoming = nodes
            .filter { !$0.status.isTerminal }
            .sorted { lhs, rhs in
                if lhs.end != rhs.end { return lhs.end < rhs.end }
                if lhs.start != rhs.start { return lhs.start < rhs.start }
                return lhs.title < rhs.title
            }
        guard let next = upcoming.first else { return "" }
        let dateText = formatNodeDateTime(next.end, includesTime: next.includesTime, calendar: calendar)
        if next.isOverdue(relativeTo: now, calendar: calendar) {
            return "\(dateText) \(next.title)（\(next.deadlineCountdownLabel(relativeTo: now, calendar: calendar))）"
        }
        return "\(dateText) \(next.title)"
    }
}
