import AppKit
import SwiftUI

/// 新建 / 编辑案件（项目）弹窗。
/// 传入 `project == nil` 时创建新案件；传入已有 `Project` 时进入编辑态，支持归档与删除。
struct ProjectEditorSheet: View {
    @ObservedObject var store: AppStore
    let project: Project?

    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var caseNumber: String
    @State private var clientName: String
    @State private var partyRole: PartyRole?
    @State private var partySide: PartySide?
    @State private var court: String
    @State private var color: ProjectColor
    @State private var customHSB: HSBColor
    @State private var isArchived: Bool
    @State private var folderPath: String?
    @State private var folderBookmarkData: Data?
    @State private var selectedBlueprintID: String?
    @State private var showDeleteConfirm = false

    init(store: AppStore, project: Project? = nil) {
        self.store = store
        self.project = project
        _name = State(initialValue: project?.name ?? "")
        _caseNumber = State(initialValue: project?.caseNumber ?? "")
        _clientName = State(initialValue: project?.clientName ?? "")
        _partyRole = State(initialValue: project?.partyRole)
        _partySide = State(initialValue: project?.partySide)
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

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            Divider()

            Form {
                Section("\(vocabulary.projectNoun)信息") {
                    TextField("\(vocabulary.projectNoun)名称", text: $name, prompt: Text("例：\(vocabulary.projectNoun)名称"))
                    TextField(vocabulary.codeLabel, text: $caseNumber, prompt: Text(vocabulary.codePlaceholder))
                    TextField(vocabulary.stakeholderLabel, text: $clientName, prompt: Text(vocabulary.stakeholderPlaceholder))
                    if store.data.workspaceTemplate == .legal {
                        Picker("诉讼地位", selection: $partyRole) {
                            Text("未定").tag(nil as PartyRole?)
                            ForEach(PartyRole.allCases) { role in
                                Text(role.label).tag(Optional(role))
                            }
                        }
                        Picker("归属", selection: $partySide) {
                            Text("未定").tag(nil as PartySide?)
                            ForEach(PartySide.allCases) { side in
                                Text(side.label).tag(Optional(side))
                            }
                        }
                    }
                    TextField(vocabulary.organizationLabel, text: $court, prompt: Text(vocabulary.organizationPlaceholder))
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
                            Text("将同时删除该\(vocabulary.projectNoun)下所有节点与关联，此操作无法撤销")
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .animation(.easeInOut(duration: 0.22), value: color == .custom)

            Divider()

            footerBar
        }
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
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

    private func save() {
        guard canSave else { return }
        if var existing = project {
            existing.name = trimmedName
            existing.color = color
            if color == .custom {
                existing.customColorHex = workingCustomHex
            }
            existing.caseNumber = normalizedOptional(caseNumber)
            existing.clientName = normalizedOptional(clientName)
            existing.partyRole = partyRole
            existing.partySide = partySide
            existing.court = normalizedOptional(court)
            existing.isArchived = isArchived
            existing.folderPath = folderPath
            existing.folderBookmarkData = folderBookmarkData
            store.updateProject(existing)
        } else {
            let created = store.createProjectWithBlueprint(
                name: trimmedName,
                color: color,
                customColorHex: color == .custom ? workingCustomHex : nil,
                caseNumber: normalizedOptional(caseNumber),
                clientName: normalizedOptional(clientName),
                partyRole: partyRole,
                partySide: partySide,
                court: normalizedOptional(court),
                blueprintID: selectedBlueprintID
            )
            if let boundFolder {
                store.setProjectFolder(projectID: created.id, folderURL: boundFolder)
            }
        }
        if color == .custom {
            // 实际保存生效的自定义色才记入「最近用过」；取消编辑不记录。
            store.recordRecentCustomColor(workingCustomHex)
        }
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
