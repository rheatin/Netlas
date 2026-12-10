import AppKit
import SwiftUI

/// 编辑器内的当事人草稿行：要么引用人员库已有人员，要么是待新建的人员姓名。
struct PartyDraft: Identifiable {
    var id = UUID()
    var personId: UUID?
    var newName: String = ""
    var isNew: Bool
    var role: PartyRole?
    var side: PartySide?
}

/// 新建 / 编辑案件（项目）弹窗。
/// 传入 `project == nil` 时创建新案件；传入已有 `Project` 时进入编辑态，支持归档与删除。
struct ProjectEditorSheet: View {
    let store: AppStore
    let project: Project?

    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var caseNumber: String
    @State private var partyDrafts: [PartyDraft]
    @State private var court: String
    @State private var color: ProjectColor
    @State private var customHSB: HSBColor
    @State private var isArchived: Bool
    @State private var folderPath: String?
    @State private var folderBookmarkData: Data?
    @State private var selectedBlueprintID: String?
    @State private var showDeleteConfirm = false
    @State private var showLedgerFields: Bool
    @State private var ledgerArchiveNumber: String
    @State private var ledgerRegistrationUnit: String
    @State private var ledgerProjectContact: String
    @State private var ledgerRegistrationDate: String
    @State private var ledgerCaseStage: String
    @State private var ledgerCauseOfAction: String
    @State private var ledgerClosedDate: String
    @State private var ledgerLawyerContact: String
    @State private var ledgerCaseSummary: String

    init(store: AppStore, project: Project? = nil) {
        self.store = store
        self.project = project
        _name = State(initialValue: project?.name ?? "")
        _caseNumber = State(initialValue: project?.caseNumber ?? "")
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
        _court = State(initialValue: project?.court ?? "")
        _color = State(initialValue: project?.color ?? .blue)
        if let hex = project?.customColorHex, let parsed = HSBColor(hex: hex) {
            _customHSB = State(initialValue: parsed)
        } else {
            // 默认自选色：暖橙红 #E85C29，与 app 暖色设计语言一致。
            _customHSB = State(initialValue: HSBColor(hex: "#E85C29") ?? HSBColor(hue: 0.0445, saturation: 0.8232, brightness: 0.9098))
        }
        _isArchived = State(initialValue: project?.isArchived ?? false)
        _folderPath = State(initialValue: project?.folderPath)
        _folderBookmarkData = State(initialValue: project?.folderBookmarkData)
        let hasLedger = project?.hasLedgerMetadata == true
        _showLedgerFields = State(initialValue: hasLedger)
        _ledgerArchiveNumber = State(initialValue: project?.ledgerArchiveNumber ?? "")
        _ledgerRegistrationUnit = State(initialValue: project?.ledgerRegistrationUnit ?? "")
        _ledgerProjectContact = State(initialValue: project?.ledgerProjectContact ?? "")
        _ledgerRegistrationDate = State(initialValue: project?.ledgerRegistrationDate ?? "")
        _ledgerCaseStage = State(initialValue: project?.ledgerCaseStage ?? "")
        _ledgerCauseOfAction = State(initialValue: project?.ledgerCauseOfAction ?? "")
        _ledgerClosedDate = State(initialValue: project?.ledgerClosedDate ?? "")
        _ledgerLawyerContact = State(initialValue: project?.ledgerLawyerContact ?? "")
        _ledgerCaseSummary = State(initialValue: project?.ledgerCaseSummary ?? "")
    }

    private var isEditing: Bool { project != nil }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSave: Bool {
        !trimmedName.isEmpty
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

    private var resolvedDraftPartiesForCheck: [PartyReference] {
        partyDrafts.compactMap { draft in
            guard !draft.isNew, let personID = draft.personId else { return nil }
            return PartyReference(personId: personID, role: draft.role, side: draft.side)
        }
    }

    private var liveConflicts: [InterestConflict] {
        store.interestConflictsForDraft(
            projectID: project?.id,
            draftParties: resolvedDraftPartiesForCheck,
            draftName: name
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            Divider()

            Form {
                Section("\(vocabulary.projectNoun)信息") {
                    TextField("\(vocabulary.projectNoun)名称", text: $name, prompt: Text("例：\(vocabulary.projectNoun)名称"))
                    TextField(vocabulary.codeLabel, text: $caseNumber, prompt: Text(vocabulary.codePlaceholder))
                    ForEach($partyDrafts) { $draft in
                        HStack(spacing: 6) {
                            if draft.isNew {
                                TextField(vocabulary.stakeholderLabel, text: $draft.newName, prompt: Text(vocabulary.stakeholderPlaceholder))
                            } else {
                                Picker(vocabulary.stakeholderLabel, selection: $draft.personId) {
                                    ForEach(store.data.persons) { person in
                                        Text(person.name).tag(Optional(person.id))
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
                            .help("移除该\(vocabulary.stakeholderLabel)")
                        }
                        if store.data.workspaceTemplate == .legal {
                            Picker("诉讼地位", selection: $draft.role) {
                                Text("未定").tag(nil as PartyRole?)
                                ForEach(PartyRole.allCases) { role in
                                    Text(role.label).tag(Optional(role))
                                }
                            }
                            Picker("归属", selection: $draft.side) {
                                Text("未定").tag(nil as PartySide?)
                                ForEach(PartySide.allCases) { side in
                                    Text(side.label).tag(Optional(side))
                                }
                            }
                        }
                    }
                    Menu {
                        Button("新建人员…") {
                            partyDrafts.append(PartyDraft(isNew: true))
                        }
                        let available = store.data.persons.filter { person in
                            !partyDrafts.contains { $0.personId == person.id }
                        }
                        if !available.isEmpty {
                            Menu("从人员库选择") {
                                ForEach(available) { person in
                                    Button(person.name) {
                                        partyDrafts.append(PartyDraft(personId: person.id, isNew: false))
                                    }
                                }
                            }
                        }
                    } label: {
                        Label("添加\(vocabulary.stakeholderLabel)", systemImage: "plus.circle")
                    }
                    if !liveConflicts.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            Label(
                                "检测到 \(liveConflicts.count) 项利害冲突",
                                systemImage: "exclamationmark.triangle.fill"
                            )
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.red)

                            ForEach(Array(liveConflicts.prefix(3))) { conflict in
                                Text(conflict.summary)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            if liveConflicts.count > 3 {
                                Text("另有 \(liveConflicts.count - 3) 项冲突，保存前请复核")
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
                    TextField(vocabulary.organizationLabel, text: $court, prompt: Text(vocabulary.organizationPlaceholder))
                }

                DisclosureGroup(isExpanded: $showLedgerFields) {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("档案号", text: $ledgerArchiveNumber, prompt: Text("例：202503001"))
                        TextField("登记单位", text: $ledgerRegistrationUnit, prompt: Text("例：二分公司"))
                        TextField("项目联系人", text: $ledgerProjectContact, prompt: Text("姓名与电话"))
                        TextField("登记日期", text: $ledgerRegistrationDate, prompt: Text("yyyy-MM-dd"))
                        TextField("案件阶段", text: $ledgerCaseStage, prompt: Text("例：一审 / 强制执行"))
                        TextField("案由", text: $ledgerCauseOfAction, prompt: Text("例：建设工程施工合同纠纷"))
                        TextField("结案时间", text: $ledgerClosedDate, prompt: Text("日期或结案说明"))
                        TextField("律师及电话", text: $ledgerLawyerContact, prompt: Text("姓名与电话"))
                        TextField("事由", text: $ledgerCaseSummary, axis: .vertical)
                            .lineLimit(3...6)
                        Text("这些字段仅用于案件台账 Excel 导入导出，不影响时间轴与节点。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 3)
                } label: {
                    Label("台账字段（导出案件台账用）", systemImage: "tablecells")
                }

                if !isEditing {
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

                if let existing = project {
                    Section("状态") {
                        VStack(alignment: .leading, spacing: 4) {
                            Toggle("归档此\(vocabulary.projectNoun)", isOn: $isArchived)
                            Text("归档后默认从网络图与时间轴隐藏，仍可随时展开复盘")
                                .font(.caption)
                                .foregroundStyle(.secondary)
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

            Divider()

            footerBar
        }
        // 高度只给上限不给理想值：内容过高（取色器展开、多名当事人）时 Form 内部滚动，
        // 页脚（取消/保存）始终钉在 sheet 底部，不被撑出窗口。
        .frame(width: 440)
        .frame(maxHeight: 680)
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

    /// 当前自选色的 `#RRGGBB`（由取色区 HSB 状态纯函数换算）。
    private var workingCustomHex: String { customHSB.hex }

    /// 自选色的 SwiftUI Color（供自定义格填充与标题胶囊圆点）。
    private var customColor: Color {
        Color(hue: customHSB.hue, saturation: customHSB.saturation, brightness: customHSB.brightness)
    }

    /// 标题栏胶囊的圆点色：预设取预设色，自定义取当前自选色。
    private var capsuleColor: Color {
        color == .custom ? customColor : color.color
    }

    private var headerBar: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(isEditing ? "编辑\(vocabulary.projectNoun)" : vocabulary.newProjectTitle)
                    .font(.headline)
                Text(isEditing
                     ? "更新\(vocabulary.codeLabel)、\(vocabulary.organizationLabel)与标识颜色"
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
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var footerBar: some View {
        HStack {
            Spacer()
            Button("取消") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)

            Button(isEditing ? "保存" : "创建") {
                save()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!canSave)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func normalizedOptional(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 草稿行 → 存储层原子提交输入：新建行现场建人员，已有行引用人员库；空名行跳过。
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

        let input = ProjectEditorInput(
            name: trimmedName,
            color: color,
            customColorHex: color == .custom ? workingCustomHex : nil,
            caseNumber: normalizedOptional(caseNumber),
            court: normalizedOptional(court),
            parties: editorPartyInputs(),
            blueprintID: isEditing ? nil : selectedBlueprintID,
            folderPath: folderBinding.path,
            folderBookmarkData: folderBinding.bookmark,
            isArchived: isArchived,
            ledgerFields: [
                Project.ledgerKeyArchiveNumber: ledgerArchiveNumber,
                Project.ledgerKeyRegistrationUnit: ledgerRegistrationUnit,
                Project.ledgerKeyProjectContact: ledgerProjectContact,
                Project.ledgerKeyRegistrationDate: ledgerRegistrationDate,
                Project.ledgerKeyCaseStage: ledgerCaseStage,
                Project.ledgerKeyCauseOfAction: ledgerCauseOfAction,
                Project.ledgerKeyClosedDate: ledgerClosedDate,
                Project.ledgerKeyLawyerContact: ledgerLawyerContact,
                Project.ledgerKeyCaseSummary: ledgerCaseSummary,
            ]
        )
        _ = store.saveProjectFromEditor(existingProjectID: project?.id, input: input)
        dismiss()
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
}
