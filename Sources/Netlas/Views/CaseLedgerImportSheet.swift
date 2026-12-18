import SwiftUI

/// 历史手工案件台账一次性结构化迁移导入预览：解析一次 workbook，选项变化时只重算纯函数 plan。
struct CaseLedgerImportSheet: View {
    let store: AppStore
    let payload: PendingLedgerImport

    @Environment(\.dismiss) private var dismiss

    @State private var workbook: XlsxWorkbook?
    @State private var parseError: String?
    @State private var ourEntityKeyword = ""
    @State private var ourEntityAliasesText = ""
    @State private var importMode: CaseLedgerImportMode = .mergeByKey
    @State private var importHandlers = true
    @State private var createInitialNodeWhenEmpty = true
    @State private var skipClosedCases = false
    @State private var skipHiddenRows = false
    @State private var replaceDemoData = false
    @State private var onlyShowAnomalyRows = false
    @State private var selectedAnomalyKind: LedgerImportAnomaly.Kind?
    @State private var plan: CaseLedgerImportPlan?
    @State private var previewReferenceDate = Date()
    @State private var didInitialize = false
    @State private var isInitialLoadInProgress = false

    private static let previewRowCap = 200

    var body: some View {
        ModalSheetChrome {
            header
        } content: {
            if let parseError {
                errorState(parseError)
            } else if let plan {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        kpiStrip(plan)
                        optionsBar(plan)
                        if !plan.anomalies.isEmpty {
                            anomalyReviewCard(plan)
                        }
                        if !plan.warnings.isEmpty {
                            warningsBanner(plan.warnings)
                        }
                        previewSection(plan)
                    }
                    .padding(16)
                }
            } else {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在读取工作簿…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } footer: {
            ModalSheetConfirmFooter(
                primaryTitle: "确认迁入（\(plan?.rows.count ?? 0) 件）",
                primaryDisabled: plan == nil || plan?.rows.isEmpty == true,
                primaryDefaultAction: false,
                onCancel: { dismiss() },
                onPrimary: {
                    guard let plan else { return }
                    _ = store.applyCaseLedgerImport(plan)
                    dismiss()
                }
            ) {
                if let plan, !plan.rows.isEmpty {
                    Text("共 \(plan.rows.count) 件案件待迁入，整批支持 ⌘Z 一次撤销")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 760)
        .frame(minHeight: 560, maxHeight: 800)
        .onAppear(perform: loadWorkbook)
        .onChange(of: ourEntityKeyword) { _, _ in recomputePlanAfterInitialization() }
        .onChange(of: ourEntityAliasesText) { _, _ in recomputePlanAfterInitialization() }
        .onChange(of: importMode) { _, _ in recomputePlanAfterInitialization() }
        .onChange(of: importHandlers) { _, _ in recomputePlanAfterInitialization() }
        .onChange(of: createInitialNodeWhenEmpty) { _, _ in recomputePlanAfterInitialization() }
        .onChange(of: skipClosedCases) { _, _ in recomputePlanAfterInitialization() }
        .onChange(of: skipHiddenRows) { _, _ in recomputePlanAfterInitialization() }
        .onChange(of: replaceDemoData) { _, _ in recomputePlanAfterInitialization() }
    }

    // MARK: - Header & KPIs

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("迁移导入历史案件台账 (.xlsx)")
                    .font(.headline)
                Text("一次性结构化清洗迁入 Netlas：自动拆分审级历程、归并主体简称、提取代理律师/标的财务/红字风险并输出异常审查清单。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(payload.fileName)
                    .font(NetlasTheme.TypeScale.monoCaption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            if let workbook {
                Text("\(workbook.sheets.count) 个工作表")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.05), in: Capsule())
            }
        }
    }

    private func kpiStrip(_ plan: CaseLedgerImportPlan) -> some View {
        HStack(spacing: 8) {
            kpiPill("新建案件", value: plan.newProjectCount, tint: .blue)
            kpiPill("合并更新", value: plan.updatedProjectCount, tint: .purple)
            kpiPill("履行监控", value: plan.monitoringRowCount, tint: .teal)
            kpiPill("提取节点", value: plan.extractedNodeCount, tint: .indigo)
            kpiPill("新增人员", value: plan.newPersonNames.count, tint: .green)
            kpiPill("已结归档", value: plan.archivedRowCount, tint: .orange)
        }
    }

    private func kpiPill(_ title: String, value: Int, tint: Color) -> some View {
        VStack(spacing: 2) {
            Text("\(value)")
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .foregroundStyle(tint)
                .monospacedDigit()
            Text(title)
                .font(NetlasTheme.TypeScale.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 52)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(tint.opacity(0.14), lineWidth: 1)
        }
    }

    // MARK: - Options

    private func optionsBar(_ plan: CaseLedgerImportPlan) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text("我方主体")
                    .font(NetlasTheme.TypeScale.bodySmallMedium)
                    .lineLimit(1)
                    .frame(width: 78, alignment: .leading)
                TextField(
                    "我方主体",
                    text: $ourEntityKeyword,
                    prompt: Text("我方主体全称（用于自动标记我方/对方与利害冲突扫描）")
                )
                .textFieldStyle(.roundedBorder)
            }

            HStack(spacing: 8) {
                Text("我方简称/别名")
                    .font(NetlasTheme.TypeScale.bodySmallMedium)
                    .lineLimit(1)
                    .frame(width: 78, alignment: .leading)
                TextField(
                    "我方简称 / 别名归并",
                    text: $ourEntityAliasesText,
                    prompt: Text("逗号或顿号分隔，如：苏安（自动归并到我方主体并保留别名）")
                )
                .textFieldStyle(.roundedBorder)
            }

            HStack(spacing: 8) {
                Text("导入方式")
                    .font(NetlasTheme.TypeScale.bodySmallMedium)
                    .lineLimit(1)
                    .frame(width: 78, alignment: .leading)

                Picker("导入方式", selection: $importMode) {
                    ForEach(CaseLedgerImportMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()

                Spacer(minLength: 8)

                HStack(spacing: 14) {
                    Toggle("提取律师与项目联系人", isOn: $importHandlers)
                        .toggleStyle(.checkbox)

                    Toggle("无节点时补初始节点", isOn: $createInitialNodeWhenEmpty)
                        .toggleStyle(.checkbox)
                }
                .font(.system(size: 11))
            }

            if plan.totalClosedRowsInWorkbook > 0
                || plan.totalHiddenRowsInWorkbook > 0
                || store.hasBuiltInDemoProjects {
                Divider()
                HStack(spacing: 16) {
                    if plan.totalClosedRowsInWorkbook > 0 {
                        Toggle(
                            "跳过已结案（\(plan.totalClosedRowsInWorkbook) 件）",
                            isOn: $skipClosedCases
                        )
                        .toggleStyle(.checkbox)
                    }
                    if plan.totalHiddenRowsInWorkbook > 0 {
                        Toggle(
                            "仅导入可见行（跳过 \(plan.totalHiddenRowsInWorkbook) 隐藏行）",
                            isOn: $skipHiddenRows
                        )
                        .toggleStyle(.checkbox)
                    }
                    if store.hasBuiltInDemoProjects {
                        Toggle("导入前清除内置示范案", isOn: $replaceDemoData)
                            .toggleStyle(.checkbox)
                    }
                    Spacer(minLength: 0)
                }
                .font(.system(size: 11))
            }
        }
        .padding(12)
        .background(
            Color.primary.opacity(0.035),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.secondary.opacity(0.14), lineWidth: 1)
        }
    }

    // MARK: - Anomaly Review Checklist

    private func anomalyReviewCard(_ plan: CaseLedgerImportPlan) -> some View {
        let counts = anomalyCategoryCounts(in: plan.anomalies)
        let affectedRows = plan.rows.filter { !$0.anomalies.isEmpty }.count

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label(
                    "异常与清洗审查清单（\(plan.anomalies.count) 项 · \(affectedRows) 案）",
                    systemImage: "checklist"
                )
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.orange)

                Spacer()

                if selectedAnomalyKind != nil {
                    Button("清除分类筛选") {
                        selectedAnomalyKind = nil
                    }
                    .buttonStyle(.plain)
                    .font(NetlasTheme.TypeScale.caption)
                    .foregroundStyle(Color.accentColor)
                } else {
                    Text("点击下方分类可筛选对应异常行")
                        .font(NetlasTheme.TypeScale.caption)
                        .foregroundStyle(.secondary)
                }
            }

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 138), spacing: 6)],
                alignment: .leading,
                spacing: 6
            ) {
                ForEach(counts, id: \.kind) { entry in
                    let isSelected = selectedAnomalyKind == entry.kind
                    let tint = anomalyTint(entry.kind)
                    Button {
                        selectedAnomalyKind = isSelected ? nil : entry.kind
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(tint)
                                .frame(width: 6, height: 6)
                            Text(anomalyShortLabel(entry.kind))
                                .font(NetlasTheme.TypeScale.caption.weight(isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? tint : .primary)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            Text("\(entry.count)")
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(tint)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4.5)
                        .background(
                            tint.opacity(isSelected ? 0.22 : 0.09),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(
                                    tint.opacity(isSelected ? 0.65 : 0.20),
                                    lineWidth: isSelected ? 1.5 : 1
                                )
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help(isSelected ? "再次点击清除筛选" : "仅显示包含「\(anomalyShortLabel(entry.kind))」的案件")
                }
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.22), lineWidth: 1)
        }
    }

    private func anomalyCategoryCounts(
        in anomalies: [LedgerImportAnomaly]
    ) -> [(kind: LedgerImportAnomaly.Kind, count: Int)] {
        var countsByKind: [LedgerImportAnomaly.Kind: Int] = [:]
        for item in anomalies {
            countsByKind[item.kind, default: 0] += 1
        }
        return LedgerImportAnomaly.Kind.allCases.compactMap { kind in
            guard let count = countsByKind[kind], count > 0 else { return nil }
            return (kind: kind, count: count)
        }
    }

    private func anomalyShortLabel(_ kind: LedgerImportAnomaly.Kind) -> String {
        switch kind {
        case .closedMissingDate: return "结案缺日期"
        case .blankClosedFlag: return "结案状态为空"
        case .nonDateClosedNote: return "撤诉/结案说明提取"
        case .undatedMilestone: return "无日期节点"
        case .chronologySuspect: return "时间顺序存疑"
        case .placeholderFiltered: return "已过滤 / 占位符"
        case .aliasMerged: return "简称已归并"
        case .visibleClosedFilterMismatch: return "已结案但未隐藏"
        }
    }

    private func anomalyTint(_ kind: LedgerImportAnomaly.Kind) -> Color {
        switch kind {
        case .chronologySuspect: return .red
        case .closedMissingDate, .blankClosedFlag, .undatedMilestone: return .orange
        case .nonDateClosedNote: return .blue
        case .aliasMerged: return .teal
        case .visibleClosedFilterMismatch: return .purple
        case .placeholderFiltered: return .secondary
        }
    }

    // MARK: - Warnings & Preview

    private func warningsBanner(_ warnings: [String]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("导入提示", systemImage: "exclamationmark.triangle.fill")
                .font(NetlasTheme.TypeScale.bodySmallSemibold)
                .foregroundStyle(.orange)
            ForEach(Array(warnings.enumerated()), id: \.offset) { _, warning in
                Text(warning)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.2), lineWidth: 1)
        }
    }

    private func previewSection(_ plan: CaseLedgerImportPlan) -> some View {
        let anomalyRowsCount = plan.rows.filter { !$0.anomalies.isEmpty }.count
        let filteredRows: [CaseLedgerParsedRow] = {
            if let selectedAnomalyKind {
                return plan.rows.filter { row in
                    row.anomalies.contains { $0.kind == selectedAnomalyKind }
                }
            }
            if onlyShowAnomalyRows {
                return plan.rows.filter { !$0.anomalies.isEmpty }
            }
            return plan.rows
        }()
        let displayed = Array(filteredRows.prefix(Self.previewRowCap))

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text("案件预览")
                    .font(NetlasTheme.TypeScale.bodySemibold)

                if let selectedAnomalyKind {
                    let tint = anomalyTint(selectedAnomalyKind)
                    Button {
                        self.selectedAnomalyKind = nil
                    } label: {
                        HStack(spacing: 4) {
                            Text("已按「\(anomalyShortLabel(selectedAnomalyKind))」筛选")
                                .font(NetlasTheme.TypeScale.caption)
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundStyle(tint)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(tint.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                } else if anomalyRowsCount > 0 {
                    Toggle("仅显示需复核的异常行（\(anomalyRowsCount)）", isOn: $onlyShowAnomalyRows)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11))
                }

                Spacer()

                Text("显示 \(displayed.count) / \(filteredRows.count) 件")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            LazyVStack(spacing: 0) {
                if displayed.isEmpty {
                    Text("当前筛选条件下无匹配案件")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(24)
                } else {
                    ForEach(displayed) { row in
                        previewRow(row)
                        if row.id != displayed.last?.id {
                            Divider()
                        }
                    }
                }
            }
            .background(
                Color.primary.opacity(0.025),
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color.secondary.opacity(0.14), lineWidth: 1)
            }
        }
    }

    private func previewRow(_ row: CaseLedgerParsedRow) -> some View {
        let merges = row.matchedExistingProjectID != nil || row.mergesIntoEarlierBatchRow
        let statusTint: Color = switch row.caseStatus {
        case .active: .blue
        case .monitoring: .teal
        case .closed: .secondary
        }
        let showAnomalyMessages = onlyShowAnomalyRows || selectedAnomalyKind != nil
        let detailedAnomalies: [LedgerImportAnomaly] = {
            guard showAnomalyMessages else { return [] }
            if let selectedAnomalyKind {
                return row.anomalies.filter { $0.kind == selectedAnomalyKind }
            }
            return row.anomalies
        }()

        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 6) {
                Text(row.archiveNumber ?? "无档案号")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)

                badge(merges ? "合并" : "新建", tint: merges ? .orange : .blue)
                badge(row.caseStatus.label, tint: statusTint)

                if let projectName = row.businessProject.trimmedNonEmpty {
                    badge("项目：\(projectName)", tint: .indigo, maxWidth: 180)
                }

                if let claim = row.financials?.claimAmount {
                    let dirPrefix = row.financials?.direction.map { "\($0.label) " } ?? ""
                    let claimTint: Color = row.financials?.direction == .payable ? .orange : .green
                    badge("\(dirPrefix)\(formatCompactAmount(claim))", tint: claimTint)
                }

                Spacer(minLength: 6)

                Text("\(row.nodes.count) 节点")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            Text(row.caseName)
                .font(NetlasTheme.TypeScale.bodySemibold)
                .lineLimit(1)

            if !row.proceedings.isEmpty {
                let stageChain = row.proceedings.map(\.stage.label).joined(separator: " → ")
                let currentDocket = row.currentProceedingIndex
                    .flatMap { row.proceedings.indices.contains($0) ? row.proceedings[$0].caseNumber.trimmedNonEmpty : nil }
                    ?? row.proceedings.last?.caseNumber.trimmedNonEmpty
                let summaryLine = currentDocket.map { "\(stageChain)  ·  \($0)" } ?? stageChain
                Text(summaryLine)
                    .font(NetlasTheme.TypeScale.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Text(partySummary(row.parties))
                .font(NetlasTheme.TypeScale.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            if !row.riskHighlights.isEmpty {
                HStack(alignment: .top, spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(NetlasTheme.TypeScale.captionCompact)
                        .padding(.top, 1.5)
                    Text("风险提示：" + row.riskHighlights.joined(separator: "；"))
                        .font(NetlasTheme.TypeScale.caption)
                        .lineLimit(2)
                }
                .foregroundStyle(.red)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            if !row.anomalies.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(row.anomalies) { anomaly in
                            badge(anomalyShortLabel(anomaly.kind), tint: anomalyTint(anomaly.kind))
                                .help(anomaly.message)
                        }
                    }
                }
            }

            if !detailedAnomalies.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(detailedAnomalies) { anomaly in
                        HStack(alignment: .top, spacing: 5) {
                            Circle()
                                .fill(anomalyTint(anomaly.kind))
                                .frame(width: 5, height: 5)
                                .padding(.top, 4.5)
                            Text(anomaly.message)
                                .font(NetlasTheme.TypeScale.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Color.primary.opacity(0.03),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
    }

    private func badge(_ text: String, tint: Color, maxWidth: CGFloat? = nil) -> some View {
        Text(text)
            .font(NetlasTheme.TypeScale.captionCompact)
            .foregroundStyle(tint)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: maxWidth, alignment: .leading)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.11), in: Capsule())
            .fixedSize(horizontal: true, vertical: false)
    }

    private func formatCompactAmount(_ amount: Double) -> String {
        if amount >= 10_000 {
            let wan = amount / 10_000.0
            let formatted: String
            if abs(wan.rounded() - wan) < 0.005 {
                formatted = String(format: "%.0f", wan)
            } else if abs((wan * 10).rounded() - wan * 10) < 0.05 {
                formatted = String(format: "%.1f", wan)
            } else {
                formatted = String(format: "%.2f", wan)
            }
            return "¥\(formatted)万"
        }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = amount.rounded() == amount ? 0 : 2
        return "¥" + (formatter.string(from: NSNumber(value: amount)) ?? String(format: "%.0f", amount))
    }

    private func partySummary(_ parties: [ParsedLedgerParty]) -> String {
        let plaintiffs = parties
            .filter { [.plaintiff, .applicant, .appellant, .enforcementApplicant].contains($0.role) }
            .map(\.name)
        let defendants = parties
            .filter { [.defendant, .respondent, .appellee, .enforcementDebtor, .thirdParty].contains($0.role) }
            .map(\.name)
        var pieces: [String] = []
        if !plaintiffs.isEmpty {
            pieces.append("原告/申请方：" + plaintiffs.joined(separator: "、"))
        }
        if !defendants.isEmpty {
            pieces.append("被告/被申请方：" + defendants.joined(separator: "、"))
        }
        return pieces.isEmpty ? "未识别当事人" : pieces.joined(separator: "  ·  ")
    }

    private func errorState(_ message: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 28))
                .foregroundStyle(.orange)
            Text("无法读取案件台账")
                .font(.headline)
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 480)
            Text("请确认文件是 Excel / WPS 导出的标准 .xlsx，且包含「诉讼登记」或「破产案件登记」工作表。")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 480)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(28)
    }

    private func parsedAliases() -> [String] {
        ourEntityAliasesText
            .components(separatedBy: CharacterSet(charactersIn: ",，、;；\n"))
            .compactMap(\.trimmedNonEmpty)
    }

    private func loadWorkbook() {
        guard !didInitialize else { return }
        isInitialLoadInProgress = true
        do {
            let parsed = try XlsxReader.read(data: payload.data)
            workbook = parsed
            let detected = CaseLedgerCodec.detectDefaultOurEntity(in: parsed) ?? ""
            ourEntityKeyword = detected
            if detected.contains("苏州工业设备安装") {
                ourEntityAliasesText = "苏安"
            }
            replaceDemoData = store.hasBuiltInDemoProjects
                && !store.data.projects.contains {
                    !AppData.builtInDemoProjectNames.contains($0.name) && $0.hasLedgerMetadata
                }
            recomputePlan()
        } catch {
            if let localized = error as? LocalizedError,
               let description = localized.errorDescription {
                parseError = description
            } else {
                parseError = error.localizedDescription
            }
        }
        didInitialize = true
        DispatchQueue.main.async {
            isInitialLoadInProgress = false
        }
    }

    private func recomputePlanAfterInitialization() {
        guard didInitialize, !isInitialLoadInProgress else { return }
        recomputePlan()
    }

    private func recomputePlan() {
        guard let workbook else { return }
        var options = CaseLedgerImportOptions()
        options.mode = importMode
        options.ourEntityKeyword = ourEntityKeyword
        options.ourEntityAliases = parsedAliases()
        options.importHandlers = importHandlers
        options.createInitialNodeWhenEmpty = createInitialNodeWhenEmpty
        options.skipClosedCases = skipClosedCases
        options.skipHiddenRows = skipHiddenRows
        options.replaceDemoData = replaceDemoData
        options.referenceDate = previewReferenceDate
        let nextPlan = CaseLedgerCodec.planImport(
            workbook: workbook,
            fileName: payload.fileName,
            existingData: store.data,
            options: options
        )
        plan = nextPlan
        if let selectedAnomalyKind,
           !nextPlan.anomalies.contains(where: { $0.kind == selectedAnomalyKind }) {
            self.selectedAnomalyKind = nil
        }
    }
}
