import SwiftUI

/// 案件台账导入预览：解析一次 workbook，选项变化时只重算纯函数 plan。
struct CaseLedgerImportSheet: View {
    let store: AppStore
    let payload: PendingLedgerImport

    @Environment(\.dismiss) private var dismiss

    @State private var workbook: XlsxWorkbook?
    @State private var parseError: String?
    @State private var ourEntityKeyword = ""
    @State private var importMode: CaseLedgerImportMode = .mergeByKey
    @State private var createInitialNodeWhenEmpty = true
    @State private var skipClosedCases = false
    @State private var skipHiddenRows = false
    @State private var replaceDemoData = false
    @State private var plan: CaseLedgerImportPlan?
    @State private var previewReferenceDate = Date()
    @State private var didInitialize = false
    @State private var isInitialLoadInProgress = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            if let parseError {
                errorState(parseError)
            } else if let plan {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        kpiStrip(plan)
                        optionsBar(plan)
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

            Divider()
            footer
        }
        .frame(width: 680)
        .frame(minHeight: 520, maxHeight: 760)
        .onAppear(perform: loadWorkbook)
        .onChange(of: ourEntityKeyword) { _, _ in recomputePlanAfterInitialization() }
        .onChange(of: importMode) { _, _ in recomputePlanAfterInitialization() }
        .onChange(of: createInitialNodeWhenEmpty) { _, _ in recomputePlanAfterInitialization() }
        .onChange(of: skipClosedCases) { _, _ in recomputePlanAfterInitialization() }
        .onChange(of: skipHiddenRows) { _, _ in recomputePlanAfterInitialization() }
        .onChange(of: replaceDemoData) { _, _ in recomputePlanAfterInitialization() }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("导入案件台账 (.xlsx)")
                    .font(.headline)
                Text(payload.fileName)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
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
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private func kpiStrip(_ plan: CaseLedgerImportPlan) -> some View {
        HStack(spacing: 8) {
            kpiPill("新建案件", value: plan.newProjectCount, tint: .blue)
            kpiPill("合并更新", value: plan.updatedProjectCount, tint: .purple)
            kpiPill("提取节点", value: plan.extractedNodeCount, tint: .teal)
            kpiPill("新增人员", value: plan.newPersonNames.count, tint: .green)
            kpiPill("已结案", value: plan.archivedRowCount, tint: .orange)
        }
    }

    private func kpiPill(_ title: String, value: Int, tint: Color) -> some View {
        VStack(spacing: 2) {
            Text("\(value)")
                .font(.system(size: 18, weight: .semibold, design: .rounded))
                .foregroundStyle(tint)
                .monospacedDigit()
            Text(title)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 54)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(tint.opacity(0.14), lineWidth: 1)
        }
    }

    private func optionsBar(_ plan: CaseLedgerImportPlan) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("我方主体")
                    .font(.system(size: 11.5, weight: .medium))
                    .frame(width: 64, alignment: .leading)
                TextField(
                    "我方主体",
                    text: $ourEntityKeyword,
                    prompt: Text("我方主体（用于自动标记我方/对方与利害冲突扫描）")
                )
                .textFieldStyle(.roundedBorder)
            }

            HStack(spacing: 14) {
                Picker("导入方式", selection: $importMode) {
                    ForEach(CaseLedgerImportMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.menu)
                .fixedSize()

                Spacer(minLength: 8)

                Toggle("无重要节点时生成初始阶段节点", isOn: $createInitialNodeWhenEmpty)
                    .toggleStyle(.checkbox)
            }

            if plan.totalClosedRowsInWorkbook > 0
                || plan.totalHiddenRowsInWorkbook > 0
                || store.hasBuiltInDemoProjects {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    if plan.totalClosedRowsInWorkbook > 0 {
                        Toggle(
                            "跳过已结案（\(plan.totalClosedRowsInWorkbook) 件）",
                            isOn: $skipClosedCases
                        )
                        .toggleStyle(.checkbox)
                    }
                    if plan.totalHiddenRowsInWorkbook > 0 {
                        Toggle(
                            "仅导入 Excel 可见行（跳过 \(plan.totalHiddenRowsInWorkbook) 隐藏行）",
                            isOn: $skipHiddenRows
                        )
                        .toggleStyle(.checkbox)
                    }
                    if store.hasBuiltInDemoProjects {
                        Toggle("导入前清除内置示范案", isOn: $replaceDemoData)
                            .toggleStyle(.checkbox)
                    }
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

    private func warningsBanner(_ warnings: [String]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("导入提示", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 11.5, weight: .semibold))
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
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("案件预览")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Text("显示前 \(min(50, plan.rows.count)) / \(plan.rows.count) 件")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(plan.rows.prefix(50))) { row in
                        previewRow(row)
                        Divider()
                    }
                }
            }
            .frame(maxHeight: 280)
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
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(row.archiveNumber ?? "无档案号")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                    let merges = row.matchedExistingProjectID != nil
                        || row.mergesIntoEarlierBatchRow
                    badge(
                        merges ? "合并" : "新建",
                        tint: merges ? .orange : .blue
                    )
                }
                Text(row.caseName)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                Text(partySummary(row.parties))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 3) {
                Text(row.isArchived ? "已结案" : "在办")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(row.isArchived ? Color.secondary : Color.accentColor)
                Text("\(row.nodes.count) 个节点")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
    }

    private func badge(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.1), in: Capsule())
    }

    private func partySummary(_ parties: [ParsedLedgerParty]) -> String {
        let plaintiffs = parties
            .filter { $0.role == .plaintiff }
            .map(\.name)
        let defendants = parties
            .filter { $0.role == .defendant || $0.role == .thirdParty }
            .map(\.name)
        var pieces: [String] = []
        if !plaintiffs.isEmpty {
            pieces.append("原告：" + plaintiffs.joined(separator: "、"))
        }
        if !defendants.isEmpty {
            pieces.append("被告：" + defendants.joined(separator: "、"))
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

    private var footer: some View {
        HStack(spacing: 10) {
            if let plan, !plan.rows.isEmpty {
                Text("共 \(plan.rows.count) 件案件待导入")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("取消") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)

            Button("确认导入（\(plan?.rows.count ?? 0) 件）") {
                guard let plan else { return }
                _ = store.applyCaseLedgerImport(plan)
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .disabled(plan == nil || plan?.rows.isEmpty == true)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func loadWorkbook() {
        guard !didInitialize else { return }
        isInitialLoadInProgress = true
        do {
            let parsed = try XlsxReader.read(data: payload.data)
            workbook = parsed
            let detected = CaseLedgerCodec.detectDefaultOurEntity(in: parsed) ?? ""
            ourEntityKeyword = detected
            replaceDemoData = store.hasBuiltInDemoProjects
                && !store.data.projects.contains(where: \.hasLedgerMetadata)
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
        options.createInitialNodeWhenEmpty = createInitialNodeWhenEmpty
        options.skipClosedCases = skipClosedCases
        options.skipHiddenRows = skipHiddenRows
        options.replaceDemoData = replaceDemoData
        options.referenceDate = previewReferenceDate
        plan = CaseLedgerCodec.planImport(
            workbook: workbook,
            fileName: payload.fileName,
            existingData: store.data,
            options: options
        )
    }
}
