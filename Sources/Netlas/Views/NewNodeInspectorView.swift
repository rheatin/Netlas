import SwiftUI

/// 右侧 Inspector 抽屉中的新建节点确认草稿：点击「确认创建」前绝不写入数据或磁盘。
struct NewNodeInspectorView: View {
    let store: AppStore
    let initialDraft: NewNodeDraft

    @State private var draft: NewNodeDraft
    @State private var showProjectPopover = false
    @State private var showProceedingPopover = false
    @FocusState private var isTitleFocused: Bool

    private let kindChoices: [NodeKind] = NodeKind.allCases

    init(store: AppStore, initialDraft: NewNodeDraft) {
        self.store = store
        self.initialDraft = initialDraft
        _draft = State(initialValue: initialDraft)
    }

    private var trimmedTitle: String {
        draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canCommit: Bool {
        !trimmedTitle.isEmpty
    }

    private var sheetTitle: String {
        if draft.parentTitle != nil {
            return draft.kind == .branch ? "添加条件分支" : "添加子任务"
        }
        return "新建节点"
    }

    private var selectedProject: Project? {
        store.project(with: draft.projectID)
    }

    private var projectChoices: [Project] {
        let active = store.data.projects.filter { !$0.isArchived }
        let archived = store.data.projects.filter { $0.isArchived }
        return active + archived
    }

    private var deadlineAccent: Color {
        draft.deadlineKind == .statutory
            ? NetlasTheme.Semantic.warning.foreground
            : .accentColor
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.top, NetlasTheme.Layout.floatingToolbarHeight)
            Rectangle()
                .fill(NetlasTheme.Stroke.subtle)
                .frame(height: 0.5)
            ScrollView(.vertical) {
                content
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Rectangle()
                .fill(NetlasTheme.Stroke.subtle)
                .frame(height: 0.5)
            footer
        }
        .background(WarmCanvasBackground())
        .onAppear {
            DispatchQueue.main.async {
                isTitleFocused = true
            }
        }
        .onChange(of: draft.kind) { _, newKind in
            if newKind == .milestone {
                draft.end = draft.start
            }
        }
        .onChange(of: draft.projectID) { _, newID in
            guard let project = store.project(with: newID) else { return }
            if let proceedingID = draft.proceedingID,
               !project.proceedings.contains(where: { $0.id == proceedingID }) {
                draft.proceedingID = project.proceedings.last?.id
            } else if draft.proceedingID == nil {
                draft.proceedingID = project.proceedings.last?.id
            }
            if let parentID = draft.parentID,
               store.node(with: parentID)?.projectID != newID {
                draft.parentID = nil
                draft.parentTitle = nil
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: NetlasTheme.Space.s8) {
            Circle()
                .fill(Color.accentColor)
                .frame(width: 8, height: 8)
            Text(sheetTitle)
                .font(NetlasTheme.TypeScale.bodySmallSemibold)
                .foregroundStyle(NetlasTheme.Text.primary)
                .lineLimit(1)
            if let parentTitle = draft.parentTitle {
                NetlasPill(
                    text: "隶属于：\(parentTitle)",
                    style: .subtle,
                    size: .compact,
                    shrinkable: true
                )
            }
            Spacer(minLength: NetlasTheme.Space.s6)
            Button {
                cancel()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(NetlasTheme.Text.secondary)
            }
            .buttonStyle(NetlasInteractiveButtonStyle(
                role: .ghost,
                shape: .circle,
                horizontalPadding: 5,
                verticalPadding: 5
            ))
            .help("取消新建")
        }
        .padding(.horizontal, NetlasTheme.Space.s12)
        .padding(.vertical, NetlasTheme.Space.s8)
        .background(NetlasTheme.Surface.headerBar)
    }

    // MARK: - Content

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            titleSection
            projectSection
            kindSection
            scheduleSection
            if let predTitle = draft.predecessorTitle {
                dependencySection(predTitle: predTitle)
            }
            notesSection
        }
        .padding(NetlasTheme.Space.s12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var titleSection: some View {
        formSection("节点名称") {
            TextField(
                "",
                text: $draft.title,
                prompt: Text("例如：一审举证期限、提交答辩状…")
            )
            .textFieldStyle(.plain)
            .font(NetlasTheme.TypeScale.bodyMedium)
            .focused($isTitleFocused)
            .onSubmit {
                if canCommit { commit() }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(
                NetlasTheme.Surface.input,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
            }
        }
    }

    private var projectSection: some View {
        formSection("所属案件") {
            projectMenu
            if let selectedProject, !selectedProject.proceedings.isEmpty {
                fieldLabel("所属程序")
                proceedingMenu(proceedings: selectedProject.proceedings)
            }
        }
    }

    private var projectMenu: some View {
        Button {
            showProjectPopover.toggle()
        } label: {
            HStack(spacing: 7) {
                Circle()
                    .fill(selectedProject?.displayColor ?? .secondary)
                    .frame(width: 8, height: 8)
                Text(selectedProject?.name ?? "选择案件")
                    .font(NetlasTheme.TypeScale.bodySmallMedium)
                    .foregroundStyle(NetlasTheme.Text.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(NetlasTheme.Text.secondary)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                NetlasTheme.Surface.input,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        showProjectPopover ? NetlasTheme.Control.focusRing : NetlasTheme.Stroke.subtle,
                        lineWidth: showProjectPopover ? 1 : 0.75
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showProjectPopover, arrowEdge: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(projectChoices) { project in
                        let title = project.isArchived ? "\(project.name)（已归档）" : project.name
                        CapsuleMenuOptionRow(
                            title: title,
                            systemImage: "circle.fill",
                            iconColor: project.displayColor,
                            isSelected: project.id == draft.projectID
                        ) {
                            draft.projectID = project.id
                            showProjectPopover = false
                        }
                    }
                }
                .padding(6)
            }
            .frame(minWidth: 280, maxWidth: 360, maxHeight: 320)
        }
    }

    private func proceedingMenu(proceedings: [CaseProceeding]) -> some View {
        Button {
            showProceedingPopover.toggle()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "building.columns")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(NetlasTheme.Text.secondary)
                Text(selectedProceedingTitle(proceedings: proceedings))
                    .font(NetlasTheme.TypeScale.bodySmallMedium)
                    .foregroundStyle(NetlasTheme.Text.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(NetlasTheme.Text.secondary)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                NetlasTheme.Surface.input,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        showProceedingPopover ? NetlasTheme.Control.focusRing : NetlasTheme.Stroke.subtle,
                        lineWidth: showProceedingPopover ? 1 : 0.75
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showProceedingPopover, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(proceedings) { proceeding in
                    CapsuleMenuOptionRow(
                        title: proceedingTitle(proceeding),
                        systemImage: "building.columns",
                        isSelected: draft.proceedingID == proceeding.id
                    ) {
                        draft.proceedingID = proceeding.id
                        showProceedingPopover = false
                    }
                }
                Divider().padding(.vertical, 2)
                CapsuleMenuOptionRow(
                    title: "未指定程序",
                    isSelected: draft.proceedingID == nil
                ) {
                    draft.proceedingID = nil
                    showProceedingPopover = false
                }
            }
            .padding(6)
            .frame(minWidth: 260, maxWidth: 360)
        }
    }

    private func proceedingTitle(_ proceeding: CaseProceeding) -> String {
        var title = proceeding.stage.label
        if let number = proceeding.caseNumber?.trimmedNonEmpty {
            title += " · \(number)"
        }
        return title
    }

    private func selectedProceedingTitle(proceedings: [CaseProceeding]) -> String {
        guard let id = draft.proceedingID,
              let proceeding = proceedings.first(where: { $0.id == id }) else {
            return "未指定程序"
        }
        return proceedingTitle(proceeding)
    }

    private var kindSection: some View {
        formSection("类型与性质") {
            fieldLabel("类型")
            CapsuleSegmentedPicker(
                items: kindChoices.map {
                    CapsuleSegmentedPicker<NodeKind>.Item(value: $0, title: $0.label)
                },
                selection: $draft.kind,
                accentColor: .accentColor
            )
            fieldLabel("期限性质")
            CapsuleSegmentedPicker(
                items: DeadlineKind.allCases.map {
                    CapsuleSegmentedPicker<DeadlineKind>.Item(
                        value: $0,
                        title: store.vocabulary.deadlineLabel(for: $0)
                    )
                },
                selection: $draft.deadlineKind,
                accentColor: deadlineAccent
            )
            if draft.deadlineKind == .statutory {
                Label("将按\(store.vocabulary.hardDeadlineLabel)纳入逾期与升级提醒", systemImage: "exclamationmark.shield.fill")
                    .font(NetlasTheme.TypeScale.caption)
                    .foregroundStyle(NetlasTheme.Semantic.warning.foreground)
            }
        }
    }

    private var scheduleSection: some View {
        formSection("时间安排") {
            Toggle("含具体时刻", isOn: $draft.includesTime)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(NetlasTheme.TypeScale.caption)
                .foregroundStyle(NetlasTheme.Text.secondary)

            if draft.kind == .milestone {
                dateFieldRow("日期", selection: Binding(
                    get: { draft.start },
                    set: { newValue in
                        draft.start = newValue
                        draft.end = newValue
                    }
                ))
            } else {
                dateFieldRow("开始日期", selection: Binding(
                    get: { draft.start },
                    set: { newValue in
                        draft.start = newValue
                        if draft.end < newValue { draft.end = newValue }
                    }
                ))
                dateFieldRow("截止日期", selection: Binding(
                    get: { draft.end },
                    set: { newValue in
                        draft.end = max(newValue, draft.start)
                    }
                ))
            }
        }
    }

    private func dateFieldRow(_ label: String, selection: Binding<Date>) -> some View {
        HStack(spacing: NetlasTheme.Space.s8) {
            Text(label)
                .font(NetlasTheme.TypeScale.caption)
                .foregroundStyle(NetlasTheme.Text.secondary)
            Spacer(minLength: 4)
            DatePicker(
                "",
                selection: selection,
                displayedComponents: draft.includesTime ? [.date, .hourAndMinute] : [.date]
            )
            .labelsHidden()
            .datePickerStyle(.compact)
            .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            NetlasTheme.Surface.input,
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
        }
    }

    private func dependencySection(predTitle: String) -> some View {
        formSection("先决依赖") {
            Toggle("将「\(predTitle)」设为先决依赖", isOn: $draft.linkToPredecessor)
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(NetlasTheme.TypeScale.bodySmall)
                .foregroundStyle(NetlasTheme.Text.primary)
        }
    }

    private var notesSection: some View {
        formSection("备注") {
            TextField(
                "",
                text: $draft.notes,
                prompt: Text("可选：备注、要点或提示…"),
                axis: .vertical
            )
            .textFieldStyle(.plain)
            .font(NetlasTheme.TypeScale.bodySmall)
            .lineLimit(2)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(minHeight: 48, alignment: .topLeading)
            .background(
                NetlasTheme.Surface.input,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
            }
        }
    }

    // MARK: - Footer

    private var shortcutHint: some View {
        Text("↩ 确认 · Esc 取消")
            .font(NetlasTheme.TypeScale.captionCompact)
            .foregroundStyle(NetlasTheme.Text.tertiary)
            .lineLimit(1)
    }

    private var footerActionButtons: some View {
        HStack(spacing: NetlasTheme.Space.s8) {
            Button("取消") {
                cancel()
            }
            .buttonStyle(NetlasInteractiveButtonStyle(
                role: .ghost,
                shape: .capsule,
                horizontalPadding: NetlasTheme.Space.s12,
                verticalPadding: NetlasTheme.Space.s6
            ))
            .font(NetlasTheme.TypeScale.bodySmallMedium)
            .keyboardShortcut(.cancelAction)
            .help("取消（Esc）")

            Button("确认创建") {
                commit()
            }
            .buttonStyle(NetlasInteractiveButtonStyle(
                role: .accent,
                shape: .capsule,
                horizontalPadding: NetlasTheme.Space.s12,
                verticalPadding: NetlasTheme.Space.s6
            ))
            .font(NetlasTheme.TypeScale.bodySmallSemibold)
            .keyboardShortcut(.defaultAction)
            .disabled(!canCommit)
            .opacity(canCommit ? 1 : 0.58)
            .help("确认创建（回车）")
        }
    }

    private var footer: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: NetlasTheme.Space.s8) {
                shortcutHint
                Spacer(minLength: NetlasTheme.Space.s8)
                footerActionButtons
            }
            HStack(spacing: NetlasTheme.Space.s8) {
                Spacer(minLength: 0)
                footerActionButtons
            }
        }
        .padding(.horizontal, NetlasTheme.Space.s12)
        .padding(.vertical, 10)
        .background(NetlasTheme.Surface.headerBar)
    }

    // MARK: - Shared Chrome

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(NetlasTheme.TypeScale.caption)
            .foregroundStyle(NetlasTheme.Text.secondary)
    }

    private func formSection<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title)
                .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                .foregroundStyle(NetlasTheme.Text.secondary)
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            NetlasTheme.Surface.surface,
            in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.lg, style: .continuous)
        )
    }

    // MARK: - Actions

    private func cancel() {
        store.cancelNewNodeDraft()
    }

    private func commit() {
        guard canCommit else { return }
        _ = store.commitNewNodeDraft(draft)
    }
}
