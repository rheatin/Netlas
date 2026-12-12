import AppKit
import SwiftUI

/// 编辑器内的当事人草稿行：要么引用人员库已有人员，要么是待新建的人员姓名。
struct PartyDraft: Identifiable, Equatable {
    var id = UUID()
    var personId: UUID?
    var newName: String = ""
    var isNew: Bool
    var role: PartyRole?
    var side: PartySide?
}

/// 编辑器内的审级/程序记录草稿行。
struct ProceedingDraft: Identifiable, Equatable {
    var id = UUID()
    var stage: ProceedingStage = .firstInstance
    var caseNumber: String = ""
    var court: String = ""
    var filingDateText: String = ""
    var closedDateText: String = ""
    var closureMethod: ClosureMethod? = nil
    var note: String = ""
}

/// 编辑器内的经办人员（代理律师 / 内部项目联系人）草稿行。
struct HandlerDraft: Identifiable, Equatable {
    var id = UUID()
    var personId: UUID? = nil
    var isNew: Bool = false
    var newName: String = ""
    var phone: String = ""
    var lawFirm: String = ""
    var role: CaseHandlerRole = .ourLawyer
    var note: String = ""
}

/// 新建 / 编辑案件（项目）弹窗。
/// 传入 `project == nil` 时创建新案件；传入已有 `Project` 时进入编辑态，支持状态流转与删除。
struct ProjectEditorSheet: View {
    let store: AppStore
    let project: Project?

    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var archiveNumber: String
    @State private var caseStatus: CaseLifecycleStatus
    @State private var businessProject: String
    @State private var causeOfAction: String
    @State private var registrationUnit: String
    @State private var registrationUnitClosed: Bool
    @State private var registrationDateText: String

    @State private var caseNumber: String
    @State private var court: String
    @State private var proceedingDrafts: [ProceedingDraft]
    @State private var currentProceedingID: UUID?

    @State private var partyDrafts: [PartyDraft]
    @State private var handlerDrafts: [HandlerDraft]

    @State private var showFinancials: Bool
    @State private var financialDirection: PaymentDirection?
    @State private var claimAmountText: String
    @State private var frozenAmountText: String
    @State private var fulfilledAmountText: String
    @State private var attorneyFeeNote: String

    @State private var showDetailsAndRisks: Bool
    @State private var caseSummary: String
    @State private var riskHighlightsText: String
    @State private var extraNote: String

    @State private var color: ProjectColor
    @State private var customHSB: HSBColor
    @State private var isArchived: Bool
    @State private var folderPath: String?
    @State private var folderBookmarkData: Data?
    @State private var selectedBlueprintID: String?
    private enum DateFieldFocus: Hashable {
        case registrationDate
        case proceedingFiling(UUID)
        case proceedingClosed(UUID)
    }

    @State private var showDeleteConfirm = false
    @State private var liveConflicts: [InterestConflict] = []
    @FocusState private var focusedDateField: DateFieldFocus?
    @State private var openCalendarField: DateFieldFocus?

    init(store: AppStore, project: Project? = nil) {
        self.store = store
        self.project = project
        let isLegalTemplate = store.data.workspaceTemplate == .legal

        _name = State(initialValue: project?.name ?? "")
        if let project {
            _archiveNumber = State(initialValue: project.archiveNumber ?? project.ledgerArchiveNumber ?? "")
        } else {
            _archiveNumber = State(initialValue: isLegalTemplate ? store.nextArchiveNumber() : "")
        }
        _caseStatus = State(initialValue: project?.caseStatus ?? .active)
        _businessProject = State(initialValue: project?.businessProject ?? "")
        _causeOfAction = State(initialValue: project?.causeOfAction ?? project?.ledgerCauseOfAction ?? "")
        _registrationUnit = State(initialValue: project?.registrationUnit ?? "")
        _registrationUnitClosed = State(initialValue: project?.registrationUnitClosed ?? false)
        let initialRegDateText = project?.registrationDate.map { XlsxReader.formatDateYMD($0) }
            ?? project?.ledgerRegistrationDate.trimmedNonEmpty
            ?? ""
        _registrationDateText = State(initialValue: initialRegDateText)

        _caseNumber = State(initialValue: project?.effectiveCaseNumber ?? project?.caseNumber ?? "")
        _court = State(initialValue: project?.effectiveCourt ?? project?.court ?? "")

        let initialProceedings: [ProceedingDraft]
        let initialCurrentProcID: UUID?
        if let project, !project.proceedings.isEmpty {
            initialProceedings = project.proceedings.map { proc in
                ProceedingDraft(
                    id: proc.id,
                    stage: proc.stage,
                    caseNumber: proc.caseNumber ?? "",
                    court: proc.court ?? "",
                    filingDateText: proc.filingDate.map { XlsxReader.formatDateYMD($0) } ?? "",
                    closedDateText: proc.closedDate.map { XlsxReader.formatDateYMD($0) } ?? "",
                    closureMethod: proc.closureMethod,
                    note: proc.note ?? ""
                )
            }
            initialCurrentProcID = project.currentProceeding?.id
        } else if isLegalTemplate,
                  let project,
                  project.caseNumber.trimmedNonEmpty != nil || project.court.trimmedNonEmpty != nil {
            let seeded = ProceedingDraft(
                stage: ProceedingStage.infer(
                    from: project.ledgerCaseStage ?? project.caseNumber ?? "一审"
                ),
                caseNumber: project.caseNumber ?? "",
                court: project.court ?? ""
            )
            initialProceedings = [seeded]
            initialCurrentProcID = seeded.id
        } else {
            initialProceedings = []
            initialCurrentProcID = nil
        }
        _proceedingDrafts = State(initialValue: initialProceedings)
        _currentProceedingID = State(initialValue: initialCurrentProcID)

        if let project, !project.parties.isEmpty {
            _partyDrafts = State(initialValue: project.parties.map {
                PartyDraft(personId: $0.personId, isNew: false, role: $0.role, side: $0.side)
            })
        } else if let legacyName = project?.clientName, !legacyName.isEmpty {
            // 迁移前数据：旧单当事人以「待新建」草稿呈现，保存时正式入人员库。
            _partyDrafts = State(initialValue: [
                PartyDraft(newName: legacyName, isNew: true, role: project?.partyRole, side: project?.partySide)
            ])
        } else {
            _partyDrafts = State(initialValue: [])
        }

        if let project, !project.handlers.isEmpty {
            _handlerDrafts = State(initialValue: project.handlers.map { handler in
                HandlerDraft(
                    personId: handler.personId,
                    isNew: false,
                    role: handler.role,
                    note: handler.note ?? ""
                )
            })
        } else {
            _handlerDrafts = State(initialValue: [])
        }

        let fin = project?.financials
        _showFinancials = State(initialValue: fin != nil && fin?.isEmpty == false)
        _financialDirection = State(initialValue: fin?.direction)
        _claimAmountText = State(initialValue: Self.formatEditableAmount(fin?.claimAmount))
        _frozenAmountText = State(initialValue: Self.formatEditableAmount(fin?.frozenAmount))
        _fulfilledAmountText = State(initialValue: Self.formatEditableAmount(fin?.fulfilledAmount))
        _attorneyFeeNote = State(initialValue: fin?.attorneyFeeNote ?? "")

        let initialSummary = project?.caseSummary ?? project?.ledgerCaseSummary ?? ""
        let initialRisks = project?.riskHighlights ?? []
        let initialExtra = project?.extraNote ?? project?.ledgerExtraNote ?? ""
        _showDetailsAndRisks = State(
            initialValue: !initialSummary.isEmpty || !initialRisks.isEmpty || !initialExtra.isEmpty
        )
        _caseSummary = State(initialValue: initialSummary)
        _riskHighlightsText = State(initialValue: initialRisks.joined(separator: "\n"))
        _extraNote = State(initialValue: initialExtra)

        _color = State(initialValue: project?.color ?? .blue)
        if let hex = project?.customColorHex, let parsed = HSBColor(hex: hex) {
            _customHSB = State(initialValue: parsed)
        } else {
            // 默认自选色：暖橙红 #E85C29，与 app 暖色设计语言一致。
            _customHSB = State(
                initialValue: HSBColor(hex: "#E85C29")
                    ?? HSBColor(hue: 0.0445, saturation: 0.8232, brightness: 0.9098)
            )
        }
        _isArchived = State(initialValue: project?.isArchived ?? false)
        _folderPath = State(initialValue: project?.folderPath)
        _folderBookmarkData = State(initialValue: project?.folderBookmarkData)
    }

    private var isEditing: Bool { project != nil }
    private var isLegal: Bool { store.data.workspaceTemplate == .legal }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedArchiveNumber: String {
        archiveNumber.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isArchiveNumberDuplicate: Bool {
        guard isLegal, !trimmedArchiveNumber.isEmpty else { return false }
        return !store.isArchiveNumberAvailable(trimmedArchiveNumber, excludingProjectID: project?.id)
    }

    private var hasInvalidDateInputs: Bool {
        guard isLegal else { return false }
        if !Self.isValidOptionalDate(registrationDateText) { return true }
        return proceedingDrafts.contains {
            !Self.isValidOptionalDate($0.filingDateText)
                || !Self.isValidOptionalDate($0.closedDateText)
        }
    }

    private var canSave: Bool {
        !trimmedName.isEmpty && !isArchiveNumberDuplicate && !hasInvalidDateInputs
    }

    private var vocabulary: DomainVocabulary { store.vocabulary }

    private var selectedBlueprint: WorkflowBlueprint? {
        selectedBlueprintID.flatMap { id in
            vocabulary.workflowBlueprints.first { $0.id == id }
        }
    }

    private var boundFolder: URL? {
        DocumentStoreService.resolveFolder(path: folderPath, bookmarkData: folderBookmarkData)
    }

    private func matchedExistingPersonID(forNewName rawName: String) -> UUID? {
        guard let trimmed = rawName.trimmedNonEmpty else { return nil }
        return store.data.persons.first { person in
            if person.name.trimmingCharacters(in: .whitespacesAndNewlines)
                .localizedCaseInsensitiveCompare(trimmed) == .orderedSame {
                return true
            }
            return person.aliases.contains { alias in
                alias.trimmingCharacters(in: .whitespacesAndNewlines)
                    .localizedCaseInsensitiveCompare(trimmed) == .orderedSame
            }
        }?.id
    }

    private var resolvedDraftPartiesForCheck: [PartyReference] {
        partyDrafts.compactMap { draft in
            let personID = draft.isNew
                ? matchedExistingPersonID(forNewName: draft.newName)
                : draft.personId
            guard let personID else { return nil }
            return PartyReference(personId: personID, role: draft.role, side: draft.side)
        }
    }

    private var resolvedDraftHandlersForCheck: [CaseHandlerReference] {
        handlerDrafts.compactMap { draft in
            let personID = draft.isNew
                ? matchedExistingPersonID(forNewName: draft.newName)
                : draft.personId
            guard let personID else { return nil }
            return CaseHandlerReference(personId: personID, role: draft.role, note: draft.note.trimmedNonEmpty)
        }
    }

    private var substantiveConflicts: [InterestConflict] {
        liveConflicts.filter { !$0.isSoftHint }
    }

    private var lawyerSoftHints: [InterestConflict] {
        liveConflicts.filter(\.isSoftHint)
    }

    private var sortedLitigationPersons: [Person] {
        store.data.persons.sorted { lhs, rhs in
            let lhsLitigant = lhs.kind != .lawyer && lhs.kind != .internalContact
            let rhsLitigant = rhs.kind != .lawyer && rhs.kind != .internalContact
            if lhsLitigant != rhsLitigant { return lhsLitigant }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private var sortedHandlerPersons: [Person] {
        store.data.persons.sorted { lhs, rhs in
            let lhsHandler = lhs.kind == .lawyer || lhs.kind == .internalContact
            let rhsHandler = rhs.kind == .lawyer || rhs.kind == .internalContact
            if lhsHandler != rhsHandler { return lhsHandler }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private var parsedRiskHighlights: [String] {
        riskHighlightsText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .compactMap(\.trimmedNonEmpty)
    }

    private func refreshLiveConflicts() {
        liveConflicts = store.interestConflictsForDraft(
            projectID: project?.id,
            draftParties: resolvedDraftPartiesForCheck,
            draftHandlers: resolvedDraftHandlersForCheck,
            draftName: name
        )
    }

    var body: some View {
        ModalSheetChrome {
            headerBar
        } content: {
            Form {
                coreIdentitySection

                if isLegal {
                    proceedingsSection
                }

                partiesSection

                if isLegal || !handlerDrafts.isEmpty {
                    handlersSection
                }

                if isLegal {
                    financialsSection
                    detailsAndRisksSection
                }

                if !isEditing {
                    blueprintSection
                }

                colorSection
                folderSection

                if let existing = project {
                    if !isLegal {
                        Section("状态") {
                            VStack(alignment: .leading, spacing: 4) {
                                Toggle("归档此\(vocabulary.projectNoun)", isOn: $isArchived)
                                Text("归档后默认从网络图与时间轴隐藏，仍可随时展开复盘")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    Section("危险区") {
                        Button("删除\(vocabulary.projectNoun)", role: .destructive) {
                            showDeleteConfirm = true
                        }
                        .confirmationDialog(
                            "删除「\(existing.name)」？",
                            isPresented: $showDeleteConfirm,
                            titleVisibility: .visible
                        ) {
                            Button("删除", role: .destructive) {
                                store.deleteProject(existing.id)
                                dismiss()
                            }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text("将同时删除该\(vocabulary.projectNoun)下所有节点与关联，可使用 ⌘Z 撤销")
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .animation(.easeInOut(duration: 0.22), value: color == .custom)
        } footer: {
            ModalSheetConfirmFooter(
                primaryTitle: isEditing ? "保存" : "创建",
                primaryDisabled: !canSave,
                onCancel: { dismiss() },
                onPrimary: save
            )
        }
        // 高度只给上限不给理想值：内容过高时 Form 内部滚动，页脚始终钉在 sheet 底部。
        .frame(width: isLegal ? 620 : 480)
        .frame(minHeight: isLegal ? 540 : nil, maxHeight: isLegal ? 780 : 740)
        .onAppear {
            refreshLiveConflicts()
        }
        .onChange(of: partyDrafts) { _, _ in
            refreshLiveConflicts()
        }
        .onChange(of: handlerDrafts) { _, _ in
            refreshLiveConflicts()
        }
        .onChange(of: name) { _, _ in
            refreshLiveConflicts()
        }
        .onChange(of: caseStatus) { _, newValue in
            isArchived = newValue.isArchivedEquivalent
            refreshLiveConflicts()
        }
        .onChange(of: isArchived) { _, _ in
            refreshLiveConflicts()
        }
        .onChange(of: store.dataRevision) { _, _ in
            refreshLiveConflicts()
        }
    }

    // MARK: - Core Identity & Lifecycle

    private var coreIdentitySection: some View {
        let businessProjects = store.availableBusinessProjects(in: store.data.projects)
        return Section("\(vocabulary.projectNoun)信息") {
            TextField(
                "\(vocabulary.projectNoun)名称",
                text: $name,
                prompt: Text("例：\(vocabulary.projectNoun)名称")
            )

            if isLegal {
                HStack(spacing: 8) {
                    TextField("档案号", text: $archiveNumber, prompt: Text("例：202612001（可留空）"))
                        .font(.system(.body, design: .monospaced))
                    if trimmedArchiveNumber.isEmpty || isArchiveNumberDuplicate {
                        Button("自动编号") {
                            archiveNumber = store.nextArchiveNumber()
                        }
                        .controlSize(.small)
                    }
                }
                if isArchiveNumberDuplicate {
                    Label(
                        "档案号「\(trimmedArchiveNumber)」已被其他案件使用，请更换或留空",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(.red)
                }

                Picker("办理状态", selection: $caseStatus) {
                    ForEach(CaseLifecycleStatus.allCases) { status in
                        Text(status.label).tag(status)
                    }
                }
                if caseStatus == .monitoring {
                    Text("「履行监控中」保持在办可见，适合调解/和解分期履行与执行跟踪。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if caseStatus == .closed {
                    Text("「已结归档」后默认从网络图与时间轴隐藏，仍可随时展开复盘。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 8) {
                    TextField(
                        "涉案工程/业务项目",
                        text: $businessProject,
                        prompt: Text("例：上海康桥镇超级充电站电力工程")
                    )
                    if !businessProjects.isEmpty {
                        Menu {
                            ForEach(businessProjects, id: \.name) { item in
                                Button("\(item.name) (\(item.count))") {
                                    businessProject = item.name
                                }
                            }
                        } label: {
                            Image(systemName: "chevron.down.circle")
                                .foregroundStyle(.secondary)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("从已有业务项目快速选用")
                    }
                }

                TextField("案由", text: $causeOfAction, prompt: Text("例：建设工程施工合同纠纷"))

                HStack(spacing: 10) {
                    TextField("登记单位", text: $registrationUnit, prompt: Text("例：二分公司 / 项管中心"))
                    Toggle("单位已注销", isOn: $registrationUnitClosed)
                        .toggleStyle(.checkbox)
                        .fixedSize()
                }

                HStack(spacing: 6) {
                    TextField(
                        "登记日期",
                        text: $registrationDateText,
                        prompt: Text("例：2026-04-15（支持 / . 年月日 或 8 位数字）")
                    )
                    .monospacedDigit()
                    .focused($focusedDateField, equals: .registrationDate)

                    calendarPopoverButton(
                        field: .registrationDate,
                        dateText: $registrationDateText
                    )
                }
                if !Self.isValidOptionalDate(registrationDateText)
                    && focusedDateField != .registrationDate {
                    Label(
                        "登记日期格式无效，支持 2026-04-15、2026/4/15、2026.4.15、20260415 或 2026年4月15日",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(.red)
                }
            } else {
                TextField(vocabulary.codeLabel, text: $caseNumber, prompt: Text(vocabulary.codePlaceholder))
                TextField(vocabulary.organizationLabel, text: $court, prompt: Text(vocabulary.organizationPlaceholder))
            }
        }
    }

    // MARK: - Proceedings

    private var proceedingsSection: some View {
        Section("审级与程序记录") {
            if proceedingDrafts.isEmpty {
                Text("尚未添加程序阶段，点击下方菜单 1 键添加一审、二审、保全或执行阶段。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach($proceedingDrafts) { $draft in
                    proceedingRow(draft: $draft)
                }
            }

            Menu {
                ForEach(ProceedingStage.allCases) { stage in
                    Button(stage.label) {
                        addProceeding(stage: stage)
                    }
                }
            } label: {
                Label("添加程序阶段", systemImage: "plus.circle")
            }
        }
    }

    private func proceedingRow(draft: Binding<ProceedingDraft>) -> some View {
        let rowID = draft.wrappedValue.id
        let isCurrent = (currentProceedingID ?? proceedingDrafts.last?.id) == rowID
        let filingField = DateFieldFocus.proceedingFiling(rowID)
        let closedField = DateFieldFocus.proceedingClosed(rowID)

        return draftSubCard {
            HStack(spacing: 8) {
                Button {
                    currentProceedingID = rowID
                } label: {
                    Image(systemName: isCurrent ? "star.fill" : "star")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.plain)
                .help(isCurrent ? "当前生效审级" : "设为当前生效审级")

                SubCardSelectButton(
                    title: draft.wrappedValue.stage.label,
                    popoverMinWidth: 164
                ) { dismiss in
                    ForEach(ProceedingStage.allCases) { stage in
                        CapsuleMenuOptionRow(
                            title: stage.label,
                            isSelected: draft.wrappedValue.stage == stage
                        ) {
                            draft.stage.wrappedValue = stage
                            dismiss()
                        }
                    }
                }
                .frame(width: 148)

                if isCurrent {
                    Text("当前")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                }

                Spacer(minLength: 4)

                Button {
                    removeProceeding(id: rowID)
                } label: {
                    Image(systemName: "minus.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("移除此程序阶段")
            }

            HStack(alignment: .top, spacing: 10) {
                subCardField("案号") {
                    subCardInputSurface {
                        TextField("", text: draft.caseNumber, prompt: Text("如 (2026)苏05民初123号"))
                            .labelsHidden()
                            .textFieldStyle(.plain)
                    }
                }
                .frame(maxWidth: .infinity)

                subCardField("法院 / 机构") {
                    subCardInputSurface {
                        TextField("", text: draft.court, prompt: Text("管辖法院或仲裁委"))
                            .labelsHidden()
                            .textFieldStyle(.plain)
                    }
                }
                .frame(width: 210)
            }

            HStack(alignment: .top, spacing: 10) {
                subCardField("立案日期") {
                    subCardInputSurface(
                        isInvalid: !Self.isValidOptionalDate(draft.wrappedValue.filingDateText)
                            && focusedDateField != filingField
                    ) {
                        HStack(spacing: 4) {
                            TextField("", text: draft.filingDateText, prompt: Text("yyyy-MM-dd"))
                                .labelsHidden()
                                .textFieldStyle(.plain)
                                .monospacedDigit()
                                .focused($focusedDateField, equals: filingField)
                            calendarPopoverButton(field: filingField, dateText: draft.filingDateText)
                        }
                    }
                }
                .frame(maxWidth: .infinity)

                subCardField("结案日期") {
                    subCardInputSurface(
                        isInvalid: !Self.isValidOptionalDate(draft.wrappedValue.closedDateText)
                            && focusedDateField != closedField
                    ) {
                        HStack(spacing: 4) {
                            TextField("", text: draft.closedDateText, prompt: Text("yyyy-MM-dd"))
                                .labelsHidden()
                                .textFieldStyle(.plain)
                                .monospacedDigit()
                                .focused($focusedDateField, equals: closedField)
                            calendarPopoverButton(field: closedField, dateText: draft.closedDateText)
                        }
                    }
                }
                .frame(maxWidth: .infinity)

                subCardField("结案方式") {
                    SubCardSelectButton(
                        title: draft.wrappedValue.closureMethod?.label ?? "未结 / 未指定",
                        isPlaceholder: draft.wrappedValue.closureMethod == nil,
                        popoverMinWidth: 164
                    ) { dismiss in
                        CapsuleMenuOptionRow(
                            title: "未结 / 未指定",
                            isSelected: draft.wrappedValue.closureMethod == nil
                        ) {
                            draft.closureMethod.wrappedValue = nil
                            dismiss()
                        }
                        Divider().padding(.vertical, 2)
                        ForEach(ClosureMethod.allCases) { method in
                            CapsuleMenuOptionRow(
                                title: method.label,
                                isSelected: draft.wrappedValue.closureMethod == method
                            ) {
                                draft.closureMethod.wrappedValue = method
                                dismiss()
                            }
                        }
                    }
                }
                .frame(width: 150)
            }

            if !Self.isValidOptionalDate(draft.wrappedValue.filingDateText)
                && focusedDateField != filingField {
                Label(
                    "立案日期格式无效，支持 yyyy-MM-dd / yyyy/M/d / yyyy.M.d / yyyyMMdd / yyyy年M月d日",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(.red)
            }
            if !Self.isValidOptionalDate(draft.wrappedValue.closedDateText)
                && focusedDateField != closedField {
                Label(
                    "结案日期格式无效，支持 yyyy-MM-dd / yyyy/M/d / yyyy.M.d / yyyyMMdd / yyyy年M月d日",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(.red)
            }

            subCardField("备注") {
                subCardInputSurface {
                    TextField("", text: draft.note, prompt: Text("撤诉/调解说明等（可选）"))
                        .labelsHidden()
                        .textFieldStyle(.plain)
                }
            }
        }
    }

    private func addProceeding(stage: ProceedingStage) {
        let newDraft = ProceedingDraft(stage: stage)
        proceedingDrafts.append(newDraft)
        currentProceedingID = newDraft.id
    }

    private func removeProceeding(id: UUID) {
        proceedingDrafts.removeAll { $0.id == id }
        if currentProceedingID == id {
            currentProceedingID = proceedingDrafts.last?.id
        }
    }

    // MARK: - Parties Section

    private var partiesSection: some View {
        let sectionTitle = isLegal ? "诉讼当事人" : vocabulary.stakeholderLabel
        let candidates = sortedLitigationPersons
        return Section(sectionTitle) {
            ForEach($partyDrafts) { $draft in
                draftSubCard {
                    HStack(alignment: .bottom, spacing: 8) {
                        if draft.isNew {
                            subCardField("新建\(vocabulary.stakeholderLabel)") {
                                subCardInputSurface {
                                    TextField(
                                        "",
                                        text: $draft.newName,
                                        prompt: Text(vocabulary.stakeholderPlaceholder)
                                    )
                                    .labelsHidden()
                                    .textFieldStyle(.plain)
                                }
                            }
                        } else {
                            let selectedName = draft.personId.flatMap { id in
                                candidates.first(where: { $0.id == id })?.name
                            }
                            subCardField(vocabulary.stakeholderLabel) {
                                SubCardSelectButton(
                                    title: selectedName ?? "选择\(vocabulary.stakeholderLabel)",
                                    isPlaceholder: selectedName == nil,
                                    popoverMinWidth: 220
                                ) { dismiss in
                                    ForEach(candidates) { person in
                                        CapsuleMenuOptionRow(
                                            title: person.name,
                                            isSelected: draft.personId == person.id
                                        ) {
                                            draft.personId = person.id
                                            dismiss()
                                        }
                                    }
                                }
                            }
                        }

                        Button {
                            partyDrafts.removeAll { $0.id == draft.id }
                        } label: {
                            Image(systemName: "minus.circle.fill")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 5)
                        .help("移除该\(vocabulary.stakeholderLabel)")
                    }

                    if isLegal {
                        HStack(alignment: .top, spacing: 10) {
                            subCardField("诉讼地位") {
                                SubCardSelectButton(
                                    title: draft.role?.label ?? "未定",
                                    isPlaceholder: draft.role == nil,
                                    popoverMinWidth: 164
                                ) { dismiss in
                                    CapsuleMenuOptionRow(
                                        title: "未定",
                                        isSelected: draft.role == nil
                                    ) {
                                        draft.role = nil
                                        dismiss()
                                    }
                                    Divider().padding(.vertical, 2)
                                    ForEach(PartyRole.allCases) { role in
                                        CapsuleMenuOptionRow(
                                            title: role.label,
                                            isSelected: draft.role == role
                                        ) {
                                            draft.role = role
                                            dismiss()
                                        }
                                    }
                                }
                            }

                            subCardField("归属") {
                                SubCardSelectButton(
                                    title: draft.side?.label ?? "未定",
                                    isPlaceholder: draft.side == nil,
                                    popoverMinWidth: 148
                                ) { dismiss in
                                    CapsuleMenuOptionRow(
                                        title: "未定",
                                        isSelected: draft.side == nil
                                    ) {
                                        draft.side = nil
                                        dismiss()
                                    }
                                    Divider().padding(.vertical, 2)
                                    ForEach(PartySide.allCases) { side in
                                        CapsuleMenuOptionRow(
                                            title: side.label,
                                            isSelected: draft.side == side
                                        ) {
                                            draft.side = side
                                            dismiss()
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            Menu {
                Button("新建\(vocabulary.stakeholderLabel)…") {
                    partyDrafts.append(PartyDraft(isNew: true))
                }
                let available = candidates.filter { person in
                    !partyDrafts.contains { $0.personId == person.id }
                }
                let primaryLitigants = available.filter { $0.kind != .lawyer && $0.kind != .internalContact }
                let otherEntities = available.filter { $0.kind == .lawyer || $0.kind == .internalContact }
                if !available.isEmpty {
                    Menu("从人员库选择") {
                        ForEach(primaryLitigants) { person in
                            Button(person.name) {
                                partyDrafts.append(PartyDraft(personId: person.id, isNew: false))
                            }
                        }
                        if !primaryLitigants.isEmpty && !otherEntities.isEmpty {
                            Divider()
                        }
                        ForEach(otherEntities) { person in
                            Button("\(person.name)（\(person.kind.label)）") {
                                partyDrafts.append(PartyDraft(personId: person.id, isNew: false))
                            }
                        }
                    }
                }
            } label: {
                Label("添加\(vocabulary.stakeholderLabel)", systemImage: "plus.circle")
            }

            if !substantiveConflicts.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Label(
                        "检测到 \(substantiveConflicts.count) 项利害冲突",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.red)

                    ForEach(Array(substantiveConflicts.prefix(3))) { conflict in
                        Text(conflict.summary)
                            .font(.system(size: 11))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if substantiveConflicts.count > 3 {
                        Text("另有 \(substantiveConflicts.count - 3) 项冲突，保存前请复核")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Color.red.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.red.opacity(0.24), lineWidth: 1)
                }
            }
        }
    }

    // MARK: - Handlers & Contacts Section

    private var handlersSection: some View {
        let candidates = sortedHandlerPersons
        return Section("办案与联系人") {
            ForEach($handlerDrafts) { $draft in
                draftSubCard {
                    HStack(alignment: .bottom, spacing: 10) {
                        subCardField("角色") {
                            SubCardSelectButton(
                                title: draft.role.label,
                                popoverMinWidth: 164
                            ) { dismiss in
                                ForEach(CaseHandlerRole.allCases) { role in
                                    CapsuleMenuOptionRow(
                                        title: role.label,
                                        isSelected: draft.role == role
                                    ) {
                                        draft.role = role
                                        dismiss()
                                    }
                                }
                            }
                        }
                        .frame(width: 152)

                        if !draft.isNew {
                            let selectedHandlerName = draft.personId.flatMap { id in
                                candidates.first(where: { $0.id == id }).map(handlerDisplayName)
                            }
                            subCardField("经办人") {
                                SubCardSelectButton(
                                    title: selectedHandlerName ?? "选择经办人",
                                    isPlaceholder: selectedHandlerName == nil,
                                    popoverMinWidth: 220
                                ) { dismiss in
                                    ForEach(candidates) { person in
                                        CapsuleMenuOptionRow(
                                            title: handlerDisplayName(person),
                                            isSelected: draft.personId == person.id
                                        ) {
                                            draft.personId = person.id
                                            dismiss()
                                        }
                                    }
                                }
                            }
                        } else {
                            subCardField(draft.role == .internalContact ? "项目联系人" : "代理律师") {
                                subCardInputSurface {
                                    TextField(
                                        "",
                                        text: $draft.newName,
                                        prompt: Text(draft.role == .internalContact ? "项目联系人姓名" : "代理律师姓名")
                                    )
                                    .labelsHidden()
                                    .textFieldStyle(.plain)
                                }
                            }
                        }

                        Button {
                            handlerDrafts.removeAll { $0.id == draft.id }
                        } label: {
                            Image(systemName: "minus.circle.fill")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 5)
                        .help("移除此经办人员")
                    }

                    if draft.isNew {
                        HStack(alignment: .top, spacing: 10) {
                            subCardField("联系电话") {
                                subCardInputSurface {
                                    TextField("", text: $draft.phone, prompt: Text("联系电话（可选）"))
                                        .labelsHidden()
                                        .textFieldStyle(.plain)
                                }
                            }
                            if draft.role != .internalContact {
                                subCardField("所属律所") {
                                    subCardInputSurface {
                                        TextField("", text: $draft.lawFirm, prompt: Text("所属律所（可选）"))
                                            .labelsHidden()
                                            .textFieldStyle(.plain)
                                    }
                                }
                            }
                        }
                    }

                    subCardField("备注") {
                        subCardInputSurface {
                            TextField("", text: $draft.note, prompt: Text("如：主办 / 协办 / 阶段说明（可选）"))
                                .labelsHidden()
                                .textFieldStyle(.plain)
                                .font(.caption)
                        }
                    }
                }
            }

            Menu {
                Button("新建我方代理律师…") {
                    handlerDrafts.append(HandlerDraft(isNew: true, role: .ourLawyer))
                }
                Button("新建对方代理律师…") {
                    handlerDrafts.append(HandlerDraft(isNew: true, role: .opposingLawyer))
                }
                Button("新建内部项目联系人…") {
                    handlerDrafts.append(HandlerDraft(isNew: true, role: .internalContact))
                }
                if !candidates.isEmpty {
                    Divider()
                    Menu("从人员库选择") {
                        ForEach(candidates) { person in
                            Button(handlerDisplayName(person)) {
                                let defaultRole: CaseHandlerRole = person.kind == .internalContact
                                    ? .internalContact
                                    : .ourLawyer
                                handlerDrafts.append(
                                    HandlerDraft(personId: person.id, isNew: false, role: defaultRole)
                                )
                            }
                        }
                    }
                }
            } label: {
                Label("添加代理律师 / 内部联系人", systemImage: "plus.circle")
            }

            if !lawyerSoftHints.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Label(
                        "关联提示：对方代理律师曾代理过我方案件",
                        systemImage: "info.circle.fill"
                    )
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.orange)

                    ForEach(Array(lawyerSoftHints.prefix(3))) { hint in
                        Text(hint.summary)
                            .font(.system(size: 11))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if lawyerSoftHints.count > 3 {
                        Text("另有 \(lawyerSoftHints.count - 3) 条律师关联提示")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Color.orange.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.24), lineWidth: 1)
                }
            }
        }
    }

    private func handlerDisplayName(_ person: Person) -> String {
        if let firm = person.lawFirm.trimmedNonEmpty {
            return "\(person.name)（\(firm)）"
        }
        return "\(person.name)（\(person.kind.label)）"
    }

    // MARK: - Financials & Details Disclosures

    private var financialsSection: some View {
        Section {
            DisclosureGroup(isExpanded: $showFinancials) {
                Picker("收付方向", selection: $financialDirection) {
                    Text("未定").tag(nil as PaymentDirection?)
                    ForEach(PaymentDirection.allCases) { dir in
                        Text(dir.label).tag(Optional(dir))
                    }
                }

                HStack(alignment: .top, spacing: 10) {
                    financialAmountField(
                        title: "涉案标的(元)",
                        text: $claimAmountText,
                        prompt: "例：265000"
                    )
                    financialAmountField(
                        title: "保全/冻结额(元)",
                        text: $frozenAmountText,
                        prompt: "可选"
                    )
                    financialAmountField(
                        title: "已履行额(元)",
                        text: $fulfilledAmountText,
                        prompt: "可选"
                    )
                }
                .padding(.vertical, 2)

                TextField(
                    "代理费 / 风险代理说明",
                    text: $attorneyFeeNote,
                    prompt: Text("例：风险代理 10% / 二审代理费 18560 元"),
                    axis: .vertical
                )
                .lineLimit(1...3)
            } label: {
                Label("财务与标的摘要", systemImage: "yensign.circle")
            }
        }
    }

    // MARK: - Sub-Card & Date/Amount Helpers

    private func draftSubCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            content()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color.primary.opacity(0.03),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.secondary.opacity(0.14), lineWidth: 1)
        }
        .padding(.vertical, 2)
    }

    private func subCardField<Content: View>(
        _ caption: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(caption)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func subCardInputSurface<Content: View>(
        isInvalid: Bool = false,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .font(.system(size: 12))
            .padding(.horizontal, 7)
            .padding(.vertical, 3.5)
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .background(
                Color(nsColor: .textBackgroundColor).opacity(0.65),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(
                        isInvalid ? Color.red.opacity(0.65) : Color.secondary.opacity(0.20),
                        lineWidth: 1
                    )
            }
    }

    private func calendarPopoverButton(
        field: DateFieldFocus,
        dateText: Binding<String>
    ) -> some View {
        let isPresented = Binding<Bool>(
            get: { openCalendarField == field },
            set: { open in
                if open {
                    openCalendarField = field
                } else if openCalendarField == field {
                    openCalendarField = nil
                }
            }
        )
        let selection = Binding<Date>(
            get: { CaseModelParsing.parseFlexibleDate(dateText.wrappedValue) ?? Date() },
            set: { newDate in
                dateText.wrappedValue = XlsxReader.formatDateYMD(newDate)
            }
        )
        return Button {
            openCalendarField = field
        } label: {
            Image(systemName: "calendar")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("从日历选择日期")
        .popover(isPresented: isPresented, arrowEdge: .bottom) {
            CalendarDatePicker(selection: selection) {
                openCalendarField = nil
            }
            .padding(12)
            .frame(width: 260)
        }
    }

    private func financialAmountField(
        title: String,
        text: Binding<String>,
        prompt: String
    ) -> some View {
        let parsed = Self.parseAmount(text.wrappedValue)
        return VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            subCardInputSurface {
                HStack(spacing: 4) {
                    Text("¥")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    TextField("", text: text, prompt: Text(prompt))
                        .labelsHidden()
                        .textFieldStyle(.plain)
                        .monospacedDigit()
                }
            }
            if let parsed, parsed >= 10_000 {
                Text(String(format: "≈ %.2f 万", parsed / 10_000.0))
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var detailsAndRisksSection: some View {
        Section {
            DisclosureGroup(isExpanded: $showDetailsAndRisks) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField(
                        "事由摘要",
                        text: $caseSummary,
                        prompt: Text("案情背景、争议焦点与关键事实"),
                        axis: .vertical
                    )
                    .lineLimit(3...6)

                    TextField(
                        "重点风险提示（每行一条）",
                        text: $riskHighlightsText,
                        prompt: Text("例：2027年6月30日前付款本金265000元"),
                        axis: .vertical
                    )
                    .lineLimit(2...4)

                    if !parsedRiskHighlights.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(parsedRiskHighlights.enumerated()), id: \.offset) { _, item in
                                HStack(spacing: 5) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .font(.system(size: 10))
                                    Text(item)
                                        .font(.system(size: 11, weight: .medium))
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .foregroundStyle(.red)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                        }
                    }

                    TextField(
                        "内部备注",
                        text: $extraNote,
                        prompt: Text("仅内部可见，导出汇报精简版时自动隐藏"),
                        axis: .vertical
                    )
                    .lineLimit(2...4)
                }
                .padding(.vertical, 2)
            } label: {
                Label("事由、风险提示与备注", systemImage: "doc.text.magnifyingglass")
            }
        }
    }

    // MARK: - Blueprint / Color / Folder

    private var blueprintSection: some View {
        Section("流程模板") {
            Picker("起始流程", selection: $selectedBlueprintID) {
                Text("空白").tag(nil as String?)
                ForEach(vocabulary.workflowBlueprints) { blueprint in
                    Text(blueprint.title).tag(Optional(blueprint.id))
                }
            }
            if let selectedBlueprint {
                Text(selectedBlueprint.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("创建后从空白\(vocabulary.projectNoun)开始，稍后手动添加节点。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("想先体验完整跨项目效果？")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("载入示范案例可查看跨\(vocabulary.projectNoun)关联与阶梯提醒。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 8)
                Button("载入「\(store.data.workspaceTemplate.title)」示范案例") {
                    loadDemo()
                }
                .controlSize(.small)
            }
            .padding(.top, 2)
        }
    }

    private var colorSection: some View {
        Section("标识颜色") {
            HStack(spacing: 14) {
                ForEach(ProjectColor.presets) { item in
                    presetColorCell(item)
                }
                customColorCell
            }
            .padding(.vertical, 4)

            if color == .custom {
                // 内置取色区在当前区域原地展开，不打开系统取色面板。
                InlineColorPicker(hsb: $customHSB, recentHexes: store.data.recentCustomColors)
                    .padding(.vertical, 2)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private var folderSection: some View {
        Section("本地卷宗文件夹") {
            HStack(spacing: 8) {
                Image(systemName: boundFolder == nil ? "folder.badge.questionmark" : "folder.fill")
                    .foregroundStyle(boundFolder == nil ? Color.secondary : Color.accentColor)
                Text(folderPath ?? "未绑定")
                    .font(.system(size: 12))
                    .foregroundStyle(folderPath == nil ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
            }

            HStack(spacing: 8) {
                Button("选择文件夹…") {
                    chooseFolder()
                }

                if let boundFolder {
                    Button("在 Finder 中打开") {
                        DocumentStoreService.open(boundFolder)
                    }

                    Button("解除绑定") {
                        folderPath = nil
                        folderBookmarkData = nil
                    }
                }
            }

            Text("绑定后可选择把零散文件移入此卷宗；文档仍以 macOS Bookmark 原地引用。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - 标识颜色格

    private func presetColorCell(_ item: ProjectColor) -> some View {
        Button {
            color = item
        } label: {
            VStack(spacing: 5) {
                ZStack {
                    Circle()
                        .fill(item.color)
                        .frame(width: 26, height: 26)
                    if color == item {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .padding(3)
                .overlay {
                    if color == item {
                        Circle()
                            .strokeBorder(item.color.opacity(0.65), lineWidth: 2)
                    }
                }

                Text(item.label)
                    .font(.caption2)
                    .foregroundStyle(color == item ? .primary : .secondary)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.label)\(color == item ? "，已选中" : "")")
    }

    private var customColorCell: some View {
        let isSelected = color == .custom
        return Button {
            color = .custom
        } label: {
            VStack(spacing: 5) {
                ZStack {
                    if isSelected {
                        Circle()
                            .fill(customColor)
                            .frame(width: 26, height: 26)
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                    } else {
                        Circle()
                            .fill(
                                AngularGradient(
                                    gradient: Gradient(colors: [
                                        .red, .orange, .yellow, .green, .teal, .blue, .purple, .pink, .red,
                                    ]),
                                    center: .center
                                )
                            )
                            .frame(width: 26, height: 26)
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.35), radius: 1.5, y: 0.5)
                    }
                }
                .padding(3)
                .overlay {
                    if isSelected {
                        Circle()
                            .strokeBorder(customColor.opacity(0.65), lineWidth: 2)
                    }
                }

                Text("自定义")
                    .font(.caption2)
                    .foregroundStyle(isSelected ? .primary : .secondary)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("自定义颜色\(isSelected ? "，已选中" : "")")
    }

    private var workingCustomHex: String { customHSB.hex }

    private var customColor: Color {
        Color(hue: customHSB.hue, saturation: customHSB.saturation, brightness: customHSB.brightness)
    }

    private var capsuleColor: Color {
        color == .custom ? customColor : color.color
    }

    private var headerBar: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(isEditing ? "编辑\(vocabulary.projectNoun)" : vocabulary.newProjectTitle)
                    .font(.headline)
                Text(isEditing
                     ? (isLegal ? "更新档案信息、审级历程、当事人、代理律师与标的摘要" : "更新\(vocabulary.codeLabel)、\(vocabulary.organizationLabel)与标识颜色")
                     : "创建一个独立\(vocabulary.projectNoun)泳道，管理期限与关联")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 6) {
                Circle()
                    .fill(capsuleColor)
                    .frame(width: 10, height: 10)
                Text(color.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(0.05), in: Capsule())
            .accessibilityLabel("标识颜色：\(color == .custom ? "自定义 \(workingCustomHex)" : color.label)")
        }
    }

    // MARK: - Save & Conversion Helpers

    private func editorPartyInputs() -> [ProjectEditorPartyInput] {
        partyDrafts.map { draft in
            if draft.isNew {
                return ProjectEditorPartyInput(
                    existingPersonID: nil,
                    newPersonName: draft.newName,
                    role: draft.role,
                    side: draft.side
                )
            }
            return ProjectEditorPartyInput(
                existingPersonID: draft.personId,
                newPersonName: nil,
                role: draft.role,
                side: draft.side
            )
        }
    }

    private func editorHandlerInputs() -> [ProjectEditorHandlerInput] {
        handlerDrafts.map { draft in
            if draft.isNew {
                return ProjectEditorHandlerInput(
                    existingPersonID: nil,
                    newPersonName: draft.newName,
                    newPersonPhone: draft.phone.trimmedNonEmpty,
                    newPersonLawFirm: draft.lawFirm.trimmedNonEmpty,
                    role: draft.role,
                    note: draft.note.trimmedNonEmpty
                )
            }
            return ProjectEditorHandlerInput(
                existingPersonID: draft.personId,
                newPersonName: nil,
                role: draft.role,
                note: draft.note.trimmedNonEmpty
            )
        }
    }

    private func builtProceedings() -> [CaseProceeding] {
        proceedingDrafts.map { draft in
            let parsedFiling = CaseModelParsing.parseFlexibleDate(draft.filingDateText)
            let parsedClosed = CaseModelParsing.parseFlexibleDate(draft.closedDateText)
            return CaseProceeding(
                id: draft.id,
                stage: draft.stage,
                caseNumber: draft.caseNumber.trimmedNonEmpty,
                court: draft.court.trimmedNonEmpty,
                filingDate: parsedFiling,
                closedDate: parsedClosed,
                closureMethod: draft.closureMethod,
                note: draft.note.trimmedNonEmpty
            )
        }
    }

    private func builtFinancials() -> CaseFinancials {
        CaseFinancials(
            claimAmount: Self.parseAmount(claimAmountText),
            frozenAmount: Self.parseAmount(frozenAmountText),
            direction: financialDirection,
            fulfilledAmount: Self.parseAmount(fulfilledAmountText),
            attorneyFeeNote: attorneyFeeNote.trimmedNonEmpty
        )
    }

    private func save() {
        guard canSave else { return }

        // 新建时按解析后的真实文件夹重建 Bookmark；编辑时沿用编辑器里已保存的绑定。
        let folderBinding: (path: String?, bookmark: Data?)
        if isEditing {
            folderBinding = (folderPath, folderBookmarkData)
        } else if let boundFolder {
            let bookmark = DocumentStoreService.makeFolderBookmark(for: boundFolder)
            folderBinding = (Optional(bookmark.path), bookmark.bookmarkData)
        } else {
            folderBinding = (nil, nil)
        }

        let input: ProjectEditorInput
        if isLegal {
            let proceedings = builtProceedings()
            let parsedRegistrationDate = CaseModelParsing.parseFlexibleDate(registrationDateText)
            input = ProjectEditorInput(
                name: trimmedName,
                color: color,
                customColorHex: color == .custom ? workingCustomHex : nil,
                caseNumber: nil,
                court: nil,
                parties: editorPartyInputs(),
                blueprintID: isEditing ? nil : selectedBlueprintID,
                folderPath: folderBinding.path,
                folderBookmarkData: folderBinding.bookmark,
                isArchived: caseStatus.isArchivedEquivalent,
                archiveNumber: trimmedArchiveNumber,
                caseStatus: caseStatus,
                businessProject: businessProject,
                causeOfAction: causeOfAction,
                caseSummary: caseSummary,
                registrationUnit: registrationUnit,
                registrationUnitClosed: registrationUnitClosed,
                registrationDate: parsedRegistrationDate,
                clearRegistrationDate: parsedRegistrationDate == nil,
                riskHighlights: parsedRiskHighlights,
                extraNote: extraNote,
                proceedings: proceedings,
                currentProceedingID: currentProceedingID ?? proceedings.last?.id,
                financials: builtFinancials(),
                handlerInputs: editorHandlerInputs()
            )
        } else {
            input = ProjectEditorInput(
                name: trimmedName,
                color: color,
                customColorHex: color == .custom ? workingCustomHex : nil,
                caseNumber: caseNumber.trimmedNonEmpty,
                court: court.trimmedNonEmpty,
                parties: editorPartyInputs(),
                blueprintID: isEditing ? nil : selectedBlueprintID,
                folderPath: folderBinding.path,
                folderBookmarkData: folderBinding.bookmark,
                isArchived: isArchived,
                handlerInputs: handlerDrafts.isEmpty ? nil : editorHandlerInputs()
            )
        }

        if store.saveProjectFromEditor(existingProjectID: project?.id, input: input) != nil {
            dismiss()
        }
    }

    private func chooseFolder() {
        guard let url = DocumentStoreService.pickSingleFolder() else { return }
        let bookmark = DocumentStoreService.makeFolderBookmark(for: url)
        folderPath = bookmark.path
        folderBookmarkData = bookmark.bookmarkData
    }

    private func loadDemo() {
        if store.data.projects.isEmpty {
            store.loadDemoDataForCurrentTemplate()
        } else {
            store.pendingDemoReset = true
        }
        dismiss()
    }

    private static func isValidOptionalDate(_ text: String) -> Bool {
        guard text.trimmedNonEmpty != nil else { return true }
        return CaseModelParsing.parseFlexibleDate(text) != nil
    }

    private static func formatEditableAmount(_ value: Double?) -> String {
        guard let value, value.isFinite, value >= 0 else { return "" }
        if value.rounded() == value, value < 1e15 {
            return String(format: "%.0f", value)
        }
        return String(format: "%.2f", value)
    }

    private static func parseAmount(_ text: String) -> Double? {
        let cleaned = text
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "，", with: "")
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "￥", with: "")
            .replacingOccurrences(of: "元", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, let value = Double(cleaned), value.isFinite, value >= 0 else {
            return nil
        }
        return value
    }
}

/// 子卡片内与 `subCardInputSurface` 等高（28pt）的下拉选择框，避免 grouped Form 剥离 Picker 边框或垂直错位。
private struct SubCardSelectButton<PopoverContent: View>: View {
    let title: String
    var isPlaceholder: Bool = false
    var popoverMinWidth: CGFloat = 176
    var popoverMaxWidth: CGFloat = 300
    var popoverMaxHeight: CGFloat = 280
    @ViewBuilder let popoverContent: (@escaping () -> Void) -> PopoverContent

    @State private var isPresented = false
    @State private var isHovered = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 12))
                    .foregroundStyle(isPlaceholder ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 7)
            .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 28, alignment: .leading)
            .background(
                Color(nsColor: .textBackgroundColor).opacity(isHovered || isPresented ? 0.80 : 0.65),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(
                        Color.secondary.opacity(isHovered || isPresented ? 0.34 : 0.20),
                        lineWidth: 1
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            ViewThatFits(in: .vertical) {
                VStack(alignment: .leading, spacing: 2) {
                    popoverContent { isPresented = false }
                }
                .padding(6)
                .frame(minWidth: popoverMinWidth, maxWidth: popoverMaxWidth)

                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        popoverContent { isPresented = false }
                    }
                    .padding(6)
                }
                .frame(minWidth: popoverMinWidth, maxWidth: popoverMaxWidth)
                .frame(height: popoverMaxHeight)
            }
            .frame(maxHeight: popoverMaxHeight)
        }
    }
}
