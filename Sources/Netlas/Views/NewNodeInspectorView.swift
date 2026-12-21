import SwiftUI

/// 右侧 Inspector 抽屉中的新建节点确认草稿：点击「确认创建」前绝不写入数据或磁盘。
struct NewNodeInspectorView: View {
    let store: AppStore
    let initialDraft: NewNodeDraft

    private enum DraftDateField {
        case start
        case end
    }

    @State private var draft: NewNodeDraft
    @State private var showProjectPopover = false
    @State private var showProceedingPopover = false
    @State private var showReminderPresetPopover = false
    @State private var openDateField: DraftDateField?
    @FocusState private var isTitleFocused: Bool

    private static let explicitSafetyLadderPreset = TemplateReminderPreset(
        id: "statutory-safety-ladder",
        label: "自动四级防线 (30/7/1/当日)",
        rules: ReminderRule.statutorySafetyLadder().map { ($0.schedule, $0.urgency, $0.message) }
    )

    private static let noReminderPreset = TemplateReminderPreset(
        id: "statutory-none",
        label: "暂不添加提醒",
        rules: []
    )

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
                if openDateField == .end {
                    openDateField = .start
                }
            }
        }
        .onChange(of: draft.deadlineKind) { _, newKind in
            if newKind != .statutory {
                draft.reminderPreset = nil
                showReminderPresetPopover = false
            }
        }
        .onChange(of: draft.includesTime) { oldValue, newValue in
            if !oldValue && newValue {
                initializeDefaultTimeIfMidnight()
            } else if oldValue && !newValue {
                let cal = Calendar.current
                draft.start = cal.startOfDay(for: draft.start)
                draft.end = cal.startOfDay(for: draft.end)
                if draft.kind == .milestone || draft.end < draft.start {
                    draft.end = draft.start
                }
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
            SearchablePickerPopover(
                items: projectPickerItems,
                selectedID: draft.projectID,
                searchPlaceholder: "搜索\(store.vocabulary.projectNoun)名称、档案号、案号或法院…",
                emptyText: "未找到匹配的\(store.vocabulary.projectNoun)",
                width: 310,
                maxListHeight: 300,
                onSelect: { selectedID in
                    draft.projectID = selectedID
                },
                onDismiss: {
                    showProjectPopover = false
                }
            )
        }
    }

    private var projectPickerItems: [SearchablePickerItem<UUID>] {
        projectChoices.map { project in
            let metaParts: [String] = [
                project.archiveNumber.trimmedNonEmpty.map { "档 \($0)" },
                project.effectiveCaseNumber,
                project.effectiveCourt,
                project.businessProject.trimmedNonEmpty,
            ].compactMap { $0 }
            let searchTokens: [String] = [
                project.archiveNumber,
                project.effectiveCaseNumber,
                project.effectiveCourt,
                project.businessProject,
            ].compactMap(\.trimmedNonEmpty) + project.allCaseNumbers + project.allCourts

            return SearchablePickerItem(
                id: project.id,
                title: project.name,
                subtitle: metaParts.isEmpty ? nil : metaParts.joined(separator: " · "),
                trailingText: project.isArchived ? "已归档" : nil,
                sectionTitle: project.isArchived ? store.vocabulary.archivedProjectsTitle : store.vocabulary.activeProjectsTitle,
                badgeColor: project.displayColor,
                searchTokens: searchTokens
            )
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
                fieldLabel("提醒防线")
                reminderPresetMenu
            }
        }
    }

    private var activeReminderPresetLabel: String {
        if let preset = draft.reminderPreset {
            return preset.label
        }
        return store.reminderScheduler.autoStatutorySafetyNet
            ? "自动四级防线 (30/7/1/当日)"
            : "暂不添加提醒"
    }

    private var activeReminderPresetSummary: String {
        if let preset = draft.reminderPreset {
            return preset.summary
        }
        return store.reminderScheduler.autoStatutorySafetyNet
            ? "共 4 条 · 提前 30/7/1/0 天"
            : "自动防线已关闭"
    }

    private var reminderPresetMenu: some View {
        Button {
            showReminderPresetPopover.toggle()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(NetlasTheme.Semantic.warning.foreground)
                VStack(alignment: .leading, spacing: 1) {
                    Text(activeReminderPresetLabel)
                        .font(NetlasTheme.TypeScale.bodySmallMedium)
                        .foregroundStyle(NetlasTheme.Text.primary)
                        .lineLimit(1)
                    Text(activeReminderPresetSummary)
                        .font(NetlasTheme.TypeScale.captionCompactRegular)
                        .foregroundStyle(NetlasTheme.Text.tertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(NetlasTheme.Text.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                NetlasTheme.Surface.input,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        showReminderPresetPopover ? NetlasTheme.Control.focusRing : NetlasTheme.Stroke.subtle,
                        lineWidth: showReminderPresetPopover ? 1 : 0.75
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showReminderPresetPopover, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                if store.reminderScheduler.autoStatutorySafetyNet {
                    CapsuleMenuOptionRow(
                        title: "自动四级防线 (30/7/1/当日)",
                        systemImage: "shield.lefthalf.filled",
                        iconColor: NetlasTheme.Semantic.warning.foreground,
                        isSelected: draft.reminderPreset == nil
                    ) {
                        draft.reminderPreset = nil
                        showReminderPresetPopover = false
                    }
                    CapsuleMenuOptionRow(
                        title: "暂不添加提醒",
                        systemImage: "bell.slash",
                        isSelected: draft.reminderPreset == Self.noReminderPreset
                    ) {
                        draft.reminderPreset = Self.noReminderPreset
                        showReminderPresetPopover = false
                    }
                } else {
                    CapsuleMenuOptionRow(
                        title: "自动四级防线 (30/7/1/当日)",
                        systemImage: "shield.lefthalf.filled",
                        iconColor: NetlasTheme.Semantic.warning.foreground,
                        isSelected: draft.reminderPreset == Self.explicitSafetyLadderPreset
                    ) {
                        draft.reminderPreset = Self.explicitSafetyLadderPreset
                        showReminderPresetPopover = false
                    }
                    CapsuleMenuOptionRow(
                        title: "暂不添加提醒",
                        systemImage: "bell.slash",
                        isSelected: draft.reminderPreset == nil
                    ) {
                        draft.reminderPreset = nil
                        showReminderPresetPopover = false
                    }
                }

                Divider().padding(.vertical, 2)

                ForEach(store.vocabulary.reminderTemplates) { preset in
                    CapsuleMenuOptionRow(
                        title: "\(preset.label) · \(preset.summary)",
                        systemImage: preset.containsAlarm ? "alarm.fill" : "bell.badge",
                        iconColor: preset.containsAlarm ? NetlasTheme.Semantic.warning.foreground : .accentColor,
                        isSelected: draft.reminderPreset == preset
                    ) {
                        draft.reminderPreset = preset
                        showReminderPresetPopover = false
                    }
                }
            }
            .padding(6)
            .frame(minWidth: 280, maxWidth: 360)
        }
    }

    private var scheduleSection: some View {
        formSection("时间安排") {
            Toggle("包含具体时刻", isOn: $draft.includesTime)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(NetlasTheme.TypeScale.caption)
                .foregroundStyle(NetlasTheme.Text.secondary)

            if draft.kind == .milestone {
                dateFieldRow("日期", field: .start, selection: Binding(
                    get: { draft.start },
                    set: { newValue in
                        draft.start = newValue
                        draft.end = newValue
                    }
                ))
            } else {
                dateFieldRow("开始日期", field: .start, selection: Binding(
                    get: { draft.start },
                    set: { newValue in
                        draft.start = newValue
                        if draft.end < newValue { draft.end = newValue }
                    }
                ))
                dateFieldRow("截止日期", field: .end, selection: Binding(
                    get: { draft.end },
                    set: { newValue in
                        draft.end = max(newValue, draft.start)
                    }
                ))
            }

            quickOffsetPillsRow
        }
    }

    private var quickOffsetPillsRow: some View {
        HStack(spacing: NetlasTheme.Space.s6) {
            quickOffsetPill("今天") {
                applyQuickToday()
            }
            quickOffsetPill("+7天") {
                applyQuickOffset(days: 7)
            }
            quickOffsetPill("+15天") {
                applyQuickOffset(days: 15)
            }
            quickOffsetPill("+30天") {
                applyQuickOffset(days: 30)
            }
            Spacer(minLength: 0)
        }
    }

    private func quickOffsetPill(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(NetlasTheme.TypeScale.caption)
            .foregroundStyle(NetlasTheme.Text.secondary)
            .padding(.horizontal, NetlasTheme.Space.s8)
            .padding(.vertical, NetlasTheme.Space.s4)
            .background(NetlasTheme.Surface.input, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
            }
            .contentShape(Capsule())
    }

    private func dateFieldRow(_ label: String, field: DraftDateField, selection: Binding<Date>) -> some View {
        let formatted = draft.includesTime
            ? DateFormats.shortWithTime.string(from: selection.wrappedValue)
            : DateFormats.short.string(from: selection.wrappedValue)
        let isPopoverOpen = Binding<Bool>(
            get: { openDateField == field },
            set: { isOpen in
                if isOpen {
                    openDateField = field
                } else if openDateField == field {
                    openDateField = nil
                }
            }
        )

        return HStack(spacing: NetlasTheme.Space.s8) {
            Text(label)
                .font(NetlasTheme.TypeScale.caption)
                .foregroundStyle(NetlasTheme.Text.secondary)
            Spacer(minLength: 4)
            Button {
                openDateField = field
            } label: {
                HStack(spacing: 5) {
                    Text(formatted)
                        .font(NetlasTheme.TypeScale.bodySmallMedium)
                        .foregroundStyle(NetlasTheme.Text.primary)
                        .monospacedDigit()
                        .lineLimit(1)
                    Image(systemName: "calendar")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(NetlasTheme.Text.secondary)
                }
                .padding(.horizontal, NetlasTheme.Space.s8)
                .padding(.vertical, NetlasTheme.Space.s4)
                .background(NetlasTheme.Control.fill, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .popover(isPresented: isPopoverOpen, arrowEdge: .leading) {
                datePopoverContent(title: label, selection: selection)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            NetlasTheme.Surface.input,
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(
                    openDateField == field ? NetlasTheme.Control.focusRing : NetlasTheme.Stroke.subtle,
                    lineWidth: openDateField == field ? 1 : 0.75
                )
        }
    }

    private func datePopoverContent(title: String, selection: Binding<Date>) -> some View {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: selection.wrappedValue)
        let currentHour = comps.hour ?? 9
        let currentMinute = comps.minute ?? 30
        let hourBinding = Binding<Int>(
            get: { Calendar.current.component(.hour, from: selection.wrappedValue) },
            set: { newHour in
                setDraftTime(selection: selection, hour: newHour, minute: nil)
            }
        )
        let minuteBinding = Binding<Int>(
            get: { Calendar.current.component(.minute, from: selection.wrappedValue) },
            set: { newMinute in
                setDraftTime(selection: selection, hour: nil, minute: newMinute)
            }
        )

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title)
                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                Spacer()
                Button("完成") {
                    openDateField = nil
                }
                .keyboardShortcut(.defaultAction)
            }

            CalendarDatePicker(selection: selection) {
                if !draft.includesTime {
                    openDateField = nil
                }
            }

            if draft.includesTime {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3),
                        spacing: 6
                    ) {
                        ForEach(Array(TimeSelection.presets.enumerated()), id: \.offset) { _, preset in
                            let isSelected = preset.hour == currentHour && preset.minute == currentMinute
                            Button {
                                setDraftTime(selection: selection, hour: preset.hour, minute: preset.minute)
                            } label: {
                                Text(TimeSelection.presetLabel(preset))
                                    .font(isSelected ? NetlasTheme.TypeScale.caption.weight(.semibold) : NetlasTheme.TypeScale.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(isSelected ? Color.white : NetlasTheme.Text.primary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 4)
                                    .background(
                                        isSelected
                                            ? AnyShapeStyle(Color.accentColor)
                                            : AnyShapeStyle(NetlasTheme.Control.fill),
                                        in: RoundedRectangle(cornerRadius: 6)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    HStack(spacing: 8) {
                        Text("具体时刻")
                            .font(NetlasTheme.TypeScale.caption)
                            .foregroundStyle(NetlasTheme.Text.secondary)
                        Spacer()
                        HourMinutePicker(
                            hour: hourBinding,
                            minute: minuteBinding,
                            minuteOptions: TimeSelection.minuteMenuOptions(currentMinute: currentMinute)
                        )
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 260)
    }

    private func setDraftTime(selection: Binding<Date>, hour: Int?, minute: Int?) {
        let cal = Calendar.current
        var comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: selection.wrappedValue)
        if let hour { comps.hour = hour }
        if let minute { comps.minute = minute }
        comps.second = 0
        if let updated = cal.date(from: comps) {
            selection.wrappedValue = updated
        }
    }

    private func initializeDefaultTimeIfMidnight() {
        let cal = Calendar.current
        let now = Date()
        let nowComps = cal.dateComponents([.hour, .minute], from: now)
        let nowHour = nowComps.hour ?? 0
        let nowMinute = nowComps.minute ?? 0

        func defaultTime(for date: Date) -> (hour: Int, minute: Int) {
            if cal.isDate(date, inSameDayAs: now) && (nowHour > 9 || (nowHour == 9 && nowMinute >= 30)) {
                return (max(9, min(18, nowHour + 1)), 0)
            }
            return (9, 30)
        }

        let startComps = cal.dateComponents([.hour, .minute], from: draft.start)
        if (startComps.hour ?? 0) == 0 && (startComps.minute ?? 0) == 0 {
            let t = defaultTime(for: draft.start)
            if let updated = cal.date(bySettingHour: t.hour, minute: t.minute, second: 0, of: draft.start) {
                draft.start = updated
            }
        }

        if draft.kind == .milestone {
            draft.end = draft.start
        } else {
            let endComps = cal.dateComponents([.hour, .minute], from: draft.end)
            if (endComps.hour ?? 0) == 0 && (endComps.minute ?? 0) == 0 {
                let t = defaultTime(for: draft.end)
                if let updated = cal.date(bySettingHour: t.hour, minute: t.minute, second: 0, of: draft.end) {
                    draft.end = updated
                }
            }
            if draft.end < draft.start {
                draft.end = draft.start
            }
        }
    }

    private func applyQuickToday() {
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: Date())
        let reference = draft.kind == .milestone ? draft.start : draft.end
        let targetDate: Date
        if draft.includesTime {
            let comps = cal.dateComponents([.hour, .minute], from: reference)
            targetDate = cal.date(
                bySettingHour: comps.hour ?? 9,
                minute: comps.minute ?? 30,
                second: 0,
                of: todayStart
            ) ?? todayStart
        } else {
            targetDate = todayStart
        }

        if draft.kind == .milestone {
            draft.start = targetDate
            draft.end = targetDate
        } else {
            draft.end = targetDate
            if draft.start > draft.end {
                draft.start = draft.end
            }
        }
    }

    private func applyQuickOffset(days: Int) {
        let cal = Calendar.current
        if draft.kind == .milestone {
            let shifted = cal.date(byAdding: .day, value: days, to: draft.start) ?? draft.start
            draft.start = shifted
            draft.end = shifted
        } else {
            let shiftedEnd = cal.date(byAdding: .day, value: days, to: draft.end) ?? draft.end
            draft.end = max(shiftedEnd, draft.start)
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
